"""MTA static GTFS: station names, locations, lines per station, transfer times.

Downloaded once a day and cached as a small JSON file in DATA_DIR.
"""
from __future__ import annotations

import csv
import io
import json
import logging
import math
import time
import zipfile
from dataclasses import dataclass, field
from pathlib import Path
from typing import Dict, List, Optional, Set

import httpx

from .config import settings

log = logging.getLogger(__name__)

STATIC_URL = "https://rrgtfsfeeds.s3.amazonaws.com/gtfs_subway.zip"
CACHE_NAME = "stations_v2.json"
MAX_AGE_S = 24 * 3600


@dataclass
class Station:
    id: str  # parent station id, e.g. "L06"
    name: str
    lat: float
    lng: float
    routes: List[str] = field(default_factory=list)


@dataclass
class Pattern:
    """One stopping pattern of a line in one direction, e.g. the 6 local northbound."""
    route: str
    stops: List[str]  # platform stop ids in order, e.g. ["635N", "634N", ...]
    t: List[int]  # typical seconds from the first stop
    n: int = 0  # how many scheduled trips run this pattern


@dataclass
class StationIndex:
    stations: Dict[str, Station]
    transfers: Dict[str, Dict[str, int]]  # parent -> parent -> seconds
    loaded_at: float = 0.0
    patterns: List[Pattern] = field(default_factory=list)

    def get(self, stop_id: str) -> Optional[Station]:
        return self.stations.get(parent_of(stop_id))

    def name(self, stop_id: str) -> str:
        st = self.get(stop_id)
        return st.name if st else stop_id

    def search(self, query: str, limit: int = 20) -> List[Station]:
        q = query.strip().lower()
        if not q:
            return []
        hits = [s for s in self.stations.values() if q in s.name.lower() or q == s.id.lower()]
        hits.sort(key=lambda s: (not s.name.lower().startswith(q), s.name))
        return hits[:limit]

    def nearest(self, lat: float, lng: float, limit: int = 5) -> List[Station]:
        return sorted(self.stations.values(), key=lambda s: haversine_m(lat, lng, s.lat, s.lng))[:limit]

    def transfer_seconds(self, from_stop: str, to_stop: str, default: int = 180) -> int:
        a, b = parent_of(from_stop), parent_of(to_stop)
        return self.transfers.get(a, {}).get(b, default)


def parent_of(stop_id: str) -> str:
    """Platform ids end in N or S (L06N -> L06)."""
    return stop_id[:-1] if stop_id and stop_id[-1] in "NS" and len(stop_id) > 3 else stop_id


def haversine_m(lat1: float, lng1: float, lat2: float, lng2: float) -> float:
    r = 6_371_000
    p1, p2 = math.radians(lat1), math.radians(lat2)
    dp, dl = p2 - p1, math.radians(lng2 - lng1)
    a = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * r * math.asin(math.sqrt(a))


