"""HTTP API for the iPhone app."""
from __future__ import annotations

import asyncio
import logging
import time
from contextlib import asynccontextmanager
from typing import List, Optional

from fastapi import Depends, FastAPI, Header, HTTPException
from pydantic import BaseModel, Field
from sqlalchemy.orm import Session

from . import apns as apns_module
from .auth import (current_user, get_or_create_user, issue_token, redeem_login_code, user_for_header,
                   verify_apple_identity_token)
from .calendar_sync import CalEvent, sync_events
from .config import settings
from .db import (Device, GoogleOAuthState, LoginCode, Place, Route, RouteLeg, SessionLocal, SessionToken, Trip, User,
                 UserSettings, WalkSample, get_session, init_db)
from urllib.parse import quote

import httpx
from fastapi.responses import RedirectResponse

from . import google_calendar
from .vibes import fallback as vibes_fallback
from .engine import chains, plan_from_dict, walk_plan
from .feeds import FeedClient, feeds_for_routes
from .planner import itineraries, miss_cost, options_for
from .static_gtfs import load_index
from .worker import Worker, line

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")
log = logging.getLogger("leavenow")


@asynccontextmanager
async def lifespan(app: FastAPI):
    init_db()
    app.state.feeds = FeedClient()
    app.state.worker = Worker(SessionLocal, feeds=app.state.feeds)
    task = None
    if not settings.disable_worker:
        await asyncio.get_running_loop().run_in_executor(None, load_index)  # warm the station list
        task = asyncio.ensure_future(app.state.worker.run())
    yield
    if task:
        await app.state.worker.stop()
        task.cancel()


app = FastAPI(title="Leave Now", lifespan=lifespan)

from .pages import router as pages_router  # noqa: E402

app.include_router(pages_router)


# ---------------------------------------------------------------------------- schemas
class AppleLogin(BaseModel):
    identity_token: str
    name: str = ""


class CodeLogin(BaseModel):
    code: str = Field(min_length=4, max_length=20)


class DevLogin(BaseModel):
    name: str = "dev"


class SettingsIn(BaseModel):
    risk_level: Optional[str] = Field(default=None, pattern="^(safe|normal|tight)$")
    entry_buffer_s: Optional[int] = None
    early_buffer_s: Optional[int] = None
    heads_up_s: Optional[int] = None
    walk_speed_m_s: Optional[float] = None
    ical_url: Optional[str] = None
    timezone: Optional[str] = None
    calendar_source: Optional[str] = Field(default=None, pattern="^(google|device|ical|)$")
    onboarded: Optional[bool] = None


class PlaceIn(BaseModel):
    name: str = Field(max_length=200)
    is_home: bool = False
    lat: Optional[float] = Field(default=None, ge=-90, le=90)
    lng: Optional[float] = Field(default=None, ge=-180, le=180)
    address: str = Field(default="", max_length=500)
    keywords: List[str] = Field(default=[], max_length=300)  # grows as calendar text gets remembered
    inside_time_s: int = Field(default=0, ge=0, le=3600)


class LegIn(BaseModel):
    origin_stop_id: str
    dest_stop_id: str
    route_ids: List[str] = []
    transfer_walk_s: int = 180


class RouteIn(BaseModel):
    name: str
    from_place_id: int
    to_place_id: int
    access_walk_min_s: int = 270
    access_walk_max_s: int = 300
    egress_walk_s: int = 210
    enabled: bool = True
    legs: List[LegIn]


class DeviceIn(BaseModel):
    apns_token: str
    environment: str = "sandbox"
    push_to_start_token: Optional[str] = None


class TokenIn(BaseModel):
    token: str


class WalkIn(BaseModel):
    route_id: Optional[int] = None
    key: str = ""  # e.g. access:<place id>:<station id>
    kind: str = Field(pattern="^(access|transfer|egress)$")
    seconds: int = Field(gt=0, lt=3600)
    source: str = "geofence"


