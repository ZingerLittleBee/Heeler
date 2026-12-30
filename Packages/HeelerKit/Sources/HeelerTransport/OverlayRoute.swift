import Foundation
import Synchronization
import HeelerCore

package struct OverlayStream: Sendable {
    package let descriptor: Int32
    package let release: @Sendable () -> Void

    package init(descriptor: Int32, release: @escaping @Sendable () -> Void) {
        self.descriptor = descriptor
        self.release = release
    }
}

package struct OverlayRoute: Sendable {
    package let networkName: String
    package let dial: @Sendable (_ host: String, _ port: UInt16, _ timeout: Duration) async throws
        -> OverlayStream

    package init(
        networkName: String,
        dial: @escaping @Sendable (_ host: String, _ port: UInt16, _ timeout: Duration) async throws
            -> OverlayStream
    ) {
        self.networkName = networkName
        self.dial = dial
    }
}

package protocol OverlayRouteResolver: Sendable {
    func route(for networkID: UUID) -> OverlayRoute
    func tailnetIDs() -> [UUID]
}

extension OverlayRouteResolver {
    package func tailnetIDs() -> [UUID] { [] }
}

package enum OverlayRouteDefaults {
    private static let resolver = Mutex<(any OverlayRouteResolver)?>(nil)

    package static func register(_ value: any OverlayRouteResolver) {
        resolver.withLock { $0 = value }
    }

    package static func current() -> any OverlayRouteResolver {
        resolver.withLock { $0 } ?? UnconfiguredOverlayRouteResolver()
    }
}

private struct UnconfiguredOverlayRouteResolver: OverlayRouteResolver {
    func route(for networkID: UUID) -> OverlayRoute {
        OverlayRoute(networkName: String(localized: "Overlay network")) { _, _, _ in
            throw TransportError.overlayFailed(
                network: String(localized: "Overlay network"),
                reason: .notConfigured)
        }
    }
}

extension TransportError {
    package var needsOverlaySignIn: Bool {
        switch self {
        case .overlayFailed(_, .loginRequired), .overlayFailed(_, .signedOut):
            true
        case .noRouteReached(let failures):
            failures.contains { $0.error.needsOverlaySignIn }
        default:
            false
        }
    }

    package var overlayLoginURL: URL? {
        switch self {
        case .overlayFailed(_, .loginRequired(let url)):
            url
        case .noRouteReached(let failures):
            failures.lazy.compactMap(\.error.overlayLoginURL).first
        default:
            nil
        }
    }
}
