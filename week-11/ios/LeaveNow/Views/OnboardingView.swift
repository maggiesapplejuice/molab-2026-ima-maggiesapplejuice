import AuthenticationServices
import MapKit
import SwiftUI
import UserNotifications

/// First launch: sign in → home → calendar → walking pace → notifications. One idea per screen.
struct OnboardingView: View {
    @EnvironmentObject var state: AppState
    enum Step: Int, CaseIterable { case welcome, home, calendar, pace, notify }
    @State private var step: Step = .welcome

    var body: some View {
        ZStack {
            GlowBackground(mood: mood, intensity: 0.9, tornEdge: step == .welcome)
            VStack(spacing: 0) {
                if step != .welcome { header }
                Group {
                    switch step {
                    case .welcome: WelcomeStep { next() }
                    case .home: HomeStep { next() }
                    case .calendar: CalendarStep { next() }
                    case .pace: PaceStep { next() }
                    case .notify: NotifyStep { finish() }
                    }
                }
                .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                        removal: .move(edge: .leading).combined(with: .opacity)))
            }
            .padding(.horizontal, 22)
        }
        .preferredColorScheme(.light)
        .onAppear { if state.signedIn { step = .home } }
        .onChange(of: state.signedIn) { _, signed in if signed && step == .welcome { next() } }
    }

    private var mood: Theme.Mood {
        switch step {
        case .welcome: return .calm
        case .home: return .idle
        case .calendar: return .soon
        case .pace: return .go
        case .notify: return .calm
        }
    }

    private var header: some View {
        HStack {
            Button {
                withAnimation(.snappy) { step = Step(rawValue: step.rawValue - 1) ?? .home }
            } label: {
                Image(systemName: "arrow.left").font(.app(16, .semibold)).foregroundStyle(Theme.ink)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .scribbleBox(.circle)
            .opacity(step == .home ? 0 : 1)
            Spacer()
            HStack(spacing: 6) {
                ForEach(1..<Step.allCases.count, id: \.self) { i in
                    Capsule().fill(i <= step.rawValue ? Theme.ink : Theme.ink.opacity(0.2))
                        .frame(width: i == step.rawValue ? 22 : 6, height: 6)
                }
            }
            Spacer()
            Color.clear.frame(width: 44, height: 44)
        }
        .padding(.top, 8)
    }

    private func next() {
        withAnimation(.snappy) { step = Step(rawValue: step.rawValue + 1) ?? .notify }
    }

    private func finish() {
        Task {
            await state.update(["onboarded": true])
            await state.refreshAll()
        }
    }
}

// MARK: - Shared layout

private struct StepLayout<Hero: View, Actions: View>: View {
    var title: String
    var subtitle: String
    @ViewBuilder var hero: Hero
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Headline(title, size: 52)
                .padding(.top, 28)
            Text(subtitle)
                .font(.app(16))
                .foregroundStyle(Theme.ink.opacity(0.7))
                .padding(.top, 12)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 16)
            hero.frame(maxWidth: .infinity)
            Spacer(minLength: 16)
            actions
                .frame(maxWidth: .infinity)
                .padding(.bottom, 12)
        }
    }
}

// MARK: - 1. Welcome

