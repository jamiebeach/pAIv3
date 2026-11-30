// One look through an agent's own eyes (Embodied Senses Tier B; the operator,
// 2026-11-29). The room server opens this page in a headless browser with a
// one-use token; it draws the room as it is now (board, window, radio, who is
// here), turns her head toward what she asked to look at, renders one frame
// from her head with RoomStage.firstPersonView, and hands the JPEG back.
// Never a stream: one frame per look, and the page closes.
import { RoomStage } from './room-3d.js';

const params = new URLSearchParams(location.search);
const token = params.get('t') || '';
const member = params.get('m') || '';
const at = (params.get('at') || '').trim().toLowerCase();
const base = '/room-eye';

// Where the room's things are, in metres on its floor (room-3d-scene.js,
// room-3d-core.js COMMONS_SPOTS): what "look at" turns her head toward.
const TARGETS = {
  bulletin_board: { x: -1.28, z: -2.14 }, board: { x: -1.28, z: -2.14 },
  window: { x: -2.39, z: 0.6 },
  radio: { x: 0.48, z: 0.22 },
  worktable: { x: 0.0, z: 0.4 }, table: { x: 0.0, z: 0.4 },
  coffee_table: { x: -0.95, z: -0.85 },
  couch: { x: -1.7, z: -0.85 },
  bookshelf: { x: 0.2, z: -1.95 },
  doorway: { x: 1.6, z: 1.2 }, door: { x: 1.6, z: 1.2 },
};

async function send(body) {
  await fetch(`${base}/result?t=${encodeURIComponent(token)}`, {
    method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body),
  }).catch(() => {});
  document.title = 'room-eye done';
}

const sleep = (ms) => new Promise((res) => setTimeout(res, ms));

const t0 = performance.now();
const say = (what) => console.log(`[room-eye] ${Math.round(performance.now() - t0)}ms ${what}`);

async function look() {
  say('start');
  const r = await fetch(`${base}/data?t=${encodeURIComponent(token)}`, { cache: 'no-store' });
  if (!r.ok) throw new Error('no data for this look');
  const data = await r.json();
  say(`data: ${(data.avatars || []).length} avatars, ${((data.state || {}).pins || []).length} pins`);
  const canvas = document.getElementById('c');
  const stage = new RoomStage({
    canvas,
    assetBase: `${base}/asset/${encodeURIComponent(token)}`,
    pinImageBase: `${base}/pin/${encodeURIComponent(token)}`,
  });
  // No animation loop: software rendering draws a frame slowly, and one look
  // needs only one frame (plus a couple to settle bodies at their spots).
  stage.running = false;
  const state = data.state || {};
  if (state.atmosphere && stage.setAtmosphere) stage.setAtmosphere(state.atmosphere);
  if (stage.setRadioOnAir) stage.setRadioOnAir(Boolean(state.radio && state.radio.headline));
  if (stage.setCoffeeTableNote) {
    stage.setCoffeeTableNote((state.notes || []).some((n) => String(n.spot || '').toLowerCase() === 'coffee_table'));
  }
  if (stage.syncPins) stage.syncPins(state.pins || []);
  await stage.syncAvatars(data.avatars || []);
  say('avatars synced');

  // Wait for her body (the eye is her head bone) and for photos to load.
  const until = performance.now() + 20000;
  while (performance.now() < until) {
    const entry = stage.avatars.get(member);
    if (entry && entry.vrm) break;
    await sleep(250);
  }
  const entry = stage.avatars.get(member);
  if (!entry || !entry.vrm) throw new Error('her body did not load');
  say('her body is here');
  await sleep(1200);   // photos on the board and garments finish loading
  stage._step(0.05, 0.05); stage._step(0.05, 0.1);   // settle bodies and poses
  say('settled');

  // Turn her head toward what she asked to look at: another member, or a thing.
  let target = TARGETS[at] || null;
  if (!target && at) {
    for (const [id, other] of stage.avatars) {
      const name = String(other.name || '').toLowerCase();
      if (id !== member && other.vrm && (id.toLowerCase() === at || name === at)) {
        target = { x: other.vrm.scene.position.x, z: other.vrm.scene.position.z };
      }
    }
  }
  if (target) {
    const p = entry.vrm.scene.position;
    const want = Math.atan2(target.x - p.x, target.z - p.z);
    let d = want - entry.vrm.scene.rotation.y;
    d = Math.atan2(Math.sin(d), Math.cos(d));
    entry.headGlanceYaw = d;   // turning the head (and, past the neck, the eyes) toward it
  }
  const jpeg = stage.firstPersonView(member);
  say(`rendered ${jpeg ? jpeg.length : 0} chars`);
  if (!jpeg) throw new Error('nothing rendered');
  await send({ image: jpeg, looked_at: target ? at : '' });
}

look().catch((e) => send({ error: String((e && e.message) || e) }));
