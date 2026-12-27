import CoreGraphics
import Foundation
import HeelerChatCore
import HeelerCore
import Observation

package enum ChatSwarmMessageID: Hashable, Sendable {
    case day(Int)
    case round(Int)
    case post(Int)
    case note
    case failure

    package var seq: Int? {
        if case .post(let seq) = self { seq } else { nil }
    }
}

package enum ChatSwarmNames {
    package static let agent = "coordinator"

    package static func shown(_ name: String) -> String {
        name == agent ? String(localized: "Agent") : name
    }
}

package struct ChatSwarmMessage: Equatable, Sendable {
    package let post: AgySwarmPost
    package let known: Set<Int>
    package let shownText: String
    package let images: [ChatSwarmShot]
    package let isLong: Bool
    package let opensAuthor: Bool

    package var author: String { post.isAgent ? String(localized: "Agent") : post.author }
    package var text: String { post.body.isEmpty ? post.text : post.body }
}

package enum ChatSwarmMessageNote: Equatable, Sendable {
    case reading
    case unreadable
    case empty
    case noMatches
}

package enum ChatSwarmMessageItem: Sendable {
    case day(Date)
    case round(String)
    case post(ChatSwarmMessage, isDivided: Bool)
    case note(ChatSwarmMessageNote)
    case failure(lastReadAt: Date?)
}

package struct ChatSwarmMessageChoices: Equatable, Sendable {
    package struct Choice: Equatable, Identifiable, Sendable {
        package let filter: ChatSwarmPanelState.Filter
        package let count: Int
        package var topic: String?
        package var isArchived = false

        package var id: ChatSwarmPanelState.Filter { filter }
    }

    package var total = 0
    package var kinds: [Choice] = []
    package var channels: [Choice] = []
    package var members: [Choice] = []
    package var others: [Choice] = []

    package init() {}

    package func count(of filter: ChatSwarmPanelState.Filter) -> Int {
        for choices in [kinds, channels, members, others] {
            if let choice = choices.first(where: { $0.filter == filter }) { return choice.count }
        }
        return 0
    }
}

package struct ChatSwarmMessagesInput: Equatable, Sendable {
    package struct Round: Equatable, Sendable {
        package var id: Int
        package var title: String
    }

    package struct Member: Equatable, Sendable {
        package var name: String
        package var isMonitor: Bool
    }

    package let swarmID: String?
    package let posts: [AgySwarmPost]
    package let filter: ChatSwarmPanelState.Filter?
    package let reading: AgySwarmEvidence.Reading
    package let rounds: [Round]
    package let channels: [AgySwarmSnapshot.Channel]
    package let members: [Member]
    package let working: [String]
    package let today: Date

    @MainActor
    package init(swarm: ChatSwarmModel, filter: ChatSwarmPanelState.Filter?, now: Date = .now) {
        swarmID = swarm.id
        posts = swarm.posts
        self.filter = filter
        reading = swarm.reading
        rounds = swarm.rounds.map { Round(id: $0.id, title: $0.title) }
        channels = swarm.channels
        members = swarm.members.map { Member(name: $0.name, isMonitor: $0.role == .monitor) }
        working = swarm.current?.tasks.map(\.member) ?? []
        today = Calendar.current.startOfDay(for: now)
    }
}

