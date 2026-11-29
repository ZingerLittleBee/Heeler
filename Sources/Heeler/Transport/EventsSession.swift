import Foundation
import Synchronization

/// Bounded backoff for transient events-channel failures (#18): capped
/// exponential delay, unlimited attempts. Action-required failures stop and
/// surface their exact cause instead of burning retries forever.
struct ReconnectPolicy: Sendable, Equatable {
    var initialDelay: Duration
    var multiplier: Int
    var maxDelay: Duration
    var jitterFraction: Double = 0

    static let `default` = ReconnectPolicy(
        initialDelay: .seconds(1), multiplier: 2, maxDelay: .seconds(30), jitterFraction: 0.25)

    init(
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

    func baseDelay(beforeAttempt attempt: Int) -> Duration {
        let factor = max(multiplier, 1)
        var delay = initialDelay
        var remaining = attempt - 1
        while remaining > 0, delay < maxDelay {
            delay = delay * factor
            remaining -= 1
        }
        return min(delay, maxDelay)
    }

    func delay(beforeAttempt attempt: Int) -> Duration {
        var generator = SystemRandomNumberGenerator()
        return delay(beforeAttempt: attempt, using: &generator)
    }

    func delay<G: RandomNumberGenerator>(
        beforeAttempt attempt: Int,
        using generator: inout G
    ) -> Duration {
        let base = baseDelay(beforeAttempt: attempt)
        let clampedJitter = min(max(jitterFraction, 0), 1)
        guard clampedJitter > 0, base > .zero else { return base }
        let unit = Double.random(in: -clampedJitter ... clampedJitter, using: &generator)
        let seconds = Double(base.components.seconds) + Double(base.components.attoseconds) * 1e-18
        return .seconds(max(0, seconds * (1.0 + unit)))
    }
}

/// Keepalive for the events session (#18). The Transport seam deliberately
/// exposes no SSH-specific keepalive machinery, so the session pings herdr
/// over the ordinary RPC path instead — which is also the stronger check: it
/// generates SSH traffic that keeps NAT mappings alive and exercises the
/// whole path (SSH + the forwarded socket + herdr). Its soft deadline warns
/// without cancelling the channel; the hard deadline bounds recovery.
struct KeepalivePolicy: Sendable, Equatable {
    /// Idle time between pings while the events channel is live. Pings are
    /// skipped while real traffic within the interval — a successful RPC or
    /// an arriving event — already proves the connection alive; both of the
    /// ping's jobs (liveness detection, NAT-mapping refresh) are done by
    /// that traffic.
    var interval: Duration

    /// The first deadline only warns and blocks input; the same read-only
    /// probe may still recover without cancelling its SSH channel. A request
    /// that already ran out its own deadline has spent `warningDelay` in
    /// silence, so its probe warns at once and gets what remains of `timeout`.
    var warningDelay: Duration = .seconds(15)
    var timeout: Duration = .seconds(30)
    /// A forwarded channel can close while its SSH connection survives, so a
    /// probe tries again on a fresh channel until its deadline.
    var probeRetryDelay: Duration = .seconds(1)

