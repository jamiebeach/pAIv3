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
