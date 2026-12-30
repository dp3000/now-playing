import Foundation
import CryptoKit

// One Keychain item owns both the Slack session and the file key. A token
// rotation must not replace the key needed to recover an outstanding photo.
protocol SecretStore {
    func read() throws -> Data?
    func write(_ data: Data) throws
    func delete() throws
}

final class LocalStore {
    static let lifetime: TimeInterval = 14 * 24 * 60 * 60
    private static let context = Data("io.github.dp3000.nowplaying/sync/v1".utf8)
    private struct Record: Codable {
        var session: Session?
        let key: Data
        var verified: Date
        var migrating: Bool
        init(session: Session?, verified: Date, migrating: Bool = false) {
            self.session = session
            self.key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            self.verified = verified
            self.migrating = migrating
        }
    }
    private struct Envelope: Codable {
        let version: Int
        let sealed: Data
    }

    enum Failure: Error { case expired, unreadable, deletionPending }
    private let secrets: SecretStore
    private let directory: URL
    let now: () -> Date
    private var record: Record?
    private(set) var deletionPending = false
    private var file: URL { directory.appendingPathComponent("sync.json") }
    private var marker: URL { directory.appendingPathComponent("delete-pending") }
    private let files = FileManager.default

    init(directory: URL = FileManager.default.homeDirectoryForCurrentUser
         .appendingPathComponent("Library/Application Support/io.github.dp3000.nowplaying"),
         secrets: SecretStore = Keychain(), now: @escaping () -> Date = Date.init) {
        self.directory = directory
        self.secrets = secrets
        self.now = now
    }

    var expired: Bool {
        guard let record else { return false }
        return now().timeIntervalSince(record.verified) >= Self.lifetime
    }

    func checkAccess() throws {
        if deletionPending { throw Failure.deletionPending }
        if expired { throw Failure.expired }
    }

    private func commit(_ next: Record) throws {
        guard !deletionPending else { throw Failure.deletionPending }
        try secrets.write(JSONEncoder().encode(next))
        record = next
    }

    func load() throws -> (session: Session?, state: SyncState?) {
        if deletionPending || files.fileExists(atPath: marker.path) {
            try erase()
            return (nil, nil)
        }
        let bytes = try secrets.read()
        let exists = files.fileExists(atPath: file.path)
        let decoder = JSONDecoder()
        if let bytes, let saved = try? decoder.decode(Record.self, from: bytes) {
            record = saved
        } else {
            // v2.2 and earlier stored a bare Session and plaintext SyncState.
            // An interrupted migration can resume with the same key on restart.
            let session = try bytes.map { try decoder.decode(Session.self, from: $0) }
            guard session != nil || exists else { return (nil, nil) }
            let lastKnown: Date
            if let session {
                lastKnown = session.expires
            } else {
                let properties = try file.resourceValues(forKeys: [.contentModificationDateKey])
                guard let modified = properties.contentModificationDate else { throw Failure.unreadable }
                lastKnown = modified
            }
            // Never manufacture a new key for ciphertext whose Keychain item is missing.
            guard now().timeIntervalSince(lastKnown) < Self.lifetime else { throw Failure.expired }
            if session == nil {
                _ = try decoder.decode(SyncState.self, from: Data(contentsOf: file))
            }
            try commit(Record(session: session, verified: min(lastKnown, now()), migrating: exists))
        }
        guard var saved = record else { throw Failure.unreadable }
        try checkAccess()
        guard saved.key.count == 32 else { throw Failure.unreadable }
        var state: SyncState?
        if exists {
            let data = try Data(contentsOf: file)
            if let envelope = try? decoder.decode(Envelope.self, from: data) {
                guard envelope.version == 1 else { throw Failure.unreadable }
                let box = try AES.GCM.SealedBox(combined: envelope.sealed)
                let clear = try AES.GCM.open(box, using: SymmetricKey(data: saved.key), authenticating: Self.context)
                state = try decoder.decode(SyncState.self, from: clear)
            } else if saved.migrating {
                let legacy = try decoder.decode(SyncState.self, from: data)
                try save(legacy)
                state = legacy
            } else {
                throw Failure.unreadable
            }
        }
        if saved.migrating {
            saved.migrating = false
            try commit(saved)
        }
        return (saved.session, state)
    }

    // Only successful OAuth exchanges and verified auth.test responses call this.
    func confirm(_ session: Session) throws {
        try checkAccess()
        var next = record ?? Record(session: session, verified: now())
        next.session = session
        // A rotated token can wait in memory for Keychain to unlock.
        next.verified = min(session.expires, now())
        try commit(next)
    }

    func save(_ state: SyncState) throws {
        try checkAccess()
        guard let record else { throw Failure.unreadable }
        let clear = try JSONEncoder().encode(state)
        let box = try AES.GCM.seal(clear, using: SymmetricKey(data: record.key), authenticating: Self.context)
        guard let combined = box.combined else { throw Failure.unreadable }
        let bytes = try JSONEncoder().encode(Envelope(version: 1, sealed: combined))
        try prepareDirectory()
        try bytes.write(to: file, options: .atomic)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    private func prepareDirectory() throws {
        try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        var url = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }

    private func removeIfPresent(_ url: URL) throws {
        // Never recursively remove a directory in place of a state file.
        guard unlink(url.path) == 0 || errno == ENOENT else { throw Failure.deletionPending }
    }

    // A non-identifying marker prevents a partially deleted session from being
    // silently reattached after a crash or a locked Keychain.
    func erase() throws {
        deletionPending = true
        record = nil
        // A full disk must not prevent deletion of the Keychain item or file.
        try? prepareDirectory()
        try? Data().write(to: marker, options: .atomic)
        var failed = false
        do { try secrets.delete() } catch { failed = true }
        do { try removeIfPresent(file) } catch { failed = true }
        guard !failed else { throw Failure.deletionPending }
        try removeIfPresent(marker)
        deletionPending = false
    }
}
