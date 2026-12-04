import Foundation

struct Place: Codable, Identifiable, Hashable {
    var id: Int
    var name: String
    var isHome: Bool
    var lat: Double?
    var lng: Double?
    var address: String
    var keywords: [String]
    var insideTimeS: Int
    var auto: Bool? = false
}

struct PlaceRoute: Codable, Hashable {
    var legs: [RouteLegModel]
    var accessWalkS: Int
    var egressWalkS: Int
    var estimateS: Int
    var walkOnly: Bool
    var lines: [[String]]?
}

struct PlaceInput: Codable {
    var name: String
    var isHome: Bool = false
    var lat: Double?
    var lng: Double?
    var address: String = ""
    var keywords: [String] = []
    var insideTimeS: Int = 0
}

struct RouteLegModel: Codable, Hashable {
    var originStopId: String
    var destStopId: String
    var originName: String?
    var destName: String?
    var routeIds: [String]
    var transferWalkS: Int
}

struct RouteModel: Codable, Identifiable, Hashable {
    var id: Int
    var name: String
    var fromPlaceId: Int
    var toPlaceId: Int
    var accessWalkMinS: Int
    var accessWalkMaxS: Int
    var egressWalkS: Int
    var enabled: Bool
    var legs: [RouteLegModel]
}

struct RouteInput: Codable {
    var name: String
    var fromPlaceId: Int
    var toPlaceId: Int
    var accessWalkMinS: Int
    var accessWalkMaxS: Int
    var egressWalkS: Int
    var enabled: Bool = true
    var legs: [RouteLegModel]
}

struct Station: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var lat: Double
    var lng: Double
    var routes: [String]

    /// Lines with the express variants (6X, 7X) folded in.
    var lines: [String] {
        var seen: [String] = []
        for r in routes {
            let l = (r.count > 1 && r.hasSuffix("X")) ? String(r.dropLast()) : r
            if !seen.contains(l) { seen.append(l) }
        }
        return seen
    }
}

struct UserSettings: Codable, Hashable {
    var riskLevel: String
    var entryBufferS: Int
    var earlyBufferS: Int
    var headsUpS: Int
    var walkSpeedMS: Double
    var icalUrl: String
    var timezone: String
    var calendarSyncedAt: Int
    var calendarError: String
    var calendarSource: String
    var calendarEvents: Int?
    var googleEmail: String
    var googleAvailable: Bool
    var onboarded: Bool

    enum CodingKeys: String, CodingKey {
        case riskLevel, entryBufferS, earlyBufferS, headsUpS
        case walkSpeedMS = "walkSpeedMS"
        case icalUrl, timezone, calendarSyncedAt, calendarError
        case calendarSource, calendarEvents, googleEmail, googleAvailable, onboarded
    }
}

struct Me: Codable {
    var userId: Int
    var name: String
    var settings: UserSettings
}

struct PlanLeg: Codable, Hashable {
    var tripId: String
    var routeId: String
    var originStopId: String
    var destStopId: String
    var depart: Int
    var arrive: Int
    var originName: String?
    var destName: String?
    var line: String?
}

struct TripPlan: Codable, Hashable {
    var leaveAt: Int
    var arriveAt: Int
    var legs: [PlanLeg]
    var feasible: Bool
    var walkOnly: Bool
    var routeName: String?
    var estimate: Bool?
    /// If you miss your train: the next one on that line, and the earliest you'd arrive any other way.
    var nextDepart: Int?
    var backupArriveAt: Int?

    var isEstimate: Bool { estimate == true }
}

struct Trip: Codable, Identifiable, Hashable {
    var id: Int
    var title: String
    var location: String
    var eventStart: Int
    var arriveBy: Int
    var fromPlace: Place?
    var toPlace: Place?
    var mode: String
    var status: String
    var leaveAt: Int?
    var plan: TripPlan?
    var alertedAt: Int?
    var vibe: TripVibe?
    /// "Don't miss it. Next L is 18 min later, you'd be 12 min late." Only when missing it really hurts.
    var missWarning: String?

    /// Where you'll be on arrival, written for this event ("at your desk", "in the pitch room").
    var arrivePhrase: String { vibe?.arrivePhrase ?? "at your desk" }

    var isActive: Bool { ["scheduled", "watching", "alerted", "departed"].contains(status) }
}

struct BoardLeg: Codable, Hashable {
    var line: String
    var depart: Int
    var arrive: Int
    var originName: String
    var destName: String
    var assigned: Bool
}

struct BoardOption: Codable, Hashable, Identifiable {
    var leaveAt: Int
    var arriveAt: Int
    var summary: String
    var walkOnly: Bool
    var legs: [BoardLeg]
    var id: String { "\(leaveAt)-\(arriveAt)-\(legs.map(\.line).joined())" }
}

struct ServiceAlert: Codable, Hashable, Identifiable {
    var id: String
    var routes: [String]
    var type: String
    var header: String
    var description: String
}

struct Board: Codable {
    var now: Int
    var place: Place?
    var options: [BoardOption]
    var alerts: [ServiceAlert]
}

struct CalendarEventUpload: Codable {
    var uid: String
    var title: String
    var location: String
    var start: Int
    var end: Int
}

extension Int {
    var date: Date { Date(timeIntervalSince1970: TimeInterval(self)) }
}

struct TripVibe: Codable, Hashable {
    var arrivePhrase: String
    var alertLine: String
    var source: String?
}
