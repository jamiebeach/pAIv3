"""Offline navigation control. Simulator truth stays outside the policy interface."""
from collections import deque
from dataclasses import asdict, dataclass
from math import ceil, dist
from statistics import median
from time import perf_counter_ns

from docs.research.maze_probe import maze, route
from .replay import canonical
from .room import Command, DatedMemory, Disc, Room, TABLE, observe


def timing(samples):
    return {"decisions": len(samples), "p95_ns": sorted(samples)[ceil(.95 * len(samples)) - 1],
            "total_ns": sum(samples)}


@dataclass(frozen=True)
class LocalMap:
    tick: int
    position: tuple
    neighbours: frozenset
    fact_class: str = "geometry"
    authority: str = "place:map"


class Frontier:
    """Bounded grid control. Only measured adjacent passages enter its map."""
    def __init__(self, guided):
        self.guided = guided
        self.known = {}
        self.seen_at = {}

    def next_step(self, reading, tick, goal, paused):
        if (reading is None or reading.tick != tick
                or (reading.fact_class, reading.authority) != ("geometry", "place:map")):
            return None
        here = reading.position
        if here not in self.known and len(self.known) >= 32 * 32:
            raise ValueError("control map capacity reached")
        for old in self.known.get(here, set()) - reading.neighbours:
            if old in self.known:
                self.known[old].discard(here)
        self.known[here] = set(reading.neighbours)
        self.seen_at[here] = tick
        if paused or here == goal:
            return None
        plan = route(self.known, here, goal, self.guided)
        return plan[0] if plan else None

    def snapshot_bytes(self):
        return len(canonical([[cell, sorted(edges), self.seen_at[cell]]
                              for cell, edges in self.known.items()]).encode())


def grid_trip(world, policy, start, goal, costs, *, disturb=False, offset=0):
    here = start
    closed = False
    moves = looks = rejected = 0
    rejected_at = recovery = None
    for tick in range(5 * len(world)):
        if here == goal:
            break
        blind = disturb and 25 <= tick < 29
        paused = disturb and 12 <= tick < 19
        now = offset + tick
        view = None if blind else LocalMap(now, here, frozenset(world[here]))
        looks += view is not None
        begin = perf_counter_ns()
        nxt = policy.next_step(view, now, goal, paused)
        costs.append(perf_counter_ns() - begin)
        if blind or paused:
            if nxt is not None:
                raise AssertionError("move during pause or sensor loss")
            continue
        if nxt is None:
            break
        if nxt not in view.neighbours:
            raise AssertionError("unobserved passage")
        # Match the original adversary. Only the evaluator can test connectivity.
        if disturb and tick >= 35 and not closed:
            world[here].remove(nxt)
            world[nxt].remove(here)
            if route(world, here, nxt):
                closed = True
            else:
                world[here].add(nxt)
                world[nxt].add(here)
        if nxt not in world[here]:
            rejected += 1
            rejected_at = tick
            continue
        if rejected_at is not None:
            recovery = tick - rejected_at
            rejected_at = None
        here = nxt
        moves += 1
    return dict(arrived=here == goal, distance_cells=moves, observations=looks,
                rejected=rejected, recovery_ticks=recovery, cells=len(policy.known),
                map_json_bytes=policy.snapshot_bytes(), last_tick=offset + tick)


def grid_arm(size, guided, count=32):
    if not (21 <= size <= 32 and 1 <= count <= 32):
        raise ValueError("development fixtures require 21..32 cells and 1..32 seeds")
    costs, cases = [], []
    began = perf_counter_ns()
    for seed in range(count):
        home, target = (0, 0), (size - 1, size - 1)
        if seed % 2:
            home, target = target, home
        world = maze(seed, size)
        agent = Frontier(guided)
        out = grid_trip(world, agent, home, target, costs, disturb=True)
        # Freeze passages for both returns. Never let a failed outbound disappear.
        final = {k: frozenset(v) for k, v in world.items()}
        if not out["arrived"]:
            raise AssertionError(f"cannot start paired return, seed {seed}")
        start = out["last_tick"] + 1
        retained = grid_trip(final, agent, target, home, costs, offset=start)
        fresh = grid_trip(final, Frontier(guided), target, home, costs, offset=start)
        cases.append(dict(seed=seed, out=out, retained=retained, fresh=fresh))
    elapsed = perf_counter_ns() - began
    legs = ("out", "retained", "fresh")
    medians = {leg: median(c[leg]["distance_cells"] for c in cases) for leg in legs}
    return dict(size=size, guided=guided, cases=cases, median_cells=medians,
                shorter=sum(c["retained"]["distance_cells"] < c["fresh"]["distance_cells"]
                            for c in cases),
                arrivals=sum(c[leg]["arrived"] for leg in legs for c in cases),
                largest_map_bytes=max(c[leg]["map_json_bytes"] for leg in legs for c in cases),
                policy=timing(costs), non_policy_ns=elapsed - sum(costs))


