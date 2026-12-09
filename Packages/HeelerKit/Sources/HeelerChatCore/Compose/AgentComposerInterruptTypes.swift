import Foundation
import HeelerCore

package enum AgentInterruptOutcome: Equatable, Sendable {
    case sent
    case failed(String)
    case sentLeavingWork(String)
}

package struct AgentStopWait: Equatable, Sendable {
    package var window: Duration
    package var unconfirmedNotice: String
    package var minimumGap: Duration = .zero

    package init(window: Duration, unconfirmedNotice: String, minimumGap: Duration = .zero) {
        self.window = window
        self.unconfirmedNotice = unconfirmedNotice
        self.minimumGap = minimumGap
    }

    package static let escape = AgentStopWait(
        window: .seconds(3), unconfirmedNotice: String(localized: "Esc went, but the Agent still shows Working."))

    package static let coreInterrupt = AgentStopWait(
        window: .seconds(1), unconfirmedNotice: String(localized: "Stop went, but the Agent still shows Working."))
}

package struct AgentComposerInterrupt {
    package static let escapeHint = String(localized: "Presses Esc to interrupt the Agent")
    package static let coreHint = String(localized: "Presses the Terminal's stop key to interrupt the Agent")
    package var wait: AgentStopWait
    package var accessibilityHint: String
    package var perform: @MainActor () async -> AgentInterruptOutcome

    package init(
        wait: AgentStopWait,
        accessibilityHint: String,
        perform: @escaping @MainActor () async -> AgentInterruptOutcome
    ) {
        self.wait = wait
        self.accessibilityHint = accessibilityHint
        self.perform = perform
    }

    package static func escape(
        _ perform: @escaping @MainActor () async -> AgentInterruptOutcome
    ) -> AgentComposerInterrupt {
        AgentComposerInterrupt(wait: .escape, accessibilityHint: escapeHint, perform: perform)
    }

    package static func terminal(
        forAgentKind kind: String, _ perform: @escaping @MainActor () async -> AgentInterruptOutcome
    ) -> AgentComposerInterrupt? {
        SupportedAgentKind(rawValue: kind) == .grok ? nil : .escape(perform)
    }

    package static func coreTerminal(
        forAgentKind kind: String, _ perform: @escaping @MainActor () async -> AgentInterruptOutcome
    ) -> AgentComposerInterrupt? {
        SupportedAgentKind(rawValue: kind) == .grok
            ? nil
            : AgentComposerInterrupt(wait: .coreInterrupt, accessibilityHint: coreHint, perform: perform)
    }
}
