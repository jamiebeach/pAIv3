// Pure deterministic room-geometry & atomic outfit-swap logic (Phase D3, v3-baw.4.4).
// Imported by web/room-3d.js in the browser and directly by Node unit tests.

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

/**
 * Compute deterministic, non-overlapping floor coordinates for MEMBERID at SPOTNAME
 * when 1..N occupants share that named spot (sorted by memberId so every viewer agrees).
 */
export function resolveSpotAnchor(spotName, occupantIds = [], memberId = '', bodyCoords = null) {
  // Free-coordinate operator locomotion: honor explicit (x, z, facing) directly.
  if (memberId === 'operator' && Number.isFinite(bodyCoords?.x) && Number.isFinite(bodyCoords?.z)) {
    return {
      x: bodyCoords.x,
      z: bodyCoords.z,
      facing: Number.isFinite(bodyCoords.facing) ? bodyCoords.facing : 0,
      seat: bodyCoords.posture === 'sitting',
    };
  }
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

  // Discrete authored chairs (e.g. the 4 chairs around the worktable): assign each
  // occupant to an actual chair facing inward so nobody clips the table or faces away.
  if (Array.isArray(base.seats) && base.seats.length > 0) {
    const s = base.seats[idx % base.seats.length];
    return {
      x: s.x,
      z: s.z,
      facing: seatedHere
        ? s.facing
        : (Number.isFinite(bodyCoords?.facing) ? bodyCoords.facing : s.facing),
      seat: Boolean(base.seat),
    };
  }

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
      facing: seatedHere
        ? base.facing
        : (Number.isFinite(bodyCoords?.facing) ? bodyCoords.facing : base.facing),
      seat: Boolean(base.seat),
    };
  }
  const angle = (idx / count) * Math.PI * 2;
  const r = base.radius || 0.72;
  const rawX = base.x + Math.sin(angle) * r;
  const rawZ = base.z + Math.cos(angle) * r;
  const pt = base.seat ? { x: rawX, z: rawZ } : resolveObstacleCollisions(rawX, rawZ, { seated: false });
  const inward = Math.atan2(base.x - pt.x, base.z - pt.z);
  const facing = seatedHere
    ? inward
    : (Number.isFinite(bodyCoords?.facing) ? bodyCoords.facing : inward);
  return { x: pt.x, z: pt.z, facing, seat: Boolean(base.seat) };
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
 *
 * When OTHERHEADS ([{ id, x, y, z }, ...]) are supplied, prevents close-range
 * clipping into a nearby avatar's head/hair mesh (v3-3lk):
 *   1. Pulls the forward eye offset back from +0.12m toward -0.08m (staying
 *      inside ROOM_WALLS) so close neighbors (~0.45-0.55m) stay cleanly framed
 *      outside the near plane without hiding them.
 *   2. Raises near clip to 0.12m during the look frame.
 *   3. Returns hideMemberIds for any peer still within 0.32m of the camera
 *      origin (overlapping head volume) so the frame never renders from inside
 *      a skull/eyeball mesh.
 */
export function computeFirstPersonEyeCamera(
  headPos = { x: 0, y: 1.5, z: 0 },
  facingRad = 0,
  glanceYawRad = 0,
  otherHeads = [],
) {
  const angle = (facingRad || 0) + (glanceYawRad || 0);
  const fx = Math.sin(angle);
  const fz = Math.cos(angle);
  const hx = headPos.x || 0;
  const eyeY = (headPos.y || 1.5) + 0.05;
  const hz = headPos.z || 0;

  const nominalOffset = 0.12;
  const minOffset = -0.08;
  const minClearance = 0.45;
  const clipHideDist = 0.32;
  const wallMargin = 0.08;

  const insideWalls = (px, pz) => {
    for (const wall of Object.values(ROOM_WALLS)) {
      const side = (px - wall.point.x) * wall.normal.x + (pz - wall.point.z) * wall.normal.z;
      if (side < wallMargin) return false;
    }
    return true;
  };

  let offset = nominalOffset;
  const peers = Array.isArray(otherHeads) ? otherHeads : [];
  if (peers.length > 0) {
    // Check if any peer head is closer than minClearance to the nominal camera.
    let needPullback = false;
    for (const p of peers) {
      if (!p || !Number.isFinite(p.x) || !Number.isFinite(p.z)) continue;
      const py = Number.isFinite(p.y) ? p.y : eyeY;
      const dNom = Math.hypot((hx + fx * nominalOffset) - p.x, eyeY - py, (hz + fz * nominalOffset) - p.z);
      if (dNom < minClearance) {
        needPullback = true;
        break;
      }
    }
    if (needPullback) {
      // Sample from nominalOffset back to minOffset to find the forward-most
      // offset that achieves minClearance (or maximizes minimum peer distance)
      // while remaining inside room walls.
      let bestOffset = nominalOffset;
      let bestMinDist = -1;
      for (let i = 0; i <= 20; i += 1) {
        const cand = nominalOffset - (nominalOffset - minOffset) * (i / 20);
        const cx = hx + fx * cand;
        const cz = hz + fz * cand;
        if (cand < nominalOffset && !insideWalls(cx, cz)) continue;
        let minD = Infinity;
        for (const p of peers) {
          if (!p || !Number.isFinite(p.x) || !Number.isFinite(p.z)) continue;
          const py = Number.isFinite(p.y) ? p.y : eyeY;
          const d = Math.hypot(cx - p.x, eyeY - py, cz - p.z);
          if (d < minD) minD = d;
        }
        if (minD >= minClearance) {
          bestOffset = cand;
          bestMinDist = minD;
          break;
        }
        if (minD > bestMinDist) {
          bestMinDist = minD;
          bestOffset = cand;
        }
      }
      offset = bestOffset;
    }
  }

  const camX = hx + fx * offset;
  const camZ = hz + fz * offset;
  const hideMemberIds = [];
  for (const p of peers) {
    if (!p || !p.id || !Number.isFinite(p.x) || !Number.isFinite(p.z)) continue;
    const py = Number.isFinite(p.y) ? p.y : eyeY;
    const d = Math.hypot(camX - p.x, eyeY - py, camZ - p.z);
    if (d < clipHideDist) hideMemberIds.push(p.id);
  }

  return {
    position: {
      x: camX,
      y: eyeY,
      z: camZ,
    },
    target: {
      x: hx + fx * 2.5,
      y: eyeY - 0.08,
      z: hz + fz * 2.5,
    },
    fov: 66,
    near: 0.12,
    width: 800,
    height: 600,
    hideMemberIds,
  };
}

