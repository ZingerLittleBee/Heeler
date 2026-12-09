import Foundation
import HeelerExtensionCore

/// The per-Host Notification Registration ceremony (#72, ADR 0008): mint or
/// reuse the Host's Notification Key, then write this device's entry into
/// the registration file the Host reads to notify it: the plugin's on Herdr TUI,
/// the Host Helper's on herdr-core. `HostNotificationFiles` owns where that file
/// lives and how it is replaced atomically; this type owns
/// the read-merge-write and the custody split (key in the device Keychain and
/// Host registration file, token only in the Host registration file).
///
/// Every failure is surfaced: a thrown `NotificationRegistrationError` or
/// `TransportError` means notifications are not armed, never silently broken.
///
/// Several Hosts can share one registration file (Hosts on several herdr
/// sessions of one remote user), so every read-modify-write of it runs under
/// `gate` when one is given: the app shares one gate between the preference
/// toggles and the Live Activity writes so neither loses the other's entry.
/// The gate covers only the `notifications.json` read and replace, taken
/// inside the borrowed transport's operation (it is not reentrant: callers
/// never hold it around a ceremony call).
package struct NotificationRegistrationCeremony: Sendable {
    package let keys: NotificationKeyStore
    private let gate: GitExecGate?
    /// The herdr session (see `Host.notificationSession`) of a Host the
    /// Live Activity writes know only by id; nil once the Host left the
    /// catalog. Writes that receive the Host itself ignore it.
    private let hostSession: @MainActor @Sendable (Host.ID) -> String?

    package init(
        keys: NotificationKeyStore = .appShared,
        gate: GitExecGate? = nil,
        hostSession: @escaping @MainActor @Sendable (Host.ID) -> String? = { _ in nil }
    ) {
        self.keys = keys
        self.gate = gate
        self.hostSession = hostSession
    }

    /// Who this device's entry belongs to on `host`, or nil when no
    /// Notification Key is stored for it — then no entry on the Host can be
    /// its own, and the Host reads as unregistered.
    package func registrationOwner(
        for host: Host, deviceToken: APNSDeviceToken
    ) throws -> NotificationRegistrationOwner? {
        guard let key = try keys.record(forHost: host.id)?.key else { return nil }
        return NotificationRegistrationOwner(
            deviceToken: deviceToken.hex, key: key, session: host.notificationSession)
    }

    /// Registers this device for Agent Notifications from one Host. The
    /// Notification Key is saved locally before the remote write: a write
    /// that fails after that leaves a key the retry reuses, whereas the
    /// reverse order could put a key on the Host that this device can no
    /// longer decrypt with. Re-registration is idempotent — the Host keeps
    /// one entry, scoped to the herdr session it targets.
    @discardableResult
    package func register(
        host: Host,
        deviceToken: APNSDeviceToken,
        notify: NotificationTriggerPreferences = NotificationTriggerPreferences(),
        relayBaseURL: URL? = nil,
        over files: any HostNotificationFiles
    ) async throws -> NotificationKeyRecord {
        let record = try hostRecord(hostID: host.id, hostName: host.displayName)
        try keys.save(record)
        let entry = NotificationDeviceEntry(
            token: deviceToken, key: record.key, session: host.notificationSession,
            notify: notify)
        try await exclusively {
            let file = try NotificationRegistrationFile.decode(
                try await files.readNotificationRegistration())
            try await files.replaceNotificationRegistration(
                try file.registering(entry).encoded())
        }
        if let resolvedRelayURL = NotificationRelayEndpoint.resolve(
            customBaseURL: relayBaseURL)
        {
            try await applyRelayURL(resolvedRelayURL, over: files)
        }
        return record
    }

    /// Writes the resolved Push Relay base URL into the Host's `notify.json` so
    /// this Host's notify hook POSTs there (#76). Read-merge-write preserves
    /// the plugin's own knobs (`debounce_ms`, `retry_delay_ms`, and future
    /// fields). The production endpoint is written for the empty/default app
    /// setting; self-builders can still supply an explicit custom URL.
    private func applyRelayURL(_ relayBaseURL: URL, over files: any HostNotificationFiles) async throws {
        let config = try NotificationConfigFile.decode(
            try await files.readNotificationConfig())
        let updated = config.settingRelayURL(relayBaseURL.absoluteString)
        guard updated != config else { return }
        try await files.replaceNotificationConfig(try updated.encoded())
    }

    /// Revokes this device on one Host: the Host's entries (this device
    /// token with the Host's Notification Key) and its seen marks leave the
    /// Host in one operation, then the local Notification Key record is
    /// dropped — in that order, so a failed remote removal keeps the key that
    /// still-armed pushes need. Other Hosts' entries of this device stay.
    /// Removing a device that was never registered is a no-op.
    package func remove(
        host: Host,
        deviceToken: APNSDeviceToken,
        over files: any HostNotificationFiles
    ) async throws {
        let owner = try registrationOwner(for: host, deviceToken: deviceToken)
        let keyID = try keys.record(forHost: host.id)?.keyID
        try await dropEntries(over: files, seenMarksOf: keyID) { file in
            owner.map { file.removing($0) } ?? file
        }
        try keys.removeRecord(forHost: host.id)
    }

    /// Revokes this device on a Host about to be removed (#414): drops every
    /// entry carrying the Host's Notification Key and keeps the local record.
    /// It needs no device token, so it works before APNs has answered or
    /// after notification permission was withdrawn. A Host whose entry
    /// another Host of the same session already took over (#412) sees no
    /// write; without a stored key nothing is read. The device's seen marks go
    /// with its entry.
    package func revoke(host: Host, over files: any HostNotificationFiles) async throws {
        guard let record = try keys.record(forHost: host.id) else { return }
        try await dropEntries(over: files, seenMarksOf: record.keyID) { $0.removing(key: record.key) }
    }

    /// Replaces the registration file with `drop` applied, under the gate, only
    /// when an entry left it, and removes the seen marks of `keyID` with it: the
    /// entry first, so a retry after a failure in between still finds the marks.
    private func dropEntries(
        over files: any HostNotificationFiles,
        seenMarksOf keyID: String?,
        _ drop: @Sendable (NotificationRegistrationFile) -> NotificationRegistrationFile
    ) async throws {
        try await exclusively {
            if let data = try await files.readNotificationRegistration() {
                let file = try NotificationRegistrationFile.decode(data)
                let updated = drop(file)
                if updated != file {
                    try await files.replaceNotificationRegistration(try updated.encoded())
                }
            }
            if let keyID { try await files.removeSeenMarks(keyID: keyID) }
        }
    }

    /// Replaces this device's seen marks on a core Host, under the gate turning
    /// notifications off holds, and only if `isWanted` still says so there: marks
    /// written after their removal would stay behind. Returns whether it wrote.
    package func writeSeenMarks(
        _ contents: Data, keyID: String, over files: any HostNotificationFiles,
        isWanted: @escaping @MainActor @Sendable () -> Bool
    ) async throws -> Bool {
        try await exclusively {
            guard await isWanted() else { return false }
            try await files.replaceSeenMarks(contents, keyID: keyID)
            return true
        }
    }

    /// Writes the tidied registration file (see
    /// `NotificationRegistrationFile.tidied(for:deviceToken:heldKeys:)`) when
    /// the Host's own entry predates its current session or an entry of this
    /// device carries a key it no longer holds, and returns the file the Host
    /// holds afterwards. Re-reads the file and the held keys under the gate,
    /// so a write that landed since the caller's plain read is kept; idempotent.
    package func migrate(
        host: Host,
        deviceToken: APNSDeviceToken,
        over files: any HostNotificationFiles
    ) async throws -> NotificationRegistrationFile {
        let owner = try registrationOwner(for: host, deviceToken: deviceToken)
        let keys = keys
        let tokenHex = deviceToken.hex
        return try await exclusively {
            let file = try NotificationRegistrationFile.decode(
                try await files.readNotificationRegistration())
            let tidied = file.tidied(
                for: owner, deviceToken: tokenHex,
                heldKeys: try? keys.allRecords().map(\.key))
            guard tidied.file != file else { return file }
            try await files.replaceNotificationRegistration(try tidied.file.encoded())
            for keyID in tidied.orphanKeyIDs {
                try? await files.removeSeenMarks(keyID: keyID)
            }
            return tidied.file
        }
    }

    /// Writes this device's Live Activity push token into the Host's own
    /// registration entry, first dropping that token from every other entry.
    /// The Host must already be registered — there is no entry to hang the
    /// token on otherwise, and inventing one would omit the Notification
    /// Key the plugin still needs for alerts.
    package func setLiveActivityToken(
        tokenHex: String,
        startedAt: Date,
        hostID: Host.ID,
        deviceToken: APNSDeviceToken,
        pinnedPaneIDs: [String] = [],
        rowLayout: AgentRowLayout? = nil,
        hostName: String? = nil,
        over files: any HostNotificationFiles,
        diagnose: (@Sendable (String) async -> Void)? = nil
    ) async throws {
        let owner = try await liveActivityOwner(hostID: hostID, deviceToken: deviceToken)
        try await rewrite(
            for: owner, over: files, diagnose: diagnose,
            prepare: { $0.strippingLiveActivity(token: tokenHex, keepingOwnEntryOf: owner) }
        ) { file in
            guard let owner else { throw NotificationRegistrationError.deviceNotRegistered }
            return try file.settingLiveActivity(
                token: tokenHex, startedAt: startedAt, for: owner,
                pinnedPaneIDs: pinnedPaneIDs, rowLayout: rowLayout, hostName: hostName)
        }
    }

    /// Updates `pinned_pane_ids` (and the row layout, when given) on the
    /// Host's own `live_activity` object. No-op while that field is absent
    /// or the Host has no entry: the next token write carries the current
    /// preferences anyway.
    package func setLiveActivityPinnedPaneIDs(
        _ pinnedPaneIDs: [String],
        rowLayout: AgentRowLayout? = nil,
        hostName: String? = nil,
        hostID: Host.ID,
        deviceToken: APNSDeviceToken,
        over files: any HostNotificationFiles
    ) async throws {
        guard let owner = try await liveActivityOwner(hostID: hostID, deviceToken: deviceToken)
        else { return }
        try await rewrite(for: owner, over: files) { file in
            var updated = try file.settingLiveActivityPinnedPaneIDs(pinnedPaneIDs, for: owner)
            if let rowLayout {
                updated = try updated.settingLiveActivityRowLayout(
                    rowLayout, hostName: hostName, for: owner)
            }
            return updated
        }
    }

    /// Drops `live_activity` from the Host's own entry, leaving the rest of
    /// the object (alert token, key, notify flags, unknown fields) intact.
    /// `liveActivityToken` is the token last written for this Host, when
    /// known: it limits the own-entry clear to that token, and without an
    /// own entry it finds the stale copy. An unregistered Host is a no-op.
    package func clearLiveActivityToken(
        _ liveActivityToken: String?,
        hostID: Host.ID,
        deviceToken: APNSDeviceToken,
        over files: any HostNotificationFiles
    ) async throws {
        let owner = try await liveActivityOwner(hostID: hostID, deviceToken: deviceToken)
        try await rewrite(for: owner, over: files) { file in
            file.clearingLiveActivity(token: liveActivityToken, for: owner)
        }
    }

    /// The owner the Live Activity writes act for, resolved by Host id.
    private func liveActivityOwner(
        hostID: Host.ID, deviceToken: APNSDeviceToken
    ) async throws -> NotificationRegistrationOwner? {
        guard let key = try keys.record(forHost: hostID)?.key else { return nil }
        return NotificationRegistrationOwner(
            deviceToken: deviceToken.hex, key: key, session: await hostSession(hostID))
    }

    /// One read-modify-write of the registration file: normalizes the Host's
    /// own entry toward its session, applies `prepare` then `change`, and
    /// replaces the file only when the result differs from what was read. A
    /// `change` that throws still persists the normalized, prepared file
    /// when that differs, then rethrows.
    private func rewrite(
        for owner: NotificationRegistrationOwner?,
        over files: any HostNotificationFiles,
        diagnose: (@Sendable (String) async -> Void)? = nil,
        prepare: @escaping @Sendable (NotificationRegistrationFile) -> NotificationRegistrationFile = {
            $0
        },
        change: @escaping @Sendable (NotificationRegistrationFile) throws
            -> NotificationRegistrationFile
    ) async throws {
        try await exclusively {
            try await rewriteUnderGate(
                for: owner, over: files, diagnose: diagnose, prepare: prepare, change: change)
        }
    }

    private func rewriteUnderGate(
        for owner: NotificationRegistrationOwner?,
        over files: any HostNotificationFiles,
        diagnose: (@Sendable (String) async -> Void)?,
        prepare: (NotificationRegistrationFile) -> NotificationRegistrationFile,
        change: (NotificationRegistrationFile) throws -> NotificationRegistrationFile
    ) async throws {
        try Task.checkCancellation()
        await diagnose?("registration read started")
        let registration = try await files.readNotificationRegistration()
        await diagnose?("registration read completed")
        try Task.checkCancellation()
        let file = try NotificationRegistrationFile.decode(registration)
        await diagnose?("registration decoded")
        let base = prepare(owner.map { file.normalized(for: $0) } ?? file)
        let updated: NotificationRegistrationFile
        do {
            updated = try change(base)
        } catch {
            if base != file {
                try await files.replaceNotificationRegistration(try base.encoded())
            }
            throw error
        }
        guard updated != file else { return }
        let contents = try updated.encoded()
        await diagnose?("registration encoded")
        try Task.checkCancellation()
        try await files.replaceNotificationRegistration(contents)
        await diagnose?("registration replaced")
    }

    /// Runs one registration-file read-modify-write under the shared gate,
    /// or directly when this ceremony has none.
    private func exclusively<Value: Sendable>(
        _ operation: @Sendable () async throws -> Value
    ) async throws -> Value {
        guard let gate else { return try await operation() }
        return try await gate.run(operation)
    }

    /// The Host's key record: the existing key when one is stored (the
    /// service extension must keep decrypting with the key the Host already
    /// holds), refreshed with the current display name; a fresh key
    /// otherwise.
    private func hostRecord(hostID: UUID, hostName: String) throws -> NotificationKeyRecord {
        let key = try keys.record(forHost: hostID)?.key ?? NotificationKeyStore.generateKey()
        return NotificationKeyRecord(hostID: hostID, hostName: hostName, key: key)
    }
}