class EventIn(BaseModel):
    uid: str = Field(max_length=500)
    title: str = Field(default="", max_length=500)
    location: str = Field(default="", max_length=1000)
    start: int
    end: int


class SimulateIn(BaseModel):
    to_place_id: Optional[int] = None
    leave_in_minutes: float = Field(default=3, ge=0, le=120)


# ---------------------------------------------------------------------------- serializers
def place_out(p: Place) -> dict:
    return {"id": p.id, "name": p.name, "is_home": p.is_home, "lat": p.lat, "lng": p.lng, "address": p.address,
            "keywords": p.keywords or [], "inside_time_s": p.inside_time_s or 0, "auto": bool(p.auto)}


def route_out(r: Route) -> dict:
    index = load_index()
    return {
        "id": r.id, "name": r.name, "from_place_id": r.from_place_id, "to_place_id": r.to_place_id,
        "access_walk_min_s": r.access_walk_min_s, "access_walk_max_s": r.access_walk_max_s,
        "egress_walk_s": r.egress_walk_s, "enabled": r.enabled,
        "legs": [{"origin_stop_id": leg.origin_stop_id, "dest_stop_id": leg.dest_stop_id,
                  "origin_name": index.name(leg.origin_stop_id), "dest_name": index.name(leg.dest_stop_id),
                  "route_ids": leg.route_ids or [], "transfer_walk_s": leg.transfer_walk_s} for leg in r.legs],
    }


def trip_out(t: Trip, places: dict) -> dict:
    return {
        "id": t.id, "title": t.title, "location": t.location, "event_start": t.event_start, "arrive_by": t.arrive_by,
        "from_place": places.get(t.from_place_id), "to_place": places.get(t.to_place_id), "mode": t.mode,
        "status": t.status, "leave_at": t.leave_at, "plan": t.plan, "alerted_at": t.alerted_at,
        "vibe": t.vibe or vibes_fallback(t.title),
        "miss_warning": _miss_warning(t),
    }


def _miss_warning(t: Trip) -> Optional[str]:
    if not t.plan or not (t.plan or {}).get("legs") or t.status not in ("scheduled", "watching", "alerted"):
        return None
    try:
        return miss_cost(plan_from_dict(t.plan), t.arrive_by)
    except Exception:
        return None


def settings_out(s: UserSettings) -> dict:
    return {"risk_level": s.risk_level, "entry_buffer_s": s.entry_buffer_s, "early_buffer_s": s.early_buffer_s,
            "heads_up_s": s.heads_up_s, "walk_speed_m_s": s.walk_speed_m_s, "ical_url": s.ical_url,
            "timezone": s.timezone, "calendar_synced_at": s.calendar_synced_at, "calendar_error": s.calendar_error,
            "calendar_events": s.calendar_events_seen or 0,
            "calendar_source": s.calendar_source or "", "google_email": s.google_email or "",
            "google_available": google_calendar.configured() and settings.google_signin, "onboarded": bool(s.onboarded)}


def _own(db: Session, model, obj_id: int, user: User):
    obj = db.get(model, obj_id)
    if obj is None or obj.user_id != user.id:
        raise HTTPException(404, "Not found")
    return obj


# ---------------------------------------------------------------------------- auth
@app.get("/health")
def health():
    return {"ok": True, "push": "dry-run" if not settings.apns_configured else settings.apns_environment}


@app.post("/auth/apple")
def auth_apple(body: AppleLogin, authorization: str = Header(default=""), db: Session = Depends(get_session)):
    sub = verify_apple_identity_token(body.identity_token)
    user = db.query(User).filter(User.apple_sub == sub).one_or_none()
    if user is None:
        # Already signed in another way (e.g. a one-time code)? Attach Apple to that account.
        existing = user_for_header(db, authorization)
        if existing is not None and not existing.apple_sub:
            existing.apple_sub = sub
            db.commit()
            user = existing
    user = user or get_or_create_user(db, sub, body.name)
    return {"token": issue_token(db, user), "user_id": user.id}


