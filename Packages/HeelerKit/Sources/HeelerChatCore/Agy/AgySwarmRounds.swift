import Foundation
import HeelerCore

struct AgySwarmTaskPlan: Equatable, Sendable {
    var id: Int
    var member: String
    var helps: String?
    var openedBy: Int
    var openedAt: Date?
    var title = ""
    var reports: [Int] = []
    var lastMessage: Int?
    var additions: [Int] = []
    var isStopped = false
    var awaits: [String] = []

    var finalReport: Int? { reports.last }
}

struct AgySwarmRoundPlan: Equatable, Sendable {
    var id: Int
    var startedAt: Date?
    var title = ""
    var closings: [Int] = []
    var closedAt: Date?
    var awaitsReply = false
    var isLeft = false
    var conclusion: String?
    var lastReportAt: Date?
    var tasks: [AgySwarmTaskPlan] = []
    var candidates: [AgySwarmTaskPlan] = []
    var titles: [String: String] = [:]
    var threads: [AgySwarmCoordinatorDigest.Plan.Thread] = []
    var sections: [AgySwarmRound.Section] = []
    var narrator: String?
    var narration: String?
    var mentioned: [String: Int] = [:]
    var lastAddressedAt: Date?

    fileprivate var titleMessage: Int?
    fileprivate var windowMessage: Int?

    var isClosed: Bool { !closings.isEmpty }

    func section(of tasks: [(id: Int, member: String, helps: String?)]) -> [AgySwarmRound.Section] {
        Self.sections(tasks, threads: threads)
    }

    static func sections(
        _ tasks: [(id: Int, member: String, helps: String?)], threads: [AgySwarmCoordinatorDigest.Plan.Thread]
    ) -> [AgySwarmRound.Section] {
        let flat = [AgySwarmRound.Section(title: nil, taskIDs: tasks.map(\.id))]
        guard tasks.count >= 6, threads.count >= 2 else { return flat }
        var owners: [String: Int] = [:]
        for (offset, thread) in threads.enumerated() {
            for member in thread.members where owners[member] == nil { owners[member] = offset }
        }
        var groups: [Int: [Int]] = [:]
        for task in tasks {
            guard let owner = owners[task.member] ?? task.helps.flatMap({ owners[$0] }) else { continue }
            groups[owner, default: []].append(task.id)
        }
        let kept = groups.filter { $0.value.count >= 2 }
        guard kept.count >= 2 else { return flat }
        var sections = kept.keys.sorted().map { offset in
            AgySwarmRound.Section(title: .thread(threads[offset].title), taskIDs: kept[offset] ?? [])
        }
        let placed = Set(kept.values.joined())
        let rest = tasks.map(\.id).filter { !placed.contains($0) }
        if !rest.isEmpty { sections.append(AgySwarmRound.Section(title: .other, taskIDs: rest)) }
        return sections
    }
}

struct AgySwarmRoundFolder {
    static let sharedPostStride = 1_000_000
    static let wokenOffset = 500
    static let unassignedOffset = 900

    private var index: AgySwarmPostIndex
    private let names: AgySwarmNames
    private let coordinator: AgySwarmCoordinatorDigest
    private let killDates: [String: Date]
    private let killedNames: Set<String>
    private var rounds: [AgySwarmRoundPlan] = []
    private var nextMessage = 0
    private var latestMessage: Int?
    private var pendingMessage: Int?
    private var unservedMessage: Int?
    private var takenIDs: Set<Int> = []
    private var answers: [String: [String: Int]] = [:]
    private var broadcasts: [String: Int] = [:]
    private var latestReports: [String: Int] = [:]

    static func rounds(
        in index: inout AgySwarmPostIndex, members: [AgySwarmEvidence.Member],
        coordinator: AgySwarmCoordinatorDigest, kills: [String: Date]
    ) -> [AgySwarmRoundPlan] {
        var folder = AgySwarmRoundFolder(
            index: index, coordinator: coordinator, killDates: kills,
            killedNames: Set(members.filter(\.isKilled).map(\.name)))
        for entry in index.entries { folder.take(entry) }
        folder.finish(members: members)
        index = folder.index
        return folder.rounds
    }

    static func wokenID(of name: String, by entry: AgySwarmPostIndex.Entry) -> Int {
        let rank = entry.mentions.filter { $0 < name }.count
        return (wokenOffset + rank) * sharedPostStride + entry.source.seq
    }

    private init(
        index: AgySwarmPostIndex, coordinator: AgySwarmCoordinatorDigest, killDates: [String: Date],
        killedNames: Set<String>
    ) {
        self.index = index
        names = index.names
        self.coordinator = coordinator
        self.killDates = killDates
        self.killedNames = killedNames
    }

