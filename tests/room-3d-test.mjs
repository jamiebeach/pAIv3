import test from 'node:test';
import assert from 'node:assert/strict';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import { fileURLToPath } from 'node:url';

import {
  COMMONS_SPOTS,
  ROOM_WALLS,
  resolveSpotAnchor,
  planAtomicOutfitSwap,
  computeRoomMirrorCamera,
  computeHeadGlanceYaw,
  isWallObstructingCamera,
  pushFifoToast,
  computeFirstPersonEyeCamera,
  computeRoomAtmosphere,
  computeBulletinPinLayout,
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
  WORLD_ROOMS,
  WORLD_PORTALS,
  getRoomSpec,
  roomForPoint,
  isPortalTraversable,
  isPortalSightOpen,
  makeCrossingReceipt,
} from '../web/room-3d-core.js';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const rootDir = path.resolve(__dirname, '..');

test('resolveSpotAnchor fans 3 avatars at the same spot without overlap facing inward', () => {
  const ids = ['gamma', 'alpha', 'beta'];
  const pts = ids.map((id) => resolveSpotAnchor('worktable', ids, id));

  for (let i = 0; i < pts.length; i++) {
    for (let j = i + 1; j < pts.length; j++) {
      const d = Math.hypot(pts[i].x - pts[j].x, pts[i].z - pts[j].z);
      assert.ok(d > 1.0, `expected non-overlapping worktable separation, got ${d}`);
    }
    const base = COMMONS_SPOTS.worktable;
    const dot = Math.sin(pts[i].facing) * (base.x - pts[i].x) + Math.cos(pts[i].facing) * (base.z - pts[i].z);
    assert.ok(dot > 0.5, `expected ${ids[i]} to face inward toward worktable`);
    assert.equal(pts[i].seat, true);
  }

  // Deterministic independent of occupant order
  assert.deepEqual(
    resolveSpotAnchor('couch', ['beta', 'alpha'], 'alpha'),
    resolveSpotAnchor('couch', ['alpha', 'beta'], 'alpha'),
  );

  // Couch seats always face outward into the room (+Math.PI/2) even if bodyCoords.facing points at the backrest
  const soloCouch = resolveSpotAnchor('couch', ['alpha'], 'alpha', { facing: -Math.PI / 2, posture: 'sitting' });
  assert.ok(Math.abs(soloCouch.facing - Math.PI / 2) < 1e-6, 'seated couch occupant faces outward into the room');
  assert.equal(soloCouch.seat, true);
  // Multiple couch occupants sit side-by-side along Z facing outward without overlap
  const cA = resolveSpotAnchor('couch', ['alpha', 'beta'], 'alpha', { facing: 0 });
  const cB = resolveSpotAnchor('couch', ['alpha', 'beta'], 'beta', { facing: -Math.PI });
  assert.equal(cA.x, cB.x);
  assert.ok(Math.abs(cA.z - cB.z) >= 0.45);
  assert.ok(Math.abs(cA.facing - Math.PI / 2) < 1e-6);
  assert.ok(Math.abs(cB.facing - Math.PI / 2) < 1e-6);
});

test('planAtomicOutfitSwap diffs pieces cleanly for zero half-dressed intermediate frames', () => {
  const first = planAtomicOutfitSwap([], [
    { id: 'casual-tee', file: 'casual-tee.glb', layer: 'top', regions: ['torso'] },
    { id: 'casual-jeans', file: 'casual-jeans.glb', layer: 'bottom', regions: ['legs'] },
  ]);
  assert.equal(first.changed, true);
  assert.deepEqual(first.toAdd.map((p) => p.id), ['casual-tee', 'casual-jeans']);
  assert.deepEqual(first.toRemove, []);
  assert.deepEqual(first.coveredRegions, ['legs', 'torso']);

  // No-op when same pieces remain worn
  const same = planAtomicOutfitSwap(['casual-tee', 'casual-jeans'], [
    { id: 'casual-tee', file: 'casual-tee.glb', layer: 'top', regions: ['torso'] },
    { id: 'casual-jeans', file: 'casual-jeans.glb', layer: 'bottom', regions: ['legs'] },
  ]);
  assert.equal(same.changed, false);

  // Swap to Formal + accessory: accessory doesn't hide base regions
  const swap = planAtomicOutfitSwap(['casual-tee', 'casual-jeans'], [
    { id: 'formal-coat', file: 'formal-coat.glb', layer: 'top', regions: ['torso', 'legs'] },
    { id: 'earrings', file: 'earrings.glb', layer: 'accessory', regions: ['head'] },
  ]);
  assert.equal(swap.changed, true);
  assert.deepEqual(swap.toAdd.map((p) => p.id), ['formal-coat', 'earrings']);
  assert.deepEqual(swap.toRemove.sort(), ['casual-jeans', 'casual-tee']);
  assert.deepEqual(swap.coveredRegions, ['legs', 'torso']);
});

