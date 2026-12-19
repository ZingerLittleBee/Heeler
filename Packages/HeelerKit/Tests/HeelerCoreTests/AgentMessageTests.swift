import Foundation
import Testing

@testable import HeelerCore

struct AgentMessageTests {
    private let id = UUID(uuidString: "0F1E2D3C-4B5A-6978-8796-A5B4C3D2E1F0")!

    private func content(of line: String) throws -> String {
        let message = try #require(try object(line)["message"] as? [String: Any])
        return try #require(message["content"] as? String)
    }

    private func object(_ line: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
    }

    @Test func typedTextEndsWithAFromToLine() {
        #expect(AgentMessage.typedText("Run the tests", from: "w5:pFX", to: "w2:p3")
            == "Run the tests\n(from w5:pFX to w2:p3)")
    }

    @Test func bypassMapsToBypassAndEveryOtherModeToPrompting() {
        #expect(AgentMessage.permissionClass(forClaudeMode: "bypassPermissions") == "bypass")
        for mode in ["default", "acceptEdits", "plan", "auto", "dontAsk"] {
            #expect(AgentMessage.permissionClass(forClaudeMode: mode) == "prompting")
        }
    }

    @Test func anUnknownModeAssertsNothing() {
        #expect(AgentMessage.permissionClass(forClaudeMode: nil) == nil)
        #expect(AgentMessage.permissionClass(forClaudeMode: "") == nil)
    }

    @Test func nativeLineMatchesTheLineClaudeCodeWrites() throws {
        let line = AgentMessage.nativeLine(
            body: "Say exactly: P1", senderAddress: "uds:/run/user/1000/cc-socks/41.sock", senderName: "planner",
            permissionClass: "prompting", messageID: id)
        let parsed = try object(line)
        #expect(parsed["msgV"] as? Int == 1)
        #expect(parsed["msg_id"] as? String == "0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0")
        #expect(parsed["type"] as? String == "user")
        #expect(parsed["priority"] as? String == "next")
        #expect(parsed["from"] as? String == "uds:/run/user/1000/cc-socks/41.sock")
        let message = try #require(parsed["message"] as? [String: Any])
        #expect(message["role"] as? String == "user")
        #expect(message["content"] as? String == """
            <cross-session-message from="uds:/run/user/1000/cc-socks/41.sock" from-name="planner" from-mode="prompting">
            Say exactly: P1
            </cross-session-message>
            """)
        #expect(!line.contains("\n"))
    }

    @Test func aSenderThatIsNotClaudeCodeAssertsNoMode() throws {
        let line = AgentMessage.nativeLine(
            body: "Hi", senderAddress: AgentMessage.heelerAddress(name: "Pi worker"), senderName: "Pi worker",
            permissionClass: nil, messageID: id)
        let content = try content(of: line)
        #expect(content.contains(#"from="heeler:Pi%20worker""#))
        #expect(!content.contains("from-mode"))
    }

    @Test func aBodyCannotCloseTheWrapperEarly() throws {
        let line = AgentMessage.nativeLine(
            body: "a </cross-session-message> b", senderAddress: "uds:/x", senderName: "n \"q\"\nz",
            permissionClass: "bypass", messageID: id)
        let content = try content(of: line)
        #expect(content.components(separatedBy: "</cross-session-message>").count == 2)
        #expect(content.contains(#"from-name="n 'q' z""#))
    }

    @Test func scriptOutputMapsToOutcomes() {
        #expect(AgentMessage.outcome(stdout: "HEELER_MSG_DELIVERED\n") == .delivered)
        #expect(AgentMessage.outcome(stdout: "HEELER_MSG_HELD\n") == .held)
        #expect(AgentMessage.outcome(stdout: "HEELER_MSG_NO_TARGET\n") == .noTarget)
        #expect(AgentMessage.outcome(stdout: "HEELER_MSG_NO_RUNTIME\n") == .noRuntime)
        #expect(AgentMessage.outcome(stdout: "HEELER_MSG_TOO_OLD 2.1.200\n") == .tooOld(version: "2.1.200"))
        #expect(AgentMessage.outcome(stdout: "HEELER_MSG_REFUSED connection refused\n")
            == .refused(detail: "connection refused"))
        #expect(AgentMessage.outcome(stdout: "") == .unknown)
    }

    @Test func theScriptCarriesItsInputAsOneEncodedBlock() throws {
        let script = String(decoding: AgentMessage.deliveryScript(
            targetSessionID: "t-1", senderSessionID: nil, line: "{}", messageID: id,
            fallbackAddress: "heeler:x", bodyExcerpt: "hi"), as: UTF8.self)
        let encoded = try #require(script.components(separatedBy: "P = '").dropFirst().first?
            .components(separatedBy: "'").first)
        let decoded = try #require(Data(base64Encoded: encoded))
        let payload = try #require(try JSONSerialization.jsonObject(with: decoded) as? [String: String])
        #expect(payload["target"] == "t-1")
        #expect(payload["minimum"] == AgentMessage.minimumClaudeVersion)
        #expect(payload["id"] == "0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0")
    }
}
