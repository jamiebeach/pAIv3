// Metric 3D Commons room geometry & props (extracted from web/room-3d.js so both
// files stay compact and modular).
import * as THREE from 'three';
import { ROOM_WALLS } from './room-3d-core.js';

export function buildCommonsRoom(scene) {
  const group = new THREE.Group();
  group.name = 'CommonsRoom';

  const roomW = 4.55; // x in [-2.4, 2.15], centered at x = -0.125
  const roomD = 4.8;  // z in [-2.2, 2.6], centered at z = 0.2
  const wallH = 2.8;
  const wallT = 0.1;

  // Warm hardwood floor flush with all four enclosure walls
  const floorMat = new THREE.MeshStandardMaterial({ color: 0x26211e, roughness: 0.78, metalness: 0.05 });
  const floor = new THREE.Mesh(new THREE.PlaneGeometry(roomW, roomD), floorMat);
  floor.rotation.x = -Math.PI / 2;
  floor.position.set(-0.125, 0, 0.2);
  floor.receiveShadow = true;
  group.add(floor);

  // Subtle floor rug under centre/worktable
  const rug = new THREE.Mesh(
    new THREE.PlaneGeometry(3.0, 2.5),
    new THREE.MeshStandardMaterial({ color: 0x352e2b, roughness: 0.95 })
  );
  rug.rotation.x = -Math.PI / 2;
  rug.position.set(-0.15, 0.004, 0.05);
  rug.receiveShadow = true;
  group.add(rug);

  // All four enclosure walls (observer cutaway hides any wall between camera & interior)
  const wallMat = new THREE.MeshStandardMaterial({ color: 0x1c202a, roughness: 0.9 });
  const walls = [];
  const registerWall = (name, def, obj) => {
    obj.name = name;
    group.add(obj);
    walls.push({ name, def, obj });
  };

  // North wall (z = -2.2) carrying the shared cork bulletin board left of the bookshelf
  const northGroup = new THREE.Group();
  const northMesh = new THREE.Mesh(new THREE.BoxGeometry(roomW + wallT, wallH, wallT), wallMat);
  northMesh.position.set(-0.125, wallH / 2, -2.2 - wallT / 2);
  northMesh.receiveShadow = true;
  northGroup.add(northMesh);

  // Oak-framed cork bulletin board at (-1.28, 1.62, -2.14) facing +Z toward the default camera
  const boardGrp = new THREE.Group();
  boardGrp.name = 'BulletinBoard';
  boardGrp.position.set(-1.28, 1.62, -2.14);
  const corkCanvas = document.createElement('canvas');
  corkCanvas.width = 256;
  corkCanvas.height = 160;
  const cctx = corkCanvas.getContext('2d');
  if (cctx) {
    cctx.fillStyle = '#b48252';
    cctx.fillRect(0, 0, 256, 160);
    for (let i = 0; i < 420; i += 1) {
      const x = (i * 73) % 256;
      const y = (i * 41) % 160;
      cctx.fillStyle = i % 2 === 0 ? 'rgba(92,58,28,0.22)' : 'rgba(224,185,134,0.20)';
      cctx.fillRect(x, y, 2 + (i % 3), 2);
    }
  }
  const corkTex = new THREE.CanvasTexture(corkCanvas);
  corkTex.colorSpace = THREE.SRGBColorSpace;
  const boardFrameMat = new THREE.MeshStandardMaterial({ color: 0x5c402c, roughness: 0.62 });
  const boardBack = new THREE.Mesh(new THREE.BoxGeometry(1.52, 1.02, 0.03), boardFrameMat);
  boardBack.castShadow = true;
  boardGrp.add(boardBack);
  const corkFace = new THREE.Mesh(
    new THREE.PlaneGeometry(1.42, 0.92),
    new THREE.MeshStandardMaterial({ map: corkTex, roughness: 0.92 })
  );
  corkFace.position.z = 0.017;
  corkFace.receiveShadow = true;
  boardGrp.add(corkFace);
  const pinsGroup = new THREE.Group();
  pinsGroup.name = 'BulletinPins';
  pinsGroup.position.z = 0.022;
  boardGrp.add(pinsGroup);
  northGroup.add(boardGrp);
  registerWall('WallNorth', ROOM_WALLS.north, northGroup);

  // South wall (z = +2.6)
  const southGroup = new THREE.Group();
  const southMesh = new THREE.Mesh(new THREE.BoxGeometry(roomW + wallT, wallH, wallT), wallMat);
  southMesh.position.set(-0.125, wallH / 2, 2.6 + wallT / 2);
  southMesh.receiveShadow = true;
  southGroup.add(southMesh);
  registerWall('WallSouth', ROOM_WALLS.south, southGroup);

  // West wall (x = -2.4) carrying the animated weather/sky window panel
  const westGroup = new THREE.Group();
  const westMesh = new THREE.Mesh(new THREE.BoxGeometry(wallT, wallH, roomD + wallT), wallMat);
  westMesh.position.set(-2.4 - wallT / 2, wallH / 2, 0.2);
  westMesh.receiveShadow = true;
  westGroup.add(westMesh);
  const windowCanvas = document.createElement('canvas');
  windowCanvas.width = 256;
  windowCanvas.height = 256;
  const windowCtx = windowCanvas.getContext('2d');
  const windowTex = new THREE.CanvasTexture(windowCanvas);
  windowTex.colorSpace = THREE.SRGBColorSpace;
  const winGlow = new THREE.Mesh(
    new THREE.PlaneGeometry(1.6, 1.35),
    new THREE.MeshBasicMaterial({ map: windowTex })
  );
  winGlow.rotation.y = Math.PI / 2;
  winGlow.position.set(-2.39, 1.5, 0.6);
  westGroup.add(winGlow);
  registerWall('WallWest', ROOM_WALLS.west, westGroup);

  // East wall (x = +2.15) with open doorway cutout at z in [0.74, 1.66], y in [0, 2.2]
  const eastGroup = new THREE.Group();
  const eastX = 2.15 + wallT / 2;
  const eastNorth = new THREE.Mesh(new THREE.BoxGeometry(wallT, wallH, 2.94), wallMat);
  eastNorth.position.set(eastX, wallH / 2, -0.73);
  eastNorth.receiveShadow = true;
  eastGroup.add(eastNorth);
  const eastSouth = new THREE.Mesh(new THREE.BoxGeometry(wallT, wallH, 0.94), wallMat);
  eastSouth.position.set(eastX, wallH / 2, 2.13);
  eastSouth.receiveShadow = true;
  eastGroup.add(eastSouth);
  const eastTop = new THREE.Mesh(new THREE.BoxGeometry(wallT, 0.6, 0.92), wallMat);
  eastTop.position.set(eastX, 2.5, 1.2);
  eastTop.receiveShadow = true;
  eastGroup.add(eastTop);
  const frameMat = new THREE.MeshStandardMaterial({ color: 0x4b3b30, roughness: 0.7 });
  for (const dz of [-0.46, 0.46]) {
    const post = new THREE.Mesh(new THREE.BoxGeometry(0.11, 2.2, 0.09), frameMat);
    post.position.set(2.15, 1.1, 1.2 + dz);
    eastGroup.add(post);
  }
  const lintel = new THREE.Mesh(new THREE.BoxGeometry(0.12, 0.1, 1.02), frameMat);
  lintel.position.set(2.15, 2.22, 1.2);
  eastGroup.add(lintel);
  registerWall('WallEast', ROOM_WALLS.east, eastGroup);

  // Oak worktable at (0, 0.4) + warm brass lamp + tabletop radio
  const woodMat = new THREE.MeshStandardMaterial({ color: 0x5c402c, roughness: 0.62 });
  const tableTop = new THREE.Mesh(new THREE.BoxGeometry(1.35, 0.06, 0.78), woodMat);
  tableTop.position.set(0, 0.74, 0.4);
  tableTop.castShadow = true;
  tableTop.receiveShadow = true;
  group.add(tableTop);
  for (const [lx, lz] of [[-0.6, 0.08], [0.6, 0.08], [-0.6, 0.72], [0.6, 0.72]]) {
    const leg = new THREE.Mesh(new THREE.BoxGeometry(0.06, 0.74, 0.06), woodMat);
    leg.position.set(lx, 0.37, lz);
    leg.castShadow = true;
    group.add(leg);
  }

  // Oak dining/worktable chairs around the worktable (seat height 0.44m)
  const chairPadMat = new THREE.MeshStandardMaterial({ color: 0x3a4254, roughness: 0.85 });
  const addChair = (cx, cz, facingYaw) => {
    const ch = new THREE.Group();
    ch.position.set(cx, 0, cz);
    ch.rotation.y = facingYaw;
    const seat = new THREE.Mesh(new THREE.BoxGeometry(0.44, 0.05, 0.42), chairPadMat);
    seat.position.set(0, 0.425, -0.02);
    seat.castShadow = true;
    seat.receiveShadow = true;
    ch.add(seat);
    const back = new THREE.Mesh(new THREE.BoxGeometry(0.42, 0.38, 0.045), woodMat);
    back.position.set(0, 0.64, -0.21);
    back.rotation.x = -0.08;
    back.castShadow = true;
    ch.add(back);
    for (const [lx, lz] of [[-0.18, -0.19], [0.18, -0.19], [-0.18, 0.15], [0.18, 0.15]]) {
      const cleg = new THREE.Mesh(new THREE.BoxGeometry(0.036, 0.41, 0.036), woodMat);
      cleg.position.set(lx, 0.205, lz);
      cleg.castShadow = true;
      ch.add(cleg);
    }
    group.add(ch);
  };
  addChair(0.0, 1.18, Math.PI);        // south side (singleOffset chair)
  addChair(0.0, -0.38, 0);             // north side
  addChair(-0.88, 0.4, Math.PI / 2);   // west side
  addChair(0.88, 0.4, -Math.PI / 2);   // east side

  const brassMat = new THREE.MeshStandardMaterial({ color: 0xc99c4a, roughness: 0.35, metalness: 0.7 });
  const lampBase = new THREE.Mesh(new THREE.CylinderGeometry(0.08, 0.1, 0.04, 16), brassMat);
  lampBase.position.set(-0.42, 0.79, 0.28);
  group.add(lampBase);
  const lampStem = new THREE.Mesh(new THREE.CylinderGeometry(0.015, 0.015, 0.34, 10), brassMat);
  lampStem.position.set(-0.42, 0.96, 0.28);
  group.add(lampStem);
  const lampShade = new THREE.Mesh(
    new THREE.ConeGeometry(0.14, 0.16, 18, 1, true),
    new THREE.MeshStandardMaterial({ color: 0xffe4b5, emissive: 0xffb347, emissiveIntensity: 0.65, side: THREE.DoubleSide })
  );
  lampShade.position.set(-0.42, 1.15, 0.28);
  group.add(lampShade);
  const lampLight = new THREE.PointLight(0xffcb80, 1.35, 4.5, 1.6);
  lampLight.position.set(-0.42, 1.08, 0.28);
  group.add(lampLight);

  // Vintage walnut tabletop radio on the east end of the worktable
  const radioGrp = new THREE.Group();
  radioGrp.position.set(0.48, 0.77, 0.22);
  radioGrp.rotation.y = -0.35;
  const radioBody = new THREE.Mesh(
    new THREE.BoxGeometry(0.24, 0.14, 0.11),
    new THREE.MeshStandardMaterial({ color: 0x4a3121, roughness: 0.58 })
  );
  radioBody.position.y = 0.07;
  radioBody.castShadow = true;
  radioGrp.add(radioBody);
  const radioGrille = new THREE.Mesh(
    new THREE.PlaneGeometry(0.11, 0.08),
    new THREE.MeshStandardMaterial({ color: 0xb89658, roughness: 0.55, metalness: 0.35 })
  );
  radioGrille.position.set(-0.045, 0.072, 0.056);
  radioGrp.add(radioGrille);
  const radioDial = new THREE.Mesh(
    new THREE.PlaneGeometry(0.075, 0.032),
    new THREE.MeshStandardMaterial({ color: 0xffe4b0, emissive: 0xffa838, emissiveIntensity: 0.15 })
  );
  radioDial.position.set(0.062, 0.088, 0.056);
  radioGrp.add(radioDial);
  group.add(radioGrp);

  // North bookshelf at (0.2, -1.95)
  const shelf = new THREE.Mesh(new THREE.BoxGeometry(1.5, 1.9, 0.36), woodMat);
  shelf.position.set(0.2, 0.95, -1.96);
  shelf.castShadow = true;
  shelf.receiveShadow = true;
  group.add(shelf);

  // Cozy couch at (-1.55, -0.85)
  const couchMat = new THREE.MeshStandardMaterial({ color: 0x384359, roughness: 0.88 });
  const couchSeat = new THREE.Mesh(new THREE.BoxGeometry(0.75, 0.42, 1.5), couchMat);
  couchSeat.position.set(-1.72, 0.21, -0.85);
  couchSeat.castShadow = true;
  couchSeat.receiveShadow = true;
  group.add(couchSeat);
  const couchBack = new THREE.Mesh(new THREE.BoxGeometry(0.2, 0.75, 1.5), couchMat);
  couchBack.position.set(-2.05, 0.52, -0.85);
  couchBack.castShadow = true;
  group.add(couchBack);

  // Low walnut coffee table in front of the couch at (-0.95, -0.85)
  const coffeeGrp = new THREE.Group();
  coffeeGrp.position.set(-0.95, 0, -0.85);
  const ctTop = new THREE.Mesh(new THREE.BoxGeometry(0.46, 0.045, 0.96), woodMat);
  ctTop.position.y = 0.39;
  ctTop.castShadow = true;
  ctTop.receiveShadow = true;
  coffeeGrp.add(ctTop);
  for (const [lx, lz] of [[-0.18, -0.40], [0.18, -0.40], [-0.18, 0.40], [0.18, 0.40]]) {
    const leg = new THREE.Mesh(new THREE.BoxGeometry(0.04, 0.37, 0.04), woodMat);
    leg.position.set(lx, 0.185, lz);
    leg.castShadow = true;
    coffeeGrp.add(leg);
  }
  const coffeeNote = new THREE.Mesh(
    new THREE.BoxGeometry(0.16, 0.008, 0.22),
    new THREE.MeshStandardMaterial({ color: 0xf4ecd8, roughness: 0.85 })
  );
  coffeeNote.position.set(0.02, 0.418, 0.08);
  coffeeNote.rotation.y = 0.18;
  coffeeNote.visible = false;
  coffeeGrp.add(coffeeNote);
  group.add(coffeeGrp);

  // Festive Christmas tree in the north-east corner at (1.78, 0, -1.62)
  const treeGrp = new THREE.Group();
  treeGrp.position.set(1.78, 0, -1.62);
  const skirt = new THREE.Mesh(
    new THREE.CylinderGeometry(0.56, 0.62, 0.016, 24),
    new THREE.MeshStandardMaterial({ color: 0x7b1e24, roughness: 0.9 })
  );
  skirt.position.y = 0.008;
  skirt.receiveShadow = true;
  treeGrp.add(skirt);

  const trunk = new THREE.Mesh(
    new THREE.CylinderGeometry(0.065, 0.085, 0.34, 12),
    new THREE.MeshStandardMaterial({ color: 0x4b2f1d, roughness: 0.88 })
  );
  trunk.position.y = 0.17;
  trunk.castShadow = true;
  treeGrp.add(trunk);

  const pineTiers = [
    { r: 0.56, h: 0.62, y: 0.56, col: 0x1b4d2e },
    { r: 0.48, h: 0.56, y: 0.90, col: 0x1e5633 },
    { r: 0.39, h: 0.50, y: 1.22, col: 0x226039 },
    { r: 0.29, h: 0.44, y: 1.50, col: 0x266a3f },
    { r: 0.19, h: 0.38, y: 1.76, col: 0x2b7546 },
  ];
  for (const t of pineTiers) {
    const cone = new THREE.Mesh(
      new THREE.ConeGeometry(t.r, t.h, 14),
      new THREE.MeshStandardMaterial({ color: t.col, roughness: 0.82 })
    );
    cone.position.y = t.y;
    cone.castShadow = true;
    cone.receiveShadow = true;
    treeGrp.add(cone);
  }

  // Ornaments & warm fairy lights spiraling around the tiers
  const ornPalette = [0xc62828, 0xe2b144, 0xdde5ef, 0x2f5ea8];
  const ornMats = ornPalette.map((c) => new THREE.MeshStandardMaterial({ color: c, roughness: 0.22, metalness: 0.65 }));
  const ornGeo = new THREE.SphereGeometry(0.036, 10, 10);
  for (let i = 0; i < 24; i++) {
    const frac = i / 23;
    const y = 0.38 + frac * 1.44;
    const rad = (0.50 * (1 - frac * 0.74)) + 0.02;
    const ang = i * 2.15;
    const orn = new THREE.Mesh(ornGeo, ornMats[i % ornMats.length]);
    orn.position.set(Math.cos(ang) * rad, y, Math.sin(ang) * rad);
    treeGrp.add(orn);
  }

  const bulbGeo = new THREE.SphereGeometry(0.018, 8, 8);
  const bulbMat = new THREE.MeshStandardMaterial({ color: 0xfff3cc, emissive: 0xffcc66, emissiveIntensity: 1.9, roughness: 0.2 });
  for (let i = 0; i < 28; i++) {
    const frac = i / 27;
    const y = 0.34 + frac * 1.52;
    const rad = (0.53 * (1 - frac * 0.76)) + 0.015;
    const ang = i * 1.45 + 0.6;
    const bulb = new THREE.Mesh(bulbGeo, bulbMat);
    bulb.position.set(Math.cos(ang) * rad, y, Math.sin(ang) * rad);
    treeGrp.add(bulb);
  }

  // Golden glowing star topper
  const star = new THREE.Mesh(
    new THREE.OctahedronGeometry(0.085, 0),
    new THREE.MeshStandardMaterial({ color: 0xffe484, emissive: 0xffb833, emissiveIntensity: 1.5, roughness: 0.25, metalness: 0.6 })
  );
  star.position.y = 2.02;
  star.scale.set(1.0, 1.35, 0.45);
  treeGrp.add(star);

  const treeLight = new THREE.PointLight(0xffcb78, 0.9, 4.2, 1.6);
  treeLight.position.set(0, 1.25, 0.15);
  treeGrp.add(treeLight);

  // Wrapped gifts under the tree
  const addGift = (gx, gz, w, h, d, boxCol, ribCol, rot) => {
    const g = new THREE.Group();
    g.position.set(gx, h / 2 + 0.016, gz);
    g.rotation.y = rot;
    const box = new THREE.Mesh(new THREE.BoxGeometry(w, h, d), new THREE.MeshStandardMaterial({ color: boxCol, roughness: 0.65 }));
    box.castShadow = true;
    box.receiveShadow = true;
    g.add(box);
    const ribMat = new THREE.MeshStandardMaterial({ color: ribCol, roughness: 0.35, metalness: 0.35 });
    g.add(new THREE.Mesh(new THREE.BoxGeometry(w + 0.008, h + 0.008, 0.025), ribMat));
    g.add(new THREE.Mesh(new THREE.BoxGeometry(0.025, h + 0.008, d + 0.008), ribMat));
    treeGrp.add(g);
  };
  addGift(-0.28, 0.24, 0.22, 0.16, 0.18, 0xb72d32, 0xe8c468, 0.35);
  addGift(0.18, 0.30, 0.18, 0.12, 0.18, 0x264b7c, 0xdfe6f0, -0.4);
  addGift(-0.04, 0.36, 0.15, 0.10, 0.14, 0x2c6e49, 0xd8a84e, 0.15);

  group.add(treeGrp);

  scene.add(group);
  return { group, lampLight, lampShade, radioDial, coffeeNote, pinsGroup, winGlow, windowCanvas, windowCtx, windowTex, walls, treeLight };
}
