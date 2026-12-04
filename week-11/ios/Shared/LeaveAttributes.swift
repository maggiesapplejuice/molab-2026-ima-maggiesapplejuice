import ActivityKit
import Foundation

/// The Lock Screen / Dynamic Island countdown. Field names match the server's push payload.
struct LeaveAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// Unix seconds.
        var leaveAt: Int
        var departAt: Int
        var arriveAt: Int
        var summary: String
        var lines: [String]
        /// countdown | go | late | done
        var status: String

        var leaveDate: Date { Date(timeIntervalSince1970: TimeInterval(leaveAt)) }
        var departDate: Date { Date(timeIntervalSince1970: TimeInterval(departAt)) }
        var arriveDate: Date { Date(timeIntervalSince1970: TimeInterval(arriveAt)) }
    }

    var tripId: Int
    var title: String
    var destination: String
    /// "in the pitch room", "at your desk"... (optional so older pushes still decode)
    var arrive: String?
}
