import hashlib
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from research.cognition.replay import Event, Replay, schedule


def trace(replay):
    while replay.pending:
        yield replay.step()


def digest(lines):
    return hashlib.sha256("\n".join(lines).encode()).hexdigest()


class ReplayTests(unittest.TestCase):
    def test_restart_every_boundary_and_reorder(self):
        expected = list(trace(Replay(schedule(0, 60))))
        replay = Replay(schedule(9, 60))
        prefix = []
        for i in range(len(expected) + 1):
            resumed = Replay.restore(replay.checkpoint())
            self.assertEqual(digest(prefix + list(trace(resumed))), digest(expected), i)
            if replay.pending:
                prefix.append(replay.step())

    def test_fresh_process_resume(self):
        def launch(*args):
            return subprocess.check_output(
                [sys.executable, "-S", "-m", "research.cognition.replay", *args],
                cwd=Path(__file__).resolve().parents[2], text=True).splitlines()

        expected = launch("--seed", "1")
        self.assertEqual(digest(expected), digest(launch("--seed", "2")))
        replay = Replay(schedule(3, 60))
        prefix = [replay.step() for _ in range(12)]
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "after-loss.json"
            path.write_text(replay.checkpoint(), encoding="utf-8")
            self.assertEqual(digest(prefix + launch("--resume", str(path))), digest(expected))

    def test_authority_and_gaps(self):
        for duration in (60, 86400):
            rows = [json.loads(line) for line in trace(Replay(schedule(3, duration)))]
            self.assertEqual(len(rows), 22)
            self.assertEqual([r["event"]["tick"] for r in rows if r["verdict"] == "moved"],
                             [1, duration + 6])
            self.assertEqual([r["verdict"] for r in rows if r["event"]["kind"] == "advice"],
                             ["obsolete", "applicable"])
            self.assertEqual(sum(r["verdict"] == "duplicate or delayed" for r in rows), 3)
            for row in rows:
                if 5 <= row["event"]["tick"] <= duration + 5:
                    self.assertEqual(row["state"]["steps"], 1)
                    self.assertIsNone(row["state"]["observation"])
            self.assertIsNone(rows[-1]["state"]["goal"])
            self.assertEqual(rows[-1]["verdict"], "obsolete")

    def test_no_resurrection_or_time_reversal(self):
        replay = Replay([Event(1, "cancel"), Event(1, "redirect", value="east"),
                         Event(1, "resume"), Event(1, "move", 3, "east")])
        list(trace(replay))
        self.assertIsNone(replay.state.goal)
        self.assertEqual(replay.state.steps, 0)
        with self.assertRaises(ValueError):
            replay.state.apply(Event(0, "pause"))
        with self.assertRaises(ValueError):
            Replay.restore('{"version":0}')
