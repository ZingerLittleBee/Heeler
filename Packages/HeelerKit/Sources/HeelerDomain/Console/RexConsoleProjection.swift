import Foundation
import HeelerExtensionCore
import HeelerCore
import HeelerChatCore
import HeelerTransport

enum RexFreshForegroundContext {
    struct Reading: Sendable {
        let address: RexPaneAddress
        let serverCoreID: String
        let process: RexInventoryWire.Process
    }

    @TaskLocal static var reading: Reading?

    static func withProcess<T>(
        address: RexPaneAddress,
        serverCoreID: String,
        process: RexInventoryWire.Process,
        isolation: isolated (any Actor)? = #isolation,
        _ operation: () async throws -> T
    ) async rethrows -> T {
        try await $reading.withValue(
            Reading(address: address, serverCoreID: serverCoreID, process: process),
            operation: operation,
            isolation: isolation)
    }
}

/// A Rex Host's share of the Console (ADRs 0049 and 0050): its connection, the
/// server that answers on its socket, and the terminals that server lists. A
/// session is a Workspace, a window a Tab and a terminal block a Pane, as
/// `RexOrganization` reads them, and a terminal running a known agent program
/// is an Agent with the status it reported to Rex (ADR 0054).
///
/// A Pane keeps to its server, as a tmux Pane does: another server leaves
/// every detail open on the last one's terminals, and its Pins go. A server
/// that restarted and restored its sessions is the same server under another
/// instance, and keeps them (ADR 0050). A terminal opens from the server's
/// redraw (ADR 0051) and takes input from its first paint (ADR 0052).
/// Project reads, worktrees, attachments and harness integrations use scoped
/// services on the existing SSH connection. Agent launches and input use the
/// Rex control link. Chat reads the block's screen and sends checked input
/// through RexChatTyping and RexComposerSend (ADR
/// 0055), the staged paths with the message.
///
/// Done is per device, as on a tmux Host: each terminal's turns and this
/// device's seen marks (`RexTurnState`) are kept by server on this device
/// only, and an Agent's detail on either surface is looking at it.
@MainActor
package final class RexConsoleProjection: ConsoleHostProjection {
    package private(set) var host: Host
    package let session: RexHostSession

    package private(set) var status: EventsSessionStatus?
    package private(set) var standingFailure: TransportError?
    package private(set) var latency: Duration?
    package private(set) var isCheckingConnection = false
    package private(set) var routeID: UUID?
    package private(set) var transportGeneration: UInt64 = 0
    /// The server on the Host's socket, while one answers.
    package private(set) var server: RexServerStatus?
    /// The core of the server whose terminals a detail keeps to: the last
    /// that answered, kept through a reconnect until another server answers.
    package private(set) var inventoryCore: String?
    /// The instance of it that answered last. Another instance of the same
    /// server runs every program anew.
    private var inventoryInstance: String?
    /// Until the server that answered has listed its terminals, nothing says
    /// what the Host runs.
    package private(set) var isAwaitingSnapshot = true
    package var isAwaitingCheckouts: Bool {
        checkoutTask != nil || (kernel == nil && kernelTask != nil) || !unansweredCheckouts.isEmpty
    }
    /// Listed terminals whose foreground this connection has yet to read. The
    /// first inventory lists every terminal before its details answer, so
    /// one of these may host the Agent a restored detail names.
    package private(set) var panesAwaitingForeground: Set<String> = []
    package private(set) var workspaces: [ConsoleWorkspace] = []
    package private(set) var terminalsByPane: [String: ConsoleTerminal] = [:]
    package private(set) var agentsByPane: [String: ConsoleAgent] = [:]
    /// The Agents as last listed, for a detail open on one while the Host
    /// recovers. Another server's are not these.
    package private(set) var lastKnownAgentsByPane: [String: ConsoleAgent] = [:]
    package private(set) var departedAgentsByPane: [String: ConsoleAgent] = [:]
    private var leavingAgentsByPane: [String: ConsoleAgent] = [:]
    package private(set) var statusExplanations: [String: HerdrCoreStatusExplanation] = [:]
    package private(set) var sidebarRevision: UInt64 = 0
    /// The last inventory folded into rows.
    package private(set) var inventory: RexInventory?
    /// The Host's kernel as `uname -s` names it, kept in the Host memory as a
    /// tmux Host's is. A Host whose memory holds none takes the one its socket
    /// lookup printed, else the one `server.version` names: one read on the
    /// control link, and no exec.
    package private(set) var kernel: String?

    package let syncError: String? = nil
    package let leakedEnvironmentNames: Set<String> = []
    package private(set) var removedWorktreesByAgent: [ConsoleAgent.ID: WorktreeRemovalReceipt] = [:]
    package let terminalLabelKeys: [String] = []

    /// What this device keeps of the Host by server, and its Pins.
    private let memory: HerdrCoreHostMemory
    private let gitGate: GitExecGate
    private var openCodeVersion: String?
    /// Counts the looks for Agents in the order they start, and names the
    /// one whose version is held, so a look answered late never takes back
    /// what a later one found. A launch reads the version right after a form
    /// opens on a remembered list, with no look of its own in between.
    private var agentLooks: UInt64 = 0
    private var openCodeVersionLook: UInt64 = 0
    /// Counts the times `openCodeVersion` was dropped: see the protocol.
    package private(set) var agentDetectionRevision: UInt64 = 0
    package private(set) var apiRevision: Int?
    package private(set) var acceptsAgentCommand = false
    private var cachedCommandSchema: (instanceID: String, acceptsAgentCommand: Bool)?
    private var commandSchemaTask: Task<Void, Never>?
    private let pins: PinnedAgentsStore
    private let onWorkspaceIDsReset: @MainActor () -> Void
    private let onSeenMarksChanged: @MainActor (String, [String: HerdrCoreTurnState.Mark]) -> Void
    private let onLatencyChange: (@MainActor @Sendable () -> Void)?
    private let onChange: @MainActor @Sendable () -> Void
    private var consumeTask: Task<Void, Never>?
    private var latencyTask: Task<Void, Never>?
    private var kernelTask: Task<Void, Never>?
    private var checkoutTask: Task<Void, Never>?
    private var leadEnvironment = RexLeadEnvironment()
    private var leadTask: Task<Void, Never>?
    private var leadRefresh = 0
    private var hasEnded = false
    private var inventoryRefreshes: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var checkouts = RexCheckouts()
    private var worktreesBeingRemoved: Set<WorktreeIdentity> = []
    private var titleRenameTokens: [String: String] = [:]
    /// The Panes this device shows now, whose finished turns are seen as
    /// they are noted.
    private var shownAgents: Set<String> = []
    /// What says a Chat check could answer differently now: every terminal
    /// with each new list after none and with a newly known kernel, one
    /// terminal with a change a check reads (`TerminalSessionSignature`) and
    /// with a pick made or dropped here.
    private var inventoryReplacements: UInt64 = 0
    private var sessionEventCounts: [String: UInt64] = [:]
    private struct AntigravityStatusWait {
        let pid: Int?
        let startedAt: Date
    }
    private struct ConfirmedAgyTranscriptKey: Hashable {
        let serverInstance: String
        let path: String
    }

    private var antigravityStatusWaits: [String: AntigravityStatusWait] = [:]
    private var pendingAntigravityLaunches: [String: Date] = [:]
    private var confirmedAgyTranscripts: Set<ConfirmedAgyTranscriptKey> = []
    private static let antigravityStatusWaitLimit: TimeInterval = 12
    /// Picks a send guard dropped, which a check already under way may still
    /// hold, by terminal.
    private var droppedPicks: [String: Set<String>] = [:]

    /// How long Chat's reads of a block wait on the control link.
    private let chatReadDeadline: RexDeliveryDeadline
    /// Time as Composer Send's submit window counts it.
    private let sendClock: BlockedCardClock
    /// Chat's typing by Pane, kept so the screen it last read is the one its
    /// keys are checked against. Another server's Panes are other Panes.
    private var chatTypings: [String: RexChatTyping] = [:]
    private struct TerminalReconcileSignature: Equatable {
        let core: String?
        let shells: Set<ShellTerminalIdentity>
        let agents: [String: String]
    }
    private var lastReconcileSignature: TerminalReconcileSignature?

    package init(
        host: Host, session: RexHostSession, memory: HerdrCoreHostMemory = HerdrCoreHostMemory(),
        pins: PinnedAgentsStore, onWorkspaceIDsReset: @escaping @MainActor () -> Void = {},
        gitGate: GitExecGate = GitExecGate(), chatReadDeadline: RexDeliveryDeadline = RexConsoleProjection.chatReadDeadline,
        sendClock: BlockedCardClock = .live,
        onSeenMarksChanged: @escaping @MainActor (String, [String: HerdrCoreTurnState.Mark]) -> Void = { _, _ in },
        onLatencyChange: (@MainActor @Sendable () -> Void)? = nil,
        onChange: @escaping @MainActor @Sendable () -> Void
    ) {
        self.host = host
        self.session = session
        self.memory = memory
        self.pins = pins
        self.onWorkspaceIDsReset = onWorkspaceIDsReset
        self.gitGate = gitGate
        self.chatReadDeadline = chatReadDeadline
        self.sendClock = sendClock
        self.onSeenMarksChanged = onSeenMarksChanged
        self.onLatencyChange = onLatencyChange
        self.onChange = onChange
        kernel = memory.kernel(for: host.id)
        session.seedLineage(memory.rexServerLineage(for: host.id))
    }

    /// A read the lab answered in milliseconds, with room for a redraw page
    /// queued ahead of it on the link.
    package nonisolated static let chatReadDeadline = RexDeliveryDeadline(silence: .seconds(5), limit: .seconds(10))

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

    /// One attempt on a stopped session, else a question to the server that
    /// was answering, as a Herdr TUI Host is re-proved on a foreground return.
    package func revalidate() async {
        if case .failed = status {
            beginNewActivation()
            await session.retry()
        } else {
            await session.revalidate()
        }
    }

    package func handleNetworkPathChange() async {
        switch status {
        case .connected:
            await session.revalidate(timeout: RexHostSession.networkChangeProbeTimeout)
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

    /// Leaves for good: the session closes its control link with a close
    /// frame, so the server forgets this client at once.
    package func end() {
        guard !hasEnded else { return }
        hasEnded = true
        for refresh in inventoryRefreshes.values { refresh.resume() }
        inventoryRefreshes.removeAll()
        consumeTask?.cancel()
        latencyTask?.cancel()
        kernelTask?.cancel()
        checkoutTask?.cancel()
        leadTask?.cancel()
        commandSchemaTask?.cancel()
        consumeTask = nil
        latencyTask = nil
        kernelTask = nil
        checkoutTask = nil
        leadTask = nil
        Task { [session] in await session.end() }
    }

    /// The catalog's Host changed. A socket noted where the record had none is
    /// what a connection looked up, here or on the Server page: it is taken as
    /// it is, and the connection stays, since the session keeps the socket it
    /// found and looks one up on each dial (ADR 0049). Anything else, another
    /// socket included, is another Host.
    package func adoptSocket(of catalogHost: Host) {
        guard host.rexSocket == nil, catalogHost.rexSocket != nil else { return }
        var noted = host
        noted.rexSocket = catalogHost.rexSocket
        guard noted == catalogHost else { return }
        host = catalogHost
    }

    private func beginNewActivation() {
        status = .connecting
        latency = nil
        isCheckingConnection = false
        routeID = nil
        server = nil
        invalidateInventory()
        onChange()
    }

    private func handle(_ update: RexHostSessionUpdate) {
        guard !hasEnded else { return }
        isCheckingConnection = session.isCheckingConnection
        switch update {
        case .inventoryRefreshFinished(let id):
            inventoryRefreshes.removeValue(forKey: id)?.resume()
            return
        case .connectionHealthChanged:
            latency = session.currentLatency
        case .status(let status):
            self.status = status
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
                commandSchemaTask?.cancel()
                commandSchemaTask = nil
                apiRevision = nil
                acceptsAgentCommand = false
                forgetAgentDetection()
                server = nil
                invalidateInventory()
            }
        case .server(let server):
            let previousInstance = inventoryInstance
            if inventoryCore != server.coreID {
                invalidateInventory()
                if inventoryCore != nil {
                    pins.removePins(hostID: host.id)
                    onWorkspaceIDsReset()
                    lastKnownAgentsByPane = [:]
                    shownAgents = []
                    sessionEventCounts = [:]
                    pendingAntigravityLaunches = [:]
                    confirmedAgyTranscripts = []
                    droppedPicks = [:]
                    chatTypings = [:]
                    titleRenameTokens = [:]
                    forgetLeads()
                }
            } else if inventoryInstance != server.instanceID {
                forgetLeads()
                pendingAntigravityLaunches = [:]
                confirmedAgyTranscripts = []
                droppedPicks = [:]
                titleRenameTokens = [:]
            }
            if let previous = memory.coreID(for: host.id), previous != server.coreID {
                onWorkspaceIDsReset()
                kernelTask?.cancel()
                kernelTask = nil
                kernel = nil
                memory.noteKernel(nil, for: host.id)
            }
            self.server = server
            apiRevision = session.currentAPIRevision
            commandSchemaTask?.cancel()
            commandSchemaTask = nil
            forgetAgentDetection()
            if let cached = cachedCommandSchema, cached.instanceID == server.instanceID {
                acceptsAgentCommand = cached.acceptsAgentCommand
            } else {
                acceptsAgentCommand = false
            }
            inventoryCore = server.coreID
            inventoryInstance = server.instanceID
            memory.noteCore(server.coreID, for: host.id)
            if server.instanceID != previousInstance {
                let marks = seenMarks
                if !marks.isEmpty {
                    onSeenMarksChanged(server.instanceID, marks)
                }
            }
            learnKernel()
        case .inventory(let inventory):
            guard status == .connected, let server else { return }
            memory.noteRexServerLineage(
                RexServerLineage(server, sessionIDs: inventory.sessions.map(\.id)), for: host.id)
            if let held = self.inventory, droppedPicks.isEmpty,
                cachedCommandSchema?.instanceID == server.instanceID || commandSchemaTask != nil,
                departedAgentsByPane.keys.allSatisfy({ terminalsByPane[$0] != nil || shownAgents.contains($0) }),
                inventory.withStrippedTitles == held.withStrippedTitles
            {
                self.inventory = inventory
                refreshMissingCheckouts()
                return
            }
            noteSessionEvidence(in: inventory, previous: self.inventory)
            self.inventory = inventory
            let marksBefore = seenMarks
            noteTurns(in: inventory)
            reportSeenMarks(ifChangedFrom: marksBefore)
            notePicks(in: inventory)
            let changed = rebuildRows()
            refreshLeadReads(in: inventory)
            if cachedCommandSchema?.instanceID != server.instanceID, commandSchemaTask == nil {
                checkCommandSchema(on: server, deferInitialRead: true)
            }
            if !changed { return }
        }
        onChange()
    }

    private func ensureCommandSchema(on expected: RexServerStatus) async {
        guard cachedCommandSchema?.instanceID != expected.instanceID else { return }
        if let task = commandSchemaTask {
            await task.value
            if cachedCommandSchema?.instanceID == expected.instanceID { return }
        }
        checkCommandSchema(on: expected, deferInitialRead: false)
        await commandSchemaTask?.value
    }

    private func checkCommandSchema(on expected: RexServerStatus, deferInitialRead: Bool = false) {
        commandSchemaTask?.cancel()
        acceptsAgentCommand = false
        forgetAgentDetection()
        commandSchemaTask = Task { [weak self, session] in
            if deferInitialRead {
                do {
                    try await Task.sleep(for: .milliseconds(500))
                } catch {
                    return
                }
                guard let self, !hasEnded, !Task.isCancelled, server == expected else { return }
            }
            let capabilities = try? await session.withConnection { connection in
                guard connection.server == expected else { throw TransportError.rexServerGone }
                let revision = connection.control.apiRevision
                guard connection.transport.projects != nil,
                    let reply = try? await connection.control.call("block_creator.list").result(JSONValue.self)
                else { return (revision, false) }
                return (revision, RexNewTerminal.acceptsAgentCommand(reply))
            }
            guard let self, !hasEnded, !Task.isCancelled, server == expected else { return }
            commandSchemaTask = nil
            apiRevision = capabilities?.0 ?? session.currentAPIRevision
            let accepted = capabilities?.1 == true
            acceptsAgentCommand = accepted
            if capabilities != nil {
                cachedCommandSchema = (instanceID: expected.instanceID, acceptsAgentCommand: accepted)
            }
            onChange()
        }
    }

    /// The kernel for a Host whose memory holds none, once a server answers:
    /// the one the socket lookup printed, else `server.version`'s platform.
    /// A server that cannot say leaves it unknown until the next connection,
    /// and nothing waits for it.
    private func learnKernel() {
        guard kernel == nil, kernelTask == nil else { return }
        let session = session
        kernelTask = Task { [weak self] in
            let found = try? await session.withConnection { connection -> String? in
                if let found = connection.transport.foundKernel { return found }
                let answer = try await connection.control.call("server.version")
                return RexServerPlatform.kernel(reading: try answer.result(JSONValue.self))
            }
            guard let self, !Task.isCancelled else { return }
            kernelTask = nil
            guard !hasEnded, kernel == nil else { return }
            guard let found else {
                onChange()
                return
            }
            kernel = found
            memory.noteKernel(found, for: host.id)
            inventoryReplacements &+= 1
            refreshMissingCheckouts()
            if let inventory {
                refreshLeadReads(in: inventory)
            }
            onChange()
        }
    }

    // MARK: Inventory

    /// A Pane belongs to its server: a detail open on another server's
    /// terminal has left the inventory.
    package var keepsDetailsToInventory: Bool { true }

    package var leftInventoryMessage: String { TerminalStatusPresentation.rexServerGoneMessage }

    package var leftInventoryError: TransportError { .rexServerGone }

    private func invalidateInventory() {
        isAwaitingSnapshot = true
        panesAwaitingForeground = []
        antigravityStatusWaits = [:]
        inventory = nil
        workspaces = []
        terminalsByPane = [:]
        agentsByPane = [:]
        departedAgentsByPane = [:]
        leavingAgentsByPane = [:]
        statusExplanations = [:]
        checkoutTask?.cancel()
        checkoutTask = nil
        checkouts.forgetFolders()
        titleRenameTokens = [:]
        lastReconcileSignature = nil
    }

    /// Each inventory is the server's whole list, so Pins on Panes it no
    /// longer lists go.
    @discardableResult
    private func rebuildRows() -> Bool {
        guard let inventory else { return false }
        let previousAgents = agentsByPane
        let previousTerminals = terminalsByPane
        let previousLastKnownAgents = lastKnownAgentsByPane
        let previousWorkspaces = workspaces
        let previousExplanations = statusExplanations
        let previousAwaitingForeground = panesAwaitingForeground
        let previousDeparted = departedAgentsByPane
        let previousLeaving = leavingAgentsByPane
        let previousAwaitingSnapshot = isAwaitingSnapshot
        let previousSidebarRevision = sidebarRevision
        let builder = ConsolePaneRowBuilder(
            host: host,
            inventory: RexOrganization.build(
                inventory, doneTerminals: doneTerminals, checkouts: checkouts))
        var agents = builder.agentRows(liveChange: { _ in nil })
        for (paneID, candidate) in agents where candidate.agent.tabID == RexOrganization.detachedTabID(ofSession: candidate.agent.workspaceID) {
            agents[paneID]?.tabLabelIsAutomatic = true
        }
        for (paneID, candidate) in agents {
            guard let previous = previousAgents[paneID],
                candidate.agent.terminalTitle != previous.agent.terminalTitle
            else { continue }
            var normalized = candidate
            normalized.agent = candidate.agent.withRawTerminalTitle(previous.agent.terminalTitle)
            if normalized == previous {
                agents[paneID] = previous
            }
        }
        var rows = builder.terminalRows(agents: agents, liveChange: { _ in nil })
        for session in inventory.sessions {
            for terminal in session.terminals {
                rows[RexPaneAddress(sessionID: session.id, blockID: terminal.blockID).paneID]?
                    .foregroundCommand = TerminalForegroundCommand.text(of: terminal.details)
            }
        }
        for (paneID, candidate) in rows {
            guard let previous = previousTerminals[paneID],
                candidate.pane.terminalTitle != previous.pane.terminalTitle
            else { continue }
            let pane = candidate.pane
            var normalized = candidate
            normalized.pane = PaneInfo(
                agentStatus: pane.agentStatus,
                focused: pane.focused,
                paneID: pane.paneID,
                revision: pane.revision,
                tabID: pane.tabID,
                terminalID: pane.terminalID,
                workspaceID: pane.workspaceID,
                agent: pane.agent,
                agentSession: pane.agentSession,
                cwd: pane.cwd,
                displayAgent: pane.displayAgent,
                foregroundCwd: pane.foregroundCwd,
                label: pane.label,
                restoreError: pane.restoreError,
                scroll: pane.scroll,
                stateLabels: pane.stateLabels,
                terminalTitle: previous.pane.terminalTitle,
                terminalTitleStripped: pane.terminalTitleStripped,
                title: pane.title,
                tokens: pane.tokens)
            if normalized == previous {
                rows[paneID] = previous
            }
        }
        terminalsByPane = rows
        agentsByPane = agents
        lastKnownAgentsByPane = agents
        var explanations: [String: HerdrCoreStatusExplanation] = [:]
        for session in inventory.sessions {
            for terminal in session.terminals {
                let paneID = RexPaneAddress(sessionID: session.id, blockID: terminal.blockID).paneID
                if let explanation = Self.statusExplanation(of: terminal.details, paneID: paneID) {
                    explanations[paneID] = explanation
                }
            }
        }
        statusExplanations = explanations
        panesAwaitingForeground = Set(
            inventory.sessions.flatMap { session in
                session.terminals.lazy.filter(\.details.awaitsForeground)
                    .map { RexPaneAddress(sessionID: session.id, blockID: $0.blockID).paneID }
            })
        noteDepartedAgents(previous: previousAgents)
        pins.retainPins(hostID: host.id, paneIDs: Set(terminalsByPane.keys))
        chatTypings = chatTypings.filter { terminalsByPane[$0.key] != nil }
        let directories = Dictionary(
            inventory.sessions.map { ($0.id, $0.launchDirectory) }, uniquingKeysWith: { first, _ in first })
        let markedLeads = RexLeadMarker.leads(in: inventory)
        let leadCandidates = RexLeadEnvironment.candidates(
            in: inventory, agentPaneIDs: Set(agents.keys), excludingSessions: Set(markedLeads.keys))
        leadEnvironment.retain(leadCandidates)
        let declaredLeads = leadEnvironment.leads(among: leadCandidates)
        workspaces = builder.workspaceRows(launchDirectory: { directories[$0] ?? nil }).map { workspace in
            guard let lead = markedLeads[workspace.id] ?? declaredLeads[workspace.id] else { return workspace }
            var declared = workspace
            declared.helperLead = .declared(lead)
            return declared
        }
        let signature = TerminalReconcileSignature(
            core: inventoryCore,
            shells: Set(terminalsByPane.values.lazy.filter { !$0.isAgent }.map {
                ShellTerminalIdentity(paneID: $0.paneID, tabID: $0.tabID, terminalID: $0.terminalID)
            }),
            agents: agents.mapValues(\.agent.terminalID))
        isAwaitingSnapshot = false
        if lastReconcileSignature != signature {
            lastReconcileSignature = signature
            sidebarRevision &+= 1
        }
        refreshMissingCheckouts()
        return agentsByPane != previousAgents
            || terminalsByPane != previousTerminals
            || lastKnownAgentsByPane != previousLastKnownAgents
            || workspaces != previousWorkspaces
            || statusExplanations != previousExplanations
            || panesAwaitingForeground != previousAwaitingForeground
            || departedAgentsByPane != previousDeparted
            || leavingAgentsByPane != previousLeaving
            || isAwaitingSnapshot != previousAwaitingSnapshot
            || sidebarRevision != previousSidebarRevision
    }

    private func noteDepartedAgents(previous: [String: ConsoleAgent]) {
        for (paneID, agent) in previous where agentsByPane[paneID] == nil {
            leavingAgentsByPane[paneID] = agent
        }
        for (paneID, agent) in leavingAgentsByPane {
            if agentsByPane[paneID] != nil {
                leavingAgentsByPane[paneID] = nil
            } else if !panesAwaitingForeground.contains(paneID) {
                leavingAgentsByPane[paneID] = nil
                var departed = agent
                departed.agent.status = .unknown
                departedAgentsByPane[paneID] = departed
            }
        }
        departedAgentsByPane = departedAgentsByPane.filter { paneID, _ in
            agentsByPane[paneID] == nil && (terminalsByPane[paneID] != nil || shownAgents.contains(paneID))
        }
    }

    private static func statusExplanation(
        of details: RexTerminalDetails, paneID: String
    ) -> HerdrCoreStatusExplanation? {
        guard let name = details.program,
            let kind = RexAgentRule.agentKind(in: details),
            RexAgentRule.status(of: details, heldBy: kind) == .unknown
        else { return nil }
        var record = HerdrCoreTerminalRecord(rexTerminal: details, paneID: paneID, chatPick: nil)
        record.foreground = HerdrCoreForeground(
            pid: details.processID, name: name, argv: RexAgentRule.arguments(of: details), cwd: details.directory ?? "")
        if let report = RexAgentRule.report(of: details, heldBy: kind) {
            record.reported = true
            record.status = HerdrCoreTerminalStatus(
                state: report.state, kind: nil, progress: nil, app: report.app ?? "", title: "", message: "")
        }
        return HerdrCoreStatusExplanation(record: record)
    }

    package func refreshTerminalInventory() async {
        guard !hasEnded, status == .connected, !Task.isCancelled else { return }
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                inventoryRefreshes[id] = continuation
                Task { await session.refreshInventory(id) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.inventoryRefreshes.removeValue(forKey: id)?.resume() }
        }
    }
    package func refreshSidebarMetadata() async {}

    // MARK: Done per device

    /// Each listed terminal's record, folded into this device's turns, and
    /// the turns of terminals the server no longer lists forgotten. A record
    /// this link has yet to read, or one removed, changes nothing; one that is
    /// not its Agent's, or a foreground read as no Agent, ends a finished
    /// turn's Done. A terminal whose foreground this link has yet to read, as
    /// on a new connection before its details answer, says neither, so a turn
    /// left unseen before a relaunch still reads Done after it. A terminal
    /// never known to host an Agent costs nothing.
    private func noteTurns(in inventory: RexInventory) {
        var listed: Set<String> = []
        memory.updateRexTurnStates(for: host.id) { states in
            for session in inventory.sessions {
                for terminal in session.terminals {
                    let paneID = RexPaneAddress(sessionID: session.id, blockID: terminal.blockID).paneID
                    listed.insert(paneID)
                    let details = terminal.details
                    let kind = RexAgentRule.agentKind(in: details)
                    if let kind, let report = RexAgentRule.report(of: details, heldBy: kind) {
                        let isShown = shownAgents.contains(paneID)
                        var state = states[paneID] ?? RexTurnState()
                        state.note(report, kind: kind)
                        if isShown { state.markSeen() }
                        states[paneID] = state
                    } else if states[paneID] != nil, kind == nil ? details.program != nil : details.status != nil {
                        var state = states[paneID] ?? RexTurnState()
                        state.noteNoAgent()
                        states[paneID] = state
                    }
                }
            }
        }
        memory.retainRexPanes(listed, for: host.id)
    }

    private var doneTerminals: Set<String> {
        Set(memory.rexTurnStates(for: host.id).filter(\.value.isDone).keys)
    }

    /// Marks each newly shown Agent's finished turn seen. A turn that ends
    /// while one stays shown is seen as it is noted, so it never reads Done.
    private var seenMarks: [String: HerdrCoreTurnState.Mark] {
        memory.rexTurnStates(for: host.id).compactMapValues { state in
            state.seen.map { HerdrCoreTurnState.Mark(turn: $0.processID ?? 0, word: $0.updatedAt) }
        }
    }

    package var currentSeenMarks: (core: String, marks: [String: HerdrCoreTurnState.Mark])? {
        let instance = server?.instanceID ?? inventoryInstance ?? memory.rexServerLineage(for: host.id)?.instanceID
        return instance.map { ($0, seenMarks) }
    }

    private func reportSeenMarks(ifChangedFrom before: [String: HerdrCoreTurnState.Mark]) {
        let marks = seenMarks
        guard marks != before, let instance = server?.instanceID ?? inventoryInstance else { return }
        onSeenMarksChanged(instance, marks)
    }

    package func setShownAgents(_ paneIDs: Set<String>) {
        let opened = paneIDs.subtracting(shownAgents)
        shownAgents = paneIDs
        Task { [session] in await session.setPrioritizedPanes(paneIDs) }
        let known = memory.rexTurnStates(for: host.id)
        let opening = opened.filter { known[$0] != nil }
        guard !opening.isEmpty else { return }
        let wasDone = doneTerminals
        let marksBefore = seenMarks
        memory.updateRexTurnStates(for: host.id) { states in
            for paneID in opening {
                states[paneID]?.markSeen()
            }
        }
        reportSeenMarks(ifChangedFrom: marksBefore)
        guard doneTerminals != wasDone, inventory != nil else { return }
        rebuildRows()
        onChange()
    }

    package func programExit(ofPane paneID: String) -> ProgramExit? {
        guard let address = RexPaneAddress(paneID: paneID) else { return nil }
        return listedDetails(at: address)?.lastExit
    }

    package func paneExists(_ paneID: String) async throws -> Bool {
        terminalsByPane[paneID] != nil
    }

    // MARK: Process-bound Chat (ADRs 0034 and 0054)

    package let usesProcessBoundChat = true

    /// Another server's terminals are other Agents, whose Transcripts are
    /// cached apart.
    package var chatCacheScope: String? {
        memory.coreID(for: host.id).map(ChatCacheKey.rexScope(coreID:))
    }

    package func sessionEventRevision(of paneID: String) -> UInt64 {
        inventoryReplacements &+ (sessionEventCounts[paneID] ?? 0)
    }

    /// A Pi or Oh My Pi's reason is the one that offers Heeler's extension,
    /// as its binder's is (ADR 0056).
    package func chatCannotTell(_ program: ChatProgram) -> ChatUnavailableReason {
        program.namesItsSessionThroughHeelersExtension
            ? .cannotTellSessionOnRex(program, extensionInPlace: false)
            : HerdrCoreHostSystem(kernel: kernel).cannotTellSession(program)
    }

    private func antigravityForeground(at address: RexPaneAddress) -> Int? {
        guard status == .connected, !isAwaitingSnapshot, let details = listedDetails(at: address),
              RexAgentRule.agentKind(in: details) == ChatProgram.agy.rawValue else { return nil }
        return details.processID
    }

    private func isAwaitingAntigravityStatus(in paneID: String, pid: Int?) -> Bool {
        let now = Date()
        if let existing = antigravityStatusWaits[paneID], existing.pid == pid {
            return now.timeIntervalSince(existing.startedAt) < Self.antigravityStatusWaitLimit
        }
        antigravityStatusWaits[paneID] = AntigravityStatusWait(pid: pid, startedAt: now)
        return true
    }

    private func isPendingAntigravityLaunch(_ paneID: String) -> Bool {
        guard let started = pendingAntigravityLaunches[paneID] else { return false }
        if Date().timeIntervalSince(started) < Self.antigravityStatusWaitLimit {
            return true
        }
        pendingAntigravityLaunches.removeValue(forKey: paneID)
        return false
    }

    private func normalizedAntigravityEvidence(
        _ evidence: ChatSessionEvidence, program: ChatProgram, serverInstance: String
    ) async throws -> ChatSessionEvidence? {
        switch evidence {
        case .unavailable(.noConversationYet):
            return evidence
        case .bound(let id, let root?, _):
            guard let uuid = ConversationReference.canonicalUUID(id) else { return nil }
            let path = AgyTranscriptLocator.transcriptPath(inFolder: AgyTranscriptLocator.folder(in: root, id: uuid))
            let cacheKey = ConfirmedAgyTranscriptKey(serverInstance: serverInstance, path: path)
            if !confirmedAgyTranscripts.contains(cacheKey) {
                let head: RemoteFileSlice?
                do {
                    head = try await chatHostFiles().read(.init(path: path, offset: 0, maxBytes: 1))
                } catch TransportError.hostFileUnreadable(_) {
                    head = nil
                }
                if head?.data.first == 0x7B {
                    confirmedAgyTranscripts.insert(cacheKey)
                } else {
                    return .unavailable(.noConversationYet(program))
                }
            }
            return evidence
        default:
            return nil
        }
    }

    package func checkChatSession(paneID: String, program: ChatProgram) async throws -> ChatSessionEvidence {
        guard !isAwaitingSnapshot, inventory != nil, departedAgentsByPane[paneID] == nil else { throw TransportError.cancelled }
        guard HostCapabilities(serverKind: .rex, coreKernel: kernel).offersChat(for: program), let address = RexPaneAddress(paneID: paneID),
            let activeServer = server
        else { return .unavailable(chatCannotTell(program)) }
        guard let listed = listedDetails(at: address) else {
            if program == .agy, isPendingAntigravityLaunch(paneID) {
                return .launching
            }
            return .unavailable(chatCannotTell(program))
        }
        if program == .agy {
            return try await checkAntigravitySession(at: address, listed: listed, server: activeServer)
        }
        let details = try await detailsWithCurrentForeground(at: address, listed: listed, server: activeServer)
        let evidence = try await chatBinder(at: address, details: details, program: program, server: activeServer)
            .check(chatRecord(at: address, details: details))
        guard server == activeServer else { throw TransportError.rexServerGone }
        return evidence
    }

    private func checkAntigravitySession(
        at address: RexPaneAddress, listed: RexTerminalDetails, server activeServer: RexServerStatus
    ) async throws -> ChatSessionEvidence {
        let program = ChatProgram.agy
        let paneID = address.paneID
        if let pid = antigravityForeground(at: address) {
            let details = try await detailsWithCurrentForeground(at: address, listed: listed, server: activeServer)
            if details.processID == pid, RexAgentRule.agentKind(in: details) == program.rawValue {
                let raw = try await chatBinder(at: address, details: details, program: program, server: activeServer)
                    .check(chatRecord(at: address, details: details))
                let evidence = try await normalizedAntigravityEvidence(
                    raw, program: program, serverInstance: activeServer.instanceID)
                guard server == activeServer else { throw TransportError.rexServerGone }
                if let evidence, antigravityForeground(at: address) == pid {
                    antigravityStatusWaits.removeValue(forKey: paneID)
                    pendingAntigravityLaunches.removeValue(forKey: paneID)
                    return evidence
                }
            }
        }
        let mayBeStarting = RexAgentRule.agentKind(in: listed) == program.rawValue
            || listed.awaitsForeground || isPendingAntigravityLaunch(paneID)
        if RexAgentRule.report(of: listed, heldBy: program.rawValue) != nil {
            antigravityStatusWaits.removeValue(forKey: paneID)
        } else if mayBeStarting, isAwaitingAntigravityStatus(in: paneID, pid: listed.processID) {
            return .launching
        }
        pendingAntigravityLaunches.removeValue(forKey: paneID)
        return .unavailable(chatCannotTell(program))
    }

    package func droidDialogTarget(paneID: String) async throws -> DroidDialogTarget? {
        try await chatInputTarget(paneID: paneID, program: .droid)
    }

    package func chatInputTarget(paneID: String, program: ChatProgram) async throws -> DroidDialogTarget? {
        let checksUnknown = program == .devin || program == .droid && isOnWindows
        guard program.pinsComposerToSession, !isAwaitingSnapshot, departedAgentsByPane[paneID] == nil,
              let address = RexPaneAddress(paneID: paneID), let listed = listedDetails(at: address),
              let active = server, let scope = chatCacheScope, checksUnknown || agentsByPane[paneID]?.agent.status != .unknown else { return nil }
        let details = try await detailsWithCurrentForeground(at: address, listed: listed, server: active)
        var target = try await chatBinder(at: address, details: details, program: program, server: active)
            .droidDialogTarget(chatRecord(at: address, details: details), scope: scope + "/" + paneID)
        target?.rexServerScope = scope
        if checksUnknown, agentsByPane[paneID]?.agent.status == .unknown, target?.sessionID == nil { return nil }
        return server == active && chatCacheScope == scope ? target : nil
    }

    package func claudePermissionLaunch(paneID: String) async throws -> ClaudePermissionMode.Launch? {
        guard !isAwaitingSnapshot, departedAgentsByPane[paneID] == nil, let address = RexPaneAddress(paneID: paneID),
            let listed = listedDetails(at: address), let activeServer = server
        else { return nil }
        let details = try await detailsWithCurrentForeground(at: address, listed: listed, server: activeServer)
        let binder = chatBinder(at: address, details: details, program: .claude, server: activeServer)
        let ask = HerdrCoreSessionBinder.ProcessAsk(
            namesOf: [ChatTranscriptOffVariable.childSession.rawValue],
            arguments: ClaudePermissionMode.argumentWords + binder.processAsk.arguments,
            preservesArgumentOrder: true)
        guard
            let tree = try await binder.readTerminalProcesses(of: chatRecord(at: address, details: details), ask: ask),
            let pid = binder.agentProcess(in: tree), let facts = tree.facts[pid],
            server == activeServer
        else { return nil }
        return ClaudePermissionMode.Launch(pid: pid, facts: facts)
    }

    package var answersAgyMembers: Bool { false }

    package func agyProcessIDs(paneID: String) async throws -> [Int] {
        guard !isAwaitingSnapshot, departedAgentsByPane[paneID] == nil, let address = RexPaneAddress(paneID: paneID),
            let listed = listedDetails(at: address), let activeServer = server
        else { return [] }
        let details = try await detailsWithCurrentForeground(at: address, listed: listed, server: activeServer)
        let binder = chatBinder(at: address, details: details, program: .agy, server: activeServer)
        guard
            let tree = try await binder.readTerminalProcesses(of: chatRecord(at: address, details: details), ask: .init()),
            binder.agentProcess(in: tree) != nil, server == activeServer
        else { return [] }
        return tree.facts.keys.compactMap { Int($0) }
    }

    package func runAgyMemberScript(_ script: Data, isAnswer: Bool) async throws -> String {
        guard !isAnswer, let services = try await session.withConnection({ $0.transport.hostServices }) else {
            throw Self.unavailable
        }
        return try await services.runAgyMemberScript(script, isAnswer: false)
    }

    package func chatCandidates(paneID: String, program: ChatProgram) async throws -> ChatCandidatesAnswer {
        guard program != .agy else { return .noProcess }
        guard !isAwaitingSnapshot, inventory != nil, departedAgentsByPane[paneID] == nil else { throw TransportError.cancelled }
        guard HostCapabilities(serverKind: .rex, coreKernel: kernel).offersChat(for: program), let address = RexPaneAddress(paneID: paneID),
            let listed = listedDetails(at: address), let activeServer = server
        else { return .noProcess }
        let details = try await detailsWithCurrentForeground(at: address, listed: listed, server: activeServer)
        let answer = try await chatBinder(at: address, details: details, program: program, server: activeServer)
            .candidates(of: chatRecord(at: address, details: details))
        guard server == activeServer else { throw TransportError.rexServerGone }
        guard case .listed(var list) = answer else { return answer }
        list.core = activeServer.coreID
        return .listed(list)
    }

    /// Kept on this device for the terminal and its server, with
    /// the foreground and Agent kind it was made on: nothing is written on
    /// the Host or the server.
    package func writeChatPick(
        _ candidate: ChatSessionCandidate, of list: ChatSessionCandidates, paneID: String
    ) async throws {
        guard
            let value = HerdrCoreSessionHint.pickLabelValue(
                session: candidate.sessionID, file: candidate.file, pid: list.pid, start: list.start)
        else { throw TransportError.cancelled }
        guard let activeServer = server, inventoryCore == activeServer.coreID,
            list.core == nil || list.core == activeServer.coreID
        else { throw TransportError.rexServerGone }
        guard let address = RexPaneAddress(paneID: paneID), let details = listedDetails(at: address),
            let kind = RexAgentRule.agentKind(in: details)
        else { throw TransportError.cancelled }
        droppedPicks[paneID]?.remove(value)
        memory.setRexChatPick(
            HerdrCoreHostMemory.RexChatPick(label: value, foregroundPID: details.processID, kind: kind),
            of: paneID, for: host.id)
        sessionEventCounts[paneID, default: 0] &+= 1
        onChange()
    }

    /// A pick still kept is checked once more, which forgets it if it no
    /// longer holds.
    package func settleChatPick(paneID: String, program: ChatProgram) {
        guard memory.rexChatPicks(for: host.id)[paneID] != nil else { return }
        Task { [weak self] in
            _ = try? await self?.checkChatSession(paneID: paneID, program: program)
        }
    }

    /// A send guard's word that the pick no longer holds: it goes from this
    /// device at once, and a check already under way finds it dropped.
    package func dropChatPick(paneID: String, scope: String?, program _: ChatProgram) {
        guard chatCacheScope == scope, let pick = memory.rexChatPicks(for: host.id)[paneID] else { return }
        droppedPicks[paneID, default: []].insert(pick.label)
        memory.setRexChatPick(nil, of: paneID, for: host.id)
        sessionEventCounts[paneID, default: 0] &+= 1
        // The guard is still on its way out; the Console hears of it after.
        Task { [weak self] in self?.onChange() }
    }

    /// A terminal's details with the foreground Rex names now, read on the
    /// control link as typing reads it (ADR 0055). Rex announces a foreground
    /// once, as it starts, and a program that takes its name after that, as
    /// Pi does under Node, is never announced again: the listed name would
    /// match nothing a process read finds, for as long as the terminal stays
    /// listed (rex-compatibility.md). An unanswered read cannot authorize input or a pick.
    private func detailsWithCurrentForeground(
        at address: RexPaneAddress, listed: RexTerminalDetails, server activeServer: RexServerStatus
    ) async throws -> RexTerminalDetails {
        if let fresh = RexFreshForegroundContext.reading,
           fresh.address == address,
           fresh.serverCoreID == activeServer.coreID
        {
            guard server == activeServer, listedDetails(at: address) != nil else { throw TransportError.rexServerGone }
            var details = listed
            details.noteForeground(fresh.process)
            return details
        }
        let requests = try await session.blockRequests(at: address, readDeadline: chatReadDeadline)
        guard requests.server == activeServer else { throw TransportError.rexServerGone }
        let answer = try await requests.read(.process)
        guard server == activeServer, listedDetails(at: address) != nil else { throw TransportError.rexServerGone }
        var details = listed
        details.noteForeground(RexInventoryWire.process(answer))
        return details
    }

    package var isOnWindows: Bool { HerdrCoreHostSystem(kernel: kernel) == .windows }

    private func chatBinder(
        at address: RexPaneAddress, details: RexTerminalDetails, program: ChatProgram,
        server activeServer: RexServerStatus
    ) -> HerdrCoreSessionBinder {
        let session = session
        let paneID = address.paneID
        let core = activeServer.coreID
        return HerdrCoreSessionBinder(
            program: program,
            processes: { request in try await Self.reads(session).readProcesses(request) },
            foregroundDroid: { pid, start, home, cwd in
                try await Self.reads(session).foregroundDroid(pid: pid, start: start, home: home, cwd: cwd)
            },
            files: chatHostFiles(),
            clearLabels: { stale in await self.clearStalePick(stale, at: paneID, on: core) },
            currentLabels: { await self.pickLabels(at: paneID, on: core) },
            isDroppedPick: { value in await self.droppedPicks[paneID]?.contains(value) == true },
            hostSystem: HerdrCoreHostSystem(kernel: kernel),
            processScope: .rex(
                sessionID: address.sessionID, blockID: address.blockID,
                foregroundNames: Self.foregroundNames(details, onWindows: isOnWindows),
                foregroundArguments: RexAgentRule.arguments(of: details)))
    }

    /// What Rex named of a terminal's foreground: its name, and its first
    /// argument's last path part. On Windows Rex names the image, such as
    /// `claude.exe`, and a path there may part at `\`, so each name takes
    /// the form a Windows process read gives (rex-compatibility.md).
    package nonisolated static func foregroundNames(_ details: RexTerminalDetails, onWindows: Bool = false) -> Set<String> {
        let separators: Set<Character> = onWindows ? ["/", "\\"] : ["/"]
        let firstArgument = details.argv0.flatMap {
            $0.split(whereSeparator: separators.contains).last.map(String.init)
        }
        let names = [details.program, firstArgument].compactMap { $0 }.filter { !$0.isEmpty }
        return Set(onWindows ? names.map(HostProcessReader.windowsProgramName) : names)
    }

    private func chatRecord(at address: RexPaneAddress, details: RexTerminalDetails) -> HerdrCoreTerminalRecord {
        HerdrCoreTerminalRecord(
            rexTerminal: details, paneID: address.paneID,
            chatPick: memory.rexChatPicks(for: host.id)[address.paneID]?.label)
    }

    private func listedDetails(at address: RexPaneAddress) -> RexTerminalDetails? {
        inventory?.sessions.first { $0.id == address.sessionID }?.terminals
            .first { $0.blockID == address.blockID }?.details
    }

    package func bannerRecipient(for paneID: String) -> RexBannerRecipient? {
        guard RexBannerRecipient.isSupported(on: host, kernel: kernel), status == .connected,
            !isAwaitingSnapshot, let server, let address = RexPaneAddress(paneID: paneID),
            let details = listedDetails(at: address), let pid = details.processID,
            let kind = RexAgentRule.agentKind(in: details),
            let follow = RexAgentRule.report(of: details, heldBy: kind)?.follow else { return nil }
        return RexBannerRecipient(
            instanceID: server.instanceID, connectionGeneration: transportGeneration, followID: follow.id, pid: pid, kind: kind)
    }

    package func verifyBannerRecipient(_ captured: RexBannerRecipient, for paneID: String) async -> Bool {
        guard bannerRecipient(for: paneID) == captured, let server, let address = RexPaneAddress(paneID: paneID),
            let listed = listedDetails(at: address),
            let fresh = try? await detailsWithCurrentForeground(at: address, listed: listed, server: server)
        else { return false }
        return fresh.processID == captured.pid && RexAgentRule.agentKind(in: fresh) == captured.kind
            && bannerRecipient(for: paneID) == captured
    }

    /// The terminal's pick as it stands now; nil once its server or the
    /// terminal is gone, which says nothing newer.
    private func pickLabels(at paneID: String, on core: String) -> [String: String]? {
        guard inventoryCore == core, let address = RexPaneAddress(paneID: paneID),
            listedDetails(at: address) != nil
        else { return nil }
        return memory.rexChatPicks(for: host.id)[paneID].map { [HerdrCoreSessionHint.pickLabel: $0.label] } ?? [:]
    }

    /// A pick the binder found stale goes, if it is still the one kept. The
    /// check that found it already answers without it.
    private func clearStalePick(_ stale: [String: String], at paneID: String, on core: String) {
        guard inventoryCore == core, let value = stale[HerdrCoreSessionHint.pickLabel],
            memory.rexChatPicks(for: host.id)[paneID]?.label == value
        else { return }
        memory.setRexChatPick(nil, of: paneID, for: host.id)
    }

    /// What a check reads of a terminal from the inventory: its foreground
    /// and the Program Status its programs reported. A title, and when Rex
    /// took a report, say nothing a check reads.
    private struct TerminalSessionSignature: Equatable {
        let processID: Int?
        let program: String?
        let argv0: String?
        let script: String?
        let directory: String?
        let state: String?
        let app: String?
        let ownerProcessID: Int?
        let ownerName: String?

        init(_ details: RexTerminalDetails) {
            processID = details.processID
            program = details.program
            argv0 = details.argv0
            script = details.script
            directory = details.directory
            state = details.status?.state
            app = details.status?.app
            ownerProcessID = details.status?.ownerProcessID
            ownerName = details.status?.ownerName
        }
    }

    private static func signatures(in inventory: RexInventory) -> [String: TerminalSessionSignature] {
        var signatures: [String: TerminalSessionSignature] = [:]
        for session in inventory.sessions {
            for terminal in session.terminals {
                signatures[RexPaneAddress(sessionID: session.id, blockID: terminal.blockID).paneID] =
                    TerminalSessionSignature(terminal.details)
            }
        }
        return signatures
    }

    /// Rex says nothing of a process that took another's pid under the same
    /// name, of one that ran another program in place, or of a new file, so
    /// those wait for the next change it does say (rex-compatibility.md).
    private func noteSessionEvidence(in inventory: RexInventory, previous: RexInventory?) {
        let current = Self.signatures(in: inventory)
        let picks = memory.rexChatPicks(for: host.id)
        droppedPicks = droppedPicks.filter { current[$0.key] != nil }
        for (paneID, dropped) in droppedPicks {
            let kept = dropped.filter { $0 == picks[paneID]?.label }
            droppedPicks[paneID] = kept.isEmpty ? nil : kept
        }
        guard let previous else {
            inventoryReplacements &+= 1
            return
        }
        let prior = Self.signatures(in: previous)
        sessionEventCounts = sessionEventCounts.filter { current[$0.key] != nil }
        antigravityStatusWaits = antigravityStatusWaits.filter { current[$0.key] != nil }
        pendingAntigravityLaunches = pendingAntigravityLaunches.filter { paneID, started in
            if current[paneID] != nil { return true }
            if prior[paneID] != nil { return false }
            return Date().timeIntervalSince(started) < Self.antigravityStatusWaitLimit
        }
        for (paneID, signature) in current where prior[paneID] != signature {
            sessionEventCounts[paneID, default: 0] &+= 1
        }
    }

    /// A pick holds while its terminal runs what it was made on: one with
    /// another foreground process, or another program, voids it, as a
    /// relaunch ends a turn's Done. A terminal whose foreground this link
    /// has yet to read says neither.
    private func notePicks(in inventory: RexInventory) {
        let picks = memory.rexChatPicks(for: host.id)
        guard !picks.isEmpty else { return }
        for session in inventory.sessions {
            for terminal in session.terminals {
                let paneID = RexPaneAddress(sessionID: session.id, blockID: terminal.blockID).paneID
                guard let pick = picks[paneID] else { continue }
                let details = terminal.details
                let anotherProcess = details.processID.map { $0 != pick.foregroundPID } ?? false
                let anotherProgram = details.program != nil && RexAgentRule.agentKind(in: details) != pick.kind
                if anotherProcess || anotherProgram {
                    memory.setRexChatPick(nil, of: paneID, for: host.id)
                }
            }
        }
    }

    // MARK: Actions

    /// Actions without a Rex implementation stay unavailable at the projection boundary.
    private nonisolated static var unavailable: TransportError {
        .hostFeatureUnavailable(feature: String(localized: "This action on a Rex Host"))
    }

    private var supportsProjectOperations: Bool {
        kernel == HerdrCoreLocator.macOSKernel || kernel == HerdrCoreLocator.linuxKernel
    }

    private var supportsAgentLaunch: Bool {
        supportsProjectOperations || kernel == HerdrCoreLocator.windowsKernel
    }

    private func projectConnection() async throws -> (RexServerStatus, any RexHostProjects) {
        guard supportsProjectOperations, let server, !isAwaitingSnapshot else { throw Self.unavailable }
        return try await session.withConnection { connection in
            guard connection.server == server else { throw TransportError.rexServerGone }
            guard let projects = connection.transport.projects else { throw Self.unavailable }
            return (server, projects)
        }
    }

    private func agentDiscoveryConnection() async throws -> (RexServerStatus, any RexHostProjects) {
        guard supportsAgentLaunch, let server, !isAwaitingSnapshot else { throw Self.unavailable }
        return try await session.withConnection { connection in
            guard connection.server == server else { throw TransportError.rexServerGone }
            guard let projects = connection.transport.projects else { throw Self.unavailable }
            return (server, projects)
        }
    }

    package func withProjectReads<Value: Sendable>(
        _ operation: @escaping @Sendable (any HostProjectReading) async throws -> Value
    ) async throws -> Value {
        let (server, projects) = try await projectConnection()
        let value = try await operation(projects)
        guard self.server == server else { throw TransportError.rexServerGone }
        return value
    }

    /// The version goes with the server it was read on, and a launch names an
    /// OpenCode session only when it knows it.
    private func forgetAgentDetection() {
        openCodeVersion = nil
        agentDetectionRevision &+= 1
    }

    package func availableAgentKinds() async throws -> [SupportedAgentKind] {
        agentLooks &+= 1
        let look = agentLooks
        if let server {
            await ensureCommandSchema(on: server)
        }
        guard acceptsAgentCommand else { throw Self.unavailable }
        // An answer read over a link since replaced is none, even when the
        // new link reached the same server: what it told was dropped with the
        // link, and is for the ask made on the new one to tell again.
        let revision = agentDetectionRevision
        let (server, projects) = try await agentDiscoveryConnection()
        let found = try await projects.discoverRexAgents()
        guard self.server == server, agentDetectionRevision == revision else {
            throw TransportError.rexServerGone
        }
        if look > openCodeVersionLook {
            openCodeVersion = found.openCodeVersion
            openCodeVersionLook = look
        }
        return found.kinds
    }

    package func listAgyModels() async throws -> [AgyModelCatalog.Choice] {
        let (server, projects) = try await agentDiscoveryConnection()
        let models = try await projects.listAgyModels()
        guard self.server == server else { throw TransportError.rexServerGone }
        return models
    }

    package func launchDirectory(ofWorkspace workspaceID: String, asked: String) -> String {
        if !asked.isEmpty { return asked }
        return inventory?.sessions.first { $0.id == workspaceID }?.launchDirectory ?? ""
    }

    package func startAgent(_ request: AgentLaunchRequest) async throws -> Agent {
        guard let workspace = request.workspaceID, inventory?.sessions.contains(where: { $0.id == workspace }) == true,
            let server, supportsAgentLaunch else { throw Self.unavailable }
        let cwd = launchDirectory(ofWorkspace: workspace, asked: request.cwd ?? "")
        return try await launch(request, cwd: cwd, placement: .window(sessionID: workspace), server: server)
    }

    package func startAgentInNewWorkspace(_ request: AgentLaunchRequest, workspace: NewWorkspaceSpec) async throws -> Agent {
        guard let server, supportsAgentLaunch, !isAwaitingSnapshot else { throw Self.unavailable }
        let label = workspace.label ?? RexNewTerminal.sessionLabel(for: workspace.directory)
        return try await launch(request, cwd: workspace.directory, placement: .session(label: label), server: server)
    }

    package func startAgentInNewWorktree(_ request: AgentLaunchRequest, worktree: WorktreeSpec) async throws -> Agent {
        if let server {
            await ensureCommandSchema(on: server)
        }
        guard acceptsAgentCommand else { throw Self.unavailable }
        let source: String
        if let directory = worktree.sourceDirectory {
            source = directory
        } else {
            guard let workspace = request.workspaceID,
                inventory?.sessions.contains(where: { $0.id == workspace }) == true
            else { throw Self.unavailable }
            source = launchDirectory(ofWorkspace: workspace, asked: request.cwd ?? "")
        }
        guard RemoteFilePath.isAcceptable(source) else { throw HerdrCoreWorktreeError.notInGitRepository }
        let (server, projects) = try await projectConnection()
        let git = HerdrCoreWorktreeGit(services: projects, gate: gitGate, checkoutRoot: ".heeler")
        let trimmedBranch = worktree.branch?.trimmingCharacters(in: .whitespacesAndNewlines)
        let branch = trimmedBranch.flatMap { $0.isEmpty ? nil : $0 } ?? HerdrCoreWorktrees.fallbackBranchName()
        let checkout = try await git.create(branch: branch, from: source, startPoint: worktree.base)
        checkouts.note(
            HostCheckout(root: checkout.path, mainCheckout: checkout.mainCheckout, isLinkedWorktree: true),
            at: checkout.path)
        checkouts.note(
            HostCheckout(
                root: checkout.mainCheckout, mainCheckout: checkout.mainCheckout, isLinkedWorktree: false),
            at: checkout.mainCheckout)
        do {
            return try await launch(request, cwd: checkout.path, placement: .session(label: branch), server: server)
        } catch {
            throw WorktreeAgentStartFailure(checkoutPath: checkout.path, underlying: error)
        }
    }

    private func launch(
        _ request: AgentLaunchRequest, cwd: String, placement: RexNewTerminal.Placement, server: RexServerStatus
    ) async throws -> Agent {
        await ensureCommandSchema(on: server)
        guard acceptsAgentCommand, self.server == server else { throw Self.unavailable }
        let isWindows = kernel == HerdrCoreLocator.windowsKernel
        let checkPath = isWindows ? RemoteFilePath.windowsForSFTP(cwd) : cwd
        guard RemoteFilePath.isAcceptable(checkPath) else { throw TransportError.invalidDirectoryPath(path: cwd) }
        let launchRequest = try await session.withConnection { [kernel] connection in
            guard connection.server == server else { throw TransportError.rexServerGone }
            let directory = try await connection.transport.reads.fileStatus(atPath: checkPath)
            guard directory?.kind == .directory else {
                throw TransportError.rexRejected(code: "directory_missing", message: ChangesReadError.directoryMissing.message)
            }
            var launch = request
            if DroidChatHook.offersLaunchSettings(kind: request.kind, arguments: request.arguments, kernel: kernel),
                let settings = try? await connection.transport.extensionPlacing.prepareDroidChatHook(.launch) {
                launch.arguments = ["--settings", settings] + launch.arguments
            }
            return launch
        }
        let program = try RexNewTerminal.Program(
            request: launchRequest, cwd: cwd, openCodeVersion: openCodeVersion, onWindows: isWindows)
        let made = try await session.createTerminal(
            placement, cwd: cwd, program: program, windowLabel: request.tabLabel, keepingTo: server)
        guard self.server == server else { throw TransportError.rexServerGone }
        let pane = made.address.paneID
        if request.kind == ChatProgram.agy.rawValue {
            pendingAntigravityLaunches[pane] = Date()
        }
        return Agent(terminalID: pane, kind: request.kind, title: "", status: .unknown,
            workspaceID: made.address.sessionID, tabID: made.windowID, paneID: pane,
            cwd: cwd, revision: 0, name: request.name)
    }

    /// New Terminal: a shell in a new window of the Workspace's session, in
    /// the background, which lists once the server's events say so.
    package func createShellTerminal(_ request: ShellTerminalCreationRequest) async throws -> ShellTerminalIdentity {
        Self.identity(of: try await session.createTerminal(.window(sessionID: request.workspaceID), cwd: request.cwd,
                                                          windowLabel: kernel != nil ? request.label : nil))
    }

    /// New Workspace: a new session whose one window holds the shell,
    /// labeled with the name given, else with its directory's name, as other
    /// Hosts name theirs. Its first window can carry its own label.
    package func createShellWorkspace(
        _ workspace: NewWorkspaceSpec, tabLabel: String?
    ) async throws -> ShellTerminalIdentity {
        let label =
            workspace.label.flatMap { $0.isEmpty ? nil : $0 }
            ?? RexNewTerminal.sessionLabel(for: workspace.directory)
        return Self.identity(of: try await session.createTerminal(.session(label: label), cwd: workspace.directory,
                                                                 windowLabel: kernel != nil ? tabLabel : nil))
    }

    /// A Rex terminal's Pane and Terminal ids are both its address, and its
    /// Tab is its window.
    private nonisolated static func identity(of created: RexNewTerminal.Created) -> ShellTerminalIdentity {
        ShellTerminalIdentity(
            paneID: created.address.paneID, tabID: created.windowID, terminalID: created.address.paneID)
    }
    package func closePane(_ paneID: String) async throws {
        guard let server, (apiRevision ?? 0) >= RexControlProtocol.undoableCloseMinimumRevision,
            let address = RexPaneAddress(paneID: paneID), let listed = listedDetails(at: address)
        else { throw Self.unavailable }
        try await verifyForegroundBeforeClose(at: address, listed: listed, server: server)
        let emptiesSession = closeEmptiesSession(address.sessionID, closing: [address.blockID])
        try await session.closeBlock(address, undoable: true, keepingTo: server)
        if emptiesSession {
            await session.destroySessionIfEmpty(address.sessionID, keepingTo: server)
        }
        await refreshTerminalInventory()
    }

    private func closeEmptiesSession(_ sessionID: String, closing blockIDs: Set<String>) -> Bool {
        guard let owner = inventory?.sessions.first(where: { $0.id == sessionID }) else { return false }
        return owner.terminals.allSatisfy { blockIDs.contains($0.blockID) }
    }

    package func closeTab(_ tabID: String) async throws {
        guard let server, (apiRevision ?? 0) >= RexControlProtocol.undoableCloseMinimumRevision, let inventory else {
            throw Self.unavailable
        }
        if let detachedOwner = inventory.sessions.first(where: { RexOrganization.detachedTabID(ofSession: $0.id) == tabID }) {
            guard detachedOwner.detached.count == 1, let terminal = detachedOwner.detached.first else {
                throw Self.unavailable
            }
            try await closePane(RexPaneAddress(sessionID: detachedOwner.id, blockID: terminal.blockID).paneID)
            return
        }
        guard let owningSession = inventory.sessions.first(where: { $0.windows.contains(where: { $0.id == tabID }) }),
            let window = owningSession.windows.first(where: { $0.id == tabID })
        else { throw Self.unavailable }
        for terminal in window.terminals {
            let address = RexPaneAddress(sessionID: owningSession.id, blockID: terminal.blockID)
            try await verifyForegroundBeforeClose(at: address, listed: terminal.details, server: server)
        }
        let emptiesSession = closeEmptiesSession(owningSession.id, closing: Set(window.terminals.map(\.blockID)))
        try await session.closeWindow(sessionID: owningSession.id, windowID: tabID, undoable: true, keepingTo: server)
        if emptiesSession {
            await session.destroySessionIfEmpty(owningSession.id, keepingTo: server)
        }
        await refreshTerminalInventory()
    }

    package func movePane(_ paneID: String, to destination: PaneMoveDestination) async throws -> String {
        guard let server, (apiRevision ?? 0) >= RexControlProtocol.transferWindowMinimumRevision else {
            throw Self.unavailable
        }
        guard let address = RexPaneAddress(paneID: paneID), let inventory,
            let sourceSession = inventory.sessions.first(where: { $0.id == address.sessionID })
        else { throw TransportError.rexServerGone }
        if sourceSession.detached.contains(where: { $0.blockID == address.blockID }) {
            throw TransportError.malformedResponse(
                String(localized: "Detached terminals cannot be moved to another Workspace in Rex."))
        }
        guard let window = sourceSession.windows.first(where: { $0.terminals.contains(where: { $0.blockID == address.blockID }) }),
            let terminal = window.terminals.first(where: { $0.blockID == address.blockID })
        else { throw TransportError.rexServerGone }
        guard window.terminals.count == 1 else {
            throw TransportError.malformedResponse(
                String(localized: "This Tab has multiple Panes. Separate them in Rex before moving."))
        }
        let rexDestination: RexWindowTransferDestination
        switch destination {
        case .workspace(let targetID):
            guard targetID != address.sessionID, inventory.sessions.contains(where: { $0.id == targetID }) else {
                throw TransportError.malformedResponse(String(localized: "The destination Workspace has changed."))
            }
            rexDestination = .session(targetID)
        case .newWorkspace:
            let label = terminal.details.directory.flatMap(RexNewTerminal.sessionLabel(for:))
            rexDestination = .newSession(label: label)
        }
        let targetSessionID = try await session.transferWindow(
            sessionID: address.sessionID, windowID: window.id, to: rexDestination,
            blockIDs: [address.blockID], keepingTo: server)
        chatTypings[paneID] = nil
        titleRenameTokens[paneID] = nil
        await refreshTerminalInventory()
        return RexPaneAddress(sessionID: targetSessionID, blockID: address.blockID).paneID
    }

    private func verifyForegroundBeforeClose(
        at address: RexPaneAddress, listed: RexTerminalDetails, server activeServer: RexServerStatus
    ) async throws {
        let fresh: RexTerminalDetails
        do {
            fresh = try await detailsWithCurrentForeground(at: address, listed: listed, server: activeServer)
        } catch let error as RexControlError {
            throw TransportError(rexControl: error)
        }
        if let listedPID = listed.processID, let freshPID = fresh.processID, freshPID != listedPID {
            throw TransportError.rexRejected(
                code: "foreground_changed",
                message: String(localized: "Another program is now running in this terminal. Check it before closing."))
        }
        if let listedKind = RexAgentRule.agentKind(in: listed), RexAgentRule.agentKind(in: fresh) != listedKind {
            throw TransportError.rexRejected(
                code: "foreground_changed",
                message: String(localized: "Another program is now running in this terminal. Check it before closing."))
        }
    }

    package func listWorktrees(forWorkspaceID workspaceID: String) async throws -> WorktreeListResponse {
        guard supportsProjectOperations else { throw Self.unavailable }
        guard let path = workspaces.first(where: { $0.id == workspaceID })?.checkoutPath,
            let checkout = checkouts[path], let main = checkout.mainCheckout
        else { throw WorktreeRemovalError.staleIdentity }
        let (_, projects) = try await projectConnection()
        let git = HerdrCoreWorktreeGit(services: projects, gate: gitGate, checkoutRoot: ".heeler")
        let entries = try await git.list(in: path)
        return WorktreeListResponse(
            source: WorktreeSourceInfo(
                repoKey: main,
                repoName: HerdrCoreWorktrees.repositoryName(mainCheckout: main),
                repoRoot: main,
                sourceCheckoutPath: path,
                sourceWorkspaceID: workspaceID),
            worktrees: entries.map { entry in
                let open = workspaces.first { $0.checkoutPath == entry.path }?.id
                return WorktreeInfo(
                    isBare: entry.isBare,
                    isDetached: entry.isDetached,
                    isLinkedWorktree: entry.isLinkedWorktree,
                    isPrunable: entry.isPrunable,
                    label: entry.label,
                    path: entry.path,
                    branch: entry.branch,
                    openWorkspaceID: open)
            })
    }

    package func worktreeRemovalRisk(_ request: WorktreeRemovalRequest) async throws -> WorktreeRemovalRisk? {
        let (_, projects) = try await projectConnection()
        let git = HerdrCoreWorktreeGit(services: projects, gate: gitGate, checkoutRoot: ".heeler")
        return try await git.removalRisk(ofCheckout: request.identity.checkoutPath)
    }

    package func removeWorktree(_ request: WorktreeRemovalRequest) async throws -> WorktreeRemovalReceipt {
        guard supportsProjectOperations else { throw Self.unavailable }
        let identity = request.identity
        guard identity.hostID == host.id else { throw WorktreeRemovalError.staleIdentity }
        guard !isAwaitingSnapshot else {
            throw TransportError.sshUnreachable(detail: String(localized: "The Host is not connected."))
        }
        guard worktreesBeingRemoved.insert(identity).inserted else {
            throw WorktreeRemovalError.alreadyInProgress
        }
        defer { worktreesBeingRemoved.remove(identity) }

        await refreshTerminalInventory()
        guard !isAwaitingSnapshot else {
            throw TransportError.sshUnreachable(detail: String(localized: "The Host is not connected."))
        }
        if hasLiveTerminals(inCheckout: identity.checkoutPath, workspaceID: identity.workspaceID) {
            throw TransportError.rexRejected(
                code: "live_terminals",
                message: String(localized: "Close the open terminals in this worktree in Rex before removing it."))
        }

        let (_, projects) = try await beforeEndingWorktree { try await projectConnection() }
        let git = HerdrCoreWorktreeGit(services: projects, gate: gitGate, checkoutRoot: ".heeler")
        let mainCheckout = try await beforeEndingWorktree { try await git.verifiedMainCheckout(of: identity) }
        let risk = try await beforeEndingWorktree { try await git.removalRisk(ofCheckout: identity.checkoutPath) }
        guard risk.isCovered(by: request.toldRisk) else {
            throw WorktreeRemovalError.changedSinceConfirmation
        }

        await refreshTerminalInventory()
        if hasLiveTerminals(inCheckout: identity.checkoutPath, workspaceID: identity.workspaceID) {
            throw TransportError.rexRejected(
                code: "live_terminals",
                message: String(localized: "Close the open terminals in this worktree in Rex before removing it."))
        }

        try await git.remove(
            path: identity.checkoutPath, mainCheckout: mainCheckout, force: risk.requiresForce)

        let receipt = WorktreeRemovalReceipt(request: request, affectedAgentIDs: [])
        checkouts.forget(identity.checkoutPath)
        rebuildRows()
        onChange()
        return receipt
    }

    private func beforeEndingWorktree<T>(_ read: () async throws -> T) async throws -> T {
        do {
            return try await read()
        } catch let error as TransportError where error.isRetryable && error != .cancelled {
            throw WorktreeRemovalError.connectionFailedBeforeEnding
        }
    }

    private func hasLiveTerminals(inCheckout checkoutPath: String, workspaceID: String) -> Bool {
        guard let inventory else { return true }
        let normalized = checkoutPath.hasSuffix("/") ? String(checkoutPath.dropLast()) : checkoutPath
        let prefix = normalized + "/"
        for session in inventory.sessions {
            if session.id == workspaceID, !session.terminals.isEmpty {
                return true
            }
            if let directory = session.launchDirectory,
                directory == normalized || directory.hasPrefix(prefix),
                !session.terminals.isEmpty
            {
                return true
            }
            for terminal in session.terminals {
                if let directory = terminal.details.directory,
                    directory == normalized || directory.hasPrefix(prefix)
                {
                    return true
                }
            }
        }
        return false
    }

    private var unansweredCheckouts: [String] {
        guard supportsProjectOperations, let inventory else { return [] }
        return checkouts.unansweredDirectories(in: inventory)
    }

    private func forgetLeads() {
        leadTask?.cancel()
        leadTask = nil
        leadRefresh &+= 1
        leadEnvironment.forgetAll()
    }

    private func refreshLeadReads(in inventory: RexInventory) {
        guard supportsProjectOperations, leadTask == nil else { return }
        let candidates = RexLeadEnvironment.candidates(
            in: inventory, agentPaneIDs: Set(agentsByPane.keys),
            excludingSessions: Set(RexLeadMarker.leads(in: inventory).keys))
        guard !leadEnvironment.pending(candidates, now: sendClock.now()).isEmpty else { return }
        leadRefresh &+= 1
        let generation = leadRefresh
        let session = session
        leadTask = Task { [weak self] in
            await self?.readLeads(generation: generation) { request in
                try await Self.reads(session).readProcesses(request)
            }
        }
    }

    private func readLeads(
        generation: Int,
        read: @Sendable (HostProcessReader.Request) async throws -> [String: HostProcessReader.Facts]
    ) async {
        defer {
            if generation == leadRefresh { leadTask = nil }
        }
        var noted = false
        while !Task.isCancelled, !hasEnded, generation == leadRefresh, let inventory {
            let candidates = RexLeadEnvironment.candidates(
                in: inventory, agentPaneIDs: Set(agentsByPane.keys),
                excludingSessions: Set(RexLeadMarker.leads(in: inventory).keys))
            let asked = leadEnvironment.pending(candidates, now: sendClock.now())
            guard !asked.isEmpty else { break }
            let request = HostProcessReader.Request(
                pids: asked.map { String($0.processID) }, valuesOf: [RexLeadEnvironment.variableName])
            let facts = try? await read(request)
            guard !Task.isCancelled, !hasEnded, generation == leadRefresh else { return }
            let failed = leadEnvironment.record(asked, facts: facts, now: sendClock.now())
            noted = true
            if failed { break }
        }
        guard !hasEnded, generation == leadRefresh else { return }
        leadTask = nil
        if noted, rebuildRows() {
            onChange()
        }
    }

    private func refreshMissingCheckouts() {
        guard checkoutTask == nil, !unansweredCheckouts.isEmpty else { return }
        checkoutTask = Task { [weak self] in await self?.fetchCheckouts() }
    }

    private func fetchCheckouts() async {
        let projects = try? await projectConnection().1
        while !Task.isCancelled, !hasEnded, let projects {
            let batch = Array(unansweredCheckouts.prefix(GitProbe.checkoutRootsPerCall))
            guard !batch.isEmpty,
                let answers = try? await gitGate.run({ try await projects.checkouts(for: batch) }),
                !Task.isCancelled
            else { break }
            checkouts.note(answers, for: batch)
            rebuildRows()
        }
        guard !Task.isCancelled, !hasEnded else { return }
        checkoutTask = nil
        onChange()
    }

    /// Done is per device, as `setAgentShown` reads it: nothing to tell the
    /// server.
    package func focusAgent(_: String) async throws {}
    /// A Rex Agent name is its block label. A later program in the same block
    /// must not receive an edit prepared while another foreground was listed.
    package func renameBlockAction(for paneID: String) -> ((String?) async throws -> Void)? {
        guard let server, kernel != nil, let address = RexPaneAddress(paneID: paneID),
            let listed = listedDetails(at: address), let pid = listed.processID,
            let kind = RexAgentRule.agentKind(in: listed) else { return nil }
        return { [self] name in
            guard self.server == server,
                let current = self.listedDetails(at: address) else { throw TransportError.rexServerGone }
            let fresh = try await self.detailsWithCurrentForeground(at: address, listed: current, server: server)
            guard fresh.processID == pid, fresh.program == listed.program,
                RexAgentRule.agentKind(in: fresh) == kind else { throw TransportError.rexServerGone }
            try await self.session.withConnection { connection in
                guard connection.server == server else { throw TransportError.rexServerGone }
                _ = try await connection.control.call("session.set_block_label", payload: JSONValue.object([
                    "session_id": .string(address.sessionID), "block_id": .string(address.blockID),
                    "label": .string(name ?? ""),
                ]))
                let target = JSONValue.object(["session_id": .string(address.sessionID)])
                let list = try await connection.control.call("session.list_blocks", payload: target).result(JSONValue.self)
                guard let block = RexInventoryWire.blocks(list)?.first(where: { $0.facts.id == address.blockID }),
                    name.map({ $0 == block.facts.label }) ?? (block.facts.customLabel == nil)
                else { throw TransportError.rexAnswerUnreadable(String(localized: "Rex did not confirm the new block name. Check the terminal before renaming it again.")) }
            }
            // Detached blocks receive no label event on preview.25.
            await self.refreshTerminalInventory()
        }
    }

    package func renameAgent(_ paneID: String, name: String?) async throws {
        guard let rename = renameBlockAction(for: paneID) else { throw Self.unavailable }
        try await rename(name)
    }

    package func renameTab(_ tabID: String, label: String) async throws {
        guard let server, kernel != nil,
            let owningSession = inventory?.sessions.first(where: { session in
                tabID != RexOrganization.detachedTabID(ofSession: session.id)
                    && session.windows.contains(where: { $0.id == tabID })
            })
        else { throw Self.unavailable }
        try await session.setWindowLabel(
            sessionID: owningSession.id, windowID: tabID, label: label, keepingTo: server)
    }

    package func renameWorkspace(_ workspaceID: String, label: String) async throws {
        guard let server, kernel != nil, inventory?.sessions.contains(where: { $0.id == workspaceID }) == true
        else { throw Self.unavailable }
        try await session.withConnection { connection in
            guard connection.server == server else { throw TransportError.rexServerGone }
            let target = JSONValue.object(["session_id": .string(workspaceID)])
            let view = try await connection.control.call("session.view", payload: target).result(JSONValue.self)
            guard view["session_id"]?.stringValue == workspaceID else { throw TransportError.rexServerGone }
            _ = try await connection.control.call("session.set_label", payload: JSONValue.object([
                "session_id": .string(workspaceID), "label": .string(label),
            ]))
            let renamed = try await connection.control.call("session.view", payload: target).result(JSONValue.self)
            guard renamed["session_id"]?.stringValue == workspaceID,
                renamed["label"]?.stringValue == label.trimmingCharacters(in: .whitespacesAndNewlines) else {
                throw TransportError.rexAnswerUnreadable(String(localized: "Rex did not confirm the new Workspace name. Check the Workspace before renaming it again."))
            }
        }
    }

    // MARK: One Agent

    package func agentInfo(paneID _: String) async throws -> Agent { throw Self.unavailable }
    package func processInfo(paneID _: String) async throws -> PaneProcessInfo { throw Self.unavailable }
    package func promptAgent(_: AgentPromptParams) async throws -> Agent { throw Self.unavailable }

    package func titleRenameSessionToken(paneID: String) -> String? {
        titleRenameTokens[paneID]
    }

    package func titleRenameAgentInfo(paneID: String) async throws -> Agent {
        guard status == .connected, !isAwaitingSnapshot, departedAgentsByPane[paneID] == nil,
            let activeServer = server,
            let address = RexPaneAddress(paneID: paneID),
            let listed = listedDetails(at: address)
        else {
            throw TransportError.rexServerGone
        }
        let payload = JSONValue.object([
            "session_id": .string(address.sessionID),
            "block_id": .string(address.blockID),
        ])
        let deadline = chatReadDeadline
        let (processAnswer, statusAnswer, titleAnswer) = try await session.withConnection { connection in
            guard connection.server == activeServer else { throw TransportError.rexServerGone }
            async let processReply = connection.control.call(
                RexInventoryWire.terminalMethod("process"), payload: payload, waiting: deadline
            ).result(JSONValue.self)
            async let statusReply = connection.control.call(
                RexInventoryWire.terminalMethod("program_status"), payload: payload, waiting: deadline
            ).result(JSONValue.self)
            async let titleReply = connection.control.call(
                RexInventoryWire.terminalMethod("title"), payload: payload, waiting: deadline
            ).result(JSONValue.self)
            return (
                try await processReply,
                try? await statusReply,
                try? await titleReply
            )
        }
        guard server == activeServer, listedDetails(at: address) != nil else {
            throw TransportError.rexServerGone
        }
        var details = listed
        details.noteForeground(RexInventoryWire.process(processAnswer))
        if let statusAnswer {
            details.status = RexInventoryWire.rootStatus(statusAnswer)
        }
        if let titleAnswer {
            details.title = RexInventoryWire.title(titleAnswer)
        }
        guard let kind = RexAgentRule.agentKind(in: details),
            let pid = details.processID
        else {
            throw AgentTitleRenameError(
                message: String(localized: "The Agent is no longer running in this Terminal."),
                confirmedFailure: true)
        }
        var agentStatus = RexAgentRule.status(of: details, heldBy: kind)
        if agentStatus == .idle, doneTerminals.contains(paneID) {
            agentStatus = .done
        }
        let pick = memory.rexChatPicks(for: host.id)[paneID]?.label ?? ""
        titleRenameTokens[paneID] = "rex:\(activeServer.instanceID):\(pid):\(kind):\(pick)"
        let terminalTitle = Agent.programTitle(details.title)
        let stripped = terminalTitle.map(TerminalTitleGlyphs.strip).flatMap { $0.isEmpty ? nil : $0 }
        let listedAgent = agentsByPane[paneID]?.agent
        let tabID = listedAgent?.tabID ?? terminalsByPane[paneID]?.tabID ?? ""
        return Agent(
            terminalID: paneID,
            kind: kind,
            title: stripped ?? "",
            status: agentStatus,
            workspaceID: address.sessionID,
            tabID: tabID,
            paneID: paneID,
            cwd: details.directory ?? "",
            revision: 0,
            name: listedAgent?.name,
            terminalTitle: terminalTitle,
            terminalTitleStripped: stripped,
            foregroundCwd: details.directory)
    }

    package func titleRenamePrompt(_ text: String, paneID: String) async throws {
        guard let address = RexPaneAddress(paneID: paneID) else { throw Self.unavailable }
        let corePin = TerminalCorePin(joined: inventoryCore)
        let sender = RexComposerSend(
            address: address,
            projection: { [weak self] in self },
            corePin: corePin,
            clock: sendClock)
        let outcome = await sender.send(text, route: .terminal, attach: nil)
        if let error = AgentTitleRenameError.fromCheckedSend(outcome) {
            throw error
        }
    }

    // MARK: Chat's typing (ADR 0055)

    /// The screen on the control link, decoded only where its shape is known.
    package func readAgentScreen(_ paneID: String) async throws -> ANSIScreen {
        try await chatTyping(at: paneID).readScreen()
    }

    package func readTerminalScreen(_ paneID: String) async throws -> ANSIScreen {
        guard let address = RexPaneAddress(paneID: paneID) else { throw Self.unavailable }
        do {
            let requests = try await blockRequests(at: address, keepingTo: TerminalCorePin(joined: inventoryCore))
            return try await RexChatScreen.read(on: requests).screen
        } catch is RexScreenProblem {
            throw TransportError.rexScreenUnreadable
        } catch let error as RexControlError {
            throw TransportError(rexControl: error)
        }
    }

    /// Keys checked against the Agent holding the terminal, on the control link.
    package func sendAgentKeys(_ keys: [String], to paneID: String) async throws {
        try await chatTyping(at: paneID).press(keys)
    }

    package func pasteIntoAgent(_ text: String, paneID: String) async throws {
        try await chatTyping(at: paneID).paste(text)
    }

    /// Checked Composer Send on the control link, from the terminal or from
    /// Chat. Stop has no checked way of its own: Chat's Stop presses its plan's
    /// keys through `sendAgentKeys`, as on a herdr-core Host, and the terminal
    /// Composer's Stop presses Esc the same way. `live` follows a projection
    /// replaced after the Composer was opened.
    package func checkedComposerSend(
        for paneID: String,
        keepingTo corePin: TerminalCorePin,
        live: @escaping @MainActor () -> (any ConsoleHostProjection)?
    ) -> (any CheckedComposerSend)? {
        guard let address = RexPaneAddress(paneID: paneID) else { return nil }
        return RexComposerSend(
            address: address, projection: { live() as? RexConsoleProjection }, corePin: corePin, clock: sendClock)
    }

    /// The terminal Composer's Stop: one Esc, checked as Chat's keys are, so it
    /// reaches only the Agent that leads the foreground, in the block's lane on
    /// the control link. An unlisted block is a shell the Agent left, which
    /// must not take the Agent's stop key; Grok Build keeps Send, as anywhere.
    /// `live` follows a projection replaced after the Composer was opened.
    package func checkedTerminalStop(
        for paneID: String,
        keepingTo corePin: TerminalCorePin,
        live: @escaping @MainActor () -> (any ConsoleHostProjection)?
    ) -> TerminalStopOffer? {
        guard let listed = agentsByPane[paneID] else { return .keepSend }
        let stop = AgentComposerInterrupt.terminal(forAgentKind: listed.agent.kind) {
            guard let projection = live() as? RexConsoleProjection, projection.admits(corePin) else {
                return .failed(TransportError.rexServerGone.presentation.message)
            }
            do {
                try await projection.chatTyping(at: paneID).press(["esc"], pickCheck: .skipped)
                return .sent
            } catch let refusal as RexChatTyping.Refusal {
                return .failed(refusal.message)
            } catch {
                return .failed(ChatStopPlan.unreachableMessage)
            }
        }
        return stop.map(TerminalStopOffer.interrupt) ?? .keepSend
    }

    /// Chat's Stop verifies the bound turn inside the block's input lane.
    /// Rex's own records can establish a working foreground, while a process
    /// can hold several conversations or start a new turn under the same PID.
    package func checkedChatStop(
        for paneID: String, program: ChatProgram, keepingTo corePin: TerminalCorePin,
        agentKeys: ChatAgentKeysStore? = nil, followThrough: (@MainActor () -> ChatStopFollowThrough?)? = nil,
        confirmTarget: ChatStopVerification? = nil, live: @escaping @MainActor () -> (any ConsoleHostProjection)?
    ) -> AgentComposerInterrupt? {
        let plan = ChatStopPlan.standard(for: program)
        let address = RexPaneAddress(paneID: paneID)
        let listed = address.flatMap { listedDetails(at: $0) }
        let report = listed.flatMap { RexAgentRule.report(of: $0, heldBy: program.rawValue) }
        let perform: @MainActor () async -> AgentInterruptOutcome = { [weak self] in
            guard let self, let projection = live() as? RexConsoleProjection, projection === self,
                  self.admits(corePin), let pid = listed?.processID, let report,
                  HerdrCoreAgentRule.agentStatus(report.state) == .working, let confirmTarget
            else { return .failed(ChatStopPlan.changedDroidTurn) }
            do {
                let typing = try self.chatTyping(at: paneID)
                try await typing.press(plan.keys, pickCheck: .skipped, confirming: { requests, holder in
                    guard holder.pid == pid, holder.kind == program.rawValue, await confirmTarget(),
                          let active = RexInventoryWire.rootStatus(try await requests.read(.programStatus)),
                          active.isSameProgram(as: report), HerdrCoreAgentRule.agentStatus(active.state) == .working
                    else { throw RexChatTyping.Refusal(message: ChatStopPlan.changedDroidTurn) }
                    if let guardScreen = plan.screenGuard {
                        let screen = try await RexChatScreen.read(on: requests).screen
                        if case .refuse(let reason) = guardScreen(.init(screen: screen, activity: .working)) {
                            throw RexChatTyping.Refusal(message: reason)
                        }
                    }
                })
                return .sent
            } catch let refusal as RexChatTyping.Refusal {
                return .failed(refusal.message)
            } catch TransportError.coreMutationOutcomeUnknown {
                return .failed(TransportError.coreMutationOutcomeUnknown.presentation.message)
            } catch {
                return .failed(ChatStopPlan.unreachableMessage)
            }
        }
        return AgentComposerInterrupt(wait: plan.wait, accessibilityHint: plan.accessibilityHint) {
            let after = followThrough?()
            let outcome = if let agentKeys { await agentKeys.inOrder(perform) } else { await perform() }
            guard outcome == .sent, let after else { return outcome }
            let left = if let agentKeys { await agentKeys.afterQueued(after) } else { await after() }
            return left.map(AgentInterruptOutcome.sentLeavingWork) ?? .sent
        }
    }

    /// Keyboard controls have no transcript of their own.
    package func admitsPickedChatInput(at address: RexPaneAddress, heldBy holder: RexAgentHolder) async -> Bool {
        guard let pick = memory.rexChatPicks(for: host.id)[address.paneID] else { return true }
        guard holdsChatPickForeground(at: address, heldBy: holder), let program = ChatProgram(rawValue: holder.kind),
              let expected = HerdrCoreSessionHint(label: pick.label)
        else { return false }
        let id: String
        switch try? await checkChatSession(paneID: address.paneID, program: program) {
        case .bound(let bound, _, _)?, .picked(let bound, _)?: id = bound
        default: return false
        }
        return ConversationReference(program: program, sessionID: id).namesSameSession(as:
            ConversationReference(program: program, sessionID: expected.session))
    }

    package func holdsChatPickForeground(at address: RexPaneAddress, heldBy holder: RexAgentHolder) -> Bool {
        guard let pick = memory.rexChatPicks(for: host.id)[address.paneID] else { return true }
        return ChatProgram(rawValue: holder.kind) != nil && holder.pid == pick.foregroundPID
            && HerdrCoreSessionHint(label: pick.label) != nil
    }

    /// Chat's checked typing for this Pane; nil for an id that names no block.
    package func checkedChatTyping(at paneID: String) -> (any CheckedChatTyping)? {
        try? chatTyping(at: paneID)
    }

    package func chatTyping(at paneID: String) throws -> RexChatTyping {
        if let typing = chatTypings[paneID] { return typing }
        guard let address = RexPaneAddress(paneID: paneID) else { throw Self.unavailable }
        let typing = RexChatTyping(address: address, projection: self)
        chatTypings[paneID] = typing
        return typing
    }

    /// Whether what keeps to `pin` still means this inventory's terminals.
    package func admits(_ pin: TerminalCorePin) -> Bool {
        inventoryCore.map(pin.admits) ?? true
    }

    /// Chat's requests to the block at `address`, on the server `pin` keeps
    /// to: no other server's block gets them, nor one on a later connection.
    /// Throws `TransportError.rexServerGone` for another server, and what the
    /// session throws while no connection is up.
    package func blockRequests(at address: RexPaneAddress, keepingTo pin: TerminalCorePin) async throws -> RexBlockRequests {
        guard admits(pin) else { throw TransportError.rexServerGone }
        let requests = try await session.blockRequests(at: address, readDeadline: chatReadDeadline)
        guard pin.admits(requests.server.coreID) else { throw TransportError.rexServerGone }
        return requests
    }

    /// The Agent Status of `holder`'s Agent: the record the inventory holds,
    /// read against the foreground just read rather than the listed one.
    package func agentStatus(at address: RexPaneAddress, heldBy holder: RexAgentHolder) -> AgentStatus {
        var details = listedDetails(at: address) ?? RexTerminalDetails()
        details.noteForeground(holder.process)
        return RexAgentRule.status(of: details, heldBy: holder.kind)
    }

    // MARK: The live connection

    /// Opens a Rex terminal (ADRs 0051 to 0053): its session is attached,
    /// the block's size is taken for a view that shows it, its block's
    /// stream paints the view and follows its output, the view's grid is
    /// asked for, and the view's input goes out from the first paint. A block
    /// that closed, a program that exited and another server end the
    /// terminal; a connection that went or was replaced reattaches, and the
    /// next attach paints afresh. Input that may have reached the program
    /// unanswered ends it as a failed input write.
    package func terminalRunner() -> TerminalSessionRunner {
        let session = session
        return { request, handler in
            guard let address = RexPaneAddress(paneID: request.target.identifier) else {
                throw TerminalProgramEnd.finished
            }
            do {
                try await session.withTerminal(address) { connection in
                    guard await handler.admitsCore(connection.server.coreID) else {
                        throw TerminalProgramEnd.finished
                    }
                    await handler.transportDidBecomeReady(connection.generation)
                    try await connection.attachSession()
                    let fitting = await handler.takesSizeOnOpen()
                    let terminal = await RexTerminalAttach.session(
                        on: connection, columns: request.cols, rows: request.rows, fitting: fitting)
                    try await handler.runEndingSession(terminal)
                }
            } catch let ending as RexTerminalEnding {
                switch ending {
                case .finished, .serverGone: throw TerminalProgramEnd.finished
                case .connectionReset: throw TransportError.cancelled
                case .outputUnavailable: throw TransportError.rexTerminalOutputUnavailable
                case .historyTooLong: throw TransportError.rexTerminalHistoryTooLong
                case .inputFailed:
                    // As the other Server Kinds say an input write failed.
                    throw TransportError.channelFailed(detail: String(localized: "attach input failed"))
                }
            }
        }
    }
    // MARK: Staging what the user attaches (ADR 0056)

    /// Stages the image over the Host's SSH connection (`RexHostStaging`), as
    /// a tmux Host stages one, for the Agent on the server `corePin` keeps
    /// to. The path goes into the draft; Send types it with the message.
    package func imageStager(beside _: String, keepingTo corePin: TerminalCorePin) -> ImageStager {
        { image, reporter in
            let staging = try await self.staging(keepingTo: corePin)
            return try await staging.stageImage(image) { await reporter.report($0) }
        }
    }

    package func fileStager(beside _: String, keepingTo corePin: TerminalCorePin) -> FileStager {
        { file, reporter in
            let staging = try await self.staging(keepingTo: corePin)
            return try await staging.stageFile(file) { await reporter.report($0) }
        }
    }

    /// Says `rexServerGone` in its own words: an upload begun for an Agent of
    /// a server that is gone stages nothing.
    package var stagingSaysTransportFailures: Bool { true }

    /// The live connection's staging, while its server is the one `pin`
    /// keeps to; another server throws `TransportError.rexServerGone`
    /// before anything is staged, as Chat's block requests do. What the
    /// session throws while no server answers passes through.
    private func staging(keepingTo pin: TerminalCorePin) async throws -> any RexHostStaging {
        guard admits(pin) else { throw TransportError.rexServerGone }
        let (staging, core) = try await session.withConnection { ($0.transport.staging, $0.server.coreID) }
        guard admits(pin), pin.admits(core) else { throw TransportError.rexServerGone }
        return staging
    }

    // MARK: Heeler's extension, when Chat offers it (ADR 0056)

    /// The folder the Pi or Oh My Pi in this terminal loads its extensions
    /// from, by that process's own environment: one bounded process read,
    /// and nothing written.
    package func chatExtensionFolder(paneID: String) async throws -> String {
        guard !isAwaitingSnapshot, inventory != nil else { throw TransportError.cancelled }
        guard let address = RexPaneAddress(paneID: paneID), let listed = listedDetails(at: address),
            let activeServer = server
        else { throw Self.extensionFolderUnknown }
        let details = try await detailsWithCurrentForeground(at: address, listed: listed, server: activeServer)
        guard let program = RexAgentRule.agentKind(in: details).flatMap(ChatProgram.init(rawValue:)),
            program.namesItsSessionThroughHeelersExtension,
            let folder = try await chatBinder(at: address, details: details, program: program, server: activeServer)
                .piFamilyExtensionFolder(of: chatRecord(at: address, details: details))
        else { throw Self.extensionFolderUnknown }
        return folder
    }

    /// Writes Heeler's extension into `folder` over the Host's SSH connection
    /// (`RexHostExtensionPlacing`), for the Agent on the server `corePin`
    /// keeps to, then has its Chat look again. Another server throws
    /// `TransportError.rexServerGone` before anything is written.
    package func configureDroidChatHook(_ action: DroidChatHook.Action, keepingTo pin: TerminalCorePin?) async throws {
        let (placing, core) = try await session.withConnection { ($0.transport.extensionPlacing, $0.server.coreID) }
        if let pin { guard admits(pin), pin.admits(core) else { throw TransportError.rexServerGone } }
        _ = try await placing.prepareDroidChatHook(action)
    }

    package func placeChatExtension(_ contents: Data, inFolder folder: String, keepingTo pin: TerminalCorePin?) async throws {
        if let pin { guard admits(pin) else { throw TransportError.rexServerGone } }
        let (placing, core) = try await session.withConnection {
            ($0.transport.extensionPlacing, $0.server.coreID)
        }
        if let pin { guard admits(pin), pin.admits(core) else { throw TransportError.rexServerGone } }
        try await placing.placeHeelersExtension(contents, inFolder: folder)
        inventoryReplacements &+= 1
        onChange()
    }

    package func openCodeEditServices() async throws -> any HarnessConfigFileAccess {
        try await session.withConnection { $0.transport.extensionPlacing }
    }

    package func grokBuildEditFiles() async throws -> any HarnessConfigFileAccess {
        guard supportsProjectOperations else { throw Self.unavailable }
        return try await openCodeEditServices()
    }

    package func grokBuildProcessVariable(_ name: String, processID: Int) async -> HostProcessReader.Variable {
        let key = String(processID)
        let request = HostProcessReader.Request(pids: [key], valuesOf: [name])
        guard let facts = try? await Self.reads(session).readProcesses(request) else { return .unavailable }
        return facts[key]?.variables[name] ?? .unavailable
    }

    package func grokBuildEditContext(process: Int) async throws -> (grokHome: String?, home: String) {
        guard supportsProjectOperations else { throw Self.unavailable }
        guard process > 0 else { throw HarnessConfigEditError.agentEnvironmentUnavailable }
        let grokHome: String?
        switch await grokBuildProcessVariable("GROK_HOME", processID: process) {
        case .value(let value): grokHome = value
        case .unset: grokHome = nil
        case .unavailable: throw HarnessConfigEditError.agentEnvironmentUnavailable
        }
        let home = try await Self.reads(session).hostHomeDirectory()
        return (grokHome: grokHome, home: home)
    }

    package func openCodeEditContext(paneID: String) async throws -> (version: String?, home: String, xdgConfigHome: String?) {
        guard !isAwaitingSnapshot, inventory != nil,
            let address = RexPaneAddress(paneID: paneID), let listed = listedDetails(at: address),
            let activeServer = server
        else { throw HarnessConfigEditError.agentEnvironmentUnavailable }
        let details = try await detailsWithCurrentForeground(at: address, listed: listed, server: activeServer)
        let record = chatRecord(at: address, details: details)
        let binder = chatBinder(at: address, details: details, program: .opencode, server: activeServer)
        let onWindows = binder.isOnWindows
        let ask = HerdrCoreSessionBinder.ProcessAsk(
            values: onWindows ? ["HOME", "XDG_CONFIG_HOME"] : ["PATH", "HOME", "XDG_CONFIG_HOME"])
        guard let tree = try await binder.readTerminalProcesses(of: record, ask: ask),
            let pid = binder.agentProcess(in: tree), let processID = Int(pid), let facts = tree.facts[pid],
            server == activeServer
        else { throw HarnessConfigEditError.agentEnvironmentUnavailable }
        let path: String?
        switch facts.variables["PATH"] {
        case .value(let value): path = value
        case .unset: path = nil
        case nil where onWindows: path = nil
        case .unavailable, nil: throw HarnessConfigEditError.agentEnvironmentUnavailable
        }
        let home: String
        switch facts.variables["HOME"] {
        case .value(let value): home = value
        case .unset: home = try await Self.reads(session).hostHomeDirectory()
        case .unavailable, nil: throw HarnessConfigEditError.agentEnvironmentUnavailable
        }
        let xdgConfigHome: String?
        switch facts.variables["XDG_CONFIG_HOME"] {
        case .value(let value): xdgConfigHome = value
        case .unset: xdgConfigHome = nil
        case .unavailable, nil: throw HarnessConfigEditError.agentEnvironmentUnavailable
        }
        let program = OpenCodePluginEdit.program(running: [details.argv0 ?? details.program ?? SupportedAgentKind.opencode.executable])
        let nonce = HostProcessReader.makeNonce()
        let script = HerdrCoreShellLaunch.versionScript(
            program: program, path: path, directory: details.directory, nonce: nonce)
        let result = try await session.withConnection { link in
            guard link.server == activeServer else { throw TransportError.rexServerGone }
            if onWindows {
                return try await link.transport.extensionPlacing.runOpenCodeVersionCommand(
                    HerdrCoreShellLaunch.windowsVersionCommand(processID: processID, nonce: nonce))
            }
            return try await link.transport.extensionPlacing.runOpenCodeVersionScript(script)
        }
        guard let found = try? HerdrCoreShellLaunch.parseDiscovery(stdout: result.stdout, nonce: nonce) else {
            throw TransportError.malformedResponse(
                String(localized: "The Host's shell did not finish reading OpenCode's version."))
        }
        return (version: found.version, home: home, xdgConfigHome: xdgConfigHome)
    }

    private nonisolated static var extensionFolderUnknown: TransportError {
        .hostFeatureUnavailable(feature: String(localized: "Heeler's extension for this Agent"))
    }

    // MARK: The Host's files, on the same SSH connection

    /// Chat's reads of the Host, on the connection the server's links use:
    /// `RexHostReads`, which writes nothing.
    private nonisolated static func reads(_ session: RexHostSession) async throws -> any RexHostReads {
        try await session.withConnection { $0.transport.reads }
    }

    package func sessionFileReader() -> SessionFileReader {
        let session = session
        return { range in try await Self.reads(session).readFileSlice(Self.sftpFileRange(range)) }
    }

    package func modelContextWindowResolver() -> ModelContextWindowResolver { { _ in nil } }

    /// Chat's file reads. With no Host Helper there is no Usage account file,
    /// so the Default Account's directories are the only ones.
    package func chatHostFiles() -> ChatHostFiles {
        let session = session
        var files = ChatHostFiles(
            status: { path in
                try await Self.reads(session).fileStatus(atPath: RemoteFilePath.windowsForSFTP(path))
            },
            list: { request in
                try await Self.reads(session).listFiles(Self.sftpListingRequest(request))
            },
            read: { range in
                try await Self.reads(session).readHostFileRange(Self.sftpFileRange(range))
            },
            home: { RemoteFilePath.windowsForSFTP(try await Self.reads(session).hostHomeDirectory()) },
            queryDevin: { try await Self.reads(session).queryDevin($0) },
            queryOpenCode: { try await Self.reads(session).queryOpenCode($0) },
            queryGrokStore: { try await Self.reads(session).queryGrokStore($0) },
            accountDirectories: { kind in
                let (helperHost, socket) = try await session.withConnection {
                    ($0.transport.hostHelperHost, $0.transport.socket)
                }
                guard let helperHost else { return [] }
                let data = try await HostHelperFiles(host: helperHost, rexSocket: socket).readUsageAccountFile()
                return try UsageAccountFile.decode(data).directories(for: kind)
            })
        files.scanConversations = { request in
            try await Self.reads(session).scanConversations(request)
        }
        files.skimTranscript = { request in
            guard request.path.hasPrefix("/") else { throw TransportError.hostFeatureUnavailable(feature: String(localized: "Chat")) }
            return try await Self.reads(session).skimTranscript(request)
        }
        files.scanSwarm = { request in
            guard request.hasOnlyAbsolutePaths else {
                throw TransportError.hostFeatureUnavailable(feature: String(localized: "Chat"))
            }
            return try await Self.reads(session).scanSwarm(request)
        }
        files.readHeadAndTail = { path, headBytes, tailBytes, expectedSize in
            try await Self.reads(session).readHostFileHeadAndTailResult(
                path: RemoteFilePath.windowsForSFTP(path),
                headBytes: headBytes,
                tailBytes: tailBytes,
                expectedSize: expectedSize)
        }
        return files
    }

    private nonisolated static func sftpListingRequest(
        _ request: RemoteFileListingRequest
    ) -> RemoteFileListingRequest {
        let directory = RemoteFilePath.windowsForSFTP(request.directory)
        guard directory != request.directory else { return request }
        return RemoteFileListingRequest(
            directory: directory,
            kinds: request.kinds,
            namePrefix: request.namePrefix,
            nameSuffixes: request.nameSuffixes,
            nameContains: request.nameContains,
            maximumEntries: request.maximumEntries,
            maximumScanned: request.maximumScanned)
    }

    private nonisolated static func sftpFileRange(_ range: RemoteFileRange) -> RemoteFileRange {
        let path = RemoteFilePath.windowsForSFTP(range.path)
        guard path != range.path else { return range }
        return RemoteFileRange(
            path: path, offset: range.offset, maxBytes: range.maxBytes,
            bytesInFlight: range.bytesInFlight, skipFileSize: range.skipFileSize)
    }

    /// New Terminal starts in the account's home directory and browses with
    /// these, on the connection the server's links use.
    package var knownHomeDirectory: String? { inventory?.sessions.lazy.compactMap(\.home).first }

    package func remoteHomeDirectory() async throws -> String {
        try await session.withConnection { $0.transport.browsing }.remoteHomeDirectory()
    }

    package func listRemoteDirectories(at path: String) async throws -> RemoteDirectoryListing {
        try await session.withConnection { $0.transport.browsing }.listDirectories(at: path)
    }

    package func makeRemoteDirectory(at path: String) async throws {
        try await session.withConnection { $0.transport.browsing }
            .makeDirectories(at: RemoteFilePath.windowsForSFTP(path))
    }

    /// Chat reads the Host's files and processes through `RexHostReads`, an
    /// attachment is staged through `RexHostStaging`, and Heeler's extension
    /// goes where the user asks through `RexHostExtensionPlacing`, and the
    /// GitHub tab's gh and its checkout read run through `runGitHubScript`.
    package func withHostServices<Value: Sendable>(
        _: @escaping @Sendable (any HostServices) async throws -> Value
    ) async throws -> Value {
        throw Self.unavailable
    }

    package func readHostSystemMetrics() async throws -> HostSystemMetrics {
        guard let services = try await session.withConnection({ $0.transport.hostServices }) else {
            throw Self.unavailable
        }
        return try await services.readHostSystemMetrics()
    }

    /// The GitHub tab's gh runs, and its read of the Agents' checkouts, on
    /// the connection the server's links use (ADR 0065).
    package func runGitHubScript(_ script: Data, isMutation: Bool) async throws -> GitExecResult {
        let gitHub = try await session.withConnection { $0.transport.gitHub }
        return try await gitHub.runGitHubScript(script, isMutation: isMutation)
    }

    package func withNotificationTransport<Value: Sendable>(
        _: @escaping @Sendable (any Transport) async throws -> Value
    ) async throws -> Value {
        throw HeelerPluginUnavailableError.rex
    }
}

