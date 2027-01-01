import Foundation

/// Every line of one Claude Code transcript folded so far, keyed so the
/// order lines arrive in never matters.
///
/// The follower feeds a tail window first and older pages later, and may
/// re-feed lines after a rewrite. Records are keyed by `uuid` and metadata
/// is last-wins by byte offset, so appending, prepending and re-feeding all
/// converge on the state one read of the whole file would give. Relations
/// between records (children, message groups, tool results) are derived per
/// projection instead, because compaction relinking rewrites parents and an
/// older page can land anywhere in them.
package struct ClaudeTranscriptIndex: Sendable {
    package init() {}

    /// Chain records by `uuid`. When a uuid occurs twice, the later line
    /// wins, as in the SDK reader.
    package private(set) var records: [String: ClaudeRecord] = [:]
    /// Chain records kept in ascending `byteOffset` order so `recordsByPosition`
    /// is O(1) on every streaming projection instead of O(R log R).
    private var orderedRecords: [ClaudeRecord] = []
    /// Queue operations by byte offset.
    package private(set) var queueOperations: [UInt64: QueueOperation] = [:]
    package private(set) var frameLinksByURL: [String: FrameLink] = [:]
    package private(set) var startedToolUseIDs: Set<String> = []
    package private(set) var unknownRecordTypes: Set<String> = []

    private var customTitle = Latest<String>()
    private var aiTitle = Latest<String>()
    private var summaryTitle = Latest<String>()
    private var lastPromptValue = Latest<String>()
    private var permissionModeValue = Latest<String>()
    private var modelValue = Latest<String>()
    /// The newest model reply's effort, nil when that reply records none.
    private var effortValue = Latest<String?>()
    private var relocatedCwd = Latest<String>()
    private var continuedIn = Latest<String>()
    private var frameLinkCount = Latest<Int>()
    /// Where the newest assistant record of the session itself starts.
    private var lastAssistantOffset: UInt64?
    /// Offsets rather than counts, so a line fed twice counts once.
    private var invalidOffsets: Set<UInt64> = []
    private var oversizedOffsets: Set<UInt64> = []

    package struct QueueOperation: Sendable, Equatable {
        package var offset: UInt64
        package var operation: String
        package var userText: ChatParsedText<ClaudeUserText>?
        package var timestamp: String?

        package init(offset: UInt64, operation: String, content: String? = nil, timestamp: String? = nil) {
            self.offset = offset
            self.operation = operation
            userText = content.map(ChatParsedText.init)
            self.timestamp = timestamp
        }
    }

    package struct FrameLink: Sendable, Equatable {
        package var offset: UInt64
        package var url: String
        package var title: String?
        package var path: String?
        package var timestamp: String?

        package init(offset: UInt64, url: String, title: String? = nil, path: String? = nil, timestamp: String? = nil) {
            self.offset = offset
            self.url = url
            self.title = title
            self.path = path
            self.timestamp = timestamp
        }
    }

    /// `system` subtypes this adapter knows, including the ones the CLI's
    /// own renderer handles (`zm`); others are reported.
    package static let knownSystemSubtypes: Set<String> = [
        "turn_duration", "compact_boundary", "local_command", "away_summary", "informational",
        "scheduled_task_fire", "model_refusal_fallback", "model_fallback", "model_consent_fallback",
        "agents_killed", "memory_saved", "api_error", "permission_retry", "stop_hook_summary",
    ]

    package mutating func apply(_ lines: [ChatLine]) {
        guard !lines.isEmpty else { return }
        let decoder = JSONDecoder()
        var added: [ClaudeRecord] = []
        added.reserveCapacity(lines.count)
        var replacedUUIDs: Set<String> = []

        for line in lines {
            guard !line.isTruncated else {
                oversizedOffsets.insert(line.offset)
                continue
            }
            switch ClaudeLine.decode(line, using: decoder) {
            case .invalid:
                invalidOffsets.insert(line.offset)
            case .record(let record):
                if let existing = records[record.uuid] {
                    if existing.byteOffset > record.byteOffset { continue }
                    if existing.byteOffset == record.byteOffset, record.isShortened, !existing.isShortened { continue }
                    replacedUUIDs.insert(record.uuid)
                }
                records[record.uuid] = record
                added.append(record)
                noteRecord(record)
            case .metadata(let metadata):
                fold(metadata, at: line.offset)
            }
        }

        guard !added.isEmpty else { return }

        if !replacedUUIDs.isEmpty {
            orderedRecords.removeAll { replacedUUIDs.contains($0.uuid) }
            var seen: Set<String> = []
            seen.reserveCapacity(replacedUUIDs.count)
            var deduped: [ClaudeRecord] = []
            deduped.reserveCapacity(added.count)
            for record in added.reversed() {
                if !replacedUUIDs.contains(record.uuid) || seen.insert(record.uuid).inserted {
                    deduped.append(record)
                }
            }
            deduped.reverse()
            added = deduped
        }

        mergeOrderedRecords(added)
    }

    private mutating func noteRecord(_ record: ClaudeRecord) {
        if record.kind == .assistant, !record.isSidechain {
            lastAssistantOffset = max(lastAssistantOffset ?? 0, record.byteOffset)
            if record.teamName == nil, let model = record.model, !model.isEmpty, model != "<synthetic>" {
                modelValue.offer(model, at: record.byteOffset)
                effortValue.offer(record.effort.flatMap { $0.isEmpty ? nil : $0 }, at: record.byteOffset)
            }
        }
        switch record.kind {
        case .unknown(let type):
            unknownRecordTypes.insert(type)
        case .system(let subtype) where !Self.knownSystemSubtypes.contains(subtype):
            unknownRecordTypes.insert("system/\(subtype)")
        default:
            break
        }
    }

    private mutating func fold(_ metadata: ClaudeMetadata, at offset: UInt64) {
        switch metadata {
        case .customTitle(let title): customTitle.offer(title, at: offset)
        case .aiTitle(let title): aiTitle.offer(title, at: offset)
        case .summary(let title): summaryTitle.offer(title, at: offset)
        case .lastPrompt(let prompt): lastPromptValue.offer(prompt, at: offset)
        case .permissionMode(let mode): permissionModeValue.offer(mode, at: offset)
        case .relocated(let cwd): relocatedCwd.offer(cwd, at: offset)
        case .continuedIn(let sessionID): continuedIn.offer(sessionID, at: offset)
        case .queueOperation(let operation, let content, let timestamp):
            queueOperations[offset] = QueueOperation(
                offset: offset, operation: operation, content: content, timestamp: timestamp)
        case .frameLink(let url, let title, let path, let count, let timestamp):
            if let count {
                frameLinkCount.offer(count, at: offset)
            }
            if let existing = frameLinksByURL[url], existing.offset > offset {
                break
            }
            frameLinksByURL[url] = FrameLink(
                offset: offset, url: url, title: title, path: path, timestamp: timestamp)
        case .frameLinkCount(let count, _):
            frameLinkCount.offer(count, at: offset)
        case .callStarted(let toolUseID):
            startedToolUseIDs.insert(toolUseID)
        case .other(let type):
            if !ClaudeMetadata.knownTypes.contains(type) {
                unknownRecordTypes.insert(type)
            }
        }
    }

    /// `custom-title` over `ai-title` over the legacy `summary`.
    package var title: String? { customTitle.value ?? aiTitle.value ?? summaryTitle.value }

    package var lastPrompt: String? { lastPromptValue.value }

    package var permissionMode: String? { permissionModeValue.value }

    /// The model of the session's newest assistant reply.
    package var model: String? { modelValue.value }

    /// The effort of the session's newest model reply.
    package var effort: String? { effortValue.value ?? nil }

    package var expectedFrameLinkCount: Int? { frameLinkCount.value }

    /// The newest `relocated` and `continued-in`. A hand-off the session
    /// wrote assistant messages after is history, not where the
    /// conversation went (docs/research/claude-code-transcript-format.md,
    /// "Location").
    package var links: ChatTranscriptLinks {
        var continuedInSessionID = continuedIn.value
        if let lastAssistantOffset, lastAssistantOffset > continuedIn.offset {
            continuedInSessionID = nil
        }
        return ChatTranscriptLinks(relocatedCwd: relocatedCwd.value, continuedInSessionID: continuedInSessionID)
    }

    package var diagnostics: ChatTranscriptDiagnostics {
        ChatTranscriptDiagnostics(
            invalidLines: invalidOffsets.count, oversizedLines: oversizedOffsets.count,
            unknownRecordTypes: unknownRecordTypes)
    }

    /// Chain records in file order.
    package var recordsByPosition: [ClaudeRecord] {
        orderedRecords
    }

    private mutating func mergeOrderedRecords(_ incoming: [ClaudeRecord]) {
        var batch = incoming
        var isSorted = true
        for index in 1..<batch.count where batch[index - 1].byteOffset > batch[index].byteOffset {
            isSorted = false
            break
        }
        if !isSorted {
            batch.sort { $0.byteOffset < $1.byteOffset }
        }
        if orderedRecords.isEmpty {
            orderedRecords = batch
            return
        }
        if let existingLast = orderedRecords.last, let batchFirst = batch.first,
            existingLast.byteOffset <= batchFirst.byteOffset
        {
            orderedRecords.append(contentsOf: batch)
            return
        }
        if let batchLast = batch.last, let existingFirst = orderedRecords.first,
            batchLast.byteOffset < existingFirst.byteOffset
        {
            var combined: [ClaudeRecord] = []
            combined.reserveCapacity(batch.count + orderedRecords.count)
            combined.append(contentsOf: batch)
            combined.append(contentsOf: orderedRecords)
            orderedRecords = combined
            return
        }
        var merged: [ClaudeRecord] = []
        merged.reserveCapacity(orderedRecords.count + batch.count)
        var existingIndex = 0
        var batchIndex = 0
        while existingIndex < orderedRecords.count && batchIndex < batch.count {
            if orderedRecords[existingIndex].byteOffset <= batch[batchIndex].byteOffset {
                merged.append(orderedRecords[existingIndex])
                existingIndex += 1
            } else {
                merged.append(batch[batchIndex])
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
}

/// A value where the line furthest into the file wins.
private struct Latest<Value: Sendable & Equatable>: Sendable, Equatable {
    private(set) var value: Value?
    private(set) var offset: UInt64 = 0

    mutating func offer(_ candidate: Value, at candidateOffset: UInt64) {
        guard value == nil || candidateOffset >= offset else { return }
        value = candidate
        offset = candidateOffset
    }
}
