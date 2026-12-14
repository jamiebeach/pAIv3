"""Elapsed-time channel controls. Inputs are confirmed half-open intervals in ms."""
from array import array
from collections import deque
from math import exp, expm1

TAUS_MS = (1000, 4000, 16000, 64000)


def interval(last_end, start, end, value):
    if type(start) is not int or type(end) is not int or not 0 <= start < end:
        raise ValueError("invalid interval")
    if value not in (-1, 0, 1):
        raise ValueError("invalid signed observation")
    if end <= last_end:
        return False
    if start < last_end:
        raise ValueError("partially overlapping intervals")
    return True


class Traces:
    __slots__ = ("anchor", "values")

    def __init__(self):
        self.anchor = 0
        self.values = array("d", [0.0] * len(TAUS_MS))

    def update(self, start, end, value):
        if not interval(self.anchor, start, end, value):
            return
        # Decay old evidence over all elapsed time. Add only the observed interval.
        for i, tau in enumerate(TAUS_MS):
            self.values[i] = (self.values[i] * exp((self.anchor - end) / tau)
                              - value * expm1((start - end) / tau))
        self.anchor = end

    def at(self, instant):
        if instant < self.anchor:
            raise ValueError("cannot reconstruct an earlier state")
        return tuple(x * exp((self.anchor - instant) / tau)
                     for x, tau in zip(self.values, TAUS_MS))


class Window:
    """Five seconds of aligned signed intervals. Equal neighbours can be merged."""
    __slots__ = ("anchor", "intervals")

    def __init__(self):
        self.anchor = 0
        self.intervals = deque()

    def update(self, start, end, value):
        if not interval(self.anchor, start, end, value):
            return
        q = self.intervals
        while q and q[0][1] <= end - 5000:
            q.popleft()
        if q and q[-1][1] == start and q[-1][2] == value:
            start = q.pop()[0]
        # The shortest physical interval in this fixture is 500 ms.
        if len(q) >= 16:
            raise ValueError("exceeded fixture window capacity")
        q.append((start, end, value))
        self.anchor = end

    def integral(self):
        return sum((end - max(start, self.anchor - 5000)) * value
                   for start, end, value in self.intervals)


class Vote:
    __slots__ = ("anchor", "samples")

    def __init__(self):
        self.anchor = 0
        self.samples = deque(maxlen=5)

    def update(self, start, end, value):
        if interval(self.anchor, start, end, value):
            self.samples.append(value)
            self.anchor = end