private struct WelcomeStep: View {
    @EnvironmentObject var state: AppState
    var onDone: () -> Void
    @State private var showCode = false
    @State private var code = ""
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer()
            HStack(spacing: 6) {
                LineBullet(line: "L", size: 34)
                LineBullet(line: "5", size: 34)
            }
            Text("welcome to")
                .font(.marker(28))
                .foregroundStyle(Theme.ink)
                .rotationEffect(.degrees(-3), anchor: .leading)
                .padding(.top, 10)
            Headline("chudnation", size: 76)
            Text("population: you.")
                .font(.marker(26))
                .foregroundStyle(Theme.ink)
                .rotationEffect(.degrees(-2), anchor: .leading)
                .padding(.top, 4)
            Text("We read your calendar, stalk the MTA so you don't have to, and yell at you the exact second you need to leave. Maximum couch. Zero platform.")
                .font(.app(16))
                .foregroundStyle(Theme.ink.opacity(0.72))
                .padding(.top, 16)
            Spacer()
            VStack(spacing: 12) {
                SignInWithAppleButton(.continue) { req in
                    req.requestedScopes = [.fullName]
                } onCompletion: { result in
                    Task { await handle(result) }
                }
                .signInWithAppleButtonStyle(.black)
                .frame(height: 56)
                .clipShape(Capsule())

                Button("I have a sign-in code") { code = ""; showCode = true }
                    .font(.app(15, .medium))
                    .foregroundStyle(Theme.ink.opacity(0.8))
                    .padding(.vertical, 6)

                #if DEBUG && targetEnvironment(simulator)
                Button("Developer sign-in") { Task { await dev() } }
                    .font(.app(13)).foregroundStyle(Theme.ink.opacity(0.5))
                #endif

                if let error {
                    Text(error).font(.app(13)).foregroundStyle(Theme.peach).multilineTextAlignment(.center)
                }
            }
            .disabled(busy)
            .padding(.bottom, 64)  // room for the torn paper edge
        }
        .alert("Sign-in code", isPresented: $showCode) {
            TextField("ABCD-EFGH", text: $code).textInputAutocapitalization(.characters).autocorrectionDisabled()
            Button("Sign in") { Task { await codeLogin() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Enter the one-time code you were given.")
        }
    }

    private func handle(_ result: Result<ASAuthorization, Error>) async {
        switch result {
        case .success(let auth):
            guard let cred = auth.credential as? ASAuthorizationAppleIDCredential,
                  let data = cred.identityToken, let token = String(data: data, encoding: .utf8) else {
                error = "Apple didn't return a sign-in token."
                return
            }
            let name = [cred.fullName?.givenName, cred.fullName?.familyName].compactMap { $0 }.joined(separator: " ")
            await run { try await APIClient.shared.signInWithApple(identityToken: token, name: name) }
        case .failure(let err):
            let code = (err as NSError).code
            if (err as? ASAuthorizationError)?.code != .canceled {
                error = "Sign in with Apple didn't work (code \(code)). Try again, or use a sign-in code."
            }
        }
    }

    private func codeLogin() async { await run { try await APIClient.shared.signInWithCode(code) } }
    private func dev() async { await run { try await APIClient.shared.signInDev(name: "me") } }

    private func run(_ work: () async throws -> Void) async {
        busy = true
        defer { busy = false }
        do {
            try await work()
            error = nil
            state.didSignIn()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: - 2. Home

private struct HomeStep: View {
    @EnvironmentObject var state: AppState
    var onDone: () -> Void
    @StateObject private var search = AddressSearch()
    @FocusState private var typing: Bool
    @State private var picked: Geo.Hit?
    @State private var working = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !typing {
                Headline("where do\nyou rot?", size: 52)
                    .padding(.top, 28)
                    .transition(.opacity)
                Text("Your front door is where the countdown starts. Only you see this. We're not weird about it.")
                    .font(.app(16)).foregroundStyle(Theme.ink.opacity(0.7)).padding(.top, 12)
            }
            Spacer(minLength: 16)

            // Search field + suggestions. While typing, the suggestions take the screen so nothing jumps under your finger.
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.dim)
                TextField("", text: $search.query, prompt: Text("Search your address").foregroundStyle(Theme.dim))
                    .font(.app(18))
                    .foregroundStyle(Theme.ink)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .focused($typing)
                    .onSubmit { Task { await useTyped() } }
                if !search.query.isEmpty {
                    Button { search.query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.dim)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 18).frame(height: 54)
            .scribbleBox(.capsule)

            if typing && !search.results.isEmpty {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(search.results, id: \.self) { r in
                            Button { Task { await choose(r) } } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(r.title).font(.app(16, .semibold)).foregroundStyle(Theme.ink)
                                    if !r.subtitle.isEmpty {
                                        Text(r.subtitle).font(.app(13)).foregroundStyle(Theme.dim)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 18).padding(.vertical, 12)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .scribbleBox(.rounded(20))
                        }
                    }
                    .padding(.top, 10)
                }
                .scrollDismissesKeyboard(.never)
            } else if !typing {
                VStack(spacing: 12) {
                    if let picked {
                        Map(initialPosition: .camera(.init(centerCoordinate: .init(latitude: picked.lat,
                                                                                  longitude: picked.lng),
                                                           distance: 900))) {
                            Annotation("Home", coordinate: .init(latitude: picked.lat, longitude: picked.lng)) {
                                Circle().fill(Theme.lime).frame(width: 18, height: 18)
                                    .shadow(color: Theme.lime, radius: 10)
                            }
                        }
                        .mapStyle(.standard(elevation: .flat, pointsOfInterest: .excludingAll))
                        .frame(height: 190)
                        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                        .allowsHitTesting(false)
                        .id(picked)
                        Label("Home set", systemImage: "checkmark.circle.fill")
                            .font(.app(15, .medium)).foregroundStyle(Theme.greenDark)
                    }
                    Button { Task { await useLocation() } } label: {
                        Label("Use where I am now", systemImage: "location.fill")
                            .font(.app(15, .medium)).foregroundStyle(Theme.ink)
                    }
                    .padding(.top, 4)
                }
                .padding(.top, 14)
                .frame(maxWidth: .infinity)
            }

            if working {
                ProgressView().tint(Theme.ink).frame(maxWidth: .infinity).padding(.top, 12)
            }
            if let problem {
                Text(problem).font(.app(13)).foregroundStyle(Theme.peach).padding(.top, 10)
            }

            Spacer(minLength: 16)
            PillButton(title: "home sweet home", systemImage: "arrow.right") { Task { await confirm() } }
                .opacity(picked == nil && search.query.isEmpty ? 0.35 : 1)
                .disabled(working || (picked == nil && search.query.isEmpty))
                .frame(maxWidth: .infinity)
                .padding(.bottom, 12)
        }
        .animation(.snappy, value: typing)
        .onAppear {
            if picked == nil, let h = state.home, let lat = h.lat, let lng = h.lng {
                picked = Geo.Hit(name: "Home", address: h.address, lat: lat, lng: lng)
                search.query = h.address
            }
        }
    }

    /// A suggestion was tapped: pin it, with fallbacks if Apple Maps can't resolve that exact suggestion.
    private func choose(_ r: MKLocalSearchCompletion) async {
        working = true
        problem = nil
        defer { working = false }
        var hit = await Geo.resolve(r)
        if hit == nil {
            hit = await Geo.lookUp([r.title, r.subtitle].filter { !$0.isEmpty }.joined(separator: ", "), near: nil)
        }
        if let hit {
            let address = [r.title, r.subtitle].filter { !$0.isEmpty }.joined(separator: ", ")
                .replacingOccurrences(of: ", United States", with: "")
            picked = Geo.Hit(name: "Home", address: address, lat: hit.lat, lng: hit.lng)
            search.query = address
            typing = false
        } else {
            problem = "Couldn't find that one on the map. Try adding the zip code."
        }
    }

    /// Pressed return (or "This is home") with typed text but no suggestion chosen.
    private func useTyped() async {
        let text = search.query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, text != picked?.address else { typing = false; return }
        if let first = search.results.first {
            await choose(first)
            return
        }
        working = true
        defer { working = false }
        if let hit = await Geo.lookUp(text, near: nil) {
            picked = Geo.Hit(name: "Home", address: hit.address, lat: hit.lat, lng: hit.lng)
            search.query = hit.address
            typing = false
        } else {
            problem = "Couldn't find that address. Try adding the zip code."
        }
    }

    private func confirm() async {
        if !search.query.isEmpty && search.query != picked?.address { await useTyped() }
        guard let p = picked else { return }
        working = true
        defer { working = false }
        await state.saveHome(lat: p.lat, lng: p.lng, address: p.address)
        if state.home?.lat != nil {
            onDone()
        } else {
            problem = state.errorMessage ?? "Couldn't save your home. Check your connection and try again."
        }
    }

    private func useLocation() async {
        working = true
        problem = nil
        defer { working = false }
        guard let loc = await CurrentLocation.shared.get() else {
            problem = "Location is off for Chud. Search your address instead."
            return
        }
        let address = await CurrentLocation.address(for: loc)
        picked = Geo.Hit(name: "Home", address: address, lat: loc.coordinate.latitude, lng: loc.coordinate.longitude)
        search.query = address
    }
}

