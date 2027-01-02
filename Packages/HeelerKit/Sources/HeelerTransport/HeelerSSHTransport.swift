import Foundation
import Synchronization
import HeelerSSH
import HeelerExtensionCore
import HeelerCore
import HeelerChatCore

private struct HeelerSSHSessionListResponse: Decodable {
    package let sessions: [HerdrSession]
}

package enum HeelerSSHAttachPumpError: Error, Sendable {
    /// The underlying failure, left unmapped so the Attach reader can apply
    /// the Transport's own classification.
    case input(any Error)
    case output(any Error)
    /// Remote process exited nonzero. Distinct from a channel I/O failure so
    /// Attach can map a bare-`herdr` exit 127 onto the PATH problem (#206).
    /// `output` is the line the command last printed outside the alternate
    /// screen (#431).
    case remoteExit(Int32, output: String?)
}

/// The live PTY operations used by the Attach pumps. `SSHPTYChannel` is the
/// production implementation; tests replace it at this boundary.
package protocol HeelerSSHAttachChannel: Sendable {
    func write(_ data: Data, timeout: Duration) async throws
    func read(maximumBytes: Int, timeout: Duration) async throws -> Data?
    func resize(columns: Int, rows: Int, timeout: Duration) async throws
    func exitStatus(timeout: Duration) async throws -> Int32
    func close(timeout: Duration) async throws
}

extension SSHPTYChannel: HeelerSSHAttachChannel {}

package protocol HeelerSSHAPIChannel: Sendable {
    nonisolated var httpHost: String { get }
    func write(_ data: Data, timeout: Duration) async throws
    func read(maximumBytes: Int, timeout: Duration) async throws -> Data?
    func close(timeout: Duration) async throws
}

extension HeelerSSHAPIChannel {
    package nonisolated var httpHost: String { "localhost" }
}

extension SSHStreamLocalChannel: HeelerSSHAPIChannel {}
extension SSHExecChannel: HeelerSSHAPIChannel {}
extension BootstrappedExecChannel: HeelerSSHAPIChannel {}

private final class HeelerSSHAttachPumpCancellation: Sendable {
    private let flushWithheld = Mutex(false)

    package func requestDiagnosticFlush() {
        flushWithheld.withLock { $0 = true }
    }

    package var shouldFlushDiagnostic: Bool {
        flushWithheld.withLock { $0 }
    }
}

/// A tap found the session-file channel being opened by a caller that does
/// not ask the Host again (`acquireSessionFileClient(forUser:)`).
private struct SessionFileClientOpenInOtherHands: Error {}

private final class AcquiredSessionFileClientID: Sendable {
    private let storage = Mutex<UInt64?>(nil)

    package func record(_ id: UInt64) {
        storage.withLock { $0 = id }
    }

    package var id: UInt64? {
        storage.withLock { $0 }
    }
}

private enum HeelerSSHNotificationFileError: Error, Sendable {
    case permissionVerificationFailed
}

#if DEBUG
package struct HeelerSSHNotificationFileStateForTesting: Sendable, Equatable {
    package let activeClientCount: Int
    package let temporaryPaths: [String]
    package let ordinarySessionCount: Int
    package let connectionChannelCount: Int
    package let writeIsDelayed: Bool
}

/// Internal staging milestones for deterministic test barriers. Not user-visible
/// progress — `AttachmentStageProgress` keeps its numeric meaning unchanged.
package enum AttachmentStagingPhaseForTesting: Sendable, Hashable {
    /// Remote staging parent directory exists; payload transfer has not begun.
    case remoteParentReady
    /// About to enter the SFTP payload write loop.
    case payloadWriteReady
}
#endif

private actor HeelerSSHNotificationFileCompletion {
    private var finished = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    package func wait() async {
        guard !finished else { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    package func finish() {
        guard !finished else { return }
        finished = true
        let pendingWaiters = waiters
        waiters.removeAll(keepingCapacity: false)
        for waiter in pendingWaiters { waiter.resume() }
    }
}

/// Linearizes explicit Attach shutdown with terminal output delivery.
///
/// `AsyncThrowingStream.Continuation.finish()` preserves buffered elements,
/// so a finished stream alone cannot guarantee that `end()` makes later
/// iterator reads return nil. This gate owns the buffer so explicit end can
/// discard it, while clean remote exit still drains every accepted byte.
///
/// The stream has exactly one consumer task. The first task to read claims
/// the stream; reads from another task are refused with
/// `TransportError.terminalChannelAlreadyOpen` and leave the claimant running,
/// whether output is parked or buffered; see `next()`.
package final class HeelerSSHAttachOutputGate: Sendable {
    /// Maximum bytes combined into one coalesced chunk returned by `next()`.
    private static let coalesceByteCap = 64 * 1024
    /// Producer pauses reading from SSH once buffered bytes reach this ceiling
    /// and resumes once the consumer drains below `lowWaterBytes`.
    private static let highWaterBytes = 256 * 1024
    private static let lowWaterBytes = 128 * 1024

    private enum Completion {
        case finished
        case failed(any Error)
    }

    private struct State: ~Copyable {
        package var buffered: [Data] = []
        package var bufferedIndex = 0
        package var bufferedBytes = 0
        package var waiter: CheckedContinuation<Data?, any Error>?
        package var producerWaiter: CheckedContinuation<Void, Never>?
        package var completion: Completion?
        package var isExplicitlyEnding = false
        package var isConsumerCancelled = false
        package var consumer: TaskIdentity?
    }

    /// A stable scalar derived from the task performing a read. The unfolding
    /// stream does not expose iterator identity, and `UnsafeCurrentTask` is
    /// explicitly non-Sendable, so the gate retains only its hash value.
    private struct TaskIdentity: Equatable {
        private let value: Int

        package static var current: TaskIdentity {
            withUnsafeCurrentTask { task in
                TaskIdentity(value: task?.hashValue ?? 0)
            }
        }
    }

    private let state = Mutex(State())

    #if DEBUG
        /// Whether a consumer is parked waiting for the next chunk. Lets
        /// tests enter the double-consumer window deterministically instead
        /// of guessing at it with a sleep.
        package var hasParkedConsumerForTesting: Bool {
            state.withLock { $0.waiter != nil }
        }
    #endif

    package static func makeStream() -> (
        output: AsyncThrowingStream<Data, any Error>,
        gate: HeelerSSHAttachOutputGate
    ) {
        let gate = HeelerSSHAttachOutputGate()
        return (gate.makeOutput(), gate)
    }

    /// One stream view over this gate. The gate owns all buffering and the
    /// consumer claim, so views are stateless and interchangeable for the
    /// claimant — but they are not shareable across readers: an unfolding
    /// stream instance keeps one produce storage for all its iterators, and
    /// the standard library clears it from a cancellation handler that runs
    /// before `next()` is ever invoked when the reading task is already
    /// cancelled. Hand each potential reader its own view (#164).
    package func makeOutput() -> AsyncThrowingStream<Data, any Error> {
        AsyncThrowingStream { try await self.next() }
    }

    package func beginExplicitEnd() {
        state.withLock { state in
            guard !state.isExplicitlyEnding else { return }
            state.isExplicitlyEnding = true
            state.buffered.removeAll(keepingCapacity: false)
            state.bufferedIndex = 0
            state.bufferedBytes = 0
            state.waiter?.resume(returning: nil)
            state.waiter = nil
            state.producerWaiter?.resume()
            state.producerWaiter = nil
        }
    }

    package func yield(_ bytes: Data) {
        state.withLock { state in
            guard
                !state.isExplicitlyEnding,
                !state.isConsumerCancelled,
                state.completion == nil
            else { return }
            if let waiting = state.waiter {
                state.waiter = nil
                waiting.resume(returning: bytes)
            } else {
                state.buffered.append(bytes)
                state.bufferedBytes += bytes.count
            }
        }
    }

    /// Suspends the PTY reader when buffered output exceeds `highWaterBytes`,
    /// letting the SSH channel window apply backpressure to the Host until the
    /// consumer drains below `lowWaterBytes`.
    package func waitForBufferRoom() async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let shouldSuspend = state.withLock { state -> Bool in
                    guard
                        !Task.isCancelled,
                        !state.isExplicitlyEnding,
                        !state.isConsumerCancelled,
                        state.completion == nil,
                        state.bufferedBytes >= Self.highWaterBytes
                    else { return false }
                    state.producerWaiter?.resume()
                    state.producerWaiter = continuation
                    return true
                }
                if !shouldSuspend {
                    continuation.resume()
                }
            }
        } onCancel: {
            state.withLock { state in
                state.producerWaiter?.resume()
                state.producerWaiter = nil
            }
        }
    }

    package func finish(throwing failure: (any Error)? = nil) {
        state.withLock { state in
            guard state.completion == nil else { return }
            state.completion = failure.map(Completion.failed) ?? .finished
            state.producerWaiter?.resume()
            state.producerWaiter = nil
            guard
                state.bufferedIndex == state.buffered.count,
                let waiter = state.waiter
            else { return }
            state.waiter = nil
            if let failure {
                waiter.resume(throwing: failure)
            } else {
                waiter.resume(returning: nil)
            }
        }
    }

    private func next() async throws -> Data? {
        let reader = TaskIdentity.current
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                state.withLock { state in
                    // A parked waiter only identifies overlapping reads. A
                    // buffered read completes synchronously, so the claim
                    // must persist across calls and be checked before every
                    // branch. The first task to read owns the stream (#153).
                    guard state.consumer == nil || state.consumer == reader else {
                        continuation.resume(
                            throwing: TransportError.terminalChannelAlreadyOpen)
                        return
                    }
                    state.consumer = reader
                    if state.isExplicitlyEnding || state.isConsumerCancelled {
                        continuation.resume(returning: nil)
                        return
                    }
                    if state.bufferedIndex < state.buffered.count {
                        let first = state.buffered[state.bufferedIndex]
                        state.bufferedIndex += 1
                        state.bufferedBytes -= first.count
                        let bytes: Data
                        if state.bufferedIndex < state.buffered.count, first.count < Self.coalesceByteCap {
                            var combined = Data()
                            var planned = first.count
                            var endIndex = state.bufferedIndex
                            while endIndex < state.buffered.count,
                                planned + state.buffered[endIndex].count <= Self.coalesceByteCap
                            {
                                planned += state.buffered[endIndex].count
                                endIndex += 1
                            }
                            if endIndex > state.bufferedIndex {
                                combined.reserveCapacity(planned)
                                combined.append(first)
                                for idx in state.bufferedIndex..<endIndex {
                                    let chunk = state.buffered[idx]
                                    combined.append(chunk)
                                    state.bufferedBytes -= chunk.count
                                }
                                state.bufferedIndex = endIndex
                                bytes = combined
                            } else {
                                bytes = first
                            }
                        } else {
                            bytes = first
                        }
                        if state.bufferedIndex == state.buffered.count {
                            state.buffered.removeAll(keepingCapacity: true)
                            state.bufferedIndex = 0
                            state.bufferedBytes = 0
                        } else if state.bufferedIndex >= 64, state.bufferedIndex * 2 >= state.buffered.count {
                            state.buffered.removeFirst(state.bufferedIndex)
                            state.bufferedIndex = 0
                        }
                        if state.bufferedBytes <= Self.lowWaterBytes, let producer = state.producerWaiter {
                            state.producerWaiter = nil
                            producer.resume()
                        }
                        continuation.resume(returning: bytes)
                        return
                    }
                    if let completion = state.completion {
                        switch completion {
                        case .finished:
                            continuation.resume(returning: nil)
                        case .failed(let failure):
                            continuation.resume(throwing: failure)
                        }
                        return
                    }
                    // Throwing at the extra consumer is load-bearing: an
                    // unfolding stream shares storage across iterators, and
                    // returning nil here would end the legitimate consumer's
                    // stream too (#137).
                    state.waiter = continuation
                }
            }
        } onCancel: {
            cancelConsumer(reader)
        }
    }

    private func cancelConsumer(_ reader: TaskIdentity) {
        state.withLock { state in
            guard state.consumer == nil || state.consumer == reader else { return }
            guard !state.isConsumerCancelled else { return }
            state.isConsumerCancelled = true
            state.buffered.removeAll(keepingCapacity: false)
            state.bufferedIndex = 0
            state.bufferedBytes = 0
            state.waiter?.resume(returning: nil)
            state.waiter = nil
            state.producerWaiter?.resume()
            state.producerWaiter = nil
        }
    }
    package init() {}
}

