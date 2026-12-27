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
        case .agy:
            agy(screen.rows[((screen.rows.lastIndex(where: AgyScreen.isExitLine) ?? -1) + 1)...].map(\.trimmedText))
        case .grok:
            GrokScreen(screen).btwCard.map {
                ChatSideQuestionCard(question: $0.question, phase: $0.isAnswering ? .answering : .answered)
            }
        case .omp:
            OmpSideQuestionCard.read(screen)
        case .claude, .codex, .pi, .opencode, .droid, .devin, .amp:
            nil
        }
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
}