def build_index_from_zip(raw: bytes) -> dict:
    """Turn the GTFS zip into a compact dict: stations with their lines, and transfer times."""
    zf = zipfile.ZipFile(io.BytesIO(raw))

    def rows(name: str):
        with zf.open(name) as f:
            yield from csv.DictReader(io.TextIOWrapper(f, encoding="utf-8-sig"))

    stations: Dict[str, dict] = {}
    for r in rows("stops.txt"):
        if r.get("location_type") == "1":
            stations[r["stop_id"]] = {
                "id": r["stop_id"],
                "name": r["stop_name"],
                "lat": float(r["stop_lat"]),
                "lng": float(r["stop_lon"]),
                "routes": set(),
            }

    trip_route: Dict[str, str] = {r["trip_id"]: r["route_id"] for r in rows("trips.txt")}
    seen: Set[tuple] = set()
    # pattern key -> [count, summed cumulative seconds, samples]
    pats: Dict[tuple, list] = {}

    def finish(trip_id: Optional[str], seq: List[tuple]) -> None:
        route = trip_route.get(trip_id or "")
        if not route or len(seq) < 2:
            return
        seq.sort()
        stops = tuple(x[1] for x in seq)
        t0 = seq[0][2]
        cum = [x[2] - t0 for x in seq]
        p = pats.setdefault((route, stops), [0, [0] * len(stops), 0])
        p[0] += 1
        if p[2] < 30:  # average the first 30 trips' running times
            p[1] = [a + b for a, b in zip(p[1], cum)]
            p[2] += 1

    def secs(hms: str) -> int:
        h, m, s_ = (int(x) for x in hms.split(":"))
        return h * 3600 + m * 60 + s_

    cur: Optional[str] = None
    seq: List[tuple] = []
    for r in rows("stop_times.txt"):
        route = trip_route.get(r["trip_id"])
        key = (parent_of(r["stop_id"]), route)
        if route and key not in seen:
            seen.add(key)
            if key[0] in stations:
                stations[key[0]]["routes"].add(route)
        if r["trip_id"] != cur:
            finish(cur, seq)
            cur, seq = r["trip_id"], []
        t = r.get("departure_time") or r.get("arrival_time")
        if t:
            seq.append((int(r["stop_sequence"]), r["stop_id"], secs(t)))
    finish(cur, seq)

    # Keep the common patterns: per line+direction, any pattern with 5%+ of trips (max 6).
    by_rd: Dict[tuple, list] = {}
    for (route, stops), (count, total, samples) in pats.items():
        by_rd.setdefault((route, stops[0][-1]), []).append((count, route, stops, [round(x / samples) for x in total]))
    patterns = []
    for group in by_rd.values():
        group.sort(key=lambda g: -g[0])
        biggest = sum(g[0] for g in group)
        for count, route, stops, cum in group[:6]:
            if count >= 0.05 * biggest:
                patterns.append({"route": route, "stops": list(stops), "t": cum, "n": count})

    transfers: Dict[str, Dict[str, int]] = {}
    for r in rows("transfers.txt"):
        try:
            secs = int(r.get("min_transfer_time") or 0)
        except ValueError:
            secs = 0
        transfers.setdefault(r["from_stop_id"], {})[r["to_stop_id"]] = secs

    for s in stations.values():
        s["routes"] = sorted(s["routes"])
    return {"stations": stations, "transfers": transfers, "patterns": patterns, "built_at": time.time()}


def _from_dict(d: dict) -> StationIndex:
    return StationIndex(
        stations={k: Station(**v) for k, v in d["stations"].items()},
        transfers=d["transfers"],
        loaded_at=d.get("built_at", time.time()),
        patterns=[Pattern(**p) for p in d.get("patterns", [])],
    )


_index: Optional[StationIndex] = None


def load_index(force_refresh: bool = False) -> StationIndex:
    """Return the station index, downloading the static GTFS if the cache is missing or a day old."""
    global _index
    cache = Path(settings.data_dir) / CACHE_NAME
    fresh = cache.exists() and time.time() - cache.stat().st_mtime < MAX_AGE_S
    if _index is not None and fresh and not force_refresh:
        return _index
    if fresh and not force_refresh:
        _index = _from_dict(json.loads(cache.read_text()))
        return _index
    try:
        log.info("Downloading MTA static GTFS")
        raw = httpx.get(STATIC_URL, timeout=120, follow_redirects=True).content
        d = build_index_from_zip(raw)
        cache.parent.mkdir(parents=True, exist_ok=True)
        cache.write_text(json.dumps(d))
        _index = _from_dict(d)
    except Exception:  # keep running on yesterday's copy if the download fails
        log.exception("Static GTFS download failed")
        if cache.exists():
            _index = _from_dict(json.loads(cache.read_text()))
        elif _index is None:
            _index = StationIndex(stations={}, transfers={})
    return _index
