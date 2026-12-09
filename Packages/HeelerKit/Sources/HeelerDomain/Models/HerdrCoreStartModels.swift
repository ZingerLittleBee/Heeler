import Foundation
import HeelerCore

package enum CoreStartOffer: Equatable, Sendable {
    case start
    case instructions(command: String)
    case windowsInstructions(command: String)

    package var explanation: String? {
        switch self {
        case .start:
            nil
        case .instructions:
            String(localized: "A core started over SSH would run outside the desktop login session, so Heeler does not start one here. Open the Herdr app on that machine, or for headless installs run in a terminal there:")
        case .windowsInstructions:
            String(localized: "A core started over SSH would run outside your desktop session, so Heeler does not start one here. In a PowerShell window on that machine, not run as administrator, run:")
        }
    }
}

package struct CoreStartConfirmation: Equatable, Sendable {
    package let session: String

    package var message: String {
        String(localized: "This starts the Host's core session \"\(session)\" through your interactive login shell, so the core and every Terminal it starts get the environment of your own terminal. It also tries to turn on systemd linger for your user when it is off.")
    }

    package init(
        session: String
    ) {
        self.session = session
    }
}

package enum CoreStartState: Equatable, Sendable {
    case idle
    case running
    case started(session: String)
    case alreadyRunning(session: String)
    case failed(message: String)

    package var note: String? {
        switch self {
        case .idle, .running:
            nil
        case .started(let session):
            String(localized: "Started session \"\(session)\" with the environment of your own terminal.")
        case .alreadyRunning(let session):
            String(localized: "Herdr Core was already running for session \"\(session)\", so Start changed nothing.")
        case .failed(let message):
            message
        }
    }
}

package enum TmuxStartOffer: Equatable, Sendable {
    case start
    case instructions(command: String)

    package static func manualCommand(socketName: String) -> String {
        let normalized = TmuxSocketName.normalized(socketName)
        return normalized == TmuxSocketName.defaultName ? "tmux" : "tmux -L \(normalized)"
    }

    package var explanation: String? {
        switch self {
        case .start:
            nil
        case .instructions:
            String(localized: "A Tmux server started over SSH would run outside the desktop login session, so Heeler does not start one here. In a terminal on that machine, run:")
        }
    }
}

package struct TmuxStartConfirmation: Equatable, Sendable {
    package let socket: String

    package var message: String {
        if socket == TmuxSocketName.defaultName {
            return String(localized: "This starts a Tmux server on the default socket through your interactive login shell, so the server and every Pane it starts get the environment of your own terminal.")
        }
        return String(localized: "This starts a Tmux server on socket \"\(socket)\" through your interactive login shell, so the server and every Pane it starts get the environment of your own terminal.")
    }

    package init(
        socket: String
    ) {
        self.socket = socket
    }
}

package enum TmuxStartState: Equatable, Sendable {
    case idle
    case running
    case started(socket: String)
    case alreadyRunning(socket: String)
    case failed(message: String)

    package var note: String? {
        switch self {
        case .idle, .running:
            nil
        case .started(let socket):
            socket == TmuxSocketName.defaultName
                ? String(localized: "Started Tmux with the environment of your own terminal.")
                : String(localized: "Started Tmux on socket \"\(socket)\" with the environment of your own terminal.")
        case .alreadyRunning(let socket):
            socket == TmuxSocketName.defaultName
                ? String(localized: "Tmux was already running, so Start changed nothing.")
                : String(localized: "Tmux was already running on socket \"\(socket)\", so Start changed nothing.")
        case .failed(let message):
            message
        }
    }
}

