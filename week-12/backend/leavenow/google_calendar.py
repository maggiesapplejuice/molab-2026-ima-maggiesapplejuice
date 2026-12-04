"""Google Calendar over OAuth: read-only access to the user's events, refreshed on the server."""
from __future__ import annotations

import datetime as dt
import logging
import secrets
import time
from typing import List, Optional
from urllib.parse import urlencode

import httpx
import jwt
from sqlalchemy.orm import Session

from .calendar_sync import CalEvent, LOOKAHEAD_S, sync_events
from .config import settings
from .db import GoogleOAuthState, UserSettings

log = logging.getLogger(__name__)

AUTH_URL = "https://accounts.google.com/o/oauth2/v2/auth"
TOKEN_URL = "https://oauth2.googleapis.com/token"
API = "https://www.googleapis.com/calendar/v3"
SCOPES = "openid email https://www.googleapis.com/auth/calendar.readonly"


def configured() -> bool:
    return bool(settings.google_client_id and settings.google_client_secret and settings.public_url)


def redirect_uri() -> str:
    return settings.public_url.rstrip("/") + "/oauth/google/callback"


def start_url(db: Session, user_id: int) -> str:
    state = secrets.token_urlsafe(24)
    db.query(GoogleOAuthState).filter(GoogleOAuthState.created_at < int(time.time()) - 3600).delete()
    db.add(GoogleOAuthState(state=state, user_id=user_id))
    db.commit()
    return AUTH_URL + "?" + urlencode({
        "client_id": settings.google_client_id, "redirect_uri": redirect_uri(), "response_type": "code",
        "scope": SCOPES, "access_type": "offline", "prompt": "consent", "include_granted_scopes": "true",
        "state": state,
    })


async def finish(db: Session, state: str, code: str, client: httpx.AsyncClient) -> UserSettings:
    row = db.get(GoogleOAuthState, state)
    if row is None or row.created_at < time.time() - 900:
        raise ValueError("This Google sign-in link expired. Try again from the app.")
    r = await client.post(TOKEN_URL, data={
        "code": code, "client_id": settings.google_client_id, "client_secret": settings.google_client_secret,
        "redirect_uri": redirect_uri(), "grant_type": "authorization_code"})
    r.raise_for_status()
    tok = r.json()
    if "refresh_token" not in tok:
        raise ValueError("Google didn't grant offline access. Try connecting again.")
    claims = jwt.decode(tok.get("id_token", ""), options={"verify_signature": False}) if tok.get("id_token") else {}
    s = db.get(UserSettings, row.user_id)
    s.google_refresh_token = tok["refresh_token"]
    s.google_email = claims.get("email", "")
    s.calendar_source = "google"
    s.calendar_synced_at = 0
    s.calendar_error = ""
    db.delete(row)
    db.commit()
    return s


async def _access_token(s: UserSettings, client: httpx.AsyncClient) -> str:
    r = await client.post(TOKEN_URL, data={
        "client_id": settings.google_client_id, "client_secret": settings.google_client_secret,
        "refresh_token": s.google_refresh_token, "grant_type": "refresh_token"})
    if r.status_code == 400 and "invalid_grant" in r.text:
        raise PermissionError("Google access was removed. Reconnect your calendar in the app.")
    r.raise_for_status()
    return r.json()["access_token"]


def _parse(cal_id: str, item: dict) -> Optional[CalEvent]:
    if item.get("status") == "cancelled":
        return None
    start, end = item.get("start", {}), item.get("end", {})
    if "dateTime" not in start:
        return None  # all-day
    s = dt.datetime.fromisoformat(start["dateTime"].replace("Z", "+00:00"))
    e = dt.datetime.fromisoformat(end.get("dateTime", start["dateTime"]).replace("Z", "+00:00"))
    # Skip events you've declined.
    for a in item.get("attendees", []) or []:
        if a.get("self") and a.get("responseStatus") == "declined":
            return None
    return CalEvent(uid=f"{cal_id}:{item.get('iCalUID') or item.get('id')}", title=item.get("summary", "").strip(),
                    location=(item.get("location") or "").strip(), start=int(s.timestamp()), end=int(e.timestamp()))


async def fetch_events(s: UserSettings, client: httpx.AsyncClient, now: int) -> List[CalEvent]:
    token = await _access_token(s, client)
    h = {"authorization": f"Bearer {token}"}
    r = await client.get(f"{API}/users/me/calendarList", headers=h, params={"minAccessRole": "reader"})
    r.raise_for_status()
    cals = [c["id"] for c in r.json().get("items", []) if c.get("selected") or c.get("primary")]
    t0 = dt.datetime.fromtimestamp(now - 6 * 3600, dt.timezone.utc).isoformat()
    t1 = dt.datetime.fromtimestamp(now + LOOKAHEAD_S, dt.timezone.utc).isoformat()
    events: List[CalEvent] = []
    for cal in cals[:15]:
        r = await client.get(f"{API}/calendars/{cal}/events", headers=h, params={
            "timeMin": t0, "timeMax": t1, "singleEvents": "true", "orderBy": "startTime", "maxResults": 250})
        if r.status_code in (403, 404):
            continue
        r.raise_for_status()
        events += [e for e in (_parse(cal, i) for i in r.json().get("items", [])) if e]
    events.sort(key=lambda e: e.start)
    return events


async def sync_user_google(db: Session, s: UserSettings, client: httpx.AsyncClient, now: Optional[int] = None) -> int:
    now = now or int(time.time())
    try:
        events = await fetch_events(s, client, now)
        n = sync_events(db, s.user_id, events, s.early_buffer_s, now)
        s.calendar_error = ""
        return n
    except PermissionError as e:
        s.google_refresh_token, s.calendar_source, s.calendar_error = "", "", str(e)
        return 0
    except Exception as e:
        log.warning("Google sync failed for user %s: %s", s.user_id, e)
        s.calendar_error = "Couldn't reach Google Calendar. Will retry."
        return 0
    finally:
        s.calendar_synced_at = now
        db.commit()
