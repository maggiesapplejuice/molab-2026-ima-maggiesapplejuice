"""Database models. SQLite for v1; set DATABASE_URL to a Postgres URL to switch."""
from __future__ import annotations

import time
from typing import Iterator, Optional

from sqlalchemy import (
    JSON,
    Boolean,
    Column,
    Float,
    ForeignKey,
    Integer,
    String,
    Text,
    create_engine,
)
from sqlalchemy.orm import Session, declarative_base, relationship, sessionmaker

from .config import settings

Base = declarative_base()


def _now() -> int:
    return int(time.time())


class User(Base):
    __tablename__ = "users"
    id = Column(Integer, primary_key=True)
    apple_sub = Column(String, unique=True, nullable=True)
    display_name = Column(String, default="")
    created_at = Column(Integer, default=_now)

    settings = relationship("UserSettings", uselist=False, back_populates="user", cascade="all, delete-orphan")


class SessionToken(Base):
    __tablename__ = "session_tokens"
    id = Column(Integer, primary_key=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), index=True)
    token_hash = Column(String, unique=True, index=True)
    created_at = Column(Integer, default=_now)


class LoginCode(Base):
    """One-time sign-in codes created by the server admin (backup when Sign in with Apple isn't available)."""
    __tablename__ = "login_codes"
    id = Column(Integer, primary_key=True)
    code_hash = Column(String, unique=True, index=True)
    name = Column(String, default="")
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=True)
    expires_at = Column(Integer)
    used_at = Column(Integer, nullable=True)


class UserSettings(Base):
    __tablename__ = "settings"
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), primary_key=True)
    risk_level = Column(String, default="normal")  # safe | normal | tight
    entry_buffer_s = Column(Integer, default=45)  # OMNY tap + stairs
    early_buffer_s = Column(Integer, default=60)  # arrive-by = event start - this
    heads_up_s = Column(Integer, default=300)  # "train in 9. the next 4 minutes are yours." heads-up; 0 = off
    walk_speed_m_s = Column(Float, default=1.45)  # for walk-only trips
    ical_url = Column(Text, default="")  # Google Calendar secret iCal address
    timezone = Column(String, default="America/New_York")
    calendar_synced_at = Column(Integer, default=0)
    calendar_error = Column(Text, default="")
    calendar_events_seen = Column(Integer, default=0)  # events with an address in the last sync
    # Where events come from: "google" (OAuth), "device" (iPhone calendars), "ical" (secret link) or "".
    calendar_source = Column(String, default="")
    google_refresh_token = Column(Text, default="")
    google_email = Column(String, default="")
    onboarded = Column(Boolean, default=False)

    user = relationship("User", back_populates="settings")


class GoogleOAuthState(Base):
    """Short-lived link between a Google sign-in in Safari and the app user who started it."""
    __tablename__ = "google_oauth_states"
    state = Column(String, primary_key=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"))
    created_at = Column(Integer, default=_now)


class Place(Base):
    __tablename__ = "places"
    id = Column(Integer, primary_key=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), index=True)
    name = Column(String)
    is_home = Column(Boolean, default=False)
    lat = Column(Float, nullable=True)
    lng = Column(Float, nullable=True)
    address = Column(Text, default="")
    # Words that map a calendar event to this place, matched against the event title and location.
    keywords = Column(JSON, default=list)
    inside_time_s = Column(Integer, default=0)  # lobby + elevator to your desk
    auto = Column(Boolean, default=False)  # created automatically from a calendar event


class Route(Base):
    __tablename__ = "routes"
    id = Column(Integer, primary_key=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), index=True)
    name = Column(String)
    from_place_id = Column(Integer, ForeignKey("places.id", ondelete="CASCADE"))
    to_place_id = Column(Integer, ForeignKey("places.id", ondelete="CASCADE"))
    # Walk from the origin door to the first platform, fastest and slowest you've seen.
    access_walk_min_s = Column(Integer, default=270)
    access_walk_max_s = Column(Integer, default=300)
    # Walk from the last station exit to the destination door (inside time is on the Place).
    egress_walk_s = Column(Integer, default=210)
    enabled = Column(Boolean, default=True)

    legs = relationship("RouteLeg", order_by="RouteLeg.seq", cascade="all, delete-orphan", back_populates="route")


