import Foundation
import HeelerSSH

import HeelerCore
import HeelerChatCore
import HeelerTransport
#if canImport(HeelerCoreTestSupport)
import HeelerCoreTestSupport
#endif
#if canImport(HeelerChatCoreTestSupport)
import HeelerChatCoreTestSupport
#endif

/// A Rex Host's SSH connection, scripted for `RexSSHTransport`: what the Rex
/// probe and the socket check print, whether SSH opens each channel to the
/// socket, with the fake server behind it when it does, and the files and
/// processes Chat reads.
package final actor ScriptedRexHost: RexHostConnection {
    package typealias ProcessRead = @Sendable (HostProcessReader.Request) async throws -> [String: HostProcessReader.Facts]

    package enum Channel: Sendable {
        /// SSH opens it to this server. With a welcome, the server answers the
        /// upgrade and the hello by itself; without one, the test drives it.
        case server(FakeRexServer, welcome: FakeRexServer.Welcome? = FakeRexServer.Welcome())
        /// SSH opens it to this data endpoint, which serves it as Rex would.
        case endpoint(FakeRexDataEndpoint)
        /// SSH refuses it, as libssh2 reports any refused socket.
        case refused
        case fails(TransportError)
        /// It opens and ends at once, as Rex's stdio bridge on Windows does
        /// when no server listens.
        case endsAtOnce
    }

    package nonisolated let routeID: UUID? = nil
    private let platform: HostPlatform
    /// What the Rex probe prints between its markers; nil makes it exit 1.
    private let probe: [String]?
    /// The socket check's one line, such as `listening`; nil prints none.
    private let socketCheck: String?
    private var controlChannels: [Channel]
    private var dataChannels: [Channel]
    /// Where data channels take their attach slots, as `HeelerSSHTransport`'s do.
    package nonisolated let admission: SSHChannelAdmission?
    package private(set) var isConnected = true
    /// What was asked of the connection, in order.
    package private(set) var log: [String] = []
    /// Every server a channel opened to, in order.
    package private(set) var servers: [FakeRexServer] = []
    /// Closing closes every channel opened on the connection, as SSH does,
    /// so nothing written on one afterwards reaches its server.
    private let closingClosesChannels: Bool
    private var opened: [any HeelerSSHAPIChannel] = []
    /// The Host's files, and its process table, for Chat's reads; without
    /// them a read fails.
    private let files: VirtualHostFiles?
    private let processes: ProcessRead?
    private let editFiles: InMemoryHostFiles?
    private let openCodeVersion: String?
    /// What answers Agent discovery and project reads; nil leaves the Host
    /// without them.
    private nonisolated let scriptedProjects: (any RexHostProjects)?
    package nonisolated var projects: (any RexHostProjects)? { scriptedProjects }
    private var ampExchange: (@Sendable (AmpChatRequest, AmpPluginRecord) async throws -> AmpChatReply)?
    private var ampInstall: (@Sendable (String, Data?) async throws -> Void)?
    package private(set) var ampInstallCalls: [(directory: String, previous: Data?)] = []

    package func setAmpHandlers(
        exchange: (@Sendable (AmpChatRequest, AmpPluginRecord) async throws -> AmpChatReply)? = nil,
        install: (@Sendable (String, Data?) async throws -> Void)? = nil
    ) {
        ampExchange = exchange
        ampInstall = install
    }

    package func exchangeAmpChat(_ request: AmpChatRequest, record: AmpPluginRecord) async throws -> AmpChatReply {
        log.append("amp \(request.op)")
        guard let ampExchange else { throw AmpChatProblem.unreachable }
        return try await ampExchange(request, record)
    }

    package func installAmpChatPlugin(in directory: String, replacing previous: Data?) async throws {
        log.append("amp install \(directory)")
        ampInstallCalls.append((directory, previous))
        if let ampInstall {
            try await ampInstall(directory, previous)
            return
        }
        throw AmpChatProblem.unreachable
    }

    package init(
        probe: [String]? = nil, socketCheck: String? = nil, control: [Channel] = [], data: [Channel] = [],
        admission: SSHChannelAdmission? = nil, platform: HostPlatform = .posix, closingClosesChannels: Bool = false,
        files: VirtualHostFiles? = nil, processes: ProcessRead? = nil,
        editFiles: InMemoryHostFiles? = nil, openCodeVersion: String? = nil,
        projects: (any RexHostProjects)? = nil
    ) {
        scriptedProjects = projects
        self.probe = probe
        self.socketCheck = socketCheck
        controlChannels = control
        dataChannels = data
        self.admission = admission
        self.platform = platform
        self.closingClosesChannels = closingClosesChannels
        self.files = files
        self.processes = processes
        self.editFiles = editFiles
        self.openCodeVersion = openCodeVersion
    }

    /// Serves `endpoint` for every data channel from now on.
    package func serveData(from endpoint: FakeRexDataEndpoint, count: Int = 64) {
        dataChannels += Array(repeating: .endpoint(endpoint), count: count)
    }

    /// What a Rex probe prints for one socket this account owns and may use.
    package static func probeFinding(_ path: String, kernel: String = "Darwin") -> [String] {
        ["kernel \(kernel)", "socket 1 1 \(path)", "installed"]
    }

    package func corePlatform() async throws -> HostPlatform {
        platform
    }

    package func runServerKindDetection(_ script: Data) async throws -> GitExecResult {
        log.append("probe")
        let body = String(decoding: script, as: UTF8.self)
        guard let probe, let nonce = Self.nonce(in: body, before: " rex begin'") else {
            return GitExecResult(stdout: Data(), stderr: Data(), exitStatus: 1)
        }
        let printed = (["", "\(nonce) rex begin"] + probe + ["", "\(nonce) rex end"]).joined(separator: "\n") + "\n"
        return GitExecResult(stdout: Data(printed.utf8), stderr: Data(), exitStatus: 0)
    }

    /// Only the Rex probe's PowerShell, which prints `probe` as a Windows Host would.
    package func runWindowsCommand(_ command: String, for purpose: WindowsHostExec) async throws -> GitExecResult {
        log.append("windows")
        guard let probe, let body = try? WindowsPowerShellTestSupport.decoded(command),
            let nonce = Self.nonce(in: body, before: " rex begin'")
        else { throw TransportError.hostFeatureUnavailable(feature: "Windows commands") }
        let printed = (["", "\(nonce) rex begin"] + probe + ["", "\(nonce) rex end"]).joined(separator: "\n") + "\n"
        return GitExecResult(stdout: Data(printed.utf8), stderr: Data(), exitStatus: 0)
    }

    package func openRexControlExec(command: String) async throws -> any HeelerSSHAPIChannel {
        log.append("control exec \(command)")
        return try await serve(try next(from: &controlChannels), at: command)
    }

    package func openRexDataExec(command: String) async throws -> any HeelerSSHAPIChannel {
        log.append("data exec \(command)")
        guard isConnected else { throw TransportError.sshUnreachable(detail: "The SSH connection is closed.") }
        return try await serve(try next(from: &dataChannels), at: command)
    }

    package func openRexControlChannel(socketPath: String) async throws -> any HeelerSSHAPIChannel {
        log.append("control \(socketPath)")
        return try await serve(try next(from: &controlChannels), at: socketPath)
    }

    package func openRexDataChannel(socketPath: String) async throws -> any HeelerSSHAPIChannel {
        log.append("data \(socketPath)")
        // As `HeelerSSHTransport` refuses once its connection is closed.
        guard isConnected else { throw TransportError.sshUnreachable(detail: "The SSH connection is closed.") }
        let channel = try next(from: &dataChannels)
        guard let admission else { return try await serve(channel, at: socketPath) }
        return try await admission.admitAttachLink { try await self.serve(channel, at: socketPath) }
    }

    package func runRexSocketCheck(_ script: Data) async throws -> GitExecResult {
        log.append("check")
        let body = String(decoding: script, as: UTF8.self)
        guard let nonce = Self.nonce(in: body, before: " rex-socket begin'") else {
            return GitExecResult(stdout: Data(), stderr: Data(), exitStatus: 1)
        }
        let lines = ["", "\(nonce) rex-socket begin"] + (socketCheck.map { [$0] } ?? []) + ["", "\(nonce) rex-socket end"]
        return GitExecResult(stdout: Data((lines.joined(separator: "\n") + "\n").utf8), stderr: Data(), exitStatus: 0)
    }

    // MARK: Chat's reads, each logged by what it names

    package func readFileSlice(_ range: RemoteFileRange) async throws -> RemoteFileSlice {
        log.append("session read \(range.path)")
        return try await scriptedFiles().readRange(range)
    }

    package func readHostFileRange(_ range: RemoteFileRange) async throws -> RemoteFileSlice {
        if let editFiles {
            return try await editFiles.readHostFileRange(range)
        }
        log.append("read \(range.path)")
        return try await scriptedFiles().readRange(range)
    }

    package func replaceHostTextFile(path: String, expected: Data?, contents: Data?) async throws {
        guard let editFiles else {
            throw TransportError.hostFeatureUnavailable(feature: String(localized: "Editing Host files"))
        }
        try await editFiles.replaceHostTextFile(path: path, expected: expected, contents: contents)
    }

    package func createHostFolder(path: String) async throws {
        guard let editFiles else {
            throw TransportError.hostFeatureUnavailable(feature: String(localized: "Editing Host files"))
        }
        try await editFiles.createHostFolder(path: path)
    }

    package func removeEmptyHostFolder(path: String) async throws {
        guard let editFiles else {
            throw TransportError.hostFeatureUnavailable(feature: String(localized: "Editing Host files"))
        }
        try await editFiles.removeEmptyHostFolder(path: path)
    }

    package func runOpenCodeVersionScript(_ script: Data) async throws -> GitExecResult {
        guard let openCodeVersion else {
            throw TransportError.hostFeatureUnavailable(feature: String(localized: "Editing Host files"))
        }
        let text = String(decoding: script, as: UTF8.self)
        let begin = Self.marker(in: text, prefix: "__HEELER_AGENTS_BEGIN_")
        let end = Self.marker(in: text, prefix: "__HEELER_AGENTS_END_")
        let out = "\n\(begin)\nversion \(openCodeVersion)\n\(end)\n"
        return GitExecResult(stdout: Data(out.utf8), stderr: Data(), exitStatus: 0)
    }

    private static func marker(in script: String, prefix: String) -> String {
        guard let range = script.range(of: prefix) else { return "" }
        let rest = script[range.lowerBound...]
        let end = rest.firstIndex(where: { $0 == "'" || $0 == "\n" || $0 == " " }) ?? rest.endIndex
        return String(rest[..<end])
    }

    package func fileStatus(atPath path: String) async throws -> RemoteFileStatus? {
        log.append("status \(path)")
        return try await scriptedFiles().fileStatus(atPath: path)
    }

    package func listFiles(_ request: RemoteFileListingRequest) async throws -> RemoteFileListing? {
        log.append("list \(request.directory)")
        return try await scriptedFiles().listFiles(request)
    }

    package func hostHomeDirectory() async throws -> String {
        log.append("home")
        return try await scriptedFiles().home()
    }

    /// New Terminal's home directory, which the Host's files name.
    package func remoteHomeDirectory() async throws -> String {
        log.append("browse home")
        return try await scriptedFiles().home()
    }

    /// Browse Directory's listing: the Host's directories under `path`.
    package func listDirectories(at path: String) async throws -> RemoteDirectoryListing {
        log.append("browse \(path)")
        let listing = try await scriptedFiles().listFiles(
            RemoteFileListingRequest(directory: path, kinds: [.directory]))
        let directories = (listing?.entries ?? []).map(\.name)
        return RemoteDirectoryListing(directories: directories, truncated: false)
    }

    package func readProcesses(_ request: HostProcessReader.Request) async throws -> [String: HostProcessReader.Facts] {
        log.append("\(request.valuesOf == ["HEELER_LEAD"] ? "lead processes" : "processes") \(request.pids.joined(separator: ","))")
        guard let processes else { throw TransportError.hostFeatureUnavailable(feature: "unscripted processes") }
        // One exec, under an ordinary session slot as `HeelerSSHTransport`'s are.
        guard let admission else { return try await processes(request) }
        return try await admission.withChannel(.ordinarySession) { try await processes(request) }
    }

    private func scriptedFiles() throws -> VirtualHostFiles {
        guard let files else { throw TransportError.hostFeatureUnavailable(feature: "unscripted files") }
        return files
    }

    // MARK: Staging, each logged by the name it lands as

    /// Every file staged, oldest first, where it landed and what it holds.
    package private(set) var stagedFiles: [(path: String, contents: Data)] = []
    /// Every copy of Heeler's extension placed, oldest first: its folder and what it holds.
    package private(set) var placedExtensions: [(folder: String, contents: Data)] = []
    private var stagingFailures: [AttachmentStagingError] = []
    private var holdsStages = false
    /// Stagings inside their slot, held or not.
    package private(set) var stagesEntered = 0

    /// The next stagings fail with these, in order, before any byte lands.
    package func failStages(with failures: [AttachmentStagingError]) {
        stagingFailures = failures
    }

    /// Holds each staging inside its slot, before any byte lands, until let go.
    /// A held one that is cancelled ends as cancelled, as `HeelerSSHTransport`'s does.
    package func holdStages(_ holds: Bool) {
        holdsStages = holds
    }

    package func stageImage(
        _ image: PreparedImage,
        progress: @escaping @Sendable (AttachmentStageProgress) async -> Void
    ) async throws -> StagedImage {
        try StagedImage(
            path: try await stage(image.fileURL, named: "image.\(image.format.fileExtension)", progress: progress))
    }

    package func stageFile(
        _ file: PreparedFile,
        progress: @escaping @Sendable (AttachmentStageProgress) async -> Void
    ) async throws -> StagedFile {
        try StagedFile(path: try await stage(file.fileURL, named: file.remoteFilename, progress: progress))
    }

    package func placeHeelersExtension(_ contents: Data, inFolder folder: String) async throws {
        log.append("place extension \(folder)")
        guard isConnected else { throw TransportError.sshUnreachable(detail: "closed") }
        placedExtensions.append((folder, contents))
    }

    /// One staging, under an ordinary session slot as `HeelerSSHTransport`'s is.
    private func stage(
        _ source: URL, named name: String, progress: @escaping @Sendable (AttachmentStageProgress) async -> Void
    ) async throws -> String {
        log.append("stage \(name)")
        guard let admission else { return try await write(source, named: name, progress: progress) }
        return try await admission.withChannel(.ordinarySession) {
            try await self.write(source, named: name, progress: progress)
        }
    }

    private func write(
        _ source: URL, named name: String, progress: @escaping @Sendable (AttachmentStageProgress) async -> Void
    ) async throws -> String {
        stagesEntered += 1
        do {
            while holdsStages { try await Task.sleep(for: .milliseconds(5)) }
        } catch {
            throw AttachmentStagingError.cancelled
        }
        if !stagingFailures.isEmpty { throw stagingFailures.removeFirst() }
        let contents = try Data(contentsOf: source)
        await progress(AttachmentStageProgress(transferredBytes: 0, totalBytes: Int64(contents.count)))
        let path = "/tmp/heeler.lab\(stagedFiles.count)/stage-\(stagedFiles.count)/\(name)"
        stagedFiles.append((path, contents))
        await progress(AttachmentStageProgress(transferredBytes: Int64(contents.count), totalBytes: Int64(contents.count)))
        return path
    }

    package func close() async throws {
        log.append("close")
        isConnected = false
        guard closingClosesChannels else { return }
        for channel in opened { try? await channel.close(timeout: .zero) }
    }

    private func next(from queue: inout [Channel]) throws -> Channel {
        guard !queue.isEmpty else { throw TransportError.channelFailed(detail: "No channel scripted") }
        return queue.removeFirst()
    }

    private func serve(_ channel: Channel, at socketPath: String) async throws -> any HeelerSSHAPIChannel {
        switch channel {
        case .server(let server, let welcome):
            servers.append(server)
            if let welcome { Task { await server.handshake(welcome) } }
            opened.append(server.channel)
            return server.channel
        case .endpoint(let endpoint):
            let channel = await endpoint.connect()
            opened.append(channel)
            return channel
        case .refused:
            throw TransportError.streamLocalOpenFailed(path: socketPath)
        case .endsAtOnce:
            return EndedChannel()
        case .fails(let error):
            throw error
        }
    }

    /// The nonce a script's begin marker carries.
    private static func nonce(in script: String, before marker: String) -> String? {
        guard let marker = script.range(of: marker) else { return nil }
        let head = script[..<marker.lowerBound]
        guard let quote = head.lastIndex(of: "'") else { return nil }
        return String(head[head.index(after: quote)...])
    }
}

/// A channel that ends before anything arrives.
private struct EndedChannel: HeelerSSHAPIChannel {
    package func write(_ data: Data, timeout: Duration) async throws {}
    package func read(maximumBytes: Int, timeout: Duration) async throws -> Data? { nil }
    package func close(timeout: Duration) async throws {}
}