@dataclass(frozen=True)
class Proposal:
    tick: int
    revision: int
    command: Command
    reason: str


class Approach:
    """Approach a visible landmark, with a short window of recent measurements."""
    def __init__(self, goal):
        self.goal = goal
        self.revision = 1
        self.recent = deque(maxlen=5)
        self.memory = DatedMemory()

    def revise(self, goal):
        self.revision += 1
        self.goal = goal

    def receive(self, view):
        if self.recent and view.tick <= self.recent[-1].tick:
            return
        self.recent.append(view)
        self.memory.receive(view)

    def propose(self, tick):
        view = self.recent[-1] if self.recent else None
        def plan(command, reason):
            return Proposal(tick, self.revision, command, reason)

        if not self.goal:
            return plan(Command(), "cancelled")
        if not view or view.tick != tick or view.source != "self:look":
            return plan(Command(look=True), "need current observation")
        if view.motion.disagreement:
            return plan(Command(look=True), "check heading")
        if view.motion.blocked:
            return plan(Command(look=True), "inspect obstruction")
        target = next((r for r in view.readings if r.name == self.goal
                       and r.authority == "self:look" and r.fact_class == "contents"), None)
        if not target:
            return plan(Command(60, look=True), "search")
        if target.range_m <= .7:
            return plan(Command(), "in reach")
        return plan(Command(target.bearing_deg, min(.6, target.range_m - .6), True),
                    "approach visible target")

    def valid(self, proposal, tick):
        return (bool(self.goal) and proposal.tick == tick and proposal.revision == self.revision
                and bool(self.recent) and self.recent[-1].tick == tick)


def room_trial():
    """A transient low obstacle, lost image and changed goal during a short approach."""
    world = Room(discs=(Disc(-.96, -.35, .08, False),))
    control = Approach("door")
    pending = Command(look=True)
    steps, costs = [], []
    redundant = 0
    previous = None
    for tick in range(16):
        world.camera = tick != 2
        if tick == 3:
            world.discs = ()
        # Disturbance affects actual direction. No privileged pose correction.
        motion = world.act(pending, slip_deg=12 if tick == 1 else 0)
        view = observe(world, tick, motion)
        start = perf_counter_ns()
        control.receive(view)
        if tick == 0:
            old = control.propose(tick)
            control.revise("table")
            if control.valid(old, tick):
                raise AssertionError("obsolete goal")
        plan = control.propose(tick)
        if not control.valid(plan, tick):
            raise AssertionError("stale command")
        costs.append(perf_counter_ns() - start)
        pending = plan.command
        if view.source == "lost" and (pending.step_m or pending.turn_deg):
            raise AssertionError("movement requested without fresh evidence")
        if view.source == "self:look" and previous == view.readings and not motion.travelled_m:
            redundant += 1
        previous = view.readings if view.source == "self:look" else None
        steps.append(dict(observation=asdict(view), proposal=asdict(plan)))
        if plan.reason == "in reach":
            break
    blocked = [i for i, s in enumerate(steps) if s["observation"]["motion"]["blocked"]]
    recovery = next((i - blocked[0] for i, s in enumerate(steps) if blocked and i > blocked[0]
                     and s["observation"]["motion"]["travelled_m"] > 0), None)
    return dict(steps=steps, arrived=plan.reason == "in reach" and dist(world.position, TABLE) <= .75,
                distance_m=sum(s["observation"]["motion"]["travelled_m"] for s in steps),
                blocked=len(blocked), recovery_ticks=recovery, repeated_looks=redundant,
                looks=len(steps), window_size=len(control.recent), policy=timing(costs))


if __name__ == "__main__":
    print(canonical(dict(version=1, model_requests=0, room=room_trial(),
                         grids=[grid_arm(size, guided) for size in (21, 25)
                                for guided in (False, True)])))
