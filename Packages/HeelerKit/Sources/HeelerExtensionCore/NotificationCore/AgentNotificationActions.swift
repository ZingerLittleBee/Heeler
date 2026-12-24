import Foundation
import UserNotifications

package enum AgentNotificationCategory: String, CaseIterable, Sendable {
    case blocked = "dev.bybee.heeler.alert.blocked"
    case done = "dev.bybee.heeler.alert.done"

    package init?(status: AgentStatus) {
        switch status {
        case .blocked: self = .blocked
        case .done: self = .done
        default: return nil
        }
    }

    package var actions: [AgentNotificationAction] {
        switch self {
        case .blocked: [.approve, .deny]
        case .done: [.reply]
        }
    }

    package static func registered() -> Set<UNNotificationCategory> {
        Set(allCases.map { category in
            UNNotificationCategory(
                identifier: category.rawValue,
                actions: category.actions.map(\.notificationAction),
                intentIdentifiers: [])
        })
    }
}

package enum AgentNotificationAction: String, Sendable {
    case approve = "dev.bybee.heeler.alert.approve"
    case deny = "dev.bybee.heeler.alert.deny"
    case reply = "dev.bybee.heeler.alert.reply"

    fileprivate var notificationAction: UNNotificationAction {
        let options: UNNotificationActionOptions = [.authenticationRequired, .foreground]
        switch self {
        case .approve:
            return UNNotificationAction(
                identifier: rawValue, title: String(localized: "Approve"), options: options)
        case .deny:
            return UNNotificationAction(
                identifier: rawValue, title: String(localized: "Deny"), options: options)
        case .reply:
            return UNTextInputNotificationAction(
                identifier: rawValue, title: String(localized: "Reply"), options: options,
                textInputButtonTitle: String(localized: "Reply"),
                textInputPlaceholder: String(localized: "Reply to the Agent"))
        }
    }
}

package enum AgentNotificationResponse: Equatable, Sendable {
    case ignored
    case open
    case openWithReplyDraft(String)

    package init(actionIdentifier: String, userText: String?) {
        switch actionIdentifier {
        case UNNotificationDefaultActionIdentifier,
            AgentNotificationAction.approve.rawValue,
            AgentNotificationAction.deny.rawValue:
            self = .open
        case AgentNotificationAction.reply.rawValue:
            if let userText, !userText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                self = .openWithReplyDraft(userText)
            } else {
                self = .open
            }
        default:
            self = .ignored
        }
    }

    package var opensAgent: Bool {
        self != .ignored
    }

    package var replyDraft: String? {
        if case .openWithReplyDraft(let text) = self { return text }
        return nil
    }
}
