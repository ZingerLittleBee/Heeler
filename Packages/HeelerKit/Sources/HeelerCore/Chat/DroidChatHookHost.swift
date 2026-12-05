import Foundation

package enum DroidChatHookAction: Sendable {
    case launch, register, removeRegistration
}

package protocol DroidChatHookHost: Sendable {
    func prepareDroidChatHook(_ action: DroidChatHookAction) async throws -> String
}

package extension DroidChatHookHost {
    func prepareDroidChatHook(_ action: DroidChatHookAction) async throws -> String {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Droid Chat hooks"))
    }
}
