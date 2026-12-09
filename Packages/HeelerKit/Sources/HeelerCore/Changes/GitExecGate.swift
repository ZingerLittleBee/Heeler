import Foundation

/// One local git exec at a time for a Host, including lazy patch and directory
/// reads. Cancellation removes queued work; the owner releases only when its
/// Transport call returns, even when a remote process may still be draining.
///
/// Also serializes Notification Registration file writes across Hosts
/// (`NotificationRegistrationCeremony`): a FIFO, cancellable, non-reentrant
/// critical section is all either use needs.
package actor GitExecGate {
    package enum Priority: Sendable {
        /// User-initiated reads (file diffs, untracked directory expansion,
        /// manual Changes refresh) jump ahead of queued background row probes.
        case interactive
        case normal
    }

    private struct Waiter {
        let id: UUID
        let priority: Priority
        let continuation: CheckedContinuation<Void, any Error>
    }

    private var occupied = false
    private var waiters: [Waiter] = []
    private var pendingIDs: Set<UUID> = []
    private var cancelledIDs: Set<UUID> = []

    package init() {}

    package func run<Value: Sendable>(
        priority: Priority = .normal,
        _ operation: @Sendable () async throws -> Value
    ) async throws -> Value {
        try await acquire(priority: priority)
        defer { release() }
        try Task.checkCancellation()
        return try await operation()
    }

    /// Keeps ungated stores useful for transports whose independent reads are
    /// scripted concurrently. Production supplies the Console's per-Host gate.
    package nonisolated static func wrapping<Request: Sendable, Response: Sendable>(
        _ gate: GitExecGate?,
        priority: Priority = .normal,
        operation: @escaping @Sendable (Request) async throws -> Response
    ) -> @Sendable (Request) async throws -> Response {
        { request in
            guard let gate else { return try await operation(request) }
            return try await gate.run(priority: priority) { try await operation(request) }
        }
    }

    private func acquire(priority: Priority) async throws {
        let id = UUID()
        pendingIDs.insert(id)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<Void, any Error>) in
                let wasPending = pendingIDs.remove(id) != nil
                let wasCancelled = cancelledIDs.remove(id) != nil
                if Task.isCancelled || wasCancelled || !wasPending {
                    continuation.resume(throwing: CancellationError())
                } else if !occupied {
                    occupied = true
                    continuation.resume()
                } else {
                    waiters.append(Waiter(id: id, priority: priority, continuation: continuation))
                }
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    private func cancel(_ id: UUID) {
        if let index = waiters.firstIndex(where: { $0.id == id }) {
            waiters.remove(at: index).continuation.resume(throwing: CancellationError())
            return
        }
        if pendingIDs.remove(id) != nil {
            cancelledIDs.insert(id)
        }
    }

    private func release() {
        if waiters.isEmpty {
            occupied = false
        } else if let interactiveIndex = waiters.firstIndex(where: { $0.priority == .interactive }) {
            waiters.remove(at: interactiveIndex).continuation.resume()
        } else {
            waiters.removeFirst().continuation.resume()
        }
    }
}
