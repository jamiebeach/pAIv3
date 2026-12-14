"""Synthetic navigation with local observations, interruption and a stale plan.

Python standard library. No agent, camera, robot, remote service or LLM.
Coordinates and adjacent passages are perfect whenever sensing is available.
Only the simulator sees the whole maze. One edge closes during each trip.
"""

from collections import deque
from random import Random
from statistics import median


def maze(seed, size):
    """Each row is open, with several random doors to the next row."""
    rng = Random(seed)
    world = {(x, y): set() for x in range(size) for y in range(size)}

    def connect(a, b):
        world[a].add(b)
        world[b].add(a)

    for y in range(size):
        for x in range(1, size):
            connect((x - 1, y), (x, y))
        if y:
            for x in rng.sample(range(size), 4):
                connect((x, y - 1), (x, y))
    return world


def route(graph, start, goal, guided=False):
    """Shortest known route to goal, else choose an exploration frontier.

    A missing key is an observed entrance whose far side is still unknown.
    Look for a known path to the goal before resorting to exploration.
    """
    queue = deque([start])
    parent = {start: None}
    distance = {start: 0}
    frontier = None
    best = float("inf")
    while queue:
        here = queue.popleft()
        if here == goal:
            break
        if here not in graph:
            score = distance[here]
            if guided:
                score += abs(here[0] - goal[0]) + abs(here[1] - goal[1])
            if score < best:
                best = score
                frontier = here
            continue
        for nxt in sorted(graph[here]):
            if nxt not in parent:
                parent[nxt] = here
                distance[nxt] = distance[here] + 1
                queue.append(nxt)
    end = goal if goal in parent else frontier
    if end is None:
        return []
    steps = []
    while end != start:
        steps.append(end)
        end = parent[end]
    return steps[::-1]


def travel(world, start, goal, known, disturb=False, guided=False):
    here, moves, version = start, 0, 0
    paused = closed = False
    late_advice = None
    held = stale = 0
    # A small first-person record of changes, independent of the path planner.
    recent = deque(maxlen=12)
    reason = None
    for tick in range(5 * len(world)):
        if here == goal:
            return moves, held, stale, closed, recent
        if disturb and tick in (12, 19):
            paused = tick == 12  # explicit human pause and resume
            version += 1
            recent.append((tick, here, "human pause" if paused else "explicit resume"))
        blind = disturb and 25 <= tick < 29
        if blind:
            if tick == 25:
                recent.append((tick, here, "sensor lost, last known position"))
            held += 1
            continue

        # The only normal observation is current position and open edges.
        visible = world[here].copy()
        if disturb and tick == 29:
            recent.append((tick, here, "position reacquired"))
        for old in known.get(here, set()) - visible:
            if old in known:
                known[old].discard(here)
        known[here] = visible
        if disturb and tick == 16:
            if late_advice[:3] != (version, here, goal):
                stale += 1  # retain as historical advice, no motor authority
                recent.append((tick, here, "stale suggestion", late_advice))
            else:
                raise AssertionError("Expected a superseded proposal")
        if paused:
            held += 1
            continue
        plan = route(known, here, goal, guided)
        if not plan:
            raise AssertionError("No known route or reachable frontier")
        nxt = plan[0]
        if disturb and tick == 8:
            # Synthetic advice based on this observation, delivered later.
            late_advice = (version, here, goal, nxt)

        # Simulator-only adversary closes the planned door after observation.
        # Keep the maze connected, without showing the alternate path.
        if disturb and tick >= 35 and not closed:
            world[here].remove(nxt)
            world[nxt].remove(here)
            if route(world, here, nxt):
                closed = True
            else:
                world[here].add(nxt)
                world[nxt].add(here)
        # Separate act-time check. A rejected move consumes a tick.
        if nxt not in world[here]:
            recent.append((tick, here, "passage closed", nxt))
            version += 1
            held += 1
            continue
        purpose = "known route" if plan[-1] == goal else "explore frontier"
        if purpose != reason:
            recent.append((tick, here, purpose, plan[-1]))
            reason = purpose
        here = nxt
        moves += 1
    raise AssertionError("Simulation exceeded the test horizon")


def run(guided, size=21, count=32):
    out, remembered, fresh = [], [], []
    for seed in range(count):
        home, target = (0, 0), (size - 1, size - 1)
        if seed % 2:
            home, target = target, home
        world, known = maze(seed, size), {}
        moves, held, stale, closed, recent = travel(world, home, target, known, True, guided)
        assert closed and stale == 1 and held == 7 + 4 + 1
        assert [event[2] for event in recent] == [
            "explore frontier", "human pause", "stale suggestion",
            "explicit resume", "sensor lost, last known position",
            "position reacquired", "passage closed", "known route"]
        assert recent[1][1] == recent[2][1] == recent[3][1]
        assert recent[4][1] == recent[5][1]
        if seed == 0 and guided:
            print("Sample journey:", *recent, sep=chr(10))
        out.append(moves)
        remembered.append(travel(world, target, home, known, guided=guided)[0])
        fresh.append(travel(world, target, home, {}, guided=guided)[0])
    print("Frontier choice:", "goal-guided" if guided else "nearest")
    print(f"{count} mazes, {size}x{size}. All reached goal and returned.")
    print("Median moves outward, return with map, return fresh:",
          median(out), median(remembered), median(fresh))
    print("Paired returns shorter with map:",
          sum(a < b for a, b in zip(remembered, fresh)), "/", count)


if __name__ == "__main__":
    run(False)
    run(True)
