import Foundation

package enum HostLink: Hashable {
    case opening
    case broken
    case open
}

package struct TerminalStatusPresentation: Equatable {
    package enum Kind: Equatable {
        case connecting
        case ended
        case finished
    }

    package let kind: Kind
    package let title: String
    package let message: String?
    package let dimsBackground: Bool

    package static let connecting = TerminalStatusPresentation(
        kind: .connecting,
        title: String(localized: "Connecting…"),
        message: nil,
        dimsBackground: false)

    package static let reconnecting = TerminalStatusPresentation(
        kind: .connecting,
        title: String(localized: "Reconnecting…"),
        message: nil,
        dimsBackground: false)

    package static let restarting = TerminalStatusPresentation(
        kind: .connecting,
        title: String(localized: "Restarting…"),
        message: String(localized: "The program was lost. A new shell takes its place in a moment."),
        dimsBackground: false)

    package static let finished = TerminalStatusPresentation(
        kind: .finished,
        title: String(localized: "Terminal Ended"),
        message: String(localized: "Its program exited, so it will not come back."),
        dimsBackground: true)

    package static func finishedMessage(exitCode: Int) -> String {
        String(localized: "Its program exited with code \(exitCode), so it will not come back.")
    }

    package static let coreGoneMessage = String(localized: "This Terminal belongs to a core that is gone. Open it again from the list.")

    package static let tmuxServerGoneMessage = String(
        localized: "This Pane belongs to a Tmux server that is gone. Open it again from the list.")

    package static let rexServerGoneMessage = String(
        localized: "This Terminal belongs to a Rex server that is gone. Open it again from the list.")

    package static func ended(message: String) -> TerminalStatusPresentation {
        TerminalStatusPresentation(
            kind: .ended,
            title: String(localized: "Session Ended"),
            message: message,
            dimsBackground: true)
    }

    package var hostLink: HostLink {
        if self == .reconnecting { return .broken }
        if self == .restarting { return .open }
        return .opening
    }

    package init?(status: AttachTerminalStore.Status) {
        switch status {
        case .waitingForSize, .connecting:
            self = .connecting
        case .reconnecting:
            self = .reconnecting
        case .ended(let message):
            self = .ended(message: message)
        case .restarting:
            self = .restarting
        case .finished:
            self = .finished
        case .live, .stopped:
            return nil
        }
    }

    private init(
        kind: Kind,
        title: String,
        message: String?,
        dimsBackground: Bool
    ) {
        self.kind = kind
        self.title = title
        self.message = message
        self.dimsBackground = dimsBackground
    }
}

