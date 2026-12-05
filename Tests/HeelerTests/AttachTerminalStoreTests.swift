import Foundation
import Observation
import Testing
import UIKit

@testable import Heeler

/// The Attach screen's store (#11) against a scripted transport: open on
/// first size report, bytes both ways, in-band resize (never a reattach),
/// remote-end surfacing with reattach — protocol level, no SSH, no UI.
@MainActor
@Suite("Attach terminal store")
struct AttachTerminalStoreTests {
    private func makeStore(
        transport: ScriptedTransport?, target: String = "w1:p1", takeover: Bool = false,
        input: TerminalInputController = TerminalInputController()
    ) -> (AttachTerminalStore, captured: Captured) {
        let store = AttachTerminalStore(
            target: target, takeover: takeover, input: input
        ) { request, handler in
            guard let transport else {
                throw TransportError.sshUnreachable(detail: "The Host is not connected.")
            }
            let session = try await transport.attachTerminal(request)
            try await handler.runEndingSession(session)
        }
        let captured = Captured()
        store.feed.attach(captured)
        return (store, captured)
    }

    /// Stands in for the Ghostty surface: a terminal the feed can deliver to,
    /// and one the test can drop to model SwiftUI replacing it.
    @MainActor
    private final class Captured: TerminalByteSink {
        var chunks: [Data] = []
        var text: String {
            String(decoding: chunks.reduce(Data(), +), as: UTF8.self)
        }

        func receive(_ data: Data) {
            chunks.append(data)
        }
    }

    /// Polls until `condition` holds, yielding so the store's tasks progress.
    private func waitUntil(
        _ comment: Comment, timeout: Duration = .seconds(5),
        condition: () async -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await condition() { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await condition(), comment)
    }

    /// What a real attach puts on the wire first: the TUI clearing the
    /// screen. The transport withholds the login shell's noise, so the first
    /// paint is also the moment the session stops being "Connecting…".
    private static let firstPaint = Data("\u{1B}[2J".utf8)

    /// The remote's first paint, once the channel is actually up.
    private func paint(
        _ transport: ScriptedTransport, _ bytes: Data = firstPaint
    ) async throws {
        try await waitUntil("attach should open") { await transport.hasLiveAttachSession }
        #expect(await transport.emitAttachOutput(bytes))
    }

    /// Brings a store up the way an attach does: the first size report opens
    /// the channel, the remote's first paint makes it live.
    private func goLive(
        _ store: AttachTerminalStore, _ transport: ScriptedTransport,
        cols: Int = 80, rows: Int = 24, firstPaint: Data = firstPaint
    ) async throws {
        store.viewDidResize(cols: cols, rows: rows)
        try await paint(transport, firstPaint)
        try await waitUntil("store should go live") { store.status == .live }
    }

    @Test func openChannelStaysConnectingUntilTheRemotePaints() async throws {
        // The flicker fix, from the store's side: an open channel with
        // nothing on it yet is still a blank screen, so the Connecting dialog
        // has to outlive the channel open.
        let transport = ScriptedTransport()
        let (store, _) = makeStore(transport: transport)

        store.viewDidResize(cols: 80, rows: 24)
        try await waitUntil("attach should open") { await transport.hasLiveAttachSession }
        #expect(store.status == .connecting)

        #expect(await transport.emitAttachOutput(Self.firstPaint))
        try await waitUntil("the first paint should go live") { store.status == .live }

        await store.stop()
    }

    @Test func firstSizeReportOpensAttachWithGeometry() async throws {
        let transport = ScriptedTransport()
        let (store, captured) = makeStore(transport: transport)
        #expect(store.status == .waitingForSize)

        // Raw PTY bytes feed straight through — no frame decoding anywhere.
        try await goLive(store, transport, firstPaint: Data("\u{1B}[2JTUI".utf8))

        let request = try #require(await transport.attachRequests.first)
        #expect(
            request == TerminalAttachRequest(target: "w1:p1", takeover: false, cols: 80, rows: 24))
        #expect(captured.text == "\u{1B}[2JTUI")

