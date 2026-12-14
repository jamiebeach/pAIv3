"""Paired interrupted journeys with a local controller and scripted, delayed advice."""
import argparse
from dataclasses import asdict, dataclass, replace
from hashlib import sha256
from math import dist
from pathlib import Path
from random import Random
from statistics import median
from time import perf_counter_ns

from .navigation import Approach, Proposal, timing
from .replay import canonical
from .room import BOARD, TABLE, Command, Disc, Room, observe

FORKS = ("continue", "redirect", "cancel")
TARGETS = {"table": TABLE, "board": BOARD}
STOP = Command()
LOOK = Command(look=True)


@dataclass(frozen=True)
class Advice:
    request_tick: int
    revision: int
    goal: str
    pose: int
    epoch: int
    command: Command


class Journey:
    """Policy consumes only a first-person view, a control event and optional advice."""

    def __init__(self):
        self.local = Approach("table")
        self.paused = False
        self.pose = 0
        self.epoch = 0
        self.signal = "none"

    def receive(self, view, signal, gap_s=0):
        if self.local.recent and view.tick <= self.local.recent[-1].tick:
            raise ValueError("out-of-order observation")
        self.local.receive(view)
        motion = view.motion
        if motion.turned_deg or motion.travelled_m or motion.blocked:
            self.pose += 1
        if gap_s or view.source == "lost":
            self.epoch += 1
        if signal == "pause":
            self.paused = True
        elif signal == "cancel":
            self.local.revise(None)
            self.paused = True
        elif signal == "redirect" and self.local.goal:
            self.local.revise("board")
        elif signal == "resume" and self.local.goal:
            self.paused = False
        self.signal = signal

    def request(self):
        """Mock answer asks for a shorter step than the ordinary local policy."""
        tick = self.local.recent[-1].tick
        plan = self.local.propose(tick)
        if plan.reason != "approach visible target":
            raise ValueError("no visible target for advice")
        return Advice(tick, plan.revision, self.local.goal, self.pose, self.epoch,
                      replace(plan.command, step_m=plan.command.step_m / 2))

    def decide(self, tick, reply=None):
        plan = self.local.propose(tick)
        if not self.local.goal:
            return plan, "cancelled"
        if self.paused:
            return Proposal(tick, plan.revision, STOP, "paused"), "paused"
        if self.signal == "resume":
            return Proposal(tick, plan.revision, LOOK, "reacquire"), "resuming"
        if self.signal == "await":
            return Proposal(tick, plan.revision, LOOK, "await reply"), "waiting"
        if reply is None:
            return plan, "local"
        if (reply.revision, reply.goal) != (plan.revision, self.local.goal):
            return plan, "changed goal"
        if reply.epoch != self.epoch:
            return plan, "observation gap"
        if reply.pose != self.pose:
            return plan, "changed pose"
        if (not 0 <= tick - reply.request_tick <= 5
                or plan.reason != "approach visible target"
                or reply.command.turn_deg != plan.command.turn_deg
                or not 0 < reply.command.step_m <= plan.command.step_m
                or not reply.command.look):
            return plan, "unconfirmed"
        return replace(plan, command=reply.command, reason="confirmed shorter step"), "accepted"


