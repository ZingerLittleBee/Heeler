import Foundation
import GhosttyTerminal
import HeelerSSH
import Synchronization
import Testing
import UIKit

@testable import Heeler

/// The attach exec command (#11): the command sent as the PTY channel's exec
/// request. It must `exec` the attach process (so its exit ends the channel),
/// pin the herdr CLI to the Host's socket via `HERDR_SOCKET_PATH` (a
/// named-session target is "not found" on the default socket), quote the
/// target and socket safely, and refuse targets that cannot be quoted safely.
@Suite("Terminal attach")
struct TerminalAttachTests {
    private enum WriterProbeError: Error {
        case rejectedResize
    }

    private enum FakeAttachChannelError: Error {
        case rejectedWrite
    }

    private struct ReportedGrid: Equatable {
        let columns: Int
        let rows: Int
    }

    /// A pre-handoff resize can still be inside Ghostty's IO pipeline when the
    /// keyboard freeze begins, then arrive as if it belonged to the handoff.
    /// The settled surface grid must replace that stale deferred value.
    @MainActor
    @Test func aSettledSurfaceGridOverridesAStaleDeferredResize() async throws {
        var reportedGrids: [ReportedGrid] = []
        let bridge = TerminalSessionCallbackBridge(
            onSizeChanged: { columns, rows in
                reportedGrids.append(ReportedGrid(columns: columns, rows: rows))
            },
            onViewportTextChanged: nil,
            onSend: nil,
            onScroll: nil,
            onPaste: nil)
        let phases = TerminalGridReportPhaseRecorder(observing: bridge)
        let stale = InMemoryTerminalViewport(columns: 33, rows: 20)

        bridge.beginSizeReportDeferral()
        await withCheckedContinuation { continuation in
            bridge.onViewport = { _ in continuation.resume() }
            bridge.resize(stale)
        }
        bridge.onViewport = nil
        bridge.provideAuthoritativeDeferredSize(columns: 33, rows: 14)
        bridge.finishSizeReportDeferral()
        let forwarded = try await phases.thawedGrid()
        #expect(forwarded == TerminalGridSize(columns: 33, rows: 14))
        #expect(reportedGrids == [ReportedGrid(columns: 33, rows: 14)])
    }

    /// A freeze can thaw having learned no grid at all — nothing measured the
    /// surface while it held. That is a lifecycle outcome, not silence: the
    /// Host is told nothing and the next ordinary report speaks for it. The
    /// thaw has to say so, because a caller watching resize reports alone
    /// cannot tell it from a freeze that never ended (#263).
    @MainActor
    @Test func aThawWithNothingMeasuredForwardsNoGridAndSaysSo() async throws {
        var reportedGrids: [ReportedGrid] = []
        let bridge = TerminalSessionCallbackBridge(
            onSizeChanged: { columns, rows in
                reportedGrids.append(ReportedGrid(columns: columns, rows: rows))
            },
            onViewportTextChanged: nil,
            onSend: nil,
            onScroll: nil,
            onPaste: nil)
        let phases = TerminalGridReportPhaseRecorder(observing: bridge)

        bridge.beginSizeReportDeferral()
        #expect(bridge.gridReportPhase == .deferring)
        bridge.finishSizeReportDeferral()

        let forwarded = try await phases.thawedGrid()
        #expect(forwarded == nil)
        #expect(bridge.gridReportPhase == .live)
        #expect(reportedGrids.isEmpty)

        // Live again: the report that arrives next is the Host's first.
        await withCheckedContinuation { continuation in
            bridge.onViewport = { _ in continuation.resume() }
            bridge.resize(InMemoryTerminalViewport(columns: 33, rows: 14))
        }
        #expect(reportedGrids == [ReportedGrid(columns: 33, rows: 14)])
    }

    /// A cancelled freeze forwards nothing: there was no settled grid, only a
    /// handoff that stopped happening.
    @MainActor
    @Test func aCancelledFreezeForwardsNoGrid() async throws {
        var reportedGrids: [ReportedGrid] = []
        let bridge = TerminalSessionCallbackBridge(
            onSizeChanged: { columns, rows in
                reportedGrids.append(ReportedGrid(columns: columns, rows: rows))
            },
            onViewportTextChanged: nil,
            onSend: nil,
            onScroll: nil,
            onPaste: nil)
        let phases = TerminalGridReportPhaseRecorder(observing: bridge)

        bridge.beginSizeReportDeferral()
        bridge.provideAuthoritativeDeferredSize(columns: 33, rows: 14)
        bridge.cancelSizeReportDeferral()

        let forwarded = try await phases.thawedGrid()
        #expect(forwarded == nil)
        #expect(reportedGrids.isEmpty)
    }

