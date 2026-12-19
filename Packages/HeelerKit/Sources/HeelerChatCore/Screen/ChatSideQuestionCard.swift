import Foundation
import HeelerCore

package struct ChatSideQuestionCard: Equatable, Sendable {
    package enum Phase: Equatable, Sendable {
        case answering
        case answered
    }

    package var question: String
    package var phase: Phase

    package init(question: String, phase: Phase) {
        self.question = question
        self.phase = phase
    }

    package static func read(_ screen: ANSIScreen, program: ChatProgram) -> ChatSideQuestionCard? {
        switch program {
        case .agy: agy(screen.rows[((screen.rows.lastIndex(where: AgyScreen.isExitLine) ?? -1) + 1)...].map(\.trimmedText))
        case .grok: grok(screen.rows.map { GrokScreen.withoutScrollbar($0.trimmedText) })
        case .omp: omp(screen.rows.map(\.trimmedText))
        case .claude, .codex, .pi, .opencode, .droid, .devin, .amp: nil
        }
    }

    package static func isOMPCard(endingAt bottom: Int, in rows: [ScreenRow]) -> Bool {
        guard rows.indices.contains(bottom), rows[bottom].trimmedText.hasPrefix("╰") else { return false }
        for index in stride(from: bottom - 1, through: 0, by: -1) {
            let text = rows[index].trimmedText
            if text.hasPrefix("╭") { return text.hasPrefix(cardTitle + " ") && text.hasSuffix("╮") }
            guard text.hasPrefix("│") else { return false }
        }
        return false
    }

    package func shows(_ question: String) -> Bool {
        ChatSideQuestionRules.showsQuestion(self.question, asked: question)
    }

    private static let agyBar = "┃"
    private static let agyCancelHint = "Enter/Esc to cancel"
    private static let agyDismissHint = "Enter/Esc to dismiss"

    private static func agy(_ rows: [String]) -> ChatSideQuestionCard? {
        guard
            let hintIndex = rows.lastIndex(where: { row in
                row.hasPrefix(agyBar) && (row.contains(agyCancelHint) || row.contains(agyDismissHint))
            })
        else { return nil }
        var top = hintIndex
        while top > 0, rows[top - 1].hasPrefix(agyBar) {
            top -= 1
        }
        let card = rows[top...hintIndex].map { String($0.dropFirst(agyBar.count)).trimmingCharacters(in: .whitespaces) }
        guard let first = card.first, first.hasPrefix("/btw ") || first == "/btw" else { return nil }
        var questionLines = [String(first.dropFirst(4)).trimmingCharacters(in: .whitespaces)]
        for line in card.dropFirst().dropLast() {
            if line.isEmpty { break }
            questionLines.append(line)
        }
        let question = questionLines.filter { !$0.isEmpty }.joined(separator: " ")
        let phase: Phase = rows[hintIndex].contains(agyCancelHint) ? .answering : .answered
        return ChatSideQuestionCard(question: question, phase: phase)
    }

    private static let cardTitle = "╭─ /btw"
    private static let grokEscape = "[Esc]"
    private static let grokCopy = "[Copy]"
    private static let grokAnswering = "Answering…"

    private static func grok(_ rows: [String]) -> ChatSideQuestionCard? {
        guard
            let top = rows.lastIndex(where: { row in
                row.hasPrefix(cardTitle) && row.hasSuffix("╮") && row.contains(grokEscape)
            })
        else { return nil }
        var title = String(rows[top].dropFirst(cardTitle.count).dropLast())
        title = title.trimmingCharacters(in: .whitespaces)
        for hint in [grokEscape, grokCopy] where title.hasSuffix(hint) {
            title = String(title.dropLast(hint.count)).trimmingCharacters(in: .whitespaces)
        }
        let question = trimmingRule(title)
        let body = rows.index(after: top) < rows.count ? rows[rows.index(after: top)] : ""
        let answering = body.hasPrefix("│") && body.contains(grokAnswering) && !rows[top].contains(grokCopy)
        return ChatSideQuestionCard(question: question, phase: answering ? .answering : .answered)
    }

    private static let ompCancelHint = " to cancel"
    private static let ompCloseHint = " to close"

    private static func omp(_ rows: [String]) -> ChatSideQuestionCard? {
        guard
            let top = rows.lastIndex(where: { row in
                row.hasPrefix(cardTitle + " ") && row.hasSuffix("╮")
            })
        else { return nil }
        guard
            let bottom = rows[(top + 1)...].firstIndex(where: { $0.hasPrefix("╰") && $0.hasSuffix("╯") }),
            bottom > top + 1
        else { return nil }
        let footer = String(rows[bottom - 1].dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        let phase: Phase
        if footer.hasSuffix(ompCancelHint) {
            phase = .answering
        } else if footer.hasSuffix(ompCloseHint) {
            phase = .answered
        } else {
            return nil
        }
        let title = String(rows[top].dropFirst(cardTitle.count).dropLast())
        return ChatSideQuestionCard(question: trimmingRule(title), phase: phase)
    }

    private static func trimmingRule(_ title: String) -> String {
        var text = Substring(title)
        while let last = text.last, last == "─" || last.isWhitespace {
            text = text.dropLast()
        }
        return String(text).trimmingCharacters(in: .whitespaces)
    }
}
