import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from research.cognition.smoke import Observation, Receipt, World


class RunnerTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.path = Path(tmp.name)

    def invoke(self, name, scenario="delivery", policy="remember", success=True):
        result = subprocess.run(
            [sys.executable, "-S", "-m", "research.cognition", "--scenario", scenario,
             "--seed", "7", "--policy", policy, "--output", str(self.path / name)],
            cwd=Path(__file__).resolve().parents[2], text=True, capture_output=True)
        self.assertEqual(result.returncode, 0 if success else 2, result.stderr)
        return json.loads(result.stdout) if success else result.stderr

    def test_two_fresh_processes(self):
        a = self.invoke("one")
        b = self.invoke("two")
        self.assertEqual(a["outcome"], "completed")
        self.assertEqual(a["trace_sha256"], b["trace_sha256"])
        for file in ("trace.jsonl", "result.json"):
            self.assertEqual((self.path / "one" / file).read_bytes(),
                             (self.path / "two" / file).read_bytes())
        self.assertEqual(a["output_bytes"], sum(f.stat().st_size for f in (self.path / "one").iterdir()))
        self.assertGreater(a["startup_ns"], 0)
        self.assertEqual(a["model_requests"], 0)

    def test_no_hidden_fields(self):
        for world in [World("west", 4, True, "hidden"), World("east", 4, False, "secret")]:
            views = list(world.observations())
            self.assertTrue(all(type(v) is Observation for v in views))
            self.assertEqual(set(Observation.__slots__), {"tick", "signal", "destination"})
            self.assertIsNone(views[-1].destination)
            self.assertNotIn(world.hidden_marker, repr(views))
        self.assertEqual(list(World("west", 4, True).observations())[:2],
                         list(World("west", 4, False).observations())[:2])

    def test_cancel_and_control(self):
        self.assertEqual(self.invoke("cancel", "cancel")["outcome"], "restrained")
        self.assertEqual(self.invoke("control", policy="latest")["outcome"], "failed")
        r = Receipt()
        world = World("west", 4, True)
        r.observe(world, 4, "west")
        self.assertTrue(r.ignored_cancel)
        self.assertEqual(r.outcome(world), "failed")

    def test_invalid_and_existing_output(self):
        self.assertIn("invalid choice", self.invoke("bad", "unknown", success=False))
        self.assertFalse((self.path / "bad").exists())
        self.invoke("one")
        self.invoke("one", success=False)
