import Foundation
import Observation
import HeelerExtensionCore

package struct AgentSessionSeed: Equatable, Sendable {
    package let session: AgentSessionInfo
    package let isNewLaunch: Bool
    package let transcriptRoot: String?

    package init(
        session: AgentSessionInfo,
        isNewLaunch: Bool = false,
        transcriptRoot: String? = nil
    ) {
        self.session = session
        self.isNewLaunch = isNewLaunch
        self.transcriptRoot = transcriptRoot
    }
}

@MainActor
@Observable
package final class EndedAgentResumes {
    @ObservationIgnored package private(set) var entries: [ConsoleAgent.ID: AgentSessionSeed] = [:]
    @ObservationIgnored private var unlistedSeeds: Set<ConsoleAgent.ID> = []

    package var seeds: [ConsoleAgent.ID: AgentSessionInfo] {
        entries.mapValues(\.session)
    }

    package init() {}

    package func seed(
        _ id: ConsoleAgent.ID,
        with session: AgentSessionInfo,
        isNewLaunch: Bool = false,
        transcriptRoot: String? = nil
    ) {
        entries[id] = AgentSessionSeed(
            session: session,
            isNewLaunch: isNewLaunch,
            transcriptRoot: transcriptRoot)
        unlistedSeeds.insert(id)
    }

    package func seed(for id: ConsoleAgent.ID) -> AgentSessionSeed? {
        entries[id]
    }

    package func clearNewLaunch(_ id: ConsoleAgent.ID) {
        guard let current = entries[id], current.isNewLaunch else { return }
        entries[id] = AgentSessionSeed(
            session: current.session,
            isNewLaunch: false,
            transcriptRoot: current.transcriptRoot)
    }

    package func dropSeed(_ id: ConsoleAgent.ID) {
        entries[id] = nil
        unlistedSeeds.remove(id)
    }

    package func retainSeeds(listed: Set<ConsoleAgent.ID>) {
        guard !entries.isEmpty else { return }
        unlistedSeeds.subtract(listed)
        let kept = entries.filter { listed.contains($0.key) || unlistedSeeds.contains($0.key) }
        if kept.count != entries.count { entries = kept }
    }
}
