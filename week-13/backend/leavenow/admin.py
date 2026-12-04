"""Server admin commands.

    python -m leavenow.admin code <name>          one-time sign-in code for a new account (valid 24 h)
    python -m leavenow.admin code <name> <user>   one-time code that signs in to an existing user id
    python -m leavenow.admin review-codes [n] [hours]   n one-time codes for App Review (default 4, 720 h)
    python -m leavenow.admin users                list accounts
    python -m leavenow.admin calendars            calendar source, last sync and upcoming trips per account
    python -m leavenow.admin test-push <user>     send a test alert to every phone of that user
"""
from __future__ import annotations

import asyncio
import sys

from .apns import APNs
from .auth import create_login_code
from .db import Device, SessionLocal, Trip, User, UserSettings, init_db


def main(argv: list) -> int:
    init_db()
    db = SessionLocal()
    try:
        if len(argv) >= 2 and argv[0] == "code":
            user_id = int(argv[2]) if len(argv) > 2 else None
            print(create_login_code(db, argv[1], user_id))
            return 0
        if argv[:1] == ["review-codes"]:
            n = int(argv[1]) if len(argv) > 1 else 4
            hours = int(argv[2]) if len(argv) > 2 else 720
            print("REVIEW_CODES:", " ".join(create_login_code(db, "App Review", hours=hours) for _ in range(n)))
            return 0
        if argv[:1] == ["users"]:
            for u in db.query(User).order_by(User.id):
                n = db.query(Device).filter(Device.user_id == u.id).count()
                print(f"{u.id}\t{u.display_name or '-'}\tapple={'yes' if u.apple_sub else 'no'}\tdevices={n}")
            return 0
        if argv[:1] == ["calendars"]:
            import time
            now = int(time.time())
            for s in db.query(UserSettings).order_by(UserSettings.user_id):
                ago = f"{(now - s.calendar_synced_at) // 60} min ago" if s.calendar_synced_at else "never"
                trips = db.query(Trip).filter(Trip.user_id == s.user_id, Trip.event_start > now).order_by(Trip.event_start).all()
                print(f"user {s.user_id}: source={s.calendar_source or '-'} google_token={'yes' if s.google_refresh_token else 'no'} "
                      f"ical={'yes' if s.ical_url else 'no'} events_sent={s.calendar_events_seen or 0} synced={ago} error={s.calendar_error or '-'} upcoming={len(trips)}")
                for t in trips[:8]:
                    print(f"    {__import__('datetime').datetime.fromtimestamp(t.event_start, __import__('zoneinfo').ZoneInfo(s.timezone or 'America/New_York')).strftime('%a %H:%M')} {t.status:9} {t.mode:9} {t.title[:40]}")
            return 0
        if len(argv) == 2 and argv[0] == "test-push":
            devices = db.query(Device).filter(Device.user_id == int(argv[1])).all()
            if not devices:
                print("No phones registered for that user (sign in on the phone and allow notifications).")
                return 1

            async def send():
                apns = APNs()
                for d in devices:
                    r = await apns.alert(d.apns_token, d.environment, "Leave now",
                                         "Test from your server: L at 1 Av, then the 5 at Union Sq.", trip_id=0)
                    print(d.environment, r.status, r.reason or "OK")
                await apns.aclose()

            asyncio.run(send())
            return 0
    finally:
        db.close()
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
