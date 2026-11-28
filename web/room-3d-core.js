// Pure deterministic room-geometry & atomic outfit-swap logic (Phase D3, v3-baw.4.4).
// Imported by web/room-3d.js in the browser and directly by Node unit tests.

export const COMMONS_SPOTS = Object.freeze({
  centre:    { x: 0.0,  z: -0.55, facing: 0.0,            radius: 0.75, seat: false },
  // Table sits at (0, 0.4) width 1.35 x depth 0.78: single occupant sits on the south
  // chair at (0, 1.18); multiple occupants ring cleanly at radius 0.78 facing inward.
  worktable: { x: 0.0,  z: 0.4,   facing: Math.PI,        radius: 0.78, seat: true, singleOffset: { x: 0.0, z: 0.78 } },
  window:    { x: -1.4, z: 0.8,   facing: 1.1,            radius: 0.65, seat: false },
  bookshelf: { x: 0.2,  z: -1.45, facing: 0.0,            radius: 0.72, seat: false },
  // Couch sits against west wall (backrest at x=-2.05, cushion x in [-2.1,-1.35], z in [-1.6,-0.1]):
  // seated occupants sit along the linear bench at x=-1.60 facing +X (Math.PI/2) out into the room.
  couch:     { x: -1.60,z: -0.85, facing: Math.PI / 2,    radius: 0.78, seat: true, bench: { axis: 'z', spacing: 0.50, maxSpan: 1.0 } },
  doorway:   { x: 1.6,  z: 1.2,   facing: -2.2,           radius: 0.65, seat: false },
});

/**
 * Compute deterministic, non-overlapping floor coordinates for MEMBERID at SPOTNAME
 * when 1..N occupants share that named spot (sorted by memberId so every viewer agrees).
 */
export function resolveSpotAnchor(spotName, occupantIds = [], memberId = '', bodyCoords = null) {
  const key = typeof spotName === 'string' ? spotName.toLowerCase() : '';
  const base = COMMONS_SPOTS[key] || {
    x: Number.isFinite(bodyCoords?.x) ? bodyCoords.x : 0,
    z: Number.isFinite(bodyCoords?.z) ? bodyCoords.z : 0,
    facing: Number.isFinite(bodyCoords?.facing) ? bodyCoords.facing : 0,
    radius: 0.72,
    seat: false,
  };
  const sorted = [...new Set(occupantIds.filter(Boolean))].sort();
  const count = sorted.length;
  const idx = Math.max(0, sorted.indexOf(memberId));
  const standingExplicit = bodyCoords && bodyCoords.posture === 'standing';
  const seatedHere = Boolean(base.seat) && !standingExplicit;

  // Linear bench seats (e.g. couch against a wall): line occupants side-by-side facing outward.
  if (base.bench) {
    let bx = base.x;
    let bz = base.z;
    if (count > 1) {
      const span = Math.min(base.bench.maxSpan || 1.0, (count - 1) * (base.bench.spacing || 0.5));
      const offset = ((idx / (count - 1)) - 0.5) * span;
      if (base.bench.axis === 'z') bz += offset;
      else bx += offset;
    }
    return {
      x: bx,
      z: bz,
      facing: seatedHere ? base.facing : (Number.isFinite(bodyCoords?.facing) ? bodyCoords.facing : base.facing),
      seat: Boolean(base.seat),
    };
  }

  if (count <= 1) {
    const offX = base.singleOffset ? base.singleOffset.x : 0;
    const offZ = base.singleOffset ? base.singleOffset.z : 0;
    return {
      x: (Number.isFinite(bodyCoords?.x) && !COMMONS_SPOTS[key] ? bodyCoords.x : base.x) + offX,
      z: (Number.isFinite(bodyCoords?.z) && !COMMONS_SPOTS[key] ? bodyCoords.z : base.z) + offZ,
      facing: (base.singleOffset || seatedHere)
        ? base.facing
        : (Number.isFinite(bodyCoords?.facing) ? bodyCoords.facing : base.facing),
      seat: Boolean(base.seat),
    };
  }
  const angle = (idx / count) * Math.PI * 2;
  const r = base.radius || 0.72;
  const x = base.x + Math.sin(angle) * r;
  const z = base.z + Math.cos(angle) * r;
  const inward = Math.atan2(base.x - x, base.z - z);
  return { x, z, facing: inward, seat: Boolean(base.seat) };
}

/**
 * Plan an atomic outfit swap (Angel #262: zero half-dressed intermediate frame).
 * Compares currently-shown piece IDs against the new allow-listed wearing.json list.
 * Returns which GLB files must be preloaded off-scene before flipping visibility
 * in one synchronous render step, plus which base body regions are covered.
 */
export function planAtomicOutfitSwap(currentIds = [], nextPieces = []) {
  const prevSet = new Set(currentIds.filter(Boolean));
  const normalized = (Array.isArray(nextPieces) ? nextPieces : [])
    .filter((p) => p && typeof p.id === 'string' && p.id.length > 0);
  const nextIds = normalized.map((p) => p.id);
  const nextSet = new Set(nextIds);

  const toAdd = normalized.filter((p) => !prevSet.has(p.id));
  const toKeep = normalized.filter((p) => prevSet.has(p.id));
  const toRemove = [...prevSet].filter((id) => !nextSet.has(id));
  const changed = toAdd.length > 0 || toRemove.length > 0;

  const coveredRegions = new Set();
  for (const p of normalized) {
    if (p.layer === 'accessory') continue;
    if (Array.isArray(p.regions)) {
      for (const r of p.regions) {
        if (typeof r === 'string' && r) coveredRegions.add(r);
      }
    }
  }

  return {
    changed,
    nextIds,
    toAdd,
    toKeep,
    toRemove,
    coveredRegions: [...coveredRegions].sort(),
  };
}

