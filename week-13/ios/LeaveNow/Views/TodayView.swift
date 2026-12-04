import SwiftUI

/// The one main screen, kept to what matters: when to leave, and the next trains.
/// Everything else (full route, skip, directions) is one tap away in the trip sheet.
struct TodayView: View {
    @EnvironmentObject var state: AppState
    @State private var showPlaces = false
    @State private var showSettings = false
    @State private var openTrip: Trip?
    @State private var toast: String?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let now = Int(ctx.date.timeIntervalSince1970)
            let hero = heroTrip
            let remaining = hero?.leaveAt.map { $0 - now }
            let mood: Theme.Mood = hero?.status == "alerted" ? .go
                : (hero?.plan?.feasible == false ? .late : Theme.Mood.forSeconds(remaining))
            ZStack(alignment: .top) {
                GlowBackground(mood: mood, intensity: hero == nil ? 0.55 : 1)
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        topBar
                        if let hero, let remaining {
                            LeaveBlock(trip: hero, remaining: remaining) { openTrip = hero }
                            if let w = hero.missWarning, hero.status != "departed", remaining > -120 {
                                MissBanner(text: w)
                            }
                            NextTrains(trip: hero, board: state.board, now: now)
                            ForEach(alerts(for: hero)) { AlertBanner(alert: $0) }
                        } else {
                            Headline(freeHeadline, size: 68).padding(.top, 8)
                            // Already drawn here (the drawing-in is just for the welcome screen); he still blinks.
                            BlueberrySketch(animated: false).frame(height: 170).frame(maxWidth: .infinity)
                            if state.trips.isEmpty { emptyState }
                        }
                        laterList(excluding: hero)
                        if let e = state.errorMessage {
                            Text(e).font(.app(13)).foregroundStyle(Theme.red)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 40)
                }
                .scrollIndicators(.hidden)
                .refreshable {
                    await state.refreshAll()
                    if await CalendarSync.shared.sync() { await state.afterCalendarSync() }
                }
            }
        }
        .background(GraphPaper())
        .preferredColorScheme(.light)
        .sheet(isPresented: $showPlaces) { PlacesSheet().textCase(.lowercase) }
        .sheet(isPresented: $showSettings) { SettingsSheet().textCase(.lowercase) }
        .sheet(item: $openTrip) { TripSheet(trip: $0).textCase(.lowercase) }
        .overlay(alignment: .bottom) { toastView }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                await state.refreshTrips()
                await state.refreshBoard()
            }
        }
    }

    /// Your next trip, if you leave for it within ~18 hours (so tomorrow morning shows up tonight).
    private var heroTrip: Trip? {
        guard let t = state.nextTrip, let leave = t.leaveAt else { return nil }
        return leave - Int(Date().timeIntervalSince1970) < 18 * 3600 ? t : nil
    }

    private var freeHeadline: String {
        let n = state.trips.filter { $0.isActive }.count
        return n == 0 ? Slogan.free(for: .now) : "\(n) trip\(n == 1 ? "" : "s")\nplanned."
    }

    /// Service alerts only for the lines you'll actually ride on this trip.
    private func alerts(for trip: Trip) -> [ServiceAlert] {
        let mine = Set(TripText.lines(trip.plan).map { $0.uppercased() })
        guard !mine.isEmpty else { return [] }
        return (state.board?.alerts ?? []).filter { a in
            a.routes.contains { r in mine.contains(r.uppercased()) || mine.contains(String(r.uppercased().dropLast())) }
        }
    }

    // MARK: Pieces

    private var topBar: some View {
        HStack(spacing: 8) {
            BlueberrySketch(animated: false).frame(width: 38, height: 40)
            Caption(Date.now.formatted(.dateTime.weekday(.wide).month().day()))
            Spacer()
            HStack(spacing: 10) {
                GlassIconButton(systemImage: "map") { showPlaces = true }
                    .accessibilityLabel("Places")
                GlassIconButton(systemImage: "slider.horizontal.3") { showSettings = true }
                    .accessibilityLabel("Settings")
            }
        }
        .padding(.top, 6)
    }

    @ViewBuilder
    private func laterList(excluding hero: Trip?) -> some View {
        let list = state.trips
            .filter { $0.id != hero?.id && $0.isActive && $0.eventStart > Int(Date().timeIntervalSince1970) }
            .sorted { $0.eventStart < $1.eventStart }
            .prefix(5)
        if !list.isEmpty {
            Caption("Later").padding(.top, 10)
            VStack(spacing: 10) {
                ForEach(Array(list)) { t in
                    Button { openTrip = t } label: { TripRow(trip: t) }.buttonStyle(.plain)
                }
            }
        }
    }

    private var emptyState: some View {
        GlowCard(colors: [Theme.violet.opacity(0.8), Theme.pink.opacity(0.5)], height: 190) {
            VStack(alignment: .leading, spacing: 10) {
                Caption(state.settings?.calendarSource.isEmpty == false ? "Calendar connected" : "No calendar yet")
                Text(state.settings?.calendarSource.isEmpty == false
                     ? "events with a location show up here. add an address to an event's location field and chud plans the trip."
                     : "Connect a calendar in settings and your trips plan themselves.")
                    .font(.display(28)).foregroundStyle(Theme.ink)
                Spacer(minLength: 4)
                PillButton(title: "Try a practice run", systemImage: "play.fill") { practice() }
            }
        }
    }

    @ViewBuilder
    private var toastView: some View {
        if let toast {
            Text(toast)
                .font(.app(14, .medium))
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 18).padding(.vertical, 12)
                .scribbleBox(.capsule)
                .padding(.bottom, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private func practice() {
        Task {
            do {
                let r = try await APIClient.shared.simulate(leaveInMinutes: 1)
                await state.refreshTrips()
                show("Practice alert at \(TripText.timeWithAmPm(r.leaveAt))")
            } catch {
                show(error.localizedDescription)
            }
        }
    }

    private func show(_ text: String) {
        withAnimation(.snappy) { toast = text }
        Task {
            try? await Task.sleep(for: .seconds(4))
            withAnimation(.snappy) { toast = nil }
        }
    }
}

// MARK: - Leave at

/// "Leave at 1:32", the countdown, and the one line that makes the wait yours.
private struct LeaveBlock: View {
    @EnvironmentObject var state: AppState
    var trip: Trip
    var remaining: Int
    var openDetails: () -> Void
    @State private var confirmLeaving = false

    private var going: Bool { trip.status == "alerted" || remaining <= 0 }

    /// "train in 9. the next 4 minutes are yours." The time before you leave belongs to you.
    private var yoursLine: String? {
        guard !going, trip.status != "departed", remaining >= 60,
              let dep = trip.plan?.legs.first?.depart else { return nil }
        let train = max(1, (dep - Int(Date().timeIntervalSince1970) + 30) / 60)
        let mine = remaining / 60
        guard train > mine else { return nil }
        return "train in \(train). " + (mine == 1 ? "the next minute is yours." : "the next \(mine) minutes are yours.")
    }

    private var headline: String {
        if trip.status == "departed" { return "You're\non your way." }
        if going { return "Go.\nNow." }
        guard let leave = trip.leaveAt else { return "Leave\nsoon." }
        let approx = trip.plan?.isEstimate == true ? "~" : ""
        let when = Calendar.current.isDateInToday(leave.date) ? "" : " tmrw"
        return "Leave at\n\(approx)\(TripText.time(leave))\(when)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: openDetails) {
                HStack(spacing: 6) {
                    Text("\(trip.title.isEmpty ? (trip.toPlace?.name ?? "Next trip") : trip.title) · \(TripText.timeWithAmPm(trip.eventStart))")
                        .font(.app(16, .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.dim)
                }
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows the full route")

            // "go. now." switches to orange-red so it reads as the moment, not just another time.
            Headline(headline, size: 68, color: going ? Theme.red : Theme.cobalt)
                .contentTransition(.numericText())

            if !going, trip.status != "departed" {
                Text("in \(TripText.countdown(remaining))")
                    .font(.display(34).monospacedDigit()).foregroundStyle(Theme.ink)
            }
            if trip.plan?.feasible == false, trip.status != "departed" {
                Text("running late: the earliest train still gets you there after \(TripText.timeWithAmPm(trip.arriveBy))")
                    .font(.app(14, .semibold)).foregroundStyle(Theme.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let yoursLine {
                Text(yoursLine).font(.marker(20)).foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 12) {
                if trip.status == "departed" {
                    // Tapped by mistake? One tap puts it back.
                    PillButton(title: "Not out yet? Undo", systemImage: "arrow.uturn.backward", prominent: false) {
                        act("not-leaving")
                    }
                } else if remaining <= 30 * 60 {
                    // Only offered close to leave time, and it asks first.
                    PillButton(title: "I'm leaving", systemImage: "figure.walk") { confirmLeaving = true }
                }
                if trip.plan?.walkOnly == false && trip.status != "departed" && remaining <= 30 * 60 {
                    // Skip the train we picked and plan around the one after it.
                    PillButton(title: "later train", systemImage: "forward.fill", prominent: false) { act("next-train") }
                }
            }
            .padding(.top, 4)
        }
        .padding(.top, 8)
        .confirmationDialog("Heading out the door now?", isPresented: $confirmLeaving, titleVisibility: .visible) {
            Button("Yes, I'm leaving") { act("leaving") }
            Button("Not yet", role: .cancel) {}
        } message: {
            Text("We'll stop the leave alert for this trip and help with your transfer instead.")
        }
    }

    private func act(_ action: String) {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        Task {
            try? await APIClient.shared.tripAction(trip.id, action)
            if action == "leaving" { WalkTracker.shared.markLeftHome() }
            await state.refreshTrips()
        }
    }
}

// MARK: - Don't miss it

/// Loud, full-width: missing this train means a long wait or being late.
private struct MissBanner: View {
    var text: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 22, weight: .bold)).foregroundStyle(Theme.paper)
            Text(text)
                .font(.app(17, .bold)).foregroundStyle(Theme.paper)
                .fixedSize(horizontal: false, vertical: true)
                .textCase(nil)  // "next L", not "next l"
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.red))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Next trains

