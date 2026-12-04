import SwiftUI

@main
struct LeaveNowApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var state = AppState.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(state)
                .textCase(.lowercase)  // the whole app writes in lowercase
                .onChange(of: scenePhase) { _, phase in
                    guard phase == .active, state.signedIn else { return }
                    Task {
                        await state.refreshAll()
                        // Send calendar changes first, then reload trips so they show right away.
                        if await CalendarSync.shared.sync() { await state.afterCalendarSync() }
                    }
                }
        }
    }
}

struct RootView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        ZStack {
            Theme.paper.ignoresSafeArea()
            if !state.signedIn || state.needsOnboarding {
                OnboardingView()
                    .transition(.opacity)
            } else if !state.loaded {
                ProgressView().tint(Theme.ink)
            } else {
                TodayView()
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.4), value: state.signedIn)
        .animation(.easeInOut(duration: 0.4), value: state.needsOnboarding)
        .task { if state.signedIn { await state.refreshAll() } }
        .preferredColorScheme(.light)
    }
}
