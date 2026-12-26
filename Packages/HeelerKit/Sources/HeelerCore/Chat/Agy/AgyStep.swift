import Foundation
import HeelerExtensionCore

/// One line of an Antigravity CLI `transcript_full.jsonl`: one step of the
/// conversation, which agy writes once the step is done and never rewrites.
///
/// Every line has `step_index`, `source`, `type`, `status` and `created_at`,
/// in that order, so a line cut short still says what it was. The full file
/// records tool arguments as JSON values; the compact `transcript.jsonl`
/// beside it encodes them as strings and cuts long fields.
package struct AgyStep: Equatable, Sendable {
    package enum Kind: Equatable, Sendable {
        /// `USER_INPUT`: a prompt, wrapped in `<USER_REQUEST>`.
        case userInput
        /// `PLANNER_RESPONSE`: the model's thinking, text and tool calls.
        case plannerResponse
        /// `GENERIC`: one tool call's result.
        case toolResult
        /// `SYSTEM_MESSAGE`: a background task's end, a restart notice, a
        /// message from another agent or a reminder.
        case systemMessage
        /// `CHECKPOINT`: a compaction's summary.
        case checkpoint
        /// `ERROR_MESSAGE`: an error the agent carries on after.
        case errorMessage
        /// `EPHEMERAL_MESSAGE`, which issue #644 names and 1.5.3 never
        /// wrote: nothing to show.
        case ephemeral
        case unknown(String)
    }

    package enum Status: Equatable, Sendable {
        case done
        /// A tool result sent to the background; its end comes in a later
        /// system message.
        case running
        case error
        case other(String)
    }

    /// One `tool_calls` element. agy records no call id: results follow
    /// their planner response in call order.
    package struct Call: Equatable, Sendable {
        package let name: String
        package let args: JSONValue?

        package init(name: String, args: JSONValue?) {
            self.name = name
            self.args = args
        }
    }

    package struct Media: Equatable, Sendable {
        package let mimeType: String?
        package let uri: String?

        package init(mimeType: String?, uri: String?) {
            self.mimeType = mimeType
            self.uri = uri
        }
    }

    package struct SystemMessage: Equatable, Sendable {
        package let timestamp: Date?
        package let sender: String?
        package let text: String

        package init(timestamp: Date?, sender: String?, text: String) {
            self.timestamp = timestamp
            self.sender = sender
            self.text = text
        }
    }

    package let offset: UInt64
    package let length: Int
    package let isTruncated: Bool
    package let shortenedKeys: Set<String>?
    package var isShortened: Bool { shortenedKeys != nil }
    package var isContentShortened: Bool {
        guard let shortenedKeys else { return false }
        return shortenedKeys.contains("content") || shortenedKeys.contains(HostTranscriptSkim.unknownKey)
    }
    package var isThinkingShortened: Bool {
        guard let shortenedKeys else { return false }
        return shortenedKeys.contains("thinking") || shortenedKeys.contains(HostTranscriptSkim.unknownKey)
    }
    package let stepIndex: Int?
    package let kind: Kind
    package let status: Status
    /// The step's start, UTC to the second.
    package let createdAt: Date?
    /// The model slug recorded on a `PLANNER_RESPONSE` step (agy 1.5.9+).
    package let model: String?
    package let content: String?
    package let thinking: String?
    package let calls: [Call]
    package let error: String?
    package let media: [Media]

    package var trimmedError: String? {
        guard let error else { return nil }
        let trimmed = error.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    package var isPlannerError: Bool {
        kind == .plannerResponse && (status == .error || trimmedError != nil)
    }

    package var rewindsEarlierSteps: Bool {
        switch kind {
        case .userInput, .plannerResponse, .systemMessage, .checkpoint, .errorMessage:
            true
        case .toolResult, .ephemeral, .unknown:
            false
        }
    }

    package static func resolveRewinds(_ steps: [AgyStep]) -> [AgyStep] {
        var active: [AgyStep] = []
        active.reserveCapacity(steps.count)
        var maxStepIndex: Int?
        for step in steps {
            guard let index = step.stepIndex else {
                active.append(step)
                continue
            }
            if step.rewindsEarlierSteps, let currentMax = maxStepIndex, index <= currentMax {
                if let cut = active.firstIndex(where: { ($0.stepIndex ?? Int.min) >= index }) {
                    active.removeSubrange(cut...)
                }
                maxStepIndex = active.compactMap(\.stepIndex).max()
            }
            active.append(step)
            maxStepIndex = max(maxStepIndex ?? index, index)
        }
        return active
    }

    package static func decode(_ line: ChatLine) -> AgyStep? {
        decode(line, using: JSONDecoder())
    }

    package static func decode(_ line: ChatLine, using decoder: JSONDecoder) -> AgyStep? {
        let data = line.isTruncated ? CodexJSONPrefix.repaired(line.data) : line.data
        guard let data, let value = try? decoder.decode(JSONValue.self, from: data),
            let type = value["type"]?.stringValue
        else { return nil }
        var calls: [Call] = []
        if case .array(let items)? = value["tool_calls"] {
            for item in items {
                guard let name = item["name"]?.stringValue else { continue }
                calls.append(Call(name: name, args: item["args"]))
            }
        }
        var media: [Media] = []
        if case .array(let items)? = value["media"] {
            for item in items {
                media.append(Media(mimeType: item["mime_type"]?.stringValue, uri: item["uri"]?.stringValue))
            }
        }
        return AgyStep(
            offset: line.offset, length: line.length, isTruncated: line.isTruncated,
            stepIndex: integer(value["step_index"]), kind: kind(type), status: status(value["status"]?.stringValue),
            createdAt: value["created_at"]?.stringValue.flatMap(date), model: value["model"]?.stringValue,
            content: value["content"]?.stringValue, thinking: value["thinking"]?.stringValue, calls: calls,
            error: value["error"]?.stringValue, media: media, shortenedKeys: line.shortenedKeys)
    }

    private static func kind(_ type: String) -> Kind {
        switch type {
        case "USER_INPUT": .userInput
        case "PLANNER_RESPONSE": .plannerResponse
        case "GENERIC": .toolResult
        case "SYSTEM_MESSAGE": .systemMessage
        case "CHECKPOINT": .checkpoint
        case "ERROR_MESSAGE": .errorMessage
        case "EPHEMERAL_MESSAGE": .ephemeral
        default: .unknown(type)
        }
    }

    private static func status(_ text: String?) -> Status {
        switch text {
        case "DONE": .done
        case "RUNNING": .running
        case "ERROR", "INVALID": .error
        default: .other(text ?? "")
        }
    }

    private static func integer(_ value: JSONValue?) -> Int? {
        guard case .number(let number)? = value else { return nil }
        return Int(exactly: number)
    }

    /// `2026-11-07T15:52:19Z`, UTC to the second.
    package static func date(_ text: String) -> Date? {
        try? Date(text, strategy: .iso8601)
    }

    // MARK: Content

    /// The prompt in a `USER_INPUT`: the text between `<USER_REQUEST>` and
    /// its closing tag, which agy writes on lines of their own.
    /// `isComplete` is false when the closing tag is missing, as on a cut
    /// line.
    package var request: (text: String, isComplete: Bool)? {
        guard let content else { return nil }
        guard let open = content.range(of: "<USER_REQUEST>") else {
            let text = content.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : (text, !isTruncated && !isContentShortened)
        }
        let body = content[open.upperBound...]
        guard let close = body.range(of: "</USER_REQUEST>") else {
            return (body.trimmingCharacters(in: .whitespacesAndNewlines), false)
        }
        return (body[..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines), true)
    }

    /// The model and effort a `USER_INPUT`'s `<USER_SETTINGS_CHANGE>` block
    /// recorded after `</USER_REQUEST>`. Read only outside `<USER_REQUEST>` so
    /// pasted prompt text cannot impersonate a setting change.
    package var modelSelection: (model: String, effort: String?)? {
        guard kind == .userInput, let content,
            let afterRequest = content.range(of: "</USER_REQUEST>")?.upperBound
        else { return nil }
        let prefix = "The user changed setting `Model Selection` from "
        var search = content[afterRequest...]
        var latest: (model: String, effort: String?)?
        while let open = search.range(of: "<USER_SETTINGS_CHANGE>"),
            let close = search[open.upperBound...].range(of: "</USER_SETTINGS_CHANGE>")
        {
            for rawLine in search[open.upperBound..<close.lowerBound].split(separator: "\n") {
                let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                guard line.hasPrefix(prefix) else { continue }
                var rest = String(line.dropFirst(prefix.count))
                if let comment = rest.range(of: ". No need to comment") {
                    rest = String(rest[..<comment.lowerBound])
                } else if rest.hasSuffix(".") {
                    rest.removeLast()
                }
                guard let sep = rest.range(of: " to ") else { continue }
                let rawLabel = rest[sep.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
                guard !rawLabel.isEmpty, rawLabel != "None" else { continue }
                latest = AgyModelCatalog.resolveDisplayLabel(rawLabel, in: AgyModelCatalog.defaultChoices)
            }
            search = search[close.upperBound...]
        }
        return latest
    }

    /// The model and effort a `PLANNER_RESPONSE` step recorded in its `"model"`
    /// slug (such as `"gemini-4-carbon-high"`). Keeps long conversations whose
    /// initial `<USER_SETTINGS_CHANGE>` sits above the 256 KiB tail window
    /// reporting their active model.
    package var plannerModel: (model: String, effort: String?)? {
        guard kind == .plannerResponse, let model else { return nil }
        return AgyModelCatalog.resolveModelSlug(model)
    }

    /// A tool result's text without the `Created At` and `Completed At`
    /// lines agy starts it with (swarm tools in 1.5.9 repeat the pair twice).
    package var resultBody: String {
        var lines = (content ?? "")[...]
        while lines.hasPrefix("Created At: ") || lines.hasPrefix("Completed At: ") {
            if let newline = lines.firstIndex(of: "\n") {
                lines = lines[lines.index(after: newline)...]
            } else {
                lines = ""
            }
        }
        return String(lines)
    }

    /// A `<SYSTEM_MESSAGE>`: after the preamble agy puts before the tag,
    /// which names the tag too, with the `timestamp` and `sender` of a
    /// `[Message] … content=` header split out when present.
    package var systemMessage: SystemMessage? {
        guard let content else { return nil }
        var body = content[...]
        if let open = body.range(of: "<SYSTEM_MESSAGE>\n") {
            body = body[open.upperBound...]
            if let close = body.range(of: "</SYSTEM_MESSAGE>", options: .backwards) {
                body = body[..<close.lowerBound]
            }
        }
        body = body.drop { $0.isNewline }
        guard body.hasPrefix("[Message]"),
            let headerEnd = body.range(of: " content="),
            !body[..<headerEnd.lowerBound].contains("\n")
        else {
            return SystemMessage(timestamp: nil, sender: nil, text: String(body))
        }
        let header = body[..<headerEnd.lowerBound]
        let timestamp = Self.headerValue("timestamp=", in: header).flatMap(Self.date)
        let sender = Self.headerValue("sender=", in: header)
        return SystemMessage(timestamp: timestamp, sender: sender, text: String(body[headerEnd.upperBound...]))
    }

    /// The text of a `<SYSTEM_MESSAGE>` after any `[Message] … content=`
    /// header.
    package var systemMessageText: String? { systemMessage?.text }

    private static func headerValue(_ key: String, in header: Substring) -> String? {
        guard let start = header.range(of: key) else { return nil }
        let token = header[start.upperBound...].prefix { !$0.isWhitespace }
        return token.isEmpty ? nil : String(token)
    }

    package init(
        offset: UInt64, length: Int, isTruncated: Bool, stepIndex: Int?, kind: Kind, status: Status, createdAt: Date?,
        model: String?, content: String?, thinking: String?, calls: [Call], error: String?, media: [Media],
        shortenedKeys: Set<String>? = nil
    ) {
        self.offset = offset
        self.length = length
        self.isTruncated = isTruncated
        self.shortenedKeys = shortenedKeys
        self.stepIndex = stepIndex
        self.kind = kind
        self.status = status
        self.createdAt = createdAt
        self.model = model
        self.content = content
        self.thinking = thinking
        self.calls = calls
        self.error = error
        self.media = media
    }
}
