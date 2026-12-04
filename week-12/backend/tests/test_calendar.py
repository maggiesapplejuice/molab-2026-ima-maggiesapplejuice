import datetime as dt

import pytest
from sqlalchemy.orm import sessionmaker

from leavenow.calendar_sync import CalEvent, match_place, parse_ics, sync_events
from leavenow.db import Base, Place, Trip, User, make_engine

NY = "America/New_York"

ICS = """BEGIN:VCALENDAR
VERSION:2.0
PRODID:-//test//EN
BEGIN:VEVENT
UID:shift-1
DTSTART;TZID=America/New_York:20261116T140000
DTEND;TZID=America/New_York:20261116T210000
RRULE:FREQ=WEEKLY;BYDAY=MO,WE,FR
SUMMARY:Work
LOCATION:150 E 58th St, New York, NY 10155
END:VEVENT
BEGIN:VEVENT
UID:class-1
DTSTART;TZID=America/New_York:20261116T110000
DTEND;TZID=America/New_York:20261116T121500
SUMMARY:Data Structures
LOCATION:Silver Center, 100 Washington Square E
END:VEVENT
BEGIN:VEVENT
UID:zoom-1
DTSTART;TZID=America/New_York:20261116T180000
DTEND;TZID=America/New_York:20261116T190000
SUMMARY:Club call
LOCATION:https://nyu.zoom.us/j/123
END:VEVENT
BEGIN:VEVENT
UID:allday
DTSTART;VALUE=DATE:20261116
SUMMARY:Holiday
END:VEVENT
END:VCALENDAR
"""


def epoch(y, mo, d, h, mi):
    from zoneinfo import ZoneInfo

    return int(dt.datetime(y, mo, d, h, mi, tzinfo=ZoneInfo(NY)).timestamp())


@pytest.fixture()
def db():
    eng = make_engine("sqlite://")
    Base.metadata.create_all(eng)
    s = sessionmaker(bind=eng)()
    u = User(id=1)
    s.add(u)
    s.add_all(
        [
            Place(id=1, user_id=1, name="Home", is_home=True, keywords=[]),
            Place(id=2, user_id=1, name="Work", address="150 E 58th St, New York", keywords=["work"], inside_time_s=90),
            Place(id=3, user_id=1, name="Silver", keywords=["silver center"]),
        ]
    )
    s.commit()
    yield s
    s.close()


def test_parse_ics_expands_recurrence_and_skips_all_day():
    now = epoch(2026, 11, 16, 8, 0)
    evs = parse_ics(ICS, now, horizon_s=5 * 24 * 3600)
    titles = [e.title for e in evs]
    assert "Holiday" not in titles
    assert titles.count("Work") == 3  # Mon, Wed, Fri
    assert evs[0].title == "Data Structures"


def test_match_place_by_address_and_keyword(db):
    places = db.query(Place).all()
    ev = CalEvent("x", "Shift", "150 E 58th St, New York, NY", 0, 0)
    assert match_place(ev, places).name == "Work"
    ev2 = CalEvent("y", "Work", "", 0, 0)
    assert match_place(ev2, places).name == "Work"


def test_sync_creates_trips_with_origin_and_arrive_by(db):
    now = epoch(2026, 11, 16, 8, 0)
    evs = parse_ics(ICS, now, horizon_s=20 * 3600)
    n = sync_events(db, 1, evs, early_buffer_s=60, now=now)
    trips = db.query(Trip).order_by(Trip.event_start).all()
    assert n == 2  # class + work; the zoom call and holiday are skipped
    work = [t for t in trips if t.title == "Work"][0]
    assert work.arrive_by == epoch(2026, 11, 16, 13, 59)
    assert work.to_place_id == 2 and work.from_place_id == 1  # class ends 12:15, too early to leave from there
    # Re-sync is idempotent.
    sync_events(db, 1, evs, early_buffer_s=60, now=now)
    assert db.query(Trip).count() == 2


def test_origin_is_previous_event_when_close():
    places = [
        Place(id=1, user_id=1, name="Home", is_home=True, keywords=[]),
        Place(id=2, user_id=1, name="Work", keywords=["work"]),
        Place(id=3, user_id=1, name="Silver", keywords=["silver"]),
    ]
    eng = make_engine("sqlite://")
    Base.metadata.create_all(eng)
    s = sessionmaker(bind=eng)()
    s.add(User(id=1))
    s.add_all(places)
    s.commit()
    now = epoch(2026, 11, 16, 8, 0)
    evs = [
        CalEvent("c", "Lecture", "Silver Center", epoch(2026, 11, 16, 12, 30), epoch(2026, 11, 16, 13, 20)),
        CalEvent("w", "Work", "", epoch(2026, 11, 16, 14, 0), epoch(2026, 11, 16, 21, 0)),
    ]
    sync_events(s, 1, evs, 60, now)
    work = s.query(Trip).filter(Trip.title == "Work").one()
    assert work.from_place_id == 3


def test_login_code_is_one_time(db):
    from fastapi import HTTPException
    from leavenow.auth import create_login_code, redeem_login_code

    code = create_login_code(db, "maggie")
    user = redeem_login_code(db, code.lower().replace("-", " "))
    assert user.id and user.display_name == "maggie"
    with pytest.raises(HTTPException):
        redeem_login_code(db, code)


def test_vibe_rules_without_api_key(monkeypatch):
    from leavenow import vibes

    monkeypatch.delenv("ANTHROPIC_API_KEY", raising=False)
    assert vibes.fallback("Work")["arrive_phrase"] == "at your desk"
    assert vibes.fallback("NYU PMC Case Competition Finals")["arrive_phrase"] == "in the pitch room"
    assert vibes.fallback("Data Structures lecture")["arrive_phrase"] == "in your seat"
    import asyncio
    assert asyncio.run(vibes.write_vibe("Work", "", "Work"))["source"] == "rules"