/**
 * Compute live time-of-day lighting and west-window weather palette (Slice 1).
 * Uses server room atmosphere when present, falling back to local wall clock.
 */
export function computeRoomAtmosphere(atmo = null, fallbackDate = new Date()) {
  const d = fallbackDate instanceof Date ? fallbackDate : new Date();
  const rawHour = atmo && Number.isFinite(atmo.hour) ? atmo.hour : d.getHours() + d.getMinutes() / 60;
  const hour = ((rawHour % 24) + 24) % 24;
  const partOfDay = (atmo && typeof atmo.part_of_day === 'string' && atmo.part_of_day) || (
    hour >= 5 && hour < 7.5 ? 'dawn' :
    hour >= 7.5 && hour < 11.5 ? 'morning' :
    hour >= 11.5 && hour < 16.5 ? 'afternoon' :
    hour >= 16.5 && hour < 19.5 ? 'dusk' : 'night'
  );
  const weather = (atmo && typeof atmo.weather === 'string' && atmo.weather) || 'clear';
  const weatherLabel = (atmo && typeof atmo.weather_label === 'string' && atmo.weather_label) || null;
  const tempC = atmo && Number.isFinite(atmo.temp_c) ? Math.round(atmo.temp_c) : null;
  const gloomy = ['overcast', 'fog', 'drizzle', 'rain', 'storm'].includes(weather);
  const lampOn = atmo && typeof atmo.indoor_light === 'boolean'
    ? atmo.indoor_light
    : (atmo && typeof atmo.lamp === 'boolean'
      ? atmo.lamp
      : (hour < 7.5 || hour >= 16.5 || gloomy));

  const presets = {
    dawn:      { sunColor: 0xffb98a, sunIntensity: 1.15, sunPos: [-3.4, 2.3, 1.8], hemiSky: 0xd2d6f5, hemiGround: 0x3d3336, hemiIntensity: 0.78, skyTop: '#33416e', skyBottom: '#f2a679', stars: 0.25 },
    morning:   { sunColor: 0xfff0d6, sunIntensity: 1.65, sunPos: [-3.0, 3.6, 2.0], hemiSky: 0xe3eeff, hemiGround: 0x463c35, hemiIntensity: 0.94, skyTop: '#4888d4', skyBottom: '#c7e3fa', stars: 0 },
    afternoon: { sunColor: 0xffe4bd, sunIntensity: 1.72, sunPos: [-3.3, 3.8, 2.3], hemiSky: 0xdde8ff, hemiGround: 0x443931, hemiIntensity: 0.90, skyTop: '#3975c4', skyBottom: '#cfe0f4', stars: 0 },
    dusk:      { sunColor: 0xff9454, sunIntensity: 1.08, sunPos: [-3.6, 2.1, 2.2], hemiSky: 0x908dc2, hemiGround: 0x33282b, hemiIntensity: 0.66, skyTop: '#242d58', skyBottom: '#e88250', stars: 0.35 },
    night:     { sunColor: 0x7ea2d9, sunIntensity: 0.42, sunPos: [-3.2, 3.4, 1.9], hemiSky: 0x4e6087, hemiGround: 0x241f26, hemiIntensity: 0.50, skyTop: '#080e1c', skyBottom: '#1a2742', stars: 0.95 },
  };
  const p = { ...(presets[partOfDay] || presets.afternoon) };
  let clouds = 0;
  let precip = 'none';
  if (weather === 'partly-cloudy') {
    clouds = 0.45; p.sunIntensity *= 0.86; p.stars *= 0.5;
  } else if (weather === 'overcast' || weather === 'fog') {
    clouds = 0.88; p.sunIntensity *= 0.56; p.stars = 0;
    p.skyTop = partOfDay === 'night' ? '#121824' : '#6b7788';
    p.skyBottom = partOfDay === 'night' ? '#202836' : '#a7b2bf';
  } else if (weather === 'drizzle' || weather === 'rain' || weather === 'storm') {
    clouds = 0.95; precip = 'rain'; p.sunIntensity *= 0.48; p.stars = 0;
    p.skyTop = partOfDay === 'night' ? '#0d1421' : '#4d5b6e';
    p.skyBottom = partOfDay === 'night' ? '#1c2638' : '#8595a8';
  } else if (weather === 'snow') {
    clouds = 0.72; precip = 'snow'; p.sunIntensity *= 0.72; p.stars *= 0.2;
    p.skyTop = partOfDay === 'night' ? '#192235' : '#8295ad';
    p.skyBottom = partOfDay === 'night' ? '#2b384f' : '#cad6e4';
  }

  const lampIntensity = lampOn ? (partOfDay === 'night' ? 1.95 : 1.45) : 0.18;
  const lampEmissive = lampOn ? (partOfDay === 'night' ? 0.95 : 0.72) : 0.12;
  const cap = partOfDay[0].toUpperCase() + partOfDay.slice(1);
  const parts = [cap];
  if (weatherLabel) parts.push(weatherLabel);
  if (tempC !== null) parts.push(`${tempC}°C`);
  return {
    hour, partOfDay, weather, weatherLabel, tempC, lampOn,
    ...p, clouds, precip, lampIntensity, lampEmissive,
    badgeText: parts.join(' · '),
  };
}