@app.post("/auth/code")
def auth_code(body: CodeLogin, db: Session = Depends(get_session)):
    """Backup sign-in: a one-time code created on the server with `python -m leavenow.admin code <name>`."""
    user = redeem_login_code(db, body.code)
    return {"token": issue_token(db, user), "user_id": user.id}


@app.post("/auth/dev")
def auth_dev(body: DevLogin, db: Session = Depends(get_session)):
    if not settings.dev_auth:
        raise HTTPException(404, "Not found")
    user = get_or_create_user(db, f"dev:{body.name}", body.name)
    return {"token": issue_token(db, user), "user_id": user.id}


@app.get("/me")
def me(user: User = Depends(current_user), db: Session = Depends(get_session)):
    s = db.get(UserSettings, user.id)
    return {"user_id": user.id, "name": user.display_name, "settings": settings_out(s)}


@app.put("/settings")
def put_settings(body: SettingsIn, user: User = Depends(current_user), db: Session = Depends(get_session)):
    s = db.get(UserSettings, user.id)
    for k, v in body.model_dump(exclude_none=True).items():
        setattr(s, k, v.strip() if isinstance(v, str) else v)
    if body.ical_url is not None:
        s.calendar_synced_at = 0  # sync on the next tick
    db.commit()
    return settings_out(s)


@app.delete("/me")
def delete_me(user: User = Depends(current_user), db: Session = Depends(get_session)):
    """Account deletion (required by the App Store): every row that belongs to this person, then the account.
    SQLite doesn't enforce the ON DELETE CASCADE rules here, so each table is cleared explicitly."""
    route_ids = [r.id for r in db.query(Route.id).filter(Route.user_id == user.id)]
    if route_ids:
        db.query(RouteLeg).filter(RouteLeg.route_id.in_(route_ids)).delete(synchronize_session=False)
    for model in (Trip, WalkSample, Device, Route, Place, SessionToken, LoginCode, GoogleOAuthState, UserSettings):
        db.query(model).filter(model.user_id == user.id).delete(synchronize_session=False)
    db.query(User).filter(User.id == user.id).delete(synchronize_session=False)
    db.commit()
    return {"deleted": True}


# ---------------------------------------------------------------------------- places & routes
@app.get("/places")
def list_places(user: User = Depends(current_user), db: Session = Depends(get_session)):
    return [place_out(p) for p in db.query(Place).filter(Place.user_id == user.id).order_by(Place.id)]


@app.post("/places")
def create_place(body: PlaceIn, user: User = Depends(current_user), db: Session = Depends(get_session)):
    if body.is_home:
        db.query(Place).filter(Place.user_id == user.id).update({"is_home": False})
    p = Place(user_id=user.id, **body.model_dump())
    db.add(p)
    db.commit()
    return place_out(p)


@app.put("/places/{place_id}")
def update_place(place_id: int, body: PlaceIn, user: User = Depends(current_user), db: Session = Depends(get_session)):
    p = _own(db, Place, place_id, user)
    if body.is_home:
        db.query(Place).filter(Place.user_id == user.id, Place.id != p.id).update({"is_home": False})
    moved = (body.lat, body.lng) != (p.lat, p.lng)
    if moved:  # routes were worked out from the old spot's stations
        _delete_routes_touching(db, p.id)
    for k, v in body.model_dump().items():
        setattr(p, k, v)
    db.commit()
    return place_out(p)


def _delete_routes_touching(db: Session, place_id: int) -> None:
    ids = [r.id for r in db.query(Route.id).filter((Route.from_place_id == place_id) | (Route.to_place_id == place_id))]
    if ids:
        db.query(RouteLeg).filter(RouteLeg.route_id.in_(ids)).delete(synchronize_session=False)
        db.query(Route).filter(Route.id.in_(ids)).delete(synchronize_session=False)


