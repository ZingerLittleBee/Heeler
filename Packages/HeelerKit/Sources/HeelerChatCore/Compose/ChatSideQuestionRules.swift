import Foundation
import HeelerCore

package enum ChatSideQuestionRules {
    package static let command = "/btw"
    package static let recordedQuestionCap = 4000
    package static let genericFailure = String(localized: "The side question failed.")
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
        if shownText.hasSuffix("...") {
            return askedText.hasPrefix(String(shownText.dropLast(3)))
        }
        return shownText == askedText || askedText.hasPrefix(shownText)
    }

    package enum Availability: Equatable, Sendable {
        case available
        case awaitingFirstMessage
        case unavailable
    }

    package static func typedRefusal(
        _ trimmed: String,
        program: ChatProgram,
        availability: Availability = .available
    ) -> ComposerRefusal? {
        guard hasCommand(program) else { return nil }
        let name = trimmed.dropFirst().prefix { !$0.isWhitespace }
        guard trimmed.hasPrefix("/"), name.lowercased() == "btw" else { return nil }
        if supports(program) {
            switch availability {
            case .available:
                return .invalidText(String(localized: "Ask this in Side Chat instead."))
            case .awaitingFirstMessage:
                return .invalidText(
                    String(localized: "Side Chat opens after the first message. Send one first, or ask in the terminal.")
                )
            case .unavailable:
                return .invalidText(String(localized: "Side Chat isn't available right now. Ask in the terminal."))
            }
        }
        return .invalidText(String(localized: "Chat can't follow \(program.chatName) side questions yet. Ask in the terminal."))
    }
}
