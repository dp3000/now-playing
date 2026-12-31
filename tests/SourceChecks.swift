import AppKit

@MainActor
func checkSources() async throws {
    let suite = "SourceChecks.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let descriptor = NSAppleEventDescriptor.list()
    let fields: [NSAppleEventDescriptor] = [
        .init(string: "Echo"), .init(string: "A band"), .init(string: "Album"),
        .init(double: 12.5), .init(double: 188_500), .init(boolean: true), .init(boolean: false)
    ]
    for (i, value) in fields.enumerated() { descriptor.insert(value, at: i + 1) }
    let song = ScriptPlayer.decode(descriptor, durationScale: Spotify.durationScale)!
    check(song.position == 12.5 && song.duration == 188.5 && song.playing && song.artist == "A band",
          "Spotify position and millisecond duration normalize to seconds")
    check(ScriptPlayer.decode(NSAppleEventDescriptor.list()) == nil &&
          Spotify.artworkURL("https://i.scdn.co/image/demo") != nil &&
          Spotify.artworkURL("http://i.scdn.co/image/demo") == nil &&
          Spotify.artworkURL("https://i.scdn.co.evil.example/image/demo") == nil &&
          Spotify.artworkURL("https://i.scdn.co@evil.example/image/demo") == nil,
          "Empty player data stays idle and only Spotify CDN artwork is accepted")

    var apple: Playback? = song
    var denied = false
    var spotifyReads = 0
    var requested = 0
    var music = Music.source
    var spotify = Spotify.source
    var podcasts = Podcasts.source
    music.read = {
        if denied { throw Problem("Denied") }
        return apple
    }
    spotify.read = { spotifyReads += 1; return song }
    spotify.cover = { _ in Data([2]) }
    podcasts.requestAccess = { requested += 1 }
    podcasts.read = { song }
    podcasts.cover = { _ in Data([3]) }
    let all = [music, spotify, podcasts]
    let players = PlaybackSources(all: all, defaults: defaults)
    var changes = 0
    players.onChange = { changes += 1 }
    let notification = spotify.notification!
    check(players.enabled == [Music.id] && !players.handles(notification) && requested == 0,
          "New installations and upgrades keep just Apple Music selected")
    check(try await players.playing()?.sourceID == Music.id && spotifyReads == 0, "Never poll disabled sources")
    players.setEnabled(true, for: Spotify.id)
    check(try await players.playing()?.sourceID == Music.id && spotifyReads == 0 && players.handles(notification),
          "First active player wins without reading lower-priority sources")
    apple = Playback(title: "Paused", artist: "", album: "", position: nil, duration: nil, playing: false)
    let current = try await players.playing()!
    check(current.sourceID == Spotify.id && current.statusEmoji == ":notes:", "Paused Music yields to Spotify")
    check(try await players.cover(current) == Data([2]), "Only the selected adapter resolves artwork")
    denied = true
    check(try await players.playing() == current, "A denied player doesn't block another player")
    players.setEnabled(false, for: Spotify.id)
    await mustFail({ _ = try await players.playback() }, "Surface permission errors if nothing else plays")
    check(try await players.cover(current) == nil, "A disabled source cannot perform a late artwork lookup")
    denied = false
    let paused = try await players.playback()
    check(paused?.playing == false && paused?.sourceID == Music.id, "Preserve a paused session for history")
    players.setEnabled(true, for: Podcasts.id)
    players.setEnabled(true, for: Podcasts.id)
    let episode = try await players.playing()!
    let restored = PlaybackSources(all: all, defaults: defaults)
    check(episode.sourceID == Podcasts.id && requested == 1 && changes == 3 && restored.enabled == players.enabled,
          "Podcast access is requested once on explicit opt-in and never on restoration")
    players.setEnabled(false, for: Podcasts.id)
    players.setEnabled(false, for: Music.id)
    let empty = PlaybackSources(all: all, defaults: defaults)
    check(try await empty.playback() == nil && empty.enabled.isEmpty, "Selecting no sources survives relaunch")

    var selectionChanged: (() -> Void)?
    spotify.read = { selectionChanged?(); return song }
    spotify.cover = { _ in selectionChanged?(); return Data([1]) }
    let concurrent = PlaybackSources(all: [spotify], defaults: defaults)
    selectionChanged = { [weak concurrent] in concurrent?.setEnabled(false, for: Spotify.id) }
    concurrent.setEnabled(true, for: Spotify.id)
    await mustFail({ _ = try await concurrent.playback() }, "Discard a read if its source was deselected mid-request")
    concurrent.setEnabled(true, for: Spotify.id)
    check(try await concurrent.cover(current) == nil, "Discard artwork after a source change")

    let old = Data(#"{"completed":[{"day":"2026-01-01","hour":1,"title":"Echo","artist":"A band","seconds":32}]}"#.utf8)
    let legacy = try JSONDecoder().decode(ListeningHistory.self, from: old)
    check(legacy.plays.first?.sourceID == Music.id && legacy.plays.first?.qualifiedAt == nil,
          "Old recaps decode as Apple Music without inventing exact timestamps")
    var history = ListeningHistory()
    let base = Date(timeIntervalSince1970: 1_800_000_000)
    for (offset, player) in [(0, Music.id), (30, Music.id), (40, Spotify.id), (70, Spotify.id), (80, Spotify.id)] {
        let sample = Playback(title: "Echo", artist: "A band", album: "", position: nil, duration: nil,
                              playing: true, source: player)
        history.observe(sample, at: base.addingTimeInterval(Double(offset)), calendar: .current)
    }
    let persisted = try JSONDecoder().decode(ListeningHistory.self, from: JSONEncoder().encode(history))
    check(persisted.plays.map(\.sourceID) == [Music.id, Spotify.id] &&
          persisted.plays.map(\.seconds) == [40, 40] &&
          persisted.plays.map(\.qualifiedAt) == [base.addingTimeInterval(30), base.addingTimeInterval(70)] &&
          persisted.plays.last?.startedAt == base.addingTimeInterval(40),
          "Identical metadata across sources stays separate and preserves qualification timestamps")

    let client = FakeSlack()
    let sync = Sync(client: client, state: SyncState(account: "test")) { _ in }
    try sync.choose(Preferences(title: true, art: true))
    _ = try await sync.update(song: current, cover: Data([2]), now: base) { true }
    _ = try await sync.update(song: episode, cover: Data([3]), now: base.addingTimeInterval(20)) { true }
    check(client.statuses.map(\.emoji) == [":notes:", ":studio_microphone:"] &&
          client.photos == [Data([2]), Data([3])] && client.originals == 1,
          "A source switch with the same title updates Slack emoji and artwork with one backup")
    _ = try await sync.update(song: nil, cover: nil, now: base.addingTimeInterval(40)) { true }
    check(client.statusValue == .empty && !sync.state.needsRestore, "Stopping Podcasts restores Slack")
    try await checkPodcastPlayer()
    try await checkInterruptions(defaults: defaults, sample: song)
    try await checkArtworkRace(defaults: defaults, sample: song)
}

private func checkPodcastPlayer() async throws {
    struct Control: PodcastControl {
        var identifier = ""
        var label: String?
        var children: [Control] = []
    }
    let prefix = "podcasts.miniPlayer."
    func player(_ state: String, _ titles: [String]) -> Control {
        let metadata = [Control(identifier: prefix + "artwork", label: "Mini Player Artwork")]
            + titles.map { Control(label: $0) }
            + [Control(identifier: prefix + "subtitle", label: "January 2"),
               Control(identifier: prefix + "playbackSlider", label: "Track position")]
        let region = Control(identifier: prefix + "metadataRegion[state=populated]", children: metadata)
        return Control(identifier: prefix + "contentView[viewState=mini,isPlaying=\(state)]", children: [region])
    }
    let library = Control(identifier: "podcasts.listen", children: [player("true", ["Library title"])])
    let window = Control(identifier: "SceneWindow", children: [
        Control(children: [library, player("true", ["  Episode 7\n"])])
    ])
    let episode = try Podcasts.playback(in: [window])
    check(episode?.title == "Episode 7" && episode?.playing == true, "Read only the playing mini player title")
    let paused = try Podcasts.playback(in: [player("false", ["Paused"])])
    check(paused?.title == "Paused" && paused?.playing == false, "A paused episode retains its session without sharing")
    check(try Podcasts.playback(in: [player("false", [])]) == nil, "An empty, idle podcast player has no title")
    for invalid in [Control(children: [library]), player("unknown", ["Title"]),
                    player("true", [" "]), player("true", ["A", "B"])] {
        await mustFail({ _ = try Podcasts.playback(in: [invalid]) }, "Reject missing or ambiguous player metadata")
    }

    let title = "Sample"
    let artwork = "https://is1.mzstatic.com/600x600bb.jpg"
    let match: JSON = ["kind": "podcast-episode", "trackName": title, "artworkUrl600": artwork]
    let unrelated: JSON = ["kind": "song", "trackName": title, "artworkUrl100": artwork]
    let unsafe: JSON = ["kind": "podcast-episode", "trackName": title, "artworkUrl600": "https://example.org/art"]
    check(Podcasts.artworkURL(in: [unrelated, match], title: title)?.absoluteString == artwork,
          "Choose the exact podcast episode from Apple's catalog")
    check(Podcasts.artworkURL(in: [match], title: "Other") == nil &&
          Podcasts.artworkURL(in: [match, match], title: title) == nil &&
          Podcasts.artworkURL(in: [unsafe], title: title) == nil,
          "Skip unrelated, ambiguous and non-Apple podcast artwork")
}

@MainActor
private func checkInterruptions(defaults: UserDefaults, sample: Playback) async throws {
    let missing = ScriptPlayer(id: "org.example.absent-\(UUID().uuidString)", name: "Missing")
    check(try missing.playback() == nil, "Missing apps are idle without launching or requesting Automation")
    func paused(_ title: String) -> Playback {
        Playback(title: title, artist: "", album: "", position: 0, duration: 180, playing: false)
    }
    var apple = Music.source
    apple.read = { paused("Other") }
    var spotify = Spotify.source
    var current = sample
    spotify.read = { current }
    let sources = PlaybackSources(all: [apple, spotify], defaults: defaults)
    sources.setEnabled(true, for: Music.id)
    sources.setEnabled(true, for: Spotify.id)
    _ = try await sources.playback()
    current = paused(sample.title)
    check(try await sources.playback()?.sourceID == Spotify.id, "Simultaneous pauses retain the most recent active player")

    var deniedPodcasts = Podcasts.source
    deniedPodcasts.read = { throw Problem("Denied") }
    deniedPodcasts.requestAccess = nil
    let partial = PlaybackSources(all: [spotify, deniedPodcasts], defaults: defaults)
    partial.setEnabled(true, for: Podcasts.id)
    var pausedHistory = ListeningHistory()
    let began = Date()
    for seconds in [0.0, 20, 30] {
        current = Playback(title: "Song", artist: "Band", album: "", position: seconds, duration: 180,
                           playing: seconds < 30)
        var warning: String?
        let reading = try await partial.playback { warning = $0.localizedDescription }
        pausedHistory.observe(reading, at: began.addingTimeInterval(seconds), calendar: .current)
        if seconds == 30 {
            check(warning == "Denied" && pausedHistory.plays.first?.seconds == 30,
                  "A healthy player's final pause qualifies despite another player's permission error")
        }
    }
    await mustFail({ _ = try await partial.playing() }, "Slack still receives the source error on pause")
    check(try await sources.playing() == nil, "No paused player is shared with Slack")

    let start = Date(timeIntervalSince1970: 1_800_000_000)
    var history = ListeningHistory()
    func observe(_ seconds: Double, _ position: Double, playing: Bool = true) {
        let item = Playback(title: "Paused at start", artist: "", album: "", position: position,
                            duration: 180, playing: playing, source: Spotify.id)
        history.observe(item, at: start.addingTimeInterval(seconds), calendar: .current)
    }
    observe(0, 0)
    observe(30, 0, playing: false)
    observe(40, 0)
    observe(55, 15)
    history.suspend()
    observe(90, 50)
    check(history.plays.isEmpty, "Pausing at zero and a short sleep never count as playback")
    observe(105, 65)
    check(history.plays.map(\.seconds) == [30], "Resume the interrupted track without splitting or charging sleep")
}

// Exercise the actual Model with ephemeral, synthetic credentials and intercepted
// requests. Both permission loss and a failed cover can race the end of a track.
@MainActor
private func checkArtworkRace(defaults: UserDefaults, sample: Playback) async throws {
    final class Memory: SecretStore {
        var data: Data?
        func read() throws -> Data? { data }
        func write(_ data: Data) throws { self.data = data }
        func delete() throws { data = nil }
    }
    let session = try Session(response: [
        "team": ["id":"team"], "authed_user": ["id":"listener", "access_token":"fake",
                                                "refresh_token":"fake", "expires_in":43200] as JSON
    ])
    let status = Status.music("Prior", now: Int(Date().timeIntervalSince1970))
    let profile: JSON = ["avatar_hash":"cover", "status_text":status.title,
                         "status_emoji":status.emoji, "status_expiration":status.expires]
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [Stub.self]
    let previous = Stub.handler
    defer { Stub.handler = previous }
    Stub.handler = { request in
        switch request.url?.lastPathComponent {
        case "auth.test": return (200, ["ok":true, "team_id":"team", "user_id":"listener"])
        case "users.profile.get": return (200, ["ok":true, "profile":profile])
        case "users.profile.set", "users.deletePhoto": return (200, ["ok":true])
        default: fatalError("Unexpected Slack request")
        }
    }
    enum Event: CaseIterable { case denied, ended, sleep }
    for event in Event.allCases {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalStore(directory: directory, secrets: Memory())
        try store.confirm(session)
        let backup = Backup(original: nil, initial: "default", uploaded: "cover", cover: "hash")
        try store.save(SyncState(account: session.account, started: true, status: status, backup: backup))
        var interrupted = false
        var player = Spotify.source
        weak var active: Model?
        player.read = {
            if interrupted && event == .denied { throw Problem("Access denied") }
            return interrupted ? nil : sample
        }
        player.cover = { _ in
            interrupted = true
            if event == .ended { throw URLError(.timedOut) }
            if event == .sleep { active?.suspendPlayback() }
            return Data([1])
        }
        let sources = PlaybackSources(all: [player], defaults: defaults)
        sources.setEnabled(true, for: player.id)
        let model = Model(store: store, config: config, sources: sources)
        active = model
        model.apply(Preferences(title: true, art: true))
        for _ in 0..<300 where model.busy { try await Task.sleep(nanoseconds: 10_000_000) }
        check(interrupted && !model.busy && model.song == nil, "Discard the stale title after \(event) during artwork lookup")
        let saved = try store.load().state!
        if event == .sleep {
            check(saved.status == status && saved.backup?.uploaded == "cover", "Sleep suppresses in-flight profile updates")
            model.apply(Preferences(title: false, art: false))
            for _ in 0..<300 where model.busy { try await Task.sleep(nanoseconds: 10_000_000) }
        }
        check(try store.load().state?.needsRestore == false, "Restore the original Slack profile after \(event)")
        if event == .denied { check(model.error == "Access denied", "Surface lost access after restoring Slack") }
    }
}
