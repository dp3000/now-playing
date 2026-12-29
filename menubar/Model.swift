import AppKit

@MainActor
final class Model: ObservableObject {
    @Published private(set) var workspace: String?
    @Published private(set) var started = false
    @Published var confirmDisconnect = false
    @Published var confirmRestore = false
    @Published var confirmArt = false
    @Published var choices = Preferences()
    @Published private(set) var waiting = false
    @Published private(set) var connecting = false
    @Published private(set) var reconnect = false
    @Published private(set) var busy = false
    @Published private(set) var error: String?
    @Published private(set) var note = "Waiting for Apple Music"
    @Published private(set) var song: Song?
    @Published var beatStatus: String?
    @Published private(set) var uncertain = false
    @Published private(set) var blocked = false
    var present: (() -> Void)?
    var onQuit: ((Bool) -> Void)?
    private var auth: Authorization?
    private var timeout: Task<Void, Never>?
    private var sync: Sync?
    private let client: Slack
    private var persisted: SyncState?
    private var cachedSong: Song?
    private var cachedCover: Data?
    private var cacheTime = Date.distantPast
    private var pausedAt: Date?
    private var revision = 0
    private var scheduled: Task<Void, Never>?
    private var running = false
    private var queued = false
    private var disconnecting = false
    private var quitting = false

    init() {
        do {
            persisted = try StateFile.load()
            let credentials = try Keychain.load()
            client = Slack(session: credentials)
        } catch {
            client = Slack()
            blocked = true
            self.error = "Couldn’t read your saved connection. Unlock Keychain and reopen the app. Your local backup is untouched."
            return
        }
        if let credentials = client.session {
            if let persisted, persisted.account != credentials.account {
                blocked = true
                error = "The photo backup belongs to a different Slack account. No changes were made."
                return
            }
            attach(credentials)
        } else if persisted?.needsRestore == true {
            reconnect = true
            error = "Reconnect to your previous Slack account to restore your profile."
        }
    }

    private func attach(_ session: Session) {
        let state = sync?.state ?? persisted ?? SyncState(account: session.account)
        sync = Sync(client: client, state: state)
        workspace = session.workspace
        started = state.started
        choices = state.choices
        reconnect = false
        refresh()
    }

    func connect() {
        guard !blocked, !waiting, !running, !connecting else { return }
        error = nil
        let request = Authorization()
        auth = request
        waiting = true
        guard NSWorkspace.shared.open(request.url) else {
            cancel()
            error = "Couldn’t open your browser. Check your default browser and try again."
            return
        }
        timeout = Task {
            try? await Task.sleep(nanoseconds: 300_000_000_000)
            guard !Task.isCancelled else { return }
            cancel()
            error = "Sign-in timed out. Connect again when you’re ready."
        }
    }

    func cancel() {
        timeout?.cancel()
        timeout = nil
        auth = nil
        waiting = false
    }

    func callback(_ url: URL) {
        guard let auth else { return }
        do {
            guard let params = try auth.exchange(for: url) else { return }
            cancel()
            connecting = true
            present?()
            Task {
                defer {
                    connecting = false
                    present?()
                    if quitting { enqueue() }
                }
                do {
                    try await client.connect(params, expected: sync?.state.account ?? persisted?.account)
                    if let session = client.session { attach(session) }
                } catch { report(error) }
            }
        } catch {
            cancel()
            report(error)
            present?()
        }
    }

    func apply(_ preferences: Preferences) {
        guard let sync, !busy, !uncertain else { return }
        do {
            try sync.choose(preferences)
            choices = preferences
            started = true
            busy = true
            refresh()
        } catch { report(error) }
    }

    func disconnect() {
        guard !busy, !uncertain else { return }
        cancel()
        disconnecting = true
        busy = true
        refresh()
    }

    func quit() {
        cancel()
        quitting = true
        busy = true
        if !connecting { refresh() }
    }

    func resolve(restore: Bool) {
        guard let sync, !running, !busy else { return }
        running = true
        busy = true
        Task {
            do {
                try await sync.resolvePhoto(restore: restore)
                choices = sync.state.choices
                uncertain = false
                error = nil
            } catch { report(error) }
            running = false
            busy = quitting
            refresh()
        }
    }

    func refresh(afterChange: Bool = false) {
        revision += 1
        scheduled?.cancel()
        if afterChange && !busy {
            scheduled = Task {
                try? await Task.sleep(nanoseconds: 1_350_000_000)
                if !Task.isCancelled { enqueue() }
            }
        } else { enqueue() }
    }

    func tick() {
        if started && !running && !reconnect && !uncertain && (choices.active || sync?.state.needsRestore == true) {
            enqueue()
        }
    }

    private func enqueue() {
        queued = true
        guard !running else { return }
        running = true
        Task {
            while queued {
                queued = false
                if disconnecting || quitting {
                    await stop()
                    break
                }
                guard started, let sync, !reconnect, !uncertain else { break }
                let version = revision
                do {
                    try await synchronize(sync, version: version)
                    if version == revision { error = nil }
                } catch { report(error) }
                choices = sync.state.choices
                uncertain = sync.state.backup?.pending == true && error != nil
                if uncertain { present?() }
            }
            running = false
            busy = false
        }
    }

    private func report(_ issue: Error) {
        if case SlackError.reconnect = issue { reconnect = true }
        error = issue is URLError ? "Can’t reach Slack or Apple Music. Check your internet connection." : issue.localizedDescription
    }

    private func synchronize(_ sync: Sync, version: Int) async throws {
        let enabled = sync.state.choices
        let track: Song?
        var issue: Error?
        do { track = enabled.active ? try Music.playing() : nil }
        catch { track = nil; issue = error }
        song = track
        var artwork: Data?
        if enabled.art, let track {
            if cachedSong != track || (cachedCover == nil && Date().timeIntervalSince(cacheTime) > 180) {
                do {
                    let image = try await Music.cover(track)
                    guard revision == version, try Music.playing() == track else {
                        if version == revision { refresh(afterChange: true) }
                        return
                    }
                    cachedSong = track
                    cachedCover = image
                    cacheTime = Date()
                } catch { issue = error }
            }
            if cachedSong == track { artwork = cachedCover }
        } else {
            cachedSong = nil
            cachedCover = nil
        }
        guard version == revision else { return }
        if track == nil && enabled.active && sync.state.needsRestore && issue == nil && !busy {
            if pausedAt == nil { pausedAt = Date() }
            if Date().timeIntervalSince(pausedAt!) < 12 { note = "Paused. Restoring your profile shortly."; return }
        }
        pausedAt = nil
        note = try await sync.update(song: track, cover: artwork) { self.revision == version }
        if !enabled.active { note = "Sync is off" }
        if let issue { throw issue }
    }

    private func stop() async {
        var success = true
        do {
            if let sync {
                if disconnecting { try sync.choose(Preferences(title: false, art: false)) }
                if sync.state.needsRestore {
                    _ = try await sync.update(song: nil, cover: nil) { true }
                }
                if disconnecting {
                    try await client.disconnect()
                    try StateFile.remove()
                    self.sync = nil
                    persisted = nil
                    started = false
                    workspace = nil
                    reconnect = false
                    song = nil
                    choices = Preferences()
                    error = nil
                    cachedCover = nil
                    cachedSong = nil
                }
            }
        } catch {
            report(error)
            success = false
            if let sync {
                choices = sync.state.choices
                uncertain = sync.state.backup?.pending == true
            }
            note = "Restore pending"
            present?()
        }
        let leaving = quitting
        quitting = false
        disconnecting = false
        queued = false
        if leaving { onQuit?(success) }
    }

}