@app.delete("/places/{place_id}")
def delete_place(place_id: int, user: User = Depends(current_user), db: Session = Depends(get_session)):
    p = _own(db, Place, place_id, user)
    _delete_routes_touching(db, p.id)
    db.query(Trip).filter(Trip.user_id == user.id, (Trip.to_place_id == p.id) | (Trip.from_place_id == p.id),
                          Trip.status == "scheduled").update({"to_place_id": None, "from_place_id": None, "mode": "unmatched"},
                                                             synchronize_session=False)
    db.delete(p)
    db.commit()
    return {"deleted": True}


@app.get("/routes")
def list_routes(user: User = Depends(current_user), db: Session = Depends(get_session)):
    return [route_out(r) for r in db.query(Route).filter(Route.user_id == user.id).order_by(Route.id)]


def _apply_route(r: Route, body: RouteIn) -> None:
    for k, v in body.model_dump(exclude={"legs"}).items():
        setattr(r, k, v)
    r.legs = [RouteLeg(seq=i, transfer_walk_s=0 if i == 0 else leg.transfer_walk_s,
                       **leg.model_dump(exclude={"transfer_walk_s"})) for i, leg in enumerate(body.legs)]


@app.post("/routes")
def create_route(body: RouteIn, user: User = Depends(current_user), db: Session = Depends(get_session)):
    if not body.legs:
        raise HTTPException(422, "A route needs at least one leg")
    _own(db, Place, body.from_place_id, user)
    _own(db, Place, body.to_place_id, user)
    r = Route(user_id=user.id)
    _apply_route(r, body)
    db.add(r)
    db.commit()
    return route_out(r)


@app.put("/routes/{route_id}")
def update_route(route_id: int, body: RouteIn, user: User = Depends(current_user), db: Session = Depends(get_session)):
    r = _own(db, Route, route_id, user)
    _apply_route(r, body)
    db.commit()
    return route_out(r)


@app.delete("/routes/{route_id}")
def delete_route(route_id: int, user: User = Depends(current_user), db: Session = Depends(get_session)):
    db.delete(_own(db, Route, route_id, user))
    db.commit()
    return {"deleted": True}


@app.get("/stations")
def stations(q: str = "", lat: Optional[float] = None, lng: Optional[float] = None, _: User = Depends(current_user)):
    index = load_index()
    found = index.nearest(lat, lng) if lat is not None and lng is not None else index.search(q)
    return [{"id": s.id, "name": s.name, "lat": s.lat, "lng": s.lng, "routes": s.routes} for s in found]


# ---------------------------------------------------------------------------- live board
async def _live_plans(db: Session, user: User, src: Place, dest: Place, now: int) -> list:
    """Every catchable way to dest right now (all routes + walking), soonest leave time first."""
    s = db.get(UserSettings, user.id)
    opts = options_for(db, user.id, src, dest, s)
    names = set()
    for o in opts:
        for leg in (o.spec.legs if o.spec else []):
            names |= feeds_for_routes(list(leg.route_ids) or ["?"])
    snap = await app.state.feeds.snapshot(names) if names else None
    plans = []
    for o in opts:
        if o.spec is None:
            plans.append(walk_plan(now + o.walk_s + o.inside_s + 300, o.walk_s, o.inside_s))
            plans[-1].leave_at = now  # walking: you can always go now
            plans[-1].arrive_at = now + o.walk_s + o.inside_s
        elif snap is not None:
            plans += chains(snap, o.spec, now)[:6]
    plans.sort(key=lambda p: (p.leave_at, p.arrive_at))
    # Drop options that leave earlier but arrive no sooner than a later one.
    kept = []
    for p in plans:
        if any(q.leave_at >= p.leave_at and q.arrive_at <= p.arrive_at and q is not p for q in plans):
            continue
        kept.append(p)
    return kept


def _plan_out(p, index) -> dict:
    return {"leave_at": p.leave_at, "arrive_at": p.arrive_at, "summary": p.summary(), "walk_only": p.walk_only,
            "route_name": p.route_name,
            "legs": [{"line": line(leg.route_id), "depart": leg.depart, "arrive": leg.arrive,
                      "origin_name": index.name(leg.origin_stop_id), "dest_name": index.name(leg.dest_stop_id),
                      "assigned": leg.assigned} for leg in p.legs]}


