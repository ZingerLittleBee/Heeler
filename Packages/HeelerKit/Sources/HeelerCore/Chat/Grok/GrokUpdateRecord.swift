import Foundation
import HeelerExtensionCore

/// One line of a Grok Build session's `updates.jsonl`, decoded down to what
/// Chat projects. Each line is an ACP `session/update`, or Grok's own
/// `_x.ai/session/update`: `params.update.sessionUpdate` names its kind, and
/// `params._meta` carries its event id and Grok's clock. Neither the line nor
/// an image's data is kept.
package struct GrokUpdateRecord: Sendable {
    /// An `eventId`, `<session>-<n>`: the session that first wrote the
    /// record (a fork keeps its parent's) and its number there. Only split
    /// prompts compare it; Grok numbers events again after a rewind, so it
    /// never identifies a record.
    package struct EventNumber: Equatable, Sendable {
        package let prefix: String
        package let number: Int

        package init?(_ eventID: String) {
            guard let dash = eventID.lastIndex(of: "-"), let number = Int(eventID[eventID.index(after: dash)...])
            else { return nil }
            prefix = String(eventID[..<dash])
            self.number = number
        }
    }

    /// One content block of a prompt.
    package struct UserChunk: Sendable {
        /// `text`, `image` or another ACP block type.
        package let contentType: String?
        package let text: String?
        /// What Grok shows instead of `text`: a skill's `/name args`, or an
        /// interjection's own words.
        package let displayText: String?
        package let displayAsSkill: Bool
        /// The command a `!cmd` typed in Grok's shell mode ran.
        package let bashCommand: String?
        /// Counts submitted prompts from 0. Nil for an interjection and a
        /// shell-mode command, and when a cut line lost it.
        package let promptIndex: Int?
        /// A prompt Grok wrote for itself (`hideFromScrollback`): a task,
        /// subagent or notification wake-up.
        package let isHidden: Bool

        package init(contentType: String?, text: String?, displayText: String?, displayAsSkill: Bool, bashCommand: String?, promptIndex: Int?, isHidden: Bool) {
            self.contentType = contentType
            self.text = text
            self.displayText = displayText
            self.displayAsSkill = displayAsSkill
            self.bashCommand = bashCommand
            self.promptIndex = promptIndex
            self.isHidden = isHidden
        }
    }

    /// A message or thought block, or one part of it.
    package struct AgentChunk: Sendable {
        package let text: String?
        /// Consecutive within one block.
        package let chunkID: Int?

        package init(text: String?, chunkID: Int?) {
            self.text = text
            self.chunkID = chunkID
        }
    }

    package struct TurnCompleted: Sendable {
        package let stopReason: String?
        /// The error's text when `stopReason` is `error`.
        package let agentResult: String?
        package let elapsedMilliseconds: Int64?
        /// What cancelled the turn (`params._meta`).
        package let cancelTrigger: String?
        package let cancellationCategory: String?

        package init(stopReason: String?, agentResult: String?, elapsedMilliseconds: Int64?, cancelTrigger: String?, cancellationCategory: String?) {
            self.stopReason = stopReason
            self.agentResult = agentResult
            self.elapsedMilliseconds = elapsedMilliseconds
            self.cancelTrigger = cancelTrigger
            self.cancellationCategory = cancellationCategory
        }
    }

    package enum Retry: Sendable {
        /// Grok tries the request again.
        case retrying
        case exhausted(attempts: Int?, reason: String?)
        /// An error Grok does not retry, such as an expired sign-in.
        case failed(message: String?)
    }

    /// A command or monitor Grok runs in the background
    /// (`task_backgrounded`).
    package struct TaskBackgrounded: Sendable {
        package let callID: String?
        package let taskID: String?

        package init(callID: String?, taskID: String?) {
            self.callID = callID
            self.taskID = taskID
        }
    }

    /// A background command or monitor that ended (`task_completed`).
    package struct TaskCompleted: Sendable {
        package let taskID: String?
        /// `bash` for a command, `monitor` for a monitor.
        package let taskKind: String?
        /// What the user saw run: `display_command`, else `command`.
        package let command: String?
        package let exitCode: Int?
        package let signal: String?
        /// Grok stopped it on request (`explicitly_killed`).
        package let wasKilled: Bool
        /// The start of its output.
        package let preview: ChatToolPreview?
        package let isHidden: Bool

        package init(taskID: String?, taskKind: String?, command: String?, exitCode: Int?, signal: String?, wasKilled: Bool, preview: ChatToolPreview?, isHidden: Bool = false) {
            self.taskID = taskID
            self.taskKind = taskKind
            self.command = command
            self.exitCode = exitCode
            self.signal = signal
            self.wasKilled = wasKilled
            self.preview = preview
            self.isHidden = isHidden
        }
    }

    package struct SubagentSpawned: Sendable {
        package let subagentID: String?
        package let subagentType: String?
        package let description: String?

        package init(subagentID: String?, subagentType: String?, description: String?) {
            self.subagentID = subagentID
            self.subagentType = subagentType
            self.description = description
        }
    }

    package struct SubagentFinished: Sendable {
        package let subagentID: String?
        /// `completed`, `failed` or `cancelled`.
        package let status: String?
        package let error: String?
        package let toolCalls: Int?
        package let turns: Int?
        package let durationMilliseconds: Int64?
        /// The start of the subagent's report.
        package let preview: ChatToolPreview?

        package init(subagentID: String?, status: String?, error: String?, toolCalls: Int?, turns: Int?, durationMilliseconds: Int64?, preview: ChatToolPreview?) {
            self.subagentID = subagentID
            self.status = status
            self.error = error
            self.toolCalls = toolCalls
            self.turns = turns
            self.durationMilliseconds = durationMilliseconds
            self.preview = preview
        }
    }

    package enum Kind: Sendable {
        case userChunk(UserChunk)
        case agentMessage(AgentChunk)
        case agentThought(AgentChunk)
        /// Nil when the record names no call.
        case toolCall(Tool?)
        case toolUpdate(Tool?)
        case turnCompleted(TurnCompleted)
        case rewind(targetPromptIndex: Int?)
        case compactionCheckpoint
        case compactionCancelled
        case compactionFailed(error: String?)
        case retry(Retry)
        case imageDropped(notes: [String])
        case taskBackgrounded(TaskBackgrounded)
        case taskCompleted(TaskCompleted)
        case subagentSpawned(SubagentSpawned)
        case subagentFinished(SubagentFinished)
        case sessionDirectory(String)
        /// A kind Chat shows nothing for.
        case skipped(String)
        /// A kind this build does not know.
        case unknown(String)
    }

    package let offset: UInt64
    package let length: Int
    /// The line was longer than the reader keeps. Fields after the cut are
    /// missing, `params._meta` among them: it follows the content.
    package let isTruncated: Bool
    /// Seconds, on the Host's clock.
    package let timestamp: Int?
    package let agentTimestampMs: Int64?
    /// When the turn an agent record belongs to started.
    package let turnStartMs: Int64?
    /// `params._meta.promptId`, which agent records carry.
    package let promptID: String?
    package let eventNumber: EventNumber?
    package let kind: Kind

    package static func decode(_ line: ChatLine) -> GrokUpdateRecord? {
        // A cut line still parses up to its last complete value, which
        // keeps the kind and the fields before a long text or output.
        let data = line.isTruncated ? CodexJSONPrefix.repaired(line.data) : line.data
        guard let data, let value = try? JSONDecoder().decode(JSONValue.self, from: data),
            let update = value["params"]?["update"], let type = update["sessionUpdate"]?.stringValue
        else { return nil }
        let meta = value["params"]?["_meta"]
        return GrokUpdateRecord(
            offset: line.offset, length: line.length, isTruncated: line.isTruncated,
            timestamp: integer(value["timestamp"]).flatMap { Int(exactly: $0) },
            agentTimestampMs: integer(meta?["agentTimestampMs"]), turnStartMs: integer(meta?["turnStartMs"]),
            promptID: meta?["promptId"]?.stringValue, eventNumber: meta?["eventId"]?.stringValue.flatMap(EventNumber.init),
            kind: kind(type, update: update, meta: meta))
    }

    /// Kinds that show nothing: hooks, Grok's bookkeeping, and `plan`, whose
    /// snapshot the `todo_write` row covers.
    private static let skippedKinds: Set<String> = [
        "plan", "hook_execution", "background_tasks", "session_recap", "response_started", "turn_usage",
        "model_changed", "served_model", "available_commands_update", "current_mode_update", "image_compressed",
        "session_start", "auto_compact_started", "auto_compact_completed",
    ]

    private static func kind(_ type: String, update: JSONValue, meta: JSONValue?) -> Kind {
        switch type {
        case "user_message_chunk":
            let content = update["content"]
            return .userChunk(
                UserChunk(
                    contentType: content?["type"]?.stringValue, text: content?["text"]?.stringValue,
                    displayText: content?["_meta"]?["displayText"]?.stringValue,
                    displayAsSkill: content?["_meta"]?["displayAsSkill"] == .bool(true),
                    bashCommand: content?["_meta"]?["bash_command"]?.stringValue,
                    promptIndex: integer(update["_meta"]?["promptIndex"]).flatMap { Int(exactly: $0) },
                    isHidden: update["_meta"]?["hideFromScrollback"] == .bool(true)))
        case "agent_message_chunk":
            return .agentMessage(agentChunk(update, meta))
        case "agent_thought_chunk":
            return .agentThought(agentChunk(update, meta))
        case "tool_call":
            return .toolCall(Tool(update))
        case "tool_call_update":
            return .toolUpdate(Tool(update))
        case "turn_completed":
            return .turnCompleted(
                TurnCompleted(
                    stopReason: update["stop_reason"]?.stringValue, agentResult: update["agent_result"]?.stringValue,
                    elapsedMilliseconds: integer(update["elapsed_ms"]),
                    cancelTrigger: meta?["cancelTrigger"]?.stringValue,
                    cancellationCategory: meta?["cancellationCategory"]?.stringValue))
        case "rewind_marker":
            return .rewind(targetPromptIndex: integer(update["target_prompt_index"]).flatMap { Int(exactly: $0) })
        case "compaction_checkpoint":
            return .compactionCheckpoint
        case "auto_compact_cancelled":
            return .compactionCancelled
        case "auto_compact_failed":
            return .compactionFailed(error: update["error"]?.stringValue)
        case "retry_state":
            switch update["type"]?.stringValue {
            case "exhausted":
                return .retry(
                    .exhausted(
                        attempts: integer(update["attempts"]).flatMap { Int(exactly: $0) },
                        reason: update["reason"]?.stringValue))
            case "failed":
                return .retry(.failed(message: update["message"]?.stringValue))
            default:
                return .retry(.retrying)
            }
        case "image_dropped":
            guard case .array(let notes) = update["notes"] else { return .imageDropped(notes: []) }
            return .imageDropped(notes: notes.compactMap(\.stringValue))
        case "task_backgrounded":
            return .taskBackgrounded(
                TaskBackgrounded(
                    callID: update["tool_call_id"]?.stringValue, taskID: update["task_id"]?.stringValue))
        case "task_completed":
            let task = update["task_snapshot"]
            return .taskCompleted(
                TaskCompleted(
                    taskID: task?["task_id"]?.stringValue, taskKind: task?["kind"]?.stringValue,
                    command: task?["display_command"]?.stringValue ?? task?["command"]?.stringValue,
                    exitCode: integer(task?["exit_code"]).flatMap { Int(exactly: $0) },
                    signal: task?["signal"]?.stringValue, wasKilled: task?["explicitly_killed"] == .bool(true),
                    preview: preview(task?["output"]?.stringValue),
                    isHidden: update["_meta"]?["hideFromScrollback"] == .bool(true)))
        case "subagent_spawned":
            return .subagentSpawned(
                SubagentSpawned(
                    subagentID: update["subagent_id"]?.stringValue, subagentType: update["subagent_type"]?.stringValue,
                    description: update["description"]?.stringValue))
        case "subagent_finished":
            return .subagentFinished(
                SubagentFinished(
                    subagentID: update["subagent_id"]?.stringValue, status: update["status"]?.stringValue,
                    error: update["error"]?.stringValue,
                    toolCalls: integer(update["tool_calls"]).flatMap { Int(exactly: $0) },
                    turns: integer(update["turns"]).flatMap { Int(exactly: $0) },
                    durationMilliseconds: integer(update["duration_ms"]),
                    preview: preview(update["output"]?.stringValue)))
        case GrokStoreTranslator.directoryUpdate:
            return update["cwd"]?.stringValue.map { .sessionDirectory($0) } ?? .skipped(type)
        case _ where skippedKinds.contains(type) || type.hasPrefix("memory_dream_"):
            return .skipped(type)
        default:
            return .unknown(type)
        }
    }

    private static func agentChunk(_ update: JSONValue, _ meta: JSONValue?) -> AgentChunk {
        AgentChunk(
            text: update["content"]?["text"]?.stringValue,
            chunkID: integer(meta?["chunkId"]).flatMap { Int(exactly: $0) })
    }

    /// A whole number, which JSON decodes as a double.
    fileprivate static func integer(_ value: JSONValue?) -> Int64? {
        guard case .number(let number)? = value else { return nil }
        return Int64(exactly: number)
    }

    /// `text` capped like a row's output, without the line breaks that end
    /// it: a command's output ends with its last line's, and a cap can fall
    /// right after a line's, either of which the row would show as an empty
    /// line. Nil when nothing is left to show.
    fileprivate static func preview(_ text: String?, imageCount: Int = 0) -> ChatToolPreview? {
        guard let text = text?.withoutTrailingLineBreaks, !text.isEmpty || imageCount > 0 else { return nil }
        var preview = ChatToolPreview(capping: text, imageCount: imageCount)
        preview.text = preview.text.withoutTrailingLineBreaks
        return preview
    }

    package init(offset: UInt64, length: Int, isTruncated: Bool, timestamp: Int?, agentTimestampMs: Int64?, turnStartMs: Int64?, promptID: String?, eventNumber: EventNumber?, kind: Kind) {
        self.offset = offset
        self.length = length
        self.isTruncated = isTruncated
        self.timestamp = timestamp
        self.agentTimestampMs = agentTimestampMs
        self.turnStartMs = turnStartMs
        self.promptID = promptID
        self.eventNumber = eventNumber
        self.kind = kind
    }
}

