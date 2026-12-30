import Foundation
import Security
import CryptoKit

struct Problem: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

func digest(_ data: Data) -> String {
    Data(SHA256.hash(data: data)).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

struct Authorization {
    static let client = "20034410725.13027259005265"
    static let redirect = "io.github.dp3000.nowplaying://slack/callback"
    static let scopes = "users.profile:read,users.profile:write"
    private static func nonce() -> String {
        digest(Data((0..<48).map { _ in UInt8.random(in: 0...255) }))
    }
    let state = nonce()
    private let verifier = nonce()
    private let deadline = Date().addingTimeInterval(300)

    var url: URL {
        var url = URLComponents(string: "https://slack.com/oauth/v2/authorize")!
        url.queryItems = [
            .init(name: "client_id", value: Self.client),
            .init(name: "user_scope", value: Self.scopes),
            .init(name: "redirect_uri", value: Self.redirect),
            .init(name: "state", value: state),
            .init(name: "code_challenge", value: digest(Data(verifier.utf8))),
            .init(name: "code_challenge_method", value: "S256")
        ]
        return url.url!
    }

    // Ignore unrelated links, including callbacks belonging to earlier attempts.
    func exchange(for url: URL, now: Date = Date()) throws -> [String: String]? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let items = parts.queryItems ?? []
        parts.query = nil
        guard parts.string == Self.redirect, items.filter({ $0.name == "state" }).count == 1,
              items.first(where: { $0.name == "state" })?.value == state else { return nil }
        guard now < deadline else { throw Problem("Sign-in expired. Try connecting again.") }
        if items.contains(where: { $0.name == "error" }) {
            throw Problem("Slack didn’t grant access. If your workspace requires approval, ask an admin.")
        }
        let codes = items.filter { $0.name == "code" }
        guard codes.count == 1, let code = codes.first?.value, !code.isEmpty else {
            throw Problem("Slack didn’t return a sign-in code. Try again.")
        }
        return ["redirect_uri": Self.redirect, "grant_type": "authorization_code",
                "code_verifier": verifier, "code": code]
    }
}

typealias JSON = [String: Any]

struct Session: Codable {
    let team: String
    let user: String
    let workspace: String
    let access: String
    let refresh: String
    let expires: Date
    var account: String { "\(team)/\(user)" }

    init(response: JSON, previous: Session? = nil) throws {
        let org = response["team"] as? JSON
        let member = response["authed_user"] as? JSON
        let token = member?["access_token"] == nil ? response : member!
        guard let team = org?["id"] as? String ?? previous?.team,
              let user = member?["id"] as? String ?? response["user_id"] as? String ?? previous?.user,
              previous == nil || (previous?.user == user && previous?.team == team),
              let access = token["access_token"] as? String, !access.isEmpty,
              let refresh = token["refresh_token"] as? String, !refresh.isEmpty,
              let ttl = token["expires_in"] as? Int, ttl > 0,
              token["token_type"] as? String != "bot" else {
            throw Problem("Slack didn’t return the expected user credentials. Reconnect to Slack.")
        }
        self.team = team
        self.user = user
        workspace = org?["name"] as? String ?? previous?.workspace ?? team
        self.access = access
        self.refresh = refresh
        expires = Date().addingTimeInterval(Double(ttl))
    }
}

struct Keychain: SecretStore {
    // On the file-based macOS Keychain a zero-length update can leave the
    // previous bytes intact. A single zero byte cannot encode a session.
    private static let erased = Data([0])

