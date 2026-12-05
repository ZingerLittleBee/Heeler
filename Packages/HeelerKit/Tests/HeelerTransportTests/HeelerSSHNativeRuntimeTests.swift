import HeelerSSH
import Testing
@testable import HeelerCore
@testable import HeelerChatCore
@testable import HeelerTransport
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport
import HeelerTransportTestSupport

@Suite("HeelerSSH Native Runtime")
struct HeelerSSHNativeRuntimeTests {
    @Test("libssh2 initializes at runtime")
    func initializesLibSSH2() {
        #expect(NativeRuntime.smokeTest())
    }
}
