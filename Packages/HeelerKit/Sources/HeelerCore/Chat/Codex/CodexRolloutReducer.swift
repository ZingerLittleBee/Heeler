import Foundation
import os

/// Whether the adapter can read a rollout, decided by its first line
/// (docs/research/codex-rollout-format.md, "Dialect detection").
package enum CodexRolloutSupport: Equatable, Sendable {
    package enum Reason: String, Equatable, Sendable, Codable {
        /// Codex 0.30 or older: line 1 is `{id, instructions}`, not an envelope.
        case preEnvelope
        /// Line 1 is not a `session_meta` record.
        case noSessionMeta
        /// `history_mode` holds a value this adapter (and Codex) rejects.
        case unknownHistoryMode
    }

    /// The `session_meta` line has not arrived yet.
    case pending
    case supported(CodexRolloutDialect)
    case unsupported(Reason)
}

/// One decoded line, kept in place of its bytes: the transcript is rebuilt
/// from these, so a window never holds tool output in memory.
package struct CodexStoredLine: Equatable, Sendable {
    package var offset: UInt64
    package var length: Int
    package var ordinal: UInt64?
    package var outcome: CodexLineOutcome

    package var end: UInt64 { offset + UInt64(length) + 1 }

    package init(offset: UInt64, length: Int, ordinal: UInt64? = nil, outcome: CodexLineOutcome) {
        self.offset = offset
        self.length = length
        self.ordinal = ordinal
        self.outcome = outcome
    }
}

/// One rollout file's share of the conversation.
package struct CodexSegment: Equatable, Sendable {
    package var rolloutID: String
    /// The file, or nil for the live rollout.
    package var path: String?
    package var meta: CodexSessionMeta
    package var lines: [CodexStoredLine]
    /// For a base segment: ordinals from here on belong to the rollout that
    /// continues it.
    package var endOrdinalExclusive: UInt64?

    var reachesHead: Bool { lines.first?.offset == 0 }

    package init(rolloutID: String, path: String? = nil, meta: CodexSessionMeta, lines: [CodexStoredLine], endOrdinalExclusive: UInt64? = nil) {
        self.rolloutID = rolloutID
        self.path = path
        self.meta = meta
        self.lines = lines
        self.endOrdinalExclusive = endOrdinalExclusive
    }
}

/// A projection plus what tests need beyond the shared transcript.
package struct CodexProjection: Equatable, Sendable {
    package var transcript: ChatTranscript
    package var turns: [CodexTurnSummary]
    package var ordinals: CodexOrdinalDiagnostics

    package init(transcript: ChatTranscript, turns: [CodexTurnSummary], ordinals: CodexOrdinalDiagnostics) {
        self.transcript = transcript
        self.turns = turns
        self.ordinals = ordinals
    }
}

