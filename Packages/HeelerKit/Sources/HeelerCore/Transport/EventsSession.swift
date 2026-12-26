import Foundation
import Synchronization

/// Bounded backoff for transient events-channel failures (#18): capped
/// exponential delay, unlimited attempts. Action-required failures stop and
/// surface their exact cause instead of burning retries forever.
package struct ReconnectPolicy: Sendable, Equatable {
    package var initialDelay: Duration
    package var multiplier: Int
    package var maxDelay: Duration
    package var jitterFraction: Double = 0

    package static let `default` = ReconnectPolicy(
        initialDelay: .seconds(1), multiplier: 2, maxDelay: .seconds(30), jitterFraction: 0.25)

    package init(
        initialDelay: Duration,
        multiplier: Int,
        maxDelay: Duration,
        jitterFraction: Double = 0
    ) {
        self.initialDelay = initialDelay
        self.multiplier = multiplier
        self.maxDelay = maxDelay
        self.jitterFraction = jitterFraction
    }

    package func baseDelay(beforeAttempt attempt: Int) -> Duration {
        let factor = max(multiplier, 1)
        var delay = initialDelay
        var remaining = attempt - 1
        while remaining > 0, delay < maxDelay {
            delay = delay * factor
            remaining -= 1
        }
        return min(delay, maxDelay)
    }

    package func delay(beforeAttempt attempt: Int) -> Duration {
        var generator = SystemRandomNumberGenerator()
        return delay(beforeAttempt: attempt, using: &generator)
    }

    package func delay<G: RandomNumberGenerator>(
        beforeAttempt attempt: Int,
        using generator: inout G
    ) -> Duration {
        let base = baseDelay(beforeAttempt: attempt)
        let clampedJitter = min(max(jitterFraction, 0), 1)
        guard clampedJitter > 0, base > .zero else { return base }
        let unit = Double.random(in: -clampedJitter ... clampedJitter, using: &generator)
        let seconds = Double(base.components.seconds) + Double(base.components.attoseconds) * 1e-18
        let jittered = Duration.seconds(max(0, seconds * (1.0 + unit)))
        return min(jittered, maxDelay)
    }
}

/// Keepalive for the events session (#18). The Transport seam deliberately
/// exposes no SSH-specific keepalive machinery, so the session pings herdr
/// over the ordinary RPC path instead — which is also the stronger check: it
/// generates SSH traffic that keeps NAT mappings alive and exercises the
/// whole path (SSH + the forwarded socket + herdr). Its soft deadline warns
/// without cancelling the channel; the hard deadline bounds recovery.
package struct KeepalivePolicy: Sendable, Equatable {
    /// Idle time between pings while the events channel is live. Pings are
    /// skipped while real traffic within the interval — a successful RPC or
    /// an arriving event — already proves the connection alive; both of the
    /// ping's jobs (liveness detection, NAT-mapping refresh) are done by
    /// that traffic.
    package var interval: Duration

    /// The first deadline only warns and blocks input; the same read-only
    /// probe may still recover without cancelling its SSH channel. A request
    /// that already ran out its own deadline has spent `warningDelay` in
    /// silence, so its probe warns at once and gets what remains of `timeout`.
    package var warningDelay: Duration = .seconds(15)
    package var timeout: Duration = .seconds(30)
    /// A forwarded channel can close while its SSH connection survives, so a
    /// probe tries again on a fresh channel until its deadline.
    package var probeRetryDelay: Duration = .seconds(1)

    package static let `default` = KeepalivePolicy(interval: .seconds(30))

    package init(interval: Duration, warningDelay: Duration = .seconds(15), timeout: Duration = .seconds(30), probeRetryDelay: Duration = .seconds(1)) {
        self.interval = interval
        self.warningDelay = warningDelay
        self.timeout = timeout
        self.probeRetryDelay = probeRetryDelay
    }
}

/// Where the events session stands; the UI derives staleness from this.
package enum EventsSessionStatus: Sendable, Equatable {
    /// A new activation is establishing its first usable events path,
    /// outside the automatic retry loop. Emitted synchronously from
    /// `activate()` before `run` is spawned.
    case connecting
    /// The server acknowledged the events subscription. Every emission,
    /// including a same-Transport subscription reinstall, requires a fresh
    /// `sessionSnapshot()` while consuming events. herdr 0.9.0 lifecycle
    /// subscriptions do not replay pre-subscription events. A deliberate
    /// reinstall stays `.connected` through its brief stream gap; the next
    /// emission triggers a snapshot that covers changes during that gap.
    case connected
    /// Automatic recovery after a retryable failure; covers the announced
    /// backoff and the dial that follows. Observable only while that cycle
    /// is the current one.
    case reconnecting(attempt: Int, delay: Duration, failure: TransportError)
    /// Automatic recovery stopped because retrying without user intervention
    /// cannot repair the failure. Observable only while no connection work
    /// is running.
    case failed(TransportError)
    /// Deliberately torn down (the app's background grace period elapsed);
    /// no reconnect activity until `resume()`.
    case suspended
    /// `end()` was called; the session is finished for good. Ownership
    /// terminal, not a connection condition.
    case ended
}

package extension EventsSessionStatus {
    /// This status as a registration read cares about it. A stopped core's or
    /// tmux server's next retry changes nothing a read could find, and it retries
    /// for as long as the server stays stopped, so its count and delay do not
    /// count as a change.
    var forRegistrationRead: EventsSessionStatus {
        guard case .reconnecting(_, _, let failure) = self else { return self }
        switch failure {
        case .herdrCoreNotRunning, .tmuxServerNotRunning:
            return .reconnecting(attempt: 0, delay: .zero, failure: failure)
        default:
            return self
        }
    }
}

/// One element of the session's update stream: status transitions and events
/// interleaved in the order they happened.
package enum EventsSessionUpdate: Sendable, Equatable {
    case status(EventsSessionStatus)
    case event(HerdrEvent)
    /// Read `isCheckingConnection` for the current connection's health.
    /// This does not reinstall subscriptions or invalidate their snapshot.
    case connectionHealthChanged
}

