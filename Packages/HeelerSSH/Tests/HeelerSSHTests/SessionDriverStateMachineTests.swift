import CLibSSH2
import Testing

@testable import HeelerSSH

private struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func nextInt(upperBound: Int) -> Int {
        precondition(upperBound > 0)
        return Int(next() % UInt64(upperBound))
    }

    mutating func nextBool(percentTrue: Int = 50) -> Bool {
        nextInt(upperBound: 100) < percentTrue
    }
}

private struct InterleavingRunSummary: Equatable {
    let stepsExecuted: Int
    let finalLifecycle: SessionDriverStateMachine.LifecyclePhase
    let opensAcquired: Int
    let opensCancelledInFlight: Int
    let channelsRegistered: Int
    let sendOwnershipAcquisitions: Int
    let waitersWoken: Int
}

@Suite("SessionDriverStateMachine")
struct SessionDriverStateMachineTests {
    @Test("lifecycle progresses cleanly through handshake, auth, forwarding, and close")
    func lifecycleHappyPathAndForwarding() {
        var sm = SessionDriverStateMachine()
        #expect(sm.lifecycle == .idle)
        #expect(sm.canBeginHandshake)
        #expect(!sm.canAuthenticate)
        #expect(!sm.canStartSessionOperation)

        let startHandshake = sm.beginHandshake()
        #expect(startHandshake == .proceed)
        #expect(sm.lifecycle == .handshaking)
        let duplicateHandshake = sm.beginHandshake()
        #expect(duplicateHandshake == .rejectInvalidated)
        let handshaked = sm.completeHandshake()
        #expect(handshaked)
        #expect(sm.lifecycle == .connected)
        #expect(sm.canAuthenticate)
        #expect(!sm.canOpenChannel)

        let authed = sm.completeAuthentication()
        #expect(authed)
        #expect(sm.lifecycle == .authenticated)
        #expect(sm.canStartSessionOperation)
        #expect(sm.canOpenChannel)

        let wokenOnForward = sm.beginForwarding()
        #expect(wokenOnForward == [])
        #expect(sm.lifecycle == .forwarding)
        #expect(sm.isForwarding)
        #expect(sm.isAuthenticated)
        #expect(!sm.canOpenChannel)
        let closeWhileForwarding = sm.beginClose(hasSession: true)
        #expect(closeWhileForwarding == .rejectForwarding)

        sm.endForwarding()
        #expect(sm.lifecycle == .authenticated)
        #expect(!sm.isForwarding)

        let beginClose = sm.beginClose(hasSession: true)
        #expect(beginClose == .proceed(wakeChannelOpenWaiters: []))
        #expect(sm.lifecycle == .closing)
        #expect(sm.isValid)
        #expect(sm.isTearingDown)
        #expect(!sm.canOpenChannel)
        let secondClose = sm.beginClose(hasSession: true)
        #expect(secondClose == .alreadyClosing)
        let openDuringClose = sm.requestChannelOpenSlot(priority: .interactive)
        #expect(openDuringClose == .rejectInvalidated)

        let effects = sm.completeClose()
        #expect(sm.lifecycle == .closed)
        #expect(sm.isTerminal)
        #expect(!sm.isValid)
        #expect(effects.drainedChannelKeys.isEmpty)
        let closeAfterClosed = sm.beginClose(hasSession: false)
        #expect(closeAfterClosed == .alreadyClosed)
        let handshakeAfterClosed = sm.beginHandshake()
        #expect(handshakeAfterClosed == .rejectInvalidated)
    }

