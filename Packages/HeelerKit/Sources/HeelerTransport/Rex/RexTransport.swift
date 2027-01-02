import Foundation
import HeelerSSH
import HeelerCore
import HeelerChatCore

/// A connected Rex Host (ADR 0049): one SSH connection, and on it a control
/// link to the Rex server's socket. Everything Heeler asks of the server goes
/// over the control link, except terminal data, which takes a data link on a
/// channel of its own to the same socket.
package protocol RexTransport: Sendable {
    /// The route that won the dial; nil when there was only ever one way in.
    nonisolated var routeID: UUID? { get }

    /// The socket this transport reached.
    nonisolated var socket: RexSocket? { get }

    /// The socket connecting looked up because the Host stored none, for the
    /// Host to keep. Nil when the stored one was used.
    nonisolated var foundSocket: RexSocket? { get }

    /// The kernel the lookup for `foundSocket` printed, as `uname -s` names
    /// it, for the Host to keep. Nil when the stored socket was used.
    nonisolated var foundKernel: String? { get }

    /// Whether the SSH connection is up, whatever became of the server.
    var isConnected: Bool { get async }

    /// The control link: the one opened by connecting, or by the last
    /// `reconnectControl`.
    var control: RexControlLink { get async }

    /// Replaces the control link with a new one on a fresh channel. Resuming,
    /// it drops the old link without a close frame, so the server keeps its
    /// client for a while, and the new hello carries the old link's reconnect
    /// token; the new link's `resumed` says whether the server took the client
    /// back. Otherwise it closes the old link and says a plain hello. Either
    /// way, events sent in between are lost, so inventory needs a fresh read.
    /// Throws `TransportError`.
    func reconnectControl(resuming: Bool) async throws -> RexControlLink

    /// Opens one more channel to the same socket, for a data link, under one
    /// of the connection's attach slots until it closes. Throws `TransportError`.
    func openDataChannel() async throws -> any HeelerSSHAPIChannel

    func sessionsListed(_ sessionIDs: [String]) async

    /// What Chat reads of the Host on this same SSH connection, and nothing
    /// else of it.
    nonisolated var reads: any RexHostReads { get }

    nonisolated var amp: (any AmpChatHost)? { get }

    /// The staging of a file or image the user attaches, on this same SSH
    /// connection, and nothing else of it.
    nonisolated var staging: any RexHostStaging { get }

    /// The placing of Heeler's extension for Pi and Oh My Pi, when the user
    /// asks for it from Chat, on this same SSH connection, and nothing else
    /// of it.
    nonisolated var extensionPlacing: any RexHostExtensionPlacing { get }

    /// The gh runs of the GitHub tab, on this same SSH connection, and
    /// nothing else of it (ADR 0065).
    nonisolated var gitHub: any GitHubHostCLI { get }

    /// POSIX project operations provided by the SSH account. A socket-only connection has none.
    nonisolated var projects: (any RexHostProjects)? { get }

    nonisolated var hostServices: (any HostServices)? { get }

    nonisolated var hostHelperHost: (any HostHelperHost)? { get }

    /// New Terminal's home directory and Browse Directory, on this same SSH
    /// connection, and nothing else of it.
    nonisolated var browsing: any RexHostBrowsing { get }

    /// Closes the control link with a close frame, so the server forgets this
    /// client at once, then the SSH connection and every channel on it.
    func close() async

    /// Tears down an unresponsive or superseded connection without waiting
    /// for graceful protocol shutdown over a dead link.
    func abandon() async
}

extension RexTransport {
    package nonisolated var amp: (any AmpChatHost)? { nil }
    package nonisolated var projects: (any RexHostProjects)? { nil }
    package nonisolated var hostServices: (any HostServices)? { nil }
    package nonisolated var hostHelperHost: (any HostHelperHost)? { nil }

