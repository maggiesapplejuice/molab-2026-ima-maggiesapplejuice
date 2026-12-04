"""Event-aware wording, written by Claude once per event.

"At your desk" fits work; a case competition should say something like "in the pitch room", a class
"in your seat". Claude writes two short strings per event; without an API key (or if the call fails)
simple keyword rules fill in so the app never shows a blank.
"""
from __future__ import annotations

import json
import logging
import os
import re
from typing import Dict, Optional

log = logging.getLogger(__name__)

MODEL = "claude-opus-5-5"

SCHEMA = {
    "type": "object",
    "properties": {
        "arrive_phrase": {
            "type": "string",
            "description": "Where the person will be once they've arrived, 2-5 lowercase words starting with "
                           "'at', 'in' or 'on', e.g. 'at your desk', 'in the pitch room', 'in your seat'.",
        },
        "alert_line": {
            "type": "string",
            "description": "One short, funny nudge for the leave-now alert, lowercase, max 8 words, no emoji.",
        },
    },
    "required": ["arrive_phrase", "alert_line"],
    "additionalProperties": False,
}

SYSTEM = (
    "You write tiny bits of copy for Chud, a warm, playful NYC app that tells people the exact second to leave for "
    "their next event by subway. Tone: dry, warm, a little unhinged, never mean. Given a calendar event, write "
    "where the person will be once they get there (it replaces the default 'at your desk') and a one-line nudge "
    "for the 'leave now' push notification. Be specific to the event when the title makes its nature clear; "
    "otherwise stay generic. Keep it short and lowercase."
)

_RULES = [
    (r"\b(work|shift|office)\b", "at your desk", "the clock's ticking, literally."),
    (r"\b(case comp|competition|pitch|finals)\b", "in the pitch room", "go win the thing."),
    (r"\b(class|lecture|seminar|recitation|lab)\b", "in your seat", "attendance is a thing."),
    (r"\b(interview)\b", "in the hot seat", "you've got this. go."),
    (r"\b(gym|workout|run|yoga|pilates)\b", "at the gym", "the warm-up starts now."),
    (r"\b(dinner|lunch|brunch|breakfast|coffee|drinks)\b", "at the table", "someone's already ordering."),
    (r"\b(club|meeting|sync|standup)\b", "in the meeting", "be the one who's on time."),
    (r"\b(doctor|dentist|appointment)\b", "in the waiting room", "they will call your name."),
]


def fallback(title: str) -> Dict[str, str]:
    t = (title or "").lower()
    for pattern, arrive, line in _RULES:
        if re.search(pattern, t):
            return {"arrive_phrase": arrive, "alert_line": line, "source": "rules"}
    return {"arrive_phrase": "there", "alert_line": "shoes on. out the door.", "source": "rules"}


def _clean(d: dict) -> Optional[Dict[str, str]]:
    arrive = str(d.get("arrive_phrase", "")).strip().lower().rstrip(".")
    line = str(d.get("alert_line", "")).strip().lower()
    if not arrive or len(arrive) > 40 or not line or len(line) > 80:
        return None
    return {"arrive_phrase": arrive, "alert_line": line, "source": "claude"}


_client = None


def _get_client():
    global _client
    if _client is None:
        import anthropic  # imported lazily so the server runs without it

        _client = anthropic.AsyncAnthropic()
    return _client


def available() -> bool:
    return bool(os.environ.get("ANTHROPIC_API_KEY"))


async def write_vibe(title: str, location: str, place_name: str) -> Dict[str, str]:
    """Claude's wording for an event, or the keyword fallback."""
    if not available():
        return fallback(title)
    import anthropic

    event = json.dumps({"title": title, "location": location, "place": place_name})
    try:
        response = await _get_client().beta.messages.create(
            model=MODEL,
            max_tokens=1000,
            system=SYSTEM,
            messages=[{"role": "user", "content": f"Calendar event: {event}"}],
            output_config={"effort": "low", "format": {"type": "json_schema", "schema": SCHEMA}},
            betas=["server-side-fallback-2026-07-01"],
            fallbacks="default",
        )
    except anthropic.RateLimitError:
        log.warning("Vibe: rate limited, using rules")
        return fallback(title)
    except anthropic.APIStatusError as e:
        log.warning("Vibe: API error %s, using rules", e.status_code)
        return fallback(title)
    except anthropic.APIConnectionError:
        log.warning("Vibe: network error, using rules")
        return fallback(title)
    if response.stop_reason == "refusal":
        return fallback(title)
    text = next((b.text for b in response.content if b.type == "text"), "")
    try:
        return _clean(json.loads(text)) or fallback(title)
    except (ValueError, TypeError):
        return fallback(title)
