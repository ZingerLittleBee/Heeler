import Foundation

import HeelerCore
import HeelerChatCore
import HeelerTransport
import HeelerExtensionCore
#if canImport(HeelerCoreTestSupport)
import HeelerCoreTestSupport
#endif
#if canImport(HeelerChatCoreTestSupport)
import HeelerChatCoreTestSupport
#endif

/// An SSH connection to a herdr-core Host, without SSH: the locator's exec
/// prints scripted lines, and the forwarded channel is either refused or a
/// `FakeCoreSocket` that answers `hello` with a scripted line. What is under
/// test above it is the real `HerdrCoreSSHTransport` and `HerdrCoreLink`.
package actor ScriptedCoreHost: HerdrCoreHostConnection, ServerKindDetectionConnection {
    package enum Channel: Sendable {
        case refused
        /// Answers the plain `hello` line with these bytes.
        case answersHello(Data)
        /// A core that answers `hello`, `events.subscribe`, `server.status` and
        /// `doc.get`, as `ScriptedCoreHost.Core` scripts them.
        case core(Core)
        /// The Windows link's exec ends before anything answers `hello`.
        case execEnds(afterMarker: Bool)
    }

    /// A running core's answers, for the Host session above the real link.
    package struct Core: Sendable {
        package var id = "c1"
        package var sequence = 0
        package var terminals: [JSONValue] = []
        package var pid = 4242
        /// The pids of the `herdr-core hold` processes `server.status` names, the
        /// last one current. None until a first Terminal, as on a real core.
        package var holders: [Int] = []
        /// False: `doc.get` goes unanswered while everything else still works.
        package var answersDocumentReads = true
        package static let eventsChannel: UInt32 = 1

        package var helloReply: Data {
            ScriptedCoreHost.helloReply(result: .object([
                "generation": .number(1), "version": .string("0.1.13"),
                "core": .object(["id": .string(id), "name": .string("lab")]),
                "framed": .bool(true), "methods": .array([]),
                "features": .array(["framed", "attach", "events", "status", "shell"].map(JSONValue.string)),
            ]))
        }

        /// A real core gives every stream a channel of its own.
        package func subscribeResult(channel: UInt32) -> JSONValue {
            .object([
                "seq": .number(Double(sequence)), "terminals": .array(terminals),
                "channel": .number(Double(channel)),
            ])
        }

        package var statusResult: JSONValue {
            let held = holders.enumerated().map { index, pid in
                JSONValue.object([
                    "current": .bool(index == holders.count - 1), "instance": .string("hold-\(pid)"),
                    "pid": .number(Double(pid)), "terminals": .number(1),
                ])
            }
            return .object([
                "core": .object(["id": .string(id)]), "pid": .number(Double(pid)), "uptime_ms": .number(1000),
                "version": .string("0.1.13"), "holder": held.last ?? .null, "holders": .array(held),
            ])
        }

        package init(
            id: String = "c1",
            sequence: Int = 0,
            terminals: [JSONValue] = [],
            pid: Int = 4242,
            holders: [Int] = [],
            answersDocumentReads: Bool = true
        ) {
            self.id = id
            self.sequence = sequence
            self.terminals = terminals
            self.pid = pid
            self.holders = holders
            self.answersDocumentReads = answersDocumentReads
        }
    }

    /// What the exec of a `HostProcessReader` script does. A whole answer is
    /// framed by the nonce and names every pid the script asked about.
    package enum ProcessRead: Sendable {
        /// Every process asked about holds these.
        case names([String])
        /// Each process holds its own, and one not listed cannot be read.
        case namesByPID([Int: [String]])
        /// The environment holds these variables.
        case values([String: String])
        /// The reader could not read that process's environment.
        case unreadable
        case exits(status: Int32, stdout: String)
        case throwsError(TransportError)
    }

    /// What `herdr session list --json` does in the detection exec.
    package enum HerdrRead: Sendable, CustomStringConvertible {
        /// The shell cannot find it: status 127, nothing on stdout.
        case notInstalled
        case answers(String)
        case fails(status: Int32, output: String)

        package var description: String {
            switch self {
            case .notInstalled: "not installed"
            case .answers(let output): "answers \(output)"
            case .fails(let status, let output): "fails \(status) \(output)"
            }
        }
    }

    /// What the confirmed Start's exec does.
    package enum StartResponse: Sendable {
        case exits(status: Int32, stdout: String, stderr: String)
        case throwsError(TransportError)

        /// A core this Start brought up, under an rc file's banner and the
        /// shell's job-control warning. A real exec takes longer than the
        /// scripted one, so its uptime is zero here.
        package static let fresh = exits(
            status: 0, stdout: "Welcome to box\n{\"pid\":7,\"uptime_ms\":0}\n",
            stderr: "bash: no job control in this shell\n")
        /// A core up for an hour.
        package static let alreadyRunning = exits(
            status: 0, stdout: "{\"pid\":7,\"uptime_ms\":3600000}\n",
            stderr: "bash: no job control in this shell\n")
    }

    package static let nonce = "scripted-core-host-nonce"
    package static let installedPath = "/home/me/.local/bin/herdr-core"
    package static let socketPath = "/run/user/1000/herdr-core/work.sock"

    package static let helloResult: JSONValue = .object([
        "generation": .number(1), "version": .string("0.1.13"),
        "core": .object(["id": .string("c1"), "name": .string("lab")]),
        "framed": .bool(true), "methods": .array([]),
        "features": .array(["framed", "attach", "events", "status", "shell"].map(JSONValue.string)),
    ])

    package static func helloReply(result: JSONValue = helloResult) -> Data {
        let reply = try? JSONEncoder().encode(JSONValue.object([
            "jsonrpc": .string("2.0"), "id": .string("hello"), "result": result,
        ]))
        return (reply ?? Data()) + Data([0x0A])
    }

    package static func helloReply(errorKind: String) -> Data {
        let reply = try? JSONEncoder().encode(JSONValue.object([
            "jsonrpc": .string("2.0"), "id": .string("hello"),
            "error": .object([
                "code": .number(-32601), "message": .string(errorKind),
                "data": .object(["kind": .string(errorKind)]),
            ]),
        ]))
        return (reply ?? Data()) + Data([0x0A])
    }

    package static func helloReply(features: [String]) -> Data {
        helloReply(result: .object([
            "generation": .number(1), "version": .string("0.0.9"),
            "core": .object(["id": .string("c1"), "name": .string("lab")]),
            "framed": .bool(true), "methods": .array([]),
            "features": .array(features.map(JSONValue.string)),
        ]))
    }

    package static let windowsExecutable = #"C:\Users\me\AppData\Local\Programs\herdr-core\herdr-core.exe"#
    package static let windowsPipe = #"\\.\pipe\herdr-core-me-work.sock"#

    /// What the probe prints for a native Windows Host.
    package static func windowsLocatorLines(
        executable: String? = windowsExecutable, version: String = "0.1.16", lock: String? = nil,
        pipe: Bool = true
    ) -> [String] {
        var lines = ["kernel Windows", #"home C:\Users\me"#]
        if let executable { lines += ["executable \(executable)", "version \(version)"] }
        lines.append("default \(windowsPipe)")
        if let lock { lines.append("lock \(lock)") }
        lines.append("socket-file \(pipe ? 1 : 0)")
        return lines
    }

    /// What the locator prints for a typical Linux Host.
    package static func locatorLines(
        executable: String? = installedPath, version: String = "0.1.13", lock: String? = nil,
        defaultPath: String = socketPath, socketFile: Bool = false, kernel: String = "Linux",
        shell: String? = "/bin/bash"
    ) -> [String] {
        var lines = ["kernel \(kernel)"]
        if let executable { lines += ["executable \(executable)", "version \(version)"] }
        lines.append("default \(defaultPath)")
        if let lock { lines.append("lock \(lock)") }
        lines.append("socket-file \(socketFile ? 1 : 0)")
        if let shell { lines.append("shell \(shell)") }
        return lines
    }

    /// What the tmux probe prints for a Host with a usable tmux, or with none.
    package static func tmuxLines(
        executable: String? = nil, version: String = "tmux 3.4", kernel: String = "Linux",
        directory: String = "/tmp/tmux-1000", sockets: [String] = []
    ) -> [String] {
        var lines = ["kernel \(kernel)"]
        if let executable { lines += ["executable \(executable)", "version \(version)"] }
        lines.append("directory \(directory)")
        return lines + sockets.map { "socket \($0)" }
    }

    package nonisolated let routeID: UUID? = nil
    /// The Host Helper's side of this Host. Its steps stay out of `log`.
    package nonisolated let helper: ScriptedHelperHost
    private let locator: [String]
    private let locatorStatus: Int32
    private var nextLocatorAnswers: [GitExecResult] = []
    private let shellBanner: Data
    private var channel: Channel
    /// Replaces the scripted core's holds, once a test sets them.
    private var holders: [Int]?
    private var connected = true
    private let start: StartResponse
    private let channelAfterStart: Channel?
    private let herdrRead: HerdrRead
    /// What detection's tmux probe prints between its markers; nil prints none.
    private let tmuxProbe: [String]?
    /// What a Rex probe prints between its markers, in detection or alone; nil
    /// prints none.
    private let rexProbe: [String]?
    private let detectionFailure: TransportError?
    private var processRead: ProcessRead
    private var isProcessReadHeld = false
    private var heldProcessReads: [CheckedContinuation<Void, Never>] = []
    private var processReadWaiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []
    private var agentDiscovery = GitExecResult(stdout: Data(), stderr: Data(), exitStatus: 0)
    private var herdrAppAnswer: Result<GitExecResult, TransportError> = .success(
        GitExecResult(stdout: Data(), stderr: Data(), exitStatus: 0))

    /// Everything that happened, in order.
    package private(set) var log: [String] = []
    package private(set) var scripts: [String] = []
    package private(set) var socket: FakeCoreSocket?
    /// Every channel a core answered, oldest first.
    package private(set) var sockets: [FakeCoreSocket] = []
    /// Every channel-0 method the core received, oldest first.
    package private(set) var methods: [String] = []
    /// The params of every `terminal.run` the core received, oldest first.
    package private(set) var runs: [JSONValue] = []
    /// Every attach the core received, oldest first, with the channel it named.
    package private(set) var attaches: [(channel: UInt32, params: JSONValue, socket: FakeCoreSocket)] = []
    private var methodWaiters: [(method: String, count: Int, continuation: CheckedContinuation<Void, Never>)] = []
    /// Every Changes read that reached the Host's services, oldest first.
    package private(set) var changesReads: [ChangesReadRequest] = []
    /// Every skills probe that reached the Host's services, oldest first.
    package private(set) var skillQueries: [SkillListQuery] = []
    /// Every file staged over the Host's SFTP, oldest first, where it landed.
    package private(set) var stagedFiles: [(path: String, contents: Data)] = []
    private var stagingFailures: [AttachmentStagingError] = []
    /// How many times anything asked the Host's platform.
    package private(set) var platformAsks = 0
    private var platformFailure: TransportError?
    private var changes: CheckoutChangesRead?
    private var skills: [AgentSkill] = []
    private var attachRefusals: [String] = []
    /// Every `terminal.put` the core received, oldest first, with its decoded bytes.
    package private(set) var puts: [(terminal: String, name: String, contents: Data)] = []
    private var putRefusals: [String] = []
    private var isHoldingNextPutReply = false
    private var nextPutByteCount: Int?
    private var attachPaint: Data?
    private var paintsViewers = true
    private var runReply: JSONValue?
    private var unansweredRuns: [(socket: FakeCoreSocket, id: String)] = []
    private var templateList: JSONValue? = .object(["templates": .array([])])
    private var isHoldingAttachReplies = false
    private var heldAttachReplies:
        [(socket: FakeCoreSocket, id: String, result: JSONValue, channel: UInt32, isObserving: Bool)] = []
    private var holdsOnlyViewerAttaches = false
    private var heldTerminalReads: [(socket: FakeCoreSocket, id: String)] = []
    private var isHoldingHellos = false
    private var holdsWritesOnNextLink = false
    private var socketWaiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []
    private var heldHellos: [CheckedContinuation<Void, Never>] = []
    private var heldInterrupts: [(socket: FakeCoreSocket, id: String)] = []
    /// The params of every `terminal.interrupt`, oldest first.
    package private(set) var interrupts: [JSONValue] = []

    /// What each native Windows probe prints; nil is a Unix Host.
    private var windowsLocator: [String]?
    /// What a `connect` exec's account shell prints before the marker.
    private var connectBanner = Data()
    /// Every `connect` exec's whole command line, oldest first.
    package private(set) var connectCommands: [String] = []
    private var corePlatformFailure: TransportError?
    /// What git prints as each directory's top level on a native Windows Host.
    private var windowsGitRoots: [String: String] = [:]
    private var windowsCheckoutAnswer: GitExecResult?
    private var windowsProcesses = WindowsProcessTable()
    package private(set) var fileWrites: [(path: String, contents: Data)] = []
    private var fileWriteRefusal: String?
    private var answersLabels = false
    private var virtualFiles: VirtualHostFiles?
    private var windowsProcessAnswer: GitExecResult?
    /// Every ask for the POSIX checkout script, which never reaches a Host here.
    package private(set) var posixCheckoutAsks = 0
    /// Every native Windows discovery's whole command line, oldest first.
    package private(set) var windowsDiscoveryCommands: [String] = []
    private var windowsDiscovery: (programs: [String], version: String, banner: String) = ([], "", "")
    private var windowsDiscoveryAnswer: GitExecResult?

    /// `shellBanner` is what the user's shell prints before it runs the script.
    package init(
        windowsLocator: [String]? = nil,
        locator: [String] = locatorLines(), locatorStatus: Int32 = 0, shellBanner: Data = Data(),
        herdrRead: HerdrRead = .notInstalled, tmuxProbe: [String]? = tmuxLines(),
        rexProbe: [String]? = nil,
        detectionFailure: TransportError? = nil,
        helper: ScriptedHelperHost = ScriptedHelperHost(),
        start: StartResponse = .fresh, channelAfterStart: Channel? = nil,
        processRead: ProcessRead = .names([]),
        channel: Channel
    ) {
        self.windowsLocator = windowsLocator
        self.processRead = processRead
        self.helper = helper
        self.start = start
        self.channelAfterStart = channelAfterStart
        self.herdrRead = herdrRead
        self.tmuxProbe = tmuxProbe
        self.rexProbe = rexProbe
        self.detectionFailure = detectionFailure
        self.locator = locator
        self.locatorStatus = locatorStatus
        self.shellBanner = shellBanner
        self.channel = channel
    }

    /// What the next locator exec answers instead of its script's output.
    package func answerNextLocator(_ answer: GitExecResult) {
        nextLocatorAnswers.append(answer)
    }

    package func runCoreLocator(_ script: Data) async throws -> GitExecResult {
        log.append("locator")
        scripts.append(String(decoding: script, as: UTF8.self))
        if !nextLocatorAnswers.isEmpty { return nextLocatorAnswers.removeFirst() }
        let output = (["\(Self.nonce) begin"] + locator + ["\(Self.nonce) end"]).joined(separator: "\n") + "\n"
        return GitExecResult(stdout: shellBanner + Data(output.utf8), stderr: Data(), exitStatus: locatorStatus)
    }

    package func runCoreStart(_ script: Data) async throws -> GitExecResult {
        log.append("start")
        scripts.append(String(decoding: script, as: UTF8.self))
        if let channelAfterStart { channel = channelAfterStart }
        switch start {
        case .exits(let status, let stdout, let stderr):
            return GitExecResult(stdout: Data(stdout.utf8), stderr: Data(stderr.utf8), exitStatus: status)
        case .throwsError(let error):
            throw error
        }
    }

    /// `runBoundedScript` refuses native Windows before anything runs.
    private func refuseOnWindows(_ feature: String) throws {
        guard windowsLocator == nil else {
            throw TransportError.hostFeatureUnavailable(feature: "\(feature) is not yet supported on native Windows")
        }
    }

    package func runHostProcessRead(_ script: Data) async throws -> GitExecResult {
        try refuseOnWindows("Herdr Core Hosts")
        log.append("process-read")
        let body = String(decoding: script, as: UTF8.self)
        scripts.append(body)
        // What this read answers is what the Host held when it started.
        let read = processRead
        let waiters = processReadWaiters.filter { $0.count <= processReadCount }
        processReadWaiters.removeAll { $0.count <= processReadCount }
        for waiter in waiters { waiter.continuation.resume() }
        while isProcessReadHeld {
            await withCheckedContinuation { heldProcessReads.append($0) }
        }
        switch read {
        case .exits(let status, let stdout):
            return GitExecResult(stdout: Data(stdout.utf8), stderr: Data(), exitStatus: status)
        case .throwsError(let error):
            throw error
        default:
            break
        }
        let pids = Self.processReadPIDs(in: body)
        var answer: [String] = []
        for pid in pids {
            switch read {
            case .names(let names):
                answer += names.map { "N \(pid) \($0)" } + ["E \(pid) ok"]
            case .namesByPID(let held):
                if let names = Int(pid).flatMap({ held[$0] }) {
                    answer += names.map { "N \(pid) \($0)" } + ["E \(pid) ok"]
                } else {
                    answer.append("E \(pid) -")
                }
            case .values(let values):
                answer += values.map { name, value in
                    "V \(pid) \(name) " + value.utf8.map { String(format: "%02x", $0) }.joined()
                } + ["E \(pid) ok"]
            case .unreadable, .exits, .throwsError:
                answer.append("E \(pid) -")
            }
        }
        let lines = ["__HEELER_PROC_BEGIN_\(Self.nonce)"] + answer + ["", "__HEELER_PROC_END_\(Self.nonce)"]
        return GitExecResult(
            stdout: Data((lines.joined(separator: "\n") + "\n").utf8), stderr: Data(), exitStatus: 0)
    }

    private static func processReadPIDs(in body: String) -> [String] {
        for raw in body.split(separator: "\n") {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("all_pids=\""), trimmed.hasSuffix("\"") {
                let value = trimmed.dropFirst("all_pids=\"".count).dropLast()
                return value.split(separator: " ").map(String.init)
            }
        }
        return body.split(separator: "\n").filter { $0.hasPrefix("e ") }.map { String($0.dropFirst(2)) }
    }

    package func runAgentDiscovery(_ script: Data) async throws -> GitExecResult {
        try refuseOnWindows("Herdr Core Hosts")
        log.append("agent-discovery")
        scripts.append(String(decoding: script, as: UTF8.self))
        return agentDiscovery
    }

    package func runHerdrAppControl(_ script: Data) async throws -> GitExecResult {
        try refuseOnWindows("Herdr Core Hosts")
        log.append("herdr-app")
        scripts.append(String(decoding: script, as: UTF8.self))
        return try herdrAppAnswer.get()
    }

    /// What every `herdr-app` exec answers from now on.
    package func setHerdrAppAnswer(_ answer: Result<GitExecResult, TransportError>) {
        herdrAppAnswer = answer
    }

    private var processReadCount: Int { log.filter { $0 == "process-read" }.count }

    /// Prints what the script asked for, framed by the nonce the script carries.
    package func runServerKindDetection(_ script: Data) async throws -> GitExecResult {
        log.append("detection")
        let body = String(decoding: script, as: UTF8.self)
        scripts.append(body)
        if let detectionFailure { throw detectionFailure }
        let nonce = Self.nonce(in: body)
        let (status, output): (Int32, String) =
            switch herdrRead {
            case .notInstalled: (127, "")
            case .answers(let output): (0, output)
            case .fails(let status, let output): (status, output)
            }
        var printed = ""
        if body.contains("herdr-tui begin") {
            printed += "\n\(nonce) herdr-tui begin\n\(output)\n\(nonce) herdr-tui status \(status)\n"
        }
        if let tmuxProbe, body.contains("\(nonce) tmux begin") {
            printed += (["", "\(nonce) tmux begin"] + tmuxProbe + ["", "\(nonce) tmux end"])
                .joined(separator: "\n") + "\n"
        }
        if let rexProbe, let rex = Self.rexNonce(in: body) {
            printed += (["", "\(rex) rex begin"] + rexProbe + ["", "\(rex) rex end"]).joined(separator: "\n") + "\n"
        }
        if body.contains("__session=") {
            printed += (["\(nonce) begin"] + locator + ["\(nonce) end"]).joined(separator: "\n") + "\n"
        }
        return GitExecResult(stdout: shellBanner + Data(printed.utf8), stderr: Data(), exitStatus: locatorStatus)
    }

    private static func nonce(in script: String) -> String {
        let marker = "herdr-tui begin\\n' '"
        guard let start = script.range(of: marker)?.upperBound,
            let end = script[start...].firstIndex(of: "'")
        else { return "" }
        return String(script[start..<end])
    }

    /// The nonce a Rex probe's begin marker carries, nil when the script has none.
    private static func rexNonce(in script: String) -> String? {
        guard let marker = script.range(of: " rex begin'") else { return nil }
        let head = script[..<marker.lowerBound]
        guard let quote = head.lastIndex(of: "'") else { return nil }
        return String(head[head.index(after: quote)...])
    }

    /// What a Rex probe prints between its markers: the kernel, whether Rex is
    /// installed, and each socket as `(path, own, usable)`.
    package static func rexLines(
        kernel: String = "Darwin", installed: Bool = true, sockets: [(String, Bool, Bool)] = []
    ) -> [String] {
        ["kernel \(kernel)"]
            + sockets.map { "socket \($0.1 ? 1 : 0) \($0.2 ? 1 : 0) \($0.0)" }
            + (installed ? ["installed"] : [])
    }

    package func openCoreLinkChannel(socketPath: String) async throws -> any HeelerSSHAPIChannel {
        log.append("open \(socketPath)")
        return try linkChannel(onPath: socketPath)
    }

    package func openCoreLinkExec(command: String) async throws -> any WindowsTerminalExecChannel {
        log.append("connect")
        connectCommands.append(command)
        if case .execEnds(let afterMarker) = channel {
            let socket = FakeCoreSocket()
            self.socket = socket
            if afterMarker { await socket.deliver(Data("\(PowerShellCommand.streamMarker)\r\n".utf8)) }
            await socket.deliverEndOfFile()
            return socket
        }
        let channel = try linkChannel(onPath: command)
        // What a real exec's `echo` prints before the core has said anything.
        await channel.deliver(connectBanner + Data("\(PowerShellCommand.streamMarker)\r\n".utf8))
        return channel
    }

    /// The same exec, under another slot: only the real admission tells them apart.
    package func openCoreCallExec(command: String) async throws -> any WindowsTerminalExecChannel {
        log.append("connect-for-one-call")
        connectCommands.append(command)
        let channel = try linkChannel(onPath: command)
        await channel.deliver(connectBanner + Data("\(PowerShellCommand.streamMarker)\r\n".utf8))
        return channel
    }

    package func corePlatform() async throws -> HostPlatform {
        if let corePlatformFailure { throw corePlatformFailure }
        return windowsLocator == nil ? .posix : .nativeWindows
    }

    package func runWindowsCommand(_ command: String, for purpose: WindowsHostExec) async throws -> GitExecResult {
        switch purpose {
        case .locator: try runWindowsCoreProbe(command)
        case .checkoutRead: try runWindowsCheckoutRead(command)
        case .processRead: try runWindowsProcessRead(command)
        case .serverKindDetection: try runWindowsServerKindDetection(command)
        case .agentDiscovery: try runWindowsAgentDiscovery(command)
        }
    }

    private func runWindowsCoreProbe(_ command: String) throws -> GitExecResult {
        log.append("windows-probe")
        scripts.append(try WindowsPowerShellTestSupport.decoded(command))
        if !nextLocatorAnswers.isEmpty { return nextLocatorAnswers.removeFirst() }
        let lines = windowsLocator ?? []
        let output = (["\(Self.nonce) begin"] + lines + ["\(Self.nonce) end"]).joined(separator: "\n") + "\n"
        return GitExecResult(stdout: shellBanner + Data(output.utf8), stderr: Data(), exitStatus: locatorStatus)
    }

    /// Prints what its script would: one line for each directory git answers for.
    private func runWindowsCheckoutRead(_ command: String) throws -> GitExecResult {
        log.append("windows-checkouts")
        let body = try WindowsPowerShellTestSupport.decoded(command)
        scripts.append(body)
        if let windowsCheckoutAnswer { return windowsCheckoutAnswer }
        let lines = Self.windowsCheckoutDirectories(in: body).enumerated().compactMap { index, directory in
            windowsGitRoots[directory].map { "root \(index) \($0)" }
        }
        let output = (["", "\(Self.nonce) begin"] + lines + ["\(Self.nonce) end"]).joined(separator: "\n") + "\n"
        return GitExecResult(stdout: shellBanner + Data(output.utf8), stderr: Data(), exitStatus: 0)
    }

    /// Prints what its script would for the processes set on this Host.
    private func runWindowsProcessRead(_ command: String) throws -> GitExecResult {
        log.append("windows-process-read")
        let body = try WindowsPowerShellTestSupport.decoded(command)
        scripts.append(body)
        if let windowsProcessAnswer { return windowsProcessAnswer }
        return GitExecResult(
            stdout: shellBanner + Data(windowsProcesses.output(forScript: body).utf8), stderr: Data(), exitStatus: 0)
    }

    package func setWindowsProcesses(_ processes: [WindowsProcessTable.Process]) {
        windowsProcesses = WindowsProcessTable()
        for process in processes { windowsProcesses.add(process) }
    }

    package func setAnswersLabels(_ answers: Bool) {
        answersLabels = answers
    }

    package func setFileWriteRefusal(_ kind: String?) {
        fileWriteRefusal = kind
    }

    /// Chat's SFTP reads and listings go here.
    package func setHostFiles(_ files: VirtualHostFiles) {
        virtualFiles = files
    }

    package func setWindowsProcessAnswer(_ answer: GitExecResult?) {
        windowsProcessAnswer = answer
    }

    /// The literals of the script's directory list, as PowerShell reads them.
    package static func windowsCheckoutDirectories(in script: String) -> [String] {
        let lines = script.split(separator: "\n", omittingEmptySubsequences: false)
        guard let start = lines.firstIndex(of: "$dirs = @("),
            let end = lines[start...].firstIndex(of: ")")
        else { return [] }
        return lines[(start + 1)..<end].map {
            String($0.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
        }
    }

    /// Prints what its script would: the asked-for programs this machine has, with
    /// `version` the program's own words, or empty for one the exec could not run.
    private func runWindowsAgentDiscovery(_ command: String) throws -> GitExecResult {
        log.append("windows-agent-discovery")
        windowsDiscoveryCommands.append(command)
        if let windowsDiscoveryAnswer { return windowsDiscoveryAnswer }
        let script = try Self.decodedDiscovery(command)
        let marker = "__HEELER_AGENTS_BEGIN_"
        let nonce = script.range(of: marker).map { script[$0.upperBound...].prefix { $0 != "'" } } ?? ""
        let agents = windowsDiscovery.programs.filter { script.contains("'\($0)'") }.map { "agent \($0)" }
        let lines =
            ["", "\(marker)\(nonce)"] + agents
            + ["version \(windowsDiscovery.version)", "", "__HEELER_AGENTS_END_\(nonce)"]
        let output = windowsDiscovery.banner + lines.joined(separator: "\n") + "\n"
        return GitExecResult(stdout: Data(output.utf8), stderr: Data(), exitStatus: 0)
    }

    package func setWindowsAgentDiscovery(programs: [String], version: String, banner: String = "") {
        windowsDiscovery = (programs, version, banner)
    }

    package func setWindowsDiscoveryAnswer(_ answer: GitExecResult?) {
        windowsDiscoveryAnswer = answer
    }

    /// A discovery's script, which keeps the profile the locator's skips.
    package static func decodedDiscovery(_ command: String) throws -> String {
        let prefix = "powershell.exe -NoLogo -NonInteractive -EncodedCommand "
        guard command.utf8.count <= PowerShellCommand.windowsCommandLimit,
            command.hasPrefix(prefix),
            let bytes = Data(base64Encoded: String(command.dropFirst(prefix.count))),
            let script = String(data: bytes, encoding: .utf16LittleEndian)
        else { throw TransportError.malformedResponse("Not a discovery command: \(command)") }
        return script
    }

    package func setWindowsGitRoots(_ roots: [String: String]) {
        windowsGitRoots = roots
    }

    /// What every later checkout read gets instead of its script's output.
    package func setWindowsCheckoutAnswer(_ answer: GitExecResult?) {
        windowsCheckoutAnswer = answer
    }

    /// `runGitScript` refuses native Windows before anything runs.
    package func checkouts(for directories: [String]) async throws -> [String: HostCheckout] {
        posixCheckoutAsks += 1
        try refuseOnWindows("Changes")
        throw ChangesReadError.unavailable
    }

    private func runWindowsServerKindDetection(_ command: String) throws -> GitExecResult {
        log.append("windows-detection")
        let body = try WindowsPowerShellTestSupport.decoded(command)
        scripts.append(body)
        if let detectionFailure { throw detectionFailure }
        let (status, output): (Int32, String) =
            switch herdrRead {
            case .notInstalled: (127, "")
            case .answers(let output): (0, output)
            case .fails(let status, let output): (status, output)
            }
        var printed = ""
        // The Rex probe alone, for a Rex Host's checks, has no Herdr TUI part.
        if body.contains(" herdr-tui begin'") {
            let nonce = Self.windowsNonce(in: body)
            printed = "\n\(nonce) herdr-tui begin\n\(output)\n\(nonce) herdr-tui status \(status)\n"
            if body.contains("$s = ") {
                let lines = windowsLocator ?? []
                printed += (["\(nonce) begin"] + lines + ["\(nonce) end"]).joined(separator: "\n") + "\n"
            }
        }
        if let rexProbe, let rex = Self.rexNonce(in: body) {
            printed += (["", "\(rex) rex begin"] + rexProbe + ["", "\(rex) rex end"]).joined(separator: "\n") + "\n"
        }
        return GitExecResult(stdout: shellBanner + Data(printed.utf8), stderr: Data(), exitStatus: locatorStatus)
    }

    private static func windowsNonce(in script: String) -> String {
        let marker = " herdr-tui begin'"
        guard let end = script.range(of: marker)?.lowerBound,
            let start = script[..<end].lastIndex(of: "'")
        else { return "" }
        return String(script[script.index(after: start)..<end])
    }

    /// What every later probe prints.
    package func setWindowsLocator(_ lines: [String]) {
        windowsLocator = lines
    }

    package func setConnectBanner(_ banner: Data) {
        connectBanner = banner
    }

    /// Every ask for the path fails with this until it is nil.
    package func setCorePlatformFailure(_ failure: TransportError?) {
        corePlatformFailure = failure
    }

    private func linkChannel(onPath path: String) throws -> FakeCoreSocket {
        switch channel {
        case .refused, .execEnds:
            throw TransportError.streamLocalOpenFailed(path: path)
        case .answersHello(let reply):
            let socket = FakeCoreSocket()
            self.socket = socket
            Task {
                _ = await socket.nextWrittenLine()
                await socket.deliver(reply)
            }
            return socket
        case .core(let core):
            let socket = FakeCoreSocket()
            self.socket = socket
            sockets.append(socket)
            resumeSocketWaiters()
            let holdsWrites = holdsWritesOnNextLink
            holdsWritesOnNextLink = false
            Task {
                _ = await socket.nextWrittenLine()
                if holdsWrites { await socket.holdWrites() }
                await self.waitOutHelloHold()
                await socket.deliver(core.helloReply)
                await self.answer(on: socket, core: core)
            }
            return socket
        }
    }

    private func answer(on socket: FakeCoreSocket, core: Core) async {
        var eventsChannel = Core.eventsChannel
        while !Task.isCancelled {
            let request = await socket.nextRequest()
            methods.append(request.method)
            resumeMethodWaiters()
            switch request.method {
            case "events.subscribe":
                try? await socket.reply(to: request.id, result: core.subscribeResult(channel: eventsChannel))
                eventsChannel += 1
            case "terminal.attach":
                if !attachRefusals.isEmpty {
                    try? await socket.replyError(to: request.id, kind: attachRefusals.removeFirst())
                    continue
                }
                attaches.append((eventsChannel, request.params, socket))
                let result: JSONValue = .object([
                    "channel": .number(Double(eventsChannel)),
                    "terminal": .object(["address": request.params["terminal"] ?? .null]),
                ])
                let channel = eventsChannel
                eventsChannel += 1
                let isObserving = request.params["observe"] == .bool(true)
                if isHoldingAttachReplies, !(holdsOnlyViewerAttaches && isObserving) {
                    heldAttachReplies.append((socket, request.id, result, channel, isObserving))
                } else {
                    try? await socket.reply(to: request.id, result: result)
                    await paint(channel: channel, on: socket, isObserving: isObserving)
                }
            case "terminal.run":
                runs.append(request.params)
                if let runReply {
                    try? await socket.reply(to: request.id, result: runReply)
                } else {
                    unansweredRuns.append((socket, request.id))
                }
            case "terminal.put":
                answerPut(request, on: socket)
            case "terminal.label" where answersLabels:
                try? await socket.reply(to: request.id, result: .object([:]))
            // A real core makes the folders and swaps the file in.
            case "file.write":
                let contents = Data(base64Encoded: request.params["data"]?.stringValue ?? "") ?? Data()
                let path = request.params["path"]?.stringValue ?? ""
                fileWrites.append((path, contents))
                if let refusal = fileWriteRefusal {
                    try? await socket.replyError(to: request.id, kind: refusal)
                } else {
                    try? await socket.reply(
                        to: request.id,
                        result: .object(["path": .string(path), "bytes": .number(Double(contents.count))]))
                }
            case "templates.list":
                if let templateList { try? await socket.reply(to: request.id, result: templateList) }
            case "server.status":
                var status = core
                if let holders { status.holders = holders }
                try? await socket.reply(to: request.id, result: status.statusResult)
            // A real core's answer for a name nobody wrote.
            case "doc.get" where core.answersDocumentReads:
                try? await socket.reply(to: request.id, result: .object(["version": .number(0), "value": .null]))
            // Nobody answers until the test says what the core knows.
            case "terminal.get":
                heldTerminalReads.append((socket, request.id))
            // The core presses the key and watches until the test says.
            case "terminal.interrupt":
                interrupts.append(request.params)
                heldInterrupts.append((socket, request.id))
            case "terminal.read":
                try? await socket.reply(
                    to: request.id,
                    result: .object([
                        "text": .string("screen"), "complete": .bool(true), "how": .string("screen"),
                    ]))
            default: break
            }
        }
    }

    private func resumeMethodWaiters() {
        let met = methodWaiters.filter { waiter in
            methods.filter { $0 == waiter.method }.count >= waiter.count
        }
        methodWaiters.removeAll { waiter in
            methods.filter { $0 == waiter.method }.count >= waiter.count
        }
        for waiter in met { waiter.continuation.resume() }
    }

    // MARK: Changing the Host under a session

    /// What the next channel opened to the socket finds.
    package func setChannel(_ channel: Channel) {
        self.channel = channel
    }

    /// What `server.status` names as holds from now on, on every link, as when
    /// a first Terminal starts one.
    package func setHolders(_ holders: [Int]) {
        self.holders = holders
    }

    /// Whether the SSH connection is up.
    package func setConnected(_ connected: Bool) {
        self.connected = connected
    }

    /// What each `terminal.run` answers. Nil leaves it unanswered.
    package func setRunReply(_ reply: JSONValue?) {
        runReply = reply
    }

    /// Answers each `terminal.run` still waiting, as a core does once the
    /// program first reports.
    package func answerWaitingRuns(with reply: JSONValue) async {
        let waiting = unansweredRuns
        unansweredRuns = []
        for run in waiting { try? await run.socket.reply(to: run.id, result: reply) }
    }

    /// What each `templates.list` answers. Nil leaves it unanswered.
    package func setTemplateList(_ reply: JSONValue?) {
        templateList = reply
    }

    /// What the next agent discovery's exec prints.
    package func setAgentDiscovery(stdout: String, status: Int32 = 0) {
        agentDiscovery = GitExecResult(stdout: Data(stdout.utf8), stderr: Data(), exitStatus: status)
    }

    /// What the next process read answers.
    package func setProcessRead(_ read: ProcessRead) {
        processRead = read
    }

    /// The core receives each attach and answers nothing until released, while
    /// the rest of channel 0 keeps answering.
    /// The next `terminal.attach` answers with this error kind.
    package func refuseNextAttach(kind: String) {
        attachRefusals.append(kind)
    }

    /// The next `terminal.put` answers with this error kind.
    package func refuseNextPut(kind: String) {
        putRefusals.append(kind)
    }

    /// The next link's writes after its `hello` stop before the wire, as one long
    /// frame on a slow link does.
    package func holdWritesOnNextLink() {
        holdsWritesOnNextLink = true
    }

    /// Returns once the core has answered this many channels in all.
    package func waitForSockets(count: Int) async {
        while sockets.count < count, !Task.isCancelled {
            await withTaskCancellationHandler {
                await withCheckedContinuation { socketWaiters.append((count, $0)) }
            } onCancel: {
                Task { await self.releaseWaiters() }
            }
        }
    }

    private func releaseWaiters() {
        let waiting = socketWaiters.map(\.continuation) + processReadWaiters.map(\.continuation)
            + methodWaiters.map(\.continuation)
        socketWaiters = []
        processReadWaiters = []
        methodWaiters = []
        for waiter in waiting { waiter.resume() }
    }

    private func resumeSocketWaiters() {
        let met = socketWaiters.filter { $0.count <= sockets.count }
        socketWaiters.removeAll { $0.count <= sockets.count }
        for waiter in met { waiter.continuation.resume() }
    }

    /// The next `terminal.put` is received and never answered.
    package func holdNextPutReply() {
        isHoldingNextPutReply = true
    }

    package func setNextPutByteCount(_ count: Int) {
        nextPutByteCount = count
    }

    /// As herdr-core 0.1.16: past 8 MiB it refuses, a taken name gets `-2`, and the
    /// file lands in the Terminal's own folder.
    private func answerPut(
        _ request: (id: String, method: String, params: JSONValue), on socket: FakeCoreSocket
    ) {
        let contents = Data(base64Encoded: request.params["data"]?.stringValue ?? "") ?? Data()
        let terminal = request.params["terminal"]?.stringValue ?? ""
        let name = request.params["name"]?.stringValue ?? ""
        let earlier = puts.filter { $0.terminal == terminal && $0.name == name }.count
        puts.append((terminal, name, contents))
        if isHoldingNextPutReply {
            isHoldingNextPutReply = false
            return
        }
        let refusal = putRefusals.isEmpty ? nil : putRefusals.removeFirst()
        let byteCount = nextPutByteCount ?? contents.count
        nextPutByteCount = nil
        let stem = (name as NSString).deletingPathExtension
        let fileExtension = (name as NSString).pathExtension
        let landed = earlier == 0 ? name : "\(stem)-\(earlier + 1).\(fileExtension)"
        let path = #"C:\Users\me\AppData\Local\herdr-core\work\files\"# + terminal + #"\"# + landed
        Task {
            if let refusal {
                try? await socket.replyError(to: request.id, kind: refusal)
            } else if contents.count > 8 * 1024 * 1024 {
                try? await socket.replyError(to: request.id, kind: "invalid_params")
            } else {
                try? await socket.reply(
                    to: request.id,
                    result: .object(["path": .string(path), "bytes": .number(Double(byteCount))]))
            }
        }
    }

    /// What an attach gets right after its answer from here on, as a real core
    /// sends its first paint. `viewers: false` leaves a viewer's for the test to
    /// deliver, while an observing attach still gets it.
    package func setAttachPaint(_ paint: Data?, viewers: Bool = true) {
        attachPaint = paint
        paintsViewers = viewers
    }

    /// `onlyViewers` lets an attach that only observes through, as Chat's screen
    /// reads are.
    package func holdAttachReplies(onlyViewers: Bool = false) {
        isHoldingAttachReplies = true
        holdsOnlyViewerAttaches = onlyViewers
    }

    /// Each answer goes out now, with the paint the core would send by now.
    package func releaseAttachReplies() async {
        isHoldingAttachReplies = false
        let held = heldAttachReplies
        heldAttachReplies = []
        for reply in held {
            try? await reply.socket.reply(to: reply.id, result: reply.result)
            await paint(channel: reply.channel, on: reply.socket, isObserving: reply.isObserving)
        }
    }

    private func paint(channel: UInt32, on socket: FakeCoreSocket, isObserving: Bool) async {
        guard let attachPaint, isObserving || paintsViewers else { return }
        try? await socket.deliver(HerdrCoreFrame(channel: channel, kind: .data, payload: attachPaint))
    }

    /// Answers every `terminal.get` waiting so far with this record.
    package func answerTerminalReads(with record: JSONValue) async {
        let held = heldTerminalReads
        heldTerminalReads = []
        for read in held { try? await read.socket.reply(to: read.id, result: record) }
    }

    /// Answers every `terminal.get` waiting so far with this error kind.
    package func refuseTerminalReads(kind: String) async {
        let held = heldTerminalReads
        heldTerminalReads = []
        for read in held { try? await read.socket.replyError(to: read.id, kind: kind) }
    }

    /// A new link's `hello` waits for its answer until `releaseHellos`, as one
    /// that is slow to establish does.
    package func holdHellos() {
        isHoldingHellos = true
    }

    package func releaseHellos() {
        isHoldingHellos = false
        let held = heldHellos
        heldHellos = []
        for waiter in held { waiter.resume() }
    }

    private func waitOutHelloHold() async {
        while isHoldingHellos {
            await withCheckedContinuation { heldHellos.append($0) }
        }
    }

    /// Answers every `terminal.interrupt` waiting so far, as a core does once its
    /// watch ends.
    package func answerInterrupts(outcome: String = "stopped") async {
        let held = heldInterrupts
        heldInterrupts = []
        for interrupt in held {
            try? await interrupt.socket.reply(
                to: interrupt.id,
                result: .object(["outcome": .string(outcome), "key": .string("esc")]))
        }
    }

    /// What the Host's git answers a Changes read with. Nil keeps the seam's
    /// refusal.
    package func setChanges(_ read: CheckoutChangesRead?) {
        changes = read
    }

    package func readChanges(_ request: ChangesReadRequest) async throws -> CheckoutChangesRead {
        changesReads.append(request)
        guard let changes else { throw ChangesReadError.unavailable }
        return changes
    }

    /// The skills the Host's probe finds.
    package func setSkills(_ skills: [AgentSkill]) {
        self.skills = skills
    }

    package func listSkills(_ query: SkillListQuery) async throws -> [AgentSkill] {
        skillQueries.append(query)
        return skills
    }

    /// The next stages fail with these, in order, and later ones succeed.
    package func failStages(with failures: [AttachmentStagingError]) {
        stagingFailures = failures
    }

    package func stageImage(
        _ image: PreparedImage,
        progress: @escaping @Sendable (AttachmentStageProgress) async -> Void
    ) async throws -> StagedImage {
        try StagedImage(
            path: try stage(image.fileURL, named: "image.\(image.format.fileExtension)"))
    }

    package func stageFile(
        _ file: PreparedFile,
        progress: @escaping @Sendable (AttachmentStageProgress) async -> Void
    ) async throws -> StagedFile {
        try StagedFile(path: try stage(file.fileURL, named: file.remoteFilename))
    }

    private func stage(_ source: URL, named name: String) throws -> String {
        if !stagingFailures.isEmpty { throw stagingFailures.removeFirst() }
        let path = "/tmp/heeler-stage/stage-\(stagedFiles.count)/\(name)"
        stagedFiles.append((path, try Data(contentsOf: source)))
        return path
    }

    /// Process reads start and then wait, as one on a slow link does.
    package func holdProcessReads() {
        isProcessReadHeld = true
    }

    package func releaseProcessReads() {
        isProcessReadHeld = false
        let held = heldProcessReads
        heldProcessReads = []
        for read in held { read.resume() }
    }

    /// Returns once this many process reads have started in all.
    package func waitForProcessRead(count: Int = 1) async {
        while processReadCount < count, !Task.isCancelled {
            await withTaskCancellationHandler {
                await withCheckedContinuation { processReadWaiters.append((count, $0)) }
            } onCancel: {
                Task { await self.releaseWaiters() }
            }
        }
    }

    /// Returns once the core has received `method` this many times in all.
    package func waitForMethod(_ method: String, count: Int = 1) async {
        while methods.filter({ $0 == method }).count < count, !Task.isCancelled {
            await withTaskCancellationHandler {
                await withCheckedContinuation { methodWaiters.append((method, count, $0)) }
            } onCancel: {
                Task { await self.releaseWaiters() }
            }
        }
    }

    /// One line of the events channel, from the core.
    package func deliverEvent(_ line: Data, on socket: FakeCoreSocket? = nil) async throws {
        guard let target = socket ?? self.socket else { return }
        try await target.deliver(
            HerdrCoreFrame(channel: Core.eventsChannel, kind: .data, payload: line + Data([0x0A])))
    }

    package var isConnected: Bool { connected }

    package func close() async throws {
        log.append("close")
        connected = false
    }

    package func hostPlatform() async throws -> HostPlatform {
        platformAsks += 1
        if let platformFailure { throw platformFailure }
        return try await helper.hostPlatform()
    }

    /// Every platform ask fails with this until it is nil.
    package func setPlatformFailure(_ failure: TransportError?) {
        platformFailure = failure
    }

    package func runHostHelperScript(_ script: HostHelperScript) async throws -> GitExecResult {
        try await helper.runHostHelperScript(script)
    }

    package func runHostHelperBinaryScript(_ script: HostHelperBinaryScript, input: Data) async throws -> GitExecResult {
        try await helper.runHostHelperBinaryScript(script, input: input)
    }

    package func readHostHelperFile(at path: String, privateDirectory: String) async throws -> Data? {
        try await helper.readHostHelperFile(at: path, privateDirectory: privateDirectory)
    }

    package func replaceHostHelperFile(_ contents: Data, at path: String, privateDirectory: String?) async throws {
        try await helper.replaceHostHelperFile(contents, at: path, privateDirectory: privateDirectory)
    }

    package func readHostFileRange(_ range: RemoteFileRange) async throws -> RemoteFileSlice {
        if let virtualFiles { return try await virtualFiles.readRange(range) }
        return await helper.readHostFile(range)
    }

    package func fileStatus(atPath path: String) async throws -> RemoteFileStatus? {
        guard let virtualFiles else { throw TransportError.hostFeatureUnavailable(feature: "Chat") }
        return try await virtualFiles.fileStatus(atPath: path)
    }

    package func listFiles(_ request: RemoteFileListingRequest) async throws -> RemoteFileListing? {
        guard let virtualFiles else { throw TransportError.hostFeatureUnavailable(feature: "Chat") }
        return try await virtualFiles.listFiles(request)
    }

    package func replaceHostTextFile(path: String, expected: Data?, contents: Data?) async throws {
        try await helper.replaceHostText(path: path, expected: expected, contents: contents)
    }

    package func createHostFolder(path: String) async throws {
        await helper.createFolder(path)
    }

    package func removeEmptyHostFolder(path: String) async throws {
        await helper.removeFolderIfEmpty(path)
    }

    /// Refuses native Windows, as the real read does.
    package func hostHomeDirectory() async throws -> String {
        guard windowsLocator == nil else {
            throw TransportError.hostFeatureUnavailable(feature: "Chat is not yet supported on native Windows")
        }
        return ScriptedHelperHost.home
    }

    /// The transport the app gets for this Host, with a nonce the script knows.
    package nonisolated func transport(
        session: String = "work",
        sleep: @escaping HerdrCoreLink.Sleep = { try await Task.sleep(for: $0) }
    ) -> HerdrCoreSSHTransport {
        HerdrCoreSSHTransport(connection: self, session: session, nonce: { Self.nonce }, sleep: sleep)
    }
}