        await store.stop()
    }

    // MARK: Returning from the background (#141)

    @Test func returningToTheForegroundAsksTheRemoteToRepaint() async throws {
        // `herdr agent attach` is ratatui: it repaints on change, never on a
        // timer, so "no bytes" is its normal steady state and cannot itself
        // be a liveness signal. A window-change is the one thing that makes a
        // live remote speak without waiting on the agent — and the frame it
        // answers with is exactly what a surface that came back empty needs.
        let transport = ScriptedTransport()
        let (store, _) = makeStore(transport: transport)

        try await goLive(store, transport, cols: 80, rows: 24)
        store.didBecomeActive()

        try await waitUntil("the return should nudge the remote PTY") {
            await transport.attachInputs == [
                .resize(cols: 79, rows: 24),
                .resize(cols: 80, rows: 24),
            ]
        }
        await store.stop()
    }

    @Test func keystrokesForwardToTheSession() async throws {
        let transport = ScriptedTransport()
        let (store, _) = makeStore(transport: transport)

        try await goLive(store, transport)

        store.send(Data("y".utf8))
        store.send(Data([0x1B, 0x5B, 0x41]))  // Up arrow from the terminal emulator.
        await store.stop()

        #expect(
            await transport.attachInputs == [
                .keystrokes(Data("y".utf8)),
                .keystrokes(Data([0x1B, 0x5B, 0x41])),
            ])
    }

    @Test func touchScrollingUsesTheBoundedScrollPath() async throws {
        let transport = ScriptedTransport()
        let input = TerminalInputController()
        let (store, _) = makeStore(transport: transport, input: input)
        let sequence = Data("wheel".utf8)

        try await goLive(store, transport)

        input.scroll(sequence, rows: 5)
        try await waitUntil("scroll rows should reach the session in bounded batches") {
            await transport.attachInputs.count == 2
        }
        await store.stop()

        #expect(
            await transport.attachInputs == [
                .scroll(sequence + sequence + sequence),
                .scroll(sequence + sequence),
            ])
    }

    @Test func resizeForwardsWindowChangeWithoutReattaching() async throws {
        // The acceptance criterion's rotation path: geometry changes ride
        // SSH window-change on the live channel — attach is never reopened
        // (the whole point of a live PTY rather than fixed-size snapshots).
        let transport = ScriptedTransport()
        let (store, _) = makeStore(transport: transport)

        try await goLive(store, transport)

        store.viewDidResize(cols: 100, rows: 30)
        await store.stop()

        #expect(await transport.attachRequests.count == 1)
        #expect(await transport.attachInputs == [.resize(cols: 100, rows: 30)])
    }

    @Test func remoteEndSurfacesAndReattachWorks() async throws {
        // The user detaching inside the TUI (or the pane closing) ends the
        // stream cleanly; the store surfaces it and offers a way back.
        let transport = ScriptedTransport()
        let (store, _) = makeStore(transport: transport)

        try await goLive(store, transport)

        await transport.endAttachFromRemote()
        try await waitUntil("the remote end should surface") {
            if case .ended = store.status { return true }
            return false
        }

        store.retry()
        try await paint(transport)
        try await waitUntil("retry should reattach") {
            await transport.attachRequests.count == 2 && store.status == .live
        }

        await store.stop()
    }

    // MARK: Connection loss (#523)

    /// The Host side of a reattach: each attach waits for the Transport the
    /// test installs next and reports its generation as acquired, the way
    /// `EventsSession.withTerminalTransport` hands out the replacement.
    private actor InstalledTransports {
        private var installed: [(ScriptedTransport, UInt64)] = []
        private var waiter: CheckedContinuation<(ScriptedTransport, UInt64), Never>?
        private(set) var waits = 0

        func install(_ transport: ScriptedTransport, generation: UInt64) {
            if let waiter {
                self.waiter = nil
                waiter.resume(returning: (transport, generation))
            } else {
                installed.append((transport, generation))
            }
        }

        func next() async -> (ScriptedTransport, UInt64) {
            waits += 1
            if !installed.isEmpty { return installed.removeFirst() }
            return await withCheckedContinuation { waiter = $0 }
        }
    }

    private func makeStore(transports: InstalledTransports) -> AttachTerminalStore {
        AttachTerminalStore(target: "w1:p1") { request, handler in
            let (transport, generation) = await transports.next()
            try Task.checkCancellation()
            await handler.transportDidBecomeReady(generation)
            let session = try await transport.attachTerminal(request)
            try await handler.runEndingSession(session)
        }
    }

    @Test func aDroppedConnectionReattachesOnTheNextTransport() async throws {
        // The Host redials a dead link behind a status that still reads
        // connected, so the terminal must not end over it: it waits for the
        // replacement Transport and reattaches there.
        let first = ScriptedTransport()
        let replacement = ScriptedTransport()
        let transports = InstalledTransports()
        await transports.install(first, generation: 0)
        let store = makeStore(transports: transports)
        try await goLive(store, first)

        await first.failAttachStream(
            .sshUnreachable(detail: "The SSH connection is no longer reusable."))
        try await waitUntil("the loss should wait for the next Transport") {
            await transports.waits == 2
        }
        #expect(store.status == .reconnecting)

        await transports.install(replacement, generation: 1)
        try await paint(replacement)
        try await waitUntil("the reattach should go live") { store.status == .live }
        #expect(store.acquiredTransportGeneration == 1)
        #expect(await first.attachRequests.count == 1)
        #expect(await replacement.attachRequests.count == 1)

        await store.stop()
    }

    @Test func reattachesThatNeverPaintEndTheSession() async throws {
        // Every lost attach makes the Host redial, so each attempt sees a
        // newer generation; only the remote painting proves the link back.
        // Without that, a link that keeps failing must end the session
        // rather than redial the Host forever.
        let transport = ScriptedTransport()
        let transports = InstalledTransports()
        await transports.install(transport, generation: 0)
        let store = makeStore(transports: transports)
        try await goLive(store, transport)

        for generation in UInt64(1)...2 {
            await transport.failAttachStream(.timedOut)
            try await waitUntil("the loss should wait for the next Transport") {
                await transports.waits == Int(generation) + 1
            }
            #expect(store.status == .reconnecting)
            await transports.install(transport, generation: generation)
            try await waitUntil("the reattach should open") {
                let requests = await transport.attachRequests.count
                let live = await transport.hasLiveAttachSession
                return requests == Int(generation) + 1 && live
            }
        }
        await transport.failAttachStream(.timedOut)
        try await waitUntil("the loss after the bound should end the session") {
            store.status == .ended("The Host did not answer in time.")
        }
        #expect(await transports.waits == 3)
    }

    @Test func stopEndsTheSessionAndIsTerminal() async throws {
        let transport = ScriptedTransport()
        let (store, _) = makeStore(transport: transport)

        try await goLive(store, transport)

        await store.stop()
        #expect(store.status == .stopped)
        #expect(await transport.hasLiveAttachSession == false)

        // Late size reports (the view tearing down) must not resurrect it.
        store.viewDidResize(cols: 40, rows: 12)
        try await Task.sleep(for: .milliseconds(50))
        #expect(await transport.attachRequests.count == 1)
        #expect(store.status == .stopped)
    }

    @Test func resizeRacingThePendingOpenIsForwardedOnceLive() async throws {
        // The view can resize (keyboard, rotation) while the channel is
        // still coming up; the session must end up at the latest geometry.
        let transport = ScriptedTransport()
        let (store, _) = makeStore(transport: transport)

        store.viewDidResize(cols: 80, rows: 24)
        store.viewDidResize(cols: 100, rows: 30)
        try await paint(transport)
        try await waitUntil("store should go live") { store.status == .live }
        // Depending on when the open task read the dims, the session either
        // opened at the latest geometry or got a catch-up resize.
        try await waitUntil("the latest geometry should reach the session") {
            if let request = await transport.attachRequests.first,
                request.cols == 100, request.rows == 30
            {
                return true
            }
            return await transport.attachInputs.contains(.resize(cols: 100, rows: 30))
        }
        #expect(await transport.attachRequests.count == 1)

        await store.stop()
    }

    // MARK: Terminal modes

    private static let everyMode = Data(
        "\u{1B}[?2004h\u{1B}[?1h\u{1B}[?1000h\u{1B}[?1049h\u{1B}[>9u".utf8)

    /// The surface reads the pipeline's modes as each chunk reaches it.
    @MainActor
    private final class ModeReadingSurface: TerminalByteSink {
        var read: () -> Bool = { false }
        private(set) var seen: [Bool] = []

        func receive(_ data: Data) {
            seen.append(read())
        }
    }

    @Test func aViewReadsModesAfterTheOutputItIsHanded() async throws {
        let transport = ScriptedTransport()
        let (store, _) = makeStore(transport: transport)
        try await goLive(store, transport)
        let surface = ModeReadingSurface()
        surface.read = { store.modes.usesBracketedPaste }
        store.feed.attach(surface)

        let chunks = ["\u{1B}[?2004h", "\u{1B}[?2004l", "\u{1B}[?20", "04hdrawn"]
        for (index, chunk) in chunks.enumerated() {
            #expect(await transport.emitAttachOutput(Data(chunk.utf8)))
            try await waitUntil("chunk \(index + 1) should arrive") { surface.seen.count == index + 1 }
        }
        #expect(surface.seen == [true, false, false, true])

        await store.stop()
    }
}