    private mutating func take(_ entry: AgySwarmPostIndex.Entry) {
        let post = entry.source
        readMessages(until: post.date)
        if names.isAgent(post.author) {
            takeFromAgent(entry)
        } else if names.isWorker(post.author), names.named(post.author) != nil {
            takeFromWorker(entry)
        } else {
            return
        }
        for name in entry.mentions where name != post.author { answers[name, default: [:]][post.author] = post.seq }
        if entry.mentionsAll { broadcasts[post.author] = post.seq }
        guard let last = rounds.indices.last else { return }
        for name in entry.mentions
        where name != post.author && names.isWorker(name) && rounds[last].mentioned[name] == nil {
            rounds[last].mentioned[name] = post.seq
        }
    }

    private mutating func readMessages(until date: Date?) {
        let messages = coordinator.userMessages
        while nextMessage < messages.count {
            if let sent = messages[nextMessage].date {
                guard let date, sent <= date else { return }
            }
            latestMessage = nextMessage
            if pendingMessage == nil { pendingMessage = nextMessage }
            if unservedMessage == nil { unservedMessage = nextMessage }
            nextMessage += 1
        }
    }

    private mutating func takeFromAgent(_ entry: AgySwarmPostIndex.Entry) {
        let workers = entry.opening.names.filter { names.isWorker($0) }
        if entry.source.isBrief {
            for (offset, name) in workers.enumerated() { open(name, by: entry, offset: offset) }
        } else if entry.opening.tag == .done {
            if workers.isEmpty { close(with: entry) }
        } else {
            for (offset, name) in workers.enumerated() { address(name, by: entry, offset: offset) }
        }
        if !workers.isEmpty || entry.opening.addressesAll, let last = rounds.indices.last {
            rounds[last].lastAddressedAt = entry.source.date
        }
    }

    private mutating func takeFromWorker(_ entry: AgySwarmPostIndex.Entry) {
        let author = entry.source.author
        if entry.source.isBrief {
            let workers = entry.opening.names.filter { names.isWorker($0) && $0 != author }
            for (offset, name) in workers.enumerated() { open(name, by: entry, offset: offset, helps: author) }
        } else if entry.opening.tag == .done {
            report(entry)
        } else if let last = rounds.indices.last, let task = newestTask(of: author, in: last) {
            rounds[last].tasks[task].lastMessage = entry.source.seq
        }
    }

    private mutating func open(
        _ name: String, by entry: AgySwarmPostIndex.Entry, offset: Int, helps: String? = nil
    ) {
        let post = entry.source
        if let last = rounds.last, !startsRound(after: last, at: post.date) {
            if last.isClosed {
                rounds[rounds.count - 1].closings = []
                rounds[rounds.count - 1].closedAt = nil
            }
        } else {
            var round = AgySwarmRoundPlan(id: post.seq, startedAt: post.date)
            round.titleMessage = latestMessage
            round.windowMessage = rounds.isEmpty ? nil : pendingMessage ?? unservedMessage
            rounds.append(round)
            pendingMessage = nil
            unservedMessage = nil
        }
        if helps == nil { unservedMessage = nil }
        append(name, id: offset * Self.sharedPostStride + post.seq, by: entry, helps: helps)
    }

    private mutating func append(
        _ name: String, id: Int, by entry: AgySwarmPostIndex.Entry, helps: String? = nil
    ) {
        guard let last = rounds.indices.last else { return }
        var id = id
        while !takenIDs.insert(id).inserted { id += Self.sharedPostStride }
        rounds[last].tasks.append(
            AgySwarmTaskPlan(
                id: id, member: name, helps: helps, openedBy: entry.source.seq, openedAt: entry.source.date))
    }

    private mutating func address(_ name: String, by entry: AgySwarmPostIndex.Entry, offset: Int) {
        let post = entry.source
        guard let last = rounds.indices.last else { return open(name, by: entry, offset: offset) }
        if pendingMessage != nil, isOver(rounds[last], at: post.date) {
            return open(name, by: entry, offset: offset)
        }
        guard !rounds[last].isClosed else { return }
        guard let task = newestTask(of: name, in: last) else { return open(name, by: entry, offset: offset) }
        rounds[last].tasks[task].additions.append(post.seq)
    }

    private mutating func report(_ entry: AgySwarmPostIndex.Entry) {
        let post = entry.source
        let author = post.author
        latestReports[author] = post.seq
        guard let last = rounds.indices.last else { return }
        if let task = openTask(of: author, in: last) ?? newestTask(of: author, in: last) {
            file(post, round: last, task: task)
            if !rounds[last].isClosed { pendingMessage = nil }
            return
        }
        let earlier = rounds.indices.dropLast().last { newestTask(of: author, in: $0) != nil }
        if let earlier, let task = newestTask(of: author, in: earlier) {
            let wasOpen = rounds[earlier].tasks[task].reports.isEmpty
            if rounds[last].isClosed || (wasOpen && rounds[last].mentioned[author] == nil) {
                return file(post, round: earlier, task: task)
            }
        }
        guard !rounds[last].isClosed else { return }
        if let seq = rounds[last].mentioned[author], let waking = index[seq] {
            append(author, id: Self.wokenID(of: author, by: waking), by: waking)
        } else {
            append(author, id: Self.unassignedOffset * Self.sharedPostStride + post.seq, by: entry)
        }
        file(post, round: last, task: rounds[last].tasks.count - 1)
        pendingMessage = nil
    }

