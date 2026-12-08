import Foundation
import Observation
import HeelerCore
import HeelerChatCore

@MainActor
@Observable
package final class ChatSwarmBoardModel {
    private struct RowSource: Equatable {
        var message: AgySwarmSnapshot.BoardMessage
        var citedSeqs: [Int]
        var opensDetail: Bool
        var isHighlighted: Bool
        var isFirst: Bool
        var isLast: Bool
    }

    private struct RowMemo {
        var source: RowSource
        var revision: Int
    }

    package private(set) var blocksRevision = 0

    @ObservationIgnored private var parser = ChatSwarmMarkdownParser()
    @ObservationIgnored private var trackedSwarmID: String?
    @ObservationIgnored private var warmedBoardRevision: Int?
    @ObservationIgnored private var blocksBySeq: [Int: (text: String, blocks: [ChatMarkdownBlock])] = [:]
    @ObservationIgnored private var inFlightSeqs: [Int: String] = [:]
    @ObservationIgnored private var parseTask: Task<Void, Never>?
    @ObservationIgnored private var rowMemos: [Int: RowMemo] = [:]
    @ObservationIgnored private var lastRowRevision = 0
    @ObservationIgnored package private(set) var measuredHeights: [Int: ChatMeasuredHeight] = [:]
    @ObservationIgnored private var scopeGeneration = 0
    @ObservationIgnored private var lastScopeKey: String?

    package func warm(swarm: AgySwarmSnapshot?) {
        guard let swarm else {
            reset()
            return
        }
        if trackedSwarmID != swarm.id {
            reset()
            trackedSwarmID = swarm.id
        }
        guard warmedBoardRevision != swarm.boardRevision else { return }
        warmedBoardRevision = swarm.boardRevision
        enqueueMissingBlocks(posts: Array(swarm.boardPosts.suffix(4)))
    }

    package func ensureBlocks(
        swarmID: String,
        posts: [AgySwarmSnapshot.BoardMessage]
    ) {
        if trackedSwarmID != swarmID {
            reset()
            trackedSwarmID = swarmID
        }
        enqueueMissingBlocks(posts: posts)
    }

    package func parsedBlocks(for seq: Int, text: String) -> [ChatMarkdownBlock]? {
        let _ = blocksRevision
        guard let entry = blocksBySeq[seq], entry.text == text else { return nil }
        return entry.blocks
    }

    package func generation(for swarmID: String, filter: ChatSwarmBoardFilter) -> Int {
        let key = "\(swarmID)|\(filter.scopeKey)"
        if lastScopeKey != key {
            lastScopeKey = key
            scopeGeneration &+= 1
        }
        return scopeGeneration
    }

    package func buildState(
        swarmID: String,
        filter: ChatSwarmBoardFilter,
        posts: [AgySwarmSnapshot.BoardMessage],
        knownSeqs: Set<Int>,
        highlightedSeq: Int?
    ) -> ChatSwarmListState<Int, ChatSwarmBoardRow> {
        if trackedSwarmID != swarmID {
            reset()
            trackedSwarmID = swarmID
        }
        let gen = generation(for: swarmID, filter: filter)
        var deduped: [AgySwarmSnapshot.BoardMessage] = []
        deduped.reserveCapacity(posts.count)
        var seen: Set<Int> = []
        for post in posts where seen.insert(post.seq).inserted {
            deduped.append(post)
        }

        var items: [ChatSwarmListItem<Int, ChatSwarmBoardRow>] = []
        items.reserveCapacity(deduped.count)
        let lastIndex = deduped.count - 1

        for (index, post) in deduped.enumerated() {
            let cited = post.citedSeqs(in: knownSeqs)
            let opensDetail = post.isLongPost || post.isBrief || !cited.isEmpty
            let isFirst = index == 0
            let isLast = index == lastIndex
            let row = ChatSwarmBoardRow(
                message: post,
                citedSeqs: cited,
                opensDetail: opensDetail,
                isHighlighted: highlightedSeq == post.seq,
                isFirst: isFirst,
                isLast: isLast)
            let source = RowSource(
                message: post,
                citedSeqs: cited,
                opensDetail: opensDetail,
                isHighlighted: highlightedSeq == post.seq,
                isFirst: isFirst,
                isLast: isLast)
            let revision: Int
            if let old = rowMemos[post.seq], old.source == source {
                revision = old.revision
            } else {
                lastRowRevision &+= 1
                revision = lastRowRevision
                rowMemos[post.seq] = RowMemo(source: source, revision: revision)
            }
            items.append(
                ChatSwarmListItem(
                    id: post.seq,
                    payload: row,
                    revision: revision,
                    topSpacing: 0,
                    seed: .assistant,
                    extent: row.extent,
                    copyText: post.text.isEmpty ? nil : post.text))
        }

        return ChatSwarmListState(generation: gen, items: items)
    }

    package func recordMeasuredHeight(_ height: ChatMeasuredHeight, for seq: Int) {
        measuredHeights[seq] = height
    }

    package func forgetMeasuredHeights(keeping kept: Set<Int>) {
        measuredHeights = measuredHeights.filter { kept.contains($0.key) }
    }

    package func settled() async {
        await parseTask?.value
    }

    package func reset() {
        parseTask?.cancel()
        parseTask = nil
        trackedSwarmID = nil
        warmedBoardRevision = nil
        blocksBySeq.removeAll()
        inFlightSeqs.removeAll()
        rowMemos.removeAll()
        measuredHeights.removeAll()
        lastScopeKey = nil
        let oldParser = parser
        Task { await oldParser.reset() }
        parser = ChatSwarmMarkdownParser()
    }

    private func enqueueMissingBlocks(posts: [AgySwarmSnapshot.BoardMessage]) {
        var missing: [(seq: Int, key: String, source: String)] = []
        var seen: Set<Int> = []
        for post in posts where seen.insert(post.seq).inserted {
            if let existing = blocksBySeq[post.seq], existing.text == post.text {
                continue
            }
            missing.append((seq: post.seq, key: "post:\(post.seq)", source: post.text))
        }
        guard !missing.isEmpty else { return }

        let alreadyCovered = missing.allSatisfy { inFlightSeqs[$0.seq] == $0.source }
        if alreadyCovered, parseTask != nil { return }

        parseTask?.cancel()
        inFlightSeqs = Dictionary(missing.map { ($0.seq, $0.source) }, uniquingKeysWith: { first, _ in first })
        let swarmID = trackedSwarmID
        let parser = self.parser
        let batch = missing.map { (key: $0.key, source: $0.source) }
        let seqByKey = Dictionary(missing.map { ($0.key, $0.seq) }, uniquingKeysWith: { first, _ in first })

        parseTask = Task { [weak self] in
            await parser.parseBatch(batch) { [weak self] entries in
                guard let self, self.trackedSwarmID == swarmID else { return }
                var changed = false
                for entry in entries {
                    guard let seq = seqByKey[entry.key] else { continue }
                    if self.inFlightSeqs[seq] == entry.source {
                        self.inFlightSeqs.removeValue(forKey: seq)
                    }
                    if self.blocksBySeq[seq]?.text != entry.source {
                        self.blocksBySeq[seq] = (entry.source, entry.blocks)
                        changed = true
                    }
                }
                if changed {
                    self.blocksRevision &+= 1
                }
            }
        }
    }

    package init() {}
}