/**
 * Paint the west window sky, moon/sun, drifting clouds, rain/snow, and muntins
 * onto a 2D canvas context. Pure 2D canvas so it works with zero Three.js coupling.
 */
export function paintRoomWindow(ctx, w, h, pal, t = 0) {
  if (!ctx || !pal) return;
  const g = ctx.createLinearGradient(0, 0, 0, h);
  g.addColorStop(0, pal.skyTop || '#24345a');
  g.addColorStop(1, pal.skyBottom || '#8aa8cf');
  ctx.fillStyle = g;
  ctx.fillRect(0, 0, w, h);

  // Stars + soft moon at night/twilight when sky is clear enough
  if (pal.stars > 0.1) {
    ctx.fillStyle = `rgba(235, 244, 255, ${Math.min(0.9, pal.stars)})`;
    for (let i = 0; i < 26; i += 1) {
      const sx = ((i * 73 + 19) % 240) / 240 * w;
      const sy = ((i * 41 + 11) % 150) / 240 * h;
      const tw = 0.55 + 0.45 * Math.sin(t * 1.4 + i * 2.1);
      ctx.globalAlpha = pal.stars * tw;
      ctx.fillRect(sx, sy, i % 4 === 0 ? 2.2 : 1.4, i % 4 === 0 ? 2.2 : 1.4);
    }
    ctx.globalAlpha = 1;
    if (pal.partOfDay === 'night' && pal.clouds < 0.7) {
      ctx.fillStyle = 'rgba(236, 242, 255, 0.85)';
      ctx.beginPath();
      ctx.arc(w * 0.72, h * 0.26, w * 0.075, 0, Math.PI * 2);
      ctx.fill();
    }
  } else if (pal.clouds < 0.8) {
    const sunY = pal.partOfDay === 'dawn' || pal.partOfDay === 'dusk' ? h * 0.68 : h * 0.28;
    const rg = ctx.createRadialGradient(w * 0.62, sunY, 4, w * 0.62, sunY, w * 0.26);
    rg.addColorStop(0, 'rgba(255, 246, 214, 0.88)');
    rg.addColorStop(1, 'rgba(255, 230, 170, 0)');
    ctx.fillStyle = rg;
    ctx.fillRect(0, 0, w, h);
  }

  // Drifting clouds
  if (pal.clouds > 0.05) {
    const col = pal.partOfDay === 'night' ? 'rgba(42, 54, 78, 0.55)' : 'rgba(225, 232, 242, 0.48)';
    ctx.fillStyle = col;
    const count = Math.round(3 + pal.clouds * 5);
    for (let i = 0; i < count; i += 1) {
      const speed = 4 + (i % 3) * 2.2;
      const cx = (((i * 61 + t * speed) % (w + 90)) - 45);
      const cy = h * (0.18 + (i % 4) * 0.14);
      const rw = w * (0.18 + (i % 3) * 0.06);
      const rh = h * 0.075;
      ctx.beginPath();
      ctx.ellipse(cx, cy, rw, rh, 0, 0, Math.PI * 2);
      ctx.fill();
    }
  }

  // Gentle rain streaks or drifting snow
  if (pal.precip === 'rain') {
    ctx.strokeStyle = pal.partOfDay === 'night' ? 'rgba(175, 205, 245, 0.42)' : 'rgba(215, 230, 248, 0.55)';
    ctx.lineWidth = 1.4;
    ctx.beginPath();
    for (let i = 0; i < 34; i += 1) {
      const rx = ((i * 37 + t * 28) % (w + 20)) - 10;
      const ry = ((i * 53 + t * 195) % (h + 24)) - 12;
      ctx.moveTo(rx, ry);
      ctx.lineTo(rx - 4, ry + 14);
    }
    ctx.stroke();
  } else if (pal.precip === 'snow') {
    ctx.fillStyle = 'rgba(242, 247, 255, 0.8)';
    for (let i = 0; i < 32; i += 1) {
      const sx = ((i * 43 + Math.sin(t + i) * 14) % w + w) % w;
      const sy = ((i * 59 + t * 34) % (h + 10)) - 5;
      ctx.beginPath();
      ctx.arc(sx, sy, 1.8 + (i % 3) * 0.7, 0, Math.PI * 2);
      ctx.fill();
    }
  }

  // Wooden window frame + muntin panes
  ctx.strokeStyle = '#3b2d23';
  ctx.lineWidth = Math.max(6, Math.round(w * 0.032));
  ctx.strokeRect(0, 0, w, h);
  ctx.lineWidth = Math.max(3, Math.round(w * 0.016));
  ctx.beginPath();
  ctx.moveTo(w / 2, 0); ctx.lineTo(w / 2, h);
  ctx.moveTo(0, h / 2); ctx.lineTo(w, h / 2);
  ctx.stroke();
}

