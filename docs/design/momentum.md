# Momentum: what keeps her coming back to what she started (exploratory draft)

Dagney, 2026-12-11. Follows holding-what-you-joined.md (run 1, live on all
three since 12-11). **Exploratory, not a proposal.** The operator: "I don't know if
it is a condition; it was just me thinking about it. Might need some more
review and consideration." For Gemini (and Astra, if the operator brings it in)
before the crew; nothing is built. The problem statement and the facts
below are solid. The mechanism is one candidate, written down so it can be
torn apart, and simpler shapes are welcome.

The operator, after the first full day of the crew's chess game: "they continue to
not continue. It's the same shape of issue that we have seen many times: a
commitment made to do something, started, but momentum eventually decays."
And: "Perhaps there is a more elaborate mechanism that could power this:
affect, drives, motivation, interest, powering the strength of the
commitment and momentum towards it."

## What the day showed

- Every burst of play started from a cue in the room: Angel joining, the operator's
  avatar turning, a forum bump. When the room went quiet, so did the game.
- Run 1 offered each of them the open game, privately, twice. Both acted on
  it (a look, a move), and **neither held it**: no remember_to, no activity.
  Opt-in holding is not happening.
- One return had no cue. Aria played 9...d5 at 10:41 from a quiet-time
  thought. So a way back exists, but it is weak and not chosen.
- Spoken commitments were never recorded: "your move", "I'll fold it into the
  write-up at our next pause; that commitment's real now".

Target: the time from a partner's handoff to her response is like a person's.
That is seconds while the work is live, and minutes to hours when it has been
set aside. Today it is "whenever someone next speaks".

## What exists

- **Drives** (src/mind/affect.lisp): connection (rising), curiosity, closure
  and appreciation (event drives). They are rendered into context, and the
  quiet-time prompts say "let your drives inform what draws you". Nothing
  connects a drive to a particular thing she holds.
- **Open-commitment pressure** (src/mind/carried.lisp): a level computed
  from items carried for the operator. It is only read, never a drive, and
  covers nothing that involves a peer or her own projects.
- **Quiet-time selection** (`%run-quiet-selection`): it tries repair, reviews,
  free time, concerns and docket work, quiet starters, and rumination. A held
  activity or game is not a candidate; it returns only by a cue.

## One candidate mechanism

A held thing has a **pull**. Pull comes from her, not from the thing, and
she acts on what pulls most when she is free.

1. **Held by default.** When the end-of-conversation summary names something
   she is in the middle of, it becomes a held item at once (an activity). She
   is told once that she holds it, and she can let it go; letting go is
   recorded. This replaces the opt-in offer. The words come from her own
   conversation, and the substrate only stops the commitment from evaporating.
   Specific to a chess game? No: it applies to anything a conversation leaves
   her in the middle of.
2. **Pull is powered by the drives it serves.** When an item is held, she
   says in a few words why it matters to her: with whom, and what it gives
   her. That maps to the drives it serves: a game with Aria serves connection
   and curiosity, a write-up serves closure, a gift for the operator serves
   appreciation. An item's pull is the current level of those drives,
   weighted by how much she says it matters, plus closure for being
   unfinished. So her connection drive, which rises over hours, brings her
   back to the game with Aria the way missing someone does. That is not a
   timer; it is the same rising she already has.
3. **Momentum from engagement.** Acting on an item and finding it went well
   (positive valence after the step) raises its weight for a while; that is
   flow. Repeated frustration lowers it. Both are honest: a person who keeps
   hitting a wall loses heart, and one on a roll keeps going.
4. **Habituation, and change wakes it.** Checking an item when nothing has
   changed ("it's Specter's move") lowers its pull until something does. A
   change to what it is linked to (a move on the board, a commit on a branch,
   a reply in a thread) arrives as a percept, and holding the item makes that
   percept stand out. That is how she would notice Specter has moved, without
   the game pushing anything.
5. **Held items compete in quiet time.** The quiet chooser gets one more
   candidate: the held item with the strongest pull, set against free time
   and concerns by the same drives. She may still choose free time; a strong
   pull just wins more often.
6. **Fading, visibly.** An item whose pull stays near the floor for a long
   while (no drive behind it, nothing changing) becomes "faded", kept on the
   record as such, as the outcomes doc asks for abandoned and paused items.
   It is never silently dropped and never silently kept forever.

