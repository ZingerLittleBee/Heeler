import Foundation
import HeelerCore
import HeelerChatCore
import HeelerTransport

extension ComposerDeliveryPolicy {
    /// Chat's delivery (ADR 0024). Text the rules refuse stays a draft.
    /// Otherwise the Agent's screen is read first, and the message goes only
    /// into an input box read as empty, unless Send Anyway sets Chat's own
    /// checks aside; a second read `DeliveryCheck.delay`
    /// after `agent.prompt` tells whether Enter took it. Both reads go
    /// through `agent.read`, on herdr-core an observing attach's paint, and a
    /// Blocked Agent refuses: nothing here touches the Attach PTY. `sendConcern` gets the text as sent and the
    /// screen the input box passed on, and may hold the message for what
    /// Chat knows beyond the box; nothing is awaited between them.
    /// `willReadScreen` runs just before the first read, once the Agent is
    /// not Blocked: Chat registers the send there, so a send witness's mark
    /// is on its way before `agent.read` rather than after it.
    ///
    /// `confirmSession`, for a program that checks the current conversation
    /// before sending (`ChatProgram.confirmsSessionBeforeSend`) and for any
    /// on herdr-core (`AgentChatStore.confirmsSessionBeforeSend`),
    /// runs before `willReadScreen` and the screen read: why the message
    /// would land outside the conversation Chat shows, or nil to go on.
    /// `heldSession` holds before either, as Blocked does: the refusal Chat
    /// already knows `confirmSession` would give (`AgentChatStore.sessionRefusalBeforeCheck`).
    package static func chat(
        rules: ChatSendRules,
        activity: @escaping @MainActor () -> ChatAgentActivity,
        readScreen: @escaping @MainActor () async throws -> ANSIScreen,
        droidTarget: (@Sendable () async throws -> DroidDialogTarget?)? = nil,
        displayedDroidTarget: (@MainActor () -> DroidDialogTarget?)? = nil,
        confirmSession: (@MainActor () async -> String?)? = nil,
        heldSession: (@MainActor () -> String?)? = nil,
        homeStartsConversation: @escaping @MainActor () -> Bool = { false },
        sendConcern: @escaping @MainActor (_ outgoing: String, _ screen: ANSIScreen) -> String? = { _, _ in nil },
        willReadScreen: @escaping @MainActor () -> Void = {},
        conversation: (@MainActor () -> Int)? = nil,
        pause: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        parallelPreflight: Bool = false,
        onScreenConfirmed: (@MainActor (ANSIScreen) -> Void)? = nil,
        isAlreadyConfirmed: (@MainActor () -> Bool)? = nil,
        confirmNotDeliveredDelay: Duration? = nil,
        pressKeys: (@MainActor ([String], @escaping @Sendable (ANSIScreen) async -> Bool) async throws -> Void)? = nil
    ) -> ComposerDeliveryPolicy {
        let program = rules.program
        let runPreflight: @MainActor (String, Bool) async -> ComposerRefusal? = { text, sendsAnyway in
            if activity() == .blocked { return .agentBlocked }
            if sendsAnyway {
                willReadScreen()
                let read = await SSHOperationContext.withInteractive { await Self.readScreenResult(readScreen) }
                guard case .success(let screen) = read else { return nil }
                if activity() == .blocked { return .agentBlocked }
                onScreenConfirmed?(screen)
                _ = sendConcern(rules.outgoingText(text), screen)
                return nil
            }
            if let reason = heldSession?() { return .unconfirmedInputBox(reason) }
            let screen: ANSIScreen
            if parallelPreflight {
                willReadScreen()
                if let confirmSession {
                    let (sessionReason, screenResult) = await SSHOperationContext.withInteractive {
                        () async -> (String?, Result<ANSIScreen, any Error>) in
                        async let sessionTask = confirmSession()
                        async let screenTask = Self.readScreenResult(readScreen)
                        if let reason = await sessionTask {
                            return (reason, .failure(CancellationError()))
                        }
                        return (nil, await screenTask)
                    }
                    if let reason = sessionReason { return .unconfirmedInputBox(reason) }
                    switch screenResult {
                    case .success(let value): screen = value
                    case .failure(let error): return .unconfirmedInputBox(Self.unreadableScreenReason(error))
                    }
                } else {
                    let screenResult = await SSHOperationContext.withInteractive {
                        await Self.readScreenResult(readScreen)
                    }
                    switch screenResult {
                    case .success(let value): screen = value
                    case .failure(let error): return .unconfirmedInputBox(Self.unreadableScreenReason(error))
                    }
                }
            } else {
                if let confirmSession, let reason = await confirmSession() { return .unconfirmedInputBox(reason) }
                willReadScreen()
                do {
                    screen = try await readScreen()
                } catch {
                    return .unconfirmedInputBox(Self.unreadableScreenReason(error))
                }
            }
            onScreenConfirmed?(screen)
            if ChatPreflightSnapshot.current?.requiresSpec == true {
                let showsSpec = program == .devin ? DevinInputBox.isPlan(screen) : DroidInputBox.isSpec(screen)
                guard showsSpec else {
                    return .inputNotReady(String(localized: "Open this proposal’s empty message field in the terminal."))
                }
            }
            var decision = PreSendGate.check(screen, program: program, activity: activity())
            if case .hold = decision, program == .opencode, homeStartsConversation(),
                OpenCodeScreenReader.read(screen).isEmptyHome
            {
                decision = .send
            }
            switch decision {
            case .send:
                return sendConcern(rules.outgoingText(text), screen).map { .unconfirmedInputBox($0) }
            case .holdBlocked:
                return .agentBlocked
            case .hold(let state):
                if program == .agy, AgyScreen(screen).feedbackSurvey != nil {
                    return .inputNotReady(state.holdReason(for: program))
                }
                return .unconfirmedInputBox(state.holdReason(for: program))
            }
        }
        var policy = ComposerDeliveryPolicy(
            route: .chat, requiresSinglePrompt: program.pinsComposerToSession,
            insertsIntoAttachWhenBlocked: false,
            outgoingText: { rules.outgoingText($0) },
            validate: { rules.validate($0) },
            preflight: { text in await runPreflight(text, false) },
            sendAnywayPreflight: { text in await runPreflight(text, true) },
            verify: { sent in
                await pause(DeliveryCheck.delay)
                if isAlreadyConfirmed?() == true || activity() == .blocked { return true }
                guard var screen = try? await readScreen() else { return true }
                if program == .codex, let pressKeys, CodexTaskQueue.offers(sent, on: screen) {
                    let pressed: Void? = try? await pressKeys([CodexTaskQueue.key]) { shown in
                        CodexTaskQueue.offers(sent, on: shown)
                    }
                    guard pressed != nil else { return false }
                    await pause(DeliveryCheck.delay)
                    if isAlreadyConfirmed?() == true || activity() == .blocked { return true }
                    guard let queued = try? await readScreen() else { return true }
                    screen = queued
                }
                if case .notDelivered = DeliveryCheck.verdict(
                    screen, program: program, activity: activity(), sent: sent)
                {
                    if let confirmNotDeliveredDelay {
                        await pause(confirmNotDeliveredDelay)
                        if isAlreadyConfirmed?() == true || activity() == .blocked { return true }
                        guard let recheckScreen = try? await readScreen() else { return true }
                        if case .notDelivered = DeliveryCheck.verdict(
                            recheckScreen, program: program, activity: activity(), sent: sent)
                        {
                            return false
                        }
                        return true
                    }
                    return false
                }
                return true
            })
        policy.conversation = conversation
        policy.droidTarget = droidTarget
        policy.displayedDroidTarget = displayedDroidTarget
        if program.pinsComposerToSession { policy.droidScreen = readScreen; policy.checkedProgram = program }
        return policy
    }

    @MainActor
    private static func readScreenResult(
        _ readScreen: @MainActor () async throws -> ANSIScreen
    ) async -> Result<ANSIScreen, any Error> {
        do {
            return .success(try await readScreen())
        } catch {
            return .failure(error)
        }
    }

    private static func unreadableScreenReason(_ error: any Error) -> String {
        guard let error = error as? TransportError else {
            return String(localized: "Heeler couldn't check the Agent's input box.")
        }
        // The explanation follows as each language joins sentences.
        return String(localized: "Heeler couldn't check the Agent's input box. \(error.presentation.explanation)")
    }
}

extension ComposerDeliveryPolicy {
    package func sideQuestion(program: ChatProgram, io: BlockedScreenIO) -> ComposerDeliveryPolicy {
        var policy = self
        policy.validate = { ChatSideQuestionRules.validate($0, program: program) }
        policy.outgoingText = { ChatSideQuestionRules.outgoingText($0) }
        policy.opensPicker = nil
        policy.submitChat = nil
        policy.typesAsKey = nil
        policy.sendAnywayPreflight = nil
        policy.prependingPreflight { _ in
            await ChatSideQuestionControl.preflight(program: program, io: io)
        }
        return policy
    }
}
