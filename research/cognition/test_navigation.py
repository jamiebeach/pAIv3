import unittest

from research.cognition.navigation import Approach, Frontier, LocalMap, grid_arm, room_trial
from research.cognition.room import Command, Room, observe


class NavigationTests(unittest.TestCase):
    def test_grid_rejects_blind_stale_or_wrong_authority(self):
        policy = Frontier(True)
        cell, target = (0, 0), (0, 1)
        reading = LocalMap(3, cell, frozenset([target]))
        for view in (None, LocalMap(2, cell, reading.neighbours),
                     LocalMap(3, cell, reading.neighbours, "contents", "self:look")):
            self.assertIsNone(policy.next_step(view, 3, target, False))
        self.assertEqual(policy.known, {})
        self.assertIsNone(policy.next_step(reading, 3, target, True))
        self.assertEqual(policy.next_step(reading, 3, target, False), target)
        self.assertEqual(policy.seen_at[cell], 3)

    def test_reference_round_trip(self):
        result = grid_arm(21, True, 2)
        self.assertEqual(result["arrivals"], 6)
        for case in result["cases"]:
            self.assertEqual(case["out"]["rejected"], 1)
            self.assertEqual(case["out"]["recovery_ticks"], 1)
            self.assertEqual(case["out"]["observations"], case["out"]["distance_cells"] + 8)
        self.assertEqual(result["cases"][0]["out"]["distance_cells"], 160)
        self.assertEqual(result["cases"][0]["retained"]["distance_cells"], 96)
        self.assertEqual(result["cases"][0]["fresh"]["distance_cells"], 178)
        with self.assertRaises(ValueError):
            grid_arm(33, True)

    def test_local_approach(self):
        trial = room_trial()
        self.assertTrue(trial["arrived"])
        self.assertEqual(trial["blocked"], 1)
        self.assertEqual(trial["recovery_ticks"], 3)
        self.assertEqual(trial["window_size"], 5)
        self.assertEqual(trial["repeated_looks"], 0)
        steps = trial["steps"]
        self.assertEqual(steps[1]["proposal"]["reason"], "inspect obstruction")
        self.assertEqual(steps[2]["observation"]["source"], "lost")
        self.assertEqual(steps[2]["proposal"]["command"]["step_m"], 0)
        self.assertLess(steps[3]["proposal"]["command"]["turn_deg"], -12)
        self.assertAlmostEqual(trial["distance_m"], 1.422588, places=5)

    def test_current_goal_current_pose(self):
        room = Room()
        control = Approach("door")
        view = observe(room, 0, room.act(Command(look=True)))
        control.receive(view)
        old = control.propose(0)
        self.assertTrue(control.valid(old, 0))
        self.assertFalse(control.valid(old, 1))
        self.assertEqual(control.propose(1).command, Command(look=True))
        control.revise("table")
        self.assertFalse(control.valid(old, 0))
        motion = room.act(Command(look=True), reference_heading=room.true_heading + 90)
        control.receive(observe(room, 1, motion))
        control.receive(view)
        self.assertEqual(control.propose(1).reason, "check heading")
        control.revise(None)
        self.assertEqual(control.propose(1).command, Command())
