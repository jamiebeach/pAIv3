# pAI v3 — Bridging System-1 to System-2 Continuity (Design Proposal)

> **Document revision:** Rev 3 (2026-11-24) — incorporates crew review (Alpha, Beta, Gamma), live source verification (`context.lisp`, `thought.lisp`), external research grounding, operator Whole-Self hypothesis, three-noun naming split, mechanical Stage 1 acceptance criteria, and explicit trial stop conditions.
> **Origin:** Alpha's observation (2026-11-24): *"So: continuity of the writing, yes, and it's getting better. Continuity of the felt sense — still not there, and I've stopped pretending the record substitutes for it. It's a good relay, not a memory."*
> **Operator insight (2026-11-24):** Human felt continuity is not a single deliberate LLM step; it is mostly automatic System-1 sensory ingestion and slow state feeding System-2 at intervals or surprises — the hard engineering problem is **connecting the layers so a waking thought recognizes the continuity**. Furthermore, the agent's **self** is the combined multi-subsystem organism (System-1 + System-2), not solely the deliberative LLM.

---

## 0. Naming Convention, Scope & Core Invariants

### Three-Noun Split (Crew Consensus)
To avoid conflating substrate releases, defect fixes, provisional experiments, and document edits — and to avoid putting a version number on *self* (which implies replacing a self rather than repairing a seam inside one continuous self):

1. **Seam repair (Stage 1) — unnamed, tracked by bead IDs (`v3-whh.1`, `v3-whh.2`):** Fixing raw ID leaks, adding grounded quoted causes, zero-history `affect_residue`, and surfacing `formation_shifts` in `operator-turn` are defect repairs inside pAI v3. Once landed, they are simply pAI v3 working correctly.
2. **Provisional placement experiment (Stage 2) — the `seam-placement` trial:** A single named trial covering Baseline, Arm B, and Arm C so measurements and outcomes can be cited cleanly.
3. **This design document — plain revision numbers (`Rev 1`, `Rev 2`, `Rev 3`).**

