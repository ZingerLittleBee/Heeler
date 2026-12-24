import Foundation
import HeelerCore

package struct AgySwarmLook: Sendable {
    package var state: AgySwarmState
    package var hintedMembers: Set<String>
    package var nextLook: Duration?

    package init(state: AgySwarmState, hintedMembers: Set<String> = [], nextLook: Duration? = nil) {
        self.state = state
        self.hintedMembers = hintedMembers
        self.nextLook = nextLook
    }
}

enum AgySwarmPace {
    static let working = Duration.seconds(2)
    static let waiting = Duration.seconds(5)
    static let failed = Duration.seconds(10)
    static let resting = Duration.seconds(30)

    static func next(
        after state: AgySwarmState, evidence: AgySwarmEvidence, agent: AgySwarmAgentStatus, isFailing: Bool, now: Date
    ) -> Duration {
        if case .failed = state.reading { return failed }
        if agent == .gone { return resting }
        if state.rounds.last?.isFinished == true {
            if isFailing { return failed }
            return hasRunningMember(evidence, now: now) ? waiting : resting
        }
        if agent == .working || state.holdsActivePace { return working }
        return state.rounds.isEmpty && state.members.allSatisfy(\.isKilled) ? resting : waiting
    }

    private static func hasRunningMember(_ evidence: AgySwarmEvidence, now: Date) -> Bool {
        let oldest = now.addingTimeInterval(evidence.clockSkew - AgySwarmParser.stuckInterval)
        return evidence.members.contains { member in
            guard !member.isKilled, let digest = evidence.digests[member.name], digest.pausedSince == nil,
                let lastStepAt = digest.lastStepAt
            else { return false }
            return lastStepAt > oldest
        }
    }
}
