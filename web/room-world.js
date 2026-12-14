// Declarative multi-room world floorplan & portal primitives (Slice 1, docs/design/multi-room-world.md).
// Pure ES module with zero Three.js coupling so both the 3D browser client and Node tests share one source of truth.

export const COMMONS_SPOTS = Object.freeze({
  centre:    { x: 0.0,  z: -1.05, facing: 0.0,            radius: 0.45, seat: false },
  // Table sits at (0, 0.4) width 1.35 x depth 0.78 with 4 exact chairs matching room-3d-scene.js.
  worktable: {
    x: 0.0, z: 0.4, facing: Math.PI, radius: 0.78, seat: true,
    singleOffset: { x: 0.0, z: 0.78 },
    seats: [
      { x: 0.0,   z: 1.18,  facing: Math.PI },
      { x: 0.0,   z: -0.38, facing: 0 },
      { x: -0.88, z: 0.40,  facing: Math.PI / 2 },
      { x: 0.88,  z: 0.40,  facing: -Math.PI / 2 },
    ],
  },
  window:    { x: -1.4, z: 0.8,   facing: 1.1,            radius: 0.65, seat: false },
  bookshelf: { x: 0.2,  z: -1.22, facing: Math.PI,        radius: 0.55, seat: false },
  // Couch sits against west wall (backrest at x=-2.05, cushion x in [-2.1,-1.35], z in [-1.6,-0.1]):
  // seated occupants sit along the linear bench at x=-1.60 facing +X (Math.PI/2) out into the room.
  couch:          { x: -1.60,z: -0.85, facing: Math.PI / 2,    radius: 0.78, seat: true, bench: { axis: 'z', spacing: 0.50, maxSpan: 1.0 } },
  coffee_table:   { x: -0.35,z: -1.00, facing: -Math.PI / 2,   radius: 0.50, seat: false },
  bulletin_board: { x: -0.95,z: -1.78, facing: Math.PI,        radius: 0.45, seat: false },
  christmas_tree: { x: 1.05, z: -0.78, facing: 2.43,           radius: 0.55, seat: false },
  doorway:        { x: 1.6,  z: 1.2,   facing: -2.2,           radius: 0.65, seat: false },
});

export const ROOM_WALLS = Object.freeze({
  north: { point: { x: -0.125, z: -2.2 }, normal: { x: 0, z: 1 } },
  south: { point: { x: -0.125, z: 2.6 },  normal: { x: 0, z: -1 } },
  west:  { point: { x: -2.4,   z: 0.2 },  normal: { x: 1, z: 0 } },
  east:  { point: { x: 2.15,   z: 0.2 },  normal: { x: -1, z: 0 } },
});

export const ROOM_LANDMARKS = Object.freeze([
  { id: 'bulletin_board', label: 'bulletin board', x: -1.28, y: 1.55, z: -2.14, stability: 'dynamic' },
  { id: 'window',         label: 'west window',    x: -2.35, y: 1.50, z: 0.60,  stability: 'dynamic' },
  { id: 'radio',          label: 'tabletop radio', x: 0.48,  y: 0.85, z: 0.22,  stability: 'dynamic' },
  { id: 'worktable',      label: 'worktable',      x: 0.0,   y: 0.75, z: 0.40,  stability: 'dynamic' },
  { id: 'coffee_table',   label: 'coffee table',   x: -0.95, y: 0.40, z: -0.85, stability: 'dynamic' },
  { id: 'couch',          label: 'couch',          x: -1.72, y: 0.55, z: -0.85, stability: 'static' },
  { id: 'bookshelf',      label: 'bookshelf',      x: 0.20,  y: 1.10, z: -1.96, stability: 'static' },
  { id: 'doorway',        label: 'doorway',        x: 2.30,  y: 1.10, z: 1.20,  stability: 'static' },
  { id: 'christmas_tree', label: 'Christmas tree', x: 1.78,  y: 1.15, z: -1.62, stability: 'static' },
]);

// Obstacles preserve both box and circle footprints + seatOnly behavior for Commons parity,
// while separating walk blocking (y < 0.8m furniture) from eye-height sight occlusion (y ~ 1.55m).
export const ROOM_OBSTACLES = Object.freeze([
  { id: 'worktable',      shape: 'box',    x0: -0.78, x1: 0.78,  z0: -0.06, z1: 0.86,  seatOnly: false, blocksWalk: true, blocksSight: false },
  { id: 'coffee_table',   shape: 'box',    x0: -1.24, x1: -0.66, z0: -1.36, z1: -0.34, seatOnly: false, blocksWalk: true, blocksSight: false },
  { id: 'bookshelf',      shape: 'box',    x0: -0.60, x1: 1.00,  z0: -2.22, z1: -1.70, seatOnly: false, blocksWalk: true, blocksSight: true },
  { id: 'christmas_tree', shape: 'circle', x: 1.78,   z: -1.62,  r: 0.62,              seatOnly: false, blocksWalk: true, blocksSight: true },
  { id: 'couch',          shape: 'box',    x0: -2.22, x1: -1.30, z0: -1.64, z1: -0.06, seatOnly: true,  blocksWalk: true, blocksSight: false },
  { id: 'chair_south',    shape: 'circle', x: 0.0,    z: 1.18,   r: 0.34,              seatOnly: true,  blocksWalk: true, blocksSight: false },
  { id: 'chair_north',    shape: 'circle', x: 0.0,    z: -0.38,  r: 0.34,              seatOnly: true,  blocksWalk: true, blocksSight: false },
  { id: 'chair_west',     shape: 'circle', x: -0.88,  z: 0.40,   r: 0.34,              seatOnly: true,  blocksWalk: true, blocksSight: false },
  { id: 'chair_east',     shape: 'circle', x: 0.88,   z: 0.40,   r: 0.34,              seatOnly: true,  blocksWalk: true, blocksSight: false },
]);

