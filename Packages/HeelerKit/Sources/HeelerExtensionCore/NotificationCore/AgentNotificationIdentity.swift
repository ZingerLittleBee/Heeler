import Foundation

/// The compact Agent identity shared by alert notifications and Live
/// Activities. Workspace labels distinguish parallel Agents; the friendly
/// kind remains useful context without exposing terminal titles or custom
/// Agent names.
package enum AgentNotificationIdentity {
    package static func title(workspace: String?, kind: String) -> String {
        let kind = kindLabel(kind)
        guard let workspace = nonEmpty(workspace) else { return kind }
        return "\(workspace) · \(kind)"
    }

    package static func kindLabel(_ rawValue: String) -> String {
        let rawValue = nonEmpty(rawValue) ?? "unknown"
        return switch rawValue.lowercased() {
        case "pi": "Pi"
        case "claude": "Claude"
        case "codex": "Codex"
        case "gemini": "Gemini CLI"
        case "cursor": "Cursor Agent"
        case "devin": "Devin CLI"
        case "agy": "Antigravity"
        case "cline": "Cline"
        case "omp": "OMP"
        case "mastracode": "Mastra Code"
        case "opencode": "OpenCode"
        case "copilot": "GitHub Copilot CLI"
        case "kimi": "Kimi CLI"
        case "kiro": "Kiro CLI"
        case "droid": "Droid"
        case "amp": "Amp"
        case "grok": "Grok Build"
        case "hermes": "Hermes Agent"
        case "kilo": "Kilo Code"
        case "qodercli": "Qoder CLI"
        case "maki": "Maki"
        case "muse": "Muse"
        case "qwen": "Qwen Code"
        case "dsh-tui": "DeepSeek Harness"
        case "unknown": String(localized: "Unknown")
        default: rawValue
        }
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines),
            !trimmed.isEmpty
        else { return nil }
        return trimmed
    }
}

/// Opt-in Detailed alerts (#428): the alert names the Agent the way its Live
/// Activity does. Off by default, so the default alert stays the #260 wording.
/// Terminal titles are never used here: they are unstable TUI output (#260).
package enum AgentNotificationDetail {
    /// `workspace · tab` when both are known; otherwise today's
    /// `workspace · kind` identity.
    package static func title(workspace: String?, tab: String?, kind: String) -> String {
        if let workspace = nonEmpty(workspace), let tab = nonEmpty(tab) {
            return "\(workspace) · \(tab)"
        }
        return AgentNotificationIdentity.title(workspace: workspace, kind: kind)
    }

    /// `<status> · <Kind> in <directory>`; the directory part drops out when
    /// the Host did not send one.
    package static func body(status: AgentStatus, kind: String, directory: String?) -> String {
        let agent = AgentNotificationIdentity.kindLabel(kind)
        let statusText = statusLabel(status)
        if let directory = nonEmpty(directory) {
            return String(
                localized: "\(statusText) · \(agent) in \(directory)",
                comment: "Detailed Agent Notification body: status, Agent kind, and launch directory")
        }
        return String(
            localized: "\(statusText) · \(agent)",
            comment: "Detailed Agent Notification body: status and Agent kind")
    }

    private static func statusLabel(_ status: AgentStatus) -> String {
        switch status {
        case .blocked:
            String(localized: "Blocked", comment: "Agent status")
        case .done:
            String(
                localized: "Agent status Done", defaultValue: "Done",
                comment: "Agent status, not the button that closes a sheet")
        case AgentStatus(rawValue: "error"):
            String(localized: "Error")
        default:
            String(localized: "Status: \(status.rawValue)")
        }
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines),
            !trimmed.isEmpty
        else { return nil }
        return trimmed
    }
}

/// The per-Host Detailed alerts preference (#428), stored in the app group
/// shared with the Notification Service Extension so the extension can read
/// it while the app is not running. Absent means off.
package struct AgentNotificationDetailPreferences: @unchecked Sendable {
    /// The shared app group (the same id as
    /// `NotificationKeyStore.sharedAccessGroup`).
    package static let appGroup = "group.dev.bybee.heeler.shared"

    private let defaults: UserDefaults?

    package init(defaults: UserDefaults? = UserDefaults(suiteName: appGroup)) {
        self.defaults = defaults
    }

    package func isEnabled(forHost hostID: UUID) -> Bool {
        defaults?.bool(forKey: Self.key(hostID)) ?? false
    }

    package func setEnabled(_ enabled: Bool, forHost hostID: UUID) {
        if enabled {
            defaults?.set(true, forKey: Self.key(hostID))
        } else {
            defaults?.removeObject(forKey: Self.key(hostID))
        }
    }

    private static func key(_ hostID: UUID) -> String {
        "notifications.detailedAlerts.\(hostID.uuidString)"
    }
}