/// Your train and the ones after it, with the gap between them called out.
private struct NextTrains: View {
    var trip: Trip
    var board: Board?
    var now: Int

    private struct Row: Identifiable {
        var id: String
        var lines: [String]
        var depart: Int
        var leaveAt: Int?
        var arriveAt: Int?
        var mine: Bool
    }

    /// Live options from the board when it's for this trip (from Home to this place); otherwise the plan.
    private var rows: [Row] {
        guard let plan = trip.plan, !plan.walkOnly, let first = plan.legs.first else { return [] }
        let myLines = plan.legs.map { $0.line ?? $0.routeId }
        let fromHome = trip.fromPlace?.isHome ?? true
        if fromHome, let board, board.place?.id == trip.toPlace?.id {
            var out = board.options.filter { !$0.walkOnly && !$0.legs.isEmpty }.prefix(5).map { o in
                Row(id: o.id, lines: o.legs.map(\.line), depart: o.legs[0].depart, leaveAt: o.leaveAt,
                    arriveAt: o.arriveAt, mine: abs(o.legs[0].depart - first.depart) < 45 && o.legs[0].line == myLines[0])
            }
            if !out.contains(where: \.mine) {  // keep your train on the list even if the board moved on
                out.insert(Row(id: "mine", lines: myLines, depart: first.depart, leaveAt: plan.leaveAt,
                               arriveAt: plan.arriveAt, mine: true), at: 0)
                out.sort { $0.depart < $1.depart }
            }
            return out
        }
        var out = [Row(id: "mine", lines: myLines, depart: first.depart, leaveAt: plan.leaveAt, arriveAt: plan.arriveAt, mine: true)]
        if let next = plan.nextDepart {
            out.append(Row(id: "next", lines: [myLines[0]], depart: next, leaveAt: nil, arriveAt: nil, mine: false))
        }
        return out
    }