/**
 * Deterministic 4x3 layout for up to 12 pinned photos/cards on the 1.44m x 0.94m
 * cork bulletin board mounted on the north wall.
 */
export function computeBulletinPinLayout(slot = 0) {
  const idx = Math.max(0, Math.min(11, Number.isFinite(slot) ? Math.floor(slot) : 0));
  const col = idx % 4;
  const row = Math.floor(idx / 4);
  const x = (col - 1.5) * 0.335;
  const y = (1 - row) * 0.285;
  const tilts = [-0.045, 0.038, -0.028, 0.048, 0.032, -0.042, 0.025, -0.036, -0.03, 0.044, -0.022, 0.035];
  const colors = [0xd64545, 0x3b82f6, 0xeab308, 0x22c55e, 0xe879f9, 0xf97316];
  return { x, y, rotZ: tilts[idx], pinColor: colors[idx % colors.length] };
}

/**
 * Paint a Polaroid photo frame (aspect-preserving center crop) or cream index
 * card onto a 2D canvas for a 3D bulletin board pin.
 */
export function paintBulletinPin(ctx, w, h, pin = {}, img = null) {
  if (!ctx) return;
  const isPhoto = Boolean(pin.has_image);
  ctx.fillStyle = isPhoto ? '#f7f5ef' : '#f5ecd4';
  ctx.fillRect(0, 0, w, h);
  ctx.strokeStyle = 'rgba(40, 32, 24, 0.22)';
  ctx.lineWidth = 4;
  ctx.strokeRect(2, 2, w - 4, h - 4);

  const caption = String(pin.caption || '').trim();
  const by = String(pin.name || '').trim();

  if (isPhoto) {
    const pad = Math.round(w * 0.07);
    const boxW = w - pad * 2;
    const boxH = Math.round(h * 0.72);
    if (img && img.width > 0 && img.height > 0) {
      const boxAspect = boxW / boxH;
      const imgAspect = img.width / img.height;
      let sx = 0, sy = 0, sw = img.width, sh = img.height;
      if (imgAspect > boxAspect) {
        sw = img.height * boxAspect;
        sx = (img.width - sw) / 2;
      } else {
        sh = img.width / boxAspect;
        sy = (img.height - sh) / 2;
      }
      ctx.drawImage(img, sx, sy, sw, sh, pad, pad, boxW, boxH);
    } else {
      ctx.fillStyle = '#2a303c';
      ctx.fillRect(pad, pad, boxW, boxH);
    }
    ctx.fillStyle = '#2d2926';
    ctx.font = `600 ${Math.round(h * 0.068)}px system-ui, sans-serif`;
    ctx.textAlign = 'center';
    const label = caption.length > 26 ? caption.slice(0, 25) + '…' : caption;
    ctx.fillText(label, w / 2, pad + boxH + Math.round(h * 0.11));
    if (by) {
      ctx.fillStyle = '#6b6258';
      ctx.font = `${Math.round(h * 0.052)}px system-ui, sans-serif`;
      ctx.fillText(by, w / 2, pad + boxH + Math.round(h * 0.18));
    }
  } else {
    ctx.fillStyle = '#2c2520';
    ctx.font = `600 ${Math.round(h * 0.082)}px system-ui, sans-serif`;
    ctx.textAlign = 'left';
    const words = caption.split(/\s+/).filter(Boolean);
    const lines = [];
    let cur = '';
    for (const word of words) {
      const next = cur ? `${cur} ${word}` : word;
      if (next.length > 18 && cur) { lines.push(cur); cur = word; }
      else cur = next;
      if (lines.length >= 4) break;
    }
    if (cur && lines.length < 4) lines.push(cur);
    lines.forEach((ln, i) => ctx.fillText(ln, Math.round(w * 0.09), Math.round(h * (0.28 + i * 0.14))));
    if (by) {
      ctx.fillStyle = '#6c5d4c';
      ctx.font = `${Math.round(h * 0.062)}px system-ui, sans-serif`;
      ctx.fillText(`— ${by}`, Math.round(w * 0.09), Math.round(h * 0.88));
    }
  }
}

/**
 * Clamp a floor walk destination inside the commons room interior and push
 * gently out of solid furniture footprints (worktable at x in [-0.76,0.76], z in [-0.05,0.85]).
 */
