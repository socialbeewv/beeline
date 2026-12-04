import AppKit
import CryptoKit
import Foundation
import Security

/// How Beeline talks to QuickBooks Time for one person on one Mac.
/// kind "oauth" = signed in with QuickBooks Time (renews itself); kind "token" = pasted API token.
struct Credentials: Codable {
    var kind: String
    var access: String
    var refresh: String?
    var expires: Date?

    /// Renew a day before QuickBooks' 10-day sign-in runs out.
    var needsRefresh: Bool {
        kind == "oauth" && refresh != nil && (expires.map { $0.timeIntervalSinceNow < 86400 } ?? false)
    }
}

/// The small Cloudflare sign-in service (relay/worker.js). It holds the QuickBooks client secret,
/// so the secret never ships inside the app or on GitHub.
enum AuthRelay {
    static var baseURL: URL? {
        let saved = UserDefaults.standard.string(forKey: "authRelay")
        let bundled = Bundle.main.object(forInfoDictionaryKey: "BeelineAuthRelay") as? String
        guard let s = [saved, bundled].compactMap({ $0 }).first(where: { !$0.isEmpty }) else { return nil }
        return URL(string: s)
    }

    /// Returns nil while a sign-in is still pending (HTTP 404).
    static func post(_ path: String, _ body: [String: String]) async throws -> [String: Any]? {
        guard let base = baseURL else { throw QBError.unexpected("the sign-in service isn't set up yet") }
        var req = URLRequest(url: base.appendingPathComponent(path))
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 404 { return nil }
        let json = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any]) ?? [:]
        guard (200..<300).contains(code) else {
            throw QBError.http(code, json["error"] as? String ?? "sign-in service error")
        }
        return json
    }

    static func credentials(from json: [String: Any]) throws -> Credentials {
        guard let access = json["access_token"] as? String, !access.isEmpty else {
            throw QBError.unexpected(json["error"] as? String ?? "QuickBooks Time didn't return a sign-in")
        }
        let seconds = (json["expires_in"] as? NSNumber)?.doubleValue ?? 864_000
        return Credentials(kind: "oauth", access: access, refresh: json["refresh_token"] as? String,
                           expires: Date().addingTimeInterval(seconds))
    }

    static func refresh(_ c: Credentials) async throws -> Credentials {
        guard let r = c.refresh else { throw QBError.unexpected("no renewal token saved") }
        guard let json = try await post("refresh", ["refresh_token": r, "access_token": c.access]) else {
            throw QBError.unexpected("the sign-in service didn't answer")
        }
        return try credentials(from: json)
    }
}

/// Runs "Sign in with QuickBooks Time": opens the browser, then waits for the sign-in service
/// to hand back this person's own token. Uses a one-time secret so only this Mac can collect it.
@MainActor
final class AuthController: ObservableObject {
    @Published private(set) var signingIn = false
    @Published var message: String?
    private var cancelled = false

    var relayReady: Bool { AuthRelay.baseURL != nil }

    func signIn() async -> Credentials? {
        guard let base = AuthRelay.baseURL else {
            message = "The sign-in service isn't set up yet. Use an API token for now."
            return nil
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            message = "Couldn't start sign-in. Try again."
            return nil
        }
        let verifier = bytes.map { String(format: "%02x", $0) }.joined()
        let state = SHA256.hash(data: Data(verifier.utf8)).map { String(format: "%02x", $0) }.joined()

        var comps = URLComponents(url: base.appendingPathComponent("start"), resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "state", value: state)]
        guard let startURL = comps.url else { return nil }
        NSWorkspace.shared.open(startURL)

        signingIn = true
        cancelled = false
        message = "Finish signing in in your browser\u{2026}"
        defer { signingIn = false }

        let deadline = Date().addingTimeInterval(300)
        while Date() < deadline && !cancelled {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            do {
                if let json = try await AuthRelay.post("claim", ["verifier": verifier]) {
                    if let err = json["error"] as? String {
                        message = "Not connected: \(err)"
                        return nil
                    }
                    let c = try AuthRelay.credentials(from: json)
                    message = nil
                    return c
                }
            } catch {
                // Network blips while waiting are normal; keep waiting until the deadline.
            }
        }
        message = cancelled ? nil : "Sign-in timed out. Click Sign in to try again."
        return nil
    }

    func cancel() { cancelled = true }
}