@MainActor
@Suite("Agent Attach store")
struct AgentAttachStoreTests {
    @Test func automaticReattachKeepsTheTerminalSurfaceAcrossTransportReplacement() async throws {
        let transport = ScriptedTransport()
        let generation = TerminalGenerationSource(1)
        let runner: TerminalSessionRunner = { request, handler in
            let readyGeneration = await generation.acquire()
            await handler.transportDidBecomeReady(readyGeneration)
            let session = try await transport.attachTerminal(request)
            try await handler.runEndingSession(session)
        }
        let store = makeStore(transport: transport, generation: 1, runTerminal: runner)
        try await goLive(store, transport)
        let surface = store.terminalID
        let feed = store.terminal.feed
        let readyGate = ScriptedTransportCallGate()
        await generation.set(2)
        await generation.gateNextAcquisition(using: readyGate)
        await transport.failAttachStream(.sshUnreachable(detail: "connection lost"))
        await readyGate.waitForEntry()
        #expect(store.terminalStatus == .reconnecting)

        store.transportGenerationDidChange(2)
        #expect(store.terminalID == surface)
        #expect(store.terminal.feed === feed)
        await readyGate.open()
        try await paint(transport)
        try await waitUntil("the existing terminal should recover") { store.terminalStatus == .live }
        #expect(store.terminalID == surface)
        #expect(store.terminal.feed === feed)
        #expect(await transport.attachRequests.count == 2)
        await store.leave().value
    }

