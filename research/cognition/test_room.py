import unittest
from dataclasses import asdict, replace

from research.cognition.replay import canonical
from research.cognition.room import (COUCH, TABLE, Command, DatedMemory, Disc, Room, intersects,
                                      observe, sequence, yaw)


class ViewTests(unittest.TestCase):
    def test_indistinguishable_until_fresh_look(self):
        a, b = list(sequence(False)), list(sequence(True))
        self.assertEqual(a[:6], b[:6])
        self.assertNotEqual(a[6], b[6])
        self.assertEqual(a[7], b[7])
        self.assertEqual(a[7].motion.command.step_m, 0.8)
        self.assertTrue(a[7].motion.blocked)
        self.assertGreater(a[7].motion.travelled_m, 0)
        self.assertLess(a[7].motion.travelled_m, 0.8)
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
            room = Room(true_heading=yaw(COUCH, TABLE) + angle)
            view = observe(room, 0, room.act(Command(look=True)))
            table = [r for r in view.readings if r.name == "table"]
            self.assertEqual(bool(table), abs(angle) <= 33 or angle == 360)
            if table:
                self.assertEqual(table[0].bearing_deg, -angle if angle != 360 else 0)

    def test_occlusion_is_segment_limited(self):
        self.assertTrue(intersects((0, 0), (2, 0), Disc(1, 0.1, 0.1)))
        self.assertFalse(intersects((0, 0), (2, 0), Disc(3, 0, 0.1)))
        self.assertFalse(intersects((0, 0), (2, 0), Disc(-1, 0, 0.1)))

    def test_drift_is_visible_only_through_evidence(self):
        a, b = Room(), Room()
        step = Command(step_m=0.25)
        self.assertEqual(a.act(step), b.act(step, slip_deg=60))
        self.assertNotEqual(a.position, b.position)
        view = observe(b, 1, b.act(Command(look=True)))
        self.assertIsNone(view.motion.disagreement)
        self.assertNotIn("table", [r.name for r in view.readings])
        self.assertEqual(b.believed_heading, a.believed_heading)
        c = Room()
        other = observe(c, 1, c.act(Command(look=True), slip_deg=12))
        self.assertEqual(other.readings[0].bearing_deg, -12)

    def test_low_furniture_blocks_feet_only(self):
        room = Room(discs=(Disc(-0.80, -0.225, 0.08, False),))
        initial = observe(room, 0, room.act(Command(look=True)))
        step = room.act(Command(step_m=2, look=True))
        after = observe(room, 1, step)
        self.assertTrue(step.blocked)
        self.assertAlmostEqual(step.travelled_m, 1.01519702 - .32, places=5)
        self.assertLess(after.readings[0].range_m, initial.readings[0].range_m)
        self.assertAlmostEqual(room.act(Command(step_m=.8)).travelled_m, 0)
        self.assertAlmostEqual(room.act(Command(step_m=-.4)).travelled_m, .4)

    def test_tight_passage_and_wall(self):
        room = Room(position=(0, 0), true_heading=0,
                    discs=(Disc(-.3, 1, .25), Disc(.3, 1, .25)))
        self.assertTrue(room.act(Command(step_m=2)).blocked)
        self.assertLess(room.position[1], 1)
        room = Room(position=(0, 0), true_heading=90)
        self.assertAlmostEqual(room.act(Command(step_m=5)).travelled_m, 2.15 - .24)

    def test_geometry_never_refreshes_contents(self):
        view = next(sequence(False))
        memo = DatedMemory()
        memo.receive(view)
        fake = replace(view.readings[0], fact_class="geometry", authority="place:map",
                       visible_state="empty")
        memo.receive(replace(view, tick=5, readings=(fake,)))
        self.assertEqual(memo.last_seen["table"][:2], (0, "blue notebook"))

    def test_pose_disagreement_and_no_global_coordinates(self):
        room = Room(believed_heading=yaw(COUCH, TABLE) + 46)
        motion = room.act(Command(step_m=0.25, look=True), reference_heading=room.true_heading)
        view = observe(room, 1, motion)
        self.assertAlmostEqual(motion.travelled_m, 0.25)
        self.assertTrue(motion.disagreement)
        self.assertEqual(view.confidence, "low")
        self.assertEqual(view.readings[0].range_m, 1.8)
        self.assertEqual(set(asdict(view.readings[0])),
                         {"name", "bearing_deg", "range_m", "visible_state", "fact_class", "authority"})
        self.assertEqual(set(asdict(view)), {"tick", "motion", "source", "confidence", "readings"})
