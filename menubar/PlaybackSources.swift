import Foundation

/// One adapter for both listening history and live Slack sync. The ID is also
/// stored on disk, so keep it stable even when renaming a player.
struct PlaybackSource: Identifiable {
    let id: String
    let name: String
    let symbol: String
    let detail: String
    var notification: Notification.Name?
    var settingsURL: URL?
    var requestAccess: (@MainActor () -> Void)?
    var statusEmoji = ":notes:"
    var read: @MainActor () async throws -> Playback?
    var cover: @MainActor (Song) async throws -> Data? = { _ in nil }
}

@MainActor
final class PlaybackSources: ObservableObject {
    // Priority follows the order shown in the app. Opt-ins don't change when a
    // maintainer registers a new adapter.
    static let shared = PlaybackSources(all: [Music.source, Spotify.source, Podcasts.source])

    let all: [PlaybackSource]
    @Published private(set) var enabled: Set<String>
    var onChange: (() -> Void)?
    private let defaults: UserDefaults
    private static let key = "enabledPlaybackSources"
    private var revision = 0
    private var lastActiveID: String?

    init(all: [PlaybackSource], defaults: UserDefaults = .standard) {
        self.all = all
        self.defaults = defaults
        let saved = defaults.stringArray(forKey: Self.key) ?? [Music.id]
        enabled = Set(saved).intersection(all.map(\.id))
    }

    func setEnabled(_ value: Bool, for id: String) {
        guard enabled.contains(id) != value, let source = all.first(where: { $0.id == id }) else { return }
        revision += 1
        if value { enabled.insert(id) } else { enabled.remove(id) }
        defaults.set(enabled.sorted(), forKey: Self.key)
        if value { source.requestAccess?() }
        onChange?()
    }

    func handles(_ notification: Notification.Name) -> Bool {
        all.contains { enabled.contains($0.id) && $0.notification == notification }
    }

    /// One active player wins. A paused or unreadable app must not hide the
    /// next one. Retain paused state when idle, so rejoins don't split a play.
    func playback(onPartialFailure: ((Error) -> Void)? = nil) async throws -> Playback? {
        let version = revision
        var paused: Playback?
        var failure: Error?
        for source in all where enabled.contains(source.id) {
            try Task.checkCancellation()
            guard version == revision else { throw CancellationError() }
            do {
                guard var sample = try await source.read() else { continue }
                try Task.checkCancellation()
                guard version == revision else { throw CancellationError() }
                sample.source = source.id
                if sample.playing {
                    lastActiveID = source.id
                    return sample
                }
                if paused == nil || source.id == lastActiveID { paused = sample }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if failure == nil { failure = error }
            }
        }
        guard version == revision else { throw CancellationError() }
        if let failure {
            // History can use the last player's pause while displaying the other
            // player's error. Slack still needs a failed read to restore promptly.
            guard let paused, paused.sourceID == lastActiveID || lastActiveID == nil,
                  let onPartialFailure else { throw failure }
            onPartialFailure(failure)
        }
        return paused
    }

    func playing() async throws -> Song? {
        guard let sample = try await playback(), sample.playing,
              let source = all.first(where: { $0.id == sample.sourceID }) else { return nil }
        return Song(title: sample.title, artist: sample.artist, album: sample.album, stream: sample.stream == true,
                    sourceID: source.id, statusEmoji: source.statusEmoji)
    }

    func cover(_ song: Song) async throws -> Data? {
        guard enabled.contains(song.sourceID), let source = all.first(where: { $0.id == song.sourceID }) else {
            return nil
        }
        let version = revision
        let image = try await source.cover(song)
        return version == revision ? image : nil
    }
}