@MainActor
@Observable
package final class ChatSwarmMessagesModel {
    package typealias List = ChatSwarmListState<ChatSwarmMessageID, ChatSwarmMessageItem>
    package typealias Place = ChatSwarmListPlace<ChatSwarmMessageID>

    package struct Fold: Hashable, Sendable {
        package var isOpen = false
        package var quotes: Set<Int> = []
        package var openQuotes: Set<Int> = []

        package init() {}

        var isUntouched: Bool { !isOpen && quotes.isEmpty && openQuotes.isEmpty }
    }

    package private(set) var list = List(items: [])
    package private(set) var choices = ChatSwarmMessageChoices()
    package private(set) var isBuilt = false
    package private(set) var seen: Int?

    @ObservationIgnored package let heights = ChatSwarmHeightStore<ChatSwarmMessageID>()
    @ObservationIgnored private let builder = ChatSwarmMessagesBuilder()
    @ObservationIgnored private weak var panel: ChatSwarmPanelState?
    @ObservationIgnored private var input: ChatSwarmMessagesInput?
    @ObservationIgnored private var shown: ChatSwarmMessagesInput?
    @ObservationIgnored private var filters: [Int: ChatSwarmPanelState.Filter?] = [:]
    @ObservationIgnored private var measuredFolds: [String: Bool] = [:]
    @ObservationIgnored private var token = 0
    @ObservationIgnored private var disclosures = 0
    @ObservationIgnored private var handledReveal: Int?

    package init() {}

    package var hasUnseen: Bool {
        guard let seen, let newest = list.newest else { return false }
        return newest > seen
    }

    package func update(_ input: ChatSwarmMessagesInput, panel: ChatSwarmPanelState) {
        self.panel = panel
        guard self.input != input else { return }
        if let previous = self.input, previous.swarmID != input.swarmID {
            heights.removeAll()
            measuredFolds = [:]
            handledReveal = nil
        }
        self.input = input
        token += 1
        let token = token
        let builder = builder
        Task { [weak self] in
            let built = await builder.build(input)
            self?.show(built, of: input, token: token)
        }
    }

    package func fold(of seq: Int) -> Fold {
        folds(in: panel)[seq] ?? Fold()
    }

    package func toggle(_ seq: Int) {
        guard let panel else { return }
        Self.flip(Self.key(seq), in: &panel.openTexts)
        disclose(seq, keepsHeader: !panel.openTexts.contains(Self.key(seq)))
    }

    package func toggleQuote(_ cited: Int, in seq: Int) {
        guard let panel else { return }
        Self.flip(Self.key(cited, in: seq), in: &panel.openQuotes)
        disclose(seq, keepsHeader: false)
    }

    package func toggleQuoteText(_ cited: Int, in seq: Int) {
        guard let panel else { return }
        Self.flip(Self.key(cited, in: seq), in: &panel.openTexts)
        disclose(seq, keepsHeader: false)
    }

    package func folds(_ seq: Int, quote: Int? = nil) -> Bool? {
        measuredFolds[Self.key(seq, quote: quote)]
    }

    package func note(folds: Bool, _ seq: Int, quote: Int? = nil) {
        measuredFolds[Self.key(seq, quote: quote)] = folds
    }

    package func openingPlace(in list: List, isFirst: Bool) -> Place? {
        guard isBuilt, let panel else { return nil }
        if takesNewestReveal() {
            seen = list.newest
            return nil
        }
        let filter = filters[list.generation].flatMap { $0 }
        let saved = filter == nil ? panel.messagesPlace : isFirst ? panel.filteredPlace : nil
        guard let saved, !saved.isAtEnd, let item = saved.item, list.index[.post(item)] != nil else {
            seen = list.newest
            return nil
        }
        seen = saved.lastSeq ?? list.newest
        return Place(id: .post(item), distance: CGFloat(saved.offset), isAtEnd: false)
    }

    package func answersNewestReveal() -> Bool {
        guard isBuilt, let panel, let shown, shown.filter == panel.filter, !list.items.isEmpty else { return false }
        return takesNewestReveal()
    }

    private func takesNewestReveal() -> Bool {
        guard let request = panel?.revealRequest, request.reveal == .newest, handledReveal != request.nonce else {
            return false
        }
        handledReveal = request.nonce
        return true
    }

    package func keep(_ place: Place, generation: Int) {
        guard let panel, let filter = filters[generation] else { return }
        let kept = ChatSwarmPanelState.Place(
            item: place.id?.seq, offset: Double(place.distance), isAtEnd: place.isAtEnd, lastSeq: seen)
        if filter == nil {
            if panel.messagesPlace != kept { panel.messagesPlace = kept }
        } else if panel.filter == filter, panel.filteredPlace != kept {
            panel.filteredPlace = kept
        }
    }

    package func reachedEnd(of list: List) {
        guard list.generation == self.list.generation, let newest = list.newest, newest > (seen ?? .min) else { return }
        seen = newest
    }

    private func show(_ built: ChatSwarmMessagesBuilder.Built, of input: ChatSwarmMessagesInput, token: Int) {
        guard token == self.token else { return }
        var next = built.list
        next.generation = list.generation
        if !isBuilt || shown?.swarmID != input.swarmID || shown?.filter != input.filter {
            next.generation += 1
            filters = filters.filter { $0.key >= list.generation }
            filters[next.generation] = .some(input.filter)
        }
        next.version = list.version + 1
        next.folds = listFolds()
        next.disclosure = list.disclosure
        shown = input
        list = next
        if choices != built.choices { choices = built.choices }
        if !isBuilt { isBuilt = true }
    }

    private func disclose(_ seq: Int, keepsHeader: Bool) {
        disclosures += 1
        var next = list
        next.version += 1
        next.folds = listFolds()
        next.disclosure = List.Disclosure(nonce: disclosures, id: .post(seq), keepsHeader: keepsHeader)
        list = next
    }

    private func listFolds() -> [ChatSwarmMessageID: List.Fold] {
        var rows: [ChatSwarmMessageID: List.Fold] = [:]
        for (seq, fold) in folds(in: panel) where !fold.isUntouched {
            rows[.post(seq)] = List.Fold(revision: fold.hashValue, isOpen: fold.isOpen)
        }
        return rows
    }

    private func folds(in panel: ChatSwarmPanelState?) -> [Int: Fold] {
        guard let panel else { return [:] }
        var folds: [Int: Fold] = [:]
        for key in panel.openTexts {
            guard let place = Self.place(of: key) else { continue }
            if let quote = place.quote {
                folds[place.seq, default: Fold()].openQuotes.insert(quote)
            } else {
                folds[place.seq, default: Fold()].isOpen = true
            }
        }
        for key in panel.openQuotes {
            guard let place = Self.place(of: key), let quote = place.quote else { continue }
            folds[place.seq, default: Fold()].quotes.insert(quote)
        }
        return folds
    }

    private static let prefix = "post:"

    private static func key(_ seq: Int) -> String { "\(prefix)\(seq)" }

    private static func key(_ cited: Int, in seq: Int) -> String { "\(prefix)\(seq)#\(cited)" }

    private static func key(_ seq: Int, quote: Int?) -> String {
        quote.map { key($0, in: seq) } ?? key(seq)
    }

    private static func place(of key: String) -> (seq: Int, quote: Int?)? {
        guard key.hasPrefix(prefix) else { return nil }
        let parts = key.dropFirst(prefix.count).split(separator: "#", maxSplits: 1)
        guard let first = parts.first, let seq = Int(first) else { return nil }
        guard parts.count == 2 else { return (seq, nil) }
        return Int(parts[1]).map { (seq, $0) }
    }

    private static func flip(_ key: String, in keys: inout Set<String>) {
        if keys.remove(key) == nil { keys.insert(key) }
    }
}

