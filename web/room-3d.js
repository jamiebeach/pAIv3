// Multi-avatar 3D shared room viewer & room mirror (Phase D3, bead v3-baw.4.4).
// Mounts N independent VRM avatars inside one metric Commons scene from
// /api/room/avatars and /api/room/asset/<member>/<path> (zero fleet keys in browser).
// Supports non-overlapping spot sub-anchors, facing/gaze, atomic live outfit swaps
// (zero half-dressed frame), live performance clips, speech lip-pulse, and room mirror.

import * as THREE from 'three';
import { GLTFLoader } from 'three/addons/loaders/GLTFLoader.js';
import { OrbitControls } from 'three/addons/controls/OrbitControls.js';
import { RoomEnvironment } from 'three/addons/environments/RoomEnvironment.js';
import * as VRMLIB from '@pixiv/three-vrm';
import {
  COMMONS_SPOTS,
  ROOM_WALLS,
  resolveSpotAnchor,
  planAtomicOutfitSwap,
  computeRoomMirrorCamera,
  computeHeadGlanceYaw,
  isWallObstructingCamera,
  computeFirstPersonEyeCamera,
  computeRoomAtmosphere,
  paintRoomWindow,
  computeBulletinPinLayout,
  paintBulletinPin,
  clampRoomWalkPoint,
  nearestCommonsSpot,
  stepFirstPersonMotion,
  ROOM_LANDMARKS,
  classifyFrameZone,
  describeRelativeOrientation,
  ROOM_OBSTACLES,
  resolveObstacleCollisions,
  computeSystem1WalkStep,
  findRoomPath,
  classifyAvatarTouchPart,
  diffRenderedStates,
  isAvatarThinking,
} from './room-3d-core.js';

const IDLE_CLIPS = [
  'IDLE-Stand_Idle_01',
  'IDLE-Stand_ShiftWeight',
  'IDLE-Idle_Glance',
  'IDLE-human_idle_01',
  'IDLE-Idle_Stance_1',
];
const WALK_CLIP = 'WALK-Juno_Walk01_Loop';
import { buildCommonsRoom } from './room-3d-scene.js';

const {
  VRMLoaderPlugin,
  VRMUtils,
  MToonMaterialLoaderPlugin,
  VRMSpringBoneJoint,
  VRMSpringBoneCollider,
  VRMSpringBoneColliderShapeCapsule,
  VRMSpringBoneColliderShapeSphere,
} = VRMLIB;

const TOON = { edge: 0.2, shadeSaturation: 0.55, line: 0.25 };
const SHELLS = /^(Outfit_|Shirt$|Skirt$)/;
const _hsl = { h: 0, s: 0, l: 0 };
const _tmpV = new THREE.Vector3();

function inFront(o) {
  for (const m of [].concat(o.material || [])) {
    if (!m) continue;
    m.polygonOffset = true;
    m.polygonOffsetFactor = -2;
    m.polygonOffsetUnits = -4;
    m.needsUpdate = true;
  }
}

function shellsInFront(root) {
  root.traverse((o) => {
    if (o.isMesh && (SHELLS.test(o.name) || (o.parent && SHELLS.test(o.parent.name || '')))) inFront(o);
  });
}

function hideOutfitMeshes(vrmScene, keepNames = null) {
  vrmScene.traverse((o) => {
    if (!o.name) return;
    const parentIsShell = o.parent && SHELLS.test(o.parent.name || '');
    if (SHELLS.test(o.name) && !parentIsShell) {
      o.visible = Boolean(keepNames && keepNames.has(o.name));
    }
  });
}

function collectVrmBones(vrmScene) {
  const bones = new Map();
  vrmScene.traverse((o) => {
    if (o.name && (o.isBone || o.type === 'Bone' || /^J_/.test(o.name))) {
      bones.set(o.name, o);
    }
  });
  return bones;
}

function makePieceCollider(spec, bones) {
  if (!spec || !spec.bone || !spec.shape || !VRMSpringBoneCollider) return null;
  const host = bones.get(spec.bone);
  if (!host) return null;
  let shape = null;
  if (spec.shape.capsule && VRMSpringBoneColliderShapeCapsule) {
    const c = spec.shape.capsule;
    shape = new VRMSpringBoneColliderShapeCapsule({
      offset: new THREE.Vector3(...(c.offset || [0, 0, 0])),
      tail: new THREE.Vector3(...(c.tail || [0, 0, 0])),
      radius: c.radius || 0,
    });
  } else if (spec.shape.sphere && VRMSpringBoneColliderShapeSphere) {
    const s = spec.shape.sphere;
    shape = new VRMSpringBoneColliderShapeSphere({
      offset: new THREE.Vector3(...(s.offset || [0, 0, 0])),
      radius: s.radius || 0,
    });
  }
  if (!shape) return null;
  const col = new VRMSpringBoneCollider(shape);
  host.add(col);
  col.updateMatrix();
  col.updateMatrixWorld(true);
  return col;
}

function attachPieceSpringBones(vrm, gltf, bones, baseBoneNames) {
  const psb = gltf.parser && gltf.parser.json && gltf.parser.json.extras && gltf.parser.json.extras.pai_springBone;
  if (!psb || !Array.isArray(psb.springs) || !psb.springs.length) {
    return { joints: [], grafted: [], colliders: [] };
  }
  const springNames = new Set();
  for (const sp of psb.springs) {
    for (const j of sp.joints || []) if (j.bone) springNames.add(j.bone);
  }

  const gNodes = new Map();
  gltf.scene.traverse((o) => { if (o.name) gNodes.set(o.name, o); });
  const grafted = [];
  const graftedSet = new Set();
  for (const bname of springNames) {
    if (bones.has(bname)) continue;
    let cur = gNodes.get(bname);
    while (cur && cur.parent && !bones.has(cur.parent.name)) cur = cur.parent;
    if (!cur || !cur.parent || !bones.has(cur.parent.name) || graftedSet.has(cur)) continue;
    const hostParent = bones.get(cur.parent.name);
    hostParent.add(cur);
    cur.updateMatrix();
    cur.updateMatrixWorld(true);
    cur.traverse((d) => { if (d.name) bones.set(d.name, d); });
    graftedSet.add(cur);
    grafted.push(cur);
  }

  if (!vrm.springBoneManager || !VRMSpringBoneJoint) {
    return { joints: [], grafted, colliders: [] };
  }

  const colObjs = (psb.colliders || []).map((c) => makePieceCollider(c, bones));
  const colliders = colObjs.filter(Boolean);
  const groups = (psb.colliderGroups || []).map((cg) => ({
    name: cg.name || '',
    colliders: (cg.colliders || []).map((ci) => colObjs[ci]).filter(Boolean),
  }));

  const joints = [];
  for (const sp of psb.springs) {
    const js = sp.joints || [];
    if (js.length < 2) continue;
    if (baseBoneNames.has(js[0].bone)) continue;
    const spGroups = (sp.colliderGroups || []).map((gi) => groups[gi]).filter(Boolean);
    for (let i = 0; i < js.length - 1; i++) {
      const b = bones.get(js[i].bone);
      const child = bones.get(js[i + 1].bone);
      if (!b || !child) continue;
      b.updateMatrix();
      b.updateMatrixWorld(true);
      child.updateMatrix();
      child.updateMatrixWorld(true);
      const settings = {
        hitRadius: js[i].hitRadius ?? 0,
        stiffness: js[i].stiffness ?? 1,
        gravityPower: js[i].gravityPower ?? 0,
        gravityDir: new THREE.Vector3(...(js[i].gravityDir || [0, -1, 0])),
        dragForce: js[i].dragForce ?? 0.4,
      };
      const joint = new VRMSpringBoneJoint(b, child, settings, spGroups);
      joint.setInitState();
      vrm.springBoneManager.addJoint(joint);
      joints.push(joint);
    }
  }

  return { joints, grafted, colliders };
}

function softenMToon(root) {
  root.traverse((o) => {
    if (!o.isMesh) return;
    o.frustumCulled = false;
    o.castShadow = true;
    o.receiveShadow = true;
    for (const m of [].concat(o.material || [])) {
      if (m && m.isMToonMaterial) {
        m.outlineWidthFactor *= TOON.line;
        if (m.isOutline) continue;
        m.shadingToonyFactor = Math.min(m.shadingToonyFactor, TOON.edge);
        m.shadeColorFactor.getHSL(_hsl);
        m.shadeColorFactor.setHSL(_hsl.h, _hsl.s * TOON.shadeSaturation, _hsl.l);
      }
    }
  });
}

function applyIdleArms(vrm, seated = false, walkBlend = 0, walkPhase = 0, idlePhase = 0, stanceA = 0, stanceB = 0, stanceMix = 1) {
  const bone = (n) => vrm.humanoid && vrm.humanoid.getNormalizedBoneNode(n);
  const set = (n, x, y, z) => { const b = bone(n); if (b) b.rotation.set(x, y, z); };
  if (seated) {
    // Natural seated pose matching pai-avatar/www/app.js:
    // negative X swings thighs forward (+Z), positive X bends knees down (-Z).
    set('hips', -0.26, 0, 0);
    set('spine', 0.20, 0, 0);
    set('chest', 0.10, 0, 0);
    set('upperChest', 0.05, 0, 0);
    set('leftUpperLeg', -1.20, 0.06, 0.02);
    set('rightUpperLeg', -1.20, -0.06, -0.02);
    set('leftLowerLeg', 1.44, 0, 0);
    set('rightLowerLeg', 1.44, 0, 0);
    set('leftFoot', 0.04, 0, 0);
    set('rightFoot', 0.04, 0, 0);
    // Arms relaxed naturally forward toward lap (x < 0 swings forward; lowerArm ±y bends elbows forward)
    set('leftUpperArm', -0.24, -0.18, -1.16);
    set('rightUpperArm', -0.24, 0.18, 1.16);
    set('leftLowerArm', 0, -0.78, 0);
    set('rightLowerArm', 0, 0.78, 0);
    set('leftHand', 0, 0, -0.06);
    set('rightHand', 0, 0, 0.06);
  } else {
    const w = Math.max(0, Math.min(1, walkBlend));
    const idleW = 1 - w;
    // Three subtle, living standing stances blended smoothly over time
    const STANCES = [
      // 0: relaxed neutral
      { hipZ: 0.0, spZ: 0.0, lArmX: -0.03, lArmZ: -1.30, lElb: -0.24, rArmX: -0.03, rArmZ: 1.30, rElb: 0.24, lLegZ: 0.02, rLegZ: -0.02 },
      // 1: casual weight shift on left hip
      { hipZ: 0.045, spZ: -0.035, lArmX: -0.10, lArmZ: -1.27, lElb: -0.44, rArmX: 0.02, rArmZ: 1.32, rElb: 0.18, lLegZ: -0.03, rLegZ: -0.06 },
      // 2: calm attentive / relaxed hands slightly forward
      { hipZ: -0.035, spZ: 0.028, lArmX: -0.16, lArmZ: -1.24, lElb: -0.58, rArmX: -0.14, rArmZ: 1.24, rElb: 0.54, lLegZ: 0.05, rLegZ: 0.01 },
    ];
    const a = STANCES[stanceA % STANCES.length];
    const b = STANCES[stanceB % STANCES.length];
    const m = Math.max(0, Math.min(1, stanceMix));
    const lerp = (k) => a[k] + (b[k] - a[k]) * m;
    const sway = Math.sin(idlePhase * 0.75) * 0.022 * idleW;
    const armBreath = Math.sin(idlePhase * 1.1) * 0.025 * idleW;

    const sw = Math.sin(walkPhase) * w;
    const kneeL = Math.max(0, Math.sin(walkPhase + 0.8)) * 0.45 * w;
    const kneeR = Math.max(0, Math.sin(walkPhase + Math.PI + 0.8)) * 0.45 * w;

    set('hips', 0, sw * 0.06, (lerp('hipZ') * idleW) + sway);
    set('spine', 0, -sw * 0.04, (lerp('spZ') * idleW) - sway * 0.7);
    set('chest', 0, 0, -sway * 0.3);
    set('upperChest', 0, 0, 0);
    set('leftUpperArm', (lerp('lArmX') * idleW) - sw * 0.26, 0, lerp('lArmZ') - armBreath);
    set('rightUpperArm', (lerp('rArmX') * idleW) + sw * 0.26, 0, lerp('rArmZ') + armBreath);
    set('leftLowerArm', 0, (lerp('lElb') * idleW) - 0.22 * w - Math.max(0, -sw) * 0.22, 0);
    set('rightLowerArm', 0, (lerp('rElb') * idleW) + 0.22 * w + Math.max(0, sw) * 0.22, 0);
    set('leftHand', 0, 0, -0.08);
    set('rightHand', 0, 0, 0.08);
    set('leftUpperLeg', -sw * 0.34, 0, lerp('lLegZ') * idleW);
    set('rightUpperLeg', sw * 0.34, 0, lerp('rLegZ') * idleW);
    set('leftLowerLeg', kneeL, 0, 0);
    set('rightLowerLeg', kneeR, 0, 0);
    set('leftFoot', -kneeL * 0.35, 0, 0);
    set('rightFoot', -kneeR * 0.35, 0, 0);
  }
}

