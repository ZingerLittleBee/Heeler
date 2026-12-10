import Foundation
import HeelerCore

package struct HostConnectionDetailPresentation: Equatable {
    package let hostID: Host.ID
    package let hostName: String
    package private(set) var icon: HostIcon
    package let address: String
    package let title: String
    package let tone: HostConnectionTone
    package let attempt: String?
    package let failure: TransportError
    package let summary: String
    package let detail: String?
    package let recoverySuggestion: String?
    package let isDialing: Bool
    package private(set) var canStop: Bool

    package init?(
        group: ConsoleHostSectionGroup,
        statuses: [Host.ID: EventsSessionStatus],
        standingFailures: [Host.ID: TransportError],
        lastFailure: TransportError? = nil
    ) {
        guard !group.servers.contains(where: { statuses[$0.id] == .connected }) else { return nil }
        let explained = ConsoleHostStatusPresentation.ranked(
            group, statuses: statuses, standingFailures: standingFailures
        ).lazy.compactMap { condition -> Self? in
            guard let server = group.servers.first(where: { $0.id == condition.serverID }) else {
                return nil
            }
            return Self(
                host: server, named: group.name, status: statuses[server.id],
                standingFailure: standingFailures[server.id], lastFailure: lastFailure)
        }.first
        guard var explained else { return nil }
        explained.icon = group.icon
        explained.canStop = group.servers.contains { server in
            switch statuses[server.id] {
            case .connecting, .reconnecting: true
            default: false
            }
        }
        self = explained
    }

    package init?(
        host: Host, named name: String? = nil, status: EventsSessionStatus?,
        standingFailure: TransportError?, lastFailure: TransportError? = nil
    ) {
        let failure: TransportError
        switch status {
        case .reconnecting(let attempt, _, let retrying):
            failure = retrying
            title = String(localized: "Reconnecting")
            tone = .reconnecting
            self.attempt = String(localized: "Attempt \(attempt)")
            isDialing = false
            canStop = true
        case .failed(let stopped):
            failure = stopped
            title = String(localized: "Can't Connect")
            tone = .unavailable
            attempt = nil
            isDialing = false
            canStop = false
        case .connecting:
            guard let previous = standingFailure ?? lastFailure else { return nil }
            failure = previous
            title = String(localized: "Connecting…")
            tone = .pending
            attempt = nil
            isDialing = true
            canStop = true
        default:
            return nil
        }
        hostID = host.id
        hostName = name ?? host.displayName
        icon = host.icon
        address = host.connectionSummary
        self.failure = failure
        let presentation = failure.presentation(
            usesHerdrEndpoint: host.herdrEndpoint != nil,
            usesCertificate: host.certificateProfileID != nil)
        summary = presentation.summary
        detail = presentation.detail
        let isStopped = if case .failed = status { true } else { false }
        recoverySuggestion = isStopped ? presentation.recoverySuggestion : nil
    }
}

