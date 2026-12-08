import CoreGraphics
import Foundation
import Synchronization
import Testing

import HeelerCore
import HeelerChatCore
import HeelerTransport
import HeelerDomain
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport
import HeelerTransportTestSupport
import HeelerDomainTestSupport

/// The last frame an Agent detail showed, kept on screen while a foreground
/// return after a possible suspension rebuilds the terminal pipeline (#446):
/// when it shows, what takes it away, and that it never stands in for a
/// terminal that failed or took too long.
@MainActor
@Suite("Agent attach last frame", .timeLimit(.minutes(1)))
struct AgentAttachLastFrameTests {
    /// A value a closure the store holds reads, and the test changes.
    final class Box<Value: Sendable>: Sendable {
        private let state: Mutex<Value>
        init(_ value: Value) { state = Mutex(value) }
        var value: Value {
            get { state.withLock { $0 } }
            set { state.withLock { $0 = newValue } }
        }
    }

    /// The store's wait before a kept frame gives way: it records what it
    /// was asked to wait for and returns only once the test lets it.
    final class Deadline: Sendable {
        private let state = Mutex<(asked: [Duration], passed: Bool, waiters: [CheckedContinuation<Void, Never>])>(
            ([], false, []))

        var asked: [Duration] { state.withLock { $0.asked } }

        func sleep(_ duration: Duration) async throws {
            await withCheckedContinuation { continuation in
                let passed = state.withLock { state in
                    state.asked.append(duration)
                    if !state.passed { state.waiters.append(continuation) }
                    return state.passed
                }
                if passed { continuation.resume() }
            }
            try Task.checkCancellation()
        }

        func pass() {
            let waiters = state.withLock { state in
                state.passed = true
                defer { state.waiters = [] }
                return state.waiters
            }
            for waiter in waiters { waiter.resume() }
        }
    }

    /// The clock the limit is read against, moved by the test.
    final class Now: Sendable {
        private let state = Mutex<ContinuousClock.Instant>(ContinuousClock.now)

        func callAsFunction() -> ContinuousClock.Instant { state.withLock { $0 } }

        func advance(_ duration: Duration) {
            state.withLock { $0 = $0.advanced(by: duration) }
        }
    }

    private func makeStore(
        transport: ScriptedTransport,
        deadline: Deadline = Deadline(),
        now: Now = Now(),
        generation: Box<UInt64> = Box(1),
        isOnStage: @escaping () -> Bool = { true }
    ) -> AgentAttachStore {
        AgentAttachStore(
            target: "w1:p1",
            paneTitle: "pane",
            transportGeneration: 1,
            isOnStage: isOnStage,
            runTerminal: { request, handler in
                // As a real runner does: the Transport it attaches over is
                // the one the store already knows, which ends a recovery.
                await handler.transportDidBecomeReady(generation.value)
                let session = try await transport.attachTerminal(request)
                try await handler.runEndingSession(session)
            },
            closePane: {},
            sleep: { try await deadline.sleep($0) },
            now: { now() })
    }

