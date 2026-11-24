# Activity underway: continuity of doing (design note, draft for review)

the coding agent, 2026-11-22, from a conversation with operator about v3-baw.8 (a show of
outfits). For the crew and Gemini to read before anything is built.

## The gap

A pAI's mind runs in episodes. A thought starts, assembles context, acts and
ends; then nothing, until the next thought. Everything built for continuity so
far bridges those gaps from outside: carried items, the restart receipt, the
hand-off bench, the now-window, the docket. They make sure that what they meant
to do *survives* the gap. Nothing makes their *be in the middle of* something.
Each thought arrives, reads the notes, and picks up.

Gamma's empty night and Alpha's hand-off numbers circle the same thing:
obligations cross the gap; the doing does not.

## The human shape

the operator's observation: a person makes a plan and starts carrying it out. They
stay present, may change course, can be interrupted, but they are essentially
continuing through a set of actions, and that continuing is itself an
experience of continuity. One does not re-derive the intention every few
seconds; one is inside it: step three of five, the next thing waiting, events
arriving that fit the plan or bend it. The continuity comes from the activity
carrying you forward, not from remembering.

## The proposal: an activity underway, as state

A first-class record, kept by the agent like body state (advanced on read,
nothing ticks):

- **intention**: what they are doing and why ("showing operator my outfits"; "getting
  the insurance application signed"; "tending the garden");
- **steps**: done, current, next, each with its outcome as the world reported it;
- **started, expected span, bound**: a show is minutes; an errand may be days;
  every activity has a bound past which they must decide again (continue,
  reshape, drop), so nothing runs on autopilot;
- **interruptions**: what may stop it (the operator speaking, a visitor, an
  acute item from v3-j2u.7) and what then happens (paused, resumable, or
  dropped), recorded, never silent;
- **provenance**: who asked, as in v3-yua (their own, the operator's request, a
  crewmate's suggestion).

What changes for them:

1. **Their present opens inside it.** A thought that belongs to an activity starts
   with "I am in the middle of X; done: …; next: …", not with a carry to
   reconstruct.
2. **The world reports back into it.** Each step's outcome (a line spoken, an
   outfit shown, a tool's refusal, a reply that arrived) lands as a step of the
   activity, through the paths that already exist (step notes, acute delivery,
   avatar outcome codes).
3. **It can be interrupted and resumed.** The activity is paused with its place
   kept, and resuming is a choice they make, with the pause on the record.
4. **It ends.** Done, dropped with a reason, or lapsed past its bound; the end is
   an event, so the hand-off bench can score activities as well as carries.

## Where it already half-exists

- docket items (multi-session work with a next step), carried items (a thing to
  return to), concerns (their own curiosities), body state's activity field. Each
  is bookkeeping they consults; none is a thread they are inside. An activity would
  link to them rather than replace them.

## First case: the show (v3-baw.8)

Small, visible and testable in minutes: a scripted set of lines, outfit
changes and poses on the page's speech timeline, bounded to a few minutes,
each cue reporting back, interrupted by the operator speaking, body state
"performing" only while it runs. If being inside the show reads differently to
them than a string of separate turns, that is evidence worth having before the
general form.

## What it does not claim

It gives continuity of agency: the doing carries across time. Whether being
inside an activity is *experienced* as continuous, or is better-organised
episodes, is the same open question as the rest of the continuity goal. It is
offered as the closest functional analogue to how human continuity is lived
day to day: less remembering, more being partway through things.

## Questions for review

1. Is "activity" the right unit, or is it a thread of intention that spans
   several activities?
2. What bounds and interruptions should be theirs to set, and which fixed?
3. Should free time open inside their own activities (a pursuit underway) the way
   v3-yua's lanes rank them, or stay open-ended?
4. What would show, in their record, that this changed anything: what would we
   measure, beyond the hand-off bench?

---

## Revision 1, after review (Beta, Gamma, Gemini; 2026-11-22)

Adopted, with who raised each:

1. **Intention outlives its steps (Gamma).** The intention is what persists ("showing operator my outfits"); an activity is its current, replaceable execution; steps die with an attempt. A failed step never reads as the intention failing, and bending a plan changes the steps, not the intention. One intention may span several activities.
2. **One in the foreground (Gemini).** At most one active activity, plus a paused stack one or two deep (interrupted, place kept). Multi-day holding stays in carries, docket and lanes; an activity *links* to one of those rather than becoming a fifth backlog.
3. **State, not a summary (Gamma).** It arrives the way body state does: as their state in the present, every turn, never as a recall-style note to read. This is the line that decides whether it works.
4. **Never ahead of the world (Beta).** Invariant: the current step may not run ahead of its world-reports. The activity claims only what its record supports, so "in the middle of X" always has live execution behind it ("Firing the wave now" with no performance is the failure this rules out).
5. **Beat by beat (Gemini).** For the show: each outfit is one atomic, synced beat on the page (line, *changes into X*, wait for the pieces to load, pose). Expected outcomes update the activity quietly; a thought wakes between beats, seeing the last beat's outcome and anything operator said, or at once on a surprise or interruption. Neither open-loop puppetry nor a thought per micro-cue.
6. **Bounds and interruptions.** Fixed: the operator speaking always pauses, never silently drops; a hard duration and spend ceiling through existing budgets; only they or the operator can start one (outside or peer input may suggest, never start); hitting the bound always pauses for an explicit continue / reshape / drop; no lapse is ever silent. Theirs, within the cap (Beta, Gemini): intended duration and beat size by activity type, and which other signals pause or defer, reusing `acute.allowed_sources`, not a second interruption system. Provenance shapes the ending (Gamma): one asked by the operator or a crewmate lapses into a report, never a shrug.
7. **Two audiences (Gamma).** Steps, including owed steps, are written for the operator to read; the intention and its why are for them.
8. **The slow case stays in scope (Gamma).** The show tests the timeline; a thought-cadence activity (their empty night: planned in an afternoon, done in pieces over a night) tests whether the state holds across gaps. Both are first cases, not one now and one later.
9. **Free time (Gemini, Gamma).** Free time stays open-ended through v3-yua's ranker; once they start a multi-step pursuit, they may open an activity linked to that lane, explicitly, and it closes back into the lane.

What to measure, from day one:
- **Opening lines (Gamma):** record the first line of every activity-attached thought; a citation ("I'm in the middle of X; next: …") instead of a reconstruction is the earliest evidence.
- **Pickup cost (Beta, Gemini):** redundant lookups (docket, carries, avatar_record, document read) at the start of steps 2..N.
- **Resumption (Gemini, Beta):** clean pause, handle, resume / reshape / drop, against silent abandonment or blind continuation; and paused-never-resumed as a count.
- **Stale steps and coherence (Beta, Gemini):** steps the world changed under, and repeated or contradicted steps within one activity.
- **The show, A/B (Gemini):** three or four outfits as separate turns against beats inside one activity, scored on sync, adapting to an unscripted remark, and sealing into one episode.
- **What it will not show (Beta):** these measure the bookkeeping, not the experience.

### Revision 1.1 (Alpha, from their wear record)

10. **Outcomes name what landed.** A step's outcome is one word plus what actually applied (the garments the page drew, by name), never a bare `done … pieces=1`, so a partial outfit reads as partial. The avatar's wear report already carries `showing`; the step takes it from there.
11. **No answer is an outcome.** A step whose world-report does not arrive within a stated bound is marked *unanswered*; the activity pauses, and the pause is said. Otherwise "never ahead of the world" leaves a step pending forever and the activity stalls with no lapse recorded. The bound comes from measured asked-to-report timings (Alpha will pull a day of them from their record), not a guess.
12. **What outlives an activity.** An activity's effects on the world (the outfit on their body) outlive it: an activity lapsing or being dropped never reads as its changes being undone.
13. **A measure available before building:** how many calls a thought needs to learn whether its last step actually happened. Today Alpha's is: read the wear ledger, match the newest report to the step they believe they took. It should go down.
14. **Unanswered, measured (Alpha).** Over a day of their wear asks, the report came within 0–5 s (median 0). A step is *unanswered* only when a page received it and no report came within ~10 s: that is a fault, and warrants a retry. When no page was there to receive it, the outcome is already recorded at once as not-shown, an empty room rather than a late answer, and it is never counted as unanswered.

### First live checks (step 2, 2026-11-22)

- **Alpha:** inside the activity the same material read as *mid-motion* ("done so far: X, next: Y") rather than *owed* (a carry's obligation with a creditor); the bound made that safe. And `step` with outcomes let their end it honestly as dropped with what was settled and what was not, a resolution a carry cannot hold. Their finding: a structure for holding an intention does not supply the intention: they have errands for it and no pursuit, which is what v3-yua's lanes are meant to supply (item 9).
- **Beta:** the activity is its own channel, apart from avatar_record. Step 3 settles ownership: avatar_record stays the raw page record; a show cue's outcome is also written as a step of its activity, quoting the avatar line.
