import Foundation

// MARK: - Open string values

/// A string-backed value that keeps raw values it does not know.
///
/// Codex adds item types, phases and statuses between releases. A closed enum
/// would turn every such line into a decoding error; these keep the raw value
/// so the adapter can ignore it, count it, or render it generically.
package protocol CodexOpenValue: RawRepresentable, Hashable, Sendable, Decodable, ExpressibleByStringLiteral
where RawValue == String {
    init(rawValue: String)
}

package extension CodexOpenValue {
    init(stringLiteral value: String) {
        self.init(rawValue: value)
    }
}

/// A turn item's `type` (PascalCase in the rollout).
package struct CodexItemType: CodexOpenValue {
    package let rawValue: String
    package init(rawValue: String) { self.rawValue = rawValue }

    package static let userMessage: Self = "UserMessage"
    package static let agentMessage: Self = "AgentMessage"
    package static let reasoning: Self = "Reasoning"
    package static let plan: Self = "Plan"
    package static let contextCompaction: Self = "ContextCompaction"
    package static let hookPrompt: Self = "HookPrompt"
    package static let commandExecution: Self = "CommandExecution"
    package static let fileChange: Self = "FileChange"
    package static let mcpToolCall: Self = "McpToolCall"
    package static let webSearch: Self = "WebSearch"
    package static let `extension`: Self = "Extension"
    package static let dynamicToolCall: Self = "DynamicToolCall"
    package static let functionCallOutput: Self = "FunctionCallOutput"
    package static let imageView: Self = "ImageView"
    package static let imageGeneration: Self = "ImageGeneration"
    package static let collabAgentToolCall: Self = "CollabAgentToolCall"
    package static let subAgentActivity: Self = "SubAgentActivity"
    package static let enteredReviewMode: Self = "EnteredReviewMode"
    package static let exitedReviewMode: Self = "ExitedReviewMode"

    /// Items whose content is the message itself: a prefix of one shows
    /// nothing useful, so a truncated line of these kinds is skipped.
    package var isMessage: Bool {
        [Self.userMessage, .agentMessage, .reasoning, .plan, .hookPrompt].contains(self)
    }
}

/// An assistant message's phase. Rendered the same whatever the value;
/// upstream main adds `partial_answer`.
package struct CodexMessagePhase: CodexOpenValue {
    package let rawValue: String
    package init(rawValue: String) { self.rawValue = rawValue }

    package static let commentary: Self = "commentary"
    package static let finalAnswer: Self = "final_answer"
    package static let partialAnswer: Self = "partial_answer"
}

/// A tool item's status. Most items spell it in snake_case; MCP calls use
/// camelCase (`inProgress`).
package struct CodexItemStatus: CodexOpenValue {
    package let rawValue: String
    package init(rawValue: String) { self.rawValue = rawValue }

    package static let inProgress: Self = "in_progress"
    package static let inProgressCamel: Self = "inProgress"
    package static let completed: Self = "completed"
    package static let failed: Self = "failed"
    package static let declined: Self = "declined"
    package static let interrupted: Self = "interrupted"

    /// The Chat status this records, or nil while the call has no outcome.
    package var chatStatus: ChatToolActivity.Status? {
        switch self {
        case .completed: .succeeded
        case .failed: .failed
        case .declined: .declined
        case .interrupted: .interrupted
        default: nil
        }
    }
}

/// One part of a user message (`UserInput`'s `type`).
package struct CodexUserInputType: CodexOpenValue {
    package let rawValue: String
    package init(rawValue: String) { self.rawValue = rawValue }

    package static let text: Self = "text"
    package static let image: Self = "image"
    package static let localImage: Self = "local_image"
    package static let audio: Self = "audio"
    package static let localAudio: Self = "local_audio"
    package static let skill: Self = "skill"
    package static let mention: Self = "mention"
}

/// Why a turn was aborted.
package struct CodexAbortReason: CodexOpenValue {
    package let rawValue: String
    package init(rawValue: String) { self.rawValue = rawValue }

    package static let interrupted: Self = "interrupted"
    package static let replaced: Self = "replaced"
    package static let reviewEnded: Self = "review_ended"
    package static let budgetLimited: Self = "budget_limited"
}

/// `session_meta.history_mode`.
package struct CodexHistoryMode: CodexOpenValue {
    package let rawValue: String
    package init(rawValue: String) { self.rawValue = rawValue }

    package static let paginated: Self = "paginated"
    package static let legacy: Self = "legacy"
}

// MARK: - Lenient decoding

