import Foundation
import HeelerCore

package struct StashPlan: Equatable, Sendable {
    package enum Stay: Equatable, Sendable {
        case working
        case blocked
        case lastTab
        case unsaved
    }

    package struct Item: Identifiable, Equatable, Sendable {
        package let agent: ConsoleAgent
        package let conversation: ResumableConversation?
        package var stay: Stay?

        package var id: ConsoleAgent.ID { agent.id }

        package var statusIsUnknown: Bool { agent.agent.status == .unknown }
    }

    package let items: [Item]

    package var goes: [Item] { items.filter { $0.stay == nil } }
    package var stays: [Item] { items.filter { $0.stay != nil } }

    package static func make(
        agents: [ConsoleAgent], conversations: [ConsoleAgent.ID: ResumableConversation]? = nil
    ) -> StashPlan {
        var items = agents.map { agent -> Item in
            let conversation = conversations?[agent.id]
            let stay: Stay? =
                switch agent.agent.status {
                case .working: .working
                case .blocked: .blocked
                default: conversations != nil && conversation == nil ? .unsaved : nil
                }
            return Item(agent: agent, conversation: conversation, stay: stay)
        }
        var workspaces: [String: [Int]] = [:]
        for (index, item) in items.enumerated() where item.stay == nil {
            workspaces["\(item.agent.hostID)/\(item.agent.agent.workspaceID)", default: []].append(index)
        }
        for indexes in workspaces.values {
            var byTab: [String: [Int]] = [:]
            for index in indexes { byTab[items[index].agent.agent.tabID, default: []].append(index) }
            let closing = byTab.values.filter { $0.count >= items[$0[0]].agent.tabPaneCount }
            let tabCount = items[indexes[0]].agent.workspaceTabCount
            guard tabCount > 0, closing.count >= tabCount,
                let kept = closing.min(by: { $0[0] < $1[0] })
            else { continue }
            for index in kept { items[index].stay = .lastTab }
        }
        return StashPlan(items: items)
    }
}

package struct PendingStash: Identifiable, Equatable, Sendable {
    package let id: UUID
    package let stash: Stash
    package let closes: [PendingAgentClose]
    package let stayingCount: Int

    package var title: String { stash.title }
}
