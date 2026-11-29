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
    }

    private final class DescriptorCloser: @unchecked Sendable {
        private let lock = NSLock()
        private var descriptor: Int32
        private var pendingCancels = 2

        init(descriptor: Int32) {
            self.descriptor = descriptor
        }

        func sourceDidCancel() {
            let fdToClose: Int32? = lock.withLock {
                pendingCancels -= 1
                guard pendingCancels == 0, descriptor >= 0 else { return nil }
                let fd = descriptor
                descriptor = -1
                return fd
            }
            if let fdToClose {
                Darwin.close(fdToClose)
            }
        }
    }

    private let lock = NSLock()
    private let queue = DispatchQueue(
        label: "dev.bybee.heeler.ssh.socket-readiness",
        qos: .userInitiated)
    private let readSource: any DispatchSourceRead
    private let writeSource: any DispatchSourceWrite
    private let closer: DescriptorCloser

    private var readActivated = false
    private var readArmed = false
    private var writeActivated = false
    private var writeArmed = false
    private var closed = false
    private var readWaiters: [WaiterEntry] = []
    private var writeWaiters: [WaiterEntry] = []

    init(descriptor: Int32) {
        let closer = DescriptorCloser(descriptor: descriptor)
        self.closer = closer
        readSource = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        writeSource = DispatchSource.makeWriteSource(fileDescriptor: descriptor, queue: queue)
        readSource.setCancelHandler { closer.sourceDidCancel() }
        writeSource.setCancelHandler { closer.sourceDidCancel() }
        readSource.setEventHandler { [weak self] in
            self?.handleReady(direction: .read)
        }
        writeSource.setEventHandler { [weak self] in
            self?.handleReady(direction: .write)
        }
    }

    deinit {
        close()
    }

    func wait(
        directions: SocketDirections,
        until deadline: ContinuousClock.Instant,
        cancellable: Bool = true,
        holdingOperation: Bool = false,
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

        if !register(waiter, directions: directions, holdingOperation: holdingOperation) {
            waiter.finish(.success(()))
        } else {
            let timeoutTask = Task { [weak waiter] in
                do {
                    try await Task.sleep(for: remaining)
                } catch {
                    return
                }
                waiter?.finish(.failure(SSHError.timedOut))
            }
            waiter.setTimeout(timeoutTask)
            if let watch, !watch.register(waiter) {
                waiter.finish(.success(()))
            }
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
        holdingOperation: Bool
    ) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return false }
        let entry = WaiterEntry(
            id: ObjectIdentifier(waiter),
            waiter: waiter,
            holdingOperation: holdingOperation)
        if directions.contains(.read) {
            readWaiters.append(entry)
            armReadLocked()
        }
        if directions.contains(.write) {
            writeWaiters.append(entry)
            armWriteLocked()
        }
        return true
    }

    private func unregister(_ waiter: DispatchWaiter) {
        let id = ObjectIdentifier(waiter)
        lock.lock()
        defer { lock.unlock() }
        readWaiters.removeAll { $0.id == id }
        writeWaiters.removeAll { $0.id == id }
        if readWaiters.isEmpty { disarmReadLocked() }
        if writeWaiters.isEmpty { disarmWriteLocked() }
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
                    if let index = readWaiters.firstIndex(where: { $0.holdingOperation }) {
                        entry = readWaiters.remove(at: index)
                    } else if !readWaiters.isEmpty {
                        entry = readWaiters.removeFirst()
                    } else {
                        entry = nil
                    }
                    if let entry {
                        writeWaiters.removeAll { $0.id == entry.id }
                    }
                } else {
                    if let index = writeWaiters.firstIndex(where: { $0.holdingOperation }) {
                        entry = writeWaiters.remove(at: index)
                    } else if !writeWaiters.isEmpty {
                        entry = writeWaiters.removeFirst()
                    } else {
                        entry = nil
                    }
                    if let entry {
                        readWaiters.removeAll { $0.id == entry.id }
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

final class DispatchWaiter: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, any Error>?
    private var result: Result<Void, any Error>?
    private var sources: [any DispatchSourceProtocol] = []
    private var pendingSourceCancellations = 0
    private var timeoutTask: Task<Void, Never>?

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
