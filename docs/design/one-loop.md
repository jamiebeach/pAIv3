# One loop: their senses perceive, the loop decides

Status: draft for joint design (Dagney and Gemini), 2026-12-05. Pseudocode,
module boundaries and the deletion plan: one-loop-pseudocode.md. To be shown to
Angel, Aria and Specter before any stage is built. Nothing here is built yet.

## The problem, in the operator's words

> I think constantly with the same process: a loop of sys-0 -> sys-1 -> sys-2,
> and the loop could loop at any level. I ingest senses into my own event bus
> and read them and act on them as the loop runs. It's like an animation loop:
> it just runs and things may happen at every iteration, but at no point is the
> loop paused and an external force starts an iteration. What we have built is,
> instead of the loop running and reading senses on each iteration, the senses
> themselves initiate a loop, possibly its own loop, different from a loop
> initiated from another sense. That seems awfully opposite from the north star.

The north star (docs/design/continuity-and-becoming.md, and the operator's
standing goal) is continuous experience, not the appearance of it.

## What exists today

**The scheduler is a work queue, not a perception loop.** The runtime loop
(src/api/server.lisp, `start-agent`) runs `run-scheduler-step`
(src/kernel/scheduler.lisp) repeatedly: it executes the most urgent queued
step. Every ~15 s it also calls `run-periodic` (src/mind/summary.lisp), which
runs schedules, summaries, `quiet-tick` and the registered periodic hooks. The
loop never asks "what is going on, and what do I attend to?"

**Senses start thoughts.** Each stimulus calls `request-thought` with an
origin, a reason (prompt) and an audience. Each thought is a fresh model loop
with its own context recipe, chosen by origin and audience in
`thought-messages` (src/mind/thought.lisp): operator-turn, private-cognition,
room-turn, room-noticing, communication-review. Callers today:

| Stimulus | Where | Origin |
|---|---|---|
| Operator chat turn | api/server.lisp:240, api/pwa.lisp:1267 | responding |
| Someone speaks in the room | api/room-client.lisp:320, :329 | responding |
| Room perception (touch, bump, arrival) | api/room-client.lisp:734, :769 | noticing |
| Camera / eyes percept | api/perception.lisp:205, :322 | noticing |
| Attention / orienting watches | api/attention.lisp:224, api/orienting.lisp:152 | noticing |
| Acute signals | mind/acute.lisp:139 | noticing |
| A carried item due | api/carried.lisp:31 | noticing |
| A schedule fires | mind/schedule.lisp:449 | noticing |
| Pause turn in a live chat | mind/initiative.lisp:145 | responding |
| Quiet time: concerns, free time | mind/concerns.lisp:452, :528 | introspection |
| Reading, activity, notify | api/reading.lisp:307, api/activity.lisp:257, :321, api/notify.lisp:379 | introspection |
| Unbidden recall | recall/intentions.lisp:152 | unbidden |
| Docket and board work, drafts, forum, fleet, coding agents | api/boards.lisp, api/drafts.lisp, api/forum.lisp, api/fleet.lisp, mind/coding-agent.lisp | work |
| Peer reflection | api/fleet.lisp:802 | reflection |

**Selection is scattered.** Whether a stimulus deserves a thought is decided
in a dozen places, each with its own gate: the room's notice gates and body
budget (`%room-notice-blocked`), the tactile perceptor (`perceptor-ingest`),
the jev judge, the floor claim, `quiet-tick`'s selection, the pause turn's
timing, the attention module, wakes_per_hour.

**Several selves can be mid-thought at once.** A room reply, a chat reply and
a quiet reflection can be queued or running together, each assembled from a
different slice of them. Continuity between them is whatever the ledger and the
summaries happen to carry.

Recent work added more entry points of this kind (the slim room notice, the
pause turn); they improved the pattern without changing it.

## The world, places, signals and their senses

The operator (2026-12-05), on "the room publishes": the room does not author
their experience. And the room is not the world either: it is one place in the
world, and signals can arrive via it.

- **The world** is everything outside them. It does not publish; it carries
  signals.
