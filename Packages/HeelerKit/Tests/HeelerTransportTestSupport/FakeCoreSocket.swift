import Foundation
import HeelerSSH

import HeelerCore
import HeelerChatCore
import HeelerTransport
import HeelerExtensionCore
#if canImport(HeelerCoreTestSupport)
import HeelerCoreTestSupport
#endif
#if canImport(HeelerChatCoreTestSupport)
import HeelerChatCoreTestSupport
#endif

/// A scripted core at the far end of the duplex SSH API channel. Tests deliver
/// bytes and read back exactly what the client wrote: first the plain `hello`
/// line, then frames. Time never passes on its own; deadlines belong to the
/// manual clock.
package actor FakeCoreSocket: HeelerSSHAPIChannel, WindowsTerminalExecChannel {
    private enum Inbound {
        case bytes(Data)
        case endOfFile
        case readTimeout
    }

    private var inbound: [Inbound] = []
    private var reader: CheckedContinuation<Data?, any Error>?
    private var changeWaiters: [CheckedContinuation<Void, Never>] = []

    private var writtenPlain = Data()
    private var sawPlainLine = false
    private var plainLine: Data?
    private var decoder = HerdrCoreFrameDecoder()
    private var requestCursor = 0

    package private(set) var writtenFrames: [HerdrCoreFrame] = []
    package private(set) var writeFailure: HerdrCoreFrameError?
    package private(set) var isClosed = false
    /// The timeout each write was given, oldest first.
    package private(set) var writeTimeouts: [Duration] = []
    private var writesHeld = false
    private var writesReachedHold = 0

    // MARK: HeelerSSHAPIChannel

    /// Yields mid-write, as a real channel does between packets, so two
    /// writers that overlap corrupt what the decoder here sees.
    package func write(_ data: Data, timeout: Duration) async throws {
        writeTimeouts.append(timeout)
        if writesHeld { writesReachedHold += 1 }
        signalChange()
        while writesHeld, !isClosed { await waitForChange() }
        guard !isClosed else { throw SSHError.cancelled }
        let middle = data.startIndex + data.count / 2
        record(data.subdata(in: data.startIndex..<middle))
        await Task.yield()
        record(data.subdata(in: middle..<data.endIndex))
    }

    package func read(maximumBytes: Int, timeout: Duration) async throws -> Data? {
        if let next = try takeInbound(maximumBytes: maximumBytes) { return next }
        guard !isClosed else { throw SSHError.cancelled }
        let chunk: Data? = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                reader = continuation
            }
        } onCancel: {
            Task { await self.failRead(SSHError.cancelled) }
        }
        guard let chunk, chunk.count > maximumBytes else { return chunk }
        inbound.insert(.bytes(chunk.subdata(in: maximumBytes..<chunk.count)), at: 0)
        return chunk.subdata(in: 0..<maximumBytes)
    }

    package func close(timeout: Duration) async throws {
        isClosed = true
        failRead(SSHError.cancelled)
        signalChange()
    }

    package func exitStatus(timeout: Duration) async throws -> Int32 { 0 }

    // MARK: The core's side

    package func deliver(_ bytes: Data) {
        push(.bytes(bytes))
    }

    package func deliver(_ frame: HerdrCoreFrame) throws {
        push(.bytes(try frame.encoded()))
    }

    package func deliverEndOfFile() {
        push(.endOfFile)
    }

    /// The real channel's read poll: `SSHError.timedOut` with nothing arrived.
    package func deliverReadTimeout() {
        push(.readTimeout)
    }

    /// While held, a write that has begun does not reach the wire.
    package func holdWrites() {
        writesHeld = true
    }

    package func releaseWrites() {
        writesHeld = false
        signalChange()
    }

    /// Returns once a write has begun and is being held.
    package func waitForHeldWrite() async {
        while writesReachedHold == 0, await changed() {}
    }

    // MARK: What the client wrote

    package func nextWrittenLine() async -> Data {
        while true {
            if let plainLine { return plainLine }
            guard await changed() else { return Data() }
        }
    }

    /// The next channel-0 request the client wrote, in order.
    package func nextRequest() async -> (id: String, method: String, params: JSONValue) {
        while true {
            let requests = writtenFrames.filter { $0.channel == 0 && $0.kind == .data }
            if requestCursor < requests.count {
                let frame = requests[requestCursor]
                requestCursor += 1
                let request = (try? JSONDecoder().decode(JSONValue.self, from: frame.payload)) ?? .null
                return (
                    request["id"]?.stringValue ?? "", request["method"]?.stringValue ?? "",
                    request["params"] ?? .null
                )
            }
            guard await changed() else { return ("", "", .null) }
        }
    }

    package func frames(channel: UInt32, kind: HerdrCoreFrameKind) -> [HerdrCoreFrame] {
        writtenFrames.filter { $0.channel == channel && $0.kind == kind }
    }

    package func creditTotal(channel: UInt32) -> Int {
        frames(channel: channel, kind: .credit).reduce(0) { total, frame in
            total + frame.payload.reversed().reduce(0) { $0 << 8 | Int($1) }
        }
    }

    package func requestCount() -> Int {
        writtenFrames.filter { $0.channel == 0 && $0.kind == .data }.count
    }

    package func waitForFrame(channel: UInt32, kind: HerdrCoreFrameKind) async -> HerdrCoreFrame {
        while true {
            if let frame = frames(channel: channel, kind: kind).first { return frame }
            guard await changed() else { return HerdrCoreFrame(channel: channel, kind: kind, payload: Data()) }
        }
    }

    /// What the client wrote on `channel` so far, each DATA frame as text.
    package func dataWritten(channel: UInt32) -> [String] {
        frames(channel: channel, kind: .data).map { String(decoding: $0.payload, as: UTF8.self) }
    }

    /// Returns once `count` DATA frames have reached the wire on `channel`.
    package func waitForData(channel: UInt32, count: Int) async {
        while frames(channel: channel, kind: .data).count < count, await changed() {}
    }

    package func waitForCredit(channel: UInt32, total: Int) async {
        while creditTotal(channel: channel) < total, await changed() {}
    }

    package func waitUntilClosed() async {
        while !isClosed, await changed() {}
    }

    // MARK: Reply builders

    package static func replyFrame(id: String, result: JSONValue) throws -> HerdrCoreFrame {
        HerdrCoreFrame(
            channel: 0, kind: .data,
            payload: try JSONEncoder().encode(JSONValue.object([
                "jsonrpc": .string("2.0"), "id": .string(id), "result": result,
            ])))
    }

    package func reply(to id: String, result: JSONValue = .object([:])) throws {
        try deliver(Self.replyFrame(id: id, result: result))
    }

    package func replyError(to id: String, kind: String) throws {
        try deliver(
            HerdrCoreFrame(
                channel: 0, kind: .data,
                payload: try JSONEncoder().encode(JSONValue.object([
                    "jsonrpc": .string("2.0"), "id": .string(id),
                    "error": .object([
                        "code": .number(-32000), "message": .string(kind),
                        "data": .object(["kind": .string(kind), "hint": .string("")]),
                    ]),
                ]))))
    }

    // MARK: Internals

    private func record(_ bytes: Data) {
        if sawPlainLine {
            decoder.append(bytes)
        } else {
            writtenPlain.append(bytes)
            if let split = HerdrCoreFrameDecoder.splitHelloLine(writtenPlain) {
                sawPlainLine = true
                plainLine = split.line
                decoder.append(split.rest)
            }
        }
        do {
            while let frame = try decoder.next() { writtenFrames.append(frame) }
        } catch {
            writeFailure = error as? HerdrCoreFrameError
        }
        signalChange()
    }

    private func push(_ item: Inbound) {
        guard let reader else {
            inbound.append(item)
            return
        }
        self.reader = nil
        switch item {
        case .bytes(let bytes): reader.resume(returning: bytes)
        case .endOfFile: reader.resume(returning: nil)
        case .readTimeout: reader.resume(throwing: SSHError.timedOut)
        }
    }

    /// The outer nil means nothing is queued; the inner nil means end of file.
    private func takeInbound(maximumBytes: Int) throws -> Data?? {
        guard !inbound.isEmpty else { return nil }
        switch inbound.removeFirst() {
        case .endOfFile:
            return .some(nil)
        case .readTimeout:
            throw SSHError.timedOut
        case .bytes(let bytes):
            guard bytes.count > maximumBytes else { return bytes }
            inbound.insert(.bytes(bytes.subdata(in: maximumBytes..<bytes.count)), at: 0)
            return bytes.subdata(in: 0..<maximumBytes)
        }
    }

    private func failRead(_ error: any Error) {
        guard let reader else { return }
        self.reader = nil
        reader.resume(throwing: error)
    }

    private func waitForChange() async {
        await withCheckedContinuation { changeWaiters.append($0) }
    }

    private func changed() async -> Bool {
        await withTaskCancellationHandler {
            await waitForChange()
        } onCancel: {
            Task { await self.signalChange() }
        }
        return !Task.isCancelled
    }

    private func signalChange() {
        let waiters = changeWaiters
        changeWaiters = []
        for waiter in waiters { waiter.resume() }
    }
    package init() {}
}
