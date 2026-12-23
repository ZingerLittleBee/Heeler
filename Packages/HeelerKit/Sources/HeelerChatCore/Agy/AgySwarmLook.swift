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

    static func next(after state: AgySwarmState, agent: AgySwarmAgentStatus) -> Duration {
        if case .failed = state.reading { return failed }
        switch agent {
        case .gone: return resting
        case .working: return working
        case .blocked, .idle: break
        }
        if state.holdsActivePace { return working }
        let isOpen = state.rounds.last?.isFinished == false
        return isOpen || state.members.contains { !$0.isKilled } ? waiting : resting
    }
}
