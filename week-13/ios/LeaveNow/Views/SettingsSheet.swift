import SwiftUI

struct SettingsSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var paceMin: Double = 7
    @State private var earlyMin: Double = 1
    @State private var learnWalks = WalkTracker.shared.enabled
    @State private var confirmDelete = false
    @State private var deleteError: String?
    @State private var deleting = false
    @State private var loaded = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    BlueberrySketch(animated: false).frame(width: 64, height: 68)
                    calendarCard
                    riskCard
                    paceCard
                    earlyCard
                    section("Alerts") {
                        Picker("Heads-up before leaving", selection: Binding(
                            get: { state.settings?.headsUpS ?? 0 },
                            set: { v in Task { await state.update(["heads_up_s": v]) } })) {
                            Text("Off").tag(0)
                            Text("2 min").tag(120)
                            Text("3 min").tag(180)
                            Text("5 min").tag(300)
                        }
                        .tint(Theme.ink)
                        Toggle("Learn my walking times", isOn: $learnWalks)
                            .onChange(of: learnWalks) { _, v in WalkTracker.shared.enabled = v }
                        Text("Notices when you leave home and reach the station, so the timing gets more exact. Needs location “Always”.")
                            .font(.app(12)).foregroundStyle(Theme.ink.opacity(0.55))
                    }
                    section("Account") {
                        Button("Sign out") { state.signOut(); dismiss() }.foregroundStyle(Theme.ink)
                        Button("Delete account", role: .destructive) { confirmDelete = true }
                            .disabled(deleting)
                        if deleting { ProgressView().tint(Theme.ink) }
                    }
                    section("About") {
                        Link("Privacy Policy", destination: Self.siteURL.appendingPathComponent("privacy"))
                            .foregroundStyle(Theme.ink)
                        Link("Help & Support", destination: Self.siteURL)
                            .foregroundStyle(Theme.ink)
                        Text("Subway data courtesy of the MTA. Chud is not affiliated with the MTA.")
                            .font(.app(12)).foregroundStyle(Theme.ink.opacity(0.55))
                    }
                }
                .padding(20)
            }
            .background(GraphPaper())
            .navigationTitle("Settings")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .confirmationDialog("Delete your account and all trips?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete account", role: .destructive) {
                    Task {
                        deleting = true
                        defer { deleting = false }
                        do {
                            try await APIClient.shared.deleteAccount()
                            state.signOut()
                            dismiss()
                        } catch {
                            deleteError = "Couldn't delete your account. Check your connection and try again."
                        }
                    }
                }
            } message: {
                Text("This permanently removes your places, trips, walking times and calendar connection.")
            }
            .alert("Account not deleted", isPresented: Binding(get: { deleteError != nil },
                                                               set: { if !$0 { deleteError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(deleteError ?? "")
            }
        }
        .preferredColorScheme(.light)
        .onAppear(perform: load)
        .onDisappear(perform: savePace)
    }

    // MARK: Cards

    private var calendarCard: some View {
        let src = state.settings?.calendarSource ?? ""
        return GlowCard(colors: [src.isEmpty ? Theme.violet.opacity(0.7) : Theme.lime.opacity(0.55), Theme.blue.opacity(0.4)]) {
            VStack(alignment: .leading, spacing: 12) {
                Caption("Calendar")
                Text(src == "google" ? "Google Calendar" : src == "device" ? "Your calendars" : src == "ical" ? "Calendar link" : "Not connected")
                    .font(.display(32)).foregroundStyle(Theme.ink)
                if src == "google", let e = state.settings?.googleEmail, !e.isEmpty {
                    Text(e).font(.app(13)).foregroundStyle(Theme.ink.opacity(0.7))
                }
                if let s = state.settings, s.calendarSyncedAt > 0, !src.isEmpty {
                    Text(s.calendarError.isEmpty ? "synced \(s.calendarSyncedAt.date.formatted(.relative(presentation: .named)))" + eventsNote(s)
                                                 : s.calendarError)
                        .font(.app(12)).foregroundStyle(s.calendarError.isEmpty ? Theme.ink.opacity(0.6) : Theme.peach)
                }
                HStack(spacing: 10) {
                    if src == "google" {
                        PillButton(title: "Disconnect", systemImage: "xmark") { Task { await state.disconnectGoogle() } }
                    } else if state.settings?.googleAvailable == true {
                        PillButton(title: "Google", systemImage: "plus") { Task { await state.connectGoogle() } }
                    }
                    if src != "device" {
                        PillButton(title: "Google / iPhone", systemImage: "plus", prominent: false) {
                            Task { _ = await state.useDeviceCalendars() }
                        }
                    }
                }
                .padding(.top, 4)
                Text("only events with a location (an address or place name) become trips.")
                    .font(.app(12)).foregroundStyle(Theme.ink.opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)
                if src != "google" {
                    Text("use google calendar? add your google account in iphone settings > apps > calendar > calendar accounts. it shows up here on its own.")
                        .font(.app(12)).foregroundStyle(Theme.ink.opacity(0.6))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// What the last sync found, so an empty home screen isn't a mystery.
    private func eventsNote(_ s: UserSettings) -> String {
        guard s.calendarSource == "device", let n = s.calendarEvents else { return "" }
        return n == 0 ? ". no events with an address in the next day and a half. events need a location to become trips."
                      : " · \(n) event\(n == 1 ? "" : "s") with an address"
    }

    private var riskCard: some View {
        let risk = state.settings?.riskLevel ?? "normal"
        return VStack(alignment: .leading, spacing: 10) {
            Caption("How close to cut it")
            Group {
                HStack(spacing: 8) {
                    ForEach([("safe", "Safe", "Red lights"), ("normal", "Normal", "Usual"), ("tight", "Tight", "Green lights")],
                            id: \.0) { key, title, sub in
                        Button {
                            Task { await state.update(["risk_level": key]) }
                        } label: {
                            VStack(spacing: 3) {
                                Text(title).font(.app(16, .semibold))
                                Text(sub).font(.app(11)).opacity(0.7)
                            }
                            .foregroundStyle(Theme.ink)
                            .frame(maxWidth: .infinity, minHeight: 62)
                            .background(WobblyRect(radius: 22, seed: 8).fill(risk == key ? Theme.green.opacity(0.85) : .clear))
                        }
                        .buttonStyle(.plain)
                        .scribbleBox(.rounded(22))
                    }
                }
            }
        }
    }

    private var paceCard: some View {
        GlowCard(colors: [Theme.lime.opacity(0.45), Theme.mint.opacity(0.3)]) {
            VStack(alignment: .leading, spacing: 10) {
                Caption("Your walking pace")
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    DotMatrixText(text: clock(paceMin), dot: 7, color: Theme.lime)
                    Text("for a 7-min walk").font(.app(12)).foregroundStyle(Theme.ink.opacity(0.7))
                }
                TickRuler(value: $paceMin, range: 3.5...10, step: 0.25, accent: Theme.lime)
            }
        }
    }

    private var earlyCard: some View {
        GlowCard(colors: [Theme.pink.opacity(0.5), Theme.violet.opacity(0.3)]) {
            VStack(alignment: .leading, spacing: 10) {
                Caption("Arrive early by")
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    DotMatrixText(text: clock(earlyMin), dot: 7, color: Theme.pink)
                    Text("before each event").font(.app(12)).foregroundStyle(Theme.ink.opacity(0.7))
                }
                TickRuler(value: $earlyMin, range: 0...15, step: 0.5, accent: Theme.pink)
                    .onChange(of: earlyMin) { _, v in
                        guard loaded else { return }
                        Task { await state.update(["early_buffer_s": Int(v * 60)]) }
                    }
            }
        }
    }

    /// The public site (support page and privacy policy) lives on the same server as the API.
    static let siteURL = URL(string: APIClient.defaultServerURL) ?? URL(string: "https://35-227-111-20.sslip.io")!

    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Caption(title)
            VStack(alignment: .leading, spacing: 14) { content() }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .scribbleBox(.rounded(26))
        }
    }

    private func clock(_ m: Double) -> String {
        let s = Int((m * 60).rounded())
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    private func load() {
        guard let s = state.settings else { return }
        paceMin = ((1.35 * 7 / max(s.walkSpeedMS, 0.5)) * 4).rounded() / 4
        earlyMin = Double(s.earlyBufferS) / 60
        DispatchQueue.main.async { loaded = true }
    }

    private func savePace() {
        let speed = 1.35 * 7 / paceMin
        if abs(speed - (state.settings?.walkSpeedMS ?? 0)) > 0.01 {
            Task { await state.update(["walk_speed_m_s": speed]) }
        }
    }
}
