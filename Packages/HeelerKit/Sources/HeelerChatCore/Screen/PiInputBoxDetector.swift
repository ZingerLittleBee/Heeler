import Foundation
import HeelerCore

/// Positively recognizes the stock Pi rule editor above its footer and OMP's
/// box/band composers. Custom extension editors, completion lists, Vim
/// cursors and other OMP composer shapes remain in the terminal rather than
/// guessing Enter's role.
package enum PiInputBoxDetector {
    package static func detect(_ screen: ANSIScreen, program: ChatProgram) -> InputBoxState {
        if program == .omp {
            if let band = ompBand(screen) { return band }
            if isOMPBtwHistoryOverlay(screen) { return .overlay("BTW history") }
        }
        let rows = screen.rows
        // Prefer the last editor on screen; rules in a tool's output above
        // it must never be mistaken for the input box.
        for bottom in rows.indices.reversed() {
            let end = rows[bottom].trimmedText
            let isRule = rule(end)
            let isBox = program == .omp && end.hasPrefix("╰") && end.hasSuffix("╯")
            guard isRule || isBox else { continue }
            var top = bottom - 1
            while top >= 0, bottom - top <= 12 {
                let start = rows[top].trimmedText
                if (isRule && (rule(start) || (program == .pi && piWorkingRule(rows[top], above: rows[bottom]))))
                    || (isBox && start.hasPrefix("╭") && start.hasSuffix("╮"))
                {
                    break
                }
                top -= 1
            }
            guard top >= 0, bottom - top <= 12 else { continue }
            let input = isBox ? Array(rows[(top + 1)...bottom]) : Array(rows[(top + 1)..<bottom])
            guard !input.isEmpty else { continue }
            let hasCursor = input.contains { row in
                row.runs.contains { $0.style.isReverse }
                    || (program == .omp && row.text.contains("▏"))
            }
            guard hasCursor else { continue }
            if program == .pi {
                let widgets = rows.indices.dropFirst(bottom + 1).filter { piWidgetRow(rows[$0]) }
                let below = rows.indices.dropFirst(bottom + 1).filter { widgets.count != 1 || $0 != widgets[0] }
                if let selected = below.first(where: { piSelectedRow(rows[$0].trimmedText) }) {
                    return .overlay(rows[selected].trimmedText)
                }
                if let stats = below.firstIndex(where: { piStats(rows[$0].trimmedText) }) {
                    if stats > 1 { return .overlay(rows[below[0]].trimmedText) }
                } else if top > 0, piStatusRow(rows[top - 1]) {
                    if let extra = below.first(where: { !rows[$0].isBlank }) {
                        return .overlay(rows[extra].trimmedText)
                    }
                } else {
                    return .unknown(String(localized: "Pi's footer is not recognized. Continue in the Agent terminal."))
                }
            } else {
                // Every nonblank row below OMP's editors is footer chrome.
                // Suggestions or an extension popup suspend sending.
                for row in rows.dropFirst(bottom + 1) where !row.isBlank {
                    let text = row.trimmedText
                    if text.hasPrefix("❯") || text.hasPrefix(">") || text.hasPrefix("/")
                        || text.lowercased().contains("esc to") || text.lowercased().contains("escape to")
                    {
                        return .overlay(text)
                    }
                }
            }
            var text: [String] = []
            for (offset, row) in input.enumerated() {
                var value = program == .pi && offset == 0 ? piWithoutPromptMarker(row).text : row.text
                if isBox {
                    let trimmed = value.trimmingCharacters(in: .whitespaces)
                    guard trimmed.hasPrefix("│") || trimmed.hasPrefix("╰") else {
                        return .unknown(String(localized: "The OMP editor is not recognized."))
                    }
                    value = String(trimmed.dropFirst())
                    if value.last == "│" || value.last == "╯" { value.removeLast() }
                    if value.hasPrefix("─") { value.removeFirst() }
                    if value.hasSuffix("─") { value.removeLast() }
                }
                // OMP's software insertion caret is chrome, not input.
                if program == .omp, value.trimmingCharacters(in: .whitespaces) == "▏" { value = "" }
                let trimmed = value.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty { text.append(trimmed) }
            }
            let draft = text.joined(separator: "\n")
            if draft.hasPrefix("!") { return .shellMode(draft) }
            // Pi's empty editor is exactly one row; extra blank rows are
            // newlines the user typed.
            if draft.isEmpty, program == .pi, input.count != 1 { return .text(draft) }
            return draft.isEmpty ? .empty(placeholder: nil) : .text(draft)
        }
        return .unknown(
            String(localized: "The \(program == .pi ? "Pi" : "Oh My Pi") input box is not recognized. Continue in the Agent terminal."))
    }

    /// OMP draws its default composer as a filled status band followed by
    /// an unboxed `╰─ ` prompt; agent.read omits the hardware cursor. The
    /// band's leading segment says whether OMP takes a message: idle shows
    /// `π > ` (18.10.4 unicode preset), `π-<profile> > ` under a profile
    /// (18.13.3, Linux and Windows), or U+E0B6 then U+F0D57 (18.11.1
    /// nerd preset, plan mode included); a running turn swaps that glyph
    /// for a braille spinner and elapsed time. Any other band, such as the
    /// ASCII preset or a focused subagent, stays unrecognized. Approval
    /// and ask panels sit directly on the band without replacing the
    /// prompt. Every row after the prompt is consumed so a multiline draft
    /// cannot look empty.
    private static func ompBand(_ screen: ANSIScreen) -> InputBoxState? {
        let rows = screen.rows
        guard let prompt = rows.indices.last(where: { isOMPPrompt(rows[$0]) }), prompt > 0 else { return nil }
        let band = rows[prompt - 1]
        guard isOMPStatusBand(band) else { return nil }
        let header = band.trimmedText
        guard ompIdleBand(header) || ompSpinnerBand(header) else { return nil }
        if prompt > 1, rows[prompt - 2].trimmedText.hasSuffix("╯"),
            OmpSideQuestionCard.card(endingAt: prompt - 2, in: rows.map(\.trimmedText)) == nil
        {
            return .overlay(rows[prompt - 2].trimmedText)
        }
        var lines: [String] = []
        for index in prompt..<rows.count {
            let row = rows[index]
            let value = index == prompt
                ? String(withoutGhost(withoutOMPHint(row)).text.dropFirst(3))
                : row.text
            let text = value.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            if index > prompt, !row.text.hasPrefix("   ") {
                return .overlay(text)
            }
            if text == "▏" { continue }
            lines.append(text)
        }
        let draft = lines.joined(separator: "\n")
        if draft.hasPrefix("!") { return .shellMode(draft) }
        if !draft.isEmpty { return .text(draft) }
        return .empty(placeholder: nil)
    }

    /// OMP's unboxed `╰─` prompt row under the status band.
    package static func isOMPPrompt(_ row: ScreenRow) -> Bool {
        // herdr pads ANSI rows to the pane width; a trimmed read ends at `╰─`.
        row.text.hasPrefix("╰─ ") || row.text == "╰─"
    }

    /// OMP's status band: a filled row with rules and a context gauge.
    package static func isOMPStatusBand(_ row: ScreenRow) -> Bool {
        row.text.contains("─") && row.text.range(of: #"\d{1,3}%"#, options: .regularExpression) != nil
            && row.runs.contains { $0.style.background != nil }
    }

    private static func isOMPBtwHistoryOverlay(_ screen: ANSIScreen) -> Bool {
        let nonBlank = screen.rows.map(\.trimmedText).filter { !$0.isEmpty }
        guard let first = nonBlank.first, let last = nonBlank.last else { return false }
        return first.hasPrefix("╭─ BTW history") && first.hasSuffix("╮")
            && last.hasPrefix("╰") && last.hasSuffix("╯")
    }

    private static func ompIdleBand(_ header: String) -> Bool {
        header.hasPrefix("\u{E0B6} \u{F0D57} ") || header.prefixMatch(of: #/π(?:-[^\s>]+)? > /#) != nil
    }

    private static func ompSpinnerBand(_ header: String) -> Bool {
        let scalars = Array(header.unicodeScalars.prefix(3))
        return scalars.count == 3 && scalars[0] == "\u{E0B6}" && scalars[1] == " "
            && (0x2800...0x28FF).contains(scalars[2].value)
    }

    private static func withoutGhost(_ row: ScreenRow) -> ScreenRow {
        var runs = row.runs
        while let last = runs.last, last.style.isDim || last.text.allSatisfy(ScreenRow.isBlank) {
            runs.removeLast()
        }
        return ScreenRow(index: row.index, runs: runs)
    }

    private static func withoutOMPHint(_ row: ScreenRow) -> ScreenRow {
        var runs = row.runs
        while let last = runs.last, last.text.allSatisfy(ScreenRow.isBlank) { runs.removeLast() }
        guard let hint = runs.last, hint.style.isItalic,
            hint.text.range(of: #"(?:to change thinking effort|to see \d+ running agents?)\s*$"#,
                options: .regularExpression) != nil
        else { return row }
        runs.removeLast()
        var gap = 0
        while let last = runs.popLast() {
            var trimmed = last.text
            while let ch = trimmed.last, ScreenRow.isBlank(ch) || ompHintIcons.contains(ch) {
                gap = ScreenRow.isBlank(ch) ? gap + 1 : 0
                trimmed.removeLast()
            }
            if !trimmed.isEmpty {
                runs.append(ScreenRun(text: trimmed, style: last.style, column: last.column, width: last.width))
                break
            }
        }
        return gap >= 2 ? ScreenRow(index: row.index, runs: runs) : row
    }

    private static let ompHintIcons: Set<Character> = ["\u{F0636}", "\u{F0312}", "\u{21E7}", "\u{21E5}"]

    private static func piGauge(_ text: String) -> Bool {
        text.range(of: #"(?:\d+(?:\.\d+)?%|\?)\s*/\s*\d+(?:\.\d+)?[kKmM]?"#, options: .regularExpression) != nil
            || text.range(
                of: #"\d+(?:\.\d+)?[kKmM]?\s*/\s*\d+(?:\.\d+)?[kKmM]?\s*\(\d+(?:\.\d+)?%\)"#,
                options: .regularExpression) != nil
            || text.range(of: #"[▱▰░▒▓█]{6,}\s*\d+(?:\.\d+)?%"#, options: .regularExpression) != nil
    }

    private static func piStats(_ text: String) -> Bool {
        if piGauge(text) { return true }
        guard text.hasSuffix("..."), let first = text.first else { return false }
        return first.isNumber || "↑↓RWC$?".contains(first)
    }

    private static func piStatusRow(_ row: ScreenRow) -> Bool {
        piStyled(row)
            && row.trimmedText.range(
                of: #"\d+(?:\.\d+)?[kKmM]?\s*/\s*\d+(?:\.\d+)?[kKmM]?\s*\(\d+(?:\.\d+)?%\)"#,
                options: .regularExpression) != nil
    }

    private static func piStyled(_ row: ScreenRow) -> Bool {
        row.runs.contains { !$0.text.allSatisfy(ScreenRow.isBlank) && ($0.style.foreground != nil || $0.style.isDim) }
    }

    private static func piWidgetRow(_ row: ScreenRow) -> Bool {
        row.trimmedText.hasPrefix("↳ ") && piStyled(row)
    }

    private static func piSelectedRow(_ text: String) -> Bool {
        text.hasPrefix("→ ") || text.hasPrefix("❯ ")
    }

    private static func piWithoutPromptMarker(_ row: ScreenRow) -> ScreenRow {
        guard let index = row.runs.firstIndex(where: { !$0.text.allSatisfy(ScreenRow.isBlank) }),
            index + 1 < row.runs.count
        else { return row }
        let run = row.runs[index]
        let next = row.runs[index + 1]
        let isMarker = (run.text == ">" && run.column == 1) || (run.text == "❯" && run.column <= 1)
        guard isMarker, run.style.foreground != nil || run.style.isDim, !run.style.isReverse,
            next.text.first.map(ScreenRow.isBlank) == true, !next.style.isReverse, next.style != run.style
        else { return row }
        var runs = row.runs
        runs.remove(at: index)
        return ScreenRow(index: row.index, runs: runs)
    }

    private static func rule(_ text: String) -> Bool {
        text.count >= 10 && text.allSatisfy { $0 == "─" }
    }

    private static func piExtent(_ row: ScreenRow) -> ClosedRange<Int>? {
        guard let first = row.runs.first(where: { !$0.text.allSatisfy(ScreenRow.isBlank) }),
            let last = row.runs.last(where: { !$0.text.allSatisfy(ScreenRow.isBlank) })
        else { return nil }
        let lower = first.column + first.text.prefix(while: ScreenRow.isBlank).count
        let upper = last.endColumn - last.text.reversed().prefix(while: ScreenRow.isBlank).count
        return lower...upper
    }

    private static func piWorkingRule(_ row: ScreenRow, above bottom: ScreenRow) -> Bool {
        guard row.trimmedText.range(of: "^──+ [^\\s─↑↓←→0-9A-Za-z] .+ ─+$", options: .regularExpression) != nil,
            let span = piExtent(row), let base = piExtent(bottom)
        else { return false }
        return span.lowerBound == base.lowerBound && abs(span.upperBound - base.upperBound) <= 2
    }
}
