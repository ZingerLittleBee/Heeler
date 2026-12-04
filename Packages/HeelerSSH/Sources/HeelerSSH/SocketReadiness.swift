import Darwin
import Dispatch
import Foundation

struct SocketDirections: OptionSet, Sendable {
    let rawValue: Int

    static let read = SocketDirections(rawValue: 1 << 0)
    static let write = SocketDirections(rawValue: 1 << 1)
}

enum SocketReadiness {
    struct Interest: Sendable {
        let descriptor: Int32
        let directions: SocketDirections
    }

    static func wait(
        descriptor: Int32,
        directions: SocketDirections,
        until deadline: ContinuousClock.Instant,
        cancellable: Bool = true,
        watching watch: SessionActivityWatch? = nil,
        onTimeout: (@Sendable () -> Void)? = nil
    ) async throws {
        try await wait(
            for: [Interest(descriptor: descriptor, directions: directions)],
            until: deadline,
            cancellable: cancellable,
            watching: watch,
            onTimeout: onTimeout)
    }

    /// Waits until one of `interests` is ready, the deadline passes, or the
    /// watched session takes bytes off its socket.
    ///
    /// That last clause is not a convenience. A socket source only reports an
    /// edge, and on a shared libssh2 session another operation can consume the
    /// bytes this one is waiting for before its source is even armed. The
    /// watch carries the receive count observed before the caller released the
    /// session, so an arming that already missed its bytes returns at once.
    /// `onTimeout` observes a deadline failure before caller-side cleanup.
    /// Polling callers that consume expiry as a retry leave it unset.
    static func wait(
        for interests: [Interest],
        until deadline: ContinuousClock.Instant,
        cancellable: Bool = true,
        watching watch: SessionActivityWatch? = nil,
        onTimeout: (@Sendable () -> Void)? = nil
    ) async throws {
        let activeInterests = interests.filter { !$0.directions.isEmpty }
        guard !activeInterests.isEmpty else {
            await Task.yield()
            return
        }

        let waiter = DispatchWaiter()
        for interest in activeInterests {
            if interest.directions.contains(.read) {
                let source = DispatchSource.makeReadSource(
                    fileDescriptor: interest.descriptor,
                    queue: DispatchQueue.global(qos: .userInitiated))
                source.setEventHandler { waiter.finish(.success(())) }
                waiter.add(source)
            }
            if interest.directions.contains(.write) {
                let source = DispatchSource.makeWriteSource(
                    fileDescriptor: interest.descriptor,
                    queue: DispatchQueue.global(qos: .userInitiated))
                source.setEventHandler { waiter.finish(.success(())) }
                waiter.add(source)
            }
        }

        let timer = DispatchSource.makeTimerSource(
            queue: DispatchQueue.global(qos: .userInitiated))
        timer.schedule(deadline: .now() + dispatchInterval(until: deadline))
        timer.setEventHandler { waiter.finish(.failure(SSHError.timedOut)) }
        waiter.add(timer)
        waiter.activateAll()

        // Registering only once the sources are live keeps a release from the
        // session and a release from the socket on the same path. Failing to
        // register means the session already moved, so this wait has nothing
        // left to learn from the socket.
        defer { watch?.unregister(waiter) }
        if let watch, !watch.register(waiter) {
            waiter.finish(.success(()))
        }

        do {
            if cancellable {
                try await withTaskCancellationHandler {
                    try await waiter.value()
                } onCancel: {
                    waiter.finish(.failure(SSHError.cancelled))
                }
            } else {
                try await waiter.value()
            }
        } catch {
            // Capture the wait that expired before the caller reacquires its
            // operation permit or drains a pending send with a fresh budget.
            if error as? SSHError == .timedOut {
                onTimeout?()
            }
            throw error
        }
    }

