import Foundation
import os

final class ProcessIdentityCache: Sendable {
    static let processTTL: Duration = .seconds(10)
    static let codexRolloutHeadCapacity = 64

    @TaskLocal static var current: ProcessIdentityCache?

    static func withCache<T>(
        _ cache: ProcessIdentityCache?,
        isolation: isolated (any Actor)? = #isolation,
        _ operation: () async throws -> T
    ) async rethrows -> T {
        try await $current.withValue(cache, operation: operation, isolation: isolation)
    }

    struct ProcessKey: Hashable, Sendable {
        let scope: HerdrCoreSessionBinder.ProcessScope
        let program: ChatProgram
        let address: String
        let terminalIdentity: String?
        let foregroundPID: Int
        let foregroundName: String
        let foregroundArgv: [String]
        let hostSystem: HerdrCoreHostSystem
        let serverInstance: String?
    }

    struct ProcessEntry: Sendable {
        let agentPID: String
        let start: String
        let facts: HostProcessReader.Facts
        let scope: HerdrCoreTerminalProcesses.Scope
        let scriptInterpreter: String?
        let storedAt: ContinuousClock.Instant
    }

    struct AmpKey: Hashable, Sendable {
        let pane: String
        let foregroundPID: Int
        let serverInstance: String?
    }

    private struct AmpEntry: Sendable {
        let location: AmpPluginLocation
        let storedAt: ContinuousClock.Instant
    }

    private struct RolloutKey: Hashable, Sendable {
        let serverInstance: String?
        let path: String
    }

    private struct State: Sendable {
        var processes: [ProcessKey: ProcessEntry] = [:]
        var ampLocations: [AmpKey: AmpEntry] = [:]
        var rolloutHeads: [RolloutKey: CodexRolloutHead] = [:]
        var rolloutOrder: [RolloutKey] = []
    }

    let serverInstance: String?
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(serverInstance: String? = nil) {
        self.serverInstance = serverInstance
    }

    func lookupProcess(_ key: ProcessKey, now: ContinuousClock.Instant = .now) -> ProcessEntry? {
        state.withLock { state in
            if let entry = state.processes[key] {
                if entry.storedAt.duration(to: now) <= Self.processTTL {
                    return entry
                }
                state.processes.removeValue(forKey: key)
                return nil
            }
            state.processes = state.processes.filter { existingKey, _ in
                !(existingKey.address == key.address && existingKey.program == key.program)
            }
            return nil
        }
    }

    func storeProcess(_ entry: ProcessEntry, for key: ProcessKey) {
        state.withLock { state in
            state.processes = state.processes.filter { existingKey, _ in
                !(existingKey.address == key.address && existingKey.program == key.program)
            }
            state.processes[key] = entry
        }
    }

    func invalidateProcess(_ key: ProcessKey) {
        state.withLock { state in
            state.processes.removeValue(forKey: key)
        }
    }

    func lookupAmpLocation(
        pane: String,
        foregroundPID: Int,
        serverInstance: String?,
        now: ContinuousClock.Instant = .now
    ) -> AmpPluginLocation? {
        let key = AmpKey(pane: pane, foregroundPID: foregroundPID, serverInstance: serverInstance)
        return state.withLock { state in
            if let entry = state.ampLocations[key] {
                if entry.storedAt.duration(to: now) <= Self.processTTL {
                    return entry.location
                }
                state.ampLocations.removeValue(forKey: key)
                return nil
            }
            state.ampLocations = state.ampLocations.filter { existingKey, _ in
                existingKey.pane != pane
            }
            return nil
        }
    }

    func storeAmpLocation(
        _ location: AmpPluginLocation,
        pane: String,
        now: ContinuousClock.Instant = .now
    ) {
        let key = AmpKey(pane: pane, foregroundPID: location.pid, serverInstance: location.serverInstance)
        state.withLock { state in
            state.ampLocations = state.ampLocations.filter { existingKey, _ in
                existingKey.pane != pane
            }
            state.ampLocations[key] = AmpEntry(location: location, storedAt: now)
        }
    }

    @discardableResult
    func invalidateAmp(pane: String) -> Bool {
        state.withLock { state in
            var removed = false
            let beforeAmp = state.ampLocations.count
            state.ampLocations = state.ampLocations.filter { existingKey, _ in
                existingKey.pane != pane
            }
            if state.ampLocations.count != beforeAmp {
                removed = true
            }
            let beforeProc = state.processes.count
            state.processes = state.processes.filter { existingKey, _ in
                !(existingKey.program == .amp && existingKey.address == pane)
            }
            if state.processes.count != beforeProc {
                removed = true
            }
            return removed
        }
    }

    func lookupCodexRolloutHead(forPath path: String) -> CodexRolloutHead? {
        let key = RolloutKey(serverInstance: serverInstance, path: path)
        return state.withLock { state in
            guard let head = state.rolloutHeads[key] else { return nil }
            if let index = state.rolloutOrder.firstIndex(of: key) {
                state.rolloutOrder.remove(at: index)
                state.rolloutOrder.append(key)
            }
            return head
        }
    }

    func storeCodexRolloutHead(_ head: CodexRolloutHead, forPath path: String) {
        let key = RolloutKey(serverInstance: serverInstance, path: path)
        state.withLock { state in
            state.rolloutHeads[key] = head
            if let index = state.rolloutOrder.firstIndex(of: key) {
                state.rolloutOrder.remove(at: index)
            }
            state.rolloutOrder.append(key)
            while state.rolloutOrder.count > Self.codexRolloutHeadCapacity {
                let oldest = state.rolloutOrder.removeFirst()
                state.rolloutHeads.removeValue(forKey: oldest)
            }
        }
    }

    func invalidateAll() {
        state.withLock { state in
            state.processes.removeAll()
            state.ampLocations.removeAll()
            state.rolloutHeads.removeAll()
            state.rolloutOrder.removeAll()
        }
    }
}
