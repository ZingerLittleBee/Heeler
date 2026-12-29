import Foundation
import HeelerCore

package struct GrokStoreRecordSource: ChatTranscriptSource {
    package struct Budgets: Sendable {
        package var tail = 256 << 10
        package var poll = 512 << 10
        package var olderPage = 256 << 10
        package var olderMaximumPage = 512 << 10
        package var olderSearch = 4 << 20
        package var itemLimit = 512 << 10

        package init() {}
    }

    private struct HeldTurn {
        var turn: GrokStoreTranslator.Turn
        var lowestItem: Int
        var prompt: (item: GrokStoreRecords.Item, text: String?)?
        var lastCall: (item: Int, isRejected: Bool)?
        var settledCalls: Set<String> = []
        var unanswered: [Int: GrokStoreRecords.Item] = [:]
        var loose: [UInt64: Data] = [:]

        init(_ turn: GrokStoreTranslator.Turn) {
            self.turn = turn
            lowestItem = turn.itemCount
        }
    }

    package let session: String
    package let path: String
    package let budgets: Budgets
    private var root: String?
    private var turnRange = 0..<0
    private var turns: [Int: HeldTurn] = [:]
    private var shellTurns: Set<Int> = []
    private var hashes: [GrokStorePosition: String] = [:]
    private var low: GrokStorePosition?
    private var pendingCalls: [GrokStoreTranslator.PendingCall] = []
    private var shellEnds: [Data] = []
    private var sentShellEnds: [UInt64: Data] = [:]
    private var backgroundCalls: [String: GrokStorePosition] = [:]
    private var olderSearchRead = 0

    package init(session: String, path: String, budgets: Budgets = Budgets()) {
        self.session = session
        self.path = path
        self.budgets = budgets
    }

    package var head: Data? { Data(session.utf8) }
    package var readOffset: UInt64 {
        turns[turnRange.upperBound - 1].map { GrokStoreTranslator.turnEnd($0.turn) }
            ?? GrokStoreTranslator.turnStart(turnRange.upperBound)
    }
    package var hasUnreadRecords: Bool { false }

    package var windowStart: UInt64? {
        guard root != nil else { return nil }
        guard let low, low > GrokStorePosition(turn: turnRange.lowerBound, item: 0) else { return 0 }
        return GrokStoreTranslator.windowOffset(of: low)
    }

    package var hasOlder: Bool { (windowStart ?? 0) > 0 }
    package var olderPageLengths: (first: Int, maximum: Int) { (budgets.olderPage, budgets.olderMaximumPage) }
    package var automaticOlderSearch: Int? { nil }
    package var olderSearchExhausted: Bool { olderSearchRead >= budgets.olderSearch }

    package var promptHashes: Set<String> {
        Set(hashes.filter { $0.key.item == 0 }.values)
    }

    package mutating func beginOlderSearch() {
        olderSearchRead = 0
    }

    package mutating func open(_ files: ChatHostFiles) async throws -> [ChatLine]? {
        try await readTail(files)
    }

    package mutating func poll(_ files: ChatHostFiles) async throws -> TranscriptFollower.Change {
        guard let root else { return try await startOver(files) }
        let newest = turnRange.upperBound - 1
        let isEmpty = turnRange.isEmpty
        let held = isEmpty ? nil : turns[newest]
        let cursor = GrokStoreCursor(
            root: root, turn: isEmpty ? turnRange.lowerBound : newest,
            items: held?.unanswered.keys.min() ?? held?.turn.itemCount ?? 0, budget: budgets.poll)
        switch try await query(files, .poll(cursor)) {
        case .unchanged:
            return .unchanged
        case .sessionMissing:
            return .missing
        case .unavailable(let problem):
            throw Self.unavailable(problem)
        case .records(let records):
            guard let range = records.turnRange else { throw Self.unreadableRoot }
            guard !records.overflow, continues(records, range: range, cursor: cursor, isEmpty: isEmpty) else {
                return try await startOver(files)
            }
            self.root = records.root
            turnRange = range
            pendingCalls = GrokStoreTranslator.pendingCalls(records.pendingCalls)
            shellEnds = records.shellEnds
            let texts = try await promptTexts(records, files: files)
            let lines = take(records, texts: texts)
            return lines.isEmpty ? .unchanged : .appended(lines)
        }
    }

    package mutating func loadOlder(_ files: ChatHostFiles, length: Int?, limit: Int?) async throws
        -> TranscriptFollower.OlderPage
    {
        guard hasOlder, let low else { return .headReached }
        var budget = min(max(budgets.olderPage, length ?? 0), budgets.olderMaximumPage)
        for _ in 0..<Self.attempts {
            switch try await query(files, .older(before: low, budget: budget)) {
            case .records(let records) where records.overflow:
                budget /= 2
            case .records(let records):
                guard !records.items.isEmpty || !records.turns.isEmpty else {
                    self.low = GrokStorePosition(turn: turnRange.lowerBound, item: 0)
                    return .headReached
                }
                let texts = try await promptTexts(records, files: files)
                olderSearchRead += records.items.reduce(0) { $0 + $1.head.count }
                return .lines(take(records, texts: texts))
            case .sessionMissing:
                return .missing
            case .unavailable(let problem):
                throw Self.unavailable(problem)
            case .unchanged:
                throw Self.unexpectedUnchanged
            }
        }
        throw Self.tooLarge
    }

    package func line(at reference: ChatOutputReference, files: ChatHostFiles) async throws -> ChatLine? {
        guard let position = GrokStoreTranslator.position(at: reference.offset), let hash = hashes[position],
            let item = try await item(hash, limit: budgets.itemLimit, files: files)
        else { return nil }
        let turn = GrokStoreTranslator.Turn(
            GrokStoreRecords.Turn(index: position.turn, kind: shellTurns.contains(position.turn) ? .shell : .agent))
        if let line = GrokStoreTranslator.promptLines(of: turn, item: item).first(where: { $0.offset == reference.offset }) {
            return line
        }
        func step(_ item: GrokStoreRecords.Item) -> GrokStoreTranslator.Step {
            var item = item
            item.position = position
            return GrokStoreTranslator.step(item, in: turn)
        }
        var found = step(item)
        if let full = found.fullStep, let whole = try await self.item(full, limit: budgets.itemLimit, files: files) {
            let read = step(whole)
            if !read.lines.isEmpty { found = read }
        }
        return found.lines.first { $0.offset == reference.offset }
    }

    private mutating func startOver(_ files: ChatHostFiles) async throws -> TranscriptFollower.Change {
        guard let lines = try await readTail(files) else { return .missing }
        return .reset(lines, replaced: false)
    }

    private mutating func readTail(_ files: ChatHostFiles) async throws -> [ChatLine]? {
        var budget = budgets.tail
        for _ in 0..<Self.attempts {
            switch try await query(files, .tail(budget: budget, turns: GrokStoreProbe.turnsPerRead)) {
            case .records(let records) where records.overflow:
                budget /= 2
            case .records(let records):
                guard let range = records.turnRange else { throw Self.unreadableRoot }
                let texts = try await promptTexts(records, files: files)
                root = records.root
                turnRange = range
                turns = [:]
                shellTurns = []
                hashes = [:]
                low = nil
                pendingCalls = GrokStoreTranslator.pendingCalls(records.pendingCalls)
                shellEnds = records.shellEnds
                sentShellEnds = [:]
                backgroundCalls = [:]
                let directory = records.workspace.flatMap(GrokStoreTranslator.directoryLine(workspace:))
                return [directory].compactMap(\.self) + take(records, texts: texts)
            case .sessionMissing:
                return nil
            case .unavailable(let problem):
                throw Self.unavailable(problem)
            case .unchanged:
                throw Self.unexpectedUnchanged
            }
        }
        throw Self.tooLarge
    }

    private func continues(
        _ records: GrokStoreRecords, range: Range<Int>, cursor: GrokStoreCursor, isEmpty: Bool
    ) -> Bool {
        guard range.lowerBound == turnRange.lowerBound || isEmpty,
            records.turns.map(\.index) == Array(max(cursor.turn, range.lowerBound)..<max(cursor.turn, range.upperBound))
        else { return false }
        guard !isEmpty else { return true }
        guard let current = records.turns.first, current.itemCount >= cursor.items else { return false }
        return records.held.allSatisfy { position, hash in hashes[position].map { $0 == hash } ?? true }
    }

    private mutating func take(_ records: GrokStoreRecords, texts: [String: String]) -> [ChatLine] {
        var lines: [ChatLine] = []
        var touched = Set(records.turns.map(\.index))
        for record in records.turns {
            let turn = GrokStoreTranslator.Turn(record)
            if turns[record.index] == nil {
                turns[record.index] = HeldTurn(turn)
            } else {
                turns[record.index]?.turn = turn
            }
            if record.kind == .shell { shellTurns.insert(record.index) }
        }
        for item in records.items {
            let position = item.position
            guard var held = turns[position.turn] else { continue }
            touched.insert(position.turn)
            hashes[position] = item.hash
            held.lowestItem = min(held.lowestItem, position.item)
            held.unanswered[position.item] = nil
            if held.turn.opensWithPrompt, position.item == 0 {
                held.prompt = (item, texts[item.hash])
            } else {
                let step = GrokStoreTranslator.step(item, in: held.turn)
                if step.isUnanswered {
                    held.unanswered[position.item] = item
                } else {
                    lines += step.lines
                }
                if let id = step.callID {
                    held.settledCalls.insert(id)
                    if step.isBackgrounded { backgroundCalls[id] = position }
                    if position.item > held.lastCall?.item ?? -1 { held.lastCall = (position.item, step.isRejected) }
                }
            }
            turns[position.turn] = held
        }
        let placed = Set(lines.map(\.offset))
        for index in touched {
            lines += refresh(index, placed: placed)
        }
        lines += refreshShellEnds()
        if let lowest = touched.min(), let held = turns[lowest] {
            let reached = GrokStorePosition(turn: lowest, item: held.turn.itemCount == 0 ? 0 : held.lowestItem)
            low = low.map { min($0, reached) } ?? reached
        }
        turns = turns.filter { $0.key == low?.turn || $0.key == turnRange.upperBound - 1 }
        return lines.sorted { $0.offset < $1.offset }
    }

    private mutating func refresh(_ index: Int, placed: Set<UInt64>) -> [ChatLine] {
        guard let held = turns[index] else { return [] }
        var lines = held.prompt.map {
            GrokStoreTranslator.promptLines(of: held.turn, item: $0.item, text: $0.text)
        } ?? []
        lines += GrokStoreTranslator.endLines(
            of: held.turn, isRejected: held.lastCall?.isRejected ?? false, from: held.lowestItem)
        let waiting = index == turnRange.upperBound - 1 && held.turn.ending == nil ? pendingCalls : []
        lines += held.unanswered.values.flatMap { item in
            let step = GrokStoreTranslator.step(item, in: held.turn)
            return waiting.contains { $0.id == step.callID } ? step.waitingLines : step.lines
        }
        lines += GrokStoreTranslator.pendingLines(
            waiting.filter { !held.settledCalls.contains($0.id) }, after: held.turn)
        let loose = Dictionary(lines.map { ($0.offset, $0.data) }, uniquingKeysWith: { $1 })
        turns[index]?.loose = loose
        let gone = held.loose.keys.filter { loose[$0] == nil && !placed.contains($0) }
        return lines.filter { held.loose[$0.offset] != $0.data } + gone.map(GrokStoreTranslator.blank(at:))
    }

    private mutating func refreshShellEnds() -> [ChatLine] {
        let lines = shellEnds.compactMap { entry in
            GrokStoreTranslator.shellEnd(entry) { backgroundCalls[$0] }
        }.filter { sentShellEnds[$0.offset] != $0.data }
        for line in lines { sentShellEnds[line.offset] = line.data }
        return lines
    }

    private static let attempts = 3
    private static let promptsReadPerPage = 8

    private static let tooLarge = TransportError.hostStoreUnreadable(
        detail: String(localized: "Grok Build's conversation is too large to read in one query."))

    private static let unexpectedUnchanged = TransportError.malformedResponse(
        String(localized: "Grok Build's store answered a read with an unchanged conversation"))

    private static let unreadableRoot = unavailable(.layout(missing: ["root"]))

    private func query(_ files: ChatHostFiles, _ kind: GrokStoreQuery.Kind) async throws -> GrokStoreQueryResponse {
        guard let queryGrokStore = files.queryGrokStore else {
            throw TransportError.hostFeatureUnavailable(feature: String(localized: "Chat"))
        }
        let database = WindowsStagePath.windowsPath(fromSFTP: path) ?? path
        return try await queryGrokStore(GrokStoreQuery(database: database, kind: kind))
    }

    private func item(_ hash: String, limit: Int, files: ChatHostFiles) async throws -> GrokStoreRecords.Item? {
        guard case .records(let records) = try await query(files, .item(hash: hash, limit: limit)) else { return nil }
        return records.items.first
    }

    private func promptTexts(_ records: GrokStoreRecords, files: ChatHostFiles) async throws -> [String: String] {
        var texts: [String: String] = [:]
        let opened = Set(records.turns.filter { $0.kind == .agent && $0.opensWithPrompt }.map(\.index))
            .union(turns.values.filter { $0.turn.kind == .agent && $0.turn.opensWithPrompt }.map(\.turn.index))
        for item in records.items where item.position.item == 0 && opened.contains(item.position.turn) {
            let (text, reference) = GrokStoreTranslator.promptText(item)
            guard text == nil, let reference, texts.count < Self.promptsReadPerPage else { continue }
            if let blob = try await self.item(reference, limit: GrokStoreProbe.promptLimit, files: files) {
                texts[item.hash] = String(decoding: blob.head, as: UTF8.self)
            }
        }
        return texts
    }

    package static func unavailable(_ problem: OpenCodeStoreProblem) -> ChatSourceUnavailable {
        ChatSourceUnavailable(reason: .sessionStore(.grok, ChatSessionStoreProblem(problem)))
    }
}
