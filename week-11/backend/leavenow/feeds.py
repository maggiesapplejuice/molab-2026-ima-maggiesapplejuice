"""Live MTA subway data (GTFS-Realtime). No API key needed for subway feeds."""
from __future__ import annotations

import asyncio
import logging
import time
from dataclasses import dataclass, field
from typing import Dict, Iterable, List, Optional, Set, Tuple

import httpx
from google.transit import gtfs_realtime_pb2

log = logging.getLogger(__name__)

BASE = "https://api-endpoint.mta.info/Dataservice/mtagtfsfeeds/"
FEEDS: Dict[str, str] = {
    "ace": BASE + "nyct%2Fgtfs-ace",
    "bdfm": BASE + "nyct%2Fgtfs-bdfm",
    "g": BASE + "nyct%2Fgtfs-g",
    "jz": BASE + "nyct%2Fgtfs-jz",
    "nqrw": BASE + "nyct%2Fgtfs-nqrw",
    "l": BASE + "nyct%2Fgtfs-l",
    "1234567": BASE + "nyct%2Fgtfs",
    "si": BASE + "nyct%2Fgtfs-si",
}
ALERTS_URL = BASE + "camsys%2Fsubway-alerts.json"

ROUTE_FEED: Dict[str, str] = {}
for _feed, _routes in {
    "ace": ["A", "C", "E", "H", "FS", "SR"],
    "bdfm": ["B", "D", "F", "FX", "M"],
    "g": ["G"],
    "jz": ["J", "Z"],
    "nqrw": ["N", "Q", "R", "W"],
    "l": ["L"],
    "1234567": ["1", "2", "3", "4", "5", "5X", "6", "6X", "7", "7X", "GS"],
    "si": ["SI", "SS"],
}.items():
    for _r in _routes:
        ROUTE_FEED[_r] = _feed


def feeds_for_routes(route_ids: Iterable[str]) -> Set[str]:
    out: Set[str] = set()
    for r in route_ids:
        f = ROUTE_FEED.get(r)
        out.add(f) if f else out.update(FEEDS.keys())
    return out


@dataclass
class Train:
    trip_id: str
    route_id: str
    times: Dict[str, int] = field(default_factory=dict)  # platform stop id -> epoch seconds
    assigned: bool = True  # False = still waiting at its terminal (schedule-based prediction)


@dataclass
class Snapshot:
    """Every train in the polled feeds, plus a by-stop index."""
    trains: Dict[str, Train] = field(default_factory=dict)
    by_stop: Dict[str, List[Tuple[int, str]]] = field(default_factory=dict)
    fetched_at: float = 0.0
    feed_times: Dict[str, int] = field(default_factory=dict)

    def departures(self, stop_id: str, after: int = 0) -> List[Tuple[int, Train]]:
        return [(t, self.trains[tid]) for t, tid in self.by_stop.get(stop_id, []) if t >= after]

    @classmethod
    def from_trains(cls, trains: Iterable[Train], fetched_at: Optional[float] = None) -> "Snapshot":
        snap = cls(trains={t.trip_id: t for t in trains}, fetched_at=fetched_at or time.time())
        for tr in snap.trains.values():
            for stop, t in tr.times.items():
                snap.by_stop.setdefault(stop, []).append((t, tr.trip_id))
        for v in snap.by_stop.values():
            v.sort()
        return snap


def parse_feed(raw: bytes, feed_name: str = "") -> Tuple[int, List[Train]]:
    msg = gtfs_realtime_pb2.FeedMessage()
    msg.ParseFromString(raw)
    trains: List[Train] = []
    for ent in msg.entity:
        if not ent.HasField("trip_update"):
            continue
        tu = ent.trip_update
        tr = Train(trip_id=f"{feed_name}:{tu.trip.trip_id}:{tu.trip.start_date}", route_id=tu.trip.route_id)
        for u in tu.stop_time_update:
            t = u.departure.time or u.arrival.time
            if t:
                tr.times[u.stop_id] = int(t)
        if tr.times:
            trains.append(tr)
    # Trains that have a vehicle position entity are actually moving / assigned.
    moving = {e.vehicle.trip.trip_id for e in msg.entity if e.HasField("vehicle")}
    for tr in trains:
        tr.assigned = tr.trip_id.split(":")[1] in moving
    return int(msg.header.timestamp), trains


class FeedClient:
    """Fetches feeds, skips parsing when the MTA hasn't published anything new."""

    def __init__(self, client: Optional[httpx.AsyncClient] = None):
        self._client = client or httpx.AsyncClient(timeout=15)
        self._cache: Dict[str, Tuple[int, List[Train]]] = {}
        self._alerts: List[dict] = []
        self._alerts_at = 0.0

    async def snapshot(self, feed_names: Iterable[str]) -> Snapshot:
        names = sorted(set(feed_names))
        results = await asyncio.gather(*(self._fetch(n) for n in names), return_exceptions=True)
        trains: List[Train] = []
        feed_times: Dict[str, int] = {}
        for name, res in zip(names, results):
            if isinstance(res, Exception):
                log.warning("Feed %s failed: %s", name, res)
                res = self._cache.get(name)
                if res is None:
                    continue
            ts, ts_trains = res
            feed_times[name] = ts
            trains.extend(ts_trains)
        snap = Snapshot.from_trains(trains)
        snap.feed_times = feed_times
        return snap

    async def _fetch(self, name: str) -> Tuple[int, List[Train]]:
        r = await self._client.get(FEEDS[name])
        r.raise_for_status()
        msg = gtfs_realtime_pb2.FeedMessage()
        msg.ParseFromString(r.content)
        ts = int(msg.header.timestamp)
        cached = self._cache.get(name)
        if cached and cached[0] == ts:
            return cached  # same feed version as last time
        parsed = parse_feed(r.content, name)
        self._cache[name] = parsed
        return parsed

    async def alerts(self, max_age: float = 120) -> List[dict]:
        """Active service alerts, simplified to {routes, header, description}."""
        if time.time() - self._alerts_at < max_age:
            return self._alerts
        try:
            r = await self._client.get(ALERTS_URL)
            r.raise_for_status()
            self._alerts = simplify_alerts(r.json())
            self._alerts_at = time.time()
        except Exception as e:  # alerts are nice-to-have
            log.warning("Alerts fetch failed: %s", e)
        return self._alerts

    async def aclose(self) -> None:
        await self._client.aclose()


def _text(t: Optional[dict]) -> str:
    if not t:
        return ""
    for tr in t.get("translation", []):
        if tr.get("language", "en") in ("en", "EN", ""):
            return tr.get("text", "")
    return ""


def simplify_alerts(data: dict, now: Optional[int] = None) -> List[dict]:
    now = now or int(time.time())
    out = []
    for ent in data.get("entity", []):
        a = ent.get("alert") or {}
        periods = a.get("active_period") or [{}]
        active = any(int(p.get("start", 0) or 0) <= now <= int(p.get("end", 0) or 2**40) for p in periods)
        if not active:
            continue
        routes = sorted({ie.get("route_id") for ie in a.get("informed_entity", []) if ie.get("route_id")})
        if not routes:
            continue
        mercury = a.get("transit_realtime.mercury_alert") or {}
        out.append(
            {
                "id": ent.get("id", ""),
                "routes": routes,
                "type": mercury.get("alert_type", ""),
                "header": _text(a.get("header_text")),
                "description": _text(a.get("description_text"))[:600],
            }
        )
    return out
