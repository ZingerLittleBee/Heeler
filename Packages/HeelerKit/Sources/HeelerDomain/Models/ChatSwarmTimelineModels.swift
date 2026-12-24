import CoreGraphics
import Foundation
import HeelerChatCore
import HeelerCore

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

    private struct Parsed {
        var source: String
        var blocks: [ChatMarkdownBlock]
        var used: Int
    }

    private static let capacity = 120

    private var cache: [String: Parsed] = [:]
    private var clock = 0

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
            chunk.append(Entry(key: key, source: source, blocks: blocks(forKey: key, source: source)))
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

    private func blocks(forKey key: String, source: String) -> [ChatMarkdownBlock] {
        clock += 1
        if let parsed = cache[key], parsed.source == source {
            cache[key]?.used = clock
            return parsed.blocks
        }
        let blocks = ChatMarkdown.blocks(from: source)
        cache[key] = Parsed(source: source, blocks: blocks, used: clock)
        if cache.count > Self.capacity, let oldest = cache.min(by: { $0.value.used < $1.value.used })?.key {
            cache.removeValue(forKey: oldest)
        }
        return blocks
    }
}

package struct ChatSwarmListItem<ItemID: Hashable & Sendable, Payload: Sendable>: Sendable {
    package let id: ItemID
    package let payload: Payload
    package let revision: Int
    package let extent: ChatRowExtent
    package let openExtent: ChatRowExtent?
    package let copyText: String?

    package init(
        id: ItemID,
        payload: Payload,
        revision: Int,
        extent: ChatRowExtent,
        openExtent: ChatRowExtent? = nil,
        copyText: String? = nil
    ) {
        self.id = id
        self.payload = payload
        self.revision = revision
        self.extent = extent
        self.openExtent = openExtent
        self.copyText = copyText
    }
}

package struct ChatSwarmListState<ItemID: Hashable & Sendable, Payload: Sendable>: Sendable {
    package struct Disclosure: Equatable, Sendable {
        package let nonce: Int
        package let id: ItemID
        package let keepsHeader: Bool

        package init(nonce: Int, id: ItemID, keepsHeader: Bool) {
            self.nonce = nonce
            self.id = id
            self.keepsHeader = keepsHeader
        }
    }

    package struct Fold: Equatable, Sendable {
        package let revision: Int
        package let isOpen: Bool

        package init(revision: Int, isOpen: Bool) {
            self.revision = revision
            self.isOpen = isOpen
        }
    }

    package let items: [ChatSwarmListItem<ItemID, Payload>]
    package let ids: [ItemID]
    package let index: [ItemID: Int]
    package let newest: Int?
    package var generation: Int
    package var version: Int
    package var folds: [ItemID: Fold]
    package var disclosure: Disclosure?

    package init(
        items: [ChatSwarmListItem<ItemID, Payload>],
        newest: Int? = nil,
        generation: Int = 0,
        version: Int = 0,
        folds: [ItemID: Fold] = [:],
        disclosure: Disclosure? = nil
    ) {
        self.items = items
        let ids = items.map(\.id)
        self.ids = ids
        self.index = Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        self.newest = newest
        self.generation = generation
        self.version = version
        self.folds = folds
        self.disclosure = disclosure
    }

    package func item(_ id: ItemID) -> ChatSwarmListItem<ItemID, Payload>? {
        index[id].map { items[$0] }
    }

    package func revision(of item: ChatSwarmListItem<ItemID, Payload>) -> Int {
        guard let fold = folds[item.id] else { return item.revision }
        var hasher = Hasher()
        hasher.combine(item.revision)
        hasher.combine(fold.revision)
        return hasher.finalize()
    }

    package func extent(of item: ChatSwarmListItem<ItemID, Payload>) -> ChatRowExtent {
        folds[item.id]?.isOpen == true ? item.openExtent ?? item.extent : item.extent
    }
}

package struct ChatSwarmListPlace<ItemID: Hashable & Sendable>: Equatable, Sendable {
    package var id: ItemID?
    package var distance: CGFloat
    package var isAtEnd: Bool

    package init(id: ItemID?, distance: CGFloat, isAtEnd: Bool) {
        self.id = id
        self.distance = distance
        self.isAtEnd = isAtEnd
    }
}

@MainActor
package final class ChatSwarmHeights<ItemID: Hashable & Sendable> {
    private struct Key: Hashable {
        var id: ItemID
        var revision: Int
    }

    fileprivate let width: CGFloat
    fileprivate let category: String
    fileprivate var used = 0
    fileprivate weak var fallback: ChatSwarmHeights<ItemID>?
    private var heights: [Key: CGFloat] = [:]

    fileprivate init(width: CGFloat, category: String) {
        self.width = width
        self.category = category
    }

    fileprivate var count: Int { heights.count }

    package func height(of id: ItemID, revision: Int) -> CGFloat? {
        let key = Key(id: id, revision: revision)
        return heights[key] ?? fallback?.heights[key]
    }

    package func record(_ height: CGFloat, of id: ItemID, revision: Int) {
        heights[Key(id: id, revision: revision)] = height
    }
}

@MainActor
package final class ChatSwarmHeightStore<ItemID: Hashable & Sendable> {
    private var tables: [ChatSwarmHeights<ItemID>] = []
    private var clock = 0

    package init() {}

    package func heights(width: CGFloat, category: String) -> ChatSwarmHeights<ItemID> {
        clock += 1
        if let table = tables.first(where: { $0.width == width && $0.category == category }) {
            table.used = clock
            table.fallback = nearest(to: table)
            return table
        }
        let table = ChatSwarmHeights<ItemID>(width: width, category: category)
        table.used = clock
        table.fallback = nearest(to: table)
        tables.append(table)
        if tables.count > 24, let oldest = tables.indices.min(by: { tables[$0].used < tables[$1].used }) {
            tables.remove(at: oldest)
        }
        return table
    }

    package func removeAll() {
        tables.removeAll()
    }

    private func nearest(to table: ChatSwarmHeights<ItemID>) -> ChatSwarmHeights<ItemID>? {
        tables
            .filter { $0 !== table && $0.category == table.category && abs($0.width - table.width) < 40 }
            .max { $0.count < $1.count }
    }
}
