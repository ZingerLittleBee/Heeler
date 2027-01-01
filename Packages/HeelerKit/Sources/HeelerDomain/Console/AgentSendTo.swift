import Foundation
import HeelerExtensionCore
import HeelerCore
import HeelerChatCore

package struct SendToTarget: Equatable, Identifiable, Sendable {
    package let id: ConsoleAgent.ID
    package let address: String
    package let name: String
    package let workspace: String?
    package let detail: String
    package let mentionLabel: String
    package let receivesNatively: Bool

    package init(
        id: ConsoleAgent.ID, address: String, name: String, workspace: String? = nil, detail: String = "",
        mentionLabel: String? = nil, receivesNatively: Bool
    ) {
        self.id = id
        self.address = address
        self.name = name
        self.workspace = workspace
        self.detail = detail
        self.mentionLabel = mentionLabel ?? name
        self.receivesNatively = receivesNatively
    }

    package var mention: ComposerMention { ComposerMention(label: mentionLabel, name: name, address: address) }

    package func matches(_ query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty || name.localizedStandardContains(query) { return true }
        if workspace?.localizedStandardContains(query) == true { return true }
        return query.contains(where: \.isNumber) && address.hasPrefix(query)
    }
}

package struct SendToRow: Equatable, Identifiable, Sendable {
    package let target: SendToTarget
    package let kind: String
    package let status: AgentStatus
    package let refusal: SendToError?

    package var id: ConsoleAgent.ID { target.id }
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
    case needsAnswer
    case targetGone

    package var errorDescription: String? {
        switch self {
        case .notAccepting: String(localized: "That Agent is not taking messages.")
        case .needsAnswer: String(localized: "Answer its question first")
        case .targetGone: String(localized: "That Agent is no longer on this Host.")
        }
    }
}

package struct SendToSender: Sendable {
    package let id: ConsoleAgent.ID
    package let hostName: String
    package let workspaceID: String
    package let title: String
    package let agent: ConsoleAgent?

    package var hostID: Host.ID { id.hostID }
    package var paneID: String { id.paneID }

    package init(agent: ConsoleAgent) {
        id = agent.id
        hostName = agent.hostName
        workspaceID = agent.agent.workspaceID
        title = AgentTerminalDisplayTitle.title(for: agent)
        self.agent = agent
    }

    package init(terminal: ConsoleTerminal) {
        id = ConsoleAgent.ID(hostID: terminal.hostID, paneID: terminal.paneID)
        hostName = terminal.hostName
        workspaceID = terminal.workspaceID
        title = terminal.displayTitle
        agent = nil
    }
}

extension ConsoleStore {
    package func sendToTargets(for sender: ConsoleAgent) -> [SendToTarget] {
        sendToTargets(for: SendToSender(agent: sender))
    }

    package func sendToTargets(for sender: SendToSender) -> [SendToTarget] {
        let candidates = liveSiblings(hostID: sender.hostID, excluding: sender.id)
        let agents = Self.groupedByWorkspace(candidates, startingWith: sender.workspaceID)
        let addresses = agents.map(paneAddress)
        let names = agents.map { AgentTerminalDisplayTitle.title(for: $0).replacingOccurrences(of: "\n", with: " ") }
        return agents.indices.map { index in
            let agent = agents[index]
            let namesakes = agents.indices.filter { $0 != index && names[$0] == names[index] }
            let neighbours = namesakes.filter { agents[$0].workspaceLabel == agent.workspaceLabel }
            let distinction = neighbours.isEmpty
                ? nil
                : Self.distinction(
                    of: agent, address: addresses[index], among: neighbours.map { agents[$0] })
            return SendToTarget(
                id: agent.id, address: addresses[index], name: names[index], workspace: agent.workspaceLabel,
                detail: [agent.workspaceLabel, distinction].compactMap { $0 }.joined(separator: " · "),
                mentionLabel: namesakes.isEmpty
                    ? names[index]
                    : "\(names[index]) (\(distinction ?? agent.workspaceLabel ?? addresses[index]))",
                receivesNatively: claudeSessionID(of: agent) != nil)
        }
    }

    package func sendToRows(for sender: ConsoleAgent) -> [SendToRow] {
        sendToRows(for: SendToSender(agent: sender))
    }

    package func sendToRows(for sender: SendToSender) -> [SendToRow] {
        let live = Dictionary(agents.map { ($0.id, $0.agent) }, uniquingKeysWith: { first, _ in first })
        let rows = sendToTargets(for: sender).compactMap { target -> SendToRow? in
            guard let agent = live[target.id] else { return nil }
            return SendToRow(
                target: target, kind: agent.kind, status: agent.status,
                refusal: agent.status == .blocked && !target.receivesNatively ? .needsAnswer : nil)
        }
        return rows.filter { $0.refusal == nil } + rows.filter { $0.refusal != nil }
    }

    package func liveSiblings(hostID: Host.ID, excluding id: ConsoleAgent.ID) -> [ConsoleAgent] {
        agents.filter { $0.hostID == hostID && $0.id != id && !isSavedChat($0.id) }
    }

    package func paneAddress(of agent: ConsoleAgent) -> String {
        capabilities(for: agent.hostID).copyablePaneID(agent.agent.paneID) ?? agent.agent.paneID
    }

    private static func groupedByWorkspace(
        _ agents: [ConsoleAgent], startingWith senderWorkspaceID: String
    ) -> [ConsoleAgent] {
        var order = [senderWorkspaceID]
        for agent in agents where !order.contains(agent.agent.workspaceID) { order.append(agent.agent.workspaceID) }
        return order.flatMap { workspace in agents.filter { $0.agent.workspaceID == workspace } }
    }

    private static func distinction(
        of agent: ConsoleAgent, address: String, among others: [ConsoleAgent]
    ) -> String {
        if let tab = agent.tabLabel, !tab.isEmpty, !others.contains(where: { $0.tabLabel == tab }) { return tab }
        return address.count <= 12 ? address : "…\(address.suffix(4))"
    }

    package func claudeSessionID(of agent: ConsoleAgent) -> String? {
        guard agent.agent.kind == ChatProgram.claude.rawValue else { return nil }
        if let session = agent.agent.agentSession, session.kind == .id, !session.value.isEmpty {
            return session.value
        }
        return existingChatStore(for: agent.id)?.followedConversation?.sessionID
    }

    package func paneAddress(of sender: SendToSender) -> String {
        capabilities(for: sender.hostID).copyablePaneID(sender.paneID) ?? sender.paneID
    }

    package func sendToAgent(_ text: String, from sender: ConsoleAgent, to targetID: ConsoleAgent.ID) async throws -> SendToDelivery {
        try await sendToAgent(text, from: SendToSender(agent: sender), to: targetID)
    }

    package func sendToAgent(_ text: String, from sender: SendToSender, to targetID: ConsoleAgent.ID) async throws -> SendToDelivery {
        guard let target = agents.first(where: { $0.id == targetID }) else { throw SendToError.targetGone }
        let hostID = sender.hostID
        if let targetSession = claudeSessionID(of: target) {
            let senderSession = sender.agent.flatMap { claudeSessionID(of: $0) }
            let mode = senderSession == nil
                ? nil
                : existingChatStore(for: sender.id)?.conversation.transcript.permissionMode
            let senderName = sender.title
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
        guard target.agent.status != .blocked else { throw SendToError.needsAnswer }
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
        targets.filter { $0.matches(query) }
    }
}
