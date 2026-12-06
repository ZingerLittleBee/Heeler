import CoreGraphics
import Foundation
import Observation



package actor ChatSwarmMarkdownParser {
    package struct Entry: Sendable {
        package let key: String
        package let source: String
        package let blocks: [ChatMarkdownBlock]

        package init(
            key: String,
            source: String,
            blocks: [ChatMarkdownBlock]
        ) {
            self.key = key
            self.source = source
            self.blocks = blocks
        }
    }

    private var cache: [String: (source: String, blocks: [ChatMarkdownBlock])] = [:]

    package func parseBatch(
        _ items: [(key: String, source: String)],
        onChunk: @MainActor @Sendable ([Entry]) -> Void
    ) async {
        guard !items.isEmpty else { return }
        var chunk: [Entry] = []
        chunk.reserveCapacity(min(items.count, 8))
        var firstChunkSize = 6

        for (key, source) in items {
            if Task.isCancelled { return }
            let blocks: [ChatMarkdownBlock]
            if let existing = cache[key], existing.source == source {
                blocks = existing.blocks
            } else {
                let built = ChatMarkdown.blocks(from: source)
                cache[key] = (source, built)
                blocks = built
            }
            chunk.append(Entry(key: key, source: source, blocks: blocks))
            if chunk.count >= firstChunkSize {
                let ready = chunk
                chunk.removeAll(keepingCapacity: true)
                firstChunkSize = 24
                await onChunk(ready)
            }
        }
        if !chunk.isEmpty, !Task.isCancelled {
            await onChunk(chunk)
        }
    }

    package func reset() {
        cache.removeAll()
    }

    package init() {}
}


package enum ChatSwarmBoardFilter: Equatable, Hashable, Sendable {
    case all
    case done
    case stall
    case channel(String)
    case author(String)

    package func matches(_ message: AgySwarmSnapshot.BoardMessage) -> Bool {
        switch self {
        case .all:
            return true
        case .done:
            return message.isMarkedDone
        case .stall:
            return message.isMarkedStall
        case .channel(let name):
            return message.channel == name
        case .author(let name):
            return message.agent.caseInsensitiveCompare(name) == .orderedSame
        }
    }

    package var scopeKey: String {
        switch self {
        case .all: "*"
        case .done: "done"
        case .stall: "stall"
        case .channel(let name): "ch:\(name)"
        case .author(let name): "au:\(name.lowercased())"
        }
    }

    package struct Option: Identifiable, Equatable, Sendable {
        package enum Kind: Equatable, Sendable {
            case neutral
            case done
            case stall
            case archivedChannel
        }

        package let filter: ChatSwarmBoardFilter
        package let label: String
        package let count: Int?
        package let kind: Kind

        package var id: ChatSwarmBoardFilter { filter }

        package init(
            filter: ChatSwarmBoardFilter,
            label: String,
            count: Int?,
            kind: Kind
        ) {
            self.filter = filter
            self.label = label
            self.count = count
            self.kind = kind
        }
    }

    package static func options(in swarm: AgySwarmSnapshot) -> [Option] {
        var result: [Option] = [
            Option(filter: .all, label: String(localized: "All"), count: nil, kind: .neutral),
        ]

        if !swarm.channels.isEmpty {
            result.append(
                Option(
                    filter: .channel(AgySwarmParser.mainChannel),
                    label: "#\(AgySwarmParser.mainChannel)",
                    count: nil,
                    kind: .neutral))
            for channel in swarm.channels {
                result.append(
                    Option(
                        filter: .channel(channel.name),
                        label: "#\(channel.name)",
                        count: nil,
                        kind: channel.isArchived ? .archivedChannel : .neutral))
            }
        }

        let doneCount = swarm.boardPosts.count { $0.isMarkedDone }
        if doneCount > 0 {
            result.append(
                Option(
                    filter: .done,
                    label: String(localized: "Done"),
                    count: doneCount,
                    kind: .done))
        }

        let stallCount = swarm.boardPosts.count { $0.isMarkedStall }
        if stallCount > 0 {
            result.append(
                Option(
                    filter: .stall,
                    label: String(localized: "Stall"),
                    count: stallCount,
                    kind: .stall))
        }

        var postAuthors: Set<String> = []
        var authorAppearance: [String] = []
        for post in swarm.boardPosts where !post.agent.isEmpty {
            let key = post.agent.lowercased()
            if postAuthors.insert(key).inserted {
                authorAppearance.append(post.agent)
            }
        }
        if authorAppearance.count >= 2 {
            var added: Set<String> = []
            var orderedAuthors: [String] = []
            for member in swarm.members {
                let key = member.name.lowercased()
                if postAuthors.contains(key), added.insert(key).inserted {
                    orderedAuthors.append(member.name)
                }
            }
            for author in authorAppearance {
                let key = author.lowercased()
                if added.insert(key).inserted {
                    orderedAuthors.append(author)
                }
            }
            for author in orderedAuthors {
                result.append(
                    Option(
                        filter: .author(author),
                        label: "@\(author)",
                        count: nil,
                        kind: .neutral))
            }
        }

        return result.count > 1 ? result : []
    }
}

