## Week 11

**Code:** the app and server live in [maggiesapplejuice/chud](https://github.com/maggiesapplejuice/chud) (private, jht9629-nyu is a collaborator). This folder holds the write-up for the week.

### Pivot: from SOS to Chud (a subway leave-time app)

My final project is now **Chud**, an app that tells you the exact second to walk out the door to catch your train. SOS (Weeks 4–10) stays in this repo as my homework.

**Why I switched:** I take the subway every day and either wait on the platform or watch the doors close. SOS is something I hope nobody needs, so it's hard to test with real people. Chud I can test on myself every morning.

**Why a new repo:** it has two parts, the SwiftUI app (`ios/`) and a Python server (`backend/`), and it already had its own commit history.

**What Chud does**
1. **Reads your calendar** (Google or iPhone). Every event with an address becomes a trip.
2. **Finds the subway route** between home and the event, including transfers.
3. **Watches the MTA's live train times** every 10 seconds, picks the latest train that still gets you there on time, and counts back your walk to the station.
4. **Sends a Time Sensitive "Leave now" push** at that second, plus "Hurry" if the train gets earlier and a new plan if it's cancelled.
5. **Lock Screen Live Activity** with a countdown about 20 minutes before.
6. **Learns your walk:** after 5 trips, your real walking times replace the default guesses.

**Progress:** onboarding, home address search, Today screen with the countdown, map of places, Lock Screen countdown. Hand-drawn graph-paper design. Event-aware notification wording (Claude, with a keyword fallback). Server on a free Google Cloud VM, 13 backend tests.

**Problems:** MTA live data is messy (trains vanish from the feed, no signal underground), Google Calendar sign-in needs Google's approval, and alerts stop if the server goes down.
