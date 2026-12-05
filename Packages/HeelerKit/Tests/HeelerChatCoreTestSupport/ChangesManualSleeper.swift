import Foundation

/// An injected clock whose deadlines advance only when the test asks.
package actor ChangesManualSleeper {
    package init() {}
    package private(set) var durations: [Duration] = []
    private var sleepers: [Int: CheckedContinuation<Void, any Error>] = [:]

    package func sleep(_ duration: Duration) async throws {
        let id = durations.count
        durations.append(duration)
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<Void, any Error>) in
                sleepers[id] = continuation
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    package func fireAll() {
        let pending = sleepers.values
        sleepers.removeAll()
        for sleeper in pending { sleeper.resume() }
    }

    private func cancel(_ id: Int) {
        sleepers.removeValue(forKey: id)?.resume(throwing: CancellationError())
    }
}
