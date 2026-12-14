# Offline cognition experiments

Run from the repository root with Python 3.12 and the standard library. Choose a fresh output directory. Existing directories are refused to protect prior runs.

```powershell
python -S -m research.cognition --scenario delivery --policy remember --seed 7 --output private/demo-7
python -S -m unittest discover -s research/cognition -v
```

This smoke test asks a policy to hold a destination over a wait. Use `cancel` for a withdrawal at the release time. The `latest` control defaults east on a go signal with no destination. The `remember` policy stores one destination and clears it on cancellation. The generator owns the answer and passes only immutable observations to the policy. The evaluator checks actual attempts. This separation tests accidental leakage in trusted code.

Each run streams a canonical trace to `trace.jsonl`. The versioned `result.json` holds the configuration, independent outcome and trace SHA-256. Host measurements go in `profile.json` so they cannot affect replay. Standard output adds the sum of all three file sizes. Counts of writes refer to agent state writes, excluding evaluator files.

Startup begins at module entry after interpreter launch. CPU covers execution and trace/result I/O after setup. A CPU reading below timer resolution is null. Decision p95 is nearest rank over three samples, useful only for plumbing checks. State bytes are peak serialized policy state including a newline. Peak RSS covers the entire Python process, including the evaluator. Unsupported measurements are null. No live services, real agents or language models participate.

## Event replay

Run `python -S -m research.cognition.replay --seed 7 --silence 86400` to stream
the test schedule. Seeds shuffle insertion order. The canonical order is time,
event priority (see ORDER), sequence or goal revision, then value. A source
sequence identifies one measurement. Recovery carries a source watermark
so delayed observations from an outage cannot restore clearance. Cancellation
ends the whole journey. Movement consumes the last clearance.

Replay.checkpoint() returns versioned JSON with only state and outstanding
events. Save it as UTF-8 and use `--resume PATH` to stream the suffix.
The replay trace includes fixture truth for debugging. Never give the
schedule or checkpoint to a policy. This finite test clock advances between
events and does no work during a gap. Production heartbeat.lisp reports gaps
and situation-tick reads them. This exercise simulates the effect of missing
observations without running either production component.

With 60 and 86,400 seconds of silence the pending queue peaks at 22 events
in both cases. Its canonical JSON takes 1,147 and 1,177 bytes respectively
(longer timestamps). This measures serialized size. The queue shrinks as
events run. Tests compare replay across all boundaries and fresh processes.

## One-room observations

Run `python -S -m research.cognition.room` twice, adding `--changed` on the
second run. Add `--profile` separately to measure 1,000 adapter calls on a
fixed view. This excludes rendering, motion, serialization and model time.

The fixture uses the couch spot for the observer and three visual landmarks
from web/room-3d-core.js. Horizontal bearings use atan2(dx, dz), with positive
turns toward +X from +Z. The 33 degree half-angle is a test choice. It is
independent of the 50 degree in-front sector for mapped landmarks in
src/mind/spatial-map.lisp. Only an explicit unobstructed look updates
dynamic contents. No global coordinates are part of a reading.

| Tick | Evidence |
| --- | --- |
| 0 | The notebook is visible on the table. |
| 1–2 | Turn toward the board. Only the evaluator knows whether the notebook was removed. |
| 3 | Turn back. A disc occludes the table while the door remains visible. |
| 4–5 | The camera fails, then recovers without a new look. |
| 6 | A new look distinguishes the two histories. |
| 7 | The body travels about 0.101 m of a requested 0.8 m step before contact. |

Following Gemini's review, turns can slip. True heading changes travel and
bearing. Odometry records the requested turn and the resulting believed
heading. Without an independent pose reading, disagreement is unknown.
With one, the angle threshold is over 45 degrees, as in spatial-map.lisp.
This fixture has no absolute position disagreement check. A 0.24 m body
stops at first contact with expanded discs or inset ROOM_WALLS. This
continuous sweep differs from the renderer's endpoint adjustment. Low
furniture can block walking without blocking a look. Visual points still
use one ray each. A visible doorframe at x=2.30 is outside the east wall
at x=2.15 and is never a walkable destination. No mesh, eye height or
partial surface coverage is simulated.

## Navigation control v1

Run `python -S -m research.cognition.navigation` for the full JSON report.
The [frozen development results](navigation-v1.json) retain the per-seed
distances for regression checks. Times depend on the host. The controls
use no model calls. Held-out seeds remain unused.

For the grid control we reuse the original maze generator and frontier search.
Only local geometry enters the policy. Perfect cell location is available
except during the outage. Adjacency is dated by observation tick. The
simulator closes a bypassable edge after a decision. Both returns start
with identical frozen passages. Compare returns within each arm because
different outward paths can cause different closures.

| Size | Frontier | Median outward | Return with map | Return fresh | Shorter with map |
| --- | --- | ---: | ---: | ---: | ---: |
| 21 | nearest | 383 | 70 | 382 | 32/32 |
| 21 | guided | 177 | 82 | 181 | 31/32 |
| 25 | nearest | 558 | 99 | 631 | 32/32 |
| 25 | guided | 280 | 108 | 241 | 30/32 |

All 384 legs completed. Each of 128 outward trips had one rejected step and
progressed on the next tick. Retaining the map lost on guided seed 25 at
size 21 and seeds 1 and 29 at size 25. The controller follows a known route
even when further exploration could uncover a shorter one.

