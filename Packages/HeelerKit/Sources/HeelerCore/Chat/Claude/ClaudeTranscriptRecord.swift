import Foundation

/// One line of a Claude Code transcript after decoding.
///
/// The entry format is internal to Claude Code and changes between releases,
/// so decoding is lenient: every field is optional, a field of an unexpected
/// type reads as absent, and only a line that is not a JSON object with a
/// string `type` is invalid. Payloads that can be huge (tool output, written
/// files, images) are reduced here to capped previews and counts, so a
/// decoded record never holds more than a row can show.
package enum ClaudeLine: Sendable, Equatable {
    /// A record on the `parentUuid` tree.
    case record(ClaudeRecord)
    /// A record off the tree: titles, modes, queue operations, links.
    case metadata(ClaudeMetadata)
    case invalid

    /// The record types that carry `uuid`/`parentUuid` (SDK `Lve`).
    package static let chainTypes: Set<String> = ["user", "assistant", "system", "attachment", "progress"]

    package static func decode(_ line: ChatLine, using decoder: JSONDecoder = JSONDecoder()) -> ClaudeLine {
        guard !line.isTruncated,
            let raw = try? decoder.decode(RawLine.self, from: line.data),
            let type = raw.type
        else { return .invalid }
        if chainTypes.contains(type) {
            guard let uuid = raw.uuid else { return .invalid }
            return .record(ClaudeRecord(raw, type: type, uuid: uuid, line: line))
        }
        // A type this adapter has never seen that still sits on the tree is
        // kept as an opaque link, so the records below it stay reachable.
        if let uuid = raw.uuid, raw.hasParentKey, !ClaudeMetadata.knownTypes.contains(type) {
            return .record(
                ClaudeRecord(
                    uuid: uuid, parentUUID: raw.parentUUID, kind: .unknown(type),
                    byteOffset: line.offset, byteLength: line.length,
                    isSidechain: raw.isSidechain ?? false, agentID: raw.agentID))
        }
        return .metadata(ClaudeMetadata(raw, type: type))
    }
}

/// A record on the conversation tree: a message, a tool result, a system
/// event or an attachment.
package struct ClaudeRecord: Sendable, Equatable {
    package enum Kind: Sendable, Equatable {
        case user
        case assistant
        /// A `system` record and its `subtype`.
        case system(String)
        /// An `attachment` record and its `attachment.type`.
        case attachment(String)
        /// Written by older releases; never shown and never a leaf.
        case progress
        /// A record type this adapter does not know.
        case unknown(String)
    }

    package let uuid: String
    package let parentUUID: String?
    package let kind: Kind
    /// Where the record's line starts: the only ordering key. Timestamps are
    /// not monotonic in file order.
    package let byteOffset: UInt64
    package let byteLength: Int
    package var isSidechain = false
    package var isMeta = false
    package var isShortened = false
    package var teamName: String?
    package var agentID: String?
    /// `timestamp` as written: the Host's clock, for display only.
    package var timestamp: String?

    /// The message content of a user or assistant record. A string content
    /// is one text block.
    package var blocks: [ClaudeContentBlock] = []
    /// The API message an assistant block belongs to. Claude Code writes
    /// each block of one response as its own record.
    package var messageID: String?
    /// The model an assistant record names (`message.model`).
    package var model: String?
    /// The reasoning effort the reply ran at (top-level `effort`, 2.1.3xx).
    package var effort: String?
    package var apiBlockIndex: Int?
    package var thinkingDurationMilliseconds: Int?
    package var isAPIError = false

    package var promptSource: String?
    package var originKind: String?
    /// Set on messages a tool call produced, such as the skill a Skill call
    /// loaded. They read like user text but nobody typed them.
    package var sourceToolUseID: String?
    package var isCompactSummary = false
    package var userText: ChatParsedText<ClaudeUserText>?
    package var compactionSummary: ChatParsedText<ChatDivider>?
    /// On an interrupt marker: the assistant `message.id` it cut short.
    package var interruptedMessageID: String?
    /// On a tool-result record: the denial fields and the reduced
    /// `toolUseResult`.
    package var toolResult: ClaudeToolResultDetails?
    /// On a user or assistant record: the working directory it was
    /// written in, which a tool call's file paths read relative to.
    package var cwd: String?

    package var system: ClaudeSystemDetails?
    package var attachment: ClaudeAttachmentDetails?

    package var isUserOrAssistant: Bool {
        switch kind {
        case .user, .assistant: true
        default: false
        }
    }

    package var isCompactBoundary: Bool { kind == .system("compact_boundary") }

    package var toolResults: [ClaudeToolResult] {
        blocks.compactMap {
            if case .toolResult(let result) = $0 { return result }
            return nil
        }
    }

    package var toolUses: [ClaudeToolUse] {
        blocks.compactMap {
            if case .toolUse(let use) = $0 { return use }
            return nil
        }
    }

    package var texts: [String] {
        blocks.compactMap {
            if case .text(let text) = $0 { return text }
            return nil
        }
    }

    package var imageCount: Int {
        blocks.reduce(0) { count, block in block == .image ? count + 1 : count }
    }
}

package enum ClaudeContentBlock: Sendable, Equatable {
    case text(String)
    /// The reasoning text, often empty: recent models record a signature
    /// only.
    case thinking(String)
    case redactedThinking
    case toolUse(ClaudeToolUse)
    case toolResult(ClaudeToolResult)
    /// An image. Only its presence is kept, never its data.
    case image
    /// The request fell back to another model.
    case fallback(from: String?, to: String?)
    /// A block type with nothing to show (`tool_reference`, `document`, or
    /// one this adapter does not know).
    case other(String)
}

package struct ClaudeToolUse: Sendable, Equatable {
    package let id: String
    package let name: String
    package var input: ClaudeToolInput

    package init(id: String, name: String, input: ClaudeToolInput) {
        self.id = id
        self.name = name
        self.input = input
    }
}