package struct ChatSwarmBoardRow: Sendable, Equatable {
    package let message: AgySwarmSnapshot.BoardMessage
    package let citedSeqs: [Int]
    package let opensDetail: Bool
    package let isHighlighted: Bool
    package let isFirst: Bool
    package let isLast: Bool

    package var seq: Int { message.seq }

    package var extent: ChatRowExtent {
        let previewBytes =
            opensDetail
            ? min(message.singleLinePreview.utf8.count, 120)
            : min(message.text.utf8.count, 130)
        return ChatRowExtent(
            textBytes: previewBytes,
            blocks: 1,
            chrome: 44,
            inset: opensDetail ? 112 : 60)
    }

    package init(
        message: AgySwarmSnapshot.BoardMessage,
        citedSeqs: [Int],
        opensDetail: Bool,
        isHighlighted: Bool,
        isFirst: Bool,
        isLast: Bool
    ) {
        self.message = message
        self.citedSeqs = citedSeqs
        self.opensDetail = opensDetail
        self.isHighlighted = isHighlighted
        self.isFirst = isFirst
        self.isLast = isLast
    }
}



package enum ChatSwarmWorkerItemID: Hashable, Sendable {
    case header
    case assignment
    case statusNotice
    case earlier
    case entry(ChatEntryID)
}

package enum ChatSwarmEarlierSteps: Sendable, Equatable {
    case available
    case loading
    case failed
    case unavailable
}

package enum ChatSwarmWorkerRow: Sendable, Equatable {
    case header(AgySwarmSnapshot.Member)
    case assignment(post: AgySwarmSnapshot.BoardMessage, isExpanded: Bool, blocks: [ChatMarkdownBlock]?)
    case earlier(ChatSwarmEarlierSteps)
    case loading
    case failure(String)
    case empty
    case entry(ChatEntry, isCollapsible: Bool, lineCount: Int, isExpanded: Bool, blocks: [ChatMarkdownBlock]?)
}