export function clampRoomWalkPoint(x, z) {
  let nx = Math.max(-2.10, Math.min(2.10, Number.isFinite(x) ? x : 0));
  let nz = Math.max(-1.85, Math.min(1.85, Number.isFinite(z) ? z : 0));
  // Worktable solid obstacle with small avatar radius padding
  const tx0 = -0.82, tx1 = 0.82, tz0 = -0.08, tz1 = 0.88;
  if (nx > tx0 && nx < tx1 && nz > tz0 && nz < tz1) {
    const dLeft = Math.abs(nx - tx0);
    const dRight = Math.abs(tx1 - nx);
    const dBack = Math.abs(nz - tz0);
    const dFront = Math.abs(tz1 - nz);
    const m = Math.min(dLeft, dRight, dBack, dFront);
    if (m === dLeft) nx = tx0;
    else if (m === dRight) nx = tx1;
    else if (m === dBack) nz = tz0;
    else nz = tz1;
  }
  return { x: nx, z: nz };
}

/**
 * Return the nearest named commons spot to floor point (x, z).
 */
export function nearestCommonsSpot(x, z) {
  let best = 'centre';
  let bestD = Infinity;
  for (const [name, sp] of Object.entries(COMMONS_SPOTS)) {
    const d = Math.hypot((x || 0) - sp.x, (z || 0) - sp.z);
    if (d < bestD) { bestD = d; best = name; }
  }
  return best;
}

/**
 * Step first-person WASD / Arrow-key locomotion along yaw (radians, 0 = +Z, PI/2 = +X).
 */
export function stepFirstPersonMotion(state, keys, dt, speed = 1.45) {
  const fwd = (keys.has('w') || keys.has('arrowup') ? 1 : 0) - (keys.has('s') || keys.has('arrowdown') ? 1 : 0);
  const strafe = (keys.has('d') ? 1 : 0) - (keys.has('a') ? 1 : 0);
  if (!fwd && !strafe) return { x: state.x, z: state.z, moved: false };
  const len = Math.hypot(fwd, strafe) || 1;
  const f = fwd / len;
  const s = strafe / len;
  const yaw = Number.isFinite(state.yaw) ? state.yaw : 0;
  // Forward unit vector in Three.js Y-up where yaw=0 faces +Z: (sin(yaw), cos(yaw))
  // Right unit vector (facing +Z, right is -X): (-cos(yaw), sin(yaw))
  const vx = Math.sin(yaw) * f - Math.cos(yaw) * s;
  const vz = Math.cos(yaw) * f + Math.sin(yaw) * s;
  const step = Math.max(0, dt) * speed;
  const clamped = clampRoomWalkPoint(state.x + vx * step, state.z + vz * step);
  return { x: clamped.x, z: clamped.z, moved: true };
}

/**
 * Named 3D landmarks in the commons room for exact-3D frustum recognition ("in_view").
 */
export const ROOM_LANDMARKS = Object.freeze([
  { id: 'bulletin_board', label: 'bulletin board', x: -1.28, y: 1.55, z: -2.14 },
  { id: 'window',         label: 'west window',    x: -2.35, y: 1.50, z: 0.60 },
  { id: 'radio',          label: 'tabletop radio', x: 0.48,  y: 0.85, z: 0.22 },
  { id: 'worktable',      label: 'worktable',      x: 0.0,   y: 0.75, z: 0.40 },
  { id: 'coffee_table',   label: 'coffee table',   x: -0.95, y: 0.40, z: -0.85 },
  { id: 'couch',          label: 'couch',          x: -1.72, y: 0.55, z: -0.85 },
  { id: 'bookshelf',      label: 'bookshelf',      x: 0.20,  y: 1.10, z: -1.96 },
  { id: 'doorway',        label: 'doorway',        x: 2.30,  y: 1.10, z: 1.20 },
  { id: 'christmas_tree', label: 'Christmas tree', x: 1.78,  y: 1.15, z: -1.62 },
]);

/**
 * Classify horizontal NDC x (-1..+1) into a natural screen-space zone.
 */
export function classifyFrameZone(ndcX) {
  if (ndcX < -0.55) return 'far-left';
  if (ndcX < -0.18) return 'left';
  if (ndcX <= 0.18) return 'center';
  if (ndcX <= 0.55) return 'right';
  return 'far-right';
}

/**
 * Describe how a target at targetPos facing targetFacing is oriented relative to observerPos.
 */
export function describeRelativeOrientation(observerPos, targetPos, targetFacing) {
  const dx = (observerPos.x || 0) - (targetPos.x || 0);
  const dz = (observerPos.z || 0) - (targetPos.z || 0);
  const len = Math.hypot(dx, dz);
  if (len < 1e-4) return 'nearby';
  const fx = Math.sin(targetFacing || 0);
  const fz = Math.cos(targetFacing || 0);
  const dot = (fx * dx + fz * dz) / len;
  if (dot >= 0.55) return 'facing you';
  if (dot <= -0.55) return 'facing away';
  return 'side view';
}

/**
 * 2D furniture obstacles in the commons room for System-1 collision avoidance.
 * `seatOnly: true` obstacles (chairs, couch) are avoided by standing/walking
 * avatars so they never stand on top of a chair, while seated avatars may occupy them.
 */
