import Foundation

/// One tmux control-mode client on one exec (ADR 0045). Commands go out a
/// line each in the order they were sent; tmux replies in that order, so the
/// client hands each reply to the command that asked by order alone. The
/// pane output and notifications between replies are delivered in between,
/// in the order tmux printed them.
///
/// The exec runs a shell that starts tmux, so nothing is written until tmux
/// has printed: a line written earlier could be read by the shell instead.
/// Closing is the exception, and the shell has already read its `exit`, so
/// that line cannot become a shell command. The client ends once, for every
/// command still waiting and every event reader.
package actor TmuxControlClient {
    package enum Event: Equatable, Sendable {
        case output(pane: String, bytes: Data)
        case notification(TmuxControlNotification)
        /// The reply to a command sent with `send(_:tag:)`.
        case replied(tag: UInt64, TmuxControlReply)
        /// The last event.
        case ended(End)
    }

    package enum End: Equatable, Sendable {
        /// tmux ended the client with `%exit`: it was detached, its session
        /// ended, or the server exited. tmux gives a reason for some of these.
        case exited(reason: String?)
        /// The exec ended without tmux saying so: tmux died or never started.
        case channelEnded
        case failed(TransportError)
        /// Heeler closed the client.
        case closed
    }

    /// What a command still waiting gets once the client ended.
    package struct Ended: Error, Equatable {
        package let end: End

        package init(
            end: End
        ) {
            self.end = end
        }
    }

    private enum Waiter {
        case tagged(UInt64)
        case run(UInt64)
        case sequence(UInt64)
        case dropped(skipFollowingOnError: Int)
        case setup(forRun: UInt64, skipFollowingOnError: Int)
    }

    private struct PendingSequence {
        let expected: Int
        var replies: [TmuxControlReply]
        let continuation: CheckedContinuation<[TmuxControlReply], any Error>
    }

    private struct QueuedLine: Sendable {
        package let data: Data
        package let writeWaiterID: UInt64?
    }

    private static let maxWriteBatchBytes = 32 * 1024

    package nonisolated let events: AsyncStream<Event>
    private let eventSink: AsyncStream<Event>.Continuation
    private let channel: any WindowsTerminalExecChannel
    private let closeCommand: TmuxControlCommand
    private let readTimeout: Duration
    private let writeTimeout: Duration
    private let closeTimeout: Duration
    private let waitsForFirstOutput: Bool
    private let batchesWrites: Bool
    private var reader: TmuxControlReader
    private var waiters: [Waiter] = []
    private var waitersHead = 0
    private var outbox: [QueuedLine] = []
    private var outboxHead = 0
    private var outboxClosed = false
    private var writerWaiter: CheckedContinuation<[QueuedLine]?, Never>?
    private var writerInFlight = false
    private var runs: [UInt64: CheckedContinuation<TmuxControlReply, any Error>] = [:]
    private var sequences: [UInt64: PendingSequence] = [:]
    private var nextRun: UInt64 = 0
    private var writeWaiters: [UInt64: CheckedContinuation<Void, any Error>] = [:]
    private var nextWriteWaiterID: UInt64 = 0
    private var repliedToClient = false
    private var writer: Task<Void, Never>?
    private var isClosing = false
    private var closeWaiters: [CheckedContinuation<Void, Never>] = []

    package private(set) var startReplies: [TmuxControlReply] = []
    package private(set) var end: End?

    package init(
        channel: any WindowsTerminalExecChannel,
        closeCommand: TmuxControlCommand,
        readTimeout: Duration = .seconds(30),
        writeTimeout: Duration = .seconds(10),
        closeTimeout: Duration = .seconds(2),
        reader: TmuxControlReader = TmuxControlReader(),
        waitsForFirstOutput: Bool = true,
        batchesWrites: Bool = false
    ) {
        self.channel = channel
        self.closeCommand = closeCommand
        self.readTimeout = readTimeout
        self.writeTimeout = writeTimeout
        self.closeTimeout = closeTimeout
        self.reader = reader
        self.waitsForFirstOutput = waitsForFirstOutput
        self.batchesWrites = batchesWrites
        (events, eventSink) = AsyncStream.makeStream(of: Event.self)
        Task { await self.start() }
    }

    private func start() {
        if !waitsForFirstOutput {
            startWriting()
        }
        Task { await self.read() }
    }

    package var waitingCommands: Int { waiters.count - waitersHead }

    package var isWriting: Bool { writer != nil }

    package func send(_ command: TmuxControlCommand, tag: UInt64) throws {
        precondition(command.replies == 1)
        if let end { throw Ended(end: end) }
        waiters.append(.tagged(tag))
        enqueueLine(QueuedLine(data: Self.line([command]), writeWaiterID: nil))
    }

    package func post(after setup: [TmuxControlCommand] = [], _ command: TmuxControlCommand) throws {
        if let end { throw Ended(end: end) }
        let commands = setup + [command]
        waiters.append(contentsOf: Self.replyWaiters(for: commands) { .dropped(skipFollowingOnError: $0) })
        enqueueLine(QueuedLine(data: Self.line(commands), writeWaiterID: nil))
    }

    package func flushWrites() async throws {
        if let end { throw Ended(end: end) }
        try Task.checkCancellation()
        if writer != nil, outboxHead >= outbox.count, !writerInFlight {
            return
        }
        nextWriteWaiterID += 1
        let id = nextWriteWaiterID
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else if let end {
                    continuation.resume(throwing: Ended(end: end))
                } else if writer != nil, outboxHead >= outbox.count, !writerInFlight {
                    continuation.resume()
                } else {
                    writeWaiters[id] = continuation
                    enqueueLine(QueuedLine(data: Data(), writeWaiterID: id))
                }
            }
        } onCancel: {
            Task { await self.cancelWriteWaiter(id) }
        }
    }

    package func abortFlushWaiters() {
        let waitingWrites = writeWaiters
        writeWaiters = [:]
        for continuation in waitingWrites.values {
            continuation.resume(throwing: CancellationError())
        }
    }

    private func cancelWriteWaiter(_ id: UInt64) {
        writeWaiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
    }

    package func run(
        after setup: [TmuxControlCommand] = [],
        _ command: TmuxControlCommand,
        timeout: Duration,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        onSent: (@Sendable () -> Void)? = nil
    ) async throws -> TmuxControlReply {
        precondition(command.replies == 1)
        return try await enqueueAndRun(
            setup: setup, command: command,
            timeout: timeout, sleep: sleep, onSent: onSent)
    }

    package func runSequence(
        _ commands: [TmuxControlCommand],
        timeout: Duration,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        onSent: (@Sendable () -> Void)? = nil
    ) async throws -> [TmuxControlReply] {
        precondition(commands.allSatisfy { $0.replies == 1 })
        guard !commands.isEmpty else { return [] }
        if let end { throw Ended(end: end) }
        try Task.checkCancellation()
        nextRun += 1
        let id = nextRun
        for _ in commands {
            waiters.append(.sequence(id))
        }
        var payload = Data()
        for command in commands {
            payload.append(Self.line([command]))
        }
        enqueueLine(QueuedLine(data: payload, writeWaiterID: nil))
        onSent?()
        let timer = Task { [weak self] in
            try await sleep(timeout)
            await self?.stopWaitingSequence(id, with: TransportError.timedOut)
        }
        defer { timer.cancel() }
        let expected = commands.count
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    sequences[id] = PendingSequence(
                        expected: expected,
                        replies: [],
                        continuation: continuation)
                }
            }
        } onCancel: {
            Task { await self.stopWaitingSequence(id, with: CancellationError()) }
        }
    }

    private func enqueueAndRun(
        setup: [TmuxControlCommand],
        command: TmuxControlCommand,
        timeout: Duration,
        sleep: @escaping @Sendable (Duration) async throws -> Void,
        onSent: (@Sendable () -> Void)?
    ) async throws -> TmuxControlReply {
        if let end { throw Ended(end: end) }
        try Task.checkCancellation()
        nextRun += 1
        let id = nextRun
        waiters.append(contentsOf: Self.replyWaiters(for: setup) { .setup(forRun: id, skipFollowingOnError: $0) })
        waiters.append(.run(id))
        enqueueLine(QueuedLine(data: Self.line(setup + [command]), writeWaiterID: nil))
        onSent?()
        let timer = Task { [weak self] in
            try await sleep(timeout)
            await self?.stopWaiting(id, with: TransportError.timedOut)
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    runs[id] = continuation
                }
            }
        } onCancel: {
            Task { await self.stopWaiting(id, with: CancellationError()) }
        }
    }

    package func close() async {
        if !isClosing, end == nil {
            isClosing = true
            try? post(closeCommand)
            startWriting()
        } else {
            isClosing = true
        }
        await waitForEnd(within: closeTimeout)
        if end == nil {
            finish(.closed, closingChannel: false)
        }
        try? await channel.close(timeout: closeTimeout)
    }

    private func waitForEnd(within timeout: Duration) async {
        if end != nil { return }
        let timeoutTask = Task { [weak self] in
            do { try await Task.sleep(for: timeout) } catch { return }
            await self?.resumeCloseWaiters()
        }
        defer { timeoutTask.cancel() }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            if self.end != nil {
                continuation.resume()
            } else {
                self.closeWaiters.append(continuation)
            }
        }
    }

    private func resumeCloseWaiters() {
        let waiting = closeWaiters
        closeWaiters.removeAll()
        for waiter in waiting { waiter.resume() }
    }

    private static func line(_ commands: [TmuxControlCommand]) -> Data {
        Data((commands.map(\.line).joined(separator: " ; ") + "\n").utf8)
    }

    private static func replyWaiters(
        for commands: [TmuxControlCommand], ownReply: (_ skipFollowingOnError: Int) -> Waiter
    ) -> [Waiter] {
        var following = commands.reduce(0) { $0 + $1.replies }
        var waiters: [Waiter] = []
        for command in commands {
            following -= command.replies
            waiters.append(ownReply(command.replies - 1 + following))
            waiters.append(
                contentsOf: repeatElement(Waiter.dropped(skipFollowingOnError: 0), count: command.replies - 1))
        }
        return waiters
    }

    private func stopWaiting(_ id: UInt64, with error: any Error) {
        runs.removeValue(forKey: id)?.resume(throwing: error)
    }

    private func stopWaitingSequence(_ id: UInt64, with error: any Error) {
        sequences.removeValue(forKey: id)?.continuation.resume(throwing: error)
    }

    private func read() async {
        while end == nil {
            let bytes: Data?
            do {
                bytes = try await channel.read(maximumBytes: 64 * 1024, timeout: readTimeout)
            } catch TransportError.timedOut {
                continue
            } catch {
                finish(.failed(Self.transportError(error)))
                return
            }
            guard end == nil else { return }
            guard let bytes else {
                finish(.channelEnded)
                return
            }
            guard !bytes.isEmpty else { continue }
            startWriting()
            let read: [TmuxControlReader.Event]
            do {
                read = try reader.read(bytes)
            } catch {
                finish(
                    .failed(.malformedResponse(String(localized: "Tmux: The control client printed a line too long to read."))))
                return
            }
            var pendingOutputPane: String?
            var pendingOutputBytes = Data()
            for event in read {
                if case .output(let pane, let chunk) = event {
                    if let currentPane = pendingOutputPane {
                        if currentPane == pane {
                            pendingOutputBytes.append(chunk)
                            continue
                        }
                        eventSink.yield(.output(pane: currentPane, bytes: pendingOutputBytes))
                        pendingOutputPane = pane
                        pendingOutputBytes = chunk
                    } else {
                        pendingOutputPane = pane
                        pendingOutputBytes = chunk
                    }
                    continue
                }
                if let currentPane = pendingOutputPane {
                    eventSink.yield(.output(pane: currentPane, bytes: pendingOutputBytes))
                    pendingOutputPane = nil
                    pendingOutputBytes = Data()
                }
                take(event)
                if end != nil { return }
            }
            if let currentPane = pendingOutputPane, end == nil {
                eventSink.yield(.output(pane: currentPane, bytes: pendingOutputBytes))
            }
        }
    }

    private func popWaiter() -> Waiter? {
        guard waitersHead < waiters.count else { return nil }
        let waiter = waiters[waitersHead]
        waitersHead += 1
        if waitersHead == waiters.count {
            waiters.removeAll(keepingCapacity: true)
            waitersHead = 0
        } else if waitersHead >= 64, waitersHead * 2 >= waiters.count {
            waiters.removeFirst(waitersHead)
            waitersHead = 0
        }
        return waiter
    }

    private func dropWaiters(_ count: Int) {
        let dropCount = min(count, waiters.count - waitersHead)
        waitersHead += dropCount
        if waitersHead == waiters.count {
            waiters.removeAll(keepingCapacity: true)
            waitersHead = 0
        } else if waitersHead >= 64, waitersHead * 2 >= waiters.count {
            waiters.removeFirst(waitersHead)
            waitersHead = 0
        }
    }

    private func take(_ event: TmuxControlReader.Event) {
        switch event {
        case .reply(let reply):
            guard reply.fromClient else {
                if !repliedToClient { startReplies.append(reply) }
                return
            }
            repliedToClient = true
            guard let waiter = popWaiter() else {
                finish(.failed(.malformedResponse(String(localized: "Tmux: A reply came that no command asked for."))))
                return
            }
            switch waiter {
            case .tagged(let tag):
                eventSink.yield(.replied(tag: tag, reply))
            case .run(let id):
                runs.removeValue(forKey: id)?.resume(returning: reply)
            case .sequence(let id):
                if var pending = sequences[id] {
                    pending.replies.append(reply)
                    if pending.replies.count >= pending.expected {
                        sequences.removeValue(forKey: id)
                        pending.continuation.resume(returning: pending.replies)
                    } else {
                        sequences[id] = pending
                    }
                }
            case .dropped(let skipFollowingOnError):
                if !reply.succeeded, skipFollowingOnError > 0 {
                    dropWaiters(skipFollowingOnError)
                }
            case .setup(let runID, let skipFollowingOnError):
                if !reply.succeeded {
                    dropWaiters(skipFollowingOnError)
                    if waitersHead < waiters.count, case .run(let nextID) = waiters[waitersHead], nextID == runID {
                        _ = popWaiter()
                    }
                    runs.removeValue(forKey: runID)?.resume(returning: reply)
                }
            }
        case .output(let pane, let bytes):
            eventSink.yield(.output(pane: pane, bytes: bytes))
        case .notification(let notification):
            eventSink.yield(.notification(notification))
        case .exit(let reason):
            finish(.exited(reason: reason))
        }
    }

    private func enqueueLine(_ item: QueuedLine) {
        guard !outboxClosed else { return }
        if let waiter = writerWaiter {
            writerWaiter = nil
            writerInFlight = true
            waiter.resume(returning: [item])
        } else {
            outbox.append(item)
        }
    }

    private func takeNextBatch() async -> [QueuedLine]? {
        if outboxHead < outbox.count {
            writerInFlight = true
            return drainOutboxBatch()
        }
        if outboxClosed || end != nil {
            writerInFlight = false
            return nil
        }
        writerInFlight = false
        return await withCheckedContinuation { continuation in
            if outboxHead < outbox.count {
                writerInFlight = true
                continuation.resume(returning: drainOutboxBatch())
            } else if outboxClosed || end != nil {
                continuation.resume(returning: nil)
            } else {
                writerWaiter = continuation
            }
        }
    }

    private func drainOutboxBatch() -> [QueuedLine] {
        guard outboxHead < outbox.count else { return [] }
        if !batchesWrites {
            let item = outbox[outboxHead]
            outboxHead += 1
            compactOutbox()
            return [item]
        }
        var batch: [QueuedLine] = []
        var totalBytes = 0
        while outboxHead < outbox.count {
            let next = outbox[outboxHead]
            if !batch.isEmpty, totalBytes + next.data.count > Self.maxWriteBatchBytes, !next.data.isEmpty {
                break
            }
            batch.append(next)
            totalBytes += next.data.count
            outboxHead += 1
        }
        compactOutbox()
        return batch
    }

    private func compactOutbox() {
        if outboxHead == outbox.count {
            outbox.removeAll(keepingCapacity: true)
            outboxHead = 0
        } else if outboxHead >= 64, outboxHead * 2 >= outbox.count {
            outbox.removeFirst(outboxHead)
            outboxHead = 0
        }
    }

    private func startWriting() {
        guard writer == nil, end == nil else { return }
        writer = Task {
            await self.runWriter()
        }
    }

    private func runWriter() async {
        while let batch = await takeNextBatch() {
            var payload = Data()
            var total = 0
            for item in batch { total += item.data.count }
            if total > 0 {
                if batch.count == 1 {
                    payload = batch[0].data
                } else {
                    payload.reserveCapacity(total)
                    for item in batch where !item.data.isEmpty {
                        payload.append(item.data)
                    }
                }
                do {
                    try await channel.write(payload, timeout: writeTimeout)
                } catch {
                    writerInFlight = false
                    finish(.failed(Self.transportError(error)))
                    return
                }
            }
            writerInFlight = false
            for item in batch {
                if let id = item.writeWaiterID {
                    completeWriteWaiter(id)
                }
            }
        }
    }

    private func completeWriteWaiter(_ id: UInt64) {
        writeWaiters.removeValue(forKey: id)?.resume()
    }

    private func finish(_ end: End, closingChannel: Bool = true) {
        guard self.end == nil else { return }
        self.end = end
        resumeCloseWaiters()
        waiters = []
        waitersHead = 0
        outboxClosed = true
        outbox = []
        outboxHead = 0
        writerInFlight = false
        if let waiter = writerWaiter {
            writerWaiter = nil
            waiter.resume(returning: nil)
        }
        let waiting = runs
        runs = [:]
        for continuation in waiting.values { continuation.resume(throwing: Ended(end: end)) }
        let waitingSequences = sequences
        sequences = [:]
        for pending in waitingSequences.values { pending.continuation.resume(throwing: Ended(end: end)) }
        let waitingWrites = writeWaiters
        writeWaiters = [:]
        for continuation in waitingWrites.values { continuation.resume(throwing: Ended(end: end)) }
        eventSink.yield(.ended(end))
        eventSink.finish()
        if closingChannel {
            let timeout = closeTimeout
            Task { [channel] in try? await channel.close(timeout: timeout) }
        }
    }

    private static func transportError(_ error: any Error) -> TransportError {
        error as? TransportError ?? .channelFailed(detail: String(describing: error))
    }
}
