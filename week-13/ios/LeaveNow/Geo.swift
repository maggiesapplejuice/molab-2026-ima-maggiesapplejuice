import CoreLocation
import MapKit

/// Apple Maps lookups: event addresses -> coordinates, and "where am I" for setting Home.
enum Geo {
    struct Hit: Hashable {
        var name: String
        var address: String
        var lat: Double
        var lng: Double
    }

    static let nyc = MKCoordinateRegion(center: .init(latitude: 40.73, longitude: -73.99),
                                        latitudinalMeters: 40_000, longitudinalMeters: 40_000)

    /// Finds an address or a place name ("Silver Center") near NYC / near home.
    static func lookUp(_ text: String, near home: Place?) async -> Hit? {
        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = text
        if let lat = home?.lat, let lng = home?.lng {
            req.region = MKCoordinateRegion(center: .init(latitude: lat, longitude: lng), latitudinalMeters: 30_000,
                                            longitudinalMeters: 30_000)
        } else {
            req.region = nyc
        }
        guard let item = try? await MKLocalSearch(request: req).start().mapItems.first else { return nil }
        return hit(item, fallbackName: text)
    }

    static func hit(_ item: MKMapItem, fallbackName: String) -> Hit {
        let c = item.location.coordinate
        let address = item.address?.shortAddress ?? item.address?.fullAddress ?? fallbackName
        let name = item.name ?? fallbackName.components(separatedBy: ",").first ?? fallbackName
        return Hit(name: name, address: address, lat: c.latitude, lng: c.longitude)
    }

    static func resolve(_ completion: MKLocalSearchCompletion) async -> Hit? {
        guard let item = try? await MKLocalSearch(request: .init(completion: completion)).start().mapItems.first
        else { return nil }
        return hit(item, fallbackName: completion.title)
    }
}

/// One-shot "where am I right now".
@MainActor
final class CurrentLocation: NSObject, CLLocationManagerDelegate {
    static let shared = CurrentLocation()
    private let manager = CLLocationManager()
    private var waiters: [CheckedContinuation<CLLocation?, Never>] = []
    /// True while the "Allow location?" prompt is up. Asking for a location before the person answers
    /// fails at once, which used to show "location is off" right as they tapped Allow.
    private var awaitingPermission = false

    var denied: Bool { [.denied, .restricted].contains(manager.authorizationStatus) }

    func get() async -> CLLocation? {
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        if denied { return nil }
        return await withCheckedContinuation { cont in
            waiters.append(cont)
            if manager.authorizationStatus == .notDetermined {
                awaitingPermission = true
                manager.requestWhenInUseAuthorization()
            } else {
                manager.requestLocation()
            }
        }
    }

    /// Address text for a coordinate, e.g. "312 E 11th St".
    static func address(for loc: CLLocation) async -> String {
        guard let req = MKReverseGeocodingRequest(location: loc),
              let item = try? await req.mapItems.first else { return "Current location" }
        return item.address?.shortAddress ?? item.name ?? "Current location"
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let loc = locations.last
        Task { @MainActor in self.finish(loc) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            if self.awaitingPermission { return }  // still waiting on the Allow prompt
            self.finish(nil)
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            switch manager.authorizationStatus {
            case .denied, .restricted:
                self.awaitingPermission = false
                self.finish(nil)
            case .authorizedWhenInUse, .authorizedAlways:
                if self.awaitingPermission {  // they just tapped Allow: now actually get the location
                    self.awaitingPermission = false
                    manager.requestLocation()
                }
            default:
                break
            }
        }
    }

    private func finish(_ loc: CLLocation?) {
        let w = waiters
        waiters = []
        w.forEach { $0.resume(returning: loc) }
    }
}
