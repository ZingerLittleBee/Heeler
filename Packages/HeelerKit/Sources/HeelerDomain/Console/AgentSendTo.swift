import Foundation
import HeelerExtensionCore
import HeelerCore
import HeelerChatCore

package struct SendToTarget: Equatable, Identifiable, Sendable {
    package let id: ConsoleAgent.ID
    package let paneID: String
    package let name: String
    package let receivesNatively: Bool
}

package enum SendToDelivery: Equatable, Sendable {
    case native
    case held
    case typed
}

package enum SendToNoticeKind: Equatable, Sendable {
    case sent
    case held
    case failed
}

package enum SendToNoticeEvent: Equatable, Sendable {
    case sentMessage
    case pickedTarget
    case draftEdited
    case incomingActivity
}

package enum SendToNoticeLifetime {
    package enum Clearing: Equatable, Sendable {
        case now
        case afterDwell
    }

    package static let sentLifetime: Duration = .seconds(4)
    package static let heldLifetime: Duration = .seconds(300)
    package static let minimumDwell: Duration = .milliseconds(1500)

    package static func lifetime(of kind: SendToNoticeKind) -> Duration? {
        switch kind {
        case .sent: sentLifetime
        case .held: heldLifetime
        case .failed: nil
        }
    }

    package static func clearing(_ kind: SendToNoticeKind, on event: SendToNoticeEvent) -> Clearing? {
        switch event {
        case .sentMessage, .pickedTarget:
            return .now
        case .draftEdited, .incomingActivity:
            return kind == .sent ? .afterDwell : nil
        }
    }

    package static func remainingDwell(shownFor elapsed: Duration) -> Duration {
        max(.zero, minimumDwell - elapsed)
    }
}

package enum SendToError: LocalizedError, Equatable {
    case notAccepting
    case targetGone

    package var errorDescription: String? {
        switch self {
        case .notAccepting: String(localized: "That Agent is not taking messages. Open it and try again.")
        case .targetGone: String(localized: "That Agent is no longer on this Host.")
        }
    }
}

extension ConsoleStore {
    package func sendToTargets(for sender: ConsoleAgent) -> [SendToTarget] {
        handOffTargets(for: sender).map { agent in
            SendToTarget(
                id: agent.id, paneID: paneAddress(of: agent), name: AgentTerminalDisplayTitle.title(for: agent),
                receivesNatively: claudeSessionID(of: agent) != nil)
        }
    }

    package func paneAddress(of agent: ConsoleAgent) -> String {
        capabilities(for: agent.hostID).copyablePaneID(agent.agent.paneID) ?? agent.agent.paneID
    }

    package func claudeSessionID(of agent: ConsoleAgent) -> String? {
        guard agent.agent.kind == ChatProgram.claude.rawValue else { return nil }
        if let session = agent.agent.agentSession, session.kind == .id, !session.value.isEmpty {
            return session.value
        }
        return existingChatStore(for: agent.id)?.followedConversation?.sessionID
    }

    package func sendToAgent(_ text: String, from sender: ConsoleAgent, to targetID: ConsoleAgent.ID) async throws -> SendToDelivery {
        guard let target = agents.first(where: { $0.id == targetID }) else { throw SendToError.targetGone }
        let hostID = sender.hostID
        if let targetSession = claudeSessionID(of: target) {
            let senderSession = claudeSessionID(of: sender)
            let mode = senderSession == nil
                ? nil
                : existingChatStore(for: sender.id)?.conversation.transcript.permissionMode
            let senderName = AgentTerminalDisplayTitle.title(for: sender)
            let messageID = UUID()
            let line = AgentMessage.nativeLine(
                body: text, senderAddress: AgentMessage.senderAddressPlaceholder, senderName: senderName,
                permissionClass: AgentMessage.permissionClass(forClaudeMode: mode), messageID: messageID)
            let script = AgentMessage.deliveryScript(
                targetSessionID: targetSession, senderSessionID: senderSession, line: line, messageID: messageID,
                fallbackAddress: AgentMessage.heelerAddress(name: senderName),
                bodyExcerpt: AgentMessage.bodyExcerpt(for: text))
            let output = try? await runAgentMessage(script, on: hostID)
            switch output.map(AgentMessage.outcome(stdout:)) {
            case .delivered?: return .native
            case .held?: return .held
            case .refused?:
                throw SendToError.notAccepting
            default: break
            }
        }
        let typed = AgentMessage.typedText(text, from: paneAddress(of: sender), to: paneAddress(of: target))
        do {
            _ = try await promptAgent(AgentPromptParams(target: target.agent.paneID, text: typed), on: hostID)
        } catch TransportError.hostFeatureUnavailable {
            try await pasteIntoAgent(typed, paneID: target.agent.paneID, on: hostID)
            try await sendAgentKeys(["enter"], to: target.agent.paneID, on: hostID)
        }
        return .typed
    }
}

package struct AgentMentionTrigger: Equatable, Sendable {
    package let token: String

    package var query: String { String(token.dropFirst()) }

    package static func detect(draft: String) -> AgentMentionTrigger? {
        SkillSuggestionTrigger.detect(draft: draft, prefixes: ["@"]).map { AgentMentionTrigger(token: $0.token) }
    }

    package func matches(in targets: [SendToTarget]) -> [SendToTarget] {
        let matched = query.isEmpty
            ? targets
            : targets.filter { $0.paneID.localizedStandardContains(query) || $0.name.localizedStandardContains(query) }
        return matched.sorted { lhs, rhs in
            let order = lhs.paneID.localizedStandardCompare(rhs.paneID)
            return order == .orderedSame ? lhs.id.hostID.uuidString < rhs.id.hostID.uuidString : order == .orderedAscending
        }
    }
}
