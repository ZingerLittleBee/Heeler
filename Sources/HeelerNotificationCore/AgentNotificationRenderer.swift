import Foundation
import UserNotifications

/// What the Notification Service Extension ends up showing: either decrypted
/// Agent Notification content or the generic fallback banner.
struct AgentNotificationAlert: Sendable, Equatable {
    let title: String
    let body: String
    /// Set only when Detailed alerts (#428) are on for the notification's Host.
    /// Names the destination the tap opens, e.g. `Open Github · FIRSTMATE`.
    let actionTitle: String?

    init(title: String, body: String, actionTitle: String? = nil) {
        self.title = title
        self.body = body
        self.actionTitle = actionTitle
    }
}

/// The service extension's logic as a pure function (#71): take the push's
/// `userInfo` and the registered Notification Keys, select the key by the
/// envelope's kid, decrypt, and phrase the alert as workspace, Agent kind, and
/// status. Anything undecryptable — missing or non-string envelope, unknown
/// kid, any `NotificationEnvelopeError` — degrades to `fallback`, which the
/// extension applies unconditionally so a forged push can never render
/// attacker-chosen text (spec #68, user story 20).
enum AgentNotificationRenderer {
    /// Mirrors the relay's generic wrap copy; deliberately unalarming.
    static let fallback = AgentNotificationAlert(title: "Heeler", body: String(localized: "Agent update"))

    static func alert(
        userInfo: [AnyHashable: Any], keys: [NotificationKeyRecord],
        detailed: (UUID) -> Bool = { _ in false }
    ) -> AgentNotificationAlert {
        guard let (record, payload) = NotificationEnvelope.open(userInfo: userInfo, keys: keys)
        else { return fallback }
        if detailed(record.hostID) {
            return detailedAlert(payload: payload)
        }
        return alert(
            workspace: payload.project, agentKind: payload.agentKind, status: payload.status)
    }

    /// What the extension hands back to iOS: the push's content with the
    /// alert rewritten and the default sound set. iOS plays nothing for an
    /// alert without a sound (#468); with it, the user can still turn sounds
    /// off under Settings > Notifications > Heeler.
    static func content(
        rewriting content: UNNotificationContent, keys: [NotificationKeyRecord],
        detailed: (UUID) -> Bool = { _ in false }
    ) -> UNNotificationContent {
        renderedContent(rewriting: content, keys: keys, detailed: detailed).content
    }

    /// Rewrites the push's content like `content(rewriting:keys:detailed:)`
    /// and returns the Detailed Alerts action title when enabled for the
    /// decrypted Host, so `NotificationService` can register its category.
    static func renderedContent(
        rewriting content: UNNotificationContent, keys: [NotificationKeyRecord],
        detailed: (UUID) -> Bool = { _ in false }
    ) -> (content: UNNotificationContent, actionTitle: String?) {
        let alert = alert(userInfo: content.userInfo, keys: keys, detailed: detailed)
        guard let rewritten = content.mutableCopy() as? UNMutableNotificationContent else {
            return (content, nil)
        }
        rewritten.title = alert.title
        // Cleared, not left alone: the relay's generic wrap may have set a
        // subtitle, and the decrypted copy has no use for one.
        rewritten.subtitle = ""
        rewritten.body = alert.body
        rewritten.sound = .default
        return (rewritten, alert.actionTitle)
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
    static func alert(
        workspace: String?, agentKind: String, status: AgentStatus
    ) -> AgentNotificationAlert {
        return AgentNotificationAlert(
            title: AgentNotificationIdentity.title(workspace: workspace, kind: agentKind),
            body: body(for: status))
    }

    /// Opt-in Detailed alert wording (#428): workspace and tab in the title,
    /// status, Agent kind, and launch directory in the body, plus a
    /// destination-named Open action. Terminal titles are still never used.
    static func detailedAlert(payload: NotificationPayload) -> AgentNotificationAlert {
        AgentNotificationAlert(
            title: AgentNotificationDetail.title(
                workspace: payload.project, tab: payload.tab, kind: payload.agentKind),
            body: AgentNotificationDetail.body(
                status: payload.status, kind: payload.agentKind, directory: payload.directory),
            actionTitle: AgentNotificationDetail.actionTitle(
                workspace: payload.project, tab: payload.tab, kind: payload.agentKind))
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
