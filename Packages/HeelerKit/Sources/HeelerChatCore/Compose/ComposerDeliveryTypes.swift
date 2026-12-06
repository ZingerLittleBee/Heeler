import Foundation
import HeelerCore

package enum ComposerRoute: Sendable, Equatable {
    case terminal
    case chat
}

package enum ComposerRefusal: Equatable, Sendable {
    case agentBlocked
    case invalidText(String)
    case unsafeText(String)
    case commandAwaitsIdle(String)
    case commandRefusedWhileWorking(String)
    case commandUnavailable(String)
    case inputNotReady(String)
    case unconfirmedInputBox(String)
    case programNotAcceptingPaste
    case notSubmitted(String)

    package var message: String {
        switch self {
        case .agentBlocked:
            String(localized: "The Agent is waiting for an answer. Answer it first.")
        case .invalidText(let reason), .unsafeText(let reason):
            reason
        case .commandAwaitsIdle(let name):
            String(localized: "/\(name) is available once the Agent is idle.")
        case .commandRefusedWhileWorking(let reason), .commandUnavailable(let reason):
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
        case .agentBlocked, .commandAwaitsIdle, .commandRefusedWhileWorking, .commandUnavailable,
            .programNotAcceptingPaste, .notSubmitted:
            false
        case .invalidText, .unsafeText, .inputNotReady, .unconfirmedInputBox: true
        }
    }

    package var allowsSendAnyway: Bool {
        switch self {
        case .unsafeText, .commandRefusedWhileWorking, .commandUnavailable, .unconfirmedInputBox: true
        case .agentBlocked, .invalidText, .commandAwaitsIdle, .inputNotReady, .programNotAcceptingPaste,
            .notSubmitted:
            false
        }
    }

    package var clearsOnConversationChange: Bool {
        switch self {
        case .inputNotReady, .unconfirmedInputBox: true
        case .agentBlocked, .invalidText, .unsafeText, .commandAwaitsIdle, .commandRefusedWhileWorking,
            .commandUnavailable, .programNotAcceptingPaste, .notSubmitted:
            false
        }
    }

    package func endsWhenStatusBecomes(_ status: AgentStatus) -> Bool {
        switch self {
        case .agentBlocked: ChatAgentActivity(status) != .blocked
        case .commandAwaitsIdle, .commandRefusedWhileWorking: ChatAgentActivity(status) == .idle
        case .inputNotReady, .unconfirmedInputBox, .programNotAcceptingPaste: true
        case .invalidText, .unsafeText, .commandUnavailable, .notSubmitted: false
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
