import Foundation
import HeelerCore

struct AgySwarmOverlay {
    static let pauseSettleInterval: TimeInterval = 10
    static let quietEndInterval: TimeInterval = 30
    static let handedOverInterval: TimeInterval = 60
    static let replyWaitInterval: TimeInterval = 180
    static let clockGrain: TimeInterval = 1

    let evidence: AgySwarmEvidence
    let agent: AgySwarmAgentStatus
    let index: AgySwarmPostIndex
    let kills: [String: Date]
    let hasCaughtUp: Bool
    private let clock: AgySwarmClock
    private let hostNow: Date
    private let killedNames: Set<String>

    struct Standing {
        var state: AgySwarmTaskState
        var changedAt: Date?
    }

    init(
        evidence: AgySwarmEvidence, agent: AgySwarmAgentStatus, now: Date, index: AgySwarmPostIndex,
        kills: [String: Date], hasCaughtUp: Bool
    ) {
        self.evidence = evidence
        self.agent = agent
        self.index = index
        self.kills = kills
        self.hasCaughtUp = hasCaughtUp
        clock = AgySwarmClock(skew: evidence.clockSkew)
        hostNow = min(now.addingTimeInterval(evidence.clockSkew), evidence.seenAt ?? .distantFuture)
        killedNames = Set(evidence.members.filter(\.isKilled).map(\.name))
    }

    var reading: AgySwarmEvidence.Reading {
        switch evidence.reading {
        case .waiting, .current: hasCaughtUp ? .current : .waiting
        case .failed(let lastReadAt): .failed(lastReadAt: clock.phone(lastReadAt))
        }
    }

    var agentActivity: AgySwarmAgentActivity {
        let own = evidence.coordinator.own
        switch agent {
        case .gone:
            return .none
        case .blocked:
            return .waiting
        case .working:
            guard isPaused(own) else { return .working(own.activity) }
        case .idle:
            break
        }
        return own.openCommands.last.map { .working($0.label) } ?? .waiting
    }

    func holdsActivePace(_ round: AgySwarmRound) -> Bool {
        guard !round.isFinished, agent != .gone else { return false }
        return round.tasks.contains { task in
            guard case .working = task.state else { return false }
            if evidence.digests[task.member]?.hasSteps == true { return true }
            return task.startedAt.map { !hasPassed(AgySwarmParser.stuckInterval, since: hosted($0)) } ?? false
        }
    }

    func standing(of member: AgySwarmMember, digest: AgySwarmMemberDigest?, isFinished: Bool) -> AgySwarmTaskState {
        if member.isKilled || agent == .gone { return .stopped }
        if member.role != .worker, isFinished { return .stopped }
        guard let digest, digest.hasSteps else {
            return member.role == .worker ? .notStarted : .waiting(.nobody)
        }
        if isPaused(digest), digest.openCommands.isEmpty { return .waiting(.nobody) }
        return .working(activity: digest.activity, longRunningSince: nil)
    }

    func round(_ plan: AgySwarmRoundPlan) -> AgySwarmRound {
        let restart = restartDate(in: plan)
        let tasks = plan.tasks.map { row($0, in: plan, restart: restart) }
        var extras: [AgySwarmTask] = []
        if !plan.isClosed, hasCaughtUp {
            extras = plan.candidates.filter(hasWorkedSinceWoken).map { row($0, in: plan, restart: restart) }
        }
        let isSettled = tasks.allSatisfy(\.state.isSettled) && extras.allSatisfy { Self.isParked($0.state) }
        var round = AgySwarmRound(
            id: plan.id, title: plan.title, startedAt: clock.phone(plan.startedAt), tasks: tasks,
            sections: plan.sections, narrator: plan.narrator, narration: plan.narration)
        if plan.isClosed {
            round.isWrappingUp = isAwaitingReply(plan)
            round.isFinished = !round.isWrappingUp
            round.endedAt = round.isFinished ? clock.phone(plan.closedAt) : nil
        } else if isSettled, hasEnded(plan) {
            round.isFinished = true
            round.endedAt = clock.phone(plan.lastReportAt ?? plan.tasks.compactMap { kills[$0.member] }.max())
        } else {
            round.isWrappingUp = isSettled
            round.tasks += extras
            if !extras.isEmpty {
                round.sections = plan.section(
                    of: round.tasks.map { (id: $0.id, member: $0.member, helps: $0.helps) })
            }
            round.notice = notice(for: round, restart: restart)
        }
        if round.isFinished { round.conclusion = plan.conclusion }
        return round
    }
}

private extension AgySwarmOverlay {
    static func isParked(_ state: AgySwarmTaskState) -> Bool {
        switch state {
        case .waiting, .notStarted, .done, .stopped, .noReport: true
        case .working, .halted, .trouble: false
        }
    }

    func hosted(_ date: Date) -> Date { date.addingTimeInterval(evidence.clockSkew) }

    func hasPassed(_ interval: TimeInterval, since date: Date) -> Bool {
        hostNow.timeIntervalSince(date) >= interval
    }