    static func dispatchInterval(
        until deadline: ContinuousClock.Instant
    ) -> DispatchTimeInterval {
        let remaining = ContinuousClock.now.duration(to: deadline)
        guard remaining > .zero else { return .nanoseconds(0) }
        let components = remaining.components
        let seconds = max(components.seconds, 0)
        let nanosFromAttoseconds = max(components.attoseconds, 0) / 1_000_000_000
        let total = seconds.multipliedReportingOverflow(by: 1_000_000_000)
        guard !total.overflow else { return .seconds(Int.max) }
        let withFraction = total.partialValue.addingReportingOverflow(nanosFromAttoseconds)
        guard !withFraction.overflow, withFraction.partialValue <= Int64(Int.max) else {
            return .seconds(Int.max)
        }
        return .nanoseconds(Int(withFraction.partialValue))
    }
}

final class SessionSocketMonitor: @unchecked Sendable {
    private struct WaiterEntry {
        let id: ObjectIdentifier
        let waiter: DispatchWaiter
        let holdingOperation: Bool
        let isInteractive: Bool
    }

    private struct TimedWaiterEntry {
        let id: ObjectIdentifier
        let waiter: DispatchWaiter
        let deadline: ContinuousClock.Instant
    }

    private let lock = NSLock()
    private let queue = DispatchQueue(
        label: "dev.bybee.heeler.ssh.socket-readiness",
        qos: .userInitiated)
    private let readSource: any DispatchSourceRead
    private let writeSource: any DispatchSourceWrite
    private let timeoutTimer: any DispatchSourceTimer

    private var readActivated = false
    private var readArmed = false
    private var writeActivated = false
    private var writeArmed = false
    private var closed = false
    private var readWaiters: [WaiterEntry] = []
    private var writeWaiters: [WaiterEntry] = []
    private var timedWaiters: [TimedWaiterEntry] = []
    private var scheduledDeadline: ContinuousClock.Instant?

    init?(socket: SessionSocket) {
        guard socket.beginWait() else { return nil }
        guard socket.beginWait() else {
            socket.endWait()
            return nil
        }
        readSource = DispatchSource.makeReadSource(fileDescriptor: socket.descriptor, queue: queue)
        writeSource = DispatchSource.makeWriteSource(fileDescriptor: socket.descriptor, queue: queue)
        timeoutTimer = DispatchSource.makeTimerSource(queue: queue)
        readSource.setCancelHandler { socket.endWait() }
        writeSource.setCancelHandler { socket.endWait() }
        readSource.setEventHandler { [weak self] in
            self?.handleReady(direction: .read)
        }
        writeSource.setEventHandler { [weak self] in
            self?.handleReady(direction: .write)
        }
        timeoutTimer.setEventHandler { [weak self] in
            self?.handleTimeouts()
        }
        timeoutTimer.schedule(deadline: .distantFuture)
        timeoutTimer.activate()
    }

    deinit {
        close()
    }

    func wait(
        directions: SocketDirections,
        until deadline: ContinuousClock.Instant,
        cancellable: Bool = true,
        holdingOperation: Bool = false,
        isInteractive: Bool = false,
        watching watch: SessionActivityWatch? = nil,
        onTimeout: (@Sendable () -> Void)? = nil
    ) async throws {
        guard !directions.isEmpty else {
            await Task.yield()
            return
        }
        if cancellable, Task.isCancelled {
            throw SSHError.cancelled
        }
        let remaining = ContinuousClock.now.duration(to: deadline)
        if remaining <= .zero {
            onTimeout?()
            throw SSHError.timedOut
        }

        let waiter = DispatchWaiter()
        defer {
            unregister(waiter)
            watch?.unregister(waiter)
        }

        if let watch, !watch.register(waiter, isInteractive: isInteractive) {
            return
        }

        if !register(
            waiter,
            directions: directions,
            holdingOperation: holdingOperation,
            isInteractive: isInteractive,
            deadline: deadline)
        {
            waiter.finish(.success(()))
        }

        do {
            if cancellable {
                try await withTaskCancellationHandler {
                    try await waiter.value()
                } onCancel: {
                    waiter.finish(.failure(SSHError.cancelled))
                }
            } else {
                try await waiter.value()
            }
        } catch {
            if error as? SSHError == .timedOut {
                onTimeout?()
            }
            throw error
        }
    }

