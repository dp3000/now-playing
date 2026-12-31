import AppKit

@MainActor
func checkSharing() async throws {
    let suite = "ShareTests.\(UUID().uuidString)"
    let prefs = UserDefaults(suiteName: suite)!
    prefs.set(true, forKey: "dailyRecapsEnabled")
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    defer {
        prefs.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }
    let resources = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build")
    let archive = RecapArchive(root: root.appendingPathComponent("Recaps"), resources: resources)
    let controller = RecapController(archive: archive, defaults: prefs)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
    let midnight = calendar.date(from: DateComponents(year: 2027, month: 1, day: 1))!
    let old = Data(#"{"completed":[{"day":"2027-01-01","hour":10,"title":"Old","artist":"Artist","seconds":37}]}"#.utf8)
    var legacy = try JSONDecoder().decode(ListeningHistory.self, from: old)
    var east = calendar
    east.timeZone = TimeZone(identifier: "Asia/Tokyo")!
    let localHour = east.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 10))!
    legacy.migrateLegacyHours(now: localHour.addingTimeInterval(120), calendar: east)
    legacy.migrateLegacyHours(now: midnight.addingTimeInterval(86400), calendar: calendar)
    check(legacy.plays.first?.shareBoundary == localHour,
          "Upgraded local hours stay behind subsequent plays across time zone changes")
    func observe(_ offset: Double, _ title: String) {
        controller.tick(now: midnight.addingTimeInterval(offset), calendar: calendar) {
            Playback(title: title, artist: "Artist", album: "Album", position: nil, duration: 60,
                     playing: true, source: title == "Podcast" ? Podcasts.id : Music.id)
        }
    }
    func generate(_ period: RecapPeriod) async throws -> RecapDraft {
        controller.preview(period, start: midnight, end: midnight, now: midnight.addingTimeInterval(120), calendar: calendar)
        for _ in 0..<500 where controller.rendering { try await Task.sleep(nanoseconds: 20_000_000) }
        guard let draft = controller.drafts.first(where: { $0.id == controller.selection }) else {
            throw Problem("Expected a draft.")
        }
        return draft
    }

    observe(-40, "Track")
    observe(-10, "Track")
    observe(0, "Podcast")
    observe(30, "Podcast")
    let first = try await generate(.sinceShare)
    let recap = first.recap
    check(recap.shortDate == "Dec 31 – Jan 1" && recap.plays == 2 && recap.artistCount == "1 creator",
          "Initial recap combines active days and sources across New Year")
    let question = "What song do you put on repeat?"
    let text = recap.shareText(question: question)
    check(text.contains(question) && text.hasSuffix(Recap.websiteURL), "Local draft includes the verified recap")
    let long = recap.shareText(question: String(repeating: "界", count: 200))
    check(long == recap.shareText, "Decline an oversized prompt without dropping the recap")
    let edited = "First + second? 🎶 #week"
    var opened: URL?
    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    _ = try first.openInX(caption: edited, copyGraphic: false, pasteboard: pasteboard) { opened = $0; return true }
    check(URLComponents(url: opened!, resolvingAgainstBaseURL: false)?.queryItems?.first?.value == edited
          && controller.lastShare == nil, "Opening X preserves edits and never advances the share marker")
    for destination in [ShareDestination.facebook, .instagram, .tiktok] {
        let url = destination.url(caption: edited)!
        check(url.scheme == "https" && url.query == nil && !url.absoluteString.contains("week"),
              "Manual handoff keeps metadata out of browser URLs")
    }
    let output = try first.exportPost(to: root, caption: edited)
    let post = try String(contentsOf: output.appendingPathComponent("Post.txt"), encoding: .utf8)
    check(post == edited && controller.lastShare == nil, "Export uses edited text without recording a share")

    observe(40, "Third")
    observe(70, "Third")
    controller.markShared(first)
    let restored = RecapController(archive: archive, defaults: prefs)
    restored.tick(now: midnight.addingTimeInterval(80), calendar: calendar) { nil }
    check(restored.lastShare == midnight.addingTimeInterval(30), "Confirmation persists the snapshot boundary")
    let second = try await generate(.sinceShare)
    check(second.recap.tracks.map(\.title) == ["Third"], "Listening while editing carries forward to the next recap")
    let today = try await generate(.custom)
    check(today.recap.plays == 2 && !today.recap.spansDays, "Inclusive custom dates use each listen’s local day")
    let week = try await generate(.week)
    check(week.recap.plays == 3, "A week can include shared and unshared plays")
    controller.markShared(week)
    controller.preview(.sinceShare, start: midnight, end: midnight, now: midnight.addingTimeInterval(120), calendar: calendar)
    check(controller.renderError != nil && !controller.rendering, "Empty periods explain why no new draft was made")
    check(controller.selection == nil && !controller.drafts.isEmpty,
          "An empty period hides the stale share action while keeping earlier drafts available")
    controller.clear()
    let cleared = try archive.lastShare()
    check(controller.lastShare == nil && cleared == nil, "Clear history also clears the share marker")
}
