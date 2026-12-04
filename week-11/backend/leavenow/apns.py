"""Apple Push Notification service: regular alerts and Live Activity pushes.

Without APNS_* settings it runs in dry-run mode: pushes are logged and kept in `outbox`
so you can develop on the simulator before setting up keys.
"""
from __future__ import annotations

import json
import logging
import time
from collections import deque
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Deque, Dict, Optional

import httpx
import jwt

from .config import Settings, settings as default_settings

log = logging.getLogger(__name__)

HOSTS = {"sandbox": "https://api.sandbox.push.apple.com", "production": "https://api.push.apple.com"}

outbox: Deque[dict] = deque(maxlen=200)


@dataclass
class PushResult:
    ok: bool
    status: int
    reason: str = ""

    @property
    def token_dead(self) -> bool:
        return self.status == 410 or self.reason in {"BadDeviceToken", "Unregistered", "DeviceTokenNotForTopic"}


class APNs:
    def __init__(self, cfg: Optional[Settings] = None, client: Optional[httpx.AsyncClient] = None):
        self.cfg = cfg or default_settings
        self._client = client
        self._jwt: Optional[str] = None
        self._jwt_at = 0.0
        self._key: Optional[str] = None

    @property
    def dry_run(self) -> bool:
        return not self.cfg.apns_configured

    def _token(self) -> str:
        if self._jwt and time.time() - self._jwt_at < 50 * 60:  # Apple wants a refresh every <60 min
            return self._jwt
        if self._key is None:
            self._key = Path(self.cfg.apns_key_path).read_text()
        self._jwt_at = time.time()
        self._jwt = jwt.encode(
            {"iss": self.cfg.apns_team_id, "iat": int(self._jwt_at)},
            self._key,
            algorithm="ES256",
            headers={"kid": self.cfg.apns_key_id},
        )
        return self._jwt

    async def _send(self, device_token: str, environment: str, payload: Dict[str, Any], push_type: str, topic: str,
                    priority: int = 10, collapse_id: Optional[str] = None) -> PushResult:
        entry = {"at": time.time(), "token": device_token[:12], "type": push_type, "payload": payload}
        outbox.append(entry)
        if self.dry_run:
            log.info("[push dry-run] %s %s", push_type, json.dumps(payload)[:400])
            if self.cfg.simulator_udid and push_type == "alert":
                await self._simulator_push(payload)
            return PushResult(True, 200, "dry-run")
        if self._client is None:
            self._client = httpx.AsyncClient(http2=True, timeout=10)
        headers = {
            "authorization": f"bearer {self._token()}",
            "apns-push-type": push_type,
            "apns-topic": topic,
            "apns-priority": str(priority),
            "apns-expiration": str(int(time.time()) + 600),
        }
        if collapse_id:
            headers["apns-collapse-id"] = collapse_id[:64]
        host = HOSTS.get(environment, HOSTS[self.cfg.apns_environment])
        try:
            r = await self._client.post(f"{host}/3/device/{device_token}", json=payload, headers=headers)
        except httpx.HTTPError as e:
            log.warning("APNs request failed: %s", e)
            return PushResult(False, 0, str(e))
        reason = ""
        if r.status_code != 200:
            try:
                reason = r.json().get("reason", "")
            except ValueError:
                reason = r.text[:200]
            log.warning("APNs %s %s", r.status_code, reason)
        return PushResult(r.status_code == 200, r.status_code, reason)

    async def _simulator_push(self, payload: Dict[str, Any]) -> None:
        import asyncio

        body = dict(payload, **{"Simulator Target Bundle": self.cfg.apns_bundle_id})
        try:
            proc = await asyncio.create_subprocess_exec(
                "xcrun", "simctl", "push", self.cfg.simulator_udid, self.cfg.apns_bundle_id, "-",
                stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.DEVNULL, stderr=asyncio.subprocess.PIPE)
            _, err = await proc.communicate(json.dumps(body).encode())
            if proc.returncode:
                log.warning("simctl push failed: %s", err.decode()[:200])
        except FileNotFoundError:
            log.warning("xcrun not found; SIMULATOR_UDID only works on a Mac")

    async def alert(self, device_token: str, environment: str, title: str, body: str, *, trip_id: int,
                    category: str = "LEAVE", time_sensitive: bool = True, kind: str = "leave") -> PushResult:
        payload = {
            "aps": {
                "alert": {"title": title, "body": body},
                "sound": "default",
                "category": category,
                "thread-id": f"trip-{trip_id}",
                "interruption-level": "time-sensitive" if time_sensitive else "active",
                "relevance-score": 1.0,
            },
            "trip_id": trip_id,
            "kind": kind,
        }
        return await self._send(device_token, environment, payload, "alert", self.cfg.apns_bundle_id,
                                collapse_id=f"trip-{trip_id}-{kind}")

    async def background(self, device_token: str, environment: str, data: Dict[str, Any]) -> PushResult:
        """Silent push that wakes the app briefly (iOS may delay or skip these)."""
        payload = {"aps": {"content-available": 1}, **data}
        return await self._send(device_token, environment, payload, "background", self.cfg.apns_bundle_id, priority=5)

    async def live_activity(self, token: str, environment: str, event: str, content_state: Dict[str, Any], *,
                            attributes: Optional[Dict[str, Any]] = None, alert: Optional[Dict[str, str]] = None,
                            stale_date: Optional[int] = None, dismissal_date: Optional[int] = None) -> PushResult:
        """event: start (push-to-start token), update or end (per-activity token)."""
        aps: Dict[str, Any] = {"timestamp": int(time.time()), "event": event, "content-state": content_state}
        if event == "start":
            aps["attributes-type"] = "LeaveAttributes"
            aps["attributes"] = attributes or {}
            aps["alert"] = alert or {"title": "Trip coming up", "body": "Countdown started"}
        elif alert:
            aps["alert"] = alert
        if stale_date:
            aps["stale-date"] = stale_date
        if dismissal_date:
            aps["dismissal-date"] = dismissal_date
        return await self._send(token, environment, {"aps": aps}, "liveactivity",
                                f"{self.cfg.apns_bundle_id}.push-type.liveactivity")

    async def aclose(self) -> None:
        if self._client is not None:
            await self._client.aclose()
