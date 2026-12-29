import Foundation
import UserNotifications

package enum AgentNotificationCategory: String, CaseIterable, Sendable {
    case done = "dev.bybee.heeler.alert.done"

    package init?(status: AgentStatus) {
        switch status {
        case .done: self = .done
        default: return nil
        }
    }

    package var actions: [AgentNotificationAction] {
        switch self {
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
    case reply = "dev.bybee.heeler.alert.reply"

    fileprivate var notificationAction: UNNotificationAction {
        UNTextInputNotificationAction(
            identifier: rawValue, title: String(localized: "Reply"),
            options: [.authenticationRequired, .foreground],
            textInputButtonTitle: String(localized: "Reply"),
            textInputPlaceholder: String(localized: "Reply to the Agent"))
    }
}

package enum AgentNotificationResponse: Equatable, Sendable {
    case ignored
    case open
    case openWithReplyDraft(String)

    package init(actionIdentifier: String, userText: String?) {
        switch actionIdentifier {
        case UNNotificationDefaultActionIdentifier:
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
