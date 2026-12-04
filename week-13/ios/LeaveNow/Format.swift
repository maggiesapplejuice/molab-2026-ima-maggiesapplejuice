import Foundation

/// Small text helpers shared by several screens.
enum TripText {
    static func summary(_ plan: TripPlan) -> String {
        if plan.walkOnly { return "Walk there" }
        return plan.legs.enumerated().map { i, leg in
            let line = leg.line ?? leg.routeId
            return i == 0 ? "\(line) at \(time(leg.depart))" : "then the \(line)"
        }.joined(separator: ", ")
    }

    private static let hm: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "h:mm"
        return f
    }()

    /// "9:24" (no leading zero, no AM/PM).
    static func time(_ epoch: Int) -> String { hm.string(from: epoch.date) }

    static func timeWithAmPm(_ epoch: Int) -> String {
        epoch.date.formatted(date: .omitted, time: .shortened)
    }

    static func minutes(_ seconds: Int) -> String {
        let m = seconds / 60, s = seconds % 60
        return s == 0 ? "\(m) min" : String(format: "%d:%02d", m, s)
    }

    /// "6:12" or "1:02:05"
    static func countdown(_ s: Int) -> String {
        let s = max(0, s)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }

    static func lines(_ plan: TripPlan?) -> [String] {
        guard let plan, !plan.walkOnly else { return [] }
        return plan.legs.map { $0.line ?? $0.routeId }
    }
}
