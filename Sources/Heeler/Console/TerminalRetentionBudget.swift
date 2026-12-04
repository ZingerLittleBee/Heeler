import Foundation

/// One Host-wide retention budget shared by Agent and ordinary-terminal
/// owners. Reclaiming a slot waits for its PTY teardown before admission.
@MainActor
final class TerminalRetentionBudget {
    struct Key: Hashable {
        let hostID: Host.ID
        let terminalID: String
    }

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

    private struct Registration {
        let ownerID: UUID
        let isVisible: @MainActor () -> Bool
        let onEvict: @MainActor () async -> Void
        var recency: UInt64
    }

    let maximumPerHost: Int
    let maximumTotal: Int
    private var registrations: [Key: Registration] = [:]
    private var sequence: UInt64 = 0
    private var hostAdmissionTails: [Host.ID: (id: UInt64, task: Task<Void, Never>)] = [:]
    private var globalAdmissionTail: (id: UInt64, task: Task<Void, Never>)?
    private var tailSequence: UInt64 = 0

    init(maximumPerHost: Int = 5, maximumTotal: Int = 8) {
        self.maximumPerHost = max(1, min(maximumPerHost, 5))
        self.maximumTotal = max(self.maximumPerHost, maximumTotal)
    }

    func admit(
        key: Key,
        ownerID: UUID,
        isVisible: @escaping @MainActor () -> Bool,
        onEvict: @escaping @MainActor () async -> Void
    ) async throws {
        try Task.checkCancellation()
        if registrations[key]?.ownerID == ownerID {
            touch(key: key, ownerID: ownerID)
            return
        }
        let previousHost = hostAdmissionTails[key.hostID]?.task
        let previousGlobal = globalAdmissionTail?.task
        let task = Task { @MainActor [self] in
            try await waitForAdmission(previousHost)
            if previousGlobal != nil {
                try await waitForAdmission(previousGlobal)
            }
            try Task.checkCancellation()
            if let previous = registrations[key] {
                if previous.ownerID == ownerID {
                    touch(key: key, ownerID: ownerID)
                    return
                }
                guard !previous.isVisible() else { throw Failure.alreadyVisible }
                registrations.removeValue(forKey: key)
                await previous.onEvict()
                try Task.checkCancellation()
            }
            while registrations.keys.filter({ $0.hostID == key.hostID }).count >= maximumPerHost {
                let candidate = registrations.filter { $0.key.hostID == key.hostID && !$0.value.isVisible() }
                    .min { $0.value.recency < $1.value.recency }
                guard let candidate else { throw Failure.allConnectionsVisible }
                registrations.removeValue(forKey: candidate.key)
                await candidate.value.onEvict()
                try Task.checkCancellation()
            }
            if registrations.count >= maximumTotal {
                let globalPredecessor = globalAdmissionTail?.task
                if let globalPredecessor, globalPredecessor != previousGlobal {
                    try await waitForAdmission(globalPredecessor)
                }
                while registrations.count >= maximumTotal {
                    let candidate = registrations.filter { !$0.value.isVisible() }
                        .min { $0.value.recency < $1.value.recency }
                    guard let candidate else { break }
                    registrations.removeValue(forKey: candidate.key)
                    await candidate.value.onEvict()
                    try Task.checkCancellation()
                }
            }
            sequence &+= 1
            registrations[key] = Registration(
                ownerID: ownerID, isVisible: isVisible, onEvict: onEvict, recency: sequence)
        }
        let chainTask = Task { @MainActor in
            await previousHost?.value
            _ = await task.result
        }
        tailSequence &+= 1
        let tailID = tailSequence
        hostAdmissionTails[key.hostID] = (tailID, chainTask)
        Task { @MainActor [weak self] in
            await chainTask.value
            guard self?.hostAdmissionTails[key.hostID]?.id == tailID else { return }
            self?.hostAdmissionTails.removeValue(forKey: key.hostID)
        }
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func waitForAdmission(_ predecessor: Task<Void, Never>?) async throws {
        guard let predecessor else { return }
        let (signal, continuation) = AsyncStream<Void>.makeStream()
        Task {
            await predecessor.value
            continuation.finish()
        }
        // AsyncStream cancellation wakes this waiter immediately. Awaiting
        // predecessor.value directly would make a cancelled terminal wait
        // for the very admission that is trying to tear that terminal down.
        for await _ in signal {}
        try Task.checkCancellation()
    }

    func touch(key: Key, ownerID: UUID) {
        guard registrations[key]?.ownerID == ownerID else { return }
        sequence &+= 1
        registrations[key]?.recency = sequence
    }

    func markIdle(key: Key, ownerID: UUID) {
        touch(key: key, ownerID: ownerID)
    }

    func remove(key: Key, ownerID: UUID) {
        guard registrations[key]?.ownerID == ownerID else { return }
        registrations.removeValue(forKey: key)
    }

    func evictAllIdle() async {
        let previousGlobal = globalAdmissionTail?.task
        let previousHosts = hostAdmissionTails.values.map(\.task)
        let task = Task { @MainActor [self] in
            await previousGlobal?.value
            await withTaskGroup(of: Void.self) { group in
                for hostTask in previousHosts {
                    group.addTask { await hostTask.value }
                }
            }
            let idle = registrations.filter { !$0.value.isVisible() }
                .sorted { $0.value.recency < $1.value.recency }
            var evictTasks: [Task<Void, Never>] = []
            evictTasks.reserveCapacity(idle.count)
            for entry in idle {
                guard let current = registrations[entry.key],
                    current.ownerID == entry.value.ownerID,
                    !current.isVisible()
                else { continue }
                registrations.removeValue(forKey: entry.key)
                let onEvict = current.onEvict
                evictTasks.append(Task { @MainActor in
                    await onEvict()
                })
            }
            await withTaskGroup(of: Void.self) { group in
                for evictTask in evictTasks {
                    group.addTask { await evictTask.value }
                }
            }
        }
        tailSequence &+= 1
        let globalID = tailSequence
        let chainTask = Task { @MainActor [weak self] in
            await previousGlobal?.value
            await task.value
            if self?.globalAdmissionTail?.id == globalID {
                self?.globalAdmissionTail = nil
            }
        }
        globalAdmissionTail = (globalID, chainTask)
        await task.value
    }
}