    package nonisolated var hostHelperConnection: (any HostHelperConnection)? {
        guard let hostServices, let hostHelperHost else { return nil }
        return RexHostHelperConnection(transport: self, hostServices: hostServices, hostHelperHost: hostHelperHost)
    }

    package func abandon() async {
        await close()
    }

    package func sessionsListed(_ sessionIDs: [String]) async {}
}

package struct RexHostHelperConnection: HostHelperConnection {
    package let transport: any RexTransport
    package let hostServices: any HostServices
    package let hostHelperHost: any HostHelperHost

    package func close() async throws {
        await transport.close()
    }
}

/// What Chat may read of a Rex Host over its SSH connection, as it reads a
/// tmux Host's (ADR 0034): a file's status, a directory's listing, a range of
/// a file, the home directory, the facts of a terminal's processes, and the
/// Host's recent conversations for Resume Conversation (ADR 0070). None of it
/// writes, and no write, other exec or channel is reachable from it.
///
/// Every read takes one of the connection's ordinary session slots, as on any
/// Host: a held SFTP channel for files, one exec for the home directory per
/// connection, one bounded exec for each process read (12 s, with an 8 s
/// watchdog on the Host), and one for each conversation scan (30 s, with a
/// 20 s watchdog). The control link holds the events slot and
/// each data link an attach slot, which reads never take, so a slow read
/// waits on other reads and on stagings (`RexHostStaging`) only. Rex's links
/// are direct-streamlocal channels, which sshd's `MaxSessions` does not
/// count (rex-compatibility.md).
package protocol RexHostReads: HostFileHeadAndTailReading, OpenCodeReading, GrokStoreReading, DroidForegroundReading, DevinChatReading {
    /// A range of a session file, on the SFTP channel Chat keeps open.
    func readFileSlice(_ range: RemoteFileRange) async throws -> RemoteFileSlice
    func readHostFileRange(_ range: RemoteFileRange) async throws -> RemoteFileSlice
    func fileStatus(atPath path: String) async throws -> RemoteFileStatus?
    func listFiles(_ request: RemoteFileListingRequest) async throws -> RemoteFileListing?
    func hostHomeDirectory() async throws -> String
    /// One bounded exec of `HostProcessReader`'s script.
    func readProcesses(_ request: HostProcessReader.Request) async throws -> [String: HostProcessReader.Facts]
    func scanConversations(_ request: HostConversationScan.Request) async throws -> HostConversationScan.Listing
    func skimTranscript(_ request: HostTranscriptSkim.Request) async throws -> HostTranscriptSkim.Page
    func scanSwarm(_ request: HostSwarmScan.Request) async throws -> HostSwarmScan.Page
    func scanCommands(_ request: HostCommandScan.Request) async throws -> HostCommandScan.Answer
}

extension RexHostReads {
    package func scanConversations(_ request: HostConversationScan.Request) async throws -> HostConversationScan.Listing {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Resume Conversation"))
    }

    package func skimTranscript(_ request: HostTranscriptSkim.Request) async throws -> HostTranscriptSkim.Page {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Chat"))
    }

    package func scanSwarm(_ request: HostSwarmScan.Request) async throws -> HostSwarmScan.Page {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Chat"))
    }

    package func scanCommands(_ request: HostCommandScan.Request) async throws -> HostCommandScan.Answer {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Chat"))
    }
}

/// One of the two writes Heeler makes on a Rex Host (ADR 0056): a file or
/// image the user attaches to a message, staged as on every other Server Kind
/// (ADRs 0005 and 0006). One exec makes a private directory under the
/// account's temporary directory, and one SFTP channel writes the file into
/// it as a part file it renames, with progress, cancellation and the removal
/// of a part file left by a failed transfer. Nothing else is reachable from
/// it: no read of the Host's files, no other exec, and no path but the ones
/// it makes.
///
/// The exec and then the SFTP channel each take one of the connection's
/// ordinary session slots, one at a time, at normal priority, so Chat's file
/// and process reads, which ask at interactive priority, take the next free
/// slot ahead of a waiting staging, and a slow upload holds one slot of four
/// while its bytes go. The control link's events slot and the data links' attach
/// slots are never asked for, so no staging holds up inventory, events,
/// typing or an open terminal.
package protocol RexHostStaging: Sendable {
    func stageImage(
        _ image: PreparedImage,
        progress: @escaping @Sendable (AttachmentStageProgress) async -> Void
    ) async throws -> StagedImage

    func stageFile(
        _ file: PreparedFile,
        progress: @escaping @Sendable (AttachmentStageProgress) async -> Void
    ) async throws -> StagedFile
}

