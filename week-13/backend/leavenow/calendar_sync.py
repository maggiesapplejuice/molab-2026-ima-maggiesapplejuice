"""Calendar -> trips. Reads the Google Calendar secret iCal address (v1) or events the phone uploads."""
from __future__ import annotations

import datetime as dt
import logging
import re
import time
from dataclasses import dataclass
from typing import Iterable, List, Optional, Sequence
from zoneinfo import ZoneInfo

import httpx
import icalendar
import recurring_ical_events
from sqlalchemy.orm import Session

from .db import Place, Trip, UserSettings

log = logging.getLogger(__name__)

LOOKAHEAD_S = 36 * 3600
ORIGIN_GAP_S = 45 * 60  # if the previous event ends this close to the next, leave from there
ONLINE = re.compile(r"(https?://|zoom\.us|meet\.google|teams\.microsoft|webex)", re.I)


@dataclass
class CalEvent:
    uid: str
    title: str
    location: str
    start: int
    end: int


def parse_ics(text: str, now: int, horizon_s: int = LOOKAHEAD_S, tz: str = "America/New_York") -> List[CalEvent]:
    cal = icalendar.Calendar.from_ical(text)
    try:
        local = ZoneInfo(tz)
    except Exception:
        local = ZoneInfo("America/New_York")
    start = dt.datetime.fromtimestamp(now - 6 * 3600, dt.timezone.utc)
    end = dt.datetime.fromtimestamp(now + horizon_s, dt.timezone.utc)
    out: List[CalEvent] = []
    for ev in recurring_ical_events.of(cal).between(start, end):
        s, e = ev.get("DTSTART"), ev.get("DTEND")
        if s is None or not isinstance(s.dt, dt.datetime):
            continue  # all-day events never need a trip
        if str(ev.get("STATUS", "")).upper() == "CANCELLED":
            continue
        s_dt = s.dt if s.dt.tzinfo else s.dt.replace(tzinfo=local)  # "floating" times are local, not UTC
        e_dt = e.dt if e is not None and isinstance(e.dt, dt.datetime) else s_dt
        e_dt = e_dt if e_dt.tzinfo else e_dt.replace(tzinfo=local)
        out.append(
            CalEvent(
                uid=str(ev.get("UID", "")),
                title=str(ev.get("SUMMARY", "")).strip(),
                location=str(ev.get("LOCATION", "")).strip(),
                start=int(s_dt.timestamp()),
                end=int(e_dt.timestamp()),
            )
        )
    out.sort(key=lambda e: e.start)
    return out


def _norm(s: str) -> str:
    return re.sub(r"[^a-z0-9 ]+", " ", s.lower()).strip()


def match_place(ev: CalEvent, places: Sequence[Place]) -> Optional[Place]:
    title, loc = _norm(ev.title), _norm(ev.location)
    # 1. Address: the street part of the place's saved address appears in the event location.
    for p in places:
        street = _norm((p.address or "").split(",")[0])
        if street and len(street) >= 5 and street in loc:
            return p
    # 2. Keywords in the location, then in the title.
    for field in (loc, title):
        for p in places:
            for kw in p.keywords or []:
                k = _norm(kw)
                if k and re.search(rf"\b{re.escape(k)}\b", field):
                    return p
    return None


def needs_trip(ev: CalEvent, place: Optional[Place]) -> bool:
    if place is not None:
        return True
    return bool(ev.location) and not ONLINE.search(ev.location)


def sync_events(db: Session, user_id: int, events: Iterable[CalEvent], early_buffer_s: int, now: int) -> int:
    """Create/update trips for upcoming events. Returns how many trips are scheduled."""
    places = db.query(Place).filter(Place.user_id == user_id).all()
    home = next((p for p in places if p.is_home), None)
    events = list(events)
    seen = set()
    count = 0
    for i, ev in enumerate(events):
        place = match_place(ev, places)
        if not needs_trip(ev, place) or ev.start <= now:
            continue
        # Leave from the previous event if it ends shortly before this one.
        origin = home
        for prev in reversed(events[:i]):
            if prev.end <= ev.start and ev.start - prev.end <= ORIGIN_GAP_S:
                prev_place = match_place(prev, places)
                if prev_place is not None:
                    origin = prev_place
                break
        if origin is not None and place is not None and origin.id == place.id:
            continue  # already there
        key = f"{ev.uid}@{ev.start}"
        seen.add(key)
        trip = db.query(Trip).filter(Trip.user_id == user_id, Trip.calendar_uid == key).one_or_none()
        if trip is None:
            trip = Trip(user_id=user_id, calendar_uid=key, status="scheduled")
            db.add(trip)
        if trip.status in ("scheduled", "watching"):
            trip.title = ev.title
            trip.location = ev.location
            trip.event_start = ev.start
            trip.arrive_by = ev.start - early_buffer_s
            trip.from_place_id = origin.id if origin else None
            trip.to_place_id = place.id if place else None
            trip.mode = "transit" if place else "unmatched"
        count += 1
    # Events that were deleted or moved: drop their not-yet-started trips.
    stale = db.query(Trip).filter(
        Trip.user_id == user_id,
        Trip.status.in_(("scheduled", "watching")),
        Trip.event_start > now,
        ~Trip.calendar_uid.like("sim-%"),
    )
    for t in stale:
        if t.calendar_uid not in seen:
            db.delete(t)
    db.commit()
    return count


async def sync_user_ical(db: Session, s: UserSettings, client: httpx.AsyncClient, now: Optional[int] = None) -> int:
    now = now or int(time.time())
    url = s.ical_url.strip()
    if url.startswith("webcal://"):
        url = "https://" + url[len("webcal://"):]
    try:
        r = await client.get(url, follow_redirects=True, timeout=30)
        r.raise_for_status()
        events = parse_ics(r.text, now, tz=s.timezone or "America/New_York")
        n = sync_events(db, s.user_id, events, s.early_buffer_s, now)
        s.calendar_error = ""
        return n
    except Exception as e:
        log.warning("Calendar sync failed for user %s: %s", s.user_id, e)
        s.calendar_error = str(e)[:300]
        return 0
    finally:
        s.calendar_synced_at = now
        db.commit()