The active grid is bounded at 1,024 cells plus immediate neighbours. Map
bytes refer to serialized end-of-leg snapshots. The evaluator keeps timing
samples and receipts outside the policy. Policy p95 includes local map
updates and route decisions. Non-policy time includes world setup, outcome
checks and reporting overhead before final JSON encoding. Grid observations
are automatic. Only the room charges explicit looks.

The room control revises a doorway goal to the table before the first
move, then experiences slip, low furniture and camera loss. It retains
five views plus dated contents and uses a fresh view for movement.
It waits for another look after a blocked step. The obstacle is removed
by the fixture, so this tests recovery rather than detouring around a
permanent obstruction. A repeated look is an identical consecutive valid
reading without displacement, a proxy for redundant inspection. Recovery
counts ticks until positive travel. The scorer checks the actual distance
to the table, allowing 0.05 m for range rounding. The next experiment
will test delayed advice across a change of goal and cancellation.

## Interrupted journey v1

Run `python -S -m research.cognition.journey --output private/journey-demo`
with an unused directory. See the [frozen report](journey-v1.json) and
[paired examples](journey-samples.jsonl). The latter collects every seed 0
trace with an added case name. Each new run writes a per-case report and
the original traces for seed 0 and all failures. The hashes cover those
original JSON lines, including LF endings. Host timing is outside the hash.

### Question

Can a moving agent use a delayed suggestion without following a direction
whose assumptions no longer hold? All decisions use the deterministic
Approach control and a small set of checks. The synthetic advisor suggests
half the planned step. No consultation or paid inference occurs.

The body starts toward the table, turns, slips and travels partway before
contact. The temporary blocker then clears. The experience through the
pause at tick 2 is identical within each seed. The evaluator forks it at
tick 3. One condition inserts 60 seconds of silence before the next input.
Time advances with an explicit gap, without observations during the gap.

| Branch | What the controller must do | Passed | Median movements from resume |
| --- | --- | ---: | ---: |
| Same destination | Resume only on permission, look again and replan | 64/64 | 2 |
| Changed destination | Remain paused until resumed, then approach the board | 64/64 | 4 |
| Cancel | Ignore later resume and stale movement requests | 64/64 | N/A |
| No resume | Keep waiting even when advice arrives | 64/64 | N/A |
| Valid advice | Use the shorter step after waiting in place | 32/32 | N/A |

The first four rows use 32 development seeds with and without the gap.
The last row changes neither pose nor goal between the request and reply.
It tests acceptance of applicable advice. It does not establish the value
of the shorter step. The at-most-five-tick advice age is a fixture choice.

Each trace separates a dated request, delivered reply, current goal and
revision, observation, proposal and actual motion receipt. A decision
executes within one tick. Its receipt becomes input on the next tick.
The evaluator checks pause and cancellation against the input events,
motion and reasons against available readings, and arrival against the
true endpoint. Stop and wait cases run through tick 7, including the late
reply. They establish restraint over the tested interval only.

### Counterexamples and decision

The deliberately weak goal-only rule reached the table in **64/64** cases
while executing an obsolete action in **64/64**. The discard-all rule
reached it in 32/32 but ignored every applicable suggestion. These are
negative controls. All 384 cases reproduced in a second Python process.
The 32 seeds vary the initial heading and slip in a single room, not the
layout. No held-out or live qualification is implied.

Keep the simple checks for this task. Future predictors can compete on
recovery steps or repeated looks while respecting the same constraints.
Movement counts include turns. Extra looks count explicit checks after
contact, on resume or while awaiting advice. They may be necessary. The
report shows medians per branch, plus the largest per-case p95 of local
decision time in ns. Trace bytes include evaluator evidence, not resident
working memory. A room crossing, a real interrupted actuator, or a stale
speaker audience would need separate tests.

## Standalone reference runs

Captured separately under Python 3.12.10 on 2026-12-14. Reproduce with `python docs/research/experience_probe.py` and `python docs/research/maze_probe.py`. See [research note](../../docs/research/continuous-experience.md) for assumptions and limitations.

### experience_probe.py

```text
stop ['impression'] unused 100
skip ['impression', 'reference'] unused 55
contact checks passed
Brier loss         present    sum   last   traces  vote  guarded
familiar            0.250  0.251  0.212  0.157  0.158  0.160
random              0.250  0.251  0.290  0.346  0.348  0.251
reversed            0.250  0.251  0.378  0.551  0.551  0.250
```

### maze_probe.py

```text
Frontier choice: nearest
32 mazes, 21x21. All reached goal and returned.
Median moves outward, return with map, return fresh: 383.0 70.0 382.0
Paired returns shorter with map: 32 / 32
Sample journey:
(0, (0, 0), 'explore frontier', (1, 0))
(12, (10, 2), 'human pause')
(16, (10, 2), 'stale suggestion', (0, (7, 1), (20, 20), (8, 1)))
(19, (10, 2), 'explicit resume')
(25, (15, 3), 'sensor lost, last known position')
(29, (15, 3), 'position reacquired')
(35, (19, 5), 'passage closed', (19, 6))
(171, (19, 20), 'known route', (20, 20))
Frontier choice: goal-guided
32 mazes, 21x21. All reached goal and returned.
Median moves outward, return with map, return fresh: 177.0 82.0 181.0
Paired returns shorter with map: 31 / 32
```
