import Foundation

import HeelerCore
import HeelerChatCore
import HeelerTransport
import HeelerDomain
#if canImport(HeelerCoreTestSupport)
import HeelerCoreTestSupport
#endif
#if canImport(HeelerChatCoreTestSupport)
import HeelerChatCoreTestSupport
#endif
#if canImport(HeelerTransportTestSupport)
import HeelerTransportTestSupport
#endif

extension AgentComposerSession {
    /// A session for tests that never stage: every upload fails.
    package convenience init(composer: AgentComposerStore) {
        self.init(
            composer: composer,
            stageImage: { _, _ in throw TransportError.cancelled },
            stageFile: { _, _ in throw TransportError.cancelled })
    }
}
