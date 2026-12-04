import AuthenticationServices
import Foundation
import MapKit
import SwiftUI

/// Everything the screens show, loaded from the server.
@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    @Published var signedIn = APIClient.shared.token != nil || Demo.on
    @Published var me: Me?
    @Published var places: [Place] = []
    @Published var trips: [Trip] = []
    @Published var board: Board?
    @Published var errorMessage: String?
    @Published var loaded = false

    let api = APIClient.shared

    var home: Place? { places.first(where: \.isHome) }
    var settings: UserSettings? { me?.settings }
    var needsOnboarding: Bool { signedIn && loaded && (settings?.onboarded != true || home?.lat == nil) }
    var firstName: String {
        let n = me?.name.split(separator: " ").first.map(String.init) ?? ""
        return n.isEmpty ? "there" : n
    }

    /// The trip you should care about right now.
    var nextTrip: Trip? {
        trips.filter { $0.isActive && $0.mode != "unmatched" && $0.mode != "no_route" }
            .min(by: { ($0.leaveAt ?? $0.arriveBy) < ($1.leaveAt ?? $1.arriveBy) })
    }

    func trips(on day: Date) -> [Trip] {
        trips.filter { Calendar.current.isDate($0.eventStart.date, inSameDayAs: day) }
            .sorted { $0.eventStart < $1.eventStart }
    }

    func place(_ id: Int?) -> Place? { places.first { $0.id == id } }

    // MARK: Loading

    func refreshAll() async {
        #if DEBUG && targetEnvironment(simulator)
        if Demo.on { Demo.load(into: self); return }
        #endif
        guard signedIn else { return }
        do {
            async let m = api.me()
            async let p = api.places()
            async let t = api.trips()
            (me, places, trips) = try await (m, p, t)
            errorMessage = nil
        } catch {
            handle(error)
        }
        loaded = true
        LiveActivityManager.shared.startIfNeeded(for: nextTrip)
        await refreshBoard()
        await findUnknownPlaces()
    }

    func refreshBoard() async {
        if Demo.on { return }
        guard signedIn, home?.lat != nil else { board = nil; return }
        do { board = try await api.board() } catch { handle(error) }
    }

    /// After calendar events reach the server: reload trips and look up any new addresses on Apple Maps,
    /// so events at places we haven't seen show up right away instead of on the next app open.
    func afterCalendarSync() async {
        await refreshTrips()
        await findUnknownPlaces()
    }

    func refreshTrips() async {
        if Demo.on { return }
        do { trips = try await api.trips() } catch { handle(error) }
        LiveActivityManager.shared.startIfNeeded(for: nextTrip)
    }

    func handle(_ error: Error) {
        if case APIError.notSignedIn = error { signedIn = false; return }
        if case APIError.http(401, _) = error { signedIn = false; return }
        if (error as? URLError)?.code == .cancelled || error is CancellationError { return }
        // The server restarting for an update (a few seconds of 502/503/504) isn't worth a red message;
        // the next refresh 15 s later fixes itself.
        if case APIError.http(let code, _) = error, [502, 503, 504].contains(code) { return }
        if let code = (error as? URLError)?.code,
           [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost].contains(code) {
            errorMessage = "No connection. Showing your last plan."
            return
        }
        errorMessage = error.localizedDescription
    }

    // MARK: Places from your calendar

    /// Events whose address isn't a saved place yet: look them up on Apple Maps and save them.
    func findUnknownPlaces() async {
        if Demo.on { return }
        let unknown = trips.filter { $0.mode == "unmatched" && !$0.location.isEmpty && $0.isActive }
        var seen = Set<String>()
        var changed = false
        for trip in unknown where !seen.contains(trip.location) {
            seen.insert(trip.location)
            guard let hit = await Geo.lookUp(trip.location, near: home) else { continue }
            if (try? await api.resolveTrip(trip.id, lat: hit.lat, lng: hit.lng, name: hit.name,
                                           address: hit.address)) != nil {
                changed = true
            }
        }
        if changed {
            places = (try? await api.places()) ?? places
            trips = (try? await api.trips()) ?? trips
            await refreshBoard()
        }
    }

    // MARK: Settings

    func update(_ dict: [String: Any]) async {
        do {
            let s = try await api.updateSettings(dict)
            me?.settings = s
        } catch { handle(error) }
    }

    func saveHome(name: String = "Home", lat: Double, lng: Double, address: String) async {
        let input = PlaceInput(name: name, isHome: true, lat: lat, lng: lng, address: address, keywords: ["home"],
                               insideTimeS: 0)
        do {
            _ = try await api.savePlace(input, id: home?.id)
            places = try await api.places()
        } catch { handle(error) }
    }

    // MARK: Google Calendar

    @Published var connectingGoogle = false
    private var webSession: ASWebAuthenticationSession?
    private let anchor = WebAuthAnchor()

    func connectGoogle() async {
        connectingGoogle = true
        defer { connectingGoogle = false }
        do {
            let url = try await api.googleConnectURL()
            let callback: URL = try await withCheckedThrowingContinuation { cont in
                let session = ASWebAuthenticationSession(url: url, callback: .customScheme("leavenow")) { url, err in
                    if let url { cont.resume(returning: url) } else { cont.resume(throwing: err ?? URLError(.cancelled)) }
                }
                session.presentationContextProvider = anchor
                session.prefersEphemeralWebBrowserSession = false
                webSession = session
                session.start()
            }
            let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
            if items.first(where: { $0.name == "ok" })?.value != "1" {
                let reason = items.first(where: { $0.name == "error" })?.value ?? "Google didn't connect."
                errorMessage = reason
            }
            CalendarSync.shared.enabled = false
            await refreshAll()
        } catch {
            if (error as? ASWebAuthenticationSessionError)?.code != .canceledLogin { handle(error) }
        }
    }

    func disconnectGoogle() async {
        do { me?.settings = try await api.googleDisconnect() } catch { handle(error) }
    }

    func useDeviceCalendars() async -> Bool {
        guard await CalendarSync.shared.requestAccess() else {
            errorMessage = "Calendar access is off. Turn it on in Settings > Apps > Chud > Calendars."
            return false
        }
        CalendarSync.shared.enabled = true
        await update(["calendar_source": "device"])
        await CalendarSync.shared.sync()
        await refreshAll()
        return true
    }

    // MARK: Session

    func didSignIn() {
        signedIn = true
        Task {
            await refreshAll()
            PushManager.shared.registerIfAllowed()
            LiveActivityManager.shared.start()
            if await CalendarSync.shared.sync() { await afterCalendarSync() }
            WalkTracker.shared.refreshRegions()
        }
    }

    func signOut() {
        api.token = nil
        signedIn = false
        loaded = false
        me = nil
        places = []
        trips = []
        board = nil
    }
}

final class WebAuthAnchor: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        return scene?.keyWindow ?? ASPresentationAnchor()
    }
}
