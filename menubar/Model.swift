import AppKit

@MainActor
final class Model: ObservableObject {
    @Published private(set) var workspace: String?
    @Published private(set) var started = false
    @Published var confirmErase = false
    @Published private(set) var notice: String?
    @Published var confirmDisconnect = false
    @Published var confirmRestore = false
    @Published var confirmArt = false
    @Published var choices = Preferences()
    @Published private(set) var waiting = false
    @Published private(set) var connecting = false
    @Published private(set) var reconnect = false
    @Published private(set) var busy = false
    @Published private(set) var error: String?
    @Published private(set) var note = "Waiting for playback"
    @Published private(set) var song: Song?
    @Published private(set) var uncertain = false
    @Published private(set) var blocked = false
    var present: (() -> Void)?
    var onQuit: ((Bool) -> Void)?
    private var auth: Authorization?
    private var timeout: Task<Void, Never>?
    private var sync: Sync?
    private let store: LocalStore
    private let config: URLSessionConfiguration
    private let sources: PlaybackSources
    private var client: Slack
    private var nextCheck = Date.distantPast
    private var nextLoad = Date.distantPast
    private var eraseRequested = false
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

    init(store: LocalStore = LocalStore(), config: URLSessionConfiguration = .ephemeral,
         sources: PlaybackSources? = nil) {
        self.sources = sources ?? .shared
        self.store = store
        self.config = config
        client = Slack(config: config, checkAccess: store.checkAccess, save: store.confirm)
        loadConnection()
    }

    private func loadConnection() {
        nextLoad = store.now().addingTimeInterval(300)
        do {
            let saved = try store.load()
            blocked = false
            error = nil
            persisted = saved.state
            if let credentials = saved.session {
                if let persisted, persisted.account != credentials.account {
                    blocked = true
                    error = "The photo backup belongs to a different Slack account. No changes were made."
                    return
                }
                client = Slack(session: credentials, config: config, checkAccess: store.checkAccess, save: store.confirm)
                attach(credentials)
            } else if persisted != nil {
                reconnect = true
                error = "Reconnect to your previous Slack account or delete its local data."
            }
        } catch LocalStore.Failure.expired {
            clearLocalData("Local Slack data expired and was deleted. Check your photo in Slack.")
        } catch {
            blocked = true
            self.error = store.deletionPending ? Self.pendingMessage :
                "Couldn’t open the saved connection. Unlock Keychain and reopen the app. Your backup is untouched."
        }
    }

    var canErase: Bool {
        !connecting && !quitting && !disconnecting && !eraseRequested && (blocked || workspace != nil || persisted != nil)
    }

    func eraseLocalData() {
        guard canErase else { return }
        cancel()
        eraseRequested = true
        busy = true
        refresh()
    }

    private static let pendingMessage = "Deletion pending. Unlock Keychain and check folder permissions. Now Playing will retry."

    private func clearLocalData(_ message: String) {
        cancel()
        scheduled?.cancel()
        client.forget()
        sync = nil
        persisted = nil
        started = false
        workspace = nil
        reconnect = false
        uncertain = false
        song = nil
        choices = Preferences()
        cachedCover = nil
        cachedSong = nil
        pausedAt = nil
        note = "Waiting for playback"
        nextCheck = .distantPast
        disconnecting = false
        eraseRequested = false
        confirmErase = false
        confirmDisconnect = false
        confirmRestore = false
        confirmArt = false
        do {
            try store.erase()
            blocked = false
            error = nil
            notice = message
        } catch {
            blocked = true
            notice = nil
            self.error = Self.pendingMessage
        }
    }

    private func attach(_ session: Session) {
        let state = sync?.state ?? persisted ?? SyncState(account: session.account)
        persisted = nil
        sync = Sync(client: client, state: state, save: store.save)
        notice = nil
        nextCheck = .distantPast
        workspace = session.workspace
        started = state.started
        choices = state.choices
        reconnect = false
        refresh()
    }