    @Test("invalidation from any phase drains channels, send owner, open slot, and waiters")
    func invalidationDrainsEverythingDeterministically() {
        var sm = SessionDriverStateMachine()
        #expect(sm.beginHandshake() == .proceed)
        #expect(sm.completeHandshake() == true)
        #expect(sm.completeAuthentication() == true)

        let ownerA = sm.allocateTransportSendOwner()
        let ownerB = sm.allocateTransportSendOwner()
        let eagain = sm.recordPacketResult(
            code: LIBSSH2_ERROR_EAGAIN,
            owner: ownerA,
            hasOutbound: true)
        #expect(eagain.disposition == .unchanged)
        #expect(eagain.drainUpdate == .set)
        #expect(sm.transportSendOwner == ownerA)

        guard case .wait(let sendWaiterID) = sm.requestTransportSendAdmission(owner: ownerB) else {
            Issue.record("expected second owner to wait for transport send admission")
            return
        }
        let registeredSendWaiter = sm.registerTransportSendAdmissionWaiter(id: sendWaiterID, owner: ownerB)
        #expect(registeredSendWaiter)

        guard case .acquired(let openID) = sm.requestChannelOpenSlot(priority: .normal) else {
            Issue.record("expected first channel open to acquire slot")
            return
        }
        sm.markChannelOpenInFlight(id: openID)
        guard case .wait(let openWaiterID) = sm.requestChannelOpenSlot(priority: .interactive) else {
            Issue.record("expected second channel open to wait")
            return
        }
        let registeredOpenWaiter = sm.registerChannelOpenWaiter(id: openWaiterID, priority: .interactive)
        #expect(registeredOpenWaiter)

        let oneShotID = sm.registerOneShotChannel()
        let ptyID = sm.registerPTYChannel(priority: .interactive)
        let streamID = sm.registerStreamLocalChannel(priority: .normal)
        let sftpID = sm.registerSFTPChannel(priority: .normal)
        #expect(oneShotID != nil && ptyID != nil && streamID != nil && sftpID != nil)

        var ptyWaiterID: UInt64 = 0
        if let ptyID {
            let ptyClose = sm.beginPTYClose(id: ptyID, hasSession: true)
            #expect(ptyClose == .cleanAndRemove)
            if case .waitForTeardown(let waiterID) = sm.beginPTYClose(id: ptyID, hasSession: true) {
                ptyWaiterID = waiterID
                let registeredPTYWaiter = sm.registerPTYTeardownWaiter(id: waiterID, ptyID: ptyID)
                #expect(registeredPTYWaiter)
            }
        }

        var sftpWaiterID: UInt64 = 0
        if let sftpID {
            let sftpStart = sm.beginSFTPUse(id: sftpID, hasSession: true)
            #expect(sftpStart == .acquired)
            if case .wait(let waiterID) = sm.requestSFTPIdle(id: sftpID) {
                sftpWaiterID = waiterID
                let registeredSFTPWaiter = sm.registerSFTPIdleWaiter(id: waiterID, sftpID: sftpID)
                #expect(registeredSFTPWaiter)
            }
        }

        let effects = sm.invalidate()
        #expect(sm.lifecycle == .invalidated)
        #expect(sm.isTerminal)
        #expect(sm.transportSendOwner == nil)
        #expect(!sm.channelOpenInProgress)
        #expect(sm.channels.isEmpty)
        #expect(sm.sftpUses.isEmpty)
        #expect(effects.transportSendAdmissionWaitersToWake == [sendWaiterID])
        #expect(effects.channelOpenWaitersToWake == [openWaiterID])
        #expect(effects.ptyTeardownWaitersToWake == [ptyWaiterID])
        #expect(effects.sftpIdleWaitersToWake == [sftpWaiterID])
        #expect(effects.drainedChannelKeys.count == 4)
        #expect(effects.drainedChannelKeys.map(\.kind) == [.oneShot, .pty, .streamLocal, .sftp])

        let releaseAfterInvalidation = sm.releaseChannelOpenSlot(id: openID)
        #expect(releaseAfterInvalidation == nil)
        let handshakeAfterInvalidation = sm.completeHandshake()
        #expect(!handshakeAfterInvalidation)
        let authAfterInvalidation = sm.completeAuthentication()
        #expect(!authAfterInvalidation)
        sm.endForwarding()
        #expect(sm.lifecycle == .invalidated)
    }

    @Test("transport send owner enforces mutual exclusion and EAGAIN read clearing")
    func transportSendOwnerMutualExclusion() {
        var sm = SessionDriverStateMachine()
        #expect(sm.beginHandshake() == .proceed)
        #expect(sm.completeHandshake() == true)
        #expect(sm.completeAuthentication() == true)

        let ownerA = sm.allocateTransportSendOwner()
        let ownerB = sm.allocateTransportSendOwner()

        let claim = sm.recordPacketResult(
            code: LIBSSH2_ERROR_EAGAIN,
            owner: ownerA,
            hasOutbound: true)
        #expect(claim.disposition == .unchanged)
        #expect(claim.drainUpdate == .set)
        #expect(sm.transportSendOwner == ownerA)

        let foreignEAGAIN = sm.recordPacketResult(
            code: LIBSSH2_ERROR_EAGAIN,
            owner: ownerB,
            hasOutbound: true)
        #expect(foreignEAGAIN.disposition == .unchanged)
        #expect(foreignEAGAIN.drainUpdate == .none)
        #expect(sm.transportSendOwner == ownerA)

        let foreignComplete = sm.recordPacketResult(
            code: 0,
            owner: ownerB,
            hasOutbound: false)
        #expect(foreignComplete.disposition == .unchanged)
        #expect(sm.transportSendOwner == ownerA)

        guard case .wait(let waiterID) = sm.requestTransportSendAdmission(owner: ownerB) else {
            Issue.record("expected ownerB to wait")
            return
        }
        let registered = sm.registerTransportSendAdmissionWaiter(id: waiterID, owner: ownerB)
        #expect(registered)

        let ownerReadClear = sm.recordPacketResult(
            code: LIBSSH2_ERROR_EAGAIN,
            owner: ownerA,
            hasOutbound: false,
            clearOnEAGAINWithoutOutbound: true)
        #expect(ownerReadClear.disposition == .clear)
        #expect(ownerReadClear.drainUpdate == .clear)
        #expect(ownerReadClear.admissionWaitersToWake == [waiterID])
        #expect(sm.transportSendOwner == nil)
        let ownerBAdmitted = sm.requestTransportSendAdmission(owner: ownerB)
        #expect(ownerBAdmitted == .admitted)

        _ = sm.recordPacketResult(
            code: LIBSSH2_ERROR_EAGAIN,
            owner: ownerB,
            hasOutbound: true)
        let ownerErrorOutbound = sm.recordPacketResult(
            code: LIBSSH2_ERROR_SOCKET_SEND,
            owner: ownerB,
            hasOutbound: true)
        #expect(ownerErrorOutbound.disposition == .invalidate)
        #expect(sm.transportSendOwner == ownerB)
    }

