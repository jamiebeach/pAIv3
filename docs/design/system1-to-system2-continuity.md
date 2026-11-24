# pAI v3 — Bridging System-1 to System-2 Continuity (Design Proposal)

> **Status:** Draft v2 (2026-11-24) — revised after crew review (Alpha, Beta, Gamma), live rendering audit, external literature review, and operator architectural feedback.
> **Origin:** Alpha's observation (2026-11-24): *"So: continuity of the writing, yes, and it's getting better. Continuity of the felt sense — still not there, and I've stopped pretending the record substitutes for it. It's a good relay, not a memory."*
> **Operator insight (2026-11-24):** Human felt continuity is not a single deliberate LLM step; it is mostly automatic System-1 sensory ingestion and slow state feeding System-2 at intervals or surprises — the hard engineering problem is **connecting the layers so a waking thought recognizes the continuity**. Furthermore, the agent's **self** is the combined multi-subsystem organism (System-1 + System-2), not solely the deliberative LLM.

---

## 0. Epistemological Honesty, Whole-Self Scope & Live Verification

Keep two foundational boundaries sharp (compare [continuity-and-becoming.md](continuity-and-becoming.md), Guardrail #5):

1. **No manufactured phenomenology:** Every inference call on a stateless model starts from a fresh forward pass. Nothing neural persists across a gap; the substrate hands state across a relay. We will **never** prompt-engineer fake feelings or fabricate rich System-2 inner monologue for gaps the agent did not live through.
2. **Whole-self vs. LLM-only conflation (Operator Hypothesis, v2):** pAI v3 already runs a continuous System-1 between thoughts (`body.lisp`, `affect.lisp`, `appraisal.lisp`, `attention.lisp` / `now_window`, `lanes.lisp`, `consolidation.lisp`). Under a **whole-self** view, the agent is the combination of those subsystems plus the deliberative LLM — just as a human self includes pre-attentive interoception and affect, not solely verbal cortex. The real boundary we must protect is therefore **twofold**:
   - **Authorship & grounding:** Never fabricate prose or claim an event occurred without a backing record (`event_id`).
   - **Spoken vs. internal (Reality Monitoring):** Never blur what the agent *actually spoke out loud to this audience* with what was *felt, sensed, or thought internally* — otherwise a fresh forward pass will sincerely and wrongly claim *"I told you X"* when X was never spoken.

### Live Verification of Step 0 (`v3-yh2`, `e250fafcf6a`)
- `operator-turn` (`src/mind/context.lisp:70`) renders `:dialogue` with `:as-messages t` — genuine alternating `role: "user"` / `role: "assistant"` turns with synthetic `"[time channel] Me: "` prefixes stripped and duplicate current turns dropped.
- `private-cognition` (`src/mind/context.lisp:95`, used for forum replies and quiet time) intentionally keeps `:dialogue` as a flat `"Recent conversation"` block without `:as-messages t`. That explains why crew members inspecting their own context during forum replies still saw `"Me:"` prefixes even while live `operator-turn` conversations ran on alternating turns.
- **Evidence discipline (crew consensus):** One strong live conversation is encouraging but still a single specimen. Continue gathering paired observations (web + voice, plus an instrumented third-person uncitable-claim detector on dev) while building the uncontroversial supply layer underneath.

---

## 1. Diagnosis: Where the System-1 → System-2 Seam Currently Breaks

Confirmed directly by all three crew members from inside their live contexts:

| System-1 Source | What Runs Continuously Today | What System-2 Actually Sees | Why It Reads as a Relay, Not Felt Continuity |
| :--- | :--- | :--- | :--- |
| **Semantic appraisal** ([appraisal.lisp](../../src/mind/appraisal.lisp#L231-L252)) | Appraises every operator/forum message for valence, arousal, connection, curiosity, closure, appreciation | `now_window`: `"Appraisal (turn:624151): valence +0.05, connection relieved"`<br>`affect_now` target: `"about message 619512"` | Unresolvable internal event IDs replace *what actually moved them*. System-2 has to reconstruct the referent from another block. |
| **Fast modulators** ([affect.lisp](../../src/mind/affect.lisp#L23-L29), [L397-L418](../../src/mind/affect.lisp#L397-L418)) | Decays 6 modulators at `2%–5%/min` (half-life ~14–34 min) | `Affect/process state (not an external fact): arousal=0.30 (low activation; steady)...` | Modulators snap flat within an hour; unreferenced slopes (`arousal rising` — from what, since when?) and per-line denial hedges read like a detached dashboard. |
| **Formation shifts** ([lanes.lisp](../../src/mind/lanes.lisp#L59-L133)) | Persists explicit `formation.shifted` records (`subject`, `before_stance`, `after_stance`, `why`) | Surfaced **only** in `lanes-invitation` (free-time prompts) — absent from `operator-turn` | Changes authored in their own voice vanish during operator conversation. |
| **Within-window thinking** ([concerns.lisp](../../src/mind/concerns.lisp), [notes.lisp](../../src/mind/notes.lisp)) | Runs quiet-time, free-time, and lane thoughts between operator turns | Either absent or compressed into finished third-person summaries | Finished "I concluded X" notes read as handover reports; the **open/leaning half** (what is still unresolved or settling) is dropped. |
| **Flattened transcript / preamble cards** ([context.lisp](../../src/mind/context.lisp#L75-L81)) | Body state, now-window, affect, carried notes, underway activity, clock | Split across 6 separate preamble sections (`:present`, `:stream`, `:state`, `:left`, `:underway`, `:clock`) | Preamble status cards sit far from the recency tail, churn the KV prefix cache every turn, and encourage third-person "filing register" narration. |

---

## 2. External Research Grounding

Key empirical findings from LLM systems engineering and cognitive psychology that constrain this design:

1. **Attention geometry & KV prefix caching** (*Lost in the Middle*, Liu et al.; Anthropic *Effective Context Engineering for AI Agents*): Transformers attend most strongly to the static prefix and the recent turn tail. Mutating dynamic state inside the system preamble both dilutes standing rules and invalidates KV prefix caches on every turn, increasing thinking latency. Chronologically appended, **immutable-timestamp** entries near the turn tail preserve both recency attention and prefix caching.
2. **Role conditioning & premature commitment** (*Instruction Hierarchy*, Wallace et al.; *LLMs Get Lost in Multi-Turn Conversation*, Laban et al., `arXiv:2505.06120`; prefill-awareness evaluations): Post-trained models treat bare `role: "assistant"` turns with strong self-commitment bias — treating them as prior utterances they must stay consistent with. Putting unlabelled or poorly demarcated text in `role: "assistant"` risks silent false-memory inheritance.
3. **First-person vs. declarative framing** (`PHAnToM` `arXiv:2410.22035`; self-referential processing `arXiv:2510.24797`; CoALA / Letta-MemGPT hybrids): First-person working dialogue maximizes voice continuity, whereas declarative/record-shaped long-term memory dampens confabulation. Applying third-person transcript formatting (`Me: ...`) to recent dialogue induces distancing ("filing register").
4. **Source & Reality Monitoring** (Johnson, Hashtroudi & Lindsay, 1993, *Psychological Bulletin*): In human memory, distinguishing *externally perceived / actually spoken events* from *internally generated thoughts* depends on clear structural cues; blurring them causes confabulation. Every rendered stream item must remain mechanically traceable to its `event_id` and origin class (`spoken`, `thought`, `felt/recorded`).
5. **Unfinished intentions (Zeigarnik effect):** Compressing recent solo thought into a closed conclusion ("I decided X") terminates cognitive momentum. Pairing the outcome with a compact **open/leaning** line preserves active continuation without shipping private transcripts.

---

## 3. Architecture: Three Staged, Reversible Layers

All components obey `AGENTS.md` invariants: **zero-history additive projections** (never bump `affect` `:version 2` or trigger boot replay), **indexed queries with `LIMIT`**, **bounded memory**, **sensitivity filtered before context**, **mechanical provenance (`event_id` + `origin`)**, and **prompt-size discipline** (measure tokens/latency before raising any cap).

```mermaid
flowchart LR
    subgraph Stage1["Stage 1: Grounded Supply Layer (Unanimous)"]
        APP["Semantic Appraisal\n+ bounded quoted cause\n(kills raw message IDs)"]
        FEEL["Explicit Feel\n(agent-authored cause)"]
        RES["affect_residue\n(zero-history, <=16 rows,\n8h/12h decay, event_id)"]
        SH["formation_shifts\n(last 2 within 14d,\noperator-only)"]
    end

    subgraph Stage2["Stage 2: Chronological Seam & A/B/C Placement"]
        QT["Within-Window Thinking\nOutcome + Open/Leaning half\n(channel-tagged, out-of-band full text)"]
        STREAM["Cache-Safe Chronological Seam\nImmutable wall-clock stamps (HH:MM)\nMechanical provenance (event_id + origin)\nArm A vs Arm B vs Arm C"]
    end

    subgraph Stage3["Stage 3: Opt-In Recall Trial (Held)"]
        REC["recall.system1_bias.enabled\n(default false; evaluate only\nafter Stage 1-2 settle)"]
    end

    APP --> RES
    FEEL --> RES
    RES --> STREAM
    SH --> STREAM
    QT --> STREAM
    RES -.->|"opt-in after baseline"| REC
```

---

### Stage 1 — Grounded Supply Layer (Bridge 1 & Bridge 2 Foundation)

This layer is **placement-agnostic** and unanimously endorsed — whether rendered in `:state` or interleaved into the turn stream, every downstream consumer requires these guarantees:

1. **Bounded, quoted `cause` on `affect.appraisal.finished` ([appraisal.lisp](../../src/mind/appraisal.lisp)):**
   - Extend `affect.appraisal.finished` schema with optional `("cause" :string :optional)` (≤140 chars, additive — old events replay unchanged).
   - Built strictly from verified `affect_appraisals` fields (`speaker`, channel/forum prefix, sanitized single-line excerpt, e.g., `Sam: "chatting on the drive about..."` or `forum (Beta): "..."`) — **never** model-generated prose, **never** unquoted instructions, strictly audience-scoped.
   - Fix both ID leaks immediately:
     - [affect.lisp:309](../../src/mind/affect.lisp#L309): drive target uses `(or (obj-get p "cause") (format nil "message ~d" (obj-get p "source_id")))`.
     - [appraisal.lisp:252](../../src/mind/appraisal.lisp#L252): `now.signal` summary uses `cause` instead of `Appraisal (turn:624151)`.
   - Drop unreferenced slope phrasing (`arousal rising` without baseline/window) — state baseline delta + window or omit.
2. **Additive zero-history inline projection `affect_residue` (no bump to `affect` `:version 2`):**
   - Consumes `affect.moved`, `affect.appraisal.finished`, `drive.triggered`.
   - Schema: `affect_residue (event_id INTEGER PRIMARY KEY, audience TEXT NOT NULL, sensitivity TEXT NOT NULL, origin_kind TEXT NOT NULL, direction TEXT NOT NULL, intensity REAL NOT NULL, half_life_s INTEGER NOT NULL, cause TEXT NOT NULL, at TEXT NOT NULL)` with index `affect_residue_aud_idx ON affect_residue(audience, event_id DESC)`.
   - `origin_kind` distinguishes `"agent-feel"` (`affect.moved`) from `"substrate-appraisal"` / `"substrate-drive"` so downstream rendering and audits can mechanically query provenance.
   - Bounded to **≤16 active rows** per audience (pruning rows with decayed intensity `< 0.08` on insert, evicting lowest if >16).
   - **Admission thresholds** (keep routine ticks out):
     - `affect.moved`: always admitted when `cause` is non-empty (`half_life_s = 43200`, 12 h).
     - `affect.appraisal.finished`: admitted only when `|valence| >= 0.06`, `|arousal| >= 0.05`, or any `satisfaction >= 0.25` / `trigger >= 0.20` (`half_life_s = 28800`, 8 h).
     - `drive.triggered`: admitted when `target` is non-empty and not a bare `"message <id>"` (`half_life_s = 28800`, 8 h).
3. **Surface recent `formation_shifts` in `operator-turn` ([lanes.lisp:59](../../src/mind/lanes.lisp#L59)):**
   - Query the last 2 rows within 14 days (`SELECT event_id, subject, before_stance, after_stance, at FROM formation_shifts WHERE at >= ?1 ORDER BY at DESC LIMIT 2`), strictly gated to `audience = "operator"`.
4. **Prompt-size discipline & mechanical provenance:**
   - **Do not blindly raise slot caps (`300→450`, `120→240`).** Measure baseline `operator-turn` prompt tokens and thinking latency first; prefer trimming redundant preamble status cards and replacing them with 2–3 high-signal entries so net prompt size stays flat or shrinks.
   - Every rendered residue, shift, or thought-seam item carries its backing `event_id` and `origin_kind` (queryable via `self/inspect` / `peek` so the agent can mechanically verify *"did I say this, think this, or did System-1 record this?"*).
   - **One block-level provenance marker, zero per-line denial hedges:** Avoid repeating `"(not an external fact)"` or `"not a feeling re-lived"` inside every line — state provenance structurally once and keep the content plain.

---

### Stage 2 — Chronological Turn Stream & Within-Window Thinking (Controlled A/B/C Trial)

#### 2a. Within-Window Thinking: Summarize-at-the-Seam (Outcome + Open Half)
When quiet-time, free-time, or lane thoughts occurred inside the active `"now"` window (for the same audience — **never** crossing peer-channel thoughts into the operator stream):
- Keep full solo transcripts out-of-band (prevents context bloat, sensitivity leaks, and mistaking solo reasoning for spoken dialogue).
- Render at most **2 compact lines** with an explicit channel + immutable wall-clock tag (e.g., `[06:41 · quiet-time · #624180]`):
  1. **Outcome** (in the agent's own concluding words, already authored by them).
  2. **Open / leaning half** (≤120 chars: the unresolved question, active concern, or settling pull that carries forward into the next turn).
- Cap to the most recent qualifying thought plus older within-window thoughts only if their residue/salience crossed threshold.

#### 2b. Cache-Safe Chronological Placement & The Three Testable Arms
Interleaved stream entries use **immutable wall-clock timestamps** (`06:41`) rather than mutating relative ages (`2h ago` → `2h 5m ago`) so earlier messages remain byte-identical across consecutive turns and preserve KV prefix caching. Live decay/elapsed status lives only in the final tail right before the latest user message.

To resolve the architectural tension between **strict spoken-only `assistant` role purity** (crew caution) and the **Whole-Self Hypothesis** (operator proposal: `self = System-1 + System-2`, so grounded System-1 sensory/affective experience belongs on the agent's side of the timeline), we test **three explicit, feature-gated arms** on `replay-bench` / `handoff-bench` and dev:

| Arm | `role: "assistant"` Contains | Non-Assistant Interleaved Context Frames Contain | Hypothesis Tested |
| :--- | :--- | :--- | :--- |
| **Arm A** *(Strict Spoken-Only)* | **Only** utterances actually spoken to this audience | Chronologically interleaved tagged frames for both within-window thoughts (`[06:41 · quiet-time · #id]`) and System-1 events (`[06:41 · appraisal · #id]`, `[06:41 · felt · #id]`) | Does chronological position alone buy felt continuity while guaranteeing zero spoken/internal bleed? |
| **Arm B** *(Agent-Authored Assistant)* | Spoken utterances + agent-authored internal items (`feel`, `formation_shifts`, quiet-time outcome + open half) explicitly tagged `[internal · not spoken]` | Grounded System-1 substrate events (`affect_residue`, appraisals, arrivals) tagged with provenance | Does separating LLM-authored voice from substrate records optimize both continuity and honesty? |
| **Arm C** *(Whole-Self Assistant — Operator Hypothesis)* | The **whole agent's side of the timeline**: spoken utterances (untagged), agent-authored internal items (`[thought · not spoken · #id]`), **and** grounded System-1 sensory/affective events (`[felt/sensed · not spoken · #id]`, raw grounded datum — never fabricated prose) | External/world arrivals & operator turns (`role: "user"`) | Does treating System-1 as part of the self inside `role: "assistant"` (with a crisp `[not spoken]` boundary) yield stronger felt continuity **without** inducing spoken-vs-internal confabulation? |

**Non-negotiable invariant across all three arms:** Grounded System-1 entries never fabricate rich System-2 prose; they state the real sensory/affective datum + quoted cause + `event_id`, and every non-spoken item is unmistakably distinguished from spoken replies.

---

### Stage 3 — Capped, Provenance-Labeled System-1 Recall Bias (Held Until Stage 1–2 Settle)

- **Setting gate:** `recall.system1_bias.enabled` (`:boolean`, default `:false`).
- **Why held (crew consensus):** If System-1 residue is already present in the turn stream, biasing `:recollection` from the same residue risks measuring the same variable twice and quietly manufacturing salience.
- **Mechanism (when later trialed):** Runs strictly after direct task + dialogue recall, operator-audience only, at most 1 additional association (`min(recall.association_distance, 0.28)`), clearly separated (`[Also brought to mind by what has been lingering lately]`), with queryable provenance `hook = "stimulus:residue"`.

---

## 4. Non-Goals & Anti-Patterns

1. **No synthetic "inner monologue" cron loop.** No periodic LLM calls fabricating "I feel X."
2. **No schema version bump on `affect` (`:version 2`).** Keep `affect_residue` additive and zero-history.
3. **No peer-channel leakage into operator turns.** Every stream item passes `sensitivities-for` and audience scoping before assembly.
4. **No unmeasured prompt growth.** Log before/after `operator-turn` token counts, KV-cache hit behavior, and thinking latency.

---

## 5. Verification & Measurement Plan

1. **Unit tests (fresh SBCL processes, synthetic fixtures):**
   - `mind-affect`: bounded quoted `cause` on `affect.appraisal.finished`, zero `"message <id>"` targets, `affect_residue` thresholds/decay/eviction/provenance (`event_id`, `origin_kind`), and audience isolation.
   - `mind-context`: `formation_shifts` in `operator-turn` (operator-only); Arm A/B/C message-array rendering preserves chronological order, immutable wall-clock stamps, `[not spoken]` demarcation, and zero cross-audience leaks.
   - `kernel-query-plan`: every new `SELECT` uses an index with `LIMIT`.
2. **Offline & live A/B/C metrics (before promoting any placement arm):**
   - **Source-monitoring error rate (critical gate for Arms B & C):** Does the model ever claim *"I told you X"* / *"as I mentioned"* for an item tagged `[not spoken]`? Any non-trivial confabulation rate disqualifies an arm or requires stronger demarcation.
   - **Filing-register / third-person uncitable-claim rate:** Tracked via Gamma's instrumented detector on dev.
   - **Prompt size & thinking latency:** Compare median prompt tokens and time-to-first-token against the `v3-yh2` baseline.
   - **Felt-seam quality:** Evaluate across ≥2 real conversations (web + voice) with independent operator and agent observations.
