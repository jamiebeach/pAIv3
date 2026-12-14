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
