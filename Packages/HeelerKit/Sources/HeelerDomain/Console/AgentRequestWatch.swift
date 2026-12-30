import Foundation
import HeelerChatCore
import HeelerCore

@MainActor
package final class AgentRequestWatch {
    package struct Timing: Sendable {
        package var quiet: Duration = .seconds(3)
        package var open: Duration = .seconds(1)
        package var processIDsMaxAge: Duration = .seconds(60)
        package var hookRetry: Duration = .seconds(60)
        package var failuresBeforeClearing = 3

        package init() {}
    }

    package struct IO: Sendable {
        package var list: @Sendable (_ hostID: Host.ID) async throws -> String
        package var processIDs: @Sendable (_ hostID: Host.ID, _ paneID: String) async throws -> [Int]

        package init(
            list: @escaping @Sendable (_ hostID: Host.ID) async throws -> String,
            processIDs: @escaping @Sendable (_ hostID: Host.ID, _ paneID: String) async throws -> [Int]
        ) {
            self.list = list
            self.processIDs = processIDs
        }
    }

    private struct HostState {
        var generation: Int
        var known: Set<String> = []
        var candidates: Set<String> = []
        var blocked: Set<String> = []
        var baselineBlocked: Set<String> = []
        var processIDs: [String: (ids: Set<Int>, at: ContinuousClock.Instant)] = [:]
        var foreign: Set<Int> = []
        var offUntil: ContinuousClock.Instant?
        var failures: [String: Int] = [:]
        var awaitingBaseline: Set<String> = []
        var clearedByFailure: Set<String> = []
        var isPaused = false
        var task: Task<Void, Never>?
    }

    package let dialect: AgentRequest.Dialect
    package var io: IO
    package var onChange: (@MainActor (Host.ID) -> Void)?
    package var onBaselineSettled: (@MainActor (Host.ID) -> Void)?
    private let timing: Timing
    private let now: @Sendable () -> ContinuousClock.Instant
    private let runsLoop: Bool
    private var hosts: [Host.ID: HostState] = [:]
    private var generations = 0

    package init(
        dialect: AgentRequest.Dialect,
        timing: Timing = Timing(),
        io: IO = IO(list: { _ in throw TransportError.cancelled }, processIDs: { _, _ in [] }),
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
        runsLoop: Bool = true
    ) {
        self.dialect = dialect
        self.timing = timing
        self.io = io
        self.now = now
        self.runsLoop = runsLoop
    }

    package func isOpen(hostID: Host.ID, paneID: String) -> Bool {
        hosts[hostID]?.blocked.contains(paneID) == true
    }

    package func isBaselineOpen(hostID: Host.ID, paneID: String) -> Bool {
        hosts[hostID]?.baselineBlocked.contains(paneID) == true
    }

    package func isAwaitingBaseline(hostID: Host.ID, paneID: String) -> Bool {
        guard let state = hosts[hostID] else { return false }
        return state.candidates.contains(paneID) && state.awaitingBaseline.contains(paneID)
    }

    package func isClearedByFailure(hostID: Host.ID, paneID: String) -> Bool {
        guard let state = hosts[hostID] else { return false }
        return state.candidates.contains(paneID) && state.clearedByFailure.contains(paneID)
    }

    package func interval(hostID: Host.ID) -> Duration {
        hosts[hostID]?.blocked.isEmpty == false ? timing.open : timing.quiet
    }

    package func track(hostID: Host.ID, known: Set<String>, candidates: Set<String>) {
        guard !known.isEmpty else {
            stop(hostID: hostID)
            return
        }
        var state: HostState
        let activeCandidates = candidates.intersection(known)
        if let existing = hosts[hostID] {
            state = existing
            if state.isPaused {
                state.isPaused = false
                state.awaitingBaseline = activeCandidates
            }
        } else {
            generations += 1
            state = HostState(generation: generations, awaitingBaseline: activeCandidates)
        }
        state.known = known
        state.candidates = activeCandidates
        state.blocked.formIntersection(known)
        state.baselineBlocked.formIntersection(state.blocked)
        state.awaitingBaseline.formIntersection(activeCandidates)
        state.clearedByFailure.formIntersection(activeCandidates)
        state.failures = state.failures.filter { activeCandidates.contains($0.key) }
        state.processIDs = state.processIDs.filter { activeCandidates.contains($0.key) }
        if state.candidates.isEmpty {
            state.task?.cancel()
            state.task = nil
            state.awaitingBaseline = []
            state.clearedByFailure = []
        } else if let offUntil = state.offUntil, now() < offUntil {
            state.awaitingBaseline = []
            state.clearedByFailure = []
        }
        hosts[hostID] = state
        if !state.candidates.isEmpty { start(hostID) }
    }

    package func pause(hostID: Host.ID) {
        guard var state = hosts[hostID] else { return }
        let wasRunning = state.task != nil
        state.task?.cancel()
        state.task = nil
        if wasRunning || !state.isPaused || state.awaitingBaseline != state.candidates
            || !state.failures.isEmpty || !state.clearedByFailure.isEmpty || !state.processIDs.isEmpty
            || !state.foreign.isEmpty || state.baselineBlocked != state.blocked
        {
            generations += 1
            state.generation = generations
            state.failures = [:]
            state.clearedByFailure = []
            state.processIDs = [:]
            state.foreign = []
            state.baselineBlocked = state.blocked
            state.awaitingBaseline = state.candidates
            state.isPaused = true
            hosts[hostID] = state
        }
    }

    package func retain(hosts hostIDs: Set<Host.ID>) {
        for hostID in Array(hosts.keys) where !hostIDs.contains(hostID) { stop(hostID: hostID) }
    }

    package func stop(hostID: Host.ID) {
        hosts[hostID]?.task?.cancel()
        hosts[hostID] = nil
    }

    package func poll(hostID: Host.ID) async {
        guard let started = hosts[hostID], !started.candidates.isEmpty else { return }
        if let offUntil = started.offUntil, now() < offUntil {
            settleBaseline(hostID)
            return
        }
        let generation = started.generation
        let stdout: String
        do {
            stdout = try await io.list(hostID)
        } catch {
            noteFailure(hostID, generation: generation)
            return
        }
        guard hosts[hostID]?.generation == generation else { return }
        let unreadable = dialect.isUnreadable(stdout)
        if !unreadable, dialect.isOff(stdout) {
            hosts[hostID]?.failures = [:]
            hosts[hostID]?.offUntil = now() + timing.hookRetry
            finishPoll(hostID, blocked: [], settled: hosts[hostID]?.candidates ?? [])
            return
        }
        hosts[hostID]?.offUntil = nil
        let open = dialect.openProcessIDs(stdout)
        let matched: Set<String>
        let unresolved: Bool
        if open.isEmpty {
            matched = []
            unresolved = false
        } else {
            (matched, unresolved) = await panes(hostID, generation: generation, open: open)
        }
        guard let state = hosts[hostID], state.generation == generation else { return }
        if !unreadable {
            hosts[hostID]?.failures = [:]
            finishPoll(
                hostID,
                blocked: state.blocked.subtracting(state.candidates).union(matched),
                settled: unresolved ? matched : state.candidates)
            return
        }
        applyPartialPoll(hostID, matched: matched)
    }

    private func start(_ hostID: Host.ID) {
        guard runsLoop, hosts[hostID]?.task == nil else { return }
        hosts[hostID]?.task = Task { [weak self] in
            while !Task.isCancelled {
                guard let wait = await self?.pollThenInterval(hostID) else { return }
                try? await Task.sleep(for: wait)
            }
        }
    }

    private func pollThenInterval(_ hostID: Host.ID) async -> Duration? {
        guard hosts[hostID] != nil else { return nil }
        await poll(hostID: hostID)
        guard hosts[hostID] != nil else { return nil }
        return interval(hostID: hostID)
    }

    private func finishPoll(_ hostID: Host.ID, blocked: Set<String>, settled: Set<String>) {
        guard let state = hosts[hostID] else { return }
        let blockedChanged = state.blocked != blocked
        let nextBaselineBlocked =
            state.baselineBlocked.intersection(blocked).union(blocked.intersection(state.awaitingBaseline))
        let nextAwaitingBaseline = state.awaitingBaseline.subtracting(settled)
        let nextClearedByFailure = state.clearedByFailure.subtracting(settled)
        let baselineChanged = state.baselineBlocked != nextBaselineBlocked
        let baselineSettled = state.awaitingBaseline != nextAwaitingBaseline
        let clearedChanged = state.clearedByFailure != nextClearedByFailure
        hosts[hostID]?.blocked = blocked
        hosts[hostID]?.baselineBlocked = nextBaselineBlocked
        hosts[hostID]?.awaitingBaseline = nextAwaitingBaseline
        hosts[hostID]?.clearedByFailure = nextClearedByFailure
        if blockedChanged {
            onChange?(hostID)
        } else if baselineSettled || baselineChanged || clearedChanged {
            onBaselineSettled?(hostID)
        }
    }

    private func applyPartialPoll(_ hostID: Host.ID, matched: Set<String>) {
        guard var state = hosts[hostID] else { return }
        let previous = state
        var nextBlocked = state.blocked.subtracting(state.candidates)
        var nextBaselineBlocked = state.baselineBlocked
        for pane in matched {
            state.failures[pane] = nil
            state.clearedByFailure.remove(pane)
            if state.awaitingBaseline.contains(pane) {
                nextBaselineBlocked.insert(pane)
                state.awaitingBaseline.remove(pane)
            }
            nextBlocked.insert(pane)
        }
        for pane in state.candidates.subtracting(matched) {
            let count = (state.failures[pane] ?? 0) + 1
            state.failures[pane] = count
            if state.blocked.contains(pane) {
                if count >= timing.failuresBeforeClearing {
                    nextBaselineBlocked.remove(pane)
                    state.awaitingBaseline.insert(pane)
                    state.clearedByFailure.insert(pane)
                } else {
                    nextBlocked.insert(pane)
                }
            }
        }
        nextBaselineBlocked.formIntersection(nextBlocked)
        state.blocked = nextBlocked
        state.baselineBlocked = nextBaselineBlocked
        hosts[hostID] = state
        if previous.blocked != state.blocked {
            onChange?(hostID)
        } else if previous.awaitingBaseline != state.awaitingBaseline
            || previous.baselineBlocked != state.baselineBlocked
            || previous.clearedByFailure != state.clearedByFailure
        {
            onBaselineSettled?(hostID)
        }
    }

    private func settleBaseline(_ hostID: Host.ID) {
        guard let state = hosts[hostID], !state.awaitingBaseline.isEmpty || !state.clearedByFailure.isEmpty else {
            return
        }
        hosts[hostID]?.awaitingBaseline = []
        hosts[hostID]?.clearedByFailure = []
        onBaselineSettled?(hostID)
    }

    private func noteFailure(_ hostID: Host.ID, generation: Int) {
        guard var state = hosts[hostID], state.generation == generation else { return }
        let previous = state
        var nextBlocked = state.blocked
        var nextBaselineBlocked = state.baselineBlocked
        for pane in state.candidates {
            let count = (state.failures[pane] ?? 0) + 1
            state.failures[pane] = count
            if count >= timing.failuresBeforeClearing, nextBlocked.contains(pane) {
                nextBlocked.remove(pane)
                nextBaselineBlocked.remove(pane)
                state.awaitingBaseline.insert(pane)
                state.clearedByFailure.insert(pane)
            }
        }
        state.blocked = nextBlocked
        state.baselineBlocked = nextBaselineBlocked
        hosts[hostID] = state
        if previous.blocked != state.blocked {
            onChange?(hostID)
        }
    }

    private func panes(_ hostID: Host.ID, generation: Int, open: Set<Int>) async -> (matched: Set<String>, unresolved: Bool) {
        guard let state = hosts[hostID] else { return ([], false) }
        let stale = state.candidates.filter { pane in
            state.processIDs[pane].map { now() - $0.at >= timing.processIDsMaxAge } ?? true
        }
        var incomplete = await load(hostID, generation: generation, panes: stale)
        var result = match(hostID, open: open)
        if let current = hosts[hostID], current.generation == generation,
            !result.unmatched.isSubset(of: current.foreign), stale != current.candidates
        {
            let restIncomplete = await load(
                hostID, generation: generation, panes: current.candidates.subtracting(stale))
            incomplete = incomplete || restIncomplete
            result = match(hostID, open: open)
        }
        let unresolved = incomplete && !result.unmatched.isEmpty
        if hosts[hostID]?.generation == generation {
            hosts[hostID]?.foreign = unresolved ? [] : result.unmatched
        }
        return (result.matched, unresolved)
    }

    private func load(_ hostID: Host.ID, generation: Int, panes: Set<String>) async -> Bool {
        guard !panes.isEmpty else { return false }
        let io = self.io
        let loaded = await withTaskGroup(of: (String, Set<Int>?).self) { group in
            for pane in panes {
                group.addTask {
                    guard let raw = try? await io.processIDs(hostID, pane), !raw.isEmpty else {
                        return (pane, nil)
                    }
                    return (pane, Set(raw))
                }
            }
            var all: [String: Set<Int>?] = [:]
            for await (pane, ids) in group { all[pane] = ids }
            return all
        }
        guard hosts[hostID]?.generation == generation else { return true }
        let at = now()
        var incomplete = false
        for (pane, ids) in loaded {
            if let ids {
                hosts[hostID]?.processIDs[pane] = (ids, at)
            } else {
                incomplete = true
            }
        }
        return incomplete
    }

    private func match(_ hostID: Host.ID, open: Set<Int>) -> (matched: Set<String>, unmatched: Set<Int>) {
        guard let state = hosts[hostID] else { return ([], open) }
        var matched: Set<String> = []
        var claimed: Set<Int> = []
        for pane in state.candidates {
            guard let ids = state.processIDs[pane]?.ids else { continue }
            let hit = ids.intersection(open)
            if !hit.isEmpty {
                matched.insert(pane)
                claimed.formUnion(hit)
            }
        }
        return (matched, open.subtracting(claimed))
    }
}
