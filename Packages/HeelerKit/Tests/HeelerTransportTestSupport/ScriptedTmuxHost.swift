import Foundation

import HeelerCore
import HeelerChatCore
import HeelerTransport
#if canImport(HeelerCoreTestSupport)
import HeelerCoreTestSupport
#endif
#if canImport(HeelerChatCoreTestSupport)
import HeelerChatCoreTestSupport
#endif

/// A Host with a tmux on it, for tests of the tmux transport, detection and
/// everything above them. It answers the probe's script from what the script
/// asks: which executable, which socket, through the login shell or not.
///
/// Each server lists the panes a test gives it, and an inventory loop opened
/// on it prints them as the real script would: once, then on each change,
/// with a pane's arguments only when its command or the program its status
/// names changed. The loop speaks the script's own text (`TmuxLoopText`), so
/// the app's reader is the one under test. A `runTmuxCommand` applies
/// `new-window`, `new-session`, `rename-session`, `kill-pane`,
/// `kill-window`, `set-option`, `if-shell` and `display-message` to those panes, and a discovery script lists
/// `installedExecutables`. `show-environment -g -s` and `show-environment -t`
/// filter planted global and session entries on the Host so only `NAME` and
/// `-NAME` cross SSH, answering `-t` only when the target is a session id (`$n`).
/// The Helper's `locate` script prints the
/// Host's home and data home, a script placing Heeler's Claude Code hook files
/// writes each here-document into `hostFiles`, and the connection reads those
/// files back as SFTP would.
package actor ScriptedTmuxHost: TmuxHostConnection, ServerKindDetectionConnection {
    package static let nonce = "scripted-tmux-host-nonce"
    package static let executable = "/opt/homebrew/bin/tmux"
    package static let directory = "/private/tmp/tmux-501"
    package static let instance = TmuxServerInstance(pid: 4242, startTime: 1_794_326_988)
    package static let home = "/Users/dev"

    package static func socketPath(_ name: String = "default", in directory: String = directory) -> String {
        "\(directory)/\(name)"
    }

    package static func paths(_ name: String = "default") -> TmuxPaths {
        guard let paths = TmuxPaths(executable: executable, socket: socketPath(name)) else {
            preconditionFailure("The scripted tmux paths are valid")
        }
        return paths
    }

    package nonisolated let routeID: UUID? = nil
    private let kernel: String
    /// `$SHELL` of the probe, which a launch wraps the agent in.
    package let shell: String
    /// Programs discovery reports, in the order it prints them.
    package var installedExecutables: [String] = ["claude"]
    /// OpenCode's own version line, printed only when a test sets one.
    package var openCodeVersion: String?
    /// Each `runTmuxCommand` script, in order, including one that failed.
    package private(set) var commands: [String] = []
    private var nextProcessID = 8000
    /// Every tmux on the Host, by path, with what its `-V` prints.
    private var executables: [String: String]
    /// The tmux the login shell's `PATH` finds.
    private var loginExecutable: String?
    /// The tmux directory the login shell's `TMUX_TMPDIR` names.
    private var loginDirectory: String
    /// The servers that answer, by socket path.
    private var servers: [String: TmuxServerInstance]
    /// What each server lists, by socket path, in `list-panes -a` order. A
    /// pane's `foregroundArguments` are what the Host would read of it now.
    private var panes: [String: [TmuxInventory.Pane]] = [:]
    /// A Pane's `@heeler-ask`, beside the inventory, which does not carry it.
    private var asks: [String: [String: String]] = [:]
    /// Raw `show-environment -g` lines, by socket. A session map is that
    /// session's delta, keyed by `$n`.
    private var globalEnvironment: [String: [String]] = [:]
    private var sessionEnvironment: [String: [String: [String]]] = [:]
    /// When set, `show-environment` exits with this status and prints nothing.
    private var showEnvironmentStatus: Int32?
    private var loops: [UInt64: Loop] = [:]
    private var nextLoop: UInt64 = 0
    private var loopFailures: [TransportError] = []
    /// Each inventory loop's exec, opened and closed, in order.
    package private(set) var loopLog: [String] = []
    package private(set) var loopScripts: [String] = []
    private var failures: [TransportError] = []
    private var nextAnswers: [GitExecResult] = []
    private var foregroundFailures: [TransportError] = []
    private var nextForegroundAnswers: [GitExecResult] = []
    private var foregroundPIDs: [String: [String: Int?]] = [:]
    package private(set) var foregroundScripts: [String] = []
    private var onNextPaste: (@Sendable () async -> Void)?
    private var onNextControlClientStart: (@Sendable () async -> Void)?
    private var connected = true
    /// The Host Helper seam on the same scripted file tree, rooted at `Self.home`.
    package nonisolated let helper: ScriptedHelperHost
    package nonisolated let virtualFiles: VirtualHostFiles?
    private var refusesHookFiles = false
    private struct SeededProcess {
        package var variables: [String: String?]
        package var name: String?
        package var parent: Int?
        package var start: String = "1"
        package var argv: [String] = []
        package var openFiles: [String] = []
    }
    private var seededProcesses: [Int: SeededProcess] = [:]
    private var unavailableProcesses: Set<Int> = []
    private var allProcessesUnavailable = false
    package private(set) var processVariableReads: [String] = []
    package private(set) var processReadRequests: [HostProcessReader.Request] = []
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
        guard let ampExchange else { throw AmpChatProblem.unreachable }
        return try await ampExchange(request, record)
    }

    package func installAmpChatPlugin(in directory: String, replacing previous: Data?) async throws {
        ampInstallCalls.append((directory, previous))
        if let ampInstall {
            try await ampInstall(directory, previous)
            return
        }
        throw AmpChatProblem.unreachable
    }

    /// Everything that happened, in order.
    package private(set) var log: [String] = []
    package private(set) var scripts: [String] = []

    /// A Mac with Homebrew's tmux, and a server on each of `sockets`.
    package init(
        executable: String? = ScriptedTmuxHost.executable, version: String = "tmux 3.7b",
        directory: String = ScriptedTmuxHost.directory, sockets: [String] = ["default"],
        kernel: String = "Darwin", shell: String = "/bin/zsh",
        virtualFiles: VirtualHostFiles? = nil
    ) {
        self.kernel = kernel
        self.shell = shell
        self.virtualFiles = virtualFiles
        helper = ScriptedHelperHost(home: Self.home, kernel: kernel)
        executables = executable.map { [$0: version] } ?? [:]
        loginExecutable = executable
        loginDirectory = directory
        servers = Dictionary(
            uniqueKeysWithValues: sockets.enumerated().map { index, name in
                (
                    Self.socketPath(name, in: directory),
                    TmuxServerInstance(pid: Self.instance.pid + index, startTime: Self.instance.startTime)
                )
            })
    }

    // MARK: What the user does on the Host

    /// A server starts on the socket, listing `panes`. Where one was answering
    /// there, this one took its place between two asks, unnoticed by a loop.
    package func startServer(
        _ name: String = "default", instance: TmuxServerInstance = ScriptedTmuxHost.instance,
        panes listed: [TmuxInventory.Pane] = []
    ) async {
        let socket = Self.socketPath(name, in: loginDirectory)
        if servers[socket] != nil { await endControlClients(on: socket) }
        servers[socket] = instance
        panes[socket] = listed
        asks[socket] = nil
        windowSizes[socket] = nil
        windowLayouts[socket] = nil
        desktopClients[socket] = nil
        bracketedPasteFlags[socket] = nil
        panesInMode[socket] = nil
        paneOutputModes[socket] = nil
        foregroundPIDs[socket] = nil
        await printChanges(on: socket)
    }

    /// Stopped or killed: a socket file left behind answers no better than none.
    package func stopServer(_ name: String = "default") async {
        let socket = Self.socketPath(name, in: loginDirectory)
        servers[socket] = nil
        panes[socket] = nil
        asks[socket] = nil
        windowSizes[socket] = nil
        windowLayouts[socket] = nil
        desktopClients[socket] = nil
        bracketedPasteFlags[socket] = nil
        panesInMode[socket] = nil
        paneOutputModes[socket] = nil
        foregroundPIDs[socket] = nil
        await endControlClients(on: socket)
        await printChanges(on: socket)
    }

    /// Planted global environment entries (`NAME=value`), by socket; the
    /// Host-filtered `show-environment` script strips values before replying.
    /// Raw entries stay in `globalEnvironment` and `sessionEnvironment`.
    package func setGlobalEnvironment(_ lines: [String], on name: String = "default") {
        globalEnvironment[Self.socketPath(name, in: loginDirectory)] = lines
    }

    /// Planted session environment entries (`NAME=value` or `-NAME`) for one session id.
    package func setSessionEnvironment(_ lines: [String], session: String, on name: String = "default") {
        let socket = Self.socketPath(name, in: loginDirectory)
        var sessions = sessionEnvironment[socket] ?? [:]
        sessions[session] = lines
        sessionEnvironment[socket] = sessions
    }

    /// The next `show-environment` fails, until this is cleared.
    package func failShowEnvironment(_ failed: Bool) {
        showEnvironmentStatus = failed ? 1 : nil
    }

    /// What the server lists from now on, as a second later a loop has seen it.
    package func setPanes(_ listed: [TmuxInventory.Pane], on name: String = "default") async {
        let socket = Self.socketPath(name, in: loginDirectory)
        panes[socket] = listed
        await printChanges(on: socket)
    }

    package func listedPanes(on name: String = "default") -> [TmuxInventory.Pane] {
        panes[Self.socketPath(name, in: loginDirectory)] ?? []
    }

    /// The Pane's `@heeler-status`, nil when the Pane is not listed.
    package func status(of pane: String, on name: String = "default") -> String? {
        panes[Self.socketPath(name, in: loginDirectory)]?.first { $0.paneID == pane }?.status
    }

    /// The Pane's `@heeler-ask`, empty when a write cleared it, nil when unset.
    package func ask(of pane: String, on name: String = "default") -> String? {
        asks[Self.socketPath(name, in: loginDirectory)]?[pane]
    }

    /// What `@heeler-ask` reads until a write sets it.
    package func setAsk(_ value: String?, of pane: String, on name: String = "default") {
        let socket = Self.socketPath(name, in: loginDirectory)
        asks[socket, default: [:]][pane] = value
    }

    /// One change to what the server lists.
    package func changePanes(
        on name: String = "default", _ change: @Sendable (inout [TmuxInventory.Pane]) -> Void
    ) async {
        let socket = Self.socketPath(name, in: loginDirectory)
        var listed = panes[socket] ?? []
        change(&listed)
        panes[socket] = listed
        await printChanges(on: socket)
    }

    /// The tmux moves, as a package manager's upgrade can move it.
    package func moveExecutable(to path: String, version: String = "tmux 3.7b") {
        executables = [path: version]
        loginExecutable = path
    }

    package func uninstall() {
        executables = [:]
        loginExecutable = nil
    }

    /// The login shell's files name another tmux directory, and the servers are there.
    package func moveDirectory(to directory: String) {
        let names = servers.map { (String($0.key.dropFirst(loginDirectory.count + 1)), $0.value) }
        let listed = panes.map { (String($0.key.dropFirst(loginDirectory.count + 1)), $0.value) }
        loginDirectory = directory
        servers = Dictionary(uniqueKeysWithValues: names.map { (Self.socketPath($0.0, in: directory), $0.1) })
        panes = Dictionary(uniqueKeysWithValues: listed.map { (Self.socketPath($0.0, in: directory), $0.1) })
    }

    package func failNextProbe(_ error: TransportError) {
        failures.append(error)
    }

    package func answerNextProbe(stdout: String, exitStatus: Int32 = 0) {
        nextAnswers.append(GitExecResult(stdout: Data(stdout.utf8), stderr: Data(), exitStatus: exitStatus))
    }

    package func failNextForeground(_ error: TransportError) {
        foregroundFailures.append(error)
    }

    package func answerNextForeground(stdout: String, exitStatus: Int32 = 0) {
        nextForegroundAnswers.append(GitExecResult(stdout: Data(stdout.utf8), stderr: Data(), exitStatus: exitStatus))
    }

    /// Overrides the foreground process-group leader pid (`tpgid`) `readPaneForeground`
    /// reports for `pane`; `.some(nil)` simulates no readable live leader.
    package func setForegroundPID(_ pid: Int?, of pane: String, on name: String = "default") {
        let socket = Self.socketPath(name, in: loginDirectory)
        foregroundPIDs[socket, default: [:]][pane] = .some(pid)
    }

    /// Runs right after the next `paste-buffer` executes, before its reply leaves.
    package func afterNextPaste(_ hook: @escaping @Sendable () async -> Void) {
        onNextPaste = hook
    }

    /// Runs once the next control client's session has started, as it finishes opening.
    package func afterNextControlClientStart(_ hook: @escaping @Sendable () async -> Void) {
        onNextControlClientStart = hook
    }

    package func closeWarmControlClients(on name: String = "default") async {
        await endControlClients(on: Self.socketPath(name, in: loginDirectory))
    }

    package func clearLog() {
        log = []
        scripts = []
        commands = []
        foregroundScripts = []
        processReadRequests = []
    }

    /// What discovery reports, and the OpenCode version a later launch may name.
    package func setInstalled(_ executables: [String], openCodeVersion: String? = nil) {
        installedExecutables = executables
        self.openCodeVersion = openCodeVersion
    }

    // MARK: The inventory loop

    private struct Loop {
        package let dial: UInt64
        package let socket: String
        package let executable: String
        package let nonce: String
        package let channel: ScriptedTmuxLoopChannel
        /// What the loop last printed, and what each pane ran when its
        /// arguments were last read.
        package var printed: TmuxInventory?
        package var signatures: [String: String] = [:]
    }

    /// The loops running now.
    package var openLoops: Int { loops.count }

    package func failNextLoop(_ error: TransportError) {
        loopFailures.append(error)
    }

    /// Every loop says it is alive, as it does every few asks with no change.
    package func sayAlive() async {
        for loop in loops.values {
            await loop.channel.send(TmuxLoopText.alive(nonce: loop.nonce))
        }
    }

    /// Every loop's exec fails, as it does when its channel breaks.
    package func breakLoops(_ error: TransportError = .channelFailed(detail: "the loop's channel broke")) async {
        let broken = loops
        loops = [:]
        for loop in broken.values { await loop.channel.fail(error) }
    }

    package func openTmuxInventoryLoop(_ script: Data) async throws -> any WindowsTerminalExecChannel {
        try await openLoop(script, dial: 0)
    }

    private func openLoop(_ script: Data, dial: UInt64) async throws -> any WindowsTerminalExecChannel {
        let body = String(decoding: script, as: UTF8.self)
        loopScripts.append(body)
        if !loopFailures.isEmpty { throw loopFailures.removeFirst() }
        nextLoop += 1
        let id = nextLoop
        loopLog.append("open")
        let channel = ScriptedTmuxLoopChannel { [weak self] in await self?.noteLoopClosed(id) }
        loops[id] = Loop(
            dial: dial, socket: Self.assigned("s", in: body), executable: Self.assigned("t", in: body),
            nonce: Self.assigned("n", in: body), channel: channel)
        await print(id)
        return channel
    }

    /// Every exec is closed once, whichever side ended its loop.
    private func noteLoopClosed(_ id: UInt64) {
        loopLog.append("close")
        loops[id] = nil
    }

    private func printChanges(on socket: String) async {
        for (id, loop) in loops where loop.socket == socket { await print(id) }
    }

    /// One ask of one loop: a snapshot if the answer changed, and the end of
    /// the loop if nothing answered.
    private func print(_ id: UInt64) async {
        guard var loop = loops[id] else { return }
        guard let instance = servers[loop.socket], executables[loop.executable] != nil else {
            loops[id] = nil
            await loop.channel.send(TmuxLoopText.gone(nonce: loop.nonce))
            await loop.channel.finish()
            return
        }
        let listed = panes[loop.socket] ?? []
        var rows = listed
        for index in rows.indices { rows[index].foregroundArguments = nil }
        let answer = TmuxInventory(instance: instance, panes: rows)
        guard loop.printed != answer else { return }
        var signatures: [String: String] = [:]
        var arguments: [(pane: String, arguments: TmuxLoopText.Arguments)] = []
        for pane in listed where signatures[pane.paneID] == nil {
            let signature = "\(pane.processID):\(pane.isDead):\(pane.command):\(Self.reportedApp(pane.status))"
            signatures[pane.paneID] = signature
            if !pane.isDead, loop.signatures[pane.paneID] != signature {
                arguments.append((pane.paneID, pane.foregroundArguments.map { .list($0) } ?? .unreadable))
            }
        }
        loop.printed = answer
        loop.signatures = signatures
        loops[id] = loop
        await loop.channel.send(
            TmuxLoopText.snapshot(rows, instance: instance, arguments: arguments, nonce: loop.nonce))
    }

    /// The program a status names, as the loop's script reads it.
    private static func reportedApp(_ status: String) -> String {
        status.split(whereSeparator: { " :;,\t\n".contains($0) })
            .last { $0.hasPrefix("app=") }.map { String($0.dropFirst(4)) } ?? ""
    }

    /// The value a script assigns `name` on a line of its own.
    private static func assigned(_ name: String, in script: String) -> String {
        guard let line = script.split(separator: "\n").first(where: { $0.hasPrefix("\(name)='") }) else { return "" }
        return String(line.dropFirst(name.count + 2).dropLast())
    }

    private func closeLoops(ofDial dial: UInt64) async {
        let closed = loops.filter { $0.value.dial == dial }
        for (id, loop) in closed {
            loops[id] = nil
            await loop.channel.fail(.sshUnreachable(detail: "The SSH connection is closed."))
        }
    }

    // MARK: Control clients (ADR 0045)

    /// A terminal client of the user's attached to a session on the Host.
    package struct DesktopClient: Equatable, Sendable {
        package var name = "/dev/ttys001"
        package var sessionID = "$0"
        package var sessionName = "main"
        package var windowID: String
        package var width: Int
        package var height: Int
        package var status = "on"
        package var ignoringSize = false
        package var controlMode = false

        package var statusLineCount: Int {
            switch status {
            case "off": 0
            case "on": 1
            default: max(0, Int(status) ?? 1)
            }
        }

        package var windowSize: (width: Int, height: Int) {
            let lines = statusLineCount
            let rows = height > lines ? height - lines : height
            return (width: width, height: rows)
        }

        package var flags: String {
            var list = ["attached", "focused"]
            if controlMode { list.append("control-mode") }
            if ignoringSize { list.append("ignore-size") }
            return list.joined(separator: ",")
        }

        package init(
            name: String = "/dev/ttys001",
            sessionID: String = "$0",
            sessionName: String = "main",
            windowID: String,
            width: Int,
            height: Int,
            status: String = "on",
            ignoringSize: Bool = false,
            controlMode: Bool = false
        ) {
            self.name = name
            self.sessionID = sessionID
            self.sessionName = sessionName
            self.windowID = windowID
            self.width = width
            self.height = height
            self.status = status
            self.ignoringSize = ignoringSize
            self.controlMode = controlMode
        }
    }

    package typealias WindowLayout = @Sendable (_ width: Int, _ height: Int) -> [String: (width: Int, height: Int)]

    /// Side-by-side panes separated by 1-column borders, as `split-window -h` lays them out.
    package static func horizontalSplit(_ paneIDs: [String]) -> WindowLayout {
        { width, height in
            guard !paneIDs.isEmpty else { return [:] }
            let usable = max(paneIDs.count, width - (paneIDs.count - 1))
            let base = usable / paneIDs.count
            let extra = usable % paneIDs.count
            let rowHeight = max(1, height)
            return Dictionary(
                uniqueKeysWithValues: paneIDs.enumerated().map { index, paneID in
                    (paneID, (width: max(1, base + (index < extra ? 1 : 0)), height: rowHeight))
                })
        }
    }

    /// Stacked panes separated by 1-row borders, as `split-window -v` lays them out.
    package static func verticalSplit(_ paneIDs: [String]) -> WindowLayout {
        { width, height in
            guard !paneIDs.isEmpty else { return [:] }
            let usable = max(paneIDs.count, height - (paneIDs.count - 1))
            let base = usable / paneIDs.count
            let extra = usable % paneIDs.count
            let columnWidth = max(1, width)
            return Dictionary(
                uniqueKeysWithValues: paneIDs.enumerated().map { index, paneID in
                    (paneID, (width: columnWidth, height: max(1, base + (index < extra ? 1 : 0))))
                })
        }
    }

    /// One Attach's control client, in its session of Heeler's own.
    private struct ControlClient {
        package let dial: UInt64
        package let executable: String
        package let socket: String
        package let channel: ScriptedTmuxLoopChannel
        package let sessionName: String
        package let sessionID: String
        /// The pane the Attach shows, as the server listed it when it attached.
        package let pane: TmuxInventory.Pane
        /// The window the session links; nil while it holds only its placeholder.
        package let window: String?
        package var ignoringSize = false
        package var windowSizes: [String: (width: Int, height: Int)] = [:]
        package var pendingInput = Data()
    }

    private var controlClients: [UInt64: ControlClient] = [:]
    private var nextControlClient: UInt64 = 0
    private var nextCommandNumber: UInt64 = 1000
    private var nextSessionID = 100
    /// What each pane shows, by socket and pane id, a line a row. A pane with
    /// none shows blank rows.
    private var screens: [String: [String: [String]]] = [:]
    private var windowSizes: [String: [String: (width: Int, height: Int)]] = [:]
    private var windowLayouts: [String: [String: WindowLayout]] = [:]
    private var desktopClients: [String: [DesktopClient]] = [:]
    /// Each control client's script, and every line any of them wrote, in order.
    package private(set) var controlScripts: [String] = []
    package private(set) var controlCommands: [String] = []
    /// Control clients that answer nothing at all, for attaches that time out.
    private var silentControlClients = 0
    /// What `#{pane_key_mode}` reads for a pane, by pane id: `VT10x`, as under
    /// tmux's default `extended-keys off`, unless set.
    private var keyModes: [String: String] = [:]
    private var bracketedPasteFlags: [String: [String: Bool]] = [:]
    private var panesInMode: [String: [String: Int]] = [:]
    package private(set) var inputInMode: [[String]] = []
    private var paneOutputModes: [String: [String: TerminalModeTracker]] = [:]
    /// The server's paste buffers, by name, and pastes still to fail.
    package private(set) var buffers: [String: String] = [:]
    private var failingPastes = 0
    private var failingSendKeys = 0
    /// Successful `send-keys` to let through before `failingSendKeys` applies.
    private var sendKeysBeforeFailure = 0
    private var failingCaptures = 0
    private var leftoverCleanupFailures: [TransportError?] = []
    /// When true, outgoing control-mode replies wait in FIFO order while
    /// incoming commands still arrive in `controlCommands`.
    private var holdingControlReplies = false
    private var heldControlReplies: [(client: UInt64, data: Data, changedWindows: [String], socket: String)] = []
    private var breakControlOnNextPasteWrite: TransportError?

    package var openControlClients: Int { controlClients.count }

    /// The names of the sessions Attaches made that are still there.
    package var attachSessions: [String] { controlClients.values.map(\.sessionName).sorted() }

    package func setScreen(_ rows: [String], of pane: String, on name: String = "default") {
        screens[Self.socketPath(name, in: loginDirectory), default: [:]][pane] = rows
    }

    package func setWindow(
        _ window: String, width: Int, height: Int, on name: String = "default", layout: WindowLayout? = nil
    ) async {
        let socket = Self.socketPath(name, in: loginDirectory)
        windowSizes[socket, default: [:]][window] = (width, height)
        windowLayouts[socket, default: [:]][window] = layout
        applyWindowSize((width, height), to: window, on: socket)
        await notifyLayoutChanges([window], on: socket)
    }

    package func setDesktopClients(_ clients: [DesktopClient], on name: String = "default") async {
        let socket = Self.socketPath(name, in: loginDirectory)
        let before = Set((desktopClients[socket] ?? []).map(\.windowID))
        desktopClients[socket] = clients
        let windows = before
            .union(clients.map(\.windowID))
            .union((panes[socket] ?? []).map(\.windowID))
            .union(windowSizes[socket]?.keys.map { $0 } ?? [])
        var changed: [String] = []
        for window in windows.sorted() where recalculateWindow(window, on: socket, desktopTookLatest: true) {
            changed.append(window)
        }
        await notifyLayoutChanges(changed, on: socket)
    }

    /// A client attaches or switches session without resizing the window first
    /// (as under `window-size largest`, where tmux takes Heeler's larger size):
    /// only `%client-session-changed` tells control clients to re-read clients.
    package func attachDesktopClient(_ client: DesktopClient, on name: String = "default") async {
        let socket = Self.socketPath(name, in: loginDirectory)
        var list = desktopClients[socket] ?? []
        if let index = list.firstIndex(where: { $0.name == client.name }) {
            list[index] = client
        } else {
            list.append(client)
        }
        desktopClients[socket] = list
        for control in controlClients.values where control.socket == socket {
            await control.channel.send(
                Data("%client-session-changed \(client.name) \(client.sessionID) \(client.sessionName)\n".utf8))
        }
    }

    /// A client detaches; only `%client-detached` notifies control clients.
    package func detachDesktopClient(named clientName: String, on name: String = "default") async {
        let socket = Self.socketPath(name, in: loginDirectory)
        desktopClients[socket]?.removeAll { $0.name == clientName }
        for control in controlClients.values where control.socket == socket {
            await control.channel.send(Data("%client-detached \(clientName)\n".utf8))
        }
    }

    /// A session switches its current window; only `%session-window-changed`
    /// notifies control clients.
    package func switchDesktopWindow(sessionID: String, to windowID: String, on name: String = "default") async {
        let socket = Self.socketPath(name, in: loginDirectory)
        if var list = desktopClients[socket] {
            for index in list.indices where list[index].sessionID == sessionID {
                list[index].windowID = windowID
            }
            desktopClients[socket] = list
        }
        for control in controlClients.values where control.socket == socket {
            await control.channel.send(Data("%session-window-changed \(sessionID) \(windowID)\n".utf8))
        }
    }

    /// Holds or releases FIFO control-mode replies so tests can observe commands
    /// written while an earlier sizing read is still in flight.
    package func holdControlReplies(_ held: Bool) async {
        holdingControlReplies = held
        guard !held else { return }
        let queued = heldControlReplies
        heldControlReplies = []
        for item in queued {
            if let client = controlClients[item.client] {
                await client.channel.send(item.data)
            }
            await notifyLayoutChanges(item.changedWindows, on: item.socket)
        }
    }

    package func windowSize(_ window: String, on name: String = "default") -> (width: Int, height: Int) {
        currentWindowSize(of: window, on: Self.socketPath(name, in: loginDirectory))
    }

    package func paneSize(_ pane: String, on name: String = "default") -> (width: Int, height: Int)? {
        let socket = Self.socketPath(name, in: loginDirectory)
        return panes[socket]?.first { $0.paneID == pane }.map { ($0.width, $0.height) }
    }

    package func controlClientsIgnoringSize(on name: String = "default") -> [Bool] {
        let socket = Self.socketPath(name, in: loginDirectory)
        return controlClients.keys.sorted().compactMap { id in
            guard let client = controlClients[id], client.socket == socket else { return nil }
            return client.ignoringSize
        }
    }

    /// What `#{pane_key_mode}` reads for `pane` from now on: `Ext 1` or
    /// `Ext 2` once its program asked for extended keys, empty before tmux 3.5.
    package func setKeyMode(_ mode: String, of pane: String) {
        keyModes[pane] = mode
    }

    /// What `#{bracket_paste_flag}` reads for `pane` on tmux 3.7 and later.
    package func setBracketedPaste(_ enabled: Bool, of pane: String, on name: String = "default") {
        let socket = Self.socketPath(name, in: loginDirectory)
        bracketedPasteFlags[socket, default: [:]][pane] = enabled
    }

    package func enterMode(of pane: String, on name: String = "default") {
        panesInMode[Self.socketPath(name, in: loginDirectory), default: [:]][pane, default: 0] += 1
    }

    package func isInMode(_ pane: String, on name: String = "default") -> Bool {
        modes(of: pane, on: Self.socketPath(name, in: loginDirectory)) > 0
    }

    private func modes(of pane: String, on socket: String) -> Int {
        panesInMode[socket]?[pane] ?? 0
    }

    private func bracketPasteFlag(of pane: String, from client: ControlClient) -> String {
        let reportsFlag =
            executables[client.executable].flatMap(TmuxVersion.init(versionLine:))?.reportsBracketedPaste ?? true
        guard reportsFlag else { return "" }
        return modes(of: pane, on: client.socket) == 0 && bracketedPasteFlags[client.socket]?[pane] == true ? "1" : "0"
    }

    /// A buffer of the user's own, which no paste of Heeler's may touch.
    package func setBuffer(_ text: String, named name: String) {
        buffers[name] = text
    }

    /// The next `paste-buffer` fails, as it does when its pane went away,
    /// and leaves its buffer.
    package func failNextPaste() {
        failingPastes += 1
    }

    /// The next `send-keys` fails, as it does when its pane went away.
    package func failNextSendKeys() {
        failSendKeys(1)
    }

    /// `count` `send-keys` fail, after `skip` of them succeed. A Stop that
    /// sends two keys uses `skip` so only the later one fails.
    package func failSendKeys(_ count: Int, after skip: Int = 0) {
        sendKeysBeforeFailure = skip
        failingSendKeys = count
    }

    /// The next `capture-pane` fails, as it does when its pane went away.
    package func failNextCapture() {
        failingCaptures += 1
    }

    /// Fails the next `count` leftover-Attach cleanup commands: throwing `error`
    /// when given, or exiting 1 when nil.
    package func failLeftoverCleanups(_ count: Int, throwing error: TransportError? = nil) {
        leftoverCleanupFailures.append(contentsOf: Array(repeating: error, count: count))
    }

    /// Sets `@heeler-status` without telling an inventory loop, as another
    /// writer does between two of Heeler's looks.
    package func setStatusQuietly(_ status: String, of pane: String, on name: String = "default") {
        let socket = Self.socketPath(name, in: loginDirectory)
        guard var listed = panes[socket], let index = listed.firstIndex(where: { $0.paneID == pane }) else { return }
        listed[index].status = status
        panes[socket] = listed
    }

    package func silenceNextControlClient() {
        silentControlClients += 1
    }

    /// Runs the first control-client write of the next paste on the server,
    /// then fails that client's channel before its reply (or any following
    /// write) arrives.
    package func breakControlClientOnNextPasteWrite(
        _ error: TransportError = .channelFailed(detail: "the control client's channel broke")
    ) {
        breakControlOnNextPasteWrite = error
    }

    /// Breaks open control clients on `name` so their Attaches enter `.ended`.
    package func breakControlClients(
        _ error: TransportError = .channelFailed(detail: "the control client's channel broke"),
        on name: String = "default"
    ) async {
        let socket = Self.socketPath(name, in: loginDirectory)
        let matching = controlClients.filter { $0.value.socket == socket }
        for (id, client) in matching {
            controlClients[id] = nil
            await client.channel.fail(error)
        }
    }

    /// The pane prints `text`, which every client whose session links its window reads.
    package func paneOutput(_ text: String, in pane: String, on name: String = "default") async {
        let socket = Self.socketPath(name, in: loginDirectory)
        var tracker = paneOutputModes[socket]?[pane] ?? TerminalModeTracker()
        tracker.receive(Data(text.utf8))
        paneOutputModes[socket, default: [:]][pane] = tracker
        if let setting = tracker.bracketedPasteSetting {
            bracketedPasteFlags[socket, default: [:]][pane] = setting
        }
        for client in controlClients.values where client.socket == socket && client.window == window(of: pane, client) {
            await client.channel.send(Data("%output \(pane) \(Self.escaped(text))\n".utf8))
        }
    }

    /// The client fell `pause-after` behind, and tmux paused the pane for it.
    package func pause(_ pane: String, on name: String = "default") async {
        let socket = Self.socketPath(name, in: loginDirectory)
        for client in controlClients.values where client.socket == socket && client.pane.paneID == pane {
            await client.channel.send(Data("%pause \(pane)\n".utf8))
        }
    }

    /// The user ends every session of theirs that holds the pane's window:
    /// only Heeler's sessions hold it from then on.
    package func endUserSessions(holding pane: String, on name: String = "default") async {
        let socket = Self.socketPath(name, in: loginDirectory)
        guard let window = panes[socket]?.first(where: { $0.paneID == pane })?.windowID else { return }
        panes[socket]?.removeAll { $0.windowID == window }
        for client in controlClients.values where client.socket == socket && client.window == window {
            await client.channel.send(Data("%sessions-changed\n%window-close \(window)\n".utf8))
        }
        await printChanges(on: socket)
    }

    private func window(of pane: String, _ client: ControlClient) -> String? {
        panes[client.socket]?.first { $0.paneID == pane }?.windowID ?? (pane == client.pane.paneID ? client.window : nil)
    }

    package func openTmuxControlClient(_ script: Data) async throws -> any WindowsTerminalExecChannel {
        try await openControlClient(script, dial: 0)
    }

    fileprivate func openControlClient(_ script: Data, dial: UInt64) async throws -> any WindowsTerminalExecChannel {
        let body = String(decoding: script, as: UTF8.self)
        controlScripts.append(body)
        nextControlClient += 1
        let id = nextControlClient
        let channel = ScriptedTmuxLoopChannel(
            onWrite: { [weak self] data in await self?.controlClientWrote(data, client: id) },
            onClose: { [weak self] in await self?.noteControlClientClosed(id) })
        if silentControlClients > 0 {
            silentControlClients -= 1
            return channel
        }
        let socket = Self.assigned("s", in: body)
        let words = Self.controlClientLine(in: body)?.split(separator: " ").map(String.init) ?? []
        let assignedSession = Self.assigned("n", in: body)
        let sessionName =
            !assignedSession.isEmpty ? assignedSession : (words.firstIndex(of: "-s").map { words[$0 + 1] } ?? "")
        let assignedPane = Self.assigned("a", in: body)
        let paneID =
            !assignedPane.isEmpty
            ? assignedPane
            : (words.firstIndex(of: "@heeler-attach").map { words[$0 + 1].replacingOccurrences(of: "'", with: "") } ?? "")
        // With `-N` and no server, or a duplicate session name, `new-session`
        // fails before the feeder or `tmux -C` runs.
        let executable = Self.assigned("t", in: body)
        guard servers[socket] != nil, executables[executable] != nil,
            !sessionName.isEmpty, !(panes[socket] ?? []).contains(where: { $0.sessionName == sessionName })
        else {
            await channel.finish()
            return channel
        }
        nextSessionID += 1
        let sessionID = "$\(nextSessionID)"
        let pane = panes[socket]?.first { $0.paneID == paneID }
        controlClients[id] = ControlClient(
            dial: dial, executable: executable, socket: socket, channel: channel, sessionName: sessionName,
            sessionID: sessionID,
            pane: pane ?? .make(pane: Int(paneID.dropFirst()) ?? 0, command: "sleep"), window: pane?.windowID)
        // One block for each `-C` start command (`attach-session`, `link-window`,
        // `kill-window`), up to the first that fails.
        var start = [block([], fromClient: false)]
        if pane != nil {
            start += [block([], fromClient: false), block([], fromClient: false)]
        } else {
            start.append(block(["can't find pane: \(paneID)"], succeeded: false, fromClient: false))
        }
        start.append("%session-changed \(sessionID) \(sessionName)\n")
        await channel.send(Data(start.joined().utf8))
        if let hook = onNextControlClientStart {
            onNextControlClientStart = nil
            await hook()
        }
        return channel
    }

    private func block(_ lines: [String], succeeded: Bool = true, fromClient: Bool = true) -> String {
        nextCommandNumber += 1
        let fields = "1794339265 \(nextCommandNumber) \(fromClient ? 1 : 0)"
        return (["%begin \(fields)"] + lines + ["\(succeeded ? "%end" : "%error") \(fields)"]).joined(separator: "\n") + "\n"
    }

    private func controlClientWrote(_ data: Data, client id: UInt64) async {
        guard controlClients[id] != nil else { return }
        controlClients[id]?.pendingInput.append(data)
        while let newline = controlClients[id]?.pendingInput.firstIndex(of: UInt8(ascii: "\n")) {
            guard let pending = controlClients[id]?.pendingInput else { return }
            let rawLine = pending[..<newline]
            controlClients[id]?.pendingInput = Data(pending[pending.index(after: newline)...])
            let line = String(decoding: rawLine, as: UTF8.self)
            controlCommands.append(line)
            let list = Self.commandList(of: line)
            let breaksAfterLine: TransportError?
            if list.contains(where: { $0.first == "set-buffer" || $0.first == "paste-buffer" }),
                let failure = breakControlOnNextPasteWrite
            {
                breakControlOnNextPasteWrite = nil
                breaksAfterLine = failure
            } else {
                breaksAfterLine = nil
            }
            for words in list {
                guard let client = controlClients[id] else { return }
                let (reply, changedWindows) = answer(words, from: client, id: id)
                let succeeded = reply.contains("\n%end ")
                if words.first == "paste-buffer", succeeded, let hook = onNextPaste {
                    onNextPaste = nil
                    await hook()
                }
                if breaksAfterLine == nil {
                    let replyBytes = Data(reply.utf8)
                    if holdingControlReplies {
                        heldControlReplies.append(
                            (client: id, data: replyBytes, changedWindows: changedWindows, socket: client.socket))
                    } else {
                        await client.channel.send(replyBytes)
                        await notifyLayoutChanges(changedWindows, on: client.socket)
                    }
                }
                if let ended = ending(after: words, from: client) {
                    for other in ended { await endControlClient(other) }
                }
                if !succeeded { break }
            }
            if let failure = breaksAfterLine, let client = controlClients.removeValue(forKey: id) {
                await client.channel.fail(failure)
                return
            }
        }
    }

    /// What tmux replies to one command a client wrote, and the windows whose
    /// layout changed because of it.
    private func answer(
        _ words: [String], from client: ControlClient, id: UInt64
    ) -> (reply: String, changedWindows: [String]) {
        let listed = panes[client.socket] ?? []
        let pane = listed.first { $0.paneID == client.pane.paneID } ?? client.pane
        switch words.first {
        case "list-panes" where words.contains("-s"):
            let server = servers[client.socket].map { "\($0.pid) \($0.startTime)" } ?? "0 0"
            guard let window = client.window else { return (block(["\(server) \(client.sessionID) @99 %99"]), []) }
            let rows = Set(listed.filter { $0.windowID == window }.map(\.paneID)).union([pane.paneID]).sorted()
            return (block(rows.map { "\(server) \(client.sessionID) \(window) \($0)" }), [])
        case "list-panes":
            guard let window = client.window else { return (block([]), []) }
            let users = Set(listed.filter { $0.windowID == window }.map(\.sessionID)).sorted().map { "\($0) \(window) 0" }
            let heeler = controlClients.values.filter { $0.socket == client.socket && $0.window == window }
                .map { "\($0.sessionID) \(window) 1" }.sorted()
            return (block(users + heeler), [])
        case "list-clients" where words.contains(TmuxPaneSize.clientsFormat):
            let desktops = (desktopClients[client.socket] ?? []).map { desktop in
                "\(desktop.controlMode ? 1 : 0) \(desktop.windowID) \(desktop.width) \(desktop.height) \(desktop.status) \(desktop.flags)"
            }
            let controls = controlClients.keys.sorted().compactMap { key -> String? in
                guard let other = controlClients[key], other.socket == client.socket else { return nil }
                var flags = ["attached", "focused", "control-mode"]
                if other.ignoringSize { flags.append("ignore-size") }
                return "1 \(other.window ?? "@99") 80  on \(flags.joined(separator: ","))"
            }
            return (block(desktops + controls), [])
        case "display-message" where words.contains(TmuxKey.paneKeyModeFormat):
            let target = words.firstIndex(of: "-t").map { words[$0 + 1] } ?? pane.paneID
            let mode = keyModes[target] ?? "VT10x"
            let inMode = modes(of: target, on: client.socket) > 0
            return (block([inMode && !mode.isEmpty ? "VT10x" : mode]), [])
        case "display-message" where words.contains(TmuxPaneSize.geometryFormat):
            let target = Self.value(of: "-t", in: words) ?? pane.paneID
            guard let found = listed.first(where: { $0.paneID == target }) else {
                return (block(["can't find pane: \(target)"], succeeded: false), [])
            }
            let winSize = currentWindowSize(of: found.windowID, on: client.socket)
            return (
                block(["\(found.windowID) \(winSize.width) \(winSize.height) \(found.width) \(found.height)"]), []
            )
        case "display-message" where words == ["display-message", "-p", ""]:
            return (block([""]), [])
        case "display-message" where words.last == TmuxChatControlClient.bracketedPasteProbeFormat:
            let target = Self.value(of: "-t", in: words) ?? pane.paneID
            let depth = modes(of: target, on: client.socket)
            return (block(["\(target) \(bracketPasteFlag(of: target, from: client)) \(depth)"]), [])
        case "display-message":
            let width = pane.width, height = pane.height
            let flag = bracketPasteFlag(of: pane.paneID, from: client)
            let depth = modes(of: pane.paneID, on: client.socket)
            return (
                block([
                    "\(pane.paneID) \(client.window ?? "@99") \(width) \(height) 0 0 0 1 0 0 0 0 \(height - 1) 0 0 0 0 0 0 0 0 1 0 \(flag) \(depth)"
                ]), []
            )
        case "if-shell" where words.count >= 6 && words[1...2] == ["-F", "-t"] && words[4] == "#{pane_in_mode}":
            let target = words[3]
            let own = block([])
            let inMode = modes(of: target, on: client.socket) > 0
            guard let branch = words.dropFirst(inMode ? 5 : 6).first else { return (own, []) }
            let (reply, changedWindows) = answer(Self.words(of: branch), from: client, id: id)
            return (own + reply, changedWindows)
        case "copy-mode" where words.contains("-q"):
            panesInMode[client.socket]?[Self.value(of: "-t", in: words) ?? pane.paneID] = nil
            return (block([]), [])
        case "capture-pane":
            if failingCaptures > 0 {
                failingCaptures -= 1
                return (block(["can't find pane: \(pane.paneID)"], succeeded: false), [])
            }
            if words.contains("-a") { return (block([]), []) }
            let rows: [String]
            if let explicit = screens[client.socket]?[pane.paneID] {
                rows = Array(explicit.prefix(pane.height))
                    + Array(repeating: "", count: max(0, pane.height - explicit.count))
            } else {
                rows = Array(repeating: "", count: pane.height)
            }
            // With no history, tmux captures the screen's top row for the range.
            return (block(words.contains("-S") ? Array(rows.prefix(1)) : rows), [])
        case "refresh-client":
            if words.contains("-A") {
                return (block(["%continue \(pane.paneID)"]), [])
            }
            guard var updated = controlClients[id] else { return (block([]), []) }
            if let flags = Self.value(of: "-f", in: words) {
                for flag in flags.split(separator: ",").map(String.init) {
                    switch flag {
                    case "ignore-size": updated.ignoringSize = true
                    case "!ignore-size": updated.ignoringSize = false
                    default: break
                    }
                }
            }
            var touchedWindows = Set<String>()
            if let spec = Self.value(of: "-C", in: words), let parsed = Self.parseWindowSizeSpec(spec) {
                updated.windowSizes[parsed.window] = (parsed.width, parsed.height)
                touchedWindows.insert(parsed.window)
            }
            if let linked = updated.window { touchedWindows.insert(linked) }
            controlClients[id] = updated
            var changed: [String] = []
            for window in touchedWindows.sorted() where recalculateWindow(window, on: updated.socket) {
                changed.append(window)
            }
            return (block([]), changed)
        case "kill-window", "kill-session", "detach-client":
            return (block([]), [])
        case "send-keys":
            if modes(of: Self.value(of: "-t", in: words) ?? pane.paneID, on: client.socket) > 0 {
                inputInMode.append(words)
            }
            if sendKeysBeforeFailure > 0 {
                sendKeysBeforeFailure -= 1
                return (block([]), [])
            }
            if failingSendKeys > 0 {
                failingSendKeys -= 1
                return (block(["can't find pane: \(Self.value(of: "-t", in: words) ?? "")"], succeeded: false), [])
            }
            return (block([]), [])
        case "set-buffer":
            guard let name = Self.value(of: "-b", in: words), let text = Self.value(of: "--", in: words) else {
                return (block(["usage: set-buffer"], succeeded: false), [])
            }
            buffers[name] = text
            return (block([]), [])
        case "paste-buffer":
            let name = Self.value(of: "-b", in: words) ?? ""
            if modes(of: Self.value(of: "-t", in: words) ?? pane.paneID, on: client.socket) > 0 {
                inputInMode.append(words)
            }
            if failingPastes > 0 {
                failingPastes -= 1
                return (block(["can't find pane: \(Self.value(of: "-t", in: words) ?? "")"], succeeded: false), [])
            }
            guard buffers[name] != nil else { return (block(["no buffer \(name)"], succeeded: false), []) }
            if words.contains("-d") { buffers[name] = nil }
            return (block([]), [])
        case "delete-buffer":
            let name = Self.value(of: "-b", in: words) ?? ""
            guard buffers.removeValue(forKey: name) != nil else {
                return (block(["unknown buffer: \(name)"], succeeded: false), [])
            }
            return (block([]), [])
        default:
            return (block(["unknown command: \(words.first ?? "")"], succeeded: false), [])
        }
    }

    private static func parseWindowSizeSpec(_ spec: String) -> (window: String, width: Int, height: Int)? {
        let parts = spec.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, parts[0].hasPrefix("@") else { return nil }
        let dimensions = parts[1].split(separator: "x", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard dimensions.count == 2, let width = Int(dimensions[0]), let height = Int(dimensions[1]),
            width > 0, height > 0
        else { return nil }
        return (parts[0], width, height)
    }

    private func currentWindowSize(of window: String, on socket: String) -> (width: Int, height: Int) {
        if let explicit = windowSizes[socket]?[window] { return explicit }
        let windowPanes = (panes[socket] ?? []).filter { $0.windowID == window }
        return (
            width: windowPanes.map(\.width).max() ?? 80,
            height: windowPanes.map(\.height).max() ?? 24
        )
    }

    private func recalculateWindow(
        _ window: String, on socket: String, desktopTookLatest: Bool = false
    ) -> Bool {
        let previous = currentWindowSize(of: window, on: socket)
        let desktops = (desktopClients[socket] ?? []).filter { !$0.controlMode && !$0.ignoringSize }
        let controls = controlClients.values.filter { $0.socket == socket }
        let hasNonIgnoringClient =
            !desktops.isEmpty || controls.contains { !$0.ignoringSize && !$0.windowSizes.isEmpty }
        let desktopsOnWindow = desktops.filter { $0.windowID == window }
        let activeControls = controls.compactMap { control -> (width: Int, height: Int)? in
            guard control.window == window, let requested = control.windowSizes[window] else { return nil }
            if control.ignoringSize && hasNonIgnoringClient { return nil }
            return requested
        }

        let next: (width: Int, height: Int)
        if desktopTookLatest, let latestDesktop = desktopsOnWindow.last {
            var width = latestDesktop.windowSize.width
            var height = latestDesktop.windowSize.height
            for requested in activeControls {
                width = min(width, requested.width)
                height = min(height, requested.height)
            }
            next = (TmuxPaneSize.clamp(width), TmuxPaneSize.clamp(height))
        } else if !activeControls.isEmpty {
            let width = activeControls.map(\.width).min() ?? previous.width
            let height = activeControls.map(\.height).min() ?? previous.height
            next = (TmuxPaneSize.clamp(width), TmuxPaneSize.clamp(height))
        } else if let latestDesktop = desktopsOnWindow.last {
            next = (
                TmuxPaneSize.clamp(latestDesktop.windowSize.width),
                TmuxPaneSize.clamp(latestDesktop.windowSize.height)
            )
        } else {
            next = previous
        }

        windowSizes[socket, default: [:]][window] = next
        applyWindowSize(next, to: window, on: socket)
        return next != previous
    }

    private func applyWindowSize(_ size: (width: Int, height: Int), to window: String, on socket: String) {
        guard var listed = panes[socket] else { return }
        let mapped = windowLayouts[socket]?[window]?(size.width, size.height)
        for index in listed.indices where listed[index].windowID == window {
            let paneSize = mapped?[listed[index].paneID] ?? size
            listed[index].width = max(1, paneSize.width)
            listed[index].height = max(1, paneSize.height)
        }
        panes[socket] = listed
    }

    private func notifyLayoutChanges(_ windows: [String], on socket: String) async {
        guard !windows.isEmpty else { return }
        for window in windows {
            for client in controlClients.values where client.socket == socket && client.window == window {
                await client.channel.send(Data("%layout-change \(window)\n".utf8))
            }
        }
        await printChanges(on: socket)
    }

    /// The word after `flag`.
    private static func value(of flag: String, in words: [String]) -> String? {
        guard let index = words.firstIndex(of: flag), index + 1 < words.count else { return nil }
        return words[index + 1]
    }

    /// The line that starts the control client: an exec of tmux, or tmux with
    /// its output drained and an `exit` in the same group.
    private static func controlClientLine(in body: String) -> String? {
        for line in body.split(separator: "\n") {
            if line.hasPrefix("exec ") || (line.hasPrefix("\"$t\" ") && line.contains(" -C ")) {
                return String(line)
            }
        }
        return nil
    }

    /// The clients a command ended: a killed window takes the sessions that
    /// held only it, a killed session its client, and detaching this client
    /// the session it is the only client of.
    private func ending(after words: [String], from client: ControlClient) -> [UInt64]? {
        if words.first == "detach-client" {
            let session = client.sessionID
            return controlClients.filter { $0.value.sessionID == session }.map(\.key)
        }
        guard let target = words.firstIndex(of: "-t").map({ words[$0 + 1] }) else { return nil }
        switch words.first {
        case "kill-window":
            panes[client.socket]?.removeAll { $0.windowID == target }
            return controlClients.filter { $0.value.socket == client.socket && $0.value.window == target }.map(\.key)
        case "kill-session":
            return controlClients.filter {
                $0.value.sessionID == target
                    || "=\($0.value.sessionName)" == target
                    || $0.value.sessionName == target
            }.map(\.key)
        default:
            return nil
        }
    }

    private func endControlClient(_ id: UInt64) async {
        guard let client = controlClients.removeValue(forKey: id) else { return }
        if let window = client.window, recalculateWindow(window, on: client.socket) {
            await notifyLayoutChanges([window], on: client.socket)
        }
        await client.channel.send(Data("%exit\n".utf8))
        await client.channel.finish()
    }

    private func endControlClients(on socket: String) async {
        for (id, client) in controlClients where client.socket == socket {
            controlClients[id] = nil
            await client.channel.send(Data("%exit server exited unexpectedly\n".utf8))
            await client.channel.finish()
        }
    }

    private func closeControlClients(ofDial dial: UInt64) async {
        var affected: [(socket: String, window: String)] = []
        for (id, client) in controlClients where client.dial == dial {
            controlClients[id] = nil
            if let window = client.window { affected.append((client.socket, window)) }
            await client.channel.fail(.sshUnreachable(detail: "The SSH connection is closed."))
        }
        for item in affected where recalculateWindow(item.window, on: item.socket) {
            await notifyLayoutChanges([item.window], on: item.socket)
        }
    }

    /// The exec closed: tmux read the end of its input, detached the client,
    /// and its session ended with it.
    private func noteControlClientClosed(_ id: UInt64) async {
        guard let client = controlClients.removeValue(forKey: id) else { return }
        if let window = client.window, recalculateWindow(window, on: client.socket) {
            await notifyLayoutChanges([window], on: client.socket)
        }
    }

    /// A command line's words, as tmux's parser reads the quoting Heeler
    /// writes: single quotes keep everything, and in double quotes `\n`, `\r`,
    /// `\t` and `\ooo` are control characters and `\` keeps any other.
    package static func words(of line: String) -> [String] {
        var words: [String] = []
        var word = String.UnicodeScalarView()
        var quote: Unicode.Scalar?
        var inWord = false
        var scalars = line.unicodeScalars.makeIterator()
        while let scalar = scalars.next() {
            if let open = quote, scalar == open {
                quote = nil
            } else if quote == nil, scalar == "'" || scalar == "\"" {
                quote = scalar
                inWord = true
            } else if quote == nil, scalar == "\\", let escaped = scalars.next() {
                // `'it'\''s'` is a single quote written outside the quotes.
                word.append(escaped)
                inWord = true
            } else if quote == nil, scalar == " " {
                if inWord { words.append(String(word)) }
                word = String.UnicodeScalarView()
                inWord = false
            } else if quote == "\"", scalar == "\\", let escaped = scalars.next() {
                switch escaped {
                case "n": word.append("\n")
                case "r": word.append("\r")
                case "t": word.append("\t")
                case "0"..."3":
                    let digits = [escaped, scalars.next(), scalars.next()].compactMap { $0 }
                    let value = digits.reduce(0) { $0 * 8 + ($1.value - 0x30) }
                    if let control = Unicode.Scalar(value) { word.append(control) }
                default: word.append(escaped)
                }
            } else {
                word.append(scalar)
                inWord = true
            }
        }
        if inWord { words.append(String(word)) }
        return words
    }

    /// The `;`-separated commands on one control-mode line, with quoted and
    /// escaped semicolons kept inside their words as tmux's parser reads them.
    package static func commandList(of line: String) -> [[String]] {
        var commands: [[String]] = []
        var words: [String] = []
        var word = String.UnicodeScalarView()
        var quote: Unicode.Scalar?
        var inWord = false
        var scalars = line.unicodeScalars.makeIterator()
        while let scalar = scalars.next() {
            if let open = quote, scalar == open {
                quote = nil
            } else if quote == nil, scalar == "'" || scalar == "\"" {
                quote = scalar
                inWord = true
            } else if quote == nil, scalar == "\\", let escaped = scalars.next() {
                word.append(escaped)
                inWord = true
            } else if quote == nil, scalar == ";" {
                if inWord {
                    words.append(String(word))
                    word = String.UnicodeScalarView()
                    inWord = false
                }
                if !words.isEmpty {
                    commands.append(words)
                    words = []
                }
            } else if quote == nil, scalar == " " {
                if inWord { words.append(String(word)) }
                word = String.UnicodeScalarView()
                inWord = false
            } else if quote == "\"", scalar == "\\", let escaped = scalars.next() {
                switch escaped {
                case "n": word.append("\n")
                case "r": word.append("\r")
                case "t": word.append("\t")
                case "0"..."3":
                    let digits = [escaped, scalars.next(), scalars.next()].compactMap { $0 }
                    let value = digits.reduce(0) { $0 * 8 + ($1.value - 0x30) }
                    if let control = Unicode.Scalar(value) { word.append(control) }
                default: word.append(escaped)
                }
            } else {
                word.append(scalar)
                inWord = true
            }
        }
        if inWord { words.append(String(word)) }
        if !words.isEmpty { commands.append(words) }
        return commands
    }

    /// Pane output as `%output` writes it.
    private static func escaped(_ text: String) -> String {
        var escaped = ""
        for byte in text.utf8 {
            if byte < 0x20 || byte == 0x5C {
                let octal = String(byte, radix: 8)
                escaped += "\\" + String(repeating: "0", count: 3 - octal.count) + octal
            } else {
                escaped.unicodeScalars.append(Unicode.Scalar(byte))
            }
        }
        return escaped
    }

    // MARK: The connection

    package var isConnected: Bool { connected }

    package func close() async throws {
        log.append("close")
        connected = false
        await closeLoops(ofDial: 0)
        await closeControlClients(ofDial: 0)
    }

    /// A new connection to the Host, which closes apart from any other. A
    /// loop silent for `loopSilenceLimit` is lost, as the app's is after its own.
    package func transport(
        socketName: String, storedPaths: TmuxPaths?,
        nextAttachSession: @escaping @Sendable () -> String = {
            TmuxAttachScript.sessionPrefix + String(format: "%08x", UInt32.random(in: .min ... .max))
        },
        loopSilenceLimit: Duration = .seconds(30),
        attachStartLimit: Duration = .seconds(5)
    ) -> TmuxSSHTransport {
        nextDial += 1
        return TmuxSSHTransport(
            connection: Dial(host: self, id: nextDial), socketName: socketName, storedPaths: storedPaths,
            nonce: { Self.nonce }, nextAttachSession: nextAttachSession,
            loopSilenceLimit: loopSilenceLimit, attachStartLimit: attachStartLimit)
    }

    private var nextDial: UInt64 = 0
    /// Connections the network dropped, and those Heeler closed.
    private var droppedDials: Set<UInt64> = []
    private var closedDials: Set<UInt64> = []

    /// The network drops every connection open now: their execs fail, each
    /// reads closed from then on, and a new connection gets through.
    package func dropConnections() async {
        guard nextDial > 0 else { return }
        for dial in UInt64(1)...nextDial where !droppedDials.contains(dial) {
            droppedDials.insert(dial)
            await closeLoops(ofDial: dial)
            await closeControlClients(ofDial: dial)
        }
    }

    fileprivate func isDialOpen(_ dial: UInt64) -> Bool {
        !droppedDials.contains(dial) && !closedDials.contains(dial)
    }

    fileprivate func onOpenDial<Value: Sendable>(
        _ dial: UInt64, _ operation: @Sendable (isolated ScriptedTmuxHost) async throws -> Value
    ) async throws -> Value {
        guard isDialOpen(dial) else {
            throw TransportError.sshUnreachable(detail: "The SSH connection is closed.")
        }
        return try await operation(self)
    }

    private func noteClose(ofDial dial: UInt64) async {
        guard closedDials.insert(dial).inserted else { return }
        log.append("close")
        await closeLoops(ofDial: dial)
        await closeControlClients(ofDial: dial)
    }

    /// One SSH connection to the Host.
    private actor Dial: TmuxHostConnection {
        package nonisolated let routeID: UUID? = nil
        private let host: ScriptedTmuxHost
        private let id: UInt64
        private var connected = true

        package init(host: ScriptedTmuxHost, id: UInt64) {
            self.host = host
            self.id = id
        }

        package var isConnected: Bool {
            get async {
                guard connected else { return false }
                let open = await host.isDialOpen(id)
                return connected && open
            }
        }

        private func requireConnected() async throws {
            guard await isConnected else { throw TransportError.sshUnreachable(detail: "The SSH connection is closed.") }
        }

        package func runTmuxProbe(_ script: Data, throughLoginShell: Bool) async throws -> GitExecResult {
            try await requireConnected()
            return try await host.onOpenDial(id) {
                try await $0.runTmuxProbe(script, throughLoginShell: throughLoginShell)
            }
        }

        package func runTmuxCommand(_ script: Data, throughLoginShell: Bool) async throws -> GitExecResult {
            try await requireConnected()
            return try await host.onOpenDial(id) {
                try await $0.runTmuxCommand(script, throughLoginShell: throughLoginShell)
            }
        }

        package func runTmuxForeground(_ script: Data) async throws -> GitExecResult {
            try await requireConnected()
            return try await host.onOpenDial(id) { try await $0.runTmuxForeground(script) }
        }

        package func openTmuxInventoryLoop(_ script: Data) async throws -> any WindowsTerminalExecChannel {
            try await requireConnected()
            return try await host.onOpenDial(id) { try await $0.openLoop(script, dial: self.id) }
        }

        package func openTmuxControlClient(_ script: Data) async throws -> any WindowsTerminalExecChannel {
            try await requireConnected()
            return try await host.onOpenDial(id) { try await $0.openControlClient(script, dial: self.id) }
        }

        package func readHostFileRange(_ range: RemoteFileRange) async throws -> RemoteFileSlice {
            try await requireConnected()
            return try await host.onOpenDial(id) { try await $0.readHostFileRange(range) }
        }

        package func fileStatus(atPath path: String) async throws -> RemoteFileStatus? {
            try await requireConnected()
            return try await host.onOpenDial(id) { try await $0.fileStatus(atPath: path) }
        }

        package func listFiles(_ request: RemoteFileListingRequest) async throws -> RemoteFileListing? {
            try await requireConnected()
            return try await host.onOpenDial(id) { try await $0.listFiles(request) }
        }

        package func replaceHostTextFile(path: String, expected: Data?, contents: Data?) async throws {
            try await requireConnected()
            try await host.onOpenDial(id) {
                try await $0.replaceHostTextFile(path: path, expected: expected, contents: contents)
            }
        }

        package func createHostFolder(path: String) async throws {
            try await requireConnected()
            try await host.onOpenDial(id) { try await $0.createHostFolder(path: path) }
        }

        package func removeEmptyHostFolder(path: String) async throws {
            try await requireConnected()
            try await host.onOpenDial(id) { try await $0.removeEmptyHostFolder(path: path) }
        }

        package func hostHomeDirectory() async throws -> String {
            try await requireConnected()
            return try await host.onOpenDial(id) { try await $0.hostHomeDirectory() }
        }

        package func stageImage(
            _ image: PreparedImage,
            progress: @escaping @Sendable (AttachmentStageProgress) async -> Void
        ) async throws -> StagedImage {
            try await requireConnected()
            return try await host.onOpenDial(id) { try await $0.stageImage(image, progress: progress) }
        }

        package func stageFile(
            _ file: PreparedFile,
            progress: @escaping @Sendable (AttachmentStageProgress) async -> Void
        ) async throws -> StagedFile {
            try await requireConnected()
            return try await host.onOpenDial(id) { try await $0.stageFile(file, progress: progress) }
        }

        package func readChanges(_ request: ChangesReadRequest) async throws -> CheckoutChangesRead {
            try await requireConnected()
            return try await host.onOpenDial(id) { try await $0.readChanges(request) }
        }

        package func readFilePatch(_ request: FilePatchRequest) async throws -> FilePatch {
            try await requireConnected()
            return try await host.onOpenDial(id) { try await $0.readFilePatch(request) }
        }

        package func listUntrackedDirectory(_ request: UntrackedDirectoryRequest) async throws -> UntrackedDirectoryListing {
            try await requireConnected()
            return try await host.onOpenDial(id) { try await $0.listUntrackedDirectory(request) }
        }

        package func listSkills(_ query: SkillListQuery) async throws -> [AgentSkill] {
            try await requireConnected()
            return try await host.onOpenDial(id) { try await $0.listSkills(query) }
        }

        package func readSkillFile(atPath path: String) async throws -> String {
            try await requireConnected()
            return try await host.onOpenDial(id) { try await $0.readSkillFile(atPath: path) }
        }

        package func checkouts(for directories: [String]) async throws -> [String: HostCheckout] {
            try await requireConnected()
            return try await host.onOpenDial(id) { try await $0.checkouts(for: directories) }
        }

        package func runGitCommand(_ command: GitCommand) async throws -> GitCommandResult {
            try await requireConnected()
            return try await host.onOpenDial(id) { try await $0.runGitCommand(command) }
        }

        package func hostPlatform() async throws -> HostPlatform {
            try await requireConnected()
            return try await host.onOpenDial(id) { try await $0.hostPlatform() }
        }

        package func readProcesses(_ request: HostProcessReader.Request) async throws -> [String: HostProcessReader.Facts] {
            try await requireConnected()
            return try await host.onOpenDial(id) { try await $0.readProcesses(request) }
        }

        package func exchangeAmpChat(_ request: AmpChatRequest, record: AmpPluginRecord) async throws -> AmpChatReply {
            try await requireConnected()
            return try await host.onOpenDial(id) { try await $0.exchangeAmpChat(request, record: record) }
        }

        package func installAmpChatPlugin(in directory: String, replacing previous: Data?) async throws {
            try await requireConnected()
            try await host.onOpenDial(id) { try await $0.installAmpChatPlugin(in: directory, replacing: previous) }
        }

        package func runHostHelperScript(_ script: HostHelperScript) async throws -> GitExecResult {
            try await requireConnected()
            return try await host.onOpenDial(id) { try await $0.runHostHelperScript(script) }
        }

        package func runHostHelperBinaryScript(_ script: HostHelperBinaryScript, input: Data) async throws -> GitExecResult {
            try await requireConnected()
            return try await host.onOpenDial(id) { try await $0.runHostHelperBinaryScript(script, input: input) }
        }

        package func readHostHelperFile(at path: String, privateDirectory: String) async throws -> Data? {
            try await requireConnected()
            return try await host.onOpenDial(id) {
                try await $0.readHostHelperFile(at: path, privateDirectory: privateDirectory)
            }
        }

        package func replaceHostHelperFile(_ contents: Data, at path: String, privateDirectory: String?) async throws {
            try await requireConnected()
            try await host.onOpenDial(id) {
                try await $0.replaceHostHelperFile(contents, at: path, privateDirectory: privateDirectory)
            }
        }

        package func close() async throws {
            guard connected else { return }
            connected = false
            await host.noteClose(ofDial: id)
        }
    }

    package func runTmuxCommand(_ script: Data, throughLoginShell: Bool) async throws -> GitExecResult {
        let text = String(decoding: script, as: UTF8.self)
        log.append(throughLoginShell ? "command login" : "command")
        commands.append(text)
        if text.contains("#{==:#{session_attached},0},#{!=:#{@heeler-attach},}"),
            !leftoverCleanupFailures.isEmpty
        {
            if let error = leftoverCleanupFailures.removeFirst() { throw error }
            return Self.failed("cleanup exec failed\n")
        }
        if let files = await hookFilesAnswer(to: text) { return files }
        if let discovery = discoveryAnswer(in: text) {
            return GitExecResult(stdout: Data(discovery.utf8), stderr: Data(), exitStatus: 0)
        }
        return await apply(text)
    }

    package func runTmuxForeground(_ script: Data) async throws -> GitExecResult {
        let text = String(decoding: script, as: UTF8.self)
        log.append("foreground")
        foregroundScripts.append(text)
        if !foregroundFailures.isEmpty { throw foregroundFailures.removeFirst() }
        if !nextForegroundAnswers.isEmpty { return nextForegroundAnswers.removeFirst() }

        let executable = Self.assigned("t", in: text)
        let socket = Self.assigned("s", in: text)
        let nonce = Self.assigned("n", in: text)
        let paneID = Self.assigned("q", in: text)
        guard executables[executable] != nil, let instance = servers[socket] else {
            return GitExecResult(stdout: TmuxLoopText.gone(nonce: nonce), stderr: Data(), exitStatus: 0)
        }
        var output = Data("\(nonce) server \(instance.pid) \(instance.startTime)\n\(nonce) begin\n".utf8)
        let matching = (panes[socket] ?? []).filter { $0.paneID == paneID }
        for pane in matching { output.append(TmuxLoopText.row(pane, instance: instance)) }
        if !matching.isEmpty { output.removeLast() }
        output.append(Data("\n\(nonce) argv\n".utf8))
        if let first = matching.first, !first.isDead {
            let pidOverride = foregroundPIDs[socket]?[paneID]
            let pid: Int? =
                if let pidOverride {
                    pidOverride
                } else {
                    first.processID > 0 ? first.processID : nil
                }
            let pidWord = pid.map(String.init) ?? "-"
            let line: Data
            if let arguments = first.foregroundArguments {
                var base = TmuxLoopText.argumentLine(pane: paneID, .list(arguments))
                base.removeLast()
                line = base + Data(" \(pidWord)\n".utf8)
            } else {
                line = Data("A \(paneID) - \(pidWord)\n".utf8)
            }
            output.append(line)
        }
        output.append(Data("\(nonce) end\n".utf8))
        return GitExecResult(stdout: output, stderr: Data(), exitStatus: 0)
    }

    // MARK: The Host's files

    /// Where the Helper's `locate` script finds the data home on this kernel.
    package var dataHome: String {
        kernel == "Darwin" ? "\(Self.home)/Library/Application Support" : "\(Self.home)/.local/share"
    }

    /// The Host's files a test planted, a hook placement wrote, or the Helper
    /// seam updated, by path.
    package var hostFiles: [String: Data] {
        get async { await helper.files.mapValues(\.contents) }
    }

    package func setHostFile(_ path: String, _ contents: Data?) async {
        if let contents {
            await helper.seedFile(path, contents)
        } else {
            await helper.removeFile(path)
        }
    }

    /// The next hook placements exit 1 and write nothing.
    package func refuseHookFiles(_ refused: Bool = true) {
        refusesHookFiles = refused
    }

    package func readHostFileRange(_ range: RemoteFileRange) async throws -> RemoteFileSlice {
        if let virtualFiles {
            let slice = try await virtualFiles.readRange(range)
            if slice.length != nil { return slice }
        }
        return await helper.readHostFile(range)
    }

    package func fileStatus(atPath path: String) async throws -> RemoteFileStatus? {
        try await virtualFiles?.fileStatus(atPath: path)
    }

    package func listFiles(_ request: RemoteFileListingRequest) async throws -> RemoteFileListing? {
        try await virtualFiles?.listFiles(request)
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

    package func hostHomeDirectory() async throws -> String {
        Self.home
    }

    package private(set) var stagedFiles: [(path: String, contents: Data)] = []
    private var stagingFailures: [AttachmentStagingError] = []
    package private(set) var changesReads: [ChangesReadRequest] = []
    package private(set) var filePatchReads: [FilePatchRequest] = []
    package private(set) var untrackedDirectoryReads: [UntrackedDirectoryRequest] = []
    private var changes: CheckoutChangesRead?
    private var filePatch: FilePatch?
    private var untrackedListing: UntrackedDirectoryListing?
    package private(set) var skillQueries: [SkillListQuery] = []
    package private(set) var readSkillPaths: [String] = []
    private var skills: [AgentSkill] = []
    private var skillFiles: [String: String] = [:]

    package func failStages(with failures: [AttachmentStagingError]) {
        stagingFailures = failures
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

    private func stage(
        _ source: URL,
        named name: String,
        progress: @escaping @Sendable (AttachmentStageProgress) async -> Void
    ) async throws -> String {
        if !stagingFailures.isEmpty { throw stagingFailures.removeFirst() }
        let contents = try Data(contentsOf: source)
        let path = "/tmp/heeler-stage/stage-\(stagedFiles.count)/\(name)"
        stagedFiles.append((path, contents))
        await progress(AttachmentStageProgress(transferredBytes: contents.count, totalBytes: contents.count))
        return path
    }

    package func setChanges(_ read: CheckoutChangesRead?) {
        changes = read
    }

    package func setFilePatch(_ patch: FilePatch?) {
        filePatch = patch
    }

    package func setUntrackedDirectory(_ listing: UntrackedDirectoryListing?) {
        untrackedListing = listing
    }

    package func readChanges(_ request: ChangesReadRequest) async throws -> CheckoutChangesRead {
        changesReads.append(request)
        guard let changes else { throw ChangesReadError.unavailable }
        return changes
    }

    package func readFilePatch(_ request: FilePatchRequest) async throws -> FilePatch {
        filePatchReads.append(request)
        guard let filePatch else { throw ChangesReadError.unavailable }
        return filePatch
    }

    package func listUntrackedDirectory(_ request: UntrackedDirectoryRequest) async throws -> UntrackedDirectoryListing {
        untrackedDirectoryReads.append(request)
        guard let untrackedListing else { throw ChangesReadError.unavailable }
        return untrackedListing
    }

    package func setSkills(_ skills: [AgentSkill], files: [String: String] = [:]) {
        self.skills = skills
        skillFiles = files
    }

    package func listSkills(_ query: SkillListQuery) async throws -> [AgentSkill] {
        skillQueries.append(query)
        return skills
    }

    package func readSkillFile(atPath path: String) async throws -> String {
        readSkillPaths.append(path)
        guard let body = skillFiles[path] else {
            throw TransportError.channelFailed(detail: "Skill file missing: \(path)")
        }
        return body
    }

    /// One repository a test planted, so a Worktree's git has something to ask.
    private struct PlantedRepository {
        package var mainBranch = "main"
        package var branches: Set<String> = []
        package var linked: [String: String] = [:]
        package var dirty: Set<String> = []
        package var submodules: Set<String> = []
    }

    private var repositories: [String: PlantedRepository] = [:]
    /// Paths that become dirty once a pane ends, as an Agent can write on its way out.
    private var dirtyAfterKill: Set<String> = []
    /// Every git command the Host was given, in order.
    package private(set) var gitCommands: [GitCommand] = []

    package func plantRepository(_ main: String, branches: [String] = []) {
        repositories[main] = PlantedRepository(branches: Set(branches))
    }

    package func setWorktreeDirty(_ path: String, _ dirty: Bool = true) {
        mutateRepository(containing: path) { repo in
            if dirty { repo.dirty.insert(path) } else { repo.dirty.remove(path) }
        }
    }

    package func setWorktreeSubmodule(_ path: String, _ present: Bool = true) {
        mutateRepository(containing: path) { repo in
            if present { repo.submodules.insert(path) } else { repo.submodules.remove(path) }
        }
    }

    /// The next pane that ends leaves this checkout dirty.
    package func markDirtyAfterAPaneEnds(_ path: String) {
        dirtyAfterKill.insert(path)
    }

    package func checkouts(for directories: [String]) async throws -> [String: HostCheckout] {
        var answers: [String: HostCheckout] = [:]
        for directory in directories {
            guard let found = located(directory) else { continue }
            answers[directory] = HostCheckout(
                root: found.root, mainCheckout: found.main, isLinkedWorktree: found.root != found.main)
        }
        return answers
    }

    package func runGitCommand(_ command: GitCommand) async throws -> GitCommandResult {
        gitCommands.append(command)
        guard var located = located(command.directory) else {
            return GitCommandResult(status: 128, output: "", message: "fatal: not a git repository")
        }
        let arguments = command.arguments
        switch arguments.first {
        case "show-ref":
            let branch = arguments.last.map { $0.hasPrefix("refs/heads/") ? String($0.dropFirst(11)) : $0 } ?? ""
            let exists = located.repo.branches.contains(branch) || located.repo.linked.values.contains(branch)
            return GitCommandResult(status: exists ? 0 : 1, output: "", message: nil)
        case "worktree" where arguments.dropFirst().first == "add":
            let added = addedWorktree(arguments)
            located.repo.branches.insert(added.branch)
            located.repo.linked[added.path] = added.branch
            repositories[located.main] = located.repo
            return GitCommandResult(status: 0, output: "", message: nil)
        case "worktree" where arguments.dropFirst().first == "remove":
            let path = arguments.last ?? ""
            let forced = arguments.contains("--force")
            if !forced, located.repo.dirty.contains(path) || located.repo.submodules.contains(path) {
                return GitCommandResult(
                    status: 128, output: "",
                    message: "fatal: '\(path)' contains modified or untracked files, use --force to delete it")
            }
            located.repo.linked[path] = nil
            located.repo.dirty.remove(path)
            located.repo.submodules.remove(path)
            repositories[located.main] = located.repo
            return GitCommandResult(status: 0, output: "", message: nil)
        case "worktree" where arguments.contains("--porcelain"):
            return GitCommandResult(status: 0, output: porcelain(located.repo, main: located.main), message: nil)
        case "status":
            let output = located.repo.dirty.contains(command.directory) ? " M file\n" : ""
            return GitCommandResult(status: 0, output: output, message: nil)
        case "submodule":
            let output = located.repo.submodules.contains(command.directory) ? " 160000 submodule\n" : ""
            return GitCommandResult(status: 0, output: output, message: nil)
        default:
            return GitCommandResult(status: 1, output: "", message: "fatal: unsupported")
        }
    }

    private func markDirty(_ path: String) {
        mutateRepository(containing: path) { $0.dirty.insert(path) }
    }

    private func mutateRepository(containing directory: String, _ body: (inout PlantedRepository) -> Void) {
        guard var located = located(directory) else { return }
        body(&located.repo)
        repositories[located.main] = located.repo
    }

    /// The longest planted checkout that is `directory` or contains it.
    /// `/work/my` does not contain `/work/my app`.
    private func located(_ directory: String) -> (main: String, root: String, repo: PlantedRepository)? {
        var best: (main: String, root: String, repo: PlantedRepository)?
        for (main, repo) in repositories {
            let roots = [main] + repo.linked.keys
            for root in roots {
                guard directory == root || directory.hasPrefix(root + "/") else { continue }
                if best == nil || root.count > best?.root.count ?? 0 {
                    best = (main, root, repo)
                }
            }
        }
        return best
    }

    private func addedWorktree(_ arguments: [String]) -> (path: String, branch: String) {
        if let flag = arguments.firstIndex(of: "-b"), flag + 2 < arguments.count {
            return (arguments[flag + 2], arguments[flag + 1])
        }
        return (arguments.dropFirst(2).first ?? "", arguments.last ?? "")
    }

    private func porcelain(_ repo: PlantedRepository, main: String) -> String {
        var blocks = [
            "worktree \(main)",
            "HEAD 1111111111111111111111111111111111111111",
            "branch refs/heads/\(repo.mainBranch)",
        ]
        for (path, branch) in repo.linked.sorted(by: { $0.key < $1.key }) {
            blocks.append("")
            blocks.append("worktree \(path)")
            blocks.append("HEAD 2222222222222222222222222222222222222222")
            blocks.append("branch refs/heads/\(branch)")
        }
        return blocks.joined(separator: "\n") + "\n"
    }

    package func hostPlatform() async throws -> HostPlatform {
        try await helper.hostPlatform()
    }

    /// Seeds one process's environment, name, parent, start, argv and open files for `readProcesses`.
    package func setProcessEnvironment(
        _ variables: [String: String?],
        forProcess pid: Int,
        name: String? = nil,
        parent: Int? = nil,
        start: String = "1",
        argv: [String] = [],
        openFiles: [String] = []
    ) {
        seededProcesses[pid] = SeededProcess(
            variables: variables, name: name, parent: parent, start: start, argv: argv, openFiles: openFiles)
        unavailableProcesses.remove(pid)
    }

    /// Marks `pid`, or every process when nil, unreadable by `readProcesses`.
    package func makeProcessEnvironmentUnavailable(forProcess pid: Int? = nil) {
        if let pid {
            unavailableProcesses.insert(pid)
        } else {
            allProcessesUnavailable = true
        }
    }

    package func readProcesses(_ request: HostProcessReader.Request) async throws -> [String: HostProcessReader.Facts] {
        processReadRequests.append(request)
        processVariableReads.append(contentsOf: request.valuesOf)
        guard !allProcessesUnavailable else { return [:] }

        func listedPane(for pid: Int) -> TmuxInventory.Pane? {
            for (socket, listed) in panes where servers[socket] != nil {
                if let pane = listed.first(where: { $0.processID == pid }) { return pane }
            }
            return nil
        }

        func exists(_ pid: Int) -> Bool {
            seededProcesses[pid] != nil || listedPane(for: pid) != nil
        }

        var walkedPIDs: [Int] = []
        if let root = request.descendantsOf {
            guard let rootPID = Int(root), exists(rootPID) else {
                return [:]
            }
            var queue = [rootPID]
            var seen: Set<Int> = [rootPID]
            while !queue.isEmpty {
                let current = queue.removeFirst()
                let children = seededProcesses.keys.sorted().filter {
                    seededProcesses[$0]?.parent == current && !seen.contains($0)
                }
                for child in children {
                    seen.insert(child)
                    walkedPIDs.append(child)
                    queue.append(child)
                }
            }
        }

        let targetPIDs = Array(
            Set(request.pids.compactMap(Int.init) + walkedPIDs)
        ).sorted()
        var result: [String: HostProcessReader.Facts] = [:]
        for pid in targetPIDs where exists(pid) {
            let key = String(pid)
            var fact = HostProcessReader.Facts()
            let seeded = seededProcesses[pid]
            let pane = listedPane(for: pid)
            let fallback = pane?.command.isEmpty == false ? pane?.command : nil
            let processName = seeded?.name ?? fallback ?? "grok"
            fact.name = processName
            fact.parent = String(seeded?.parent ?? 1)
            if request.descendantsOf == key {
                fact.descendants = .value(walkedPIDs.map(String.init))
            }
            let readable = !unavailableProcesses.contains(pid)
            if request.readsStart {
                fact.start = .value(seeded?.start ?? "1")
            }
            for variable in request.valuesOf {
                if !readable {
                    fact.variables[variable] = .unavailable
                } else if let entry = seeded?.variables[variable] {
                    fact.variables[variable] = entry.map(HostProcessReader.Variable.value) ?? .unset
                } else {
                    fact.variables[variable] = .unset
                }
            }
            if !request.namesOf.isEmpty {
                if !readable {
                    fact.nonEmptyNames = .unavailable
                } else {
                    let names = Set(request.namesOf.filter { seeded?.variables[$0]??.isEmpty == false })
                    fact.nonEmptyNames = .value(names)
                }
            }
            if request.readsOpenFiles {
                fact.openFiles = readable ? .value(seeded?.openFiles ?? []) : .unavailable
            }
            if request.readsArguments {
                let argv = (seeded?.argv.isEmpty == false ? seeded?.argv : nil)
                    ?? pane?.foregroundArguments
                    ?? [processName]
                fact.arguments = readable
                    ? .value(Set(request.argumentsAmong).intersection(argv))
                    : .unavailable
                if request.preservesArgumentOrder, !argv.isEmpty {
                    fact.argumentVector = readable
                        ? .value(argv.map {
                            request.argumentsAmong.contains($0) ? $0 : $0.hasPrefix("-") ? "-" : ""
                        })
                        : .unavailable
                }
            }
            result[key] = fact
        }
        return result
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

    /// The Helper's `locate` script, or a placement of Heeler's hook files.
    private func hookFilesAnswer(to script: String) async -> GitExecResult? {
        guard let first = script.split(separator: "\n").first, first.hasPrefix("printf '%s begin\\n' '") else {
            return nil
        }
        let nonce = String(first.dropFirst("printf '%s begin\\n' '".count).prefix { $0 != "'" })
        let framed = { (lines: [String]) in
            Self.succeeded((["\(nonce) begin"] + lines + ["\(nonce) end"]).joined(separator: "\n") + "\n")
        }
        if script.contains("printf 'data %s\\n'") {
            log.append("locate")
            return framed(["home \(Self.home)", "data \(dataHome)", "config \(Self.home)/.config"])
        }
        let delimiter = "__HEELER_FILE_\(nonce)"
        guard script.contains(delimiter) else { return nil }
        log.append("place hook files")
        if refusesHookFiles { return Self.failed("mkdir: Permission denied\n") }
        var path: String?
        var lines: [Substring] = []
        for line in script.split(separator: "\n", omittingEmptySubsequences: false) {
            if let open = path {
                if line == delimiter {
                    await helper.seedFile(open, Data((lines.joined(separator: "\n") + "\n").utf8))
                    path = nil
                    lines = []
                } else {
                    lines.append(line)
                }
            } else if line.hasPrefix("  __h_put ") {
                path = Self.words(of: String(line)).dropFirst().first
            }
        }
        return framed([])
    }

    /// Discovery's markers, with the programs a test listed and OpenCode's
    /// version when one was set. The nonce is the hex after the begin marker.
    private func discoveryAnswer(in script: String) -> String? {
        let begin = "__HEELER_AGENTS_BEGIN_"
        guard let range = script.range(of: begin) else { return nil }
        let nonce = script[range.upperBound...].prefix { $0.isHexDigit }
        guard !nonce.isEmpty else { return nil }
        var lines = ["", "\(begin)\(nonce)"]
        lines += installedExecutables.map { "agent \($0)" }
        lines.append("version \(openCodeVersion ?? "")")
        lines.append("__HEELER_AGENTS_END_\(nonce)")
        return lines.joined(separator: "\n") + "\n"
    }

    /// A named Agent captures tmux's launch receipt before it records the name.
    package static func namedLaunchLine(in body: String) -> String? {
        let prefix = "made=$("
        let suffix = #") || exit "$?""#
        guard let line = body.split(separator: "\n").first(where: { $0.hasPrefix(prefix) && $0.hasSuffix(suffix) }) else { return nil }
        return String(line.dropFirst(prefix.count).dropLast(suffix.count))
    }

    package static func launchLine(in body: String) -> String? {
        namedLaunchLine(in: body)
            ?? body.split(separator: "\n").first { $0.hasPrefix("exec ") }.map(String.init)
    }

    /// One `TmuxLaunch` script against the server named in it. With `-N` and no
    /// server, tmux exits. Without `-N`, only `new-session` starts one. The
    /// login wrapper is undone first, the way the probe's answer reads its body.
    private func apply(_ script: String) async -> GitExecResult {
        let body = Self.commandBody(script)
        let socket = Self.assigned("s", in: body)
        let executable = Self.assigned("t", in: body)
        if let batched = applyEnvironmentBatch(body, socket: socket, executable: executable) {
            return batched
        }
        if let batched = await applyBatchedErrCommands(body, socket: socket, executable: executable) {
            return batched
        }
        let capturePrefix = "e=$("
        let captureSuffix = ") || exit \"$?\""
        let commandLine: String
        let filtersEnvironmentOnHost: Bool
        if let launch = Self.launchLine(in: body) {
            commandLine = launch
            filtersEnvironmentOnHost = false
        } else if let capturedLine = body.split(separator: "\n").first(where: {
            $0.hasPrefix(capturePrefix) && $0.hasSuffix(captureSuffix)
        }) {
            commandLine = String(capturedLine.dropFirst(capturePrefix.count).dropLast(captureSuffix.count))
            filtersEnvironmentOnHost = body.contains("LC_ALL=C awk ")
        } else {
            return Self.failed("tmux: The command failed.\n")
        }
        let groups = Self.commandGroups(of: commandLine)
        guard let first = groups.first, let invocation = Self.invocation(of: first) else {
            return Self.failed("tmux: The command failed.\n")
        }
        let knownExecutable = executables[executable] != nil
        if servers[socket] == nil || !knownExecutable {
            guard invocation.subcommand == "new-session", !invocation.hasN, knownExecutable else {
                return Self.failed("no server running\n")
            }
            servers[socket] = Self.instance
            if panes[socket] == nil { panes[socket] = [] }
        }
        if groups.count == 1, invocation.subcommand == "show-environment" {
            return environmentListing(
                on: socket, invocation: invocation, filteredOnHost: filtersEnvironmentOnHost)
        }
        var listed = panes[socket] ?? []
        var stdout = ""
        var didMutate = false
        for group in groups {
            guard let invocation = Self.invocation(of: group) else {
                return Self.failed("tmux: The command failed.\n")
            }
            let result: GitExecResult
            switch invocation.subcommand {
            case "display-message":
                result = displayStatus(in: listed, invocation, socket: socket)
            case "capture-pane":
                result = capturePane(in: listed, invocation, socket: socket)
            case "if-shell":
                didMutate = true
                result = applyIfShell(&listed, invocation, socket: socket)
            default:
                didMutate = true
                result = mutate(&listed, invocation, socket: socket)
            }
            guard result.exitStatus == 0 else { return result }
            stdout += String(decoding: result.stdout, as: UTF8.self)
        }
        if didMutate {
            panes[socket] = listed
            await printChanges(on: socket)
        }
        return Self.succeeded(stdout)
    }

    private func applyEnvironmentBatch(_ body: String, socket: String, executable: String) -> GitExecResult? {
        let nonce = Self.assigned("n", in: body)
        let globalHeaderLine = "printf '%s global\\n' \"$n\""
        let sessionHeaderPrefix = "printf '%s session %s\\n' \"$n\" "
        let capturePrefix = "e=$("
        let captureSuffix = ") || exit \"$?\""
        guard !nonce.isEmpty, body.contains(globalHeaderLine) else { return nil }
        guard servers[socket] != nil, executables[executable] != nil else {
            return Self.failed("no server running\n")
        }
        let filtersEnvironmentOnHost = body.contains("LC_ALL=C awk ")
        var stdout = ""
        for rawLine in body.split(separator: "\n") {
            let line = String(rawLine)
            if line == globalHeaderLine {
                stdout += "\(nonce) global\n"
            } else if line.hasPrefix(sessionHeaderPrefix) {
                let rawTarget = String(line.dropFirst(sessionHeaderPrefix.count))
                let target = Self.words(of: rawTarget).first ?? rawTarget
                stdout += "\(nonce) session \(target)\n"
            } else if line.hasPrefix(capturePrefix), line.hasSuffix(captureSuffix) {
                let commandLine = String(line.dropFirst(capturePrefix.count).dropLast(captureSuffix.count))
                let groups = Self.commandGroups(of: commandLine)
                guard groups.count == 1, let first = groups.first,
                    let invocation = Self.invocation(of: first),
                    invocation.subcommand == "show-environment"
                else {
                    return Self.failed("tmux: The command failed.\n")
                }
                let result = environmentListing(
                    on: socket, invocation: invocation, filteredOnHost: filtersEnvironmentOnHost)
                guard result.exitStatus == 0 else { return result }
                stdout += String(decoding: result.stdout, as: UTF8.self)
            }
        }
        return Self.succeeded(stdout)
    }

    private func applyBatchedErrCommands(
        _ body: String, socket: String, executable: String
    ) async -> GitExecResult? {
        let capturePrefix = "err=$("
        let captureSuffix = " 2>&1 >/dev/null); st=$?"
        let commandLines = body.split(separator: "\n").compactMap { rawLine -> String? in
            guard rawLine.hasPrefix(capturePrefix), rawLine.hasSuffix(captureSuffix) else { return nil }
            return String(rawLine.dropFirst(capturePrefix.count).dropLast(captureSuffix.count))
        }
        guard !commandLines.isEmpty else { return nil }
        guard servers[socket] != nil, executables[executable] != nil else {
            return Self.failed("no server running\n")
        }
        var listed = panes[socket] ?? []
        var didMutate = false
        var failedResult: GitExecResult?
        for commandLine in commandLines {
            let groups = Self.commandGroups(of: commandLine)
            guard !groups.isEmpty else { return Self.failed("tmux: The command failed.\n") }
            for group in groups {
                guard let invocation = Self.invocation(of: group) else {
                    return Self.failed("tmux: The command failed.\n")
                }
                let result: GitExecResult
                switch invocation.subcommand {
                case "display-message":
                    result = displayStatus(in: listed, invocation, socket: socket)
                case "capture-pane":
                    result = capturePane(in: listed, invocation, socket: socket)
                case "if-shell":
                    didMutate = true
                    result = applyIfShell(&listed, invocation, socket: socket)
                default:
                    didMutate = true
                    result = mutate(&listed, invocation, socket: socket)
                }
                if result.exitStatus != 0 {
                    let err = String(decoding: result.stderr, as: UTF8.self)
                    if !err.contains("can't find session:"), !err.contains("can't find target:") {
                        failedResult = result
                    }
                    break
                }
            }
        }
        if didMutate {
            panes[socket] = listed
            await printChanges(on: socket)
        }
        return failedResult ?? Self.succeeded("")
    }

    private func capturePane(
        in listed: [TmuxInventory.Pane], _ invocation: Invocation, socket: String
    ) -> GitExecResult {
        if failingCaptures > 0 {
            failingCaptures -= 1
            return Self.failed("can't find pane: \(invocation.target ?? "")\n")
        }
        guard let target = invocation.target,
            let pane = listed.first(where: { $0.paneID == target })
        else { return Self.failed("can't find pane: \(invocation.target ?? "")\n") }
        let rows: [String]
        if let explicit = screens[socket]?[pane.paneID] {
            rows = Array(explicit.prefix(pane.height))
                + Array(repeating: "", count: max(0, pane.height - explicit.count))
        } else {
            rows = Array(repeating: "", count: pane.height)
        }
        return Self.succeeded(Self.lines(rows))
    }

    /// `display-message -p`: `#{q:@heeler-status} .` or `#{pid}:#{start_time}`, plus a newline.
    private func displayStatus(
        in listed: [TmuxInventory.Pane], _ invocation: Invocation, socket: String
    ) -> GitExecResult {
        guard let target = invocation.target,
            let pane = listed.first(where: { $0.paneID == target })
        else { return Self.failed("can't find pane: \(invocation.target ?? "")\n") }
        switch invocation.arguments {
        case ["#{q:@heeler-status} ."]:
            return Self.succeeded("\(TmuxLoopText.quoted(pane.status)) .\n")
        case ["#{pid}:#{start_time}"]:
            guard let instance = servers[socket] else { return Self.failed("no server running\n") }
            return Self.succeeded("\(instance.pid):\(instance.startTime)\n")
        default:
            return Self.failed("unknown command: display-message\n")
        }
    }

    /// `if-shell -F` comparing `@heeler-status`, `#{pid}:#{start_time}`, or an
    /// unattached `@heeler-attach` session check. A false compare changes nothing
    /// and still succeeds, so the display after it shows who won.
    private func applyIfShell(
        _ listed: inout [TmuxInventory.Pane], _ invocation: Invocation, socket: String
    ) -> GitExecResult {
        guard let target = invocation.target,
            let index = listed.firstIndex(where: { $0.paneID == target || $0.sessionID == target }),
            invocation.arguments.count >= 2
        else { return Self.failed("can't find target: \(invocation.target ?? "")\n") }
        let format = invocation.arguments[0]
        let statusPrefix = "#{==:#{@heeler-status},"
        let instancePrefix = "#{==:#{pid}:#{start_time},"
        let unattachedAttachPrefix = "#{&&:#{==:#{pid}:#{start_time},"
        let unattachedAttachSuffix = "},#{&&:#{==:#{session_attached},0},#{!=:#{@heeler-attach},}}}"
        let matches: Bool
        if format.hasPrefix(statusPrefix), format.hasSuffix("}") {
            let expected = String(format.dropFirst(statusPrefix.count).dropLast())
            matches = listed[index].status == expected
        } else if format.hasPrefix(instancePrefix), format.hasSuffix("}") {
            let expected = String(format.dropFirst(instancePrefix.count).dropLast())
            let actual = servers[socket].map { "\($0.pid):\($0.startTime)" } ?? ""
            matches = actual == expected
        } else if format.hasPrefix(unattachedAttachPrefix), format.hasSuffix(unattachedAttachSuffix) {
            let expected = String(
                format.dropFirst(unattachedAttachPrefix.count).dropLast(unattachedAttachSuffix.count))
            let actual = servers[socket].map { "\($0.pid):\($0.startTime)" } ?? ""
            let sessionID = listed[index].sessionID
            let sessionName = listed[index].sessionName
            let isAttached =
                controlClients.values.contains {
                    $0.socket == socket && ($0.sessionID == sessionID || $0.sessionName == sessionName)
                }
                || (desktopClients[socket] ?? []).contains {
                    $0.sessionID == sessionID || $0.sessionName == sessionName
                }
            let hasAttachMark = !listed[index].attachMark.isEmpty
            matches = actual == expected && !isAttached && hasAttachMark
        } else {
            return Self.failed("unknown command: if-shell\n")
        }
        guard matches else { return Self.succeeded("") }
        for words in Self.commandList(of: invocation.arguments[1]) {
            guard let inner = Self.invocation(of: words) else {
                return Self.failed("unknown command: if-shell\n")
            }
            let result = mutate(&listed, inner, socket: socket)
            guard result.exitStatus == 0 else { return result }
        }
        return Self.succeeded("")
    }

    /// The exec line's tmux commands. A quoted `;` stays inside its word; a
    /// word that is only `;` starts the next command, as tmux's argv does.
    private static func commandGroups(of line: String) -> [[String]] {
        var groups: [[String]] = []
        var current: [String] = []
        for word in words(of: line) {
            if word == ";" {
                if !current.isEmpty {
                    groups.append(current)
                    current = []
                }
            } else {
                current.append(word)
            }
        }
        if !current.isEmpty { groups.append(current) }
        return groups
    }

    /// `show-environment` does not change the panes. `-g` is the global list.
    /// `-t` answers only for a session id that is listed or planted; a name
    /// is `can't find session`. When the script filters `show-environment -s`
    /// on the Host, only POSIX `NAME` and `-NAME` lines cross back.
    private func environmentListing(
        on socket: String, invocation: Invocation, filteredOnHost: Bool
    ) -> GitExecResult {
        if let status = showEnvironmentStatus {
            return GitExecResult(stdout: Data(), stderr: Data("show-environment failed\n".utf8), exitStatus: status)
        }
        let entries: [String]
        if invocation.global, invocation.target == nil {
            entries = globalEnvironment[socket] ?? []
        } else {
            guard let target = invocation.target, target.hasPrefix("$"),
                (panes[socket] ?? []).contains(where: { $0.sessionID == target })
                    || sessionEnvironment[socket]?[target] != nil
            else { return Self.failed("can't find session: \(invocation.target ?? "")\n") }
            entries = sessionEnvironment[socket]?[target] ?? []
        }
        guard filteredOnHost, invocation.shellFormat else {
            return Self.succeeded(Self.lines(entries))
        }
        return Self.succeeded(Self.lines(entries.compactMap(Self.filteredEnvironmentEntry)))
    }

    private static func filteredEnvironmentEntry(_ entry: String) -> String? {
        if let equals = entry.firstIndex(of: "=") {
            let name = String(entry[..<equals])
            return UsageAccountFile.isVariable(name) ? name : nil
        }
        guard entry.hasPrefix("-") else { return nil }
        let name = String(entry.dropFirst())
        return UsageAccountFile.isVariable(name) ? "-\(name)" : nil
    }

    private static func lines(_ lines: [String]) -> String {
        guard !lines.isEmpty else { return "" }
        return lines.joined(separator: "\n") + "\n"
    }

    private func mutate(
        _ listed: inout [TmuxInventory.Pane], _ invocation: Invocation, socket: String
    ) -> GitExecResult {
        switch invocation.subcommand {
        case "new-window":
            guard let target = invocation.target,
                let session = listed.first(where: { $0.sessionID == target || $0.sessionName == target })
            else { return Self.failed("can't find session: \(invocation.target ?? "")\n") }
            var pane = makePane(
                sessionID: session.sessionID, sessionName: session.sessionName,
                windowIndex: (listed.filter { $0.sessionID == session.sessionID }.map(\.windowIndex).max() ?? -1) + 1,
                directory: invocation.directory, program: invocation.program, in: listed)
            // A session option shows on every pane the session gains.
            if let mark = listed.first(where: { $0.sessionID == session.sessionID && !$0.worktree.isEmpty })?.worktree {
                pane.worktree = mark
            }
            listed.append(pane)
            return Self.succeeded("\(pane.paneID) \(pane.windowID)\n")
        case "new-session":
            let explicit = invocation.name.flatMap { $0.isEmpty ? nil : $0 }
            let sessionName = explicit ?? Self.numberedSessionName(in: listed)
            if explicit != nil, listed.contains(where: { $0.sessionName == sessionName }) {
                return Self.failed("duplicate session: \(sessionName)\n")
            }
            let pane = makePane(
                sessionID: "$\(Self.nextNumber(prefix: "$", in: listed))", sessionName: sessionName,
                windowIndex: 0, directory: invocation.directory, program: invocation.program, in: listed)
            listed.append(pane)
            return Self.succeeded(
                "\(pane.paneID) \(pane.windowID) \(pane.sessionID) \(TmuxLoopText.quoted(pane.sessionName)) .\n")
        case "rename-session":
            guard let target = invocation.target, let label = invocation.name, !label.isEmpty else {
                return Self.failed("tmux: The command failed.\n")
            }
            let matchesID = listed.contains { $0.sessionID == target }
            var renamed = false
            for index in listed.indices {
                let matches = matchesID ? listed[index].sessionID == target : listed[index].sessionName == target
                guard matches else { continue }
                listed[index].sessionName = label
                renamed = true
            }
            guard renamed else { return Self.failed("can't find session: \(target)\n") }
            return Self.succeeded("")
        case "kill-pane":
            guard let target = invocation.target else { return Self.failed("tmux: The command failed.\n") }
            let before = listed.count
            listed.removeAll { $0.paneID == target }
            guard listed.count < before else { return Self.failed("can't find pane: \(target)\n") }
            for path in dirtyAfterKill {
                markDirty(path)
            }
            return Self.succeeded("")
        case "set-option":
            if invocation.paneOption {
                guard let target = invocation.target, target.hasPrefix("%"),
                    invocation.arguments.count >= 2,
                    let index = listed.firstIndex(where: { $0.paneID == target })
                else { return Self.failed("can't find pane: \(invocation.target ?? "")\n") }
                switch invocation.arguments[0] {
                case "@heeler-status":
                    listed[index].status = invocation.arguments[1]
                case "@heeler-ask":
                    asks[socket, default: [:]][target] = invocation.arguments[1]
                case "@heeler-session":
                    listed[index].agentSession = invocation.arguments[1]
                case "@heeler-chat":
                    listed[index].chatPick = invocation.arguments[1]
                default:
                    return Self.failed("unknown command: set-option\n")
                }
                return Self.succeeded("")
            }
            guard let target = invocation.target, target.hasPrefix("$"),
                invocation.arguments.first == "@heeler-worktree",
                invocation.arguments.count >= 2
            else { return Self.failed("can't find session: \(invocation.target ?? "")\n") }
            let value = invocation.arguments[1]
            var marked = false
            for index in listed.indices where listed[index].sessionID == target {
                listed[index].worktree = value
                marked = true
            }
            guard marked else { return Self.failed("can't find session: \(target)\n") }
            return Self.succeeded("")
        case "kill-window":
            guard let target = invocation.target else { return Self.failed("tmux: The command failed.\n") }
            let before = listed.count
            listed.removeAll { $0.windowID == target }
            guard listed.count < before else { return Self.failed("can't find window: \(target)\n") }
            return Self.succeeded("")
        case "kill-session":
            guard let target = invocation.target else { return Self.failed("tmux: The command failed.\n") }
            let before = listed.count
            listed.removeAll { $0.sessionID == target || "=\($0.sessionName)" == target || $0.sessionName == target }
            guard listed.count < before else { return Self.failed("can't find session: \(target)\n") }
            return Self.succeeded("")
        default:
            return Self.failed("unknown command: \(invocation.subcommand)\n")
        }
    }

    /// The pane a `new-window` or `new-session` adds. An empty program is the
    /// user's shell. An agent program drops the four shell-wrapper words, so
    /// the foreground is the program tmux execs.
    private func makePane(
        sessionID: String, sessionName: String, windowIndex: Int, directory: String?, program: [String],
        in listed: [TmuxInventory.Pane]
    ) -> TmuxInventory.Pane {
        let agent = program.isEmpty ? [] : Array(program.dropFirst(min(4, program.count)))
        let executable = agent.first ?? (program.isEmpty ? shell : program[0])
        let command = String(executable.split(separator: "/").last ?? Substring(executable))
        let arguments = program.isEmpty ? [shell] : (agent.isEmpty ? program : agent)
        nextProcessID += 1
        return .make(
            session: Self.number(sessionID) ?? 0, sessionName: sessionName,
            window: Self.nextNumber(prefix: "@", in: listed), windowIndex: windowIndex,
            windowName: command, pane: Self.nextNumber(prefix: "%", in: listed),
            processID: nextProcessID, command: command, path: directory ?? "/", arguments: arguments)
    }

    private struct Invocation {
        package var hasN = false
        package var global = false
        package var shellFormat = false
        package var paneOption = false
        package var subcommand = ""
        package var target: String?
        package var directory: String?
        package var name: String?
        package var program: [String] = []
        package var arguments: [String] = []
    }

    /// The exec line's tmux command. `-N` counts only before the subcommand.
    /// A rename's new name is the word after `--` (itself possibly `--`), or,
    /// in an older script, the word after `-t` when that word is not a flag.
    /// Anywhere else, `--` starts the program.
    private static func invocation(of words: [String]) -> Invocation? {
        let commands = [
            "new-window", "new-session", "rename-session", "kill-pane", "kill-window", "kill-session",
            "show-environment", "set-option", "if-shell", "display-message", "capture-pane",
        ]
        guard let index = words.firstIndex(where: { commands.contains($0) }) else { return nil }
        var parsed = Invocation(hasN: words[..<index].contains("-N"), subcommand: words[index])
        var cursor = index + 1
        while cursor < words.count {
            let word = words[cursor]
            if word == "--" {
                if parsed.subcommand == "rename-session", cursor + 1 < words.count {
                    parsed.name = words[cursor + 1]
                } else {
                    parsed.program = Array(words[(cursor + 1)...])
                }
                break
            }
            switch word {
            case "-g":
                parsed.global = true
                cursor += 1
            case "-p":
                parsed.paneOption = true
                cursor += 1
            case "-s" where parsed.subcommand == "show-environment":
                parsed.shellFormat = true
                cursor += 1
            case "-t", "-c", "-s":
                guard cursor + 1 < words.count else { return parsed }
                let value = words[cursor + 1]
                switch word {
                case "-t": parsed.target = value
                case "-c": parsed.directory = value
                case "-s": parsed.name = value
                default: break
                }
                cursor += 2
                if parsed.subcommand == "rename-session", word == "-t", cursor < words.count,
                    !words[cursor].hasPrefix("-")
                {
                    parsed.name = words[cursor]
                    cursor += 1
                }
            default:
                if !word.hasPrefix("-") { parsed.arguments.append(word) }
                cursor += 1
            }
        }
        return parsed
    }

    /// The script tmux runs. A Linux start stores it in `__heeler_tmux_start`
    /// as one single-quoted word, with each quote written `'\\''`.
    package static func commandBody(_ script: String) -> String {
        let marker = "__heeler_tmux_start="
        guard let start = script.range(of: marker) else { return script }
        var index = start.upperBound
        guard index < script.endIndex, script[index] == "'" else { return script }
        index = script.index(after: index)
        var value = ""
        while index < script.endIndex {
            if script[index] == "'" {
                let escaped = script.index(index, offsetBy: 4, limitedBy: script.endIndex)
                if let escaped, script[index..<escaped] == "'\\''" {
                    value.append("'")
                    index = escaped
                    continue
                }
                break
            }
            value.append(script[index])
            index = script.index(after: index)
        }
        return value
    }

    private static func nextNumber(prefix: Character, in panes: [TmuxInventory.Pane]) -> Int {
        let used = Set(panes.compactMap { pane -> Int? in
            let id: String
            switch prefix {
            case "%": id = pane.paneID
            case "@": id = pane.windowID
            case "$": id = pane.sessionID
            default: return nil
            }
            guard id.first == prefix else { return nil }
            return Int(id.dropFirst())
        })
        var number = 0
        while used.contains(number) { number += 1 }
        return number
    }

    /// The first free decimal name, starting from how many sessions there are.
    /// One session already listed is named `1`, and none is named `0`.
    private static func numberedSessionName(in panes: [TmuxInventory.Pane]) -> String {
        let used = Set(panes.map(\.sessionName))
        var number = Set(panes.map(\.sessionID)).count
        while used.contains(String(number)) { number += 1 }
        return String(number)
    }

    private static func number(_ id: String) -> Int? {
        guard let first = id.first, "$%@".contains(first) else { return nil }
        return Int(id.dropFirst())
    }

    private static func failed(_ text: String) -> GitExecResult {
        GitExecResult(stdout: Data(), stderr: Data(text.utf8), exitStatus: 1)
    }

    private static func succeeded(_ text: String) -> GitExecResult {
        GitExecResult(stdout: Data(text.utf8), stderr: Data(), exitStatus: 0)
    }

    package func runTmuxProbe(_ script: Data, throughLoginShell: Bool) async throws -> GitExecResult {
        let body = String(decoding: script, as: UTF8.self)
        log.append(throughLoginShell ? "probe login" : "probe stored")
        scripts.append(body)
        if !failures.isEmpty { throw failures.removeFirst() }
        if !nextAnswers.isEmpty { return nextAnswers.removeFirst() }
        return GitExecResult(stdout: Data(answer(to: body).utf8), stderr: Data(), exitStatus: 0)
    }

    /// What the probe prints for the script's own request.
    private func answer(to script: String) -> String {
        // Through the login shell the body travels as one quoted word.
        let body = script.replacingOccurrences(of: "'\\''", with: "'")
            .replacingOccurrences(of: "__heeler_tmux_probe='", with: "")
        func assigned(_ name: String) -> String { Self.assigned(name, in: body) }
        let nonce = Self.nonce(in: body)
        let asked = assigned("t")
        let socket = assigned("s")
        let name = assigned("n")
        let executable = asked.isEmpty ? loginExecutable : (executables[asked] == nil ? nil : asked)
        var lines = ["", "\(nonce) tmux begin", "kernel \(kernel)", "shell \(shell)"]
        if let executable, let version = executables[executable] {
            lines += ["executable \(executable)", "version \(version)"]
        }
        if socket.isEmpty { lines.append("directory \(loginDirectory)") }
        let target = socket.isEmpty && !name.isEmpty ? Self.socketPath(name, in: loginDirectory) : socket
        if executable != nil, !target.isEmpty {
            if let instance = servers[target] { lines.append("instance \(instance.pid) \(instance.startTime)") }
        } else if executable != nil {
            let prefix = loginDirectory + "/"
            lines += servers.keys.filter { $0.hasPrefix(prefix) }.sorted().map { "socket \($0.dropFirst(prefix.count))" }
        }
        return (lines + ["", "\(nonce) tmux end", ""]).joined(separator: "\n")
    }

    private static func nonce(in script: String) -> String {
        guard let end = script.range(of: " tmux begin")?.lowerBound else { return "" }
        return String(script[..<end].reversed().prefix { $0 != "'" && $0 != "\n" }.reversed())
    }

    // MARK: Detection

    package func corePlatform() async throws -> HostPlatform { .posix }

    package func runWindowsCommand(_ command: String, for purpose: WindowsHostExec) async throws -> GitExecResult {
        throw TransportError.hostFeatureUnavailable(feature: "native Windows")
    }

    /// A Host with neither herdr nor a core: only the tmux part finds anything.
    package func runServerKindDetection(_ script: Data) async throws -> GitExecResult {
        let body = String(decoding: script, as: UTF8.self)
        log.append("detection")
        scripts.append(body)
        if !failures.isEmpty { throw failures.removeFirst() }
        let marker = "herdr-tui begin\\n' '"
        let nonce = body.range(of: marker).map { String(body[$0.upperBound...].prefix { $0 != "'" }) } ?? ""
        var printed = "\n\(nonce) herdr-tui begin\n\n\(nonce) herdr-tui status 127\n"
        printed += answer(to: body)
        if body.contains("__session=") {
            printed += ["\(nonce) begin", "kernel \(kernel)", "default /home/dev/.herdr-core.sock", "socket-file 0", "\(nonce) end", ""]
                .joined(separator: "\n")
        }
        return GitExecResult(stdout: Data(printed.utf8), stderr: Data(), exitStatus: 0)
    }
}

/// One inventory loop's exec on a scripted Host: what the loop printed, read
/// in the pieces it was printed in.
package actor ScriptedTmuxLoopChannel: WindowsTerminalExecChannel {
    private var chunks: [Data] = []
    private var ended = false
    private var failure: TransportError?
    private var closed = false
    private var waiter: (id: UInt64, continuation: CheckedContinuation<Data?, any Error>)?
    private var nextWaiter: UInt64 = 0
    private let onWrite: @Sendable (Data) async -> Void
    private let onClose: @Sendable () async -> Void
    /// Everything written to the exec's input, a write each.
    package private(set) var written: [Data] = []
    package var isClosed: Bool { closed }

    package init(
        onWrite: @escaping @Sendable (Data) async -> Void = { _ in },
        onClose: @escaping @Sendable () async -> Void
    ) {
        self.onWrite = onWrite
        self.onClose = onClose
    }

    package func send(_ data: Data) {
        guard !ended, failure == nil, !closed else { return }
        if let waiting = waiter {
            waiter = nil
            waiting.continuation.resume(returning: data)
        } else {
            chunks.append(data)
        }
    }

    /// The exec ended on the Host: what it printed is read, then nothing.
    package func finish() {
        ended = true
        if let waiting = waiter {
            waiter = nil
            waiting.continuation.resume(returning: nil)
        }
    }

    package func fail(_ error: TransportError) {
        failure = error
        chunks = []
        if let waiting = waiter {
            waiter = nil
            waiting.continuation.resume(throwing: error)
        }
    }

    package func write(_ data: Data, timeout: Duration) async throws {
        if let failure { throw failure }
        guard !closed, !ended else { throw TransportError.channelFailed(detail: "the exec ended") }
        written.append(data)
        await onWrite(data)
    }

    package func read(maximumBytes: Int, timeout: Duration) async throws -> Data? {
        if let failure { throw failure }
        if !chunks.isEmpty { return chunks.removeFirst() }
        if ended || closed { return nil }
        nextWaiter += 1
        let id = nextWaiter
        let timer = Task { [weak self] in
            try await Task.sleep(for: timeout)
            await self?.timeOut(id)
        }
        defer { timer.cancel() }
        return try await withCheckedThrowingContinuation { waiter = (id, $0) }
    }

    private func timeOut(_ id: UInt64) {
        guard let waiting = waiter, waiting.id == id else { return }
        waiter = nil
        waiting.continuation.resume(throwing: TransportError.timedOut)
    }

    package func exitStatus(timeout: Duration) async throws -> Int32 { 0 }

    package func close(timeout: Duration) async throws {
        guard !closed else { return }
        closed = true
        if let waiting = waiter {
            waiter = nil
            waiting.continuation.resume(returning: nil)
        }
        await onClose()
    }
}
