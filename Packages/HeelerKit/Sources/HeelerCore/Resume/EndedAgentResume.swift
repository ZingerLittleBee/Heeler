import Foundation
import Observation
import HeelerExtensionCore

@MainActor
@Observable
package final class EndedAgentResumes {
    @ObservationIgnored package private(set) var seeds: [ConsoleAgent.ID: AgentSessionInfo] = [:]
    @ObservationIgnored private var unlistedSeeds: Set<ConsoleAgent.ID> = []

    package init() {}

    package func seed(_ id: ConsoleAgent.ID, with session: AgentSessionInfo) {
        seeds[id] = session
        unlistedSeeds.insert(id)
    }

    package func dropSeed(_ id: ConsoleAgent.ID) {
        seeds[id] = nil
        unlistedSeeds.remove(id)
    }

    package func retainSeeds(listed: Set<ConsoleAgent.ID>) {
        guard !seeds.isEmpty else { return }
        unlistedSeeds.subtract(listed)
        let kept = seeds.filter { listed.contains($0.key) || unlistedSeeds.contains($0.key) }
        if kept.count != seeds.count { seeds = kept }
    }
}
