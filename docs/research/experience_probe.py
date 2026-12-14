"""Offline illustrations for the continued-experience review. Python 3, no dependencies.

No pAI imports, real observations, network access or model calls. The first
example uses invented token costs. The second learns from synthetic motion
in a world with an explicitly planted statistical regularity.
"""

import math
import random
from statistics import mean


def packing_example():
    # All rows are independent optional items. Never skip through dialogue.
    rows = [("impression", 140), ("long memory", 125), ("reference", 45)]
    for skip in (False, True):
        kept, left = [], 240
        for name, cost in rows:
            if cost > left:
                if skip:
                    continue
                break
            kept.append(name)
            left -= cost
        assert kept == (["impression", "reference"] if skip else ["impression"])
        print("skip" if skip else "stop", kept, "unused", left)


def response(duration, time, mode="steady"):
    if time >= 12 and mode == "off":
        return "off", None, None
    gap = time >= 12 and mode == "gap"
    held = min(duration, time, 12 if gap else math.inf)
    status = "unknown" if gap else "held" if time < duration else "released"
    onset = None if gap else math.exp(-time / 4) if time < duration else 0.0
    residue = (1 - math.exp(-held / 20)) * math.exp(-(time - held) / 60)
    return status, onset, residue


def check_contact():
    assert response(30, 14)[1] < response(30, 2)[1]
    assert response(30, 14)[2] > response(30, 2)[2]
    assert response(30, 45)[0] == "released"
    assert response(30, 45)[2] > response(30, 90)[2] > 0
    assert response(30, 45, "gap")[0] == "unknown"
    assert response(30, 45, "gap")[2] == response(12, 45)[2]
    assert response(30, 45, "off") == ("off", None, None)
    print("contact checks passed")


def trial(rng, agreement):
    # A moving dot crosses a gate, then pauses at the centre. Predict
    # which exit it will take. Both histories visit both sides equally.
    direction = rng.choice((-1, 1))
    fast = slow = last = total = 0
    short_window = []
    for side in [-direction] * 6 + [direction] * 6:
        last = -side if rng.random() < 0.20 else side
        total += last
        short_window = (short_window + [last])[-5:]
        fast += (last - fast) * (1 - math.exp(-1 / 4))
        slow += (last - slow) * (1 - math.exp(-1 / 16))
    # All trajectories now give the same final two centre samples.
    fast *= math.exp(-2 / 4)
    slow *= math.exp(-2 / 16)
    keys = (0, sign(total), last, sign(fast - slow), sign(sum(short_window)))
    exit_side = direction if rng.random() < agreement else -direction
    return keys, int(exit_side == 1)


def sign(x):
    return (x > 0) - (x < 0)


def prediction_example():
    # Five small conditional frequency tables with Laplace smoothing.
    # Train on past outcomes. Freeze before evaluating any test world.
    counts = [{} for _ in range(5)]
    rng = random.Random(1214)
    for _ in range(2000):
        keys, target = trial(rng, 0.85)
        for table, key in zip(counts, keys):
            pair = table.setdefault(key, [1, 1])
            pair[target] += 1

    print("Brier loss         present    sum   last   traces  vote  guarded")
    for name, rate in (("familiar", 0.85), ("random", 0.50), ("reversed", 0.15)):
        rng = random.Random(1215)  # matched histories across worlds
        errors = [[] for _ in counts]
        guarded = []
        for _ in range(4000):
            keys, target = trial(rng, rate)
            # Pick a forecaster from *earlier* outcomes only. Cold start
            # uses the base rate. Each outcome arrives before the next trial.
            pick = 0
            if len(guarded) >= 64 and sum(errors[3][-64:]) < sum(errors[0][-64:]):
                pick = 3
            for table, key, losses in zip(counts, keys, errors):
                left, right = table.get(key, (1, 1))
                losses.append((right / (right + left) - target) ** 2)
            guarded.append(errors[pick][-1])
        scores = [mean(e) for e in errors + [guarded]]
        print(f"{name:18}", *(f"{value:6.3f}" for value in scores))
        if name == "familiar":
            assert scores[3] < scores[2] < scores[0]
        else:
            assert scores[0] < scores[3]


if __name__ == "__main__":
    packing_example()
    check_contact()
    prediction_example()
