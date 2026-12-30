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
    let plays: Int
    let artists: Int
    let duration: String
    let top: [Artist]
    let favorite: Listen
    let repeats: Int
    let tracks: [Listen]

    var date: String { RecapDate.label(day, format: "EEEE, MMMM d") }
    var shortDate: String { RecapDate.label(day, format: "MMM d") }
    var playCount: String { plays == 1 ? "1 play" : "\(plays) plays" }
    var artistCount: String { artists == 1 ? "1 artist" : "\(artists) artists" }

    static let websiteURL = "https://now-playing-mac.vercel.app/"

    // The caption stands on its own, including when the graphic is unavailable.
    var shareText: String {
        let summary = "My \(shortDate) listening recap 🎧\n\(duration) · \(playCount) · \(artistCount)"
        let credit = "\n\nGet Now Playing for Mac\n"
        var names = top.map(\.name)
        while !names.isEmpty {
            let label = names.count == 1 ? "Top artist" : "Top artists"
            let line = "\(label) — " + names.joined(separator: ", ")
            let caption = summary + "\n" + line + credit
            // Reserve 23 for the shortened link. Counting every non-ASCII
            // scalar twice leaves room for emoji and double-weight names.
            // Omit unsafe metadata instead of creating links, mentions or tags.
            let weight = caption.unicodeScalars.reduce(0) { $0 + ($1.isASCII ? 1 : 2) }
            if weight + 23 <= 280 && !line.contains(where: { "@＠#＃$.:/".contains($0) || $0.isNewline }) {
                return caption + Self.websiteURL
            }
            names.removeLast()
        }
        return summary + credit + Self.websiteURL
    }

    var composerURL: URL? {
        var intent = URLComponents()
        intent.scheme = "https"
        intent.host = "x.com"
        intent.path = "/intent/tweet"
        intent.queryItems = [URLQueryItem(name: "text", value: shareText)]
        // Some form decoders read a literal plus sign in an artist's name as a space.
        intent.percentEncodedQuery = intent.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return intent.url
    }

    var summaryImage: RecapImage {
        let ranks = top.map { "\($0.name) (\($0.count))" }.joined(separator: ", ")
        let summary = "\(date). \(duration), \(playCount), \(artistCount). Top artists include \(ranks). "
            + "\(favorite.title) by \(favorite.artist) played \(repeats) time\(repeats == 1 ? "" : "s")."
        return RecapImage(id: "01-daily-recap.png", description: summary)
    }

    init?(_ tracks: [Listen]) {
        guard let first = tracks.first, tracks.allSatisfy({ $0.day == first.day }) else { return nil }
        day = first.day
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