    var body: some View {
        if trip.plan?.walkOnly == true {
            HStack(spacing: 10) {
                Image(systemName: "figure.walk").font(.system(size: 20, weight: .semibold))
                Text("Walk there. No train needed.").font(.app(16, .semibold))
                Spacer()
                if let place = trip.toPlace, place.lat != nil { DirectionsButton(place: place) }
            }
            .foregroundStyle(Theme.ink)
            .padding(16)
            .scribbleBox(.rounded(22))
        } else if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Caption("Next trains\(station.map { " from \($0)" } ?? "")")
                    Spacer()
                    if let place = trip.toPlace, place.lat != nil { DirectionsButton(place: place) }
                }
                VStack(spacing: 0) {
                    let list = rows
                    ForEach(Array(list.enumerated()), id: \.element.id) { i, r in
                        if i > 0 {
                            let gap = r.depart - list[i - 1].depart
                            if gap >= 10 * 60 { GapMarker(minutes: gap / 60) }
                        }
                        row(r)
                    }
                }
                .padding(.horizontal, 14)
                .scribbleBox(.rounded(22))
            }
        } else if trip.plan == nil {
            Text("Train times show up about an hour before you leave.")
                .font(.app(14)).foregroundStyle(Theme.dim)
        }
    }

    private var station: String? { trip.plan?.legs.first?.originName }

    private func row(_ r: Row) -> some View {
        let left = r.leaveAt.map { $0 - now }
        let late = r.arriveAt.map { $0 > trip.arriveBy } ?? false
        return HStack(spacing: 10) {
            HStack(spacing: 3) {
                ForEach(Array(r.lines.enumerated()), id: \.offset) { _, l in LineBullet(line: l, size: 26) }
            }
            .frame(minWidth: 58, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(TripText.time(r.depart)).font(.display(26).monospacedDigit()).foregroundStyle(Theme.ink)
                Text(r.mine ? "your train" : (late ? "you'd be late" : (r.arriveAt.map { "arrive \(TripText.time($0))" } ?? "next one")))
                    .font(.app(12, r.mine || late ? .bold : .regular))
                    .foregroundStyle(late ? Theme.red : Theme.ink.opacity(0.7))
            }
            Spacer()
            if let left {
                Text(left > 0 ? "leave in \(TripText.countdown(left))" : "go now")
                    .font(.app(15, .semibold).monospacedDigit())
                    .foregroundStyle(left > 120 ? Theme.ink : Theme.red)
            } else {
                Text("in \(max(0, (r.depart - now) / 60)) min").font(.app(15).monospacedDigit()).foregroundStyle(Theme.ink)
            }
        }
        .padding(.vertical, 12)
        .padding(.horizontal, r.mine ? 8 : 0)
        .background {
            if r.mine { RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.lime.opacity(0.55)) }
        }
        .padding(.horizontal, r.mine ? -8 : 0)
        .padding(.vertical, r.mine ? 4 : 0)
    }
}

