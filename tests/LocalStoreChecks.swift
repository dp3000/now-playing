import Foundation

// No test accesses a real Slack account, login Keychain or Application Support.
private final class MemoryKeychain: SecretStore {
    var bytes: Data?
    var readLocked = false
    var deleteLocked = false
    var writes = 0
    var failWrite: Int?

    func read() throws -> Data? {
        if readLocked { throw Problem("locked") }
        return bytes
    }

    func write(_ data: Data) throws {
        writes += 1
        if failWrite == writes { throw Problem("locked") }
        bytes = data
    }

    func delete() throws {
        if deleteLocked { throw Problem("locked") }
        bytes = nil
    }
}

private final class Fixture {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var file: URL { folder.appendingPathComponent("sync.json") }
    let keychain = MemoryKeychain()
    var time = Date()
    var exists: Bool { FileManager.default.fileExists(atPath: file.path) }
    let session: Session
    let state: SyncState
    let config = URLSessionConfiguration.ephemeral

    init() throws {
        config.protocolClasses = [Stub.self]
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        session = try Session(response: [
            "team": ["id":"private-team","name":"Office"],
            "authed_user": ["id":"private-user","access_token":"sample-token",
                            "refresh_token":"sample-refresh","expires_in":43200] as JSON
        ])
        state = SyncState(account: session.account, choices: Preferences(title: false, art: true),
                          started: true, status: .music("Private song title", now: 100),
                          backup: Backup(original: Data("Original private JPEG".utf8), initial: "avatar-before",
                                         uploaded: "avatar-after", cover: "digest", pending: true))
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    func store() -> LocalStore {
        LocalStore(directory: folder, secrets: keychain, now: { self.time })
    }

    func legacy() throws {
        keychain.bytes = try JSONEncoder().encode(session)
        try JSONEncoder().encode(state).write(to: file)
    }

    func connected(withState: Bool = true) throws -> LocalStore {
        let vault = store()
        try vault.confirm(session)
        if withState { try vault.save(state) }
        return vault
    }
}

extension Checks {
    @MainActor static func checkLocalStorage() async throws {
        let f = try Fixture()
        try f.legacy()
        let plain = try Data(contentsOf: f.file)
        let store = f.store()
        let restored = try store.load()
        let bytes = try Data(contentsOf: f.file)
        let json = try JSONSerialization.jsonObject(with: bytes) as! JSON
        let text = String(decoding: bytes, as: UTF8.self)
        check(Set(json.keys) == ["version","sealed"] && json["version"] as? Int == 1 &&
              ![f.session.account, "private-team", "private-user", "Private song title", "avatar-before",
                "sample-token", f.state.backup!.original!.base64EncodedString()].contains(where: text.contains),
              "Legacy Slack data migrated to authenticated ciphertext with no clear identifiers or backup")
        check(restored.session?.access == f.session.access && restored.state?.backup?.pending == true &&
              restored.state?.choices.art == true && restored.state?.status == f.state.status,
              "Migration preserves pending recovery, sharing choices and session")
        let attrs = try FileManager.default.attributesOfItem(atPath: f.file.path)
        check(attrs[.posixPermissions] as? Int == 0o600, "Encrypted state file has owner-only permissions")
        try store.save(f.state)
        let next = try Data(contentsOf: f.file)
        check(next != bytes, "Every save uses a fresh AES-GCM nonce")
        let rotated = try Session(response: ["access_token":"second","refresh_token":"second-refresh",
                                              "expires_in":43200], previous:f.session)
        try store.confirm(rotated)
        let reload = try f.store().load()
        check(reload.state?.backup?.original == f.state.backup?.original && reload.session?.access == "second",
              "Token rotation preserves the encryption key across restarts")

        var sealed = Data(base64Encoded: json["sealed"] as! String)!
        sealed[sealed.count-1] ^= 1
        let damaged = try JSONSerialization.data(withJSONObject:["version":1, "sealed":sealed.base64EncodedString()])
        try damaged.write(to:f.file)
        await mustFail({ _ = try f.store().load() }, "Reject modified GCM authentication tag")
        check(try Data(contentsOf:f.file) == damaged, "Authentication failure leaves the saved file untouched")
        try plain.write(to:f.file)
        await mustFail({ _ = try f.store().load() }, "Reject plaintext substitution after migration")
        try next.write(to:f.file)
        let key = f.keychain.bytes
        f.keychain.bytes = nil
        await mustFail({ _ = try f.store().load() }, "Missing key cannot silently replace the photo backup")
        check(f.keychain.bytes == nil, "No replacement key generated for orphan ciphertext")
        f.keychain.bytes = key
        try store.erase()
        try store.erase()
        check(!f.exists && f.keychain.bytes == nil, "Erasing local data removes the key, session and file idempotently")
        await mustFail({ try store.save(f.state) }, "Stale state writes cannot resurrect deleted data")

        for failure in [1,2] {
            let interrupted = try Fixture()
            try interrupted.legacy()
            interrupted.keychain.failWrite = failure
            await mustFail({ _ = try interrupted.store().load() }, "Fail closed when migration write \(failure) fails")
            let retry = try interrupted.store().load()
            check(retry.state?.backup?.original == interrupted.state.backup?.original &&
                  retry.session?.account == interrupted.session.account, "Resume interrupted migration without photo loss")
        }

        let partial = try Fixture()
        let deleting = try partial.connected()
        partial.keychain.deleteLocked = true
        await mustFail({ try deleting.erase() }, "Do not report success if Keychain deletion fails")
        check(!partial.exists && deleting.deletionPending, "File deletion still runs when Keychain is locked")
        partial.keychain.deleteLocked = false
        let reopened = try partial.store().load()
        check(reopened.session == nil && partial.keychain.bytes == nil, "Finish interrupted erasure before reattaching on launch")

        let orphan = try Fixture()
        try orphan.legacy()
        orphan.keychain.bytes = nil
        let recovery = try orphan.store().load()
        let migrated = try Data(contentsOf: orphan.file)
        check(recovery.session == nil && recovery.state?.backup?.pending == true &&
              !String(decoding: migrated, as: UTF8.self).contains("avatar-before"),
              "A recent legacy backup without a session is encrypted for same-account recovery")

        let wrong = try Fixture()
        let wrongStore = try wrong.connected(withState:false)
        try wrongStore.save(SyncState(account:"other-team/other-member"))
        let mismatch = Model(store:wrong.store(), config:wrong.config)
        check(mismatch.blocked && mismatch.workspace == nil && wrong.exists,
              "Never attach a saved backup to a different Slack account")
    }