package extension StringProtocol {
    /// The text without the `\n` and `\r` that end it.
    var withoutTrailingLineBreaks: String {
        var scalars = String(self).unicodeScalars
        while let last = scalars.last, last == "\n" || last == "\r" { scalars.removeLast() }
        return String(scalars)
    }
}

// MARK: Tools

package extension GrokUpdateRecord {
    /// One record of a tool call. Grok writes three for each `toolCallId`:
    /// the call, whose `title` is the tool's name; the input it holds back
    /// until the call runs, with a readable `title`, `locations` and
    /// `rawInput.variant`; and the result, with `status`, `rawOutput` and,
    /// for a call that never ran, `_meta.toolNotRun`.
    struct Tool: Sendable {
        package let callID: String
        /// Grok's name for the tool (`_meta["x.ai/tool"].name`):
        /// `run_terminal_command`, `search_replace`.
        package let name: String?
        /// Grok's own kind for the tool: `execute`, `task`, `plan`.
        package let toolKind: String?
        /// The tool's label: `Run Command`.
        package let label: String?
        /// The ACP kind: `execute`, `read`, `edit`, `other`.
        package let kind: String?
        package let title: String?
        /// The first path the record locates.
        package let location: String?
        package let input: Input?
        /// `in_progress`, `completed` or `failed`.
        package let status: String?
        /// Why the call never ran: `rejected` or `cancelled`.
        package let notRun: String?
        /// Nil for a record that is not the call's result.
        package let output: Output?
        /// The diff items in `content`, or a result's `EditsApplied` when its
        /// content holds none.
        package let fileChanges: ChatFileChanges?

        package init?(_ update: JSONValue) {
            guard let callID = update["toolCallId"]?.stringValue, !callID.isEmpty else { return nil }
            let meta = update["_meta"]
            let tool = meta?["x.ai/tool"]
            self.callID = callID
            name = tool?["name"]?.stringValue
            toolKind = tool?["kind"]?.stringValue
            label = tool?["label"]?.stringValue
            kind = update["kind"]?.stringValue
            title = update["title"]?.stringValue
            if case .array(let locations) = update["locations"] {
                location = locations.lazy.compactMap { $0["path"]?.stringValue }.first
            } else {
                location = nil
            }
            input = update["rawInput"].map { Input($0, meta: meta) }
            status = update["status"]?.stringValue
            notRun = meta?["toolNotRun"]?.stringValue
            output = Output(update, status: status, notRun: notRun)
            var changes = GrokFileChanges.changes(content: update["content"])
            if changes == nil, output != nil, let applied = update["rawOutput"]?["EditsApplied"] {
                changes = GrokFileChanges.changes(applied: applied)
            }
            fileChanges = changes
        }

        /// What a call's `rawInput` names. The call holds part of it, the
        /// input update all of it.
        package struct Input: Sendable {
            package struct Todo: Equatable, Sendable {
                package let content: String
                /// `pending`, `in_progress` or `completed`.
                package let status: String?

                package init(content: String, status: String?) {
                    self.content = content
                    self.status = status
                }
            }

            /// The input update's name for the tool's input: `Bash`,
            /// `SearchReplace`, `Task`.
            package var variant: String?
            package var command: String?
            package var description: String?
            /// The file a read, edit or write names.
            package var filePath: String?
            /// The directory a listing or search names.
            package var path: String?
            package var pattern: String?
            package var query: String?
            package var url: String?
            /// An MCP tool's `<server>__<tool>`.
            package var toolName: String?
            package var subagentType: String?
            /// The call starts its command or subagent in the background.
            package var isBackground = false
            package var questions: [ChatQuestion] = []
            package var todos: [Todo] = []

            package init(_ raw: JSONValue, meta: JSONValue?) {
                variant = raw["variant"]?.stringValue
                command = raw["command"]?.stringValue
                description = raw["description"]?.stringValue
                filePath = raw["file_path"]?.stringValue ?? raw["target_file"]?.stringValue
                path = raw["target_directory"]?.stringValue ?? raw["path"]?.stringValue
                pattern = raw["pattern"]?.stringValue
                query = raw["query"]?.stringValue ?? raw["search_term"]?.stringValue
                url = raw["url"]?.stringValue
                toolName = raw["tool_name"]?.stringValue
                subagentType = raw["subagent_type"]?.stringValue
                isBackground =
                    ["is_background", "background", "run_in_background"].contains { raw[$0] == .bool(true) }
                    || meta?["subagentBackground"] == .bool(true)
                questions = Self.questions(raw["questions"])
                todos = Self.todos(raw["todos"])
            }

            /// Adds what a later record of the call names.
            package mutating func merge(_ later: Input) {
                variant = later.variant ?? variant
                command = later.command ?? command
                description = later.description ?? description
                filePath = later.filePath ?? filePath
                path = later.path ?? path
                pattern = later.pattern ?? pattern
                query = later.query ?? query
                url = later.url ?? url
                toolName = later.toolName ?? toolName
                subagentType = later.subagentType ?? subagentType
                isBackground = isBackground || later.isBackground
                if !later.questions.isEmpty { questions = later.questions }
                if !later.todos.isEmpty { todos = later.todos }
            }

            /// `questions[{question, options[{label, description}]}]`; the
            /// input update adds `multiSelect`.
            private static func questions(_ value: JSONValue?) -> [ChatQuestion] {
                guard case .array(let items) = value else { return [] }
                return items.compactMap { item in
                    guard let text = item["question"]?.stringValue else { return nil }
                    var options: [ChatQuestion.Option] = []
                    if case .array(let listed) = item["options"] {
                        options = listed.compactMap { option in
                            option["label"]?.stringValue.map {
                                ChatQuestion.Option(label: $0, detail: option["description"]?.stringValue)
                            }
                        }
                    }
                    return ChatQuestion(
                        id: item["id"]?.stringValue, header: item["header"]?.stringValue, text: text, options: options,
                        isMultiSelect: item["multiSelect"] == .bool(true) || item["multi_select"] == .bool(true))
                }
            }

            package static func todos(_ value: JSONValue?) -> [Todo] {
                guard case .array(let items) = value else { return [] }
                return items.compactMap { item in
                    item["content"]?.stringValue.map { Todo(content: $0, status: item["status"]?.stringValue) }
                }
            }
        }

        /// A call's result.
        package struct Output: Sendable {
            /// `rawOutput.type`: `Bash`, `SearchReplace`, `MCP`, `Text`.
            package let type: String?
            /// What the row shows; nil when it shows something else, such as
            /// an edit's diff or a question's answers.
            package let preview: ChatToolPreview?
            /// A command's exit code, when it ran to its end.
            package let exitCode: Int?
            /// Grok moved the command to the background before it ended; the
            /// result has no status then.
            package let isBackgrounded: Bool
            /// The background task the call started.
            package let taskID: String?
            /// A question's answers, as Grok lists them for the model:
            /// `"<question>"="<answer>", …`.
            package let answers: String?
            /// The user declined the questions, or no user could answer them.
            package let isUnanswered: Bool
            package let command: String?
            /// The file an edit changed.
            package let path: String?
            /// An MCP call's server and tool.
            package let server: String?
            package let tool: String?

            package static let answeredPrefix = "User has answered your questions: "
            private static let answeredSuffix = ". You can now continue with the user's answers in mind."
            private static let unansweredPrefixes = [
                "User declined to answer the questions", "No user is available to answer questions",
            ]

            package init?(_ update: JSONValue, status: String?, notRun: String?) {
                let raw = update["rawOutput"]
                let type = raw?["type"]?.stringValue
                let signal = raw?["signal"]?.stringValue
                let isBackgrounded = type == "Bash" && signal == "backgrounded"
                guard status == "completed" || status == "failed" || notRun != nil || isBackgrounded else {
                    return nil
                }
                self.type = type
                self.isBackgrounded = isBackgrounded
                // A search keeps ripgrep's exit code too, 1 when nothing
                // matched; only a command's says how the call ended.
                exitCode =
                    type == "Bash" && signal == nil
                    ? GrokUpdateRecord.integer(raw?["exit_code"]).flatMap { Int(exactly: $0) } : nil
                taskID = type == "BackgroundTaskStarted" ? raw?["task_id"]?.stringValue : nil
                command = raw?["command"]?.stringValue
                path = raw?["EditsApplied"]?["absolute_path"]?.stringValue
                server = type == "MCP" ? raw?["server_name"]?.stringValue : nil
                tool = type == "MCP" ? raw?["tool_name"]?.stringValue : nil
                let content = Self.content(update["content"])
                let tag = Self.tag(raw)
                let message = content.text ?? tag?.value["message"]?.stringValue ?? ""
                if message.hasPrefix(Self.answeredPrefix) {
                    var answers = message.dropFirst(Self.answeredPrefix.count)
                    if answers.hasSuffix(Self.answeredSuffix) { answers = answers.dropLast(Self.answeredSuffix.count) }
                    self.answers = String(answers)
                } else {
                    answers = nil
                }
                isUnanswered = Self.unansweredPrefixes.contains { message.hasPrefix($0) }
                if notRun == nil {
                    let text = Self.shownText(raw, type: type, tag: tag, content: content.text, failed: status == "failed")
                    preview = GrokUpdateRecord.preview(
                        text ?? (content.images > 0 ? "" : nil), imageCount: content.images)
                } else {
                    // A call that never ran holds only Grok's note to the model.
                    preview = nil
                }
            }

            /// The text a result shows: an error's message, a command's
            /// output, an MCP tool's, a subagent's report, a background
            /// task's output or the todo list, else the content's text, else
            /// a failure's readable name.
            private static func shownText(
                _ raw: JSONValue?, type: String?, tag: (name: String, value: JSONValue)?, content: String?,
                failed: Bool
            ) -> String? {
                if raw?["error"] != nil, let message = raw?["message"]?.stringValue { return message }
                switch type {
                case "Bash":
                    // A command sent to the background shows its output once
                    // its task ends.
                    if raw?["signal"]?.stringValue == "backgrounded" { return nil }
                    return raw?["output_for_prompt"]?.stringValue.map(withoutExitLine) ?? content
                case "MCP":
                    let output = raw?["output"]
                    return output?["OkayOutput"]?.stringValue ?? output?["Error"]?.stringValue ?? content
                case "SubagentCompleted":
                    return raw?["output"]?.stringValue ?? content
                // `get_command_or_subagent_output` and
                // `kill_command_or_subagent`, whose results hold no content:
                // the output read, Grok's word on the kill, or why it found
                // no such task.
                case "TaskOutput":
                    switch tag?.name {
                    case "Result": return tag?.value["output"]?.stringValue ?? content
                    case "MultiResult": return outputs(tag?.value) ?? content
                    case "TaskNotFound": return tag?.value.stringValue ?? content
                    default: break
                    }
                case "KillTask":
                    switch tag?.name {
                    case "Result": return tag?.value["message"]?.stringValue ?? content
                    case "TaskNotFound": return tag?.value.stringValue ?? content
                    default: break
                    }
                case "Todo":
                    let todos = Input.todos(tag?.value["todos"])
                    return todos.isEmpty ? content : GrokUpdateRecord.todoText(todos)
                case "AskUserQuestion", "BackgroundTaskStarted":
                    return nil
                case "SearchReplace" where tag?.name == "EditsApplied":
                    return nil
                case "ListDir" where tag?.name == "Content":
                    return tag?.value["content"]?.stringValue ?? content
                default:
                    break
                }
                if let content { return content }
                if failed, let tag { return readableFailures[tag.name] ?? tag.name }
                return raw?["pre_formatted"]?.stringValue ?? raw?["content"]?.stringValue
                    ?? raw?["text"]?.stringValue
            }

            /// The outputs a read of several tasks found, one after another,
            /// else its summary: `2/2 tasks completed (wait_all)`.
            private static func outputs(_ results: JSONValue?) -> String? {
                var outputs: [String] = []
                if case .array(let items)? = results?["results"] {
                    outputs = items.compactMap { $0["output"]?.stringValue }.filter { !$0.isEmpty }
                }
                return outputs.isEmpty ? results?["summary"]?.stringValue : outputs.joined(separator: "\n")
            }

            /// What a tagged failure reads as when nothing else describes it.
            private static let readableFailures = [
                "FileNotFound": String(localized: "File not found"),
                "NotADirectory": String(localized: "Not a directory"),
                "MultipleMatchesFound": String(localized: "Multiple matches"),
                "InvalidInput": String(localized: "Invalid input"),
                "FileTooLarge": String(localized: "File too large"),
            ]

            /// The variant of an externally tagged `rawOutput`, such as
            /// `{type: ReadFile, FileNotFound: "…"}`: its one key besides
            /// `type` that starts with a capital.
            private static func tag(_ raw: JSONValue?) -> (name: String, value: JSONValue)? {
                guard case .object(let fields)? = raw,
                    let name = fields.keys.filter({ $0 != "type" && $0.first?.isUppercase == true }).min(),
                    let value = fields[name]
                else { return nil }
                return (name, value)
            }

            /// The text items of `content`, joined, and its images.
            private static func content(_ value: JSONValue?) -> (text: String?, images: Int) {
                guard case .array(let items) = value else { return (nil, 0) }
                var texts: [String] = []
                var images = 0
                for item in items where item["type"]?.stringValue == "content" {
                    switch item["content"]?["type"]?.stringValue {
                    case "text": if let text = item["content"]?["text"]?.stringValue { texts.append(text) }
                    case "image": images += 1
                    default: break
                    }
                }
                let text = texts.joined(separator: "\n")
                return (text.isEmpty ? nil : text, images)
            }

            /// A command's output without the `exit: <code>` line Grok puts
            /// first for the model.
            private static func withoutExitLine(_ text: String) -> String {
                guard text.hasPrefix("exit: ") else { return text }
                let scalars = text.unicodeScalars
                guard let newline = scalars.firstIndex(of: "\n") else { return "" }
                return String(scalars[scalars.index(after: newline)...])
            }
        }
    }

    /// A todo list as rows show it, one `[x]`, `[~]` or `[ ]` line per item.
    static func todoText(_ todos: [Tool.Input.Todo]) -> String {
        todos.map { todo in
            switch todo.status {
            case "completed": "[x] \(todo.content)"
            case "in_progress": "[~] \(todo.content)"
            default: "[ ] \(todo.content)"
            }
        }.joined(separator: "\n")
    }
}