@app.get("/board")
async def board(place_id: Optional[int] = None, user: User = Depends(current_user), db: Session = Depends(get_session)):
    """Live ways to get from Home to a place (default: your next trip's destination)."""
    now = int(time.time())
    index = load_index()
    places = {p.id: p for p in db.query(Place).filter(Place.user_id == user.id)}
    home = next((p for p in places.values() if p.is_home), None)
    nxt = None
    if place_id is None:
        nxt = (db.query(Trip).filter(Trip.user_id == user.id, Trip.status.in_(("scheduled", "watching", "alerted")),
                                     Trip.arrive_by >= now, Trip.to_place_id.isnot(None))
               .order_by(Trip.arrive_by).first())
        place_id = nxt.to_place_id if nxt else next((p.id for p in places.values() if not p.is_home and p.lat), None)
    dest = places.get(place_id or -1)
    src = home
    if dest is None or src is None or src.lat is None or dest.lat is None:
        return {"now": now, "place": None, "options": [], "alerts": []}
    plans = (await _live_plans(db, user, src, dest, now))[:6]
    # Only alerts on lines you'll actually ride: your trip's planned train(s), else the soonest option.
    if nxt is not None and nxt.to_place_id == dest.id and (nxt.plan or {}).get("legs"):
        lines = {line(leg["route_id"]) for leg in nxt.plan["legs"]}
    else:
        soonest = next((p for p in plans if not p.walk_only), None)
        lines = {line(leg.route_id) for leg in soonest.legs} if soonest else set()
    alerts = [a for a in await app.state.feeds.alerts() if {line(x) for x in a["routes"]} & lines] if lines else []
    return {"now": now, "place": place_out(dest), "options": [_plan_out(p, index) for p in plans],
            "alerts": alerts[:10]}


@app.get("/places/{place_id}/routes")
def place_routes(place_id: int, user: User = Depends(current_user), db: Session = Depends(get_session)):
    """How you'd usually get from Home to this place (found automatically)."""
    dest = _own(db, Place, place_id, user)
    home = db.query(Place).filter(Place.user_id == user.id, Place.is_home.is_(True)).first()
    s = db.get(UserSettings, user.id)
    if home is None or home.lat is None or dest.lat is None:
        return []
    index = load_index()
    out = []
    for it in itineraries(home, dest, s.walk_speed_m_s, index):
        d = it.to_dict(index)
        d["lines"] = [[line(r) for r in dict.fromkeys(x.rstrip("X") for x in leg["route_ids"])] for leg in it.legs]
        d["estimate_s"] += dest.inside_time_s or 0
        out.append(d)
    return out


# ---------------------------------------------------------------------------- trips
@app.get("/trips")
def list_trips(user: User = Depends(current_user), db: Session = Depends(get_session)):
    now = int(time.time())
    places = {p.id: place_out(p) for p in db.query(Place).filter(Place.user_id == user.id)}
    trips = (db.query(Trip).filter(Trip.user_id == user.id, Trip.arrive_by >= now - 3600)
             .order_by(Trip.arrive_by).limit(50).all())
    return [trip_out(t, places) for t in trips]


@app.post("/trips/{trip_id}/leaving")
def trip_leaving(trip_id: int, user: User = Depends(current_user), db: Session = Depends(get_session)):
    t = _own(db, Trip, trip_id, user)
    t.status, t.departed_at = "departed", int(time.time())
    db.commit()
    return {"status": t.status}


@app.post("/trips/{trip_id}/not-leaving")
def trip_not_leaving(trip_id: int, user: User = Depends(current_user), db: Session = Depends(get_session)):
    """Undo "I'm leaving" (tapped by mistake): back to waiting for the right moment."""
    t = _own(db, Trip, trip_id, user)
    if t.status == "departed":
        t.status = "watching" if t.arrive_by - int(time.time()) < 4500 else "scheduled"
        t.departed_at, t.alerted_at, t.coach_sent_for = None, None, None
        db.commit()
    return {"status": t.status}


