import Foundation
import HeelerCore

package struct AgentSessionSettings: Equatable, Sendable {
    package var model: String?
    package var permissionMode: String?
    package var effort: String? = nil

    package init(model: String? = nil, permissionMode: String? = nil, effort: String? = nil) {
        self.model = model
        self.permissionMode = permissionMode
        self.effort = effort
    }

    package var modelLine: String? {
        guard let model, !model.isEmpty else { return nil }
        let title = Self.modelTitle(model)
        guard let effort, !effort.isEmpty else { return title }
        return "\(title) · \(effort)"
    }

    package var notablePermissionMode: String? {
        guard let permissionMode, !permissionMode.isEmpty, permissionMode != "default" else { return nil }
        return permissionMode
    }

    package static func modelTitle(_ id: String) -> String {
        if let choice = modelChoices.first(where: { $0.id == id.lowercased() }) { return choice.title }
        let base = String(id.split(separator: "[").first ?? Substring(id))
        guard base.hasPrefix("claude-") else { return id }
        let words: [String] = base.dropFirst("claude-".count).split(separator: "-").map(String.init)
            .filter { !($0.count == 8 && $0.allSatisfy(\.isNumber)) }
        guard let family = words.first, family.allSatisfy(\.isLetter) else { return id }
        let version: String = words.dropFirst().joined(separator: ".")
        return family.prefix(1).uppercased() + family.dropFirst() + (version.isEmpty ? "" : " " + version)
    }

    package static func permissionTitle(_ mode: String) -> String {
        switch mode {
        case "": String(localized: "Permission")
        case "default": "manual"
        case "bypassPermissions": "bypass"
        case "acceptEdits": "accept edits"
        case "plan": "plan"
        case "dontAsk": "don't ask"
        case "auto": "auto"
        default: mode
        }
    }

    package static let permissionChoices = ["default", "acceptEdits", "plan", "bypassPermissions", "auto"]

    package static let modelChoices: [(id: String, title: String)] = [
        ("opus", "Opus"), ("sonnet", "Sonnet"), ("haiku", "Haiku"), ("fable", "Fable"),
    ]

    package static func model(_ model: String?, is choice: String) -> Bool {
        guard let model else { return false }
        let title = modelTitle(model).lowercased()
        return title == choice || title.hasPrefix(choice + " ")
    }

    package struct Outcome: Equatable {
        package var echoes = 0
        package var result: Bool?
        package var value: String?

        package init(of command: String, done: String, kept: String, on screen: ANSIScreen) {
            let rows = screen.rows.map(\.text)
            let echoRows = rows.indices.filter { rows[$0].contains(command) }
            echoes = echoRows.count
            guard let last = echoRows.last else { return }
            for row in rows[(last + 1)...] {
                if let range = row.range(of: done) {
                    result = true
                    let confirmed = row[range.upperBound...].trimmingCharacters(in: .whitespaces)
                        .replacing(/\ and saved as your default for new sessions$/, with: "")
                    value = confirmed.isEmpty ? nil : confirmed
                    return
                }
                if row.contains(kept) { result = false; return }
            }
        }

        package func answered(since before: Outcome) -> Bool? {
            echoes > before.echoes ? result : nil
        }
    }

    package static let effortChoices = ["low", "medium", "high", "xhigh", "max"]

    package static func welcomeModel(onScreen screen: ANSIScreen) -> String? {
        let rows = screen.rows.map(\.text)
        guard let header = rows.prefix(4).firstIndex(where: { $0.wholeMatch(of: /^\s*[▐▛█▌]+\s+Claude Code v[0-9.]+\s*$/) != nil }),
            rows.indices.contains(header + 1),
            let model = rows[header + 1].wholeMatch(of: /^\s*[▝▜█▀]+\s+(.+?)\s+·\s+.+$/)
        else { return nil }
        let rest = rows.dropFirst(header + 3).prefix { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("─") }
        guard rest.allSatisfy({
            $0.trimmingCharacters(in: .whitespaces).isEmpty
                || $0.wholeMatch(of: /^\s*◐ (low|medium|high|xhigh|max) · \/effort\s*$/) != nil
        }) else { return nil }
        return String(model.1)
    }

    package static func permissionMode(onScreen screen: ANSIScreen) -> String? {
        let rows = screen.rows.map(\.text)
        let isRule = { (row: String) in
            let trimmed = row.trimmingCharacters(in: .whitespaces)
            return trimmed.count >= 10 && trimmed.allSatisfy { $0 == "─" || $0 == "━" }
        }
        let below = rows.lastIndex(where: isRule).map { Array(rows[($0 + 1)...]) }
            ?? rows.last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }).map { [$0] } ?? []
        let footer = below.joined(separator: "\n").lowercased()
        if footer.contains("bypass permissions on") { return "bypassPermissions" }
        if footer.contains("accept edits on") { return "acceptEdits" }
        if footer.contains("plan mode on") { return "plan" }
        if footer.contains("auto mode on") { return "auto" }
        if footer.contains("manual mode on") || footer.contains("? for shortcuts") { return "default" }
        return nil
    }
}