@MainActor
@Observable
package final class ChatSwarmWorkerModel {
    private struct RowMemo {
        var payload: ChatSwarmWorkerRow
        var topSpacing: CGFloat
        var revision: Int
    }

    package private(set) var blocksRevision = 0

    @ObservationIgnored private var parser = ChatSwarmMarkdownParser()
    @ObservationIgnored private var trackedMember: String?
    @ObservationIgnored private var blocksByKey: [String: (text: String, blocks: [ChatMarkdownBlock])] = [:]
    @ObservationIgnored private var inFlightKeys: [String: String] = [:]
    @ObservationIgnored private var parseTask: Task<Void, Never>?
    @ObservationIgnored private var rowMemos: [ChatSwarmWorkerItemID: RowMemo] = [:]
    @ObservationIgnored private var lastRowRevision = 0
    @ObservationIgnored package private(set) var measuredHeights: [ChatSwarmWorkerItemID: ChatMeasuredHeight] = [:]
    @ObservationIgnored private var generation = 0

    package static func collapseInfo(for text: String) -> (isCollapsible: Bool, lineCount: Int) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (false, 0) }
        let lines = AgySwarmSnapshot.BoardMessage.countLines(in: trimmed)
        let collapsible = lines >= 6 || trimmed.utf8.count > 360 || trimmed.contains("```")
        return (collapsible, lines)
    }

    package func settled() async {
        await parseTask?.value
    }

    package func ensureBlocks(
        memberName: String,
        assignment: AgySwarmSnapshot.BoardMessage?,
        isAssignmentExpanded: Bool,
        entries: [ChatEntry],
        expandedEntries: Set<ChatEntryID>
    ) {
        if trackedMember != memberName {
            reset(to: memberName)
        }
        var missing: [(key: String, source: String)] = []
        for entry in entries.reversed() {
            switch entry.content {
            case .assistant(let msg):
                let collapse = Self.collapseInfo(for: msg.text)
                guard !collapse.isCollapsible || expandedEntries.contains(entry.id) else { continue }
                let key = "entry:\(entry.id.rawValue)"
                if blocksByKey[key]?.text != msg.text {
                    missing.append((key: key, source: msg.text))
                }
            case .reasoning(let reasoning) where expandedEntries.contains(entry.id):
                let key = "reasoning:\(entry.id.rawValue)"
                if blocksByKey[key]?.text != reasoning.text {
                    missing.append((key: key, source: reasoning.text))
                }
            default:
                break
            }
        }
        if isAssignmentExpanded, let assignment {
            let key = "assignment:\(assignment.seq)"
            if blocksByKey[key]?.text != assignment.text {
                missing.insert((key: key, source: assignment.text), at: 0)
            }
        }
        guard !missing.isEmpty else { return }
        let alreadyCovered = missing.allSatisfy { inFlightKeys[$0.key] == $0.source }
        if alreadyCovered, parseTask != nil { return }

        parseTask?.cancel()
        inFlightKeys = Dictionary(missing.map { ($0.key, $0.source) }, uniquingKeysWith: { first, _ in first })
        let targetMember = memberName
        let parser = self.parser

        parseTask = Task { [weak self] in
            await parser.parseBatch(missing) { [weak self] built in
                guard let self, self.trackedMember == targetMember else { return }
                var changed = false
                for item in built {
                    if self.inFlightKeys[item.key] == item.source {
                        self.inFlightKeys.removeValue(forKey: item.key)
                    }
                    if self.blocksByKey[item.key]?.text != item.source {
                        self.blocksByKey[item.key] = (item.source, item.blocks)
                        changed = true
                    }
                }
                if changed {
                    self.blocksRevision &+= 1
                }
            }
        }
    }

    package func buildState(
        memberName: String,
        member: AgySwarmSnapshot.Member?,
        assignment: AgySwarmSnapshot.BoardMessage?,
        isAssignmentExpanded: Bool,
        isLoading: Bool,
        failureMessage: String?,
        entries: [ChatEntry]?,
        expandedEntries: Set<ChatEntryID>,
        earlier: ChatSwarmEarlierSteps? = nil
    ) -> ChatSwarmListState<ChatSwarmWorkerItemID, ChatSwarmWorkerRow> {
        let _ = blocksRevision
        if trackedMember != memberName {
            reset(to: memberName)
        }
        var items: [ChatSwarmListItem<ChatSwarmWorkerItemID, ChatSwarmWorkerRow>] = []

        func append(
            id: ChatSwarmWorkerItemID,
            payload: ChatSwarmWorkerRow,
            spacing: CGFloat,
            seed: ChatRowSeed,
            extent: ChatRowExtent?,
            copyText: String?
        ) {
            let topSpacing = items.isEmpty ? 0 : spacing
            let revision: Int
            if let old = rowMemos[id], old.payload == payload, old.topSpacing == topSpacing {
                revision = old.revision
            } else {
                lastRowRevision &+= 1
                revision = lastRowRevision
                rowMemos[id] = RowMemo(payload: payload, topSpacing: topSpacing, revision: revision)
            }
            items.append(
                ChatSwarmListItem(
                    id: id,
                    payload: payload,
                    revision: revision,
                    topSpacing: topSpacing,
                    seed: seed,
                    extent: extent,
                    copyText: copyText))
        }

        if let member {
            append(
                id: .header,
                payload: .header(member),
                spacing: 14,
                seed: .user,
                extent: nil,
                copyText: nil)
        }

        if let assignment {
            let key = "assignment:\(assignment.seq)"
            let blocks = isAssignmentExpanded ? blocks(forKey: key, text: assignment.text) : nil
            let extent =
                isAssignmentExpanded
                ? ChatRowExtent(
                    textBytes: assignment.text.utf8.count,
                    blocks: max(1, blocks?.count ?? 2),
                    chrome: 72,
                    inset: 60)
                : ChatRowExtent(textBytes: min(assignment.text.utf8.count, 140), blocks: 1, chrome: 60, inset: 88)
            append(
                id: .assignment,
                payload: .assignment(post: assignment, isExpanded: isAssignmentExpanded, blocks: blocks),
                spacing: 14,
                seed: .assistant,
                extent: extent,
                copyText: assignment.text)
        }

        if isLoading, entries == nil {
            append(id: .statusNotice, payload: .loading, spacing: 14, seed: .system, extent: nil, copyText: nil)
        } else if let failureMessage, entries == nil {
            append(
                id: .statusNotice,
                payload: .failure(failureMessage),
                spacing: 14,
                seed: .assistant,
                extent: nil,
                copyText: failureMessage)
        } else if let entries, !entries.isEmpty {
            if let earlier {
                append(id: .earlier, payload: .earlier(earlier), spacing: 14, seed: .system, extent: nil, copyText: nil)
            }
            var followsTool = false
            for (idx, entry) in entries.enumerated() {
                guard Self.rendersEntry(entry) else { continue }
                let isExpanded = expandedEntries.contains(entry.id)
                let blocks: [ChatMarkdownBlock]?
                let seed: ChatRowSeed
                let extent: ChatRowExtent?
                let copyText: String?
                var isCollapsible = false
                var lineCount = 0

                switch entry.content {
                case .user(let msg):
                    let collapse = Self.collapseInfo(for: msg.displayText)
                    isCollapsible = collapse.isCollapsible
                    lineCount = collapse.lineCount
                    blocks = nil
                    seed = .user
                    if isCollapsible, !isExpanded {
                        extent = ChatRowExtent(
                            textBytes: min(msg.displayText.utf8.count, 160),
                            blocks: 1,
                            chrome: 46 + (msg.sender == nil ? 0 : 20),
                            inset: 64)
                    } else {
                        extent = ChatRowExtent(
                            textBytes: msg.displayText.utf8.count,
                            blocks: 1,
                            chrome: (isCollapsible ? 42 : 20) + (msg.sender == nil ? 0 : 20),
                            inset: 64)
                    }
                    copyText = msg.displayText
                case .assistant(let msg):
                    let collapse = Self.collapseInfo(for: msg.text)
                    isCollapsible = collapse.isCollapsible
                    lineCount = collapse.lineCount
                    let key = "entry:\(entry.id.rawValue)"
                    seed = .assistant
                    if isCollapsible, !isExpanded {
                        blocks = nil
                        extent = ChatRowExtent(
                            textBytes: min(msg.text.utf8.count, 180),
                            blocks: 1,
                            chrome: 48,
                            inset: 56)
                    } else {
                        blocks = self.blocks(forKey: key, text: msg.text)
                        extent = ChatRowExtent(
                            textBytes: msg.text.utf8.count,
                            blocks: max(1, blocks?.count ?? (1 + msg.text.utf8.count / 180)),
                            chrome: isCollapsible ? 48 : 12,
                            inset: isCollapsible ? 56 : 32)
                    }
                    copyText = msg.text
                case .reasoning(let reasoning):
                    let key = "reasoning:\(entry.id.rawValue)"
                    blocks = isExpanded ? self.blocks(forKey: key, text: reasoning.text) : nil
                    seed = .reasoning
                    extent =
                        isExpanded
                        ? ChatRowExtent(
                            textBytes: reasoning.text.utf8.count,
                            blocks: max(1, blocks?.count ?? 2),
                            chrome: 46,
                            inset: 32)
                        : nil
                    copyText = reasoning.text
                case .tool(let tool):
                    blocks = nil
                    seed = .tool
                    extent = nil
                    let parts = [tool.title, tool.subtitle, tool.preview?.text, tool.fileChanges?.copyText]
                        .compactMap { $0 }.filter { !$0.isEmpty }
                    copyText = parts.isEmpty ? nil : parts.joined(separator: "\n\n")
                case .notice(let notice):
                    blocks = nil
                    seed = .system
                    extent = nil
                    copyText = [notice.title, notice.detail].compactMap { $0 }.joined(separator: "\n")
                case .divider(let divider):
                    blocks = nil
                    seed = .system
                    extent = nil
                    copyText = divider.detail
                case .plan, .questions:
                    continue
                }

                let isTool = seed == .tool
                append(
                    id: .entry(entry.id),
                    payload: .entry(
                        entry,
                        isCollapsible: isCollapsible,
                        lineCount: lineCount,
                        isExpanded: isExpanded,
                        blocks: blocks),
                    spacing: idx == 0 ? 14 : (isTool && followsTool ? 6 : 10),
                    seed: seed,
                    extent: extent,
                    copyText: copyText?.isEmpty == true ? nil : copyText)
                followsTool = isTool
            }
        } else {
            if let earlier, entries != nil {
                append(id: .earlier, payload: .earlier(earlier), spacing: 14, seed: .system, extent: nil, copyText: nil)
            }
            append(id: .statusNotice, payload: .empty, spacing: 14, seed: .assistant, extent: nil, copyText: nil)
        }

        return ChatSwarmListState(generation: generation, items: items)
    }

    package func recordMeasuredHeight(_ height: ChatMeasuredHeight, for id: ChatSwarmWorkerItemID) {
        measuredHeights[id] = height
    }

    package func forgetMeasuredHeights(keeping kept: Set<ChatSwarmWorkerItemID>) {
        measuredHeights = measuredHeights.filter { kept.contains($0.key) }
    }

    private func blocks(forKey key: String, text: String) -> [ChatMarkdownBlock]? {
        guard let existing = blocksByKey[key], existing.text == text else { return nil }
        return existing.blocks
    }

    private func reset(to memberName: String) {
        parseTask?.cancel()
        parseTask = nil
        trackedMember = memberName
        blocksByKey.removeAll()
        inFlightKeys.removeAll()
        rowMemos.removeAll()
        measuredHeights.removeAll()
        generation &+= 1
        let oldParser = parser
        Task { await oldParser.reset() }
        parser = ChatSwarmMarkdownParser()
    }

    package static func rendersEntry(_ entry: ChatEntry) -> Bool {
        switch entry.content {
        case .reasoning(let r):
            return !r.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .divider(let d):
            return !(d.detail ?? "").isEmpty
        case .plan, .questions:
            return false
        case .user, .assistant, .tool, .notice:
            return true
        }
    }

    package init() {}
}


