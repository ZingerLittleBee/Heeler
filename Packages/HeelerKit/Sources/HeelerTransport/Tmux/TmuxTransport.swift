import Foundation
import Synchronization
import HeelerCore

/// What a tmux Host's server answered: which run of it, and the tmux that asked.
package struct TmuxServerStatus: Equatable, Sendable {
    package let instance: TmuxServerInstance
    /// The version of the tmux at `paths.executable`, as it names itself.
    package let version: String
    /// The paths that reached the server, for every later command.
    package let paths: TmuxPaths

    package init(
        instance: TmuxServerInstance,
        version: String,
        paths: TmuxPaths
    ) {
        self.instance = instance
        self.version = version
        self.paths = paths
    }
}

/// The paths, kernel and shell a probe last read. Paths stay the stored ones
/// until a login shell resolves others. `shell` is that probe's `$SHELL`.
package struct TmuxHostFacts: Equatable, Sendable {
    package var paths: TmuxPaths?
    package var kernel: String?
    package var shell: String?

    package init(
        paths: TmuxPaths? = nil,
        kernel: String? = nil,
        shell: String? = nil
    ) {
        self.paths = paths
        self.kernel = kernel
        self.shell = shell
    }
}

package struct TmuxInventoryBootstrap: Sendable {
    package let server: TmuxServerStatus
    package let initialInventory: TmuxInventory
    package let events: AsyncThrowingStream<TmuxInventoryLoop.Event, any Error>

    package init(
        server: TmuxServerStatus,
        initialInventory: TmuxInventory,
        events: AsyncThrowingStream<TmuxInventoryLoop.Event, any Error>
    ) {
        self.server = server
        self.initialInventory = initialInventory
        self.events = events
    }
}

package struct TmuxChatSendHandle: Sendable {
    package let tmuxSend: TmuxAttachSend
    package let wasWarm: Bool
    package let release: @Sendable () async -> Void

    package init(
        tmuxSend: TmuxAttachSend,
        wasWarm: Bool,
        release: @escaping @Sendable () async -> Void
    ) {
        self.tmuxSend = tmuxSend
        self.wasWarm = wasWarm
        self.release = release
    }
}

package struct TmuxCapturedPaneScreen: Equatable, Sendable {
    package let instance: TmuxServerInstance
    package let text: String

    package init(
        instance: TmuxServerInstance,
        text: String
    ) {
        self.instance = instance
        self.text = text
    }
}

