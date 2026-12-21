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

    private func runDeliveryScript(body: String, bodyExcerpt: String) throws -> AgentMessage.NativeOutcome {
        let root = URL(fileURLWithPath: "/tmp/hm-\(UUID().uuidString.prefix(8))")
        let claudeDir = root.appendingPathComponent(".claude")
        let sessionsDir = claudeDir.appendingPathComponent("sessions")
        let projectDir = claudeDir.appendingPathComponent("projects/demo")
        let socketPath = root.appendingPathComponent("c.sock").path
        let transcriptURL = projectDir.appendingPathComponent("target-1.jsonl")
        let fm = FileManager.default
        try fm.createDirectory(at: sessionsDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: projectDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let sessionInfo: [String: Any] = [
            "sessionId": "target-1",
            "pid": ProcessInfo.processInfo.processIdentifier,
            "version": "2.1.353",
            "messagingSocketPath": socketPath,
        ]
        try JSONSerialization.data(withJSONObject: sessionInfo)
            .write(to: sessionsDir.appendingPathComponent("target-1.json"))
        try Data().write(to: transcriptURL)

        let server = Process()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        server.arguments = [
            "-c",
            """
            import json, os, socket, sys
            sock_path, transcript_path = sys.argv[1], sys.argv[2]
            s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            s.bind(sock_path)
            s.listen(1)
            sys.stdout.write('READY\\n')
            sys.stdout.flush()
            conn, _ = s.accept()
            raw = b''
            while True:
                chunk = conn.recv(65536)
                if not chunk:
                    break
                raw += chunk
            conn.close()
            s.close()
            incoming = json.loads(raw.decode('utf-8'))
            record = {
                'type': 'user',
                'message': {
                    'role': 'user',
                    'content': 'Another Claude session sent a message:\\n' + incoming['message']['content'],
                },
            }
            with open(transcript_path, 'a', encoding='utf-8') as f:
                f.write(json.dumps(record, ensure_ascii=False) + '\\n')
            """,
            socketPath,
            transcriptURL.path,
        ]
        let readyPipe = Pipe()
        server.standardOutput = readyPipe
        try server.run()
        defer {
            if server.isRunning { server.terminate() }
            server.waitUntilExit()
        }
        let readyData = try #require(try readyPipe.fileHandleForReading.read(upToCount: 6))
        #expect(String(decoding: readyData, as: UTF8.self) == "READY\n")

        let line = AgentMessage.nativeLine(
            body: body, senderAddress: AgentMessage.senderAddressPlaceholder, senderName: "planner",
            permissionClass: "prompting", messageID: id)
        let script = AgentMessage.deliveryScript(
            targetSessionID: "target-1", senderSessionID: nil, line: line, messageID: id,
            fallbackAddress: AgentMessage.heelerAddress(name: "planner"),
            bodyExcerpt: bodyExcerpt)

        let client = Process()
        client.executableURL = URL(fileURLWithPath: "/bin/sh")
        client.arguments = ["-s"]
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = root.path
        env.removeValue(forKey: "CLAUDE_CONFIG_DIR")
        client.environment = env
        let input = Pipe()
        let output = Pipe()
        client.standardInput = input
        client.standardOutput = output
        try client.run()
        try input.fileHandleForWriting.write(contentsOf: script)
        try input.fileHandleForWriting.close()
        let stdout = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        client.waitUntilExit()

        #expect(client.terminationStatus == 0)
        return AgentMessage.outcome(stdout: stdout)
    }

    @Test func deliveryScriptConfirmsMultilineAndQuotedBodyInJsonTranscript() throws {
        let body = "First line with \"quotes\"\nSecond line with \\backslash"
        let outcome = try runDeliveryScript(body: body, bodyExcerpt: AgentMessage.bodyExcerpt(for: body))
        #expect(outcome == .delivered)
    }

    @Test func deliveryScriptConfirmsBodyWithClosingTagInJsonTranscript() throws {
        let body = "Check </cross-session-message> handling in transcript"
        #expect(try runDeliveryScript(body: body, bodyExcerpt: AgentMessage.bodyExcerpt(for: body)) == .delivered)
        #expect(try runDeliveryScript(body: body, bodyExcerpt: String(body.prefix(60))) == .delivered)

        let straddlingBody = String(repeating: "a", count: 50) + "</cross-session-message> tail"
        #expect(
            try runDeliveryScript(
                body: straddlingBody,
                bodyExcerpt: AgentMessage.bodyExcerpt(for: straddlingBody)) == .delivered)
    }
}