/// Any JSON object key, so payload decoders can name keys inline.
package struct CodexKey: CodingKey, ExpressibleByStringLiteral {
    package let stringValue: String
    package var intValue: Int? { nil }

    package init(stringValue: String) { self.stringValue = stringValue }
    package init?(intValue: Int) { nil }
    package init(stringLiteral value: String) { stringValue = value }
}

package extension KeyedDecodingContainer where Key == CodexKey {
    /// The value under `key`, or nil when it is missing, null or another
    /// shape. Rollouts are written by many Codex versions; one odd field must
    /// not cost the whole line.
    func lenient<T: Decodable>(_ key: CodexKey, as type: T.Type = T.self) -> T? {
        (try? decodeIfPresent(type, forKey: key)) ?? nil
    }
}

/// Decodes nothing, so skipping a value never materializes it (a base64
/// image, a data URL).
package struct CodexSkipped: Decodable {
    package init(from decoder: any Decoder) throws {}
}

/// An array that keeps the elements it can decode and drops the rest.
package struct CodexLossyArray<Element: Decodable>: Decodable {
    package var elements: [Element]

    package init(from decoder: any Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var elements: [Element] = []
        while !container.isAtEnd {
            if let element = try? container.decode(Element.self) {
                elements.append(element)
            } else if (try? container.decode(CodexSkipped.self)) == nil {
                break
            }
        }
        self.elements = elements
    }
}

/// A string-keyed object that keeps the entries it can decode.
package struct CodexLossyDictionary<Value: Decodable>: Decodable {
    package var entries: [String: Value]

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodexKey.self)
        var entries: [String: Value] = [:]
        for key in container.allKeys {
            if let value: Value = container.lenient(key) {
                entries[key.stringValue] = value
            }
        }
        self.entries = entries
    }
}

/// How many elements an array holds, without decoding them.
package struct CodexCount: Decodable {
    package var count: Int

    package init(from decoder: any Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var count = 0
        while !container.isAtEnd, (try? container.decode(CodexSkipped.self)) != nil {
            count += 1
        }
        self.count = count
    }
}

// MARK: - Raw payloads

/// A rollout line: `{timestamp, ordinal?, type, payload}`.
package struct CodexEnvelope<Payload: Decodable>: Decodable {
    package var ordinal: UInt64?
    package var type: String?
    package var payload: Payload?

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodexKey.self)
        ordinal = container.lenient("ordinal")
        type = container.lenient("type")
        payload = container.lenient("payload")
    }
}

/// `session_meta.payload.history_base`: where a reverted rollout's
/// inherited history ends in its base file.
package struct CodexHistoryBase: Equatable, Sendable, Decodable {
    /// The base file's rollout id (`history_base.thread_id`, named before
    /// reverts existed).
    package var baseRolloutID: String
    package var endOrdinalExclusive: UInt64
    package var endByteOffset: UInt64

    package init(baseRolloutID: String, endOrdinalExclusive: UInt64, endByteOffset: UInt64) {
        self.baseRolloutID = baseRolloutID
        self.endOrdinalExclusive = endOrdinalExclusive
        self.endByteOffset = endByteOffset
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodexKey.self)
        guard let id: String = container.lenient("thread_id"),
            let end: UInt64 = container.lenient("end_ordinal_exclusive"),
            let offset: UInt64 = container.lenient("end_byte_offset")
        else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "incomplete history_base"))
        }
        self.init(baseRolloutID: id, endOrdinalExclusive: end, endByteOffset: offset)
    }
}

/// The parts of `session_meta.payload` the adapter uses.
package struct CodexSessionMeta: Equatable, Sendable, Decodable {
    package var id: String?
    package var cwd: String?
    package var cliVersion: String?
    /// Nil when the key is absent: rollouts from before paginated history.
    package var historyMode: CodexHistoryMode?
    /// True when `history_mode` is present but not a string.
    package var hasMalformedHistoryMode: Bool
    package var historyBase: CodexHistoryBase?
    /// True when `history_base` is present but unreadable, so the inherited
    /// history cannot be found.
    package var hasMalformedHistoryBase: Bool
    package var subagentHistoryStartOrdinal: UInt64?

    package init(
        id: String? = nil, cwd: String? = nil, cliVersion: String? = nil,
        historyMode: CodexHistoryMode? = nil, historyBase: CodexHistoryBase? = nil,
        subagentHistoryStartOrdinal: UInt64? = nil
    ) {
        self.id = id
        self.cwd = cwd
        self.cliVersion = cliVersion
        self.historyMode = historyMode
        hasMalformedHistoryMode = false
        self.historyBase = historyBase
        hasMalformedHistoryBase = false
        self.subagentHistoryStartOrdinal = subagentHistoryStartOrdinal
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodexKey.self)
        id = container.lenient("id")
        cwd = container.lenient("cwd")
        cliVersion = container.lenient("cli_version")
        historyMode = container.lenient("history_mode")
        hasMalformedHistoryMode = container.contains("history_mode") && historyMode == nil
        historyBase = container.lenient("history_base")
        let baseIsNull = (try? container.decodeNil(forKey: "history_base")) ?? false
        hasMalformedHistoryBase = container.contains("history_base") && historyBase == nil && !baseIsNull
        subagentHistoryStartOrdinal = container.lenient("subagent_history_start_ordinal")
    }
}

