import CoreLocation
import Foundation

/// Learns your real walking times with geofences: Home -> your first station (access walk), and your
/// last station -> the destination (egress walk). The server uses your measured times after 5 walks.
final class WalkTracker: NSObject, CLLocationManagerDelegate {
    static let shared = WalkTracker()

    private let manager = CLLocationManager()
    private let defaults = UserDefaults.standard

    var enabled: Bool {
        get { defaults.bool(forKey: "learnWalks") }
        set {
            defaults.set(newValue, forKey: "learnWalks")
            if newValue { manager.requestAlwaysAuthorization() }
            refreshRegions()
        }
    }

    func activate() { manager.delegate = self }

    func markLeftHome() { defaults.set(Date().timeIntervalSince1970, forKey: "leftHomeAt") }

    /// Geofences for Home plus the stations and destination of your next trip.
    func refreshRegions() {
        for r in manager.monitoredRegions { manager.stopMonitoring(for: r) }
        guard enabled, CLLocationManager.isMonitoringAvailable(for: CLCircularRegion.self) else { return }
        Task { @MainActor in
            let state = AppState.shared
            guard let home = state.home, let hlat = home.lat, let hlng = home.lng else { return }
            self.monitor("home", hlat, hlng, radius: 50)
            guard let trip = state.nextTrip, let plan = trip.plan, let first = plan.legs.first,
                  let last = plan.legs.last, let dest = trip.toPlace else { return }
            let firstStation = String(first.originStopId.dropLast())
            let lastStation = String(last.destStopId.dropLast())
            if let s = try? await APIClient.shared.stations(query: firstStation).first {
                self.monitor("access|access:\(home.id):\(firstStation)", s.lat, s.lng, radius: 60)
            }
            if let s = try? await APIClient.shared.stations(query: lastStation).first {
                self.monitor("exit", s.lat, s.lng, radius: 60)
            }
            if let lat = dest.lat, let lng = dest.lng {
                self.monitor("dest|egress:\(lastStation):\(dest.id)", lat, lng, radius: 40)
            }
        }
    }

    private func monitor(_ id: String, _ lat: Double, _ lng: Double, radius: Double) {
        let region = CLCircularRegion(center: .init(latitude: lat, longitude: lng), radius: radius, identifier: id)
        region.notifyOnEntry = true
        region.notifyOnExit = true
        manager.startMonitoring(for: region)
    }

    func locationManager(_ manager: CLLocationManager, didExitRegion region: CLRegion) {
        let now = Date().timeIntervalSince1970
        if region.identifier == "home" { defaults.set(now, forKey: "leftHomeAt") }
        if region.identifier == "exit" { defaults.set(now, forKey: "leftStationAt") }
    }

    func locationManager(_ manager: CLLocationManager, didEnterRegion region: CLRegion) {
        let parts = region.identifier.split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return }
        let now = Date().timeIntervalSince1970
        switch parts[0] {
        case "access": report(key: parts[1], kind: "access", since: "leftHomeAt", now: now)
        case "dest": report(key: parts[1], kind: "egress", since: "leftStationAt", now: now)
        default: break
        }
    }

    private func report(key: String, kind: String, since: String, now: TimeInterval) {
        let start = defaults.double(forKey: since)
        defaults.removeObject(forKey: since)
        let seconds = now - start
        guard start > 0, seconds > 30, seconds < 20 * 60 else { return }
        Task { try? await APIClient.shared.logWalk(key: key, kind: kind, seconds: Int(seconds)) }
    }
}
