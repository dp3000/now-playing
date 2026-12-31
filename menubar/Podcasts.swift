import AppKit
@preconcurrency import ApplicationServices

// Apple Podcasts exposes playback through its mini player, without a scripting dictionary.
// Only read text inside that player's metadata region. Library rows can also contain titles.
protocol PodcastControl {
    var identifier: String { get }
    var label: String? { get }
    var children: [Self] { get }
}

enum Podcasts {
    static let id = "com.apple.podcasts"
    @MainActor static let source = PlaybackSource(
        id: id, name: "Apple Podcasts", symbol: "mic.fill", detail: "Open window · Accessibility",
        settingsURL: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"),
        requestAccess: requestAccess, statusEmoji: ":studio_microphone:",
        read: playback,
        cover: { try await cover($0.title) }
    )

    @MainActor static func requestAccess() {
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
    }

    @MainActor static func playback() async throws -> Playback? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first else { return nil }
        guard AXIsProcessTrusted() else {
            throw Problem("To read the Podcasts player, allow Now Playing in System Settings → Privacy & Security → Accessibility.")
        }
        let pid = app.processIdentifier
        // Accessibility messages can block if Podcasts is busy.
        let task = Task.detached(priority: .utility) {
            let app = Control(element: AXUIElementCreateApplication(pid))
            return try playback(in: app.elements(kAXWindowsAttribute))
        }
        let result = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: { task.cancel() }
        try Task.checkCancellation()
        return app.isTerminated ? nil : result
    }

    static func playback<Element: PodcastControl>(in windows: [Element]) throws -> Playback? {
        let prefix = "podcasts.miniPlayer."
        // Search only the window's layout containers, with a bound for unexpected UI trees.
        var pending = Array(windows.prefix(64))
        var index = 0
        while index < pending.count {
            try Task.checkCancellation()
            let element = pending[index]
            index += 1
            let id = element.identifier
            if id.hasPrefix(prefix + "contentView") {
                let fields = id.components(separatedBy: CharacterSet(charactersIn: "[,]"))
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                let playing = fields.contains("isPlaying=true")
                guard playing != fields.contains("isPlaying=false") else { break }
                let region = element.children.first { $0.identifier.hasPrefix(prefix + "metadataRegion") }
                // The episode can be a control without an identifier between artwork and subtitle.
                // The subtitle can be a date, so never treat it as the episode title.
                let titles = (region?.children ?? []).compactMap { child -> String? in
                    let key = child.identifier
                    guard key.isEmpty || key == prefix + "title",
                          let title = child.label?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !title.isEmpty else { return nil }
                    return title
                }
                guard titles.count == 1 else {
                    if !playing { return nil }
                    break
                }
                return Playback(title: titles[0], artist: "Apple Podcasts", album: "",
                                position: nil, duration: nil, playing: playing)
            }
            if pending.count < 64 && (index <= windows.count || id.isEmpty) {
                pending.append(contentsOf: element.children.prefix(64 - pending.count))
            }
        }
        throw Problem("Can’t read the Apple Podcasts mini player. Keep the Podcasts window open and try again.")
    }

    private struct Control: PodcastControl {
        let element: AXUIElement

        func attribute(_ name: String) -> CFTypeRef? {
            AXUIElementSetMessagingTimeout(element, 0.4)
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
            return value
        }

        func elements(_ name: String) -> [Control] {
            let values = attribute(name) as? [AXUIElement] ?? []
            return values.map(Control.init)
        }

        var children: [Control] { elements(kAXChildrenAttribute) }
        var identifier: String { attribute(kAXIdentifierAttribute) as? String ?? "" }
        var label: String? {
            for key in [kAXDescriptionAttribute, kAXTitleAttribute, kAXValueAttribute] {
                if let text = attribute(key) as? String, !text.isEmpty { return text }
            }
            return nil
        }
    }

    @MainActor static func cover(_ title: String, config: URLSessionConfiguration = .ephemeral) async throws -> Data? {
        try await Catalog.cover(term: title, entity: "podcastEpisode", config: config) {
            artworkURL(in: $0, title: title)
        }
    }

    static func artworkURL(in matches: [JSON], title: String) -> URL? {
        // The player doesn't reliably expose a show name. Skip ambiguous episode titles.
        let episodes = matches.filter {
            ($0["kind"] as? String == "podcast-episode" || $0["wrapperType"] as? String == "podcastEpisode")
                && ($0["trackName"] as? String)?.localizedCaseInsensitiveCompare(title) == .orderedSame
        }
        guard episodes.count == 1 else { return nil }
        return Catalog.artworkURL(episodes[0]["artworkUrl600"] ?? episodes[0]["artworkUrl100"])
    }
}