/// Line 1 of a rollout, read loosely enough to tell an envelope from the
/// pre-envelope format (≤0.30), whose first line is `{id, instructions}`.
/// The reducer and the transcript locator both read it, so they agree on
/// which files are pre-envelope.
package struct CodexFirstLine: Decodable {
    package var type: String?
    package var payload: CodexSessionMeta?
    package var isPreEnvelope: Bool
    /// A pre-envelope line's session id, when it is a string.
    package var preEnvelopeID: String?

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodexKey.self)
        type = container.lenient("type")
        payload = container.lenient("payload")
        isPreEnvelope = type == nil && container.contains("id") && container.contains("instructions")
        preEnvelopeID = isPreEnvelope ? container.lenient("id") : nil
    }

    /// The thread the line names: the `session_meta` payload's id, or a
    /// pre-envelope line's top-level one.
    package var threadID: String? {
        isPreEnvelope ? preEnvelopeID : type == "session_meta" ? payload?.id : nil
    }
}

/// A content part of any kind: a user input, an assistant text part, a
/// response message part, an MCP content block or a tool output item. Each
/// has `type` and, for text, `text`; nothing else is decoded, so an image's
/// data never is.
package struct CodexRawPart: Decodable {
    package var type: String?
    package var text: String?
    package var path: String?
    package var name: String?

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodexKey.self)
        type = container.lenient("type")
        text = container.lenient("text")
        path = container.lenient("path")
        name = container.lenient("name")
    }
}

/// A tool output body: a string, or content items whose non-empty
/// `input_text` parts join with newlines.
package struct CodexRawOutputBody: Decodable {
    package var text: String
    package var imageCount: Int

    package init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let text = try? container.decode(String.self) {
            self.text = text
            imageCount = 0
            return
        }
        let parts = try container.decode(CodexLossyArray<CodexRawPart>.self).elements
        text = parts.compactMap { part in
            part.type == "input_text" ? part.text.flatMap { $0.isEmpty ? nil : $0 } : nil
        }.joined(separator: "\n")
        imageCount = parts.filter { $0.type == "input_image" }.count
    }
}

package struct CodexRawAsyncQuestion: Decodable {
    package var title: String?
    package var options: [String]?

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodexKey.self)
        title = container.lenient("title")
        options = container.lenient("options", as: CodexLossyArray<String>.self)?.elements
    }
}

package struct CodexRawParsedCommand: Decodable {
    package var type: String?
    package var cmd: String?
    package var name: String?
    package var path: String?
    package var query: String?

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodexKey.self)
        type = container.lenient("type")
        cmd = container.lenient("cmd")
        name = container.lenient("name")
        path = container.lenient("path")
        query = container.lenient("query")
    }
}

/// One file of a patch: `add{content}`, `delete{content}` or
/// `update{unified_diff, move_path?}`.
package struct CodexRawFileChange: Decodable {
    package var type: String?
    package var content: String?
    package var unifiedDiff: String?
    package var movePath: String?

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodexKey.self)
        type = container.lenient("type")
        content = container.lenient("content")
        unifiedDiff = container.lenient("unified_diff")
        movePath = container.lenient("move_path")
    }
}

/// An MCP `CallToolResult`: content blocks and the error flag.
package struct CodexRawMcpResult: Decodable {
    package var content: [CodexRawPart]
    package var isError: Bool?

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodexKey.self)
        content = container.lenient("content", as: CodexLossyArray<CodexRawPart>.self)?.elements ?? []
        isError = container.lenient("isError") ?? container.lenient("is_error")
    }
}

/// A legacy `mcp_tool_call_end` result: Rust's `Result` as `{"Ok": …}` or
/// `{"Err": "…"}`.
package struct CodexRawMcpEndResult: Decodable {
    package var ok: CodexRawMcpResult?
    package var error: String?

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodexKey.self)
        ok = container.lenient("Ok")
        error = container.lenient("Err")
    }
}

