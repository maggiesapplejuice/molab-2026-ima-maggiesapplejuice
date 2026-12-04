## Week 13

**Code:** `ios/` is the SwiftUI app (open `ios/LeaveNow.xcodeproj`), `backend/` is the FastAPI server. Chud as of Dec 2, build 18, the App Store version (chud commit `f298611`). Full history and setup steps: [maggiesapplejuice/chud](https://github.com/maggiesapplejuice/chud).

### How to try Chud

**On an iPhone (easiest, the full app):** download [Chud: Five More Minutes](https://apps.apple.com/us/app/chud-five-more-minutes/id6841809224) from the App Store. This is the only way to get the real calendar, live trains and "Leave now" alerts.

**On a Mac, in Xcode (demo mode, no server needed):**
1. Click the green **Code** button → **Download ZIP**, and unzip it.
2. Double-click `week-13/ios/LeaveNow.xcodeproj` to open it in Xcode.
3. Click **LeaveNow** in the left sidebar → **Signing & Capabilities** → set **Team** to your own Apple ID. Do the same for **LeaveNowWidgets**.
4. At the top of Xcode, pick an iPhone simulator (for example iPhone 17).
5. **Product → Scheme → Edit Scheme → Run → Arguments** → **+** under "Arguments Passed On Launch" → type `-demo`.
6. Press **▶ Run**.

The simulator opens Chud with a sample trip, with no sign-in or server. Use `-demo-go` instead of `-demo` to see the red "Go. Now." screen. Without `-demo`, the app stops at sign-in, because **Developer sign-in** only works with a server running on your own Mac (see **Run it on your Mac** in the [chud README](https://github.com/maggiesapplejuice/chud#run-it-on-your-mac-5-minutes)).

**Where the code is:** `ios/LeaveNow/Views/` has the screens (`TodayView.swift` is the main one), `ios/LeaveNow/` has the app logic, `ios/LeaveNowWidgets/` has the Lock Screen countdown, and `backend/leavenow/` has the server (`engine.py` works out the leave time).

**Progress:** **Chud is live on the App Store.** Builds 3–18 (Dec 1–2) got it through review:
- **App Store prep:** app icon, support and privacy contact, privacy manifest, privacy policy links, a neutral permission button (Apple doesn't allow "Allow" buttons that push you to accept).
- **Account deletion** that removes everything on the server, plus clear errors if it fails.
- **Calendar:** iPhone calendar now syncs in near real time, and moved or deleted events are cleaned up. Google sign-in is hidden until Google verifies the app.
- **Fixed changing your home address:** old routes are dropped when a place moves.
- **Final look:** crayon fonts, a cobalt / orange-red palette, a new blueberry chud icon and logo animation.
- **Onboarding:** shorter calendar step, a note for events without a location, and a pace step that asks "Maps says 7 minutes, how long does it really take you?"
- **"Go now" is red** so it stands out. Lock Screen Live Activity fix.
- **Server:** each user's work runs in isolation, inputs have limits, 23 backend tests (engine, routing, calendar, worker).

**Problems**
- Google Calendar needs Google's verification before people outside my test list can sign in, so for now it's iPhone calendar only.
- Alerts depend on my server (a free Google Cloud VM) staying up.
- Underground there's often no signal, so a late train change can't always reach the phone.

**Plans (week 14)**
- Now that anyone can download it, give Chud to 2–3 friends who take the subway and write down where they get stuck
- Fix what comes up, record a demo of a real trip from the "Leave now" push to the platform, final presentation

**Final presentation checklist**

- **App buildable:** iOS app in `ios/`, FastAPI server in `backend/`, setup steps in the repo README
- **Testable by another person:** anyone can download Chud from the App Store (jht9629-nyu is also a collaborator on the repo)
- **Sources:**
  - [MTA real-time GTFS feeds](https://api.mta.info/) for live train times
  - Apple docs: ActivityKit (Live Activities), EventKit (calendar), Time Sensitive notifications / APNs, MapKit
  - [Google Calendar API](https://developers.google.com/calendar)
  - [FastAPI](https://fastapi.tiangolo.com/), Google Cloud (free VM)
  - Claude (Anthropic) for event-aware notification wording, and AI coding help
  - [Hacking with Swift: 100 Days of SwiftUI](https://www.hackingwithswift.com/100/swiftui)
  - Fonts: Permanent Marker, Patrick Hand (Google Fonts)
- **Lessons learned:**
  - Pick a project you can test on yourself every day. That's why I switched from SOS to Chud.
  - Live transit data is messy (trains vanish from the feed, no signal underground), so the app has to plan for missing data.
  - Getting through App Store review takes a lot besides features: privacy manifest, account deletion, permission wording, support pages.
- **Possible next steps:** Google verification so anyone can connect Google Calendar, learn each person's walk time from real trips, handle no-signal stations better, buses and LIRR / Metro-North, Apple Watch.

**Questions**
- Is it worth going through Google's verification before the final, or is iPhone calendar enough for the demo?
- When there's no signal underground, is it better to warn people before they go down, or to just trust the last plan?
- For a real app, should the server move off the free VM, and what would you use?
