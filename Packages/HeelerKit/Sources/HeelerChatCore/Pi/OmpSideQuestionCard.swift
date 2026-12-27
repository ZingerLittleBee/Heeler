import Foundation
import HeelerCore

package enum OmpSideQuestionCard {
    package static func read(_ screen: ANSIScreen) -> ChatSideQuestionCard? {
        let rows = screen.rows.map(\.trimmedText)
        for bottom in rows.indices.reversed() {
            if let card = card(endingAt: bottom, in: rows) { return card }
        }
        return nil
    }

    package static func card(endingAt bottom: Int, in rows: [String]) -> ChatSideQuestionCard? {
        guard bottom >= 2, rows[bottom].hasPrefix("╰"), rows[bottom].hasSuffix("╯") else { return nil }
        var top = bottom - 1
        while !(rows[top].hasPrefix("╭") && rows[top].hasSuffix("╮")) {
            guard top > 0, rows[top].hasPrefix("│"), rows[top].hasSuffix("│") else { return nil }
            top -= 1
        }
        guard bottom - top >= 2, let question = parseHeader(rows[top]),
            let phase = parseFooter(rows[(top + 1)..<bottom])
        else { return nil }
        return ChatSideQuestionCard(question: question, phase: phase)
    }

    private static func parseHeader(_ line: String) -> String? {
        guard line.hasPrefix("╭"), line.hasSuffix("╮") else { return nil }
        var inner = line.dropFirst().dropLast()
        while inner.first == "─" || inner.first?.isWhitespace == true {
            inner = inner.dropFirst()
        }
        while inner.last == "─" || inner.last?.isWhitespace == true {
            inner = inner.dropLast()
        }
        let header = String(inner)
        guard header == "/btw" || header.hasPrefix("/btw ") else { return nil }
        var question = String(header.dropFirst(4)).trimmingCharacters(in: .whitespaces)
        if question.hasSuffix("✓ Copied") {
            question = String(question.dropLast("✓ Copied".count)).trimmingCharacters(in: .whitespaces)
        }
        return question
    }

    private static func parseFooter(_ bodyRows: ArraySlice<String>) -> ChatSideQuestionCard.Phase? {
        var footerLines: [String] = []
        for row in bodyRows.reversed() {
            let inner = String(row.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
            if inner.isEmpty {
                if !footerLines.isEmpty { break }
                continue
            }
            footerLines.append(inner)
        }
        guard !footerLines.isEmpty else { return nil }
        let footer = footerLines.reversed().joined(separator: " ")
        if footer.hasSuffix("to cancel") || footer.contains("Branching to chat") {
            return .answering
        }
        if footer.hasSuffix("to close") {
            return .answered
        }
        return nil
    }
}
