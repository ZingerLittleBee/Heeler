import Foundation
import Synchronization

/// Separates OpenSSH forwarding and session admission while enforcing one
/// finite ceiling over every live SSH channel on a Host connection.
///
/// Session categories leave headroom under sshd's default `MaxSessions` of 10
/// (ADR 0011). That server-side limit is the real binding constraint for exec,
/// PTY, and SFTP channels, and the app cannot observe it: an abandoned channel
/// teardown still releases the app admission lease unconditionally, while the
/// server session slot can remain occupied (#148). App counters and
/// `isConnected` may therefore still look available after the server has
/// already spent the slot; they cannot promise MaxSessions safety.
package enum SSHOperationContext {
    @TaskLocal package static var priority: SSHChannelAdmission.Priority = .normal

    package static func withInteractive<T>(
        isolation: isolated (any Actor)? = #isolation,
        _ operation: () async throws -> T
    ) async rethrows -> T {
        try await $priority.withValue(.interactive, operation: operation, isolation: isolation)
    }

    package static func effectivePriority(
        _ explicit: SSHChannelAdmission.Priority
    ) -> SSHChannelAdmission.Priority {
        if explicit == .interactive || priority == .interactive {
            return .interactive
        }
        return explicit
    }
}

package actor SSHChannelAdmission {
    package enum ChannelClass: Sendable {
        case ordinaryForwarding
        case events
        case ordinarySession
        case attach
    }

    package enum Priority: Sendable {
        case background
        case normal
        case interactive
    }

    package struct Limits: Sendable, Equatable {
        package let ordinaryForwarding: Int
        package let events: Int
        package let ordinarySession: Int
        package let attach: Int
        package let connection: Int

        /// Production budgets. `connection` restates the sum of the four
        /// category budgets (8+1+4+5), so the connection-level guard does not
        /// bind under these categories — it only constrains a future category
        /// that would otherwise grow without a connection cap. Per-category
        /// budgets are the live admission limits today; do not treat 18 as a
        /// tighter guarantee than those budgets or than server `MaxSessions`.
        package static let production = Limits(
            ordinaryForwarding: 8,
            events: 1,
            ordinarySession: 4,
            attach: 5,
            connection: 18)

        package init(
            ordinaryForwarding: Int,
            events: Int,
            ordinarySession: Int,
            attach: Int,
            connection: Int
        ) {
            self.ordinaryForwarding = ordinaryForwarding
            self.events = events
            self.ordinarySession = ordinarySession
            self.attach = attach
            self.connection = connection
        }
    }

    package struct Snapshot: Sendable, Equatable {
        package let ordinaryForwarding: Int
        package let events: Int
        package let ordinarySession: Int
        package let attach: Int
        package let connection: Int

        package init(
            ordinaryForwarding: Int,
            events: Int,
            ordinarySession: Int,
            attach: Int,
            connection: Int
        ) {
            self.ordinaryForwarding = ordinaryForwarding
            self.events = events
            self.ordinarySession = ordinarySession
            self.attach = attach
            self.connection = connection
        }
    }

    private struct Waiter {
        package let id: UInt64
        package let channelClass: ChannelClass
        package let priority: Priority
        package let continuation: CheckedContinuation<Void, any Error>
    }

    private let limits: Limits
    private var windowsSessionBudget = false
    private var counts = Snapshot(
        ordinaryForwarding: 0,
        events: 0,
        ordinarySession: 0,
        attach: 0,
        connection: 0)
    private var waiters: [Waiter] = []
    private var pendingRequests: Set<UInt64> = []
    private var cancelledRequests: Set<UInt64> = []
    private var nextRequestID: UInt64 = 0
    private var sessionPressureHandler: (@Sendable () -> Void)?

    package init(limits: Limits = .production) {
        precondition(limits.ordinaryForwarding > 0)
        precondition(limits.events > 0)
        precondition(limits.ordinarySession > 0)
        precondition(limits.attach > 0)
        precondition(limits.connection > 0)
        self.limits = limits
    }

    package func withChannel<Value: Sendable>(
        _ channelClass: ChannelClass,
        priority: Priority = .normal,
        operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        let lease = try await acquire(channelClass, priority: priority)
        do {
            let value = try await operation()
            await lease.release()
            return value
        } catch {
            await lease.release()
            throw error
        }
    }

    package func acquire(
        _ channelClass: ChannelClass,
        priority: Priority = .normal
    ) async throws -> SSHChannelAdmissionLease {
        try Task.checkCancellation()
        nextRequestID &+= 1
        let requestID = nextRequestID
        pendingRequests.insert(requestID)
        defer {
            pendingRequests.remove(requestID)
            cancelledRequests.remove(requestID)
        }

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<Void, any Error>) in
                if cancelledRequests.contains(requestID) {
                    continuation.resume(throwing: CancellationError())
                } else if canAcquire(channelClass, priority: priority) {
                    increment(channelClass)
                    if channelClass == .ordinarySession,
                        counts.ordinarySession >= max(1, limits.ordinarySession - 1)
                    {
                        sessionPressureHandler?()
                    }
                    continuation.resume()
                } else {
                    waiters.append(Waiter(
                        id: requestID,
                        channelClass: channelClass,
                        priority: priority,
                        continuation: continuation))
                    if channelClass == .ordinarySession, priority != .background {
                        sessionPressureHandler?()
                    }
                }
            }
        } onCancel: {
            Task { await self.cancel(requestID: requestID) }
        }

        if Task.isCancelled {
            release(channelClass)
            throw CancellationError()
        }
        return SSHChannelAdmissionLease(admission: self, channelClass: channelClass)
    }

    package func snapshot() -> Snapshot { counts }

    package func waitingRequests() -> Int { waiters.count }

    package func hasPrioritySessionWaiter() -> Bool {
        waiters.contains { $0.channelClass == .ordinarySession && $0.priority != .background }
    }

    package func setSessionPressureHandler(_ handler: (@Sendable () -> Void)?) {
        sessionPressureHandler = handler
    }

    package func admitCoreLink(
        open: @escaping @Sendable () async throws -> any HeelerSSHAPIChannel
    ) async throws -> any HeelerSSHAPIChannel {
        try await admitLink(.events, priority: .interactive, open: open)
    }

    package func admitAttachLink(
        open: @escaping @Sendable () async throws -> any HeelerSSHAPIChannel
    ) async throws -> any HeelerSSHAPIChannel {
        try await admitLink(.attach, priority: .interactive, open: open)
    }

    private func admitLink(
        _ channelClass: ChannelClass,
        priority: Priority = .normal,
        open: @escaping @Sendable () async throws -> any HeelerSSHAPIChannel
    ) async throws -> any HeelerSSHAPIChannel {
        let lease = try await acquire(channelClass, priority: priority)
        do {
            return AdmittedCoreLinkChannel(channel: try await open(), lease: lease)
        } catch {
            await lease.release()
            throw error
        }
    }

    package func admitCoreExec(
        open: @escaping @Sendable () async throws -> any WindowsTerminalExecChannel
    ) async throws -> any WindowsTerminalExecChannel {
        try await admitCoreExec(.events, priority: .interactive, open: open)
    }

    package func admitCoreCallExec(
        open: @escaping @Sendable () async throws -> any WindowsTerminalExecChannel
    ) async throws -> any WindowsTerminalExecChannel {
        try await admitCoreExec(.attach, priority: .interactive, open: open)
    }

    package func admitAttachExec(
        open: @escaping @Sendable () async throws -> any WindowsTerminalExecChannel
    ) async throws -> any WindowsTerminalExecChannel {
        try await admitCoreExec(.attach, priority: .interactive, open: open)
    }

    package func admitSessionExec(
        priority: Priority = .normal,
        open: @escaping @Sendable () async throws -> any WindowsTerminalExecChannel
    ) async throws -> any WindowsTerminalExecChannel {
        try await admitCoreExec(.ordinarySession, priority: priority, open: open)
    }

    private func admitCoreExec(
        _ channelClass: ChannelClass,
        priority: Priority = .normal,
        open: @escaping @Sendable () async throws -> any WindowsTerminalExecChannel
    ) async throws -> any WindowsTerminalExecChannel {
        let lease = try await acquire(channelClass, priority: priority)
        do {
            return AdmittedCoreLinkExec(channel: try await open(), lease: lease)
        } catch {
            await lease.release()
            throw error
        }
    }

    /// Windows RPC and Events are exec sessions as well. Leave one slot of
    /// headroom below OpenSSH's default MaxSessions=10 across all categories.
    package func useWindowsSessionBudget() {
        windowsSessionBudget = true
    }

    fileprivate func release(_ channelClass: ChannelClass) {
        decrement(channelClass)
        resumeEligibleWaiters()
    }

    private func cancel(requestID: UInt64) {
        guard pendingRequests.contains(requestID) else { return }
        if let index = waiters.firstIndex(where: { $0.id == requestID }) {
            waiters.remove(at: index).continuation.resume(throwing: CancellationError())
        } else {
            cancelledRequests.insert(requestID)
        }
    }

    private func resumeEligibleWaiters() {
        while let index = nextEligibleWaiterIndex() {
            let waiter = waiters.remove(at: index)
            increment(waiter.channelClass)
            waiter.continuation.resume()
        }
    }

    private func nextEligibleWaiterIndex() -> Int? {
        if let interactive = waiters.firstIndex(where: {
            $0.priority == .interactive && canAcquire($0.channelClass, priority: .interactive)
        }) {
            return interactive
        }
        if let normal = waiters.firstIndex(where: {
            $0.priority == .normal && canAcquire($0.channelClass, priority: .normal)
        }) {
            return normal
        }
        return waiters.firstIndex(where: {
            $0.priority == .background && canAcquire($0.channelClass, priority: .background)
        })
    }

    private func canAcquire(_ channelClass: ChannelClass, priority: Priority) -> Bool {
        guard counts.connection < limits.connection else { return false }
        if windowsSessionBudget {
            let cap = priority == .background ? 8 : 9
            guard counts.connection < cap else { return false }
        }
        switch channelClass {
        case .ordinaryForwarding:
            if priority == .background {
                let cap = limits.ordinaryForwarding >= 4
                    ? limits.ordinaryForwarding - 2
                    : max(1, limits.ordinaryForwarding - 1)
                return counts.ordinaryForwarding < cap
            }
            return counts.ordinaryForwarding < limits.ordinaryForwarding
        case .events:
            return counts.events < limits.events
        case .ordinarySession:
            if priority == .background {
                let cap = limits.ordinarySession >= 2
                    ? limits.ordinarySession - 1
                    : limits.ordinarySession
                return counts.ordinarySession < cap
            }
            return counts.ordinarySession < limits.ordinarySession
        case .attach:
            return counts.attach < limits.attach
        }
    }

    private func increment(_ channelClass: ChannelClass) {
        counts = Snapshot(
            ordinaryForwarding: counts.ordinaryForwarding
                + (channelClass == .ordinaryForwarding ? 1 : 0),
            events: counts.events + (channelClass == .events ? 1 : 0),
            ordinarySession: counts.ordinarySession
                + (channelClass == .ordinarySession ? 1 : 0),
            attach: counts.attach + (channelClass == .attach ? 1 : 0),
            connection: counts.connection + 1)
    }

    private func decrement(_ channelClass: ChannelClass) {
        precondition(counts.connection > 0)
        counts = Snapshot(
            ordinaryForwarding: counts.ordinaryForwarding
                - (channelClass == .ordinaryForwarding ? 1 : 0),
            events: counts.events - (channelClass == .events ? 1 : 0),
            ordinarySession: counts.ordinarySession
                - (channelClass == .ordinarySession ? 1 : 0),
            attach: counts.attach - (channelClass == .attach ? 1 : 0),
            connection: counts.connection - 1)
    }
}

