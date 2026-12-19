import Foundation
import Testing

@testable import HeelerCore
@testable import HeelerChatCore
import HeelerChatCoreTestSupport

@Suite("Claude Code answers")
struct ClaudeAnswerTests {
    private static let questions = ChatPendingRequest(
        entryID: ChatEntryID("claude:ask"), callID: "toolu_1", kind: .question, toolName: "AskUserQuestion",
        summary: "Which size?",
        questions: [
            ChatQuestion(text: "Which size?", options: ["Small", "Large"]),
            ChatQuestion(text: "Which colors?", options: ["Red", "Blue", "Green"], isMultiSelect: true),
        ])

    private static let command = ChatPendingRequest(
        entryID: ChatEntryID("claude:bash"), callID: "toolu_2", kind: .command, toolName: "Bash",
        summary: "touch 'a b'")

    private static func waiting(_ name: String, tool: String, input: [String: Any]) throws -> ClaudeAnswer.Waiting {
        let object: [String: Any] = ["hook_event_name": "PermissionRequest", "tool_name": tool, "tool_input": input]
        return ClaudeAnswer.Waiting(name: name, input: try JSONSerialization.data(withJSONObject: object))
    }

    private static func decision(_ payload: Data) throws -> [String: Any] {
        let object = try #require(try JSONSerialization.jsonObject(with: payload) as? [String: Any])
        let output = try #require(object["hookSpecificOutput"] as? [String: Any])
        return try #require(output["decision"] as? [String: Any])
    }

    @Test func answersNameTheCallsOptionsAndKeepTypedText() {
        let choice = ClaudeAnswer.answers(for: Self.questions, [.text(" mine\nsecond "), .options([2, 0], text: "Pink")])
        #expect(choice == .answers(["mine\nsecond", "Red, Green, Pink"]))
        #expect(ClaudeAnswer.answers(for: Self.questions, [.option(2), .option(0)]) == nil)
        #expect(ClaudeAnswer.answers(for: Self.questions, [.skipped, .option(0)]) == nil)
        #expect(ClaudeAnswer.answers(for: Self.questions, [.option(0)]) == nil)
    }

    @Test func theDecisionGoesToTheOneHookWaitingOnTheCall() throws {
        let other = try Self.waiting("1.2", tool: "Bash", input: ["command": "ls"])
        let asked = try Self.waiting("1.3", tool: "Bash", input: ["command": "touch 'a b'"])

        let found = try #require(ClaudeAnswer.decision(.deny, for: Self.command, among: [other, asked]))
        #expect(found.name == "1.3")
        #expect(try Self.decision(found.payload)["behavior"] as? String == "deny")
        #expect(try Self.decision(found.payload)["interrupt"] as? Bool == true)
        #expect(ClaudeAnswer.decision(.allow, for: Self.command, among: [other]) == nil)
        #expect(ClaudeAnswer.decision(.allow, for: Self.command, among: [asked, asked]) == nil)
    }

    @Test func aPlanCardsChoicesAreThePlansDecisions() throws {
        let plan = ChatPendingRequest(
            entryID: ChatEntryID("claude:plan"), callID: "toolu_3", kind: .other, toolName: "ExitPlanMode",
            summary: "# Plan")
        let dialog = try #require(
            ClaudeDialogParser.parse(try ScreenFixture.screen("claude-16-c6-exitplan-1")).dialog)
        func choice(_ role: DialogOptionRole) -> ClaudeAnswer.Choice? {
            guard let option = dialog.options.first(where: { $0.role == role }) else { return nil }
            let action: DialogAction =
                role == .otherText
                ? .respond(ordinal: option.ordinal, text: " add a test ") : .choose(ordinal: option.ordinal)
            return ClaudeAnswer.choice(action, on: dialog, request: plan)
        }

        #expect(choice(.approve) == .approvePlan(mode: "default"))
        #expect(choice(.otherText) == .revisePlan("add a test"))