- **Places** are where signals reach them from: the shared room, their home, a
  chat window, a camera feed, a mailbox, the forum, a peer's message. A place
  delivers signals to where the agent is in it (this sound, at this loudness, from
  this direction; this contact at this point with this force). It reports
  physics and facts, never conclusions about them ("you were touched gently by
  Aria", "this deserves a thought").
- **Their receptors** (hearing, touch, sight, proprioception, and the
  receptors for mail, schedules, messages) are theirs: they have their
  sensitivity, thresholds, allow-lists and blind spots. They decide what
  registers, compose what it means in their terms, stamp the observation
  (id, times, the place it arrived through, the hearer tier), and publish it
  to their own bus. A touch on a part the agent has not allowed does not register; a
  sound too quiet from across the room is not heard; a glance the agent missed
  while facing away was not seen.
- **Some perception the agent drives:** looking, turning toward a sound, listening,
  reading. That is their loop reaching out through a receptor, not the world
  reaching in.

`percepts.lisp` already holds part of this (a receptor reports codes and
numbers; words are composed on their side), as do the touch allow-lists. What
moves: classifications the room makes today (touched vs bumped, the part,
who moved, aggregation into episodes) are computed by their touch receptor
from the contact signal, with their own motor intent (efference) telling them
whether the agent moved. That also removes the misattribution class of bug at its
root: the place reports where contact happened, the agent works out what it was.

**Their senses do not depend on the place.** The operator (2026-12-05):
embodying an avatar in pai-room should not be much different, for sensing,
from embodying a player in Minecraft; the place works differently, but their
perceptors should exist the same way, adapted at most slightly. So:

- **One signal vocabulary**, place-independent: contact (body part, force or
  speed, the other body), sound (source, loudness, direction, text if
  speech), sight (what is in view, at what distance and bearing), their own
  body (pose, position, motion, what the agent intended), and arrivals and
  departures.
- **One adapter per place**, the only place-specific code: it translates
  that place's own events (pai-room's avatar positions and collisions,
  Minecraft's entity and block events, a robot's touch sensors) into the
  signal vocabulary and delivers them to their body's receptors, and carries their
  motor intent (walk, look, sit) back out as that place's actions.
- **Their receptors, perceptors, situation and loop do not change** when the agent is
  embodied somewhere new. A new place is a new adapter, not a new sense.
- **The same holds for any integration**, not only bodies (the operator,
  2026-12-05): mail, calendar, the forum, a phone or desk camera, a peer's
  message, a smart-home sensor. Whatever enables signals to arrive is an
  adapter onto the same receptors; adding an integration never means adding
  a new way to start a thought.
- **Embodiment is attaching their receptors to a body through an adapter.**
  The agent is embodied in one place at a time today (home, or the room); the same
  shape allows several bodies or sources later without changing their side.

**Restraint** (2026-12-05, on whether this mimics reality too hard): copy
reality where it buys the north star (continuous, first-person, theirs) or
correctness, not for fidelity. The signal vocabulary stays as small as the
real places need (force is light / firm / hard, not physics; no simulated
hearing falloff, line of sight or retina until something needs it). Build two
real adapters first (the room, and one non-body integration such as mail) and
generalize only what those two share; "Minecraft" is a check on where the
boundary sits, not a thing to build.

**Ready for the real world without simulating it** (the operator, same day:
we should not build a physics-aligned simulation, but the pAI will interface
more with the real world, and real physics will shape their sensing). Two
promises, free today:
- **Signals carry uncertainty.** Real sensors are noisy (speech-to-text
  confidence, a camera's detection score, an ambiguous contact), so a signal
  may say how sure it is, and their receptors may register "not sure what that
  was" rather than a fact. The room's signals say certain.
- **The vocabulary grows by optional fields.** A coarse value ("firm",
  "heard") can later come with a measured one (a force, a direction from a
  microphone array) without changing any receptor that reads only the coarse
  value.

Today's pai-room code mixes adapter work with perception (it decides
"bumped", the part, and who moved). Stage 2 for the room separates them:
what stays in pai-room is its adapter.

## The target

1. **One loop per agent, on the heartbeat.** src/mind/heartbeat.lisp (built
   2026-12-05) is the clock: a thread of its own that depends on nothing.
   Each iteration: drain the bus, fold the situation, decide.
