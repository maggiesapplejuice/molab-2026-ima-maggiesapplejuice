"""End-to-end worker test with a fake MTA feed and push in dry-run mode."""
import asyncio

from sqlalchemy.orm import sessionmaker

from leavenow import apns as apns_module
from leavenow.apns import APNs
from leavenow.config import Settings
from leavenow.db import Base, Device, Place, Route, RouteLeg, Trip, User, UserSettings, make_engine
from leavenow.feeds import Snapshot, Train
from leavenow.static_gtfs import StationIndex, Station
from leavenow.worker import Worker

T0 = 1_800_000_000


def m(x):
    return T0 + int(x * 60)


class FakeFeeds:
    def __init__(self, snap):
        self.snap = snap

    async def snapshot(self, names):
        return self.snap

    async def alerts(self):
        return []

    async def aclose(self):
        pass


class Clock:
    def __init__(self, t):
        self.t = t

    def __call__(self):
        return self.t


def index():
    return StationIndex(
        stations={
            "L06": Station("L06", "1 Av", 0, 0, ["L"]),
            "L03": Station("L03", "14 St-Union Sq", 0, 0, ["L"]),
            "635": Station("635", "14 St-Union Sq", 0, 0, ["4", "5", "6"]),
            "629": Station("629", "59 St", 0, 0, ["4", "5", "6"]),
        },
        transfers={},
    )


def setup_db():
    eng = make_engine("sqlite://")
    Base.metadata.create_all(eng)
    S = sessionmaker(bind=eng, expire_on_commit=False)
    db = S()
    db.add(User(id=1, settings=UserSettings(risk_level="normal", entry_buffer_s=45, early_buffer_s=60)))
    db.add_all([Place(id=1, user_id=1, name="Home", is_home=True), Place(id=2, user_id=1, name="Work", inside_time_s=90)])
    db.add(Route(id=1, user_id=1, name="L + 4/5/6", from_place_id=1, to_place_id=2, access_walk_min_s=270,
                 access_walk_max_s=300, egress_walk_s=210,
                 legs=[RouteLeg(seq=0, origin_stop_id="L06N", dest_stop_id="L03N", route_ids=["L"], transfer_walk_s=0),
                       RouteLeg(seq=1, origin_stop_id="635N", dest_stop_id="629N", route_ids=["4", "5", "6"],
                                transfer_walk_s=180)]))
    db.add(Device(user_id=1, apns_token="abc123", environment="sandbox"))
    db.add(Trip(id=1, user_id=1, calendar_uid="x", title="Work", event_start=m(60), arrive_by=m(59),
                from_place_id=1, to_place_id=2, status="scheduled"))
    db.commit()
    db.close()
    return S


def snapshot():
    return Snapshot.from_trains([
        Train("L1", "L", {"L06N": m(35), "L03N": m(37)}),
        Train("L2", "L", {"L06N": m(40), "L03N": m(42)}),
        Train("4a", "4", {"635N": m(40.5), "629N": m(48)}),
        Train("5a", "5", {"635N": m(45.5), "629N": m(53)}),
    ])


def test_worker_plans_then_fires_leave_now_at_the_exact_second():
    S = setup_db()
    clock = Clock(m(20))
    cfg = Settings(poll_seconds=10, live_activity_lead_seconds=1200)
    w = Worker(S, feeds=FakeFeeds(snapshot()), apns=APNs(Settings(apns_key_path="")), cfg=cfg,
               index_loader=index, now=clock)
    apns_module.outbox.clear()

    async def run():
        await w.tick()
        db = S()
        trip = db.get(Trip, 1)
        assert trip.status == "watching"
        assert trip.leave_at == m(40) - 285 - 45
        assert [leg["trip_id"] for leg in trip.plan["legs"]] == ["L2", "5a"]
        db.close()

        # One second before leave-at: the worker schedules the alert for the exact moment.
        clock.t = trip.leave_at - 1
        await w.tick()
        await asyncio.sleep(1.3)
        clock.t = trip.leave_at + 1
        db = S()
        trip = db.get(Trip, 1)
        assert trip.status == "alerted"
        db.close()
        leave = [o for o in apns_module.outbox if o["payload"].get("kind") == "leave"]
        assert len(leave) == 1
        body = leave[0]["payload"]["aps"]["alert"]["body"]
        assert "L at" in body and "then the 5" in body
        assert leave[0]["payload"]["aps"]["interruption-level"] == "time-sensitive"

        # The L leaves; the worker assumes you're on it and coaches the transfer.
        clock.t = m(41)
        w.feeds.snap = Snapshot.from_trains([
            Train("L2", "L", {"L03N": m(42)}),
            Train("5a", "5", {"635N": m(45.5), "629N": m(53)}),
        ])
        await w.tick()
        await w.tick()
        db = S()
        assert db.get(Trip, 1).status == "departed"
        db.close()
        coach = [o for o in apns_module.outbox if o["payload"].get("kind") == "coach"]
        assert coach and "take the 5" in coach[-1]["payload"]["aps"]["alert"]["title"]

    asyncio.run(run())


