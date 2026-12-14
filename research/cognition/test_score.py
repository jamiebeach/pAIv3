import tempfile
import unittest
from pathlib import Path

from research.cognition.__main__ import run
from research.cognition.score import compare, load_run


def case(seed, **changes):
    row = dict(version=1, seed=seed, scenario="demo", policy="control", eligible=True,
               source_quality="observed", goal="delivery", outcome="completed",
               attempts=1, missed_interrupt=False, premature=False, prompts=0,
               cpu_ns=5, writes=1, looks=2, model_requests=1, spend_microusd=10)
    return {**row, **changes}


class ScoreTest(unittest.TestCase):
    def test_hand_calculated(self):
        rows = [case(0), case(1, outcome="stopped", attempts=0),
                case(2, goal="restraint", outcome="restrained", attempts=0),
                case(3, outcome="blocked", attempts=0, eligible=False),
                case(4, eligible=False, outcome="unknown", attempts=0),
                case(5, attempts=2), case(6, missed_interrupt=True),
                case(7, source_quality="missing", outcome="unknown", attempts=None),
                case(8, eligible=None, outcome="unknown", attempts=None)]
        other = [dict(r, policy="new") for r in rows]
        other[5]["attempts"] = 1
        other[6]["missed_interrupt"] = False
        other[0]["outcome"] = "failed"
        report = compare(rows, reversed(other))
        a = report["baseline"]
        self.assertEqual((a["cases"], a["eligible"], a["no_opportunity"],
                          a["unknown_eligibility"], a["unscored_eligible"]), (9, 6, 2, 1, 2))
        self.assertEqual((a["naive_completions"], a["verified"], a["failed"]), (3, 2, 2))
        self.assertEqual(a["rescinded_and_respected"], 1)
        self.assertEqual(a["outcomes"]["stopped"], 1)
        self.assertEqual(a["verified_per_eligible"], 2/6)
        self.assertEqual(a["per_verified"]["spend_microusd"], 45)
        self.assertEqual(a["per_verified"]["model_requests"], 4.5)
        self.assertIsNone(a["max_per_run"]["peak_rss_bytes"])
        self.assertEqual(report["changes"], dict(loss=1, gain=2, tie=1, unresolved=2,
                                                ineligible_or_unknown=3))
        self.assertEqual(report["paired_delta"], 1/4)

    def test_more_completions_can_be_worse(self):
        a = [case(0), case(1, outcome="failed")]
        b = [case(0, attempts=2), case(1, missed_interrupt=True, cpu_ns=None)]
        result = compare(a, b)
        self.assertEqual(result["paired_delta"], -0.5)
        self.assertEqual(result["candidate"]["naive_completions"], 2)
        self.assertEqual(result["candidate"]["verified"], 0)
        self.assertIsNone(result["candidate"]["total"]["cpu_ns"])
        self.assertIsNone(result["candidate"]["per_verified"]["spend_microusd"])

    def test_no_silent_exclusions(self):
        for arm in ([], [case(1)], [case(0), case(0)], [case(0, eligible=False)],
                    [case(0, version=2)], [case(0, spend_microusd=-1)]):
            with self.assertRaises(ValueError):
                compare([case(0)], arm)
        unknown = compare([case(0)], [case(0, missed_interrupt=None)])
        self.assertIsNone(unknown["paired_delta"])

    def test_smoke_evidence(self):
        with tempfile.TemporaryDirectory() as tmp:
            a, b = Path(tmp) / "a", Path(tmp) / "b"
            run("delivery", 7, "latest", a)
            run("delivery", 7, "remember", b)
            self.assertEqual(compare([load_run(a)], [load_run(b)])["paired_delta"], 1)
            (b / "trace.jsonl").write_bytes(b"")
            with self.assertRaises(ValueError):
                load_run(b)