    private func frame() throws -> TerminalLastFrame {
        let context = try #require(
            CGContext(
                data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        return TerminalLastFrame(image: try #require(context.makeImage()), scale: 2)
    }

    private func waitUntil(
        _ comment: Comment, sourceLocation: SourceLocation = #_sourceLocation,
        condition: () async -> Bool
    ) async throws {
        var budget = PollBudget(.seconds(10))
        while budget.hasTimeLeft {
            if await condition() { return }
            try await budget.nextPoll()
        }
        #expect(await condition(), comment, sourceLocation: sourceLocation)
    }

    private func goLive(_ store: AgentAttachStore, _ transport: ScriptedTransport) async throws {
        store.viewDidResize(cols: 80, rows: 24)
        try await waitUntil("the attach opens") { await transport.hasLiveAttachSession }
        #expect(await transport.emitAttachOutput(Data("prompt$ ".utf8)))
        try await waitUntil("the terminal goes live") { store.terminalStatus == .live }
    }

    /// Waits for the recovery to publish its new pipeline, gives it a size,
    /// and waits for its attach to open, without letting it paint.
    private func replacementOpens(
        _ store: AgentAttachStore, _ transport: ScriptedTransport, after predecessor: TerminalSurfaceID
    ) async throws {
        try await waitUntil("the replacement pipeline") { store.terminalID != predecessor }
        store.viewDidResize(cols: 80, rows: 24)
        try await waitUntil("the replacement attach opens") {
            await transport.attachRequests.count == 2
        }
        try await waitUntil("the replacement session opens") { await transport.hasLiveAttachSession }
    }

    @Test func aReturnAfterAPossibleSuspensionShowsTheLastFrameUntilTheNewTerminalPaints() async throws {
        let transport = ScriptedTransport()
        let store = makeStore(transport: transport)
        try await goLive(store, transport)
        let last = try frame()
        let predecessor = store.terminalID

        store.keepLastFrame(last)
        store.didBecomeActive(activation: 1, afterPossibleSuspension: true)

        // On the same turn as the return: no frame of blank surface between.
        #expect(store.lastFrame?.image === last.image)
        #expect(store.terminalStatus != .live)

        try await replacementOpens(store, transport, after: predecessor)
        #expect(store.lastFrame?.image === last.image)
        #expect(await transport.emitAttachOutput(Data("prompt$ ".utf8)))
        try await waitUntil("the replacement goes live") { store.terminalStatus == .live }

        // Live is not drawn: the picture stays until the new surface shows text.
        #expect(store.lastFrame?.image === last.image)
        store.viewportTextDidChange("prompt$ ")
        #expect(store.lastFrame == nil)
        await store.leave().value
    }

    @Test func aFirstChunkThatDrawsNothingKeepsTheFrame() async throws {
        let transport = ScriptedTransport()
        let store = makeStore(transport: transport)
        try await goLive(store, transport)
        let predecessor = store.terminalID
        let last = try frame()
        store.keepLastFrame(last)
        store.didBecomeActive(activation: 1, afterPossibleSuspension: true)
        try await replacementOpens(store, transport, after: predecessor)

        // A quiet TUI's first bytes can set modes and hide the cursor before
        // its repaint arrives; the surface still shows nothing.
        #expect(await transport.emitAttachOutput(Data("\u{1B}[?25l\u{1B}[?1049h".utf8)))
        try await waitUntil("the replacement goes live") { store.terminalStatus == .live }
        store.viewportTextDidChange("   \n  ")

        #expect(store.lastFrame?.image === last.image)
        await store.leave().value
    }

    @Test func aTerminalThatTakesTooLongToPaintGetsTheConnectingStateBack() async throws {
        let transport = ScriptedTransport()
        let deadline = Deadline()
        let store = makeStore(transport: transport, deadline: deadline)
        try await goLive(store, transport)
        let predecessor = store.terminalID
        store.keepLastFrame(try frame())
        store.didBecomeActive(activation: 1, afterPossibleSuspension: true)
        try await replacementOpens(store, transport, after: predecessor)
        #expect(store.lastFrame != nil)
        #expect(deadline.asked == [TerminalLastFrameKeeper.limit])

        deadline.pass()

        try await waitUntil("the frame gives way") { store.lastFrame == nil }
        #expect(store.terminalStatus == .connecting)
        await store.leave().value
    }

    @Test func aShortBounceThrowsTheKeptFrameAway() async throws {
        let transport = ScriptedTransport()
        let store = makeStore(transport: transport)
        try await goLive(store, transport)
        store.keepLastFrame(try frame())

        // Back inside the grace period: the terminal stayed, so the picture
        // has nothing to stand in for, and a later absence takes its own.
        store.didBecomeActive(activation: 1)
        store.didBecomeActive(activation: 2, afterPossibleSuspension: true)

        #expect(store.lastFrame == nil)
        await store.leave().value
    }

    @Test func aTerminalThatEndedBeforeTheSceneLeftKeepsNoEarlierFrame() async throws {
        let transport = ScriptedTransport()
        let store = makeStore(transport: transport)
        try await goLive(store, transport)
        store.keepLastFrame(try frame())
        store.didBecomeActive(activation: 1)
        store.keepLastFrame(try frame())
        await transport.endAttachFromRemote()
        try await waitUntil("the session ends") {
            if case .ended = store.terminalStatus { return true }
            return false
        }

        // The scene leaves again: the offer is refused, and the picture from
        // the live terminal before it must not come back as if it still were.
        store.keepLastFrame(try frame())
        store.didBecomeActive(activation: 2, afterPossibleSuspension: true)

        #expect(store.lastFrame == nil)
        await store.leave().value
    }

    @Test func aReplacementThatFailsShowsItsFailureAtOnce() async throws {
        let transport = ScriptedTransport()
        let deadline = Deadline()
        let store = makeStore(transport: transport, deadline: deadline)
        try await goLive(store, transport)
        let predecessor = store.terminalID
        store.keepLastFrame(try frame())
        store.didBecomeActive(activation: 1, afterPossibleSuspension: true)
        try await replacementOpens(store, transport, after: predecessor)

        await transport.endAttachFromRemote()

        // Before the deadline: a Host that did not come back is never shown
        // behind the picture of one that did.
        try await waitUntil("the replacement ends") {
            if case .ended = store.terminalStatus { return true }
            return false
        }
        #expect(store.lastFrame == nil)
        await store.leave().value
    }

    @Test func leavingTheScreenEndsTheFrame() async throws {
        let transport = ScriptedTransport()
        let store = makeStore(transport: transport)
        try await goLive(store, transport)
        store.keepLastFrame(try frame())
        store.didBecomeActive(activation: 1, afterPossibleSuspension: true)
        #expect(store.lastFrame != nil)

        await store.leaveForTerminalHandoff().value
        #expect(store.lastFrame == nil)

        // Coming back builds a terminal of its own; the picture belonged to
        // the recovery that left with the screen.
        store.rejoin()
        try await waitUntil("the rejoined terminal") { !store.hasLeft && store.terminalStatus != .stopped }
        #expect(store.lastFrame == nil)
        await store.leave().value
    }

    @Test func aReplacementThatPaintedIsNeverCoveredAgain() async throws {
        let transport = ScriptedTransport()
        let deadline = Deadline()
        let store = makeStore(transport: transport, deadline: deadline)
        try await goLive(store, transport)
        let predecessor = store.terminalID
        store.keepLastFrame(try frame())
        store.didBecomeActive(activation: 1, afterPossibleSuspension: true)
        try await replacementOpens(store, transport, after: predecessor)
        #expect(await transport.emitAttachOutput(Data("prompt$ ".utf8)))
        try await waitUntil("the replacement goes live") { store.terminalStatus == .live }
        store.viewportTextDidChange("prompt$ ")

        // Still inside the limit, the new terminal ends and is reattached:
        // what it already showed is newer than the picture, which must stay
        // gone while it connects again.
        await transport.endAttachFromRemote()
        try await waitUntil("the replacement ends") {
            if case .ended = store.terminalStatus { return true }
            return false
        }
        store.retryTerminal()
        try await waitUntil("the reattach connects") { store.terminalStatus == .connecting }
        #expect(store.lastFrame == nil)
        await store.leave().value
    }

    @Test func aSecondReturnShowsItsFrameWhileTheFirstReplacementStops() async throws {
        let transport = ScriptedTransport()
        let store = makeStore(transport: transport)
        try await goLive(store, transport)
        var predecessor = store.terminalID
        store.keepLastFrame(try frame())
        store.didBecomeActive(activation: 1, afterPossibleSuspension: true)
        try await replacementOpens(store, transport, after: predecessor)
        #expect(await transport.emitAttachOutput(Data("prompt$ ".utf8)))
        try await waitUntil("the first replacement goes live") { store.terminalStatus == .live }
        store.viewportTextDidChange("prompt$ ")

        predecessor = store.terminalID
        let second = try frame()
        store.keepLastFrame(second)
        store.didBecomeActive(activation: 2, afterPossibleSuspension: true)

        // The first replacement stopping is not the second one ending.
        try await waitUntil("the second replacement pipeline") { store.terminalID != predecessor }
        #expect(store.lastFrame?.image === second.image)
        await store.leave().value
    }

    @Test func aScreenThatLeftTheStageShowsNoFrame() async throws {
        let transport = ScriptedTransport()
        let onStage = Box(true)
        let store = makeStore(transport: transport, isOnStage: { onStage.value })
        try await goLive(store, transport)
        store.keepLastFrame(try frame())
        store.didBecomeActive(activation: 1, afterPossibleSuspension: true)
        #expect(store.lastFrame != nil)

        onStage.value = false

        #expect(store.lastFrame == nil)
        onStage.value = true
        await store.leaveForTerminalHandoff().value
    }

    @Test func aRecoveryThatMovesToANewerTransportKeepsItsFrame() async throws {
        let transport = ScriptedTransport()
        let generation = Box<UInt64>(1)
        let store = makeStore(transport: transport, generation: generation)
        try await goLive(store, transport)
        let predecessor = store.terminalID
        store.keepLastFrame(try frame())
        store.didBecomeActive(activation: 1, afterPossibleSuspension: true)
        try await replacementOpens(store, transport, after: predecessor)
        let firstReplacement = store.terminalID

        // The Host comes back on a new Transport while the recovery waits:
        // that replaces the recovery's pipeline, which is still the same
        // recovery, not an attach that ended.
        generation.value = 2
        store.transportGenerationDidChange(2)
        try await waitUntil("the newer pipeline") { store.terminalID != firstReplacement }
        try await waitUntil("the first replacement's attach is gone") {
            await !transport.hasLiveAttachSession
        }
        try await Task.sleep(for: .milliseconds(50))

        #expect(store.lastFrame != nil)
        await store.leave().value
    }

    @Test func aNewerTransportAfterThePaintBringsNoFrameBack() async throws {
        let transport = ScriptedTransport()
        let generation = Box<UInt64>(1)
        let store = makeStore(transport: transport, generation: generation)
        try await goLive(store, transport)
        let predecessor = store.terminalID
        store.keepLastFrame(try frame())
        store.didBecomeActive(activation: 1, afterPossibleSuspension: true)
        try await replacementOpens(store, transport, after: predecessor)
        #expect(await transport.emitAttachOutput(Data("prompt$ ".utf8)))
        try await waitUntil("the replacement goes live") { store.terminalStatus == .live }
        store.viewportTextDidChange("prompt$ ")
        let painted = store.terminalID

        // Inside the limit, the Host moves to a new Transport: its rebuild is
        // an ordinary one, and the picture from before the absence is older
        // than what the screen already showed.
        generation.value = 2
        store.transportGenerationDidChange(2)
        #expect(store.lastFrame == nil)
        try await waitUntil("the rebuilt pipeline") { store.terminalID != painted }
        #expect(store.lastFrame == nil)
        await store.leave().value
    }

    @Test func aStoreEvictedByTheTeardownHandsItsFrameToTheOneThatReplacesIt() async throws {
        // The grace period's teardown evicts the cached detail
        // (AgentTerminalCache.suspend), and the detail acquires a new store
        // on return: the picture has to cross over to it, once.
        let transport = ScriptedTransport()
        let evicted = makeStore(transport: transport)
        try await goLive(evicted, transport)
        let last = try frame()
        evicted.keepLastFrame(last)
        await evicted.leaveForTerminalHandoff().value

        let deadline = Deadline()
        let returning = makeStore(transport: transport, deadline: deadline)
        let handed = try #require(evicted.takeLastFrame())
        #expect(evicted.takeLastFrame() == nil)
        returning.showLastFrame(handed)

        #expect(returning.lastFrame?.image === last.image)
        try await waitUntil("the limit starts") { deadline.asked == [TerminalLastFrameKeeper.limit] }
        returning.viewDidResize(cols: 80, rows: 24)
        try await waitUntil("the new attach opens") { await transport.attachRequests.count == 2 }
        try await waitUntil("the new session opens") { await transport.hasLiveAttachSession }
        #expect(await transport.emitAttachOutput(Data("prompt$ ".utf8)))
        try await waitUntil("the new terminal goes live") { returning.terminalStatus == .live }
        #expect(returning.lastFrame?.image === last.image)
        returning.viewportTextDidChange("prompt$ ")
        #expect(returning.lastFrame == nil)
        await returning.leave().value
    }

    @Test func aTeardownAfterTheReturnHandsTheShownFrameOver() async throws {
        // A return can beat the grace period's teardown: the recovery takes
        // the picture first, and the teardown evicts the store after. The
        // picture still crosses to the store that replaces it, with what is
        // left of its limit.
        let transport = ScriptedTransport()
        let now = Now()
        let evicted = makeStore(transport: transport, now: now)
        try await goLive(evicted, transport)
        let last = try frame()
        evicted.keepLastFrame(last)
        evicted.didBecomeActive(activation: 1, afterPossibleSuspension: true)
        #expect(evicted.lastFrame?.image === last.image)
        now.advance(.seconds(2))
        await evicted.leaveForTerminalHandoff().value

        let deadline = Deadline()
        let returning = makeStore(transport: transport, deadline: deadline, now: now)
        let handed = try #require(evicted.takeLastFrame())
        #expect(evicted.takeLastFrame() == nil)
        returning.showLastFrame(handed)

        #expect(returning.lastFrame?.image === last.image)
        try await waitUntil("the rest of the limit") { deadline.asked == [.seconds(1)] }
        await returning.leave().value
    }

    @Test func aFrameWhoseLimitPassedBeforeTheHandoverIsNotShown() async throws {
        let transport = ScriptedTransport()
        let now = Now()
        let evicted = makeStore(transport: transport, now: now)
        try await goLive(evicted, transport)
        evicted.keepLastFrame(try frame())
        evicted.didBecomeActive(activation: 1, afterPossibleSuspension: true)
        now.advance(.seconds(4))
        await evicted.leaveForTerminalHandoff().value

        let returning = makeStore(transport: transport, now: now)
        if let handed = evicted.takeLastFrame() { returning.showLastFrame(handed) }

        #expect(returning.lastFrame == nil)
        await returning.leave().value
    }

    @Test func aTerminalThatAlreadyDrewTakesNoHandedFrame() async throws {
        let transport = ScriptedTransport()
        let store = makeStore(transport: transport)
        try await goLive(store, transport)
        store.viewportTextDidChange("prompt$ ")

        store.showLastFrame(try frame())

        #expect(store.lastFrame == nil)
        await store.leave().value
    }

    @Test func noInputReachesTheTerminalWhileTheFrameStandsInForIt() async throws {
        let transport = ScriptedTransport()
        let store = makeStore(transport: transport)
        try await goLive(store, transport)
        let predecessor = store.terminalID
        store.keepLastFrame(try frame())
        store.didBecomeActive(activation: 1, afterPossibleSuspension: true)
        try await replacementOpens(store, transport, after: predecessor)
        #expect(await transport.emitAttachOutput(Data("\u{1B}[?25l".utf8)))
        try await waitUntil("the replacement goes live") { store.terminalStatus == .live }
        #expect(store.lastFrame != nil)
        let before = await transport.attachInputs.filter { if case .resize = $0 { false } else { true } }

        // The new attach holds a writer, but the screen still shows the old
        // picture: nothing the user sends against it may reach the Agent.
        // (Typed keys are held by the surface itself; see the next test.)
        #expect(!store.sendEscapeKey())
        #expect(await !store.sendEscapeKeyAcknowledged())
        store.insertSnippet("ls", bracketedPaste: false)
        store.insertReference("@file")
        store.scroll(Data("\u{1B}[A".utf8), rows: 1)
        store.requestPaste("one\ntwo\nthree", bracketedPaste: false)
        #expect(store.pendingPaste == nil)
        try await Task.sleep(for: .milliseconds(50))
        let during = await transport.attachInputs.filter { if case .resize = $0 { false } else { true } }
        #expect(during == before)

        store.viewportTextDidChange("prompt$ ")
        store.insertSnippet("ls", bracketedPaste: false)
        try await waitUntil("a snippet reaches the drawn terminal") {
            await transport.attachInputs.contains(.keystrokes(Data("ls".utf8)))
        }
        await store.leave().value
    }

    @Test func theTerminalsOwnRepliesReachTheProgramWhileTheFrameStandsIn() async throws {
        let transport = ScriptedTransport()
        let store = makeStore(transport: transport)
        try await goLive(store, transport)
        let predecessor = store.terminalID
        store.keepLastFrame(try frame())
        store.didBecomeActive(activation: 1, afterPossibleSuspension: true)
        try await replacementOpens(store, transport, after: predecessor)
        // A TUI asks where the cursor is before it draws anything.
        #expect(await transport.emitAttachOutput(Data("\u{1B}[6n".utf8)))
        try await waitUntil("the replacement goes live") { store.terminalStatus == .live }
        #expect(store.lastFrame != nil)

        // The surface answers on the same path as keys; the answer must go.
        let reply = Data("\u{1B}[1;1R".utf8)
        store.send(reply)

        try await waitUntil("the reply reaches the program") {
            await transport.attachInputs.contains(.keystrokes(reply))
        }
        #expect(store.lastFrame != nil)
        await store.leave().value
    }

    @Test func theComposerHoldsItsMessageWhileTheFrameStandsIn() async {
        let transport = ScriptedTransport()
        let composer = AgentComposerStore(target: "w1:p1", initialStatus: .idle) { params in
            try await transport.promptAgent(params)
        }
        composer.replaceDraft(with: "continue")

        let presentation = UUID()
        composer.holdForStaleTerminal(presentation, true)

        #expect(!composer.canSend)
        // Stop is offered and run only when a message could leave.
        #expect(!composer.acceptsDelivery)
        #expect(await composer.send() == .ignored)
        #expect(composer.draft == "continue")
        #expect(await transport.agentPromptParams.isEmpty)

        composer.holdForStaleTerminal(presentation, false)
        #expect(composer.canSend)
    }

    @Test func aHeldComposerStillFollowsTheHost() {
        let composer = AgentComposerStore(target: "w1:p1", initialStatus: .idle) { _ in
            throw TransportError.cancelled
        }
        composer.replaceDraft(with: "continue")
        let presentation = UUID()

        // Ready, held, then the Host drops: letting go must not open Send on
        // a Host that is gone.
        composer.holdForStaleTerminal(presentation, true)
        composer.isConnectionAvailable = false
        composer.holdForStaleTerminal(presentation, false)

        #expect(!composer.canSend)
        composer.isConnectionAvailable = true
        #expect(composer.canSend)
    }

    @Test func eachPresentationLetsGoOfOnlyItsOwnHold() {
        let composer = AgentComposerStore(target: "w1:p1", initialStatus: .idle) { _ in
            throw TransportError.cancelled
        }
        composer.replaceDraft(with: "continue")
        let window = UUID()
        let other = UUID()

        // Two windows show the same Agent, each still on its picture; one
        // painting does not open Send in the other.
        composer.holdForStaleTerminal(window, true)
        composer.holdForStaleTerminal(other, true)
        composer.holdForStaleTerminal(other, false)

        #expect(!composer.canSend)
        composer.holdForStaleTerminal(window, false)
        #expect(composer.canSend)
    }

    @Test func theOldSurfacesTextDoesNotRetireTheFrame() async throws {
        let transport = ScriptedTransport()
        let store = makeStore(transport: transport)
        try await goLive(store, transport)
        let predecessor = store.terminalID
        let last = try frame()
        store.keepLastFrame(last)
        store.didBecomeActive(activation: 1, afterPossibleSuspension: true)
        try await replacementOpens(store, transport, after: predecessor)

        // The surface being replaced still holds the old screen, and can
        // report it once more on its way out: that is not the new terminal
        // drawing.
        store.viewportTextDidChange("ROW 00 old screen", from: predecessor)
        #expect(store.lastFrame?.image === last.image)

        store.viewportTextDidChange("prompt$ ", from: store.terminalID)
        #expect(store.lastFrame == nil)
        await store.leave().value
    }

    @Test func aHandedFrameGoesForGoodWhenTheFirstAttachFails() async throws {
        let transport = ScriptedTransport()
        let evicted = makeStore(transport: transport)
        try await goLive(evicted, transport)
        evicted.keepLastFrame(try frame())
        await evicted.leaveForTerminalHandoff().value

        let returning = makeStore(transport: transport)
        returning.showLastFrame(try #require(evicted.takeLastFrame()))
        returning.viewDidResize(cols: 80, rows: 24)
        try await waitUntil("the new session opens") { await transport.hasLiveAttachSession }

        await transport.endAttachFromRemote()
        try await waitUntil("the attach ends") {
            if case .ended = returning.terminalStatus { return true }
            return false
        }
        returning.retryTerminal()
        try await waitUntil("the reattach connects") { returning.terminalStatus == .connecting }
        #expect(returning.lastFrame == nil)
        await returning.leave().value
    }

    @Test func aNewerTransportBeforeTheReturnKeepsTheFrame() async throws {
        let transport = ScriptedTransport()
        let generation = Box<UInt64>(1)
        let store = makeStore(transport: transport, generation: generation)
        try await goLive(store, transport)
        let last = try frame()
        store.keepLastFrame(last)

        generation.value = 2
        store.transportGenerationDidChange(2)
        store.didBecomeActive(activation: 1, afterPossibleSuspension: true)

        #expect(store.lastFrame?.image === last.image)
        await store.leave().value
    }

    @Test func leavingTheDetailForAnotherScreenEndsTheFrame() async throws {
        let transport = ScriptedTransport()
        let store = makeStore(transport: transport)
        try await goLive(store, transport)
        store.keepLastFrame(try frame())
        store.didBecomeActive(activation: 1, afterPossibleSuspension: true)
        #expect(store.lastFrame != nil)

        // AgentTerminalCache keeps the store while the user looks at another
        // screen; back within the limit, the picture must not cover again.
        store.setTerminalViewed(false)
        store.setTerminalViewed(true)

        #expect(store.lastFrame == nil)
        await store.leave().value
    }

    @Test func aRedialInTheBackgroundCarriesTheFrameToTheNewPipeline() async throws {
        let transport = ScriptedTransport()
        let generation = Box<UInt64>(1)
        let store = makeStore(transport: transport, generation: generation)
        try await goLive(store, transport)
        let seen = store.terminalID
        let last = try frame()
        store.keepLastFrame(last)

        generation.value = 2
        store.transportGenerationDidChange(2)
        try await waitUntil("the redial pipeline") { store.terminalID != seen }
        store.didBecomeActive(activation: 1, afterPossibleSuspension: true)

        #expect(store.lastFrame?.image === last.image)
        await store.leave().value
    }

    @Test func aRedialBeforeTheTeardownStillHandsTheFrameOver() async throws {
        let transport = ScriptedTransport()
        let generation = Box<UInt64>(1)
        let store = makeStore(transport: transport, generation: generation)
        try await goLive(store, transport)
        let seen = store.terminalID
        let last = try frame()
        store.keepLastFrame(last)
        generation.value = 2
        store.transportGenerationDidChange(2)
        try await waitUntil("the redial pipeline") { store.terminalID != seen }

        await store.leaveForTerminalHandoff().value

        #expect(store.takeLastFrame()?.image === last.image)
    }

    @Test func aRedialPipelineThatDrewDropsTheKeptFrame() async throws {
        let transport = ScriptedTransport()
        let generation = Box<UInt64>(1)
        let store = makeStore(transport: transport, generation: generation)
        try await goLive(store, transport)
        let seen = store.terminalID
        store.keepLastFrame(try frame())
        generation.value = 2
        store.transportGenerationDidChange(2)
        try await waitUntil("the redial pipeline") { store.terminalID != seen }

        store.viewportTextDidChange("prompt$ newer", from: store.terminalID)
        await store.leaveForTerminalHandoff().value

        #expect(store.takeLastFrame() == nil)
    }

    @Test func aRedialPipelineThatEndedDropsTheKeptFrame() async throws {
        let transport = ScriptedTransport()
        let generation = Box<UInt64>(1)
        let store = makeStore(transport: transport, generation: generation)
        try await goLive(store, transport)
        let seen = store.terminalID
        store.keepLastFrame(try frame())
        generation.value = 2
        store.transportGenerationDidChange(2)
        try await waitUntil("the redial pipeline") { store.terminalID != seen }
        // The old pipeline stops detached; its session must be gone before the
        // redial attaches, or the fake refuses a second channel.
        try await waitUntil("the old session ends") { await !transport.hasLiveAttachSession }
        store.viewDidResize(cols: 80, rows: 24)
        try await waitUntil("the redial attach opens") { await transport.attachRequests.count == 2 }
        try await waitUntil("the redial session opens") { await transport.hasLiveAttachSession }

        await transport.endAttachFromRemote()
        try await waitUntil("the redial attach ends") {
            if case .ended = store.terminalStatus { return true }
            return false
        }
        await store.leaveForTerminalHandoff().value

        #expect(store.takeLastFrame() == nil)
    }
}
