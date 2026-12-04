"""The leave-time engine. Pure functions, no I/O, so it's easy to test.

Pick the latest chain of trains that still gets you to your desk by arrive-by,
then count back the walk to the first platform.
"""
from __future__ import annotations

import statistics
from dataclasses import asdict, dataclass, field
from typing import Iterable, List, Optional, Sequence

from .feeds import Snapshot, Train


@dataclass
class LegSpec:
    origin_stop_id: str
    dest_stop_id: str
    route_ids: Sequence[str] = ()
    transfer_walk_s: int = 0  # walk between platforms before boarding this leg


@dataclass
class RouteSpec:
    legs: Sequence[LegSpec]
    access_walk_s: int  # door -> first platform, at the chosen risk level
    entry_buffer_s: int  # OMNY tap + stairs
    egress_walk_s: int  # last station exit -> destination door
    inside_time_s: int = 0  # destination door -> desk
    route_id: Optional[int] = None
    name: str = ""


@dataclass
class LegPlan:
    trip_id: str
    route_id: str
    origin_stop_id: str
    dest_stop_id: str
    depart: int
    arrive: int
    assigned: bool = True


@dataclass
class Plan:
    leave_at: int
    arrive_at: int  # at your desk
    legs: List[LegPlan] = field(default_factory=list)
    feasible: bool = True  # arrives by arrive-by
    route_id: Optional[int] = None
    route_name: str = ""
    walk_only: bool = False
    estimate: bool = False  # from the timetable, not live trains yet
    # If you miss your train: when the next train on the same line leaves, and the earliest you could
    # still get there any other way (another line, the next train, or walking).
    next_depart: Optional[int] = None
    backup_arrive_at: Optional[int] = None

    @property
    def first_trip_id(self) -> Optional[str]:
        return self.legs[0].trip_id if self.legs else None

    def to_dict(self) -> dict:
        d = asdict(self)
        d["first_trip_id"] = self.first_trip_id
        return d

    def summary(self) -> str:
        if self.walk_only:
            return "Walk there"
        parts = []
        for i, leg in enumerate(self.legs):
            line = leg.route_id.rstrip("X")
            parts.append(f"{line} at {_clock(leg.depart)}" if i == 0 else f"then the {line}")
        return ", ".join(parts)


def _clock(epoch: int) -> str:
    import datetime as _dt
    from zoneinfo import ZoneInfo

    t = _dt.datetime.fromtimestamp(epoch, ZoneInfo("America/New_York"))
    return t.strftime("%-I:%M")


def _route_ok(train: Train, leg: LegSpec) -> bool:
    if not leg.route_ids:
        return True
    return train.route_id in leg.route_ids or train.route_id.rstrip("X") in leg.route_ids


def best_connection(snap: Snapshot, leg: LegSpec, ready_at: int) -> Optional[LegPlan]:
    """Among trains leaving `leg.origin` at or after ready_at that also stop at `leg.dest`,
    the one that gets to dest first (an express can leave later and still win)."""
    best: Optional[LegPlan] = None
    for dep, tr in snap.departures(leg.origin_stop_id, after=ready_at):
        arr = tr.times.get(leg.dest_stop_id)
        if arr is None or arr <= dep or not _route_ok(tr, leg):
            continue
        if best is None or arr < best.arrive:
            best = LegPlan(tr.trip_id, tr.route_id, leg.origin_stop_id, leg.dest_stop_id, dep, arr, tr.assigned)
        # Once departures are later than the best arrival, nothing can beat it.
        if best is not None and dep >= best.arrive:
            break
    return best


def chains(snap: Snapshot, route: RouteSpec, now: int, skip_trip_ids: Iterable[str] = ()) -> List[Plan]:
    """Every catchable chain, one per first-leg train, in departure order."""
    skip = set(skip_trip_ids)
    pre = route.access_walk_s + route.entry_buffer_s
    first = route.legs[0]
    out: List[Plan] = []
    for dep, tr in snap.departures(first.origin_stop_id, after=now + pre):
        if tr.trip_id in skip or not _route_ok(tr, first):
            continue
        arr = tr.times.get(first.dest_stop_id)
        if arr is None or arr <= dep:
            continue
        legs = [LegPlan(tr.trip_id, tr.route_id, first.origin_stop_id, first.dest_stop_id, dep, arr, tr.assigned)]
        ok = True
        for leg in route.legs[1:]:
            nxt = best_connection(snap, leg, legs[-1].arrive + leg.transfer_walk_s)
            if nxt is None:
                ok = False
                break
            legs.append(nxt)
        if not ok:
            continue
        desk = legs[-1].arrive + route.egress_walk_s + route.inside_time_s
        out.append(Plan(leave_at=dep - pre, arrive_at=desk, legs=legs, route_id=route.route_id, route_name=route.name))
    return out


def plan_trip(
    snap: Snapshot,
    route: RouteSpec,
    arrive_by: int,
    now: int,
    skip_trip_ids: Iterable[str] = (),
    require_assigned: bool = False,
) -> Optional[Plan]:
    """The latest feasible chain. If none is feasible, the earliest-arriving one, marked infeasible."""
    options = chains(snap, route, now, skip_trip_ids)
    if require_assigned:
        options = [p for p in options if p.legs[0].assigned] or options
    if not options:
        return None
    feasible = [p for p in options if p.arrive_at <= arrive_by]
    if feasible:
        return max(feasible, key=lambda p: (p.leave_at, -p.arrive_at))
    best = min(options, key=lambda p: (p.arrive_at, -p.leave_at))
    best.feasible = False
    return best


def plan_from_dict(d: dict) -> Plan:
    plan = Plan(**{k: v for k, v in d.items() if k in Plan.__dataclass_fields__ and k != "legs"})
    plan.legs = [LegPlan(**{k: v for k, v in leg.items() if k in LegPlan.__dataclass_fields__})
                 for leg in d.get("legs", [])]
    return plan


def best_of_routes(plans: Iterable[Optional[Plan]]) -> Optional[Plan]:
    """Route showdown: a feasible plan that lets you leave latest; otherwise the least-late one."""
    ps = [p for p in plans if p]
    feasible = [p for p in ps if p.feasible]
    if feasible:
        return max(feasible, key=lambda p: p.leave_at)
    return min(ps, key=lambda p: p.arrive_at) if ps else None


def walk_plan(arrive_by: int, walk_s: int, inside_time_s: int = 0) -> Plan:
    total = walk_s + inside_time_s
    return Plan(leave_at=arrive_by - total, arrive_at=arrive_by, walk_only=True)


def risk_walk(level: str, min_s: int, max_s: int, samples: Sequence[int] = ()) -> int:
    """Door-to-platform walk for a risk level. Uses your measured walks once there are 5+."""
    if len(samples) >= 5:
        s = sorted(samples)
        q = statistics.quantiles(s, n=10, method="inclusive")  # 9 cut points: p10..p90
        return int({"safe": q[8], "tight": q[0]}.get(level, statistics.median(s)))
    lo, hi = min(min_s, max_s), max(min_s, max_s)
    return {"safe": hi, "tight": lo}.get(level, (lo + hi) // 2)


def learned(default_s: int, samples: Sequence[int]) -> int:
    """Median of your measured walks once there are 5+, else the default."""
    return int(statistics.median(samples)) if len(samples) >= 5 else default_s
