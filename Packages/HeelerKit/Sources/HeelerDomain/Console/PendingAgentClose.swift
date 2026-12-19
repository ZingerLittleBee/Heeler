import Foundation
import HeelerCore

package struct PendingAgentClose: Identifiable, Equatable, Sendable {
    package let id: UUID
    package let agent: ConsoleAgent
    package let title: String
    package let hostConnection: HostMachine.Connection?
    package var conversationIDs: [ResumableConversation.ID]
    package var isMarkedDone: Bool
    package var undoDeadline: Date?
    package var undoWindow: TimeInterval

    package var canMarkDone: Bool {
        hostConnection != nil && !conversationIDs.isEmpty
    }

    /// The rows after the first that the user's list fields give this Agent, as
    /// any Agent row shows them, so the bar tells apart Agents of one Workspace.
    /// The first row is `title`.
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
        conversationIDs: [ResumableConversation.ID],
        isMarkedDone: Bool = false,
        undoDeadline: Date? = nil,
        undoWindow: TimeInterval = 5
    ) {
        self.id = id
        self.agent = agent
        self.title = title
        self.hostConnection = hostConnection
        self.conversationIDs = conversationIDs
        self.isMarkedDone = isMarkedDone
        self.undoDeadline = undoDeadline
        self.undoWindow = undoWindow
    }
}
