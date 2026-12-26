import Foundation

/// What the text of a user record is.
///
/// Claude Code stores much of what its terminal shows as system UI as user
/// text wrapped in a tag: commands, shell mode, background task
/// notifications, reminders. Only a tag at the very start of the trimmed text
/// classifies, or a tag right after one of the headers Claude Code puts
/// before a peer message; a prompt that mentions `<command-name>` further in
/// is still a prompt, because it is what the person typed.
package enum ClaudeUserText: Sendable, Equatable {
    /// Words the user wrote, with any `<pasted_content>` wrapper removed.
    case prompt(String)
    /// `/name args`: a skill or prompt command the user typed.
    case command(ChatCommandInvocation)
    /// A skill the model loaded, written without the slash
    /// (`<skill-format>true</skill-format>`).
    case skillLoaded(ChatCommandInvocation)
    /// Output of a local command, as older releases recorded it.
    case localCommandOutput(String)
    /// A shell-mode (`!`) command.
    case bashInput(String)
    /// A shell-mode command's output, unescaped.
    case bashOutput(String)
    case taskNotification(ClaudeTaskNotification)
    /// Messages from outside the conversation: a channel, a teammate, a
    /// review service. One per message the record holds, as the terminal
    /// lists them.
    case external([String])
    /// Model-only context: reminders, caveats, hook text.
    case hidden

    package static let commandTags: Set<String> = ["command-name", "command-message", "command-args", "command-contents"]
    package static let localOutputTags: Set<String> = ["local-command-stdout", "local-command-stderr"]
    package static let bashOutputTags: Set<String> = ["bash-stdout", "bash-stderr", "bash-exit-code"]
    package static let hiddenTags: Set<String> = [
        "local-command-caveat", "system-reminder", "system_reminder", "user-prompt-submit-hook",
        "function_results", "tool_use_error", "sandbox_violations", "persisted-output",
        "total_tokens", "tick", "fork-boilerplate", "forked-skill-launch", "fork-source",
        "message-files-missing", "skill-format",
    ]
    package static let externalTags: Set<String> = [
        "teammate-message", "channel", "cross-session-message", "slack-ping", "slack-tag-message",
        "agent-message", "coordinator-relay", "remote-review", "fetched-web-content",
    ]

    /// The texts an interrupted or cut-short call is recorded with (CLI
    /// `the`, SDK `LI`), plus the expired-approval texts. All of them are
    /// Claude Code's own English, matched against its transcript, so they
    /// stay untranslated.
    package static let markers = [
        "[Request interrupted by user]",
        "[Request interrupted by user for tool use]",
        "[Tool call did not complete:",
        "[Tool call interrupted:",
        "[Tool call result not in this copy:",
        "The user doesn't want to take this action right now.",
        "[Tool call skipped:",
        "[Tool call not completed:",
    ]

    package static func isMarker(_ text: String) -> Bool {
        markers.contains { text.hasPrefix($0) }
    }

    private static func isHarnessEvent(_ text: String, tag: String) -> Bool {
        guard tag == "event", let end = text.firstIndex(of: ">") else { return false }
        return ClaudeText.attribute("kind", in: String(text[..<end])) != nil
    }

    /// The lines Claude Code 2.1.301 puts before a message from a teammate
    /// or another session (the binary's chunk-e666gr8q.js; the first was
    /// captured live). The tagged blocks follow, then advice to the model.
    /// Matched against Claude Code's own English transcript, so they stay
    /// untranslated.
    package static let peerMessageHeaders = [
        "Another Claude session sent a message:",
        "Another Claude session sent a message while you were working:",
        "A peer session sent a message while you were working:",
    ]

    package static func classify(_ text: String) -> ClaudeUserText {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let messages = peerMessages(in: trimmed) {
            return .external(messages)
        }
        guard let tag = ClaudeText.leadingTag(of: trimmed) else {
            return .prompt(unwrappingPastedContent(text))
        }
        if commandTags.contains(tag) {
            let rawName = (ClaudeText.content(ofTag: "command-name", in: trimmed)
                ?? ClaudeText.content(ofTag: "command-message", in: trimmed) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let arguments = (ClaudeText.content(ofTag: "command-args", in: trimmed) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let isSkillFormat =
                ClaudeText.content(ofTag: "skill-format", in: trimmed)?
                .trimmingCharacters(in: .whitespacesAndNewlines) == "true"
            if !rawName.hasPrefix("/"), isSkillFormat {
                return .skillLoaded(ChatCommandInvocation(name: rawName, arguments: arguments))
            }
            let name = rawName.hasPrefix("/") ? String(rawName.dropFirst()) : rawName
            return .command(ChatCommandInvocation(name: name, arguments: arguments))
        }
        if localOutputTags.contains(tag) {
            return .localCommandOutput(
                ClaudeText.joinedContent(ofTags: ["local-command-stdout", "local-command-stderr"], in: trimmed))
        }
        if tag == "bash-input" {
            return .bashInput(ClaudeText.content(ofTag: tag, in: trimmed) ?? "")
        }
        if bashOutputTags.contains(tag) {
            // The CLI escapes `&`, `<` and `>` in shell output so it cannot
            // close the tags (`processBashCommand`, chunk-w4wsehjz.js:361).
            return .bashOutput(
                ClaudeText.unescapingMarkup(
                    ClaudeText.joinedContent(ofTags: ["bash-stdout", "bash-stderr"], in: trimmed)))
        }
        if tag == "task-notification" {
            return .taskNotification(ClaudeTaskNotification(trimmed))
        }
        if hiddenTags.contains(tag) || isHarnessEvent(trimmed, tag: tag) {
            return .hidden
        }
        if tag == "teammate-message", let messages = teammateMessages(ofTag: tag, in: trimmed) {
            return .external(messages)
        }
        if externalTags.contains(tag) {
            return .external([ClaudeText.content(ofTag: tag, in: trimmed) ?? trimmed])
        }
        return .prompt(unwrappingPastedContent(text))
    }

    /// A wrapped peer message's blocks as the terminal lists them. Nil when
    /// the text is not one.
    package static func peerMessages(in text: String) -> [String]? {
        guard let header = peerMessageHeaders.first(where: { text.hasPrefix($0) }) else { return nil }
        let body = text.dropFirst(header.count).trimmingCharacters(in: .whitespacesAndNewlines)
        if let tag = ClaudeText.leadingTag(of: body), externalTags.contains(tag) {
            return teammateMessages(ofTag: tag, in: body)
        }
        guard text.dropFirst(header.count).first?.isNewline == true else { return nil }
        return socketMessage(in: body).map { [$0] }
    }

    private static let peerMessageFooter = "This came from another Claude session"

    private static func socketMessage(in text: String) -> String? {
        var body = text
        if let footer = body.range(of: peerMessageFooter) { body = String(body[..<footer.lowerBound]) }
        body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        var sender: String?
        if ClaudeText.leadingTag(of: body) == "cross-session-message",
            let block = ClaudeText.blocks(ofTag: "cross-session-message", in: body).first
        {
            sender = ClaudeText.attribute("from-name", in: block.openingTag)
            body = block.content.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !body.isEmpty else { return nil }
        let title = sender.map { String(localized: "Message from @\($0)") } ?? String(localized: "Message from another session")
        return title + "\n" + body
    }

    /// Each `<tag>` block in `text` as the terminal lists it: "Message from
    /// @w2" over its text, or "Teammate @w2 finished" over its result for an
    /// idle notification. Nil when no block is complete.
    private static func teammateMessages(ofTag tag: String, in text: String) -> [String]? {
        let blocks = ClaudeText.blocks(ofTag: tag, in: text)
        guard !blocks.isEmpty else { return nil }
        return blocks.map { block in
            let content = block.content.trimmingCharacters(in: .whitespacesAndNewlines)
            let sender = ClaudeText.attribute("teammate_id", in: block.openingTag)
                ?? ClaudeText.attribute("from-name", in: block.openingTag)
            if let idle = idleNotification(content) {
                let name = idle.from ?? sender
                let title =
                    name.map { String(localized: "Teammate @\($0) finished") } ?? String(localized: "Teammate finished")
                return [title, idle.result].compactMap(\.self).joined(separator: "\n")
            }
            let title = sender.map { String(localized: "Message from @\($0)") } ?? String(localized: "Message")
            return content.isEmpty ? title : title + "\n" + content
        }
    }

    /// A teammate's `{"type":"idle_notification","from",…,"result"}` body.
    private static func idleNotification(_ content: String) -> (from: String?, result: String?)? {
        guard let object = ClaudeText.mailboxObject(content), object["type"] as? String == "idle_notification"
        else { return nil }
        let result = (object["result"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (object["from"] as? String, result.flatMap { $0.isEmpty ? nil : $0 })
    }

    /// Replaces each `<pasted_content id="abcd">` block with the paste it
    /// holds, as Claude Code itself does (CLI `qTt` and `Khe`,
    /// chunk-r9sh95qa.js): the id is four lowercase hex digits, and up to two
    /// newlines on either side belong to the wrapper. The CLI wraps pastes
    /// this way behind a flag that is off by default; the paste is what the
    /// user sent. The markers are ASCII, so the work happens on UTF-8 bytes.
    package static func unwrappingPastedContent(_ text: String) -> String {
        guard ClaudeText.holdsBytes(of: pasteOpener, in: text), text.contains(pasteOpener) else { return text }
        let bytes = Array(text.utf8)
        let opener = Array(pasteOpener.utf8)
        let newline = UInt8(ascii: "\n")
        var parts: [ArraySlice<UInt8>] = []
        var textStart = 0
        var searchStart = 0
        var unwrapped = false
        while let open = bytes[searchStart...].firstRange(of: opener) {
            let idEnd = open.upperBound + 4
            guard idEnd + 3 <= bytes.count, bytes[open.upperBound..<idEnd].allSatisfy(isLowercaseHexDigit),
                bytes[idEnd..<idEnd + 3].elementsEqual(#"">\#n"#.utf8)
            else {
                searchStart = open.upperBound
                continue
            }
            let bodyStart = idEnd + 3
            // The closer's own newline may be the opener's, for an empty paste.
            let closer = Array("\n</pasted_content id=\"".utf8) + bytes[open.upperBound..<idEnd] + Array("\">".utf8)
            guard let close = bytes[(bodyStart - 1)...].firstRange(of: closer) else { break }
            var textEnd = open.lowerBound
            var dropped = 0
            while dropped < 2, textEnd > textStart, bytes[textEnd - 1] == newline {
                textEnd -= 1
                dropped += 1
            }
            parts.append(bytes[textStart..<textEnd])
            parts.append(bytes[bodyStart..<max(bodyStart, close.lowerBound)])
            textStart = close.upperBound
            dropped = 0
            while dropped < 2, textStart < bytes.count, bytes[textStart] == newline {
                textStart += 1
                dropped += 1
            }
            searchStart = textStart
            unwrapped = true
        }
        guard unwrapped else { return text }
        parts.append(bytes[textStart...])
        return String(decoding: parts.joined(), as: UTF8.self)
    }

    private static let pasteOpener = #"<pasted_content id=""#

    private static func isLowercaseHexDigit(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains(byte)
    }
}

package extension ChatParsedText<ClaudeUserText> {
    var classified: ClaudeUserText { value(ClaudeUserText.classify) }
}

/// One `<teammate-message>` block a teammate sent the lead, reduced to what
/// Background Work follows: who sent it and whether it says the teammate's
/// turn ended. Claude Code 2.1.331 writes mailbox types as a JSON body
/// (`idle_notification`, `shutdown_approved`, `teammate_terminated`, …)
/// and anything else as text.
package struct ClaudeTeammateMessage: Sendable, Equatable {
    package enum Kind: Sendable, Equatable {
        /// Text, or a mailbox type that says nothing of the teammate's state.
        case message
        /// Its turn ended and it waits on its mailbox: `idle_notification`
        /// with its `idleReason` (`available`, `failed`, `interrupted`).
        case idle(reason: String?)
        /// It is gone: `shutdown_approved` or `teammate_terminated`.
        case ended
    }

    /// The teammate's name, which messages sent to it use.
    package var sender: String
    package var kind: Kind
    /// The body's own `timestamp`: when the teammate went idle, which the
    /// record carrying it can follow by minutes.
    package var timestamp: String?
    package var text: String?

    /// The blocks in a user record's text, after a peer message header or
    /// on their own; none for any other text.
    package static func messages(in text: String) -> [ClaudeTeammateMessage] {
        guard ClaudeText.holdsBytes(of: "<teammate-message", in: text), text.contains("<teammate-message")
        else { return [] }
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let header = ClaudeUserText.peerMessageHeaders.first(where: { body.hasPrefix($0) }) {
            body = body.dropFirst(header.count).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard ClaudeText.leadingTag(of: body) == "teammate-message" else { return [] }
        return ClaudeText.blocks(ofTag: "teammate-message", in: body).compactMap { block in
            let content = block.content.trimmingCharacters(in: .whitespacesAndNewlines)
            let object = ClaudeText.mailboxObject(content)
            guard
                let sender = ClaudeText.attribute("teammate_id", in: block.openingTag)
                ?? ClaudeText.attribute("from-name", in: block.openingTag)
                    ?? (object?["from"] as? String).flatMap({ $0.isEmpty ? nil : $0 })
            else { return nil }
            let kind: Kind =
                switch object?["type"] as? String {
                case "idle_notification": .idle(reason: object?["idleReason"] as? String)
                case "shutdown_approved", "teammate_terminated": .ended
                default: .message
                }
            return ClaudeTeammateMessage(
                sender: sender, kind: kind, timestamp: object?["timestamp"] as? String,
                text: object == nil && !content.isEmpty ? content : nil)
        }
    }

    package init(sender: String, kind: Kind, timestamp: String? = nil, text: String? = nil) {
        self.sender = sender
        self.kind = kind
        self.timestamp = timestamp
        self.text = text
    }
}

/// A `<task-notification>`: a background task (an async subagent, a
/// Workflow, a background command or a Monitor) stopped, or a Monitor
/// reported an event.
package struct ClaudeTaskNotification: Sendable, Equatable {
    package var summary: String?
    /// `completed`, `failed`, `killed`, `stopped`, …; nil on a Monitor event.
    package var status: String?
    /// The tool call that launched the task; a Monitor event names none.
    package var toolUseID: String?
    package var taskID: String?
    package var result: String?
    package var usage: ChatBackgroundWorkItem.Usage?
    /// A Monitor event's text: one or more lines its source wrote, or the
    /// program's own note that the Monitor expired.
    package var event: String?
    /// Where the task wrote its output, on the Host.
    package var outputFile: String?

    package init(
        summary: String? = nil, status: String? = nil, toolUseID: String? = nil, taskID: String? = nil,
        result: String? = nil, usage: ChatBackgroundWorkItem.Usage? = nil, event: String? = nil,
        outputFile: String? = nil
    ) {
        self.summary = summary
        self.status = status
        self.toolUseID = toolUseID
        self.taskID = taskID
        self.result = result
        self.usage = usage
        self.event = event
        self.outputFile = outputFile
    }

    package init(_ text: String) {
        func field(_ tag: String) -> String? {
            ClaudeText.content(ofTag: tag, in: text)?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        self.init(
            summary: field("summary"), status: field("status"), toolUseID: field("tool-use-id"),
            taskID: field("task-id"), result: field("result"),
            usage: Self.usageText(in: text).map(Self.usage), event: field("event"),
            outputFile: field("output-file"))
    }

    /// A Monitor's event rather than a task's end: it carries `<event>` and
    /// no `<status>` (Claude Code 2.1.327).
    package var isMonitorEvent: Bool { status == nil && event != nil }

    /// What each note Claude Code writes as a Monitor's last event starts
    /// with, where no end with a `<status>` follows: `[Monitor expired after
    /// …]`, `[Monitor timed out …]` and `[Monitor stopped …]` (2.1.327).
    package static let monitorClosingPrefix = "[Monitor "
    /// The closing note of a Monitor the program stopped, as for too much
    /// output.
    package static let monitorStoppedPrefix = "[Monitor stopped"

    /// The exit code a background command's or Monitor's end names:
    /// `completed (exit code 0)`, `failed with exit code 1`, `(exit 3)`.
    package var exitCode: Int? {
        guard let summary else { return nil }
        for marker in ["exit code ", "(exit "] {
            guard let range = summary.range(of: marker, options: .backwards) else { continue }
            if let code = Int(summary[range.upperBound...].prefix { $0.isNumber }) { return code }
        }
        return nil
    }

    /// The program writes `<usage>` after `<result>`, the agent's own report,
    /// which can quote one; the last is the program's.
    private static func usageText(in text: String) -> String? {
        guard let open = text.range(of: "<usage>", options: .backwards) else { return nil }
        return ClaudeText.content(ofTag: "usage", in: String(text[open.lowerBound...]))
    }

    /// `<usage>`: counts for a Subagent, and for a Workflow the counts of
    /// the agents it ran.
    private static func usage(_ text: String) -> ChatBackgroundWorkItem.Usage {
        func count(_ tag: String) -> Int? {
            ClaudeText.content(ofTag: tag, in: text).flatMap {
                Int($0.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
        return ChatBackgroundWorkItem.Usage(
            tokens: count("subagent_tokens"), toolUses: count("tool_uses"),
            durationMilliseconds: count("duration_ms"), agents: count("agent_count"),
            agentsDone: count("agents_done"), agentsFailed: count("agents_error"))
    }

    /// The notice's title: the summary Claude Code wrote, or the status in
    /// the user's words.
    package var title: String {
        if let summary, !summary.isEmpty { return summary }
        switch status ?? "finished" {
        case "finished": return String(localized: "Background task finished")
        case "completed": return String(localized: "Background task completed")
        case "failed": return String(localized: "Background task failed")
        case "killed": return String(localized: "Background task killed")
        case "stopped": return String(localized: "Background task stopped")
        // Still running: the projection reads it as awaiting approval.
        case "blocked": return String(localized: "Background task blocked")
        default: return String(localized: "Background task ended")
        }
    }
}

/// Text helpers for tagged transcript content.
package enum ClaudeText {
    /// The longest title a notice takes from free text; the rest goes to its
    /// detail.
    package static let maximumTitleLength = 200

    fileprivate static func holdsBytes(of marker: String, in text: String) -> Bool {
        var text = text
        return text.withUTF8 { bytes in
            guard let start = bytes.baseAddress else { return false }
            return memmem(start, bytes.count, marker, marker.utf8.count) != nil
        }
    }

    /// The name of the tag `text` starts with, if it starts with one.
    package static func leadingTag(of text: String) -> String? {
        guard text.hasPrefix("<") else { return nil }
        var name = ""
        for character in text.dropFirst() {
            if character.isLetter || character.isNumber || character == "-" || character == "_" {
                name.append(character)
            } else if character == ">" || character.isWhitespace {
                return name.isEmpty ? nil : name
            } else {
                return nil
            }
        }
        return nil
    }

    /// The text inside the first `<tag>` (attributes allowed), up to its
    /// closing tag or, when that is missing, the end.
    package static func content(ofTag tag: String, in text: String) -> String? {
        var searchStart = text.startIndex
        while let open = text.range(of: "<\(tag)", range: searchStart..<text.endIndex) {
            guard open.upperBound < text.endIndex else { return nil }
            let next = text[open.upperBound]
            guard next == ">" || next.isWhitespace else {
                searchStart = open.upperBound
                continue
            }
            guard let openEnd = text.range(of: ">", range: open.upperBound..<text.endIndex) else { return nil }
            let body = openEnd.upperBound..<text.endIndex
            guard let close = text.range(of: "</\(tag)>", range: body) else {
                return String(text[body])
            }
            return String(text[openEnd.upperBound..<close.lowerBound])
        }
        return nil
    }

    /// Every `<tag …>…</tag>` block in `text`, in order, with its opening
    /// tag's text (attributes included).
    package static func blocks(ofTag tag: String, in text: String) -> [(openingTag: String, content: String)] {
        var blocks: [(openingTag: String, content: String)] = []
        var searchStart = text.startIndex
        while let open = text.range(of: "<\(tag)", range: searchStart..<text.endIndex) {
            guard open.upperBound < text.endIndex else { break }
            let next = text[open.upperBound]
            guard next == ">" || next.isWhitespace else {
                searchStart = open.upperBound
                continue
            }
            guard let openEnd = text.range(of: ">", range: open.upperBound..<text.endIndex),
                let close = text.range(of: "</\(tag)>", range: openEnd.upperBound..<text.endIndex)
            else { break }
            blocks.append((String(text[open.lowerBound..<openEnd.upperBound]), String(text[openEnd.upperBound..<close.lowerBound])))
            searchStart = close.upperBound
        }
        return blocks
    }

    /// A `<teammate-message>` body that is a mailbox type's JSON object.
    package static func mailboxObject(_ content: String) -> [String: Any]? {
        guard content.hasPrefix("{"), let data = content.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// The value of `name="…"` in a tag's text.
    package static func attribute(_ name: String, in tag: String) -> String? {
        guard let start = tag.range(of: " \(name)=\""),
            let end = tag.range(of: "\"", range: start.upperBound..<tag.endIndex)
        else { return nil }
        let value = String(tag[start.upperBound..<end.lowerBound])
        return value.isEmpty ? nil : value
    }

    /// The non-empty contents of `tags`, in that order, one per line, with
    /// terminal escapes removed.
    package static func joinedContent(ofTags tags: [String], in text: String) -> String {
        tags.compactMap { content(ofTag: $0, in: text) }
            .map { strippingTerminalEscapes($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    /// Removes ANSI escape sequences (CSI and OSC) that local command output
    /// carries for the terminal.
    package static func strippingTerminalEscapes(_ text: String) -> String {
        guard text.contains("\u{1B}") else { return text }
        var result = ""
        var scalars = text.unicodeScalars[...]
        while let scalar = scalars.popFirst() {
            guard scalar == "\u{1B}" else {
                result.unicodeScalars.append(scalar)
                continue
            }
            switch scalars.first {
            case "[":
                scalars = scalars.dropFirst()
                // Parameters and intermediates run until a final byte in @...~.
                while let next = scalars.popFirst(), !(0x40...0x7E).contains(next.value) {}
            case "]":
                scalars = scalars.dropFirst()
                // An OSC string ends at BEL or ESC \.
                while let next = scalars.popFirst() {
                    if next == "\u{07}" { break }
                    if next == "\u{1B}" {
                        if scalars.first == "\\" { scalars = scalars.dropFirst() }
                        break
                    }
                }
            default:
                scalars = scalars.dropFirst()
            }
        }
        return result
    }

    /// Reverses the CLI's `$t` escaping of `&`, `<` and `>`.
    package static func unescapingMarkup(_ text: String) -> String {
        guard text.contains("&") else { return text }
        return text.replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    /// Caps the parts joined by newlines without building more than the cap
    /// from parts that may each be megabytes long.
    package static func preview(joining parts: [String], imageCount: Int = 0) -> ChatToolPreview {
        var text = ""
        var truncated = false
        for part in parts {
            let capped = ChatToolPreview(capping: part)
            text += text.isEmpty ? capped.text : "\n" + capped.text
            if capped.isTruncated {
                truncated = true
                break
            }
        }
        let preview = ChatToolPreview(capping: text, imageCount: imageCount)
        return ChatToolPreview(
            text: preview.text, isTruncated: truncated || preview.isTruncated, imageCount: imageCount)
    }

    /// A notice built from free text: its first non-empty line as the title,
    /// and the lines after it, capped, as the detail. A first line too long
    /// for a title leaves the whole text as the detail.
    package static func noticeParts(
        _ text: String, limits: ChatToolPreview.Limits = ChatToolPreview.limits
    ) -> (title: String, detail: String?) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = trimmed.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: true)
        let firstLine = lines.first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        let title = String(firstLine.prefix(maximumTitleLength))
        let rest = title == firstLine
            ? (lines.count > 1 ? lines[1].trimmingCharacters(in: .whitespacesAndNewlines) : "")
            : trimmed
        return (title, rest.isEmpty ? nil : ChatToolPreview(capping: rest, limits: limits).text)
    }
}