export const ROOM_OBSTACLES = Object.freeze([
  { id: 'worktable',      shape: 'box',    x0: -0.78, x1: 0.78,  z0: -0.06, z1: 0.86,  seatOnly: false },
  { id: 'coffee_table',   shape: 'box',    x0: -1.24, x1: -0.66, z0: -1.36, z1: -0.34, seatOnly: false },
  { id: 'bookshelf',      shape: 'box',    x0: -0.60, x1: 1.00,  z0: -2.22, z1: -1.70, seatOnly: false },
  { id: 'christmas_tree', shape: 'circle', x: 1.78,   z: -1.62,  r: 0.62,              seatOnly: false },
  { id: 'couch',          shape: 'box',    x0: -2.22, x1: -1.30, z0: -1.64, z1: -0.06, seatOnly: true },
  { id: 'chair_south',    shape: 'circle', x: 0.0,    z: 1.18,   r: 0.34,              seatOnly: true },
  { id: 'chair_north',    shape: 'circle', x: 0.0,    z: -0.38,  r: 0.34,              seatOnly: true },
  { id: 'chair_west',     shape: 'circle', x: -0.88,  z: 0.40,   r: 0.34,              seatOnly: true },
  { id: 'chair_east',     shape: 'circle', x: 0.88,   z: 0.40,   r: 0.34,              seatOnly: true },
]);

/**
 * Push a floor point (x, z) out of any active furniture obstacle (with avatar radius pad).
 */
export function resolveObstacleCollisions(x, z, { seated = false, pad = 0.24 } = {}) {
  let nx = Math.max(-2.12, Math.min(2.12, Number.isFinite(x) ? x : 0));
  let nz = Math.max(-1.88, Math.min(1.88, Number.isFinite(z) ? z : 0));
  for (let pass = 0; pass < 2; pass++) {
    for (const obs of ROOM_OBSTACLES) {
      if (seated && obs.seatOnly) continue;
      if (obs.shape === 'circle') {
        const dx = nx - obs.x;
        const dz = nz - obs.z;
        const minD = obs.r + pad;
        const d = Math.hypot(dx, dz);
        if (d < minD) {
          if (d < 1e-4) { nx = obs.x; nz = obs.z + minD; }
          else { nx = obs.x + (dx / d) * minD; nz = obs.z + (dz / d) * minD; }
        }
      } else if (obs.shape === 'box') {
        const bx0 = obs.x0 - pad, bx1 = obs.x1 + pad;
        const bz0 = obs.z0 - pad, bz1 = obs.z1 + pad;
        if (nx > bx0 && nx < bx1 && nz > bz0 && nz < bz1) {
          const dL = nx - bx0, dR = bx1 - nx, dB = nz - bz0, dF = bz1 - nz;
          const m = Math.min(dL, dR, dB, dF);
          if (m === dL) nx = bx0;
          else if (m === dR) nx = bx1;
          else if (m === dB) nz = bz0;
          else nz = bz1;
        }
      }
    }
    nx = Math.max(-2.12, Math.min(2.12, nx));
    nz = Math.max(-1.88, Math.min(1.88, nz));
  }
  return { x: nx, z: nz };
}

/**
 * System-1 locomotion step with obstacle detour steering and peer personal-space
 * separation so avatars walk around furniture and never clip through each other.
 */
export function computeSystem1WalkStep(cur, target, otherAvatars = [], dt = 0.016, { seated = false, speed = 1.25 } = {}) {
  const goal = seated ? { x: target.x, z: target.z } : resolveObstacleCollisions(target.x, target.z, { seated: false });
  const dx = goal.x - cur.x;
  const dz = goal.z - cur.z;
  const dist = Math.hypot(dx, dz);
  if (dist <= 0.035) {
    const settled = seated ? goal : resolveObstacleCollisions(cur.x, cur.z, { seated: false });
    return { x: settled.x, z: settled.z, walking: false, walkYaw: null, dist: 0 };
  }

  let dirX = dx / dist;
  let dirZ = dz / dist;

  // Soft personal-space repulsion from other avatars (standing/walking only;
  // capped <= 0.85 so repulsion steers laterally without ever reversing 180° into
  // a 60Hz period-2 oscillation, while A* findRoomPath handles furniture detours).
  if (!seated) {
    const minSep = 0.62;
    const goalEase = Math.min(1, dist / 0.45);
    for (const other of otherAvatars) {
      if (!other) continue;
      const ox = cur.x - other.x;
      const oz = cur.z - other.z;
      const od = Math.hypot(ox, oz);
      if (od > 1e-4 && od < minSep) {
        const strength = Math.min(0.85, ((minSep - od) / minSep) * 0.95 * goalEase);
        // Lateral passing bias + gentle radial push
        dirX += (ox / od) * strength * 0.55 + (oz / od) * strength * 0.65;
        dirZ += (oz / od) * strength * 0.55 - (ox / od) * strength * 0.65;
      }
    }
  }

  const dLen = Math.hypot(dirX, dirZ) || 1;
  dirX /= dLen;
  dirZ /= dLen;
  const step = Math.min(dist, Math.max(0, dt) * speed);
  const rawNext = { x: cur.x + dirX * step, z: cur.z + dirZ * step };
  const next = seated ? rawNext : resolveObstacleCollisions(rawNext.x, rawNext.z, { seated: false });
  const actualMoved = Math.hypot(next.x - cur.x, next.z - cur.z);
  const remDist = Math.hypot(goal.x - next.x, goal.z - next.z);
  const stalled = actualMoved < Math.max(0.0005, Math.max(0, dt) * 0.06);
  return {
    x: next.x,
    z: next.z,
    walking: !stalled,
    walkYaw: actualMoved > 0.004 ? Math.atan2(next.x - cur.x, next.z - cur.z) : null,
    dist: remDist,
  };
}