@app.post("/trips/{trip_id}/next-train")
def trip_next_train(trip_id: int, user: User = Depends(current_user), db: Session = Depends(get_session)):
    t = _own(db, Trip, trip_id, user)
    first = (t.plan or {}).get("first_trip_id")
    if first:
        t.skipped_trip_ids = list(t.skipped_trip_ids or []) + [first]
    t.status, t.alerted_at, t.hurry_sent_for = "watching", None, None
    db.commit()
    return {"status": t.status}


@app.post("/trips/{trip_id}/skip")
def trip_skip(trip_id: int, user: User = Depends(current_user), db: Session = Depends(get_session)):
    t = _own(db, Trip, trip_id, user)
    t.status = "skipped"
    db.commit()
    return {"status": t.status}


@app.post("/trips/{trip_id}/activity-token")
def trip_activity_token(trip_id: int, body: TokenIn, user: User = Depends(current_user),
                        db: Session = Depends(get_session)):
    t = _own(db, Trip, trip_id, user)
    t.live_activity_token, t.live_activity_started = body.token, True
    db.commit()
    return {"ok": True}


@app.post("/trips/simulate")
async def simulate(body: SimulateIn, user: User = Depends(current_user), db: Session = Depends(get_session)):
    """Create a practice trip whose 'Leave now' fires in about N minutes, using live trains."""
    now = int(time.time())
    s = db.get(UserSettings, user.id)
    places = {p.id: p for p in db.query(Place).filter(Place.user_id == user.id)}
    home = next((p for p in places.values() if p.is_home), None)
    if home is None or home.lat is None:
        raise HTTPException(400, "Set your home first.")
    dest = places.get(body.to_place_id or -1) or next((p for p in places.values() if not p.is_home and p.lat), None)
    if dest is None:
        raise HTTPException(400, "Add a place (or connect your calendar) first.")
    target = now + int(body.leave_in_minutes * 60)
    plans = [p for p in await _live_plans(db, user, home, dest, now) if p.leave_at >= target and not p.walk_only]
    if not plans:
        raise HTTPException(503, "No live trains found right now.")
    pick = plans[0]
    t = Trip(user_id=user.id, calendar_uid=f"sim-{now}", title=f"Practice trip to {dest.name}",
             location=dest.address or "", event_start=pick.arrive_at + 60 + s.early_buffer_s,
             arrive_by=pick.arrive_at + 60, from_place_id=home.id, to_place_id=dest.id,
             status="scheduled", mode="transit")
    db.add(t)
    db.commit()
    return {"trip_id": t.id, "leave_at": pick.leave_at, "summary": pick.summary()}


class ResolveIn(BaseModel):
    lat: float
    lng: float
    name: str = ""
    address: str = ""


@app.post("/trips/{trip_id}/resolve")
def resolve_trip(trip_id: int, body: ResolveIn, user: User = Depends(current_user), db: Session = Depends(get_session)):
    """The phone looked up an event's address on Apple Maps: turn it into a place (or reuse a nearby one)."""
    from .static_gtfs import haversine_m

    t = _own(db, Trip, trip_id, user)
    place = None
    for p in db.query(Place).filter(Place.user_id == user.id, Place.lat.isnot(None)):
        if haversine_m(p.lat, p.lng, body.lat, body.lng) < 80:
            place = p
            break
    if place is None:
        place = Place(user_id=user.id, name=(body.name or t.title or "Place")[:60], lat=body.lat, lng=body.lng,
                      address=body.address or t.location, keywords=[], auto=True)
        db.add(place)
        db.flush()
    # Remember this exact location text so future events match instantly.
    loc = (t.location or "").split(",")[0].strip()
    if loc and loc.lower() not in [k.lower() for k in (place.keywords or [])] and len(loc) >= 4:
        place.keywords = list(place.keywords or []) + [loc]
    for other in db.query(Trip).filter(Trip.user_id == user.id, Trip.mode == "unmatched", Trip.location == t.location):
        other.to_place_id, other.mode = place.id, "transit"
    db.commit()
    return place_out(place)


