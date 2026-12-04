"""Glue between the database and the pure engine.

Every trip is planned over *options*: routes the user pinned (optional) plus routes found
automatically by `routing.plan_itineraries` between the two places. Walking counts as an option.
"""
from __future__ import annotations

from dataclasses import dataclass
from typing import Dict, List, Optional, Set, Tuple

from sqlalchemy.orm import Session

from .db import Place, Route, Trip, UserSettings, WalkSample
from .engine import LegPlan, LegSpec, Plan, RouteSpec, best_of_routes, chains, learned, plan_trip, walk_plan
from .feeds import Snapshot, feeds_for_routes
from .routing import Itinerary, plan_itineraries
from .static_gtfs import StationIndex, load_index, parent_of

_itin_cache: Dict[Tuple, List[Itinerary]] = {}


@dataclass
class Option:
    spec: Optional[RouteSpec]  # None = walk only
    walk_s: int = 0
    inside_s: int = 0


def _samples(db: Session, user_id: int, key: str) -> List[int]:
    rows = (
        db.query(WalkSample.seconds)
        .filter(WalkSample.user_id == user_id, WalkSample.key == key)
        .order_by(WalkSample.started_at.desc())
        .limit(30)
        .all()
    )
    return [r[0] for r in rows]


def access_key(place_id: int, stop_id: str) -> str:
    return f"access:{place_id}:{parent_of(stop_id)}"


def egress_key(stop_id: str, place_id: int) -> str:
    return f"egress:{parent_of(stop_id)}:{place_id}"


