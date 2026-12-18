import Foundation
import HeelerCore

/// The reply Claude Code printed above an open question. It can stay out of
/// the transcript until the question is answered, so only the screen has it.
package enum ClaudeQuestionPreamble {
    package static func text(above top: Int, in screen: ANSIScreen) -> String? {
        var body: [String] = []
        for row in screen.rows.prefix(max(0, top)).reversed() {
            let trimmed = row.trimmedText
            if row.text.hasPrefix("● ") {
                let head = String(row.text.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                guard head.range(of: #"^[\w:-]+\(|\(MCP\)"#, options: .regularExpression) == nil else { return nil }
                return joined([head] + body.reversed())
            }
            if trimmed.hasPrefix("⎿") || (!trimmed.isEmpty && !row.text.hasPrefix(" ")) { return nil }
            body.append(trimmed)
        }
        return nil
    }

    private static func joined(_ lines: [String]) -> String? {
        var paragraphs: [String] = []
        var current = ""
        for line in lines + [""] {
            if line.isEmpty {
                if !current.isEmpty { paragraphs.append(current) }
                current = ""
            } else if current.isEmpty {
                current = line
            } else {
                let isListItem = line.range(of: #"^([-*•]|\d+\.) "#, options: .regularExpression) != nil
                current += (isListItem ? "\n" : " ") + line
            }
        }
        while let last = paragraphs.last, isToolSummary(last) { paragraphs.removeLast() }
        let text = paragraphs.joined(separator: "\n\n").replacingOccurrences(of: " · summary", with: "")
        return text.isEmpty ? nil : text
    }

    private static func isToolSummary(_ paragraph: String) -> Bool {
        paragraph.range(
            of: #"^(Ran|Read|Searched( for)?|Listed|Called|Wrote|Edited) .*\d"#, options: .regularExpression) != nil
    }

    /// Whether `conversation` already shows `preamble`, comparing letters and
    /// digits only since the terminal wraps lines and drops Markdown marks.
    package static func isShown(_ preamble: String, in conversation: [String]) -> Bool {
        let opening = comparable(preamble).prefix(48)
        return conversation.contains { comparable($0).contains(opening) }
    }

    private static func comparable(_ text: String) -> String {
        String(text.lowercased().filter { $0.isLetter || $0.isNumber })
    }
}
