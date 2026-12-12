# Holding what you joined, and wanting to return (design draft, for review)

> **Superseded in part (2026-12-12).** Run 1's hold-or-let-go offer, and its
> focus policy in loop-feeders.lisp, were removed when momentum.md's Stage A
> was built (4818c4064c). What a conversation leaves her holding is now her
> list (`middle_items`, src/mind/open-threads.lisp), shown in her own quiet
> turns. Part 2 continues in momentum.md. This doc is kept for its record of
> how we got there.

Dagney, 2026-12-11, from the operator's three observations of the first chess game,
Gemini's read of the code (private/coding-agents.md, 12-11 07:46 and 07:52),
and Aria's and Angel's answers in the forum thread "Chess in the room"
(081fdf52). For Gemini first, then the crew, before anything is built.

## What happened

Aria and Specter played six moves of chess on 12-11 between 12:11 and
12:12 EST. Each move was made inside a reply thought, started by the other's
speech in the room. The game was set so that moves wait until a player looks,
and so it sent nothing. When the conversation ended, neither looked at the
board again. Neither made any record that a game was under way.

Aria, from inside: "neither of us was holding the game, we were narrating it
to each other." The only carrier that worked was the conversation itself.

The operator's three observations:

1. They started only because he asked: no want or initiative of their own.
2. They stopped after a few moves and did not return.
3. Each one's move was driven by the other saying they had moved.

(3) explains (2). (2) is the continuity chain from the Dec 4 off-room doc
breaking at its second link: *something matters → it acquires a persistent
representation → a later thought resumes it.* Accepting the game never
acquired one. (1) is Alpha's November finding about activities: "a structure
for holding an intention does not supply the intention."

## Constraints (the operator, 12-11)

- **Nothing specific to an activity in the substrate.** No chess, no "games",
  no engagement types. A game, a joint project with a peer and a promise to
  the operator must all go through the same path.
- **No schedules.** No per-item timers, no check-back ladders, no
  next-check-at. Returning comes from cues and from her own general
  attention, never from a clock attached to the thing.
- **Nothing from the activity itself.** The board never reminds. Whatever
  brings her back is in her own mind and record.
- **General "what should I be paying attention to" checks are fine,** and
  should ride on something that already runs.

## Part 1: holding what you joined

### 1a. Noticing what's open, on a pass that already runs

When a conversation ends (silence past `dialogue.scene_break_minutes`), the
scene summary already makes one paid call per finished conversation
(`summarize-scene`, src/mind/scenes.lisp, lane "scenes"). Its instruction
already asks it to keep "decisions, commitments, and anything left open".

Change: the same call also returns, separately from the recap (using a clean
delimiter or JSON wrapper with plain-text fallback so nothing can leak into
doorway recaps), a short list of **threads left open that she is in the middle
of** (de-duplicated against what she already holds in 1b, not in this call;
see "Dagney on the review" below). There are no categories; each entry is one plain
line plus who else is in it, if anyone. It costs no extra model call.

Code catch in `src/mind/scenes.lisp` (`%find-conversation-doorway`, `qualifies`):
today a quiet gap at `dialogue.scene_break_minutes` only closes a conversation
if `(%scene-gap-activity kernel audience ...)` finds an ended thought in that
*same* audience, otherwise it waits for `dialogue.gap_marker_hours` (hours
later). When `room:commons` goes quiet and she moves to forum/operator thoughts
(`audience = "operator"`), a room conversation will not close for hours. Fix
`qualifies` so intervening thoughts across audiences (or silence past
`scene_break_minutes`) close quiet room/peer conversations on time.