    @Test func agentInputDuringAReattachWaitsForTheNewOutput() async throws {
        let transport = ScriptedTransport()
        let store = makeStore(transport: transport, generation: 1, runTerminal: readyRunner(transport))
        try await goLive(store, transport)
        let opening = ScriptedTransportCallGate()
        await transport.gateNextAttachSession(using: opening)

        await transport.failAttachStream(.sshUnreachable(detail: "connection lost"))
        await opening.waitForEntry()
        store.viewDidResize(cols: 101, rows: 31)
        await opening.open()
        // The catch-up resize follows the point a writer used to be installed.
        try await waitUntil("the reattach should reach its session") {
            await transport.attachInputs.contains(.resize(cols: 101, rows: 31))
        }
        #expect(store.terminalStatus == .reconnecting)
        store.send(Data("y".utf8))
        #expect(!store.sendEscapeKey())
        store.insertSnippet("y", bracketedPaste: false)
        store.requestPaste("y", bracketedPaste: false)

        try await paint(transport)
        try await waitUntil("the reattach should go live") { store.terminalStatus == .live }
        store.send(Data("n".utf8))
        func keystrokes() async -> [Data] {
            await transport.attachInputs.compactMap {
                if case .keystrokes(let bytes) = $0 { bytes } else { nil }
            }
        }
        try await waitUntil("the live key should arrive") { await !keystrokes().isEmpty }
        #expect(await keystrokes() == [Data("n".utf8)])
        await store.leave().value
    }

    private func readyRunner(_ transport: ScriptedTransport) -> TerminalSessionRunner {
        { request, handler in
            await handler.transportDidBecomeReady(1)
            let session = try await transport.attachTerminal(request)
            try await handler.runEndingSession(session)
        }
    }

    @Test func unchangedGenerationAllowsConsecutiveForegroundRecoveries() async throws {
        let transport = ScriptedTransport()
        let generation = TerminalGenerationSource(1)
        let runner: TerminalSessionRunner = { request, handler in
            let readyGeneration = await generation.acquire()
            await handler.transportDidBecomeReady(readyGeneration)
            let session = try await transport.attachTerminal(request)
            try await handler.runEndingSession(session)
        }
        let store = makeStore(
            transport: transport,
            generation: 1,
            runTerminal: runner)

        let initialSessionGate = ScriptedTransportCallGate()
        await transport.gateNextAttachSession(using: initialSessionGate)
        store.viewDidResize(cols: 80, rows: 24)
        await initialSessionGate.waitForEntry()
        let initialStatusChanges = observeStatusChanges(of: store)
        #expect(await transport.emitAttachOutput(Data("initial".utf8)))
        await initialSessionGate.open()
        await initialStatusChanges.next()
        #expect(store.terminalStatus == .live)

        let firstRecoveryChanges = observeTerminalChanges(of: store)
        store.didBecomeActive(afterPossibleSuspension: true)
        await firstRecoveryChanges.next()
        let firstRecoveryID = store.terminalID

        let firstRecoveryGate = ScriptedTransportCallGate()
        await transport.gateNextAttachSession(using: firstRecoveryGate)
        store.viewDidResize(cols: 100, rows: 30)
        await firstRecoveryGate.waitForEntry()
        #expect(await transport.attachRequests.count == 2)
        let firstRecoveryStatusChanges = observeStatusChanges(of: store)
        #expect(await transport.emitAttachOutput(Data("first recovery".utf8)))
        await firstRecoveryGate.open()
        await firstRecoveryStatusChanges.next()
        #expect(store.terminalStatus == .live)

        // No second projection is emitted for generation 1. Acquiring the
        // already-projected generation must still release the recovery latch.
        let secondRecoveryChanges = observeTerminalChanges(of: store)
        store.didBecomeActive(afterPossibleSuspension: true)
        await secondRecoveryChanges.next()
        let secondRecoveryID = store.terminalID
        #expect(secondRecoveryID != firstRecoveryID)

        let secondRecoveryGate = ScriptedTransportCallGate()
        await transport.gateNextAttachSession(using: secondRecoveryGate)
        store.viewDidResize(cols: 100, rows: 30)
        await secondRecoveryGate.waitForEntry()
        #expect(await transport.attachRequests.count == 3)
        let secondRecoveryStatusChanges = observeStatusChanges(of: store)
        #expect(await transport.emitAttachOutput(Data("second recovery".utf8)))
        await secondRecoveryGate.open()
        await secondRecoveryStatusChanges.next()
        #expect(store.terminalStatus == .live)
        #expect(store.terminalID == secondRecoveryID)

        await store.leave().value
        #expect(await transport.attachRequests.count == 3)
        #expect(await !transport.hasLiveAttachSession)
    }