package struct CodexRawWebAction: Decodable {
    package var type: String?
    package var query: String?
    package var queries: [String]?
    package var url: String?
    package var pattern: String?

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodexKey.self)
        type = container.lenient("type")
        query = container.lenient("query")
        queries = container.lenient("queries", as: CodexLossyArray<String>.self)?.elements
        url = container.lenient("url")
        pattern = container.lenient("pattern")
    }
}

package struct CodexRawHookFragment: Decodable {
    package var text: String?

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodexKey.self)
        text = container.lenient("text")
    }
}

/// One `{secs, nanos}` duration.
package struct CodexRawDuration: Decodable {
    package var milliseconds: Int?

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodexKey.self)
        guard let seconds: Int = container.lenient("secs") else {
            milliseconds = nil
            return
        }
        let nanos: Int = container.lenient("nanos") ?? 0
        milliseconds = seconds * 1_000 + nanos / 1_000_000
    }
}

/// A `TurnItem`, flattened: every item type's fields, all optional.
package struct CodexRawItem: Decodable {
    package var type: CodexItemType?
    package var id: String?
    package var kind: String?
    // UserMessage, AgentMessage.
    package var content: [CodexRawPart]?
    package var phase: CodexMessagePhase?
    package var delivery: String?
    package var questions: [CodexRawAsyncQuestion]?
    // Reasoning, Plan, HookPrompt.
    package var summaryText: [String]?
    package var text: String?
    package var fragments: [CodexRawHookFragment]?
    // CommandExecution.
    package var command: [String]?
    /// Follows `command`, so its presence shows a truncated prefix kept the
    /// whole argv.
    package var cwd: String?
    package var parsedCommands: [CodexRawParsedCommand]?
    package var source: String?
    package var status: CodexItemStatus?
    package var aggregatedOutput: String?
    package var exitCode: Int?
    // FileChange.
    package var changes: [String: CodexRawFileChange]?
    package var stdout: String?
    package var stderr: String?
    // McpToolCall, DynamicToolCall, CollabAgentToolCall.
    package var server: String?
    package var tool: String?
    package var namespace: String?
    package var result: CodexRawMcpResult?
    package var errorMessage: String?
    package var contentItems: [CodexRawPart]?
    package var success: Bool?
    package var prompt: String?
    // WebSearch, web.search.
    package var query: String?
    package var action: CodexRawWebAction?
    // ImageView, ImageGeneration, image_gen.generation, clock.sleep.
    package var path: String?
    package var revisedPrompt: String?
    package var savedPath: String?
    package var durationMilliseconds: Int?
    // SubAgentActivity.
    package var agentPath: String?
    // Review mode.
    package var userFacingHint: String?
    package var reviewExplanation: String?
    // FunctionCallOutput.
    package var name: String?
    package var output: CodexRawOutputBody?

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodexKey.self)
        type = container.lenient("type")
        id = container.lenient("id")
        kind = container.lenient("kind")
        content = container.lenient("content", as: CodexLossyArray<CodexRawPart>.self)?.elements
        phase = container.lenient("phase")
        delivery = container.lenient("delivery")
        questions = container.lenient("questions", as: CodexLossyArray<CodexRawAsyncQuestion>.self)?.elements
        summaryText = container.lenient("summary_text", as: CodexLossyArray<String>.self)?.elements
        text = container.lenient("text")
        fragments = container.lenient("fragments", as: CodexLossyArray<CodexRawHookFragment>.self)?.elements
        command = container.lenient("command", as: CodexLossyArray<String>.self)?.elements
        cwd = container.lenient("cwd")
        parsedCommands = container.lenient("parsed_cmd", as: CodexLossyArray<CodexRawParsedCommand>.self)?.elements
        source = container.lenient("source")
        status = container.lenient("status")
        aggregatedOutput = container.lenient("aggregated_output")
        exitCode = container.lenient("exit_code")
        changes = container.lenient("changes", as: CodexLossyDictionary<CodexRawFileChange>.self)?.entries
        stdout = container.lenient("stdout")
        stderr = container.lenient("stderr")
        server = container.lenient("server")
        tool = container.lenient("tool")
        namespace = container.lenient("namespace")
        result = container.lenient("result")
        // McpToolCall's error is `{message}`; DynamicToolCall's is a string.
        errorMessage =
            container.lenient("error", as: CodexRawError.self)?.message ?? container.lenient("error")
        contentItems = container.lenient("content_items", as: CodexLossyArray<CodexRawPart>.self)?.elements
        success = container.lenient("success")
        prompt = container.lenient("prompt")
        query = container.lenient("query")
        action = container.lenient("action")
        path = container.lenient("path")
        revisedPrompt = container.lenient("revised_prompt") ?? container.lenient("revisedPrompt")
        savedPath = container.lenient("saved_path") ?? container.lenient("savedPath")
        durationMilliseconds = container.lenient("durationMs")
            ?? container.lenient("duration", as: CodexRawDuration.self)?.milliseconds
        agentPath = container.lenient("agent_path")
        userFacingHint = container.lenient("user_facing_hint") ?? container.lenient("review")
        reviewExplanation = container.lenient("review_output", as: CodexRawReviewOutput.self)?.explanation
        name = container.lenient("name")
        output = container.lenient("output")
    }
}