/// Turns a Codex rollout's lines into Chat entries.
///
/// The reducer keeps one decoded record per line and rebuilds the timeline
/// from them whenever lines arrive, so feeding a file in any batches, or a
/// tail first and older pages after, gives the same transcript as one pass.
/// Nothing is decoded until the `session_meta` line names the dialect:
/// lines that arrive earlier wait whole.
///
/// A reverted paginated rollout continues history kept in older files
/// (docs/research/codex-rollout-format.md, "Revert"). The reducer cannot
/// read files, so it names the base it needs in `pendingHistoryBase` and
/// takes that file's lines through
/// `setBaseSegment(rolloutID:path:lines:firstLine:)`, a page at a time from
/// the boundary back to the file's head.
package struct CodexRolloutReducer: ChatTranscriptReducer {
    /// Bumped when the normalization changes, so entries cached by an
    /// older build are dropped instead of mixed with new ones.
    package static let revision = 14

    package let rolloutID: String
    package private(set) var support: CodexRolloutSupport = .pending
    private var meta: CodexSessionMeta?
    /// Lines received while `support` is pending, in file order.
    private var undecided: [ChatLine] = []
    private var lines: [CodexStoredLine] = []
    /// Base segments, nearest first.
    private var bases: [CodexSegment] = []
    /// The rollout whose base could not be read, when one could not.
    private var unavailableBaseOf: String?
    private var liveDiagnostics = ChatTranscriptDiagnostics()
    private var baseDiagnostics = ChatTranscriptDiagnostics()
    /// Lazily populated on demand in `projection(_:)` and replaced with a fresh
    /// instance on every mutation so multi-chunk `append`/`prepend` batches
    /// coalesce into one `CodexPaginatedBuilder.build` while keeping strict
    /// value semantics.
    private var rebuildCache = RebuildCache()

    private struct BuiltState: Sendable {
        var timeline: CodexTimeline
        var ordinals: CodexOrdinalDiagnostics
    }

    private final class RebuildCache: Sendable {
        let storage = OSAllocatedUnfairLock<BuiltState?>(initialState: nil)
    }

    package init(rolloutID: String) {
        self.rolloutID = rolloutID
    }

    /// Names a rollout this reducer does not read, for Chat to explain.
    package var unsupportedFormat: String? {
        guard case .unsupported(let reason) = support else { return nil }
        return switch reason {
        case .preEnvelope: String(localized: "a rollout from Codex 0.30 or earlier")
        case .noSessionMeta: String(localized: "a rollout that does not start with its session record")
        case .unknownHistoryMode: String(localized: "a rollout with a history mode Chat does not know")
        }
    }

    package var dialect: CodexRolloutDialect? {
        if case .supported(let dialect) = support {
            return dialect
        }
        return nil
    }

    /// The base the lineage needs next: the oldest loaded segment until its
    /// head is reached, then that segment's base, until the chain ends or a
    /// base cannot be read.
    package var pendingHistoryBase: CodexHistoryBase? {
        guard dialect == .paginated, unavailableBaseOf == nil else { return nil }
        guard let oldest = bases.last else { return meta?.historyBase }
        guard !oldest.reachesHead else { return oldest.meta.historyBase }
        return (bases.dropLast().last?.meta ?? meta)?.historyBase
    }

    package var holdsHistoryBase: Bool { !bases.isEmpty }

    package func isInHistoryBase(_ id: ChatEntryID) -> Bool {
        bases.contains { id.rawValue.hasPrefix("codex/\($0.rolloutID)/") }
    }

    /// Reads the dialect from line 1 when a tail window does not include
    /// it. The first `session_meta` seen, here or at offset 0, wins.
    package mutating func setSessionMeta(_ line: ChatLine) {
        guard support == .pending else { return }
        adopt(line)
        rebuildCache = RebuildCache()
    }

    /// Lines already fed are ignored, so a caller may resend an overlap.
    package mutating func append(_ newLines: [ChatLine]) {
        let end = lines.last?.end ?? undecided.last?.end ?? 0
        receive(newLines.filter { $0.offset >= end }, atEnd: true)
    }

    package mutating func prepend(_ newLines: [ChatLine]) {
        let start = lines.first?.offset ?? undecided.first?.offset ?? .max
        receive(newLines.filter { $0.end <= start }, atEnd: false)
    }

    /// Supplies lines of the base named by `pendingHistoryBase`: a page that
    /// ends at `end_byte_offset`, then the pages before it, with the file's
    /// first line while a page does not start at the head. The boundary must
    /// fall exactly after a line whose ordinal is `end_ordinal_exclusive - 1`;
    /// otherwise, or when the lines are empty because the file is gone, the
    /// lineage stops there and the transcript shows that older history is
    /// unavailable.
    package mutating func setBaseSegment(
        rolloutID baseID: String, path: String, lines baseLines: [ChatLine], firstLine: ChatLine? = nil
    ) {
        guard let base = pendingHistoryBase, base.baseRolloutID == baseID else { return }
        if let oldest = bases.last, !oldest.reachesHead {
            prependToOldestBase(baseLines)
        } else if baseID != rolloutID, !bases.contains(where: { $0.rolloutID == baseID }),
            let segment = Self.baseSegment(base, rolloutID: baseID, path: path, lines: baseLines, firstLine: firstLine)
        {
            bases.append(segment)
            Self.foldDiagnostics(segment.lines, into: &baseDiagnostics)
        } else {
            unavailableBaseOf = bases.last?.rolloutID ?? rolloutID
        }
        rebuildCache = RebuildCache()
    }

    private mutating func prependToOldestBase(_ baseLines: [ChatLine]) {
        guard var oldest = bases.popLast() else { return }
        defer { bases.append(oldest) }
        let start = oldest.lines.first?.offset ?? 0
        let older = baseLines.filter { $0.end <= start }.sorted { $0.offset < $1.offset }
        guard older.last?.end == start else {
            unavailableBaseOf = oldest.rolloutID
            return
        }
        let context = CodexRecordDecoder.Context(dialect: .paginated, cwd: oldest.meta.cwd)
        let decoded = older.map { Self.decode($0, context: context) }
        Self.foldDiagnostics(decoded, into: &baseDiagnostics)
        oldest.lines = decoded + oldest.lines
    }

    package func transcript(_ context: ChatProjectionContext) -> ChatTranscript {
        projection(context).transcript
    }

    /// The call's output from its item, end event or response line, decoded
    /// whatever its size: the caller already bounded the line.
    package func output(of line: ChatLine, for tool: ChatToolActivity) -> ChatToolOutput? {
        guard let dialect else { return nil }
        var context = CodexRecordDecoder.Context(dialect: dialect, cwd: meta?.cwd)
        context.outputDecodeLimit = .max
        switch Self.decode(line, context: context).outcome.record {
        case .item(_, let item)?, .legacyItem(let item, _)?:
            guard case .tool(let snapshot) = item.content, snapshot.callID == tool.callID else { return nil }
            return .preview(snapshot.preview)
        case .callOutput(let output)?:
            return output.callID == tool.callID ? .preview(output.preview) : nil
        default:
            return nil
        }
    }

    package func projection(_ context: ChatProjectionContext) -> CodexProjection {
        let built = resolvedState()
        var timeline = built.timeline
        if context.windowStart > 0 {
            // Older history sits above lines the window has not loaded yet.
            timeline = Self.liveOnly(timeline, rolloutID: rolloutID)
        }
        let combinedDiagnostics = ChatTranscriptDiagnostics(
            invalidLines: liveDiagnostics.invalidLines + baseDiagnostics.invalidLines,
            oversizedLines: liveDiagnostics.oversizedLines + baseDiagnostics.oversizedLines,
            unknownRecordTypes: liveDiagnostics.unknownRecordTypes.union(baseDiagnostics.unknownRecordTypes))
        let output = CodexTimelineProjector.project(timeline, context: context, liveRolloutID: rolloutID)
        var transcript = ChatTranscript(
            entries: output.entries, needsOlderHistory: context.windowStart > 0 || pendingHistoryBase != nil,
            pendingRequests: output.pendingRequests, recordedPrompts: output.recordedPrompts,
            diagnostics: combinedDiagnostics, turns: output.chatTurns, precedingTurnEnd: output.precedingTurnEnd)
        transcript.model = timeline.model
        transcript.effort = timeline.effort
        transcript.artifacts = ChatArtifactMerger.merge(transcript: output.artifacts, earlier: [], directory: [])
        return CodexProjection(
            transcript: transcript, turns: output.turns, ordinals: built.ordinals)
    }

    // MARK: Lines

    private mutating func receive(_ newLines: [ChatLine], atEnd: Bool) {
        let newLines = newLines.sorted { $0.offset < $1.offset }
        guard !newLines.isEmpty else { return }
        if support == .pending, let head = newLines.first(where: { $0.offset == 0 }) {
            adopt(head)
        }
        switch support {
        case .pending:
            undecided = atEnd ? undecided + newLines : newLines + undecided
            return
        case .unsupported:
            return
        case .supported:
            let decoded = newLines.map(decode)
            Self.foldDiagnostics(decoded, into: &liveDiagnostics)
            lines = atEnd ? lines + decoded : decoded + lines
        }
        rebuildCache = RebuildCache()
    }

    /// Reads the dialect from a `session_meta` line and decodes whatever
    /// waited for it.
    private mutating func adopt(_ line: ChatLine) {
        let (support, meta) = Self.detect(line)
        self.support = support
        self.meta = meta
        if meta?.hasMalformedHistoryBase == true { unavailableBaseOf = rolloutID }
        let waiting = undecided
        undecided = []
        if case .supported = support {
            let decoded = waiting.map(decode)
            Self.foldDiagnostics(decoded, into: &liveDiagnostics)
            lines = decoded + lines
        }
    }

    private func decode(_ line: ChatLine) -> CodexStoredLine {
        guard let dialect else {
            return CodexStoredLine(offset: line.offset, length: line.length, ordinal: nil, outcome: .invalid)
        }
        return Self.decode(line, context: CodexRecordDecoder.Context(dialect: dialect, cwd: meta?.cwd))
    }

    private static func decode(_ line: ChatLine, context: CodexRecordDecoder.Context) -> CodexStoredLine {
        var classification = CodexLineClassifier.classify(line.data)
        if classification.kind == .unclassified, line.data.count > CodexLineClassifier.prefixLimit {
            classification = CodexLineClassifier.classify(line.data, limit: line.data.count)
        }
        var outcome = CodexRecordDecoder.decode(line, as: classification, in: context)
        if line.shortenedKeys != nil, let record = outcome.record {
            outcome.record = record.markingShortened
        }
        return CodexStoredLine(
            offset: line.offset, length: line.length, ordinal: classification.ordinal, outcome: outcome)
    }

    /// The dialect line 1 declares (docs/research/codex-rollout-format.md,
    /// "Dialect detection").
    package static func detect(_ line: ChatLine) -> (support: CodexRolloutSupport, meta: CodexSessionMeta?) {
        let data = line.isTruncated ? CodexJSONPrefix.repaired(line.data) : line.data
        guard let data, let first = try? JSONDecoder().decode(CodexFirstLine.self, from: data) else {
            return (.unsupported(.noSessionMeta), nil)
        }
        if first.isPreEnvelope {
            return (.unsupported(.preEnvelope), nil)
        }
        guard first.type == "session_meta", let meta = first.payload else {
            return (.unsupported(.noSessionMeta), nil)
        }
        guard !meta.hasMalformedHistoryMode else { return (.unsupported(.unknownHistoryMode), meta) }
        switch meta.historyMode {
        case CodexHistoryMode.paginated?:
            return (.supported(.paginated), meta)
        case CodexHistoryMode.legacy?:
            return (.supported(.legacy), meta)
        case nil:
            // `history_mode` follows the large base instructions, so a cut
            // line may have lost it; only paginated lines carry ordinals.
            if line.isTruncated, CodexLineClassifier.classify(line.data).ordinal != nil {
                return (.supported(.paginated), meta)
            }
            return (.supported(.legacy), meta)
        default:
            return (.unsupported(.unknownHistoryMode), meta)
        }
    }

    // MARK: Lineage

    /// A base file's last lines as a segment, or nil when they do not end
    /// exactly at the boundary the child recorded or are not from a paginated
    /// rollout.
    private static func baseSegment(
        _ base: CodexHistoryBase, rolloutID: String, path: String, lines: [ChatLine], firstLine: ChatLine?
    ) -> CodexSegment? {
        let within = lines.filter { $0.end <= base.endByteOffset }.sorted { $0.offset < $1.offset }
        guard base.endOrdinalExclusive > 0, within.last?.end == base.endByteOffset,
            let head = within.first(where: { $0.offset == 0 }) ?? firstLine, head.offset == 0
        else { return nil }
        guard case (.supported(.paginated), let meta?) = detect(head) else { return nil }
        let context = CodexRecordDecoder.Context(dialect: .paginated, cwd: meta.cwd)
        let stored = within.map { decode($0, context: context) }
        let lastOrdinal = stored.last { $0.outcome.isAccepted && $0.ordinal != nil }?.ordinal
        guard lastOrdinal == base.endOrdinalExclusive - 1 else { return nil }
        return CodexSegment(
            rolloutID: rolloutID, path: path, meta: meta, lines: stored, endOrdinalExclusive: base.endOrdinalExclusive)
    }

    /// The timeline without base segments' entries, for a window that has
    /// not reached the live file's head.
    private static func liveOnly(_ timeline: CodexTimeline, rolloutID: String) -> CodexTimeline {
        CodexTimeline(
            turns: timeline.turns.compactMap { turn in
                var turn = turn
                turn.entries.removeAll { $0.rolloutID != rolloutID }
                if turn.ending?.rolloutID != rolloutID {
                    turn.ending = nil
                }
                return turn.entries.isEmpty && turn.ending == nil ? nil : turn
            },
            model: timeline.model,
            effort: timeline.effort)
    }

    // MARK: Rebuild

    private static func foldDiagnostics(
        _ batch: [CodexStoredLine], into diagnostics: inout ChatTranscriptDiagnostics
    ) {
        for line in batch {
            if line.outcome.isInvalid {
                diagnostics.invalidLines += 1
            }
            if line.outcome.isOversized {
                diagnostics.oversizedLines += 1
            }
            if let type = line.outcome.unknownType {
                diagnostics.unknownRecordTypes.insert(type)
            }
        }
    }

    private func resolvedState() -> BuiltState {
        if let cached = rebuildCache.storage.withLock({ $0 }) {
            return cached
        }
        let computed = computeState()
        return rebuildCache.storage.withLock { slot in
            if let existing = slot { return existing }
            slot = computed
            return computed
        }
    }

    private func computeState() -> BuiltState {
        guard let dialect, let meta else {
            return BuiltState(timeline: CodexTimeline(), ordinals: CodexOrdinalDiagnostics())
        }
        let live = CodexSegment(rolloutID: rolloutID, path: nil, meta: meta, lines: lines)
        var timeline: CodexTimeline
        let ordinals: CodexOrdinalDiagnostics
        switch dialect {
        case .paginated:
            (timeline, ordinals) = CodexPaginatedBuilder.build(bases.reversed() + [live])
        case .legacy:
            timeline = CodexLegacyBuilder.build(live)
            ordinals = CodexOrdinalDiagnostics()
        }
        if let unavailableBaseOf {
            timeline.leading = [
                CodexTimelineEntry(
                    id: ChatEntryID("codex/\(unavailableBaseOf)/~history-unavailable"), sourceOffset: 0,
                    rolloutID: unavailableBaseOf, path: bases.last?.path,
                    content: .divider(ChatDivider(kind: .historyUnavailable)))
            ]
        }
        return BuiltState(timeline: timeline, ordinals: ordinals)
    }
}

private extension CodexRecord {
    var markingShortened: CodexRecord {
        switch self {
        case .item(let turnID, let item):
            return .item(turnID: turnID, item.markingShortened)
        case .legacyItem(let item, let placement):
            return .legacyItem(item.markingShortened, placement)
        case .callOutput(var output):
            output.preview?.isTruncated = true
            return .callOutput(output)
        case .toolCall(var call):
            if case .tool(var snapshot) = call.role {
                snapshot.preview?.isTruncated = true
                call.role = .tool(snapshot)
            }
            return .toolCall(call)
        default:
            return self
        }
    }
}

private extension CodexItem {
    var markingShortened: CodexItem {
        guard case .tool(var snapshot) = content else { return self }
        snapshot.preview?.isTruncated = true
        return CodexItem(id: id, content: .tool(snapshot))
    }
}