actor ChatSwarmMessagesBuilder {
    struct Built: Sendable {
        var list: ChatSwarmMessagesModel.List
        var choices: ChatSwarmMessageChoices
    }

    private struct Memo {
        var message: ChatSwarmMessage
        var extent: ChatRowExtent
        var openExtent: ChatRowExtent
        var revision: Int
    }

    private struct Measure {
        var bytes = 0
        var lines = 0
        var paragraphs = 0
    }

    private static let postChrome: CGFloat = 44
    private static let shotsChrome: CGFloat = 122
    private static let lessChrome: CGFloat = 26
    private static let foldedLines = 4
    private static let longBytes = 330
    private static let imageMarks = [
        "avif", "bmp", "gif", "heic", "heif", "jpeg", "jpg", "png", "tif", "webp",
    ]

    private var swarmID: String?
    private var members: Set<String> = []
    private var memos: [Int: Memo] = [:]
    private var headings: [ChatSwarmMessageID: (text: String, revision: Int)] = [:]
    private var lastRevision = 0

    func build(_ input: ChatSwarmMessagesInput) -> Built {
        if swarmID != input.swarmID {
            swarmID = input.swarmID
            memos = [:]
            headings = [:]
        }
        members = Set(input.members.map(\.name))
        let seqs = Set(input.posts.map(\.seq))
        if memos.count > seqs.count { memos = memos.filter { seqs.contains($0.key) } }
        return Built(list: list(input, seqs: seqs), choices: choices(input))
    }

    private func list(_ input: ChatSwarmMessagesInput, seqs: Set<Int>) -> ChatSwarmMessagesModel.List {
        let calendar = Calendar.current
        let titles = Dictionary(input.rounds.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        let namesRounds = input.rounds.count > 1
        var items: [ChatSwarmListItem<ChatSwarmMessageID, ChatSwarmMessageItem>] = []
        items.reserveCapacity(input.posts.count + input.rounds.count + 2)
        var day = input.today
        var round = Int.min
        var newest: Int?
        var followsPost = false

        for post in input.posts where Self.matches(post, input.filter) {
            if let date = post.date, !calendar.isDate(date, inSameDayAs: day) {
                day = calendar.startOfDay(for: date)
                let text = "\(day.timeIntervalSinceReferenceDate) \(input.today.timeIntervalSinceReferenceDate)"
                items.append(heading(.day(post.seq), .day(day), text: text, chrome: 24))
                followsPost = false
            }
            if namesRounds, let id = post.roundID, id > round, let title = titles[id] {
                round = id
                items.append(heading(.round(post.seq), .round(title), text: title, chrome: 20))
                followsPost = false
            }
            items.append(row(post, seqs: seqs, isDivided: followsPost))
            followsPost = true
            newest = max(newest ?? post.seq, post.seq)
        }

        if newest == nil {
            let note: ChatSwarmMessageNote =
                if !input.posts.isEmpty {
                    .noMatches
                } else {
                    switch input.reading {
                    case .waiting: .reading
                    case .failed: .unreadable
                    case .current: .empty
                    }
                }
            items.append(heading(.note, .note(note), text: "\(note)", chrome: 76))
        }
        if !input.posts.isEmpty, case .failed(let lastReadAt) = input.reading {
            let text = lastReadAt.map { "\($0.timeIntervalSinceReferenceDate)" } ?? ""
            items.append(heading(.failure, .failure(lastReadAt: lastReadAt), text: text, chrome: 24))
        }
        return ChatSwarmMessagesModel.List(items: items, newest: newest)
    }

    private func row(
        _ post: AgySwarmPost, seqs: Set<Int>, isDivided: Bool
    ) -> ChatSwarmListItem<ChatSwarmMessageID, ChatSwarmMessageItem> {
        let memo = memo(of: post, seqs: seqs)
        return ChatSwarmListItem(
            id: .post(post.seq), payload: .post(memo.message, isDivided: isDivided),
            revision: memo.revision * 2 + (isDivided ? 1 : 0), extent: memo.extent, openExtent: memo.openExtent,
            copyText: memo.message.text)
    }

    private func heading(
        _ id: ChatSwarmMessageID, _ payload: ChatSwarmMessageItem, text: String, chrome: CGFloat
    ) -> ChatSwarmListItem<ChatSwarmMessageID, ChatSwarmMessageItem> {
        if headings[id]?.text != text { headings[id] = (text, nextRevision()) }
        return ChatSwarmListItem(
            id: id, payload: payload, revision: (headings[id]?.revision ?? 0) * 2,
            extent: ChatRowExtent(textBytes: 1, blocks: 1, chrome: chrome))
    }

    private func memo(of post: AgySwarmPost, seqs: Set<Int>) -> Memo {
        let known = Set(post.citations.filter { $0 != post.seq && seqs.contains($0) })
        let opensAuthor = !post.isAgent && members.contains(post.author)
        if let memo = memos[post.seq], memo.message.post == post, memo.message.known == known,
            memo.message.opensAuthor == opensAuthor
        {
            return memo
        }
        let text = post.body.isEmpty ? post.text : post.body
        let (shownText, shots) = ChatSwarmShotLines.split(text)
        let named = post.isAgent ? [] : Self.images(in: shownText)
        let images = shots + named.filter { path in !shots.contains { $0.path == path } }
            .map { ChatSwarmShot(path: $0) }
        let measure = Self.measure(shownText)
        let chrome = Self.postChrome + (images.isEmpty ? 0 : Self.shotsChrome)
        let isLong = measure.lines > 5 || measure.bytes > Self.longBytes
        let memo = Memo(
            message: ChatSwarmMessage(
                post: post, known: known, shownText: shownText, images: images, isLong: isLong,
                opensAuthor: opensAuthor),
            extent: ChatRowExtent(
                textBytes: measure.bytes, blocks: 1, chrome: chrome, minimumLines: measure.lines,
                lineLimit: Self.foldedLines),
            openExtent: ChatRowExtent(
                textBytes: measure.bytes, blocks: max(1, measure.paragraphs), chrome: chrome + Self.lessChrome,
                minimumLines: measure.lines),
            revision: nextRevision())
        memos[post.seq] = memo
        return memo
    }

    private func nextRevision() -> Int {
        lastRevision += 1
        return lastRevision
    }

    private func choices(_ input: ChatSwarmMessagesInput) -> ChatSwarmMessageChoices {
        var reports = 0
        var stalls = 0
        var everyone = 0
        var channelCounts: [String: Int] = [:]
        var named: [String: Int] = [:]
        var authors: [String] = []

        for post in input.posts {
            if Self.matches(post, .reports) { reports += 1 }
            if Self.matches(post, .stalls) { stalls += 1 }
            channelCounts[Self.channel(of: post), default: 0] += 1
            if post.mentionsAll { everyone += 1 }
            if !post.isAgent, !authors.contains(post.author) { authors.append(post.author) }
            for name in post.mentions.union([Self.author(of: post)]) {
                named[name, default: 0] += post.mentionsAll ? 0 : 1
            }
        }

        func choice(_ name: String) -> ChatSwarmMessageChoices.Choice? {
            let count = everyone + (named[name] ?? 0)
            return count > 0 ? .init(filter: .member(name), count: count) : nil
        }

        var result = ChatSwarmMessageChoices()
        result.total = input.posts.count
        if reports > 0 { result.kinds.append(.init(filter: .reports, count: reports)) }
        if stalls > 0 { result.kinds.append(.init(filter: .stalls, count: stalls)) }
        let main = AgySwarmParser.mainChannel
        let channels = input.channels.filter { $0.name != main }
        if !channels.isEmpty {
            result.channels.append(.init(filter: .channel(main), count: channelCounts[main] ?? 0))
            for channel in channels {
                result.channels.append(
                    .init(
                        filter: .channel(channel.name), count: channelCounts[channel.name] ?? 0,
                        topic: channel.topic.isEmpty ? nil : channel.topic, isArchived: channel.isArchived))
            }
        }
        var listed: Set<String> = [ChatSwarmNames.agent]
        if let agent = choice(ChatSwarmNames.agent) { result.members.append(agent) }
        for name in input.working where listed.insert(name).inserted {
            if let member = choice(name) { result.members.append(member) }
        }
        let monitors = Set(input.members.lazy.filter(\.isMonitor).map(\.name))
        let roster = input.members.map(\.name).filter { named[$0] != nil }
        let rest = (roster + authors).filter { listed.insert($0).inserted }
        for name in rest.filter({ !monitors.contains($0) }) + rest.filter(monitors.contains) {
            if let other = choice(name) { result.others.append(other) }
        }
        return result
    }

    static func matches(_ post: AgySwarmPost, _ filter: ChatSwarmPanelState.Filter?) -> Bool {
        switch filter {
        case nil: true
        case .reports: post.kind == .report && !post.isAgent
        case .stalls: post.kind == .stall
        case .channel(let name): channel(of: post) == name
        case .member(let name): author(of: post) == name || post.mentionsAll || post.mentions.contains(name)
        }
    }

    private static func author(of post: AgySwarmPost) -> String {
        post.isAgent ? ChatSwarmNames.agent : post.author
    }

    private static func channel(of post: AgySwarmPost) -> String {
        post.channel.isEmpty ? AgySwarmParser.mainChannel : post.channel
    }

    private static func images(in text: String) -> [String] {
        guard namesImage(text) else { return [] }
        return ChatRow.computeMessageImages(for: .assistant(source: text, blocks: ChatMarkdown.blocks(from: text)))
            .filter { $0.mediaKind == .image && ChatSwarmShotLines.namesFile($0.path) }
            .map(\.path)
    }

    private static func namesImage(_ text: String) -> Bool {
        var rest = text.utf8[...]
        while let dot = rest.firstIndex(of: 0x2E) {
            rest = rest[rest.index(after: dot)...]
            let mark = String(decoding: rest.prefix(4), as: UTF8.self).lowercased()
            if imageMarks.contains(where: { mark.hasPrefix($0) }) { return true }
        }
        return false
    }

    private static func measure(_ text: String) -> Measure {
        var measure = Measure()
        var line = 0
        var isAfterBlank = true
        func endLine() {
            if line > 0 {
                measure.lines += 1
                if isAfterBlank { measure.paragraphs += 1 }
            }
            isAfterBlank = line == 0
            line = 0
        }
        for byte in text.utf8 {
            measure.bytes += 1
            switch byte {
            case 0x0A: endLine()
            case 0x20, 0x09, 0x0D: break
            default: line += 1
            }
        }
        endLine()
        return measure
    }
}
