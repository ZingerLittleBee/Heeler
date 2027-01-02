import Foundation

package struct GrokStorePosition: Comparable, Hashable, Sendable {
    package var turn: Int
    package var item: Int

    package init(turn: Int, item: Int) {
        self.turn = turn
        self.item = item
    }

    package static func < (left: GrokStorePosition, right: GrokStorePosition) -> Bool {
        (left.turn, left.item) < (right.turn, right.item)
    }
}

package struct GrokStoreCursor: Equatable, Sendable {
    package var root: String
    package var turn: Int
    package var items: Int
    package var budget: Int

    package init(root: String, turn: Int, items: Int, budget: Int) {
        self.root = root
        self.turn = turn
        self.items = items
        self.budget = budget
    }
}

package struct GrokStoreQuery: Equatable, Sendable {
    package enum Kind: Equatable, Sendable {
        case tail(budget: Int, turns: Int)
        case poll(GrokStoreCursor)
        case older(before: GrokStorePosition, budget: Int)
        case item(hash: String, limit: Int)
    }

    package var database: String
    package var kind: Kind

    package init(database: String, kind: Kind) {
        self.database = database
        self.kind = kind
    }
}

package enum GrokStoreQueryResponse: Equatable, Sendable {
    case unchanged
    case records(GrokStoreRecords)
    case sessionMissing
    case unavailable(OpenCodeStoreProblem)
}

package struct GrokStoreRecords: Equatable, Sendable {
    package struct Turn: Equatable, Sendable {
        package enum Kind: Equatable, Sendable {
            case agent
            case shell
            case other
        }

        package var index: Int
        package var kind: Kind
        package var opensWithPrompt: Bool
        package var itemCount: Int
        package var header: Data

        package init(index: Int, kind: Kind, opensWithPrompt: Bool = false, itemCount: Int = 0, header: Data = Data()) {
            self.index = index
            self.kind = kind
            self.opensWithPrompt = opensWithPrompt
            self.itemCount = itemCount
            self.header = header
        }
    }

    package struct Item: Equatable, Sendable {
        package var position: GrokStorePosition
        package var hash: String
        package var size: Int
        package var head: Data
        package var tail: Data

        package var isCut: Bool { size > head.count }
    }

    package var root: String
    package var turnRange: Range<Int>?
    package var turns: [Turn] = []
    package var items: [Item] = []
    package var held: [GrokStorePosition: String] = [:]
    package var pendingCalls: [Data] = []
    package var shellEnds: [Data] = []
    package var workspace: String?
    package var overflow = false
    package var ignoredLines = 0

    package init(root: String) {
        self.root = root
    }
}

package protocol GrokStoreReading: Sendable {
    func queryGrokStore(_ query: GrokStoreQuery) async throws -> GrokStoreQueryResponse
}

package extension GrokStoreReading {
    func queryGrokStore(_ query: GrokStoreQuery) async throws -> GrokStoreQueryResponse {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Chat"))
    }
}
