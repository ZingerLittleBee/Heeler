import Foundation
import Observation

@MainActor
@Observable
final class EndedAgentResumes {
    @ObservationIgnored private(set) var seeds: [ConsoleAgent.ID: AgentSessionInfo] = [:]
    @ObservationIgnored private var unlistedSeeds: Set<ConsoleAgent.ID> = []

    func seed(_ id: ConsoleAgent.ID, with session: AgentSessionInfo) {
        seeds[id] = session
        unlistedSeeds.insert(id)
    }

    func dropSeed(_ id: ConsoleAgent.ID) {
        seeds[id] = nil
        unlistedSeeds.remove(id)
    }

    func retainSeeds(listed: Set<ConsoleAgent.ID>) {
        guard !seeds.isEmpty else { return }
        unlistedSeeds.subtract(listed)
        let kept = seeds.filter { listed.contains($0.key) || unlistedSeeds.contains($0.key) }
        if kept.count != seeds.count { seeds = kept }
    }
}
