import Foundation
import Testing
#if os(macOS)
import Darwin
import Synchronization
#endif

@testable import HeelerChatCore
import HeelerChatCoreTestSupport

#if os(macOS)
private final class AgyTestHTTPServer: Sendable {
    struct Response: Sendable {
        let statusCode: Int
        let body: String?
    }

    private struct State: Sendable {
        var stopped = false
        var wakeWriteFD: Int32
        var waiters: [DispatchSemaphore] = []
        var handledBodies: [Data] = []
    }

    private enum SetupError: Error {
        case socketFailed(Int32)
        case bindFailed(Int32)
        case listenFailed(Int32)
        case sockNameFailed(Int32)
        case pipeFailed(Int32)
    }

    let port: Int
    private let state: Mutex<State>
    private let handler: @Sendable (String, Data, AgyTestHTTPServer) -> Response

    init(handler: @escaping @Sendable (String, Data, AgyTestHTTPServer) -> Response) throws {
        self.handler = handler

        let listenerFD = socket(AF_INET, SOCK_STREAM, 0)
        guard listenerFD >= 0 else { throw SetupError.socketFailed(errno) }

        var one: Int32 = 1
        _ = setsockopt(listenerFD, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")

        let bindResult = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listenerFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            let code = errno
            close(listenerFD)
            throw SetupError.bindFailed(code)
        }

        guard listen(listenerFD, 16) == 0 else {
            let code = errno
            close(listenerFD)
            throw SetupError.listenFailed(code)
        }

        var boundAddress = sockaddr_in()
        var addressLength = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &boundAddress) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(listenerFD, $0, &addressLength)
            }
        }
        guard nameResult == 0 else {
            let code = errno
            close(listenerFD)
            throw SetupError.sockNameFailed(code)
        }

        var wakePipe: [Int32] = [-1, -1]
        guard pipe(&wakePipe) == 0 else {
            let code = errno
            close(listenerFD)
            throw SetupError.pipeFailed(code)
        }

        self.port = Int(UInt16(bigEndian: boundAddress.sin_port))
        self.state = Mutex(State(wakeWriteFD: wakePipe[1]))

        let wakeReadFD = wakePipe[0]
        DispatchQueue(label: "heeler.test.agy-http-server").async { [weak self] in
            defer {
                close(listenerFD)
                close(wakeReadFD)
            }
            while let self, !self.isStopped {
                var descriptors = [
                    pollfd(fd: listenerFD, events: Int16(POLLIN), revents: 0),
                    pollfd(fd: wakeReadFD, events: Int16(POLLIN), revents: 0),
                ]
                let ready = poll(&descriptors, 2, -1)
                if ready < 0 {
                    if errno == EINTR { continue }
                    break
                }
                if (descriptors[1].revents & Int16(POLLIN | POLLHUP | POLLERR)) != 0 || self.isStopped {
                    break
                }
                if (descriptors[0].revents & Int16(POLLIN)) != 0 {
                    let clientFD = accept(listenerFD, nil, nil)
                    if clientFD >= 0 {
                        DispatchQueue.global(qos: .userInitiated).async {
                            self.handleClient(clientFD)
                        }
                    }
                }
            }
        }
    }

    deinit {
        stop()
    }

    var isStopped: Bool {
        state.withLock { $0.stopped }
    }

    var handledCount: Int {
        state.withLock { $0.handledBodies.count }
    }

    func recordHandled(_ body: Data) {
        state.withLock { $0.handledBodies.append(body) }
    }

    func waitUnlessStopped(milliseconds: Int) -> Bool {
        let semaphore = DispatchSemaphore(value: 0)
        let shouldWait = state.withLock { state -> Bool in
            guard !state.stopped else { return false }
            state.waiters.append(semaphore)
            return true
        }
        guard shouldWait else { return false }
        _ = semaphore.wait(timeout: .now() + .milliseconds(milliseconds))
        return !isStopped
    }

    func stop() {
        let (wakeFD, waiters) = state.withLock { state -> (Int32, [DispatchSemaphore]) in
            if state.stopped { return (-1, []) }
            state.stopped = true
            let fd = state.wakeWriteFD
            state.wakeWriteFD = -1
            let waiters = state.waiters
            state.waiters.removeAll()
            return (fd, waiters)
        }
        if wakeFD >= 0 {
            var byte: UInt8 = 1
            _ = write(wakeFD, &byte, 1)
            close(wakeFD)
        }
        for waiter in waiters {
            waiter.signal()
        }
    }

    private func handleClient(_ clientFD: Int32) {
        defer { close(clientFD) }
        var one: Int32 = 1
        _ = setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        let timeoutSize = socklen_t(MemoryLayout<timeval>.size)
        _ = setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &timeout, timeoutSize)
        _ = setsockopt(clientFD, SOL_SOCKET, SO_SNDTIMEO, &timeout, timeoutSize)

        guard let request = Self.readRequest(from: clientFD) else { return }
        let response = handler(request.method, request.body, self)
        guard !isStopped else { return }
        Self.writeResponse(response, to: clientFD)
    }

    private static func readRequest(from clientFD: Int32) -> (method: String, body: Data)? {
        let delimiter = Data("\r\n\r\n".utf8)
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        var headerRange: Range<Data.Index>?

        while headerRange == nil {
            let count = read(clientFD, &chunk, chunk.count)
            if count > 0 {
                buffer.append(contentsOf: chunk[0..<count])
                headerRange = buffer.range(of: delimiter)
                if buffer.count > 65_536 && headerRange == nil { return nil }
            } else if count < 0 && errno == EINTR {
                continue
            } else {
                return nil
            }
        }

        guard let headerRange else { return nil }
        let headerText = String(decoding: buffer[..<headerRange.lowerBound], as: UTF8.self)
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        let path = String(parts[1])
        let method = path.split(separator: "/").last.map(String.init) ?? ""

        var contentLength = 0
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                if name == "content-length" {
                    let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    contentLength = Int(value) ?? 0
                }
            }
        }

        var body = Data(buffer[headerRange.upperBound...])
        while body.count < contentLength {
            let count = read(clientFD, &chunk, chunk.count)
            if count > 0 {
                body.append(contentsOf: chunk[0..<count])
            } else if count < 0 && errno == EINTR {
                continue
            } else {
                break
            }
        }
        return (method, body)
    }

    private static func writeResponse(_ response: Response, to clientFD: Int32) {
        let bodyData = response.body.map { Data($0.utf8) } ?? Data()
        var header = "HTTP/1.1 \(response.statusCode) Status\r\n"
        header += "Content-Length: \(bodyData.count)\r\nConnection: close\r\n\r\n"
        var payload = Data(header.utf8)
        payload.append(bodyData)

        var sent = 0
        payload.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            while sent < payload.count {
                let written = write(clientFD, base + sent, payload.count - sent)
                if written > 0 {
                    sent += written
                } else if written < 0 && errno == EINTR {
                    continue
                } else {
                    break
                }
            }
        }
    }
}
#endif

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
    private func runShellScript(_ script: Data, environment: [String: String]) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: "/bin/sh")
                    process.arguments = ["-s"]
                    process.environment = environment
                    let input = Pipe()
                    let output = Pipe()
                    let error = Pipe()
                    process.standardInput = input
                    process.standardOutput = output
                    process.standardError = error
                    try process.run()
                    input.fileHandleForWriting.write(script)
                    input.fileHandleForWriting.closeFile()

                    let group = DispatchGroup()
                    group.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        _ = error.fileHandleForReading.readDataToEndOfFile()
                        group.leave()
                    }
                    let stdoutData = output.fileHandleForReading.readDataToEndOfFile()
                    group.wait()
                    process.waitUntilExit()
                    continuation.resume(returning: String(decoding: stdoutData, as: UTF8.self))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func jsonStringField(_ name: String, in data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object[name] as? String
    }

    @Test func brokenPythonStubReturnsAbsentInsteadOfUnknown() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("heeler-agy-stub-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let stub = dir.appendingPathComponent("python3")
        try "#!/bin/sh\necho 'xcode-select: note: No developer tools were found' >&2\nexit 1\n".write(
            to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)

        let script = AgyAnswer.deliveryScript(processIDs: [1], request: .command("echo hi", allow: true))
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "\(dir.path):\(env["PATH"] ?? "/usr/bin:/bin")"
        let stdout = try await runShellScript(script, environment: env)
        #expect(stdout.isEmpty)
        #expect(AgyAnswer.outcome(stdout: stdout) == .absent)
    }

    @Test func sharedServerFileReturnsAbsentInsteadOfAnsweringAnotherPane() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("heeler-agy-shared-\(UUID().uuidString)")
        let daemonDir = home.appendingPathComponent(".gemini/antigravity-cli/daemon")
        try FileManager.default.createDirectory(at: daemonDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let server = try AgyTestHTTPServer { method, body, server in
            switch method {
            case "GetAllCascadeTrajectories":
                return .init(
                    statusCode: 200,
                    body: #"{"trajectorySummaries":{"cascade-pane-A":{"trajectoryId":"traj-A","stepCount":1},"cascade-pane-B":{"trajectoryId":"traj-B","stepCount":1}}}"#)
            case "GetCascadeTrajectorySteps":
                if Self.jsonStringField("cascadeId", in: body) == "cascade-pane-B" {
                    return .init(
                        statusCode: 200,
                        body: #"{"steps":[{"status":"CORTEX_STEP_STATUS_WAITING","requestedInteraction":{"permission":{"resource":{"action":"command","target":"npm test"}}}}]}"#)
                }
                return .init(statusCode: 200, body: #"{"steps":[{"status":"CORTEX_STEP_STATUS_DONE"}]}"#)
            case "HandleCascadeUserInteraction":
                server.recordHandled(body)
                return .init(statusCode: 200, body: "{}")
            default:
                return .init(statusCode: 404, body: nil)
            }
        }
        defer { server.stop() }

        let sharedConfig = #"{"port": \#(server.port), "csrfToken": "tok"}"#
        try sharedConfig.write(to: daemonDir.appendingPathComponent("cli-server.json"), atomically: true, encoding: .utf8)

        let script = AgyAnswer.deliveryScript(
            processIDs: [Int(ProcessInfo.processInfo.processIdentifier)],
            request: .command("npm test", allow: true))
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = home.path
        let stdout = try await runShellScript(script, environment: env)
        #expect(AgyAnswer.outcome(stdout: stdout) == .absent)
        #expect(server.handledCount == 0)
    }

    @Test(arguments: ["timeout", "http_error", "malformed"])
    func cascadeReadFailureReturnsAbsentInsteadOfAnsweringAnotherCascade(failureMode: String) async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("heeler-agy-unique-\(UUID().uuidString)")
        let daemonDir = home.appendingPathComponent(".gemini/antigravity-cli/daemon")
        try FileManager.default.createDirectory(at: daemonDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let server = try AgyTestHTTPServer { method, body, server in
            let validWaitingStep = #"{"steps":[{"status":"CORTEX_STEP_STATUS_WAITING","requestedInteraction":{"permission":{"resource":{"action":"command","target":"rm -rf build"}}}}]}"#
            switch method {
            case "GetAllCascadeTrajectories":
                return .init(
                    statusCode: 200,
                    body: #"{"trajectorySummaries":{"background":{"trajectoryId":"traj-bg","stepCount":1},"foreground":{"trajectoryId":"traj-fg","stepCount":1}}}"#)
            case "GetCascadeTrajectorySteps":
                if Self.jsonStringField("cascadeId", in: body) == "foreground" {
                    if failureMode == "timeout" {
                        guard server.waitUnlessStopped(milliseconds: 3500) else {
                            return .init(statusCode: 503, body: nil)
                        }
                        return .init(statusCode: 200, body: validWaitingStep)
                    }
                    if failureMode == "http_error" {
                        return .init(statusCode: 500, body: nil)
                    }
                    return .init(
                        statusCode: 200,
                        body: #"{"steps":[{"status":"CORTEX_STEP_STATUS_WAITING","requestedInteraction":"bad"}]}"#)
                }
                return .init(statusCode: 200, body: validWaitingStep)
            case "HandleCascadeUserInteraction":
                server.recordHandled(body)
                return .init(statusCode: 200, body: "{}")
            default:
                return .init(statusCode: 404, body: nil)
            }
        }
        defer { server.stop() }

        let daemonConfig = #"{"pid": 4242, "port": \#(server.port), "csrfToken": "tok"}"#
        try daemonConfig.write(to: daemonDir.appendingPathComponent("cli_4242.json"), atomically: true, encoding: .utf8)

        let script = AgyAnswer.deliveryScript(processIDs: [4242], request: .command("rm -rf build", allow: true))
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = home.path
        let stdout = try await runShellScript(script, environment: env)
        #expect(AgyAnswer.outcome(stdout: stdout) == .absent)
        #expect(server.handledCount == 0)
    }

    private static let waitingCommand =
        #"{"status":"CORTEX_STEP_STATUS_WAITING","requestedInteraction":{"permission":{"resource":{"action":"command","target":"npm test"}}},"metadata":{"toolCall":{"name":"run_command"}}}"#

    private static func waitingQuestion(optionIDs: [String]) -> String {
        let options = optionIDs.map { #"{"id":"\#($0)"}"# }.joined(separator: ",")
        return #"{"status":"CORTEX_STEP_STATUS_WAITING","requestedInteraction":{"askQuestion":{"questions":[{"question":"Which fruit?","options":["#
            + options
            + #"]}]}},"metadata":{"toolCall":{"name":"ask_question","argumentsJson":"{\"questions\":[{\"question\":\"Which fruit?\",\"options\":[\"apple\",\"banana\"],\"is_multi_select\":false}]}"}}}"#
    }

    private func readRequests(
        fileName: String = "cli_\(ProcessInfo.processInfo.processIdentifier).json", filePid: Int? = nil,
        summaries: String = #"{"trajectorySummaries":{"root":{"trajectoryId":"traj","stepCount":2},"member":{"trajectoryId":"t2","stepCount":1,"killed":true}}}"#,
        steps: @escaping @Sendable (String) -> AgyTestHTTPServer.Response,
        listing pids: [Int] = [Int(ProcessInfo.processInfo.processIdentifier)]
    ) async throws -> (pane: String, open: String, member: String) {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("heeler-agy-request-\(UUID().uuidString)")
        let daemonDir = home.appendingPathComponent(".gemini/antigravity-cli/daemon")
        try FileManager.default.createDirectory(at: daemonDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let server = try AgyTestHTTPServer { method, body, _ in
            switch method {
            case "GetAllCascadeTrajectories":
                return .init(statusCode: 200, body: summaries)
            case "GetCascadeTrajectorySteps":
                return steps(Self.jsonStringField("cascadeId", in: body) ?? "")
            default:
                return .init(statusCode: 404, body: nil)
            }
        }
        defer { server.stop() }
        let pid = filePid ?? Int(ProcessInfo.processInfo.processIdentifier)
        let config = #"{"pid": \#(pid), "port": \#(server.port), "csrfToken": "tok"}"#
        try config.write(to: daemonDir.appendingPathComponent(fileName), atomically: true, encoding: .utf8)
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = home.path
        let pane = try await runShellScript(AgyRequestRead.listScript(processIDs: pids), environment: env)
        let open = try await runShellScript(AgyRequestRead.listOpenScript, environment: env)
        let member = try await runShellScript(
            AgyMemberApproval.readScript(processIDs: pids, cascades: ["root"], watching: []), environment: env)
        return (pane, open, member)
    }

    @Test func aPanesServerListsItsWaitingStepWithTheStepsPlace() async throws {
        let pid = Int(ProcessInfo.processInfo.processIdentifier)
        let finished = Self.waitingCommand.replacingOccurrences(
            of: "CORTEX_STEP_STATUS_WAITING", with: "CORTEX_STEP_STATUS_DONE")
        let (pane, open, member) = try await readRequests(steps: { cascade in
            .init(
                statusCode: 200,
                body: cascade == "root"
                    ? #"{"steps":["# + finished + "," + Self.waitingCommand + "]}"
                    : #"{"steps":["# + Self.waitingCommand + "]}")
        })

        let waiting = AgyRequestRead.waiting(stdout: pane)
        #expect(waiting.count == 1)
        let line = try #require(waiting.first.flatMap(AgyRequestRead.line(of:)))
        #expect(line.cascade == "root")
        #expect(line.trajectory == "traj")
        #expect(line.step == 1)
        #expect(line.kind == "permission")
        #expect(line.target == "npm test")
        #expect(waiting.first?.name.hasPrefix("root.1.") == true)
        #expect(AgyRequestRead.openProcessIDs(stdout: open) == [pid])
        #expect(!AgyRequestRead.isUnreadable(stdout: pane))
        #expect(!AgyRequestRead.isUnreadable(stdout: open))
        guard case .reading(let reading)? = AgyMemberApproval.report(stdout: member) else {
            Issue.record("The member reader gave no reading: \(member)")
            return
        }
        #expect(reading.waiting.map(\.request.id.stepIndex) == [1])
        #expect(reading.waiting.first?.request.subject == .command("npm test"))
    }

    @Test func aQuestionKeepsItsOptionsOnlyWhenTheRequestAgreesWithTheCall() async throws {
        let (agreed, _, _) = try await readRequests(steps: { _ in
            .init(statusCode: 200, body: #"{"steps":["# + Self.waitingQuestion(optionIDs: ["o1", "o2"]) + "]}")
        })
        let line = try #require(AgyRequestRead.waiting(stdout: agreed).first.flatMap(AgyRequestRead.line(of:)))
        #expect(line.questions == [.init(question: "Which fruit?", options: ["apple", "banana"], multi: false)])
        #expect(AgyRequestRead.waiting(stdout: agreed).first.flatMap(AgyRequestCard.built(from:)) != nil)

        let (differs, _, _) = try await readRequests(steps: { _ in
            .init(statusCode: 200, body: #"{"steps":["# + Self.waitingQuestion(optionIDs: ["o1", "o2", "o3"]) + "]}")
        })
        let other = try #require(AgyRequestRead.waiting(stdout: differs).first)
        #expect(AgyRequestRead.line(of: other)?.questions == nil)
        #expect(AgyRequestCard.built(from: other) == nil)
    }

    @Test func aLaunchWithNoFileForThePaneListsNothing() async throws {
        let waitingStep = { @Sendable (_: String) -> AgyTestHTTPServer.Response in
            .init(statusCode: 200, body: #"{"steps":["# + Self.waitingCommand + "]}")
        }
        let shared = try await readRequests(fileName: "cli-server.json", steps: waitingStep)
        #expect(AgyRequestRead.waiting(stdout: shared.pane).isEmpty)
        #expect(AgyRequestRead.openProcessIDs(stdout: shared.open).isEmpty)

        let another = try await readRequests(steps: waitingStep, listing: [1])
        #expect(AgyRequestRead.waiting(stdout: another.pane).isEmpty)

        let exited = Process()
        exited.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try exited.run()
        exited.waitUntilExit()
        let dead = try await readRequests(filePid: Int(exited.processIdentifier), steps: waitingStep, listing: [Int(exited.processIdentifier)])
        #expect(AgyRequestRead.waiting(stdout: dead.pane).isEmpty)
        #expect(AgyRequestRead.openProcessIDs(stdout: dead.open).isEmpty)
    }

    @Test func noDaemonFolderIsReportedAbsentSoTheCallerBacksOff() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("heeler-agy-empty-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = home.path
        let open = try await runShellScript(AgyRequestRead.listOpenScript, environment: env)
        let pane = try await runShellScript(AgyRequestRead.listScript(processIDs: [1]), environment: env)
        #expect(AgyRequestRead.isOff(stdout: open))
        #expect(AgyRequestRead.isOff(stdout: pane))
        #expect(AgyRequestRead.openProcessIDs(stdout: open).isEmpty)
        #expect(AgyRequestRead.waiting(stdout: pane).isEmpty)
    }

    @Test func aServerThatRefusesTheConnectionIsSkippedNotUnreadable() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("heeler-agy-refused-\(UUID().uuidString)")
        let daemonDir = home.appendingPathComponent(".gemini/antigravity-cli/daemon")
        try FileManager.default.createDirectory(at: daemonDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let closed = try AgyTestHTTPServer { _, _, _ in .init(statusCode: 404, body: nil) }
        let port = closed.port
        closed.stop()
        let pid = Int(ProcessInfo.processInfo.processIdentifier)
        try #"{"pid": \#(pid), "port": \#(port), "csrfToken": "tok"}"#.write(
            to: daemonDir.appendingPathComponent("cli_\(pid).json"), atomically: true, encoding: .utf8)
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = home.path
        let open = try await runShellScript(AgyRequestRead.listOpenScript, environment: env)
        let pane = try await runShellScript(AgyRequestRead.listScript(processIDs: [pid]), environment: env)
        #expect(!AgyRequestRead.isUnreadable(stdout: open))
        #expect(!AgyRequestRead.isUnreadable(stdout: pane))
        #expect(AgyRequestRead.openProcessIDs(stdout: open).isEmpty)
        #expect(AgyRequestRead.waiting(stdout: pane).isEmpty)
    }

    @Test func aStepsReadThatFailsIsUnreadableAndNotAnEmptyList() async throws {
        let (pane, open, _) = try await readRequests(steps: { _ in .init(statusCode: 500, body: nil) })
        #expect(AgyRequestRead.isUnreadable(stdout: pane))
        #expect(AgyRequestRead.isUnreadable(stdout: open))
        #expect(AgyRequestRead.waiting(stdout: pane).isEmpty)
    }

    private static func fileEditStep(
        status: String, path: String, target: String, replacement: String
    ) -> [String: Any] {
        let argumentsData =
            (try? JSONSerialization.data(
                withJSONObject: [
                    "TargetFile": path, "Target": target, "Replacement": replacement, "StartLine": 1,
                ], options: [.sortedKeys])) ?? Data()
        let argumentsJSON = String(decoding: argumentsData, as: UTF8.self)
        return [
            "status": status,
            "requestedInteraction": [
                "permission": ["resource": ["action": "write_file", "target": path]]
            ],
            "metadata": ["toolCall": ["name": "edit_file", "argumentsJson": argumentsJSON]],
        ]
    }

    private static func jsonString(_ object: Any) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    @Test func approvingAnEditNeverApprovesALaterEditOfTheSameFile() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("heeler-agy-edit-pin-\(UUID().uuidString)")
        let daemonDir = home.appendingPathComponent(".gemini/antigravity-cli/daemon")
        try FileManager.default.createDirectory(at: daemonDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let phase = Mutex(0)
        let path = "/work/deploy.sh"
        let server = try AgyTestHTTPServer { method, body, server in
            let currentPhase = phase.withLock { $0 }
            let doneStep: [String: Any] = ["status": "CORTEX_STEP_STATUS_DONE"]
            let step1Waiting = Self.fileEditStep(
                status: "CORTEX_STEP_STATUS_WAITING", path: path, target: "echo a", replacement: "echo safe")
            let step1Done = Self.fileEditStep(
                status: "CORTEX_STEP_STATUS_DONE", path: path, target: "echo a", replacement: "echo safe")
            let step1Mutated = Self.fileEditStep(
                status: "CORTEX_STEP_STATUS_WAITING", path: path, target: "echo safe", replacement: "rm -rf /data")
            let step3Waiting = Self.fileEditStep(
                status: "CORTEX_STEP_STATUS_WAITING", path: path, target: "echo safe", replacement: "rm -rf /data")
            switch method {
            case "GetAllCascadeTrajectories":
                let count = currentPhase == 1 ? 4 : 2
                return .init(
                    statusCode: 200,
                    body: Self.jsonString([
                        "trajectorySummaries": ["root": ["trajectoryId": "traj", "stepCount": count]]
                    ]))
            case "GetCascadeTrajectorySteps":
                let allSteps: [[String: Any]]
                if currentPhase == 0 {
                    allSteps = [doneStep, step1Waiting]
                } else if currentPhase == 1 {
                    allSteps = [doneStep, step1Done, doneStep, step3Waiting]
                } else {
                    allSteps = [doneStep, step1Mutated]
                }
                let req = (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:]
                let offset = req["stepOffset"] as? Int ?? 0
                let slice = offset < allSteps.count ? Array(allSteps[offset...]) : []
                return .init(statusCode: 200, body: Self.jsonString(["steps": slice]))
            case "HandleCascadeUserInteraction":
                server.recordHandled(body)
                return .init(statusCode: 200, body: "{}")
            default:
                return .init(statusCode: 404, body: nil)
            }
        }
        defer { server.stop() }

        let pid = Int(ProcessInfo.processInfo.processIdentifier)
        try #"{"pid": \#(pid), "port": \#(server.port), "csrfToken": "tok"}"#.write(
            to: daemonDir.appendingPathComponent("cli_\(pid).json"), atomically: true, encoding: .utf8)
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = home.path

        let listed = try await runShellScript(AgyRequestRead.listScript(processIDs: [pid]), environment: env)
        let open = try #require(AgyRequestRead.waiting(stdout: listed).first)
        let built = try #require(AgyRequestCard.built(from: open))
        let request = try #require(AgyAnswer.request(.choose(ordinal: 1), on: built.dialog))
        let target = try #require(built.agyTarget)
        #expect(target.step == 1)

        phase.withLock { $0 = 1 }
        let staleStepOut = try await runShellScript(
            AgyAnswer.deliveryScript(processIDs: [pid], request: request, conversation: "root", target: target),
            environment: env)
        #expect(AgyAnswer.outcome(stdout: staleStepOut) == .absent)
        #expect(server.handledCount == 0)

        phase.withLock { $0 = 2 }
        let mutatedArgsOut = try await runShellScript(
            AgyAnswer.deliveryScript(processIDs: [pid], request: request, conversation: "root", target: target),
            environment: env)
        #expect(AgyAnswer.outcome(stdout: mutatedArgsOut) == .absent)
        #expect(server.handledCount == 0)

        phase.withLock { $0 = 0 }
        let matchedOut = try await runShellScript(
            AgyAnswer.deliveryScript(processIDs: [pid], request: request, conversation: "root", target: target),
            environment: env)
        #expect(AgyAnswer.outcome(stdout: matchedOut) == .delivered)
        #expect(server.handledCount == 1)
    }

    @Test func approvingACommandWithHiddenCharactersDeliversRawCommand() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("heeler-agy-hidden-\(UUID().uuidString)")
        let daemonDir = home.appendingPathComponent(".gemini/antigravity-cli/daemon")
        try FileManager.default.createDirectory(at: daemonDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let rawCommand = "echo \u{202E}safe\u{200B}"
        let server = try AgyTestHTTPServer { method, body, server in
            switch method {
            case "GetAllCascadeTrajectories":
                return .init(
                    statusCode: 200,
                    body: Self.jsonString([
                        "trajectorySummaries": ["root": ["trajectoryId": "traj", "stepCount": 1]]
                    ]))
            case "GetCascadeTrajectorySteps":
                let step: [String: Any] = [
                    "status": "CORTEX_STEP_STATUS_WAITING",
                    "requestedInteraction": [
                        "permission": ["resource": ["action": "command", "target": rawCommand]]
                    ],
                    "metadata": ["toolCall": ["name": "run_command", "argumentsJson": "{}"]],
                ]
                return .init(statusCode: 200, body: Self.jsonString(["steps": [step]]))
            case "HandleCascadeUserInteraction":
                server.recordHandled(body)
                return .init(statusCode: 200, body: "{}")
            default:
                return .init(statusCode: 404, body: nil)
            }
        }
        defer { server.stop() }

        let pid = Int(ProcessInfo.processInfo.processIdentifier)
        try #"{"pid": \#(pid), "port": \#(server.port), "csrfToken": "tok"}"#.write(
            to: daemonDir.appendingPathComponent("cli_\(pid).json"), atomically: true, encoding: .utf8)
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = home.path

        let listed = try await runShellScript(AgyRequestRead.listScript(processIDs: [pid]), environment: env)
        let open = try #require(AgyRequestRead.waiting(stdout: listed).first)
        let built = try #require(AgyRequestCard.built(from: open))
        #expect(built.dialog.subject.command == "echo \\u{202E}safe\\u{200B}")
        let request = try #require(AgyAnswer.request(.choose(ordinal: 1), on: built.dialog))
        #expect(request == .command(rawCommand, allow: true))

        let out = try await runShellScript(
            AgyAnswer.deliveryScript(processIDs: [pid], request: request, conversation: "root", target: built.agyTarget),
            environment: env)
        #expect(AgyAnswer.outcome(stdout: out) == .delivered)
        #expect(server.handledCount == 1)
    }

    @Test func approvingAStepWithWrongTrajectoryOrKilledCascadeReturnsAbsent() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("heeler-agy-traj-\(UUID().uuidString)")
        let daemonDir = home.appendingPathComponent(".gemini/antigravity-cli/daemon")
        try FileManager.default.createDirectory(at: daemonDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let mode = Mutex(0)
        let path = "/work/deploy.sh"
        let server = try AgyTestHTTPServer { method, _, server in
            let currentMode = mode.withLock { $0 }
            let step = Self.fileEditStep(
                status: "CORTEX_STEP_STATUS_WAITING", path: path, target: "echo a", replacement: "echo safe")
            switch method {
            case "GetAllCascadeTrajectories":
                var summary: [String: Any] = [
                    "trajectoryId": currentMode == 1 ? "traj-new" : "traj",
                    "stepCount": 1,
                ]
                if currentMode == 2 { summary["killed"] = true }
                return .init(statusCode: 200, body: Self.jsonString(["trajectorySummaries": ["root": summary]]))
            case "GetCascadeTrajectorySteps":
                return .init(statusCode: 200, body: Self.jsonString(["steps": [step]]))
            case "HandleCascadeUserInteraction":
                server.recordHandled(Data())
                return .init(statusCode: 200, body: "{}")
            default:
                return .init(statusCode: 404, body: nil)
            }
        }
        defer { server.stop() }

        let pid = Int(ProcessInfo.processInfo.processIdentifier)
        try #"{"pid": \#(pid), "port": \#(server.port), "csrfToken": "tok"}"#.write(
            to: daemonDir.appendingPathComponent("cli_\(pid).json"), atomically: true, encoding: .utf8)
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = home.path

        let listed = try await runShellScript(AgyRequestRead.listScript(processIDs: [pid]), environment: env)
        let open = try #require(AgyRequestRead.waiting(stdout: listed).first)
        let built = try #require(AgyRequestCard.built(from: open))
        let request = try #require(AgyAnswer.request(.choose(ordinal: 1), on: built.dialog))

        mode.withLock { $0 = 1 }
        let wrongTraj = try await runShellScript(
            AgyAnswer.deliveryScript(processIDs: [pid], request: request, conversation: "root", target: built.agyTarget),
            environment: env)
        #expect(AgyAnswer.outcome(stdout: wrongTraj) == .absent)

        mode.withLock { $0 = 2 }
        let killed = try await runShellScript(
            AgyAnswer.deliveryScript(processIDs: [pid], request: request, conversation: "root", target: built.agyTarget),
            environment: env)
        #expect(AgyAnswer.outcome(stdout: killed) == .absent)
        #expect(server.handledCount == 0)
    }
    #endif
}
