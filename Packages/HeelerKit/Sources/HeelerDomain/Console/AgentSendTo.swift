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

/// What the Composer's line under a Send To message says happened to it.
package enum SendToNoticeKind: Equatable, Sendable {
    case sent
    case held
    case failed
}

/// Something that can make the Composer take that line down before its own
/// timer does.
package enum SendToNoticeEvent: Equatable, Sendable {
    /// The Composer sends a message, to another Agent or to its own.
    case sentMessage
    /// The Send To menu picks a target.
    case pickedTarget
    /// The draft changes to something other than empty. Sending empties it,
    /// which is not a new message.
    case draftEdited
    /// This Agent's status changed after the send: it began a reply, asked a
    /// question, finished, or was messaged.
    case incomingActivity
}

/// How long a Send To line stays up and what ends it early.
///
/// A confirmation is read at a glance and a failure needs the person, so only
/// the first has a short timer. A held message waits on an approval that
/// Claude Code gives up on after 5 minutes, and its row carries the only
/// Open terminal button, so it stays until then.
package enum SendToNoticeLifetime {
    package enum Clearing: Equatable, Sendable {
        /// At once: the person just started something new.
        case now
        /// After `minimumDwell`, so the line is on screen long enough to read
        /// even when something arrives right after the send.
        case afterDwell
    }

    package static let sentLifetime: Duration = .seconds(4)
    package static let heldLifetime: Duration = .seconds(300)
    package static let minimumDwell: Duration = .milliseconds(1500)

    /// How long the line stays with nothing else happening; nil keeps it
    /// until it is dismissed or the next send.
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

    /// How much longer a line shown `elapsed` ago must stay.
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
                id: agent.id, paneID: agent.agent.paneID, name: AgentTerminalDisplayTitle.title(for: agent),
                receivesNatively: claudeSessionID(of: agent) != nil)
        }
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
        let typed = AgentMessage.typedText(text, from: sender.agent.paneID, to: target.agent.paneID)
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
