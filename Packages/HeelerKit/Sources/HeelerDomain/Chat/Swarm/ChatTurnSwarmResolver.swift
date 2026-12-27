import Foundation
import HeelerChatCore
import HeelerCore

@MainActor
package struct ChatTurnSwarmResolver {
    package private(set) var shown: [ChatEntryID: ChatTurnSwarm.Shown] = [:]
    package private(set) var unpassedPrompts: [ChatEntryID] = []
    private var key: Key?

    package init() {}

    package mutating func update(
        _ turns: [ChatTurn], conversation: Int, revision: Int, swarm: ChatSwarmModel
    ) -> Bool {
        let next = Key(conversation: conversation, revision: revision, swarm: Digest(swarm))
        guard next != key else { return false }
        let known = key?.conversation == conversation ? shown : [:]
        key = next
        let resolved = Self.resolve(turns, known: known, swarm: next.swarm.isRead ? swarm : nil)
        unpassedPrompts = next.swarm.isRead ? Self.unpassedPrompts(in: turns, swarm: swarm) : []
        guard resolved != shown else { return false }
        shown = resolved
        return true
    }

    package func marking(_ turns: [ChatTurn], conversation: Int) -> [ChatTurn] {
        guard key?.conversation == conversation, turns.contains(where: { $0.swarm != nil }) else { return turns }
        return turns.map { turn in
            guard let swarm = turn.swarm else { return turn }
            var turn = turn
            turn.swarm = swarm.showing(shown[turn.firstEntryID] ?? swarm.shown)
            return turn
        }
    }

    private struct Key: Equatable {
        let conversation: Int
        let revision: Int
        let swarm: Digest
    }

    private struct Digest: Equatable {
        struct Round: Equatable {
            let id: Int
            let isFinished: Bool
            let startedAt: Date?
            let endedAt: Date?
            let tasks: Int
            let total: Int
            let done: Int
            let unreported: Int
        }

        let isRead: Bool
        let rounds: [Round]
        let workers: [String]
        let lastSeq: Int?

        @MainActor
        init(_ swarm: ChatSwarmModel) {
            isRead = swarm.isPresent && swarm.reading != .waiting
            rounds = swarm.rounds.map {
                Round(
                    id: $0.id, isFinished: $0.isFinished, startedAt: $0.startedAt, endedAt: $0.endedAt,
                    tasks: $0.tasks.count, total: $0.total, done: $0.done, unreported: $0.unreported)
            }
            workers = swarm.members.filter(\.takesMessages).map(\.name)
            lastSeq = swarm.posts.last?.seq
        }
    }

    private static func resolve(
        _ turns: [ChatTurn], known: [ChatEntryID: ChatTurnSwarm.Shown], swarm: ChatSwarmModel?
    ) -> [ChatEntryID: ChatTurnSwarm.Shown] {
        var kept: [ChatEntryID: ChatTurnSwarm.Shown] = [:]
        for turn in turns {
            guard let facts = turn.swarm else { continue }
            let value = known[turn.firstEntryID] ?? facts.shown
            if value != ChatTurnSwarm.Shown() { kept[turn.firstEntryID] = value }
        }
        guard let swarm, turns.contains(where: { $0.swarm != nil }) else { return kept }

        var resolved = turns.map { turn in turn.swarm.map { _ in kept[turn.firstEntryID] ?? ChatTurnSwarm.Shown() } }
        let lastSeq = swarm.posts.last?.seq ?? 0
        let isKnown = turns.map { turn in turn.swarm?.posts.allSatisfy { $0.seq <= lastSeq } ?? true }
        let opened = started(in: turns, isKnown: isKnown, swarm: swarm, into: &resolved)
        finished(in: turns, swarm: swarm, into: &resolved)
        passed(in: turns, isKnown: isKnown, opened: opened, swarm: swarm, into: &resolved)

        var result: [ChatEntryID: ChatTurnSwarm.Shown] = [:]
        for (turn, value) in zip(turns, resolved) {
            guard let value, value != ChatTurnSwarm.Shown() else { continue }
            result[turn.firstEntryID] = value
        }
        return result
    }

    private struct Briefed {
        let task: Int
        let round: Int
    }

    private static func started(
        in turns: [ChatTurn], isKnown: [Bool], swarm: ChatSwarmModel, into resolved: inout [ChatTurnSwarm.Shown?]
    ) -> [Set<Int>] {
        let posted = Set(turns.flatMap { $0.swarm?.posts.map(\.seq) ?? [] })
        var byPost: [Int: [Briefed]] = [:]
        var byMember: [String: [Briefed]] = [:]
        for round in swarm.rounds {
            for task in round.tasks where task.wasGiven {
                let briefed = Briefed(task: task.id, round: round.id)
                if posted.contains(task.openingSeq) {
                    byPost[task.openingSeq, default: []].append(briefed)
                } else if task.helps == nil, swarm.post(task.openingSeq)?.kind == .brief {
                    byMember[task.member, default: []].append(briefed)
                }
            }
        }
        var opened = Array(repeating: Set<Int>(), count: turns.count)
        for index in turns.indices.reversed() {
            guard let facts = turns[index].swarm, var value = resolved[index] else { continue }
            var briefed = facts.posts.flatMap { byPost[$0.seq] ?? [] }
            let tasks = facts.added.count + briefed.count
            for member in facts.added.reversed() {
                if let added = byMember[member]?.popLast() { briefed.append(added) }
            }
            value.startedTasks = isKnown[index] ? tasks : max(tasks, value.startedTasks)
            value.startedRound = briefed.map(\.round).max() ?? value.startedRound
            opened[index] = Set(briefed.filter { $0.task == $0.round }.map(\.round))
            resolved[index] = value
        }
        return opened
    }

    private static func finished(
        in turns: [ChatTurn], swarm: ChatSwarmModel, into resolved: inout [ChatTurnSwarm.Shown?]
    ) {
        var prompts = 0
        var closed: [Int: (index: Int, prompts: Int, seq: Int)] = [:]
        for index in turns.indices {
            guard let facts = turns[index].swarm else { continue }
            if facts.isPrompt { prompts += 1 }
            guard let closing = facts.posts.last(where: { $0.isClosing }) else {
                resolved[index]?.finished = nil
                continue
            }
            guard let post = swarm.post(closing.seq) else { continue }
            guard let id = post.roundID, let round = swarm.round(id), round.isFinished else {
                resolved[index]?.finished = nil
                continue
            }
            if let earlier = closed[id] {
                guard earlier.prompts == prompts || round.tasks.contains(where: { $0.openingSeq > earlier.seq }) else {
                    resolved[index]?.finished = nil
                    continue
                }
                resolved[earlier.index]?.finished = nil
            }
            closed[id] = (index, prompts, closing.seq)
            resolved[index]?.finished = ChatTurnSwarm.Finished(
                round: id, text: ChatSwarmPresentation.finishedText(round))
        }

        let unclosed = swarm.rounds.filter { $0.isFinished && closed[$0.id] == nil }
        guard !unclosed.isEmpty else { return }
        var latest: [Int: Int] = [:]
        for index in turns.indices {
            guard let facts = turns[index].swarm else { continue }
            if let id = resolved[index]?.startedRound { latest[id] = index }
            for post in facts.posts {
                if let id = swarm.post(post.seq)?.roundID { latest[id] = index }
            }
        }
        for round in unclosed {
            guard let index = latest[round.id].map({ lastTurn(of: round, from: $0, in: turns) }),
                let value = resolved[index], value.finished == nil
            else { continue }
            let turn = turns[index]
            let endsWithReply = turn.swarm?.isWake == true && turn.swarm?.isParked == false && turn.ending == .completed
            resolved[index]?.finished = ChatTurnSwarm.Finished(
                round: round.id, text: ChatSwarmPresentation.finishedText(round), followsReply: !endsWithReply)
        }
    }

    private static func lastTurn(of round: AgySwarmRound, from index: Int, in turns: [ChatTurn]) -> Int {
        var last = index
        for next in turns.indices[(index + 1)...] {
            guard let facts = turns[next].swarm else { continue }
            var ranWithin = facts.isWake
            if let startedAt = turns[next].startedAt, let endedAt = round.endedAt, startedAt < endedAt {
                ranWithin = true
            }
            guard ranWithin else { break }
            last = next
        }
        return last
    }

    private static func passed(
        in turns: [ChatTurn], isKnown: [Bool], opened: [Set<Int>], swarm: ChatSwarmModel,
        into resolved: inout [ChatTurnSwarm.Shown?]
    ) {
        let workers = swarm.members.filter(\.takesMessages).map(\.name)
        let known = Set(workers)
        var closed: Set<Int> = []
        for index in turns.indices {
            guard let facts = turns[index].swarm else { continue }
            if facts.isPrompt {
                var names: [String] = []
                var round: Int?
                for own in facts.posts where !own.isClosing && !own.names.isEmpty {
                    guard let post = swarm.post(own.seq), post.kind != .brief, !post.addressesAll,
                        let id = post.roundID, !opened[index].contains(id), !closed.contains(id),
                        !hadEnded(swarm.round(id), before: turns[index])
                    else { continue }
                    let passed = post.recipients.filter {
                        known.contains($0) && !facts.added.contains($0) && !names.contains($0)
                    }
                    guard !passed.isEmpty else { continue }
                    names += passed
                    round = id
                }
                if let addressee = facts.addressee(among: workers), !names.contains(addressee),
                    let post = firstPost(to: addressee, from: index, in: turns, swarm: swarm)
                {
                    names.append(addressee)
                    round = post.roundID ?? round
                }
                if !names.isEmpty || isKnown[index] {
                    resolved[index]?.passedTo = names
                    resolved[index]?.passedRound = round
                }
            }
            for own in facts.posts where own.isClosing {
                if let id = swarm.post(own.seq)?.roundID { closed.insert(id) }
            }
        }
    }

    private static func unpassedPrompts(in turns: [ChatTurn], swarm: ChatSwarmModel) -> [ChatEntryID] {
        let names = swarm.members.filter(\.takesMessages).map(\.name)
        let lastSeq = swarm.posts.last?.seq ?? 0
        var found: [ChatEntryID] = []
        for index in turns.indices.reversed() {
            let turn = turns[index]
            if hasAnswered(turn, isLast: index == turns.indices.last),
                turn.swarm?.posts.allSatisfy({ $0.seq <= lastSeq }) ?? true
            { break }
            guard let facts = turn.swarm, facts.isPrompt, let member = facts.recipient(among: names),
                !hasReached(member, since: index, in: turns, swarm: swarm)
            else { continue }
            found.append(turn.firstEntryID)
        }
        return found.reversed()
    }

    private static func hasAnswered(_ turn: ChatTurn, isLast: Bool = false) -> Bool {
        switch turn.ending {
        case .completed, .failed: true
        case .interrupted: isLast
        case nil: false
        }
    }

    private static func hasReached(
        _ member: String, since index: Int, in turns: [ChatTurn], swarm: ChatSwarmModel
    ) -> Bool {
        let own = Set(turns[index...].flatMap { $0.swarm?.posts.map(\.seq) ?? [] })
        let before = turns[..<index].reversed().lazy.compactMap { $0.swarm?.posts.map(\.seq).max() }.first ?? 0
        let startedAt = turns[index].startedAt?.addingTimeInterval(-1)
        for post in swarm.posts.reversed() {
            guard post.seq > before else { return false }
            guard post.isAgent, ChatSwarmConversation.reaches(member, post) else { continue }
            if own.contains(post.seq) { return true }
            if let startedAt, let date = post.date, date >= startedAt { return true }
        }
        return false
    }

    private static func hadEnded(_ round: AgySwarmRound?, before turn: ChatTurn) -> Bool {
        guard let round, round.isFinished, let endedAt = round.endedAt, let startedAt = turn.startedAt else {
            return false
        }
        return endedAt < startedAt
    }

    private static func firstPost(
        to member: String, from index: Int, in turns: [ChatTurn], swarm: ChatSwarmModel
    ) -> AgySwarmPost? {
        for next in turns.indices[index...] {
            guard let facts = turns[next].swarm else { continue }
            if next > index, facts.isPrompt, turns[index..<next].contains(where: { hasAnswered($0) }) {
                return nil
            }
            for own in facts.posts where !own.isClosing {
                guard let post = swarm.post(own.seq) else { continue }
                if post.addressesAll || post.recipients.contains(member) { return post }
            }
        }
        return nil
    }
}
