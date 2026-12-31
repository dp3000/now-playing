import AppKit
import ImageIO
import UniformTypeIdentifiers

struct Song: Equatable {
    let title: String
    let artist: String
    let album: String
    let stream: Bool
    var sourceID = Music.id
    var statusEmoji = ":notes:"
}

@MainActor
enum Catalog {
    static func cover(term: String, entity: String, config: URLSessionConfiguration = .ephemeral,
                      match: ([JSON]) -> URL?) async throws -> Data? {
        config.timeoutIntervalForResource = 12
        let network = URLSession(configuration: config)
        defer { network.finishTasksAndInvalidate() }
        var query = URLComponents(string: "https://itunes.apple.com/search")!
        query.queryItems = [.init(name: "term", value: term), .init(name: "entity", value: entity),
                            .init(name: "limit", value: "8")]
        if entity == "podcastEpisode" { query.queryItems?.append(.init(name: "media", value: "podcast")) }
        let (data, _) = try await network.data(from: query.url!)
        let reply = try JSONSerialization.jsonObject(with: data) as? JSON
        guard let url = match(reply?["results"] as? [JSON] ?? []) else { return nil }
        let (image, _) = try await network.data(from: url)
        return Music.jpeg(image)
    }

    nonisolated static func artworkURL(_ value: Any?) -> URL? {
        guard let small = value as? String,
              let url = URL(string: small.replacingOccurrences(of: "100x100bb", with: "600x600bb")),
              url.scheme == "https", url.host?.hasSuffix(".mzstatic.com") == true else { return nil }
        return url
    }
}

// Commands and bundle IDs come from the adapter, never playback metadata.
@MainActor
struct ScriptPlayer {
    let id: String
    let name: String

    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")

    func run(_ command: String) throws -> NSAppleEventDescriptor? {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty else { return nil }
        let script = """
        if application id "\(id)" is running then
            with timeout of 3 seconds
                tell application id "\(id)"
                    \(command)
                end tell
            end timeout
        end if
        """
        var error: NSDictionary?
        let result = NSAppleScript(source: script)?.executeAndReturnError(&error)
        if let error {
            let code = error[NSAppleScript.errorNumber] as? Int
            if code == -1743 {
                throw Problem("Allow Now Playing to read \(name) in System Settings → Privacy & Security → Automation.")
            }
            if code == -600 || code == -1728 { return nil }
            throw Problem("Couldn’t read \(name). Open the player and try again.")
        }
        return result
    }

    // Pauses retain a play in progress. Some radio streams have no timeline.
    static func decode(_ info: NSAppleEventDescriptor?, durationScale: Double = 1) -> Playback? {
        guard let info, info.numberOfItems == 7, let title = info.atIndex(1)?.stringValue,
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let position = info.atIndex(4)?.doubleValue ?? -1
        let duration = (info.atIndex(5)?.doubleValue ?? 0) * durationScale
        return Playback(title: title, artist: info.atIndex(2)?.stringValue ?? "",
                        album: info.atIndex(3)?.stringValue ?? "",
                        position: position.isFinite && position >= 0 ? position : nil,
                        duration: duration.isFinite && duration > 0 ? duration : nil,
                        playing: info.atIndex(6)?.booleanValue ?? false,
                        stream: info.atIndex(7)?.booleanValue)
    }

    func playback(streamCheck: String = "set isStream to false", durationScale: Double = 1) throws -> Playback? {
        let info = try run("""
        set currentState to player state
        if currentState is stopped then return {}
        set t to current track
        \(streamCheck)
        set secondsPlayed to -1
        set trackLength to 0
        try
            set secondsPlayed to player position as real
        end try
        try
            set trackLength to duration of t as real
        end try
        return {name of t, artist of t, album of t, secondsPlayed, trackLength, currentState is playing, isStream}
        """)
        return Self.decode(info, durationScale: durationScale)
    }
}

@MainActor
enum Music {
    nonisolated static let id = "com.apple.Music"
    private static let player = ScriptPlayer(id: id, name: "Apple Music")
    static let source = PlaybackSource(id: id, name: player.name, symbol: "music.note",
                                       detail: "Music app · Automation",
                                       notification: .init("com.apple.Music.playerInfo"),
                                       settingsURL: ScriptPlayer.settingsURL, read: playback, cover: cover)

    static func playback() throws -> Playback? {
        try player.playback(streamCheck: """
        set isStream to (class of t is URL track)
        if not isStream then
            try
                get current playlist
            on error
                set isStream to true
            end try
        end if
        """)
    }

    // A stream can expose the previous song's artwork through AppleScript.
    static func cover(_ song: Song) async throws -> Data? {
        if !song.stream, let raw = try player.run("""
            try
                return raw data of artwork 1 of current track
            on error
                return ""
            end try
            """)?.data, let jpeg = jpeg(raw) { return jpeg }
        guard !song.artist.isEmpty else { return nil }
        for (entity, name) in [("album", song.album), ("song", song.title)] where !name.isEmpty {
            let image = try await Catalog.cover(term: "\(song.artist) \(name)", entity: entity) {
                artworkURL(in: $0, for: song, entity: entity)
            }
            if let image { return image }
        }
        return nil
    }

    static func artworkURL(in matches: [JSON], for song: Song, entity: String) -> URL? {
        func same(_ value: Any?, _ expected: String) -> Bool {
            (value as? String)?.localizedCaseInsensitiveCompare(expected) == .orderedSame
        }
        let match = matches.first {
            same($0["artistName"], song.artist)
                && (song.album.isEmpty || same($0["collectionName"], song.album))
                && (entity == "album" || same($0["trackName"], song.title))
        }
        return Catalog.artworkURL(match?["artworkUrl100"])
    }

    // Both images have already been normalized by jpeg(). Slack may resize and
    // recompress the upload, so compare pixels at a common scale, not JPEG bytes.
    static func matchesArtwork(_ submitted: Data, _ downloaded: Data) -> Bool {
        let side = 64
        func pixels(_ data: Data) -> [UInt8]? {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
            var bytes = [UInt8](repeating: 0, count: side * side * 4)
            let rendered = bytes.withUnsafeMutableBytes { buffer -> Bool in
                guard let context = CGContext(data: buffer.baseAddress, width: side, height: side,
                                              bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue |
                                                  CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
                context.interpolationQuality = .high
                context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
                return true
            }
            return rendered ? bytes : nil
        }
        guard let first = pixels(submitted), let second = pixels(downloaded) else { return false }
        // Allow small compression differences but reject large local changes.
        var total = 0
        for index in first.indices where index % 4 != 3 {
            let delta = abs(Int(first[index]) - Int(second[index]))
            if delta > 32 { return false }
            total += delta
        }
        return total <= side * side * 3 * 4
    }

    // Bound decode size and strip metadata. Slack expects a square image of at least 512px.
    static func jpeg(_ data: Data) -> Data? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 1280]
        guard !data.isEmpty, data.count < 25_000_000,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let ctx = CGContext(data: nil, width: 640, height: 640, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let scale = 640 / CGFloat(min(image.width, image.height))
        let width = CGFloat(image.width) * scale, height = CGFloat(image.height) * scale
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: (640 - width) / 2, y: (640 - height) / 2, width: width, height: height))
        guard let square = ctx.makeImage() else { return nil }
        let bytes = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, square, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? bytes as Data : nil
    }
}