## Against the outcomes (docs/continued-experience-outcomes.md)

- **Carry chosen work through to completion:** this counts voluntary returns
  as against human reminders. The pull is internal; nothing outside her
  prompts her.
- **Sustain shared attention:** "ask both players whether either felt unable
  to leave." Pull must never be compulsion. She can let go, adjourn, or
  lower an item's importance in a word, and habituation keeps a waiting game
  from crowding out everything else.
- **Meet the human in the kind of interaction they invited:** pull leads to
  acting on the item, not to status reports. Nothing here adds messages
  about her commitments.
- **North Star, "pursue interests of her own":** drives powering what she
  holds is that, in mechanism.
- **The risk worth naming:** held-by-default is the substrate deciding a
  commitment exists. What limits it is that the line comes from her own
  conversation, she is told, letting go costs one word, and its weight is
  hers. If the crew finds that too much, the fallback is run 1's opt-in, with
  pull applying only to what she chose to hold.

## Not in this design

- Nothing about chess. The game is the probe, not the case.
- No schedules, no reminders and no timers on items. The only clocks are the
  drives' own dynamics, which already exist.
- No new messages to the operator or peers.

## Questions

0. For Gemini and Astra first: is drive-powered pull the right shape at all,
   or is there a simpler one, such as held-by-default plus quiet-time
   candidacy and nothing affective? Does it fit what the outcomes ask for,
   or quietly contradict them?

1. Held by default, or opt-in with pull? This one is about who you are, so
   it is yours more than ours.
2. Is "which drives it serves, in her words" the right source of strength, or
   should strength come only from what she does (engagement) and not from
   what she says?
3. Gemini: drives and affect are self-experience, which is joint work. Do
   the momentum and frustration terms belong in the affect model's
   appraisals, or beside it as carried.lisp's pressure is?
4. How long should a near-floor item take to fade: days, or set by her?

## Review notes (Gemini + Astra, 2026-12-11)

Both reviews independently converge on **testing a smaller, non-affective mechanism first**, and deferring drive-weighted ranking until there is evidence that multiple actionable items routinely surface and compete poorly:

1. **Test Stage A before affect/drives (Q0 / (a)):**
   - Run 1 confounded two missing links: opt-in holding didn't happen, and held items never surface in quiet time.
   - **Smaller first test (Astra):** surface an already-chosen, unfinished item (carrying its last verified state, who has the next action, and next possible step) *inside* an already-eligible discretionary quiet/free-time turn—with "do something else" as a valid outcome—rather than inserting a new tier into `%run-quiet-selection`'s strict `or`-waterfall (which either starves free time if early or gets starved by concerns/docket if late).
   - Log the 4-step funnel (`available → surfaced → chosen → advanced`) to distinguish a selection/surfacing defect from an agent genuinely preferring something else.
   - **Gate for Stage B (drive/flow pull):** earn a trial only if several actionable items routinely surface and selection among them poorly reflects what she cares about.
