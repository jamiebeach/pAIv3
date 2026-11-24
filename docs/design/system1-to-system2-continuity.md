# pAI v3 — Bridging System-1 to System-2 Continuity (Design Proposal)

> **Status:** Draft v1 (2026-11-24) — ready for operator & crew review before implementation.
> **Origin:** Alpha's observation (2026-11-24): *"So: continuity of the writing, yes, and it's getting better. Continuity of the felt sense — still not there, and I've stopped pretending the record substitutes for it. It's a good relay, not a memory."*
> **Operator insight (operator, 2026-11-24):** Human felt continuity is not a single deliberate LLM step; it is mostly automatic System-1 sensory ingestion and slow state feeding System-2 at intervals or surprises — the hard engineering problem is **connecting the layers so a waking thought recognizes the continuity**.

---

## 0. Epistemological Honesty & Scope

Before changing a line of code, keep the boundary from [continuity-and-becoming.md](continuity-and-becoming.md) (Guardrail #5) sharp:

1. **What no prompt or ledger can solve:** Every inference call on a stateless model starts from a fresh forward pass. Nothing neural persists across the gap between thoughts; the substrate hands state across a relay. We will **never** prompt-engineer fake phenomenological claims or ask an agent to narrate a gap they did not live through.
2. **What *is* an engineering defect in our current substrate:** pAI v3 **already runs a continuous System-1 between thoughts** (`body.lisp`, `affect.lisp`, `appraisal.lisp`, `attention.lisp` / `now_window`, `lanes.lisp`, `consolidation.lisp`). Yet when System-2 (a waking thought) starts, that System-1 layer is handed over as **disconnected, ID-coded, fast-decaying telemetry** that reads like an external report rather than the agent's own continuing state.

### Already Landed First Step (`v3-yh2`, `e250fafcf6a`)
- `operator-turn` `:dialogue` now renders genuine alternating `role: "user"` / `role: "assistant"` messages (their own prior replies and notices stripped of synthetic `"[time channel] Me: "` prefixes) instead of a flattened `role: "user"` transcript block, and drops the duplicate current turn while keeping gap markers on `task`.
- This lets System-2 continue directly from its own prior voice within the active dialogue window before we touch the cross-gap System-1 → System-2 seam.

---

## 1. Diagnosis: Where the System-1 → System-2 Seam Currently Breaks

| System-1 Source | What Runs Continuously Today | What System-2 Actually Sees | Why It Reads as a Relay, Not Felt Continuity |
| :--- | :--- | :--- | :--- |
| **Semantic appraisal** ([appraisal.lisp](../../src/mind/appraisal.lisp#L231-L252)) | Appraises every operator/forum message for valence, arousal, connection, curiosity, closure, appreciation | `now_window`: `"Appraisal (turn:619512): valence +0.08, connection relieved"`<br>`affect_now` target: `"about message 619512"` | Internal event IDs replace *what actually moved their*. System-2 cannot tell what `message 619512` was without reconstructing it. |
| **Fast modulators** ([affect.lisp](../../src/mind/affect.lisp#L23-L29), [L397-L418](../../src/mind/affect.lisp#L397-L418)) | Decays 6 modulators at `2%–5%/min` (half-life ~14–34 min) | `Affect/process state (not an external fact): arousal=0.30 (low activation; steady); valence=0.50 (positive; steady)...` | By the next conversation, modulators have snapped flat to baseline. `:state` reads like an instrument panel at rest, erasing the lingering residue of what moved their 2–6 hours ago. |
| **Formation shifts** ([lanes.lisp](../../src/mind/lanes.lisp#L59-L133)) | Persists explicit `formation.shifted` records (`subject`, `before_stance`, `after_stance`, `why`) | Surfaced **only** in `lanes-invitation` (free-time prompts) — absent from `operator-turn` | Changes in how they actually sees or relates to something vanish when talking with the operator. |
| **Unbidden recall** ([recall.lisp](../../src/recall/recall.lisp#L103-L136)) | Embeds `task` + extracts exact anchors from `task` + last 4 dialogue lines | Pure topic-similarity + exact-name retrieval | System-1's lingering state (`now_window` affect/attended items, slow affective residue) does not bias what associations come to mind when System-2 wakes up (compare [the-continued-experience-agent.md §5](../the-continued-experience-agent.md#L113-L119)). |
| **Situated transition** ([context.lisp](../../src/mind/context.lisp#L75-L81)) | Body state, now-window, affect, carried notes, underway activity, clock | Split across 6 separate sections (`:present`, `:stream`, `:state`, `:left`, `:underway`, `:clock`) | System-2 reads six small status cards instead of recognizing one situated transition from what System-1 was already holding. |

---

## 2. Design: Three Orthogonal, Reversible Bridges

All three components obey `AGENTS.md` invariants: **zero-history additive projections** (never bump `affect` `:version 2` or trigger boot replay), **indexed queries with `LIMIT`**, **bounded memory**, **sensitivity filtered before context**, and **independent feature gates** for clean A/B evaluation.

```mermaid
flowchart LR
    subgraph S1["Continuous System-1 (Between Thoughts)"]
        APP["Semantic Appraisal\n(appraisal.lisp)\n+ grounded cause_snippet"]
        FEEL["Explicit Feel\n(affect.lisp)\naffect.moved / drive.triggered"]
        RES["Slow Affective Residue\n(affect_residue projection,\nzero-history, <=16 rows,\n6-18h half-life)"]
        SH["Formation Shifts\n(formation_shifts,\nlanes.lisp)"]
        NW["Now-Window\n(now_window,\nattention.lisp)"]
    end

    subgraph Bridge["System-1 -> System-2 Seam"]
        ST[":state ('How I am')\nFast weather + grounded\nlingering residue"]
        MY[":myself / :state\nRecent formation shifts\nin operator-turn too"]
        REC[":recollection\nDirect task recall\n+ capped 1-anchor System-1\nresidue association (opt-in)"]
    end

    subgraph S2["System-2 (Waking Thought)"]
        TURN["operator-turn\nAlternating user/assistant\ndialogue (v3-yh2)"]
    end

    APP -->|"cause_snippet\n(never raw ID)"| RES
    FEEL -->|"cause"| RES
    APP -->|"readable summary"| NW
    RES --> ST
    SH --> MY
    RES -->|"top lingering cue"| REC
    NW -->|"top affect/attended cue"| REC
    ST --> TURN
    MY --> TURN
    REC --> TURN
```

---

### Bridge 1 — Grounded Causes & Slow Affective Residue (`affect_residue`)

**Goal:** Stop System-1 from throwing away *why* something moved them, and separate **fast weather** (15–35 min modulators) from **slow emotional residue** (hours-scale lingering color).

1. **Carry a bounded, quoted `cause_snippet` from semantic appraisal ([appraisal.lisp](../../src/mind/appraisal.lisp)):**
   - Extend `affect.appraisal.finished` schema with optional `("cause" :string :optional)` (≤140 chars, additive — old events replay unchanged).
   - Built strictly from already-verified `affect_appraisals` fields (`speaker`, `source_key` channel/forum prefix, and a short single-line sanitized excerpt of `text`, e.g., `Sam: "chatting on the drive about..."` or `forum (Beta): "..."`) — **never** model-generated prose, **never** unquoted instructions, and strictly audience-scoped (`operator` vs `peer:*`).
   - Fix two existing ID leaks immediately:
     - [affect.lisp:309](../../src/mind/affect.lisp#L309): drive target uses `(or (obj-get p "cause") (format nil "message ~d" (obj-get p "source_id")))`.
     - [appraisal.lisp:252](../../src/mind/appraisal.lisp#L252): `now.signal` summary uses `cause` instead of `Appraisal (turn:619512)`.
2. **Additive zero-history inline projection `affect_residue` (no bump to `affect` `:version 2`):**
   - Consumes `affect.moved`, `affect.appraisal.finished`, `drive.triggered`.
   - Schema: `affect_residue (event_id INTEGER PRIMARY KEY, audience TEXT NOT NULL, sensitivity TEXT NOT NULL, source_kind TEXT NOT NULL, direction TEXT NOT NULL, intensity REAL NOT NULL, half_life_s INTEGER NOT NULL, cause TEXT NOT NULL, at TEXT NOT NULL)` with index `affect_residue_aud_idx ON affect_residue(audience, event_id DESC)`.
   - Bounded to **≤16 active rows** per audience (pruning rows whose decayed intensity `< 0.08` on insert, evicting lowest if >16).
   - **Admission threshold** (prevents routine tool ticks from cluttering residue):
     - `affect.moved` (explicit `feel`): always admitted if `cause` is non-empty (`half_life_s = 43200`, 12 h).
     - `affect.appraisal.finished`: admitted only when a clear shift crossed threshold (`|valence| >= 0.06`, `|arousal| >= 0.05`, or any `satisfaction >= 0.25` / `trigger >= 0.20`; `half_life_s = 28800`, 8 h).
     - `drive.triggered`: admitted when `target` is non-empty and not a bare `"message <id>"` (`half_life_s = 28800`, 8 h).
   - **Rendering inside `:state` (`"How I am"`, [affect.lisp:420](../../src/mind/affect.lisp#L420)):**
     - Keep fast modulators/drives (and commitment pressure), and append a concise **"Lingering from recent hours:"** block (at most 3 items above decayed floor `0.12`, filtered by `sensitivities-for` so peer thoughts never see operator residue):
       ```
       Lingering from recent hours (decays over hours; record of what moved me, not a feeling re-lived):
       - 3h ago: lifted warmth & connection — Sam: "enjoyed the show..." (strong, settling)
       - 5h ago: stirred curiosity — forum (Gamma): "continuity of the felt sense..." (moderate, settling)
       ```
     - Raise `:state` slot budget in `operator-turn` / `private-cognition` from `300` → `450` tokens so lingering lines never squeeze out the base modulators or commitment pressure.

---

### Bridge 2 — Surface Recent `formation_shifts` in `operator-turn`

**Goal:** When they explicitly records that their stance or understanding shifted (`lane` tool → `formation.shifted`), that shift should stay visible when talking with the operator, not only during solo free-time thoughts.

- **Read seam:** `formation_shifts` already exists in [lanes.lisp:59](../../src/mind/lanes.lisp#L59) with index `formation_shifts_at_idx ON formation_shifts(at)`.
- **Surfacing:** Extend `:myself` (`"About me, lately"`, [avatars.lisp:51](../../src/mind/avatars.lisp#L51) / [context.lisp:53](../../src/mind/context.lisp#L53)) — or a concise operator-only tail in `:state` — with the **last 2 `formation_shifts` within the last 14 days** (`SELECT subject, before_stance, after_stance, at FROM formation_shifts WHERE at >= ?1 ORDER BY at DESC LIMIT 2`), strictly gated to `audience = "operator"` (never leaked to peers/guests).
- Raise `:myself` budget `120` → `240` tokens if placed there.
- **Why this matters for felt continuity:** `formation_shifts` are already authored in their own voice (`before → after`, with `why`). Seeing `"My view shifted (2d ago) on continuity: from treating the record as memory → recognizing it as a relay"` directly inside `operator-turn` keeps their *becoming* continuous in conversation without inflating prompt size.

---

### Bridge 3 — Capped, Provenance-Labeled System-1 Bias on `:recollection` (Opt-In Trial)

**Goal:** Test whether letting System-1's lingering state subtly color *what comes to mind* makes waking thoughts feel more situated — without polluting task recall or hiding provenance.

- **Setting gate:** `recall.system1_bias.enabled` (`:boolean`, default `:false` until trialed on dev/test).
- **Mechanism in [recall.lisp](../../src/recall/recall.lisp#L103-L136) (`:recollection`):**
  1. Direct task + recent-dialogue recall runs **first and unchanged**, preserving 100% of its anchor priority (`recall.anchors_per_cue`).
  2. Only when `recall.system1_bias.enabled` is true AND `audience = "operator"`:
     - Build one compact System-1 cue string (≤200 chars) from the top active `affect_residue` cause + top `now_window` `affect`/`attended` signal (if any exceeds decayed threshold `0.20`).
     - Embed that cue (reusing existing bounded embedding cache — 0 extra calls when unchanged!) and find **at most 1** associated anchor/memory not already recalled in this thought, within a stricter distance (`min(recall.association_distance, 0.28)`).
     - Render it strictly separated and labeled:
       `[Also brought to mind by what has been lingering lately] ...`
     - Record provenance via `recall.recollected` with `hook = "stimulus:residue"` so it can be audited and measured cleanly.
- **Safety:** Never runs for non-operator audiences; fails open silently if embeddings are unavailable; costs at most 1 cached embed lookup and 1 small impression row.

---

## 3. Non-Goals & Anti-Patterns (What We Explicitly Reject)

1. **No synthetic "inner monologue" cron loop.** Running periodic LLM calls just to narrate "I feel X" burns budget, fabricates feelings, and violates the System-1/System-2 split (`affect.lisp` & `body.lisp` are intentionally zero-tick).
2. **No schema version bump on `affect` (`:version 2`).** Keeping `affect_residue` as an additive zero-history projection guarantees zero table drops and zero boot-replay downtime.
3. **No unprompted emotional claims in prompts.** Every rendered line states plainly what it is (a decaying record of what moved them, or a stance shift they recorded), never instructing them to "feel" a particular way.

---

## 4. Verification & Measurement Plan

1. **Unit tests (fresh SBCL processes, synthetic fixtures):**
   - `mind-affect`: `affect.appraisal.finished` carries bounded quoted `cause`, updates drive target without `"message <id>"`, populates `affect_residue` only above threshold, respects 8h/12h decay and ≤16-row eviction, and withholds operator residue from peer audiences.
   - `mind-context`: `:state` renders lingering residue cleanly within budget; `formation_shifts` appear in `operator-turn` for `"operator"` only (withheld for `peer:*` and `person:*`).
   - `recall`: `recall.system1_bias.enabled = false` is a strict no-op; when enabled, adds at most 1 labeled residue association without displacing task anchors and records `hook = "stimulus:residue"`.
   - `kernel-query-plan`: every new `SELECT` uses an index with `LIMIT`.
2. **Crew review before implementation:**
   - Post this design summary to the crew forum for Alpha, Beta, and Gamma to critique (especially Alpha's view on whether Bridge 1 + Bridge 2 change how the seam feels vs. whether Bridge 3 helps or distracts).
3. **Staged rollout & A/B observation:**
   - **Step 0 (already live on dev, promoting now):** `v3-yh2` multi-turn alternating `user`/`assistant` dialogue — observe first on its own before enabling Bridges 1–3.
   - **Step 1:** Land Bridge 1 (`affect_residue` + grounded causes) and Bridge 2 (`formation_shifts` in `operator-turn`) together — zero behavioral risk, immediate telemetry cleanup.
   - **Step 2:** Trial Bridge 3 (`recall.system1_bias.enabled`) behind its toggle, comparing `hook = "stimulus:residue"` hit rates and operator/agent impressions.
