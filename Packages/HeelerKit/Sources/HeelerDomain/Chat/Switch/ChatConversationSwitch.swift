import Foundation
import HeelerCore
import HeelerChatCore

package enum ChatSwitchOutcome: Equatable, Sendable {
    case switched
    case refused(String)
    case unanswered(String)
}

@MainActor
package struct ChatConversationSwitch {
    package let program: ResumableProgram
    package let io: BlockedScreenIO
    package let activity: @MainActor () -> ChatAgentActivity
    package let mayContinue: @MainActor () -> Bool
    package var sendChecked: (@MainActor (String) async -> CheckedSendOutcome)? = nil
    package var pause: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    package init(
        program: ResumableProgram,
        io: BlockedScreenIO,
        activity: @escaping @MainActor () -> ChatAgentActivity,
        mayContinue: @escaping @MainActor () -> Bool,
        sendChecked: (@MainActor (String) async -> CheckedSendOutcome)? = nil,
        pause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.program = program
        self.io = io
        self.activity = activity
        self.mayContinue = mayContinue
        self.sendChecked = sendChecked
        self.pause = pause
    }

    private static let watchPolls = 16
    private static let settledPolls = 8

    package static func refusal(for activity: ChatAgentActivity) -> String? {
        switch activity {
        case .idle: nil
        case .blocked: ComposerRefusal.agentBlocked.message
        case .working: String(localized: "The Agent is working. Switch conversations once it is idle.")
        case .unknown: String(localized: "Heeler can't tell whether the Agent is idle, so it won't type into its terminal.")
        }
    }

    package static var unanswered: String {
        String(localized: "The Agent's terminal didn't answer, so the command may still be in its input box. Check the terminal before you switch again.")
    }

    package func run(to sessionID: String) async -> ChatSwitchOutcome {
        let chatProgram = program.chatProgram
        let command = program.switchCommand(to: sessionID)
        if let refusal = Self.refusal(for: activity()) { return .refused(refusal) }
        let before: ANSIScreen
        do {
            before = try await io.readScreen()
        } catch {
            return .refused(String(localized: "Heeler couldn't read the Agent's terminal, so nothing was typed."))
        }
        switch PreSendGate.check(before, program: chatProgram, activity: activity()) {
        case .send:
            break
        case .holdBlocked:
            return .refused(ComposerRefusal.agentBlocked.message)
        case .hold(let state):
            return .refused(state.holdReason(for: chatProgram))
        }
        guard mayContinue(), activity() == .idle else {
            return .refused(Self.refusal(for: activity()) ?? String(localized: "The switch was cancelled."))
        }
        let typed: ChatSwitchOutcome?
        if let sendChecked {
            typed = await submitChecked(command, through: sendChecked)
        } else {
            typed = await type(command, program: chatProgram)
        }
        if let typed { return typed }
        return await watch(after: before, command: command, program: chatProgram, sessionID: sessionID)
    }

    private func submitChecked(
        _ command: String, through send: @MainActor (String) async -> CheckedSendOutcome
    ) async -> ChatSwitchOutcome? {
        switch await send(command + " ") {
        case .submitted: nil
        case .refused(let refusal): .refused(refusal.message)
        case .failed(let message): .refused(message)
        case .outcomeUnknown: .unanswered(Self.unanswered)
        }
    }

    private func type(_ command: String, program: ChatProgram) async -> ChatSwitchOutcome? {
        let showsBox: @Sendable (ANSIScreen) -> Bool = {
            PreSendGate.check($0, program: program, activity: .idle) == .send
        }
        let showsCommand: @Sendable (ANSIScreen) -> Bool = { screen in
            Self.typed(on: screen, program: program) == command
        }
        let pasted = program == .codex ? command : command + " "
        do {
            try await io.type(.paste(pasted), whileShowing: showsBox)
        } catch let refusal as HerdrCoreChatTyping.Refusal {
            return .refused(refusal.message)
        } catch {
            return .unanswered(Self.unanswered)
        }
        do {
            if program == .codex, io.typeWhileShowing == nil {
                var ready = false
                for _ in 0..<6 where !ready {
                    try await pause(.milliseconds(150))
                    let screen = try await io.readScreen()
                    guard stillIdle() else { return .unanswered(Self.leftInBox) }
                    ready = showsCommand(screen)
                }
                guard ready else { return .unanswered(Self.leftInBox) }
            } else {
                try await pause(.milliseconds(150))
                guard stillIdle() else { return .unanswered(Self.leftInBox) }
            }
            try await io.type(.keys(["enter"]), whileShowing: showsCommand)
        } catch let refusal as HerdrCoreChatTyping.Refusal {
            return .unanswered(refusal.message + " " + Self.leftInBox)
        } catch {
            return .unanswered(Self.unanswered)
        }
        return nil
    }

    private func watch(after before: ANSIScreen, command: String, program: ChatProgram, sessionID: String) async
        -> ChatSwitchOutcome
    {
        let earlier = Dictionary(before.rows.map { ($0.trimmedText, 1) }, uniquingKeysWith: +)
        var settled = 0
        for _ in 0..<Self.watchPolls {
            guard (try? await pause(.milliseconds(250))) != nil else { break }
            guard let screen = try? await io.readScreen() else { continue }
            var seen: [String: Int] = [:]
            let added = screen.rows.map(\.trimmedText).filter { row in
                guard !row.isEmpty else { return false }
                seen[row, default: 0] += 1
                return seen[row, default: 0] > earlier[row, default: 0]
            }
            if let failure = Self.failure(in: added, program: self.program, sessionID: sessionID) {
                return .refused(failure)
            }
            if Self.typed(on: screen, program: program) == command {
                settled = 0
                continue
            }
            settled += 1
            if settled >= Self.settledPolls { return .switched }
        }
        return settled > 0 ? .switched : .unanswered(Self.leftInBox)
    }

    nonisolated private static func typed(on screen: ANSIScreen, program: ChatProgram) -> String? {
        let screen = program == .devin ? DevinInputBox.withoutCompletions(screen) : screen
        guard case .text(let typed) = InputBoxStateDetector.detect(screen, program: program) else { return nil }
        return typed.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func stillIdle() -> Bool {
        mayContinue() && activity() == .idle
    }

    private static var leftInBox: String {
        String(localized: "The switch command may still be in the Agent's input box. Check the terminal.")
    }

    package static func failure(in rows: [String], program: ResumableProgram, sessionID: String) -> String? {
        let named = String(sessionID.prefix(8))
        let text = rows.joined(separator: " ")
        let anywhere: [String]
        let nearID: [String]
        switch program {
        case .claude:
            anywhere = ["Failed to resume", "Not resumed"]
            nearID = ["was not found", "sessions matching"]
        case .codex:
            anywhere = ["No saved chat found", "Failed to resume", "is disabled while a task is in progress"]
            nearID = []
        case .agy:
            anywhere = ["Failed to resume", "is disabled while"]
            nearID = ["not found"]
        case .omp:
            anywhere = []
            nearID = ["not found"]
        case .grok:
            anywhere = ["No matches"]
            nearID = []
        case .droid:
            anywhere = ["Error loading session"]
            nearID = ["Session not found", "runs on another machine"]
        case .devin:
            anywhere = [
                "Session not found", "No session found matching", "is already in use", "has this session open",
                "from which directory", "requires an idle session",
            ]
            nearID = []
        case .pi, .opencode, .amp:
            anywhere = []
            nearID = []
        }
        let matches =
            anywhere.contains { text.localizedCaseInsensitiveContains($0) }
            || (text.localizedCaseInsensitiveContains(named)
                && nearID.contains { text.localizedCaseInsensitiveContains($0) })
        guard matches else { return nil }
        let shown = rows.filter { row in
            row.localizedCaseInsensitiveContains(named)
                || (anywhere + nearID).contains { row.localizedCaseInsensitiveContains($0) }
        }
        let message = shown.joined(separator: " ")
            .drop { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "\"" }
        return String(localized: "\(program.displayName) didn't switch: \(String(message))")
    }
}