    @Test("channel open slot prioritizes interactive waiters and handles mid-open abandonment")
    func channelOpenSlotPriorityAndAbandonment() {
        var sm = SessionDriverStateMachine()
        #expect(sm.beginHandshake() == .proceed)
        #expect(sm.completeHandshake() == true)
        #expect(sm.completeAuthentication() == true)

        guard case .acquired(let open1) = sm.requestChannelOpenSlot(priority: .normal) else {
            Issue.record("expected initial slot acquisition")
            return
        }
        #expect(sm.activeChannelOpenPhase(id: open1) == .pending)
        let abandonBeforeInFlight = sm.abandonChannelOpen(id: open1)
        #expect(!abandonBeforeInFlight)
        sm.markChannelOpenInFlight(id: open1)
        #expect(sm.activeChannelOpenPhase(id: open1) == .inFlight)
        let abandonInFlight = sm.abandonChannelOpen(id: open1)
        #expect(abandonInFlight)
        #expect(sm.isChannelOpenAbandoned(id: open1))

        guard case .wait(let normalWaiter1) = sm.requestChannelOpenSlot(priority: .normal) else {
            Issue.record("expected normal waiter 1")
            return
        }
        #expect(sm.registerChannelOpenWaiter(id: normalWaiter1, priority: .normal) == true)

        guard case .wait(let interactiveWaiter1) = sm.requestChannelOpenSlot(priority: .interactive) else {
            Issue.record("expected interactive waiter 1")
            return
        }
        #expect(sm.registerChannelOpenWaiter(id: interactiveWaiter1, priority: .interactive) == true)

        guard case .wait(let normalWaiter2) = sm.requestChannelOpenSlot(priority: .normal) else {
            Issue.record("expected normal waiter 2")
            return
        }
        #expect(sm.registerChannelOpenWaiter(id: normalWaiter2, priority: .normal) == true)

        guard case .wait(let interactiveWaiter2) = sm.requestChannelOpenSlot(priority: .interactive) else {
            Issue.record("expected interactive waiter 2")
            return
        }
        #expect(sm.registerChannelOpenWaiter(id: interactiveWaiter2, priority: .interactive) == true)

        let removedInteractive1 = sm.removeChannelOpenWaiter(id: interactiveWaiter1)
        #expect(removedInteractive1)

        let firstWoken = sm.releaseChannelOpenSlot(id: open1)
        #expect(firstWoken == interactiveWaiter2)
        #expect(!sm.channelOpenInProgress)

        let fallbackWoken = sm.popNextChannelOpenWaiterIfIdle()
        #expect(fallbackWoken == normalWaiter1)

        let lastWoken = sm.popNextChannelOpenWaiterIfIdle()
        #expect(lastWoken == normalWaiter2)
        #expect(sm.channelOpenWaiters.isEmpty)
    }

    @Test("PTY exit status and concurrent close converge cleanly")
    func ptyExitStatusAndCloseTransitions() {
        var sm = SessionDriverStateMachine()
        #expect(sm.beginHandshake() == .proceed)
        #expect(sm.completeHandshake() == true)
        #expect(sm.completeAuthentication() == true)

        guard let ptyID = sm.registerPTYChannel(priority: .interactive) else {
            Issue.record("expected PTY registration")
            return
        }
        #expect(sm.ptyAcceptsIO(id: ptyID))
        let exitBeforeEOF = sm.beginPTYExitStatusClose(id: ptyID)
        #expect(exitBeforeEOF == .rejectChannelFailed)

        sm.markPTYReachedEOF(id: ptyID)
        #expect(sm.ptyAcceptsIO(id: ptyID))
        let exitAfterEOF = sm.beginPTYExitStatusClose(id: ptyID)
        #expect(exitAfterEOF == .proceed)
        #expect(!sm.ptyAcceptsIO(id: ptyID))
        #expect(sm.ptyIsTeardownInProgress(id: ptyID))

        guard case .waitForTeardown(let waiter1) = sm.beginPTYClose(id: ptyID, hasSession: true) else {
            Issue.record("expected closePTY to wait while exitStatus holds teardown")
            return
        }
        let reg1 = sm.registerPTYTeardownWaiter(id: waiter1, ptyID: ptyID)
        #expect(reg1)

        let wokenOnAbort = sm.abortPTYExitStatusClose(id: ptyID)
        #expect(wokenOnAbort == [waiter1])
        #expect(sm.ptyAcceptsIO(id: ptyID))
        #expect(!sm.ptyIsTeardownInProgress(id: ptyID))

        let retryExit = sm.beginPTYExitStatusClose(id: ptyID)
        #expect(retryExit == .proceed)
        guard case .waitForTeardown(let waiter2) = sm.beginPTYClose(id: ptyID, hasSession: true) else {
            Issue.record("expected closePTY to wait on second exitStatus")
            return
        }
        let reg2 = sm.registerPTYTeardownWaiter(id: waiter2, ptyID: ptyID)
        #expect(reg2)

        let wokenOnComplete = sm.completePTYExitStatusClose(id: ptyID)
        #expect(wokenOnComplete == [waiter2])
        #expect(!sm.ptyAcceptsIO(id: ptyID))
        #expect(!sm.ptyIsTeardownInProgress(id: ptyID))

        let closeAfterExit = sm.beginPTYClose(id: ptyID, hasSession: true)
        #expect(closeAfterExit == .freeAndRemove)
        let finishWoken = sm.finishPTYClose(id: ptyID)
        #expect(finishWoken.isEmpty)
        let closeMissing = sm.beginPTYClose(id: ptyID, hasSession: true)
        #expect(closeMissing == .missing)
    }

