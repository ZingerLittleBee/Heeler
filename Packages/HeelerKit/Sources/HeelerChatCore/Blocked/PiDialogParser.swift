import Foundation
import HeelerCore

/// Reads Pi's dialogs from a visible-screen read.
///
/// At start in an untrusted project folder, Pi draws a full-width rule, the
/// title `Trust project folder?`, the folder path, a note explaining what trust
/// allows, unnumbered options (`Trust`, optional `Trust parent folder (...)`,
/// `Trust (this session only)`, `Do not trust`, `Do not trust (this session
/// only)`), a `↑↓ navigate  enter select  escape/ctrl+c cancel` hint row, and
/// a closing full-width rule. The focused option is marked with `→ `.
package enum PiDialogParser {
    package static let trustTitle = "Trust project folder?"

    private static let trustNote =
        "This allows pi to load .pi settings and resources, install missing project packages, and execute project extensions."

    private static let unknownReason = String(
        localized: "Open Pi's terminal to answer this prompt.",
        comment: "On a Blocked card that shows an excerpt of Pi's screen")

    package static func parse(_ screen: ANSIScreen) -> DialogParseResult {
        let rows = screen.rows
        guard let bottomRule = rows.indices.last(where: { isRule(rows[$0].trimmedText) }),
            rows[(bottomRule + 1)...].allSatisfy(\.isBlank),
            let topRule = rows[..<bottomRule].indices.last(where: { isRule(rows[$0].trimmedText) })
        else { return .none }
        let blocks = ((topRule + 1)..<bottomRule).split { rows[$0].isBlank }.map(Array.init)
        guard let firstBlock = blocks.first, let titleRow = firstBlock.first,
            rows[titleRow].trimmedText == trustTitle
        else { return .none }
        if let parsed = trust(blocks, rows: rows, range: topRule..<(bottomRule + 1)) {
            return .dialog(parsed)
        }
        return unrecognized(rows, in: topRule..<(bottomRule + 1))
    }

    private static func trust(_ blocks: [[Int]], rows: [ScreenRow], range: Range<Int>) -> BlockedDialog? {
        guard blocks.count == 4, blocks[0].count >= 2 else { return nil }
        // A long path wraps wherever the row ends, so its rows join as they are.
        let path = blocks[0].dropFirst().map { rows[$0].trimmedText }.joined()
        guard !path.isEmpty else { return nil }
        let note = blocks[1].map { rows[$0].trimmedText }.joined(separator: " ")
        guard note == trustNote else { return nil }
        let hint = blocks[3].map { rows[$0].trimmedText }.joined(separator: " ")
        guard hint.hasPrefix("↑↓ navigate"), hint.contains("enter select"), hint.contains("cancel") else { return nil }
        guard let options = trustOptions(blocks[2], rows: rows) else { return nil }
        let body = [path, note]
        let focus = DialogFocusState(focusedOrdinal: options.first(where: \.isFocused)?.ordinal)
        let subject = DialogSubject(workspacePath: path)
        return BlockedDialog(
            kind: .piWorkspaceTrust, title: trustTitle, sourceSuffix: nil, positionLabel: nil, body: body,
            progress: nil, options: options, rows: range,
            fingerprint: DialogFingerprint(
                program: .pi, kind: .piWorkspaceTrust, title: trustTitle, sourceSuffix: nil, body: body,
                progress: nil, options: options),
            focus: focus, subject: subject)
    }

    private static func trustOptions(_ rowIndices: [Int], rows: [ScreenRow]) -> [DialogOption]? {
        var entries: [(label: String, isFocused: Bool)] = []
        for index in rowIndices {
            let trimmed = rows[index].trimmedText
            let isFocused = trimmed.hasPrefix("→ ") || trimmed == "→"
            let text = isFocused ? String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces) : trimmed
            guard !text.isEmpty else { return nil }
            if isFocused || isKnownTrustOptionStart(text) {
                entries.append((label: text, isFocused: isFocused))
            } else if let last = entries.indices.last,
                entries[last].label.hasPrefix("Trust parent folder ("),
                !entries[last].label.hasSuffix(")"),
                !entries[last].label.hasSuffix("..."),
                !entries[last].label.hasSuffix("…")
            {
                entries[last].label += text
            } else {
                return nil
            }
        }
        var options: [DialogOption] = []
        for (offset, entry) in entries.enumerated() {
            guard let role = trustOptionRole(for: entry.label) else { return nil }
            options.append(
                DialogOption(
                    ordinal: offset + 1, number: nil, label: entry.label, role: role,
                    isFocused: entry.isFocused))
        }
        guard Set(options.map(\.label)).count == options.count,
            options.contains(where: { $0.label == "Trust" }),
            options.contains(where: { $0.label == "Do not trust" }),
            options.filter(\.isFocused).count == 1
        else { return nil }
        return options
    }

    private static func isKnownTrustOptionStart(_ text: String) -> Bool {
        text == "Trust"
            || text.hasPrefix("Trust parent folder (")
            || text == "Trust (this session only)"
            || text == "Do not trust"
            || text == "Do not trust (this session only)"
    }

    private static func trustOptionRole(for label: String) -> DialogOptionRole? {
        switch label {
        case "Trust":
            .trust
        case "Trust (this session only)":
            .approve
        case "Do not trust", "Do not trust (this session only)":
            .decline
        default:
            if label.hasPrefix("Trust parent folder ("),
                label.hasSuffix(")") || label.hasSuffix("...") || label.hasSuffix("…")
            {
                .approvePersistent
            } else {
                nil
            }
        }
    }

    private static func unrecognized(_ rows: [ScreenRow], in range: Range<Int>) -> DialogParseResult {
        let excerpt = Array(rows[range])
        let content = excerpt
            .filter { !isRule($0.trimmedText) && !$0.trimmedText.hasPrefix("↑↓ navigate") }
            .map { row in
                let trimmed = row.trimmedText
                return trimmed.hasPrefix("→ ") ? "  " + trimmed.dropFirst(2) : row.text
            }
        return .unrecognized(
            GenericDialogExcerpt(
                rows: excerpt, numbered: [:], reason: unknownReason,
                fingerprint: DialogFingerprint(program: .pi, excerptRows: content)))
    }

    private static func isRule(_ text: String) -> Bool {
        text.count >= 10 && text.allSatisfy { $0 == "─" }
    }
}
