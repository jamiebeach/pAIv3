"""Horizontal room fixture with a first-person observation boundary."""
import argparse
from dataclasses import asdict, dataclass
from math import atan2, cos, degrees, hypot, radians, sin, sqrt
from time import perf_counter_ns

from .replay import canonical

# Coordinates in metres. Only the fixture and adapter use world geometry.
COUCH = (-1.60, -0.85)
TABLE = (0.0, 0.40)
BOARD = (-1.28, -2.14)
DOOR = (2.30, 1.20)
HALF_ANGLE = 33.0
BODY_RADIUS = 0.24
WALLS = ((-2.4, 2.15), (-2.2, 2.6))


def yaw(origin, target):
    return degrees(atan2(target[0] - origin[0], target[1] - origin[1]))


def wrap(angle):
    return (angle + 180) % 360 - 180


@dataclass(frozen=True, slots=True)
class Disc:
    x: float
    z: float
    radius: float
    blocks_sight: bool = True


def intersects(start, end, disc):
    """Closest point on the finite ray segment to an opaque test disc."""
    x, z, radius = disc.x, disc.z, disc.radius
    dx, dz = end[0] - start[0], end[1] - start[1]
    length2 = dx * dx + dz * dz
    t = ((x - start[0]) * dx + (z - start[1]) * dz) / length2 if length2 else 0
    t = min(1, max(0, t))
    return hypot(start[0] + t * dx - x, start[1] + t * dz - z) <= radius


def clearance(position, direction, length, obstacles):
    """Sweep a circular footprint to first contact. Allow moving away from contact."""
    for point, speed, (low, high) in zip(position, direction, WALLS):
        if abs(speed) > 1e-12:
            limit = high - BODY_RADIUS if speed > 0 else low + BODY_RADIUS
            length = min(length, (limit - point) / speed)
    for disc in obstacles:
        dx, dz = disc.x - position[0], disc.z - position[1]
        along = dx * direction[0] + dz * direction[1]
        side = dx * direction[1] - dz * direction[0]
        radius = disc.radius + BODY_RADIUS
        if along > 0 and abs(side) < radius:
            length = min(length, along - sqrt(radius**2 - side**2))
    return max(0.0, length)


@dataclass(frozen=True, slots=True)
class Command:
    turn_deg: float = 0
    step_m: float = 0
    look: bool = False


@dataclass(frozen=True, slots=True)
class Motion:
    command: Command
    turned_deg: float
    travelled_m: float
    blocked: bool
    pose_source: str
    believed_heading: float
    reference_heading: float | None
    disagreement: bool | None
    fact_class: str = "pose"


@dataclass(frozen=True, slots=True)
class Reading:
    name: str
    bearing_deg: float
    range_m: float
    visible_state: str
    fact_class: str = "contents"
    authority: str = "self:look"


@dataclass(frozen=True, slots=True)
class View:
    tick: int
    motion: Motion
    source: str
    confidence: str
    readings: tuple[Reading, ...]


@dataclass
class Room:
    position: tuple = COUCH
    true_heading: float = yaw(COUCH, TABLE)
    believed_heading: float = yaw(COUCH, TABLE)
    table_state: str = "blue notebook"
    discs: tuple = ()
    camera: bool = True

    def act(self, command, *, slip_deg=0, reference_heading=None):
        """Slip is hidden. An optional independent measurement is post-turn."""
        self.true_heading = wrap(self.true_heading + command.turn_deg + slip_deg)
        self.believed_heading = wrap(self.believed_heading + command.turn_deg)
        x, z = self.position
        angle = radians(self.true_heading)
        sign = -1 if command.step_m < 0 else 1
        direction = sign * sin(angle), sign * cos(angle)
        requested = abs(command.step_m)
        travelled = clearance(self.position, direction, requested, self.discs)
        self.position = (x + travelled * direction[0], z + travelled * direction[1])
        disagreement = (None if reference_heading is None else
                        abs(wrap(self.believed_heading - reference_heading)) > 45)
        return Motion(command, command.turn_deg, travelled, travelled < requested - 1e-9,
                      "local-body", self.believed_heading, reference_heading, disagreement)


def observe(room, tick, motion):
    """Never expose targets behind an occluder, even by name or count."""
    if not motion.command.look or not room.camera:
        source = "lost" if motion.command.look else "no-look"
        return View(tick, motion, source, "unknown", ())
    visible = []
    for name, target, contents in (("table", TABLE, room.table_state),
                                   ("board", BOARD, "notice"),
                                   ("door", DOOR, "doorframe")):
        relative = wrap(yaw(room.position, target) - room.true_heading)
        distance = hypot(target[0] - room.position[0], target[1] - room.position[1])
        if distance < 0.05 or abs(relative) > HALF_ANGLE + 1e-9:
            continue
        if any(disc.blocks_sight and intersects(room.position, target, disc) for disc in room.discs):
            continue
        visible.append(Reading(name, round(relative, 2), round(distance, 1), contents))
    return View(tick, motion, "self:look", "low" if motion.disagreement else "normal",
                tuple(visible))


class DatedMemory:
    def __init__(self):
        self.last_seen = {}

    def receive(self, view):
        if view.source != "self:look":
            return
        for item in view.readings:
            if (item.fact_class, item.authority) != ("contents", "self:look"):
                continue
            if view.tick > self.last_seen.get(item.name, (-1,))[0]:
                self.last_seen[item.name] = (view.tick, item.visible_state, view.confidence)


def sequence(changed):
    """Same commands in both worlds. Only the table contents may differ."""
    room = Room()
    start_heading = room.believed_heading
    commands = (Command(look=True), Command(90, look=True), Command(look=True),
                Command(-90, look=True), Command(look=True), Command(),
                Command(look=True), Command(wrap(yaw(COUCH, DOOR) - start_heading), 0.8))
    for tick, command in enumerate(commands):
        if tick == 2 and changed:
            room.table_state = "empty"
        if tick == 3:
            room.discs = (Disc(-0.80, -0.225, 0.08),)
        if tick == 4:
            room.discs = ()
            room.camera = False
        if tick == 5:
            room.camera = True
        if tick == 7:
            # Place an obstacle on the intended path without exposing its position.
            room.discs = (Disc(-1.21, -0.645, 0.1, blocks_sight=False),)
        yield observe(room, tick, room.act(command))


def profile(count=1000):
    room = Room()
    motion = room.act(Command(look=True))
    start = perf_counter_ns()
    for i in range(count):
        view = observe(room, i, motion)
    elapsed = perf_counter_ns() - start
    return dict(samples=count, mean_observe_ns=elapsed / count, targets=3,
                visible=len(view.readings), last_view_bytes=len(canonical(asdict(view)).encode()))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--changed", action="store_true")
    parser.add_argument("--profile", action="store_true")
    args = parser.parse_args()
    if args.profile:
        print(canonical(profile()))
    else:
        for reading in sequence(args.changed):
            print(canonical(asdict(reading)))
