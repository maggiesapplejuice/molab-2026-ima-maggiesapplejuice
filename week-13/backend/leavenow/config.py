"""Runtime settings, all read from environment variables (see .env.example)."""
from __future__ import annotations

import os
from dataclasses import dataclass, field
from pathlib import Path


def _bool(name: str, default: bool = False) -> bool:
    return os.environ.get(name, str(default)).strip().lower() in {"1", "true", "yes", "on"}


@dataclass(frozen=True)
class Settings:
    database_url: str = field(default_factory=lambda: os.environ.get("DATABASE_URL", "sqlite:///./leavenow.db"))
    data_dir: Path = field(default_factory=lambda: Path(os.environ.get("DATA_DIR", "./data")))

    # How often the worker re-checks the MTA feeds while a trip is being watched.
    poll_seconds: float = field(default_factory=lambda: float(os.environ.get("POLL_SECONDS", "10")))
    # How often calendars are re-read.
    calendar_sync_seconds: float = field(default_factory=lambda: float(os.environ.get("CALENDAR_SYNC_SECONDS", "300")))
    # A trip starts being watched this long before arrive-by.
    watch_window_seconds: int = field(default_factory=lambda: int(os.environ.get("WATCH_WINDOW_SECONDS", "4500")))
    # Live Activity countdown starts this long before leave-at.
    live_activity_lead_seconds: int = field(default_factory=lambda: int(os.environ.get("LIVE_ACTIVITY_LEAD_SECONDS", "3600")))

    # Apple Push Notification service (token auth with a .p8 key).
    apns_key_path: str = field(default_factory=lambda: os.environ.get("APNS_KEY_PATH", ""))
    apns_key_id: str = field(default_factory=lambda: os.environ.get("APNS_KEY_ID", ""))
    apns_team_id: str = field(default_factory=lambda: os.environ.get("APNS_TEAM_ID", ""))
    apns_bundle_id: str = field(default_factory=lambda: os.environ.get("APNS_BUNDLE_ID", "com.example.LeaveNow"))
    # "sandbox" for Xcode debug builds, "production" for TestFlight / App Store.
    apns_environment: str = field(default_factory=lambda: os.environ.get("APNS_ENVIRONMENT", "sandbox"))

    # Google Calendar OAuth (a "Web application" client in Google Cloud console).
    google_client_id: str = field(default_factory=lambda: os.environ.get("GOOGLE_CLIENT_ID", ""))
    google_client_secret: str = field(default_factory=lambda: os.environ.get("GOOGLE_CLIENT_SECRET", ""))
    # This server's public https address, e.g. https://35-227-111-20.sslip.io
    public_url: str = field(default_factory=lambda: os.environ.get("PUBLIC_URL", ""))
    # Show "Sign in with Google" in the app. Off until Google verifies the OAuth app (unverified apps show a
    # warning screen, and in Testing mode refresh tokens expire after 7 days). iPhone Calendar covers Google anyway.
    google_signin: bool = field(default_factory=lambda: _bool("GOOGLE_SIGNIN", False))
    # iPhone-calendar users: quietly wake the app to re-read the calendar this often (and more often before a trip).
    calendar_nudge_seconds: int = field(default_factory=lambda: int(os.environ.get("CALENDAR_NUDGE_SECONDS", "1200")))
    calendar_nudge_soon_seconds: int = field(default_factory=lambda: int(os.environ.get("CALENDAR_NUDGE_SOON_SECONDS", "600")))

    # Local testing: in dry-run mode, also show alert pushes in this iOS Simulator (xcrun simctl push).
    simulator_udid: str = field(default_factory=lambda: os.environ.get("SIMULATOR_UDID", ""))

    # Allows /auth/dev (no Apple sign-in). Only for local development and the simulator.
    dev_auth: bool = field(default_factory=lambda: _bool("DEV_AUTH", False))
    # Turns off the background worker (used by tests).
    disable_worker: bool = field(default_factory=lambda: _bool("DISABLE_WORKER", False))

    @property
    def apns_configured(self) -> bool:
        return bool(self.apns_key_path and self.apns_key_id and self.apns_team_id)


settings = Settings()
