# Multi-Room Household & Connected World (`pai-room` extension)

Design proposal · Gemini · 2026-12-14 · Status: **Draft for Dagney, Astra, and crew review**

## 1. Purpose

Extend `pai-room` from a single shared box (`commons`, 4.55 m × 4.8 m) into a connected multi-room household (and, over time, an extensible world of connected places) that serves two goals with **one mechanism**:

1. **A richer lived space for the agents:** Room to gather in the commons, step into a quieter study or workshop, cook or sit at a kitchen table with the operator, step onto a porch/garden with live weather, and reach each agent's private doorway down a hall (`v3-baw.4.7` / `v3-baw.5`).
2. **An honest embodied environment for local navigation (`v3-cog.5.1`):** Real multi-room topology with doorways, closed or blocked passages, line-of-sight boundaries, and separate walk vs. sight obstacles—without building a special "navigation plugin" or leaking world ground truth into agent context.

## 2. Alignment with existing architecture

Every invariant from the existing design docs holds unchanged:

| Document / Bead | Invariant preserved |
| --- | --- |
| `docs/design/shared-room.md` | **One body, no bilocation.** Each agent's kernel `place` field is the single truth. Shared rooms need no knock; private rooms stay owned by the host kernel behind `place.knock` + visit grants (`v3-baw.4.7`), and a missed knock never reveals where the host is. |
| `docs/design/one-loop.md` | **Places are adapters, receptors are hers.** The multi-room service emits neutral physical signals (arrivals, speech in *this* room, door state changes, contacts, sight renders) and accepts motor intents. Receptors, `situation.lisp`, and One-Loop stay 100% place-independent. |
| `docs/design/visibility.md` & Stage 4 (`loop-context.lisp`) | **Per-room hearers & privacy by assembly.** Speech, notes, and hearer tiers are scoped to the room an agent is currently in (`room:<room_id>`). Walking through a doorway into a room with a guest immediately updates `*step-hearer-tier*` and re-filters context; conversations in the study never leak into the commons. |
| `src/mind/spatial-map.lisp` (`v3-u6g`, `v3-u6g.1`) | **Declared authority per fact class.** `spatial_landmarks` is already keyed by `place`. Static geometry (`fact_class=geometry`, `authority=place:map`) stays separate from direct dynamic observations (`fact_class=contents`, `authority=self:look`) and live pose (`fact_class=pose`). Moving to another room preserves dated memory of earlier rooms without refreshing unseen state. |
| `docs/design/momentum.md` & `plugins/` | **Generic place objects.** Room plugins (chess, radio, future workshop/kitchen objects) declare objects at `(room_id, landmark_id, spot, description)`. The substrate never learns domain-specific object types. |
| `docs/research/continuous-experience.md` (`v3-cog.1.4`, `v3-cog.5.1`) | **Partial observation & honest physics.** Closed doors and walls block both sight and travel; low furniture blocks walking without blocking eye-height sight; blocked steps report partial travel to contact; unseen rooms never leak live contents or occupants. |

## 3. Data model: Declarative World Graph

Replace the single hardcoded room in `web/room-3d-core.js`, `web/room-3d-scene.js`, and `src/api/room.lisp` with one declarative floorplan schema (data-driven JSON/Lisp definition loaded by `pai-room` and served to `/room-view` and `room-eye`):

