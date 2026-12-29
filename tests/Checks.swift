import Foundation
import ImageIO
import QuartzCore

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
        checkMenuBar()
        checkBeatMeter()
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

    @MainActor static func checkMenuBar() {
        func icon(_ playing: Bool, syncing: Bool = true, error: String? = nil, reduced: Bool = false) -> MenuBarIcon {
            MenuBarIcon(playing: playing, syncing: syncing, error: error, reduceMotion: reduced)
        }
        check(icon(true) == .animated && icon(false) == .idle && icon(true, syncing: false) == .idle,
              "Animate only during playback with sync enabled")
        check(icon(true, reduced: true) == .idle && icon(true, error: "Offline") == .warning("Offline"),
              "Reduce Motion and warnings take priority over animation")
        check(MenuBarIcon.playbackHint("Playing") == true && MenuBarIcon.playbackHint("Paused") == false &&
              MenuBarIcon.playbackHint("Stopped") == false && MenuBarIcon.playbackHint(nil) == nil,
              "Music notifications distinguish playback, pause, stop and missing state")
        let layer = Equalizer.makeLayer()
        let bars = layer.sublayers ?? []
        let levels = BeatMeter.Levels(0, 0.25, 0.5, 0.75, 1, 0, 0, 0)
        let next = Equalizer.apply(levels, previous: .zero, to: layer)
        check(bars.count == 5 && Set(bars.map { $0.bounds.height }).count == 5 && bars.allSatisfy {
            $0.animationKeys() == nil && $0.bounds.height >= $0.bounds.width && $0.frame.maxY <= layer.bounds.height
        }, "Five independent bar heights follow audio without canned animations")
        let falling = Equalizer.apply(.zero, previous: next, to: layer)
        check(falling[4] > 0 && falling[4] < next[4], "Smooth release between audio peaks")
    }

    static func checkBeatMeter() {
        func tone(_ hz: Double, _ rate: Int) -> [Float] {
            (0..<(rate / 100)).map { Float(0.3 * sin(2 * Double.pi * hz * Double($0) / Double(rate))) }
        }
        for rate in [44100, 48000] {
            let silence = [Float](repeating: 0, count: rate / 100)
            var meter = BeatMeter(sampleRate: Double(rate))
            check(silence.withUnsafeBufferPointer { meter.consume($0) } == .zero, "Silence stays still at \(rate) Hz")
            let kick = tone(100, rate)
            let hits = [0, 24, 73, 91, 158]
            var detected = [Int]()
            for index in 0..<230 {
                let signal = hits.contains(index) ? kick : silence
                let value = signal.withUnsafeBufferPointer { meter.consume($0) }!
                if value[0] > 0.85 { detected.append(index) }
            }
            check(detected == hits, "Bass hits follow irregular timing within 10 ms at \(rate) Hz")
            for (band, frequency) in [75.0, 240, 800, 2500, 8000].enumerated() {
                var analyzer = BeatMeter(sampleRate: Double(rate))
                let samples = tone(frequency, rate)
                let response = samples.withUnsafeBufferPointer { analyzer.consume($0) }!
                check(response[band] == response.max() && response[band] > 0.85,
                      "Band \(band + 1) responds to \(Int(frequency)) Hz at \(rate) Hz")
            }
            var fragmented = BeatMeter(sampleRate: Double(rate))
            let first = Array(kick.prefix(91)).withUnsafeBufferPointer { fragmented.consume($0) }
            let last = Array(kick.dropFirst(91)).withUnsafeBufferPointer { fragmented.consume($0) }
            check(first == nil && (last?[0] ?? 0) > 0.85, "Analyze split audio buffers without losing attacks")
            let tail = (kick + silence + silence).withUnsafeBufferPointer { fragmented.consume($0) }
            check((tail?[0] ?? 0) > 0.85, "Preserve peaks inside a long buffer")
        }

        // An off-beat midrange tone followed by decaying kicks at two tempos.
        // The tone must not suppress the first kick or trigger a second pulse on its tail.
        let times = [0.10, 0.57, 1.04, 1.51, 1.98, 2.45, 2.92, 3.39, 3.80, 4.21, 4.62, 5.03]
        var mixed = BeatMeter(sampleRate: 48000)
        var previous: Float = 0
        var measured: [Double] = []
        for start in stride(from: 0, to: 48000 * 6, by: 512) {
            let samples: [Float] = (start..<(start + 512)).map { frame in
                let t = Double(frame) / 48000
                let dt = t - (times.last { $0 <= t } ?? -1)
                let kick = 0.65 * exp(-dt * 19) * sin(2 * .pi * 74 * dt)
                return Float(kick + (t < 5.25 ? 0.07 * sin(2 * .pi * 720 * t) : 0))
            }
            if let level = samples.withUnsafeBufferPointer({ mixed.consume($0) })?[0] {
                if level > 0.8 && previous <= 0.8 { measured.append(Double(start + 512) / 48000) }
                previous = level
            }
        }
        check(measured.count == times.count && zip(measured, times).allSatisfy { abs($0 - $1) < 0.033 }
              && previous < 0.01, "Tempo change without missed beats or double triggers, then silence")
    }
}
