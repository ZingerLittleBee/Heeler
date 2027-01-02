import Foundation
import HeelerExtensionCore
import HeelerCore

/// Pi/OMP v2-v3 JSONL is an append-only tree. Replay the latest selected
/// leaf's ancestry, including invisible extension/state entries. File order
/// alone would resurrect messages abandoned by /tree or a branch switch.
package struct PiTranscriptReducer: ChatTranscriptReducer {
    package static let revision = 12

    private struct Record: Sendable {
        let offset: UInt64
        let length: Int
        let value: JSONValue
        let isTruncated: Bool
        let summary: ChatParsedText<ChatEntry.Content>?
        var type: String { value["type"]?.stringValue ?? "" }
        var id: String? { value["id"]?.stringValue }
        var parent: String? { value["parentId"]?.stringValue }
    }

    private var records: [UInt64: Record] = [:]
    private var orderedRecords: [Record] = []
    private var invalid: Set<UInt64> = []
    private var oversized: Set<UInt64> = []
    /// Oh My Pi flags every message that steered a running turn; only
    /// Pi's steers are told apart by when they were written.
    private let flagsSteers: Bool

    package init(program: ChatProgram = .pi) {
        flagsSteers = program == .omp
    }

    package mutating func append(_ lines: [ChatLine]) {
        guard !lines.isEmpty else { return }
        let decoder = JSONDecoder()
        var batch: [Record] = []
        batch.reserveCapacity(lines.count)
        var hasDuplicates = false

        for line in lines {
            if line.isTruncated {
                oversized.insert(line.offset)
            }
            let data = line.isTruncated ? CodexJSONPrefix.repaired(line.data) : line.data
            guard let data, let value = try? decoder.decode(JSONValue.self, from: data),
                value["type"]?.stringValue != nil
            else {
                invalid.insert(line.offset)
                continue
            }
            let record = Record(
                offset: line.offset, length: line.length, value: value, isTruncated: line.isTruncated,
                summary: value["summary"]?.stringValue.map(ChatParsedText.init))
            if records.updateValue(record, forKey: line.offset) != nil {
                hasDuplicates = true
            }
            batch.append(record)
        }

        guard !batch.isEmpty else { return }

        if hasDuplicates {
            var seen: Set<UInt64> = []
            seen.reserveCapacity(batch.count)
            var deduped: [Record] = []
            deduped.reserveCapacity(batch.count)
            for record in batch.reversed() where seen.insert(record.offset).inserted {
                deduped.append(record)
            }
            deduped.reverse()
            batch = deduped
        }

        mergeOrdered(batch)
    }

    private mutating func mergeOrdered(_ incoming: [Record]) {
        var batch = incoming
        var isAscending = true
        for index in 1..<batch.count where batch[index - 1].offset >= batch[index].offset {
            isAscending = false
            break
        }
        if !isAscending {
            batch.sort { $0.offset < $1.offset }
        }
        if orderedRecords.isEmpty {
            orderedRecords = batch
            return
        }
        if let existingLast = orderedRecords.last, let batchFirst = batch.first, existingLast.offset < batchFirst.offset {
            orderedRecords.append(contentsOf: batch)
            return
        }
        if let batchLast = batch.last, let existingFirst = orderedRecords.first, batchLast.offset < existingFirst.offset {
            var combined: [Record] = []
            combined.reserveCapacity(batch.count + orderedRecords.count)
            combined.append(contentsOf: batch)
            combined.append(contentsOf: orderedRecords)
            orderedRecords = combined
            return
        }
        var merged: [Record] = []
        merged.reserveCapacity(orderedRecords.count + batch.count)
        var existingIndex = 0
        var batchIndex = 0
        while existingIndex < orderedRecords.count && batchIndex < batch.count {
            let existingOffset = orderedRecords[existingIndex].offset
            let incomingOffset = batch[batchIndex].offset
            if existingOffset < incomingOffset {
                merged.append(orderedRecords[existingIndex])
                existingIndex += 1
            } else if incomingOffset < existingOffset {
                merged.append(batch[batchIndex])
                batchIndex += 1
            } else {
                merged.append(batch[batchIndex])
                existingIndex += 1
                batchIndex += 1
            }
        }
        if existingIndex < orderedRecords.count {
            merged.append(contentsOf: orderedRecords[existingIndex...])
        }
        if batchIndex < batch.count {
            merged.append(contentsOf: batch[batchIndex...])
        }
        orderedRecords = merged
    }

    package mutating func prepend(_ lines: [ChatLine]) { append(lines) }

    package var unsupportedFormat: String? {
        for record in records.values where record.type == "session" {
            guard case .number(let version)? = record.value["version"], version == 2 || version == 3 else {
                return String(localized: "Pi session without a supported v2/v3 tree")
            }
        }
        return nil
    }

    package func transcript(_ context: ChatProjectionContext) -> ChatTranscript {
        let ordered = orderedRecords
        var byID: [String: Record] = [:]
        var leaf: String?
        var title: String?
        var directory: String?
        for record in ordered {
            if record.type == "session" || record.type == "title" {
                if let name = record.value["title"]?.stringValue { title = name }
                if let cwd = record.value["cwd"]?.stringValue { directory = cwd }
                continue
            }
            guard let id = record.id else { continue }
            byID[id] = record
            if record.type == "model_usage", let active = record.value["activeLeafId"] {
                // Late usage belongs to an earlier call and must not
                // select that call's branch again.
                leaf = active.stringValue
            } else {
                leaf = id
            }
        }
        var chain: [Record] = []
        var seen: Set<String> = []
        var missingAncestor = false
        while let id = leaf, seen.insert(id).inserted {
            guard let record = byID[id] else {
                missingAncestor = true
                break
            }
            chain.append(record)
            leaf = record.parent
        }
        chain.reverse()

        var transcript = ChatTranscript(
            title: title, needsOlderHistory: context.windowStart > 0 || missingAncestor,
            diagnostics: ChatTranscriptDiagnostics(invalidLines: invalid.count, oversizedLines: oversized.count))
        var calls: [String: Int] = [:]
        /// The path each call names in its arguments, which Pi's edit
        /// result leaves out.
        var callPaths: [String: String] = [:]
        /// The `local://` files a free-form edit's patch names, by call id.
        var localPatchPaths: [String: [String]] = [:]
        /// The text each write call names, which its result leaves out,
        /// and the call's line, which an expanded row reads it from again.
        var writes: [String: (content: String, call: ChatOutputReference)] = [:]
        /// HTML form option labels by call id, control `name`, and submitted
        /// `value`, so JSON-only results map option values back to their labels.
        var askOptionLabels: [String: [String: [String: String]]] = [:]
        /// Calls that show no row, and whose results show none.
        var hiddenCalls: Set<String> = []

        func entryID(_ record: Record, _ suffix: String = "") -> ChatEntryID {
            ChatEntryID("pi:\(record.id ?? String(record.offset))\(suffix)")
        }
        var continuationPending = false
        func appendEntry(
            _ id: ChatEntryID, _ record: Record, _ content: ChatEntry.Content, opensContinuation: Bool = false
        ) {
            if opensContinuation, continuationPending {
                transcript.turns.append(ChatTurn(firstEntryID: id, startedAt: Self.date(record)))
                continuationPending = false
            }
            transcript.entries.append(ChatEntry(id: id, sourceOffset: record.offset, content: content))
        }
        func add(
            _ record: Record, _ content: ChatEntry.Content, _ suffix: String = "", opensContinuation: Bool = false
        ) {
            appendEntry(entryID(record, suffix), record, content, opensContinuation: opensContinuation)
        }
        func finish(_ ending: ChatTurn.Ending, at record: Record) {
            if let index = transcript.turns.indices.last {
                transcript.turns[index].ending = ending
                transcript.turns[index].endedAt = Self.date(record)
            } else {
                transcript.precedingTurnEnd = ChatTurnEnd(ending: ending, endedAt: Self.date(record))
            }
        }
        /// A prompt the user sent: it closes a turn still open and opens
        /// its own. `prompt` is the text pending-echo matching compares,
        /// as the program recorded what was sent.
        func openTurn(_ record: Record, _ content: ChatEntry.Content, prompt: String) {
            if let last = transcript.turns.indices.last, transcript.turns[last].ending == nil {
                transcript.turns[last].ending = .interrupted
                transcript.turns[last].endedAt = Self.date(record)
            }
            continuationPending = false
            add(record, content)
            let id = entryID(record)
            transcript.turns.append(ChatTurn(firstEntryID: id, startedAt: Self.date(record)))
            if !record.isTruncated {
                transcript.recordedPrompts.append(ChatRecordedPrompt(offset: record.offset, text: prompt, entryID: id))
            }
            transcript.latestPromptOffset = record.offset
        }
        /// A prompt that steered the running turn: it stays in that turn,
        /// and the tools before it keep running.
        func joinTurn(_ record: Record, _ content: ChatEntry.Content, prompt: String) {
            continuationPending = false
            add(record, content)
            if !record.isTruncated {
                transcript.recordedPrompts.append(
                    ChatRecordedPrompt(offset: record.offset, text: prompt, entryID: entryID(record)))
            }
        }
        func customNotice(_ record: Record, _ value: JSONValue) {
            guard value["display"] == .bool(true) else { return }
            add(
                record,
                .notice(
                    ChatNotice(
                        kind: .hook, title: value["customType"]?.stringValue ?? String(localized: "Extension"),
                        detail: Self.text(value["content"]))))
        }
        // The last assistant's stop reason says whether the branch's latest
        // turn ended, whatever opened it.
        var lastStopReason: String?
        // The latest tool result's text, until the next assistant message.
        var lastToolResultText: String?
        // When the latest tool result was written, while it is the last
        // message: a prompt Pi writes right after it is one it delivered
        // while the turn ran.
        var toolResultWrittenAt: Date?

        for (position, record) in chain.enumerated() {
            switch record.type {
            case "session_info", "title_change":
                // Pi clears a session's name with an empty one.
                if let name = record.value["name"]?.stringValue ?? record.value["title"]?.stringValue {
                    transcript.title = name.isEmpty ? nil : name
                }
            case "compaction":
                // Pi writes its summaries in Markdown, which neither row
                // draws: they preview, and read aloud, as plain lines.
                add(
                    record,
                    record.summary?.value { .divider(.compaction(summary: $0)) } ?? .divider(.compaction(summary: nil)))
            case "branch_summary":
                // Oh My Pi's atomic rewrite records the entry it dropped as
                // an empty summary, which is nothing to show.
                guard let summary = record.summary, !summary.text.isEmpty,
                    record.value["details"]?["kind"]?.stringValue != "discarded-entry-branch"
                else { continue }
                // Copy gives the summary as written.
                add(
                    record,
                    summary.value { summary in
                        let plain = ChatMarkdown.plainText(summary)
                        return .notice(
                            ChatNotice(
                                kind: .system, title: String(localized: "Branch summary"), detail: plain,
                                rawDetail: plain == summary ? nil : summary))
                    })
            case "reset_boundary":
                add(record, .notice(ChatNotice(kind: .system, title: String(localized: "Conversation context cleared"))))
            case "custom_message":
                // Oh My Pi records `/skill:name` as the expanded skill, with
                // the prompt as submitted in its details.
                if record.value["customType"]?.stringValue == "skill-prompt",
                    record.value["attribution"]?.stringValue != "agent",
                    let prompt = record.value["details"]?["prompt"]?.stringValue
                {
                    let message =
                        Self.skillCommand(prompt).map { ChatUserMessage(text: $0.displayText, command: $0) }
                        ?? ChatUserMessage(text: prompt)
                    openTurn(record, .user(message), prompt: prompt)
                    toolResultWrittenAt = nil
                } else {
                    customNotice(record, record.value)
                }
            case "message":
                guard let message = record.value["message"], let role = message["role"]?.stringValue else { continue }
                switch role {
                case "user":
                    let text = Self.text(message["content"])
                    let images = Self.images(message["content"])
                    // A message sent while a turn runs steers it. Oh My Pi
                    // flags it; Pi writes it as a plain prompt the moment
                    // the turn's tool batch ends, before its next reply. A
                    // turn whose reply broke off unrecorded, such as one
                    // resumed after its process died, still ends at a
                    // prompt. The turn may have opened above the lines read.
                    let isOpen =
                        transcript.turns.last.map { $0.ending == nil }
                        ?? (transcript.needsOlderHistory && transcript.precedingTurnEnd == nil)
                    let delivered =
                        !flagsSteers
                        && toolResultWrittenAt.flatMap { result in
                            Self.date(record).map { $0.timeIntervalSince(result) < Self.steerWriteWindow }
                        } == true
                    let steers = isOpen && (message["steering"] == .bool(true) || delivered)
                    let content: ChatEntry.Content
                    let prompt: String
                    if record.isTruncated, text.isEmpty, images == 0 {
                        content = .notice(ChatNotice(kind: .system, title: String(localized: "Message exceeds the preview limit")))
                        prompt = text
                    } else if let skill = Self.piSkill(text) {
                        // Pi records `/skill:name args` as the skill's block
                        // followed by the arguments.
                        let invocation = ChatCommandInvocation(name: skill.name, arguments: skill.arguments)
                        content = .user(
                            ChatUserMessage(
                                text: invocation.displayText, imageCount: images, command: invocation,
                                delivery: steers ? .steered : .direct))
                        prompt =
                            skill.arguments.isEmpty
                            ? "/skill:\(skill.name)" : "/skill:\(skill.name) \(skill.arguments)"
                    } else {
                        content = .user(
                            ChatUserMessage(text: text, imageCount: images, delivery: steers ? .steered : .direct))
                        prompt = text
                    }
                    if steers {
                        joinTurn(record, content, prompt: prompt)
                    } else {
                        openTurn(record, content, prompt: prompt)
                    }
                    toolResultWrittenAt = nil
                case "assistant":
                    let planProposed = lastToolResultText == Self.planReady
                    lastToolResultText = nil
                    var replied = false
                    for (index, block) in Self.blocks(message["content"]).enumerated() {
                        switch block["type"]?.stringValue {
                        case "text":
                            if let text = block["text"]?.stringValue, !text.isEmpty {
                                replied = true
                                add(
                                    record, .assistant(ChatAssistantMessage(text: text)), ":\(index)",
                                    opensContinuation: true)
                            }
                        case "thinking":
                            if let text = block["thinking"]?.stringValue, !text.isEmpty {
                                add(
                                    record, .reasoning(ChatReasoning(text: text)), ":\(index)",
                                    opensContinuation: true)
                            }
                        case "toolCall":
                            guard let callID = block["id"]?.stringValue, let name = block["name"]?.stringValue else {
                                continue
                            }
                            let path = block["arguments"]?["path"]?.stringValue
                            let device = Self.device(name: name, path: path)
                            // Oh My Pi hands a plan to its review screen as a
                            // write to `xd://propose`, which changes no file;
                            // the notice its turn ends with says so.
                            if device == Self.planDevice {
                                hiddenCalls.insert(callID)
                                continue
                            }
                            // Any other device is a tool Oh My Pi drives by a
                            // write to `xd://<tool>`, its arguments as JSON in
                            // `content`: a row for that tool, not a file.
                            let toolName = device ?? name
                            let toolArguments = device != nil ? Self.deviceArguments(block["arguments"]) : block["arguments"]
                            let parsed = Self.tool(
                                name: toolName, arguments: toolArguments, callID: callID,
                                activity: context.activity, directory: directory)
                            let tool = parsed.activity
                            if !parsed.optionLabels.isEmpty {
                                askOptionLabels[callID] = parsed.optionLabels
                            }
                            calls[callID] = transcript.entries.count
                            callPaths[callID] = device == nil ? path : nil
                            if device == nil, path == nil, let input = block["arguments"]?["input"]?.stringValue {
                                let local = PiFileChanges.patchPaths(input).filter { $0.hasPrefix(Self.localScheme) }
                                if !local.isEmpty { localPatchPaths[callID] = local }
                            }
                            if device == nil, name.lowercased() == "write",
                                let content = block["arguments"]?["content"]?.stringValue
                            {
                                writes[callID] = (content, ChatOutputReference(offset: record.offset, length: record.length))
                            }
                            appendEntry(
                                ChatEntryID("pi:tool:\(callID)"), record, .tool(tool), opensContinuation: true)
                        default: break
                        }
                    }
                    let stopReason = message["stopReason"]?.stringValue
                    let errorMessage = message["errorMessage"]?.stringValue
                    lastStopReason = stopReason
                    toolResultWrittenAt = nil
                    switch stopReason {
                    case "stop", "length":
                        finish(.completed, at: record)
                        if replied { continuationPending = true }
                    case "aborted" where errorMessage == Self.ompSilentAbort:
                        // Oh My Pi ends a turn this way when it hands over to
                        // its own screen, such as a plan to review.
                        if planProposed {
                            add(
                                record, .notice(ChatNotice(kind: .system, title: String(localized: "Plan ready for review"))),
                                ":end", opensContinuation: true)
                        }
                        finish(.completed, at: record)
                    case "aborted":
                        add(
                            record, .notice(ChatNotice(kind: .interrupted, title: String(localized: "Interrupted"))),
                            ":end", opensContinuation: true)
                        finish(.interrupted, at: record)
                    case "error" where errorMessage == Self.piAbort:
                        // Pi records Esc during a tool as an error.
                        add(
                            record, .notice(ChatNotice(kind: .interrupted, title: String(localized: "Interrupted"))),
                            ":end", opensContinuation: true)
                        finish(.interrupted, at: record)
                    case "error":
                        add(
                            record,
                            .notice(
                                ChatNotice(
                                    kind: .error, title: String(localized: "Agent error"), detail: message["errorMessage"]?.stringValue)),
                            ":end", opensContinuation: true)
                        // Pi retries a provider error on its own and records
                        // the retry as the error's reply. Until that is
                        // written, an Agent still working is retrying.
                        let next = chain[(position + 1)...].first {
                            $0.type == "message" || $0.type == "custom_message"
                        }
                        if next?.value["message"]?["role"]?.stringValue == "assistant"
                            || (next == nil && context.activity == .working)
                        {
                            lastStopReason = nil
                        } else {
                            finish(.failed, at: record)
                        }
                    default: break
                    }
                case "toolResult":
                    guard let callID = message["toolCallId"]?.stringValue else { continue }
                    let resultText = Self.text(message["content"]).trimmingCharacters(in: .whitespacesAndNewlines)
                    lastToolResultText = resultText
                    toolResultWrittenAt = Self.date(record)
                    // A device's result names it in `details.xdev`, which
                    // tells a plan hand-off whose call is above the lines read.
                    let device = message["details"]?["xdev"]?["tool"]?.stringValue
                    let index = calls[callID]
                    if hiddenCalls.contains(callID) || (index == nil && device == Self.planDevice) { continue }
                    var tool: ChatToolActivity
                    if let index, case .tool(let existing) = transcript.entries[index].content {
                        tool = existing
                    } else {
                        // The name classifies the call and stays plain; an
                        // unnamed call's title is Heeler's word for it.
                        let name = device ?? message["toolName"]?.stringValue
                        tool = Self.tool(
                            name: name ?? "Tool", arguments: nil, callID: callID,
                            activity: context.activity, directory: directory).activity
                        if name == nil { tool.title = String(localized: "Tool") }
                    }
                    // The write call whose text the row shows as its output.
                    var writtenBy: ChatOutputReference?
                    if message["isError"] == .bool(true) {
                        tool.status =
                            if resultText.hasPrefix(Self.deniedPrefix) || Self.askCancelledResults.contains(resultText) {
                                .declined
                            } else if Self.abortedResults.contains(resultText)
                                || resultText == Self.askInterrupted
                                || resultText.hasPrefix(Self.askInterrupted + ".")
                            {
                                .interrupted
                            } else {
                                .failed
                            }
                    } else {
                        tool.status = .succeeded
                        Self.recordAnswers(
                            message["details"], resultText: resultText,
                            optionLabels: askOptionLabels[callID] ?? [:], in: &tool.questions)
                        if tool.kind == .question, tool.title == tool.name, let first = tool.questions.first?.text,
                            !first.isEmpty
                        {
                            tool.title = String(first.prefix(500))
                        }
                        if let changes = PiFileChanges.changes(
                            details: message["details"], callPath: callPaths[callID], directory: directory)
                        {
                            Self.show(
                                changes, in: &tool, namedByCall: callPaths[callID] != nil,
                                localPaths: localPatchPaths[callID] ?? [])
                        } else if let path = callPaths[callID], !path.isEmpty, let write = writes[callID],
                            !write.content.isEmpty
                        {
                            // A write records no diff and says nothing of what
                            // the file held before: its text, all added.
                            let file = ChatFileChange.allAdded(path: path, content: write.content, kind: .written)
                            Self.show(ChatFileChanges(files: [file], directory: directory), in: &tool, namedByCall: true)
                            writtenBy = write.call
                        }
                    }
                    tool.preview = Self.preview(message)
                    if record.isTruncated {
                        tool.preview?.isTruncated = true
                        tool.note = String(localized: "Output exceeds the preview limit.")
                    }
                    if tool.kind == .fileRead, tool.status == .succeeded {
                        tool.imagePath = Self.imagePath(
                            details: message["details"], callPath: callPaths[callID], directory: directory,
                            readImage: (tool.preview?.imageCount ?? 0) > 0
                                || resultText.hasPrefix(Self.imageReadPrefix),
                            isTruncated: record.isTruncated)
                    }
                    tool.output = writtenBy ?? ChatOutputReference(offset: record.offset, length: record.length)
                    if let index {
                        transcript.entries[index].content = .tool(tool)
                    } else {
                        calls[callID] = transcript.entries.count
                        appendEntry(
                            ChatEntryID("pi:tool:\(callID)"), record, .tool(tool), opensContinuation: true)
                    }
                case "custom", "hookMessage":
                    customNotice(record, message)
                case "developer":
                    break
                case "bashExecution":
                    add(
                        record,
                        .notice(
                            ChatNotice(
                                kind: .shellCommand, title: message["command"]?.stringValue ?? String(localized: "Shell command"),
                                detail: ChatToolPreview(capping: message["output"]?.stringValue ?? "").text)))
                case "pythonExecution":
                    // Oh My Pi's `$ code`, recorded as `!` is.
                    add(
                        record,
                        .notice(
                            ChatNotice(
                                kind: .pythonCommand, title: message["code"]?.stringValue ?? String(localized: "Python"),
                                detail: ChatToolPreview(capping: message["output"]?.stringValue ?? "").text)))
                default: transcript.diagnostics.unknownRecordTypes.insert("message:\(role)")
                }
            case "model_change", "thinking_level_change", "model_usage", "usage", "service_tier_change", "custom",
                "label",
                "context_edit", "session_init", "credential_pin", "ttsr_injection", "mode_change":
                break
            default: transcript.diagnostics.unknownRecordTypes.insert(record.type)
            }
        }
        let latestTurnOffset = transcript.latestPromptOffset ?? context.windowStart
        let ended = ["stop", "length", "aborted", "error"].contains(lastStopReason)
        for index in transcript.entries.indices {
            guard case .tool(var tool) = transcript.entries[index].content, tool.output == nil else { continue }
            if transcript.entries[index].sourceOffset < latestTurnOffset || ended { tool.status = .interrupted }
            if tool.status == .awaitingApproval {
                transcript.pendingRequests.append(
                    ChatPendingRequest(
                        entryID: transcript.entries[index].id, callID: tool.callID,
                        kind: tool.kind, toolName: tool.name, summary: tool.title, detail: tool.subtitle,
                        questions: tool.questions))
            }
            transcript.entries[index].content = .tool(tool)
        }
        return transcript
    }

    package func output(of line: ChatLine, for tool: ChatToolActivity) -> ChatToolOutput? {
        guard !line.isTruncated, let record = try? JSONDecoder().decode(JSONValue.self, from: line.data),
            record["type"]?.stringValue == "message", let message = record["message"]
        else { return nil }
        // A write's row reads its text from the call.
        if message["role"]?.stringValue == "assistant" {
            guard let file = tool.fileChanges?.files.first, file.kind == .written,
                let call = Self.blocks(message["content"]).first(where: {
                    $0["type"]?.stringValue == "toolCall" && $0["id"]?.stringValue == tool.callID
                }),
                let content = call["arguments"]?["content"]?.stringValue
            else { return nil }
            let changes = ChatFileChanges(
                files: [.allAdded(path: file.path, content: content, kind: .written)],
                directory: tool.fileChanges?.directory)
            return .preview(nil, fileChanges: changes)
        }
        guard message["role"]?.stringValue == "toolResult", message["toolCallId"]?.stringValue == tool.callID
        else { return nil }
        // Pi's path came from the call, which the row's changes kept.
        let fileChanges =
            message["isError"] == .bool(true)
            ? nil
            : PiFileChanges.changes(
                details: message["details"], callPath: tool.fileChanges?.files.first?.path,
                directory: tool.fileChanges?.directory)
        return .preview(Self.preview(message), fileChanges: fileChanges)
    }

    /// Lists an edit's files under its row. A call whose arguments named no
    /// path, such as Oh My Pi's free-form patch, takes its title from them,
    /// read as the list reads them. A file the patch named as
    /// `local://name`, which Oh My Pi resolves into the session's own
    /// `<session>/local/name`, keeps that name, as the read and write rows
    /// of the same file show it, rather than the account's session path.
    private static func show(
        _ changes: ChatFileChanges, in tool: inout ChatToolActivity, namedByCall: Bool, localPaths: [String] = []
    ) {
        tool.fileChanges = changes
        tool.diff = ChatDiffStats(
            added: changes.files.reduce(0) { $0 + $1.added }, removed: changes.files.reduce(0) { $0 + $1.removed },
            files: changes.files.count + changes.moreFiles)
        if !namedByCall, !changes.files.isEmpty {
            let names = changes.files.map { file in
                localPaths.first { file.path.hasSuffix("/local/" + $0.dropFirst(localScheme.count)) }
                    ?? changes.displayPath(of: file)
            }
            tool.title = String(names.joined(separator: ", ").prefix(500))
        }
    }

    /// Oh My Pi's scheme for the session's own planning files.
    private static let localScheme = "local://"

    /// How Pi and Oh My Pi begin a read's result when the file is an image,
    /// including one they could not attach (Pi 0.85.1 `read.js`).
    private static let imageReadPrefix = "Read image file ["

    /// The file a read showed as an image. Oh My Pi names it in the
    /// result's `details.mediaPath` (18.12.1); Pi records only the image,
    /// and the path in the call, relative to the session's directory
    /// (0.85.1). A result cut short may have lost its content; its path's
    /// extension decides then.
    private static func imagePath(
        details: JSONValue?, callPath: String?, directory: String?, readImage: Bool, isTruncated: Bool
    ) -> String? {
        let media = details?["mediaPath"]?.stringValue.flatMap { RemoteHostPath.isAbsolute($0) ? $0 : nil }
        guard let path = media ?? ChatImagePath.resolve(callPath, cwd: directory) else { return nil }
        return readImage || (isTruncated && ChatImagePath.hasImageExtension(path)) ? path : nil
    }

    private static func tool(
        name: String, arguments: JSONValue?, callID: String, activity: ChatAgentActivity, directory: String?
    ) -> (activity: ChatToolActivity, optionLabels: [String: [String: String]]) {
        let kind: ChatToolActivity.Kind
        switch name.lowercased() {
        case "bash", "exec", "python": kind = .command
        case "read": kind = .fileRead
        case "edit", "apply_patch": kind = .fileEdit
        case "write": kind = .fileWrite
        // Oh My Pi 18 calls its file finder `glob`.
        case "grep", "find", "glob": kind = .search
        case "ls": kind = .listing
        case "web_search", "fetch", "browse": kind = .web
        case "task", "subagent": kind = .agent
        case "ask", "ask_user", "ask_user_question": kind = .question
        default: kind = .other
        }
        let questions: [ChatQuestion]
        let optionLabels: [String: [String: String]]
        if kind == .question {
            let legacy = Self.questions(arguments?["questions"])
            if !legacy.isEmpty {
                questions = legacy
                optionLabels = [:]
            } else if let html = arguments?["html"]?.stringValue ?? arguments?.stringValue {
                let form = PiHTMLForm.parse(html)
                questions = form.questions
                optionLabels = form.optionLabels
            } else {
                questions = []
                optionLabels = [:]
            }
        } else {
            questions = []
            optionLabels = [:]
        }
        // Paths read relative to the session's directory, and Oh My Pi's
        // free-form edit patch names its files only in its headers.
        let paths =
            (arguments?["path"]?.stringValue ?? arguments?["file_path"]?.stringValue).map { [$0] }
            ?? (kind == .fileEdit ? PiFileChanges.patchPaths(arguments?["input"]?.stringValue ?? "") : [])
        let pathTarget =
            paths.isEmpty
            ? nil : paths.map { ChatFileChanges.displayPath($0, in: directory) }.joined(separator: ", ")
        let target =
            arguments?["command"]?.stringValue ?? pathTarget ?? arguments?["pattern"]?.stringValue
            ?? arguments?["query"]?.stringValue ?? arguments?["url"]?.stringValue
        // A question's Blocked label is its first question. A call with no
        // target says what it is for in `i`.
        let summary = questions.first?.text ?? target ?? name
        let subtitle = target == nil && questions.isEmpty ? arguments?["i"]?.stringValue : nil
        let status: ChatToolActivity.Status =
            switch activity {
            case .working: .running
            case .blocked: .awaitingApproval
            default: .interrupted
            }
        return (
            ChatToolActivity(
                kind: kind, name: name, title: String(summary.prefix(500)), subtitle: subtitle, status: status,
                questions: questions, callID: callID),
            optionLabels
        )
    }

    /// Oh My Pi's `ask` questions. Optional fields arrive as JSON null.
    private static func questions(_ value: JSONValue?) -> [ChatQuestion] {
        guard case .array(let items) = value else { return [] }
        return items.compactMap { item in
            guard let text = item["question"]?.stringValue else { return nil }
            var options: [ChatQuestion.Option] = []
            if case .array(let rows) = item["options"] {
                options = rows.compactMap { row in
                    row["label"]?.stringValue.map {
                        ChatQuestion.Option(label: $0, detail: row["description"]?.stringValue)
                    }
                }
            }
            var recommended: Int?
            if case .number(let index) = item["recommended"], let exact = Int(exactly: index),
                options.indices.contains(exact)
            {
                recommended = exact
            }
            return ChatQuestion(
                id: item["id"]?.stringValue, header: item["header"]?.stringValue, text: text, options: options,
                isMultiSelect: item["multi"] == .bool(true) || item["multiSelect"] == .bool(true),
                recommendedIndex: recommended)
        }
    }

    /// The options or form answers an answered `ask` recorded:
    /// - omp <= 18.18.2: one question's `selectedOptions`, or several questions'
    ///   `results` by `id`.
    /// - omp >= 18.18.3 (HTML form): `details.answers` (`[{name, question, answer}]`),
    ///   or JSON keyed by control `name` in `resultText`.
    private static func recordAnswers(
        _ details: JSONValue?, resultText: String, optionLabels: [String: [String: String]],
        in questions: inout [ChatQuestion]
    ) {
        func legacyAnswer(_ value: JSONValue?) -> String? {
            guard case .array(let selected) = value?["selectedOptions"] else { return nil }
            let labels = selected.compactMap(\.stringValue)
            return labels.isEmpty ? nil : labels.joined(separator: ", ")
        }
        if case .array(let results) = details?["results"] {
            for result in results {
                guard let index = questions.firstIndex(where: { $0.id != nil && $0.id == result["id"]?.stringValue })
                else { continue }
                questions[index].answer = legacyAnswer(result) ?? questions[index].answer
            }
            return
        }
        if questions.count == 1, let given = legacyAnswer(details) {
            questions[0].answer = given
            return
        }
        if case .array(let answers) = details?["answers"], !answers.isEmpty {
            if questions.isEmpty {
                questions = answers.compactMap { item in
                    let name = item["name"]?.stringValue
                    let text = item["question"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard let prompt = (text?.isEmpty == false ? text : name), !prompt.isEmpty else { return nil }
                    let raw = item["answer"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let answer = raw?.isEmpty == false ? raw : nil
                    return ChatQuestion(id: name, text: prompt, answer: answer)
                }
                return
            }
            for item in answers {
                let raw = item["answer"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let answer = raw, !answer.isEmpty else { continue }
                let name = item["name"]?.stringValue
                let prompt = item["question"]?.stringValue
                let index =
                    questions.firstIndex(where: { $0.id != nil && $0.id == name })
                    ?? (prompt.flatMap { text in questions.firstIndex(where: { $0.text == text }) })
                    ?? (questions.count == 1 && answers.count == 1 ? 0 : nil)
                if let index {
                    questions[index].answer = answer
                }
            }
            return
        }
        guard !questions.isEmpty, case .object(let values) = Self.extractJSONObject(from: resultText) else { return }
        for index in questions.indices where questions[index].answer == nil {
            let key: String?
            if let id = questions[index].id, values[id] != nil {
                key = id
            } else if questions.count == 1, values.count == 1 {
                key = values.keys.first
            } else {
                key = nil
            }
            guard let key, let value = values[key] else { continue }
            let labels = optionLabels[key] ?? [:]
            if let formatted = Self.formatFormValue(value, optionLabels: labels) {
                questions[index].answer = formatted
            }
        }
    }

    /// Formats one submitted HTML form JSON value into display text, mapping
    /// option values back to their `<label>` text when known.
    private static func formatFormValue(_ value: JSONValue, optionLabels: [String: String]) -> String? {
        func single(_ entry: JSONValue) -> String? {
            switch entry {
            case .string(let text):
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return nil }
                return optionLabels[text] ?? optionLabels[trimmed] ?? trimmed
            case .number(let number):
                let raw = Int(exactly: number).map(String.init) ?? String(number)
                return optionLabels[raw] ?? raw
            case .bool(let flag):
                let raw = flag ? "true" : "false"
                return optionLabels[raw] ?? (flag ? "Yes" : "No")
            case .null, .array, .object:
                return nil
            }
        }
        switch value {
        case .array(let items):
            let formatted = items.compactMap(single)
            return formatted.isEmpty ? nil : formatted.joined(separator: ", ")
        default:
            return single(value)
        }
    }

    /// Extracts the first balanced JSON object from an `ask` result's text
    /// (such as `"User answers:\n{\"opcao\":\"a\"}"` or raw JSON).
    private static func extractJSONObject(from text: String) -> JSONValue? {
        var search = text.startIndex
        while let open = text[search...].firstIndex(of: "{") {
            var index = open
            var depth = 0
            var inString = false
            var escaped = false
            while index < text.endIndex {
                let ch = text[index]
                if inString {
                    if escaped {
                        escaped = false
                    } else if ch == "\\" {
                        escaped = true
                    } else if ch == "\"" {
                        inString = false
                    }
                } else {
                    if ch == "\"" {
                        inString = true
                    } else if ch == "{" {
                        depth += 1
                    } else if ch == "}" {
                        depth -= 1
                        if depth == 0 {
                            let slice = text[open...index]
                            if let decoded = try? JSONDecoder().decode(JSONValue.self, from: Data(slice.utf8)),
                                case .object = decoded
                            {
                                return decoded
                            }
                            break
                        }
                    }
                }
                index = text.index(after: index)
            }
            search = text.index(after: open)
        }
        return nil
    }

    /// Oh My Pi's `skill-prompt` as `/name arguments` when the prompt starts
    /// with its `/skill:` token; it may also sit mid-sentence.
    private static func skillCommand(_ prompt: String) -> ChatCommandInvocation? {
        let prefix = ChatCommandMenu.skillCommandPrefix
        guard prompt.hasPrefix(prefix) else { return nil }
        let rest = prompt.dropFirst(prefix.count)
        let name = rest.prefix { !$0.isWhitespace }
        guard !name.isEmpty else { return nil }
        return ChatCommandInvocation(
            name: String(name),
            arguments: rest.dropFirst(name.count).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Pi's expanded `/skill:name args`, matched as Pi parses it back:
    /// `^<skill name="([^"]+)" location="([^"]+)">\n([\s\S]*?)\n</skill>(?:\n\n([\s\S]+))?$`.
    private static func piSkill(_ text: String) -> (name: String, arguments: String)? {
        guard let header = text.prefixMatch(of: /<skill name="([^"]+)" location="[^"]+">\n/) else { return nil }
        let name = String(header.output.1)
        let rest = text[header.range.upperBound...]
        let closing = "\n</skill>"
        // The body is the shortest one after which only the arguments follow.
        var from = rest.startIndex
        while let range = rest.range(of: closing, range: from..<rest.endIndex) {
            let after = rest[range.upperBound...]
            if after.isEmpty { return (name, "") }
            if after.hasPrefix("\n\n"), !after.dropFirst(2).isEmpty { return (name, String(after.dropFirst(2))) }
            from = rest.index(after: range.lowerBound)
        }
        return nil
    }

    /// What Oh My Pi records for an assistant message that ends a turn
    /// without an interruption the user made.
    private static let ompSilentAbort = "__omp.silent_abort__"
    /// The result of Oh My Pi's plan proposal, before its review screen.
    private static let planReady = "Plan ready for review."
    /// The `xd://` device Oh My Pi proposes a plan through.
    private static let planDevice = "propose"
    /// Pi's assistant error for a turn the user stopped.
    private static let piAbort = "This operation was aborted"
    /// Oh My Pi's results for a call the user declined: an approval denied,
    /// or a question dismissed (`ask` v18 and HTML form v19).
    private static let deniedPrefix = "Tool call denied by user:"
    private static let askCancelledResults: Set<String> = [
        "Ask tool was cancelled by the user",
        "Ask input was cancelled",
    ]
    private static let askInterrupted = "Ask interrupted by message"
    /// How soon after a turn's tool results Pi writes a steer it delivers:
    /// observed within a millisecond, far below any prompt typed later.
    private static let steerWriteWindow: TimeInterval = 2
    /// Results of calls the user stopped while they ran.
    private static let abortedResults: Set<String> = ["Command aborted", "Operation aborted"]

    /// The device a write to `xd://<tool>` or `xd://<tool>/<topic>` drives:
    /// Oh My Pi mounts discoverable tools there (setting `tools.xdev`, on by
    /// default in 18.11).
    private static func device(name: String, path: String?) -> String? {
        guard name.lowercased() == "write", let path, path.hasPrefix(devicePrefix) else { return nil }
        let device = path.dropFirst(devicePrefix.count).prefix { $0 != "/" }
        return device.isEmpty ? nil : String(device)
    }

    private static let devicePrefix = "xd://"

    /// A device call's arguments: the JSON object its write's `content` holds.
    private static func deviceArguments(_ arguments: JSONValue?) -> JSONValue? {
        guard let content = arguments?["content"]?.stringValue, let data = content.data(using: .utf8) else {
            return nil
        }
        return try? JSONDecoder().decode(JSONValue.self, from: data)
    }

    private static func blocks(_ content: JSONValue?) -> [JSONValue] {
        if case .array(let blocks) = content { return blocks }
        if case .string(let text) = content { return [.object(["type": .string("text"), "text": .string(text)])] }
        return []
    }

    private static func text(_ content: JSONValue?) -> String {
        blocks(content).compactMap { $0["type"]?.stringValue == "text" ? $0["text"]?.stringValue : nil }.joined(
            separator: "\n")
    }

    private static func images(_ content: JSONValue?) -> Int {
        blocks(content).filter { $0["type"]?.stringValue == "image" }.count
    }

    private static func preview(_ message: JSONValue) -> ChatToolPreview {
        ChatToolPreview(capping: text(message["content"]), imageCount: images(message["content"]))
    }

    private static func date(_ record: Record) -> Date? {
        guard let text = record.value["timestamp"]?.stringValue else { return nil }
        return ClaudeTranscriptProjection.date(text)
    }
}

/// Parses Oh My Pi's HTML `<form>` `ask` payloads (omp >= 18.18.3) into
/// `ChatQuestion` items and per-field option value-to-label maps.
private enum PiHTMLForm {
    struct Parsed {
        var questions: [ChatQuestion]
        var optionLabels: [String: [String: String]]
    }

    static func parse(_ html: String) -> Parsed {
        let document = Parser.parse(html)
        let root = firstElement(named: "form", in: document) ?? document
        var builder = Builder(root: root)
        return builder.build()
    }

    // MARK: - Lightweight HTML Tree

    private struct Element {
        let tag: String
        let attributes: [String: String]
        var children: [Node] = []

        func attribute(_ name: String) -> String? { attributes[name] }
        func hasAttribute(_ name: String) -> Bool { attributes[name] != nil }
    }

    private enum Node {
        case element(Element)
        case text(String)
    }

    private static let voidTags: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input",
        "link", "meta", "param", "source", "track", "wbr",
    ]
    private static let rawTextTags: Set<String> = ["script", "style"]
    private static let skippedTags: Set<String> = [
        "script", "style", "template", "noscript", "head", "title", "meta", "link", "iframe", "button",
    ]
    private static let controlTags: Set<String> = ["input", "select", "textarea"]
    private static let ignoredInputTypes: Set<String> = [
        "hidden", "submit", "button", "reset", "file", "image",
    ]
    private static let headingTags: Set<String> = ["h1", "h2", "h3", "h4", "h5", "h6"]
    private static let paragraphTags: Set<String> = ["p", "blockquote", "pre", "figcaption", "dt", "dd"]
    private static let blockContainerTags: Set<String> = [
        "div", "section", "article", "main", "header", "footer", "aside", "form",
        "li", "tr", "details", "summary", "dl", "nav",
    ]

    private static func firstElement(named tag: String, in element: Element) -> Element? {
        if element.tag == tag { return element }
        for child in element.children {
            if case .element(let sub) = child, let found = firstElement(named: tag, in: sub) {
                return found
            }
        }
        return nil
    }

    private enum Parser {
        static func parse(_ html: String) -> Element {
            var stack: [Element] = [Element(tag: "#root", attributes: [:])]
            var index = html.startIndex

            func popTo(_ targetIndex: Int) {
                while stack.count > targetIndex {
                    let completed = stack.removeLast()
                    stack[stack.count - 1].children.append(.element(completed))
                }
            }

            func appendText(_ raw: String) {
                let decoded = decodeEntities(raw)
                guard !decoded.isEmpty else { return }
                stack[stack.count - 1].children.append(.text(decoded))
            }

            while index < html.endIndex {
                guard let lt = html[index...].firstIndex(of: "<") else {
                    appendText(String(html[index...]))
                    break
                }
                if lt > index {
                    appendText(String(html[index..<lt]))
                }
                let next = html.index(after: lt)
                guard next < html.endIndex else {
                    appendText("<")
                    break
                }
                let first = html[next]

                // Comment or declaration (<!-- ... -->, <!DOCTYPE ...>, <?...?>)
                if first == "!" || first == "?" {
                    if html[next...].hasPrefix("!--") {
                        let bodyStart = html.index(next, offsetBy: 3)
                        if let closeRange = html[bodyStart...].range(of: "-->") {
                            index = closeRange.upperBound
                        } else {
                            index = html.endIndex
                        }
                    } else if let gt = html[next...].firstIndex(of: ">") {
                        index = html.index(after: gt)
                    } else {
                        index = html.endIndex
                    }
                    continue
                }

                // Closing tag </tag>
                if first == "/" {
                    let nameStart = html.index(after: next)
                    var cursor = nameStart
                    while cursor < html.endIndex, isTagNameChar(html[cursor]) {
                        cursor = html.index(after: cursor)
                    }
                    let tagName = html[nameStart..<cursor].lowercased()
                    if let gt = html[cursor...].firstIndex(of: ">") {
                        index = html.index(after: gt)
                    } else {
                        index = html.endIndex
                    }
                    if !tagName.isEmpty,
                        let match = (1..<stack.count).reversed().first(where: { stack[$0].tag == tagName })
                    {
                        popTo(match)
                    }
                    continue
                }

                // Not a tag name start: treat `<` as literal text.
                guard isASCIIAlpha(first) else {
                    appendText("<")
                    index = next
                    continue
                }

                var cursor = next
                while cursor < html.endIndex, isTagNameChar(html[cursor]) {
                    cursor = html.index(after: cursor)
                }
                let tagName = html[next..<cursor].lowercased()
                let (attributes, selfClosing, afterTag) = parseAttributes(in: html, from: cursor)
                index = afterTag

                // Implicit closing for common unclosed HTML tags.
                if let top = stack.last?.tag {
                    if tagName == "option", top == "option" {
                        popTo(stack.count - 1)
                    } else if tagName == "optgroup", top == "option" || top == "optgroup" {
                        while stack.count > 1, let cur = stack.last?.tag, cur == "option" || cur == "optgroup" {
                            popTo(stack.count - 1)
                        }
                    } else if tagName == "li", top == "li" {
                        popTo(stack.count - 1)
                    } else if tagName == "p", top == "p" {
                        popTo(stack.count - 1)
                    }
                }

                let element = Element(tag: tagName, attributes: attributes)
                if selfClosing || voidTags.contains(tagName) {
                    stack[stack.count - 1].children.append(.element(element))
                    continue
                }

                // Raw-text elements (<script>, <style>) consume verbatim until their close tag.
                if rawTextTags.contains(tagName) {
                    let closeToken = "</\(tagName)"
                    if let closeRange = html[index...].range(of: closeToken, options: .caseInsensitive) {
                        var afterClose = closeRange.upperBound
                        if let gt = html[afterClose...].firstIndex(of: ">") {
                            afterClose = html.index(after: gt)
                        } else {
                            afterClose = html.endIndex
                        }
                        index = afterClose
                    } else {
                        index = html.endIndex
                    }
                    stack[stack.count - 1].children.append(.element(element))
                    continue
                }

                stack.append(element)
            }

            popTo(1)
            return stack[0]
        }

        private static func parseAttributes(
            in html: String, from start: String.Index
        ) -> (attributes: [String: String], selfClosing: Bool, nextIndex: String.Index) {
            var attributes: [String: String] = [:]
            var cursor = start

            while cursor < html.endIndex {
                while cursor < html.endIndex, html[cursor].isWhitespace {
                    cursor = html.index(after: cursor)
                }
                guard cursor < html.endIndex else { break }
                let ch = html[cursor]
                if ch == ">" {
                    return (attributes, false, html.index(after: cursor))
                }
                if ch == "/" {
                    let peek = html.index(after: cursor)
                    if peek < html.endIndex, html[peek] == ">" {
                        return (attributes, true, html.index(after: peek))
                    }
                    cursor = peek
                    continue
                }

                let nameStart = cursor
                while cursor < html.endIndex {
                    let c = html[cursor]
                    if c.isWhitespace || c == "=" || c == ">" || c == "/" { break }
                    cursor = html.index(after: cursor)
                }
                let attrName = html[nameStart..<cursor].lowercased()
                if attrName.isEmpty {
                    cursor = html.index(after: cursor)
                    continue
                }

                while cursor < html.endIndex, html[cursor].isWhitespace {
                    cursor = html.index(after: cursor)
                }
                if cursor < html.endIndex, html[cursor] == "=" {
                    cursor = html.index(after: cursor)
                    while cursor < html.endIndex, html[cursor].isWhitespace {
                        cursor = html.index(after: cursor)
                    }
                    var value = ""
                    if cursor < html.endIndex, html[cursor] == "\"" || html[cursor] == "'" {
                        let quote = html[cursor]
                        cursor = html.index(after: cursor)
                        let valStart = cursor
                        while cursor < html.endIndex, html[cursor] != quote {
                            cursor = html.index(after: cursor)
                        }
                        value = decodeEntities(String(html[valStart..<cursor]))
                        if cursor < html.endIndex {
                            cursor = html.index(after: cursor)
                        }
                    } else {
                        let valStart = cursor
                        while cursor < html.endIndex {
                            let c = html[cursor]
                            if c.isWhitespace || c == ">" { break }
                            if c == "/" {
                                let peek = html.index(after: cursor)
                                if peek < html.endIndex, html[peek] == ">" { break }
                            }
                            cursor = html.index(after: cursor)
                        }
                        value = decodeEntities(String(html[valStart..<cursor]))
                    }
                    if attributes[attrName] == nil {
                        attributes[attrName] = value
                    }
                } else {
                    if attributes[attrName] == nil {
                        attributes[attrName] = ""
                    }
                }
            }
            return (attributes, false, cursor)
        }

        private static func isASCIIAlpha(_ ch: Character) -> Bool {
            guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return false }
            return (scalar.value >= 65 && scalar.value <= 90) || (scalar.value >= 97 && scalar.value <= 122)
        }

        private static func isTagNameChar(_ ch: Character) -> Bool {
            guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return false }
            let v = scalar.value
            return (v >= 65 && v <= 90) || (v >= 97 && v <= 122) || (v >= 48 && v <= 57) || v == 45 || v == 95
                || v == 58
        }
    }

    // MARK: - Form-to-Question Extraction

    private struct Builder {
        private struct Option {
            let value: String
            let label: String
            let isChecked: Bool
        }

        private struct Field {
            let name: String
            let kind: ChatQuestion.FieldKind
            var ownLabel: String?
            var placeholder: String?
            var options: [Option] = []
            var isRequired = false
            var isNumeric = false
            var minValue: Double?
            var maxValue: Double?
            var pattern: String?
        }

        private enum Block {
            case text(String, heading: Bool)
            case other
            case field(Int)
        }

        private struct Section {
            var title: String?
            var blocks: [Block] = []
        }

        private let root: Element
        private var labelFor: [String: String] = [:]
        private var consumedForTargets: Set<String> = []
        private var sections: [Section] = [Section()]
        private var currentSection = 0
        private var fields: [Field] = []
        private var groups: [String: Int] = [:]
        private var looseText = ""

        init(root: Element) {
            self.root = root
        }

        mutating func build() -> Parsed {
            var controlIDs: Set<String> = []
            collectControlIDs(root, into: &controlIDs)
            collectLabelFor(root, controlIDs: controlIDs)

            walkChildren(root, wrappingLabel: nil)
            flushLoose()

            var questions: [ChatQuestion] = []
            var optionLabels: [String: [String: String]] = [:]

            for section in sections {
                let fieldCount = section.blocks.reduce(0) { count, block in
                    if case .field = block { return count + 1 }
                    return count
                }
                for (blockIndex, block) in section.blocks.enumerated() {
                    guard case .field(let fieldIndex) = block else { continue }
                    let field = fields[fieldIndex]
                    let caption = precedingCaption(before: blockIndex, in: section.blocks)
                    let sectionTitle = nonEmpty(section.title)
                    let isMultiSelect = field.kind == .checkbox || field.kind == .selectMultiple
                    let singleCheckboxPrompt =
                        isMultiSelect && field.options.count == 1 ? nonEmpty(field.options[0].label) : nil

                    let prompt: String
                    if let own = nonEmpty(field.ownLabel) {
                        prompt = own
                    } else if let caption {
                        prompt = caption
                    } else if fieldCount > 1, let checkboxPrompt = singleCheckboxPrompt {
                        prompt = checkboxPrompt
                    } else if let sectionTitle {
                        prompt = sectionTitle
                    } else if let checkboxPrompt = singleCheckboxPrompt {
                        prompt = checkboxPrompt
                    } else if let placeholder = nonEmpty(field.placeholder) {
                        prompt = placeholder
                    } else {
                        prompt = humanize(field.name)
                    }

                    let header = (sectionTitle != nil && sectionTitle != prompt) ? sectionTitle : nil
                    let chatOptions = field.options.map { ChatQuestion.Option(label: $0.label, value: $0.value) }
                    let recommendedIndex: Int? =
                        (field.kind == .radio || field.kind == .select) ? field.options.lastIndex(where: \.isChecked) : nil

                    questions.append(
                        ChatQuestion(
                            id: field.name,
                            header: header,
                            text: prompt,
                            options: chatOptions,
                            isMultiSelect: isMultiSelect,
                            fieldKind: field.kind,
                            recommendedIndex: recommendedIndex,
                            isRequired: field.isRequired,
                            isNumeric: field.isNumeric,
                            minValue: field.minValue,
                            maxValue: field.maxValue,
                            pattern: field.pattern
                        ))

                    if !field.options.isEmpty {
                        var map: [String: String] = [:]
                        for option in field.options where map[option.value] == nil {
                            map[option.value] = option.label
                        }
                        optionLabels[field.name] = map
                    }
                }
            }

            if questions.isEmpty, let fallback = fallbackPrompt() {
                questions = [ChatQuestion(text: fallback)]
            }

            return Parsed(questions: questions, optionLabels: optionLabels)
        }

        private func precedingCaption(before blockIndex: Int, in blocks: [Block]) -> String? {
            var idx = blockIndex - 1
            while idx >= 0 {
                switch blocks[idx] {
                case .text(let text, _):
                    return nonEmpty(text)
                case .other:
                    idx -= 1
                case .field:
                    return nil
                }
            }
            return nil
        }

        private func fallbackPrompt() -> String? {
            for section in sections {
                if let title = nonEmpty(section.title) { return title }
            }
            for section in sections {
                for block in section.blocks {
                    if case .text(let text, heading: true) = block, let value = nonEmpty(text) {
                        return value
                    }
                }
            }
            for section in sections {
                for block in section.blocks {
                    if case .text(let text, heading: false) = block, let value = nonEmpty(text) {
                        return value
                    }
                }
            }
            return nonEmpty(extractText(root, excludingControls: true))
        }

        private mutating func flushLoose() {
            let trimmed = collapseWhitespace(looseText)
            looseText = ""
            if !trimmed.isEmpty {
                sections[currentSection].blocks.append(.text(trimmed, heading: false))
            }
        }

        private mutating func startSection(title: String?) {
            flushLoose()
            if sections[currentSection].title == nil && sections[currentSection].blocks.isEmpty {
                sections[currentSection].title = nonEmpty(title)
            } else {
                sections.append(Section(title: nonEmpty(title)))
                currentSection = sections.count - 1
            }
        }

        private mutating func walkChildren(_ element: Element, wrappingLabel: String?) {
            for child in element.children {
                walk(child, wrappingLabel: wrappingLabel)
            }
        }

        private mutating func walk(_ node: Node, wrappingLabel: String?) {
            switch node {
            case .text(let text):
                if wrappingLabel == nil {
                    looseText.append(text)
                }
            case .element(let el):
                let tag = el.tag
                if skippedTags.contains(tag) { return }

                switch tag {
                case "br":
                    if wrappingLabel == nil {
                        looseText.append(" ")
                    }
                case "hr":
                    flushLoose()
                    sections[currentSection].blocks.append(.other)
                case "fieldset":
                    let legend = directLegend(in: el)
                    startSection(title: legend)
                    for child in el.children {
                        if case .element(let sub) = child, sub.tag == "legend" { continue }
                        walk(child, wrappingLabel: nil)
                    }
                    startSection(title: nil)
                case "booldeck":
                    flushLoose()
                    walkBoolDeck(el)
                case "label":
                    if containsControl(el) {
                        flushLoose()
                        let labelText = nonEmpty(extractText(el, excludingControls: true))
                        walkChildren(el, wrappingLabel: labelText ?? wrappingLabel)
                    } else if let target = nonEmpty(el.attribute("for")), labelFor[target] != nil,
                        consumedForTargets.insert(target).inserted
                    {
                        return
                    } else if wrappingLabel == nil {
                        looseText.append(extractText(el, excludingControls: true))
                    }
                case "input":
                    flushLoose()
                    handleInput(el, wrappingLabel: wrappingLabel)
                case "select":
                    flushLoose()
                    handleSelect(el, wrappingLabel: wrappingLabel)
                case "textarea":
                    flushLoose()
                    handleTextArea(el, wrappingLabel: wrappingLabel)
                case _ where headingTags.contains(tag):
                    flushLoose()
                    if containsControl(el) {
                        walkChildren(el, wrappingLabel: wrappingLabel)
                    } else if let text = nonEmpty(extractText(el, excludingControls: true)) {
                        sections[currentSection].blocks.append(.text(text, heading: true))
                    }
                case _ where paragraphTags.contains(tag):
                    flushLoose()
                    if containsControl(el) {
                        walkChildren(el, wrappingLabel: wrappingLabel)
                    } else if let text = nonEmpty(extractText(el, excludingControls: true)) {
                        sections[currentSection].blocks.append(.text(text, heading: false))
                    }
                case "ul", "ol", "table":
                    flushLoose()
                    if containsControl(el) {
                        walkChildren(el, wrappingLabel: wrappingLabel)
                    } else {
                        sections[currentSection].blocks.append(.other)
                    }
                case _ where blockContainerTags.contains(tag):
                    flushLoose()
                    walkChildren(el, wrappingLabel: wrappingLabel)
                    flushLoose()
                default:
                    if containsControl(el) {
                        walkChildren(el, wrappingLabel: wrappingLabel)
                    } else if wrappingLabel == nil {
                        looseText.append(extractText(el, excludingControls: true))
                    }
                }
            }
        }

        private mutating func handleInput(_ el: Element, wrappingLabel: String?) {
            let type = (el.attribute("type") ?? "text").lowercased()
            guard !ignoredInputTypes.contains(type) else { return }
            guard let name = nonEmpty(el.attribute("name")) else { return }

            let disabled = el.hasAttribute("disabled")
            let idLabel = nonEmpty(el.attribute("id")).flatMap { labelFor[$0] }
            let directLabel =
                nonEmpty(wrappingLabel) ?? nonEmpty(idLabel) ?? nonEmpty(el.attribute("aria-label"))
                ?? nonEmpty(el.attribute("title"))

            let isRequired = el.hasAttribute("required")

            if type == "radio" || type == "checkbox" {
                guard !disabled else { return }
                let value = el.attribute("value") ?? "on"
                let optionLabel = directLabel ?? value
                let option = Option(value: value, label: optionLabel, isChecked: el.hasAttribute("checked"))
                let groupKey = "\(type)\0\(name)"
                if let existing = groups[groupKey] {
                    fields[existing].options.append(option)
                    if isRequired { fields[existing].isRequired = true }
                } else {
                    let kind: ChatQuestion.FieldKind = type == "radio" ? .radio : .checkbox
                    let field = Field(
                        name: name, kind: kind, ownLabel: nil, placeholder: nil, options: [option],
                        isRequired: isRequired)
                    let index = fields.count
                    fields.append(field)
                    groups[groupKey] = index
                    sections[currentSection].blocks.append(.field(index))
                }
            } else {
                let isNumeric = type == "number" || type == "range"
                let minValue = isNumeric ? el.attribute("min").flatMap(PiQuestionAnswer.parseNumber) : nil
                let maxValue = isNumeric ? el.attribute("max").flatMap(PiQuestionAnswer.parseNumber) : nil
                let field = Field(
                    name: name, kind: .text, ownLabel: directLabel,
                    placeholder: nonEmpty(el.attribute("placeholder")), options: [],
                    isRequired: isRequired, isNumeric: isNumeric, minValue: minValue, maxValue: maxValue,
                    pattern: nonEmpty(el.attribute("pattern")))
                let index = fields.count
                fields.append(field)
                sections[currentSection].blocks.append(.field(index))
            }
        }

        private mutating func handleSelect(_ el: Element, wrappingLabel: String?) {
            guard let name = nonEmpty(el.attribute("name")) else { return }
            let idLabel = nonEmpty(el.attribute("id")).flatMap { labelFor[$0] }
            let ownLabel =
                nonEmpty(wrappingLabel) ?? nonEmpty(idLabel) ?? nonEmpty(el.attribute("aria-label"))
                ?? nonEmpty(el.attribute("title"))

            var options: [Option] = []
            collectSelectOptions(el, parentDisabled: el.hasAttribute("disabled"), into: &options)

            let kind: ChatQuestion.FieldKind = el.hasAttribute("multiple") ? .selectMultiple : .select
            let field = Field(
                name: name, kind: kind, ownLabel: ownLabel, placeholder: nil, options: options,
                isRequired: el.hasAttribute("required"))
            let index = fields.count
            fields.append(field)
            sections[currentSection].blocks.append(.field(index))
        }

        private func collectSelectOptions(_ element: Element, parentDisabled: Bool, into options: inout [Option]) {
            for child in element.children {
                guard case .element(let el) = child else { continue }
                if el.tag == "optgroup" {
                    collectSelectOptions(
                        el, parentDisabled: parentDisabled || el.hasAttribute("disabled"), into: &options)
                } else if el.tag == "option" {
                    guard !parentDisabled, !el.hasAttribute("disabled") else { continue }
                    let label =
                        nonEmpty(extractText(el, excludingControls: false)) ?? nonEmpty(el.attribute("label"))
                        ?? el.attribute("value") ?? ""
                    let value = el.attribute("value") ?? label
                    guard !label.isEmpty || !value.isEmpty else { continue }
                    options.append(
                        Option(
                            value: value, label: label.isEmpty ? value : label,
                            isChecked: el.hasAttribute("selected")))
                }
            }
        }

        private mutating func handleTextArea(_ el: Element, wrappingLabel: String?) {
            guard let name = nonEmpty(el.attribute("name")) else { return }
            let idLabel = nonEmpty(el.attribute("id")).flatMap { labelFor[$0] }
            let ownLabel =
                nonEmpty(wrappingLabel) ?? nonEmpty(idLabel) ?? nonEmpty(el.attribute("aria-label"))
                ?? nonEmpty(el.attribute("title"))
            let field = Field(
                name: name, kind: .text, ownLabel: ownLabel,
                placeholder: nonEmpty(el.attribute("placeholder")), options: [],
                isRequired: el.hasAttribute("required"))
            let index = fields.count
            fields.append(field)
            sections[currentSection].blocks.append(.field(index))
        }

        private mutating func walkBoolDeck(_ deck: Element) {
            let deckYes = nonEmpty(deck.attribute("yes")) ?? "Yes"
            let deckNo = nonEmpty(deck.attribute("no")) ?? "No"
            var cards: [Element] = []
            collectCards(deck, into: &cards)
            for card in cards {
                guard let name = nonEmpty(card.attribute("name")) else { continue }
                let yes = nonEmpty(card.attribute("yes")) ?? deckYes
                let no = nonEmpty(card.attribute("no")) ?? deckNo
                let question = cardPrompt(card) ?? humanize(name)
                let field = Field(
                    name: name,
                    kind: .boolDeck,
                    ownLabel: question,
                    placeholder: nil,
                    options: [
                        Option(value: "true", label: yes, isChecked: false),
                        Option(value: "false", label: no, isChecked: false),
                    ])
                let index = fields.count
                fields.append(field)
                sections[currentSection].blocks.append(.field(index))
            }
        }

        private func collectCards(_ element: Element, into cards: inout [Element]) {
            for child in element.children {
                guard case .element(let el) = child else { continue }
                if el.tag == "card" {
                    cards.append(el)
                } else {
                    collectCards(el, into: &cards)
                }
            }
        }

        private func cardPrompt(_ card: Element) -> String? {
            if let text = nonEmpty(extractCardText(card)) { return text }
            return firstMediaAlt(in: card)
        }

        private func extractCardText(_ element: Element) -> String {
            var parts: [String] = []
            for child in element.children {
                switch child {
                case .text(let text):
                    parts.append(text)
                case .element(let el):
                    if skippedTags.contains(el.tag) || el.tag == "pre" || el.tag == "svg" || el.tag == "img" {
                        continue
                    }
                    if el.tag == "br" {
                        parts.append(" ")
                    } else {
                        parts.append(extractCardText(el))
                    }
                }
            }
            return collapseWhitespace(parts.joined(separator: " "))
        }

        private func firstMediaAlt(in element: Element) -> String? {
            for child in element.children {
                guard case .element(let el) = child else { continue }
                if el.tag == "img", let alt = nonEmpty(el.attribute("alt")) {
                    return alt
                }
                if el.tag == "svg" {
                    if let aria = nonEmpty(el.attribute("aria-label")) { return aria }
                    if let title = firstElement(named: "title", in: el),
                        let text = nonEmpty(extractText(title, excludingControls: false))
                    {
                        return text
                    }
                }
                if let nested = firstMediaAlt(in: el) { return nested }
            }
            return nil
        }

        private func collectControlIDs(_ element: Element, into ids: inout Set<String>) {
            for child in element.children {
                guard case .element(let el) = child else { continue }
                if skippedTags.contains(el.tag) { continue }
                if controlTags.contains(el.tag) {
                    if el.tag == "input",
                        ignoredInputTypes.contains((el.attribute("type") ?? "text").lowercased())
                    {
                        continue
                    }
                    if let id = nonEmpty(el.attribute("id")) {
                        ids.insert(id)
                    }
                }
                collectControlIDs(el, into: &ids)
            }
        }

        private mutating func collectLabelFor(_ element: Element, controlIDs: Set<String>) {
            for child in element.children {
                guard case .element(let el) = child else { continue }
                if skippedTags.contains(el.tag) { continue }
                if el.tag == "label", !containsControl(el),
                    let target = nonEmpty(el.attribute("for")), controlIDs.contains(target),
                    labelFor[target] == nil,
                    let text = nonEmpty(extractText(el, excludingControls: true))
                {
                    labelFor[target] = text
                    continue
                }
                collectLabelFor(el, controlIDs: controlIDs)
            }
        }

        private func directLegend(in fieldset: Element) -> String? {
            for child in fieldset.children {
                if case .element(let el) = child, el.tag == "legend" {
                    return nonEmpty(extractText(el, excludingControls: true))
                }
            }
            return nil
        }

        private func containsControl(_ element: Element) -> Bool {
            for child in element.children {
                guard case .element(let el) = child else { continue }
                if skippedTags.contains(el.tag) { continue }
                if controlTags.contains(el.tag) {
                    if el.tag != "input"
                        || !ignoredInputTypes.contains((el.attribute("type") ?? "text").lowercased())
                    {
                        return true
                    }
                }
                if containsControl(el) { return true }
            }
            return false
        }

        private func extractText(_ element: Element, excludingControls: Bool) -> String {
            var buffer = ""
            func append(_ node: Node) {
                switch node {
                case .text(let text):
                    buffer.append(text)
                case .element(let el):
                    if skippedTags.contains(el.tag) { return }
                    if excludingControls && controlTags.contains(el.tag) { return }
                    if el.tag == "br" {
                        buffer.append(" ")
                        return
                    }
                    let isBlock = blockContainerTags.contains(el.tag) || paragraphTags.contains(el.tag)
                        || headingTags.contains(el.tag)
                    if isBlock { buffer.append(" ") }
                    for child in el.children { append(child) }
                    if isBlock { buffer.append(" ") }
                }
            }
            for child in element.children { append(child) }
            return collapseWhitespace(buffer)
        }
    }

    // MARK: - Text & Entity Helpers

    private static func nonEmpty(_ text: String?) -> String? {
        guard let text else { return nil }
        let collapsed = collapseWhitespace(text)
        return collapsed.isEmpty ? nil : collapsed
    }

    private static func humanize(_ name: String) -> String {
        let spaced = name.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
        return collapseWhitespace(spaced)
    }

    private static func collapseWhitespace(_ text: String) -> String {
        var result = ""
        var inSpace = true
        for ch in text {
            if ch.isWhitespace || ch == "\u{00A0}" {
                if !inSpace {
                    result.append(" ")
                    inSpace = true
                }
            } else {
                result.append(ch)
                inSpace = false
            }
        }
        if result.last == " " {
            result.removeLast()
        }
        return result
    }

    private static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = ""
        result.reserveCapacity(text.count)
        var index = text.startIndex
        while index < text.endIndex {
            guard let amp = text[index...].firstIndex(of: "&") else {
                result.append(contentsOf: text[index...])
                break
            }
            result.append(contentsOf: text[index..<amp])
            let afterAmp = text.index(after: amp)
            if let semi = text[afterAmp...].firstIndex(of: ";"),
                text.distance(from: afterAmp, to: semi) <= 12,
                let decoded = decodeEntity(text[afterAmp..<semi])
            {
                result.append(decoded)
                index = text.index(after: semi)
            } else {
                result.append("&")
                index = afterAmp
            }
        }
        return result
    }

    private static func decodeEntity(_ body: Substring) -> String? {
        if body.hasPrefix("#") {
            let digits = body.dropFirst()
            let codePoint: UInt32?
            if digits.hasPrefix("x") || digits.hasPrefix("X") {
                codePoint = UInt32(digits.dropFirst(), radix: 16)
            } else {
                codePoint = UInt32(digits, radix: 10)
            }
            guard let codePoint, let scalar = Unicode.Scalar(codePoint) else { return nil }
            return String(scalar)
        }
        switch body {
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos": return "'"
        case "nbsp": return " "
        case "mdash": return "—"
        case "ndash": return "–"
        case "hellip": return "…"
        case "lsquo": return "‘"
        case "rsquo": return "’"
        case "ldquo": return "“"
        case "rdquo": return "”"
        default: return nil
        }
    }
}

extension PiTranscriptReducer {
    package static func formQuestions(in html: String) -> [ChatQuestion] {
        PiHTMLForm.parse(html).questions
    }
}
