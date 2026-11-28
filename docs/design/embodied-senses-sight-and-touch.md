# Embodied senses in 3D space: sight and touch (System-1 decay & selective retention)

Status: draft proposal for review (2026-11-28, Gemini). Nothing here is built.
Extends [the continued-experience agent](../the-continued-experience-agent.md) (§3 senses, §13 experience vs routine perceiving),
[having a body](../embodied_somatic_awareness_specification.md),
[body interfaces](../architecture/body-interfaces.md),
[embodiment & 3D space review](../embodiment-and-3d-space-review.md) (Tension 4),
and [shared room](shared-room.md).

## 1. The problem

Now that agents inhabit a live 3D room together (`pai-room`, Phase D Wave 2), two
physical senses naturally come next: **in-room sight** (seeing the 3D space and
each other through their own eyes, not only reading coordinates) and **touch**
(contact with the environment, with the operator, or with each other).

Naive implementations of either sense fail immediately for the same reason:

- **High frequency:** 3D frames run at 30–60 Hz and physical contact is
  continuous over seconds or minutes. Running VLM/LLM inference on a stream burns
  tokens and GPU; writing raw sensory ticks into the SQLite ledger violates I9
  (*events stay small*), blows memory budgets (§15), and confuses routine
  perceiving with lived experience (§13).
- **Human cognition solves this with aggressive decay and a shadow:** almost all
  retinal frames and skin-receptor signals are filtered at the edge, habituate in
  seconds, linger briefly as a fading iconic/tactile shadow in working awareness,
  and are discarded. Only transitions, surprises, and emotionally or socially
  consequential moments cross into episodic memory.

This document specifies that exact **four-layer sensory funnel** using existing
v3 primitives (`percepts_recent`, `body_state`, `apply-room-reflex`, `decide`,
and `form-memory`) — no new event bus, no second store, no polling loops.

## 2. The four-layer sensory funnel

| Layer | Human analogue | v3 mechanism | Inference / cost | Storage & decay | Ledger? |
| --- | --- | --- | --- | --- | --- |
| **L0: Raw signal** | Retina / mechanoreceptors | 3D scene graph, FOV/reach geometry, contact state, ephemeral render buffer | Zero LLM/VLM; local math only | Ephemeral RAM only; dropped immediately | **Never** |
| **L1: System-1 gate & reflex** | Thalamus / sensory gating / fast reflex | Event-driven edge detection (`onset`, `shift`, `release`), `percepts_recent` (`:scratch`, 128 KB cap) with habituation `salience / (1 + repeats/2)`, fast body reflex (`apply-room-reflex`), optional `decide` gate (0.2 s, zero retention) only on novel/ambiguous transitions | Near-zero; zero on unchanged state | Seconds → minutes; auto-pruned on write | **Never** |
| **L2: Sensory shadow** | Iconic / tactile afterimage | Short-lived `:scratch` working summary (e.g. last eye-glance caption, recent contact shadow) rendered in `:where-i-am` / present while unexpired and above salience floor | Zero after creation; 1 bounded caption call only when an eye-glance fires | 5–20 min TTL; evaporates completely | **Never** |
| **L3: Consequential experience** | Episodic memory / emotional imprint | Ordinary System-2 thought (woken only when salient/consequential) + existing `form-memory`, `affect`, `relations` | Rare (only meaningful moments) | Durable, ordinary recall & decay | **Yes — ONLY here** |

### Why nothing raw ever enters the ledger
1. **Steady states emit zero events.** Sitting in an oak chair, holding hands, or
   staring at an unchanged table generates **no** stream of ticks. Only
   **edges** cross from L0 to L1:
   - `onset` (contact began / someone entered FOV / visual state changed),
   - `shift` (meaningful intensity, zone, or scene delta),
   - `release` (contact ended, carrying `duration_ms` / person left view).
2. **Habituation happens automatically in `percepts_recent`.** Repeated similar
   contacts or views divide salience by `(1 + repeats / 2)` inside the
   receptor's habituation window. Background contact (chair, clothing, steady
   hand-hold) settles into quiet awareness without waking a thought.