/// The fields of a tool call's input that rows and Blocked cards use. Large
/// inputs (a written file, an edit's strings) are not kept, except a plan
/// file's content.
package struct ClaudeToolInput: Sendable, Equatable {
    package var command: String?
    package var description: String?
    /// `file_path`, or `notebook_path` for notebook tools.
    package var filePath: String?
    package var path: String?
    package var pattern: String?
    package var url: String?
    package var query: String?
    package var prompt: String?
    package var subagentType: String?
    package var plan: String?
    package var planFilePath: String?
    package var questions: [ChatQuestion] = []
    package var todos: [ClaudeTodo]?
    package var skill: String?
    package var arguments: String?
    /// An Agent call's `name`, which makes it spawn a teammate.
    package var teammateName: String?
    /// TaskCreate's task name, and the task and status a TaskUpdate sets.
    package var subject: String?
    package var taskID: String?
    package var status: String?
    /// A Write's content, kept only for a file under `.claude/plans/`: an
    /// ExitPlanMode call in the same message can carry the plan as it
    /// stood before that Write.
    package var planContent: String?
    /// SendMessage's `to` when its `message` is text; nil for a protocol
    /// request such as a shutdown, which wakes no teammate to work.
    package var messageRecipient: String?

    package init(command: String? = nil, description: String? = nil, filePath: String? = nil, path: String? = nil, pattern: String? = nil, url: String? = nil, query: String? = nil, prompt: String? = nil, subagentType: String? = nil, plan: String? = nil, planFilePath: String? = nil, questions: [ChatQuestion] = [], todos: [ClaudeTodo]? = nil, skill: String? = nil, arguments: String? = nil, teammateName: String? = nil, subject: String? = nil, taskID: String? = nil, status: String? = nil, planContent: String? = nil, messageRecipient: String? = nil) {
        self.command = command
        self.description = description
        self.filePath = filePath
        self.path = path
        self.pattern = pattern
        self.url = url
        self.query = query
        self.prompt = prompt
        self.subagentType = subagentType
        self.plan = plan
        self.planFilePath = planFilePath
        self.questions = questions
        self.todos = todos
        self.skill = skill
        self.arguments = arguments
        self.teammateName = teammateName
        self.subject = subject
        self.taskID = taskID
        self.status = status
        self.planContent = planContent
        self.messageRecipient = messageRecipient
    }
}

package struct ClaudeTodo: Sendable, Equatable {
    package var content: String
    package var status: String?

    package init(content: String, status: String? = nil) {
        self.content = content
        self.status = status
    }
}

/// One `tool_result` block.
package struct ClaudeToolResult: Sendable, Equatable {
    package let toolUseID: String
    package var isError: Bool
    /// The result's text capped to a preview, with its image count.
    package var content: ChatToolPreview

    package init(toolUseID: String, isError: Bool, content: ChatToolPreview) {
        self.toolUseID = toolUseID
        self.isError = isError
        self.content = content
    }
}

/// The fields beside a tool result that say how the call ended.
package struct ClaudeToolResultDetails: Sendable, Equatable {
    /// `user-rejected`, `permission-rule`, `automode-blocked`, …
    package var denialKind: String?
    package var userFeedback: String?
    /// The approval request expired or was closed unanswered.
    package var isDenialUnanswered = false
    package var result: ClaudeToolUseResult?

    package init(
        denialKind: String? = nil,
        userFeedback: String? = nil,
        isDenialUnanswered: Bool = false,
        result: ClaudeToolUseResult? = nil
    ) {
        self.denialKind = denialKind
        self.userFeedback = userFeedback
        self.isDenialUnanswered = isDenialUnanswered
        self.result = result
    }
}

/// `toolUseResult`, reduced to what a row shows. The full output stays in
/// the file and is re-read on demand.
package struct ClaudeToolUseResult: Sendable, Equatable {
    /// Bash `stdout`, then `stderr`, capped.
    package var commandOutput: ChatToolPreview?
    /// The task a Bash or PowerShell call left running in the background:
    /// asked to, timed out, or moved there by the user or the program.
    package var backgroundTaskID: String?
    /// Monitor: how long until the program stops it, and whether it is one
    /// that never expires.
    package var monitorTimeoutMilliseconds: Int?
    package var isPersistentMonitor = false
    package var persistedOutputPath: String?
    /// Write `create`/`update`; Read `text`/`image`/…
    package var type: String?
    package var filePath: String?
    /// Line counts from `structuredPatch`, or a created file's lines.
    package var diff: ChatDiffStats?
    /// The files the call changed: an edit's `structuredPatch` or a created
    /// file's content, or Bash's `bashEditDiff`. Hunks are capped.
    package var fileChanges: ChatFileChanges?
    /// Agent: `completed`, `async_launched`, `remote_launched`,
    /// `teammate_spawned`; Workflow: `async_launched`.
    package var status: String?
    package var agentID: String?
    /// The teammate a `teammate_spawned` Agent call started.
    package var teammateName: String?
    /// Workflow: the id its task notification names, its kind
    /// (`local_workflow`), its name, the run its journal is filed under
    /// (`wf_…`), and what it says it does.
    package var taskID: String?
    package var taskType: String?
    package var workflowName: String?
    package var runID: String?
    package var workflowSummary: String?
    /// A completed Agent's final report, capped.
    package var agentReport: ChatToolPreview?
    /// AskUserQuestion answers by question text.
    package var answers: [String: String] = [:]
    /// ExitPlanMode: the plan as approved, which can differ from the input.
    package var plan: String?
    package var todos: [ClaudeTodo]?
}

package struct ClaudeSystemDetails: Sendable, Equatable {
    /// `content`, capped: local command input and output, notices.
    package var content: String?
    package var logicalParentUUID: String?
    package var compaction: ClaudeCompaction?
    package var retractedMessageUUIDs: [String] = []
    package var originalModel: String?
    package var fallbackModel: String?
    /// `commandRun` on a local command record.
    package var commandRun: ChatCommandInvocation?
    /// `prompt` on a `scheduled_task_fire`: what the scheduled task asks.
    package var scheduledPrompt: String?
    package var level: String?
    /// Whether `turn_duration` carried `messageCount`, as real CLI records do.
    package var hasTurnMessageCount = false
    /// `turn_duration`'s `pendingWorkflowCount`, omitted when zero.
    package var pendingWorkflowCount: Int?
    /// `turn_duration`'s `pendingBackgroundAgentCount`, omitted when zero.
    package var pendingBackgroundAgentCount: Int?
}

/// `compactMetadata` of a `compact_boundary`.
package struct ClaudeCompaction: Sendable, Equatable {
    package struct Segment: Sendable, Equatable {
        package var headUUID: String
        package var anchorUUID: String
        package var tailUUID: String

        package init(headUUID: String, anchorUUID: String, tailUUID: String) {
            self.headUUID = headUUID
            self.anchorUUID = anchorUUID
            self.tailUUID = tailUUID
        }
    }

    package struct PreservedMessages: Sendable, Equatable {
        package var anchorUUID: String
        package var uuids: [String]

        package init(anchorUUID: String, uuids: [String]) {
            self.anchorUUID = anchorUUID
            self.uuids = uuids
        }
    }

    package var preservedSegment: Segment?
    package var preservedMessages: PreservedMessages?

    package init(preservedSegment: Segment? = nil, preservedMessages: PreservedMessages? = nil) {
        self.preservedSegment = preservedSegment
        self.preservedMessages = preservedMessages
    }
}

