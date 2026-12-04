import Foundation
import Observation

/// Retains lazily opened shell PTYs across destination changes, sharing
/// the Host-wide three-terminal budget with retained Agent Attach.
@MainActor
@Observable
final class TerminalConnectionPool {
    enum Failure: Error, LocalizedError {
        case alreadyVisible
        case allConnectionsVisible

        var errorDescription: String? {
            switch self {
            case .alreadyVisible:
                String(localized: "This terminal is already open in another window.")
            case .allConnectionsVisible:
                String(localized: "Close another terminal view on this Host before opening this terminal.")
            }
        }
    }

    struct Key: Hashable {
        let hostID: Host.ID
        let identity: ShellTerminalIdentity
    }

    @MainActor
    final class Entry {
        let store: ShellTerminalStore
        let surfaceRetention = TerminalSurfaceRetention()
        fileprivate let retentionID = UUID()
        fileprivate let corePin: TerminalCorePin?
        fileprivate let retainsWhenHidden: Bool
        fileprivate let lifetime: Lifetime
        fileprivate var ownerID: UUID?
        /// The window the owner shows in; see `mayClaim`.
        fileprivate var ownerSceneID: UUID?
        fileprivate var isPresented: (@MainActor () -> Bool)?
        fileprivate var selectionID: UUID
        fileprivate var idleSince: Date?
        fileprivate var idleID: UUID?
        fileprivate var expiry: Task<Void, Never>?

        fileprivate var isVisible: Bool { ownerID != nil && (isPresented?() ?? false) }
        /// Only a core Terminal ends this way. Nobody is looking at it, so opening
        /// its address again means whatever runs there now.
        fileprivate var isOverAndLeft: Bool { !isVisible && store.terminalStatus == .finished }

        /// Whether this is another Terminal than the one `pin` keeps to, however its
        /// identity reads: addresses do not cross cores.
        fileprivate func keepsToAnotherCore(than pin: TerminalCorePin?) -> Bool {
            guard let pin, let corePin else { return false }
            return !corePin.keepsToSameCore(as: pin)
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

    private(set) var entries: [Key: Entry] = [:]
    let idleTimeout: Duration
    let maximumShellsPerHost: Int
    @ObservationIgnored private let budget: TerminalRetentionBudget
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private var mutationTail: Task<Void, Never>?
    @ObservationIgnored private var hostEpochs: [Host.ID: UInt64] = [:]

    init(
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
    func select(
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
        let previous = mutationTail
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
                            entry.lifetime.retained = false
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
                entry.lifetime.retained = false
                entry.isPresented = nil
                await entry.store.leave().value
                entry.surfaceRetention.clear()
                budget.remove(key: budgetKey(key), ownerID: entry.retentionID)
                throw error
            }
        }
        mutationTail = Task { _ = await task.result }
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
    func reclaim(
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
    func release(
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
            entry.lifetime.retained = false
            entries.removeValue(forKey: key)
            let leaving = entry.store.leave()
            enqueueMutation {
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
            await self.mutate {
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
    func sceneDidEnd(_ sceneID: UUID, where applies: (Host.ID) -> Bool) {
        for (key, entry) in entries where entry.ownerSceneID == sceneID && applies(key.hostID) {
            guard let ownerID = entry.ownerID else { continue }
            release(hostID: key.hostID, identity: key.identity, ownerID: ownerID)
        }
    }

    func remove(hostID: Host.ID, identity: ShellTerminalIdentity) async {
        await mutate { await self.removeEntry(Key(hostID: hostID, identity: identity)) }
    }

    @discardableResult
    func beginRemoveHost(_ hostID: Host.ID) -> Task<Void, Never> {
        hostEpochs[hostID, default: 0] &+= 1
        let detached: [(Key, Entry, Task<Void, Never>)] = entries.keys
            .filter { $0.hostID == hostID }
            .compactMap { key in
                guard let entry = entries.removeValue(forKey: key) else { return nil }
                entry.expiry?.cancel()
                entry.lifetime.retained = false
                entry.isPresented = nil
                return (key, entry, entry.store.leave())
            }
        return enqueueMutation {
            for (key, entry, leaving) in detached {
                await leaving.value
                entry.surfaceRetention.clear()
                self.budget.remove(key: self.budgetKey(key), ownerID: entry.retentionID)
            }
        }
    }

    func removeHost(_ hostID: Host.ID) async {
        await beginRemoveHost(hostID).value
    }

    func suspend() async {
        await mutate {
            for key in Array(self.entries.keys) { await self.removeEntry(key) }
        }
    }

    /// Discard idle pipelines from an obsolete transport; a visible pipeline
    /// keeps its identity and uses the existing foreground recovery logic.
    func transportGenerationDidChange(
        _ generation: UInt64?, for hostID: Host.ID,
        isCurrent: @escaping @MainActor () -> Bool = { true }
    ) async {
        await mutate {
            guard isCurrent() else { return }
            for key in self.entries.keys.filter({ $0.hostID == hostID }) {
                guard isCurrent() else { return }
                guard let entry = self.entries[key] else { continue }
                if entry.ownerID == nil {
                    await self.removeEntry(key)
                } else {
                    entry.store.transportGenerationDidChange(generation)
                }
            }
        }
    }

    /// Reconcile only with an authoritative snapshot from the current Host.
    /// `serverInstance` is set only on tmux and Rex Hosts, where a server restart
    /// over the same SSH connection does not bump `transportGeneration`, and a
    /// tmux one can reuse `%0`. An idle entry pinned to another instance goes.
    func reconcile(
        hostID: Host.ID,
        identities: Set<ShellTerminalIdentity>,
        serverInstance: String? = nil,
        isCurrent: @escaping @MainActor () -> Bool = { true }
    ) async {
        await mutate {
            guard isCurrent() else { return }
            for key in self.entries.keys.filter({ $0.hostID == hostID }) {
                guard isCurrent() else { return }
                guard let entry = self.entries[key] else { continue }
                let leftServer = entry.ownerID == nil
                    && serverInstance.flatMap { server in entry.corePin.map { !$0.admits(server) } } == true
                if leftServer || !identities.contains(key.identity) {
                    await self.removeEntry(key)
                }
            }
        }
    }

    func expireIdle() async {
        await mutate {
            let cutoff = self.now().addingTimeInterval(-self.idleTimeout.timeInterval)
            for key in Array(self.entries.keys) {
                guard let entry = self.entries[key], entry.ownerID == nil,
                    let idleSince = entry.idleSince, idleSince <= cutoff else { continue }
                await self.removeEntry(key)
            }
        }
    }

    private func removeEntry(_ key: Key) async {
        guard let entry = entries.removeValue(forKey: key) else { return }
        entry.expiry?.cancel()
        entry.lifetime.retained = false
        entry.isPresented = nil
        await entry.store.leave().value
        entry.surfaceRetention.clear()
        budget.remove(key: budgetKey(key), ownerID: entry.retentionID)
    }

    private func budgetKey(_ key: Key) -> TerminalRetentionBudget.Key {
        .init(hostID: key.hostID, terminalID: key.identity.terminalID)
    }

    @discardableResult
    private func enqueueMutation(_ operation: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let previous = mutationTail
        let task = Task { @MainActor in
            await previous?.value
            await operation()
        }
        mutationTail = task
        return task
    }

    private func mutate(_ operation: @escaping @MainActor () async -> Void) async {
        await enqueueMutation(operation).value
    }
}

private extension Duration {
    var timeInterval: TimeInterval {
        let value = components
        return Double(value.seconds) + Double(value.attoseconds) / 1e18
    }
}
