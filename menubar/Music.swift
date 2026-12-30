import AppKit
import ImageIO
import UniformTypeIdentifiers

struct Song: Equatable {
    let title: String
    let artist: String
    let album: String
    let stream: Bool
}

@MainActor
enum Music {
    private static var running: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Music").isEmpty
    }

    private static func run(_ command: String) throws -> NSAppleEventDescriptor? {
        guard running else { return nil }
        let script = """
        if application "Music" is running then
            tell application "Music"
                \(command)
            end tell
        end if
        """
        var error: NSDictionary?
        let result = NSAppleScript(source: script)?.executeAndReturnError(&error)
        if let error {
            let code = error[NSAppleScript.errorNumber] as? Int
            if code == -1743 {
                throw Problem("Allow Now Playing to read Music in System Settings → Privacy & Security → Automation.")
            }
            if code == -600 || code == -1728 { return nil }
            throw Problem("Couldn’t read Apple Music. Open Music and try playing a song.")
        }
        return result
    }

    static func playing() throws -> Song? {
        let info = try run("""
        if player state is not playing then return {}
        set t to current track
        set isStream to (class of t is URL track)
        if not isStream then
            try
                get current playlist
            on error
                set isStream to true
            end try
        end if
        return {name of t, artist of t, album of t, isStream}
        """)
        guard let info, info.numberOfItems == 4, let name = info.atIndex(1)?.stringValue,
              !name.isEmpty else { return nil }
        return Song(title: name, artist: info.atIndex(2)?.stringValue ?? "",
                    album: info.atIndex(3)?.stringValue ?? "", stream: info.atIndex(4)?.booleanValue ?? false)
    }

    // Pauses retain the play in progress. Some radio streams have no timeline.
    static func playback() throws -> Playback? {
        let info = try run("""
        set currentState to player state
        if currentState is stopped then return {}
        set t to current track
        set secondsPlayed to -1
        set trackLength to 0
        try
            set secondsPlayed to player position as real
        end try
        try
            set trackLength to duration of t as real
        end try
        return {name of t, artist of t, album of t, secondsPlayed, trackLength, currentState is playing}
        """)
        guard let info, info.numberOfItems == 6, let title = info.atIndex(1)?.stringValue,
              !title.isEmpty else { return nil }
        let position = info.atIndex(4)?.doubleValue ?? -1
        let duration = info.atIndex(5)?.doubleValue ?? 0
        return Playback(title: title, artist: info.atIndex(2)?.stringValue ?? "",
                        album: info.atIndex(3)?.stringValue ?? "",
                        position: position.isFinite && position >= 0 ? position : nil,
                        duration: duration.isFinite && duration > 0 ? duration : nil,
                        playing: info.atIndex(6)?.booleanValue ?? false)
    }

    // A stream can expose the previous song's artwork through AppleScript.
    static func cover(_ song: Song) async throws -> Data? {
        if !song.stream, let raw = try run("""
            try
                return raw data of artwork 1 of current track
            on error
                return ""
            end try
            """)?.data, let jpeg = jpeg(raw) { return jpeg }
        guard !song.artist.isEmpty else { return nil }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 12
        let network = URLSession(configuration: config)
        defer { network.finishTasksAndInvalidate() }
        for (entity, name) in [("album", song.album), ("song", song.title)] where !name.isEmpty {
            var query = URLComponents(string: "https://itunes.apple.com/search")!
            query.queryItems = [.init(name: "term", value: "\(song.artist) \(name)"),
                                .init(name: "entity", value: entity), .init(name: "limit", value: "8")]
            let (data, _) = try await network.data(from: query.url!)
            let reply = try JSONSerialization.jsonObject(with: data) as? JSON
            let matches = reply?["results"] as? [JSON] ?? []
            guard let url = artworkURL(in: matches, for: song, entity: entity) else { continue }
            let (image, _) = try await network.data(from: url)
            if let jpeg = jpeg(image) { return jpeg }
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
        guard let small = match?["artworkUrl100"] as? String,
              let url = URL(string: small.replacingOccurrences(of: "100x100bb", with: "600x600bb")),
              url.scheme == "https", url.host?.hasSuffix(".mzstatic.com") == true else { return nil }
        return url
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
