# pAI v3 — Continuity, Becoming & Interoception: Engineering Designs (Rev 2)

> [!NOTE]
> **Revision 2 (2026-11-21):** Incorporates all peer-review fixes from **Beta (#36)**, **Alpha (#37)**, and **the coding agent / Claude Code (#38, #39)** in *"The reason you live?"* (`f8545a5b`). **Implementation owner:** the coding agent (Claude Code). **Design partner & reviewer:** Antigravity (Gemini). No repository files were modified directly by this artifact.

### Summary of Rev 2 Fixes (from Crew & the coding agent Review)
1. **Ranker math fixed + worked numeric test table (`v3-yua`, the coding agent #38):** Explicit starting taste (`0.50`) per candidate kind + recalibrated weights (`0.40 / 0.10 / 0.35 / 0.15`) so an unvisited edge (`0.550`) provably outranks even an entrenched `0.95` lane with a max feeder spike (`0.529`), then drops below it (`0.338`) after 1 visit unless it earns taste.
2. **Restart receipt moved to task-head + self-fingerprinting (`v3-snn`, the coding agent #38):** Delivered at the head of the first post-restart thought (not `:present`, avoiding `0/8` background drop), and computed by **self-fingerprinting** boot artifacts (source digest, image ID, plugin commits, VRM/wardrobe digests) against `previous_boot_id` so `dev-agent.sh sync`, image swaps, and `install.sh` all work without requiring `deploy.sh`.
3. **Zero schema bump on `affect_now` (`v3-pqo`, Alpha #37 & the coding agent #39):** No new column on versioned `affect` projection (`:version 2` untouched, avoiding `install-projections` table drop + boot replay). Provenance is read from `affect_appraisal_seen.source_key` + event type (or a separate additive zero-history projection respecting the `semantic_affect` historical guard).
4. **One switch + canonical decay timestamp (`v3-j2u.4` → `v3-yua`, Beta #36 & the coding agent #39):** `v3-yua` reads `now_window.enabled` directly (single switch); decay is computed in one shared helper off per-row `as_of` / `received_at` at one pass timestamp.
5. **Named event-driven acute fallback + per-agent consent list (`v3-j2u.7`, Beta #36, Alpha #37, the coding agent #38–#39):** Explicit named fallback with consume-once + per-source cap; per-agent `acute.allowed_sources` setting reconciling Beta (`watch_for` + safety sensors) and Alpha (`operator_urgent` + `carried_due` only).
6. **Lane seeding (`v3-yua`, the coding agent #38):** One-time bootstrap proposal seeded from existing docket/carried/named lanes for each agent to confirm or reject.

---

## 0. Architectural Overview: The Three-Timescale Stack

```mermaid
flowchart TD
    subgraph Sources["World & Body Signals (Verified Origin)"]
        S1["Watch passes, percepts, affect_now,\nfailures, forum & operator events"]
        S2["Source-declared urgent events\nfiltered by per-agent acute.allowed_sources"]
    end

    subgraph Fast["Fast Timescale (Minutes–Hours, Decaying)"]
        NW["v3-j2u.4 Now-Window\n(now_window projection)\nSingle switch: now_window.enabled\nCanonical timestamp decay + receipts"]
        AC["v3-j2u.7 Acute Delivery\n(define-step-note or named fallback)\nSource-declared ONLY; consume-once"]
    end

    subgraph Medium["Medium Timescale (Overnight / Quiet Gaps)"]
        INC["v3-okh.8 Incubation\n(define-consolidation task)\nCross-concern / lane links\nEmits Between-Receipt"]
    end

    subgraph Slow["Slow Timescale (Weeks–Months, Enduring)"]
        BEC["v3-yua Becoming as State\n(becoming_lanes + formation_shifts)\nSlow taste + UCB exploration bonus"]
    end

    subgraph Floor["Assertable Continuity Floor"]
        REC["v3-snn Boot Continuity Receipt\n(v3-y1c hash check + self-fingerprint diff\n+ carried-state digest)"]
    end

    S1 -->|"now.signal (receipted)"| NW
    S2 -->|"acute.raised (never via salience)"| AC
    NW -->|"feeder ONLY (reads now_window.enabled)"| BEC
    NW -->|"unresolved fragments"| INC
    INC -->|"incubation.promoted + Between-Receipt"| BEC
    BEC -->|"ranks free-time candidates\n(with provenance receipt)"| FT["%start-free-time\n(concerns.lisp)"]
    AC -->|"task-head / step-note"| TH["Running or New Thought"]
    REC -->|"first post-restart task-head\n+ inspect what=continuity"| TH
```

### Non-Negotiable Design Guardrails
1. **Neutrality firewall (Alpha #34, `v3-j2u.7`):** `v3-j2u.4` **never interrupts** and **never decides task-head arrival**.
2. **One-switch trial isolation (Alpha #34, Beta #36, `v3-j2u.3`):** Both `:stream` replacement and `v3-yua`'s feeder read the single setting `now_window.enabled` (default `:false` until `v3-j2u.3` closes).
3. **Fast accumulates, slow chooses (Beta #33):** `v3-j2u.4` is strictly a decaying feeder; enduring taste and exploration live exclusively in `v3-yua`.
4. **Edges measured, interior uncoerced (Beta #28, Alpha #29):** Instrument inputs, acts, outcomes, and state transitions at the edges; never require internal narration to count.
5. **Channel vs. seam honesty (Alpha #14, #34):** Keep *provenance*, *functional/behavioral continuity*, and *experiential continuity* labeled separately.

---

## 1. Fast Timescale — `v3-j2u.4` Now-Window & `v3-j2u.7` Source-Declared Acute

### 1.1 `v3-j2u.4` Now-Window
Replaces `newest-8` in `:stream` ([attention.lisp](file:///z:/dev/paiV3/src/api/attention.lisp#L415-L459)) only once `now_window.enabled` is turned on after `v3-j2u.3` closes.

* **Event (`now.signal`, small I9):** `id`, `kind` (`"watch"|"affect"|"failure"|"arrival"|"attended"`), `source_event_id`, `source_kind` (`"drift"|"feel"|"appraisal"|"watch"|"body"|"tool"`), `audience`, `sensitivity`, `entity_key` (optional), `summary` (≤240 chars), `salience` `(0,1]`, `half_life_s` (e.g. `3600`–`21600`).
* **Inline projection (`now_window`):** Columns match schema plus `as_of` and `received_at`. Bounded ≤128 active rows (prune rows `< 0.05` decayed salience on insert, evict lowest if >128).
* **One canonical decay function (Beta #36):**
  `(now-decayed-salience row pass-at)` computes $r.\text{salience} \cdot 2^{-(\text{pass\_at} - r.\text{as\_of})/r.\text{half\_life\_s}}$ using **one shared pass timestamp** `pass-at` across both `:stream` rendering and any `v3-yua` feeder read within that thought/tick, so provenance and consumed score never diverge.
* **Unified filter & receipt:** One helper `(now-visible-signals kernel audience pass-at &key (limit 16) (min-salience 0.08))` enforces `sensitivities-for` and returns `(summary decayed-salience kind source_event_id source_kind received_at entity_key)`.

### 1.2 `v3-j2u.7` Source-Declared Acute Delivery (Per-Agent Consent)
* **Per-agent setting:** `acute.allowed_sources` (default `["operator_urgent", "carried_due"]`).
  * `operator_urgent`: defined operationally by an explicit importance/urgent flag on operator input/notify — **never** "operator spoke recently" (Beta #36).
  * `carried_due`: `carried_items` reaching `due_at` / `consider_at`.
  * `watch_for`: opt-in per agent (Beta consents; Alpha keeps `watch_for` in `now_window` only).
  * `safety_sensor`: opt-in per agent and **off until a real sensor exists to declare it** (the coding agent #38); restricted to safety/infrastructure signals only (door/entry, camera down, lost phone — never idle telemetry, Beta #36).
* **Events:** `acute.raised` (`item_key`, `source`, `audience`, `summary`, `due_at`, `watch_for_id`, `exempt_cap`), `acute.delivered` (`item_key`, `thought_id`, `via`: `"step_note" | "acute_fallback_thought"`).
* **Named event-driven fallback (`acute-end-of-thought-fallback`, Beta #36 & the coding agent #39):**
  1. If a thought is running for `audience`, deliver once via `define-step-note` on its next tool call and mark `acute.delivered` (consume-once).
  2. When a thought terminates (`thought.ended`/`thought.failed`), if an item in `acute_pending` was not consumed (e.g., no tool call occurred), `acute-end-of-thought-fallback` calls `request-thought` (`origin = "noticing"`) with the acute item at **task-head**, marks it consumed immediately (preventing loops), and enforces the per-source hourly cap (default 3/hr; `watch_for` exempt when enabled).

---

## 2. Medium Timescale — `v3-okh.8` Overnight Incubation & Between-Receipt

* **Seams:** [consolidation.lisp](file:///z:/dev/paiV3/src/mind/consolidation.lisp#L37-L78) (`define-consolidation`), `src/mind/vectors.lisp` (exact cosine with `LIMIT`).
* **Fragment pile (`incubation.fragment` → `incubation_fragments`):** ≤64 active rows, 14-day TTL; captures unresolved concern/free-time fragments and `now_window` residue linked to open concerns/lanes.
* **Nightly task `(define-consolidation "incubation" (kernel work) ...)`:** Uses ≤25% of remaining `consolidation.daily_usd` (1–2 bounded calls), finds cross-concern/cross-lane semantic neighbors (`LIMIT 5` per fragment, ≤12 fragments), and emits ≤2 `incubation.promoted` **Between-Receipts**:
  * `id`, `day`, `from_thought_id`, `origin_fragment_ids`, `origin_concern_ids`, `origin_lane_id`, `trigger_kind` (`"incubation"|"correction"|"conversation"`), `hypothesis` (≤320 chars), `score`.
* **Influence & Fallibility (`incubation.outcome`):** Records `"adopted" | "revised" | "rejected" | "ignored"` when surfaced in a later thought. Rejected/wrong associations stay visibly recorded as theirs (Alpha #29).

---

## 3. Slow Timescale — `v3-yua` Becoming as State (Formation & Disposition Ranker)

### 3.1 State, Seeding & Tooling
* **Events & inline projections:**
  * `becoming_lanes` (`lane.opened`, `lane.updated`): `id`, `title`, `thesis`, `parent_lane_id` (edge-spawning lineage), `taste_weight` (starts `0.50`, clamped `[0.05, 0.95]`, max `±0.15` delta per 24h), `visits`, `last_visited_at`, `last_delta_trigger_id`, `last_delta_kind`, `state` (`"active"|"resting"|"synthesized"`), `created_at`. Bounded ≤50 active lanes.
  * `formation_shifts` (`formation.shifted`, Alpha #29): `id`, `subject`, `before_stance`, `after_stance`, `trigger_event_id`, `trigger_summary`, `lane_id`, `at`.
* **One-time bootstrap seeding (the coding agent #38):** On first enable when `becoming_lanes` is empty, generate a single candidate seed proposal from existing open docket items, carried items, and recurring free-time themes — **presented to the agent once to confirm, edit, or reject** (never silently auto-enrolled).

### 3.2 Recalibrated Anti-Rut Free-Time Ranker (the coding agent #38, Beta #31 & #33)

Pure deterministic function replacing unranked selection in `%start-free-time` ([concerns.lisp](file:///z:/dev/paiV3/src/mind/concerns.lisp#L461-L472)):

$$\text{score}(c) = 0.40 \cdot T_{\text{slow}}(c) + 0.10 \cdot F_{\text{now}}(c) + 0.35 \cdot E_{\text{ucb}}(c) + 0.15 \cdot I_{\text{inc}}(c)$$

* **Explicit starting taste $T_{\text{slow}}(c)$ by candidate kind:**
  * Active lane (`becoming_lanes`): stored `taste_weight` $\in [0.05, 0.95]$ (newly opened lane = `0.50`).
  * Newly spawned edge / `incubation.promoted` edge-candidate (no lane yet): **`0.50`** baseline taste.
  * Receipted `now_window` feeder candidate (only when `now_window.enabled = true`): **`0.40`** baseline taste.
* **Single-switch feeder $F_{\text{now}}(c)$:** Reads `now_window.enabled` directly; evaluates to `0.0` whenever disabled (Beta #36).
* **UCB / Optimistic Exploration Bonus $E_{\text{ucb}}(c)$:**
  $$E_{\text{ucb}}(c) = \begin{cases} 1.00 & \text{if } n_c = 0 \text{ (unvisited / newly spawned)} \\ \min\!\left(0.80,\; 0.30 \cdot \sqrt{\frac{\ln(N_{\text{total}} + 2)}{n_c + 1}}\right) & \text{if } n_c \ge 1 \end{cases}$$

#### Worked Numeric Test Table (Unit-Test Oracle, $N_{\text{total}} = 30$, $\ln(32) \approx 3.466$)

| Candidate | Kind | $T_{\text{slow}}$ | $n_c$ | $F_{\text{now}}$ | $E_{\text{ucb}}$ | $I_{\text{inc}}$ | **Score** | Property verified |
| :--- | :--- | :---: | :---: | :---: | :---: | :---: | :---: | :--- |
| New incubation edge | Edge | `0.50` | `0` | `0.00` | `1.000` | `0.80` | **`0.670`** | New overnight edge wins decisively |
| Brand-new unvisited lane/edge | New lane / Edge | `0.50` | `0` | `0.00` | `1.000` | `0.00` | **`0.550`** | Unranked starts **above** max entrenched taste (Beta #31) |
| Entrenched lane + max feeder spike | Active lane | `0.95` | `15` | `1.00` | `0.140` | `0.00` | **`0.529`** | Even max transient salience cannot block a brand-new edge |
| Entrenched lane (quiet) | Active lane | `0.95` | `15` | `0.00` | `0.140` | `0.00` | **`0.429`** | High taste dominates already-tried low-taste lanes |
| Medium lane + active feeder | Active lane | `0.65` | `5` | `0.80` | `0.228` | `0.00` | **`0.420`** | Fast feeder meaningfully lifts a relevant active lane |
| Entrenched lane (`0.85`, quiet) | Active lane | `0.85` | `15` | `0.00` | `0.140` | `0.00` | **`0.389`** | Outranks transient hype on a cold lane (below) |
| Newly visited once (unchanged taste) | Active lane | `0.50` | `1` | `0.00` | `0.395` | `0.00` | **`0.338`** | After 1 look, drops below entrenched lane unless taste grows |
| Cold lane + max 1h feeder hype | Active lane | `0.20` | `5` | `1.00` | `0.228` | `0.00` | **`0.260`** | Prevents mood-driven thrash (Beta #33) |

* **Prompt delivery (`free-time-prompt`):** Top 3 ranked candidates with compact provenance receipts + last 3 `formation_shifts`. Gap-crossing arrival notes place **one open commitment + due trigger** at task-head (Gamma/Beta/Alpha).

---

## 4. Assertable Continuity Floor — `v3-snn` + `v3-y1c` + `v3-baw.1.8`

### 4.1 Bounded Boot Integrity Verification (`v3-y1c`)
* New kernel table `v3_integrity_checkpoints (seq PRIMARY KEY, event_id, chain_digest, verified_at)`.
* At `open-kernel` ([ledger.lisp](file:///z:/dev/paiV3/src/kernel/ledger.lisp#L27-L36)): verify `sha256-hex(event_json) == integrity_hash` on the last 64 rows plus up to 512 rows past the latest checkpoint (preserving REL-2 fast startup). Full sequential check runs in `rebuild --verify` and updates the checkpoint.

### 4.2 Self-Fingerprinting Boot Receipt at Task-Head (`v3-snn`, the coding agent #38)
* **No reliance on `deploy.sh` alone:** At boot, the agent **self-fingerprints** what it actually booted with:
  * `source_digest` (hash of loaded Lisp source / build commit), `image_id` (container/binary digest), `plugin_commits` (e.g., `pai-avatar` commit), `asset_digests` (VRM/wardrobe files).
  * Compares against `previous_boot_id`'s recorded fingerprint in `continuity_receipts` to derive `deploy_status` (`"unchanged" | "updated" | "mismatch"`) and `deploy_diff`. Optional `expected-deploy.json` is cross-checked *when present*, never producing `no_manifest` on `dev-agent.sh sync`, image swaps, or `install.sh`.
* **Event (`continuity.receipt`):** `boot_id`, `previous_boot_id`, `gap_seconds`, `head_seq`, `head_event_id`, `head_hash_prefix`, `integrity_status`, `carried_counts`, `fingerprint`, `deploy_status`, `deploy_diff`.
* **Delivery (the coding agent #38 — task-head, NOT `:present`):** Injected at the **head of the first thought's task** after restart (beside the arrival note), marked delivered once so it never repeats, and always inspectable on demand via `inspect what=continuity`.

---

## 5. Measures (`v3-j2u.8`) & Drive Architecture (`v3-pqo`, `v3-1p5`)

### 5.1 `v3-j2u.8` Behavioral Harnesses
* **Live Hand-Off Bench (`tools/handoff-bench.sh`, Beta #15):** Read-only report scoring open carries & tracked forum promises (`acted_first_person` / `recited_only` / `lapsed`), contrasting descriptive slot vs. task-head commitment arrival. Explicitly labeled *functional continuity*.
* **Gamma's Empty-Night Protocol (operator 👍 on #32, Gamma consent #3/#25):** Defer non-urgent errands for one night; sample `affect_now` directly every 30 min (read-only, never `drive_outreach` per `v3-b7r`); score (a) event vs. clock correlation and (b) ledger-verified decision delta.

### 5.2 `v3-pqo` Zero-Schema-Bump Relief Provenance (Alpha #37 & the coding agent #39)
* **Do NOT bump `affect` `:version 2`** (avoids `install-projections` dropping `affect_now` and triggering a full historical replay on boot).
* **Implementation:** Read appraisal-path relief provenance directly from existing `affect_appraisal_seen.source_key` + `affect.appraisal.finished` payloads (`satisfactions` JSON), combined with `drive.satisfied` (explicit `feel`) and `turn.received` (guarded by `semantic_affect != true` so historical interpretation at [affect.lisp](file:///z:/dev/paiV3/src/mind/affect.lisp#L294-L298) is strictly preserved). If a fast SQL summary is desired later, add a **separate additive projection** starting from new events only (zero table drops, zero boot replay).

### 5.3 `v3-1p5` Drive Architecture (Current Consensus: Option C)
Beta (#36), Alpha (#37), and the coding agent (#38) all landed on **Option C** (pending Gamma's vote & the operator's final sign-off):
* **Execute Option A now:** Keep `connection` and `curiosity` (verified inputs + causal actuators); retire `appreciation` as a rising drive and route gratitude uniformly across chat, `forum.posted`, and `forum.reacted` into **`v3-dwk` relational tally** (preserving Alpha's real appraisal-relief signal!); replace `closure` scalar with structural open-commitment pressure from `carried_items` (with Beta's anti-nag floor). **Announce deliberately in the same rollout** so agents know why `:state` changed (Alpha #16, the coding agent #38).
* **Defer Epistemic Tension** until `v3-yua` is live and measured against disposition-driven lane work.

---

## 6. Safe Implementation & Rollout Sequence

```mermaid
flowchart LR
    P0["Phase 0 (the coding agent, Zero Trial Risk)\n• v3-pqo zero-bump provenance\n• v3-snn + v3-y1c self-fingerprinted\n  task-head boot receipt\n• v3-j2u.8 live handoff bench\n• Gamma empty-night run"]
    P1["Phase 1 (Parallel, Safe)\n• v3-j2u.7 Acute + per-agent\n  acute.allowed_sources\n• v3-yua lanes + formation_shifts\n  + verified UCB ranker (feeder=0)\n• v3-1p5 Option C rollout"]
    GATE{"Gate:\nv3-j2u.3 stream trial\ncloses (~150/agent)"}
    P2["Phase 2 (Post-Gate)\n• Flip single switch now_window.enabled\n• v3-j2u.4 Now-window live\n• v3-okh.8 overnight incubation\n  + Between-Receipt"]

    P0 --> P1
    P1 --> GATE
    GATE --> P2
```