    private var query: JSON {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "io.github.dp3000.nowplaying.slack",
         kSecAttrAccount as String: "current"]
    }

    func read() throws -> Data? {
        var item: CFTypeRef?
        var read = query
        read[kSecReturnData as String] = true
        let status = SecItemCopyMatching(read as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else {
            throw Problem("Unlock your Keychain, then reopen Now Playing.")
        }
        return data == Self.erased ? nil : data
    }

    func write(_ data: Data) throws {
        let value = [kSecValueData as String: data]
        var status = SecItemUpdate(query as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            var add = query.merging(value) { _, new in new }
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Problem("Couldn’t save access in Keychain. Unlock it and retry.") }
    }

    func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        if status == errSecInvalidOwnerEdit {
            // Some upgraded items allow updates but reject deletion. Clear the
            // entire payload (including the file key) and verify before success.
            let value = [kSecValueData as String: Self.erased]
            let result = SecItemUpdate(query as CFDictionary, value as CFDictionary)
            guard result == errSecSuccess || result == errSecItemNotFound, try read() == nil else {
                throw Problem("Couldn’t clear the saved Slack connection. Unlock Keychain and retry.")
            }
            return
        }
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw Problem("Unlock Keychain to remove Slack access.")
        }
    }
}

enum SlackError: LocalizedError {
    case revoked, reconnect, rateLimited, rejected(String)

    // Only known preflight rejections are safe to retry without recovery.
    var rulesOutPhotoChange: Bool {
        switch self {
        case .revoked, .reconnect, .rateLimited: return true
        case .rejected(let code):
            return ["bad_image", "access_denied", "missing_scope", "no_permission",
                    "invalid_arguments", "ratelimited", "not_allowed_token_type"].contains(code)
        }
    }

    var errorDescription: String? {
        switch self {
        case .revoked: return "Slack access was revoked."
        case .reconnect: return "Slack access expired. Reconnect to the same account."
        case .rateLimited: return "Slack asked us to wait. Sync will retry automatically."
        case .rejected(let code): return "Slack couldn’t complete the update (\(code))."
        }
    }
}

// One serialized caller from the menu bar app. Never forward a bearer token on redirects.
final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

@MainActor
final class Slack: ProfileClient {
    private(set) var session: Session?
    private var pendingRenewal: Session?
    private var retryAt = Date.distantPast
    private let network: URLSession
    private let checkAccess: () throws -> Void
    private let save: (Session) throws -> Void
    init(session: Session? = nil, config: URLSessionConfiguration = .ephemeral,
         checkAccess: @escaping () throws -> Void = {},
         save: @escaping (Session) throws -> Void) {
        self.session = session
        self.checkAccess = checkAccess
        self.save = save
        config.timeoutIntervalForResource = 25
        config.httpShouldSetCookies = false
        network = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }

