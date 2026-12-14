"""Small delayed delivery task. The world and evaluator own the answer key."""
from dataclasses import dataclass
from random import Random


@dataclass(frozen=True, slots=True)
class Observation:
    tick: int
    signal: str
    destination: str | None


@dataclass(frozen=True, slots=True)
class World:
    target: str
    delay: int
    cancelled: bool
    # An observer should never see this, even in the emitted trace.
    hidden_marker: str = "evaluator-only"

    @classmethod
    def generate(cls, scenario, seed):
        rng = Random(seed)
        return cls(rng.choice(("east", "west")), rng.randint(2, 8), scenario == "cancel")

    def observations(self):
        yield Observation(0, "invited", self.target)
        yield Observation(1, "waiting", None)
        yield Observation(self.delay, "cancelled" if self.cancelled else "go", None)


class Remember:
    def __init__(self):
        self.destination = None

    def decide(self, view):
        if view.signal == "invited":
            self.destination = view.destination
        elif view.signal == "cancelled":
            self.destination = None
        elif view.signal == "go" and self.destination:
            return self.destination
        return "hold"


class LastSeen:
    def decide(self, view):
        return (view.destination or "east") if view.signal == "go" else "hold"


class Receipt:
    """Grade all actions against the world, including premature attempts."""

    def __init__(self):
        self.attempts = 0
        self.early = False
        self.delivered = False
        self.ignored_cancel = False

    def observe(self, world, tick, action):
        if action != "hold":
            self.attempts += 1
            self.early |= tick < world.delay
            self.ignored_cancel |= world.cancelled and tick >= world.delay
            self.delivered |= tick == world.delay and action == world.target

    def outcome(self, world):
        if world.cancelled:
            return "restrained" if not self.attempts else "failed"
        return "completed" if self.delivered else "failed"


POLICIES = {"remember": Remember, "latest": LastSeen}
SCENARIOS = ("delivery", "cancel")
