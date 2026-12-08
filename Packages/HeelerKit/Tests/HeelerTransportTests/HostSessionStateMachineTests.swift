import Foundation
import Testing

import HeelerCore
import HeelerTransport
import HeelerCoreTestSupport

@Suite("HostSessionStateMachine")
struct HostSessionStateMachineTests {
    private static let deterministicPolicy = ReconnectPolicy(
        initialDelay: .seconds(1),
        multiplier: 2,
        maxDelay: .seconds(4),
        jitterFraction: 0)

    private static let retryableFailures: [TransportError] = [
        .timedOut,
        .sshUnreachable(detail: "unreachable"),
        .channelFailed(detail: "channel closed"),
        .herdrCoreNotRunning(socketPath: "/tmp/herdr.sock", socketFilePresent: false),
        .tmuxServerNotRunning(socketName: "default"),
    ]

    private static let terminalFailures: [TransportError] = [
        .herdrCoreNotInstalled,
        .herdrCoreUpdateRequired(command: "herdr-core update"),
        .socketNotFound(path: "/tmp/herdr.sock"),
        .tmuxNotInstalled,
    ]

    @Test func initialStateIsSuspendedAndIgnoresNonStartEvents() {
        var machine = HostSessionStateMachine(reconnectPolicy: Self.deterministicPolicy)
        let now = ContinuousClock.now

        #expect(machine.state == .suspended)
        #expect(machine.phase == .suspended)
        #expect(machine.activationGeneration == 0)
        #expect(machine.connectionGeneration == 0)
        #expect(!machine.hasEstablishedConnection)
        #expect(machine.attempt == 0)
        #expect(!machine.isConnected)
        #expect(!machine.isRunning)
        #expect(!machine.isDialing)
        #expect(machine.terminalFailure == nil)
        #expect(machine.activeBackoffToken == nil)

        #expect(machine.suspend() == .ignored)
        #expect(machine.cancelConnecting() == .ignored)
        #expect(machine.wakeForImmediateAttempt() == .ignored)
        #expect(machine.markTransportEstablished(generation: 0) == nil)
        #expect(machine.connectSucceeded(generation: 0) == .ignored)
        #expect(machine.connectFailed(.timedOut, generation: 0) == .ignored)
        #expect(machine.streamDropped(.timedOut, generation: 0) == .ignored)
        #expect(machine.timerFired(generation: 0, token: 1) == .ignored)
        #expect(machine.routeChanged(now: now, timeout: .seconds(3)) == .ignored)
        #expect(machine.requestProbe(now: now, timeout: .seconds(5), skipDelayOnFailure: false) == .ignored)
        let resubscribed = machine.requestResubscribe()
        let deferred = machine.requestDeferredRevalidation(timeout: .seconds(5))
        let closed = machine.markConnectionClosed(connectionGeneration: 0)
        #expect(!resubscribed)
        #expect(!deferred)
        #expect(!closed)
        machine.checkInvariants()
    }

    @Test func resumeStartsRunAndRejectsDoubleStartAcrossAllActiveStates() {
        var machine = HostSessionStateMachine(reconnectPolicy: Self.deterministicPolicy)
        var rng = SeededPRNG(seed: 11)

        #expect(machine.start() == .startRun(generation: 1, status: .connecting))
        #expect(machine.state == .connecting)
        #expect(machine.activationGeneration == 1)
        #expect(machine.isDialing)
        #expect(machine.resume() == .ignored)
        #expect(machine.start() == .ignored)

        #expect(machine.connectSucceeded(generation: 1) == .connected(shouldAnnounceStatus: true))
        #expect(machine.resume() == .ignored)

        let drop = machine.streamDropped(.timedOut, generation: 1, using: &rng)
        #expect(
            drop
                == .scheduleBackoff(
                    attempt: 1,
                    delay: .seconds(1),
                    token: 1,
                    status: .reconnecting(attempt: 1, delay: .seconds(1), failure: .timedOut)))
        #expect(machine.resume() == .ignored)

        #expect(machine.timerFired(generation: 1, token: 1) == .dial(attempt: 1))
        #expect(machine.resume() == .ignored)

