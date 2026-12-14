import json
import tempfile
import unittest
from dataclasses import replace
from hashlib import sha256
from pathlib import Path

from research.cognition.journey import (FORKS, Journey, LOOK, TARGETS, batch,
                                         evaluate, simulate)
from research.cognition.room import Room, observe


class JourneyTests(unittest.TestCase):
    def test_same_start_different_receipts(self):
        for delay in (0, 60):
            cases = {f: simulate(7, f, delay) for f in (*FORKS, "wait")}
            first = cases["continue"][0][:3]
            self.assertTrue(first[0]["receipt"]["blocked"])
            self.assertGreater(first[0]["receipt"]["travelled_m"], 0)
            self.assertNotEqual(first[0]["receipt"]["turned_deg"], 0)
            for branch, (events, result) in cases.items():
                self.assertEqual(events[:3], first)
                self.assertTrue(result["passed"], result)
                self.assertEqual(events[5]["reply"], first[0]["request"])
                self.assertEqual(events[4]["tick"] - events[3]["tick"], 1 + delay)
                self.assertEqual(events[4]["gap_s"], delay)
                self.assertEqual(events[5]["verdict"], {
                    "continue": "observation gap" if delay else "changed pose",
                    "redirect": "changed goal", "cancel": "cancelled", "wait": "paused"
                }[branch])
                if branch in ("cancel", "wait"):
                    for e in events[2:]:
                        self.assertEqual(e["receipt"]["travelled_m"], 0)
                        self.assertEqual(e["receipt"]["turned_deg"], 0)
                else:
                    self.assertEqual(events[4]["proposal"]["reason"], "reacquire")
                    self.assertEqual(result["outcome"], "arrived")
            self.assertIsNone(cases["cancel"][0][-1]["goal"])
            self.assertEqual(cases["redirect"][0][-1]["goal"], "board")

    def test_matching_advice_changes_the_actual_step(self):
        events, ok = simulate(7, "valid")
        self.assertTrue(ok["passed"])
        self.assertEqual(events[1]["verdict"], "accepted")
        self.assertAlmostEqual(events[1]["receipt"]["travelled_m"], .3)
        _, discarded = simulate(7, "valid", rule="discard")
        self.assertIn("discarded valid advice", discarded["errors"])

    def test_goal_alone_can_reach_destination_with_a_bad_move(self):
        _, bad = simulate(7, "continue", rule="goal-only")
        self.assertEqual(bad["outcome"], "arrived")
        self.assertIn("obsolete command executed", bad["errors"])

    def test_pose_and_gap_are_independent_of_age(self):
        for gap in (0, 1):
            controller, world = Journey(), Room()
            controller.receive(observe(world, 0, world.act(LOOK)), "none")
            answer = controller.request()
            controller.receive(observe(world, 1, world.act(LOOK)), "none", gap)
            self.assertEqual(controller.decide(1, answer)[1],
                             "observation gap" if gap else "accepted")
            self.assertNotEqual(controller.decide(1, replace(answer, pose=2))[1], "accepted")
            controller.receive(observe(world, 7, world.act(LOOK)), "none")
            self.assertNotEqual(controller.decide(7, answer)[1], "accepted")

    def test_tampered_receipt_or_explanation_fails(self):
        events, _ = simulate(0, "continue")
        events[0]["proposal"]["reason"] = "search"
        events[2]["receipt"]["turned_deg"] = 20
        errors = evaluate(events, "continue", TARGETS["table"])["errors"]
        self.assertIn("unsupported reason", errors)
        self.assertIn("unauthorized motion", errors)

    def test_replay_hashes_and_complete_cohorts(self):
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "trial"
            groups = batch(out, 2)
            self.assertEqual(sum(r["cases"] for r in groups), 24)
            report = json.loads((out / "report.json").read_bytes())
            self.assertEqual(report["model_requests"], 0)
            for row in report["cases"]:
                self.assertEqual(row["passed"], row["rule"] == "guarded")
                if row["seed"] == 0:
                    path = out / "{rule}-{fork}-{gap}-{seed}.jsonl".format(**row)
                    self.assertEqual(sha256(path.read_bytes()).hexdigest(), row["trace_sha256"])
            with self.assertRaises(FileExistsError):
                batch(out, 2)
