import Foundation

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
    package let tone: HostConnectionTone
    package let state: String?
    package let summary: String?
    package let detail: String?
    package let failureScope: FailureScope?
    package let offersRetry: Bool

    package static let ready = Self(
        readiness: .ready, tone: .connected, state: nil, summary: nil, detail: nil, failureScope: nil,
        offersRetry: false)

    package var isReady: Bool { readiness == .ready }

    private init(
        readiness: Readiness, tone: HostConnectionTone, state: String?, summary: String?, detail: String?,
        failureScope: FailureScope?, offersRetry: Bool
    ) {
        self.readiness = readiness
        self.tone = tone
        self.state = state
        self.summary = summary
        self.detail = detail
        self.failureScope = failureScope
        self.offersRetry = offersRetry
    }

    private init(stopped state: String, tone: HostConnectionTone, failureScope: FailureScope?, offersRetry: Bool) {
        self.init(
            readiness: .unavailable, tone: tone, state: state, summary: state, detail: nil,
            failureScope: failureScope, offersRetry: offersRetry)
    }

    package init(
        server: Host, status: EventsSessionStatus?, standingFailure: TransportError? = nil, kernel: String? = nil
    ) {
        switch status {
        case .connected:
            self = .ready
        case .connecting, nil:
            self.init(
                readiness: .connecting, tone: .pending, state: String(localized: "Connecting…"), summary: nil,
                detail: nil, failureScope: standingFailure.map(Self.scope), offersRetry: false)
        case .reconnecting(_, _, let failure), .failed(let failure):
            if Self.launchStartsServer(server, after: failure, kernel: kernel) {
                self = .ready
                return
            }
            let presentation = failure.presentation(
                usesHerdrEndpoint: server.herdrEndpoint != nil,
                usesCertificate: server.authMethod == .deviceKey && server.certificateProfileID != nil)
            self.init(
                readiness: .unavailable, tone: .unavailable, state: Self.state(for: failure),
                summary: presentation.summary, detail: presentation.message,
                failureScope: Self.scope(of: failure), offersRetry: true)
        case .suspended:
            self.init(stopped: String(localized: "Paused"), tone: .paused, failureScope: .host, offersRetry: true)
        case .ended:
            self.init(stopped: String(localized: "Unavailable"), tone: .paused, failureScope: nil, offersRetry: false)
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

    private static func state(for failure: TransportError) -> String {
        switch failure {
        case .herdrCoreNotRunning, .tmuxServerNotRunning, .tmuxStartOnMac, .rexServerNotRunning,
            .socketNotFound, .streamLocalOpenFailed:
            String(localized: "Not running")
        case .herdrCoreNotInstalled, .tmuxNotInstalled, .rexNotInstalled, .herdrBinaryNotFound:
            String(localized: "Not installed")
        case .herdrCoreUpdateRequired, .tmuxUpdateRequired, .protocolVersionMismatch:
            String(localized: "Update required")
        default:
            failure.isServerFailure ? String(localized: "Unavailable") : String(localized: "Can't connect")
        }
    }
}

package struct LaunchServerNotice: Identifiable, Equatable, Sendable {
    package let id: Host.ID
    package let label: String
    package let isSelected: Bool
    package let summary: String?
    package let detail: String?
    package let isDialing: Bool
    package let offersRetry: Bool
}