package struct ClaudeAttachmentDetails: Sendable, Equatable {
    package var queuedCommand: ClaudeQueuedCommand?
    /// `plan_mode` and `plan_mode_exit`.
    package var planFilePath: String?
    package var taskStatus: ClaudeTaskStatus?

    package init(queuedCommand: ClaudeQueuedCommand? = nil, planFilePath: String? = nil, taskStatus: ClaudeTaskStatus? = nil) {
        self.queuedCommand = queuedCommand
        self.planFilePath = planFilePath
        self.taskStatus = taskStatus
    }
}

package struct ClaudeTaskStatus: Sendable, Equatable {
    package var taskID: String
    package var status: String?
    package var description: String?
    package var command: String?
    package var toolUseID: String?

    package init(taskID: String, status: String? = nil, description: String? = nil, command: String? = nil, toolUseID: String? = nil) {
        self.taskID = taskID
        self.status = status
        self.description = description
        self.command = command
        self.toolUseID = toolUseID
    }
}

/// A `queued_command` attachment: a prompt or notification delivered while
/// a turn was running.
package struct ClaudeQueuedCommand: Sendable, Equatable {
    package let userText: ChatParsedText<ClaudeUserText>
    package var text: String { userText.text }
    package var imageCount: Int
    package var imagePaths: [String] = []
    package var sourceUUID: String?
    /// `prompt` or `task-notification`.
    package var commandMode: String?
    package var originKind: String?
    package var isMeta: Bool

    package init(text: String, imageCount: Int, imagePaths: [String] = [], sourceUUID: String? = nil, commandMode: String? = nil, originKind: String? = nil, isMeta: Bool) {
        userText = ChatParsedText(text)
        self.imageCount = imageCount
        self.imagePaths = imagePaths
        self.sourceUUID = sourceUUID
        self.commandMode = commandMode
        self.originKind = originKind
        self.isMeta = isMeta
    }
}

/// A record off the conversation tree. Most are re-appended in blocks so
/// the file's tail holds current values: the last one wins.
package enum ClaudeMetadata: Sendable, Equatable {
    case customTitle(String)
    case aiTitle(String)
    /// The legacy title source.
    case summary(String)
    case lastPrompt(String)
    case permissionMode(String)
    case relocated(cwd: String)
    case continuedIn(sessionID: String)
    case queueOperation(operation: String, content: String?, timestamp: String?)
    case frameLink(url: String, title: String?, path: String?, count: Int?, timestamp: String?)
    case frameLinkCount(count: Int, timestamp: String?)
    case callStarted(toolUseID: String)
    /// A type with nothing Chat uses.
    case other(String)

    /// Types the CLI writes off the tree (`cli@77766524` and the re-append
    /// list). Anything else is reported as unknown.
    package static let knownTypes: Set<String> = [
        "last-prompt", "custom-title", "ai-title", "tag", "relocated", "agent-name",
        "agent-color", "agent-setting", "mode", "permission-mode", "isolation-latch",
        "dev-mods", "memory-mode", "atis-latch", "worktree-state", "pr-link", "frame-link",
        "file-history-snapshot", "file-history-delta", "continued-in", "content-replacement",
        "api-request-shape", "api-request-blob", "fork-context-ref", "ended-by-model",
        "history-suppression", "attribution-snapshot", "cost-state", "queue-operation",
        "observer-ref", "summary", "call-started",
    ]

    fileprivate init(_ raw: RawLine, type: String) {
        switch type {
        case "custom-title":
            self = raw.customTitle.map(Self.customTitle) ?? .other(type)
        case "ai-title":
            self = raw.aiTitle.map(Self.aiTitle) ?? .other(type)
        case "summary":
            self = raw.summary.map(Self.summary) ?? .other(type)
        case "last-prompt":
            self = raw.lastPrompt.map(Self.lastPrompt) ?? .other(type)
        case "permission-mode":
            self = raw.permissionMode.map(Self.permissionMode) ?? .other(type)
        case "relocated":
            self = raw.relocatedCwd.map { .relocated(cwd: $0) } ?? .other(type)
        case "continued-in":
            self = raw.continuedInSessionID.map { .continuedIn(sessionID: $0) } ?? .other(type)
        case "queue-operation":
            self =
                raw.operation.map { .queueOperation(operation: $0, content: raw.content, timestamp: raw.timestamp) }
                ?? .other(type)
        case "frame-link":
            if let url = raw.frameUrl, !url.isEmpty {
                self = .frameLink(
                    url: url,
                    title: raw.title,
                    path: raw.path,
                    count: raw.artifactCount,
                    timestamp: raw.timestamp)
            } else if let count = raw.artifactCount {
                self = .frameLinkCount(count: count, timestamp: raw.timestamp)
            } else {
                self = .other(type)
            }
        case "call-started":
            if let id = raw.toolUseID, !id.isEmpty {
                self = .callStarted(toolUseID: id)
            } else {
                self = .other(type)
            }
        default:
            self = .other(type)
        }
    }
}

// MARK: - Reduction

