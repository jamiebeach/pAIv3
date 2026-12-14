# Elapsed time and event count

## Frozen protocol for v3-cog.2.1

If the same physical exposure arrives in smaller packets, does a
short sample window give the same answer? Compare it with a fixed time
window as well as exponential traces. Use the [original gate
probe](../../docs/research/experience_probe.py) as inspiration.

An episode has twelve signed intervals. A dot visits one side, then
the other. Its starting direction is balanced by a mirrored twin. Each
interval's sign is independently flipped with probability 0.20 before
packetization. The target exit agrees with the final true direction with
probability 0.85. The dot then pauses at the centre for two seconds.
All variants of one history share their errors and target. The forecaster
sees only dated measurements. No credit is given for knowing the seed,
variant, latent direction or future outcome.

Fit one Laplace-smoothed frequency table per method on 32 pairs per seed
for seeds 0–31. Training uses one-second intervals and one packet per
interval. Freeze before evaluation. Use new seeds 1000–1031 with 32 pairs
each. Evaluate a regular reference and four unseen families.

- Split each measurement into four equal packets.
- Use one to five packets with irregular boundaries and occasional duplicate deliveries.
- Vary physical duration between 0.5 and 1.5 seconds per interval, mirrored across sides.
- Insert a six-second sensor gap just before the final two intervals.

Compare present-only, last noncentral sample, signed count, last five
packets, a duration-weighted trailing five seconds before the centre pause,
and the sign of fast minus slow traces (4 s and 16 s) after the pause.
The fixed-time window is the stronger comparison for a cadence claim.
The simple sample methods freeze during the centre pause. All methods
deduplicate equal source intervals. Missing time supplies no observations.

Primary measure is Brier loss averaged equally over the four unseen
families. Report paired trace-minus-control differences and a 95% percentile
interval resampling whole seed groups together across families and twins.
Also count probability changes relative to the regular reference under
repacketization. Keep traces as a candidate only if they improve mean loss
by at least 0.01 against both window controls with intervals below zero,
no material regression (>0.01) on an individual unseen family against
the time window, and no change under pure subdivision. Otherwise retain
the simplest time-consistent window for this task. This is a synthetic
engineering decision threshold, not a claim about human memory.

Measure CPU for repeated updates at 64 channels with a shared benchmark
stream. Compare live numeric storage and tracked Python allocations after
warm-up, with no per-tick polling. The initial trace bank uses four time
constants (1, 4, 16, 64 s), with two used in the predictor.

## Results and decision

Run `python -S -m research.cognition.cadence --held-out` from the repository
root. Without the flag the command reports training performance only.
The [recorded transfer run](cadence-v1.json) used Python 3.12.10. Seeds
1000–1031 for these families are now spent. Future tuning needs a new test
split. Each row uses the same 2,048 histories including mirrored twins.
The rows are paired transformations, not independent replications.

| Family | Present | Latest | Count | Five packets | Five seconds | Traces |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Regular reference | .250 | .205 | .250 | .164 | .164 | .155 |
| Split | .250 | .205 | .250 | .215 | .164 | .155 |
| Jitter and repeats | .250 | .205 | .250 | .217 | .164 | .155 |
| Changed duration | .250 | .205 | .250 | .164 | .168 | .157 |
| Gap | .250 | .205 | .250 | .164 | .185 | .200 |

**Use elapsed time for this task and keep the five-second control.**
Splitting each observation into four changed the five-packet prediction
in 404 of 2,048 cases. Irregular delivery changed it in 376. Neither
time-aware method changed a prediction under either transformation.
The vote counts correlated pieces of one observation as separate votes.

Lower Brier loss is better. Averaged over the four unseen families, the
traces beat five packets by 0.0231 (paired 95% interval for trace minus
control −0.0300 to −0.0165). Against five seconds the difference was
−0.0034 (−0.0106 to +0.0036), below the practical threshold. They lost
0.0155 against five seconds on the gap condition. Here the simulated dot
retains direction across silence. Evidence from before the gap remains
useful to the packet vote by construction. This result does not justify
assuming continued real-world contact or movement while a sensor is lost.

The comparison covers this predictor and this signal family. An intensity
that must build and relax continuously, such as a contact aftereffect, has
a different objective and needs its own test.

### Resource observations

| Update method | Tracked live bytes for 64 channels | CPU per update |
| --- | ---: | ---: |
| Five packets | 88,064 | 0.48 µs |
| Five seconds | 126,528 | 0.95 µs |
| Four exponential values | 12,800 | 2.86 µs |

Each CPU measurement covers 262,144 updates in a synthetic alternating
one-second stream. The bank's 256 double values use 2,048 raw bytes.
Tracked allocations include Python objects and timestamps. The deque
overhead is implementation-specific. The trace bank remains interesting
when memory is tight. These timings exclude I/O and scoring. No idle
updates are required.

### Interpretation for pAI

- Inputs are non-overlapping, confirmed [start, end) intervals in integer
  milliseconds within one source epoch. Earlier completed deliveries are
  ignored. Partial overlaps are rejected. A click does not imply a hold.
  Only a source with explicit freshness semantics can supply a duration.
- For elapsed time without confirmation, old values decay without adding
  input. The window gives gaps zero weight. The vote retains the last
  five delivered values. The five-second integral is read at the last
  confirmed noncentral sample. A decayed trace is never a current
  observation. The predictor's probability is a learned frequency, not
  sensor confidence. The forced-choice experiment does not model abstention.
- Use separate accumulators by source, epoch and permitted scope. Drop
  active state on withdrawal or source replacement. On lost coverage
  mark current input unknown and retain only permitted dated evidence.
  The 16-segment guard is specific to this fixture's sampling assumptions.
  No general perceptor limit follows from the experiment.
- If evaluated in pAI later, use the existing perceptor and situation
  time, observations and gap evidence. A neutral now-window stays neutral.
  Nothing in this experiment changes urgency, wakes a thought, reads
  the ledger or modifies production code.