/**
 * Bind an external wardrobe GLB onto an avatar's live VRM skeleton without ever
 * adding the GLB's own T-pose Armature into vrm.scene (matches pai-avatar/www/app.js).
 */
function bindGarmentToAvatar(entry, gltf, scene) {
  const bones = entry.vrmBones;
  gltf.scene.updateMatrixWorld(true);
  const springData = attachPieceSpringBones(entry.vrm, gltf, bones, entry.baseBoneNames);
  const objs = [];
  gltf.scene.traverse((o) => {
    if (!o.isMesh) return;
    if (o.isSkinnedMesh && o.skeleton) {
      const mine = [];
      const inverses = [];
      o.skeleton.bones.forEach((b, i) => {
        let at = b;
        while (at && !bones.has(at.name)) at = at.parent;
        mine.push(at ? bones.get(at.name) : null);
        inverses.push(
          at === b
            ? o.skeleton.boneInverses[i]
            : (at ? at.matrixWorld.clone().invert() : new THREE.Matrix4())
        );
      });
      if (mine.some((b) => !b)) return;
      const at = o.matrixWorld.clone();
      o.bind(new THREE.Skeleton(mine, inverses), at);
      o.bindMode = 'detached';
      o.bindMatrixInverse.identity();
      o.position.set(0, 0, 0);
      o.quaternion.identity();
      o.scale.set(1, 1, 1);
      o.userData.detachedRoot = true;
    }
    o.frustumCulled = false;
    inFront(o);
    softenMToon(o);
    objs.push(o);
  });
  for (const o of objs) {
    o.visible = false;
    (o.userData.detachedRoot ? scene : entry.vrm.scene).add(o);
  }
  return { objs, ...springData };
}

function buildClipFromJson(vrm, data) {
  if (!data || !Array.isArray(data.tracks)) return null;
  const tracks = [];
  for (const t of data.tracks) {
    const bone = vrm.humanoid && vrm.humanoid.getNormalizedBoneNode(t.bone);
    if (!bone) continue;
    if (t.type === 'quaternion') {
      tracks.push(new THREE.QuaternionKeyframeTrack(bone.name + '.quaternion', t.times, t.values));
    } else if (t.type === 'position') {
      tracks.push(new THREE.Vector3KeyframeTrack(bone.name + '.position', t.times, t.values));
    }
  }
  return tracks.length ? new THREE.AnimationClip(data.name || 'clip', data.duration || -1, tracks) : null;
}

