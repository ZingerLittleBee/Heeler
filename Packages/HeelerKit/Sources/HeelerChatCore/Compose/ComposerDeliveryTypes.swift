import Foundation
import HeelerCore

package enum ComposerRoute: Sendable, Equatable {
    case terminal
    case chat
}

package enum ComposerRefusal: Equatable, Sendable {
    case agentBlocked
    case unsafeText(String)
    case commandAwaitsIdle(String)
    case commandUnavailable(String)
    case inputNotReady(String)
    case unconfirmedInputBox(String)
    case programNotAcceptingPaste
    case notSubmitted(String)

    package var message: String {
        switch self {
        case .agentBlocked:
            String(localized: "The Agent is waiting for an answer. Answer it first.")
        case .unsafeText(let reason):
            reason
        case .commandAwaitsIdle(let name):
            String(localized: "/\(name) is available once the Agent is idle.")
        case .commandUnavailable(let reason):
            reason
        case .inputNotReady(let reason), .unconfirmedInputBox(let reason):
            reason
        case .programNotAcceptingPaste:
            String(localized: "The program is not accepting a paste right now, so nothing was sent.")
        case .notSubmitted(let reason):
            reason
        }
    }

    package var suggestsTerminal: Bool {
        switch self {
        case .agentBlocked, .commandAwaitsIdle, .commandUnavailable, .programNotAcceptingPaste, .notSubmitted: false
        case .unsafeText, .inputNotReady, .unconfirmedInputBox: true
        }
    }

    package var clearsOnConversationChange: Bool {
        switch self {
        case .inputNotReady, .unconfirmedInputBox: true
        case .agentBlocked, .unsafeText, .commandAwaitsIdle, .commandUnavailable,
            .programNotAcceptingPaste, .notSubmitted:
            false
        }
    }

    package func endsWhenStatusBecomes(_ status: AgentStatus) -> Bool {
        switch self {
        case .agentBlocked: ChatAgentActivity(status) != .blocked
        case .commandAwaitsIdle: ChatAgentActivity(status) == .idle
        case .inputNotReady, .unconfirmedInputBox, .programNotAcceptingPaste: true
        case .unsafeText, .commandUnavailable, .notSubmitted: false
        }
    }
}

package typealias ChatSessionInputCheck = @MainActor @Sendable () async -> Bool

package typealias ComposerSessionCheck = @MainActor @Sendable (DroidDialogTarget?) async -> Bool

package enum CheckedSendOutcome: Equatable, Sendable {
    case submitted
    case refused(ComposerRefusal)
    case failed(String)
    case outcomeUnknown
}