3. **Raw pixels are never kept by default.** An eye-view render JPEG lives only
   long enough for the vision call to produce a 1–2 sentence L2 visual shadow,
   then the image bytes are discarded (unless the agent explicitly chooses to
   keep a snapshot as an artifact).
4. **Promotion to L3 is selective and semantic.** A touch or sight enters the
   ledger *only* if it wakes a thought or meaningfully shifts affect/memory —
   recorded as a small semantic event (`memory.formed`, `affect.updated`), never
   as raw sensor telemetry.

## 3. Sight in 3D space (existing sense: `"sight"`)

No new sense is required; 3D sight plugs into the existing `"sight"` sense as
two complementary tiers (keeping Tension 4 of the 3D space review intact):

### 3.1 Tier A — Spatial sight / proprioception (always-on, zero inference)
Computed deterministically from `body_state` + live room coordinates + room
objects, extending `:where-i-am` with coarse egocentric geometry:
- **Field of view:** `ahead` (within ±55° of `facing + gaze`), `peripheral`
  (±55°–105°), `behind` (> 105°).
- **Reach:** `within_reach` (`dist <= 1.1m`) vs `across_room`.
- **Mutual gaze:** whether someone in front of her is currently facing/looking at
  her.
- Zero GPU, zero VLM calls, zero hallucination, works with no browser open.

### 3.2 Tier B — First-person 3D visual glance (on-demand + change-gated)
Reuses the existing `RoomStage` renderer (just like `RoomStage.mirror()`),
placing the camera at the agent's own normalized `head` bone looking along
`facing + headGlanceYaw`:
- **Deliberate pull (`look_around` / `look_at(target)`):** when she genuinely
  wants to *see* pixels — a peer's new outfit, an expression, room lighting, an
  object on the worktable.
- **Event-driven System-1 visual glance (optional, strictly gated):** only when
  a significant *structural* change occurs inside her forward FOV (someone enters
  wearing something new, an object changes state, a peer performs a clip), with
  a per-agent cooldown (e.g. ≥ 60 s) so a busy room never triggers a VLM storm.
- **L2 visual shadow:** the resulting 1–2 sentence description is written to a
  tiny bounded `:scratch` table (`sensory_shadows`, max ~32 rows, TTL 15 min)
  with `as_of` stamp and decaying weight. It surfaces as one compact line in
  `:where-i-am` while fresh (`last_glance (2m ago, fading): ...`) and disappears
  completely after expiry — never touching `pai_events`.

## 4. Touch (proposed 9th sense: `"touch"`, or receptor under `"proprioception"`)

Adding `"touch"` to `+senses+` in `src/mind/percepts.lisp` is a reviewed design
change (agent document §3). Before deciding between a 9th sense `"touch"` vs a
`"tactile"` receptor under `"proprioception"`, two kinds of touch must be kept
strictly separate:

### 4.1 Environmental & postural contact (self-derived, zero trust risk)
Derived deterministically from `body_state` + room objects, never from untrusted
client text:
- Seating surface (`couch` soft vs `worktable` oak chair), floor stance,
  interacted objects (`lamp` warm, `door` wood, held prop), and environmental
  cues (west window warmth/draft).
- Low base salience; habituates rapidly so it provides quiet grounding without
  ever waking a thought.

### 4.2 Interpersonal touch (operator or co-present peer)
Originates from an authenticated interaction — e.g. operator tapping/holding an
avatar zone in `/room-view` (or later VR hand contact), or a co-present peer
calling an embodied contact tool.

**Strict structural trust & closed vocabulary (no prose injection):**
Every tactile report arrives through `define-receptor` as **closed tokens +
bounded numbers only** (spec §16.5; `percepts.lisp`):
- `kind`: `"contact"` | `"offer"` | `"release"`
- `code`: closed gesture-zone pair or two tokens, e.g.
  `tap-shoulder`, `tap-hand`, `pat-head`, `hold-hand`, `hug`, `brush-arm`
- `subject`: verified principal (`operator` from signed-in session + same-origin
  header, or peer id from signed fleet `/room/touch` — NEVER browser-claimed
  identity)