    /// The barrier every freeze assertion here rests on, held to its own
    /// contract.
    ///
    /// A transition can land in the gap between "has it happened yet?" and
    /// "wake me when it does". `onWaitAboutToRegister` *is* that gap: the
    /// recorder calls it after the wait has searched its history and before
    /// the wait's waiter exists, so this thaw is published there by call
    /// position and not by which job an executor happens to run first.
    ///
    /// A recorder that answers the two questions in separate jobs has, by
    /// construction, registered nothing when this runs — `record` buffers the
    /// thaw against a waiter that does not exist — and never reads the buffer
    /// again from behind its registration. That recorder waits the thaw out
    /// to its deadline and reports a freeze that thawed correctly as a
    /// timeout, which is the failure this whole barrier exists to end.
    @MainActor
    @Test func aThawPublishedAsTheWaitBeginsIsStillClaimed() async throws {
        var reportedGrids: [ReportedGrid] = []
        let bridge = TerminalSessionCallbackBridge(
            onSizeChanged: { columns, rows in
                reportedGrids.append(ReportedGrid(columns: columns, rows: rows))
            },
            onViewportTextChanged: nil,
            onSend: nil,
            onScroll: nil,
            onPaste: nil)
        let phases = TerminalGridReportPhaseRecorder(observing: bridge)

        bridge.beginSizeReportDeferral()
        bridge.provideAuthoritativeDeferredSize(columns: 33, rows: 14)
        phases.onWaitAboutToRegister = { bridge.finishSizeReportDeferral() }

        // The thaw is already history by the time this wait can suspend, and
        // the wait still has to come back with it rather than with a deadline.
        let forwarded = try await phases.thawedGrid()
        #expect(forwarded == TerminalGridSize(columns: 33, rows: 14))
        #expect(bridge.gridReportPhase == .live)
        #expect(reportedGrids == [ReportedGrid(columns: 33, rows: 14)])
    }

    @Test func attachOutputPumpWithholdsStartupChatterUntilTheHandshake() async throws {
        let chatter = Data("ssh rc startup chatter\r\n".utf8)
        let terminalFrame = Data("TUI".utf8)
        let channel = FakeAttachPTYChannel(
            reads: [chatter, AttachBootstrapHandshake.marker + terminalFrame, nil])
        let input = TerminalAttachInputQueue()
        let source = HeelerSSHAttachOutputGate.makeStream()

        let cleanEnd = try await HeelerSSHTransport.runAttachPumps(
            channel: channel,
            input: input,
            output: source.gate,
            requestTimeout: .seconds(1),
            dropsStartupProbe: true)
        source.gate.finish()

        var iterator = source.output.makeAsyncIterator()
        #expect(cleanEnd)
        #expect(try await iterator.next() == terminalFrame)
        #expect(try await iterator.next() == nil)
    }

    @Test func explicitEndDiscardsUnreadAndLaterLibSSH2Output() async throws {
        let source = HeelerSSHAttachOutputGate.makeStream()
        var iterator = source.output.makeAsyncIterator()

        source.gate.yield(Data("before-end".utf8))
        source.gate.beginExplicitEnd()
        source.gate.yield(Data("after-end".utf8))
        source.gate.finish()

        #expect(try await iterator.next() == nil)
    }

    @Test func cleanLibSSH2ExitDrainsAcceptedOutputBeforeFinishing() async throws {
        let source = HeelerSSHAttachOutputGate.makeStream()
        var iterator = source.output.makeAsyncIterator()
        let first = Data("first".utf8)
        let second = Data("second".utf8)

        source.gate.yield(first)
        source.gate.yield(second)
        source.gate.finish()

        var drained = Data()
        while let chunk = try await iterator.next() {
            drained.append(chunk)
        }
        #expect(drained == first + second)
    }

    /// How an Attach output consumer finished, flattened so one `#expect`
    /// can separate "refused", "handed an ended stream", and "still hanging".
    private enum AttachConsumerOutcome: Equatable, Sendable {
        case drained([Data])
        case failed(String)
    }

    /// A second concurrent reader of one Attach session is a mistake in the
    /// UI layer — a departing SwiftUI iterator that outlived its view is the
    /// shape this app already shipped once (#97) — and killing the process
    /// over it is worse than the mistake (#137). The extra reader is refused
    /// where it stands, and the legitimate reader carries on.
    @Test(.timeLimit(.minutes(1)))
    func aSecondAttachOutputConsumerIsRefusedAndLeavesTheFirstRunning() async throws {
        let source = HeelerSSHAttachOutputGate.makeStream()
        let gate = source.gate
        let stream = source.output

        let first = Task { () -> AttachConsumerOutcome in
            var seen: [Data] = []
            do {
                for try await bytes in stream { seen.append(bytes) }
                return .drained(seen)
            } catch {
                return .failed(String(describing: error))
            }
        }
        let parked = await Self.waitForParkedConsumer(gate)
        #expect(parked, "the first consumer never parked on the gate")

        let second = Task { () -> AttachConsumerOutcome in
            var iterator = stream.makeAsyncIterator()
            do {
                guard let bytes = try await iterator.next() else { return .drained([]) }
                return .drained([bytes])
            } catch {
                return .failed(String(describing: error))
            }
        }
        let refusal = await Self.outcome(of: second)
        #expect(
            refusal == .failed(String(describing: TransportError.terminalChannelAlreadyOpen)),
            """
            the extra consumer must be refused, not trapped, ended, or left \
            hanging: \(String(describing: refusal))
            """)