/**
 * Classify a 3D hit point on an avatar into a closed-token anatomical region
 * and tactile quality for room touch sensing (hair, head, shoulder, back,
 * torso, arm, hand, glutes, hip, leg, foot).
 */
export function classifyAvatarTouchPart(hitPoint, avatarPos, avatarFacing = 0, { seated = false, headY = null, shoulderY = null } = {}) {
  if (!hitPoint || !avatarPos) return { part: 'shoulder', quality: 'gentle' };
  const relY = (hitPoint.y || 0) - (avatarPos.y || 0);
  const hHead = Number.isFinite(headY) ? (headY - (avatarPos.y || 0)) : (seated ? 1.15 : 1.48);
  const hSh = Number.isFinite(shoulderY) ? (shoulderY - (avatarPos.y || 0)) : (hHead - 0.14);
  const dx = (hitPoint.x || 0) - (avatarPos.x || 0);
  const dz = (hitPoint.z || 0) - (avatarPos.z || 0);
  const fx = Math.sin(avatarFacing || 0);
  const fz = Math.cos(avatarFacing || 0);
  const rx = Math.cos(avatarFacing || 0);
  const rz = -Math.sin(avatarFacing || 0);
  const fwdDot = dx * fx + dz * fz;
  const sideDist = Math.abs(dx * rx + dz * rz);

  if (relY >= hHead + 0.08) return { part: 'hair', quality: 'brush' };
  // VRM head bone sits at the jaw/neck base, so check lateral shoulder band
  // before classifying as head (fixes shoulder clicks mislabeling as head).
  if (sideDist >= 0.09 && relY >= hSh - 0.14 && relY <= hHead + 0.02) {
    return { part: 'shoulder', quality: 'gentle' };
  }
  if (relY >= hHead - 0.02 && sideDist <= 0.14) return { part: 'head', quality: 'gentle' };
  if (relY >= hHead - 0.28) {
    if (sideDist >= 0.09) return { part: 'shoulder', quality: 'gentle' };
    return { part: fwdDot < -0.02 ? 'back' : 'torso', quality: 'gentle' };
  }
  if (relY >= hHead - 0.58) {
    if (sideDist >= 0.21) return { part: relY < hHead - 0.44 ? 'hand' : 'arm', quality: 'gentle' };
    return { part: fwdDot < -0.02 ? 'back' : 'torso', quality: 'gentle' };
  }
  if (relY >= hHead - 0.80) {
    return { part: fwdDot < -0.02 ? 'glutes' : 'hip', quality: 'gentle' };
  }
  if (relY <= 0.16) return { part: 'foot', quality: 'tap' };
  return { part: 'leg', quality: 'gentle' };
}

/**
 * Lightweight 2D A* grid pathfinder over the commons room floor (0.20m cells)
 * so walking across the worktable, coffee table, or chairs always finds a clean
 * detour around furniture with zero local-minimum jitter. Runs in <0.3ms.
 */
