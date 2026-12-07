import Foundation

package struct ClaudeSideNote: Sendable, Hashable {
    package struct Choice: Sendable, Hashable {
        package let key: Character
        package let label: String
    }

    package let title: String?
    package let text: String
    package let choices: [Choice]

    package func choice(typed text: String) -> Choice? {
        guard text.count == 1 else { return nil }
        return choices.first { String($0.key) == text }
    }

    private static let titles = ["Heads up", "You should know"]
    private static let feedbackLabels: Set<String> = [
        "That was helpful", "Not relevant", "Couldn\u{2019}t understand", "Didn\u{2019}t understand",
        "Didn\u{2019}t read", "Turn off suggestions",
    ]
    private static let reach = 24

    package static func read(_ screen: ANSIScreen) -> ClaudeSideNote? {
        guard let box = ClaudeInputBox.locate(in: screen) else { return nil }
        let rows = screen.rows
        let floor = max(0, box.topRule - reach)
        guard let last = (floor..<box.topRule).reversed().first(where: { ChoiceRow(rows[$0]) != nil }) else {
            return nil
        }
        var first = last
        while first > floor, ChoiceRow(rows[first - 1]) != nil { first -= 1 }
        let choiceRows = (first...last).compactMap { ChoiceRow(rows[$0]) }
        let found = choiceRows.flatMap(\.choices)
        guard Set(found.map(\.key)).count == found.count, Set(found.map(\.ink)).count == 1 else { return nil }

        let band = (max(0, first - reach)..<first).reversed().prefix(while: { ChoiceRow(rows[$0]) == nil })
        let lead = band.first { leadTitle(of: rows[$0]) != nil }
        guard lead != nil || !Set(found.map(\.label)).isDisjoint(with: feedbackLabels) else { return nil }
        var title: String?
        var paragraphs: [String] = []
        if let lead, let name = leadTitle(of: rows[lead]) {
            title = name
            var paragraph: [String] = [String(rows[lead].trimmedText.dropFirst(name.count + 3))]
            for row in rows[(lead + 1)..<first] {
                if row.isBlank {
                    if !paragraph.isEmpty { paragraphs.append(paragraph.joined(separator: " ")) }
                    paragraph = []
                } else {
                    paragraph.append(row.trimmedText)
                }
            }
            if !paragraph.isEmpty { paragraphs.append(paragraph.joined(separator: " ")) }
        }
        if let leading = choiceRows.first?.leading { paragraphs.append(leading) }
        return ClaudeSideNote(
            title: title,
            text: paragraphs.filter { !$0.isEmpty }.joined(separator: "\n\n"),
            choices: found.map { Choice(key: $0.key, label: $0.label) })
    }

    private static func leadTitle(of row: ScreenRow) -> String? {
        let text = row.trimmedText
        return titles.first { text.hasPrefix("\($0) · ") }
    }

    private struct ChoiceRow {
        struct Found {
            let key: Character
            let label: String
            let ink: ScreenColor
        }

        let leading: String?
        let choices: [Found]

        init?(_ row: ScreenRow) {
            let cells = row.runs.flatMap { run in run.text.map { (character: $0, style: run.style) } }
            let isBlank = { (index: Int) in ScreenRow.isBlank(cells[index].character) }
            let starts = cells.indices.filter { index in
                guard cells[index].character.isASCII, cells[index].character.isNumber,
                    let ink = cells[index].style.foreground, index + 3 < cells.count,
                    cells[index + 1].character == ":", isBlank(index + 2), !isBlank(index + 3),
                    cells[index + 3].style.foreground != ink
                else { return false }
                return (0..<index).allSatisfy(isBlank) || (index >= 2 && isBlank(index - 1) && isBlank(index - 2))
            }
            guard let firstStart = starts.first else { return nil }
            let text = { (range: Range<Int>) in
                String(cells[range].map { $0.character }).trimmingCharacters(in: .whitespaces)
            }
            var found: [Found] = []
            for (offset, start) in starts.enumerated() {
                let end = offset + 1 < starts.count ? starts[offset + 1] : cells.count
                guard let ink = cells[start].style.foreground else { return nil }
                found.append(Found(key: cells[start].character, label: text((start + 3)..<end), ink: ink))
            }
            let leading = text(0..<firstStart)
            self.leading = leading.isEmpty ? nil : leading
            choices = found
        }
    }
}