    func rearmIfNeeded() {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return }
        if !readWaiters.isEmpty { armReadLocked() }
        if !writeWaiters.isEmpty { armWriteLocked() }
    }

    func close() {
        let waiters: [DispatchWaiter] = lock.withLock {
            guard !closed else { return [] }
            closed = true
            let all = readWaiters.map(\.waiter) + writeWaiters.map(\.waiter)
            readWaiters.removeAll()
            writeWaiters.removeAll()
            timedWaiters.removeAll()
            scheduledDeadline = nil
            timeoutTimer.cancel()

            readSource.cancel()
            if !readActivated {
                readActivated = true
                readArmed = true
                readSource.activate()
            } else if !readArmed {
                readArmed = true
                readSource.resume()
            }

            writeSource.cancel()
            if !writeActivated {
                writeActivated = true
                writeArmed = true
                writeSource.activate()
            } else if !writeArmed {
                writeArmed = true
                writeSource.resume()
            }
            return all
        }
        for waiter in waiters {
            waiter.finish(.success(()))
        }
    }

    private func register(
        _ waiter: DispatchWaiter,
        directions: SocketDirections,
        holdingOperation: Bool,
        isInteractive: Bool,
        deadline: ContinuousClock.Instant
    ) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !closed, !waiter.isFinished else { return false }
        let id = ObjectIdentifier(waiter)
        let entry = WaiterEntry(
            id: id,
            waiter: waiter,
            holdingOperation: holdingOperation,
            isInteractive: isInteractive)
        if directions.contains(.read) {
            readWaiters.append(entry)
            armReadLocked()
        }
        if directions.contains(.write) {
            writeWaiters.append(entry)
            armWriteLocked()
        }
        let insertIndex = timedWaiters.firstIndex(where: { $0.deadline > deadline }) ?? timedWaiters.endIndex
        timedWaiters.insert(TimedWaiterEntry(id: id, waiter: waiter, deadline: deadline), at: insertIndex)
        if insertIndex == 0 {
            rescheduleTimerLocked()
        }
        return true
    }

    private func unregister(_ waiter: DispatchWaiter) {
        let id = ObjectIdentifier(waiter)
        lock.lock()
        defer { lock.unlock() }
        readWaiters.removeAll { $0.id == id }
        writeWaiters.removeAll { $0.id == id }
        timedWaiters.removeAll { $0.id == id }
        if readWaiters.isEmpty { disarmReadLocked() }
        if writeWaiters.isEmpty { disarmWriteLocked() }
        if timedWaiters.first?.deadline != scheduledDeadline {
            rescheduleTimerLocked()
        }
    }

    private func handleTimeouts() {
        let expired: [DispatchWaiter] = lock.withLock {
            guard !closed else { return [] }
            let now = ContinuousClock.now
            var due: [DispatchWaiter] = []
            while let first = timedWaiters.first, first.deadline <= now {
                timedWaiters.removeFirst()
                readWaiters.removeAll { $0.id == first.id }
                writeWaiters.removeAll { $0.id == first.id }
                due.append(first.waiter)
            }
            if readWaiters.isEmpty { disarmReadLocked() }
            if writeWaiters.isEmpty { disarmWriteLocked() }
            rescheduleTimerLocked()
            return due
        }
        for waiter in expired {
            waiter.finish(.failure(SSHError.timedOut))
        }
    }

    private func rescheduleTimerLocked() {
        guard !closed else { return }
        if let earliest = timedWaiters.first?.deadline {
            scheduledDeadline = earliest
            timeoutTimer.schedule(
                deadline: .now() + SocketReadiness.dispatchInterval(until: earliest),
                leeway: .milliseconds(1))
        } else if scheduledDeadline != nil {
            scheduledDeadline = nil
            timeoutTimer.schedule(deadline: .distantFuture)
        }
    }

    private func popPreferredLocked(from waiters: inout [WaiterEntry]) -> WaiterEntry? {
        if let index = waiters.firstIndex(where: { $0.holdingOperation }) {
            return waiters.remove(at: index)
        }
        if let index = waiters.firstIndex(where: { $0.isInteractive }) {
            return waiters.remove(at: index)
        }
        if !waiters.isEmpty {
            return waiters.removeFirst()
        }
        return nil
    }

    private func handleReady(direction: SocketDirections) {
        while true {
            let candidate: DispatchWaiter? = lock.withLock {
                if direction == .read {
                    disarmReadLocked()
                } else {
                    disarmWriteLocked()
                }
                guard !closed else { return nil }
                let entry: WaiterEntry?
                if direction == .read {
                    entry = popPreferredLocked(from: &readWaiters)
                    if let entry {
                        writeWaiters.removeAll { $0.id == entry.id }
                    }
                } else {
                    entry = popPreferredLocked(from: &writeWaiters)
                    if let entry {
                        readWaiters.removeAll { $0.id == entry.id }
                    }
                }
                if let entry {
                    timedWaiters.removeAll { $0.id == entry.id }
                    if timedWaiters.first?.deadline != scheduledDeadline {
                        rescheduleTimerLocked()
                    }
                }
                if readWaiters.isEmpty { disarmReadLocked() }
                if writeWaiters.isEmpty { disarmWriteLocked() }
                return entry?.waiter
            }
            guard let candidate else { return }
            if candidate.finish(.success(())) {
                return
            }
        }
    }

    private func armReadLocked() {
        guard !closed, !readArmed else { return }
        readArmed = true
        if !readActivated {
            readActivated = true
            readSource.activate()
        } else {
            readSource.resume()
        }
    }

    private func disarmReadLocked() {
        guard !closed, readArmed else { return }
        readArmed = false
        readSource.suspend()
    }

    private func armWriteLocked() {
        guard !closed, !writeArmed else { return }
        writeArmed = true
        if !writeActivated {
            writeActivated = true
            writeSource.activate()
        } else {
            writeSource.resume()
        }
    }

    private func disarmWriteLocked() {
        guard !closed, writeArmed else { return }
        writeArmed = false
        writeSource.suspend()
    }
}

