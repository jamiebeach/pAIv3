"""Finite synthetic event schedules. No wall clock or live scheduler."""
import argparse
import json
import random
from dataclasses import asdict, dataclass
from pathlib import Path

# Later command processing must never undo a stop in the same instant.
ORDER = ("cancel", "loss", "pause", "redirect", "recover", "resume", "sense", "advice", "move")


def canonical(value):
    return json.dumps(value, sort_keys=True, separators=(",", ":"))


@dataclass(frozen=True)
class Event:
    tick: int
    kind: str
    # Sequence at source for observations, goal revision for advice/motion.
    number: int = 0
    value: str = ""

    def key(self):
        return self.tick, ORDER.index(self.kind), self.number, self.value


@dataclass
class State:
    tick: int = 0
    goal: str | None = "east"
    revision: int = 1
    paused: bool = False
    online: bool = True
    last_sequence: int = -1
    observation: str | None = None
    steps: int = 0
    stop_tick: int = -1

    def apply(self, event):
        if event.tick < self.tick:
            raise ValueError("time moved backwards")
        self.tick = event.tick
        kind = event.kind
        if kind == "cancel":
            self.goal = None
            self.revision += 1
        elif kind == "loss":
            self.online = False
            self.observation = None
        elif kind == "pause":
            self.paused = True
            self.stop_tick = self.tick
        elif kind == "redirect":
            if not self.goal:
                return "ended"
            self.goal = event.value
            self.revision += 1
        elif kind == "recover":
            if self.online:
                return "already online"
            self.online = True
            # Source watermark at recovery excludes observations from the outage.
            self.last_sequence = max(event.number, self.last_sequence)
        elif kind == "resume":
            if not self.goal or self.stop_tick == self.tick:
                return "held"
            self.paused = False
        elif kind == "sense":
            if not self.online:
                return "offline"
            if event.number <= self.last_sequence:
                return "duplicate or delayed"
            self.last_sequence = event.number
            self.observation = event.value
        elif kind in ("move", "advice"):
            if not self.goal or self.revision != event.number or self.goal != event.value:
                return "obsolete"
            if self.paused or not self.online or self.observation != "clear":
                return "held"
            if kind == "move":
                self.steps += 1
                self.observation = None
                return "moved"
            return "applicable"
        else:
            raise ValueError("unknown event")
        return kind


class Replay:
    """Only pending fixture events and present state are checkpointed."""

    def __init__(self, events, state=None):
        self.pending = sorted(events, key=Event.key, reverse=True)
        self.state = state or State()
        if self.pending and self.pending[-1].tick < self.state.tick:
            raise ValueError("past event")

    def checkpoint(self):
        return canonical(dict(version=1, state=asdict(self.state),
                              pending=[asdict(e) for e in self.pending]))

    @classmethod
    def restore(cls, snapshot):
        doc = json.loads(snapshot)
        if doc["version"] != 1:
            raise ValueError("unsupported checkpoint")
        return cls((Event(**e) for e in doc["pending"]), State(**doc["state"]))

    def step(self):
        event = self.pending.pop()
        verdict = self.state.apply(event)
        return canonical(dict(event=asdict(event), verdict=verdict, state=asdict(self.state)))


def schedule(seed, silence):
    if silence < 1:
        raise ValueError("silence must be positive")
    end = 5 + silence
    events = [
        Event(0, "sense", 1, "clear"), Event(1, "move", 1, "east"),
        Event(2, "sense", 2, "clear"), Event(2, "sense", 2, "clear"),
        Event(2, "sense", 1, "blocked"), Event(3, "pause"),
        Event(3, "move", 1, "east"), Event(4, "redirect", value="west"),
        Event(4, "advice", 1, "east"), Event(5, "loss"),
        Event(5, "sense", 3, "clear"), Event(5, "move", 2, "west"),
        Event(end, "recover", 3), Event(end, "resume"),
        Event(end, "sense", 3, "clear"), Event(end, "move", 2, "west"),
        Event(end+1, "sense", 4, "clear"), Event(end+1, "advice", 2, "west"),
        Event(end+1, "move", 2, "west"), Event(end+2, "sense", 5, "clear"),
        Event(end+2, "move", 2, "west"), Event(end+2, "cancel"),
    ]
    random.Random(seed).shuffle(events)
    return events


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--seed", type=int, default=7)
    parser.add_argument("--silence", type=int, default=60)
    parser.add_argument("--resume", type=Path)
    args = parser.parse_args()
    replay = (Replay.restore(args.resume.read_text(encoding="utf-8")) if args.resume
              else Replay(schedule(args.seed, args.silence)))
    while replay.pending:
        print(replay.step())