export class RoomStage {
  constructor({
    canvas,
    labelsEl = null,
    assetBase = '/api/room/asset',
    pinImageBase = '/api/room/pin-image',
    onPinClick = null,
    onAvatarTouch = null,
    onAvatarBump = null,
    onOperatorPose = null,
    onRenderedState = null,
    onViewModeChange = null,
    operatorId = 'operator',
  }) {
    this.canvas = canvas;
    this.labelsEl = labelsEl;
    this.assetBase = assetBase.replace(/\/+$/, '');
    this.pinImageBase = pinImageBase.replace(/\/+$/, '');
    this.onPinClick = typeof onPinClick === 'function' ? onPinClick : null;
    this.onAvatarTouch = typeof onAvatarTouch === 'function' ? onAvatarTouch : null;
    this.onAvatarBump = typeof onAvatarBump === 'function' ? onAvatarBump : null;
    this.onOperatorPose = typeof onOperatorPose === 'function' ? onOperatorPose : null;
    this.onRenderedState = typeof onRenderedState === 'function' ? onRenderedState : null;
    this.onViewModeChange = typeof onViewModeChange === 'function' ? onViewModeChange : null;
    this.operatorId = operatorId;
    this.avatars = new Map(); // memberId -> entry
    this._lastRenderedStates = new Map(); // memberId -> last reported rendered pose
    this._lastRenderCheckMs = 0;
    this.pinEntries = new Map(); // pinId -> { group, hitMesh, tex, key }
    this._animJsonCache = new Map(); // clipName -> Promise<json|null>
    this.raycaster = new THREE.Raycaster();
    this._floorPlane = new THREE.Plane(new THREE.Vector3(0, 1, 0), 0);
    this._ptrDown = null;
    this._fpDrag = null;
    this.firstPerson = false;
    this._fpYaw = -2.45;
    this._fpPitch = 0;
    this._fpKeys = new Set();
    this._fpSavedCam = null;
    this._localMoveUntil = 0;
    this._lastPosePush = 0;
    this._fpMovedSincePush = false;
    this.clock = new THREE.Clock();
    this.running = true;

    this.renderer = new THREE.WebGLRenderer({ canvas, antialias: true, preserveDrawingBuffer: true });
    this.renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, 2));
    this.renderer.toneMapping = THREE.NeutralToneMapping;
    this.renderer.toneMappingExposure = 1.04;
    this.renderer.shadowMap.enabled = true;
    this.renderer.shadowMap.type = THREE.PCFSoftShadowMap;

    this.scene = new THREE.Scene();
    this.scene.background = new THREE.Color(0x0f1218);

    this.camera = new THREE.PerspectiveCamera(34, 16 / 9, 0.05, 120);
    this.camera.position.set(1.7, 2.05, 4.15);

    this.controls = new OrbitControls(this.camera, canvas);
    this.controls.enableDamping = true;
    this.controls.target.set(0, 1.0, 0.1);
    this.controls.minDistance = 0.4;
    this.controls.maxDistance = Infinity;
    this.controls.maxPolarAngle = Math.PI * 0.49;

    // Warm room lighting + soft shadows
    this.hemi = new THREE.HemisphereLight(0xdfe8ff, 0x3b322d, 0.85);
    this.scene.add(this.hemi);
    this.sun = new THREE.DirectionalLight(0xffe9cc, 1.75);
    this.sun.position.set(-3.2, 3.8, 2.2);
    this.sun.castShadow = true;
    this.sun.shadow.mapSize.set(2048, 2048);
    Object.assign(this.sun.shadow.camera, { left: -3.5, right: 3.5, top: 3.5, bottom: -3.5, near: 0.5, far: 14 });
    this.sun.shadow.bias = -0.0005;
    this.sun.shadow.normalBias = 0.025;
    this.scene.add(this.sun);

    const fill = new THREE.DirectionalLight(0xb8d0ff, 0.45);
    fill.position.set(2.8, 1.8, 2.4);
    this.scene.add(fill);

    const pmrem = new THREE.PMREMGenerator(this.renderer);
    this.scene.environment = pmrem.fromScene(new RoomEnvironment(), 0.04).texture;
    this.scene.environmentIntensity = 0.6;

    this.roomProps = buildCommonsRoom(this.scene);
    // Subtle floor ring indicator for click-to-walk targets
    const ringGeo = new THREE.RingGeometry(0.14, 0.21, 28);
    ringGeo.rotateX(-Math.PI / 2);
    const ringMat = new THREE.MeshBasicMaterial({ color: 0x7aa2ff, transparent: true, opacity: 0, depthWrite: false, side: THREE.DoubleSide });
    this._walkMarker = new THREE.Mesh(ringGeo, ringMat);
    this._walkMarker.position.y = 0.012;
    this._walkMarker.visible = false;
    this._walkMarkerUntil = 0;
    this.scene.add(this._walkMarker);

    // Unmistakable fading contact dots (depthTest: false so they always shine on top of meshes/clothes)
    this._contactDots = [];
    this._opBumpState = new Map(); // memberId -> { inside: boolean, lastMs: number }
    this._opPrevPos = null;

    this.atmosphereRaw = null;
    this.atmosphere = null;
    this._lastWinPaint = -1;
    this._lastClockCheck = 0;
    this.setAtmosphere(null);

    this.vrmLoader = new GLTFLoader();
    this.vrmLoader.register((parser) => new VRMLoaderPlugin(parser));
    this.glbLoader = new GLTFLoader();
    if (MToonMaterialLoaderPlugin) {
      this.glbLoader.register((parser) => new MToonMaterialLoaderPlugin(parser));
    }

    this._onResize = () => this.resize();
    window.addEventListener('resize', this._onResize);
    this._onPtrDown = (ev) => {
      this._ptrDown = { x: ev.clientX, y: ev.clientY };
      if (this.firstPerson) {
        this._fpDrag = { x: ev.clientX, y: ev.clientY };
      }
    };
    this._onPtrMove = (ev) => {
      if (!this.firstPerson || !this._fpDrag) return;
      const dx = ev.clientX - this._fpDrag.x;
      const dy = ev.clientY - this._fpDrag.y;
      this._fpDrag = { x: ev.clientX, y: ev.clientY };
      this._fpYaw -= dx * 0.0055;
      this._fpPitch = Math.max(-1.1, Math.min(1.1, this._fpPitch - dy * 0.0045));
      this._fpMovedSincePush = true;
    };
    this._onPtrUp = (ev) => {
      this._fpDrag = null;
      if (!this._ptrDown) return;
      const dx = ev.clientX - this._ptrDown.x;
      const dy = ev.clientY - this._ptrDown.y;
      this._ptrDown = null;
      if (Math.hypot(dx, dy) > 6) return; // ignore camera orbit / look drags
      const pinId = this.pickPinAtClientPoint(ev.clientX, ev.clientY);
      if (pinId && this.onPinClick) {
        this.onPinClick(pinId);
        return;
      }
      const touchHit = this.pickAvatarTouchAtClientPoint(ev.clientX, ev.clientY);
      if (touchHit && this.onAvatarTouch) {
        this.onAvatarTouch(touchHit);
        return;
      }
      if (!this.firstPerson && this.avatars.has(this.operatorId)) {
        const hit = this.pickFloorAtClientPoint(ev.clientX, ev.clientY);
        if (hit) this.walkOperatorTo(hit.x, hit.z);
      }
    };
    this._isTypingTarget = (el) => {
      if (!el || !el.tagName) return false;
      const tag = el.tagName.toUpperCase();
      return tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT' || el.isContentEditable;
    };
    this._onKeyDown = (ev) => {
      if (this._isTypingTarget(ev.target)) return;
      const key = String(ev.key || '').toLowerCase();
      if (key === 'escape' && this.firstPerson) {
        this.setFirstPerson(false);
        return;
      }
      if (key === 'v' && !ev.ctrlKey && !ev.metaKey && !ev.altKey && this.avatars.has(this.operatorId)) {
        this.toggleFirstPerson();
        return;
      }
      if (this.firstPerson && ['w', 'a', 's', 'd', 'q', 'e', 'arrowup', 'arrowdown', 'arrowleft', 'arrowright'].includes(key)) {
        this._fpKeys.add(key);
        ev.preventDefault();
      }
    };
    this._onKeyUp = (ev) => {
      const key = String(ev.key || '').toLowerCase();
      if (this._fpKeys.delete(key) && this.firstPerson && this._fpKeys.size === 0 && this._fpMovedSincePush) {
        this._emitOperatorPose(true);
      }
    };
    this._onBlur = () => { this._fpKeys.clear(); this._fpDrag = null; };
    this.canvas.addEventListener('pointerdown', this._onPtrDown);
    window.addEventListener('pointermove', this._onPtrMove);
    window.addEventListener('pointerup', this._onPtrUp);
    window.addEventListener('keydown', this._onKeyDown);
    window.addEventListener('keyup', this._onKeyUp);
    window.addEventListener('blur', this._onBlur);
    this.resize();
    this._loop();
  }

  resize() {
    const rect = this.canvas.getBoundingClientRect();
    const w = Math.max(2, Math.floor(rect.width || this.canvas.clientWidth || 640));
    const h = Math.max(2, Math.floor(rect.height || this.canvas.clientHeight || 360));
    this.renderer.setSize(w, h, false);
    const aspect = w / h;
    this.camera.aspect = aspect;
    // Widen vertical FOV slightly on portrait phones so the full room fits comfortably.
    this.camera.fov = aspect < 1 ? Math.min(54, Math.round(34 / Math.pow(aspect, 0.52))) : 34;
    this.camera.updateProjectionMatrix();
  }

  setAtmosphere(atmo = null) {
    this.atmosphereRaw = atmo && typeof atmo === 'object' ? atmo : null;
    const pal = computeRoomAtmosphere(this.atmosphereRaw, new Date());
    this.atmosphere = pal;
    this.sun.color.setHex(pal.sunColor);
    this.sun.intensity = pal.sunIntensity;
    this.sun.position.set(pal.sunPos[0], pal.sunPos[1], pal.sunPos[2]);
    this.hemi.color.setHex(pal.hemiSky);
    this.hemi.groundColor.setHex(pal.hemiGround);
    this.hemi.intensity = pal.hemiIntensity;
    if (this.roomProps.lampLight) this.roomProps.lampLight.intensity = pal.lampIntensity;
    if (this.roomProps.lampShade && this.roomProps.lampShade.material) {
      this.roomProps.lampShade.material.emissiveIntensity = pal.lampEmissive;
    }
    this._paintWindow(this.clock ? this.clock.elapsedTime : 0);
    return pal;
  }

  _paintWindow(t) {
    if (!this.roomProps || !this.roomProps.windowCtx || !this.atmosphere) return;
    const c = this.roomProps.windowCanvas;
    paintRoomWindow(this.roomProps.windowCtx, c.width, c.height, this.atmosphere, t);
    this.roomProps.windowTex.needsUpdate = true;
    this._lastWinPaint = t;
  }

  setRadioOnAir(on = false) {
    if (this.roomProps && this.roomProps.radioDial && this.roomProps.radioDial.material) {
      this.roomProps.radioDial.material.emissiveIntensity = on ? 1.15 : 0.12;
    }
  }

  setCoffeeTableNote(hasNote = false) {
    if (this.roomProps && this.roomProps.coffeeNote) {
      this.roomProps.coffeeNote.visible = Boolean(hasNote);
    }
  }

  pickPinAtClientPoint(clientX, clientY) {
    const meshes = [...this.pinEntries.values()].map((e) => e.hitMesh).filter(Boolean);
    if (!meshes.length) return null;
    const rect = this.canvas.getBoundingClientRect();
    if (!rect.width || !rect.height) return null;
    const ndc = new THREE.Vector2(
      ((clientX - rect.left) / rect.width) * 2 - 1,
      -((clientY - rect.top) / rect.height) * 2 + 1
    );
    this.raycaster.setFromCamera(ndc, this.camera);
    const hits = this.raycaster.intersectObjects(meshes, false);
    return hits.length ? hits[0].object.userData.pinId || null : null;
  }

  /**
   * Brief System-1 facial expression pulse (e.g. 'surprised' on bump,
   * 'relaxed'/'happy' on a felt gentle touch). Pure somatic reflex, 0ms.
   */
  pulseExpression(memberId, mood = 'relaxed', strength = 0.78, durationMs = 1800) {
    const entry = this.avatars.get(memberId);
    if (!entry) return;
    entry.exprPulse = {
      mood,
      strength: Math.max(0, Math.min(1, strength)),
      born: performance.now(),
      until: performance.now() + Math.max(250, durationMs),
    };
  }

  /**
   * Subtle 0.24m System-1 personal-space step-aside when an IDLE standing
   * resident is bumped. Per-resource arbitration (Kimi doc §4): never clobbers
   * a seated posture or an active locomotion goal already underway.
   */
  stepAsideFrom(memberId, awayFromPos, dist = 0.24) {
    const entry = this.avatars.get(memberId);
    if (!entry || !entry.vrm || entry.seated || !awayFromPos) return;
    if (entry.waypoints && entry.waypoints.length > 0) return; // locomotion resource owned by active walk
    const p = entry.vrm.scene.position;
    let dx = p.x - (awayFromPos.x || 0);
    let dz = p.z - (awayFromPos.z || 0);
    const len = Math.hypot(dx, dz);
    if (len < 1e-3) { dx = 1; dz = 0; }
    else { dx /= len; dz /= len; }
    const pt = resolveObstacleCollisions(p.x + dx * dist, p.z + dz * dist, { seated: false });
    entry.targetPos.set(pt.x, 0, pt.z);
    entry.waypoints = [pt];
    entry._walkStallSec = 0;
  }

  /**
   * Show an unmistakable glowing dot + expanding ring on a touched or bumped
   * body region (rendered on top of meshes/clothes with depthTest: false).
   */
  showContactDot(point, { kind = 'touch', ttlMs = 1400 } = {}) {
    if (!point || !Number.isFinite(point.x) || !Number.isFinite(point.z)) return;
    const color = kind === 'bump' ? 0xff7b6b : (kind === 'muted' ? 0x94a3b8 : 0xffcf7d);
    const group = new THREE.Group();
    group.position.set(point.x, Number.isFinite(point.y) ? point.y : 1.15, point.z);
    const dotGeo = new THREE.SphereGeometry(0.045, 14, 14);
    const dotMat = new THREE.MeshBasicMaterial({
      color, transparent: true, opacity: 0.92, depthTest: false, depthWrite: false,
    });
    const dot = new THREE.Mesh(dotGeo, dotMat);
    dot.renderOrder = 999;
    const ringGeo = new THREE.RingGeometry(0.055, 0.085, 24);
    const ringMat = new THREE.MeshBasicMaterial({
      color, transparent: true, opacity: 0.78, depthTest: false, depthWrite: false, side: THREE.DoubleSide,
    });
    const ring = new THREE.Mesh(ringGeo, ringMat);
    ring.renderOrder = 998;
    group.add(dot, ring);
    this.scene.add(group);
    this._contactDots.push({ group, dot, ring, dotGeo, dotMat, ringGeo, ringMat, born: performance.now(), ttlMs });
  }

  /**
   * Show a contact dot on a named member's avatar (e.g. from a server bump report).
   */
  showMemberContact(memberId, part = 'shoulder', kind = 'bump') {
    const entry = this.avatars.get(memberId);
    if (!entry) return;
    const p = entry.vrm ? entry.vrm.scene.position : entry.targetPos;
    const seated = Boolean(entry.seated);
    const yOff = part === 'hair' ? (seated ? 1.25 : 1.58)
      : part === 'head' ? (seated ? 1.15 : 1.48)
      : part === 'foot' ? 0.12
      : part === 'leg' ? 0.45
      : part === 'glutes' || part === 'hip' ? (seated ? 0.55 : 0.85)
      : (seated ? 0.92 : 1.22);
    this.showContactDot({ x: p.x, y: (p.y || 0) + yOff, z: p.z }, { kind });
  }

  pickAvatarTouchAtClientPoint(clientX, clientY) {
    const rect = this.canvas.getBoundingClientRect();
    if (!rect.width || !rect.height) return null;
    const ndc = new THREE.Vector2(
      ((clientX - rect.left) / rect.width) * 2 - 1,
      -((clientY - rect.top) / rect.height) * 2 + 1
    );
    this.raycaster.setFromCamera(ndc, this.camera);
    let best = null;
    for (const entry of this.avatars.values()) {
      if (!entry.vrm || entry.memberId === this.operatorId || !entry.vrm.scene.visible) continue;
      const roots = [entry.vrm.scene];
      for (const rec of entry.loadedGarments.values()) {
        for (const o of rec.objs || []) {
          if (o && o.visible && o.parent !== entry.vrm.scene) roots.push(o);
        }
      }
      const hits = this.raycaster.intersectObjects(roots, true);
      if (hits.length && (!best || hits[0].distance < best.distance)) {
        const pt = hits[0].point;
        const head = entry.vrm.humanoid && entry.vrm.humanoid.getNormalizedBoneNode('head');
        const lSh = entry.vrm.humanoid && entry.vrm.humanoid.getNormalizedBoneNode('leftShoulder');
        const rSh = entry.vrm.humanoid && entry.vrm.humanoid.getNormalizedBoneNode('rightShoulder');
        let headY = null;
        let shoulderY = null;
        if (head) {
          head.getWorldPosition(_tmpV);
          headY = _tmpV.y;
        }
        if (lSh || rSh) {
          let sum = 0, cnt = 0;
          if (lSh) { lSh.getWorldPosition(_tmpV); sum += _tmpV.y; cnt++; }
          if (rSh) { rSh.getWorldPosition(_tmpV); sum += _tmpV.y; cnt++; }
          if (cnt) shoulderY = sum / cnt;
        }
        const cls = classifyAvatarTouchPart(
          pt,
          entry.vrm.scene.position,
          entry.vrm.scene.rotation.y,
          { seated: entry.seated, headY, shoulderY }
        );
        best = {
          distance: hits[0].distance,
          memberId: entry.memberId,
          name: entry.name || entry.memberId,
          part: cls.part,
          quality: cls.quality,
          point: { x: pt.x, y: pt.y, z: pt.z },
        };
      }
    }
    return best;
  }

  syncPins(pins = []) {
    const parent = this.roomProps && this.roomProps.pinsGroup;
    if (!parent) return;
    const list = Array.isArray(pins) ? pins : [];
    const activeIds = new Set(list.map((p) => p.pin_id).filter(Boolean));
    for (const [id, rec] of [...this.pinEntries.entries()]) {
      if (!activeIds.has(id)) {
        parent.remove(rec.group);
        if (rec.tex) rec.tex.dispose();
        this.pinEntries.delete(id);
      }
    }
    for (const pin of list) {
      const id = pin.pin_id;
      if (!id) continue;
      const key = `${pin.slot}:${pin.caption}:${pin.has_image ? 1 : 0}`;
      const existing = this.pinEntries.get(id);
      if (existing && existing.key === key) continue;
      if (existing) {
        parent.remove(existing.group);
        if (existing.tex) existing.tex.dispose();
        this.pinEntries.delete(id);
      }
      const layout = computeBulletinPinLayout(pin.slot);
      const cardW = pin.has_image ? 0.28 : 0.27;
      const cardH = pin.has_image ? 0.26 : 0.22;
      const canvas = document.createElement('canvas');
      canvas.width = 256;
      canvas.height = 256;
      const ctx = canvas.getContext('2d');
      paintBulletinPin(ctx, 256, 256, pin, null);
      const tex = new THREE.CanvasTexture(canvas);
      tex.colorSpace = THREE.SRGBColorSpace;

      const grp = new THREE.Group();
      grp.position.set(layout.x, layout.y, 0.004);
      grp.rotation.z = layout.rotZ;
      const card = new THREE.Mesh(
        new THREE.PlaneGeometry(cardW, cardH),
        new THREE.MeshStandardMaterial({ map: tex, roughness: 0.78 })
      );
      card.userData.pinId = id;
      grp.add(card);
      const tack = new THREE.Mesh(
        new THREE.SphereGeometry(0.012, 10, 10),
        new THREE.MeshStandardMaterial({ color: layout.pinColor, roughness: 0.35 })
      );
      tack.position.set(0, cardH * 0.42, 0.012);
      grp.add(tack);
      parent.add(grp);
      this.pinEntries.set(id, { group: grp, hitMesh: card, tex, key });

      if (pin.has_image) {
        const img = new Image();
        img.crossOrigin = 'anonymous';
        img.onload = () => {
          if (!this.pinEntries.has(id)) return;
          paintBulletinPin(ctx, 256, 256, pin, img);
          tex.needsUpdate = true;
        };
        img.src = `${this.pinImageBase}/${encodeURIComponent(id)}`;
      }
    }
  }

  assetUrl(memberId, relPath) {
    return `${this.assetBase}/${encodeURIComponent(memberId)}/${relPath}`;
  }

  async syncAvatars(avatarRows = []) {
    const list = Array.isArray(avatarRows) ? avatarRows : [];
    const activeIds = new Set(list.map((a) => a.member).filter(Boolean));

    // Unmount departed avatars cleanly (zero ghost bodies).
    for (const id of [...this.avatars.keys()]) {
      if (!activeIds.has(id)) this.unmountAvatar(id);
    }

    // Group non-operator occupants by spot so residents fan out cleanly without the
    // free-coordinate operator stealing a chair index or causing musical chairs.
    const bySpot = new Map();
    let opPosForSeats = null;
    for (const row of list) {
      if (row.member === this.operatorId) {
        const opEntry = this.avatars.get(this.operatorId);
        if (opEntry && opEntry.vrm) {
          opPosForSeats = { x: opEntry.vrm.scene.position.x, z: opEntry.vrm.scene.position.z };
        } else if (row.body && Number.isFinite(row.body.x) && Number.isFinite(row.body.z)) {
          opPosForSeats = { x: row.body.x, z: row.body.z };
        }
        continue;
      }
      const sp = (row.body && typeof row.body.spot === 'string' && row.body.spot) || 'centre';
      if (!bySpot.has(sp)) bySpot.set(sp, []);
      bySpot.get(sp).push(row.member);
    }

    // For discrete chair spots (worktable), assign residents to free chairs not
    // occupied by the operator, keeping each resident's existing chair stable.
    const worktableSeats = COMMONS_SPOTS.worktable && COMMONS_SPOTS.worktable.seats;
    const assignedWorktableSeat = new Map();
    if (worktableSeats && bySpot.has('worktable')) {
      const wtIds = [...bySpot.get('worktable')].sort();
      const taken = new Set();
      if (opPosForSeats) {
        worktableSeats.forEach((s, i) => {
          if (Math.hypot(s.x - opPosForSeats.x, s.z - opPosForSeats.z) < 0.50) taken.add(i);
        });
      }
      // Pass 1: preserve any resident's currently occupied chair if still free
      for (const id of wtIds) {
        const cur = this.avatars.get(id);
        if (cur && Number.isInteger(cur._chairIdx) && !taken.has(cur._chairIdx)) {
          assignedWorktableSeat.set(id, cur._chairIdx);
          taken.add(cur._chairIdx);
        }
      }
      // Pass 2: assign remaining residents to the first available free chair
      for (const id of wtIds) {
        if (assignedWorktableSeat.has(id)) continue;
        let pick = 0;
        for (let i = 0; i < worktableSeats.length; i++) {
          if (!taken.has(i)) { pick = i; break; }
        }
        assignedWorktableSeat.set(id, pick);
        taken.add(pick);
      }
    }

    // Mount new arrivals and update targets for every present avatar.
    for (const row of list) {
      const id = row.member;
      if (!id) continue;
      let entry = this.avatars.get(id);
      const body = row.body && typeof row.body === 'object' ? row.body : {};
      const spot = (typeof body.spot === 'string' && body.spot) || 'centre';
      let anchor = resolveSpotAnchor(spot, bySpot.get(spot) || [id], id, body);
      if (spot === 'worktable' && assignedWorktableSeat.has(id) && worktableSeats) {
        const sIdx = assignedWorktableSeat.get(id);
        const s = worktableSeats[sIdx];
        const standingExplicit = body && body.posture === 'standing';
        anchor = {
          x: s.x,
          z: s.z,
          facing: !standingExplicit ? s.facing : (Number.isFinite(body.facing) ? body.facing : s.facing),
          seat: true,
          chairIdx: sIdx,
        };
      }

      if (!entry) {
        entry = this._createEntry(id, row.name || id, anchor, body);
        if (Number.isInteger(anchor.chairIdx)) entry._chairIdx = anchor.chairIdx;
        this.avatars.set(id, entry);
        this._loadVrm(entry);
      } else {
        entry.name = row.name || entry.name;
        entry.body = body;
        entry._chairIdx = Number.isInteger(anchor.chairIdx) ? anchor.chairIdx : null;
        const holdLocal = (id === this.operatorId) && (this.firstPerson || performance.now() < this._localMoveUntil);
        if (!holdLocal) {
          const movedTarget = Math.hypot(anchor.x - entry.targetPos.x, anchor.z - entry.targetPos.z) > 0.08;
          if (movedTarget) entry._walkSettled = false;
          entry.targetPos.set(anchor.x, 0, anchor.z);
          entry.targetFacing = anchor.facing;
          entry.seated = (id === this.operatorId)
            ? body.posture === 'sitting'
            : (anchor.seat && body.posture !== 'standing');
          entry.posture = typeof body.posture === 'string' ? body.posture : 'standing';
          if (movedTarget && entry.vrm) {
            entry.waypoints = findRoomPath(
              { x: entry.vrm.scene.position.x, z: entry.vrm.scene.position.z },
              { x: anchor.x, z: anchor.z },
              { seated: entry.seated }
            );
          }
        }
        entry.faceName = typeof body.face === 'string' ? body.face : 'neutral';
        entry.faceStrength = Number.isFinite(body.strength) ? body.strength : 0;
        entry.gazeTarget = typeof body.gaze === 'string' ? body.gaze : null;
        entry.thinking = isAvatarThinking(id, body, this.operatorId);
        if (entry.thoughtEl) entry.thoughtEl.setAttribute('aria-label', `${entry.name} is thinking`);
      }

      // Refresh live wearing.json + perform_n without rejoin (~1s live outfit update).
      const wearingSig = typeof body.wearing === 'string' ? body.wearing : '';
      const now = performance.now();
      if (!entry.wearingFetching && (wearingSig !== entry.lastWearingSig || now - entry.lastWearingPoll > 1200)) {
        entry.lastWearingSig = wearingSig;
        entry.lastWearingPoll = now;
        this._pollWearing(entry);
      }
    }
  }

  _createEntry(memberId, name, anchor, body) {
    let thoughtEl = null;
    if (this.labelsEl && typeof document !== 'undefined' && memberId !== this.operatorId) {
      thoughtEl = document.createElement('div');
      thoughtEl.className = 'r3d-thought';
      thoughtEl.setAttribute('aria-label', `${name} is thinking`);
      thoughtEl.innerHTML = '<span></span><span></span><span></span>';
      this.labelsEl.appendChild(thoughtEl);
    }
    const seated = (memberId === this.operatorId)
      ? body.posture === 'sitting'
      : (anchor.seat && body.posture !== 'standing');
    const startPt = seated ? { x: anchor.x, z: anchor.z } : resolveObstacleCollisions(anchor.x, anchor.z, { seated: false });
    const beam = this.running ? this._createBeamEffect(startPt.x, startPt.z) : null;
    return {
      memberId,
      name,
      body,
      vrm: null,
      mixer: null,
      loading: true,
      beamingIn: Boolean(beam),
      beam,
      disposed: false,
      targetPos: new THREE.Vector3(startPt.x, 0, startPt.z),
      waypoints: [],
      targetFacing: anchor.facing,
      posture: typeof body.posture === 'string' ? body.posture : 'standing',
      seatDrop: -0.38,
      seated,
      faceName: typeof body.face === 'string' ? body.face : 'neutral',
      faceStrength: Number.isFinite(body.strength) ? body.strength : 0,
      gazeTarget: typeof body.gaze === 'string' ? body.gaze : null,
      headGlanceYaw: 0,
      headTiltX: 0,
      walkBlend: 0,
      walkPhase: 0,
      idlePhase: Math.random() * Math.PI * 2,
      stanceA: 0,
      stanceB: 0,
      stanceMix: 1,
      nextStanceAt: performance.now() + 8000 + Math.random() * 10000,
      // VRM animation clip actions (idle pool + walk loop)
      locoClipsRequested: false,
      walkAction: null,
      idleActions: [],
      activeLocoAction: null,
      locoMode: 'none', // 'none' | 'idle' | 'walk' | 'seated'
      nextIdleClipAt: performance.now() + 14000 + Math.random() * 12000,
      breathPhase: Math.random() * Math.PI * 2,
      nextBlink: 2 + Math.random() * 3,
      blinkUntil: 0,
      speakUntil: 0,
      mouth: 0,
      thinking: isAvatarThinking(memberId, body, this.operatorId),
      thoughtEl,
      // Wardrobe atomic-swap state
      wearingInitialized: false,
      wearingFetching: false,
      lastWearingSig: null,
      lastWearingPoll: 0,
      wearingEpoch: 0,
      activePieceIds: [],
      vrmBones: new Map(),
      baseBoneNames: new Set(),
      loadedGarments: new Map(), // pieceId -> { objs, joints, grafted, colliders }
      basePieces: [],
      lastPerformN: -1,
    };
  }

  _createBeamEffect(x, z) {
    const group = new THREE.Group();
    group.position.set(x, 0, z);

    const cylGeo = new THREE.CylinderGeometry(0.42, 0.42, 2.05, 24, 1, true);
    const cylMat = new THREE.MeshBasicMaterial({
      color: 0x7cc4ff,
      transparent: true,
      opacity: 0.22,
      blending: THREE.AdditiveBlending,
      depthWrite: false,
      side: THREE.DoubleSide,
    });
    const cyl = new THREE.Mesh(cylGeo, cylMat);
    cyl.position.y = 1.025;
    group.add(cyl);

    const ringGeo = new THREE.RingGeometry(0.32, 0.46, 28);
    ringGeo.rotateX(-Math.PI / 2);
    const ringMat = new THREE.MeshBasicMaterial({
      color: 0xa8e0ff,
      transparent: true,
      opacity: 0.65,
      blending: THREE.AdditiveBlending,
      depthWrite: false,
      side: THREE.DoubleSide,
    });
    const ring = new THREE.Mesh(ringGeo, ringMat);
    ring.position.y = 0.015;
    group.add(ring);

    const count = 120;
    const positions = new Float32Array(count * 3);
    const seeds = new Float32Array(count * 3); // [angle, radius, heightPhase]
    for (let i = 0; i < count; i++) {
      const ang = Math.random() * Math.PI * 2;
      const rad = 0.12 + Math.random() * 0.34;
      const hp = Math.random();
      seeds[i * 3] = ang;
      seeds[i * 3 + 1] = rad;
      seeds[i * 3 + 2] = hp;
      positions[i * 3] = Math.cos(ang) * rad;
      positions[i * 3 + 1] = hp * 2.05;
      positions[i * 3 + 2] = Math.sin(ang) * rad;
    }
    const ptsGeo = new THREE.BufferGeometry();
    ptsGeo.setAttribute('position', new THREE.BufferAttribute(positions, 3));
    const ptsMat = new THREE.PointsMaterial({
      color: 0xc8ecff,
      size: 0.048,
      transparent: true,
      opacity: 0.9,
      blending: THREE.AdditiveBlending,
      depthWrite: false,
    });
    const points = new THREE.Points(ptsGeo, ptsMat);
    group.add(points);

    this.scene.add(group);
    return {
      group, cyl, cylGeo, cylMat, ring, ringGeo, ringMat, points, ptsGeo, ptsMat, seeds,
      count, phase: 0, fadeStart: 0, fading: false,
    };
  }

  _revealFromBeam(entry) {
    if (!entry || entry.disposed || !entry.beamingIn) return;
    entry.beamingIn = false;
    if (entry.vrm && entry.vrm.scene && !(this.firstPerson && entry.memberId === this.operatorId)) {
      entry.vrm.scene.visible = true;
    }
    const activeSet = new Set(entry.activePieceIds || []);
    for (const [pid, rec] of entry.loadedGarments.entries()) {
      const on = activeSet.has(pid) && !(this.firstPerson && entry.memberId === this.operatorId);
      for (const o of rec.objs || []) o.visible = on;
    }
    if (entry.beam && !entry.beam.fading) {
      entry.beam.fading = true;
      entry.beam.fadeStart = performance.now();
    }
  }

  _disposeBeam(entry) {
    const b = entry && entry.beam;
    if (!b) return;
    if (b.group && b.group.parent) b.group.parent.remove(b.group);
    b.cylGeo.dispose();
    b.cylMat.dispose();
    b.ringGeo.dispose();
    b.ringMat.dispose();
    b.ptsGeo.dispose();
    b.ptsMat.dispose();
    entry.beam = null;
  }

  async _fetchAnimJson(clipName) {
    if (this._animJsonCache.has(clipName)) return this._animJsonCache.get(clipName);
    const donor = [...this.avatars.keys()].find((id) => id !== this.operatorId);
    if (!donor) return null;
    const p = (async () => {
      try {
        const r = await fetch(this.assetUrl(donor, 'anims/' + encodeURIComponent(clipName + '.json')));
        if (!r.ok) return null;
        return await r.json();
      } catch (_) {
        return null;
      }
    })();
    this._animJsonCache.set(clipName, p);
    const res = await p;
    if (!res) this._animJsonCache.delete(clipName);
    return res;
  }

  async _ensureLocomotionClips(entry) {
    if (!entry || entry.disposed || !entry.vrm || !entry.mixer || entry.locoClipsRequested) return;
    const donor = [...this.avatars.keys()].find((id) => id !== this.operatorId);
    if (!donor) return; // wait until a fleet avatar is present to serve shared anim JSONs
    entry.locoClipsRequested = true;
    try {
      const walkJson = await this._fetchAnimJson(WALK_CLIP);
      if (walkJson && !entry.disposed && entry.vrm && entry.mixer) {
        const clip = buildClipFromJson(entry.vrm, walkJson);
        if (clip) {
          const act = entry.mixer.clipAction(clip);
          act.setLoop(THREE.LoopRepeat, Infinity);
          entry.walkAction = act;
        }
      }
      for (const name of IDLE_CLIPS) {
        const j = await this._fetchAnimJson(name);
        if (!j || entry.disposed || !entry.vrm || !entry.mixer) continue;
        const clip = buildClipFromJson(entry.vrm, j);
        if (clip) {
          const act = entry.mixer.clipAction(clip);
          act.setLoop(THREE.LoopRepeat, Infinity);
          entry.idleActions.push(act);
        }
      }
    } catch (_) {
      // fall back cleanly to procedural stances
    }
  }

  _updateLocomotionAnim(entry, walking, seated, now) {
    if (!entry.vrm || !entry.mixer) return false;
    if (!entry.locoClipsRequested) this._ensureLocomotionClips(entry);
    if (seated) {
      if (entry.activeLocoAction) {
        entry.activeLocoAction.fadeOut(0.25);
        entry.activeLocoAction = null;
      }
      entry.locoMode = 'seated';
      return false;
    }
    if (walking && entry.walkAction) {
      if (entry.locoMode !== 'walk') {
        const prev = entry.activeLocoAction;
        entry.walkAction.reset().setEffectiveWeight(1).fadeIn(0.2).play();
        if (prev && prev !== entry.walkAction) prev.fadeOut(0.2);
        entry.activeLocoAction = entry.walkAction;
        entry.locoMode = 'walk';
      }
      return true;
    }
    if (!walking && entry.idleActions.length > 0) {
      const needSwitch = entry.locoMode !== 'idle' || now > entry.nextIdleClipAt;
      if (needSwitch) {
        const prev = entry.activeLocoAction;
        const pool = entry.idleActions.length > 1 && prev
          ? entry.idleActions.filter((a) => a !== prev)
          : entry.idleActions;
        const next = pool[Math.floor(Math.random() * pool.length)];
        next.reset().setEffectiveWeight(1).fadeIn(entry.locoMode === 'walk' ? 0.3 : 0.85).play();
        if (prev && prev !== next) prev.fadeOut(entry.locoMode === 'walk' ? 0.28 : 0.85);
        entry.activeLocoAction = next;
        entry.locoMode = 'idle';
        entry.nextIdleClipAt = now + 16000 + Math.random() * 12000;
      }
      return true;
    }
    return false;
  }

  async _loadVrm(entry) {
    try {
      const gltf = await this.vrmLoader.loadAsync(this.assetUrl(entry.memberId, 'model.vrm'));
      if (entry.disposed) return;
      const vrm = gltf.userData.vrm;
      if (!vrm) return;
      VRMUtils.removeUnnecessaryVertices(gltf.scene);
      VRMUtils.rotateVRM0(vrm);
      softenMToon(vrm.scene);
      shellsInFront(vrm.scene);
      // Hide all baked-in Outfit_* meshes immediately (keep only Outfit_Base_* until
      // wearing.json resolves) so stacked outfits never flash on first frame.
      const baseOnly = new Set();
      vrm.scene.traverse((o) => {
        if (o.name && /^Outfit_Base_/.test(o.name)) baseOnly.add(o.name);
      });
      hideOutfitMeshes(vrm.scene, baseOnly);
      entry.vrmBones = collectVrmBones(vrm.scene);
      entry.baseBoneNames = new Set(entry.vrmBones.keys());
      // Compute avatar-specific seated hip drop so feet rest squarely on floor y=0.
      vrm.scene.updateMatrixWorld(true);
      const bY = (n) => {
        const b = vrm.humanoid && vrm.humanoid.getNormalizedBoneNode(n);
        return b ? b.getWorldPosition(new THREE.Vector3()).y : null;
      };
      const hipsY = bY('hips'), uLegY = bY('leftUpperLeg'), lLegY = bY('leftLowerLeg'), footY = bY('leftFoot');
      if (hipsY !== null && lLegY !== null && footY !== null) {
        const shinLen = Math.max(0.32, Math.abs(lLegY - footY));
        const footH = Math.max(0.05, footY);
        const hipAboveSeat = uLegY !== null ? Math.max(0.06, hipsY - uLegY + 0.04) : 0.09;
        const targetHipY = shinLen + footH + hipAboveSeat;
        entry.seatDrop = Math.min(-0.18, Math.max(-0.52, targetHipY - hipsY));
      }
      vrm.scene.position.copy(entry.targetPos);
      vrm.scene.rotation.y = entry.targetFacing;
      if (entry.beamingIn) vrm.scene.visible = false;
      applyIdleArms(vrm, entry.seated);
      this.scene.add(vrm.scene);
      entry.vrm = vrm;
      entry.mixer = new THREE.AnimationMixer(vrm.scene);
      entry.loading = false;
      this._ensureLocomotionClips(entry);
      this._pollWearing(entry);
    } catch (e) {
      entry.loading = false;
      this._disposeBeam(entry);
      console.warn('[room-3d] failed to load VRM for', entry.memberId, e && e.message);
    }
  }

  async _pollWearing(entry) {
    if (entry.disposed || !entry.vrm) return;
    entry.wearingFetching = true;
    try {
      const r = await fetch(this.assetUrl(entry.memberId, 'wearing.json') + '?t=' + Date.now(), { cache: 'no-store' });
      if (!r.ok || entry.disposed) return;
      const data = await r.json();
      if (entry.disposed) return;

      // Apply bust scale if present
      if (Number.isFinite(data.bust) && entry.vrm) {
        const s = Math.max(0.8, Math.min(1.4, data.bust));
        for (const n of ['J_Sec_L_Bust1', 'J_Sec_R_Bust1']) {
          const b = entry.vrm.scene.getObjectByName(n);
          if (b) { b.scale.setScalar(s); b.updateMatrix(); }
        }
      }

      // Live performance clip trigger when perform_n advances
      if (Number.isInteger(data.perform_n) && data.perform_n > entry.lastPerformN) {
        const prev = entry.lastPerformN;
        entry.lastPerformN = data.perform_n;
        if (prev >= 0 && typeof data.last_perform === 'string' && data.last_perform) {
          this._playClip(entry, data.last_perform);
        }
      }

      entry.basePieces = Array.isArray(data.base) ? data.base : [];
      const hideNodes = Array.isArray(data.hide_nodes) ? data.hide_nodes.filter((n) => typeof n === 'string' && n) : [];
      await this.applyWearingAtomic(entry, Array.isArray(data.pieces) ? data.pieces : [], hideNodes);
    } catch (_) {
      // ignore transient poll failures
    } finally {
      entry.wearingFetching = false;
      if (entry.beamingIn && entry.vrm) this._revealFromBeam(entry);
    }
  }

  /**
   * Angel #262 atomic outfit swap: preload every newly-worn GLB off-scene first,
   * then flip old/new garment visibility and base-body coverage in one synchronous step
   * so no frame ever shows a half-dressed intermediate state.
   */
  async applyWearingAtomic(entry, nextPieces, hideNodes = []) {
    if (!entry.vrm || entry.disposed) return;
    const plan = planAtomicOutfitSwap(entry.activePieceIds, nextPieces);
    const hideKey = [...hideNodes].sort().join(',');
    if (entry.wearingInitialized && !plan.changed && entry.lastHideNodesKey === hideKey) return;

    const epoch = ++entry.wearingEpoch;

    // 1. Preload all newly required GLB pieces off-scene in parallel.
    await Promise.all(plan.toAdd.map(async (piece) => {
      if (!piece.file) return;
      if (entry.loadedGarments.has(piece.id)) return;
      try {
        const gltf = await this.glbLoader.loadAsync(this.assetUrl(entry.memberId, 'wardrobe/' + encodeURIComponent(piece.file)));
        if (entry.disposed || entry.wearingEpoch !== epoch) return;
        const rec = bindGarmentToAvatar(entry, gltf, this.scene);
        entry.loadedGarments.set(piece.id, rec);
      } catch (e) {
        console.warn('[room-3d] piece load failed', entry.memberId, piece.file, e && e.message);
      }
    }));

    if (entry.disposed || entry.wearingEpoch !== epoch) return;

    // 2. Single synchronous visibility flip: hide removed, show all active, update base coverage.
    for (const oldId of plan.toRemove) {
      const rec = entry.loadedGarments.get(oldId);
      if (rec) for (const o of rec.objs) o.visible = false;
    }
    const nextSet = new Set(plan.nextIds);
    for (const [pid, rec] of entry.loadedGarments.entries()) {
      const on = nextSet.has(pid) && !entry.beamingIn;
      for (const o of rec.objs) o.visible = on;
    }

    // Collect every baked-in VRM mesh node that should be visible right now:
    // currently-worn node/meshes pieces + uncovered base pieces.
    // Every other Outfit_*/Shirt/Skirt mesh inside the VRM stays hidden.
    const keepNodes = new Set();
    for (const p of nextPieces) {
      if (typeof p.node === 'string' && p.node) keepNodes.add(p.node);
      if (Array.isArray(p.meshes)) {
        for (const mName of p.meshes) if (typeof mName === 'string' && mName) keepNodes.add(mName);
      }
    }
    const covered = new Set(plan.coveredRegions);
    for (const bp of entry.basePieces) {
      const hideBase = Array.isArray(bp.regions) && bp.regions.some((r) => covered.has(r));
      if (hideBase) continue;
      if (typeof bp.node === 'string' && bp.node) keepNodes.add(bp.node);
      if (Array.isArray(bp.meshes)) {
        for (const mName of bp.meshes) if (typeof mName === 'string' && mName) keepNodes.add(mName);
      }
    }
    hideOutfitMeshes(entry.vrm.scene, keepNodes);

    // Toggle non-Outfit_ baked nodes (e.g. Glasses): show worn ones, hide unworn ones.
    const hideSet = new Set(hideNodes);
    if (keepNodes.size > 0 || hideSet.size > 0) {
      entry.vrm.scene.traverse((o) => {
        if (!o.name || SHELLS.test(o.name)) return;
        if (keepNodes.has(o.name)) o.visible = true;
        else if (hideSet.has(o.name)) o.visible = false;
      });
    }

    entry.wearingInitialized = true;
    entry.activePieceIds = plan.nextIds;
    entry.lastHideNodesKey = hideKey;
  }

  async _playClip(entry, clipName) {
    if (!entry.vrm || !entry.mixer || entry.disposed) return;
    try {
      const clean = clipName.replace(/\.json$/i, '');
      const r = await fetch(this.assetUrl(entry.memberId, 'anims/' + encodeURIComponent(clean + '.json')));
      if (!r.ok || entry.disposed) return;
      const clip = buildClipFromJson(entry.vrm, await r.json());
      if (!clip || entry.disposed) return;
      const action = entry.mixer.clipAction(clip);
      action.reset();
      action.setLoop(THREE.LoopOnce, 1);
      action.clampWhenFinished = false;
      action.fadeIn(0.25).play();
    } catch (_) {
      // ignore missing clips
    }
  }

  pulseSpeech(memberId, text = '') {
    const entry = this.avatars.get(memberId);
    if (!entry) return;
    const ms = Math.max(1400, Math.min(8000, (String(text).length || 20) * 55));
    entry.speakUntil = performance.now() + ms;
  }

  focusAvatar(memberId) {
    const entry = this.avatars.get(memberId);
    if (!entry || !entry.vrm) return false;
    const p = entry.vrm.scene.position;
    this.controls.target.set(p.x, p.y + 1.05, p.z);
    this.controls.update();
    return true;
  }

  _updateWallVisibility(camPos = this.camera.position) {
    if (!this.roomProps || !Array.isArray(this.roomProps.walls)) return;
    for (const w of this.roomProps.walls) {
      w.obj.visible = !isWallObstructingCamera(camPos, w.def);
    }
  }

  /**
   * Render a room-routed mirror snapshot of MEMBERID directly inside the live 3D
   * room scene so the room mirror matches the room view (v3-baw.4.4).
   */
  mirror(memberId, view = 'front') {
    const entry = this.avatars.get(memberId);
    if (!entry || !entry.vrm) return null;
    const pos = entry.vrm.scene.position;
    const facing = entry.vrm.scene.rotation.y;
    const spec = computeRoomMirrorCamera(pos, facing, view);

    const saved = {
      pos: this.camera.position.clone(),
      target: this.controls.target.clone(),
      aspect: this.camera.aspect,
      size: this.renderer.getSize(new THREE.Vector2()),
    };
    try {
      this.renderer.setSize(spec.width, spec.height, false);
      this.camera.aspect = spec.width / spec.height;
      this.camera.updateProjectionMatrix();
      this.camera.position.set(spec.position.x, spec.position.y, spec.position.z);
      this.camera.lookAt(spec.target.x, spec.target.y, spec.target.z);
      this._updateWallVisibility(this.camera.position);
      this.renderer.render(this.scene, this.camera);
      return this.renderer.domElement.toDataURL('image/jpeg', 0.88);
    } finally {
      this.renderer.setSize(saved.size.x, saved.size.y, false);
      this.camera.aspect = saved.aspect;
      this.camera.updateProjectionMatrix();
      this.camera.position.copy(saved.pos);
      this.controls.target.copy(saved.target);
      this.controls.update();
      this._updateWallVisibility(this.camera.position);
    }
  }

  /**
   * Project every other present avatar and major room landmark through the active
   * first-person eye camera to produce exact-3D grounded recognition ("in_view").
   */
  _collectInView(memberId) {
    const self = this.avatars.get(memberId);
    if (!self || !self.vrm) return [];
    const selfPos = self.vrm.scene.position;
    this.camera.updateMatrixWorld(true);
    const people = [];
    for (const [id, other] of this.avatars) {
      if (id === memberId || !other.vrm) continue;
      const p = other.vrm.scene.position;
      const chest = new THREE.Vector3(p.x, p.y + (other.seated ? 0.88 : 1.22), p.z);
      const dist = Math.hypot(p.x - selfPos.x, p.z - selfPos.z);
      chest.project(this.camera);
      if (chest.z > -1 && chest.z < 1 && Math.abs(chest.x) <= 1.05 && Math.abs(chest.y) <= 1.08) {
        people.push({
          kind: 'person',
          member: id,
          name: other.name || id,
          role: id === this.operatorId ? 'operator' : 'peer',
          zone: classifyFrameZone(chest.x),
          distance_m: Math.round(dist * 10) / 10,
          posture: other.seated ? 'sitting' : 'standing',
          orientation: describeRelativeOrientation(selfPos, p, other.vrm.scene.rotation.y),
        });
      }
    }
    people.sort((a, b) => a.distance_m - b.distance_m);

    const objects = [];
    for (const lm of ROOM_LANDMARKS) {
      const v = new THREE.Vector3(lm.x, lm.y, lm.z);
      const dist = Math.hypot(lm.x - selfPos.x, lm.z - selfPos.z);
      v.project(this.camera);
      if (v.z > -1 && v.z < 1 && Math.abs(v.x) <= 1.0 && Math.abs(v.y) <= 1.05) {
        objects.push({
          kind: 'object',
          id: lm.id,
          label: lm.label,
          zone: classifyFrameZone(v.x),
          distance_m: Math.round(dist * 10) / 10,
        });
      }
    }
    objects.sort((a, b) => a.distance_m - b.distance_m);
    return [...people, ...objects.slice(0, 6)];
  }

  /**
   * On-demand first-person eye look from MEMBERID's head bone looking along
   * facing + headGlanceYaw (Embodied Senses Slice 2; never background streaming).
   * Returns { jpeg, inView } where inView is the exact-3D frustum recognition list.
   */
  firstPersonLook(memberId) {
    const entry = this.avatars.get(memberId);
    if (!entry || !entry.vrm) return null;
    entry.vrm.scene.updateMatrixWorld(true);
    const head = entry.vrm.humanoid && entry.vrm.humanoid.getNormalizedBoneNode('head');
    if (head) head.getWorldPosition(_tmpV);
    else _tmpV.set(entry.vrm.scene.position.x, entry.vrm.scene.position.y + 1.5, entry.vrm.scene.position.z);

    const otherHeads = [];
    const peerPos = new THREE.Vector3();
    for (const [id, other] of this.avatars) {
      if (id === memberId || !other || !other.vrm) continue;
      other.vrm.scene.updateMatrixWorld(true);
      const oHead = other.vrm.humanoid && other.vrm.humanoid.getNormalizedBoneNode('head');
      if (oHead) oHead.getWorldPosition(peerPos);
      else peerPos.set(other.vrm.scene.position.x, other.vrm.scene.position.y + 1.5, other.vrm.scene.position.z);
      otherHeads.push({ id, x: peerPos.x, y: peerPos.y + 0.05, z: peerPos.z });
    }

    const spec = computeFirstPersonEyeCamera(_tmpV, entry.vrm.scene.rotation.y, entry.headGlanceYaw || 0, otherHeads);
    const saved = {
      pos: this.camera.position.clone(),
      target: this.controls.target.clone(),
      aspect: this.camera.aspect,
      fov: this.camera.fov,
      near: this.camera.near,
      size: this.renderer.getSize(new THREE.Vector2()),
      vrmVis: entry.vrm.scene.visible,
      garmentVis: [],
      peerVis: [],
    };
    try {
      entry.vrm.scene.visible = false;
      for (const rec of entry.loadedGarments.values()) {
        for (const o of rec.objs || []) {
          saved.garmentVis.push([o, o.visible]);
          o.visible = false;
        }
      }
      for (const hideId of spec.hideMemberIds || []) {
        const peer = this.avatars.get(hideId);
        if (!peer || !peer.vrm) continue;
        saved.peerVis.push([peer.vrm.scene, peer.vrm.scene.visible]);
        peer.vrm.scene.visible = false;
        for (const rec of peer.loadedGarments.values()) {
          for (const o of rec.objs || []) {
            saved.peerVis.push([o, o.visible]);
            o.visible = false;
          }
        }
      }
      this.renderer.setSize(spec.width, spec.height, false);
      this.camera.aspect = spec.width / spec.height;
      this.camera.fov = spec.fov;
      this.camera.near = spec.near || 0.12;
      this.camera.updateProjectionMatrix();
      this.camera.position.set(spec.position.x, spec.position.y, spec.position.z);
      this.camera.lookAt(spec.target.x, spec.target.y, spec.target.z);
      const inView = this._collectInView(memberId);
      this._updateWallVisibility(this.camera.position);
      this.renderer.render(this.scene, this.camera);
      return { jpeg: this.renderer.domElement.toDataURL('image/jpeg', 0.88), inView };
    } finally {
      entry.vrm.scene.visible = saved.vrmVis;
      for (const [o, vis] of saved.garmentVis) o.visible = vis;
      for (const [o, vis] of saved.peerVis) o.visible = vis;
      this.renderer.setSize(saved.size.x, saved.size.y, false);
      this.camera.aspect = saved.aspect;
      this.camera.fov = saved.fov;
      this.camera.near = saved.near;
      this.camera.updateProjectionMatrix();
      this.camera.position.copy(saved.pos);
      this.controls.target.copy(saved.target);
      this.controls.update();
      this._updateWallVisibility(this.camera.position);
    }
  }

  firstPersonView(memberId) {
    const res = this.firstPersonLook(memberId);
    return res ? res.jpeg : null;
  }

  unmountAvatar(memberId) {
    const entry = this.avatars.get(memberId);
    if (!entry) return;
    entry.disposed = true;
    this._disposeBeam(entry);
    for (const rec of entry.loadedGarments.values()) {
      for (const o of rec.objs || []) {
        if (o.parent) o.parent.remove(o);
      }
      if (entry.vrm && entry.vrm.springBoneManager && typeof entry.vrm.springBoneManager.removeJoint === 'function') {
        for (const j of rec.joints || []) entry.vrm.springBoneManager.removeJoint(j);
      }
      for (const g of rec.grafted || []) {
        if (g.parent) g.parent.remove(g);
      }
      for (const c of rec.colliders || []) {
        if (c.parent) c.parent.remove(c);
      }
    }
    entry.loadedGarments.clear();
    if (entry.vrm && entry.vrm.scene) {
      this.scene.remove(entry.vrm.scene);
    }
    if (entry.thoughtEl && entry.thoughtEl.parentNode) {
      entry.thoughtEl.parentNode.removeChild(entry.thoughtEl);
    }
    this.avatars.delete(memberId);
    this._lastRenderedStates.delete(memberId);
  }

  snapshot() {
    return [...this.avatars.values()].map((e) => ({
      memberId: e.memberId,
      name: e.name,
      loaded: Boolean(e.vrm),
      activePieces: [...e.activePieceIds],
      pos: e.vrm ? e.vrm.scene.position.toArray() : [e.targetPos.x, 0, e.targetPos.z],
      facing: e.vrm ? e.vrm.scene.rotation.y : e.targetFacing,
    }));
  }

  pickFloorAtClientPoint(clientX, clientY) {
    const rect = this.canvas.getBoundingClientRect();
    if (!rect.width || !rect.height) return null;
    const ndc = new THREE.Vector2(
      ((clientX - rect.left) / rect.width) * 2 - 1,
      -((clientY - rect.top) / rect.height) * 2 + 1
    );
    this.raycaster.setFromCamera(ndc, this.camera);
    const hit = new THREE.Vector3();
    if (!this.raycaster.ray.intersectPlane(this._floorPlane, hit)) return null;
    if (Math.abs(hit.x) > 2.35 || Math.abs(hit.z) > 2.15) return null;
    return clampRoomWalkPoint(hit.x, hit.z);
  }

  _emitOperatorPose(force = false) {
    if (!this.onOperatorPose) return;
    const entry = this.avatars.get(this.operatorId);
    if (!entry) return;
    const now = performance.now();
    if (!force && now - this._lastPosePush < 450) return;
    this._lastPosePush = now;
    this._fpMovedSincePush = false;
    const pos = entry.vrm ? entry.vrm.scene.position : entry.targetPos;
    const x = Number((entry.targetPos ? entry.targetPos.x : pos.x).toFixed(3));
    const z = Number((entry.targetPos ? entry.targetPos.z : pos.z).toFixed(3));
    const facing = Number((this.firstPerson ? this._fpYaw : entry.targetFacing).toFixed(3));
    const posture = entry.seated ? 'sitting' : 'standing';
    const spot = nearestCommonsSpot(x, z);
    this.onOperatorPose({ x, z, facing, posture, spot });
  }

  walkOperatorTo(x, z) {
    const entry = this.avatars.get(this.operatorId);
    if (!entry) return false;
    const pt = resolveObstacleCollisions(x, z, { seated: false });
    const cur = entry.vrm ? entry.vrm.scene.position : entry.targetPos;
    const dx = pt.x - cur.x;
    const dz = pt.z - cur.z;
    const facing = Math.hypot(dx, dz) > 0.05 ? Math.atan2(dx, dz) : entry.targetFacing;
    entry.targetPos.set(pt.x, 0, pt.z);
    entry.targetFacing = facing;
    entry._walkSettled = false;
    entry.seated = false;
    entry.posture = 'standing';
    entry.waypoints = findRoomPath({ x: cur.x, z: cur.z }, { x: pt.x, z: pt.z }, { seated: false });
    let pathLen = 0, prev = cur;
    for (const wp of entry.waypoints) { pathLen += Math.hypot(wp.x - prev.x, wp.z - prev.z); prev = wp; }
    this._localMoveUntil = performance.now() + Math.max(2600, Math.round((pathLen / 1.1) * 1000) + 1200);
    if (this._walkMarker) {
      this._walkMarker.position.set(pt.x, 0.012, pt.z);
      this._walkMarker.visible = true;
      this._walkMarkerUntil = performance.now() + 900;
    }
    this._emitOperatorPose(true);
    return true;
  }

  toggleOperatorSit() {
    const entry = this.avatars.get(this.operatorId);
    if (!entry) return false;
    const nextSeated = !entry.seated;
    entry.seated = nextSeated;
    entry.posture = nextSeated ? 'sitting' : 'standing';
    const cur = entry.vrm ? entry.vrm.scene.position : entry.targetPos;
    if (nextSeated && nearestCommonsSpot(cur.x, cur.z) === 'couch') {
      entry.targetPos.set(-1.60, 0, Math.max(-1.35, Math.min(-0.35, cur.z)));
      entry.targetFacing = Math.PI / 2;
      if (this.firstPerson) this._fpYaw = Math.PI / 2;
    }
    this._localMoveUntil = performance.now() + 1800;
    this._emitOperatorPose(true);
    return nextSeated;
  }

  setFirstPerson(enabled) {
    const want = Boolean(enabled);
    const entry = this.avatars.get(this.operatorId);
    if (want && !entry) return false;
    if (want === this.firstPerson) return this.firstPerson;

    if (want) {
      this._fpSavedCam = {
        pos: this.camera.position.clone(),
        target: this.controls.target.clone(),
        fov: this.camera.fov,
      };
      const curPos = entry.vrm ? entry.vrm.scene.position : entry.targetPos;
      this._fpYaw = entry.vrm ? entry.vrm.scene.rotation.y : entry.targetFacing;
      this._fpPitch = 0;
      entry.targetPos.set(curPos.x, 0, curPos.z);
      this.firstPerson = true;
      this.controls.enabled = false;
      this.camera.fov = 66;
      this.camera.updateProjectionMatrix();
      if (entry.vrm && entry.vrm.scene) entry.vrm.scene.visible = false;
      if (entry.thoughtEl) entry.thoughtEl.style.display = 'none';
      if (this._walkMarker) this._walkMarker.visible = false;
    } else {
      this.firstPerson = false;
      this._fpKeys.clear();
      this._fpDrag = null;
      if (entry && entry.vrm && entry.vrm.scene) entry.vrm.scene.visible = true;
      if (this._fpSavedCam) {
        this.camera.position.copy(this._fpSavedCam.pos);
        this.controls.target.copy(this._fpSavedCam.target);
        this.camera.fov = this._fpSavedCam.fov;
        this.camera.updateProjectionMatrix();
        this._fpSavedCam = null;
      }
      this.controls.enabled = true;
      this.controls.update();
      if (this._fpMovedSincePush) this._emitOperatorPose(true);
    }
    if (this.onViewModeChange) this.onViewModeChange(this.firstPerson);
    return this.firstPerson;
  }

  toggleFirstPerson() {
    return this.setFirstPerson(!this.firstPerson);
  }

  _step(dt, t) {
    const now = performance.now();
    const rect = this.canvas.getBoundingClientRect();

    // First-person WASD + turn-key locomotion for the operator avatar
    if (this.firstPerson) {
      const op = this.avatars.get(this.operatorId);
      if (!op) {
        this.setFirstPerson(false);
      } else {
        const turnDir = (this._fpKeys.has('q') || this._fpKeys.has('arrowleft') ? 1 : 0)
                      - (this._fpKeys.has('e') || this._fpKeys.has('arrowright') ? 1 : 0);
        if (turnDir) {
          this._fpYaw += turnDir * dt * 1.9;
          this._fpMovedSincePush = true;
        }
        const curX = op.vrm ? op.vrm.scene.position.x : op.targetPos.x;
        const curZ = op.vrm ? op.vrm.scene.position.z : op.targetPos.z;
        const moved = stepFirstPersonMotion({ x: curX, z: curZ, yaw: this._fpYaw }, this._fpKeys, dt);
        if (moved.moved) {
          op.seated = false;
          op.posture = 'standing';
          op.targetPos.set(moved.x, 0, moved.z);
          if (op.vrm) {
            op.vrm.scene.position.x = moved.x;
            op.vrm.scene.position.z = moved.z;
          }
          this._fpMovedSincePush = true;
        }
        op.targetFacing = this._fpYaw;
        if (op.vrm) {
          op.vrm.scene.rotation.y = this._fpYaw;
          op.vrm.scene.visible = false;
        }
        if (this._fpMovedSincePush) this._emitOperatorPose(false);
      }
    }

    // Animate transporter beam-in cylinders (even before VRM finishes loading!)
    for (const entry of this.avatars.values()) {
      const b = entry.beam;
      if (!b) continue;
      b.phase += dt;
      const posAttr = b.ptsGeo.getAttribute('position');
      const arr = posAttr.array;
      for (let i = 0; i < b.count; i++) {
        const ang0 = b.seeds[i * 3];
        const rad = b.seeds[i * 3 + 1];
        const hp = (b.seeds[i * 3 + 2] + b.phase * 0.58) % 1;
        const ang = ang0 + b.phase * 2.1 + hp * 2.4;
        arr[i * 3] = Math.cos(ang) * rad;
        arr[i * 3 + 1] = hp * 2.05;
        arr[i * 3 + 2] = Math.sin(ang) * rad;
      }
      posAttr.needsUpdate = true;
      b.cyl.rotation.y = b.phase * 1.4;
      b.ring.scale.setScalar(0.95 + Math.sin(b.phase * 5) * 0.06);
      if (b.fading) {
        const alpha = Math.max(0, 1 - (now - b.fadeStart) / 850);
        b.cylMat.opacity = 0.22 * alpha;
        b.ringMat.opacity = 0.65 * alpha;
        b.ptsMat.opacity = 0.9 * alpha;
        if (alpha <= 0) this._disposeBeam(entry);
      } else {
        b.cylMat.opacity = 0.18 + Math.sin(b.phase * 6) * 0.05;
      }
    }

    for (const entry of this.avatars.values()) {
      if (!entry.vrm) continue;
      const root = entry.vrm.scene;

      // System-1 locomotion with obstacle detour steering & peer personal-space avoidance
      const otherAvatars = [];
      for (const other of this.avatars.values()) {
        if (other === entry || !other.vrm) continue;
        otherAvatars.push({ x: other.vrm.scene.position.x, z: other.vrm.scene.position.z });
      }
      const skipWalk = (this.firstPerson && entry.memberId === this.operatorId) || Boolean(entry._walkSettled);
      let isWalking = false;
      if (!skipWalk) {
        // Advance along A* waypoints so walking across the worktable never gets stuck
        while (entry.waypoints && entry.waypoints.length > 1) {
          const wp = entry.waypoints[0];
          if (Math.hypot(wp.x - root.position.x, wp.z - root.position.z) < 0.16) {
            entry.waypoints.shift();
          } else {
            break;
          }
        }
        const activeGoal = (entry.waypoints && entry.waypoints.length)
          ? entry.waypoints[0]
          : { x: entry.targetPos.x, z: entry.targetPos.z };
        const isFinalWp = !entry.waypoints || entry.waypoints.length <= 1;
        const prevX = root.position.x;
        const prevZ = root.position.z;
        const move = computeSystem1WalkStep(
          { x: prevX, z: prevZ },
          activeGoal,
          otherAvatars,
          dt,
          { seated: entry.seated && isFinalWp, speed: 1.35 }
        );
        root.position.x = move.x;
        root.position.z = move.z;
        const movedDist = Math.hypot(move.x - prevX, move.z - prevZ);
        isWalking = move.walking || (!isFinalWp && movedDist > 1e-4);
        // Net-progress breaker: catches BOTH stalls and high-frequency back-and-forth
        // oscillations (zero net progress over 0.55s -> settle cleanly until target changes).
        if (isWalking) {
          if (!entry._walkProgPos) {
            entry._walkProgPos = { x: root.position.x, z: root.position.z };
            entry._walkProgAt = now;
          } else if (now - entry._walkProgAt > 550) {
            const net = Math.hypot(root.position.x - entry._walkProgPos.x, root.position.z - entry._walkProgPos.z);
            if (net < 0.06) {
              isWalking = false;
              entry._walkSettled = true;
              if (entry.waypoints) entry.waypoints.length = 0;
              entry._walkProgPos = null;
              // Never freeze a seated resident floating in mid-air: seat her cleanly on her chair!
              if (entry.seated && entry.memberId !== this.operatorId) {
                root.position.x = entry.targetPos.x;
                root.position.z = entry.targetPos.z;
              }
            } else {
              entry._walkProgPos = { x: root.position.x, z: root.position.z };
              entry._walkProgAt = now;
            }
          }
        } else {
          entry._walkProgPos = null;
        }
        if (isWalking && move.walking && Number.isFinite(move.walkYaw)) {
          const diff = Math.atan2(Math.sin(move.walkYaw - root.rotation.y), Math.cos(move.walkYaw - root.rotation.y));
          root.rotation.y += diff * Math.min(1, dt * 7);
        } else {
          if (isFinalWp && entry.waypoints) entry.waypoints.length = 0;
          const diff = Math.atan2(Math.sin(entry.targetFacing - root.rotation.y), Math.cos(entry.targetFacing - root.rotation.y));
          root.rotation.y += diff * Math.min(1, dt * 4);
        }
      } else if (entry._walkSettled) {
        const diff = Math.atan2(Math.sin(entry.targetFacing - root.rotation.y), Math.cos(entry.targetFacing - root.rotation.y));
        root.rotation.y += diff * Math.min(1, dt * 4);
      }
      entry.walkBlend += ((isWalking ? 1 : 0) - entry.walkBlend) * Math.min(1, dt * 8);
      if (entry.walkBlend > 0.01) entry.walkPhase += dt * 7.8;
      entry.idlePhase += dt;
      if (!entry.seated && entry.walkBlend < 0.1) {
        if (entry.stanceMix < 1) {
          entry.stanceMix = Math.min(1, entry.stanceMix + dt * 0.55);
        } else if (now > entry.nextStanceAt) {
          entry.stanceA = entry.stanceB;
          entry.stanceB = (entry.stanceB + 1 + Math.floor(Math.random() * 2)) % 3;
          entry.stanceMix = 0;
          entry.nextStanceAt = now + 13000 + Math.random() * 11000;
        }
      }

      // Only adopt the seated pose once arrived at the chair (stand & walk while relocating!)
      const showSeated = entry.seated && !isWalking;
      entry._isWalking = isWalking;
      entry._showSeated = showSeated;
      // Seated pelvis height offset (computed per-VRM so feet touch floor cleanly)
      const seatY = showSeated ? entry.seatDrop : 0;
      root.position.y += (seatY - root.position.y) * Math.min(1, dt * 5);

      const clipDriven = this._updateLocomotionAnim(entry, isWalking, showSeated, now);
      if (!clipDriven) {
        applyIdleArms(entry.vrm, showSeated, entry.walkBlend, entry.walkPhase, entry.idlePhase, entry.stanceA, entry.stanceB, entry.stanceMix);
      }
      if (entry.mixer) entry.mixer.update(dt);

      // Breathing (fallback when not clip-driven), independent natural head turning
      // toward people OR room landmarks, listening head tilt, blinking, expressions, speech.
      entry.breathPhase += dt * 1.6;
      if (!clipDriven) {
        const spine = entry.vrm.humanoid && entry.vrm.humanoid.getNormalizedBoneNode('spine');
        if (spine) spine.rotation.x = (showSeated ? 0.20 : 0) + Math.sin(entry.breathPhase) * 0.02;
      }

      let desiredGlance = 0;
      if (entry.gazeTarget) {
        const low = entry.gazeTarget.toLowerCase();
        if (low === 'visitor' || low === 'operator') {
          const opEntry = this.avatars.get(this.operatorId);
          const vPos = opEntry && opEntry.vrm ? opEntry.vrm.scene.position : this.camera.position;
          desiredGlance = computeHeadGlanceYaw(root.position, root.rotation.y, vPos, 0.92);
        } else if (low !== 'aside' && low !== 'task' && low !== 'waypoint') {
          const targetEntry = [...this.avatars.values()].find(
            (o) => o.memberId !== entry.memberId &&
                   (o.name.toLowerCase() === low || o.memberId.toLowerCase() === low)
          );
          if (targetEntry) {
            const tPos = targetEntry.vrm ? targetEntry.vrm.scene.position : targetEntry.targetPos;
            desiredGlance = computeHeadGlanceYaw(root.position, root.rotation.y, tPos, 0.92);
          } else {
            const lm = ROOM_LANDMARKS.find((l) => l.id === low || l.label.toLowerCase() === low);
            if (lm) {
              desiredGlance = computeHeadGlanceYaw(root.position, root.rotation.y, lm, 0.92);
            }
          }
        }
      }
      entry.headGlanceYaw += (desiredGlance - entry.headGlanceYaw) * Math.min(1, dt * 5);
      const desiredTilt = entry.posture === 'listening' ? 0.05 : 0;
      entry.headTiltX += (desiredTilt - entry.headTiltX) * Math.min(1, dt * 4);
      const neck = entry.vrm.humanoid && entry.vrm.humanoid.getNormalizedBoneNode('neck');
      const head = entry.vrm.humanoid && entry.vrm.humanoid.getNormalizedBoneNode('head');
      if (neck) neck.rotation.y = entry.headGlanceYaw * 0.38;
      if (head) {
        head.rotation.y = entry.headGlanceYaw * 0.62;
        head.rotation.x = entry.headTiltX;
      }

      const em = entry.vrm.expressionManager;
      if (em) {
        if (t > entry.nextBlink) {
          entry.blinkUntil = t + 0.12;
          entry.nextBlink = t + 2.2 + Math.random() * 4;
        }
        em.setValue('blink', t < entry.blinkUntil ? 1 : 0);

        const speaking = now < entry.speakUntil;
        const targetMouth = speaking ? 0.25 + 0.45 * Math.abs(Math.sin(t * 14)) : 0;
        entry.mouth += (targetMouth - entry.mouth) * Math.min(1, dt * 16);
        em.setValue('aa', entry.mouth);

        const ep = entry.exprPulse && now < entry.exprPulse.until ? entry.exprPulse : null;
        const epFade = ep ? Math.max(0, (ep.until - now) / Math.max(1, ep.until - ep.born)) : 0;
        for (const mood of ['happy', 'relaxed', 'sad', 'surprised', 'angry']) {
          const baseVal = entry.faceName === mood ? entry.faceStrength : 0;
          const pulseVal = (ep && ep.mood === mood) ? ep.strength * epFade : 0;
          em.setValue(mood, Math.max(baseVal, pulseVal));
        }
      }

      entry.vrm.update(dt);

      // Project floating thought bubble beside/above head ONLY while thinking
      // (no constant nameplate over heads).
      if (entry.thoughtEl && rect.width > 0 && rect.height > 0) {
        if (!entry.thinking || (this.firstPerson && entry.memberId === this.operatorId)) {
          entry.thoughtEl.style.display = 'none';
        } else {
          const head = entry.vrm.humanoid && entry.vrm.humanoid.getNormalizedBoneNode('head');
          if (head) head.getWorldPosition(_tmpV);
          else _tmpV.set(root.position.x, root.position.y + 1.65, root.position.z);
          _tmpV.y += 0.24;
          _tmpV.project(this.camera);
          if (_tmpV.z < 1) {
            const sx = (_tmpV.x * 0.5 + 0.5) * rect.width;
            const sy = (-_tmpV.y * 0.5 + 0.5) * rect.height;
            entry.thoughtEl.style.display = 'inline-flex';
            entry.thoughtEl.style.transform = `translate(${Math.round(sx + 18)}px, ${Math.round(sy - 8)}px) translate(0, -100%)`;
          } else {
            entry.thoughtEl.style.display = 'none';
          }
        }
      }
    }

    // Honest rendering (Piece 1): report what was actually drawn per settled
    // resident only when spot, posture, world (x, z), or facing changes beyond
    // threshold. Checked at most once every 600ms, never per frame.
    if (this.onRenderedState && now - this._lastRenderCheckMs >= 600) {
      this._lastRenderCheckMs = now;
      const current = [];
      for (const entry of this.avatars.values()) {
        if (!entry.vrm || entry.memberId === this.operatorId || entry._isWalking) continue;
        const p = entry.vrm.scene.position;
        current.push({
          member: entry.memberId,
          spot: nearestCommonsSpot(p.x, p.z),
          posture: entry._showSeated ? 'sitting' : 'standing',
          x: p.x,
          z: p.z,
          facing: entry.vrm.scene.rotation.y,
        });
      }
      if (current.length) {
        const { changes, nextMap } = diffRenderedStates(this._lastRenderedStates, current);
        if (changes.length) {
          this._lastRenderedStates = nextMap;
          this.onRenderedState(changes);
        }
      }
    }

    // Fade click-to-walk floor target ring
    if (this._walkMarker && this._walkMarker.visible) {
      const rem = (this._walkMarkerUntil - now) / 900;
      if (rem <= 0) {
        this._walkMarker.visible = false;
      } else {
        this._walkMarker.material.opacity = Math.min(0.8, rem * 0.85);
        const s = 0.85 + (1 - rem) * 0.45;
        this._walkMarker.scale.set(s, s, s);
      }
    }

    // Live exact-3D operator bump detection (matches visible ring/bench positions even when multiple peers share a spot)
    const opEntry = this.avatars.get(this.operatorId);
    if (opEntry && !opEntry.seated) {
      const opPos = opEntry.vrm ? opEntry.vrm.scene.position : opEntry.targetPos;
      if (opPos && Number.isFinite(opPos.x) && Number.isFinite(opPos.z)) {
        const moved = this._opPrevPos ? Math.hypot(opPos.x - this._opPrevPos.x, opPos.z - this._opPrevPos.z) : 0;
        this._opPrevPos = { x: opPos.x, z: opPos.z };
        for (const other of this.avatars.values()) {
          if (other === opEntry || !other.vrm) continue;
          const p = other.vrm.scene.position;
          const d = Math.hypot(opPos.x - p.x, opPos.z - p.z);
          let st = this._opBumpState.get(other.memberId);
          if (!st) { st = { inside: false, lastMs: 0 }; this._opBumpState.set(other.memberId, st); }
          if (d > 0.64) {
            st.inside = false;
          } else if (d <= 0.58 && !st.inside && moved > 0.002 && (now - st.lastMs) > 4000) {
            st.inside = true;
            st.lastMs = now;
            const dx = opPos.x - p.x;
            const dz = opPos.z - p.z;
            const f = other.vrm.scene.rotation.y || 0;
            const len = Math.hypot(dx, dz) || 1;
            const cos = (Math.sin(f) * dx + Math.cos(f) * dz) / len;
            const part = cos < -0.35 ? 'back' : (cos > 0.35 ? 'front' : 'shoulder');
            this.showMemberContact(other.memberId, part, 'bump');
            this.pulseExpression(other.memberId, 'surprised', 0.85, 1100);
            this.stepAsideFrom(other.memberId, opPos, 0.24);
            if (this.onAvatarBump) {
              this.onAvatarBump({ memberId: other.memberId, name: other.name || other.memberId, part });
            }
          }
        }
      }
    }

    // Fade contact dots (touches and bumps) smoothly over their lifetime
    if (this._contactDots && this._contactDots.length) {
      for (let i = this._contactDots.length - 1; i >= 0; i--) {
        const d = this._contactDots[i];
        const age = (now - d.born) / d.ttlMs;
        if (age >= 1) {
          this.scene.remove(d.group);
          d.dotGeo.dispose();
          d.dotMat.dispose();
          d.ringGeo.dispose();
          d.ringMat.dispose();
          this._contactDots.splice(i, 1);
        } else {
          const ease = 1 - age;
          d.dotMat.opacity = 0.92 * ease;
          d.ringMat.opacity = 0.78 * ease * ease;
          const ds = 0.85 + age * 0.55;
          const rs = 0.75 + age * 2.1;
          d.dot.scale.setScalar(ds);
          d.ring.scale.setScalar(rs);
          d.ring.lookAt(this.camera.position);
        }
      }
    }

    if (this.atmosphere && (this._lastWinPaint < 0 || (t - this._lastWinPaint >= 0.1 && (this.atmosphere.precip !== 'none' || this.atmosphere.clouds > 0 || this.atmosphere.stars > 0)))) {
      this._paintWindow(t);
    }
    if (t - this._lastClockCheck >= 60) {
      this._lastClockCheck = t;
      this.setAtmosphere(this.atmosphereRaw);
    }

    if (this.firstPerson) {
      const op = this.avatars.get(this.operatorId);
      if (op) {
        const pos = op.vrm ? op.vrm.scene.position : op.targetPos;
        const eyeY = op.seated ? 1.12 : 1.56;
        const cosP = Math.cos(this._fpPitch);
        const lookX = pos.x + Math.sin(this._fpYaw) * cosP * 2.0;
        const lookY = eyeY + Math.sin(this._fpPitch) * 2.0;
        const lookZ = pos.z + Math.cos(this._fpYaw) * cosP * 2.0;
        this.camera.position.set(pos.x, eyeY, pos.z);
        this.camera.lookAt(lookX, lookY, lookZ);
      }
    } else {
      this.controls.update();
    }
    this._updateWallVisibility(this.camera.position);
    this.renderer.render(this.scene, this.camera);
  }

  _loop() {
    if (!this.running) return;
    requestAnimationFrame(() => this._loop());
    const dt = Math.min(0.1, this.clock.getDelta());
    this._step(dt, this.clock.elapsedTime);
  }

  dispose() {
    this.running = false;
    window.removeEventListener('resize', this._onResize);
    if (this._onPtrDown) this.canvas.removeEventListener('pointerdown', this._onPtrDown);
    if (this._onPtrMove) window.removeEventListener('pointermove', this._onPtrMove);
    if (this._onPtrUp) window.removeEventListener('pointerup', this._onPtrUp);
    if (this._onKeyDown) window.removeEventListener('keydown', this._onKeyDown);
    if (this._onKeyUp) window.removeEventListener('keyup', this._onKeyUp);
    if (this._onBlur) window.removeEventListener('blur', this._onBlur);
    for (const id of [...this.avatars.keys()]) this.unmountAvatar(id);
    for (const rec of this.pinEntries.values()) { if (rec.tex) rec.tex.dispose(); }
    this.pinEntries.clear();
    this.renderer.dispose();
  }
}

export {
  COMMONS_SPOTS,
  ROOM_WALLS,
  resolveSpotAnchor,
  planAtomicOutfitSwap,
  computeRoomMirrorCamera,
  computeHeadGlanceYaw,
  isWallObstructingCamera,
  clampRoomWalkPoint,
  nearestCommonsSpot,
  stepFirstPersonMotion,
  computeFirstPersonEyeCamera,
  computeRoomAtmosphere,
  paintRoomWindow,
  computeBulletinPinLayout,
  paintBulletinPin,
  classifyAvatarTouchPart,
};
