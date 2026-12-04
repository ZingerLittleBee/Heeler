import Foundation
import HeelerOverlay

extension OverlayStream {
    init(_ stream: OverlayDialedStream) {
        self.init(descriptor: stream.descriptor, release: stream.release)
    }
}

extension TransportError {
    init(overlay error: OverlayError, network: String, isPersistent: Bool = false) {
        switch error {
        case .startFailed(let detail):
            self = .overlayFailed(
                network: network, reason: isPersistent ? .startFailed(detail) : .notReady(detail))
        case .loginRequired(let url):
            self = .overlayFailed(network: network, reason: .loginRequired(url))
        case .dialFailed(let detail):
            self = .overlayFailed(network: network, reason: .unreachable(detail))
        case .timedOut:
            self = .overlayFailed(network: network, reason: .timedOut)
        case .cancelled:
            self = .cancelled
        case .invalidConfiguration(let detail):
            self = .overlayFailed(network: network, reason: .misconfigured(detail))
        case .invalidDestination(let detail):
            self = .overlayFailed(network: network, reason: .invalidDestination(detail))
        }
    }
}

extension SSHTransportSettings {
    init(
        host: Host,
        credentials: SSHCredentials,
        hostKeyPolicy: HostKeyPolicy,
        overlays: OverlayNetworkRuntime = .shared,
        routeLeases: HostRouteLeases = .shared,
        sftpRefusals: HostSFTPRefusals = .shared
    ) {
        self.init(
            host: host,
            credentials: credentials,
            hostKeyPolicy: hostKeyPolicy,
            overlayRoute: { overlays.route(for: $0) },
            routeLeases: routeLeases,
            sftpRefusals: sftpRefusals)
    }
}