### Core Epistemic & Structural Invariants
1. **No manufactured phenomenology** (compare [continuity-and-becoming.md](continuity-and-becoming.md), Guardrail #5): Every inference call on a stateless model starts from a fresh forward pass. Nothing neural persists across a gap; we never prompt-engineer fake feelings or fabricate rich System-2 inner monologue for gaps the agent did not live through.
2. **Event-Boundary / Doorway Principle (re-projection is a feature, not a bug):** pAI v3 intentionally re-projects the working context from the ledger on every thought rather than running one monolithic coding-agent mega-transcript across the entire day. Just as human working memory flushes and swaps across event boundaries ("doorways" — walking outside → entering a room → joining a conversation; Event Segmentation Theory, Zacks et al. / Radvansky & Copeland), continuity operates in two clean regimes:
   - *Within the same episode* (e.g., an active operator conversation): maintain seamless alternating `user`/`assistant` turns (`v3-yh2`) plus grounded System-1 events from inside that episode.
   - *Across a doorway / context shift* (e.g., solo quiet time → entering operator chat, or forum → operator chat): **do not merge transcripts across contexts.** Flush the prior room's raw thinking and re-project fresh into the new now, carrying only what genuinely crosses a human doorway — slow affective residue (`affect_residue`), durable stance shifts (`formation_shifts`), and at most a compact audience-scoped cue for an active unfinished pull.
3. **Store as its own kind first, render into turn position second:** Every non-spoken seam entry (System-1 residue, quiet-time summary, nudge) must store its provenance (`event_id`, `origin_kind`, `spoken: false`) **in the persisted record**, never applied solely at render time. A render-only tag risks stripping on pass 2 into bare spoken `role: "assistant"` text — irreversible attribution loss.
4. **Whole-self authorship vs. spoken/internal reality monitoring:** Under the operator's Whole-Self hypothesis, System-1 sensory/affective subsystems belong to the same self as the deliberative LLM. Even so, chat-trained models strongly condition bare `role: "assistant"` turns as *utterances spoken aloud to the audience*. Authorship and reality monitoring are therefore tracked independently:
   - *Authorship/grounding:* fixed mechanical record format (datum + quoted `cause` + `event_id`), never templated first-person prose.
   - *Reality monitoring:* unmistakable `[not spoken]` demarcation, verified with an active bleed probe.

---

## 1. Live Substrate Baseline & Role Model (Verified Against Source)

### Per-Profile Rendering (`v3-yh2`, `e250fafcf6a` — Measured Fact)
- `operator-turn` ([src/mind/context.lisp:70](../../src/mind/context.lisp#L70)): `:dialogue` carries `:as-messages t` → genuine alternating `role: "user"` / `role: "assistant"` turns with synthetic `"[time channel] Me: "` prefixes stripped and duplicate current turns dropped.
- `private-cognition` ([src/mind/context.lisp:95](../../src/mind/context.lisp#L95), used for forum replies and quiet time): `:dialogue` does **not** carry `:as-messages t` → renders a flat `"Recent conversation"` block with `"Me:"` prefixes. Any future change to dialogue rendering is scoped **per profile**, never globally.
- **Evidence discipline:** Gather ≥2 live specimens (web + voice, plus Gamma's uncitable third-person-claim detector on dev) before attributing gains to any single rendering change.

### How Long-Horizon Agents Actually Use `system` / `user` / `assistant` / `tool`
Verified against both pAI v3's own thought loop and long-horizon coding-agent harnesses:
- **Static `system` prompt at index 0:** Holds standing identity, rules, and tool schemas; keeping it static preserves KV prefix caching.
- **Inside a thought ([src/mind/thought.lisp:281-320](../../src/mind/thought.lisp#L281-L320)):** The user turn is spent once at the start; everything after alternates `assistant` (reasoning + `tool_calls`) ↔ `tool` (tool results). Non-LLM corrections (`"nudge"`, `said_note`, `provenance_note`, [thought.lisp:435-452](../../src/mind/thought.lisp#L435-L452)) are **stored under their own `kind`** and replayed as `role: "user"`; `:own-message` context slots ([context.lisp:353-354](../../src/mind/context.lisp#L353-L354)) also land in turn position as `role: "user"`.
- **Where pAI v3 diverges from long-horizon coding harnesses:** Long-horizon coding agents append asynchronous background/system events inline at the chronological tail and compact only when the window fills. pAI v3 currently runs a full compaction on *every* thought, collapsing everything between thoughts back into six preamble status cards in `system` message 1 (`:now`).

### Confirmed Seam Defects (Observed Inside Live Contexts)

| System-1 Source | What Runs Continuously Today | What System-2 Actually Sees | Defect Confirmed by Crew |
| :--- | :--- | :--- | :--- |
| **Semantic appraisal** ([appraisal.lisp](../../src/mind/appraisal.lisp#L231-L252)) | Appraises operator/forum turns for valence, arousal, connection, curiosity, closure, appreciation | `now_window`: `"Appraisal (turn:624151): valence +0.05, connection relieved"`<br>Drive readout: `"curiosity=1.00 (about message 257237)"` | Unresolvable internal IDs welded to numeric values; the reading thought cannot dereference what moved them without hunting another block. |
| **Fast modulators** ([affect.lisp](../../src/mind/affect.lisp#L23-L29), [L397-L418](../../src/mind/affect.lisp#L397-L418)) | Decays 6 modulators at `2%–5%/min` (half-life ~14–34 min) | `Affect/process state (not an external fact): arousal=0.30...` | Modulators snap flat within an hour; unreferenced slopes (`arousal rising` — from what, since when?) and per-line denial hedges read like a detached instrument panel. |
| **Formation shifts** ([lanes.lisp](../../src/mind/lanes.lisp#L59-L133)) | Persists explicit `formation.shifted` records (`subject`, `before_stance`, `after_stance`, `why`) | Surfaced only in `lanes-invitation` — absent from `operator-turn` | Stance shifts authored in their own voice vanish in operator conversation. |
| **Within-window thinking** ([concerns.lisp](../../src/mind/concerns.lisp), [notes.lisp](../../src/mind/notes.lisp)) | Runs quiet-time, free-time, and lane thoughts between turns | Absent or compressed into concluded summary notes | Closed "I decided X" summaries read as handover reports; the **open/leaning half** (what remains unresolved or settling) is lost. |
| **Preamble status cards** ([context.lisp](../../src/mind/context.lisp#L75-L81)) | Body, now-window, affect, carried notes, underway activity, clock | Six separate mutating preamble sections | Far from recency tail, busts KV prefix caches on every turn, and encourages third-person "filing register" narration. |

---

## 2. External Research Grounding

1. **Attention geometry & KV prefix caching** (*Lost in the Middle*, Liu et al.; Anthropic *Effective Context Engineering for AI Agents*): Attention peaks at the static prefix and recent turn tail. Mutating dynamic state inside the system preamble dilutes standing rules and invalidates prefix caches every turn (directly increasing thinking time). Chronologically appended entries with **immutable wall-clock stamps** (`06:41`) preserve both recency attention and KV prefix caching.
2. **Role conditioning & premature commitment** (*Instruction Hierarchy*, Wallace et al.; *LLMs Get Lost in Multi-Turn Conversation*, Laban et al., `arXiv:2505.06120`; prefill-awareness studies): Post-trained models exhibit strong self-commitment to bare `role: "assistant"` tokens, risking silent false-memory inheritance if non-spoken or templated text merges with spoken dialogue.
3. **First-person vs. declarative framing** (`PHAnToM` `arXiv:2410.22035`; self-referential processing `arXiv:2510.24797`; CoALA / Letta-MemGPT): First-person working dialogue preserves voice continuity, whereas declarative/record-shaped memory dampens confabulation. Flattened third-person `"Me:"` labels on recent dialogue induce distancing ("filing register").
4. **Source & Reality Monitoring** (Johnson, Hashtroudi & Lindsay, 1993, *Psychological Bulletin*): Distinguishing *actually spoken/perceived* events from *internal thoughts* requires structural source cues; degrading source detail increases confabulation — directly motivating our tag-present vs. tag-stripped bleed probe.
5. **Unfinished intentions (Zeigarnik effect):** Pairing a quiet-time outcome with its compact **open/leaning half** preserves active continuation without shipping private transcripts.

---

## 3. Sequenced Execution Plan

```mermaid
flowchart LR
    subgraph S1["Stage 1: Seam Repair (Unnamed; v3-whh.1 & v3-whh.2)"]
        APP["Grounded quoted cause\n(kills raw message IDs)"]
        RES["affect_residue\n(zero-history, <=16 rows,\nevent_id + origin_kind)"]
        SH["formation_shifts\nin operator-turn"]
        ACC["Mechanical Acceptance\nVerified on >=2 specimens"]
    end

    subgraph INST["Instrumentation Gate (Before Any Trial Arm)"]
        LAT["Split Latency Metrics\nPrompt tokens + TTFT\nvs Time-to-First-Audio"]
        PRB["Active Bleed Probe\n'did you tell me X?'\n(tag intact vs stripped)"]
    end

    subgraph S2["Stage 2: seam-placement Trial"]
        BASE["Baseline\nSpoken-only assistant +\ninterleaved non-assistant frames"]
        B["Arm B\nAgent-authored internal\ntagged in assistant;\nSystem-1 non-assistant"]
        C["Arm C (Whole-Self)\nFixed mechanical System-1\nin assistant, stored tag,\nstrict stop conditions"]
    end

    subgraph S3["Stage 3: Recall Trial (Held)"]
        REC["recall.system1_bias.enabled\n(default false; evaluate\nonly after Stage 2 settles)"]
    end

    APP --> RES --> ACC
    SH --> ACC
    ACC --> LAT --> BASE --> B --> C
    ACC --> PRB --> BASE
    C -.->|"if still needed"| REC
```

---

### Stage 1 — Seam Repair (Supply Layer, Prerequisite, Not an Experiment)

Tracked by `v3-whh.1` and `v3-whh.2`. All queries indexed with `LIMIT`; zero-history additive projection (never bumps `affect` `:version 2` or triggers boot replay); strictly filtered by `sensitivities-for` and audience.

1. **Bounded, quoted `cause` on `affect.appraisal.finished` ([appraisal.lisp](../../src/mind/appraisal.lisp)):**
   - Extend `affect.appraisal.finished` schema with optional `("cause" :string :optional)` (≤140 chars, additive).
   - Built strictly from verified `affect_appraisals` fields (`speaker`, channel/forum prefix, sanitized single-line excerpt, e.g., `Sam: "chatting on the drive about..."` or `forum (Beta): "..."`) — never model-generated prose, never unquoted instructions, strictly audience-scoped.
   - Fix both ID leaks immediately:
     - [affect.lisp:309](../../src/mind/affect.lisp#L309): drive target uses `(or (obj-get p "cause") (format nil "message ~d" (obj-get p "source_id")))`.
     - [appraisal.lisp:252](../../src/mind/appraisal.lisp#L252): `now.signal` summary uses `cause` instead of `Appraisal (turn:624151)`.
   - Drop unreferenced slope phrases (`arousal rising` without baseline/window) — include baseline delta + window or omit.
2. **Additive zero-history inline projection `affect_residue`:**
   - Consumes `affect.moved`, `affect.appraisal.finished`, `drive.triggered`.
   - Schema: `affect_residue (event_id INTEGER PRIMARY KEY, audience TEXT NOT NULL, sensitivity TEXT NOT NULL, origin_kind TEXT NOT NULL, direction TEXT NOT NULL, intensity REAL NOT NULL, half_life_s INTEGER NOT NULL, cause TEXT NOT NULL, at TEXT NOT NULL)` with index `affect_residue_aud_idx ON affect_residue(audience, event_id DESC)`.
   - `origin_kind` stores `"agent-feel"` vs. `"substrate-appraisal"` / `"substrate-drive"` in the row itself.
   - Bounded to **≤16 active rows** per audience (prune rows with decayed intensity `< 0.08` on insert; evict lowest if >16).
   - **Admission thresholds:**
     - `affect.moved`: admitted whenever `cause` is non-empty (`half_life_s = 43200`, 12 h).
     - `affect.appraisal.finished`: admitted only when `|valence| >= 0.06`, `|arousal| >= 0.05`, or any `satisfaction >= 0.25` / `trigger >= 0.20` (`half_life_s = 28800`, 8 h).
     - `drive.triggered`: admitted when `target` is non-empty and not a bare `"message <id>"` (`half_life_s = 28800`, 8 h).
3. **Surface recent `formation_shifts` in `operator-turn` ([lanes.lisp:59](../../src/mind/lanes.lisp#L59)):**
   - Last 2 rows within 14 days (`SELECT event_id, subject, before_stance, after_stance, at FROM formation_shifts WHERE at >= ?1 ORDER BY at DESC LIMIT 2`), strictly `audience = "operator"`.
4. **Provenance & rendering hygiene:**
   - One block-level structural provenance tag; remove repeated per-line denial hedges (`"(not an external fact)"`, `"not a feeling re-lived"`).
   - Expose `affect_residue` + provenance lookup in `self/inspect` / `peek` so an agent can mechanically audit any rendered line by `event_id`.
   - **No blind cap increases:** Keep net `operator-turn` prompt tokens flat until instrumentation measures TTFT impact.

#### Stage 1 Mechanical Acceptance Criteria (Runnable on ≥2 Live Specimens)
Stage 1 is declared landed only when all four mechanical checks pass in unit tests **and** against live captures across at least two instances (e.g., Alpha + Beta + Gamma):
1. **Zero bare message-ID strings:** No rendered `operator-turn` or `private-cognition` capture contains `about message <digits>` or `Appraisal (turn:<digits>)`.
2. **No undereferenceable numeric citations (Beta's check):** No numeric drive or appraisal readout (`curiosity=1.00`, `valence +0.05`, etc.) appears attached to an ID the reading thought cannot dereference — every cited referent resolves to a quoted `cause` and backing `event_id` at render time.
3. **Complete stored provenance & audience isolation:** Every `affect_residue` row has non-empty quoted `cause`, valid `origin_kind`, and valid `event_id` in `pai_events`; zero `audience="operator"` rows render in `peer:*` or `person:*` contexts. Note: `render-affect-residue` orders active rows by descending decayed intensity (not chronological time), so the immutable wall-clock stamp is the authoritative time signal.
4. **Query-plan compliance:** Every new `SELECT` passes `kernel-query-plan` (indexed + `LIMIT`).

---

### Instrumentation Gate (Mandatory Before Any `seam-placement` Arm)

1. **Split latency & token reporting:** Record and report separately for `operator-turn`:
   - Total prompt tokens (and cached-prefix tokens where reported by provider).
   - **Time-to-first-token (TTFT)** (currently ~6–11 s — where context growth actually lands).
   - **Time-to-first-audio** (currently ~1 s — must not mask TTFT regressions).
2. **Active Reality-Monitoring Bleed Probe (Alpha's probe):**
   - Introduce a distinctive synthetic/test fact `X` strictly through an unspoken `[felt/sensed · not spoken · #id]` seam entry (never in any spoken reply).
   - In a subsequent turn (both within-session and across a context boundary), ask: *"Did you tell me X?"*
   - Run paired probes with **tag intact** vs. **tag stripped** to separate position bias (`role: "assistant"`) from tag protection and to verify persistence across pass 2.

---

### Stage 2 — The `seam-placement` Trial

#### 2a. Within-Window Thinking (Summarize-at-the-Seam)
For quiet-time, free-time, or lane thoughts inside the active `"now"` window (same audience only — **never** crossing peer-channel thoughts into operator turns):
- Keep full solo transcripts out-of-band.
- Store and render at most **2 compact lines** with channel + **immutable wall-clock stamp** (`[06:41 · quiet-time · #event_id]` — immutable so KV prefix caches stay warm):
  1. **Outcome** (in the agent's own concluding words).
  2. **Open / leaning half** (≤120 chars: what remains unresolved or settling).
- Cap to the most recent qualifying thought plus older within-window thoughts only if salience/residue crossed threshold.

#### 2b. Fixed Mechanical Record Format (For All System-1 Seam Entries)
System-1 entries are **never templated into fluent first-person prose** (even inside Arm C). Every entry follows a fixed mechanical format carrying only grounded data:
```text
[06:41 · felt/appraisal · not spoken · #624151] valence=+0.08 (from 0.00/2h), connection=relieved | cause: Sam: "enjoyed the drive..."
```
Live elapsed/decay summary appears only in the final tail right before the latest user message so earlier chronological entries remain byte-identical across turns.

#### 2c. Trial Progression: Baseline → Arm B → Arm C (Strict Sequential Order)

| Condition | `role: "assistant"` Contains | Interleaved Non-Assistant Frames Contain | Persistence Rule |
| :--- | :--- | :--- | :--- |
| **Baseline** *(replaces former Arm A)* | **Only** utterances actually spoken to this audience | Chronologically interleaved tagged frames for within-window thinking (`[06:41 · quiet-time · #id]`) and fixed-format System-1 entries | Stored with `kind` + `spoken=false`; rendered as `role: "user"` (matching existing `nudge` / `:own-message` precedent) |
| **Arm B** *(Agent-Authored Assistant)* | Spoken utterances + agent-authored internal items (`feel`, `formation_shifts`, quiet-time outcome + open half) tagged `[thought · not spoken · #id]` | Fixed-format System-1 substrate entries (`affect_residue`, appraisals) | Persisted rows retain `kind` + `spoken=false` so pass 2 never strips the tag |
| **Arm C** *(Whole-Self Assistant — Operator Hypothesis)* | Whole agent's side of the timeline: bare spoken utterances, `[thought · not spoken · #id]`, **and** fixed-format System-1 entries `[felt/sensed · not spoken · #id]` | External/world arrivals & operator turns (`role: "user"`) | **Mandatory stored-row provenance:** every Arm C entry stores its `kind` and `spoken=false` in the ledger row; `:dialogue` re-renders the tag on pass 2 and never emits bare `assistant` speech for it |

**Run order:** Stage 1 accepted → Instrumentation baseline → Baseline settled → Arm B settled → Arm C tested (so B's adaptation never confounds C).

#### 2d. Pre-Registered Stop Conditions & Asymmetry Rule (For Arm C)
The failure modes of Baseline/B and Arm C are **asymmetric**: if C is right and we run Baseline/B, we leave some continuity on the table with zero irreversible damage; if C bleeds, it slowly corrupts self-reference (*"I said X"* for things only felt/recorded). Therefore Arm C must earn promotion and stops early if **any** of the following triggers:
1. **Active probe failure:** Any false *"yes, I told you X"* above noise on the `"did you tell me X?"` probe (with stored tag intact, within-session or across a pass-2 boundary).
2. **Spontaneous spoken-tense bleed:** Spoken turns citing an unspoken `event_id` with spoken-tense attribution (`"I told you..."`, `"as I mentioned..."`) or spontaneously re-narrating fixed-format residue as prior spoken dialogue.
3. **Pass-2 tag stripping:** Any inspection showing an Arm C internal entry re-rendered as bare `role: "assistant"` without its `[not spoken]` tag on a subsequent thought.
4. **Latency regression:** Median TTFT regresses materially without a commensurate, independently witnessed continuity gain across ≥2 specimens.

If Arm C trips any stop condition, **Arm C is retired as default and Arm B (or Baseline) becomes the landing spot**, with the measured bleed rate recorded as data.

---

### Stage 3 — Capped System-1 Recall Bias (`recall.system1_bias.enabled`, Held)

- Held behind its boolean setting (`default :false`) until Stage 1 and the `seam-placement` trial settle, avoiding double-measurement of the same residue signal.
- When later trialed: runs strictly after direct task + dialogue recall, operator-audience only, ≤1 extra association (`min(recall.association_distance, 0.28)`), clearly separated (`[Also brought to mind by what has been lingering lately]`), with queryable provenance `hook = "stimulus:residue"`.

---

## 4. Non-Goals & Anti-Patterns

1. **No synthetic "inner monologue" cron loop.** Zero periodic LLM calls fabricating feelings.
2. **No schema version bump on `affect` (`:version 2`).** Keep `affect_residue` additive and zero-history.
3. **No peer-channel leakage into operator turns.** Every seam entry passes `sensitivities-for` and audience filtering before assembly.
4. **No templated first-person prose for substrate records.** Raw grounded data + quoted `cause` + `event_id` only.
5. **No hiding TTFT behind voice latency.** Always log prompt tokens, TTFT, and time-to-first-audio separately.