        // Refusing it must leave the first consumer's registration alone:
        // it is still parked, and everything sent afterwards reaches it.
        #expect(
            gate.hasParkedConsumerForTesting,
            "refusing the extra consumer cleared the first consumer's waiter")
        let afterRefusal = Data("after-the-refusal".utf8)
        let stillFlowing = Data("still-flowing".utf8)
        gate.yield(afterRefusal)
        gate.yield(stillFlowing)
        gate.finish()
        let served = await Self.outcome(of: first)
        #expect(
            served == .drained([afterRefusal, stillFlowing]),
            """
            the first consumer must keep receiving output unaffected: \
            \(String(describing: served))
            """)
    }

    /// Polls until a consumer is registered on the gate, so the test enters
    /// the double-consumer window deterministically rather than by sleeping.
    private static func waitForParkedConsumer(
        _ gate: HeelerSSHAttachOutputGate,
        within limit: Duration = .seconds(5)
    ) async -> Bool {
        let deadline = ContinuousClock.now + limit
        while ContinuousClock.now < deadline {
            if gate.hasParkedConsumerForTesting { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
    }

    /// Awaits a consumer under a deadline and reports `nil` when it never
    /// settles. A bare `await task.value` would let a mutation that parks a
    /// consumer forever wedge the whole run instead of failing this test.
    private static func outcome(
        of task: Task<AttachConsumerOutcome, Never>,
        within limit: Duration = .seconds(5)
    ) async -> AttachConsumerOutcome? {
        let settled = Mutex<AttachConsumerOutcome?>(nil)
        let recorder = Task {
            let value = await task.value
            settled.withLock { $0 = value }
        }
        defer { recorder.cancel() }
        let deadline = ContinuousClock.now + limit
        while ContinuousClock.now < deadline {
            if let value = settled.withLock({ $0 }) { return value }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return nil
    }

    /// An acknowledged write answers when the writer has written it, in the
    /// order of everything else in the queue.
    @Test func anAcknowledgedWriteReturnsOnceWrittenAndInOrder() async throws {
        let input = TerminalAttachInputQueue()
        let (written, onWrite) = AsyncStream.makeStream(of: Data.self)
        let (releases, release) = AsyncStream.makeStream(of: Void.self)
        let pump = Task {
            var nextRelease = releases.makeAsyncIterator()
            try await input.pump(
                write: { data in
                    onWrite.yield(data)
                    await nextRelease.next()
                },
                resize: { _, _ in })
        }
        defer { pump.cancel() }

        input.send(Data("a".utf8))
        let acknowledged = Task { try await input.sendAcknowledged(Data("b".utf8)) }
        var seen = written.makeAsyncIterator()
        #expect(await seen.next() == Data("a".utf8))
        release.yield()
        #expect(await seen.next() == Data("b".utf8))
        release.yield()
        try await acknowledged.value
        input.finish()
    }

    @Test func anAcknowledgedWriteThrowsWhatTheWriterThrew() async {
        let input = TerminalAttachInputQueue()
        let pump = Task {
            try await input.pump(
                write: { _ in throw TransportError.coreMutationOutcomeUnknown }, resize: { _, _ in })
        }
        defer { pump.cancel() }
        await #expect(throws: TransportError.coreMutationOutcomeUnknown) {
            try await input.sendAcknowledged(Data("a".utf8))
        }
    }

    @Test func reliableInputDiscardsPendingScrollMomentum() async {
        let input = TerminalAttachInputQueue()
        let scroll = Data("scroll".utf8)
        let key = Data("x".utf8)

        input.scroll(scroll, rows: 60)
        input.send(key)

        #expect(await input.next() == .keystrokes(key))
        input.finish()
        #expect(await input.next() == nil)
    }

    @Test func scrollBacklogIsBoundedAndWrittenInSmallBatches() async {
        let input = TerminalAttachInputQueue()
        let sequence = Data("wheel".utf8)
        let batch = sequence + sequence + sequence

        input.scroll(sequence, rows: 60)

        for _ in 0..<4 {
            #expect(await input.next() == .scroll(batch))
        }
        input.finish()
        #expect(await input.next() == nil)
    }

    @Test func responderGateRefusesGhosttysTouchDrivenChanges() {
        var gate = TerminalKeyboardResponderGate()
        gate.beginUserDrivenChange(wantsKeyboard: true)
        gate.endUserDrivenChange()

        gate.directTouchesBegan(1)
        #expect(!gate.mayBecomeFirstResponder)
        #expect(!gate.mayResignFirstResponder)

        gate.directTouchesEnded(1)
        #expect(gate.mayBecomeFirstResponder)
        #expect(gate.mayResignFirstResponder)
    }

    @Test func keyboardTapTargetCoversOnlyTheCurrentInputRow() {
        let bounds = CGRect(x: 0, y: 0, width: 390, height: 720)
        let region = TerminalKeyboardTapTarget.region(
            caretRect: CGRect(x: 72, y: 650, width: 9, height: 20),
            in: bounds)

        #expect(region == CGRect(x: 0, y: 638, width: 390, height: 44))
        #expect(region.contains(CGPoint(x: 20, y: 660)))
        #expect(!region.contains(CGPoint(x: 20, y: 500)))
    }

    /// A dismissal is the case that has to be exact, so it does not wait on
    /// anything: SwiftUI's own avoidance retracted in two stages, the second
    /// landing a third of a second after the keyboard had gone, which cost the
    /// terminal a second reflow, a second PTY resize, and a visibly late TUI
    /// redraw.
    @MainActor
    @Test func aDismissalDropsTheKeyboardInsetInOneStep() async throws {
        let center = NotificationCenter()
        let inset = TerminalKeyboardInset(notificationCenter: center) { _ in 402 }

        center.post(
            name: UIResponder.keyboardWillShowNotification, object: nil,
            userInfo: [UIResponder.keyboardFrameEndUserInfoKey: CGRect(
                x: 0, y: 554, width: 440, height: 436)])
        // Past the presentation's coalescing window, however slow the runner.
        try #require(await Self.eventually { inset.height == 402 })
        #expect(inset.lastPresentedHeight == 402)

        center.post(name: UIResponder.keyboardWillHideNotification, object: nil)
        #expect(inset.height == 0)
        #expect(inset.lastPresentedHeight == 402)
    }

    /// Focusing the Composer with a hardware keyboard attached, as the iPad
    /// simulator publishes it: a zero-height frame at the bottom edge, then
    /// will-hide, confirmed.
    @MainActor
    private static func focusWithHardwareKeyboard(
        _ inset: TerminalKeyboardInset, center: NotificationCenter, clock: ManualClock
    ) async throws {
        center.post(
            name: UIResponder.keyboardWillChangeFrameNotification, object: nil,
            userInfo: [UIResponder.keyboardFrameEndUserInfoKey: CGRect(
                x: 0, y: 1376, width: 1032, height: 0)])
        center.post(name: UIResponder.keyboardWillHideNotification, object: nil)
        #expect(inset.height == 0)
        try #require(await clock.pass(TerminalKeyboardInset.dismissalConfirmationDelay))
        try #require(await eventually { inset.isSoftwareKeyboardDismissed })
        #expect(systemContentInset(inset) == 0)
    }

    /// `coveredHeight(of:in:)` for a full-screen portrait iPad Pro 13-inch
    /// window: 1032 x 1376 pt with a 20 pt bottom safe area.
    @MainActor
    private static func iPadProPortraitCoverage(_ frame: CGRect) -> CGFloat? {
        let window = CGRect(x: 0, y: 0, width: 1032, height: 1376)
        return TerminalKeyboardInset.insetHeight(
            covered: window.intersection(frame).height, bottomSafeArea: 20)
    }

    @MainActor
    private static func presentThenHide(
        _ inset: TerminalKeyboardInset, center: NotificationCenter, clock: ManualClock
    ) async throws {
        try await present(
            CGRect(x: 0, y: 973, width: 1032, height: 403), on: center, clock: clock)
        try #require(await eventually { inset.height == 383 })
        center.post(name: UIResponder.keyboardWillHideNotification, object: nil)
        #expect(inset.height == 0)
        #expect(inset.isConfirmingDismissal)
    }

    /// A terminal destination's own handoff timeout, which the Agent passes
    /// on when the terminal accepts.
    private static let terminalLeash = HeelerTerminalView.keyboardTransitionFallbackDelay

    /// An inset whose timers all wait on `clock`, so only the test moves
    /// time: a deadline it does not pass never fires, however slow the
    /// runner.
    @MainActor
    private static func makeInset(
        center: NotificationCenter,
        clock: ManualClock,
        measure: @escaping @MainActor (CGRect) -> CGFloat?,
        measureWindowKeyboard: (@MainActor () -> CGFloat?)? = nil
    ) -> TerminalKeyboardInset {
        TerminalKeyboardInset(
            notificationCenter: center,
            measure: measure,
            measureWindowKeyboard: measureWindowKeyboard,
            sleep: clock.parkedSleep(for:),
            handoffSleep: clock.parkedSleep(for:))
    }

    /// Presents a keyboard ending at `frame` and passes the presentation's
    /// coalesce. The height lands once the inset's timer runs.
    @MainActor
    private static func present(
        _ frame: CGRect, on center: NotificationCenter, clock: ManualClock
    ) async throws {
        center.post(
            name: UIResponder.keyboardWillShowNotification, object: nil,
            userInfo: [UIResponder.keyboardFrameEndUserInfoKey: frame])
        try #require(await clock.pass(TerminalKeyboardInset.coalesceDelay))
    }

    @MainActor
    private static func systemContentInset(_ inset: TerminalKeyboardInset) -> CGFloat {
        AgentComposerKeyboardLayout(
            currentHeight: inset.height,
            lastPresentedHeight: inset.lastPresentedHeight,
            presentation: .system,
            softwareKeyboardDismissed: inset.isSoftwareKeyboardDismissed
        ).contentInset
    }

    /// Polls instead of sleeping a fixed time, so a loaded runner cannot
    /// outlast a hard-coded margin.
    @MainActor
    private static func eventually(
        timeout: Duration = .seconds(5),
        _ condition: @MainActor () -> Bool
    ) async -> Bool {
        var budget = PollBudget(timeout)
        while budget.hasTimeLeft {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
            budget.charge()
        }
        return condition()
    }

    /// Moving a visible system keyboard between Composer and Direct Input can
    /// emit a transient hide followed by a smaller frame. Neither may move the
    /// app-owned chrome before the destination responder settles.
    @MainActor
    @Test func responderHandoffKeepsTheKeyboardInsetAtItsSettledHeight() async throws {
        let center = NotificationCenter()
        let inset = TerminalKeyboardInset(notificationCenter: center) { frame in
            frame.height == 436 ? 402 : 365
        }
        let completeFrame = CGRect(x: 0, y: 554, width: 440, height: 436)
        let transientFrame = CGRect(x: 0, y: 591, width: 440, height: 399)

        center.post(
            name: UIResponder.keyboardWillShowNotification, object: nil,
            userInfo: [UIResponder.keyboardFrameEndUserInfoKey: completeFrame])
        try #require(await Self.eventually { inset.height == 402 })

        let handoffID = inset.beginResponderHandoff()
        center.post(name: UIResponder.keyboardWillHideNotification, object: nil)
        center.post(
            name: UIResponder.keyboardWillChangeFrameNotification, object: nil,
            userInfo: [UIResponder.keyboardFrameEndUserInfoKey: transientFrame])

        #expect(inset.height == 402)
        #expect(inset.lastPresentedHeight == 402)

        inset.endResponderHandoff(UUID())
        #expect(inset.isHoldingHandoffHeight)
        #expect(inset.height == 402)

        inset.endResponderHandoff(handoffID)
        #expect(!inset.isHoldingHandoffHeight)
        #expect(inset.height == 402)
        #expect(inset.lastPresentedHeight == 402)
    }

    /// The keyboard can change height inside the freeze (the Composer's
    /// candidate bar going or coming, #629), and a destination that accepted
    /// can still be lost before it settles. The frame that changed it was
    /// discarded while holding, so the fallback adopts the keyboard the
    /// window measures, as the destination's settle would have.
    @MainActor
    @Test(arguments: ["destination watchdog", "owner fallback"])
    func aFallbackAdoptsTheKeyboardTheWindowMeasures(fallback: String) async throws {
        let center = NotificationCenter()
        // Composer to Direct Input drops the candidate bar; the way back
        // raises it.
        let (frozen, measured): (CGFloat, CGFloat) =
            fallback == "owner fallback" ? (267, 294) : (294, 267)
        let clock = ManualClock()
        let inset = Self.makeInset(center: center, clock: clock) { _ in frozen }
        try await Self.present(
            CGRect(x: 0, y: 546, width: 402, height: 328), on: center, clock: clock)
        try #require(await Self.eventually { inset.height == frozen })

        var expiredID: UUID?
        let handoffID: UUID
        let guardDelay: Duration
        if fallback == "owner fallback" {
            handoffID = inset.beginResponderHandoff(currentHeight: { measured }) {
                expiredID = $0
            }
            inset.acceptResponderHandoff(handoffID)
            guardDelay = TerminalKeyboardInset.responderHandoffFallbackDelay
        } else {
            handoffID = inset.beginDestinationOwnedResponderHandoff(
                currentHeight: { measured }
            ) { expiredID = $0 }
            inset.acceptResponderHandoff(handoffID, destinationTimeout: Self.terminalLeash)
            guardDelay = Self.terminalLeash + TerminalKeyboardInset.destinationResponderHandoffGrace
        }
        try #require(await clock.pass(guardDelay))
        try #require(await Self.eventually { expiredID == handoffID })

        #expect(!inset.isHoldingHandoffHeight)
        try #require(await Self.eventually { inset.height == measured })
        #expect(inset.lastPresentedHeight == measured)
        #expect(!inset.isSoftwareKeyboardDismissed)
    }

    @Test func terminalModeTrackerHandlesSplitAndRepeatedModeChanges() {
        var tracker = TerminalModeTracker()
        tracker.receive(Data([0x1B, 0x5B]))
        tracker.receive(Data([0x3F, 0x31, 0x68]))
        #expect(tracker.usesApplicationCursorKeys)

        tracker.receive(Data("noise\u{1B}[?1lmore\u{1B}[?1h".utf8))
        #expect(tracker.usesApplicationCursorKeys)

        tracker.receive(Data("\u{1B}[?1l".utf8))
        #expect(!tracker.usesApplicationCursorKeys)
    }

    @Test func terminalModeTrackerEncodesMouseAndAlternateScreenScrolling() {
        var tracker = TerminalModeTracker()
        tracker.receive(Data("\u{1B}[?1049h\u{1B}[?1002;1006h".utf8))

        #expect(tracker.isAlternateScreen)
        #expect(tracker.tracksMouse)
        #expect(tracker.usesSGRMouseEncoding)
        #expect(
            tracker.remoteScrollSequence(
                towardOlderContent: true,
                columns: 80,
                rows: 24)
                == Data("\u{1B}[<64;40;12M".utf8))
        // A pointer aims the report at its own cell.
        #expect(
            tracker.remoteScrollSequence(
                towardOlderContent: false,
                columns: 80,
                rows: 24,
                at: (column: 5, row: 3))
                == Data("\u{1B}[<65;5;3M".utf8))

        tracker.receive(Data("\u{1B}[?1002;1006l".utf8))
        #expect(!tracker.tracksMouse)
        #expect(!tracker.usesSGRMouseEncoding)
        #expect(
            tracker.remoteScrollSequence(
                towardOlderContent: false,
                columns: 80,
                rows: 24)
                == Data([0x1B, 0x5B, 0x42]))

        tracker.receive(Data("\u{1B}[?1049l".utf8))
        #expect(
            tracker.remoteScrollSequence(
                towardOlderContent: true,
                columns: 80,
                rows: 24) == nil)
    }

    @Test func execUsesTheSocketScopeAndTakeoverFlag() throws {
        let command = try HeelerSSHTransport.attachExecCommand(
            attachCommand: "herdr agent attach",
            request: TerminalAttachRequest(
                target: "w1:p1",
                takeover: true,
                cols: 80,
                rows: 24),
            socketPath: "/home/u/.config/herdr/sessions/dev/herdr.sock")

        #expect(
            command == "/bin/sh -c '\(HerdrHostPath.pathExport); "
                + "export HERDR_SOCKET_PATH=\"$2\"; "
                + "printf \"\(AttachBootstrapHandshake.markerPrintfFormat)\"; "
                + "exec herdr agent attach \"$1\" --takeover' attach "
                + "'w1:p1' '/home/u/.config/herdr/sessions/dev/herdr.sock'")
        // An exec request, not a line typed into a shell: no trailing newline.
        #expect(!command.hasSuffix("\n"))
    }

    @Test func attachExit127OnBareHerdrIsAMissingBinary() {
        #expect(
            HeelerSSHTransport.attachChannelFailure(
                exitStatus: 127, attachCommand: "herdr agent attach")
                == .herdrBinaryNotFound)
    }

    private static let endpointSocketPath =
        "/Users/ada/Library/Application Support/Example/herdr/herdr.sock"
    private static let endpointLauncherPath =
        "/Users/ada/Library/Application Support/Example/bin/herdr"

    private func endpointLauncher() throws -> HerdrLauncher {
        try #require(
            HerdrLauncher(
                executablePath: Self.endpointLauncherPath,
                socketPath: Self.endpointSocketPath))
    }

    /// An old herdr earlier on the SSH PATH draws its frame, leaves the
    /// alternate screen, prints why it lost the server, and exits 1. The
    /// failure quotes that line, and the terminal still got every byte (#431).
    @Test func attachPumpsQuoteHerdrsLastLineOnANonzeroExit() async throws {
        let frame = Data("\u{1B}[?1049h\u{1B}[2Jsecret frame".utf8)
        let farewell = Data(
            "\u{1B}[?1049l\u{1B}[31mherdr: lost connection to server: server closed connection\u{1B}[0m\r\n"
                .utf8)
        let channel = FakeAttachPTYChannel(
            reads: [AttachBootstrapHandshake.marker + frame, farewell, nil],
            remoteExitStatus: 1)
        let input = TerminalAttachInputQueue()
        let source = HeelerSSHAttachOutputGate.makeStream()

        var thrown: (any Error)?
        do {
            _ = try await HeelerSSHTransport.runAttachPumps(
                channel: channel,
                input: input,
                output: source.gate,
                requestTimeout: .seconds(1),
                dropsStartupProbe: true)
            Issue.record("exit 1 should fail the attach pumps")
        } catch {
            thrown = error
        }
        source.gate.finish()

        let error = try #require(thrown)
        let expected = "herdr: lost connection to server: server closed connection"
        guard case .remoteExit(1, let output)? = error as? HeelerSSHAttachPumpError else {
            Issue.record("unexpected pump failure: \(error)")
            return
        }
        #expect(output == expected)
        #expect(
            HeelerSSHTransport.attachFailure(error, attachCommand: "herdr agent attach")
                == .attachExited(status: 1, output: expected))
        var iterator = source.output.makeAsyncIterator()
        var drained = Data()
        while let chunk = try await iterator.next() {
            drained.append(chunk)
        }
        #expect(drained == frame + farewell)
    }

    @Test func gateMatchesAHandshakeSplitAcrossChunks() {
        var gate = AttachBootstrapGate()
        let marker = AttachBootstrapHandshake.marker
        for index in 1..<marker.count {
            var split = AttachBootstrapGate()
            #expect(split.admit(Data(marker.prefix(index))).isEmpty)
            #expect(split.admit(Data(marker.suffix(from: index)) + Data("go".utf8))
                == Data("go".utf8))
        }
        // And byte by byte, the worst case a slow link can produce.
        for byte in marker {
            #expect(gate.admit(Data([byte])).isEmpty)
        }
        #expect(gate.isOpen)
    }

    /// herdr 0.9.4's direct attach probes the terminal 138 bytes after the
    /// marker and types an answer that comes back late into the Pane (#451).
    /// The probe never reaches the terminal, however the reads split it, and
    /// nothing else changes: what is left is herdr 0.9.3's preamble, byte for
    /// byte.
    @Test func herdr094sStartupProbeNeverReachesTheTerminal() async throws {
        typealias Output = HerdrAttachOutput
        let marker = AttachBootstrapHandshake.marker
        var deliveries = Self.deliveries(of: marker + Output.herdr094)
        // How herdr 0.9.4's preamble arrived in the recordings: the probe at
        // the end of a read, and the probe alone.
        deliveries.append(
            Delivery(
                name: "recorded reads, probe last",
                reads: [
                    marker, Output.mouseReset, Output.alternateScreen,
                    Data([Output.mouseReset, Output.colorSchemeReportsOff, Output.probe].joined()),
                    Output.mouseReset + Output.inputModes, Output.firstFrame,
                ]))
        deliveries.append(
            Delivery(
                name: "recorded reads, probe alone",
                reads: [
                    marker, Output.mouseReset, Output.alternateScreen,
                    Output.mouseReset + Output.colorSchemeReportsOff, Output.probe,
                    Output.mouseReset + Output.inputModes, Output.firstFrame,
                ]))

        try await expectEveryDelivery(deliveries, yields: Output.herdr093, dropsStartupProbe: true)
    }

    /// One way a channel can hand over a stream, named for failure messages.
    private struct Delivery {
        let name: String
        let reads: [Data]
    }

    /// `stream` in one read, at every two-way split, and byte by byte.
    private static func deliveries(of stream: Data) -> [Delivery] {
        var deliveries = [Delivery(name: "whole", reads: [stream])]
        for cut in 1..<stream.count {
            deliveries.append(
                Delivery(
                    name: "split at \(cut)",
                    reads: [Data(stream.prefix(cut)), Data(stream.suffix(from: cut))]))
        }
        deliveries.append(Delivery(name: "byte by byte", reads: stream.map { Data([$0]) }))
        return deliveries
    }

    /// Expects the terminal to get `expected` from every delivery, and names
    /// the first deliveries that differ.
    private func expectEveryDelivery(
        _ deliveries: [Delivery], yields expected: Data, dropsStartupProbe: Bool,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        var mismatches: [String] = []
        for delivery in deliveries {
            let output = try await terminalBytes(
                from: delivery.reads, dropsStartupProbe: dropsStartupProbe)
            if output != expected { mismatches.append(delivery.name) }
        }
        #expect(
            mismatches == [], "\(mismatches.count) of \(deliveries.count): \(mismatches.prefix(3))",
            sourceLocation: sourceLocation)
    }

    /// Every byte the terminal is handed when the attach output arrives as
    /// `reads` and the attach then ends cleanly.
    private func terminalBytes(from reads: [Data], dropsStartupProbe: Bool) async throws -> Data {
        let channel = FakeAttachPTYChannel(reads: reads.map(Optional.some) + [nil])
        let source = HeelerSSHAttachOutputGate.makeStream()
        let cleanEnd = try await HeelerSSHTransport.runAttachPumps(
            channel: channel,
            input: TerminalAttachInputQueue(),
            output: source.gate,
            requestTimeout: .seconds(1),
            dropsStartupProbe: dropsStartupProbe)
        source.gate.finish()
        #expect(cleanEnd)
        return try await Self.joined(source.output)
    }

    /// Everything a finished output stream carried.
    private static func joined(_ output: AsyncThrowingStream<Data, any Error>) async throws -> Data {
        var bytes = Data()
        for try await chunk in output {
            bytes.append(chunk)
        }
        return bytes
    }

    /// herdr 0.9.4's preamble up to where its probe starts, then the client
    /// shell's longer probe without its last byte: the 15 bytes the filter
    /// holds back, left at the end.
    private static let sessionEndingInAPartialProbe =
        HerdrAttachOutput.mouseReset + HerdrAttachOutput.alternateScreen
        + HerdrAttachOutput.mouseReset + HerdrAttachOutput.colorSchemeReportsOff
        + HerdrAttachOutput.clientShellProbe.dropLast()

}

