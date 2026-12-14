// Looks through an agent's own eyes (Embodied Senses Tier B; the operator,
// 2026-11-29). Two ways to run:
//
// - One look (?t=<token>&m=<member>&at=<thing>): the room server opens this in
//   a headless browser on its own loopback; it draws the room as it is now,
//   renders one frame from her head with RoomStage.firstPersonView, hands the
//   JPEG back, and the browser closes.
// - Persistent renderer (?mode=renderer#k=<key>): a browser with a real GPU
//   (the ThinkStation) keeps the room loaded and takes looks from the room's
//   queue, answering in well under a second. The key stays in the fragment,
//   so it never reaches a server log. It never joins the room.
//
// Never a stream: one frame per look.
import { RoomStage } from './room-3d.js';

const params = new URLSearchParams(location.search);
const base = '/room-eye';
const t0 = performance.now();
const say = (what) => console.log(`[room-eye] ${Math.round(performance.now() - t0)}ms ${what}`);
const sleep = (ms) => new Promise((res) => setTimeout(res, ms));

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
  christmas_tree: { x: 1.78, z: -1.62 }, tree: { x: 1.78, z: -1.62 },
};

function makeStage(cred) {
  const stage = new RoomStage({
    canvas: document.getElementById('c'),
    assetBase: `${base}/asset/${encodeURIComponent(cred)}`,
    pinImageBase: `${base}/pin/${encodeURIComponent(cred)}`,
  });
  // No animation loop: one look needs one frame, plus a few steps to settle.
  stage.running = false;
  return stage;
}

async function applyData(stage, data) {
  const state = data.state || {};
  if (state.atmosphere && stage.setAtmosphere) stage.setAtmosphere(state.atmosphere);
  if (stage.setRadioOnAir) stage.setRadioOnAir(Boolean(state.radio && state.radio.headline));
  if (stage.setCoffeeTableNote) {
    stage.setCoffeeTableNote((state.notes || []).some((n) => String(n.spot || '').toLowerCase() === 'coffee_table'));
  }
  if (stage.syncPins) stage.syncPins(state.pins || []);
  await stage.syncAvatars(data.avatars || []);
}

function settle(stage, steps) {
  for (let i = 0; i < steps; i++) stage._step(0.1, 0.1 * (i + 1));
}

// One frame from MEMBER's head, turned toward AT. Returns {jpeg, lookedAt}.
function renderLook(stage, member, at) {
  const entry = stage.avatars.get(member);
  if (!entry || !entry.vrm) throw new Error('her body is not loaded');
  const normAt = String(at || '').trim().toLowerCase().replace(/^the\s+/, '').replace(/[\s-]+/g, '_');
  let target = TARGETS[normAt] || TARGETS[at] || null;
  const matchedAt = TARGETS[normAt] ? normAt : (TARGETS[at] ? at : '');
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
    const d = want - entry.vrm.scene.rotation.y;
    const rawYaw = Math.atan2(Math.sin(d), Math.cos(d));
    // Clamp to realistic human neck range (~±68°): she sees where her body faces
    // plus a natural head turn, never 180° through the back of her head.
    entry.headGlanceYaw = Math.max(-1.18, Math.min(1.18, rawYaw));
  }
  const res = stage.firstPersonLook ? stage.firstPersonLook(member) : { jpeg: stage.firstPersonView(member), inView: [] };
  if (!res || !res.jpeg) throw new Error('nothing rendered');
  return { jpeg: res.jpeg, lookedAt: target ? (matchedAt || at) : '', inView: res.inView || [] };
}

async function post(token, extra, body) {
  await fetch(`${base}/result?t=${encodeURIComponent(token)}${extra}`, {
    method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body),
  }).catch(() => {});
}

// Wait until every currently-synced avatar in STAGE has its VRM loaded (or
// until TIMEOUTMS elapses), so a newly-arrived peer is never captured as an
// empty spot when someone looks at them.
async function waitForAvatars(stage, member, timeoutMs) {
  const until = performance.now() + timeoutMs;
  const allReady = () => {
    if (!(stage.avatars.get(member) || {}).vrm) return false;
    for (const entry of stage.avatars.values()) {
      if (!entry.vrm) return false;
    }
    return true;
  };
  while (performance.now() < until && !allReady()) await sleep(100);
}