test('computeRoomMirrorCamera frames avatar relative to live room pose and facing', () => {
  const pos = { x: -1.4, y: 0, z: 0.8 };
  const facing = Math.PI / 2; // facing +X
  const front = computeRoomMirrorCamera(pos, facing, 'front');
  assert.ok(front.position.x > pos.x + 2.0, 'front mirror stands in front of +X facing');
  assert.equal(front.target.x, pos.x);
  assert.equal(front.target.z, pos.z);

  const back = computeRoomMirrorCamera(pos, facing, 'back');
  assert.ok(back.position.x < pos.x - 2.0, 'back mirror stands behind +X facing');

  const close = computeRoomMirrorCamera(pos, facing, 'close');
  assert.equal(close.width, 768);
  assert.equal(close.height, 768);
  assert.ok(close.position.x - pos.x < front.position.x - pos.x, 'close mirror is closer than front');
});

test('web/room-3d-core.js and web/room-3d.js parse cleanly under V8 SourceTextModule', () => {
  const script = `
    const fs = require('fs'), vm = require('vm');
    for (const f of process.argv.slice(1)) {
      new vm.SourceTextModule(fs.readFileSync(f, 'utf8'), { identifier: f });
    }
  `;
  const files = [
    path.join(rootDir, 'web', 'room-3d-core.js'),
    path.join(rootDir, 'web', 'room-3d-scene.js'),
    path.join(rootDir, 'web', 'room-3d.js'),
  ];
  execFileSync(process.execPath, ['--experimental-vm-modules', '-e', script, ...files], { stdio: 'pipe' });
});