package struct CodexRawError: Decodable {
    package var message: String?

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodexKey.self)
        message = container.lenient("message")
    }
}

package struct CodexRawReviewOutput: Decodable {
    package var explanation: String?

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodexKey.self)
        explanation = container.lenient("overall_explanation")
    }
}

/// An `event_msg` payload, flattened over the event types the adapter reads.
package struct CodexRawEvent: Decodable {
    package var type: String?
    package var turnID: String?
    /// A turn event's root turn: another turn's id when the turn runs work
    /// forwarded into it, such as a review's reviewer turn.
    package var rootTurnID: String?
    package var reason: CodexAbortReason?
    package var errorMessage: String?
    package var item: CodexRawItem?
    package var startedAtMilliseconds: Int64?
    package var completedAtMilliseconds: Int64?
    /// A turn event's times, in seconds since 1970.
    package var turnStartedAt: Double?
    package var turnCompletedAt: Double?
    // Legacy messages.
    package var message: String?
    package var kind: String?
    package var imageCount: Int
    package var localImages: [String]
    package var audioCount: Int
    package var phase: CodexMessagePhase?
    package var delivery: String?
    package var questions: [CodexRawAsyncQuestion]?
    package var text: String?
    package var numTurns: Int?
    // Legacy tool ends.
    package var callID: String?
    package var stdout: String?
    package var stderr: String?
    package var success: Bool?
    package var status: CodexItemStatus?
    package var changes: [String: CodexRawFileChange]?
    package var server: String?
    package var tool: String?
    package var mcpResult: CodexRawMcpEndResult?
    package var query: String?
    package var action: CodexRawWebAction?
    package var revisedPrompt: String?
    package var savedPath: String?
    package var eventID: String?
    package var agentPath: String?
    package var itemID: String?
    package var userFacingHint: String?
    package var reviewExplanation: String?
    package var threadSettings: CodexRawThreadSettings?

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodexKey.self)
        type = container.lenient("type")
        turnID = container.lenient("turn_id")
        rootTurnID = container.lenient("root_turn_id")
        reason = container.lenient("reason")
        errorMessage = container.lenient("error", as: CodexRawError.self)?.message
        item = container.lenient("item")
        startedAtMilliseconds = container.lenient("started_at_ms")
        completedAtMilliseconds = container.lenient("completed_at_ms")
        turnStartedAt = container.lenient("started_at")
        turnCompletedAt = container.lenient("completed_at")
        message = container.lenient("message")
        kind = container.lenient("kind")
        imageCount =
            (container.lenient("images", as: CodexCount.self)?.count ?? 0)
            + (container.lenient("file_ids", as: CodexCount.self)?.count ?? 0)
        localImages = container.lenient("local_images", as: CodexLossyArray<String>.self)?.elements ?? []
        audioCount =
            (container.lenient("audio", as: CodexCount.self)?.count ?? 0)
            + (container.lenient("local_audio", as: CodexCount.self)?.count ?? 0)
        phase = container.lenient("phase")
        delivery = container.lenient("delivery")
        questions = container.lenient("questions", as: CodexLossyArray<CodexRawAsyncQuestion>.self)?.elements
        text = container.lenient("text")
        numTurns = container.lenient("num_turns")
        callID = container.lenient("call_id")
        stdout = container.lenient("stdout")
        stderr = container.lenient("stderr")
        success = container.lenient("success")
        status = container.lenient("status")
        changes = container.lenient("changes", as: CodexLossyDictionary<CodexRawFileChange>.self)?.entries
        let invocation = container.lenient("invocation", as: CodexRawInvocation.self)
        server = invocation?.server
        tool = invocation?.tool
        mcpResult = container.lenient("result")
        query = container.lenient("query")
        action = container.lenient("action")
        revisedPrompt = container.lenient("revised_prompt")
        savedPath = container.lenient("saved_path")
        eventID = container.lenient("event_id")
        agentPath = container.lenient("agent_path")
        itemID = container.lenient("item_id")
        userFacingHint = container.lenient("user_facing_hint")
        reviewExplanation = container.lenient("review_output", as: CodexRawReviewOutput.self)?.explanation
        threadSettings = container.lenient("thread_settings")
    }
}

