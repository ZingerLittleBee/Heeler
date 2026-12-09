import Foundation
import os
import HeelerCore
import HeelerChatCore

package final class ProcessIdentityCache: AmpLocationCache, Sendable {
    package static let processTTL: Duration = .seconds(10)
    package static let codexRolloutHeadCapacity = 64

    @TaskLocal package static var current: ProcessIdentityCache?

    package static func withCache<T>(
        _ cache: ProcessIdentityCache?,
        isolation: isolated (any Actor)? = #isolation,
        _ operation: () async throws -> T
    ) async rethrows -> T {
        try await $current.withValue(
            cache,
            operation: {
                try await AmpLocationCacheContext.$current.withValue(
                    cache, operation: operation, isolation: isolation)
            },
            isolation: isolation)
    }

    package struct ProcessKey: Hashable, Sendable {
        package let scope: HerdrCoreSessionBinder.ProcessScope
        package let program: ChatProgram
        package let address: String
        package let terminalIdentity: String?
        package let foregroundPID: Int
        package let foregroundName: String
        package let foregroundArgv: [String]
        package let hostSystem: HerdrCoreHostSystem
        package let serverInstance: String?

        package init(
            scope: HerdrCoreSessionBinder.ProcessScope,
            program: ChatProgram,
            address: String,
            terminalIdentity: String?,
            foregroundPID: Int,
            foregroundName: String,
            foregroundArgv: [String],
            hostSystem: HerdrCoreHostSystem,
            serverInstance: String?
        ) {
            self.scope = scope
            self.program = program
            self.address = address
            self.terminalIdentity = terminalIdentity
            self.foregroundPID = foregroundPID
            self.foregroundName = foregroundName
            self.foregroundArgv = foregroundArgv
            self.hostSystem = hostSystem
            self.serverInstance = serverInstance
        }
    }

    package struct ProcessEntry: Sendable {
        package let agentPID: String
        package let start: String
        package let facts: HostProcessReader.Facts
        package let scope: HerdrCoreTerminalProcesses.Scope
        package let scriptInterpreter: String?
        package let storedAt: ContinuousClock.Instant

        package init(
            agentPID: String,
            start: String,
            facts: HostProcessReader.Facts,
            scope: HerdrCoreTerminalProcesses.Scope,
            scriptInterpreter: String?,
            storedAt: ContinuousClock.Instant
        ) {
            self.agentPID = agentPID
            self.start = start
            self.facts = facts
            self.scope = scope
            self.scriptInterpreter = scriptInterpreter
            self.storedAt = storedAt
        }
    }

    package struct AmpKey: Hashable, Sendable {
        package let pane: String
        package let foregroundPID: Int
        package let serverInstance: String?

        package init(
            pane: String,
            foregroundPID: Int,
            serverInstance: String?
        ) {
            self.pane = pane
            self.foregroundPID = foregroundPID
            self.serverInstance = serverInstance
        }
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

    package let serverInstance: String?
    private let state = OSAllocatedUnfairLock(initialState: State())

    package init(serverInstance: String? = nil) {
        self.serverInstance = serverInstance
    }

    package func lookupProcess(_ key: ProcessKey, now: ContinuousClock.Instant = .now) -> ProcessEntry? {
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

    package func storeProcess(_ entry: ProcessEntry, for key: ProcessKey) {
        state.withLock { state in
            state.processes = state.processes.filter { existingKey, _ in
                !(existingKey.address == key.address && existingKey.program == key.program)
            }
            state.processes[key] = entry
        }
    }

    package func invalidateProcess(_ key: ProcessKey) {
        _ = state.withLock { state in
            state.processes.removeValue(forKey: key)
        }
    }

    package func lookupAmpLocation(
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

    package func storeAmpLocation(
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
    package func invalidateAmp(pane: String) -> Bool {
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

    package func lookupCodexRolloutHead(forPath path: String) -> CodexRolloutHead? {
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

    package func storeCodexRolloutHead(_ head: CodexRolloutHead, forPath path: String) {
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

    package func invalidateAll() {
        state.withLock { state in
            state.processes.removeAll()
            state.ampLocations.removeAll()
            state.rolloutHeads.removeAll()
            state.rolloutOrder.removeAll()
        }
    }
}