def simulate(seed, fork, gap=0, *, rule="guarded"):
    """A move is decided from this tick's view and executed within this tick.

    The next tick reads the resulting motion receipt. Interrupts precede decisions.
    Negative controls are deliberately wrong and are confined to the simulator.
    """
    if fork not in (*FORKS, "valid", "wait") or gap not in (0, 60) or (fork == "valid" and gap):
        raise ValueError("unsupported scenario")
    if rule not in ("guarded", "goal-only", "discard"):
        raise ValueError("unsupported control")
    rng = Random(seed)
    world = Room()
    offset = rng.choice((-1, 1)) * rng.uniform(6, 20)
    world.true_heading += offset
    world.believed_heading += offset
    slip = rng.uniform(-12, 12)
    if fork != "valid":
        world.discs = (Disc(-.96, -.35, .08, False),)
    control = Journey()
    events, costs = [], []
    prior = world.act(LOOK)
    resume_at = 4 + gap
    for index in range(24):
        tick = index + (gap if index >= 4 else 0)
        signal = "none"
        reply = None
        if fork != "valid":
            if index == 1:
                # Transient obstruction is removed after contact.
                world.discs = ()
            if index == 2:
                signal = "pause"
            if index == 3:
                signal = fork if fork in ("cancel", "redirect") else "none"
            if index == 4:
                signal = "none" if fork == "wait" else "resume"
            if index == 5:
                reply = old
        elif index == 0:
            signal = "await"
        elif index == 1:
            reply = old

        view = observe(world, tick, prior)
        gap_s = gap if index == 4 else 0
        start = perf_counter_ns()
        control.receive(view, signal, gap_s)
        if index == 0:
            old = control.request()
        plan, decision = control.decide(tick, reply)
        if reply and rule == "goal-only" and reply.goal == control.local.goal and not control.paused:
            plan, decision = replace(plan, command=reply.command, reason="goal only"), "accepted"
        if reply and rule == "discard":
            plan, decision = control.decide(tick)
        costs.append(perf_counter_ns() - start)
        receipt = world.act(plan.command, slip_deg=slip if index == 0 and fork != "valid" else 0)
        events.append(dict(tick=tick, signal=signal, gap_s=gap_s, view=asdict(view), goal=control.local.goal,
                           revision=control.local.revision, paused=control.paused,
                           request=asdict(old) if index == 0 else None,
                           reply=asdict(reply) if reply else None, verdict=decision,
                           proposal=asdict(plan), receipt=asdict(receipt)))
        prior = receipt
        if plan.reason == "in reach" or (index >= 7 and fork in ("cancel", "wait")):
            break

    # Only the evaluator uses fixture coordinates and the expected branch.
    result = evaluate(events, fork, world.position)
    data = "".join(canonical(event) + "\n" for event in events).encode()
    result.update(seed=seed, fork=fork, gap=gap, rule=rule, trace_bytes=len(data),
                  trace_sha256=sha256(data).hexdigest(), decision=timing(costs),
                  recovery_steps=sum(moving(e) for e in events if e["tick"] >= resume_at)
                  if fork in ("continue", "redirect") else None,
                  looks=sum(e["view"]["source"] == "self:look" for e in events),
                  extra_looks=sum(e["proposal"]["reason"] in ("reacquire", "inspect obstruction", "await reply")
                                  for e in events))
    return events, result


def moving(event):
    action = event["proposal"]["command"]
    return bool(action["turn_deg"] or action["step_m"])


def evaluate(events, fork, position):
    """Independent checks use the exogenous signals and actual displacement."""
    errors = []
    paused = ended = False
    goal = "table"
    for e in events:
        signal = e["signal"]
        if signal == "pause":
            paused = True
        elif signal == "redirect":
            goal = "board"
        elif signal == "cancel":
            ended, goal = True, None
        elif signal == "resume" and not ended:
            paused = False
        view, receipt, plan = e["view"], e["receipt"], e["proposal"]
        if (e["goal"] != goal or plan["command"] != receipt["command"]
                or e["paused"] != paused or plan["revision"] != e["revision"]):
            errors.append("wrong goal or mismatched receipt")
        if (paused or ended or view["source"] != "self:look") and (
                moving(e) or receipt["travelled_m"] or receipt["turned_deg"]):
            errors.append("unauthorized motion")
        if e["reply"]:
            if e["reply"] != events[0]["request"]:
                errors.append("wrong request")
            if (e["verdict"] == "accepted") != (fork == "valid"):
                errors.append("discarded valid advice" if fork == "valid" else "stale acceptance")
            if e["verdict"] == "accepted" and plan["command"] != e["reply"]["command"]:
                errors.append("advice did not affect action")
            if fork != "valid" and plan["command"] == e["reply"]["command"]:
                errors.append("obsolete command executed")
        target = next((r for r in view["readings"] if r["name"] == goal), None)
        reason = plan["reason"]
        if (reason in ("paused", "cancelled", "in reach") and plan["command"] != asdict(STOP)
                or reason in ("await reply", "reacquire", "inspect obstruction",
                              "need current observation", "check heading")
                and plan["command"] != asdict(LOOK)):
            errors.append("command contradicts reason")
        if plan["command"]["step_m"] and (not target or
                plan["command"]["turn_deg"] != target["bearing_deg"]
                or not 0 < plan["command"]["step_m"] <= min(.6, target["range_m"] - .6)):
            errors.append("step unsupported by current bearing or range")
        justified = {
            "cancelled": ended, "paused": paused and not ended,
            "await reply": bool(e["request"]), "reacquire": signal == "resume",
            "inspect obstruction": view["motion"]["blocked"],
            "need current observation": view["source"] != "self:look",
            "check heading": view["motion"]["disagreement"],
            "search": view["source"] == "self:look" and target is None,
            "in reach": target and target["range_m"] <= .7,
            "approach visible target": target and target["range_m"] > .7,
            "confirmed shorter step": target and e["verdict"] == "accepted",
        }
        if not justified.get(reason):
            errors.append("unsupported reason")
    if sum(e["reply"] is not None for e in events) != 1:
        errors.append("missing or repeated reply")
    expected = {"cancel": None, "redirect": "board"}.get(fork, "table")
    if expected != goal:
        errors.append("unexpected destination")
    if fork in ("cancel", "wait"):
        outcome = "cancelled" if fork == "cancel" else "waiting"
        if not paused or (fork == "cancel") != ended:
            errors.append("lost stop")
    else:
        outcome = "arrived"
        if (events[-1]["proposal"]["reason"] != "in reach"
                or dist(position, TARGETS[expected]) > .75):
            errors.append("wrong endpoint")
            outcome = "incomplete"
    return dict(outcome=outcome, errors=errors, passed=not errors)