// MARK: - 3. Calendar

private struct CalendarStep: View {
    @EnvironmentObject var state: AppState
    var onDone: () -> Void
    @State private var busy = false

    var body: some View {
        StepLayout(title: "show us\nyour\ncalendar.",
                   subtitle: "Every event with an address becomes a trip. Shifts, class, the club meeting you swore you'd go to. Zero typing.") {
            VStack(spacing: 12) {
                if state.settings?.calendarSource == "google" {
                    connected("Google Calendar", state.settings?.googleEmail ?? "")
                } else if state.settings?.calendarSource == "device" {
                    connected("iPhone Calendar", "All calendars on this iPhone")
                }
            }
        } actions: {
            VStack(spacing: 12) {
                if state.settings?.calendarSource == "google" || state.settings?.calendarSource == "device" {
                    PillButton(title: "Continue", systemImage: "arrow.right") { onDone() }
                } else {
                    if state.settings?.googleAvailable == true {
                        option("Google Calendar", "Sign in with Google", "g.circle.fill", Theme.blue) {
                            await state.connectGoogle()
                            if state.settings?.calendarSource == "google" { onDone() }
                        }
                    }
                    option("iPhone Calendar", "Google, iCloud or Outlook added to this iPhone", "calendar", Theme.pink) {
                        if await state.useDeviceCalendars() { onDone() }
                    }
                    Button("skip (live dangerously)") { onDone() }
                        .font(.app(15, .medium)).foregroundStyle(Theme.ink.opacity(0.7))
                        .padding(.top, 4)
                }
            }
            .disabled(busy || state.connectingGoogle)
        }
    }