    private mutating func file(_ post: AgySwarmEvidence.Post, round: Int, task: Int) {
        rounds[round].tasks[task].reports.append(post.seq)
        guard !rounds[round].isClosed else { return }
        rounds[round].lastReportAt = post.date
    }

    private mutating func close(with entry: AgySwarmPostIndex.Entry) {
        guard let last = rounds.indices.last else { return }
        if !rounds[last].isClosed {
            rounds[last].closings = [entry.source.seq]
            rounds[last].closedAt = entry.source.date
            pendingMessage = nil
        } else if pendingMessage == nil {
            rounds[last].closings.append(entry.source.seq)
        }
    }

    private func newestTask(of name: String, in round: Int) -> Int? {
        rounds[round].tasks.lastIndex { $0.member == name }
    }

    private func openTask(of name: String, in round: Int) -> Int? {
        rounds[round].tasks.lastIndex { $0.member == name && $0.reports.isEmpty }
    }

    private func startsRound(after last: AgySwarmRoundPlan, at date: Date?) -> Bool {
        last.isClosed ? unservedMessage != nil : pendingMessage != nil && isOver(last, at: date)
    }

    private func isOver(_ round: AgySwarmRoundPlan, at date: Date?) -> Bool {
        round.isClosed
            || round.tasks.allSatisfy { !$0.reports.isEmpty || isStopped($0, before: date, whenUndated: true) }
    }

    private func isStopped(_ task: AgySwarmTaskPlan, before end: Date?, whenUndated: Bool) -> Bool {
        guard task.reports.isEmpty else { return false }
        guard let killed = killDates[task.member] else { return whenUndated && killedNames.contains(task.member) }
        if let opened = task.openedAt, killed < opened { return false }
        guard let end else { return true }
        return killed <= end
    }

    private mutating func finish(members: [AgySwarmEvidence.Member]) {
        let messages = coordinator.userMessages
        for offset in rounds.indices {
            let isLast = offset == rounds.count - 1
            let start = rounds[offset].windowMessage.map { messages[$0].step } ?? .min
            let end = isLast ? Int.max : rounds[offset + 1].windowMessage.map { messages[$0].step } ?? .max
            applyPlans(to: offset, from: start, until: end)
            for task in rounds[offset].tasks.indices { settle(task, in: offset, isLast: isLast) }
            nameRound(offset)
            conclude(offset, isLast: isLast)
            let tasks = rounds[offset].tasks.map { (id: $0.id, member: $0.member, helps: $0.helps) }
            rounds[offset].sections = rounds[offset].section(of: tasks)
        }
        gatherCandidates()
        narrate(members)
    }

    private mutating func gatherCandidates() {
        guard let last = rounds.indices.last, !rounds[last].isClosed else { return }
        let round = rounds[last]
        let working = Set(round.tasks.map(\.member))
        var candidates: [AgySwarmTaskPlan] = []
        for (name, seq) in round.mentioned where !working.contains(name) && !killedNames.contains(name) {
            guard let entry = index[seq] else { continue }
            var task = AgySwarmTaskPlan(
                id: Self.wokenID(of: name, by: entry), member: name, openedBy: seq, openedAt: entry.source.date)
            task.title =
                round.titles[name] ?? earlierTitle(of: name, before: last) ?? index.title(ofBrief: seq, member: name)
            candidates.append(task)
        }
        rounds[last].candidates = candidates.sorted { ($0.openedBy, $0.id) < ($1.openedBy, $1.id) }
    }

    private func earlierTitle(of name: String, before round: Int) -> String? {
        for earlier in rounds[..<round].reversed() {
            if let task = earlier.tasks.last(where: { $0.member == name }) { return task.title }
        }
        return nil
    }

    private mutating func narrate(_ members: [AgySwarmEvidence.Member]) {
        guard let last = rounds.indices.last,
            let narrator = members.last(where: { AgySwarmMember.Role($0) == .narrator })
        else { return }
        let id = rounds[last].id
        let newest = index.entries.last { $0.source.author == narrator.name && $0.source.seq >= id }
        var isPresent = newest != nil || !narrator.isKilled
        if !isPresent, let killed = killDates[narrator.name], let start = rounds[last].startedAt {
            isPresent = killed >= start
        }
        guard isPresent else { return }
        rounds[last].narrator = narrator.name
        rounds[last].narration = newest.map { ChatMarkdown.plainText($0.opening.body) }
    }

