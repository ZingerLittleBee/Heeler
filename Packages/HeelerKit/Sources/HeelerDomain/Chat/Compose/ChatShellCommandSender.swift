import Foundation

package enum ChatShellCommandSender {
    package static let shellModePollInterval: Duration = .milliseconds(80)
    package static let shellModeWaitBudget: Duration = .milliseconds(1_500)
    package static let pastePollInterval: Duration = .milliseconds(80)
    package static let pasteWaitBudget: Duration = .milliseconds(1_200)

    package static func validate(_ draft: String) -> ComposerRefusal? {
        let clean = ChatSendRules.removingInvisibles(draft)
        if clean.contains("\n") || clean.contains("\r") {
            return .unsafeText(String(localized: "Shell commands must be a single line."))
        }
        guard TerminalTextSafety.containsOnlySafeScalars(clean) else {
            return .unsafeText(String(localized: "The message contains terminal control characters."))
        }
        let trimmed = clean.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .unsafeText(String(localized: "Enter a shell command to run."))
        }
        return nil
    }

    package static func outgoingText(_ draft: String) -> String {
        ChatSendRules.removingInvisibles(draft)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    package static func isEmptyShellMode(on screen: ANSIScreen, program: ChatProgram) -> Bool {
        guard case .shellMode(let text) = InputBoxStateDetector.detect(screen, program: program) else {
            return false
        }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        guard program == .codex, let composer = CodexComposer.locate(in: screen), composer.glyph == "!" else {
            return false
        }
        let rows = screen.rows
        let runs = DialogRowScanner.runs(of: rows[composer.row], from: 2)
        let visible = runs.filter { !DialogRowScanner.isBlank($0) }
        let hasContinuation = composer.row + 1 < rows.count
            && !rows[composer.row + 1].isBlank
            && (rows[composer.row + 1].indent ?? 0) >= 2
        return !hasContinuation && (visible.isEmpty || visible.allSatisfy(\.style.isDim))
    }

    package static func shellModeShows(_ command: String, on screen: ANSIScreen, program: ChatProgram) -> Bool {
        guard !isEmptyShellMode(on: screen, program: program),
            case .shellMode(let text) = InputBoxStateDetector.detect(screen, program: program)
        else { return false }
        let expected = squeezed(command)
        let shown = squeezed(text)
        guard !expected.isEmpty, !shown.isEmpty else { return false }
        if shown == expected { return true }
        let minimumMatch = min(expected.count, 16)
        return shown.count >= minimumMatch && expected.contains(shown)
    }

    @MainActor
    package static func send(
        _ command: String,
        program: ChatProgram,
        io: BlockedScreenIO,
        activity: @escaping @MainActor () -> ChatAgentActivity,
        clock: BlockedCardClock = .live
    ) async -> CheckedSendOutcome {
        if let refusal = validate(command) {
            return .refused(refusal)
        }
        let cleanCommand = outgoingText(command)
        let initialActivity = activity()
        if initialActivity == .blocked {
            return .refused(.agentBlocked)
        }
        if initialActivity != .idle {
            return .refused(.inputNotReady(String(localized: "Shell commands can run only while the Agent is idle.")))
        }

        do {
            try await io.type(.keys(["!"]), whileShowing: { screen in
                PreSendGate.check(screen, program: program, activity: .idle) == .send
            })
        } catch let refusal as HerdrCoreChatTyping.Refusal {
            return .refused(Self.refusalBeforePaste(refusal.message))
        } catch TransportError.coreMutationOutcomeUnknown {
            return .outcomeUnknown
        } catch {
            return .failed(AgentComposerStore.message(for: error))
        }

        let shellDeadline = clock.now() + shellModeWaitBudget
        var enteredShellMode = false
        while clock.now() < shellDeadline {
            do {
                try await clock.sleep(shellModePollInterval)
            } catch {
                return .refused(.inputNotReady(String(localized: "The shell command was cancelled.")))
            }
            let nowActivity = activity()
            if nowActivity == .blocked {
                return .refused(.agentBlocked)
            }
            if nowActivity != .idle {
                return .refused(.inputNotReady(String(localized: "The Agent became busy before entering shell mode, so nothing was run.")))
            }
            guard let screen = try? await io.readScreen() else { continue }
            if isEmptyShellMode(on: screen, program: program) {
                enteredShellMode = true
                break
            }
        }
        guard enteredShellMode else {
            return .refused(.inputNotReady(String(localized: "The Agent did not enter shell mode, so nothing was run. Check the terminal.")))
        }

        do {
            try await io.type(.paste(cleanCommand), whileShowing: { screen in
                Self.isEmptyShellMode(on: screen, program: program)
            })
        } catch let refusal as HerdrCoreChatTyping.Refusal {
            return .refused(Self.refusalBeforePaste(refusal.message))
        } catch TransportError.coreMutationOutcomeUnknown {
            return .outcomeUnknown
        } catch {
            return .outcomeUnknown
        }

        let pasteDeadline = clock.now() + pasteWaitBudget
        var commandShown = false
        while clock.now() < pasteDeadline {
            do {
                try await clock.sleep(pastePollInterval)
            } catch {
                return .outcomeUnknown
            }
            let nowActivity = activity()
            if nowActivity == .blocked {
                return .refused(.notSubmitted(String(localized: "The Agent started asking something before the shell command was submitted. Check the terminal.")))
            }
            if nowActivity != .idle {
                return .refused(.notSubmitted(String(localized: "The Agent became busy before the shell command was submitted. Check the terminal.")))
            }
            guard let screen = try? await io.readScreen() else { continue }
            if shellModeShows(cleanCommand, on: screen, program: program) {
                commandShown = true
                break
            }
        }
        guard commandShown else {
            return .refused(.notSubmitted(String(localized: "The shell command did not appear in the terminal's shell prompt, so Enter was not pressed. Check the terminal.")))
        }

        do {
            try await io.type(.keys(["enter"]), whileShowing: { screen in
                Self.shellModeShows(cleanCommand, on: screen, program: program)
            })
        } catch let refusal as HerdrCoreChatTyping.Refusal {
            return .refused(.notSubmitted(refusal.message))
        } catch {
            return .outcomeUnknown
        }

        return .submitted
    }

    private static func refusalBeforePaste(_ message: String) -> ComposerRefusal {
        if message == ComposerRefusal.agentBlocked.message {
            return .agentBlocked
        }
        if message == ComposerRefusal.programNotAcceptingPaste.message {
            return .programNotAcceptingPaste
        }
        return .inputNotReady(message)
    }

    private static func squeezed(_ text: String) -> String {
        String(text.filter { !$0.isWhitespace })
    }
}