package struct CodexRawTurnContext: Decodable {
    package var turnID: String?
    package var model: String?
    package var effort: String?

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodexKey.self)
        turnID = container.lenient("turn_id")
        model = container.lenient("model")
        effort = container.lenient("effort") ?? container.lenient("reasoning_effort")
    }
}

package struct CodexRawThreadSettings: Decodable {
    package var model: String?
    package var effort: String?

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodexKey.self)
        model = container.lenient("model")
        effort = container.lenient("reasoning_effort") ?? container.lenient("effort")
    }
}

package struct CodexRawInvocation: Decodable {
    package var server: String?
    package var tool: String?

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodexKey.self)
        server = container.lenient("server")
        tool = container.lenient("tool")
    }
}

/// A `response_item` payload, flattened over the types the adapter reads.
package struct CodexRawResponse: Decodable {
    package var type: String?
    package var id: String?
    package var role: String?
    package var name: String?
    package var namespace: String?
    package var arguments: String?
    package var input: String?
    package var callID: String?
    package var output: CodexRawOutputBody?
    package var command: [String]?
    package var content: [CodexRawPart]?
    package var turnID: String?

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodexKey.self)
        type = container.lenient("type")
        id = container.lenient("id")
        role = container.lenient("role")
        name = container.lenient("name")
        namespace = container.lenient("namespace")
        arguments = container.lenient("arguments")
        input = container.lenient("input")
        callID = container.lenient("call_id")
        output = container.lenient("output")
        command = container.lenient("action", as: CodexRawShellAction.self)?.command
        content = container.lenient("content", as: CodexLossyArray<CodexRawPart>.self)?.elements
        turnID = container.lenient("internal_chat_message_metadata_passthrough", as: CodexRawPassthrough.self)?
            .turnID
    }
}

package struct CodexRawShellAction: Decodable {
    package var command: [String]?

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodexKey.self)
        command = container.lenient("command", as: CodexLossyArray<String>.self)?.elements
    }
}

package struct CodexRawPassthrough: Decodable {
    package var turnID: String?

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodexKey.self)
        turnID = container.lenient("turn_id")
    }
}

/// `retained_context` payloads; only `verified_answer` is read.
package struct CodexRawRetained: Decodable {
    package var type: String?
    package var turnID: String?
    package var callID: String?
    package var questions: [CodexRawVerifiedQuestion]?

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodexKey.self)
        type = container.lenient("type")
        turnID = container.lenient("turn_id")
        callID = container.lenient("call_id")
        questions = container.lenient("questions", as: CodexLossyArray<CodexRawVerifiedQuestion>.self)?.elements
    }
}

package struct CodexRawVerifiedQuestion: Decodable {
    package var question: String?
    package var answer: String?

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodexKey.self)
        question = container.lenient("question")
        answer = container.lenient("answer")
    }
}

/// `request_user_input` arguments: `{questions: [{id, header, question, options: [{label}]}]}`.
package struct CodexRawQuestionArguments: Decodable {
    package var questions: [CodexRawSyncQuestion]

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodexKey.self)
        questions = container.lenient("questions", as: CodexLossyArray<CodexRawSyncQuestion>.self)?.elements ?? []
    }
}

package struct CodexRawSyncQuestion: Decodable {
    package var id: String?
    package var header: String?
    package var question: String?
    package var options: [ChatQuestion.Option]

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodexKey.self)
        id = container.lenient("id")
        header = container.lenient("header")
        question = container.lenient("question")
        let options = container.lenient("options", as: CodexLossyArray<CodexRawOption>.self)?.elements ?? []
        self.options = options.compactMap { option in
            option.label.map { ChatQuestion.Option(label: $0, detail: option.description) }
        }
    }
}

/// A question option: `{label, description}` or a bare string.
package struct CodexRawOption: Decodable {
    package var label: String?
    package var description: String?

    package init(from decoder: any Decoder) throws {
        if let label = try? decoder.singleValueContainer().decode(String.self) {
            self.label = label
            return
        }
        let container = try decoder.container(keyedBy: CodexKey.self)
        label = container.lenient("label")
        description = container.lenient("description")
    }
}

/// `request_user_input` output: `{"answers": {"<id>": {"answers": [...]}}}`.
package struct CodexRawAnswerOutput: Decodable {
    package var answers: [String: CodexRawAnswerList]

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodexKey.self)
        guard let answers = container.lenient("answers", as: CodexLossyDictionary<CodexRawAnswerList>.self)
        else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "no answers"))
        }
        self.answers = answers.entries
    }
}