    @Test func foregroundRecoveryDoesNotAbsorbANewerTransportGeneration() async throws {
        let transport = ScriptedTransport()
        let generation = TerminalGenerationSource(1)
        let runner: TerminalSessionRunner = { request, handler in
            let readyGeneration = await generation.acquire()
            await handler.transportDidBecomeReady(readyGeneration)
            let session = try await transport.attachTerminal(request)
            try await handler.runEndingSession(session)
        }
        let store = makeStore(
            transport: transport,
            generation: 1,
            runTerminal: runner)

        let firstSessionGate = ScriptedTransportCallGate()
        await transport.gateNextAttachSession(using: firstSessionGate)
        store.viewDidResize(cols: 80, rows: 24)
        await firstSessionGate.waitForEntry()
        let firstStatusChanges = observeStatusChanges(of: store)
        #expect(await transport.emitAttachOutput(Data("first".utf8)))
        await firstSessionGate.open()
        await firstStatusChanges.next()
        #expect(store.terminalStatus == .live)

        await generation.set(2)
        let predecessorID = store.terminalID
        let terminalChanges = observeTerminalChanges(of: store)
        store.didBecomeActive(afterPossibleSuspension: true)
        await terminalChanges.next()
        let recoveryID = store.terminalID
        #expect(recoveryID != predecessorID)
        #expect(store.terminalStatus == .waitingForSize)

        let secondSessionGate = ScriptedTransportCallGate()
        await transport.gateNextAttachSession(using: secondSessionGate)
        store.viewDidResize(cols: 100, rows: 30)
        await secondSessionGate.waitForEntry()
        #expect(await transport.attachRequests.count == 2)

        // Coalesce away the projection edge for generation 2, then publish 3
        // while pipeline 2 is still connecting. Generation 3 is not an
        // acknowledgement of pipeline 2 and must replace it.
        await generation.set(3)
        let replacementChanges = observeTerminalChanges(of: store)
        store.transportGenerationDidChange(3)
        await secondSessionGate.open()
        await replacementChanges.next()
        let latestRecoveryID = store.terminalID
        #expect(latestRecoveryID != recoveryID)
        #expect(await transport.attachRequests.count == 2)

        let thirdSessionGate = ScriptedTransportCallGate()
        await transport.gateNextAttachSession(using: thirdSessionGate)
        store.viewDidResize(cols: 100, rows: 30)
        await thirdSessionGate.waitForEntry()
        #expect(await transport.attachRequests.count == 3)
        let latestStatusChanges = observeStatusChanges(of: store)
        #expect(await transport.emitAttachOutput(Data("latest".utf8)))
        await thirdSessionGate.open()
        await latestStatusChanges.next()
        #expect(store.terminalStatus == .live)

        await store.leave().value
        #expect(store.terminalID == latestRecoveryID)
        #expect(await transport.attachRequests.count == 3)
        #expect(await !transport.hasLiveAttachSession)
    }

    @Test func outputGateCoalescesBufferedBurstsAndAppliesBackpressure() async throws {
        let (stream, gate) = HeelerSSHAttachOutputGate.makeStream()
        let chunk = Data(repeating: UInt8(ascii: "z"), count: 1_024)
        for _ in 0..<300 {
            gate.yield(chunk)
        }
        // Buffered bytes (300 KiB) exceed the 256 KiB high-water mark, so
        // `waitForBufferRoom` suspends until the consumer drains below 128 KiB.
        let resumed = LockedFlag()
        let producer = Task {
            await gate.waitForBufferRoom()
            resumed.set()
        }
        for _ in 0..<20 { await Task.yield() }
        #expect(!resumed.value)

        gate.finish()
        var turns = 0
        var totalBytes = 0
        for try await batch in stream {
            turns += 1
            totalBytes += batch.count
        }
        await producer.value
        #expect(resumed.value)
        #expect(totalBytes == 300 * 1_024)
        #expect(turns <= 10)
    }

