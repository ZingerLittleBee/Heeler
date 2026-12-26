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
        private var identity: ChatTimelineState.Identity?
        fileprivate var prefix: SettledPrefix?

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

        package func prepare(for identity: ChatTimelineState.Identity) {
            guard self.identity != identity else { return }
            removeAll()
            self.identity = identity
        }

        package func removeAll() {
            entries.removeAll()
            prefix = nil
            identity = nil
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
        let start: Int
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

    private struct Partition {
        var segments: [Segment] = []
        var olderRows: [ChatRow] = []
        var olderEnd = 0
        var pending: [ChatRow] = []
        var hasOlder = false
    }

    private struct Fold {
        let id: ChatRowID
        let answer: Range<Int>
    }

    fileprivate struct SettledPrefix {
        let output: Output
        let tailStart: Int
        let rowIDs: Set<ChatRowID>
        let turns: [ChatTurn]
        let records: [ChatRowID: ChatTurn]
        let precedingTurnEnd: ChatTurnEnd?
        let signals: ChatTurnSignals
        var rows: [ChatRow]
        var open: Set<ChatRowID>
    }

    package static func project(
        _ rows: [ChatRow], turns: [ChatTurn], precedingTurnEnd: ChatTurnEnd? = nil, signals: ChatTurnSignals,
        open: Set<ChatRowID>, cache: Cache? = nil
    ) -> Output {
#if DEBUG
        cache?.lastPartitionedRowCount = 0
#endif
        if let cache, let prefix = cache.prefix,
            prefix.turns == turns, prefix.precedingTurnEnd == precedingTurnEnd, prefix.signals == signals,
            let output = reprojectTail(rows, prefix: prefix, open: open, cache: cache)
        {
            cache.prefix?.rows = rows
            cache.prefix?.open = open
            return output
        }
        cache?.prefix = nil
        let records = Dictionary(turns.map { (ChatRowID.entry($0.firstEntryID), $0) }, uniquingKeysWith: { _, last in last })
        var full = partition(
            rows[...], records: records, precedingTurnEnd: precedingTurnEnd, signals: signals, cache: cache)
        full.segments = joiningParkedWakes(full.segments, signals: signals)
        let headersByEntry = cache == nil ? [:] : indexOpenHeaders(open)
        var output = Output(rows: full.olderRows, owners: [:])
        output.rows.reserveCapacity(rows.count)
        var firstUnspacedRow = 0
        for (index, segment) in full.segments.enumerated() {
            let isNewest = index == full.segments.count - 1
            let phase = isNewest ? newestPhase(of: segment, signals: signals) : .settled
            let isPartial =
                index == 0 && segment.head == nil && segment.record == nil && full.hasOlder
                && !signals.olderAwaitsUser
            if let cache, isNewest, index > 0, phase != .settled,
                full.olderEnd <= segment.start,
                rows.suffix(full.pending.count).allSatisfy(isPending)
            {
                applySpacing(to: &output.rows, startingAt: 0)
                firstUnspacedRow = output.rows.count
                cache.prefix = SettledPrefix(
                    output: output, tailStart: segment.start, rowIDs: Set(rows[..<segment.start].map(\.id)),
                    turns: turns, records: records, precedingTurnEnd: precedingTurnEnd, signals: signals,
                    rows: rows, open: open)
            }
            appendSegment(
                segment, phase: phase, folds: !isPartial, signals: signals, open: open,
                headersByEntry: headersByEntry, cache: cache, into: &output)
        }
        output.rows.append(contentsOf: full.pending)
        applySpacing(to: &output.rows, startingAt: firstUnspacedRow)
        return output
    }

    private static func reprojectTail(
        _ rows: [ChatRow], prefix: SettledPrefix, open: Set<ChatRowID>, cache: Cache
    ) -> Output? {
        let start = prefix.tailStart
        let previousEnd = transcriptEnd(in: prefix.rows)
        let end = transcriptEnd(in: rows)
        guard end >= previousEnd,
            !open.symmetricDifference(prefix.open).contains(where: { header in
                entryRowID(for: header).map { prefix.rowIDs.contains($0) } ?? false
            }),
            rows[start..<previousEnd].elementsEqual(prefix.rows[start..<previousEnd], by: matchesTailRow),
            rows[previousEnd..<end].allSatisfy(canAppendTailRow),
            rows[..<start].elementsEqual(prefix.rows[..<start], by: {
                $0.id == $1.id && $0.revision == $1.revision && $0.isNested == $1.isNested && $0.isMuted == $1.isMuted
            })
        else { return nil }

        let tail = partition(
            rows[start...], records: prefix.records, precedingTurnEnd: nil, signals: prefix.signals, cache: cache)
        guard tail.segments.count == 1, let segment = tail.segments.first,
            segment.start == start, segment.head != nil || segment.record != nil
        else { return nil }
        let phase = newestPhase(of: segment, signals: prefix.signals)
        guard phase != .settled else { return nil }

        var output = prefix.output
        appendSegment(
            segment, phase: phase, folds: true, signals: prefix.signals, open: open,
            headersByEntry: [:], cache: nil, into: &output)
        output.rows.append(contentsOf: tail.pending)
        applySpacing(to: &output.rows, startingAt: prefix.output.rows.count)
        return output
    }

    private static func transcriptEnd(in rows: [ChatRow]) -> Int {
        var end = rows.endIndex
        while end > 0, isPending(rows[end - 1]) { end -= 1 }
        return end
    }

    private static func matchesTailRow(_ row: ChatRow, _ previous: ChatRow) -> Bool {
        guard row.id == previous.id else { return false }
        switch (row.content, previous.content) {
        case (.divider, .divider): return row.revision == previous.revision
        case (_, .divider): return false
        default: return canAppendTailRow(row)
        }
    }

    private static func canAppendTailRow(_ row: ChatRow) -> Bool {
        switch row.content {
        case .olderHistory, .pending, .divider: false
        default: true
        }
    }

    private static func isPending(_ row: ChatRow) -> Bool {
        if case .pending = row.content { return true }
        return false
    }

    private static func partition(
        _ rows: ArraySlice<ChatRow>, records: [ChatRowID: ChatTurn], precedingTurnEnd: ChatTurnEnd?,
        signals: ChatTurnSignals, cache: Cache?
    ) -> Partition {
#if DEBUG
        cache?.lastPartitionedRowCount += rows.count
#endif
        var partition = Partition()
        for index in rows.indices {
            var row = rows[index]
            if !signals.isLive { row = lastSeen(row) }
            if case .olderHistory(let older) = row.content {
                partition.hasOlder = older != .reachedStart
                partition.olderRows.append(row)
                partition.olderEnd = index + 1
                continue
            }
            // A message sent from Chat opens no turn of its own: one the
            // program holds, or that never arrived, would otherwise settle
            // the turn still running above it. It follows every turn.
            if isPending(row) {
                partition.pending.append(row)
            } else if let record = records[row.id] {
                let isHead = holdsHead(row)
                partition.segments.append(
                    Segment(start: index, head: isHead ? row : nil, body: isHead ? [] : [row], record: record))
            } else if records.isEmpty, case .user(let message) = row.content, message.delivery == .direct {
                // Without the program's turns, a prompt opens one, unless it
                // joined the running turn or still waits for it.
                partition.segments.append(Segment(start: index, head: row))
            } else if partition.segments.isEmpty {
                // Rows above the first loaded opener belong to a turn whose
                // start is further up. The end the loaded lines record for
                // it counts once earlier messages wait for the user.
                partition.segments.append(
                    Segment(start: index, body: [row], precedingEnd: signals.olderAwaitsUser ? precedingTurnEnd : nil))
            } else {
                partition.segments[partition.segments.count - 1].body.append(row)
            }
        }
        return partition
    }

    private static func joiningParkedWakes(_ segments: [Segment], signals: ChatTurnSignals) -> [Segment] {
        guard segments.contains(where: { $0.record?.swarm?.isWake == true }) else { return segments }
        var joined: [Segment] = []
        joined.reserveCapacity(segments.count)
        var openRun: ChatTurn?
        for (index, segment) in segments.enumerated() {
            let wake = segment.ending == .completed && segment.record?.swarm?.isWake == true ? segment.record : nil
            let isSettled =
                index < segments.count - 1 || newestPhase(of: segment, signals: signals) == .settled
            if var run = openRun, let wake, isSettled, let earlier = run.swarm, let later = wake.swarm {
                run.endedAt = wake.endedAt
                run.swarm = earlier.joining(later)
                let last = joined.count - 1
                joined[last].record = run
                if let head = segment.head { joined[last].body.append(head) }
                joined[last].body.append(contentsOf: segment.body)
                openRun = later.isParked ? run : nil
            } else {
                joined.append(segment)
                openRun = wake?.swarm?.isParked == true ? wake : nil
            }
        }
        return joined
    }

    private static func appendSegment(
        _ segment: Segment, phase: Phase, folds: Bool, signals: ChatTurnSignals, open: Set<ChatRowID>,
        headersByEntry: [ChatRowID: Set<ChatRowID>], cache: Cache?, into output: inout Output
    ) {
        if phase == .settled, let cache, let cacheID = segment.head?.id ?? segment.body.first?.id {
            let key = segmentCacheKey(segment, folds: folds, signals: signals, headersByEntry: headersByEntry)
            let entry: Cache.Entry
            if let hit = cache.lookup(id: cacheID, key: key) {
                entry = hit
            } else {
                var local = Output(rows: [], owners: [:])
                emit(segment, phase: phase, folds: folds, signals: signals, open: open, into: &local)
                entry = Cache.Entry(
                    rows: local.rows, owners: Array(local.owners),
                    trajectory: trajectory(of: segment, shown: local.rows[...]))
                cache.store(id: cacheID, key: key, entry: entry)
            }
            output.rows.append(contentsOf: entry.rows)
            for (owned, owner) in entry.owners {
                output.owners[owned] = owner
            }
            output.trajectories.append(entry.trajectory)
        } else {
            let first = output.rows.count
            emit(segment, phase: phase, folds: folds, signals: signals, open: open, into: &output)
            output.trajectories.append(trajectory(of: segment, shown: output.rows[first...]))
        }
    }

    private static func trajectory(of segment: Segment, shown: ArraySlice<ChatRow>) -> Trajectory {
        var members = Set(segment.body.map(\.id))
        if let head = segment.head { members.insert(head.id) }
        let shownIDs = shown.map(\.id)
        members.formUnion(shownIDs)
        return Trajectory(
            rowIDs: members, shownIDs: shownIDs,
            turnHeader: shown.first(where: {
                if case .turnHeader(let header) = $0.content { return header.isFoldable }
                return false
            })?.id)
    }

    private static func applySpacing(to rows: inout [ChatRow], startingAt start: Int) {
        for index in start..<rows.count {
            rows[index].topSpacing = ChatRowBuilder.spacing(
                before: rows[index].content, after: index > 0 ? rows[index - 1].content : nil)
        }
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

    private static func entryRowID(for header: ChatRowID) -> ChatRowID? {
        switch header {
        case .turn(let id), .group(let id), .liveGroup(let id): .entry(id)
        default: nil
        }
    }

    private static func indexOpenHeaders(_ open: Set<ChatRowID>) -> [ChatRowID: Set<ChatRowID>] {
        var headersByEntry: [ChatRowID: Set<ChatRowID>] = [:]
        for header in open {
            if let entry = entryRowID(for: header) {
                headersByEntry[entry, default: []].insert(header)
            }
        }
        return headersByEntry
    }

    private static func segmentCacheKey(
        _ segment: Segment, folds: Bool, signals: ChatTurnSignals, headersByEntry: [ChatRowID: Set<ChatRowID>]
    ) -> Cache.Key {
        var hasher = Hasher()
        if let head = segment.head {
            hasher.combine(head.id)
            hasher.combine(head.revision)
            hasher.combine(head.isNested)
            hasher.combine(head.isMuted)
        } else {
            hasher.combine(0)
        }
        hasher.combine(segment.body.count)
        var segmentOpen: Set<ChatRowID> = []
        for row in segment.body {
            hasher.combine(row.id)
            hasher.combine(row.revision)
            hasher.combine(row.isNested)
            hasher.combine(row.isMuted)
            if !headersByEntry.isEmpty, let headers = headersByEntry[row.id] {
                segmentOpen.formUnion(headers)
            }
        }
        hasher.combine(segment.record?.firstEntryID)
        hasher.combine(segment.record?.startedAt)
        hasher.combine(segment.record?.endedAt)
        hasher.combine(segment.record?.ending)
        hasher.combine(segment.record?.swarm)
        hasher.combine(segment.precedingEnd?.ending)
        hasher.combine(segment.precedingEnd?.endedAt)
        hasher.combine(segment.precedingEnd?.duration)

        return Cache.Key(
            segmentDigest: hasher.finalize(),
            folds: folds,
            foldsFinishedTurns: signals.foldsFinishedTurns,
            isLive: signals.isLive,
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
        for kind in [ChatSwarmRow.Kind.passed, .started] {
            if let row = swarmRow(kind, of: segment.record) { output.rows.append(row) }
        }
        let finished = phase == .running ? nil : swarmRow(.finished, of: segment.record)
        let finishedFollowsReply = segment.record?.swarm?.shown.finished?.followsReply == true
        // Reasoning with no text says nothing, wherever it is.
        let body = coalescingSubagents(segment.body, owners: &output.owners).filter { !isBlank($0) }

        if phase == .settled, folds, signals.foldsFinishedTurns {
            let kept = keptIndices(in: body)
            if let fold = fold(of: body, record: segment.record, ending: segment.ending, kept: kept) {
                var folded: [ChatRow] = []
                var keptIDs: Set<ChatRowID> = []
                for index in 0..<fold.answer.lowerBound {
                    let row = body[index]
                    if kept.contains(index) {
                        keptIDs.insert(row.id)
                        output.rows.append(row)
                    } else {
                        folded.append(row)
                    }
                }
                let trailing = body[fold.answer.upperBound...]
                let tucked = trailing.filter { !staysAfterAnswer($0) }
                folded.append(contentsOf: tucked)
                let id = fold.id
                let isOpen = open.contains(id)
                let header = ChatTurnHeader(state: .worked(segment.duration), isOpen: isOpen, stepCount: folded.count)
                output.rows.append(
                    ChatRow(id: id, content: .turnHeader(header), revision: revision(header), topSpacing: 0))
                if isOpen {
                    emitGrouped(
                        Array(body[..<fold.answer.lowerBound]), skipping: { keptIDs.contains($0.id) },
                        isLive: false, isMuted: true, open: open, into: &output)
                    emitGrouped(
                        tucked, skipping: { _ in false }, isLive: false, isMuted: true, open: open, into: &output)
                } else {
                    for row in folded { output.owners[row.id] = id }
                }
                if let finished, !finishedFollowsReply { output.rows.append(finished) }
                output.rows.append(contentsOf: body[fold.answer])
                output.rows.append(contentsOf: trailing.filter(staysAfterAnswer))
                if let finished, finishedFollowsReply { output.rows.append(finished) }
                return
            }
        }

        if phase == .running, let start = segment.record?.startedAt {
            let header = ChatTurnHeader(state: .working(since: start), isOpen: false, stepCount: 0)
            output.rows.append(
                ChatRow(id: .liveTurn, content: .turnHeader(header), revision: revision(header), topSpacing: 0))
        }
        if let finished, !finishedFollowsReply, let reply = answer(in: body) {
            emitGrouped(
                Array(body[..<reply.lowerBound]), skipping: { _ in false }, isLive: false, isMuted: false, open: open,
                into: &output)
            output.rows.append(finished)
            emitGrouped(
                Array(body[reply.lowerBound...]), skipping: { _ in false }, isLive: false, isMuted: false, open: open,
                into: &output)
            return
        }
        emitGrouped(body, skipping: { _ in false }, isLive: phase == .running, isMuted: false, open: open, into: &output)
        if let finished { output.rows.append(finished) }
    }

    private static func swarmRow(_ kind: ChatSwarmRow.Kind, of record: ChatTurn?) -> ChatRow? {
        guard let record, let swarm = record.swarm else { return nil }
        let row: ChatSwarmRow
        switch kind {
        case .started:
            guard swarm.startedTasks > 0 else { return nil }
            row = ChatSwarmRow(subject: .started(tasks: swarm.startedTasks), round: swarm.shown.startedRound)
        case .finished:
            guard let finished = swarm.shown.finished else { return nil }
            row = ChatSwarmRow(subject: .finished(text: finished.text), round: finished.round)
        case .passed:
            guard !swarm.shown.passedTo.isEmpty else { return nil }
            row = ChatSwarmRow(subject: .passed(members: swarm.shown.passedTo), round: swarm.shown.passedRound)
        }
        var hasher = Hasher()
        hasher.combine(row)
        return ChatRow(
            id: .swarm(record.firstEntryID, kind), content: .swarm(row), revision: hasher.finalize(), topSpacing: 0)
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

    private static func fold(
        of body: [ChatRow], record: ChatTurn?, ending: ChatTurn.Ending?, kept: Set<Int>
    ) -> Fold? {
        if ending == .interrupted || ending == .failed { return nil }
        let swarm = record?.swarm
        let parkedEnd = swarm?.isParked == true ? body.count..<body.count : nil
        guard let reply = answer(in: body) ?? parkedEnd,
            (0..<reply.lowerBound).contains(where: { !kept.contains($0) })
                || body[reply.upperBound...].contains(where: { !staysAfterAnswer($0) })
        else { return nil }
        let namesByOpening = reply.isEmpty || swarm?.isWake == true
        guard let naming = namesByOpening ? body.first : body[reply.lowerBound], case .entry(let id) = naming.id else {
            return nil
        }
        return Fold(id: .turn(id), answer: reply)
    }

    private static func answer(in body: [ChatRow]) -> Range<Int>? {
        var end = body.count
        var isPastCoordination = false
        while end > 0 {
            let row = body[end - 1]
            if isCoordination(row) {
                isPastCoordination = true
            } else if isReasoning(row) {
                guard isPastCoordination || followsCoordination(end - 1, in: body) else { break }
            } else if !staysAfterAnswer(row) {
                break
            }
            end -= 1
        }
        var start = end
        while start > 0, case .assistant = body[start - 1].content { start -= 1 }
        return start < end ? start..<end : nil
    }

    private static func followsCoordination(_ index: Int, in body: [ChatRow]) -> Bool {
        body[..<index].last { !isReasoning($0) }.map(isCoordination) ?? false
    }

    private static func staysAfterAnswer(_ row: ChatRow) -> Bool {
        isPinned(row) || isInformation(row)
    }

    private static func isCoordination(_ row: ChatRow) -> Bool {
        guard case .tool(let tool) = row.content else { return false }
        return tool.kind == .coordination && !isPinned(row)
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

    private static let failedStatuses: Set<ChatToolActivity.Status> = [
        .failed, .declined, .blockedByClaude, .interrupted, .notCompleted,
    ]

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
        case .plan, .questions, .user, .pending, .divider, .olderHistory, .swarm:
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
        if case let n = count(.other) + count(.coordination), n > 0 {
            parts.append(parts.isEmpty
                ? (n == 1 ? String(localized: "Used \(n) tool") : String(localized: "Used \(n) tools"))
                : (n == 1 ? String(localized: "\(n) other tool") : String(localized: "\(n) other tools")))
        }
        return parts.joinedAsPhrases()
    }
}