/// What a tmux Host offers the app, beside and never through the Herdr TUI
/// `Transport` or `HerdrCoreTransport` (ADR 0044). Connecting never starts a
/// server. Linux New Workspace is the one launch that does, and only through
/// the user's login shell (`TmuxLaunch`). A Host with none running reads as
/// `TransportError.tmuxServerNotRunning`.
package protocol TmuxTransport: HostHelperConnection {
    /// The route that won the dial; nil when there was only ever one way in.
    nonisolated var routeID: UUID? { get }

    /// The Host's exec and SFTP services, on the same SSH connection.
    nonisolated var hostServices: any HostServices { get }

    /// This connection's exec and SFTP, for the Host Helper, which works with
    /// or without a running tmux server (ADRs 0033 and 0046).
    nonisolated var hostHelperHost: any HostHelperHost { get }

    /// Whether the SSH connection is up, whatever became of the server.
    var isConnected: Bool { get async }

    /// Asks the Host's tmux server which run of it answers. The stored paths
    /// are asked first, with no shell startup file in between. Once they stop
    /// answering, the login shell resolves both again, once until they answer
    /// again, and what it finds is asked instead. Throws `.tmuxNotInstalled`,
    /// `.tmuxUpdateRequired` or `.tmuxServerNotRunning` for a Host with no
    /// server to reach.
    func status() async throws -> TmuxServerStatus

    /// The paths the login shell resolved on this connection, for the Host to
    /// store. Nil while the paths it was given still stand.
    func resolvedPaths() async -> TmuxPaths?

    /// Kernel and shell from the last probe, with the paths later commands use.
    /// Kept when the server is down, so Linux New Workspace can still start one.
    func hostFacts() async -> TmuxHostFacts

    /// Adopts paths the catalog updated outside this connection, as Host detail's
    /// checks do, while no server has answered on this connection yet.
    func adoptStoredPaths(_ storedPaths: TmuxPaths?) async

    /// One bounded exec of a script `TmuxLaunch` or agent discovery built.
    /// `throughLoginShell` is the Linux server start, which waits for the
    /// shell's startup files. The script already says how it runs.
    func runTmuxScript(_ script: Data, throughLoginShell: Bool) async throws -> GitExecResult

    /// Follows the server's inventory in one long exec (ADR 0045), with the
    /// paths the last `status()` answered on: every pane the server lists at
    /// once, then again each time something changed. The stream ends when the
    /// server stops answering, and throws when the exec fails or goes silent.
    /// Letting go of the stream closes the exec.
    func inventory() async throws -> AsyncThrowingStream<TmuxInventoryLoop.Event, any Error>

    func bootstrapStoredInventory() async throws -> TmuxInventoryBootstrap?

    /// Opens an Attach on `pane` of the server the last `status()` answered
    /// (ADR 0045): a session of Heeler's own holding the Pane's window, with
    /// one control client attached to it, and the Pane's first paint. It holds
    /// one of the connection's attach slots (ADR 0017) until it ends.
    func attachPane(_ pane: String, request: TerminalAttachRequest) async throws -> TerminalAttachSession

    /// Reads one Pane's current status and the process leading its terminal's
    /// foreground process group, in one bounded exec (ADR 0045).
    func readPaneForeground(_ pane: String) async throws -> TmuxPaneForeground

    func capturePaneScreen(_ pane: String, keepingTo instance: String?) async throws -> TmuxCapturedPaneScreen?

    func openChatSend(for pane: String, keepingTo instance: String?) async throws -> TmuxChatSendHandle?

    func settleChatControlClient(sleep: @escaping TmuxAttachSend.Sleep) async -> TmuxSendWriteOutcome

    nonisolated var lastAttachActivity: ContinuousClock.Instant? { get }

    func close() async throws

    /// Tears down an unresponsive or superseded connection without waiting
    /// for graceful protocol shutdown over a dead link.
    func abandon() async
}

extension TmuxTransport {
    package nonisolated var lastAttachActivity: ContinuousClock.Instant? { nil }

    package func bootstrapStoredInventory() async throws -> TmuxInventoryBootstrap? {
        nil
    }

    package func capturePaneScreen(_ pane: String, keepingTo instance: String?) async throws -> TmuxCapturedPaneScreen? {
        nil
    }

    package func openChatSend(for pane: String, keepingTo instance: String?) async throws -> TmuxChatSendHandle? {
        nil
    }

    package func settleChatControlClient(sleep: @escaping TmuxAttachSend.Sleep) async -> TmuxSendWriteOutcome {
        .left
    }

    package func abandon() async {
        try? await close()
    }
}

/// The parts of an SSH connection a tmux transport uses. Real SSH is
/// `HeelerSSHTransport`; tests script the exec.
package protocol TmuxHostConnection: HostServices, HostHelperHost {
    nonisolated var routeID: UUID? { get }
    nonisolated var supportsStoredInventoryBootstrap: Bool { get }

    var isConnected: Bool { get async }

    /// Runs a `TmuxProbe` script in one bounded exec, with room for the login
    /// shell's startup files when the script goes through it.
    func runTmuxProbe(_ script: Data, throughLoginShell: Bool) async throws -> GitExecResult

    /// Runs one command script the same way. `throughLoginShell` only lengthens
    /// the deadline: `TmuxLaunch` has already wrapped a Linux server start.
    func runTmuxCommand(_ script: Data, throughLoginShell: Bool) async throws -> GitExecResult

    /// Runs a `TmuxPaneForeground` script in one bounded exec.
    func runTmuxForeground(_ script: Data) async throws -> GitExecResult

    /// Opens one long exec of a `TmuxInventoryLoop` script, which runs until
    /// the channel is closed or its server stops answering. The exec holds one
    /// of the connection's four ordinary SSH sessions (ADR 0017) until then.
    func openTmuxInventoryLoop(_ script: Data) async throws -> any WindowsTerminalExecChannel

    /// Opens one long exec of a `TmuxAttachScript` script, whose control-mode
    /// client reads the exec's input after the script. It holds one of the
    /// connection's attach slots (ADR 0017) until the channel is closed. Reads
    /// and writes throw `TransportError`.
    func openTmuxControlClient(_ script: Data) async throws -> any WindowsTerminalExecChannel

    func close() async throws

    func abandon() async
}