/// The other write Heeler makes on a Rex Host, and only when the user asks for
/// it from a Pi or Oh My Pi Agent's Chat (ADR 0056): Heeler's own extension,
/// the one file a Host Helper brings on other Server Kinds (ADR 0033), into
/// the folder that Agent loads its extensions from. Over SFTP it makes that
/// one folder when the Agent's directory has none, then writes the file as a
/// 0600 temporary file it renames into place. Nothing else is reachable from
/// it: no other file name, no exec, and no read of the Host's files.
package protocol RexHostExtensionPlacing: DroidChatHookHost, HarnessConfigFileAccess {
    /// `folder` is an `extensions` folder by its absolute path; any other is
    /// refused before anything is written.
    func placeHeelersExtension(_ contents: Data, inFolder folder: String) async throws

    func runOpenCodeVersionScript(_ script: Data) async throws -> GitExecResult

    func runOpenCodeVersionCommand(_ command: String) async throws -> GitExecResult
}

extension RexHostExtensionPlacing {
    package func readHostFileRange(_ range: RemoteFileRange) async throws -> RemoteFileSlice {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Editing Host files"))
    }

    package func replaceHostTextFile(path: String, expected: Data?, contents: Data?) async throws {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Editing Host files"))
    }

    package func createHostFolder(path: String) async throws {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Editing Host files"))
    }

    package func removeEmptyHostFolder(path: String) async throws {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Editing Host files"))
    }

    package func runOpenCodeVersionScript(_ script: Data) async throws -> GitExecResult {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Editing Host files"))
    }

    package func runOpenCodeVersionCommand(_ command: String) async throws -> GitExecResult {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Editing Host files"))
    }
}

/// The SSH operations behind project reads, Agent discovery and Worktree creation.
package protocol RexHostProjects: HostProjectReading, HostWorktreeAccess {
    func discoverRexAgents() async throws -> HerdrCoreLaunch.InstalledAgents
    func listAgyModels() async throws -> [AgyModelCatalog.Choice]
}

extension RexHostProjects {
    package func listAgyModels() async throws -> [AgyModelCatalog.Choice] {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Antigravity models"))
    }
}

/// What a Rex Host uses of its SSH connection. `HeelerSSHTransport` is the
/// production one; tests script one.
package protocol RexHostConnection:
    ServerKindDetectionConnection, RexHostReads, RexHostStaging, RexHostExtensionPlacing, GitHubHostCLI,
    RexHostBrowsing, AmpChatHost
{
    nonisolated var projects: (any RexHostProjects)? { get }
    nonisolated var hostServices: (any HostServices)? { get }
    nonisolated var hostHelperHost: (any HostHelperHost)? { get }
    nonisolated var routeID: UUID? { get }

    var isConnected: Bool { get async }

    /// A channel to the socket under the connection's one events slot, for
    /// the control link. SSH refusing it throws `.streamLocalOpenFailed`.
    func openRexControlChannel(socketPath: String) async throws -> any HeelerSSHAPIChannel

    /// A channel to the socket under an attach slot, for a data link. SSH
    /// refusing it throws `.streamLocalOpenFailed`.
    func openRexDataChannel(socketPath: String) async throws -> any HeelerSSHAPIChannel

    /// A channel to a native Windows server for the control link: an exec of
    /// `command` (`RexWindowsDial`) under the events slot, past whatever the
    /// account's shell printed before it.
    func openRexControlExec(command: String) async throws -> any HeelerSSHAPIChannel

    /// The same exec under an attach slot, for a data link.
    func openRexDataExec(command: String) async throws -> any HeelerSSHAPIChannel

    /// Runs a `RexSocketCheck` script in one bounded exec.
    func runRexSocketCheck(_ script: Data) async throws -> GitExecResult

    func abandon() async
}

