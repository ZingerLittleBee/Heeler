import Foundation
import HeelerCore

package struct PendingAgentClose: Identifiable, Equatable, Sendable {
    package let id: UUID
    package let agent: ConsoleAgent
    package let title: String
    package let hostConnection: HostMachine.Connection?
    package let stashID: UUID?
    package var conversationIDs: [ResumableConversation.ID]
    package var isMarkedDone: Bool

    package var canMarkDone: Bool {
        hostConnection != nil && !conversationIDs.isEmpty
    }

    package func detailRows(layout: AgentRowLayout) -> [[RenderedToken]] {
        let rows = AgentCardPresentation(agent: agent, layout: layout).rows
        return Array(rows.dropFirst().filter { !$0.isEmpty }.prefix(Self.maximumDetailRows))
    }

    package static let maximumDetailRows = 2

    package init(
        id: UUID = UUID(),
        agent: ConsoleAgent,
        title: String,
        hostConnection: HostMachine.Connection?,
        stashID: UUID? = nil,
        conversationIDs: [ResumableConversation.ID],
        isMarkedDone: Bool = false
    ) {
        self.id = id
        self.agent = agent
        self.title = title
        self.hostConnection = hostConnection
        self.stashID = stashID
        self.conversationIDs = conversationIDs
        self.isMarkedDone = isMarkedDone
    }
}
