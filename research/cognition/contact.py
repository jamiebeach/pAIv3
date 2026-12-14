"""Single-source synthetic contact. Confirmed intervals only, no polling."""
from dataclasses import asdict, dataclass
from math import exp
import tracemalloc

from .replay import canonical

EXPIRE_MS = 180_000


@dataclass(frozen=True, slots=True)
class Sample:
    state: str
    region: str | None
    onset: float | None
    residue: float | None


@dataclass(slots=True)
class Contact:
    """One permitted simulated channel. Replace it on a new authorization."""
    epoch: int
    permitted: bool = False
    seq: int = -1
    anchor: int = 0
    region: str | None = None
    kind: str = "unknown"
    continuous_ms: int = 0
    intensity: float = 0.0

    def withdraw(self):
        # Withdrawal is authoritative even during loss or delayed delivery.
        self.permitted = False
        self.clear()
        self.anchor = 0
        self.seq = -1

    def clear(self):
        self.kind = "unknown"
        self.region = None
        self.continuous_ms = 0
        self.intensity = 0.0

    def apply(self, epoch, seq, kind, at, *, region=None, start=None):
        """at is the observation end. A hold certifies exactly [start, at)."""
        if not self.permitted or self.epoch != epoch or seq <= self.seq or at < self.anchor:
            return False
        if kind not in ("hold", "click", "release", "gap"):
            raise ValueError(kind)
        if kind in ("hold", "click") and region not in ("arm", "shoulder"):
            raise ValueError("unknown synthetic region")
        if kind == "hold":
            if type(start) is not int or start >= at:
                raise ValueError("hold needs positive confirmed duration")
            if start < self.anchor:
                return False
        elif start is not None:
            raise ValueError("only holds have duration")
        boundary = start if kind == "hold" else at
        if boundary - self.anchor >= EXPIRE_MS:
            self.clear()
        if kind in ("hold", "click") and region != self.region:
            self.clear()
            self.region = region
        prior = self.intensity * exp(-(boundary - self.anchor) / 60000)
        if kind == "hold":
            duration = at - start
            contiguous = self.kind == "held" and start == self.anchor
            self.continuous_ms = (self.continuous_ms if contiguous else 0) + duration
            self.intensity = 1 - (1 - prior) * exp(-duration / 20000)
            self.kind = "held"
        else:
            self.continuous_ms = 0
            self.intensity = prior
            self.kind = {"click": "click", "gap": "unknown", "release": "released"}[kind]
        self.anchor, self.seq = at, seq
        return True

    def sample(self, at):
        if not self.permitted:
            return Sample("off", None, None, None)
        if at < self.anchor:
            raise ValueError("earlier sample than last observation")
        age = at - self.anchor
        if age >= EXPIRE_MS:
            return Sample("expired", None, None, None)
        if self.kind == "held" and not age:
            return Sample("held", self.region, exp(-self.continuous_ms / 4000), self.intensity)
        if self.kind == "click" and not age:
            return Sample("click", self.region, 1.0, self.intensity)
        # Released describes the last known edge. No continued signal is inferred.
        released = self.kind == "released"
        return Sample("released" if released else "unknown", self.region,
                      0.0 if released else None, self.intensity * exp(-age / 60000))


def experiment(hz, scenario):
    if hz not in (1, 10) or scenario not in ("hold", "loss", "withdraw", "clicks", "brushes"):
        raise ValueError("unsupported synthetic case")
    channel = Contact(1, permitted=True)
    # Each run has one initial contact or a set of distinct short events.
    count = 0
    first = None
    observations = []
    events = 0
    step = 1000 // hz
    last = 12000 if scenario in ("loss", "withdraw") else 30000
    for t in range(step, last + 1, step):
        if scenario in ("clicks", "brushes"):
            if t % 2000 == 0:
                count += 1
                first = t if first is None else first
                if scenario == "clicks":
                    channel.apply(1, events, "click", t, region="arm")
                    events += 1
                else:
                    channel.apply(1, events, "hold", t, start=t-100, region="arm")
                    channel.apply(1, events+1, "release", t)
                    events += 2
        else:
            first, count = 0, 1
            channel.apply(1, events, "hold", t, start=t-step, region="arm")
            events += 1
            if t == 12000 and scenario == "loss":
                channel.apply(1, events, "gap", t)
                events += 1
            elif t == 12000 and scenario == "withdraw":
                channel.withdraw()
            elif t == 30000:
                channel.apply(1, events, "release", t)
                events += 1
        if t in (2000, 14000, 30000):
            observations.append((t, channel.sample(t)))
    for t in (14000, 30000, 45000, 90000, 180000, 86400000):
        if t > last:
            observations.append((t, channel.sample(t)))
    return dict(scenario=scenario, hz=hz, contact_count=count, events=events,
                single_impulse_at_45s=exp(-(45000-first) / 60000) if channel.permitted else None,
                samples=[dict(at_ms=t, **asdict(sample)) for t, sample in observations])


def profile():
    tracemalloc.start()
    try:
        before = tracemalloc.get_traced_memory()[0]
        channels = [Contact(1, permitted=True) for _ in range(64)]
        for c in channels:
            c.apply(1, 1, "hold", 15000, start=0, region="arm")
        size = tracemalloc.get_traced_memory()[0] - before
    finally:
        tracemalloc.stop()
    return dict(channels=len(channels), tracked_bytes=size, bytes_per_channel=size / len(channels),
                effective_expiry_ms=EXPIRE_MS, durable_writes=0, idle_updates=0, model_calls=0)


if __name__ == "__main__":
    print(canonical(dict(version=1, resources=profile(), trials=[
        experiment(hz, name) for name in ("hold", "clicks", "brushes", "loss", "withdraw")
        for hz in (1, 10)])))
