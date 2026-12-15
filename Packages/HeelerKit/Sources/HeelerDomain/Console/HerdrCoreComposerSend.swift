import Foundation
import HeelerCore
import HeelerChatCore
import HeelerTransport

/// Where a herdr-core Send types: the Attach the user is viewing, or for Chat a
/// viewer of its own (ADR 0035).
@MainActor
package protocol HerdrCoreTypingSeat: AnyObject, Sendable {
    /// The program's modes, as this seat's output has left them.
    var modes: TerminalModeTracker { get }
    /// Returns once the bytes have left. `coreMutationOutcomeUnknown` says they may
    /// have; anything else says they never did.
    func write(_ data: Data) async throws
    func recordSubmitted(_ text: String)
    func leave()
}

/// The Agent holding a core Terminal before anything is typed into it.
package struct HerdrCoreAgentHolder {
    package enum Problem: Error {
        /// The Terminal finished: its program ended, and nothing holds it.
        case ended
        case agentLeft
        case notSampledYet
        case noAnswer
    }

    package let record: HerdrCoreTerminalRecord
    package let agent: HerdrCoreAgent
    package let foreground: HerdrCoreForeground

    /// A record with no sample yet gets one read: nothing has left, so an
    /// unanswered one is safe.
    @MainActor
    package static func current(
        at address: String, in projection: HerdrCoreConsoleProjection, clock: BlockedCardClock
    ) async -> Result<HerdrCoreAgentHolder, Problem> {
        var record = projection.terminalRecord(at: address)
        if record?.foreground == nil {
            do {
                record = try await AsyncDeadline.run(for: HerdrCoreComposerSend.stepTimeout, sleep: clock.sleep) {
                    try await projection.readTerminalRecord(at: address)
                }
            } catch where HerdrCoreComposerSend.saysProgramEnded(error) {
                return .failure(.agentLeft)
            } catch {
                return .failure(.noAnswer)
            }
        }
        if record?.hasFinished == true { return .failure(.ended) }
        guard let record, let agent = HerdrCoreAgentRule.agent(in: record) else { return .failure(.agentLeft) }
        guard let foreground = record.foreground, foreground.pid != nil else { return .failure(.notSampledYet) }
        return .success(HerdrCoreAgentHolder(record: record, agent: agent, foreground: foreground))
    }

    package init(
        record: HerdrCoreTerminalRecord,
        agent: HerdrCoreAgent,
        foreground: HerdrCoreForeground
    ) {
        self.record = record
        self.agent = agent
        self.foreground = foreground
    }
}

/// The Attach the user is viewing, as a Send types into it.
@MainActor
private final class ViewedAttachSeat: HerdrCoreTypingSeat {
    private let attach: AgentAttachStore
    private let session: TerminalInputController.SessionGeneration

    init(_ attach: AgentAttachStore, session: TerminalInputController.SessionGeneration) {
        self.attach = attach
        self.session = session
    }

    var modes: TerminalModeTracker { attach.terminal.modes }

    func write(_ data: Data) async throws {
        try await attach.input.writeAcknowledged(data, generation: session)
    }

    func recordSubmitted(_ text: String) {
        attach.input.recordSubmitted(text, generation: session)
    }

    func leave() {}
}