export const WORLD_ROOMS = Object.freeze({
  commons: Object.freeze({
    id: 'commons',
    label: 'the shared room',
    indoor: true,
    bounds: Object.freeze({ minX: -2.4, maxX: 2.15, minZ: -2.2, maxZ: 2.6 }),
    walkBounds: Object.freeze({ minX: -2.12, maxX: 2.12, minZ: -1.88, maxZ: 1.88 }),
    walls: ROOM_WALLS,
    spots: COMMONS_SPOTS,
    obstacles: ROOM_OBSTACLES,
    landmarks: ROOM_LANDMARKS,
  }),
});

// Slice 1 starts with Commons-only parity (no cross-room portals enabled yet).
export const WORLD_PORTALS = Object.freeze([]);

export const DEFAULT_WORLD = Object.freeze({
  rooms: WORLD_ROOMS,
  portals: WORLD_PORTALS,
});

export function getRoomSpec(roomId = 'commons', world = DEFAULT_WORLD) {
  const rooms = (world && world.rooms) || WORLD_ROOMS;
  const key = typeof roomId === 'string' ? roomId.trim().toLowerCase() : 'commons';
  return rooms[key] || rooms.commons || null;
}

export function roomForPoint(x, z, world = DEFAULT_WORLD) {
  const rooms = (world && world.rooms) || WORLD_ROOMS;
  if (!Number.isFinite(x) || !Number.isFinite(z)) return null;
  for (const room of Object.values(rooms)) {
    const b = room && room.bounds;
    if (!b) continue;
    if (x >= b.minX && x <= b.maxX && z >= b.minZ && z <= b.maxZ) return room.id;
  }
  return null;
}

export function portalsForRoom(roomId = 'commons', world = DEFAULT_WORLD) {
  const portals = (world && Array.isArray(world.portals)) ? world.portals : WORLD_PORTALS;
  const key = typeof roomId === 'string' ? roomId.trim().toLowerCase() : 'commons';
  return portals.filter((p) => p && (p.fromRoom === key || p.toRoom === key));
}

/**
 * Check whether PORTAL can physically and permissibly be traversed by a body
 * of width BODYWIDTH (default 0.48m = 2 * 0.24m avatar radius).
 * Keeps aperture, access permission, and physical obstruction independent.
 */
export function isPortalTraversable(portal, { bodyWidth = 0.48, authorized = true } = {}) {
  if (!portal) return false;
  if (portal.aperture !== 'open') return false;
  const access = portal.access || 'shared';
  if (access === 'locked') return false;
  if (access === 'knock_required' && !authorized) return false;
  if (Number.isFinite(portal.width) && portal.width < bodyWidth) return false;
  if (portal.obstructedWalk === true) return false;
  return true;
}

/**
 * Check whether line-of-sight passes through PORTAL at eye height.
 * An open doorway blocked only by low furniture (obstructedWalk=true,
 * obstructedSight=false) remains sight-open.
 */
export function isPortalSightOpen(portal) {
  if (!portal) return false;
  if (portal.aperture !== 'open') return false;
  if (portal.obstructedSight === true) return false;
  return true;
}

/**
 * Build an immutable movement / threshold-crossing receipt separating command,
 * measured displacement, and confirmed resulting place (docs/design/multi-room-world.md §3.3).
 */
export function makeCrossingReceipt({
  actId = '',
  fromPlace = 'commons',
  poseRev = 0,
  requestedM = 0,
  actualM = 0,
  blocked = false,
  observedAt = '',
  confirmedPlace = fromPlace,
} = {}) {
  return Object.freeze({
    actId: String(actId || ''),
    fromPlace: String(fromPlace || 'commons'),
    poseRev: Number.isFinite(poseRev) ? poseRev : 0,
    requestedM: Number.isFinite(requestedM) ? Number(requestedM.toFixed(3)) : 0,
    actualM: Number.isFinite(actualM) ? Number(actualM.toFixed(3)) : 0,
    blocked: Boolean(blocked),
    observedAt: String(observedAt || ''),
    confirmedPlace: String(confirmedPlace || fromPlace || 'commons'),
    crossed: String(confirmedPlace || fromPlace) !== String(fromPlace || 'commons'),
  });
}
