import Foundation
import HeelerCore

package enum CodexRequestCard {
    private static let commandMethod = "item/commandExecution/requestApproval"
    private static let editMethod = "item/fileChange/requestApproval"
    private static let questionMethod = "item/tool/requestUserInput"
    private static let amendment = "acceptWithExecpolicyAmendment"
    private static let otherLabel = "None of the above"

    package static func built(from waiting: AgentRequest.Open) -> AgentRequest.Built? {
        guard let body = (try? JSONSerialization.jsonObject(with: waiting.input)) as? [String: Any],
            let request = body["request"] as? [String: Any], let method = request["method"] as? String,
            let params = request["params"] as? [String: Any]
        else { return nil }
        let entry = ChatEntryID("\(AgentRequest.entryPrefix)\(waiting.name)")
        switch method {
        case commandMethod:
            return command(params, name: waiting.name, entry: entry)
        case editMethod:
            return edit(params, paths: body["paths"] as? [String] ?? [], name: waiting.name, entry: entry)
        case questionMethod:
            return question(params, name: waiting.name, entry: entry)
        default:
            return nil
        }
    }

    private static func command(_ params: [String: Any], name: String, entry: ChatEntryID) -> AgentRequest.Built? {
        guard let raw = params["command"] as? String else { return nil }
        let actions = (params["commandActions"] as? [[String: Any]] ?? []).compactMap { $0["command"] as? String }
        let shown = shownCommand(raw: raw, actions: actions)
        let offered = params["availableDecisions"] as? [Any] ?? []
        guard params["networkApprovalContext"] as? [String: Any] == nil else { return nil }
        var options = [approve("Yes, proceed", shortcut: "y", role: .approve)]
        if offered.contains(where: { $0 as? String == "acceptForSession" }) {
            options.append(approve("Yes, and don't ask again this session", shortcut: "a", role: .approvePersistent))
        }
        let rules = offered.compactMap { ($0 as? [String: Any])?[amendment] as? [String: Any] }
        if rules.count == 1, let words = rules[0]["execpolicy_amendment"] as? [String], !words.isEmpty {
            options.append(
                approve(
                    "Yes, and don't ask again for commands that start with `\(words.joined(separator: " "))`",
                    shortcut: "p", role: .approvePersistent))
        }
        if offered.contains(where: { $0 as? String == "decline" }) {
            options.append(approve("No, continue without running it", shortcut: "d", role: .decline))
        }
        options.append(approve("No, and tell Codex what to do differently", shortcut: "esc", role: .decline))
        let reason = (params["reason"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        var subject = DialogSubject(command: shown, commandRows: [shown])
        subject.reason = reason
        let request = ChatPendingRequest(
            entryID: entry, callID: nil, kind: .command, toolName: "exec_command", summary: shown, detail: reason)
        return built(
            name: name, kind: .codexExec, title: "Would you like to run the following command?",
            body: ["$ \(shown)"] + (reason.map { ["Reason: \($0)"] } ?? []),
            progress: nil, options: options, subject: subject, request: request)
    }

    private static func edit(_ params: [String: Any], paths: [String], name: String, entry: ChatEntryID)
        -> AgentRequest.Built?
    {
        guard !paths.isEmpty else { return nil }
        var options = [
            approve("Yes, proceed", shortcut: "y", role: .approve),
            approve("Yes, and don't ask again for these files", shortcut: "a", role: .approvePersistent),
            approve("No, continue without applying it", shortcut: "d", role: .decline),
            approve("No, and tell Codex what to do differently", shortcut: "esc", role: .decline),
        ]
        if let offered = params["availableDecisions"] as? [Any], !offered.isEmpty {
            options = options.filter { option in
                switch option.shortcut {
                case "a": offered.contains { $0 as? String == "acceptForSession" }
                case "d": offered.contains { $0 as? String == "decline" }
                default: true
                }
            }
        }
        let reason = (params["reason"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        var subject = DialogSubject()
        subject.destinations = paths
        subject.filePath = paths.first
        subject.reason = reason
        let request = ChatPendingRequest(
            entryID: entry, callID: nil, kind: .fileEdit, toolName: "apply_patch", summary: paths.joined(separator: ", "),
            detail: reason)
        return built(
            name: name, kind: .codexPatch, title: "Would you like to make the following edits?",
            body: paths.map { "Destination: \($0)" } + (reason.map { ["Reason: \($0)"] } ?? []), progress: nil,
            options: options, subject: subject, request: request)
    }

    private static func question(_ params: [String: Any], name: String, entry: ChatEntryID) -> AgentRequest.Built? {
        guard let questions = params["questions"] as? [[String: Any]], questions.count == 1, let first = questions.first,
            first["id"] is String, let text = first["question"] as? String, !text.isEmpty,
            first["isSecret"] as? Bool != true,
            let offered = first["options"] as? [[String: Any]]
        else { return nil }
        let answers = offered.compactMap { option -> (label: String, detail: String?)? in
            guard let label = option["label"] as? String, !label.isEmpty else { return nil }
            return (label, (option["description"] as? String).flatMap { $0.isEmpty ? nil : $0 })
        }
        guard !answers.isEmpty, answers.count == offered.count else { return nil }
        var options = answers.enumerated().map { index, answer in
            DialogOption(
                ordinal: index + 1, number: index + 1, label: answer.label, detail: answer.detail, role: .answer,
                isFocused: index == 0)
        }
        if first["isOther"] as? Bool == true {
            options.append(
                DialogOption(ordinal: options.count + 1, number: options.count + 1, label: otherLabel, role: .otherText))
        }
        var subject = DialogSubject()
        subject.question = text
        let header = (first["header"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let question = ChatQuestion(
            id: first["id"] as? String, header: header, text: text,
            options: answers.map { ChatQuestion.Option(label: $0.label, detail: $0.detail) })
        let request = ChatPendingRequest(
            entryID: entry, callID: nil, kind: .question, toolName: "request_user_input", summary: text,
            questions: [question])
        return built(
            name: name, kind: .codexQuestion, title: text, body: [], progress: "Question 1/1", options: options,
            subject: subject, request: request)
    }

    private static func shownCommand(raw: String, actions: [String]) -> String {
        guard actions.count == 1, let action = actions.first, !action.isEmpty,
            let script = unwrappedShellScript(raw), script == action
        else { return raw }
        return action
    }

    private static func unwrappedShellScript(_ command: String) -> String? {
        guard let words = splitShellWords(command) else { return nil }
        return CodexToolSummary.shellScript(words)
    }

    private static func splitShellWords(_ command: String) -> [String]? {
        var words: [String] = []
        var current = ""
        var hasWord = false
        var quote: Character?
        var index = command.startIndex
        while index < command.endIndex {
            let char = command[index]
            index = command.index(after: index)
            if let active = quote {
                if char == active {
                    quote = nil
                } else if active == "\"", char == "\\" {
                    guard index < command.endIndex else { return nil }
                    let next = command[index]
                    if next == "\"" || next == "\\" || next == "$" || next == "`" {
                        current.append(next)
                        index = command.index(after: index)
                    } else {
                        current.append(char)
                    }
                } else {
                    current.append(char)
                }
                continue
            }
            if char.isWhitespace {
                if hasWord {
                    words.append(current)
                    current = ""
                    hasWord = false
                }
            } else if char == "'" || char == "\"" {
                quote = char
                hasWord = true
            } else if char == "\\" {
                guard index < command.endIndex else { return nil }
                current.append(command[index])
                index = command.index(after: index)
                hasWord = true
            } else if "|&;<>()$`".contains(char) {
                return nil
            } else {
                current.append(char)
                hasWord = true
            }
        }
        guard quote == nil else { return nil }
        if hasWord { words.append(current) }
        return words
    }

    private static func approve(_ label: String, shortcut: String, role: DialogOptionRole) -> DialogOption {
        DialogOption(ordinal: 0, number: nil, label: label, shortcut: shortcut, role: role)
    }

    private static func built(
        name: String, kind: BlockedDialogKind, title: String, body: [String], progress: String?,
        options raw: [DialogOption], subject: DialogSubject, request: ChatPendingRequest
    ) -> AgentRequest.Built {
        let options = raw.enumerated().map { index, option in
            DialogOption(
                ordinal: index + 1, number: option.number ?? index + 1, label: option.label, detail: option.detail,
                shortcut: option.shortcut, role: option.role, isFocused: index == 0)
        }
        let dialog = BlockedDialog(
            kind: kind, title: title, sourceSuffix: nil, positionLabel: nil, body: body, progress: progress,
            options: options, rows: 0..<0,
            fingerprint: DialogFingerprint(
                program: .codex, kind: kind, title: title, sourceSuffix: nil, body: body, progress: progress,
                options: options),
            focus: DialogFocusState(focusedOrdinal: 1), subject: subject)
        return AgentRequest.Built(name: name, dialog: dialog, request: request)
    }
}
