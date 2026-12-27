import Foundation
import HeelerCore

package enum ClaudeAnswer {
    package static let folder = ".heeler/claude-answers"
    private static let openMarker = "HEELER_CLAUDE_OPEN"

    package enum Choice: Equatable, Sendable {
        case answers([String])
        case allow
        case deny
        case denyWithNote(String)
        case approvePlan(mode: String)
        case revisePlan(String)

        package var declines: Bool {
            switch self {
            case .deny, .denyWithNote, .revisePlan: true
            case .answers, .allow, .approvePlan: false
            }
        }
    }

    package struct Waiting: Equatable, Sendable {
        package let name: String
        package let input: Data

        package init(name: String, input: Data) {
            self.name = name
            self.input = input
        }
    }

    package actor Availability {
        private var offUntil: ContinuousClock.Instant?
        private let now: @Sendable () -> ContinuousClock.Instant
        private let retryAfter: Duration

        package init(
            now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
            retryAfter: Duration = .seconds(60)
        ) {
            self.now = now
            self.retryAfter = retryAfter
        }

        package var skips: Bool { offUntil.map { now() < $0 } ?? false }
        package func noteOff() { offUntil = now() + retryAfter }
    }

    package actor ProcessIDs {
        private var stored: (ids: [Int], at: ContinuousClock.Instant)?
        package init() {}

        package func ids(maxAge: Duration, load: @Sendable () async throws -> [Int]) async throws -> [Int] {
            if let stored, ContinuousClock.now - stored.at < maxAge { return stored.ids }
            let ids = try await load()
            stored = ids.isEmpty ? nil : (ids, ContinuousClock.now)
            return ids
        }
    }

    package typealias Delivery = @Sendable () async throws -> Outcome

    package static func isOff(stdout: String) -> Bool {
        stdout.split(separator: "\n").contains("HEELER_CLAUDE_OFF")
    }

    package enum Outcome: Equatable, Sendable {
        case delivered
        case absent
        case unknown
    }

    package static func choice(
        _ action: DialogAction, on dialog: BlockedDialog, request: ChatPendingRequest
    ) -> Choice? {
        switch dialog.kind {
        case .claudeQuestion:
            guard !dialog.answersHeld, request.questions.count == 1, let question = request.questions.first else { return nil }
            switch action {
            case .choose(let ordinal):
                guard !question.isMultiSelect, let option = dialog.option(ordinal), option.role == .answer,
                    question.options.indices.contains(ordinal - 1)
                else { return nil }
                return .answers([question.options[ordinal - 1].label])
            case .respond(let ordinal, let text):
                guard !question.isMultiSelect, dialog.option(ordinal)?.role == .otherText else { return nil }
                return answers(for: request, [.text(text)])
            case .submitSelection(let ordinals, let text):
                guard question.isMultiSelect else { return nil }
                return answers(for: request, [.options(Set(ordinals.map { $0 - 1 }), text: text)])
            default:
                return nil
            }
        case .claudeBash, .claudeFileEdit, .claudeFileCreate, .claudeFileRead, .claudeFetch:
            switch action {
            case .choose(let ordinal):
                switch dialog.option(ordinal)?.role {
                case .approve: return .allow
                case .decline: return .deny
                default: return nil
                }
            case .amend(let ordinal, let note):
                let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
                guard dialog.option(ordinal)?.role == .decline, !note.isEmpty else { return nil }
                return .denyWithNote(note)
            default:
                return nil
            }
        case .claudePlan:
            guard request.toolName == "ExitPlanMode" else { return nil }
            switch action {
            case .choose(let ordinal):
                switch dialog.option(ordinal)?.label {
                case "Yes, manually approve edits": return .approvePlan(mode: "default")
                case "Yes, auto-accept edits": return .approvePlan(mode: "acceptEdits")
                default: return nil
                }
            case .respond(let ordinal, let text):
                let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard dialog.option(ordinal)?.role == .otherText, !text.isEmpty else { return nil }
                return .revisePlan(text)
            default:
                return nil
            }
        default:
            return nil
        }
    }

    package static func answers(for request: ChatPendingRequest, _ answers: [QuestionFormAnswer]) -> Choice? {
        guard request.toolName == "AskUserQuestion", answers.count == request.questions.count else { return nil }
        var values: [String] = []
        for (question, answer) in zip(request.questions, answers) {
            var parts: [String] = []
            switch answer {
            case .option(let index):
                guard question.options.indices.contains(index) else { return nil }
                parts = [question.options[index].label]
            case .options(let indices, let text):
                guard indices.allSatisfy(question.options.indices.contains) else { return nil }
                parts = indices.sorted().map { question.options[$0].label }
                if let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty { parts.append(text) }
            case .text(let text):
                parts = [text.trimmingCharacters(in: .whitespacesAndNewlines)]
            case .skipped:
                return nil
            }
            let value = parts.joined(separator: ", ")
            guard !value.isEmpty else { return nil }
            values.append(value)
        }
        return .answers(values)
    }

    package static func listScript(processIDs: [Int]) -> Data {
        let script = """
            d="${HEELER_CLAUDE_ANSWERS_DIR:-$HOME/\(folder)}"
            [ -r "$d/hook.sh" ] || { echo HEELER_CLAUDE_OFF; exit 0; }
            for p in \(processIDs.map(String.init).joined(separator: " ")); do
              for f in "$d/$p".*.open; do
                [ -e "$f" ] || continue
                n=${f#"$d/"}
                n=${n%.open}
                kill -0 "${n#*.}" 2>/dev/null || continue
                echo "\(openMarker) $n"
                cat "$f"
                echo
              done
            done

            """
        return Data(script.utf8)
    }

    package static let listOpenScript = Data(
        """
        d="${HEELER_CLAUDE_ANSWERS_DIR:-$HOME/\(folder)}"
        [ -r "$d/hook.sh" ] || { echo HEELER_CLAUDE_OFF; exit 0; }
        for f in "$d"/*.*.open; do
          [ -e "$f" ] || continue
          n=${f#"$d/"}
          n=${n%.open}
          kill -0 "${n#*.}" 2>/dev/null || continue
          echo "\(openMarker) $n"
        done

        """.utf8)

    package static func openProcessIDs(stdout: String) -> Set<Int> {
        Set(
            stdout.split(separator: "\n").compactMap { line -> Int? in
                let words = line.split(separator: " ")
                guard words.count == 2, words[0] == openMarker,
                    let claude = words[1].split(separator: ".").first
                else { return nil }
                return Int(claude)
            })
    }

    package static func waiting(stdout: String) -> [Waiting] {
        let lines = stdout.split(separator: "\n", omittingEmptySubsequences: true)
        return lines.indices.compactMap { index in
            let words = lines[index].split(separator: " ")
            guard words.count == 2, words[0] == openMarker, lines.index(after: index) < lines.endIndex,
                words[1].allSatisfy({ $0.isNumber || $0 == "." })
            else { return nil }
            return Waiting(name: String(words[1]), input: Data(lines[lines.index(after: index)].utf8))
        }
    }

    package static func decision(
        _ choice: Choice, for request: ChatPendingRequest, among waiting: [Waiting]
    ) -> (name: String, payload: Data)? {
        let named = ClaudeRequestCard.name(of: request)
        let matches = waiting.filter { named == nil || $0.name == named }.compactMap { entry -> (String, [String: Any])? in
            guard let object = try? JSONSerialization.jsonObject(with: entry.input) as? [String: Any],
                object["tool_name"] as? String == request.toolName,
                let input = object["tool_input"] as? [String: Any], isCall(input, of: request)
            else { return nil }
            return (entry.name, input)
        }
        guard matches.count == 1, let (name, input) = matches.first else { return nil }
        var decision: [String: Any]
        switch choice {
        case .answers(let values):
            guard values.count == request.questions.count else { return nil }
            var updated = input
            updated["answers"] = Dictionary(
                zip(request.questions.map(\.text), values), uniquingKeysWith: { first, _ in first })
            decision = ["behavior": "allow", "updatedInput": updated]
        case .allow:
            decision = ["behavior": "allow"]
        case .deny:
            decision = ["behavior": "deny", "interrupt": true, "message": rejected]
        case .denyWithNote(let note), .revisePlan(let note):
            decision = ["behavior": "deny", "message": "\(rejected) To tell you how to proceed, the user said:\n\(note)"]
        case .approvePlan(let mode):
            decision = [
                "behavior": "allow", "updatedInput": input,
                "updatedPermissions": [["type": "setMode", "mode": mode, "destination": "session"]],
            ]
        }
        let output = ["hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": decision] as [String: Any]]
        guard let payload = try? JSONSerialization.data(withJSONObject: output, options: [.sortedKeys]) else {
            return nil
        }
        return (name, payload)
    }

    private static let rejected = "The user doesn't want to proceed with this tool use."

    private static func isCall(_ input: [String: Any], of request: ChatPendingRequest) -> Bool {
        if request.toolName == "ExitPlanMode" { return true }
        if request.toolName == "AskUserQuestion" {
            let questions = input["questions"] as? [[String: Any]] ?? []
            return questions.compactMap { $0["question"] as? String } == request.questions.map(\.text)
        }
        let summary = request.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        return ["command", "file_path", "notebook_path", "url"].contains { key in
            (input[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) == summary
        }
    }

    package static func deliveryScript(name: String, payload: Data) -> Data {
        let json = (String(data: payload, encoding: .utf8) ?? "{}").replacingOccurrences(of: "'", with: "'\\''")
        let script = """
            d="${HEELER_CLAUDE_ANSWERS_DIR:-$HOME/\(folder)}"
            n='\(name)'
            [ -e "$d/$n.open" ] || { echo HEELER_CLAUDE_ABSENT; exit 0; }
            (umask 077; printf '%s' '\(json)' > "$d/$n.tmp") && mv "$d/$n.tmp" "$d/$n.json" || { echo HEELER_CLAUDE_ABSENT; exit 0; }
            i=0
            while [ "$i" -lt 40 ]; do
              if [ -e "$d/$n.sent" ]; then rm -f "$d/$n.sent"; echo HEELER_CLAUDE_SENT; exit 0; fi
              sleep 0.1
              i=$((i + 1))
            done
            if [ -e "$d/$n.sent" ]; then rm -f "$d/$n.sent"; echo HEELER_CLAUDE_SENT; elif rm "$d/$n.json" 2>/dev/null; then echo HEELER_CLAUDE_ABSENT; else echo HEELER_CLAUDE_PENDING; fi

            """
        return Data(script.utf8)
    }

    package static func outcome(stdout: String) -> Outcome {
        let lines = stdout.split(separator: "\n").map(String.init)
        if lines.contains("HEELER_CLAUDE_SENT") { return .delivered }
        return lines.contains("HEELER_CLAUDE_ABSENT") ? .absent : .unknown
    }
}