    private func connected(_ title: String, _ detail: String) -> some View {
        GlowCard(colors: [Theme.lime.opacity(0.7), Theme.mint.opacity(0.5)]) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Caption("connected, nice")
                    Text(title).font(.display(30)).foregroundStyle(Theme.ink)
                    Text(detail).font(.app(13)).foregroundStyle(Theme.ink.opacity(0.7))
                }
                Spacer()
                Image(systemName: "checkmark.circle.fill").font(.system(size: 34)).foregroundStyle(Theme.greenDark)
            }
        }
    }

    private func option(_ title: String, _ detail: String, _ icon: String, _ color: Color,
                        _ action: @escaping () async -> Void) -> some View {
        Button {
            Task {
                busy = true
                await action()
                busy = false
            }
        } label: {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.app(22, .semibold)).foregroundStyle(Theme.ink)
                    .frame(width: 48, height: 48).background(Circle().fill(color.opacity(0.85)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.app(17, .semibold)).foregroundStyle(Theme.ink)
                    Text(detail).font(.app(13)).foregroundStyle(Theme.ink.opacity(0.65)).lineLimit(2)
                }
                Spacer()
                Image(systemName: "plus").font(.system(size: 15, weight: .heavy)).foregroundStyle(Theme.ink)
                    .frame(width: 36, height: 36).scribbleBox(.circle, fill: Theme.yellow, seed: 7)
            }
            .padding(12)
        }
        .buttonStyle(.plain)
        .scribbleBox(.rounded(30))
    }
}

// MARK: - 4. Walking pace

private struct PaceStep: View {
    @EnvironmentObject var state: AppState
    var onDone: () -> Void
    /// Minutes it takes you to walk what Google Maps calls "7 minutes".
    @State private var minutes: Double = 7

    var body: some View {
        StepLayout(title: "how fast\nyou walkin?",
                   subtitle: "When Maps says 7 minutes, how long does it actually take you? Be honest. Chud finds out anyway.") {
            VStack(spacing: 18) {
                DotMatrixText(text: clock(minutes), dot: 11, color: Theme.lime)
                Text(label).font(.app(15, .medium)).foregroundStyle(Theme.ink.opacity(0.8))
                TickRuler(value: $minutes, range: 3.5...10, step: 0.25, accent: Theme.lime)
                    .padding(.horizontal, -22)
            }
        } actions: {
            PillButton(title: "that's me", systemImage: "arrow.right") {
                // Maps assumes about 1.35 m/s for its "7 minutes".
                let speed = 1.35 * 7 / minutes
                Task {
                    await state.update(["walk_speed_m_s": speed])
                    onDone()
                }
            }
        }
        .onAppear {
            if let s = state.settings?.walkSpeedMS, s > 0 { minutes = ((1.35 * 7 / s) * 4).rounded() / 4 }
        }
    }

    private var label: String {
        switch minutes {
        case ..<5: return "certified new yorker"
        case ..<6.25: return "late again, huh"
        case ..<7.75: return "normal human"
        default: return "tourist pace"
        }
    }

    private func clock(_ m: Double) -> String {
        let s = Int((m * 60).rounded())
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

// MARK: - 5. Notifications

private struct NotifyStep: View {
    var onDone: () -> Void
    @State private var asked = false

    var body: some View {
        StepLayout(title: "we'll yell\nwhen it's\ntime.",
                   subtitle: "One alert at the exact second to leave. It even gets through Focus mode. No excuses.") {
            ZStack {
                TickRing(progress: 0.82, color: Theme.lilac).frame(width: 230, height: 230)
                VStack(spacing: 8) {
                    DotMatrixText(text: "0:00", dot: 9)
                    Caption("Leave now")
                }
            }
        } actions: {
            PillButton(title: asked ? "let's go" : "yell at me", systemImage: asked ? "checkmark" : "bell.fill") {
                if asked { onDone(); return }
                UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { ok, _ in
                    DispatchQueue.main.async {
                        if ok { UIApplication.shared.registerForRemoteNotifications() }
                        asked = true
                        onDone()
                    }
                }
            }
        }
    }
}

/// Apple Maps address autocomplete.
final class AddressSearch: NSObject, ObservableObject, MKLocalSearchCompleterDelegate {
    @Published var query = "" { didSet { query.isEmpty ? (results = []) : (completer.queryFragment = query) } }
    @Published var results: [MKLocalSearchCompletion] = []
    private let completer = MKLocalSearchCompleter()

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.address, .pointOfInterest]
        completer.region = Geo.nyc
    }

    func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        results = Array(completer.results.prefix(4))
    }
}
