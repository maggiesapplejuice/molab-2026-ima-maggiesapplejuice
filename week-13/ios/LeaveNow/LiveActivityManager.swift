import ActivityKit
import Foundation

/// Hands the server the tokens it needs to start and update the Lock Screen countdown.
final class LiveActivityManager {
    static let shared = LiveActivityManager()
    private var started = false
    private var observed = Set<String>()

    func start() {
        guard !started else { return }
        started = true
        // Lets the server start a countdown while the app is closed (iOS 17.2+).
        Task {
            for await data in Activity<LeaveAttributes>.pushToStartTokenUpdates {
                let hex = data.map { String(format: "%02x", $0) }.joined()
                try? await APIClient.shared.registerPushToStart(hex)
            }
        }
        // Every countdown (started by push or locally) reports its own update token.
        Task {
            for activity in Activity<LeaveAttributes>.activities { observe(activity) }
            for await activity in Activity<LeaveAttributes>.activityUpdates { observe(activity) }
        }
    }

    private func observe(_ activity: Activity<LeaveAttributes>) {
        guard !observed.contains(activity.id) else { return }
        observed.insert(activity.id)
        let tripId = activity.attributes.tripId
        Task {
            for await data in activity.pushTokenUpdates {
                let hex = data.map { String(format: "%02x", $0) }.joined()
                try? await APIClient.shared.registerActivityToken(tripId: tripId, token: hex)
            }
        }
    }

    /// Starts a countdown from the app itself (used by the "Start countdown" button and the simulator).
    /// Starts the Lock Screen countdown automatically when you're within an hour of leaving
    /// (the server also starts it by push when the app is closed).
    func startIfNeeded(for trip: Trip?) {
        guard let trip, let leave = trip.leaveAt, trip.isActive, trip.status != "departed" else { return }
        let left = leave - Int(Date().timeIntervalSince1970)
        guard left < 3600, left > -300 else { return }
        startLocal(for: trip)
    }

    func startLocal(for trip: Trip) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled, let plan = trip.plan else { return }
        // Never two countdowns for the same trip.
        if Activity<LeaveAttributes>.activities.contains(where: { $0.attributes.tripId == trip.id }) { return }
        let state = LeaveAttributes.ContentState(
            leaveAt: plan.leaveAt, departAt: plan.legs.first?.depart ?? plan.leaveAt, arriveAt: plan.arriveAt,
            summary: TripText.summary(plan), lines: plan.legs.map { $0.line ?? $0.routeId },
            status: plan.isEstimate ? "estimate" : (plan.feasible ? "countdown" : "late"))
        let attrs = LeaveAttributes(tripId: trip.id, title: trip.title, destination: trip.location,
                                    arrive: trip.arrivePhrase)
        let content = ActivityContent(state: state, staleDate: trip.arriveBy.date.addingTimeInterval(600))
        do {
            // With a push token the server keeps it exact as live train times change.
            _ = try Activity.request(attributes: attrs, content: content, pushType: .token)
        } catch {
            print("Live Activity with push failed (\(error)); starting a local-only countdown")
            _ = try? Activity.request(attributes: attrs, content: content, pushType: nil)
        }
    }
}
