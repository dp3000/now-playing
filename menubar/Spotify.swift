import AppKit

@MainActor
enum Spotify {
    static let id = "com.spotify.client"
    private static let player = ScriptPlayer(id: id, name: "Spotify")
    // Despite the scripting dictionary, duration is in milliseconds. Position is seconds.
    static let durationScale = 0.001
    static let source = PlaybackSource(
        id: id, name: player.name, symbol: "waveform", detail: "Desktop app · Automation",
        notification: .init("com.spotify.client.PlaybackStateChanged"), settingsURL: ScriptPlayer.settingsURL,
        read: { try player.playback(durationScale: durationScale) },
        cover: { _ in
            let descriptor = try player.run("return artwork url of current track")
            guard let url = artworkURL(descriptor?.stringValue) else { return nil }
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForResource = 12
            let network = URLSession(configuration: config)
            defer { network.finishTasksAndInvalidate() }
            let (image, response) = try await network.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return Music.jpeg(image)
        }
    )

    static func artworkURL(_ value: String?) -> URL? {
        guard let value, let url = URL(string: value), url.scheme == "https",
              url.host == "i.scdn.co", url.user == nil, url.password == nil, url.port == nil,
              url.path.hasPrefix("/image/") else { return nil }
        return url
    }
}