extension RexHostConnection {
    package nonisolated var projects: (any RexHostProjects)? { nil }
    package nonisolated var hostServices: (any HostServices)? { self as? any HostServices }
    package nonisolated var hostHelperHost: (any HostHelperHost)? { self as? any HostHelperHost }

    package func abandon() async {
        try? await close()
    }
}

/// A Rex Host over SSH: direct-streamlocal channels to the server's socket on
/// macOS and Linux; on native Windows, execs of Rex's stdio bridge to its
/// named pipe (`RexWindowsDial`), which start no server either. Connecting
/// starts no server.
package actor RexSSHTransport: RexTransport {
    package nonisolated let routeID: UUID?
    package nonisolated var socket: RexSocket? { reachedSocket }
    private nonisolated let reachedSocket: RexSocket
    package nonisolated let foundSocket: RexSocket?
    package nonisolated let foundKernel: String?
    private nonisolated let connection: any RexHostConnection
    private let options: RexControlLink.Options
    private let sleep: RexControlLink.Sleep
    private let nonce: @Sendable () -> String
    package private(set) var control: RexControlLink
    private var reconnecting: Task<RexControlLink, any Error>?
    private nonisolated let processReadCache = HostProcessReadCache()

    private init(
        connection: any RexHostConnection, socket: RexSocket, found: (socket: RexSocket, kernel: String?)?,
        control: RexControlLink, options: RexControlLink.Options, sleep: @escaping RexControlLink.Sleep,
        nonce: @escaping @Sendable () -> String
    ) {
        routeID = connection.routeID
        self.connection = connection
        reachedSocket = socket
        foundSocket = found?.socket
        foundKernel = found?.kernel
        self.control = control
        self.options = options
        self.sleep = sleep
        self.nonce = nonce
    }

    /// Reaches `socket`, or the socket a lookup finds when it is nil, and says
    /// hello, with `previous`'s reconnect token when there is one, so a client
    /// whose SSH connection went down can be taken back over a new one. Owns
    /// `connection` from here: when connecting fails, it is closed. Throws
    /// `TransportError`.
    package static func connect(
        over connection: any RexHostConnection,
        socket stored: RexSocket?,
        resuming previous: RexControlLink? = nil,
        options: RexControlLink.Options = RexControlLink.Options(),
        sleep: @escaping RexControlLink.Sleep = { try await Task.sleep(for: $0) },
        nonce: @escaping @Sendable () -> String = { UUID().uuidString }
    ) async throws -> RexSSHTransport {
        do {
            let socket: RexSocket
            var found: (socket: RexSocket, kernel: String?)?
            if let stored {
                socket = stored
            } else {
                let looked = try await lookUp(over: connection, nonce: nonce())
                socket = looked.socket
                found = looked
            }
            let control = try await openControl(
                over: connection, socket: socket, resuming: previous, options: options, sleep: sleep, nonce: nonce)
            return RexSSHTransport(
                connection: connection, socket: socket, found: found, control: control,
                options: options, sleep: sleep, nonce: nonce)
        } catch {
            try? await connection.close()
            throw Self.transportError(error)
        }
    }

    package var isConnected: Bool {
        get async { await connection.isConnected }
    }

    package func reconnectControl(resuming: Bool) async throws -> RexControlLink {
        if let reconnecting { return try await reconnecting.value }
        let previous = control
        let task = Task { [connection, socket = reachedSocket, options, sleep, nonce] in
            // The old link's channel holds the events slot until it closes.
            if resuming {
                await previous.disconnect()
            } else {
                await previous.close()
            }
            return try await Self.openControl(
                over: connection, socket: socket, resuming: resuming ? previous : nil, options: options, sleep: sleep,
                nonce: nonce)
        }
        reconnecting = task
        defer { reconnecting = nil }
        do {
            let link = try await task.value
            control = link
            await processReadCache.invalidateAll()
            return link
        } catch {
            throw Self.transportError(error)
        }
    }

    package func openDataChannel() async throws -> any HeelerSSHAPIChannel {
        if let command = RexWindowsDial.command(for: reachedSocket) {
            return try await connection.openRexDataExec(command: command)
        }
        do {
            return try await connection.openRexDataChannel(socketPath: reachedSocket.path)
        } catch TransportError.streamLocalOpenFailed {
            throw await Self.refusal(of: reachedSocket, over: connection, nonce: nonce())
        }
    }

    package nonisolated var reads: any RexHostReads {
        RexReadsOnly(connection: connection, processReadCache: processReadCache)
    }

    package nonisolated var amp: (any AmpChatHost)? { RexAmpOnly(connection: connection) }

    /// The connection's staging behind a type of its own, for the same reason.
    package nonisolated var staging: any RexHostStaging { RexStagingOnly(connection: connection) }

    /// And its placing of Heeler's extension, for the same reason.
    package nonisolated var extensionPlacing: any RexHostExtensionPlacing {
        RexExtensionPlacingOnly(connection: connection)
    }

    /// And its gh runs, for the same reason.
    package nonisolated var gitHub: any GitHubHostCLI { RexGitHubOnly(connection: connection) }

    /// And its home directory and directory listings, for the same reason.
    package nonisolated var projects: (any RexHostProjects)? { connection.projects }

    package nonisolated var hostServices: (any HostServices)? { connection.hostServices }

    package nonisolated var hostHelperHost: (any HostHelperHost)? { connection.hostHelperHost }

    package nonisolated var browsing: any RexHostBrowsing { RexBrowsingOnly(connection: connection) }

    package func close() async {
        await processReadCache.invalidateAll()
        await control.close()
        try? await connection.close()
    }

    package func abandon() async {
        await processReadCache.invalidateAll()
        await control.disconnect()
        await connection.abandon()
    }

    // MARK: Connecting

    /// A fresh look for the socket, as detection makes, for a Host that
    /// stores none, and the kernel the same exec printed.
    private static func lookUp(
        over connection: any RexHostConnection, nonce: String
    ) async throws -> (socket: RexSocket, kernel: String?) {
        let finding: ServerKindDetection.RexFinding
        let kernel: String?
        do {
            (finding, kernel) = try await RexProbe.look(over: connection, nonce: nonce)
        } catch TransportError.malformedResponse {
            // The probe's exec failed: as unreadable as output it cannot parse.
            throw TransportError.rexLookupFailed(
                reason: String(localized: "Heeler could not read whether Rex is on this Host."))
        }
        switch finding {
        case .socketFound(let path):
            guard let socket = RexSocket(path: path) else {
                throw TransportError.rexLookupFailed(
                    reason: String(localized: "The Rex socket found has a path Heeler cannot use."))
            }
            return (socket, kernel)
        case .notInstalled:
            throw TransportError.rexNotInstalled
        case .notRunning:
            throw TransportError.rexServerNotRunning(socketPath: nil)
        case .notUsable(let path) where RexSocket.isWindowsPipeAddress(path):
            throw TransportError.rexLookupFailed(reason: RexWindowsDial.notOnPathReason)
        case .notUsable(let path):
            throw TransportError.rexAccountRefused(socketPath: path)
        case .unsupported:
            throw TransportError.rexLookupFailed(
                reason: String(localized: "Heeler finds Rex on macOS, Linux and Windows Hosts only."))
        case .unreadable:
            throw TransportError.rexLookupFailed(
                reason: String(localized: "Heeler could not read whether Rex is on this Host."))
        }
    }

    private static func openControl(
        over connection: any RexHostConnection, socket: RexSocket, resuming previous: RexControlLink?,
        options: RexControlLink.Options, sleep: @escaping RexControlLink.Sleep, nonce: @Sendable () -> String
    ) async throws -> RexControlLink {
        if let command = RexWindowsDial.command(for: socket) {
            let channel = try await connection.openRexControlExec(command: command)
            do {
                return try await RexControlLink.open(
                    over: channel, resuming: previous, options: options, sleep: sleep)
            } catch let error as RexControlError {
                // The bridge exits before the upgrade when no server listens
                // or `rex` is not on the exec's PATH: say which, as a look can.
                switch error {
                case .upgradeFailed, .linkEnded:
                    throw await windowsRefusal(of: socket, over: connection, nonce: nonce()) ?? error
                default: throw error
                }
            }
        }
        let channel: any HeelerSSHAPIChannel
        do {
            channel = try await connection.openRexControlChannel(socketPath: socket.path)
        } catch TransportError.streamLocalOpenFailed {
            throw await refusal(of: socket, over: connection, nonce: nonce())
        }
        return try await RexControlLink.open(over: channel, resuming: previous, options: options, sleep: sleep)
    }

    /// Why a native Windows server did not answer, when a fresh look can say.
    private static func windowsRefusal(
        of socket: RexSocket, over connection: any RexHostConnection, nonce: String
    ) async -> TransportError? {
        switch try? await RexProbe.run(over: connection, nonce: nonce) {
        case .notInstalled: .rexNotInstalled
        case .notRunning: .rexServerNotRunning(socketPath: socket.path)
        case .notUsable: .rexLookupFailed(reason: RexWindowsDial.notOnPathReason)
        default: nil
        }
    }

    /// Why SSH refused the socket, as far as the Host can say.
    private static func refusal(
        of socket: RexSocket, over connection: any RexHostConnection, nonce: String
    ) async -> TransportError {
        var answer = RexSocketCheck.Answer.unknown
        if let script = RexSocketCheck.script(socketPath: socket.path, nonce: nonce),
            let result = try? await connection.runRexSocketCheck(Data(script.utf8)), result.exitStatus == 0
        {
            answer = RexSocketCheck.parse(stdout: result.stdout, nonce: nonce)
        }
        switch answer {
        case .missing, .notListening: return .rexServerNotRunning(socketPath: socket.path)
        case .listening: return .rexForwardingRefused(socketPath: socket.path)
        case .unknown: return .rexSocketUnreachable(socketPath: socket.path)
        }
    }

    private static func transportError(_ error: any Error) -> any Error {
        switch error {
        case let error as RexControlError: TransportError(rexControl: error)
        case is CancellationError: TransportError.cancelled
        default: error
        }
    }
}