class RouteLeg(Base):
    __tablename__ = "route_legs"
    id = Column(Integer, primary_key=True)
    route_id = Column(Integer, ForeignKey("routes.id", ondelete="CASCADE"), index=True)
    seq = Column(Integer)
    # Platform-level GTFS stop ids, e.g. L06N (1 Av, Manhattan-bound) -> L03N (Union Sq).
    origin_stop_id = Column(String)
    dest_stop_id = Column(String)
    # Allowed route ids, e.g. ["L"] or ["4", "5", "6", "6X"]. Empty = any train that stops at both.
    route_ids = Column(JSON, default=list)
    # Walk between platforms before boarding this leg (0 for the first leg).
    transfer_walk_s = Column(Integer, default=180)

    route = relationship("Route", back_populates="legs")


class WalkSample(Base):
    __tablename__ = "walk_samples"
    id = Column(Integer, primary_key=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), index=True)
    route_id = Column(Integer, ForeignKey("routes.id", ondelete="CASCADE"), index=True, nullable=True)
    kind = Column(String)  # access | transfer | egress
    key = Column(String, default="", index=True)  # e.g. "access:<place id>:<station id>"
    seconds = Column(Integer)
    source = Column(String, default="geofence")
    started_at = Column(Integer, default=_now)


class Trip(Base):
    __tablename__ = "trips"
    id = Column(Integer, primary_key=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), index=True)
    calendar_uid = Column(String, index=True)  # event UID + start time, or "sim-..." for simulated trips
    title = Column(String, default="")
    location = Column(Text, default="")
    event_start = Column(Integer)
    arrive_by = Column(Integer)
    from_place_id = Column(Integer, nullable=True)
    to_place_id = Column(Integer, nullable=True)
    mode = Column(String, default="transit")  # transit | walk | unmatched | no_route
    # scheduled -> watching -> alerted -> departed -> done ; or missed / skipped
    status = Column(String, default="scheduled", index=True)
    route_id = Column(Integer, nullable=True)
    plan = Column(JSON, nullable=True)  # last computed plan (see engine.Plan.to_dict)
    leave_at = Column(Integer, nullable=True)
    alerted_at = Column(Integer, nullable=True)
    heads_up_at = Column(Integer, nullable=True)
    departed_at = Column(Integer, nullable=True)
    skipped_trip_ids = Column(JSON, default=list)  # first-leg trains the user passed on ("Next train")
    hurry_sent_for = Column(String, nullable=True)
    coach_sent_for = Column(String, nullable=True)
    live_activity_started = Column(Boolean, default=False)
    live_activity_token = Column(Text, nullable=True)  # per-activity update token from the phone
    live_activity_leave_at = Column(Integer, nullable=True)
    # Event-aware wording ({"arrive_phrase", "alert_line", "source"}) and what it was written for.
    vibe = Column(JSON, nullable=True)
    vibe_key = Column(String, nullable=True)
    updated_at = Column(Integer, default=_now, onupdate=_now)


class Device(Base):
    __tablename__ = "devices"
    id = Column(Integer, primary_key=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), index=True)
    apns_token = Column(String, unique=True)
    environment = Column(String, default="sandbox")
    push_to_start_token = Column(Text, nullable=True)
    updated_at = Column(Integer, default=_now, onupdate=_now)


def make_engine(url: Optional[str] = None):
    url = url or settings.database_url
    kwargs = {"connect_args": {"check_same_thread": False}} if url.startswith("sqlite") else {}
    return create_engine(url, future=True, **kwargs)


engine = make_engine()
SessionLocal = sessionmaker(bind=engine, autoflush=False, expire_on_commit=False, future=True)


def init_db(bind=None) -> None:
    """Create tables, and add any new columns to existing tables (tiny built-in migration)."""
    from sqlalchemy import inspect, text

    bind = bind or engine
    Base.metadata.create_all(bind)
    insp = inspect(bind)
    with bind.begin() as conn:
        for table in Base.metadata.sorted_tables:
            have = {c["name"] for c in insp.get_columns(table.name)}
            for col in table.columns:
                if col.name in have:
                    continue
                ddl = col.type.compile(dialect=bind.dialect)
                default = col.default.arg if col.default is not None and not callable(col.default.arg) else None
                if isinstance(default, bool):
                    default = int(default)
                clause = f" DEFAULT {default!r}" if isinstance(default, (int, float, str)) else ""
                conn.execute(text(f'ALTER TABLE {table.name} ADD COLUMN "{col.name}" {ddl}{clause}'))


def get_session() -> Iterator[Session]:
    db = SessionLocal()
    try:
        yield db
    finally:
        db.close()
