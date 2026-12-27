import CoreGraphics
import Foundation
import HeelerCore

/// What the timeline is built from.
package struct ChatTimelineInput: Equatable, Sendable {
    package var entries: [ChatEntry]
    package var pending: [ChatPendingEcho]
    package var older: ChatOlderHistory
    /// Optional digest identifying `entries` (transcript revision + overlay
    /// state) so `@MainActor` `updateIfNeeded` skips O(N) entry comparisons
    /// when only signals or pending echoes changed.
    package var entriesRevision: Int?

    package init(
        entries: [ChatEntry] = [], pending: [ChatPendingEcho] = [], older: ChatOlderHistory = .reachedStart,
        entriesRevision: Int? = nil
    ) {
        self.entries = entries
        self.pending = pending
        self.older = older
        self.entriesRevision = entriesRevision
    }

    package static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.older == rhs.older, lhs.pending == rhs.pending, lhs.entries.count == rhs.entries.count else {
            return false
        }
        if let lRev = lhs.entriesRevision, let rRev = rhs.entriesRevision, lRev == rRev {
            return true
        }
        return lhs.entries == rhs.entries
    }
}

/// Turns entries into timeline rows off the main actor.
///
/// Parsing Markdown is the expensive part, so each row keeps what it was
/// built from: an unchanged entry keeps its row, revision and blocks, and an
/// entry whose text did not change keeps its blocks. Revisions come from one
/// counter, so a row that leaves and comes back can never match a height
/// measured for its earlier content.
package actor ChatRowBuilder {
    nonisolated let epoch = UUID()

    private enum Source: Equatable {
        case entry(ChatEntry.Content)
        case pending(ChatPendingEcho)
        case older(ChatOlderHistory)
    }

    private struct Memo {
        var source: Source
        var topSpacing: CGFloat
        var revision: Int
        var blocks: [ChatMarkdownBlock]
        var row: ChatRow
    }

    private var entryMemos: [ChatRowID: Memo] = [:]
    private var pendingMemos: [ChatRowID: Memo] = [:]
    private var olderMemo: Memo?
    private var cachedEntriesRevision: Int?

    package init() {}
    private var cachedEntryCount = 0
    private var cachedHasOlderRow = false
    private var cachedEntryRows: [ChatRow] = []
    private var lastRevision = 0

    package func rows(for input: ChatTimelineInput) -> [ChatRow] {
        let hasOlderRow = input.older != .reachedStart
        var rows: [ChatRow] = []
        rows.reserveCapacity(input.entries.count + input.pending.count + (hasOlderRow ? 1 : 0))

        if hasOlderRow {
            let source = Source.older(input.older)
            let spacing = Self.spacing(before: source, after: nil)
            let memo = buildMemo(id: .olderHistory, source: source, spacing: spacing, existing: olderMemo)
            olderMemo = memo
            rows.append(memo.row)
        } else {
            olderMemo = nil
        }

        if let revision = input.entriesRevision,
            revision == cachedEntriesRevision,
            input.entries.count == cachedEntryCount,
            hasOlderRow == cachedHasOlderRow
        {
            rows.append(contentsOf: cachedEntryRows)
        } else {
            var entryRows: [ChatRow] = []
            entryRows.reserveCapacity(input.entries.count)
            var seenEntryIDs = Set<ChatRowID>(minimumCapacity: input.entries.count)
            var previousContent = rows.last?.content

            for entry in input.entries {
                let id = ChatRowID.entry(entry.id)
                guard seenEntryIDs.insert(id).inserted else {
                    assertionFailure("duplicate Chat row \(id)")
                    continue
                }
                let source = Source.entry(entry.content)
                let spacing = Self.spacing(before: source, after: previousContent)
                let existing = entryMemos[id]
                let memo: Memo
                if let existing, existing.topSpacing == spacing, existing.source == source {
                    memo = existing
                } else {
                    memo = buildMemo(id: id, source: source, spacing: spacing, existing: existing)
                    entryMemos[id] = memo
                }
                entryRows.append(memo.row)
                previousContent = memo.row.content
            }

            if entryMemos.count > seenEntryIDs.count {
                entryMemos = entryMemos.filter { seenEntryIDs.contains($0.key) }
            }
            cachedEntriesRevision = input.entriesRevision
            cachedEntryCount = input.entries.count
            cachedHasOlderRow = hasOlderRow
            cachedEntryRows = entryRows
            rows.append(contentsOf: entryRows)
        }

        if input.pending.isEmpty {
            if !pendingMemos.isEmpty { pendingMemos.removeAll(keepingCapacity: true) }
        } else {
            var seenPendingIDs = Set<ChatRowID>(minimumCapacity: input.pending.count)
            for echo in input.pending {
                let id = ChatRowID.pending(echo.id)
                guard seenPendingIDs.insert(id).inserted else {
                    assertionFailure("duplicate Chat row \(id)")
                    continue
                }
                let source = Source.pending(echo)
                let spacing = Self.spacing(before: source, after: rows.last?.content)
                let existing = pendingMemos[id]
                let memo: Memo
                if let existing, existing.topSpacing == spacing, existing.source == source {
                    memo = existing
                } else {
                    memo = buildMemo(id: id, source: source, spacing: spacing, existing: existing)
                    pendingMemos[id] = memo
                }
                rows.append(memo.row)
            }
            if pendingMemos.count > seenPendingIDs.count {
                pendingMemos = pendingMemos.filter { seenPendingIDs.contains($0.key) }
            }
        }

        return rows
    }

    package func reset() {
        entryMemos = [:]
        pendingMemos = [:]
        olderMemo = nil
        cachedEntriesRevision = nil
        cachedEntryCount = 0
        cachedHasOlderRow = false
        cachedEntryRows = []
    }

    private func buildMemo(id: ChatRowID, source: Source, spacing: CGFloat, existing: Memo?) -> Memo {
        if let existing, existing.topSpacing == spacing, existing.source == source {
            return existing
        }
        lastRevision += 1
        let blocks = Self.blocks(for: source, reusing: existing)
        let builtContent = Self.content(for: source, blocks: blocks)
        let markedText: AttributedString?
        let messageImages: [ChatImageLink.Reference]
        let inlineDiffs: [String: ChatFileDiff]
        if let existing, existing.source == source {
            markedText = existing.row.precomputedMarkedText
            messageImages = existing.row.precomputedMessageImages ?? []
            inlineDiffs = existing.row.precomputedInlineDiffs
        } else {
            markedText = ChatRow.computeMarkedText(for: builtContent)
            messageImages = ChatRow.computeMessageImages(for: builtContent, markedText: markedText)
            inlineDiffs = ChatRow.computeInlineDiffs(for: builtContent)
        }
        let builtRow = ChatRow(
            id: id,
            content: builtContent,
            revision: lastRevision,
            topSpacing: spacing,
            precomputedMarkedText: markedText,
            precomputedMessageImages: messageImages,
            precomputedInlineDiffs: inlineDiffs)
        return Memo(
            source: source, topSpacing: spacing, revision: lastRevision,
            blocks: blocks, row: builtRow)
    }

    private static func spacing(before source: Source, after previous: ChatRow.Content?) -> CGFloat {
        guard let previous else { return 8 }
        switch source {
        case .entry(.user), .pending:
            return 24
        case .entry(.notice(let notice)) where notice.userCommandText != nil:
            return 24
        case .entry(.notice(let notice)) where notice.kind == .information:
            if case .notice(let earlier) = previous, earlier.kind == .information { return 4 }
            return 12
        case .entry(.tool), .entry(.reasoning):
            switch previous {
            case .tool, .reasoning, .toolGroup: return 4
            default: return 10
            }
        case .entry(.divider):
            return 20
        case .older:
            return 0
        case .entry(.assistant), .entry(.plan), .entry(.questions), .entry(.notice):
            return 12
        }
    }

    private static func markdownSource(of source: Source) -> String? {
        switch source {
        case .entry(.assistant(let message)): message.text
        case .entry(.plan(let plan)): plan.text
        default: nil
        }
    }

    private static func blocks(for source: Source, reusing old: Memo?) -> [ChatMarkdownBlock] {
        guard let text = markdownSource(of: source) else { return [] }
        if let old, markdownSource(of: old.source) == text { return old.blocks }
        return ChatMarkdown.blocks(from: text)
    }

    private static func content(for source: Source, blocks: [ChatMarkdownBlock]) -> ChatRow.Content {
        switch source {
        case .entry(let content):
            switch content {
            case .user(let message): .user(message)
            case .assistant(let message): .assistant(source: message.text, blocks: blocks)
            case .reasoning(let reasoning): .reasoning(reasoning)
            case .tool(let tool): .tool(tool)
            case .plan(let plan): .plan(plan, blocks: blocks)
            case .questions(let set): .questions(set.questions)
            case .notice(let notice): .notice(notice)
            case .divider(let divider): .divider(divider)
            }
        case .pending(let echo): .pending(echo)
        case .older(let older): .olderHistory(older)
        }
    }

    /// A user's message starts a turn and gets the most room; the steps of
    /// one turn (reasoning, tools) sit close together.
    package static func spacing(before content: ChatRow.Content, after previous: ChatRow.Content?) -> CGFloat {
        guard let previous else { return 8 }
        switch content {
        case .user, .pending:
            return 24
        case .notice(let notice) where notice.userCommandText != nil:
            return 24
        case .notice(let notice) where notice.kind == .information:
            if case .notice(let earlier) = previous, earlier.kind == .information { return 4 }
            return 12
        case .tool, .reasoning, .toolGroup:
            switch previous {
            case .tool, .reasoning, .toolGroup: return 4
            default: return 10
            }
        case .turnHeader:
            return 10
        case .swarm(let row):
            return row.kind == .passed ? 0 : 10
        case .divider:
            return 20
        case .olderHistory:
            return 0
        case .assistant, .plan, .questions, .notice:
            return 12
        }
    }
}
