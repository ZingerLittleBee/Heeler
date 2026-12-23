import Foundation
import HeelerChatCore
import HeelerCore
import Observation

@MainActor
@Observable
package final class ChatSwarmModel {
    package private(set) var isPresent = false
    package private(set) var isLive = false
    package private(set) var id: String?
    package private(set) var rounds: [AgySwarmRound] = []
    package private(set) var members: [AgySwarmMember] = []
    package private(set) var channels: [AgySwarmSnapshot.Channel] = []
    package private(set) var posts: [AgySwarmPost] = []
    package private(set) var reading = AgySwarmEvidence.Reading.waiting
    package private(set) var agent = AgySwarmAgentActivity.none
    package private(set) var holdsActivePace = false

    @ObservationIgnored package private(set) var updatedAt: Date?
    @ObservationIgnored private var memberIndex: [String: Int] = [:]

    package init() {}

    package var current: AgySwarmRound? { rounds.last }

    package func apply(_ state: AgySwarmState?, isLive: Bool, now: Date = Date()) {
        guard let state else { return reset() }
        if id != state.id {
            id = state.id
            updatedAt = nil
        }
        switch state.reading {
        case .waiting: break
        case .current: if isLive { updatedAt = now }
        case .failed(let lastReadAt): updatedAt = lastReadAt ?? updatedAt
        }
        if posts != state.posts { posts = state.posts }
        if members != state.members {
            memberIndex = Dictionary(
                state.members.enumerated().map { ($0.element.name, $0.offset) }, uniquingKeysWith: { _, last in last })
            members = state.members
        }
        if channels != state.channels { channels = state.channels }
        if rounds != state.rounds { rounds = state.rounds }
        if reading != state.reading { reading = state.reading }
        if agent != state.agent { agent = state.agent }
        let holds = state.holdsActivePace && isLive
        if holdsActivePace != holds { holdsActivePace = holds }
        if self.isLive != isLive { self.isLive = isLive }
        let present = !state.rounds.isEmpty
        if isPresent != present { isPresent = present }
    }

    package func reset() {
        guard id != nil || isPresent else { return }
        isPresent = false
        isLive = false
        id = nil
        rounds = []
        members = []
        channels = []
        posts = []
        reading = .waiting
        agent = .none
        holdsActivePace = false
        updatedAt = nil
        memberIndex = [:]
    }

    package func post(_ seq: Int) -> AgySwarmPost? {
        let posts = posts
        var low = 0
        var high = posts.count
        while low < high {
            let middle = (low + high) / 2
            if posts[middle].seq < seq { low = middle + 1 } else { high = middle }
        }
        return low < posts.count && posts[low].seq == seq ? posts[low] : nil
    }

    package func member(_ name: String) -> AgySwarmMember? {
        let members = members
        return memberIndex[name].map { members[$0] }
    }

    package func round(containing task: Int) -> AgySwarmRound? {
        rounds.last { round in round.tasks.contains { $0.id == task } }
    }

    package func round(_ id: Int) -> AgySwarmRound? {
        rounds.last { $0.id == id }
    }
}
