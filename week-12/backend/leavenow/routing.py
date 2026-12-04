"""Automatic subway routing between two coordinates: direct trains and one-transfer trips.

Uses the static schedule only to find *which* trains make sense; the engine then times them
with live predictions. So users never pick stations or lines by hand.
"""
from __future__ import annotations

from dataclasses import dataclass, field
from typing import Dict, List, Optional, Sequence, Tuple

from .static_gtfs import Pattern, StationIndex, haversine_m, parent_of

DETOUR = 1.25  # street walking vs. straight line
MAX_STATION_WALK_M = 1300
MAX_STATIONS_PER_END = 6
FIRST_WAIT_S = 240  # rough, for ranking only (live data decides the real time)
TRANSFER_WAIT_S = 180


@dataclass
class Itinerary:
    legs: List[dict]  # origin_stop_id, dest_stop_id, route_ids, transfer_walk_s
    access_walk_s: int
    egress_walk_s: int
    estimate_s: int  # door to door, typical
    walk_only: bool = False
    stations: List[str] = field(default_factory=list)  # parent station ids along the way (for display)

    @property
    def key(self) -> Tuple:
        return tuple((l["origin_stop_id"], l["dest_stop_id"]) for l in self.legs)

    def to_dict(self, index: Optional[StationIndex] = None) -> dict:
        legs = []
        for l in self.legs:
            d = dict(l)
            if index is not None:
                d["origin_name"] = index.name(l["origin_stop_id"])
                d["dest_name"] = index.name(l["dest_stop_id"])
            legs.append(d)
        return {"legs": legs, "access_walk_s": self.access_walk_s, "egress_walk_s": self.egress_walk_s,
                "estimate_s": self.estimate_s, "walk_only": self.walk_only}


def walk_seconds(meters: float, speed_m_s: float) -> int:
    return int(meters * DETOUR / max(speed_m_s, 0.5))


def _stop_index(index: StationIndex) -> Dict[str, List[Tuple[int, int]]]:
    """parent station -> [(pattern number, position)]; cached on the index."""
    cached = getattr(index, "_stop_index", None)
    if cached is not None:
        return cached
    out: Dict[str, List[Tuple[int, int]]] = {}
    for pi, p in enumerate(index.patterns):
        for pos, stop in enumerate(p.stops):
            out.setdefault(parent_of(stop), []).append((pi, pos))
    object.__setattr__(index, "_stop_index", out)
    return out


def _nearby(index: StationIndex, lat: float, lng: float) -> List[Tuple[str, float]]:
    found = []
    for s in index.stations.values():
        d = haversine_m(lat, lng, s.lat, s.lng)
        if d <= MAX_STATION_WALK_M:
            found.append((s.id, d))
    found.sort(key=lambda x: x[1])
    return found[:MAX_STATIONS_PER_END]


def _routes_between(index: StationIndex, o_stop: str, d_stop: str) -> List[str]:
    """Every line that stops at o_stop and later at d_stop (same platform direction)."""
    routes = []
    for p in index.patterns:
        if o_stop in p.stops and d_stop in p.stops and p.stops.index(o_stop) < p.stops.index(d_stop):
            if p.route not in routes:
                routes.append(p.route)
    return sorted(routes)


def plan_itineraries(index: StationIndex, olat: float, olng: float, dlat: float, dlng: float,
                     walk_speed_m_s: float = 1.4, limit: int = 3) -> List[Itinerary]:
    """Best few ways to get from origin to destination, fastest first. Includes walking if it's competitive."""
    pats: Sequence[Pattern] = index.patterns
    sidx = _stop_index(index)
    origins = {sid: walk_seconds(m, walk_speed_m_s) for sid, m in _nearby(index, olat, olng)}
    dests = {sid: walk_seconds(m, walk_speed_m_s) for sid, m in _nearby(index, dlat, dlng)}
    walk_all = walk_seconds(haversine_m(olat, olng, dlat, dlng), walk_speed_m_s)

    best: Dict[Tuple, Itinerary] = {}

    def consider(it: Itinerary) -> None:
        cur = best.get(it.key)
        if cur is None or it.estimate_s < cur.estimate_s:
            best[it.key] = it

    for o_parent, o_walk in origins.items():
        for pi, i in sidx.get(o_parent, []):
            p1 = pats[pi]
            for k in range(i + 1, len(p1.stops)):
                x_stop = p1.stops[k]
                x_parent = parent_of(x_stop)
                ride1 = p1.t[k] - p1.t[i]
                # Direct
                if x_parent in dests:
                    total = o_walk + FIRST_WAIT_S + ride1 + dests[x_parent]
                    consider(Itinerary([{"origin_stop_id": p1.stops[i], "dest_stop_id": x_stop, "route_ids": [],
                                         "transfer_walk_s": 0}], o_walk, dests[x_parent], total))
                # One transfer at x (same station, or a linked one like L Union Sq -> 4/5/6 Union Sq)
                partners = dict(index.transfers.get(x_parent, {}))
                partners.setdefault(x_parent, 90)
                for y_parent, t_secs in partners.items():
                    t_secs = max(int(t_secs or 0), 60)
                    for pj, m in sidx.get(y_parent, []):
                        p2 = pats[pj]
                        if p2.route == p1.route or p2.route.rstrip("X") == p1.route.rstrip("X"):
                            continue
                        for n in range(m + 1, len(p2.stops)):
                            d_parent = parent_of(p2.stops[n])
                            if d_parent not in dests:
                                continue
                            total = (o_walk + FIRST_WAIT_S + ride1 + t_secs + TRANSFER_WAIT_S
                                     + p2.t[n] - p2.t[m] + dests[d_parent])
                            consider(Itinerary(
                                [{"origin_stop_id": p1.stops[i], "dest_stop_id": x_stop, "route_ids": [],
                                  "transfer_walk_s": 0},
                                 {"origin_stop_id": p2.stops[m], "dest_stop_id": p2.stops[n], "route_ids": [],
                                  "transfer_walk_s": t_secs}],
                                o_walk, dests[d_parent], total))

    ranked = sorted(best.values(), key=lambda it: it.estimate_s)
    out: List[Itinerary] = []
    seen_lines = set()
    for it in ranked:
        for leg in it.legs:
            leg["route_ids"] = _routes_between(index, leg["origin_stop_id"], leg["dest_stop_id"])
        # A "transfer" onto a train you were already on (4/5/6 -> 4/5/6) is never useful.
        if len(it.legs) == 2 and set(it.legs[0]["route_ids"]) & set(it.legs[1]["route_ids"]):
            continue
        # Skip near-duplicates that use the same lines (e.g. same trip one stop over), and silly detours.
        lines = tuple(tuple(l["route_ids"]) for l in it.legs)
        if lines in seen_lines or (out and it.estimate_s > out[0].estimate_s + 15 * 60):
            continue
        seen_lines.add(lines)
        out.append(it)
        if len(out) >= limit:
            break
    if not out or walk_all <= out[0].estimate_s + 120:
        out.insert(0, Itinerary([], walk_all, 0, walk_all, walk_only=True))
    return out[:limit]