# ---------------------------------------------------------------------------- Google Calendar
@app.post("/google/connect")
def google_connect(user: User = Depends(current_user), db: Session = Depends(get_session)):
    if not google_calendar.configured():
        raise HTTPException(503, "Google Calendar isn't set up on this server yet.")
    return {"url": google_calendar.start_url(db, user.id)}


@app.get("/oauth/google/callback")
async def google_callback(state: str = "", code: str = "", error: str = "", db: Session = Depends(get_session)):
    if error or not code:
        return RedirectResponse(f"leavenow://google?ok=0&error={quote(error or 'cancelled')}")
    try:
        async with httpx.AsyncClient(timeout=20) as client:
            await google_calendar.finish(db, state, code, client)
    except Exception as e:  # show the reason in the app
        log.warning("Google connect failed: %s", e)
        return RedirectResponse(f"leavenow://google?ok=0&error={quote(str(e)[:120])}")
    return RedirectResponse("leavenow://google?ok=1")


@app.delete("/google")
def google_disconnect(user: User = Depends(current_user), db: Session = Depends(get_session)):
    s = db.get(UserSettings, user.id)
    s.google_refresh_token, s.google_email = "", ""
    if s.calendar_source == "google":
        s.calendar_source = ""
    db.commit()
    return settings_out(s)


# ---------------------------------------------------------------------------- devices, walks, calendar upload
@app.post("/devices")
def register_device(body: DeviceIn, user: User = Depends(current_user), db: Session = Depends(get_session)):
    d = db.query(Device).filter(Device.apns_token == body.apns_token).one_or_none()
    if d is None:
        d = Device(apns_token=body.apns_token)
        db.add(d)
    d.user_id, d.environment = user.id, body.environment
    if body.push_to_start_token:
        d.push_to_start_token = body.push_to_start_token
    db.commit()
    return {"ok": True}


@app.post("/devices/push-to-start")
def push_to_start(body: TokenIn, user: User = Depends(current_user), db: Session = Depends(get_session)):
    devices = db.query(Device).filter(Device.user_id == user.id).all()
    for d in devices:
        d.push_to_start_token = body.token
    db.commit()
    return {"ok": bool(devices)}


@app.post("/walks")
def log_walk(body: WalkIn, user: User = Depends(current_user), db: Session = Depends(get_session)):
    if body.route_id is not None:
        _own(db, Route, body.route_id, user)
    db.add(WalkSample(user_id=user.id, **body.model_dump()))
    db.commit()
    return {"ok": True}


@app.post("/calendar/events")
def upload_events(events: List[EventIn], user: User = Depends(current_user), db: Session = Depends(get_session)):
    """For phones that read calendars with EventKit instead of the iCal link."""
    events = events[:500]  # ~36 hours of calendar; anything past this is not a real calendar
    s = db.get(UserSettings, user.id)
    now = int(time.time())
    if (s.calendar_source or "") not in ("device", ""):
        return {"trips": 0, "ignored": True}  # another calendar is connected; don't let two sources fight
    if not s.calendar_source:
        s.calendar_source = "device"
    evs = sorted((CalEvent(**e.model_dump()) for e in events), key=lambda e: e.start)
    n = sync_events(db, user.id, evs, s.early_buffer_s, now)
    s.calendar_synced_at = now
    s.calendar_events_seen = len(evs)
    s.calendar_error = ""
    db.commit()
    return {"trips": n}


@app.get("/debug/outbox")
def debug_outbox(_: User = Depends(current_user)):
    if not settings.dev_auth:
        raise HTTPException(404, "Not found")
    return list(apns_module.outbox)[-30:]