    @Test("seeded randomized interleavings preserve all safety and liveness invariants")
    func seededRandomizedInterleavings() {
        var totalSteps = 0
        var totalOpens = 0
        var totalAbandoned = 0
        var totalChannels = 0
        var totalSendOwners = 0
        var totalWaitersWoken = 0

        for seed in UInt64(1)...UInt64(500) {
            let summary = runSeededInterleaving(seed: seed, steps: 140)
            totalSteps += summary.stepsExecuted
            totalOpens += summary.opensAcquired
            totalAbandoned += summary.opensCancelledInFlight
            totalChannels += summary.channelsRegistered
            totalSendOwners += summary.sendOwnershipAcquisitions
            totalWaitersWoken += summary.waitersWoken
            #expect(summary.finalLifecycle == .closed || summary.finalLifecycle == .invalidated)
        }

        #expect(totalSteps == 500 * 140)
        #expect(totalOpens > 1_000)
        #expect(totalAbandoned > 200)
        #expect(totalChannels > 500)
        #expect(totalSendOwners > 1_000)
        #expect(totalWaitersWoken > 500)
    }

    @Test("seeded interleaving execution is strictly deterministic")
    func seededInterleavingIsDeterministic() {
        for seed in [UInt64(7), UInt64(42), UInt64(1337), UInt64(999_999)] {
            let first = runSeededInterleaving(seed: seed, steps: 160)
            let second = runSeededInterleaving(seed: seed, steps: 160)
            #expect(first == second)
        }
    }

