import Foundation
import HeelerCore

package enum AfterAnswerMode: String, CaseIterable, Sendable {
    case stay
    case next

    package static let defaultsKey = "chat.after-answer"

    package init(stored: String?) {
        self = stored == Self.next.rawValue ? .next : .stay
    }

    package static func current(in defaults: UserDefaults = .standard) -> AfterAnswerMode {
        AfterAnswerMode(stored: defaults.string(forKey: defaultsKey))
    }

    package var toggled: AfterAnswerMode { self == .stay ? .next : .stay }

    package var title: String {
        switch self {
        case .stay: String(localized: "Stay on this screen")
        case .next: String(localized: "Go to the next Agent that needs you")
        }
    }
}

package enum AfterAnswerLabelText {
    package static func switched(to mode: AfterAnswerMode) -> String {
        String(localized: "After I answer: \(mode.title)")
    }

    package static func wentTo(_ agentTitle: String, othersWaiting: Int) -> String {
        if othersWaiting > 1 {
            return String(localized: "Went to \(agentTitle). \(othersWaiting) more need you")
        }
        if othersWaiting == 1 {
            return String(localized: "Went to \(agentTitle). 1 more needs you")
        }
        return String(localized: "Went to \(agentTitle)")
    }

    package static var noOtherAgent: String {
        String(localized: "No other Agent needs you")
    }
}

package enum AfterAnswerRing {
    package struct Target: Equatable {
        package let agent: ConsoleAgent
        package let othersWaiting: Int
    }

    package static func next(
        after current: ConsoleAgent.ID,
        in agents: [ConsoleAgent],
        serverOrder: [Host.ID: Int],
        pinRank: (ConsoleAgent) -> Int?,
        isConnected: (Host.ID) -> Bool,
        hostFilter: Set<Host.ID>
    ) -> Target? {
        let ring = agents
            .filter { hostFilter.isEmpty || hostFilter.contains($0.hostID) }
            .consoleSorted(serverOrder: serverOrder, pinRank: pinRank, groupsByStatus: false)
        guard !ring.isEmpty else { return nil }
        let start = ring.firstIndex { $0.id == current } ?? -1
        var found: ConsoleAgent?
        var waiting = 0
        for step in 1...ring.count {
            let candidate = ring[(start + step + ring.count) % ring.count]
            guard candidate.id != current, candidate.agent.status == .blocked, isConnected(candidate.hostID)
            else { continue }
            if found == nil { found = candidate }
            waiting += 1
        }
        return found.map { Target(agent: $0, othersWaiting: waiting - 1) }
    }
}
