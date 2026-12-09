import Foundation
import HeelerChatCore

extension ChatStopPlan {
    @MainActor package func composerInterrupt(
        context: @escaping @MainActor () async throws -> ChatStopContext,
        agentKeys: ChatAgentKeysStore,
        followThrough: (@MainActor () -> ChatStopFollowThrough?)? = nil,
        confirmTarget: ChatStopVerification? = nil
    ) -> AgentComposerInterrupt {
        let keys = keys
        let check = Self.check(screenGuard, context: context, confirmTarget: confirmTarget)
        return AgentComposerInterrupt(wait: wait, accessibilityHint: accessibilityHint) {
            let after = followThrough?()
            switch await agentKeys.deliver(keys, unless: check) {
            case .sent:
                guard let after, let left = await agentKeys.afterQueued(after) else { return .sent }
                return .sentLeavingWork(left)
            case .withheld(let reason): return .failed(reason)
            case .failed: return .failed(Self.unreachableMessage)
            }
        }
    }
}