    private func runSeededInterleaving(seed: UInt64, steps: Int) -> InterleavingRunSummary {
        var rng = SplitMix64(seed: seed)
        var sm = SessionDriverStateMachine()

        var hasSession = false
        var owners: [UInt64] = []
        var parkedSendWaiters: [UInt64: UInt64] = [:]
        var parkedOpenWaiters: [UInt64: SessionDriver.OperationPriority] = [:]
        var resumedOpenWaiterCount = 0
        var activeOpenID: UInt64?
        var activeOpenOwner: UInt64?
        var activePTYIDs: [UInt64] = []
        var activeStreamIDs: [UInt64] = []
        var activeOneShotIDs: [UInt64] = []
        var activeSFTPIDs: [UInt64] = []
        var parkedPTYWaiters: Set<UInt64> = []
        var parkedSFTPWaiters: Set<UInt64> = []
        var activeSFTPUses: [UInt64] = []

        var opensAcquired = 0
        var opensCancelledInFlight = 0
        var channelsRegistered = 0
        var sendOwnershipAcquisitions = 0
        var waitersWoken = 0

        func assertModelMatchesStateMachine() {
            sm.assertInvariants()
            #expect(parkedSendWaiters.count == sm.transportSendAdmissionWaiters.count)
            #expect(parkedOpenWaiters.count == sm.channelOpenWaiters.count)
            #expect(parkedPTYWaiters.count == sm.ptyTeardownWaiters.count)
            #expect(parkedSFTPWaiters.count == sm.sftpIdleWaiters.count)

            if let openID = activeOpenID {
                #expect(sm.channelOpenInProgress)
                #expect(sm.activeChannelOpen?.id == openID)
            } else {
                #expect(!sm.channelOpenInProgress)
                #expect(sm.activeChannelOpen == nil)
            }

            if sm.isTearingDown {
                #expect(sm.channelOpenWaiters.isEmpty)
                #expect(!sm.canOpenChannel)
            }

            if sm.isTerminal {
                #expect(sm.transportSendOwner == nil)
                #expect(!sm.channelOpenInProgress)
                #expect(sm.channels.isEmpty)
                #expect(sm.sftpUses.isEmpty)
                #expect(parkedSendWaiters.isEmpty)
                #expect(parkedOpenWaiters.isEmpty)
                #expect(parkedPTYWaiters.isEmpty)
                #expect(parkedSFTPWaiters.isEmpty)
            }
        }

        func applyWokenSendWaiters(_ ids: [UInt64]) {
            for id in ids {
                let removed = parkedSendWaiters.removeValue(forKey: id)
                #expect(removed != nil)
                waitersWoken += 1
            }
        }

        func applyWokenOpenWaiters(_ ids: [UInt64]) {
            for id in ids {
                let removed = parkedOpenWaiters.removeValue(forKey: id)
                #expect(removed != nil)
                waitersWoken += 1
                resumedOpenWaiterCount += 1
            }
        }

        func applyWokenPTYWaiters(_ ids: [UInt64]) {
            for id in ids {
                let removed = parkedPTYWaiters.remove(id)
                #expect(removed != nil)
                waitersWoken += 1
            }
        }

        func applyWokenSFTPWaiters(_ ids: [UInt64]) {
            for id in ids {
                let removed = parkedSFTPWaiters.remove(id)
                #expect(removed != nil)
                waitersWoken += 1
            }
        }

        func applyTeardown(_ effects: SessionDriverStateMachine.TeardownEffects) {
            applyWokenOpenWaiters(effects.channelOpenWaitersToWake)
            applyWokenPTYWaiters(effects.ptyTeardownWaitersToWake)
            applyWokenSFTPWaiters(effects.sftpIdleWaitersToWake)
            applyWokenSendWaiters(effects.transportSendAdmissionWaitersToWake)
            activeOpenID = nil
            activeOpenOwner = nil
            resumedOpenWaiterCount = 0
            activePTYIDs.removeAll()
            activeStreamIDs.removeAll()
            activeOneShotIDs.removeAll()
            activeSFTPIDs.removeAll()
            activeSFTPUses.removeAll()
            hasSession = false
        }

        for _ in 0..<steps {
            if sm.lifecycle == .idle {
                if rng.nextBool(percentTrue: 96) {
                    let decision = sm.beginHandshake()
                    #expect(decision == .proceed)
                    hasSession = true
                } else {
                    applyTeardown(sm.invalidate())
                }
                assertModelMatchesStateMachine()
                continue
            }

            if sm.lifecycle == .handshaking {
                if rng.nextBool(percentTrue: 96) {
                    let completed = sm.completeHandshake()
                    #expect(completed)
                } else {
                    applyTeardown(sm.invalidate())
                }
                assertModelMatchesStateMachine()
                continue
            }

            if sm.lifecycle == .connected {
                let roll = rng.nextInt(upperBound: 25)
                if roll < 23 {
                    let authed = sm.completeAuthentication()
                    #expect(authed)
                } else if roll == 23 {
                    switch sm.beginClose(hasSession: hasSession) {
                    case .proceed(let woken):
                        applyWokenOpenWaiters(woken)
                    case .invalidateAndReturn(let effects):
                        applyTeardown(effects)
                    case .rejectForwarding, .alreadyClosing, .alreadyClosed:
                        break
                    }
                } else {
                    applyTeardown(sm.invalidate())
                }
                assertModelMatchesStateMachine()
                continue
            }

            let action = rng.nextInt(upperBound: 28)
            switch action {
            case 0, 1, 2, 3:
                let priority: SessionDriver.OperationPriority = rng.nextBool() ? .interactive : .normal
                let wasTearingDown = sm.isTearingDown
                switch sm.requestChannelOpenSlot(priority: priority) {
                case .rejectInvalidated:
                    #expect(!sm.canOpenChannel)
                case .acquired(let openID):
                    #expect(!wasTearingDown)
                    #expect(activeOpenID == nil)
                    activeOpenID = openID
                    activeOpenOwner = sm.allocateTransportSendOwner()
                    opensAcquired += 1
                    if resumedOpenWaiterCount > 0 {
                        resumedOpenWaiterCount -= 1
                    }
                case .wait(let waiterID):
                    #expect(activeOpenID != nil)
                    if rng.nextBool(percentTrue: 85) {
                        if sm.registerChannelOpenWaiter(id: waiterID, priority: priority) {
                            parkedOpenWaiters[waiterID] = priority
                        }
                    }
                }

            case 4, 5, 6, 7:
                if let openID = activeOpenID {
                    let phase = sm.activeChannelOpenPhase(id: openID)
                    if phase == .pending {
                        if rng.nextBool(percentTrue: 80) {
                            sm.markChannelOpenInFlight(id: openID)
                            if let openOwner = activeOpenOwner, sm.transportSendOwner == nil {
                                let effects = sm.recordPacketResult(
                                    code: LIBSSH2_ERROR_EAGAIN,
                                    owner: openOwner,
                                    hasOutbound: true)
                                applyWokenSendWaiters(effects.admissionWaitersToWake)
                                if sm.transportSendOwner == openOwner {
                                    sendOwnershipAcquisitions += 1
                                }
                            }
                        } else {
                            if let openOwner = activeOpenOwner, sm.transportSendOwner == openOwner {
                                applyWokenSendWaiters(sm.clearTransportSendOwner())
                            }
                            let next = sm.releaseChannelOpenSlot(id: openID)
                            activeOpenID = nil
                            activeOpenOwner = nil
                            if let next {
                                applyWokenOpenWaiters([next])
                            }
                        }
                    } else if phase == .inFlight {
                        if rng.nextBool(percentTrue: 30) {
                            let abandoned = sm.abandonChannelOpen(id: openID)
                            #expect(abandoned)
                            opensCancelledInFlight += 1
                        } else {
                            if let openOwner = activeOpenOwner, sm.transportSendOwner == openOwner {
                                let effects = sm.recordPacketResult(
                                    code: 0,
                                    owner: openOwner,
                                    hasOutbound: false)
                                applyWokenSendWaiters(effects.admissionWaitersToWake)
                            }
                            let next = sm.releaseChannelOpenSlot(id: openID)
                            activeOpenID = nil
                            activeOpenOwner = nil
                            if let next {
                                applyWokenOpenWaiters([next])
                            }
                            if sm.canOpenChannel {
                                let kindRoll = rng.nextInt(upperBound: 4)
                                let priority: SessionDriver.OperationPriority = rng.nextBool() ? .interactive : .normal
                                switch kindRoll {
                                case 0:
                                    if let id = sm.registerOneShotChannel() {
                                        activeOneShotIDs.append(id)
                                        channelsRegistered += 1
                                    }
                                case 1:
                                    if let id = sm.registerPTYChannel(priority: priority) {
                                        activePTYIDs.append(id)
                                        channelsRegistered += 1
                                    }
                                case 2:
                                    if let id = sm.registerStreamLocalChannel(priority: priority) {
                                        activeStreamIDs.append(id)
                                        channelsRegistered += 1
                                    }
                                default:
                                    if let id = sm.registerSFTPChannel(priority: priority) {
                                        activeSFTPIDs.append(id)
                                        channelsRegistered += 1
                                    }
                                }
                            }
                        }
                    } else if phase == .abandoned {
                        if let openOwner = activeOpenOwner, sm.transportSendOwner == openOwner {
                            if rng.nextBool(percentTrue: 90) {
                                let effects = sm.recordPacketResult(
                                    code: 0,
                                    owner: openOwner,
                                    hasOutbound: false)
                                applyWokenSendWaiters(effects.admissionWaitersToWake)
                            } else {
                                applyTeardown(sm.invalidate())
                                assertModelMatchesStateMachine()
                                continue
                            }
                        }
                        let next = sm.releaseChannelOpenSlot(id: openID)
                        activeOpenID = nil
                        activeOpenOwner = nil
                        if let next {
                            applyWokenOpenWaiters([next])
                        }
                    }
                }

            case 8:
                if !parkedOpenWaiters.isEmpty {
                    let keys = parkedOpenWaiters.keys.sorted()
                    let victim = keys[rng.nextInt(upperBound: keys.count)]
                    let removed = sm.removeChannelOpenWaiter(id: victim)
                    #expect(removed)
                    parkedOpenWaiters.removeValue(forKey: victim)
                    waitersWoken += 1
                } else if resumedOpenWaiterCount > 0, activeOpenID == nil {
                    resumedOpenWaiterCount -= 1
                    if let next = sm.popNextChannelOpenWaiterIfIdle() {
                        applyWokenOpenWaiters([next])
                    }
                }

            case 9, 10, 11, 12:
                let owner: UInt64
                if owners.count < 6 || rng.nextBool(percentTrue: 30) {
                    owner = sm.allocateTransportSendOwner()
                    owners.append(owner)
                } else {
                    owner = owners[rng.nextInt(upperBound: owners.count)]
                }

                switch sm.requestTransportSendAdmission(owner: owner) {
                case .rejectInvalidated:
                    #expect(!sm.isValid)
                case .wait(let waiterID):
                    if rng.nextBool(percentTrue: 80) {
                        if sm.registerTransportSendAdmissionWaiter(id: waiterID, owner: owner) {
                            parkedSendWaiters[waiterID] = owner
                        }
                    }
                case .admitted:
                    let outcome = rng.nextInt(upperBound: 10)
                    switch outcome {
                    case 0, 1, 2, 3:
                        let wasNil = sm.transportSendOwner == nil
                        let effects = sm.recordPacketResult(
                            code: LIBSSH2_ERROR_EAGAIN,
                            owner: owner,
                            hasOutbound: true)
                        applyWokenSendWaiters(effects.admissionWaitersToWake)
                        if wasNil, sm.transportSendOwner == owner {
                            sendOwnershipAcquisitions += 1
                        }
                    case 4, 5:
                        let effects = sm.recordPacketResult(
                            code: LIBSSH2_ERROR_EAGAIN,
                            owner: owner,
                            hasOutbound: false,
                            clearOnEAGAINWithoutOutbound: rng.nextBool())
                        applyWokenSendWaiters(effects.admissionWaitersToWake)
                    case 6, 7, 8:
                        let effects = sm.recordPacketResult(
                            code: 0,
                            owner: owner,
                            hasOutbound: rng.nextBool())
                        applyWokenSendWaiters(effects.admissionWaitersToWake)
                    default:
                        let hasOutbound = rng.nextBool(percentTrue: 25)
                        let effects = sm.recordPacketResult(
                            code: LIBSSH2_ERROR_SOCKET_SEND,
                            owner: owner,
                            hasOutbound: hasOutbound)
                        applyWokenSendWaiters(effects.admissionWaitersToWake)
                        if effects.disposition == .invalidate {
                            applyTeardown(sm.invalidate())
                        }
                    }
                }

            case 13, 14:
                if !parkedSendWaiters.isEmpty, rng.nextBool(percentTrue: 40) {
                    let keys = parkedSendWaiters.keys.sorted()
                    let victim = keys[rng.nextInt(upperBound: keys.count)]
                    let removed = sm.removeTransportSendAdmissionWaiter(id: victim)
                    #expect(removed)
                    parkedSendWaiters.removeValue(forKey: victim)
                    waitersWoken += 1
                } else if let currentOwner = sm.transportSendOwner {
                    let effects = sm.recordPacketResult(
                        code: 0,
                        owner: currentOwner,
                        hasOutbound: false)
                    #expect(effects.disposition == .clear)
                    applyWokenSendWaiters(effects.admissionWaitersToWake)
                }

            case 15, 16:
                if !activePTYIDs.isEmpty {
                    let id = activePTYIDs[rng.nextInt(upperBound: activePTYIDs.count)]
                    let sub = rng.nextInt(upperBound: 5)
                    switch sub {
                    case 0:
                        sm.markPTYReachedEOF(id: id)
                    case 1:
                        _ = sm.beginPTYExitStatusClose(id: id)
                    case 2:
                        if rng.nextBool() {
                            applyWokenPTYWaiters(sm.completePTYExitStatusClose(id: id))
                        } else {
                            applyWokenPTYWaiters(sm.abortPTYExitStatusClose(id: id))
                        }
                    case 3:
                        switch sm.beginPTYClose(id: id, hasSession: hasSession) {
                        case .missing:
                            activePTYIDs.removeAll { $0 == id }
                        case .removeImmediately(let woken):
                            activePTYIDs.removeAll { $0 == id }
                            applyWokenPTYWaiters(woken)
                        case .waitForTeardown(let waiterID):
                            if sm.registerPTYTeardownWaiter(id: waiterID, ptyID: id) {
                                parkedPTYWaiters.insert(waiterID)
                            }
                        case .cleanAndRemove, .freeAndRemove:
                            break
                        }
                    default:
                        if sm.ptyIsTeardownInProgress(id: id) {
                            let phase = sm.channelPhase(for: .init(kind: .pty, id: id))
                            if phase == .closingForExitStatus {
                                applyWokenPTYWaiters(sm.completePTYExitStatusClose(id: id))
                            } else {
                                applyWokenPTYWaiters(sm.finishPTYClose(id: id))
                                activePTYIDs.removeAll { $0 == id }
                            }
                        }
                    }
                }

            case 17:
                if !parkedPTYWaiters.isEmpty {
                    let sorted = parkedPTYWaiters.sorted()
                    let victim = sorted[rng.nextInt(upperBound: sorted.count)]
                    let removed = sm.removePTYTeardownWaiter(id: victim)
                    #expect(removed)
                    parkedPTYWaiters.remove(victim)
                    waitersWoken += 1
                }

            case 18, 19:
                if !activeStreamIDs.isEmpty {
                    let id = activeStreamIDs[rng.nextInt(upperBound: activeStreamIDs.count)]
                    switch sm.beginStreamLocalClose(id: id, hasSession: hasSession) {
                    case .missing, .removeImmediately:
                        activeStreamIDs.removeAll { $0 == id }
                    case .alreadyClosing:
                        sm.finishStreamLocalClose(id: id)
                        activeStreamIDs.removeAll { $0 == id }
                    case .cleanAndRemove:
                        if rng.nextBool(percentTrue: 60) {
                            sm.finishStreamLocalClose(id: id)
                            activeStreamIDs.removeAll { $0 == id }
                        }
                    }
                }

            case 20:
                if !activeOneShotIDs.isEmpty {
                    let idx = rng.nextInt(upperBound: activeOneShotIDs.count)
                    let id = activeOneShotIDs.remove(at: idx)
                    sm.removeOneShotChannel(id: id)
                }

            case 21, 22:
                if !activeSFTPIDs.isEmpty {
                    let id = activeSFTPIDs[rng.nextInt(upperBound: activeSFTPIDs.count)]
                    let sub = rng.nextInt(upperBound: 4)
                    switch sub {
                    case 0:
                        switch sm.requestSFTPIdle(id: id) {
                        case .idle:
                            if sm.beginSFTPUse(id: id, hasSession: hasSession) == .acquired {
                                activeSFTPUses.append(id)
                            }
                        case .wait(let waiterID):
                            if sm.registerSFTPIdleWaiter(id: waiterID, sftpID: id) {
                                parkedSFTPWaiters.insert(waiterID)
                            }
                        case .rejectInvalidated:
                            #expect(!sm.isValid)
                        }
                    case 1:
                        if let idx = activeSFTPUses.firstIndex(of: id) {
                            activeSFTPUses.remove(at: idx)
                            applyWokenSFTPWaiters(sm.endSFTPUse(id: id))
                        }
                    case 2:
                        if sm.removeSFTPChannel(id: id) {
                            activeSFTPIDs.removeAll { $0 == id }
                        }
                    default:
                        if !parkedSFTPWaiters.isEmpty {
                            let sorted = parkedSFTPWaiters.sorted()
                            let victim = sorted[rng.nextInt(upperBound: sorted.count)]
                            let removed = sm.removeSFTPIdleWaiter(id: victim)
                            #expect(removed)
                            parkedSFTPWaiters.remove(victim)
                            waitersWoken += 1
                        }
                    }
                } else if !activeSFTPUses.isEmpty {
                    let id = activeSFTPUses.removeFirst()
                    applyWokenSFTPWaiters(sm.endSFTPUse(id: id))
                }

            case 23:
                if sm.lifecycle == .authenticated, activeOpenID == nil {
                    if let woken = sm.beginForwarding() {
                        applyWokenOpenWaiters(woken)
                    }
                } else if sm.lifecycle == .forwarding {
                    sm.endForwarding()
                }

            case 24, 25:
                if sm.lifecycle == .closing {
                    if let currentOwner = sm.transportSendOwner {
                        let effects = sm.recordPacketResult(
                            code: 0,
                            owner: currentOwner,
                            hasOutbound: false)
                        applyWokenSendWaiters(effects.admissionWaitersToWake)
                    } else {
                        applyTeardown(sm.completeClose())
                    }
                } else if rng.nextBool(percentTrue: 8) {
                    switch sm.beginClose(hasSession: hasSession) {
                    case .proceed(let woken):
                        applyWokenOpenWaiters(woken)
                    case .invalidateAndReturn(let effects):
                        applyTeardown(effects)
                    case .rejectForwarding, .alreadyClosing, .alreadyClosed:
                        break
                    }
                }

            case 26:
                if rng.nextBool(percentTrue: 5) {
                    applyTeardown(sm.invalidate())
                }

            default:
                if sm.isTerminal {
                    let hs = sm.beginHandshake()
                    #expect(hs == .rejectInvalidated)
                    let open = sm.requestChannelOpenSlot(priority: .interactive)
                    #expect(open == .rejectInvalidated)
                    let oneShot = sm.registerOneShotChannel()
                    #expect(oneShot == nil)
                    let pty = sm.registerPTYChannel(priority: .interactive)
                    #expect(pty == nil)
                    let stream = sm.registerStreamLocalChannel(priority: .normal)
                    #expect(stream == nil)
                    let sftp = sm.registerSFTPChannel(priority: .normal)
                    #expect(sftp == nil)
                }
            }

            assertModelMatchesStateMachine()
        }

        if sm.lifecycle == .forwarding {
            sm.endForwarding()
        }
        if !sm.isTerminal {
            if rng.nextBool() {
                if sm.transportSendOwner != nil {
                    applyWokenSendWaiters(sm.clearTransportSendOwner())
                }
                switch sm.beginClose(hasSession: hasSession) {
                case .proceed(let woken):
                    applyWokenOpenWaiters(woken)
                    applyTeardown(sm.completeClose())
                case .alreadyClosing:
                    applyTeardown(sm.completeClose())
                case .invalidateAndReturn(let effects):
                    applyTeardown(effects)
                case .rejectForwarding, .alreadyClosed:
                    applyTeardown(sm.invalidate())
                }
            } else {
                applyTeardown(sm.invalidate())
            }
        }

        assertModelMatchesStateMachine()
        #expect(sm.isTerminal)
        #expect(parkedSendWaiters.isEmpty)
        #expect(parkedOpenWaiters.isEmpty)
        #expect(parkedPTYWaiters.isEmpty)
        #expect(parkedSFTPWaiters.isEmpty)

        return InterleavingRunSummary(
            stepsExecuted: steps,
            finalLifecycle: sm.lifecycle,
            opensAcquired: opensAcquired,
            opensCancelledInFlight: opensCancelledInFlight,
            channelsRegistered: channelsRegistered,
            sendOwnershipAcquisitions: sendOwnershipAcquisitions,
            waitersWoken: waitersWoken)
    }
}
