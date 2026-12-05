import Foundation

package enum OverlayFailure: Sendable, Equatable {
    case notConfigured
    case catalogUnreadable
    case misconfigured(String)
    case invalidDestination(String)
    case loginRequired(URL)
    case signedOut
    case notReady(String)
    case startFailed(String)
    case unreachable(String)
    case timedOut
}
