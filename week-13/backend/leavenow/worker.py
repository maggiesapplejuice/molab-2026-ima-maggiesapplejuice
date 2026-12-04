"""Background loop: sync calendars, watch upcoming trips, fire alerts and Live Activity updates."""
from __future__ import annotations

import asyncio
import datetime as dt
import logging
import time
from typing import Callable, Dict, List, Optional
from zoneinfo import ZoneInfo

import httpx
from sqlalchemy.orm import Session, sessionmaker

from .apns import APNs
from .calendar_sync import sync_user_ical
from .google_calendar import configured as google_configured, sync_user_google
from .config import Settings, settings as default_settings
from .db import Device, Place, Trip, UserSettings
from .engine import Plan, best_connection, LegSpec, plan_from_dict
from .feeds import FeedClient, Snapshot
from .planner import estimate_for_trip, miss_cost, needed_feeds, plan_for_trip
from .static_gtfs import StationIndex, load_index
from . import vibes

log = logging.getLogger(__name__)

ACTIVE = ("scheduled", "watching", "alerted", "departed")
NY = ZoneInfo("America/New_York")


def clock(epoch: int) -> str:
    return dt.datetime.fromtimestamp(epoch, NY).strftime("%-I:%M")


def line(route_id: str) -> str:
    return route_id[:-1] if route_id.endswith("X") and len(route_id) > 1 else route_id