    func isPaused(_ digest: AgySwarmMemberDigest) -> Bool {
        digest.pausedSince.map { hasPassed(Self.pauseSettleInterval, since: $0) } ?? false
    }

    func hasWorkedSinceWoken(_ task: AgySwarmTaskPlan) -> Bool {
        guard let woken = task.openedAt, let worked = evidence.digests[task.member]?.lastWorkAt else { return false }
        return worked > woken.addingTimeInterval(Self.clockGrain)
    }

    func isAwaitingReply(_ plan: AgySwarmRoundPlan) -> Bool {
        guard plan.awaitsReply, let closed = plan.closedAt else { return false }
        let own = evidence.coordinator.own
        switch agent {
        case .working:
            return !hasPassed(Self.replyWaitInterval, since: closed)
        case .idle:
            guard own.pausedSince.map({ $0 <= closed }) ?? true else { return false }
            return !hasPassed(Self.quietEndInterval, since: max(closed, own.lastStepAt ?? closed))
        case .blocked, .gone:
            return false
        }
    }

    func hasEnded(_ plan: AgySwarmRoundPlan) -> Bool {
        guard evidence.isCaughtUp else { return false }
        if plan.isLeft { return true }
        let own = evidence.coordinator.own
        switch agent {
        case .working, .blocked: return false
        case .idle where !own.openCommands.isEmpty: return false
        case .idle, .gone: break
        }
        var moments = [index.entries.last?.source.date, own.lastStepAt, plan.lastReportAt]
        for task in plan.tasks {
            guard let report = task.finalReport, let asked = task.additions.last, asked > report else { continue }
            moments.append(evidence.digests[task.member]?.lastStepAt)
        }
        return moments.compactMap { $0 }.max().map { hasPassed(Self.quietEndInterval, since: $0) } ?? true
    }

    func restartDate(in plan: AgySwarmRoundPlan) -> Date? {
        guard evidence.isCaughtUp, !plan.isClosed, let newest = evidence.coordinator.restarts.max() else { return nil }
        guard let resumed = plan.lastAddressedAt ?? plan.startedAt, newest > resumed else { return nil }
        return newest
    }

    func row(_ task: AgySwarmTaskPlan, in plan: AgySwarmRoundPlan, restart: Date?) -> AgySwarmTask {
        let standing = settle(task, in: plan, restart: restart)
        return clock.task(
            task, state: standing.state, index: index, changedAt: standing.changedAt,
            stoppedAt: task.isStopped ? kills[task.member] : nil)
    }

    func settle(_ task: AgySwarmTaskPlan, in plan: AgySwarmRoundPlan, restart: Date?) -> Standing {
        if task.isStopped { return Standing(state: .stopped) }
        let digest = evidence.digests[task.member]
        if let report = task.finalReport {
            let reported = index[report]?.source.date
            guard !plan.isClosed, !isKilled(task.member, since: reported), let digest else {
                return Standing(state: .done)
            }
            if isReworking(digest, since: reported) {
                return trouble(of: task, digest: digest) ?? running(task, digest: digest)
            }
            let isAsked = isAskedAgain(task, after: report, digest: digest)
            return Standing(state: isAsked ? .working(activity: nil, longRunningSince: nil) : .done)
        }
        guard !plan.isClosed else { return Standing(state: hasCaughtUp ? .noReport : .waiting(.nobody)) }
        guard let digest, digest.hasSteps else {
            if agent == .gone { return Standing(state: .notStarted) }
            if let restart { return Standing(state: .halted, changedAt: restart) }
            if let digest, let trouble = trouble(of: task, digest: digest) { return trouble }
            return Standing(state: .working(activity: nil, longRunningSince: nil))
        }
        if let restart, (digest.lastWorkAt ?? .distantPast) <= restart {
            return Standing(state: .halted, changedAt: restart)
        }
        if agent == .gone { return waiting(task, digest: digest, for: []) }
        if let trouble = trouble(of: task, digest: digest) { return trouble }
        if hasPausedOnTask(task, digest: digest), digest.openCommands.isEmpty {
            return waiting(task, digest: digest, for: task.awaits)
        }
        return running(task, digest: digest)
    }

    func isKilled(_ member: String, since reported: Date?) -> Bool {
        if killedNames.contains(member) { return true }
        guard let reported, let killed = kills[member] else { return false }
        return killed > reported
    }

    func isReworking(_ digest: AgySwarmMemberDigest, since reported: Date?) -> Bool {
        guard agent != .gone, let reported, let worked = digest.lastWorkAt else { return false }
        let settled = reported.addingTimeInterval(Self.clockGrain)
        guard worked > settled else { return false }
        return !isPaused(digest) || digest.openCommands.contains { ($0.startedAt ?? .distantFuture) > settled }
    }

    func isAskedAgain(_ task: AgySwarmTaskPlan, after report: Int, digest: AgySwarmMemberDigest) -> Bool {
        guard agent != .gone, let seq = task.additions.last, seq > report, let asked = index[seq]?.source.date,
            !hasPassed(Self.handedOverInterval, since: asked)
        else { return false }
        return digest.pausedSince.map { $0 <= asked.addingTimeInterval(Self.clockGrain) } ?? true
    }

