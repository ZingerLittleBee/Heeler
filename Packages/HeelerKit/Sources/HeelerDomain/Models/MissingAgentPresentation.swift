import Foundation
import HeelerCore

package struct MissingAgentPresentation: Equatable {
    package enum Cause: Hashable {
        case hostSuspended
        case hostConnecting
        case hostReconnecting
        case hostFailed
        case hostLoadingAgents
        case paneGone
    }

    package enum RenderingMode: Equatable {
        case progress
        case staticUnavailable
    }

    package let cause: Cause
    package let title: String
    package let systemImage: String
    package let detail: String
    package let hostName: String?
    package let serverKind: ServerKind?
    package let failure: TransportError?
    package let certificateProfileID: String?
    private let namesHost: Bool

    package var message: String {
        guard namesHost, let hostName else { return detail }
        return "\(hostName): \(detail)"
    }

    package var renderingMode: RenderingMode {
        switch cause {
        case .hostConnecting, .hostReconnecting, .hostLoadingAgents:
            .progress
        case .hostSuspended, .hostFailed, .paneGone:
            .staticUnavailable
        }
    }

    package var awaitsHost: Bool { cause != .paneGone }

    package init(
        agentID: ConsoleAgent.ID,
        hostStatuses: [Host.ID: EventsSessionStatus],
        hosts: [Host],
        hostsAwaitingSnapshot: Set<Host.ID> = [],
        panesAwaitingForeground: Set<ConsoleAgent.ID> = [],
        hostStandingFailures: [Host.ID: TransportError] = [:]
    ) {
        let host = hosts.first { $0.id == agentID.hostID }
        hostName = host?.displayName
        serverKind = host?.serverKind
        let usesHerdrEndpoint = host?.herdrEndpoint != nil
        let assignedProfileID = host?.authMethod == .deviceKey ? host?.certificateProfileID : nil
        certificateProfileID = assignedProfileID
        func applyFailed(_ failure: TransportError) -> (
            Cause, String, String, String
        ) {
            (
                .hostFailed,
                String(localized: "Host Unavailable"),
                failure.isHostKeySecurityFailure
                    ? "exclamationmark.shield.fill" : "exclamationmark.triangle.fill",
                failure.presentation(
                    usesHerdrEndpoint: usesHerdrEndpoint,
                    usesCertificate: assignedProfileID != nil).message
            )
        }
        let hostStatus = hostStatuses[agentID.hostID]
        let standingFailure = hostStandingFailures[agentID.hostID]
        failure = switch hostStatus {
        case .failed(let failure): failure
        case .connecting: standingFailure
        default: nil
        }
        switch hostStatus {
        case .suspended:
            cause = .hostSuspended
            title = String(localized: "Connection Paused")
            systemImage = "pause.circle"
            detail = String(localized: "The connection is paused until Heeler becomes active.")
            namesHost = true
        case .connecting:
            if let standingFailure {
                (cause, title, systemImage, detail) = applyFailed(standingFailure)
            } else {
                cause = .hostConnecting
                title = String(localized: "Connecting…")
                systemImage = "dot.radiowaves.left.and.right"
                detail = String(localized: "Opening the connection.")
            }
            namesHost = true
        case .reconnecting(_, _, let failure):
            cause = .hostReconnecting
            title = String(localized: "Reconnecting…")
            systemImage = "arrow.trianglehead.2.clockwise"
            detail = failure.presentation.summary
            namesHost = true
        case .failed(let failure):
            (cause, title, systemImage, detail) = applyFailed(failure)
            namesHost = true
        case .connected:
            if hostsAwaitingSnapshot.contains(agentID.hostID) || panesAwaitingForeground.contains(agentID) {
                cause = .hostLoadingAgents
                title = String(localized: "Loading Agents…")
                systemImage = "hourglass"
                detail = String(localized: "Fetching the latest Agents.")
                namesHost = true
            } else {
                cause = .paneGone
                title = String(localized: "Agent Gone")
                systemImage = "rectangle.on.rectangle.slash"
                detail = Self.paneGoneMessage
                namesHost = false
            }
        case .ended, nil:
            cause = .paneGone
            title = String(localized: "Agent Gone")
            systemImage = "rectangle.on.rectangle.slash"
            detail = Self.unreportedMessage
            namesHost = false
        }
    }

    package static let paneGoneMessage =
        String(localized: "The Agent in this pane has exited, or the pane was closed. It shows here again if an Agent starts in the pane.")

    package static let unreportedMessage = String(localized: "This Agent's pane is no longer reported.")

    @MainActor
    package init(agentID: ConsoleAgent.ID, console: ConsoleStore, hosts: HostStore) {
        self.init(
            agentID: agentID,
            hostStatuses: console.hostStatuses,
            hosts: hosts.consoleHosts,
            hostsAwaitingSnapshot: console.hostsAwaitingSnapshot,
            panesAwaitingForeground: console.panesAwaitingForeground,
            hostStandingFailures: console.hostStandingFailures)
    }
}