    private final class LockedFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var flag = false
        var value: Bool { lock.withLock { flag } }
        func set() { lock.withLock { flag = true } }
    }

    @Test func plainWebURLsBecomeAttachLinksInMostRecentOrder() async throws {
        let transport = ScriptedTransport()
        let store = makeStore(transport: transport, generation: 0)

        try await goLive(store, transport)

        await transport.emitAttachOutput(
            Data(
                """
                Preview: https://example.com/build/42?mode=full#result
                Local: http://localhost:3000/health

                """.utf8))
        try await waitUntil("both links should become observable") {
            store.attachLinks.map(\.target) == [
                "http://localhost:3000/health",
                "https://example.com/build/42?mode=full#result",
            ]
        }

        await store.leave().value
    }

    @Test func styledTextAndOSC8HyperlinksExposeTheirRealTargets() async throws {
        let transport = ScriptedTransport()
        let store = makeStore(transport: transport, generation: 0)

        try await goLive(store, transport)

        await transport.emitAttachOutput(
            Data(
                "\u{001B}Phttps://hidden-control.example\u{001B}\\"
                    .utf8))
        await transport.emitAttachOutput(
            Data(
                "\u{001B}]0;https://hidden-title.example\u{0007}"
                    .utf8))
        await transport.emitAttachOutput(
            Data("See (\u{001B}[31mhttps://styled.exa".utf8))
        await transport.emitAttachOutput(
            Data("mple/path\u{001B}[0m),\n".utf8))
        await transport.emitAttachOutput(
            Data(
                "\u{001B}]8;;https://actual.example/build/42?mode=full#result\u{0007}"
                    .utf8))
        await transport.emitAttachOutput(
            Data("https://misleading.example\u{001B}]8;;\u{0007}\n".utf8))
        await transport.emitAttachOutput(
            Data("\u{001B}]8;id=docs;https://docs.example/guide\u{001B}".utf8))
        await transport.emitAttachOutput(
            Data("\\Documentation\u{001B}]8;;\u{001B}\\\n".utf8))

        try await waitUntil("styled and explicit hyperlink targets should settle") {
            store.attachLinks.map(\.target) == [
                "https://docs.example/guide",
                "https://actual.example/build/42?mode=full#result",
                "https://styled.example/path",
            ]
        }

        await store.leave().value
    }

    /// `❯` is `E2 9D AF`. Its `9D` once opened an OSC that no newline closed,
    /// so every later line was hidden from Attach Links.
    private static let unicodePromptTranscript = """
        ❯ Unrelated: print a full url to the bbc website homepage

        ● https://www.bbc.co.uk

        """

    @Test func webPolicyRejectsUnsafeTargetsAndKeepsPrivateTargetsLiteral() async throws {
        let transport = ScriptedTransport()
        let store = makeStore(transport: transport, generation: 0)

        try await goLive(store, transport)

        await transport.emitAttachOutput(
            Data(
                """
                file:///tmp/result https:///missing-host
                echo http://127.0.0.1:8443/path?q=x#fragment
                http://192.168.1.9:3000/private

                """.utf8))
        try await waitUntil("both literal private targets should be observed") {
            store.attachLinks.count == 2
        }
        #expect(
            store.attachLinks.map(\.target) == [
                "http://192.168.1.9:3000/private",
                "http://127.0.0.1:8443/path?q=x#fragment",
            ])

        await store.leave().value
    }

    @Test func rapidTransportReplacementsCoalesceToTheLatestGeneration() async throws {
        let transport = ScriptedTransport()
        let store = makeStore(transport: transport, generation: 0)
        let initialID = store.terminalID

        try await goLive(store, transport)

        store.transportGenerationDidChange(1)
        store.transportGenerationDidChange(2)
        try await waitUntil("the latest replacement should land") {
            store.terminalID != initialID
        }
        try await goLive(store, transport, cols: 100, rows: 30)
        #expect(await transport.attachRequests.count == 2)

        await store.leave().value
    }

    @Test func aReplacedTerminalGetsASurfaceOfItsOwnThatItsBytesReach() async throws {
        // The identity's whole job: a replacement terminal must make SwiftUI
        // build a new surface, because `makeUIView` is the only place the new
        // feed is attached. A surface that is not rebuilt leaves the new
        // session writing into a feed with nowhere to go — bytes buffered
        // forever behind a stale screen, with the session reading as live.
        //
        // One replacement pins the identity being *per pipeline* rather than
        // shared, and nothing more: the predecessor is still held while the
        // replacement is allocated, so even an address could not collide here.
        // Address reuse needs two replacements between renders — see
        // `aTerminalTwoReplacementsPastTheLastRenderStillGetsASurfaceOfItsOwn`.
        let transport = ScriptedTransport()
        let store = makeStore(transport: transport, generation: 0)
        let stage = SurfaceIdentityStage()
        stage.update(id: store.terminalID, feed: store.terminalFeed)

        try await goLive(store, transport)
        await transport.emitAttachOutput(Data("before".utf8))
        try await waitUntil("the first session should reach the first surface") {
            stage.surfaces.last?.text.contains("before") == true
        }
        #expect(stage.surfaces.count == 1)

        let replacedID = store.terminalID
        store.transportGenerationDidChange(1)
        try await waitUntil("the terminal pipeline should be replaced") {
            store.terminalID != replacedID
        }

        stage.update(id: store.terminalID, feed: store.terminalFeed)
        #expect(stage.surfaces.count == 2)

        try await goLive(store, transport, cols: 100, rows: 30)
        await transport.emitAttachOutput(Data("after".utf8))
        try await waitUntil("the replacement's bytes should reach its own surface") {
            stage.surfaces.last?.text.contains("after") == true
        }
        #expect(stage.surfaces.first?.text.contains("after") == false)

        await store.leave().value
    }

    /// SwiftUI's `.id()` rule with nothing else in it: an unchanged identity
    /// keeps the surface already built, a changed one builds another. The
    /// attach mirrors `TerminalScreenView.makeUIView`, which is the only place
    /// a feed ever acquires a sink.
    @MainActor
    private final class SurfaceIdentityStage {
        private(set) var surfaces: [Surface] = []
        private var currentID: AnyHashable?

        func update(id: some Hashable, feed: TerminalByteFeed) {
            let id = AnyHashable(id)
            guard id != currentID else { return }
            currentID = id
            let surface = Surface()
            surfaces.append(surface)
            feed.attach(surface)
        }
    }

    @MainActor
    private final class Surface: TerminalByteSink {
        private(set) var chunks: [Data] = []
        var text: String {
            String(decoding: chunks.reduce(Data(), +), as: UTF8.self)
        }

        func receive(_ data: Data) {
            chunks.append(data)
        }
    }

    #if DEBUG
    #endif

    private func makeStore(
        transport: ScriptedTransport,
        generation: UInt64?,
        target: String = "w1:p1",
        isOnStage: @escaping () -> Bool = { true },
        runTerminal: TerminalSessionRunner? = nil,
        close: @escaping () async throws -> Void = {}
    ) -> AgentAttachStore {
        AgentAttachStore(
            target: target,
            paneTitle: "Agent",
            transportGeneration: generation,
            isOnStage: isOnStage,
            runTerminal: runTerminal ?? { request, handler in
                let session = try await transport.attachTerminal(request)
                try await handler.runEndingSession(session)
            },
            closePane: close)
    }

    private func observeTerminalChanges(
        of store: AgentAttachStore
    ) -> ObservationChangeProbe {
        let (changes, continuation) = AsyncStream.makeStream(of: Void.self)
        withObservationTracking {
            _ = store.terminalID
        } onChange: {
            continuation.yield()
            continuation.finish()
        }
        return ObservationChangeProbe(changes)
    }

    private func observeStatusChanges(
        of store: AgentAttachStore
    ) -> ObservationChangeProbe {
        let (changes, continuation) = AsyncStream.makeStream(of: Void.self)
        withObservationTracking {
            _ = store.terminalStatus
        } onChange: {
            continuation.yield()
            continuation.finish()
        }
        return ObservationChangeProbe(changes)
    }

    /// Brings the terminal up the way an attach does: the size report opens
    /// the channel, and the remote's first paint is what makes it live. The
    /// paint is a bare screen clear, so it adds nothing for the link index to
    /// find.
    private func goLive(
        _ store: AgentAttachStore, _ transport: ScriptedTransport,
        cols: Int = 80, rows: Int = 24
    ) async throws {
        store.viewDidResize(cols: cols, rows: rows)
        try await paint(transport)
        try await waitUntil("the terminal should go live") {
            store.terminalStatus == .live
        }
    }

    /// The remote's first paint, once the channel is actually up.
    private func paint(_ transport: ScriptedTransport) async throws {
        try await waitUntil("attach should open") { await transport.hasLiveAttachSession }
        #expect(await transport.emitAttachOutput(Data("\u{1B}[2J".utf8)))
    }

    private func emitOSC8(
        _ target: String,
        label: String,
        transport: ScriptedTransport
    ) async {
        await transport.emitAttachOutput(
            Data(
                "\u{001B}]8;;\(target)\u{0007}\(label)\u{001B}]8;;\u{0007}\n"
                    .utf8))
    }

    private func waitUntil(
        _ comment: Comment,
        timeout: Duration = .seconds(5),
        condition: () async -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await condition(), comment)
    }

    /// A runner with `EventsSession.withTerminalTransport`'s semantics: one
    /// Attach owns the Host's terminal channel for its entire lifetime,
    /// including teardown, and later attaches queue FIFO behind it.
    private func permitGatedRunner(
        _ transport: ScriptedTransport, _ permit: TerminalChannelPermit
    ) -> TerminalSessionRunner {
        { request, handler in
            try await permit.acquire()
            do {
                let session = try await transport.attachTerminal(request)
                try await handler.runEndingSession(session)
            } catch {
                await permit.release()
                throw error
            }
            await permit.release()
        }
    }
}

