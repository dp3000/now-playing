import Foundation

struct Status: Codable, Equatable {
    let title: String
    let emoji: String
    let expires: Int
    static let empty = Status(title: "", emoji: "", expires: 0)
    var blank: Bool { title.isEmpty && emoji.isEmpty }

    static func music(_ title: String, now: Int) -> Status {
        let clean = title.components(separatedBy: .newlines).joined(separator: " ")
        var text = ""
        for char in clean {
            if text.utf16.count + String(char).utf16.count > 100 {
                while text.utf16.count >= 100 { text.removeLast() }
                text.append("…")
                break
            }
            text.append(char)
        }
        return Status(title: text, emoji: ":notes:", expires: now + 600)
    }
}

struct Profile {
    let status: Status
    let avatar: String
    let image: URL?
    let isDefault: Bool
    init(_ json: JSON) {
        status = Status(title: json["status_text"] as? String ?? "",
                        emoji: json["status_emoji"] as? String ?? "",
                        expires: json["status_expiration"] as? Int ?? 0)
        avatar = json["avatar_hash"] as? String ?? ""
        let source = ["image_1024", "image_original", "image_512"].compactMap { json[$0] as? String }.first
        image = source.flatMap(URL.init(string:))
        isDefault = json["is_custom_image"] as? Bool == false
            || (json["is_custom_image"] == nil && (source?.contains("/img/avatars/") == true
                || (source == nil && avatar.hasPrefix("g"))))
    }
}

@MainActor
protocol ProfileClient {
    func profile() async throws -> Profile
    func status(_ value: Status) async throws
    func original(_ url: URL) async throws -> Data
    func photo(_ jpeg: Data?) async throws -> String?
}

struct Backup: Codable {
    let original: Data?   // nil only when the profile used Slack's default avatar
    let initial: String
    var uploaded: String?
    var cover: String?
    var pending = false
}

struct Preferences: Codable {
    var title = true
    var art = false
    var active: Bool { title || art }
}

struct SyncState: Codable {
    let account: String
    var choices = Preferences()
    var started = false
    var status: Status?
    var backup: Backup?
    var needsRestore: Bool { status != nil || backup != nil }
}

enum StateFile {
    static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/io.github.dp3000.nowplaying")
    static let url = directory.appendingPathComponent("sync.json")

    static func load() throws -> SyncState? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(SyncState.self, from: Data(contentsOf: url))
    }

    static func save(_ value: SyncState) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
    }

    static func remove() throws {
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }
}

@MainActor
final class Sync {
    private let client: ProfileClient
    private let save: (SyncState) throws -> Void
    private(set) var state: SyncState
    private var lastPhotoChange = Date.distantPast
    private var lastStatusChange = Date.distantPast

    init(client: ProfileClient, state: SyncState, save: @escaping (SyncState) throws -> Void = StateFile.save) {
        self.client = client
        self.state = state
        self.save = save
    }

    func choose(_ choices: Preferences) throws {
        var next = state
        next.choices = choices
        next.started = true
        try save(next)
        state = next
    }

    func update(song: Song?, cover: Data?, now: Date = Date(), current: () -> Bool) async throws -> String {
        let title = state.choices.title ? song?.title : nil
        let image = state.choices.art && song != nil ? cover : nil
        guard state.needsRestore || title != nil || image != nil else {
            return song != nil && state.choices.art ? "No matching album artwork" : "Waiting for Apple Music"
        }
        let profile = try await client.profile()
        guard current() else { return "Updating…" }
        var notes: [String] = []
        var statusError: Error?
        let previousStatus = state.status
        do {
            if let note = try await updateTitle(title, profile: profile, now: now) { notes.append(note) }
        } catch { statusError = error }
        if current(), image != nil || state.backup != nil {
            // A manual photo edit can race a status write, including one that failed.
            let refresh = state.status != previousStatus || statusError != nil
            let latest = refresh ? try await client.profile() : profile
            if current(), let note = try await updatePhoto(image, profile: latest, now: now, current: current) {
                notes.append(note)
            }
        }
        if let statusError { throw statusError }
        if song != nil && state.choices.art && image == nil { notes.append("No matching album artwork") }
        try save(state)
        if !notes.isEmpty { return notes.joined(separator: " · ") }
        return song == nil ? "Waiting for Apple Music" : "Syncing with Slack"
    }