package extension Host {
    /// The session value a registration entry carries for this Host: "" for
    /// the default Herdr TUI session, otherwise the session name. An endpoint
    /// Host carries the session its socket names, as its hooks derive it
    /// (ADR 0023); any other fixed socket path (test fixtures only) counts as
    /// the default session. A herdr-core Host carries its core session's folder
    /// name, and a tmux Host carries `tmux/<socket name>`, which is what the
    /// Host Helper follows (ADRs 0033 and 0046).
    var notificationSession: String {
        if serverKind == .herdrCore {
            return HerdrCoreSessionName.normalized(sessionName)
        }
        if serverKind == .tmux {
            return "tmux/\(tmuxSocketName)"
        }
        if serverKind == .rex {
            return "rex"
        }
        if let herdrEndpoint {
            return herdrEndpoint.session
        }
        return switch socketLocation {
        case .defaultSession, .absolutePath: ""
        case .namedSession(let name): name
        }
    }
}

package extension NotificationKeyStore {
    /// Process-shared store for the main app, backed by an in-memory cache over
    /// the shared-access-group Keychain so main-actor observers (Live Activities,
    /// notification preference checks) never block on repeated `SecItemCopyMatching`
    /// IPC. Extensions keep uncached `NotificationKeyStore()` reads so keys saved
    /// by the app are visible across processes immediately.
    static let appShared = NotificationKeyStore(
        secrets: CachedSecretStore(
            base: KeychainSecretStore(
                service: NotificationKeyStore.service,
                accessGroup: NotificationKeyStore.sharedAccessGroup)))
}

