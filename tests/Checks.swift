import AppKit
import ImageIO
import Sparkle

func check(_ condition: Bool, _ label: String) {
    if !condition { fatalError("FAILED: \(label)") }
    print("✓ \(label)")
}

func mustFail(_ body: () async throws -> Void, _ label: String) async {
    do { try await body(); fatalError("Expected error: \(label)") }
    catch { print("✓ \(label)") }
}

@MainActor
final class FakeSlack: ProfileClient {
    var statusValue = Status.empty
    var avatar = "personal"
    var isDefault = false
    var originals = 0
    var statuses: [Status] = []
    var photos: [Data?] = []
    var rejectBackup = false
    var timeout = false
    var onUpload: (() -> Void)?
    var onStatus: (() -> Void)?
    var photoError: SlackError?
    var omitPhotoHash = false
    var currentImage = Data([1])

    func profile() async throws -> Profile {
        Profile(["status_text": statusValue.title, "status_emoji": statusValue.emoji,
                 "status_expiration": statusValue.expires, "avatar_hash": avatar,
                 "image_512": "https://avatars.slack-edge.com/example.jpg", "is_custom_image": !isDefault])
    }

    func status(_ value: Status) async throws {
        onStatus?()
        statusValue = value
        statuses.append(value)
    }
    func original(_ url: URL) async throws -> Data {
        originals += 1
        if rejectBackup { throw Problem("backup failed") }
        return currentImage
    }
    func photo(_ jpeg: Data?) async throws -> String? {
        onUpload?()
        if let photoError, photoError.rulesOutPhotoChange { throw photoError }
        photos.append(jpeg)
        avatar = "avatar-\(photos.count)"
        if timeout { throw URLError(.timedOut) }
        if let photoError { throw photoError }
        return omitPhotoHash ? nil : avatar
    }
}

// All HTTP calls are intercepted. Any unexpected method fails the test.
final class Stub: URLProtocol {
    static var handler: ((URLRequest) -> (Int, JSON))!
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let (code, json) = Stub.handler(request)
        let reply = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil,
                                    headerFields: ["Retry-After": "30"])!
        client!.urlProtocol(self, didReceive: reply, cacheStoragePolicy: .notAllowed)
        client!.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: json))
        client!.urlProtocolDidFinishLoading(self)
    }
}

