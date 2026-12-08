import Foundation
import Observation
import HeelerCore

/// Retains lazily opened shell PTYs across destination changes, sharing
/// the Host-wide three-terminal budget with retained Agent Attach.
@MainActor
@Observable
package final class TerminalConnectionPool {
    package enum Failure: Error, LocalizedError {
        case alreadyVisible
        case allConnectionsVisible

        package var errorDescription: String? {
            switch self {
            case .alreadyVisible:
                String(localized: "This terminal is already open in another window.")
            case .allConnectionsVisible:
                String(localized: "Close another terminal view on this Host before opening this terminal.")
            }
        }
    }

    package struct Key: Hashable {
        package let hostID: Host.ID
        package let identity: ShellTerminalIdentity

        package init(
            hostID: Host.ID,
            identity: ShellTerminalIdentity
        ) {
            self.hostID = hostID
            self.identity = identity
        }
    }

    @MainActor
    @Observable
    package final class Entry {
        @ObservationIgnored package let store: ShellTerminalStore
        @ObservationIgnored package let surfaceRetention = TerminalSurfaceRetention()
        @ObservationIgnored fileprivate let retentionID = UUID()
        @ObservationIgnored fileprivate let corePin: TerminalCorePin?
        @ObservationIgnored fileprivate let retainsWhenHidden: Bool
        @ObservationIgnored fileprivate let lifetime: Lifetime
        @ObservationIgnored fileprivate var ownerID: UUID?
        @ObservationIgnored fileprivate var ownerSceneID: UUID?
        @ObservationIgnored fileprivate var isPresented: (@MainActor () -> Bool)?
        @ObservationIgnored fileprivate var selectionID: UUID
        @ObservationIgnored fileprivate var idleSince: Date?
        @ObservationIgnored fileprivate var idleID: UUID?
        @ObservationIgnored fileprivate var expiry: Task<Void, Never>?
        package private(set) var isRetained = true

        fileprivate var isVisible: Bool { ownerID != nil && (isPresented?() ?? false) }
        fileprivate var isOverAndLeft: Bool { !isVisible && store.terminalStatus == .finished }

        fileprivate func keepsToAnotherCore(than pin: TerminalCorePin?) -> Bool {
            guard let pin, let corePin else { return false }
            return !corePin.keepsToSameCore(as: pin)
        }

        fileprivate func markEvicted() {
            isRetained = false
            lifetime.retained = false
            isPresented = nil
        }

        fileprivate init(
            store: ShellTerminalStore, lifetime: Lifetime, ownerID: UUID, selectionID: UUID,
            corePin: TerminalCorePin?, retainsWhenHidden: Bool,
            isPresented: @escaping @MainActor () -> Bool
        ) {
            self.store = store
            self.corePin = corePin
            self.retainsWhenHidden = retainsWhenHidden
            self.lifetime = lifetime
            self.ownerID = ownerID
            self.selectionID = selectionID
            self.isPresented = isPresented
        }
    }

    @MainActor
    fileprivate final class Lifetime {
        var retained = true
    }

    package private(set) var entries: [Key: Entry] = [:]
    package let idleTimeout: Duration
    package let maximumShellsPerHost: Int
    @ObservationIgnored private let budget: TerminalRetentionBudget
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private var mutationTails: [Host.ID: (id: UInt64, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var mutationSequence: UInt64 = 0
    @ObservationIgnored private var hostEpochs: [Host.ID: UInt64] = [:]

    package init(
        idleTimeout: Duration = .seconds(300),
        maximumShellsPerHost: Int = 5,
        budget: TerminalRetentionBudget = TerminalRetentionBudget(),
        now: @escaping @MainActor () -> Date = Date.init
    ) {
        self.idleTimeout = idleTimeout
        self.maximumShellsPerHost = max(1, min(maximumShellsPerHost, 5))
        self.budget = budget
        self.now = now
    }

    /// Returns the existing renderer and PTY for a target, or creates an
    /// unstarted pipeline. Its first layout supplies the size and opens SSH.
    /// Mutations serialize through teardown, so eviction never temporarily
    /// exceeds the budget and a second tap cannot create another owner.
    ///
    /// `sceneID` is the owner's window; see `mayClaim`. `corePin` is what `runTerminal`
    /// keeps to: this window's pipeline on another core makes way for a new one.
    package func select(
        hostID: Host.ID,
        identity: ShellTerminalIdentity,
        ownerID: UUID,
        sceneID: UUID? = nil,
        generation: UInt64?,
        corePin: TerminalCorePin? = nil,
        retainsWhenHidden: Bool = true,
        isPresented: @escaping @MainActor () -> Bool = { true },
        runTerminal: @escaping TerminalSessionRunner
    ) async throws -> Entry {
        let selectionID = UUID()
        let hostEpoch = hostEpochs[hostID, default: 0]
        let previous = mutationTails[hostID]?.task
        let task = Task { @MainActor [self] in
            await previous?.value
            try Task.checkCancellation()
            guard hostEpochs[hostID, default: 0] == hostEpoch else {
                throw CancellationError()
            }
            let key = Key(hostID: hostID, identity: identity)
            if let entry = entries[key],
                entry.isOverAndLeft
                    || (entry.keepsToAnotherCore(than: corePin) && mayClaim(entry, ownerID: ownerID, sceneID: sceneID))
            {
                await removeEntry(key)
                try Task.checkCancellation()
                guard hostEpochs[hostID, default: 0] == hostEpoch else {
                    throw CancellationError()
                }
            }
            if let entry = entries[key] {
                guard mayClaim(entry, ownerID: ownerID, sceneID: sceneID) else {
                    throw Failure.alreadyVisible
                }
                claim(
                    entry, key: key, ownerID: ownerID, sceneID: sceneID,
                    selectionID: selectionID, generation: generation, isPresented: isPresented)
                return entry
            }
            while entries.keys.filter({ $0.hostID == hostID }).count >= maximumShellsPerHost {
                let candidate = entries.filter { $0.key.hostID == hostID && !$0.value.isVisible }
                    .min { ($0.value.idleSince ?? .distantFuture) < ($1.value.idleSince ?? .distantFuture) }
                guard let candidate else { throw Failure.allConnectionsVisible }
                await removeEntry(candidate.key)
                try Task.checkCancellation()
                guard hostEpochs[hostID, default: 0] == hostEpoch else {
                    throw CancellationError()
                }
            }
            let lifetime = Lifetime()
            let store = ShellTerminalStore(
                identity: identity,
                transportGeneration: generation,
                takeover: false,
                isOnStage: { lifetime.retained },
                runTerminal: runTerminal)
            let entry = Entry(
                store: store, lifetime: lifetime, ownerID: ownerID, selectionID: selectionID,
                corePin: corePin, retainsWhenHidden: retainsWhenHidden, isPresented: isPresented)
            entry.ownerSceneID = sceneID
            do {
                try await budget.admit(
                    key: budgetKey(key), ownerID: entry.retentionID,
                    isVisible: { [weak entry] in entry?.isVisible ?? false },
                    onEvict: { [weak self, weak entry] in
                        guard let self, let entry else { return }
                        if self.entries[key] === entry {
                            await self.removeEntry(key)
                        } else {
                            entry.markEvicted()
                        }
                    })
                try Task.checkCancellation()
                guard entry.lifetime.retained, hostEpochs[hostID, default: 0] == hostEpoch else {
                    throw CancellationError()
                }
                entries[key] = entry
                return entry
            } catch {
                entry.expiry?.cancel()
                entry.markEvicted()
                await entry.store.leave().value
                entry.surfaceRetention.clear()
                budget.remove(key: budgetKey(key), ownerID: entry.retentionID)
                throw error
            }
        }
        recordMutationTail(for: hostID, wrapping: Task { @MainActor in _ = await task.result })
        return try await withTaskCancellationHandler {
            let entry = try await task.value
            if Task.isCancelled {
                if entry.selectionID == selectionID {
                    release(hostID: hostID, identity: identity, ownerID: ownerID)
                }
                throw CancellationError()
            }
            return entry
        } onCancel: {
            task.cancel()
        }
    }

    /// Claims a pooled pipeline at once for an owner coming back to it, as
    /// `select` would once its turn came, so a screen returning to a
    /// retained terminal draws it from its first frame instead of a moment
    /// of Opening Terminal. Nil when nothing is pooled for the target or
    /// another owner holds it; `select` then decides. Safe beside queued
    /// mutations: expiry and teardown re-check the owner before removing an
    /// entry, and a removal that wins leaves the screen to `select` again.
    package func reclaim(
        hostID: Host.ID,
        identity: ShellTerminalIdentity,
        ownerID: UUID,
        sceneID: UUID? = nil,
        generation: UInt64?,
        corePin: TerminalCorePin? = nil,
        isPresented: @escaping @MainActor () -> Bool = { true }
    ) -> Entry? {
        let key = Key(hostID: hostID, identity: identity)
        guard let entry = entries[key], !entry.isOverAndLeft, !entry.keepsToAnotherCore(than: corePin),
            mayClaim(entry, ownerID: ownerID, sceneID: sceneID)
        else { return nil }
        claim(
            entry, key: key, ownerID: ownerID, sceneID: sceneID, selectionID: UUID(),
            generation: generation, isPresented: isPresented)
        return entry
    }

    /// Another window's screen may not take a terminal it shows. A screen in
    /// the owner's own window may: one window shows one terminal screen, so
    /// the owner is a screen SwiftUI replaced, as a size-class change does
    /// by remounting the detail. That screen still reads as selected when it
    /// disappears, so it never releases; its late release, keyed to its own
    /// `ownerID`, then finds nothing to undo.
    private func mayClaim(_ entry: Entry, ownerID: UUID, sceneID: UUID?) -> Bool {
        guard let owner = entry.ownerID, owner != ownerID else { return true }
        return sceneID != nil && entry.ownerSceneID == sceneID
    }

    private func claim(
        _ entry: Entry, key: Key, ownerID: UUID, sceneID: UUID?, selectionID: UUID,
        generation: UInt64?, isPresented: @escaping @MainActor () -> Bool
    ) {
        entry.expiry?.cancel()
        entry.expiry = nil
        entry.ownerID = ownerID
        entry.ownerSceneID = sceneID
        entry.selectionID = selectionID
        entry.isPresented = isPresented
        entry.idleSince = nil
        entry.idleID = nil
        budget.touch(key: budgetKey(key), ownerID: entry.retentionID)
        entry.store.setTerminalViewed(true)
        entry.store.transportGenerationDidChange(generation)
    }

    /// Deselecting stops accepting user input but preserves the renderer and
    /// live output until expiry, eviction, Host replacement, or suspension.
    ///
    /// `keepingKeyboard` is a departure whose keyboard the next screen takes
    /// over; the surface then keeps first responder until that claim.
    package func release(
        hostID: Host.ID, identity: ShellTerminalIdentity, ownerID: UUID, keepingKeyboard: Bool = false
    ) {
        let key = Key(hostID: hostID, identity: identity)
        guard let entry = entries[key], entry.ownerID == ownerID else { return }
        entry.ownerID = nil
        entry.ownerSceneID = nil
        entry.isPresented = nil
        entry.idleSince = now()
        let idleID = UUID()
        entry.idleID = idleID
        entry.store.cancelPaste()
        entry.store.setTerminalViewed(false)
        entry.surfaceRetention.detachCallbacks(keepingKeyboard: keepingKeyboard)
        entry.expiry?.cancel()
        guard entry.retainsWhenHidden else {
            entry.expiry = nil
            entry.markEvicted()
            entries.removeValue(forKey: key)
            let leaving = entry.store.leave()
            enqueueMutation(for: hostID) {
                await leaving.value
                entry.surfaceRetention.clear(keepingKeyboard: keepingKeyboard)
                self.budget.remove(key: self.budgetKey(key), ownerID: entry.retentionID)
            }
            return
        }
        budget.markIdle(key: budgetKey(key), ownerID: entry.retentionID)
        let timeout = idleTimeout
        entry.expiry = Task { @MainActor [weak self, weak entry] in
            do { try await Task.sleep(for: timeout) } catch { return }
            guard let self, let entry else { return }
            await self.mutate(for: hostID) {
                guard entry.ownerID == nil, entry.idleID == idleID,
                    self.entries[key] === entry else { return }
                await self.removeEntry(key)
            }
        }
    }

    /// A closed window's screen still reads as selected when it disappears,
    /// so it never releases. Left alone, its terminal would read as open in a
    /// window that no longer exists, hold its slot, and never start its timer.
    /// `applies` names the Hosts whose terminals follow their window.
    package func sceneDidEnd(_ sceneID: UUID, where applies: (Host.ID) -> Bool) {
        for (key, entry) in entries where entry.ownerSceneID == sceneID && applies(key.hostID) {
            guard let ownerID = entry.ownerID else { continue }
            release(hostID: key.hostID, identity: key.identity, ownerID: ownerID)
        }
    }

    package func localViewportText(hostID: Host.ID, paneID: String) -> String? {
        for (key, entry) in entries where key.hostID == hostID && key.identity.paneID == paneID {
            guard entry.store.terminalStatus == .live else { continue }
            if let text = entry.store.localViewportText, !text.isEmpty {
                return text
            }
        }
        return nil
    }

    package func remove(hostID: Host.ID, identity: ShellTerminalIdentity) async {
        await mutate(for: hostID) { await self.removeEntry(Key(hostID: hostID, identity: identity)) }
    }

    @discardableResult
    package func beginRemoveHost(_ hostID: Host.ID) -> Task<Void, Never> {
        hostEpochs[hostID, default: 0] &+= 1
        let detached: [(Key, Entry, Task<Void, Never>)] = entries.keys
            .filter { $0.hostID == hostID }
            .compactMap { key in
                guard let entry = entries.removeValue(forKey: key) else { return nil }
                entry.expiry?.cancel()
                entry.markEvicted()
                return (key, entry, entry.store.leave())
            }
        return enqueueMutation(for: hostID) {
            await self.finishDetached(detached)
        }
    }

    package func removeHost(_ hostID: Host.ID) async {
        await beginRemoveHost(hostID).value
    }

    package func suspend() async {
        let hostIDs = Set(entries.keys.map(\.hostID)).union(mutationTails.keys)
        let tasks = hostIDs.map { hostID in
            Task { @MainActor in
                await self.mutate(for: hostID) {
                    let keys = self.entries.keys.filter { $0.hostID == hostID }
                    await self.removeEntries(keys)
                }
            }
        }
        await withTaskGroup(of: Void.self) { group in
            for task in tasks {
                group.addTask { await task.value }
            }
        }
    }

    package func transportGenerationDidChange(
        _ generation: UInt64?, for hostID: Host.ID,
        isCurrent: @escaping @MainActor () -> Bool = { true }
    ) async {
        await mutate(for: hostID) {
            guard isCurrent() else { return }
            var idleKeys: [Key] = []
            for key in self.entries.keys.filter({ $0.hostID == hostID }) {
                guard let entry = self.entries[key] else { continue }
                if entry.ownerID == nil {
                    idleKeys.append(key)
                } else {
                    entry.store.transportGenerationDidChange(generation)
                }
            }
            await self.removeEntries(idleKeys)
        }
    }

    package func reconcile(
        hostID: Host.ID,
        identities: Set<ShellTerminalIdentity>,
        serverInstance: String? = nil,
        isCurrent: @escaping @MainActor () -> Bool = { true }
    ) async {
        await mutate(for: hostID) {
            guard isCurrent() else { return }
            var evictedKeys: [Key] = []
            for key in self.entries.keys.filter({ $0.hostID == hostID }) {
                guard let entry = self.entries[key] else { continue }
                let leftServer = entry.ownerID == nil
                    && serverInstance.flatMap { server in entry.corePin.map { !$0.admits(server) } } == true
                if leftServer || !identities.contains(key.identity) {
                    evictedKeys.append(key)
                }
            }
            await self.removeEntries(evictedKeys)
        }
    }

    package func expireIdle() async {
        let hostIDs = Set(entries.keys.map(\.hostID))
        let tasks = hostIDs.map { hostID in
            Task { @MainActor in
                await self.mutate(for: hostID) {
                    let cutoff = self.now().addingTimeInterval(-self.idleTimeout.timeInterval)
                    let expired = self.entries.keys.filter { key in
                        guard key.hostID == hostID,
                            let entry = self.entries[key], entry.ownerID == nil,
                            let idleSince = entry.idleSince, idleSince <= cutoff
                        else { return false }
                        return true
                    }
                    await self.removeEntries(expired)
                }
            }
        }
        await withTaskGroup(of: Void.self) { group in
            for task in tasks {
                group.addTask { await task.value }
            }
        }
    }

    private func removeEntries(_ keys: [Key]) async {
        guard !keys.isEmpty else { return }
        let detached: [(Key, Entry, Task<Void, Never>)] = keys.compactMap { key in
            guard let entry = entries.removeValue(forKey: key) else { return nil }
            entry.expiry?.cancel()
            entry.markEvicted()
            return (key, entry, entry.store.leave())
        }
        await finishDetached(detached)
    }

    private func finishDetached(_ detached: [(Key, Entry, Task<Void, Never>)]) async {
        guard !detached.isEmpty else { return }
        if detached.count == 1 {
            let (key, entry, leaving) = detached[0]
            await leaving.value
            entry.surfaceRetention.clear()
            budget.remove(key: budgetKey(key), ownerID: entry.retentionID)
            return
        }
        await withTaskGroup(of: Void.self) { group in
            for (_, _, leaving) in detached {
                group.addTask { await leaving.value }
            }
        }
        for (key, entry, _) in detached {
            entry.surfaceRetention.clear()
            budget.remove(key: budgetKey(key), ownerID: entry.retentionID)
        }
    }

    private func removeEntry(_ key: Key) async {
        guard let entry = entries.removeValue(forKey: key) else { return }
        entry.expiry?.cancel()
        entry.markEvicted()
        await entry.store.leave().value
        entry.surfaceRetention.clear()
        budget.remove(key: budgetKey(key), ownerID: entry.retentionID)
    }

    private func budgetKey(_ key: Key) -> TerminalRetentionBudget.Key {
        .init(hostID: key.hostID, terminalID: key.identity.terminalID)
    }

    private func recordMutationTail(for hostID: Host.ID, wrapping task: Task<Void, Never>) {
        mutationSequence &+= 1
        let id = mutationSequence
        mutationTails[hostID] = (id, task)
        Task { @MainActor [weak self] in
            await task.value
            guard self?.mutationTails[hostID]?.id == id else { return }
            self?.mutationTails.removeValue(forKey: hostID)
        }
    }

    @discardableResult
    private func enqueueMutation(
        for hostID: Host.ID,
        _ operation: @escaping @MainActor () async -> Void
    ) -> Task<Void, Never> {
        let previous = mutationTails[hostID]?.task
        let task = Task { @MainActor in
            await previous?.value
            await operation()
        }
        recordMutationTail(for: hostID, wrapping: task)
        return task
    }

    private func mutate(
        for hostID: Host.ID,
        _ operation: @escaping @MainActor () async -> Void
    ) async {
        await enqueueMutation(for: hostID, operation).value
    }
}

private extension Duration {
    var timeInterval: TimeInterval {
        let value = components
        return Double(value.seconds) + Double(value.attoseconds) / 1e18
    }
}