private actor ObservationChangeProbe {
    private let changes: AsyncStream<Void>

    init(_ changes: AsyncStream<Void>) {
        self.changes = changes
    }

    func next() async {
        for await _ in changes { return }
    }
}

private actor TerminalGenerationSource {
    private(set) var value: UInt64
    private var nextAcquisitionGate: ScriptedTransportCallGate?

    init(_ value: UInt64) {
        self.value = value
    }

    func set(_ value: UInt64) {
        self.value = value
    }

    func gateNextAcquisition(using gate: ScriptedTransportCallGate) {
        nextAcquisitionGate = gate
    }

    func acquire() async -> UInt64 {
        let generation = value
        let gate = nextAcquisitionGate
        nextAcquisitionGate = nil
        await gate?.waitUntilOpen()
        return generation
    }
}

/// Which pane the Console's router currently has on stage.
@MainActor
private final class SelectedPane {
    var current: String
    private(set) var readCount = 0

    init(current: String) {
        self.current = current
    }

    func contains(_ paneID: String) -> Bool {
        readCount += 1
        return current == paneID
    }
}

/// The Host's single terminal channel, as `EventsSession` arbitrates it:
/// waiters are FIFO and, like the real `acquireTerminal`, cancellation-aware.
private actor TerminalChannelPermit {
    private var inUse = false
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, any Error>)] = []

    func acquire() async throws {
        let id = UUID()
        try Task.checkCancellation()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else if inUse {
                    waiters.append((id, continuation))
                } else {
                    inUse = true
                    continuation.resume()
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    func release() {
        if waiters.isEmpty {
            inUse = false
        } else {
            waiters.removeFirst().continuation.resume()
        }
    }

    private func cancelWaiter(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }
}

private actor CloseCallRecorder {
    private(set) var count = 0

    func record() {
        count += 1
    }
}

@MainActor
private final class DeferredAttachLinkOpener {
    private var continuations: [String: CheckedContinuation<Bool, Never>] = [:]

    var pendingTargets: [String] {
        continuations.keys.sorted()
    }

    func open(_ url: URL) async -> Bool {
        await withCheckedContinuation { continuation in
            continuations[url.absoluteString] = continuation
        }
    }

    func complete(_ target: String, accepted: Bool) {
        continuations.removeValue(forKey: target)?.resume(returning: accepted)
    }
}

@MainActor
private final class CancellationAwareAttachLinkOpener {
    private var continuation: CheckedContinuation<Bool, Never>?
    private(set) var pendingTarget: String?
    private(set) var cancelledTargets: [String] = []

    func open(_ url: URL) async -> Bool {
        let target = url.absoluteString
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(returning: false)
                    return
                }
                pendingTarget = target
                self.continuation = continuation
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancel(target)
            }
        }
    }

    private func cancel(_ target: String) {
        guard pendingTarget == target else { return }
        pendingTarget = nil
        cancelledTargets.append(target)
        continuation?.resume(returning: false)
        continuation = nil
    }

    func resolvePending(accepted: Bool) {
        pendingTarget = nil
        continuation?.resume(returning: accepted)
        continuation = nil
    }
}

