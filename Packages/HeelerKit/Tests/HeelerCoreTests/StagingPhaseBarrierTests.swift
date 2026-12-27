import Foundation
import Testing

@testable import HeelerCore
import HeelerCoreTestSupport

@Suite("Staging phase barriers")
struct StagingPhaseBarrierTests {
    @Test("release without enter fails entry waiters instead of succeeding")
    func releaseWithoutEnterFailsEntryWaiters() async throws {
        let gate = CancellablePhaseGate()
        let waiter = Task {
            try await gate.waitUntilEntered()
        }
        while await gate.entryWaiterCount == 0, !Task.isCancelled {
            await Task.yield()
        }
        await gate.release()
        await #expect(throws: PhaseGateError.releasedWithoutEntry) {
            try await waiter.value
        }
    }

    @Test("missing phase entry times out without treating release as entry")
    func missingPhaseEntryTimesOut() async throws {
        let gate = CancellablePhaseGate()
        let failures = StagingFailureSignal()
        let phase = "severe-profile payload backpressure"

        await #expect(throws: StagingBarrierError.timedOut(phase: phase)) {
            try await StagingPhaseWait.awaitEntry(
                phase,
                gate: gate,
                failures: failures,
                timeout: .milliseconds(50))
        }
    }
}