package extension ClaudeRecord {
    /// The most `content` a system record keeps. Local command output can be
    /// long; a notice shows a capped part of it.
    static let systemContentCap = 16 * 1_024

    fileprivate init(_ raw: RawLine, type: String, uuid: String, line: ChatLine) {
        let kind: Kind =
            switch type {
            case "user": .user
            case "assistant": .assistant
            case "system": .system(raw.subtype ?? "")
            case "attachment": .attachment(raw.attachment?.type ?? "")
            default: .progress
            }
        self.init(
            uuid: uuid, parentUUID: raw.parentUUID, kind: kind,
            byteOffset: line.offset, byteLength: line.length,
            isSidechain: raw.isSidechain ?? false, isMeta: raw.isMeta ?? false,
            teamName: raw.teamName, agentID: raw.agentID, timestamp: raw.timestamp)
        switch kind {
        case .user, .assistant:
            blocks = raw.message?.content.map(ClaudeContentBlock.init) ?? []
            messageID = raw.message?.id
            model = raw.message?.model
            effort = raw.effort
            apiBlockIndex = raw.apiBlockIndex
            thinkingDurationMilliseconds = raw.thinkingDurationMs
            isAPIError = raw.isApiErrorMessage ?? false
            promptSource = raw.promptSource
            originKind = raw.origin?.kind
            sourceToolUseID = raw.sourceToolUseID
            isCompactSummary = (raw.isCompactSummary ?? false) || (raw.isVisibleInTranscriptOnly ?? false)
            interruptedMessageID = raw.interruptedMessageId
            cwd = raw.cwd
            if blocks.contains(where: { if case .toolResult = $0 { true } else { false } }) {
                toolResult = ClaudeToolResultDetails(
                    denialKind: raw.toolDenialKind, userFeedback: raw.userFeedback,
                    isDenialUnanswered: raw.toolDenialUnanswered,
                    result: raw.toolUseResult.map { ClaudeToolUseResult($0, directory: raw.cwd) })
            } else if kind == .user {
                let text = texts.joined(separator: "\n")
                userText = ChatParsedText(text)
                if isCompactSummary { compactionSummary = ChatParsedText(text) }
            }
            if let shortened = line.shortenedKeys {
                markShortened(shortened)
            }
        case .system:
            system = ClaudeSystemDetails(
                content: raw.content.map { String($0.prefix(Self.systemContentCap)) },
                logicalParentUUID: raw.logicalParentUUID,
                compaction: raw.compactMetadata.map(ClaudeCompaction.init),
                retractedMessageUUIDs: raw.retractedMessageUuids ?? [],
                originalModel: raw.originalModel, fallbackModel: raw.fallbackModel,
                commandRun: raw.commandRun.flatMap { run in
                    run.command.map {
                        ChatCommandInvocation(
                            name: $0.hasPrefix("/") ? String($0.dropFirst()) : $0, arguments: run.args ?? "")
                    }
                },
                scheduledPrompt: raw.prompt.map { String($0.prefix(Self.systemContentCap)) },
                level: raw.level,
                hasTurnMessageCount: raw.hasTurnMessageCount,
                pendingWorkflowCount: raw.pendingWorkflowCount,
                pendingBackgroundAgentCount: raw.pendingBackgroundAgentCount)
            if raw.subtype == "local_command" { userText = ChatParsedText(system?.content ?? "") }
        case .attachment(let attachmentType):
            guard let rawAttachment = raw.attachment else { break }
            var details = ClaudeAttachmentDetails(planFilePath: rawAttachment.planFilePath)
            if attachmentType == "queued_command" {
                let blocks = rawAttachment.prompt ?? []
                details.queuedCommand = ClaudeQueuedCommand(
                    text: blocks.compactMap { $0.type == "text" ? $0.text : nil }.joined(separator: "\n"),
                    imageCount: blocks.filter { $0.type == "image" }.count,
                    imagePaths: (rawAttachment.inlinedImagePaths ?? []).filter { !$0.isEmpty },
                    sourceUUID: rawAttachment.sourceUUID.flatMap { $0.isEmpty ? nil : $0 },
                    commandMode: rawAttachment.commandMode,
                    originKind: rawAttachment.origin?.kind, isMeta: rawAttachment.isMeta ?? false)
            }
            if attachmentType == "task_status", let taskID = rawAttachment.taskId, !taskID.isEmpty {
                details.taskStatus = ClaudeTaskStatus(
                    taskID: taskID, status: rawAttachment.status, description: rawAttachment.description,
                    command: rawAttachment.shell?.command, toolUseID: rawAttachment.shell?.toolUseId)
            }
            attachment = details
        case .progress, .unknown:
            break
        }
        isShortened = line.shortenedKeys != nil
    }

    private mutating func markShortened(_ keys: Set<String>) {
        let unknown = keys.contains(HostTranscriptSkim.unknownKey)
        let text = unknown || !keys.isDisjoint(with: ["content", "text", HostTranscriptSkim.arrayElementKey])
        let output = unknown || !keys.isDisjoint(with: ["stdout", "stderr"])
        let hunks = unknown || keys.contains(HostTranscriptSkim.arrayElementKey)
        if text {
            blocks = blocks.map { block in
                guard case .toolResult(var result) = block else { return block }
                result.content.isTruncated = true
                return .toolResult(result)
            }
        }
        guard var details = toolResult, var result = details.result else { return }
        if output { result.commandOutput?.isTruncated = true }
        if text { result.agentReport?.isTruncated = true }
        let created = text && result.type == "create"
        if created { result.diff = nil }
        if hunks || created, var changes = result.fileChanges {
            changes.files = changes.files.map { file in
                var file = file
                file.isLineCut = true
                return file
            }
            result.fileChanges = changes
        }
        details.result = result
        toolResult = details
    }
}

package extension ClaudeContentBlock {
    /// Droid also records messages using these content blocks, inside its own envelope.
    static func decode<Key: CodingKey>(from container: KeyedDecodingContainer<Key>, forKey key: Key) -> [Self] {
        RawBlock.blocks(in: container, key)?.map(Self.init) ?? []
    }

    fileprivate init(_ raw: RawBlock) {
        switch raw.type {
        case "text":
            self = .text(raw.text ?? "")
        case "thinking":
            self = .thinking(raw.thinking ?? "")
        case "redacted_thinking":
            self = .redactedThinking
        case "tool_use", "server_tool_use":
            self = .toolUse(
                ClaudeToolUse(
                    id: raw.id ?? "", name: raw.name ?? "",
                    input: raw.input.map(ClaudeToolInput.init) ?? ClaudeToolInput()))
        case "tool_result":
            let parts = raw.content ?? []
            let text = parts.compactMap { $0.type == "text" ? $0.text : nil }.joined(separator: "\n")
            self = .toolResult(
                ClaudeToolResult(
                    toolUseID: raw.toolUseID ?? "", isError: raw.isError ?? false,
                    content: ChatToolPreview(
                        capping: text, imageCount: parts.filter { $0.type == "image" }.count)))
        case "image":
            self = .image
        case "fallback":
            self = .fallback(from: raw.from?.model, to: raw.to?.model)
        default:
            self = .other(raw.type ?? "")
        }
    }
}

