# Contact across thoughts

Run `python -S -m research.cognition.contact` from the repository root. Each
trial supplies synthetic events to one permitted source and samples the
result at 2, 14, 30, 45, 90 and 180 seconds, then after a day. The
test suite compares both confirmation rates against the analytic reference
in docs/research/experience_probe.py.

## What survives a delay?

A confirmed 30-second hold produced the following values. The 1 Hz and
10 Hz readings agreed to twelve decimal places. These are normalized
simulation parameters without any built-in emotional meaning.

| Time | Last evidence | Onset | Residue |
| --- | --- | ---: | ---: |
| 2 s | Held | .607 | .095 |
| 14 s | Held | .030 | .503 |
| 30 s | Released | 0 | .777 |
| 45 s | Released | 0 | .605 |
| 90 s | Released | 0 | .286 |
| 180 s | Released | 0 | .064 |
| One day | Expired | — | — |

A steady sensation can attract less immediate attention while leaving a
larger aftereffect. This behaviour follows from the chosen equations.
No agent has reported experiencing it. No language model interpreted it.

| Synthetic condition | Contacts | State at 14 s | Residue at 45 s |
| --- | ---: | --- | ---: |
| Held until 30 s | 1 | Held | .605 |
| Lost source at 12 s | 1 | Unknown | .260 |
| Withdrawal at 12 s | 1 | Off | — |
| One click every 2 s | 15 | Click | 0 |
| One 100 ms brush every 2 s | 15 | Released | .046 |

Counts cannot distinguish the last two cases. A single impulse from
the first event with 60 s decay also predicts the same value for both.
Only the confirmed brushes provide duration. The full hold and loss
condition also start together but differ after loss. The comparison
demonstrates representational capacity. Whether the additional state
improves a relevant choice is a separate causal test under v3-cog.4.3.

## Contract and limitations

- Default off. Each simulated channel represents one permitted source
  epoch. Withdrawal disables it and clears its active state. A new
  authorization requires a new channel and epoch. Source identity and
  permission are fixture inputs here. The existing permission checks
  remain authoritative in any future application.
- A hold certifies exactly [start, end) in integer milliseconds. A
  continued reading requires confirmation through the sample time.
  The lab deliberately grants no extrapolation beyond the latest
  confirmation. A click is an instantaneous edge. A gap breaks continuity.
  An explicit release is retained as the last edge. Duplicates, stale
  epochs, out-of-order inputs and overlapping holds do not add intensity.
- Onset decays with a 4 s time constant while confirmed. Residue builds
  toward one over 20 s and relaxes toward zero over 60 s. A region change
  starts a fresh response. A gap retains only decaying prior intensity.
  Withdrawal suppresses even that. All constants are illustrative.
- Samples stop exposing the prior state at 180 s since the last event.
  Expiry is lazy. A fixed-size anchor remains allocated until reset or
  replacement. A read after a day uses the same work as one after a second.
  Withdrawal actively clears the anchor. No polling, durable writes or
  provider calls are required. One 64-channel Python 3.12 run tracked
  10,192 live bytes including the list, about 159 bytes per channel.
- The click and brush fixtures are timestamped discrete events. Only
  continuous confirmations vary in frequency. This does not show a
  1 Hz sensor can resolve a 100 ms brush without explicit edge timing.

## Handoff

The existing room sends individual touches. In src/api/room-client.lisp
the perception hook is gated by room ownership and a legacy path can
move affect. In src/mind/situation.lisp nearby contacts can merge into
one episode. Neither a repeated click nor an episode count establishes a
continuous hold. Do not drive this model from those counts.

Before any shared work, review with Gemini and Dagney how explicit
intervals, release, loss and withdrawal would be represented, where a
single reduction would happen, and how to avoid a second affect effect.
Keep all current boundaries and urgency policies. This experiment changes
no receptor, permission, memory record or agent behaviour.