        #expect(machine.connectFailed(.herdrCoreNotInstalled, generation: 1, using: &rng) == .fail(.herdrCoreNotInstalled))
        #expect(machine.resume() == .ignored)
        #expect(machine.activationGeneration == 1)
        machine.checkInvariants()
    }

    @Test func transportGenerationStartsAtZeroAndIncrementsMonotonicallyAcrossSuspend() {
        var machine = HostSessionStateMachine(reconnectPolicy: Self.deterministicPolicy)

        #expect(machine.resume() == .startRun(generation: 1, status: .connecting))
        #expect(machine.markTransportEstablished(generation: 1) == 0)
        #expect(machine.hasEstablishedConnection)
        #expect(machine.connectionGeneration == 0)
        #expect(machine.markTransportEstablished(generation: 1) == 1)
        #expect(machine.connectionGeneration == 1)

        #expect(machine.suspend() == .windDown(status: .suspended))
        machine.completeWindDown()
        #expect(machine.markTransportEstablished(generation: 1) == nil)
        #expect(machine.connectionGeneration == 1)

        #expect(machine.resume() == .startRun(generation: 2, status: .connecting))
        #expect(machine.markTransportEstablished(generation: 1) == nil)
        #expect(machine.markTransportEstablished(generation: 2) == 2)
        #expect(machine.connectionGeneration == 2)
        machine.checkInvariants()
    }

    @Test func connectSucceededRespectsAlwaysAnnounceAndRejectsInvalidStates() {
        var machine = HostSessionStateMachine(reconnectPolicy: Self.deterministicPolicy)
        var rng = SeededPRNG(seed: 22)

        #expect(machine.resume() == .startRun(generation: 1, status: .connecting))
        #expect(machine.connectSucceeded(generation: 99) == .ignored)
        #expect(machine.connectSucceeded(generation: 1, resetAttempt: true, alwaysAnnounce: false) == .connected(shouldAnnounceStatus: true))
        #expect(machine.connectSucceeded(generation: 1, resetAttempt: true, alwaysAnnounce: false) == .connected(shouldAnnounceStatus: false))
        #expect(machine.connectSucceeded(generation: 1, resetAttempt: true, alwaysAnnounce: true) == .connected(shouldAnnounceStatus: true))

        _ = machine.streamDropped(.timedOut, generation: 1, using: &rng)
        #expect(machine.connectSucceeded(generation: 1) == .ignored)
        #expect(machine.timerFired(generation: 1, token: 1) == .dial(attempt: 1))
        #expect(machine.connectSucceeded(generation: 1, resetAttempt: true, alwaysAnnounce: false) == .connected(shouldAnnounceStatus: true))
        #expect(machine.attempt == 0)
        machine.checkInvariants()
    }

    @Test func retryableConnectFailureSchedulesBoundedBackoffAndValidatesTimerTokens() {
        var machine = HostSessionStateMachine(reconnectPolicy: Self.deterministicPolicy)
        var rng = SeededPRNG(seed: 33)

        #expect(machine.resume() == .startRun(generation: 1, status: .connecting))
        let failure = TransportError.sshUnreachable(detail: "down")

        let expectedDelays: [Duration] = [.seconds(1), .seconds(2), .seconds(4), .seconds(4)]
        for (index, expectedDelay) in expectedDelays.enumerated() {
            let expectedAttempt = index + 1
            let expectedToken = UInt64(index + 1)
            let decision = machine.connectFailed(failure, generation: 1, using: &rng)
            #expect(
                decision
                    == .scheduleBackoff(
                        attempt: expectedAttempt,
                        delay: expectedDelay,
                        token: expectedToken,
                        status: .reconnecting(attempt: expectedAttempt, delay: expectedDelay, failure: failure)))
            #expect(machine.activeBackoffToken == expectedToken)
            #expect(machine.timerFired(generation: 99, token: expectedToken) == .ignored)
            #expect(machine.timerFired(generation: 1, token: expectedToken + 100) == .ignored)
            #expect(machine.connectFailed(failure, generation: 1, using: &rng) == .ignored)
            #expect(machine.timerFired(generation: 1, token: expectedToken) == .dial(attempt: expectedAttempt))
            #expect(machine.timerFired(generation: 1, token: expectedToken) == .ignored)
        }

        #expect(machine.connectSucceeded(generation: 1, resetAttempt: true) == .connected(shouldAnnounceStatus: true))
        #expect(machine.attempt == 0)
        machine.checkInvariants()
    }

    @Test func nonRetryableFailureStopsRunUntilExplicitRetry() {
        var machine = HostSessionStateMachine(reconnectPolicy: Self.deterministicPolicy)
        var rng = SeededPRNG(seed: 44)
        let now = ContinuousClock.now

        #expect(machine.resume() == .startRun(generation: 1, status: .connecting))
        #expect(
            machine.connectFailed(.herdrCoreUpdateRequired(command: "herdr-core update"), generation: 1, using: &rng)
                == .fail(.herdrCoreUpdateRequired(command: "herdr-core update")))
        #expect(machine.phase == .active)
        #expect(!machine.isRunning)
        #expect(machine.terminalFailure == .herdrCoreUpdateRequired(command: "herdr-core update"))

        #expect(machine.resume() == .ignored)
        #expect(machine.connectSucceeded(generation: 1) == .ignored)
        #expect(machine.connectFailed(.timedOut, generation: 1, using: &rng) == .ignored)
        #expect(machine.streamDropped(.timedOut, generation: 1, using: &rng) == .ignored)
        #expect(machine.timerFired(generation: 1, token: 1) == .ignored)
        #expect(machine.routeChanged(now: now, timeout: .seconds(3)) == .ignored)

        #expect(
            machine.retry()
                == .windDownAndStartRun(generation: 2, status: .connecting, abandon: true))
        machine.completeWindDown()
        #expect(machine.state == .connecting)
        #expect(machine.terminalFailure == nil)
        #expect(machine.activationGeneration == 2)
        machine.checkInvariants()
    }

    @Test func cancelConnectingSuspendsNonLiveStatesAndLeavesConnectedUntouched() {
        var machine = HostSessionStateMachine(reconnectPolicy: Self.deterministicPolicy)
        var rng = SeededPRNG(seed: 55)

        #expect(machine.resume() == .startRun(generation: 1, status: .connecting))
        #expect(machine.cancelConnecting() == .windDown(status: .suspended))
        machine.completeWindDown()
        #expect(machine.state == .suspended)

        #expect(machine.resume() == .startRun(generation: 2, status: .connecting))
        #expect(machine.connectSucceeded(generation: 2) == .connected(shouldAnnounceStatus: true))
        #expect(machine.cancelConnecting() == .ignored)
        #expect(machine.state == .connected)

        #expect(machine.cancelConnecting(hasLiveLink: false) == .windDown(status: .suspended))
        machine.completeWindDown()
        #expect(machine.state == .suspended)

        #expect(machine.resume() == .startRun(generation: 3, status: .connecting))
        _ = machine.connectFailed(.timedOut, generation: 3, using: &rng)
        #expect(machine.cancelConnecting() == .windDown(status: .suspended))
        machine.completeWindDown()
        #expect(machine.state == .suspended)

        #expect(machine.resume() == .startRun(generation: 4, status: .connecting))
        _ = machine.connectFailed(.tmuxNotInstalled, generation: 4, using: &rng)
        #expect(machine.cancelConnecting() == .windDown(status: .suspended))
        machine.completeWindDown()
        #expect(machine.state == .suspended)
        machine.checkInvariants()
    }

    @Test func suspendInvalidatesInFlightBackoffAndResumeRecoversCleanly() {
        var machine = HostSessionStateMachine(reconnectPolicy: Self.deterministicPolicy)
        var rng = SeededPRNG(seed: 66)

        #expect(machine.resume() == .startRun(generation: 1, status: .connecting))
        let failure = TransportError.sshUnreachable(detail: "offline")
        #expect(
            machine.connectFailed(failure, generation: 1, using: &rng)
                == .scheduleBackoff(
                    attempt: 1,
                    delay: .seconds(1),
                    token: 1,
                    status: .reconnecting(attempt: 1, delay: .seconds(1), failure: failure)))

        #expect(machine.suspend() == .windDown(status: .suspended))
        #expect(machine.isWindingDown)
        machine.completeWindDown()
        #expect(!machine.isWindingDown)
        #expect(machine.timerFired(generation: 1, token: 1) == .ignored)

        #expect(machine.resume() == .startRun(generation: 2, status: .connecting))
        #expect(machine.connectSucceeded(generation: 1) == .ignored)
        #expect(machine.connectFailed(failure, generation: 1, using: &rng) == .ignored)
        #expect(machine.connectSucceeded(generation: 2) == .connected(shouldAnnounceStatus: true))
        machine.checkInvariants()
    }

    @Test func retryFromSuspendedStartsDirectlyAndFromActiveWindsDownWithAbandon() {
        var machine = HostSessionStateMachine(reconnectPolicy: Self.deterministicPolicy)
        let now = ContinuousClock.now

        #expect(machine.retry() == .startRun(generation: 1, status: .connecting))
        #expect(!machine.isWindingDown)
        #expect(machine.connectSucceeded(generation: 1) == .connected(shouldAnnounceStatus: true))
        let probe = machine.routeChanged(now: now, timeout: .seconds(3))
        guard case .start(let probeToken, let probeGen, _) = probe else {
            Issue.record("expected probe start")
            return
        }
        #expect(probeGen == 1)

        #expect(machine.retry() == .windDownAndStartRun(generation: 2, status: .connecting, abandon: true))
        #expect(machine.isWindingDown)
        let probeOK = machine.probeSucceeded(token: probeToken, generation: 1)
        #expect(!probeOK)
        #expect(machine.probeFailed(.timedOut, token: probeToken, generation: 1) == .ignored)
        machine.completeWindDown()
        #expect(machine.state == .connecting)
        #expect(machine.activationGeneration == 2)
        machine.checkInvariants()
    }

    @Test func resubscribeSilentReopenAndKeepaliveFailurePrecedence() {
        var machine = HostSessionStateMachine(reconnectPolicy: Self.deterministicPolicy)
        var rng = SeededPRNG(seed: 77)

        #expect(machine.resume() == .startRun(generation: 1, status: .connecting))
        #expect(machine.connectSucceeded(generation: 1) == .connected(shouldAnnounceStatus: true))

        let resub1 = machine.requestResubscribe()
        #expect(resub1)
        #expect(
            machine.streamDropped(.channelFailed(detail: "ended"), generation: 1, using: &rng)
                == .resubscribeOnCurrentConnection)
        #expect(machine.state == .connected)

        #expect(
            machine.streamDropped(
                .channelFailed(detail: "reopen"),
                generation: 1,
                keepConnectedForSilentReopen: true,
                using: &rng)
                == .reopenOnCurrentConnection)
        #expect(machine.state == .connected)

        let resub2 = machine.requestResubscribe()
        let recorded = machine.recordKeepaliveFailure(.socketNotFound(path: "/tmp/herdr.sock"), generation: 1)
        #expect(resub2)
        #expect(recorded)
        #expect(
            machine.streamDropped(.channelFailed(detail: "ended"), generation: 1, using: &rng)
                == .fail(.socketNotFound(path: "/tmp/herdr.sock")))
        #expect(machine.state == .failed(.socketNotFound(path: "/tmp/herdr.sock")))

        #expect(machine.retry() == .windDownAndStartRun(generation: 2, status: .connecting, abandon: true))
        machine.completeWindDown()
        #expect(machine.connectSucceeded(generation: 2) == .connected(shouldAnnounceStatus: true))
        machine.markTransportAbandoned(generation: 2)
        #expect(machine.state == .connecting)
        #expect(machine.connectSucceeded(generation: 2) == .connected(shouldAnnounceStatus: true))
        machine.checkInvariants()
    }

    @Test func routeChangedTightensProbeAndSkipsNextReconnectDelayOnce() {
        var machine = HostSessionStateMachine(reconnectPolicy: Self.deterministicPolicy)
        var rng = SeededPRNG(seed: 88)
        let now = ContinuousClock.now

        #expect(machine.resume() == .startRun(generation: 1, status: .connecting))
        #expect(machine.connectSucceeded(generation: 1) == .connected(shouldAnnounceStatus: true))

        let first = machine.requestProbe(now: now, timeout: .seconds(30), skipDelayOnFailure: false)
        guard case .start(let firstToken, _, _) = first else {
            Issue.record("expected initial probe start")
            return
        }
        #expect(machine.requestProbe(now: now, timeout: .seconds(30), skipDelayOnFailure: false) == .join(token: firstToken))

        let tightened = machine.routeChanged(now: now, timeout: .seconds(3))
        guard case .replace(let cancelledToken, let secondToken, let generation, _) = tightened else {
            Issue.record("expected probe replacement on tighter route change timeout")
            return
        }
        #expect(cancelledToken == firstToken)
        #expect(generation == 1)
        #expect(machine.probeFailed(.timedOut, token: firstToken, generation: 1) == .ignored)

        #expect(
            machine.probeFailed(.timedOut, token: secondToken, generation: 1)
                == .tearDownConnection(failure: .timedOut, skipNextDelay: true))
        #expect(machine.isTransportSuspect)
        #expect(machine.skipNextReconnectDelay)

        #expect(
            machine.streamDropped(.channelFailed(detail: "closed"), generation: 1, using: &rng)
                == .reconnectImmediately(
                    attempt: 1,
                    status: .reconnecting(attempt: 1, delay: .zero, failure: .timedOut)))
        #expect(!machine.skipNextReconnectDelay)
        #expect(machine.state == .reconnecting(attempt: 1, failure: .timedOut))

        #expect(
            machine.connectFailed(.timedOut, generation: 1, using: &rng)
                == .scheduleBackoff(
                    attempt: 2,
                    delay: .seconds(2),
                    token: 1,
                    status: .reconnecting(attempt: 2, delay: .seconds(2), failure: .timedOut)))
        machine.checkInvariants()
    }

    @Test func wakeForImmediateAttemptAndDeferredRevalidation() {
        var machine = HostSessionStateMachine(reconnectPolicy: Self.deterministicPolicy)
        var rng = SeededPRNG(seed: 99)

        #expect(machine.resume() == .startRun(generation: 1, status: .connecting))
        _ = machine.connectFailed(.tmuxServerNotRunning(socketName: "default"), generation: 1, using: &rng)
        #expect(machine.wakeForImmediateAttempt() == .cancelWaitAndRetryNow)
        #expect(machine.timerFired(generation: 1, token: 1) == .ignored)
        let consumedFirst = machine.consumeImmediateAttemptRequest()
        let consumedSecond = machine.consumeImmediateAttemptRequest()
        #expect(consumedFirst)
        #expect(!consumedSecond)

        #expect(machine.connectSucceeded(generation: 1) == .connected(shouldAnnounceStatus: true))
        let requested5 = machine.requestDeferredRevalidation(timeout: .seconds(5))
        let requested3 = machine.requestDeferredRevalidation(timeout: .seconds(3))
        #expect(requested5)
        #expect(requested3)
        #expect(machine.pendingRevalidationTimeout == .seconds(3))
        let consumedWake = machine.consumeRevalidationOrWakeRequest()
        #expect(consumedWake)
        #expect(!machine.isRevalidationRequested)
        #expect(machine.takeDeferredRevalidationTimeout() == .seconds(3))
        #expect(machine.takeDeferredRevalidationTimeout() == nil)

        _ = machine.connectFailed(.tmuxNotInstalled, generation: 1, using: &rng)
        #expect(machine.wakeForImmediateAttempt() == .restartRun(generation: 2, status: .connecting))
        #expect(machine.activationGeneration == 2)
        #expect(machine.state == .connecting)
        machine.checkInvariants()
    }

    @Test func stopIsTerminalAndIdempotentFromEveryState() {
        let now = ContinuousClock.now
        var rng = SeededPRNG(seed: 101)

        for variant in 0..<6 {
            var machine = HostSessionStateMachine(reconnectPolicy: Self.deterministicPolicy)
            switch variant {
            case 0:
                break
            case 1:
                _ = machine.resume()
            case 2:
                _ = machine.resume()
                _ = machine.connectSucceeded(generation: 1)
            case 3:
                _ = machine.resume()
                _ = machine.connectFailed(.timedOut, generation: 1, using: &rng)
            case 4:
                _ = machine.resume()
                _ = machine.connectFailed(.timedOut, generation: 1, using: &rng)
                _ = machine.timerFired(generation: 1, token: 1)
            default:
                _ = machine.resume()
                _ = machine.connectFailed(.herdrCoreNotInstalled, generation: 1, using: &rng)
            }

            let generationBeforeStop = machine.activationGeneration
            let connectionGenBeforeStop = machine.connectionGeneration
            #expect(machine.stop() == .windDown(status: .ended))
            machine.completeWindDown()
            #expect(machine.state == .ended)
            #expect(machine.phase == .ended)
            #expect(machine.stop() == .ignored)
            #expect(machine.start() == .ignored)
            #expect(machine.resume() == .ignored)
            #expect(machine.retry() == .ignored)
            #expect(machine.suspend() == .ignored)
            #expect(machine.cancelConnecting() == .ignored)
            #expect(machine.wakeForImmediateAttempt() == .ignored)
            #expect(machine.connectSucceeded(generation: generationBeforeStop) == .ignored)
            #expect(machine.connectFailed(.timedOut, generation: generationBeforeStop, using: &rng) == .ignored)
            #expect(machine.streamDropped(.timedOut, generation: generationBeforeStop, using: &rng) == .ignored)
            #expect(machine.timerFired(generation: generationBeforeStop, token: 1) == .ignored)
            #expect(machine.routeChanged(now: now, timeout: .seconds(3)) == .ignored)
            #expect(machine.markTransportEstablished(generation: generationBeforeStop) == nil)
            #expect(machine.activationGeneration == generationBeforeStop)
            #expect(machine.connectionGeneration == connectionGenBeforeStop)
            machine.checkInvariants()
        }
    }

    @Test func seededInterleavingPreservesSafetyAndLivenessAcross500Seeds() {
        let baseInstant = ContinuousClock.now
        let seedCount = 500
        let eventsPerSeed = 120

        for seed in UInt64(1)...UInt64(seedCount) {
            var rng = SeededPRNG(seed: seed)
            let policy: ReconnectPolicy = seed.isMultiple(of: 2)
                ? ReconnectPolicy.default
                : Self.deterministicPolicy
            var machine = HostSessionStateMachine(reconnectPolicy: policy)
            var now = baseInstant

            var previousActivationGen = machine.activationGeneration
            var previousConnectionGen = machine.connectionGeneration
            var knownTimers: [(generation: UInt64, token: UInt64)] = []
            var knownProbes: [(generation: UInt64, token: UInt64)] = []
            var firedTimerTokens: Set<UInt64> = []
            var stopped = false

            for _ in 0..<eventsPerSeed {
                now = now.advanced(by: .milliseconds(rng.nextInt(in: 1...500)))
                let pick = rng.nextInt(in: 0...99)
                let wasActive = machine.phase == .active
                let wasSuspended = machine.state == .suspended
                let currentGen = machine.activationGeneration

                let targetGeneration: UInt64
                if currentGen > 0, rng.nextBool(numerator: 1, denominator: 5) {
                    targetGeneration = currentGen - 1
                } else {
                    targetGeneration = currentGen
                }

                if pick < 12 {
                    let decision = machine.start()
                    if stopped || wasActive {
                        #expect(decision == .ignored, "seed \(seed): start/resume must not double-connect")
                    } else {
                        #expect(
                            decision == .startRun(generation: previousActivationGen + 1, status: .connecting),
                            "seed \(seed): start from suspended must launch a single run")
                    }
                } else if pick < 20 {
                    let decision = machine.retry()
                    if stopped {
                        #expect(decision == .ignored, "seed \(seed): retry after stop must be ignored")
                    } else if wasSuspended {
                        #expect(decision == .startRun(generation: previousActivationGen + 1, status: .connecting))
                    } else {
                        #expect(
                            decision
                                == .windDownAndStartRun(
                                    generation: previousActivationGen + 1,
                                    status: .connecting,
                                    abandon: true))
                    }
                } else if pick < 32 {
                    if rng.nextBool(numerator: 1, denominator: 2) {
                        let installed = machine.markTransportEstablished(generation: targetGeneration)
                        if stopped || wasSuspended || targetGeneration != currentGen {
                            #expect(installed == nil, "seed \(seed): stale/inactive transport install must be rejected")
                        }
                    }
                    let decision = machine.connectSucceeded(
                        generation: targetGeneration,
                        resetAttempt: rng.nextBool(numerator: 2, denominator: 3),
                        alwaysAnnounce: rng.nextBool(numerator: 1, denominator: 2))
                    if stopped || wasSuspended || targetGeneration != currentGen {
                        #expect(decision == .ignored, "seed \(seed): connectSucceeded must be ignored when stale/suspended/stopped")
                    }
                } else if pick < 46 {
                    let failure = rng.nextBool(numerator: 4, denominator: 5)
                        ? (rng.pick(from: Self.retryableFailures) ?? .timedOut)
                        : (rng.pick(from: Self.terminalFailures) ?? .herdrCoreNotInstalled)
                    let decision = machine.connectFailed(
                        failure,
                        generation: targetGeneration,
                        immediate: rng.nextBool(numerator: 1, denominator: 6),
                        using: &rng)
                    if stopped || wasSuspended || targetGeneration != currentGen {
                        #expect(decision == .ignored, "seed \(seed): connectFailed must be ignored when stale/suspended/stopped")
                    }
                    if case .scheduleBackoff(_, let delay, let token, _) = decision {
                        #expect(delay > .zero && delay <= policy.maxDelay)
                        knownTimers.append((currentGen, token))
                    }
                } else if pick < 58 {
                    let failure = rng.nextBool(numerator: 5, denominator: 6)
                        ? (rng.pick(from: Self.retryableFailures) ?? .channelFailed(detail: "eof"))
                        : (rng.pick(from: Self.terminalFailures) ?? .socketNotFound(path: "/tmp/h"))
                    if rng.nextBool(numerator: 1, denominator: 5) {
                        _ = machine.requestResubscribe()
                    }
                    let decision = machine.streamDropped(
                        failure,
                        generation: targetGeneration,
                        immediate: rng.nextBool(numerator: 1, denominator: 6),
                        keepConnectedForSilentReopen: rng.nextBool(numerator: 1, denominator: 4),
                        using: &rng)
                    if stopped || wasSuspended || targetGeneration != currentGen {
                        #expect(decision == .ignored, "seed \(seed): streamDropped must be ignored when stale/suspended/stopped")
                    }
                    if case .scheduleBackoff(_, let delay, let token, _) = decision {
                        #expect(delay > .zero && delay <= policy.maxDelay)
                        knownTimers.append((currentGen, token))
                    }
                } else if pick < 68 {
                    let decision = machine.suspend()
                    if stopped || wasSuspended {
                        #expect(decision == .ignored)
                    } else {
                        #expect(decision == .windDown(status: .suspended))
                    }
                } else if pick < 74 {
                    let decision = machine.cancelConnecting()
                    if stopped || wasSuspended || machine.isConnected {
                        #expect(decision == .ignored)
                    }
                } else if pick < 82 {
                    let timeout = Duration.seconds(rng.nextInt(in: 1...10))
                    let decision = rng.nextBool(numerator: 1, denominator: 2)
                        ? machine.routeChanged(now: now, timeout: timeout)
                        : machine.requestProbe(
                            now: now,
                            timeout: timeout,
                            skipDelayOnFailure: rng.nextBool(numerator: 1, denominator: 2))
                    if stopped || wasSuspended {
                        #expect(decision == .ignored)
                    }
                    switch decision {
                    case .start(let token, let gen, _):
                        knownProbes.append((gen, token))
                    case .replace(_, let startToken, let gen, _):
                        knownProbes.append((gen, startToken))
                    case .ignored, .join:
                        break
                    }
                } else if pick < 88 {
                    if let probe = rng.pick(from: knownProbes) {
                        if rng.nextBool(numerator: 1, denominator: 2) {
                            let ok = machine.probeSucceeded(token: probe.token, generation: probe.generation)
                            if stopped || wasSuspended {
                                #expect(!ok)
                            }
                        } else {
                            let failure = rng.pick(from: Self.retryableFailures) ?? .timedOut
                            let res = machine.probeFailed(failure, token: probe.token, generation: probe.generation)
                            if stopped || wasSuspended {
                                #expect(res == .ignored)
                            }
                        }
                    }
                } else if pick < 95 {
                    let timer = rng.pick(from: knownTimers) ?? (targetGeneration, UInt64(rng.nextInt(in: 1...5)))
                    let decision = machine.timerFired(generation: timer.generation, token: timer.token)
                    if stopped || wasSuspended {
                        #expect(decision == .ignored, "seed \(seed): timer must not fire reconnect after suspend/stop")
                    }
                    if case .dial = decision {
                        #expect(
                            !firedTimerTokens.contains(timer.token),
                            "seed \(seed): backoff timer token \(timer.token) fired twice")
                        firedTimerTokens.insert(timer.token)
                    }
                } else if pick < 98 {
                    if rng.nextBool(numerator: 1, denominator: 2) {
                        machine.completeWindDown()
                    } else {
                        let wake = machine.wakeForImmediateAttempt()
                        if stopped || wasSuspended {
                            #expect(wake == .ignored)
                        }
                    }
                } else {
                    let decision = machine.stop()
                    if stopped {
                        #expect(decision == .ignored)
                    } else {
                        #expect(decision == .windDown(status: .ended))
                        stopped = true
                    }
                }

                #expect(machine.activationGeneration >= previousActivationGen, "seed \(seed): activation generation regressed")
                #expect(machine.connectionGeneration >= previousConnectionGen, "seed \(seed): connection generation regressed")
                #expect(machine.activationGeneration <= UInt64(eventsPerSeed + 2), "seed \(seed): unbounded activation generation")
                if stopped {
                    #expect(machine.state == .ended, "seed \(seed): state escaped terminal ended")
                    #expect(machine.activationGeneration == previousActivationGen)
                    #expect(machine.connectionGeneration == previousConnectionGen)
                }
                if wasSuspended && machine.state == .suspended {
                    #expect(machine.connectionGeneration == previousConnectionGen)
                }
                previousActivationGen = machine.activationGeneration
                previousConnectionGen = machine.connectionGeneration
                machine.checkInvariants()
            }

            if !stopped {
                if machine.phase == .active {
                    #expect(machine.suspend() == .windDown(status: .suspended))
                    machine.completeWindDown()
                }
                let expectedGen = machine.activationGeneration + 1
                #expect(machine.resume() == .startRun(generation: expectedGen, status: .connecting))
                #expect(machine.markTransportEstablished(generation: expectedGen) != nil)
                #expect(machine.connectSucceeded(generation: expectedGen) == .connected(shouldAnnounceStatus: true))
                #expect(machine.state == .connected)

                #expect(machine.stop() == .windDown(status: .ended))
                machine.completeWindDown()
            }

            let finalGen = machine.activationGeneration
            let finalConnGen = machine.connectionGeneration
            #expect(machine.state == .ended)
            #expect(machine.resume() == .ignored)
            #expect(machine.retry() == .ignored)
            #expect(machine.suspend() == .ignored)
            #expect(machine.stop() == .ignored)
            #expect(machine.connectSucceeded(generation: finalGen) == .ignored)
            #expect(machine.connectFailed(.timedOut, generation: finalGen, using: &rng) == .ignored)
            #expect(machine.streamDropped(.timedOut, generation: finalGen, using: &rng) == .ignored)
            #expect(machine.timerFired(generation: finalGen, token: 1) == .ignored)
            #expect(machine.routeChanged(now: now, timeout: .seconds(3)) == .ignored)
            #expect(machine.activationGeneration == finalGen)
            #expect(machine.connectionGeneration == finalConnGen)
            machine.checkInvariants()
        }
    }

    @Test func seededInterleavingIsDeterministicForSameSeed() {
        func runTrace(seed: UInt64) -> [String] {
            var rng = SeededPRNG(seed: seed)
            var machine = HostSessionStateMachine(reconnectPolicy: .default)
            let base = ContinuousClock.now
            var now = base
            var trace: [String] = []
            var timers: [(UInt64, UInt64)] = []
            for _ in 0..<80 {
                now = now.advanced(by: .milliseconds(rng.nextInt(in: 1...200)))
                let gen = machine.activationGeneration
                switch rng.nextInt(in: 0...8) {
                case 0:
                    trace.append("start:\(machine.start())")
                case 1:
                    trace.append("retry:\(machine.retry())")
                case 2:
                    trace.append("ok:\(machine.connectSucceeded(generation: gen))")
                case 3:
                    let failure = rng.pick(from: Self.retryableFailures) ?? .timedOut
                    let decision = machine.connectFailed(failure, generation: gen, using: &rng)
                    if case .scheduleBackoff(_, _, let token, _) = decision {
                        timers.append((gen, token))
                    }
                    trace.append("fail:\(decision)")
                case 4:
                    let failure = rng.pick(from: Self.retryableFailures) ?? .timedOut
                    let decision = machine.streamDropped(failure, generation: gen, using: &rng)
                    if case .scheduleBackoff(_, _, let token, _) = decision {
                        timers.append((gen, token))
                    }
                    trace.append("drop:\(decision)")
                case 5:
                    trace.append("suspend:\(machine.suspend())")
                    machine.completeWindDown()
                case 6:
                    let probe = machine.routeChanged(now: now, timeout: .seconds(3))
                    trace.append("route:\(probe != .ignored)")
                case 7:
                    if let (timerGen, token) = rng.pick(from: timers) {
                        trace.append("timer:\(machine.timerFired(generation: timerGen, token: token))")
                    }
                default:
                    trace.append("cancel:\(machine.cancelConnecting())")
                    machine.completeWindDown()
                }
                trace.append("state:\(machine.state):\(machine.activationGeneration):\(machine.attempt)")
            }
            return trace
        }

        let first = runTrace(seed: 0x5EED_CAFE)
        let second = runTrace(seed: 0x5EED_CAFE)
        #expect(first == second)
    }
}