package extension ClaudeToolInput {
    fileprivate init(_ raw: RawToolInput) {
        self.init(
            command: raw.command, description: raw.description,
            filePath: raw.filePath ?? raw.notebookPath, path: raw.path, pattern: raw.pattern,
            url: raw.url, query: raw.query, prompt: raw.prompt, subagentType: raw.subagentType,
            plan: raw.plan, planFilePath: raw.planFilePath,
            questions: (raw.questions ?? []).compactMap { question in
                guard let text = question.question else { return nil }
                return ChatQuestion(
                    header: question.header, text: text,
                    options: (question.options ?? []).compactMap { option in
                        option.label.map {
                            ChatQuestion.Option(label: $0, detail: option.description, preview: option.preview)
                        }
                    },
                    isMultiSelect: question.multiSelect ?? false)
            },
            todos: raw.todos?.compactMap(ClaudeTodo.init), skill: raw.skill, arguments: raw.args,
            teammateName: raw.name, subject: raw.subject, taskID: raw.taskId, status: raw.status, planContent: raw.planContent,
            messageRecipient: raw.messageRecipient)
    }
}

package extension ClaudeTodo {
    fileprivate init?(_ raw: RawTodo) {
        guard let content = raw.content else { return nil }
        self.init(content: content, status: raw.status)
    }
}

package extension ClaudeToolUseResult {
    /// `directory` is the record's `cwd`, which file paths read relative to.
    fileprivate init(_ raw: RawToolUseResult, directory: String?) {
        self.init()
        let output = [raw.stdout, raw.stderr].compactMap { $0 }.filter { !$0.isEmpty }
        if !output.isEmpty {
            commandOutput = ClaudeText.preview(joining: output)
        }
        backgroundTaskID = raw.backgroundTaskId
        monitorTimeoutMilliseconds = raw.timeoutMs
        isPersistentMonitor = raw.persistent ?? false
        persistedOutputPath = raw.persistedOutputPath
        type = raw.type
        filePath = raw.filePath
        if let hunks = raw.structuredPatch, !hunks.isEmpty {
            let change = ChatFileChange(
                path: raw.filePath ?? "", kind: .updated, recorded: hunks.map(ChatDiffHunk.init))
            diff = ChatDiffStats(added: change.added, removed: change.removed)
            fileChanges = ChatFileChanges(files: [change], directory: directory)
        } else if raw.type == "create", let content = raw.contentText {
            let change = ChatFileChange.allAdded(path: raw.filePath ?? "", content: content, kind: .created)
            diff = ChatDiffStats(added: change.added, removed: 0)
            fileChanges = ChatFileChanges(files: [change], directory: directory)
        }
        if let recorded = raw.bashEditDiff, let changes = Self.fileChanges(recorded, directory: directory) {
            fileChanges = changes
        }
        status = raw.status
        agentID = raw.agentId
        teammateName = raw.name
        taskID = raw.taskId
        taskType = raw.taskType
        workflowName = raw.workflowName
        runID = raw.runId
        workflowSummary = raw.summary
        if let report = raw.contentBlocks?.compactMap({ $0.type == "text" ? $0.text : nil }), !report.isEmpty {
            agentReport = ChatToolPreview(capping: report.joined(separator: "\n"))
        }
        answers = raw.answers ?? [:]
        plan = raw.plan
        todos = raw.newTodos?.compactMap(ClaudeTodo.init)
    }

    /// The changes a Bash command made, or nil when the record says nothing
    /// a row shows: no file, no count and no note.
    private static func fileChanges(_ recorded: RawBashEditDiff, directory: String?) -> ChatFileChanges? {
        var changes = ChatFileChanges(
            files: [], moreFiles: max(recorded.moreFiles ?? 0, 0), directory: directory,
            isShared: recorded.shared ?? false, isUnavailable: recorded.unavailable ?? false,
            isSkipped: recorded.skipped ?? false)
        for file in recorded.files ?? [] {
            guard let path = file.filePath, !path.isEmpty else { continue }
            guard changes.files.count < ChatFileChanges.maximumFiles else {
                changes.moreFiles += 1
                continue
            }
            let kind: ChatFileChange.Kind =
                file.created == true ? .created : file.deleted == true ? .deleted : .updated
            changes.files.append(
                ChatFileChange(path: path, kind: kind, recorded: (file.hunks ?? []).map(ChatDiffHunk.init)))
        }
        guard !changes.files.isEmpty || changes.moreFiles > 0 || changes.isShared || changes.isUnavailable
            || changes.isSkipped
        else { return nil }
        return changes
    }
}

package extension ClaudeCompaction {
    fileprivate init(_ raw: RawCompactMetadata) {
        self.init()
        if let segment = raw.preservedSegment, let head = segment.headUuid, let anchor = segment.anchorUuid,
            let tail = segment.tailUuid
        {
            preservedSegment = Segment(headUUID: head, anchorUUID: anchor, tailUUID: tail)
        }
        if let messages = raw.preservedMessages, let anchor = messages.anchorUuid, let uuids = messages.uuids {
            preservedMessages = PreservedMessages(anchorUUID: anchor, uuids: uuids)
        }
    }
}

// MARK: - Wire shapes

package extension KeyedDecodingContainer {
    /// The value at `key`, or nil when it is absent, null or of another
    /// type: one odd field never costs the whole record.
    fileprivate func lenient<T: Decodable>(_ type: T.Type, _ key: Key) -> T? {
        (try? decodeIfPresent(type, forKey: key)) ?? nil
    }
}

private struct RawLine: Decodable {
    var type: String?
    var subtype: String?
    var uuid: String?
    var parentUUID: String?
    var hasParentKey = false
    var logicalParentUUID: String?
    var isSidechain: Bool?
    var isMeta: Bool?
    var teamName: String?
    var agentID: String?
    var message: RawMessage?
    var apiBlockIndex: Int?
    var thinkingDurationMs: Int?
    var effort: String?
    var isApiErrorMessage: Bool?
    var promptSource: String?
    var origin: RawOrigin?
    var sourceToolUseID: String?
    var isCompactSummary: Bool?
    var isVisibleInTranscriptOnly: Bool?
    var interruptedMessageId: String?
    var toolUseResult: RawToolUseResult?
    var toolDenialKind: String?
    var userFeedback: String?
    var toolDenialUnanswered = false
    var content: String?
    var compactMetadata: RawCompactMetadata?
    var retractedMessageUuids: [String]?
    var originalModel: String?
    var fallbackModel: String?
    var prompt: String?
    var commandRun: RawCommandRun?
    var attachment: RawAttachment?
    var customTitle: String?
    var aiTitle: String?
    var summary: String?
    var lastPrompt: String?
    var permissionMode: String?
    var relocatedCwd: String?
    var continuedInSessionID: String?
    var operation: String?
    var cwd: String?
    var timestamp: String?
    var hasTurnMessageCount = false
    var pendingWorkflowCount: Int?
    var pendingBackgroundAgentCount: Int?
    var level: String?
    var frameUrl: String?
    var title: String?
    var path: String?
    var artifactCount: Int?
    var toolUseID: String?