test('web/room.html sends X-PAI-Request same-origin header on room POST calls', () => {
  const html = fs.readFileSync(path.join(rootDir, 'web', 'room.html'), 'utf8');
  assert.match(html, /['"]X-PAI-Request['"]\s*:\s*['"]same-origin['"]/);
});

test('web/room-3d.js hides baked Outfit_* shells and binds GLB garments detached from VRM scene', () => {
  const src = fs.readFileSync(path.join(rootDir, 'web', 'room-3d.js'), 'utf8');
  assert.match(src, /function hideOutfitMeshes\(/);
  assert.match(src, /o\.bindMode\s*=\s*['"]detached['"]/);
  assert.doesNotMatch(src, /entry\.vrm\.scene\.add\(root\)/);
  assert.match(src, /computeHeadGlanceYaw\(/);
  assert.doesNotMatch(src, /entry\.targetFacing\s*=\s*Math\.atan2/);
});

test('computeHeadGlanceYaw clamps local glance angle without turning torso', () => {
  // Aligned straight ahead (+Z, facing 0) -> 0
  assert.ok(Math.abs(computeHeadGlanceYaw({ x: 0, z: 0 }, 0, { x: 0, z: 2 })) < 1e-6);
  // Target 90deg to +X side -> clamped at +0.48 rad
  assert.ok(Math.abs(computeHeadGlanceYaw({ x: 0, z: 0 }, 0, { x: 2, z: 0 }) - 0.48) < 1e-6);
  // Target 90deg to -X side -> clamped at -0.48 rad
  assert.ok(Math.abs(computeHeadGlanceYaw({ x: 0, z: 0 }, 0, { x: -2, z: 0 }) + 0.48) < 1e-6);
  // Small 0.2 rad offset stays unclamped
  const small = computeHeadGlanceYaw({ x: 0, z: 0 }, 0, { x: Math.sin(0.2), z: Math.cos(0.2) });
  assert.ok(Math.abs(small - 0.2) < 1e-5);
});

test('isWallObstructingCamera hides only walls between observer camera and room interior', () => {
  // Observer at default front-right outside south wall (1.7, 4.15):
  // south wall is between camera and room (hidden); north, west, east are visible backdrop
  const frontCam = { x: 1.7, z: 4.15 };
  assert.equal(isWallObstructingCamera(frontCam, ROOM_WALLS.south), true);
  assert.equal(isWallObstructingCamera(frontCam, ROOM_WALLS.north), false);
  assert.equal(isWallObstructingCamera(frontCam, ROOM_WALLS.west), false);
  assert.equal(isWallObstructingCamera(frontCam, ROOM_WALLS.east), false);

  // Observer orbiting behind north-west corner (-3.5, -3.5):
  // north and west walls become invisible; south and east walls stay visible
  const nwCam = { x: -3.5, z: -3.5 };
  assert.equal(isWallObstructingCamera(nwCam, ROOM_WALLS.north), true);
  assert.equal(isWallObstructingCamera(nwCam, ROOM_WALLS.west), true);
  assert.equal(isWallObstructingCamera(nwCam, ROOM_WALLS.south), false);
  assert.equal(isWallObstructingCamera(nwCam, ROOM_WALLS.east), false);

  // Observer orbiting past east doorway (3.0, 1.2):
  // east wall (and doorway frame) hides; west wall stays visible
  const eastCam = { x: 3.0, z: 1.2 };
  assert.equal(isWallObstructingCamera(eastCam, ROOM_WALLS.east), true);
  assert.equal(isWallObstructingCamera(eastCam, ROOM_WALLS.west), false);

  // Observer standing inside the room centre (0, 0): all 4 walls surround them visibly
  const insideCam = { x: 0, z: 0 };
  for (const wall of Object.values(ROOM_WALLS)) {
    assert.equal(isWallObstructingCamera(insideCam, wall), false);
  }
});

test('pushFifoToast enforces FIFO max-2 stack and truncates long text cleanly', () => {
  const r1 = pushFifoToast([], { id: 'a', speaker: 'Alpha', text: 'First short line.' }, 2, 40);
  assert.equal(r1.queue.length, 1);
  assert.equal(r1.evicted.length, 0);
  assert.equal(r1.entry.text, 'First short line.');

  const r2 = pushFifoToast(r1.queue, { id: 'b', speaker: 'Beta', text: 'Second   line   with extra   spaces that is way longer than forty characters total.' }, 2, 40);
  assert.equal(r2.queue.length, 2);
  assert.equal(r2.evicted.length, 0);
  assert.ok(r2.entry.text.length <= 40);
  assert.ok(r2.entry.text.endsWith('…'));

  // 3rd toast forces oldest ('a') out FIFO, keeping ['b', 'c']
  const r3 = pushFifoToast(r2.queue, { id: 'c', speaker: 'Gamma', text: 'Third arrives.' }, 2, 40);
  assert.deepEqual(r3.evicted.map((x) => x.id), ['a']);
  assert.deepEqual(r3.queue.map((x) => x.id), ['b', 'c']);
});

test('computeFirstPersonEyeCamera places eye camera ahead of head along facing + glance', () => {
  const eye = computeFirstPersonEyeCamera({ x: -1.6, y: 1.25, z: -0.85 }, Math.PI / 2, 0);
  assert.ok(eye.position.x > -1.6, 'eye sits slightly forward along +X');
  assert.ok(eye.target.x > eye.position.x + 2.0, 'eye looks straight out across the room');
  assert.equal(eye.fov, 66);
  assert.equal(eye.near, 0.12);
  assert.deepEqual(eye.hideMemberIds, []);
});

test('computeFirstPersonEyeCamera prevents close-range clipping into nearby avatar heads (v3-3lk)', () => {
  // Peer standing 0.50m ahead along +Z (close neighbor at bulletin board / couch):
  // camera pulls back from +0.12m to preserve >=0.45m clearance without hiding the peer.
  const close = computeFirstPersonEyeCamera(
    { x: 0, y: 1.5, z: 0 },
    0,
    0,
    [{ id: 'angel', x: 0, y: 1.55, z: 0.50 }],
  );
  const dClose = Math.hypot(close.position.x - 0, close.position.y - 1.55, close.position.z - 0.50);
  assert.ok(dClose >= 0.45 - 1e-6, `camera should keep >=0.45m clearance, got ${dClose.toFixed(3)}m`);
  assert.ok(close.position.z < 0.12, 'camera pulled back from nominal +0.12m forward offset');
  assert.deepEqual(close.hideMemberIds, [], '0.50m neighbor stays visible once cleared');

  // Overlapping peer 0.18m away: even pulled back to -0.08m, camera is still <0.32m from peer head,
  // so peer is listed in hideMemberIds to avoid rendering from inside their head mesh.
  const overlap = computeFirstPersonEyeCamera(
    { x: 0, y: 1.5, z: 0 },
    0,
    0,
    [{ id: 'angel', x: 0, y: 1.55, z: 0.18 }],
  );
  assert.deepEqual(overlap.hideMemberIds, ['angel']);

  // Pulling back near the north wall (z = -2.2) must never cross behind the wall.
  const wallBound = computeFirstPersonEyeCamera(
    { x: -0.95, y: 1.5, z: -2.10 },
    0,
    0,
    [{ id: 'aria', x: -0.95, y: 1.55, z: -1.60 }],
  );
  assert.ok(wallBound.position.z >= -2.12, `camera stayed inside north wall (z=${wallBound.position.z})`);
});

test('computeRoomAtmosphere maps time-of-day, lamp, and weather into 3D lighting palette', () => {
  const day = computeRoomAtmosphere({ hour: 13.5, weather: 'clear', temp_c: 19 });
  assert.equal(day.partOfDay, 'afternoon');
  assert.equal(day.lampOn, false);
  assert.ok(day.sunIntensity > 1.5);
  assert.equal(day.precip, 'none');

  const rainyNight = computeRoomAtmosphere({ hour: 21.0, weather: 'rain', weather_label: 'rain', temp_c: 4 });
  assert.equal(rainyNight.partOfDay, 'night');
  assert.equal(rainyNight.lampOn, true);
  assert.ok(rainyNight.lampIntensity > 1.5);
  assert.equal(rainyNight.precip, 'rain');
  assert.ok(rainyNight.badgeText.includes('Night'));
  assert.ok(rainyNight.badgeText.includes('4°C'));

  const snowyDay = computeRoomAtmosphere({ hour: 10.0, weather: 'snow', weather_label: 'snow', temp_c: -3 });
  assert.equal(snowyDay.precip, 'snow');
  assert.ok(snowyDay.clouds > 0.5);
});

test('COMMONS_SPOTS includes coffee_table and room.html wires POST /api/room/note and take-note', () => {
  assert.ok(COMMONS_SPOTS.coffee_table, 'coffee_table spot defined for 3D room');
  assert.ok(COMMONS_SPOTS.bulletin_board, 'bulletin_board spot defined for 3D room');
  const html = fs.readFileSync(path.join(rootDir, 'web', 'room.html'), 'utf8');
  assert.ok(html.includes("call('note'"), 'Coffee-Table Drop posts to /api/room/note');
  assert.ok(html.includes("call('take-note'"), 'Notes tab supports /api/room/take-note');
  assert.ok(html.includes('value="coffee_table"'), 'coffee_table spot selectable in note form');
  assert.ok(html.includes("call('pin'"), 'Board tab posts to /api/room/pin');
  assert.ok(html.includes("call('unpin'"), 'Board tab supports /api/room/unpin');
  assert.ok(html.includes("call('examine-pin'"), 'Board tab & 3D clicks examine pins');
});

test('computeBulletinPinLayout places 12 corkboard slots in a non-overlapping 4x3 grid', () => {
  const coords = Array.from({ length: 12 }, (_, i) => computeBulletinPinLayout(i));
  for (let i = 0; i < coords.length; i++) {
    for (let j = i + 1; j < coords.length; j++) {
      const dist = Math.hypot(coords[i].x - coords[j].x, coords[i].y - coords[j].y);
      assert.ok(dist > 0.25, `slots ${i} and ${j} do not overlap (${dist})`);
    }
  }
});


test('operator locomotion: clampRoomWalkPoint, nearestCommonsSpot, stepFirstPersonMotion, and free-coord anchor', () => {
  // Wall bounds clamping
  const wall = clampRoomWalkPoint(5.0, -4.0);
  assert.equal(wall.x, 2.10);
  assert.equal(wall.z, -1.85);

  // Worktable obstacle push-out
  const tbl = clampRoomWalkPoint(0.1, 0.4);
  assert.ok(tbl.x <= -0.82 || tbl.x >= 0.82 || tbl.z <= -0.08 || tbl.z >= 0.88,
    `expected point pushed outside worktable, got (${tbl.x}, ${tbl.z})`);

  // Nearest spot lookup
  assert.equal(nearestCommonsSpot(-1.55, -0.8), 'couch');
  assert.equal(nearestCommonsSpot(-1.25, -1.5), 'bulletin_board');

  // First-person WASD motion along yaw=0 (+Z)
  const fwd = stepFirstPersonMotion({ x: 1.0, z: 0.0, yaw: 0 }, new Set(['w']), 1.0, 1.0);
  assert.equal(fwd.moved, true);
  assert.ok(fwd.z > 0.9 && Math.abs(fwd.x - 1.0) < 1e-6);

  const strafe = stepFirstPersonMotion({ x: 1.0, z: 0.0, yaw: 0 }, new Set(['d']), 0.5, 1.0);
  assert.equal(strafe.moved, true);
  assert.ok(strafe.x < 0.6);

  // Free-coordinate operator anchor honors exact (x, z, facing)
  const anchor = resolveSpotAnchor('centre', ['operator'], 'operator', { x: 1.25, z: -0.65, facing: 1.2, posture: 'standing' });
  assert.equal(anchor.x, 1.25);
  assert.equal(anchor.z, -0.65);
  assert.equal(anchor.facing, 1.2);
  assert.equal(anchor.seat, false);
});


test('exact-3D frustum helpers: ROOM_LANDMARKS (incl. christmas_tree), classifyFrameZone, describeRelativeOrientation', () => {
  assert.ok(ROOM_LANDMARKS.some((l) => l.id === 'christmas_tree'));
  assert.equal(classifyFrameZone(-0.8), 'far-left');
  assert.equal(classifyFrameZone(-0.3), 'left');
  assert.equal(classifyFrameZone(0.05), 'center');
  assert.equal(classifyFrameZone(0.4), 'right');
  assert.equal(classifyFrameZone(0.8), 'far-right');

  // Observer at (0,0), target at (0, 2) facing -Z (PI) -> facing observer
  assert.equal(describeRelativeOrientation({ x: 0, z: 0 }, { x: 0, z: 2 }, Math.PI), 'facing you');
  // Facing +Z (0) -> facing away
  assert.equal(describeRelativeOrientation({ x: 0, z: 0 }, { x: 0, z: 2 }, 0), 'facing away');
  // Facing +X (PI/2) -> side view
  assert.equal(describeRelativeOrientation({ x: 0, z: 0 }, { x: 0, z: 2 }, Math.PI / 2), 'side view');
});


test('System-1 collision avoidance: standing clears chairs/tree and walkers steer around furniture & peers', () => {
  assert.ok(ROOM_OBSTACLES.some((o) => o.id === 'christmas_tree'));
  // Standing on south chair (0, 1.18) gets pushed cleanly off the chair
  const offChair = resolveObstacleCollisions(0.0, 1.18, { seated: false });
  assert.ok(Math.hypot(offChair.x - 0.0, offChair.z - 1.18) >= 0.55);
  // Seated on south chair is allowed
  const onChair = resolveObstacleCollisions(0.0, 1.18, { seated: true });
  assert.equal(onChair.x, 0.0);
  assert.equal(onChair.z, 1.18);
  // Standing inside Christmas tree gets pushed outside tree radius
  const offTree = resolveObstacleCollisions(1.78, -1.62, { seated: false });
  assert.ok(Math.hypot(offTree.x - 1.78, offTree.z + 1.62) >= 0.80);
  // Two avatars too close push apart during System-1 walk step
  const step = computeSystem1WalkStep({ x: 0.0, z: -1.1 }, { x: 0.0, z: -0.6 }, [{ x: 0.0, z: -0.9 }], 0.1, { seated: false });
  assert.equal(step.walking, true);
  assert.ok(Math.abs(step.x) > 0.005, 'expected lateral steering around blocking peer');
});


test('findRoomPath routes cleanly around the worktable without getting stuck', () => {
  const start = { x: 0.0, z: 1.65 };
  const goal = { x: 0.0, z: -0.95 };
  const path = findRoomPath(start, goal, { seated: false });
  assert.ok(path.length >= 2, `expected multi-waypoint detour around worktable, got ${JSON.stringify(path)}`);
  // Simulate walking the full path and verify arrival at goal
  let pos = { ...start };
  const wps = [...path];
  for (let i = 0; i < 120; i++) {
    while (wps.length > 1 && Math.hypot(wps[0].x - pos.x, wps[0].z - pos.z) < 0.16) wps.shift();
    const res = computeSystem1WalkStep(pos, wps[0], [], 0.1, { seated: false, speed: 1.35 });
    pos = { x: res.x, z: res.z };
    if (wps.length === 1 && !res.walking) break;
  }
  assert.ok(Math.hypot(pos.x - goal.x, pos.z - goal.z) < 0.15,
    `expected arrival near (${goal.x},${goal.z}), ended at (${pos.x.toFixed(2)},${pos.z.toFixed(2)})`);
});

test('seated couch neighbors do not walk in place, and classifyAvatarTouchPart maps body regions', () => {
  assert.ok(COMMONS_SPOTS.christmas_tree, 'christmas_tree spot aligned with body.lisp');
  // Couch neighbor at 0.50m must NOT push a seated avatar into endless walking
  const seatedStep = computeSystem1WalkStep(
    { x: -1.60, z: -1.10 },
    { x: -1.60, z: -1.10 },
    [{ x: -1.60, z: -0.60 }],
    0.016,
    { seated: true }
  );
  assert.equal(seatedStep.walking, false);

  const pos = { x: 0, y: 0, z: 0 };
  // Facing +Z (0 rad)
  assert.deepEqual(classifyAvatarTouchPart({ x: 0, y: 1.60, z: 0 }, pos, 0), { part: 'hair', quality: 'brush' });
  assert.deepEqual(classifyAvatarTouchPart({ x: 0, y: 1.50, z: 0.06 }, pos, 0), { part: 'head', quality: 'gentle' });
  // High shoulder (even near jaw/neck Y) must classify as shoulder, NOT head!
  assert.deepEqual(classifyAvatarTouchPart({ x: 0.16, y: 1.40, z: 0 }, pos, 0), { part: 'shoulder', quality: 'gentle' });
  assert.deepEqual(classifyAvatarTouchPart({ x: 0.18, y: 1.32, z: 0 }, pos, 0), { part: 'shoulder', quality: 'gentle' });
  assert.deepEqual(classifyAvatarTouchPart({ x: 0, y: 1.15, z: -0.12 }, pos, 0), { part: 'back', quality: 'gentle' });
  assert.deepEqual(classifyAvatarTouchPart({ x: 0, y: 0.80, z: -0.12 }, pos, 0), { part: 'glutes', quality: 'gentle' });
  assert.deepEqual(classifyAvatarTouchPart({ x: 0.05, y: 0.08, z: 0.05 }, pos, 0), { part: 'foot', quality: 'tap' });
  const html = fs.readFileSync(path.join(rootDir, 'web', 'room.html'), 'utf8');
  assert.ok(html.includes("call('touch'"), 'room.html posts avatar touch events to /api/room/touch');

  // All 4 worktable chairs (including West/East chairs near table edge) settle with zero 60Hz oscillation
  const chairIds = ['alpha', 'beta', 'gamma', 'delta'];
  for (const id of chairIds) {
    const seat = resolveSpotAnchor('worktable', chairIds, id, { posture: 'sitting' });
    let pos = { x: seat.x, z: seat.z };
    for (let f = 0; f < 30; f++) {
      const st = computeSystem1WalkStep(pos, seat, [], 0.016, { seated: true });
      assert.equal(st.walking, false, `${id} on worktable chair must not jitter/walk in place`);
      assert.ok(Math.hypot(st.x - seat.x, st.z - seat.z) < 0.001, `${id} stays anchored in chair`);
      pos = { x: st.x, z: st.z };
    }
  }
  // Multi-occupant centre ring never places anyone inside the worktable
  for (const id of ['alpha', 'beta', 'gamma']) {
    const pt = resolveSpotAnchor('centre', ['alpha', 'beta', 'gamma'], id, { posture: 'standing' });
    assert.ok(pt.z < -0.20, `centre occupant ${id} must stay north of worktable (got z=${pt.z})`);
  }
  // Walking to bulletin_board / every spot with a nearby peer settles with zero 60Hz oscillation
  for (const sp of ['bulletin_board', 'coffee_table', 'bookshelf', 'centre', 'doorway', 'window', 'christmas_tree']) {
    const g = resolveSpotAnchor(sp, ['specter'], 'specter', { posture: 'standing' });
    const wps = findRoomPath({ x: 0, z: -0.95 }, g, { seated: false });
    let pos = { x: 0, z: -0.95 };
    let lateMove = 0;
    for (let i = 0; i < 420; i++) {
      while (wps.length > 1 && Math.hypot(wps[0].x - pos.x, wps[0].z - pos.z) < 0.16) wps.shift();
      const r = computeSystem1WalkStep(pos, wps[0] || g, [{ x: -0.2, z: -1.45 }], 0.016, { seated: false, speed: 1.35 });
      if (i > 360) lateMove = Math.max(lateMove, Math.hypot(r.x - pos.x, r.z - pos.z));
      pos = { x: r.x, z: r.z };
    }
    assert.ok(lateMove < 0.002, `expected zero late oscillation at ${sp}, got ${lateMove}`);
  }
});

test('diffRenderedStates emits only on thresholded change (honest rendering, never per frame)', () => {
  const first = diffRenderedStates(new Map(), [
    { member: 'aria', spot: 'worktable', posture: 'sitting', x: -0.784, z: 0.751, facing: 1.571 },
    { member: 'angel', spot: 'worktable', posture: 'sitting', x: 0.002, z: 1.249, facing: 3.141 },
  ]);
  assert.equal(first.changes.length, 2);
  assert.deepEqual(first.changes[0], {
    member: 'aria', spot: 'worktable', posture: 'sitting', x: -0.78, z: 0.75, facing: 1.57,
  });

  // Sub-threshold jitter (0.03m pos, 0.08 rad facing) -> zero emissions
  const jitter = diffRenderedStates(first.nextMap, [
    { member: 'aria', spot: 'worktable', posture: 'sitting', x: -0.76, z: 0.76, facing: 1.62 },
    { member: 'angel', spot: 'worktable', posture: 'sitting', x: 0.02, z: 1.23, facing: 3.10 },
  ]);
  assert.equal(jitter.changes.length, 0);

  // Posture flip on aria only -> emits only aria
  const flip = diffRenderedStates(jitter.nextMap, [
    { member: 'aria', spot: 'worktable', posture: 'standing', x: -0.76, z: 0.76, facing: 1.62 },
    { member: 'angel', spot: 'worktable', posture: 'sitting', x: 0.02, z: 1.23, facing: 3.10 },
  ]);
  assert.equal(flip.changes.length, 1);
  assert.equal(flip.changes[0].member, 'aria');
  assert.equal(flip.changes[0].posture, 'standing');

  // Position move > 0.08m on angel -> emits angel
  const moved = diffRenderedStates(flip.nextMap, [
    { member: 'aria', spot: 'worktable', posture: 'standing', x: -0.76, z: 0.76, facing: 1.62 },
    { member: 'angel', spot: 'worktable', posture: 'sitting', x: 0.25, z: 1.23, facing: 3.10 },
  ]);
  assert.equal(moved.changes.length, 1);
  assert.equal(moved.changes[0].member, 'angel');
  assert.equal(moved.changes[0].x, 0.25);

  const html = fs.readFileSync(path.join(rootDir, 'web', 'room.html'), 'utf8');
  assert.ok(html.includes("call('rendered'"), 'room.html posts rendered pose updates to /api/room/rendered');
});

test('thought bubble appears only for thinking residents and constant head nameplates are removed', () => {
  assert.equal(isAvatarThinking('aria', { thinking: true, activity: 'talking', posture: 'standing' }), true);
  assert.equal(isAvatarThinking('aria', { thinking: false, activity: 'working', posture: 'reading' }), true);
  assert.equal(isAvatarThinking('aria', { thinking: false, activity: 'idle', posture: 'thinking' }), true);
  assert.equal(isAvatarThinking('aria', { thinking: false, activity: 'idle', posture: 'standing' }), false);
  assert.equal(isAvatarThinking('operator', { thinking: true, activity: 'working' }), false, 'operator never shows thought bubble');

  const js = fs.readFileSync(path.join(rootDir, 'web', 'room-3d.js'), 'utf8');
  const html = fs.readFileSync(path.join(rootDir, 'web', 'room.html'), 'utf8');
  assert.ok(js.includes('r3d-thought') && html.includes('.r3d-thought'), 'room UI defines and renders thought bubble');
  assert.ok(!js.includes('r3d-badge'), 'constant head nameplate badges removed from room-3d.js');
});

test('v3-k0o floor-plan invariant: every non-seat spot clears padded obstacles and matches body.lisp', () => {
  for (const [name, spot] of Object.entries(COMMONS_SPOTS)) {
    if (spot.seat) continue;
    const resolved = resolveObstacleCollisions(spot.x, spot.z, { seated: false, pad: 0.24 });
    assert.ok(
      Math.hypot(resolved.x - spot.x, resolved.z - spot.z) < 1e-6,
      `non-seat spot ${name} (${spot.x}, ${spot.z}) overlaps a padded obstacle (pushed to ${resolved.x.toFixed(3)}, ${resolved.z.toFixed(3)})`
    );
  }

  // Verify src/mind/body.lisp *places* "commons" matches COMMONS_SPOTS (single source of truth).
  const bodyLisp = fs.readFileSync(path.join(rootDir, 'src', 'mind', 'body.lisp'), 'utf8');
  const commonsMatch = bodyLisp.match(/\("commons"\s*\.\s*\(([\s\S]*?)\)\)\)/);
  assert.ok(commonsMatch, 'found commons spots in src/mind/body.lisp');
  const re = /\("([a-z_]+)"\s+(-?[0-9.]+)d0\s+(-?[0-9.]+)d0/g;
  let m;
  let checked = 0;
  while ((m = re.exec(commonsMatch[1])) !== null) {
    const [, spotName, lx, lz] = m;
    const jsSpot = COMMONS_SPOTS[spotName];
    assert.ok(jsSpot, `COMMONS_SPOTS has ${spotName}`);
    const refX = jsSpot.singleOffset ? jsSpot.x + jsSpot.singleOffset.x : jsSpot.x;
    const refZ = jsSpot.singleOffset ? jsSpot.z + jsSpot.singleOffset.z : jsSpot.z;
    assert.ok(
      Math.hypot(Number(lx) - refX, Number(lz) - refZ) < 0.01,
      `spot ${spotName} disagrees between body.lisp (${lx},${lz}) and room-3d-core.js (${refX},${refZ})`
    );
    checked += 1;
  }
  assert.ok(checked >= 8, `checked ${checked} commons spots against body.lisp`);
});

test('multi-room Slice 1: declarative Commons parity, walk/sight separation, portal axes, and crossing receipts', () => {
  const commons = getRoomSpec('commons');
  assert.ok(commons && commons.id === 'commons');
  assert.equal(commons.spots, COMMONS_SPOTS);
  assert.equal(commons.obstacles, ROOM_OBSTACLES);
  assert.equal(commons.landmarks, ROOM_LANDMARKS);
  assert.equal(WORLD_ROOMS.commons, commons);
  assert.deepEqual(WORLD_PORTALS, []);
  assert.equal(roomForPoint(0, 0), 'commons');
  assert.equal(roomForPoint(9.0, 9.0), null);

  // Low furniture blocks walking without blocking eye-height sight; tall fixtures block both.
  const table = ROOM_OBSTACLES.find((o) => o.id === 'worktable');
  const shelf = ROOM_OBSTACLES.find((o) => o.id === 'bookshelf');
  assert.equal(table.blocksWalk, true);
  assert.equal(table.blocksSight, false);
  assert.equal(shelf.blocksWalk, true);
  assert.equal(shelf.blocksSight, true);

  // Portal aperture, access permission, width, and physical obstruction are independent.
  const openLowBlocked = {
    id: 'door_commons_hall', fromRoom: 'commons', toRoom: 'hallway',
    width: 0.9, aperture: 'open', access: 'shared', obstructedWalk: true, obstructedSight: false,
  };
  assert.equal(isPortalTraversable(openLowBlocked), false, 'low obstacle blocks walking');
  assert.equal(isPortalSightOpen(openLowBlocked), true, 'open door with low obstacle stays sight-open');

  const closedDoor = { id: 'd2', aperture: 'closed', access: 'shared', width: 0.9 };
  assert.equal(isPortalTraversable(closedDoor), false);
  assert.equal(isPortalSightOpen(closedDoor), false);

  const knockDoor = { id: 'd3', aperture: 'open', access: 'knock_required', width: 0.9 };
  assert.equal(isPortalTraversable(knockDoor, { authorized: false }), false);
  assert.equal(isPortalTraversable(knockDoor, { authorized: true }), true);

  const narrowDoor = { id: 'd4', aperture: 'open', access: 'shared', width: 0.35 };
  assert.equal(isPortalTraversable(narrowDoor, { bodyWidth: 0.48 }), false, 'narrow gap rejects 0.48m body');

  // Crossing receipt separates command, measured displacement, and confirmed resulting place.
  const crossed = makeCrossingReceipt({
    actId: 'act-1', fromPlace: 'commons', poseRev: 4,
    requestedM: 0.8, actualM: 0.8, blocked: false,
    observedAt: '2026-12-14T20:00:00Z', confirmedPlace: 'hallway',
  });
  assert.equal(crossed.crossed, true);
  assert.equal(crossed.confirmedPlace, 'hallway');

  const blocked = makeCrossingReceipt({
    actId: 'act-2', fromPlace: 'commons', poseRev: 5,
    requestedM: 0.8, actualM: 0.101, blocked: true,
    observedAt: '2026-12-14T20:00:05Z', confirmedPlace: 'commons',
  });
  assert.equal(blocked.crossed, false);
  assert.equal(blocked.actualM, 0.101);
});
