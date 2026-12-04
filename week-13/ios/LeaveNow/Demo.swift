import Foundation

/// App Store screenshot mode for the iPhone simulator ONLY (Debug builds): launch with `-demo` or `-demo-go`
/// and the real screens show a realistic trip without signing in or touching the server.
/// Compiled out of every TestFlight / App Store build.
enum Demo {
    static var on: Bool {
        #if DEBUG && targetEnvironment(simulator)
        return mode != nil
        #else
        return false
        #endif
    }

    static var mode: String? { ProcessInfo.processInfo.arguments.first { $0.hasPrefix("-demo") } }

    #if DEBUG && targetEnvironment(simulator)
    @MainActor static func load(into s: AppState) {
        let now = Int(Date().timeIntervalSince1970)
        let go = mode == "-demo-go"
        let leave = go ? now - 20 : now + 4 * 60 + 37
        let depart = leave + 5 * 60 + 30
        let arrive = depart + 7 * 60
        let desk = arrive + 5 * 60
        let event = desk + 6 * 60
        let tomorrow10 = Int((Calendar.current.date(bySettingHour: 10, minute: 0, second: 0,
                                                    of: Date().addingTimeInterval(86400)) ?? Date()).timeIntervalSince1970)
        let json = """
        {
          "me": {"user_id": 1, "name": "maggie", "settings": {
            "risk_level": "normal", "entry_buffer_s": 45, "early_buffer_s": 60, "heads_up_s": 300,
            "walk_speed_m_s": 1.35, "ical_url": "", "timezone": "America/New_York", "calendar_synced_at": \(now - 120),
            "calendar_error": "", "calendar_source": "device", "calendar_events": 3, "google_email": "",
            "google_available": false, "onboarded": true}},
          "places": [
            {"id": 1, "name": "home", "is_home": true, "lat": 40.7319, "lng": -73.9822, "address": "1st Ave & E 14th St",
             "keywords": ["home"], "inside_time_s": 0},
            {"id": 2, "name": "the bakery", "is_home": false, "lat": 40.7175, "lng": -73.9524, "address": "Bedford Ave, Brooklyn",
             "keywords": ["bakery"], "inside_time_s": 60},
            {"id": 3, "name": "bklyn clay", "is_home": false, "lat": 40.7049, "lng": -73.9867, "address": "Jay St, Brooklyn",
             "keywords": ["clay"], "inside_time_s": 120}
          ],
          "trips": [
            {"id": 10, "title": "opening shift", "location": "Sunday Bakery, Bedford Ave, Brooklyn", "event_start": \(event),
             "arrive_by": \(event - 60), "from_place": {"id": 1, "name": "home", "is_home": true, "lat": 40.7319, "lng": -73.9822,
             "address": "1st Ave & E 14th St", "keywords": ["home"], "inside_time_s": 0},
             "to_place": {"id": 2, "name": "the bakery", "is_home": false, "lat": 40.7175, "lng": -73.9524,
             "address": "Bedford Ave, Brooklyn", "keywords": ["bakery"], "inside_time_s": 60},
             "mode": "transit", "status": "\(go ? "alerted" : "watching")", "leave_at": \(leave),
             "plan": {"leave_at": \(leave), "arrive_at": \(desk), "feasible": true, "walk_only": false, "route_name": "",
               "estimate": false, "next_depart": \(depart + 18 * 60), "backup_arrive_at": \(desk + 18 * 60),
               "legs": [{"trip_id": "L1", "route_id": "L", "origin_stop_id": "L06N", "dest_stop_id": "L08N", "depart": \(depart),
                         "arrive": \(arrive), "origin_name": "1 Av", "dest_name": "Bedford Av", "line": "L"}]},
             "alerted_at": \(go ? "\(now - 20)" : "null"),
             "vibe": {"arrive_phrase": "at the bakery", "alert_line": "croissants await", "source": "rules"},
             "miss_warning": "don't miss it. next L is 18 min later, you'd be 12 min late."},
            {"id": 11, "title": "pottery class", "location": "BKLYN Clay", "event_start": \(tomorrow10),
             "arrive_by": \(tomorrow10 - 60), "from_place": null,
             "to_place": {"id": 3, "name": "bklyn clay", "is_home": false, "lat": 40.7049, "lng": -73.9867,
             "address": "Jay St, Brooklyn", "keywords": ["clay"], "inside_time_s": 120},
             "mode": "transit", "status": "scheduled", "leave_at": \(tomorrow10 - 31 * 60),
             "plan": {"leave_at": \(tomorrow10 - 31 * 60), "arrive_at": \(tomorrow10 - 3 * 60), "feasible": true,
               "walk_only": false, "estimate": true,
               "legs": [{"trip_id": "F1", "route_id": "F", "origin_stop_id": "F14S", "dest_stop_id": "A41S",
                         "depart": \(tomorrow10 - 24 * 60), "arrive": \(tomorrow10 - 9 * 60), "origin_name": "2 Av",
                         "dest_name": "Jay St-MetroTech", "line": "F"}]},
             "alerted_at": null, "vibe": null, "miss_warning": null}
          ],
          "board": {"now": \(now),
            "place": {"id": 2, "name": "the bakery", "is_home": false, "lat": 40.7175, "lng": -73.9524,
              "address": "Bedford Ave, Brooklyn", "keywords": ["bakery"], "inside_time_s": 60},
            "options": [
              {"leave_at": \(leave), "arrive_at": \(desk), "summary": "L", "walk_only": false,
               "legs": [{"line": "L", "depart": \(depart), "arrive": \(arrive), "origin_name": "1 Av", "dest_name": "Bedford Av", "assigned": true}]},
              {"leave_at": \(leave + 18 * 60), "arrive_at": \(desk + 18 * 60), "summary": "L", "walk_only": false,
               "legs": [{"line": "L", "depart": \(depart + 18 * 60), "arrive": \(arrive + 18 * 60), "origin_name": "1 Av", "dest_name": "Bedford Av", "assigned": true}]},
              {"leave_at": \(leave + 26 * 60), "arrive_at": \(desk + 26 * 60), "summary": "L", "walk_only": false,
               "legs": [{"line": "L", "depart": \(depart + 26 * 60), "arrive": \(arrive + 26 * 60), "origin_name": "1 Av", "dest_name": "Bedford Av", "assigned": true}]}
            ],
            "alerts": [{"id": "demo-1", "routes": ["L"], "type": "Delays",
              "header": "L trains are running with some delays in both directions while crews fix a signal problem.",
              "description": "Expect longer waits and more crowded trains. Allow extra travel time."}]}
        }
        """
        struct Bundle: Decodable { var me: Me; var places: [Place]; var trips: [Trip]; var board: Board }
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        do {
            let b = try d.decode(Bundle.self, from: Data(json.utf8))
            s.me = b.me; s.places = b.places; s.trips = b.trips; s.board = b.board
        } catch {
            s.errorMessage = "demo data: \(error)"
        }
        s.signedIn = true
        s.loaded = true
    }
    #endif
}
