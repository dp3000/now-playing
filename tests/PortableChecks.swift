import Foundation

private struct Fixture: Decodable {
    struct Sample: Decodable {
        let at, position, duration: Double
        let source, title, artist: String
        let playing: Bool
    }
    struct Expected: Decodable {
        let plays, artists, remaining: Int
        let top, duration: String
        let sharedThrough: Double
    }
    let samples: [Sample]
    let expected: Expected
}

func checkPortableFixture() throws {
    let data = try Data(contentsOf: URL(fileURLWithPath: "tests/listens.json"))
    let fixture = try JSONDecoder().decode(Fixture.self, from: data)
    let expected = fixture.expected
    var history = ListeningHistory()
    for sample in fixture.samples {
        let player = Playback(title: sample.title, artist: sample.artist, album: "", position: sample.position,
                              duration: sample.duration, playing: sample.playing, source: sample.source)
        history.observe(player, at: Date(timeIntervalSince1970: sample.at), calendar: Calendar(identifier: .gregorian))
    }
    let recap = Recap(history.plays)!
    check(recap.plays == expected.plays && recap.artists == expected.artists && recap.duration == expected.duration
          && recap.top.first?.name == expected.top, "Shared Swift/Rust playback fixture agrees on duration and ranks")
    let remaining = recap.tracks.filter { $0.shareBoundary.timeIntervalSince1970 > expected.sharedThrough }
    check(remaining.count == expected.remaining, "Shared Swift/Rust fixture agrees on new plays since sharing")
}