/// The self-healing events channel for one Host (#18): owns the Host's
/// Transport, keeps its dedicated `events.subscribe` channel alive across
/// network blips and foreground/background transitions, and reports every
/// transition so the UI can show staleness.
///
/// Layer-honest reconnect: a dropped *channel* re-subscribes on the same SSH
/// connection through the transport's single-channel state machine; a dead
/// *SSH connection* (`isConnected == false`, or a timeout that means the
/// connection cannot be trusted) is closed and re-established via `connect`,
/// then pinged — the first call on every new connection path — before
/// re-subscribing.
///
/// Lifecycle: a fresh session is suspended; `resume()` activates it (call on
/// launch and on foregrounding), `suspend()` tears the channel and the SSH
/// connection down deliberately (call once the app's background grace period
/// elapses — iOS freezes sockets anyway when the process suspends, and an
/// explicit close makes resume cheap and deterministic),
/// `end()` is terminal. All teardown closes the live forwarding channel
/// explicitly. Lifecycle calls serialize
/// internally — a `resume()` racing into a `suspend()`'s in-flight teardown
/// waits for it instead of interleaving (quick background→foreground
/// bounces are routine on iOS; callers never need to serialize their own
/// calls).
///
/// `updates` supports a single consumer and buffers at most
/// `updatesBufferLimit` updates (#22): under overflow the oldest are shed
/// and an `.event(.eventsDropped)` marker is yielded in their place (see
/// `HerdrEvent.eventsDropped` for the delivery guarantee), so the consumer
/// always learns it must resync instead of trusting incomplete deltas.
/// Statuses can be shed too — they are state, not edges, so the newest one
/// wins: terminal transitions (`.suspended`, `.ended`) are always the last
/// thing yielded and therefore survive, and a shed `.connected`'s resync
/// duty is covered by the marker.
package actor EventsSession {
    package nonisolated let updates: AsyncStream<EventsSessionUpdate>
    private let updatesContinuation: AsyncStream<EventsSessionUpdate>.Continuation
    /// Successful herdr ping round trips on the Host's live SSH connection.
    /// This is separate from `updates`: latency is latest-value telemetry, not
    /// part of the ordered status/event convergence stream. It is a *signal* —
    /// "a new measurement exists" — and carries the sample for callers that
    /// only want the number. A consumer that also folds `updates` must read
    /// `currentLatency` instead of this payload; see that property.
    package nonisolated let latencyUpdates: AsyncStream<Duration>
    private let latencyContinuation: AsyncStream<Duration>.Continuation
    /// Installed, ping-proven Transport generations. Unlike `.connected`, this
    /// signal does not wait for the events channel, so a visible terminal can
    /// recover as soon as its own connection prerequisite is ready.
    package nonisolated let terminalTransportGenerations: AsyncStream<UInt64>
    private let terminalTransportContinuation: AsyncStream<UInt64>.Continuation
    /// The round trip the Host's *current* connection last proved, or nil
    /// while no live connection has proved one.
    ///
    /// `updates` and `latencyUpdates` are separate streams with separate
    /// consumers, so their consumption order establishes nothing: a delayed
    /// sample from a dead connection could otherwise land after the status
    /// that ended it. This value is instead written strictly before the update
    /// that makes the same fact observable — set before the `.connected` that
    /// follows a fresh ping, cleared before any non-connected status leaves
    /// `yieldUpdate` — so folding an update and reading this in the same turn
    /// yields a measurement that belongs to that update's own connection, at
    /// whatever moment either stream is actually consumed.
    package nonisolated var currentLatency: Duration? { latencyBox.withLock { $0 } }
    private nonisolated let latencyBox = Mutex<Duration?>(nil)
    package nonisolated var isCheckingConnection: Bool { checkingConnectionBox.withLock { $0 } }
    private nonisolated let checkingConnectionBox = Mutex(false)
    /// `transportGeneration`, ordered against status updates as
    /// `currentLatency` is, so a consumer can tell a silent replacement from
    /// a reinstalled subscription when the following `.connected` lands.
    package nonisolated var currentTransportGeneration: UInt64 {
        transportGenerationBox.withLock { $0 }
    }
    private nonisolated let transportGenerationBox = Mutex<UInt64>(0)
    /// The catalog route the current connection reached (ADR 0022). Ordered
    /// against status updates exactly as `currentLatency` is.
    package nonisolated var currentRouteID: UUID? { routeIDBox.withLock { $0 } }
    private nonisolated let routeIDBox = Mutex<UUID?>(nil)
    /// How many updates the bounded buffer has shed so far. Every shed
    /// update is covered by a marker (see `yieldUpdate`), so this is
    /// observability for diagnostics and tests, not a consumer signal.
    package private(set) var droppedUpdateCount = 0

    private var subscriptions: [EventSubscription]
    /// Whether `subscriptions` was installed through `updateSubscriptions`
    /// rather than given at init. Only an installed set is carried into a new
    /// connection as a seed: the starting set is the caller's own request,
    /// and a refusal of it is the Host's answer to the caller.
    private var subscriptionsWereInstalled = false
    /// Whether `subscriptions` is an installed set carried from before the
    /// current connection rather than from a snapshot taken on it. A seed's
    /// pane-scoped entries and `workspace.reordered` are unproven here, so a
    /// Host that refuses the seed is asked again without them (see
    /// `dropSnapshotSubscriptions`).
    private var subscriptionsAreSeed = false
    package typealias Now = @Sendable () -> ContinuousClock.Instant
    package typealias Sleep = @Sendable (Duration) async throws -> Void

    private let connect: @Sendable () async throws -> any Transport
    private let keepalive: KeepalivePolicy?
    private let terminalWaiterDidRegister: (@Sendable () -> Void)?
    private let parkedPolicy: ParkedConnectionPolicy?
    private let now: Now
    private let sleep: Sleep

    package static let networkChangeProbeTimeout: Duration = .seconds(3)
    package static let foregroundRevalidateTimeout: Duration = .seconds(5)

    private var stateMachine: HostSessionStateMachine
    private var currentTransport: (any Transport)?
    private var parked: ParkedConnection?
    private var connectionStamp: Task<ConnectionStamp, Never>?
    private var operationsInFlight = 0
    package var transportGeneration: UInt64 { stateMachine.connectionGeneration }
    private var lastConnectionActivity: ContinuousClock.Instant?
    private var liveStream: HerdrEventStream?
    private var runTask: Task<Void, Never>?
    private var keepaliveTask: Task<Void, Never>?
    private var connectionProbeTask: (token: UInt64, task: Task<Bool, Never>)?
    private var backoffSleep: Task<Void, any Error>?
    private var backoffToken: UInt64?
    private var lifecycleTransition: Task<Void, Never>?
    private var terminalsInUse: Set<TerminalAttachTarget?> = []
    private var terminalWaiters: [TerminalWaiter] = []
    private var terminalIdleWaiters: [CheckedContinuation<Void, Never>] = []
    private var terminalTransportWaiters: [TerminalTransportWaiter] = []
    private var transportWaiters: [TransportWaiter] = []

    package init(
        subscriptions: [EventSubscription],
        connect: @escaping @Sendable () async throws -> any Transport,
        reconnectPolicy: ReconnectPolicy = .default,
        keepalive: KeepalivePolicy? = .default,
        updatesBufferLimit: Int = HerdrEventStream.bufferLimit,
        terminalWaiterDidRegister: (@Sendable () -> Void)? = nil,
        parkedConnection: ParkedConnectionPolicy? = nil,
        now: @escaping Now = { .now },
        sleep: @escaping Sleep = { try await Task.sleep(for: $0) }
    ) {
        self.subscriptions = subscriptions
        self.connect = connect
        self.stateMachine = HostSessionStateMachine(reconnectPolicy: reconnectPolicy)
        self.keepalive = keepalive
        self.terminalWaiterDidRegister = terminalWaiterDidRegister
        self.parkedPolicy = parkedConnection
        self.now = now
        self.sleep = sleep
        (updates, updatesContinuation) = AsyncStream.makeStream(
            of: EventsSessionUpdate.self,
            bufferingPolicy: .bufferingNewest(updatesBufferLimit))
        (latencyUpdates, latencyContinuation) = AsyncStream.makeStream(
            of: Duration.self,
            bufferingPolicy: .bufferingNewest(1))
        (terminalTransportGenerations, terminalTransportContinuation) =
            AsyncStream.makeStream(
                of: UInt64.self,
                bufferingPolicy: .bufferingNewest(1))
    }

    /// Activates the session (initially, or after `suspend()`): announces
    /// `.connecting` immediately, then establishes the transport and
    /// channel, emitting `.connected` on success and `.reconnecting` for
    /// automatic retry iterations. Returns once any in-flight teardown has
    /// finished and the activation is underway. No-op while active or ended.
    package func resume() async {
        await enqueueLifecycleTransition { await self.activate() }
    }

    /// Restarts an active session whose reconnect loop stopped on a
    /// non-retryable failure. Also provides an explicit retry for a currently
    /// reconnecting session after the user changes Host settings.
    package func retry() async {
        await enqueueLifecycleTransition { await self.restart() }
    }

    /// Re-proves a session that believes it is still connected, and reports
    /// the truth either way.
    ///
    /// Nothing in this actor's own machinery asks a live connection whether
    /// it survived the app being suspended: the reconnect loop is parked on
    /// the events stream, which a frozen socket never ends, and the keepalive
    /// only speaks up on its own schedule. Foregrounding is the moment to
    /// ask, because that is the moment a user is looking at whatever the
    /// answer means. A failed ping goes down the keepalive's own path, so the
    /// session drops into the ordinary visible `.reconnecting` sequence
    /// instead of sitting on a dead link.
    ///
    /// Every failure class is reported, not just the timeout a hung socket
    /// produces: post-#138 a severed link classifies as `.sshUnreachable`, and
    /// a herdr that stopped while the app was away classifies as the
    /// non-retryable `.streamLocalOpenFailed` / `.socketNotFound`, which
    /// correctly takes the Host to `.failed` with its setup guidance rather
    /// than retrying something no retry can fix.
    ///
    /// No-op unless a channel is actually live: a suspended session is
    /// `resume()`'s business, and one already reconnecting is visibly working
    /// on it.
    ///
    /// Starts an owned probe without holding the app's lifecycle queue.
    /// Suspension cancels it; a short foreground bounce joins it.
    @discardableResult
    package func startRevalidation(timeout: Duration? = nil) -> Task<Bool, Never>? {
        guard let transport = currentTransport, liveStream != nil else { return nil }
        let effectiveTimeout = timeout
            ?? min(keepalive?.timeout ?? Self.foregroundRevalidateTimeout, Self.foregroundRevalidateTimeout)
        return checkConnection(transport, timeout: effectiveTimeout, skipDelayOnFailure: true)
    }

    /// Release a probe's SSH operation before terminal teardown needs the
    /// same driver. The existing background grace period still owns timing.
    package func pauseHealthChecks() {
        stopKeepalive()
        cancelConnectionProbe()
    }

    /// Deliberate teardown for backgrounding: ends the events channel by
    /// explicit close, closes the SSH connection, and stops all reconnect
    /// activity. Returns once everything is down. No-op unless active.
    package func suspend() async {
        await enqueueLifecycleTransition { await self.deactivate() }
    }

    /// The user stopped waiting for this Host to connect: the attempt in
    /// flight (an SSH dial, or an Overlay Network still coming up) or the
    /// backoff before the next one ends at once, and the session rests on
    /// `.suspended` — no failure, no timeout — until `retry()` or the next
    /// `resume()`. A session whose events channel is live is left alone.
    package func cancelConnecting() async {
        await enqueueLifecycleTransition { await self.stopConnecting() }
    }

    private func stopConnecting() async {
        guard case .windDown(let status) = stateMachine.cancelConnecting(hasLiveLink: liveStream != nil) else {
            return
        }
        await windDown()
        yieldUpdate(.status(status))
    }

    /// Terminal teardown: like `suspend()`, then finishes `updates` for
    /// good. Idempotent.
    package func end() async {
        await enqueueLifecycleTransition { await self.finish() }
    }

    /// Replaces the subscription set. Needed because pane-scoped kinds
    /// (`pane.agent_status_changed`) subscribe per pane id, and panes come
    /// and go. While the channel is live it is ended by explicit close and
    /// re-subscribed immediately on the same connection; the fresh
    /// `.connected` that follows is the consumer's usual re-snapshot signal,
    /// so anything missed in the gap rides the normal snapshot-then-delta
    /// path. While suspended or between reconnects the new set simply takes
    /// effect on the next subscribe. No-op when the set is unchanged.
    ///
    /// The set a connection ends with seeds the next one, so a Host whose
    /// panes did not change is subscribed once and this call is then a no-op.
    /// A seed the Host refuses is dropped (see `dropSnapshotSubscriptions`),
    /// so callers must reinstall the set after every `.connected` rather than
    /// assume the last one is still in force.
    package func updateSubscriptions(_ subscriptions: [EventSubscription]) async {
        guard self.subscriptions != subscriptions else { return }
        self.subscriptions = subscriptions
        subscriptionsWereInstalled = true
        guard let stream = liveStream, stateMachine.requestResubscribe() else {
            subscriptionsAreSeed = true
            return
        }
        subscriptionsAreSeed = false
        await stream.end()
    }

    package func redialIfHostHomeMoved() async {
        guard let transport = currentTransport, await transport.homeMovedSinceRemembered() else { return }
        await distrust(transport)
    }

    /// Runs an ordinary RPC against the currently installed Transport.
    /// Calls are intentionally concurrent; the Transport owns its channel
    /// budget. The Transport value never becomes caller-owned state.
    ///
    /// A Transport the run loop is replacing (a subscription reinstall that
    /// found the connection degraded) must not fail every Host-scoped RPC
    /// while the status still claims `.connected`: callers wait for the next
    /// installed Transport, the same grace `withTerminalTransport` has. Every
    /// run-loop exit path — a `.reconnecting`/`.failed` announcement, or
    /// windDown — releases that wait with the real failure, so a suspended,
    /// stopped, or user-retryable Host still fails loudly and at once.
    package func withTransport<Value: Sendable>(
        _ operation: @escaping @Sendable (any Transport) async throws -> Value
    ) async throws -> Value {
        try await runOperation(replaysOnReplacement: true, operation)
    }

    /// `withTransport` for an operation that changes Host state. A lost reply
    /// does not say whether it ran, so it never runs again on a replacement;
    /// the caller surfaces the failure and the user decides.
    package func withTransportOnce<Value: Sendable>(
        _ operation: @escaping @Sendable (any Transport) async throws -> Value
    ) async throws -> Value {
        try await runOperation(replaysOnReplacement: false, operation)
    }

    private func runOperation<Value: Sendable>(
        replaysOnReplacement: Bool,
        _ operation: @escaping @Sendable (any Transport) async throws -> Value
    ) async throws -> Value {
        let erased = try await runOperationErased(replaysOnReplacement: replaysOnReplacement) { transport in
            ErasedSendable(try await operation(transport))
        }
        return try erased.unwrap(as: Value.self)
    }

    @inline(never)
    private func runOperationErased(
        replaysOnReplacement: Bool,
        _ operation: @escaping @Sendable (any Transport) async throws -> ErasedSendable
    ) async throws -> ErasedSendable {
        let transport = try await awaitUsableTransport()
        operationsInFlight += 1
        defer { operationsInFlight -= 1 }
        let activityBefore = lastConnectionActivity
        do {
            let value = try await operation(transport)
            noteConnectionActivity()
            return value
        } catch {
            if await connectionSurvives(error, on: transport, activityBefore: activityBefore) {
                throw error
            }
            guard Self.isTransportLinkFailure(error) else {
                throw error
            }
            await distrust(transport)
            guard replaysOnReplacement else { throw error }
            let replacement = try await awaitUsableTransport()
            do {
                let value = try await operation(replacement)
                noteConnectionActivity()
                return value
            } catch TransportError.timedOut {
                throw error
            }
        }
    }

    private func connectionSurvives(
        _ error: any Error,
        on transport: any Transport,
        activityBefore: ContinuousClock.Instant?
    ) async -> Bool {
        guard error as? TransportError == .timedOut, await transport.isConnected else {
            return false
        }
        if lastConnectionActivity != activityBefore {
            return true
        }
        let policy = keepalive ?? .default
        let warningDelay = min(policy.warningDelay, .seconds(2))
        return await checkConnection(
            transport,
            fromRequestTimeout: true,
            warningDelayOverride: warningDelay
        )?.value == true
    }

    /// Link-level failures worth one redial-and-retry: the SSH connection
    /// itself failed or swallowed the call. Server answers, cancellation and
    /// the independent git deadline are not retried.
    private static func isTransportLinkFailure(_ error: any Error) -> Bool {
        switch error as? TransportError {
        case .sshUnreachable, .timedOut: true
        default: false
        }
    }

    /// Marks `transport` suspect while it is still the installed one, so the
    /// run loop replaces it. The run loop is parked on the live stream and
    /// cannot act on the suspect mark by itself: a link whose events reader
    /// is still alive never ends the stream, and with the keepalive quiet or
    /// disabled nothing else wakes it — a caller waiting for the replacement
    /// would wait forever. End the channel the way a failed keepalive does,
    /// but flagged as a deliberate re-subscribe so the run loop re-dials
    /// silently (no `.reconnecting`) and installs the replacement. A redial
    /// that fails instead releases waiters through the run loop's announce
    /// with its real cause. Between streams there is nothing to end: the run
    /// loop re-checks the mark once its subscribe returns.
    private func distrust(_ transport: any Transport) async {
        guard isSameTransport(currentTransport, transport) else { return }
        let stream = liveStream
        guard stateMachine.distrustTransport(
            generation: stateMachine.activationGeneration,
            hasLiveStream: stream != nil)
        else { return }
        connectionProbeTask?.task.cancel()
        connectionProbeTask = nil
        setCheckingConnection(true)
        currentTransport = nil
        await transport.abandon()
        await stream?.end()
    }

    private func isSameTransport(
        _ a: (any Transport)?, _ b: any Transport
    ) -> Bool {
        guard let a else { return false }
        guard let aObject = a as AnyObject?, let bObject = b as AnyObject? else {
            return false
        }
        return ObjectIdentifier(aObject) == ObjectIdentifier(bObject)
    }

    /// The installed Transport, or — while the active run loop is
    /// establishing one — the next Transport it installs.
    private func awaitUsableTransport() async throws -> any Transport {
        if let transport = currentTransport { return transport }
        guard stateMachine.phase == .active, !stateMachine.isWindingDown, runTask != nil else {
            throw TransportError.sshUnreachable(detail: String(localized: "The Host is not connected."))
        }
        if let terminalTransportFailure = stateMachine.terminalFailure { throw terminalTransportFailure }
        let id = UUID()
        try Task.checkCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<any Transport, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else if let transport = currentTransport {
                    continuation.resume(returning: transport)
                } else {
                    transportWaiters.append(
                        TransportWaiter(id: id, continuation: continuation))
                }
            }
        } onCancel: {
            Task { await self.cancelTransportWaiter(id: id) }
        }
    }

    /// Runs one terminal lifetime with exclusive access to its target.
    /// A second caller for that target waits until teardown returns. A caller
    /// that races foreground recovery waits for this activation's ping-proven
    /// Transport instead of failing only because installation is still in
    /// flight; events subscription and snapshot work are not prerequisites.
    package func withTerminalTransport<Value: Sendable>(
        target: TerminalAttachTarget? = nil,
        _ operation: @escaping @Sendable (any Transport, UInt64) async throws -> Value
    ) async throws -> Value {
        try await acquireTerminal(target: target)
        var acquired: (any Transport)?
        var activityBefore: ContinuousClock.Instant?
        do {
            try Task.checkCancellation()
            let ready = try await awaitTerminalTransport()
            try Task.checkCancellation()
            guard terminalTransportIsCurrent(ready) else {
                throw TransportError.cancelled
            }
            acquired = ready.transport
            activityBefore = lastConnectionActivity
            let value = try await operation(ready.transport, ready.transportGeneration)
            noteConnectionActivity()
            releaseTerminal(target: target)
            return value
        } catch {
            releaseTerminal(target: target)
            if let acquired, Self.isTransportLinkFailure(error),
                await !connectionSurvives(error, on: acquired, activityBefore: activityBefore)
            {
                await distrust(acquired)
            }
            throw error
        }
    }

    private func activate() {
        guard case .startRun(let generation, let status) = stateMachine.resume() else { return }
        yieldUpdate(.status(status))
        runTask = Task { await self.run(generation: generation) }
    }

    private func restart() async {
        switch stateMachine.retry() {
        case .ignored:
            return
        case .startRun(let generation, let status):
            await discardParked(abandon: true)
            guard stateMachine.isActivationCurrent(generation) else { return }
            yieldUpdate(.status(status))
            runTask = Task { await self.run(generation: generation) }
        case .windDownAndStartRun(let generation, let status, let abandon):
            yieldUpdate(.status(status))
            await windDown(abandon: abandon)
            guard stateMachine.isActivationCurrent(generation) else { return }
            runTask = Task { await self.run(generation: generation) }
        }
    }

    private func deactivate() async {
        let park = canParkConnection
        guard case .windDown(let status) = stateMachine.suspend() else { return }
        await windDown(park: park)
        yieldUpdate(.status(status))
    }

    private var canParkConnection: Bool {
        guard parkedPolicy != nil else { return false }
        guard currentTransport != nil else { return parked != nil }
        return stateMachine.isConnected
            && !stateMachine.isTransportSuspect
            && stateMachine.pendingKeepaliveFailure == nil
            && stateMachine.activeProbe == nil
            && hasNoUsersOfTheTransport
    }

    private var hasNoUsersOfTheTransport: Bool {
        terminalsInUse.isEmpty && operationsInFlight == 0
    }

    package func releaseParkedConnection() async {
        await enqueueLifecycleTransition { await self.discardParked(abandon: true) }
    }

    private func discardParked(abandon: Bool) async {
        guard let discarded = parked else { return }
        parked = nil
        if abandon {
            await discarded.transport.abandon()
        } else {
            try? await discarded.transport.close()
        }
    }

    private func finish() async {
        guard case .windDown(let status) = stateMachine.stop() else { return }
        await windDown()
        yieldUpdate(.status(status))
        updatesContinuation.finish()
        latencyContinuation.finish()
        terminalTransportContinuation.finish()
    }

    private func yieldUpdate(_ update: EventsSessionUpdate) {
        if case .status(let status) = update, status != .connected {
            latencyBox.withLock { $0 = nil }
            routeIDBox.withLock { $0 = nil }
        }
        if case .status(let status) = update,
            status != .connected || stateMachine.activeProbe == nil
        {
            checkingConnectionBox.withLock { $0 = false }
        }
        guard case .dropped = updatesContinuation.yield(update) else { return }
        droppedUpdateCount += 1
        if case .dropped = updatesContinuation.yield(.event(.eventsDropped)) {
            droppedUpdateCount += 1
        }
    }

    /// Chains `transition` behind the previously enqueued one and waits for
    /// it. Enqueueing is synchronous on the actor, so the chain order is the
    /// call order and no transition ever observes another one mid-teardown.
    private func enqueueLifecycleTransition(
        _ transition: @escaping @Sendable () async -> Void
    ) async {
        let previous = lifecycleTransition
        let task = Task {
            await previous?.value
            await transition()
        }
        lifecycleTransition = task
        await task.value
    }

    private func run(generation: UInt64) async {
        while activationIsCurrent(generation) {
            let stream: HerdrEventStream
            do {
                stream = try await ensureTransportAndSubscribe(for: generation)
                guard activationIsCurrent(generation) else {
                    await stream.end()
                    break
                }
                if stateMachine.isTransportSuspect, let failure = stateMachine.takePendingKeepaliveFailure() {
                    await stream.end()
                    throw failure
                }
            } catch {
                guard activationIsCurrent(generation) else { break }
                let subscribeFailure = (error as? SubscribeFailure).map {
                    Self.transportFailure($0.underlying)
                }
                let failure =
                    stateMachine.takePendingKeepaliveFailure()
                    ?? subscribeFailure ?? Self.transportFailure(error)
                if failure == .timedOut {
                    stateMachine.markTransportSuspect(generation: generation)
                }
                let hostRefusedSeed = subscriptionsAreSeed && subscribeFailure.map(Self.isRejection) == true
                if Self.namesAMissingPane(failure) || hostRefusedSeed, dropSnapshotSubscriptions() {
                    continue
                }
                if subscribeFailure != nil {
                    dropSnapshotSubscriptions()
                }
                switch stateMachine.connectFailed(failure, generation: generation) {
                case .ignored:
                    return
                case .fail(let terminal):
                    failTerminalTransportWaiters(terminal, for: generation)
                    failTransportWaiters(terminal)
                    yieldUpdate(.status(.failed(terminal)))
                    return
                case .scheduleBackoff(_, let delay, let token, let status):
                    failTransportWaiters(failure)
                    await emitReconnectingAndBackOff(
                        status: status, delay: delay, generation: generation, token: token)
                    continue
                case .reconnectImmediately(_, let status):
                    failTransportWaiters(failure)
                    yieldUpdate(.status(status))
                    continue
                }
            }
            if !activationIsCurrent(generation) {
                await stream.end()
                break
            }
            if stateMachine.isTransportSuspect || currentTransport == nil {
                await stream.end()
                continue
            }
            guard case .connected = stateMachine.connectSucceeded(
                generation: generation,
                resetAttempt: true,
                alwaysAnnounce: true)
            else {
                await stream.end()
                break
            }
            liveStream = stream
            yieldUpdate(.status(.connected))
            startKeepalive(stream: stream)

            var streamFailure: TransportError?
            do {
                for try await event in stream.events {
                    guard activationIsCurrent(generation) else { break }
                    noteConnectionActivity()
                    yieldUpdate(.event(event))
                }
            } catch {
                streamFailure = Self.transportFailure(error)
            }
            if liveStream === stream {
                stopKeepalive()
                liveStream = nil
            }
            guard activationIsCurrent(generation) else { break }
            let fallbackFailure =
                streamFailure
                ?? .channelFailed(detail: String(localized: "events stream ended unexpectedly"))
            switch stateMachine.streamDropped(fallbackFailure, generation: generation) {
            case .ignored:
                break
            case .resubscribeOnCurrentConnection, .reopenOnCurrentConnection:
                continue
            case .fail(let terminal):
                failTerminalTransportWaiters(terminal, for: generation)
                failTransportWaiters(terminal)
                yieldUpdate(.status(.failed(terminal)))
                return
            case .scheduleBackoff(_, let delay, let token, let status):
                let effectiveFailure: TransportError
                if case .reconnecting(_, _, let statusFailure) = status {
                    effectiveFailure = statusFailure
                } else {
                    effectiveFailure = fallbackFailure
                }
                failTransportWaiters(effectiveFailure)
                subscriptionsAreSeed = subscriptionsWereInstalled
                await emitReconnectingAndBackOff(
                    status: status, delay: delay, generation: generation, token: token)
            case .reconnectImmediately(_, let status):
                let effectiveFailure: TransportError
                if case .reconnecting(_, _, let statusFailure) = status {
                    effectiveFailure = statusFailure
                } else {
                    effectiveFailure = fallbackFailure
                }
                failTransportWaiters(effectiveFailure)
                subscriptionsAreSeed = subscriptionsWereInstalled
                yieldUpdate(.status(status))
            }
        }
    }

    /// Discards snapshot-derived subscriptions, keeping baseline global ones.
    /// workspace.reordered requires protocol 19, which only a snapshot on the
    /// current connection proves. Returns whether the set actually changed.
    ///
    /// Pane-scoped entries are derived from a snapshot, and herdr rejects an
    /// entire `events.subscribe` when a single one names a pane that has
    /// exited (verified against 0.7.5). Resending them after a failure would
    /// let one dead pane wedge the Host offline permanently, because the
    /// reconnect loop would resend the same doomed set forever and the
    /// `.connected` that refreshes it would never arrive.
    ///
    /// A set carried into a new connection is therefore offered once. It
    /// spares the second subscribe and snapshot when the Host's panes did not
    /// change, which is the usual return from background. Any failure of
    /// that subscribe drops it: a refusal from the Host is retried at once on
    /// the same connection, and a link failure takes the ordinary reconnect.
    /// A dial or ping that fails says nothing about the set and keeps it.
    /// Every `.connected` already obliges the consumer to re-snapshot, and
    /// that resync reinstalls the pane set through `updateSubscriptions`.
    @discardableResult
    private func dropSnapshotSubscriptions() -> Bool {
        let globalsOnly = subscriptions.filter { subscription in
            switch subscription {
            case .global(.workspaceReordered), .pane: false
            case .global: true
            }
        }
        guard globalsOnly.count != subscriptions.count else { return false }
        subscriptions = globalsOnly
        return true
    }

    private static func namesAMissingPane(_ failure: TransportError) -> Bool {
        guard case .apiRejected(let code, _) = failure else { return false }
        return code == "pane_not_found"
    }

    private static func isRejection(_ failure: TransportError) -> Bool {
        if case .apiRejected = failure { return true }
        return false
    }

    /// An `events.subscribe` that failed, as opposed to the dial or ping
    /// around it, so the run loop knows the subscription set was tried.
    private struct SubscribeFailure: Error {
        let underlying: any Error
    }

    private func subscribe(on transport: any Transport) async throws -> HerdrEventStream {
        do {
            return try await transport.subscribeToEvents(subscriptions)
        } catch {
            throw SubscribeFailure(underlying: error)
        }
    }

    private func ensureTransportAndSubscribe(
        for generation: UInt64
    ) async throws -> HerdrEventStream {
        guard activationIsCurrent(generation) else {
            throw TransportError.cancelled
        }
        if let transport = currentTransport {
            if !stateMachine.isTransportSuspect, await transport.isConnected {
                return try await subscribe(on: transport)
            }
            cancelConnectionProbe()
            currentTransport = nil
            await transport.abandon()
        }
        if let reused = try await reuseParkedTransport(for: generation) {
            return try await subscribe(on: reused)
        }
        // Whatever installed the set, a new connection has not proven it:
        // a silent replacement may reach a Host that refuses part of it.
        subscriptionsAreSeed = subscriptionsWereInstalled
        // The whole dial: route, overlay node, SSH handshake, login and the
        // Host facts read.
        // A failed dial is recorded under its own name, apart from the rest.
        let dial = PerfTrace.beginInterval("host.connect")
        let failedDial = PerfTrace.beginInterval("host.connect.failed")
        let transport: any Transport
        do {
            transport = try await connect()
            PerfTrace.endInterval(dial)
        } catch {
            PerfTrace.endInterval(failedDial)
            throw error
        }
        guard activationIsCurrent(generation) else {
            try? await transport.close()
            throw TransportError.cancelled
        }
        let requestedSubscriptions = subscriptions
        let (pingWritten, pingWrittenSignal) = AsyncStream<Void>.makeStream()
        async let latencyProbe = measureLatency(on: transport, onRequestWritten: { pingWrittenSignal.finish() })
        async let subscribeAttempt: Result<HerdrEventStream, any Error> = {
            for await _ in pingWritten {}
            do { return .success(try await transport.subscribeToEvents(requestedSubscriptions)) }
            catch { return .failure(SubscribeFailure(underlying: error)) }
        }()
        let latency: Duration
        do {
            latency = try await latencyProbe
            guard activationIsCurrent(generation) else {
                throw TransportError.cancelled
            }
        } catch {
            switch await subscribeAttempt {
            case .success(let orphaned):
                await orphaned.end()
            case .failure:
                // The set was tried and failed too; this connection will not
                // say why, so the next one starts without it.
                if activationIsCurrent(generation), subscriptions == requestedSubscriptions {
                    dropSnapshotSubscriptions()
                }
            }
            try? await transport.close()
            throw error
        }
        guard let installedGeneration = stateMachine.markTransportEstablished(generation: generation) else {
            if case .success(let orphaned) = await subscribeAttempt {
                await orphaned.end()
            }
            try? await transport.close()
            throw TransportError.cancelled
        }
        installTransport(
            transport,
            activationGeneration: generation,
            transportGeneration: installedGeneration,
            latency: latency)
        if subscriptions == requestedSubscriptions {
            return try await subscribeAttempt.get()
        }
        if case .success(let orphaned) = await subscribeAttempt {
            await orphaned.end()
        }
        return try await subscribe(on: transport)
    }

    private func installTransport(
        _ transport: any Transport,
        activationGeneration: UInt64,
        transportGeneration: UInt64,
        latency: Duration,
        stamp: ConnectionStamp? = nil
    ) {
        if let stamp {
            connectionStamp = Task { stamp }
        } else if let policy = parkedPolicy {
            connectionStamp = Task { await policy.stamp(transport) }
        }
        routeIDBox.withLock { $0 = transport.routeID }
        publishLatency(latency)
        noteConnectionActivity()
        currentTransport = transport
        transportGenerationBox.withLock { $0 = transportGeneration }
        terminalTransportContinuation.yield(transportGeneration)
        resumeTerminalTransportWaiters(
            with: transport,
            activationGeneration: activationGeneration,
            transportGeneration: transportGeneration)
    }

    private struct ParkedConnection {
        let transport: any Transport
        let parkedAt: ContinuousClock.Instant
        let stamp: ConnectionStamp
    }

    private enum ParkedDiscard: String {
        case age, path, overlay, probe, closed
    }

    private enum ParkedVerdict {
        case reuse(latency: Duration)
        case discard(ParkedDiscard)
    }

    private func vet(
        _ candidate: ParkedConnection,
        policy: ParkedConnectionPolicy
    ) async -> ParkedVerdict {
        if now() - candidate.parkedAt > policy.maxAge { return .discard(.age) }
        let transport = candidate.transport
        guard await transport.isConnected else { return .discard(.closed) }
        if let moved = await movement(since: candidate.stamp, on: transport, policy: policy) {
            return .discard(moved)
        }
        let timeout = policy.probeTimeout
        let latency: Duration
        do {
            latency = try await AsyncDeadline.run(for: timeout, sleep: sleep) {
                let started = ContinuousClock.now
                _ = try await transport.ping(timeout: timeout)
                return started.duration(to: .now)
            }
        } catch {
            return .discard(.probe)
        }
        if let moved = await movement(since: candidate.stamp, on: transport, policy: policy) {
            return .discard(moved)
        }
        return .reuse(latency: latency)
    }

    private func movement(
        since stamp: ConnectionStamp,
        on transport: any Transport,
        policy: ParkedConnectionPolicy
    ) async -> ParkedDiscard? {
        let fresh = await policy.stamp(transport)
        guard let before = stamp.path, let after = fresh.path, before == after else { return .path }
        if fresh.overlayEpoch != stamp.overlayEpoch { return .overlay }
        return nil
    }

    private func reuseParkedTransport(for generation: UInt64) async throws -> (any Transport)? {
        guard let policy = parkedPolicy, let candidate = parked else { return nil }
        parked = nil
        let reuse = PerfTrace.beginInterval("host.connect")
        let verdict = await vet(candidate, policy: policy)
        guard activationIsCurrent(generation) else {
            await candidate.transport.abandon()
            throw TransportError.cancelled
        }
        let latency: Duration
        switch verdict {
        case .reuse(let proven):
            latency = proven
        case .discard(let reason):
            PerfTrace.event("host.reuse", "outcome=\(reason.rawValue)")
            await candidate.transport.abandon()
            return nil
        }
        guard let installedGeneration = stateMachine.markTransportEstablished(generation: generation) else {
            await candidate.transport.abandon()
            throw TransportError.cancelled
        }
        installTransport(
            candidate.transport,
            activationGeneration: generation,
            transportGeneration: installedGeneration,
            latency: latency,
            stamp: candidate.stamp)
        PerfTrace.endInterval(reuse, "reused=1")
        PerfTrace.event("host.reuse", "outcome=reused")
        return candidate.transport
    }

    private func activationIsCurrent(_ generation: UInt64) -> Bool {
        stateMachine.isActivationCurrent(generation) && !Task.isCancelled
    }

    private func emitReconnectingAndBackOff(
        status: EventsSessionStatus,
        delay: Duration,
        generation: UInt64,
        token: UInt64
    ) async {
        yieldUpdate(.status(status))
        let sleep = Task { [sleep] in try await sleep(delay) }
        backoffSleep = sleep
        backoffToken = token
        try? await sleep.value
        if backoffToken == token {
            backoffSleep = nil
            backoffToken = nil
        }
        _ = stateMachine.timerFired(generation: generation, token: token)
    }

    private func windDown(abandon: Bool = false, park: Bool = false) async {
        failTerminalTransportWaiters(TransportError.cancelled)
        failTransportWaiters(TransportError.cancelled)
        backoffSleep?.cancel()
        backoffSleep = nil
        backoffToken = nil
        stopKeepalive()
        cancelConnectionProbe()
        let task = runTask
        runTask = nil
        task?.cancel()
        let stream = liveStream
        liveStream = nil
        let transport = currentTransport
        currentTransport = nil
        let stampTask = connectionStamp
        connectionStamp = nil
        let retained = park && transport == nil ? parked : nil
        let superseded = retained == nil ? parked : nil
        parked = retained
        if abandon {
            if let transport {
                await transport.abandon()
            }
            if let stream {
                await stream.end()
            }
        } else {
            if let stream {
                await stream.end()
            }
            if let transport {
                if park, let policy = parkedPolicy, hasNoUsersOfTheTransport, await transport.isConnected {
                    let stamp: ConnectionStamp
                    if let stampTask {
                        stamp = await stampTask.value
                    } else {
                        stamp = await policy.stamp(transport)
                    }
                    parked = ParkedConnection(transport: transport, parkedAt: now(), stamp: stamp)
                } else {
                    try? await transport.close()
                }
            }
        }
        if let superseded {
            if abandon {
                await superseded.transport.abandon()
            } else {
                try? await superseded.transport.close()
            }
        }
        await waitForTerminalIdle()
        lastConnectionActivity = nil
        subscriptionsAreSeed = subscriptionsWereInstalled
        stateMachine.completeWindDown()
    }

    // MARK: Keepalive

    private func startKeepalive(stream: HerdrEventStream) {
        stopKeepalive()
        guard let keepalive, let transport = currentTransport else { return }
        keepaliveTask = Task { [sleep] in
            while !Task.isCancelled {
                do { try await sleep(keepalive.interval) } catch { break }
                if Task.isCancelled { break }
                guard self.liveStream === stream else { break }
                guard self.connectionIsIdle(within: keepalive.interval) else { continue }
                guard let probe = self.checkConnection(transport) else { break }
                _ = await probe.value
            }
        }
    }

    private func stopKeepalive() {
        keepaliveTask?.cancel()
        keepaliveTask = nil
    }

    private func cancelConnectionProbe() {
        _ = stateMachine.cancelProbe()
        connectionProbeTask?.task.cancel()
        connectionProbeTask = nil
    }

    private func checkConnection(
        _ transport: any Transport,
        fromRequestTimeout: Bool = false,
        warningDelayOverride: Duration? = nil,
        timeout overrideTimeout: Duration? = nil,
        skipDelayOnFailure: Bool = false
    ) -> Task<Bool, Never>? {
        guard isSameTransport(currentTransport, transport) else { return nil }
        let policy = keepalive ?? .default
        let warningDelay = warningDelayOverride ?? policy.warningDelay
        let effectiveTimeout = overrideTimeout
            ?? (fromRequestTimeout ? policy.timeout - policy.warningDelay : policy.timeout)
        let decision = stateMachine.requestProbe(
            now: .now,
            timeout: effectiveTimeout,
            skipDelayOnFailure: skipDelayOnFailure || overrideTimeout != nil,
            replaceOnlyIfExplicitTimeout: false,
            hasExplicitTimeout: true,
            requireConnected: false)
        switch decision {
        case .ignored:
            return nil
        case .join(let token):
            guard let existing = connectionProbeTask, existing.token == token else { return nil }
            return existing.task
        case .start(let token, let generation, let deadline):
            return spawnConnectionProbe(
                transport,
                token: token,
                generation: generation,
                warningDelay: warningDelay,
                deadline: deadline)
        case .replace(let cancelToken, let startToken, let generation, let deadline):
            if connectionProbeTask?.token == cancelToken {
                connectionProbeTask?.task.cancel()
                connectionProbeTask = nil
            }
            return spawnConnectionProbe(
                transport,
                token: startToken,
                generation: generation,
                warningDelay: warningDelay,
                deadline: deadline)
        }
    }

    private func spawnConnectionProbe(
        _ transport: any Transport,
        token: UInt64,
        generation: UInt64,
        warningDelay: Duration,
        deadline: ContinuousClock.Instant
    ) -> Task<Bool, Never> {
        let task = Task {
            let recovered = await self.runConnectionProbe(
                transport,
                generation: generation,
                token: token,
                warningDelay: warningDelay,
                deadline: deadline)
            self.stateMachine.finishProbe(token: token)
            if self.connectionProbeTask?.token == token {
                self.connectionProbeTask = nil
            }
            return recovered
        }
        connectionProbeTask = (token, task)
        return task
    }

    private func runConnectionProbe(
        _ transport: any Transport,
        generation: UInt64,
        token: UInt64,
        warningDelay: Duration,
        deadline: ContinuousClock.Instant
    ) async -> Bool {
        let policy = keepalive ?? .default
        let warning = Task {
            do { try await Task.sleep(for: warningDelay) } catch { return }
            guard stateMachine.isProbeCurrent(token, generation: generation),
                isSameTransport(currentTransport, transport)
            else { return }
            setCheckingConnection(true)
        }
        defer { warning.cancel() }
        while true {
            do {
                let started = ContinuousClock.now
                let remaining = started.duration(to: deadline)
                _ = try await AsyncDeadline.run(for: remaining) {
                    try await transport.ping(timeout: remaining)
                }
                guard isSameTransport(currentTransport, transport),
                    stateMachine.probeSucceeded(token: token, generation: generation)
                else { return false }
                publishLatency(started.duration(to: .now))
                noteConnectionActivity()
                setCheckingConnection(false)
                return true
            } catch is CancellationError {
                return false
            } catch TransportError.cancelled {
                return false
            } catch {
                guard stateMachine.isProbeCurrent(token, generation: generation),
                    isSameTransport(currentTransport, transport)
                else { return false }
                let failure: TransportError = error is AsyncDeadlineError
                    ? .timedOut : Self.transportFailure(error)
                if case .channelFailed = failure, await transport.isConnected,
                    ContinuousClock.now.advanced(by: policy.probeRetryDelay) < deadline
                {
                    do { try await Task.sleep(for: policy.probeRetryDelay) } catch { return false }
                    continue
                }
                guard isSameTransport(currentTransport, transport),
                    case .tearDownConnection = stateMachine.probeFailed(
                        failure, token: token, generation: generation)
                else { return false }
                if liveStream == nil { setCheckingConnection(true) }
                if isSameTransport(currentTransport, transport) {
                    currentTransport = nil
                    await transport.abandon()
                }
                await liveStream?.end()
                return false
            }
        }
    }

    private func setCheckingConnection(_ checking: Bool) {
        guard isCheckingConnection != checking else { return }
        checkingConnectionBox.withLock { $0 = checking }
        if checking { latencyBox.withLock { $0 = nil } }
        yieldUpdate(.connectionHealthChanged)
    }

    private func noteConnectionActivity() {
        lastConnectionActivity = now()
    }

    /// The single gate every measurement leaves through: the connection-scoped
    /// value first, then the signal. A consumer woken by the signal reads the
    /// value it was woken for or a newer one, never an older one.
    private func publishLatency(_ latency: Duration) {
        latencyBox.withLock { $0 = latency }
        latencyContinuation.yield(latency)
    }

    /// Measures only the herdr `ping` request on an established Transport.
    /// SSH connection setup is deliberately excluded, so Hosts remain
    /// comparable across reconnects and authentication methods.
    private func measureLatency(
        on transport: any Transport,
        onRequestWritten: @escaping @Sendable () -> Void
    ) async throws -> Duration {
        defer { onRequestWritten() }
        let started = ContinuousClock.now
        _ = try await transport.ping(onRequestWritten: onRequestWritten)
        return started.duration(to: .now)
    }

    /// Whether no liveness proof arrived within `interval`, meaning the next
    /// keepalive ping is actually needed.
    private func connectionIsIdle(within interval: Duration) -> Bool {
        guard let last = lastConnectionActivity else { return true }
        return now() - last >= interval
    }

    private static func transportFailure(_ error: any Error) -> TransportError {
        if let failure = error as? TransportError {
            return failure
        }
        if let rejection = error as? HerdrAPIError {
            return .apiRejected(code: rejection.code, message: rejection.message)
        }
        if let failure = TransportError(credentialStoreError: error) {
            return failure
        }
        return .channelFailed(detail: String(describing: error))
    }

    // MARK: Terminal admission

    private struct TerminalWaiter {
        let id: UUID
        let target: TerminalAttachTarget?
        let continuation: CheckedContinuation<Void, any Error>
    }

    private struct TerminalTransportReady: Sendable {
        let transport: any Transport
        let activationGeneration: UInt64
        let transportGeneration: UInt64
    }

    private struct TerminalTransportWaiter {
        let id: UUID
        /// Nil means the request arrived while suspended and belongs to the
        /// next activation. Active requests are pinned to their exact
        /// activation so retry, Host replacement, and background invalidation
        /// cannot hand them a later Transport accidentally.
        let activationGeneration: UInt64?
        let continuation: CheckedContinuation<TerminalTransportReady, any Error>
    }

    private struct TransportWaiter {
        let id: UUID
        let continuation: CheckedContinuation<any Transport, any Error>
    }

    private func acquireTerminal(target: TerminalAttachTarget?) async throws {
        let id = UUID()
        try Task.checkCancellation()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else if !canAcquireTerminal(target) {
                    terminalWaiters.append(
                        TerminalWaiter(id: id, target: target, continuation: continuation))
                } else {
                    terminalsInUse.insert(target)
                    continuation.resume()
                }
            }
        } onCancel: {
            Task { await self.cancelTerminalWaiter(id: id) }
        }
    }

    private func cancelTerminalWaiter(id: UUID) {
        guard let index = terminalWaiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = terminalWaiters.remove(at: index)
        waiter.continuation.resume(throwing: CancellationError())
    }

    private func awaitTerminalTransport() async throws -> TerminalTransportReady {
        let id = UUID()
        try Task.checkCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<TerminalTransportReady, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else if stateMachine.isWindingDown || stateMachine.phase == .ended {
                    continuation.resume(throwing: TransportError.cancelled)
                } else if stateMachine.canUseTransport,
                    let transport = currentTransport
                {
                    continuation.resume(
                        returning: TerminalTransportReady(
                            transport: transport,
                            activationGeneration: stateMachine.activationGeneration,
                            transportGeneration: stateMachine.connectionGeneration))
                } else if let terminalTransportFailure = stateMachine.terminalFailure {
                    continuation.resume(throwing: terminalTransportFailure)
                } else {
                    terminalTransportWaiters.append(
                        TerminalTransportWaiter(
                            id: id,
                            activationGeneration: stateMachine.phase == .active ? stateMachine.activationGeneration : nil,
                            continuation: continuation))
                    terminalWaiterDidRegister?()
                }
            }
        } onCancel: {
            Task { await self.cancelTerminalTransportWaiter(id: id) }
        }
    }

    private func terminalTransportIsCurrent(_ ready: TerminalTransportReady) -> Bool {
        stateMachine.canUseTransport
            && stateMachine.activationGeneration == ready.activationGeneration
            && stateMachine.connectionGeneration == ready.transportGeneration
            && currentTransport != nil
    }

    private func resumeTerminalTransportWaiters(
        with transport: any Transport,
        activationGeneration: UInt64,
        transportGeneration: UInt64
    ) {
        let ready = TerminalTransportReady(
            transport: transport,
            activationGeneration: activationGeneration,
            transportGeneration: transportGeneration)
        let waiters = terminalTransportWaiters
        terminalTransportWaiters.removeAll()
        for waiter in waiters {
            if let expected = waiter.activationGeneration,
                expected != activationGeneration
            {
                waiter.continuation.resume(throwing: TransportError.cancelled)
            } else {
                waiter.continuation.resume(returning: ready)
            }
        }
        let rpcWaiters = transportWaiters
        transportWaiters.removeAll()
        for waiter in rpcWaiters {
            waiter.continuation.resume(returning: transport)
        }
    }

    /// Releases `withTransport` waiters with the failure that stopped the run
    /// loop — a `.reconnecting` cycle's cause, a `.failed` activation's cause,
    /// or the teardown's cancellation — so a waiting RPC reports what the
    /// session is actually doing instead of a phantom unreachable Host.
    private func failTransportWaiters(_ failure: any Error) {
        let waiters = transportWaiters
        transportWaiters.removeAll()
        for waiter in waiters {
            waiter.continuation.resume(throwing: failure)
        }
    }

    private func cancelTransportWaiter(id: UUID) {
        guard let index = transportWaiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = transportWaiters.remove(at: index)
        waiter.continuation.resume(throwing: CancellationError())
    }

    private func failTerminalTransportWaiters(
        _ failure: TransportError,
        for activationGeneration: UInt64? = nil
    ) {
        var retained: [TerminalTransportWaiter] = []
        for waiter in terminalTransportWaiters {
            if let activationGeneration,
                waiter.activationGeneration != nil,
                waiter.activationGeneration != activationGeneration
            {
                retained.append(waiter)
            } else {
                waiter.continuation.resume(throwing: failure)
            }
        }
        terminalTransportWaiters = retained
    }

    private func cancelTerminalTransportWaiter(id: UUID) {
        guard let index = terminalTransportWaiters.firstIndex(where: { $0.id == id }) else {
            return
        }
        let waiter = terminalTransportWaiters.remove(at: index)
        waiter.continuation.resume(throwing: CancellationError())
    }

    private func canAcquireTerminal(_ target: TerminalAttachTarget?) -> Bool {
        guard terminalsInUse.count < 5, !terminalsInUse.contains(target) else { return false }
        // Legacy callers without a target retain Host-wide exclusivity.
        return target == nil ? terminalsInUse.isEmpty : !terminalsInUse.contains(nil)
    }

    private func releaseTerminal(target: TerminalAttachTarget?) {
        terminalsInUse.remove(target)
        while let index = terminalWaiters.firstIndex(where: { canAcquireTerminal($0.target) }) {
            let waiter = terminalWaiters.remove(at: index)
            terminalsInUse.insert(waiter.target)
            waiter.continuation.resume()
        }
        guard terminalsInUse.isEmpty else { return }
        let waiters = terminalIdleWaiters
        terminalIdleWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }

    private func waitForTerminalIdle() async {
        guard !terminalsInUse.isEmpty else { return }
        await withCheckedContinuation { terminalIdleWaiters.append($0) }
    }
}
