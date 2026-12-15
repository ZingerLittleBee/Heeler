import Foundation
import HeelerExtensionCore
import HeelerCore
import HeelerChatCore
import HeelerTransport

/// Composer Send on a Rex Agent (ADR 0055), from the terminal or from Chat:
/// the draft goes as one paste and one Enter on the Host's control link, each
/// in the block's lane, which an open terminal view's input shares, in tmux's
/// order of checks. It pastes only while a known Agent leads the foreground,
/// its status does not read Blocked and bracketed paste is on, with the same
/// process and bracketed paste read again once the lane is held; and it
/// submits only while that process still holds the terminal, read again in
/// the lane before Enter, within the submit window. A change of foreground
/// leaves the replacement program and its current input alone.
///
/// One Send runs at a time per Agent, and a request that got no answer is
/// never sent again: the next Send waits for the server to answer a read and
/// warns once that the last message may still be in the Agent's input.
@MainActor
package final class RexComposerSend: CheckedComposerSend {
    package typealias Outcome = CheckedSendOutcome

    package nonisolated static let submitWindow: Duration = .seconds(2)

    /// Why a checked step stopped before its next write.
    private struct Halt: Error {
        let outcome: Outcome
    }

    private let address: RexPaneAddress
    private let projection: @MainActor () -> RexConsoleProjection?
    /// The server this Composer's Agent runs on.
    private let corePin: TerminalCorePin
    private let clock: BlockedCardClock
    private var lastSend: Task<Outcome, Never>?
    private var lastSendHasNoAnswer = false

    package init(
        address: RexPaneAddress,
        projection: @escaping @MainActor () -> RexConsoleProjection?,
        corePin: TerminalCorePin = TerminalCorePin(),
        clock: BlockedCardClock = .live
    ) {
        self.address = address
        self.projection = projection
        self.corePin = corePin
        self.clock = clock
    }

    package func clearUnknownOutcomeLock() {
        lastSendHasNoAnswer = false
    }

    package func send(_ text: String, route: ComposerRoute = .terminal, attach: AgentAttachStore?, verifying: ComposerWriteVerification? = nil) async -> Outcome {
        await enqueue(text, route: route, attach: attach, verifying: verifying, checksConversation: route == .chat)
    }

    package func sendAnyway(_ text: String, attach: AgentAttachStore?) async -> Outcome {
        await enqueue(text, route: .chat, attach: attach, verifying: nil, checksConversation: false)
    }

    private func enqueue(
        _ text: String, route: ComposerRoute, attach: AgentAttachStore?, verifying: ComposerWriteVerification?,
        checksConversation: Bool
    ) async -> Outcome {
        let previous = lastSend
        let send = Task {
            _ = await previous?.value
            let outcome = await SSHOperationContext.withInteractive {
                await self.deliver(
                    text, route: route, attach: attach, verifying: verifying, checksConversation: checksConversation)
            }
            if outcome == .outcomeUnknown { lastSendHasNoAnswer = true }
            return outcome
        }
        lastSend = send
        return await send.value
    }

    // MARK: Checked steps

    private func deliver(
        _ text: String, route: ComposerRoute, attach: AgentAttachStore?, verifying: ComposerWriteVerification?,
        checksConversation: Bool
    ) async -> Outcome {
        guard let projection = projection() else { return .failed(Self.notConnected) }
        guard projection.admits(corePin) else { return .refused(.inputNotReady(Self.serverGone)) }
        let requests: RexBlockRequests
        do {
            requests = try await projection.blockRequests(at: address, keepingTo: corePin)
        } catch TransportError.rexServerGone {
            return .refused(.inputNotReady(Self.serverGone))
        } catch {
            return .failed(Self.notConnected)
        }
        if lastSendHasNoAnswer { return await settleLastSend(on: requests) }

        let typing = try? projection.chatTyping(at: address.paneID)
        let useCachedFlags = typing?.hasFreshCachedKittyFlags == true
        async let heldResult = readHeldAgent(on: requests, in: projection, route: route)
        async let flagsResult: Result<UInt8?, any Error> = {
            guard !useCachedFlags else { return .success(nil) }
            do { return .success(try await RexChatScreen.kittyKeyboardFlags(on: requests)) }
            catch { return .failure(error) }
        }()
        async let modesRawResult: Result<JSONValue, any Error> = {
            do { return .success(try await requests.read(.modes)) }
            catch { return .failure(error) }
        }()

        let held: RexAgentHolder
        switch await heldResult {
        case .success(let holder): held = holder
        case .failure(let halt):
            _ = await (flagsResult, modesRawResult)
            return halt.outcome
        }

        if checksConversation, held.kind == ChatProgram.agy.rawValue {
            guard verifying?.session != nil else {
                _ = await (flagsResult, modesRawResult)
                return .refused(.unconfirmedInputBox(AgentChatStore.rexReadOnlyConversation))
            }
        }
        let modes: TerminalModeTracker
        do {
            let prefetchedFlags = try await flagsResult.get()
            let rawModes = try await modesRawResult.get()
            let screen = rawModes["screen"]?.stringValue
            let flags: UInt8
            if let prefetchedFlags {
                flags = prefetchedFlags
            } else if let screen, let cached = typing?.recentKittyKeyboardFlags(for: held, screen: screen) {
                flags = cached
            } else {
                flags = try await RexChatScreen.kittyKeyboardFlags(on: requests)
            }
            if let screen {
                typing?.noteKittyKeyboardFlags(flags, for: held, screen: screen)
            }
            modes = try RexChatScreen.modes(from: rawModes, kittyKeyboardFlags: flags)
        } catch {
            return Self.beforePaste(error)
        }
        guard modes.usesBracketedPaste else { return .refused(.programNotAcceptingPaste) }
        guard requests.fitsOnePaste(text) else { return .refused(.inputNotReady(Self.pasteTooLarge)) }
        guard let enter = HerdrCoreChatTyping.bytes(forKeyNamed: "enter", modes: modes),
            let submit = String(validating: enter, as: UTF8.self)
        else { return .refused(.inputNotReady(Self.notConnected)) }

        let serverCoreID = requests.server.coreID
        let paneAddress = address
        var pasteStart = clock.now()
        switch await sendInLane([.paste(text)], on: requests, check: { @MainActor in
            if let verifying {
                async let verifyRefusal: ComposerRefusal? = RexFreshForegroundContext.withProcess(
                    address: paneAddress, serverCoreID: serverCoreID, process: held.process
                ) {
                    await verifying.refusal()
                }
                let currentHolder: RexAgentHolder
                do {
                    currentHolder = try await self.stillHeld(held, on: requests, in: projection)
                } catch {
                    _ = await verifyRefusal
                    throw error
                }
                if checksConversation {
                    let picked = await RexFreshForegroundContext.withProcess(
                        address: paneAddress, serverCoreID: serverCoreID, process: currentHolder.process
                    ) {
                        await self.admitsPick(currentHolder, in: projection, verifying: verifying)
                    }
                    if !picked {
                        _ = await verifyRefusal
                        throw Halt(outcome: .refused(.unconfirmedInputBox(AgentChatStore.rexUnconfirmedConversation)))
                    }
                }
                if let refusal = await verifyRefusal {
                    throw Halt(outcome: .refused(refusal))
                }
                if checksConversation, let program = ChatProgram(rawValue: held.kind) {
                    let screen: ANSIScreen
                    do {
                        screen = try await RexChatScreen.read(on: requests).screen
                    } catch {
                        throw Halt(outcome: Self.beforePaste(error))
                    }
                    if Self.showsDialog(on: screen, program: program) {
                        throw Halt(outcome: .refused(.agentBlocked))
                    }
                }
                pasteStart = self.clock.now()
            } else {
                let currentHolder = try await self.stillHeld(held, on: requests, in: projection)
                if checksConversation {
                    let picked = await RexFreshForegroundContext.withProcess(
                        address: paneAddress, serverCoreID: serverCoreID, process: currentHolder.process
                    ) {
                        await self.admitsPick(currentHolder, in: projection, verifying: nil)
                    }
                    if !picked {
                        throw Halt(outcome: .refused(.unconfirmedInputBox(AgentChatStore.rexUnconfirmedConversation)))
                    }
                    if let program = ChatProgram(rawValue: held.kind) {
                        let screen: ANSIScreen
                        do {
                            screen = try await RexChatScreen.read(on: requests).screen
                        } catch {
                            throw Halt(outcome: Self.beforePaste(error))
                        }
                        if Self.showsDialog(on: screen, program: program) {
                            throw Halt(outcome: .refused(.agentBlocked))
                        }
                    }
                }
            }
        }) {
        case .success(.sent): break
        case .success(.notSent(let failure)):
            return failure?.kind == .notFound ? .refused(.inputNotReady(Self.agentEnded)) : .failed(Self.notConnected)
        case .success(.unknown): return .outcomeUnknown
        case .failure(let halt): return halt.outcome
        }

        let awaitsImageRead = held.kind == ChatProgram.claude.rawValue && ClaudeImagePaste.mayDropEnter(after: text)
        let submitted = await sendInLane([.text(submit)], on: requests, check: { @MainActor in
            if awaitsImageRead {
                await ClaudeImagePaste.waitUntilInputShows(
                    since: pasteStart, within: Self.submitWindow, clock: self.clock
                ) {
                    try await RexChatScreen.read(on: requests).screen
                }
            }
            if let verifying {
                let submitCheckStart = self.clock.now()
                async let verifyRefusal: ComposerRefusal? = RexFreshForegroundContext.withProcess(
                    address: paneAddress, serverCoreID: serverCoreID, process: held.process
                ) {
                    await verifying.refusal(staged: text)
                }
                let currentHolder: RexAgentHolder
                do {
                    currentHolder = try await self.stillHoldsAfterPaste(
                        held, on: requests, in: projection, pasteStart: pasteStart)
                } catch {
                    _ = await verifyRefusal
                    throw error
                }
                if checksConversation {
                    let picked = await RexFreshForegroundContext.withProcess(
                        address: paneAddress, serverCoreID: serverCoreID, process: currentHolder.process
                    ) {
                        await self.admitsPick(currentHolder, in: projection, verifying: verifying)
                    }
                    if !picked {
                        _ = await verifyRefusal
                        throw Halt(outcome: .refused(.notSubmitted(AgentChatStore.rexUnconfirmedAfterPaste)))
                    }
                }
                if let refusal = await verifyRefusal {
                    throw Halt(outcome: .refused(refusal))
                }
                guard self.clock.now() - submitCheckStart < Self.submitWindow else {
                    throw Halt(outcome: .refused(.notSubmitted(Self.windowPassed)))
                }
                if checksConversation, let program = ChatProgram(rawValue: held.kind) {
                    let screen: ANSIScreen
                    do {
                        screen = try await RexChatScreen.read(on: requests).screen
                    } catch {
                        guard self.clock.now() - submitCheckStart < Self.submitWindow else {
                            throw Halt(outcome: .refused(.notSubmitted(Self.windowPassed)))
                        }
                        throw Halt(outcome: .refused(.notSubmitted(Self.submitKeyLost)))
                    }
                    guard self.clock.now() - submitCheckStart < Self.submitWindow else {
                        throw Halt(outcome: .refused(.notSubmitted(Self.windowPassed)))
                    }
                    if Self.showsDialog(on: screen, program: program) {
                        throw Halt(outcome: .refused(.notSubmitted(Self.becameBlocked)))
                    }
                }
            } else {
                let currentHolder = try await self.stillHoldsAfterPaste(
                    held, on: requests, in: projection, pasteStart: pasteStart)
                if checksConversation {
                    let picked = await RexFreshForegroundContext.withProcess(
                        address: paneAddress, serverCoreID: serverCoreID, process: currentHolder.process
                    ) {
                        await self.admitsPick(currentHolder, in: projection, verifying: nil)
                    }
                    if !picked {
                        throw Halt(outcome: .refused(.notSubmitted(AgentChatStore.rexUnconfirmedAfterPaste)))
                    }
                    if let program = ChatProgram(rawValue: held.kind) {
                        let screen: ANSIScreen
                        do {
                            screen = try await RexChatScreen.read(on: requests).screen
                        } catch {
                            guard self.clock.now() - pasteStart < Self.submitWindow else {
                                throw Halt(outcome: .refused(.notSubmitted(Self.windowPassed)))
                            }
                            throw Halt(outcome: .refused(.notSubmitted(Self.submitKeyLost)))
                        }
                        guard self.clock.now() - pasteStart < Self.submitWindow else {
                            throw Halt(outcome: .refused(.notSubmitted(Self.windowPassed)))
                        }
                        if Self.showsDialog(on: screen, program: program) {
                            throw Halt(outcome: .refused(.notSubmitted(Self.becameBlocked)))
                        }
                    }
                }
            }
        })
        switch submitted {
        case .success(.sent):
            if route == .terminal, let attach, let session = attach.input.readySession {
                attach.input.recordSubmitted(text, generation: session)
            }
            return .submitted
        case .success(.notSent): return .refused(.notSubmitted(Self.submitKeyLost))
        case .success(.unknown): return .outcomeUnknown
        case .failure(let halt): return halt.outcome
        }
    }

    private func admitsPick(
        _ held: RexAgentHolder, in projection: RexConsoleProjection, verifying: ComposerWriteVerification?
    ) async -> Bool {
        if verifying?.session != nil { return projection.holdsChatPickForeground(at: address, heldBy: held) }
        return await projection.admitsPickedChatInput(at: address, heldBy: held)
    }

    /// `pieces` in the block's lane after `check`, which says why not by
    /// throwing a `Halt`.
    private func sendInLane(
        _ pieces: [RexTerminalInputPiece], on requests: RexBlockRequests,
        check: @escaping @MainActor @Sendable () async throws -> Void
    ) async -> Result<RexBlockRequests.Sending, Halt> {
        do {
            return .success(try await requests.send(pieces, confirming: check))
        } catch let halt as Halt {
            return .failure(halt)
        } catch {
            return .failure(Halt(outcome: .failed(Self.notConnected)))
        }
    }

    /// The Agent to paste for, read afresh: a known Agent leading the
    /// foreground, with no question up.
    private func readHeldAgent(
        on requests: RexBlockRequests, in projection: RexConsoleProjection, route: ComposerRoute
    ) async -> Result<RexAgentHolder, Halt> {
        let read: RexAgentHolder.Read
        do {
            read = try await RexAgentHolder.read(on: requests)
        } catch {
            return .failure(Halt(outcome: Self.beforePaste(error)))
        }
        switch read {
        case .ended: return .failure(Halt(outcome: .refused(.inputNotReady(Self.agentEnded))))
        case .agentLeft: return .failure(Halt(outcome: .refused(.inputNotReady(Self.agentLeft))))
        case .notSampledYet: return .failure(Halt(outcome: .refused(.inputNotReady(Self.notSampledYet))))
        case .holds(let holder):
            if projection.agentStatus(at: address, heldBy: holder) == .blocked {
                return .failure(
                    Halt(
                        outcome: route == .chat
                            ? .refused(.agentBlocked) : .refused(.inputNotReady(Self.answerTheQuestionFirst))))
            }
            return .success(holder)
        }
    }

    /// In the lane before the paste: the same process, with no question up and
    /// bracketed paste still on, since the program can turn it off at any time.
    private func stillHeld(
        _ held: RexAgentHolder, on requests: RexBlockRequests, in projection: RexConsoleProjection
    ) async throws -> RexAgentHolder {
        async let readResult: Result<RexAgentHolder.Read, any Error> = {
            do { return .success(try await RexAgentHolder.read(on: requests)) }
            catch { return .failure(error) }
        }()
        async let modesRawResult: Result<JSONValue, any Error> = {
            do { return .success(try await requests.read(.modes)) }
            catch { return .failure(error) }
        }()

        let read: RexAgentHolder.Read
        do {
            read = try await readResult.get()
        } catch {
            _ = await modesRawResult
            throw Halt(outcome: Self.beforePaste(error))
        }
        let current: RexAgentHolder
        switch read {
        case .holds(let now) where now == held:
            if projection.agentStatus(at: address, heldBy: now) == .blocked {
                _ = await modesRawResult
                throw Halt(outcome: .refused(.agentBlocked))
            }
            current = now
        case .ended:
            _ = await modesRawResult
            throw Halt(outcome: .refused(.inputNotReady(Self.agentEnded)))
        case .holds, .agentLeft, .notSampledYet:
            _ = await modesRawResult
            throw Halt(outcome: .refused(.inputNotReady(Self.holderChangedWhileOpening)))
        }
        let modes: TerminalModeTracker
        do {
            modes = try RexChatScreen.modes(from: try await modesRawResult.get(), kittyKeyboardFlags: 0)
        } catch {
            throw Halt(outcome: Self.beforePaste(error))
        }
        guard modes.usesBracketedPaste else { throw Halt(outcome: .refused(.programNotAcceptingPaste)) }
        return current
    }

    private func stillHoldsAfterPaste(
        _ held: RexAgentHolder, on requests: RexBlockRequests, in projection: RexConsoleProjection,
        pasteStart: ContinuousClock.Instant
    ) async throws -> RexAgentHolder {
        let read: RexAgentHolder.Read
        do {
            read = try await RexAgentHolder.read(on: requests)
        } catch {
            throw Halt(outcome: .outcomeUnknown)
        }
        switch read {
        case .holds(let now) where now == held:
            if projection.agentStatus(at: address, heldBy: now) == .blocked {
                throw Halt(outcome: .refused(.notSubmitted(Self.becameBlocked)))
            }
            guard clock.now() - pasteStart < Self.submitWindow else {
                throw Halt(outcome: .refused(.notSubmitted(Self.windowPassed)))
            }
            return now
        case .ended:
            throw Halt(outcome: .refused(.notSubmitted(Self.programEnded)))
        case .notSampledYet, .holds, .agentLeft:
            throw Halt(outcome: .refused(.notSubmitted(Self.mayRemain)))
        }
    }

    /// Nothing goes while the last Send's request has no answer. A read the
    /// server answers says the link carries requests again, and the user hears
    /// once that the last message may be in the Agent's input.
    private func settleLastSend(on requests: RexBlockRequests) async -> Outcome {
        let read: RexAgentHolder.Read
        do {
            read = try await RexAgentHolder.read(on: requests)
        } catch {
            return .failed(Self.noAnswerBeforePaste)
        }
        lastSendHasNoAnswer = false
        switch read {
        case .ended: return .refused(.inputNotReady(Self.agentEnded))
        case .agentLeft: return .refused(.inputNotReady(Self.agentLeft))
        case .holds, .notSampledYet: return .refused(.inputNotReady(Self.lastSendMayRemain))
        }
    }

    private static func showsDialog(on screen: ANSIScreen, program: ChatProgram) -> Bool {
        BlockedDialogParser.parse(screen, program: program) != .none
    }

    private static func beforePaste(_ error: any Error) -> Outcome {
        switch error {
        case TransportError.rexServerGone: .refused(.inputNotReady(serverGone))
        case RexControlError.server(let failure) where failure.kind == .notFound:
            .refused(.inputNotReady(agentEnded))
        case is RexScreenProblem: .refused(.inputNotReady(screenUnreadable))
        case TransportError.rexAnswerUnreadable(let detail):
            .refused(.inputNotReady(TransportError.rexAnswerUnreadable(detail).presentation.message))
        default: .failed(noAnswerBeforePaste)
        }
    }

    // MARK: What the Composer says

    private static let serverGone = TransportError.rexServerGone.presentation.message
    private static let screenUnreadable = TransportError.rexScreenUnreadable.presentation.message
    private static let notConnected = String(localized: "The message could not be sent. Check the connection and retry.")
    private static let becameBlocked = String(
        localized:
            "The Agent started asking something before the message was submitted, so nothing was submitted. The text may still be in the Agent's input."
    )
    private static let noAnswerBeforePaste = String(
        localized: "The Host did not answer, so nothing was sent. Check the connection and retry.")
    private static let lastSendMayRemain = String(
        localized:
            "The last message may still be in the Agent's input, so nothing was sent. Check the terminal, then send again."
    )
    private static let agentLeft = String(localized: "The Agent no longer holds this terminal, so nothing was sent.")
    private static let agentEnded = String(localized: "The Agent has ended, so nothing was sent.")
    private static let answerTheQuestionFirst = String(
        localized:
            "The Agent is waiting on its question on screen, so nothing was sent. Answer it with the tools keyboard first, then send again."
    )
    private static let holderChangedWhileOpening =
        String(localized: "Another process took over the terminal as Heeler reached it, so nothing was sent.")
    private static let notSampledYet = String(
        localized: "The Agent is still starting, so nothing was sent. Try again in a moment.")
    private static let pasteTooLarge =
        String(localized: "This paste is too large to send to a Rex terminal in one piece. Paste less at a time.")
    private static let windowPassed = String(
        localized:
            "The Host answered too slowly to submit safely, so the text stayed in the Agent's input unsubmitted. Finish it in the terminal, or clear it there before sending again."
    )
    private static let programEnded = String(
        localized: "The Agent ended before the message was submitted, so nothing was submitted.")
    private static let submitKeyLost = String(
        localized:
            "The connection changed before the message was submitted, so nothing was submitted. The text may still be in the Agent's input."
    )
    private static let mayRemain = String(
        localized:
            "The Agent left the terminal before the message was submitted, so nothing was submitted. The text may still be in the terminal."
    )
}
