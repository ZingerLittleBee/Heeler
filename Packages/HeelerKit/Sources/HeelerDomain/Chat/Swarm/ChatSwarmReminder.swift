import Foundation

package struct ChatSwarmReminder: Equatable, Sendable {
    package enum Kind: Hashable, Sendable {
        case limit
        case model
        case stuck
        case restarted
        case idle
        case unanswered
    }

    package var kind: Kind
    package var member: String?
    package var button: String
    package var message: String

    package init(kind: Kind, member: String?, button: String, message: String) {
        self.kind = kind
        self.member = member
        self.button = button
        self.message = message
    }
}
