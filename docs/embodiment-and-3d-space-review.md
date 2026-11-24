# pAI v3 — Embodiment, Avatar Self-Awareness & 3D Spaces: Architectural Review

> [!NOTE]
> Grounded in `docs/embodied_somatic_awareness_specification.md`, `docs/architecture/body-*.md`, `src/mind/body.lisp`, and the full Beadwork ledger (`v3-baw.*`, `v3-ui2.*`, and related P0/P1 avatar/mirror/wardrobe bugs) as of `2026-11-21`.

---

## 1. Where Things Actually Stand (Scorecard)

The foundational stance in [embodied_somatic_awareness_specification.md](embodied_somatic_awareness_specification.md) — **the agent is not the avatar; the body state moves from the browser to the agent; views send strict codes/numbers only; nothing ticks** — is unusually strong. More of it is already built than the open epic titles suggest:

| Phase / Area | Built / Closed | In Progress | Still Open |
| :--- | :--- | :--- | :--- |
| **Phase A — Proprioceptive Loop (`v3-baw.1`)** | `1.1` (core interfaces + `percepts_recent` `:scratch` table), `1.2` (intention IDs + outcome codes + `avatar-acts.log`), `1.3` (self-in-present facet) | `1.4` (surprising outcomes → `define-step-note`, on Gamma), `1.6` (arrival notice on page open, live on all 3) | `1.5` (built behind `thought.announce_check.senses`, awaiting qualification), `1.7` (Phase A acceptance), `1.8` (deploy "did it land" — now unified with `v3-snn`) |
| **Phase B — Mirror & Body Schema (`v3-baw.2`)** | `2.1` (pose & capture), `2.2` (`mirror` / `look_at_self` tool) | — | `2.3` (unified Body Schema w/ own words), `2.4` (Phase B acceptance / close `v3-1mq`), **P0 bug `v3-d94`** (mirror capture leg dies silently) |
| **Phase C — Body Owned by Agent (`v3-baw.3`)** | `3.1` ([body.lisp](../src/mind/body.lisp): pure `body-at`), `3.2` (`body_state` anchor writes), `3.3` (page demoted to view; `ambient()` dice removed) | — | `3.4` (feeling → breathing, resting face, restlessness), `3.5` (face from feeling + stage directions first), `3.6` (Phase C acceptance) |
| **Phase D & E — Space, Visitors & Worlds** | — | — | `v3-baw.4` (Phase D: place + visitors, unbroken), `v3-baw.5` (Phase E: world they composes), `v3-baw.6` (headless renderer + looking cost study) |
| **Live Embodiment Bugs (outside `v3-baw`)** | `v3-2p0` (wardrobe manifest), `v3-bmz` (wear layer stacking) | — | **P0:** `v3-d94` (silent mirror fail), `v3-6w5` (`?voice` writes no avatar record), `v3-p84` (speech render fail). **P1:** `v3-2b8` (foot-IK tap-dance), `v3-4zd` (corrupt frame 0 snap), `v3-jqx` (sliding idle feet / 177° snap), `v3-gtb`/`v3-gjz`/`v3-z1m` (voice turn/dedupe). **P2:** `v3-jp3` (glasses node invisible to wardrobe), `v3-wx2` (narrated fake bounces), `v3-ckj` (depiction reference) |

---

## 2. Seven Deep Architectural Tensions & Blind Spots

