import Foundation

package enum RexEndpointFailure: Sendable, Equatable {
    case unreachable(String?)
    case certificateRefused
    case notOverTailscale
    case accountRefused
    case notRex
    case sshServerMissing
    case sshServerFailed
    case noSession
    case windowsNeedsSSH
}
