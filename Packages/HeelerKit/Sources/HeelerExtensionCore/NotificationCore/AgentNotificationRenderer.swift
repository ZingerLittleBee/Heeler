import Foundation
import UserNotifications

/// What the Notification Service Extension ends up showing: either decrypted
/// Agent Notification content or the generic fallback banner.
package struct AgentNotificationAlert: Sendable, Equatable {
    package let title: String
    package let body: String

    package init(title: String, body: String) {
        self.title = title
        self.body = body
    }
}

/// The service extension's logic as a pure function (#71): take the push's
/// `userInfo` and the registered Notification Keys, select the key by the
/// envelope's kid, decrypt, and phrase the alert as workspace, Agent kind, and
/// status. Anything undecryptable — missing or non-string envelope, unknown
/// kid, any `NotificationEnvelopeError` — degrades to `fallback`, which the
/// extension applies unconditionally so a forged push can never render
/// attacker-chosen text (spec #68, user story 20).
package enum AgentNotificationRenderer {
    /// Mirrors the relay's generic wrap copy; deliberately unalarming.
    package static let fallback = AgentNotificationAlert(title: "Heeler", body: String(localized: "Agent update"))

    package static let approval = AgentNotificationAlert(
        title: String(localized: "Approval Needed"),
        body: String(localized: "Open Heeler to read the request and answer."))

    package static func alert(
        userInfo: [AnyHashable: Any], keys: [NotificationKeyRecord],
        detailed: (UUID) -> Bool = { _ in false }
    ) -> AgentNotificationAlert {
        rendering(userInfo: userInfo, keys: keys, detailed: detailed).alert
    }

    package static func category(
        userInfo: [AnyHashable: Any], keys: [NotificationKeyRecord]
    ) -> AgentNotificationCategory? {
        rendering(userInfo: userInfo, keys: keys, detailed: { _ in false }).category
    }

    private static func rendering(
        userInfo: [AnyHashable: Any], keys: [NotificationKeyRecord],
        detailed: (UUID) -> Bool
    ) -> (alert: AgentNotificationAlert, category: AgentNotificationCategory?) {
        guard let (record, payload) = NotificationEnvelope.open(userInfo: userInfo, keys: keys)
        else { return (fallback, nil) }
        if payload.isApproval { return (approval, nil) }
        let category = AgentNotificationCategory(status: payload.status)
        if detailed(record.hostID) {
            return (detailedAlert(payload: payload), category)
        }
        return (
            alert(workspace: payload.project, agentKind: payload.agentKind, status: payload.status),
            category
        )
    }

    /// What the extension hands back to iOS: the push's content with the
    /// alert rewritten and the default sound set. iOS plays nothing for an
    /// alert without a sound (#468); with it, the user can still turn sounds
    /// off under Settings > Notifications > Heeler.
    package static func content(
        rewriting content: UNNotificationContent, keys: [NotificationKeyRecord],
        detailed: (UUID) -> Bool = { _ in false }
    ) -> UNNotificationContent {
        let (alert, category) = rendering(userInfo: content.userInfo, keys: keys, detailed: detailed)
        guard let rewritten = content.mutableCopy() as? UNMutableNotificationContent else {
            return content
        }
        rewritten.categoryIdentifier = category?.rawValue ?? ""
        rewritten.title = alert.title
        // Cleared, not left alone: the relay's generic wrap may have set a
        // subtitle, and the decrypted copy has no use for one.
        rewritten.subtitle = ""
        rewritten.body = alert.body
        rewritten.sound = .default
        return rewritten
    }

    /// The one phrasing of an Agent Notification, shared by the push path
    /// above and the in-app foreground banner (#77) so the wording cannot
    /// drift between them.
    ///
    /// The workspace leads: with several agents running, it is what tells one
    /// notification from another — the agent kind rarely differs. The Host is
    /// deliberately absent: it is the same machine every time and spends the
    /// whole line on an address nobody reads. The encrypted wire still calls
    /// this value `project` for backward compatibility with older plugins.
    package static func alert(
        workspace: String?, agentKind: String, status: AgentStatus
    ) -> AgentNotificationAlert {
        return AgentNotificationAlert(
            title: AgentNotificationIdentity.title(workspace: workspace, kind: agentKind),
            body: body(for: status))
    }

    /// Opt-in Detailed alert wording (#428): workspace and tab in the title,
    /// status, Agent kind, and launch directory in the body. Terminal titles
    /// are still never used.
    package static func detailedAlert(payload: NotificationPayload) -> AgentNotificationAlert {
        AgentNotificationAlert(
            title: AgentNotificationDetail.title(
                workspace: payload.project, tab: payload.tab, kind: payload.agentKind),
            body: AgentNotificationDetail.body(
                status: payload.status, kind: payload.agentKind, directory: payload.directory))
    }

    private static func body(for status: AgentStatus) -> String {
        switch status {
        case .blocked: String(localized: "Blocked — waiting for input")
        case .done: String(localized: "Agent status Done", defaultValue: "Done", comment: "Agent status, not the button that closes a sheet")
        // Only a herdr-core Host sends it, under the Blocked trigger. Nothing is
        // waiting for an answer, so it reads as what it is.
        case AgentStatus(rawValue: "error"): String(localized: "Error")
        // The status set is open on the wire; render unrecognized values
        // factually instead of guessing at their meaning.
        default: String(localized: "Status: \(status.rawValue)")
        }
    }
}