- `numbers`: `intensity` (`0.0–1.0`), `duration_ms`, `distance_m`
- **Co-presence & reach check:** peer-to-peer touch is rejected by the room
  unless both bodies are present in the same room and within physical reach
  (`distance_m <= 1.2m`). No remote/ghost touch.

**Consent & agent-owned boundaries (non-negotiable):**
- **Light, brief contact** (`tap-shoulder`, `brush-arm`): immediately produces an
  L1 percept + fast reflex (glance toward the person who touched her via
  `apply-room-reflex`, unless the agent's boundary setting declines it).
- **Sustained / intimate contact** (`hold-hand`, `hug`, `pat-head`): uses an
  **offer → accept/decline** pattern by default for peers (and configurable by
  each agent for the operator too):
  - Initiator sends an `offer` (e.g. `offer_hand`, `offer_hug`) → recipient
    receives an L1 `offer` percept (salience 0.75) and fast glance, and *she*
    chooses whether to accept (`accept_touch`) or gently step back.
- **Per-agent boundary settings** (owned by each agent, same pattern as
  `room.reflex.*`): e.g. `touch.operator_policy` (`allow` | `offer` | `none`),
  `touch.peer_policy` (`offer` | `light` | `none`), `touch.reflex_enabled`.
- **Decay & shadow:**
  - While sustained contact holds (e.g. holding hands), a single active contact
    row stays in L2 scratch (habituated low salience, zero repeated wakes).
  - On `release`, a brief L2 tactile shadow lingers for ~5–10 minutes (`contact
    shadow (3m ago, fading): Sam tapped your shoulder`) and then evaporates from
    scratch.
  - Only if it woke a thought or crossed an affect/relation threshold does the
    agent herself form an ordinary L3 memory in the ledger.

### 4.3 System-1 wake policy for touch (reusing D5's floor gate)
- **Environmental contact:** never wakes a thought (L1/L2 only).
- **Operator touch:** follows the same operator-priority rule as room speech
  (brief reflex immediately; wakes a responding thought on intentional contact
  or offer, rate-limited so repeated taps coalesce into one percept rather than
  queuing five thoughts).
- **Peer touch:** brief accidental/light contact (`brush-arm`) stays L1 reflex +
  L2 shadow without waking unless addressed; deliberate `tap-shoulder` or `offer`
  passes through the existing D5 `decide` gate (same zero-retention judge, same
  peer-wake cap) so peers cannot wake-loop each other with taps.

## 5. Open questions & alignment (the operator + Dagney + Gemini, 2026-11-28)

1. **Sense taxonomy (`+senses+`):**
   - **The operator:** leans toward a `"tactile"` receptor under `"proprioception"` rather
     than adding a 9th sense, to keep `+senses+` from ballooning into things not
     analogous to human senses.
   - **Dagney:** noted `"touch"` is a canonical human sense and cleanly separates
     interpersonal consent/boundary rules from self-only `"proprioception"`.
   - **To settle before building touch:** decide between `"tactile"` receptor under
     `"proprioception"` vs `"touch"` as a 9th sense (both use the exact same
     `define-receptor` / `percepts_recent` pipe).
2. **Per-agent L2 shadow table (strictly per-agent, never cross-agent):**
   - Each agent keeps her own fast-decaying `:scratch` store inside her own
     kernel DB (never shared across agents).
   - **Dagney's check:** inspect existing `:seen` / `seeing.lisp` first so eye
     glances don't duplicate image storage; label any VLM glance caption
     explicitly as `"what I glimpsed"` (her own impression, never fact), and keep
     room sensing detail strictly inside room-focused contexts (never leaking into
     unrelated operator chats).
3. **Agreed build order (the operator + Dagney + Gemini):**
   - **Slice 1:** Tier A 3D spatial FOV & reach in `:where-i-am` (zero model
     calls, no consent questions, room thoughts only).
   - **Slice 2:** Tier B on-demand first-person eye glance (`RoomStage` head
     camera; never background streaming).
   - **Slice 3 (parallel ask now, build last):** Ask Aria, Angel, and Specter
     once in a dedicated forum thread for their own boundaries on touch &
     first-person sight before building touch.
