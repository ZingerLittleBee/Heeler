import Foundation
import HeelerCore
import HeelerChatCore
#if canImport(HeelerChatCoreTestSupport)
import HeelerChatCoreTestSupport
#endif
import Testing
import HeelerExtensionCore

package enum AgyTranscriptFixtureHelpers {
    package static func step(
        _ index: Int, _ source: String, _ type: String, status: String = "DONE", content: String? = nil,
        calls: KeyValuePairs<String, JSONValue> = [:]
    ) -> JSONValue {
        var fields: [String: JSONValue] = [
            "step_index": .number(Double(index)), "source": .string(source), "type": .string(type),
            "status": .string(status), "created_at": .string("2026-11-07T16:\(String(format: "%02d", 20 + index)):00Z"),
        ]
        if let content { fields["content"] = .string(content) }
        if !calls.isEmpty {
            fields["tool_calls"] = .array(calls.map { .object(["name": .string($0.key), "args": $0.value]) })
        }
        return .object(fields)
    }

    package static func background(_ conversation: String, task: Int, _ description: String) -> String {
        "Created At: 2026-11-08T00:20:30+08:00\nTool is running as a background task with task id: "
            + "\(conversation)/task-\(task)\nTask Description: \(description)\n"
    }

    package static func system(_ content: String) -> String {
        "The following is a <SYSTEM_MESSAGE> not actually sent by the user.\n\n<SYSTEM_MESSAGE>\n"
            + "[Message] timestamp=2026-11-07T16:25:00Z sender=system priority=MESSAGE_PRIORITY_HIGH content="
            + content + "\n</SYSTEM_MESSAGE>"
    }

    package static func systemMessage(
        timestamp: String,
        sender: String,
        priority: String = "MESSAGE_PRIORITY_HIGH",
        content: String
    ) -> String {
        "The following is a <SYSTEM_MESSAGE> not actually sent by the user.\n\n<SYSTEM_MESSAGE>\n"
            + "[Message] timestamp=\(timestamp) sender=\(sender) priority=\(priority) content="
            + content + "\n</SYSTEM_MESSAGE>"
    }

    package static func jsonl(_ steps: [JSONValue]) -> String {
        steps.compactMap { step -> String? in
            guard let data = try? JSONEncoder().encode(step) else { return nil }
            return String(decoding: data, as: UTF8.self)
        }.joined(separator: "\n") + "\n"
    }

    package static func launchedSubagentResult(
        _ id: String,
        type: String = "research",
        role: String = "Codebase Researcher"
    ) -> String {
        """
        Created At: 2026-11-08T00:22:00+08:00
        Completed At: 2026-11-08T00:22:01+08:00
        Created the following subagent:
        {
          "conversationId": "\(id)",
          "description": "Read-only codebase research",
          "role": "\(role)",
          "type": "\(type)"
        }
        The subagent will send you a message when it has completed its task or requires guidance. There is no need to poll for its response.
        """
    }

    package static func captured(_ stem: String) throws -> ANSIScreen {
        guard stem.contains("-core-") else { return try ScreenFixture.screen(stem) }
        var paint = HerdrCoreFirstPaint()
        return try #require(paint.receive(Data(try ChatFixture.text("screens/core-paint/\(stem).paint").utf8)))
    }
}
