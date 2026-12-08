import CoreGraphics
import Foundation
import Synchronization
import Testing

import HeelerCore
import HeelerTransport
import HeelerDomain
import HeelerCoreTestSupport
import HeelerTransportTestSupport
import HeelerDomainTestSupport

/// The last frame a Workspace shell showed, kept on screen while a
/// foreground return after a possible suspension rebuilds its terminal, as
/// an Agent detail's is (#446).
@MainActor
@Suite("Shell terminal last frame", .timeLimit(.minutes(1)))
struct ShellTerminalLastFrameTests {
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
        now: Now = Now()
    ) -> ShellTerminalStore {
        ShellTerminalStore(
            identity: ShellTerminalIdentity(
                paneID: "w1:p-shell",
                tabID: "w1:t-shell",
                terminalID: "term-shell"),
            transportGeneration: 1,
            isOnStage: { true },
            runTerminal: { request, handler in
                await handler.transportDidBecomeReady(1)
                let session = try await transport.attachTerminal(request)
                try await handler.runEndingSession(session)
            },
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

    private func goLive(_ store: ShellTerminalStore, _ transport: ScriptedTransport) async throws {
        store.viewDidResize(cols: 80, rows: 24)
        try await waitUntil("the attach opens") { await transport.hasLiveAttachSession }
        #expect(await transport.emitAttachOutput(Data("shell$ ".utf8)))
        try await waitUntil("the terminal goes live") { store.terminalStatus == .live }
        store.viewportTextDidChange("shell$ ")
    }

    /// Waits for the recovery to publish its new pipeline, gives it a size,
    /// and waits for its attach to open, without letting it paint.
    private func replacementOpens(
        _ store: ShellTerminalStore, _ transport: ScriptedTransport, after predecessor: TerminalSurfaceID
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

        try await replacementOpens(store, transport, after: predecessor)
        #expect(await transport.emitAttachOutput(Data("shell$ ".utf8)))
        try await waitUntil("the replacement goes live") { store.terminalStatus == .live }

        // Live is not drawn: the picture stays until the new surface shows text.
        #expect(store.lastFrame?.image === last.image)
        store.viewportTextDidChange("shell$ ", from: store.terminalID)
        #expect(store.lastFrame == nil)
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

    @Test func aTerminalThatIsNotLiveKeepsNoFrame() async throws {
        let transport = ScriptedTransport()
        let store = makeStore(transport: transport)
        try await goLive(store, transport)
        store.keepLastFrame(try frame())
        store.didBecomeActive(activation: 1)
        await transport.endAttachFromRemote()
        try await waitUntil("the session ends") {
            if case .ended = store.terminalStatus { return true }
            return false
        }

        // The scene leaves with the terminal ended: a picture of it, or the
        // one from when it was live, would say something no longer true.
        store.keepLastFrame(try frame())
        store.didBecomeActive(activation: 2, afterPossibleSuspension: true)

        #expect(store.lastFrame == nil)
        await store.leave().value
    }

    @Test func aReplacementThatFailsShowsItsFailureAndARetryShowsNoFrame() async throws {
        let transport = ScriptedTransport()
        let store = makeStore(transport: transport)
        try await goLive(store, transport)
        let predecessor = store.terminalID
        store.keepLastFrame(try frame())
        store.didBecomeActive(activation: 1, afterPossibleSuspension: true)
        try await replacementOpens(store, transport, after: predecessor)

        await transport.endAttachFromRemote()

        // Before the limit: a Host that did not come back is never shown
        // behind the picture of one that did, nor is the Reattach after it.
        try await waitUntil("the replacement ends") {
            if case .ended = store.terminalStatus { return true }
            return false
        }
        #expect(store.lastFrame == nil)
        store.retryTerminal()
        try await waitUntil("the reattach connects") { store.terminalStatus == .connecting }
        #expect(store.lastFrame == nil)
        await store.leave().value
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

        store.viewportTextDidChange("old screen", from: predecessor)
        #expect(store.lastFrame?.image === last.image)

        store.viewportTextDidChange("shell$ ", from: store.terminalID)
        #expect(store.lastFrame == nil)
        await store.leave().value
    }

    @Test func aStoreEvictedFromThePoolHandsItsFrameToTheOneThatReplacesIt() async throws {
        // The grace period's teardown empties the terminal pool
        // (TerminalConnectionPool.suspend, which leaves each store), and the
        // screen selects a new store on return: the picture crosses over, once.
        let transport = ScriptedTransport()
        let evicted = makeStore(transport: transport)
        try await goLive(evicted, transport)
        let last = try frame()
        evicted.keepLastFrame(last)
        await evicted.leave().value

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
        #expect(await transport.emitAttachOutput(Data("shell$ ".utf8)))
        try await waitUntil("the new terminal goes live") { returning.terminalStatus == .live }
        #expect(returning.lastFrame?.image === last.image)
        returning.viewportTextDidChange("shell$ ", from: returning.terminalID)
        #expect(returning.lastFrame == nil)
        await returning.leave().value
    }

    @Test func aTeardownAfterTheReturnHandsTheShownFrameOver() async throws {
        // A return can beat the grace period's teardown: the store shows its
        // picture first, and the teardown evicts it after. The picture still
        // crosses to the store that replaces it, with what is left of its
        // limit: the limit runs from when it first stood in.
        let transport = ScriptedTransport()
        let now = Now()
        let evicted = makeStore(transport: transport, now: now)
        try await goLive(evicted, transport)
        let last = try frame()
        evicted.keepLastFrame(last)
        evicted.didBecomeActive(activation: 1, afterPossibleSuspension: true)
        #expect(evicted.lastFrame?.image === last.image)
        now.advance(.seconds(2))
        await evicted.leave().value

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
        await evicted.leave().value

        let returning = makeStore(transport: transport, now: now)
        if let handed = evicted.takeLastFrame() { returning.showLastFrame(handed) }

        #expect(returning.lastFrame == nil)
        await returning.leave().value
    }

    @Test func aStoreThatLeftBeforeTheReturnShowsItsFrameWhileTheScreenReopens() async throws {
        // A teardown in the background leaves the store before the return:
        // the screen shows its picture while it opens the store that
        // replaces it, and the limit starts there.
        let transport = ScriptedTransport()
        let now = Now()
        let first = Deadline()
        let evicted = makeStore(transport: transport, deadline: first, now: now)
        try await goLive(evicted, transport)
        let last = try frame()
        evicted.keepLastFrame(last)
        await evicted.leave().value
        #expect(evicted.reopeningFrame == nil)

        evicted.showLastFrameWhileReopening()

        #expect(evicted.reopeningFrame?.image === last.image)
        try await waitUntil("the limit starts") { first.asked == [TerminalLastFrameKeeper.limit] }
        now.advance(.seconds(1))
        let deadline = Deadline()
        let returning = makeStore(transport: transport, deadline: deadline, now: now)
        returning.showLastFrame(try #require(evicted.takeLastFrame()))
        #expect(evicted.reopeningFrame == nil)
        #expect(returning.lastFrame?.image === last.image)
        try await waitUntil("the rest of the limit") { deadline.asked == [.seconds(2)] }
        await returning.leave().value
    }

    @Test func theReopeningFrameGivesWayAtTheLimit() async throws {
        let transport = ScriptedTransport()
        let deadline = Deadline()
        let evicted = makeStore(transport: transport, deadline: deadline)
        try await goLive(evicted, transport)
        evicted.keepLastFrame(try frame())
        await evicted.leave().value
        evicted.showLastFrameWhileReopening()
        #expect(evicted.reopeningFrame != nil)

        deadline.pass()

        try await waitUntil("the frame gives way") { evicted.reopeningFrame == nil }
        #expect(evicted.takeLastFrame() == nil)
    }

    @Test func aStoreOnScreenHasNoReopeningFrame() async throws {
        let transport = ScriptedTransport()
        let store = makeStore(transport: transport)
        try await goLive(store, transport)
        store.keepLastFrame(try frame())

        store.showLastFrameWhileReopening()

        #expect(store.reopeningFrame == nil)
        #expect(store.lastFrame == nil)
        await store.leave().value
    }

    @Test func aTerminalThatAlreadyDrewTakesNoHandedFrame() async throws {
        let transport = ScriptedTransport()
        let store = makeStore(transport: transport)
        try await goLive(store, transport)

        store.showLastFrame(try frame())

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

        await store.leave().value
        #expect(store.lastFrame == nil)

        // Coming back builds a terminal of its own; the picture belonged to
        // the recovery that left with the screen.
        store.rejoin()
        try await waitUntil("the rejoined terminal") { store.terminalStatus != .stopped }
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
        // picture: nothing the user sends against it may reach the shell.
        // (Typed keys are held by the surface itself.)
        #expect(!store.takesInput)
        #expect(!store.canInsertPassword)
        #expect(!store.insertPassword("secret"))
        store.scroll(Data("\u{1B}[A".utf8), rows: 1)
        store.requestPaste("one\ntwo\nthree", bracketedPaste: false)
        #expect(store.pendingPaste == nil)
        try await Task.sleep(for: .milliseconds(50))
        let during = await transport.attachInputs.filter { if case .resize = $0 { false } else { true } }
        #expect(during == before)

        store.viewportTextDidChange("shell$ ", from: store.terminalID)
        #expect(store.takesInput)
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
        #expect(await transport.emitAttachOutput(Data("\u{1B}[6n".utf8)))
        try await waitUntil("the replacement goes live") { store.terminalStatus == .live }
        #expect(store.lastFrame != nil)

        let reply = Data("\u{1B}[1;1R".utf8)
        store.send(reply)

        try await waitUntil("the reply reaches the program") {
            await transport.attachInputs.contains(.keystrokes(reply))
        }
        await store.leave().value
    }

    @Test func aHandedFrameGoesForGoodWhenTheFirstAttachFails() async throws {
        let transport = ScriptedTransport()
        let evicted = makeStore(transport: transport)
        try await goLive(evicted, transport)
        evicted.keepLastFrame(try frame())
        await evicted.leave().value

        let returning = makeStore(transport: transport)
        returning.showLastFrame(try #require(evicted.takeLastFrame()))
        returning.viewDidResize(cols: 80, rows: 24)
        try await waitUntil("the new session opens") { await transport.hasLiveAttachSession }

        // The new store's first attach ends before it draws: Reattach is a
        // new attempt the picture does not cover.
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
        let store = makeStore(transport: transport)
        try await goLive(store, transport)
        let last = try frame()
        store.keepLastFrame(last)

        // The Host comes back on a new Transport just before the screen hears
        // of the return: that replacement is the one the picture covers.
        store.transportGenerationDidChange(2)
        store.didBecomeActive(activation: 1, afterPossibleSuspension: true)

        #expect(store.lastFrame?.image === last.image)
        await store.leave().value
    }

    @Test func leavingTheShellForAnotherScreenEndsTheFrame() async throws {
        let transport = ScriptedTransport()
        let store = makeStore(transport: transport)
        try await goLive(store, transport)
        store.keepLastFrame(try frame())
        store.didBecomeActive(activation: 1, afterPossibleSuspension: true)
        #expect(store.lastFrame != nil)

        // The pool keeps the store while the user looks at another screen
        // (TerminalConnectionPool.release); back within the limit, the
        // picture must not cover the terminal again.
        store.setTerminalViewed(false)
        store.setTerminalViewed(true)

        #expect(store.lastFrame == nil)
        await store.leave().value
    }

    @Test func aRedialInTheBackgroundCarriesTheFrameToTheNewPipeline() async throws {
        let transport = ScriptedTransport()
        let store = makeStore(transport: transport)
        try await goLive(store, transport)
        let seen = store.terminalID
        let last = try frame()
        store.keepLastFrame(last)

        // Inside the grace period the Host redials: a new pipeline replaces
        // the one pictured before it draws anything.
        store.transportGenerationDidChange(2)
        try await waitUntil("the redial pipeline") { store.terminalID != seen }
        store.didBecomeActive(activation: 1, afterPossibleSuspension: true)

        #expect(store.lastFrame?.image === last.image)
        store.viewportTextDidChange("shell$ ", from: store.terminalID)
        #expect(store.lastFrame == nil)
        await store.leave().value
    }

    @Test func aRedialBeforeTheTeardownStillHandsTheFrameOver() async throws {
        let transport = ScriptedTransport()
        let store = makeStore(transport: transport)
        try await goLive(store, transport)
        let seen = store.terminalID
        let last = try frame()
        store.keepLastFrame(last)
        store.transportGenerationDidChange(2)
        try await waitUntil("the redial pipeline") { store.terminalID != seen }

        await store.leave().value

        #expect(store.takeLastFrame()?.image === last.image)
    }

    @Test func aRedialPipelineThatDrewDropsTheKeptFrame() async throws {
        let transport = ScriptedTransport()
        let store = makeStore(transport: transport)
        try await goLive(store, transport)
        let seen = store.terminalID
        store.keepLastFrame(try frame())
        store.transportGenerationDidChange(2)
        try await waitUntil("the redial pipeline") { store.terminalID != seen }

        // The new pipeline showed newer text than the picture.
        store.viewportTextDidChange("shell$ newer", from: store.terminalID)
        await store.leave().value

        #expect(store.takeLastFrame() == nil)
    }

    @Test func aRedialPipelineThatEndedDropsTheKeptFrame() async throws {
        let transport = ScriptedTransport()
        let store = makeStore(transport: transport)
        try await goLive(store, transport)
        let seen = store.terminalID
        store.keepLastFrame(try frame())
        store.transportGenerationDidChange(2)
        try await waitUntil("the redial pipeline") { store.terminalID != seen }
        // The old pipeline stops detached; its session must be gone before the
        // redial attaches, or the fake refuses a second channel.
        try await waitUntil("the old session ends") { await !transport.hasLiveAttachSession }
        store.viewDidResize(cols: 80, rows: 24)
        try await waitUntil("the redial attach opens") { await transport.attachRequests.count == 2 }
        try await waitUntil("the redial session opens") { await transport.hasLiveAttachSession }

        // The pipeline the picture was carried to ended before it drew: the
        // picture no longer stands for anything that is coming.
        await transport.endAttachFromRemote()
        try await waitUntil("the redial attach ends") {
            if case .ended = store.terminalStatus { return true }
            return false
        }
        await store.leave().value

        #expect(store.takeLastFrame() == nil)
    }
}