/// The Attach screen's owner, covering only what the foreground return has to
/// travel through to reach the terminal pipeline (#141).
@MainActor
@Suite("Agent attach store foreground")
struct AgentAttachStoreForegroundTests {
    private func makeStore(
        transport: ScriptedTransport, isOnStage: @escaping () -> Bool = { true }
    ) -> AgentAttachStore {
        AgentAttachStore(
            target: "w1:p1",
            paneTitle: "pane",
            transportGeneration: 1,
            isOnStage: isOnStage,
            runTerminal: { request, handler in
                let session = try await transport.attachTerminal(request)
                try await handler.runEndingSession(session)
            },
            closePane: {})
    }

    private func waitUntil(
        _ comment: Comment, timeout: Duration = .seconds(5),
        condition: () async -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await condition() { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await condition(), comment)
    }

    @Test func theForegroundReturnReachesTheLiveTerminal() async throws {
        // `didBecomeActive()` used to forward to the image store alone, so
        // nothing on the Attach path reacted to foregrounding at all.
        let transport = ScriptedTransport()
        let store = makeStore(transport: transport)

        store.viewDidResize(cols: 80, rows: 24)
        try await waitUntil("attach should open") { await transport.hasLiveAttachSession }
        #expect(await transport.emitAttachOutput(Data("\u{1B}[2J".utf8)))
        try await waitUntil("terminal should go live") { store.terminalStatus == .live }

        store.didBecomeActive()

        try await waitUntil("the return should reach the terminal's remote") {
            await transport.attachInputs == [
                .resize(cols: 79, rows: 24),
                .resize(cols: 80, rows: 24),
            ]
        }
        await store.leave().value
    }

}

/// The Attach store's byte pipe: opening bytes buffer for the first surface,
/// while bytes from an obsolete pipeline are not replayed into a later one.
@MainActor
@Suite("Terminal byte feed")
struct TerminalByteFeedTests {
    /// Stands in for the Ghostty surface the representable view creates.
    @MainActor
    private final class Surface: TerminalByteSink {
        var chunks: [Data] = []

        func receive(_ data: Data) {
            chunks.append(data)
        }
    }

    @Test func bytesWrittenBeforeAnySurfaceAreHeldForTheFirstOne() {
        let feed = TerminalByteFeed()

        feed.write(Data("opening".utf8))

        let surface = Surface()
        feed.attach(surface)
        #expect(surface.chunks == [Data("opening".utf8)])
    }

    @Test func bytesWrittenAfterTheSurfaceIsGoneAreNotReplayed() {
        let feed = TerminalByteFeed()
        var surface: Surface? = Surface()
        if let surface { feed.attach(surface) }
        surface = nil

        feed.write(Data("obsolete".utf8))
        let replacement = Surface()
        feed.attach(replacement)
        #expect(replacement.chunks.isEmpty)
    }

}
