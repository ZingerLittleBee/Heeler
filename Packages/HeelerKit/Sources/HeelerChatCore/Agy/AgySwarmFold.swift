import Foundation
import HeelerCore

package struct AgySwarmFold: Sendable {
    private struct Key: Equatable, Sendable {
        var revision: Int
        var skew: TimeInterval
        var kills: [String: Date]
        var hasCaughtUp: Bool
    }

    private var swarmID: String?
    private var key: Key?
    private var hasCaughtUp = false
    private var index = AgySwarmPostIndex()
    private var plans: [AgySwarmRoundPlan] = []
    private var earlierRounds: [AgySwarmRound] = []
    private var posts: [AgySwarmPost] = []
    private var roster: [AgySwarmMember] = []
    private var models: [String: AgySwarmModelName] = [:]

    package init() {}

    package mutating func reset() {
        self = AgySwarmFold()
    }

    package mutating func update(
        _ evidence: AgySwarmEvidence, agent: AgySwarmAgentStatus, now: Date
    ) -> AgySwarmState {
        if swarmID != evidence.swarmID {
            reset()
            swarmID = evidence.swarmID
        }
        if evidence.isCaughtUp { hasCaughtUp = true }
        let next = Key(
            revision: evidence.structureRevision, skew: evidence.clockSkew, kills: Self.kills(in: evidence),
            hasCaughtUp: hasCaughtUp)
        if key != next {
            rebuild(evidence, kills: next.kills)
            key = next
        }
        let overlay = AgySwarmOverlay(
            evidence: evidence, agent: agent, now: now, index: index, kills: next.kills, hasCaughtUp: hasCaughtUp)
        var rounds = earlierRounds
        if let plan = plans.last { rounds.append(overlay.round(plan)) }
        return AgySwarmState(
            id: evidence.swarmID, rounds: rounds, members: members(in: rounds, overlay: overlay),
            channels: evidence.channels, posts: posts, reading: overlay.reading, agent: overlay.agentActivity,
            holdsActivePace: rounds.last.map { overlay.holdsActivePace($0) } ?? false)
    }

    private static func kills(in evidence: AgySwarmEvidence) -> [String: Date] {
        var dates: [String: Date] = [:]
        var all = evidence.coordinator.own.kills
        for digest in evidence.digests.values where !digest.kills.isEmpty { all += digest.kills }
        for kill in all {
            guard let date = kill.date else { continue }
            dates[kill.member] = max(dates[kill.member] ?? date, date)
        }
        return dates
    }

    private mutating func rebuild(_ evidence: AgySwarmEvidence, kills: [String: Date]) {
        index.update(evidence.posts, members: evidence.members)
        plans = AgySwarmRoundFolder.rounds(
            in: &index, members: evidence.members, coordinator: evidence.coordinator, kills: kills)
        let clock = AgySwarmClock(skew: evidence.clockSkew)
        earlierRounds = plans.dropLast().map { earlierRound($0, clock: clock, kills: kills) }
        let fresh = foldPosts(clock)
        if fresh != posts { posts = fresh }
        roster = foldRoster(evidence)
    }

    private func earlierRound(
        _ plan: AgySwarmRoundPlan, clock: AgySwarmClock, kills: [String: Date]
    ) -> AgySwarmRound {
        let tasks = plan.tasks.map { task in
            clock.task(
                task, state: settledState(of: task), index: index, stoppedAt: task.isStopped ? kills[task.member] : nil)
        }
        return AgySwarmRound(
            id: plan.id, title: plan.title, startedAt: clock.phone(plan.startedAt),
            endedAt: clock.phone(plan.closedAt ?? plan.lastReportAt), isFinished: true, conclusion: plan.conclusion,
            tasks: tasks, sections: plan.sections)
    }

    private func settledState(of task: AgySwarmTaskPlan) -> AgySwarmTaskState {
        if task.isStopped { return .stopped }
        if task.finalReport != nil { return .done }
        return hasCaughtUp ? .noReport : .waiting(.nobody)
    }

    private func foldPosts(_ clock: AgySwarmClock) -> [AgySwarmPost] {
        let known = Set(index.entries.map(\.source.seq))
        var round = 0
        return index.entries.map { entry in
            let post = entry.source
            while round + 1 < plans.count, plans[round + 1].id <= post.seq { round += 1 }
            return AgySwarmPost(
                seq: post.seq, author: post.author, isAgent: index.names.isAgent(post.author), kind: kind(of: entry),
                text: post.text, body: entry.opening.body, preview: entry.preview, report: entry.opening.report,
                date: clock.phone(post.date), channel: post.channel,
                recipients: entry.opening.names.filter { $0 != post.author },
                addressesAll: entry.opening.addressesAll, mentions: entry.mentions, mentionsAll: entry.mentionsAll,
                citations: post.tokens.citedSeqs.filter { $0 != post.seq && known.contains($0) },
                roundID: plans.isEmpty ? nil : plans[round].id)
        }
    }

    private func kind(of entry: AgySwarmPostIndex.Entry) -> AgySwarmPost.Kind {
        if entry.source.isBrief { return .brief }
        switch entry.opening.tag {
        case .done: return .report
        case .stall: return .stall
        case nil: return .message
        }
    }

    private func foldRoster(_ evidence: AgySwarmEvidence) -> [AgySwarmMember] {
        let forks = Set(evidence.coordinator.additions.filter(\.isFork).map(\.member))
        var places: [String: Int] = [:]
        for plan in plans {
            for task in plan.tasks where places[task.member] == nil { places[task.member] = places.count }
        }
        let members = evidence.members.filter { !$0.isCoordinator }.map { member in
            AgySwarmMember(
                name: member.name, conversationID: member.conversationID, role: AgySwarmMember.Role(member),
                state: .waiting(.nobody),
                hasOwnCopy: !["", "inherit"].contains(member.workspaceMode.lowercased()),
                isFork: forks.contains(member.name), isKilled: member.isKilled)
        }
        return members.sorted { left, right in
            let first = places[left.name] ?? .max
            let second = places[right.name] ?? .max
            return first == second ? left.name < right.name : first < second
        }
    }

    private mutating func members(in rounds: [AgySwarmRound], overlay: AgySwarmOverlay) -> [AgySwarmMember] {
        var states: [String: AgySwarmTaskState] = [:]
        for round in rounds {
            for task in round.tasks { states[task.member] = task.state }
        }
        let evidence = overlay.evidence
        let written = Dictionary(evidence.members.map { ($0.name, $0.model) }, uniquingKeysWith: { first, _ in first })
        let own = evidence.members.first(where: \.isCoordinator)?.model
        let lead = name(ofModel: evidence.coordinator.own.model ?? own)
        let isFinished = rounds.last?.isFinished ?? true
        var members = roster
        for place in members.indices {
            let member = members[place]
            let digest = evidence.digests[member.name]
            let model = name(ofModel: digest?.model ?? written[member.name])
            members[place].state =
                states[member.name] ?? overlay.standing(of: member, digest: digest, isFinished: isFinished)
            members[place].model = model?.name
            members[place].effort = model?.effort
            if let model, let lead { members[place].differsFromAgent = model.differs(from: lead) }
        }
        return members
    }

    private mutating func name(ofModel slug: String?) -> AgySwarmModelName? {
        guard let slug, !slug.isEmpty else { return nil }
        if let known = models[slug] { return known }
        guard let found = AgyModelCatalog.resolveModelSlug(slug) else { return nil }
        let name = AgySwarmModelName(name: found.model, effort: found.effort)
        models[slug] = name
        return name
    }
}

struct AgySwarmModelName: Equatable, Sendable {
    var name: String
    var effort: String?

    func differs(from other: AgySwarmModelName) -> Bool {
        if name != other.name { return true }
        guard let effort, let written = other.effort else { return false }
        return effort != written
    }
}

struct AgySwarmClock: Sendable {
    var skew: TimeInterval

    func phone(_ date: Date?) -> Date? { date.map { $0.addingTimeInterval(-skew) } }

    func task(
        _ plan: AgySwarmTaskPlan, state: AgySwarmTaskState, index: AgySwarmPostIndex, changedAt: Date? = nil,
        stoppedAt: Date? = nil
    ) -> AgySwarmTask {
        let report = plan.finalReport.flatMap { index[$0] }
        let finished = report?.source.date ?? stoppedAt
        return AgySwarmTask(
            id: plan.id, member: plan.member, helps: plan.helps, title: plan.title, state: state,
            preview: report.flatMap { $0.preview.isEmpty ? nil : $0.preview }, report: plan.finalReport,
            earlierReports: Array(plan.reports.dropLast()), startedAt: phone(plan.openedAt),
            finishedAt: phone(finished), changedAt: phone(changedAt ?? finished ?? plan.openedAt))
    }
}