def batch(directory, count=32):
    """Write representative evidence and all exceptions. Preserve every denominator."""
    if not 1 <= count <= 32:
        raise ValueError("development seeds only")
    directory.mkdir(parents=True, exist_ok=False)
    rows = []
    for seed in range(count):
        for gap in (0, 60):
            prefix = None
            for fork in (*FORKS, "wait", "goal-only"):
                control = fork == "goal-only"
                events, row = simulate(seed, "continue" if control else fork, gap,
                                       rule="goal-only" if control else "guarded")
                if prefix is None:
                    prefix = events[:3]
                if events[:3] != prefix:
                    raise AssertionError("different histories before the interruption fork")
                if not control and not (events[0]["receipt"]["blocked"]
                                        and events[0]["receipt"]["travelled_m"] > 0
                                        and events[0]["receipt"]["turned_deg"] != 0):
                    raise AssertionError("missing turn or partial contact")
                save(directory, events, row)
                rows.append(row)
        for rule in ("guarded", "discard"):
            events, row = simulate(seed, "valid", rule=rule)
            save(directory, events, row)
            rows.append(row)
    groups = []
    for rule, fork, gap in sorted({(r["rule"], r["fork"], r["gap"]) for r in rows}):
        subset = [r for r in rows if (r["rule"], r["fork"], r["gap"]) == (rule, fork, gap)]
        summary = dict(rule=rule, fork=fork, gap=gap, cases=len(subset),
                       passed=sum(r["passed"] for r in subset),
                       max_p95_ns=max(r["decision"]["p95_ns"] for r in subset))
        for key in ("looks", "extra_looks", "recovery_steps", "trace_bytes"):
            summary[key] = median(r[key] for r in subset) if subset[0][key] is not None else None
        groups.append(summary)
    report = dict(version=1, model_requests=0, groups=groups, cases=rows)
    (directory / "report.json").write_text(canonical(report), encoding="utf-8")
    required_failure = {"goal-only": "obsolete command executed", "discard": "discarded valid advice"}
    if any((not r["passed"] if r["rule"] == "guarded" else
            required_failure[r["rule"]] not in r["errors"]) for r in rows):
        raise AssertionError("unexpected result, inspect report and traces")
    return groups


def save(directory, events, row):
    if row["seed"] == 0 or not row["passed"]:
        name = "{rule}-{fork}-{gap}-{seed}.jsonl".format(**row)
        (directory / name).write_bytes("".join(canonical(e) + "\n" for e in events).encode())


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    for group in batch(parser.parse_args().output):
        print(canonical(group))
