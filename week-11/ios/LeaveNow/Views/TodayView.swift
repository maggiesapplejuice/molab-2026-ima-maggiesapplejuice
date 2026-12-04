import SwiftUI

/// The one main screen: when to leave, how you'll go, and what's next.
struct TodayView: View {
    @EnvironmentObject var state: AppState
    @State private var day = Calendar.current.startOfDay(for: .now)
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
                    VStack(alignment: .leading, spacing: 18) {
                        topBar
                        DayStrip(day: $day, trips: state.trips)
                        headline(hero: hero, remaining: remaining)
                        if let hero, let remaining {
                            HeroCard(trip: hero, remaining: remaining, mood: mood)
                            MetricGrid(trip: hero, board: state.board, mood: mood)
                        }
                        if !liveOptions.isEmpty { LiveOptions(board: state.board!, now: now) }
                        laterList
                        if state.trips.isEmpty { emptyState }
                        if let e = state.errorMessage {
                            Text(e).font(.app(13)).foregroundStyle(Theme.peach)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 40)
                }
                .scrollIndicators(.hidden)
                .refreshable { await state.refreshAll() }
            }
        }
        .background(GraphPaper())
        .preferredColorScheme(.light)
        .sheet(isPresented: $showPlaces) { PlacesSheet() }
        .sheet(isPresented: $showSettings) { SettingsSheet() }
        .sheet(item: $openTrip) { TripSheet(trip: $0) }
        .overlay(alignment: .bottom) { toastView }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                await state.refreshTrips()
                await state.refreshBoard()
            }
        }
    }

    /// The trip the big countdown is about: the next active one, if it's on the selected day.
    /// The trip the big countdown is about: on Today, your next trip within ~18 hours (so tomorrow
    /// morning shows up tonight); on another day, that day's next trip.
    private var heroTrip: Trip? {
        guard let t = state.nextTrip, let leave = t.leaveAt else { return nil }
        if Calendar.current.isDateInToday(day) {
            return leave - Int(Date().timeIntervalSince1970) < 18 * 3600 ? t : nil
        }
        return Calendar.current.isDate(t.eventStart.date, inSameDayAs: day) ? t : nil
    }

    private var liveOptions: [BoardOption] {
        guard Calendar.current.isDateInToday(day) else { return [] }
        return state.board?.options ?? []
    }

    // MARK: Pieces

    private var topBar: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Caption(Date.now.formatted(.dateTime.weekday(.wide).month().day()))
            }
            Spacer()
            Group {
                HStack(spacing: 10) {
                    GlassIconButton(systemImage: "map") { showPlaces = true }
                    GlassIconButton(systemImage: "slider.horizontal.3") { showSettings = true }
                }
            }
        }
        .padding(.top, 6)
    }

    @ViewBuilder
    private func headline(hero: Trip?, remaining: Int?) -> some View {
        let text: String = {
            guard let hero, let leave = hero.leaveAt else {
                let n = state.trips(on: day).count
                return n == 0 ? Slogan.free(for: day) : "\(n) trip\(n == 1 ? "" : "s")\nplanned."
            }
            if hero.status == "alerted" || (remaining ?? 1) <= 0 { return "Go.\nNow." }
            if hero.status == "departed" { return "You're\non your way." }
            let approx = hero.plan?.isEstimate == true ? "~" : ""
            let when = Calendar.current.isDateInToday(leave.date) ? "" : " tmrw"
            return "Leave at\n\(approx)\(TripText.time(leave))\(when)"
        }()
        Headline(text, size: 68)
            .contentTransition(.numericText())
            .padding(.top, 8)
    }

    @ViewBuilder
    private var laterList: some View {
        let list = state.trips(on: day).filter { $0.id != heroTrip?.id && $0.status != "skipped" }
        if !list.isEmpty {
            Caption(Calendar.current.isDateInToday(day) ? "Later today" : "This day")
                .padding(.top, 6)
            VStack(spacing: 10) {
                ForEach(list) { t in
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
                     ? "Events with an address will show up here."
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

// MARK: - Day strip

private struct DayStrip: View {
    @Binding var day: Date
    var trips: [Trip]

    var body: some View {
        let cal = Calendar.current
        let start = cal.startOfDay(for: .now)
        let days = (0..<7).compactMap { cal.date(byAdding: .day, value: $0, to: start) }
        HStack(spacing: 8) {
            ForEach(days, id: \.self) { d in
                let selected = cal.isDate(d, inSameDayAs: day)
                let has = trips.contains { cal.isDate($0.eventStart.date, inSameDayAs: d) }
                Button {
                    withAnimation(.snappy) { day = d }
                } label: {
                    VStack(spacing: 4) {
                        Text(d.formatted(.dateTime.weekday(.narrow)))
                            .font(.app(15, .semibold))
                            .foregroundStyle(selected ? Theme.paper : Theme.ink)
                            .frame(width: 40, height: 40)
                            .background(Circle().fill(selected ? Theme.red : Theme.paper.opacity(0.9)))
                            .overlay(Circle().strokeBorder(Theme.ink.opacity(selected ? 0 : 0.35)))
                        Circle().fill(has ? Theme.lime : .clear).frame(width: 4, height: 4)
                    }
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity)
            }
        }
    }
}

// MARK: - Hero

private struct HeroCard: View {
    @EnvironmentObject var state: AppState
    var trip: Trip
    var remaining: Int
    var mood: Theme.Mood

    var body: some View {
        VStack(spacing: 18) {
            ZStack {
                TickRing(progress: progress, color: mood.accent).frame(width: 270, height: 270)
                VStack(spacing: 10) {
                    if trip.status == "alerted" || remaining <= 0 {
                        DotMatrixText(text: "GO!", dot: 9, color: Theme.yellow)
                    } else {
                        DotMatrixText(text: TripText.countdown(remaining), dot: remaining >= 3600 ? 6 : 9)
                    }
                    Caption(remaining > 0 && trip.status != "alerted" ? "to leave" : "leave now")
                }
            }
            .padding(.top, 6)

            VStack(spacing: 4) {
                Text(trip.title.isEmpty ? (trip.toPlace?.name ?? "Next trip") : trip.title)
                    .font(.display(28)).foregroundStyle(Theme.ink)
            }

            if let plan = trip.plan { RouteLine(stops: stops(plan), accent: mood.accent).padding(.horizontal, 4) }

            Group {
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
                        // Skip the train Chud picked and plan around the one after it.
                        PillButton(title: "later train", systemImage: "forward.fill", prominent: false) {
                            act("next-train")
                        }
                    }
                }
            }
        }
        .padding(.vertical, 18)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity)
        .confirmationDialog("Heading out the door now?", isPresented: $confirmLeaving, titleVisibility: .visible) {
            Button("Yes, I'm leaving") { act("leaving") }
            Button("Not yet", role: .cancel) {}
        } message: {
            Text("Chud stops the leave alert for this trip and helps you with your transfer instead.")
        }
        .scribbleBox(.rounded(36))
    }

    private var progress: Double {
        // The ring fills over the last 20 minutes.
        1 - min(1, max(0, Double(remaining) / 1200))
    }

    private var subtitle: String {
        let desk = trip.plan.map { "At your desk \(TripText.timeWithAmPm($0.arriveAt))" } ?? ""
        let late = trip.plan?.feasible == false ? " · running late" : ""
        return desk + late
    }

    private func stops(_ plan: TripPlan) -> [RouteLine.Stop] {
        var s = [RouteLine.Stop(title: trip.fromPlace?.name ?? "Home", time: TripText.time(plan.leaveAt))]
        if plan.walkOnly {
            s.append(.init(title: "Walk", time: nil, line: nil))
        }
        for leg in plan.legs {
            s.append(.init(title: "\(leg.originName ?? "") → \(leg.destName ?? "")", time: TripText.time(leg.depart),
                           line: leg.line ?? leg.routeId))
        }
        s.append(.init(title: trip.toPlace?.name ?? "Destination", time: TripText.time(plan.arriveAt)))
        return s
    }

    @State private var confirmLeaving = false

    private func act(_ action: String) {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        Task {
            try? await APIClient.shared.tripAction(trip.id, action)
            if action == "leaving" { WalkTracker.shared.markLeftHome() }
            await state.refreshTrips()
        }
    }
}

// MARK: - Metric cards

private struct MetricGrid: View {
    var trip: Trip
    var board: Board?
    var mood: Theme.Mood

    var body: some View {
        let cols = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
        LazyVGrid(columns: cols, spacing: 12) {
            if let leg = trip.plan?.legs.first {
                GlowCard(colors: [LineBullet.color(leg.line ?? leg.routeId).opacity(0.8), Theme.violet.opacity(0.4)],
                         height: 128) {
                    VStack(alignment: .leading, spacing: 8) {
                        Caption("Your train")
                        HStack(spacing: 8) {
                            LineBullet(line: leg.line ?? leg.routeId, size: 30)
                            Text(TripText.time(leg.depart)).font(.display(34)).foregroundStyle(Theme.ink)
                        }
                        Text("from \(leg.originName ?? "")").font(.app(12)).foregroundStyle(Theme.ink.opacity(0.7))
                    }
                }
            } else {
                GlowCard(colors: [Theme.mint.opacity(0.7), Theme.blue.opacity(0.4)], height: 128) {
                    VStack(alignment: .leading, spacing: 8) {
                        Caption("Walking")
                        Image(systemName: "figure.walk").font(.app(30, .semibold)).foregroundStyle(Theme.ink)
                        Text("No train needed").font(.app(12)).foregroundStyle(Theme.ink.opacity(0.7))
                    }
                }
            }
            GlowCard(colors: [Theme.pink.opacity(0.75), Theme.peach.opacity(0.4)], height: 128) {
                HStack {
                    VStack(alignment: .leading, spacing: 8) {
                        Caption(trip.arrivePhrase)
                        Text(trip.plan.map { TripText.time($0.arriveAt) } ?? "–")
                            .font(.display(34)).foregroundStyle(Theme.ink)
                        Text("need \(TripText.time(trip.arriveBy))").font(.app(12)).foregroundStyle(Theme.ink.opacity(0.7))
                    }
                    Spacer(minLength: 0)
                }
            }
            if let plan = trip.plan, plan.legs.count > 1 {
                GlowCard(colors: [Theme.blue.opacity(0.85), Theme.violet.opacity(0.4)], height: 118) {
                    VStack(alignment: .leading, spacing: 8) {
                        Caption("Transfer")
                        HStack(spacing: 6) {
                            ForEach(plan.legs.dropFirst(), id: \.tripId) { LineBullet(line: $0.line ?? $0.routeId, size: 26) }
                            Text(TripText.time(plan.legs[1].depart)).font(.display(28)).foregroundStyle(Theme.ink)
                        }
                        Text("at \(plan.legs[1].originName ?? "")").font(.app(12)).foregroundStyle(Theme.ink.opacity(0.7))
                            .lineLimit(1)
                    }
                }
            }
            let alerts = board?.alerts ?? []
            GlowCard(colors: [alerts.isEmpty ? Theme.lime.opacity(0.55) : Theme.peach.opacity(0.85),
                              Theme.ink], height: 118) {
                VStack(alignment: .leading, spacing: 8) {
                    Caption("Service")
                    Text(alerts.isEmpty ? "Good" : "\(alerts.count) alert\(alerts.count == 1 ? "" : "s")")
                        .font(.display(28)).foregroundStyle(Theme.ink)
                    Text(alerts.first?.header ?? "No changes on your lines").font(.app(12))
                        .foregroundStyle(Theme.ink.opacity(0.7)).lineLimit(2)
                }
            }
        }
    }
}

// MARK: - Live options

private struct LiveOptions: View {
    var board: Board
    var now: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center) {
                Caption("Right now to \(board.place?.name ?? "your next stop")")
                Spacer()
                if let place = board.place { DirectionsButton(place: place) }
            }
            VStack(spacing: 0) {
                ForEach(board.options.prefix(4)) { o in
                    let left = o.leaveAt - now
                    HStack(spacing: 10) {
                        HStack(spacing: 3) {
                            if o.walkOnly {
                                Image(systemName: "figure.walk").frame(width: 24, height: 24).foregroundStyle(Theme.ink)
                            }
                            ForEach(Array(o.legs.enumerated()), id: \.offset) { _, leg in LineBullet(line: leg.line, size: 24) }
                        }
                        .frame(width: 60, alignment: .leading)
                        Text("arrive \(TripText.time(o.arriveAt))").font(.app(14)).foregroundStyle(Theme.ink.opacity(0.75))
                        Spacer()
                        Text(left > 0 ? "leave in \(TripText.countdown(left))" : "go now")
                            .font(.app(15, .semibold).monospacedDigit())
                            .foregroundStyle(left > 120 ? Theme.ink : (left > 0 ? Theme.peach : Theme.greenDark))
                    }
                    .padding(.vertical, 12)
                    .overlay(alignment: .bottom) { Rectangle().fill(Theme.ink.opacity(0.08)).frame(height: 1) }
                }
            }
            .padding(.horizontal, 16)
            .scribbleBox(.rounded(26))
        }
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
