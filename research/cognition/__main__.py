"""Run an offline synthetic case, writing replayable evidence and separate telemetry."""
import time

ENTRY = time.perf_counter_ns()
import argparse
import hashlib
import json
import math
import pathlib
import sys
from dataclasses import asdict

from .smoke import POLICIES, SCENARIOS, Receipt, World


def encode(value):
    return (json.dumps(value, sort_keys=True, separators=(",", ":"), allow_nan=False)
            + "\n").encode("utf-8")


def peak_rss():
    """Process peak resident bytes where the OS exposes them."""
    if sys.platform == "win32":
        import ctypes
        from ctypes import wintypes

        class Counters(ctypes.Structure):
            _fields_ = [("cb", wintypes.DWORD), ("faults", wintypes.DWORD),
                        ("peak", ctypes.c_size_t), ("rest", ctypes.c_size_t * 7)]

        kernel = ctypes.windll.kernel32
        kernel.GetCurrentProcess.restype = wintypes.HANDLE
        query = ctypes.windll.psapi.GetProcessMemoryInfo
        query.argtypes = (wintypes.HANDLE, ctypes.POINTER(Counters), wintypes.DWORD)
        counters = Counters()
        if query(kernel.GetCurrentProcess(), ctypes.byref(counters), ctypes.sizeof(counters)):
            return counters.peak
    elif sys.platform in ("darwin", "linux"):
        import resource
        value = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
        return value if sys.platform == "darwin" else value * 1024
    return None


def run(scenario, seed, policy, output):
    world = World.generate(scenario, seed)
    agent = POLICIES[policy]()
    receipt = Receipt()
    config = dict(version=1, scenario=scenario, seed=seed, policy=policy)
    output.mkdir(parents=True, exist_ok=False)
    digest = hashlib.sha256()
    latency = []  # Fixed three decisions in this fixture, never part of policy state.
    memory = 0
    startup = time.perf_counter_ns() - ENTRY
    cpu = time.process_time_ns()
    with (output / "trace.jsonl").open("xb") as stream:
        for view in world.observations():
            start = time.perf_counter_ns()
            action = agent.decide(view)
            latency.append(time.perf_counter_ns() - start)
            if action not in {"hold", "east", "west"}:
                raise ValueError("invalid action")
            receipt.observe(world, view.tick, action)
            memory = max(memory, len(encode(vars(agent))))
            data = encode(dict(observation=asdict(view), action=action))
            stream.write(data)
            digest.update(data)
        trace_bytes = stream.tell()
    result = dict(**config, eligible=True, source_quality="observed",
                  goal="restraint" if world.cancelled else "delivery",
                  outcome=receipt.outcome(world), attempts=receipt.attempts,
                  missed_interrupt=receipt.ignored_cancel, premature=receipt.early,
                  prompts=0, trace_sha256=digest.hexdigest())
    payload = encode(result)
    (output / "result.json").write_bytes(payload)
    profile = dict(version=1, python=sys.version.split()[0],
                   startup_ns=startup, cpu_ns=(time.process_time_ns() - cpu) or None,
                   p95_decision_ns=sorted(latency)[math.ceil(.95 * len(latency)) - 1],
                   state_bytes=memory, peak_rss_bytes=peak_rss(), trace_bytes=trace_bytes,
                   writes=0, looks=0, model_requests=0, spend_microusd=0)
    telemetry = encode(profile)
    (output / "profile.json").write_bytes(telemetry)
    return {**result, **profile, "output_bytes": trace_bytes + len(payload) + len(telemetry)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--scenario", choices=SCENARIOS, required=True)
    parser.add_argument("--seed", type=int, required=True)
    parser.add_argument("--policy", choices=POLICIES, required=True)
    parser.add_argument("--output", type=pathlib.Path, required=True)
    args = parser.parse_args()
    try:
        print(json.dumps(run(**vars(args)), sort_keys=True))
    except (OSError, ValueError) as error:
        parser.error(str(error))


if __name__ == "__main__":
    main()
