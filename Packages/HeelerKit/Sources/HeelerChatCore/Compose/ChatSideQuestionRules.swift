import Foundation
import HeelerCore

package enum ChatSideQuestionRules {
    package static let command = "/btw"
    package static let recordedQuestionCap = 4000
    package static let answerCap = 32000
    package static let stuckInterval: TimeInterval = AgySwarmParser.stuckInterval

    package static func supports(_ program: ChatProgram) -> Bool {
        switch program {
        case .agy, .grok, .omp: true
        case .claude, .codex, .pi, .opencode, .droid, .devin, .amp: false
        }
    }

    package static func hasCommand(_ program: ChatProgram) -> Bool {
        switch program {
        case .pi, .amp, .opencode: false
        case .agy, .grok, .claude, .codex, .omp, .droid, .devin: true
        }
    }

    package static func confirmsOnScreen(_ program: ChatProgram) -> Bool {
        program == .grok
    }

    package static func unconfirmedAfter(_ program: ChatProgram) -> TimeInterval {
        confirmsOnScreen(program) ? stuckInterval : ChatSideChat.unconfirmedAfter
    }

    package static func validate(_ question: String, program: ChatProgram) -> ComposerRefusal? {
        let clean = ChatSendRules.removingInvisibles(question)
        guard TerminalTextSafety.containsOnlySafeScalars(clean) else {
            return .invalidText(String(localized: "The message contains terminal control characters."))
        }
        let text = normalized(clean)
        guard !text.isEmpty else {
            return .invalidText(String(localized: "Type a question first."))
        }
        if program == .grok,
            !GrokSlashCommands.tokenNamesAfterTheStart(of: "\(command) \(text)").isDisjoint(with: ["goal", "btw"])
        {
            return .invalidText(
                String(localized: "Grok Build would read /goal or /btw inside a side question as a command. Rephrase the question."))
        }
        return nil
    }

    package static func outgoingText(_ question: String) -> String {
        "\(command) \(normalized(ChatSendRules.removingInvisibles(question))) "
    }

    package static func normalized(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    package static func recorded(_ question: String) -> String {
        capped(question, maxLength: recordedQuestionCap)
    }

    package static func answer(_ text: String?) -> String? {
        guard let text else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return capped(trimmed, maxLength: answerCap)
    }

    package static func capped(_ text: String, maxLength: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > maxLength else { return trimmed }
        return String(trimmed.prefix(maxLength - 1)) + "…"
    }

    package static func matches(_ asked: String, _ recorded: String) -> Bool {
        let lhs = normalized(ChatSendRules.removingInvisibles(asked))
        let rhs = normalized(ChatSendRules.removingInvisibles(recorded))
        guard !lhs.isEmpty else { return false }
        if lhs == rhs { return true }
        guard lhs.count > recordedQuestionCap else { return false }
        return normalized(String(lhs.prefix(recordedQuestionCap - 1)) + "…") == rhs
    }

    package static func showsQuestion(_ shown: String, asked: String) -> Bool {
        let shownText = ChatSendRules.removingInvisibles(shown).filter { !$0.isWhitespace }
        let askedText = ChatSendRules.removingInvisibles(asked).filter { !$0.isWhitespace }
        guard !shownText.isEmpty, !askedText.isEmpty else { return false }
        if shownText.hasSuffix("…") {
            return askedText.hasPrefix(String(shownText.dropLast()))
        }
        return shownText == askedText || askedText.hasPrefix(shownText)
    }

    package static func typedRefusal(_ trimmed: String, program: ChatProgram) -> ComposerRefusal? {
        guard hasCommand(program) else { return nil }
        let name = trimmed.dropFirst().prefix { !$0.isWhitespace }
        guard trimmed.hasPrefix("/"), name.lowercased() == "btw" else { return nil }
        if supports(program) {
            return .invalidText(String(localized: "Ask this in Side Chat instead."))
        }
        return .invalidText(String(localized: "Chat can't follow \(program.chatName) side questions yet. Ask in the terminal."))
    }
}