export function findRoomPath(start, goal, { seated = false } = {}) {
  const s = resolveObstacleCollisions(start.x, start.z, { seated });
  const g = seated ? { x: goal.x, z: goal.z } : resolveObstacleCollisions(goal.x, goal.z, { seated: false });
  if (Math.hypot(g.x - s.x, g.z - s.z) < 0.15) return [g];

  // Fast check: if straight segment from s to g is completely obstacle-free, return [g].
  const lineClear = (a, b) => {
    const d = Math.hypot(b.x - a.x, b.z - a.z);
    const steps = Math.max(2, Math.ceil(d / 0.12));
    for (let i = 1; i < steps; i++) {
      const t = i / steps;
      const px = a.x + (b.x - a.x) * t;
      const pz = a.z + (b.z - a.z) * t;
      const cl = resolveObstacleCollisions(px, pz, { seated, pad: 0.22 });
      if (Math.hypot(cl.x - px, cl.z - pz) > 0.04) return false;
    }
    return true;
  };
  if (lineClear(s, g)) return [g];

  const minX = -2.15, minZ = -1.90, cell = 0.20;
  const cols = 22, rows = 20;
  const toGrid = (x, z) => [
    Math.max(0, Math.min(cols - 1, Math.round((x - minX) / cell))),
    Math.max(0, Math.min(rows - 1, Math.round((z - minZ) / cell))),
  ];
  const toWorld = (cx, cz) => ({ x: minX + cx * cell, z: minZ + cz * cell });
  const blocked = new Uint8Array(cols * rows);
  for (let r = 0; r < rows; r++) {
    for (let c = 0; c < cols; c++) {
      const w = toWorld(c, r);
      const cl = resolveObstacleCollisions(w.x, w.z, { seated, pad: 0.22 });
      if (Math.hypot(cl.x - w.x, cl.z - w.z) > 0.05) blocked[r * cols + c] = 1;
    }
  }

  const [sc, sr] = toGrid(s.x, s.z);
  const [gc, gr] = toGrid(g.x, g.z);
  const startIdx = sr * cols + sc;
  const goalIdx = gr * cols + gc;
  blocked[startIdx] = 0;
  blocked[goalIdx] = 0;

  const gScore = new Float32Array(cols * rows).fill(Infinity);
  const fScore = new Float32Array(cols * rows).fill(Infinity);
  const cameFrom = new Int32Array(cols * rows).fill(-1);
  const closed = new Uint8Array(cols * rows);
  const open = [startIdx];
  gScore[startIdx] = 0;
  fScore[startIdx] = Math.hypot(gc - sc, gr - sr);

  const dirs = [
    [1, 0, 1], [-1, 0, 1], [0, 1, 1], [0, -1, 1],
    [1, 1, 1.414], [-1, 1, 1.414], [1, -1, 1.414], [-1, -1, 1.414],
  ];

  let found = false;
  while (open.length) {
    let bestI = 0;
    for (let i = 1; i < open.length; i++) {
      if (fScore[open[i]] < fScore[open[bestI]]) bestI = i;
    }
    const cur = open.splice(bestI, 1)[0];
    if (cur === goalIdx) { found = true; break; }
    if (closed[cur]) continue;
    closed[cur] = 1;
    const cc = cur % cols;
    const cr = (cur - cc) / cols;
    for (const [dc, dr, cost] of dirs) {
      const nc = cc + dc, nr = cr + dr;
      if (nc < 0 || nc >= cols || nr < 0 || nr >= rows) continue;
      const ni = nr * cols + nc;
      if (blocked[ni] || closed[ni]) continue;
      // Prevent diagonal corner cutting across blocked cells
      if (dc !== 0 && dr !== 0 && (blocked[cr * cols + nc] || blocked[nr * cols + cc])) continue;
      const tent = gScore[cur] + cost;
      if (tent < gScore[ni]) {
        cameFrom[ni] = cur;
        gScore[ni] = tent;
        fScore[ni] = tent + Math.hypot(gc - nc, gr - nr);
        open.push(ni);
      }
    }
  }

  if (!found) return [g];
  const raw = [];
  for (let cur = goalIdx; cur !== -1 && cur !== startIdx; cur = cameFrom[cur]) {
    const c = cur % cols;
    raw.push(toWorld(c, (cur - c) / cols));
  }
  raw.reverse();
  if (raw.length) raw[raw.length - 1] = g;
  else raw.push(g);

  // String-pull / smooth redundant collinear waypoints
  const smooth = [];
  let anchor = s;
  let i = 0;
  while (i < raw.length) {
    let far = i;
    for (let j = raw.length - 1; j > i; j--) {
      if (lineClear(anchor, raw[j])) { far = j; break; }
    }
    smooth.push(raw[far]);
    anchor = raw[far];
    i = far + 1;
  }
  return smooth;
}

/**
 * Event-driven diff of what the 3D renderer actually drew per resident
 * (Honest Rendering, Piece 1). Emits an entry only when spot or posture
 * changes, or when rendered world (x, z) shifts beyond posThreshold (0.08m)
 * or facing shifts beyond facingThreshold (0.25 rad). Never per frame.
 */
export function diffRenderedStates(prevMap, currentList, { posThreshold = 0.08, facingThreshold = 0.25 } = {}) {
  const nextMap = new Map(prevMap instanceof Map ? prevMap : []);
  const changes = [];
  for (const item of Array.isArray(currentList) ? currentList : []) {
    if (!item || typeof item.member !== 'string' || !item.member) continue;
    const x = Number.isFinite(item.x) ? Math.round(item.x * 100) / 100 : 0;
    const z = Number.isFinite(item.z) ? Math.round(item.z * 100) / 100 : 0;
    const facing = Number.isFinite(item.facing) ? Math.round(item.facing * 100) / 100 : 0;
    const posture = item.posture === 'sitting' ? 'sitting' : 'standing';
    const spot = (typeof item.spot === 'string' && COMMONS_SPOTS[item.spot])
      ? item.spot
      : nearestCommonsSpot(x, z);
    const prev = nextMap.get(item.member);
    const posDelta = prev ? Math.hypot(x - prev.x, z - prev.z) : Infinity;
    const angDelta = prev
      ? Math.abs(Math.atan2(Math.sin(facing - prev.facing), Math.cos(facing - prev.facing)))
      : Infinity;
    const changed = !prev
      || prev.spot !== spot
      || prev.posture !== posture
      || posDelta > posThreshold
      || angDelta > facingThreshold;
    if (changed) {
      const snap = { member: item.member, spot, posture, x, z, facing };
      nextMap.set(item.member, snap);
      changes.push(snap);
    }
  }
  return { changes, nextMap };
}

/**
 * True when a resident avatar should display a floating thought bubble beside
 * her head (never shown for the operator). Honors explicit body.thinking first,
 * and falls back to working/unfinished activity or thinking/reading/writing
 * posture so it works immediately before agent kernels restart.
 */
export function isAvatarThinking(memberId, body, operatorId = 'operator') {
  if (!body || memberId === operatorId) return false;
  if (body.thinking === true) return true;
  const act = typeof body.activity === 'string' ? body.activity : '';
  const pos = typeof body.posture === 'string' ? body.posture : '';
  return act === 'working' || act === 'unfinished'
    || pos === 'thinking' || pos === 'reading' || pos === 'writing';
}