extension TmuxHostConnection {
    package nonisolated var supportsStoredInventoryBootstrap: Bool { false }

    package func abandon() async {
        try? await close()
    }
}

/// tmux over SSH exec: its command-line client and nothing else (ADR 0044).
package actor TmuxSSHTransport: TmuxTransport {
    package nonisolated let routeID: UUID?
    package nonisolated var hostServices: any HostServices { connection }
    package nonisolated var hostHelperHost: any HostHelperHost { connection }
    private nonisolated let connection: any TmuxHostConnection
    private nonisolated let attachActivityBox = Mutex<ContinuousClock.Instant?>(nil)
    package nonisolated var lastAttachActivity: ContinuousClock.Instant? { attachActivityBox.withLock { $0 } }
    private let socketName: String
    private let nonce: @Sendable () -> String
    private let nextAttachSession: @Sendable () -> String
    private let loopSilenceLimit: Duration
    private let attachStartLimit: Duration
    /// The paths every command runs with: the Host's stored ones, until the
    /// login shell resolves others.
    private var paths: TmuxPaths?
    private var resolved: TmuxPaths?
    /// `uname -s` and `$SHELL` from the last probe that parsed, kept when the
    /// server is not running so a launch can still decide.
    private var kernel: String?
    private var shell: String?
    /// Whether the login shell resolved the paths since they last answered.
    /// Asking it again would get the same answer, at the cost of its startup
    /// files on every poll of a Host whose server is simply not running.
    private var resolvedSinceLastAnswer = false
    private var chatControlClient: TmuxChatControlClient?
    private var closed = false

    package init(
        connection: any TmuxHostConnection,
        socketName: String,
        storedPaths: TmuxPaths?,
        nonce: @escaping @Sendable () -> String = { UUID().uuidString },
        nextAttachSession: @escaping @Sendable () -> String = {
            TmuxAttachScript.sessionPrefix + String(format: "%08x", UInt32.random(in: .min ... .max))
        },
        loopSilenceLimit: Duration = TmuxInventoryLoop.silenceLimit,
        attachStartLimit: Duration = .seconds(15)
    ) {
        routeID = connection.routeID
        self.connection = connection
        self.socketName = TmuxSocketName.normalized(socketName)
        self.nonce = nonce
        self.nextAttachSession = nextAttachSession
        self.loopSilenceLimit = loopSilenceLimit
        self.attachStartLimit = attachStartLimit
        // Paths resolved for another socket name say nothing of this one.
        paths = storedPaths.flatMap { $0.serves(socketName: socketName) ? $0 : nil }
    }

    package var isConnected: Bool {
        get async {
            guard !closed else { return false }
            return await connection.isConnected
        }
    }

    private func requireOpen() throws {
        guard !closed else {
            throw TransportError.sshUnreachable(detail: String(localized: "The SSH connection is closed."))
        }
    }

    package func resolvedPaths() -> TmuxPaths? {
        resolved
    }

    package func hostFacts() -> TmuxHostFacts {
        TmuxHostFacts(paths: paths, kernel: kernel, shell: shell)
    }

    package func adoptStoredPaths(_ storedPaths: TmuxPaths?) {
        let valid = storedPaths.flatMap { $0.serves(socketName: socketName) ? $0 : nil }
        guard valid != paths else { return }
        paths = valid
        resolved = nil
        resolvedSinceLastAnswer = false
    }

    package func runTmuxScript(_ script: Data, throughLoginShell: Bool) async throws -> GitExecResult {
        try requireOpen()
        return try await connection.runTmuxCommand(script, throughLoginShell: throughLoginShell)
    }

    package func status() async throws -> TmuxServerStatus {
        try requireOpen()
        var storedAnswer: TmuxProbe.Report?
        if let paths {
            let report = try await probe(.stored(executable: paths.executable, socket: paths.socket))
            if let status = Self.status(in: report, paths: paths) {
                resolvedSinceLastAnswer = false
                return status
            }
            storedAnswer = report
        }
        // A stopped server is polled with the paths in hand. A tmux that is no
        // longer there, or no longer usable, is looked up again.
        guard let storedAnswer, resolvedSinceLastAnswer, case .usable = storedAnswer.installation else {
            return try await resolve()
        }
        throw Self.failure(in: storedAnswer, socketName: socketName)
    }

    /// The login shell's answer, which replaces the paths whatever it says of
    /// the server: a tmux that moved is where the next command must look.
    private func resolve() async throws -> TmuxServerStatus {
        let report = try await probe(.resolve(socketName: socketName))
        resolvedSinceLastAnswer = true
        guard case .usable(let executable, _) = report.installation else {
            throw Self.failure(in: report, socketName: socketName)
        }
        guard let socket = report.socketPath(named: socketName),
            let found = TmuxPaths(executable: executable, socket: socket)
        else {
            throw TransportError.malformedResponse(
                String(localized: "Tmux: The Host's Tmux or its socket is at a path Heeler cannot use."))
        }
        if found != paths {
            paths = found
            resolved = found
        }
        guard let status = Self.status(in: report, paths: found) else {
            throw Self.failure(in: report, socketName: socketName)
        }
        resolvedSinceLastAnswer = false
        return status
    }

    private static func status(in report: TmuxProbe.Report, paths: TmuxPaths) -> TmuxServerStatus? {
        guard case .usable(_, let version) = report.installation, let instance = report.server else { return nil }
        return TmuxServerStatus(instance: instance, version: version, paths: paths)
    }

    private static func failure(in report: TmuxProbe.Report, socketName: String) -> TransportError {
        switch report.installation {
        case .notInstalled: .tmuxNotInstalled
        case .updateRequired(let version): .tmuxUpdateRequired(version: version)
        case .usable: .tmuxServerNotRunning(socketName: socketName)
        }
    }

    private func probe(_ request: TmuxProbe.Request) async throws -> TmuxProbe.Report {
        try requireOpen()
        let nonce = nonce()
        let result = try await connection.runTmuxProbe(
            Data(TmuxProbe.script(request, nonce: nonce).utf8),
            throughLoginShell: request.runsThroughLoginShell)
        guard result.exitStatus == 0 else {
            throw TransportError.malformedResponse(
                String(localized: "Tmux: The probe exited with status \(result.exitStatus)."))
        }
        let report: TmuxProbe.Report
        do {
            report = try TmuxProbe.parse(stdout: result.stdout, nonce: nonce)
        } catch {
            throw TransportError.malformedResponse(String(localized: "Tmux: The probe's output is unreadable."))
        }
        if let kernel = report.kernel { self.kernel = kernel }
        if let shell = report.shell { self.shell = shell }
        return report
    }

    // MARK: Inventory

    package func bootstrapStoredInventory() async throws -> TmuxInventoryBootstrap? {
        try requireOpen()
        guard connection.supportsStoredInventoryBootstrap, let paths else { return nil }
        let nonce = nonce()
        let script = TmuxInventoryLoop.script(
            executable: paths.executable, socket: paths.socket, nonce: nonce, includeHeader: true)
        let channel = try await connection.openTmuxInventoryLoop(Data(script.utf8))
        guard !closed else {
            try? await channel.close(timeout: Self.closeTimeout)
            throw TransportError.sshUnreachable(detail: String(localized: "The SSH connection is closed."))
        }
        var reader = TmuxInventoryLoop.Reader(nonce: nonce)
        let deadline = ContinuousClock.now.advanced(by: Self.bootstrapTimeout)
        do {
            while !Task.isCancelled {
                let remaining = ContinuousClock.now.duration(to: deadline)
                guard remaining > .zero else {
                    try? await channel.close(timeout: Self.closeTimeout)
                    return nil
                }
                guard let bytes = try await channel.read(maximumBytes: 64 * 1024, timeout: remaining) else {
                    try? await channel.close(timeout: Self.closeTimeout)
                    return nil
                }
                let events = reader.read(bytes)
                for (index, event) in events.enumerated() {
                    switch event {
                    case .inventory(let inventory):
                        guard let versionLine = reader.header.versionLine,
                            let version = TmuxVersion(versionLine: versionLine),
                            version.isSupported,
                            let instance = inventory.instance
                        else {
                            try? await channel.close(timeout: Self.closeTimeout)
                            return nil
                        }
                        if let kernel = reader.header.kernel { self.kernel = kernel }
                        if let shell = reader.header.shell { self.shell = shell }
                        resolvedSinceLastAnswer = false
                        let server = TmuxServerStatus(
                            instance: instance, version: version.text, paths: paths)
                        let trailing = Array(events.dropFirst(index + 1))
                        let stream = Self.inventories(
                            from: channel,
                            reader: reader,
                            initialEvents: trailing,
                            silenceLimit: loopSilenceLimit)
                        return TmuxInventoryBootstrap(
                            server: server,
                            initialInventory: inventory,
                            events: stream)
                    case .alive:
                        continue
                    case .gone:
                        try? await channel.close(timeout: Self.closeTimeout)
                        return nil
                    }
                }
            }
            try? await channel.close(timeout: Self.closeTimeout)
            return nil
        } catch {
            try? await channel.close(timeout: Self.closeTimeout)
            return nil
        }
    }

    package func inventory() async throws -> AsyncThrowingStream<TmuxInventoryLoop.Event, any Error> {
        try requireOpen()
        guard let paths else { throw TransportError.tmuxServerNotRunning(socketName: socketName) }
        let nonce = nonce()
        let script = TmuxInventoryLoop.script(executable: paths.executable, socket: paths.socket, nonce: nonce)
        let channel = try await connection.openTmuxInventoryLoop(Data(script.utf8))
        guard !closed else {
            try? await channel.close(timeout: Self.closeTimeout)
            throw TransportError.sshUnreachable(detail: String(localized: "The SSH connection is closed."))
        }
        return Self.inventories(
            from: channel,
            reader: TmuxInventoryLoop.Reader(nonce: nonce),
            initialEvents: [],
            silenceLimit: loopSilenceLimit)
    }

    private static func inventories(
        from channel: any WindowsTerminalExecChannel,
        reader initialReader: TmuxInventoryLoop.Reader,
        initialEvents: [TmuxInventoryLoop.Event],
        silenceLimit: Duration
    ) -> AsyncThrowingStream<TmuxInventoryLoop.Event, any Error> {
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: TmuxInventoryLoop.Event.self)
        let reading = Task {
            var reader = initialReader
            var failure: (any Error)?
            var endedByGone = false
            for event in initialEvents {
                switch event {
                case .inventory, .alive: continuation.yield(event)
                case .gone: endedByGone = true
                }
                if endedByGone { break }
            }
            if !endedByGone {
                do {
                    loop: while !Task.isCancelled {
                        guard let bytes = try await channel.read(maximumBytes: 64 * 1024, timeout: silenceLimit)
                        else { break }
                        for event in reader.read(bytes) {
                            switch event {
                            case .inventory, .alive: continuation.yield(event)
                            case .gone: break loop
                            }
                        }
                    }
                } catch {
                    failure = error
                }
            }
            try? await channel.close(timeout: closeTimeout)
            continuation.finish(throwing: failure)
        }
        continuation.onTermination = { _ in
            reading.cancel()
            Task { try? await channel.close(timeout: closeTimeout) }
        }
        return stream
    }

    private static let closeTimeout = Duration.seconds(2)
    private static let bootstrapTimeout = Duration.seconds(10)

    // MARK: Attach

    /// Seconds a client may fall behind before tmux pauses the Pane for it,
    /// which a new first paint then resumes (ADR 0045).
    package static let pauseAfter = 10

    package func attachPane(_ pane: String, request: TerminalAttachRequest) async throws -> TerminalAttachSession {
        try requireOpen()
        guard let paths else { throw TransportError.tmuxServerNotRunning(socketName: socketName) }
        let session = nextAttachSession()
        guard
            let script = TmuxAttachScript.script(
                paths: paths, session: session, pane: pane, pauseAfter: Self.pauseAfter)
        else { throw TransportError.tmuxPaneGone }
        let channel = try await connection.openTmuxControlClient(Data(script.utf8))
        guard !closed else {
            try? await channel.close(timeout: Self.closeTimeout)
            throw TransportError.sshUnreachable(detail: String(localized: "The SSH connection is closed."))
        }
        return try await TmuxPaneAttach.open(
            channel: channel, session: session, pane: pane, request: request, startLimit: attachStartLimit,
            onActivity: { [weak self] in self?.attachActivityBox.withLock { $0 = .now } })
    }

    package func readPaneForeground(_ pane: String) async throws -> TmuxPaneForeground {
        try requireOpen()
        guard let paths else { throw TransportError.tmuxServerNotRunning(socketName: socketName) }
        let nonce = nonce()
        guard
            let script = TmuxPaneForeground.script(
                executable: paths.executable, socket: paths.socket, pane: pane, nonce: nonce)
        else { throw TransportError.tmuxPaneGone }
        let result = try await connection.runTmuxForeground(Data(script.utf8))
        guard result.exitStatus == 0,
            let reading = TmuxPaneForeground.parse(stdout: result.stdout, pane: pane, nonce: nonce)
        else {
            throw TransportError.malformedResponse(
                String(localized: "Tmux: The Pane's foreground could not be read."))
        }
        return reading
    }

    package func capturePaneScreen(_ pane: String, keepingTo instance: String?) async throws -> TmuxCapturedPaneScreen? {
        try requireOpen()
        guard let paths else { throw TransportError.tmuxServerNotRunning(socketName: socketName) }
        return try await chatClient().capturePaneScreen(pane: pane, paths: paths, expectedInstance: instance)
    }

    package func openChatSend(for pane: String, keepingTo instance: String?) async throws -> TmuxChatSendHandle? {
        try requireOpen()
        guard let paths else { throw TransportError.tmuxServerNotRunning(socketName: socketName) }
        return try await chatClient().openChatSend(pane: pane, paths: paths, expectedInstance: instance)
    }

    package func settleChatControlClient(sleep: @escaping TmuxAttachSend.Sleep) async -> TmuxSendWriteOutcome {
        guard !closed, let chatControlClient else { return .left }
        return await chatControlClient.settle(sleep: sleep)
    }

    private func chatClient() -> TmuxChatControlClient {
        if let existing = chatControlClient { return existing }
        let created = TmuxChatControlClient(
            connection: connection,
            nextAttachSession: nextAttachSession,
            startLimit: attachStartLimit,
            onActivity: { [weak self] in self?.attachActivityBox.withLock { $0 = .now } })
        chatControlClient = created
        return created
    }

    package func close() async throws {
        guard !closed else { return }
        closed = true
        if let chatControlClient {
            self.chatControlClient = nil
            await chatControlClient.close()
        }
        try await connection.close()
    }

    package func abandon() async {
        guard !closed else { return }
        closed = true
        if let chatControlClient {
            self.chatControlClient = nil
            await chatControlClient.abandon()
        }
        await connection.abandon()
    }
}