private actor FakeAttachPTYChannel: HeelerSSHAttachChannel {
    private var reads: [Data?]
    private let writeError: (any Error & Sendable)?
    private let readError: (any Error & Sendable)?
    private let blockAfterReads: Bool
    private let remoteExitStatus: Int32
    private var didReadFirst = false
    private var firstReadWaiters: [CheckedContinuation<Void, Never>] = []

    init(
        reads: [Data?],
        writeError: (any Error & Sendable)? = nil,
        readError: (any Error & Sendable)? = nil,
        blockAfterReads: Bool = false,
        remoteExitStatus: Int32 = 0
    ) {
        self.reads = reads
        self.writeError = writeError
        self.readError = readError
        self.blockAfterReads = blockAfterReads
        self.remoteExitStatus = remoteExitStatus
    }

    func write(_: Data, timeout _: Duration) async throws {
        if let writeError { throw writeError }
    }

    func read(maximumBytes _: Int, timeout _: Duration) async throws -> Data? {
        guard !reads.isEmpty else {
            if let readError { throw readError }
            if blockAfterReads {
                try await Task.sleep(for: .seconds(60))
            }
            return nil
        }
        let bytes = reads.removeFirst()
        if !didReadFirst {
            didReadFirst = true
            let waiters = firstReadWaiters
            firstReadWaiters.removeAll(keepingCapacity: false)
            for waiter in waiters { waiter.resume() }
        }
        return bytes
    }

    func resize(columns _: Int, rows _: Int, timeout _: Duration) async throws {}

    func exitStatus(timeout _: Duration) async throws -> Int32 { remoteExitStatus }

    func waitUntilFirstRead() async {
        guard !didReadFirst else { return }
        await withCheckedContinuation { continuation in
            firstReadWaiters.append(continuation)
        }
    }
}

