import unittest
from dataclasses import asdict

from research.cognition.replay import canonical
from research.cognition.room import (COUCH, TABLE, Command, DatedMemory, Room, intersects,
                                      observe, sequence, yaw)


class ViewTests(unittest.TestCase):
    def test_indistinguishable_until_fresh_look(self):
        a, b = list(sequence(False)), list(sequence(True))
        self.assertEqual(a[:6], b[:6])
        self.assertNotEqual(a[6], b[6])
        self.assertEqual(a[7], b[7])
        self.assertEqual(a[7].motion.command.step_m, 0.8)
        self.assertTrue(a[7].motion.blocked)
        self.assertEqual(a[7].motion.travelled_m, 0)
        memory = DatedMemory()
        for view in b[:6]:
            memory.receive(view)
            self.assertEqual(memory.last_seen["table"], (0, "blue notebook", "normal"))
        self.assertEqual([r.name for r in b[1].readings], ["board"])
        self.assertEqual(b[1].motion.turned_deg, 90)
        self.assertNotIn("table", canonical(asdict(b[3])))
        self.assertEqual(b[4].source, "lost")
        self.assertEqual(b[5].source, "no-look")
        memory.receive(b[6])
        memory.receive(b[0])
        self.assertEqual(memory.last_seen["table"], (6, "empty", "normal"))

    def test_cone_boundary_and_wraparound(self):
        for angle in (-33, 33, -33.001, 33.001, 360, 180):
            room = Room(heading=yaw(COUCH, TABLE) + angle)
            view = observe(room, 0, room.act(Command(look=True)))
            table = [r for r in view.readings if r.name == "table"]
            self.assertEqual(bool(table), abs(angle) <= 33 or angle == 360)
            if table:
                self.assertEqual(table[0].bearing_deg, -angle if angle != 360 else 0)

    def test_occlusion_is_segment_limited(self):
        self.assertTrue(intersects((0, 0), (2, 0), (1, 0.1, 0.1)))
        self.assertFalse(intersects((0, 0), (2, 0), (3, 0, 0.1)))
        self.assertFalse(intersects((0, 0), (2, 0), (-1, 0, 0.1)))

    def test_pose_disagreement_and_no_global_coordinates(self):
        room = Room(heading_error=12)
        motion = room.act(Command(step_m=0.25, look=True))
        view = observe(room, 1, motion)
        self.assertAlmostEqual(motion.travelled_m, 0.25)
        self.assertTrue(motion.disagreement)
        self.assertEqual(view.confidence, "low")
        self.assertEqual(view.readings[0].range_m, 1.8)
        self.assertEqual(set(asdict(view.readings[0])),
                         {"name", "bearing_deg", "range_m", "visible_state"})
        self.assertEqual(set(asdict(view)), {"tick", "motion", "source", "confidence", "readings"})