        let waiting = try Self.waiting("1.2", tool: "ExitPlanMode", input: ["plan": "# Plan"])
        let approved = try #require(
            ClaudeAnswer.decision(.approvePlan(mode: "acceptEdits"), for: plan, among: [waiting]))
        let decision = try Self.decision(approved.payload)
        #expect(decision["updatedInput"] as? [String: String] == ["plan": "# Plan"])
        #expect((decision["updatedPermissions"] as? [[String: String]])?.first?["mode"] == "acceptEdits")
    }

    @Test func aNoteOnNoDeclinesWithoutStoppingTheTurn() throws {
        let waiting = try Self.waiting("1.2", tool: "Bash", input: ["command": "touch 'a b'"])

        let found = try #require(
            ClaudeAnswer.decision(.denyWithNote("use ls"), for: Self.command, among: [waiting]))

        let decision = try Self.decision(found.payload)
        #expect(decision["interrupt"] == nil)
        #expect((decision["message"] as? String)?.hasSuffix("the user said:\nuse ls") == true)
    }

    @Test func questionAnswersKeepTheCallsInput() throws {
        let input: [String: Any] = [
            "questions": Self.questions.questions.map { ["question": $0.text, "header": "H"] }
        ]
        let waiting = try Self.waiting("1.2", tool: "AskUserQuestion", input: input)

        let found = try #require(
            ClaudeAnswer.decision(.answers(["Large", "Red"]), for: Self.questions, among: [waiting]))

        let updated = try #require(try Self.decision(found.payload)["updatedInput"] as? [String: Any])
        #expect(updated["answers"] as? [String: String] == ["Which size?": "Large", "Which colors?": "Red"])
        #expect((updated["questions"] as? [Any])?.count == 2)
    }

    @Test func theScriptsReachAWaitingHook() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("claude-answers-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var repository = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { repository.deleteLastPathComponent() }
        let source = repository.appendingPathComponent("plugin/src/claude-answer-hook.sh")
        try FileManager.default.copyItem(at: source, to: folder.appendingPathComponent("hook.sh"))

        let hook = try Self.shell([folder.appendingPathComponent("hook.sh").path], folder: folder)
        try hook.input.write(
            contentsOf: Data(
                #"{"hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"touch 'a b'"}}"#.utf8))
        try hook.input.close()

        let list = ClaudeAnswer.listScript(processIDs: [Int(ProcessInfo.processInfo.processIdentifier)])
        var waiting: [ClaudeAnswer.Waiting] = []
        for _ in 0..<100 where waiting.isEmpty {
            try await Task.sleep(for: .milliseconds(50))
            waiting = ClaudeAnswer.waiting(stdout: try Self.run(list, folder: folder))
        }
        let found = try #require(ClaudeAnswer.decision(.allow, for: Self.command, among: waiting))
        let delivery = ClaudeAnswer.deliveryScript(name: found.name, payload: found.payload)

        #expect(ClaudeAnswer.outcome(stdout: try Self.run(delivery, folder: folder)) == .delivered)
        hook.process.waitUntilExit()
        #expect(hook.output.readDataToEndOfFile() == found.payload)
        #expect(ClaudeAnswer.outcome(stdout: try Self.run(delivery, folder: folder)) == .absent)
    }

    @Test func anImmediateStopDoesNotHideASentDelivery() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("claude-answers-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var repository = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { repository.deleteLastPathComponent() }
        let source = repository.appendingPathComponent("plugin/src/claude-answer-hook.sh")
        let hookPath = folder.appendingPathComponent("hook.sh")
        try FileManager.default.copyItem(at: source, to: hookPath)

        let hook = try Self.shell([hookPath.path], folder: folder)
        try hook.input.write(
            contentsOf: Data(
                #"{"hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"touch 'a b'"}}"#.utf8))
        try hook.input.close()

        let list = ClaudeAnswer.listScript(processIDs: [Int(ProcessInfo.processInfo.processIdentifier)])
        var waiting: [ClaudeAnswer.Waiting] = []
        for _ in 0..<100 where waiting.isEmpty {
            try await Task.sleep(for: .milliseconds(50))
            waiting = ClaudeAnswer.waiting(stdout: try Self.run(list, folder: folder))
        }
        let found = try #require(
            ClaudeAnswer.decision(.denyWithNote("use ls"), for: Self.command, among: waiting))
        let delivery = ClaudeAnswer.deliveryScript(name: found.name, payload: found.payload)

        let stopTask = Task.detached {
            hook.process.waitUntilExit()
            let stop = try Self.shell([hookPath.path], folder: folder)
            try stop.input.write(contentsOf: Data(#"{"hook_event_name":"Stop"}"#.utf8))
            try stop.input.close()
            stop.process.waitUntilExit()
        }

        let outcome = ClaudeAnswer.outcome(stdout: try Self.run(delivery, folder: folder))
        try await stopTask.value
        #expect(outcome == .delivered)
        #expect(hook.output.readDataToEndOfFile() == found.payload)
        let remaining = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(remaining == ["hook.sh"])
    }

    @Test func aDelayedClaimReportsUnknownInsteadOfAbsent() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("claude-answers-\(UUID())")
        let shimDir = folder.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: shimDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var repository = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { repository.deleteLastPathComponent() }
        let source = repository.appendingPathComponent("plugin/src/claude-answer-hook.sh")
        let hookPath = folder.appendingPathComponent("hook.sh")
        try FileManager.default.copyItem(at: source, to: hookPath)

        let release = folder.appendingPathComponent("release")
        let catShim = shimDir.appendingPathComponent("cat")
        try Data(
            """
            #!/bin/sh
            if [ "$#" -gt 0 ]; then
              i=0
              while [ ! -e "$HEELER_CLAUDE_ANSWERS_DIR/release" ] && [ "$i" -lt 600 ]; do
                sleep 0.05
                i=$((i + 1))
              done
            fi
            exec /bin/cat "$@"
            """.utf8
        ).write(to: catShim)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: catShim.path)

        let hook = try Self.shell([hookPath.path], folder: folder, path: "\(shimDir.path):/usr/bin:/bin")
        defer {
            FileManager.default.createFile(atPath: release.path, contents: nil)
            if hook.process.isRunning {
                hook.process.terminate()
            }
        }
        try hook.input.write(
            contentsOf: Data(
                #"{"hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"touch 'a b'"}}"#.utf8))
        try hook.input.close()

        let list = ClaudeAnswer.listScript(processIDs: [Int(ProcessInfo.processInfo.processIdentifier)])
        var waiting: [ClaudeAnswer.Waiting] = []
        for _ in 0..<100 where waiting.isEmpty {
            try await Task.sleep(for: .milliseconds(50))
            waiting = ClaudeAnswer.waiting(stdout: try Self.run(list, folder: folder))
        }
        let found = try #require(ClaudeAnswer.decision(.allow, for: Self.command, among: waiting))
        let delivery = ClaudeAnswer.deliveryScript(name: found.name, payload: found.payload)

        let outcome = ClaudeAnswer.outcome(stdout: try Self.run(delivery, folder: folder))
        FileManager.default.createFile(atPath: release.path, contents: nil)
        #expect(outcome == .unknown)
        hook.process.waitUntilExit()
        #expect(hook.output.readDataToEndOfFile() == found.payload)
    }

    @Test func aHostWithoutTheHookSaysItIsOff() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("claude-answers-\(UUID())")
        let output = try Self.run(ClaudeAnswer.listScript(processIDs: [1]), folder: folder)
        #expect(ClaudeAnswer.isOff(stdout: output))
    }

    private static func shell(
        _ arguments: [String], folder: URL, path: String = "/usr/bin:/bin"
    ) throws -> (process: Process, input: FileHandle, output: FileHandle) {
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = arguments
        process.environment = ["PATH": path, "HEELER_CLAUDE_ANSWERS_DIR": folder.path]
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        return (process, input.fileHandleForWriting, output.fileHandleForReading)
    }

    private static func run(_ script: Data, folder: URL) throws -> String {
        let shell = try shell([], folder: folder)
        try shell.input.write(contentsOf: script)
        try shell.input.close()
        let output = shell.output.readDataToEndOfFile()
        shell.process.waitUntilExit()
        return String(decoding: output, as: UTF8.self)
    }

    @Test func theAnswerHooksAreAddedAndRemovedAlone() throws {
        let script = ClaudeAnswerHooks.scriptPath(home: "/home/u")
        let original = Data("{\n  \"model\": \"opus\"\n}\n".utf8)
        guard case .change(let added) = ClaudeAnswerHooks.adding(script: script)(original) else {
            Issue.record("Expected an addition")
            return
        }
        #expect(ClaudeAnswerHooks.presence(in: added, script: script) == .on)
        #expect(String(decoding: added, as: UTF8.self).contains("\"timeout\": 86400"))
        #expect(ClaudeCodeHooks.presence(in: added, script: "/data/heeler/claude-code/hook.sh") == .off)
        guard case .change(let removed) = ClaudeAnswerHooks.removing(added) else {
            Issue.record("Expected a removal")
            return
        }
        #expect(removed == original)
    }
}
