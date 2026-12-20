import Foundation
import Testing

@testable import HeelerCore

@Suite("Host transcript skim")
struct HostTranscriptSkimTests {
    private static let records = (0..<6).map {
        #"{"type":"assistant","uuid":"u\#($0)","message":{"role":"assistant","content":[{"type":"text","text":"line \#($0)"}]}}"#
    }

    private static func page(_ request: HostTranscriptSkim.Request) throws -> HostTranscriptSkim.Page {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-s"]
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        try input.fileHandleForWriting.write(contentsOf: HostTranscriptSkim.script(request))
        try input.fileHandleForWriting.close()
        let stdout = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
        return try HostTranscriptSkim.parse(stdout: stdout, request: request)
    }

    private static func transcript() throws -> (directory: URL, file: URL, data: Data) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("session.jsonl")
        let data = Data((records.joined(separator: "\n") + "\n").utf8)
        try data.write(to: file)
        return (directory, file, data)
    }

    private static func request(path: String, lookup: HostTranscriptSkim.Lookup) -> HostTranscriptSkim.Request {
        HostTranscriptSkim.Request(
            path: path, start: 0, end: 0, profile: .claude, isTail: true, anchorLength: 8, headLength: 16,
            lookup: lookup)
    }

    @Test func aLookupReadsTheTailOfTheFirstPathThatHoldsAFile() throws {
        let (directory, file, data) = try Self.transcript()
        defer { try? FileManager.default.removeItem(at: directory) }
        let request = Self.request(
            path: directory.appendingPathComponent("absent.jsonl").path,
            lookup: HostTranscriptSkim.Lookup(
                alternatives: [directory.path, file.path], region: 1 << 20, probe: #"[{,]"uuid":""#,
                probeLimit: 4_096))

        guard case .lines(let window) = try Self.page(request) else {
            Issue.record("expected the file's lines")
            return
        }

        #expect(window.found?.index == 2)
        #expect(window.found?.size == UInt64(data.count))
        #expect(window.found?.probe == Data((Self.records[0] + "\n").utf8))
        #expect(window.lines.map(\.data) == Self.records.map { Data($0.utf8) })
        #expect(window.end == UInt64(data.count))
        #expect(window.head == data.prefix(16))
        #expect(window.anchor == data.suffix(8))
    }

    @Test func aLookupReadsNoLinesWhileTheFileKeepsItsKnownSize() throws {
        let (directory, file, data) = try Self.transcript()
        defer { try? FileManager.default.removeItem(at: directory) }
        let request = Self.request(
            path: file.path,
            lookup: HostTranscriptSkim.Lookup(
                alternatives: [], region: 1 << 20, probe: "", probeLimit: 0, knownSize: UInt64(data.count)))

        guard case .lines(let unchanged) = try Self.page(request) else {
            Issue.record("expected the unchanged file's ends")
            return
        }

        #expect(unchanged.lines.isEmpty)
        #expect(unchanged.found?.size == UInt64(data.count))
        #expect(unchanged.end == UInt64(data.count))
        #expect(unchanged.head == data.prefix(16))
        #expect(unchanged.anchor == data.suffix(8))

        let added = #"{"type":"assistant","uuid":"u6","message":{"role":"assistant","content":[{"type":"text","text":"line 6"}]}}"#
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((added + "\n").utf8))
        try handle.close()

        guard case .lines(let grown) = try Self.page(request) else {
            Issue.record("expected the grown file's lines")
            return
        }

        #expect(grown.found?.size == UInt64(data.count + added.utf8.count + 1))
        #expect(grown.lines.map(\.data) == (Self.records + [added]).map { Data($0.utf8) })
    }

    @Test func agyProfileKeepsReorderedProseAndTrimsReorderedToolResults() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("transcript_full.jsonl")

        let longReply = "Here is **bold** with `{ let x = 1; }` " + String(repeating: "prose ", count: 300) + "**done**"
        let longThinking = "Inspect `{ a: [1, 2] }` " + String(repeating: "thought ", count: 250)
        let longPrompt = "<USER_REQUEST>\nFix `{ foo }` " + String(repeating: "details ", count: 250) + "\n</USER_REQUEST>"
        let longToolOutput = #"{"type":"PLANNER_RESPONSE"} "# + String(repeating: "output ", count: 300)
        let longCheckpoint = "<summary>State `{ ok: true }` " + String(repeating: "summary ", count: 250) + "</summary>"
        let base64Blob = String(repeating: "A", count: 4_096)

        func encoded(_ object: [String: Any], sorted: Bool = true) throws -> String {
            let options: JSONSerialization.WritingOptions = sorted ? [.sortedKeys] : []
            let data = try JSONSerialization.data(withJSONObject: object, options: options)
            return String(decoding: data, as: UTF8.self)
        }

        let plannerLine = try encoded([
            "content": longReply,
            "created_at": "2026-12-17T00:00:00Z",
            "source": "MODEL",
            "status": "DONE",
            "step_index": 1,
            "thinking": longThinking,
            "tool_calls": [["args": ["nested": ["k": "v"], "type": "GENERIC"], "name": "run_command"]],
            "type": "PLANNER_RESPONSE",
        ])
        let userLine =
            #"{"content": "# + String(decoding: try JSONEncoder().encode(longPrompt), as: UTF8.self)
            + #", "media": [{"data": "\#(base64Blob)", "mime_type": "image/png"}], "step_index": 0, "type": "USER_INPUT"}"#
        let toolLine = try encoded([
            "content": longToolOutput,
            "meta": ["type": "PLANNER_RESPONSE"],
            "step_index": 2,
            "type": "GENERIC",
        ])
        let checkpointLine = try encoded([
            "content": longCheckpoint,
            "step_index": 3,
            "type": "CHECKPOINT",
        ])

        let payload = Data(([plannerLine, userLine, toolLine, checkpointLine].joined(separator: "\n") + "\n").utf8)
        try payload.write(to: file)

        let request = HostTranscriptSkim.Request(
            path: file.path, start: 0, end: UInt64(payload.count), profile: .agy)
        guard case .lines(let window) = try Self.page(request) else {
            Issue.record("expected skimmed lines")
            return
        }
        try #require(window.lines.count == 4)

        #expect(window.lines[0].shortenedKeys == nil)
        #expect(window.lines[0].data == Data(plannerLine.utf8))

        #expect(window.lines[1].shortenedKeys == ["data"])
        let userStep = try #require(AgyStep.decode(window.lines[1]))
        #expect(userStep.kind == .userInput)
        #expect(userStep.isShortened)
        #expect(!userStep.isContentShortened)
        #expect(userStep.request?.isComplete == true)
        #expect(userStep.request?.text.contains(String(repeating: "details ", count: 250).trimmingCharacters(in: .whitespaces)) == true)

        #expect(window.lines[2].shortenedKeys == ["content"])
        let toolStep = try #require(AgyStep.decode(window.lines[2]))
        #expect(toolStep.kind == .toolResult)
        #expect(toolStep.isContentShortened)
        #expect((toolStep.content?.utf8.count ?? 0) <= HostTranscriptSkim.Profile.agy.detailCap)

        #expect(window.lines[3].shortenedKeys == nil)
        #expect(window.lines[3].data == Data(checkpointLine.utf8))
    }

    @Test func codexProfileClassifiesReorderedPayloadAndItemTypes() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("rollout.jsonl")

        func encoded(_ object: [String: Any]) throws -> String {
            let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
            return String(decoding: data, as: UTF8.self)
        }

        let agentMessage = try encoded([
            "payload": [
                "message": "Code `{ let x = 1; }` " + String(repeating: "reply ", count: 300),
                "type": "agent_message",
            ],
            "timestamp": "2026-12-17T00:00:00Z",
            "type": "event_msg",
        ])
        let commandCompleted = try encoded([
            "payload": [
                "item": [
                    "aggregated_output": "{log} " + String(repeating: "line ", count: 300),
                    "command": "ls -la",
                    "type": "CommandExecution",
                ],
                "type": "item_completed",
            ],
            "timestamp": "2026-12-17T00:00:01Z",
            "type": "event_msg",
        ])
        let answersOutput = try encoded([
            "payload": [
                "output": #"{"answers":{"q1":""# + String(repeating: "a", count: 2_000) + #""}}"#,
                "type": "function_call_output",
            ],
            "timestamp": "2026-12-17T00:00:02Z",
            "type": "response_item",
        ])

        let payload = Data(([agentMessage, commandCompleted, answersOutput].joined(separator: "\n") + "\n").utf8)
        try payload.write(to: file)

        let request = HostTranscriptSkim.Request(
            path: file.path, start: 0, end: UInt64(payload.count), profile: .codex)
        guard case .lines(let window) = try Self.page(request) else {
            Issue.record("expected skimmed codex lines")
            return
        }
        try #require(window.lines.count == 3)

        #expect(window.lines[0].shortenedKeys == nil)
        #expect(window.lines[0].data == Data(agentMessage.utf8))
        #expect(window.lines[1].shortenedKeys == ["aggregated_output"])
        #expect(window.lines[2].shortenedKeys == nil)
        #expect(window.lines[2].data == Data(answersOutput.utf8))
    }

    @Test func agyProfileKeepsReorderedReplyAfterHeavilyEscapedToolArgument() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("transcript_full.jsonl")

        let longReply = String(repeating: "reply ", count: 840) + "done"
        let heavilyEscaped = String(repeating: "x\n", count: 33_000)
        let data = try JSONSerialization.data(
            withJSONObject: [
                "content": longReply,
                "step_index": 1,
                "tool_calls": [["args": ["file_content": heavilyEscaped], "name": "write_file"]],
                "type": "PLANNER_RESPONSE",
            ],
            options: [.sortedKeys])
        let line = String(decoding: data, as: UTF8.self)
        let payload = Data((line + "\n").utf8)
        try payload.write(to: file)

        let request = HostTranscriptSkim.Request(
            path: file.path, start: 0, end: UInt64(payload.count), profile: .agy)
        guard case .lines(let window) = try Self.page(request) else {
            Issue.record("expected skimmed agy line")
            return
        }
        try #require(window.lines.count == 1)
        #expect(window.lines[0].shortenedKeys == nil)
        #expect(window.lines[0].data == Data(line.utf8))
    }

    @Test func agyProfileTrimsHeavilyEscapedGenericToolResult() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("transcript_full.jsonl")

        let heavilyEscaped = String(repeating: "x\n", count: 33_000)
        let data = try JSONSerialization.data(
            withJSONObject: [
                "content": heavilyEscaped,
                "step_index": 2,
                "type": "GENERIC",
            ],
            options: [.sortedKeys])
        let line = String(decoding: data, as: UTF8.self)
        let payload = Data((line + "\n").utf8)
        try payload.write(to: file)

        let request = HostTranscriptSkim.Request(
            path: file.path, start: 0, end: UInt64(payload.count), profile: .agy)
        guard case .lines(let window) = try Self.page(request) else {
            Issue.record("expected skimmed agy line")
            return
        }
        try #require(window.lines.count == 1)
        #expect(window.lines[0].shortenedKeys == ["content"])
        let step = try #require(AgyStep.decode(window.lines[0]))
        #expect(step.kind == .toolResult)
        #expect(step.isContentShortened)
        #expect((step.content?.utf8.count ?? 0) <= HostTranscriptSkim.Profile.agy.detailCap)
    }
}
