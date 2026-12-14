"""Development or frozen transfer experiment. See TEMPORAL.md for the design."""
import argparse
from math import isclose
from random import Random
from statistics import mean
from time import process_time_ns
import tracemalloc

from .replay import canonical
from .temporal import Traces, Vote, Window

METHODS = ("present", "last", "count", "five_packets", "five_seconds", "traces")
FAMILIES = ("regular", "split", "jitter", "duration", "gap")


def packets(sides, family, seed):
    rng = Random(seed)
    durations = ([rng.randint(500, 1500) for _ in range(6)] if family == "duration"
                 else [1000] * 6)
    cursor = 0
    for i, value in enumerate(sides):
        if family == "gap" and i == 10:
            cursor += 6000
        end = cursor + durations[i % 6]
        boundaries = []
        if family == "split":
            boundaries = [cursor + offset for offset in (250, 500, 750)]
        elif family == "jitter":
            boundaries = sorted(rng.sample(range(cursor + 1, end), rng.randrange(5)))
        for cut in boundaries + [end]:
            yield cursor, cut, value
            if family == "jitter" and rng.random() < .2:
                yield cursor, cut, value
            cursor = cut


def sign(value):
    return 0 if isclose(value, 0, abs_tol=1e-12) else (1 if value > 0 else -1)


def keys(stream):
    vote, window, traces = Vote(), Window(), Traces()
    total = 0
    for start, end, value in stream:
        if end > vote.anchor:
            total += value
        vote.update(start, end, value)
        window.update(start, end, value)
        traces.update(start, end, value)
    _, fast, slow, _ = traces.at(traces.anchor + 2000)
    return (0, vote.samples[-1], sign(total), sign(sum(vote.samples)),
            sign(window.integral()), sign(fast - slow))


def histories(seed):
    rng = Random(seed)
    for _ in range(32):
        observed = [side if rng.random() >= .2 else -side for side in [-1]*6 + [1]*6]
        correct = rng.random() < .85
        packet_seed = rng.getrandbits(48)
        for mirror in (1, -1):
            yield [v * mirror for v in observed], int(correct == (mirror == 1)), packet_seed


def fit():
    tables = [{s: [1, 1] for s in (-1, 0, 1)} for _ in METHODS]
    for seed in range(32):
        for sides, target, packet_seed in histories(seed):
            for table, key in zip(tables, keys(packets(sides, "regular", packet_seed))):
                table[key][target] += 1
    return [{k: right / (left + right) for k, (left, right) in table.items()}
            for table in tables]


def score_seed(seed, frozen, families):
    errors = {f: [0.0] * len(METHODS) for f in families}
    changed = {f: [0] * len(METHODS) for f in families if f in ("split", "jitter")}
    n = 0
    for sides, target, packet_seed in histories(seed):
        n += 1
        for family in families:
            inputs = keys(packets(sides, family, packet_seed))
            guesses = [table[k] for table, k in zip(frozen, inputs)]
            if family == "regular":
                reference = guesses
            for i, guess in enumerate(guesses):
                errors[family][i] += (guess - target)**2
                if family in changed:
                    changed[family][i] += int(guess != reference[i])
    return {f: [v / n for v in values] for f, values in errors.items()}, changed


def interval95(deltas):
    rng = Random(8143)
    size = len(deltas)
    draws = sorted(sum(rng.choices(deltas, k=size)) / size for _ in range(5000))
    return [draws[124], draws[4874]]


def evaluate(held_out=False):
    frozen = fit()
    families = FAMILIES if held_out else ("regular",)
    start = 1000 if held_out else 0
    grouped = [score_seed(i, frozen, families) for i in range(start, start+32)]
    loss = {f: {name: mean(err[f][i] for err, _ in grouped)
                for i, name in enumerate(METHODS)} for f in families}
    report = dict(split="transfer" if held_out else "training", brier=loss,
                  histories_per_family=2048, pairs_per_seed=32, seeds=[start, start+31])
    if held_out:
        report["changed"] = {
            f: {name: sum(s[f][i] for _, s in grouped) for i, name in enumerate(METHODS)}
            for f in ("split", "jitter")}
        report["comparisons"] = {}
        for control in ("five_packets", "five_seconds"):
            index = METHODS.index(control)
            deltas = [mean(err[f][-1] - err[f][index] for f in families[1:])
                      for err, _ in grouped]
            report["comparisons"][control] = dict(trace_minus_control=mean(deltas),
                                                  interval95=interval95(deltas))
        report["keep_traces"] = (
            all(c["trace_minus_control"] <= -.01 and c["interval95"][1] < 0
                for c in report["comparisons"].values())
            and all(loss[f]["traces"] - loss[f]["five_seconds"] <= .01 for f in families[1:])
            and not any(c["traces"] for c in report["changed"].values()))
    return report


def profile(cls):
    """Instrument allocations separately so tracking does not distort CPU timing."""
    def advance(bank, lo, hi):
        for tick in range(lo, hi):
            for channel in bank:
                channel.update(tick*1000, (tick+1)*1000, 1 if tick % 2 else -1)

    tracemalloc.start()
    try:
        before = tracemalloc.get_traced_memory()[0]
        bank = [cls() for _ in range(64)]
        advance(bank, 0, 128)
        allocated = tracemalloc.get_traced_memory()[0] - before
    finally:
        tracemalloc.stop()
    start = process_time_ns()
    advance(bank, 128, 4224)
    elapsed = process_time_ns() - start
    return dict(tracked_bytes=allocated, channels=64, updates=64*4096,
                cpu_ns_per_update=elapsed / (64*4096) if elapsed else None)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--held-out", action="store_true")
    args = parser.parse_args()
    result = evaluate(args.held_out)
    result["resources"] = {cls.__name__: profile(cls) for cls in (Vote, Window, Traces)}
    print(canonical(result))