    private mutating func applyPlans(to round: Int, from start: Int, until end: Int) {
        let closedAt = rounds[round].closedAt
        var titles: [String: String] = [:]
        for plan in coordinator.plans where plan.step >= start && plan.step < end {
            if let closedAt, let date = plan.date, date > closedAt { break }
            for (member, title) in plan.titles {
                guard let title = AgySwarmText.oneLine(title) else { continue }
                titles[member] = title
            }
            if let goal = AgySwarmText.oneLine(plan.goalTitle) { rounds[round].title = goal }
            if !plan.threads.isEmpty { rounds[round].threads = plan.threads }
        }
        rounds[round].titles = titles
    }

    private mutating func settle(_ offset: Int, in round: Int, isLast: Bool) {
        var task = rounds[round].tasks[offset]
        let plan = rounds[round]
        let wasGiven = task.id < Self.wokenOffset * Self.sharedPostStride
        let earlier = wasGiven ? nil : earlierTitle(of: task.member, before: round)
        task.title =
            plan.titles[task.member] ?? earlier ?? index.title(ofBrief: task.openedBy, member: task.member)
        task.isStopped = isStopped(task, before: plan.closedAt, whenUndated: !plan.isClosed)
        if plan.isClosed, task.reports.isEmpty, !task.isStopped, let message = task.lastMessage {
            task.reports = [message]
        }
        if isLast, task.reports.isEmpty, !task.isStopped { task.awaits = awaited(by: task) }
        rounds[round].tasks[offset] = task
    }

    private mutating func nameRound(_ round: Int) {
        let words = rounds[round].titleMessage.map { AgySwarmText.words(of: coordinator.userMessages[$0].text) }
        if let title = words.flatMap({ AgySwarmText.title(ofWords: $0) }) {
            rounds[round].title = title
        } else if rounds[round].title.isEmpty {
            rounds[round].title = rounds[round].tasks.first?.title ?? words ?? ""
        }
    }

    private mutating func conclude(_ round: Int, isLast: Bool) {
        let plan = rounds[round]
        let end = isLast ? nil : rounds[round + 1].startedAt
        if plan.isClosed {
            var isUnanswered = true
            for seq in plan.closings.reversed() {
                let found = reply(after: index[seq]?.source.date, before: end)
                if found.text != nil || found.isFollowed { isUnanswered = false }
                guard let text = found.text, let conclusion = index.conclusion(of: text) else { continue }
                rounds[round].conclusion = conclusion
                return
            }
            rounds[round].awaitsReply = isLast && isUnanswered
            guard let seq = plan.closings.last, let body = index[seq]?.opening.body else { return }
            rounds[round].conclusion = index.conclusion(of: body)
        } else if plan.tasks.allSatisfy({ !$0.reports.isEmpty || $0.isStopped }) {
            let found = reply(after: plan.lastReportAt, before: end, newest: true)
            guard let text = found.text else { return }
            rounds[round].conclusion = index.conclusion(of: text)
            rounds[round].isLeft = found.isFollowed
        }
    }

    private func reply(
        after date: Date?, before end: Date?, newest: Bool = false
    ) -> (text: String?, isFollowed: Bool) {
        guard let date else { return (nil, false) }
        let next = coordinator.userMessages.first { $0.date.map { $0 > date } ?? false }
        let candidates = coordinator.replies.lazy.filter { reply in
            guard let sent = reply.date, sent >= date, end.map({ sent < $0 }) ?? true else { return false }
            return next.map { reply.step < $0.step } ?? true
        }
        let found = newest ? candidates.last : candidates.first
        return (found?.text, next != nil)
    }

    private mutating func awaited(by task: AgySwarmTaskPlan) -> [String] {
        let source: Int
        var found: [String] = []
        if let message = task.lastMessage {
            source = message
            found = index[message]?.opening.names ?? []
        } else {
            var place = task.openedBy
            let places = Array(task.additions.reversed()) + [task.openedBy]
            for seq in places {
                found = index.awaited(in: seq).filter { $0 != task.member }
                place = seq
                if !found.isEmpty { break }
            }
            source = place
        }
        let left = found.filter { name in
            guard name != task.member, !killedNames.contains(name) else { return false }
            guard names.isAgent(name) || names.isWorker(name) else { return false }
            let answered = max(answers[task.member]?[name] ?? 0, broadcasts[name] ?? 0)
            return max(answered, latestReports[name] ?? 0) <= source
        }
        guard left.count > 1, let first = left.first else { return left }
        return names.isAgent(first) ? [first] : left.filter { !names.isAgent($0) }
    }
}