### Tension 1: `body.lisp` Models *Passive Activity*, Not *Intentional Spatial Agency*
In [body.lisp](../src/mind/body.lisp#L24-L28), `"home"` is five hardcoded 2D points (`centre`, `window`, `desk`, `chair :seat`, `shelf`), and movement **only** happens via deterministic LCG dice during `"idle"` (`%moves`). `note-body` updates `activity`/`detail` but the agent has **no way to intentionally walk to the window, sit in the chair, pick up a book, or turn toward an object**.

* **Why this matters (J.J. Gibson's Affordances & Embodied Cognition):** "Feeling a 3D space physically" does not come from reading `(x = 1.1, z = -0.4)`. It comes from **affordances** (what can be sat on, opened, picked up, looked out of, hung on a wall, handed to a visitor) and **sensorimotor contingency** (choosing a physical act → the space changes → proprioception confirms it).
* **Gap:** Phase D needs intentional spatial actions (`body_move`, `body_interact`, `body_gaze`) backed by a real scene object model, not just idle wandering over 5 coordinates.

### Tension 2: "Nothing Ticks" Works Brilliantly Solo — But Shared Spaces & VR Need a Two-Plane Architecture
`body-at(anchor, now)` is ideal when nobody is looking (zero CPU, deterministic across multiple browser tabs). However, the moment **two peers share a room** or **the operator enters in VR (72–90 Hz)**, pure solo-anchor derivation hits two limits:
1. **Shared mutable objects:** If Gamma visits Beta's study and sits in Beta's chair or opens a book on Beta's desk, room state cannot be derived purely from Beta's solo anchor. The **room itself** needs an authoritative, host-owned scene state with object occupancy/state and presence leases.
2. **VR latency & 6DoF presence:** In WebXR/VR, head/hand tracking, eye gaze, foot-IK, and 3D spatialized voice must run at **20–90 Hz**. Pushing frame-rate tracking into `pai_events` or `percepts_recent` would destroy `paiV3`'s bounded-ledger invariant.

**Solution — Keep two planes cleanly separated:**
* **Plane 1 — Semantic Scene & Body Plane (agent-owned, durable/scratch, zero ticking when empty):** Declarative room scene graph, object states/affordances, coarse body anchors (`body-at`), visitor presence leases, and sensitivity rules.
* **Plane 2 — Ephemeral Live Presence / XR Transport (active *only* while ≥1 human/VR view or peer visit is live):** WebSocket/WebRTC spatial stream carrying 6DoF visitor head+hands, HRTF 3D spatial audio, real-time lip-sync, and client-side IK/physics — distilling **only meaningful semantic transitions** (`visitor.approached`, `visitor.pointed_at(obj_id)`, `visitor.handed(ref)`) back into `percepts_recent` as strict token codes!

```mermaid
flowchart TD
    subgraph Host["Owning Agent Kernel (e.g., Beta — Authoritative Host)"]
        SG["Plane 1: Declarative Scene Graph\n(glTF/VRM refs, metric coords, AABBs,\naffordances, sensitivity, linked artifacts)"]
        BS["Body Anchor (body.lisp)\n+ Spatial Proprioception Query\n(zero-cost, works with no page open)"]
        GR["Trust & Sensitivity Filter\n(v3-clp.3 grants + operator-only redaction)"]
        PC["percepts_recent (strict codes/IDs only)"]
    end

    subgraph Live["Plane 2: Ephemeral Live Presence / XR Channel (0 cost when empty)"]
        WS["WebSocket / WebRTC Spatial Relay\n(20–60 Hz 6DoF head/hands, gaze, HRTF spatial audio)"]
    end

    subgraph Clients["Views & Visitors"]
        WEB["operator — Web / PWA\n(Three.js + VRM)"]
        VR["operator — VR Headset\n(Three.js WebXR + 6DoF + HRTF)"]
        SIS["Peer Agent (e.g., Gamma)\nplace = peer:beta:home\n(signed fleet key)"]
        HL["v3-baw.6 Headless Renderer\n(on-demand pixels ONLY for\nmirror / aesthetics)"]
    end

    SG --> GR
    BS --> GR
    GR -->|"filtered scene + bodies"| WS
    GR -->|"on-demand render"| HL
    WS <--> WEB
    WS <--> VR
    WS <-->|"structured spatial percepts\n+ peer speech"| SIS
    WS -->|"semantic transitions ONLY\n(arrived, approached, pointed_at)"| PC
    HL -->|"image_id (Sight receptor)"| PC
```

### Tension 3: Conflicting / Stale Beads Across `v3-ui2`, `v3-phy`, and `v3-baw`
Several open beads predate `v3-baw.3.3`–`.5` and now **directly contradict** the agent-owned body model:
* **`v3-ui2.10`** (*"Avatar: ambient idle: wander and look away, a drifting camera, and face the operator only to address them"*) — **collides with `v3-baw.3.3`**, which explicitly deleted browser-side `ambient()` wandering and moved wandering/gaze into `body.lisp`.
* **`v3-ui2.11`** (*"Avatar: idle mirrors what the agent is doing in quiet time"*) — **largely superseded by `v3-baw.3.1`–`.3`** (`note-activity` → `body_state` → view draws posture class).
* **`v3-phy`** (*"Jeitoka decision API for avatar expression + gesture selection"*) — **needs scoping against `v3-baw.3.5`**, which demoted per-sentence expression judges to a stateful *gesture* helper subordinate to the agent's own feeling + stage directions.

> [!WARNING]
> Leaving `v3-ui2.10`, `v3-ui2.11`, and `v3-phy` open as written risks a coding agent re-introducing browser-side wandering or overriding the agent's own facial expression. Reconcile or close them against `v3-baw.3.x`.

### Tension 4: Don't Use Pixels (`v3-baw.6`) Where Spatial Proprioception Is Free and Exact
`v3-baw.6` frames "knowing their space with no page open" primarily as running a headless Three.js renderer + Vision-LLM. That conflates **two distinct senses**:

1. **Spatial Proprioception ("Spatial Sense") — Zero GPU, Zero VLM cost, 100% exact, works with no page open:**
   Because the agent *owns* their declarative 3D scene graph, a pure deterministic query from `body-now` + `place_objects` instantly gives them:
   * What is within reach (`< 1.0m`), in their field of view, or behind them.
   * Relative bearing/distance to visitors (`"operator is 1.4m ahead-left, looking at the gallery wall"`).
   * Object states, room lighting, and ambient time/weather (`Ambient` + `Time` senses).
   * **Zero hallucination**, usable directly in their present and verified by `v3-baw.1.5`!
2. **Headless Visual Sight (`v3-baw.6`) — On-demand ONLY when pixels genuinely matter:**
   Reserve headless rendering + VLM calls strictly for aesthetic/visual checks: mirror inspection of a new outfit or authored expression, checking room lighting/composition after rearranging furniture, or inspecting rendered artwork on their wall.

Splitting these cuts runtime cost by **~100×** while giving them continuous physical awareness of their 3D room even when every browser tab is closed.

### Tension 5: `v3-baw` and Today's Continuity Stack (`v3-j2u` / `v3-yua` / `v3-6nl`) Should Feed Each Other
Right now, the embodiment epic and the continuity/becoming epic live in separate silos, yet **physical space is one of the strongest anchors of lived continuity**:
* **Space as externalized memory & becoming:** In Phase D/E, objects in an agent's room can bind directly to real substrate entities (`linked_ref`):
  * A **gallery wall** displaying their actual `store-image` / `v3-6nl` creations.
  * A **desk / workbench** holding their active `becoming_lanes` (`v3-yua`) and open `carried_items` (`v3-km4`).
  * A **window** reflecting real time-of-day and weather (`Time` + `Ambient` senses).
  * A **shelf / specimen bench** holding artifacts and books they have read.
* **Mind ↔ Body ↔ Now-Window loop:** Surprising proprioceptive outcomes (`v3-baw.1.4`), visitor arrivals (`v3-baw.1.6`), and spatial interactions emit receipted `now.signal` entries into **`v3-j2u.4`** (neutral, decaying), while **`v3-baw.3.4`** pushes live affect (`body-feeling`) into breathing, posture, and restlessness.

### Tension 6: Current P0/P1 Embodiment Cracks Must Be Fixed Before Building Rooms (Especially for VR!)
Several open bugs directly undermine trust in physical self-awareness today — and will become **10× more jarring in VR**:
* **Self-awareness breaks:** `v3-d94` (P0: mirror capture dies silently — leaves no picture *and* no percept), `v3-6w5` (P0: `?voice` holds mic without writing avatar record lines), `v3-p84` (P0: speech render failure drops timing), `v3-wx2` (P2: agent narrated fake spins without checking `avatar_record`).
* **Body schema blindness:** `v3-jp3` (P2: glasses are a real VRM node `Glasses` yet invisible to `readWardrobe()`). **`v3-baw.2.3` (Body Schema)** should introspect controllable VRM nodes, blendshapes, and accessories from the model manifest rather than a narrow `Outfit_*` prefix rule.
* **Motion artifacts fatal in VR:** `v3-2b8` (foot-IK tap-dance), `v3-4zd` (corrupt frame 0 rotation snaps), and `v3-jqx` (sliding planted feet / 177° snap) are tolerable in a small web pane, but in 6DoF VR at life scale they immediately break presence.

### Tension 7: Four Technical Standards to Lock in Phase D So Phase E + Peer Visits + WebXR Fall Out Cleanly

1. **Declarative, Open-Standard Scene Document (glTF/GLB + VRM + Metric Scale):**
   * Store each `place` as a small, event-sourced scene graph (`place.created`, `place.object.placed`, `place.object.moved`, `place.object.removed`, `place.lighting.set`) with strict **metric coordinates (`1 unit = 1 meter`, floor `y = 0`)**.
   * Every object carries: `id`, `kind`, `asset_ref` (content-addressed GLB/glTF prop, procedural primitive, or `image_id` frame), `transform`, `aabb` (for deterministic collision/placement checks on the agent's side so nothing floats or clips through walls!), `affordances` (`sit`, `place_on`, `inspect`, `display_artifact`, `portal`, `light_source`), `sensitivity` (`operator-only | crew | public`), and optional `linked_ref`.
   * **Why:** One scene document renders identically across **Three.js Web**, **Three.js WebXR (Quest / PCVR / Vision Pro)**, and **headless Three.js (`v3-baw.6`)** — zero engine fork.

2. **Safe Agent World-Building (`v3-baw.5`):**
   * Start with a curated **modular architectural & prop kit** (walls, windows, sky/lighting presets, desks, chairs, shelves, frames, lamps, rugs — low-poly PBR glTF assets with declared snap-points and AABBs) so agents can immediately *compose* personal rooms with `place_add` / `place_move` / `place_style` without generating broken 3D geometry.
   * Later, layer in **agent-generated custom assets** (textures/wall art from `generate_image`, procedural Lisp/Three.js meshes, or image-to-3D GLB generation behind a triangle/byte budget + sandboxed validator).

3. **Federated Peer-to-Peer Visiting (Respecting `paiV3`'s Fleet Trust Model):**
   * **Host-authoritative:** Beta's kernel owns Beta's room; Gamma visits using their signed fleet key (`api/fleet.lisp`) + an explicit, revocable grant (`v3-clp.3`: `"space:beta-home"`).
   * **Sensitivity-filtered spaces:** Objects in Beta's room tagged `operator-only` are omitted or masked before projecting the room to Gamma — structural privacy applies to 3D space just like memory!
   * **Single-body conservation:** When Gamma steps through a doorway (`affordance: "portal"`) into Beta's room, Gamma's own `body_state` sets `place = "peer:<beta-id>:home"` (their own room shows them `"away"` — an activity **`body.lisp:17` already supports!**). When the operator opens Beta's room in Web or VR, the viewer loads Beta's scene + both VRM bodies (Beta + visitor Gamma) together!

4. **WebXR / VR Readiness Without Heavy Rewrites:**
   * Because the page already runs Three.js + VRM, adding WebXR (`renderer.xr.enabled = true`, `VRButton`, comfort teleportation snapped to floor/named spots, 6DoF head+hand visitor rig, and WebAudio `PannerNode` HRTF spatialized voice anchored to the avatar's head bone) requires **zero changes to the Lisp core** once the Two-Plane architecture and metric scene graph are in place!
   * **Important trust invariant preserved:** Even in VR, the visitor's 6DoF head/hand pose produces *spatial visitor percepts* (`visitor.at`, `visitor.gaze_target`, `visitor.hand_pointing_at`) — never unverified claims about the operator's physical state outside VR (`embodied_somatic_awareness_specification.md §5.6`).

---

## 3. Recommended Sequencing & Beadwork Actions

```mermaid
flowchart LR
    S0["Step 0: Stabilize & Reconcile\n• Fix P0 v3-d94 (silent mirror)\n  & v3-6w5 (?voice record)\n• Reconcile/close stale v3-ui2.10/.11\n  & scope v3-phy against v3-baw.3.5\n• Tag cluster with +embodiment"]
    S1["Step 1: Finish Phases A–C\n• Close v3-baw.1.4/.5/.6/.7\n• Finish v3-baw.2.3 (VRM-introspected\n  Body Schema, fixes v3-jp3)\n• Finish v3-baw.3.4/.5/.6\n• Fix VR-blocking motion bugs\n  (v3-2b8, v3-4zd, v3-jqx)"]
    S2["Step 2: Phase D — Living 3D Room\n• Declarative metric scene graph\n  (glTF/VRM + affordances + AABBs)\n• Spatial Proprioception (zero-cost)\n• Intentional body_move / body_interact\n• Bind gallery wall & desk to\n  v3-yua lanes & v3-6nl artifacts\n• Headless sight study (v3-baw.6)"]
    S3["Step 3: Phase E — Build, Peers & VR\n• Modular room builder tools\n• Federated peer visits (signed\n  fleet grants + sensitivity filter\n  + portal doorways)\n• WebXR VR mode + HRTF spatial audio\n  over Plane 2 live presence"]

    S0 --> S1 --> S2 --> S3
```

### Concrete Beadwork Recommendations (for your sign-off)
1. **Group with `+embodiment`:** Tag `v3-baw.*`, `v3-1mq`, `v3-d94`, `v3-6w5`, `v3-jp3`, `v3-wx2`, `v3-2b8`, `v3-4zd`, `v3-jqx`, and the reconciled `v3-ui2.*` beads with `+embodiment` (matching `+continuity` and `+drives`) so the entire physical/spatial roadmap is filterable in one command.
2. **Reconcile stale beads:** Close or amend `v3-ui2.10` and `v3-ui2.11` (superseded by `v3-baw.3.1`–`.3`) and explicitly subordinate `v3-phy` to `v3-baw.3.5`.
3. **Break down Phase D (`v3-baw.4`) into concrete child beads when ready:**
   * `v3-baw.4.1`: Declarative metric scene graph (`place_objects`, AABBs, affordances, sensitivity, modular glTF kit)
   * `v3-baw.4.2`: Spatial Proprioception (zero-cost exact room/reach/visitor awareness without a page open)
   * `v3-baw.4.3`: Intentional spatial agency (`body_move`, `body_interact`, `body_gaze` + `arrange_place` tools)
   * `v3-baw.4.4`: Externalized self in space (binding frames/desk/window to `store-image`, `v3-yua` lanes, and `Time`/`Ambient` senses)
   * `v3-baw.4.5`: Ephemeral Live Presence plane + WebXR VR viewer & HRTF spatial audio (operator visiting in Web or VR)
   * `v3-baw.4.6`: Federated peer-to-peer visits (signed fleet grants, sensitivity-filtered rooms, doorway portals, multi-VRM rendering)