package struct CodexRawAnswerList: Decodable {
    package var answers: [String]

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodexKey.self)
        answers = container.lenient("answers", as: CodexLossyArray<String>.self)?.elements ?? []
    }
}

// MARK: - Records

/// A user prompt as Codex recorded it, before display rules apply.
package struct CodexUserContent: Equatable, Sendable {
    /// The text parts joined without a separator, as Codex joins them.
    package var text: String
    package var imageCount: Int
    /// `local_image` paths, for matching an image-only send and showing
    /// the images.
    package var localImagePaths: [String]
    /// Chips for parts that are neither text, images, skills nor mentions.
    package var attachmentLabels: [String]
    /// Names of `skill` parts: the skills the TUI recognized.
    package var skillNames: [String]

    package init(
        text: String, imageCount: Int = 0, localImagePaths: [String] = [],
        attachmentLabels: [String] = [], skillNames: [String] = []
    ) {
        self.text = text
        self.imageCount = imageCount
        self.localImagePaths = localImagePaths
        self.attachmentLabels = attachmentLabels
        self.skillNames = skillNames
    }
}

/// A question Codex asked outside a tool call (`delivery: async`).
package struct CodexAsyncQuestion: Equatable, Sendable {
    package var title: String
    package var options: [String]

    package init(title: String, options: [String]) {
        self.title = title
        self.options = options
    }
}

/// Assistant output: text, or a set of asynchronous questions.
package struct CodexAgentContent: Equatable, Sendable {
    package var text: String
    package var phase: CodexMessagePhase?
    /// Questions asked with `delivery: async`; empty for ordinary text.
    package var questions: [CodexAsyncQuestion]

    package init(text: String, phase: CodexMessagePhase? = nil, questions: [CodexAsyncQuestion] = []) {
        self.text = text
        self.phase = phase
        self.questions = questions
    }
}

/// A question of a synchronous `request_user_input` call.
package struct CodexSyncQuestion: Equatable, Sendable {
    package var id: String?
    package var header: String?
    package var text: String
    package var options: [ChatQuestion.Option]

    package init(id: String? = nil, header: String? = nil, text: String, options: [ChatQuestion.Option]) {
        self.id = id
        self.header = header
        self.text = text
        self.options = options
    }
}

/// A tool row as the record that placed it describes it. `status` is nil
/// while Codex has recorded no outcome; the projection decides what an open
/// call shows from the turn and herdr's activity.
package struct CodexToolSnapshot: Equatable, Sendable {
    package var subagentActivity: ChatSubagentActivity?
    package var imagePath: String?
    package var kind: ChatToolActivity.Kind
    package var name: String
    package var title: String
    package var subtitle: String?
    package var status: ChatToolActivity.Status?
    package var note: String?
    package var diff: ChatDiffStats?
    package var exitCode: Int?
    package var callID: String?
    package var preview: ChatToolPreview?
    package var output: ChatOutputReference?

    package init(
        kind: ChatToolActivity.Kind, name: String, title: String, subtitle: String? = nil,
        status: ChatToolActivity.Status?, note: String? = nil, diff: ChatDiffStats? = nil,
        exitCode: Int? = nil, callID: String? = nil, preview: ChatToolPreview? = nil,
        output: ChatOutputReference? = nil, subagentActivity: ChatSubagentActivity? = nil, imagePath: String? = nil
    ) {
        self.subagentActivity = subagentActivity
        self.imagePath = imagePath
        self.kind = kind
        self.name = name
        self.title = title
        self.subtitle = subtitle
        self.status = status
        self.note = note
        self.diff = diff
        self.exitCode = exitCode
        self.callID = callID
        self.preview = preview
        self.output = output
    }
}

/// One turn item, reduced to what Chat renders.
package struct CodexItem: Equatable, Sendable {
    package var id: String
    package var content: Content

    package enum Content: Equatable, Sendable {
        case user(CodexUserContent)
        case agent(CodexAgentContent)
        case reasoning(String, durationMilliseconds: Int?)
        case plan(String)
        case compaction
        case hook(String)
        case review(title: String, detail: String?)
        case tool(CodexToolSnapshot)
    }

    package init(id: String, content: Content) {
        self.id = id
        self.content = content
    }
}

/// A synchronous `request_user_input` call.
package struct CodexQuestionCall: Equatable, Sendable {
    package var callID: String
    package var turnID: String?
    package var questions: [CodexSyncQuestion]

    package init(callID: String, turnID: String? = nil, questions: [CodexSyncQuestion]) {
        self.callID = callID
        self.turnID = turnID
        self.questions = questions
    }
}