    @MainActor static func checkRetention() async throws {
        let day: TimeInterval = 86400
        let f = try Fixture()
        let vault = try f.connected()
        f.time.addTimeInterval(14 * day - 1)
        try vault.save(f.state)
        check(!vault.expired, "Recovery remains possible immediately before the retention deadline")
        f.time.addTimeInterval(1)
        await mustFail({ try vault.confirm(f.session) }, "Expired data cannot be revived by a late refresh")
        try Data("corrupt".utf8).write(to: f.file)
        Stub.handler = { _ in fatalError("No Slack requests permitted after expiry") }
        let expired = Model(store:f.store(), config:f.config)
        check(!expired.blocked && expired.workspace == nil && !f.exists && f.keychain.bytes == nil,
              "At 14 calendar days, launch erases data before file decoding or network use")

        let legacy = try Fixture()
        try legacy.legacy()
        legacy.time = legacy.session.expires.addingTimeInterval(14 * day)
        let stale = Model(store:legacy.store(), config:legacy.config)
        check(!legacy.exists && legacy.keychain.bytes == nil && !stale.blocked,
              "An old plaintext installation gets no fresh retention window on upgrade")

        let valid = try Fixture()
        let active = try valid.connected()
        valid.time.addTimeInterval(6 * 3600)
        Stub.handler = { _ in (200,["ok":true,"team_id":"private-team","user_id":"private-user"]) }
        let api = Slack(session:valid.session, config:valid.config, checkAccess:active.checkAccess, save:active.confirm)
        try await api.verify()
        valid.time.addTimeInterval(14 * day - 1)
        let restarted = valid.store()
        _ = try restarted.load()
        check(!restarted.expired, "A matching Slack check extends the deadline across restarts")
        valid.time.addTimeInterval(1)
        Stub.handler = { _ in fatalError("An expired client tried to call Slack") }
        await mustFail({ try await api.verify() }, "No outbound Slack request after the renewed deadline")
        check(restarted.expired, "Restarting did not move the deadline")

        let interrupted = try Fixture()
        let inFlight = try interrupted.connected()
        let client = Slack(session:interrupted.session, config:interrupted.config,
                           checkAccess:inFlight.checkAccess, save:inFlight.confirm)
        Stub.handler = { _ in
            interrupted.time.addTimeInterval(15 * day)
            return (200,["ok":true,"team_id":"private-team","user_id":"private-user"])
        }
        await mustFail({ try await client.verify() }, "A late network response cannot renew stale credentials")
        check(interrupted.keychain.writes == 1, "No writes after sleep across the deadline")

        for reason in ["token_revoked","account_inactive"] {
            let revoked = try Fixture()
            _ = try revoked.connected()
            Stub.handler = { request in
                precondition(request.url?.lastPathComponent == "auth.test")
                return (200, ["ok":false,"error":reason])
            }
            let model = Model(store:revoked.store(), config:revoked.config)
            await waitFor { model.workspace == nil }
            check(!model.blocked && !model.started && !revoked.exists && revoked.keychain.bytes == nil,
                  "Confirmed \(reason) purges even a pending photo without further profile requests")
        }

        let idle = try Fixture()
        _ = try idle.connected(withState:false)
        Stub.handler = { _ in (200,["ok":true,"team_id":"private-team","user_id":"private-user"]) }
        let paused = Model(store:idle.store(), config:idle.config)
        await waitFor { idle.keychain.writes == 2 }
        idle.time.addTimeInterval(6 * 3600)
        Stub.handler = { _ in (200,["ok":false,"error":"token_revoked"]) }
        paused.tick()
        await waitFor { paused.workspace == nil }
        check(idle.keychain.bytes == nil, "Scheduled checks detect revocation before the user starts syncing")

        for reason in ["invalid_auth", "token_expired", "internal_error"] {
            let offline = try Fixture()
            _ = try offline.connected()
            Stub.handler = { _ in (200,["ok":false,"error":reason]) }
            let model = Model(store:offline.store(), config:offline.config)
            await waitFor { model.error != nil }
            check(offline.exists && offline.keychain.writes == 1, "No destruction or renewal on \(reason)")
            offline.time.addTimeInterval(14 * day)
            model.tick()
            await waitFor { model.workspace == nil }
            check(!offline.exists && offline.keychain.bytes == nil, "Enforce deadline while offline or awaiting reconnect")
        }

        let locked = try Fixture()
        _ = try locked.connected()
        locked.keychain.readLocked = true
        let blocked = Model(store:locked.store(), config:locked.config)
        check(blocked.blocked && blocked.canErase, "Explicit offline deletion available for an unreadable connection")
        blocked.eraseLocalData()
        await waitFor { !blocked.busy }
        check(!locked.exists && locked.keychain.bytes == nil && !blocked.blocked, "User can erase without Slack or decryption")

        let disconnected = try Fixture()
        let connected = try disconnected.connected(withState:false)
        try connected.save(SyncState(account:disconnected.session.account))
        Stub.handler = { request in
            if request.url?.lastPathComponent == "auth.test" {
                return (200,["ok":true,"team_id":"private-team","user_id":"private-user"])
            }
            precondition(request.url?.lastPathComponent == "auth.revoke")
            return (200,["ok":true])
        }
        let model = Model(store:disconnected.store(), config:disconnected.config)
        await waitFor { disconnected.keychain.writes == 2 }
        model.disconnect()
        await waitFor { !model.busy }
        check(model.workspace == nil && !disconnected.exists && disconnected.keychain.bytes == nil,
              "Normal Disconnect revokes and removes the session, file and key")
    }

    @MainActor private static func waitFor(_ done: () -> Bool) async {
        for _ in 0..<300 {
            if done() { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        fatalError("Timed out waiting for model")
    }
}