/// Composer Send on a herdr-core Agent (ADR 0035): the draft goes through the
/// Attach the user is viewing, or from Chat a viewer of its own, in checked steps,
/// so it is submitted only while the same Agent still holds the terminal, and a
/// step nobody answers is never sent again. One Send at a time per Agent: two
/// pastes must not share one submit. A Blocked Agent gets nothing: its dialog
/// would take the paste's Enter, or the next one, as an answer.
@MainActor
package final class HerdrCoreComposerSend: CheckedComposerSend {
    package typealias Outcome = CheckedSendOutcome

    package static let sampleDelay: Duration = .milliseconds(550)
    package static let submitWindow: Duration = .milliseconds(2550)
    package static let stepTimeout: Duration = .seconds(10)
    package static let liveAttachTimeout: Duration = .seconds(10)

    /// The shells checked to drop a pending paste on one Ctrl+C: bash, fish and dash,
    /// and zsh 5.9 on hc-lab (herdr compatibility). Nobody has tried `pwsh`, and Windows
    /// PowerShell was seen doing it with one PSReadLine on one machine, so they say what
    /// any other shell says: if the promise were wrong, the text would still be at the prompt.
    private static let shellsDroppingPasteOnInterrupt: Set<String> = ["bash", "fish", "dash", "zsh"]

    private let address: String
    private let projection: @MainActor () -> HerdrCoreConsoleProjection?
    /// The core this Composer's Agent runs on: an address means another Agent on any other.
    private let corePin: TerminalCorePin
    private let clock: BlockedCardClock
    /// Whether the Host is native Windows, whose foreground cannot show a shell
    /// that outlived its program.
    private let isOnWindows: @MainActor () -> Bool
    private var lastSend: Task<Outcome, Never>?
    /// A Send ended with bytes nobody answered for. They stay queued however long
    /// that takes, so another paste would line up behind them under one submit.
    private var lastSendHasNoAnswer = false

    package init(
        address: String,
        projection: @escaping @MainActor () -> HerdrCoreConsoleProjection?,
        corePin: TerminalCorePin = TerminalCorePin(),
        clock: BlockedCardClock = .live,
        isOnWindows: @escaping @MainActor () -> Bool
    ) {
        self.address = address
        self.projection = projection
        self.corePin = corePin
        self.clock = clock
        self.isOnWindows = isOnWindows
    }

    package func clearUnknownOutcomeLock() {
        lastSendHasNoAnswer = false
    }

    package func send(_ text: String, route: ComposerRoute = .terminal, attach: AgentAttachStore?, verifying: ComposerWriteVerification? = nil) async -> Outcome {
        await enqueue(text, route: route, attach: attach, verifying: verifying, checksDialog: route == .chat)
    }

    package func sendAnyway(_ text: String, attach: AgentAttachStore?) async -> Outcome {
        await enqueue(text, route: .chat, attach: attach, verifying: nil, checksDialog: false)
    }

    private func enqueue(
        _ text: String, route: ComposerRoute, attach: AgentAttachStore?, verifying: ComposerWriteVerification?,
        checksDialog: Bool
    ) async -> Outcome {
        let previous = lastSend
        let send = Task {
            _ = await previous?.value
            let outcome = await SSHOperationContext.withInteractive {
                await self.deliver(text, route: route, attach: attach, verifying: verifying, checksDialog: checksDialog)
            }
            if outcome == .outcomeUnknown { lastSendHasNoAnswer = true }
            return outcome
        }
        lastSend = send
        return await send.value
    }

    // MARK: The steps

    private func deliver(
        _ text: String, route: ComposerRoute, attach: AgentAttachStore?, verifying: ComposerWriteVerification?,
        checksDialog: Bool
    ) async -> Outcome {
        guard let projection = projection() else { return .failed(Self.notConnected) }
        guard projection.admits(corePin) else { return .refused(.inputNotReady(Self.coreGone)) }
        if lastSendHasNoAnswer { return await settleLastSend(in: projection) }

        var viewed: ViewedAttachSeat?
        if route == .terminal {
            guard let attach else { return .failed(Self.notConnected) }
            // A finished Terminal takes no Attach, so waiting for one would only time out.
            if hasEnded(in: projection) { return Self.outcome(of: .ended) }
            guard let session = await liveSession(of: attach) else {
                return hasEnded(in: projection) ? Self.outcome(of: .ended) : .failed(Self.noLiveAttach)
            }
            viewed = ViewedAttachSeat(attach, session: session)
        }

        let held: HerdrCoreAgentHolder
        switch await HerdrCoreAgentHolder.current(at: address, in: projection, clock: clock) {
        case .success(let holder): held = holder
        case .failure(let problem): return Self.outcome(of: problem)
        }
        // The check after the paste would pass with only a prompt left to take Enter.
        if isOnWindows(), !HerdrCoreAgentRule.windowsTerminalEndsWithItsProgram(held.foreground) {
            return .refused(.inputNotReady(Self.shellStaysOpen))
        }
        // Its dialog has the input: a paste may not show, and the next Enter answers.
        // Chat answers with its card; the terminal's tools keyboard answers there.
        if held.agent.status == .blocked {
            return .refused(route == .terminal ? .inputNotReady(Self.answerTheQuestionFirst) : .agentBlocked)
        }

        let seat: any HerdrCoreTypingSeat
        var usedLeasedViewer = false
        var leasedOpenedForHolder: (pid: Int, program: HerdrCoreAgentRule.Program)?
        if let viewed {
            seat = viewed
        } else {
            var leased: HerdrCoreChatViewer?
            if let candidate = HerdrCoreSendLeaseContext.takeViewer(
                for: address, coreID: projection.inventoryCore)
            {
                if candidate.viewer.isAlive {
                    leased = candidate.viewer
                    leasedOpenedForHolder = candidate.openedForHolder
                } else {
                    candidate.viewer.leave()
                }
            }
            if let leased {
                seat = leased
                usedLeasedViewer = true
            } else {
                do {
                    seat = try await projection.chatTyping(at: address).openViewer()
                } catch where Self.saysProgramEnded(error) {
                    return .refused(.inputNotReady(Self.agentLeft))
                } catch {
                    return .failed(Self.noChatViewer)
                }
            }
        }
        defer { seat.leave() }

        if let openedHolder = leasedOpenedForHolder,
            openedHolder.pid != held.foreground.pid
                || openedHolder.program != HerdrCoreAgentRule.program(of: held.record)
        {
            return .refused(.inputNotReady(Self.holderChangedWhileOpening))
        }

        if viewed == nil, !usedLeasedViewer, let change = await changeWhileViewerOpened(from: held, in: projection) {
            return change
        }
        if checksDialog, viewed == nil, !usedLeasedViewer,
            let viewer = seat as? HerdrCoreChatViewer,
            let screen = viewer.paintedScreen,
            let program = Self.chatProgram(of: held.record),
            Self.showsDialog(on: screen, program: program)
        {
            return .refused(.agentBlocked)
        }

        let modes = seat.modes
        guard modes.usesBracketedPaste else { return .refused(.programNotAcceptingPaste) }
        let submitKey = held.record.submit ?? "enter"
        guard TerminalKeyEncoder.encode(submitKey, modes: modes) != nil else {
            return .refused(.inputNotReady(Self.unknownSubmitKey))
        }

        // Waiting for the seat can take seconds.
        guard projection.admits(corePin) else { return .refused(.inputNotReady(Self.coreGone)) }

        // Watching from before the paste: a change while it is on its way counts.
        let (wakes, wake) = AsyncStream.makeStream(of: Wake.self)
        let watch = projection.watchProgram(at: address) { wake.yield(.program($0)) }
        defer {
            projection.endProgramWatch(watch)
            wake.finish()
        }

        if let refusal = await HerdrCoreSendLeaseContext.withoutLease({ await verifying?.refusal() }) {
            return .refused(refusal)
        }
        let pasteStart = clock.now()
        let paste = TerminalBracketedPaste.encode(text, bracketed: true)
        switch await write(paste, on: seat) {
        case .left: break
        case .notLeft: return .failed(Self.notConnected)
        case .unknown: return .outcomeUnknown
        }

        switch await sampleAfterPaste(of: held, wakes: wakes, wake: wake, in: projection) {
        case .holds(let record):
            if HerdrCoreAgentRule.agent(in: record)?.status == .blocked {
                return .refused(.notSubmitted(Self.becameBlocked))
            }
            let submitCheckStart = verifying == nil ? pasteStart : clock.now()
            if let verifying {
                let refusal = await HerdrCoreSendLeaseContext.withoutLease {
                    await HerdrCoreFreshTerminalContext.withRecord(record) {
                        await verifying.refusal(staged: text)
                    }
                }
                if let refusal { return .refused(refusal) }
            }
            guard clock.now() - submitCheckStart < Self.submitWindow else {
                return .refused(.notSubmitted(Self.windowPassed))
            }
            if checksDialog, let program = Self.chatProgram(of: record) {
                do {
                    let screen = try await HerdrCoreSendLeaseContext.withoutLease {
                        try await projection.chatTyping(at: address).readScreen()
                    }
                    guard clock.now() - submitCheckStart < Self.submitWindow else {
                        return .refused(.notSubmitted(Self.windowPassed))
                    }
                    if Self.showsDialog(on: screen, program: program) {
                        return .refused(.notSubmitted(Self.becameBlocked))
                    }
                } catch {
                    guard clock.now() - submitCheckStart < Self.submitWindow else {
                        return .refused(.notSubmitted(Self.windowPassed))
                    }
                    return .refused(.notSubmitted(Self.submitKeyLost))
                }
            }
            return await submit(submitKey, text: text, on: seat)
        case .changed(let foreground):
            if verifying != nil { return .refused(.notSubmitted(Self.programEnded)) }
            return await giveUp(after: foreground, of: held.record, on: seat)
        case .ended:
            return .refused(.notSubmitted(Self.programEnded))
        case .noAnswer:
            return .outcomeUnknown
        }
    }

    /// Nothing goes while the Host stays silent. Its answer says what was queued has
    /// left, since the writer keeps order, and so that it may be in the Agent's input,
    /// where the next submit would take it along. Only the user can see that, so they
    /// hear it once and the next Send is theirs.
    private func settleLastSend(in projection: HerdrCoreConsoleProjection) async -> Outcome {
        do {
            _ = try await read(in: projection)
        } catch where Self.saysProgramEnded(error) {
            lastSendHasNoAnswer = false
            return .refused(.inputNotReady(Self.agentLeft))
        } catch {
            return .failed(Self.noAnswerBeforePaste)
        }
        lastSendHasNoAnswer = false
        return .refused(.inputNotReady(Self.lastSendMayRemain))
    }

    /// What this link's events left: a finished Terminal never takes input again.
    private func hasEnded(in projection: HerdrCoreConsoleProjection) -> Bool {
        projection.terminalRecord(at: address)?.hasFinished == true
    }

    private static func outcome(of problem: HerdrCoreAgentHolder.Problem) -> Outcome {
        switch problem {
        case .ended: .refused(.inputNotReady(agentEnded))
        case .agentLeft: .refused(.inputNotReady(agentLeft))
        case .notSampledYet: .refused(.inputNotReady(notSampledYet))
        case .noAnswer: .failed(noAnswerBeforePaste)
        }
    }

    /// Opening Chat's viewer can take seconds, and a paste goes only while the same
    /// process holds the foreground and has no dialog up. Why not, or nil to go on.
    private func changeWhileViewerOpened(
        from held: HerdrCoreAgentHolder, in projection: HerdrCoreConsoleProjection
    ) async -> Outcome? {
        switch await HerdrCoreAgentHolder.current(at: address, in: projection, clock: clock) {
        case .failure(let problem):
            return Self.outcome(of: problem)
        case .success(let now):
            guard Self.holdsTheSameProgram(now.foreground, as: held) else {
                return .refused(.inputNotReady(Self.holderChangedWhileOpening))
            }
            return now.agent.status == .blocked ? .refused(.agentBlocked) : nil
        }
    }

    /// Waits, bounded, for an Attach whose first paint is in, so that its modes are
    /// the program's, opening one if none is on its way.
    private func liveSession(
        of attach: AgentAttachStore
    ) async -> TerminalInputController.SessionGeneration? {
        let input = attach.input
        if let painted = input.paintedSession { return painted }
        if input.readySession == nil { attach.openForSend() }
        try? await AsyncDeadline.run(for: Self.liveAttachTimeout, sleep: clock.sleep) {
            await input.untilSessionIsReady()
            await input.untilSessionHasPainted()
        }
        return input.paintedSession
    }

    private enum Write {
        case left
        /// Still on this side, and it never will leave.
        case notLeft
        case unknown
    }

    private func write(_ data: Data, on seat: any HerdrCoreTypingSeat) async -> Write {
        do {
            try await AsyncDeadline.run(for: Self.stepTimeout, sleep: clock.sleep) {
                try await seat.write(data)
            }
            return .left
        } catch AsyncDeadlineError.timedOut, TransportError.coreMutationOutcomeUnknown {
            return .unknown
        } catch {
            return .notLeft
        }
    }

    private func read(in projection: HerdrCoreConsoleProjection) async throws -> HerdrCoreTerminalRecord {
        let address = address
        return try await AsyncDeadline.run(for: Self.stepTimeout, sleep: clock.sleep) {
            try await projection.readTerminalRecord(at: address)
        }
    }

    package static func saysProgramEnded(_ error: any Error) -> Bool {
        guard let refusal = error as? HerdrAPIError else { return false }
        return refusal.code == "finished" || refusal.code == "not_found"
    }

    // MARK: The sample after the paste

    private enum Sample {
        /// The same pid runs the same program, as of this record.
        case holds(HerdrCoreTerminalRecord)
        /// Something else holds the terminal, or nothing the core can name.
        case changed(HerdrCoreForeground?)
        case ended
        case noAnswer
    }

    private enum Wake: Sendable {
        case program(HerdrCoreProgramChange)
        case sampleDelayPassed
        case read(Result<HerdrCoreTerminalRecord, any Error>)
    }

    /// Waits for a foreground sample taken after the paste: the sample delay
    /// followed by a read, which the core answers at least that long after the
    /// paste reached it. An event that shows the Agent gone ends the wait at once.
    /// One that shows it still there says nothing about after the paste: the core
    /// may have sampled it before the paste arrived, and it sends no other until
    /// the foreground changes.
    private func sampleAfterPaste(
        of held: HerdrCoreAgentHolder, wakes: AsyncStream<Wake>, wake: AsyncStream<Wake>.Continuation,
        in projection: HerdrCoreConsoleProjection
    ) async -> Sample {
        let clock = clock
        let timer = Task {
            try? await clock.sleep(Self.sampleDelay)
            wake.yield(.sampleDelayPassed)
        }
        var reading: Task<Void, Never>?
        defer {
            timer.cancel()
            reading?.cancel()
        }

        for await event in wakes {
            switch event {
            case .program(.ended):
                return .ended
            case .program(.sample(let foreground)):
                guard Self.holdsTheSameProgram(foreground, as: held) else { return .changed(foreground) }
            case .sampleDelayPassed:
                reading = Task {
                    do {
                        wake.yield(.read(.success(try await read(in: projection))))
                    } catch {
                        wake.yield(.read(.failure(error)))
                    }
                }
            case .read(.success(let record)):
                if record.hasFinished || record.isRestarting { return .ended }
                guard Self.holdsTheSameProgram(record.foreground, as: held) else {
                    return .changed(record.foreground)
                }
                return .holds(record)
            case .read(.failure(let error)):
                return Self.saysProgramEnded(error) ? .ended : .noAnswer
            }
        }
        return .noAnswer
    }

    /// The same pid is not enough: a shell wrapper can outlive its Agent under
    /// the same pid, and only the program behind it tells them apart.
    private static func holdsTheSameProgram(_ sample: HerdrCoreForeground?, as held: HerdrCoreAgentHolder) -> Bool {
        guard let sample, sample.pid == held.foreground.pid else { return false }
        var now = held.record
        now.foreground = sample
        return HerdrCoreAgentRule.program(of: now) == HerdrCoreAgentRule.program(of: held.record)
    }

    private static func chatProgram(of record: HerdrCoreTerminalRecord) -> ChatProgram? {
        guard case .known(let kind) = HerdrCoreAgentRule.program(of: record) else { return nil }
        return ChatProgram(rawValue: kind)
    }

    private static func showsDialog(on screen: ANSIScreen, program: ChatProgram) -> Bool {
        BlockedDialogParser.parse(screen, program: program) != .none
    }

    // MARK: How it ends

    private func submit(_ key: String, text: String, on seat: any HerdrCoreTypingSeat) async -> Outcome {
        guard let bytes = TerminalKeyEncoder.encode(key, modes: seat.modes) else {
            return .refused(.notSubmitted(Self.submitKeyLost))
        }
        switch await write(bytes, on: seat) {
        case .left:
            seat.recordSubmitted(text)
            return .submitted
        case .notLeft:
            return .refused(.notSubmitted(Self.submitKeyLost))
        case .unknown:
            return .outcomeUnknown
        }
    }

    /// Nothing is submitted. A shell holding the foreground has the text as a
    /// pending paste at best, and one Ctrl+C makes it drop that unrun. Text the
    /// program had read went with it.
    private func giveUp(
        after foreground: HerdrCoreForeground?, of record: HerdrCoreTerminalRecord, on seat: any HerdrCoreTypingSeat
    ) async -> Outcome {
        guard let foreground else { return .refused(.notSubmitted(Self.mayRemain)) }
        var now = record
        now.foreground = foreground
        guard HerdrCoreAgentRule.program(of: now) == .shell else {
            return .refused(.notSubmitted(Self.mayRemain))
        }
        // The byte itself, not the key in the program's mode: an Agent that died
        // leaves its keyboard flags behind, and a shell reads no `CSI 99;5u`.
        switch await write(Data([0x03]), on: seat) {
        case .unknown:
            return .outcomeUnknown
        case .notLeft:
            return .refused(.notSubmitted(Self.mayRemain))
        case .left:
            let shell = HerdrCoreAgentRule.shellName(of: foreground)
            return .refused(
                .notSubmitted(
                    Self.shellsDroppingPasteOnInterrupt.contains(shell) ? Self.dropped : Self.mayRemain))
        }
    }

    // MARK: What the Composer says

    private static let coreGone = TransportError.herdrCoreTerminalGone.presentation.message
    private static let notConnected = String(localized: "The message could not be sent. Check the connection and retry.")
    private static let noLiveAttach = String(localized: "The terminal did not connect in time, so nothing was sent. Retry when it shows.")
    private static let noChatViewer = String(localized: "Heeler couldn't reach the Agent's terminal in time, so nothing was sent. Retry.")
    private static let becameBlocked =
        String(localized: "The Agent started asking something before the message was submitted, so nothing was submitted. The text may still be in the Agent's input.")
    private static let noAnswerBeforePaste = String(localized: "The Host did not answer, so nothing was sent. Check the connection and retry.")
    private static let lastSendMayRemain =
        String(localized: "The last message may still be in the Agent's input, so nothing was sent. Check the terminal, then send again.")
    private static let agentLeft = String(localized: "The Agent no longer holds this terminal, so nothing was sent.")
    private static let agentEnded = String(localized: "The Agent has ended, so nothing was sent.")
    private static let answerTheQuestionFirst =
        String(localized: "The Agent is waiting on its question on screen, so nothing was sent. Answer it with the tools keyboard first, then send again.")
    private static let holderChangedWhileOpening =
        String(localized: "Another process took over the terminal as Heeler reached it, so nothing was sent.")
    private static let notSampledYet = String(localized: "The Agent is still starting, so nothing was sent. Try again in a moment.")
    private static let shellStaysOpen =
        String(localized: "This terminal keeps a shell open after the Agent exits, so Send can't tell which would get your message, and nothing was sent. Type it with Direct Input.")
    private static let unknownSubmitKey = String(localized: "This Terminal's Template names a submit key Heeler cannot press, so nothing was sent.")
    private static let windowPassed =
        String(localized: "The Host answered too slowly to submit safely, so the text stayed in the Agent's input unsubmitted. Finish it in the terminal, or clear it there before sending again.")
    private static let programEnded = String(localized: "The Agent ended before the message was submitted, so nothing was submitted.")
    private static let submitKeyLost =
        String(localized: "The connection changed before the message was submitted, so nothing was submitted. The text may still be in the Agent's input.")
    private static let mayRemain =
        String(localized: "The Agent left the terminal before the message was submitted, so nothing was submitted. The text may still be in the terminal.")
    private static let dropped =
        String(localized: "The Agent left the terminal before the message was submitted, so nothing was submitted, and the text is no longer in the terminal.")
}
