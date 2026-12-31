import Foundation
import ImageIO

@MainActor
func checkRecaps() async throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
    let start = calendar.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 9))!
    func playback(_ position: Double, _ title: String = "First", duration: Double = 180,
                  playing: Bool = true) -> Playback {
        Playback(title: title, artist: "  Test\nArtist  ", album: "One", position: position,
                 duration: duration, playing: playing)
    }
    var history = ListeningHistory()
    func observe(_ offset: Double, _ sample: Playback?) {
        history.observe(sample, at: start.addingTimeInterval(offset), calendar: calendar)
    }
    observe(0, playback(0, "Skip"))
    observe(12, playback(0))
    observe(32, playback(20))
    observe(37, playback(25, playing: false))
    observe(500, playback(25))
    check(history.plays.isEmpty, "Skip and a long pause don't qualify or accrue time")
    observe(505, playback(30))
    observe(505, playback(30))
    check(history.plays.count == 1 && history.plays[0].seconds == 30
          && history.plays[0].artist == "Test Artist", "One qualified play across pause, resume and repeated samples")
    observe(510, playback(175))
    observe(515, playback(0))
    observe(531, playback(16))
    observe(547, playback(32))
    check(history.plays.map(\.seconds) == [40, 32], "Seeking doesn't add time and repeat-one is a new play")
    history.suspend()
    observe(565, playback(50))
    observe(1000, playback(55))
    check(history.plays.last?.seconds == 32, "Wake and missing observations never count as listening")
    observe(1000, nil)
    observe(1001, playback(0, "Short", duration: 16))
    observe(1009, nil)
    check(history.plays.last?.seconds == 8, "Short songs qualify at half their duration")
    var midnight = ListeningHistory()
    let midnightStart = calendar.date(from: DateComponents(year: 2026, month: 12, day: 30))!
    for offset in [-20, 0, 15] {
        midnight.observe(playback(Double(offset + 20)), at: midnightStart.addingTimeInterval(Double(offset)),
                         calendar: calendar)
    }
    check(midnight.plays.map(\.day) == ["2026-12-29"] && midnight.plays.first?.seconds == 35,
          "Midnight doesn't split a listen or change its start day")
    var transition = ListeningHistory()
    transition.observe(playback(30, duration: 60), at: midnightStart.addingTimeInterval(-30), calendar: calendar)
    transition.observe(playback(50, duration: 60), at: midnightStart.addingTimeInterval(-10), calendar: calendar)
    transition.observe(playback(10, "Next", duration: 20), at: midnightStart.addingTimeInterval(10), calendar: calendar)
    check(transition.plays.map(\.day) == ["2026-12-29", "2026-12-30"] &&
          transition.plays.map(\.shareBoundary) == [midnightStart, midnightStart.addingTimeInterval(10)],
          "Sharing yesterday keeps today's play even if both qualified on the same poll")
    var stream = ListeningHistory()
    let radio = Playback(title: "Station", artist: "", album: "", position: nil, duration: nil, playing: true)
    for elapsed in [0, 15, 30] {
        stream.observe(radio, at: start.addingTimeInterval(Double(elapsed)), calendar: calendar)
    }
    check(stream.plays.map(\.artist) == ["Unknown artist"], "Stream metadata can lack duration, artist and position")
    let spring = calendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 8))!
    check(RecapDate.cutoff(spring, in: calendar) == "2026-03-07"
          && RecapDate.cutoff(spring.addingTimeInterval(-1), in: calendar) == "2026-03-06",
          "8 AM uses local calendar dates across daylight saving")
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let resources = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build")
    let archive = RecapArchive(root: folder.appendingPathComponent("Recaps"), resources: resources)
    let prefs = UserDefaults(suiteName: "RecapTests.\(UUID().uuidString)")!
    let disabled = RecapController(archive: archive, defaults: prefs)
    disabled.tick(now: start, calendar: calendar) { fatalError("Read Music without opting in") }
    check(!disabled.enabled && !FileManager.default.fileExists(atPath: archive.root.path),
          "Recaps default off without reading Music or creating files")
    observe(1100, playback(0))
    observe(1117, playback(17))
    try archive.save(history)
    history = try archive.load()
    observe(1500, playback(17))
    observe(1513, playback(30))
    check(history.plays.map(\.seconds) == [40, 32, 8, 30], "Atomic restore keeps partial plays without charging downtime")
    try archive.save(history)

    prefs.register(defaults: ["dailyRecapsEnabled": true])
    let controller = RecapController(archive: archive, defaults: prefs)
    let next = calendar.date(byAdding: .hour, value: 23, to: start)!
    var reminders = 0
    controller.onReady = { _ in reminders += 1 }
    controller.tick(now: next.addingTimeInterval(-1), calendar: calendar) { nil }
    check(controller.drafts.isEmpty && !controller.rendering, "No early daily draft")
    controller.tick(now: next, calendar: calendar) { nil }
    controller.tick(now: next, calendar: calendar) { nil }
    for _ in 0..<500 where controller.rendering { try await Task.sleep(nanoseconds: 20_000_000) }
    check(controller.failure == nil && controller.drafts.count == 1 && reminders == 1,
          "Repeated 8 AM ticks prepare one complete local recap")
    let saved = controller.drafts[0]
    let resumed = RecapController(archive: archive, defaults: prefs)
    resumed.tick(now: next.addingTimeInterval(86400), calendar: calendar) { nil }
    check(!resumed.rendering && resumed.drafts.first?.id == saved.id && resumed.drafts.count == 1,
          "Relaunch finds the saved recap and skips silent days")
    check(Recap([]) == nil, "No empty recap")
    let tracks = (0..<47).map { i -> Listen in
        let artist = i % 12 == 5 ? "Radiohead" : "Artist \(i % 22)"
        let name = i % 12 == 5 ? "Weird Fishes" : "Song \(i + 1)"
        return Listen(day: "2026-12-29", hour: [9, 12, 16, 21][i / 12],
                      title: name, artist: artist, seconds: i == 0 ? 250 : 245)
    }
    let recap = Recap(tracks)!
    check(recap.duration == "3h 12m" && recap.artists == 23 && recap.repeats == 4
          && recap.top.first?.name == "Radiohead" && recap.favorite.title == "Weird Fishes",
          "47 plays, 23 artists, time, rankings and repeat track agree")
    let draft = try await archive.generate(recap, preview: true)
    check(recap.shareText.contains("Dec 29") && recap.shareText.contains("3h 12m · 47 plays · 23 artists")
          && recap.top.allSatisfy { recap.shareText.contains($0.name) } && recap.shareText.hasSuffix(Recap.websiteURL),
          "A stand-alone summary and Now Playing website link are always part of the post")
    for artist in ["A+B & C? 50% 🎹", "音楽", String(repeating: "界", count: 300),
                   String(repeating: "A", count: 190), "@not-a-tag.example"] {
        let sample = Recap([Listen(day: recap.day, hour: 10, title: "Test", artist: artist, seconds: 168)])!
        let intent = URLComponents(url: sample.composerURL!, resolvingAgainstBaseURL: false)!
        check(intent.scheme == "https" && intent.host == "x.com" && intent.path == "/intent/tweet"
              && intent.queryItems == [URLQueryItem(name: "text", value: sample.shareText)]
              && !intent.percentEncodedQuery!.contains("+") && sample.shareText.contains("2m · 1 play · 1 artist")
              && sample.shareText.hasSuffix("https://getnowplaying.vercel.app/")
              && sample.shareText.dropLast(Recap.websiteURL.count).unicodeScalars.reduce(23, { $0 + ($1.isASCII ? 1 : 2) }) <= 280
              && !sample.shareText.contains("@not-a-tag"), "X prefill safely encodes \(artist.prefix(12))")
        if artist.contains("+") { check(sample.shareText.contains(artist), "Preserve punctuation in artist names") }
    }
    let export = try draft.exportPost(to: folder)
    let savedCaption = try String(contentsOf: export.appendingPathComponent("Post.txt"), encoding: .utf8)
    let savedTracks = try String(contentsOf: export.appendingPathComponent("Tracks.txt"), encoding: .utf8)
    let contents = try FileManager.default.contentsOfDirectory(atPath: export.path)
    check(savedCaption == recap.shareText && savedTracks.contains("47. Song 47")
          && contents.filter { $0.hasSuffix(".png") } == [recap.summaryImage.id],
          "Export includes one Sorbet graphic, the exact caption and a complete local track list")
    await mustFail({ _ = try draft.exportPost(to: folder) }, "Never replace an existing single-post export")
    let generated = try FileManager.default.contentsOfDirectory(atPath: draft.folder.path)
    check(Set(generated) == [recap.summaryImage.id, "Post.txt", "Tracks.txt"],
          "A recap contains one graphic, the caption and the local track list")
    let data = try Data(contentsOf: draft.file(recap.summaryImage))
    let source = CGImageSourceCreateWithData(data as CFData, nil)!
    let cg = CGImageSourceCreateImageAtIndex(source, 0, nil)!
    check(cg.width == 1600 && cg.height == 1160 && data.count < 5_000_000, "Local PNG \(recap.summaryImage.id)")
    let long = Listen(day: recap.day, hour: 10, title: String(repeating: "🪩 音楽 ", count: 60),
                      artist: "@mention.example", seconds: 300)
    let busy = Recap(Array(repeating: long, count: 135))!
    check(busy.plays == 135 && !busy.shareText.contains("@mention"), "Avoid automatic mentions")
    let solo = Recap([long])!
    check(solo.repeats == 1 && solo.shareText.contains("1 play · 1 artist"), "Singular copy for a single track")
    _ = try await archive.generate(solo, preview: true)
    let crowd = Recap((1...150).map { Listen(day: recap.day, hour: 10, title: "Track \($0)",
                                             artist: "A band", seconds: 200) })!
    let packed = try await archive.generate(crowd, preview: true)
    let packedText = try String(contentsOf: packed.folder.appendingPathComponent("Tracks.txt"), encoding: .utf8)
    check(packedText.contains("150. Track 150"), "Long days retain the last track")
    let bad = RecapArchive(root: folder.appendingPathComponent("broken"), resources: folder)
    await mustFail({ _ = try await bad.generate(recap, preview: false) }, "Missing artwork fails cleanly")
    check(bad.saved(recap) == nil, "Incomplete output is never marked ready")
    let catchUp = RecapArchive(root: folder.appendingPathComponent("catch-up"), resources: resources)
    try catchUp.save(history)
    let late = RecapController(archive: catchUp, defaults: prefs)
    late.tick(now: next.addingTimeInterval(3600), calendar: calendar) { throw Problem("Music offline") }
    for _ in 0..<500 where late.rendering { try await Task.sleep(nanoseconds: 20_000_000) }
    check(late.drafts.count == 1 && late.musicError == "Music offline",
          "Launch after 8 AM catches up without current playback or Slack")
    resumed.tick(now: next.addingTimeInterval(8 * 86400), calendar: calendar) { nil }
    let pruned = try archive.load()
    check(resumed.drafts.isEmpty && archive.saved(recap) == nil && pruned.plays.isEmpty,
          "Old plays and graphics expire together")
    resumed.clear()
    check(!FileManager.default.fileExists(atPath: archive.root.path)
          && FileManager.default.fileExists(atPath: export.path), "Clear leaves user exports alone")
}