    private enum CodingKeys: String, CodingKey {
        case type, subtype, uuid, parentUuid, logicalParentUuid, isSidechain, isMeta, teamName
        case agentId, message, apiBlockIndex, thinkingDurationMs, effort, isApiErrorMessage
        case promptSource, origin, sourceToolUseID, isCompactSummary, isVisibleInTranscriptOnly
        case interruptedMessageId
        case toolUseResult, toolDenialKind, userFeedback, toolDenialUnanswered, content
        case compactMetadata, retractedMessageUuids, originalModel, fallbackModel, commandRun, prompt
        case attachment, customTitle, aiTitle, summary, lastPrompt, permissionMode, relocatedCwd
        case continuedInSessionId, operation, cwd, timestamp
        case messageCount, pendingWorkflowCount, pendingBackgroundAgentCount, level
        case frameUrl, title, path, artifactCount
        case toolUseId
        case toolUseIDSnake = "tool_use_id"
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = c.lenient(String.self, .type)
        subtype = c.lenient(String.self, .subtype)
        uuid = c.lenient(String.self, .uuid)
        parentUUID = c.lenient(String.self, .parentUuid)
        hasParentKey = c.contains(.parentUuid)
        logicalParentUUID = c.lenient(String.self, .logicalParentUuid)
        isSidechain = c.lenient(Bool.self, .isSidechain)
        isMeta = c.lenient(Bool.self, .isMeta)
        teamName = c.lenient(String.self, .teamName)
        agentID = c.lenient(String.self, .agentId)
        message = c.lenient(RawMessage.self, .message)
        apiBlockIndex = c.lenient(Int.self, .apiBlockIndex)
        thinkingDurationMs = c.lenient(Int.self, .thinkingDurationMs)
        effort = c.lenient(String.self, .effort)
        isApiErrorMessage = c.lenient(Bool.self, .isApiErrorMessage)
        promptSource = c.lenient(String.self, .promptSource)
        origin = c.lenient(RawOrigin.self, .origin)
        sourceToolUseID = c.lenient(String.self, .sourceToolUseID)
        isCompactSummary = c.lenient(Bool.self, .isCompactSummary)
        isVisibleInTranscriptOnly = c.lenient(Bool.self, .isVisibleInTranscriptOnly)
        interruptedMessageId = c.lenient(String.self, .interruptedMessageId)
        toolUseResult = c.lenient(RawToolUseResult.self, .toolUseResult)
        toolDenialKind = c.lenient(String.self, .toolDenialKind)
        userFeedback = c.lenient(String.self, .userFeedback)
        // A reason string in 2.1.291 (`stream-closed`); a flag is accepted too.
        toolDenialUnanswered =
            c.lenient(Bool.self, .toolDenialUnanswered)
            ?? c.lenient(String.self, .toolDenialUnanswered).map { !$0.isEmpty } ?? false
        if let stringContent = c.lenient(String.self, .content) {
            content = stringContent
        } else if type == "queue-operation", let blocks = RawBlock.blocks(in: c, .content) {
            let joined = blocks.compactMap { $0.type == "text" ? $0.text : nil }.joined(separator: "\n")
            content = joined.isEmpty ? nil : joined
        }
        compactMetadata = c.lenient(RawCompactMetadata.self, .compactMetadata)
        retractedMessageUuids = c.lenient([String].self, .retractedMessageUuids)
        originalModel = c.lenient(String.self, .originalModel)
        fallbackModel = c.lenient(String.self, .fallbackModel)
        prompt = c.lenient(String.self, .prompt)
        commandRun = c.lenient(RawCommandRun.self, .commandRun)
        attachment = c.lenient(RawAttachment.self, .attachment)
        customTitle = c.lenient(String.self, .customTitle)
        aiTitle = c.lenient(String.self, .aiTitle)
        summary = c.lenient(String.self, .summary)
        lastPrompt = c.lenient(String.self, .lastPrompt)
        permissionMode = c.lenient(String.self, .permissionMode)
        relocatedCwd = c.lenient(String.self, .relocatedCwd)
        continuedInSessionID = c.lenient(String.self, .continuedInSessionId)
        operation = c.lenient(String.self, .operation)
        cwd = c.lenient(String.self, .cwd)
        timestamp = c.lenient(String.self, .timestamp)
        hasTurnMessageCount = c.lenient(Int.self, .messageCount) != nil
        pendingWorkflowCount = c.lenient(Int.self, .pendingWorkflowCount)
        pendingBackgroundAgentCount = c.lenient(Int.self, .pendingBackgroundAgentCount)
        level = c.lenient(String.self, .level)
        frameUrl = c.lenient(String.self, .frameUrl)
        title = c.lenient(String.self, .title)
        path = c.lenient(String.self, .path)
        artifactCount = c.lenient(Int.self, .artifactCount)
        toolUseID = c.lenient(String.self, .toolUseId) ?? c.lenient(String.self, .toolUseIDSnake)
    }
}

private struct RawOrigin: Decodable {
    var kind: String?

    private enum CodingKeys: String, CodingKey { case kind }

    init(from decoder: any Decoder) throws {
        kind = try? decoder.container(keyedBy: CodingKeys.self).lenient(String.self, .kind)
    }
}

/// A message's content: a string, or an array of blocks.
private struct RawMessage: Decodable {
    var id: String?
    var model: String?
    var content: [RawBlock] = []

    private enum CodingKeys: String, CodingKey { case id, model, content }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenient(String.self, .id)
        model = c.lenient(String.self, .model)
        content = RawBlock.blocks(in: c, .content) ?? []
    }
}

/// Any content block. Every field any block type uses is optional, and an
/// element that is not an object decodes as a block without a type, so one
/// odd element never fails its array.
private struct RawBlock: Decodable {
    struct Model: Decodable {
        var model: String?
    }

    var type: String?
    var text: String?
    var thinking: String?
    var id: String?
    var name: String?
    var input: RawToolInput?
    var toolUseID: String?
    var content: [RawBlock]?
    var isError: Bool?
    var from: Model?
    var to: Model?

    private enum CodingKeys: String, CodingKey {
        case type, text, thinking, id, name, input, content, from, to
        case toolUseID = "tool_use_id"
        case isError = "is_error"
    }

    init(text: String) {
        type = "text"
        self.text = text
    }

