import Foundation
import HeelerSSH
import Synchronization
import HeelerExtensionCore
import HeelerCore

/// One framed connection to a core: a plain `hello` line, then frames that
/// carry channel-0 RPC and every stream over one duplex channel.
///
/// One writer task sends frames in order, so bytes never interleave, and the
/// reader task always drains, so a stalled consumer never holds up channel-0
/// replies or other streams: each stream's unread bytes are bounded by the
/// credit it has not returned. A stream's first DATA can arrive before the
/// reply that names its channel, so frames are kept by channel from the start.
///
/// Ending is explicit: call `close()`. A link that dies on its own tears down
/// the same way: pending calls fail, streams finish after their buffered bytes,
/// and a mutation already handed to the writer reports outcome unknown. Nothing
/// is ever replayed.
package actor HerdrCoreLink {
    package typealias Sleep = @Sendable (Duration) async throws -> Void

    package static let maximumHelloLineBytes = 1024 * 1024
    /// Streams whose opening reply has not arrived yet. A core only opens one
    /// per request, so more than this is a core that is not following the protocol.
    package static let maximumUnclaimedChannels = 64
    private static let readChunkBytes = 64 * 1024
    private static let readPoll: Duration = .seconds(120)
    private static let minimumWriteTimeout: Duration = .seconds(30)
    private static let slowestWriteBytesPerSecond = 64 * 1024
    private static let longFrameBytes = 1024 * 1024
    private static let maxWriteBatchBytes = 64 * 1024
    private static let closeTimeout: Duration = .seconds(2)
    private static let helloID = "hello"

    private enum Ending {
        case closed
        case failed(any Error)

        package var callFailure: any Error {
            switch self {
            case .closed: TransportError.cancelled
            case .failed(let error): error
            }
        }
    }

    private struct Reply {
        package let result: JSONValue
        package let streamChannel: UInt32?
    }

    private struct PendingCall {
        package let continuation: CheckedContinuation<Reply, any Error>
        package let isMutation: Bool
        package let opensStream: Bool
        package let creditsWhenConsumed: Bool
        package let deadline: Duration
        package var timer: Task<Void, Never>
        package var dispatched = false
        /// It has outlived its deadline behind a long frame.
        package var waitedBehindLongFrame = false
    }

    private struct Outbound {
        package let bytes: Data
        package var callID: String?
        package var completion: CheckedContinuation<Void, any Error>?
    }

    private struct OutboundBatch {
        package let bytes: Data
        package let items: [Outbound]
    }

    private struct StreamState {
        package var chunks: [Data] = []
        package var chunksHead = 0
        package var credit = HerdrCoreFrame.initialCredit
        package var pendingCredit = 0
        package var creditFlushTask: Task<Void, Never>?
        package var waiter: CheckedContinuation<Data?, any Error>?
        package var claimed = false
        package var serverClosed = false
        package var creditsWhenConsumed = false
    }

    private let channel: any HeelerSSHAPIChannel
    private let sleep: Sleep
    private let creditBatchThreshold: Int
    private let creditFlushDelay: Duration
    private nonisolated let lastStreamActivityBox = Mutex<ContinuousClock.Instant?>(nil)

    package nonisolated var lastStreamActivity: ContinuousClock.Instant? {
        lastStreamActivityBox.withLock { $0 }
    }

    private var plainInput: Data? = Data()
    private var decoder = HerdrCoreFrameDecoder()

    private var nextRequestID: UInt64 = 0
    private var pending: [String: PendingCall] = [:]
    private var abandonedStreamOpens: Set<String> = []

    private var highOutbox: [Outbound] = []
    private var highHead = 0
    private var normalOutbox: [Outbound] = []
    private var normalHead = 0
    private var inFlight: [Outbound] = []
    private var inFlightBytes = 0
    private var writerWaiter: CheckedContinuation<OutboundBatch?, Never>?

    private var streams: [UInt32: StreamState] = [:]
    private var retired: Set<UInt32> = []

    private var ending: Ending?
    private var readerTask: Task<Void, Never>?
    private var writerTask: Task<Void, Never>?
    private var closeTask: Task<Void, Never>?
    private var coreID = ""

    private init(
        channel: any HeelerSSHAPIChannel,
        sleep: @escaping Sleep,
        creditBatchThreshold: Int,
        creditFlushDelay: Duration
    ) {
        self.channel = channel
        self.sleep = sleep
        self.creditBatchThreshold = creditBatchThreshold
        self.creditFlushDelay = creditFlushDelay
    }

    package static func connect(
        over channel: any HeelerSSHAPIChannel,
        helloDeadline: Duration = .seconds(10),
        sleep: @escaping Sleep = { try await Task.sleep(for: $0) },
        creditBatchThreshold: Int = 0,
        creditFlushDelay: Duration = .milliseconds(50)
    ) async throws -> (link: HerdrCoreLink, info: HerdrCoreServerInfo) {
        let link = HerdrCoreLink(
            channel: channel,
            sleep: sleep,
            creditBatchThreshold: creditBatchThreshold,
            creditFlushDelay: creditFlushDelay)
        do {
            return (link, try await link.handshake(deadline: helloDeadline))
        } catch {
            await link.close()
            throw error
        }
    }

    /// How long one write may take: a whole frame has to cross a slow link.
    package static func writeTimeout(forBytes count: Int) -> Duration {
        max(minimumWriteTimeout, .seconds(count / slowestWriteBytesPerSecond))
    }

    /// False once the link ended, on its own or by `close()`. It never reopens.
    package var isOpen: Bool { ending == nil }

    // MARK: Calls

    /// One channel-0 call. Its reply is matched by id in any order. Past its
    /// deadline it throws `.timedOut`, or `.coreMutationOutcomeUnknown` for a
    /// mutation already handed to the writer; the link stays up and the late
    /// reply is dropped.
    package func call(
        _ method: String,
        params: JSONValue = .object([:]),
        deadline: Duration,
        isMutation: Bool = false,
        highPriority: Bool = false
    ) async throws -> JSONValue {
        let effectiveHighPriority = highPriority || SSHOperationContext.priority == .interactive
        return try await request(
            method, params: params, deadline: deadline, isMutation: isMutation, opensStream: false,
            creditsWhenConsumed: false, highPriority: effectiveHighPriority
        ).result
    }

    package func openStream(
        _ method: String,
        params: JSONValue,
        deadline: Duration,
        isMutation: Bool = false,
        creditsWhenConsumed: Bool = false,
        highPriority: Bool = false
    ) async throws -> (result: JSONValue, stream: HerdrCoreLinkStream) {
        let effectiveHighPriority = highPriority || SSHOperationContext.priority == .interactive
        let reply = try await request(
            method, params: params, deadline: deadline, isMutation: isMutation, opensStream: true,
            creditsWhenConsumed: creditsWhenConsumed, highPriority: effectiveHighPriority)
        guard let channel = reply.streamChannel else {
            throw TransportError.malformedResponse(String(localized: "Herdr Core: \(method) named no channel."))
        }
        return (reply.result, HerdrCoreLinkStream(channel: channel, link: self))
    }

    package func serverStatus(deadline: Duration) async throws -> HerdrCoreServerStatus {
        try HerdrCoreServerStatus(result: await call("server.status", deadline: deadline, highPriority: true))
    }

    /// Subscribes to every Terminal's events on a channel of their own, with
    /// a fresh cursor from this subscribe's snapshot.
    package func subscribeEvents(deadline: Duration) async throws -> HerdrCoreEventStream {
        let (result, stream) = try await openStream(
            "events.subscribe", params: .object([:]), deadline: deadline)
        do {
            return HerdrCoreEventStream(
                snapshot: try HerdrCoreSnapshot(result: result), coreID: coreID, source: stream)
        } catch {
            await stream.close()
            throw error
        }
    }

    /// Tears the link down and closes the channel. Idempotent.
    package func close() async {
        tearDown(.closed)
        await closeTask?.value
    }

    private func handshake(deadline: Duration) async throws -> HerdrCoreServerInfo {
        readerTask = Task { await runReader() }
        writerTask = Task { await runWriter() }
        let line = try HerdrCoreServerInfo.helloRequestLine(id: Self.helloID)
        let reply = try await exchange(
            id: Self.helloID, bytes: Data(line.utf8), deadline: deadline,
            isMutation: false, opensStream: false, creditsWhenConsumed: false, highPriority: false)
        let info = try HerdrCoreServerInfo(hello: reply.result)
        coreID = info.coreID
        return info
    }

    private func request(
        _ method: String, params: JSONValue, deadline: Duration, isMutation: Bool, opensStream: Bool,
        creditsWhenConsumed: Bool, highPriority: Bool
    ) async throws -> Reply {
        nextRequestID += 1
        let id = String(nextRequestID)
        let payload = try HerdrCoreWire.requestPayload(id: id, method: method, params: params)
        let bytes: Data
        do {
            bytes = try HerdrCoreFrame(channel: 0, kind: .data, payload: payload).encoded()
        } catch {
            throw TransportError.channelFailed(
                detail: String(localized: "The Herdr Core request exceeds the frame limit."))
        }
        return try await exchange(
            id: id, bytes: bytes, deadline: deadline, isMutation: isMutation, opensStream: opensStream,
            creditsWhenConsumed: creditsWhenConsumed, highPriority: highPriority)
    }

    private func exchange(
        id: String, bytes: Data, deadline: Duration, isMutation: Bool, opensStream: Bool,
        creditsWhenConsumed: Bool, highPriority: Bool
    ) async throws -> Reply {
        if let ending { throw ending.callFailure }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                pending[id] = PendingCall(
                    continuation: continuation, isMutation: isMutation, opensStream: opensStream,
                    creditsWhenConsumed: creditsWhenConsumed, deadline: deadline,
                    timer: armTimer(id: id, deadline: deadline))
                enqueue(Outbound(bytes: bytes, callID: id), highPriority: highPriority)
            }
        } onCancel: {
            Task { await self.cancelCall(id) }
        }
    }

    private func armTimer(id: String, deadline: Duration) -> Task<Void, Never> {
        Task { [sleep] in
            do { try await sleep(deadline) } catch { return }
            self.expireCall(id)
        }
    }

    private func expireCall(_ id: String) {
        guard var call = pending[id] else { return }
        if !call.dispatched, inFlightBytes >= Self.longFrameBytes {
            call.waitedBehindLongFrame = true
            call.timer = armTimer(id: id, deadline: call.deadline)
            pending[id] = call
            return
        }
        pending[id] = nil
        abandon(call, id: id, with: TransportError.timedOut)
    }

    private func cancelCall(_ id: String) {
        guard let call = pending.removeValue(forKey: id) else { return }
        call.timer.cancel()
        abandon(call, id: id, with: CancellationError())
    }

    private func removeUndispatchedCall(_ id: String, from queue: inout [Outbound], head: inout Int) {
        guard head < queue.count else { return }
        var write = head
        for read in head..<queue.count {
            if queue[read].callID != id {
                if write != read { queue[write] = queue[read] }
                write += 1
            }
        }
        if write < queue.count {
            queue.removeSubrange(write..<queue.count)
        }
        if head >= queue.count {
            queue.removeAll(keepingCapacity: true)
            head = 0
        }
    }

    private func abandon(_ call: PendingCall, id: String, with error: any Error) {
        if !call.dispatched {
            removeUndispatchedCall(id, from: &highOutbox, head: &highHead)
            removeUndispatchedCall(id, from: &normalOutbox, head: &normalHead)
        } else if call.opensStream {
            abandonedStreamOpens.insert(id)
        }
        call.continuation.resume(
            throwing: call.dispatched && call.isMutation ? TransportError.coreMutationOutcomeUnknown : error)
    }

    fileprivate func read(channel: UInt32) async throws -> Data? {
        if Task.isCancelled {
            closeStream(channel)
            throw CancellationError()
        }
        guard var state = streams[channel] else {
            if case .failed(let error) = ending { throw error }
            return nil
        }
        if state.chunksHead < state.chunks.count {
            let chunk = state.chunks[state.chunksHead]
            state.chunksHead += 1
            if state.chunksHead >= state.chunks.count {
                state.chunks.removeAll(keepingCapacity: true)
                state.chunksHead = 0
            } else if state.chunksHead >= 32 && state.chunksHead * 2 >= state.chunks.count {
                state.chunks.removeFirst(state.chunksHead)
                state.chunksHead = 0
            }
            if ending == nil, !state.serverClosed, !state.creditsWhenConsumed {
                accumulateCredit(chunk.count, channel: channel, state: &state)
            }
            streams[channel] = state
            return chunk
        }
        if let ending {
            retire(channel)
            if case .failed(let error) = ending { throw error }
            if state.creditsWhenConsumed { throw TransportError.cancelled }
            return nil
        }
        if state.serverClosed {
            retire(channel)
            return nil
        }
        guard state.waiter == nil else {
            throw TransportError.channelFailed(detail: String(localized: "A Herdr Core stream has one reader."))
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    closeStream(channel)
                    return
                }
                streams[channel]?.waiter = continuation
            }
        } onCancel: {
            Task { await self.cancelRead(channel: channel) }
        }
    }

    fileprivate func returnCredit(_ count: Int, channel: UInt32) {
        guard count > 0, ending == nil, var state = streams[channel], !state.serverClosed else { return }
        accumulateCredit(count, channel: channel, state: &state)
        streams[channel] = state
    }

    fileprivate func send(_ frame: HerdrCoreFrame) async throws {
        let bytes = try frame.encoded()
        if let ending { throw ending.callFailure }
        guard let state = streams[frame.channel], !state.serverClosed else {
            throw TransportError.channelFailed(detail: String(localized: "The Herdr Core channel is closed."))
        }
        let highPriority = frame.channel != 0 && frame.kind != .credit && frame.kind != .close
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            enqueue(Outbound(bytes: bytes, completion: continuation), highPriority: highPriority)
        }
    }

    fileprivate func closeStream(_ channel: UInt32) {
        guard !retired.contains(channel) else { return }
        let state = streams[channel]
        retire(channel)
        state?.waiter?.resume(returning: nil)
        guard ending == nil, state?.serverClosed != true else { return }
        enqueueFrame(HerdrCoreFrame(channel: channel, kind: .close))
    }

    private func cancelRead(channel: UInt32) {
        if let waiter = streams[channel]?.waiter {
            streams[channel]?.waiter = nil
            waiter.resume(throwing: CancellationError())
        }
        closeStream(channel)
    }

    private func retire(_ channel: UInt32) {
        if let state = streams.removeValue(forKey: channel) {
            state.creditFlushTask?.cancel()
        }
        retired.insert(channel)
    }

    private func accumulateCredit(_ count: Int, channel: UInt32, state: inout StreamState) {
        state.pendingCredit += count
        if creditBatchThreshold == 0
            || state.pendingCredit >= creditBatchThreshold
            || state.credit < HerdrCoreFrame.initialCredit / 2
        {
            flushCredit(channel: channel, state: &state)
        } else if state.creditFlushTask == nil {
            let delay = creditFlushDelay
            state.creditFlushTask = Task { [weak self] in
                do { try await Task.sleep(for: delay) } catch { return }
                await self?.flushPendingCredit(channel: channel)
            }
        }
    }

    private func flushCredit(channel: UInt32, state: inout StreamState) {
        state.creditFlushTask?.cancel()
        state.creditFlushTask = nil
        let amount = state.pendingCredit
        guard amount > 0 else { return }
        state.pendingCredit = 0
        state.credit += amount
        enqueueCredit(amount, channel: channel)
    }

    private func flushPendingCredit(channel: UInt32) {
        guard ending == nil, var state = streams[channel], !state.serverClosed else { return }
        state.creditFlushTask = nil
        let amount = state.pendingCredit
        guard amount > 0 else {
            streams[channel] = state
            return
        }
        state.pendingCredit = 0
        state.credit += amount
        streams[channel] = state
        enqueueCredit(amount, channel: channel)
    }

    private func enqueueCredit(_ count: Int, channel: UInt32) {
        guard let bytes = UInt32(exactly: count) else { return }
        enqueueFrame(HerdrCoreFrame.credit(channel: channel, bytes: bytes))
    }

    private func enqueueFrame(_ frame: HerdrCoreFrame) {
        guard let bytes = try? frame.encoded() else { return }
        enqueue(Outbound(bytes: bytes))
    }

    private func enqueue(_ item: Outbound, highPriority: Bool = false) {
        if let writerWaiter {
            self.writerWaiter = nil
            let batch = OutboundBatch(bytes: item.bytes, items: [item])
            begin(batch)
            writerWaiter.resume(returning: batch)
        } else if highPriority {
            highOutbox.append(item)
        } else {
            normalOutbox.append(item)
        }
    }

    private func begin(_ batch: OutboundBatch) {
        inFlight = batch.items
        inFlightBytes = batch.bytes.count
        for item in batch.items {
            guard let id = item.callID, var call = pending[id] else { continue }
            call.dispatched = true
            if call.waitedBehindLongFrame {
                call.timer.cancel()
                call.timer = armTimer(id: id, deadline: call.deadline)
            }
            pending[id] = call
        }
    }

    private func popNextOutbound() -> Outbound? {
        if highHead < highOutbox.count {
            let item = highOutbox[highHead]
            highHead += 1
            if highHead >= highOutbox.count {
                highOutbox.removeAll(keepingCapacity: true)
                highHead = 0
            } else if highHead >= 64 && highHead * 2 >= highOutbox.count {
                highOutbox.removeFirst(highHead)
                highHead = 0
            }
            return item
        }
        if normalHead < normalOutbox.count {
            let item = normalOutbox[normalHead]
            normalHead += 1
            if normalHead >= normalOutbox.count {
                normalOutbox.removeAll(keepingCapacity: true)
                normalHead = 0
            } else if normalHead >= 64 && normalHead * 2 >= normalOutbox.count {
                normalOutbox.removeFirst(normalHead)
                normalHead = 0
            }
            return item
        }
        return nil
    }

    private func peekNextOutbound() -> Outbound? {
        if highHead < highOutbox.count { return highOutbox[highHead] }
        if normalHead < normalOutbox.count { return normalOutbox[normalHead] }
        return nil
    }

    private func nextOutboundBatch() async -> OutboundBatch? {
        guard ending == nil else { return nil }
        if let first = popNextOutbound() {
            if first.callID == Self.helloID || first.bytes.count >= Self.maxWriteBatchBytes {
                let batch = OutboundBatch(bytes: first.bytes, items: [first])
                begin(batch)
                return batch
            }
            guard let second = peekNextOutbound(),
                second.callID != Self.helloID,
                first.bytes.count + second.bytes.count <= Self.maxWriteBatchBytes
            else {
                let batch = OutboundBatch(bytes: first.bytes, items: [first])
                begin(batch)
                return batch
            }
            var items = [first]
            var totalBytes = first.bytes.count
            while let next = peekNextOutbound(),
                next.callID != Self.helloID,
                totalBytes + next.bytes.count <= Self.maxWriteBatchBytes
            {
                if let popped = popNextOutbound() {
                    items.append(popped)
                    totalBytes += popped.bytes.count
                }
            }
            var combined = Data(capacity: totalBytes)
            for item in items { combined.append(item.bytes) }
            let batch = OutboundBatch(bytes: combined, items: items)
            begin(batch)
            return batch
        }
        return await withCheckedContinuation { writerWaiter = $0 }
    }

    private func writeFinished() {
        let items = inFlight
        inFlight = []
        inFlightBytes = 0
        for item in items {
            item.completion?.resume()
        }
    }

    private func runWriter() async {
        while let batch = await nextOutboundBatch() {
            do {
                try await channel.write(batch.bytes, timeout: Self.writeTimeout(forBytes: batch.bytes.count))
            } catch {
                tearDown(.failed(Self.linkFailure(error)))
                return
            }
            writeFinished()
        }
    }

    // MARK: Reader

    private func runReader() async {
        while ending == nil {
            let chunk: Data?
            do {
                chunk = try await channel.read(maximumBytes: Self.readChunkBytes, timeout: Self.readPoll)
            } catch SSHError.timedOut {
                continue
            } catch {
                tearDown(.failed(Self.linkFailure(error)))
                return
            }
            guard let chunk else {
                tearDown(.failed(TransportError.channelFailed(detail: Self.closedDetail)))
                return
            }
            ingest(chunk)
        }
    }

    private func ingest(_ chunk: Data) {
        var frames = chunk
        if var plain = plainInput {
            plain.append(chunk)
            guard let split = HerdrCoreFrameDecoder.splitHelloLine(plain) else {
                plainInput = plain
                if plain.count > Self.maximumHelloLineBytes {
                    tearDown(.failed(TransportError.malformedResponse(
                        String(localized: "Herdr Core: The hello reply is too long."))))
                }
                return
            }
            plainInput = nil
            handleReply(split.line)
            frames = split.rest
        }
        decoder.append(frames)
        do {
            while ending == nil, let frame = try decoder.next() { route(frame) }
        } catch {
            tearDown(.failed(TransportError.malformedResponse("Herdr Core: \(error)")))
        }
    }

    private func route(_ frame: HerdrCoreFrame) {
        guard frame.channel != 0 else {
            if frame.kind == .data { handleReply(frame.payload) }
            return
        }
        switch frame.kind {
        case .data: receive(frame.payload, channel: frame.channel)
        case .close: receiveClose(channel: frame.channel)
        case .credit, .resize, .focus, .facts: break
        }
    }

    private func handleReply(_ payload: Data) {
        guard let (id, envelope) = HerdrCoreWire.responseEnvelope(from: payload) else { return }
        if abandonedStreamOpens.remove(id) != nil {
            closeLateStream(envelope: envelope, id: id)
            return
        }
        guard let call = pending.removeValue(forKey: id) else { return }
        call.timer.cancel()
        do {
            let result = try HerdrCoreServerInfo.result(from: envelope, id: id)
            let streamChannel =
                call.opensStream
                ? try claimStream(from: result, creditsWhenConsumed: call.creditsWhenConsumed) : nil
            call.continuation.resume(returning: Reply(result: result, streamChannel: streamChannel))
        } catch {
            call.continuation.resume(throwing: error)
        }
    }

    private func closeLateStream(envelope: JSONValue, id: String) {
        guard let result = try? HerdrCoreWire.result(from: envelope, id: id),
            let channel = Self.channel(in: result)
        else { return }
        closeStream(channel)
    }

    private func claimStream(from result: JSONValue, creditsWhenConsumed: Bool) throws -> UInt32 {
        guard let channel = Self.channel(in: result), !retired.contains(channel) else {
            throw TransportError.malformedResponse(
                String(localized: "Herdr Core: The reply names no usable channel."))
        }
        var state = streams[channel] ?? StreamState()
        state.claimed = true
        state.creditsWhenConsumed = creditsWhenConsumed
        streams[channel] = state
        return channel
    }

    private static func channel(in result: JSONValue) -> UInt32? {
        guard let number = HerdrCoreWire.integer(result["channel"]), number > 0 else { return nil }
        return UInt32(exactly: number)
    }

    private func receive(_ payload: Data, channel: UInt32) {
        guard !retired.contains(channel), var state = streamForArrival(channel) else { return }
        if state.creditsWhenConsumed {
            lastStreamActivityBox.withLock { $0 = .now }
        }
        state.credit -= payload.count
        guard state.credit >= 0 else {
            tearDown(.failed(TransportError.malformedResponse(
                String(localized: "Herdr Core: A stream exceeded its credit."))))
            return
        }
        if let waiter = state.waiter {
            state.waiter = nil
            if !state.creditsWhenConsumed {
                accumulateCredit(payload.count, channel: channel, state: &state)
            } else if state.pendingCredit > 0, state.credit < HerdrCoreFrame.initialCredit / 2 {
                flushCredit(channel: channel, state: &state)
            }
            streams[channel] = state
            waiter.resume(returning: payload)
        } else {
            state.chunks.append(payload)
            if state.pendingCredit > 0, state.credit < HerdrCoreFrame.initialCredit / 2 {
                flushCredit(channel: channel, state: &state)
            }
            streams[channel] = state
        }
    }

    private func receiveClose(channel: UInt32) {
        guard !retired.contains(channel), var state = streamForArrival(channel) else { return }
        state.serverClosed = true
        if let waiter = state.waiter {
            retire(channel)
            waiter.resume(returning: nil)
        } else {
            streams[channel] = state
        }
    }

    /// The channel's state, new if its opening reply has not arrived yet.
    /// Nil when the core has opened more channels than it was asked for.
    private func streamForArrival(_ channel: UInt32) -> StreamState? {
        if let state = streams[channel] { return state }
        guard streams.values.count(where: { !$0.claimed }) < Self.maximumUnclaimedChannels else {
            tearDown(.failed(TransportError.malformedResponse(
                String(localized: "Herdr Core: Too many unrequested channels."))))
            return nil
        }
        return StreamState()
    }

    // MARK: Teardown

    private func tearDown(_ reason: Ending) {
        guard ending == nil else { return }
        ending = reason
        let failure = reason.callFailure
        let calls = pending.values
        pending = [:]
        abandonedStreamOpens = []
        for call in calls {
            call.timer.cancel()
            call.continuation.resume(
                throwing: call.dispatched && call.isMutation ? TransportError.coreMutationOutcomeUnknown : failure)
        }
        for item in inFlight {
            item.completion?.resume(throwing: TransportError.coreMutationOutcomeUnknown)
        }
        inFlight = []
        inFlightBytes = 0
        if highHead < highOutbox.count {
            for index in highHead..<highOutbox.count {
                highOutbox[index].completion?.resume(throwing: failure)
            }
        }
        highOutbox = []
        highHead = 0
        if normalHead < normalOutbox.count {
            for index in normalHead..<normalOutbox.count {
                normalOutbox[index].completion?.resume(throwing: failure)
            }
        }
        normalOutbox = []
        normalHead = 0
        writerWaiter?.resume(returning: nil)
        writerWaiter = nil
        for (channel, state) in streams {
            state.creditFlushTask?.cancel()
            if let waiter = state.waiter {
                retire(channel)
                if case .failed(let error) = reason {
                    waiter.resume(throwing: error)
                } else if state.creditsWhenConsumed {
                    waiter.resume(throwing: TransportError.cancelled)
                } else {
                    waiter.resume(returning: nil)
                }
            } else if !state.claimed {
                retire(channel)
            } else {
                streams[channel]?.creditFlushTask = nil
            }
        }
        readerTask?.cancel()
        writerTask?.cancel()
        closeTask = Task { [channel] in try? await channel.close(timeout: Self.closeTimeout) }
    }

    /// What a link says when its channel reached the end of its stream. A
    /// plain token, not copy: `HerdrCoreSSHTransport` matches on it, and
    /// `TransportError.displayedChannelDetail(_:)` localizes it where it is shown.
    package static let closedDetail = TransportConstants.herdrCoreLinkClosedDetail

    private static func linkFailure(_ error: any Error) -> any Error {
        if error is TransportError { return error }
        return TransportError.channelFailed(
            detail: String(localized: "The Herdr Core link failed: \(String(describing: error))"))
    }
}

