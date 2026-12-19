import Foundation
import HeelerCore

package struct PendingAgentClose: Identifiable, Equatable, Sendable {
    package let id: UUID
    package let agent: ConsoleAgent
    package let title: String
    package let hostConnection: HostMachine.Connection?
    package var conversationIDs: [ResumableConversation.ID]
    package var isMarkedDone: Bool

    package var canMarkDone: Bool {
        hostConnection != nil && !conversationIDs.isEmpty
    }

    package init(
        id: UUID = UUID(),
        agent: ConsoleAgent,
        title: String,
        hostConnection: HostMachine.Connection?,
        conversationIDs: [ResumableConversation.ID],
        isMarkedDone: Bool = false
    ) {
        self.id = id
        self.agent = agent
        self.title = title
        self.hostConnection = hostConnection
        self.conversationIDs = conversationIDs
        self.isMarkedDone = isMarkedDone
    }
}