/// Thread-safe write-through cache over a `SecretStore` whose sole writer is
/// this process. Errors are never cached.
package final class CachedSecretStore: SecretStore, @unchecked Sendable {
    private let base: any SecretStore
    private let lock = NSLock()
    private var cachedAccounts: [String: Data?] = [:]
    private var hasLoadedAll = false
    private var mutationGeneration: UInt64 = 0

    package init(base: any SecretStore) {
        self.base = base
    }

    package func read(account: String) throws -> Data? {
        let generation: UInt64? = lock.withLock {
            if cachedAccounts[account] != nil || hasLoadedAll {
                return nil
            }
            return mutationGeneration
        }
        guard let generation else {
            return lock.withLock { cachedAccounts[account] ?? nil }
        }
        let value = try base.read(account: account)
        return lock.withLock {
            if mutationGeneration == generation, cachedAccounts[account] == nil {
                cachedAccounts[account] = .some(value)
            }
            return cachedAccounts[account] ?? value
        }
    }

    package func readAll() throws -> [String: Data] {
        let state: (cached: [String: Data]?, generation: UInt64) = lock.withLock {
            if hasLoadedAll {
                return (cachedAccounts.compactMapValues { $0 }, mutationGeneration)
            }
            return (nil, mutationGeneration)
        }
        if let cached = state.cached {
            return cached
        }
        let all = try base.readAll()
        lock.withLock {
            if mutationGeneration == state.generation {
                cachedAccounts = all.mapValues { Optional($0) }
                hasLoadedAll = true
            }
        }
        return all
    }

    package func write(_ secret: Data, account: String) throws {
        do {
            try base.write(secret, account: account)
            lock.withLock {
                mutationGeneration &+= 1
                cachedAccounts[account] = .some(secret)
            }
        } catch {
            lock.withLock {
                mutationGeneration &+= 1
                cachedAccounts.removeValue(forKey: account)
                hasLoadedAll = false
            }
            throw error
        }
    }

    package func removeSecret(account: String) throws {
        do {
            try base.removeSecret(account: account)
            lock.withLock {
                mutationGeneration &+= 1
                cachedAccounts[account] = .some(nil)
            }
        } catch {
            lock.withLock {
                mutationGeneration &+= 1
                cachedAccounts.removeValue(forKey: account)
                hasLoadedAll = false
            }
            throw error
        }
    }
}
