import Foundation
import HeelerCore

package struct LaunchServerAvailability: Equatable, Sendable {
    package enum Readiness: Equatable, Sendable {
        case ready
        case connecting
        case unavailable
    }

    package enum FailureScope: Equatable, Sendable {
        case host
        case server
    }

    package let readiness: Readiness
    package let state: String?
    package let title: String?
    package let suggestion: String?
    package let detail: String?
    package let failureScope: FailureScope?
    package let offersRetry: Bool

    package static let ready = Self(
        readiness: .ready, state: nil, title: nil, suggestion: nil, detail: nil, failureScope: nil,
        offersRetry: false)

    package var isReady: Bool { readiness == .ready }

    private init(
        readiness: Readiness, state: String?, title: String?, suggestion: String?, detail: String?,
        failureScope: FailureScope?, offersRetry: Bool
    ) {
        self.readiness = readiness
        self.state = state
        self.title = title
        self.suggestion = suggestion
        self.detail = detail
        self.failureScope = failureScope
        self.offersRetry = offersRetry
    }

    package init(
        server: Host, status: EventsSessionStatus?, standingFailure: TransportError? = nil, kernel: String? = nil
    ) {
        switch status {
        case .connected:
            self = .ready
        case .connecting, nil:
            self.init(
                readiness: .connecting, state: String(localized: "Connecting…"), title: nil, suggestion: nil,
                detail: nil, failureScope: standingFailure.map(Self.scope), offersRetry: false)
        case .reconnecting(_, _, let failure), .failed(let failure):
            if Self.launchStartsServer(server, after: failure, kernel: kernel) {
                self = .ready
                return
            }
            let presentation = failure.presentation(
                usesHerdrEndpoint: server.herdrEndpoint != nil,
                usesCertificate: server.authMethod == .deviceKey && server.certificateProfileID != nil)
            let headings = Self.headings(for: failure, server: server)
            self.init(
                readiness: .unavailable, state: headings.state, title: headings.title,
                suggestion: presentation.recoverySuggestion, detail: presentation.message,
                failureScope: Self.scope(of: failure), offersRetry: true)
        case .suspended:
            self.init(
                readiness: .unavailable, state: String(localized: "Paused"),
                title: String(localized: "Connection Paused"), suggestion: nil, detail: nil, failureScope: .host,
                offersRetry: true)
        case .ended:
            self.init(
                readiness: .unavailable, state: String(localized: "Unavailable"),
                title: String(localized: "\(LaunchHostChoice.serverLabel(for: server)) Unavailable"),
                suggestion: nil, detail: nil, failureScope: nil, offersRetry: false)
        }
    }

    private static func scope(of failure: TransportError) -> FailureScope {
        failure.isServerFailure ? .server : .host
    }

    private static func launchStartsServer(
        _ server: Host, after failure: TransportError, kernel: String?
    ) -> Bool {
        guard server.serverKind == .tmux, case .tmuxServerNotRunning = failure else { return false }
        return kernel != HerdrCoreLocator.macOSKernel
    }

    private static func headings(for failure: TransportError, server: Host) -> (state: String, title: String) {
        let label = LaunchHostChoice.serverLabel(for: server)
        switch failure {
        case .herdrCoreNotRunning, .tmuxServerNotRunning, .tmuxStartOnMac, .rexServerNotRunning,
            .socketNotFound, .streamLocalOpenFailed:
            return (String(localized: "Not running"), String(localized: "\(label) Not Running"))
        case .herdrCoreNotInstalled, .tmuxNotInstalled, .rexNotInstalled, .herdrBinaryNotFound:
            return (String(localized: "Not installed"), String(localized: "\(label) Not Installed"))
        case .herdrCoreUpdateRequired, .tmuxUpdateRequired, .protocolVersionMismatch:
            return (String(localized: "Update required"), String(localized: "\(label) Needs an Update"))
        default:
            return failure.isServerFailure
                ? (String(localized: "Unavailable"), String(localized: "\(label) Unavailable"))
                : (String(localized: "Can't connect"), String(localized: "Can't Connect to \(server.hostName)"))
        }
    }
}

package struct LaunchServerNotice: Equatable, Sendable {
    package let id: Host.ID
    package let title: String
    package let suggestion: String?
    package let detail: String?
    package let isChecking: Bool
    package let offersRetry: Bool
}
