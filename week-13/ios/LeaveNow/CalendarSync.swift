import EventKit
import Foundation

/// Reads every calendar on the iPhone (Google, iCloud, Outlook accounts added in Settings) and sends
/// upcoming events that could need a trip to the server.
///
/// When it runs:
///  - every time the app opens (awaited before the trip list refreshes, so changes show at once)
///  - instantly while the app is open, when the calendar changes (EKEventStoreChanged)
///  - when the server wakes the app with a quiet push (every ~20 min, and before a trip)
final class CalendarSync {
    static let shared = CalendarSync()
    private var store = EKEventStore()
    private var observer: NSObjectProtocol?
    private var debounce: Task<Void, Never>?
    private var running = false

    /// Local switch, kept for older installs. The server's calendar_source is the source of truth.
    var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: "useDeviceCalendars") }
        set { UserDefaults.standard.set(newValue, forKey: "useDeviceCalendars") }
    }

    var authorized: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }

    func requestAccess() async -> Bool {
        let ok = (try? await store.requestFullAccessToEvents()) ?? false
        if ok { store = EKEventStore(); observer = nil }  // a store made before access was granted can return nothing
        return ok
    }

    @MainActor private var shouldSync: Bool {
        guard authorized else { return false }
        if let src = AppState.shared.settings?.calendarSource { return src == "device" }
        return enabled
    }

    /// Fire-and-forget version (calendar changed while open, etc.). Refreshes the trip list afterwards.
    func syncIfEnabled() {
        Task { @MainActor in
            if await self.sync() { await AppState.shared.afterCalendarSync() }
        }
    }

    /// Uploads upcoming events. Returns true if anything was sent.
    @MainActor @discardableResult
    func sync() async -> Bool {
        guard shouldSync, !running, !Demo.on else { return false }
        running = true
        defer { running = false }
        observe()
        store.refreshSourcesIfNecessary()  // ask Google/iCloud/Outlook accounts on the phone for fresh data
        let start = Date().addingTimeInterval(-6 * 3600)
        let end = Date().addingTimeInterval(36 * 3600)
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        let keywords = AppState.shared.places.flatMap(\.keywords).map { $0.lowercased() }.filter { !$0.isEmpty }
        let events = store.events(matching: predicate)
            .filter { !$0.isAllDay && $0.status != .canceled && !Self.declined($0) }
            .map { e in
                CalendarEventUpload(
                    uid: e.calendarItemExternalIdentifier ?? e.eventIdentifier ?? UUID().uuidString,
                    title: e.title ?? "",
                    location: e.location ?? "",
                    start: Int(e.startDate.timeIntervalSince1970),
                    end: Int(e.endDate.timeIntervalSince1970))
            }
            // Only what could need a trip: events with a location, or whose title names a saved place.
            .filter { e in !e.location.isEmpty || keywords.contains(where: { e.title.lowercased().contains($0) }) }
        do {
            try await APIClient.shared.uploadEvents(events)
            return true
        } catch {
            print("Calendar upload failed: \(error)")
            return false
        }
    }

    private static func declined(_ e: EKEvent) -> Bool {
        e.attendees?.contains(where: { $0.isCurrentUser && $0.participantStatus == .declined }) ?? false
    }

    private func observe() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            // Calendar edits arrive in bursts; wait a beat, then sync once.
            self?.debounce?.cancel()
            self?.debounce = Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.5))
                guard !Task.isCancelled else { return }
                self?.syncIfEnabled()
            }
        }
    }
}
