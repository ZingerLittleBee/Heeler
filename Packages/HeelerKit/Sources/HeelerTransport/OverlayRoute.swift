import Foundation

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

extension TransportError {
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
