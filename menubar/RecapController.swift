import AppKit

/// Independent of Slack authorization, profile restoration, and network availability.
@MainActor
final class RecapController: ObservableObject {
    @Published private(set) var enabled: Bool
    @Published private(set) var drafts: [RecapDraft] = []
    @Published private(set) var todayCount = 0
    @Published private(set) var rendering = false
    @Published private(set) var failure: String?
    @Published private(set) var renderError: String?
    @Published private(set) var musicError: String?
    @Published private(set) var lastShare: Date?
    @Published var selection: URL?
    var onReady: ((Recap) -> Void)?

    private let archive: RecapArchive
    private let defaults: UserDefaults
    private var history: ListeningHistory?
    private var checkedDay = ""
    private var checkedCutoff = ""
    private var dirty = false
    private static let preference = "dailyRecapsEnabled"

    init(archive: RecapArchive, defaults: UserDefaults = .standard) {
        self.archive = archive
        self.defaults = defaults
        enabled = defaults.bool(forKey: Self.preference)
    }

    func setEnabled(_ value: Bool) {
        cancelPoll()
        enabled = value
        defaults.set(value, forKey: Self.preference)
        if !value {
            history?.finish()
            musicError = nil
            dirty = true
        }
        checkedCutoff = ""
        tick()
    }

    private var poll: Task<Void, Never>?

    func cancelPoll() {
        poll?.cancel()
        poll = nil
    }

    func tick() {
        guard failure == nil else { return }
        guard enabled else { tick { nil }; return }
        guard poll == nil else { return }
        poll = Task {
            let result: Result<Playback?, Error>
            var warning: String?
            do { result = .success(try await PlaybackSources.shared.playback { warning = $0.localizedDescription }) }
            catch { result = .failure(error) }
            guard !Task.isCancelled else { return }
            poll = nil
            tick(sourceWarning: warning) { try result.get() }
        }
    }

    func suspend() { cancelPoll(); history?.suspend() }

    func clear() {
        guard !rendering else { return }
        do {
            cancelPoll()
            try archive.clear()
            lastShare = nil
            history = ListeningHistory()
            drafts = []
            todayCount = 0
            selection = nil
            dirty = false
            failure = nil
            renderError = nil
            checkedCutoff = ""
        } catch { failure = "Couldn’t clear the local recaps. \(error.localizedDescription)" }
    }

    func dismissRenderError() { renderError = nil }

    func retry() {
        failure = nil
        renderError = nil
        checkedCutoff = ""
        tick()
    }

    func tick(now: Date = Date(), calendar: Calendar = Calendar(identifier: .gregorian),
              sourceWarning: String? = nil, sample: @MainActor () throws -> Playback?) {
        guard failure == nil else { return }
        let today = RecapDate.key(now, in: calendar)
        let cutoff = RecapDate.cutoff(now, in: calendar)
        if !enabled, !dirty, today == checkedDay, cutoff == checkedCutoff { return }
        do {
            let first = history == nil
            if first {
                lastShare = try archive.lastShare()
                history = try archive.load()
                history?.migrateLegacyHours(now: now, calendar: calendar)
            }
            let refresh = !rendering && (today != checkedDay || cutoff != checkedCutoff)
            let oldest = RecapDate.key(calendar.date(byAdding: .day, value: -7, to: now)!, in: calendar)
            if refresh {
                try archive.prune(before: oldest, includingPreviews: first)
                history?.rollOver(before: oldest, through: cutoff)
                dirty = dirty || FileManager.default.fileExists(atPath: archive.root.path)
            }
            if enabled {
                do {
                    let playback = try sample()
                    if history?.observe(playback, at: now, calendar: calendar) == true { dirty = true }
                    if musicError != sourceWarning { musicError = sourceWarning }
                } catch {
                    suspend()
                    musicError = error.localizedDescription
                }
            }
            guard let history else { return }
            if dirty {
                try archive.save(history)
                dirty = false
            }
            let plays = history.plays
            let count = plays.lazy.filter { $0.day == today }.count
            if count != todayCount { todayCount = count }
            if refresh {
                let groups = Dictionary(grouping: plays.filter { $0.day <= cutoff }, by: \.day)
                let recaps = groups.keys.sorted(by: >).compactMap { Recap(groups[$0]!) }
                let saved = recaps.compactMap(archive.saved)
                let previews = drafts.filter { $0.preview && $0.recap.firstDay >= oldest }
                for expired in drafts where expired.preview && expired.recap.firstDay < oldest {
                    try? FileManager.default.removeItem(at: expired.folder)
                }
                drafts = previews + saved
                if !drafts.contains(where: { $0.id == selection }) { selection = drafts.first?.id }
                checkedDay = today
                checkedCutoff = cutoff
                if enabled {
                    let missing = recaps.filter { recap in !saved.contains { $0.recap.day == recap.day } }
                    generate(missing, preview: false)
                }
            }
        } catch {
            suspend()
            failure = "Couldn’t read or save local recaps. \(error.localizedDescription)"
        }
    }

    func markShared(_ draft: RecapDraft) {
        // A browser handoff has no publication receipt. Advance only on confirmation,
        // and through the last play in the reviewed snapshot, never through "now".
        let boundary = draft.recap.shareBoundary
        guard drafts.contains(where: { $0.id == draft.id }), lastShare.map({ $0 < boundary }) ?? true else { return }
        do {
            try archive.recordShare(boundary)
            lastShare = boundary
        } catch { renderError = "Couldn’t save the share date. \(error.localizedDescription)" }
    }

    func preview(_ period: RecapPeriod, start: Date, end: Date, now: Date = Date(),
                 calendar: Calendar = Calendar(identifier: .gregorian)) {
        guard !rendering else { return }
        guard let history, let recap = Recap(history.plays.filter({
            period.includes($0, now: now, calendar: calendar, lastShare: lastShare, start: start, end: end)
        })) else {
            selection = nil
            renderError = "No qualifying plays in this period. Try another date range."
            return
        }
        generate([recap], preview: true)
    }

    private func generate(_ recaps: [Recap], preview: Bool) {
        guard !rendering, !recaps.isEmpty else { return }
        rendering = true
        renderError = nil
        Task {
            defer { rendering = false }
            do {
                for recap in recaps {
                    guard enabled || preview else { break }
                    let draft = try await archive.generate(recap, preview: preview)
                    if preview {
                        for old in drafts where old.preview { try? FileManager.default.removeItem(at: old.folder) }
                        drafts.removeAll(where: \.preview)
                    }
                    drafts.append(draft)
                    drafts.sort { $0.recap.day > $1.recap.day }
                    if preview || selection == nil { selection = draft.id }
                    if !preview && enabled && recap.day == recaps.first?.day { onReady?(recap) }
                }
            } catch {
                // A failed image export shouldn't interrupt subsequent listening.
                if preview { selection = nil }
                renderError = "Couldn’t prepare your recap. \(error.localizedDescription)"
            }
        }
    }
}
