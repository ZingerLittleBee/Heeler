import Foundation
import HeelerChatCore
import HeelerCore

package struct ChatSwarmRelay: Equatable, Sendable {
    package let member: String
    package let message: String

    @MainActor
    package init?(prompt: String, swarm: ChatSwarmModel) {
        let names = swarm.members.filter(\.takesMessages).map(\.name)
        guard let addressed = ChatTurnSwarm.addressed(prompt, among: names) else { return nil }
        member = addressed.name
        message = addressed.message
    }

    package static func isOnItsWay(_ state: ChatPendingEcho.State) -> Bool {
        switch state {
        case .sending, .sent, .queued: true
        case .unconfirmed, .outcomeUnknown, .failed, .notDelivered, .discarded, .refused, .misdirected: false
        }
    }
}
