import CoreGraphics
import Foundation
import HeelerCore

/// Folds the timeline's rows (ADR 0024). A finished turn keeps its prompt,
/// the rows it pins and its final answer; everything between folds behind a
/// "Worked for" header. Two or more consecutive tool calls show as one
/// group header. Each header opens on its own, and opening a turn opens
/// none of the groups or rows inside it.
///
/// A pure function of the built rows, so a header toggles in the same
/// main-thread turn as the tap and keeps its top edge where it was.
package enum ChatTimelineProjection {
    /// One turn's disclosure scope, including rows currently hidden by a
    /// turn or tool-group header. Built alongside the projection so the
    /// floating collapse action follows the same turn boundaries.
    package struct Trajectory: Sendable {
        package var rowIDs: Set<ChatRowID>
        package var shownIDs: [ChatRowID]
        package var turnHeader: ChatRowID?

        package func contains(_ id: ChatRowID) -> Bool {
            if rowIDs.contains(id) { return true }
            switch id {
            case .turn(let entry), .group(let entry), .liveGroup(let entry):
                return rowIDs.contains(.entry(entry))
            default: return false
            }
        }

        package init(
            rowIDs: Set<ChatRowID>,
            shownIDs: [ChatRowID],
            turnHeader: ChatRowID? = nil
        ) {
            self.rowIDs = rowIDs
            self.shownIDs = shownIDs
            self.turnHeader = turnHeader
        }
    }

    package struct Output: Sendable {
        /// What the list shows, with spacing for its own neighbors.
        package var rows: [ChatRow]
        /// Each folded row, by the shown header that holds it.
        package var owners: [ChatRowID: ChatRowID]
        package var trajectories: [Trajectory] = []

        package init(
            rows: [ChatRow],
            owners: [ChatRowID: ChatRowID],
            trajectories: [Trajectory] = []
        ) {
            self.rows = rows
            self.owners = owners
            self.trajectories = trajectories
        }
    }

    /// Memoizes settled turn segments so 1-second streaming updates on the
    /// newest turn skip re-projecting and re-summarizing unchanged earlier turns.
    package final class Cache {
        package struct Key: Hashable {
            package let segmentDigest: Int
            package let folds: Bool
            package let foldsFinishedTurns: Bool
            package let isLive: Bool
            package let openHeaders: Set<ChatRowID>

            package init(
                segmentDigest: Int,
                folds: Bool,
                foldsFinishedTurns: Bool,
                isLive: Bool,
                openHeaders: Set<ChatRowID>
            ) {
                self.segmentDigest = segmentDigest
                self.folds = folds
                self.foldsFinishedTurns = foldsFinishedTurns
                self.isLive = isLive
                self.openHeaders = openHeaders
            }
        }

        package struct Entry {
            package let rows: [ChatRow]
            package let owners: [(ChatRowID, ChatRowID)]
            package let trajectory: Trajectory

            package init(
                rows: [ChatRow],
                owners: [(ChatRowID, ChatRowID)],
                trajectory: Trajectory
            ) {
                self.rows = rows
                self.owners = owners
                self.trajectory = trajectory
            }
        }

        private var entries: [ChatRowID: (key: Key, entry: Entry)] = [:]

#if DEBUG
        package fileprivate(set) var lastPartitionedRowCount = 0
#endif

        package init() {}

        package func lookup(id: ChatRowID, key: Key) -> Entry? {
            guard let cached = entries[id], cached.key == key else { return nil }
            return cached.entry
        }

        package func store(id: ChatRowID, key: Key, entry: Entry) {
            entries[id] = (key, entry)
        }

        package func removeAll() {
            entries.removeAll()
        }
    }

    /// Whether the newest turn runs, waits on Background Work, or is done.
    package enum Phase: Equatable {
        case running
        /// Done, but Background Work it may have launched still runs, so
        /// the turn stays open.
        case held
        case settled
    }

    private struct Segment {
        /// The prompt or notice that opened the turn.
        var head: ChatRow?
        var body: [ChatRow] = []
        var record: ChatTurn?
        /// How the turn opened above the loaded rows ended, for the rows
        /// above the first loaded opener once earlier messages wait for the
        /// user.
        var precedingEnd: ChatTurnEnd?

        /// How the loaded records say the turn ended; nil while none does.
        var ending: ChatTurn.Ending? { record?.ending ?? precedingEnd?.ending }

        /// Wall time from the turn's start to its end on the Host's clock,
        /// or what the record that ends a turn opened above the loaded rows
        /// says.
        var duration: TimeInterval? {
            guard let start = record?.startedAt, let end = record?.endedAt else { return precedingEnd?.duration }
            return max(0, end.timeIntervalSince(start))
        }
    }

    package static func project(
        _ rows: [ChatRow], turns: [ChatTurn], precedingTurnEnd: ChatTurnEnd? = nil, signals: ChatTurnSignals,
        open: Set<ChatRowID>, cache: Cache? = nil
    ) -> Output {
        var output = Output(rows: [], owners: [:])
        output.rows.reserveCapacity(rows.count)
        var segments: [Segment] = []
        var pending: [ChatRow] = []
        var hasOlder = false
        let records = Dictionary(turns.map { (ChatRowID.entry($0.firstEntryID), $0) }, uniquingKeysWith: { _, last in last })
#if DEBUG
        cache?.lastPartitionedRowCount = rows.count
#endif
        for var row in rows {
            if !signals.isLive { row = lastSeen(row) }
            if case .olderHistory(let older) = row.content {
                hasOlder = older != .reachedStart
                output.rows.append(row)
                continue
            }
            // A message sent from Chat opens no turn of its own: one the
            // program holds, or that never arrived, would otherwise settle
            // the turn still running above it. It follows every turn.
            if case .pending = row.content {
                pending.append(row)
            } else if let record = records[row.id] {
                let isHead = holdsHead(row)
                segments.append(Segment(head: isHead ? row : nil, body: isHead ? [] : [row], record: record))
            } else if turns.isEmpty, case .user(let message) = row.content, message.delivery == .direct {
                // Without the program's turns, a prompt opens one, unless it
                // joined the running turn or still waits for it.
                segments.append(Segment(head: row))
            } else if segments.isEmpty {
                // Rows above the first loaded opener belong to a turn whose
                // start is further up. The end the loaded lines record for
                // it counts once earlier messages wait for the user.
                segments.append(Segment(body: [row], precedingEnd: signals.olderAwaitsUser ? precedingTurnEnd : nil))
            } else {
                segments[segments.count - 1].body.append(row)
            }
        }
        for index in segments.indices {
            let segment = segments[index]
            let phase = index == segments.count - 1 ? newestPhase(of: segment, signals: signals) : .settled
            // Rows of a turn whose start is still to load show as they
            // arrive: folded, each page would add nothing to see. Once
            // earlier messages wait for the user, the turn reads as finished
            // as far as it is loaded.
            let isPartial =
                index == 0 && segment.head == nil && segment.record == nil && hasOlder
                && !signals.olderAwaitsUser
            let folds = !isPartial

            if phase == .settled, let cache, let cacheID = segment.head?.id ?? segment.body.first?.id {
                let key = segmentCacheKey(
                    segment, folds: folds, foldsFinishedTurns: signals.foldsFinishedTurns,
                    isLive: signals.isLive, open: open)
                if let hit = cache.lookup(id: cacheID, key: key) {
                    output.rows.append(contentsOf: hit.rows)
                    for (owned, owner) in hit.owners {
                        output.owners[owned] = owner
                    }
                    output.trajectories.append(hit.trajectory)
                    continue
                }
                var local = Output(rows: [], owners: [:])
                emit(segment, phase: phase, folds: folds, signals: signals, open: open, into: &local)
                var members = Set(segment.body.map(\.id))
                if let head = segment.head { members.insert(head.id) }
                members.formUnion(local.rows.map(\.id))
                let trajectory = Trajectory(
                    rowIDs: members, shownIDs: local.rows.map(\.id),
                    turnHeader: local.rows.first(where: {
                        if case .turnHeader(let header) = $0.content { return header.isFoldable }
                        return false
                    })?.id)
                cache.store(
                    id: cacheID, key: key,
                    entry: Cache.Entry(
                        rows: local.rows,
                        owners: Array(local.owners),
                        trajectory: trajectory))
                output.rows.append(contentsOf: local.rows)
                for (owned, owner) in local.owners {
                    output.owners[owned] = owner
                }
                output.trajectories.append(trajectory)
                continue
            }

            let first = output.rows.count
            emit(segment, phase: phase, folds: folds, signals: signals, open: open, into: &output)
            let shown = output.rows[first...]
            var members = Set(segment.body.map(\.id))
            if let head = segment.head { members.insert(head.id) }
            members.formUnion(shown.map(\.id))
            output.trajectories.append(Trajectory(
                rowIDs: members, shownIDs: shown.map(\.id),
                turnHeader: shown.first(where: {
                    if case .turnHeader(let header) = $0.content { return header.isFoldable }
                    return false
                })?.id))
        }
        output.rows.append(contentsOf: pending)
        for index in output.rows.indices {
            output.rows[index].topSpacing = ChatRowBuilder.spacing(
                before: output.rows[index].content, after: index > 0 ? output.rows[index - 1].content : nil)
        }
        return output
    }

    /// Projects `rows` while keeping a newly settled `.turn` or `.group` open
    /// when `!isFollowing` and the reader's anchored rows were previously
    /// visible inside that turn or live tool group.
    package static func projectPreservingReader(
        _ rows: [ChatRow],
        turns: [ChatTurn],
        precedingTurnEnd: ChatTurnEnd? = nil,
        signals: ChatTurnSignals,
        open: inout Set<ChatRowID>,
        isFollowing: Bool,
        anchoredIDs: [ChatRowID],
        previouslyShown: Set<ChatRowID>,
        previousOpenLiveGroups: [ChatEntryID],
        cache: Cache? = nil
    ) -> Output {
        var output = project(
            rows, turns: turns, precedingTurnEnd: precedingTurnEnd, signals: signals, open: open, cache: cache)
        guard !isFollowing else { return output }

        for _ in 0..<2 {
            let shownIDs = Set(output.rows.map(\.id))
            var openedAny = false
            for firstID in previousOpenLiveGroups {
                if !shownIDs.contains(.liveGroup(firstID)),
                    case .group(let lastID)? = output.owners[.entry(firstID)],
                    open.insert(.group(lastID)).inserted
                {
                    open.remove(.liveGroup(firstID))
                    openedAny = true
                }
            }
            for id in anchoredIDs where previouslyShown.contains(id) && !shownIDs.contains(id) {
                guard let owner = output.owners[id], !previouslyShown.contains(owner) else { continue }
                switch owner {
                case .turn, .group:
                    if open.insert(owner).inserted {
                        openedAny = true
                    }
                default:
                    break
                }
            }
            guard openedAny else { break }
            output = project(
                rows, turns: turns, precedingTurnEnd: precedingTurnEnd, signals: signals, open: open, cache: cache)
        }
        return output
    }

    private static func segmentCacheKey(
        _ segment: Segment, folds: Bool, foldsFinishedTurns: Bool, isLive: Bool, open: Set<ChatRowID>
    ) -> Cache.Key {
        var hasher = Hasher()
        if let head = segment.head {
            hasher.combine(head.id)
            hasher.combine(head.revision)
        } else {
            hasher.combine(0)
        }
        hasher.combine(segment.body.count)
        for row in segment.body {
            hasher.combine(row.id)
            hasher.combine(row.revision)
        }
        hasher.combine(segment.record?.firstEntryID)
        hasher.combine(segment.record?.startedAt)
        hasher.combine(segment.record?.endedAt)
        hasher.combine(segment.record?.ending)
        hasher.combine(segment.precedingEnd?.ending)
        hasher.combine(segment.precedingEnd?.endedAt)
        hasher.combine(segment.precedingEnd?.duration)

        var segmentOpen: Set<ChatRowID> = []
        if !open.isEmpty {
            let entryIDs = Set(segment.body.compactMap { row -> ChatEntryID? in
                if case .entry(let id) = row.id { return id }
                return nil
            })
            for header in open {
                switch header {
                case .turn(let id), .group(let id), .liveGroup(let id):
                    if entryIDs.contains(id) {
                        segmentOpen.insert(header)
                    }
                default:
                    break
                }
            }
        }
        return Cache.Key(
            segmentDigest: hasher.finalize(),
            folds: folds,
            foldsFinishedTurns: foldsFinishedTurns,
            isLive: isLive,
            openHeaders: segmentOpen)
    }

    /// The newest turn's phase, from how its records say it ended.
    package static func newestPhase(ending: ChatTurn.Ending?, signals: ChatTurnSignals) -> Phase {
        // A turn its records closed is over: any new work is a turn the
        // transcript does not show yet. Without a live Host, the rows are
        // as last seen, and a clock counting from them would read as work.
        if ending == nil, signals.activity != .idle, signals.isLive { return .running }
        return signals.isBackgroundWorkRunning ? .held : .settled
    }

    /// A turn of the program's own commands alone, such as the `/clear` a
    /// new Claude Code conversation opens with, asks the model nothing and
    /// records no end. While the Agent reports no state, nothing says it
    /// works, so no clock counts from it.
    private static func newestPhase(of segment: Segment, signals: ChatTurnSignals) -> Phase {
        if segment.ending == nil, signals.isLive, segment.body.contains(where: isOpenQuestion) {
            return .running
        }
        guard signals.activity == .unknown, segment.ending == nil, let head = segment.head, isCommand(head),
            segment.body.allSatisfy({ isCommand($0) || isBlank($0) })
        else { return newestPhase(ending: segment.ending, signals: signals) }
        return signals.isBackgroundWorkRunning ? .held : .settled
    }

    private static func isCommand(_ row: ChatRow) -> Bool {
        if case .notice(let notice) = row.content { notice.kind == .command } else { false }
    }

    /// A running call as last seen: it may have ended since, so it stops
    /// claiming to run.
    private static func lastSeen(_ row: ChatRow) -> ChatRow {
        guard case .tool(var tool) = row.content, tool.status == .running else { return row }
        tool.isNotUpdating = true
        var hasher = Hasher()
        hasher.combine(row.revision)
        hasher.combine(tool.isNotUpdating)
        return ChatRow(
            id: row.id, content: .tool(tool), revision: hasher.finalize(), topSpacing: row.topSpacing,
            isNested: row.isNested, isMuted: row.isMuted)
    }

    private static func emit(
        _ segment: Segment, phase: Phase, folds: Bool, signals: ChatTurnSignals, open: Set<ChatRowID>,
        into output: inout Output
    ) {
        if let head = segment.head { output.rows.append(head) }
        // Reasoning with no text says nothing, wherever it is.
        let body = coalescingSubagents(segment.body, owners: &output.owners).filter { !isBlank($0) }

        if phase == .settled, folds, signals.foldsFinishedTurns {
            let kept = keptIndices(in: body)
            if let fold = fold(of: body, ending: segment.ending, kept: kept) {
                var folded: [ChatRow] = []
                var keptIDs: Set<ChatRowID> = []
                for index in 0..<fold.answerStart {
                    let row = body[index]
                    if kept.contains(index) {
                        keptIDs.insert(row.id)
                        output.rows.append(row)
                    } else {
                        folded.append(row)
                    }
                }
                let id = ChatRowID.turn(fold.answerID)
                let isOpen = open.contains(id)
                let header = ChatTurnHeader(state: .worked(segment.duration), isOpen: isOpen, stepCount: folded.count)
                output.rows.append(
                    ChatRow(id: id, content: .turnHeader(header), revision: revision(header), topSpacing: 0))
                if isOpen {
                    emitGrouped(
                        Array(body[..<fold.answerStart]), skipping: { keptIDs.contains($0.id) },
                        isLive: false, isMuted: true, open: open, into: &output)
                } else {
                    for row in folded { output.owners[row.id] = id }
                }
                output.rows.append(contentsOf: body[fold.answerStart...])
                return
            }
        }

        if phase == .running, let start = segment.record?.startedAt {
            let header = ChatTurnHeader(state: .working(since: start), isOpen: false, stepCount: 0)
            output.rows.append(
                ChatRow(id: .liveTurn, content: .turnHeader(header), revision: revision(header), topSpacing: 0))
        }
        emitGrouped(body, skipping: { _ in false }, isLive: phase == .running, isMuted: false, open: open, into: &output)
    }

    /// Keep collaboration updates together even when other tasks interleave.
    /// A prompt cuts the identity scope, including queued prompts within a turn.
    private static func coalescingSubagents(
        _ rows: [ChatRow], owners: inout [ChatRowID: ChatRowID]
    ) -> [ChatRow] {
        struct PendingMerge {
            let firstRow: ChatRow
            var latestTool: ChatToolActivity
            let path: String
            var events: [String]
            var revisionHasher: Hasher
            var didMerge = false
        }

        var result: [ChatRow] = []
        result.reserveCapacity(rows.count)
        var indices: [String: Int] = [:]
        var merges: [Int: PendingMerge] = [:]

        for row in rows {
            if case .user = row.content { indices.removeAll() }
            if case .divider = row.content { indices.removeAll() }
            guard case .tool(let tool) = row.content, let activity = tool.subagentActivity,
                let path = activity.agentPath, !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else {
                result.append(row)
                continue
            }
            guard let index = indices[path], var pending = merges[index] else {
                let slot = result.count
                indices[path] = slot
                var hasher = Hasher()
                hasher.combine(row.revision)
                merges[slot] = PendingMerge(
                    firstRow: row, latestTool: tool, path: path, events: activity.events,
                    revisionHasher: hasher)
                result.append(row)
                continue
            }
            pending.didMerge = true
            pending.latestTool = tool
            pending.events.append(contentsOf: activity.events)
            pending.revisionHasher.combine(row.revision)
            merges[index] = pending
            owners[row.id] = pending.firstRow.id
        }

        for (index, var pending) in merges where pending.didMerge {
            var merged = pending.latestTool
            merged.subagentActivity = ChatSubagentActivity(agentPath: pending.path, events: pending.events)
            merged.preview = nil
            merged.output = nil
            pending.revisionHasher.combine(merged.title)
            pending.revisionHasher.combine(merged.status)
            pending.revisionHasher.combine(pending.events)
            let first = pending.firstRow
            result[index] = ChatRow(
                id: first.id, content: .tool(merged), revision: pending.revisionHasher.finalize(),
                topSpacing: first.topSpacing, isNested: first.isNested, isMuted: first.isMuted)
        }
        return result
    }

    /// Where a finished turn's final answer starts: the model's text at its
    /// end, past the rows it pins. Nil when there is none, when nothing
    /// comes before it, or when the turn was interrupted or failed.
    private static func fold(
        of body: [ChatRow], ending: ChatTurn.Ending?, kept: Set<Int>
    ) -> (answerStart: Int, answerID: ChatEntryID)? {
        if ending == .interrupted || ending == .failed { return nil }
        var end = body.count
        while end > 0, isPinned(body[end - 1]) || isInformation(body[end - 1]) { end -= 1 }
        var start = end
        while start > 0, case .assistant = body[start - 1].content { start -= 1 }
        guard start < end, case .entry(let answerID) = body[start].id,
            (0..<start).contains(where: { !kept.contains($0) })
        else { return nil }
        return (start, answerID)
    }

    /// Emits `rows` with each run of two or more tool calls behind a group
    /// header. In a running turn the last run, while nothing but reasoning
    /// follows it, keeps its newest call as its own row. Rows `skip` takes
    /// are shown elsewhere: they end runs and are not emitted here.
    private static func emitGrouped(
        _ rows: [ChatRow], skipping skip: (ChatRow) -> Bool, isLive: Bool, isMuted: Bool, open: Set<ChatRowID>,
        into output: inout Output
    ) {
        func plain(_ row: ChatRow) -> ChatRow {
            var row = row
            switch row.content {
            case .assistant, .reasoning: row.isMuted = isMuted
            default: break
            }
            return row
        }

        var index = 0
        while index < rows.count {
            guard isGroupable(rows[index]) else {
                if !skip(rows[index]) { output.rows.append(plain(rows[index])) }
                index += 1
                continue
            }
            // Reasoning between calls joins their run; reasoning after the
            // last call stays outside it.
            var cursor = index
            var last = index
            while cursor < rows.count, isGroupable(rows[cursor]) || isReasoning(rows[cursor]) {
                if isGroupable(rows[cursor]) { last = cursor }
                cursor += 1
            }
            let run = Array(rows[index...last])
            let calls = run.filter(isGroupable).count
            // A call waiting on the user is the run's newest while it waits,
            // so the group keeps its identity through the dialog.
            let tail = rows[(last + 1)...]
            let isLiveRun = isLive && tail.allSatisfy { isReasoning($0) || isAwaiting($0) }
            if calls < 2 {
                output.rows.append(contentsOf: run.map(plain))
            } else if isLiveRun, tail.contains(where: isAwaiting), case .entry(let first) = run[0].id {
                emitGroup(run, id: .liveGroup(first), open: open, plain: plain, into: &output)
            } else if isLiveRun {
                let members = Array(run.dropLast())
                if case .entry(let first) = members[0].id {
                    emitGroup(members, id: .liveGroup(first), open: open, plain: plain, into: &output)
                }
                output.rows.append(plain(run[run.count - 1]))
            } else if case .entry(let lastID) = run[run.count - 1].id {
                emitGroup(run, id: .group(lastID), open: open, plain: plain, into: &output)
            }
            index = last + 1
        }
    }

    private static func emitGroup(
        _ members: [ChatRow], id: ChatRowID, open: Set<ChatRowID>, plain: (ChatRow) -> ChatRow,
        into output: inout Output
    ) {
        let tools = members.compactMap { row -> ChatToolActivity? in
            if case .tool(let tool) = row.content { tool } else { nil }
        }
        let isOpen = open.contains(id)
        let diffs = tools.compactMap(\.diff)
        let group = ChatToolGroup(
            summary: summary(of: tools), kind: tools.first?.kind ?? .other,
            added: diffs.isEmpty ? nil : diffs.reduce(0) { $0 + $1.added },
            removed: diffs.isEmpty ? nil : diffs.reduce(0) { $0 + $1.removed },
            failed: tools.filter { failedStatuses.contains($0.status) }.count,
            isRunning: tools.contains { $0.status == .running && !$0.isNotUpdating }, calls: tools.count, isOpen: isOpen)
        var hasher = Hasher()
        hasher.combine(group)
        for member in members { hasher.combine(member.revision) }
        output.rows.append(ChatRow(id: id, content: .toolGroup(group), revision: hasher.finalize(), topSpacing: 0))
        if isOpen {
            for member in members {
                var row = plain(member)
                row.isNested = true
                output.rows.append(row)
            }
        } else {
            for member in members { output.owners[member.id] = id }
        }
    }

    private static func revision(_ header: ChatTurnHeader) -> Int {
        var hasher = Hasher()
        hasher.combine(header)
        return hasher.finalize()
    }

    // MARK: Rows

    private static let failedStatuses: Set<ChatToolActivity.Status> = [.failed, .declined, .interrupted, .notCompleted]

    /// Rows that open a turn and show above its fold.
    private static func holdsHead(_ row: ChatRow) -> Bool {
        switch row.content {
        case .user, .pending, .notice, .divider: true
        default: false
        }
    }

    /// Rows a fold never hides: what the user decides or must see, and what
    /// marks the turn's course.
    package static func isPinned(_ row: ChatRow) -> Bool {
        switch row.content {
        case .plan, .questions, .user, .pending, .divider, .olderHistory:
            true
        case .notice(let notice):
            switch notice.kind {
            case .taskNotification, .interrupted, .stopped, .error, .warning: true
            default: false
            }
        case .tool(let tool):
            tool.status == .awaitingApproval || tool.kind == .agent || tool.kind == .question
        case .assistant, .reasoning, .turnHeader, .toolGroup:
            false
        }
    }

    /// Calls a group can hold: not Subagents, questions or calls waiting on
    /// the user, nor a command the user ran in Codex's shell, nor a call
    /// whose image the row shows.
    package static func isGroupable(_ row: ChatRow) -> Bool {
        guard case .tool(let tool) = row.content, tool.status != .awaitingApproval, tool.name != "user_shell",
            tool.imagePath == nil
        else { return false }
        switch tool.kind {
        case .agent, .question: return false
        default: return true
        }
    }

    private static func isQuestion(_ row: ChatRow) -> Bool {
        switch row.content {
        case .questions:
            true
        case .tool(let tool):
            tool.kind == .question
        default:
            false
        }
    }

    private static func isOpenQuestion(_ row: ChatRow) -> Bool {
        switch row.content {
        case .tool(let tool):
            tool.kind == .question && (tool.status == .awaitingApproval || tool.status == .running)
        case .questions(let questions):
            questions.contains { $0.answer == nil && !$0.isSkipped }
        default:
            false
        }
    }

    private static func keptIndices(in body: [ChatRow]) -> Set<Int> {
        var kept: Set<Int> = []
        for index in body.indices {
            if isPinned(body[index]) {
                kept.insert(index)
            }
            guard isQuestion(body[index]) else { continue }
            var cursor = index - 1
            while cursor >= 0 {
                switch body[cursor].content {
                case .assistant:
                    kept.insert(cursor)
                    cursor -= 1
                case .reasoning:
                    cursor -= 1
                case .notice(let notice) where notice.kind == .information:
                    cursor -= 1
                default:
                    cursor = -1
                }
            }
        }
        return kept
    }

    private static func isInformation(_ row: ChatRow) -> Bool {
        if case .notice(let notice) = row.content { notice.kind == .information } else { false }
    }

    private static func isAwaiting(_ row: ChatRow) -> Bool {
        if case .tool(let tool) = row.content { tool.status == .awaitingApproval } else { false }
    }

    private static func isReasoning(_ row: ChatRow) -> Bool {
        if case .reasoning = row.content { true } else { false }
    }

    private static func isBlank(_ row: ChatRow) -> Bool {
        if case .reasoning(let reasoning) = row.content { reasoning.text.isEmpty } else { false }
    }

    // MARK: Summary

    /// "Ran 2 commands, Edited 2 files": what the calls did, in a fixed
    /// order. Files count once per path as the rows show it, relative to
    /// where the call ran; a write over an existing file, as its recorded
    /// change says, counts as an edit, and a write that cannot tell counts
    /// as written. A path changed more than once counts once, under what
    /// its first change did, so a file created and then edited is one
    /// created file; reading it still counts as a read. A row without its
    /// own file list (a Codex patch) names all its files in one title, so
    /// it counts as many as its diff has.
    package static func summary(of tools: [ChatToolActivity]) -> String {
        func count(_ kind: ChatToolActivity.Kind) -> Int {
            tools.filter { $0.kind == kind }.count
        }
        enum FileVerb { case edited, created, wrote, read }
        var paths: [FileVerb: Set<String>] = [:]
        var more: [FileVerb: Int] = [:]
        var titled: [FileVerb: [String: Int]] = [:]
        var firstChange: [String: FileVerb] = [:]
        /// Whether `key` counts under `verb`.
        @discardableResult
        func note(_ key: String, _ verb: FileVerb) -> Bool {
            if verb != .read {
                if let first = firstChange[key], first != verb { return false }
                firstChange[key] = verb
            }
            paths[verb, default: []].insert(key)
            return true
        }
        for (index, tool) in tools.enumerated() {
            let verb: FileVerb
            switch tool.kind {
            case .fileEdit: verb = .edited
            case .fileWrite: verb = .created
            case .fileRead: verb = .read
            default: continue
            }
            if let changes = tool.fileChanges, !changes.files.isEmpty || changes.moreFiles > 0 {
                for file in changes.files {
                    let fileVerb: FileVerb =
                        switch (verb, file.kind) {
                        case (.created, .created): .created
                        case (.created, .written): .wrote
                        case (.created, _): .edited
                        default: verb
                        }
                    note(changes.displayPath(of: file), fileVerb)
                }
                more[verb, default: 0] += changes.moreFiles
            } else {
                let key = tool.title.isEmpty ? "\u{0}\(index)" : tool.title
                if note(key, verb), let files = tool.diff?.files, files > 1 {
                    titled[verb, default: [:]][key] = max(titled[verb]?[key] ?? 0, files - 1)
                }
            }
        }
        func files(_ verb: FileVerb) -> Int {
            (paths[verb]?.count ?? 0) + (more[verb] ?? 0) + (titled[verb]?.values.reduce(0, +) ?? 0)
        }
        var parts: [String] = []
        if case let n = count(.command), n > 0 {
            parts.append(n == 1
                ? String(localized: "Ran \(n) command")
                : String(localized: "Ran \(n) commands"))
        }
        if case let n = files(.edited), n > 0 {
            parts.append(n == 1
                ? String(localized: "Edited \(n) file")
                : String(localized: "Edited \(n) files"))
        }
        if case let n = files(.created), n > 0 {
            parts.append(n == 1
                ? String(localized: "Created \(n) file")
                : String(localized: "Created \(n) files"))
        }
        if case let n = files(.wrote), n > 0 {
            parts.append(n == 1
                ? String(localized: "Wrote \(n) file")
                : String(localized: "Wrote \(n) files"))
        }
        if case let n = files(.read), n > 0 {
            parts.append(n == 1
                ? String(localized: "Read \(n) file")
                : String(localized: "Read \(n) files"))
        }
        if case let n = count(.search), n > 0 {
            parts.append(n == 1
                ? String(localized: "Ran \(n) search")
                : String(localized: "Ran \(n) searches"))
        }
        if case let n = count(.listing), n > 0 {
            parts.append(n == 1
                ? String(localized: "Listed \(n) folder")
                : String(localized: "Listed \(n) folders"))
        }
        let web = tools.filter { $0.kind == .web }.map { $0.name.lowercased() }
        let searches = web.filter { $0.contains("search") }.count
        let fetches = web.filter { !$0.contains("search") && $0.contains("fetch") }.count
        let otherWeb = web.count - searches - fetches
        if searches > 0 {
            parts.append(searches == 1
                ? String(localized: "Searched the web once")
                : String(localized: "Searched the web \(searches) times"))
        }
        if fetches > 0 {
            parts.append(fetches == 1
                ? String(localized: "Fetched \(fetches) page")
                : String(localized: "Fetched \(fetches) pages"))
        }
        if otherWeb > 0 {
            parts.append(otherWeb == 1
                ? String(localized: "Used the web once")
                : String(localized: "Used the web \(otherWeb) times"))
        }
        if case let n = count(.mcp), n > 0 {
            parts.append(n == 1
                ? String(localized: "Called \(n) tool")
                : String(localized: "Called \(n) tools"))
        }
        // No verb: an image row may be one the Agent viewed or generated.
        if case let n = count(.image), n > 0 {
            parts.append(n == 1
                ? String(localized: "\(n) image")
                : String(localized: "\(n) images"))
        }
        if count(.todo) > 0 { parts.append(String(localized: "Updated the to-do list")) }
        if case let n = count(.other), n > 0 {
            parts.append(parts.isEmpty
                ? (n == 1 ? String(localized: "Used \(n) tool") : String(localized: "Used \(n) tools"))
                : (n == 1 ? String(localized: "\(n) other tool") : String(localized: "\(n) other tools")))
        }
        return parts.joinedAsPhrases()
    }
}
