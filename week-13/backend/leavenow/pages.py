"""Public web pages: a homepage and the privacy policy (needed for Google sign-in and the App Store)."""
from __future__ import annotations

from fastapi import APIRouter
from fastapi.responses import HTMLResponse

router = APIRouter()

_STYLE = """
<link rel="preconnect" href="https://fonts.googleapis.com">
<link href="https://fonts.googleapis.com/css2?family=Patrick+Hand&family=Permanent+Marker&display=swap" rel="stylesheet">
<style>
  :root { color-scheme: light; --paper:#f4efe2; --ink:#2b241c; --brown:#856130; --red:#d1262a; --tan:#f5dba8; }
  body { margin: 0; color: var(--ink); font: 21px/1.5 "Patrick Hand", "Comic Sans MS", cursive;
         background-color: var(--paper);
         background-image: linear-gradient(#b8c7d633 1px, transparent 1px), linear-gradient(90deg, #b8c7d633 1px, transparent 1px),
                           linear-gradient(#b8c7d666 1px, transparent 1px), linear-gradient(90deg, #b8c7d666 1px, transparent 1px);
         background-size: 14px 14px, 14px 14px, 56px 56px, 56px 56px; }
  main { max-width: 680px; margin: 0 auto; padding: 64px 22px 120px; }
  h1 { font-family: "Permanent Marker", cursive; color: var(--red); font-size: clamp(64px, 16vw, 120px);
       line-height: .9; margin: 0 0 6px; transform: rotate(-2deg); font-weight: 400; }
  .tag { font-family: "Permanent Marker", cursive; font-size: 26px; transform: rotate(-1deg); margin: 0 0 24px; }
  h2 { font-family: "Permanent Marker", cursive; font-weight: 400; font-size: 26px; margin: 36px 0 6px; }
  p, li { color: var(--ink); }
  a { color: var(--red); }
  .pill { display: inline-block; margin-top: 18px; padding: 10px 26px; border-radius: 999px; background: var(--tan);
          border: 3px solid var(--brown); box-shadow: inset 0 0 0 2px #fff6; color: var(--ink); text-decoration: none;
          font-size: 24px; transform: rotate(-1deg); }
  .muted { color: #6d6457; font-size: 17px; }
  code { font-family: inherit; background: #fff3; }
  .torn { position: fixed; left: 0; right: 0; bottom: 0; height: 46px; background: var(--ink);
          clip-path: polygon(0 60%,4% 30%,8% 70%,13% 20%,18% 65%,24% 35%,29% 75%,35% 15%,41% 60%,47% 40%,52% 80%,58% 25%,63% 65%,69% 35%,74% 70%,80% 20%,86% 60%,91% 30%,96% 70%,100% 40%,100% 100%,0 100%); }
</style>
"""


def _page(title: str, body: str) -> HTMLResponse:
    return HTMLResponse(f"""<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1"><title>{title}</title>{_STYLE}</head>
<body><main>{body}</main><div class="torn"></div></body></html>""")


@router.get("/", include_in_schema=False)
def home() -> HTMLResponse:
    return _page("Chud: Five More Minutes", """
<h1>chud</h1>
<p class="tag">five more minutes. leave on time. keep the minutes that are yours.</p>
<p>Chud is an iPhone app for New York. It reads the events in your calendar, watches live subway
arrival times from the MTA, and sends one alert at the exact moment you need to walk out the door to make it
on time, including transfers.</p>
<a class="pill" href="/privacy">Privacy policy</a>
<h2>Support</h2>
<p>Questions, bugs or account help: email <a href="mailto:maggielu2024@gmail.com">maggielu2024@gmail.com</a>.
You can delete your account any time in the app under Settings &rarr; Delete account.</p>
<p class="muted" style="margin-top:48px">Subway data courtesy of the Metropolitan Transportation Authority.
Chud is not affiliated with the MTA.</p>
""")


@router.get("/privacy", include_in_schema=False)
def privacy() -> HTMLResponse:
    return _page("Chud · Privacy policy", """
<h1>privacy</h1>
<p class="muted">Last updated November 13, 2026</p>
<p>Chud exists to tell you when to leave. It collects only what it needs to do that, never sells your
data, and never shows ads.</p>

<h2>What we collect</h2>
<ul>
  <li><b>Account:</b> a sign-in identifier from Sign in with Apple, and your name if you choose to share it.</li>
  <li><b>Places:</b> the addresses and map coordinates of Home and of places you go (added by you, or looked up
      on Apple Maps from your calendar events).</li>
  <li><b>Calendar events:</b> for upcoming events (about the next 36 hours), the title, location, and start and
      end time, so we can plan trips. Events without a location are not stored unless their title matches one
      of your places.</li>
  <li><b>Device:</b> a push notification token so we can send your alerts.</li>
  <li><b>Walking times (optional):</b> if you turn on “Learn my walking times”, how long your walks to and from
      stations took. Your continuous location is never sent to our server.</li>
</ul>

<h2>Google Calendar</h2>
<p>If you connect Google Calendar, the app requests read-only access
(<code>calendar.readonly</code>) and uses it only to read upcoming events to plan your trips. We do not modify
your calendar, share Google data with anyone, use it for advertising, or use it to train AI models. Chud's
use of information received from Google APIs adheres to the
<a href="https://developers.google.com/terms/api-services-user-data-policy">Google API Services User Data
Policy</a>, including the Limited Use requirements. You can disconnect at any time in the app's settings or at
<a href="https://myaccount.google.com/permissions">myaccount.google.com/permissions</a>.</p>

<h2>How it's used and shared</h2>
<p>Your data is used only to plan trips and send your alerts. It is stored on our server in the United States
(Google Cloud). We share nothing with third parties, except that alerts are delivered through Apple's push
notification service and live train times come from the MTA (we send the MTA nothing about you).</p>

<h2>Keeping and deleting</h2>
<p>Past trips are kept for a short time to improve timing. Delete your account at any time in the app
(Settings → Delete account); this permanently removes your places, trips, walking times and calendar
connection from our server.</p>

<h2>Contact</h2>
<p>Questions or requests: email <a href="mailto:maggielu2024@gmail.com">maggielu2024@gmail.com</a>.</p>
""")
