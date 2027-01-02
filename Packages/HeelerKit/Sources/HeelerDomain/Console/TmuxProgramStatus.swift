import Foundation
import HeelerCore
import HeelerTransport

/// A tmux Pane's Program Status as its `@heeler-status` option holds it
/// (ADR 0046): OSC 7501's words joined by `:`, then the Pane's two counts. Only
/// Heeler's integrations write it, and each continues the counts it found:
/// `turn` moves when a turn ends and `blocked` on each entry into blocked, so a
/// look every few seconds still sees two turns or two questions between looks.
///
/// `plugin/test-vectors/tmux-heeler-status-v1.json` holds the format and its
/// rules, read by the app, the hook script and the Helper alike.
/// One report applied to a Pane's `@heeler-status` (`continueHeelerStatus`).
package struct TmuxStatusReport: Equatable, Sendable {
    package var state: String
    package var app: String?
    package var kind: String?
    /// Base64, as OSC 7501 carries it.
    package var message: String?

    package init(
        state: String,
        app: String? = nil,
        kind: String? = nil,
        message: String? = nil
    ) {
        self.state = state
        self.app = app
        self.kind = kind
        self.message = message
    }
}

extension ChatProgram {
    package var heelerWritesIdleAfterTmuxStop: Bool {
        switch self {
        case .claude: true
        case .codex, .pi, .omp, .agy, .droid, .opencode, .grok, .devin, .amp: false
        }
    }
}

package struct TmuxProgramStatus: Equatable, Sendable {
    /// OSC 7501's `state`, nil for a status that was cleared or never set.
    package var state: String?
    package var app: String?
    package var kind: String?
    /// Base64, as OSC 7501 carries it.
    package var message: String?
    package var turn = 0
    package var blocked = 0
    package var changedAtMilliseconds: Int?

    package var statusChangedAt: Date? {
        changedAtMilliseconds.map { Date(timeIntervalSince1970: TimeInterval($0) / 1000) }
    }

    /// A word it does not know is ignored, and a count that is missing or not
    /// a whole number reads 0.
    package init(option: String) {
        for word in option.split(separator: ":") {
            guard let equals = word.firstIndex(of: "=") else { continue }
            let key = word[..<equals]
            let value = String(word[word.index(after: equals)...])
            switch key {
            case "state": state = value.isEmpty ? nil : value
            case "app": app = value.isEmpty ? nil : value
            case "kind": kind = value.isEmpty ? nil : value
            case "msg": message = value.isEmpty ? nil : value
            case "turn": turn = Self.count(value)
            case "blocked": blocked = Self.count(value)
            case "at": changedAtMilliseconds = Self.number(value)
            default: continue
            }
        }
    }

    private static func count(_ text: String) -> Int {
        number(text) ?? 0
    }

    private static func number(_ text: String) -> Int? {
        guard !text.isEmpty, text.allSatisfy(\.isASCII), text.allSatisfy(\.isNumber) else { return nil }
        return Int(text)
    }

    /// Programs whose idle does not end a turn. These are the `app` words in
    /// `plugin/test-vectors/tmux-heeler-status-v1.json`, the same set the Helper
    /// continues counts with.
    package static let doneReporterApps: Set<String> = ["claude-code", "codex", "pi", "omp", "grok", "grok-build", "droid", "antigravity"]

    /// The option value after `report`, continuing the counts in `previous`.
    /// An unset option is an empty value. `clear` keeps only the counts. A
    /// report from another program ends nothing of the one it found.
    package static func continued(_ previous: String?, by report: TmuxStatusReport) -> String {
        let last = TmuxProgramStatus(option: previous ?? "")
        if report.state == "clear" {
            return "turn=\(last.turn):blocked=\(last.blocked)"
        }
        let app = report.app.flatMap { $0.isEmpty ? nil : $0 }
        let state = HerdrCoreAgentRule.normalizedProgramState(
            report.state, app: app, kind: report.kind, message: decodeMessage(report.message))
        let lastState = last.state.map {
            HerdrCoreAgentRule.normalizedProgramState(
                $0, app: last.app, kind: last.kind, message: decodeMessage(last.message))
        }
        let sameApp = lastState != nil && last.app == app
        let endsTurn = sameApp && (
            ((lastState == "working" || lastState == "blocked")
                && (state == "done" || state == "error"))
            || (lastState == "working" && state == "idle"
                && !doneReporterApps.contains(app ?? "")))
        let asks = state == "blocked" && !(sameApp && lastState == "blocked")
        let settled: Set<String?> = ["idle", "done"]
        let keeps = sameApp && (lastState == state || (settled.contains(lastState) && settled.contains(state)))
        var words = ["state=\(state)"]
        if let app { words.append("app=\(app)") }
        if let kind = report.kind, !kind.isEmpty { words.append("kind=\(kind)") }
        if let message = report.message, !message.isEmpty { words.append("msg=\(message)") }
        let turn = last.turn + (endsTurn ? 1 : 0)
        let blocked = last.blocked + (asks ? 1 : 0)
        let stamp = keeps ? last.changedAtMilliseconds.map { ":at=\($0)" } ?? "" : ""
        return "\(words.joined(separator: ":")):turn=\(turn):blocked=\(blocked)\(stamp)"
    }

    /// The word this status reports for an Agent of `kind`. A report whose `app`
    /// names another program Heeler knows is that program's, not this one's.
    package func word(forAgent kind: String) -> String? {
        if let app, let reported = HerdrCoreAgentRule.reportedApps[app.lowercased()], reported != kind {
            return nil
        }
        guard let state else { return nil }
        return HerdrCoreAgentRule.normalizedProgramState(
            state, app: app, kind: self.kind, message: Self.decodeMessage(message))
    }

    private static func decodeMessage(_ encoded: String?) -> String? {
        guard let encoded, !encoded.isEmpty else { return nil }
        var normalized = encoded
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = normalized.count % 4
        if remainder != 0 {
            normalized.append(String(repeating: "=", count: 4 - remainder))
        }
        guard let data = Data(base64Encoded: normalized) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