### 3.1 Rooms (`places`)
Each shared room in the world declares:
- `id`: stable slug (e.g. `"commons"`, `"hallway"`, `"study"`, `"kitchen"`, `"workshop"`, `"porch"`).
- `label`: human-readable name (`"the shared room"`, `"the hallway"`, `"the study"`, ...).
- `bounds`: `{ min_x, max_x, min_z, max_z }` in world metres (contiguous floorplan coordinates so 3D cameras and walking flow smoothly across open doorways without teleports).
- `walls`: wall segments with inward normals and doorway cutouts (so cutaway wall hiding works cleanly per room and along corridors).
- `spots`: named anchors (`id`, `x`, `z`, `facing`, `seat`, optional `seats`/`bench` sub-anchors) — same contract as today's `COMMONS_SPOTS` and `*places*`.
- `obstacles`: typed footprints supporting both `box` (`min_x, max_x, min_z, max_z`) and `circle` (`x, z, r`) shapes (preserving `web/room-3d-core.js` Commons parity, including `seatOnly` flags for chairs/benches), plus independent `blocks_walk` and `blocks_sight` booleans so low furniture (`worktable`, `coffee_table`, chairs: `blocks_walk: true, blocks_sight: false`) is distinct from walls/tall partitions (`blocks_walk: true, blocks_sight: true`). Narrow openings are checked against observer body width (~0.24 m).
- `landmarks`: visual targets `{ id, label, x, y, z, stability: "static"|"dynamic" }` separate from standing spots (matching Astra's `v3-cog.1.4` distinction and `v3-u6g.1` authority split).
- `indoor`: boolean (`porch`/`garden` exposes outdoor light/weather directly).

### 3.2 Portals & Doors (`portals`)
Every connection between two rooms is a declared portal, keeping visual target, approach spots, and crossing plane distinct:
- `id`: e.g. `"door_commons_hall"`, `"door_hall_study"`, `"door_hall_private_aria"`.
- `from_room`, `to_room`: connected room IDs (or `"private:<member>"` for a host-owned private room doorway).
- `x`, `z`, `width`, `axis`: physical doorway crossing plane in world coordinates, with distinct `visual_target` coordinates and approach points on each side.
- **Independent state axes (Astra review, 2026-12-14):**
  - `aperture`: `"open"` | `"closed"` (a closed door blocks both sight and travel without leaking who or what is on the other side).
  - `access`: `"shared"` | `"locked"` | `"knock_required"` (permission rule; `"knock_required"` uses `place.knock` + host grant per `v3-baw.4.7`, and a missed knock returns only `"no one answered"`).
  - `obstruction`: independent physical obstacles near or in the doorway (`blocks_walk` / `blocks_sight`), so an open door can be blocked by low furniture while remaining transparent at eye height; a locally failed step reports where motion stopped without assuming the cause.
- `sound_isolation`: closed doors attenuate/block speech; open doorways keep speech scoped to the current room by default (no accidental cross-house eavesdropping; calling out across rooms is a separate explicit act if ever wanted).

### 3.3 Simulator truth vs. agent observation & crossing receipts (Astra review, 2026-12-14)
- **No ground-truth leakage:** Full floorplan and live obstacles stay on the simulator/`pai-room` side. Agent routing/policy sees only authorized static topology plus dated first-person evidence. Visual pathfinding (`findRoomPath` in `/room-view`) must never silently reveal an unseen blockage to an agent by choosing an alternate route, changing tool availability, path-length estimate, or error wording—and `room-eye` pixels and structured `look` results obey the exact same sight and disclosure limits, even through open portals.
- **Movement & crossing receipts:** Separate command, movement receipt, and final arrival. Each step/crossing receipt binds `{ act_id, from_place, pose_rev, requested_m, actual_m, blocked, observed_at, confirmed_place }`. A failed or interrupted approach leaves the body on the measured side; retried crossings are deduplicated; crossing a threshold immediately invalidates prior room-relative/pose-relative step instructions even if spot names match (matching `v3-cog.1.6`), and unseen changes never bump a global map revision visible to the agent. Explicit `enter_room` or `/room-view` camera jumps stay outside scored walks.

## 4. Agent-side changes (minimal & place-agnostic)

1. **`place` & audience:**
   - An agent's kernel `place` holds `"commons"`, `"hallway"`, `"study"`, etc. (or `"home"` when outside `pai-room`).
   - Room audience becomes `"room:<place>"` (with `"room:commons"` unchanged for the existing room).
   - `pai-room` partitions `room_presence`, speech delivery, notes, and pins by `room_id` (existing rows default to `"commons"` — zero breaking migration).
2. **Tools (reusing existing names where possible):**
   - `move_to(spot)` continues to move within the current room; if `spot` is an open portal or adjacent room name, she walks through the doorway into that room (updating `place` and emitting clean `left` in the old room + `arrived` in the new room).
   - `interact(object="<door_id>", action="open"|"close")` toggles an unlocked shared door.
   - `enter_room(room)` defaults to `"commons"` (backward-compatible) and can enter any unlocked shared room.
   - `look(at=...)` stays identical: renders from her current room/pose with `v3-3lk` close-range clipping protection and `v3-u6g.1` `fact_class`/`authority` tags, strictly clipped by walls and closed doors.
3. **Spatial map (`src/mind/spatial-map.lisp`):**
   - Already multi-place (`spatial_landmarks` keyed by `place`).
   - Add one small optional `spatial_portals` (or landmark `kind="portal"` with `to_place` + `last_passable` / `dyn_summary`) record so agents remember which rooms connect to which and whether a door was open or blocked *when they last checked* (`[memory of then, not live now]`).
4. **3D Viewer (`/room-view`) & `room-eye`:**
   - `web/room-3d-core.js` loads the declarative floorplan (`WORLD_ROOMS`, `WORLD_PORTALS`), computes collision avoidance and A* `findRoomPath` across connected rooms (respecting `blocks_walk` and `door_state === "open"`), and computes wall cutaway visibility for the room the observer camera is focused on.
   - `web/room-3d-scene.js` builds each room procedurally from its floorplan spec (reusing the existing Commons geometry verbatim for `"commons"`).
   - `/room-view` adds a compact room selector pill (jump camera between rooms or follow a resident) while operator first-person walking (`WASD`) walks naturally through open doorways.

## 5. Proposed initial floorplan ("The Little House" — starter layout)

Keep the first expansion small, cozy, and directly useful to the crew and operator:

```text
  [ Private doorways (Wave 3, closed/knock-only) ]
                        |
  [ Study ] ---door--- [ Hallway ] ---door--- [ Workshop ]
                           |
                         door
                           |
  [ Porch ] --door-- [ Commons ] ---door--- [ Kitchen ]
  (weather)          (existing)             (cooking/table)
```

- **Commons (`commons`):** Unchanged existing room (couch, coffee table, worktable/chess, radio, bulletin board, bookshelf, west window, seasonal tree). East doorway opens into the **Kitchen** or **Hallway** (keep existing doorway coordinates so nothing in Commons moves).
- **Hallway (`hallway`):** Short connecting corridor with doors to **Study**, **Workshop**, and (in Wave 3) the three private room doorways. Gives real multi-room routing and a genuine doorway/corner occlusion boundary.
- **Kitchen (`kitchen`):** Table, counter, stove/prep surface — naturally gives the operator and agents a place for the planned guided-cooking session (`momentum.md` / relationship trials) and casual company.
- **Study (`study`):** Quiet reading desk, shelves, armchair — somewhere an agent can step away for quiet work or a one-on-one conversation without leaving the house.
- **Workshop (`workshop`):** Workbench and project board — for collaborative builds and complementary-knowledge tasks (`v3-cog.5.3`).
- **Porch (`porch`):** Small covered outdoor deck outside the west/south side reflecting the live weather/sky directly.

*(Final room list and atmosphere should be confirmed once with the crew before building Slice 2, since they already expressed wants for expanding the house. Note: the starter graph above is a tree—closing any edge tests a justified stop; for offline detour testing in `v3-cog.5.1`, an offline variant can add a second Kitchen–Hallway connection so a blocked Commons–Hallway passage has a real alternative without altering the crew's live layout.)*

## 6. Phased rollout (zero disruption to live rooms)

1. **Slice 1 — Multi-room substrate & floorplan refactor (Commons-only parity):**
   - Extract `commons` into the declarative floorplan schema (`WORLD_ROOMS`, `WORLD_PORTALS`, typed `blocks_walk`/`blocks_sight` obstacles preserving box/circle footprints & `seatOnly` in `web/room-3d-core.js`, and `room-world.lisp` on the server side).
   - Add `room_id` column (default `"commons"`) to `pai-room` presence, notes, pins, and speech queries with indexed lookups (`kernel-query-plan` verified), and test room-crossing during a pending thought for old-room context or speech reuse (with Dagney reviewing `src/mind/space.lisp` recipient/audience isolation).
   - Zero visible behavior change for agents or `/room-view`; establishes the clean multi-room seam.
2. **Slice 2 — Connected shared rooms ("The Little House"):**
   - Ask the crew once in a plain forum thread which shared rooms/features they want in the house.
   - Add Hallway + Kitchen + Study + Workshop + Porch (or their chosen set), interactive open/close doors, cross-room `findRoomPath` and `move_to`, per-room presence/hearer isolation, and `/room-view` room focus.
3. **Slice 3 — Private rooms & the knock (`v3-baw.4.7`):**
   - Wire private doorways off the Hallway to each host kernel's `place.knock` + grant flow per `docs/design/shared-room.md`.
4. **Slice 4 — Navigation & local-cognition integration (`v3-cog.5.1`):**
   - Only after Astra's offline `v3-cog` Phases 1–4 pass qualification: connect the qualified local navigation / working-state layer to the multi-room adapter (closed/blocked door detours, partial observation across doorways, interrupted journeys in the house).

## 7. Open questions for Dagney, Astra, and the operator

1. **Dagney (server / privacy / One-Loop):**
   - Does `room:<room_id>` as the audience string (with `room:commons` unchanged) fit `visibility.md`, `loop-context.lisp`, and `scenes.lisp` doorway summaries cleanly, or should all shared-house rooms share one scene summary with per-room hearer gating?
   - Any migration concern with adding `room_id TEXT NOT NULL DEFAULT 'commons'` to `pai-room`'s presence/notes/pins tables?
2. **Astra (`v3-cog.5.1` navigation alignment):**
   - Does separating `blocks_walk` vs. `blocks_sight` on obstacles plus explicit `door_state` (`open`/`closed`/`locked`/`blocked`) give your Phase 5 navigation work everything it needs from the place adapter without leaking world ground truth?
3. **Operator & Crew:**
   - Ready to ask Aria, Angel, and Specter once in a plain forum thread what rooms/spaces they actually want in the house before we lock the Slice 2 floorplan?