    init(from decoder: any Decoder) throws {
        guard let c = try? decoder.container(keyedBy: CodingKeys.self) else { return }
        type = c.lenient(String.self, .type)
        text = c.lenient(String.self, .text)
        thinking = c.lenient(String.self, .thinking)
        id = c.lenient(String.self, .id)
        name = c.lenient(String.self, .name)
        input = c.lenient(RawToolInput.self, .input)
        toolUseID = c.lenient(String.self, .toolUseID)
        content = Self.blocks(in: c, .content)
        isError = c.lenient(Bool.self, .isError)
        from = c.lenient(Model.self, .from)
        to = c.lenient(Model.self, .to)
    }

    /// A string reads as one text block.
    static func blocks<Key: CodingKey>(in container: KeyedDecodingContainer<Key>, _ key: Key) -> [RawBlock]? {
        if let text = container.lenient(String.self, key) {
            return [RawBlock(text: text)]
        }
        return container.lenient([RawBlock].self, key)
    }
}

private struct RawPermissionRequest: Decodable {
    var toolName: String?
    var toolUseID: String?
    var agentID: String?
    var toolInput: RawToolInput?

    private enum CodingKeys: String, CodingKey {
        case toolName = "tool_name"
        case toolUseID = "tool_use_id"
        case agentID = "agent_id"
        case toolInput = "tool_input"
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        toolName = c.lenient(String.self, .toolName)
        toolUseID = c.lenient(String.self, .toolUseID)
        agentID = c.lenient(String.self, .agentID)
        toolInput = c.lenient(RawToolInput.self, .toolInput)
    }
}

package struct ClaudePermissionRequest: Sendable {
    package let toolUse: ClaudeToolUse
    package let agentID: String?

    package var isSubagent: Bool { agentID != nil }

    package init?(data: Data) {
        guard let raw = try? JSONDecoder().decode(RawPermissionRequest.self, from: data),
            let name = raw.toolName, !name.isEmpty
        else { return nil }
        toolUse = ClaudeToolUse(
            id: raw.toolUseID ?? "", name: name, input: raw.toolInput.map(ClaudeToolInput.init) ?? ClaudeToolInput())
        let trimmed = raw.agentID?.trimmingCharacters(in: .whitespacesAndNewlines)
        agentID = trimmed?.isEmpty == false ? trimmed : nil
    }
}

package extension ClaudeToolUse {
    init?(permissionRequest data: Data) {
        guard let request = ClaudePermissionRequest(data: data) else { return nil }
        self = request.toolUse
    }
}

private struct RawToolInput: Decodable {
    struct Question: Decodable {
        struct Option: Decodable {
            var label: String?
            var description: String?
            var preview: String?

            private enum CodingKeys: String, CodingKey { case label, description, preview }

            init(from decoder: any Decoder) throws {
                if let c = try? decoder.container(keyedBy: CodingKeys.self) {
                    label = c.lenient(String.self, .label)
                    description = c.lenient(String.self, .description)
                    preview = c.lenient(String.self, .preview)
                } else {
                    label = try? decoder.singleValueContainer().decode(String.self)
                }
            }
        }

        var question: String?
        var header: String?
        var options: [Option]?
        var multiSelect: Bool?

        private enum CodingKeys: String, CodingKey { case question, header, options, multiSelect }

        init(from decoder: any Decoder) throws {
            guard let c = try? decoder.container(keyedBy: CodingKeys.self) else { return }
            question = c.lenient(String.self, .question)
            header = c.lenient(String.self, .header)
            options = c.lenient([Option].self, .options)
            multiSelect = c.lenient(Bool.self, .multiSelect)
        }
    }

    var command: String?
    var description: String?
    var filePath: String?
    var notebookPath: String?
    var path: String?
    var pattern: String?
    var url: String?
    var query: String?
    var prompt: String?
    var subagentType: String?
    var plan: String?
    var planFilePath: String?
    var questions: [Question]?
    var todos: [RawTodo]?
    var skill: String?
    var args: String?
    var name: String?
    var subject: String?
    var taskId: String?
    var status: String?
    var planContent: String?
    var messageRecipient: String?

    private enum CodingKeys: String, CodingKey {
        case command, description, path, pattern, url, query, prompt, plan, planFilePath
        case questions, todos, skill, args, content, name, subject, taskId, status, to, message
        case filePath = "file_path"
        case notebookPath = "notebook_path"
        case subagentType = "subagent_type"
        case taskSnakeID = "task_id"
        case shellID = "shell_id"
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        command = c.lenient(String.self, .command)
        description = c.lenient(String.self, .description)
        filePath = c.lenient(String.self, .filePath)
        notebookPath = c.lenient(String.self, .notebookPath)
        path = c.lenient(String.self, .path)
        pattern = c.lenient(String.self, .pattern)
        url = c.lenient(String.self, .url)
        query = c.lenient(String.self, .query)
        prompt = c.lenient(String.self, .prompt)
        subagentType = c.lenient(String.self, .subagentType)
        plan = c.lenient(String.self, .plan)
        planFilePath = c.lenient(String.self, .planFilePath)
        questions = c.lenient([Question].self, .questions)
        todos = c.lenient([RawTodo].self, .todos)
        skill = c.lenient(String.self, .skill)
        args = c.lenient(String.self, .args)
        name = c.lenient(String.self, .name)
        subject = c.lenient(String.self, .subject)
        taskId =
            c.lenient(String.self, .taskId)
            ?? c.lenient(Int.self, .taskId).map(String.init)
            ?? c.lenient(String.self, .taskSnakeID)
            ?? c.lenient(String.self, .shellID)
        status = c.lenient(String.self, .status)
        if filePath?.contains("/.claude/plans/") == true {
            planContent = c.lenient(String.self, .content)
        }
        if c.lenient(String.self, .message) != nil {
            messageRecipient = c.lenient(String.self, .to)
        }
    }
}

private struct RawTodo: Decodable {
    var content: String?
    var status: String?

    private enum CodingKeys: String, CodingKey { case content, status }

    init(from decoder: any Decoder) throws {
        guard let c = try? decoder.container(keyedBy: CodingKeys.self) else { return }
        content = c.lenient(String.self, .content)
        status = c.lenient(String.self, .status)
    }
}

/// `toolUseResult`: an object for most tools, a string for errors.
private struct RawToolUseResult: Decodable {
    struct Hunk: Decodable {
        var oldStart: Int?
        var oldLines: Int?
        var newStart: Int?
        var newLines: Int?
        var lines: [String]?
    }