extension RexConsoleProjection: AmpChatProjection {
    /// Rex identifies the foreground process. Recheck the block after reading
    /// the process birth and configuration directory over SSH.
    package func ampPluginLocation(in pane: String) async throws -> AmpPluginLocation {
        guard kernel == HerdrCoreLocator.linuxKernel || kernel == HerdrCoreLocator.macOSKernel,
              !isAwaitingSnapshot, let address = RexPaneAddress(paneID: pane), let listed = listedDetails(at: address),
              let currentServer = server else { throw AmpChatProblem.unidentified }
        let before = try await detailsWithCurrentForeground(at: address, listed: listed, server: currentServer)
        guard RexAgentRule.agentKind(in: before) == ChatProgram.amp.rawValue, let pid = before.processID, pid > 0
        else { throw AmpChatProblem.unidentified }
        let key = String(pid)
        let facts = try await session.withConnection { link in
            guard link.server == currentServer else { throw TransportError.rexServerGone }
            return try await link.transport.reads.readProcesses(.init(pids: [key], readsStart: true, valuesOf: ["HOME", "XDG_CONFIG_HOME"]))
        }
        let after = try await detailsWithCurrentForeground(at: address, listed: listed, server: currentServer)
        guard after.processID == pid, RexAgentRule.agentKind(in: after) == ChatProgram.amp.rawValue, let fact = facts[key],
              let place = AmpPluginLocation(pid: pid, facts: fact, serverInstance: currentServer.instanceID)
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
        let result = try await session.withConnection { link in
            guard link.server.instanceID == place.serverInstance, let endpoint = link.transport.amp else {
                throw AmpChatProblem.changed
            }
            return try await operation(endpoint)
        }
        guard try await ampPluginLocation(in: pane) == place else { throw AmpChatProblem.changed }
        return result
    }
}

extension RexInventory {
    fileprivate var withStrippedTitles: RexInventory {
        var stripped = self
        for session in stripped.sessions.indices {
            for window in stripped.sessions[session].windows.indices {
                for terminal in stripped.sessions[session].windows[window].terminals.indices {
                    stripped.sessions[session].windows[window].terminals[terminal].details.stripTitle()
                }
            }
            for terminal in stripped.sessions[session].detached.indices {
                stripped.sessions[session].detached[terminal].details.stripTitle()
            }
        }
        return stripped
    }
}

extension RexTerminalDetails {
    fileprivate mutating func stripTitle() {
        title = title.map(TerminalTitleGlyphs.strip)
    }
}
