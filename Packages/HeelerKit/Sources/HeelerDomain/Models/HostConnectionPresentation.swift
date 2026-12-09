import Foundation
import HeelerCore

package struct HostConnectionPresentation: Equatable {
    package let title: String
    package let accessibilityLabel: String
    package let tone: HostConnectionTone

    package init(
        status: EventsSessionStatus?,
        standingFailure: TransportError? = nil,
        latency: Duration?
    ) {
        switch status {
        case .connected:
            if let latency {
                let formattedLatency = HostLatencyFormatting.formatted(latency)
                title = formattedLatency
                accessibilityLabel = String(localized: "Connected, latency \(formattedLatency)")
            } else {
                title = String(localized: "Measuring…")
                accessibilityLabel = String(localized: "Connected, measuring latency")
            }
            tone = .connected
        case .reconnecting:
            title = String(localized: "Reconnecting…")
            accessibilityLabel = String(localized: "Reconnecting")
            tone = .reconnecting
        case .connecting:
            if standingFailure != nil {
                title = String(localized: "Unavailable")
                accessibilityLabel = String(localized: "Unavailable")
                tone = .unavailable
            } else {
                title = String(localized: "Connecting…")
                accessibilityLabel = String(localized: "Connecting")
                tone = .pending
            }
        case .failed, .ended:
            title = String(localized: "Unavailable")
            accessibilityLabel = String(localized: "Unavailable")
            tone = .unavailable
        case .suspended:
            title = String(localized: "Paused")
            accessibilityLabel = String(localized: "Connection paused")
            tone = .paused
        case nil:
            title = String(localized: "Connecting…")
            accessibilityLabel = String(localized: "Connecting")
            tone = .pending
        }
    }
}