/// "18 min gap" between two trains, in red.
private struct GapMarker: View {
    var minutes: Int
    var body: some View {
        HStack(spacing: 8) {
            Rectangle().fill(Theme.red.opacity(0.6)).frame(height: 2)
            Text("\(minutes) min gap").font(.app(13, .bold)).foregroundStyle(Theme.red).fixedSize()
            Rectangle().fill(Theme.red.opacity(0.6)).frame(height: 2)
        }
        .padding(.vertical, 6)
        .accessibilityLabel("\(minutes) minute gap until the next train")
    }
}

// MARK: - Service alert

/// Only shown when it's on your line. Full width so the words fit; tap for the details.
private struct AlertBanner: View {
    var alert: ServiceAlert
    @State private var expanded = false

    var body: some View {
        Button { withAnimation(.snappy) { expanded.toggle() } } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(alert.routes.prefix(4), id: \.self) { LineBullet(line: $0, size: 22) }
                    Text(alert.type.isEmpty ? "Service change" : alert.type)
                        .font(.app(14, .bold)).foregroundStyle(Theme.ink)
                    Spacer()
                    if !alert.description.isEmpty {
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.dim)
                    }
                }
                Text(alert.header)
                    .textCase(nil)  // the MTA's own words, line letters intact
                    .font(.app(15)).foregroundStyle(Theme.ink)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if expanded, !alert.description.isEmpty {
                    Text(alert.description)
                        .textCase(nil)
                        .font(.app(14)).foregroundStyle(Theme.ink.opacity(0.8))
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.yellow.opacity(0.85)))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.ink.opacity(0.25)))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Trip rows and sheet

