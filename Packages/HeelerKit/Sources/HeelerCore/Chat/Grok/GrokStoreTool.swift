import Foundation
import HeelerExtensionCore

package struct GrokStoreTool: Sendable {
    package var name: String
    package var kind: String?
    package var label: String?
    package var input: [String: GrokStoreValue] = [:]
    package var preview: GrokStoreValue?

    package var isSpawn: Bool { name == "spawn_subagent" }

    private init(
        _ name: String, kind: String? = nil, label: String? = nil, input: [String: GrokStoreValue?] = [:],
        preview: GrokStoreValue? = nil
    ) {
        self.name = name
        self.kind = kind
        self.label = label
        self.input = input.compactMapValues(\.self)
        self.preview = preview
    }

    private static func text(_ value: String?) -> GrokStoreValue? {
        value?.nonEmpty.map { .string($0) }
    }

    package static func joined(_ parts: String?...) -> String? {
        let parts = parts.compactMap { $0?.nonEmpty }
        guard var text = parts.first else { return nil }
        for part in parts.dropFirst() { text += text.hasSuffix("\n") ? part : "\n" + part }
        return text
    }

    private static func words(_ name: String) -> String {
        let words = name.replacingOccurrences(of: "_", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    package init(finished number: Int, _ call: GrokStoreMessage) {
        let args = call.message(1) ?? GrokStoreMessage(Data())
        func text(_ number: Int) -> GrokStoreValue? { Self.text(args.string(number)) }
        switch number {
        case 1:
            self.init(
                "run_terminal_command",
                input: [
                    "command": text(1), "description": text(15) ?? Self.text(call.string(3)),
                    "is_background": args.number(11) == 1 ? true : nil,
                ])
        case 3:
            self.init("delete", input: ["file_path": text(1)])
        case 4:
            self.init("glob", input: ["pattern": text(2), "path": text(1)])
        case 5:
            self.init("grep", input: ["pattern": text(1), "path": text(2)])
        case 8:
            self.init("read_file", input: ["target_file": text(1)])
        case 9:
            let todos = args.messages(1).compactMap(Self.todo)
            self.init("todo_write", input: ["todos": todos.isEmpty ? nil : .array(todos)])
        case 12:
            let isWrite = args.has(8) || call.message(2)?.message(1).map { !$0.has(6) && !$0.isCut(5) } == true
            self.init(isWrite ? "write" : "search_replace", input: ["file_path": text(1)])
        case 13:
            self.init("list_dir", input: ["target_directory": text(1)])
        case 15:
            self.init(mcp: args.string(4) ?? args.string(9), args.string(5)?.nonEmpty ?? args.string(1))
        case 17:
            self.init(plan: args.string(4))
        case 18:
            self.init("web_search", input: ["query": text(1)])
        case 19:
            let type = args.message(3)?.fields.first?.number
            let custom = type == 3 ? args.message(3)?.message(3)?.string(1) : nil
            let isBackground = call.message(2)?.message(1)?.number(3) == 1
            self.init(
                spawn: args.string(1), type: custom ?? type.flatMap { Self.subagentTypes[$0] },
                isBackground: isBackground)
        case 23:
            self.init(questions: args.messages(2).map { question in
                Question(
                    id: question.string(1) ?? "", text: question.string(2) ?? "",
                    options: question.messages(3).map { ($0.string(1) ?? "", $0.string(2) ?? "") },
                    allowsMultiple: question.number(4) == 1)
            })
        case 24, 37:
            self.init("web_fetch", input: ["url": text(1)])
        case 42:
            self.init("get_command_or_subagent_output", label: "Wait for background work")
        case 44:
            self.init("search_tool", input: ["query": text(3) ?? text(2)])
        case 82:
            self.init("x_search", input: ["query": text(1)])
        case 1000:
            self.init("execute", input: ["command": text(1)])
        default:
            self.init(named: Self.names[number] ?? "tool")
        }
    }

    private init(named name: String) {
        self.init(name, label: Self.words(name))
    }

    private init(plan name: String?) {
        self.init("create_plan", label: name?.nonEmpty ?? "Create plan")
    }

    private init(mcp server: String?, _ tool: String?) {
        let parts = [server, tool].compactMap { $0?.nonEmpty }
        self.init("use_tool", input: ["tool_name": Self.text(parts.joined(separator: "__"))])
    }

    private init(spawn description: String?, type: String?, isBackground: Bool) {
        self.init(
            "spawn_subagent",
            input: [
                "description": Self.text(description), "subagent_type": Self.text(type),
                "is_background": isBackground ? true : nil,
            ])
    }

    private static func todo(_ item: GrokStoreMessage) -> GrokStoreValue? {
        guard let content = item.string(2)?.nonEmpty else { return nil }
        let status = [2: "in_progress", 3: "completed", 4: "cancelled"][item.number(3) ?? 1] ?? "pending"
        return ["content": .string(content), "status": .string(status)]
    }

    private static let subagentTypes = [
        2: "computer-use", 4: "explore", 5: "media-review", 6: "bash", 7: "browser-use", 8: "shell",
        9: "vm-setup-helper", 10: "debug", 11: "cursor-guide", 12: "watch-video", 13: "computer-use",
    ]

    private static let names = [
        10: "read_todos", 14: "read_lints", 16: "sem_search", 20: "list_mcp_resources", 21: "read_mcp_resource",
        22: "apply_agent_diff", 25: "switch_mode", 28: "generate_image", 29: "record_screen", 30: "computer_use",
        31: "write_shell_stdin", 32: "reflect", 33: "setup_vm_environment", 38: "report_bugfix_results",
        39: "ai_attribution", 40: "pr_management", 41: "mcp_auth", 43: "blame", 45: "report_bug",
        46: "set_active_branch", 48: "communicate_update", 49: "send_final_summary", 51: "replace_env",
        52: "edit_pr_labels", 55: "send_message", 56: "fetch_cloud_agent_data", 58: "send_to_user",
        68: "connect_scm", 69: "search_conversations", 70: "create_goal", 71: "update_goal", 73: "get_agent_status",
        74: "send_to_agent", 75: "read_agent_transcript", 76: "create_agent", 77: "stop_agent", 81: "generate_video",
        1004: "send_feedback",
    ]

    private struct Question {
        var id: String
        var text: String
        var options: [(id: String, label: String)]
        var allowsMultiple: Bool

        var value: GrokStoreValue {
            [
                "id": .string(id), "question": .string(text),
                "options": .array(options.map { ["label": .string($0.label)] }), "multiSelect": .bool(allowsMultiple),
            ]
        }
    }

    private init(questions: [Question]) {
        self.init("ask_user_question", input: ["questions": .array(questions.map(\.value))])
    }

    fileprivate static func answers(_ call: GrokStoreMessage, _ success: GrokStoreMessage) -> String {
        let questions = call.message(1)?.messages(2) ?? []
        let answers = success.messages(1).compactMap { answer -> String? in
            guard let question = questions.first(where: { $0.string(1) == answer.string(1) }),
                let text = question.string(2)
            else { return nil }
            var chosen = answer.strings(2).map { id in
                question.messages(3).first { $0.string(1) == id }?.string(2) ?? id
            }
            if let written = answer.string(3)?.nonEmpty { chosen.append(written) }
            return "\"\(text)\"=\"\(chosen.joined(separator: ", "))\""
        }
        return GrokUpdateRecord.Tool.Output.answeredPrefix + answers.joined(separator: ", ")
    }

    package init(pending name: String, arguments: JSONValue) {
        func text(_ keys: String...) -> GrokStoreValue? {
            keys.lazy.compactMap { arguments[$0]?.stringValue?.nonEmpty }.first.map { .string($0) }
        }
        switch name {
        case "CallDynamicTool":
            let tool = arguments["toolName"]?.stringValue ?? ""
            let inner = arguments["arguments"] ?? .null
            if let server = arguments["namespace"]?.stringValue?.nonEmpty, server != "cursor" {
                self.init(mcp: server, tool)
            } else {
                self.init(pending: tool, arguments: inner)
            }
        case "Shell", "run_terminal_command":
            self.init("run_terminal_command", input: ["command": text("command"), "description": text("description")])
        case "Write", "write":
            let path = arguments["path"]?.stringValue ?? arguments["file_path"]?.stringValue
            let contents = arguments["contents"]?.stringValue ?? arguments["content"]?.stringValue
            var preview: GrokStoreValue?
            if let path, let contents {
                preview = ["type": "diff", "path": .string(path), "oldText": "", "newText": .string(contents)]
            }
            self.init("write", input: ["file_path": Self.text(path)], preview: preview)
        case "StrReplace", "EditNotebook", "search_replace":
            self.init("search_replace", input: ["file_path": text("path", "file_path", "target_notebook")])
        case "Delete":
            self.init("delete", input: ["file_path": text("path", "target_file")])
        case "ApplyPatch":
            let patch = arguments.stringValue ?? arguments["patch"]?.stringValue ?? arguments["input"]?.stringValue ?? ""
            let markers = ["*** Update File: ", "*** Add File: ", "*** Delete File: "]
            let paths = patch.split(whereSeparator: \.isNewline).compactMap { line in
                markers.first { line.hasPrefix($0) }.map { String(line.dropFirst($0.count)) }
            }
            self.init("search_replace", input: ["file_path": Self.text(paths.first)])
        case "Read", "ReadFile", "read_file":
            self.init("read_file", input: ["target_file": text("path", "target_file")])
        case "Grep", "rg":
            self.init("grep", input: ["pattern": text("pattern"), "path": text("path")])
        case "Glob":
            self.init("glob", input: ["pattern": text("glob_pattern", "pattern"), "path": text("target_directory")])
        case "LS":
            self.init("list_dir", input: ["target_directory": text("path", "target_directory")])
        case "TodoWrite":
            self.init("todo_write", input: ["todos": arguments["todos"].map(GrokStoreValue.init)])
        case "Task", "Subagent", "spawn_subagent":
            self.init(
                spawn: arguments["description"]?.stringValue, type: arguments["subagent_type"]?.stringValue,
                isBackground: arguments["run_in_background"] == .bool(true))
        case "WebSearch":
            self.init("web_search", input: ["query": text("search_term", "query")])
        case "XSearch":
            self.init("x_search", input: ["query": text("query")])
        case "WebFetch":
            self.init("web_fetch", input: ["url": text("url")])
        case "GetDynamicTools":
            self.init("search_tool", input: ["query": text("pattern", "toolName", "namespace")])
        case "AwaitShell":
            self.init("get_command_or_subagent_output", label: "Wait for background work")
        case "CreatePlan":
            self.init(plan: arguments["name"]?.stringValue)
        case "Execute":
            self.init("execute", input: ["command": text("code")])
        case "AskQuestion":
            var questions: [Question] = []
            if case .array(let items)? = arguments["questions"] {
                questions = items.map { item in
                    var options: [(id: String, label: String)] = []
                    if case .array(let listed)? = item["options"] {
                        options = listed.map { ($0["id"]?.stringValue ?? "", $0["label"]?.stringValue ?? "") }
                    }
                    return Question(
                        id: item["id"]?.stringValue ?? "", text: item["prompt"]?.stringValue ?? "", options: options,
                        allowsMultiple: item["allow_multiple"] == .bool(true) || item["allowMultiple"] == .bool(true))
                }
            }
            self.init(questions: questions)
        default:
            var snake = ""
            for character in name {
                if character.isUppercase, !snake.isEmpty { snake += "_" }
                snake += character.lowercased()
            }
            self.init(named: snake.isEmpty ? "tool" : snake)
        }
    }
}

package extension GrokStoreTool {
    struct Result: Sendable {
        package struct Report: Sendable {
            package var text: String?
            package var milliseconds: Int64?
            package var toolCalls: Int?
        }

        package var text: String?
        package var images = 0
        package var raw: [String: GrokStoreValue] = [:]
        package var diff: GrokStoreValue?
        package var isFailure = false
        package var isBackgrounded = false
        package var notRun: String?
        package var isUnanswered = false
        package var subagentReport: Report?

        package init(text: String?, raw: [String: GrokStoreValue]) {
            self.text = text
            self.raw = raw
        }

        package init(_ number: Int, _ call: GrokStoreMessage, isCut: Bool) {
            guard let result = call.message(2) else {
                if !isCut {
                    notRun = "cancelled"
                    isUnanswered = true
                }
                return
            }
            switch number {
            case 1: readShell(result)
            case 3: readDelete(result)
            case 4: readGlob(result)
            case 5: readGrep(result)
            case 8: readFile(result)
            case 9: readTodos(result)
            case 12: readEdit(call, result)
            case 13: readListing(result)
            case 15: readMCP(result)
            case 17:
                if let error = result.message(2) { fail(error.string(1)) } else {
                    text = call.message(1)?.string(1)?.nonEmpty ?? call.message(1)?.string(3)
                }
            case 18: readSearch(result)
            case 19: readTask(result)
            case 23: readAnswers(call, result)
            case 24, 37:
                read(result, rejected: 3, error: { $0.string(2) }) { $0.string(2) }
            case 28, 81, 82:
                read(result, rejected: 3) { $0.string(1) }
            case 1000:
                raw = ["type": "Bash", "exit_code": .number(0)]
                if result.has(4) {
                    background()
                } else {
                    read(result, rejected: 3) { $0.string(1) }
                }
            case 44, 42:
                if let error = result.message(number == 44 ? 2 : 3) { fail(error.string(1)) }
            default:
                break
            }
        }

        private mutating func fail(_ message: String?) {
            if message == "Aborted" {
                notRun = "cancelled"
                return
            }
            isFailure = true
            text = message
        }

        private mutating func background() {
            isBackgrounded = true
            text = nil
            raw = ["type": "Bash", "signal": "backgrounded"]
        }

        private mutating func read(
            _ result: GrokStoreMessage, rejected: Int, error: (GrokStoreMessage) -> String? = { $0.string(1) },
            success: (GrokStoreMessage) -> String?
        ) {
            if let answer = result.message(1) {
                text = success(answer)
            } else if result.has(rejected) {
                notRun = "rejected"
            } else {
                fail(result.message(2).flatMap(error))
            }
        }

        private mutating func readShell(_ result: GrokStoreMessage) {
            if result.has(4) {
                notRun = "rejected"
                return
            }
            if let success = result.message(1) {
                if success.has(9) || success.has(14) || result.number(102) == 1 {
                    background()
                    return
                }
                text = success.string(10)?.nonEmpty ?? GrokStoreTool.joined(success.string(5), success.string(6))
                raw = ["type": "Bash", "exit_code": .number(success.number(3) ?? 0)]
                return
            }
            if let failure = result.message(2) {
                if failure.number(11) == 1, failure.number(10) != 2 {
                    notRun = "cancelled"
                    return
                }
                let code = failure.number(3) ?? 0
                text = failure.string(9)?.nonEmpty ?? GrokStoreTool.joined(failure.string(5), failure.string(6))
                raw = ["type": "Bash", "exit_code": .number(code)]
                isFailure = code == 0 || failure.string(4)?.nonEmpty != nil
                return
            }
            if result.has(3) {
                fail(String(localized: "Timed out"))
            } else {
                fail((result.message(5) ?? result.message(7))?.string(3))
            }
        }

        private mutating func readEdit(_ call: GrokStoreMessage, _ result: GrokStoreMessage) {
            let path = call.message(1)?.string(1)?.nonEmpty
            guard let success = result.message(1) else {
                if result.has(6) {
                    notRun = "rejected"
                } else if result.has(2) {
                    isFailure = true
                    raw = ["type": "SearchReplace", "FileNotFound": .string(path ?? "")]
                } else if let error = result.message(7) {
                    fail(error.string(2)?.nonEmpty ?? error.string(1000))
                } else {
                    let denied = result.message(4) ?? result.message(3)
                    fail(denied?.string(2)?.nonEmpty ?? denied?.string(1000))
                }
                return
            }
            let file = success.string(1)?.nonEmpty ?? path ?? ""
            raw = ["type": "SearchReplace", "EditsApplied": ["absolute_path": .string(file)]]
            let unified = success.string(5) ?? ""
            let isNew = unified.hasPrefix("--- /dev/null")
            let details = GrokStoreTool.details(unified)
            var item: [String: GrokStoreValue] = [
                "type": "diff", "path": .string(file), "oldText": isNew ? "" : "\n", "newText": "",
            ]
            if !details.isEmpty {
                item["_meta"] = ["details": .array(details)]
            } else if success.has(7), !success.isCut(6), !success.isCut(7) {
                item["oldText"] = .string(success.string(6) ?? "")
                item["newText"] = .string(success.string(7) ?? "")
            } else if !isNew {
                return
            }
            diff = .object(item)
        }

        private mutating func readDelete(_ result: GrokStoreMessage) {
            guard let success = result.message(1) else {
                if result.has(6) {
                    notRun = "rejected"
                } else if result.has(2) {
                    isFailure = true
                    raw = ["type": "Delete", "FileNotFound": ""]
                } else {
                    fail((result.message(7) ?? result.message(4))?.string(2))
                }
                return
            }
            diff = [
                "type": "diff", "path": .string(success.string(1) ?? success.string(2) ?? ""),
                "oldText": .string(success.string(4) ?? ""), "newText": "", "_meta": ["deleted": true],
            ]
        }

        private mutating func readFile(_ result: GrokStoreMessage) {
            guard let success = result.message(1) else {
                fail(result.message(2)?.string(1))
                return
            }
            text = success.string(1)
            if success.has(6) || success.has(9) { images = 1 }
        }

        private mutating func readGlob(_ result: GrokStoreMessage) {
            guard let success = result.message(1) else {
                fail(result.message(2)?.string(1))
                return
            }
            text = success.strings(3).joined(separator: "\n")
        }

        private mutating func readGrep(_ result: GrokStoreMessage) {
            guard let success = result.message(1) else {
                fail(result.message(2)?.string(1))
                return
            }
            var lines: [String] = []
            let results = success.messages(4).compactMap { $0.message(2) } + [success.message(5)].compactMap(\.self)
            for found in results {
                lines += found.message(1)?.messages(1).map { "\($0.string(1) ?? ""):\($0.number(2) ?? 0)" } ?? []
                lines += found.message(2)?.strings(1) ?? []
                for file in found.message(3)?.messages(1) ?? [] {
                    let path = file.string(1) ?? ""
                    lines += file.messages(2).map { match in
                        let mark = match.number(4) == 1 ? "-" : ":"
                        return "\(path)\(mark)\(match.number(1) ?? 0)\(mark)\(match.string(2) ?? "")"
                    }
                }
            }
            text = lines.joined(separator: "\n")
        }

        private mutating func readListing(_ result: GrokStoreMessage) {
            guard let root = result.message(1)?.message(1) else {
                if result.has(3) { notRun = "rejected" } else { fail(result.message(2)?.string(1)) }
                return
            }
            func name(_ path: String?) -> String { path?.split(separator: "/").last.map(String.init) ?? "" }
            let entries = root.messages(2).map { name($0.string(1)) + "/" } + root.messages(3).map { name($0.string(1)) }
            text = entries.joined(separator: "\n")
        }

        private mutating func readTodos(_ result: GrokStoreMessage) {
            guard let success = result.message(1) else {
                fail(result.message(2)?.string(1))
                return
            }
            raw = ["type": "Todo", "Success": ["todos": .array(success.messages(1).compactMap(GrokStoreTool.todo))]]
        }

        private mutating func readMCP(_ result: GrokStoreMessage) {
            if let success = result.message(1) {
                let content = success.messages(1)
                text = content.compactMap { $0.message(1)?.string(1)?.nonEmpty }.joined(separator: "\n")
                images = content.count { $0.has(2) }
                isFailure = success.number(2) == 1
            } else if result.has(3) {
                notRun = "rejected"
            } else {
                fail((result.message(2) ?? result.message(4))?.string(1))
            }
        }

        private mutating func readSearch(_ result: GrokStoreMessage) {
            read(result, rejected: 3) { success in
                success.messages(1).map { reference in
                    let url = reference.string(2)?.nonEmpty
                    return [url == nil ? nil : reference.string(1), url, reference.string(3)]
                        .compactMap { $0?.nonEmpty }.joined(separator: "\n")
                }.joined(separator: "\n\n")
            }
        }

        private mutating func readTask(_ result: GrokStoreMessage) {
            guard let success = result.message(1) else {
                fail(result.message(2)?.string(1))
                return
            }
            raw = ["type": "SubagentCompleted"]
            guard success.number(3) != 1 else { return }
            let steps = success.messages(1)
            let isWhole = !success.isCut(1) && success.has(4)
            text = steps.last { $0.has(1) }?.message(1)?.string(1)
            let calls = steps.count { $0.has(2) }
            subagentReport = Report(
                text: text, milliseconds: success.number(4), toolCalls: isWhole && calls > 0 ? calls : nil)
        }

        private mutating func readAnswers(_ call: GrokStoreMessage, _ result: GrokStoreMessage) {
            raw = ["type": "AskUserQuestion"]
            if let success = result.message(1) {
                text = GrokStoreTool.answers(call, success)
            } else if let error = result.message(2) {
                fail(error.string(1))
            } else if !result.has(4) {
                text = "User declined to answer the questions"
            }
        }
    }

    private static func details(_ unified: String) -> [GrokStoreValue] {
        var details: [GrokStoreValue] = []
        var old: (line: Int, text: String)?
        var new: (line: Int, text: String)?
        func close() {
            guard let old, let new, old.text != new.text else { return }
            details.append([
                "old_string": .string(old.text), "old_line": .number(old.line),
                "new_string": .string(new.text), "new_line": .number(new.line), "context_before": "",
                "context_after": "",
            ])
        }
        for line in unified.split(separator: "\n", omittingEmptySubsequences: false) {
            if let header = line.wholeMatch(of: /@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@.*/) {
                close()
                old = (max(Int(header.1) ?? 1, 1), "")
                new = (max(Int(header.2) ?? 1, 1), "")
            } else if old != nil {
                switch line.first {
                case "-": old?.text += line.dropFirst() + "\n"
                case "+": new?.text += line.dropFirst() + "\n"
                case " ":
                    old?.text += line.dropFirst() + "\n"
                    new?.text += line.dropFirst() + "\n"
                default: break
                }
            }
        }
        close()
        return details
    }
}
