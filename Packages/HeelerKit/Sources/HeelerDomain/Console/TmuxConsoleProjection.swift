import Foundation
import HeelerExtensionCore
import HeelerCore
import HeelerChatCore
import HeelerTransport

/// A tmux Host's share of the Console (ADRs 0044 and 0045): its connection,
/// the server that answers on its socket, and what that server lists. A
/// session is a Workspace, a window a Tab and a pane a Pane, as
/// `TmuxOrganization` reads them.
///
/// A Pane is its server instance and its pane id: tmux counts pane ids from
/// zero again each time it starts. The instance is kept where a herdr-core
/// Host keeps its core id, so another instance drops what this device held of
/// the last one's Panes, and a detail open on one of them keeps to it through
/// the same pin.
///
/// An Agent's status is its Pane's `@heeler-status` (ADR 0046), and Done is
/// per device: this device's seen marks and each Pane's turns are kept by
/// server instance, and written to the Host Helper's directory while this
/// device is registered there (ADR 0033).
///
/// A Pane opens live, through `terminalRunner`, and Composer Send types into
/// its Agent through that Attach's control client in checked steps
/// (`TmuxComposerSend`). New Agent, New Terminal, New Workspace, Rename
/// Workspace and Close run through `TmuxLaunch`. A Worktree is the same git as
/// a herdr-core Host, under `~/.heeler`, and its session opens through
/// `TmuxLaunch` too. An Agent is not renamed, and a Terminal is not taken over.
@MainActor
package final class TmuxConsoleProjection: ConsoleHostProjection {
    /// The catalog's Host, with the paths a connection last resolved.
    package private(set) var host: Host
    package let session: TmuxHostSession

    package private(set) var status: EventsSessionStatus?
    package private(set) var standingFailure: TransportError?
    package private(set) var latency: Duration?
    package private(set) var routeID: UUID?
    package private(set) var transportGeneration: UInt64 = 0
    /// The server on the Host's socket, while one answers. Another instance is
    /// another server, whose Panes only share ids with the last one's.
    package private(set) var server: TmuxServerStatus?
    /// Until the server that answered has listed its panes, nothing says what
    /// the Host runs.
    package private(set) var isAwaitingSnapshot = true
    package var isAwaitingCheckouts: Bool { checkoutTask != nil }

    package let syncError: String? = nil
    package private(set) var leakedEnvironmentNames: Set<String> = []
    package private(set) var kernel: String?
    package let usesProcessBoundChat = true
    package private(set) var workspaces: [ConsoleWorkspace] = []
    package private(set) var removedWorktreesByAgent: [ConsoleAgent.ID: WorktreeRemovalReceipt] = [:]
    package private(set) var terminalsByPane: [String: ConsoleTerminal] = [:]
    package private(set) var agentsByPane: [String: ConsoleAgent] = [:]
    package private(set) var lastKnownAgentsByPane: [String: ConsoleAgent] = [:]
    package private(set) var statusExplanations: [String: HerdrCoreStatusExplanation] = [:]
    package private(set) var sidebarRevision: UInt64 = 0
    package let terminalLabelKeys: [String] = []

    /// What this device keeps of the Host by server instance, and its Pins.
    private let memory: HerdrCoreHostMemory
    private let pins: PinnedAgentsStore
    private let workspacePins: PinnedWorkspacesStore?
    private let onPathsResolved: @MainActor (TmuxPaths) -> Void
    private let onSeenMarksChanged: @MainActor (String, [String: HerdrCoreTurnState.Mark]) -> Void
    private let onLatencyChange: (@MainActor @Sendable () -> Void)?
    private let onChange: @MainActor @Sendable () -> Void
    private var consumeTask: Task<Void, Never>?
    private var latencyTask: Task<Void, Never>?
    private var hasEnded = false
    /// The last inventory folded, which a seen mark folds again.
    private var inventory: TmuxInventory?
    /// OpenCode's version from the last discovery, for the next launch's `-s`.
    private var openCodeVersion: String?
    /// Counts the looks for Agents in the order they start, and names the
    /// one whose version is held, so a look answered late never takes back
    /// what a later one found. A launch reads the version right after a form
    /// opens on a remembered list, with no look of its own in between.
    private var agentLooks: UInt64 = 0
    private var openCodeVersionLook: UInt64 = 0
    /// The Panes this device shows now, whose finished turns are seen as they end.
    private var shownAgents: Set<String> = []
    /// Where Heeler's Claude Code hook script goes, read once per connection's projection.
    private var hookLocations: HostHelperProbe.Locations?
    /// The Host's one git turn at a time, shared with every other git read.
    private let gitGate: GitExecGate
    private let sendClock: BlockedCardClock
    /// Checkouts git has named, by the directory that was asked and by the checkout root.
    private var knownCheckouts: [String: HostCheckout] = [:]
    /// A newer inventory supersedes a checkout read still on its way.
    private var checkoutRefresh = 0
    private var checkoutTask: Task<Void, Never>?
    private var worktreesBeingRemoved: Set<WorktreeIdentity> = []
    /// Per-instance Chat binding revisions and dropped candidate picks (ADRs 0034 and 0044).
    private var inventoryReplacements: UInt64 = 0
    private var leakAnswers: UInt64 = 0
    private var sessionEventCounts: [String: UInt64] = [:]
    private var droppedPicks: [String: Set<String>] = [:]
    private var pickLabelsBetweenSnapshots: [String: String] = [:]
    private var launchSessions: [String: String] = [:]
    package private(set) var pickRemoval: Task<Void, Never>?
    private var chatTypings: [String: TmuxChatTyping] = [:]
    private var titleRenameTokens: [String: String] = [:]
    /// The Panes New Agent just opened, each watched until its program shows
    /// running, tmux closes the Pane, or New Agent stops waiting.
    private var launchWatches: [String: Task<Void, Never>] = [:]
    private var panesEndedAtLaunch: Set<String> = []
    private struct TerminalReconcileSignature: Equatable {
        let core: String?
        let shells: Set<ShellTerminalIdentity>
        let agents: [String: String]
    }
    private var lastReconcileSignature: TerminalReconcileSignature?

    /// `onPathsResolved` hears the paths a connection resolved again, after
    /// `host` already carries them.
    package init(
        host: Host,
        session: TmuxHostSession,
        memory: HerdrCoreHostMemory,
        pins: PinnedAgentsStore,
        workspacePins: PinnedWorkspacesStore? = nil,
        gitGate: GitExecGate,
        sendClock: BlockedCardClock = .live,
        onPathsResolved: @escaping @MainActor (TmuxPaths) -> Void,
        onSeenMarksChanged: @escaping @MainActor (String, [String: HerdrCoreTurnState.Mark]) -> Void = { _, _ in },
        onLatencyChange: (@MainActor @Sendable () -> Void)? = nil,
        onChange: @escaping @MainActor @Sendable () -> Void
    ) {
        self.host = host
        self.session = session
        self.memory = memory
        self.pins = pins
        self.workspacePins = workspacePins
        self.gitGate = gitGate
        self.sendClock = sendClock
        self.onPathsResolved = onPathsResolved
        self.onSeenMarksChanged = onSeenMarksChanged
        self.onLatencyChange = onLatencyChange
        self.onChange = onChange
        kernel = memory.kernel(for: host.id)
    }

    // MARK: Lifecycle

    package func start(isActive: Bool) {
        consumeTask = Task { [weak self, session] in
            for await update in session.updates {
                guard !Task.isCancelled, let self else { return }
                self.handle(update)
            }
        }
        // Only the wake-up: `session.currentLatency` is the value ordered
        // against the statuses, as `HostConsoleProjection` reads it.
        latencyTask = Task { [weak self, session] in
            for await _ in session.latencyUpdates {
                guard !Task.isCancelled, let self, !self.hasEnded else { return }
                self.latency = session.currentLatency
                HostLatencySampleStore.shared.record(
                    session.currentLatency,
                    routeID: session.currentRouteID,
                    routes: self.host.routes)
                if let onLatencyChange = self.onLatencyChange {
                    onLatencyChange()
                } else {
                    self.onChange()
                }
            }
        }
        if isActive {
            Task { await session.resume() }
        }
    }

    package func resume() async {
        await session.resume()
    }

    private static let foregroundRevalidationTimeout: Duration = .seconds(5)

    package func revalidate() async {
        if case .failed = status {
            beginNewActivation()
            await session.retry()
        } else {
            await session.revalidate(timeout: Self.foregroundRevalidationTimeout)
        }
    }

    package func handleNetworkPathChange() async {
        switch status {
        case .connected:
            await session.revalidate(timeout: TmuxHostSession.networkChangeProbeTimeout)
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

    package func retry() async {
        beginNewActivation()
        await session.retry()
    }

    package func cancelConnecting() async {
        await session.cancelConnecting()
    }

    package func end() {
        guard !hasEnded else { return }
        hasEnded = true
        consumeTask?.cancel()
        latencyTask?.cancel()
        pickRemoval?.cancel()
        checkoutTask?.cancel()
        consumeTask = nil
        latencyTask = nil
        pickRemoval = nil
        checkoutTask = nil
        endLaunchWatches()
        Task { [session] in await session.end() }
    }

    /// The catalog's Host changed. Paths that moved alone are what a
    /// connection resolved, here or in Host detail: they are taken as they
    /// are, and the connection stays. Anything else is another Host.
    package func adoptPaths(of catalogHost: Host) {
        guard catalogHost.tmuxPaths != host.tmuxPaths else { return }
        var moved = host
        moved.tmuxPaths = catalogHost.tmuxPaths
        guard moved == catalogHost else { return }
        host = catalogHost
        session.adoptStoredPaths(catalogHost.storedTmuxPaths)
    }

    private func beginNewActivation() {
        status = .connecting
        latency = nil
        routeID = nil
        server = nil
        invalidateInventory()
        onChange()
    }

    private func handle(_ update: TmuxHostSessionUpdate) {
        guard !hasEnded else { return }
        switch update {
        case .status(let status):
            self.status = status
            adoptKernel()
            latency = session.currentLatency
            routeID = session.currentRouteID
            transportGeneration = session.currentConnectionGeneration
            switch status {
            case .failed(let failure):
                standingFailure = failure
            case .connected, .reconnecting:
                standingFailure = nil
            case .connecting, .suspended, .ended:
                break
            }
            if status != .connected {
                server = nil
                invalidateInventory()
            }
        case .server(let server):
            adoptKernel()
            let coreBefore = memory.coreID(for: host.id)
            let marksBefore = seenMarks
            // What was listed came from the server that answered before.
            if self.server?.instance != server.instance { invalidateInventory() }
            self.server = server
            noteInstance(server.instance)
            if let coreAfter = memory.coreID(for: host.id), coreAfter != coreBefore, !marksBefore.isEmpty {
                onSeenMarksChanged(coreAfter, seenMarks)
            }
        case .paths(let paths):
            guard paths != host.tmuxPaths, paths.serves(socketName: host.tmuxSocketName) else { return }
            host.tmuxPaths = paths
            onPathsResolved(paths)
            Task { [weak self] in await self?.refreshStoredPaths(paths) }
        case .inventory(let inventory):
            guard status == .connected, server != nil else { return }
            replaceInventory(with: inventory)
        case .environment(let names):
            guard status == .connected, server != nil else { return }
            if names != leakedEnvironmentNames {
                leakedEnvironmentNames = names
                leakAnswers &+= 1
            }
        }
        onChange()
    }

    private func adoptKernel() {
        guard let next = session.currentKernel, next != kernel else { return }
        kernel = next
        memory.noteKernel(next, for: host.id)
    }

    // MARK: Inventory

    /// The server instance this inventory's pane ids mean, where a herdr-core
    /// Host has the core its addresses mean.
    package var inventoryCore: String? {
        memory.coreID(for: host.id)
    }

    /// A Pane belongs to its server: another server's pane ids start over.
    package var keepsDetailsToInventory: Bool { true }

    package var leftInventoryMessage: String { TerminalStatusPresentation.tmuxServerGoneMessage }

    package var leftInventoryError: TransportError { .tmuxServerGone }

    /// Whether what keeps to `pin` still means this inventory's Panes.
    package func admits(_ pin: TerminalCorePin) -> Bool {
        inventoryCore.map(pin.admits) ?? true
    }

    /// The listed Pane, for a check that must see the process still there.
    package func inventoryPane(_ paneID: String) -> TmuxInventory.Pane? {
        inventory?.panes.first(where: { $0.paneID == paneID && !$0.isInHeelerSession })
            ?? inventory?.panes.first(where: { $0.paneID == paneID })
    }

    /// Tools-keyboard Esc declines only while Claude Code is asking something.
    /// Any other Esc, including one while Claude is Working, is just a key.
    package static func toolsEscapeDeclines(kind: String?, status: AgentStatus) -> Bool {
        kind == ChatProgram.claude.rawValue && status == .blocked
    }

    /// Heeler's own answer on this Pane (ADR 0046). A decline writes idle;
    /// any other answer writes working. Navigation keys are not answers, and
    /// neither is an Enter whose selected option this caller does not know.
    /// Claude Code idle and working also clear `@heeler-ask`.
    package func recordHeelerAnswer(declines: Bool, on paneID: String) async -> TmuxStatusWrite.Outcome {
        guard let kind = agentsByPane[paneID]?.agent.kind, let program = ChatProgram(rawValue: kind) else {
            return .failed
        }
        return await writeHeelerStatus(
            TmuxStatusReport(
                state: declines ? "idle" : "working", app: TmuxComposerStop.reportedApp(program)),
            on: paneID)
    }

    /// Heeler's own write of this Pane's `@heeler-status` (ADR 0046). Idle and
    /// working for Claude Code also clear `@heeler-ask`. One compare: a value
    /// that changed first is left as it is.
    package func writeHeelerStatus(_ report: TmuxStatusReport, on paneID: String) async -> TmuxStatusWrite.Outcome {
        guard let pane = inventoryPane(paneID), let paths = server?.paths else {
            return .failed
        }
        let clearAsk = report.app == "claude-code" && (report.state == "idle" || report.state == "working")
        let session = session
        return await TmuxStatusWrite.apply(
            report, expecting: pane.status, pane: paneID, clearAsk: clearAsk, paths: paths
        ) { command in
            try await session.withTransport { transport in
                try await transport.runTmuxScript(command.script, throughLoginShell: command.throughLoginShell)
            }
        }
    }

    /// Whether the last inventory snapshot already shows `paneID` gone or dead.
    package func hasPaneEnded(_ paneID: String) -> Bool {
        guard !isAwaitingSnapshot else { return false }
        guard terminalsByPane[paneID] != nil else { return true }
        return inventory?.panes.first(where: { $0.paneID == paneID })?.isDead == true
    }

    package func readPaneForeground(_ paneID: String) async throws -> TmuxPaneForeground {
        try await session.withTransport { try await $0.readPaneForeground(paneID) }
    }

    /// Another instance is another server, whose pane ids only repeat the last
    /// one's: the Pins on those go, with whatever else this device kept of
    /// them, its turns and seen marks with the memory's core id. A detail
    /// still open shows the last server's Pane, so it sees none of the new
    /// one's turns. Pins go first, so a crash in between still finds another
    /// instance next time.
    private func noteInstance(_ instance: TmuxServerInstance) {
        if let known = memory.coreID(for: host.id), known != instance.id {
            pins.removePins(hostID: host.id)
            workspacePins?.removeWorkspaceIDPins(hostID: host.id)
            pickRemoval?.cancel()
            pickRemoval = nil
            lastKnownAgentsByPane = [:]
            shownAgents = []
            sessionEventCounts = [:]
            droppedPicks = [:]
            pickLabelsBetweenSnapshots = [:]
            launchSessions = [:]
            chatTypings = [:]
            titleRenameTokens = [:]
            inventory = nil
            endLaunchWatches()
        }
        memory.noteCore(instance.id, for: host.id)
    }

    private func invalidateInventory() {
        if let inventory {
            var picks: [String: String] = [:]
            for pane in inventory.panes where !pane.chatPick.isEmpty && picks[pane.paneID] == nil {
                picks[pane.paneID] = pane.chatPick
            }
            pickLabelsBetweenSnapshots = picks
        }
        isAwaitingSnapshot = true
        inventory = nil
        workspaces = []
        terminalsByPane = [:]
        agentsByPane = [:]
        statusExplanations = [:]
        leakedEnvironmentNames = []
        titleRenameTokens = [:]
        lastReconcileSignature = nil
        checkoutTask?.cancel()
        checkoutTask = nil
    }

    /// Each snapshot is the whole inventory, so nothing is carried over. Its
    /// rows name their server, which the loop asked later than `server` did.
    private func replaceInventory(with inventory: TmuxInventory) {
        let coreBefore = memory.coreID(for: host.id)
        let marksBefore = seenMarks
        if let instance = inventory.instance { noteInstance(instance) }
        let previousInventory = self.inventory
        let listed = Set(inventory.panes.map(\.paneID))
        pins.retainPins(hostID: host.id, paneIDs: listed)
        memory.retainTmuxPanes(listed, for: host.id)
        chatTypings = chatTypings.filter { listed.contains($0.key) }
        launchSessions = launchSessions.filter { listed.contains($0.key) || launchWatches[$0.key] != nil }
        noteSessionEvidence(in: inventory, previous: previousInventory)
        noteTurns(in: inventory)
        let coreAfter = memory.coreID(for: host.id)
        let marksAfter = seenMarks
        if let coreAfter, (coreAfter != coreBefore && !marksBefore.isEmpty) || marksAfter != marksBefore {
            onSeenMarksChanged(coreAfter, marksAfter)
        }
        self.inventory = inventory
        rebuildRows()
        settleLaunchWatches()
        refreshMissingCheckouts(in: inventory)
    }

    private struct PaneSessionSignature: Equatable {
        let processID: Int
        let command: String
        let path: String
        let isDead: Bool
        let status: String
        let agentSession: String
        let chatPick: String
        let foregroundArguments: [String]?

        init(_ pane: TmuxInventory.Pane) {
            processID = pane.processID
            command = pane.command
            path = pane.path
            isDead = pane.isDead
            status = pane.status
            agentSession = pane.agentSession
            chatPick = pane.chatPick
            foregroundArguments = pane.foregroundArguments
        }
    }

    private static func representativePanes(in inventory: TmuxInventory) -> [String: TmuxInventory.Pane] {
        var chosen: [String: TmuxInventory.Pane] = [:]
        for pane in inventory.panes {
            if let existing = chosen[pane.paneID] {
                if existing.isInHeelerSession, !pane.isInHeelerSession {
                    chosen[pane.paneID] = pane
                }
            } else {
                chosen[pane.paneID] = pane
            }
        }
        return chosen
    }

    private func noteSessionEvidence(in inventory: TmuxInventory, previous: TmuxInventory?) {
        pickLabelsBetweenSnapshots = [:]
        let current = Self.representativePanes(in: inventory)
        for (paneID, pane) in current {
            forgetDroppedPicks(at: paneID, except: pane.chatPick.isEmpty ? nil : pane.chatPick)
        }
        guard let previous else {
            inventoryReplacements &+= 1
            return
        }
        let prior = Self.representativePanes(in: previous)
        sessionEventCounts = sessionEventCounts.filter { current[$0.key] != nil }
        for (paneID, pane) in current {
            if prior[paneID].map(PaneSessionSignature.init) != PaneSessionSignature(pane) {
                sessionEventCounts[paneID, default: 0] &+= 1
            }
        }
    }

    private func noteTurns(in inventory: TmuxInventory) {
        memory.updateTmuxTurnStates(for: host.id) { states in
            var noted: Set<String> = []
            for pane in inventory.panes where noted.insert(pane.paneID).inserted {
                let status = TmuxProgramStatus(option: pane.status)
                if let kind = TmuxAgentRule.agentKind(in: pane) {
                    let isShown = shownAgents.contains(pane.paneID)
                    var state = states[pane.paneID] ?? TmuxTurnState()
                    state.noteSample(status, kind: kind, isShown: isShown)
                    states[pane.paneID] = state
                } else if states[pane.paneID] != nil || status.turn > 0 {
                    var state = states[pane.paneID] ?? TmuxTurnState()
                    state.noteNoAgent(status)
                    states[pane.paneID] = state
                }
            }
        }
    }

    private func rebuildRows() {
        guard let inventory else { return }
        let statuses = memory.tmuxTurnStates(for: host.id).mapValues(\.agentStatus)
        let organization = TmuxOrganization.build(inventory, statuses: statuses, checkouts: knownCheckouts)
        let builder = ConsolePaneRowBuilder(host: host, inventory: organization.snapshot)
        var agents = builder.agentRows(liveChange: { _ in nil })
        var rows = builder.terminalRows(agents: agents, liveChange: { _ in nil })
        for pane in organization.panes {
            agents[pane.paneID]?.tabLabelIsAutomatic = pane.windowRenamesAutomatically
            rows[pane.paneID]?.gridColumns = pane.width
            rows[pane.paneID]?.gridRows = pane.height
            rows[pane.paneID]?.tabLabelIsAutomatic = pane.windowRenamesAutomatically
            rows[pane.paneID]?.foregroundCommand = pane.isDead
                ? nil : TerminalForegroundCommand.text(arguments: pane.foregroundArguments ?? [], name: pane.command)
        }
        terminalsByPane = rows
        agentsByPane = agents
        lastKnownAgentsByPane = agents
        statusExplanations = Dictionary(
            uniqueKeysWithValues: organization.panes.compactMap { pane in
                guard rows[pane.paneID]?.isAgent == true else { return nil }
                let status = statuses[pane.paneID] ?? .unknown
                return HerdrCoreStatusExplanation(pane: pane, agentStatus: status).map { (pane.paneID, $0) }
            })
        let declaredLeads = Dictionary(
            organization.panes.map { ($0.sessionID, $0.helperLead) }, uniquingKeysWith: { first, _ in first })
        workspaces = builder.workspaceRows().map { workspace in
            var workspace = workspace
            workspace.helperLead = .declared(declaredLeads[workspace.id] ?? "")
            return workspace
        }
        let signature = TerminalReconcileSignature(
            core: inventoryCore,
            shells: Set(rows.values.lazy.filter { !$0.isAgent }.map {
                ShellTerminalIdentity(paneID: $0.paneID, tabID: $0.tabID, terminalID: $0.terminalID)
            }),
            agents: agents.mapValues(\.agent.terminalID))
        isAwaitingSnapshot = false
        if lastReconcileSignature != signature {
            lastReconcileSignature = signature
            sidebarRevision &+= 1
        }
    }

    package func refreshTerminalInventory() async {}
    package func refreshSidebarMetadata() async {}

    package func setShownAgents(_ paneIDs: Set<String>) {
        let opened = paneIDs.subtracting(shownAgents)
        shownAgents = paneIDs
        let known = memory.tmuxTurnStates(for: host.id)
        let opening = opened.filter { known[$0] != nil }
        guard !opening.isEmpty else { return }
        let wasDone = doneAgents
        let marksBefore = seenMarks
        memory.updateTmuxTurnStates(for: host.id) { states in
            for paneID in opening {
                states[paneID]?.markSeen()
            }
        }
        reportSeenMarks(ifChangedFrom: marksBefore)
        guard doneAgents != wasDone else { return }
        rebuildRows()
        onChange()
    }

    private var seenMarks: [String: HerdrCoreTurnState.Mark] {
        memory.tmuxTurnStates(for: host.id).compactMapValues(\.seen)
    }

    /// Every mark this device holds, for a new registration's first file.
    package var currentSeenMarks: (core: String, marks: [String: HerdrCoreTurnState.Mark])? {
        memory.coreID(for: host.id).map { ($0, seenMarks) }
    }

    private func reportSeenMarks(ifChangedFrom before: [String: HerdrCoreTurnState.Mark]) {
        let marks = seenMarks
        guard marks != before, let core = memory.coreID(for: host.id) else { return }
        onSeenMarksChanged(core, marks)
    }

    private var doneAgents: Set<String> {
        Set(memory.tmuxTurnStates(for: host.id).filter(\.value.isDone).keys)
    }

    package func paneExists(_ paneID: String) async throws -> Bool {
        terminalsByPane[paneID] != nil
    }

    // MARK: Launches, rename and close

    private var unavailable: TransportError {
        .hostFeatureUnavailable(feature: String(localized: "This action on a Tmux Host"))
    }

    /// Through the user's interactive shell, as a herdr-core Host does, so the
    /// picker lists what an Agent launched that way would find (ADR 0032).
    package func availableAgentKinds() async throws -> [SupportedAgentKind] {
        agentLooks &+= 1
        let look = agentLooks
        let facts = try await session.withTransport { await $0.hostFacts() }
        let shell = facts.shell.flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/sh"
        let nonce = HostProcessReader.makeNonce()
        guard case .posixScript(let script) = HerdrCoreLaunch.discovery(shell: shell, nonce: nonce) else {
            throw unavailable
        }
        let result = try await session.withTransport { transport in
            try await transport.runTmuxScript(script, throughLoginShell: true)
        }
        guard result.exitStatus == 0,
            let installed = try? HerdrCoreLaunch.installedAgents(stdout: result.stdout, nonce: nonce)
        else {
            throw TransportError.malformedResponse(
                String(localized: "The Host's shell did not finish looking for Agents."))
        }
        if look > openCodeVersionLook {
            openCodeVersion = installed.openCodeVersion
            openCodeVersionLook = look
        }
        return installed.kinds
    }

    package func startAgent(_ request: AgentLaunchRequest) async throws -> Agent {
        let server = try await launchServer()
        let cwd = try await windowDirectory(
            workspaceID: request.workspaceID, asked: request.cwd, on: server)
        let resolved = AgentLaunchRequest(
            kind: request.kind,
            name: request.name,
            arguments: request.arguments,
            workspaceID: request.workspaceID,
            cwd: cwd,
            tabLabel: request.tabLabel,
            environment: request.environment)
        let hooks = await hookSettings(for: resolved)
        let launch = try command { try TmuxLaunch.agentWindow(resolved, on: server, hookSettings: hooks) }
        let made = try await created(launch)
        if let sessionID = launch.launchSessionID { launchSessions[made.paneID] = sessionID }
        watchLaunch(made.paneID, paths: server.paths)
        return Agent(
            terminalID: made.paneID, kind: resolved.kind, title: "", status: .unknown,
            workspaceID: resolved.workspaceID ?? "", tabID: made.windowID, paneID: made.paneID,
            cwd: cwd, revision: 0, name: resolved.name)
    }

    package func startAgentInNewWorktree(
        _ request: AgentLaunchRequest, worktree: WorktreeSpec
    ) async throws -> Agent {
        let directory = try worktree.sourceDirectory ?? sourceDirectory(for: request)
        let server = try await launchServer()
        let hooks = await hookSettings(for: request)
        let created = try await worktreeGit().create(
            branch: worktree.branch ?? "", from: directory, startPoint: worktree.base)
        // Before the session's first row, so it already reads as the Worktree it is.
        knownCheckouts[created.path] = HostCheckout(
            root: created.path, mainCheckout: created.mainCheckout, isLinkedWorktree: true)
        knownCheckouts[created.mainCheckout] = HostCheckout(
            root: created.mainCheckout, mainCheckout: created.mainCheckout, isLinkedWorktree: false)
        let made: TmuxLaunch.Created
        do {
            made = try await openWorktreeSession(
                request, directory: created.path, branch: worktree.branch ?? "", on: server, hookSettings: hooks)
        } catch {
            throw WorktreeAgentStartFailure(checkoutPath: created.path, underlying: error)
        }
        guard let sessionID = made.sessionID else {
            await endOpened(made)
            throw WorktreeAgentStartFailure(
                checkoutPath: created.path,
                underlying: TransportError.malformedResponse(
                    String(localized: "Tmux: The command printed no session.")))
        }
        do {
            _ = try await perform(
                TmuxLaunch.setWorktree(session: sessionID, path: created.path, paths: server.paths))
        } catch {
            // A program that ends at once takes its window, and the session,
            // with it: the option then has no session to go on.
            if await isClosed(made.paneID, paths: server.paths) {
                throw WorktreeAgentStartFailure(
                    checkoutPath: created.path, underlying: ProgramEndedAtLaunch(exit: ProgramExit(code: nil)))
            }
            await endOpened(made)
            throw WorktreeAgentStartFailure(checkoutPath: created.path, underlying: error)
        }
        // The program can still end now, after the session was marked.
        watchLaunch(made.paneID, paths: server.paths)
        if self.server == nil { await session.askNow() }
        return Agent(
            terminalID: made.paneID, kind: request.kind, title: "", status: .unknown,
            workspaceID: sessionID, tabID: made.windowID, paneID: made.paneID,
            cwd: created.path, revision: 0, name: request.name)
    }

    package func startAgentInNewWorkspace(
        _ request: AgentLaunchRequest, workspace: NewWorkspaceSpec
    ) async throws -> Agent {
        let server = try await launchServer()
        let hooks = await hookSettings(for: request)
        let launch = try command { try TmuxLaunch.agentSession(request, workspace: workspace, on: server, hookSettings: hooks) }
        let made = try await created(launch)
        if let sessionID = launch.launchSessionID { launchSessions[made.paneID] = sessionID }
        watchLaunch(made.paneID, paths: server.paths)
        if self.server == nil { await session.askNow() }
        return Agent(
            terminalID: made.paneID, kind: request.kind, title: "", status: .unknown,
            workspaceID: made.sessionID ?? "", tabID: made.windowID, paneID: made.paneID,
            cwd: workspace.directory, revision: 0, name: request.name)
    }

    /// tmux closes a Pane with its program and keeps no exit code (Heeler never
    /// sets `remain-on-exit`, ADR 0044), so the only end known here is a
    /// program New Agent just started whose Pane closed before it showed running.
    package func programExit(ofPane paneID: String) -> ProgramExit? {
        panesEndedAtLaunch.contains(paneID) ? ProgramExit(code: nil) : nil
    }

    /// A Pane New Agent just opened, listed while its foreground is still the
    /// shell its launch runs the program through, reading its startup files.
    /// The Agent rule already names the program from that shell's arguments.
    package func isStartingProgram(ofPane paneID: String) -> Bool {
        guard launchWatches[paneID] != nil, let pane = inventoryPane(paneID) else { return false }
        return HerdrCoreShellLaunch.launch(in: pane.foregroundArguments ?? []) != nil
    }

    package func createShellTerminal(
        _ request: ShellTerminalCreationRequest
    ) async throws -> ShellTerminalIdentity {
        let server = try await launchServer()
        let cwd = try await windowDirectory(
            workspaceID: request.workspaceID, asked: request.cwd, on: server)
        let resolved = ShellTerminalCreationRequest(
            workspaceID: request.workspaceID, cwd: cwd, label: request.label)
        let made = try await created(try command { try TmuxLaunch.shellWindow(resolved, on: server) })
        return ShellTerminalIdentity(paneID: made.paneID, tabID: made.windowID, terminalID: made.paneID)
    }

    package func createShellWorkspace(
        _ workspace: NewWorkspaceSpec, tabLabel: String?
    ) async throws -> ShellTerminalIdentity {
        let server = try await launchServer()
        let made = try await created(try command { try TmuxLaunch.shellSession(workspace, tab: tabLabel, on: server) })
        if self.server == nil { await session.askNow() }
        return ShellTerminalIdentity(paneID: made.paneID, tabID: made.windowID, terminalID: made.paneID)
    }

    package func closePane(_ paneID: String) async throws {
        _ = try await perform(TmuxLaunch.killPane(paneID, paths: try runningPaths()))
    }

    package func closeTab(_ tabID: String) async throws {
        _ = try await perform(TmuxLaunch.killWindow(tabID, paths: try runningPaths()))
    }

    package func movePane(_ paneID: String, to destination: PaneMoveDestination) async throws -> String {
        guard let server, let inventory, inventory.instance == server.instance,
            let pane = TmuxOrganization.build(inventory).panes.first(where: { $0.paneID == paneID })
        else { throw TransportError.tmuxPaneGone }
        let target: String
        var temporary: TmuxLaunch.Created?
        switch destination {
        case .workspace(let id):
            guard id != pane.sessionID, inventory.panes.contains(where: { $0.sessionID == id && !$0.isInHeelerSession })
            else { throw TransportError.malformedResponse(String(localized: "The destination Workspace has changed.")) }
            target = id
        case .newWorkspace:
            // A session must start with one Pane. Its bounded process also
            // exits if SSH disappears before the creation receipt arrives.
            let initial = try await created(TmuxLaunch.checked(
                target: paneID, instance: server.instance, commands: [
                    ["new-session", "-d", "-E", "-P", "-F", TmuxLaunch.sessionFormat, "-c", pane.path, "/bin/sleep", "30"],
                    ["set-option", "-w", "remain-on-exit", "off"],
                ], paths: server.paths))
            guard let id = initial.sessionID else { throw TransportError.tmuxPaneGone }
            temporary = initial
            target = id
        }

        let result: GitExecResult
        do {
            result = try await perform(TmuxLaunch.movePane(pane, to: target, on: server))
        } catch {
            if let temporary { await closeMovePlaceholder(temporary, on: server) }
            throw error
        }
        if let temporary { await closeMovePlaceholder(temporary, on: server) }
        switch String(decoding: result.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) {
        case "heeler-moved": return paneID
        case "heeler-shared-window":
            throw TransportError.malformedResponse(String(localized: "This Tab has one Pane and is linked to multiple Workspaces. Move its window link in Tmux."))
        default: throw TransportError.tmuxPaneGone
        }
    }

    private func closeMovePlaceholder(_ placeholder: TmuxLaunch.Created, on server: TmuxServerStatus) async {
        _ = try? await perform(TmuxLaunch.checked(
            target: placeholder.paneID, instance: server.instance,
            condition: "#{==:#{pane_id}:#{window_id},\(placeholder.paneID):\(placeholder.windowID)}",
            commands: [["kill-pane", "-t", placeholder.paneID]], paths: server.paths))
    }

    package func listWorktrees(forWorkspaceID workspaceID: String) async throws -> WorktreeListResponse {
        guard let path = workspaces.first(where: { $0.id == workspaceID })?.checkoutPath,
            let checkout = knownCheckouts[path], let main = checkout.mainCheckout
        else { throw WorktreeRemovalError.staleIdentity }
        let entries = try await worktreeGit().list(in: path)
        let panes = inventory?.panes ?? []
        return WorktreeListResponse(
            source: WorktreeSourceInfo(
                repoKey: main, repoName: HerdrCoreWorktrees.repositoryName(mainCheckout: main),
                repoRoot: main, sourceCheckoutPath: path, sourceWorkspaceID: workspaceID),
            worktrees: entries.map { entry in
                let open = workspaces.first { $0.checkoutPath == entry.path }?.id
                    ?? panes.first { $0.worktree == entry.path }?.sessionID
                return WorktreeInfo(
                    isBare: entry.isBare, isDetached: entry.isDetached,
                    isLinkedWorktree: entry.isLinkedWorktree, isPrunable: entry.isPrunable,
                    label: entry.label, path: entry.path, branch: entry.branch, openWorkspaceID: open)
            })
    }

    package func worktreeRemovalRisk(_ request: WorktreeRemovalRequest) async throws -> WorktreeRemovalRisk? {
        try await worktreeGit().removalRisk(ofCheckout: request.identity.checkoutPath)
    }

    /// Every Pane of each session carrying this checkout ends first, found by
    /// `@heeler-worktree`, never by the session's name. git then removes the
    /// checkout. What the checkout would lose is checked against the confirmation
    /// before anything ends, and again once the Panes have ended.
    package func removeWorktree(_ request: WorktreeRemovalRequest) async throws -> WorktreeRemovalReceipt {
        let identity = request.identity
        guard identity.hostID == host.id else { throw WorktreeRemovalError.staleIdentity }
        guard !isAwaitingSnapshot else {
            throw TransportError.sshUnreachable(detail: String(localized: "The Host is not connected."))
        }
        guard worktreesBeingRemoved.insert(identity).inserted else {
            throw WorktreeRemovalError.alreadyInProgress
        }
        defer { worktreesBeingRemoved.remove(identity) }

        let git = try await beforeEnding { try await worktreeGit() }
        if let workspace = workspaces.first(where: { $0.id == identity.workspaceID }),
            workspace.checkoutPath != identity.checkoutPath
        {
            throw WorktreeRemovalError.staleIdentity
        }
        let mainCheckout = try await beforeEnding { try await git.verifiedMainCheckout(of: identity) }
        let risk = try await beforeEnding { try await git.removalRisk(ofCheckout: identity.checkoutPath) }
        guard risk.isCovered(by: request.toldRisk) else {
            throw WorktreeRemovalError.changedSinceConfirmation
        }

        let sessions = sessionsCarrying(identity.checkoutPath)
        let affected = Set(
            agentsByPane.values.filter { sessions.contains($0.agent.workspaceID) }.map(\.id))
        try await endPanes(ofCheckout: identity.checkoutPath)
        let settled = try await git.riskOnceTerminalsEnded(ofCheckout: identity.checkoutPath)
        guard settled.isCovered(by: request.toldRisk) else {
            throw WorktreeRemovalError.changedWhileTerminalsEnded
        }
        try await git.remove(
            path: identity.checkoutPath, mainCheckout: mainCheckout, force: settled.requiresForce)

        let receipt = WorktreeRemovalReceipt(request: request, affectedAgentIDs: affected)
        knownCheckouts[identity.checkoutPath] = nil
        for agent in affected { removedWorktreesByAgent[agent] = receipt }
        rebuildRows()
        onChange()
        return receipt
    }

    package func launchDirectory(ofWorkspace workspaceID: String, asked: String) -> String {
        resolvedLaunchDirectory(workspaceID: workspaceID, asked: asked) ?? asked
    }

    /// Where a launch in `workspaceID` starts before asking the Host for its home:
    /// the directory asked for, else the session's checkout or first shown Pane's
    /// directory.
    private func resolvedLaunchDirectory(workspaceID: String?, asked: String?) -> String? {
        if let trimmed = asked?.trimmingCharacters(in: .whitespacesAndNewlines),
            host.reportedDirectoryStartsTerminals(trimmed)
        {
            return trimmed
        }
        guard let workspaceID, !workspaceID.isEmpty, let inventory else { return nil }
        return TmuxOrganization.directory(ofSession: workspaceID, in: inventory)
    }

    private func windowDirectory(
        workspaceID: String?, asked: String?, on server: TmuxLaunch.Server
    ) async throws -> String {
        guard let workspaceID, !workspaceID.isEmpty else {
            throw transportError(.missingTarget)
        }
        guard server.running else {
            throw transportError(.serverNotRunning)
        }
        if let directory = resolvedLaunchDirectory(workspaceID: workspaceID, asked: asked) {
            return directory
        }
        let home = try await remoteHomeDirectory()
        guard host.reportedDirectoryStartsTerminals(home) else {
            throw transportError(.missingTarget)
        }
        return home
    }

    /// The directory the Worktree is branched from: the launch's own, else the
    /// session's directory.
    private func sourceDirectory(for request: AgentLaunchRequest) throws -> String {
        guard let directory = resolvedLaunchDirectory(workspaceID: request.workspaceID, asked: request.cwd) else {
            throw HerdrCoreWorktreeError.notInGitRepository
        }
        return directory
    }

    /// Up to eight names. A session created between the read and `new-session`
    /// comes back as a duplicate, and the next number is tried.
    private func openWorktreeSession(
        _ request: AgentLaunchRequest, directory: String, branch: String, on server: TmuxLaunch.Server,
        hookSettings: String?
    ) async throws -> TmuxLaunch.Created {
        var taken = Set(inventory?.panes.map(\.sessionName) ?? [])
        var name = TmuxLaunch.sessionName(forBranch: branch, taken: taken)
        var lastDuplicate: TransportError?
        for _ in 0..<8 {
            do {
                let launch = try command {
                    try TmuxLaunch.agentSession(
                        request, workspace: NewWorkspaceSpec(directory: directory, label: name),
                        on: server, hookSettings: hookSettings)
                }
                let made = try await created(launch)
                if let sessionID = launch.launchSessionID { launchSessions[made.paneID] = sessionID }
                return made
            } catch let error as TransportError {
                guard case .malformedResponse(let message) = error, message.contains("duplicate session") else {
                    throw error
                }
                taken.insert(name)
                name = TmuxLaunch.sessionName(forBranch: branch, taken: taken)
                lastDuplicate = error
            }
        }
        throw lastDuplicate
            ?? TransportError.malformedResponse(String(localized: "Tmux: The session name is already taken."))
    }

    /// Whether tmux has closed `pane`. Only tmux refusing to find it says so;
    /// a link that failed says nothing about the Pane.
    private func isClosed(_ pane: String, paths: TmuxPaths) async -> Bool {
        do {
            _ = try await perform(TmuxLaunch.hasPane(pane, paths: paths))
            return false
        } catch TransportError.malformedResponse {
            return true
        } catch {
            return false
        }
    }

    /// As long as New Agent waits for the row (`ConsoleStore.waitForAgent`).
    private static let launchWatchLimit: Duration = .seconds(5)
    /// Between two asks about a launched Pane that no snapshot lists.
    private static let launchCheckInterval: Duration = .milliseconds(750)

    /// Watches the Pane a launch opened until a snapshot shows its program
    /// running or tmux no longer finds it. A Pane that opened and closed
    /// between two of the inventory loop's asks changes no snapshot, so while
    /// none lists it, tmux is asked.
    private func watchLaunch(_ paneID: String, paths: TmuxPaths) {
        launchWatches[paneID]?.cancel()
        launchWatches[paneID] = Task { [weak self] in
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: Self.launchWatchLimit)
            while clock.now < deadline {
                guard (try? await Task.sleep(for: Self.launchCheckInterval)) != nil, let self else { return }
                guard self.terminalsByPane[paneID] == nil else { continue }
                let closed = await self.isClosed(paneID, paths: paths)
                guard !Task.isCancelled else { return }
                if closed {
                    self.panesEndedAtLaunch.insert(paneID)
                    break
                }
            }
            guard !Task.isCancelled, let self else { return }
            self.launchWatches[paneID] = nil
            self.onChange()
        }
    }

    /// A watched Pane listed with its program running is an ordinary Agent,
    /// whose later end is no end at launch.
    private func settleLaunchWatches() {
        for paneID in Array(launchWatches.keys)
        where agentsByPane[paneID] != nil && !isStartingProgram(ofPane: paneID) {
            launchWatches.removeValue(forKey: paneID)?.cancel()
        }
    }

    private func endLaunchWatches() {
        for watch in launchWatches.values { watch.cancel() }
        launchWatches = [:]
        panesEndedAtLaunch = []
    }

    /// The session Heeler opened and could not mark. The checkout stays.
    private func endOpened(_ made: TmuxLaunch.Created) async {
        guard let paths = try? runningPaths() else { return }
        _ = try? await perform(TmuxLaunch.killPane(made.paneID, paths: paths))
    }

    private func worktreeGit() async throws -> HerdrCoreWorktreeGit {
        let services = try await session.withTransport { $0.hostServices }
        return HerdrCoreWorktreeGit(services: services, gate: gitGate, checkoutRoot: ".heeler")
    }

    /// A link lost while the checkout is read has ended nothing yet.
    private func beforeEnding<T>(_ read: () async throws -> T) async throws -> T {
        do {
            return try await read()
        } catch let error as TransportError where error.isRetryable && error != .cancelled {
            throw WorktreeRemovalError.connectionFailedBeforeEnding
        }
    }

    private func sessionsCarrying(_ path: String) -> Set<String> {
        Set(inventory?.panes.filter { $0.worktree == path }.map(\.sessionID) ?? [])
    }

    /// A Pane that joined while the kills were on their way ends too. One that
    /// tmux has already dropped is already ended. After a few rounds of new
    /// Panes, this stops and says so.
    private func endPanes(ofCheckout path: String) async throws {
        var ended: Set<String> = []
        for _ in 0..<Self.paneEndingRounds {
            guard !isAwaitingSnapshot, let inventory else { throw WorktreeRemovalError.terminalsNotEnded }
            let sessions = Set(inventory.panes.filter { $0.worktree == path }.map(\.sessionID))
            var left: [String] = []
            var seen: Set<String> = []
            for pane in inventory.panes where sessions.contains(pane.sessionID) {
                guard seen.insert(pane.paneID).inserted, !ended.contains(pane.paneID) else { continue }
                left.append(pane.paneID)
            }
            guard !left.isEmpty else { return }
            let paths: TmuxPaths
            do {
                paths = try runningPaths()
            } catch {
                throw WorktreeRemovalError.terminalsNotEnded
            }
            for paneID in left {
                do {
                    _ = try await perform(TmuxLaunch.killPane(paneID, paths: paths))
                } catch let error as TransportError {
                    guard case .malformedResponse(let message) = error, message.contains("can't find pane") else {
                        throw WorktreeRemovalError.terminalsNotEnded
                    }
                } catch {
                    throw WorktreeRemovalError.terminalsNotEnded
                }
                ended.insert(paneID)
            }
        }
        throw WorktreeRemovalError.terminalsNotEnded
    }

    private static let paneEndingRounds = 4

    /// Paths an inventory names and git has not. One read, then the rows; it does
    /// not ask again from the rows it just built.
    private func refreshMissingCheckouts(in inventory: TmuxInventory) {
        let missing = Array(Set(inventory.panes.compactMap { pane -> String? in
            let path = pane.worktree
            guard !path.isEmpty, knownCheckouts[path] == nil else { return nil }
            return path
        })).sorted()
        guard !missing.isEmpty else { return }
        checkoutRefresh &+= 1
        let generation = checkoutRefresh
        checkoutTask?.cancel()
        checkoutTask = Task { [weak self] in
            await self?.fetchCheckouts(missing, generation: generation)
        }
    }

    private func fetchCheckouts(_ directories: [String], generation: Int) async {
        defer {
            if generation == checkoutRefresh {
                checkoutTask = nil
            }
        }
        guard !hasEnded else { return }
        guard let services = try? await session.withTransport({ $0.hostServices }) else {
            if generation == checkoutRefresh {
                checkoutTask = nil
                onChange()
            }
            return
        }
        let answers = try? await gitGate.run { try await services.checkouts(for: directories) }
        guard generation == checkoutRefresh, !hasEnded else { return }
        checkoutTask = nil
        var noted = false
        if let answers {
            for (asked, checkout) in answers {
                knownCheckouts[asked] = checkout
                knownCheckouts[checkout.root] = checkout
                noted = true
            }
        }
        if noted {
            rebuildRows()
        }
        onChange()
    }

    package func focusAgent(_ paneID: String) async throws {}
    package func renameAgent(_ paneID: String, name: String?) async throws {
        if let name, let error = AgentName.validationError(name) { throw TransportError.malformedResponse(error) }
        guard let server, let expected = agentsByPane[paneID]?.agent.kind,
            case .live(let sample) = try await readPaneForeground(paneID),
            sample.instance == server.instance, let owner = sample.foregroundPID,
            TmuxAgentRule.agentKind(in: sample.pane) == expected
        else { throw TransportError.tmuxPaneGone }
        let result = try await perform(TmuxLaunch.renameAgent(sample, owner: owner, kind: expected, name: name, paths: server.paths))
        guard String(decoding: result.stdout, as: UTF8.self).split(whereSeparator: \.isNewline).last == "heeler-named"
        else { throw TransportError.tmuxPaneGone }
    }

    package func renameTab(_ tabID: String, label: String) async throws {
        guard let server, inventory?.instance == server.instance,
            inventory?.panes.contains(where: { $0.windowID == tabID && !$0.isInHeelerSession }) == true
        else { throw TransportError.tmuxPaneGone }
        let result = try await perform(TmuxLaunch.checked(
            target: tabID, instance: server.instance, condition: "#{==:#{window_id},\(tabID)}",
            commands: [["rename-window", "-t", tabID, "--", label.replacingOccurrences(of: "#", with: "##")],
                       ["display-message", "-p", "heeler-named"]], paths: server.paths))
        guard String(decoding: result.stdout, as: UTF8.self).split(whereSeparator: \.isNewline).last == "heeler-named"
        else { throw TransportError.tmuxPaneGone }
    }

    package func renameWorkspace(_ workspaceID: String, label: String) async throws {
        _ = try await perform(TmuxLaunch.renameSession(id: workspaceID, label: label, paths: try runningPaths()))
    }

    /// Paths, kernel and shell for a launch. The shell defaults when the probe
    /// saw none. When no server answers and this connection has not yet read
    /// usable paths and kernel, or stopped on an install check, one status probe
    /// refreshes them first without starting a server.
    private func launchServer() async throws -> TmuxLaunch.Server {
        let needsProbe: Bool =
            if server != nil {
                false
            } else if case .failed = status {
                true
            } else {
                false
            }
        let running = server != nil
        let (facts, serverAnswered) = try await session.withTransport { transport in
            var current = await transport.hostFacts()
            var answered = running
            if needsProbe || current.paths == nil || current.kernel == nil {
                do {
                    _ = try await transport.status()
                    answered = true
                } catch TransportError.tmuxServerNotRunning {
                    answered = false
                }
                current = await transport.hostFacts()
            }
            return (current, answered)
        }
        if let next = facts.kernel, next != kernel {
            kernel = next
            memory.noteKernel(next, for: host.id)
        }
        guard let paths = facts.paths else {
            throw TransportError.tmuxServerNotRunning(socketName: host.tmuxSocketName)
        }
        let shell = facts.shell.flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/sh"
        return TmuxLaunch.Server(
            paths: paths, shell: shell, kernel: facts.kernel, running: serverAnswered,
            openCodeVersion: openCodeVersion)
    }

    /// Keeps `<Helper dir>/tmux/<socket>/paths.json` current when `tmux` moves,
    /// where the Host already holds the Helper or placed Claude Code hooks.
    private func refreshStoredPaths(_ paths: TmuxPaths) async {
        let socket = TmuxSocketName.normalized(host.tmuxSocketName)
        let stored = String(decoding: TmuxClaudeCodeHooks.storedPaths(paths), as: UTF8.self)
        let script = HostHelperScript(
            .refreshTmuxPaths(socket: socket, storedPaths: stored), nonce: HostProcessReader.makeNonce())
        _ = try? await session.withTransport { transport in
            try await transport.hostHelperHost.runHostHelperScript(script)
        }
    }

    // MARK: Claude Code hooks (ADR 0046)

    /// Places Heeler's Claude Code hook script, the settings a launch passes and
    /// the stored tmux paths the script runs, and answers where they went.
    package func placeClaudeCodeHooks() async throws -> HostHelperProbe.Locations {
        let paths = try await launchServer().paths
        let locations = try await claudeCodeHookLocations()
        let files = TmuxClaudeCodeHooks.files(
            script: try TmuxClaudeCodeHooks.bundledScript(), paths: paths, dataHome: locations.dataHome)
        try await placeHookFiles(files)
        return locations
    }

    private func placeHookFiles(_ files: [TmuxClaudeCodeHooks.File]) async throws {
        let nonce = HostProcessReader.makeNonce()
        let script = TmuxClaudeCodeHooks.placeScript(files, nonce: nonce)
        let result = try await session.withTransport { transport in
            try await transport.runTmuxScript(script, throughLoginShell: false)
        }
        guard TmuxClaudeCodeHooks.isPlaced(result, nonce: nonce) else {
            throw TransportError.malformedResponse(String(localized: "The Host refused Heeler's hook script."))
        }
    }

    package func configureDroidChatHook(_ action: DroidChatHook.Action, keepingTo pin: TerminalCorePin? = nil) async throws -> String {
        if let pin, !admits(pin) { throw TransportError.tmuxServerGone }
        if action != .removeRegistration {
            let paths = try await launchServer().paths
            let locations = try await claudeCodeHookLocations()
            if let pin, !admits(pin) { throw TransportError.tmuxServerGone }
            try await placeHookFiles([TmuxClaudeCodeHooks.droidPathsFile(dataHome: locations.dataHome, paths: paths)])
        }
        if let pin, !admits(pin) { throw TransportError.tmuxServerGone }
        return try await session.withTransport { try await $0.hostServices.prepareDroidChatHook(action) }
    }

    /// The Host's home and data home, as the Helper's own script finds them.
    package func claudeCodeHookLocations() async throws -> HostHelperProbe.Locations {
        if let hookLocations { return hookLocations }
        let nonce = HostProcessReader.makeNonce()
        let script = TmuxClaudeCodeHooks.locateScript(nonce: nonce)
        let result = try await session.withTransport { transport in
            try await transport.runTmuxScript(script, throughLoginShell: false)
        }
        guard result.exitStatus == 0,
            let locations = try? TmuxClaudeCodeHooks.locations(stdout: result.stdout, nonce: nonce)
        else {
            throw TransportError.malformedResponse(String(localized: "Heeler couldn't read where this Host keeps its files."))
        }
        hookLocations = locations
        return locations
    }

    /// The settings file a Claude Code launch passes with `--settings`: nil for
    /// any other program, under a root whose settings already run Heeler's
    /// script, or when the script couldn't be placed. The Agent starts either
    /// way. A root Heeler can't read with certainty gets them too, since one
    /// handler in two settings files runs once.
    private func hookSettings(for request: AgentLaunchRequest) async -> String? {
        if DroidChatHook.offersLaunchSettings(kind: request.kind, arguments: request.arguments, kernel: kernel) {
            return try? await configureDroidChatHook(.launch)
        }
        guard request.kind == SupportedAgentKind.claude.rawValue,
            let locations = try? await placeClaudeCodeHooks()
        else { return nil }
        let settings = ClaudeCodeHooks.launchSettingsPath(dataHome: locations.dataHome)
        guard let root = TmuxClaudeCodeHooks.root(environment: request.environment, home: locations.home) else {
            return settings
        }
        let session = session
        let path = ClaudeCodeHooks.settingsPath(root: root)
        let current = try? await session.withTransport { transport in
            try await HarnessConfigEditor(files: transport.hostServices).read(path)
        }
        guard let current,
            ClaudeCodeHooks.presence(in: current, script: ClaudeCodeHooks.scriptPath(dataHome: locations.dataHome)) == .on
        else { return settings }
        return nil
    }

    /// Rename and close need a server. A window with none is `TmuxLaunch`'s own
    /// refusal, which stays `.tmuxServerNotRunning` on Linux too.
    private func runningPaths() throws -> TmuxPaths {
        guard let paths = server?.paths else {
            throw TransportError.tmuxServerNotRunning(socketName: host.tmuxSocketName)
        }
        return paths
    }

    /// `TmuxLaunch` refuses before any script. The rest are transport failures.
    private func command(_ make: () throws -> TmuxLaunch.Command) throws -> TmuxLaunch.Command {
        do {
            return try make()
        } catch let refusal as TmuxLaunch.Refusal {
            throw transportError(refusal)
        } catch {
            throw error
        }
    }

    private func transportError(_ refusal: TmuxLaunch.Refusal) -> TransportError {
        switch refusal {
        case .startTmuxOnMac: .tmuxStartOnMac
        case .serverNotRunning: .tmuxServerNotRunning(socketName: host.tmuxSocketName)
        case .missingTarget:
            .malformedResponse(String(localized: "Tmux: A launch needs a directory."))
        }
    }

    private func perform(_ command: TmuxLaunch.Command) async throws -> GitExecResult {
        let result = try await session.withTransport { transport in
            try await transport.runTmuxScript(command.script, throughLoginShell: command.throughLoginShell)
        }
        guard result.exitStatus == 0 else {
            let detail = String(decoding: result.stderr, as: UTF8.self)
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .last { !$0.isEmpty }
            if let detail {
                throw TransportError.malformedResponse(String(localized: "Tmux: \(detail)"))
            }
            throw TransportError.malformedResponse(String(localized: "Tmux: The command failed."))
        }
        return result
    }

    private func created(_ command: TmuxLaunch.Command) async throws -> TmuxLaunch.Created {
        let result = try await perform(command)
        guard let created = TmuxLaunch.created(from: result.stdout) else {
            throw TransportError.malformedResponse(String(localized: "Tmux: The command printed no pane."))
        }
        return created
    }

    package func agentInfo(paneID: String) async throws -> Agent { throw unavailable }
    package func processInfo(paneID: String) async throws -> PaneProcessInfo { throw unavailable }
    package func promptAgent(_ params: AgentPromptParams) async throws -> Agent { throw unavailable }

    package func titleRenameSessionToken(paneID: String) -> String? {
        titleRenameTokens[paneID]
    }

    package func titleRenameAgentInfo(paneID: String) async throws -> Agent {
        guard !isAwaitingSnapshot, let activeServer = server else {
            throw TransportError.tmuxServerGone
        }
        let foreground = try await readPaneForeground(paneID)
        guard server?.instance == activeServer.instance else {
            throw TransportError.tmuxServerGone
        }
        let sample: TmuxPaneForeground.Sample
        switch foreground {
        case .live(let live):
            sample = live
        case .serverNotRunning:
            throw TransportError.tmuxServerGone
        case .paneGone, .dead:
            throw TransportError.tmuxPaneGone
        }
        guard sample.instance == activeServer.instance,
            let kind = TmuxAgentRule.agentKind(in: sample.pane),
            let foregroundPID = sample.foregroundPID
        else {
            throw AgentTitleRenameError(
                message: String(localized: "The Agent is no longer running in this Pane."),
                confirmedFailure: true)
        }
        let programStatus = TmuxProgramStatus(option: sample.pane.status)
        var turnState = memory.tmuxTurnStates(for: host.id)[paneID] ?? TmuxTurnState()
        turnState.noteSample(programStatus, kind: kind, isShown: shownAgents.contains(paneID))
        let liveStatus = turnState.agentStatus
        let listed = agentsByPane[paneID]?.agent
        let workspaceID = listed?.workspaceID ?? sample.pane.sessionID
        let tabID = listed?.tabID ?? sample.pane.windowID
        let terminalTitle = sample.pane.title.isEmpty ? nil : sample.pane.title
        let stripped = terminalTitle.map(TerminalTitleGlyphs.strip).flatMap { $0.isEmpty ? nil : $0 }
        titleRenameTokens[paneID] =
            "tmux:\(sample.instance.id):\(foregroundPID):\(kind):\(sample.pane.agentSession):\(sample.pane.chatPick)"
        return Agent(
            terminalID: sample.pane.paneID,
            kind: kind,
            title: stripped ?? "",
            status: liveStatus,
            workspaceID: workspaceID,
            tabID: tabID,
            paneID: sample.pane.paneID,
            cwd: sample.pane.path,
            revision: 0,
            name: sample.pane.namedProgram == kind ? sample.pane.managementName : nil,
            terminalTitle: terminalTitle,
            terminalTitleStripped: stripped,
            foregroundCwd: sample.pane.path.isEmpty ? nil : sample.pane.path)
    }

    package func titleRenamePrompt(_ text: String, paneID: String) async throws {
        let corePin = TerminalCorePin(joined: inventoryCore)
        let sender = TmuxComposerSend(
            paneID: paneID,
            projection: { [weak self] in self },
            corePin: corePin,
            clock: sendClock)
        let outcome = await sender.send(text, route: .chat, attach: nil)
        if let error = AgentTitleRenameError.fromCheckedSend(outcome) {
            throw error
        }
    }

    package func readAgentScreen(_ paneID: String) async throws -> ANSIScreen {
        try await chatTyping(at: paneID).readScreen()
    }

    package func readTerminalScreen(_ paneID: String) async throws -> ANSIScreen {
        try await capturePaneScreen(paneID)
    }

    package func sendAgentKeys(_ keys: [String], to paneID: String) async throws {
        try await chatTyping(at: paneID).press(keys)
    }

    package func pasteIntoAgent(_ text: String, paneID: String) async throws {
        try await chatTyping(at: paneID).paste(text)
    }

    package func chatTyping(at paneID: String) -> TmuxChatTyping {
        if let existing = chatTypings[paneID] { return existing }
        let created = TmuxChatTyping(paneID: paneID, projection: self, clock: sendClock)
        chatTypings[paneID] = created
        return created
    }

    package func checkedChatTyping(at paneID: String) -> (any CheckedChatTyping)? {
        chatTyping(at: paneID)
    }

    /// Reads `capture-pane -e -p` on the Host's socket, verifying that the
    /// answering server is still the instance Chat keeps to (ADRs 0044 and 0045).
    package func capturePaneScreen(_ paneID: String, keepingTo pin: TerminalCorePin? = nil) async throws -> ANSIScreen {
        if let pin, !admits(pin) {
            throw TransportError.tmuxServerGone
        }
        let expectedCore = pin?.joined ?? inventoryCore
        let capturedFromControl = try await SSHOperationContext.withInteractive {
            try await self.session.withTransport { transport in
                try await transport.capturePaneScreen(paneID, keepingTo: expectedCore)
            }
        }
        let captured: (instance: TmuxServerInstance, text: String)
        if let capturedFromControl {
            captured = (capturedFromControl.instance, capturedFromControl.text)
        } else {
            let paths = try runningPaths()
            let command = TmuxLaunch.capturePaneScreen(pane: paneID, paths: paths)
            let result = try await session.withTransport { transport in
                try await transport.runTmuxScript(command.script, throughLoginShell: command.throughLoginShell)
            }
            guard result.exitStatus == 0 else {
                let stderr = String(decoding: result.stderr, as: UTF8.self)
                if stderr.contains("can't find pane") {
                    throw TransportError.tmuxPaneGone
                }
                if stderr.contains("no server running") || stderr.contains("error connecting") {
                    throw TransportError.tmuxServerGone
                }
                let detail = stderr
                    .split(whereSeparator: \.isNewline)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .last { !$0.isEmpty }
                if let detail {
                    throw TransportError.malformedResponse(String(localized: "Tmux: \(detail)"))
                }
                throw TransportError.malformedResponse(String(localized: "Tmux: The command failed."))
            }
            guard let parsed = TmuxLaunch.capturedPaneScreen(from: result.stdout) else {
                throw TransportError.malformedResponse(String(localized: "Tmux: The Pane's screen could not be read."))
            }
            captured = parsed
        }
        if let pin, !pin.admits(captured.instance.id) {
            throw TransportError.tmuxServerGone
        }
        if let current = inventoryCore, current != captured.instance.id {
            throw TransportError.tmuxServerGone
        }
        let text = captured.text
        return await Task.detached(priority: .userInitiated) {
            ANSIScreenDecoder.decode(text)
        }.value
    }

    package func capturePaneScreens(_ paneIDs: [String]) async throws -> [String: ANSIScreen] {
        guard !paneIDs.isEmpty else { return [:] }
        if paneIDs.count == 1, let single = paneIDs.first {
            return [single: try await capturePaneScreen(single)]
        }
        let paths = try runningPaths()
        let boundary = "__HEELER_PANE_\(UUID().uuidString)__"
        let missing = "__HEELER_MISSING_\(UUID().uuidString)__"
        let quotedPanes = paneIDs.map(HerdrCoreLocator.quoted).joined(separator: " ")
        let script = """
            t=\(HerdrCoreLocator.quoted(paths.executable))
            s=\(HerdrCoreLocator.quoted(paths.socket))
            "$t" -N -S "$s" display-message -p '#{pid}:#{start_time}' || exit "$?"
            for p in \(quotedPanes); do
              printf '\\n%s:%s\\n' \(HerdrCoreLocator.quoted(boundary)) "$p"
              "$t" -N -S "$s" capture-pane -e -p -t "$p" 2>/dev/null || printf '%s\\n' \(HerdrCoreLocator.quoted(missing))
            done

            """
        let result = try await session.withTransport { transport in
            try await transport.runTmuxScript(Data(script.utf8), throughLoginShell: false)
        }
        guard result.exitStatus == 0 else {
            throw TransportError.tmuxServerGone
        }
        let expectedCore = inventoryCore
        let stdout = result.stdout
        let parsed = await Task.detached(priority: .userInitiated) { () -> (TmuxServerInstance?, [String: ANSIScreen]) in
            let raw = String(decoding: stdout, as: UTF8.self)
                .replacingOccurrences(of: "\r\n", with: "\n")
            let headerEnd = raw.firstIndex(of: "\n") ?? raw.endIndex
            let header = raw[..<headerEnd].trimmingCharacters(in: .whitespaces)
            let headerParts = header.split(separator: ":", maxSplits: 1)
            let instance: TmuxServerInstance?
            if headerParts.count == 2,
                let pid = Int(headerParts[0]), pid > 0,
                let startTime = Int(headerParts[1]), startTime > 0
            {
                instance = TmuxServerInstance(pid: pid, startTime: startTime)
            } else {
                instance = nil
            }
            guard let instance else { return (nil, [:]) }
            if let expectedCore, expectedCore != instance.id {
                return (instance, [:])
            }
            let marker = "\n\(boundary):"
            var screens: [String: ANSIScreen] = [:]
            var cursor = headerEnd
            while let markerRange = raw.range(of: marker, range: cursor..<raw.endIndex) {
                let paneStart = markerRange.upperBound
                guard let lineEnd = raw[paneStart...].firstIndex(of: "\n") else { break }
                let paneID = String(raw[paneStart..<lineEnd])
                let contentStart = raw.index(after: lineEnd)
                let nextRange = raw.range(of: marker, range: contentStart..<raw.endIndex)
                let contentEnd = nextRange?.lowerBound ?? raw.endIndex
                let body = String(raw[contentStart..<contentEnd])
                if body.trimmingCharacters(in: .whitespacesAndNewlines) != missing {
                    screens[paneID] = ANSIScreenDecoder.decode(body)
                }
                cursor = nextRange?.lowerBound ?? raw.endIndex
            }
            return (instance, screens)
        }.value
        guard let instance = parsed.0 else {
            throw TransportError.malformedResponse(String(localized: "Tmux: The Pane's screen could not be read."))
        }
        if let current = inventoryCore, current != instance.id {
            throw TransportError.tmuxServerGone
        }
        return parsed.1
    }

    /// Opens Chat's own size-less Attach to `paneID` (ADR 0045). Never asks for a
    /// client size; the caller closes it as soon as the action finishes.
    package func openChatAttach(at paneID: String, keepingTo pin: TerminalCorePin? = nil) async throws -> TmuxChatAttach {
        if let pin, !admits(pin) {
            throw TransportError.tmuxServerGone
        }
        return try await SSHOperationContext.withInteractive {
            try await self.session.withAttachTransport { transport, _, server in
                if let pin, !(await pin.admits(server.instance.id)) {
                    throw TransportError.tmuxServerGone
                }
                if let handle = try await transport.openChatSend(for: paneID, keepingTo: server.instance.id) {
                    return TmuxChatAttach.open(
                        tmuxSend: handle.tmuxSend, wasWarm: handle.wasWarm, onClose: handle.release)
                }
                var request = TerminalAttachRequest(
                    target: .agentPane(paneID),
                    viewer: .observe,
                    isViewed: false,
                    surfaceHasHistory: true,
                    cols: 0,
                    rows: 0)
                request.coreID = server.instance.id
                let attached = try await transport.attachPane(paneID, request: request)
                return try await TmuxChatAttach.open(session: attached)
            }
        }
    }

    func settleChatControlClient(sleep: @escaping TmuxAttachSend.Sleep) async -> TmuxSendWriteOutcome {
        do {
            return try await session.withTransport { transport in
                await transport.settleChatControlClient(sleep: sleep)
            }
        } catch {
            return .left
        }
    }

    package func checkedChatStop(
        for paneID: String,
        program: ChatProgram,
        keepingTo corePin: TerminalCorePin,
        agentKeys: ChatAgentKeysStore? = nil,
        followThrough: (@MainActor () -> ChatStopFollowThrough?)? = nil,
        confirmTarget: ChatStopVerification? = nil,
        live: @escaping @MainActor () -> (any ConsoleHostProjection)?
    ) -> AgentComposerInterrupt? {
        let plan = ChatStopPlan.standard(for: program)
        let stop = TmuxComposerStop(
            paneID: paneID, program: program, plan: plan,
            projection: { live() as? TmuxConsoleProjection },
            corePin: corePin, clock: sendClock, seat: .chat, confirmTarget: confirmTarget)
        return AgentComposerInterrupt(
            wait: plan.wait, accessibilityHint: plan.accessibilityHint
        ) {
            let after = followThrough?()
            let outcome: AgentInterruptOutcome =
                if let agentKeys {
                    await agentKeys.inOrder { await stop.perform() }
                } else {
                    await stop.perform()
                }
            guard outcome == .sent, let after else { return outcome }
            let left =
                if let agentKeys {
                    await agentKeys.afterQueued(after)
                } else {
                    await after()
                }
            return left.map(AgentInterruptOutcome.sentLeavingWork) ?? .sent
        }
    }

    /// Checked Composer Send (ADRs 0035 and 0045). `live` follows a projection
    /// replaced after the Composer was opened.
    /// Terminal Stop for a known Agent: Chat's keys for that program, including
    /// Grok Build's Ctrl+C. An unlisted program keeps Send.
    package func terminalStop(
        for paneID: String,
        keepingTo corePin: TerminalCorePin,
        attach: AgentAttachStore?,
        live: @escaping @MainActor () -> (any ConsoleHostProjection)?
    ) -> AgentComposerInterrupt? {
        guard let kind = agentsByPane[paneID]?.agent.kind, let program = ChatProgram(rawValue: kind) else {
            return nil
        }
        let plan = ChatStopPlan.standard(for: program)
        let stop = TmuxComposerStop(
            paneID: paneID, program: program, plan: plan,
            projection: { live() as? TmuxConsoleProjection },
            corePin: corePin, clock: sendClock, attach: attach)
        return AgentComposerInterrupt(
            wait: plan.wait, accessibilityHint: plan.accessibilityHint
        ) {
            await stop.perform()
        }
    }

    package func checkedComposerSend(
        for paneID: String,
        keepingTo corePin: TerminalCorePin,
        live: @escaping @MainActor () -> (any ConsoleHostProjection)?
    ) -> (any CheckedComposerSend)? {
        TmuxComposerSend(
            paneID: paneID,
            projection: { live() as? TmuxConsoleProjection },
            corePin: corePin,
            clock: sendClock)
    }

    /// Each Attach is a control client in a session of Heeler's own (ADR 0045),
    /// on whichever server answers once the connection is up. Another instance
    /// than the one the Terminal first joined has only the same pane ids: that
    /// Terminal is as good as ended, as is one whose Pane is gone.
    package func terminalRunner() -> TerminalSessionRunner {
        let session = session
        return { request, handler in
            do {
                try await session.withAttachTransport { transport, generation, server in
                    guard await handler.admitsCore(server.instance.id) else { throw TerminalProgramEnd.finished }
                    await handler.transportDidBecomeReady(generation)
                    var request = request
                    request.coreID = server.instance.id
                    let terminal = try await transport.attachPane(request.target.identifier, request: request)
                    try await handler.runEndingSession(terminal)
                }
            } catch TransportError.tmuxPaneGone, TransportError.tmuxServerGone {
                throw TerminalProgramEnd.finished
            }
        }
    }

    package func imageStager(beside _: String, keepingTo _: TerminalCorePin) -> ImageStager {
        let session = session
        return { image, reporter in
            try await session.withTransport { transport in
                try await transport.hostServices.stageImage(image) { progress in
                    await reporter.report(progress)
                }
            }
        }
    }

    package func fileStager(beside _: String, keepingTo _: TerminalCorePin) -> FileStager {
        let session = session
        return { file, reporter in
            try await session.withTransport { transport in
                try await transport.hostServices.stageFile(file) { progress in
                    await reporter.report(progress)
                }
            }
        }
    }

    package func modelContextWindowResolver() -> ModelContextWindowResolver {
        let session = session
        return { selector in
            guard let command = AgentModelProbe.command(selector: selector) else { return nil }
            let script = Data("LC_ALL=C \(command)\n".utf8)
            let result = try await session.withTransport { transport in
                try await transport.runTmuxScript(script, throughLoginShell: false)
            }
            guard result.exitStatus == 0 else { return nil }
            return AgentModelProbe.contextWindow(in: result.stdout, selector: selector)
        }
    }

    // MARK: Process-bound Chat (ADRs 0034, 0044 and 0046)

    package var chatCacheScope: String? {
        memory.coreID(for: host.id).map {
            ChatCacheKey.tmuxScope(socketName: host.tmuxSocketName, instanceID: $0)
        }
    }

    package func sessionEventRevision(of paneID: String) -> UInt64 {
        inventoryReplacements &+ leakAnswers &+ (sessionEventCounts[paneID] ?? 0)
    }

    package func chatCannotTell(_ program: ChatProgram) -> ChatUnavailableReason {
        HerdrCoreHostSystem(kernel: kernel).cannotTellSession(program)
    }

    package func checkChatSession(paneID: String, program: ChatProgram) async throws -> ChatSessionEvidence {
        guard !isAwaitingSnapshot, inventory != nil else { throw TransportError.cancelled }
        guard let pane = inventoryPane(paneID), !pane.isDead, let activeServer = server else {
            return .unavailable(chatCannotTell(program))
        }
        return try await chatBinder(paneID: paneID, program: program, server: activeServer)
            .check(HerdrCoreTerminalRecord(tmuxPane: pane, launchSession: launchSessions[paneID]), coreCarries: leakedEnvironmentNames)
    }

    package func droidDialogTarget(paneID: String) async throws -> DroidDialogTarget? {
        try await chatInputTarget(paneID: paneID, program: .droid)
    }

    package func chatInputTarget(paneID: String, program: ChatProgram) async throws -> DroidDialogTarget? {
        guard program.pinsComposerToSession, !isAwaitingSnapshot, let pane = inventoryPane(paneID), !pane.isDead, let active = server,
              let scope = chatCacheScope else { return nil }
        let target = try await chatBinder(paneID: paneID, program: program, server: active)
            .droidDialogTarget(.init(tmuxPane: pane), scope: scope + "/" + paneID)
        return chatCacheScope == scope ? target : nil
    }

    package func claudePermissionLaunch(paneID: String) async throws -> ClaudePermissionMode.Launch? {
        guard !isAwaitingSnapshot, let pane = inventoryPane(paneID), !pane.isDead,
            let activeServer = server
        else { return nil }
        let core = activeServer.instance.id
        let record = HerdrCoreTerminalRecord(tmuxPane: pane)
        let binder = chatBinder(paneID: paneID, program: .claude, server: activeServer)
        let ask = HerdrCoreSessionBinder.ProcessAsk(
            namesOf: [ChatTranscriptOffVariable.childSession.rawValue],
            arguments: ClaudePermissionMode.argumentWords, preservesArgumentOrder: true)
        guard let tree = try await binder.readTerminalProcesses(of: record, ask: ask),
            let pid = binder.agentProcess(in: tree), let facts = tree.facts[pid], inventoryCore == core
        else { return nil }
        return ClaudePermissionMode.Launch(pid: pid, facts: facts)
    }

    package func agyProcessIDs(paneID: String) async throws -> [Int] {
        guard !isAwaitingSnapshot, let pane = inventoryPane(paneID), !pane.isDead, let activeServer = server
        else { return [] }
        let binder = chatBinder(paneID: paneID, program: .agy, server: activeServer)
        guard let tree = try await binder.readTerminalProcesses(of: HerdrCoreTerminalRecord(tmuxPane: pane), ask: .init()),
            binder.agentProcess(in: tree) != nil,
            inventoryCore == activeServer.instance.id
        else { return [] }
        return tree.facts.keys.compactMap { Int($0) }
    }

    package func chatCandidates(paneID: String, program: ChatProgram) async throws -> ChatCandidatesAnswer {
        guard !isAwaitingSnapshot, inventory != nil else { throw TransportError.cancelled }
        guard let pane = inventoryPane(paneID), !pane.isDead, let activeServer = server else {
            return .noProcess
        }
        let answer = try await chatBinder(paneID: paneID, program: program, server: activeServer)
            .candidates(of: HerdrCoreTerminalRecord(tmuxPane: pane, launchSession: launchSessions[paneID]))
        guard case .listed(var list) = answer else { return answer }
        list.core = activeServer.instance.id
        return .listed(list)
    }

    package func writeChatPick(
        _ candidate: ChatSessionCandidate, of list: ChatSessionCandidates, paneID: String
    ) async throws {
        guard
            let value = HerdrCoreSessionHint.pickLabelValue(
                session: candidate.sessionID, file: candidate.file, pid: list.pid, start: list.start)
        else { throw TransportError.cancelled }
        guard let activeServer = server, list.core == nil || activeServer.instance.id == list.core else {
            throw TransportError.tmuxServerGone
        }
        droppedPicks[paneID]?.remove(value)
        try await writePaneOptions([("@heeler-chat", value)], at: paneID, on: activeServer)
        setLocalPaneOption("@heeler-chat", value: value, at: paneID, on: activeServer.instance)
    }

    package func settleChatPick(paneID: String, program: ChatProgram) {
        guard let pane = inventoryPane(paneID), !pane.chatPick.isEmpty else { return }
        Task { [weak self] in
            _ = try? await self?.checkChatSession(paneID: paneID, program: program)
        }
    }

    package func dropChatPick(paneID: String, scope: String?, program: ChatProgram) {
        guard chatCacheScope == scope else { return }
        let currentPick = inventoryPane(paneID).flatMap { $0.chatPick.isEmpty ? nil : $0.chatPick }
            ?? pickLabelsBetweenSnapshots[paneID]
        guard let value = currentPick, let activeServer = server else { return }
        droppedPicks[paneID, default: []].insert(value)
        pickRemoval = Task { [weak self] in
            guard let self else { return }
            guard (try? await self.clearStaleLabels(
                [HerdrCoreSessionHint.pickLabel: value], at: paneID, on: activeServer)) != nil
            else { return }
            if self.droppedPicks[paneID]?.contains(value) == true,
                self.paneLabels(at: paneID, on: activeServer.instance)?[HerdrCoreSessionHint.pickLabel] == value
            {
                self.setLocalPaneOption("@heeler-chat", value: "", at: paneID, on: activeServer.instance)
            }
        }
    }

    private func chatBinder(
        paneID: String, program: ChatProgram, server activeServer: TmuxServerStatus
    ) -> HerdrCoreSessionBinder {
        let session = session
        return HerdrCoreSessionBinder(
            program: program,
            processes: { request in
                try await session.withTransport { try await $0.hostServices.readProcesses(request) }
            },
            foregroundDroid: { pid, start, home, cwd in
                try await session.withTransport { try await $0.hostServices.foregroundDroid(pid: pid, start: start, home: home, cwd: cwd) }
            },
            files: chatHostFiles(),
            clearLabels: { stale in
                try await self.clearStaleLabels(stale, at: paneID, on: activeServer)
            },
            currentLabels: {
                await self.paneLabels(at: paneID, on: activeServer.instance)
            },
            isDroppedPick: { value in
                await self.droppedPicks[paneID]?.contains(value) == true
            },
            hostSystem: HerdrCoreHostSystem(kernel: kernel),
            processScope: .tmux(
                paneID: paneID,
                socketPath: activeServer.paths.socket,
                serverPID: activeServer.instance.pid))
    }

    private func paneLabels(at paneID: String, on instance: TmuxServerInstance) -> [String: String]? {
        guard inventoryCore == instance.id, let pane = inventoryPane(paneID) else { return nil }
        return HerdrCoreTerminalRecord(tmuxPane: pane).labels
    }

    private func forgetDroppedPicks(at paneID: String, except held: String?) {
        guard let dropped = droppedPicks[paneID] else { return }
        let kept = dropped.filter { $0 == held }
        droppedPicks[paneID] = kept.isEmpty ? nil : kept
    }

    private func setLocalPaneOption(
        _ option: String, value: String, at paneID: String, on instance: TmuxServerInstance
    ) {
        guard !hasEnded, inventoryCore == instance.id, var current = inventory else { return }
        var changed = false
        for index in current.panes.indices where current.panes[index].paneID == paneID {
            switch option {
            case "@heeler-chat":
                if current.panes[index].chatPick != value {
                    current.panes[index].chatPick = value
                    changed = true
                }
            case "@heeler-session":
                if current.panes[index].agentSession != value {
                    current.panes[index].agentSession = value
                    changed = true
                }
            default:
                break
            }
        }
        guard changed else { return }
        inventory = current
        sessionEventCounts[paneID, default: 0] &+= 1
        onChange()
    }

    private func clearStaleLabels(
        _ stale: [String: String], at paneID: String, on activeServer: TmuxServerStatus
    ) async throws {
        guard let current = paneLabels(at: paneID, on: activeServer.instance) else { return }
        var options: [(name: String, value: String)] = []
        for (label, expected) in stale where current[label] == expected {
            switch label {
            case HerdrCoreSessionHint.sessionLabel:
                options.append(("@heeler-session", ""))
            case HerdrCoreSessionHint.pickLabel:
                options.append(("@heeler-chat", ""))
            default:
                break
            }
        }
        guard !options.isEmpty else { return }
        options.sort { $0.name < $1.name }
        try await writePaneOptions(options, at: paneID, on: activeServer)
    }

    private func writePaneOptions(
        _ options: [(name: String, value: String)], at paneID: String, on activeServer: TmuxServerStatus
    ) async throws {
        let command = TmuxLaunch.setPaneOptions(
            pane: paneID, instance: activeServer.instance, options: options, paths: activeServer.paths)
        let result = try await session.withTransport { transport in
            try await transport.runTmuxScript(command.script, throughLoginShell: command.throughLoginShell)
        }
        guard result.exitStatus == 0 else {
            let detail = String(decoding: result.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if detail.contains("can't find pane") { throw TransportError.tmuxPaneGone }
            if detail.contains("no server running") { throw TransportError.tmuxServerGone }
            throw TransportError.malformedResponse(
                detail.isEmpty ? String(localized: "Tmux: The command failed.") : detail)
        }
        guard TmuxLaunch.serverInstanceMatches(activeServer.instance, stdout: result.stdout) else {
            throw TransportError.tmuxServerGone
        }
    }

    // MARK: The Host's files, on the same SSH connection

    package func sessionFileReader() -> SessionFileReader {
        let session = session
        return { range in
            try await session.withTransport { $0.hostServices }.readFileSlice(range)
        }
    }

    package func chatHostFiles() -> ChatHostFiles {
        let session = session
        let socketName = host.tmuxSocketName
        let tmuxPaths = server?.paths ?? host.tmuxPaths
        var files = ChatHostFiles(
            status: { path in
                try await session.withTransport { $0.hostServices }.fileStatus(atPath: path)
            },
            list: { request in
                try await session.withTransport { $0.hostServices }.listFiles(request)
            },
            read: { range in
                try await session.withTransport { $0.hostServices }.readHostFileRange(range)
            },
            home: {
                try await session.withTransport { $0.hostServices }.hostHomeDirectory()
            },
            queryDevin: { query in try await session.withTransport { $0.hostServices }.queryDevin(query) },
            queryOpenCode: { query in
                try await session.withTransport { $0.hostServices }.queryOpenCode(query)
            },
            accountDirectories: { kind in
                let helperHost = try await session.withTransport { $0.hostHelperHost }
                let data = try await HostHelperFiles(
                    host: helperHost, tmuxSocket: socketName, tmuxPaths: tmuxPaths
                ).readUsageAccountFile()
                return try UsageAccountFile.decode(data).directories(for: kind)
            })
        files.scanConversations = { request in
            try await session.withTransport { $0.hostServices }.scanConversations(request)
        }
        files.skimTranscript = { request in
            try await session.withTransport { $0.hostServices }.skimTranscript(request)
        }
        files.scanSwarm = { request in
            try await session.withTransport { $0.hostServices }.scanSwarm(request)
        }
        files.readHeadAndTail = { path, headBytes, tailBytes, expectedSize in
            try await session.withTransport { $0.hostServices }.readHostFileHeadAndTailResult(
                path: path,
                headBytes: headBytes,
                tailBytes: tailBytes,
                expectedSize: expectedSize)
        }
        return files
    }

    package func remoteHomeDirectory() async throws -> String {
        try await session.withTransport { $0.hostServices }.hostHomeDirectory()
    }

    package func listRemoteDirectories(at path: String) async throws -> RemoteDirectoryListing {
        try await session.withTransport { $0.hostServices }.listDirectories(at: path)
    }

    package func makeRemoteDirectory(at path: String) async throws {
        try await session.withTransport { $0.hostServices }.makeDirectories(at: path)
    }

    package func withHostServices<Value: Sendable>(
        _ operation: @escaping @Sendable (any HostServices) async throws -> Value
    ) async throws -> Value {
        try await operation(try await session.withTransport { $0.hostServices })
    }

    package func openCodeEditContext(paneID: String) async throws -> (version: String?, home: String, xdgConfigHome: String?) {
        guard !isAwaitingSnapshot, let pane = inventoryPane(paneID), !pane.isDead,
            let activeServer = server
        else { throw HarnessConfigEditError.agentEnvironmentUnavailable }
        let record = HerdrCoreTerminalRecord(tmuxPane: pane, launchSession: launchSessions[paneID])
        let binder = chatBinder(paneID: paneID, program: .opencode, server: activeServer)
        let ask = HerdrCoreSessionBinder.ProcessAsk(values: ["PATH", "HOME", "XDG_CONFIG_HOME"])
        guard let tree = try await binder.readTerminalProcesses(of: record, ask: ask),
            let pid = binder.agentProcess(in: tree), let facts = tree.facts[pid],
            server?.instance == activeServer.instance
        else { throw HarnessConfigEditError.agentEnvironmentUnavailable }
        let path: String?
        switch facts.variables["PATH"] {
        case .value(let value): path = value
        case .unset: path = nil
        case .unavailable, nil: throw HarnessConfigEditError.agentEnvironmentUnavailable
        }
        let home: String
        switch facts.variables["HOME"] {
        case .value(let value): home = value
        case .unset: home = try await session.withTransport { $0.hostServices }.hostHomeDirectory()
        case .unavailable, nil: throw HarnessConfigEditError.agentEnvironmentUnavailable
        }
        let xdgConfigHome: String?
        switch facts.variables["XDG_CONFIG_HOME"] {
        case .value(let value): xdgConfigHome = value
        case .unset: xdgConfigHome = nil
        case .unavailable, nil: throw HarnessConfigEditError.agentEnvironmentUnavailable
        }
        let program = OpenCodePluginEdit.program(running: pane.foregroundArguments ?? [pane.command])
        let nonce = HostProcessReader.makeNonce()
        let script = HerdrCoreShellLaunch.versionScript(
            program: program, path: path, directory: pane.path, nonce: nonce)
        let result = try await session.withTransport { transport in
            try await transport.runTmuxScript(script, throughLoginShell: false)
        }
        guard let found = try? HerdrCoreShellLaunch.parseDiscovery(stdout: result.stdout, nonce: nonce) else {
            throw TransportError.malformedResponse(
                String(localized: "The Host's shell did not finish reading OpenCode's version."))
        }
        return (version: found.version, home: home, xdgConfigHome: xdgConfigHome)
    }

    /// One variable of the Grok Build process running in a Pane started at
    /// `paneProcessID`, or `.unavailable` when the process tree cannot name one.
    package func grokBuildProcessVariable(_ name: String, paneProcessID: Int) async -> HostProcessReader.Variable {
        guard paneProcessID > 0 else { return .unavailable }
        let root = String(paneProcessID)
        let request = HostProcessReader.Request(pids: [root], valuesOf: [name], descendantsOf: root)
        guard let services = try? await session.withTransport({ $0.hostServices }),
            let facts = try? await services.readProcesses(request),
            let pid = Self.grokBuildProcess(in: facts, root: root)
        else { return .unavailable }
        return facts[pid]?.variables[name] ?? .unavailable
    }

    /// The nearest process to `root` named for Grok Build, or `root` itself when
    /// nothing runs below it and it is not a shell. Nil when two are equally near
    /// or the walk could not list the tree.
    package static func grokBuildProcess(in facts: [String: HostProcessReader.Facts], root: String) -> String? {
        guard case .value(let descendants) = facts[root]?.descendants else { return nil }
        var children: [String: [String]] = [:]
        for pid in descendants {
            if let parent = facts[pid]?.parent { children[parent, default: []].append(pid) }
        }
        func isGrok(_ fact: HostProcessReader.Facts?) -> Bool {
            guard let name = fact?.name?.lowercased() else { return false }
            return name == "grok" || name == "grok-build"
        }
        var level = [root]
        while !level.isEmpty {
            let named = level.filter { isGrok(facts[$0]) }
            if named.count > 1 { return nil }
            if let found = named.first { return found }
            level = level.flatMap { children[$0] ?? [] }
        }
        guard descendants.isEmpty, let rootName = facts[root]?.name,
            HerdrCoreAgentRule.program(arguments: [], name: rootName) != .shell
        else { return nil }
        return root
    }

    /// The plugin's files belong to Herdr TUI Hosts, and its surfaces say so.
    package func withNotificationTransport<Value: Sendable>(
        _ operation: @escaping @Sendable (any Transport) async throws -> Value
    ) async throws -> Value {
        throw HeelerPluginUnavailableError.tmux
    }
}

extension TmuxConsoleProjection: AmpChatProjection {
    package func ampPluginLocation(in pane: String) async throws -> AmpPluginLocation {
        guard kernel == HerdrCoreLocator.linuxKernel || kernel == HerdrCoreLocator.macOSKernel,
            !isAwaitingSnapshot, inventory != nil, let activeServer = server
        else { throw AmpChatProblem.unidentified }
        guard case .live(let before) = try await readPaneForeground(pane),
            before.instance == activeServer.instance,
            TmuxAgentRule.agentKind(in: before.pane) == ChatProgram.amp.rawValue
        else { throw AmpChatProblem.unidentified }
        var record = HerdrCoreTerminalRecord(tmuxPane: before.pane)
        if let foregroundPID = before.foregroundPID, foregroundPID > 0 {
            record.foreground = HerdrCoreForeground(
                pid: foregroundPID, name: before.pane.command,
                argv: before.pane.foregroundArguments ?? [], cwd: before.pane.path)
        }
        let binder = chatBinder(paneID: pane, program: .amp, server: activeServer)
        let ask = HerdrCoreSessionBinder.ProcessAsk(values: ["HOME", "XDG_CONFIG_HOME"])
        guard let tree = try await binder.readTerminalProcesses(of: record, ask: ask),
            let pidString = binder.ampProcess(in: tree, foreground: record.foreground),
            let pid = Int(pidString), pid > 0,
            let fact = tree.facts[pidString],
            let place = AmpPluginLocation(pid: pid, facts: fact, serverInstance: activeServer.instance.id)
        else { throw AmpChatProblem.unidentified }
        guard case .live(let after) = try await readPaneForeground(pane),
            after.instance == activeServer.instance,
            server?.instance == activeServer.instance,
            TmuxAgentRule.agentKind(in: after.pane) == ChatProgram.amp.rawValue,
            after.foregroundPID == before.foregroundPID,
            after.pane.processID == before.pane.processID
        else { throw AmpChatProblem.changed }
        return place
    }

    package func exchangeAmp(_ request: AmpChatRequest, record: AmpPluginRecord, at place: AmpPluginLocation, in pane: String) async throws -> AmpChatReply {
        try await withAmp(at: place, in: pane) { endpoint in
            try await endpoint.exchangeAmpChat(request, record: record)
        }
    }

    package func installAmp(at place: AmpPluginLocation, replacing previous: Data?, in pane: String) async throws {
        try await withAmp(at: place, in: pane) { endpoint in
            try await endpoint.installAmpChatPlugin(in: place.directory, replacing: previous)
        }
    }

    private func withAmp<Value: Sendable>(
        at place: AmpPluginLocation, in pane: String,
        operation: @escaping @Sendable (any AmpChatHost) async throws -> Value
    ) async throws -> Value {
        guard try await ampPluginLocation(in: pane) == place else { throw AmpChatProblem.changed }
        guard server?.instance.id == place.serverInstance else { throw AmpChatProblem.changed }
        let result = try await session.withTransport { transport in
            try await operation(transport.hostServices)
        }
        guard try await ampPluginLocation(in: pane) == place else { throw AmpChatProblem.changed }
        return result
    }
}