/// `retained_context` `verified_answer`: the answers Codex accepted for a
/// question call. A question carries its selected option on later lines.
package struct CodexVerifiedAnswer: Equatable, Sendable {
    package struct Answer: Equatable, Sendable {
        package var question: String
        package var answer: String

        package init(question: String, answer: String) {
            self.question = question
            self.answer = answer
        }
    }

    package var turnID: String?
    package var callID: String
    package var answers: [Answer]

    package init(turnID: String? = nil, callID: String, answers: [Answer]) {
        self.turnID = turnID
        self.callID = callID
        self.answers = answers
    }
}

/// A `function_call_output` or `custom_tool_call_output`.
package struct CodexCallOutput: Equatable, Sendable {
    package var callID: String
    /// A question call's answers by question id, newline-joined; nil when
    /// the output is not an answer object.
    package var answers: [String: String]?
    /// Codex closed the question without answers.
    package var isCancelled: Bool
    /// The user stopped the call: a code-mode `exec` output that starts
    /// "aborted by user".
    package var isAbortedByUser: Bool
    package var exitCode: Int?
    package var preview: ChatToolPreview?
    package var output: ChatOutputReference

    package init(
        callID: String, answers: [String: String]? = nil, isCancelled: Bool = false, isAbortedByUser: Bool = false,
        exitCode: Int? = nil, preview: ChatToolPreview? = nil, output: ChatOutputReference
    ) {
        self.callID = callID
        self.answers = answers
        self.isCancelled = isCancelled
        self.isAbortedByUser = isAbortedByUser
        self.exitCode = exitCode
        self.preview = preview
        self.output = output
    }
}

/// A code-mode `exec` call whose script runs `tools.apply_patch`: the row
/// Chat shows for the patch when the user aborts the call, which Codex
/// 0.163.0 then records no `FileChange` item for.
package struct CodexCodeModePatch: Equatable, Sendable {
    package var callID: String
    package var turnID: String?
    package var snapshot: CodexToolSnapshot

    package init(callID: String, turnID: String? = nil, snapshot: CodexToolSnapshot) {
        self.callID = callID
        self.turnID = turnID
        self.snapshot = snapshot
    }
}

/// A legacy rollout's tool call response item, paired with its output by
/// `call_id` wherever that appears.
package struct CodexToolCall: Equatable, Sendable {
    package enum Role: Equatable, Sendable {
        case tool(CodexToolSnapshot)
        case question([CodexSyncQuestion])
        /// `request_user_input_async`: no row; it names the questions that
        /// the next assistant message asks.
        case asyncQuestions
    }

    package var callID: String
    package var role: Role

    package init(callID: String, role: Role) {
        self.callID = callID
        self.role = role
    }
}

/// Where a legacy event places its item (`ThreadHistoryBuilder`).
package enum CodexLegacyPlacement: Equatable, Sendable {
    /// `item_completed`: only the named turn; dropped when it is unknown.
    case turn(String)
    /// Ends that carry an optional turn id: that turn, else the current one.
    case turnOrCurrent(String?)
    /// Web search, image generation and subagent events: the current turn.
    case current
    /// Review-mode events open their turn when it is unknown.
    case review(String?)
}

/// When a turn event says its turn started and ended, on the Host's clock.
package struct CodexTurnTimes: Equatable, Sendable {
    package var startedAt: Date?
    package var completedAt: Date?

    package init(startedAt: Date? = nil, completedAt: Date? = nil) {
        self.startedAt = startedAt
        self.completedAt = completedAt
    }
}

/// What one line contributes to the transcript.
package enum CodexRecord: Equatable, Sendable {
    /// `rootTurnID` is set when it names another turn.
    case turnStarted(turnID: String, rootTurnID: String? = nil, times: CodexTurnTimes)
    case turnCompleted(turnID: String, error: String?, times: CodexTurnTimes)
    case turnAborted(turnID: String?, reason: CodexAbortReason, error: String?, times: CodexTurnTimes)
    case item(turnID: String, CodexItem)
    case questionCall(CodexQuestionCall)
    /// A model request for elevated execution. Its response status describes the request, not its execution.
    case execApproval(turnID: String, callID: String, command: String)
    case verifiedAnswer(CodexVerifiedAnswer)
    case callOutput(CodexCallOutput)
    case codeModePatch(CodexCodeModePatch)
    case sessionSettings(turnID: String?, model: String?, effort: String?)
    // Legacy rollouts.
    case userMessage(CodexUserContent)
    case agentMessage(CodexAgentContent)
    case reasoning(String)
    case contextCompacted
    case compacted
    case rolledBack(turns: Int)
    case toolCall(CodexToolCall)
    case legacyItem(CodexItem, CodexLegacyPlacement)
}
