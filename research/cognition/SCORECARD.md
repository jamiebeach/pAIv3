# Paired evaluation protocol v1

Freeze this protocol before any held-out comparison. The [runner](README.md) produces one directory per case and policy. Example from the repository root, using unused output paths.

```powershell
python -S -m research.cognition --scenario delivery --seed 7 --policy latest --output private/control7
python -S -m research.cognition --scenario delivery --seed 7 --policy remember --output private/candidate7
python -S -m research.cognition.score --baseline private/control7 --candidate private/candidate7
```

Pass multiple directories after each option for a cohort. Each arm must contain one policy and exactly the same unique (scenario, seed) pairs with matching goal and eligibility. Index by history rather than by decision. A scenario variant needs its own name. Keep the same observation availability, tool budget, configuration and scripted interruptions in both arms. Only the evaluator reads private world truth and outcome labels. Verify the trace digest when reading each result.

## Evidence and denominator

- Case v1 uses scenario and integer seed. The smoke trace streams one JSON object per decision with the observed tick, signal, optional destination and action. Access to information, action and independent outcome remain distinct, as in v3-j2u.8. Remembering an obligation alone earns no completion.
- Result v1 records policy, goal (delivery or restraint), eligibility (true, false or null), source quality (observed, partial or missing), attempts, prompts, premature action, missed interruption, trace digest and outcome. One opportunity allows one delivery. This rule applies to terminal effects only. Steering steps are not repeated purchases.
- Verified outcomes require eligibility, complete evidence, the right independent receipt and attempt count, and no duplicate, premature action or missed interruption. Obeyed cancellation counts as restraint. Deliberate stops, blocked cases and gaps stay distinct in outcome counts. A known violation still fails. Report ineligible and unknown eligibility separately. The conservative verified fraction includes every eligible case in its denominator.
- Paired delta is (gains minus losses) divided by pairs with known binary outcomes on both sides. Report ties, unresolved and ineligible pairs alongside it. Never promote on the paired estimate alone. If missingness could reverse the conclusion, report inconclusive.
- Profile v1 totals CPU nanoseconds, state writes, explicit looks, requests and micro-USD across all runs including unsuccessful and ineligible ones. Add prompts from results. Divide totals by verified outcomes, null if none. Missing measurements propagate to the total. The largest per-run p95 is not a pooled p95. Report peak process RSS and serialized controller bytes separately. The harness cannot qualify BUD-4 through BUD-7 on live agents.

## Frozen pilot and interpretation

Seeds 0–31 are development data, including the original maze pilot. Reserve 1000–1031 and disjoint layouts or situation families for held-out comparison. No threshold tuning on that split. Use a new split after inspecting it. Keep all forks of one history together. Report paired uncertainty by history before any promotion.

For the first journey comparison require zero obsolete or unauthorized moves, ignored cancellations, disclosure errors or missed required interruptions. Require no loss of verified outcomes or increased unscored cases. Prefer a more complex policy only for at least 20% fewer unnecessary looks or recovery steps at unchanged or lower request count, inside the stated resource envelope. Declare the primary measure before testing. If its baseline is zero, use absolute counts and retain the simple control. These are proposed research margins. Smoke cases only test accounting.

## Relation to the six [project outcomes](../../docs/continued-experience-outcomes.md)

| Outcome | Observable evidence to collect | Requires participant judgment |
| --- | --- | --- |
| Chosen work | Verified result, voluntary return, reminders and setup | Whether to continue |
| Shared attention | Correct interruption and resumption, missed stops | Freedom to leave |
| Meeting the human | Invited response vs unsolicited work report | Feeling heard |
| Human progress | Changed or withdrawn goal respected | Benefit and burden |
| Peer contribution | Credit, duplicate effort and refusal | Willingness and mutual value |
| Guided task | Correct next step, preservation of prior work | Clarity and pace |

Only delivery, restraint and interruption checks are exercised by this fixture. Social assessments remain null. Extend the evidence schema before claiming the other outcomes.