    private func updateTitle(_ title: String?, profile: Profile, now: Date) async throws -> String? {
        if profile.status != state.status {
            if state.status != nil {
                state.status = nil
                try save(state)
            }
            if !profile.status.blank { return title == nil ? nil : "Keeping your existing status" }
        }
        guard let title else {
            if state.status != nil {
                try await client.status(.empty)
                state.status = nil
                try save(state)
            }
            return nil
        }
        let time = Int(now.timeIntervalSince1970)
        let next = Status.music(title, now: time)
        if let last = state.status, last.title == next.title, last.expires - time > 300 { return nil }
        if now.timeIntervalSince(lastStatusChange) < 7 { return "Waiting for the song to settle" }
        try await client.status(next)
        lastStatusChange = now
        state.status = next
        try save(state)
        return nil
    }

    private func updatePhoto(_ cover: Data?, profile: Profile, now: Date,
                             current: () -> Bool) async throws -> String? {
        guard cover != nil || state.backup != nil else { return nil }
        guard !profile.avatar.isEmpty else { throw Problem("Slack didn’t identify your current photo. Photo sync paused.") }
        if let backup = state.backup {
            if backup.pending {
                // A timeout/crash may have interrupted an upload. Never take ownership
                // of an unrecognized image or overwrite it automatically.
                if profile.avatar == (backup.uploaded ?? backup.initial) {
                    state.backup?.pending = false
                    try save(state)
                } else {
                    throw Problem("Photo change unconfirmed. Choose whether to restore your saved photo.")
                }
            }
            if profile.avatar != (backup.uploaded ?? backup.initial) {
                state.backup = nil
                state.choices.art = false
                try save(state)
                return "Photo changed in Slack. Artwork turned off."
            }
        }
        guard let cover else {
            if let backup = state.backup {
                if backup.uploaded != nil { _ = try await client.photo(backup.original) }
                state.backup = nil
                try save(state)
            }
            return nil
        }
        let hash = digest(cover)
        if state.backup?.cover == hash { return nil }
        if now.timeIntervalSince(lastPhotoChange) < 10 { return "Waiting to update artwork" }
        var pending = state.backup
        if pending == nil {
            let original: Data?
            if profile.isDefault {
                original = nil
            } else if let url = profile.image {
                original = try await client.original(url)
            } else {
                throw Problem("Couldn’t back up your profile photo. Artwork is paused.")
            }
            guard current() else { return nil }
            let fresh = try await client.profile()
            guard fresh.avatar == profile.avatar, current() else { return "Checking your photo again…" }
            pending = Backup(original: original, initial: profile.avatar)
        }
        pending?.pending = true
        var next = state
        next.backup = pending
        try save(next) // durable backup before any photo upload
        state = next
        var uploaded: String?
        do {
            uploaded = try await client.photo(cover)
        } catch let error as SlackError where error.rulesOutPhotoChange {
            // Slack can report an error even after applying a change.
            state.backup?.pending = false
            try save(state)
            throw error
        }
        if uploaded?.isEmpty != false {
            // A successful upload can omit the hash. A new hash alone could be a manual edit.
            let fresh = try await client.profile()
            guard !fresh.avatar.isEmpty, fresh.avatar != profile.avatar, !fresh.isDefault,
                  let url = fresh.image, Music.matchesArtwork(cover, try await client.original(url)) else {
                throw Problem("Couldn’t confirm the uploaded artwork. Choose whether to restore your saved photo.")
            }
            uploaded = fresh.avatar
        }
        guard let uploaded, !uploaded.isEmpty, uploaded != profile.avatar else {
            throw Problem("Waiting for Slack to confirm the photo change.")
        }
        lastPhotoChange = now
        state.backup?.uploaded = uploaded
        state.backup?.cover = hash
        state.backup?.pending = false
        try save(state)
        return nil
    }

    func resolvePhoto(restore: Bool) async throws {
        guard let backup = state.backup, backup.pending else { return }
        if restore { _ = try await client.photo(backup.original) }
        var next = state
        next.backup = nil
        next.choices.art = false
        try save(next)
        state = next
    }
}
