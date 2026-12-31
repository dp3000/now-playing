import AppKit

struct RecapDraft: Identifiable {
    let recap: Recap
    let folder: URL
    let preview: Bool
    var id: URL { folder }

    func file(_ image: RecapImage) -> URL { folder.appendingPathComponent(image.id) }

    @MainActor func copySummaryGraphic(to pasteboard: NSPasteboard) -> Bool {
        guard let data = try? Data(contentsOf: file(recap.summaryImage)),
              let image = NSImage(data: data), image.isValid else { return false }
        pasteboard.clearContents()
        return pasteboard.setData(data, forType: .png)
    }

    @MainActor func openInX(caption: String? = nil, copyGraphic: Bool, pasteboard: NSPasteboard, open: (URL) -> Bool) throws -> Bool {
        guard let url = ShareDestination.x.url(caption: caption ?? recap.shareText) else { throw Problem("Couldn’t prepare the post.") }
        let copied = copyGraphic && copySummaryGraphic(to: pasteboard)
        guard open(url) else { throw Problem("Couldn’t open X. Use Copy text to share the recap in your browser.") }
        return copied
    }

    func exportPost(to parent: URL, caption: String? = nil) throws -> URL {
        let label = recap.spansDays ? "\(recap.firstDay) to \(recap.day)" : recap.day
        let destination = parent.appendingPathComponent("Now Playing \(label)")
        let files = FileManager.default
        try files.createDirectory(at: destination, withIntermediateDirectories: false)
        let image = recap.summaryImage
        try files.copyItem(at: file(image), to: destination.appendingPathComponent(image.id))
        try recap.writePost(to: destination, caption: caption)
        return destination
    }
}

private extension Recap {
    func writePost(to folder: URL, caption: String? = nil) throws {
        try (caption ?? shareText).write(to: folder.appendingPathComponent("Post.txt"), atomically: true, encoding: .utf8)
        let tracks = tracks.enumerated().map { index, track in
            "\(index + 1). \(track.title) — \(track.artist)"
        }.joined(separator: "\n")
        try tracks.write(to: folder.appendingPathComponent("Tracks.txt"), atomically: true, encoding: .utf8)
    }
}

struct RecapArchive {
    let root: URL
    let resources: URL
    private var history: URL { root.appendingPathComponent("history.json") }
    private let files = FileManager.default

    private var marker: URL { root.appendingPathComponent("shared.json") }

    func lastShare() throws -> Date? {
        guard files.fileExists(atPath: marker.path) else { return nil }
        return try JSONDecoder().decode(Date.self, from: Data(contentsOf: marker))
    }

    func recordShare(_ boundary: Date) throws {
        try JSONEncoder().encode(boundary).write(to: marker, options: .atomic)
    }

    func load() throws -> ListeningHistory {
        guard files.fileExists(atPath: history.path) else { return ListeningHistory() }
        return try JSONDecoder().decode(ListeningHistory.self, from: Data(contentsOf: history))
    }

    func save(_ value: ListeningHistory) throws {
        try files.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(value).write(to: history, options: .atomic)
    }

    func clear() throws {
        if files.fileExists(atPath: root.path) { try files.removeItem(at: root) }
    }

    func prune(before day: String, includingPreviews: Bool) throws {
        guard files.fileExists(atPath: root.path) else { return }
        for url in try files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            let name = url.lastPathComponent
            let expired = name.range(of: #"^(post-)?\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil
                && String(name.suffix(10)) < day
            if expired || (includingPreviews && name.hasPrefix("draft-")) {
                try files.removeItem(at: url)
            }
        }
    }

    private func folder(for day: String) -> URL {
        return root.appendingPathComponent("post-" + day, isDirectory: true)
    }

    func saved(_ recap: Recap) -> RecapDraft? {
        guard recap.day.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil else { return nil }
        let folder = folder(for: recap.day)
        guard files.fileExists(atPath: folder.appendingPathComponent("Post.txt").path) else { return nil }
        return RecapDraft(recap: recap, folder: folder, preview: false)
    }

    // Render off the main actor. Only complete packages become visible to the scheduler.
    func generate(_ recap: Recap, preview: Bool) async throws -> RecapDraft {
        let staging = root.appendingPathComponent("draft-\(UUID().uuidString)")
        try files.createDirectory(at: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        do {
            try RecapArt(resources: resources).render(recap, to: staging)
            try recap.writePost(to: staging)
            try Task.checkCancellation()
            if preview { return RecapDraft(recap: recap, folder: staging, preview: true) }
            guard recap.day.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil else {
                throw Problem("Invalid recap date.")
            }
            let destination = folder(for: recap.day)
            try files.moveItem(at: staging, to: destination)
            return RecapDraft(recap: recap, folder: destination, preview: false)
        } catch {
            try? files.removeItem(at: staging)
            throw error
        }
    }
}
