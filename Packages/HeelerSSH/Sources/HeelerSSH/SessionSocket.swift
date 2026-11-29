import Darwin
import Foundation

final class SessionSocket: @unchecked Sendable {
    let descriptor: Int32
    private let lock = NSLock()
    private var waits = 0
    private var released = false

    init(descriptor: Int32) {
        self.descriptor = descriptor
    }

    func wait(
        for directions: SocketDirections,
        alongside others: [SocketReadiness.Interest] = [],
        until deadline: ContinuousClock.Instant,
        cancellable: Bool = true,
        watching watch: SessionActivityWatch? = nil,
        onTimeout: (@Sendable () -> Void)? = nil
    ) async throws {
        guard beginWait() else { return }
        defer { endWait() }
        try await SocketReadiness.wait(
            for: [SocketReadiness.Interest(descriptor: descriptor, directions: directions)] + others,
            until: deadline,
            cancellable: cancellable,
            watching: watch,
            onTimeout: onTimeout)
    }

    func close() {
        lock.withLock {
            guard !released else { return }
            released = true
            if waits == 0 {
                Darwin.close(descriptor)
            } else {
                Darwin.shutdown(descriptor, SHUT_RDWR)
            }
        }
    }

    private func beginWait() -> Bool {
        lock.withLock {
            guard !released else { return false }
            waits += 1
            return true
        }
    }

    private func endWait() {
        lock.withLock {
            waits -= 1
            if released, waits == 0 {
                Darwin.close(descriptor)
            }
        }
    }
}