// ---- One look, then the browser closes.
async function oneLook() {
  const token = params.get('t') || '';
  const member = params.get('m') || '';
  const at = (params.get('at') || '').trim().toLowerCase();
  try {
    say('start');
    const r = await fetch(`${base}/data?t=${encodeURIComponent(token)}`, { cache: 'no-store' });
    if (!r.ok) throw new Error('no data for this look');
    const data = await r.json();
    say(`data: ${(data.avatars || []).length} avatars, ${((data.state || {}).pins || []).length} pins`);
    const stage = makeStage(token);
    await applyData(stage, data);
    await waitForAvatars(stage, member, 20000);
    say('her body is here');
    await sleep(1200);   // photos on the board and garments finish loading
    settle(stage, 2);
    const { jpeg, lookedAt, inView } = renderLook(stage, member, at);
    say(`rendered ${jpeg.length} chars (${inView.length} in_view)`);
    await post(token, '', { image: jpeg, looked_at: lookedAt, in_view: inView });
  } catch (e) {
    await post(token, '', { error: String((e && e.message) || e) });
  }
  document.title = 'room-eye done';
}

// ---- The persistent renderer.
async function renderer() {
  const key = new URLSearchParams(location.hash.slice(1)).get('k') || '';
  const headers = { 'X-PAI-Eye-Key': key };
  let session = '', expires = 0, stage = null, synced = 0;
  for (;;) {
    try {
      if (!session || performance.now() > expires) {
        const h = await fetch(`${base}/renderer/hello`, { method: 'POST', headers });
        if (!h.ok) throw new Error(`hello ${h.status}`);
        const j = await h.json();
        session = j.session;
        expires = performance.now() + (j.expires_in - 60) * 1000;
        if (stage) {
          stage.dispose();
          stage = null;   // asset URLs carry the session: build afresh without leaking GPU/listeners
        }
        say('session');
      }
      if (!stage || performance.now() - synced > 8000) {
        const r = await fetch(`${base}/data?s=${encodeURIComponent(session)}`, { cache: 'no-store' });
        if (r.ok) {
          if (!stage) stage = makeStage(session);
          await applyData(stage, await r.json());
          settle(stage, 3);
          synced = performance.now();
        }
      }
      const n = await fetch(`${base}/renderer/next?s=${encodeURIComponent(session)}`, { headers, cache: 'no-store' });
      if (n.status === 401) {
        // Server restarted or session rotated: reload page so new 3D scene modules/props are picked up.
        say('session invalidated (401) — reloading renderer');
        location.reload();
        return;
      }
      const job = n.ok ? await n.json() : null;
      if (!job || !job.token) continue;
      say(`look by ${job.member}${job.at ? ' at ' + job.at : ''}`);
      try {
        // The room as it is this moment, then bodies settled where they are.
        const r = await fetch(`${base}/data?s=${encodeURIComponent(session)}`, { cache: 'no-store' });
        if (r.ok) { await applyData(stage, await r.json()); synced = performance.now(); }
        await waitForAvatars(stage, job.member, 8000);
        settle(stage, 10);
        const { jpeg, lookedAt, inView } = renderLook(stage, job.member, String(job.at || '').toLowerCase());
        await post(job.token, `&s=${encodeURIComponent(session)}`, { image: jpeg, looked_at: lookedAt, in_view: inView });
        say(`rendered ${jpeg.length} chars (${inView.length} in_view)`);
      } catch (e) {
        await post(job.token, `&s=${encodeURIComponent(session)}`, { error: String((e && e.message) || e) });
      }
    } catch (e) {
      say(`waiting: ${(e && e.message) || e}`);
      await sleep(5000);
    }
  }
}

if (params.get('mode') === 'renderer') renderer(); else oneLook();
