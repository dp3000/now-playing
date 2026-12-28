// Shared state for the menu bar title, the popover, and the right-click menu.

import Cocoa

let supportDir = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/now-playing")
let stateURL = supportDir.appendingPathComponent("state.json")
let configURL = supportDir.appendingPathComponent("config.json")
let logPath = NSString(string: "~/Library/Logs/now-playing.log").expandingTildeInPath
let syncAgent = "gui/\(getuid())/com.\(NSUserName()).now-playing"

struct SyncTarget: Identifiable {
    static let names = ["slack", "slack-tab", "slack-photo", "github", "x-tab"]
    let name: String
    let enabled: Bool
    let note: String
    var id: String { name }
    var menuTitle: String {
        switch name {
        case "slack": return "Slack Status (App)"
        case "slack-tab": return "Slack Status (Chrome)"
        case "slack-photo": return "Album Art as Slack Photo"
        case "github": return "GitHub Status"
        case "x-tab": return "X Profile"
        default: return label
        }
    }
    var label: String {
        switch name {
        case "x-tab": return "X profile"
        case "github": return "GitHub"
        case "slack-tab": return "Slack (tab)"
        case "slack-photo": return "Slack photo"
        default: return name.capitalized
        }
    }
}

func readJSON(_ url: URL) -> [String: Any] {
    guard let data = try? Data(contentsOf: url),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
    return obj
}