/// herdr's direct-attach output after Heeler's bootstrap marker (#451). The
/// preambles match recordings made through Heeler's attach command against
/// isolated servers, herdr 0.9.4's `terminal attach` and `agent attach` and
/// herdr 0.9.3's `terminal attach`, byte for byte up to the first frame's
/// text, which is made up.
private enum HerdrAttachOutput {
    /// Every mouse mode off. herdr writes it three times on the way in.
    static let mouseReset = Data(
        ("\u{1B}[?1006l\u{1B}[?1016l\u{1B}[?1015l\u{1B}[?1005l"
            + "\u{1B}[?1003l\u{1B}[?1002l\u{1B}[?1000l\u{1B}[?9l").utf8)
    static let alternateScreen = Data("\u{1B}[?1049h".utf8)
    static let colorSchemeReportsOff = Data("\u{1B}[?2031l".utf8)
    /// herdr 0.9.4's startup probe: a DECRQM for SGR pixel mouse, then DA1.
    static let probe = Data("\u{1B}[?1016$p\u{1B}[c".utf8)
    /// The probe of herdr's client shell, which also queries the kitty
    /// keyboard flags.
    static let clientShellProbe = Data("\u{1B}[?1016$p\u{1B}[?u\u{1B}[c".utf8)
    /// Mouse capture and bracketed paste on, line wrap off.
    static let inputModes = Data(
        ("\u{1B}[?1000h\u{1B}[?1002h\u{1B}[?1003h\u{1B}[?1015h\u{1B}[?1006h"
            + "\u{1B}[?2004h\u{1B}[?7l").utf8)
    /// A synchronized update that hides the cursor, closes any hyperlink,
    /// clears the screen, homes the cursor and resets the colours, then text.
    static let firstFrame = Data(
        ("\u{1B}[?2026h\u{1B}[?25l\u{1B}]8;;\u{1B}\\\u{1B}[2J\u{1B}[1;1H"
            + "\u{1B}[0;39;49mframe text").utf8)

