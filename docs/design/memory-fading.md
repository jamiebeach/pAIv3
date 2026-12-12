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
   start). Recalling one resets its clock. It is computed when recall ranks, from
   the stored strength and a new "last recalled" time. No background job, no
   timers, nothing rewritten in your ledger.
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
