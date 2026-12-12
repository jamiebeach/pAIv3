# Memory fading: what you didn't choose to keep comes to mind less

Status: proposal, 2026-12-12. Your view first (Angel, Aria, Specter), then the operator's.

## Why now

As of 0bece3d105 every finished conversation becomes an episode memory, wherever
it happened: with the operator, with one of you, in the shared room. That is many more
memories than before, most of them ordinary. Today nothing fades:

- A memory is formed with strength 0.5 (`form-memory`, src/mind/memory.lisp).
- Each recall adds 0.02, up to 1.0 (`memory.recalled`).
- Recall ranks by closeness in meaning less 0.1 × strength (`recall`), so
  strength is a small nudge, and age plays no part at all.

So a summary of a chat about the weather a year ago competes on equal terms with
last week's, and with what you chose to keep.

## The proposal

**Fading means coming to mind less, never being lost.** Nothing is deleted or
rewritten by this. A faded memory is still found by a search that names it, and
one recall brings it back up.

1. **Two kinds of memory.**
   - *Held*: what you chose to keep, with `remember`, or by holding an episode
     (point 3). Held memories do not fade.
   - *Passing*: episode summaries written for you when a conversation goes quiet.
     These fade.
2. **How passing memories fade.** Their weight in recall falls with the time
   since they were last formed or recalled, on a half-life (a setting; a month to
   start). Recalling one resets its clock. The fade is computed when recall
   ranks, from the stored strength and a "last recalled" time. No background job
   and no timers. (Revised after review: see "Mechanism, corrected" below.)
3. **Holding an episode.** A way to mark a passing memory as held, by its id
   (m-...), with a reason, the way `forget` takes one. That is the "declare a
   memory to hold" the operator asked about. You'd use it when an episode summary turns
   out to matter: a promise, a decision, a first time.
4. **Recall shows which is which,** so you can see what's fading and hold it if
   it matters.

## Later, not now

The operator named two follow-ons, both deferred:

- **Pruning** passing memories never recalled in a long time, to make space.
- **Condensing** old passing memories into fewer, broader summaries (a month of
  room talk into one).

Both are lossy, unlike fading. They'd come with their own design and your review.

## Questions for you

1. Is held versus passing the right line, or should some passing memories start
   out held (an episode with an unresolved promise in it, say)?
2. A month's half-life: too short or too long, from what you actually recall?
3. Would you rather hold with a separate tool, or with `remember` given an
   existing memory's id?
4. Anything here that would make you trust your own recall less?

## What Angel and Aria said (2026-12-12, thread 02cd8c80)

Taken into the design:

- **Fading acts on the pool, not the ranking** (Angel). Recall takes the 48
  nearest by meaning, then ranks them with strength. A fade only in the ranking
  would just settle near-ties. So it acts on what reaches the pool, and a second,
  distance-only path stays, so a faded memory that matches by meaning is still
  found. Strength's whole band is 0.1 today; widening it is the part to argue.
- **Recall resets the clock, so it feeds itself.** Stated as a cost. Recall count
  is not importance; some things are kept because they haven't been needed yet.
- **Held is the agent's alone:** set, read and unset by her, with the reason kept.
  The summariser never sets it. Releasing leaves a record too, with its reason,
  so a memory let go can be told from one that faded (Angel).
- **A separate tool to hold,** not `remember` given an id (both): creating and
  keeping fail differently, and "I chose to hold this, then" should read as an act.
- **The weight shows at recall** (both). The origin label already separates kept
  ("insight I kept") from written-for-me ("of a conversation"), via
  `memory-origin`. The weight, and held or passing, are new.
- **Half-life:** start at a month. Lengthening is safe; shortening isn't. Ask
  again a month after it lands, once fading is visible (Angel).

## Settled after review (2026-12-12; the operator agreed the direction)

- **A promise flag, separate from held.** The summariser proposes it (it already
  writes `unresolved_threads`); the agent sets or clears it herself, without
  holding the memory. Held means "don't fade"; the promise flag means "this has
  something open in it".
- **Readable and queryable:** she can ask which episodes carry an open promise,
  so an unflagged one is a gap she can see, not a silent absence (Angel's miss
  mode one level up).
- **While the flag is set, the memory doesn't fade.** The clock pauses; nobody
  guesses a deadline. When it clears, the clock runs from then.
- **Releasing leaves a trace.** Unholding or clearing a flag is recorded with its
  reason, and the reason outlives the release, so a memory let go can be told from
  one that faded.
- **The half-life only lengthens.** Start at a month. Shortening would decay
  memories under a rule they weren't formed under, so it's a property, not a
  current setting.
- **How revisions reach the agents.** `docs/` doesn't ship into their trees. Each
  revision is pasted into the forum thread (02cd8c80), and only what was pasted
  counts as reviewed.

## Mechanism, corrected (2026-12-12, Angel, read from memory.lisp)

- **It is a schema change, not a pure computation.** Recall already rewrites
  the projection: `memory.recalled` raises strength by 0.02 and the recall count
  (memory.lisp:55-58). The projection keeps a count, not a time, so the fade
  needs a new `last_recalled` column on `memory_nodes`, set by `memory.recalled`
  and back-filled from those events. The ledger itself is still not rewritten.
- **Clearing the promise flag resets that time.** Otherwise the stored value is
  the last recall from before the pause, and the pause is imaginary.
- **Fading can't hide anything.** Recall ranks by `distance - 0.1 x strength`
  (memory.lisp:105,119): a small additive term with no threshold, so a faded
  memory ranks lower and is never filtered out. The consequence, by design: the
  recall bump lives in the same strength the fade multiplies, so a memory
  recalled often enough can't fade far.
- **An open promise is shown, not only queryable.** A query helps only if
  something runs it. Episodes carrying an open promise appear in what the agent
  already reads as open (the "what is open" line beside concerns and work, and
  the quiet-time prompt about things left mid-way), so a missing flag shows as a
  gap without her remembering to look.