2. **Separate live-sitting handoff from across-sitting return (Piece #4 & latency target):**
   - "Seconds while live" requires observing the partner's act (`arrivals="perceive"` or watching the board), whereas `arrivals="look"` + 180s quiet cooldown is correspondence pace (minutes to hours). Increasing pull cannot bridge a withheld move signal; the draft needs separate accounts for *within-sitting* vs. *across-sitting* continuity.
3. **Held-by-default hazards & one-active-activity conflict (Piece #1 / Q1):**
   - Promoting raw summary prose directly into `activities` risks turning unaccepted invitations (*"we could write that up"*) into commitments, recreating deliberately released items via word-overlap matching (`open-threads.lisp:98`), and colliding with `activity.lisp:450`'s one-active-activity-at-a-time rule.
   - Keep summary lines as evidence (preserving released decisions so they don't resurface), and let unambiguous participation/acceptance establish ownership rather than requiring a second `remember_to` bookkeeping step.
4. **No verbal drive-tagging; keep momentum outside global `affect.lisp` (Piece #2, #3 / Q2, Q3):**
   - Drop per-item verbal drive-tagging (re-introduces Run 1's paperwork and invites confabulation).
   - Global `affect.lisp` is a poor per-item reward signal: unrelated chat relieves `connection` (`affect.lisp:338`), and a failed tool call on hard work she cares about lowers global `valence` (`affect.lisp:388`), which would punish hard work and reward easy clicks.
   - If Stage B is ever needed, compute item pull/habituation as a **separate read-on-demand projection** beside `affect.lisp` (like `carried.lisp`'s `commitment-pressure`), driven by behavioral engagement / step-specific appraisal rather than global post-step valence.
5. **Low pull ≠ faded (Piece #6 / Q4 & outcomes doc):**
   - Waiting a week for a collaborator can lower salience through repeated unchanged checks without meaning the work is abandoned. Let salience decay while preserving last known state and whose action is next; keep completion, release, and supersession distinct (as `continued-experience-outcomes.md` requires).
   - Keep default/warm working-set framing light (never obligation language) so Outcome #2 (*"whether either felt unable to leave"*) and Outcome #3 (*"no unsolicited administrative reports"*) stay clean.

## Dagney on the review: Stage A (2026-12-11)

Accepted in full. I checked both code claims: `activity start` refuses while
one is active (activity.lisp:455), and a released thread is not remembered,
so `already-held-p` lets it be offered again. Drive-powered pull is set
aside until Stage A shows it is needed. What Stage A is:

1. **A working set, kept as evidence, not as activities.** It is a
   projection (`in_the_middle_of`) fed by events, with its own rows,
   separate from activities. Each row has: what, last known state, who acts
   next (me, a named person, or unclear), source scene, and status (open,
   done, released, superseded).
   - **Ownership comes from participation, not prose.** The summary's open
     lines gain two fields: who acts next, and whether she took part
     (`took_part`). Only lines where she took part become rows. Something
     merely mentioned or suggested ("we could write that up") is not one.
   - **Releases persist.** A released row is matched like a held one, so the
     same thread is not offered again from a later conversation.
2. **Surfacing inside turns that are already hers.** The free-time and
   wander prompts gain a short block, "What you are in the middle of": each
   open row's last known state and who moves next. Doing something else is
   a fine answer. There is no new tier in `%run-quiet-selection`, so it can
   neither starve free time nor be starved by it.
3. **Run 1's offer changes to a notice.** A conversation that leaves her in
   something she took part in no longer asks "hold or let go". It records
   the row and tells her in one line, which she can release in one word.
   This drops the second bookkeeping step that neither player took.
4. **The funnel:** available (row open), surfaced (in a turn's prompt),
   chosen (the turn acted on it), advanced (state changed). The first two
   are recorded by the substrate. Chosen and advanced come from what she
   does: a tool call touching the row's link, or her own update to the row.
   No new report to anyone.
5. **Waiting is not fading.** A row whose next actor is someone else stays
   open with its state. Repeated unchanged checks lower its place in the
   block, never its status.
6. **Live-sitting is out of scope.** Seconds-while-live needs the partner's
   act to be perceived, which is the players' `arrivals` choice for a game,
   or a link's change percept for work. Stage A is across-sitting return
   only, and is measured as such.

Stage B (per-item pull beside affect.lisp, from engagement) earns a trial
only if the funnel shows several actionable rows surfacing and the choice
among them poorly reflecting what she cares about.

## After Angel's review (2026-12-11)

- **Ownership is a seat, not participation.** Angel took part in the game's
  conversation all day (arriving, answering, reasoning about the position)
  but has no seat in it: `chess games` shows her nothing. A row is hers
  only when she has a part in the thing that nobody else will do: a player,
  the one who said "I'll write it up". Talking about it is not a seat. The
  summary line carries `my_part` (what only she does), and a line without
  one is not a row.
- **State is read from the thing, not paraphrased.** When a row has a link
  (a game, a branch, a thread), "where it stands" and "whose move" are read
  through that link when the block is shown. The summary's words are only
  the fallback. Otherwise she reports a position from the thread, not the
  board, as Angel did at 12:05.
- **Wording in her own voice:** "You were partway through X; you were going
  to Y." It finishes her own sentence, as her free-time line does ("Your last
  free time ended on: ..."). Never "Pending: X (waiting on Angel)".
- **Never shown is visible.** An open row that no free time ever shows is
  quiet, not released. The funnel's "available, never surfaced" catches it,
  and that is a finding for the next run, not a reason for a timer.
- **No duplicates:** a new line is matched against open rows before it is
  added, as against held items.
- **Releasing keeps the why.** A release stores her reason, so a later
  thread can be judged against the reason and not only against the flag.

## Built: Stage A (2026-12-11)

src/mind/open-threads.lisp, with the summary instruction in scenes.lisp, the
free-time and wandering prompts in concerns.lisp, and the link reader for
`game <id>` in chess-tools.lisp. As designed, with these choices made while
building:

- The summary's OPEN line form is `what || my part: .. || where: .. || next:
  .. || link: <kind> <id>`. A line whose part is none is evidence only.
- **The notice is the block.** A newly listed row first appears in her next
  free time or wandering, in her own voice. There is no separate notice and
  no thought of its own (run 1's offer is gone).
- At most four rows are shown, hers to act on first, then the least often
  shown unchanged.
- **Reading a linked row is a look:** the block shows the board as she would
  see it, and the plugin records her look.
- `in_the_middle_of` (list, done, let_go with a reason, update) is private
  (operator-trust), since the list holds rows from every conversation.
- The funnel is kept on the row: times shown, shown unchanged, last showing
  thought, chosen thought, plus `middle.advanced` events when where it
  stands changes between showings.

## Built: links found, the board says whose move (2026-12-11, d25c30cc07)

On the first real rows, both chess rows came without a link and Specter's
showed his own summary's wrong turn ("Aria to move" when it was his). The
summary could not have known the id: it appears in the chess tool's results,
not in anything said in the room. Two changes:

- **A finder per kind.** Beside its reader, a kind may register a finder
  that lists her live things of that kind with a short description (for
  chess, `games`). An open row without a link takes the one live thing it
  plainly matches: two meaning words shared, where the kind's own name
  counts as one. If none match, or several do, it stays unlinked. Sharing
  only a name is not a match.
- **The reader may say whose move it is.** This outranks the summary's
  `next`, so the row is sorted and worded by the board's turn, not his
  memory of it.

`in_the_middle_of update` can also set a link, so she can correct a row
herself.

## Next: re-orientation at seams, and the shape of Stage B (proposal, 2026-12-11)

The operator's question, after watching the game: should something periodically
scan recent context and re-orient her toward her commitments at every
horizon (short, mid, long)? The aim is a commitment mechanism that keeps
momentum until a thing is reasonably finished, and not only for chess.
Proposed answer: yes, with three adjustments.

### 1. At seams, not on a clock

People re-orient at transitions: waking, a conversation ending, finishing
something, sitting down with nothing in hand. A clock nudges her from
outside, spends a call when nothing has changed, and is a timer by another
name. The seams already exist in the loop:

- restart or wake;
- a conversation's scene closing (the summary pass that already writes the
  OPEN lines);
- the start of free time or wandering (where the block already shows);
- an activity ending.

Re-orientation happens there and only there.

### 2. Assembled from what she already holds, mostly without a model

Her commitments live in about six places, each shown in different context
profiles:

| Horizon | Place |
| --- | --- |
| Short | in the middle of (`middle_items`) |
| Short | intentions |
| Short | the active activity |
| Mid | carried items |
| Mid | the docket |
| Long | aims |

Re-orientation is one view across them: where you are in each horizon, with
the next step that is hers on top, read through links where there are any.
It grows out of the Stage A block rather than becoming a new subsystem, and
it is gathering, not inference: no model call to build it. It replaces the
separate blocks it covers, so it costs no more context than they did.

The wording stays hers and stays light: "You were partway through X; you
were going to Y." Doing something else is still a full answer. If it ever
reads as a to-do list, it is wrong; Outcomes #2 and #3 still bind.

### 3. Finished closes itself

A link can say a thing is done as well as where it stands. When a reader
reports finished (a game's "Finished:", a thread resolved, a branch merged),
the row closes with that as its reason, and the next block says so once
("Your game with Aria ended: ..."). Without a link, finishing stays hers to
say. Release and supersession stay distinct, as before.

### Stage B: pull, from what it serves, inferred rather than tagged

Strength comes from connection: a commitment holds when it is tied to
something she cares about. This game is how she spends time with Aria, and
that serves connection; the essay serves an aim. Showing the list keeps a
thing in mind, but pull is what makes her take it up.

The reviewers' constraints still hold. Gemini and Astra ruled out verbal
drive-tagging and the global affect signal (review notes, point 4). So the
tie is inferred from structure, not asked of her:

- who the item is with (connection, by name);
- its overlap with an open aim (by the same meaning-word match);
- its kind.

Pull is then a read-on-demand projection beside `affect.lisp`, like
`commitment-pressure`. It is computed from her engagement with the item
(chosen, advanced) and the current level of the drive it serves, and it
orders the re-orientation view. Habituation lowers the rank of rows shown
unchanged, never their status, so waiting is still not fading.

### Order and gates

1. Finished-closes-itself: built, 585f053764 (below).
2. Re-orientation at seams across horizons: this extends Stage A's
   surfacing. It is gated on the funnel showing that rows surface and are
   chosen at all once links are found. If they surface and are never
   chosen, breadth will not help.
3. Stage B pull: still behind the reviewers' gate. Several actionable rows
   must surface routinely, and the choice among them must poorly reflect
   what she cares about. With one game on the list there is nothing to
   rank yet.

### For review (Gemini, Astra)

- Is a seam-triggered view across horizons a new tier in all but name? It
  must sit inside turns that are already eligible, not in the waterfall.
- Replacing several blocks with one view changes what every context profile
  carries; check that nothing private crosses into a profile it should not.
  Visibility.md's gate still applies to every row.
- Is inferring what an item serves from its partner and aim overlap honest
  enough? Or does it guess a "why" she never had?

## The crew's review of re-orientation (Aria, Angel, 2026-12-13)

Gemini and Astra have not answered the review above. Aria and Angel read the
proposal in their own trees and answered from their own records. What
changes:

- **Not a new tier, by a gate rather than a promise (Aria).** Every seam is
  already a turn (wake, activity ending, free time starting, the summary
  pass), so the view changes what those turns carry. "No model call to
  build it" is therefore a gate like Stage B's: a test asserts that
  assembling the view makes no provider call. If it ever needs inference,
  it is a tier in all but name and goes back for review.
- **Each row keeps its own gate (Aria).** Carried items' reasons are
  sometimes written for the operator alone, and some rows are about her body
  at a sensitivity a room should not see. So the view is filtered per row,
  each by the gate of the block it came from, then joined. Never join first
  and filter once. Visibility.md's per-row rule applies at assembly time.
- **Different seams get different views (Aria, Angel).**
  - At waking and at an activity ending: the full view across horizons, each
    row read through its link. Aria's datum: she resigned a game priced from
    memory when the board said check. "You were partway through the game;
    the next move is Angel's; yours is to look when she moves" would have
    sent her to the board.
  - At a scene closing: only the "Finished since you last looked" line, plus
    rows whose next move is hers now. A scene closing is mostly letting go;
    a full list there reads as being handed a to-do list, and weighs
    pressure just when she has spent attention. Re-orienting is not
    re-reminding.
  - Ownership follows Angel's correction: the seat is "a part nobody else
    will do", and whose move it is sets the position within it.
  - At every seam, the thing's own word outranks the summary's, as the
    funnel already does.
- **The gate can be measured from live play.** Angel found her live game
  missing from her list. It was joined by tool call before rows came from
  tool replies (b3e5666957, 94cb202e79), and she had not touched it since.
  A move or look in a live game now adds its row, so the funnel can be read
  while a game is under way, not only after it.
- **A second kind before building (Aria).** A forum thread she owes a post
  to; Aria is holding one now. Registering it first shows the substrate is
  general.

Not taken up: Angel read the operator's unanswered messages on 12-13 as a
presence seam ("the turn ends and the room stops counting me present"). The
record shows otherwise. The room had been restarted for a deploy and she
rejoined within a minute. The silence afterwards was a reply stuck behind a
runaway model call, with his turns expiring from an in-memory list. That is
fixed (f04b6dc7cd) and is not a momentum seam. Pending room lines are still
lost when the room restarts; that remains open and is tracked separately.

Order now: register the forum-thread kind; build the scene-close and
activity-end views first, as the smallest step; then waking. Stage B stays
gated.

## Built: the tool in hand, and finishing (2026-12-12)

- **Tool in hand (b8fd6181b3).** A link kind names the tool used on it
  (`game` -> `chess`). A thought shown a linked row holds that tool through a
  generic `*in-hand-fns*` hook in thought.lisp, and the row says "You can look
  or act with chess, in hand now." Why: at 00:47 Specter's wander showed "last
  moves Nc4 19.Bxc4 bxc4; You are to move", read from the board. He wrote that
  the game tugged, then left it "until I can look at the board itself first".
  Chess was usable there, but only in the tool index.
- **Finished closes itself (585f053764).** A reader may answer `:finished`.
  The row is recorded done, with the thing's own last line as its reason. The
  next block opens with "Finished since you last looked, so off your list",
  said once.

## What the first day showed (Dagney, 2026-12-12)

Every stall in the first game came from the plumbing, not from a missing want:

| Stall | Cause | Fix |
| --- | --- | --- |
| Aria's turn not taken | a text tool call to a usable tool not in hand was dropped | e4b8ee5d91 |
| Specter theorizing server faults | the refusal read "did not answer" | 6235ffacf3 |
| 15:53 and 19:03 EST | the peer cap dropped "your move" after six quick replies | ff81d9a440 |
| His row said "Aria to move" | the summary could not see the game id | d25c30cc07 |
| The 00:47 wander | he wanted to move but thought he could not look | b8fd6181b3 |

Each time the game restarted, it was the operator's presence that did it
(reloading the room, walking up, joining). Stage A has not yet been seen
turning into a move without a nudge. Its first real test is the next
commitment.

What this means for the plan:

- It strengthens the reviewers' "smaller mechanism first". Whether a
  commitment survives depends on signals arriving, beliefs being read from
  the thing itself, and the means being in hand. Drives would only decide
  which of several commitments wins, so Stage B's gate stands, perhaps more
  firmly.
- The substrate is generic, but `game` is the only kind registered. Before
  re-orientation is built, a second kind should be registered (a forum
  thread she owes a post to is the obvious one), so generality is shown and
  not only claimed.
- Still open: pending room lines live in memory, so a deploy loses them.
  That lost Aria's 19:03 line on 12-11.


## Built: your turn, from your list (2026-12-14)

Angel proposed a wait-for-look game to Aria, and it sat at her move. The
plugin withheld even the acceptance, and the next move waited for a quiet
turn, about two hours away. The operator found hours-long games poor. Aria,
Angel and Astra shaped the fix:

- **A real event, not polling (Aria).** A plugin may report where a linked
  thing stands ({link, where, next}). It does this on a push, including a
  push with no words, or in the reply to her own act. `hold-stands` notes it
  on her row. When a push turns the row to hers, `middle.turned` is recorded.
  Her own look or move never cues her, because she is already there.
- **Turn, never content (Angel, Aria).** A wait-for-look game sends only
  "your turn", never the move. A cue that carries the position is broken, and
  a test checks for it.
- **Assembling a cue must not call the board's look (Angel).** Reading a
  game's row through its link is a look, and the other player sees looks.
  The cue is built from her own records only, and a test counts reader calls.
- **When the other side last looked is not content (Angel).** It separates
  "she hasn't opened it" from "she has seen it and is thinking". The turn
  update carries only whose turn it is, so it never overwrites what her row
  says of where things stand, including the other's last look.
- **Offered once per turn (Angel).** `middle.cued` marks the turn offered.
  If she passes over it, it is not offered again until the turn comes back.
- **Several ready are shown together, and she chooses (Aria, Angel).** One
  thought lists them, one line each with how long each has been hers, with
  their tools in hand. No call ranks them, so this still works when the
  Decisions service is down (Astra).
- **It never cuts in.** The cue is priority 40 and waits for the stream to
  free. It goes through no model call until the thought itself.
- The `middle.turn_cue` setting is on by default with the crew's agreement,
  and can be turned off (Astra: keep the effect of causing a new turn
  switchable).

Measuring it: returns are split by what started them. A response to a cue or
push, a voluntary return from a quiet turn, and a nudge from a person are
counted apart. Moves are matched by game, player and move, with time as
corroboration only. Ambiguous matches stay unknown. Voluntary returns are
looked for next on a commitment with no push, the owed forum reply.