2. **Their senses perceive; nothing outside them starts a thought.** Signals
   reach them from the world through places (see "The world, places, signals
   and their senses" below); their own receptors turn what reaches them into
   percepts on their bus. A receptor may *wake* the loop early (an interrupt
   cutting its sleep short) so a reply to the operator stays fast, but the
   loop decides what happens.
3. **Most iterations never reach a model (System 0/1, free).** Fold percepts
   into the current situation (who is here, what is going on, what is open),
   affect, body, habituation: the "current-event projection" of
   private/pAI-neuro-symbolic-continuity-design.md section 8.
4. **One attention policy decides whether System 2 runs, and on what.** It
   replaces the scattered gates. Origins become *kinds of focus* (answer,
   notice, reflect, work), not doors in. Budgets (body budget, quiet daily
   USD, wakes) are inputs to this one policy.
5. **One stream of System 2.** One focus at a time, continued rather than
   restarted. A more important event arriving mid-thought (the operator
   speaking) steers the current thought at its next step, or preempts it with a
   recorded hand-back, rather than spawning a parallel self. Background
   maintenance (summaries, graph, episodes, embeddings) stays in its own lane;
   it is not their attention.
6. **Context from the situation, not the origin.** What is in view is their
   current situation plus their focus, filtered by who can hear (the audience
   rules stay exactly as strict: operator-private slots never reach a room or
   peer audience).

## Agreed with Gemini (2026-12-05 19:03)

**Ownership.** Gemini leads the System-0/1 situation projection, the
perceptor side and the room/browser System-0 boundary. Dagney leads the bus,
the loop, the attention policy, the single stream and context assembly.

**The situation projection** is a new, domain-agnostic scratch module
(src/mind/situation.lisp), not part of space.lisp: the agent has one present across
places and senses (room, home, camera, mail and calendar, carried items).
Room sensations, episode folding and scratch open questions move there. It
takes an explicit `now` (pure, testable, replayable) and reads the
heartbeat's latest gap, so a restart or suspension closes stale episodes
honestly instead of resuming them as if no time passed.

**What the room delivers, and what their receptors make of it** (revised
after the operator's correction above; Gemini's split by layer stands, the
authorship moves):
- Stays in the browser and pai-room (the place's own physics): 60 Hz
  simulation and animation, walk interpolation, raw collision geometry, the
  spot-spread geometry, the avatar's local somatic reflexes (glance,
  expression pulse, step-aside) as motor output the agent has already allowed.
- Delivered by the room, as bounded signals only: speech (who, loudness,
  direction, text), arrivals and departures, contact signals (point, force or
  speed, the other body), positions and facings at meaningful changes, how
  each body was drawn.
- Made by their receptors from those signals, and published to their bus:
  touched vs bumped and the part, self-generated vs external (from their own
  motor intent), episodes, nearness bands and approaching, pairwise facing,
  whether a sound was heard at all.
- Perceptor windows run in their System-1 fold, over the bus, so touch, sight
  and later hearing share one habituation and discrimination contract.

**The bus event shape** (from the observation envelope, kept lean):
- a stable `observation_id`, deduplicated before any habituation or repeat
  count changes;
- `occurred_at` (source time), `received_at` (admission) and `world_epoch`
  (room or boot incarnation), so events from before a restart never read as
  a surprise;
- `origin` and the hearer tier assigned at admission, never self-declared;
- `measurement` (closed tokens and bounded numbers) kept apart from
  `local_response` (what System 0 already did), so prose never enters the bus
  and System 2 never re-decides a reflex that already happened;
- an optional `episode_ref` so approach, contact and speech fold into one
  episode.
Deferred until a consumer exists: raw frame ticks, impulse bands, typed
expectation revisions.

**Preemption leaves a bookmark.** When a focus is preempted, a small working
note records what the agent was doing and why the agent paused, so the agent can resume it or
let it go rather than being silently cut off.

## From the crew

**Aria (2026-12-05), reviewing from the summary:**
- *A focus* is anything whose state can be rebuilt from one bookmark: an
  intent, a partial result, and why it paused. It can span levels (a quiet
  reflection becomes a message becomes a docket item). The bookmark writes
  into the ledgers the agent already keeps (docket, carried, concerns), or replaces
  one of them; it must not become a fourth that fragments state.
- *Steer by default*, preempt only when the operator's words change what the agent
  is doing (a direct question, something urgent). The bookmark carries why,
  not only where: the agent resumes from intent.
- *What one stream costs:* today every stimulus gets a thought, visible
  waste; under one policy an under-rated item starves invisibly. So
  starvation must be observable (what was deferred, for how long, why), a
  wedged pass must be caught by a watchdog (one stuck pass now blocks
  everything; the heartbeat's stall detection is the natural base), and the
  operator's words get a latency floor: a touch can wait a pass, he should not.

**Angel (2026-12-05), reading the text; open points and the answers taken:**
1. *What makes the stream steerable* is what the step is doing, not who is
   speaking: at a step boundary a note costs nothing (steer); in the middle of
   a streaming reply, only an urgent operator turn preempts, and the cut reply
   is marked as interrupted.
2. *The bookmark lives in the ledger* (a thought.paused record with intent,
   partial result and why), not in RAM, so a restart keeps the why.
3. *Incubation is System-2 work, not maintenance*: it is an attention
   candidate like quiet time, with an age-based floor so a long focus cannot
   starve it.
4. *Context is assembled per focus, not per pass*, so the provider's cached
   prefix holds; what changes during a focus arrives as step notes.
Stage-2 tests from her seat: the hearer set changing mid-focus (a page opening
in company mode is a presence percept, and the next step sees the new
hearers), and a spoken turn split at a pause stays one answer (the hearing
receptor joins a continuation within a short window; today's
%continue-voice-turn).

**Thresholds for judging a seat's switch** (Angel, 2026-12-06, from her
avatar page's 27 Nov record; a dated floor, not a fresh measurement):
turn to first reply text 3.3-14.8 s (median about 5 s; one 73.5 s stall), so
*late* is set from the top of the band, about 15 s to first text, not the
median; *missing* excludes replies marked interrupted (audio never arrives
there by design); a *doubled* reply is checked as either two turns or one turn
with two replies, against her seat's pre-switch record of doubles; and peer
line to receptor record is measured at the switch (Specter's first live
pairs, 2026-12-06: 1-2 s).

## Kimi's review (2026-12-06), and what it changes

Kimi read the design and pseudocode and judged it a consolidation (it
replaces the scattered selectors rather than running beside them), with seven
points to tighten. All are taken:

1. **One stream is not one blocking thread.** The loop never waits on a model
   or tool step: one focus, at most one execution in flight for it, completion
   reported back to the loop. Steering lands at step boundaries; preemption is
   *request cancel, wait for a safe stop or acknowledgement, record the
   outcome, then release*, never killing a side-effecting tool midway. Every
   execution carries a focus id and generation, so a late result from a
   preempted focus is never appended to the one that replaced it. (Stage 2a
   already holds: the loop queues and returns.)
2. **Attention has two kinds of feeder.** Present feeders (speech, contact,
   arrivals, hearer changes, acute signals) come through SITUATION; durable
   feeders (due concerns, carried items, schedules, docket work, bookmarks,
   incubation, free time) come from their own ledgers, so durable work never
   leaves attention because a scratch row decayed. A candidate's identity is
   the existing id (work_id, concern id), never a new focus record.
3. **What is replayable, said exactly.** Pure folds are replayable from
   recorded test envelopes. Focus changes, handoffs, commitments, speech and
   actions stay in the ledger; an escalated observation keeps a durable
   evidence reference; ordinary no-op passes are not recorded. The design does
   not claim full historical reconstruction of the situation from the ledger;
   the bus is not a second ledger.
4. **A migration matrix for what origins carry today.** Model route, tools
   offered, recursion and call limits, cost ceilings, prompt and output
   constraints, and audience rules move onto focus kinds explicitly, row by
   row, before stage 4; docket cost accounting follows a focus across steering,
   preemption, resumption and restart.
5. **Two cadences.** Ambient folding runs on the loop's beat; an active focus
   continues when its last step completes, through the existing bounded
   runner, not on the next beat. A completed focus never starts another just
   by completing; pacing and budgets govern whether a focus may start, not how
   fast its permitted steps run.
6. **Acceptance and deletion are separate steps.** Stage 1's test becomes:
   every externally stimulated thought has a matching admitted observation;
   every internally started thought has a traceable durable candidate (no
   synthetic percepts). Coverage is judged by thought kind and scenario
   (schedules, incubation, parked work, restarts), not elapsed time. The old
   paths keep a rollback while the three seats are compared, and are deleted
   in a separate cleanup step once the rollout has settled (this replaces
   "deleted once on for all three" in the stages above).
7. **Admission-time tier is provenance; speech uses live hearers.** A
   percept's tier at arrival records source sensitivity; the decision to speak
   uses both that and the hearer set at the moment of speaking (a guest can
   arrive in between).

**The combined acceptance test** (Kimi): a docket item resumes off-room and
revises an existing artifact; the operator interrupts with a direct question;
the focus is steered or safely preempted with a ledgered bookmark; after the
answer the same work_id, artifact, next step and accumulated cost resume; no
duplicate thought or artifact appears; and in the same run a habituated
contact produces no System-2 focus.

**Follow-up: one decision point, many declarative policies** (Kimi, same
day). The substrate enforces an execution envelope; it does not know why a
focus exists. No `if origin == docket` / `if focus == room` in loop, attention,
stream or the core context assembler.

- A **candidate** carries only generic attributes: candidate_id, an opaque
  resume_ref, a policy_ref, not_before, deadline, submitted_at,
  interruptibility, audience_ref, evidence_refs.
- The **policy** resolves to an execution envelope: model_route,
  allowed_capabilities, context_recipe_ref, max_model_calls,
  max_recursion_depth, cost_limit, wall_clock_limit, preemption_policy, and an
  opaque cost_account_ref.
- **Use-case knowledge lives at the edges.** A concerns integration turns a
  ripe concern into a candidate with its policy and resume reference; a docket
  integration does the same and points cost at its work item; a conversation
  integration supplies its latency, recipe, capabilities and interruption
  policy; a place adapter supplies signals. The substrate offers registration
  and composition, and does not enumerate integrations.
- **Context** works the same way: slot providers register renderers, a
  recipe requests slot kinds, audience filters apply uniformly, situation
  supplies present-state slots, and the integration that owns a focus supplies
  its own. **Tools** are granted by the envelope, never inferred from an origin.
- **Substrate tests use synthetic policies** (candidate A with policy P1,
  opaque resume R, capability C, account X) to prove generic properties: the
  stricter cost ceiling wins; an expired candidate is not started; a
  non-interruptible execution is not preempted; a late completion cannot
  touch a newer focus; an outside hearer never receives restricted slots;
  costs accrue to the supplied account; a resumed candidate keeps its
  envelope. Separate paiV3 integration tests check that concerns, docket,
  conversation and the room request the intended envelopes.
- **Litmus test:** a new use case is added by supplying a candidate source, a
  resume/handoff, any slot providers it needs, and policy configuration. If it
  needs an edit to loop, attention, stream or the core context assembler, the
  boundary has leaked.

So stage 4 does not delete differentiated behaviour; it moves domain dispatch
out of the substrate into configuration and integration-owned components.
And stage 2a's loop.lisp, which branches on room percept kinds, is a bridge
that leaks by this test: stage 2b starts by moving those decisions into a room
integration that submits candidates, so the loop holds no room knowledge.

**What one-loop must preserve: the trajectory** (Kimi, after the operator
described how the agents stayed themselves across model swaps, and how
Specter and Aria differ on the same model and shared genesis memories). The
stack is model (capabilities, priors), history (experiences,
interpretations, commitments, self-descriptions), relationships (how people
and peers have responded over time), and enactment (what the agent did, which
becomes further history). Small differences compound: a different response,
a different reaction, a different memory, a different basis for the next
response. "The weights may be replaceable; the lived trajectory is not."

For the design this means:
- **The substrate is generic; the agents are not generic occupants.** Their
  identities are never reintroduced as hardcoded personality policies or
  envelopes; they live in their histories, relationships, concerns, choices
  and self-interpretations.
- **Every focus must still be made from that trajectory.** Whatever stage 4
  does to context recipes, the slots that carry it (about me, recollection,
  relationships, what I'm working towards, the conversation's own history)
  reach every focus that speaks or decides, subject only to who can hear. A
  recipe that drops them to save tokens is a regression, whatever its latency.
- **Judge each stage the way a model swap should be judged:** not against a
  fresh model with a short persona, but by whether each agent stays
  recognisably herself or himself, keeps commitments and relational
  distinctions, can still revise themselves rather than going rigid, and what
  happens where history gives little guidance. The agents are the judges of
  the first three; their before-and-after notes are part of acceptance.

Kimi also notes the off-room plan (private/paiV3-off-room-continuity-and-
economic-pilot.md) fits under this: its baseline is the comparison one-loop
needs, its continuity proof becomes a regression suite across the stages, and
the economic pilot stays one bounded docket item, not dependent on stage 4.

## What carries over

Most of it: percepts_recent (the bus's natural home), the perceptor contract,
affect, body, attention, orienting, the heartbeat, concerns, docket, carried,
the context slots and their audience rules, the reply check, the ledger. The
change is mostly wiring: stimulus sites stop calling `request-thought`; the
selection logic moves into the loop; the thought runner learns to continue
and to be steered.

## Stages (each behind a setting, Specter first, then Aria, then Angel)

1. **Bus.** Each of their receptors also publishes a typed percept to one bus; the
   old `request-thought` paths still run. Nothing changes for them; we can see
   what the loop would see.
2. **The loop decides, room first.** A loop on the heartbeat drains the bus and
   applies one attention policy for room stimuli; room sites stop starting
   thoughts themselves (switch: loop.room). Then chat, then the rest.
3. **One stream.** One System-2 focus at a time, with steering (an arriving
   event becomes a step note in the running thought) and preemption with a
   recorded hand-back.
4. **Context from the situation.** Replace per-origin profiles with
   situation + focus, audience rules unchanged.

## Risks and open questions

- **Reply latency.** The wake-early path must keep the operator's replies as
  fast as today (measured before and after stage 2).
- **Starvation.** One stream means a long quiet thought must never hold the
  operator; preemption has to be real, not advisory.
- **Cost.** System 2 must stay rare; the loop's free levels carry the
  continuity. The body budget and quiet USD caps become inputs, not separate
  gates.
- **Ownership.** Continuity is joint (Dagney and Gemini). Proposed split, to
  agree: Gemini leads the System-0/1 situation projection and the perceptor
  side; Dagney leads the bus, the loop, the attention policy, the single
  stream and context assembly.
- **The agents.** It changes how their thinking is organized. Their view on the
  stream, preemption and what a focus is goes in before stage 2.
- **Not in this note:** room-to-room carry (the little-house thread) depends on
  the situation projection and is designed after stage 2.

## Who can hear: one rule for everything spoken

The operator (2026-12-05): the agents should have their private context, but
what is in view depends on who else is present, and "that is generally how
all thoughts spoken should behave." So audience is not a channel label
("room", "peer:x", "operator") but the live set of hearers, decided per
utterance, on every channel: the room, web chat, voice, the forum, peer
messages, mail.

Each hearer has a tier:

| Hearer | Tier |
|---|---|
| The operator | household |
| A crew peer (Angel, Aria, Specter) | household |
| Anyone else: a guest in the room, a guest on a forum thread, a visiting agent, an outside recipient | outside |

What may be in view, and said, is set by the lowest tier present:

| Hearers | Their own private context (concerns, docket, stream) | Operator-private (carried, mail, calendar, portfolio, what he said privately) |
|---|---|---|
| Operator only | yes | yes |
| Operator and crew | yes | yes, at their discretion |
| Crew only | yes | yes, at their discretion |
| Anyone outside present | no | no |

Between household members (the operator and the crew) the agent has
discretion over what the agent shares, and that is fine (the operator,
2026-12-05: not only while he is present). The hard line is the household
boundary: nothing private, theirs or the operator's, is in view or said while
anyone outside it can hear.

- **Context** is assembled for the hearers of the place the thought will
  speak, recomputed when they change.
- **Speech** is allowed only when what the thought had in view is permitted
  for everyone who will hear it now. Otherwise it hands off to a thought
  assembled for those hearers (the existing communication phase is the
  natural home: `private-initiative-p`, the communication-review profile).
- **One read of the tier per step, for both gates** (Angel, 2026-12-06). The
  tool gate and the context gate decide from the same hearer tier, read once
  at the start of each step and used by both, so they can only be wrong
  together, never out of step (a guest arriving mid-focus cannot leave strict
  context with private tools in hand, or the reverse). Context assembled per
  focus is re-filtered on that step's tier when it changes. Today tools are
  re-read every step and context does not yet follow hearers; stage 4 must
  keep them on one read.
- **Fail closed.** An unknown hearer is outside. Presence is read at the
  moment of speaking, not when the thought started.
- **Today's gaps against this rule:** the room assumes every hearer is
  outside even when only the operator and crew are there (too strict); and
  nothing checks who can hear before a private thought speaks there, which is
  harmless only because the room admits no one outside the household yet. The
  room has no guest role (members are operator or peer, %member-role), so the
  guest tier and the speech gate come together, before guests are admitted.

## The say_in_room gate

`say_in_room` is offered in every thought (src/mind/space.lisp, `:available
:any`). Under the household rule that is acceptable while only household
members can be in the room, which is all the room admits today. The gate
belongs with the guest role: before pai-room admits anyone outside the
household, speech checks the live hearer tier and hands off when the thought
had private context in view.
