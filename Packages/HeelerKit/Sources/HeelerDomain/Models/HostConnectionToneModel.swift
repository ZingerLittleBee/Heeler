import Foundation
import HeelerCore

package enum HostConnectionTone: Equatable, CaseIterable, Sendable {
    case connected
    case pending
    case paused
    case reconnecting
    case warning
    case unavailable
}

extension HostKeyReplacement {
    package var fingerprintCommand: String { presented.printCommand }

    package var trustActionTitle: String {
        jumpHost == nil ? String(localized: "Trust New Host Key") : String(localized: "Trust New Jump Host Key")
    }

    package var checkPrompt: String {
        jumpHost == nil ? String(localized: "On the Host, run") : String(localized: "On the Jump Host, run")
    }

    package var verificationNote: String {
        let windowsFolder = #"%ProgramData%\ssh"#
        return String(
            localized: "Trust the new key only if this prints the same fingerprint. On Windows, the key is under \(windowsFolder).")
    }

    package var confirmationTitle: String {
        jumpHost == nil ? String(localized: "Replace the trusted Host key?") : String(localized: "Replace the Jump Host's trusted key?")
    }

    package var confirmationMessage: String {
        guard let jumpHost else {
            return String(localized: "Compare the new key with what the command prints on the Host first. A changed key can indicate a reinstalled Host or an attack.")
        }
        return String(localized: "Jump Host: \(jumpHost.endpointDescription)\n\nCompare the new key with what the command prints on the Jump Host first. A changed key can indicate a reinstalled Jump Host or an attack.")
    }
}

extension HostServerKey {
    package var badgeLabel: String {
        guard let distinguishingName else { return kind.displayName }
        if kind == .herdrTUI { return distinguishingName }
        return "\(kind.displayName) · \(distinguishingName)"
    }
}

extension HostConnectionTone {
    package var spokenState: String {
        switch self {
        case .connected: String(localized: "connected")
        case .pending: String(localized: "connecting")
        case .paused: String(localized: "paused")
        case .reconnecting: String(localized: "reconnecting")
        case .warning: String(localized: "sync issue")
        case .unavailable: String(localized: "unavailable")
        }
    }
}
