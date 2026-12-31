import Foundation

struct RecapImage: Identifiable {
    let id: String // File name
    let description: String
}

struct Recap {
    struct Artist {
        let name: String
        let count: Int
    }

    let day: String
    let firstDay: String
    var shareBoundary: Date { tracks.map(\.shareBoundary).max()! }
    var spansDays: Bool { firstDay != day }
    var includesPodcasts: Bool { tracks.contains { $0.sourceID == Podcasts.id } }
    var rankingTitle: String { includesPodcasts ? "Top creators" : "Top artists" }
    let plays: Int
    let artists: Int
    let duration: String
    let top: [Artist]
    let favorite: Listen
    let repeats: Int
    let tracks: [Listen]

    var date: String { spansDays ? shortDate : RecapDate.label(day, format: "EEEE, MMMM d") }
    var shortDate: String {
        let last = RecapDate.label(day, format: "MMM d")
        return spansDays ? RecapDate.label(firstDay, format: "MMM d") + " – " + last : last
    }
    var playCount: String { plays == 1 ? "1 play" : "\(plays) plays" }
    var artistCount: String {
        let role = includesPodcasts ? "creator" : "artist"
        return "\(artists) \(role)" + (artists == 1 ? "" : "s")
    }

    static let websiteURL = "https://getnowplaying.vercel.app/"

    // The caption stands on its own, including when the graphic is unavailable.
    var shareText: String { shareText(question: "") }

    func shareText(question: String) -> String {
        let summary = "My \(shortDate) listening recap 🎧\n\(duration) · \(playCount) · \(artistCount)"
        let extra = question.isEmpty ? "" : question + "\n\n"
        let lead = Self.fitsPost(summary + "\n\n" + extra + "Get Now Playing\n") ? extra : ""
        let credit = "\n\n" + lead + "Get Now Playing\n"
        var names = top.map(\.name)
        while !names.isEmpty {
            let label = names.count == 1 ? String(rankingTitle.dropLast()) : rankingTitle
            let line = "\(label) — " + names.joined(separator: ", ")
            let caption = summary + "\n" + line + credit
            // Reserve 23 for the shortened link. Counting every non-ASCII
            // scalar twice leaves room for emoji and double-weight names.
            // Omit unsafe metadata instead of creating links, mentions or tags.
            if Self.fitsPost(caption) && !line.contains(where: { "@＠#＃$.:/".contains($0) || $0.isNewline }) {
                return caption + Self.websiteURL
            }
            names.removeLast()
        }
        return summary + credit + Self.websiteURL
    }

    private static func fitsPost(_ captionBeforeURL: String) -> Bool {
        captionBeforeURL.unicodeScalars.reduce(23) { $0 + ($1.isASCII ? 1 : 2) } <= 280
    }

    var composerURL: URL? { ShareDestination.x.url(caption: shareText) }

    var summaryImage: RecapImage {
        let ranks = top.map { "\($0.name) (\($0.count))" }.joined(separator: ", ")
        let summary = "\(date). \(duration), \(playCount), \(artistCount). \(rankingTitle) include \(ranks). "
            + "\(favorite.title) by \(favorite.artist) played \(repeats) time\(repeats == 1 ? "" : "s")."
        return RecapImage(id: "01-daily-recap.png", description: summary)
    }

    init?(_ tracks: [Listen]) {
        guard let start = tracks.map(\.day).min(), let end = tracks.map(\.day).max() else { return nil }
        firstDay = start
        day = end
        plays = tracks.count
        let seconds = Int(tracks.reduce(0) { $0 + $1.seconds })
        let minutes = seconds / 60
        duration = minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m"
            : (minutes > 0 ? "\(minutes)m" : "\(seconds)s")

        // Retain original spelling. First play breaks ties, including a day of all singles.
        let grouped = Dictionary(grouping: tracks.indices) { tracks[$0].artist.lowercased() }
        artists = grouped.count
        let ranked = grouped.values.sorted { a, b in
            a.count == b.count ? a[0] < b[0] : a.count > b.count
        }
        top = ranked.prefix(3).map { Artist(name: tracks[$0[0]].artist, count: $0.count) }
        let songs = Dictionary(grouping: tracks.indices) {
            [tracks[$0].title.lowercased(), tracks[$0].artist.lowercased()]
        }
        let best = songs.values.min { a, b in
            a.count == b.count ? a[0] < b[0] : a.count > b.count
        }!
        favorite = tracks[best[0]]
        repeats = best.count
        self.tracks = tracks
    }
}