    /// herdr 0.9.4. The probe starts 138 bytes in.
    static let herdr094 = Data(
        [
            mouseReset, alternateScreen, mouseReset, colorSchemeReportsOff, probe,
            mouseReset, inputModes, firstFrame,
        ].joined())
    /// herdr 0.9.3 writes the same preamble without the probe.
    static let herdr093 = Data(
        [
            mouseReset, alternateScreen, mouseReset, colorSchemeReportsOff,
            mouseReset, inputModes, firstFrame,
        ].joined())

    /// herdr 0.9.4's `terminal attach` when the server closes the connection
    /// during the handshake, recorded against a stand-in server: the setup
    /// and probe come first, then the terminal is restored and herdr exits 1
    /// with the error below.
    static let herdr094LostServer = Data(
        [
            mouseReset, alternateScreen, mouseReset, colorSchemeReportsOff, probe,
            mouseReset, inputModes, restore, lostServer,
        ].joined())
    /// `herdr094LostServer` as the terminal gets it: everything but the
    /// probe.
    static let herdr094LostServerWithoutProbe = Data(
        [
            mouseReset, alternateScreen, mouseReset, colorSchemeReportsOff,
            mouseReset, inputModes, restore, lostServer,
        ].joined())
    /// Line wrap on, focus reports and bracketed paste off, every mouse mode
    /// off, the main screen back, the cursor shown and its shape reset.
    private static let restore = Data(
        [
            Data("\u{1B}[?7h\u{1B}[?1004l\u{1B}[?2004l".utf8),
            mouseReset,
            Data("\u{1B}[?1006l\u{1B}[?1015l\u{1B}[?1003l\u{1B}[?1002l\u{1B}[?1000l".utf8),
            Data("\u{1B}[?1049l\u{1B}[?25h\u{1B}[0 q".utf8),
        ].joined())
    private static let lostServer = Data(
        (#"Error: Custom { kind: Other, error: "lost connection to server: server closed connection" }"#
            + "\r\n").utf8)
}