private struct RexReadsOnly: RexHostReads {
    let connection: any RexHostReads
    let processReadCache: HostProcessReadCache

    package func readFileSlice(_ range: RemoteFileRange) async throws -> RemoteFileSlice {
        try await connection.readFileSlice(range)
    }

    package func readHostFileRange(_ range: RemoteFileRange) async throws -> RemoteFileSlice {
        try await connection.readHostFileRange(range)
    }

    package func readHostFileHeadAndTailResult(
        path: String,
        headBytes: Int,
        tailBytes: Int,
        expectedSize: UInt64?
    ) async throws -> RemoteFileHeadAndTailResult {
        try await connection.readHostFileHeadAndTailResult(
            path: path,
            headBytes: headBytes,
            tailBytes: tailBytes,
            expectedSize: expectedSize)
    }

    package func fileStatus(atPath path: String) async throws -> RemoteFileStatus? {
        try await connection.fileStatus(atPath: path)
    }

    package func listFiles(_ request: RemoteFileListingRequest) async throws -> RemoteFileListing? {
        try await connection.listFiles(request)
    }

    package func hostHomeDirectory() async throws -> String {
        try await connection.hostHomeDirectory()
    }

    package func queryOpenCode(_ query: OpenCodeQuery) async throws -> OpenCodeQueryResponse {
        try await connection.queryOpenCode(query)
    }

