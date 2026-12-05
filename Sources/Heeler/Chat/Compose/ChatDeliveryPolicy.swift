import Foundation

extension ComposerDeliveryPolicy {
    /// Chat's delivery (ADR 0024). Text the rules refuse stays a draft.
    /// Otherwise the Agent's screen is read first, and the message goes only
    /// into an input box read as empty; a second read `DeliveryCheck.delay`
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
    static func chat(
        rules: ChatSendRules,
        activity: @escaping @MainActor () -> ChatAgentActivity,
        readScreen: @escaping @MainActor () async throws -> ANSIScreen,
        droidTarget: (@Sendable () async throws -> DroidDialogTarget?)? = nil,
        displayedDroidTarget: (@MainActor () -> DroidDialogTarget?)? = nil,
        confirmSession: (@MainActor () async -> String?)? = nil,
        heldSession: (@MainActor () -> String?)? = nil,
        sendConcern: @escaping @MainActor (_ outgoing: String, _ screen: ANSIScreen) -> String? = { _, _ in nil },
        willReadScreen: @escaping @MainActor () -> Void = {},
        conversation: (@MainActor () -> Int)? = nil,
        pause: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        parallelPreflight: Bool = false,
        onScreenConfirmed: (@MainActor (ANSIScreen) -> Void)? = nil,
        isAlreadyConfirmed: (@MainActor () -> Bool)? = nil,
        confirmNotDeliveredDelay: Duration? = nil
    ) -> ComposerDeliveryPolicy {
        let program = rules.program
        let runPreflight: @MainActor (String, Bool) async -> ComposerRefusal? = { text, allowUnconfirmed in
            let reported = activity()
            if reported == .blocked { return .agentBlocked }
            if let reason = heldSession?() { return .inputNotReady(reason) }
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
                    if let reason = sessionReason { return .inputNotReady(reason) }
                    switch screenResult {
                    case .success(let value): screen = value
                    case .failure(let error): return .inputNotReady(Self.unreadableScreenReason(error))
                    }
                } else {
                    let screenResult = await SSHOperationContext.withInteractive {
                        await Self.readScreenResult(readScreen)
                    }
                    switch screenResult {
                    case .success(let value): screen = value
                    case .failure(let error): return .inputNotReady(Self.unreadableScreenReason(error))
                    }
                }
            } else {
                if let confirmSession, let reason = await confirmSession() { return .inputNotReady(reason) }
                willReadScreen()
                do {
                    screen = try await readScreen()
                } catch {
                    return .inputNotReady(Self.unreadableScreenReason(error))
                }
            }
            onScreenConfirmed?(screen)
            if ChatPreflightSnapshot.current?.requiresSpec == true {
                let showsSpec = program == .devin ? DevinInputBox.isPlan(screen) : DroidInputBox.isSpec(screen)
                guard showsSpec else {
                    return .inputNotReady(String(localized: "Open this proposal’s empty message field in the terminal."))
                }
            }
            switch PreSendGate.check(screen, program: program, activity: activity()) {
            case .send:
                return sendConcern(rules.outgoingText(text), screen).map { .inputNotReady($0) }
            case .holdBlocked:
                return .agentBlocked
            case .hold(let state):
                if state.allowsSendAnyway {
                    if let hardHold = InputBoxStateDetector.hardHold(in: screen, program: program) {
                        return .inputNotReady(
                            allowUnconfirmed
                                ? hardHold.holdReason(for: program)
                                : state.holdReason(for: program))
                    }
                    if allowUnconfirmed {
                        return sendConcern(rules.outgoingText(text), screen).map { .inputNotReady($0) }
                    }
                    return .unconfirmedInputBox(state.holdReason(for: program))
                }
                return .inputNotReady(state.holdReason(for: program))
            }
        }
        var policy = ComposerDeliveryPolicy(
            route: .chat, requiresSinglePrompt: program.pinsComposerToSession,
            insertsIntoAttachWhenBlocked: false,
            outgoingText: { rules.outgoingText($0) },
            validate: { rules.validate($0) },
            preflight: { text in await runPreflight(text, false) },
            unconfirmedInputBoxPreflight: { text in await runPreflight(text, true) },
            verify: { sent in
                await pause(DeliveryCheck.delay)
                if isAlreadyConfirmed?() == true || activity() == .blocked { return true }
                guard let screen = try? await readScreen() else { return true }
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

extension InputBoxState {
    /// Why Chat holds a message while the input box reads this way. Every
    /// case is one the terminal can resolve.
    func holdReason(for program: ChatProgram) -> String {
        switch self {
        case .empty:
            String(localized: "The Agent's input box is ready.")
        case .text:
            switch program {
            case .droid, .devin:
                String(localized: "The Agent's input box already has text. Send or clear it in the terminal first.")
            case .claude:
                String(localized: "The Agent's input box already has text, such as a draft or a message Stop put back. Send or clear it in the terminal first.")
            case .codex:
                // Codex 0.162.1's Esc puts follow-ups queued with Tab back
                // in the box.
                String(localized: "The Agent's input box already has text, such as a draft or a message Stop returned. Send or clear it in the terminal first.")
            case .pi, .omp:
                // Their Esc returns steers the turn has not taken to the
                // box, but the text may as well be a draft typed there.
                String(localized: "The Agent's input box already has text, such as a draft or a steer that Stop returned. Send or clear it in the terminal first.")
            case .grok:
                // Ctrl+C before the first output puts the turn's prompt back
                // in the box.
                String(localized: "Grok Build's input box already has text, such as a draft or a message Stop put back. Send or clear it in the terminal first.")
            case .amp:
                String(localized: "Amp already has a draft. Send or clear it in the terminal first.")
            case .opencode:
                // OpenCode's `/undo` puts the undone prompt back in the box,
                // and Up recalls an earlier one.
                String(localized: "The Agent's input box already has text, such as a draft, a prompt /undo put back, or one recalled with Up. Send or clear it in the terminal first.")
            case .agy:
                // Esc puts a message queued during the turn back in the box
                // (Antigravity CLI 1.5.3).
                String(localized: "Antigravity CLI's input box already has text, such as a draft or a queued message Stop put back. Send or clear it in the terminal first.")
            }
        case .shellMode:
            String(localized: "The Agent's input box is in shell mode. Leave it in the terminal first.")
        case .disabled(let explanation):
            String(localized: "The Agent isn't taking messages: \(explanation)")
        case .overlay:
            String(localized: "A menu is open over the Agent's input box. Close it in the terminal first.")
        case .dialog(let title):
            if program == .codex, title == CodexPlanPrompt.title {
                String(localized: "Codex is asking whether to implement the plan. Answer it in the terminal first.")
            } else {
                String(localized: "The Agent is showing a dialog. Answer it in the terminal first.")
            }
        case .noComposer(let reason):
            reason
        case .unknown(let reason):
            reason.isEmpty ? String(localized: "Heeler can't find the Agent's input box on screen.") : reason
        }
    }
}
