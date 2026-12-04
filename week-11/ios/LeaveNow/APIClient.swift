import Foundation
import Security

enum APIError: LocalizedError {
    case http(Int, String)
    case notSignedIn

    var errorDescription: String? {
        switch self {
        case .http(let code, let msg): return msg.isEmpty ? "Server error \(code)" : msg
        case .notSignedIn: return "Please sign in again."
        }
    }
}

/// Talks to the Leave Now server. All JSON is snake_case on the wire.
final class APIClient {
    static let shared = APIClient()

    static let defaultServerURL = Bundle.main.object(forInfoDictionaryKey: "LNServerURL") as? String ?? "http://localhost:8787"

    var serverURL: String {
        get { UserDefaults.standard.string(forKey: "serverURL") ?? APIClient.defaultServerURL }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "serverURL") }
    }

    var token: String? {
        get { Keychain.read("sessionToken") ?? UserDefaults.standard.string(forKey: "sessionTokenFallback") }
        set {
            UserDefaults.standard.removeObject(forKey: "sessionTokenFallback")
            guard let newValue else { Keychain.delete("sessionToken"); return }
            // Unsigned simulator builds have no Keychain access; fall back so development still works.
            if !Keychain.write("sessionToken", newValue) {
                UserDefaults.standard.set(newValue, forKey: "sessionTokenFallback")
            }
        }
    }

    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }()

    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.keyEncodingStrategy = .convertToSnakeCase
        return e
    }()

    // MARK: Requests

    func request<T: Decodable>(_ method: String, _ path: String, body: Data? = nil, auth: Bool = true) async throws -> T {
        guard let url = URL(string: serverURL + path) else { throw APIError.http(0, "Bad server URL") }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.httpMethod = method
        if let body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if auth {
            guard let token else { throw APIError.notSignedIn }
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        } else if let token {
            // Sign-in calls send the current session too, so Apple can be linked to an existing account.
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            if code == 401 && auth { token = nil }
            let detail = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["detail"]
            throw APIError.http(code, (detail as? String) ?? String(data: data, encoding: .utf8) ?? "")
        }
        return try decoder.decode(T.self, from: data)
    }

    func send<T: Decodable, B: Encodable>(_ method: String, _ path: String, _ body: B, auth: Bool = true) async throws -> T {
        try await request(method, path, body: try encoder.encode(body), auth: auth)
    }

    func sendJSON<T: Decodable>(_ method: String, _ path: String, _ dict: [String: Any]) async throws -> T {
        try await request(method, path, body: try JSONSerialization.data(withJSONObject: dict))
    }

    // MARK: Endpoints

    struct TokenResponse: Decodable { let token: String; let userId: Int }
    struct OK: Decodable {}

    func signInWithApple(identityToken: String, name: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["identity_token": identityToken, "name": name])
        let r: TokenResponse = try await request("POST", "/auth/apple", body: body, auth: false)
        token = r.token
    }

    func signInWithCode(_ code: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["code": code])
        let r: TokenResponse = try await request("POST", "/auth/code", body: body, auth: false)
        token = r.token
    }

    func signInDev(name: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["name": name])
        let r: TokenResponse = try await request("POST", "/auth/dev", body: body, auth: false)
        token = r.token
    }

    func me() async throws -> Me { try await request("GET", "/me") }
    func places() async throws -> [Place] { try await request("GET", "/places") }
    func routes() async throws -> [RouteModel] { try await request("GET", "/routes") }
    func trips() async throws -> [Trip] { try await request("GET", "/trips") }
    func board(placeId: Int? = nil) async throws -> Board {
        try await request("GET", placeId.map { "/board?place_id=\($0)" } ?? "/board")
    }

    func placeRoutes(_ id: Int) async throws -> [PlaceRoute] { try await request("GET", "/places/\(id)/routes") }

    func resolveTrip(_ id: Int, lat: Double, lng: Double, name: String, address: String) async throws -> Place {
        try await sendJSON("POST", "/trips/\(id)/resolve", ["lat": lat, "lng": lng, "name": name, "address": address])
    }

    struct URLResponse: Decodable { let url: String }
    func googleConnectURL() async throws -> URL {
        let r: URLResponse = try await request("POST", "/google/connect")
        guard let u = URL(string: r.url) else { throw APIError.http(0, "Bad Google link") }
        return u
    }

    func googleDisconnect() async throws -> UserSettings { try await request("DELETE", "/google") }

    func savePlace(_ p: PlaceInput, id: Int?) async throws -> Place {
        try await send(id == nil ? "POST" : "PUT", id == nil ? "/places" : "/places/\(id!)", p)
    }

    func deletePlace(_ id: Int) async throws { let _: OK = try await request("DELETE", "/places/\(id)") }

    func saveRoute(_ r: RouteInput, id: Int?) async throws -> RouteModel {
        try await send(id == nil ? "POST" : "PUT", id == nil ? "/routes" : "/routes/\(id!)", r)
    }

    func deleteRoute(_ id: Int) async throws { let _: OK = try await request("DELETE", "/routes/\(id)") }

    func stations(query: String) async throws -> [Station] {
        let q = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        return try await request("GET", "/stations?q=\(q)")
    }

    func stations(nearLat lat: Double, lng: Double) async throws -> [Station] {
        try await request("GET", "/stations?lat=\(lat)&lng=\(lng)")
    }

    func updateSettings(_ dict: [String: Any]) async throws -> UserSettings {
        try await sendJSON("PUT", "/settings", dict)
    }

    func tripAction(_ id: Int, _ action: String) async throws { let _: OK = try await request("POST", "/trips/\(id)/\(action)") }

    struct SimResponse: Decodable { let tripId: Int; let leaveAt: Int; let summary: String }
    func simulate(leaveInMinutes: Double) async throws -> SimResponse {
        try await sendJSON("POST", "/trips/simulate", ["leave_in_minutes": leaveInMinutes])
    }

    func registerDevice(apnsToken: String, environment: String) async throws {
        let _: OK = try await sendJSON("POST", "/devices", ["apns_token": apnsToken, "environment": environment])
    }

    func registerPushToStart(_ token: String) async throws {
        let _: OK = try await sendJSON("POST", "/devices/push-to-start", ["token": token])
    }

    func registerActivityToken(tripId: Int, token: String) async throws {
        let _: OK = try await sendJSON("POST", "/trips/\(tripId)/activity-token", ["token": token])
    }

    func logWalk(key: String, kind: String, seconds: Int) async throws {
        let _: OK = try await sendJSON("POST", "/walks", ["key": key, "kind": kind, "seconds": seconds])
    }

    func uploadEvents(_ events: [CalendarEventUpload]) async throws {
        let _: OK = try await send("POST", "/calendar/events", events)
    }

    func deleteAccount() async throws { let _: OK = try await request("DELETE", "/me") }
}

/// Minimal Keychain wrapper for the session token.
enum Keychain {
    @discardableResult
    static func write(_ key: String, _ value: String) -> Bool {
        delete(key)
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: key,
                                kSecValueData as String: Data(value.utf8),
                                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    static func read(_ key: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: key,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func delete(_ key: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: key]
        SecItemDelete(q as CFDictionary)
    }
}