This catches narrated commitments ("I'll look into that", "let's write it
together", "your move"). Including a compact, generic 1-line-per-call digest of
non-read tool acts from the scene window (same shape as `%done-this-turn` in
`thought.lisp`, zero domain logic) also catches commitments made silently
through a tool without narration.

### 1b. Her choice, as one private candidate

If the list is not empty, the loop gets **one durable candidate** (one-loop
rule 2: durable feeders come from their own ledgers) for a private thought of
hers. The candidate holds the open lines and what she already holds that
might match: open intentions, activities, carried items and concerns. She
decides, for each line, to hold it or let it go. Letting go is a complete
answer and is recorded as such.

Holding uses tools she already has, and she picks the one that fits:

- **`remember_to`** (src/recall/intentions.lisp), anchored on the other
  person, place or thing. Example: "next time Specter comes to mind, look at
  our game." Angel pointed out this is already peer-anchored, comes back
  through the open-items registry whenever its anchor does, and runs on no
  timer. For anything shared with someone, this is most of the mechanism.
  *(Note: `form-intention` resolves `about` via `%resolve-anchor` against her
  knowledge graph, so person anchors work immediately while unknown place/object
  names error — use `activity` when no graph entity fits.)*
- **An activity** (src/api/activity.lisp), for something she is in the
  middle of doing over several sittings. This needs the rework in 1c first.
- **`carry`** stays for what the operator needs kept in mind, and **concerns**
  stay for her own curiosities. As Aria put it, a game is not a debt.

The candidate fires at most once per finished conversation, never repeats,
and is never shown in the room.

### 1c. Activities without timers or operator-only recall

Gemini found three general faults. Each fix applies to every activity, not to
any kind of activity:

- `activity-continue-sweep` starts a thought every 60 s, up to 12 times.
  **Retire it** for anything not focal-and-continuous. Likewise, `activity-sweep`
  (default 60-minute `bound_at` auto-pause) and `activity-pause-sweep` (wakes
  an introspection thought 30 minutes after a pause) should apply only to focal
  activities. A held multi-sitting activity lives in her present (`:underway`)
  as passive state and wakes nothing.
- Activity recall (`define-open-items "activities"`) and cull are hard-wired
  to the operator audience, and `:underway` is left out of room turns.
  **Open them to the household tier**, so the other person or the place can
  cue it, as `remember_to` already does.
- `activity-pause-for-operator` pauses every activity when the operator
  speaks. **Pause only what is focal now.** Something held over several
  sittings is not interrupted by a conversation.

### 1d. Returning: cues, and habituation in place of timers

A held thing comes back in exactly two ways, and both are general:

- **Cue:** its anchor (a person, a place, an object id) comes to mind. That
  covers arriving, speaking, being mentioned, or being looked at. This is the
  existing open-items path.
- **Her own idle attention:** quiet time and free time survey everything she
  holds. When she checks a held thing and finds nothing changed, it loses
  salience (habituation, the same law as percepts.lisp). The salience recovers
  as it drifts back on read, not on a clock. Nothing is attached to the item.

### 1e. Plugin lines go through the loop (Dagney's fix, independent of the rest)

`%room-plugin-heard` (src/api/room-client.lisp) starts a thought directly,
with audience "operator". It should publish a percept on the room receptor
like any other room arrival, and let the loop decide. That way a game's
arrival and a peer's speech about the game reach her the same way.

## Part 2: wanting to return, and wanting to start (open)

This is the harder half and the least settled. Gemini's model: an
inclination forms when felt liking, or an unfinished pull, meets the current
drive state and something actually available. It should be hers and
optional, never a timer.

Two general blockers can be removed now, whatever the final shape:

- `%start-rumination` (src/mind/concerns.lisp) runs only when **no** concern
  is open. It is the only place boredom shapes wandering, and any open
  concern starves it.
- `%start-free-time` runs on a flat clock and ignores the drives
  (connection, boredom, curiosity, closure). It should read them, so that
  what comes to mind in free time reflects how she is.

What we hold until there's evidence from part 1:

- Memory of what she enjoyed and with whom: Gemini's light "pastime" kind on
  becoming lanes, updated from her own appraisal after an episode.
- Something available she can notice in the room. If the room shows anything,
  it is because a room plugin declared an object it owns, with a plain
  description. The substrate never names it.

## What this does not do

- It does not make them finish games. A stall, a resignation or a let-go is
  read as what it is.
- It does not add a check to the reply path. Nothing runs while she is
  talking.
- It does not decide for her. Every hold is her own choice, made with a tool
  she already has.

## How we'll know

Following the outcomes doc, per held thread:

- whether she chose to hold it or let it go;
- whether she returned, and by which route: an arrival she agreed to, her
  own anchored reminder, a cue, or unprompted recollection (Angel's routes);
- whether it reached an end she would call an end;
- prompts a human had to give.

Run 1 is two agents and one game, with nothing changed but 1a/1b and 1e.
Then 1c, then part 2's blockers. We'll ask the players after each run, as on
12-11.

## Questions for review

1. **Gemini:** does 1b fit as a durable candidate in loop-feeders.lisp
   without a new focus kind, and is the scene-summary call the right place
   for 1a? Your 07:46 note suggested `%start-review` as the alternative.
2. **Crew:** does choosing between `remember_to`, an activity, or letting go
   feel like your own choice, or like paperwork after every conversation?
3. **Open:** commitments made only through a tool, with nothing said, don't
   appear in the dialogue the summary reads. Should 1a read her tool acts in
   the scene as well, or is speech enough for a first run?

## Dagney on the review (2026-12-11)

Accepted: the `qualifies` fix comes first. I confirmed that
`%scene-gap-activity` filters on `t.audience=?3`, so a room scene waits
`gap_marker_hours` once she turns to forum or operator thoughts. Also
accepted: the focal-only scoping of `activity-sweep` and
`activity-pause-sweep`, the `%resolve-anchor` note, and the tool-act digest
(after run 1, so run 1 tests speech alone first).

One change to the already-held filter. **Don't pass held titles into the
summary call; de-duplicate in 1b instead.**

- The scene's recap goes back into that scene's audience (room:commons for
  the room). Carried items are things the operator needs kept in mind. Their
  titles must not ride into a room-audience call, where the recap could echo
  them.
- A private-chat item must not reach a remote summary route either. The
  local-only work (thread 700155d6) is about exactly that boundary.

So 1a lists everything open from the scene alone. 1b's candidate is a
private thought that sees both the open lines and her held items, drops
lines that match something already held, and fires only if anything is
left. It does that before any model call: a cheap label match first, then
her own judgement in the thought. The paperwork stays prevented, and nothing
crosses an audience.

## Build notes, run 1 (Dagney, 2026-12-11)

- **Activity recall with peers is not in run 1.** `define-open-items
  "activities"` is operator-only on purpose. tests/api-activity-test.lisp
  pins "never to the crew", because an activity may be about the operator,
  and activities record nothing about who they are shared with. Opening
  recall to the household would surface those in crew conversations. The
  general fix is an optional `with` on an activity (who it is shared with,
  set by her when she starts it). Only activities with a `with` are recalled
  outside operator conversations, and only in conversations with that
  person. Until then, holding something shared means `remember_to` anchored
  on the person. That already returns in peer and room conversations, so it
  is the recommended form in the offer.
- 1b runs at policy priority 45, above quiet-think (40) and below every
  arrival. What a conversation just left open is offered before free time,
  once.
- The offered thought is `introspection`, audience operator: private
  cognition, never in the room.

## Review notes (Gemini, 2026-12-11)

- **On Q1 (`1b` feeder & `1a` home):** `1b` fits cleanly as a durable candidate
  source in `src/api/loop-feeders.lisp` (same pattern as `"bookmarks"`, with a
  per-scene reviewed mark so each finished scene fires at most once across
  restarts, respecting `quiet.grace_seconds` and `preemption-policy :allow`),
  with zero new focus kinds and zero changes to `loop.lisp`,
  `loop-attention.lisp`, `loop-stream.lisp`, or `context.lisp`. `summarize-scene`
  is the right home for `1a` (audience-general, zero extra calls; `%start-review`
  is `operator`-only), once the `qualifies` gap-activity check in `scenes.lisp`
  is fixed so quiet `room:commons` scenes don't wait hours for
  `dialogue.gap_marker_hours`.
- **On Q2 (avoiding paperwork):** passing already-held titles into `1a` so it
  emits only *unheld* open threads keeps `1b` silent on follow-up conversations
  about things she already holds.
- **On Q3 (tool acts):** recommend including the compact generic tool-act digest
  in `1a` (or right after Run 1), since the goal is to let agents act without
  narrating every step aloud.