/// A long-lived forwarded channel, such as a core link, with the slot it was
/// admitted under.
private struct AdmittedCoreLinkChannel: HeelerSSHAPIChannel {
    package let channel: any HeelerSSHAPIChannel
    package let lease: SSHChannelAdmissionLease

    package func write(_ data: Data, timeout: Duration) async throws {
        try await channel.write(data, timeout: timeout)
    }

    package func read(maximumBytes: Int, timeout: Duration) async throws -> Data? {
        try await channel.read(maximumBytes: maximumBytes, timeout: timeout)
    }

    package func close(timeout: Duration) async throws {
        do {
            try await channel.close(timeout: timeout)
        } catch {
            await lease.release()
            throw error
        }
        await lease.release()
    }
}

/// A native Windows core link's exec with the slot it was admitted under.
private struct AdmittedCoreLinkExec: WindowsTerminalExecChannel {
    package let channel: any WindowsTerminalExecChannel
    package let lease: SSHChannelAdmissionLease

    package func write(_ data: Data, timeout: Duration) async throws {
        try await channel.write(data, timeout: timeout)
    }

    package func read(maximumBytes: Int, timeout: Duration) async throws -> Data? {
        try await channel.read(maximumBytes: maximumBytes, timeout: timeout)
    }

    package func exitStatus(timeout: Duration) async throws -> Int32 {
        try await channel.exitStatus(timeout: timeout)
    }

    package func close(timeout: Duration) async throws {
        do {
            try await channel.close(timeout: timeout)
        } catch {
            await lease.release()
            throw error
        }
        await lease.release()
    }
}

package final class SSHChannelAdmissionLease: Sendable {
    private let admission: SSHChannelAdmission
    private let channelClass: SSHChannelAdmission.ChannelClass
    private let released = Mutex(false)

    fileprivate init(
        admission: SSHChannelAdmission,
        channelClass: SSHChannelAdmission.ChannelClass
    ) {
        self.admission = admission
        self.channelClass = channelClass
    }

    package func release() async {
        let shouldRelease = released.withLock { released in
            guard !released else { return false }
            released = true
            return true
        }
        if shouldRelease { await admission.release(channelClass) }
    }

    deinit {
        let admission = admission
        let channelClass = channelClass
        let shouldRelease = released.withLock { released in
            guard !released else { return false }
            released = true
            return true
        }
        if shouldRelease {
            Task { await admission.release(channelClass) }
        }
    }
}