final class DirectTCPIPPumpMonitor: @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(
        label: "dev.bybee.heeler.ssh.direct-tcpip-pump",
        qos: .userInitiated)
    private let outerRead: any DispatchSourceRead
    private let outerWrite: any DispatchSourceWrite
    private let innerRead: any DispatchSourceRead
    private let innerWrite: any DispatchSourceWrite
    private let timeoutTimer: any DispatchSourceTimer

    private var outerReadActivated = false
    private var outerReadArmed = false
    private var outerWriteActivated = false
    private var outerWriteArmed = false
    private var innerReadActivated = false
    private var innerReadArmed = false
    private var innerWriteActivated = false
    private var innerWriteArmed = false
    private var closed = false
    private var activeWaiter: DispatchWaiter?
    private var activeDeadline: ContinuousClock.Instant?

    init?(outer: SessionSocket, inner: SessionSocket) {
        guard outer.beginWait() else { return nil }
        guard outer.beginWait() else {
            outer.endWait()
            return nil
        }
        guard inner.beginWait() else {
            outer.endWait()
            outer.endWait()
            return nil
        }
        guard inner.beginWait() else {
            inner.endWait()
            outer.endWait()
            outer.endWait()
            return nil
        }
        outerRead = DispatchSource.makeReadSource(fileDescriptor: outer.descriptor, queue: queue)
        outerWrite = DispatchSource.makeWriteSource(fileDescriptor: outer.descriptor, queue: queue)
        innerRead = DispatchSource.makeReadSource(fileDescriptor: inner.descriptor, queue: queue)
        innerWrite = DispatchSource.makeWriteSource(fileDescriptor: inner.descriptor, queue: queue)
        timeoutTimer = DispatchSource.makeTimerSource(queue: queue)
        outerRead.setCancelHandler { outer.endWait() }
        outerWrite.setCancelHandler { outer.endWait() }
        innerRead.setCancelHandler { inner.endWait() }
        innerWrite.setCancelHandler { inner.endWait() }
        outerRead.setEventHandler { [weak self] in self?.handleReady() }
        outerWrite.setEventHandler { [weak self] in self?.handleReady() }
        innerRead.setEventHandler { [weak self] in self?.handleReady() }
        innerWrite.setEventHandler { [weak self] in self?.handleReady() }
        timeoutTimer.setEventHandler { [weak self] in self?.handleTimeout() }
        timeoutTimer.schedule(deadline: .distantFuture)
        timeoutTimer.activate()
    }

    deinit {
        close()
    }

    func wait(
        outerDirections: SocketDirections,
        innerDirections: SocketDirections,
        until deadline: ContinuousClock.Instant
    ) async throws {
        guard !outerDirections.isEmpty || !innerDirections.isEmpty else {
            await Task.yield()
            return
        }
        if Task.isCancelled { throw SSHError.cancelled }
        if ContinuousClock.now >= deadline { throw SSHError.timedOut }

        let waiter = DispatchWaiter()
        defer { clearWaiter(waiter) }

        let armed: Bool = lock.withLock {
            guard !closed, !waiter.isFinished else { return false }
            activeWaiter = waiter
            activeDeadline = deadline
            if outerDirections.contains(.read) { armLocked(outerRead, activated: &outerReadActivated, armed: &outerReadArmed) }
            if outerDirections.contains(.write) { armLocked(outerWrite, activated: &outerWriteActivated, armed: &outerWriteArmed) }
            if innerDirections.contains(.read) { armLocked(innerRead, activated: &innerReadActivated, armed: &innerReadArmed) }
            if innerDirections.contains(.write) { armLocked(innerWrite, activated: &innerWriteActivated, armed: &innerWriteArmed) }
            timeoutTimer.schedule(
                deadline: .now() + SocketReadiness.dispatchInterval(until: deadline),
                leeway: .milliseconds(1))
            return true
        }
        if !armed {
            waiter.finish(.success(()))
        }

        try await withTaskCancellationHandler {
            try await waiter.value()
        } onCancel: {
            waiter.finish(.failure(SSHError.cancelled))
        }
    }

    func close() {
        let waiter: DispatchWaiter? = lock.withLock {
            guard !closed else { return nil }
            closed = true
            let current = activeWaiter
            activeWaiter = nil
            activeDeadline = nil
            timeoutTimer.cancel()
            cancelLocked(outerRead, activated: &outerReadActivated, armed: &outerReadArmed)
            cancelLocked(outerWrite, activated: &outerWriteActivated, armed: &outerWriteArmed)
            cancelLocked(innerRead, activated: &innerReadActivated, armed: &innerReadArmed)
            cancelLocked(innerWrite, activated: &innerWriteActivated, armed: &innerWriteArmed)
            return current
        }
        waiter?.finish(.success(()))
    }

    private func clearWaiter(_ waiter: DispatchWaiter) {
        lock.withLock {
            guard activeWaiter === waiter else { return }
            activeWaiter = nil
            activeDeadline = nil
            disarmAllLocked()
            if !closed {
                timeoutTimer.schedule(deadline: .distantFuture)
            }
        }
    }

    private func handleReady() {
        let waiter: DispatchWaiter? = lock.withLock {
            disarmAllLocked()
            if !closed {
                timeoutTimer.schedule(deadline: .distantFuture)
            }
            let current = activeWaiter
            activeWaiter = nil
            activeDeadline = nil
            return current
        }
        waiter?.finish(.success(()))
    }

    private func handleTimeout() {
        let waiter: DispatchWaiter? = lock.withLock {
            guard let activeDeadline else { return nil }
            let now = ContinuousClock.now
            guard now >= activeDeadline else {
                if !closed {
                    timeoutTimer.schedule(
                        deadline: .now() + SocketReadiness.dispatchInterval(until: activeDeadline),
                        leeway: .milliseconds(1))
                }
                return nil
            }
            disarmAllLocked()
            if !closed {
                timeoutTimer.schedule(deadline: .distantFuture)
            }
            let current = activeWaiter
            activeWaiter = nil
            self.activeDeadline = nil
            return current
        }
        waiter?.finish(.failure(SSHError.timedOut))
    }

    private func disarmAllLocked() {
        disarmLocked(outerRead, armed: &outerReadArmed)
        disarmLocked(outerWrite, armed: &outerWriteArmed)
        disarmLocked(innerRead, armed: &innerReadArmed)
        disarmLocked(innerWrite, armed: &innerWriteArmed)
    }

    private func armLocked(
        _ source: any DispatchSourceProtocol,
        activated: inout Bool,
        armed: inout Bool
    ) {
        guard !closed, !armed else { return }
        armed = true
        if !activated {
            activated = true
            source.activate()
        } else {
            source.resume()
        }
    }

    private func disarmLocked(
        _ source: any DispatchSourceProtocol,
        armed: inout Bool
    ) {
        guard !closed, armed else { return }
        armed = false
        source.suspend()
    }

    private func cancelLocked(
        _ source: any DispatchSourceProtocol,
        activated: inout Bool,
        armed: inout Bool
    ) {
        source.cancel()
        if !activated {
            activated = true
            armed = true
            source.activate()
        } else if !armed {
            armed = true
            source.resume()
        }
    }
}

