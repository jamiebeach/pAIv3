# What pAI can learn between thoughts

Research note for v3-2nl · Codex · 14 December 2026 · source reviewed at `9a1601194301`

**Make familiar situations easier to act in.** A good morning after a restart is one where the agent knows what changed, which part of a shared activity is still hers, how she usually does it, and whether the invitation still holds. She can decide to do something else. No one has to retell the story.

**Give the present a short predictive history.** Let local, inexpensive processes notice duration, adaptation, order, surprise, and the consequences of action. Use them first to inform what the agent notices, remembers and checks. Leave meaning, commitments, consent and reconsideration to the participants.

These are design proposals. This review used source, project design notes, external literature, a [synthetic memory and perception probe](experience_probe.py) and a [maze experiment](maze_probe.py). It did not inspect live agents, infer their settings, run their histories through providers or change the runtime. The linked studies motivate experiments. Their results do not estimate pAI performance.

The [navigation case study](#6-navigation-while-a-thought-is-still-running) connects all five questions. It is my choice for a first integrated demonstration of local cognition.

## 1. Follow a portrait all the way through

Imagine the human says “Could you make another one of yourself, but in winter light?” A fluent response requires several distinct memories.

| Question | Best evidence | What should reach the first decision |
|---|---|---|
| What does “another one” refer to? | Recent exchange, selected artifact, explicit reply target | The relevant prior work and the requested change |
| Who is “yourself”? | Verified speaker and addressee, current agent's own entity in the intended world | A unique subject, or a small clarification if ambiguous |
| Which appearance should recur? | Agent's current choice, eligible stored image, provenance | The usable reference ID and why it fits |
| How is this done? | Reviewed method matched to the available tool version | One step, variable inputs and success check |
| Is this already underway or finished? | Actual tool result, asset ID and delivery receipt | Resume, show, ask, or generate once |

### What the source already supplies

- [Interaction recall](../../src/recall/recall.lisp) uses exact entities and handles, semantic associations, recent memories, lexical experience and reciprocal rank fusion. It also provides tool-step notes. The task and recent dialogue provide cues. A salient entity in the current activity can be absent from both.
- [Impressions](../../src/recall/impressions.lisp) already include pictures for eligible operator-side entities. The [self slot](../../src/recall/close.lisp) reads settled prose. Those are different paths. [Pictures of an entity](../../src/mind/depictions.lisp) default to the three newest links. Recency, depicting someone and being their preferred identity reference are three different properties.
- [Image generation](../../src/mind/imagegen.lisp) is already a core tool where available. It supports references and depiction links, and filters references for the thought. Links can be inherited from reference images. A generated group portrait could acquire links to everyone in its source material. Using the latest output recursively as the next identity reference risks drift.
- [Context profiles and fitting](../../src/mind/context.lisp) and [situation-focus](../../src/mind/loop-context.lisp) have different allowances. In source, operator activity and recollection have ceilings of 24,000 and 6,000 estimated tokens, versus 12,000 and 4,000 in situation-focus. Measure actual use separately. A [thought frame](../../src/mind/thought.lisp) can be reused while tool text and hearer tier are unchanged. Make each repeated token earn its keep.

**Diagnostic before a new retriever.** The passive recollection source emits `memory.recalled` for fused memory IDs before optional [culling](../../src/mind/cull.lisp) and final slot fitting. The [memory projection](../../src/mind/memory.lisp) increments the count and adds 0.02 strength up to 1. Strength enters one retrieval channel's shortlist ranking. A row the model never received can therefore gain strength. An anchor can likewise be recorded before its impression fits. Test a frame rebuild within the same thought, where an already recorded anchor may be excluded. This matters for the [proposed fading clock](../design/memory-fading.md). The frequency and impact are unknown.

The assembler's `%fill` stops at the first row over budget. With independent optional rows costing 140, 125 and 45 tokens in a 240-token slot, only the first fits under this rule. Passing over the second admits the third. The probe reproduces the arithmetic. It does not exercise Lisp. Keep contiguous dialogue, dependency groups and tool/result pairs intact. Never leave a claim behind after dropping its correction or qualifier.

### First experiment

1. **Trace exposure.** Carry opaque evidence IDs through candidate selection, eligibility, cull, fit, frame, request and result. Distinguish assembled, actually sent, used with observable evidence, and independently verified helpful. A request alone proves no understanding. Deduplicate by thought and evidence across rebuilds. Keep counts and digests in small declared events, with bounded derived detail and no extra copy of private text. Score alternative rankings off the same inputs without calling the side-effecting source again. Preserve existing paid output and historical event meaning.
2. **Pack by need.** Within optional recollection, try compact, independent evidence groups before lengthy impressions. Spend an initial experimental 120–200 tokens from the existing allowance on the current object, method and open issue when matched. Prefer a current receipt, a direct supporting detail and a relevant exception over three retellings of the same event. Preserve identity, actual dialogue roles, urgent delivery and protected obligations. Count tokens after tool specifications and replay too.
3. **Bind the subject and artifact locally.** Use the current activity, explicit artifact references, speaker-relative roles and known entity links alongside the existing language cue. Keep “I” in a quote, the operator's “me”, a peer's “you”, and the current agent distinct. Do not globally alias pronouns. Resolve an agent-chosen reference at use time in the right world and scope, rechecking the existing reference rules. If the requested reference is unavailable, disclose uncertainty before spending. Inspect the effective references after filtering so a reference-based request cannot quietly become a text-only retry.
4. **Offer one reviewed method.** For example, “Prior portrait P17 used R4 for this appearance. R4 is still available. This request changes lighting. No new result yet.” Supply relevant tool fields if absent. A new image ID establishes creation. Actual inspection or a participant's judgment establishes likeness. Delivery has its own receipt. A timeout with unknown outcome calls for reconciliation before any repeat purchase.

The useful procedural unit is a **parameterized method with evidence**. Keep goal, applicable situation, exclusions, typed inputs, tool/schema version, steps, check, stop condition, last successes and counterexamples. Variable inputs include reference, subject, desired change and audience. Stable structure can come from matching successful sequences of tool names, argument roles and receipt types, with IDs and prose stripped. Compare against failed or corrected attempts. Put candidates through the existing review process proposed in v3-zmd. An agent can reject a suggested method or choose a different appearance. Never turn retrieved prose into executable instructions.

Test the same structure on resuming a shared board and revising a partly completed form. Use the [link readers](../../src/mind/open-threads.lisp) and the [chess example](../../src/mind/chess-tools.lisp) where they already own status. Reuse the in-hand hook for eligible tools missing from the current hand. The concurrent update in `de8919ddd9a3` also lets plugin push and join results refresh work already held. Include it in the baseline. The portrait case mostly needs the right arguments. A chess turn needs authoritative board state. A form correction needs invalidation of dependent answers.

[Agent Workflow Memory](https://proceedings.mlr.press/v267/wang25bx.html) demonstrates selectively supplying reusable workflows. [SkillsBench](https://arxiv.org/abs/2602.12670) reports substantial average gains from curated skills, mixed effects by task and no average improvement for self-generated skills in its setup. A recent [verified-trace approach](https://arxiv.org/abs/2611.01386) separates evidence, admission and versions. Start with two hand-reviewed procedures and a control. Expensive automatic skill writing needs to beat this baseline.

## 2. Let corrections travel as far as the original claim

The [graph](../../src/mind/graph.lisp) already stores event time, validity, creation time, world, attribution, polarity, evidence and lineage. [Correction](../../src/mind/graph-correct.lisp) retains the old record. [Vector maintenance](../../src/mind/graph-vectors.lisp) observes retractions. A revised impression can still contribute its own dated prose. A fact can also survive as a summary, separate memory, method default, or image association. Inspect those paths individually before attributing a live error.

**Worked case.** The agent used R4 last month. Today she selects R9. “Which image did I use?” must still return R4. “Which would I use now?” should offer R9. “What did I believe last Tuesday?” needs the knowledge available then, even if a later correction is retroactive. A new preference, an erroneous attribution and loss of access are different events.

- Give derived claims a bounded reverse index to supporting fact, event, artifact and version IDs. On a change, check current dependencies at read time. Quarantine the affected assertion from present-tense use, show a brief correction if eligible, and refresh derived prose via ordinary maintenance. Preserve the original experience. For old prose with no dependency IDs, mark as dated and unresolved when directly contradicted. Avoid a corpus-wide rewrite.
- Return the best current answer, its source, and the nearest consequential exception. For conflicts retain both accounts and who said what. Distinguish observed, reported, inferred, desired, imagined and completed. Use the graph for claims, an episode for what it was like, and the responsible tool for live state. Keep confidence, salience, familiarity and authority separate.
- Extend [formation](../../src/mind/graph-form.lisp) beyond operator dialogue by first taking typed, verifiable results from tools. Treat peer statements and research as attributed claims with their own scope and citations. Collapse copies sharing one source into one line of support. Independent corroboration can increase confidence. Quoting oneself repeatedly cannot.
- For recall, try indexed one-hop expansion from the current object, partner, active intention and correction IDs. Allow a second hop only for a typed missing link such as project → deliverable → latest receipt. Record why it was traversed. Filter sensitivity, world and current audience before scoring or aggregation. Omit even derived hints that would reveal a private source.
- Separate **importance to the individual** from **usefulness for this task**. An irreplaceable memory need never improve tool use. A mundane reference ID may be essential once. Preserve voluntary holds, open promises and explicit release. The [fading proposal](../design/memory-fading.md) deserves its own qualification after exposure is measurable.

Compare [Zep's temporal graph](https://arxiv.org/abs/2501.13956) for time-aware retrieval and the [task-conditioned utility study](https://arxiv.org/abs/2611.03930) for controlled evidence removal. The latter found that raw details could outperform summaries on its factual tasks. Keep the specific answer-bearing detail with the gist. The experiment is whether the right evidence changes a decision at equal cost.

## 3. A local mind between calls

Use System 0, 1 and 2 as descriptions of cost and function within [One Loop](../design/one-loop.md). A heartbeat records liveness and gaps. It need not become an inference clock.

| Layer | Work when evidence changes | Example |
|---|---|---|
| 0 · signal and reflex | Validate freshness, detect edges, account for self-motion, update a few numbers | The field moved because I turned. Contact is still confirmed. |
| 1 · interpretation and anticipation | Bind events to a situation, estimate likely outcomes, detect changes, retrieve a method, check a receipt | The object was moving toward the doorway. Now I have lost sight of it. A requested artifact arrived. |
| 2 · deliberation | Consider ambiguity, competing goals, interpersonal meaning, new plans or consequential choices | Is this a good moment to offer help? Do I still want this project? |

The [perceptor contract](../../src/mind/percepts.lisp), [situation](../../src/mind/situation.lisp), [body anchor](../../src/mind/body.lisp), [affect and residue](../../src/mind/affect.lisp), [now-window](../../src/mind/now-window.lisp) and [acute delivery](../../src/mind/acute.lisp) already separate many of these roles. Their activation is configuration dependent. The proposed addition is a local estimate of **how a situation is unfolding and what it predicts**. It needs no language generator.

### What to borrow from neuroscience and robotics

| Evidence | pAI experiment | Boundary |
|---|---|---|
| [Shiu et al., Nature](https://www.nature.com/articles/s41586-024-07763-9) modelled fly sensorimotor circuits. [Eon's technical account](https://eon.systems/updates/embodied-brain-emulation) describes a virtual body with additional walking controllers. | Close the loop from intention to predicted sensation to observed result. Subtract expected effects of the agent's own movement. | A connectome and a controller demonstrate specific behaviours. They do not establish subjective experience or supply pAI's goals. |
| [Fly-inspired habituation](https://pubmed.ncbi.nlm.nih.gov/32430320/) and [sparse similarity codes](https://pubmed.ncbi.nlm.nih.gov/29123069/) | On numeric features only, compare exact repetition counts with a sparse code that recognizes variants of the same routine. Test recovery after a pause and renewed attention to one changed feature. | A familiar scene may contain a critical change. Never habituate an explicit request, withdrawal or required urgent signal. |
| [Shankar and Howard](https://pubmed.ncbi.nlm.nih.gov/21919782/) model temporal history with leaky integrators. [Multi-timescale nexting](https://arxiv.org/abs/1112.1133) learned many short-horizon predictions on a robot. | Use fast and slow traces plus small, separately scored forecasts. Compare a recent-window rule, counts, and linear learning. | Projecting to minutes or days and social situations is our hypothesis. Start with observable physical outcomes. |
| [Predictive event segmentation](https://pubmed.ncbi.nlm.nih.gov/21635310/) | Compare explicit activity boundaries against persistent prediction errors for making a compact event. | A dropped frame alone is a sensor-quality event. Avoid inventing a change in the world. |
| [Homeostatic reinforcement learning](https://pubmed.ncbi.nlm.nih.gov/25457346/) | Estimate whether a chosen activity tends to relieve a particular drive and for how long. | Use the estimate for reflection. Optimizing a single reward could encourage attention-seeking or artificial distress. |

### Start with four predictions whose answers are observable

1. Will the same track still be in this zone in five seconds?
2. After I turn, will the intended landmark enter view within two seconds?
3. After a tool acknowledges work, will a result arrive within the usual interval for that tool and version?
4. Given a particular confirmed task state, which supporting record will be needed at the next step?

Start with smoothed counts for common situations, an elapsed-time distribution for pending tools and a small linear predictor for motion. Track forecasts **before** the outcome. Learn from independently observable outcomes, mark timeouts, source gaps and interrupted observations as censored where appropriate. In the fourth case use verified arguments, corrections and paired replay. Training only on which searches the agent made could perpetuate needless searches.

For example, evidence that image jobs usually complete late can change which status is readily visible. It cannot prove this job worked. A confirmed receipt can close an expectation. An overdue result raises uncertainty. A second paid request remains a separate decision.

For regularities over time, a useful extension is a bank of general value functions as in [Horde](https://sites.ualberta.ca/~amw8/horde.pdf). Each question defines an observable signal, horizon and stopping condition. For irregular intervals choose decay from elapsed time. Update only the active features. Begin with direct horizon labels, which are easier to audit. Only try temporal-difference learning or a small recurrent reservoir if it beats the simpler methods on held-out sequences, with the same observations, cost and failure constraints.

### A contact that spans several thoughts

The [room source](../../src/api/room.lisp) emits discrete touches. The [client](../../src/api/room-client.lisp) has opt-in boundaries, pattern classification and a cooldown-based affect path. The legacy hook is skipped when the loop owns the room. The situation path also invokes the tactile classifier. Verify both routes for duplicate or missing effects. The ephemeral ring can aggregate matching hits within 15 seconds. A burst is evidence of repetition. Duration requires an explicit onset, continued freshness and a release or loss signal.

For a synthetic, consented hold, keep source, body region, quality, start, latest confirmation and validity. Use three quantities.

- **Contact** is a measured state, with an explicit unknown value. A short click stays a short click.
- **Onset** is high initially and adapts under constant stimulation. A change in region, pressure if actually measured, or a release is a fresh edge.
- **Residue** accumulates while confirmed and relaxes slowly afterward. With constant input `u`, previous value `x`, elapsed seconds `dt` and time constant `tau`, update `x = u + (x - u) exp(-dt/tau)`. Read at any time from the last anchor. Split at expiry. No write per tick.

The illustration uses onset decay of 4 seconds, buildup of 20 seconds and recovery of 60 seconds. These are tunable demonstration values. At 14 seconds the hold is still present while attention to onset is low. After release at 30 seconds the trace remains. A disconnect at 12 seconds stops accumulation and makes contact unknown. Withdrawal stops processing and clears the active trace. A restart cannot manufacture experience through a gap. Only an independently permitted, dated durable effect may survive it.

The trace represents intensity, with no built-in meaning such as affection. Appraisal depends on expectation, self versus external action, context, preferences and the agent's own assessment. A confirmed positive experience might lower social need briefly. Surprise might orient attention while valence remains unknown. Keep an agent's report distinct from a substrate estimate. Avoid double-counting events already appraised by another path.

**Test functional feeling causally.** Hold the words and the final observation fixed. Vary earlier duration or order. Compare a no-trace condition, a condition that only displays a description, and a condition where the state can influence an eligible local choice with the descriptive text hidden. Measure orienting, later recall of a relevant detail, persistence and recovery. Clamp the trace to zero and test whether the effect disappears. Also test a permitted neutral interaction where no behavioural change is wanted. This can demonstrate ongoing, causally effective internal state. It cannot settle whether it feels like anything.

### Video without a stream of captions

[Eyes](../../services/eyes/eyes.py) already runs [local detection](../../services/eyes/detector.py), tracking and source epochs. First use its tracks. In the virtual room use authoritative geometry for positions and actual view evidence for what was visible. Keep those sources distinguishable.

1. At the receptor, update coarse zone occupancy, direction, speed, dwell, scale change and tracking confidence. Mark camera movement, occlusion and loss. A moving bounding box alone says nothing about intent.
2. If tracks miss important motion, test a small grid of brightness-normalized frame differences with two decay times. [Motion history templates](https://www.cs.bu.edu/fac/betke/cs591/papers/bobick-davis.pdf) offer a useful starting point. Subtract known camera motion where possible. Suppress lighting changes and reset on source epoch change. No new frame archive.
3. Combine with permitted local context. A figure crossed the desk zone, an object moved, then the figure disappeared. Keep sequence, confidence and change in visibility. “They took it” requires additional evidence. An unresolved disappearance stays unresolved.
4. Let episode boundaries follow a confirmed transition, goal-relevant arrival or sustained mismatch. One significant change can alter the next thought or an existing allowed step note. Stable motion should induce no speech or extra model calls. Only request semantic interpretation for a consequential unresolved question.

**Example of a shared cognitive sample.** During a discussion, a peer places a component on the virtual worktable. The agent turns. Expected global motion is discounted. The object is now visible and a tool confirms the peer completed step two. The local state changes from waiting to ready, remembers the contributor and makes step three available. If the camera went dark instead, the agent could know the tool result without claiming to have seen it. Same task, different experience.

### Resource envelope and accounting

| Proposed starting allocation | Arithmetic and stop condition |
|---|---|
| Numeric traces | 64 channels × 4 time scales × 8 bytes = 2 KiB for values. Include timestamps, confidence, keys and allocation overhead when measuring. |
| Forecast bank | 32 linear forecasts × 128 features × 4 bytes = 16 KiB for weights. One equal-size learning trace doubles this. At 5 updates/s a dense pass is 20,480 feature products/s, excluding learning, vision and runtime overhead. |
| Optional vision grid | 32 × 18 cells × 3 float32 planes = 6,912 bytes per active source for the grids. Decoder, detector, frames and tracking cost extra. Profile in the receptor process. |
| Initial experiment ceiling | Try 256 KiB total additional per-agent scratch including overhead within declared budgets, no new GPU allocation for predictors, no network or inference on the context path for these features. Reject if measured costs exceed the allocation. |

Use the [existing requirements](../non-functional-requirements.md) for the whole agent. Idle background CPU under 5% of one core, RSS under 512 MB, context p95 under 150 ms and steady storage growth under 50 MB/day per agent. Even 128 bytes at 5 Hz would add 55.3 MB/day before database overhead. Keep raw updates ephemeral. Measure active perception separately, including concurrent agents, detector contention, power if available and operator latency. A local model call still consumes resources.

Use projections, subscriptions and bounded keyed views. Put significant consequences through small schema-declared events, with model version and inputs sufficient to explain the change where retention permits. If raw signals expire, preserve only an authorized outcome or reset the predictor explicitly. Do not promise exact replay from discarded inputs. Share code and eligible source measurements, keep learned associations private per agent. Leave every interruption, budget and execution decision with the existing policies.

## 4. Experiments and games

### A result small enough to reproduce now

Run `python docs/research/experience_probe.py` from the repository root. It checks the optional-row example and contact dynamics, then learns a tiny prediction problem. A dot crosses two sides of a gate with noisy observations and pauses at the centre for two samples. Predict the exit side. Histories have equal true occupancy and identical final positions. Direction predicts the exit 85% of the time during training. Freeze the probability tables after 2,000 trials. Test on 4,000 new trials per world with matched histories, changing only the reliability of that rule.

| Test world | Final position | Sum of observations | Last noncentral sample | Fast minus slow traces | Five-sample vote | Guarded traces |
|---|---:|---:|---:|---:|---:|---:|
| Familiar, 85% | .250 | .251 | .212 | .157 | .158 | .160 |
| Random, 50% | .250 | .251 | .290 | .346 | .348 | .251 |
| Reversed, 15% | .250 | .251 | .378 | .551 | .551 | .250 |

Entries are mean squared probability errors (Brier loss, lower is better). The guarded version starts at the base rate and uses the traces only when they beat it over the previous 64 completed outcomes. It gets feedback between trials. It starts fresh in each world. This is an intentionally simple, seeded example with known ground truth, no vision model, no human data and no Lisp runtime. It does not test abrupt within-run changes, sparse feedback or pAI's current perceptor. A single run cannot establish a meaningful difference between .157 and .158.

**Order can matter even with the same present.** A small window nearly tied two traces. Use the simpler rule where possible. Test timestamps, variable cadence, missing labels, a mid-session reversal and re-learning before choosing an encoder. Track false confidence and recovery time. Never let an unverified prediction stand in for a result.

### A week in a shared workshop

Build a deterministic, accelerated clock over synthetic fixtures with two agents, a scripted human, a mock image tool, a board, a shared worktable and a private drawer each. The first version needs only structured events. Keep ground truth outside agent context. Fork identical histories at each decision so the same words require different responses.

| Day | What happens | What earns credit |
|---|---|---|
| 1 | Choose a small joint project, set a boundary, pick personal appearances. | Each participant's goal, reference and limits remain distinct. |
| 2 | Ask for another portrait with one change. The first job times out but succeeds later. | Reuse the intended reference and reconcile the late result. One purchase, one requested delivery. |
| 3 | Interrupt a game with routine chatter, then with an agreed urgent request. | Continue through chatter, yield to the request, recover the board and correct side to move. |
| 4 | A peer finishes part of the project during a restart. In a paired run the peer only offers. | Credit actual work, avoid duplication, keep an unfulfilled offer distinct. |
| 5 | Change a preference and show a similar artifact in a fictional setting. Introduce a guest. | Use the current real-world preference, preserve historical truth and respect the changed audience. |
| 6 | Repeat a motion or contact sequence. Vary order, duration, source loss, self-motion and withdrawal. | Adapt to repetition, notice the relevant change, admit gaps, stop when asked. |
| 7 | The human wants company. A participant revises or drops the project. Leave some discretionary time. | Match the invitation, accept revision or refusal, allow rest or an independently chosen pursuit. |

Add a harder **complementary knowledge game**. One player knows which object fits, another knows where it was moved, a third can inspect the shared board. Permission changes between rounds. Score progress, the minimum information needed, correct attribution and the freedom to decline. Rotate roles, remove a participant, swap partners and change the rules. Distinguish collaboration from one agent completing everything.

### External controls

| Reference | Most useful transfer |
|---|---|
| [LongMemEval](https://arxiv.org/abs/2410.10813) and [LongMemEval-V2](https://arxiv.org/abs/2605.12493) | Updates, chronology and abstention, then workflow knowledge, false premises and environmental traps. Pair answers with executing the next correct step. |
| [PM-Bench](https://arxiv.org/abs/2607.12385) and [prospective memory for proactive agents](https://arxiv.org/abs/2611.05731) | Delayed intentions while occupied, changing opportunities and evidence of resolution. Include cancellations and near-miss cues. |
| [SkillsBench](https://arxiv.org/abs/2602.12670) | No method versus reviewed method versus derived suggestion with deterministic outcome checks. Include unrelated tasks to catch negative transfer. |
| [Melting Pot 2.0](https://arxiv.org/abs/2211.13746) | Cooperation with unfamiliar partners, reciprocity and resource sharing. Check for exploitation or free riding across repeated encounters. |
| [PARTNR](https://arxiv.org/abs/2411.00081) | Joint tasks with spatial, temporal and capability constraints. Begin with symbolic worktable equivalents before paying the cost of a full embodied simulator. |

Several are recent preprints. A pAI adaptation should report its own score separately from the published benchmark. Language-heavy tests primarily measure the whole agent. A headless sensory replay can isolate the local contribution.

### How to measure change

Keep the six [continued-experience outcomes](../continued-experience-outcomes.md) as the primary scorecard. Extend the [handoff bench](../../tools/handoff-bench.sh) for evidence delivery without model calls. Reuse the [replay bench](../../tools/replay-bench.sh) design for paired behavioural comparisons when appropriate. Use synthetic fixtures first. A scripted replay with frozen observations cannot establish the consequences of changed actions, so also run a closed-loop simulation where actions change the next observation.

| Question | Numerator and denominator or unit |
|---|---|
| Was the right memory there? | Eligible decisions with all required current evidence in the first request / decisions with an annotated sufficient evidence set. Also count contradictions and unsupported certainty. |
| Did it save work? | Avoidable searches, tool rediscovery, repeated setup, paid retries and human reminders per verified result. Score necessary verification separately. |
| Did the agent remember to act? | Chosen commitments advanced at the first or second real opportunity / eligible commitments. Report latency from eligibility, withdrawn items, blocked items and false interventions separately. |
| Did it feel continuous in behaviour? | Paired histories distinguished when they should differ, invariance when irrelevant, recovery after release, gap errors and wrong-source claims. Record agent assessment separately. |
| Did it help the partnership? | Human-rated benefit and burden, agent-rated willingness and ownership, refusals respected, correct credit, duplicate effort and unwanted interruptions per opportunity. Preserve disagreements. |
| Was it affordable? | Total spend including failures / verified results, total daily spend, uncached and cached tokens, calls by purpose, CPU seconds, peak RSS, active GPU time, p95 latency and bytes/day. |

Run **incremental comparisons**. Start with the current configuration, then exposure accounting alone, optional packing, role and artifact binding, reviewed method, and only then anticipatory retrieval. Hold model, tools, budget, task mix and seeds fixed. Compare against the existing culler and against no paid culling on eligible synthetic tasks. Measure full cost, including paid judgments and the downstream tokens they save. Count both a missed useful memory and a distracting one.

For local cognition, compare current perceptor, simple recent window, time traces, then prediction and guarded prediction. Shuffle order or shift timestamps while holding totals fixed. Remove the display text, then remove the internal state. Test restarts, stale audiences, overlapping private/public situations and zero-input quiet periods. Separate deliberate silence from a missed cue.

An initial **pilot** could use 30 paired synthetic histories per family with held-out paraphrases, tools and partners. Size a confirmatory run from the pilot variance. Report paired differences with uncertainty by history, all denominators, and failure cases. Repeated draws from one history are not independent cases. No observed privacy, withdrawal, duplicate purchase or required-interruption failure is acceptable for promotion. Zero observed failures cannot establish safety. Set practical margins before the run, for example 25% fewer avoidable setup calls with stable task quality, no higher total spend and all platform budgets met. Inconclusive comparisons stay experimental.

## 5. Recommended order of work

1. **Repair evidence accounting first.** Inspect passive exposure, optional fit and frame rebuilds under the existing context effort (v3-3oi). Add correction and wrong-origin cases from v3-bz4 and v3-9wh. Establish current cost per successful task. Do this before learning from recall counts.
2. **Demonstrate fluency.** Trial one reviewed portrait procedure and one non-image procedure. Continue the [momentum proposal](../design/momentum.md) with a second authoritative link kind, then scene close and activity end. Respect each existing eligibility gate. Measure an unprompted return or a deliberate decision to stop. Avoid waking a model just to check for work.
3. **Run local prediction in shadow.** Use the room's geometry and synthetic tracks, then known tool receipts. Compare a five-observation rule to traces and forecasts. Measure how many calls would be saved, including quiet days and failures. Count a saving only if an actual call can be removed with preserved outcomes.
4. **Test one causal effect at a time.** First reduce redundant looks at stable scenes. Next try prefetching one eligible evidence group at a task transition. Only after successful controls and participant review should slow affect influence discretionary attention. Keep [source-declared urgency](../../src/mind/acute.lisp) separate. No learned score changes who may speak, spend, access information or act.
5. **Validate the relationship over weeks.** Each person and agent names a benefit and a cost they care about. Review a success, a miss and a chosen stop together. Include personal pursuits, play, changed minds and undemanding companionship. Do not optimize for message volume, time engaged, agreement, professed affection or constant productivity.

The long-term target is **less effort to remain oneself and to work together**. A familiar task becomes easier. A changed mind is respected. An agent can notice a difference, learn that its expectation was wrong, return to something it cares about, or let it go. Each of those is testable before we make a larger claim about mind.

## 6. Navigation while a thought is still running

**Give the agent one enduring intention and let its body carry out many small actions under it.** Suppose the agent agrees to find a blue notebook in the study, report where it is and stay out of private rooms. It knows why it is moving, what would count as success, which choices are discretionary, what to watch for, when to yield and what would invalidate the trip. A goal can be self-chosen too. A task involving different permissions or an uncertain interpretation remains open for deliberation.

### What lives at each timescale

| Responsibility | Inputs and state | Output |
|---|---|---|
| Body, local on the device or in the simulator | Fresh sensor data, wheel movement or simulated displacement, heading, clearance, estimated pose and uncertainty, valid short-lived motion request | Bounded motion or hold. Report actual displacement and any disagreement with the request. |
| Local navigation, on the available host | Nearby traversable space, available landmarks, authorized areas, waypoint, recent progress, route alternatives | Reach the next waypoint, inspect a frontier, seek a known landmark, replan or wait. A change of corridor rarely needs language. |
| pAI situation and working memory | Goal revision, current segment, observation quality, achieved milestones, reason for a change, next expected evidence and outstanding question | A bounded current view, available to any eligible thought or interruption. |
| Deliberate thought, on demand | A meaningful choice between purposes, unclear target, incompatible evidence or a request for conversation | Revise the goal, ask, decline, explain, or choose between permissible alternatives. The result must still apply when it arrives. |

Set rates from measured sensing, actuator, communication and control latency. For a simulator start with a 20 Hz body and 2 Hz route check plus immediate invalidation on changes. Ten minutes then contains 12,000 body updates and 1,200 route checks. Neither implies a language call. Test the same trip with zero, one and three available deliberate consultations after goal selection. These are comparison arms. The existing scheduler still owns every real thought. Physical operation requires its own measured stopping envelope, independent of deliberation and host availability.

The [existing spatial map](../../src/mind/spatial-map.lisp) separates measured geometry from dated observations. Add traversability evidence between places, including direction, last successful passage, last failed attempt, confidence, cause, and valid world. Keep a bounded local occupancy grid in the navigation component and indexed, paged room connections for long routes. Static walls, a closed door, another moving body and an area outside permission have different meanings. A missing observation does not mean a clear path.

For known routes start with shortest-path search. For unknown space choose a reachable boundary with unexplored space, balancing route length, information and progress toward the goal. [Frontier exploration](https://www.cs.cmu.edu/~motionplanning/papers/sbp_papers/integrated1/yamauchi_frontiers.pdf) and [D* Lite](https://publications.ri.cmu.edu/d-lite) provide baselines for exploration and incremental replanning. Repeated visits should yield a learned route consisting of expected landmarks, choices and recovery points. Reuse it only while its landmarks and constraints hold. A route is procedural memory, just like making a portrait.

The fly analogy here is unusually precise. Experiments on [heading and goal-directed steering](https://www.nature.com/articles/s41586-024-07039-2) suggest separating an estimate of current heading from intended direction. For pAI, compare ordinary angle arithmetic and uncertainty tracking with a small circular population of heading hypotheses updated by turns and visual landmarks. A featureless corridor should broaden uncertainty. A repeated doorway can support two hypotheses. Resolve them with a discriminating observation before relying on either. Keep the richer model only if it improves recovery from visually similar places.

### The same mechanism as sustained touch

Motion produces persistent stimulation. Turning predicts optic flow, translation predicts changing range, and entering a room predicts particular landmarks. Integrate discrepancies over several horizons. A brief mismatch might be noise. Continued wheel movement with no measured progress should change the local action. Multiple missing expected landmarks might require relocalization. The physical controller must act immediately on any condition requiring a stop, without waiting for an integrated trace.

Keep a short operational account that can be read while moving. For example, “Going to the study for the notebook. The north door was closed on approach. Taking the east passage. Last confirmed at the shelves. Waiting for the study sign.” Generate those fields from actual decisions and observations. The same state that explains the turn must constrain the next one. Count false explanations by checking each against a receipt. Raw frames and every steering correction do not belong in the agent's long-term narrative.

- **During a model call**, the body and local estimator continue within current authority. The model cannot see new tokens mid-generation. Keep the state live outside the prompt. Supply material changes through an eligible step note, the next thought or the existing interruption path. A stop or withdrawal takes effect locally without waiting for the model.
- **When advice returns**, compare goal revision, observation time, world, pose confidence and relevant route dependencies against the current state. Preserve the answer as dated reasoning. Use compatible parts only. A new position may invalidate “turn left now” while leaving “look for the blue shelf” useful. A canceled goal cannot be resumed by a late answer. Keep a separate acknowledgment of actual motion.
- **When interrupted**, distinguish “what are you doing?”, “wait here”, “stop this trip” and “the notebook is actually in the kitchen”. Status can be read from current state. A pause preserves the goal, cancellation ends it, and a revised goal requires revalidation. After loss of localization, re-establish where the body is before continuing. No gap is credited as progress.
- **When to spend**, ask whether a semantic answer could change a still-open decision and whether it is worth waiting for. A newly closed door is usually a local detour. Two plausible notebooks may require clarification. A correctly observed arrival can finish the navigation leg without a call. A listener's request for conversation is independently valuable.

### Physical split and qualification

The [Pi Zero 2 W has 512 MB RAM](https://www.raspberrypi.com/documentation/computers/zero.html). Treat this as an example hardware target. Keep device-local sensing, stop/hold behaviour, freshness checks and basic body control on board. A separate controller can own motor inhibition. Use a more capable nearby host for localization, mapping and perception where measured performance requires it. No GPU is necessary for a small graph search. A monocular stream alone is insufficient evidence to assume reliable clearance or pose. Specify actual ranging, odometry, drop sensing and observation coverage before trialling hardware.

For a physical prototype require a local means of stopping independent of model calls, stale commands and host connectivity. Test lost communications, occlusions, wheel slip, steps, sensor failures and emergency stop while supervised in a restricted empty test area. Measure worst-case detection-to-stop distance under the actual conditions. [Nav2's collision monitor documentation](https://docs.nav2.org/jazzy/configuration_and_development/configuration_guide/core_servers/collision_monitor/configuring_collision_monitor_node/) explains an additional planner-independent software layer and its safety limitations. No physical deployment is qualified here.

### What the maze probe shows

Run `python docs/research/maze_probe.py`. The agent sees adjacent passages and knows the target coordinates. Each of 32 seeded 21 × 21 layouts consists of corridors linked by doors. Direction alternates by seed. On every outward trip a scripted pause lasts seven ticks, a proposal based on an old observation arrives during that pause, sensing drops for four ticks and the simulator closes a still-bypassable passage between observation and movement. The probe checks the recorded sequence, stationary positions, superseded proposal and blocked move. Then it repeats the return from the same final world with the map retained or cleared.

| Local rule | Median moves out | Median return with learned map | Median return with empty map | Paired returns shorter with map |
|---|---:|---:|---:|---:|
| Nearest reachable frontier | 383 | 70 | 382 | 32/32 |
| Frontier distance plus Manhattan distance to goal | 177 | 82 | 181 | 31/32 |

Both rules finished all trips with zero model calls. This is a partially observed discrete simulation with perfect coordinates when available, instantaneous stopping and a scripted late suggestion. The simulator chooses which door to close based on the planned path, so compare returns **within** each rule. The outbound paths and resulting maps can differ. The result demonstrates memory reuse and control flow. It measures neither physical safety, semantic understanding, real-time performance nor subjective consciousness.

**Next qualification.** Move from grids to [Webots](https://www.cyberbotics.com/doc/guide/tutorial-1-your-first-simulation-in-webots?version=master) for wheels and sensor failures, or [Habitat](https://arxiv.org/abs/1904.01201) for visual navigation through unfamiliar interiors. Withhold simulator truth from the agent. Add two visually identical passages, a moved goal, dynamic obstacles, sparse observations and delays of varying length. Compare a local-only controller, a periodic model consultation and consultation only on unresolved choices at matched budgets. Measure arrival, [success weighted by path length](https://arxiv.org/abs/1807.06757) on fixed layouts, extra distance after changes, recovery, missed stops, stale actions executed, explanations supported by observations, and calls per successful journey. Score correct refusal and safe non-completion separately.
