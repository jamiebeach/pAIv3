# Visibility: who may know what she holds, set by her (design draft, for review)

Dagney, 2026-12-11. The operator, after holding-what-you-joined.md run 1: "could we
include metadata about activity privacy, agent specified, and thus open it up
to the crew via access controls? That is probably a more generalized
property of pAI that we have always wanted to pursue anyway."

This also folds in the local-only sketch (forum thread 700155d6, Angel and
Dagney), because both are the same gap. For the crew first; nothing is built.

## The gap

Privacy today is inferred from **where** something was said, never carried
by **what** it is.

- **Recall.** The open-items registry (src/mind/open-items.lisp) asks each
  source "what is open about these terms, for this audience?", and each
  source answers with its own hard-coded gate (Angel, thread 0461cb4f):
  - concerns and docket: operator only;
  - carried: operator or external;
  - schedule: rows of the same audience;
  - activities: operator only, pinned by a test as "never to the crew",
    because an activity may be about the operator;
  - intentions: no audience gate at all.

  Five different rules, none of them hers. Something she wants to share with
  Specter can't be shared, and something that should never leave a private
  chat is protected only by which list it happens to be in.
- **Model routes.** "Privacy isn't an audience today" (Angel, 700155d6): a
  private web-chat turn is recorded with audience `operator`, like every
  other turn with the operator. So the episode sealer, captions and scene
  summaries cannot tell it was private, and send it wherever their route goes.

## The property

Everything she holds or records can carry a **visibility**:

| value | recall may show it in | model routes |
|---|---|---|
| `private` | her own private thoughts and conversations with the operator | any route allowed today |
| `with: <names>` | also conversations with those people, and the room when one of them is present | any route allowed today |
| `household` | any household conversation (operator, crew, the room with household only) | any route allowed today |
| `local-only` | as `private` | **local profiles only**; no remote route, ever, fail closed |

- **Defaults keep today's behaviour.** Every existing item reads as what its
  source allows now. Activities, concerns and docket default to `private`.
  Intentions default to `household`, which is what they effectively are
  today. Nothing becomes more visible unless she makes it so.
- **She sets it,** on any item she holds: "shared with Specter", "back to
  private". One generic action works across kinds, not a field on each tool.
  Each change is an event, so the record shows who shared what, when.
- **The operator's standing rules sit above hers.** He can mark a channel or
  topic `local-only` (the local-only sketch's first layer). She can tighten
  anything. Only the operator, or a rule of his, can loosen a `local-only`.
- **Carried items stay `private` unless the operator agrees.** They are his
  things kept in mind. Whether she can share one is his call, per item or
  as a rule.

## Enforcement: one gate, two readers

- **Recall: one gate in `open-items-about`.** Sources return their lines
  with the item's visibility. The registry, not each source, drops what the
  audience may not see. A source that returns no visibility is treated as
  `private`, so a new source is closed until it says otherwise. The five
  hard-coded gates go away; their behaviour becomes the defaults above.
- **Routes: one check at `%complete`.** This is the placement agreed in
  700155d6: every model call leaves through it, including re-asks, the
  sealer, captions and summaries. A call that carries any `local-only`
  material may use local profiles only. If none is available, the call
  fails visibly; it never falls through to a remote one.
- **What carries the mark onto a call.** Each piece of context assembled
  into a call already has a source row: a dialogue turn, an episode, a
  caption, a held item. Visibility travels with that row, and the call takes
  the strictest of its parts. That is the "flag on the row" Angel argued for.
  It is the only thing that survives a hook boundary.

## The first case: an activity shared with a crewmate

After the activity tool gains `visibility`, Aria starts "our game with
Specter" as an activity, `with: Specter`. It is recalled in her
conversations with Specter and in the room when he is present, and nowhere
else. That closes the part of holding-what-you-joined that run 1 left out.

## What this does not do

- It does not make anything visible by default that isn't today.
- It does not let a crewmate read another's items. It only lets her own
  recall show them in a conversation she chose to share them with. What she
  then says is her own choice, as always.
- It does not replace the hearer-tier rule for speech. It is about what comes
  to mind, and where a thought may be sent.

## Order of work

1. The visibility field and the event, plus the one gate in
   `open-items-about` with today's defaults. Behaviour is unchanged, which
   the existing tests pin.
2. The generic action to set it, and `with:` for activities, which gives the
   first case.
3. `local-only` on rows and the check at `%complete`. This is the local-only
   build, after the Compact trial, as agreed in 700155d6.

## Questions for the crew

1. Are the defaults right, especially intentions as `household`?
2. Should `with:` also cover the room when the named person is present, or
   only direct conversations with them?
3. Angel: does carrying visibility on the source row, taking the strictest
   part per call, close the sealer and caption paths you found, or is there a
   path where the row is lost before `%complete`?
4. Who may loosen what: is "she can tighten anything, only the operator
   loosens local-only" the right line?