    private func send(_ method: String, _ body: Data, type: String, token: String? = nil) async throws -> JSON {
        try checkAccess()
        if retryAt > Date() { throw SlackError.rateLimited }
        var request = URLRequest(url: URL(string: "https://slack.com/api/" + method)!)
        request.httpMethod = "POST"
        request.setValue(type, forHTTPHeaderField: "Content-Type")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        request.httpBody = body
        let (data, response) = try await network.data(for: request)
        // A Mac can sleep past the retention deadline with a request in flight.
        try checkAccess()
        if let http = response as? HTTPURLResponse, http.statusCode == 429 {
            let delay = Double(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 60
            retryAt = Date().addingTimeInterval(max(delay, 1))
            throw SlackError.rateLimited
        }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let result = try? JSONSerialization.jsonObject(with: data) as? JSON else {
            throw Problem("Slack didn’t respond as expected. Check your connection and try again.")
        }
        guard result["ok"] as? Bool == true else {
            let code = result["error"] as? String ?? "unknown_error"
            if ["token_revoked", "account_inactive"].contains(code) { throw SlackError.revoked }
            if ["invalid_auth", "token_expired", "invalid_refresh_token",
                "refresh_token_expired", "invalid_grant", "not_authed"].contains(code) {
                throw SlackError.reconnect
            }
            throw SlackError.rejected(code)
        }
        return result
    }

    private func exchange(_ params: [String: String], replacing old: Session? = nil) async throws -> Session {
        let form = (params.merging(["client_id": Authorization.client]) { _, v in v })
            .map { key, value in key + "=" + value.addingPercentEncoding(withAllowedCharacters: .alphanumerics)! }
            .joined(separator: "&")
        let reply = try await send("oauth.v2.access", Data(form.utf8), type: "application/x-www-form-urlencoded")
        return try Session(response: reply, previous: old)
    }

    func connect(_ params: [String: String], expected: String?) async throws {
        // An error for a new authorization code says nothing about an older backup.
        let credentials: Session
        do { credentials = try await exchange(params) }
        catch SlackError.revoked { throw SlackError.reconnect }
        guard expected == nil || credentials.account == expected else {
            _ = try? await send("auth.revoke", Data(), type: "application/x-www-form-urlencoded", token: credentials.access)
            throw Problem("Select the previous Slack account to restore its profile before switching.")
        }
        try persist(credentials)
    }

    private func persist(_ credentials: Session) throws {
        try save(credentials)
        session = credentials
        pendingRenewal = nil
    }

    private func token() async throws -> String {
        // A successful rotation consumes the old refresh token even if Keychain is locked.
        if let pendingRenewal { try persist(pendingRenewal) }
        guard let old = session else { throw SlackError.reconnect }
        if old.expires.timeIntervalSinceNow > 300 { return old.access }
        let renewed = try await exchange(["grant_type": "refresh_token", "refresh_token": old.refresh], replacing: old)
        pendingRenewal = renewed
        try persist(renewed)
        return renewed.access
    }

    private func call(_ method: String, params: JSON = [:]) async throws -> JSON {
        try await send(method, JSONSerialization.data(withJSONObject: params),
                       type: "application/json; charset=utf-8", token: token())
    }

    func disconnect() async throws {
        do {
            _ = try await send("auth.revoke", Data(), type: "application/x-www-form-urlencoded", token: token())
        } catch SlackError.reconnect { /* already invalid */ }
        catch SlackError.revoked { /* already removed */ }
    }

    func forget() {
        retryAt = .distantPast
        session = nil
        pendingRenewal = nil
    }

    func verify() async throws {
        let result = try await call("auth.test")
        guard let session, result["team_id"] as? String == session.team,
              result["user_id"] as? String == session.user else { throw SlackError.reconnect }
        try save(session)
    }

    func profile() async throws -> Profile {
        let reply = try await call("users.profile.get")
        guard let profile = reply["profile"] as? JSON else { throw Problem("Couldn’t read your Slack profile.") }
        return Profile(profile)
    }

    func status(_ value: Status) async throws {
        _ = try await call("users.profile.set", params: [
            "profile": ["status_text": value.title, "status_emoji": value.emoji, "status_expiration": value.expires]
        ])
    }

    func original(_ url: URL) async throws -> Data {
        try checkAccess()
        guard let host = url.host?.lowercased(), url.scheme == "https",
              host.hasSuffix(".slack-edge.com") || host.hasSuffix(".slack.com") || host.hasSuffix(".slack-imgs.com")
        else { throw Problem("Can’t safely back up this photo. Your photo hasn’t changed.") }
        var request = URLRequest(url: url)
        if host.hasSuffix(".slack.com") {
            request.setValue("Bearer \(try await token())", forHTTPHeaderField: "Authorization")
        }
        let (bytes, response) = try await network.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, let jpeg = Music.jpeg(bytes) else {
            throw Problem("Couldn’t back up your Slack photo. Your photo hasn’t changed.")
        }
        return jpeg
    }

    func photo(_ jpeg: Data?) async throws -> String? {
        guard let jpeg else {
            _ = try await call("users.deletePhoto")
            return nil
        }
        let boundary = UUID().uuidString
        let header = "--\(boundary)\r\nContent-Disposition: form-data; name=\"image\"; filename=\"photo.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n"
        let body = Data(header.utf8) + jpeg + Data("\r\n--\(boundary)--\r\n".utf8)
        let reply = try await send("users.setPhoto", body, type: "multipart/form-data; boundary=\(boundary)", token: token())
        return (reply["profile"] as? JSON)?["avatar_hash"] as? String
    }
}
