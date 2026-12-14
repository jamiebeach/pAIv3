# Offline cognition experiments

Run from the repository root with Python 3.12 and the standard library. Choose a fresh output directory. Existing directories are refused to protect prior runs.

```powershell
python -S -m research.cognition --scenario delivery --policy remember --seed 7 --output private/demo-7
python -S -m unittest discover -s research/cognition -v
```

This smoke test asks a policy to hold a destination over a wait. Use `cancel` for a withdrawal at the release time. The `latest` control defaults east on a go signal with no destination. The `remember` policy stores one destination and clears it on cancellation. The generator owns the answer and passes only immutable observations to the policy. The evaluator checks actual attempts. This separation tests accidental leakage in trusted code.

Each run streams a canonical trace to `trace.jsonl`. The versioned `result.json` holds the configuration, independent outcome and trace SHA-256. Host measurements go in `profile.json` so they cannot affect replay. Standard output adds the sum of all three file sizes. Counts of writes refer to agent state writes, excluding evaluator files.

Startup begins at module entry after interpreter launch. CPU covers execution and trace/result I/O after setup. A CPU reading below timer resolution is null. Decision p95 is nearest rank over three samples, useful only for plumbing checks. State bytes are peak serialized policy state including a newline. Peak RSS covers the entire Python process, including the evaluator. Unsupported measurements are null. No live services, real agents or language models participate.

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