    package func queryGrokStore(_ query: GrokStoreQuery) async throws -> GrokStoreQueryResponse {
        try await connection.queryGrokStore(query)
    }

    package func queryDevin(_ query: DevinSessionQuery) async throws -> DevinSessionPage {
        try await connection.queryDevin(query)
    }

    package func foregroundDroid(pid: String, start: String, home: String, cwd: String) async throws -> DroidForegroundSession? {
        try await connection.foregroundDroid(pid: pid, start: start, home: home, cwd: cwd)
    }

    package func readProcesses(_ request: HostProcessReader.Request) async throws -> [String: HostProcessReader.Facts] {
        try await processReadCache.read(request) {
            try await connection.readProcesses(request)
        }
    }

    package func scanConversations(_ request: HostConversationScan.Request) async throws -> HostConversationScan.Listing {
        try await connection.scanConversations(request)
    }

    package func skimTranscript(_ request: HostTranscriptSkim.Request) async throws -> HostTranscriptSkim.Page {
        try await connection.skimTranscript(request)
    }

    package func scanSwarm(_ request: HostSwarmScan.Request) async throws -> HostSwarmScan.Page {
        try await connection.scanSwarm(request)
    }

    package func scanCommands(_ request: HostCommandScan.Request) async throws -> HostCommandScan.Answer {
        try await connection.scanCommands(request)
    }
}