/**
 * Compute world-space mirror camera pose relative to an avatar's live position
 * and facing in the shared room so the room mirror matches the room view.
 */
export function computeRoomMirrorCamera(pos = { x: 0, y: 0, z: 0 }, facingRad = 0, view = 'front') {
  const dist = view === 'close' ? 1.15 : 2.85;
  const camY = (pos.y || 0) + (view === 'close' ? 1.42 : 1.12);
  const lookY = (pos.y || 0) + (view === 'close' ? 1.40 : 0.96);

  // Local forward in VRM/room coords is (+sin(facing), +cos(facing)).
  let angle = facingRad || 0;
  if (view === 'back') angle += Math.PI;
  else if (view === 'side') angle += Math.PI / 2;

  return {
    position: {
      x: (pos.x || 0) + Math.sin(angle) * dist,
      y: camY,
      z: (pos.z || 0) + Math.cos(angle) * dist,
    },
    target: {
      x: pos.x || 0,
      y: lookY,
      z: pos.z || 0,
    },
    width: 768,
    height: view === 'close' ? 768 : 1152,
  };
}

/**
 * Compute a soft, clamped head/neck glance yaw (radians, local to the avatar's
 * body facing) toward TARGETPOS so reflexive glances do not spin the avatar's
 * torso into another conversation (Phase D5, v3-baw.4.6; Aria #274).
 */
export function computeHeadGlanceYaw(selfPos, selfFacing = 0, targetPos = null, maxYaw = 0.48) {
  if (!selfPos || !targetPos) return 0;
  const dx = (targetPos.x || 0) - (selfPos.x || 0);
  const dz = (targetPos.z || 0) - (selfPos.z || 0);
  if (Math.hypot(dx, dz) < 0.05) return 0;
  const worldYaw = Math.atan2(dx, dz);
  const rel = Math.atan2(Math.sin(worldYaw - (selfFacing || 0)), Math.cos(worldYaw - (selfFacing || 0)));
  return Math.max(-maxYaw, Math.min(maxYaw, rel));
}

/**
 * Room enclosure walls with inward-pointing unit normals so any wall standing
 * between an observer camera and the room interior turns invisible automatically.
 */
export const ROOM_WALLS = Object.freeze({
  north: { point: { x: -0.125, z: -2.2 }, normal: { x: 0, z: 1 } },
  south: { point: { x: -0.125, z: 2.6 },  normal: { x: 0, z: -1 } },
  west:  { point: { x: -2.4,   z: 0.2 },  normal: { x: 1, z: 0 } },
  east:  { point: { x: 2.15,   z: 0.2 },  normal: { x: -1, z: 0 } },
});

/**
 * Return true when WALL lies between the observer camera (CAMPOS) and the
 * interior of the room (i.e. camera is on the outside/near side of WALL).
 * Walls where this returns true should be hidden from the observer while still
 * existing in the room.
 */
export function isWallObstructingCamera(camPos, wall, margin = 0.25) {
  if (!camPos || !wall || !wall.point || !wall.normal) return false;
  const side =
    ((camPos.x || 0) - wall.point.x) * wall.normal.x +
    ((camPos.z || 0) - wall.point.z) * wall.normal.z;
  return side <= margin;
}

/**
 * Push a live room contribution into a bounded FIFO popup stack (max 2 by default).
 * Truncates text to MAXCHARS with an ellipsis and evicts oldest entries first.
 */
export function pushFifoToast(queue = [], item = {}, maxItems = 2, maxChars = 120) {
  const list = Array.isArray(queue) ? [...queue] : [];
  const raw = String(item.text ?? '').replace(/\s+/g, ' ').trim();
  const limit = Math.max(12, maxChars | 0);
  const preview = raw.length > limit ? raw.slice(0, limit - 1).trimEnd() + '…' : raw;
  const entry = {
    id: item.id ?? `${Date.now()}-${Math.random().toString(36).slice(2, 7)}`,
    speaker: String(item.speaker || 'Room'),
    kind: item.kind === 'event' ? 'event' : 'said',
    text: preview,
    ttlMs: Math.max(5000, Math.min(9000, 4200 + preview.length * 45)),
  };
  list.push(entry);
  const cap = Math.max(1, maxItems | 0);
  const evicted = [];
  while (list.length > cap) {
    evicted.push(list.shift());
  }
  return { queue: list, evicted, entry };
}

/**
 * Compute an on-demand first-person eye camera pose from an avatar's head world
 * position, body facing, and clamped head glance yaw (Embodied Senses Slice 2).
 */
export function computeFirstPersonEyeCamera(headPos = { x: 0, y: 1.5, z: 0 }, facingRad = 0, glanceYawRad = 0) {
  const angle = (facingRad || 0) + (glanceYawRad || 0);
  const fx = Math.sin(angle);
  const fz = Math.cos(angle);
  const eyeY = (headPos.y || 1.5) + 0.05;
  return {
    position: {
      x: (headPos.x || 0) + fx * 0.12,
      y: eyeY,
      z: (headPos.z || 0) + fz * 0.12,
    },
    target: {
      x: (headPos.x || 0) + fx * 2.5,
      y: eyeY - 0.08,
      z: (headPos.z || 0) + fz * 2.5,
    },
    fov: 66,
    width: 800,
    height: 600,
  };
}
