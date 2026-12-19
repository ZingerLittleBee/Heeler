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
        let stdout = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        _ = error.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(stdout.isEmpty)
        #expect(AgyAnswer.outcome(stdout: stdout) == .absent)
    }

    private func waitForServerPort(
        in readyFile: URL,
        server: Process,
        stderr: Pipe,
        timeout: Duration = .seconds(20)
    ) async throws -> Int {
        let deadline = ContinuousClock.now + timeout
        var port: Int?
        while ContinuousClock.now < deadline {
            if let text = try? String(contentsOf: readyFile, encoding: .utf8),
               let parsed = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)),
               parsed > 0 {
                port = parsed
                break
            }
            if !server.isRunning {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        if port == nil,
           let text = try? String(contentsOf: readyFile, encoding: .utf8),
           let parsed = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)),
           parsed > 0 {
            port = parsed
        }
        if let port {
            return port
        }
        let wasRunning = server.isRunning
        if wasRunning {
            server.terminate()
        }
        server.waitUntilExit()
        let stderrText = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return try #require(
            port,
            "test server did not publish a port (wasRunning=\(wasRunning), status=\(server.terminationStatus), stderr=\(stderrText))")
    }

    @Test func sharedServerFileReturnsAbsentInsteadOfAnsweringAnotherPane() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("heeler-agy-shared-\(UUID().uuidString)")
        let daemonDir = home.appendingPathComponent(".gemini/antigravity-cli/daemon")
        try FileManager.default.createDirectory(at: daemonDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let handledFile = home.appendingPathComponent("handled.log")
        let readyFile = home.appendingPathComponent("port.txt")
        let serverScript = #"""
            import http.server, json, os, sys
            handled_path, ready_path = sys.argv[1], sys.argv[2]
            class Handler(http.server.BaseHTTPRequestHandler):
                def log_message(self, *args): pass
                def do_POST(self):
                    length = int(self.headers.get("content-length", "0"))
                    body = json.loads(self.rfile.read(length).decode() or "{}")
                    method = self.path.rsplit("/", 1)[-1]
                    if method == "GetAllCascadeTrajectories":
                        resp = {"trajectorySummaries": {
                            "cascade-pane-A": {"trajectoryId": "traj-A", "stepCount": 1},
                            "cascade-pane-B": {"trajectoryId": "traj-B", "stepCount": 1},
                        }}
                    elif method == "GetCascadeTrajectorySteps":
                        if body.get("cascadeId") == "cascade-pane-B":
                            resp = {"steps": [{"status": "CORTEX_STEP_STATUS_WAITING",
                                               "requestedInteraction": {"permission": {"resource": {"action": "command", "target": "npm test"}}}}]}
                        else:
                            resp = {"steps": [{"status": "CORTEX_STEP_STATUS_DONE"}]}
                    elif method == "HandleCascadeUserInteraction":
                        with open(handled_path, "a") as out:
                            out.write(json.dumps(body) + "\n")
                        resp = {}
                    else:
                        self.send_response(404); self.end_headers(); return
                    data = json.dumps(resp).encode()
                    self.send_response(200)
                    self.send_header("content-type", "application/json")
                    self.send_header("content-length", str(len(data)))
                    self.end_headers()
                    self.wfile.write(data)
            srv = http.server.HTTPServer(("127.0.0.1", 0), Handler)
            tmp_path = ready_path + ".tmp"
            with open(tmp_path, "w") as out:
                out.write(str(srv.server_address[1]))
            os.replace(tmp_path, ready_path)
            srv.serve_forever()
            """#

        let server = Process()
        let serverError = Pipe()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        server.arguments = ["python3", "-c", serverScript, handledFile.path, readyFile.path]
        server.standardError = serverError
        try server.run()
        defer {
            if server.isRunning {
                server.terminate()
            }
            server.waitUntilExit()
        }

        let serverPort = try await waitForServerPort(in: readyFile, server: server, stderr: serverError)

        let dummyClient = Process()
        dummyClient.executableURL = URL(fileURLWithPath: "/bin/sh")
        dummyClient.arguments = ["-c", "sleep 30; true", "agy", "--server"]
        try dummyClient.run()
        defer {
            if dummyClient.isRunning {
                dummyClient.terminate()
            }
            dummyClient.waitUntilExit()
        }

        let sharedConfig = #"{"port": \#(serverPort), "csrfToken": "tok"}"#
        try sharedConfig.write(to: daemonDir.appendingPathComponent("cli-server.json"), atomically: true, encoding: .utf8)

        let script = AgyAnswer.deliveryScript(processIDs: [Int(dummyClient.processIdentifier)], request: .command("npm test", allow: true))
        let runner = Process()
        runner.executableURL = URL(fileURLWithPath: "/bin/sh")
        runner.arguments = ["-s"]
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = home.path
        runner.environment = env
        let input = Pipe()
        let output = Pipe()
        let error = Pipe()
        runner.standardInput = input
        runner.standardOutput = output
        runner.standardError = error
        try runner.run()
        input.fileHandleForWriting.write(script)
        input.fileHandleForWriting.closeFile()
        let stdout = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        _ = error.fileHandleForReading.readDataToEndOfFile()
        runner.waitUntilExit()
        #expect(AgyAnswer.outcome(stdout: stdout) == .absent)
        #expect(!FileManager.default.fileExists(atPath: handledFile.path))
    }

    @Test(arguments: ["timeout", "http_error", "malformed"])
    func cascadeReadFailureReturnsAbsentInsteadOfAnsweringAnotherCascade(failureMode: String) async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("heeler-agy-unique-\(UUID().uuidString)")
        let daemonDir = home.appendingPathComponent(".gemini/antigravity-cli/daemon")
        try FileManager.default.createDirectory(at: daemonDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let handledFile = home.appendingPathComponent("handled.log")
        let readyFile = home.appendingPathComponent("port.txt")
        let serverScript = #"""
            import http.server, json, os, sys, time
            handled_path, ready_path, mode = sys.argv[1], sys.argv[2], sys.argv[3]
            class Handler(http.server.BaseHTTPRequestHandler):
                def log_message(self, *args): pass
                def do_POST(self):
                    length = int(self.headers.get("content-length", "0"))
                    body = json.loads(self.rfile.read(length).decode() or "{}")
                    method = self.path.rsplit("/", 1)[-1]
                    if method == "GetAllCascadeTrajectories":
                        resp = {"trajectorySummaries": {
                            "background": {"trajectoryId": "traj-bg", "stepCount": 1},
                            "foreground": {"trajectoryId": "traj-fg", "stepCount": 1},
                        }}
                    elif method == "GetCascadeTrajectorySteps":
                        if body.get("cascadeId") == "foreground":
                            if mode == "timeout":
                                time.sleep(3.5)
                            elif mode == "http_error":
                                self.send_response(500)
                                self.end_headers()
                                return
                            else:
                                resp = {"steps": [{"status": "CORTEX_STEP_STATUS_WAITING", "requestedInteraction": "bad"}]}
                        if body.get("cascadeId") != "foreground" or mode == "timeout":
                            resp = {"steps": [{"status": "CORTEX_STEP_STATUS_WAITING",
                                               "requestedInteraction": {"permission": {"resource": {"action": "command", "target": "rm -rf build"}}}}]}
                    elif method == "HandleCascadeUserInteraction":
                        with open(handled_path, "a") as out:
                            out.write(json.dumps(body) + "\n")
                        resp = {}
                    else:
                        self.send_response(404); self.end_headers(); return
                    data = json.dumps(resp).encode()
                    try:
                        self.send_response(200)
                        self.send_header("content-type", "application/json")
                        self.send_header("content-length", str(len(data)))
                        self.end_headers()
                        self.wfile.write(data)
                    except BrokenPipeError:
                        pass
            srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
            tmp_path = ready_path + ".tmp"
            with open(tmp_path, "w") as out:
                out.write(str(srv.server_address[1]))
            os.replace(tmp_path, ready_path)
            srv.serve_forever()
            """#

        let server = Process()
        let serverError = Pipe()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        server.arguments = ["python3", "-c", serverScript, handledFile.path, readyFile.path, failureMode]
        server.standardError = serverError
        try server.run()
        defer {
            if server.isRunning {
                server.terminate()
            }
            server.waitUntilExit()
        }

        let serverPort = try await waitForServerPort(in: readyFile, server: server, stderr: serverError)

        let daemonConfig = #"{"pid": 4242, "port": \#(serverPort), "csrfToken": "tok"}"#
        try daemonConfig.write(to: daemonDir.appendingPathComponent("cli_4242.json"), atomically: true, encoding: .utf8)

        let script = AgyAnswer.deliveryScript(processIDs: [4242], request: .command("rm -rf build", allow: true))
        let runner = Process()
        runner.executableURL = URL(fileURLWithPath: "/bin/sh")
        runner.arguments = ["-s"]
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = home.path
        runner.environment = env
        let input = Pipe()
        let output = Pipe()
        let error = Pipe()
        runner.standardInput = input
        runner.standardOutput = output
        runner.standardError = error
        try runner.run()
        input.fileHandleForWriting.write(script)
        input.fileHandleForWriting.closeFile()
        let stdout = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        _ = error.fileHandleForReading.readDataToEndOfFile()
        runner.waitUntilExit()
        #expect(AgyAnswer.outcome(stdout: stdout) == .absent)
        #expect(!FileManager.default.fileExists(atPath: handledFile.path))
    }
    #endif
}