private struct RexAmpOnly: AmpChatHost {
    package let connection: any AmpChatHost

    package func exchangeAmpChat(_ request: AmpChatRequest, record: AmpPluginRecord) async throws -> AmpChatReply {
        try await connection.exchangeAmpChat(request, record: record)
    }

    package func installAmpChatPlugin(in directory: String, replacing previous: Data?) async throws {
        try await connection.installAmpChatPlugin(in: directory, replacing: previous)
    }
}

/// A Rex Host connection's staging, and nothing else of it.
private struct RexStagingOnly: RexHostStaging {
    package let connection: any RexHostStaging

    package func stageImage(
        _ image: PreparedImage,
        progress: @escaping @Sendable (AttachmentStageProgress) async -> Void
    ) async throws -> StagedImage {
        try await connection.stageImage(image, progress: progress)
    }

    package func stageFile(
        _ file: PreparedFile,
        progress: @escaping @Sendable (AttachmentStageProgress) async -> Void
    ) async throws -> StagedFile {
        try await connection.stageFile(file, progress: progress)
    }
}

/// A Rex Host connection's placing of Heeler's extension, and nothing else of it.
private struct RexExtensionPlacingOnly: RexHostExtensionPlacing {
    package let connection: any RexHostExtensionPlacing

    package func prepareDroidChatHook(_ action: DroidChatHook.Action) async throws -> String {
        try await connection.prepareDroidChatHook(action)
    }

    package func placeHeelersExtension(_ contents: Data, inFolder folder: String) async throws {
        try await connection.placeHeelersExtension(contents, inFolder: folder)
    }

    package func readHostFileRange(_ range: RemoteFileRange) async throws -> RemoteFileSlice {
        try await connection.readHostFileRange(range)
    }

    package func replaceHostTextFile(path: String, expected: Data?, contents: Data?) async throws {
        try await connection.replaceHostTextFile(path: path, expected: expected, contents: contents)
    }

    package func createHostFolder(path: String) async throws {
        try await connection.createHostFolder(path: path)
    }

    package func removeEmptyHostFolder(path: String) async throws {
        try await connection.removeEmptyHostFolder(path: path)
    }