    func hasPausedOnTask(_ task: AgySwarmTaskPlan, digest: AgySwarmMemberDigest) -> Bool {
        guard let paused = digest.pausedSince else { return false }
        return hasPassed(Self.pauseSettleInterval, since: max(paused, task.openedAt ?? paused))
    }

    func hasWorked(_ digest: AgySwarmMemberDigest, on task: AgySwarmTaskPlan) -> Bool {
        guard let worked = digest.lastWorkAt else { return false }
        return task.openedAt.map { worked >= $0.addingTimeInterval(-Self.clockGrain) } ?? true
    }

    func isHandedOver(_ task: AgySwarmTaskPlan, since moment: Date?) -> Bool {
        let told = task.additions.last.flatMap { index[$0]?.source.date } ?? task.openedAt
        guard let told, !hasPassed(Self.handedOverInterval, since: told) else { return false }
        return moment.map { $0 <= told } ?? false
    }

    func waiting(_ task: AgySwarmTaskPlan, digest: AgySwarmMemberDigest, for names: [String]) -> Standing {
        let state: AgySwarmTaskState
        if names.count > 1 {
            state = .waiting(.members(names.count))
        } else if let name = names.first {
            state = .waiting(index.names.isAgent(name) ? .agent : .member(name))
        } else {
            state = hasWorked(digest, on: task) ? .waiting(.nobody) : .notStarted
        }
        return Standing(state: state, changedAt: latest(digest.pausedSince, task.openedAt))
    }

    func running(_ task: AgySwarmTaskPlan, digest: AgySwarmMemberDigest) -> Standing {
        var since: Date?
        if !digest.openCommands.isEmpty, let last = digest.lastStepAt,
            hasPassed(AgySwarmParser.stuckInterval, since: last)
        {
            since = clock.phone(last)
        }
        let command = digest.openCommands.last?.label
        let awaited = since != nil || isPaused(digest) ? command : nil
        let activity = awaited ?? (hasWorked(digest, on: task) ? digest.activity ?? command : nil)
        return Standing(
            state: .working(activity: activity, longRunningSince: since),
            changedAt: latest(digest.lastWorkAt, task.openedAt))
    }

    func trouble(of task: AgySwarmTaskPlan, digest: AgySwarmMemberDigest) -> Standing? {
        guard evidence.isCaughtUp, digest.isCaughtUp, agent != .gone else { return nil }
        if let failure = digest.failure {
            guard !isHandedOver(task, since: failure.firstAt) else { return nil }
            let detail = failure.detail.isEmpty ? nil : failure.detail
            switch failure.kind {
            case .limit:
                let resetsAt = clock.phone(failure.resetsAt)
                return Standing(
                    state: .trouble(.limit(resetsAt: resetsAt), detail: detail), changedAt: failure.firstAt)
            case .model:
                if let first = failure.firstAt, !hasPassed(AgySwarmParser.stepErrorSettleInterval, since: first) {
                    return nil
                }
                return Standing(state: .trouble(.model, detail: detail), changedAt: failure.firstAt)
            }
        }
        guard digest.pausedSince == nil, digest.openCommands.isEmpty,
            let since = latest(digest.lastStepAt, task.openedAt),
            hasPassed(AgySwarmParser.stuckInterval, since: since), !isHandedOver(task, since: since)
        else { return nil }
        return Standing(state: .trouble(.stuck(since: clock.phone(since) ?? since), detail: nil), changedAt: since)
    }

    func latest(_ left: Date?, _ right: Date?) -> Date? {
        guard let left, let right else { return left ?? right }
        return max(left, right)
    }

    func notice(for round: AgySwarmRound, restart: Date?) -> AgySwarmRound.Notice? {
        guard evidence.isCaughtUp, agent != .gone else { return nil }
        let own = evidence.coordinator.own
        let said = evidence.coordinator.userMessages.last?.date
        func isAnswering(_ event: Date?) -> Bool {
            guard agent == .working, let said, let event else { return false }
            return said > event
        }
        if let failure = own.failure, failure.kind == .limit, !isAnswering(failure.firstAt) {
            return .limit(resetsAt: clock.phone(failure.resetsAt))
        }
        if let restart, round.tasks.contains(where: { $0.state == .halted }) {
            return isAnswering(restart) ? nil : .restarted
        }
        guard !round.isWrappingUp, agent != .blocked, round.tasks.allSatisfy({ Self.isParked($0.state) }) else {
            return nil
        }
        if case .working = agentActivity { return nil }
        let names = index.names
        let posted = index.entries.last { names.isAgent($0.source.author) || names.isWorker($0.source.author) }
        var moments = [posted?.source.date, said, own.pausedSince ?? own.lastStepAt]
        for task in round.tasks where !task.state.isSettled {
            let digest = evidence.digests[task.member]
            moments.append(digest?.pausedSince ?? digest?.lastStepAt)
        }
        guard let since = moments.compactMap({ $0 }).max(),
            hasPassed(AgySwarmParser.stuckInterval, since: since)
        else { return nil }
        return .idle(since: clock.phone(since) ?? since)
    }
}
