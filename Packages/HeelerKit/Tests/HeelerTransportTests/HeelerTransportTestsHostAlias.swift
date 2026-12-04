import Foundation
import HeelerCore
import HeelerTransport

typealias Host = HeelerCore.Host

extension SSHTransportSettings {
    init(
        host: HeelerCore.Host,
        credentials: SSHCredentials,
        hostKeyPolicy: HostKeyPolicy,
        routeLeases: HostRouteLeases = .shared,
        sftpRefusals: HostSFTPRefusals = .shared
    ) {
        self.init(
            host: host,
            credentials: credentials,
            hostKeyPolicy: hostKeyPolicy,
            overlayRoute: { _ in
                OverlayRoute(networkName: "Overlay network") { _, _, _ in
                    throw TransportError.overlayFailed(network: "Overlay network", reason: .notConfigured)
                }
            },
            routeLeases: routeLeases,
            sftpRefusals: sftpRefusals)
    }
}