    func connect() {
        guard !blocked, !waiting, !running, !connecting, !busy else { return }
        if store.expired { refresh(); return }
        notice = nil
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
        if store.expired { refresh(); return }
        do {
            guard let params = try auth.exchange(for: url) else { return }
            cancel()
            connecting = true
            present?()
            Task {
                defer {
                    connecting = false
                    present?()
                    if queued || quitting { enqueue() }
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
        if store.expired { refresh(); return }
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
        if store.expired { refresh(); return }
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
            busy = quitting || eraseRequested
            refresh()
        }
    }

    // Invalidate work waiting on a player, artwork or Slack. A fresh read on
    // wake is queued even when the old request has not yet completed.
    func suspendPlayback() {
        revision += 1
        scheduled?.cancel()
    }

    func refresh(afterChange: Bool = false) {
        suspendPlayback()
        if afterChange && !busy {
            scheduled = Task {
                try? await Task.sleep(nanoseconds: 1_350_000_000)
                if !Task.isCancelled { enqueue() }
            }
        } else { enqueue() }
    }

    private var checkDue: Bool {
        client.session != nil && !reconnect && !waiting && store.now() >= nextCheck
    }

    func tick() {
        if store.expired { refresh(); return }
        guard !running, !connecting else { return }
        if blocked && !store.deletionPending && !store.expired {
            if store.now() >= nextLoad { loadConnection() }
            return
        }
        if store.deletionPending || checkDue ||
            (started && !reconnect && !uncertain && (choices.active || sync?.state.needsRestore == true)) {
            enqueue()
        }
    }

    private func enqueue() {
        queued = true
        guard !running, !connecting else { return }
        running = true
        Task {
            while queued {
                queued = false
                if eraseRequested || store.deletionPending || store.expired {
                    let expired = store.expired
                    clearLocalData(expired ? "Local Slack data expired and was deleted. Check your photo in Slack." :
                        "Local Slack data deleted. Check your profile and remove any remaining access in Slack.")
                    if !quitting { break }
                }
                if disconnecting || quitting {
                    await stop()
                    break
                }
                // Check even while idle, before first sync, and during photo recovery.
                if checkDue {
                    nextCheck = store.now().addingTimeInterval(300)
                    do {
                        try await client.verify()
                        nextCheck = store.now().addingTimeInterval(6 * 3600)
                        if !started { error = nil }
                    } catch {
                        report(error)
                        continue
                    }
                }
                if queued { continue }
                guard started, let sync, !reconnect, !uncertain else { break }
                let version = revision
                do {
                    try await synchronize(sync, version: version)
                    if version == revision { error = nil }
                } catch { report(error) }
                guard self.sync === sync else { continue }
                choices = sync.state.choices
                uncertain = sync.state.backup?.pending == true && error != nil
                if uncertain { present?() }
            }
            running = false
            busy = false
        }
    }

    private func report(_ issue: Error) {
        if case SlackError.revoked = issue {
            clearLocalData("Slack revoked access. Local data was removed. Check your profile in Slack.")
            return
        }
        if case LocalStore.Failure.expired = issue {
            clearLocalData("Local Slack data expired and was deleted. Check your photo in Slack.")
            return
        }
        if case SlackError.reconnect = issue { reconnect = true }
        error = issue is URLError ? "Can’t reach Slack or the artwork service. Check your internet connection." : issue.localizedDescription
    }

    private func synchronize(_ sync: Sync, version: Int) async throws {
        let enabled = sync.state.choices
        let sourceRemoved = song.map { !sources.enabled.contains($0.sourceID) } ?? false
        var track: Song?
        var issue: Error?
        do { track = enabled.active ? try await sources.playing() : nil }
        catch { issue = error }
        guard version == revision else { return }
        var artwork: Data?
        if enabled.art, let candidate = track {
            if cachedSong != candidate || (cachedCover == nil && store.now().timeIntervalSince(cacheTime) > 180) {
                var image: Data?
                do { image = try await sources.cover(candidate) }
                catch { issue = error }
                guard revision == version else { return }
                // Even a failed request can outlive a track. Never publish the
                // pre-request title if access was lost or playback changed.
                do { track = try await sources.playing() }
                catch { track = nil; issue = error }
                guard revision == version else { return }
                if let track, track != candidate {
                    refresh(afterChange: true)
                    return
                }
                if track != nil && issue == nil {
                    cachedSong = candidate
                    cachedCover = image
                    cacheTime = store.now()
                }
            }
            if cachedSong == track { artwork = cachedCover }
        }
        if !enabled.art || track == nil {
            cachedSong = nil
            cachedCover = nil
        }
        song = track
        let now = store.now()
        if track == nil && enabled.active && !sourceRemoved && !sources.enabled.isEmpty &&
            sync.state.needsRestore && issue == nil && !busy {
            if pausedAt == nil { pausedAt = now }
            if now.timeIntervalSince(pausedAt!) < 12 { note = "Paused. Restoring your profile shortly."; return }
        }
        pausedAt = nil
        note = try await sync.update(song: track, cover: artwork, now: now) { self.revision == version }
        if !enabled.active { note = "Sync is off" }
        else if sources.enabled.isEmpty { note = "Choose a source to start sharing" }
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
                    clearLocalData("Disconnected. Your local Slack data was deleted.")
                    success = !blocked
                }
            }
        } catch {
            report(error)
            success = sync == nil && !blocked
            if let sync {
                choices = sync.state.choices
                uncertain = sync.state.backup?.pending == true
            }
            if sync != nil { note = "Restore pending" }
            present?()
        }
        let leaving = quitting
        quitting = false
        disconnecting = false
        queued = false
        if leaving { onQuit?(success) }
    }

}