    package func runOpenCodeVersionScript(_ script: Data) async throws -> GitExecResult {
        try await connection.runOpenCodeVersionScript(script)
    }

    package func runOpenCodeVersionCommand(_ command: String) async throws -> GitExecResult {
        try await connection.runOpenCodeVersionCommand(command)
    }
}

/// A Rex Host connection's gh runs, and nothing else of it.
private struct RexGitHubOnly: GitHubHostCLI {
    package let connection: any GitHubHostCLI

    package func runGitHubScript(_ script: Data, isMutation: Bool) async throws -> GitExecResult {
        try await connection.runGitHubScript(script, isMutation: isMutation)
    }
}

/// What New Terminal reads of a Rex Host besides the server (ADR 0049's
/// update of 2026-11-25): the account's home directory, from the probe every
/// Host's New Terminal makes, which names a native Windows account's
/// `USERPROFILE` too, and the directories Browse Directory lists over SFTP.
/// Its one write makes a missing directory a resumed conversation ran in,
/// once the user confirms (ADR 0070).
package protocol RexHostBrowsing: Sendable {
    func remoteHomeDirectory() async throws -> String
    func listDirectories(at path: String) async throws -> RemoteDirectoryListing
    func makeDirectories(at path: String) async throws
}

extension RexHostBrowsing {
    package func makeDirectories(at path: String) async throws {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Creating directories"))
    }
}

/// A Rex Host connection's browsing, and nothing else of it.
private struct RexBrowsingOnly: RexHostBrowsing {
    package let connection: any RexHostBrowsing

    package func remoteHomeDirectory() async throws -> String {
        try await connection.remoteHomeDirectory()
    }

    package func listDirectories(at path: String) async throws -> RemoteDirectoryListing {
        try await connection.listDirectories(at: path)
    }

    package func makeDirectories(at path: String) async throws {
        try await connection.makeDirectories(at: path)
    }
}

extension TransportError {
    /// A control link's failure as the user reads it. Rex's own words in an
    /// error response pass through as they came.
    package init(rexControl error: RexControlError) {
        switch error {
        case .upgradeRefused(let status) where status == 403:
            self = .rexAccountRefused(socketPath: nil)
        case .upgradeRefused(let status):
            self = .channelFailed(detail: String(localized: "Rex refused the connection with HTTP status \(status)."))
        case .upgradeFailed:
            self = .channelFailed(detail: String(localized: "Rex did not finish opening the connection."))
        case .welcomeTimedOut, .deadlineExceeded:
            self = .timedOut
        case .unsupportedVersion(let offer):
            self = .rexUnsupportedRevision(offered: offer.newestRevision)
        case .server(let error):
            self = .rexRejected(code: error.code, message: error.message)
        case .requestTooLarge:
            self = .channelFailed(detail: String(localized: "The request was larger than Rex accepts, so it was not sent."))
        case .requestUnencodable:
            self = .channelFailed(detail: String(localized: "Heeler could not write the request to Rex."))
        case .unreadableResult:
            self = .rexAnswerUnreadable(String(localized: "Rex's answer could not be read."))
        case .linkEnded(let reason):
            self = .channelFailed(detail: Self.rexLinkEndedDetail(reason))
        }
    }

    /// Why a control link ended, where the user can tell one ending from
    /// another. Each is retried: the next link reads the Host again.
    private static func rexLinkEndedDetail(_ reason: RexControlEnding) -> String {
        switch reason {
        case .droppedByServer:
            String(localized: "Rex dropped the connection because too many events were waiting for Heeler.")
        case .messageTooBig:
            String(localized:
                "A message was too large for the connection to Rex. If this keeps happening, check the Rex version on the Host.")
        case .protocolFailure:
            String(localized:
                "Rex and Heeler did not agree on the connection's protocol. If this keeps happening, check the Rex version on the Host.")
        case .closedHere, .serverWentAway, .linkLost:
            String(localized: "The connection to Rex ended.")
        }
    }
}
