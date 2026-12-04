import Foundation
import HeelerOverlay

/// How a Host's first hop reaches its SSH server through an Overlay Network
/// (ADR 0021). The route replaces only the byte stream under SSH: host-key
/// verification, authentication, and every channel stay the same.
///
/// `dial` opens one fresh TCP stream to `host:port` on the overlay within
/// `timeout`. It throws `TransportError` — `.overlayFailed` for the overlay's
/// own failures — so the app's error taxonomy is never bypassed.
struct OverlayRoute: Sendable {
    /// The Overlay Network's display name, for diagnostics and copy.
    let networkName: String
    let dial: @Sendable (_ host: String, _ port: UInt16, _ timeout: Duration) async throws
        -> OverlayDialedStream
}

extension TransportError {
    /// Maps a node failure into the app taxonomy. Cancellation stays plain
    /// `.cancelled`: it says nothing about the overlay. A start failure is
    /// `.notReady` (retryable) until `isPersistent` says retries have run out.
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

    /// The sign-in URL an overlay failure is waiting on, if any — including
    /// one route's, when every route failed.
    var overlayLoginURL: URL? {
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