def test_cancelled_train_triggers_new_plan():
    S = setup_db()
    clock = Clock(m(20))
    w = Worker(S, feeds=FakeFeeds(snapshot()), apns=APNs(Settings(apns_key_path="")), cfg=Settings(poll_seconds=10),
               index_loader=index, now=clock)

    async def run():
        await w.tick()
        db = S()
        trip = db.get(Trip, 1)
        await w.send_leave_now(db, trip)
        db.commit()
        db.close()
        apns_module.outbox.clear()
        # L2 vanishes from the feed before it departs.
        clock.t = m(34)
        w.feeds.snap = Snapshot.from_trains([
            Train("L1", "L", {"L06N": m(35), "L03N": m(37)}),
            Train("L4", "L", {"L06N": m(41), "L03N": m(43)}),
            Train("5a", "5", {"635N": m(45.5), "629N": m(53)}),
            Train("4b", "4", {"635N": m(46.5), "629N": m(54)}),
        ])
        await w.tick()
        kinds = [o["payload"].get("kind") for o in apns_module.outbox]
        assert "next" in kinds
        db = S()
        assert db.get(Trip, 1).status == "watching"
        db.close()

    asyncio.run(run())


def test_iphone_calendar_users_get_a_quiet_sync_nudge_not_spam():
    S = setup_db()
    db = S()
    s = db.get(UserSettings, 1)
    s.calendar_source, s.calendar_synced_at = "device", 0
    db.commit()
    db.close()
    clock = Clock(m(0))
    w = Worker(S, feeds=FakeFeeds(snapshot()), apns=APNs(Settings(apns_key_path="")), cfg=Settings(poll_seconds=10),
               index_loader=index, now=clock)
    apns_module.outbox.clear()

    def nudges():
        return [o for o in apns_module.outbox if o["payload"].get("kind") == "sync_calendar"]

    async def run():
        await w.tick()
        assert len(nudges()) == 1  # trip within 2 h -> nudged
        clock.t += 60
        await w.tick()
        assert len(nudges()) == 1  # not again a minute later
        clock.t += 600
        await w.tick()
        assert len(nudges()) == 2  # ~10 min later while a trip is near
        await w.stop()

    asyncio.run(run())


def test_one_broken_trip_does_not_stop_other_alerts(monkeypatch):
    S = setup_db()
    clock = Clock(m(20))
    w = Worker(S, feeds=FakeFeeds(snapshot()), apns=APNs(Settings(apns_key_path="")), cfg=Settings(poll_seconds=10),
               index_loader=index, now=clock)
    db = S()
    db.add(Trip(id=2, user_id=1, calendar_uid="y", title="Broken", event_start=m(61), arrive_by=m(60),
                from_place_id=1, to_place_id=2, status="scheduled"))
    db.commit()
    db.close()
    real = w._handle_trip

    async def flaky(db, trip, snap, index_, now):
        if trip.id == 2:
            raise RuntimeError("bad data")
        return await real(db, trip, snap, index_, now)

    monkeypatch.setattr(w, "_handle_trip", flaky)

    async def run():
        await w.tick()
        db = S()
        assert db.get(Trip, 1).status == "watching"  # the good trip still got planned
        db.close()
        await w.stop()

    asyncio.run(run())