    static let `default` = KeepalivePolicy(interval: .seconds(30))
}

/// Where the events session stands; the UI derives staleness from this.
enum EventsSessionStatus: Sendable, Equatable {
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

extension EventsSessionStatus {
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
enum EventsSessionUpdate: Sendable, Equatable {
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
actor EventsSession {
    private enum Phase {
        case suspended, active, ended
    }

    /// Status transitions and events, in order. Finishes after `end()`.
    nonisolated let updates: AsyncStream<EventsSessionUpdate>
    private let updatesContinuation: AsyncStream<EventsSessionUpdate>.Continuation
    /// Successful herdr ping round trips on the Host's live SSH connection.
    /// This is separate from `updates`: latency is latest-value telemetry, not
    /// part of the ordered status/event convergence stream. It is a *signal* —
    /// "a new measurement exists" — and carries the sample for callers that
    /// only want the number. A consumer that also folds `updates` must read
    /// `currentLatency` instead of this payload; see that property.
    nonisolated let latencyUpdates: AsyncStream<Duration>
    private let latencyContinuation: AsyncStream<Duration>.Continuation
    /// Installed, ping-proven Transport generations. Unlike `.connected`, this
    /// signal does not wait for the events channel, so a visible terminal can
    /// recover as soon as its own connection prerequisite is ready.
    nonisolated let terminalTransportGenerations: AsyncStream<UInt64>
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
    nonisolated var currentLatency: Duration? { latencyBox.withLock { $0 } }
    private nonisolated let latencyBox = Mutex<Duration?>(nil)
    nonisolated var isCheckingConnection: Bool { checkingConnectionBox.withLock { $0 } }
    private nonisolated let checkingConnectionBox = Mutex(false)
    /// `transportGeneration`, ordered against status updates as
    /// `currentLatency` is, so a consumer can tell a silent replacement from
    /// a reinstalled subscription when the following `.connected` lands.
    nonisolated var currentTransportGeneration: UInt64 {
        transportGenerationBox.withLock { $0 }
    }
    private nonisolated let transportGenerationBox = Mutex<UInt64>(0)
    /// The catalog route the current connection reached (ADR 0022). Ordered
    /// against status updates exactly as `currentLatency` is.
    nonisolated var currentRouteID: UUID? { routeIDBox.withLock { $0 } }
    private nonisolated let routeIDBox = Mutex<UUID?>(nil)
    /// How many updates the bounded buffer has shed so far. Every shed
    /// update is covered by a marker (see `yieldUpdate`), so this is
    /// observability for diagnostics and tests, not a consumer signal.
    private(set) var droppedUpdateCount = 0

    private var subscriptions: [EventSubscription]
    private let connect: @Sendable () async throws -> any Transport
    private let reconnectPolicy: ReconnectPolicy
    private let keepalive: KeepalivePolicy?
    private let terminalWaiterDidRegister: (@Sendable () -> Void)?

    /// Bounded probe deadline after an OS network path change, so a half-open
    /// dead TCP socket on the old interface is dropped promptly instead of
    /// waiting out the full 30-second keepalive window.
    static let networkChangeProbeTimeout: Duration = .seconds(3)
    static let foregroundRevalidateTimeout: Duration = .seconds(5)

    private var phase: Phase = .suspended
    /// Consumed once after a network-change probe fails so the replacement
    /// dial starts immediately instead of sleeping `ReconnectPolicy.initialDelay`.
    private var skipNextReconnectDelay = false
    /// The Host's live Transport. It never escapes this module; consumers
    /// use `withTransport` or `withTerminalTransport` so replacement and
    /// terminal admission remain local.
    private var currentTransport: (any Transport)?
    /// Monotonic identity for the installed Transport. Subscription-only
    /// reconnects reuse the same Transport and therefore do not advance it.
    private(set) var transportGeneration: UInt64 = 0
    private var hasEstablishedTransport = false
    /// Set when the connection can no longer be trusted even though it may
    /// still look alive (a timed-out request or keepalive ping): the next
    /// reconnect replaces the transport instead of reusing it.
    private var transportSuspect = false
    /// The keepalive failure that forced the current teardown, surfaced in
    /// the following `.reconnecting` status.
    private var pendingKeepaliveFailure: TransportError?
    /// The most recent proof the connection is alive: the connect-path ping,
    /// a successful RPC through `withTransport`, an arriving event, or an
    /// answered keepalive. The keepalive loop skips its ping while this is
    /// fresher than its interval (see `KeepalivePolicy.interval`).
    private var lastConnectionActivity: ContinuousClock.Instant?
    /// Set while `updateSubscriptions` tears the live channel down on
    /// purpose: the run loop then re-subscribes immediately — same
    /// connection, no backoff, no `.reconnecting` — instead of treating the
    /// graceful stream end as a failure.
    private var resubscribeRequested = false
    private var liveStream: HerdrEventStream?
    /// Identifies the current activation so a cancelled connection attempt
    /// cannot install itself after a later resume has already started.
    private var activationGeneration: UInt64 = 0
    private var runTask: Task<Void, Never>?
    private var keepaliveTask: Task<Void, Never>?
    /// Foreground checks and timed-out callers share one bounded probe.
    private var connectionProbe: (id: UUID, timeout: Duration, task: Task<Bool, Never>)?
    private var skipDelayOnProbeFailure = false
    private var backoffSleep: Task<Void, any Error>?
    private var backoffGeneration: UInt64?
    /// The most recently enqueued lifecycle transition; each new one chains
    /// behind it, so transitions never interleave across the suspension
    /// points inside a teardown (see the actor doc).
    private var lifecycleTransition: Task<Void, Never>?
    /// Each target has one owner, with at most five live PTYs per Host.
    /// A permit spans the operation and explicit channel teardown.
    private var terminalsInUse: Set<TerminalAttachTarget?> = []
    private var terminalWaiters: [TerminalWaiter] = []
    private var terminalIdleWaiters: [CheckedContinuation<Void, Never>] = []
    private var terminalTransportWaiters: [TerminalTransportWaiter] = []
    /// `withTransport` callers waiting for a Transport an active run loop is
    /// installing (a silent replacement — no status change, unlike the
    /// `.reconnecting` cycles).
    private var transportWaiters: [TransportWaiter] = []
    /// An action-required connection failure is sticky until the user starts a
    /// new activation. Requests arriving after the failed run must receive the
    /// real failure instead of waiting for work that no longer exists.
    private var terminalTransportFailure: TransportError?
    private var isWindingDown = false

    init(
        subscriptions: [EventSubscription],
        connect: @escaping @Sendable () async throws -> any Transport,
        reconnectPolicy: ReconnectPolicy = .default,
        keepalive: KeepalivePolicy? = .default,
        updatesBufferLimit: Int = HerdrEventStream.bufferLimit,
        terminalWaiterDidRegister: (@Sendable () -> Void)? = nil
    ) {
        self.subscriptions = subscriptions
        self.connect = connect
        self.reconnectPolicy = reconnectPolicy
        self.keepalive = keepalive
        self.terminalWaiterDidRegister = terminalWaiterDidRegister
        // Bounded (#22): dropping is safe because every drop is surfaced
        // through `yieldUpdate`'s marker; see the actor doc for the policy
        // and HerdrEventStream.bufferLimit for the sizing rationale.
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
    func resume() async {
        await enqueueLifecycleTransition { await self.activate() }
    }

    /// Restarts an active session whose reconnect loop stopped on a
    /// non-retryable failure. Also provides an explicit retry for a currently
    /// reconnecting session after the user changes Host settings.
    func retry() async {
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
    func startRevalidation(timeout: Duration? = nil) -> Task<Bool, Never>? {
        guard let transport = currentTransport, liveStream != nil else { return nil }
        let effectiveTimeout = timeout
            ?? min(keepalive?.timeout ?? Self.foregroundRevalidateTimeout, Self.foregroundRevalidateTimeout)
        return checkConnection(transport, timeout: effectiveTimeout, skipDelayOnFailure: true)
    }

    /// Release a probe's SSH operation before terminal teardown needs the
    /// same driver. The existing background grace period still owns timing.
    func pauseHealthChecks() {
        stopKeepalive()
        cancelConnectionProbe()
    }

    /// Deliberate teardown for backgrounding: ends the events channel by
    /// explicit close, closes the SSH connection, and stops all reconnect
    /// activity. Returns once everything is down. No-op unless active.
    func suspend() async {
        await enqueueLifecycleTransition { await self.deactivate() }
    }

    /// The user stopped waiting for this Host to connect: the attempt in
    /// flight (an SSH dial, or an Overlay Network still coming up) or the
    /// backoff before the next one ends at once, and the session rests on
    /// `.suspended` — no failure, no timeout — until `retry()` or the next
    /// `resume()`. A session whose events channel is live is left alone.
    func cancelConnecting() async {
        await enqueueLifecycleTransition { await self.stopConnecting() }
    }

    private func stopConnecting() async {
        guard liveStream == nil else { return }
        await deactivate()
    }

    /// Terminal teardown: like `suspend()`, then finishes `updates` for
    /// good. Idempotent.
    func end() async {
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
    /// Pane-scoped entries survive only as long as the subscription that
    /// carries them: any disconnect drops them (see `dropSnapshotSubscriptions`),
    /// so callers must reinstall the set after every `.connected` rather than
    /// assume the last one is still in force.
    func updateSubscriptions(_ subscriptions: [EventSubscription]) async {
        guard self.subscriptions != subscriptions else { return }
        self.subscriptions = subscriptions
        guard phase == .active, let stream = liveStream else { return }
        resubscribeRequested = true
        await stream.end()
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
    func withTransport<Value: Sendable>(
        _ operation: @escaping @Sendable (any Transport) async throws -> Value
    ) async throws -> Value {
        try await runOperation(replaysOnReplacement: true, operation)
    }

    /// `withTransport` for an operation that changes Host state. A lost reply
    /// does not say whether it ran, so it never runs again on a replacement;
    /// the caller surfaces the failure and the user decides.
    func withTransportOnce<Value: Sendable>(
        _ operation: @escaping @Sendable (any Transport) async throws -> Value
    ) async throws -> Value {
        try await runOperation(replaysOnReplacement: false, operation)
    }

    private func runOperation<Value: Sendable>(
        replaysOnReplacement: Bool,
        _ operation: @escaping @Sendable (any Transport) async throws -> Value
    ) async throws -> Value {
        let transport = try await awaitUsableTransport()
        do {
            let value = try await operation(transport)
            noteConnectionActivity()
            return value
        } catch {
            // The operation may have reached the Host before its reply
            // stalled, so a surviving connection is never a reason to replay it.
            if await connectionSurvives(error, on: transport) {
                throw error
            }
            // A degraded SSH link can sit installed-but-dead until the run
            // loop's own traffic notices. A caller that hit it first does
            // what the keepalive does — distrust the transport, let the run
            // loop redial, and retry once on the replacement. Retrying only
            // while this transport is still the installed one keeps a raced
            // replacement from double-failing a caller, and server answers
            // (API rejections) are never retried.
            guard Self.isTransportLinkFailure(error) else {
                throw error
            }
            // A replacement may already be in flight (currentTransport nil)
            // or a fresher transport may have been installed since; either
            // way the single retry rides whatever is current. It is also
            // bounded: an operation that exhausts its own deadline on the
            // replacement surfaces that cause instead of a second full
            // wait, and a failing redial releases the waiter through the
            // run loop's announce with its real cause.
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

    /// A deadline is not proof the connection died. A timeout the driver
    /// survived gets one probe, and only a failed probe replaces the connection.
    /// A channel-open timeout retires the session in the driver, so it skips the
    /// probe: that session must not admit more work even if the socket lives.
    /// When this deadline was the one that cancelled the open, the driver first
    /// gives the server two more seconds to answer; the probe waits behind that
    /// and fails if the session was retired after all.
    private func connectionSurvives(_ error: any Error, on transport: any Transport) async -> Bool {
        guard error as? TransportError == .timedOut, await transport.isConnected else {
            return false
        }
        return await checkConnection(transport, warnImmediately: true)?.value == true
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
        cancelConnectionProbe()
        setCheckingConnection(true)
        transportSuspect = true
        currentTransport = nil
        guard let liveStream else { return }
        resubscribeRequested = true
        await liveStream.end()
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
        guard phase == .active, !isWindingDown, runTask != nil else {
            throw TransportError.sshUnreachable(detail: String(localized: "The Host is not connected."))
        }
        if let terminalTransportFailure { throw terminalTransportFailure }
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
    func withTerminalTransport<Value: Sendable>(
        target: TerminalAttachTarget? = nil,
        _ operation: @escaping @Sendable (any Transport, UInt64) async throws -> Value
    ) async throws -> Value {
        try await acquireTerminal(target: target)
        var acquired: (any Transport)?
        do {
            try Task.checkCancellation()
            let ready = try await awaitTerminalTransport()
            try Task.checkCancellation()
            guard terminalTransportIsCurrent(ready) else {
                throw TransportError.cancelled
            }
            acquired = ready.transport
            let value = try await operation(ready.transport, ready.transportGeneration)
            noteConnectionActivity()
            releaseTerminal(target: target)
            return value
        } catch {
            releaseTerminal(target: target)
            // A live terminal is often the first to hit a dead link. Unless it
            // only ran out a deadline on a connection that still answers,
            // distrust the transport as `withTransport` does, so the run loop
            // redials now instead of at the next keepalive and a reattach can
            // ride the replacement (#523).
            if let acquired, Self.isTransportLinkFailure(error),
                await !connectionSurvives(error, on: acquired)
            {
                await distrust(acquired)
            }
            throw error
        }
    }

    /// Every activation announces `.connecting` synchronously before `run`
    /// is spawned — a first dial, a return from Suspended, and a Reconnect
    /// Request from Connected, Reconnecting or Failed alike. Automatic
    /// iterations inside this activation stay `.reconnecting`.
    private func activate() {
        guard phase == .suspended else { return }
        phase = .active
        terminalTransportFailure = nil
        activationGeneration &+= 1
        let generation = activationGeneration
        yieldUpdate(.status(.connecting))
        runTask = Task { await self.run(generation: generation) }
    }

    /// Restarts the current activation. `.connecting` is announced and the
    /// generation advances before teardown, so a consumer never observes the
    /// previous `.connected` against a Transport that `windDown` has already
    /// removed. The old `run` sees the generation change and cannot install
    /// a Transport into this activation.
    private func restart() async {
        guard phase == .active else {
            activate()
            return
        }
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

    private func finish() async {
        guard phase != .ended else { return }
        phase = .ended
        await windDown()
        yieldUpdate(.status(.ended))
        updatesContinuation.finish()
        latencyContinuation.finish()
        terminalTransportContinuation.finish()
    }

    /// The single gate every update leaves through: yields it and, when the
    /// bounded buffer sheds something to make room, follows up with the drop
    /// marker. One marker covers every update shed before it; a marker that
    /// is later shed itself lands right back here and is re-armed (see
    /// `HerdrEvent.eventsDropped`).
    private func yieldUpdate(_ update: EventsSessionUpdate) {
        // Ordered before the yield, so no consumer can observe a status that
        // ends a connection while `currentLatency` still holds that
        // connection's measurement.
        if case .status(let status) = update, status != .connected {
            latencyBox.withLock { $0 = nil }
            routeIDBox.withLock { $0 = nil }
        }
        if case .status(let status) = update,
            status != .connected || connectionProbe == nil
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

    // MARK: Reconnect loop

    /// One activation's lifetime: connect/subscribe, stream, and reconnect
    /// with bounded backoff, until the phase or generation changes. A stale
    /// run may outlive suspend while an SSH bridge ignores cancellation, but
    /// it can never install a Transport into a newer activation.
    private func run(generation: UInt64) async {
        var attempt = 0
        while activationIsCurrent(generation) {
            let stream: HerdrEventStream
            do {
                let transport = try await ensureTransport(for: generation)
                guard activationIsCurrent(generation) else { break }
                stream = try await transport.subscribeToEvents(subscriptions)
                if transportSuspect, let failure = pendingKeepaliveFailure {
                    await stream.end()
                    throw failure
                }
            } catch {
                guard activationIsCurrent(generation) else { break }
                let failure = pendingKeepaliveFailure ?? Self.transportFailure(error)
                pendingKeepaliveFailure = nil
                if failure == .timedOut {
                    // The connection swallowed a request whole; do not trust
                    // it for the retry even if it still looks alive.
                    transportSuspect = true
                }
                // A pane that exited between the snapshot behind this
                // subscription set and this subscribe is an ordinary race,
                // not a connection problem: retry it straight away with the
                // global set rather than showing the user a failure.
                if Self.namesAMissingPane(failure), dropSnapshotSubscriptions() {
                    continue
                }
                guard failure.isRetryable else {
                    terminalTransportFailure = failure
                    failTerminalTransportWaiters(failure, for: generation)
                    failTransportWaiters(failure)
                    yieldUpdate(.status(.failed(failure)))
                    return
                }
                failTransportWaiters(failure)
                dropSnapshotSubscriptions()
                attempt += 1
                await emitReconnectingAndBackOff(
                    attempt: attempt, failure: failure, generation: generation)
                continue
            }
            if !activationIsCurrent(generation) {
                await stream.end()
                break
            }
            // A caller that distrusted the Transport while this subscribe was
            // in flight had no stream to end. Parking on this one would leave
            // the Host connected with nothing installed, every waiter stuck
            // and no keepalive to notice; redial instead (#523).
            if transportSuspect || currentTransport == nil {
                await stream.end()
                continue
            }
            liveStream = stream
            attempt = 0
            pendingKeepaliveFailure = nil
            yieldUpdate(.status(.connected))
            startKeepalive(stream: stream)

            var streamFailure: TransportError?
            do {
                for try await event in stream.events {
                    // Teardown cancels this task but deliberately does not
                    // await it (see `windDown`), and a channel closed with
                    // events still buffered delivers them before finishing.
                    // Without this check those late events would be yielded
                    // *after* the terminal `.suspended`/`.ended` status and,
                    // under a full bounded buffer, shed it — breaking the
                    // guarantee that a terminal transition is the last thing
                    // the consumer sees. Discarding them is safe: `.suspended`
                    // already declares everything since the last `.connected`
                    // stale, and the `.connected` that follows a resume
                    // obliges a fresh snapshot anyway.
                    guard activationIsCurrent(generation) else { break }
                    noteConnectionActivity()
                    yieldUpdate(.event(event))
                }
                // Graceful finish: the channel was ended explicitly, by
                // suspend()/end() or by a failed keepalive.
            } catch {
                streamFailure = Self.transportFailure(error)
            }
            if liveStream === stream {
                stopKeepalive()
                liveStream = nil
            }
            guard activationIsCurrent(generation) else { break }
            if resubscribeRequested {
                // Deliberate teardown by updateSubscriptions: re-subscribe
                // right away (the connection is still trusted), even if the
                // stream happened to die on its own in the same instant —
                // the subscribe path re-checks the connection anyway.
                resubscribeRequested = false
                // A failed probe is stronger evidence than a requested
                // reinstall. Classify it before replacing the Transport.
                if pendingKeepaliveFailure == nil { continue }
            }
            let failure =
                pendingKeepaliveFailure ?? streamFailure
                ?? .channelFailed(detail: String(localized: "events stream ended unexpectedly"))
            pendingKeepaliveFailure = nil
            guard failure.isRetryable else {
                terminalTransportFailure = failure
                failTerminalTransportWaiters(failure, for: generation)
                failTransportWaiters(failure)
                yieldUpdate(.status(.failed(failure)))
                return
            }
            failTransportWaiters(failure)
            dropSnapshotSubscriptions()
            attempt += 1
            await emitReconnectingAndBackOff(
                attempt: attempt, failure: failure, generation: generation)
        }
    }

    /// Discards snapshot-derived subscriptions, keeping baseline global ones.
    /// workspace.reordered requires protocol 19; a new connection must prove
    /// that capability again before it is included alongside its Pane set.
    /// Returns whether the set actually changed.
    ///
    /// Pane-scoped entries are derived from a snapshot, and herdr rejects an
    /// entire `events.subscribe` when a single one names a pane that has
    /// exited (verified against 0.7.5). Keeping them across a disconnect
    /// would let one dead pane wedge the Host offline permanently, because
    /// the reconnect loop would resend the same doomed set forever and the
    /// `.connected` that refreshes it would never arrive. Every `.connected`
    /// already obliges the consumer to re-snapshot, and that resync
    /// reinstalls the pane set through `updateSubscriptions`.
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

    /// The Host's live transport: reuses the current one while its SSH
    /// connection is alive and trusted, otherwise closes it and establishes
    /// a fresh one — pinged first, as on every new connection path.
    private func ensureTransport(for generation: UInt64) async throws -> any Transport {
        guard activationIsCurrent(generation) else {
            throw TransportError.cancelled
        }
        if let transport = currentTransport {
            if !transportSuspect, await transport.isConnected {
                return transport
            }
            cancelConnectionProbe()
            currentTransport = nil
            await transport.abandon()
        }
        let transport = try await connect()
        do {
            guard activationIsCurrent(generation) else {
                throw TransportError.cancelled
            }
            let latency = try await measureLatency(on: transport)
            guard activationIsCurrent(generation) else {
                throw TransportError.cancelled
            }
            publishLatency(latency)
            routeIDBox.withLock { $0 = transport.routeID }
        } catch {
            try? await transport.close()
            throw error
        }
        transportSuspect = false
        terminalTransportFailure = nil
        noteConnectionActivity()
        currentTransport = transport
        if hasEstablishedTransport {
            transportGeneration &+= 1
        } else {
            hasEstablishedTransport = true
        }
        transportGenerationBox.withLock { $0 = transportGeneration }
        terminalTransportContinuation.yield(transportGeneration)
        resumeTerminalTransportWaiters(
            with: transport,
            activationGeneration: generation,
            transportGeneration: transportGeneration)
        return transport
    }

    private func activationIsCurrent(_ generation: UInt64) -> Bool {
        phase == .active && activationGeneration == generation && !Task.isCancelled
    }

    private func emitReconnectingAndBackOff(
        attempt: Int,
        failure: TransportError,
        generation: UInt64
    ) async {
        if skipNextReconnectDelay {
            skipNextReconnectDelay = false
            yieldUpdate(.status(.reconnecting(attempt: attempt, delay: .zero, failure: failure)))
            return
        }
        let delay = reconnectPolicy.delay(beforeAttempt: attempt)
        yieldUpdate(.status(.reconnecting(attempt: attempt, delay: delay, failure: failure)))
        let sleep = Task { try await Task.sleep(for: delay) }
        backoffSleep = sleep
        backoffGeneration = generation
        try? await sleep.value
        if backoffGeneration == generation {
            backoffSleep = nil
            backoffGeneration = nil
        }
    }

    /// Ends the current activation and closes everything. The run task is
    /// cancelled but deliberately not awaited: a stalled SSH operation may
    /// ignore task cancellation. Generation checks
    /// make any late result harmless, while an installed Transport is still
    /// closed explicitly before lifecycle teardown returns.
    private func windDown(abandon: Bool = false) async {
        isWindingDown = true
        failTerminalTransportWaiters(TransportError.cancelled)
        failTransportWaiters(TransportError.cancelled)
        backoffSleep?.cancel()
        backoffSleep = nil
        backoffGeneration = nil
        stopKeepalive()
        cancelConnectionProbe()
        let task = runTask
        runTask = nil
        task?.cancel()
        let stream = liveStream
        liveStream = nil
        let transport = currentTransport
        currentTransport = nil
        if abandon {
            // Abandon the underlying SSH transport first so a dead or busy
            // link unwinds the events channel immediately instead of stalling
            // a route switch or reconnect.
            if let transport {
                await transport.abandon()
            }
            if let stream {
                await stream.end()
            }
        } else {
            if let stream {
                // End the events channel before closing the transport it rides on.
                // Otherwise close can queue behind the still-running reader on the
                // same SSH session and turn a bounded teardown into an unbounded one.
                await stream.end()
            }
            if let transport {
                try? await transport.close()
            }
        }
        await waitForTerminalIdle()
        transportSuspect = false
        skipNextReconnectDelay = false
        pendingKeepaliveFailure = nil
        resubscribeRequested = false
        lastConnectionActivity = nil
        terminalTransportFailure = nil
        dropSnapshotSubscriptions()
        isWindingDown = false
    }

    // MARK: Keepalive

    private func startKeepalive(stream: HerdrEventStream) {
        guard let keepalive, let transport = currentTransport else { return }
        keepaliveTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: keepalive.interval)
                if Task.isCancelled { break }
                guard self.connectionIsIdle(within: keepalive.interval) else { continue }
                guard self.liveStream === stream,
                    await self.checkConnection(transport)?.value == true
                else { break }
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

    private func checkConnection(
        _ transport: any Transport,
        warnImmediately: Bool = false,
        timeout overrideTimeout: Duration? = nil,
        skipDelayOnFailure: Bool = false
    ) -> Task<Bool, Never>? {
        guard phase == .active,
            isSameTransport(currentTransport, transport)
        else { return nil }
        if warnImmediately { setCheckingConnection(true) }
        let policy = keepalive ?? .default
        let probeTimeout = overrideTimeout
            ?? (warnImmediately ? policy.timeout - policy.warningDelay : policy.timeout)
        if let probe = connectionProbe {
            if skipDelayOnFailure { skipDelayOnProbeFailure = true }
            guard probeTimeout < probe.timeout else { return probe.task }
            probe.task.cancel()
            connectionProbe = nil
        }
        let id = UUID()
        let generation = activationGeneration
        skipDelayOnProbeFailure = skipDelayOnFailure || overrideTimeout != nil
        let task = Task {
            let recovered = await self.runConnectionProbe(
                transport,
                generation: generation,
                id: id,
                afterRequestTimeout: warnImmediately,
                overrideTimeout: probeTimeout)
            if self.connectionProbe?.id == id {
                self.connectionProbe = nil
                self.skipDelayOnProbeFailure = false
            }
            return recovered
        }
        connectionProbe = (id, probeTimeout, task)
        return task
    }

    private func runConnectionProbe(
        _ transport: any Transport, generation: UInt64, id: UUID,
        afterRequestTimeout: Bool,
        overrideTimeout: Duration? = nil
    ) async -> Bool {
        let policy = keepalive ?? .default
        let timeout = overrideTimeout
            ?? (afterRequestTimeout ? policy.timeout - policy.warningDelay : policy.timeout)
        let warning = Task {
            do { try await Task.sleep(for: policy.warningDelay) } catch { return }
            guard connectionProbe?.id == id, activationIsCurrent(generation),
                isSameTransport(currentTransport, transport)
            else { return }
            setCheckingConnection(true)
        }
        defer { warning.cancel() }
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while true {
            do {
                let started = ContinuousClock.now
                let remaining = started.duration(to: deadline)
                _ = try await AsyncDeadline.run(for: remaining) {
                    try await transport.ping(timeout: remaining)
                }
                // A same-Transport subscription reinstall must not cancel an SSH
                // channel open. Only this activation and connection own the result.
                guard connectionProbe?.id == id, activationIsCurrent(generation),
                    isSameTransport(currentTransport, transport)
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
                guard connectionProbe?.id == id, activationIsCurrent(generation),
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
                guard connectionProbe?.id == id, activationIsCurrent(generation),
                    isSameTransport(currentTransport, transport)
                else { return false }
                transportSuspect = true
                if skipDelayOnProbeFailure { skipNextReconnectDelay = true }
                pendingKeepaliveFailure = failure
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
        lastConnectionActivity = .now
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
    private func measureLatency(on transport: any Transport) async throws -> Duration {
        let started = ContinuousClock.now
        _ = try await transport.ping()
        return started.duration(to: .now)
    }

    /// Whether no liveness proof arrived within `interval`, meaning the next
    /// keepalive ping is actually needed.
    private func connectionIsIdle(within interval: Duration) -> Bool {
        guard let last = lastConnectionActivity else { return true }
        return ContinuousClock.now - last >= interval
    }

    private static func transportFailure(_ error: any Error) -> TransportError {
        if let failure = error as? TransportError {
            return failure
        }
        if let rejection = error as? HerdrAPIError {
            return .apiRejected(code: rejection.code, message: rejection.message)
        }
        if case DeviceKeyStoreError.storedKeyCorrupt = error {
            return .deviceKeyCorrupt
        }
        if case RSAKeyStoreError.storedKeyCorrupt = error {
            return .rsaKeyCorrupt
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
                } else if isWindingDown || phase == .ended {
                    continuation.resume(throwing: TransportError.cancelled)
                } else if phase == .active, !transportSuspect,
                    let transport = currentTransport
                {
                    continuation.resume(
                        returning: TerminalTransportReady(
                            transport: transport,
                            activationGeneration: activationGeneration,
                            transportGeneration: transportGeneration))
                } else if let terminalTransportFailure {
                    continuation.resume(throwing: terminalTransportFailure)
                } else {
                    terminalTransportWaiters.append(
                        TerminalTransportWaiter(
                            id: id,
                            activationGeneration: phase == .active ? activationGeneration : nil,
                            continuation: continuation))
                    terminalWaiterDidRegister?()
                }
            }
        } onCancel: {
            Task { await self.cancelTerminalTransportWaiter(id: id) }
        }
    }

    private func terminalTransportIsCurrent(_ ready: TerminalTransportReady) -> Bool {
        phase == .active
            && !isWindingDown
            && !transportSuspect
            && activationGeneration == ready.activationGeneration
            && transportGeneration == ready.transportGeneration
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