package struct ChatSwarmListItem<ItemID: Hashable & Sendable, Payload: Sendable>: Sendable {
    package let id: ItemID
    package let payload: Payload
    package let revision: Int
    package let topSpacing: CGFloat
    package let seed: ChatRowSeed
    package let extent: ChatRowExtent?
    package let copyText: String?

    package init(
        id: ItemID,
        payload: Payload,
        revision: Int,
        topSpacing: CGFloat,
        seed: ChatRowSeed,
        extent: ChatRowExtent?,
        copyText: String?
    ) {
        self.id = id
        self.payload = payload
        self.revision = revision
        self.topSpacing = topSpacing
        self.seed = seed
        self.extent = extent
        self.copyText = copyText
    }
}

package struct ChatSwarmListState<ItemID: Hashable & Sendable, Payload: Sendable>: Sendable {
    package let generation: Int
    package let items: [ChatSwarmListItem<ItemID, Payload>]

    package init(
        generation: Int,
        items: [ChatSwarmListItem<ItemID, Payload>]
    ) {
        self.generation = generation
        self.items = items
    }
}

package struct ChatSwarmScrollRequest<ItemID: Hashable & Sendable>: Equatable, Sendable {
    package let nonce: Int
    package let target: ItemID

    package init(
        nonce: Int,
        target: ItemID
    ) {
        self.nonce = nonce
        self.target = target
    }
}

