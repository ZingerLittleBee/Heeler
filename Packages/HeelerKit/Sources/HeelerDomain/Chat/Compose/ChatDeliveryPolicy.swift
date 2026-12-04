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
    /// A reported Working holds a program Chat never sends to during a turn
    /// (`ChatProgram.inputBoxWhileWorking`) before either, as Blocked does, and
    /// so does `heldSession`: the refusal Chat already knows `confirmSession`
    /// would give (`AgentChatStore.sessionRefusalBeforeCheck`).
    package static func chat(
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
        pause: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) -> ComposerDeliveryPolicy {
        let program = rules.program
        let runPreflight: @MainActor (String, Bool) async -> ComposerRefusal? = { text, allowUnconfirmed in
            let reported = activity()
            if reported == .blocked { return .agentBlocked }
            // The screen would hold too, but on herdr-core the session
            // check's exec and the read's first paint come first, and
            // the echo showed Sending until they ended. Returning before
            // any await takes it back before it renders. A report that
            // lags the turn's end costs a hold the next status ends.
            if reported == .working, let working = program.inputBoxWhileWorking {
                return .inputNotReady(working.holdReason(for: program))
            }
            // The same for a herdr-core Chat that can't tell, whose
            // Can't Tell page gave way to Sending through the exec.
            if let reason = heldSession?() { return .inputNotReady(reason) }
            if let confirmSession, let reason = await confirmSession() { return .inputNotReady(reason) }
            willReadScreen()
            let screen: ANSIScreen
            do {
                screen = try await readScreen()
            } catch {
                return .inputNotReady(Self.unreadableScreenReason(error))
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
                // A screen that cannot be read says nothing; the message
                // stays marked as sent.
                guard let screen = try? await readScreen() else { return true }
                if case .notDelivered = DeliveryCheck.verdict(
                    screen, program: program, activity: activity(), sent: sent)
                {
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

    private static func unreadableScreenReason(_ error: any Error) -> String {
        guard let error = error as? TransportError else {
            return String(localized: "Heeler couldn't check the Agent's input box.")
        }
        // The explanation follows as each language joins sentences.
        return String(localized: "Heeler couldn't check the Agent's input box. \(error.presentation.explanation)")
    }
}
