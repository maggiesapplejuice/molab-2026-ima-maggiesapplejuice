import EventKit
import Foundation

/// Optional: read every calendar on the iPhone (Google, iCloud, Outlook) instead of using the iCal link.
/// Only events with a location are sent to the server.
final class CalendarSync {
    static let shared = CalendarSync()
    private let store = EKEventStore()
    private var observing = false

    var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: "useDeviceCalendars") }
        set { UserDefaults.standard.set(newValue, forKey: "useDeviceCalendars") }
    }

    func requestAccess() async -> Bool {
        (try? await store.requestFullAccessToEvents()) ?? false
    }

    func syncIfEnabled() {
        guard enabled, EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return }
        if !observing {
            observing = true
            NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { _ in
                self.syncIfEnabled()
            }
        }
        let start = Date().addingTimeInterval(-6 * 3600)
        let end = Date().addingTimeInterval(36 * 3600)
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        let events = store.events(matching: predicate)
            .filter { !$0.isAllDay && $0.status != .canceled }
            .map { e in
                CalendarEventUpload(
                    uid: e.calendarItemExternalIdentifier ?? e.eventIdentifier ?? UUID().uuidString,
                    title: e.title ?? "",
                    location: e.location ?? "",
                    start: Int(e.startDate.timeIntervalSince1970),
                    end: Int(e.endDate.timeIntervalSince1970))
            }
        Task { @MainActor in
            // Only send what could need a trip: events with a location, or whose title names a saved place.
            let keywords = AppState.shared.places.flatMap(\.keywords).map { $0.lowercased() }.filter { !$0.isEmpty }
            let relevant = events.filter { e in
                !e.location.isEmpty || keywords.contains(where: { e.title.lowercased().contains($0) })
            }
            try? await APIClient.shared.uploadEvents(relevant)
        }
    }
}