/// A stream channel on a link. One task reads it. Reading returns CREDIT for
/// the bytes it hands out, never earlier, so the core stops sending to a
/// consumer that stops reading; a stream opened with `creditsWhenConsumed`
/// returns it from `consumed(_:)` instead. A cancelled read closes the channel.
package struct HerdrCoreLinkStream: HerdrCoreEventBytes {
    package let channel: UInt32
    private let link: HerdrCoreLink

    fileprivate init(channel: UInt32, link: HerdrCoreLink) {
        self.channel = channel
        self.link = link
    }

    /// The next bytes, or nil once the channel ended. Bytes that arrived before
    /// the end come first; a link failure throws after them.
    package func read() async throws -> Data? {
        try await link.read(channel: channel)
    }

    /// Sends input as DATA once it is the writer's turn. After a link failure
    /// bytes that may have left throw `.coreMutationOutcomeUnknown`.
    package func write(_ bytes: Data) async throws {
        try await link.send(HerdrCoreFrame(channel: channel, kind: .data, payload: bytes))
    }

    package func resize(columns: Int, rows: Int) async throws {
        try await link.send(try HerdrCoreFrame.resize(channel: channel, columns: columns, rows: rows))
    }

    /// Sends a viewer's focus change.
    package func focus(gained: Bool) async throws {
        try await link.send(HerdrCoreFrame.focus(channel: channel, gained: gained))
    }

    /// Sends what a viewer's own terminal looks like.
    package func facts(_ payload: Data) async throws {
        try await link.send(HerdrCoreFrame(channel: channel, kind: .facts, payload: payload))
    }

    /// The consumer took `count` bytes of a `creditsWhenConsumed` stream.
    package func consumed(_ count: Int) async {
        await link.returnCredit(count, channel: channel)
    }

    /// Sends CLOSE unless the channel already ended. Idempotent.
    package func close() async {
        await link.closeStream(channel)
    }
}
