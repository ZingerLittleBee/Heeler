import Foundation
import Observation
import HeelerExtensionCore
import HeelerCore
import HeelerChatCore
import HeelerTransport
import Observation

enum HerdrCoreFreshTerminalContext {
    @TaskLocal static var record: HerdrCoreTerminalRecord?

    static func withRecord<T>(
        _ record: HerdrCoreTerminalRecord,
        isolation: isolated (any Actor)? = #isolation,
        _ operation: () async throws -> T
    ) async rethrows -> T {
        try await $record.withValue(record, operation: operation, isolation: isolation)
    }
}

/// What an event says of a Terminal's program.
package enum HerdrCoreProgramChange: Equatable, Sendable {
    /// A sample of its foreground; nil when the core can no longer name one.
    case sample(HerdrCoreForeground?)
    /// The program lost, finished or removed, or replaced by a new shell.
    case ended
}

@MainActor
@Observable
private final class HerdrCoreWorkspacePaths {
    var byID: [String: String] = [:]
}

/// A herdr-core Host's share of the Console (ADR 0032). It folds the Host
/// session's subscribe snapshots and deltas into the Console's models: a snapshot
/// or `missed` replaces the inventory wholesale, and deltas change one Terminal
/// in place without asking the core again. It reads the desktop app's document on
/// each snapshot and on each `doc` event, and never writes it, and it asks for
/// the checkout root of a directory that names an unnamed space once.
///
/// Actions a core Host does not offer yet are hidden by `HostCapabilities`. The
/// ones here that throw are for callers that went around it.
@MainActor
package final class HerdrCoreConsoleProjection: ConsoleHostProjection {
    package let host: Host
    package let session: HerdrCoreHostSession

    package private(set) var terminalsByPane: [String: ConsoleTerminal] = [:]
    package private(set) var agentsByPane: [String: ConsoleAgent] = [:]
    package private(set) var departedAgentsByPane: [String: ConsoleAgent] = [:]
    /// Agents that left the list while their program still held the Terminal, by
    /// address, with that program's pid. The core clears a Program Status just before
    /// it says the program was lost or finished, which a generic Agent cannot outlast.
    private var leavingAgentsByPane: [String: (agent: ConsoleAgent, pid: Int)] = [:]
    /// Each listed Agent's foreground pid, as of the last rebuild.
    private var listedAgentPIDs: [String: Int] = [:]
    /// Stays through `invalidateInventory`, for a detail open while the link
    /// recovers. A snapshot replaces it, from whichever core answers.
    package private(set) var lastKnownAgentsByPane: [String: ConsoleAgent] = [:]
    package private(set) var workspaces: [ConsoleWorkspace] = []
    package private(set) var status: EventsSessionStatus?
    /// See Standing Failure in `CONTEXT.md`.
    package private(set) var standingFailure: TransportError?
    package private(set) var latency: Duration?
    package private(set) var isCheckingConnection = false
    package private(set) var routeID: UUID?
    package private(set) var leakedEnvironmentNames: Set<String> = []
    /// As `HerdrCoreLocator.Location.kernel`: what a locator last found, this connection's once
    /// it has run. What a Host offers does not wait for a core to answer.
    package private(set) var kernel: String?
    package let usesProcessBoundChat = true
    /// Why each Agent reading Unknown does, by Terminal address.
    package private(set) var statusExplanations: [String: HerdrCoreStatusExplanation] = [:]
    package private(set) var transportGeneration: UInt64 = 0
    package private(set) var sidebarRevision: UInt64 = 0
    /// `.connected` precedes the subscribe snapshot, so an empty projection in
    /// this window means "unknown", not "no Terminals".
    package private(set) var isAwaitingSnapshot = true
    package var isAwaitingCheckouts: Bool { checkoutTask != nil || !queuedCheckouts.isEmpty }

    package let syncError: String? = nil
    /// What a removed Worktree's Agents show. An address is never reused, so no
    /// later row can inherit one.
    package private(set) var removedWorktreesByAgent: [ConsoleAgent.ID: WorktreeRemovalReceipt] = [:]
    package var terminalLabelKeys: [String] {
        Set(records.flatMap(\.labels.keys)).sorted()
    }

    private let memory: HerdrCoreHostMemory
    private let pins: PinnedAgentsStore
    private let rowLayouts: AgentRowLayoutStore?
    private var drawsRawTitles = false
    private let onWorkspaceIDsReset: @MainActor () -> Void
    private let onLatencyChange: (@MainActor @Sendable () -> Void)?
    private let onChange: @MainActor @Sendable () -> Void
    private var records: [HerdrCoreTerminalRecord] = []
    private var consumeTask: Task<Void, Never>?
    private var latencyTask: Task<Void, Never>?
    private var environmentTask: Task<Void, Never>?
    private var hasEnded = false
    private var shownAgents: Set<String> = []
    /// Events that may mean a Terminal's session changed, for Chat (ADR 0034).
    private var sessionEventCounts: [String: UInt64] = [:]
    /// Values of a Terminal's pick label a send guard dropped, for as long as the
    /// core may still hold them: the removal may not have reached it. Once the core
    /// reports anything else the value is forgotten, and that value arriving again
    /// is someone confirming it again (ADR 0034).
    private var droppedPicks: [String: Set<String>] = [:]
    /// Launch hints a send guard dropped, by Terminal. Each names one launch's
    /// session, so it is never adopted again on this core.
    private var droppedLaunchHints: [String: Set<String>] = [:]
    /// Each Terminal's pick label when the last inventory went, for a guard's verdict
    /// reached before the next one comes (ADR 0034).
    private var pickLabelsBetweenLinks: [String: String] = [:]
    private var inventoryReplacements: UInt64 = 0
    /// Leak checks that found a variable, which a Chat's reason depends on.
    private var leakAnswers: UInt64 = 0

    private let gitGate: GitExecGate
    private var document: HerdrCoreDesktopDocument?
    private var documentVersion: Int?
    private var documentRead: Task<Void, Never>?
    private var readsDocumentAgain = false
    /// A directory's Checkout. Its root is itself when it is in no checkout.
    private var checkouts: [String: HostCheckout] = [:]
    private var workspacesByID: [String: WorkspaceInfo] = [:]
    private let desktopWorkspacePaths = HerdrCoreWorkspacePaths()
    /// What a removal in progress on each Worktree began with: the Agents it
    /// ends. It stays after a failure, when its Workspace may have no Terminal
    /// left to be found by, so that trying again still can.
    private var worktreeRemovals: [WorktreeIdentity: Set<ConsoleAgent.ID>] = [:]
    private var worktreesBeingRemoved: Set<WorktreeIdentity> = []
    private var askedCheckouts: Set<String> = []
    private var queuedCheckouts: [String] = []
    private var checkoutTask: Task<Void, Never>?
    private var home: String?
    private var hasAskedHome = false
    /// Whether `records` is this link's inventory, not yet another's emptied one.
    private var hasInventory = false
    /// Moves with every event or snapshot that speaks of a foreground.
    private var foregroundChanges = 0
    /// Terminals waiting to hear what became of a program.
    private var programWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var programWatches:
        [UUID: (address: String, onChange: @MainActor (HerdrCoreProgramChange) -> Void)] = [:]
    /// OpenCode's own words from the last discovery, which decide its `-s`.
    private var openCodeVersion: String?
    /// Counts the looks for Agents in the order they start, and names the
    /// one whose version is held, so a look answered late never takes back
    /// what a later one found. A launch reads the version right after a form
    /// opens on a remembered list, with no look of its own in between.
    private var agentLooks: UInt64 = 0
    private var openCodeVersionLook: UInt64 = 0
    /// Whether Rename and applying a typed name are offered at all (ADR 0032).
    private let herdrAppRename: Bool
    private let chatTypingClock: BlockedCardClock
    /// Whether Send should treat the Host as native Windows, read when a step runs.
    private let isNativeWindows: @MainActor () -> Bool
    private let stopClock: BlockedCardClock
    private var chatTypings: [String: HerdrCoreChatTyping] = [:]
    private var titleRenameTokens: [String: String] = [:]
    /// What the last `herdr-app status` on this link said.
    private var isDesktopAppRunning = false
    private var hasCheckedDesktopApp = false
    private var needsDesktopAppRecheck = false
    private var desktopAppCheck: Task<Void, Never>?
    private var revalidationTask: Task<Void, Never>?
    private var revalidationID: UInt64 = 0
    /// Names typed for new Workspaces, by space, until the app adopts the space.
    private var typedSpaceNames: [String: String] = [:]
    /// Hears every seen mark of this Host when one changes, for its Host Helper.
    private let onSeenMarksChanged: @MainActor (String, [String: HerdrCoreTurnState.Mark]) -> Void

    package init(
        host: Host,
        session: HerdrCoreHostSession,
        memory: HerdrCoreHostMemory,
        pins: PinnedAgentsStore,
        rowLayouts: AgentRowLayoutStore? = nil,
        onWorkspaceIDsReset: @escaping @MainActor () -> Void = {},
        gitGate: GitExecGate,
        herdrAppRename: Bool,
        chatTypingClock: BlockedCardClock = .live,
        isNativeWindows: @escaping @MainActor () -> Bool,
        stopClock: BlockedCardClock = .live,
        onSeenMarksChanged: @escaping @MainActor (String, [String: HerdrCoreTurnState.Mark]) -> Void = { _, _ in },
        onLatencyChange: (@MainActor @Sendable () -> Void)? = nil,
        onChange: @escaping @MainActor @Sendable () -> Void
    ) {
        self.host = host
        self.session = session
        self.memory = memory
        kernel = memory.kernel(for: host.id)
        self.pins = pins
        self.rowLayouts = rowLayouts
        self.onWorkspaceIDsReset = onWorkspaceIDsReset
        self.gitGate = gitGate
        self.herdrAppRename = herdrAppRename
        self.chatTypingClock = chatTypingClock
        self.isNativeWindows = isNativeWindows
        self.stopClock = stopClock
        self.onSeenMarksChanged = onSeenMarksChanged
        self.onLatencyChange = onLatencyChange
        self.onChange = onChange
    }

    // MARK: Lifecycle

    package func start(isActive: Bool) {
        followRowLayout()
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
                    self.publish()
                }
            }
        }
        environmentTask = Task { [weak self, session] in
            for await _ in session.leakedEnvironmentUpdates {
                guard !Task.isCancelled, let self else { return }
                let names = session.currentLeakedEnvironment
                // Each Terminal's creation asks again, and the same answer
                // changes nothing a Chat checked with.
                guard names != self.leakedEnvironmentNames else { continue }
                self.leakedEnvironmentNames = names
                // A Chat that checked before this answer named the wrong fix.
                if !names.isEmpty { self.leakAnswers &+= 1 }
                self.publish()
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
            startRevalidation(timeout: Self.foregroundRevalidationTimeout)
        }
    }

    package func handleNetworkPathChange() async {
        switch status {
        case .connected:
            startRevalidation(timeout: HerdrCoreHostSession.networkChangeProbeTimeout, forceReplace: true)
        case .reconnecting, .connecting:
            beginNewActivation()
            await session.retry()
        default:
            break
        }
    }

    private func startRevalidation(timeout: Duration, forceReplace: Bool = false) {
        guard !hasEnded else { return }
        if revalidationTask != nil {
            guard forceReplace else { return }
            revalidationTask?.cancel()
            revalidationTask = nil
        }
        revalidationID &+= 1
        let id = revalidationID
        revalidationTask = Task { @MainActor [weak self, session] in
            await session.revalidate(timeout: timeout)
            guard let self, !Task.isCancelled, !self.hasEnded, self.revalidationID == id else { return }
            self.revalidationTask = nil
            if self.herdrAppRename, self.status == .connected, !self.shownAgents.isEmpty {
                Task { [weak self] in await self?.checkDesktopApp() }
            }
        }
    }

    package func suspend() async {
        revalidationTask?.cancel()
        revalidationTask = nil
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
        documentRead?.cancel()
        checkoutTask?.cancel()
        environmentTask?.cancel()
        desktopAppCheck?.cancel()
        revalidationTask?.cancel()
        consumeTask = nil
        latencyTask = nil
        environmentTask = nil
        revalidationTask = nil
        wakeProgramWaiters()
        Task { [session] in await session.end() }
    }

    private func beginNewActivation() {
        status = .connecting
        latency = nil
        isCheckingConnection = false
        routeID = nil
        leakedEnvironmentNames = []
        invalidateInventory()
        publish()
    }

    // MARK: Folding the session's updates

    #if DEBUG
    package func applyEventForTesting(_ event: HerdrCoreEvent) {
        handle(.event(event))
    }

    package func rebuildRowsForTesting() {
        rebuildRows()
    }
    #endif

    private func handle(_ update: HerdrCoreHostSessionUpdate) {
        guard !hasEnded else { return }
        isCheckingConnection = session.isCheckingConnection
        switch update {
        case .connectionHealthChanged:
            latency = session.currentLatency
            publish()
        case .status(let status):
            self.status = status
            latency = session.currentLatency
            routeID = session.currentRouteID
            leakedEnvironmentNames = session.currentLeakedEnvironment
            adoptKernel()
            switch status {
            case .failed(let failure):
                standingFailure = failure
            case .connected, .reconnecting:
                standingFailure = nil
            case .connecting, .suspended, .ended:
                break
            }
            if status != .connected { invalidateInventory() }
            publish()
        case .snapshot(let snapshot, let coreID):
            if let known = memory.coreID(for: host.id), known != coreID {
                pins.removePins(hostID: host.id)
                onWorkspaceIDsReset()
                lastKnownAgentsByPane = [:]
                shownAgents = []
                droppedPicks = [:]
                droppedLaunchHints = [:]
                chatTypings = [:]
            }
            memory.noteCore(coreID, for: host.id)
            replaceInventory(with: snapshot)
        case .event(let event):
            if case .labels(let terminal, let labels) = event {
                forgetDroppedPicks(at: terminal, except: labels[HerdrCoreSessionHint.pickLabel])
            }
            apply(event)
        }
    }

    /// What the attempt behind this status found, published with the status, so a
    /// Host it reached never reads as unknown in between.
    private func adoptKernel() {
        guard let found = session.currentKernel else { return }
        memory.noteKernel(found, for: host.id)
        kernel = found
    }

    private func invalidateInventory() {
        if !records.isEmpty {
            pickLabelsBetweenLinks = records.reduce(into: [:]) { held, record in
                held[record.address] = record.labels[HerdrCoreSessionHint.pickLabel]
            }
        }
        isAwaitingSnapshot = true
        hasInventory = false
        records = []
        terminalsByPane = [:]
        agentsByPane = [:]
        departedAgentsByPane = [:]
        leavingAgentsByPane = [:]
        listedAgentPIDs = [:]
        workspaces = []
        workspacesByID = [:]
        if !desktopWorkspacePaths.byID.isEmpty { desktopWorkspacePaths.byID = [:] }
        documentRead?.cancel()
        documentRead = nil
        readsDocumentAgain = false
        // What this link did not answer gets one more ask on the next.
        checkoutTask?.cancel()
        checkoutTask = nil
        queuedCheckouts = []
        askedCheckouts = Set(checkouts.keys)
        hasAskedHome = home != nil
        desktopAppCheck?.cancel()
        desktopAppCheck = nil
        revalidationTask?.cancel()
        revalidationTask = nil
        isDesktopAppRunning = false
        titleRenameTokens = [:]
    }

    private func replaceInventory(with snapshot: HerdrCoreSnapshot) {
        inventoryReplacements += 1
        memory.noteInventory(snapshot.terminals, for: host.id)
        pins.retainPins(hostID: host.id, paneIDs: Set(snapshot.terminals.map(\.address)))
        records = snapshot.terminals
        foregroundChanges &+= 1
        hasInventory = true
        for terminal in droppedPicks.keys {
            let held = terminalRecord(at: terminal)?.labels[HerdrCoreSessionHint.pickLabel]
            forgetDroppedPicks(at: terminal, except: held)
        }
        pickLabelsBetweenLinks = [:]
        let marksBefore = shownAgents.isEmpty ? [:] : seenMarks
        memory.updateTurnStates(for: host.id) { states in
            for record in records {
                let kind = HerdrCoreAgentRule.agent(in: record)?.kind
                let isShown = shownAgents.contains(record.address)
                var state = states[record.address] ?? HerdrCoreTurnState()
                state.noteSnapshot(
                    turn: record.turn, word: record.status?.normalizedState, kind: kind,
                    reported: record.reported)
                if kind == nil { state.noteNoAgent() }
                if isShown { state.markEndedTurnSeen() }
                states[record.address] = state
            }
        }
        if !shownAgents.isEmpty { reportSeenMarks(ifChangedFrom: marksBefore) }
        transportGeneration = max(transportGeneration, session.currentConnectionGeneration)
        sidebarRevision &+= 1
        if herdrAppRename, hasCheckedDesktopApp || !shownAgents.isEmpty {
            needsDesktopAppRecheck = true
        }
        readDocument()
        rebuildRows()
        publish()
        for watch in programWatches.values {
            let record = records.first { $0.address == watch.address }
            if let record, !record.hasFinished, !record.isRestarting {
                watch.onChange(.sample(record.foreground))
            } else {
                watch.onChange(.ended)
            }
        }
    }

    private func apply(_ event: HerdrCoreEvent) {
        var changedPane: String? = nil
        switch event {
        case .created(let record), .restarted(let record):
            memory.noteTerminal(record, for: host.id)
            if let index = records.firstIndex(where: { $0.address == record.address }) {
                records[index] = record
            } else {
                records.append(record)
            }
            noteTurns(of: record.address) { state, kind in
                if case .restarted = event { state.noteRestart(turn: record.turn) }
                state.noteSnapshot(
                    turn: record.turn, word: record.status?.normalizedState, kind: kind,
                    reported: record.reported)
            }
            sidebarRevision &+= 1
            if case .restarted = event { notifyProgramWatches(of: record.address, .ended) }
        case .size(let terminal, let columns, let rows):
            update(terminal) {
                $0.columns = columns
                $0.rows = rows
            }
            guard !isAwaitingSnapshot else { return }
            if var row = terminalsByPane[terminal],
                row.gridColumns != columns || row.gridRows != rows
            {
                row.gridColumns = columns
                row.gridRows = rows
                terminalsByPane[terminal] = row
                publish()
            }
            return
        case .title(let terminal, let title):
            guard let index = records.firstIndex(where: { $0.address == terminal }) else { return }
            let previousRecord = records[index]
            let previousAgent = HerdrCoreAgentRule.agent(in: previousRecord)
            let wasDone = memory.turnStates(for: host.id)[terminal]?.isDone == true
            records[index].title = title
            let nextAgent = HerdrCoreAgentRule.agent(in: records[index])
            noteTurns(of: terminal) { _, _ in }
            let isDone = memory.turnStates(for: host.id)[terminal]?.isDone == true
            if previousAgent != nextAgent || wasDone != isDone {
                rebuildRows()
                publish()
                return
            }
            guard !isAwaitingSnapshot else { return }
            if tabLabelCouldChange(for: terminal, from: previousRecord, to: records[index]) {
                rebuildRows()
                publish()
                return
            }
            if foldTitle(title, for: terminal) {
                publish()
            }
            return
        case .foreground(let terminal, let foreground):
            sessionEventCounts[terminal, default: 0] += 1
            foregroundChanges &+= 1
            update(terminal) { $0.noteForeground(foreground) }
            noteTurns(of: terminal) { _, _ in }
            notifyProgramWatches(of: terminal, .sample(foreground))
            changedPane = terminal
        case .status(let terminal, let status, let records, let reported):
            let currentRecord = self.records.first { $0.address == terminal }
            let previousState = currentRecord?.status?.normalizedState
            let nextState = status?.normalizedState
            let staysWithinActiveTurn =
                (previousState == "working" || previousState == "blocked")
                && (nextState == "working" || nextState == "blocked")
            if !staysWithinActiveTurn {
                sessionEventCounts[terminal, default: 0] += 1
            }
            let turn = currentRecord?.turn ?? 0
            update(terminal) {
                $0.status = status
                $0.records = records
                $0.reported = reported
            }
            noteTurns(of: terminal) { state, kind in
                state.noteStatus(word: nextState, turn: turn, kind: kind)
            }
            changedPane = terminal
        case .turn(let terminal, let turn, _):
            let currentState = self.records.first { $0.address == terminal }?.status?.normalizedState
            if currentState != "working" && currentState != "blocked" {
                sessionEventCounts[terminal, default: 0] += 1
            }
            update(terminal) { $0.turn = turn }
            noteTurns(of: terminal) { state, _ in state.noteTurn(turn) }
            changedPane = terminal
        case .labels(let terminal, let labels):
            // A plugin names a new conversation with no other event: OpenCode 1.x
            // reports no status at all. A choice made on another device has none either,
            // and a dropped pick reported again wants its removal to go again.
            let held = records.first { $0.address == terminal }?.labels
            let names = [HerdrCoreSessionHint.sessionLabel, HerdrCoreSessionHint.pickLabel]
            let holdsADroppedPick = labels[HerdrCoreSessionHint.pickLabel].map {
                droppedPicks[terminal]?.contains($0) == true
            }
            if names.contains(where: { held?[$0] != labels[$0] }) || holdsADroppedPick == true {
                sessionEventCounts[terminal, default: 0] += 1
            }
            update(terminal) { $0.labels = labels }
            sidebarRevision &+= 1
            if let held, HerdrCoreOrganization.hasSamePlacementLabels(held, labels) {
                changedPane = terminal
            }
        case .keep(let terminal, let keep):
            update(terminal) { $0.keep = keep }
            return
        case .lost(let terminal, let end):
            update(terminal) {
                $0.pid = nil
                $0.foreground = nil
                $0.reason = end.reason ?? "lost"
            }
            noteTurns(of: terminal) { _, _ in }
            notifyProgramWatches(of: terminal, .ended)
        case .finished(let terminal, let end):
            update(terminal) {
                $0.state = "finished"
                $0.pid = nil
                $0.foreground = nil
                $0.exitCode = end.exitCode
            }
            noteTurns(of: terminal) { _, _ in }
            sidebarRevision &+= 1
            notifyProgramWatches(of: terminal, .ended)
        case .removed(let terminal):
            memory.forgetTerminal(terminal, for: host.id)
            pins.removePin(hostID: host.id, paneID: terminal)
            records.removeAll { $0.address == terminal }
            chatTypings[terminal] = nil
            titleRenameTokens[terminal] = nil
            sidebarRevision &+= 1
            notifyProgramWatches(of: terminal, .ended)
        case .missed(let snapshot):
            replaceInventory(with: snapshot)
            return
        case .dropped:
            // These deltas can no longer be trusted: start over from a snapshot.
            Task { [session] in await session.resubscribe() }
            return
        case .document(let name, let version, let machine):
            // A read can already be newer than the event that follows it.
            if name == HerdrCoreDesktopDocument.name, machine == nil,
                version > documentVersion ?? -1
            {
                readDocument()
            }
            return
        case .heartbeat, .unknown:
            return
        }
        if changedPane.map(foldPaneRows(for:)) != true {
            rebuildRows()
        }
        publish()
    }

    private func update(_ address: String, _ change: (inout HerdrCoreTerminalRecord) -> Void) {
        guard let index = records.firstIndex(where: { $0.address == address }) else { return }
        change(&records[index])
    }

    private func foldPaneRows(for address: String) -> Bool {
        guard !isAwaitingSnapshot, !isAwaitingCheckouts,
            var terminal = terminalsByPane[address],
            leavingAgentsByPane[address] == nil, departedAgentsByPane[address] == nil,
            let index = records.firstIndex(where: { $0.address == address }),
            records.lastIndex(where: { $0.address == address }) == index
        else { return false }
        let record = records[index]
        guard terminal.cwd == HerdrCoreOrganization.liveDirectory(of: record) else { return false }

        let row = HerdrCoreOrganization.rowInfo(
            record, tabID: terminal.tabID, workspaceID: terminal.workspaceID,
            isDone: memory.turnStates(for: host.id)[address]?.isDone == true)
        guard row.agent?.agent == terminal.snapshotAgentKind else { return false }
        if let info = row.agent {
            guard var agent = agentsByPane[address] else { return false }
            agent.agent = Agent(info)
            agent.updateDirectory(from: row.pane)
            if agentsByPane[address] != agent { agentsByPane[address] = agent }
            listedAgentPIDs[address] = record.foreground?.pid
        }
        terminal.pane = row.pane
        terminal.foregroundCommand = TerminalForegroundCommand.text(of: record)
        if terminalsByPane[address] != terminal { terminalsByPane[address] = terminal }
        let explanation = row.agent.flatMap { _ in
            HerdrCoreStatusExplanation(record: record, isOnWindowsCore: kernel == HerdrCoreLocator.windowsKernel)
        }
        if statusExplanations[address] != explanation { statusExplanations[address] = explanation }
        return true
    }

    private func tabLabelCouldChange(
        for terminal: String, from previous: HerdrCoreTerminalRecord, to next: HerdrCoreTerminalRecord
    ) -> Bool {
        guard let row = terminalsByPane[terminal] else { return false }
        let isLead = !terminalsByPane.values.contains {
            $0.tabID == row.tabID && $0.snapshotOrder < row.snapshotOrder
        }
        guard isLead else { return false }
        let rawName = documentTabName(for: next) ?? ""
        return HerdrCoreOrganization.tabLabel(named: rawName, lead: previous)
            != HerdrCoreOrganization.tabLabel(named: rawName, lead: next)
    }

    private func documentTabName(for record: HerdrCoreTerminalRecord) -> String? {
        guard let spaceID = record.labels["herdr.space"], !spaceID.isEmpty,
            let tabID = record.labels["herdr.tab"], !tabID.isEmpty,
            let space = document?.spaces.first(where: { $0.id == spaceID })
        else { return nil }
        return space.tabs.first { $0.id == tabID }?.name
    }

    private func foldTitle(_ title: String, for terminal: String) -> Bool {
        let terminalTitle = title.isEmpty ? nil : title
        let stripped = terminalTitle.map(TerminalTitleGlyphs.strip)
        var changed = false
        if let current = agentsByPane[terminal] {
            var row = current
            let agentTitle = Agent.programTitle(terminalTitle)
            let agentStripped = agentTitle.map(TerminalTitleGlyphs.strip).flatMap { $0.isEmpty ? nil : $0 }
                ?? AgentNotificationIdentity.kindLabel(row.agent.kind)
            let titlePane = PaneInfo(
                agentStatus: row.agent.status,
                focused: false,
                paneID: row.agent.paneID,
                revision: row.agent.revision,
                tabID: row.agent.tabID,
                terminalID: row.agent.terminalID,
                workspaceID: row.agent.workspaceID,
                agent: row.agent.kind,
                terminalTitle: agentTitle,
                terminalTitleStripped: agentStripped,
                title: row.agent.paneTitle)
            row.agent.adoptTitles(of: titlePane)
            let showsNewValues = !row.showsSamePaneValues(as: current)
            if row.agent.terminalTitle != current.agent.terminalTitle || showsNewValues {
                agentsByPane[terminal] = row
                changed = showsNewValues || drawsRawTitles
            }
        }
        if var row = terminalsByPane[terminal] {
            let pane = row.pane
            if terminalTitle != pane.terminalTitle || stripped != pane.terminalTitleStripped {
                row.pane = PaneInfo(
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
                    terminalTitle: terminalTitle,
                    terminalTitleStripped: stripped,
                    title: pane.title,
                    tokens: pane.tokens)
                terminalsByPane[terminal] = row
                if stripped != pane.terminalTitleStripped { changed = true }
            }
        }
        return changed
    }

    private func followRowLayout() {
        guard !hasEnded else { return }
        let drewRawTitles = drawsRawTitles
        drawsRawTitles = withObservationTracking {
            guard let rowLayouts else { return false }
            let layout = rowLayouts.resolvedLayout(
                for: host.id, pluginSnapshot: nil, followsPlugin: false)
            return (layout.rows + layout.effectiveTrailing).joined().contains { $0.token == .terminalTitle }
        } onChange: { [weak self] in
            Task { @MainActor in self?.followRowLayout() }
        }
        if drawsRawTitles, !drewRawTitles, !isAwaitingSnapshot { publish() }
    }

    // MARK: Done per device

    /// Marks each newly shown Agent seen. A turn that ends while one stays shown
    /// is marked as it ends, so it never reads Done.
    package func setShownAgents(_ paneIDs: Set<String>) {
        let opened = paneIDs.subtracting(shownAgents)
        shownAgents = paneIDs
        guard !opened.isEmpty else { return }
        if herdrAppRename, status == .connected, !isAwaitingSnapshot {
            Task { await checkDesktopApp() }
        }
        let wasDone = doneTerminals
        let marksBefore = seenMarks
        memory.updateTurnStates(for: host.id) { states in
            for address in opened {
                var state = states[address] ?? HerdrCoreTurnState()
                state.markSeen()
                states[address] = state
            }
        }
        reportSeenMarks(ifChangedFrom: marksBefore)
        guard doneTerminals != wasDone else { return }
        rebuildRows()
        publish()
    }

    private var doneTerminals: Set<String> {
        Set(memory.turnStates(for: host.id).filter(\.value.isDone).keys)
    }

    private var seenMarks: [String: HerdrCoreTurnState.Mark] {
        memory.turnStates(for: host.id).compactMapValues(\.seen)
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

    /// Folds one change into a Terminal's turns, with its record already updated.
    private func noteTurns(
        of address: String, _ change: (inout HerdrCoreTurnState, _ kind: String?) -> Void
    ) {
        guard let record = records.first(where: { $0.address == address }) else { return }
        let kind = HerdrCoreAgentRule.agent(in: record)?.kind
        let isShown = shownAgents.contains(address)
        let marksBefore = isShown ? seenMarks : [:]
        memory.updateTurnState(of: address, for: host.id) { state in
            change(&state, kind)
            if kind == nil { state.noteNoAgent() }
            if isShown { state.markEndedTurnSeen() }
        }
        if isShown { reportSeenMarks(ifChangedFrom: marksBefore) }
    }

    /// Nothing shows until a link's first document read has settled, so a
    /// desktop Terminal never flashes through a Workspace it does not belong in.
    /// A read nobody answers settles at the link's call deadline.
    private func rebuildRows() {
        guard !isAwaitingSnapshot else { return }
        PerfTrace.count("core.inventory.records", records.count)
        let organization = HerdrCoreOrganization.build(
            terminals: records, document: document,
            firstSeenDirectories: memory.firstSeenDirectories(for: host.id),
            checkouts: checkouts, home: home, doneTerminals: doneTerminals)
        let builder = ConsolePaneRowBuilder(host: host, inventory: organization.snapshot)
        // Every value comes from the rebuilt records: nothing is carried over.
        let agents = builder.agentRows(liveChange: { _ in nil })
        var rows = builder.terminalRows(agents: agents, liveChange: { _ in nil })
        for record in records where rows[record.address] != nil {
            rows[record.address]?.isRestarting = record.isRestarting
            rows[record.address]?.gridColumns = record.columns
            rows[record.address]?.gridRows = record.rows
            rows[record.address]?.foregroundCommand = TerminalForegroundCommand.text(of: record)
            if let tabID = rows[record.address]?.tabID {
                rows[record.address]?.tabLabelIsAutomatic = organization.automaticTabIDs.contains(tabID)
            }
        }
        terminalsByPane = rows
        noteDepartedAgents(listed: agents)
        agentsByPane = agents
        let isOnWindowsCore = kernel == HerdrCoreLocator.windowsKernel
        statusExplanations = Dictionary(
            uniqueKeysWithValues: records.lazy.filter { rows[$0.address]?.isAgent == true }
                .compactMap { record in
                    HerdrCoreStatusExplanation(record: record, isOnWindowsCore: isOnWindowsCore)
                        .map { (record.address, $0) }
                })
        workspaces = builder.workspaceRows()
        workspacesByID = builder.workspaceByID
        if desktopWorkspacePaths.byID != organization.desktopWorkspaceDirectories {
            desktopWorkspacePaths.byID = organization.desktopWorkspaceDirectories
        }
        askForCheckouts(organization.checkoutDirectories)
    }

    /// A Terminal between programs hosts no Agent, nor does one that ended, but
    /// a detail open on it stays to show what happens next. An Agent that left
    /// its shell running only left, so nothing stays. One stays until an Agent
    /// is back at the address or the core forgets the Terminal.
    ///
    /// A generic Agent leaves when the core clears its status, which comes just
    /// before its program is lost or finishes (ADR 0032). It waits while the same
    /// program holds the Terminal, and departs if that program's end comes next.
    private func noteDepartedAgents(listed agents: [String: ConsoleAgent]) {
        let recordsByAddress = Dictionary(records.map { ($0.address, $0) }) { first, _ in first }
        for (address, agent) in agentsByPane where agents[address] == nil {
            guard let record = recordsByAddress[address] else { continue }
            if record.hasFinished || record.isRestarting {
                depart(agent, at: address)
            } else if record.status == nil, let pid = record.foreground?.pid, pid == listedAgentPIDs[address] {
                leavingAgentsByPane[address] = (agent, pid)
            }
        }
        for (address, leaving) in leavingAgentsByPane {
            guard agents[address] == nil, let record = recordsByAddress[address],
                record.status == nil
            else {
                leavingAgentsByPane[address] = nil
                continue
            }
            if record.hasFinished || record.isRestarting {
                depart(leaving.agent, at: address)
                leavingAgentsByPane[address] = nil
            } else if let pid = record.foreground?.pid, pid != leaving.pid {
                leavingAgentsByPane[address] = nil
            }
        }
        departedAgentsByPane = departedAgentsByPane.filter { address, _ in
            agents[address] == nil && recordsByAddress[address] != nil
        }
        listedAgentPIDs = agents.keys.reduce(into: [:]) { pids, address in
            pids[address] = recordsByAddress[address]?.foreground?.pid
        }
    }

    private func depart(_ agent: ConsoleAgent, at address: String) {
        var departed = agent
        departed.agent.status = .unknown
        departedAgentsByPane[address] = departed
    }

    // MARK: The desktop app's document

    /// One read at a time. A change seen meanwhile takes one more, so a burst
    /// of layout writes costs two reads.
    private func readDocument() {
        guard documentRead == nil else {
            readsDocumentAgain = true
            return
        }
        let coreID = memory.coreID(for: host.id)
        documentRead = Task { [weak self, session] in
            var read: HerdrCoreDesktopDocumentRead?
            if let coreID, let prefetched = await session.takePrefetchedDesktopDocument(for: coreID) {
                read = prefetched
            } else if let transport = try? await session.withTransport({ $0 }) {
                read = try? await transport.readDesktopDocument()
            }
            guard !Task.isCancelled else { return }
            self?.finishDocumentRead(read)
        }
    }

    /// A failed read keeps what was known: labels still place the Terminals,
    /// and the next `doc` event or link reads again.
    private func finishDocumentRead(_ read: HerdrCoreDesktopDocumentRead?) {
        documentRead = nil
        guard !hasEnded else { return }
        if let read {
            documentVersion = read.version
            if document != read.document {
                document = read.document
                sidebarRevision &+= 1
            }
            applyTypedNames()
        }
        if readsDocumentAgain {
            readsDocumentAgain = false
            readDocument()
            guard isAwaitingSnapshot else { return }
        }
        let wasAwaitingSnapshot = isAwaitingSnapshot
        let shouldRecheckDesktopApp = needsDesktopAppRecheck || (wasAwaitingSnapshot && !shownAgents.isEmpty)
        needsDesktopAppRecheck = false
        isAwaitingSnapshot = false
        rebuildRows()
        publish()
        if shouldRecheckDesktopApp, herdrAppRename, status == .connected {
            Task { await checkDesktopApp() }
        }
    }

    // MARK: Naming through the desktop app

    /// What the app can name now. A space it shows is one its document lists:
    /// until then there is nothing for `space.rename` to find.
    package var desktopAppNaming: HerdrAppNaming? {
        guard herdrAppRename, isDesktopAppRunning else { return nil }
        return HerdrAppNaming(
            workspaceIDs: Set(
                (document?.spaces ?? []).map { HerdrCoreOrganization.spaceWorkspaceID($0.id) }))
    }

    /// One `herdr-app status` at a time. It samples: the app may quit right after,
    /// and a rename sent then fails and asks again.
    package func checkDesktopApp() async {
        guard herdrAppRename, !hasEnded else { return }
        hasCheckedDesktopApp = true
        if let desktopAppCheck {
            await desktopAppCheck.value
            return
        }
        let check = Task { [weak self, session] in
            let transport = try? await session.withTransport { $0 }
            let isRunning = await transport?.desktopAppIsRunning() ?? false
            guard !Task.isCancelled else { return }
            self?.finishDesktopAppCheck(isRunning: isRunning)
        }
        desktopAppCheck = check
        await check.value
    }

    private func finishDesktopAppCheck(isRunning: Bool) {
        desktopAppCheck = nil
        guard isDesktopAppRunning != isRunning else { return }
        isDesktopAppRunning = isRunning
        publish()
    }

    /// The name is dropped before the one call, so nothing can send it twice. A
    /// failed call leaves the space named after its folder.
    private func applyTypedNames() {
        guard !typedSpaceNames.isEmpty, let document else { return }
        for space in document.spaces {
            guard let name = typedSpaceNames.removeValue(forKey: space.id) else { continue }
            Task { [session] in
                let transport = try? await session.withTransport { $0 }
                try? await transport?.renameDesktopSpace(space.id, name: name)
            }
        }
    }

    // MARK: Checkout roots

    /// Each directory is asked about once. A failed ask waits for the next link.
    private func askForCheckouts(_ directories: [String]) {
        queuedCheckouts += directories.filter { askedCheckouts.insert($0).inserted }
        guard checkoutTask == nil, !queuedCheckouts.isEmpty else { return }
        checkoutTask = Task { [weak self] in await self?.resolveCheckouts() }
    }

    private func resolveCheckouts() async {
        let session = session
        let transport = try? await session.withTransport { $0 }
        guard !Task.isCancelled else { return }
        guard let transport else {
            checkoutTask = nil
            queuedCheckouts = []
            if !hasEnded { publish() }
            return
        }
        if !hasAskedHome {
            hasAskedHome = true
            home = try? await transport.homeDirectory()
            guard !Task.isCancelled else { return }
            queuedCheckouts.removeAll { $0 == home }
        }
        while !queuedCheckouts.isEmpty {
            let batch = Array(queuedCheckouts.prefix(GitProbe.checkoutRootsPerCall))
            queuedCheckouts.removeFirst(batch.count)
            let answers = try? await gitGate.run { try await transport.checkouts(for: batch) }
            guard !Task.isCancelled else { return }
            if let answers {
                for directory in batch {
                    checkouts[directory] = answers[directory] ?? HostCheckout(root: directory)
                }
            }
            if !queuedCheckouts.isEmpty {
                rebuildRows()
                publish()
            }
        }
        checkoutTask = nil
        rebuildRows()
        publish()
    }

    private func publish() {
        PerfTrace.count("core.publish")
        wakeProgramWaiters()
        if !isAwaitingSnapshot { lastKnownAgentsByPane = agentsByPane }
        onChange()
    }

    // MARK: Inventory

    /// The snapshot and its deltas are the inventory: nothing to ask for.
    package func refreshTerminalInventory() async {}
    package func refreshSidebarMetadata() async {}

    package func paneExists(_ paneID: String) async throws -> Bool {
        terminalsByPane[paneID] != nil
    }

    // MARK: Launches

    /// Through the user's interactive shell, so it finds what an Agent launched
    /// through that shell would find (ADR 0032).
    package func availableAgentKinds() async throws -> [SupportedAgentKind] {
        agentLooks &+= 1
        let look = agentLooks
        let transport = try await session.withTransport { $0 }
        let shell = try await transport.launchShell()
        let nonce = HostProcessReader.makeNonce()
        let result = try await transport.runAgentDiscovery(
            HerdrCoreLaunch.discovery(shell: shell, nonce: nonce))
        guard
            let installed = try? HerdrCoreLaunch.installedAgents(stdout: result.stdout, nonce: nonce)
        else {
            throw TransportError.malformedResponse(String(localized: "The Host's shell did not finish looking for Agents."))
        }
        if look > openCodeVersionLook {
            openCodeVersion = installed.openCodeVersion
            openCodeVersionLook = look
        }
        return installed.kinds
    }

    /// OpenCode's own words for its version, from `program` as an Agent with this
    /// PATH in this directory finds it, asked of the Host now. Neither the login
    /// shell's PATH nor a version kept from an earlier look need be that Agent's
    /// release, and a list in another release's file does nothing, and looks as if
    /// it did.
    package func openCodeVersion(running program: String, path: String?, directory: String) async throws -> String? {
        let nonce = HostProcessReader.makeNonce()
        return try await openCodeVersion(
            from: .posixScript(
                HerdrCoreShellLaunch.versionScript(program: program, path: path, directory: directory, nonce: nonce)),
            nonce: nonce)
    }

    package func windowsOpenCodeEditContext(
        paneID: String
    ) async throws -> (version: String?, home: String, xdgConfigHome: String?) {
        let record = try await readTerminalRecord(at: paneID)
        let binder = chatBinder(paneID: paneID, program: .opencode, core: inventoryCore)
        let ask = HerdrCoreSessionBinder.ProcessAsk(
            values: [HerdrCoreSessionBinder.homeVariable, HerdrCoreSessionBinder.xdgConfigHomeVariable])
        guard let tree = try await binder.readTerminalProcesses(of: record, ask: ask),
            let key = binder.agentProcess(in: tree), let processID = Int(key), let facts = tree.facts[key],
            case .value(let home)? = facts.variables[HerdrCoreSessionBinder.homeVariable]
        else { throw HarnessConfigEditError.agentEnvironmentUnavailable }
        let xdgConfigHome: String?
        switch facts.variables[HerdrCoreSessionBinder.xdgConfigHomeVariable] {
        case .value(let value): xdgConfigHome = value
        case .unset: xdgConfigHome = nil
        case .unavailable, nil: throw HarnessConfigEditError.agentEnvironmentUnavailable
        }
        let nonce = HostProcessReader.makeNonce()
        let version = try await openCodeVersion(
            from: .windowsCommand(HerdrCoreShellLaunch.windowsVersionCommand(processID: processID, nonce: nonce)),
            nonce: nonce)
        return (version: version, home: home, xdgConfigHome: xdgConfigHome)
    }

    private func openCodeVersion(from discovery: HerdrCoreAgentDiscovery, nonce: String) async throws -> String? {
        let transport = try await session.withTransport { $0 }
        let result = try await transport.runAgentDiscovery(discovery)
        guard let found = try? HerdrCoreShellLaunch.parseDiscovery(stdout: result.stdout, nonce: nonce) else {
            throw TransportError.malformedResponse(String(localized: "The Host's shell did not finish reading OpenCode's version."))
        }
        return found.version
    }

    /// What this Terminal runs, whose environment says where it keeps its
    /// configuration and which release it is.
    package func foreground(of paneID: String) -> HerdrCoreForeground? {
        terminalRecord(at: paneID)?.foreground
    }

    package func availableTemplates() async throws -> [AgentTemplate] {
        try await session.withTransport { $0 }.listTemplates()
    }

    package func startAgent(_ request: AgentLaunchRequest) async throws -> Agent {
        try await launch(
            request,
            placement: try await placement(workspaceID: request.workspaceID, directory: request.cwd))
    }

    package func startAgentInNewWorkspace(
        _ request: AgentLaunchRequest, workspace: NewWorkspaceSpec
    ) async throws -> Agent {
        try await inNewSpace(workspace) { placement in
            try await launch(request, placement: placement)
        }
    }

    /// Placed as any other launch is, and started by the core with neither the
    /// shell nor a kind of Heeler's, so the Agent's kind comes from its record.
    /// A program Heeler does not know is no Agent until it reports. The core runs
    /// a name with no file as a program, and no call of its asks for a Template
    /// only, so the list is read again before anything happens and the answer is
    /// checked after: the file can still go in between.
    package func startTemplate(_ request: TemplateLaunchRequest) async throws -> Agent {
        let templates = try await session.withTransport { $0 }.listTemplates()
        guard templates.contains(where: { $0.name == request.template }) else {
            throw HerdrCoreTemplateError.gone(request.template)
        }
        if let worktree = request.worktree {
            return try await inNewWorktree(worktree, of: request.workspaceID) { placement in
                try await runTemplate(request, placement: placement)
            }
        }
        if let workspace = request.newWorkspace {
            return try await inNewSpace(workspace) { placement in
                try await runTemplate(request, placement: placement)
            }
        }
        return try await runTemplate(
            request,
            placement: try await placement(workspaceID: request.workspaceID, directory: request.cwd))
    }

    private func runTemplate(
        _ request: TemplateLaunchRequest, placement: HerdrCoreLaunch.Placement
    ) async throws -> Agent {
        let transport = try await session.withTransport { $0 }
        let record = try fold(
            runReply: try await transport.runTemplate(
                params: HerdrCoreLaunch.templateRequest(
                    template: request.template, name: request.name, placement: placement)))
        guard record.template == request.template else {
            throw HerdrCoreTemplateError.ranAsProgram(request.template, directory: record.cwd)
        }
        return agent(at: record, kind: HerdrCoreAgentRule.agent(in: record)?.kind ?? "unknown")
    }

    /// An exit is final even for a kept Terminal, and a lost program is not.
    package func programExit(ofPane paneID: String) -> ProgramExit? {
        guard let record = records.first(where: { $0.address == paneID }), record.hasFinished else {
            return nil
        }
        return ProgramExit(code: record.exitCode)
    }

    /// A name stays with its Terminal for as long as the core calls it live,
    /// which covers a kept one between programs.
    package var heldTerminalNames: Set<String> {
        Set(records.lazy.filter { !$0.hasFinished }.compactMap(\.name))
    }

    package func createShellTerminal(
        _ request: ShellTerminalCreationRequest
    ) async throws -> ShellTerminalIdentity {
        let placement = try await placement(workspaceID: request.workspaceID, directory: request.cwd)
        return try await startShell(placement: placement)
    }

    package func createShellWorkspace(
        _ workspace: NewWorkspaceSpec, tabLabel: String?
    ) async throws -> ShellTerminalIdentity {
        try await inNewSpace(workspace) { placement in
            try await startShell(placement: placement)
        }
    }

    package func offersNewPane(beside paneID: String) -> Bool {
        desktopTab(at: paneID) != nil
    }

    private func desktopTab(at paneID: String) -> (space: String, tab: String)? {
        guard let record = terminalRecord(at: paneID), !record.hasFinished else { return nil }
        return HerdrCoreOrganization.desktopTab(of: record)
    }

    package func createPane(beside paneID: String, cwd: String) async throws -> ShellTerminalIdentity {
        guard let target = desktopTab(at: paneID) else { throw TransportError.herdrCoreTerminalGone }
        var placement = try await placement(
            workspaceID: HerdrCoreOrganization.spaceWorkspaceID(target.space), directory: cwd)
        placement.labels["herdr.tab"] = target.tab
        return try await startShell(placement: placement)
    }

    /// A core has no Workspace to create: a Terminal labeled with a new space is
    /// one, which a desktop app on this core adopts (ADR 0032). A name goes
    /// through that app afterwards, only if it was offered.
    private func inNewSpace<Started>(
        _ workspace: NewWorkspaceSpec,
        start: (HerdrCoreLaunch.Placement) async throws -> Started
    ) async throws -> Started {
        let name = desktopAppNaming == nil ? nil : workspace.label.flatMap { $0.isEmpty ? nil : $0 }
        let space = HerdrCoreLaunch.Placement.newDesktopSpaceID()
        let started = try await start(.desktopSpace(space, cwd: workspace.directory))
        if let name {
            typedSpaceNames[space] = name
            applyTypedNames()
        }
        return started
    }

    private func launch(
        _ request: AgentLaunchRequest, placement: HerdrCoreLaunch.Placement
    ) async throws -> Agent {
        guard let kind = SupportedAgentKind(rawValue: request.kind) else {
            throw TransportError.hostFeatureUnavailable(
                feature: String(localized: "Starting \(request.kind) on a Herdr Core Host"))
        }
        let transport = try await session.withTransport { $0 }
        let shell = try await transport.launchShell()
        var arguments = request.arguments
        if DroidChatHook.offersLaunchSettings(kind: request.kind, arguments: arguments, kernel: kernel),
           let settings = try? await transport.hostServices.prepareDroidChatHook(.launch) {
            arguments = ["--settings", settings] + arguments
        }
        let record = try fold(
            runReply: try await transport.runTerminal(
                params: HerdrCoreLaunch.agentRequest(
                    kind: kind, name: request.name, arguments: arguments,
                    environment: request.environment, shell: shell,
                    openCodeVersion: openCodeVersion, placement: placement)))
        return agent(at: record, kind: kind.rawValue)
    }

    /// The row a launch made, or one to stand in until it shows.
    private func agent(at record: HerdrCoreTerminalRecord, kind: String) -> Agent {
        agentsByPane[record.address]?.agent
            ?? Agent(
                terminalID: record.address, kind: kind, title: "", status: .unknown,
                workspaceID: HerdrCoreOrganization.workspaceID(
                    of: record, firstSeenDirectories: memory.firstSeenDirectories(for: host.id)),
                tabID: "tab-\(record.address)", paneID: record.address, cwd: record.cwd, revision: 0,
                name: HerdrCoreOrganization.agentName(of: record, kind: kind) ?? record.name)
    }

    private func startShell(
        placement: HerdrCoreLaunch.Placement
    ) async throws -> ShellTerminalIdentity {
        let transport = try await session.withTransport { $0 }
        let record = try fold(
            runReply: try await transport.runTerminal(
                params: HerdrCoreLaunch.terminalRequest(placement: placement)))
        return ShellTerminalIdentity(
            paneID: record.address,
            tabID: terminalsByPane[record.address]?.tabID ?? "tab-\(record.address)",
            terminalID: record.address)
    }

    /// One `terminal.run`'s answer. It shows at once, so the row a caller opens
    /// next exists, and the core's own `created` event then changes nothing. An
    /// answer past reading started something all the same, so it is not a refusal.
    private func fold(runReply reply: JSONValue) throws -> HerdrCoreTerminalRecord {
        guard let record = try? HerdrCoreWire.typed(reply) as HerdrCoreTerminalRecord else {
            throw TransportError.coreMutationOutcomeUnknown
        }
        if !hasEnded, !records.contains(where: { $0.address == record.address }) {
            apply(.created(record))
        }
        return record
    }

    package func desktopWorkspacePath(_ workspaceID: String) -> String? {
        desktopWorkspacePaths.byID[workspaceID]
    }

    /// The directory a launch from an Agent would land in, for the form to show.
    /// Only a derived Workspace overrides the Agent's directory, as `placement` does.
    package func launchDirectory(ofWorkspace workspaceID: String, asked: String) -> String {
        guard HerdrCoreOrganization.desktopSpace(ofWorkspace: workspaceID) == nil,
            let key = HerdrCoreOrganization.keyDirectory(
                ofWorkspace: workspaceID, terminals: records,
                firstSeenDirectories: memory.firstSeenDirectories(for: host.id)),
            !key.isEmpty
        else { return asked }
        return key
    }

    /// A desktop space takes the directory asked for, else its own. A derived
    /// Workspace is its key directory and nothing else, or the Terminal would
    /// land in another Workspace. A launch that names no Workspace is a derived one.
    private func placement(
        workspaceID: String?, directory: String?
    ) async throws -> HerdrCoreLaunch.Placement {
        let asked = directory.flatMap { $0.isEmpty ? nil : $0 }
        guard let workspaceID else {
            return HerdrCoreLaunch.Placement(cwd: try await directoryOrHome(asked))
        }
        if let space = HerdrCoreOrganization.desktopSpace(ofWorkspace: workspaceID) {
            let cwd =
                asked
                ?? HerdrCoreOrganization.directory(ofSpace: space, terminals: records, document: document)
            return .desktopSpace(space, cwd: try await directoryOrHome(cwd))
        }
        guard
            let key = HerdrCoreOrganization.keyDirectory(
                ofWorkspace: workspaceID, terminals: records,
                firstSeenDirectories: memory.firstSeenDirectories(for: host.id))
        else {
            throw TransportError.hostFeatureUnavailable(
                feature: String(localized: "This Workspace has no Terminals left"))
        }
        return HerdrCoreLaunch.Placement(cwd: try await directoryOrHome(key.isEmpty ? nil : key))
    }

    private func directoryOrHome(_ directory: String?) async throws -> String {
        if let directory { return directory }
        return try await remoteHomeDirectory()
    }

    // MARK: Closing

    /// The core reports the end in a `finished` event, which takes the row away.
    package func closePane(_ paneID: String) async throws {
        try await endTerminals([paneID])
    }

    /// With no inventory, as across a reconnect, nothing says what the Tab holds.
    package func closeTab(_ tabID: String) async throws {
        guard !isAwaitingSnapshot else {
            throw TransportError.sshUnreachable(detail: String(localized: "The Host is not connected."))
        }
        do {
            try await endTerminals(
                records.map(\.address).filter { terminalsByPane[$0]?.tabID == tabID }
            ) { [pins, host] address in
                pins.removePin(hostID: host.id, paneID: address)
            }
        } catch {
            // The caller drops no Pin on a throw, and this may have.
            publish()
            throw error
        }
    }

    /// Each Terminal gets its one kill whatever became of the others, so a kill
    /// nobody answered leaves no Terminal unasked. That uncertainty is what the
    /// caller hears over any refusal, since it is what to check before trying again.
    private func endTerminals(
        _ addresses: [String], onEnded: (String) -> Void = { _ in }
    ) async throws {
        let transport = try await inventoryTransport()
        var failure: (any Error)?
        for address in addresses {
            do {
                try await transport.killTerminal(address)
                onEnded(address)
            } catch TransportError.coreMutationOutcomeUnknown {
                failure = TransportError.coreMutationOutcomeUnknown
            } catch let refusal as HerdrAPIError {
                failure = failure ?? HerdrCoreCloseRefusal(message: refusal.message)
            } catch {
                failure = failure ?? error
            }
        }
        if let failure { throw failure }
    }

    // MARK: Composer Stop (ADR 0035)

    package func interruptTerminal(at address: String, timeout: Duration) async throws {
        let transport = try await inventoryTransport()
        try await transport.interruptTerminal(address, timeout: timeout)
    }

    /// Reads whether the Terminal's program still runs and folds the answer, so a
    /// program that left stops being the Agent without waiting for the next sample.
    /// Nothing orders a reply against the events, so whatever spoke of the
    /// foreground while this was on its way is at least as new.
    package func readForeground(at address: String) async throws {
        let changes = foregroundChanges
        let record = try await inventoryTransport().terminalRecord(address)
        guard !hasEnded, foregroundChanges == changes else { return }
        // On native Windows the foreground stays the same to the end, so only the
        // state says the program went.
        if record.hasFinished {
            apply(
                .finished(
                    terminal: address,
                    HerdrCoreTerminalEnd(
                        reason: record.reason, exitCode: record.exitCode, signal: record.signal,
                        finishedMilliseconds: record.finishedMilliseconds)))
        } else if let foreground = record.foreground {
            apply(.foreground(terminal: address, foreground))
        }
    }

    // MARK: Worktrees

    /// Off on native Windows until one passes a test there (ADR 0032).
    private func worktreeGit() async throws -> HerdrCoreWorktreeGit {
        let services = try await session.withTransport { $0.hostServices }
        guard try await services.hostPlatform() == .posix else {
            throw TransportError.hostFeatureUnavailable(
                feature: String(localized: "Worktrees on a Herdr Core Host"))
        }
        return HerdrCoreWorktreeGit(services: services, gate: gitGate)
    }

    package func startAgentInNewWorktree(
        _ request: AgentLaunchRequest, worktree: WorktreeSpec
    ) async throws -> Agent {
        try await inNewWorktree(worktree, of: request.workspaceID) { placement in
            try await launch(request, placement: placement)
        }
    }

    /// The checkout comes first, then a new Workspace there as New Workspace
    /// opens one. No git command is sent twice.
    private func inNewWorktree(
        _ worktree: WorktreeSpec, of workspaceID: String?,
        start: (HerdrCoreLaunch.Placement) async throws -> Agent
    ) async throws -> Agent {
        let git = try await worktreeGit()
        let source: String
        if let directory = worktree.sourceDirectory {
            source = directory
        } else {
            source = try await placement(workspaceID: workspaceID, directory: nil).cwd
        }
        let branch = worktree.branch?.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = worktree.base?.trimmingCharacters(in: .whitespacesAndNewlines)
        let created = try await git.create(
            branch: branch.flatMap { $0.isEmpty ? nil : $0 } ?? HerdrCoreWorktrees.fallbackBranchName(),
            from: source,
            startPoint: base.flatMap { $0.isEmpty ? nil : $0 })
        // Before the first row shows, so it already reads as the Worktree it is.
        checkouts[created.path] = HostCheckout(
            root: created.path, mainCheckout: created.mainCheckout, isLinkedWorktree: true)
        askedCheckouts.insert(created.path)
        do {
            return try await inNewSpace(NewWorkspaceSpec(directory: created.path), start: start)
        } catch TransportError.coreMutationOutcomeUnknown {
            throw TransportError.coreMutationOutcomeUnknown
        } catch let started as HerdrCoreTemplateError {
            throw started
        } catch {
            throw WorktreeAgentStartFailure(checkoutPath: created.path, underlying: error)
        }
    }

    package func listWorktrees(forWorkspaceID workspaceID: String) async throws -> WorktreeListResponse {
        guard let checkout = workspacesByID[workspaceID]?.worktree else {
            throw WorktreeRemovalError.staleIdentity
        }
        let entries = try await worktreeGit().list(in: checkout.checkoutPath)
        return WorktreeListResponse(
            source: WorktreeSourceInfo(
                repoKey: checkout.repoKey, repoName: checkout.repoName, repoRoot: checkout.repoRoot,
                sourceCheckoutPath: checkout.checkoutPath, sourceWorkspaceID: workspaceID),
            worktrees: entries.map { entry in
                let workspace = workspacesByID.values.first {
                    $0.worktree?.checkoutPath == entry.path
                }
                return WorktreeInfo(
                    isBare: entry.isBare, isDetached: entry.isDetached,
                    isLinkedWorktree: entry.isLinkedWorktree, isPrunable: entry.isPrunable,
                    label: entry.label, path: entry.path, branch: entry.branch,
                    openWorkspaceID: workspace?.workspaceID)
            })
    }

    package func worktreeRemovalRisk(_ request: WorktreeRemovalRequest) async throws -> WorktreeRemovalRisk? {
        try await worktreeGit().removalRisk(ofCheckout: request.identity.checkoutPath)
    }

    /// Every Terminal of the Workspace ends first, and only then does git remove
    /// the checkout, so nothing keeps running in a deleted folder. Which Terminals
    /// comes from the membership computed here, never from labels alone: any
    /// process can rewrite those. What the checkout would lose is checked against
    /// what the request's confirmation named before anything ends, and again once
    /// the Terminals have ended, since they can write on their way out. That last
    /// read is what forces the removal, so force covers only what the user heard.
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
        if worktreeRemovals[identity] == nil {
            guard
                let checkout = workspacesByID[identity.workspaceID]?.worktree
                    .map(RepositoryCheckout.init),
                identity.matches(checkout)
            else { throw WorktreeRemovalError.staleIdentity }
        }
        let mainCheckout = try await beforeEnding { try await git.verifiedMainCheckout(of: identity) }
        let risk = try await beforeEnding { try await git.removalRisk(ofCheckout: identity.checkoutPath) }
        guard risk.isCovered(by: request.toldRisk) else {
            throw WorktreeRemovalError.changedSinceConfirmation
        }

        let agents = agentsByPane.values.filter { $0.agent.workspaceID == identity.workspaceID }
        worktreeRemovals[identity, default: []].formUnion(agents.map(\.id))
        try await endTerminals(ofWorkspace: identity.workspaceID)
        let settled = try await git.riskOnceTerminalsEnded(ofCheckout: identity.checkoutPath)
        guard settled.isCovered(by: request.toldRisk) else {
            throw WorktreeRemovalError.changedWhileTerminalsEnded
        }
        try await git.remove(
            path: identity.checkoutPath, mainCheckout: mainCheckout, force: settled.requiresForce)

        let receipt = WorktreeRemovalReceipt(
            request: request, affectedAgentIDs: worktreeRemovals[identity] ?? [])
        worktreeRemovals[identity] = nil
        checkouts[identity.checkoutPath] = nil
        askedCheckouts.remove(identity.checkoutPath)
        for agent in receipt.affectedAgentIDs { removedWorktreesByAgent[agent] = receipt }
        publish()
        return receipt
    }

    /// A link lost while the checkout is read has ended nothing yet, which is what
    /// the user needs to hear rather than the transport's own words.
    private func beforeEnding<T>(_ read: () async throws -> T) async throws -> T {
        do {
            return try await read()
        } catch let error as TransportError where error.isRetryable && error != .cancelled {
            throw WorktreeRemovalError.connectionFailedBeforeEnding
        }
    }

    /// A Terminal that joined while the kills were on their way ends too. How
    /// many more can join is up to whatever starts them, so this stops asking and
    /// says so after a few rounds. With no inventory, nothing says who is left.
    private func endTerminals(ofWorkspace workspaceID: String) async throws {
        var ended: Set<String> = []
        for _ in 0..<Self.terminalEndingRounds {
            guard !isAwaitingSnapshot else { throw WorktreeRemovalError.terminalsNotEnded }
            let left = records.map(\.address).filter {
                !ended.contains($0) && terminalsByPane[$0]?.workspaceID == workspaceID
            }
            guard !left.isEmpty else { return }
            do {
                try await endTerminals(left)
            } catch {
                throw WorktreeRemovalError.terminalsNotEnded
            }
            ended.formUnion(left)
        }
        throw WorktreeRemovalError.terminalsNotEnded
    }

    private static let terminalEndingRounds = 4

    // MARK: Actions not built yet

    // Each unavailable action names itself and the herdr-core Host in one
    // whole phrase, so it translates as one.

    /// A core has no focused Agent to report: each attach says whether it is
    /// seen on its own channel.
    package func focusAgent(_ paneID: String) async throws {}

    package func renameAgent(_ paneID: String, name: String?) async throws {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = trimmed.flatMap { $0.isEmpty ? nil : $0 }
        if let normalized, let error = AgentName.validationError(normalized) {
            throw TransportError.malformedResponse(error)
        }
        guard hasInventory, departedAgentsByPane[paneID] == nil else {
            throw TransportError.herdrCoreTerminalGone
        }
        let core = inventoryCore
        let expectedKind = agentsByPane[paneID]?.agent.kind
        let transport = try await session.withTransport(servingCore: core) { $0 }
        let record: HerdrCoreTerminalRecord
        do {
            record = try await transport.terminalRecord(paneID)
        } catch let failure as HerdrAPIError where failure.code == "not_found" {
            throw TransportError.herdrCoreTerminalGone
        }
        guard let agent = HerdrCoreAgentRule.agent(in: record),
            expectedKind == nil || expectedKind == agent.kind,
            let ownerPID = HerdrCoreOrganization.ownerPID(of: record)
        else {
            throw TransportError.herdrCoreTerminalGone
        }
        let labelValue = normalized.map {
            HerdrCoreOrganization.agentNameLabelValue(pid: ownerPID, kind: agent.kind, name: $0)
        } ?? ""
        let params = JSONValue.object([
            "terminal": .string(paneID),
            "labels": .object([HerdrCoreOrganization.agentNameLabel: .string(labelValue)]),
        ])
        _ = try await transport.call("terminal.label", params: params, isMutation: true)
        if !hasEnded, inventoryCore == core, let foreground = record.foreground {
            update(paneID) { $0.noteForeground(foreground) }
        }
        setLabel(HerdrCoreOrganization.agentNameLabel, to: labelValue.isEmpty ? nil : labelValue, at: paneID, on: core)
    }

    /// One `do`, whatever comes of it. A failure asks whether the app still runs,
    /// so a Rename it can no longer serve goes away.
    package func renameWorkspace(_ workspaceID: String, label: String) async throws {
        guard desktopAppNaming?.workspaceIDs.contains(workspaceID) == true,
            let space = HerdrCoreOrganization.desktopSpace(ofWorkspace: workspaceID)
        else {
            throw TransportError.hostFeatureUnavailable(
                feature: String(localized: "Rename Workspace on a Herdr Core Host"))
        }
        let transport = try await session.withTransport { $0 }
        do {
            try await transport.renameDesktopSpace(space, name: label)
        } catch {
            Task { await checkDesktopApp() }
            throw error
        }
    }

    package var movableWorkspaceIDs: Set<String>? {
        Set(workspaces.map(\.id).filter { HerdrCoreOrganization.desktopSpace(ofWorkspace: $0) != nil })
    }

    package func movePane(_ paneID: String, to destination: PaneMoveDestination) async throws -> String {
        guard !isAwaitingSnapshot, hasInventory else {
            throw TransportError.sshUnreachable(detail: String(localized: "The Host is not connected."))
        }
        guard let record = terminalRecord(at: paneID), !record.hasFinished else {
            throw TransportError.herdrCoreTerminalGone
        }
        let currentSpace = record.labels["herdr.space"].flatMap { $0.isEmpty ? nil : $0 }
        let targetSpace: String
        switch destination {
        case .workspace(let workspaceID):
            guard let space = HerdrCoreOrganization.desktopSpace(ofWorkspace: workspaceID) else {
                throw TransportError.malformedResponse(
                    String(localized: "Move into a desktop Workspace or a New Workspace. Directory Workspaces follow a Terminal's launch folder."))
            }
            guard space != currentSpace, workspaces.contains(where: { $0.id == workspaceID }) else {
                throw TransportError.malformedResponse(String(localized: "The destination Workspace has changed."))
            }
            targetSpace = space
        case .newWorkspace:
            targetSpace = HerdrCoreLaunch.Placement.newDesktopSpaceID()
        }
        let targetTab = "tb" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let core = inventoryCore
        let transport = try await session.withTransport(servingCore: core) { $0 }
        let fresh: HerdrCoreTerminalRecord
        do {
            fresh = try await transport.terminalRecord(paneID)
        } catch let failure as HerdrAPIError where failure.code == "not_found" {
            throw TransportError.herdrCoreTerminalGone
        }
        guard !fresh.hasFinished, inventoryCore == core else {
            throw TransportError.herdrCoreTerminalGone
        }
        let params = JSONValue.object([
            "terminal": .string(paneID),
            "labels": .object([
                "herdr.space": .string(targetSpace),
                "herdr.tab": .string(targetTab),
            ]),
        ])
        _ = try await transport.call("terminal.label", params: params, isMutation: true)
        if !hasEnded, var labels = terminalLabels(at: paneID, on: core) {
            labels["herdr.space"] = targetSpace
            labels["herdr.tab"] = targetTab
            apply(.labels(terminal: paneID, labels))
        }
        return paneID
    }

    package func agentInfo(paneID: String) async throws -> Agent {
        throw TransportError.hostFeatureUnavailable(
            feature: String(localized: "Agents on a Herdr Core Host"))
    }

    package func titleRenameSessionToken(paneID: String) -> String? {
        titleRenameTokens[paneID]
    }

    package func titleRenameAgentInfo(paneID: String) async throws -> Agent {
        guard hasInventory, departedAgentsByPane[paneID] == nil, let core = inventoryCore else {
            throw TransportError.herdrCoreTerminalGone
        }
        let record: HerdrCoreTerminalRecord
        do {
            record = try await readTerminalRecord(at: paneID)
        } catch let failure as HerdrAPIError where failure.code == "not_found" {
            throw TransportError.herdrCoreTerminalGone
        }
        guard inventoryCore == core, !record.hasFinished, !record.isRestarting,
            var coreAgent = HerdrCoreAgentRule.agent(in: record)
        else {
            throw AgentTitleRenameError(
                message: String(localized: "The Agent is no longer running in this Terminal."),
                confirmedFailure: true)
        }
        guard let foreground = record.foreground, let pid = foreground.pid else {
            throw AgentTitleRenameError(
                message: String(localized: "The Agent process could not be identified."),
                confirmedFailure: true)
        }
        if isNativeWindows(), !HerdrCoreAgentRule.windowsTerminalEndsWithItsProgram(foreground) {
            throw AgentTitleRenameError(
                message: String(localized: "This terminal's PowerShell stays open after the Agent exits, so Heeler cannot rename it safely."),
                confirmedFailure: true)
        }
        if doneTerminals.contains(record.address) {
            coreAgent = coreAgent.markedDone
        }
        let sessionLabel = record.labels[HerdrCoreSessionHint.sessionLabel] ?? ""
        let pickLabel = record.labels[HerdrCoreSessionHint.pickLabel] ?? ""
        titleRenameTokens[paneID] = "core:\(core):\(pid):\(coreAgent.kind):\(sessionLabel):\(pickLabel)"
        let terminalTitle = Agent.programTitle(record.title.isEmpty ? nil : record.title)
        let stripped = terminalTitle.map(TerminalTitleGlyphs.strip).flatMap { $0.isEmpty ? nil : $0 }
        let workspaceID =
            agentsByPane[paneID]?.agent.workspaceID
            ?? HerdrCoreOrganization.workspaceID(
                of: record, firstSeenDirectories: memory.firstSeenDirectories(for: host.id))
        let tabID =
            agentsByPane[paneID]?.agent.tabID
            ?? terminalsByPane[paneID]?.tabID
            ?? "tab-\(record.address)"
        let cwd = foreground.cwd.isEmpty ? record.cwd : foreground.cwd
        return Agent(
            terminalID: record.address,
            kind: coreAgent.kind,
            title: stripped ?? "",
            status: coreAgent.status,
            workspaceID: workspaceID,
            tabID: tabID,
            paneID: record.address,
            cwd: cwd,
            revision: 0,
            name: HerdrCoreOrganization.agentName(of: record, kind: coreAgent.kind) ?? record.name,
            terminalTitle: terminalTitle,
            terminalTitleStripped: stripped,
            foregroundCwd: foreground.cwd.isEmpty ? nil : foreground.cwd)
    }

    package func titleRenamePrompt(_ text: String, paneID: String) async throws {
        let corePin = TerminalCorePin(joined: inventoryCore)
        let sender = HerdrCoreComposerSend(
            address: paneID,
            projection: { [weak self] in self },
            corePin: corePin,
            clock: chatTypingClock,
            isOnWindows: isNativeWindows)
        let outcome = await sender.send(text, route: .chat, attach: nil)
        if let error = AgentTitleRenameError.fromCheckedSend(outcome) {
            throw error
        }
    }

    package func processInfo(paneID: String) async throws -> PaneProcessInfo {
        throw TransportError.hostFeatureUnavailable(
            feature: String(localized: "Agents on a Herdr Core Host"))
    }

    package func promptAgent(_ params: AgentPromptParams) async throws -> Agent {
        throw TransportError.hostFeatureUnavailable(
            feature: String(localized: "The Composer on a Herdr Core Host"))
    }

    package func readAgentScreen(_ paneID: String) async throws -> ANSIScreen {
        try await chatTyping(at: paneID).readScreen()
    }

    package func readTerminalScreen(_ paneID: String) async throws -> ANSIScreen {
        let sleep = chatTypingClock.sleep
        let viewer = try await AsyncDeadline.run(for: HerdrCoreComposerSend.stepTimeout, sleep: sleep) {
            try await self.openChatViewer(at: paneID, as: .observe)
        }
        defer { Task { await viewer.end() } }
        return try await AsyncDeadline.run(for: HerdrCoreComposerSend.stepTimeout, sleep: sleep) {
            var paint = HerdrCoreFirstPaint()
            for try await output in viewer.output {
                viewer.outputConsumed(output.count)
                if let screen = paint.receive(output) { return screen }
            }
            throw TransportError.cancelled
        }
    }

    package func sendAgentKeys(_ keys: [String], to paneID: String) async throws {
        try await chatTyping(at: paneID).press(keys)
    }

    package func pasteIntoAgent(_ text: String, paneID: String) async throws {
        try await chatTyping(at: paneID).paste(text)
    }

    package var stagingSaysTransportFailures: Bool { true }

    /// Checked Composer Send (ADR 0035). `live` follows a projection replaced
    /// after the Composer was opened.
    package func checkedComposerSend(
        for paneID: String,
        keepingTo corePin: TerminalCorePin,
        live: @escaping @MainActor () -> (any ConsoleHostProjection)?
    ) -> (any CheckedComposerSend)? {
        let isNativeWindows = isNativeWindows
        return HerdrCoreComposerSend(
            address: paneID,
            projection: { live() as? HerdrCoreConsoleProjection },
            corePin: corePin,
            clock: chatTypingClock,
            isOnWindows: isNativeWindows)
    }

    /// Terminal Stop while this Agent holds the foreground. An unlisted Pane is
    /// the shell a Terminal kept after its Agent exited, and that shell must not
    /// take the Agent's stop key. Grok Build keeps Send: the core's key would be
    /// Esc, which only shows a toast. `live` follows a projection replaced after
    /// the Composer was opened.
    package func checkedTerminalStop(
        for paneID: String,
        keepingTo corePin: TerminalCorePin,
        live: @escaping @MainActor () -> (any ConsoleHostProjection)?
    ) -> TerminalStopOffer? {
        guard let listed = agentsByPane[paneID] else { return .keepSend }
        let stop = HerdrCoreComposerStop(
            address: listed.agent.paneID,
            projection: { live() as? HerdrCoreConsoleProjection },
            corePin: corePin,
            clock: stopClock)
        guard let interrupt = AgentComposerInterrupt.coreTerminal(forAgentKind: listed.agent.kind, {
            await stop.perform()
        }) else { return .keepSend }
        return .interrupt(interrupt)
    }

    /// Chat's checked typing for this Pane (ADR 0035).
    package func checkedChatTyping(at paneID: String) -> (any CheckedChatTyping)? {
        chatTyping(at: paneID)
    }

    /// How Chat reads and types in a Terminal (ADR 0035), kept so the screen it
    /// last read is the one its keys are checked against.
    package func chatTyping(at address: String) -> HerdrCoreChatTyping {
        if let typing = chatTypings[address] { return typing }
        let typing = HerdrCoreChatTyping(address: address, projection: self, clock: chatTypingClock)
        chatTypings[address] = typing
        return typing
    }

    /// A viewer of Chat's own on the Host's one link, joining at the size the
    /// Terminal has. It reports no display facts and takes no focus.
    package func openChatViewer(at address: String, as role: TerminalViewerRole) async throws -> TerminalAttachSession {
        try await SSHOperationContext.withInteractive {
            var record = self.terminalRecord(at: address)
            if record == nil { record = try await self.readTerminalRecord(at: address) }
            guard let record else { throw TransportError.cancelled }
            let request = TerminalAttachRequest(
                target: .terminal(address), viewer: role, surfaceHasHistory: true,
                cols: record.columns, rows: record.rows)
            return try await self.session.withTerminalTransport { transport, _, _ in
                try await transport.attachTerminal(request)
            }
        }
    }

    /// Every live terminal is a channel on the Host's one link (ADR 0031): no
    /// admission to wait for and no further SSH session.
    ///
    /// The core reports a program's end apart from its attach, so what follows a
    /// CLOSE comes from the events: a lost program takes the attach with it and
    /// restarts, an exited one ends the Terminal (ADR 0032).
    package func terminalRunner() -> TerminalSessionRunner {
        let session = session
        return { [weak self] request, handler in
            let address = request.target.identifier
            let program = try await self?.programToAttach(at: address, handler: handler)
            do {
                try await session.withTerminalTransport { [weak self] transport, generation, coreID in
                    // Another core at this socket has its own Terminal at this
                    // address. This one is as good as ended (ADR 0031).
                    guard await handler.admitsCore(coreID) else { throw TerminalProgramEnd.finished }
                    await handler.transportDidBecomeReady(generation)
                    #if DEBUG
                    await handler.attachRequestDidStart()
                    #endif
                    var request = request
                    request.coreID = coreID
                    request.reprint =
                        await self?.reprint(at: address, columns: request.cols, rows: request.rows) ?? .unknown
                    let terminal = try await transport.attachTerminal(request)
                    #if DEBUG
                    await handler.attachChannelDidOpen()
                    #endif
                    try await handler.runEndingSession(terminal)
                }
            } catch let refusal as HerdrAPIError
                where refusal.code == "finished" || refusal.code == "not_found"
            {
                throw TerminalProgramEnd.finished
            } catch let refusal as HerdrAPIError where refusal.code == "unavailable" {
                // Between a loss and its shell, before word of the loss got here.
            }
            try await self?.followProgram(
                at: address, attachedTo: program ?? .unknown, handler: handler)
        }
    }

    /// What an attach at `columns` by `rows` can know of the program at
    /// `address` before its output. Antigravity CLI prints its whole history
    /// again after every resize, and the core sizes a Terminal to its viewer,
    /// so an attach at another size than the Terminal has brings a reprint
    /// (`docs/agents/herdr-compatibility.md`).
    ///
    /// A reattach goes out while its link's snapshot is still settling. Until
    /// it has, the Agents are the ones the last link listed, and a Terminal
    /// with no record yet has its own size: the viewer that left with the old
    /// link gave it back.
    package func reprint(at address: String, columns: Int, rows: Int) -> TerminalReprint {
        let listed = isAwaitingSnapshot ? lastKnownAgentsByPane[address] : agentsByPane[address]
        guard listed.flatMap({ SupportedAgentKind(rawValue: $0.agent.kind) }) == .antigravity else {
            return .unknown
        }
        guard hasInventory else { return .afterAttach }
        guard let record = terminalRecord(at: address) else { return .unknown }
        return record.columns == columns && record.rows == rows ? .afterResize : .afterAttach
    }

    // MARK: What Composer Send checks (ADR 0035)

    /// A Terminal's record as this link's events left it. Nil between links.
    package func terminalRecord(at address: String) -> HerdrCoreTerminalRecord? {
        records.first { $0.address == address }
    }

    /// The Terminal's record as the core knows it now. Waits for a link, and
    /// refuses one whose core is not the one these records came from.
    package func readTerminalRecord(at address: String) async throws -> HerdrCoreTerminalRecord {
        try await SSHOperationContext.withInteractive {
            try await self.inventoryTransport().terminalRecord(address)
        }
    }

    /// For anything sent to an address this inventory lists, which means another
    /// Terminal on any other core.
    private func inventoryTransport() async throws -> any HerdrCoreTransport {
        try await session.withTransport(servingCore: inventoryCore) { $0 }
    }

    /// The core this inventory's addresses mean.
    package var inventoryCore: String? {
        memory.coreID(for: host.id)
    }

    /// A Terminal belongs to its core: another core may give out its address.
    package var keepsDetailsToInventory: Bool { true }

    package var leftInventoryMessage: String { TerminalStatusPresentation.coreGoneMessage }

    package var leftInventoryError: TransportError { .herdrCoreTerminalGone }

    /// Whether what keeps to `pin` still means this inventory's Terminals.
    package func admits(_ pin: TerminalCorePin) -> Bool {
        inventoryCore.map(pin.admits) ?? true
    }

    /// Calls `onChange` with what the events say of `address`'s program until
    /// `endProgramWatch`.
    package func watchProgram(
        at address: String, onChange: @escaping @MainActor (HerdrCoreProgramChange) -> Void
    ) -> UUID {
        let id = UUID()
        programWatches[id] = (address, onChange)
        return id
    }

    package func endProgramWatch(_ id: UUID) {
        programWatches[id] = nil
    }

    private func notifyProgramWatches(of address: String, _ change: HerdrCoreProgramChange) {
        for watch in programWatches.values where watch.address == address {
            watch.onChange(change)
        }
    }

    // MARK: A Terminal's program

    private enum ProgramState: Equatable {
        /// No inventory on this link yet.
        case unknown
        case absent
        case running(pid: Int?)
        case restarting
        case finished
    }

    /// How long a CLOSE waits for the event that explains it. The core sends the
    /// event first on the same connection (`runtime.rs` `record_finish`), so only
    /// this side's scheduling stands between them. A CLOSE nothing explains then
    /// reads as a session that ended, which offers Reattach.
    private static let programEndGrace: Duration = .seconds(2)

    private func programState(of address: String) -> ProgramState {
        guard hasInventory else { return .unknown }
        guard let record = records.first(where: { $0.address == address }) else { return .absent }
        if record.hasFinished { return .finished }
        return record.isRestarting ? .restarting : .running(pid: record.pid)
    }

    /// What an attach is about to join. A Terminal between programs takes none
    /// until its new shell, so opening one waits here.
    private func programToAttach(
        at address: String, handler: TerminalSessionHandler
    ) async throws -> ProgramState {
        while true {
            try checkStillWaiting()
            let state = programState(of: address)
            switch state {
            case .finished:
                throw TerminalProgramEnd.finished
            case .restarting:
                handler.programWasLost()
                await nextProgramChange(before: nil)
            case .unknown, .absent, .running:
                return state
            }
        }
    }

    /// The core closed an attach on `program`, or refused one. Returning means
    /// nothing explains it.
    private func followProgram(
        at address: String, attachedTo program: ProgramState, handler: TerminalSessionHandler
    ) async throws {
        var deadline: ContinuousClock.Instant? = .now + Self.programEndGrace
        while true {
            try checkStillWaiting()
            switch programState(of: address) {
            case .finished:
                throw TerminalProgramEnd.finished
            case .absent:
                // Removed, unless this Terminal was never listed to begin with.
                if case .running = program { throw TerminalProgramEnd.finished }
                if deadline == nil { throw TerminalProgramEnd.finished }
                return
            case .restarting:
                handler.programWasLost()
                deadline = nil
            case .running(let pid):
                // Another process means the restart went by before this CLOSE.
                if deadline == nil { throw TerminalProgramEnd.restarted }
                if case .running(let attached) = program, attached != pid {
                    throw TerminalProgramEnd.restarted
                }
            case .unknown:
                break
            }
            if let deadline, .now >= deadline { return }
            await nextProgramChange(before: deadline)
        }
    }

    private func checkStillWaiting() throws {
        try Task.checkCancellation()
        guard !hasEnded else { throw TransportError.cancelled }
        if case .failed(let failure) = status { throw failure }
    }

    private func nextProgramChange(before deadline: ContinuousClock.Instant?) async {
        let id = UUID()
        let timer = deadline.map { deadline in
            Task { [weak self] in
                try? await Task.sleep(until: deadline, clock: .continuous)
                self?.programWaiters.removeValue(forKey: id)?.resume()
            }
        }
        defer { timer?.cancel() }
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume()
                } else {
                    programWaiters[id] = continuation
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.programWaiters.removeValue(forKey: id)?.resume()
            }
        }
    }

    private func wakeProgramWaiters() {
        let waiters = programWaiters.values
        programWaiters = [:]
        for waiter in waiters { waiter.resume() }
    }

    package func imageStager(beside paneID: String, keepingTo corePin: TerminalCorePin) -> ImageStager {
        let session = session
        return { image, reporter in
            let transport = try await session.withTransport { $0 }
            guard try await transport.stagesThroughCore() else {
                return try await transport.hostServices.stageImage(image) { progress in
                    await reporter.report(progress)
                }
            }
            let source = HerdrCoreStaging.Source(image)
            return try StagedImage(path: try await self.put(source, beside: paneID, keepingTo: corePin, reporter))
        }
    }

    package func fileStager(beside paneID: String, keepingTo corePin: TerminalCorePin) -> FileStager {
        let session = session
        return { file, reporter in
            let transport = try await session.withTransport { $0 }
            guard try await transport.stagesThroughCore() else {
                return try await transport.hostServices.stageFile(file) { progress in
                    await reporter.report(progress)
                }
            }
            let source = HerdrCoreStaging.Source(file)
            return try StagedFile(path: try await self.put(source, beside: paneID, keepingTo: corePin, reporter))
        }
    }

    /// `terminal.put` goes by an address, which means another Terminal on any core
    /// but the one `corePin` keeps to (ADR 0031). It is one call, so its progress is
    /// nothing until the core has answered.
    private func put(
        _ source: HerdrCoreStaging.Source, beside paneID: String, keepingTo corePin: TerminalCorePin,
        _ reporter: AttachmentStageProgressReporter
    ) async throws -> String {
        guard admits(corePin) else { throw TransportError.herdrCoreTerminalGone }
        let core = inventoryCore
        let transport = try await session.withTransport(servingCore: core) { $0 }
        await reporter.report(AttachmentStageProgress(transferredBytes: 0, totalBytes: source.byteCount))
        let path = try await transport.putFile(source, terminal: paneID, coreID: core)
        await reporter.report(AttachmentStageProgress(transferredBytes: source.byteCount, totalBytes: source.byteCount))
        return path
    }

    package func sessionFileReader() -> SessionFileReader {
        let session = session
        return { range in
            let path = RemoteFilePath.windowsForSFTP(range.path)
            if path == range.path {
                return try await session.withTransport { $0.hostServices }.readFileSlice(range)
            }
            let normalized = RemoteFileRange(
                path: path,
                offset: range.offset,
                maxBytes: range.maxBytes,
                bytesInFlight: range.bytesInFlight,
                skipFileSize: range.skipFileSize)
            return try await session.withTransport { $0.hostServices }.readFileSlice(normalized)
        }
    }

    package func modelContextWindowResolver() -> ModelContextWindowResolver {
        let session = session
        return { [weak self] selector in
            guard AgentModelProbe.isValidSelector(selector) else { return nil }
            let windows = await MainActor.run {
                self?.kernel == HerdrCoreLocator.windowsKernel || self?.isNativeWindows() == true
            }
            guard !windows else { return nil }
            let script = Data(
                "LC_ALL=C\nexport LC_ALL\n\(HerdrHostPath.pathExport)\nexec omp models ls \(selector) --json\n"
                    .utf8)
            let result = try await session.withTransport { transport -> GitExecResult? in
                guard try await transport.hostServices.hostPlatform() == .posix else { return nil }
                return try await transport.runAgentDiscovery(.posixScript(script))
            }
            guard let result, result.exitStatus == 0 else { return nil }
            return AgentModelProbe.contextWindow(in: result.stdout, selector: selector)
        }
    }

    // MARK: Chat

    /// Moves with each status, turn or foreground event of the Terminal, each change
    /// to its session or pick label, each fresh inventory, since those events may
    /// have been missed, and each leak check that found something, since a reason
    /// names what the core carries. Chat checks the Agent's process again when it
    /// moves (ADR 0034).
    package func sessionEventRevision(of address: String) -> UInt64 {
        inventoryReplacements &+ leakAnswers &+ (sessionEventCounts[address] ?? 0)
    }

    /// Keys Chat's cache: nil before the first link named its core.
    package var chatCacheScope: String? {
        memory.coreID(for: host.id).map { ChatCacheKey.coreScope(session: host.sessionName, coreID: $0) }
    }

    /// One check of the Agent's process: at most one exec reads its processes, then
    /// its program's own evidence adds reads, such as Droid's second exec and one
    /// read per rollout a Codex holds (ADR 0034).
    package func checkChatSession(paneID: String, program: ChatProgram) async throws -> ChatSessionEvidence {
        // No inventory is no evidence either way: a Chat keeps what it shows and
        // the snapshot's fresh inventory asks again. A Send here says it couldn't
        // check.
        guard hasInventory else { throw TransportError.cancelled }
        // An Agent that left has no process to look at, and nothing it left says
        // which conversation it was in. Its Chat says what became of it.
        guard departedAgentsByPane[paneID] == nil else { throw TransportError.cancelled }
        guard let record = terminalRecord(at: paneID) else { return .unavailable(chatCannotTell(program)) }
        return try await chatBinder(paneID: paneID, program: program, core: inventoryCore)
            .check(record, coreCarries: leakedEnvironmentNames)
    }

    /// What Chat says when nothing names the session, in this Host's form.
    package func chatCannotTell(_ program: ChatProgram) -> ChatUnavailableReason {
        HerdrCoreHostSystem(kernel: kernel).cannotTellSession(program)
    }

    package func droidDialogTarget(paneID: String) async throws -> DroidDialogTarget? {
        try await chatInputTarget(paneID: paneID, program: .droid)
    }

    package func chatInputTarget(paneID: String, program: ChatProgram) async throws -> DroidDialogTarget? {
        guard program.pinsComposerToSession, hasInventory, departedAgentsByPane[paneID] == nil, let scope = chatCacheScope else { return nil }
        let record: HerdrCoreTerminalRecord
        if let fresh = HerdrCoreFreshTerminalContext.record, fresh.address == paneID {
            record = fresh
        } else {
            record = try await readTerminalRecord(at: paneID)
        }
        let target = try await chatBinder(paneID: paneID, program: program, core: inventoryCore)
            .droidDialogTarget(record, scope: scope + "/" + paneID)
        return chatCacheScope == scope ? target : nil
    }

    package func claudePermissionLaunch(paneID: String) async throws -> ClaudePermissionMode.Launch? {
        guard hasInventory, departedAgentsByPane[paneID] == nil else { return nil }
        let core = inventoryCore
        let record = try await inventoryTransport().terminalRecord(paneID)
        let binder = chatBinder(paneID: paneID, program: .claude, core: core)
        let ask = HerdrCoreSessionBinder.ProcessAsk(
            namesOf: [ChatTranscriptOffVariable.childSession.rawValue],
            arguments: ClaudePermissionMode.argumentWords + binder.processAsk.arguments,
            preservesArgumentOrder: true)
        guard let tree = try await binder.readTerminalProcesses(of: record, ask: ask),
            let pid = binder.agentProcess(in: tree), let facts = tree.facts[pid], inventoryCore == core
        else { return nil }
        return ClaudePermissionMode.Launch(pid: pid, facts: facts)
    }

    package func agyProcessIDs(paneID: String) async throws -> [Int] {
        guard hasInventory, departedAgentsByPane[paneID] == nil else { return [] }
        let core = inventoryCore
        let record = try await inventoryTransport().terminalRecord(paneID)
        let binder = chatBinder(paneID: paneID, program: .agy, core: core)
        guard let tree = try await binder.readTerminalProcesses(of: record, ask: .init()),
            binder.agentProcess(in: tree) != nil, inventoryCore == core
        else { return [] }
        return tree.facts.keys.compactMap { Int($0) }
    }

    private func chatBinder(paneID: String, program: ChatProgram, core: String?) -> HerdrCoreSessionBinder {
        let session = session
        return HerdrCoreSessionBinder(
            program: program,
            processes: { request in
                try await session.withTransport { try await $0.readProcesses(request) }
            },
            foregroundDroid: { pid, start, home, cwd in
                try await session.withTransport { try await $0.hostServices.foregroundDroid(pid: pid, start: start, home: home, cwd: cwd) }
            },
            files: chatHostFiles(),
            clearLabels: { stale in
                try await self.clearStaleLabels(stale, at: paneID, on: core)
            },
            currentLabels: {
                await self.terminalLabels(at: paneID, on: core)
            },
            isDroppedPick: { value in
                await self.isDropped(value, at: paneID)
            },
            hostSystem: HerdrCoreHostSystem(kernel: kernel))
    }

    /// What the user could confirm for this Agent, on request (ADR 0034).
    package func chatCandidates(paneID: String, program: ChatProgram) async throws -> ChatCandidatesAnswer {
        guard hasInventory, departedAgentsByPane[paneID] == nil else { throw TransportError.cancelled }
        guard let record = terminalRecord(at: paneID) else { return .noProcess }
        let core = inventoryCore
        let answer = try await chatBinder(paneID: paneID, program: program, core: core).candidates(of: record)
        guard case .listed(var list) = answer else { return answer }
        list.core = core
        return .listed(list)
    }

    /// Stores a confirmed candidate as the Terminal's label, on the core its listing
    /// came from. An answer that never comes throws
    /// `.coreMutationOutcomeUnknown`, and nothing here sends it again.
    package func writeChatPick(_ candidate: ChatSessionCandidate, of list: ChatSessionCandidates, paneID: String) async throws {
        guard
            let value = HerdrCoreSessionHint.pickLabelValue(
                session: candidate.sessionID, file: candidate.file, pid: list.pid, start: list.start)
        else { throw TransportError.cancelled }
        let transport = try await session.withTransport(servingCore: list.core) { $0 }
        droppedPicks[paneID]?.remove(value)
        let params = JSONValue.object([
            "terminal": .string(paneID),
            "labels": .object([HerdrCoreSessionHint.pickLabel: .string(value)]),
        ])
        _ = try await transport.call("terminal.label", params: params, isMutation: true)
        // The core's own event may lag, and the check after this reads the record.
        setPickLabel(value, at: paneID, on: list.core)
    }

    /// An Agent that left for a shell ends its Chat in the pass that would have asked
    /// for a check, so its pick's label gets one of its own. The check judges it: a
    /// suspended Agent also hands the shell the foreground, and its process still
    /// holds the pick.
    package func settleChatPick(paneID: String, program: ChatProgram) {
        guard terminalRecord(at: paneID)?.labels[HerdrCoreSessionHint.pickLabel] != nil else { return }
        Task { [weak self] in
            _ = try? await self?.checkChatSession(paneID: paneID, program: program)
        }
    }

    /// The removal a send guard's verdict started last.
    package private(set) var pickRemoval: Task<Void, Never>?

    /// A send guard's verdict: this device stops adopting the label at once, whether
    /// or not the removal gets through, and a later check removes it again if not. A
    /// removal that failed leaves the label in the record for that check to find. Between
    /// links there is no record, and the value the last one held is what the next
    /// inventory is held against.
    package func dropChatPick(paneID: String, scope: String?, program: ChatProgram) {
        guard chatCacheScope == scope else { return }
        guard
            let value = terminalRecord(at: paneID)?.labels[HerdrCoreSessionHint.pickLabel]
                ?? pickLabelsBetweenLinks[paneID]
        else {
            if program == .pi { dropLaunchHint(paneID: paneID) }
            return
        }
        droppedPicks[paneID, default: []].insert(value)
        let core = inventoryCore
        pickRemoval = Task { [weak self] in
            guard let self else { return }
            guard (try? await self.clearStaleLabels([HerdrCoreSessionHint.pickLabel: value], at: paneID, on: core)) != nil
            else { return }
            // A value no longer remembered was reported gone or confirmed here since,
            // so the label held now is newer than this removal.
            if self.droppedPicks[paneID]?.contains(value) == true,
                self.terminalLabels(at: paneID, on: core)?[HerdrCoreSessionHint.pickLabel] == value
            {
                self.setPickLabel(nil, at: paneID, on: core)
            }
        }
    }

    /// A pick or launch hint a send guard dropped on this device.
    private func isDropped(_ value: String, at paneID: String) -> Bool {
        droppedPicks[paneID]?.contains(value) == true || droppedLaunchHints[paneID]?.contains(value) == true
    }

    /// A Pi bound by the id Heeler started it with, which `/new` left behind: no
    /// device adopts it again (ADR 0034).
    private func dropLaunchHint(paneID: String) {
        guard let value = terminalRecord(at: paneID)?.labels[HerdrCoreLaunch.sessionHintLabel] else { return }
        droppedLaunchHints[paneID, default: []].insert(value)
        let core = inventoryCore
        pickRemoval = Task { [weak self] in
            try? await self?.clearStaleLabels([HerdrCoreLaunch.sessionHintLabel: value], at: paneID, on: core)
        }
    }

    /// Takes the core's word for what a Terminal's pick label holds. A label this
    /// device sets ahead of the core's event says nothing about it, so it does not
    /// come through here.
    private func forgetDroppedPicks(at terminal: String, except held: String?) {
        guard let dropped = droppedPicks[terminal] else { return }
        let kept = dropped.filter { $0 == held }
        droppedPicks[terminal] = kept.isEmpty ? nil : kept
    }

    private func setPickLabel(_ value: String?, at paneID: String, on core: String?) {
        setLabel(HerdrCoreSessionHint.pickLabel, to: value, at: paneID, on: core)
    }

    private func setLabel(_ key: String, to value: String?, at paneID: String, on core: String?) {
        guard !hasEnded, var labels = terminalLabels(at: paneID, on: core) else { return }
        labels[key] = value
        apply(.labels(terminal: paneID, labels))
    }

    /// The Terminal's labels while these records are still the core's a check began on.
    private func terminalLabels(at paneID: String, on core: String?) -> [String: String]? {
        guard inventoryCore == core else { return nil }
        return terminalRecord(at: paneID)?.labels
    }

    /// Removes the labels a check found stale, except any that has changed since,
    /// which is the next Agent's own. `terminal.label` replaces by name with no
    /// compare, so a label the core took within one round trip of this call still
    /// goes, and only that Agent's next write brings it back (herdr compatibility).
    package func clearStaleLabels(_ stale: [String: String], at paneID: String, on core: String?) async throws {
        // The check takes a while, and this record is the core's it began on.
        let transport = try await session.withTransport(servingCore: core) { $0 }
        let current = terminalLabels(at: paneID, on: core)
        let names = stale.keys.filter { current?[$0] == stale[$0] }
        guard !names.isEmpty else { return }
        let params = JSONValue.object([
            "terminal": .string(paneID),
            "labels": .object(Dictionary(uniqueKeysWithValues: names.map { ($0, JSONValue.string("")) })),
        ])
        _ = try await transport.call("terminal.label", params: params, isMutation: true)
    }

    /// The folders Heeler's extension goes in on this native Windows Host: one SFTP
    /// listing, for Oh My Pi's profiles (ADR 0033).
    package func windowsExtensionFolders() async throws -> [String] {
        let transport = try await session.withTransport { $0 }
        guard let home = await transport.locatedWindowsHome() else {
            throw TransportError.hostFeatureUnavailable(feature: String(localized: "Heeler's extension on this Host"))
        }
        let services = transport.hostServices
        let profiles = RemoteFilePath.join(RemoteFilePath.windowsForSFTP(home), ".omp", "profiles")
        let listing = try await services.listFiles(
            RemoteFileListingRequest(directory: profiles, kinds: [.directory, .symlink]))
        var names: [String] = []
        for entry in listing?.entries ?? [] where HerdrCoreWindowsExtensions.isProfileName(entry.name) {
            if entry.status.kind == .symlink {
                let target = try await services.fileStatus(atPath: RemoteFilePath.join(profiles, entry.name))
                guard target?.kind == .directory else { continue }
            }
            names.append(entry.name)
        }
        return HerdrCoreWindowsExtensions.folders(home: home, profiles: names)
    }

    /// One `file.write` for `folder`, on the core this projection serves right now.
    package func writeWindowsExtension(_ contents: Data, to folder: String) async throws {
        let transport = try await session.withTransport(servingCore: inventoryCore) { $0 }
        let params = HerdrCoreWindowsExtensions.writeParams(folder: folder, contents: contents)
        let result = try await transport.call("file.write", params: params, isMutation: true)
        guard result["bytes"] == .number(Double(contents.count)) else {
            throw TransportError.hostFeatureUnavailable(feature: String(localized: "Heeler's extension in \(folder)"))
        }
    }

    package func chatHostFiles() -> ChatHostFiles {
        let session = session
        var files = ChatHostFiles(
            status: { path in
                try await session.withTransport { $0.hostServices }
                    .fileStatus(atPath: RemoteFilePath.windowsForSFTP(path))
            },
            list: { request in
                let normalized = RemoteFileListingRequest(
                    directory: RemoteFilePath.windowsForSFTP(request.directory),
                    kinds: request.kinds,
                    namePrefix: request.namePrefix,
                    nameSuffixes: request.nameSuffixes,
                    nameContains: request.nameContains,
                    maximumEntries: request.maximumEntries,
                    maximumScanned: request.maximumScanned)
                return try await session.withTransport { $0.hostServices }.listFiles(normalized)
            },
            read: { range in
                let normalized = RemoteFileRange(
                    path: RemoteFilePath.windowsForSFTP(range.path),
                    offset: range.offset,
                    maxBytes: range.maxBytes,
                    bytesInFlight: range.bytesInFlight,
                    skipFileSize: range.skipFileSize)
                return try await session.withTransport { $0.hostServices }.readHostFileRange(normalized)
            },
            // Chat reads over SFTP, in the form that opens.
            home: {
                RemoteFilePath.windowsForSFTP(try await session.withTransport { $0 }.homeDirectory())
            },
            queryDevin: { query in try await session.withTransport { $0.hostServices }.queryDevin(query) },
            queryOpenCode: { query in
                try await session.withTransport { $0.hostServices }.queryOpenCode(query)
            },
            queryGrokStore: { query in
                try await session.withTransport { $0.hostServices }.queryGrokStore(query)
            },
            // A core Host's Accounts are in the Host Helper's Account file (ADR 0033).
            accountDirectories: { kind in
                let host = try await session.withTransport { $0.hostHelperHost }
                let data = try await HostHelperFiles(host: host).readUsageAccountFile()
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
        files.scanCommands = { request in
            try await session.withTransport { $0.hostServices }.scanCommands(request)
        }
        files.readHeadAndTail = { path, headBytes, tailBytes, expectedSize in
            try await session.withTransport { $0.hostServices }.readHostFileHeadAndTailResult(
                path: RemoteFilePath.windowsForSFTP(path),
                headBytes: headBytes,
                tailBytes: tailBytes,
                expectedSize: expectedSize)
        }
        return files
    }

    package func remoteHomeDirectory() async throws -> String {
        try await session.withTransport { $0 }.homeDirectory()
    }

    package func listRemoteDirectories(at path: String) async throws -> RemoteDirectoryListing {
        try await session.withTransport { $0.hostServices }
            .listDirectories(at: RemoteFilePath.windowsForSFTP(path))
    }

    package func makeRemoteDirectory(at path: String) async throws {
        try await session.withTransport { $0.hostServices }
            .makeDirectories(at: RemoteFilePath.windowsForSFTP(path))
    }

    package func withHostServices<Value: Sendable>(
        _ operation: @escaping @Sendable (any HostServices) async throws -> Value
    ) async throws -> Value {
        try await operation(try await session.withTransport { $0.hostServices })
    }

    /// One variable of one process on the Host, unavailable with no connection.
    package func processVariable(_ name: String, pid: Int) async -> HostProcessReader.Variable {
        guard let transport = try? await session.withTransport({ $0 }) else { return .unavailable }
        return await transport.processVariable(name, pid: pid)
    }

    /// The plugin's files belong to Herdr TUI Hosts, and its surfaces say so.
    package func withNotificationTransport<Value: Sendable>(
        _ operation: @escaping @Sendable (any Transport) async throws -> Value
    ) async throws -> Value {
        throw HeelerPluginUnavailableError.herdrCore
    }
}

extension HerdrCoreConsoleProjection: AmpChatProjection {
    package func ampPluginLocation(in pane: String) async throws -> AmpPluginLocation {
        guard kernel == HerdrCoreLocator.linuxKernel || kernel == HerdrCoreLocator.macOSKernel,
            hasInventory, departedAgentsByPane[pane] == nil, let core = inventoryCore
        else { throw AmpChatProblem.unidentified }
        let before: HerdrCoreTerminalRecord
        do {
            before = try await readTerminalRecord(at: pane)
        } catch let failure as HerdrAPIError where failure.code == "not_found" {
            throw AmpChatProblem.unidentified
        } catch TransportError.herdrCoreInventoryStale {
            throw AmpChatProblem.changed
        }
        guard inventoryCore == core,
            HerdrCoreAgentRule.agent(in: before)?.kind == ChatProgram.amp.rawValue,
            let foregroundPID = before.foreground?.pid, foregroundPID > 0
        else { throw AmpChatProblem.unidentified }
        let binder = chatBinder(paneID: pane, program: .amp, core: core)
        let ask = HerdrCoreSessionBinder.ProcessAsk(values: ["HOME", "XDG_CONFIG_HOME"])
        guard let tree = try await binder.readTerminalProcesses(of: before, ask: ask),
            let pidString = binder.ampProcess(in: tree, foreground: before.foreground),
            let pid = Int(pidString), pid > 0,
            let fact = tree.facts[pidString],
            let place = AmpPluginLocation(pid: pid, facts: fact, serverInstance: core)
        else { throw AmpChatProblem.unidentified }
        let after: HerdrCoreTerminalRecord
        do {
            after = try await readTerminalRecord(at: pane)
        } catch let failure as HerdrAPIError where failure.code == "not_found" {
            throw AmpChatProblem.changed
        } catch TransportError.herdrCoreInventoryStale {
            throw AmpChatProblem.changed
        }
        guard inventoryCore == core,
            HerdrCoreAgentRule.agent(in: after)?.kind == ChatProgram.amp.rawValue,
            after.foreground?.pid == foregroundPID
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
        let result: Value
        do {
            result = try await session.withTransport(servingCore: place.serverInstance) { transport in
                try await operation(transport.hostServices)
            }
        } catch TransportError.herdrCoreInventoryStale {
            throw AmpChatProblem.changed
        }
        guard try await ampPluginLocation(in: pane) == place else { throw AmpChatProblem.changed }
        return result
    }
}
