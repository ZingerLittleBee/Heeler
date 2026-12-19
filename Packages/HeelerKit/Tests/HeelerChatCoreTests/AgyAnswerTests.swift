import Foundation
import Testing

@testable import HeelerChatCore
import HeelerChatCoreTestSupport

struct AgyAnswerTests {
    @Test func picksAndTypedAnswersAreSentAndSkipsAreLeftToTheKeys() {
        let request = AgyAnswer.request(questions: ["Colors?", "Size?"], answers: [.options([1, 0]), .option(1)])
        #expect(request == .questions([.init(text: "Colors?", selected: [0, 1]), .init(text: "Size?", selected: [1])]))
        #expect(
            AgyAnswer.request(questions: ["Size?"], answers: [.text(" Medium ")])
                == .questions([.init(text: "Size?", selected: [], typed: "Medium")]))
        #expect(
            AgyAnswer.request(questions: ["Colors?"], answers: [.options([0], text: "Teal")])
                == .questions([.init(text: "Colors?", selected: [0], typed: "Teal")]))
        #expect(AgyAnswer.request(questions: ["Size?"], answers: [.skipped]) == nil)
    }

    @Test func choosingOnCommandDialogMatchesApproveDeclineAndSkipsPersistentOrCut() throws {
        let screen = try ScreenFixture.screen("agy-30-perm-run-command-default-120x40")
        let dialog = try #require(AgyDialogParser.parse(screen).dialog)
        #expect(AgyAnswer.request(.choose(ordinal: 1), on: dialog) == .command("sleep 40; echo probe-done", allow: true))
        #expect(AgyAnswer.request(.choose(ordinal: 2), on: dialog) == nil)
        #expect(AgyAnswer.request(.choose(ordinal: 4), on: dialog) == .command("sleep 40; echo probe-done", allow: false))

        var cutSubject = dialog.subject
        cutSubject.isRequestCut = true
        let cutDialog = BlockedDialog(
            kind: dialog.kind, title: dialog.title, sourceSuffix: dialog.sourceSuffix,
            positionLabel: dialog.positionLabel, body: dialog.body, progress: dialog.progress,
            options: dialog.options, rows: dialog.rows, fingerprint: dialog.fingerprint,
            focus: dialog.focus, subject: cutSubject)
        #expect(AgyAnswer.request(.choose(ordinal: 1), on: cutDialog) == nil)
    }

    @Test func onlyAConfirmedSendCountsAsDelivered() {
        #expect(AgyAnswer.outcome(stdout: "HEELER_AGY_DELIVERED\n") == .delivered)
        #expect(AgyAnswer.outcome(stdout: "HEELER_AGY_SENDING\nHEELER_AGY_DELIVERED\n") == .delivered)
        #expect(AgyAnswer.outcome(stdout: "HEELER_AGY_ABSENT\n") == .absent)
        #expect(AgyAnswer.outcome(stdout: "HEELER_AGY_SENDING\nHEELER_AGY_ABSENT\n") == .absent)
        #expect(AgyAnswer.outcome(stdout: "HEELER_AGY_UNKNOWN\n") == .unknown)
        #expect(AgyAnswer.outcome(stdout: "HEELER_AGY_SENDING\n") == .unknown)
        #expect(AgyAnswer.outcome(stdout: "") == .absent)
    }

    #if os(macOS)
    @Test func brokenPythonStubReturnsAbsentInsteadOfUnknown() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("heeler-agy-stub-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let stub = dir.appendingPathComponent("python3")
        try "#!/bin/sh\necho 'xcode-select: note: No developer tools were found' >&2\nexit 1\n".write(
            to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)

        let script = AgyAnswer.deliveryScript(processIDs: [1], request: .command("echo hi", allow: true))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-s"]
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "\(dir.path):\(env["PATH"] ?? "/usr/bin:/bin")"
        process.environment = env
        let input = Pipe()
        let output = Pipe()
        let error = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = error
        try process.run()
        input.fileHandleForWriting.write(script)
        input.fileHandleForWriting.closeFile()
        process.waitUntilExit()
        let stdout = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(stdout.isEmpty)
        #expect(AgyAnswer.outcome(stdout: stdout) == .absent)
    }
    #endif
}