private struct TripRow: View {
    var trip: Trip
    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Text(TripText.time(trip.eventStart))
                .font(.display(30)).foregroundStyle(Theme.ink)
                .frame(width: 76, alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
                Text(trip.title.isEmpty ? "Event" : trip.title).font(.app(16, .semibold))
                    .foregroundStyle(Theme.ink).lineLimit(1)
                Text(detail).font(.app(13)).foregroundStyle(Theme.ink.opacity(0.6)).lineLimit(1)
            }
            Spacer()
            HStack(spacing: 3) {
                ForEach(Array(TripText.lines(trip.plan).enumerated()), id: \.offset) { _, l in LineBullet(line: l, size: 22) }
                if trip.mode == "walk" { Image(systemName: "figure.walk").foregroundStyle(Theme.ink.opacity(0.8)) }
            }
        }
        .padding(16)
        .scribbleBox(.rounded(24))
    }

    private var detail: String {
        if trip.mode == "unmatched" { return "Finding \(trip.location.isEmpty ? "the place" : trip.location)…" }
        if trip.mode == "no_route" { return "No subway route found" }
        if let l = trip.leaveAt, trip.isActive { return "leave \(TripText.timeWithAmPm(l)) · \(trip.toPlace?.name ?? "")" }
        return trip.toPlace?.name ?? trip.location
    }
}

struct TripSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    var trip: Trip

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Caption(trip.eventStart.date.formatted(.dateTime.weekday(.wide).hour().minute()))
            Text(trip.title.isEmpty ? "Event" : trip.title).font(.display(40)).foregroundStyle(Theme.ink)
            if !trip.location.isEmpty {
                Label(trip.location, systemImage: "mappin").font(.app(15)).foregroundStyle(Theme.ink.opacity(0.75))
            }
            if let place = trip.toPlace, place.lat != nil { DirectionsButton(place: place) }
            if let plan = trip.plan {
                RouteLine(stops: [.init(title: trip.fromPlace?.name ?? "Home", time: TripText.time(plan.leaveAt))]
                          + plan.legs.map { .init(title: "\($0.originName ?? "") → \($0.destName ?? "")",
                                                  time: TripText.time($0.depart), line: $0.line ?? $0.routeId) }
                          + [.init(title: trip.toPlace?.name ?? "Destination", time: TripText.time(plan.arriveAt))],
                          accent: Theme.lime)
            } else {
                Text("The exact plan appears about an hour before, once live train times are in.")
                    .font(.app(15)).foregroundStyle(Theme.ink.opacity(0.7))
            }
            Spacer()
            if trip.isActive {
                PillButton(title: "Skip this trip", systemImage: "xmark") {
                    Task {
                        try? await APIClient.shared.tripAction(trip.id, "skip")
                        await state.refreshTrips()
                        dismiss()
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(24)
        .presentationDetents([.medium, .large])
        .presentationBackground(Theme.paper)
        .preferredColorScheme(.light)
    }
}


// MARK: - Directions

/// Opens turn-by-turn transit directions to a place in Apple Maps or Google Maps. No typing.
struct DirectionsButton: View {
    var place: Place

    var body: some View {
        Menu {
            Button { open(apple) } label: { Label("Apple Maps", systemImage: "map") }
            Button { open(google) } label: { Label("Google Maps", systemImage: "globe") }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.turn.up.right.diamond.fill")
                    .font(.system(size: 14, weight: .bold))
                Text("directions").font(.app(16))
            }
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .scribbleBox(.capsule, fill: Theme.yellow, seed: 12)
        } primaryAction: {
            open(apple)
        }
        .accessibilityLabel("Directions to \(place.name)")
    }

    private var apple: URL? {
        guard let lat = place.lat, let lng = place.lng else { return nil }
        let name = place.name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        return URL(string: "https://maps.apple.com/?daddr=\(lat),\(lng)&dirflg=r&q=\(name)")
    }

    private var google: URL? {
        guard let lat = place.lat, let lng = place.lng else { return nil }
        return URL(string: "https://www.google.com/maps/dir/?api=1&destination=\(lat),\(lng)&travelmode=transit")
    }

    private func open(_ url: URL?) {
        guard let url else { return }
        UIApplication.shared.open(url)
    }
}

// MARK: - Headlines for days with nothing on

enum Slogan {
    private static let lines = [
        "nowhere\nto be.",
        "couch\nmode: on.",
        "no trains\nto chase.",
        "stay put,\nchud.",
        "zero\nplaces to be.",
        "the subway\ncan wait.",
        "pajamas\nallowed.",
    ]

    /// Same line all day, a different one each day.
    static func free(for day: Date) -> String {
        let n = Calendar.current.ordinality(of: .day, in: .era, for: day) ?? 0
        return lines[n % lines.count]
    }
}