final class DispatchWaiter: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, any Error>?
    private var result: Result<Void, any Error>?
    private var sources: [any DispatchSourceProtocol] = []
    private var pendingSourceCancellations = 0
    private var timeoutTask: Task<Void, Never>?

    var isFinished: Bool {
        lock.withLock { result != nil }
    }

    func add(_ source: any DispatchSourceProtocol) {
        lock.lock()
        pendingSourceCancellations += 1
        source.setCancelHandler { [self] in sourceDidCancel() }
        sources.append(source)
        lock.unlock()
    }

    func setTimeout(_ task: Task<Void, Never>) {
        lock.lock()
        if result != nil {
            lock.unlock()
            task.cancel()
            return
        }
        timeoutTask = task
        lock.unlock()
    }

    func activateAll() {
        lock.lock()
        let currentSources = sources
        lock.unlock()
        for source in currentSources {
            source.activate()
        }
    }

    func value() async throws {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if let result, pendingSourceCancellations == 0 {
                lock.unlock()
                continuation.resume(with: result)
            } else {
                self.continuation = continuation
                lock.unlock()
            }
        }
    }

    @discardableResult
    func finish(_ result: Result<Void, any Error>) -> Bool {
        lock.lock()
        guard self.result == nil else {
            lock.unlock()
            return false
        }
        self.result = result
        let currentSources = sources
        sources.removeAll()
        let timeoutTask = self.timeoutTask
        self.timeoutTask = nil
        let continuation = pendingSourceCancellations == 0 ? self.continuation : nil
        if continuation != nil { self.continuation = nil }
        lock.unlock()

        timeoutTask?.cancel()
        for source in currentSources {
            source.cancel()
        }
        continuation?.resume(with: result)
        return true
    }

    private func sourceDidCancel() {
        lock.lock()
        pendingSourceCancellations -= 1
        guard
            pendingSourceCancellations == 0,
            let result,
            let continuation
        else {
            lock.unlock()
            return
        }
        self.continuation = nil
        lock.unlock()
        continuation.resume(with: result)
    }
}