def _risk(level: str, base: int, samples: List[int]) -> int:
    """Door-to-platform walk for a risk level, from your measured walks once there are 5+."""
    if len(samples) >= 5:
        s = sorted(samples)
        lo, mid, hi = s[len(s) // 10], s[len(s) // 2], s[min(len(s) - 1, len(s) * 9 // 10)]
        return {"safe": hi, "tight": lo}.get(level, mid)
    # Green lights vs. red lights: about +/-8% around your usual pace.
    return {"safe": int(base * 1.08) + 15, "tight": int(base * 0.92)}.get(level, base)


def spec_from_itinerary(db: Session, it: Itinerary, s: UserSettings, src: Place, dest: Place) -> RouteSpec:
    first, last = it.legs[0], it.legs[-1]
    legs = [LegSpec(l["origin_stop_id"], l["dest_stop_id"], l["route_ids"], l["transfer_walk_s"]) for l in it.legs]
    name = " + ".join("/".join(r.rstrip("X") for r in dict.fromkeys(x.rstrip("X") for x in l["route_ids"]))
                      for l in it.legs)
    return RouteSpec(
        legs=legs,
        access_walk_s=_risk(s.risk_level, it.access_walk_s, _samples(db, s.user_id, access_key(src.id, first["origin_stop_id"]))),
        entry_buffer_s=s.entry_buffer_s,
        egress_walk_s=learned(it.egress_walk_s, _samples(db, s.user_id, egress_key(last["dest_stop_id"], dest.id))),
        inside_time_s=dest.inside_time_s or 0,
        route_id=None,
        name=name,
    )


def spec_from_route(db: Session, route: Route, s: UserSettings, dest: Optional[Place]) -> RouteSpec:
    legs = [LegSpec(l.origin_stop_id, l.dest_stop_id, list(l.route_ids or []), 0 if i == 0 else l.transfer_walk_s)
            for i, l in enumerate(route.legs)]
    base = (route.access_walk_min_s + route.access_walk_max_s) // 2
    return RouteSpec(
        legs=legs,
        access_walk_s={"safe": route.access_walk_max_s, "tight": route.access_walk_min_s}.get(s.risk_level, base),
        entry_buffer_s=s.entry_buffer_s,
        egress_walk_s=route.egress_walk_s,
        inside_time_s=(dest.inside_time_s or 0) if dest else 0,
        route_id=route.id,
        name=route.name,
    )


def itineraries(src: Place, dest: Place, speed: float, index: Optional[StationIndex] = None) -> List[Itinerary]:
    key = (round(src.lat, 5), round(src.lng, 5), round(dest.lat, 5), round(dest.lng, 5), round(speed, 2))
    if key not in _itin_cache:
        index = index or load_index()
        _itin_cache[key] = plan_itineraries(index, src.lat, src.lng, dest.lat, dest.lng, speed) if index.patterns else []
        if len(_itin_cache) > 2000:
            _itin_cache.clear()
    return _itin_cache[key]


def options_for(db: Session, user_id: int, src: Optional[Place], dest: Optional[Place], s: UserSettings) -> List[Option]:
    if src is None or dest is None:
        return []
    out: List[Option] = []
    pinned = (db.query(Route).filter(Route.user_id == user_id, Route.from_place_id == src.id,
                                     Route.to_place_id == dest.id, Route.enabled.is_(True)).all())
    for r in pinned:
        out.append(Option(spec_from_route(db, r, s, dest)))
    if not pinned and src.lat is not None and dest.lat is not None:
        for it in itineraries(src, dest, s.walk_speed_m_s):
            if it.walk_only:
                out.append(Option(None, walk_s=it.access_walk_s, inside_s=dest.inside_time_s or 0))
            else:
                out.append(Option(spec_from_itinerary(db, it, s, src, dest)))
    return out


def _places(db: Session, user_id: int) -> Dict[int, Place]:
    return {p.id: p for p in db.query(Place).filter(Place.user_id == user_id)}


def needed_feeds(db: Session, trips: List[Trip], index: Optional[StationIndex] = None) -> Set[str]:
    names: Set[str] = set()
    for t in trips:
        s = db.get(UserSettings, t.user_id)
        places = _places(db, t.user_id)
        for o in options_for(db, t.user_id, places.get(t.from_place_id or -1), places.get(t.to_place_id or -1), s):
            if o.spec is None:
                continue
            for leg in o.spec.legs:
                names |= feeds_for_routes(list(leg.route_ids) or ["?"])
    return names


def plan_for_trip(db: Session, trip: Trip, snap: Optional[Snapshot], s: UserSettings, now: int) -> Optional[Plan]:
    """The plan that lets you leave latest and still arrive on time, across trains and walking."""
    places = _places(db, trip.user_id)
    src, dest = places.get(trip.from_place_id or -1), places.get(trip.to_place_id or -1)
    if dest is None:
        trip.mode = "unmatched"
        return None
    opts = options_for(db, trip.user_id, src, dest, s)
    if not opts:
        trip.mode = "no_route"
        return None
    plans: List[Optional[Plan]] = []
    for o in opts:
        if o.spec is None:
            plans.append(walk_plan(trip.arrive_by, o.walk_s, o.inside_s))
        elif snap is not None:
            plans.append(plan_trip(snap, o.spec, trip.arrive_by, now, skip_trip_ids=trip.skipped_trip_ids or []))
    best = best_of_routes(plans)
    if best is None:
        trip.mode = "transit"
        return None
    if not best.walk_only and snap is not None:
        attach_backup(best, opts, snap, now, trip.skipped_trip_ids or [])
    trip.mode = "walk" if best.walk_only else "transit"
    trip.route_id = best.route_id
    return best


def attach_backup(best: Plan, opts: List[Option], snap: Snapshot, now: int, skip: List[str]) -> None:
    """What missing your train costs: the next train on that line, and the earliest arrival any other way."""
    first = best.legs[0]
    arrivals: List[int] = []
    for o in opts:
        if o.spec is None:
            arrivals.append(best.leave_at + 60 + o.walk_s + o.inside_s)  # give up on the train and walk
            continue
        cs = chains(snap, o.spec, now, skip)
        ids = [c.first_trip_id for c in cs]
        if first.trip_id in ids:  # this is your line: the very next train after yours
            after = cs[ids.index(first.trip_id) + 1:]
            if after:
                best.next_depart = after[0].legs[0].depart
        arrivals += [c.arrive_at for c in cs if c.legs[0].depart > first.depart]
    best.backup_arrive_at = min(arrivals) if arrivals else None


def miss_cost(plan: Plan, arrive_by: int) -> Optional[str]:
    """A loud warning when missing this train really hurts, else None.
    e.g. "Don't miss it. Next L is 18 min later, you'd be 12 min late." """
    if plan.walk_only or not plan.legs:
        return None
    rid = plan.legs[0].route_id
    name = rid[:-1] if rid.endswith("X") and len(rid) > 1 else rid
    gap = plan.next_depart - plan.legs[0].depart if plan.next_depart else None
    late = plan.backup_arrive_at - arrive_by if plan.backup_arrive_at else None
    makes_late = late is not None and late >= 3 * 60
    big_gap = gap is not None and gap >= 10 * 60
    if not (big_gap or makes_late):
        return None
    if gap is not None:
        msg = f"don't miss it. next {name} is {round(gap / 60)} min later"
        return msg + (f", you'd be {round(late / 60)} min late." if makes_late else ".")
    return f"don't miss it. miss this {name} and you'd be {round(late / 60)} min late."


def estimate_for_trip(db: Session, trip: Trip, s: UserSettings) -> Optional[Plan]:
    """Leave time from the timetable (no live trains yet): good enough hours ahead, replaced by live
    predictions about 75 minutes before."""
    places = _places(db, trip.user_id)
    src, dest = places.get(trip.from_place_id or -1), places.get(trip.to_place_id or -1)
    if src is None or dest is None or src.lat is None or dest.lat is None:
        return None
    inside = dest.inside_time_s or 0
    best: Optional[Plan] = None
    for it in itineraries(src, dest, s.walk_speed_m_s):
        if it.walk_only:
            plan = walk_plan(trip.arrive_by, it.access_walk_s, inside)
        else:
            access = _risk(s.risk_level, it.access_walk_s, _samples(db, s.user_id, access_key(src.id, it.legs[0]["origin_stop_id"])))
            total = it.estimate_s - it.access_walk_s + access + s.entry_buffer_s + inside
            leave = trip.arrive_by - total
            depart = leave + access + s.entry_buffer_s + 120  # rough: typical wait for the first train
            last_arrive = trip.arrive_by - inside - it.egress_walk_s
            legs = []
            n = len(it.legs)
            for i, l in enumerate(it.legs):
                # Spread the ride evenly across legs; only the first departure and last arrival matter on screen.
                a = depart + (last_arrive - depart) * i // n
                b = depart + (last_arrive - depart) * (i + 1) // n
                route = sorted(l["route_ids"], key=lambda r: (r.endswith("X"), r))[0] if l["route_ids"] else "?"
                legs.append(LegPlan("", route, l["origin_stop_id"], l["dest_stop_id"], a, b, False))
            plan = Plan(leave_at=leave, arrive_at=trip.arrive_by, legs=legs, feasible=True)
        plan.estimate = True
        if best is None or plan.leave_at > best.leave_at:
            best = plan
    return best
