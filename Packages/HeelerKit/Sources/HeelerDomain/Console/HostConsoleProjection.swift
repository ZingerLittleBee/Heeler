import Foundation
import HeelerExtensionCore
import HeelerCore
import HeelerChatCore
import HeelerTransport

/// One Host's Console projection. It owns snapshot-then-delta convergence,
/// subscription changes, retry, Host RPC follow-ups and the EventsSession
/// that supplies them. ConsoleStore only aggregates the
/// resulting rows and observable Host state.
@MainActor
package final class HostConsoleProjection: ConsoleHostProjection {
    package let host: Host
    package let session: EventsSession

    package private(set) var agentsByPane: [String: ConsoleAgent] = [:]
    /// Display-only metadata for a selected detail during recovery. Never
    /// used as live inventory, and replaced even by an empty fresh snapshot.
    package private(set) var lastKnownAgentsByPane: [String: ConsoleAgent] = [:]
    package private(set) var terminalsByPane: [String: ConsoleTerminal] = [:]
    package private(set) var workspaces: [ConsoleWorkspace] = []
    package private(set) var status: EventsSessionStatus?
    /// The failure that last stopped automatic recovery, retained after the
    /// next activation begins and discarded when that activation resolves.
    /// See Standing Failure in `CONTEXT.md`.
    package private(set) var standingFailure: TransportError?
    /// The last herdr `ping` round trip measured on the Host's *current*
    /// connection, mirrored from `EventsSession.currentLatency` so a
    /// measurement never outlives the connection that proved it.
    package private(set) var latency: Duration?
    package private(set) var isCheckingConnection = false
    /// The catalog route the current connection reached, mirrored from
    /// `EventsSession.currentRouteID` exactly as `latency` is.
    package private(set) var routeID: UUID?
    package private(set) var syncError: String?
    package let leakedEnvironmentNames: Set<String> = []
    package private(set) var transportGeneration: UInt64 = 0
    private var batchlessTransportGeneration: UInt64?
    package private(set) var sidebarRevision: UInt64 = 0
    package private(set) var sidebarLayoutRevision: UInt64 = 0
    /// Labels are herdr-core's; a Herdr TUI Pane has none.
    package let terminalLabelKeys: [String] = []
    /// A Herdr TUI inventory names no core, so no detail here ever leaves one,
    /// and the two answers below are never read.
    package let keepsDetailsToInventory = false
    package var leftInventoryMessage: String { TerminalStatusPresentation.coreGoneMessage }
    package var leftInventoryError: TransportError { .herdrCoreTerminalGone }
    /// Whether the Host's current connection generation has produced a
    /// snapshot. `.connected` arrives before that request completes, so an
    /// empty projection in this window means "unknown", not "no Agents".
    package private(set) var isAwaitingSnapshot = true
    /// The Transport the applied snapshot was requested on. A silent
    /// replacement keeps the inventory, which stays presentable but is no
    /// longer proof of the Host's state.
    private var snapshotTransportGeneration: UInt64?
    /// Whether input must wait: unlike `isAwaitingSnapshot`, this also covers
    /// a connection replaced without any non-connected status.
    package var isAwaitingFreshSnapshot: Bool {
        isAwaitingSnapshot || snapshotTransportGeneration != session.currentTransportGeneration
    }
    /// Stable success surfaces keyed by every Agent that belonged to the
    /// exact validated worktree at dispatch.
    package var removedWorktreesByAgent: [ConsoleAgent.ID: WorktreeRemovalReceipt] {
        worktreeRemovalReceiptsByAgent.mapValues(\.receipt)
    }

    private struct WorktreeRemovalReceiptRecord {
        let receipt: WorktreeRemovalReceipt
        let snapshotRequestGeneration: UInt64
    }

    private struct WorktreeRemovalOperation {
        enum Phase {
            case preparing
            case dispatched(snapshotRequestGeneration: UInt64)
            case unconfirmed(snapshotRequestGeneration: UInt64)
        }

        let request: WorktreeRemovalRequest
        var affectedAgentIDs: Set<ConsoleAgent.ID> = []
        var phase: Phase = .preparing
    }

    private struct InFlightFocus {
        let id: UUID
        let epoch: UInt64
        let task: Task<Void, any Error>
    }

    private struct WindowsDroid: Equatable {
        let launcher: Int
        let pid, start, home: String
    }

    private static let eventResyncDebounce: Duration = .milliseconds(200)
    private let snapshotRetryDelay: Duration
    private let onLatencyChange: (@MainActor @Sendable () -> Void)?
    private let onApprovalSignal: (@MainActor @Sendable () -> Void)?
    private var approvalLabels: [String: String] = [:]
    private let onChange: @MainActor @Sendable () -> Void
    private var appliedLayoutEpoch: UInt64?
    private var forceNextSidebarLayoutRead = false
    private var consumeTask: Task<Void, Never>?
    private var latencyTask: Task<Void, Never>?
    private var terminalTransportTask: Task<Void, Never>?
    private var resyncTask: Task<Void, Never>?
    private var resyncDebounceTask: Task<Void, Never>?
    private var resyncRetryTask: Task<Void, Never>?
    private var resyncPending = false
    /// Invalidates snapshot work that crossed a disconnected state. A request
    /// already in flight may still return after its Host drops, but its stale
    /// rows must never repopulate the Console.
    private var snapshotEpoch: UInt64 = 0
    /// Request-start order, used only after a complete remove request line was
    /// written. A snapshot already in flight cannot resolve its outcome.
    private var snapshotRequestGeneration: UInt64 = 0
    private var workspacesByID: [String: WorkspaceInfo] = [:]
    private var worktreeRemovalOperations: [UUID: WorktreeRemovalOperation] = [:]
    private var worktreeRemovalReceiptsByAgent: [ConsoleAgent.ID: WorktreeRemovalReceiptRecord] =
        [:]
    private var paneChangeRevision: UInt64 = 0
    private var latestPaneChanges: [String: (revision: UInt64, pane: PaneInfo)] = [:]
    private var statusChangeRevision: UInt64 = 0
    private var latestStatusChanges: [
        String: (revision: UInt64, status: AgentStatus)
    ] = [:]
    private var focusTasks: [String: InFlightFocus] = [:]
    private var windowsDroids: [String: WindowsDroid] = [:]
    private var focusedPendingSnapshotPanes: Set<String> = []
    private var hasEnded = false

    package init(
        host: Host,
        session: EventsSession,
        snapshotRetryDelay: Duration,
        onLatencyChange: (@MainActor @Sendable () -> Void)? = nil,
        onApprovalSignal: (@MainActor @Sendable () -> Void)? = nil,
        onChange: @escaping @MainActor @Sendable () -> Void
    ) {
        self.host = host
        self.session = session
        self.snapshotRetryDelay = snapshotRetryDelay
        self.onLatencyChange = onLatencyChange
        self.onApprovalSignal = onApprovalSignal
        self.onChange = onChange
    }

    package func start(isActive: Bool) {
        consumeTask = Task { [weak self] in
            guard let self else { return }
            for await update in session.updates {
                guard !Task.isCancelled else { return }
                self.handle(update)
            }
        }
        // The stream is only the wake-up: `latencyUpdates` and `updates` are
        // consumed by two tasks whose order against each other is undefined,
        // so the sample it carries could be one this Host's connection no
        // longer stands behind. `session.currentLatency` is the value ordered
        // against the status updates the other task folds.
        latencyTask = Task { [weak self] in
            guard let self else { return }
            for await _ in session.latencyUpdates {
                guard !Task.isCancelled, !self.hasEnded else { return }
                self.latency = session.currentLatency
                HostLatencySampleStore.shared.record(
                    session.currentLatency,
                    routeID: session.currentRouteID,
                    routes: self.host.routes)
                if let onLatencyChange = self.onLatencyChange {
                    onLatencyChange()
                } else {
                    self.publish()
                }
            }
        }
        terminalTransportTask = Task { [weak self] in
            guard let self else { return }
            for await generation in session.terminalTransportGenerations {
                guard !Task.isCancelled else { return }
                // Transport installation is the terminal readiness edge. It
                // intentionally precedes events subscription and snapshot work.
                transportGeneration = max(transportGeneration, generation)
                publish()
            }
        }
        if isActive {
            Task { await session.resume() }
        }
    }

    package func resume() async {
        await session.resume()
    }

    /// Re-proves this Host on a foreground return, by whatever means its
    /// current state calls for.
    ///
    /// A session that was never told to suspend — the app froze before its
    /// teardown ran, or the trip out was short enough that the grace period
    /// absorbed it — comes back believing it is still connected. `resume()`
    /// is a no-op on such a session, so without this nothing asks it until
    /// the keepalive's next turn (#142). That case is a ping.
    ///
    /// A session already stopped on a non-retryable failure is restarted
    /// instead (#147). Its reconnect loop returned while the phase stayed
    /// `.active`, so `resume()` no-ops and no live channel remains to ping.
    /// The gap that leaves is the same one #142 covers for connected Hosts,
    /// and it is exactly that narrow: an absence longer than
    /// `AppActivityCoordinator.defaultGracePeriod` does run `suspend()` — the
    /// phase is still `.active`, so `deactivate()` proceeds — and the return's
    /// `resume()` then restarts the run loop on its own. What was left
    /// stranded is a return *inside* the grace period, or one where the
    /// process froze before its teardown could run. Inside that window a user
    /// who went and restarted herdr came back to the same failure until they
    /// found the Retry button.
    ///
    /// This is deliberately not a retry cadence. The classification that
    /// stopped the loop stands — retrying a stopped herdr on reconnect timing
    /// would be a hot loop against a server that is not there, and would bury
    /// the guidance the user needs. It is one attempt on an explicit user
    /// action, and coming back to the app is one. A Host that is still broken
    /// reports `.connecting` while that attempt runs, and the Standing
    /// Failure keeps every status-derived surface presenting the same
    /// guidance until the activation answers.
    private static let foregroundRevalidationTimeout: Duration = .seconds(5)

    package func revalidate() async {
        if case .failed = status {
            beginNewActivation()
            await session.retry()
        } else {
            await session.startRevalidation(timeout: Self.foregroundRevalidationTimeout)
        }
    }

    package func handleNetworkPathChange() async {
        switch status {
        case .connected:
            await session.startRevalidation(timeout: EventsSession.networkChangeProbeTimeout)
        case .reconnecting, .connecting:
            beginNewActivation()
            await session.retry()
        default:
            break
        }
    }

    package func suspend() async {
        await session.suspend()
    }

    package func pauseHealthChecks() async {
        await session.pauseHealthChecks()
    }

    package func retry() async {
        beginNewActivation()
        await session.retry()
    }

    /// Stops a connection attempt the user no longer wants to wait for;
    /// the Host then reads Paused until a retry or the next foreground.
    package func cancelConnecting() async {
        await session.cancelConnecting()
    }

    /// Makes the new activation visible on this projection before the
    /// session hops into teardown, so an in-flight resync cannot observe
    /// `.connected` after `currentTransport` is already gone.
    ///
    /// The latency is dropped outright rather than re-read from the session:
    /// this decision is what ends the old connection, and the session has not
    /// yet been asked to publish the status that clears its own copy.
    private func beginNewActivation() {
        status = .connecting
        latency = nil
        routeID = nil
        invalidateSnapshot()
        publish()
    }

    package func end() {
        guard !hasEnded else { return }
        hasEnded = true
        resyncPending = false
        cancelFocusTasks()
        resyncTask?.cancel()
        resyncDebounceTask?.cancel()
        resyncRetryTask?.cancel()
        consumeTask?.cancel()
        latencyTask?.cancel()
        terminalTransportTask?.cancel()
        resyncTask = nil
        resyncDebounceTask = nil
        resyncRetryTask = nil
        consumeTask = nil
        latencyTask = nil
        terminalTransportTask = nil
        Task { await session.end() }
    }

    package func terminalRunner() -> TerminalSessionRunner {
        let session = session
        return { request, handler in
            try await session.withTerminalTransport(target: request.target) {
                transport, generation in
                await handler.transportDidBecomeReady(generation)
                #if DEBUG
                await handler.attachRequestDidStart()
                #endif
                let terminal = try await transport.attachTerminal(request)
                #if DEBUG
                await handler.attachChannelDidOpen()
                #endif
                try await handler.runEndingSession(terminal)
            }
        }
    }

    package func createShellTerminal(
        _ request: ShellTerminalCreationRequest
    ) async throws -> ShellTerminalIdentity {
        let identity = try await session.withTransportOnce { transport in
            try await transport.createShellTerminal(request)
        }
        await refreshTerminalInventory()
        return identity
    }

    package func createShellWorkspace(
        _ workspace: NewWorkspaceSpec, tabLabel: String?
    ) async throws -> ShellTerminalIdentity {
        let identity = try await session.withTransportOnce { transport in
            try await transport.createShellWorkspace(workspace, tabLabel: tabLabel)
        }
        await refreshTerminalInventory()
        return identity
    }

    /// A successful create must stay successful even if discovery needs retry.
    package func refreshTerminalInventory() async {
        await refreshSidebarMetadata()
    }

    package func imageStager(beside _: String, keepingTo _: TerminalCorePin) -> ImageStager {
        let session = session
        return { image, reporter in
            try await session.withTransport { transport in
                try await transport.stageImage(image) { progress in
                    await reporter.report(progress)
                }
            }
        }
    }

    /// Ranged Host-file reads for the terminal usage strip (#325). Resolved
    /// through the live connection on every call, so a reconnect cannot leave
    /// the strip reading through a transport that is already gone.
    package func sessionFileReader() -> SessionFileReader {
        let session = session
        return { range in
            try await session.withTransport { transport in
                try await transport.readFileSlice(range)
            }
        }
    }

    /// Model window lookups for the terminal usage strip (#325), late-bound
    /// like `sessionFileReader()`.
    package func modelContextWindowResolver() -> ModelContextWindowResolver {
        let session = session
        return { selector in
            try await session.withTransport { transport in
                try await transport.modelContextWindow(selector: selector)
            }
        }
    }

    /// Chat's transcript reads (ADR 0024) and OpenCode store queries (ADR
    /// 0025), on this connection's session. Their timeouts and refusals are
    /// Chat's own errors, which never redial.
    package func chatHostFiles() -> ChatHostFiles {
        let session = session
        var files = ChatHostFiles(
            status: { path in
                try await session.withTransport { try await $0.fileStatus(atPath: path) }
            },
            list: { request in
                try await session.withTransport { try await $0.listFiles(request) }
            },
            read: { range in
                try await session.withTransport { try await $0.readHostFileRange(range) }
            },
            home: {
                try await session.withTransport { try await $0.hostHomeDirectory() }
            },
            queryDevin: { query in try await session.withTransport { try await $0.queryDevin(query) } },
            queryOpenCode: { query in
                try await session.withTransport { try await $0.queryOpenCode(query) }
            },
            queryGrokStore: { query in
                try await session.withTransport { try await $0.queryGrokStore(query) }
            },
            accountDirectories: { kind in
                let data = try await session.withTransport { try await $0.readUsageAccountFile() }
                return try UsageAccountFile.decode(data).directories(for: kind)
            })
        files.scanConversations = { request in
            try await session.withTransport { try await $0.scanConversations(request) }
        }
        files.skimTranscript = { request in
            try await session.withTransport { try await $0.skimTranscript(request) }
        }
        files.scanSwarm = { request in
            try await session.withTransport { try await $0.scanSwarm(request) }
        }
        files.scanCommands = { request in
            try await session.withTransport { try await $0.scanCommands(request) }
        }
        files.readHeadAndTail = { path, headBytes, tailBytes, expectedSize in
            try await session.withTransport {
                try await $0.readHostFileHeadAndTailResult(
                    path: path,
                    headBytes: headBytes,
                    tailBytes: tailBytes,
                    expectedSize: expectedSize)
            }
        }
        return files
    }

    /// One Agent's current record, which Chat re-reads to notice a changed
    /// session: no event reports one.
    package func agentInfo(paneID: String) async throws -> Agent {
        try await session.withTransport { transport in
            try await transport.agentInfo(AgentTarget(target: paneID))
        }
    }

    package func droidDialogTarget(paneID: String) async throws -> DroidDialogTarget? {
        let generation = transportGeneration
        let known = windowsDroids[paneID]
        async let agentRead = agentInfo(paneID: paneID)
        async let foregroundRead: Result<PaneProcessInfo, any Error> = {
            do { return .success(try await self.processInfo(paneID: paneID)) }
            catch { return .failure(error) }
        }()
        async let knownSession: Result<DroidForegroundSession?, any Error> = {
            guard let known else { return .success(nil) }
            do { return .success(try await self.windowsSession(of: known)) }
            catch { return .failure(error) }
        }()
        let agent = try await agentRead
        guard agent.kind == "droid" else {
            _ = await (foregroundRead, knownSession)
            return nil
        }
        let foreground = try await foregroundRead.get()
        if try await isOnNativeWindows() {
            return try await windowsDroidTarget(
                of: agent, foreground: foreground, known: known, knownSession: await knownSession,
                generation: generation)
        }
        let candidates = (foreground.foregroundProcesses ?? []).filter { ($0.name as NSString).lastPathComponent == "droid" }
        guard let group = foreground.foregroundProcessGroupID,
              let process = candidates.first(where: { $0.pid == group }),
              candidates.filter({ $0.pid != group }).allSatisfy({
                  $0.argv?.dropFirst().elementsEqual(["exec", "--input-format", "stream-jsonrpc", "--output-format", "stream-jsonrpc"]) == true
              }), let cwd = process.cwd ?? agent.foregroundCwd else { return nil }
        let pid = String(process.pid)
        let facts = try await withHostServices { try await $0.readProcesses(.init(pids: [pid], readsStart: true, valuesOf: ["HOME"])) }
        guard case .value(let start)? = facts[pid]?.start, case .value(let home)? = facts[pid]?.variables["HOME"] else { return nil }
        let active = try await withHostServices { try await $0.foregroundDroid(pid: pid, start: start, home: home, cwd: cwd) }
        let current = try await processInfo(paneID: paneID)
        let currentDroids = (current.foregroundProcesses ?? []).filter { ($0.name as NSString).lastPathComponent == "droid" }
        guard generation == transportGeneration, current.foregroundProcessGroupID == group,
              candidates.count == currentDroids.count, candidates.allSatisfy(currentDroids.contains) else { return nil }
        let folder = active.flatMap { DroidTranscriptLocator.reportedFolder(file: $0.file, sessionID: $0.session) }
        return .init(scope: "\(generation)/\(agent.terminalID)", pid: active?.controller ?? pid,
                     start: active?.controllerStart ?? start, directory: cwd,
                     sessionID: folder == nil ? nil : active?.session, transcriptFolder: folder)
    }

    private func windowsDroidTarget(
        of agent: Agent, foreground: PaneProcessInfo, known: WindowsDroid?,
        knownSession: Result<DroidForegroundSession?, any Error>, generation: UInt64
    ) async throws -> DroidDialogTarget? {
        guard let group = foreground.foregroundProcessGroupID,
              let process = foreground.foregroundProcesses?.first(where: { $0.pid == group }),
              let cwd = process.cwd ?? agent.foregroundCwd else { return nil }
        var droid = known
        var session = known?.launcher == group ? try knownSession.get() : nil
        if session == nil {
            droid = try await windowsDroid(startedBy: group)
            windowsDroids[agent.paneID] = droid
            if let droid, droid != known { session = try await windowsSession(of: droid) }
            guard try await processInfo(paneID: agent.paneID).foregroundProcessGroupID == group else { return nil }
        }
        guard let droid, generation == transportGeneration else { return nil }
        let folder = session.flatMap { DroidTranscriptLocator.reportedFolder(file: $0.file, sessionID: $0.session) }
        return .init(scope: "\(generation)/\(agent.terminalID)", pid: droid.pid, start: droid.start,
                     directory: RemoteHostPath.trimmingWindowsSeparators(cwd),
                     sessionID: folder == nil ? nil : session?.session, transcriptFolder: folder)
    }

    private func windowsSession(of droid: WindowsDroid) async throws -> DroidForegroundSession? {
        try await withHostServices {
            try await $0.foregroundDroid(pid: droid.pid, start: droid.start, home: droid.home, cwd: "")
        }
    }

    private func windowsDroid(startedBy launcher: Int) async throws -> WindowsDroid? {
        let root = String(launcher)
        let facts = try await withHostServices {
            try await $0.readProcesses(.init(pids: [root], readsStart: true, valuesOf: ["HOME"], descendantsOf: root))
        }
        guard let pid = HerdrCoreTerminalProcesses(facts: facts, root: root, scope: .wholeTree)
                .agentOnWindows(isAgent: { $0?.name == "droid" }),
              case .value(let start)? = facts[pid]?.start,
              case .value(let home)? = facts[pid]?.variables["HOME"] else { return nil }
        return WindowsDroid(launcher: launcher, pid: pid, start: start, home: home)
    }

    private func isOnNativeWindows() async throws -> Bool {
        let platform = try await withHostServices { try await $0.hostPlatform() }
        return platform == .nativeWindows
    }

    package func chatInputTarget(paneID: String, program: ChatProgram) async throws -> DroidDialogTarget? {
        if program == .droid { return try await droidDialogTarget(paneID: paneID) }
        guard program == .devin else { return nil }
        let generation = transportGeneration
        async let agentRead: Result<Agent, any Error> = {
            do { return .success(try await self.agentInfo(paneID: paneID)) }
            catch { return .failure(error) }
        }()
        async let snapshotRead: Result<PaneProcessInfo, any Error> = {
            do { return .success(try await self.processInfo(paneID: paneID)) }
            catch { return .failure(error) }
        }()
        let agent: Agent
        do {
            agent = try await agentRead.get()
        } catch let error as HerdrAPIError where error.code == "agent_not_found" {
            _ = await snapshotRead
            return nil
        } catch {
            _ = await snapshotRead
            throw error
        }
        let snapshot = try await snapshotRead.get()
        guard agent.kind == "devin", let group = snapshot.foregroundProcessGroupID,
              let foreground = snapshot.foregroundProcesses,
              let client = foreground.first(where: { $0.pid == group && $0.name == "devin" }),
              let cwd = client.cwd ?? agent.foregroundCwd else { return nil }
        let root = String(group)
        let facts = try await withHostServices { try await $0.readProcesses(.init(pids: [root],
            readsStart: true, readsOpenFiles: true, argumentsAmong: DevinSession.arguments, descendantsOf: root)) }
        let target = try await DevinSession.target(root: root, members: foreground.map { String($0.pid) },
            facts: facts, directory: cwd, scope: "\(generation)/\(agent.terminalID)", files: chatHostFiles())
        let current = try await processInfo(paneID: paneID)
        let clients = foreground.filter { $0.name == "devin" }
        let currentClients = (current.foregroundProcesses ?? []).filter { $0.name == "devin" }
        guard generation == transportGeneration, current.foregroundProcessGroupID == group,
              clients.count == currentClients.count, clients.allSatisfy(currentClients.contains) else { return nil }
        return target
    }

    package func droidSessionEvidence(paneID: String, program: ChatProgram = .droid) async throws -> ChatSessionEvidence {
        let target = try await chatInputTarget(paneID: paneID, program: program)
        if let target, let id = target.sessionID {
            return .bound(sessionID: id, transcriptRoot: target.transcriptFolder, directory: target.directory)
        }
        if try await isOnNativeWindows() { return .unavailable(.cannotTellSessionOnWindows(program)) }
        guard target != nil else { return .unavailable(.cannotTellSession(program)) }
        let agent = try await agentInfo(paneID: paneID)
        return .unavailable(agent.agentSession == nil ? .noSession(program) : .cannotTellSession(program))
    }

    package func processInfo(paneID: String) async throws -> PaneProcessInfo {
        try await session.withTransport { transport in
            try await transport.paneProcessInfo(paneID: paneID)
        }
    }

    private func hidesCodexLaunch(_ info: PaneProcessInfo) async -> Bool {
        guard CodexLaunch.launchesOnSharedServer(info) == nil else { return false }
        return (try? await isOnNativeWindows()) == true
    }

    package func codexLaunchInfo(paneID: String) async throws -> PaneProcessInfo {
        let info = try await processInfo(paneID: paneID)
        guard let group = info.foregroundProcessGroupID, await hidesCodexLaunch(info) else { return info }
        let root = String(group)
        let facts = try await withHostServices {
            try await $0.readProcesses(
                .init(
                    pids: [root], argumentsAmong: HerdrCoreSessionBinder.codexLaunchArguments,
                    preservesArgumentOrder: true, descendantsOf: root))
        }
        let codexes = Self.codexProcessIDs(root: root, facts: facts).compactMap { pid -> PaneProcessInfoProcess? in
            guard let number = Int(pid), case .value(let arguments)? = facts[pid]?.argumentVector else { return nil }
            return PaneProcessInfoProcess(name: ChatProgram.codex.rawValue, pid: number, argv: arguments)
        }
        return PaneProcessInfo(
            paneID: info.paneID, foregroundProcessGroupID: group, foregroundProcesses: codexes,
            shellPid: info.shellPid, tty: info.tty)
    }

    package func codexThreadHold(paneID: String) async throws -> CodexThreadHold? {
        let info = try await processInfo(paneID: paneID)
        guard let group = info.foregroundProcessGroupID else { return nil }
        let root = String(group)
        let readsLaunch = await hidesCodexLaunch(info)
        let facts = try await withHostServices {
            try await $0.readProcesses(
                .init(
                    pids: [root], readsOpenFiles: true,
                    argumentsAmong: readsLaunch
                        ? HerdrCoreSessionBinder.codexLaunchArguments : HerdrCoreSessionBinder.codexDaemonArguments,
                    preservesArgumentOrder: readsLaunch, descendantsOf: root))
        }
        let codexes = Self.codexProcessIDs(root: root, facts: facts).compactMap { facts[$0] }
        guard !codexes.isEmpty else { return nil }
        var threads: Set<String> = []
        for codex in codexes {
            guard case .value = codex.openFiles else { return nil }
            threads.formUnion(HerdrCoreSessionBinder.codexThreads(heldBy: codex))
        }
        let launchesOnSharedServer = readsLaunch
            ? codexes.allSatisfy { CodexLaunch.launchesOnSharedServer(orderedArguments: $0.argumentVector) == true }
            : CodexLaunch.launchesOnSharedServer(info) == true
        return CodexThreadHold(threads: threads, launchesOnSharedServer: launchesOnSharedServer)
    }

    nonisolated private static func codexProcessIDs(
        root: String, facts: [String: HostProcessReader.Facts]
    ) -> [String] {
        guard case .value(let descendants)? = facts[root]?.descendants else { return [] }
        return ([root] + descendants).filter {
            facts[$0]?.name == ChatProgram.codex.rawValue && !HerdrCoreSessionBinder.isCodexDaemon(facts[$0])
        }
    }

    package func codexSharedServerSocketPath(paneID: String) async throws -> String? {
        let info = try await processInfo(paneID: paneID)
        guard CodexLaunch.launchesOnSharedServer(info) == true,
            let group = info.foregroundProcessGroupID
        else { return nil }
        let root = String(group)
        let facts = try await withHostServices {
            try await $0.readProcesses(
                .init(
                    pids: [root],
                    valuesOf: [HerdrCoreSessionBinder.homeVariable, HerdrCoreSessionBinder.codexHomeVariable],
                    readsOpenFiles: true,
                    argumentsAmong: HerdrCoreSessionBinder.codexDaemonArguments,
                    descendantsOf: root))
        }
        return Self.codexSharedServerSocketPath(info: info, root: root, facts: facts)
    }

    nonisolated package static func codexSharedServerSocketPath(
        info: PaneProcessInfo, root: String, facts: [String: HostProcessReader.Facts]
    ) -> String? {
        guard CodexLaunch.launchesOnSharedServer(info) == true else { return nil }
        let codexes = codexProcessIDs(root: root, facts: facts).compactMap { facts[$0] }
        guard !codexes.isEmpty else { return nil }
        var homes: Set<String> = []
        for codex in codexes {
            guard case .value = codex.openFiles,
                HerdrCoreSessionBinder.rollouts(heldBy: codex).isEmpty,
                !HerdrCoreSessionBinder.holdsAThreadLock(codex),
                let codexHome = HerdrCoreSessionBinder.configRoot(
                    of: codex, variable: HerdrCoreSessionBinder.codexHomeVariable, underHome: ".codex")
            else { return nil }
            homes.insert(codexHome)
        }
        guard homes.count == 1, let codexHome = homes.first else { return nil }
        return CodexLaunch.controlSocketPath(codexHome: codexHome)
    }

    package func fileStager(beside _: String, keepingTo _: TerminalCorePin) -> FileStager {
        let session = session
        return { file, reporter in
            try await session.withTransport { transport in
                try await transport.stageFile(file) { progress in
                    await reporter.report(progress)
                }
            }
        }
    }

    package func withHostServices<Value: Sendable>(
        _ operation: @escaping @Sendable (any HostServices) async throws -> Value
    ) async throws -> Value {
        try await session.withTransport { transport in
            try await operation(transport)
        }
    }

    /// `withHostServices` runs a read again on a replacement connection; a
    /// gh write that may have reached GitHub never runs again (ADR 0065).
    package func runGitHubScript(_ script: Data, isMutation: Bool) async throws -> GitExecResult {
        guard isMutation else {
            return try await withHostServices { try await $0.runGitHubScript(script, isMutation: false) }
        }
        return try await session.withTransportOnce { try await $0.runGitHubScript(script, isMutation: true) }
    }

    package func withNotificationTransport<Value: Sendable>(
        _ operation: @escaping @Sendable (any Transport) async throws -> Value
    ) async throws -> Value {
        try await session.withTransport(operation)
    }

    /// The Host's home directory for the New Workspace browser (#280).
    package func remoteHomeDirectory() async throws -> String {
        try await session.withTransport { transport in
            guard let ssh = transport as? HeelerSSHTransport else {
                throw TransportError.sshUnreachable(
                    detail: String(localized: "This Host cannot list remote directories."))
            }
            return try await ssh.remoteHomeDirectory()
        }
    }

    /// One absolute path's subdirectories for the New Workspace browser (#280).
    package func listRemoteDirectories(at path: String) async throws -> RemoteDirectoryListing {
        try await session.withTransport { transport in
            guard let ssh = transport as? HeelerSSHTransport else {
                throw TransportError.sshUnreachable(
                    detail: String(localized: "This Host cannot list remote directories."))
            }
            return try await ssh.listDirectories(at: path)
        }
    }

    package func makeRemoteDirectory(at path: String) async throws {
        try await session.withTransport { try await $0.makeDirectories(at: path) }
    }

    /// Composer's one-shot delivery: prompts borrow this connection rather
    /// than dialing a parallel one or holding an RPC open for completion.
    package func promptAgent(_ params: AgentPromptParams) async throws -> Agent {
        if let declaration = agentsByPane[params.target]?.agent.openCodeDeclaration, declaration.hasOwnName {
            return try await typeIntoDeclaredOpenCode(declaration, paneID: params.target, refusesBlocked: true) {
                try await Self.typePromptIntoPane(params.text, paneID: params.target, transport: $0)
            }
        }
        return try await session.withTransportOnce { transport in
            do {
                return try await transport.promptAgent(params)
            } catch let error where Self.isAgentNotReady(error) {
                guard let agent = try await Self.launchPendingWorkingAgent(
                    paneID: params.target, text: params.text, transport: transport)
                else {
                    throw error
                }
                try await Self.typePromptIntoPane(params.text, paneID: params.target, transport: transport)
                return agent
            }
        }
    }

    private nonisolated static func typePromptIntoPane(
        _ text: String, paneID: String, transport: any Transport
    ) async throws {
        try await transport.sendPaneInput(
            PaneSendInputParams(paneID: paneID, text: TerminalTextSafety.normalizingNewlines(text)))
        try await Task.sleep(for: .milliseconds(300))
        try await transport.sendPaneInput(PaneSendInputParams(paneID: paneID, keys: ["enter"]))
    }

    private nonisolated static func launchPendingWorkingAgent(
        paneID: String, text: String, transport: any Transport
    ) async throws -> Agent? {
        let agent: Agent
        do {
            agent = try await transport.agentInfo(AgentTarget(target: paneID))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
        guard agent.launchPending, agent.kind != "unknown" else { return nil }
        if agent.status == .blocked {
            throw HerdrAPIError(code: "agent_blocked", message: "agent \(agent.reportedKind) is blocked")
        }
        guard agent.status == .working, TerminalTextSafety.containsOnlySafeScalars(text) else { return nil }
        let foreground: PaneProcessInfo
        do {
            foreground = try await transport.paneProcessInfo(paneID: paneID)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
        guard hasForegroundProcess(named: agent.reportedKind, in: foreground) else { return nil }
        return agent
    }

    private nonisolated static func isAgentNotReady(_ error: any Error) -> Bool {
        if let apiError = error as? HerdrAPIError {
            return apiError.code == "agent_not_ready"
        }
        if let transportError = error as? TransportError,
            case .apiRejected(let code, _) = transportError
        {
            return code == "agent_not_ready"
        }
        return false
    }

    @discardableResult
    private func typeIntoDeclaredOpenCode(
        _ declaration: OpenCodeDeclaration, paneID: String, refusesBlocked: Bool,
        _ type: @escaping @Sendable (any Transport) async throws -> Void
    ) async throws -> Agent {
        try await session.withTransportOnce { transport in
            let agent = try await transport.agentInfo(AgentTarget(target: paneID))
            let foreground = try await transport.paneProcessInfo(paneID: paneID)
            guard agent.openCodeDeclaration?.agent == declaration.agent,
                Self.hasForegroundProcess(named: declaration.agent, in: foreground)
            else {
                throw HerdrAPIError(
                    code: "agent_not_found", message: "agent \(declaration.agent) is no longer in the foreground")
            }
            if refusesBlocked, agent.status == .blocked {
                throw HerdrAPIError(code: "agent_blocked", message: "agent \(declaration.agent) is blocked")
            }
            try await type(transport)
            return agent
        }
    }

    private nonisolated static func hasForegroundProcess(
        named name: String, in info: PaneProcessInfo
    ) -> Bool {
        guard let group = info.foregroundProcessGroupID, let shell = info.shellPid else { return false }
        return group != shell
            || info.foregroundProcesses?.contains { $0.pid == group && $0.name == name } == true
    }

    /// The Agent's screen as herdr renders it now, colors kept (`agent.read`).
    package func readAgentScreen(_ paneID: String) async throws -> ANSIScreen {
        let read = try await session.withTransport { transport in
            try await transport.readAgent(
                AgentReadParams(source: .visible, target: paneID, format: .ansi, stripANSI: false))
        }
        let text = read.text
        return await Task.detached(priority: .userInitiated) {
            ANSIScreenDecoder.decode(text)
        }.value
    }

    package func readAgentHistory(_ paneID: String, lines: Int) async throws -> ANSIScreen {
        let read = try await session.withTransport { transport in
            try await transport.readAgent(
                AgentReadParams(source: .recent, target: paneID, format: .ansi, lines: lines, stripANSI: false))
        }
        let text = read.text
        return await Task.detached(priority: .userInitiated) {
            ANSIScreenDecoder.decode(text)
        }.value
    }

    package func readTerminalScreen(_ paneID: String) async throws -> ANSIScreen {
        let read = try await session.withTransport { transport in
            try await transport.readPane(
                PaneReadParams(paneID: paneID, source: .visible, format: .ansi, stripANSI: false))
        }
        let text = read.text
        return await Task.detached(priority: .userInitiated) {
            ANSIScreenDecoder.decode(text)
        }.value
    }

    package func readTerminalScreens(
        _ paneIDs: [String], leading: Int, onLead: @escaping @MainActor @Sendable (String, ANSIScreen?) -> Void
    ) async -> [String: ANSIScreen]? {
        guard paneIDs.count > leading, batchlessTransportGeneration != transportGeneration else { return nil }
        return await withTaskGroup(of: [String: ANSIScreen]?.self) { group in
            for paneID in paneIDs.prefix(leading) {
                group.addTask {
                    await onLead(paneID, try? await self.readTerminalScreen(paneID))
                    return [:]
                }
            }
            group.addTask { await self.readTerminalScreensTogether(Array(paneIDs.dropFirst(leading))) }
            var screens: [String: ANSIScreen]? = [:]
            for await part in group where part?.isEmpty != true { screens = part }
            return screens
        }
    }

    private func readTerminalScreensTogether(_ paneIDs: [String]) async -> [String: ANSIScreen]? {
        let generation = transportGeneration
        do {
            let reads = try await session.withTransport { transport in
                try await transport.readPanes(
                    paneIDs.map { PaneReadParams(paneID: $0, source: .visible, format: .ansi, stripANSI: false) })
            }
            guard let reads else { return nil }
            return await Task.detached(priority: .userInitiated) {
                zip(paneIDs, reads).reduce(into: [:]) { screens, pane in
                    screens[pane.0] = pane.1.map { ANSIScreenDecoder.decode($0.text) }
                }
            }.value
        } catch {
            if !Task.isCancelled { batchlessTransportGeneration = generation }
            return nil
        }
    }

    package func sendAgentKeys(_ keys: [String], to paneID: String) async throws {
        if let declaration = agentsByPane[paneID]?.agent.openCodeDeclaration, declaration.hasOwnName {
            try await typeIntoDeclaredOpenCode(declaration, paneID: paneID, refusesBlocked: false) {
                try await $0.sendPaneInput(PaneSendInputParams(paneID: paneID, keys: keys))
            }
            return
        }
        try await session.withTransportOnce { transport in
            try await transport.sendAgentKeys(AgentSendKeysParams(keys: keys, target: paneID))
        }
    }

    /// Types one line of text into the Agent's pane (`pane.send_input`).
    package func pasteIntoAgent(_ text: String, paneID: String) async throws {
        try await session.withTransportOnce { transport in
            try await transport.sendPaneInput(PaneSendInputParams(paneID: paneID, text: text))
        }
    }

    @discardableResult
    package func startAgent(_ request: AgentLaunchRequest) async throws -> Agent {
        let launch: AgentLaunchRequest
        if request.cwd == nil, let workspaceID = request.workspaceID,
            let directory = workspaces.first(where: { $0.id == workspaceID })?.launchDirectory
        {
            launch = AgentLaunchRequest(
                kind: request.kind, name: request.name, arguments: request.arguments,
                workspaceID: workspaceID, cwd: directory, tabLabel: request.tabLabel,
                environment: request.environment)
        } else {
            launch = request
        }
        let agent = try await session.withTransportOnce { transport in
            try await transport.startAgent(launch)
        }
        scheduleResync()
        return agent
    }

    @discardableResult
    package func startAgentInNewWorktree(
        _ request: AgentLaunchRequest, worktree: WorktreeSpec
    ) async throws -> Agent {
        let agent = try await session.withTransportOnce { transport in
            try await transport.startAgentInNewWorktree(request, worktree: worktree)
        }
        scheduleResync()
        return agent
    }

    @discardableResult
    package func startAgentInNewWorkspace(
        _ request: AgentLaunchRequest, workspace: NewWorkspaceSpec
    ) async throws -> Agent {
        let agent = try await session.withTransportOnce { transport in
            try await transport.startAgentInNewWorkspace(request, workspace: workspace)
        }
        scheduleResync()
        return agent
    }

    package func recordLaunchPreset(_ name: String, paneID: String) {
        Task { [weak self, session] in
            do {
                try await session.withTransportOnce { transport in
                    try await transport.reportPaneMetadata(
                        PaneReportMetadataParams(
                            paneID: paneID, source: "heeler",
                            tokens: [AgentRowToken.launchPreset.rawValue: name]))
                }
            } catch {
                return
            }
            self?.scheduleResync()
        }
    }

    package func availableAgentKinds() async throws -> [SupportedAgentKind] {
        try await session.withTransport { transport in
            try await transport.availableAgentKinds()
        }
    }

    package func closePane(_ paneID: String) async throws {
        try await session.withTransportOnce { transport in
            try await transport.closePane(PaneTarget(paneID: paneID))
        }
        scheduleResync()
    }

    package func closeTab(_ tabID: String) async throws {
        try await session.withTransportOnce { transport in
            try await transport.closeTab(TabTarget(tabID: tabID))
        }
        scheduleResync()
    }

    /// herdr's `pane.moved` event resyncs the inventory, and so does this: the
    /// row lands in its new Workspace without waiting on the event round trip.
    package func movePane(_ paneID: String, to destination: PaneMoveDestination) async throws -> String {
        let moved = try await session.withTransportOnce { transport in
            try await transport.movePane(PaneMoveParams(paneID: paneID, destination: destination))
        }
        scheduleResync()
        return moved.moveResult.pane.paneID
    }

    /// Whether a Pane is still alive on the Host, probed with a minimal
    /// `pane.read`. A server rejection means the Pane is gone (closed on the
    /// desktop, or the server restarted and lost every tab); a transport
    /// failure proves nothing and is rethrown so the caller does not mistake
    /// an outage for a missing Pane.
    package func paneExists(_ paneID: String) async throws -> Bool {
        do {
            _ = try await session.withTransport { transport in
                try await transport.readPane(
                    PaneReadParams(paneID: paneID, source: .visible, lines: 1))
            }
            return true
        } catch is HerdrAPIError {
            return false
        } catch TransportError.apiRejected {
            return false
        }
    }

    package func listWorktrees(forWorkspaceID workspaceID: String) async throws -> WorktreeListResponse {
        try await session.withTransport { transport in
            try await transport.listWorktrees(forWorkspaceID: workspaceID)
        }
    }

    /// One operation record per immutable request prevents repeated taps and
    /// concurrent removals from replacing one another. Exact identity is
    /// checked again inside the Transport's write boundary, after channel
    /// admission and immediately before the first request byte.
    package func removeWorktree(
        _ request: WorktreeRemovalRequest
    ) async throws -> WorktreeRemovalReceipt {
        guard request.identity.hostID == host.id else {
            throw WorktreeRemovalError.staleIdentity
        }
        guard worktreeRemovalOperations[request.id] == nil else {
            throw WorktreeRemovalError.alreadyInProgress
        }
        guard !worktreeRemovalOperations.values.contains(where: {
            $0.request.identity == request.identity
        }) else {
            throw WorktreeRemovalError.alreadyInProgress
        }
        worktreeRemovalOperations[request.id] = WorktreeRemovalOperation(request: request)

        do {
            let response = try await session.withTransportOnce { transport in
                try await transport.removeWorktree(
                    request,
                    authorize: { request in
                        try await self.authorizeWorktreeRemoval(request)
                    },
                    onDispatched: { request in
                        await self.worktreeRemovalWasDispatched(request)
                    })
            }
            guard response.workspaceID == request.identity.workspaceID else {
                try markWorktreeRemovalUnconfirmed(request)
                scheduleResync()
                throw WorktreeRemovalError.outcomeUnconfirmed
            }
            let receipt = try finishSuccessfulWorktreeRemoval(request)
            scheduleResync()
            publish()
            return receipt
        } catch let error as WorktreeRemovalError {
            if error != .outcomeUnconfirmed {
                worktreeRemovalOperations[request.id] = nil
            }
            publish()
            throw error
        } catch {
            if Self.isDefiniteWorktreeRejection(error) {
                worktreeRemovalOperations[request.id] = nil
                publish()
                throw error
            }
            guard let operation = worktreeRemovalOperations[request.id],
                case .dispatched = operation.phase
            else {
                worktreeRemovalOperations[request.id] = nil
                publish()
                throw error
            }
            try markWorktreeRemovalUnconfirmed(request)
            scheduleResync()
            publish()
            throw WorktreeRemovalError.outcomeUnconfirmed
        }
    }

    /// herdr refuses a removal that would lose anything, and says so then.
    package func worktreeRemovalRisk(_ request: WorktreeRemovalRequest) async throws -> WorktreeRemovalRisk? {
        nil
    }

    private func authorizeWorktreeRemoval(_ request: WorktreeRemovalRequest) throws {
        guard
            var operation = worktreeRemovalOperations[request.id],
            operation.request == request
        else {
            throw WorktreeRemovalError.staleIdentity
        }
        // The transport retry legitimately re-enters this boundary while the
        // first write is still in flight (.dispatched): the request is
        // unchanged, so re-authorizing is a no-op for that phase. Only the
        // pre-dispatch phase requires the workspace-identity proof.
        switch operation.phase {
        case .dispatched:
            worktreeRemovalOperations[request.id] = operation
            return
        case .preparing:
            guard
                let workspace = workspacesByID[request.identity.workspaceID],
                let checkout = workspace.worktree.map(RepositoryCheckout.init),
                request.identity.matches(checkout)
            else {
                throw WorktreeRemovalError.staleIdentity
            }
            operation.affectedAgentIDs = Set(
                agentsByPane.values.lazy
                    .filter {
                        $0.agent.workspaceID == request.identity.workspaceID
                            && $0.repositoryCheckout.map(request.identity.matches) == true
                    }
                    .map(\.id))
            worktreeRemovalOperations[request.id] = operation
        default:
            throw WorktreeRemovalError.staleIdentity
        }
    }

    private func worktreeRemovalWasDispatched(_ request: WorktreeRemovalRequest) {
        guard var operation = worktreeRemovalOperations[request.id],
            operation.request == request,
            case .preparing = operation.phase
        else { return }
        operation.phase = .dispatched(
            snapshotRequestGeneration: snapshotRequestGeneration)
        worktreeRemovalOperations[request.id] = operation
    }

    private func markWorktreeRemovalUnconfirmed(
        _ request: WorktreeRemovalRequest
    ) throws {
        guard var operation = worktreeRemovalOperations[request.id],
            operation.request == request,
            case .dispatched(let generation) = operation.phase
        else { throw WorktreeRemovalError.staleIdentity }
        operation.phase = .unconfirmed(snapshotRequestGeneration: generation)
        worktreeRemovalOperations[request.id] = operation
    }

    private func finishSuccessfulWorktreeRemoval(
        _ request: WorktreeRemovalRequest
    ) throws -> WorktreeRemovalReceipt {
        guard let operation = worktreeRemovalOperations.removeValue(forKey: request.id),
            operation.request == request
        else { throw WorktreeRemovalError.staleIdentity }
        let receipt = WorktreeRemovalReceipt(
            request: request, affectedAgentIDs: operation.affectedAgentIDs)
        record(receipt, atSnapshotRequestGeneration: snapshotRequestGeneration)
        return receipt
    }

    private func record(
        _ receipt: WorktreeRemovalReceipt,
        atSnapshotRequestGeneration generation: UInt64
    ) {
        let record = WorktreeRemovalReceiptRecord(
            receipt: receipt,
            snapshotRequestGeneration: generation)
        for agentID in receipt.affectedAgentIDs {
            worktreeRemovalReceiptsByAgent[agentID] = record
        }
    }

    private static func isDefiniteWorktreeRejection(_ error: any Error) -> Bool {
        switch error {
        case is HerdrAPIError:
            true
        case TransportError.apiRejected(_, _):
            true
        default:
            false
        }
    }

    /// herdr keeps its own unseen completion, which `focusAgent` reports to.
    package func setShownAgents(_ paneIDs: Set<String>) {}

    /// Focus can mark sibling Panes seen too; only a full Host snapshot can
    /// supply the resulting authoritative statuses, including Live Activity.
    ///
    /// Owned per Pane and connection epoch on the projection so returning from
    /// an already-viewed Done Agent does not cancel a focus RPC still queued on
    /// the SSH session, while disconnect or status changes still cancel it.
    package func focusAgent(_ paneID: String) async throws {
        try Task.checkCancellation()
        guard !hasEnded, status == .connected, !isAwaitingSnapshot else {
            throw TransportError.sshUnreachable(detail: String(localized: "The Host is not ready."))
        }
        guard let agent = agentsByPane[paneID] else {
            throw TransportError.apiRejected(
                code: "agent_not_found", message: String(localized: "The Agent is no longer listed."))
        }
        guard agent.agent.status == .done else { throw CancellationError() }
        if focusedPendingSnapshotPanes.contains(paneID) { return }
        let epoch = snapshotEpoch
        if let existing = focusTasks[paneID], existing.epoch == epoch {
            try await existing.task.value
            return
        }
        let id = UUID()
        let session = session
        let task = Task<Void, any Error> { @MainActor [weak self] in
            defer {
                if self?.focusTasks[paneID]?.id == id {
                    self?.focusTasks[paneID] = nil
                }
            }
            try Task.checkCancellation()
            try await session.withTransportOnce { transport in
                try Task.checkCancellation()
                try await transport.focusAgent(AgentTarget(target: paneID))
            }
            // Cancellation cannot undo a delivered focus. A successful reply still
            // refreshes this connection, even if its detail has since left.
            guard let self, !self.hasEnded, self.snapshotEpoch == epoch else { return }
            self.focusedPendingSnapshotPanes.insert(paneID)
            self.scheduleResync()
        }
        focusTasks[paneID] = InFlightFocus(id: id, epoch: epoch, task: task)
        try await task.value
    }

    private func cancelFocusTasks() {
        for inFlight in focusTasks.values {
            inFlight.task.cancel()
        }
        focusTasks.removeAll(keepingCapacity: true)
        focusedPendingSnapshotPanes.removeAll(keepingCapacity: true)
    }

    /// Renames an Agent (#98); a nil name clears back to the detected kind.
    /// The new name lands via the post-RPC resync, not an event delta:
    /// `pane.updated` does not carry the agent name and fires on every
    /// terminal-title change (measured live: 34 events in 6s on a working
    /// host), so subscribing to it as a resync trigger would re-snapshot
    /// continuously. Renames made by other clients therefore surface only on
    /// the next resync.
    package func renameAgent(_ paneID: String, name: String?) async throws {
        try await session.withTransportOnce { transport in
            try await transport.renameAgent(AgentRenameParams(target: paneID, name: name))
        }
        scheduleResync()
    }

    package func renameTab(_ tabID: String, label: String) async throws {
        try await session.withTransportOnce { transport in
            _ = try await transport.renameTab(TabRenameParams(label: label, tabID: tabID))
        }
        scheduleResync()
    }

    /// Renames a workspace (#98). `workspace.renamed` is already a
    /// membership event, so renames from other clients converge too; the
    /// post-RPC resync just makes our own rename land without waiting on the
    /// event round trip.
    package func renameWorkspace(_ workspaceID: String, label: String) async throws {
        try await session.withTransportOnce { transport in
            try await transport.renameWorkspace(
                WorkspaceRenameParams(label: label, workspaceID: workspaceID))
        }
        scheduleResync()
    }

    private func handle(_ update: EventsSessionUpdate) {
        guard !hasEnded else { return }
        let span = PerfTrace.begin("host.update")
        defer { PerfTrace.end(span) }
        switch update {
        case .connectionHealthChanged: PerfTrace.count("host.update.health")
        case .status(let status): PerfTrace.event("host.status", "host=\(host.name) status=\(status)")
        case .event: PerfTrace.count("host.update.event")
        }
        isCheckingConnection = session.isCheckingConnection
        switch update {
        case .connectionHealthChanged:
            latency = session.currentLatency
            publish()
        case .status(let status):
            self.status = status
            // A latency belongs to the connection that measured it, and the
            // session clears this before publishing any status that ends one.
            // Reading it here rather than tracking the latency stream's
            // payload is what makes the pairing exact: a status that ends a
            // connection can only ever be folded against nil, and the sample
            // a new connection proved before announcing itself is already
            // here when its `.connected` lands.
            latency = session.currentLatency
            routeID = session.currentRouteID
            switch status {
            case .failed(let failure):
                standingFailure = failure
            case .connected, .reconnecting:
                standingFailure = nil
            case .connecting, .suspended, .ended:
                break
            }
            if status == .connected {
                // Subscription acknowledgement precedes this signal, including
                // replacement subscriptions. Keep consuming events while the
                // snapshot runs: lifecycle signals request a follow-up, and
                // status revisions survive an older snapshot response.
                publish()
                scheduleResync()
            } else {
                invalidateSnapshot()
                publish()
            }
        case .event(let event):
            noteApprovalSignal(event)
            if event.kind == PaneEventKind.agentStatusChanged.kind {
                if applyStatusChange(event.data) != nil {
                    // Status deltas keep badges responsive; the authoritative
                    // snapshot also supplies recency, titles and plugin values.
                    // Unknown can additionally mean the Agent left its Pane.
                    scheduleDebouncedEventResync()
                }
            } else if event.kind == GlobalEventKind.paneUpdated.kind {
                applyPaneChange(event.data)
            } else if Self.resyncEventKinds.contains(event.kind) {
                scheduleDebouncedEventResync()
            }
        }
    }

    private func noteApprovalSignal(_ event: HerdrEvent) {
        if event.kind == .eventsDropped {
            onApprovalSignal?()
        } else if event.kind == GlobalEventKind.workspaceMetadataUpdated.kind,
            let workspace = event.data["workspace"], let id = workspace["workspace_id"]?.stringValue
        {
            let label = workspace["tokens"]?["heeler_approval"]?.stringValue
            guard approvalLabels[id] != label else { return }
            approvalLabels[id] = label
            onApprovalSignal?()
        }
    }

    /// Coalesces bursts of event-driven snapshots behind a short trailing
    /// debounce so rapid status transitions do not each open a full
    /// `session.snapshot` channel, while `.connected` and explicit refreshes
    /// stay immediate.
    private func scheduleDebouncedEventResync() {
        guard !hasEnded, status == .connected else { return }
        if resyncTask != nil {
            resyncPending = true
            return
        }
        resyncDebounceTask?.cancel()
        resyncDebounceTask = Task { [weak self] in
            try? await Task.sleep(for: Self.eventResyncDebounce)
            guard !Task.isCancelled, let self, !self.hasEnded, self.status == .connected else {
                return
            }
            self.resyncDebounceTask = nil
            self.scheduleResync()
        }
    }

    /// An explicit fields refresh converges Agent values as well as the
    /// separate sidebar file. It shares the event-driven coalescing owner.
    package func refreshSidebarMetadata() async {
        forceNextSidebarLayoutRead = true
        scheduleResync()
        while let task = resyncTask {
            await task.value
        }
    }

    /// Runs one re-snapshot at a time; signals arriving mid-run coalesce into
    /// one follow-up run.
    private func scheduleResync() {
        guard !hasEnded, status == .connected else { return }
        resyncDebounceTask?.cancel()
        resyncDebounceTask = nil
        if resyncTask != nil {
            resyncPending = true
            return
        }
        resyncTask = Task { [weak self] in
            guard let self else { return }
            await runResync()
            guard !hasEnded else { return }
            resyncTask = nil
            if resyncPending {
                resyncPending = false
                scheduleResync()
            }
        }
    }

    private func runResync() async {
        snapshotRequestGeneration &+= 1
        let requestGeneration = snapshotRequestGeneration
        let epochBeforeSnapshot = snapshotEpoch
        let statusRevisionBeforeSnapshot = statusChangeRevision
        let paneRevisionBeforeSnapshot = paneChangeRevision
        let transportGenerationBeforeSnapshot = session.currentTransportGeneration
        do {
            let read = PerfTrace.beginInterval("host.snapshot", "host=\(host.name)")
            let snapshot = try await session.withTransport { transport in
                try await transport.sessionSnapshot()
            }
            PerfTrace.endInterval(read)
            guard
                !hasEnded,
                status == .connected,
                snapshotEpoch == epochBeforeSnapshot
            else { return }
            resyncRetryTask?.cancel()
            resyncRetryTask = nil
            syncError = nil
            // A replacement during this request reschedules through its
            // `.connected`, so the older generation here cannot reopen input.
            snapshotTransportGeneration = transportGenerationBeforeSnapshot
            apply(
                snapshot,
                preservingStatusChangesAfter: statusRevisionBeforeSnapshot,
                preservingPaneChangesAfter: paneRevisionBeforeSnapshot,
                requestGeneration: requestGeneration)
            await session.updateSubscriptions(
                Self.subscriptions(paneIDs: agentsByPane.keys, protocolVersion: snapshot.protocolVersion))
            let session = session
            Task { await session.redialIfHostHomeMoved() }
        } catch {
            guard
                !hasEnded,
                status == .connected,
                snapshotEpoch == epochBeforeSnapshot
            else { return }
            syncError = Self.snapshotErrorMessage(error)
            publish()
            scheduleSnapshotRetry()
        }
    }

    private func scheduleSnapshotRetry() {
        guard resyncRetryTask == nil, !hasEnded, status == .connected else { return }
        resyncRetryTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await Task.sleep(for: snapshotRetryDelay)
            } catch {
                return
            }
            guard !hasEnded, status == .connected else { return }
            resyncRetryTask = nil
            scheduleResync()
        }
    }

    private func invalidateSnapshot() {
        snapshotEpoch &+= 1
        isAwaitingSnapshot = true
        resyncPending = false
        cancelFocusTasks()
        resyncDebounceTask?.cancel()
        resyncDebounceTask = nil
        resyncRetryTask?.cancel()
        resyncRetryTask = nil
        syncError = nil
        latestStatusChanges.removeAll(keepingCapacity: true)
        latestPaneChanges.removeAll(keepingCapacity: true)
        terminalsByPane.removeAll(keepingCapacity: true)
        agentsByPane.removeAll(keepingCapacity: true)
        workspaces.removeAll(keepingCapacity: true)
        workspacesByID.removeAll(keepingCapacity: true)
    }

    private func apply(
        _ snapshot: SessionSnapshot,
        preservingStatusChangesAfter snapshotStartRevision: UInt64,
        preservingPaneChangesAfter paneStartRevision: UInt64,
        requestGeneration: UInt64
    ) {
        let span = PerfTrace.begin("host.snapshot.apply")
        defer { PerfTrace.end(span) }
        sidebarRevision &+= 1
        if appliedLayoutEpoch != snapshotEpoch || forceNextSidebarLayoutRead {
            appliedLayoutEpoch = snapshotEpoch
            forceNextSidebarLayoutRead = false
            sidebarLayoutRevision &+= 1
        }
        let builder = ConsolePaneRowBuilder(host: host, inventory: snapshot)
        let liveChange: (String) -> PaneInfo? = { [latestPaneChanges] paneID in
            guard let change = latestPaneChanges[paneID], change.revision > paneStartRevision
            else { return nil }
            return change.pane
        }
        var nextAgents = builder.agentRows(liveChange: liveChange)
        for (paneID, change) in latestStatusChanges
        where change.revision > snapshotStartRevision {
            guard var row = nextAgents[paneID] else { continue }
            row.agent.status = change.status
            nextAgents[paneID] = row
        }
        latestStatusChanges.removeAll(keepingCapacity: true)
        focusedPendingSnapshotPanes.removeAll(keepingCapacity: true)
        for (paneID, inFlight) in focusTasks where nextAgents[paneID]?.agent.status != .done {
            inFlight.task.cancel()
            focusTasks[paneID] = nil
        }
        isAwaitingSnapshot = false
        agentsByPane = nextAgents
        terminalsByPane = builder.terminalRows(agents: nextAgents, liveChange: liveChange)
        latestPaneChanges.removeAll(keepingCapacity: true)
        workspacesByID = builder.workspaceByID
        workspaces = builder.workspaceRows { workspaceID in
            ConsolePaneRowBuilder.launchDirectory(ofWorkspace: workspaceID, in: snapshot)
        }
        pruneReceiptsReintroducedByCurrentSnapshot(
            requestGeneration: requestGeneration)
        reconcileUnconfirmedWorktreeRemovals(requestGeneration: requestGeneration)
        publish()
    }

    /// A later snapshot is the source of truth for existence. If the exact
    /// removed identity appears again, it is a recreated/live worktree and
    /// must not inherit an older success surface.
    private func pruneReceiptsReintroducedByCurrentSnapshot(
        requestGeneration: UInt64
    ) {
        worktreeRemovalReceiptsByAgent = worktreeRemovalReceiptsByAgent.filter {
            agentID, record in
            guard requestGeneration > record.snapshotRequestGeneration else {
                return true
            }
            guard let agent = agentsByPane[agentID.paneID], agent.id == agentID else {
                return true
            }
            let identity = record.receipt.request.identity
            return agent.agent.workspaceID != identity.workspaceID
                || agent.repositoryCheckout.map(identity.matches) != true
        }
    }

    private func reconcileUnconfirmedWorktreeRemovals(requestGeneration: UInt64) {
        for (id, operation) in worktreeRemovalOperations {
            guard case .unconfirmed(let dispatchGeneration) = operation.phase,
                requestGeneration > dispatchGeneration
            else { continue }
            let stillPresent = workspacesByID[operation.request.identity.workspaceID]
                .flatMap(\.worktree)
                .map(RepositoryCheckout.init)
                .map(operation.request.identity.matches) == true
            worktreeRemovalOperations[id] = nil
            if !stillPresent {
                record(
                    WorktreeRemovalReceipt(
                        request: operation.request,
                        affectedAgentIDs: operation.affectedAgentIDs),
                    atSnapshotRequestGeneration: requestGeneration)
            }
        }
    }

    /// Title/cwd updates are frequent. Fold their complete PaneInfo locally
    /// rather than turning terminal output into a stream of snapshot RPCs.
    private func applyPaneChange(_ data: JSONValue) {
        guard status == .connected,
            let value = data["pane"],
            let encoded = try? JSONEncoder().encode(value),
            let pane = try? JSONDecoder().decode(PaneInfo.self, from: encoded)
        else { return }
        paneChangeRevision &+= 1
        if resyncTask != nil {
            latestPaneChanges[pane.paneID] = (paneChangeRevision, pane)
        }
        var changed = false
        if let current = agentsByPane[pane.paneID] {
            if current.agent.terminalID == pane.terminalID, pane.agent == current.agent.reportedKind,
                OpenCodeDeclaration(agent: pane.agent, tokens: pane.tokens ?? [:]) != current.agent.openCodeDeclaration
            {
                scheduleResync()
            }
            var row = current
            row.updateDirectory(from: pane)
            row.updateTitles(from: pane)
            if !row.showsSamePaneValues(as: current) {
                agentsByPane[pane.paneID] = row
                changed = true
            }
        }
        if var terminal = terminalsByPane[pane.paneID],
            terminal.terminalID == pane.terminalID,
            terminal.workspaceID == pane.workspaceID,
            terminal.tabID == pane.tabID
        {
            terminal.pane = pane
            if terminal != terminalsByPane[pane.paneID] {
                terminalsByPane[pane.paneID] = terminal
                changed = true
            }
        }
        if changed { publish() }
    }

    private func applyStatusChange(_ data: JSONValue) -> AgentStatus? {
        guard
            let paneID = data["pane_id"]?.stringValue,
            let rawStatus = data["agent_status"]?.stringValue
        else { return nil }
        let status = AgentStatus(rawValue: rawStatus)
        statusChangeRevision &+= 1
        latestStatusChanges[paneID] = (statusChangeRevision, status)
        focusedPendingSnapshotPanes.remove(paneID)
        if status != .done {
            focusTasks.removeValue(forKey: paneID)?.task.cancel()
        }
        guard var row = agentsByPane[paneID] else { return status }
        row.agent.status = status
        agentsByPane[paneID] = row
        publish()
        return status
    }

    private func publish() {
        guard !hasEnded else { return }
        if !isAwaitingSnapshot { lastKnownAgentsByPane = agentsByPane }
        onChange()
    }

    /// Names no inventory: the one snapshot feeds both the Agents and the
    /// Terminals tab, and each shows this under its own list.
    private static func snapshotErrorMessage(_ error: any Error) -> String {
        switch error {
        case TransportError.timedOut:
            String(localized: "The Host did not answer while syncing. Retrying…")
        case let apiError as HerdrAPIError:
            String(localized: "Herdr rejected the Console sync: \(apiError.message). Retrying…")
        default:
            String(localized: "Could not sync this Host. Retrying…")
        }
    }

    private static let snapshotChangeKinds: [GlobalEventKind] = [
        .paneAgentDetected, .paneCreated, .paneClosed, .paneExited,
        .workspaceCreated, .workspaceRenamed, .workspaceMetadataUpdated, .workspaceClosed,
        .workspaceMoved, .workspaceReordered,
        .tabCreated, .tabClosed, .tabRenamed, .tabMoved, .paneMoved,
    ]

    private static let resyncEventKinds =
        Set(snapshotChangeKinds.map(\.kind)).union([HerdrEventKind.eventsDropped])

    package static func subscriptions(
        paneIDs: some Sequence<String>, protocolVersion: Int? = nil
    ) -> [EventSubscription] {
        // A Host's first subscription precedes session.snapshot. Only opt
        // into protocol-19 events after a connection reports support. The
        // session offers the resulting set once to each later connection, and
        // falls back to this baseline when the Host refuses it.
        snapshotChangeKinds.filter {
            $0 != .workspaceReordered || (protocolVersion ?? 0) >= 19
        }.map(EventSubscription.global)
            + [.global(.paneUpdated)]
            + paneIDs.sorted().map { EventSubscription.pane(.agentStatusChanged, paneID: $0) }
    }
}