final class NowPlayingModel: ObservableObject {
    @Published var snapshot: PlayerSnapshot?
    @Published var artwork: NSImage?
    @Published var lyrics: Lyrics = .off
    @Published private(set) var targets: [SyncTarget] = []
    @Published private(set) var pendingTarget: SyncTarget?
    var outputs: [SyncTarget] { targets.filter(\.enabled) }
    @Published var now = Date()  // ticks while the popover or lyrics window is open; drives position + highlight
    @Published var lyricsOnTop: Bool = UserDefaults.standard.bool(forKey: "lyricsOnTop") {
        didSet { UserDefaults.standard.set(lyricsOnTop, forKey: "lyricsOnTop") }
    }
    var popOut: (() -> Void)?  // opens the lyrics window (set by the app delegate)
    @Published var lyricsEnabled: Bool {
        didSet {
            guard lyricsEnabled != oldValue else { return }
            var config = readJSON(configURL)
            config["lyrics"] = lyricsEnabled
            if let data = try? JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: configURL, options: .atomic)
            }
            lyricsKey = nil
            loadLyrics()
        }
    }

    private var anchor = Date()  // when `snapshot.position` was read
    private var lastPlayer: String?
    private var lyricsKey: String?
    private var artworkKey: String?
    private var timer: Timer?
    private var ticks = 0
    private var viewers = 0  // open popover + lyrics window
    var isOpen: Bool { viewers > 0 }

    init() {
        let cfg = readJSON(configURL)
        lyricsEnabled = cfg["lyrics"] as? Bool ?? false
        reloadTargets()
    }

    var position: Double {
        guard let s = snapshot else { return 0 }
        let elapsed = s.isPlaying ? now.timeIntervalSince(anchor) : 0
        return min(max(s.position + elapsed, 0), s.duration > 0 ? s.duration : .infinity)
    }

    /// Current synced line (shown 0.3s early, so it's up as it's sung) and how much of it has been sung.
    func syncedProgress(_ lines: [LyricLine]) -> (current: Int, fraction: Double) {
        let t = position + 0.3
        guard let cur = lines.lastIndex(where: { $0.time <= t }) else { return (-1, 0) }
        let start = lines[cur].time
        let end = cur + 1 < lines.count ? lines[cur + 1].time : start + 5
        return (cur, min(max((t - start) / max(end - start, 0.5), 0), 1))
    }

    // MARK: viewer lifecycle (popover and lyrics window)

    func opened() {
        viewers += 1
        refresh()
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in self?.tick() }
        }
    }

    func closed() {
        viewers = max(viewers - 1, 0)
        if viewers == 0 {
            timer?.invalidate()
            timer = nil
        }
    }

    private func tick() {
        now = Date()
        ticks += 1
        // Re-read the real position every 5s (drift, seeks from the player), or when the track should have ended.
        if ticks % 50 == 0 || (snapshot.map { $0.duration > 0 && position >= $0.duration - 0.3 } ?? false) {
            refresh()
        }
    }

    // MARK: updates

    /// Warm the lyrics cache without using AppleScript.
    func warmLyrics(for s: PlayerSnapshot) {
        guard lyricsEnabled, !s.title.isEmpty else { return }
        Task { _ = await LyricsFetcher.fetch(title: s.title, artist: s.artist, album: s.album, duration: s.duration) }
    }

    /// A player posted a play/pause/track-change notification.
    func playerNotification(_ player: String, _ info: [AnyHashable: Any]?, snapshot resolved: PlayerSnapshot? = nil) {
        if resolved?.isPlaying == true || info?["Player State"] as? String == "Playing" { lastPlayer = player }
        if isOpen {
            refresh()
        } else if let s = resolved, s.isPlaying {
            warmLyrics(for: s)
        } else if lyricsEnabled, info?["Player State"] as? String == "Playing",
                  let title = info?["Name"] as? String {
            // Warm the lyrics cache (network only — no AppleScript while the popover is closed).
            let artist = info?["Artist"] as? String ?? ""
            let album = info?["Album"] as? String ?? ""
            let ms = (info?["Total Time"] ?? info?["Duration"]) as? Double ?? 0
            Task { _ = await LyricsFetcher.fetch(title: title, artist: artist, album: album, duration: ms / 1000) }
        }
    }

    func refresh() {
        let prev = snapshot
        let prevPos = position
        let nowDate = Date()
        let snaps = Players.all.compactMap(Players.snapshot)
        let s = snaps.first(where: { $0.isPlaying }) ?? snaps.first(where: { $0.player == lastPlayer }) ?? snaps.first
        snapshot = s
        if let s = s, let p = prev, p.trackKey == s.trackKey, s.isStream, s.position == 0 {
            if p.isPlaying && s.isPlaying {
                snapshot?.position = p.position
                now = nowDate
            } else if p.isPlaying && !s.isPlaying {
                snapshot?.position = prevPos
                anchor = nowDate
                now = nowDate
            } else {
                snapshot?.position = p.position
                anchor = nowDate
                now = nowDate
            }
        } else {
            anchor = nowDate
            now = nowDate
        }
        reloadTargets()
        if let s = s {
            lastPlayer = s.player
            if artworkKey != s.trackKey {
                artworkKey = s.trackKey
                artwork = nil
                Players.artwork(s) { [weak self] image in
                    if self?.artworkKey == s.trackKey { self?.artwork = image }
                }
            }
        } else {
            artworkKey = nil
            artwork = nil
        }
        loadLyrics()
    }

    private func loadLyrics() {
        guard lyricsEnabled else { lyrics = .off; lyricsKey = nil; return }
        guard let s = snapshot else { lyrics = .notFound; lyricsKey = nil; return }
        guard lyricsKey != s.trackKey else { return }
        lyricsKey = s.trackKey
        lyrics = .loading
        Task {
            let record = await LyricsFetcher.fetch(title: s.title, artist: s.artist, album: s.album, duration: s.duration)
            await MainActor.run {
                guard self.lyricsKey == s.trackKey else { return }  // track changed meanwhile
                if let synced = record.synced, case let lines = LyricsFetcher.parse(synced), !lines.isEmpty {
                    self.lyrics = .synced(lines, source: "LRCLIB")
                } else if let plain = record.plain, !plain.isEmpty {
                    self.lyrics = .plain(plain, source: "LRCLIB")
                } else if record.instrumental {
                    self.lyrics = .instrumental
                } else if let library = Players.libraryLyrics(s.player) {
                    self.lyrics = .plain(library, source: "Music library")
                } else {
                    self.lyrics = .notFound
                }
            }
        }
    }

    func reloadTargets() {
        // The config is authoritative even before the agent's first tick after a change.
        let enabled = readJSON(configURL)["outputs"] as? [String] ?? []
        let outs = readJSON(stateURL)["outputs"] as? [String: [String: Any]] ?? [:]
        let names = SyncTarget.names + enabled.filter { !SyncTarget.names.contains($0) }
        targets = names.map { name in
            SyncTarget(name: name, enabled: enabled.contains(name),
                       note: outs[name]?["note"] as? String ?? "idle")
        }
    }

    // MARK: controls

    func playPause() {
        guard let s = snapshot else { return }
        Players.playPause(s.player)
        refresh()
    }

    func next() { snapshot.map { Players.next($0.player) } }
    func previous() { snapshot.map { Players.previous($0.player) } }

    func seek(to seconds: Double) {
        guard let s = snapshot else { return }
        Players.seek(s.player, to: seconds)
        snapshot?.position = seconds
        anchor = Date()
        now = anchor
    }

    func setEnabled(_ enabled: Bool, for target: SyncTarget) {
        guard enabled != target.enabled else { return }
        if enabled && target.name == "x-tab" {
            let alert = NSAlert()
            alert.messageText = "Sync your X profile automatically?"
            alert.informativeText = "This publicly changes your photo and header through Chrome. X prohibits website automation and may suspend your account. Changing your photo may also affect verification."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Enable X Profile")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        runTargetCommand(enabled ? "enable" : "disable", for: target)
    }

    func syncNow(_ target: SyncTarget) {
        runTargetCommand("sync", for: target)
    }

    private func runTargetCommand(_ command: String, for target: SyncTarget) {
        guard pendingTarget == nil else { return }
        pendingTarget = target
        let script = supportDir.appendingPathComponent("now_playing.py").path
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let failure = Self.runScript(script, command: command, target: target.name)
            DispatchQueue.main.async { [weak self] in
                self?.pendingTarget = nil
                self?.reloadTargets()
                if let failure {
                    let alert = NSAlert()
                    if command == "enable", self?.outputs.contains(where: { $0.name == target.name }) == true {
                        alert.messageText = "\(target.label) is enabled, but the first sync failed"
                    } else {
                        alert.messageText = "Couldn’t update \(target.label)"
                    }
                    alert.informativeText = failure
                    alert.runModal()
                }
            }
        }
    }

    private static func runScript(_ script: String, command: String, target: String) -> String? {
        let process = Process()
        let errors = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [script, command, target] + (command == "enable" ? ["--sync"] : [])
        process.standardError = errors
        do {
            try process.run()
        } catch {
            return error.localizedDescription
        }
        let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus != 0 else { return nil }
        return message.split(separator: "\n").last.map(String.init) ?? "Check the Now Playing log."
    }

    func syncNow() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = ["kickstart", syncAgent]
        try? p.run()
    }

    func openLog() {
        NSWorkspace.shared.open(URL(fileURLWithPath: logPath))
    }
}