@main
struct Checks {
    @MainActor static func main() async throws {
        try await checkSources()
        try await checkRecaps()
        try await checkSharing()
        try checkPortableFixture()
        let plist = try Data(contentsOf: URL(fileURLWithPath: "build-tools/Info.plist"))
        let info = try PropertyListSerialization.propertyList(from: plist, format: nil) as! JSON
        check(info.keys.filter { $0.hasSuffix("UsageDescription") } == ["NSAppleEventsUsageDescription"],
              "Declare Automation for Music and Spotify")
        checkUpdates(info)
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: "slack-app-manifest.json"))) as! JSON
        let oauth = manifest["oauth_config"] as! JSON
        let scopes = oauth["scopes"] as! [String:[String]]
        check(scopes == ["user": ["users.profile:read", "users.profile:write"]] &&
              oauth["redirect_urls"] as? [String] == [Authorization.redirect] &&
              oauth["pkce_enabled"] as? Bool == true, "Manifest and client agree on PKCE and user-only permissions")
        let auth = Authorization()
        let query = URLComponents(url: auth.url, resolvingAgainstBaseURL: false)!.queryItems!
        func param(_ name: String) -> String? { query.first { $0.name == name }?.value }
        check(auth.state != Authorization().state && param("code_challenge_method") == "S256" &&
              param("user_scope") == Authorization.scopes && param("team") == nil, "Fresh OAuth request, workspace picker")
        let callback = Authorization.redirect + "?state=" + auth.state
        let params = try auth.exchange(for: URL(string: callback + "&code=sample")!)!
        check(param("code_challenge") == digest(Data(params["code_verifier"]!.utf8)), "S256 proof key matches")
        for bad in [Authorization.redirect + "?state=invalid&code=z", callback + "&state=z&code=z",
                    callback.replacingOccurrences(of: "/callback", with: "/other") + "&code=z"] {
            check(try auth.exchange(for: URL(string: bad)!) == nil, "Ignore unrelated or forged callbacks")
        }
        await mustFail({ _ = try auth.exchange(for: URL(string: callback + "&error=access_denied")!) }, "OAuth cancellation")
        await mustFail({ _ = try auth.exchange(for: URL(string: callback + "&code=x")!, now: .distantFuture) }, "Expired state")
        let initial: JSON = ["ok": true, "team": ["id": "T1", "name": "Demo"],
                             "authed_user": ["id": "U1", "access_token": "test", "refresh_token": "old", "expires_in": 1] as JSON]
        var writes = 0
        var saved: Session?
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Stub.self]
        let api = Slack(config: config, save: { saved = $0 })
        Stub.handler = { request in
            precondition(request.url!.host == "slack.com")
            precondition(request.url!.lastPathComponent == "oauth.v2.access")
            return (200,initial)
        }
        try await api.connect(params, expected: nil)
        check(saved?.workspace == "Demo" && saved?.account == "T1/U1" && !SyncState(account: saved!.account).started,
              "Sign-in alone leaves sync off")
        Stub.handler = { request in
            if request.url!.lastPathComponent == "oauth.v2.access" {
                return (200, ["ok": true, "access_token": "new", "refresh_token": "rotated", "expires_in": 43200])
            }
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer new")
            writes += 1
            return (429, [:])
        }
        await mustFail({ _ = try await api.profile() }, "Observe Slack rate limits")
        await mustFail({ _ = try await api.profile() }, "No premature retry")
        check(saved?.refresh == "rotated" && saved?.user == "U1" && writes == 1, "Refresh saved and rate-limit cooldown honored")
        try await checkRenewal(try Session(response: initial), config)
        let track = Song(title: "Northern Lights", artist: "Someone", album: "Dawn", stream: false)
        let artwork = Data([2])
        let client = FakeSlack()
        var durable = SyncState(account: "T1/U1")
        let sync = Sync(client: client, state: durable, save: { durable = $0 })
        try sync.choose(Preferences(title: true, art: true))
        let start = Date()
        @MainActor func step(_ seconds: Double, _ song: Song? = track, _ art: Data? = artwork) async throws {
            _ = try await sync.update(song: song, cover: art, now: start.addingTimeInterval(seconds)) { true }
        }
        client.onUpload = { precondition(durable.backup?.original == Data([1])) }
        try await step(0)
        check(client.statusValue.title == track.title && client.statusValue.expires == Int(start.timeIntervalSince1970) + 600
              && client.photos == [artwork] && durable.backup?.uploaded == client.avatar, "Title only, ten-minute TTL and backup before upload")
        try await step(20)
        try await step(340)
        check(client.photos.count == 1 && client.statuses.count == 2, "Unchanged cover skipped, status renewed")
        try await step(380, track, Data([3]))
        try await step(400, nil)
        check(client.statusValue == .empty && client.photos == [artwork,Data([3]),Data([1])] &&
              client.originals == 1 && !durable.needsRestore, "First photo restored across multiple covers")
        let manual = Status(title: "Focus", emoji: ":notes:", expires: 0)
        client.statusValue = manual
        try await step(440)
        client.avatar = "user edit"
        try await step(460, nil)
        check(client.statusValue == manual && client.avatar == "user edit" && !durable.choices.art,
              "Manual edits protected, even with the same emoji")
        try sync.choose(Preferences(title: false, art: true))
        client.rejectBackup = true
        await mustFail({ try await step(490) }, "Backup failure stops upload")
        check(client.avatar == "user edit" && !durable.needsRestore, "No changes without backup")
        client.rejectBackup = false
        client.isDefault = true
        client.onUpload = nil
        try await step(530)
        try await step(550, track, nil)
        check(client.photos.last! == nil && client.statusValue == manual, "Missing art restores default avatar, title toggle independent")
        client.isDefault = false
        client.timeout = true
        await mustFail({ try await step(590) }, "Ambiguous photo write kept for recovery")
        client.timeout = false
        let restarted = Sync(client: client, state: durable, save: { durable = $0 })
        await mustFail({ _ = try await restarted.update(song: nil, cover: nil) { true } }, "Unknown avatar protected on restart")
        try await restarted.resolvePhoto(restore: true)
        check(client.photos.last! == Data([1]) && !durable.needsRestore, "Explicit recovery keeps saved photo until restoration")
        try await checkBackupPersistence(track, artwork)
        check(Status.music(String(repeating: "🎧", count: 150), now: 0).title.utf16.count <= 100, "Slack title length including emoji")
        let wrong: JSON = ["artistName": "Other", "collectionName": "Dawn", "artworkUrl100": "https://is1.mzstatic.com/100x100bb.jpg"]
        check(Music.artworkURL(in: [wrong], for: track, entity: "album") == nil, "Ignore unrelated album covers")
        let jpeg = Music.jpeg(try Data(contentsOf: URL(fileURLWithPath: ".build/Icon.png")))!
        let source = CGImageSourceCreateWithData(jpeg as CFData, nil)!
        let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
        check(image.width == 640 && image.height == 640, "Slack photo encoding")
        try await checkPhotoOwnership(track, jpeg)
        try await checkLocalStorage()
        try await checkRetention()
    }

    @MainActor static func checkUpdates(_ info: JSON) {
        check(info["SUFeedURL"] as? String == "https://github.com/dp3000/now-playing/releases/latest/download/appcast.xml"
              && Data(base64Encoded: info["SUPublicEDKey"] as? String ?? "")?.count == 32,
              "Use the stable GitHub release feed and a Sparkle public key")
        check(["SURequireSignedFeed", "SURequireFeedBundleIdentifier", "SUVerifyUpdateBeforeExtraction"]
            .allSatisfy { info[$0] as? Bool == true }, "Require a signed feed for this app and verify downloads before extraction")
        check(info["SUEnableAutomaticChecks"] as? Bool == true && info["SUAutomaticallyUpdate"] as? Bool == true,
              "Automatic checks and installation are enabled by default")

        // Build the menu without starting the scheduler or contacting GitHub.
        let updates = Updates()
        let menu = NSMenu()
        updates.addItems(to: menu)
        let manual = menu.item(withTitle: "Check for Updates…")
        check(manual?.target is SPUStandardUpdaterController &&
              manual?.action == #selector(SPUStandardUpdaterController.checkForUpdates(_:)),
              "Sparkle handles manual checks and menu validation")
        let automatic = menu.item(withTitle: "Automatically Check for Updates")
        check(automatic?.target === updates && automatic?.action != nil, "Automatic checks can be changed from the menu")
    }

    @MainActor static func checkRenewal(_ expired: Session, _ config: URLSessionConfiguration) async throws {
        var locked = true
        var saved: Session?
        var exchanges = 0
        let api = Slack(session: expired, config: config) { credentials in
            if locked { throw Problem("Keychain locked") }
            saved = credentials
        }
        Stub.handler = { request in
            if request.url!.lastPathComponent == "oauth.v2.access" {
                exchanges += 1
                return (200, ["ok": true, "access_token": "renewed", "refresh_token": "next", "expires_in": 43200])
            }
            precondition(request.url!.lastPathComponent == "users.profile.get")
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer renewed")
            return (200, ["ok": true, "profile": JSON()])
        }
        await mustFail({ _ = try await api.profile() }, "Keychain lock interrupts renewal")
        await mustFail({ _ = try await api.profile() }, "A locked Keychain blocks profile requests")
        check(exchanges == 1 && saved == nil, "Do not exchange a spent refresh token during retries")
        locked = false
        _ = try await api.profile()
        check(exchanges == 1 && saved?.refresh == "next" && api.session?.access == "renewed",
              "Save and use the pending rotation as soon as Keychain unlocks")
    }

    @MainActor static func checkPhotoOwnership(_ song: Song, _ cover: Data) async throws {
        let original = Data([1])
        let client = FakeSlack()
        var disk = SyncState(account: "T1/U1", choices: Preferences(title: true, art: true), started: true)
        let sync = Sync(client: client, state: disk) { disk = $0 }
        _ = try await sync.update(song: song, cover: cover) { true }
        client.onStatus = { client.avatar = "manual" }
        _ = try await sync.update(song: nil, cover: nil) { true }
        client.onStatus = nil
        check(client.avatar == "manual" && client.photos == [cover] && !disk.choices.art && disk.backup == nil,
              "A photo edited during the status request survives restoration")

        let artOnly = Preferences(title: false, art: true)
        for code in ["fatal_error", "internal_error", "unknown_error"] {
            let partial = FakeSlack()
            partial.photoError = .rejected(code)
            let retry = Sync(client: partial, state: SyncState(account: "T1/U1", choices: artOnly, started: true)) { disk = $0 }
            await mustFail({ _ = try await retry.update(song: song, cover: cover) { true } }, "Surface \(code) after upload")
            check(disk.backup?.pending == true && disk.backup?.original == original, "Preserve original after \(code)")
            partial.photoError = nil
            let restart = Sync(client: partial, state: disk) { disk = $0 }
            await mustFail({ _ = try await restart.update(song: nil, cover: nil) { true } }, "No automatic overwrite after \(code)")
            try await restart.resolvePhoto(restore: true)
            check(partial.photos == [cover, original] && !disk.needsRestore, "Manual restore after \(code)")
        }

        let retry = FakeSlack()
        retry.photoError = .rateLimited
        let artworkSync = Sync(client: retry, state: SyncState(account: "T1/U1", choices: artOnly, started: true)) { disk = $0 }
        await mustFail({ _ = try await artworkSync.update(song: song, cover: cover) { true } }, "Surface photo rate limit")
        check(disk.backup?.pending == false && retry.photos.isEmpty, "Known rejection can safely retry")
        retry.photoError = nil
        retry.omitPhotoHash = true
        retry.currentImage = Music.jpeg(cover)!
        _ = try await artworkSync.update(song: song, cover: cover) { true }
        check(disk.backup?.uploaded == retry.avatar && disk.backup?.pending == false,
              "Verify recompressed artwork when Slack omits the hash")
        _ = try await artworkSync.update(song: nil, cover: nil) { true }
        check(retry.photos == [cover, original], "Verified artwork restores the original")

        let manual = FakeSlack()
        manual.omitPhotoHash = true
        let changed = Sync(client: manual, state: SyncState(account: "T1/U1", choices: artOnly, started: true)) { disk = $0 }
        let different = Music.jpeg(try Data(contentsOf: URL(fileURLWithPath: "assets/Sorbet.png")))!
        manual.onUpload = { manual.currentImage = different }
        await mustFail({ _ = try await changed.update(song: song, cover: cover) { true } }, "Reject unrelated photo readback")
        manual.onUpload = nil
        check(disk.backup?.pending == true && disk.backup?.uploaded == nil && disk.backup?.original == original,
              "Do not claim a manual avatar as uploaded artwork")
        try await changed.resolvePhoto(restore: false)
        check(manual.photos == [cover] && !disk.needsRestore && !disk.choices.art, "Keep the unverified photo on request")
    }

    @MainActor static func checkBackupPersistence(_ track: Song, _ artwork: Data) async throws {
        let client = FakeSlack()
        var disk = SyncState(account: "T1/U1", choices: Preferences(title: false, art: true), started: true)
        var writable = false
        let sync = Sync(client: client, state: disk) { next in
            guard writable else { throw CocoaError(.fileWriteOutOfSpace) }
            disk = next
        }
        @MainActor func upload() async throws {
            _ = try await sync.update(song: track, cover: artwork) { true }
        }
        await mustFail({ try await upload() }, "Report an unwritable photo backup")
        check(client.photos.isEmpty && sync.state.backup == nil && disk.backup == nil,
              "A failed backup never uploads or asks to resolve a nonexistent change")
        writable = true
        client.timeout = true
        await mustFail({ try await upload() }, "Retry after storage recovers can reach Slack")
        writable = false
        await mustFail({ try await sync.resolvePhoto(restore: false) }, "Report an unwritable recovery decision")
        check(sync.state.backup?.pending == true && disk.backup?.pending == true,
              "Keep the pending backup until the decision is saved")
        writable = true
        try await sync.resolvePhoto(restore: false)
        check(!disk.needsRestore && !disk.choices.art && client.photos == [artwork],
              "Retrying Keep Current Photo commits the decision without another upload")
    }
}
