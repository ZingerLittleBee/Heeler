import Foundation
import HeelerCore

package enum OmpSideQuestionCard {
    package static func read(_ screen: ANSIScreen) -> ChatSideQuestionCard? {
        let rows = screen.rows.map(\.trimmedText)
        for bottom in rows.indices.reversed() {
            let end = rows[bottom]
            guard end.hasPrefix("╰"), end.hasSuffix("╯"), bottom >= 2 else { continue }
            var top = bottom - 1
            var validBody = true
            while top >= 0 {
                let line = rows[top]
                if line.hasPrefix("╭"), line.hasSuffix("╮") {
                    break
                }
                guard line.hasPrefix("│"), line.hasSuffix("│") else {
                    validBody = false
                    break
                }
                top -= 1
            }
            guard validBody, top >= 0, bottom - top >= 2 else { continue }
            guard let question = parseHeader(rows[top]) else { continue }
            guard let phase = parseFooter(rows[(top + 1)..<bottom]) else { continue }
            return ChatSideQuestionCard(question: question, phase: phase)
        }
        return nil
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
