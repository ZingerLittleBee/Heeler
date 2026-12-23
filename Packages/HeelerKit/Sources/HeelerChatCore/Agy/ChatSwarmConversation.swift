import Foundation
import HeelerCore

package struct ChatSwarmConversation: Equatable, Sendable {
    package struct Received: Equatable, Sendable {
        package var author: String
        package var isAgent: Bool
        package var date: Date?

        package init(author: String, isAgent: Bool, date: Date?) {
            self.author = author
            self.isAgent = isAgent
            self.date = date
        }
    }

    private struct Arrival {
        var post: AgySwarmPost
        var date: Date?
    }

    private struct Step {
        var entry: ChatEntry
        var date: Date?
    }

    private static let parentMargin: TimeInterval = 8
    private static let smallestSkew: TimeInterval = 5
    private static let wakeWindow: ClosedRange<TimeInterval> = -1...3
    private static let coordinationTools: Set<String> = [
        "swarm", "post_message", "read_board", "swarm_wait", "update_steps",
    ]

    package var entries: [ChatEntry]
    package var received: [ChatEntryID: Received]
    package var reachesStart: Bool
    package var hasSteps: Bool

    package init(
        entries: [ChatEntry] = [], received: [ChatEntryID: Received] = [:], reachesStart: Bool = true,
        hasSteps: Bool = false
    ) {
        self.entries = entries
        self.received = received
        self.reachesStart = reachesStart
        self.hasSteps = hasSteps
    }

    package static func entryID(ofPost post: Int) -> ChatEntryID {
        ChatEntryID("swarm:post:\(post)")
    }

    package static func reaches(_ member: String, _ post: AgySwarmPost) -> Bool {
        post.author != member
            && (post.mentionsAll || post.addressesAll || post.mentions.contains(member)
                || post.recipients.contains(member))
    }

    package static func merged(
        _ transcript: ChatTranscript, posts: [AgySwarmPost], member: String, isFork: Bool, firstBrief: Int?
    ) async -> ChatSwarmConversation {
        merging(transcript, posts: posts, member: member, isFork: isFork, firstBrief: firstBrief)
    }

    package static func messages(of author: String, in posts: [AgySwarmPost]) async -> [AgySwarmPost] {
        posts.filter { $0.author == author }
    }

    package static func recentSteps(
        in transcript: ChatTranscript, posts: [AgySwarmPost], member: String, isFork: Bool, firstBrief: Int?,
        since: Date?, limit: Int
    ) async -> [ChatEntry] {
        steps(
            in: transcript, posts: posts, member: member, isFork: isFork, firstBrief: firstBrief, since: since,
            limit: limit)
    }

    package static func steps(
        in transcript: ChatTranscript, posts: [AgySwarmPost], member: String, isFork: Bool, firstBrief: Int?,
        since: Date?, limit: Int
    ) -> [ChatEntry] {
        let named = posts.filter { $0.seq >= (firstBrief ?? 0) && reaches(member, $0) }
        let skew = Self.skew(of: transcript, against: named, firstBrief: isFork ? nil : firstBrief)
        let brief = firstBrief.flatMap { brief in named.first { $0.seq == brief }?.date }
        let start = (since ?? brief)?.addingTimeInterval(skew)
        var recent: [ChatEntry] = []
        for step in Self.steps(of: transcript).reversed() {
            if let start, let date = step.date, date < start { break }
            guard isWork(step.entry) else { continue }
            recent.append(step.entry)
            if recent.count == limit { break }
        }
        return recent.reversed()
    }

    private static func isWork(_ entry: ChatEntry) -> Bool {
        switch entry.content {
        case .assistant: true
        case .tool(let tool): !coordinationTools.contains(tool.name)
        case .user, .reasoning, .plan, .questions, .notice, .divider: false
        }
    }

    package static func merging(
        _ transcript: ChatTranscript, posts: [AgySwarmPost], member: String, isFork: Bool, firstBrief: Int?
    ) -> ChatSwarmConversation {
        let named = posts.filter { $0.seq >= (firstBrief ?? 0) && reaches(member, $0) }
        let skew = Self.skew(of: transcript, against: named, firstBrief: isFork ? nil : firstBrief)
        let arrivals = Self.arrivals(of: named, skew: skew)
        let steps = Self.steps(of: transcript)
        let ownStart = firstBrief
            .flatMap { brief in arrivals.first { $0.post.seq == brief }?.date }
            .map { $0.addingTimeInterval(-parentMargin) }
        let windowStart = steps.first?.date
        let hidesEarlier = ownStart.flatMap { start in windowStart.map { $0 < start } } ?? false
        let own = steps.filter { step in
            guard let ownStart, let date = step.date else { return true }
            return date >= ownStart
        }
        let reachesStart = !transcript.needsOlderHistory || hidesEarlier
        let shown = reachesStart
            ? arrivals
            : arrivals.filter { arrival in
                guard let windowStart else { return true }
                return arrival.date.map { $0 >= windowStart } ?? false
            }
        return merging(own, with: shown, reachesStart: reachesStart)
    }

    private static func merging(
        _ steps: [Step], with arrivals: [Arrival], reachesStart: Bool
    ) -> ChatSwarmConversation {
        var entries: [ChatEntry] = []
        entries.reserveCapacity(steps.count + arrivals.count)
        var received: [ChatEntryID: Received] = [:]
        var next = 0
        var offset = steps.first?.entry.sourceOffset ?? 0
        func take(_ arrival: Arrival) {
            let post = arrival.post
            let id = entryID(ofPost: post.seq)
            guard received[id] == nil else { return }
            received[id] = Received(author: post.author, isAgent: post.isAgent, date: post.date)
            entries.append(
                ChatEntry(
                    id: id, sourceOffset: offset,
                    content: .user(ChatUserMessage(text: post.body.isEmpty ? post.text : post.body))))
        }
        for step in steps {
            while next < arrivals.count, isDue(arrivals[next].date, by: step.date) {
                take(arrivals[next])
                next += 1
            }
            entries.append(step.entry)
            offset = step.entry.sourceOffset
        }
        for arrival in arrivals[next...] { take(arrival) }
        return ChatSwarmConversation(
            entries: entries, received: received, reachesStart: reachesStart, hasSteps: !steps.isEmpty)
    }

    private static func isDue(_ arrival: Date?, by step: Date?) -> Bool {
        guard let arrival, let step else { return true }
        return arrival <= step
    }

    private static func arrivals(of posts: [AgySwarmPost], skew: TimeInterval) -> [Arrival] {
        var latest: Date?
        return posts.sorted { $0.seq < $1.seq }.map { post in
            if let date = post.date?.addingTimeInterval(skew) {
                latest = latest.map { max($0, date) } ?? date
            }
            return Arrival(post: post, date: latest)
        }
    }

    private static func steps(of transcript: ChatTranscript) -> [Step] {
        var latest = transcript.entries.lazy.compactMap { transcript.entryDates[$0.id] }.first
        var steps: [Step] = []
        steps.reserveCapacity(transcript.entries.count)
        for entry in transcript.entries {
            if case .divider(let divider) = entry.content, divider.kind == .historyUnavailable { continue }
            if let date = transcript.entryDates[entry.id] {
                latest = latest.map { max($0, date) } ?? date
            }
            steps.append(Step(entry: entry, date: latest))
        }
        return steps
    }

    private static func skew(
        of transcript: ChatTranscript, against posts: [AgySwarmPost], firstBrief: Int?
    ) -> TimeInterval {
        let starts = transcript.turns.suffix(40).compactMap(\.startedAt)
        let dates = posts.suffix(40).compactMap(\.date)
        let gaps = starts.map { start in dates.map { start.timeIntervalSince($0) } }
        let matches = gaps.count { $0.contains(where: wakeWindow.contains) }
        var votes: [Int: Int] = [:]
        for turn in gaps {
            let far = turn.filter { abs($0) >= smallestSkew && abs($0) < 86_400 }
            for gap in Set(far.map { Int($0.rounded()) }) { votes[gap, default: 0] += 1 }
        }
        if let best = votes.max(by: { ($0.value, -abs($0.key)) < ($1.value, -abs($1.key)) }),
            best.value >= 3, best.value >= 3 * matches
        {
            return TimeInterval(best.key)
        }
        guard matches == 0, !transcript.needsOlderHistory, let firstBrief,
            let brief = posts.first(where: { $0.seq == firstBrief })?.date,
            let first = transcript.turns.first?.startedAt
        else { return 0 }
        let gap = first.timeIntervalSince(brief)
        let startupDelay: ClosedRange<TimeInterval> = -smallestSkew...60
        return startupDelay.contains(gap) || abs(gap) > 86_400 ? 0 : gap
    }
}
