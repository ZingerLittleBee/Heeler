import Foundation
import HeelerCore

package enum ChatSessionEvidence: Equatable, Sendable {
    case bound(sessionID: String, transcriptRoot: String?, directory: String?)
    case picked(sessionID: String, transcriptRoot: String?)
    case pickUnconfirmed(ChatUnavailableReason)
    case unavailable(ChatUnavailableReason)
    case launching

    package var leavesItToAPick: Bool {
        if case .unavailable(let reason) = self { reason.leavesItToAPick } else { false }
    }
}
