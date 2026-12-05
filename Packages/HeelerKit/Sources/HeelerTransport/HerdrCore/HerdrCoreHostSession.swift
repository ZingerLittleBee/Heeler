import Foundation
import Synchronization

/// How long a refused channel is polled while a terminal holder restarts its
/// core, about three seconds after the core dies (ADR 0031).
package struct HerdrCoreHolderRestartPolicy: Sendable, Equatable {
    package var pollInterval: Duration
    package var window: Duration

    package static let `default` = HerdrCoreHolderRestartPolicy(
        pollInterval: .milliseconds(500), window: .seconds(5))

    package var polls: Int { Int(window / pollInterval) }

    package init(
        pollInterval: Duration,
        window: Duration
    ) {
        self.pollInterval = pollInterval
        self.window = window
    }
}

/// One element of the Host session's update stream, in the order it happened.
package enum HerdrCoreHostSessionUpdate: Sendable, Equatable {
    case status(EventsSessionStatus)
    /// A subscribe snapshot, which replaces the inventory. Every link gets
    /// one, and its core id says which core it came from.
    case snapshot(HerdrCoreSnapshot, coreID: String)
    case event(HerdrCoreEvent)
    case connectionHealthChanged
}

/// Owns a herdr-core Host's framed link, as `EventsSession` owns a Herdr TUI
/// Host's events channel. It reuses that session's reconnect and keepalive
/// policies and status, and suspends and resumes with the app the same way.
///
/// A link that ends while SSH stays up reopens on the same connection, without
/// leaving Connected, and a channel refused while the socket file is there is
/// polled across the holder's restart before it reads not running. Each link
/// takes a fresh cursor and snapshot; event numbers never carry over, since a
/// restarted core counts from zero.
///
/// Update required is never retried, and not running stays retryable with
/// backoff. Reconnecting only ever runs the locator and opens channels, so it
/// never starts a core, and a core the user stopped stays stopped (ADR 0031).
package actor HerdrCoreHostSession {
    package typealias Sleep = @Sendable (Duration) async throws -> Void

    private enum Phase {
        case suspended, active, ended
    }

    /// Statuses, snapshots and events in order. Finishes after `end()`. Bounded
    /// like `EventsSession.updates`: under overflow the oldest are shed and an
    /// `.event(.dropped)` marker takes their place, so the consumer resubscribes.
    package nonisolated let updates: AsyncStream<HerdrCoreHostSessionUpdate>
    private let updatesContinuation: AsyncStream<HerdrCoreHostSessionUpdate>.Continuation
    /// A signal that `currentLatency` holds a new sample.
    package nonisolated let latencyUpdates: AsyncStream<Void>
    private let latencyContinuation: AsyncStream<Void>.Continuation
    /// Written before the status that makes it observable, and cleared before
    /// any status that ends a connection, as `EventsSession.currentLatency` is.
    package nonisolated var currentLatency: Duration? { latencyBox.withLock { $0 } }
    private nonisolated let latencyBox = Mutex<Duration?>(nil)
    package nonisolated var currentRouteID: UUID? { routeIDBox.withLock { $0 } }
    private nonisolated let routeIDBox = Mutex<UUID?>(nil)
    package nonisolated var isCheckingConnection: Bool { checkingConnectionBox.withLock { $0 } }
    private nonisolated let checkingConnectionBox = Mutex(false)
    /// The Host's kernel, the last an attempt found. Written before the status of
    /// that attempt, so whoever reads the status knows what the attempt learned, and
    /// kept past it: a Host that stopped answering is still that machine.
    package nonisolated var currentKernel: String? { kernelBox.withLock { $0 } }
    private nonisolated let kernelBox = Mutex<String?>(nil)
    /// Advances with each new SSH connection, not with each link on one.
    package nonisolated var currentConnectionGeneration: UInt64 { generationBox.withLock { $0 } }
    private nonisolated let generationBox = Mutex<UInt64>(0)
    /// A signal that `currentLeakedEnvironment` holds a new answer.
    package nonisolated let leakedEnvironmentUpdates: AsyncStream<Void>
    private let leakedEnvironmentContinuation: AsyncStream<Void>.Continuation
    /// Which variables the connected core inherited, by name only (ADR 0034).
    /// Empty when it holds none of them and when the check could not tell.
    /// Cleared before any status that ends a connection, as `currentLatency` is.
    package nonisolated var currentLeakedEnvironment: Set<String> { leakedEnvironmentBox.withLock { $0 } }
    private nonisolated let leakedEnvironmentBox = Mutex<Set<String>>([])

    private let connect: @Sendable () async throws -> any HerdrCoreTransport
    private let reconnectPolicy: ReconnectPolicy
    private let keepalive: KeepalivePolicy?
    private let holderRestart: HerdrCoreHolderRestartPolicy
    private let initialLeakedEnvironmentDelay: Duration?
    private let sleep: Sleep

    /// Bounded probe deadline after an OS network path change, so a half-open
    /// dead link drops promptly instead of waiting out the full request timeout.
    package static let networkChangeProbeTimeout: Duration = .seconds(3)
    package static let foregroundRevalidateTimeout: Duration = .seconds(5)

    package static let probeSilence: Duration = .seconds(20)

    private var phase: Phase = .suspended
    private var currentTransport: (any HerdrCoreTransport)?
    private var hasEstablishedConnection = false
    /// A swallowed request or silent link: the next reconnect redials SSH.
    private var transportSuspect = false
    private var skipNextReconnectDelay = false
    private var pendingKeepaliveFailure: TransportError?
    /// Whether the last status said Connected. A link reopening on the same
    /// connection stays there, so a core restart never reads as a lost Host.
    private var isAnnouncedConnected = false
    private var resubscribeRequested = false
    private var liveStream: HerdrCoreEventStream?
    /// Whose snapshot came last on this connection, which outlasts a link that
    /// ended. Nil on a connection with none yet.
    private var liveCoreID: String?
    /// A line arrived since the keepalive last looked, heartbeats included.
    package private(set) var hasTrafficSinceLastKeepalive = false
    private var lastLineAt = ContinuousClock.now
    private var activationGeneration: UInt64 = 0
    private var runTask: Task<Void, Never>?
    private var keepaliveTask: Task<Void, Never>?
    private var leakedEnvironmentTask: Task<Void, Never>?
    private var prefetchedDesktopDocument: (coreID: String, task: Task<HerdrCoreDesktopDocumentRead?, Never>)?
    package static let defaultInitialLeakedEnvironmentDelay: Duration = .seconds(1)
    private var connectionProbe: (id: UUID, deadline: ContinuousClock.Instant, task: Task<Bool, Never>)?
    private var skipDelayOnProbeFailure = false
    private var backoffSleep: Task<Void, any Error>?
    private var backoffGeneration: UInt64?
    private var lifecycleTransition: Task<Void, Never>?
    private var terminalTransportWaiters: [TerminalTransportWaiter] = []
    /// What stopped this activation, for a terminal asking after it stopped.
    private var terminalTransportFailure: TransportError?

    private struct TerminalTransportWaiter {
        package let id: UUID
        /// Nil: asked while suspended, so it belongs to the next activation.
        /// Otherwise pinned to the one it asked in, as `EventsSession` pins
        /// them, so a retry never hands it a later connection unasked.
        package let activationGeneration: UInt64?
        package let continuation: CheckedContinuation<(any HerdrCoreTransport, UInt64, String), any Error>
    }

    package init(
        connect: @escaping @Sendable () async throws -> any HerdrCoreTransport,
        reconnectPolicy: ReconnectPolicy = .default,
        keepalive: KeepalivePolicy? = .default,
        holderRestart: HerdrCoreHolderRestartPolicy = .default,
        updatesBufferLimit: Int = HerdrCoreEventStream.bufferLimit,
        initialLeakedEnvironmentDelay: Duration? = HerdrCoreHostSession.defaultInitialLeakedEnvironmentDelay,
        sleep: @escaping Sleep = { try await Task.sleep(for: $0) }
    ) {
        self.connect = connect
        self.reconnectPolicy = reconnectPolicy
        self.keepalive = keepalive
        self.holderRestart = holderRestart
        self.initialLeakedEnvironmentDelay = initialLeakedEnvironmentDelay
        self.sleep = sleep
        (updates, updatesContinuation) = AsyncStream.makeStream(
            of: HerdrCoreHostSessionUpdate.self,
            bufferingPolicy: .bufferingNewest(updatesBufferLimit))
        (latencyUpdates, latencyContinuation) = AsyncStream.makeStream(
            of: Void.self, bufferingPolicy: .bufferingNewest(1))
        (leakedEnvironmentUpdates, leakedEnvironmentContinuation) = AsyncStream.makeStream(
            of: Void.self, bufferingPolicy: .bufferingNewest(1))
    }

    // MARK: Lifecycle

    /// Activates the session, initially or after `suspend()`. No-op while
    /// active or ended.
    package func resume() async {
        await enqueueLifecycleTransition { await self.activate() }
    }

    /// Restarts the activation, for a stopped loop or a user's Retry.
    package func retry() async {
        await enqueueLifecycleTransition { await self.restart() }
    }

    /// Asks a link that believes it is alive, on a foreground return or network
    /// change. A failed ask goes down the keepalive's path.
    package func revalidate(timeout: Duration? = nil) async {
        guard phase == .active, let stream = liveStream, let transport = currentTransport else { return }
        checkConnection(on: stream, transport: transport, timeout: timeout ?? Self.foregroundRevalidateTimeout)
    }

    /// Takes the link and the connection down until `resume()`.
    package func suspend() async {
        await enqueueLifecycleTransition { await self.deactivate() }
    }

    /// Stops an attempt in flight or its backoff. A live link is left alone.
    package func cancelConnecting() async {
        await enqueueLifecycleTransition { await self.stopConnecting() }
    }

    package func end() async {
        await enqueueLifecycleTransition { await self.finish() }
    }

    /// Takes a fresh snapshot on the same link, for a consumer that lost
    /// updates. No-op without a live link: the next one brings its own.
    package func resubscribe() async {
        guard phase == .active, let stream = liveStream else { return }
        resubscribeRequested = true
        await stream.end()
    }

    package func takePrefetchedDesktopDocument(for coreID: String) async -> HerdrCoreDesktopDocumentRead? {
        guard let prefetched = prefetchedDesktopDocument, prefetched.coreID == coreID else {
            return nil
        }
        prefetchedDesktopDocument = nil
        return await prefetched.task.value
    }

    /// Runs one call on the installed transport. Unlike `EventsSession` it
    /// never retries: a mutation that may have left must not be sent twice.
    package func withTransport<Value: Sendable>(
        _ operation: @Sendable (any HerdrCoreTransport) async throws -> Value
    ) async throws -> Value {
        guard let currentTransport else {
            throw TransportError.sshUnreachable(detail: String(localized: "The Host is not connected."))
        }
        return try await operation(currentTransport)
    }

    /// `withTransport` for an action on an address `coreID`'s inventory listed.
    /// The Console reads a snapshot after this session has it, so a tap can still
    /// mean the core before. A connection with no snapshot yet may reach any core.
    /// Throws `.herdrCoreInventoryStale`, with nothing sent, for both. A link that
    /// reopens under the call is the transport's own check.
    package func withTransport<Value: Sendable>(
        servingCore coreID: String?,
        _ operation: @Sendable (any HerdrCoreTransport) async throws -> Value
    ) async throws -> Value {
        guard currentTransport == nil || (coreID != nil && coreID == liveCoreID) else {
            throw TransportError.herdrCoreInventoryStale
        }
        return try await withTransport(operation)
    }

    /// Runs one terminal's whole session once this Host has a live link, on
    /// that link and no other. It gets the connection's generation and the core
    /// behind the link, and waits out a reconnect, since a terminal opened
    /// meanwhile has nothing else to do. It fails with whatever stopped the session.
    package func withTerminalTransport<Value: Sendable>(
        _ operation: @Sendable (any HerdrCoreTransport, UInt64, String) async throws -> Value
    ) async throws -> Value {
        let (transport, generation, coreID) = try await awaitTerminalTransport()
        return try await operation(transport, generation, coreID)
    }

    private func awaitTerminalTransport() async throws -> (any HerdrCoreTransport, UInt64, String) {
        let id = UUID()
        try Task.checkCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else if phase == .ended {
                    continuation.resume(throwing: TransportError.cancelled)
                } else if phase == .active, liveStream != nil, !transportSuspect, let currentTransport,
                    let liveCoreID
                {
                    continuation.resume(returning: (currentTransport, currentConnectionGeneration, liveCoreID))
                } else if phase == .active, let terminalTransportFailure {
                    continuation.resume(throwing: terminalTransportFailure)
                } else {
                    terminalTransportWaiters.append(
                        TerminalTransportWaiter(
                            id: id,
                            activationGeneration: phase == .active ? activationGeneration : nil,
                            continuation: continuation))
                }
            }
        } onCancel: {
            Task { await self.cancelTerminalTransportWaiter(id) }
        }
    }

    /// Terminals waiting for a link, which tests wait on.
    package var terminalTransportWaiterCount: Int { terminalTransportWaiters.count }

    private func cancelTerminalTransportWaiter(_ id: UUID) {
        guard let index = terminalTransportWaiters.firstIndex(where: { $0.id == id }) else { return }
        terminalTransportWaiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }

    private func resumeTerminalTransportWaiters(with transport: any HerdrCoreTransport, coreID: String) {
        let waiters = terminalTransportWaiters
        terminalTransportWaiters = []
        for waiter in waiters {
            if let pinned = waiter.activationGeneration, pinned != activationGeneration {
                waiter.continuation.resume(throwing: TransportError.cancelled)
            } else {
                waiter.continuation.resume(returning: (transport, currentConnectionGeneration, coreID))
            }
        }
    }

    /// This activation is going away, so those pinned to it will get no link from
    /// it. One asked while suspended waits on for the next activation.
    private func failPinnedTerminalTransportWaiters(_ failure: TransportError) {
        let waiters = terminalTransportWaiters.filter { $0.activationGeneration != nil }
        terminalTransportWaiters.removeAll { $0.activationGeneration != nil }
        for waiter in waiters { waiter.continuation.resume(throwing: failure) }
    }

    /// The run stopped for good and no later activation comes without someone
    /// asking, so nobody waiting will get a link, whenever they asked.
    private func stopRun(with failure: TransportError) {
        terminalTransportFailure = failure
        let waiters = terminalTransportWaiters
        terminalTransportWaiters = []
        for waiter in waiters { waiter.continuation.resume(throwing: failure) }
        yieldUpdate(.status(.failed(failure)))
    }

    private func activate() {
        guard phase == .suspended else { return }
        phase = .active
        terminalTransportFailure = nil
        activationGeneration &+= 1
        let generation = activationGeneration
        yieldUpdate(.status(.connecting))
        runTask = Task { await self.run(generation: generation) }
    }

    private func restart() async {
        guard phase == .active else {
            activate()
            return
        }
        terminalTransportFailure = nil
        activationGeneration &+= 1
        let generation = activationGeneration
        yieldUpdate(.status(.connecting))
        await windDown(abandon: true)
        guard phase == .active, activationGeneration == generation else { return }
        runTask = Task { await self.run(generation: generation) }
    }

    private func deactivate() async {
        guard phase == .active else { return }
        phase = .suspended
        await windDown()
        yieldUpdate(.status(.suspended))
    }

    private func stopConnecting() async {
        guard liveStream == nil else { return }
        await deactivate()
    }

    private func finish() async {
        guard phase != .ended else { return }
        phase = .ended
        await windDown()
        let waiters = terminalTransportWaiters
        terminalTransportWaiters = []
        for waiter in waiters { waiter.continuation.resume(throwing: TransportError.cancelled) }
        yieldUpdate(.status(.ended))
        updatesContinuation.finish()
        latencyContinuation.finish()
        leakedEnvironmentContinuation.finish()
    }

    private func yieldUpdate(_ update: HerdrCoreHostSessionUpdate) {
        if case .status(let status) = update {
            isAnnouncedConnected = status == .connected
            checkingConnectionBox.withLock { $0 = false }
            if status != .connected {
                latencyBox.withLock { $0 = nil }
                routeIDBox.withLock { $0 = nil }
                leakedEnvironmentBox.withLock { $0 = [] }
            }
        }
        guard case .dropped = updatesContinuation.yield(update) else { return }
        _ = updatesContinuation.yield(.event(.dropped))
    }

    private func enqueueLifecycleTransition(_ transition: @escaping @Sendable () async -> Void) async {
        let previous = lifecycleTransition
        let task = Task {
            await previous?.value
            await transition()
        }
        lifecycleTransition = task
        await task.value
    }

    // MARK: The link

    private func run(generation: UInt64) async {
        var attempt = 0
        /// Links in a row that ended before anything arrived on them. One is a
        /// core restarting; more would be a hot loop without a backoff.
        var silentLinkEnds = 0
        /// One holder window per outage: a socket file left behind by a crash
        /// would otherwise add it to every retry.
        var mayAwaitHolder = true
        while activationIsCurrent(generation) {
            let transport: any HerdrCoreTransport
            let stream: HerdrCoreEventStream
            var prefetchedDocumentTask: Task<HerdrCoreDesktopDocumentRead?, Never>?
            do {
                transport = try await ensureTransport(for: generation)
                if mayAwaitHolder {
                    _ = try await transport.helloAcrossHolderRestart(
                        policy: holderRestart, sleep: sleep,
                        isWanted: { await self.activationIsCurrent(generation) })
                } else {
                    _ = try await transport.hello()
                }
                guard activationIsCurrent(generation) else { break }
                let docTask = Task<HerdrCoreDesktopDocumentRead?, Never> {
                    try? await transport.readDesktopDocument()
                }
                prefetchedDocumentTask = docTask
                if !isAnnouncedConnected {
                    async let latencyProbe = measureLatency(on: transport)
                    async let subscribeAttempt: Result<HerdrCoreEventStream, any Error> = {
                        do { return .success(try await transport.subscribeEvents()) }
                        catch { return .failure(error) }
                    }()
                    let latency: Duration
                    do {
                        latency = try await latencyProbe
                    } catch {
                        docTask.cancel()
                        if case .success(let orphaned) = await subscribeAttempt {
                            await orphaned.end()
                        }
                        throw error
                    }
                    guard activationIsCurrent(generation) else {
                        docTask.cancel()
                        if case .success(let orphaned) = await subscribeAttempt {
                            await orphaned.end()
                        }
                        break
                    }
                    await noteKernel()
                    guard activationIsCurrent(generation) else {
                        docTask.cancel()
                        if case .success(let orphaned) = await subscribeAttempt {
                            await orphaned.end()
                        }
                        break
                    }
                    latencyBox.withLock { $0 = latency }
                    latencyContinuation.yield()
                    routeIDBox.withLock { $0 = transport.routeID }
                    yieldUpdate(.status(.connected))
                    checkLeakedEnvironment(
                        on: transport,
                        generation: generation,
                        delay: initialLeakedEnvironmentDelay)
                    stream = try await subscribeAttempt.get()
                } else {
                    checkLeakedEnvironment(
                        on: transport,
                        generation: generation,
                        delay: initialLeakedEnvironmentDelay)
                    stream = try await transport.subscribeEvents()
                }
            } catch {
                prefetchedDocumentTask?.cancel()
                await noteKernel()
                guard activationIsCurrent(generation) else { break }
                let failure = Self.transportFailure(error)
                if failure == .timedOut { transportSuspect = true }
                if case .herdrCoreNotRunning = failure { mayAwaitHolder = false }
                guard failure.isRetryable else {
                    stopRun(with: failure)
                    return
                }
                attempt += 1
                await emitReconnectingAndBackOff(attempt: attempt, failure: failure, generation: generation)
                continue
            }
            guard activationIsCurrent(generation) else {
                prefetchedDocumentTask?.cancel()
                await stream.end()
                break
            }
            mayAwaitHolder = true
            liveStream = stream
            liveCoreID = stream.coreID
            prefetchedDesktopDocument?.task.cancel()
            if let prefetchedDocumentTask {
                prefetchedDesktopDocument = (coreID: stream.coreID, task: prefetchedDocumentTask)
            } else {
                prefetchedDesktopDocument = nil
            }
            pendingKeepaliveFailure = nil
            hasTrafficSinceLastKeepalive = false
            setCheckingConnection(false)
            yieldUpdate(.snapshot(stream.snapshot, coreID: stream.coreID))
            startKeepalive(stream: stream, transport: transport)
            resumeTerminalTransportWaiters(with: transport, coreID: stream.coreID)

            var linkCarriedTraffic = false
            var streamFailure: TransportError?
            do {
                for try await event in stream.events {
                    guard activationIsCurrent(generation) else { break }
                    hasTrafficSinceLastKeepalive = true
                    lastLineAt = .now
                    linkCarriedTraffic = true
                    switch event {
                    case .heartbeat, .unknown:
                        // A kind this app does not know says nothing of those it does.
                        break
                    case .dropped:
                        // Deltas can no longer be trusted: start over from a snapshot.
                        resubscribeRequested = true
                        await stream.end()
                    case .created:
                        yieldUpdate(.event(event))
                        // The link's first Terminal starts the hold it inherits from.
                        checkLeakedEnvironment(on: transport, generation: generation)
                    default:
                        yieldUpdate(.event(event))
                    }
                }
            } catch {
                streamFailure = Self.transportFailure(error)
            }
            if liveStream === stream {
                stopKeepalive()
                cancelConnectionProbe()
                liveStream = nil
            }
            guard activationIsCurrent(generation) else { break }
            if resubscribeRequested {
                resubscribeRequested = false
                continue
            }
            if linkCarriedTraffic { attempt = 0 }
            silentLinkEnds = linkCarriedTraffic ? 0 : silentLinkEnds + 1
            if let keepaliveFailure = pendingKeepaliveFailure {
                pendingKeepaliveFailure = nil
                attempt += 1
                await emitReconnectingAndBackOff(attempt: attempt, failure: keepaliveFailure, generation: generation)
                continue
            }
            let failure = streamFailure ?? .channelFailed(detail: HerdrCoreLink.closedDetail)
            guard failure.isRetryable else {
                stopRun(with: failure)
                return
            }
            if !transportSuspect, await transport.isConnected, silentLinkEnds < 2 { continue }
            attempt += 1
            await emitReconnectingAndBackOff(attempt: attempt, failure: failure, generation: generation)
        }
    }

    /// The locator already ran on this connection, if it got that far, so this reads
    /// no Host. A stopped or refused core has no snapshot to read this at.
    private func noteKernel() async {
        guard let kernel = await currentTransport?.lastKernel() else { return }
        kernelBox.withLock { $0 = kernel }
    }

    private func checkLeakedEnvironment(
        on transport: any HerdrCoreTransport,
        generation: UInt64,
        delay: Duration? = nil
    ) {
        leakedEnvironmentTask?.cancel()
        leakedEnvironmentTask = Task { [weak self, sleep] in
            if let delay, delay > .zero {
                do {
                    try await sleep(delay)
                } catch {
                    return
                }
                guard !Task.isCancelled, await self?.activationIsCurrent(generation) == true else { return }
            }
            guard let names = await transport.leakedEnvironmentNames() else { return }
            await self?.publishLeakedEnvironment(names, generation: generation)
        }
    }

    private func publishLeakedEnvironment(_ names: Set<String>, generation: UInt64) {
        guard activationIsCurrent(generation), isAnnouncedConnected else { return }
        leakedEnvironmentBox.withLock { $0 = names }
        leakedEnvironmentContinuation.yield()
    }

    private func ensureTransport(for generation: UInt64) async throws -> any HerdrCoreTransport {
        if let transport = currentTransport {
            if !transportSuspect, await transport.isConnected { return transport }
            currentTransport = nil
            liveCoreID = nil
            isAnnouncedConnected = false
            await transport.abandon()
        }
        let transport = try await connect()
        guard activationIsCurrent(generation) else {
            try? await transport.close()
            throw TransportError.cancelled
        }
        transportSuspect = false
        currentTransport = transport
        if hasEstablishedConnection {
            generationBox.withLock { $0 &+= 1 }
        } else {
            hasEstablishedConnection = true
        }
        return transport
    }

    private func activationIsCurrent(_ generation: UInt64) -> Bool {
        phase == .active && activationGeneration == generation && !Task.isCancelled
    }

    private func emitReconnectingAndBackOff(
        attempt: Int, failure: TransportError, generation: UInt64
    ) async {
        if skipNextReconnectDelay {
            skipNextReconnectDelay = false
            yieldUpdate(.status(.reconnecting(attempt: attempt, delay: .zero, failure: failure)))
            return
        }
        let delay = reconnectPolicy.delay(beforeAttempt: attempt)
        yieldUpdate(.status(.reconnecting(attempt: attempt, delay: delay, failure: failure)))
        let backoff = Task { [sleep] in try await sleep(delay) }
        backoffSleep = backoff
        backoffGeneration = generation
        try? await backoff.value
        if backoffGeneration == generation {
            backoffSleep = nil
            backoffGeneration = nil
        }
    }

    /// Ends the activation and closes everything. The run task is cancelled but
    /// not awaited, since a stalled SSH operation may ignore cancellation;
    /// generation checks make any late result harmless.
    private func windDown(abandon: Bool = false) async {
        failPinnedTerminalTransportWaiters(.cancelled)
        backoffSleep?.cancel()
        backoffSleep = nil
        backoffGeneration = nil
        stopKeepalive()
        cancelConnectionProbe()
        leakedEnvironmentTask?.cancel()
        leakedEnvironmentTask = nil
        prefetchedDesktopDocument?.task.cancel()
        prefetchedDesktopDocument = nil
        let task = runTask
        runTask = nil
        task?.cancel()
        let stream = liveStream
        liveStream = nil
        liveCoreID = nil
        let transport = currentTransport
        currentTransport = nil
        if abandon {
            if let transport {
                await transport.abandon()
            }
            await stream?.end()
        } else {
            await stream?.end()
            if let transport {
                try? await transport.close()
            }
        }
        transportSuspect = false
        skipNextReconnectDelay = false
        pendingKeepaliveFailure = nil
        resubscribeRequested = false
    }

    // MARK: Keepalive

    private func startKeepalive(stream: HerdrCoreEventStream, transport: any HerdrCoreTransport) {
        guard let keepalive else { return }
        keepaliveTask = Task { [sleep] in
            var intervalStarted = ContinuousClock.now
            while !Task.isCancelled {
                do { try await sleep(keepalive.interval) } catch { break }
                if Task.isCancelled { break }
                let hadEventTraffic = await self.takeTraffic()
                let hadTerminalTraffic = transport.lastStreamActivity.map { $0 > intervalStarted } ?? false
                intervalStarted = ContinuousClock.now
                if !hadEventTraffic {
                    guard hadTerminalTraffic else {
                        await self.keepaliveDidFail(.timedOut, on: stream)
                        break
                    }
                    guard let probe = self.checkConnection(
                        on: stream, transport: transport, timeout: keepalive.timeout)
                    else { break }
                    guard await probe.value else { break }
                    continue
                }
                guard let probe = self.checkConnection(on: stream, transport: transport) else { break }
                _ = await probe.value
            }
        }
    }

    private func stopKeepalive() {
        keepaliveTask?.cancel()
        keepaliveTask = nil
    }

    private func cancelConnectionProbe() {
        connectionProbe?.task.cancel()
        connectionProbe = nil
        skipDelayOnProbeFailure = false
    }

    @discardableResult
    private func checkConnection(
        on stream: HerdrCoreEventStream, transport: any HerdrCoreTransport, timeout overrideTimeout: Duration? = nil
    ) -> Task<Bool, Never>? {
        guard phase == .active, liveStream === stream else { return nil }
        let deadline = ContinuousClock.now.advanced(by: overrideTimeout ?? (keepalive ?? .default).timeout)
        if let probe = connectionProbe {
            if overrideTimeout != nil { skipDelayOnProbeFailure = true }
            guard overrideTimeout != nil, probe.deadline > deadline else { return probe.task }
            probe.task.cancel()
            connectionProbe = nil
        }
        let id = UUID()
        let generation = activationGeneration
        skipDelayOnProbeFailure = overrideTimeout != nil
        let task = Task {
            let answered = await self.runConnectionProbe(
                on: stream, transport: transport, id: id, generation: generation, overrideTimeout: overrideTimeout)
            if self.connectionProbe?.id == id {
                self.connectionProbe = nil
                self.skipDelayOnProbeFailure = false
            }
            return answered
        }
        connectionProbe = (id, deadline, task)
        return task
    }

    private func runConnectionProbe(
        on stream: HerdrCoreEventStream, transport: any HerdrCoreTransport, id: UUID, generation: UInt64,
        overrideTimeout: Duration?
    ) async -> Bool {
        let policy = keepalive ?? .default
        let started = ContinuousClock.now
        let warning = Task {
            do { try await Task.sleep(for: policy.warningDelay) } catch { return }
            guard probeIsCurrent(id, on: stream, generation: generation) else { return }
            setCheckingConnection(true)
        }
        defer { warning.cancel() }
        do {
            let latency: Duration
            if let overrideTimeout {
                latency = try await AsyncDeadline.run(for: overrideTimeout) {
                    try await self.measureLatency(on: transport, deadline: overrideTimeout)
                }
            } else {
                latency = try await AsyncDeadline.run(
                    for: Self.probeSilence, sleep: { try await self.awaitSilence($0, since: started) }
                ) {
                    try await self.measureLatency(on: transport, deadline: policy.timeout)
                }
            }
            guard probeIsCurrent(id, on: stream, generation: generation) else { return false }
            publishLatency(latency, measuredOn: stream)
            setCheckingConnection(false)
            return true
        } catch is CancellationError {
            return false
        } catch TransportError.cancelled {
            return false
        } catch {
            guard probeIsCurrent(id, on: stream, generation: generation) else { return false }
            if skipDelayOnProbeFailure { skipNextReconnectDelay = true }
            let failure: TransportError = error is AsyncDeadlineError
                ? .timedOut : Self.transportFailure(error)
            await keepaliveDidFail(failure, on: stream)
            return false
        }
    }

    private func awaitSilence(_ silence: Duration, since start: ContinuousClock.Instant) async throws {
        var quietSince = max(latestActivity(), start)
        while true {
            try await Task.sleep(until: quietSince.advanced(by: silence), clock: .continuous)
            let latest = max(latestActivity(), start)
            guard latest > quietSince else { return }
            quietSince = latest
        }
    }

    private func latestActivity() -> ContinuousClock.Instant {
        if let streamActivity = currentTransport?.lastStreamActivity, streamActivity > lastLineAt {
            return streamActivity
        }
        return lastLineAt
    }

    private func probeIsCurrent(_ id: UUID, on stream: HerdrCoreEventStream, generation: UInt64) -> Bool {
        connectionProbe?.id == id && activationIsCurrent(generation) && liveStream === stream
    }

    private func setCheckingConnection(_ checking: Bool) {
        guard isCheckingConnection != checking else { return }
        checkingConnectionBox.withLock { $0 = checking }
        if checking { latencyBox.withLock { $0 = nil } }
        yieldUpdate(.connectionHealthChanged)
    }

    private func takeTraffic() -> Bool {
        defer { hasTrafficSinceLastKeepalive = false }
        return hasTrafficSinceLastKeepalive
    }

    @discardableResult
    private func publishLatency(_ latency: Duration, measuredOn stream: HerdrCoreEventStream) -> Bool {
        guard phase == .active, liveStream === stream else { return false }
        latencyBox.withLock { $0 = latency }
        latencyContinuation.yield()
        return true
    }

    private func measureLatency(on transport: any HerdrCoreTransport) async throws -> Duration {
        let started = ContinuousClock.now
        _ = try await transport.serverStatus()
        return started.duration(to: .now)
    }

    private func measureLatency(on transport: any HerdrCoreTransport, deadline: Duration) async throws -> Duration {
        let started = ContinuousClock.now
        _ = try await transport.serverStatus(deadline: deadline)
        return started.duration(to: .now)
    }

    private func keepaliveDidFail(_ failure: TransportError, on stream: HerdrCoreEventStream) async {
        guard phase == .active, liveStream === stream else { return }
        transportSuspect = true
        pendingKeepaliveFailure = failure
        if let transport = currentTransport {
            currentTransport = nil
            await transport.abandon()
        }
        await stream.end()
    }

    /// Its own mapping: a core asking for an update is never retried, and a
    /// mutation's unknown outcome is never read as a broken link.
    private static func transportFailure(_ error: any Error) -> TransportError {
        if let failure = error as? TransportError { return failure }
        if error is HerdrCoreUpdateRequired {
            return .herdrCoreUpdateRequired(command: "herdr-core update")
        }
        if let rejection = error as? HerdrAPIError {
            return .apiRejected(code: rejection.code, message: rejection.message)
        }
        if case DeviceKeyStoreError.storedKeyCorrupt = error { return .deviceKeyCorrupt }
        if case RSAKeyStoreError.storedKeyCorrupt = error { return .rsaKeyCorrupt }
        return .channelFailed(detail: String(describing: error))
    }
}
