import Foundation
import HeelerCore
import HeelerExtensionCore

struct AgySwarmDigestStep: Equatable, Sendable {
    struct Call: Equatable, Sendable {
        var name: String
        var label: String?
        var changesMembers: Bool
        var goesToBackground: Bool
        var kills: String?

        init(_ call: AgyStep.Call) {
            name = call.name
            label = AgySwarmDigestText.label(of: call)
            goesToBackground =
                (call.name == "run_command" || call.name == "run_workflow")
                && !AgySwarmDigestText.isTrue(call.args?["IsDaemon"])
            let action = call.name == "swarm" ? AgySwarmDigestText.unquoted(call.args?["action"]) : nil
            changesMembers = action == "add" || action == "kill"
            if action == "kill" { kills = AgySwarmDigestText.unquoted(call.args?["name"]) }
        }

        func isWork(byCoordinator: Bool) -> Bool {
            switch name {
            case "read_board", "swarm_wait", "post_message", "update_steps": false
            case "swarm": changesMembers && !byCoordinator
            default: true
            }
        }
    }

    enum Kind: Equatable, Sendable {
        case planner(calls: [Call], model: String?)
        case result(AgyStep.Status, taskID: String?)
        case message(endedTaskID: String?, isRestart: Bool)
        case start
        case error
        case other
    }

    var index: Int
    var kind: Kind
    var date: Date?
    var failure: String?
    var rewinds: Bool

    static let startNotice = "You have just started. Your assignment"

    init?(_ step: AgyStep) {
        guard let index = step.stepIndex else { return nil }
        self.index = index
        date = step.createdAt
        rewinds = step.rewindsEarlierSteps
        switch step.kind {
        case .plannerResponse:
            kind = .planner(calls: step.calls.map(Call.init), model: step.model)
            if step.isPlannerError { failure = step.trimmedError ?? "" }
        case .toolResult:
            let taskID = step.status == .running
                ? step.content.flatMap { AgyTranscriptReducer.backgroundTaskID(in: $0) } : nil
            kind = .result(step.status, taskID: taskID)
        case .systemMessage:
            let text = step.systemMessageText ?? ""
            if text.hasPrefix(Self.startNotice) {
                kind = .start
            } else {
                kind = .message(
                    endedTaskID: AgyTranscriptReducer.taskEnd(in: step)?.taskID,
                    isRestart: text.hasPrefix(AgyTranscriptReducer.restartNotice))
            }
        case .errorMessage:
            kind = .error
            failure = step.trimmedError ?? ""
        case .userInput, .checkpoint, .ephemeral, .unknown:
            kind = .other
        }
    }
}

enum AgySwarmDigestText {
    private static let unlabeledTools: Set<String> = ["swarm", "manage_task", "schedule"]

    static func label(of call: AgyStep.Call) -> String? {
        if let summary = unquoted(call.args?["toolSummary"]) ?? unquoted(call.args?["toolAction"]) {
            return oneLine(summary)
        }
        if call.name == "run_command", let command = unquoted(call.args?["CommandLine"]) {
            return oneLine(command)
        }
        if call.name == "run_workflow", let description = unquoted(call.args?["Description"]) {
            return oneLine(description)
        }
        if call.name == "search_web", let query = unquoted(call.args?["query"]) {
            return oneLine(query)
        }
        guard let verb = fileVerb(call.name),
            let path = unquoted(call.args?["Path"]) ?? unquoted(call.args?["AbsolutePath"])
                ?? unquoted(call.args?["TargetFile"]),
            let name = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last
        else { return unlabeledTools.contains(call.name) ? nil : call.name }
        return "\(verb) \(name)"
    }

    private static func fileVerb(_ name: String) -> String? {
        if AgyToolCall.editTools.contains(name) { return "Edit" }
        if AgyToolCall.writeTools.contains(name) { return "Write" }
        return name == "read_file" || name == "view_file" ? "Read" : nil
    }

    static func isTrue(_ value: JSONValue?) -> Bool {
        switch value {
        case .bool(let flag)?: flag
        case .string(let text)?: text == "true"
        default: false
        }
    }

    static func unquoted(_ value: JSONValue?) -> String? {
        guard var raw = value?.stringValue else { return nil }
        if raw.hasPrefix("\"") {
            if let whole = decoded(raw) {
                raw = whole
            } else {
                if let cut = raw.range(of: "\n<truncated ", options: .backwards) {
                    raw = String(raw[..<cut.lowerBound])
                }
                while raw.hasSuffix("\\") { raw.removeLast() }
                raw = decoded(raw + "\"") ?? String(raw.dropFirst())
            }
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func decoded(_ text: String) -> String? {
        try? JSONDecoder().decode(String.self, from: Data(text.utf8))
    }

    static func oneLine(_ text: String, limit: Int = 96) -> String {
        let cleaned = text
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "**", with: "")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard cleaned.count > limit else { return cleaned }
        return cleaned.prefix(limit - 1).trimmingCharacters(in: .whitespaces) + "…"
    }
}