/// The libssh2-backed app Transport. Unix API traffic uses direct-streamlocal
/// and terminals use PTY exec. Native Windows uses official API and terminal
/// controller exec streams with a shared session-channel budget (ADR 0018).
package actor HeelerSSHTransport: Transport {
    /// Lowest herdr protocol this build can drive. Below it, methods this app
    /// calls may genuinely be absent, so the Host is refused.
    package static let minimumProtocolVersion = 17
    /// Highest protocol the committed schema snapshot
    /// (`scripts/herdr-schema.json`) was generated against. A Host above this
    /// is accepted and fully usable; it is merely newer than this build knows.
    ///
    /// The version check is a floor rather than an equality on purpose. herdr
    /// states no stability guarantee, and CLAUDE.md's contract is to parse
    /// leniently and *surface* mismatches — surfacing and refusing are not the
    /// same thing. Equality turned protocol 19, which is additively compatible
    /// with 17 in every one of its 164 shared definitions, into an unusable
    /// Host (#140); bumping the constant would have rebuilt the same outage at
    /// protocol 20.
    package static let generatedProtocolVersion = 22
    package static let maximumResponseBytes = 1_048_576

    private let connection: SSHConnection
    package nonisolated let routeID: UUID?
    private let socketLocation: HerdrSocketLocation
    private let requestTimeout: Duration
    private let gitExecTimeout: Duration
    private let chatQueryTimeout: Duration
    private let pluginInstallTimeout: Duration
    /// One OpenCode query at a time (ADR 0025). A query past its deadline
    /// keeps the lane until its exec drains, so polls never stack execs.
    private let chatQueryLane = GitExecGate()
    private lazy var openCodeWindowsReader = OpenCodeWindowsReader(
        idleTimeout: HeelerSSHTransport.sessionFileClientIdleTimeout
    ) { [weak self] in
        guard let self else { throw TransportError.cancelled }
        return try await self.openSessionExec(
            command: PowerShellCommand.runningStandardInput,
            input: PowerShellCommand.standardInput(OpenCodeProbe.windowsReader), priority: .interactive,
            interactive: true)
    }
    private let wakeCommand: String
    private let sessionListCommand: String
    private let agentDiscoveryCommand: String
    private let attachCommand: String
    private let terminalAttachCommand: String
    private let homeCommand: String
    private let stageDirectoryCommand: String
    private let pluginListCommand: String
    private let notificationConfigDirCommand: String
    /// The Host's herdr endpoint launcher (ADR 0023); nil runs the `herdr` on
    /// the SSH PATH.
    private let herdrLauncher: HerdrLauncher?
    /// A herdr-core or Rex Host's connection, whose Chat also reads on native
    /// Windows.
    private let readsChatFilesOnWindows: Bool
    /// A Rex Host's connection, whose attachments reach a native Windows Host
    /// over SFTP alone (ADR 0056).
    private let servesRexHost: Bool
    package nonisolated let channelAdmission: SSHChannelAdmission
    private let environment = SharedAsyncOperation<RemoteHostEnvironment>(cachesSuccess: true)
    private let windowsBridgeCheck = SharedAsyncOperation<Void>(cachesSuccess: true)
    private var detectedWindows = false
    private let notificationConfigDirectory = SharedAsyncOperation<String>(cachesSuccess: true)
    private let cachedHostHelperLayout = SharedAsyncOperation<HostHelperLayout>(cachesSuccess: true)
    private var usageLimitsOnlySupported: Bool?
    private var transcriptSkimUnavailable = false
    private var seededEnvironment: RemoteHostEnvironment?
    private var unreadRememberedHome: String?
    /// What earlier connections to this Host read from it (nil for fixtures
    /// that build a Transport from a bare connection).
    private let rememberedFacts: RememberedHostFacts?
    private var heelerPluginFetchTask: Task<HeelerPluginInstallation?, any Error>?
    private var heelerPluginCacheGeneration: UInt64 = 0
    private var hostHelperProbeTask: (nonce: String, task: Task<GitExecResult, any Error>)?
    private var hostHelperProbeCacheGeneration: UInt64 = 0
    private let wake = SharedAsyncOperation<Void>(cachesSuccess: false)
    private var connected = true
    private var closed = false

    private enum EventsChannelState: Equatable {
        case idle
        case opening
        case streaming(readerID: UInt64)
    }

    private var eventsChannelState: EventsChannelState = .idle
    private var nextEventsReaderID: UInt64 = 0
    private var endedEventsReaders: Set<UInt64> = []

    private enum TerminalChannelState: Equatable {
        case opening
        case streaming(readerID: UInt64)
    }

    private var terminalChannelStates: [TerminalAttachTarget: TerminalChannelState] = [:]
    private var nextTerminalReaderID: UInt64 = 0
    private struct AdmittedStagingSFTPClient {
        package let client: SSHSFTPClient
        package let lease: SSHChannelAdmissionLease
    }

    private var imageStageClients: [UUID: AdmittedStagingSFTPClient] = [:]
    private var notificationFileClients: [UUID: SSHSFTPClient] = [:]
    private var pooledNotificationFileOperations: Set<UUID> = []
    private var sessionFilePool = SessionFileClientPool<SSHSFTPClient>()
    private var sessionFileClientOpening: Task<Void, any Error>?
    /// Whether `sessionFileClientOpening` is a tap's open, which asks the Host again.
    private var sessionFileClientOpeningIsForUser = false
    private var sessionFileClientIdleRelease: Task<Void, Never>?
    private var sessionFileReopenFailureCount = 0
    private var sessionFileReopenNotBefore: ContinuousClock.Instant?
    private var sessionFileDrainWaiters: [UUID: CheckedContinuation<Void, any Error>] = [:]
    private let processReadCache = HostProcessReadCache()
    package static let sessionFileClientIdleTimeout: Duration = .seconds(30)
    private static let sessionFileOpenReclamationTimeout: Duration = .seconds(30)
    private static let streamLocalSettleMargin: Duration = .seconds(4)
    /// The Host's refusal of the SFTP subsystem, which every SFTP open here
    /// honors and records (`openSFTP`).
    private let sftpRefusal: HostSFTPRefusal
    private var notificationTemporaryPaths: [UUID: String] = [:]
    /// Cached verified `0700` staging parent directory on this connection,
    /// avoiding repeated `mktemp` exec + `chmod` round trips across uploads
    /// when `stageDirectoryCommand` uses the default command.
    private var cachedStageParentDirectory: String?
    /// A native Windows Rex Host's staging folder on this connection, in the
    /// form SFTP opens, made over SFTP by the first upload (`stageOnWindows`).
    private var cachedWindowsStageParentDirectory: String?
    /// Reusable dedicated SFTP client for attachment staging (separate from
    /// Chat's `sessionFileClient`), holding its `.ordinarySession` admission
    /// lease until retired after an idle grace window or on error/close so
    /// back-to-back uploads skip SFTP open/close RTTs within the channel budget.
    private var idleStagingSFTPClient: AdmittedStagingSFTPClient?
    private var idleStagingSFTPTask: Task<Void, Never>?
#if DEBUG
    private var stagingPhaseHoldsForTesting:
        [AttachmentStagingPhaseForTesting: @Sendable () async -> Void] = [:]
#endif

    /// How long a race gives the direct routes before it also starts the
    /// routes through an Overlay Network or a Jump Host (ADR 0022).
    package static let routeRaceStagger: Duration = .milliseconds(400)
    private static let preferredRouteDirectHeadStart: Duration = .milliseconds(80)
    private static let sftpStreamReadChunkBytes = 2 * 1_024 * 1_024
    private static let streamReadSafetyTimeout: Duration = .seconds(120)

    private final class DirectRouteHeadStartGate: Sendable {
        private struct State {
            var remainingDirectRoutes: Int
            var waiter: CheckedContinuation<Void, any Error>?
            var isOpened: Bool
            var isCancelled = false
        }

        private let state: Mutex<State>

        init(directCount: Int) {
            self.state = Mutex(State(
                remainingDirectRoutes: directCount,
                waiter: nil,
                isOpened: directCount <= 0))
        }

        func noteDirectFailure() {
            let waiter = state.withLock { state -> CheckedContinuation<Void, any Error>? in
                guard !state.isOpened, !state.isCancelled else { return nil }
                state.remainingDirectRoutes -= 1
                guard state.remainingDirectRoutes <= 0 else { return nil }
                state.isOpened = true
                let current = state.waiter
                state.waiter = nil
                return current
            }
            waiter?.resume()
        }

        func wait(for duration: Duration) async throws {
            try Task.checkCancellation()
            let timer = Task {
                do {
                    try await Task.sleep(for: duration)
                } catch {
                    return
                }
                self.openOnTimeout()
            }
            defer { timer.cancel() }
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation {
                    (continuation: CheckedContinuation<Void, any Error>) in
                    let action = state.withLock { state -> Int in
                        if Task.isCancelled || state.isCancelled {
                            state.isCancelled = true
                            return -1
                        }
                        if state.isOpened {
                            return 1
                        }
                        state.waiter = continuation
                        return 0
                    }
                    if action == 1 {
                        continuation.resume()
                    } else if action == -1 {
                        continuation.resume(throwing: CancellationError())
                    }
                }
            } onCancel: {
                timer.cancel()
                let waiter = state.withLock { state -> CheckedContinuation<Void, any Error>? in
                    state.isCancelled = true
                    let current = state.waiter
                    state.waiter = nil
                    return current
                }
                waiter?.resume(throwing: CancellationError())
            }
        }

        private func openOnTimeout() {
            let waiter = state.withLock { state -> CheckedContinuation<Void, any Error>? in
                guard !state.isOpened, !state.isCancelled else { return nil }
                state.isOpened = true
                let current = state.waiter
                state.waiter = nil
                return current
            }
            waiter?.resume()
        }
    }

    private final class LocalFileChunkReader: Sendable {
        private struct State {
            var handle: FileHandle?
            var bytesRead: Int64 = 0
        }

        private let expectedByteCount: Int64
        private let chunkSize: Int
        private let state: Mutex<State>

        init(url: URL, expectedByteCount: Int64, chunkSize: Int) throws {
            let handle: FileHandle
            do {
                handle = try FileHandle(forReadingFrom: url)
            } catch {
                throw AttachmentStagingError.localReadFailed
            }
            let size: UInt64
            do {
                size = try handle.seekToEnd()
                try handle.seek(toFileOffset: 0)
            } catch {
                try? handle.close()
                throw AttachmentStagingError.localReadFailed
            }
            guard Int64(size) == expectedByteCount else {
                try? handle.close()
                throw AttachmentStagingError.byteCountMismatch
            }
            self.expectedByteCount = expectedByteCount
            self.chunkSize = chunkSize
            self.state = Mutex(State(handle: handle))
        }

        func close() {
            state.withLock { state in
                if let handle = state.handle {
                    state.handle = nil
                    try? handle.close()
                }
            }
        }

        deinit {
            close()
        }

        func readNextChunk() throws -> Data? {
            try Task.checkCancellation()
            let chunk = try state.withLock { state -> Data? in
                guard let handle = state.handle else {
                    throw AttachmentStagingError.transferFailed
                }
                let remaining = expectedByteCount - state.bytesRead
                if remaining <= 0 {
                    let extra: Data?
                    do {
                        extra = try handle.read(upToCount: 1)
                    } catch {
                        throw AttachmentStagingError.transferFailed
                    }
                    if let extra, !extra.isEmpty {
                        throw AttachmentStagingError.byteCountMismatch
                    }
                    return nil
                }
                let requested = min(chunkSize, Int(min(remaining, Int64(Int.max))))
                let data: Data?
                do {
                    data = try handle.read(upToCount: requested)
                } catch {
                    throw AttachmentStagingError.transferFailed
                }
                guard let data, !data.isEmpty else {
                    throw AttachmentStagingError.byteCountMismatch
                }
                state.bytesRead += Int64(data.count)
                return data
            }
            try Task.checkCancellation()
            return chunk
        }
    }

    private nonisolated static func runOffActorCancellable<T: Sendable>(
        _ operation: @escaping @Sendable () throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        let task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let value = try operation()
            try Task.checkCancellation()
            return value
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    package static func connect(settings: SSHTransportSettings) async throws -> HeelerSSHTransport {
        if let endpoint = settings.rexEndpoint { return try await RexEndpointTransport.connectSSH(settings: endpoint) }
        guard let lease = settings.routeLease, settings.routes.count > 1 else {
            return try await dial(settings, following: nil, preferredRoute: nil).connection
        }
        let preferredRoute = await lease.leases.lastWinningRoute(for: lease.host)
        return try await lease.leases.connect(
            to: lease.host,
            dial: { leased in
                try await dial(
                    settings,
                    following: leased,
                    preferredRoute: preferredRoute,
                    routeLease: lease)
            },
            isAlive: { await $0.isConnected },
            close: { try? await $0.close() })
    }

    private static func dial(
        _ settings: SSHTransportSettings,
        following leased: Int?,
        preferredRoute: Int?,
        routeLease: HostRouteLease? = nil
    ) async throws -> (connection: HeelerSSHTransport, route: Int) {
        let gate = HostKeyVerificationGate()
        let connection: SSHConnection
        let index: Int
        if settings.routes.count == 1, let route = settings.routes.first {
            connection = try await reach(route, settings: settings, gate: gate)
            index = 0
        } else if let leased, settings.routes.indices.contains(leased) {
            if let routeLease,
                let stashed = await routeLease.leases.takeVerifiedConnection(
                    as: SSHConnection.self, for: routeLease.host, route: leased)
            {
                if await stashed.isConnected {
                    connection = stashed
                } else {
                    Task { try? await stashed.close(timeout: .seconds(2)) }
                    connection = try await follow(leased, settings: settings, gate: gate)
                }
            } else {
                connection = try await follow(leased, settings: settings, gate: gate)
            }
            index = leased
        } else {
            let won = try await race(
                settings: settings,
                preferredRoute: preferredRoute,
                gate: gate)
            connection = won.connection
            index = won.index
            if let routeLease {
                await routeLease.leases.publishDiscoveredRoute(index, for: routeLease.host)
            }
        }
        do {
            try await traced("ssh.login", failed: "ssh.login.failed", "hop=target") {
                try await authenticate(
                    connection,
                    username: settings.username,
                    credentials: settings.credentials,
                    endpoint: SecondFactorEndpoint(
                        username: settings.username, host: settings.routes[index].host,
                        port: settings.routes[index].port),
                    answerKeyboardInteractive: settings.hostKeyPolicy.answerKeyboardInteractive,
                    keyboardInteractiveDidFinish: settings.hostKeyPolicy.keyboardInteractiveDidFinish,
                    timeout: settings.connectTimeout ?? settings.requestTimeout)
            }
        } catch {
            try? await connection.close(timeout: .seconds(2))
            throw mapConnect(error)
        }
        let transport = HeelerSSHTransport(
            connection: connection, settings: settings, routeID: settings.routes[index].id)
        return (transport, index)
    }

    /// The one route the Host's connections hold, as far as a verified host
    /// key. Its failure is reported the way a race reports it, so a changed
    /// key at an address that may name another machine stays excused and the
    /// failure keeps the route's name.
    private static func follow(
        _ index: Int, settings: SSHTransportSettings, gate: HostKeyVerificationGate
    ) async throws -> SSHConnection {
        let route = settings.routes[index]
        do {
            return try await reach(route, settings: settings, gate: gate)
        } catch {
            let mapped = mapConnect(error)
            if Task.isCancelled { throw TransportError.cancelled }
            if case .cancelled = mapped { throw mapped }
            throw TransportError.noRouteReached([
                RouteFailure(
                    route: route.label, mayNameAnotherMachine: route.mayNameAnotherMachine,
                    error: mapped, routeID: route.id)
            ])
        }
    }

    /// How long a probe of faster routes waits on each of them (ADR 0058).
    package static let routeProbeTimeout: Duration = .seconds(5)

    /// Which of `candidates`, indices into the settings' routes, presents the
    /// Host's trusted key first; nil when none does. Nothing authenticates
    /// and no connection is kept: it only says the route would carry a dial
    /// now. An address another machine answers at fails its key and is not
    /// reachable.
    package static func reachableRoute(
        among candidates: [Int], settings: SSHTransportSettings
    ) async -> Int? {
        let candidates = candidates.filter(settings.routes.indices.contains)
        guard !candidates.isEmpty else { return nil }
        var probe = settings
        probe.hostKeyPolicy.answerKeyboardInteractive = nil
        probe.hostKeyPolicy.keyboardInteractiveDidFinish = nil
        probe.requestTimeout = min(settings.requestTimeout, routeProbeTimeout)
        probe.connectTimeout = settings.connectTimeout.map { min($0, routeProbeTimeout) }
        let gate = HostKeyVerificationGate()
        let won = try? await RouteRace.first(
            count: candidates.count,
            isDeferred: { _ in false },
            stagger: .zero,
            attempt: { [probe] index in
                try await reach(probe.routes[candidates[index]], settings: probe, gate: gate)
            },
            discard: { connection in
                try? await connection.close(timeout: .seconds(2))
            })
        guard let won else { return nil }
        let route = candidates[won.index]
        if let lease = settings.routeLease {
            await lease.leases.stashVerifiedConnection(won.value, route: route, for: lease.host) { connection in
                try? await connection.close(timeout: .seconds(2))
            }
        } else {
            Task { try? await won.value.close(timeout: .seconds(2)) }
        }
        return route
    }

    private static func race(
        settings: SSHTransportSettings,
        preferredRoute: Int?,
        gate: HostKeyVerificationGate
    ) async throws -> (index: Int, connection: SSHConnection) {
        let routes = settings.routes
        let directCount = routes.reduce(0) { $0 + ($1.isDirect ? 1 : 0) }
        let hasDirectRoute = directCount > 0
        let validPreferredRoute: Int? = if let preferredRoute, routes.indices.contains(preferredRoute) {
            preferredRoute
        } else {
            nil
        }
        let preferredNeedsHeadStart =
            hasDirectRoute
            && validPreferredRoute.map { !routes[$0].isDirect } == true
        let headStartGate = preferredNeedsHeadStart
            ? DirectRouteHeadStartGate(directCount: directCount)
            : nil
        do {
            let won = try await RouteRace.first(
                count: routes.count,
                isDeferred: { index in
                    hasDirectRoute && !routes[index].isDirect && index != validPreferredRoute
                },
                stagger: routeRaceStagger,
                attempt: { index in
                    if preferredNeedsHeadStart, index == validPreferredRoute, let headStartGate {
                        try await headStartGate.wait(for: preferredRouteDirectHeadStart)
                    }
                    do {
                        return try await reach(routes[index], settings: settings, gate: gate)
                    } catch {
                        if let headStartGate, routes[index].isDirect {
                            headStartGate.noteDirectFailure()
                        }
                        throw error
                    }
                },
                discard: { connection in
                    try? await connection.close(timeout: .seconds(2))
                })
            return (won.index, won.value)
        } catch let failure as RouteRace.Failure {
            throw TransportError.noRouteReached(
                zip(routes, failure.failures).map { route, error in
                    RouteFailure(
                        route: route.label, mayNameAnotherMachine: route.mayNameAnotherMachine,
                        error: mapConnect(error), routeID: route.id)
                })
        } catch {
            throw TransportError.cancelled
        }
    }

    /// One route as far as the Host's verified key: an unauthenticated
    /// connection to the Host, or a mapped `TransportError`.
    private static func reach(
        _ route: SSHRoute, settings: SSHTransportSettings, gate: HostKeyVerificationGate
    ) async throws -> SSHConnection {
        let targetEndpoint = try endpoint(host: route.host, port: route.port)
        let verifier = HeelerSSHHostKeyVerifier(
            host: route.host,
            port: route.port,
            trust: settings.hostKeyTrust,
            policy: settings.hostKeyPolicy)
        let dialTimeout = settings.connectTimeout ?? settings.requestTimeout
        guard let jump = route.jump else {
            let connection: SSHConnection
            do {
                connection = try await openConnection(
                    to: targetEndpoint,
                    timeout: dialTimeout,
                    overlay: route.overlay)
            } catch {
                // Every other hop maps before it throws; the direct hop must
                // too, or a raw SSHError escapes the TransportError taxonomy
                // the app and preflight classify against.
                throw mapConnect(error)
            }
            do {
                try await gate.withLock { try await verifier.verify(connection.hostKey) }
                return connection
            } catch {
                try? await connection.close(timeout: .seconds(2))
                throw mapConnect(error)
            }
        }

        let jumpEndpoint = try endpoint(host: jump.host, port: jump.port)
        let jumpAddress = jump.port == 22 ? jump.host : "\(jump.host):\(jump.port)"
        var jumpPolicy = settings.hostKeyPolicy
        if let answer = settings.hostKeyPolicy.answerKeyboardInteractive {
            jumpPolicy.answerKeyboardInteractive = { challenge in
                await answer(
                    KeyboardInteractiveChallenge(
                        name: challenge.name,
                        instruction: challenge.instruction,
                        prompts: challenge.prompts,
                        jumpHost: jumpAddress,
                        endpoint: challenge.endpoint))
            }
        }
        let jumpConnection: SSHConnection
        do {
            jumpConnection = try await connectDirect(
                endpoint: jumpEndpoint,
                username: jump.username,
                credentials: jump.credentials,
                policy: jumpPolicy,
                gate: gate,
                timeout: dialTimeout,
                overlay: route.overlay)
        } catch {
            let mapped = mapConnect(error)
            // The overlay sits in front of the Jump Host: blaming the Jump
            // Host for it would send the user to the wrong machine.
            if case .overlayFailed = mapped { throw mapped }
            throw TransportError.jumpHostFailed(mapped)
        }

        let targetConnection: SSHConnection
        do {
            targetConnection = try await traced("ssh.handshake", failed: "ssh.handshake.failed", "hop=forwarded overlay=false") {
                try await jumpConnection.connectThrough(
                    to: targetEndpoint,
                    timeout: dialTimeout)
            }
        } catch {
            try? await jumpConnection.close(timeout: .seconds(2))
            switch error {
            case SSHError.forwardingDenied:
                throw TransportError.jumpHostFailed(.tcpForwardingUnavailable)
            case SSHError.targetUnreachable:
                throw TransportError.sshUnreachable(
                    detail: String(localized: "The Host is unreachable from the Jump Host."))
            default:
                throw mapConnect(error)
            }
        }

        do {
            try await gate.withLock { try await verifier.verify(targetConnection.hostKey) }
            return targetConnection
        } catch {
            try? await targetConnection.close(timeout: .seconds(2))
            throw mapConnect(error)
        }
    }

    /// Test and fixture entry that already holds an authenticated connection.
    /// Command defaults come from `SSHTransportSettings` statics so they cannot
    /// drift from the production `init(connection:settings:routeID:)` path (#133).
    package init(
        connection: SSHConnection,
        socketPath: String,
        requestTimeout: Duration = SSHTransportSettings.defaultRequestTimeout,
        gitExecTimeout: Duration = SSHTransportSettings.defaultGitExecTimeout,
        chatQueryTimeout: Duration = SSHTransportSettings.defaultChatQueryTimeout,
        pluginInstallTimeout: Duration = SSHTransportSettings.defaultPluginInstallTimeout
    ) {
        self.connection = connection
        routeID = nil
        socketLocation = .absolutePath(socketPath)
        self.requestTimeout = requestTimeout
        self.gitExecTimeout = gitExecTimeout
        self.chatQueryTimeout = chatQueryTimeout
        self.pluginInstallTimeout = pluginInstallTimeout
        wakeCommand = SSHTransportSettings.defaultWakeCommand
        sessionListCommand = SSHTransportSettings.defaultSessionListCommand
        agentDiscoveryCommand = SSHTransportSettings.defaultAgentDiscoveryCommand
        attachCommand = SSHTransportSettings.defaultAttachCommand
        terminalAttachCommand = SSHTransportSettings.defaultTerminalAttachCommand
        homeCommand = SSHTransportSettings.defaultHomeCommand
        stageDirectoryCommand = SSHTransportSettings.defaultStageDirectoryCommand
        pluginListCommand = SSHTransportSettings.defaultPluginListCommand
        notificationConfigDirCommand =
            SSHTransportSettings.defaultNotificationConfigDirCommand
        herdrLauncher = nil
        readsChatFilesOnWindows = false
        servesRexHost = false
        sftpRefusal = HostSFTPRefusal()
        rememberedFacts = nil
        let admission = SSHChannelAdmission()
        channelAdmission = admission
        Task { [weak self] in
            guard let self else { return }
            await admission.setSessionPressureHandler { [weak self] in
                Task { await self?.evictIdleSessionsForPressure() }
            }
        }
    }

    package init(connection: SSHConnection, settings: SSHTransportSettings, routeID: UUID?) {
        self.connection = connection
        self.routeID = routeID
        socketLocation = settings.socket
        requestTimeout = settings.requestTimeout
        gitExecTimeout = settings.gitExecTimeout
        chatQueryTimeout = settings.chatQueryTimeout
        pluginInstallTimeout = settings.pluginInstallTimeout
        wakeCommand = settings.wakeCommand
        sessionListCommand = settings.sessionListCommand
        agentDiscoveryCommand = settings.agentDiscoveryCommand
        attachCommand = settings.attachCommand
        terminalAttachCommand = settings.terminalAttachCommand
        homeCommand = settings.homeCommand
        stageDirectoryCommand = settings.stageDirectoryCommand
        pluginListCommand = settings.pluginListCommand
        notificationConfigDirCommand = settings.notificationConfigDirCommand
        herdrLauncher = settings.herdrLauncher
        readsChatFilesOnWindows =
            settings.serverKind == .herdrTUI || settings.serverKind == .herdrCore || settings.serverKind == .rex
        servesRexHost = settings.serverKind == .rex
        sftpRefusal = settings.sftpRefusal ?? HostSFTPRefusal()
        rememberedFacts = settings.rememberedFacts
        let admission = SSHChannelAdmission()
        channelAdmission = admission
        Task { [weak self] in
            guard let self else { return }
            await admission.setSessionPressureHandler { [weak self] in
                Task { await self?.evictIdleSessionsForPressure() }
            }
        }
    }

    private static func connectDirect(
        endpoint: SSHEndpoint,
        username: String,
        credentials: SSHCredentials,
        policy: HostKeyPolicy,
        gate: HostKeyVerificationGate,
        timeout: Duration,
        overlay: OverlayRoute?
    ) async throws -> SSHConnection {
        let connection = try await openConnection(
            to: endpoint, timeout: timeout, overlay: overlay, compressInbound: false)
        do {
            let verifier = HeelerSSHHostKeyVerifier(
                host: endpoint.host,
                port: Int(endpoint.port),
                policy: policy)
            try await gate.withLock { try await verifier.verify(connection.hostKey) }
            try await traced("ssh.login", failed: "ssh.login.failed", "hop=jump") {
                try await authenticate(
                    connection,
                    username: username,
                    credentials: credentials,
                    endpoint: SecondFactorEndpoint(username: username, host: endpoint.host, port: Int(endpoint.port)),
                    answerKeyboardInteractive: policy.answerKeyboardInteractive,
                    keyboardInteractiveDidFinish: policy.keyboardInteractiveDidFinish,
                    timeout: timeout)
            }
            return connection
        } catch {
            try? await connection.close(timeout: .seconds(2))
            throw error
        }
    }

    /// The SSH handshake over this device's own network, or over the
    /// Overlay Network when one carries this hop (ADR 0021). Only the byte
    /// stream differs: the caller verifies and authenticates either alike.
    private static func openConnection(
        to endpoint: SSHEndpoint,
        timeout: Duration,
        overlay: OverlayRoute?,
        compressInbound: Bool = true
    ) async throws -> SSHConnection {
        // The stream and the key exchange of the first hop; an overlay hop's
        // `overlay.dial` falls inside it.
        try await traced("ssh.handshake", failed: "ssh.handshake.failed", "hop=first overlay=\(overlay != nil)") {
            guard let overlay else {
                return try await SSHConnection.connect(
                    to: endpoint, timeout: timeout, compressInbound: compressInbound)
            }
            return try await SSHConnection.connect(
                to: endpoint,
                timeout: timeout,
                transportLabel: "overlay \(overlay.networkName)",
                compressInbound: compressInbound
            ) { remaining in
                // Each handshake attempt dials a fresh stream; the package hands
                // the descriptor to libssh2 and calls `release` once it is done.
                // The interval holds the node start, when this dial builds one.
                let dialed = try await traced("overlay.dial", failed: "overlay.dial.failed", "") {
                    try await overlay.dial(endpoint.host, endpoint.port, remaining)
                }
                return try SSHExternalStream(descriptor: dialed.descriptor, release: dialed.release)
            }
        }
    }

    /// Times one connect step for the performance trace. A step that fails is
    /// recorded under `failed`, a name of its own, so neither the trace nor
    /// its summary counts that time among the successful ones.
    private static func traced<Value>(
        _ name: StaticString, failed: StaticString, _ detail: String,
        _ step: () async throws -> Value
    ) async throws -> Value {
        let interval = PerfTrace.beginInterval(name, detail)
        let failure = PerfTrace.beginInterval(failed, detail)
        do {
            let value = try await step()
            PerfTrace.endInterval(interval)
            return value
        } catch {
            PerfTrace.endInterval(failure)
            throw error
        }
    }

    static let keyboardInteractiveTimeout: Duration = .seconds(115)

    private static func authenticate(
        _ connection: SSHConnection,
        username: String,
        credentials: SSHCredentials,
        endpoint: SecondFactorEndpoint,
        answerKeyboardInteractive: (@Sendable (KeyboardInteractiveChallenge) async -> [String]?)?,
        keyboardInteractiveDidFinish: (@Sendable (SecondFactorEndpoint, SecondFactorOutcome) async -> Void)?,
        timeout: Duration
    ) async throws {
        let signed = Mutex(false)
        do {
            try await authenticate(
                connection,
                username: username,
                credentials: credentials,
                onSign: { signed.withLock { $0 = true } },
                timeout: timeout)
        } catch SSHError.authenticationFailed {
            guard let answerKeyboardInteractive else { throw SSHError.authenticationFailed }
            let tried: String
            if case .password = credentials {
                tried = "password"
            } else {
                guard signed.withLock({ $0 }) else { throw SSHError.authenticationFailed }
                tried = "publickey"
            }
            let methods: [String]
            do {
                methods = try await connection.authenticationMethods(
                    username: username, timeout: timeout)
            } catch SSHError.cancelled {
                throw SSHError.cancelled
            } catch {
                throw SSHError.authenticationFailed
            }
            guard methods.contains("keyboard-interactive"), !methods.contains(tried) else {
                throw SSHError.authenticationFailed
            }
            let userCancelled = Mutex(false)
            let failure: any Error
            var outcome = SecondFactorOutcome.abandoned
            do {
                try await connection.authenticate(
                    username: username,
                    keyboardInteractive: { challenge in
                        let answers = await answerKeyboardInteractive(
                            KeyboardInteractiveChallenge(
                                name: challenge.name,
                                instruction: challenge.instruction,
                                prompts: challenge.prompts.map {
                                    .init(text: $0.text, echo: $0.echo)
                                },
                                endpoint: endpoint))
                        if answers == nil, !Task.isCancelled {
                            userCancelled.withLock { $0 = true }
                        }
                        return answers
                    },
                    timeout: max(timeout, keyboardInteractiveTimeout))
                await keyboardInteractiveDidFinish?(endpoint, .succeeded)
                return
            } catch SSHError.cancelled {
                if userCancelled.withLock({ $0 }) {
                    failure = TransportError.secondFactorCancelled
                } else {
                    failure = SSHError.cancelled
                }
            } catch SSHError.authenticationFailed {
                if userCancelled.withLock({ $0 }) {
                    failure = TransportError.secondFactorCancelled
                } else {
                    failure = TransportError.secondFactorFailed
                    outcome = .failed
                }
            } catch SSHError.timedOut {
                if userCancelled.withLock({ $0 }) {
                    failure = TransportError.secondFactorCancelled
                } else {
                    failure = TransportError.secondFactorTimedOut
                }
            } catch {
                if userCancelled.withLock({ $0 }) {
                    failure = TransportError.secondFactorCancelled
                } else if Task.isCancelled {
                    failure = SSHError.cancelled
                } else {
                    failure = TransportError.secondFactorTimedOut
                }
            }
            await keyboardInteractiveDidFinish?(endpoint, outcome)
            throw failure
        }
    }

    private static func authenticate(
        _ connection: SSHConnection,
        username: String,
        credentials: SSHCredentials,
        onSign: @escaping @Sendable () -> Void,
        timeout: Duration
    ) async throws {
        switch credentials {
        case .password(let password):
            try await connection.authenticate(
                username: username,
                password: password,
                timeout: timeout)
        case .ed25519(let privateKey):
            let deviceKey = DeviceKey(privateKey: privateKey)
            try await connection.authenticate(
                username: username,
                publicKey: deviceKey.publicKeyBlob,
                signer: { data in
                    let signature = try deviceKey.privateKey.signature(for: data)
                    onSign()
                    return signature
                },
                timeout: timeout)
        case .ed25519Certificate(let privateKey, let certificateBlob):
            try await connection.authenticate(
                username: username,
                publicKey: certificateBlob,
                signer: { data in
                    let signature = try privateKey.signature(for: data)
                    onSign()
                    return signature
                },
                timeout: timeout)
        case .rsaSHA512(let rsaKey):
            do {
                try await connection.authenticate(
                    username: username,
                    publicKey: rsaKey.publicKeyBlob,
                    signer: { data in
                        let signature = try rsaKey.signature(for: data)
                        onSign()
                        return signature
                    },
                    timeout: timeout)
            } catch SSHError.algorithmNegotiationFailed {
                // The handshake already succeeded, so during authentication
                // this can only mean no RSA-SHA2-512 signature was possible.
                throw TransportError.rsaSignatureUnsupported
            }
        }
    }

    private static func endpoint(host: String, port: Int) throws -> SSHEndpoint {
        guard let port = UInt16(exactly: port), !host.isEmpty else {
            throw TransportError.sshUnreachable(detail: String(localized: "Invalid SSH endpoint."))
        }
        return SSHEndpoint(host: host, port: port)
    }

    private static func mapConnect(_ error: any Error) -> TransportError {
        if let error = error as? TransportError { return error }
        guard let error = error as? SSHError else {
            return .sshUnreachable(detail: String(describing: error))
        }
        // Shared cases resolve here before any connect-only arm, so a later
        // generic `.channelFailed` list cannot reclassify them (#133).
        if let shared = sharedClassification(for: error) {
            return shared
        }
        switch error {
        case .targetUnreachable, .connectionFailed, .invalidEndpoint,
            .algorithmNegotiationFailed, .connectionInvalidated:
            return .sshUnreachable(detail: String(describing: error))
        case .channelFailed, .streamLocalOpenFailed, .unexpectedEOF,
            .responseTooLarge, .sftpUnavailable, .sftpFailure:
            return .channelFailed(detail: String(describing: error))
        case .authenticationFailed, .timedOut, .cancelled, .forwardingDenied:
            // Exhaustiveness only: `sharedClassification` is total over these.
            return .channelFailed(detail: String(describing: error))
        }
    }

    package func ping() async throws -> ServerInfo {
        let pong = try await request(method: "ping", decoding: PongResponse.self, priority: .interactive)
        return try Self.serverInfo(from: pong)
    }

    package func ping(timeout: Duration) async throws -> ServerInfo {
        let pong = try await request(
            method: "ping", params: HerdrWire.EmptyParams(),
            decoding: PongResponse.self, timeout: timeout, priority: .interactive)
        return try Self.serverInfo(from: pong)
    }

    package func ping(onRequestWritten: @escaping @Sendable () async -> Void) async throws -> ServerInfo {
        let pong = try await request(
            method: "ping", params: HerdrWire.EmptyParams(),
            decoding: PongResponse.self, onDispatched: onRequestWritten, priority: .interactive)
        return try Self.serverInfo(from: pong)
    }

    package static func serverInfo(from pong: PongResponse) throws -> ServerInfo {
        guard pong.protocolVersion >= Self.minimumProtocolVersion else {
            throw TransportError.protocolVersionMismatch(
                server: pong.protocolVersion,
                supported: Self.minimumProtocolVersion)
        }
        return ServerInfo(
            version: pong.version,
            protocolVersion: pong.protocolVersion,
            exceedsGeneratedProtocol: pong.protocolVersion > Self.generatedProtocolVersion)
    }

    package func listSessions() async throws -> [HerdrSession] {
        let output = try await runHostCommand(sessionListCommand)
        let sessions: [HerdrSession]
        do {
            sessions = try JSONDecoder().decode(
                HeelerSSHSessionListResponse.self,
                from: output).sessions
        } catch {
            throw TransportError.malformedResponse(
                String(localized: "herdr session list returned invalid JSON: \(Self.preview(output))"))
        }
        guard sessions.allSatisfy({ HerdrSessionName.isValid($0.name) }) else {
            throw TransportError.malformedResponse(
                String(localized: "herdr session list returned an invalid session name"))
        }
        return sessions
    }

    package func availableAgentKinds() async throws -> [SupportedAgentKind] {
        let output = try await runHostCommand(agentDiscoveryCommand)
        return SSHTransportSettings.discoveredAgentKinds(
            from: String(decoding: output, as: UTF8.self))
    }

    package func listSkills(_ query: SkillListQuery) async throws -> [AgentSkill] {
        try await requirePOSIXHost(feature: String(localized: "Skills"))
        let sources = SkillSourceCatalog.sources(for: query.kind)
        guard !sources.isEmpty else { return [] }
        let home = try await remoteHomeDirectory()
        let resolved = sources.compactMap { source -> SkillProbe.ResolvedSource? in
            let root: String?
            switch source.root {
            case .home: root = home
            case .project: root = query.projectRoot
            }
            guard let root, !root.isEmpty else { return nil }
            let trimmed = root.hasSuffix("/") ? String(root.dropLast()) : root
            guard
                let quoted = RemoteShellPath.quotedAbsolute(
                    "\(trimmed)/\(source.relativePath)")
            else { return nil }
            return SkillProbe.ResolvedSource(
                scope: source.scope,
                quotedDirectory: quoted,
                layout: source.layout,
                commandPrefix: source.commandPrefix)
        }
        guard !resolved.isEmpty else { return [] }
        let output = try await runHostCommand(SkillProbe.command(for: resolved), priority: .background)
        return SkillProbe.skills(fromProbeOutput: output, sources: resolved)
    }

    package func readSkillFile(atPath path: String) async throws -> String {
        try await requirePOSIXHost(feature: String(localized: "Skills"))
        guard let quoted = RemoteShellPath.quotedAbsolute(path) else {
            throw TransportError.channelFailed(detail: String(localized: "skill path is not quotable"))
        }
        let output = try await runHostCommand(
            SkillProbe.readFileCommand(quotedPath: quoted))
        guard let content = SkillProbe.documentContent(in: output) else {
            throw TransportError.malformedResponse(
                String(localized: "The skill file is gone or unreadable on the Host."))
        }
        return content
    }

    package func listAgyModels() async throws -> [AgyModelCatalog.Choice] {
        let platform = try await hostPlatform()
        let result =
            platform == .nativeWindows
            ? try await runWindowsCommand(AgyModelCatalog.windowsCommand, for: .agentDiscovery)
            : try await runBoundedScript(
                AgyModelCatalog.script, feature: String(localized: "Chat"),
                deadline: chatQueryTimeout,
                remoteSeconds: max(1, chatQueryTimeout.components.seconds - 2),
                timeoutMarkerPrefix: "__HEELER_AGY_MODELS_TIMEOUT_", timedOut: .hostFileTimedOut)
        guard result.exitStatus == 0 else { return [] }
        return AgyModelCatalog.parse(result.stdout)
    }

    package func runPiModelBridge(_ script: Data) async throws -> String {
        let result = try await runBoundedScript(
            script, feature: String(localized: "Chat"), deadline: .seconds(14), remoteSeconds: 12,
            timeoutMarkerPrefix: "__HEELER_PI_MODEL_TIMEOUT_", timedOut: .hostFileTimedOut, priority: .interactive)
        return String(decoding: result.stdout, as: UTF8.self)
    }

    package func runPiQuestionAnswer(_ script: Data) async throws -> String {
        let result = try await runBoundedScript(
            script, feature: String(localized: "Chat"), deadline: .seconds(8), remoteSeconds: 6,
            timeoutMarkerPrefix: "__HEELER_PI_ANSWER_TIMEOUT_", timedOut: .hostFileTimedOut, priority: .interactive)
        return String(decoding: result.stdout, as: UTF8.self)
    }

    package func handOffFile(_ handoff: HostFileHandoff) async throws -> HostFileHandoff.Outcome {
        let folder = RemoteFilePath.join(try await hostHomeDirectory(), handoff.folderUnderHome)
        return try await SSHOperationContext.withInteractive {
            guard try await placeHandoff(handoff, in: folder) else { return .absent }
            return try await handoffOutcome(
                at: RemoteFilePath.join(folder, handoff.result), patience: handoff.patience)
        }
    }

    private func placeHandoff(_ handoff: HostFileHandoff, in folder: String) async throws -> Bool {
        let timeout = requestTimeout
        do {
            return try await withHostFileClient(path: folder) { client, folder in
                let marker = RemoteFilePath.join(folder, handoff.marker)
                guard try await client.fileStatus(at: marker, timeout: timeout) != nil else { return false }
                let result = RemoteFilePath.join(folder, handoff.result)
                if try await client.fileStatus(at: result, timeout: timeout) != nil {
                    try await client.removeFile(at: result, timeout: timeout)
                }
                let request = RemoteFilePath.join(folder, handoff.request)
                let temporary = "\(request).\(UUID().uuidString.lowercased())"
                do {
                    let file = try await client.openFileForWriting(at: temporary, permissions: 0o600, timeout: timeout)
                    do {
                        try await file.write(handoff.contents, timeout: timeout)
                        try await file.close(timeout: timeout)
                    } catch {
                        try? await file.close(timeout: .seconds(2))
                        throw error
                    }
                    try await client.renameFileAtomically(from: temporary, to: request, timeout: timeout)
                } catch {
                    try? await client.removeFile(at: temporary, timeout: .seconds(2))
                    throw error
                }
                return true
            }
        } catch TransportError.hostFileUnreadable(let status) where !Self.retiresSFTPChannel(forStatus: status) {
            return false
        }
    }

    private func handoffOutcome(at path: String, patience: Duration) async throws -> HostFileHandoff.Outcome {
        let timeout = requestTimeout
        let deadline = ContinuousClock.now.advanced(by: patience)
        while true {
            do {
                let result = try await withHostFileClient(path: path) { client, path in
                    try await client.readFileIfPresent(at: path, timeout: timeout)
                }
                if let result { return .answered(result) }
            } catch TransportError.hostFileUnreadable {
            } catch TransportError.hostFileTimedOut {
                return .pending
            }
            guard ContinuousClock.now < deadline else { return .pending }
            try await Task.sleep(for: .milliseconds(150))
        }
    }

    package func runAgyMemberScript(_ script: Data, isAnswer: Bool) async throws -> String {
        let result = try await runBoundedScript(
            script, feature: String(localized: "Chat"), deadline: .seconds(8), remoteSeconds: 6,
            timeoutMarkerPrefix: "__HEELER_AGY_MEMBERS_TIMEOUT_", timedOut: .hostFileTimedOut,
            priority: isAnswer ? .interactive : .background)
        return String(decoding: result.stdout, as: UTF8.self)
    }

    package func runAgentMessage(_ script: Data) async throws -> String {
        let result = try await runBoundedScript(
            script, feature: String(localized: "Chat"), deadline: .seconds(14), remoteSeconds: 12,
            timeoutMarkerPrefix: "__HEELER_AGENT_MESSAGE_TIMEOUT_", timedOut: .hostFileTimedOut, priority: .interactive)
        return String(decoding: result.stdout, as: UTF8.self)
    }

    package func listAgents() async throws -> [Agent] {
        try await request(method: "agent.list", decoding: AgentListResponse.self, priority: .background)
            .agents.map(Agent.init)
    }

    package func modelContextWindow(selector: String) async throws -> Int? {
        if isWindowsHost { return nil }
        guard let command = AgentModelProbe.command(selector: selector) else { return nil }
        let result = try await withRequestDeadline {
            try await self.runExec(Self.cLocaleCommand(command), priority: .background)
        }
        guard result.exitStatus == 0, result.reachedEOF else { return nil }
        return AgentModelProbe.contextWindow(in: result.stdout, selector: selector)
    }

    /// Reads one range of a Host file over a channel kept for exactly that.
    ///
    /// The holder is deliberate: a screen that looks every few seconds would
    /// otherwise allocate and release an SFTP subsystem channel on every tick.
    /// The lease is held for as long as the channel is (ADR 0011, #148): an
    /// app-side counter that ignored a channel still open would let the
    /// server's `MaxSessions` be spent while admission looked free. A read
    /// that times out or fails with a channel/generic SFTP failure condemns
    /// that client at once so the next caller opens a fresh channel, while
    /// keeping the condemned client's lease until its last in-flight reader
    /// finishes and closes it. Benign file-level SFTP statuses keep the
    /// channel. The active channel is returned once nobody has read through it
    /// for `sessionFileClientIdleTimeout`.
    package func readFileSlice(_ range: RemoteFileRange) async throws -> RemoteFileSlice {
        let path: String
        if readsChatFilesOnWindows, RemoteHostPath.isWindowsAbsolute(range.path) {
            let onWindows: Bool
            if isWindowsHost {
                onWindows = true
            } else {
                onWindows = (try? await hostFileEnvironment().isWindows) == true
            }
            path = onWindows ? RemoteFilePath.windowsForSFTP(range.path) : range.path
        } else {
            path = range.path
        }
        let (id, client) = try await acquireSessionFileClient()
        do {
            let readPath: String
            if let directory = range.containingDirectory {
                let root = try await client.canonicalPath(directory, timeout: requestTimeout)
                readPath = try await client.canonicalPath(path, timeout: requestTimeout)
                let prefix = root.hasSuffix("/") ? root : root + "/"
                guard readPath.utf8.count > prefix.utf8.count, readPath.utf8.starts(with: prefix.utf8),
                    let status = try await client.fileStatus(
                        at: readPath, followSymlinks: false, timeout: requestTimeout),
                    status.kind == .regular, let size = status.size, size <= range.maximumFileSize
                else {
                    await finishSessionFileRead(id: id, retiresChannel: false)
                    return RemoteFileSlice(data: Data(), length: nil)
                }
            } else {
                readPath = path
            }
            let slice = try await client.readFileRange(
                at: readPath,
                offset: range.offset,
                maxBytes: range.maxBytes,
                skipFileSize: range.skipFileSize,
                timeout: requestTimeout)
            await finishSessionFileRead(id: id, retiresChannel: false)
            return RemoteFileSlice(data: slice.data, length: slice.length)
        } catch {
            let retiresChannel = Self.hostFileFailure(for: error)?.retiresChannel ?? true
            let mapped = await mapOperationError(error)
            await finishSessionFileRead(id: id, retiresChannel: retiresChannel)
            throw mapped
        }
    }

    private func openSFTP(
        askingAgain: Bool = false,
        interactive: Bool = false,
        timeout: Duration? = nil
    ) async throws -> SSHSFTPClient {
        let connection = connection
        let effectiveTimeout = timeout ?? requestTimeout
        return try await sftpRefusal.asking(again: askingAgain) {
            try await connection.openSFTP(timeout: effectiveTimeout, interactive: interactive)
        }
    }

    /// `forUser` is a tap the user waits on. It is admitted at normal
    /// priority, so it may take the session slot kept from background work;
    /// Chat's reopen backoff does not hold it back; and a channel it opens
    /// asks the Host again after a refusal, as `HostSFTPRefusal` reads the
    /// user asking. It never waits on an open another caller started without
    /// asking again, which may be queued behind that kept slot or fail on the
    /// refusal the user is asking past: it throws
    /// `SessionFileClientOpenInOtherHands` and the caller reads on a channel
    /// of its own.
    private func acquireSessionFileClient(
        recordingInto box: AcquiredSessionFileClientID? = nil,
        forUser: Bool = false
    ) async throws -> (id: UInt64, client: SSHSFTPClient) {
        let ambient = SSHOperationContext.effectivePriority(.background)
        let priority: SSHChannelAdmission.Priority = forUser && ambient == .background ? .normal : ambient
        let isInteractive = priority == .interactive
        while true {
            try Task.checkCancellation()
            guard connected else {
                throw TransportError.sshUnreachable(detail: String(localized: "The Host is not connected."))
            }
            if let acquired = sessionFilePool.acquireCurrent() {
                sessionFileClientIdleRelease?.cancel()
                sessionFileClientIdleRelease = nil
                box?.record(acquired.id)
                return acquired
            }
            if let opening = sessionFileClientOpening {
                if forUser, !sessionFileClientOpeningIsForUser { throw SessionFileClientOpenInOtherHands() }
                try await opening.value
                continue
            }
            if priority == .background {
                if sessionFilePool.entryCount >= 1 {
                    try await waitForSessionFileDrain()
                    continue
                }
                if let notBefore = sessionFileReopenNotBefore, ContinuousClock.now < notBefore {
                    try await Task.sleep(until: notBefore, clock: .continuous)
                    continue
                }
            } else if sessionFilePool.entryCount >= 2 {
                try await waitForSessionFileDrain()
                continue
            }
            let opening = Task { () throws -> Void in
                defer {
                    sessionFileClientOpening = nil
                    sessionFileClientOpeningIsForUser = false
                }
                let lease = try await channelAdmission.acquire(.ordinarySession, priority: priority)
                let openTimeout = max(requestTimeout, Self.sessionFileOpenReclamationTimeout)
                let client: SSHSFTPClient
                do {
                    client = try await openSFTP(
                        askingAgain: forUser, interactive: isInteractive, timeout: openTimeout)
                } catch {
                    await lease.release()
                    throw error
                }
                guard connected else {
                    try? await client.close(timeout: .seconds(2))
                    await lease.release()
                    throw TransportError.sshUnreachable(detail: String(localized: "The Host is not connected."))
                }
                let id = sessionFilePool.install(client: client, lease: lease)
                scheduleSessionFileClientIdleRelease(for: id)
            }
            sessionFileClientOpening = opening
            sessionFileClientOpeningIsForUser = forUser
            try await opening.value
        }
    }

    package func warmSessionFiles() async {
        guard let acquired = try? await acquireSessionFileClient() else { return }
        await finishSessionFileRead(id: acquired.id, retiresChannel: false)
    }

    private func waitForSessionFileDrain() async throws {
        try Task.checkCancellation()
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else if !connected {
                    continuation.resume(
                        throwing: TransportError.sshUnreachable(
                            detail: String(localized: "The Host is not connected.")))
                } else {
                    sessionFileDrainWaiters[id] = continuation
                }
            }
        } onCancel: {
            Task { await self.cancelSessionFileDrainWaiter(id: id) }
        }
    }

    private func cancelSessionFileDrainWaiter(id: UUID) {
        sessionFileDrainWaiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
    }

    private func wakeSessionFileDrainWaiters() {
        let waiters = Array(sessionFileDrainWaiters.values)
        sessionFileDrainWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }

    private func recordSessionFileCondemnation() {
        sessionFileReopenFailureCount = min(sessionFileReopenFailureCount + 1, 3)
        let backoffSeconds = Int64(1 << sessionFileReopenFailureCount)
        sessionFileReopenNotBefore = ContinuousClock.now.advanced(by: .seconds(backoffSeconds))
    }

    private func evictIdleSessionsForPressure() async {
        guard connected else { return }
        if let idleStaging = takeIdleStagingSFTPClient() {
            try? await idleStaging.client.close(timeout: .seconds(2))
            await idleStaging.lease.release()
        }
        guard await channelAdmission.hasPrioritySessionWaiter() else { return }
        if let idleID = sessionFilePool.currentID, sessionFilePool.isCurrentIdle(idleID) {
            await releaseSessionFileClientIfIdle(id: idleID)
            guard await channelAdmission.hasPrioritySessionWaiter() else { return }
        }
        await openCodeWindowsReader.releaseIfIdle()
    }

    @inline(never)
    private func runOnSessionFileClient(
        recordingIDInto box: AcquiredSessionFileClientID,
        forUser: Bool = false,
        _ operation: @escaping @Sendable (SSHSFTPClient) async throws -> ErasedSendable
    ) async throws -> ErasedSendable {
        let (id, client) = try await acquireSessionFileClient(recordingInto: box, forUser: forUser)
        do {
            let value = try await operation(client)
            let stillOpen = await client.isOpen
            await finishSessionFileRead(id: id, retiresChannel: !stillOpen)
            return value
        } catch {
            let retires = Self.hostFileFailure(for: error)?.retiresChannel ?? true
            await finishSessionFileRead(id: id, retiresChannel: retires)
            throw error
        }
    }

    private func condemnSessionFileClient(id: UInt64) async {
        let wasCurrent = sessionFilePool.currentID == id
        let retired = sessionFilePool.condemn(id: id)
        recordSessionFileCondemnation()
        if wasCurrent {
            sessionFileClientIdleRelease?.cancel()
            sessionFileClientIdleRelease = nil
        }
        if let retired {
            try? await retired.client.close(timeout: .seconds(2))
            await retired.lease.release()
            wakeSessionFileDrainWaiters()
        }
    }

    private func finishSessionFileRead(id: UInt64, retiresChannel: Bool) async {
        let wasCurrent = sessionFilePool.currentID == id
        let outcome = sessionFilePool.finishRead(id: id, retiresChannel: retiresChannel)
        if retiresChannel {
            recordSessionFileCondemnation()
        } else {
            sessionFileReopenFailureCount = 0
            sessionFileReopenNotBefore = nil
        }
        if wasCurrent, sessionFilePool.currentID != id {
            sessionFileClientIdleRelease?.cancel()
            sessionFileClientIdleRelease = nil
        }
        if let retired = outcome.retired {
            try? await retired.client.close(timeout: .seconds(2))
            await retired.lease.release()
            wakeSessionFileDrainWaiters()
        } else if let idleID = outcome.becameIdleCurrentID {
            scheduleSessionFileClientIdleRelease(for: idleID)
        }
    }

    private func scheduleSessionFileClientIdleRelease(for id: UInt64) {
        sessionFileClientIdleRelease?.cancel()
        sessionFileClientIdleRelease = nil
        guard sessionFilePool.isCurrentIdle(id) else { return }
        sessionFileClientIdleRelease = Task { [weak self] in
            try? await Task.sleep(for: Self.sessionFileClientIdleTimeout)
            guard !Task.isCancelled else { return }
            await self?.releaseSessionFileClientIfIdle(id: id)
        }
    }

    private func releaseSessionFileClientIfIdle(id: UInt64) async {
        guard let retired = sessionFilePool.takeIfIdle(id: id) else { return }
        sessionFileClientIdleRelease?.cancel()
        sessionFileClientIdleRelease = nil
        try? await retired.client.close(timeout: .seconds(2))
        await retired.lease.release()
    }

    // MARK: Chat Host files

    package func readHostFileRange(_ range: RemoteFileRange) async throws -> RemoteFileSlice {
        let timeout = requestTimeout
        return try await withHostFileClient(path: range.path, batched: { try await $0.read(range) }) { client, path in
            let slice = try await client.readFileRange(
                at: path,
                offset: range.offset,
                maxBytes: range.maxBytes,
                bytesInFlight: range.bytesInFlight,
                skipFileSize: range.skipFileSize,
                timeout: timeout)
            return RemoteFileSlice(data: slice.data, length: slice.length)
        }
    }

    package func readHostFileHeadAndTail(
        path: String,
        headBytes: Int,
        tailBytes: Int,
        expectedSize: UInt64? = nil
    ) async throws -> RemoteFileHeadAndTail? {
        let timeout = requestTimeout
        return try await withHostFileClient(path: path) { client, resolvedPath in
            guard let result = try await client.readFileHeadAndTail(
                at: resolvedPath,
                headBytes: headBytes,
                tailBytes: tailBytes,
                expectedSize: expectedSize,
                timeout: timeout)
            else { return nil }
            return RemoteFileHeadAndTail(
                status: RemoteFileStatus(result.status),
                head: result.head,
                tail: result.tail)
        }
    }

    package func readHostFileHeadAndTailResult(
        path: String,
        headBytes: Int,
        tailBytes: Int,
        expectedSize: UInt64?
    ) async throws -> RemoteFileHeadAndTailResult {
        if let result = try await readHostFileHeadAndTail(
            path: path,
            headBytes: headBytes,
            tailBytes: tailBytes,
            expectedSize: expectedSize)
        {
            return .found(result)
        }
        return .missing
    }

    package func fileStatus(atPath path: String) async throws -> RemoteFileStatus? {
        let timeout = requestTimeout
        return try await withHostFileClient(path: path, batched: { try await $0.status(path) }) { client, resolvedPath in
            try await client.fileStatus(at: resolvedPath, timeout: timeout).map(RemoteFileStatus.init)
        }
    }

    package func makeDirectories(at path: String) async throws {
        let timeout = requestTimeout
        try await withHostFileClient(path: path) { client, resolvedPath in
            var missing: [String] = []
            var current: String? = resolvedPath
            while let candidate = current {
                if let status = try await client.fileStatus(at: candidate, timeout: timeout) {
                    guard status.kind == .directory else { throw TransportError.invalidDirectoryPath(path: path) }
                    break
                }
                missing.append(candidate)
                current = RemoteHostPath.parentPath(of: candidate)
            }
            for directory in missing.reversed() {
                do {
                    try await client.createDirectory(at: directory, permissions: 0o755, timeout: timeout)
                } catch {
                    guard try await client.fileStatus(at: directory, timeout: timeout)?.kind == .directory else { throw error }
                }
            }
        }
    }

    package func listFiles(_ request: RemoteFileListingRequest) async throws -> RemoteFileListing? {
        let timeout = requestTimeout
        let query = SSHSFTPEntryQuery(
            kinds: Set(request.kinds.map(SSHSFTPEntryKind.init)),
            namePrefix: request.namePrefix,
            nameSuffixes: request.nameSuffixes,
            nameContains: request.nameContains,
            maximumEntries: request.maximumEntries,
            maximumScanned: request.maximumScanned,
            sortOrder: SSHSFTPEntrySortOrder(request.sortOrder))
        return try await withHostFileClient(
            path: request.directory, batched: { try await $0.list(request.directory, matching: query) }
        ) { client, directory in
            try await client.listEntries(at: directory, matching: query, timeout: timeout)
                .map(RemoteFileListing.init)
        }
    }

    package func hostPlatform() async throws -> HostPlatform {
        try await hostFileEnvironment().isWindows ? .nativeWindows : .posix
    }

    package func hostHomeDirectory() async throws -> String {
        let environment = try await hostFileEnvironment()
        if readsChatFilesOnWindows, environment.isWindows {
            return RemoteFilePath.windowsForSFTP(environment.home)
        }
        try await requirePOSIXHost(feature: String(localized: "Chat"))
        return environment.home
    }

    package func agentInfo(_ target: AgentTarget) async throws -> Agent {
        Agent(
            try await request(
                method: "agent.get", params: target, decoding: AgentInfoResponse.self, priority: .background)
                .agent)
    }

    package func paneProcessInfo(paneID: String) async throws -> PaneProcessInfo {
        let info = try await request(
            method: "pane.process_info", params: PaneProcessInfoParams(paneID: paneID),
            decoding: PaneProcessInfoResponse.self, priority: .background
        ).processInfo
        return isWindowsHost ? info.namingWindowsPrograms : info
    }

    /// Runs one Chat file operation on the held session-file SFTP channel.
    ///
    /// Chat polls a transcript every second or so, often over cellular, so its
    /// failures must stay its own: the whole operation, channel admission and
    /// open included, runs under one deadline that maps to
    /// `.hostFileTimedOut` instead of the link-failure `.timedOut`, and a file
    /// the server refuses is `.hostFileUnreadable`. A timeout or a generic /
    /// protocol SFTP failure condemns the client immediately so a concurrent
    /// caller or immediate `Retry` opens a fresh `SSHSFTPClient`, while closing
    /// the condemned client and releasing its lease once its last in-flight
    /// reader finishes. The idle release reclaims a healthy channel left open.
    private func withHostFileClient<Value: Sendable>(
        path: String,
        batched read: @escaping @Sendable (HostReadBatch) async throws -> Value? = { _ in nil },
        _ operation: @escaping @Sendable (SSHSFTPClient, String) async throws -> Value
    ) async throws -> Value {
        let erased = try await withHostFileClientErased(
            path: path, batched: { try await read($0).map(ErasedSendable.init) }
        ) { client, resolvedPath in
            ErasedSendable(try await operation(client, resolvedPath))
        }
        return try erased.unwrap(as: Value.self)
    }

    @inline(never)
    private func withHostFileClientErased(
        path: String,
        batched read: @escaping @Sendable (HostReadBatch) async throws -> ErasedSendable?,
        _ operation: @escaping @Sendable (SSHSFTPClient, String) async throws -> ErasedSendable
    ) async throws -> ErasedSendable {
        if !RemoteFilePath.isAcceptable(path) {
            guard readsChatFilesOnWindows, RemoteHostPath.isWindowsAbsolute(path) else {
                throw TransportError.invalidDirectoryPath(path: path)
            }
        }
        let environment = try await hostFileEnvironment()
        try await requireChatFileHost()
        let resolvedPath =
            (readsChatFilesOnWindows && environment.isWindows)
            ? RemoteFilePath.windowsForSFTP(path)
            : path
        guard RemoteFilePath.isAcceptable(resolvedPath) else {
            throw TransportError.invalidDirectoryPath(path: path)
        }
        if sftpRefusal.stands {
            throw TransportError.hostFeatureUnavailable(feature: String(localized: "Chat needs SFTP on the Host"))
        }
        let acquiredClientID = AcquiredSessionFileClientID()
        do {
            if let answer = try await batched(read) { return answer }
            return try await AsyncDeadline.runErased(for: requestTimeout) {
                try await self.runOnSessionFileClient(recordingIDInto: acquiredClientID) { client in
                    try await operation(client, resolvedPath)
                }
            }
        } catch {
            let (mapped, retiresChannel) = await mapHostFileError(error)
            if retiresChannel, let id = acquiredClientID.id {
                await condemnSessionFileClient(id: id)
            }
            throw mapped
        }
    }

    /// A core's Chat reads Transcripts over SFTP on native Windows too (ADR 0034).
    package func requireChatFileHost() async throws {
        if !readsChatFilesOnWindows { try await requirePOSIXHost(feature: String(localized: "Chat")) }
    }

    /// The remote environment, resolved at most once per connection. A Host
    /// whose socket path is absolute never needed it, so a Chat operation can
    /// be the first to ask; its probe timing out is Chat's own failure too.
    private func hostFileEnvironment() async throws -> RemoteHostEnvironment {
        do {
            return try await remoteEnvironment()
        } catch TransportError.timedOut {
            throw TransportError.hostFileTimedOut
        }
    }

    /// The Chat error for a failed file operation, and whether the shared
    /// channel should go.
    private func mapHostFileError(_ error: any Error) async -> (TransportError, Bool) {
        if let failure = Self.hostFileFailure(for: error) {
            return (failure.error, failure.retiresChannel)
        }
        return (await mapOperationError(error), true)
    }

    /// Classifies the failures a Chat file operation owns. Nil means the
    /// failure is the link's, which the ordinary operation mapper reports.
    package static func hostFileFailure(
        for error: any Error
    ) -> (error: TransportError, retiresChannel: Bool)? {
        switch error {
        case AsyncDeadlineError.timedOut, SSHError.timedOut:
            (.hostFileTimedOut, true)
        case SSHError.sftpFailure(let status):
            (.hostFileUnreadable(status: status), retiresSFTPChannel(forStatus: status))
        case SSHError.sftpUnavailable:
            (.hostFeatureUnavailable(feature: String(localized: "Chat needs SFTP on the Host")), true)
        case is CancellationError, SSHError.cancelled, TransportError.cancelled:
            (.cancelled, false)
        case let error as TransportError:
            (error, true)
        default:
            nil
        }
    }

    /// Generic `SSH_FX_FAILURE` (4) and channel/protocol SFTP errors (5..7, 9)
    /// indicate a poisoned or broken `LIBSSH2_SFTP` handle (such as after a
    /// concurrent request timed out or was cancelled mid-packet), whereas
    /// file-level statuses like `SSH_FX_NO_SUCH_FILE` (2) and
    /// `SSH_FX_PERMISSION_DENIED` (3) leave the channel healthy.
    ///
    /// `SSH_FX_OK` (0) is never a server refusal: it is what
    /// `libssh2_sftp_last_error` still reports when the failing libssh2 call
    /// ended with a non-protocol error, such as a closed channel, so no status
    /// arrived from the server. The handle is just as suspect as after 4..9,
    /// and keeping it would fail every later read the same way.
    package static func retiresSFTPChannel(forStatus status: UInt64) -> Bool {
        switch status {
        case 0, 4, 5, 6, 7, 9:
            true
        default:
            false
        }
    }

    package func sessionSnapshot() async throws -> SessionSnapshot {
        try await request(
            method: "session.snapshot", decoding: SessionSnapshotResponse.self, priority: .background)
            .snapshot
    }

    package func readPane(_ params: PaneReadParams) async throws -> PaneReadResult {
        try await request(
            method: "pane.read", params: params, decoding: PaneReadResponse.self, priority: .background)
            .read
    }

    package func readPanes(_ params: [PaneReadParams]) async throws -> [PaneReadResult?]? {
        guard await channelAdmission.snapshot().ordinarySession
            < SSHChannelAdmission.Limits.production.ordinarySession - 1
        else { return nil }
        let unavailable = TransportError.hostFeatureUnavailable(feature: String(localized: "Overview"))
        guard let socket = RemoteShellPath.quotedAbsolute(try await resolvedSocketPath()) else { throw unavailable }
        let ids = params.map { _ in UUID().uuidString }
        let requests = try zip(ids, params).map { try HerdrWire.requestLine(id: $0, method: "pane.read", params: $1) }
        let result = try await runBoundedScript(
            Self.paneBatchScript(requests, socket: socket), feature: String(localized: "Overview"),
            deadline: .seconds(8), remoteSeconds: 5,
            timeoutMarkerPrefix: "__HEELER_PANES_TIMEOUT_", timedOut: .hostFileTimedOut, priority: .background)
        let replies = result.stdout.split(separator: 0x0A, omittingEmptySubsequences: false).dropLast()
        guard result.exitStatus == 0, replies.count >= ids.count else { throw unavailable }
        return zip(ids, replies.suffix(ids.count)).map { id, reply in
            try? HerdrWire.decodeResult(PaneReadResponse.self, fromResponseLine: Data(reply), requestID: id).read
        }
    }

    package static func paneBatchScript(_ requests: [String], socket: String) -> Data {
        Data(
            #"""
            LC_ALL=C
            export LC_ALL
            PATH=/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin:$PATH
            export PATH
            exec perl - \#(socket) <<'__HEELER_PANES_PERL__'
            use strict;
            use Socket;
            my @peers;
            while (my $request = <DATA>) {
                my $peer;
                socket($peer, AF_UNIX, SOCK_STREAM, 0) && connect($peer, sockaddr_un($ARGV[0])) or exit 1;
                syswrite($peer, $request);
                push @peers, $peer;
            }
            my @replies = map { scalar readline $_ } @peers;
            print map { defined && /\n\z/ ? $_ : "\n" } @replies;
            __DATA__
            \#(requests.joined())__HEELER_PANES_PERL__

            """#.utf8)
    }

    package func readAgent(_ params: AgentReadParams) async throws -> PaneReadResult {
        try await request(
            method: "agent.read", params: params, decoding: PaneReadResponse.self, priority: .background)
            .read
    }

    package func promptAgent(_ params: AgentPromptParams) async throws -> Agent {
        let response = try await request(
            method: "agent.prompt", params: params, decoding: AgentPromptedResponse.self, priority: .interactive)
        return Agent(response.agent)
    }

    package func sendAgentKeys(_ params: AgentSendKeysParams) async throws {
        _ = try await request(
            method: "agent.send_keys",
            params: params,
            decoding: OkResponse.self,
            priority: .interactive)
    }

    package func sendPaneInput(_ params: PaneSendInputParams) async throws {
        _ = try await request(
            method: "pane.send_input",
            params: params,
            decoding: OkResponse.self,
            priority: .interactive)
    }

    /// Renames a tab. Best-effort at launch sites: the reply is `tab_info`
    /// (probed live against herdr 0.9), so a cosmetic rename must never fail
    /// a start that already succeeded.
    package func renameTab(_ params: TabRenameParams) async throws -> TabInfoResponse {
        try await request(
            method: "tab.rename",
            params: params,
            decoding: TabInfoResponse.self)
    }

    package func createShellTerminal(
        _ creation: ShellTerminalCreationRequest
    ) async throws -> ShellTerminalIdentity {
        let created = try await request(
            method: "tab.create",
            params: TabCreateParams(
                cwd: creation.cwd,
                focus: false,
                label: creation.label,
                workspaceID: creation.workspaceID),
            decoding: TabCreatedResponse.self)
        return ShellTerminalIdentity(
            paneID: created.rootPane.paneID,
            tabID: created.rootPane.tabID,
            terminalID: created.rootPane.terminalID)
    }

    package func createShellWorkspace(
        _ workspace: NewWorkspaceSpec, tabLabel: String?
    ) async throws -> ShellTerminalIdentity {
        let created = try await request(
            method: "workspace.create",
            params: WorkspaceCreateParams(
                cwd: workspace.directory,
                focus: false,
                label: workspace.label),
            decoding: WorkspaceCreatedResponse.self)
        if let tabLabel {
            // Cosmetic: the shell is already usable, so a failed rename must
            // not fail a create that succeeded.
            try? await renameTab(
                TabRenameParams(label: tabLabel, tabID: created.tab.tabID))
        }
        return ShellTerminalIdentity(
            paneID: created.rootPane.paneID,
            tabID: created.rootPane.tabID,
            terminalID: created.rootPane.terminalID)
    }

    package func startAgent(_ launch: AgentLaunchRequest) async throws -> Agent {
        let created = try await request(
            method: "tab.create",
            params: TabCreateParams(
                cwd: launch.cwd,
                env: launch.environmentParameter,
                focus: false,
                label: launch.tabLabel,
                workspaceID: launch.workspaceID),
            decoding: TabCreatedResponse.self)
        do {
            let response = try await startAgentAwaitingShell(
                launch,
                paneID: created.rootPane.paneID)
            return Agent(response.agent)
        } catch let error as HerdrAPIError {
            try? await closePane(PaneTarget(paneID: created.rootPane.paneID))
            throw error
        }
    }

    package func startAgentInNewWorktree(
        _ launch: AgentLaunchRequest,
        worktree: WorktreeSpec
    ) async throws -> Agent {
        let created = try await request(
            method: "worktree.create",
            params: WorktreeCreateParams(
                base: worktree.base,
                branch: worktree.branch,
                cwd: worktree.sourceDirectory,
                focus: false,
                label: worktree.branch,
                workspaceID: worktree.sourceDirectory == nil ? launch.workspaceID : nil),
            decoding: WorktreeCreatedResponse.self)
        do {
            let agent: Agent
            if launch.environmentParameter != nil {
                agent = try await startAgentInEnvironmentTab(launch, worktree: created)
            } else {
                let response = try await startAgentAwaitingShell(
                    launch,
                    paneID: created.rootPane.paneID)
                if let tabLabel = launch.tabLabel {
                    // A cosmetic rename must not fail an Agent that already started.
                    try? await renameTab(
                        TabRenameParams(label: tabLabel, tabID: created.tab.tabID))
                }
                agent = Agent(response.agent)
            }
            if worktree.branch == nil,
                let branch = created.worktree.branch,
                created.workspace.label != branch
            {
                // A server-generated `worktree/<name>` branch arrives in the
                // reply while herdr slugs the default workspace label; match it.
                try? await renameWorkspace(
                    WorkspaceRenameParams(
                        label: branch,
                        workspaceID: created.workspace.workspaceID))
            }
            return agent
        } catch let error as HerdrAPIError {
            try? await removeCreatedWorktree(workspaceID: created.workspace.workspaceID)
            throw error
        }
    }

    package func startAgentInNewWorkspace(
        _ launch: AgentLaunchRequest,
        workspace: NewWorkspaceSpec
    ) async throws -> Agent {
        let created = try await request(
            method: "workspace.create",
            params: WorkspaceCreateParams(
                cwd: workspace.directory,
                env: launch.environmentParameter,
                focus: false,
                label: workspace.label),
            decoding: WorkspaceCreatedResponse.self)
        do {
            let response = try await startAgentAwaitingShell(
                launch,
                paneID: created.rootPane.paneID)
            if let tabLabel = launch.tabLabel {
                // A cosmetic rename must not fail an Agent that already started.
                try? await renameTab(
                    TabRenameParams(label: tabLabel, tabID: created.tab.tabID))
            }
            return Agent(response.agent)
        } catch let error as HerdrAPIError {
            try? await closeCreatedWorkspace(workspaceID: created.workspace.workspaceID)
            throw error
        }
    }

    package func listWorktrees(forWorkspaceID workspaceID: String) async throws -> WorktreeListResponse {
        try await request(
            method: "worktree.list",
            params: WorktreeListParams(workspaceID: workspaceID),
            decoding: WorktreeListResponse.self,
            priority: .background)
    }

    package func removeWorktree(
        _ removal: WorktreeRemovalRequest,
        authorize: @escaping @Sendable (WorktreeRemovalRequest) async throws -> Void,
        onDispatched: @escaping @Sendable (WorktreeRemovalRequest) async -> Void
    ) async throws -> WorktreeRemovedResponse {
        try await request(
            method: "worktree.remove",
            params: WorktreeRemoveParams(
                workspaceID: removal.identity.workspaceID,
                force: false),
            decoding: WorktreeRemovedResponse.self,
            beforeDispatch: { try await authorize(removal) },
            onDispatched: { await onDispatched(removal) })
    }

    /// `worktree.create` takes no `env`, and its root pane's shell already
    /// runs without it. A launch with an environment opens its own tab in
    /// the new worktree Workspace, starts there, then closes the bare root
    /// pane so the Workspace holds only the Agent. A refused start reaches
    /// the caller, which removes the whole worktree.
    private func startAgentInEnvironmentTab(
        _ launch: AgentLaunchRequest, worktree created: WorktreeCreatedResponse
    ) async throws -> Agent {
        let tab = try await request(
            method: "tab.create",
            params: TabCreateParams(
                env: launch.environmentParameter,
                focus: false,
                label: launch.tabLabel,
                workspaceID: created.workspace.workspaceID),
            decoding: TabCreatedResponse.self)
        let response = try await startAgentAwaitingShell(launch, paneID: tab.rootPane.paneID)
        // Cosmetic: the Agent already runs, so a failed close only leaves an
        // idle shell tab beside it.
        try? await closePane(PaneTarget(paneID: created.rootPane.paneID))
        return Agent(response.agent)
    }

    private func removeCreatedWorktree(workspaceID: String) async throws {
        _ = try await request(
            method: "worktree.remove",
            params: WorktreeRemoveParams(workspaceID: workspaceID),
            decoding: WorktreeRemovedResponse.self)
    }

    private func closeCreatedWorkspace(workspaceID: String) async throws {
        _ = try await request(
            method: "workspace.close",
            params: WorkspaceCloseParams(workspaceID: workspaceID),
            decoding: OkResponse.self)
    }

    /// Starts the agent in a fresh pane, resending the same request while
    /// herdr answers that the pane's shell is not ready for it yet: busy
    /// while a startup command runs, or, on a macOS Host, a launch line too
    /// long for the terminal before the shell's line editor starts. Both
    /// refusals share one budget, and the last one surfaces unchanged when
    /// it runs out, so the caller still removes what it created.
    private func startAgentAwaitingShell(
        _ launch: AgentLaunchRequest,
        paneID: String
    ) async throws -> AgentStartedResponse {
        let params = AgentStartParams(
            kind: launch.kind,
            name: launch.name,
            paneID: paneID,
            args: launch.arguments.isEmpty ? nil : launch.arguments)
        let deadline = ContinuousClock.now + Self.shellReadinessBudget
        while true {
            do {
                return try await request(
                    method: "agent.start",
                    params: params,
                    decoding: AgentStartedResponse.self)
            } catch let error as HerdrAPIError where Self.isShellReadinessRefusal(error) {
                guard ContinuousClock.now + Self.shellReadinessRetryDelay < deadline else {
                    throw error
                }
                try await Task.sleep(for: Self.shellReadinessRetryDelay)
            }
        }
    }

    private static let shellReadinessBudget: Duration = .seconds(10)
    private static let shellReadinessRetryDelay: Duration = .milliseconds(500)

    /// Whether an `agent.start` refusal means the fresh pane's shell is not
    /// ready for the launch yet, so the same request is worth resending: herdr
    /// answers `agent_pane_busy` while a startup command holds the pane's
    /// foreground, and herdr 0.9.4 on macOS refuses a launch line longer than
    /// the terminal's canonical input limit until the shell's line editor
    /// starts (`HerdrAPIError.isCanonicalModeRefusal`). Every other
    /// `agent_start_input_failed` message is final.
    package static func isShellReadinessRefusal(_ error: HerdrAPIError) -> Bool {
        error.code == "agent_pane_busy" || error.isCanonicalModeRefusal
    }

    package func closePane(_ params: PaneTarget) async throws {
        _ = try await request(
            method: "pane.close",
            params: params,
            decoding: OkResponse.self)
    }

    /// Closes a Tab (`tab.close`): the Console row's swipe-to-close action.
    /// herdr closes the workspace server-side when this was its last tab; no
    /// compensation call is needed here.
    package func closeTab(_ params: TabTarget) async throws {
        _ = try await request(
            method: "tab.close",
            params: params,
            decoding: OkResponse.self)
    }

    package func movePane(_ params: PaneMoveParams) async throws -> PaneMoveResponse {
        try await request(
            method: "pane.move",
            params: params,
            decoding: PaneMoveResponse.self)
    }

    package func focusAgent(_ target: AgentTarget) async throws {
        _ = try await request(
            method: "agent.focus",
            params: target,
            decoding: AgentInfoResponse.self,
            priority: .interactive)
    }

    package func renameAgent(_ params: AgentRenameParams) async throws {
        _ = try await request(
            method: "agent.rename",
            params: params,
            decoding: AgentInfoResponse.self)
    }

    package func renameWorkspace(_ params: WorkspaceRenameParams) async throws {
        _ = try await request(
            method: "workspace.rename",
            params: params,
            decoding: WorkspaceInfoResponse.self)
    }

    package func reportPaneMetadata(_ params: PaneReportMetadataParams) async throws {
        _ = try await request(
            method: "pane.report_metadata",
            params: params,
            decoding: OkResponse.self)
    }

    // MARK: Notification plugin files

    package static let notificationRegistrationFileName = "notifications.json"
    package static let notificationConfigFileName = "notify.json"
    package static let sidebarLayoutFileName = "sidebar.json"

    package func readNotificationRegistration() async throws -> Data? {
        try await readPluginConfigFile(named: Self.notificationRegistrationFileName)
    }

    package func replaceNotificationRegistration(_ contents: Data) async throws {
        try await replacePluginConfigFile(
            named: Self.notificationRegistrationFileName,
            contents: contents)
    }

    package func readNotificationConfig() async throws -> Data? {
        try await readPluginConfigFile(named: Self.notificationConfigFileName)
    }

    package func replaceNotificationConfig(_ contents: Data) async throws {
        try await replacePluginConfigFile(
            named: Self.notificationConfigFileName,
            contents: contents)
    }

    package func readSidebarLayout() async throws -> Data? {
        try await readPluginConfigFile(named: Self.sidebarLayoutFileName, enforcesPermissions: false)
    }

    package func readUsageAccountFile() async throws -> Data? {
        try await readPluginConfigFile(named: UsageAccountFile.fileName, enforcesPermissions: false)
    }

    package func replaceUsageAccountFile(_ contents: Data) async throws {
        try await replacePluginConfigFile(named: UsageAccountFile.fileName, contents: contents)
    }

    private func readPluginConfigFile(named name: String, enforcesPermissions: Bool = true) async throws -> Data? {
        try await withNotificationFileRequestDeadline {
            guard await self.notificationConnectionIsAvailable() else {
                throw NotificationRegistrationError.readFailed(
                    detail: String(localized: "The SSH connection is unavailable."))
            }
            let directory = try await self.notificationPluginConfigDirectory()
            let path = "\(directory)/\(name)"
            let operationID = UUID()
            return try await self.performNotificationFileRead(
                at: path,
                configDirectory: directory,
                enforcesPermissions: enforcesPermissions,
                operationID: operationID)
        }
    }

    private func replacePluginConfigFile(named name: String, contents: Data) async throws {
        try await withNotificationFileRequestDeadline {
            guard await self.notificationConnectionIsAvailable() else {
                throw NotificationRegistrationError.writeFailed(
                    detail: String(localized: "The SSH connection is unavailable."))
            }
            let directory = try await self.notificationPluginConfigDirectory()
            let path = "\(directory)/\(name)"
            let operationID = UUID()
            try await self.performNotificationFileReplace(
                contents,
                at: path,
                configDirectory: directory,
                operationID: operationID)
        }
    }

    private func notificationConnectionIsAvailable() async -> Bool {
        guard connected else { return false }
        return await connection.isConnected
    }

    private func performNotificationFileRead(
        at path: String,
        configDirectory: String,
        enforcesPermissions: Bool = true,
        operationID: UUID
    ) async throws -> Data? {
        let poolID: UInt64
        let sftp: SSHSFTPClient
        do {
            (poolID, sftp) = try await acquireSessionFileClient()
        } catch {
            try Self.notificationReadError(error)
        }
        pooledNotificationFileOperations.insert(operationID)

        do {
            try Task.checkCancellation()
            if enforcesPermissions {
                try await enforceNotificationPermissions(
                    0o700,
                    at: configDirectory,
                    over: sftp)
            }
            let contents = try await sftp.readFileIfPresent(
                at: path,
                timeout: requestTimeout)
            if enforcesPermissions, contents != nil {
                try await enforceNotificationPermissions(0o600, at: path, over: sftp)
            }
            pooledNotificationFileOperations.remove(operationID)
            await finishSessionFileRead(id: poolID, retiresChannel: false)
            return contents
        } catch {
            pooledNotificationFileOperations.remove(operationID)
            let retiresChannel = Self.retiresNotificationSFTPChannel(for: error)
            await finishSessionFileRead(id: poolID, retiresChannel: retiresChannel)
            if !(await connection.isConnected) { connected = false }
            try Self.notificationReadError(error)
        }
    }

    /// `configDirectory` is made private first, when there is one to make so.
    private func performNotificationFileReplace(
        _ contents: Data,
        at path: String,
        configDirectory: String?,
        operationID: UUID,
        enforcesPermissions: Bool = true
    ) async throws {
        let poolID: UInt64
        let sftp: SSHSFTPClient
        do {
            (poolID, sftp) = try await acquireSessionFileClient()
        } catch {
            try Self.notificationWriteError(error)
        }
        pooledNotificationFileOperations.insert(operationID)
        let currentTemporaryPath = "\(path)\(HostHelperScript.temporarySuffix)\(UUID().uuidString.lowercased())"
        var temporaryPath: String? = currentTemporaryPath
        notificationTemporaryPaths[operationID] = temporaryPath

        do {
            try Task.checkCancellation()
            if enforcesPermissions, let configDirectory {
                try await enforceNotificationPermissions(
                    0o700,
                    at: configDirectory,
                    over: sftp)
            }
            let file = try await sftp.openFileForWriting(
                at: currentTemporaryPath,
                permissions: 0o600,
                timeout: requestTimeout)
            do {
                if enforcesPermissions {
                    try await enforceNotificationPermissions(
                        0o600,
                        at: currentTemporaryPath,
                        over: sftp)
                }
                if !contents.isEmpty {
                    try await file.write(contents, timeout: requestTimeout)
                }
                try await file.close(timeout: requestTimeout)
            } catch {
                try? await file.close(timeout: .seconds(2))
                throw error
            }

            let temporaryAttributes = try await sftp.attributes(
                at: currentTemporaryPath,
                timeout: requestTimeout)
            guard
                temporaryAttributes.size == UInt64(contents.count),
                !enforcesPermissions || temporaryAttributes.permissions == 0o600
            else {
                throw NotificationRegistrationError.writeFailed(
                    detail: String(localized: "The private temporary file failed verification."))
            }
            try Task.checkCancellation()
            try await sftp.renameFileAtomically(
                from: currentTemporaryPath,
                to: path,
                timeout: requestTimeout)
            temporaryPath = nil
            notificationTemporaryPaths[operationID] = nil
            pooledNotificationFileOperations.remove(operationID)
            await finishSessionFileRead(id: poolID, retiresChannel: false)
        } catch {
            let operationError = error
            var compensationFailed = false
            if let temporaryPath {
                do {
                    try await removeNotificationTemporaryFile(
                        at: temporaryPath,
                        over: sftp)
                } catch {
                    compensationFailed = true
                }
            }
            notificationTemporaryPaths[operationID] = nil
            pooledNotificationFileOperations.remove(operationID)
            let retiresChannel =
                compensationFailed || Self.retiresNotificationSFTPChannel(for: operationError)
            await finishSessionFileRead(id: poolID, retiresChannel: retiresChannel)
            if !(await connection.isConnected) { connected = false }
            if compensationFailed {
                throw NotificationRegistrationError.writeFailed(
                    detail: String(localized: "The incomplete temporary file could not be removed safely."))
            }
            try Self.notificationWriteError(operationError)
        }
    }

    // MARK: Harness configuration files

    /// SFTP has no compare-and-swap, so this reads the file twice, once before it
    /// writes anything and again just before the rename, in the file's own
    /// directory. A change in the one round trip after that second read can still
    /// be lost; a file changed any earlier than that is refused.
    package func replaceHostTextFile(path: String, expected: Data?, contents: Data?) async throws {
        guard RemoteFilePath.isAcceptable(path) else {
            throw TransportError.invalidDirectoryPath(path: path)
        }
        let onWindows = try await hostFileEnvironment().isWindows
        if !(readsChatFilesOnWindows && onWindows) {
            try await requirePOSIXHost(feature: String(localized: "Editing Host files"))
        }
        do {
            try await withNotificationFileRequestDeadline {
                guard await self.notificationConnectionIsAvailable() else {
                    throw TransportError.sshUnreachable(detail: String(localized: "The SSH connection is unavailable."))
                }
                let operationID = UUID()
                try await self.channelAdmission.withChannel(.ordinarySession) {
                    try await self.performHostTextFileReplace(
                        path: path, expected: expected, contents: contents, operationID: operationID,
                        keepsPermissions: !onWindows)
                }
            }
        } catch let refusal as HostTextFileError {
            throw refusal
        } catch {
            throw await mapHostFileError(error).0
        }
    }

    /// On a POSIX Host, over one bounded exec, the Helper's own tested steps. SFTP's
    /// mkdir and rmdir can't tell a folder that is there, or holds something, from any
    /// other refusal.
    package func createHostFolder(path: String) async throws {
        if readsChatFilesOnWindows, isWindowsHost { return try await makeDirectories(at: path) }
        try await runHostFolderStep(.makeFolders([path], privateFolder: path), path: path)
    }

    package func removeEmptyHostFolder(path: String) async throws {
        if readsChatFilesOnWindows, isWindowsHost, let folder = WindowsStagePath.windowsPath(fromSFTP: path) {
            _ = try await runWindowsCommand(
                PowerShellCommand.encoded(
                    "try { [IO.Directory]::Delete(\(PowerShellCommand.literal(folder))) } catch { }"),
                for: .checkoutRead)
            return
        }
        try await runHostFolderStep(.removeEmptyFolders([path]), path: path)
    }

    private func runHostFolderStep(_ step: HostHelperScript.Step, path: String) async throws {
        guard RemoteFilePath.isAcceptable(path) else {
            throw TransportError.invalidDirectoryPath(path: path)
        }
        try await requirePOSIXHost(feature: String(localized: "Editing Host files"))
        let result = try await runHostHelperScript(HostHelperScript(step, nonce: HostProcessReader.makeNonce()))
        guard result.exitStatus == 0 else {
            throw TransportError.malformedResponse(String(localized: "The Host refused to change the folder \(path)."))
        }
    }

    private func performHostTextFileReplace(
        path: String, expected: Data?, contents: Data?, operationID: UUID, keepsPermissions: Bool
    ) async throws {
        let sftp = try await openSFTP()
        notificationFileClients[operationID] = sftp
        var temporaryPath: String?
        do {
            // A link stays a link: its target is what changes.
            let target = try await sftp.canonicalPath(path, timeout: requestTimeout)
            try await requireFile(at: target, holds: expected, over: sftp)
            if let contents {
                let permissions: UInt32 =
                    if expected == nil {
                        0o600
                    } else {
                        (try await sftp.attributes(at: target, timeout: requestTimeout).permissions ?? 0o600)
                            & 0o7777
                    }
                let temporary = "\(target).heeler-\(UUID().uuidString.lowercased())"
                temporaryPath = temporary
                notificationTemporaryPaths[operationID] = temporary
                let file = try await sftp.openFileForWriting(
                    at: temporary, permissions: 0o600, timeout: requestTimeout)
                do {
                    if !contents.isEmpty {
                        try await file.write(contents, timeout: requestTimeout)
                    }
                    try await file.close(timeout: requestTimeout)
                } catch {
                    try? await file.close(timeout: .seconds(2))
                    throw error
                }
                if keepsPermissions {
                    try await sftp.setPermissions(permissions, at: temporary, timeout: requestTimeout)
                }
                let written = try await sftp.attributes(at: temporary, timeout: requestTimeout)
                guard written.size == UInt64(contents.count) else {
                    throw TransportError.malformedResponse(String(localized: "The written file failed verification."))
                }
                try await requireFile(at: target, holds: expected, over: sftp)
                try Task.checkCancellation()
                try await sftp.renameFileAtomically(
                    from: temporary, to: target, timeout: requestTimeout)
                temporaryPath = nil
            } else {
                try Task.checkCancellation()
                try await sftp.removeFile(at: target, timeout: requestTimeout)
            }
            notificationTemporaryPaths[operationID] = nil
            notificationFileClients[operationID] = nil
            try? await sftp.close(timeout: .seconds(2))
        } catch {
            if let temporaryPath {
                try? await removeNotificationTemporaryFile(at: temporaryPath, over: sftp)
            }
            notificationTemporaryPaths[operationID] = nil
            notificationFileClients[operationID] = nil
            try? await sftp.close(timeout: .seconds(2))
            throw error
        }
    }

    /// Compares sizes first, so a file that grew past what was read is not fetched.
    private func requireFile(
        at path: String, holds expected: Data?, over sftp: SSHSFTPClient
    ) async throws {
        let status = try await sftp.fileStatus(at: path, timeout: requestTimeout)
        guard let status else {
            guard expected == nil else { throw HostTextFileError.changedSinceRead }
            return
        }
        guard let expected, status.size == UInt64(expected.count),
            try await sftp.readFileIfPresent(at: path, timeout: requestTimeout) == expected
        else { throw HostTextFileError.changedSinceRead }
    }

    private func enforceNotificationPermissions(
        _ permissions: UInt32,
        at path: String,
        over sftp: SSHSFTPClient
    ) async throws {
        let initial = try await sftp.attributes(at: path, timeout: requestTimeout)
        if initial.permissions == permissions { return }
        try await sftp.setPermissions(permissions, at: path, timeout: requestTimeout)
        let attributes = try await sftp.attributes(at: path, timeout: requestTimeout)
        guard attributes.permissions == permissions else {
            throw HeelerSSHNotificationFileError.permissionVerificationFailed
        }
    }

    private func removeNotificationTemporaryFile(
        at path: String,
        over currentSFTP: SSHSFTPClient
    ) async throws {
        try await currentSFTP.removeFileForCompensation(
            at: path,
            timeout: .seconds(2))
    }

    private func withNotificationFileRequestDeadline<T: Sendable>(
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let completion = HeelerSSHNotificationFileCompletion()
        do {
            return try await withRequestDeadline {
                do {
                    let value = try await operation()
                    await completion.finish()
                    return value
                } catch {
                    await completion.finish()
                    throw error
                }
            }
        } catch {
            await completion.wait()
            throw error
        }
    }

#if DEBUG
    /// A local-only observation: fixture tests can await resource reclamation
    /// without SSH traffic accidentally completing an abandoned close.
    package func ordinarySessionChannelCountForTesting() async -> Int {
        await channelAdmission.snapshot().ordinarySession
    }

    /// The held session-file SFTP channel, nil while none is held.
    package func sessionFileClientIDForTesting() -> UInt64? {
        sessionFilePool.currentID
    }

    package func oneShotChannelCountForTesting() async -> Int {
        await connection.oneShotRegistryCountForTesting()
    }

    package func runNextStreamLocalTimeoutHookForTesting(
        _ hook: @escaping @Sendable () async throws -> Void
    ) async {
        await connection.runNextStreamLocalTimeoutHookForTesting(hook)
    }

    package func delayNextNotificationSFTPWriteForTesting(_ delay: Duration) async {
        await connection.delayNextSFTPWriteForTesting(delay)
    }

    package func releaseNotificationSFTPWriteDelayForTesting() async {
        await connection.releaseSFTPWriteDelayForTesting()
    }

    package func holdNextOutboundWriteParkForTesting(
        _ hold: @escaping @Sendable () async -> Void
    ) async {
        await connection.holdNextOutboundWriteParkForTesting(hold)
    }

    package func holdStagingPhaseForTesting(
        _ phase: AttachmentStagingPhaseForTesting,
        _ hold: @escaping @Sendable () async -> Void
    ) {
        stagingPhaseHoldsForTesting[phase] = hold
    }

    package func notificationFileStateForTesting() async -> HeelerSSHNotificationFileStateForTesting {
        let admission = await channelAdmission.snapshot()
        return HeelerSSHNotificationFileStateForTesting(
            activeClientCount: notificationFileClients.count + pooledNotificationFileOperations.count,
            temporaryPaths: notificationTemporaryPaths.values.sorted(),
            ordinarySessionCount: admission.ordinarySession,
            connectionChannelCount: admission.connection,
            writeIsDelayed: await connection.isSFTPWriteDelayedForTesting)
    }

    package func readRemoteFileForTesting(at path: String) async throws -> Data? {
        try await channelAdmission.withChannel(.ordinarySession) {
            let sftp = try await self.openSFTP()
            do {
                let contents = try await sftp.readFileIfPresent(
                    at: path,
                    timeout: self.requestTimeout)
                try await sftp.close(timeout: .seconds(2))
                return contents
            } catch {
                try? await sftp.close(timeout: .seconds(2))
                throw error
            }
        }
    }

    package func replacePluginConfigFileForTesting(named name: String, contents: Data) async throws {
        try await replacePluginConfigFile(named: name, contents: contents)
    }
#endif

    /// Directories-only SFTP listing of one absolute Host filesystem path.
    /// Invalid paths fail before any channel opens.
    ///
    /// Each listing is a tap the user waits on. It runs on the held
    /// session-file channel Chat's reads share rather than opening and closing
    /// a channel of its own, so going from folder to folder costs one SFTP
    /// round trip, not a channel open, a subsystem start and a close. A folder
    /// that is missing or unreadable keeps the channel; a channel-level
    /// failure condemns it, as for Chat. While another caller is opening that
    /// channel without asking the Host again, it lists on a channel of its
    /// own, as it always did (`acquireSessionFileClient(forUser:)`).
    package func listDirectories(at path: String) async throws -> RemoteDirectoryListing {
        guard Self.validatedDirectoryPath(path) != nil else {
            throw TransportError.invalidDirectoryPath(path: path)
        }
        let timeout = requestTimeout
        do {
            do {
                let listed = try await runOnSessionFileClient(
                    recordingIDInto: AcquiredSessionFileClientID(), forUser: true
                ) { client in
                    ErasedSendable(try await Self.directories(at: path, over: client, timeout: timeout))
                }
                return try listed.unwrap(as: RemoteDirectoryListing.self)
            } catch is SessionFileClientOpenInOtherHands {
                return try await channelAdmission.withChannel(.ordinarySession) {
                    let sftp = try await self.openSFTP(askingAgain: true)
                    do {
                        let listing = try await Self.directories(at: path, over: sftp, timeout: timeout)
                        try? await sftp.close(timeout: .seconds(2))
                        return listing
                    } catch {
                        try? await sftp.close(timeout: .seconds(2))
                        throw error
                    }
                }
            }
        } catch let error as TransportError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if let failure = Self.directoryListingFailure(for: error, path: path) { throw failure }
            throw await mapOperationError(error)
        }
    }

    package static func remoteDirectoryListing(
        from listing: SSHSFTPDirectoryListing
    ) -> RemoteDirectoryListing {
        RemoteDirectoryListing(
            directories: listing.entries.map(\.name),
            truncated: listing.truncated,
            symbolicLinks: Set(listing.entries.lazy.filter(\.isSymbolicLink).map(\.name)))
    }

    private static func directories(
        at path: String, over client: SSHSFTPClient, timeout: Duration
    ) async throws -> RemoteDirectoryListing {
        Self.remoteDirectoryListing(from: try await client.listDirectories(at: path, timeout: timeout))
    }

    private static func directoryListingFailure(for error: any Error, path: String) -> TransportError? {
        switch error {
        case SSHError.sftpUnavailable:
            .hostFeatureUnavailable(feature: "SFTP")
        case SSHError.sftpFailure(_):
            .invalidDirectoryPath(path: path)
        case SSHError.channelFailed:
            .channelFailed(detail: String(localized: "The SFTP channel closed"))
        default:
            nil
        }
    }

    /// A validated absolute POSIX, Windows drive, or UNC path, otherwise nil.
    /// Host filesystem syntax is independent of the device's filesystem.
    package static func validatedDirectoryPath(_ path: String) -> String? {
        guard !path.isEmpty, RemoteHostPath.isAbsolute(path) else {
            return nil
        }
        return path
    }

    private func notificationPluginConfigDirectory() async throws -> String {
        try await requirePOSIXHost(feature: String(localized: "Plugin configuration and notification registration"))
        return try await notificationConfigDirectory.value {
            try await self.resolveNotificationConfigDirectory()
        }
    }

    /// The plugin list decides which plugin's directory this is, and only
    /// herdr knows where that directory is now, so both probes run on every
    /// connection. For the plugin id an earlier connection found, the
    /// config-dir probe starts beside the list instead of after it.
    private func resolveNotificationConfigDirectory() async throws -> String {
        let rememberedID = rememberedFacts?.pluginID
        async let rememberedIDDirectory = notificationConfigDirectoryIfProbed(pluginID: rememberedID)
        let listOutput = try await runNotificationPluginProbe(command: pluginListCommand)
        let pluginID: String
        do {
            pluginID = try installedNotificationPluginID(in: listOutput)
        } catch NotificationRegistrationError.pluginNotInstalled {
            // The list answered and names no enabled Heeler plugin, so the
            // next connection has no config dir to ask for beside it.
            if let rememberedID { rememberedFacts?.forget(pluginID: rememberedID) }
            throw NotificationRegistrationError.pluginNotInstalled
        }
        rememberedFacts?.remember(pluginID: pluginID)
        if pluginID == rememberedID, let directory = await rememberedIDDirectory {
            return directory
        }
        return try await probeNotificationConfigDirectory(pluginID: pluginID)
    }

    /// The config-dir probe's answer for `pluginID`, or nil without an id or
    /// on any failure, which the probe after the list then reports.
    private func notificationConfigDirectoryIfProbed(pluginID: String?) async -> String? {
        guard let pluginID else { return nil }
        return try? await probeNotificationConfigDirectory(pluginID: pluginID)
    }

    private func probeNotificationConfigDirectory(pluginID: String) async throws -> String {
        var configDirCommand = notificationConfigDirCommand
        if herdrLauncher != nil {
            // The launcher's paths follow the body's single token and may
            // contain any text, so only that first occurrence is the id.
            if let token = configDirCommand.range(
                of: SSHTransportSettings.notificationPluginIDToken)
            {
                configDirCommand.replaceSubrange(token, with: pluginID)
            }
        } else {
            configDirCommand = configDirCommand.replacingOccurrences(
                of: SSHTransportSettings.notificationPluginIDToken,
                with: pluginID)
        }
        let output = try await runNotificationPluginProbe(command: configDirCommand)
        guard
            let directory = Self.markerValue(
                in: output,
                prefix: Self.pluginConfigDirOutputPrefix),
            RemoteShellPath.isQuotableAbsolute(directory)
        else {
            throw NotificationRegistrationError.pluginProbeFailed(
                detail: String(localized: "The plugin config directory response was invalid."))
        }
        return directory
    }

    /// The id the Host's Heeler plugin is enabled under: the current id when
    /// present, else the newest legacy id. Registration targets that plugin's
    /// own config dir, so a Host still on an old plugin build keeps working.
    private func installedNotificationPluginID(in listOutput: Data) throws -> String {
        let list: NotificationPluginListEnvelope
        do {
            list = try JSONDecoder().decode(NotificationPluginListEnvelope.self, from: listOutput)
        } catch {
            throw NotificationRegistrationError.pluginProbeFailed(
                detail: String(localized: "The plugin list response was invalid."))
        }
        guard let pluginID = list.result.heelerEntry(enabledOnly: true)?.pluginID else {
            throw NotificationRegistrationError.pluginNotInstalled
        }
        return pluginID
    }

    private func invalidateHeelerPluginCache() {
        heelerPluginCacheGeneration &+= 1
        heelerPluginFetchTask = nil
    }

    package func readHeelerPlugin() async throws -> HeelerPluginInstallation? {
        try await requirePOSIXHost(feature: String(localized: "The Heeler plugin"))
        if let inFlight = heelerPluginFetchTask {
            return try await inFlight.value
        }
        let generation = heelerPluginCacheGeneration
        let task = Task<HeelerPluginInstallation?, any Error> {
            let result = try await self.request(
                method: "plugin.list",
                params: PluginListParams(),
                decoding: PluginListResult.self)
            return HeelerPluginInstallation(result)
        }
        heelerPluginFetchTask = task
        defer {
            if heelerPluginCacheGeneration == generation {
                heelerPluginFetchTask = nil
            }
        }
        return try await task.value
    }

    /// Executes an already resolved plugin installation, so one read lists
    /// plugins once. Real-SSH fixtures supply a scratch installation.
    package func readAgentUsage(
        timeZone: String, claudeLimits: Bool, codexLimits: Bool = true,
        agyLimits: Bool = true, pluginRoot: String
    ) async throws -> AgentUsageReport {
        try await readAgentUsage(
            timeZone: timeZone, claudeLimits: claudeLimits, codexLimits: codexLimits,
            agyLimits: agyLimits, forceRefresh: false, pluginRoot: pluginRoot)
    }

    package func readAgentUsage(
        timeZone: String, claudeLimits: Bool, codexLimits: Bool, agyLimits: Bool,
        forceRefresh: Bool, pluginRoot: String
    ) async throws -> AgentUsageReport {
        let nonce = UUID().uuidString
        let cachedConfigDir = await notificationConfigDirectory.cachedValue
        let script = try AgentUsageProbe.script(
            pluginRoot: pluginRoot, timeZone: timeZone, claudeLimits: claudeLimits,
            codexLimits: codexLimits, agyLimits: agyLimits, nonce: nonce, launcher: herdrLauncher,
            configDirectory: cachedConfigDir, forceRefresh: forceRefresh,
            supportsNoCodexLimits: usageLimitsOnlySupported,
            supportsRefreshFlag: usageLimitsOnlySupported)
        let result = try await runBoundedScript(
            script, feature: String(localized: "Usage"), deadline: .seconds(10), remoteSeconds: 8,
            timeoutMarkerPrefix: "__HEELER_USAGE_TIMEOUT_", timedOut: .hostFileTimedOut)
        if cachedConfigDir == nil,
            let dir = AgentUsageProbe.parseDirectory(stdout: result.stdout, nonce: nonce)
        {
            await notificationConfigDirectory.seed(dir)
        }
        return try AgentUsageProbe.parse(stdout: result.stdout, nonce: nonce)
    }

    package func readUsageLimitsSnapshot(cachedRuntimeDirectory: String?) async throws -> AgentUsageLimitsSnapshot? {
        try await requirePOSIXHost(feature: String(localized: "Usage"))
        let directory = await notificationConfigDirectory.cachedValue ?? cachedRuntimeDirectory
        guard let directory, RemoteShellPath.isQuotableAbsolute(directory) else { return nil }
        let path = "\(directory)/\(AgentUsageProbe.limitsSnapshotFileName)"
        let data: Data?
        do {
            data = try await withNotificationFileRequestDeadline {
                guard await self.notificationConnectionIsAvailable() else { return nil }
                return try await self.performNotificationFileRead(
                    at: path, configDirectory: directory, enforcesPermissions: false, operationID: UUID())
            }
        } catch {
            return nil
        }
        guard let data, let snapshot = try? AgentUsageLimitsSnapshot.decode(data) else { return nil }
        await notificationConfigDirectory.seed(directory)
        usageLimitsOnlySupported = true
        return snapshot
    }

    package func readAgentUsageLimits(
        timeZone: String, claudeLimits: Bool, codexLimits: Bool, agyLimits: Bool,
        forceRefresh: Bool, pluginRoot: String
    ) async throws -> AgentUsageLimitsSnapshot? {
        if usageLimitsOnlySupported == false { return nil }
        let nonce = UUID().uuidString
        let cachedConfigDir = await notificationConfigDirectory.cachedValue
        let script = try AgentUsageProbe.limitsScript(
            pluginRoot: pluginRoot, timeZone: timeZone, claudeLimits: claudeLimits,
            codexLimits: codexLimits, agyLimits: agyLimits, forceRefresh: forceRefresh,
            nonce: nonce, launcher: herdrLauncher,
            configDirectory: cachedConfigDir,
            skipFlagProbes: usageLimitsOnlySupported == true)
        let result = try await runBoundedScript(
            script, feature: String(localized: "Usage"), deadline: .seconds(10), remoteSeconds: 8,
            timeoutMarkerPrefix: "__HEELER_USAGE_TIMEOUT_", timedOut: .hostFileTimedOut)
        if cachedConfigDir == nil,
            let dir = AgentUsageProbe.parseDirectory(stdout: result.stdout, nonce: nonce)
        {
            await notificationConfigDirectory.seed(dir)
        }
        let snapshot = try AgentUsageProbe.parseLimits(stdout: result.stdout, nonce: nonce)
        usageLimitsOnlySupported = snapshot != nil
        return snapshot
    }

    package func cachedUsageRuntimeDirectory() async -> String? {
        await notificationConfigDirectory.cachedValue
    }

    package func runHeelerPluginStep(_ step: HeelerPluginStep) async throws {
        try await requirePOSIXHost(feature: String(localized: "Changing the Heeler plugin"))
        invalidateHeelerPluginCache()
        defer { invalidateHeelerPluginCache() }
        guard let arguments = step.herdrArguments else {
            if case .enable(let pluginID) = step {
                _ = try await request(
                    method: "plugin.enable",
                    params: PluginSetEnabledParams(pluginID: pluginID),
                    decoding: PluginEnabledResult.self)
            }
            return
        }
        let session = if case .namedSession(let name) = socketLocation { name } else { "" }
        let command = Self.heelerPluginCommand(
            arguments: arguments, session: session, launcher: herdrLauncher,
            findsNode: step == .install)
        let result = try await runExec(
            Self.cLocaleCommand(command), timeout: pluginInstallTimeout)
        try Self.checkHeelerPluginStep(
            step, result: result,
            bareCommand: HerdrCommandLine.render(session: session, arguments: arguments),
            launcher: herdrLauncher)
    }

    package func readPluginBranchVersion() async throws -> PluginVersion {
        try await requirePOSIXHost(feature: String(localized: "The Heeler plugin"))
        let result = try await runExec(
            Self.cLocaleCommand(Self.pluginBranchManifestCommand), timeout: pluginInstallTimeout)
        guard result.exitStatus == 0, result.reachedEOF,
            let version = Self.manifestVersion(String(decoding: result.stdout, as: UTF8.self))
        else {
            throw PluginBranchVersionError(
                exitStatus: result.exitStatus,
                output: String(decoding: result.stderr, as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return version
    }

    /// Prints the plugin branch's `herdr-plugin.toml`, fetched the way
    /// herdr's install fetches it (a shallow git fetch from GitHub) into a
    /// scratch repository it removes afterwards. `PATH` also covers Nix
    /// profiles, where ``NodeToolchainProbe`` can find the git herdr then
    /// uses. git never prompts, since without a terminal a prompt could only
    /// hang, and gives up on a transfer stalled below 1 KB/s for 30 s rather
    /// than spending the install's budget.
    package static var pluginBranchManifestCommand: String {
        let url = "https://github.com/\(HostSetupGuide.pluginRepository).git"
        return "/bin/sh -c 'export PATH=\"\(HerdrHostPath.extraPATH):$PATH:$HOME/.nix-profile/bin:"
            + "/nix/var/nix/profiles/default/bin:/run/current-system/sw/bin\"; "
            + "export GIT_TERMINAL_PROMPT=0; "
            + "__h_d=$(mktemp -d) || exit 1; cd \"$__h_d\" || { rm -rf \"$__h_d\"; exit 1; }; "
            + "git init -q && git -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=30 "
            + "fetch -q --depth 1 \(url) \(HostSetupGuide.pluginBranch) "
            + "&& git show FETCH_HEAD:herdr-plugin.toml; __h_s=$?; "
            + "cd / && rm -rf \"$__h_d\"; exit $__h_s'"
    }

    /// The top-level `version = "X.Y.Z"` of a plugin manifest, the line
    /// `scripts/publish-plugin.sh` reads too: tables after the first `[`
    /// header do not count.
    package static func manifestVersion(_ manifest: String) -> PluginVersion? {
        for line in manifest.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") { return nil }
            let parts = trimmed.split(separator: "=", maxSplits: 1)
            guard parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces) == "version"
            else { continue }
            let quoted = parts[1].split(separator: "\"", omittingEmptySubsequences: false)
            guard quoted.count >= 3, quoted[0].allSatisfy(\.isWhitespace) else { return nil }
            return PluginVersion(String(quoted[1]))
        }
        return nil
    }

    /// `herdr <arguments>` as a plugin step runs it: through an endpoint's
    /// launcher, else the bare `herdr` with the app's PATH prefixes. It names
    /// the Host's session, so herdr's protocol check before an install asks
    /// the server Heeler uses; a session without a server falls back to the
    /// shared registry. With `findsNode`, ``NodeToolchainProbe`` first puts
    /// the Host's Node.js on `PATH` for the plugin's `npm ci` build, for a
    /// launcher too, which herdr still runs by its path. `arguments` are
    /// literal words Heeler chose.
    package static func heelerPluginCommand(
        arguments: [String], session: String, launcher: HerdrLauncher?, findsNode: Bool
    ) -> String {
        if let launcher {
            return launcher.herdrCommand(
                arguments: arguments.joined(separator: " "),
                prelude: findsNode ? NodeToolchainProbe.script : "")
        }
        let command = HerdrCommandLine.render(session: session, arguments: arguments)
        return findsNode
            ? NodeToolchainProbe.wrappingBareHerdr(command)
            : HerdrHostPath.wrappingBareHerdr(command)
    }

    /// Throws unless `result` is a plugin step that herdr finished. Exit 127
    /// means a missing `herdr` only for the bare command, so the check sees
    /// `bareCommand`, the command before the PATH wrap.
    package static func checkHeelerPluginStep(
        _ step: HeelerPluginStep, result: SSHExecResult, bareCommand: String,
        launcher: HerdrLauncher?
    ) throws {
        if let missing = HerdrHostPath.missingBinaryError(
            exitStatus: result.exitStatus, command: bareCommand, launcher: launcher)
        {
            throw missing
        }
        guard result.exitStatus == 0, result.reachedEOF else {
            throw HeelerPluginStepError(
                step: step, exitStatus: result.exitStatus, stderr: result.stderr,
                stdout: result.stdout)
        }
    }

    private func runNotificationPluginProbe(command: String) async throws -> Data {
        do {
            let result = try await runExec(
                Self.cLocaleCommand(HerdrHostPath.wrappingBareHerdr(command)))
            if let missing = HerdrHostPath.missingBinaryError(
                exitStatus: result.exitStatus, command: command, launcher: herdrLauncher)
            {
                throw missing
            }
            guard result.exitStatus == 0, result.reachedEOF else {
                throw NotificationRegistrationError.pluginProbeFailed(
                    detail: String(localized: "The Host plugin probe failed."))
            }
            return result.stdout
        } catch TransportError.cancelled {
            throw TransportError.cancelled
        } catch TransportError.timedOut {
            throw TransportError.timedOut
        } catch TransportError.herdrBinaryNotFound {
            throw TransportError.herdrBinaryNotFound
        } catch TransportError.herdrLauncherNotFound(let path) {
            throw TransportError.herdrLauncherNotFound(path: path)
        } catch let error as NotificationRegistrationError {
            throw error
        } catch {
            throw NotificationRegistrationError.pluginProbeFailed(
                detail: String(localized: "The Host plugin probe failed."))
        }
    }

    /// `herdr plugin list --json` prints the RPC's response envelope.
    private struct NotificationPluginListEnvelope: Decodable {
        package let result: PluginListResult
    }

    private static func retiresNotificationSFTPChannel(for error: any Error) -> Bool {
        switch error {
        case SSHError.sftpFailure(let status):
            retiresSFTPChannel(forStatus: status)
        case is HeelerSSHNotificationFileError, is NotificationRegistrationError:
            false
        default:
            true
        }
    }

    private static func notificationReadError(_ error: any Error) throws -> Never {
        if isNotificationCancellation(error) { throw TransportError.cancelled }
        if isNotificationTimeout(error) { throw TransportError.timedOut }
        if let error = error as? NotificationRegistrationError { throw error }
        throw NotificationRegistrationError.readFailed(
            detail: notificationFailureDetail(error))
    }

    private static func notificationWriteError(_ error: any Error) throws -> Never {
        if isNotificationCancellation(error) { throw TransportError.cancelled }
        if isNotificationTimeout(error) { throw TransportError.timedOut }
        if let error = error as? NotificationRegistrationError { throw error }
        throw NotificationRegistrationError.writeFailed(
            detail: notificationFailureDetail(error))
    }

    private static func isNotificationCancellation(_ error: any Error) -> Bool {
        if error is CancellationError { return true }
        if error as? SSHError == .cancelled { return true }
        if error as? TransportError == .cancelled { return true }
        return false
    }

    private static func isNotificationTimeout(_ error: any Error) -> Bool {
        if error as? SSHError == .timedOut { return true }
        if error as? TransportError == .timedOut { return true }
        return false
    }

    private static func notificationFailureDetail(_ error: any Error) -> String {
        if let error = error as? SSHError,
            case .sftpFailure(let status) = error
        {
            return String(localized: "SFTP failed with status \(status).")
        }
        if error as? SSHError == .sftpUnavailable {
            return String(localized: "SFTP is unavailable.")
        }
        return String(localized: "The SSH file operation failed.")
    }

    // MARK: Attachment staging

    private struct StagingSource {
        package let fileURL: URL
        package let byteCount: Int64
        package let remoteFilename: String
    }

    package func stageImage(
        _ image: PreparedImage,
        progress: @escaping @Sendable (AttachmentStageProgress) async -> Void
    ) async throws -> StagedImage {
        guard
            image.byteCount > 0,
            image.byteCount <= Int64(ImagePreparer.maximumEncodedByteCount),
            let localSize = try? FileManager.default.attributesOfItem(
                atPath: image.fileURL.path)[.size] as? NSNumber,
            localSize.int64Value == image.byteCount
        else {
            throw AttachmentStagingError.invalidPreparedSource
        }
        let path = try await stage(
            StagingSource(
                fileURL: image.fileURL,
                byteCount: image.byteCount,
                remoteFilename: "image.\(image.format.fileExtension)"),
            progress: progress)
        return try StagedImage(path: path)
    }

    package func stageFile(
        _ file: PreparedFile,
        progress: @escaping @Sendable (AttachmentStageProgress) async -> Void
    ) async throws -> StagedFile {
        guard
            file.byteCount > 0,
            file.byteCount <= Int64(FilePreparer.maximumByteCount),
            let localSize = try? FileManager.default.attributesOfItem(
                atPath: file.fileURL.path)[.size] as? NSNumber,
            localSize.int64Value == file.byteCount
        else {
            throw AttachmentStagingError.invalidPreparedSource
        }
        let path = try await stage(
            StagingSource(
                fileURL: file.fileURL,
                byteCount: file.byteCount,
                remoteFilename: file.remoteFilename),
            progress: progress)
        return try StagedFile(path: path)
    }

    private func stage(
        _ source: StagingSource,
        progress: @escaping @Sendable (AttachmentStageProgress) async -> Void
    ) async throws -> String {
        // A Rex Host's Agent on native Windows gets its attachment over SFTP
        // alone, in the account's own temp folder (ADR 0056's update of
        // 2026-11-25): Rex has no counterpart of herdr-core's `terminal.put`,
        // and the POSIX parent command cannot run there.
        if servesRexHost || isWindowsHost {
            let isWindows = try? await hostFileEnvironment().isWindows
            if isWindowsHost || isWindows == true {
                return try await stageOnWindows(source, progress: progress)
            }
        }
        try await requirePOSIXHost(feature: String(localized: "File and image uploads"))
        guard connected, await connection.isConnected else {
            throw AttachmentStagingError.transferFailed
        }

        await progress(
            AttachmentStageProgress(transferredBytes: 0, totalBytes: source.byteCount))
        let usesDefaultParentCommand =
            stageDirectoryCommand == SSHTransportSettings.defaultStageDirectoryCommand
        let hasRemoteParentHold: Bool
#if DEBUG
        hasRemoteParentHold = stagingPhaseHoldsForTesting[.remoteParentReady] != nil
#else
        hasRemoteParentHold = false
#endif
        let parentDirectory: String
        let parentAlreadyVerified: Bool
        var preopenedSFTP: AdmittedStagingSFTPClient? = takeIdleStagingSFTPClient()
        if usesDefaultParentCommand, let cached = cachedStageParentDirectory {
            parentDirectory = cached
            parentAlreadyVerified = true
        } else if preopenedSFTP == nil, !hasRemoteParentHold {
            // Overlap the parent-directory `mktemp` exec with opening the
            // dedicated staging SFTP channel (saving ~3 RTT on first upload),
            // acquiring its `.ordinarySession` lease before `openSFTP`.
            async let parentTask = createStageParentDirectory()
            async let sftpTask: Result<AdmittedStagingSFTPClient, any Error> = {
                do { return .success(try await self.openAdmittedStagingSFTPClient()) }
                catch { return .failure(error) }
            }()
            do {
                parentDirectory = try await parentTask
            } catch {
                if case .success(let opened) = await sftpTask {
                    returnIdleStagingSFTPClient(opened)
                }
                throw error
            }
            if case .success(let opened) = await sftpTask {
                preopenedSFTP = opened
            } else if case .failure(let sftpError) = await sftpTask {
                if Task.isCancelled || sftpError is CancellationError {
                    throw AttachmentStagingError.cancelled
                }
                if let stagingError = sftpError as? AttachmentStagingError {
                    throw stagingError
                }
                if sftpError as? SSHError == .sftpUnavailable {
                    throw AttachmentStagingError.sftpUnavailable
                }
                throw AttachmentStagingError.transferFailed
            }
            parentAlreadyVerified = false
        } else {
            do {
                parentDirectory = try await createStageParentDirectory()
            } catch {
                if let preopenedSFTP {
                    returnIdleStagingSFTPClient(preopenedSFTP)
                }
                throw error
            }
            parentAlreadyVerified = false
        }
#if DEBUG
        await signalStagingPhaseForTesting(.remoteParentReady)
#endif
        let operationID = UUID()

        let sftpToUse = preopenedSFTP
        do {
            // No cancellation handler. One used to race the staging task from
            // `onCancel:`, closing the SFTP client out from under it so the
            // compensation had to open a fresh one to unlink the `.part` — and
            // that fresh open is what killed the connection on a slow link
            // (#136). Cancellation reaches the blocked write on its own:
            // `checkProgress` and the socket wait the driver parks in are both
            // cancellable, so the write unwinds and the structured compensation
            // below runs with the client it already owns. Admission is held by
            // `AdmittedStagingSFTPClient` for the entire lifetime of its SFTP
            // channel, including idle reuse.
            return try await self.performStage(
                source,
                parentDirectory: parentDirectory,
                parentAlreadyVerified: parentAlreadyVerified,
                cacheParentOnSuccess: usesDefaultParentCommand,
                preopenedSFTP: sftpToUse,
                operationID: operationID,
                progress: progress)
        } catch let error as AttachmentStagingError {
            throw error
        } catch is CancellationError {
            throw AttachmentStagingError.cancelled
        } catch {
            throw Task.isCancelled
                ? AttachmentStagingError.cancelled : AttachmentStagingError.transferFailed
        }
    }

    /// Stages `source` on a native Windows Rex Host over SFTP alone: a
    /// `heeler.<random>` folder made once per connection under
    /// `%USERPROFILE%\AppData\Local\Temp`, a `stage-<uuid>` folder in it, and
    /// the file written as `.part` and renamed, as on POSIX. Windows keeps
    /// no POSIX mode, so the folder is private by the temp folder's own ACL
    /// rather than by a mode Heeler checks. Returns the Windows path the
    /// Agent reads.
    private func stageOnWindows(
        _ source: StagingSource,
        progress: @escaping @Sendable (AttachmentStageProgress) async -> Void
    ) async throws -> String {
        guard connected, await connection.isConnected else {
            throw AttachmentStagingError.transferFailed
        }
        let home: String
        do {
            home = RemoteFilePath.windowsForSFTP(try await hostFileEnvironment().home)
        } catch {
            throw AttachmentStagingError.remoteTemporaryDirectoryFailed
        }
        guard home.hasPrefix("/"), RemoteFilePath.isAcceptable(home) else {
            throw AttachmentStagingError.remoteTemporaryDirectoryFailed
        }
        await progress(AttachmentStageProgress(transferredBytes: 0, totalBytes: source.byteCount))

        let admitted: AdmittedStagingSFTPClient
        if let idle = takeIdleStagingSFTPClient() {
            admitted = idle
        } else {
            do {
                admitted = try await openAdmittedStagingSFTPClient()
            } catch let error as AttachmentStagingError {
                throw error
            } catch is CancellationError {
                throw AttachmentStagingError.cancelled
            } catch SSHError.sftpUnavailable {
                throw AttachmentStagingError.sftpUnavailable
            } catch {
                if Task.isCancelled { throw AttachmentStagingError.cancelled }
                throw AttachmentStagingError.transferFailed
            }
        }
        let sftp = admitted.client
        let operationID = UUID()
        imageStageClients[operationID] = admitted
        let timeout = requestTimeout
        let files = WindowsStageUpload.Files(
            makeDirectory: { try await sftp.createDirectory(at: $0, permissions: 0o700, timeout: timeout) },
            write: { [self] path in
                try await streamFile(
                    at: source.fileURL, byteCount: source.byteCount, to: path, over: sftp,
                    enforcesPermissions: false, progress: progress)
            },
            size: { try await sftp.attributes(at: $0, timeout: timeout).size },
            rename: { try await sftp.renameFileAtomically(from: $0, to: $1, timeout: timeout) },
            remove: { [self] path in await bestEffortRemoveRemoteFile(at: path, over: sftp) })
        var upload = WindowsStageUpload(parent: cachedWindowsStageParentDirectory)
        do {
            let windowsPath = try await upload.stage(
                source.remoteFilename, byteCount: source.byteCount, home: home, files: files)
            cachedWindowsStageParentDirectory = upload.parent
            imageStageClients[operationID] = nil
            returnIdleStagingSFTPClient(admitted)
            return windowsPath
        } catch {
            cachedWindowsStageParentDirectory = upload.parent
            imageStageClients[operationID] = nil
            try? await sftp.close(timeout: .seconds(2))
            await admitted.lease.release()
            if Task.isCancelled || error is CancellationError { throw AttachmentStagingError.cancelled }
            if let stagingError = error as? AttachmentStagingError { throw stagingError }
            if error as? SSHError == .sftpUnavailable { throw AttachmentStagingError.sftpUnavailable }
            throw AttachmentStagingError.transferFailed
        }
    }

    private func createStageParentDirectory() async throws -> String {
        do {
            let result = try await runExec(Self.cLocaleCommand(stageDirectoryCommand), priority: .interactive)
            guard
                result.exitStatus == 0,
                result.reachedEOF,
                let directory = Self.markerValue(
                    in: result.stdout,
                    prefix: Self.stageDirectoryOutputPrefix)
            else {
                throw AttachmentStagingError.remoteTemporaryDirectoryFailed
            }
            return try StagedImage(path: "\(directory)/placeholder").fileURL
                .deletingLastPathComponent().path
        } catch let error as AttachmentStagingError {
            throw error
        } catch TransportError.cancelled {
            throw AttachmentStagingError.cancelled
        } catch {
            let connectionIsConnected = await connection.isConnected
            if !connected || !connectionIsConnected {
                throw AttachmentStagingError.transferFailed
            }
            throw AttachmentStagingError.remoteTemporaryDirectoryFailed
        }
    }

    private final class StagingSFTPOpenCoordinator: Sendable {
        private struct State: ~Copyable {
            var continuation: CheckedContinuation<SSHSFTPClient, any Error>?
            var result: Result<SSHSFTPClient, any Error>?
            var cancelled = false
        }

        enum CompletionAction {
            case resume(CheckedContinuation<SSHSFTPClient, any Error>)
            case store
            case discard(SSHSFTPClient?)
        }

        enum EntryAction {
            case resume(Result<SSHSFTPClient, any Error>)
            case cancel(hadResult: Bool, late: SSHSFTPClient?)
            case park
        }

        enum CancelAction {
            case resume(CheckedContinuation<SSHSFTPClient, any Error>)
            case discardLate(SSHSFTPClient?)
            case none
        }

        private let state = Mutex(State())

        func finish(with result: Result<SSHSFTPClient, any Error>) -> CompletionAction {
            state.withLock { s in
                if s.cancelled {
                    if case .success(let client) = result { return .discard(client) }
                    return .discard(nil)
                }
                if let continuation = s.continuation {
                    s.continuation = nil
                    return .resume(continuation)
                }
                s.result = result
                return .store
            }
        }

        func register(
            _ continuation: CheckedContinuation<SSHSFTPClient, any Error>,
            isTaskCancelled: Bool
        ) -> EntryAction {
            state.withLock { s in
                if isTaskCancelled || s.cancelled {
                    s.cancelled = true
                    if let result = s.result {
                        s.result = nil
                        if case .success(let client) = result {
                            return .cancel(hadResult: true, late: client)
                        }
                        return .cancel(hadResult: true, late: nil)
                    }
                    return .cancel(hadResult: false, late: nil)
                }
                if let result = s.result {
                    s.result = nil
                    return .resume(result)
                }
                s.continuation = continuation
                return .park
            }
        }

        func cancel() -> CancelAction {
            state.withLock { s in
                guard !s.cancelled else { return .none }
                s.cancelled = true
                if let continuation = s.continuation {
                    s.continuation = nil
                    return .resume(continuation)
                }
                if let result = s.result {
                    s.result = nil
                    if case .success(let client) = result { return .discardLate(client) }
                    return .discardLate(nil)
                }
                return .none
            }
        }
    }

    private func openAdmittedStagingSFTPClient() async throws -> AdmittedStagingSFTPClient {
        let lease = try await channelAdmission.acquire(.ordinarySession, priority: .interactive)
        let openTimeout = max(requestTimeout, Self.sessionFileOpenReclamationTimeout)
        let coordinator = StagingSFTPOpenCoordinator()
        Task {
            let result: Result<SSHSFTPClient, any Error>
            do {
                result = .success(
                    try await self.openSFTP(askingAgain: true, interactive: true, timeout: openTimeout))
            } catch {
                result = .failure(error)
            }
            switch coordinator.finish(with: result) {
            case .resume(let continuation):
                continuation.resume(with: result)
            case .store:
                break
            case .discard(let client):
                if let client {
                    try? await client.close(timeout: .seconds(2))
                }
                await lease.release()
            }
        }
        let client: SSHSFTPClient
        do {
            client = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    switch coordinator.register(continuation, isTaskCancelled: Task.isCancelled) {
                    case .resume(let result):
                        continuation.resume(with: result)
                    case .cancel(let hadResult, let late):
                        if hadResult {
                            Task {
                                if let late { try? await late.close(timeout: .seconds(2)) }
                                await lease.release()
                            }
                        }
                        continuation.resume(throwing: CancellationError())
                    case .park:
                        break
                    }
                }
            } onCancel: {
                switch coordinator.cancel() {
                case .resume(let continuation):
                    continuation.resume(throwing: CancellationError())
                case .discardLate(let late):
                    Task {
                        if let late { try? await late.close(timeout: .seconds(2)) }
                        await lease.release()
                    }
                case .none:
                    break
                }
            }
        } catch {
            if !(error is CancellationError) {
                await lease.release()
            }
            throw error
        }
        guard connected else {
            try? await client.close(timeout: .seconds(2))
            await lease.release()
            throw AttachmentStagingError.transferFailed
        }
        return AdmittedStagingSFTPClient(client: client, lease: lease)
    }

    private func takeIdleStagingSFTPClient() -> AdmittedStagingSFTPClient? {
        idleStagingSFTPTask?.cancel()
        idleStagingSFTPTask = nil
        let admitted = idleStagingSFTPClient
        idleStagingSFTPClient = nil
        return admitted
    }

    private func returnIdleStagingSFTPClient(_ admitted: AdmittedStagingSFTPClient) {
        guard connected, idleStagingSFTPClient == nil else {
            Task {
                try? await admitted.client.close(timeout: .seconds(2))
                await admitted.lease.release()
            }
            return
        }
        idleStagingSFTPClient = admitted
        idleStagingSFTPTask?.cancel()
        idleStagingSFTPTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(30))
            } catch { return }
            await self?.retireIdleStagingSFTPClient()
        }
    }

    private func retireIdleStagingSFTPClient() async {
        idleStagingSFTPTask = nil
        guard let admitted = idleStagingSFTPClient else { return }
        idleStagingSFTPClient = nil
        try? await admitted.client.close(timeout: .seconds(2))
        await admitted.lease.release()
    }

    private func performStage(
        _ source: StagingSource,
        parentDirectory: String,
        parentAlreadyVerified: Bool,
        cacheParentOnSuccess: Bool,
        preopenedSFTP: AdmittedStagingSFTPClient?,
        operationID: UUID,
        progress: @escaping @Sendable (AttachmentStageProgress) async -> Void
    ) async throws -> String {
        let admitted: AdmittedStagingSFTPClient
        if let preopenedSFTP {
            admitted = preopenedSFTP
        } else {
            do {
                admitted = try await openAdmittedStagingSFTPClient()
            } catch let error as AttachmentStagingError {
                throw error
            } catch is CancellationError {
                throw AttachmentStagingError.cancelled
            } catch SSHError.sftpUnavailable {
                throw AttachmentStagingError.sftpUnavailable
            } catch {
                if Task.isCancelled { throw AttachmentStagingError.cancelled }
                throw AttachmentStagingError.transferFailed
            }
        }
        let sftp = admitted.client
        imageStageClients[operationID] = admitted

        var resolvedParent = parentDirectory
        var stageID = UUID().uuidString.lowercased()
        var remoteDirectory = "\(resolvedParent)/stage-\(stageID)"
        var finalPath = "\(remoteDirectory)/\(source.remoteFilename)"
        var partPath: String? = "\(finalPath).part"

        do {
            if !parentAlreadyVerified {
                try await enforcePermissions(0o700, at: resolvedParent, over: sftp)
            }
            do {
                try await sftp.createDirectory(
                    at: remoteDirectory,
                    permissions: 0o700,
                    timeout: requestTimeout)
            } catch where parentAlreadyVerified {
                // The cached temporary directory may have been purged on the
                // Host; recreate it once and retry creating the stage folder.
                cachedStageParentDirectory = nil
                resolvedParent = try await createStageParentDirectory()
                stageID = UUID().uuidString.lowercased()
                remoteDirectory = "\(resolvedParent)/stage-\(stageID)"
                finalPath = "\(remoteDirectory)/\(source.remoteFilename)"
                partPath = "\(finalPath).part"
                try await enforcePermissions(0o700, at: resolvedParent, over: sftp)
                try await sftp.createDirectory(
                    at: remoteDirectory,
                    permissions: 0o700,
                    timeout: requestTimeout)
            }
            if cacheParentOnSuccess {
                cachedStageParentDirectory = resolvedParent
            }
            try await enforcePermissions(0o700, at: remoteDirectory, over: sftp)

            guard let currentPartPath = partPath else {
                throw AttachmentStagingError.transferFailed
            }
            try await streamFile(
                at: source.fileURL,
                byteCount: source.byteCount,
                to: currentPartPath,
                over: sftp,
                progress: progress)
            try Task.checkCancellation()

            let uploadedAttributes = try await sftp.attributes(
                at: currentPartPath,
                timeout: requestTimeout)
            guard uploadedAttributes.size == UInt64(source.byteCount) else {
                throw AttachmentStagingError.byteCountMismatch
            }
            guard uploadedAttributes.permissions == 0o600 else {
                throw AttachmentStagingError.permissionEnforcementFailed
            }
            try await sftp.renameFileAtomically(
                from: currentPartPath,
                to: finalPath,
                timeout: requestTimeout)
            partPath = nil
            imageStageClients[operationID] = nil
            returnIdleStagingSFTPClient(admitted)
            return finalPath
        } catch {
            imageStageClients[operationID] = nil
            if let partPath {
                await bestEffortRemoveRemoteFile(at: partPath, over: sftp)
            }
            try? await sftp.close(timeout: .seconds(2))
            await admitted.lease.release()
            if Task.isCancelled || error is CancellationError { throw AttachmentStagingError.cancelled }
            if let stagingError = error as? AttachmentStagingError {
                throw stagingError
            }
            if error as? SSHError == .sftpUnavailable {
                throw AttachmentStagingError.sftpUnavailable
            }
            throw AttachmentStagingError.transferFailed
        }
    }

    private func enforcePermissions(
        _ permissions: UInt32,
        at path: String,
        over sftp: SSHSFTPClient
    ) async throws {
        // Check current mode first so already-private directories and files
        // created under `umask 077` / `0o600` skip a redundant `SETSTAT` RTT.
        let initial = try await sftp.attributes(at: path, timeout: requestTimeout)
        if initial.permissions == permissions { return }
        try await sftp.setPermissions(permissions, at: path, timeout: requestTimeout)
        let attributes = try await sftp.attributes(at: path, timeout: requestTimeout)
        guard attributes.permissions == permissions else {
            throw AttachmentStagingError.permissionEnforcementFailed
        }
    }

    private func streamFile(
        at localURL: URL,
        byteCount: Int64,
        to remotePath: String,
        over sftp: SSHSFTPClient,
        enforcesPermissions: Bool = true,
        progress: @escaping @Sendable (AttachmentStageProgress) async -> Void
    ) async throws {
        try Task.checkCancellation()
        let chunkBytes = Self.sftpStreamReadChunkBytes
        let reader = try await Self.runOffActorCancellable {
            try LocalFileChunkReader(
                url: localURL,
                expectedByteCount: byteCount,
                chunkSize: chunkBytes)
        }
        defer { reader.close() }
        try Task.checkCancellation()

        let remoteFile = try await sftp.openFileForWriting(
            at: remotePath,
            permissions: 0o600,
            timeout: requestTimeout)
        do {
            if enforcesPermissions {
                try await enforcePermissions(0o600, at: remotePath, over: sftp)
            }
#if DEBUG
            await signalStagingPhaseForTesting(.payloadWriteReady)
#endif
            let transferred = Atomic<Int64>(0)
            try await remoteFile.writeStream(
                expectedBytes: byteCount,
                timeout: requestTimeout,
                nextChunk: {
                    try await Self.runOffActorCancellable {
                        try reader.readNextChunk()
                    }
                },
                onProgress: { written in
                    let total = transferred.add(Int64(written), ordering: .relaxed).newValue
                    await progress(AttachmentStageProgress(
                        transferredBytes: total,
                        totalBytes: byteCount))
                })
            try await remoteFile.close(timeout: requestTimeout)
        } catch {
            try? await remoteFile.close(timeout: .seconds(2))
            throw error
        }
    }

#if DEBUG
    private func signalStagingPhaseForTesting(_ phase: AttachmentStagingPhaseForTesting) async {
        guard let hold = stagingPhaseHoldsForTesting.removeValue(forKey: phase) else { return }
        await hold()
    }
#endif

    /// Unlinks one abandoned `.part` so the user's attachment bytes do not outlive
    /// the failed operation, on the SFTP client that operation already owns.
    ///
    /// Detached, because the caller is usually a cancelled task and the unlink
    /// would inherit that cancellation and skip. Never on a *fresh* client:
    /// `SessionDriver.openSFTP` invalidates the whole session when its own
    /// budget expires, deliberately — an abandoned `libssh2_sftp_init` leaves
    /// session state no later call can clean up — and a cleanup that can kill
    /// the connection is not best-effort. Opening one here on a two-second
    /// budget is what made cancelling an upload over a slow link report
    /// `.sshUnreachable` on the user's next request (#136).
    private func bestEffortRemoveRemoteFile(
        at path: String,
        over sftp: SSHSFTPClient
    ) async {
        let cleanup = Task {
            try? await sftp.removeFile(at: path, timeout: .seconds(2))
        }
        await cleanup.value
    }

    package var isConnected: Bool {
        get async {
            guard connected else { return false }
            return await connection.isConnected
        }
    }

    package func close() async throws {
        guard !closed else { return }
        closed = true
        connected = false
        await processReadCache.invalidateAll()
        invalidateHeelerPluginCache()
        invalidateHostHelperProbeCache()
        cachedStageParentDirectory = nil
        sessionFileReopenFailureCount = 0
        sessionFileReopenNotBefore = nil
        wakeSessionFileDrainWaiters()
        if let idleStaging = takeIdleStagingSFTPClient() {
            try? await idleStaging.client.close(timeout: .seconds(2))
            await idleStaging.lease.release()
        }
        if PerfTrace.isEnabled {
            let m = await connection.metrics()
            let waitMs = Double(m.operationMutexWaitNanoseconds) / 1_000_000
            let maxWaitMs = Double(m.operationMutexMaxWaitNanoseconds) / 1_000_000
            PerfTrace.event(
                "ssh.metrics",
                "tx=\(m.wireBytesSent) rx=\(m.wireBytesReceived) mutexWaits=\(m.operationMutexWaitCount) mutexWaitMs=\(String(format: "%.1f", waitMs)) mutexMaxMs=\(String(format: "%.1f", maxWaitMs))"
            )
        }
        let stagingClients = Array(imageStageClients.values)
        imageStageClients.removeAll()
        let notificationClients = Array(notificationFileClients.values)
        notificationFileClients.removeAll()
        pooledNotificationFileOperations.removeAll()
        sessionFileClientIdleRelease?.cancel()
        sessionFileClientIdleRelease = nil
        let fileReaders = sessionFilePool.drainAll()
        for staging in stagingClients {
            try? await staging.client.close(timeout: .seconds(2))
            await staging.lease.release()
        }
        for sftp in notificationClients {
            try? await sftp.close(timeout: .seconds(2))
        }
        for reader in fileReaders {
            try? await reader.client.close(timeout: .seconds(2))
            await reader.lease.release()
        }
        do {
            try await connection.close(timeout: .seconds(2))
        } catch {
            throw await mapOperationError(error)
        }
    }

    package func abandon() async {
        guard !closed else { return }
        closed = true
        connected = false
        await processReadCache.invalidateAll()
        invalidateHeelerPluginCache()
        invalidateHostHelperProbeCache()
        cachedStageParentDirectory = nil
        sessionFileReopenFailureCount = 0
        sessionFileReopenNotBefore = nil
        wakeSessionFileDrainWaiters()
        if let idleStaging = takeIdleStagingSFTPClient() {
            await idleStaging.lease.release()
        }
        let stagingClients = Array(imageStageClients.values)
        imageStageClients.removeAll()
        notificationFileClients.removeAll()
        pooledNotificationFileOperations.removeAll()
        sessionFileClientIdleRelease?.cancel()
        sessionFileClientIdleRelease = nil
        let fileReaders = sessionFilePool.drainAll()
        for staging in stagingClients {
            await staging.lease.release()
        }
        for reader in fileReaders {
            await reader.lease.release()
        }
        await connection.abort()
    }

    private func request<R: Decodable & Sendable>(
        method: String,
        decoding type: R.Type,
        priority: SSHChannelAdmission.Priority = .normal
    ) async throws -> R {
        try await request(
            method: method,
            params: HerdrWire.EmptyParams(),
            decoding: type,
            priority: priority)
    }

    private func request<P: Encodable & Sendable, R: Decodable & Sendable>(
        method: String,
        params: P,
        decoding type: R.Type,
        beforeDispatch: (@Sendable () async throws -> Void)? = nil,
        onDispatched: (@Sendable () async -> Void)? = nil,
        timeout: Duration? = nil,
        priority: SSHChannelAdmission.Priority = .normal
    ) async throws -> R {
        try await withColdStartWake { rememberedHome in
            try await self.performRequest(
                method: method,
                params: params,
                decoding: type,
                beforeDispatch: beforeDispatch,
                onDispatched: onDispatched,
                timeout: timeout,
                priority: priority,
                rememberedHome: rememberedHome)
        }
    }

    private func performRequest<P: Encodable & Sendable, R: Decodable & Sendable>(
        method: String,
        params: P,
        decoding type: R.Type,
        beforeDispatch: (@Sendable () async throws -> Void)? = nil,
        onDispatched: (@Sendable () async -> Void)? = nil,
        timeout: Duration? = nil,
        priority: SSHChannelAdmission.Priority = .normal,
        rememberedHome: String?
    ) async throws -> R {
        guard connected else {
            throw TransportError.sshUnreachable(
                detail: String(localized: "The SSH connection is closed."))
        }
        let timeout = timeout ?? requestTimeout
        let effectivePriority = SSHOperationContext.effectivePriority(priority)
        let isInteractive = effectivePriority == .interactive
        let requestID = UUID().uuidString
        let line = try HerdrWire.requestLine(
            id: requestID,
            method: method,
            params: params)
        let responseLine = try await withRequestDeadline(timeout: timeout) {
            let environment = try await self.apiEnvironment(rememberedHome: rememberedHome)
            let socketPath = try environment.socketPath(for: self.socketLocation)
            if environment.isWindows {
                try await self.checkWindowsBridge()
                return try await self.channelAdmission.withChannel(.ordinarySession, priority: effectivePriority) {
                    let exec: SSHExecChannel
                    do {
                        exec = try await self.connection.openExec(
                            command: PowerShellCommand.herdr(
                                arguments: ["remote-api-bridge"], socketPath: socketPath,
                                location: self.socketLocation, streaming: true),
                            timeout: timeout,
                            interactive: isInteractive)
                    } catch { throw await self.mapOperationError(error) }
                    let channel = BootstrappedExecChannel(channel: exec)
                    do {
                        try await beforeDispatch?()
                        try await channel.write(Data(line.utf8), timeout: timeout)
                        await onDispatched?()
                        var response = Data()
                        while let chunk = try await channel.read(
                            maximumBytes: 16 * 1024, timeout: timeout)
                        {
                            response.append(chunk)
                            if let newline = response.firstIndex(of: 0x0A) {
                                let result = Data(response[...newline])
                                guard result.count <= Self.maximumResponseBytes else {
                                    throw SSHError.responseTooLarge(limit: Self.maximumResponseBytes)
                                }
                                try await channel.close(timeout: .seconds(2))
                                return result
                            }
                            guard response.count <= Self.maximumResponseBytes else {
                                throw SSHError.responseTooLarge(limit: Self.maximumResponseBytes)
                            }
                        }
                        throw TransportError.channelFailed(
                            detail: String(localized: "The Windows Herdr API bridge closed before a reply. Start the selected Herdr session on the Host."))
                    } catch {
                        try? await channel.close(timeout: .seconds(2))
                        if error is SSHError { throw await self.mapOperationError(error) }
                        throw error
                    }
                }
            }
            if method == "agent.get" || method == "pane.process_info",
                let response = try await self.batched({
                    try await $0.exchange(Data(line.utf8), socketPath: socketPath)
                })
            {
                return response
            }
            let lease = try await self.channelAdmission.acquire(
                .ordinaryForwarding,
                priority: effectivePriority)
            do {
                return try await self.connection.exchangeStreamLocal(
                    socketPath: socketPath,
                    request: Data(line.utf8),
                    maximumResponseBytes: Self.maximumResponseBytes,
                    timeout: timeout + Self.streamLocalSettleMargin,
                    interactive: isInteractive,
                    beforeRequestWrite: beforeDispatch,
                    onRequestWritten: onDispatched,
                    onChannelClosed: { await lease.release() })
            } catch SSHError.streamLocalOpenFailed {
                await lease.release()
                throw try await self.classifyStreamLocalOpenFailure(
                    socketPath: socketPath)
            } catch let error as SSHError {
                await lease.release()
                throw await self.mapOperationError(error)
            } catch {
                await lease.release()
                throw error
            }
        }
        return try HerdrWire.decodeResult(
            type,
            fromResponseLine: responseLine,
            requestID: requestID)
    }

    /// Runs `operation` once with the home an earlier connection read, if
    /// this connection has read none and its socket is home-relative, and
    /// confirms that home when it succeeds; then wakes a stopped server. The
    /// operation builds its socket path from exactly the home it is given.
    private func withColdStartWake<T: Sendable>(
        _ operation: @escaping @Sendable (_ rememberedHome: String?) async throws -> T
    ) async throws -> T {
        let erased = try await withColdStartWakeErased { rememberedHome in
            ErasedSendable(try await operation(rememberedHome))
        }
        return try erased.unwrap(as: T.self)
    }

    @inline(never)
    private func withColdStartWakeErased(
        _ operation: @escaping @Sendable (_ rememberedHome: String?) async throws -> ErasedSendable
    ) async throws -> ErasedSendable {
        let remembered = await rememberedHome()
        do {
            let result = try await operation(remembered?.path)
            if let remembered { await confirmRememberedHome(remembered) }
            return result
        } catch {
            // A socket missing under a remembered home may only mean the home
            // moved: read it again before waking anything at the old path.
            if let remembered, Self.missesSocket(error),
                try await rememberedHomeMoved(from: remembered)
            {
                return try await withColdStartWakeErased(operation)
            }
            guard case TransportError.streamLocalOpenFailed(let path) = error else { throw error }
            do {
                try await wakeServer(socketPath: path)
            } catch TransportError.cancelled {
                throw TransportError.cancelled
            } catch TransportError.timedOut {
                throw TransportError.timedOut
            } catch {
                throw TransportError.streamLocalOpenFailed(path: path)
            }
            return try await operation(nil)
        }
    }

    private func wakeServer(socketPath: String) async throws {
        try await withRequestDeadline {
            try await self.wake.value {
                let command = try Self.wakeExecCommand(
                    wakeCommand: self.wakeCommand,
                    socketPath: socketPath,
                    socketLocation: self.socketLocation,
                    launcher: self.herdrLauncher)
                let result = try await self.runExec(command)
                guard result.exitStatus == 0, result.reachedEOF else {
                    throw TransportError.channelFailed(
                        detail: String(localized: "herdr wake command failed: \(Self.preview(result.stderr))"))
                }
            }
        }
    }

    private func classifyStreamLocalOpenFailure(
        socketPath: String
    ) async throws -> TransportError {
        guard let quotedPath = RemoteShellPath.quotedAbsolute(socketPath) else {
            return .socketNotFound(path: socketPath)
        }
        do {
            let result = try await runExec(
                "/bin/sh -c 'test -S \"$1\"' heeler \(quotedPath)")
            if result.exitStatus == 1 {
                return .socketNotFound(path: socketPath)
            }
            return .streamLocalOpenFailed(path: socketPath)
        } catch TransportError.cancelled {
            throw TransportError.cancelled
        } catch TransportError.timedOut {
            throw TransportError.timedOut
        } catch {
            return .streamLocalOpenFailed(path: socketPath)
        }
    }

    private func resolvedSocketPath() async throws -> String {
        try await apiEnvironment().socketPath(for: socketLocation)
    }

    /// A pre-resolved Unix endpoint never needed HOME. Preserve that contract
    /// while native Windows endpoints still discover their platform once.
    /// `rememberedHome` comes only from `withColdStartWake`, which confirms
    /// it or reads the home again, so only its operations start from one.
    private func apiEnvironment(rememberedHome: String? = nil) async throws -> RemoteHostEnvironment {
        if case .absolutePath(let path) = socketLocation,
            path.hasPrefix("/"),
            connection.serverIdentification?.contains("Windows") != true
        {
            return .posix(home: "/")
        }
        if let rememberedHome {
            return .posix(home: rememberedHome)
        }
        let environment = try await remoteEnvironment()
        if environment.isWindows { try refuseHerdrEndpointOnWindows() }
        return environment
    }

    /// A herdr endpoint is a POSIX contract (ADR 0023): its launcher runs
    /// under `/bin/sh`. A native Windows Host refuses it outright rather than
    /// reaching for `herdr.exe` or a Windows socket path.
    private func refuseHerdrEndpointOnWindows() throws {
        guard herdrLauncher != nil else { return }
        throw TransportError.hostFeatureUnavailable(
            feature: String(localized: "A Herdr endpoint from a Pairing Code is supported only on macOS and Linux Hosts"))
    }

    package nonisolated var isLikelyNativeWindows: Bool {
        connection.serverIdentification?.contains("Windows") == true
    }

    private static func missesSocket(_ error: any Error) -> Bool {
        switch error {
        case TransportError.socketNotFound, TransportError.streamLocalOpenFailed: true
        default: false
        }
    }

    /// The socket answered under the remembered home, so it is this
    /// connection's home for every reader, as if it had been probed, until
    /// `homeMovedSinceRemembered` reads the Host's own.
    private func confirmRememberedHome(_ home: RememberedHostFacts.RememberedHome) async {
        guard await rememberedHome()?.path == home.path else { return }
        seededEnvironment = .posix(home: home.path)
        unreadRememberedHome = home.path
    }

    package func homeMovedSinceRemembered() async -> Bool {
        guard let remembered = unreadRememberedHome else { return false }
        unreadRememberedHome = nil
        guard let home = try? await readPOSIXHome(priority: .background), home != remembered else {
            return false
        }
        seededEnvironment = .posix(home: home)
        return true
    }

    /// Reads the Host's environment again in place of a remembered home whose
    /// socket was missing, and says whether the answer differs.
    private func rememberedHomeMoved(from remembered: RememberedHostFacts.RememberedHome) async throws -> Bool {
        rememberedFacts?.forget(remembered)
        return try await remoteEnvironment() != .posix(home: remembered.path)
    }

    /// The home an earlier connection read, while this one has read none and
    /// its socket path is built from HOME.
    private func rememberedHome() async -> RememberedHostFacts.RememberedHome? {
        if case .absolutePath = socketLocation { return nil }
        guard seededEnvironment == nil, await environment.cachedValue == nil, !isWindowsHost,
            let home = rememberedFacts?.rememberedHome, RemoteShellPath.isQuotableAbsolute(home.path)
        else { return nil }
        return home
    }

    package func seedPOSIXHome(_ home: String) async {
        guard !isWindowsHost, RemoteShellPath.isQuotableAbsolute(home) else { return }
        seededEnvironment = .posix(home: home)
    }

    package func remoteHomeDirectory() async throws -> String {
        try await remoteEnvironment().home
    }

    private func remoteEnvironment() async throws -> RemoteHostEnvironment {
        if let seededEnvironment {
            return seededEnvironment
        }
        return try await withRequestDeadline {
            try await self.environment.value {
                if let seededEnvironment = await self.seededEnvironment {
                    return seededEnvironment
                }
                if self.connection.serverIdentification?.contains("Windows") != true,
                    let home = try await self.readPOSIXHome(priority: .interactive)
                {
                    return .posix(home: home)
                }
                let windows = try await self.runExec(
                    RemoteHostEnvironment.windowsProbe,
                    priority: .interactive)
                guard windows.exitStatus == 0,
                    let environment = RemoteHostEnvironment.windows(from: windows.stdout)
                else {
                    throw TransportError.homeDirectoryUnresolvable(
                        detail: String(localized: "Neither the POSIX home probe nor the native Windows USERPROFILE probe returned an absolute path."))
                }
                await self.configureWindowsHost()
                return environment
            }
        }
    }

    private func readPOSIXHome(priority: SSHChannelAdmission.Priority) async throws -> String? {
        let result = try await runExec(Self.cLocaleCommand(homeCommand), priority: priority)
        guard result.exitStatus == 0,
            let home = Self.markerValue(in: result.stdout, prefix: Self.homeOutputPrefix),
            RemoteShellPath.isQuotableAbsolute(home)
        else { return nil }
        rememberedFacts?.remember(home: home)
        return home
    }

    private var isWindowsHost: Bool {
        detectedWindows || connection.serverIdentification?.contains("Windows") == true
    }

    package func configureWindowsHost() async {
        detectedWindows = true
        await channelAdmission.useWindowsSessionBudget()
    }

    /// Offline Unix CLI commands do not need HOME or a live herdr endpoint.
    private func hostCommandEnvironment() async throws -> RemoteHostEnvironment {
        guard isWindowsHost else { return .posix(home: "/") }
        try refuseHerdrEndpointOnWindows()
        return try await remoteEnvironment()
    }

    private func checkWindowsBridge() async throws {
        try await windowsBridgeCheck.value {
            let result = try await self.runExec(
                PowerShellCommand.herdr(arguments: ["remote-api-bridge", "--check"]))
            if result.exitStatus == 127 { throw TransportError.herdrBinaryNotFound }
            guard result.exitStatus == 0,
                String(decoding: result.stdout, as: UTF8.self)
                    .split(whereSeparator: \.isNewline).contains("herdr-api-bridge-v1")
            else {
                throw TransportError.hostFeatureUnavailable(
                    feature: String(localized: "Native Windows connections require Herdr 0.9.3 or newer with remote-api-bridge"))
            }
        }
    }

    private func requirePOSIXHost(feature: String) async throws {
        if isWindowsHost {
            throw TransportError.hostFeatureUnavailable(
                feature: String(localized: "\(feature) is not yet supported on native Windows"))
        }
    }

    private func runHostCommand(
        _ command: String,
        priority: SSHChannelAdmission.Priority = .normal
    ) async throws -> Data {
        let effectivePriority = SSHOperationContext.effectivePriority(priority)
        do {
            return try await withRequestDeadline {
                let environment = try await self.hostCommandEnvironment()
                let invocation: String
                if environment.isWindows {
                    if command == self.sessionListCommand {
                        invocation = PowerShellCommand.herdr(
                            arguments: ["session", "list", "--json"], streaming: true)
                    } else if command == self.agentDiscoveryCommand {
                        invocation = PowerShellCommand.discovery
                    } else {
                        throw TransportError.hostFeatureUnavailable(
                            feature: String(localized: "This Host command is unavailable on native Windows"))
                    }
                } else {
                    invocation = Self.cLocaleCommand(HerdrHostPath.wrappingBareHerdr(command))
                }
                let result = try await self.runExec(
                    invocation,
                    priority: effectivePriority)
                // Only the session list runs herdr here; Agent discovery and
                // skill probes never reach the endpoint's launcher.
                if let missing = HerdrHostPath.missingBinaryError(
                    exitStatus: result.exitStatus, command: command,
                    launcher: command == self.sessionListCommand ? self.herdrLauncher : nil)
                {
                    throw missing
                }
                guard result.reachedEOF else {
                    throw TransportError.channelFailed(
                        detail: String(localized: "Host command closed before EOF"))
                }
                if environment.isWindows {
                    guard let output = PowerShellCommand.outputAfterMarker(result.stdout) else {
                        throw TransportError.channelFailed(
                            detail: String(localized: "The Windows Host command did not start"))
                    }
                    return output
                }
                return result.stdout
            }
        } catch TransportError.timedOut {
            // The SSH layer already named the phase; this names the command
            // whose request budget it was spent on (#343).
            SSHDiagnostics.note("Host command budget \(requestTimeout) expired: \(command)")
            throw TransportError.timedOut
        }
    }

    /// One directory listing: one script, one exec, a fresh nonce per request.
    package func listUntrackedDirectory(
        _ request: UntrackedDirectoryRequest
    ) async throws -> UntrackedDirectoryListing {
        let nonce = GitProbe.makeNonce()
        let result = try await runGitScript(
            GitProbe.untrackedDirectoryScript(
                topLevel: request.topLevel, directory: request.directory, nonce: nonce))
        return try GitProbe.parseUntrackedDirectory(
            stdout: result.stdout, stderr: result.stderr, nonce: nonce,
            directory: request.directory)
    }

    /// One Changes read: one script, one exec, a fresh nonce per request so
    /// stale output or repository content cannot pass for its markers.
    package func readChanges(_ request: ChangesReadRequest) async throws -> CheckoutChangesRead {
        let nonce = GitProbe.makeNonce()
        let result = try await runGitScript(
            GitProbe.changesScript(directory: request.directory, nonce: nonce))
        return try GitProbe.parseChanges(
            stdout: result.stdout, stderr: result.stderr, nonce: nonce)
    }

    /// A lazy file read uses the same bounded exec path as the Changes list.
    package func readFilePatch(_ request: FilePatchRequest) async throws -> FilePatch {
        let nonce = GitProbe.makeNonce()
        let result = try await runGitScript(GitProbe.patchScript(request, nonce: nonce))
        return try GitProbe.parsePatch(
            stdout: result.stdout, stderr: result.stderr, nonce: nonce, request: request)
    }

    package func readCommitLog(_ request: CommitLogRequest) async throws -> CommitLogPage {
        let nonce = GitProbe.makeNonce()
        let result = try await runGitScript(GitProbe.logScript(request, nonce: nonce))
        return try GitProbe.parseLog(
            stdout: result.stdout, stderr: result.stderr, nonce: nonce, request: request)
    }

    package func readCommit(_ request: CommitDetailRequest) async throws -> CommitDetail {
        let nonce = GitProbe.makeNonce()
        let result = try await runGitScript(GitProbe.commitScript(request, nonce: nonce))
        return try GitProbe.parseCommit(stdout: result.stdout, stderr: result.stderr, nonce: nonce)
    }

    /// One script, one bounded exec, however many directories it was given.
    package func checkouts(for directories: [String]) async throws -> [String: HostCheckout] {
        guard !GitProbe.checkoutRootDirectories(directories).isEmpty else { return [:] }
        let nonce = GitProbe.makeNonce()
        let result = try await runGitScript(
            GitProbe.checkoutRootsScript(directories: directories, nonce: nonce))
        return try GitProbe.parseCheckoutRoots(
            stdout: result.stdout, stderr: result.stderr, nonce: nonce, directories: directories)
    }

    /// A checkout takes far longer to write than a read has to answer, and the
    /// watchdog ending git partway through leaves a partial checkout behind.
    package func runGitCommand(_ command: GitCommand) async throws -> GitCommandResult {
        let nonce = GitProbe.makeNonce()
        let script = GitProbe.commandScript(command, nonce: nonce)
        let result: GitExecResult
        if command.isMutation {
            let deadline = SSHTransportSettings.defaultGitMutationTimeout
            result = try await runBoundedScript(
                script, feature: String(localized: "Worktrees"), deadline: deadline,
                remoteSeconds: max(1, deadline.components.seconds),
                timeoutMarkerPrefix: "__HEELER_GIT_TIMEOUT_", timedOut: .gitTimedOut)
        } else {
            result = try await runGitScript(script)
        }
        return try GitProbe.parseCommand(stdout: result.stdout, stderr: result.stderr, nonce: nonce)
    }

    package func exchangeAmpChat(_ request: AmpChatRequest, record: AmpPluginRecord) async throws -> AmpChatReply {
        try requireConnected()
        var input = try JSONEncoder().encode(request)
        input.append(0x0A)
        let line = input
        let timeout = requestTimeout
        let data: Data
        do {
            let lease = try await channelAdmission.acquire(
                .ordinaryForwarding,
                priority: .interactive)
            do {
                data = try await self.connection.exchangeStreamLocal(
                    socketPath: record.socket,
                    request: line,
                    maximumResponseBytes: 3 << 20,
                    timeout: timeout,
                    interactive: true,
                    onChannelClosed: { await lease.release() })
            } catch {
                await lease.release()
                throw error
            }
        } catch is CancellationError { throw CancellationError() }
        catch { throw AmpChatProblem.unreachable }
        return try JSONDecoder().decode(AmpChatReply.self, from: data)
    }

    package func prepareDroidChatHook(_ action: DroidChatHook.Action) async throws -> String {
        let timeout = requestTimeout
        return try await DroidChatHook.place(on: self, action: action) { folder in
            try await self.withHostFileClient(path: folder) { client, resolvedFolder in
                if try await client.fileStatus(at: resolvedFolder, timeout: timeout)?.kind == .directory { return }
                do {
                    try await client.createDirectory(at: resolvedFolder, permissions: 0o700, timeout: timeout)
                } catch {
                    guard try await client.fileStatus(at: resolvedFolder, timeout: timeout)?.kind == .directory else { throw error }
                }
            }
        }
    }

    package func installAmpChatPlugin(in directory: String, replacing previous: Data?) async throws {
        let contents = String(decoding: try AmpPluginLocation.bundledContents(), as: UTF8.self)
        let result = try await runBoundedScript(
            AmpPluginLocation.installScript(directory: directory, contents: contents, replacing: previous),
            feature: String(localized: "Amp Chat"), deadline: .seconds(15), remoteSeconds: 10,
            timeoutMarkerPrefix: "__HEELER_AMP_INSTALL_", timedOut: .hostFileTimedOut, priority: .interactive)
        if result.exitStatus == 73 { throw AmpChatProblem.conflict }
        guard result.exitStatus == 0 else { throw AmpChatProblem.unreachable }
    }

    package func queryOpenCode(_ query: OpenCodeQuery) async throws -> OpenCodeQueryResponse {
        guard readsChatFilesOnWindows, isWindowsHost else {
            return try await queryOpenCode(query, reader: .automatic)
        }
        return try await readStoreOnWindows { try await $0.answer(query, timeout: $1) }
    }

    package func queryGrokStore(_ query: GrokStoreQuery) async throws -> GrokStoreQueryResponse {
        guard readsChatFilesOnWindows, isWindowsHost else {
            let nonce = OpenCodeProbe.makeNonce()
            let result = try await runStoreScript(GrokStoreProbe.script(query, nonce: nonce))
            return try GrokStoreProbe.parse(
                stdout: result.stdout, stderr: result.stderr, exitStatus: result.exitStatus,
                nonce: nonce, query: query)
        }
        return try await readStoreOnWindows { try await $0.answer(query, timeout: $1) }
    }

    private func readStoreOnWindows<Response: Sendable>(
        _ read: @escaping @Sendable (OpenCodeWindowsReader, Duration) async throws -> Response
    ) async throws -> Response {
        try requireConnected()
        _ = try await hostFileEnvironment()
        let reader = openCodeWindowsReader
        let deadline = await reader.isOpen ? chatQueryTimeout : WindowsHostExec.processRead.bound
        do {
            return try await Self.runInLane(deadline: deadline, lane: chatQueryLane) {
                try await reader.open()
                let answer = Task.detached { try await read(reader, deadline) }
                return try await answer.value
            }
        } catch AsyncDeadlineError.timedOut, TransportError.timedOut, SSHError.timedOut {
            throw TransportError.hostFileTimedOut
        } catch is CancellationError {
            throw TransportError.cancelled
        } catch let error as TransportError {
            throw error
        } catch {
            throw await mapOperationError(error)
        }
    }

    package func queryOpenCode(
        _ query: OpenCodeQuery, reader: OpenCodeProbe.Reader
    ) async throws -> OpenCodeQueryResponse {
        let nonce = OpenCodeProbe.makeNonce()
        let result = try await runStoreScript(OpenCodeProbe.script(query, nonce: nonce, reader: reader))
        return try OpenCodeProbe.parse(
            stdout: result.stdout, stderr: result.stderr, exitStatus: result.exitStatus,
            nonce: nonce, query: query)
    }

    /// The remote watchdog ends the script two seconds before the local
    /// deadline, so a slow read usually ends with its own marker and the
    /// exec has drained by the time the caller hears of it.
    private func runStoreScript(_ script: Data) async throws -> GitExecResult {
        try await runBoundedScript(
            script, feature: String(localized: "Chat"),
            deadline: chatQueryTimeout,
            remoteSeconds: max(1, chatQueryTimeout.components.seconds - 2),
            timeoutMarkerPrefix: "__HEELER_OC_TIMEOUT_", timedOut: .hostFileTimedOut,
            lane: chatQueryLane,
            priority: .interactive)
    }

    /// Internal plumbing for the purpose-built Changes reads. The script
    /// owns POSIX quoting, locale, output caps and completeness markers.
    package func runGitScript(_ script: Data) async throws -> GitExecResult {
        try await runBoundedScript(
            script, feature: String(localized: "Changes"), deadline: gitExecTimeout,
            remoteSeconds: max(1, gitExecTimeout.components.seconds),
            timeoutMarkerPrefix: "__HEELER_GIT_TIMEOUT_", timedOut: .gitTimedOut,
            priority: .background)
    }

    private func requireConnected() throws {
        guard connected else {
            throw TransportError.sshUnreachable(detail: String(localized: "The SSH connection is closed."))
        }
    }

    /// One script in one bounded exec, for each feature that reads the Host
    /// through a script. The caller's deadline includes admission. Once
    /// dispatched, exec keeps its lease until the remote watchdog ends the
    /// process group after `remoteSeconds` and SSH observes its exit.
    /// Cancelling package exec while that group is alive can exhaust channel
    /// cleanup and invalidate Events and every Attach. Past the deadline, or
    /// when the watchdog reports the feature's marker, the run throws the
    /// feature's `timedOut`. With a `lane`, a run waits for the previous one
    /// to drain, its wait counted against its own deadline.
    /// `dispatched` hears when the exec is handed to SSH, after which the
    /// script may have run whatever comes back.
    package func runBoundedScript(
        _ script: Data, feature: String, deadline: Duration, remoteSeconds: Int64,
        timeoutMarkerPrefix: String, timedOut: TransportError, lane: GitExecGate? = nil,
        priority: SSHChannelAdmission.Priority = .normal, dispatched: (@Sendable () -> Void)? = nil,
        batchSlot: String? = nil
    ) async throws -> GitExecResult {
        try await requirePOSIXHost(feature: feature)
        try requireConnected()
        let effectivePriority = SSHOperationContext.effectivePriority(priority)
        let isInteractive = effectivePriority == .interactive
        do {
            try Task.checkCancellation()
            if let batchSlot,
                let result = try await batched({
                    try await $0.run(script, slot: batchSlot, seconds: remoteSeconds)
                })
            {
                return result
            }
            try requireConnected()
            let timeoutMarker = "\(timeoutMarkerPrefix)\(UUID().uuidString)__"
            let input = Self.boundedScript(
                script, remoteSeconds: remoteSeconds, timeoutMarker: timeoutMarker)
            let exchangeTimeout = Duration.seconds(remoteSeconds)
                + max(requestTimeout, SSHTransportSettings.defaultRequestTimeout)
            return try await Self.runInLane(deadline: deadline, lane: lane) {
                try await self.channelAdmission.withChannel(.ordinarySession, priority: effectivePriority) {
                    try Task.checkCancellation()
                    try await self.requireConnected()
                    dispatched?()
                    let execution = Task.detached {
                        do {
                            return try await self.connection.execute(
                                GitProbe.shellInvocation,
                                input: input,
                                timeout: exchangeTimeout,
                                interactive: isInteractive)
                        } catch {
                            throw await self.mapOperationError(error)
                        }
                    }
                    let result = try await execution.value
                    if result.stderr.range(of: Data(timeoutMarker.utf8)) != nil {
                        throw timedOut
                    }
                    return GitExecResult(
                        stdout: result.stdout, stderr: result.stderr, exitStatus: result.exitStatus)
                }
            }
        } catch AsyncDeadlineError.timedOut {
            throw timedOut
        } catch TransportError.timedOut {
            throw timedOut
        } catch is CancellationError {
            throw TransportError.cancelled
        }
    }

    /// Runs `operation` under `deadline`, inside `lane` when given. The
    /// caller gets `AsyncDeadlineError.timedOut` at the deadline, whether
    /// `operation` was waiting for the lane or running; the lane is held
    /// until `operation` returns, which for a detached exec is when the
    /// remote process has drained. A waiter that times out leaves the lane.
    package static func runInLane<Value: Sendable>(
        deadline: Duration, lane: GitExecGate?,
        _ operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        try await AsyncDeadline.run(for: deadline) {
            guard let lane else { return try await operation() }
            return try await lane.run(operation)
        }
    }

    package func runBoundedBinaryScript(
        command: String, input: Data, feature: String, deadline: Duration, remoteSeconds: Int64,
        timeoutMarkerPrefix: String, timedOut: TransportError, lane: GitExecGate? = nil,
        priority: SSHChannelAdmission.Priority = .normal, dispatched: (@Sendable () -> Void)? = nil
    ) async throws -> GitExecResult {
        try await requirePOSIXHost(feature: feature)
        try requireConnected()
        let effectivePriority = SSHOperationContext.effectivePriority(priority)
        let isInteractive = effectivePriority == .interactive
        do {
            try Task.checkCancellation()
            let timeoutMarker = "\(timeoutMarkerPrefix)\(UUID().uuidString)__"
            let wrapped = Self.boundedBinaryExec(
                command, input: input, remoteSeconds: remoteSeconds, timeoutMarker: timeoutMarker)
            let exchangeTimeout = Duration.seconds(remoteSeconds)
                + max(requestTimeout, SSHTransportSettings.defaultRequestTimeout)
            return try await Self.runInLane(deadline: deadline, lane: lane) {
                try await self.channelAdmission.withChannel(.ordinarySession, priority: effectivePriority) {
                    try Task.checkCancellation()
                    try await self.requireConnected()
                    dispatched?()
                    let execution = Task.detached {
                        do {
                            return try await self.connection.execute(
                                wrapped.command,
                                input: wrapped.input,
                                timeout: exchangeTimeout,
                                interactive: isInteractive)
                        } catch {
                            throw await self.mapOperationError(error)
                        }
                    }
                    let result = try await execution.value
                    if result.stderr.range(of: Data(timeoutMarker.utf8)) != nil {
                        throw timedOut
                    }
                    return GitExecResult(
                        stdout: result.stdout, stderr: result.stderr, exitStatus: result.exitStatus)
                }
            }
        } catch AsyncDeadlineError.timedOut {
            throw timedOut
        } catch TransportError.timedOut {
            throw timedOut
        } catch is CancellationError {
            throw TransportError.cancelled
        }
    }

    package static func boundedBinaryExec(
        _ command: String, input: Data, remoteSeconds: Int64, timeoutMarker: String
    ) -> (command: String, input: Data) {
        let script = Data("""
            {
            (
                trap '' PIPE
                sleep \(remoteSeconds) 3>&-
                printf '\\n%s\\n' '\(timeoutMarker)' >&3
                kill -KILL 0
            ) </dev/null >/dev/null 3>&2 2>/dev/null &
            __heeler_git_watchdog=$!
            (
            \(command)
            )
            __heeler_git_status=$?
            {
                kill -KILL "$__heeler_git_watchdog"
                wait "$__heeler_git_watchdog"
            } >/dev/null 2>&1
            exit "$__heeler_git_status"
            }
            """.utf8)
        return ("/bin/sh -c 'eval \"$(dd bs=1 count=\(script.count) 2>/dev/null)\"'", script + input)
    }

    /// sshd gives each exec its own process group; non-interactive POSIX sh
    /// keeps its children in that group. The watchdog ends only this exec.
    /// Its marker descriptor is closed in sleep so a surviving timer cannot
    /// hold an SSH output pipe open after normal script completion. A lost
    /// connection or closed channel reaches the exec only as SIGPIPE at its
    /// next write, so the watchdog ignores SIGPIPE: its marker write then
    /// fails, and the kill still ends whatever the script started. Internal
    /// so a test can pin the bytes Changes sends.
    package static func boundedScript(
        _ script: Data, remoteSeconds: Int64, timeoutMarker: String
    ) -> Data {
        var input = Data("""
            {
            (
                trap '' PIPE
                sleep \(remoteSeconds) 3>&-
                printf '\\n%s\\n' '\(timeoutMarker)' >&3
                kill -KILL 0
            ) </dev/null >/dev/null 3>&2 2>/dev/null &
            __heeler_git_watchdog=$!
            (

            """.utf8)
        input.append(script)
        input.append(Data("""

            ) </dev/null
            __heeler_git_status=$?
            {
                kill -KILL "$__heeler_git_watchdog"
                wait "$__heeler_git_watchdog"
            } >/dev/null 2>&1
            exit "$__heeler_git_status"
            } </dev/null

            """.utf8))
        return input
    }

    private func runExec(
        _ command: String,
        input: Data = Data(),
        timeout: Duration? = nil,
        priority: SSHChannelAdmission.Priority = .normal
    ) async throws -> SSHExecResult {
        let effectivePriority = SSHOperationContext.effectivePriority(priority)
        let isInteractive = effectivePriority == .interactive
        return try await channelAdmission.withChannel(.ordinarySession, priority: effectivePriority) {
            do {
                return try await self.connection.execute(
                    command,
                    input: input,
                    timeout: timeout ?? self.requestTimeout,
                    interactive: isInteractive)
            } catch {
                throw await self.mapOperationError(error)
            }
        }
    }

    private func batched<Value: Sendable>(
        _ read: @Sendable (HostReadBatch) async throws -> Value?
    ) async throws -> Value? {
        guard let batch = HostReadBatch.current, !transcriptSkimUnavailable,
            await batch.serves(ObjectIdentifier(self), connect: { try await self.openHostReadChannel() })
        else { return nil }
        return try await read(batch)
    }

    private func openHostReadChannel() async throws -> any WindowsTerminalExecChannel {
        async let files = fileStatus(atPath: "/")
        let channel = try await openSessionExec(
            command: GitProbe.shellInvocation, input: HostReadBatch.script, interactive: true)
        do {
            _ = try await files
        } catch {
            try? await channel.close(timeout: .seconds(2))
            throw error
        }
        return channel
    }

    private func withRequestDeadline<T: Sendable>(
        timeout: Duration? = nil,
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let erased = try await withRequestDeadlineErased(timeout: timeout) {
            ErasedSendable(try await operation())
        }
        return try erased.unwrap(as: T.self)
    }

    @inline(never)
    private func withRequestDeadlineErased(
        timeout: Duration?,
        _ operation: @escaping @Sendable () async throws -> ErasedSendable
    ) async throws -> ErasedSendable {
        do {
            return try await AsyncDeadline.runErased(
                for: timeout ?? requestTimeout,
                operation: operation)
        } catch AsyncDeadlineError.timedOut {
            throw TransportError.timedOut
        } catch is CancellationError {
            throw TransportError.cancelled
        }
    }

    private func mapOperationError(_ error: any Error) async -> TransportError {
        await noteOperationFailure(error)
        return Self.map(error)
    }

    /// A post-connect failure's effect on the connection itself, apart from
    /// how the failure is classified.
    private func noteOperationFailure(_ error: any Error) async {
        if Self.invalidatesConnection(error), !(await connection.isConnected) {
            connected = false
        }
    }

    /// Whether a post-connect failure means the SSH connection is gone. An
    /// Attach pump I/O failure is judged by the error it wraps, so a dead
    /// connection under a live terminal marks the Transport disconnected
    /// like any other operation; a remote exit never does.
    package static func invalidatesConnection(_ error: any Error) -> Bool {
        switch error as? HeelerSSHAttachPumpError {
        case .input(let underlying), .output(let underlying):
            invalidatesConnection(underlying)
        case .remoteExit:
            false
        case nil:
            error as? SSHError == .connectionInvalidated
        }
    }

    private static func map(_ error: any Error) -> TransportError {
        guard let error = error as? SSHError else {
            return .channelFailed(detail: String(describing: error))
        }
        // Shared cases resolve here before any operation-only arm, so a later
        // generic `.channelFailed` list cannot reclassify them (#133).
        if let shared = sharedClassification(for: error) {
            return shared
        }
        switch error {
        case .unexpectedEOF:
            // A delayed channel-open acknowledgement can outlast the server's
            // request timeout. Without a complete line, this is a channel loss,
            // not evidence of an incompatible protocol.
            return .channelFailed(detail: String(localized: "stream-local channel closed before a response line"))
        case .responseTooLarge(let limit):
            return .malformedResponse(String(localized: "response line exceeds \(limit) bytes"))
        case .connectionInvalidated:
            return .sshUnreachable(detail: String(localized: "The SSH connection is no longer reusable."))
        // `.streamLocalOpenFailed` falls here on purpose. Only
        // `classifyStreamLocalOpenFailure` may produce the path-bearing
        // `TransportError` of the same name, because only it knows the socket
        // path and has run `test -S` against it. Both stream-local open sites
        // catch the SSH error before reaching this generic mapper; were one to
        // stop doing so, a diagnostic-free `.channelFailed` is honest where a
        // fabricated path would not be.
        case .invalidEndpoint, .connectionFailed, .algorithmNegotiationFailed,
            .channelFailed, .streamLocalOpenFailed,
            .targetUnreachable, .sftpUnavailable, .sftpFailure:
            return .channelFailed(detail: String(describing: error))
        case .authenticationFailed, .timedOut, .cancelled, .forwardingDenied:
            // Exhaustiveness only: `sharedClassification` is total over these.
            return .channelFailed(detail: String(describing: error))
        }
    }

    /// Classifications that both connect-time (`mapConnect`) and post-connect
    /// (`map`) apply first for the same `SSHError`. Path-specific arms never
    /// see these cases while this returns non-nil (#133).
    private static func sharedClassification(for error: SSHError) -> TransportError? {
        switch error {
        case .authenticationFailed:
            return .authenticationFailed
        case .timedOut:
            return .timedOut
        case .cancelled:
            return .cancelled
        case .forwardingDenied:
            return .tcpForwardingUnavailable
        case .invalidEndpoint, .connectionFailed, .algorithmNegotiationFailed,
            .channelFailed, .streamLocalOpenFailed, .unexpectedEOF,
            .responseTooLarge, .connectionInvalidated,
            .targetUnreachable, .sftpUnavailable, .sftpFailure:
            return nil
        }
    }

    #if DEBUG
    /// Test surface for the real connect-time mapper; not a second taxonomy.
    package static func mapConnectForTesting(_ error: any Error) -> TransportError {
        mapConnect(error)
    }

    /// Test surface for the real post-connect mapper; not a second taxonomy.
    package static func mapOperationForTesting(_ error: any Error) -> TransportError {
        map(error)
    }
    #endif

    private static let homeOutputPrefix = "__HEELER_HOME__="
    private static let stageDirectoryOutputPrefix = "__HEELER_STAGE_DIR__="
    private static let pluginConfigDirOutputPrefix = "__HEELER_PLUGIN_CONFIG_DIR__="

    private static func markerValue(in output: Data, prefix: String) -> String? {
        String(decoding: output, as: UTF8.self)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .reversed()
            .first { $0.hasPrefix(prefix) }
            .map { line in
                var value = String(line.dropFirst(prefix.count))
                if value.last == "\r" { value.removeLast() }
                return value
            }
    }

    private static func preview(_ data: Data) -> String {
        String(decoding: data.prefix(200), as: UTF8.self)
    }

    private static func cLocaleCommand(_ command: String) -> String {
        "LC_ALL=C \(command)"
    }

    /// The exec command that wakes a stopped herdr server (#6). A named
    /// session scopes the wake to its own state directory, so the spawned
    /// server serves the socket the request is actually waiting on.
    ///
    /// An endpoint `launcher` (ADR 0023) replaces `wakeCommand`: it runs the
    /// launcher's `remote-client-bridge` with no PATH export.
    package static func wakeExecCommand(
        wakeCommand: String, socketPath: String, socketLocation: HerdrSocketLocation,
        launcher: HerdrLauncher? = nil
    ) throws -> String {
        guard let quotedSocketPath = RemoteShellPath.quotedAbsolute(socketPath) else {
            throw TransportError.channelFailed(
                detail: String(localized: "The remote socket path cannot be quoted safely."))
        }
        if let launcher {
            return cLocaleCommand(launcher.wakeCommand(quotedSocketPath: quotedSocketPath))
        }
        let command: String
        switch socketLocation {
        case .namedSession(let sessionName):
            guard HerdrSessionName.isValid(sessionName) else {
                throw TransportError.channelFailed(
                    detail: String(localized: "The Herdr session name is invalid."))
            }
            command = "/bin/sh -c '\(HerdrHostPath.pathExport); "
                + "export HERDR_SOCKET_PATH=\"$1\"; "
                + "export HERDR_SESSION=\"$2\"; \(wakeCommand) < /dev/null' wake "
                + "\(quotedSocketPath) \(sessionName)"
        case .defaultSession, .absolutePath:
            command = "/bin/sh -c '\(HerdrHostPath.pathExport); "
                + "export HERDR_SOCKET_PATH=\"$1\"; "
                + "\(wakeCommand) < /dev/null' wake \(quotedSocketPath)"
        }
        return cLocaleCommand(command)
    }

    package func subscribeToEvents(
        _ subscriptions: [EventSubscription]
    ) async throws -> HerdrEventStream {
        guard eventsChannelState == .idle else {
            throw TransportError.eventsChannelAlreadyOpen
        }
        eventsChannelState = .opening
        var admissionLease: SSHChannelAdmissionLease?
        do {
            let lease = try await channelAdmission.acquire(.events)
            admissionLease = lease
            let (stream, readerID) = try await withColdStartWake { rememberedHome in
                try await self.openEventsChannel(
                    subscriptions,
                    admissionLease: lease,
                    rememberedHome: rememberedHome)
            }
            if endedEventsReaders.remove(readerID) != nil {
                eventsChannelState = .idle
            } else {
                eventsChannelState = .streaming(readerID: readerID)
            }
            return stream
        } catch {
            if let admissionLease { await admissionLease.release() }
            eventsChannelState = .idle
            throw error
        }
    }

    private func openEventsChannel(
        _ subscriptions: [EventSubscription],
        admissionLease: SSHChannelAdmissionLease,
        rememberedHome: String?
    ) async throws -> (HerdrEventStream, readerID: UInt64) {
        guard connected else {
            throw TransportError.sshUnreachable(detail: String(localized: "The SSH connection is closed."))
        }
        let environment = try await apiEnvironment(rememberedHome: rememberedHome)
        let socketPath = try environment.socketPath(for: socketLocation)
        let requestID = UUID().uuidString
        let requestLine = try HerdrWire.subscribeRequestLine(
            id: requestID,
            subscriptions: subscriptions)
        let channel: any HeelerSSHAPIChannel
        do {
            if environment.isWindows {
                try await checkWindowsBridge()
                let exec = try await connection.openExec(
                    command: PowerShellCommand.herdr(
                        arguments: ["remote-api-bridge"], socketPath: socketPath,
                        location: socketLocation, streaming: true),
                    timeout: requestTimeout,
                    interactive: false)
                channel = BootstrappedExecChannel(channel: exec)
            } else {
                channel = try await connection.openStreamLocal(
                    socketPath: socketPath,
                    timeout: requestTimeout,
                    interactive: false)
            }
        } catch SSHError.streamLocalOpenFailed {
            throw try await classifyStreamLocalOpenFailure(socketPath: socketPath)
        } catch let error as TransportError {
            throw error
        } catch {
            throw await mapOperationError(error)
        }

        do {
            try await channel.write(Data(requestLine.utf8), timeout: requestTimeout)
        } catch {
            try? await channel.close(timeout: .seconds(2))
            throw await mapOperationError(error)
        }

        let (events, eventContinuation) = AsyncThrowingStream<HerdrEvent, any Error>.makeStream(
            bufferingPolicy: .bufferingNewest(HerdrEventStream.bufferLimit))
        let (ackLines, ackContinuation) = AsyncThrowingStream<Data, any Error>.makeStream(
            bufferingPolicy: .bufferingNewest(1))
        nextEventsReaderID &+= 1
        let readerID = nextEventsReaderID
        let readerTask = Task {
            await self.runEventsChannel(
                readerID: readerID,
                channel: channel,
                admissionLease: admissionLease,
                ack: ackContinuation,
                events: eventContinuation)
        }

        do {
            let ackLine = try await withRequestDeadline {
                var iterator = ackLines.makeAsyncIterator()
                guard let line = try await iterator.next() else {
                    throw TransportError.channelFailed(
                        detail: String(localized: "events channel ended before ack"))
                }
                return line
            }
            _ = try HerdrWire.decodeResult(
                SubscriptionStartedResponse.self,
                fromResponseLine: ackLine,
                requestID: requestID)
        } catch {
            readerTask.cancel()
            await readerTask.value
            endedEventsReaders.remove(readerID)
            throw error
        }

        return (
            HerdrEventStream(events: events) {
                readerTask.cancel()
                await readerTask.value
            },
            readerID)
    }

    private func runEventsChannel(
        readerID: UInt64,
        channel: any HeelerSSHAPIChannel,
        admissionLease: SSHChannelAdmissionLease,
        ack ackContinuation: AsyncThrowingStream<Data, any Error>.Continuation,
        events eventContinuation: AsyncThrowingStream<HerdrEvent, any Error>.Continuation
    ) async {
        var pending = Data()
        var sawAck = false
        var streamFailure: TransportError?
        var ackFailure = TransportError.cancelled

        do {
            while !Task.isCancelled {
                let chunk: Data?
                do {
                    chunk = try await channel.read(
                        maximumBytes: 16 * 1024,
                        timeout: Self.streamReadSafetyTimeout)
                } catch SSHError.timedOut {
                    continue
                }
                guard let chunk else {
                    if sawAck {
                        streamFailure = .channelFailed(
                            detail: String(localized: "events channel closed by remote"))
                    } else {
                        ackFailure = .channelFailed(
                            detail: String(localized: "events channel ended before ack"))
                        streamFailure = ackFailure
                    }
                    break
                }
                pending.append(chunk)
                guard pending.count <= Self.maximumResponseBytes else {
                    throw TransportError.malformedResponse(
                        String(localized: "events line exceeds \(Self.maximumResponseBytes) bytes"))
                }
                while let line = Self.takeLine(from: &pending) {
                    if !sawAck {
                        sawAck = true
                        ackContinuation.yield(line)
                        ackContinuation.finish()
                    } else if let event = HerdrWire.decodeEvent(fromLine: line) {
                        if case .dropped = eventContinuation.yield(event) {
                            _ = eventContinuation.yield(.eventsDropped)
                        }
                    }
                }
            }
        } catch SSHError.cancelled, is CancellationError {
        } catch {
            let failure = await mapOperationError(error)
            ackFailure = failure
            streamFailure = failure
        }

        do {
            try await channel.close(timeout: .seconds(2))
        } catch {
            let failure = await mapOperationError(error)
            if !Task.isCancelled {
                ackFailure = failure
                streamFailure = failure
            }
        }
        await admissionLease.release()

        eventsChannelReaderDidEnd(readerID)
        ackContinuation.finish(throwing: ackFailure)
        if let streamFailure {
            eventContinuation.finish(throwing: streamFailure)
        } else {
            eventContinuation.finish()
        }
    }

    private func eventsChannelReaderDidEnd(_ readerID: UInt64) {
        if eventsChannelState == .streaming(readerID: readerID) {
            eventsChannelState = .idle
        } else {
            endedEventsReaders.insert(readerID)
        }
    }

    private static func takeLine(from pending: inout Data) -> Data? {
        guard let newline = pending.firstIndex(of: 0x0A) else { return nil }
        let line = Data(pending[...newline])
        pending.removeSubrange(...newline)
        return line
    }

    package func attachTerminal(
        _ request: TerminalAttachRequest
    ) async throws -> TerminalAttachSession {
        guard terminalChannelStates[request.target] == nil else {
            throw TransportError.terminalChannelAlreadyOpen
        }
        terminalChannelStates[request.target] = .opening
        var admissionLease: SSHChannelAdmissionLease?

        do {
            let lease = try await channelAdmission.acquire(.attach, priority: .interactive)
            admissionLease = lease
            let socketPath = try await resolvedSocketPath()
            let selectedAttachCommand = Self.attachCommand(
                agentAttachCommand: attachCommand,
                terminalAttachCommand: terminalAttachCommand,
                target: request.target)
            let environment = try await apiEnvironment()
            let channel: any HeelerSSHAttachChannel
            // herdr's direct attach writes a startup probe (#451). The Windows
            // terminal controller never sets the terminal up, so only the Unix
            // PTY attach drops it.
            let dropsStartupProbe: Bool
            do {
                if environment.isWindows {
                    try await checkWindowsBridge()
                    guard (1...Int(UInt16.max)).contains(request.cols),
                        (1...Int(UInt16.max)).contains(request.rows),
                        !request.target.identifier.isEmpty
                    else {
                        throw TransportError.channelFailed(
                            detail: String(localized: "Invalid terminal controller target or geometry"))
                    }
                    var arguments = ["terminal", "session", "control", request.target.identifier,
                        "--cols", String(request.cols), "--rows", String(request.rows)]
                    if request.takeover { arguments.append("--takeover") }
                    let exec = try await connection.openExec(
                        command: PowerShellCommand.herdr(
                            arguments: arguments, socketPath: socketPath, location: socketLocation,
                            streaming: true),
                        timeout: requestTimeout)
                    channel = WindowsTerminalChannel(channel: BootstrappedExecChannel(channel: exec))
                    dropsStartupProbe = false
                } else {
                    let command = try Self.attachExecCommand(
                        agentAttachCommand: attachCommand,
                        terminalAttachCommand: terminalAttachCommand,
                        request: request,
                        socketPath: socketPath,
                        launcher: herdrLauncher)
                    channel = try await connection.openPTY(
                        command: command,
                        columns: request.cols,
                        rows: request.rows,
                        timeout: requestTimeout)
                    dropsStartupProbe = true
                }
            } catch {
                if let error = error as? TransportError { throw error }
                throw await mapOperationError(error)
            }

            let outputGate = HeelerSSHAttachOutputGate()
            let input = TerminalAttachInputQueue()
            nextTerminalReaderID &+= 1
            let readerID = nextTerminalReaderID
            terminalChannelStates[request.target] = .streaming(readerID: readerID)
            let readerTask = Task {
                await self.runAttachChannel(
                    target: request.target,
                    readerID: readerID,
                    channel: channel,
                    admissionLease: lease,
                    input: input,
                    output: outputGate,
                    attachCommand: selectedAttachCommand,
                    dropsStartupProbe: dropsStartupProbe)
            }
            return TerminalAttachSession(
                output: outputGate.makeOutput,
                input: input,
                onEndStarted: outputGate.beginExplicitEnd
            ) {
                input.finish()
                readerTask.cancel()
                await readerTask.value
            }
        } catch {
            if let admissionLease { await admissionLease.release() }
            terminalChannelStates.removeValue(forKey: request.target)
            throw error
        }
    }

    /// Builds the remote exec request used after the PTY has been accepted.
    /// `HERDR_SOCKET_PATH` is set by the command itself, not an SSH environment
    /// request that the Host may reject. OpenSSH still runs the request through
    /// the account shell as `shell -c …`, so generic shell or SSH rc chatter
    /// can still reach the PTY; the handshake marker is printed immediately
    /// before `exec` of attach so the bootstrap gate can drop everything earlier.
    /// See `AttachBootstrapHandshake`.
    ///
    /// An endpoint `launcher` (ADR 0023) replaces both injectable commands:
    /// it runs the launcher's `agent attach` or `terminal attach` with no
    /// PATH export. Target and socket validation are the same.
    package static func attachExecCommand(
        agentAttachCommand: String,
        terminalAttachCommand: String,
        request: TerminalAttachRequest,
        socketPath: String,
        launcher: HerdrLauncher? = nil
    ) throws -> String {
        let attachCommand = attachCommand(
            agentAttachCommand: agentAttachCommand,
            terminalAttachCommand: terminalAttachCommand,
            target: request.target)
        let target = request.target.identifier
        let unquotable: (Character) -> Bool = { character in
            character == "'" || character == "\\"
                || character.unicodeScalars.contains(where: {
                    CharacterSet.controlCharacters.contains($0)
                })
        }
        guard
            !attachCommand.isEmpty,
            !target.isEmpty,
            !target.contains(where: unquotable)
        else {
            throw TransportError.channelFailed(
                detail: String(localized: "attach target cannot be quoted for the remote command"))
        }
        guard let quotedSocketPath = RemoteShellPath.quotedAbsolute(socketPath) else {
            throw TransportError.channelFailed(
                detail: String(localized: "The remote socket path cannot be quoted safely."))
        }
        if let launcher {
            return launcher.attachCommand(
                subcommand: Self.attachCommand(
                    agentAttachCommand: "agent attach",
                    terminalAttachCommand: "terminal attach",
                    target: request.target),
                target: target,
                takeover: request.takeover,
                quotedSocketPath: quotedSocketPath)
        }
        let takeover = request.takeover ? " --takeover" : ""
        // The marker goes out last thing before the exec, so earlier startup
        // chatter can be dropped.
        return "/bin/sh -c '\(HerdrHostPath.pathExport); "
            + "export HERDR_SOCKET_PATH=\"$2\"; "
            + "printf \"\(AttachBootstrapHandshake.markerPrintfFormat)\"; "
            + "exec \(attachCommand) \"$1\"\(takeover)' attach "
            + "'\(target)' \(quotedSocketPath)"
    }

    /// Compatibility seam for existing Agent Attach tests and fixtures.
    package static func attachExecCommand(
        attachCommand: String,
        request: TerminalAttachRequest,
        socketPath: String,
        launcher: HerdrLauncher? = nil
    ) throws -> String {
        try attachExecCommand(
            agentAttachCommand: attachCommand,
            terminalAttachCommand: attachCommand,
            request: request,
            socketPath: socketPath,
            launcher: launcher)
    }

    private static func attachCommand(
        agentAttachCommand: String,
        terminalAttachCommand: String,
        target: TerminalAttachTarget
    ) -> String {
        switch target {
        case .agentPane:
            agentAttachCommand
        case .terminal:
            terminalAttachCommand
        }
    }

    /// Maps a remote attach exit onto the Transport taxonomy. Exit 127 is
    /// `herdrBinaryNotFound` only when the exec'd command is still a bare
    /// `herdr` word; injectable scripts keep the generic exit with its output.
    /// With an endpoint `launcher`, exit 126 or 127 is
    /// `herdrLauncherNotFound` instead.
    package static func attachChannelFailure(
        exitStatus: Int32, output: String? = nil, attachCommand: String,
        launcher: HerdrLauncher? = nil
    ) -> TransportError {
        HerdrHostPath.missingBinaryError(
            exitStatus: exitStatus, command: attachCommand, launcher: launcher)
            ?? .attachExited(status: exitStatus, output: output)
    }

    /// Classifies a failed `runAttachPumps`. A remote exit keeps its status
    /// and output. An I/O failure that is already a `TransportError` (the
    /// Windows controller's own reason, say) passes through unchanged; an
    /// `SSHError` takes the Transport's operation mapping. An SSH failure
    /// that mapping leaves unclassified names only the side that failed: its
    /// case name is no explanation, and the detail reaches the user.
    package static func attachFailure(
        _ error: any Error, attachCommand: String, launcher: HerdrLauncher? = nil
    ) -> TransportError {
        let underlying: any Error
        // Which side failed, named by whole localized phrases below.
        let isInput: Bool
        switch error as? HeelerSSHAttachPumpError {
        case .remoteExit(let status, let output):
            return attachChannelFailure(
                exitStatus: status, output: output, attachCommand: attachCommand,
                launcher: launcher)
        case .input(let inputError):
            (underlying, isInput) = (inputError, true)
        case .output(let outputError):
            (underlying, isInput) = (outputError, false)
        case nil:
            (underlying, isInput) = (error, false)
        }
        if let underlying = underlying as? TransportError { return underlying }
        guard underlying is SSHError else {
            let described = String(describing: underlying)
            return .channelFailed(
                detail: isInput
                    ? String(localized: "attach input: \(described)")
                    : String(localized: "attach channel: \(described)"))
        }
        let mapped = map(underlying)
        if case .channelFailed = mapped {
            return .channelFailed(
                detail: isInput
                    ? String(localized: "attach input failed") : String(localized: "attach channel failed"))
        }
        return mapped
    }

    private func runAttachChannel(
        target: TerminalAttachTarget,
        readerID: UInt64,
        channel: any HeelerSSHAttachChannel,
        admissionLease: SSHChannelAdmissionLease,
        input: TerminalAttachInputQueue,
        output: HeelerSSHAttachOutputGate,
        attachCommand: String,
        dropsStartupProbe: Bool
    ) async {
        var failure: TransportError?
        var sawCleanEnd = false

        do {
            sawCleanEnd = try await Self.runAttachPumps(
                channel: channel,
                input: input,
                output: output,
                requestTimeout: requestTimeout,
                dropsStartupProbe: dropsStartupProbe)
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled {
                await noteOperationFailure(error)
                failure = Self.attachFailure(
                    error, attachCommand: attachCommand, launcher: herdrLauncher)
            }
        }

        do {
            try await channel.close(timeout: .seconds(2))
        } catch {
            let cleanupFailure = await mapOperationError(error)
            if failure == nil, !Task.isCancelled, !sawCleanEnd {
                failure = cleanupFailure
            }
        }
        await admissionLease.release()

        input.finish()
        if terminalChannelStates[target] == .streaming(readerID: readerID) {
            terminalChannelStates.removeValue(forKey: target)
        }
        if let failure {
            output.finish(throwing: failure)
        } else {
            output.finish()
        }
    }

    /// Runs the same input and output pumps used by `runAttachChannel`, while
    /// leaving connection teardown and actor state to its caller.
    ///
    /// `dropsStartupProbe` is chosen where the platform branch opens the
    /// channel: on for a Unix PTY attach, whose herdr direct attach writes
    /// the probe, and off for the native Windows terminal controller, which
    /// never does.
    package static func runAttachPumps(
        channel: any HeelerSSHAttachChannel,
        input: TerminalAttachInputQueue,
        output: HeelerSSHAttachOutputGate,
        requestTimeout: Duration,
        dropsStartupProbe: Bool
    ) async throws -> Bool {
        let cancellation = HeelerSSHAttachPumpCancellation()
        return try await withThrowingTaskGroup(of: Bool.self) { group in
            group.addTask {
                do {
                    try await input.pump(
                        coalesceKeystrokes: true,
                        write: { data in
                            try await channel.write(data, timeout: requestTimeout)
                        },
                        resize: { columns, rows in
                            try await channel.resize(
                                columns: columns,
                                rows: rows,
                                timeout: requestTimeout)
                        })
                    return false
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    guard !Task.isCancelled else { throw CancellationError() }
                    cancellation.requestDiagnosticFlush()
                    throw HeelerSSHAttachPumpError.input(error)
                }
            }
            group.addTask {
                // Remote startup chatter stays off the terminal until the
                // attach exec prints the bootstrap marker.
                var gate = AttachBootstrapGate()
                var startupProbe = HerdrStartupProbeFilter(isEnabled: dropsStartupProbe)
                // Everything the terminal is handed, so a nonzero exit can
                // quote the command's last words (#431).
                var diagnostic = AttachExitDiagnostic()
                func yieldAdmitted(_ bytes: Data) {
                    guard !bytes.isEmpty else { return }
                    diagnostic.record(bytes)
                    output.yield(bytes)
                }
                // Hands over whatever is still withheld when the stream ends,
                // whichever way it ends, before a failure quotes the
                // diagnostic. Only explicit cancellation skips it.
                func releaseWithheld() {
                    yieldAdmitted(gate.flush())
                    yieldAdmitted(startupProbe.finish())
                }
                do {
                    while !Task.isCancelled {
                        await output.waitForBufferRoom()
                        guard !Task.isCancelled else { break }
                        let bytes: Data?
                        do {
                            bytes = try await channel.read(
                                maximumBytes: 64 * 1024,
                                timeout: Self.streamReadSafetyTimeout)
                        } catch SSHError.timedOut {
                            continue
                        }
                        guard let bytes else {
                            let status = try await channel.exitStatus(timeout: requestTimeout)
                            releaseWithheld()
                            guard status == 0 else {
                                throw HeelerSSHAttachPumpError.remoteExit(
                                    status, output: diagnostic.line)
                            }
                            return true
                        }
                        yieldAdmitted(startupProbe.filter(gate.admit(bytes)))
                    }
                    throw CancellationError()
                } catch is CancellationError {
                    // A sibling input failure requests one diagnostic flush;
                    // explicit cancellation leaves the request false.
                    if cancellation.shouldFlushDiagnostic {
                        releaseWithheld()
                    }
                    throw CancellationError()
                } catch let error as HeelerSSHAttachPumpError {
                    throw error
                } catch {
                    releaseWithheld()
                    throw HeelerSSHAttachPumpError.output(error)
                }
            }
            defer {
                input.finish()
                group.cancelAll()
            }
            return try await group.next() ?? true
        }
    }
}

// MARK: - What Server Kind detection uses of this connection
extension HeelerSSHTransport: ServerKindDetectionConnection {
    /// One bounded exec, cut off on the Host if a read hangs, and long enough for
    /// the login shell the tmux probe goes through. The POSIX script does not go to
    /// native Windows, which runs `runWindowsCommand` instead.
    package func runServerKindDetection(_ script: Data) async throws -> GitExecResult {
        try await runBoundedScript(
            script, feature: String(localized: "Server Kind detection"), deadline: .seconds(26), remoteSeconds: 20,
            timeoutMarkerPrefix: "__HEELER_KIND_DETECTION_TIMEOUT_", timedOut: .timedOut)
    }
}

// MARK: - What a tmux Host uses of this connection
extension HeelerSSHTransport: TmuxHostConnection {
    package nonisolated var supportsStoredInventoryBootstrap: Bool { true }

    package func runTmuxProbe(_ script: Data, throughLoginShell: Bool) async throws -> GitExecResult {
        try await runBoundedScript(
            script, feature: String(localized: "Tmux Hosts"),
            deadline: throughLoginShell ? .seconds(26) : .seconds(14),
            remoteSeconds: throughLoginShell ? 20 : 10,
            timeoutMarkerPrefix: "__HEELER_TMUX_PROBE_TIMEOUT_", timedOut: .timedOut)
    }

    /// The same bound as a probe. A Linux server start goes through the login
    /// shell and gets the longer one; every other command asks tmux alone.
    package func runTmuxCommand(_ script: Data, throughLoginShell: Bool) async throws -> GitExecResult {
        try await runBoundedScript(
            script, feature: String(localized: "Tmux Hosts"),
            deadline: throughLoginShell ? .seconds(26) : .seconds(14),
            remoteSeconds: throughLoginShell ? 20 : 10,
            timeoutMarkerPrefix: "__HEELER_TMUX_COMMAND_TIMEOUT_", timedOut: .timedOut)
    }

    package func runTmuxForeground(_ script: Data) async throws -> GitExecResult {
        try await runBoundedScript(
            script, feature: String(localized: "Tmux Hosts"),
            deadline: .seconds(14), remoteSeconds: 10,
            timeoutMarkerPrefix: "__HEELER_TMUX_FOREGROUND_TIMEOUT_", timedOut: .timedOut,
            priority: .interactive)
    }

    /// One long exec of `/bin/sh -s`, with the script as all it is given to
    /// read: the script waits for that input to end, as it does when the
    /// channel closes. It holds an ordinary session slot until then (ADR 0045).
    package func openTmuxInventoryLoop(_ script: Data) async throws -> any WindowsTerminalExecChannel {
        try await openSessionExec(command: GitProbe.shellInvocation, input: script)
    }

    private func openSessionExec(
        command: String, input: Data, priority: SSHChannelAdmission.Priority = .normal, interactive: Bool = false
    ) async throws -> any WindowsTerminalExecChannel {
        guard connected else {
            throw TransportError.sshUnreachable(detail: String(localized: "The SSH connection is closed."))
        }
        let timeout = requestTimeout
        let channel = try await channelAdmission.admitSessionExec(priority: priority) {
            do {
                return try await self.connection.openExec(
                    command: command,
                    timeout: timeout,
                    interactive: interactive)
            } catch {
                throw await self.mapOperationError(error)
            }
        }
        do {
            try await channel.write(input, timeout: timeout)
        } catch {
            try? await channel.close(timeout: .seconds(2))
            throw await mapOperationError(error)
        }
        return channel
    }

    /// One long exec of `/bin/sh -s` that starts a control-mode client. Its
    /// script goes first; the client reads what follows (ADR 0045). It holds an
    /// attach slot until the channel closes, and its reads and writes throw
    /// `TransportError`, a lost connection among them.
    package func openTmuxControlClient(_ script: Data) async throws -> any WindowsTerminalExecChannel {
        guard connected else {
            throw TransportError.sshUnreachable(detail: String(localized: "The SSH connection is closed."))
        }
        let timeout = requestTimeout
        let channel = try await channelAdmission.admitAttachExec {
            do {
                return try await self.connection.openExec(command: GitProbe.shellInvocation, timeout: timeout)
            } catch {
                throw await self.mapOperationError(error)
            }
        }
        do {
            try await channel.write(script, timeout: timeout)
        } catch {
            try? await channel.close(timeout: .seconds(2))
            throw await mapOperationError(error)
        }
        return TransportErrorExecChannel(channel: channel) { await self.mapOperationError($0) }
    }
}

/// An exec whose reads and writes throw `TransportError`, as the connection
/// classifies what its channel threw.
private struct TransportErrorExecChannel: WindowsTerminalExecChannel {
    package let channel: any WindowsTerminalExecChannel
    package let map: @Sendable (any Error) async -> TransportError

    package func write(_ data: Data, timeout: Duration) async throws {
        do { try await channel.write(data, timeout: timeout) } catch { throw await map(error) }
    }

    package func read(maximumBytes: Int, timeout: Duration) async throws -> Data? {
        do { return try await channel.read(maximumBytes: maximumBytes, timeout: timeout) } catch {
            throw await map(error)
        }
    }

    package func exitStatus(timeout: Duration) async throws -> Int32 {
        do { return try await channel.exitStatus(timeout: timeout) } catch { throw await map(error) }
    }

    package func close(timeout: Duration) async throws {
        try await channel.close(timeout: timeout)
    }
}

// MARK: - What the Host Helper uses of this connection
extension HeelerSSHTransport: HostHelperHost {
    package func hostHelperLayout(nonce: @escaping @Sendable () -> String) async throws -> HostHelperLayout {
        try await cachedHostHelperLayout.value {
            try await self.locateHostHelperLayout(nonce: nonce())
        }
    }

    private func invalidateHostHelperProbeCache() {
        hostHelperProbeCacheGeneration &+= 1
        hostHelperProbeTask = nil
    }

    private static func isMutatingHostHelperStep(_ step: HostHelperScript.Step) -> Bool {
        switch step {
        case .probe, .locate, .listExtensionFolders, .hashTree, .launchdHealth,
            .usageQuery, .tmuxUsageQuery, .rexUsageQuery:
            return false
        case .makeFolders, .prepareStaging, .promote, .systemctl, .launchctl,
            .bootOutAndRemove, .enableLinger, .removeFiles, .removeEmptyFolders,
            .removeTree, .tidyInterruptedInstall, .refreshTmuxPaths, .refreshRexSocket:
            return true
        }
    }

    private static func reframeHostHelperProbe(
        _ result: GitExecResult,
        from cachedNonce: String,
        to requestedNonce: String
    ) -> GitExecResult {
        guard cachedNonce != requestedNonce else { return result }
        var text = String(decoding: result.stdout, as: UTF8.self)
        text = text.replacingOccurrences(of: "\(cachedNonce) begin", with: "\(requestedNonce) begin")
        text = text.replacingOccurrences(of: "\(cachedNonce) end", with: "\(requestedNonce) end")
        return GitExecResult(
            stdout: Data(text.utf8),
            stderr: result.stderr,
            exitStatus: result.exitStatus)
    }

    package func runHostHelperScript(_ script: HostHelperScript) async throws -> GitExecResult {
        switch script.step {
        case .usageQuery, .tmuxUsageQuery, .rexUsageQuery:
            return try await runBoundedScript(
                Data(script.text.utf8), feature: String(localized: "Usage"), deadline: .seconds(10), remoteSeconds: 8,
                timeoutMarkerPrefix: "__HEELER_USAGE_TIMEOUT_", timedOut: .hostFileTimedOut,
                priority: .normal)
        case .probe:
            if let inFlight = hostHelperProbeTask {
                let result = try await inFlight.task.value
                return Self.reframeHostHelperProbe(
                    result, from: inFlight.nonce, to: script.nonce)
            }
            let generation = hostHelperProbeCacheGeneration
            let probeNonce = script.nonce
            let probeText = Data(script.text.utf8)
            let task = Task<GitExecResult, any Error> {
                try await self.runBoundedScript(
                    probeText, feature: String(localized: "The Host Helper"), deadline: .seconds(40), remoteSeconds: 30,
                    timeoutMarkerPrefix: "__HEELER_HOST_HELPER_TIMEOUT_", timedOut: .timedOut,
                    priority: .background)
            }
            hostHelperProbeTask = (nonce: probeNonce, task: task)
            defer {
                if hostHelperProbeCacheGeneration == generation { hostHelperProbeTask = nil }
            }
            return try await task.value
        default:
            if Self.isMutatingHostHelperStep(script.step) {
                invalidateHostHelperProbeCache()
            }
        }
        defer {
            if Self.isMutatingHostHelperStep(script.step) {
                invalidateHostHelperProbeCache()
            }
        }
        return try await runBoundedScript(
            Data(script.text.utf8), feature: String(localized: "The Host Helper"), deadline: .seconds(40), remoteSeconds: 30,
            timeoutMarkerPrefix: "__HEELER_HOST_HELPER_TIMEOUT_", timedOut: .timedOut)
    }

    package func runHostHelperBinaryScript(_ script: HostHelperBinaryScript, input: Data) async throws -> GitExecResult {
        invalidateHostHelperProbeCache()
        defer { invalidateHostHelperProbeCache() }
        return try await runBoundedBinaryScript(
            command: script.command,
            input: input,
            feature: String(localized: "The Host Helper"),
            deadline: .seconds(40),
            remoteSeconds: 30,
            timeoutMarkerPrefix: "__HEELER_HOST_HELPER_TIMEOUT_",
            timedOut: .timedOut)
    }

    package func readHostHelperFile(at path: String, privateDirectory: String) async throws -> Data? {
        try await withNotificationFileRequestDeadline {
            guard await self.notificationConnectionIsAvailable() else {
                throw NotificationRegistrationError.readFailed(
                    detail: String(localized: "The SSH connection is unavailable."))
            }
            let operationID = UUID()
            return try await self.performNotificationFileRead(
                at: path, configDirectory: privateDirectory, operationID: operationID)
        }
    }

    package func readHostHelperFileUnchecked(at path: String) async throws -> Data? {
        do {
            return try await withNotificationFileRequestDeadline {
                guard await self.notificationConnectionIsAvailable() else { return nil }
                return try await self.performNotificationFileRead(
                    at: path, configDirectory: "", enforcesPermissions: false, operationID: UUID())
            }
        } catch {
            return nil
        }
    }

    package func knownHostHelperLayout() async -> HostHelperLayout? {
        await cachedHostHelperLayout.cachedValue
    }

    package func usageLimitsOnlySupport() async -> Bool? {
        usageLimitsOnlySupported
    }

    package func setUsageLimitsOnlySupport(_ supported: Bool) async {
        usageLimitsOnlySupported = supported
    }

    package func replaceHostHelperFile(_ contents: Data, at path: String, privateDirectory: String?) async throws {
        invalidateHostHelperProbeCache()
        defer { invalidateHostHelperProbeCache() }
        try await replaceHostFile(
            contents, at: path, privateDirectory: privateDirectory, enforcesPermissions: true)
    }

    private func replaceHostFile(
        _ contents: Data, at path: String, privateDirectory: String?, enforcesPermissions: Bool
    ) async throws {
        try await withNotificationFileRequestDeadline {
            guard await self.notificationConnectionIsAvailable() else {
                throw NotificationRegistrationError.writeFailed(
                    detail: String(localized: "The SSH connection is unavailable."))
            }
            let operationID = UUID()
            try await self.performNotificationFileReplace(
                contents, at: path, configDirectory: privateDirectory, operationID: operationID,
                enforcesPermissions: enforcesPermissions)
        }
    }
}

// MARK: - What the framed herdr-core transport uses of this connection
extension HeelerSSHTransport: HerdrCoreHostConnection {
    package nonisolated var skipsCorePlatformProbeForLocator: Bool {
        !isLikelyNativeWindows
    }

    package static func platformWithUnreadableHome(isWindowsHost: Bool) throws -> HostPlatform {
        guard isWindowsHost else { return .posix }
        throw TransportError.channelFailed(
            detail: String(localized: "Herdr Core: This Windows Host's home folder could not be read."))
    }

    /// The same answer the Herdr TUI path acts on (ADR 0018), and reading it turns on
    /// the Windows session budget.
    package func corePlatform() async throws -> HostPlatform {
        do {
            return try await hostPlatform()
        } catch TransportError.homeDirectoryUnresolvable {
            return try Self.platformWithUnreadableHome(isWindowsHost: isWindowsHost)
        } catch TransportError.hostFileTimedOut {
            throw TransportError.timedOut
        }
    }

    package func runWindowsCommand(_ command: String, for purpose: WindowsHostExec) async throws -> GitExecResult {
        let bound = purpose.bound
        let result = try await withRequestDeadline(timeout: bound) {
            try await self.runExec(command, timeout: bound)
        }
        return GitExecResult(stdout: result.stdout, stderr: result.stderr, exitStatus: result.exitStatus)
    }

    package func runWindowsScript(_ script: String, for purpose: WindowsHostExec) async throws -> GitExecResult {
        let bound = purpose.bound
        let result = try await withRequestDeadline(timeout: bound) {
            try await self.runExec(
                PowerShellCommand.runningStandardInput, input: PowerShellCommand.standardInput(script),
                timeout: bound, priority: purpose == .processRead ? .background : .normal)
        }
        return GitExecResult(stdout: result.stdout, stderr: result.stderr, exitStatus: result.exitStatus)
    }

    package func openCoreLinkExec(command: String) async throws -> any WindowsTerminalExecChannel {
        guard connected else {
            throw TransportError.sshUnreachable(detail: String(localized: "The SSH connection is closed."))
        }
        return try await channelAdmission.admitCoreExec {
            try await self.openCoreExec(command: command)
        }
    }

    package func openCoreCallExec(command: String) async throws -> any WindowsTerminalExecChannel {
        guard connected else {
            throw TransportError.sshUnreachable(detail: String(localized: "The SSH connection is closed."))
        }
        return try await channelAdmission.admitCoreCallExec {
            try await self.openCoreExec(command: command)
        }
    }

    private func openCoreExec(command: String) async throws -> any WindowsTerminalExecChannel {
        do {
            return try await connection.openExec(command: command, timeout: requestTimeout)
        } catch {
            throw await mapOperationError(error)
        }
    }

    /// One bounded exec, cut off on the Host if a `--version` hangs.
    package func runCoreLocator(_ script: Data) async throws -> GitExecResult {
        try await runBoundedScript(
            script, feature: String(localized: "Herdr Core Hosts"), deadline: .seconds(12), remoteSeconds: 8,
            timeoutMarkerPrefix: "__HEELER_CORE_LOCATOR_TIMEOUT_", timedOut: .timedOut)
    }

    /// One bounded exec, with room for slow startup files, cut off on the Host
    /// if one of them waits for input the exec never gives it.
    package func runCoreStart(_ script: Data) async throws -> GitExecResult {
        try await runBoundedScript(
            script, feature: String(localized: "Herdr Core Hosts"), deadline: .seconds(40), remoteSeconds: 30,
            timeoutMarkerPrefix: "__HEELER_CORE_START_TIMEOUT_", timedOut: .timedOut)
    }

    package func queryDevin(_ query: DevinSessionQuery) async throws -> DevinSessionPage {
        let result = try await runBoundedScript(query.script(), feature: String(localized: "Devin Chat"),
            deadline: .seconds(8), remoteSeconds: 5, timeoutMarkerPrefix: "__HEELER_DEVIN_STORE_TIMEOUT_",
            timedOut: .hostFileTimedOut, priority: .interactive)
        guard result.exitStatus == 0, result.stdout.count <= 1 << 20 else {
            throw TransportError.hostStoreUnreadable(detail: String(localized: "Check that Python 3 can read Devin’s session database on this Host."))
        }
        return try JSONDecoder().decode(DevinSessionPage.self, from: result.stdout)
    }

    package func foregroundDroid(pid: String, start: String, home: String, cwd: String) async throws -> DroidForegroundSession? {
        if try await hostPlatform() == .nativeWindows {
            return try await SSHOperationContext.withInteractive {
                try await DroidForegroundSession.readWindows(pid: pid, start: start, home: home) { [self] script in
                    try await runWindowsScript(script, for: .processRead)
                }
            }
        }
        guard Int32(pid).map({ $0 > 0 }) == true, RemoteFilePath.isAcceptable(home), RemoteFilePath.isAcceptable(cwd) else { return nil }
        let result = try await runBoundedScript(DroidForegroundSession.script(pid: pid, start: start, home: home, cwd: cwd),
            feature: String(localized: "Droid session"), deadline: .seconds(6), remoteSeconds: 4,
            timeoutMarkerPrefix: "__HEELER_DROID_SESSION_TIMEOUT_", timedOut: .hostFileTimedOut, priority: .interactive)
        guard result.exitStatus == 0, result.stdout.count <= 8192 else { return nil }
        return try? JSONDecoder().decode(DroidForegroundSession.self, from: result.stdout)
    }

    package func readProcesses(_ request: HostProcessReader.Request) async throws -> [String: HostProcessReader.Facts] {
        try await processReadCache.read(request) {
            try await self.fetchProcesses(request)
        }
    }

    private func fetchProcesses(_ request: HostProcessReader.Request) async throws -> [String: HostProcessReader.Facts] {
        if try await hostPlatform() == .nativeWindows {
            return try await HostProcessReader.readWindows(request) { [self] script in
                try await runWindowsScript(script, for: .processRead)
            }
        }
        let nonce = HostProcessReader.makeNonce()
        let result = try await runBoundedScript(
            HostProcessReader.script(request, nonce: nonce), feature: String(localized: "Agent permission modes"),
            deadline: .seconds(12), remoteSeconds: 8,
            timeoutMarkerPrefix: "__HEELER_PROCESS_READ_TIMEOUT_", timedOut: .hostFileTimedOut,
            priority: .background, batchSlot: "processes")
        guard result.exitStatus == 0 else { return [:] }
        return try HostProcessReader.parse(stdout: result.stdout, nonce: nonce, request: request)
    }

    package func scanConversations(_ request: HostConversationScan.Request) async throws -> HostConversationScan.Listing {
        guard try await hostPlatform() == .posix else {
            throw TransportError.hostFeatureUnavailable(feature: String(localized: "Resume Conversation"))
        }
        let result = try await runBoundedScript(
            try HostConversationScan.script(request), feature: String(localized: "Resume Conversation"),
            deadline: HostConversationScan.deadline, remoteSeconds: HostConversationScan.remoteSeconds,
            timeoutMarkerPrefix: "__HEELER_RESUME_SCAN_TIMEOUT_", timedOut: .hostFileTimedOut,
            priority: .background)
        guard result.exitStatus == 0 else {
            throw TransportError.hostFeatureUnavailable(feature: String(localized: "Resume Conversation"))
        }
        return try HostConversationScan.parse(stdout: result.stdout, request: request)
    }

    package func skimTranscript(_ request: HostTranscriptSkim.Request) async throws -> HostTranscriptSkim.Page {
        guard !transcriptSkimUnavailable, try await hostPlatform() == .posix, !transcriptSkimUnavailable else {
            throw TransportError.hostFeatureUnavailable(feature: String(localized: "Chat"))
        }
        let result = try await runBoundedScript(
            HostTranscriptSkim.script(request), feature: String(localized: "Chat"),
            deadline: HostTranscriptSkim.deadline, remoteSeconds: HostTranscriptSkim.remoteSeconds,
            timeoutMarkerPrefix: "__HEELER_CHAT_SKIM_TIMEOUT_", timedOut: .hostFileTimedOut, batchSlot: "skim")
        if result.exitStatus == HostTranscriptSkim.unavailableStatus {
            transcriptSkimUnavailable = true
            throw TransportError.hostFeatureUnavailable(feature: String(localized: "Chat"))
        }
        guard result.exitStatus == 0 else { throw HostTranscriptSkim.Failure.unusable }
        await HostReadBatch.current?.allowOpening()
        return try HostTranscriptSkim.parse(stdout: result.stdout, request: request)
    }

    package func scanSwarm(_ request: HostSwarmScan.Request) async throws -> HostSwarmScan.Page {
        guard !transcriptSkimUnavailable, try await hostPlatform() == .posix, !transcriptSkimUnavailable else {
            throw TransportError.hostFeatureUnavailable(feature: String(localized: "Chat"))
        }
        let result = try await runBoundedScript(
            HostSwarmScan.script(request), feature: String(localized: "Chat"),
            deadline: HostSwarmScan.deadline, remoteSeconds: HostSwarmScan.remoteSeconds,
            timeoutMarkerPrefix: "__HEELER_SWARM_SCAN_TIMEOUT_", timedOut: .hostFileTimedOut,
            priority: .background)
        if result.exitStatus == HostSwarmScan.unavailableStatus {
            transcriptSkimUnavailable = true
            throw TransportError.hostFeatureUnavailable(feature: String(localized: "Chat"))
        }
        guard result.exitStatus == 0 else { throw HostSwarmScan.Failure.unusable }
        return try HostSwarmScan.parse(stdout: result.stdout, request: request)
    }

    package func scanCommands(_ request: HostCommandScan.Request) async throws -> HostCommandScan.Answer {
        guard !transcriptSkimUnavailable, try await hostPlatform() == .posix, !transcriptSkimUnavailable else {
            throw TransportError.hostFeatureUnavailable(feature: String(localized: "Chat"))
        }
        let result = try await runBoundedScript(
            HostCommandScan.script(request), feature: String(localized: "Chat"),
            deadline: HostCommandScan.deadline, remoteSeconds: HostCommandScan.remoteSeconds,
            timeoutMarkerPrefix: "__HEELER_COMMAND_SCAN_TIMEOUT_", timedOut: .hostFileTimedOut,
            priority: .background, batchSlot: "commands")
        if result.exitStatus == HostCommandScan.unavailableStatus {
            transcriptSkimUnavailable = true
            throw TransportError.hostFeatureUnavailable(feature: String(localized: "Chat"))
        }
        guard result.exitStatus == 0 else { throw HostCommandScan.Failure.unusable }
        return try HostCommandScan.parse(stdout: result.stdout, request: request)
    }

    package func runHostProcessRead(_ script: Data) async throws -> GitExecResult {
        try await runBoundedScript(
            script, feature: String(localized: "Herdr Core Hosts"), deadline: .seconds(12), remoteSeconds: 8,
            timeoutMarkerPrefix: "__HEELER_PROCESS_READ_TIMEOUT_", timedOut: .timedOut,
            priority: .background)
    }

    /// One bounded exec, cut off on the Host if a startup file waits for input
    /// or a program's `--version` hangs.
    package func runAgentDiscovery(_ script: Data) async throws -> GitExecResult {
        try await runBoundedScript(
            script, feature: String(localized: "Herdr Core Hosts"), deadline: .seconds(25), remoteSeconds: 20,
            timeoutMarkerPrefix: "__HEELER_AGENT_DISCOVERY_TIMEOUT_", timedOut: .timedOut)
    }

    package func runHerdrAppControl(_ script: Data) async throws -> GitExecResult {
        try await runBoundedScript(
            script, feature: String(localized: "Herdr Core Hosts"), deadline: .seconds(12), remoteSeconds: 8,
            timeoutMarkerPrefix: "__HEELER_HERDR_APP_TIMEOUT_", timedOut: .timedOut)
    }

    /// A channel the link holds for as long as it lives. SSH reports a missing
    /// socket, a refused one and a forbidden path with the same error.
    package func openCoreLinkChannel(socketPath: String) async throws -> any HeelerSSHAPIChannel {
        guard connected else {
            throw TransportError.sshUnreachable(detail: String(localized: "The SSH connection is closed."))
        }
        return try await channelAdmission.admitCoreLink {
            try await self.openForwardedSocket(socketPath)
        }
    }

    private func openForwardedSocket(_ socketPath: String) async throws -> any HeelerSSHAPIChannel {
        do {
            return try await connection.openStreamLocal(socketPath: socketPath, timeout: requestTimeout)
        } catch SSHError.streamLocalOpenFailed {
            throw TransportError.streamLocalOpenFailed(path: socketPath)
        } catch {
            throw await mapOperationError(error)
        }
    }
}

// MARK: - What a Rex Host uses of this connection
/// Chat's reads are the Chat Host files above, and a staging is the one
/// under Attachment staging, as on every other Server Kind.
extension HeelerSSHTransport: RexHostConnection, RexHostProjects {
    package nonisolated var projects: (any RexHostProjects)? { self }

    package func discoverRexAgents() async throws -> HerdrCoreLaunch.InstalledAgents {
        let nonce = HostProcessReader.makeNonce()
        let executables = SupportedAgentKind.allCases.map(\.executable)
        let versioned = SupportedAgentKind.opencode.executable
        let onWindows: Bool
        if isWindowsHost {
            onWindows = true
        } else {
            onWindows = (try? await hostPlatform()) == .nativeWindows
        }
        let result: GitExecResult
        if onWindows {
            let command = HerdrCoreShellLaunch.windowsDiscoveryCommand(
                executables: executables, versionOf: versioned, nonce: nonce)
            result = try await runWindowsCommand(command, for: .agentDiscovery)
        } else {
            let script = HerdrCoreShellLaunch.discoveryScript(
                shell: nil, executables: executables, versionOf: versioned, nonce: nonce)
            result = try await runAgentDiscovery(script)
        }
        guard result.exitStatus == 0,
            let found = try? HerdrCoreLaunch.installedAgents(stdout: result.stdout, nonce: nonce)
        else {
            throw TransportError.malformedResponse(String(localized: "The Host's shell did not finish looking for Agents."))
        }
        return found
    }

    package func openWebSocket(socketPath: String) async throws -> any HostWebSocket {
        let channel = try await openRexDataChannel(socketPath: socketPath)
        var options = WebSocketLink.Options()
        options.maximumMessageBytes = 16 * 1024 * 1024
        options.readAheadBytes = 16 * 1024 * 1024
        options.handshakeDeadline = .seconds(5)
        let link = try await WebSocketLink.connect(over: channel, path: "/", subprotocol: nil, options: options)
        return HostWebSocketLink(link: link)
    }

    /// The control link holds the events slot, as a core link does.
    package func openRexControlChannel(socketPath: String) async throws -> any HeelerSSHAPIChannel {
        try await openCoreLinkChannel(socketPath: socketPath)
    }

    package func openRexDataChannel(socketPath: String) async throws -> any HeelerSSHAPIChannel {
        guard connected else {
            throw TransportError.sshUnreachable(detail: String(localized: "The SSH connection is closed."))
        }
        return try await channelAdmission.admitAttachLink {
            try await self.openForwardedSocket(socketPath)
        }
    }

    /// A native Windows server's control link: an exec of Rex's stdio bridge
    /// (`RexWindowsDial`) under the events slot, as herdr-core's `connect` is.
    /// A Windows pipe says the Host is native Windows, where each exec takes a
    /// `MaxSessions` slot that a Unix socket's channel does not, so the
    /// connection keeps under the Windows session budget from here.
    package func openRexControlExec(command: String) async throws -> any HeelerSSHAPIChannel {
        guard connected else {
            throw TransportError.sshUnreachable(detail: String(localized: "The SSH connection is closed."))
        }
        await configureWindowsHost()
        return try await channelAdmission.admitCoreLink {
            BootstrappedExecChannel(
                channel: try await self.openCoreExec(command: command),
                startupFailure: String(localized: "The command that reaches Rex did not start."))
        }
    }

    /// A native Windows server's data link, the same exec under an attach slot.
    package func openRexDataExec(command: String) async throws -> any HeelerSSHAPIChannel {
        guard connected else {
            throw TransportError.sshUnreachable(detail: String(localized: "The SSH connection is closed."))
        }
        await configureWindowsHost()
        return try await channelAdmission.admitAttachLink {
            BootstrappedExecChannel(
                channel: try await self.openCoreExec(command: command),
                startupFailure: String(localized: "The command that reaches Rex did not start."))
        }
    }

    /// One bounded exec that tests a file and lists sockets.
    package func runRexSocketCheck(_ script: Data) async throws -> GitExecResult {
        try await runBoundedScript(
            script, feature: String(localized: "Rex Hosts"), deadline: .seconds(12), remoteSeconds: 8,
            timeoutMarkerPrefix: "__HEELER_REX_SOCKET_CHECK_TIMEOUT_", timedOut: .timedOut)
    }

    /// The folder is made only as the last part of a directory that is there:
    /// an Agent's own directory is the program's to make. The file goes as a
    /// Host Helper's copy of it does, a 0600 temporary file renamed into place.
    package func placeHeelersExtension(_ contents: Data, inFolder folder: String) async throws {
        let normalizedFolder = RemoteFilePath.windowsForSFTP(folder)
        guard RemoteFilePath.isAcceptable(normalizedFolder),
            normalizedFolder.hasSuffix("/\(HostHelperScript.extensionFolderName)")
        else {
            throw TransportError.invalidDirectoryPath(path: folder)
        }
        let environment = try await hostFileEnvironment()
        if !environment.isWindows && normalizedFolder != folder {
            throw TransportError.invalidDirectoryPath(path: folder)
        }
        let timeout = requestTimeout
        try await withHostFileClient(path: normalizedFolder) { client, resolvedFolder in
            guard try await client.fileStatus(at: resolvedFolder, timeout: timeout) == nil else { return }
            try await client.createDirectory(at: resolvedFolder, permissions: 0o755, timeout: timeout)
        }
        try await replaceHostFile(
            contents, at: RemoteFilePath.join(normalizedFolder, HostHelperScript.extensionFileName),
            privateDirectory: nil, enforcesPermissions: !environment.isWindows)
    }

    package func runOpenCodeVersionScript(_ script: Data) async throws -> GitExecResult {
        try await runAgentDiscovery(script)
    }

    package func runOpenCodeVersionCommand(_ command: String) async throws -> GitExecResult {
        try await runWindowsCommand(command, for: .agentDiscovery)
    }
}

// MARK: - gh on the Host (ADR 0065)
extension HeelerSSHTransport {
    /// One bounded exec, whatever Server Kind the connection serves. The
    /// remote bound leaves room for a run in the exec and one in the
    /// desktop session after it; a run past it is not sent again. A write
    /// that fails once its exec was handed to SSH may have run, as a
    /// herdr-core mutation may, and says so.
    package func runGitHubScript(_ script: Data, isMutation: Bool) async throws -> GitExecResult {
        let handedOver = GitHubExecHandover()
        do {
            return try await runBoundedScript(
                script, feature: String(localized: "GitHub"), deadline: .seconds(60),
                remoteSeconds: GitHubCLIScript.execSeconds,
                timeoutMarkerPrefix: "__HEELER_GH_TIMEOUT_", timedOut: .hostFileTimedOut,
                dispatched: { handedOver.mark() })
        } catch TransportError.hostFileTimedOut {
            // Already an unknown outcome for a write, and it says why.
            throw TransportError.hostFileTimedOut
        } catch where isMutation && handedOver.isMarked {
            throw TransportError.coreMutationOutcomeUnknown
        }
    }
}

/// Tracks the shared session-file SFTP client and any condemned predecessors
/// still draining in-flight operations so a concurrent timeout or channel/SFTP
/// protocol failure immediately isolates the broken handle from subsequent
/// callers (`Retry` included) without releasing its admission lease early.
package struct SessionFileClientPool<Client: Sendable> {
    package struct Entry {
        package let id: UInt64
        package let client: Client
        package let lease: SSHChannelAdmissionLease
        package var readsInFlight = 0
        package var isCondemned = false
    }

    private var nextID: UInt64 = 0
    package private(set) var currentID: UInt64?
    private var entries: [UInt64: Entry] = [:]

    package var entryCount: Int { entries.count }

    package mutating func acquireCurrent() -> (id: UInt64, client: Client)? {
        guard let id = currentID, var entry = entries[id], !entry.isCondemned else {
            return nil
        }
        entry.readsInFlight += 1
        entries[id] = entry
        return (id, entry.client)
    }

    @discardableResult
    package mutating func install(client: Client, lease: SSHChannelAdmissionLease) -> UInt64 {
        nextID &+= 1
        let id = nextID
        entries[id] = Entry(id: id, client: client, lease: lease)
        currentID = id
        return id
    }

    package func isCurrentIdle(_ id: UInt64) -> Bool {
        guard currentID == id, let entry = entries[id] else { return false }
        return !entry.isCondemned && entry.readsInFlight == 0
    }

    package mutating func condemn(id: UInt64) -> Entry? {
        guard var entry = entries[id] else { return nil }
        entry.isCondemned = true
        if currentID == id {
            currentID = nil
        }
        if entry.readsInFlight == 0 {
            entries.removeValue(forKey: id)
            return entry
        }
        entries[id] = entry
        return nil
    }

    package mutating func finishRead(
        id: UInt64,
        retiresChannel: Bool
    ) -> (retired: Entry?, becameIdleCurrentID: UInt64?) {
        guard var entry = entries[id] else { return (nil, nil) }
        entry.readsInFlight = max(0, entry.readsInFlight - 1)
        if retiresChannel {
            entry.isCondemned = true
            if currentID == id {
                currentID = nil
            }
        }
        if entry.isCondemned {
            if entry.readsInFlight == 0 {
                entries.removeValue(forKey: id)
                return (entry, nil)
            }
            entries[id] = entry
            return (nil, nil)
        }
        entries[id] = entry
        let idleID = (currentID == id && entry.readsInFlight == 0) ? id : nil
        return (nil, idleID)
    }

    package mutating func takeIfIdle(id: UInt64) -> Entry? {
        guard isCurrentIdle(id) else { return nil }
        currentID = nil
        return entries.removeValue(forKey: id)
    }

    package mutating func drainAll() -> [Entry] {
        currentID = nil
        let drained = Array(entries.values)
        entries.removeAll()
        return drained
    }

    package init() {}
}

/// Whether a gh exec reached SSH, which decides what its failure means.
private final class GitHubExecHandover: Sendable {
    private let marked = Mutex(false)

    package func mark() { marked.withLock { $0 = true } }

    package var isMarked: Bool { marked.withLock { $0 } }
}

// MARK: - What a port preview uses of this connection
/// A direct-tcpip channel as the preview's proxy carries it.
private struct SSHPortPreviewStream: PortPreviewStream {
    package let channel: SSHDirectTCPIPChannel

    package func read() async throws -> Data? {
        while true {
            do {
                return try await channel.read(maximumBytes: 32 * 1024, timeout: .seconds(60))
            } catch SSHError.timedOut {
                continue
            }
        }
    }

    package func write(_ data: Data) async throws {
        try await channel.write(data, timeout: .seconds(60))
    }

    package func close() async {
        try? await channel.close(timeout: .seconds(5))
    }
}

extension HeelerSSHTransport: PortPreviewConnection {
    /// The target is the name `localhost`, for the Host's SSH server to
    /// resolve: it tries the IPv6 and the IPv4 loopback address in turn, and
    /// a development server often listens on only one of them.
    package func openLoopbackStream(port: UInt16) async throws -> any PortPreviewStream {
        guard connected else {
            throw PortPreviewFailure.unreachable(detail: String(localized: "The SSH connection is closed."))
        }
        do {
            return SSHPortPreviewStream(
                channel: try await connection.openDirectTCPIPStream(
                    endpoint: SSHEndpoint(host: "localhost", port: port), timeout: requestTimeout))
        } catch SSHError.forwardingDenied {
            throw PortPreviewFailure.forwardingDenied
        } catch SSHError.targetUnreachable {
            throw PortPreviewFailure.refused(port: Int(port))
        } catch {
            throw PortPreviewFailure(await mapOperationError(error))
        }
    }

    package func runListeningPortsRead(_ script: Data) async throws -> GitExecResult {
        try await runBoundedScript(
            script, feature: String(localized: "Ports"), deadline: .seconds(12), remoteSeconds: 8,
            timeoutMarkerPrefix: "__HEELER_PORTS_READ_TIMEOUT_", timedOut: .hostFileTimedOut,
            priority: .background)
    }

    package func answers() async -> Bool {
        guard connected else { return false }
        let alive = await connection.probeLiveness(
            recentActivityWindow: .seconds(3),
            timeout: .seconds(8))
        if !alive, !(await connection.isConnected) {
            connected = false
        }
        return alive
    }
}

extension HeelerSSHTransport {
    package func readHostSystemMetrics() async throws -> HostSystemMetrics {
        try requireConnected()
        let nonce = HostListeningPorts.makeNonce()
        let onWindows: Bool
        if isWindowsHost {
            onWindows = true
        } else {
            onWindows = (try? await hostPlatform()) == .nativeWindows
        }
        let result: GitExecResult
        if onWindows {
            result = try await runWindowsSystemMetricsRead(HostSystemMetricsProbe.windowsCommand(nonce: nonce))
        } else {
            result = try await runBoundedScript(
                HostSystemMetricsProbe.script(nonce: nonce), feature: String(localized: "System usage"),
                deadline: .seconds(12), remoteSeconds: 8,
                timeoutMarkerPrefix: "__HEELER_METRICS_READ_TIMEOUT_", timedOut: .hostFileTimedOut,
                priority: .background)
        }
        return try HostSystemMetricsProbe.parse(stdout: result.stdout, nonce: nonce)
    }

    private func runWindowsSystemMetricsRead(_ command: String) async throws -> GitExecResult {
        let bound = Duration.seconds(20)
        do {
            let result = try await withRequestDeadline(timeout: bound) {
                try await self.runExec(command, timeout: bound, priority: .background)
            }
            return GitExecResult(stdout: result.stdout, stderr: result.stderr, exitStatus: result.exitStatus)
        } catch TransportError.timedOut {
            throw TransportError.hostFileTimedOut
        }
    }
}
