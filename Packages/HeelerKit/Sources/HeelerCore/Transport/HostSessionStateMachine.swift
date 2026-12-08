import Foundation

package struct HostSessionStateMachine: Sendable, Equatable {
    package enum LifecyclePhase: Sendable, Equatable {
        case suspended
        case active
        case ended
    }

    package enum RunState: Sendable, Equatable {
        case suspended
        case connecting
        case connected
        case backingOff(attempt: Int, delay: Duration, failure: TransportError, timerToken: UInt64)
        case reconnecting(attempt: Int, failure: TransportError)
        case failed(TransportError)
        case ended
    }

    package struct ProbeState: Sendable, Equatable {
        package let token: UInt64
        package let generation: UInt64
        package var deadline: ContinuousClock.Instant
        package var skipDelayOnFailure: Bool

        package init(
            token: UInt64,
            generation: UInt64,
            deadline: ContinuousClock.Instant,
            skipDelayOnFailure: Bool
        ) {
            self.token = token
            self.generation = generation
            self.deadline = deadline
            self.skipDelayOnFailure = skipDelayOnFailure
        }
    }

    package enum LifecycleDecision: Sendable, Equatable {
        case ignored
        case startRun(generation: UInt64, status: EventsSessionStatus)
    }

    package enum RestartDecision: Sendable, Equatable {
        case ignored
        case startRun(generation: UInt64, status: EventsSessionStatus)
        case windDownAndStartRun(generation: UInt64, status: EventsSessionStatus, abandon: Bool)
    }

    package enum TeardownDecision: Sendable, Equatable {
        case ignored
        case windDown(status: EventsSessionStatus)
    }

    package enum WakeDecision: Sendable, Equatable {
        case ignored
        case restartRun(generation: UInt64, status: EventsSessionStatus)
        case cancelWaitAndRetryNow
        case wakeWait
    }

    package enum ConnectSuccessDecision: Sendable, Equatable {
        case ignored
        case connected(shouldAnnounceStatus: Bool)
    }

    package enum FailureDecision: Sendable, Equatable {
        case ignored
        case fail(TransportError)
        case scheduleBackoff(attempt: Int, delay: Duration, token: UInt64, status: EventsSessionStatus)
        case reconnectImmediately(attempt: Int, status: EventsSessionStatus)
    }

    package enum StreamDropDecision: Sendable, Equatable {
        case ignored
        case resubscribeOnCurrentConnection
        case reopenOnCurrentConnection
        case fail(TransportError)
        case scheduleBackoff(attempt: Int, delay: Duration, token: UInt64, status: EventsSessionStatus)
        case reconnectImmediately(attempt: Int, status: EventsSessionStatus)
    }

    package enum TimerDecision: Sendable, Equatable {
        case ignored
        case dial(attempt: Int)
    }

    package enum ProbeDecision: Sendable, Equatable {
        case ignored
        case start(token: UInt64, generation: UInt64, deadline: ContinuousClock.Instant)
        case join(token: UInt64)
        case replace(cancelToken: UInt64, startToken: UInt64, generation: UInt64, deadline: ContinuousClock.Instant)
    }

    package enum ProbeFailureDecision: Sendable, Equatable {
        case ignored
        case tearDownConnection(failure: TransportError, skipNextDelay: Bool)
    }

    package let reconnectPolicy: ReconnectPolicy
    package private(set) var state: RunState = .suspended
    package private(set) var activationGeneration: UInt64 = 0
    package private(set) var connectionGeneration: UInt64 = 0
    package private(set) var hasEstablishedConnection: Bool = false
    package private(set) var attempt: Int = 0
    package private(set) var isWindingDown: Bool = false
    package private(set) var isTransportSuspect: Bool = false
    package private(set) var skipNextReconnectDelay: Bool = false
    package private(set) var resubscribeRequested: Bool = false
    package private(set) var immediateAttemptRequested: Bool = false
    package private(set) var pendingKeepaliveFailure: TransportError?
    package private(set) var activeProbe: ProbeState?
    package private(set) var pendingRevalidationTimeout: Duration?
    package private(set) var isRevalidationRequested: Bool = false
    private var nextTimerToken: UInt64 = 0
    private var nextProbeToken: UInt64 = 0

    package init(reconnectPolicy: ReconnectPolicy = .default) {
        precondition(reconnectPolicy.initialDelay >= .zero)
        precondition(reconnectPolicy.maxDelay >= .zero)
        self.reconnectPolicy = reconnectPolicy
        checkInvariants()
    }

    package var phase: LifecyclePhase {
        switch state {
        case .suspended: .suspended
        case .connecting, .connected, .backingOff, .reconnecting, .failed: .active
        case .ended: .ended
        }
    }

    package var isConnected: Bool {
        state == .connected
    }

    package var isRunning: Bool {
        switch state {
        case .connecting, .connected, .backingOff, .reconnecting: true
        case .suspended, .failed, .ended: false
        }
    }

    package var isDialing: Bool {
        switch state {
        case .connecting, .reconnecting: true
        case .suspended, .connected, .backingOff, .failed, .ended: false
        }
    }

    package var terminalFailure: TransportError? {
        if case .failed(let failure) = state { return failure }
        return nil
    }

    package var activeBackoffToken: UInt64? {
        if case .backingOff(_, _, _, let token) = state { return token }
        return nil
    }

    package var canUseTransport: Bool {
        phase == .active && !isWindingDown && !isTransportSuspect
    }

    package func isActivationCurrent(_ generation: UInt64) -> Bool {
        phase == .active && activationGeneration == generation
    }

    package func isProbeCurrent(_ token: UInt64, generation: UInt64) -> Bool {
        activeProbe?.token == token && isActivationCurrent(generation)
    }

    package mutating func start() -> LifecycleDecision {
        resume()
    }

    package mutating func resume() -> LifecycleDecision {
        guard state == .suspended else {
            checkInvariants()
            return .ignored
        }
        clearActivationTransientState()
        activationGeneration &+= 1
        state = .connecting
        checkInvariants()
        return .startRun(generation: activationGeneration, status: .connecting)
    }

    package mutating func retry() -> RestartDecision {
        switch state {
        case .ended:
            checkInvariants()
            return .ignored
        case .suspended:
            clearActivationTransientState()
            activationGeneration &+= 1
            state = .connecting
            checkInvariants()
            return .startRun(generation: activationGeneration, status: .connecting)
        case .connecting, .connected, .backingOff, .reconnecting, .failed:
            clearActivationTransientState()
            activationGeneration &+= 1
            state = .connecting
            isWindingDown = true
            checkInvariants()
            return .windDownAndStartRun(generation: activationGeneration, status: .connecting, abandon: true)
        }
    }

    package mutating func suspend() -> TeardownDecision {
        guard phase == .active else {
            checkInvariants()
            return .ignored
        }
        clearActivationTransientState()
        state = .suspended
        isWindingDown = true
        checkInvariants()
        return .windDown(status: .suspended)
    }

    package mutating func cancelConnecting(hasLiveLink: Bool? = nil) -> TeardownDecision {
        let live = hasLiveLink ?? (state == .connected)
        guard phase == .active, !live else {
            checkInvariants()
            return .ignored
        }
        return suspend()
    }

    package mutating func stop() -> TeardownDecision {
        guard state != .ended else {
            checkInvariants()
            return .ignored
        }
        clearActivationTransientState()
        state = .ended
        isWindingDown = true
        checkInvariants()
        return .windDown(status: .ended)
    }

    package mutating func completeWindDown() {
        isWindingDown = false
        isTransportSuspect = false
        skipNextReconnectDelay = false
        pendingKeepaliveFailure = nil
        resubscribeRequested = false
        activeProbe = nil
        pendingRevalidationTimeout = nil
        isRevalidationRequested = false
        checkInvariants()
    }

    package mutating func wakeForImmediateAttempt() -> WakeDecision {
        guard phase == .active else {
            checkInvariants()
            return .ignored
        }
        switch state {
        case .failed:
            clearActivationTransientState()
            activationGeneration &+= 1
            state = .connecting
            checkInvariants()
            return .restartRun(generation: activationGeneration, status: .connecting)
        case .backingOff(let currentAttempt, _, let failure, _):
            immediateAttemptRequested = true
            state = .reconnecting(attempt: currentAttempt, failure: failure)
            checkInvariants()
            return .cancelWaitAndRetryNow
        case .connecting, .connected, .reconnecting:
            immediateAttemptRequested = true
            checkInvariants()
            return .wakeWait
        case .suspended, .ended:
            checkInvariants()
            return .ignored
        }
    }

    package mutating func consumeImmediateAttemptRequest() -> Bool {
        guard immediateAttemptRequested else { return false }
        immediateAttemptRequested = false
        checkInvariants()
        return true
    }

    package mutating func markTransportEstablished(generation: UInt64) -> UInt64? {
        guard isActivationCurrent(generation) else {
            checkInvariants()
            return nil
        }
        isTransportSuspect = false
        if hasEstablishedConnection {
            connectionGeneration &+= 1
        } else {
            hasEstablishedConnection = true
        }
        checkInvariants()
        return connectionGeneration
    }

    package mutating func markTransportAbandoned(generation: UInt64) {
        guard isActivationCurrent(generation) else {
            checkInvariants()
            return
        }
        activeProbe = nil
        pendingRevalidationTimeout = nil
        isRevalidationRequested = false
        if state == .connected {
            state = .connecting
        }
        checkInvariants()
    }

    package mutating func markTransportSuspect(generation: UInt64? = nil) {
        if let generation {
            guard isActivationCurrent(generation) else {
                checkInvariants()
                return
            }
        }
        guard phase == .active else {
            checkInvariants()
            return
        }
        isTransportSuspect = true
        checkInvariants()
    }

    package mutating func markConnectionClosed(connectionGeneration generation: UInt64) -> Bool {
        guard phase == .active, generation == connectionGeneration, !isTransportSuspect else {
            checkInvariants()
            return false
        }
        isTransportSuspect = true
        checkInvariants()
        return true
    }

    package mutating func distrustTransport(generation: UInt64, hasLiveStream: Bool) -> Bool {
        guard isActivationCurrent(generation) else {
            checkInvariants()
            return false
        }
        activeProbe = nil
        isTransportSuspect = true
        if hasLiveStream {
            resubscribeRequested = true
        }
        checkInvariants()
        return true
    }

    package mutating func connectSucceeded(
        generation: UInt64,
        resetAttempt: Bool = true,
        alwaysAnnounce: Bool = false
    ) -> ConnectSuccessDecision {
        guard isActivationCurrent(generation) else {
            checkInvariants()
            return .ignored
        }
        switch state {
        case .connecting, .reconnecting, .connected:
            let shouldAnnounce = alwaysAnnounce || state != .connected
            state = .connected
            if resetAttempt {
                attempt = 0
            }
            pendingKeepaliveFailure = nil
            checkInvariants()
            return .connected(shouldAnnounceStatus: shouldAnnounce)
        case .backingOff, .failed, .suspended, .ended:
            checkInvariants()
            return .ignored
        }
    }

    package mutating func resetReconnectAttempts(generation: UInt64) {
        guard isActivationCurrent(generation) else {
            checkInvariants()
            return
        }
        switch state {
        case .connecting, .connected:
            attempt = 0
        case .backingOff, .reconnecting, .failed, .suspended, .ended:
            break
        }
        checkInvariants()
    }

    package mutating func takePendingKeepaliveFailure() -> TransportError? {
        defer { pendingKeepaliveFailure = nil }
        return pendingKeepaliveFailure
    }

    package mutating func markSkipNextReconnectDelay(generation: UInt64) {
        guard isActivationCurrent(generation) else {
            checkInvariants()
            return
        }
        skipNextReconnectDelay = true
        checkInvariants()
    }

    package mutating func connectFailed(
        _ failure: TransportError,
        generation: UInt64,
        immediate: Bool = false
    ) -> FailureDecision {
        var generator = SystemRandomNumberGenerator()
        return connectFailed(failure, generation: generation, immediate: immediate, using: &generator)
    }

    package mutating func connectFailed<G: RandomNumberGenerator>(
        _ failure: TransportError,
        generation: UInt64,
        immediate: Bool = false,
        using generator: inout G
    ) -> FailureDecision {
        guard isActivationCurrent(generation) else {
            checkInvariants()
            return .ignored
        }
        switch state {
        case .connecting, .reconnecting, .connected:
            break
        case .backingOff, .failed, .suspended, .ended:
            checkInvariants()
            return .ignored
        }
        return transitionOnFailure(failure, immediate: immediate, using: &generator)
    }

    package mutating func streamDropped(
        _ failure: TransportError,
        generation: UInt64,
        immediate: Bool = false,
        keepConnectedForSilentReopen: Bool = false
    ) -> StreamDropDecision {
        var generator = SystemRandomNumberGenerator()
        return streamDropped(
            failure,
            generation: generation,
            immediate: immediate,
            keepConnectedForSilentReopen: keepConnectedForSilentReopen,
            using: &generator)
    }

    package mutating func streamDropped<G: RandomNumberGenerator>(
        _ failure: TransportError,
        generation: UInt64,
        immediate: Bool = false,
        keepConnectedForSilentReopen: Bool = false,
        using generator: inout G
    ) -> StreamDropDecision {
        guard isActivationCurrent(generation), state == .connected else {
            checkInvariants()
            return .ignored
        }
        if resubscribeRequested {
            resubscribeRequested = false
            if pendingKeepaliveFailure == nil {
                checkInvariants()
                return .resubscribeOnCurrentConnection
            }
        }
        let effectiveFailure = pendingKeepaliveFailure ?? failure
        pendingKeepaliveFailure = nil
        if keepConnectedForSilentReopen, effectiveFailure.isRetryable, !isTransportSuspect {
            activeProbe = nil
            checkInvariants()
            return .reopenOnCurrentConnection
        }
        switch transitionOnFailure(effectiveFailure, immediate: immediate, using: &generator) {
        case .ignored:
            return .ignored
        case .fail(let terminal):
            return .fail(terminal)
        case .scheduleBackoff(let nextAttempt, let delay, let token, let status):
            return .scheduleBackoff(attempt: nextAttempt, delay: delay, token: token, status: status)
        case .reconnectImmediately(let nextAttempt, let status):
            return .reconnectImmediately(attempt: nextAttempt, status: status)
        }
    }

    package mutating func timerFired(generation: UInt64, token: UInt64) -> TimerDecision {
        guard isActivationCurrent(generation),
            case .backingOff(let currentAttempt, _, let failure, let activeToken) = state,
            activeToken == token
        else {
            checkInvariants()
            return .ignored
        }
        state = .reconnecting(attempt: currentAttempt, failure: failure)
        checkInvariants()
        return .dial(attempt: currentAttempt)
    }

    package mutating func requestResubscribe() -> Bool {
        guard phase == .active, state == .connected else {
            checkInvariants()
            return false
        }
        resubscribeRequested = true
        checkInvariants()
        return true
    }

    package mutating func routeChanged(
        now: ContinuousClock.Instant,
        timeout: Duration
    ) -> ProbeDecision {
        requestProbe(
            now: now,
            timeout: timeout,
            skipDelayOnFailure: true,
            replaceOnlyIfExplicitTimeout: false,
            hasExplicitTimeout: true)
    }

    package mutating func requestProbe(
        now: ContinuousClock.Instant,
        timeout: Duration,
        skipDelayOnFailure: Bool,
        replaceOnlyIfExplicitTimeout: Bool = false,
        hasExplicitTimeout: Bool = true,
        requireConnected: Bool = true
    ) -> ProbeDecision {
        let allowed: Bool
        if requireConnected {
            allowed = state == .connected
        } else {
            switch state {
            case .connecting, .connected, .reconnecting:
                allowed = true
            case .suspended, .backingOff, .failed, .ended:
                allowed = false
            }
        }
        guard phase == .active, allowed else {
            checkInvariants()
            return .ignored
        }
        let deadline = now.advanced(by: timeout)
        if var existing = activeProbe {
            if skipDelayOnFailure {
                existing.skipDelayOnFailure = true
                activeProbe = existing
            }
            let mayReplace = (!replaceOnlyIfExplicitTimeout || hasExplicitTimeout) && existing.deadline > deadline
            guard mayReplace else {
                checkInvariants()
                return .join(token: existing.token)
            }
            let previousToken = existing.token
            nextProbeToken &+= 1
            let newToken = nextProbeToken
            activeProbe = ProbeState(
                token: newToken,
                generation: activationGeneration,
                deadline: deadline,
                skipDelayOnFailure: skipDelayOnFailure || existing.skipDelayOnFailure)
            checkInvariants()
            return .replace(
                cancelToken: previousToken,
                startToken: newToken,
                generation: activationGeneration,
                deadline: deadline)
        }
        nextProbeToken &+= 1
        let newToken = nextProbeToken
        activeProbe = ProbeState(
            token: newToken,
            generation: activationGeneration,
            deadline: deadline,
            skipDelayOnFailure: skipDelayOnFailure)
        checkInvariants()
        return .start(token: newToken, generation: activationGeneration, deadline: deadline)
    }

    package mutating func probeSucceeded(token: UInt64, generation: UInt64) -> Bool {
        guard isProbeCurrent(token, generation: generation) else {
            checkInvariants()
            return false
        }
        activeProbe = nil
        checkInvariants()
        return true
    }

    package mutating func probeFailed(
        _ failure: TransportError,
        token: UInt64,
        generation: UInt64
    ) -> ProbeFailureDecision {
        guard isProbeCurrent(token, generation: generation), let probe = activeProbe else {
            checkInvariants()
            return .ignored
        }
        activeProbe = nil
        isTransportSuspect = true
        if probe.skipDelayOnFailure {
            skipNextReconnectDelay = true
        }
        pendingKeepaliveFailure = failure
        checkInvariants()
        return .tearDownConnection(failure: failure, skipNextDelay: skipNextReconnectDelay)
    }

    package mutating func finishProbe(token: UInt64) {
        if activeProbe?.token == token {
            activeProbe = nil
        }
        checkInvariants()
    }

    @discardableResult
    package mutating func cancelProbe() -> UInt64? {
        guard let token = activeProbe?.token else { return nil }
        activeProbe = nil
        checkInvariants()
        return token
    }

    package mutating func recordKeepaliveFailure(
        _ failure: TransportError,
        generation: UInt64
    ) -> Bool {
        guard isActivationCurrent(generation), state == .connected else {
            checkInvariants()
            return false
        }
        isTransportSuspect = true
        pendingKeepaliveFailure = failure
        checkInvariants()
        return true
    }

    package mutating func requestDeferredRevalidation(timeout: Duration) -> Bool {
        guard phase == .active, state == .connected else {
            checkInvariants()
            return false
        }
        isRevalidationRequested = true
        if let pending = pendingRevalidationTimeout {
            pendingRevalidationTimeout = min(pending, timeout)
        } else {
            pendingRevalidationTimeout = timeout
        }
        checkInvariants()
        return true
    }

    package mutating func takeDeferredRevalidationTimeout() -> Duration? {
        defer {
            pendingRevalidationTimeout = nil
            checkInvariants()
        }
        return pendingRevalidationTimeout
    }

    package mutating func consumeRevalidationOrWakeRequest() -> Bool {
        if isRevalidationRequested || immediateAttemptRequested || isTransportSuspect {
            isRevalidationRequested = false
            checkInvariants()
            return true
        }
        return false
    }

    package func checkInvariants() {
        precondition(attempt >= 0)
        if !hasEstablishedConnection {
            precondition(connectionGeneration == 0)
        }
        switch state {
        case .suspended, .ended:
            precondition(attempt == 0)
            precondition(!isTransportSuspect)
            precondition(!skipNextReconnectDelay)
            precondition(!resubscribeRequested)
            precondition(!immediateAttemptRequested)
            precondition(pendingKeepaliveFailure == nil)
            precondition(activeProbe == nil)
            precondition(pendingRevalidationTimeout == nil)
            precondition(!isRevalidationRequested)
        case .connecting:
            precondition(activationGeneration > 0)
            if let probe = activeProbe {
                precondition(probe.generation == activationGeneration)
                precondition(probe.token > 0 && probe.token <= nextProbeToken)
            }
            precondition(pendingRevalidationTimeout == nil)
            precondition(!isRevalidationRequested)
        case .connected:
            precondition(activationGeneration > 0)
            if let probe = activeProbe {
                precondition(probe.generation == activationGeneration)
                precondition(probe.token > 0 && probe.token <= nextProbeToken)
            }
        case .backingOff(let backingOffAttempt, let delay, let failure, let timerToken):
            precondition(activationGeneration > 0)
            precondition(backingOffAttempt >= 1 && attempt == backingOffAttempt)
            precondition(delay > .zero)
            precondition(failure.isRetryable)
            precondition(timerToken > 0 && timerToken <= nextTimerToken)
            precondition(activeProbe == nil)
            precondition(pendingRevalidationTimeout == nil)
            precondition(!isRevalidationRequested)
        case .reconnecting(let reconnectingAttempt, let failure):
            precondition(activationGeneration > 0)
            precondition(reconnectingAttempt >= 1 && attempt == reconnectingAttempt)
            precondition(failure.isRetryable)
            if let probe = activeProbe {
                precondition(probe.generation == activationGeneration)
                precondition(probe.token > 0 && probe.token <= nextProbeToken)
            }
            precondition(pendingRevalidationTimeout == nil)
            precondition(!isRevalidationRequested)
        case .failed(let failure):
            precondition(activationGeneration > 0)
            precondition(!failure.isRetryable)
            precondition(activeProbe == nil)
            precondition(pendingRevalidationTimeout == nil)
            precondition(!isRevalidationRequested)
            precondition(pendingKeepaliveFailure == nil)
        }
    }

    private mutating func clearActivationTransientState() {
        attempt = 0
        isTransportSuspect = false
        skipNextReconnectDelay = false
        resubscribeRequested = false
        immediateAttemptRequested = false
        pendingKeepaliveFailure = nil
        activeProbe = nil
        pendingRevalidationTimeout = nil
        isRevalidationRequested = false
    }

    private mutating func transitionOnFailure<G: RandomNumberGenerator>(
        _ failure: TransportError,
        immediate: Bool,
        using generator: inout G
    ) -> FailureDecision {
        if failure == .timedOut {
            isTransportSuspect = true
        }
        activeProbe = nil
        pendingRevalidationTimeout = nil
        isRevalidationRequested = false
        pendingKeepaliveFailure = nil
        resubscribeRequested = false
        guard failure.isRetryable else {
            state = .failed(failure)
            checkInvariants()
            return .fail(failure)
        }
        attempt += 1
        let skipped = skipNextReconnectDelay
        skipNextReconnectDelay = false
        let delay: Duration = (skipped || immediate)
            ? .zero
            : reconnectPolicy.delay(beforeAttempt: attempt, using: &generator)
        let status = EventsSessionStatus.reconnecting(attempt: attempt, delay: delay, failure: failure)
        if delay > .zero {
            nextTimerToken &+= 1
            let token = nextTimerToken
            state = .backingOff(attempt: attempt, delay: delay, failure: failure, timerToken: token)
            checkInvariants()
            return .scheduleBackoff(attempt: attempt, delay: delay, token: token, status: status)
        }
        state = .reconnecting(attempt: attempt, failure: failure)
        checkInvariants()
        return .reconnectImmediately(attempt: attempt, status: status)
    }
}