    var stdout: String?
    var stderr: String?
    var backgroundTaskId: String?
    var timeoutMs: Int?
    var persistent: Bool?
    var persistedOutputPath: String?
    var type: String?
    var filePath: String?
    var contentText: String?
    var contentBlocks: [RawBlock]?
    var structuredPatch: [Hunk]?
    var bashEditDiff: RawBashEditDiff?
    var status: String?
    var agentId: String?
    var name: String?
    var taskId: String?
    var taskType: String?
    var workflowName: String?
    var runId: String?
    var summary: String?
    var answers: [String: String]?
    var plan: String?
    var newTodos: [RawTodo]?

    private enum CodingKeys: String, CodingKey {
        case stdout, stderr, backgroundTaskId, persistedOutputPath, type, filePath
        case timeoutMs, persistent
        case content, structuredPatch, bashEditDiff, status, agentId, answers, plan, newTodos
        case taskId, taskType, workflowName, runId, summary, name
        case taskSnakeID = "task_id"
        case taskSnakeType = "task_type"
    }

    init(from decoder: any Decoder) throws {
        guard let c = try? decoder.container(keyedBy: CodingKeys.self) else { return }
        stdout = c.lenient(String.self, .stdout)
        stderr = c.lenient(String.self, .stderr)
        backgroundTaskId = c.lenient(String.self, .backgroundTaskId)
        timeoutMs = c.lenient(Int.self, .timeoutMs)
        persistent = c.lenient(Bool.self, .persistent)
        persistedOutputPath = c.lenient(String.self, .persistedOutputPath)
        type = c.lenient(String.self, .type)
        filePath = c.lenient(String.self, .filePath)
        contentText = c.lenient(String.self, .content)
        if contentText == nil {
            contentBlocks = c.lenient([RawBlock].self, .content)
        }
        structuredPatch = c.lenient([Hunk].self, .structuredPatch)
        bashEditDiff = c.lenient(RawBashEditDiff.self, .bashEditDiff)
        status = c.lenient(String.self, .status)
        agentId = c.lenient(String.self, .agentId)
        name = c.lenient(String.self, .name)
        taskId = c.lenient(String.self, .taskId) ?? c.lenient(String.self, .taskSnakeID)
        taskType = c.lenient(String.self, .taskType) ?? c.lenient(String.self, .taskSnakeType)
        workflowName = c.lenient(String.self, .workflowName)
        runId = c.lenient(String.self, .runId)
        summary = c.lenient(String.self, .summary)
        answers = c.lenient([String: String].self, .answers)
        plan = c.lenient(String.self, .plan)
        newTodos = c.lenient([RawTodo].self, .newTodos)
    }
}

/// What a Bash command changed in its repository, as Claude Code records it
/// when its Bash edit diff is on.
private struct RawBashEditDiff: Decodable {
    struct File: Decodable {
        var filePath: String?
        var hunks: [RawToolUseResult.Hunk]?
        var created: Bool?
        var deleted: Bool?

        private enum CodingKeys: String, CodingKey { case filePath, hunks, created, deleted }

        init(from decoder: any Decoder) throws {
            guard let c = try? decoder.container(keyedBy: CodingKeys.self) else { return }
            filePath = c.lenient(String.self, .filePath)
            hunks = c.lenient([RawToolUseResult.Hunk].self, .hunks)
            created = c.lenient(Bool.self, .created)
            deleted = c.lenient(Bool.self, .deleted)
        }
    }

    var files: [File]?
    /// Changed files with no diff recorded.
    var moreFiles: Int?
    var unavailable: Bool?
    var skipped: Bool?
    var shared: Bool?

    private enum CodingKeys: String, CodingKey { case files, moreFiles, unavailable, skipped, shared }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        files = c.lenient([File].self, .files)
        moreFiles = c.lenient(Int.self, .moreFiles)
        unavailable = c.lenient(Bool.self, .unavailable)
        skipped = c.lenient(Bool.self, .skipped)
        shared = c.lenient(Bool.self, .shared)
    }
}

package extension ChatDiffHunk {
    fileprivate init(_ hunk: RawToolUseResult.Hunk) {
        self.init(
            oldStart: hunk.oldStart ?? 0, oldLines: hunk.oldLines ?? 0,
            newStart: hunk.newStart ?? 0, newLines: hunk.newLines ?? 0, lines: hunk.lines ?? [])
    }
}

private struct RawCompactMetadata: Decodable {
    struct Segment: Decodable {
        var headUuid: String?
        var anchorUuid: String?
        var tailUuid: String?
    }

    struct Messages: Decodable {
        var anchorUuid: String?
        var uuids: [String]?
    }

    var preservedSegment: Segment?
    var preservedMessages: Messages?

    private enum CodingKeys: String, CodingKey { case preservedSegment, preservedMessages }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        preservedSegment = c.lenient(Segment.self, .preservedSegment)
        preservedMessages = c.lenient(Messages.self, .preservedMessages)
    }
}

private struct RawCommandRun: Decodable {
    var command: String?
    var args: String?

    private enum CodingKeys: String, CodingKey { case command, args }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        command = c.lenient(String.self, .command)
        args = c.lenient(String.self, .args)
    }
}

private struct RawAttachment: Decodable {
    var type: String?
    var prompt: [RawBlock]?
    var inlinedImagePaths: [String]?
    var sourceUUID: String?
    var commandMode: String?
    var origin: RawOrigin?
    var isMeta: Bool?
    var planFilePath: String?
    var taskId: String?
    var status: String?
    var description: String?
    var shell: RawTaskShell?

    private enum CodingKeys: String, CodingKey {
        case type, prompt, inlinedImagePaths, commandMode, origin, isMeta, planFilePath
        case taskId, status, description, shell
        case sourceUUID = "source_uuid"
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = c.lenient(String.self, .type)
        prompt = RawBlock.blocks(in: c, .prompt)
        inlinedImagePaths = c.lenient([String].self, .inlinedImagePaths)
        sourceUUID = c.lenient(String.self, .sourceUUID)
        commandMode = c.lenient(String.self, .commandMode)
        origin = c.lenient(RawOrigin.self, .origin)
        isMeta = c.lenient(Bool.self, .isMeta)
        planFilePath = c.lenient(String.self, .planFilePath)
        taskId = c.lenient(String.self, .taskId)
        status = c.lenient(String.self, .status)
        description = c.lenient(String.self, .description)
        shell = c.lenient(RawTaskShell.self, .shell)
    }
}

private struct RawTaskShell: Decodable {
    var command: String?
    var toolUseId: String?

    private enum CodingKeys: String, CodingKey { case command, toolUseId }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        command = c.lenient(String.self, .command)
        toolUseId = c.lenient(String.self, .toolUseId)
    }
}