def yours_line(plan: Plan, now: int) -> Optional[str]:
    """The heads-up line: "train in 9. the next 4 minutes are yours." Time before leaving is yours to keep."""
    if not plan.legs:
        return None
    train = max(1, round((plan.legs[0].depart - now) / 60))
    mine = max(0, (plan.leave_at - now) // 60)
    if mine < 1 or train <= mine:
        return None
    return f"train in {train}. " + ("the next minute is yours." if mine == 1 else f"the next {mine} minutes are yours.")

class Worker:
    def __init__(self, session_factory: sessionmaker, feeds: Optional[FeedClient] = None, apns: Optional[APNs] = None,
                 cfg: Optional[Settings] = None, index_loader: Callable[[], StationIndex] = load_index,
                 now: Callable[[], float] = time.time):
        self.Session = session_factory
        self.cfg = cfg or default_settings
        self.feeds = feeds or FeedClient()
        self.apns = apns or APNs(self.cfg)
        self.index_loader = index_loader
        self.now = now
        self.http = httpx.AsyncClient(timeout=30)
        self._pending: Dict[int, asyncio.Task] = {}
        self._pending_leave_at: Dict[int, int] = {}
        self._nudged: Dict[int, int] = {}  # user_id -> last quiet "sync your calendar" push
        self._stop: Optional[asyncio.Event] = None  # created inside the running loop (Python 3.9)

    # ---- loop -------------------------------------------------------------
    async def run(self) -> None:
        self._stop = asyncio.Event()
        log.info("Worker started (poll every %ss)", self.cfg.poll_seconds)
        while not self._stop.is_set():
            started = self.now()
            try:
                await self.tick()
            except Exception:
                log.exception("Worker tick failed")
            delay = max(0.5, self.cfg.poll_seconds - (self.now() - started))
            try:
                await asyncio.wait_for(self._stop.wait(), timeout=delay)
            except asyncio.TimeoutError:
                pass

    async def stop(self) -> None:
        if self._stop is not None:
            self._stop.set()
        for t in self._pending.values():
            t.cancel()
        await self.http.aclose()
        await self.feeds.aclose()
        await self.apns.aclose()

    async def tick(self) -> None:
        now = int(self.now())
        db: Session = self.Session()
        try:
            # Housekeeping can fail on its own without ever blocking the alerts below.
            await self._safely("calendar sync", db, self._sync_calendars(db, now))
            try:
                self._expire(db, now)
            except Exception:
                log.exception("Expiring old trips failed")
                db.rollback()
            await self._safely("estimates", db, self._estimate_upcoming(db, now))
            await self._safely("vibes", db, self._ensure_vibes(db, now))
            trips = (
                db.query(Trip)
                .filter(Trip.status.in_(ACTIVE), Trip.arrive_by - self.cfg.watch_window_seconds <= now,
                        Trip.arrive_by + 900 >= now)
                .all()
            )
            if not trips:
                return
            index = self.index_loader()
            feed_names = needed_feeds(db, trips, index)
            snap = await self.feeds.snapshot(feed_names) if feed_names else None
            for trip in trips:
                # One bad trip must never stop everyone else's alerts.
                try:
                    await self._handle_trip(db, trip, snap, index, now)
                except Exception:
                    log.exception("Trip %s failed this tick", trip.id)
            db.commit()
        finally:
            db.close()

    @staticmethod
    async def _safely(what: str, db: Session, coro) -> None:
        try:
            await coro
        except Exception:
            log.exception("%s failed this tick", what)
            db.rollback()

    async def _estimate_upcoming(self, db: Session, now: int) -> None:
        """Trips later today/tomorrow: a timetable leave time now, and the Lock Screen countdown an hour ahead."""
        upcoming = (
            db.query(Trip)
            .filter(Trip.status == "scheduled", Trip.mode != "unmatched",
                    Trip.arrive_by - self.cfg.watch_window_seconds > now, Trip.arrive_by < now + 18 * 3600)
            .all()
        )
        if not upcoming:
            return
        index = self.index_loader()
        for trip in upcoming:
            try:
                s = db.get(UserSettings, trip.user_id)
                if s is None:
                    continue
                plan = estimate_for_trip(db, trip, s)
                if plan is None:
                    continue
                trip.plan = self._plan_dict(plan, index)
                trip.leave_at = plan.leave_at
                await self._live_activity(db, trip, plan, index, now)
            except Exception:
                log.exception("Estimate for trip %s failed", trip.id)
        db.commit()

    # ---- calendar -----------------------------------------------------------
    async def _sync_calendars(self, db: Session, now: int) -> None:
        due = (
            db.query(UserSettings)
            .filter(UserSettings.calendar_synced_at <= now - self.cfg.calendar_sync_seconds)
            .all()
        )
        for s in due:
            try:
                if s.calendar_source == "device":
                    await self._nudge_phone_calendar(db, s, now)
                    continue
                if s.calendar_source == "google" and s.google_refresh_token and google_configured():
                    await sync_user_google(db, s, self.http, now)
                elif s.ical_url and s.calendar_source in ("", "ical"):
                    await sync_user_ical(db, s, self.http, now)
                else:
                    continue
                await self._ask_phone_to_find_places(db, s.user_id, now)
            except Exception:
                log.exception("Calendar sync for user %s failed", s.user_id)
                db.rollback()

    async def _nudge_phone_calendar(self, db: Session, s: UserSettings, now: int) -> None:
        """The phone reads the calendar, so the server can't. Wake it quietly so new or moved events show up
        without opening the app: every ~20 min, every ~10 min when a trip is under two hours away.
        (iOS decides exactly when; opening the app always syncs at once.)"""
        soon = db.query(Trip).filter(Trip.user_id == s.user_id, Trip.status.in_(("scheduled", "watching")),
                                     Trip.arrive_by > now, Trip.arrive_by <= now + 7200).count()
        every = self.cfg.calendar_nudge_soon_seconds if soon else self.cfg.calendar_nudge_seconds
        if now - (s.calendar_synced_at or 0) < every or now - self._nudged.get(s.user_id, 0) < every:
            return
        self._nudged[s.user_id] = now
        for d in db.query(Device).filter(Device.user_id == s.user_id).all():
            await self.apns.background(d.apns_token, d.environment, {"kind": "sync_calendar"})

    async def _ask_phone_to_find_places(self, db: Session, user_id: int, now: int) -> None:
        """Events at addresses we haven't seen: wake the app quietly so it can look them up on Apple Maps."""
        unknown = db.query(Trip).filter(Trip.user_id == user_id, Trip.mode == "unmatched", Trip.location != "",
                                        Trip.status == "scheduled", Trip.event_start > now).count()
        if not unknown:
            return
        for d in db.query(Device).filter(Device.user_id == user_id).all():
            await self.apns.background(d.apns_token, d.environment, {"kind": "find_places"})

    def _expire(self, db: Session, now: int) -> None:
        old = db.query(Trip).filter(Trip.status.in_(ACTIVE), Trip.arrive_by + 900 < now).all()
        for t in old:
            t.status = "done" if t.status in ("alerted", "departed") else "missed"
            if t.live_activity_started and t.live_activity_token:
                asyncio.ensure_future(self._end_activity(t, self._device_env(db, t.user_id)))
        if old:
            db.commit()

    # ---- per trip -----------------------------------------------------------
    async def _handle_trip(self, db: Session, trip: Trip, snap: Optional[Snapshot], index: StationIndex,
                           now: int) -> None:
        s = db.get(UserSettings, trip.user_id)
        if s is None:
            return
        if trip.status == "departed":
            await self._coach(db, trip, snap, index, now)
            return
        if trip.status == "alerted":
            await self._track_alerted(db, trip, snap, s, index, now)
            return
        plan = plan_for_trip(db, trip, snap, s, now)
        if plan is None:
            # No live trains yet (or feeds down): keep the timetable estimate so the alert still fires.
            if (trip.plan or {}).get("estimate") and trip.leave_at:
                est = plan_from_dict(trip.plan)
                if trip.status == "scheduled":
                    trip.status = "watching"
                self._schedule_alert(trip, est, now)
                await self._live_activity(db, trip, est, index, now)
            return
        trip.plan = self._plan_dict(plan, index)
        trip.leave_at = plan.leave_at
        if trip.status == "scheduled":
            trip.status = "watching"
        await self._maybe_heads_up(db, trip, plan, s, now)
        self._schedule_alert(trip, plan, now)
        await self._live_activity(db, trip, plan, index, now)

    def _plan_dict(self, plan: Plan, index: StationIndex) -> dict:
        d = plan.to_dict()
        for leg in d["legs"]:
            leg["origin_name"] = index.name(leg["origin_stop_id"])
            leg["dest_name"] = index.name(leg["dest_stop_id"])
            leg["line"] = line(leg["route_id"])
        return d

    @staticmethod
    def _arrive(trip: Trip) -> str:
        return (trip.vibe or {}).get("arrive_phrase") or vibes.fallback(trip.title)["arrive_phrase"]

    async def _ensure_vibes(self, db: Session, now: int) -> None:
        """Ask Claude for each upcoming event's wording once (a few per tick)."""
        upcoming = (
            db.query(Trip)
            .filter(Trip.status.in_(("scheduled", "watching")), Trip.event_start > now,
                    Trip.event_start < now + 36 * 3600)
            .order_by(Trip.event_start)
            .all()
        )
        done = 0
        for trip in upcoming:
            key = f"{trip.title}|{trip.location}"
            if trip.vibe_key == key and (trip.vibe or {}).get("source") == ("claude" if vibes.available() else "rules"):
                continue
            place = db.get(Place, trip.to_place_id) if trip.to_place_id else None
            trip.vibe = await vibes.write_vibe(trip.title, trip.location, place.name if place else "")
            trip.vibe_key = key
            done += 1
            if done >= 5:
                break
        if done:
            db.commit()

    def _describe(self, trip: Trip, plan: Plan, index: StationIndex) -> str:
        if plan.walk_only:
            return f"Walk to {trip.title or 'your event'}. There by {clock(plan.arrive_at)}."
        legs = plan.legs
        first = legs[0]
        text = f"{line(first.route_id)} at {clock(first.depart)} from {index.name(first.origin_stop_id)}"
        for leg in legs[1:]:
            text += f", then the {line(leg.route_id)} at {index.name(leg.origin_stop_id)}"
        late = plan.arrive_at - trip.arrive_by
        if plan.feasible:
            text += f". {self._arrive(trip).capitalize()} {clock(plan.arrive_at)}."
        else:
            text += f". {self._arrive(trip).capitalize()} {clock(plan.arrive_at)}, about {max(1, round(late / 60))} min late."
        return text

    async def _push_all(self, db: Session, trip: Trip, title: str, body: str, kind: str) -> None:
        devices: List[Device] = db.query(Device).filter(Device.user_id == trip.user_id).all()
        for d in devices:
            res = await self.apns.alert(d.apns_token, d.environment, title, body, trip_id=trip.id, kind=kind,
                                        category="LEAVE" if kind in ("leave", "hurry", "next") else "INFO")
            if res.token_dead:
                db.delete(d)

    async def _maybe_heads_up(self, db: Session, trip: Trip, plan: Plan, s: UserSettings, now: int) -> None:
        if s.heads_up_s and not trip.heads_up_at and now >= plan.leave_at - s.heads_up_s and plan.leave_at > now + 30:
            trip.heads_up_at = now
            mins = max(1, round((plan.leave_at - now) / 60))
            body = yours_line(plan, now) or plan.summary()
            miss = miss_cost(plan, trip.arrive_by)
            await self._push_all(db, trip, f"Leave in {mins} min", f"{miss} {body}" if miss else body, "heads_up")

    def _schedule_alert(self, trip: Trip, plan: Plan, now: int) -> None:
        """If leave-at falls before the next poll, sleep until the exact second and send it then."""
        if plan.leave_at - now > self.cfg.poll_seconds + 1:
            return
        existing = self._pending.get(trip.id)
        if existing and not existing.done() and abs(self._pending_leave_at.get(trip.id, 0) - plan.leave_at) < 5:
            return
        if existing and not existing.done():
            existing.cancel()
        self._pending_leave_at[trip.id] = plan.leave_at
        self._pending[trip.id] = asyncio.ensure_future(self._fire_at(trip.id, plan.leave_at))

    async def _fire_at(self, trip_id: int, leave_at: int) -> None:
        await asyncio.sleep(max(0.0, leave_at - self.now()))
        db: Session = self.Session()
        try:
            trip = db.get(Trip, trip_id)
            if trip is None or trip.status != "watching" or trip.leave_at is None:
                return
            if abs(trip.leave_at - leave_at) > 20:
                return  # the plan moved; the next tick reschedules
            await self.send_leave_now(db, trip)
            db.commit()
        finally:
            db.close()

    async def send_leave_now(self, db: Session, trip: Trip) -> None:
        index = self.index_loader()
        plan = plan_from_dict(trip.plan or {})
        title = "Leave now" if plan.feasible else "Leave now (running late)"
        line = (trip.vibe or {}).get("alert_line") or vibes.fallback(trip.title)["alert_line"]
        miss = miss_cost(plan, trip.arrive_by)
        if miss:  # a long gap after this train: say so before anything else
            body = f"{miss} {self._describe(trip, plan, index)}"
        else:
            body = f"{line.capitalize()} {self._describe(trip, plan, index)}"
        await self._push_all(db, trip, title, body, "leave")
        trip.status = "alerted"
        trip.alerted_at = int(self.now())
        if trip.live_activity_started and trip.live_activity_token:
            d = self._device_env(db, trip.user_id)
            await self.apns.live_activity(trip.live_activity_token, d, "update", self._content(trip, plan, "go"),
                                          alert={"title": title, "body": plan.summary()})

    async def _track_alerted(self, db: Session, trip: Trip, snap: Optional[Snapshot], s: UserSettings,
                             index: StationIndex, now: int) -> None:
        """After 'Leave now', follow the exact train you were sent for instead of re-planning from scratch."""
        p = dict(trip.plan or {})
        legs = [dict(leg) for leg in (p.get("legs") or [])]
        if not legs:
            if p.get("walk_only") and now > (trip.leave_at or now) + 60:
                trip.status, trip.departed_at = "departed", trip.leave_at
            return
        if snap is None:
            return
        first = legs[0]
        tr = snap.trains.get(first["trip_id"])
        dep = tr.times.get(first["origin_stop_id"]) if tr else None
        if dep is None:
            if now < first["depart"] - 30:
                # The train you were sent for disappeared (cancelled or rerouted): re-plan and re-alert.
                trip.status, trip.alerted_at = "watching", None
                plan = plan_for_trip(db, trip, snap, s, now)
                if plan is not None:
                    trip.plan, trip.leave_at = self._plan_dict(plan, index), plan.leave_at
                    await self._push_all(db, trip, "New plan",
                                         "Your train was cancelled. " + self._describe(trip, plan, index), "next")
                    self._schedule_alert(trip, plan, now)
            else:
                trip.status, trip.departed_at = "departed", first["depart"]  # it left; assume you're on it
            return
        if dep < now - 30:
            trip.status, trip.departed_at = "departed", dep
            return
        if first["depart"] - dep >= 45 and trip.hurry_sent_for != f"{first['trip_id']}:{dep}":
            trip.hurry_sent_for = f"{first['trip_id']}:{dep}"
            await self._push_all(db, trip, "Hurry", f"Your {line(first['route_id'])} is now at {clock(dep)}.", "hurry")
        if dep != first["depart"]:
            first["depart"] = dep
            legs[0] = first
            p["legs"] = legs
            trip.plan = p

    async def _coach(self, db: Session, trip: Trip, snap: Optional[Snapshot], index: StationIndex, now: int) -> None:
        """You're on the first train: tell you which connection to take at the transfer."""
        p = trip.plan or {}
        legs = p.get("legs") or []
        if snap is None or len(legs) < 2:
            return
        first = snap.trains.get(legs[0]["trip_id"])
        if first is None:
            return
        nxt = legs[1]
        walk = index.transfer_seconds(legs[0]["dest_stop_id"], nxt["origin_stop_id"], 180)
        walk = max(walk, 60)
        arrive_transfer = first.times.get(legs[0]["dest_stop_id"], legs[0]["arrive"])
        if arrive_transfer < now - 60:
            return  # already past the transfer
        # Any train that stops at both ends of the next leg counts (an express can win).
        conn = best_connection(snap, LegSpec(nxt["origin_stop_id"], nxt["dest_stop_id"], [], walk),
                               arrive_transfer + walk)
        if conn is None or conn.trip_id == trip.coach_sent_for:
            return
        if conn.trip_id != legs[1]["trip_id"] or trip.coach_sent_for is None:
            trip.coach_sent_for = conn.trip_id
            mins = max(0, round((conn.depart - now) / 60))
            await self._push_all(
                db, trip, f"At {index.name(conn.origin_stop_id)}: take the {line(conn.route_id)}",
                f"Leaves {clock(conn.depart)} ({mins} min). At {index.name(conn.dest_stop_id)} {clock(conn.arrive)}.",
                "coach",
            )

    # ---- Live Activity ------------------------------------------------------
    def _device_env(self, db: Session, user_id: int) -> str:
        d = db.query(Device).filter(Device.user_id == user_id).order_by(Device.updated_at.desc()).first()
        return d.environment if d else self.cfg.apns_environment

    def _content(self, trip: Trip, plan: Plan, status: str = "countdown") -> dict:
        return {
            "leaveAt": plan.leave_at,
            "departAt": plan.legs[0].depart if plan.legs else plan.leave_at,
            "arriveAt": plan.arrive_at,
            "summary": plan.summary(),
            "lines": [line(leg.route_id) for leg in plan.legs],
            "status": "estimate" if plan.estimate and status == "countdown" else (status if plan.feasible else "late"),
        }

    async def _live_activity(self, db: Session, trip: Trip, plan: Plan, index: StationIndex, now: int) -> None:
        lead = self.cfg.live_activity_lead_seconds
        if not trip.live_activity_started:
            if now < plan.leave_at - lead or plan.leave_at < now - 60:
                return
            devices = db.query(Device).filter(Device.user_id == trip.user_id, Device.push_to_start_token.isnot(None)).all()
            if not devices:
                return
            trip.live_activity_started = True
            trip.live_activity_leave_at = plan.leave_at
            attrs = {"tripId": trip.id, "title": trip.title or "Trip", "destination": trip.location or "",
                     "arrive": self._arrive(trip)}
            for d in devices:
                await self.apns.live_activity(d.push_to_start_token, d.environment, "start", self._content(trip, plan),
                                              attributes=attrs,
                                              alert={"title": trip.title or "Trip", "body": "Countdown to leave started"},
                                              stale_date=trip.arrive_by + 600)
            return
        if trip.live_activity_token and abs((trip.live_activity_leave_at or 0) - plan.leave_at) >= 20:
            trip.live_activity_leave_at = plan.leave_at
            await self.apns.live_activity(trip.live_activity_token, self._device_env(db, trip.user_id), "update",
                                          self._content(trip, plan, "go" if trip.status == "alerted" else "countdown"),
                                          stale_date=trip.arrive_by + 600)

    async def _end_activity(self, trip: Trip, environment: Optional[str] = None) -> None:
        await self.apns.live_activity(trip.live_activity_token, environment or self.cfg.apns_environment, "end",
                                      {"leaveAt": trip.leave_at or 0, "departAt": trip.leave_at or 0,
                                       "arriveAt": trip.arrive_by, "summary": "Trip over", "lines": [],
                                       "status": "done"},
                                      dismissal_date=int(self.now()) + 60)
