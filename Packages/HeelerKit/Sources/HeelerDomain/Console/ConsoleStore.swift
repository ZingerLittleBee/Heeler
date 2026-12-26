import Foundation
import Observation
import Synchronization
import HeelerExtensionCore
import HeelerCore
import HeelerChatCore
import HeelerTransport

/// The Console aggregate: reconciles the Host catalog and publishes one
/// Agent list with Pin and status-priority ordering across every Server Kind. Each ConsoleHostProjection
/// owns its own convergence, retry, snippets and Host-scoped RPC behavior.
/// How a close or a removal ended, for the Console to say with its screen gone.
package struct ConsoleOutcomeNotice: Identifiable, Equatable {
    package let id = UUID()
    package let title: String
    package let message: String

    package init(
        title: String,
        message: String
    ) {
        self.title = title
        self.message = message
    }
}

@MainActor
@Observable
package final class ConsoleStore {
    package struct AgentStatusUpdate: Sendable, Equatable {
        package let status: AgentStatus?
        package let liveUpdatesAvailable: Bool
        /// The Host connection the status came over; a new one may follow
        /// turns that ran while no connection could see them.
        package var connectionGeneration: UInt64? = nil
        package var isWorkingInBackgroundOnly = false

        package init(
            status: AgentStatus?,
            liveUpdatesAvailable: Bool,
            connectionGeneration: UInt64? = nil,
            isWorkingInBackgroundOnly: Bool = false
        ) {
            self.status = status
            self.liveUpdatesAvailable = liveUpdatesAvailable
            self.connectionGeneration = connectionGeneration
            self.isWorkingInBackgroundOnly = isWorkingInBackgroundOnly
        }
    }

    package private(set) var agents: [ConsoleAgent] = []
    /// Who `agents` lists. A view that only asks whether an Agent is there
    /// reads this, and is left alone by every change to what an Agent is doing.
    package private(set) var listedAgentIDs: Set<ConsoleAgent.ID> = []
    /// Agents off the list whose program was lost or ended. Only a detail
    /// already open on one reads them, through `detailAgent(for:)`.
    package private(set) var departedAgents: [ConsoleAgent] = []
    package let endedResumes = EndedAgentResumes()
    package private(set) var terminals: [ConsoleTerminal] = []
    /// See `sceneDidEnd`.
    @ObservationIgnored private var endedScenes: Set<UUID> = []
    @ObservationIgnored private var piModelSwitchers: [ConsoleAgent.ID: PiModelSwitcher] = [:]
    @ObservationIgnored private var closingAgentIDs: Set<ConsoleAgent.ID> = []
    package private(set) var pendingAgentClose: PendingAgentClose?
    package private(set) var pendingStash: PendingStash?
    @ObservationIgnored private var stashTask: Task<Void, Never>?
    @ObservationIgnored private var deferredCloseTask: Task<Void, Never>?
    @ObservationIgnored private var deferredCloseSessionEnrichTask: Task<Void, Never>?
    @ObservationIgnored private var deferredClosePreviouslyDoneIDs: Set<ResumableConversation.ID> = []
    @ObservationIgnored private var deferredCloseDidToggleDone = false
    @ObservationIgnored private var committingDeferredCloseAgents: [ConsoleAgent.ID: ConsoleAgent] = [:]
    @ObservationIgnored private var committingDeferredCloseInFlight: Set<ConsoleAgent.ID> = []
    private struct StashCloseConfirmation {
        let pending: PendingAgentClose
        let generation: UInt64?
        var awaitedFreshReport: Bool
    }
    @ObservationIgnored private var deferredCloseAwaitingRecovery:
        [ConsoleAgent.ID: (pending: PendingAgentClose, previouslyDone: Set<ResumableConversation.ID>)] = [:]
    @ObservationIgnored private var stashCloseAwaitingConfirmation: [ConsoleAgent.ID: StashCloseConfirmation] = [:]
    @ObservationIgnored private var deferredCloseBackgroundToken: BackgroundExecutionToken?
    private struct AgentViewer {
        let agent: ConsoleAgent.ID
        let scene: UUID?
    }
    /// See `setAgentShown`.
    @ObservationIgnored private var agentViewers: [UUID: AgentViewer] = [:]
    @ObservationIgnored private var hostStates: [Host.ID: HostRuntimeState] = [:]

    package var hostRuntimeStates: [Host.ID: HostRuntimeState] {
        access(keyPath: \.hostRuntimeStates)
        return hostStates
    }

    package var hostStatuses: [Host.ID: EventsSessionStatus] {
        access(keyPath: \.hostStatuses)
        var result: [Host.ID: EventsSessionStatus] = [:]
        result.reserveCapacity(hostStates.count)
        for (id, state) in hostStates {
            if let status = state.status { result[id] = status }
        }
        return result
    }

    package var hostStandingFailures: [Host.ID: TransportError] {
        access(keyPath: \.hostStandingFailures)
        var result: [Host.ID: TransportError] = [:]
        result.reserveCapacity(hostStates.count)
        for (id, state) in hostStates {
            if let failure = state.standingFailure { result[id] = failure }
        }
        return result
    }

    package var hostLatencies: [Host.ID: Duration] {
        access(keyPath: \.hostLatencies)
        var result: [Host.ID: Duration] = [:]
        result.reserveCapacity(hostStates.count)
        for (id, state) in hostStates {
            if let latency = state.latency { result[id] = latency }
        }
        return result
    }

    package var hostsCheckingConnection: Set<Host.ID> {
        access(keyPath: \.hostsCheckingConnection)
        var result: Set<Host.ID> = []
        for (id, state) in hostStates where state.isCheckingConnection {
            result.insert(id)
        }
        return result
    }

    package var hostRouteIDs: [Host.ID: HostRoute.ID] {
        access(keyPath: \.hostRouteIDs)
        var result: [Host.ID: HostRoute.ID] = [:]
        result.reserveCapacity(hostStates.count)
        for (id, state) in hostStates {
            if let routeID = state.routeID { result[id] = routeID }
        }
        return result
    }

    package var hostSyncErrors: [Host.ID: String] {
        access(keyPath: \.hostSyncErrors)
        var result: [Host.ID: String] = [:]
        result.reserveCapacity(hostStates.count)
        for (id, state) in hostStates {
            if let error = state.syncError { result[id] = error }
        }
        return result
    }

    package var hostCoreEnvironmentNotices: [Host.ID: HerdrCoreEnvironmentNotice] {
        access(keyPath: \.hostCoreEnvironmentNotices)
        var result: [Host.ID: HerdrCoreEnvironmentNotice] = [:]
        result.reserveCapacity(hostStates.count)
        for (id, state) in hostStates {
            if let notice = state.coreEnvironmentNotice { result[id] = notice }
        }
        return result
    }

    package private(set) var coreStatusExplanations: [ConsoleAgent.ID: HerdrCoreStatusExplanation] = [:]
    package let harnessEdits: HarnessConfigEditStore
    package let doneConversations: ResumeDoneStore
    private let hostHelperBundle: @Sendable () throws -> HostHelperBundle

    package var hostConnectionGenerations: [Host.ID: UInt64] {
        access(keyPath: \.hostConnectionGenerations)
        var result: [Host.ID: UInt64] = [:]
        result.reserveCapacity(hostStates.count)
        for (id, state) in hostStates {
            if let generation = state.connectionGeneration { result[id] = generation }
        }
        return result
    }

    package var hostsAwaitingSnapshot: Set<Host.ID> {
        access(keyPath: \.hostsAwaitingSnapshot)
        var result: Set<Host.ID> = []
        for (id, state) in hostStates where state.snapshotPhase.isAwaitingInitial {
            result.insert(id)
        }
        return result
    }

    package private(set) var panesAwaitingForeground: Set<ConsoleAgent.ID> = []
    package var hostsAwaitingAgentSnapshot: Set<Host.ID> {
        var result = hostsAwaitingSnapshot
        access(keyPath: \.hostStatuses)
        for id in panesAwaitingForeground where hostStates[id.hostID]?.status == .connected {
            result.insert(id.hostID)
        }
        return result
    }

    package var hostsAwaitingFreshSnapshot: Set<Host.ID> {
        access(keyPath: \.hostsAwaitingFreshSnapshot)
        var result: Set<Host.ID> = []
        for (id, state) in hostStates where state.snapshotPhase.isAwaitingFresh {
            result.insert(id)
        }
        return result
    }

    package var workspacesByHost: [Host.ID: [ConsoleWorkspace]] {
        access(keyPath: \.workspacesByHost)
        var result: [Host.ID: [ConsoleWorkspace]] = [:]
        result.reserveCapacity(hostStates.count)
        for (id, state) in hostStates {
            if let workspaces = state.workspaces { result[id] = workspaces }
        }
        return result
    }
    @ObservationIgnored package private(set) var workspacesRevision: UInt64 = 0

    package var workspaceFallbackDirectories: [Host.ID: [String: String]] {
        access(keyPath: \.workspaceFallbackDirectories)
        var result: [Host.ID: [String: String]] = [:]
        result.reserveCapacity(hostStates.count)
        for (id, state) in hostStates {
            if let dirs = state.workspaceFallbackDirectories { result[id] = dirs }
        }
        return result
    }

    package private(set) var outcomeNotices: [ConsoleOutcomeNotice] = []
    package private(set) var removedWorktreesByAgent: [
        ConsoleAgent.ID: WorktreeRemovalReceipt
    ] = [:]

    package var hostPlatforms: [Host.ID: HostPlatform] {
        access(keyPath: \.hostPlatforms)
        var result: [Host.ID: HostPlatform] = [:]
        result.reserveCapacity(hostStates.count)
        for (id, state) in hostStates {
            if let platform = state.platform { result[id] = platform }
        }
        return result
    }

    package var hostDesktopAppNaming: [Host.ID: HerdrAppNaming] {
        access(keyPath: \.hostDesktopAppNaming)
        var result: [Host.ID: HerdrAppNaming] = [:]
        result.reserveCapacity(hostStates.count)
        for (id, state) in hostStates {
            if let naming = state.desktopAppNaming { result[id] = naming }
        }
        return result
    }

    package var hostCoreKernels: [Host.ID: String] {
        access(keyPath: \.hostCoreKernels)
        var result: [Host.ID: String] = [:]
        result.reserveCapacity(hostStates.count)
        for (id, state) in hostStates {
            if let kernel = state.coreKernel { result[id] = kernel }
        }
        return result
    }

    package var hostCores: [Host.ID: String] {
        access(keyPath: \.hostCores)
        var result: [Host.ID: String] = [:]
        result.reserveCapacity(hostStates.count)
        for (id, state) in hostStates {
            if let core = state.core { result[id] = core }
        }
        return result
    }

    package var hostCapabilities: [Host.ID: HostCapabilities] {
        access(keyPath: \.hostCapabilities)
        var result: [Host.ID: HostCapabilities] = [:]
        result.reserveCapacity(hostStates.count)
        for (id, state) in hostStates {
            if let capabilities = state.capabilities { result[id] = capabilities }
        }
        return result
    }

    package private(set) var hostIssues: [ConsoleHostStatusPresentation] = []
    package private(set) var machineIssues: [ConsoleHostStatusPresentation] = []
    package private(set) var chatDisplayAgents: [ConsoleAgent] = []
    @ObservationIgnored package private(set) var chatDisplayAgentsRevision: UInt64 = 0
    package private(set) var savedChatEntries: [ConsoleAgent.ID: HostReadiness] = [:]
    package private(set) var offlineSavedAgentIDs: Set<ConsoleAgent.ID> = []

    package var recoveryGraceHostIDs: Set<Host.ID> {
        access(keyPath: \.recoveryGraceHostIDs)
        var result: Set<Host.ID> = []
        for (id, state) in hostStates where state.isInRecoveryGrace {
            result.insert(id)
        }
        return result
    }

    package var savedWorkspaceStructures: [Host.ID: [ChatCachedWorkspace]] {
        access(keyPath: \.savedWorkspaceStructures)
        var result: [Host.ID: [ChatCachedWorkspace]] = [:]
        result.reserveCapacity(hostStates.count)
        for (id, state) in hostStates {
            if let structure = state.savedWorkspaceStructure { result[id] = structure }
        }
        return result
    }
    @ObservationIgnored package private(set) var savedWorkspaceStructuresRevision: UInt64 = 0

    @ObservationIgnored private var skillsCache: [SkillsCacheKey: [AgentSkill]] = [:]
    /// Each Server entry's last Resume list. It outlives a reconnect, since
    /// the sheet scans again behind it, and goes with the entry or a memory
    /// warning.
    @ObservationIgnored package let resumeLists = ResumeListCache()
    /// Counts the asks for a Host's Agent kinds and Templates in the order
    /// they start (`HostRuntimeState.agentDetection`). Never reset, since an
    /// ask outlives a memory warning.
    @ObservationIgnored private var agentDetectionAsks: UInt64 = 0
    private struct AccountDirectoriesCacheKey: Hashable {
        let hostID: Host.ID
        let generation: UInt64
        let revision: UInt64
        let kind: SupportedAgentKind
    }

    @ObservationIgnored private var accountDirectoriesCache:
        [AccountDirectoriesCacheKey: (directories: [String], loadedAt: ContinuousClock.Instant)] = [:]
    @ObservationIgnored private var accountDirectoriesInFlight:
        [AccountDirectoriesCacheKey: Task<[String], any Error>] = [:]
    @ObservationIgnored private var agentStatusObservers: [
        ConsoleAgent.ID: [UUID: AsyncStream<AgentStatusUpdate>.Continuation]
    ] = [:]
    @ObservationIgnored private var lastPublishedAgentStatuses: [
        ConsoleAgent.ID: AgentStatusUpdate
    ] = [:]

    private func updateHostFacet<Field: Equatable, Projection>(
        _ field: WritableKeyPath<HostRuntimeState, Field>,
        notifying keyPath: KeyPath<ConsoleStore, Projection>,
        from next: [Host.ID: Field],
        defaultValue: Field
    ) -> Bool {
        var changed = false
        for (id, state) in hostStates {
            let value = next[id] ?? defaultValue
            if state[keyPath: field] != value {
                changed = true
                break
            }
        }
        guard changed else { return false }
        withMutation(keyPath: keyPath) {
            withMutation(keyPath: \.hostRuntimeStates) {
                for id in hostStates.keys {
                    hostStates[id]?[keyPath: field] = next[id] ?? defaultValue
                }
            }
        }
        return true
    }

    private func updateHostBoolFacet<Projection>(
        _ field: WritableKeyPath<HostRuntimeState, Bool>,
        notifying keyPath: KeyPath<ConsoleStore, Projection>,
        from next: Set<Host.ID>
    ) -> Bool {
        var changed = false
        for (id, state) in hostStates {
            if state[keyPath: field] != next.contains(id) {
                changed = true
                break
            }
        }
        guard changed else { return false }
        withMutation(keyPath: keyPath) {
            withMutation(keyPath: \.hostRuntimeStates) {
                for id in hostStates.keys {
                    hostStates[id]?[keyPath: field] = next.contains(id)
                }
            }
        }
        return true
    }

    private func updateHostField<Field: Equatable, Projection>(
        _ field: WritableKeyPath<HostRuntimeState, Field>,
        for hostID: Host.ID,
        to value: Field,
        notifying keyPath: KeyPath<ConsoleStore, Projection>
    ) -> Bool {
        guard let current = hostStates[hostID], current[keyPath: field] != value else {
            return false
        }
        withMutation(keyPath: keyPath) {
            withMutation(keyPath: \.hostRuntimeStates) {
                hostStates[hostID]?[keyPath: field] = value
            }
        }
        return true
    }

    private func updateAwaitingSnapshot(_ next: Set<Host.ID>) {
        var changed = false
        for (id, state) in hostStates {
            if state.snapshotPhase.isAwaitingInitial != next.contains(id) {
                changed = true
                break
            }
        }
        guard changed else { return }
        withMutation(keyPath: \.hostsAwaitingSnapshot) {
            withMutation(keyPath: \.hostRuntimeStates) {
                for id in hostStates.keys {
                    guard let phase = hostStates[id]?.snapshotPhase else { continue }
                    hostStates[id]?.snapshotPhase = HostRuntimeState.SnapshotPhase(
                        awaitingInitial: next.contains(id),
                        awaitingFresh: phase.isAwaitingFresh
                    )
                }
            }
        }
    }

    private func updateAwaitingFreshSnapshot(_ next: Set<Host.ID>) {
        var changed = false
        for (id, state) in hostStates {
            if state.snapshotPhase.isAwaitingFresh != next.contains(id) {
                changed = true
                break
            }
        }
        guard changed else { return }
        withMutation(keyPath: \.hostsAwaitingFreshSnapshot) {
            withMutation(keyPath: \.hostRuntimeStates) {
                for id in hostStates.keys {
                    guard let phase = hostStates[id]?.snapshotPhase else { continue }
                    hostStates[id]?.snapshotPhase = HostRuntimeState.SnapshotPhase(
                        awaitingInitial: phase.isAwaitingInitial,
                        awaitingFresh: next.contains(id)
                    )
                }
            }
        }
    }

    private func removeHostState(for id: Host.ID) {
        guard let removed = hostStates[id] else { return }
        withMutation(keyPath: \.hostRuntimeStates) {
            if removed.status != nil {
                withMutation(keyPath: \.hostStatuses) { hostStates[id]?.status = nil }
            }
            if removed.standingFailure != nil {
                withMutation(keyPath: \.hostStandingFailures) { hostStates[id]?.standingFailure = nil }
            }
            if removed.latency != nil {
                withMutation(keyPath: \.hostLatencies) { hostStates[id]?.latency = nil }
            }
            if removed.isCheckingConnection {
                withMutation(keyPath: \.hostsCheckingConnection) { hostStates[id]?.isCheckingConnection = false }
            }
            if removed.routeID != nil {
                withMutation(keyPath: \.hostRouteIDs) { hostStates[id]?.routeID = nil }
            }
            if removed.syncError != nil {
                withMutation(keyPath: \.hostSyncErrors) { hostStates[id]?.syncError = nil }
            }
            if removed.coreEnvironmentNotice != nil {
                withMutation(keyPath: \.hostCoreEnvironmentNotices) { hostStates[id]?.coreEnvironmentNotice = nil }
            }
            if removed.connectionGeneration != nil {
                withMutation(keyPath: \.hostConnectionGenerations) { hostStates[id]?.connectionGeneration = nil }
            }
            if removed.snapshotPhase.isAwaitingInitial {
                withMutation(keyPath: \.hostsAwaitingSnapshot) {
                    guard let phase = hostStates[id]?.snapshotPhase else { return }
                    hostStates[id]?.snapshotPhase = HostRuntimeState.SnapshotPhase(
                        awaitingInitial: false,
                        awaitingFresh: phase.isAwaitingFresh
                    )
                }
            }
            if removed.snapshotPhase.isAwaitingFresh {
                withMutation(keyPath: \.hostsAwaitingFreshSnapshot) {
                    guard let phase = hostStates[id]?.snapshotPhase else { return }
                    hostStates[id]?.snapshotPhase = HostRuntimeState.SnapshotPhase(
                        awaitingInitial: phase.isAwaitingInitial,
                        awaitingFresh: false
                    )
                }
            }
            if removed.workspaces != nil {
                withMutation(keyPath: \.workspacesByHost) { hostStates[id]?.workspaces = nil }
                workspacesRevision &+= 1
            }
            if removed.workspaceFallbackDirectories != nil {
                withMutation(keyPath: \.workspaceFallbackDirectories) {
                    hostStates[id]?.workspaceFallbackDirectories = nil
                }
            }
            if removed.platform != nil {
                withMutation(keyPath: \.hostPlatforms) { hostStates[id]?.platform = nil }
            }
            if removed.desktopAppNaming != nil {
                withMutation(keyPath: \.hostDesktopAppNaming) { hostStates[id]?.desktopAppNaming = nil }
            }
            if removed.coreKernel != nil {
                withMutation(keyPath: \.hostCoreKernels) { hostStates[id]?.coreKernel = nil }
            }
            if removed.core != nil {
                withMutation(keyPath: \.hostCores) { hostStates[id]?.core = nil }
            }
            if removed.capabilities != nil {
                withMutation(keyPath: \.hostCapabilities) { hostStates[id]?.capabilities = nil }
            }
            if removed.isInRecoveryGrace {
                withMutation(keyPath: \.recoveryGraceHostIDs) { hostStates[id]?.isInRecoveryGrace = false }
            }
            if removed.savedWorkspaceStructure != nil {
                withMutation(keyPath: \.savedWorkspaceStructures) { hostStates[id]?.savedWorkspaceStructure = nil }
                savedWorkspaceStructuresRevision &+= 1
            }
            hostStates.removeValue(forKey: id)
        }
    }
    @ObservationIgnored package private(set) lazy var rowChanges: AgentRowChanges = {
        let changes = AgentRowChanges(
            reads: { [unowned self] agent in capabilities(for: agent.hostID).rowsReadChanges },
            defersForForegroundLoad: { [weak self] hostID in
                self?.hasForegroundChatInitialLoad(on: hostID) == true
            },
            yieldToForegroundLoad: { [weak self] hostID in
                await self?.yieldToForegroundChatLoad(on: hostID)
            }
        ) { [unowned self] agent in
            let store = makeChangesStore(
                agentID: agent.id, hostID: agent.hostID, openingDirectory: agent.directory)
            store.onLoaded = { [weak self] changes in
                guard let self, let host = hostStates[agent.hostID]?.projection.host else { return }
                cachedChats.record(
                    changes.head.branch, atCheckoutPath: String(decoding: changes.checkout.topLevel, as: UTF8.self),
                    on: host)
            }
            return store
        }
        changes.onScrollActiveChanged = { [weak self] active in
            self?.setAgentListScrollActive(active)
        }
        return changes
    }()
    /// Composer ownership sits above the detail branch so a failed Host's
    /// missing-Agent placeholder cannot destroy a draft, and
    /// no view's lifetime decides an upload's.
    @ObservationIgnored private var composerSessions: [
        ConsoleAgent.ID: AgentComposerSession
    ] = [:]
    /// The shell tab this app created per Workspace, so Open Terminal
    /// reattaches to it instead of accumulating a new tab per visit.
    /// In-memory on purpose: tabs die with the herdr server, and reuse
    /// verifies liveness before attaching, so persistence would only add
    /// stale state. Deliberately kept across reconnects — tabs survive them.
    @ObservationIgnored private var shellTerminals: [
        ShellTerminalKey: ShellTerminalIdentity
    ] = [:]

    private struct ShellTerminalKey: Hashable {
        let hostID: Host.ID
        let workspaceID: String
    }
    @ObservationIgnored private let makeSession:
        @Sendable (Host, [EventSubscription]) -> EventsSession
    @ObservationIgnored private let makeCoreSession: @Sendable (Host) -> HerdrCoreHostSession
    @ObservationIgnored private let makeTmuxSession: @Sendable (Host) -> TmuxHostSession
    @ObservationIgnored private let makeRexSession: @Sendable (Host) -> RexHostSession
    /// Hears the paths a tmux Host's connection resolved again, for the catalog.
    @ObservationIgnored package var onTmuxPathsResolved: (@MainActor (Host.ID, TmuxPaths) -> Void)?
    /// A test supplies each Host's projection. Production leaves the choice to
    /// the Server Kind.
    @ObservationIgnored private let makeProjection: (@MainActor (Host) -> any ConsoleHostProjection)?
    @ObservationIgnored private let herdrAppRename: Bool
    @ObservationIgnored private let coreSendClock: BlockedCardClock
    @ObservationIgnored private let coreHostMemory: HerdrCoreHostMemory
    @ObservationIgnored private let coreStopClock: BlockedCardClock
    @ObservationIgnored private let coreLinuxChatPrograms: Set<ChatProgram>
    @ObservationIgnored private let coreMacOSChatPrograms: Set<ChatProgram>
    @ObservationIgnored private let chatTiming: AgentChatStore.Timing
    @ObservationIgnored private let chatNow: @Sendable () -> Date
    @ObservationIgnored private let coreWindowsChatPrograms: Set<ChatProgram>
    /// A core Host's connection for the files rooted at its Host Helper, dialed
    /// for each use and apart from the session its projection holds.
    @ObservationIgnored private let connectCore: @Sendable (Host) async throws -> any HerdrCoreTransport
    /// A Host's connection for a port preview, dialed apart from every
    /// Server's. Nil where there is no SSH to dial, as in the demo.
    @ObservationIgnored private let connectPortPreview: (@Sendable (Host) async throws -> any PortPreviewConnection)?
    /// The tmux Hosts' equivalent, dialed when no live tmux session is up.
    @ObservationIgnored private let connectTmux: @Sendable (Host) async throws -> any TmuxTransport
    @ObservationIgnored private let snapshotRetryDelay: Duration
    @ObservationIgnored private let chatPrefetchRetryDelay: Duration
    @ObservationIgnored private let prefetchesProcessBoundChats: Bool
    @ObservationIgnored private var isActive = false
    /// The most recently enqueued lifecycle transition. Suspend and resume
    /// are each several awaits long, so without a chain a resume racing a
    /// suspend can finish first and leave every Host suspended with nothing
    /// left to re-activate it.
    @ObservationIgnored private var lifecycleTask: Task<Void, Never>?
    @ObservationIgnored private var suspendingHostIDs: Set<Host.ID> = []
    @ObservationIgnored private var suspendTeardownWaiters:
        [UUID: (hostID: Host.ID, continuation: CheckedContinuation<Void, any Error>)] = [:]
    /// Shared with the Console list: a pin toggle must re-sort `agents` in
    /// the same turn, so the store lives here rather than only on the view.
    package let pins: PinnedAgentsStore
    package let workspacePins: PinnedWorkspacesStore
    package let bookmarks: BookmarkedConversationStore
    package let stashes: StashStore
    package let rowLayouts: AgentRowLayoutStore
    package let composerButtons: ComposerButtonLayoutStore
    @ObservationIgnored package let followRecords: ChatFollowRecordStore
    @ObservationIgnored private var checkedFollowRecords: Set<ConsoleAgent.ID> = []
    @ObservationIgnored private var restoredSwitchHolds: [ConsoleAgent.ID: ChatSwitchHold] = [:]
    package let sidebarSnapshots = HerdrSidebarSnapshotStore()
    package let pluginStatuses = HeelerPluginStatusStore()
    /// Made on demand while a view reads them, so not observed: each store
    /// is observable itself.
    @ObservationIgnored private var agentUsageStores: [Host.ID: AgentUsageStore] = [:]
    @ObservationIgnored private var sessionUsageStores: [ConsoleAgent.ID: AgentSessionUsageStore] = [:]
    @ObservationIgnored private var sessionUsageOrder: [ConsoleAgent.ID] = []
    private static let maximumSessionUsageStores = 16
    private final class RebuildWaiterBox: Sendable {
        private let state = Mutex<[UUID: CheckedContinuation<Void, Never>]>([:])

        func register(_ continuation: CheckedContinuation<Void, Never>, id: UUID) -> Bool {
            state.withLock { current in
                guard !Task.isCancelled else { return false }
                current[id] = continuation
                return true
            }
        }

        func take(_ id: UUID) -> CheckedContinuation<Void, Never>? {
            state.withLock { $0.removeValue(forKey: id) }
        }

        func takeAll() -> [CheckedContinuation<Void, Never>] {
            state.withLock { current in
                guard !current.isEmpty else { return [] }
                let pending = Array(current.values)
                current.removeAll(keepingCapacity: true)
                return pending
            }
        }
    }

    @ObservationIgnored private let rebuildWaiters = RebuildWaiterBox()
    @ObservationIgnored private let agentListScrollWaiters = RebuildWaiterBox()
    @ObservationIgnored package private(set) var isAgentListScrollActive = false
    @ObservationIgnored private var hasDeferredRebuild = false
    @ObservationIgnored private var hasDeferredAgentOrderRebuild = false
    @ObservationIgnored private var hasDeferredAgentListPublication = false
    @ObservationIgnored private var deferredLatencyHostIDs: Set<Host.ID> = []

    deinit {
        for continuation in rebuildWaiters.takeAll() {
            continuation.resume()
        }
        for continuation in agentListScrollWaiters.takeAll() {
            continuation.resume()
        }
    }
    /// Hosts that share a plugin config directory share its Account file,
    /// so every Host's Account changes take turns.
    @ObservationIgnored private let usageAccountFileGate = GitExecGate()
    /// Hears what this device has seen on a core Host, for its Host Helper.
    @ObservationIgnored package var onCoreSeenMarksChanged:
        (@MainActor (Host.ID, String, [String: HerdrCoreTurnState.Mark]) -> Void)?
    @ObservationIgnored private var hostAccountsStores: [Host.ID: HostAccountsStore] = [:]
    /// The device's Launch Presets (#622).
    package let launchPresets: LaunchPresetStore
    /// Writes the widgets' snapshot of those readings. Only the app passes
    /// one: demo mode and tests must not replace the real widgets' figures.
    @ObservationIgnored package let usageWidgets: AgentUsageWidgetPublisher?
    @ObservationIgnored private let usageSettings: AgentUsageSettings
    /// The GitHub tab's lists (ADR 0065).
    package let gitHub: GitHubStore
    /// The connection on which each record's gh last needed the macOS
    /// desktop session, by its transport generation.
    @ObservationIgnored private var gitHubDesktopRoutes: [Host.ID: UInt64] = [:]
    @ObservationIgnored private var widgetUsageRefreshes: [Host.ID: (id: UUID, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var limitsPrewarmTasks: [Host.ID: (id: UUID, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var publishedUsageWidgetsInRebuild = false
    @ObservationIgnored private let integrationReadCache = HostIntegrationReadCache()
    private static let widgetUsageGraceDelay: Duration = .milliseconds(500)
    private static let limitsPrewarmGraceDelay: Duration = .milliseconds(300)
    private static let warmTimelinePrefetchLimit = 3
    @ObservationIgnored private var catalog: [Host] = []
    @ObservationIgnored private let terminalBudget: TerminalRetentionBudget
    package let terminalConnections: TerminalConnectionPool
    package let agentTerminals: AgentTerminalCache
    /// Chat's saved conversations. Volatile unless the app passes the file
    /// cache: demo mode and tests build Console stores in the app's own
    /// container, and their `setHosts` would otherwise clear the real one.
    @ObservationIgnored package let chatCache: any ChatTranscriptCache
    /// Whole Host files Files and Chat's previews read, kept to open again.
    /// A temporary one unless the app passes the real one, as `chatCache`.
    @ObservationIgnored package let hostFileCache: HostFileCache
    package let cachedChats: ConsoleChatCache
    @ObservationIgnored private var chatPrefetchTasks: [Host.ID: Task<Void, Never>] = [:]
    @ObservationIgnored private var chatPrefetchActiveAgent: [Host.ID: ConsoleAgent.ID] = [:]
    @ObservationIgnored private var claudeTaskRoots: [Host.ID: ClaudeTaskRoots] = [:]
    @ObservationIgnored private var chatPrefetched: [ConsoleAgent.ID: String] = [:]
    /// Prefetches that found no conversation yet, by the key they ran for.
    @ObservationIgnored private var chatPrefetchRetries: [ConsoleAgent.ID: (key: String, count: Int)] = [:]
    /// Status recorded when a prefetch finished without reaching `.following`,
    /// so a status transition on a brand-new or missing session re-arms prefetch
    /// without re-prefetching already-followed conversations on status flips.
    @ObservationIgnored private var chatPrefetchAwaitingTurnStatus: [ConsoleAgent.ID: AgentStatus] = [:]
    /// The connection whose saved Chat bindings were last re-proved, per Host.
    @ObservationIgnored private var chatCacheValidatedGenerations: [Host.ID: UInt64] = [:]
    @ObservationIgnored private var chatCacheRetention: Task<Void, Never>?
    /// Whether this store has observed at least one non-empty Host catalog in
    /// this process, used to prevent a cold empty launch from sweeping caches.
    @ObservationIgnored private var hasSeenCatalogHosts = false
    /// How Chat reads each program's transcripts; nil leaves the program
    /// without Chat: not offered, not prefetched, and no reason to ask for
    /// its Host's platform.
    @ObservationIgnored private let chatAdapter: @Sendable (ChatProgram) -> ChatTranscriptAdapter?
    @ObservationIgnored private var chatStores: [ConsoleAgent.ID: AgentChatStore] = [:]
    @ObservationIgnored private var chatStoreRecency: [ConsoleAgent.ID: UInt64] = [:]
    @ObservationIgnored private var chatStoreAccessSequence: UInt64 = 0
    private static let maximumHiddenChatStores = 8
    @ObservationIgnored private var foregroundChatLoadWaiters: [Host.ID: [UUID: CheckedContinuation<Void, Never>]] = [:]
    @ObservationIgnored private var foregroundChatLoadObservers: [Host.ID: ForegroundChatLoadObserver] = [:]
    @ObservationIgnored private var foregroundChatLoadPolledHosts: Set<Host.ID> = []
    private struct ForegroundChatLoadObserver {
        let id: UUID
        let stores: Set<ConsoleAgent.ID>
    }
    @ObservationIgnored private var networkPausedHostIDs: Set<Host.ID> = []
    @ObservationIgnored private var foregroundResumingHostIDs: Set<Host.ID> = []
    @ObservationIgnored private let weakNetworkGracePeriod: Duration
    @ObservationIgnored private let initialConnectGracePeriod: Duration
    @ObservationIgnored private var retainedLiveAgentsByHost: [Host.ID: [ConsoleAgent]] = [:]
    @ObservationIgnored private var recoveryGraceTasks: [Host.ID: Task<Void, Never>] = [:]
    @ObservationIgnored private var recoveryGraceExpiredHosts: Set<Host.ID> = []
    @ObservationIgnored private var initialConnectGraceTasks: [Host.ID: Task<Void, Never>] = [:]
    @ObservationIgnored private var initialConnectGraceExpiredHosts: Set<Host.ID> = []
    @ObservationIgnored private var chatSessionEventRevisions: [ConsoleAgent.ID: UInt64] = [:]
    @ObservationIgnored private var terminalSnapshotRevisions: [Host.ID: UInt64] = [:]
    @ObservationIgnored private var terminalTransportGenerations: [Host.ID: UInt64] = [:]
    @ObservationIgnored private var isRebuilding = false
    @ObservationIgnored private var rebuildCoalesceTask: Task<Void, Never>?
    @ObservationIgnored private var runningCommands = TerminalRunningCommands()
    @ObservationIgnored private var runningCommandCheck: Task<Void, Never>?
    @ObservationIgnored private var dirtyHostIDs: Set<Host.ID> = []
    @ObservationIgnored private var needsFullRebuild = false
    #if DEBUG
    @ObservationIgnored package private(set) var rebuildCountForTesting = 0
    #endif
    @ObservationIgnored private lazy var agyTitles = AgyAnnotationTitleStore(
        retryDelay: chatPrefetchRetryDelay
    ) { [weak self] in
        guard let self, !self.isRebuilding else { return }
        self.scheduleRebuild()
    }
    @ObservationIgnored private let pendingTitleRenames: PendingAgentTitleRenameStore
    @ObservationIgnored private let unsentText: UnsentTextStore
    @ObservationIgnored private var pendingTitleRenameTasks:
        [ConsoleAgent.ID: (token: UUID, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var pendingTitleRenameCleanupTasks:
        [ConsoleAgent.ID: (token: UUID, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var pendingTitleRenameDeclinedKeys: [ConsoleAgent.ID: String] = [:]
    @ObservationIgnored private let pendingTitleRenameSleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private let deferredCloseDelay: Duration
    @ObservationIgnored private let deferredCloseSleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private let backgroundGranter: any BackgroundExecutionGranting

    package static let defaultDeferredCloseDelay: Duration = .seconds(5)

    package init(
        snapshotRetryDelay: Duration = .seconds(2),
        chatPrefetchRetryDelay: Duration = .seconds(5),
        prefetchesProcessBoundChats: Bool = true,
        pins: PinnedAgentsStore = PinnedAgentsStore(),
        workspacePins: PinnedWorkspacesStore = PinnedWorkspacesStore(),
        bookmarks: BookmarkedConversationStore = BookmarkedConversationStore(),
        stashes: StashStore = StashStore(),
        rowLayouts: AgentRowLayoutStore = AgentRowLayoutStore(),
        composerButtons: ComposerButtonLayoutStore = ComposerButtonLayoutStore(),
        followRecords: ChatFollowRecordStore = ChatFollowRecordStore(),
        chatCache: any ChatTranscriptCache = VolatileChatTranscriptCache(),
        hostFileCache: HostFileCache = HostFileCache(
            root: FileManager.default.temporaryDirectory.appending(
                path: "HostFileCache-\(UUID().uuidString)", directoryHint: .isDirectory)),
        usageWidgets: AgentUsageWidgetPublisher? = nil,
        usageSettings: AgentUsageSettings = AgentUsageSettings(),
        gitHubSettings: GitHubSettings = GitHubSettings(),
        gitHubCache: any GitHubListCache = VolatileGitHubListCache(),
        launchPresets: LaunchPresetStore = LaunchPresetStore(),
        makeSession: @escaping @Sendable (Host, [EventSubscription]) -> EventsSession =
            ConsoleStore.sshSessionFactory(),
        connectCore: @escaping @Sendable (Host) async throws -> any HerdrCoreTransport =
            ConsoleStore.sshCoreConnector(),
        connectTmux: @escaping @Sendable (Host) async throws -> any TmuxTransport =
            ConsoleStore.sshTmuxConnector(),
        connectPortPreview: (@Sendable (Host) async throws -> any PortPreviewConnection)? =
            ConsoleStore.sshPortPreviewConnector(),
        chatAdapter: @escaping @Sendable (ChatProgram) -> ChatTranscriptAdapter? = {
            ChatTranscriptAdapter.standard(for: $0)
        },
        makeCoreSession: @escaping @Sendable (Host) -> HerdrCoreHostSession =
            ConsoleStore.coreSessionFactory(),
        makeTmuxSession: @escaping @Sendable (Host) -> TmuxHostSession =
            ConsoleStore.tmuxSessionFactory(),
        makeRexSession: @escaping @Sendable (Host) -> RexHostSession = ConsoleStore.rexSessionFactory(),
        makeProjection: (@MainActor (Host) -> any ConsoleHostProjection)? = nil,
        coreStopClock: BlockedCardClock = .live,
        coreHostMemory: HerdrCoreHostMemory = HerdrCoreHostMemory(),
        harnessEdits: HarnessConfigEditStore = HarnessConfigEditStore(),
        doneConversations: ResumeDoneStore = ResumeDoneStore(),
        pendingTitleRenames: PendingAgentTitleRenameStore = PendingAgentTitleRenameStore(),
        unsentText: UnsentTextStore = UnsentTextStore(),
        pendingTitleRenameSleep: @escaping @Sendable (Duration) async throws -> Void = {
            try await Task.sleep(for: $0)
        },
        deferredCloseDelay: Duration = ConsoleStore.defaultDeferredCloseDelay,
        deferredCloseSleep: @escaping @Sendable (Duration) async throws -> Void = {
            try await Task.sleep(for: $0)
        },
        backgroundGranter: any BackgroundExecutionGranting = UIKitBackgroundExecutionGranter(),
        hostHelperBundle: @escaping @Sendable () throws -> HostHelperBundle = { try HostHelperBundle.load() },
        herdrAppRename: Bool = HerdrAppControl.isRenameOn,
        coreSendClock: BlockedCardClock = .live,
        coreLinuxChatPrograms: Set<ChatProgram> = HostCapabilities.confirmedLinuxCoreChatPrograms,
        coreMacOSChatPrograms: Set<ChatProgram> = HostCapabilities.confirmedMacOSCoreChatPrograms,
        coreWindowsChatPrograms: Set<ChatProgram> = HostCapabilities.confirmedWindowsCoreChatPrograms,
        chatTiming: AgentChatStore.Timing = AgentChatStore.Timing(),
        chatNow: @escaping @Sendable () -> Date = { Date() },
        weakNetworkGracePeriod: Duration = .seconds(15),
        initialConnectGracePeriod: Duration = .seconds(3)
    ) {
        self.weakNetworkGracePeriod = weakNetworkGracePeriod
        self.initialConnectGracePeriod = initialConnectGracePeriod
        self.coreLinuxChatPrograms = coreLinuxChatPrograms
        self.coreMacOSChatPrograms = coreMacOSChatPrograms
        self.coreWindowsChatPrograms = coreWindowsChatPrograms
        self.chatTiming = chatTiming
        self.chatNow = chatNow
        self.coreSendClock = coreSendClock
        self.makeCoreSession = makeCoreSession
        self.makeTmuxSession = makeTmuxSession
        self.makeRexSession = makeRexSession
        self.makeProjection = makeProjection
        self.coreStopClock = coreStopClock
        self.herdrAppRename = herdrAppRename
        self.coreHostMemory = coreHostMemory
        self.harnessEdits = harnessEdits
        self.doneConversations = doneConversations
        self.pendingTitleRenames = pendingTitleRenames
        self.unsentText = unsentText
        self.pendingTitleRenameSleep = pendingTitleRenameSleep
        self.deferredCloseDelay = deferredCloseDelay
        self.deferredCloseSleep = deferredCloseSleep
        self.backgroundGranter = backgroundGranter
        self.hostHelperBundle = hostHelperBundle
        self.chatCache = chatCache
        self.hostFileCache = hostFileCache
        cachedChats = ConsoleChatCache(cache: chatCache)
        self.usageWidgets = usageWidgets
        self.usageSettings = usageSettings
        gitHub = GitHubStore(settings: gitHubSettings, cache: gitHubCache)
        self.launchPresets = launchPresets
        self.chatAdapter = chatAdapter
        let terminalBudget = TerminalRetentionBudget()
        self.terminalBudget = terminalBudget
        terminalConnections = TerminalConnectionPool(budget: terminalBudget)
        agentTerminals = AgentTerminalCache(budget: terminalBudget)
        self.snapshotRetryDelay = snapshotRetryDelay
        self.chatPrefetchRetryDelay = chatPrefetchRetryDelay
        self.prefetchesProcessBoundChats = prefetchesProcessBoundChats
        self.pins = pins
        self.workspacePins = workspacePins
        self.bookmarks = bookmarks
        self.stashes = stashes
        self.rowLayouts = rowLayouts
        self.composerButtons = composerButtons
        self.followRecords = followRecords
        self.makeSession = makeSession
        self.connectCore = connectCore
        self.connectTmux = connectTmux
        self.connectPortPreview = connectPortPreview
        cachedChats.yieldBeforePublish = { [weak self] in
            await self?.yieldToActiveAgentListScroll()
        }
        cachedChats.onChange = { [weak self] hostID in
            guard let self, !self.isRebuilding else { return }
            if let hostID, let projection = self.hostStates[hostID]?.projection,
                !self.showsSavedChats(for: projection),
                self.sidebarSnapshots.snapshot(for: hostID) != nil
            {
                let hasUnresolvedAgy = projection.agentsByPane.values.contains {
                    $0.agent.kind == ChatProgram.agy.rawValue && !self.agyTitles.hasResolvedState(for: $0)
                }
                if !hasUnresolvedAgy { return }
            }
            self.rebuildAgentOrder(deferListPublicationIfScrolling: true)
        }
        sidebarSnapshots.onLoaded = { [weak self] hostID, snapshot in
            guard let self, let host = hostStates[hostID]?.projection.host else { return }
            cachedChats.record(sidebarSnapshot: snapshot, on: host)
        }
        gitHub.access = self
    }

    /// Pins or unpins the Agent and re-sorts the published list in the same
    /// turn — a pin must not wait on a reconnect to move.
    package func togglePin(hostID: Host.ID, paneID: String) {
        pins.togglePin(hostID: hostID, paneID: paneID)
        rebuild()
    }

    package func toggleWorkspacePin(hostID: Host.ID, primaryKey: String, aliasKeys: [String] = []) {
        workspacePins.togglePin(hostID: hostID, primaryKey: primaryKey, aliasKeys: aliasKeys)
    }

    /// Aligns Host projections with the catalog. Editing a Host replaces its
    /// projection because its connection coordinates may have changed. A Host
    /// waiting for its Server Kind is not the Console's yet.
    ///
    /// `hostsOutOfSight` is `HostStore.hostsOutOfSight`: Hosts in the catalog that
    /// are not listed, whose device memory stays. Nil says the catalog could not be
    /// read, so nobody can say which Hosts went and none of that memory is swept.
    package func setHosts(_ catalogHosts: [Host], hostsOutOfSight: Set<Host.ID>? = []) {
        let hosts = catalogHosts.filter(\.serverKind.isConfirmed)
        let incoming = Dictionary(hosts.map { ($0.id, $0) }) { _, last in last }
        catalog = hosts
        applyUsageChoices()
        // A tmux Host's stored paths are what a connection last resolved (ADR
        // 0044), and a Rex Host's first stored socket what one looked up (ADR
        // 0049): they move without making it another Host.
        for (id, state) in hostStates {
            let projection = state.projection
            guard let host = incoming[id] else { continue }
            if let tmux = projection as? TmuxConsoleProjection {
                tmux.adoptPaths(of: host)
            } else if let rex = projection as? RexConsoleProjection {
                rex.adoptSocket(of: host)
            }
        }
        var retainedHostsToSweep: Set<Host.ID>?
        if let hostsOutOfSight {
            let retained = hostsOutOfSight.union(hosts.lazy.filter { $0.serverKind == .herdrCore }.map(\.id))
            coreHostMemory.retainHosts(
                retained.union(hosts.lazy.filter { $0.serverKind == .tmux || $0.serverKind == .rex }.map(\.id)))
            harnessEdits.retainHosts(retained)
            let retainedHosts = hostsOutOfSight.union(catalogHosts.map(\.id))
            pendingTitleRenames.retainHosts(retainedHosts)
            if !retainedHosts.isEmpty || hasSeenCatalogHosts {
                unsentText.retainHosts(retainedHosts)
                followRecords.retainHosts(retainedHosts)
                retainedHostsToSweep = retainedHosts
            }
            if hostsOutOfSight.isEmpty, !catalogHosts.isEmpty || hasSeenCatalogHosts {
                doneConversations.retainHosts(Set(catalogHosts.map(HostMachine.Connection.init)))
            }
        }
        if !catalogHosts.isEmpty {
            hasSeenCatalogHosts = true
        }
        cachedChats.setHosts(hosts)
        if let retainedHostsToSweep {
            let previous = chatCacheRetention
            let chatCache = chatCache
            let hostFileCache = hostFileCache
            let cachedChats = cachedChats
            chatCacheRetention = Task.detached(priority: .utility) {
                await previous?.value
                await cachedChats.settled()
                await chatCache.retainHosts(retainedHostsToSweep)
                await hostFileCache.retainHosts(retainedHostsToSweep)
            }
        }
        gitHub.setCatalog(catalogHosts, hostsOutOfSight: hostsOutOfSight)
        for id in hostStates.keys where incoming[id] != hostStates[id]?.projection.host {
            chatPrefetchTasks[id]?.cancel()
            chatPrefetchTasks[id] = nil
            chatPrefetchActiveAgent[id] = nil
            claudeTaskRoots[id] = nil
            chatPrefetched = chatPrefetched.filter { $0.key.hostID != id }
            chatPrefetchRetries = chatPrefetchRetries.filter { $0.key.hostID != id }
            chatPrefetchAwaitingTurnStatus = chatPrefetchAwaitingTurnStatus.filter {
                $0.key.hostID != id
            }
            chatCacheValidatedGenerations[id] = nil
        }
        for (id, session) in composerSessions where incoming[id.hostID] == nil {
            session.end()
            composerSessions[id] = nil
        }
        for (id, store) in chatStores where incoming[id.hostID] != hostStates[id.hostID]?.projection.host {
            shedHiddenChatStore(id, store: store)
        }
        for (id, state) in hostStates where incoming[id] != state.projection.host {
            let projection = state.projection
            resumeAllForegroundChatLoadWaiters(on: id)
            networkPausedHostIDs.remove(id)
            foregroundResumingHostIDs.remove(id)
            clearRecoveryGrace(for: id)
            if incoming[id] == nil {
                followRecords.removeHost(id)
            }
            sidebarSnapshots.invalidate(id)
            pluginStatuses.invalidate(id)
            agyTitles.invalidateHost(id)
            cancelPendingTitleRenameWork(on: id)
            agentUsageStores.removeValue(forKey: id)?.invalidate()
            AgentUsageDiskCache.defaultIfEnabled?.savePlugin(nil, for: id)
            invalidateHostIntegrationCaches(for: id)
            hostAccountsStores.removeValue(forKey: id)
            resumeLists.removeHost(id)
            widgetUsageRefreshes.removeValue(forKey: id)?.task.cancel()
            limitsPrewarmTasks.removeValue(forKey: id)?.task.cancel()
            terminalSnapshotRevisions[id] = nil
            terminalTransportGenerations[id] = nil
            gitHubDesktopRoutes[id] = nil
            terminalConnections.beginRemoveHost(id)
            agentTerminals.beginRemoveHost(id)
            sessionUsageStores = sessionUsageStores.filter { $0.key.hostID != id }
            sessionUsageOrder.removeAll { $0.hostID == id }
            projection.end()
            removeHostState(for: id)
        }
        for id in Array(hostAccountsStores.keys) where incoming[id] == nil {
            hostAccountsStores.removeValue(forKey: id)
        }
        for host in hosts where hostStates[host.id]?.projection == nil {
            startProjection(for: host)
        }
        if isUsageEnabled {
            AgentUsageDiskCache.defaultIfEnabled?.prehydrate(
                hostIDs: hosts.filter(\.serverKind.hasHostIntegrations).map(\.id))
        }
        rebuild()
        if !publishedUsageWidgetsInRebuild, hostsOutOfSight != nil || !catalog.isEmpty {
            publishUsageWidgets()
        }
    }

    /// Removes on-device caches owned by a Host explicitly removed by the user.
    package func forgetRemovedHost(_ hostID: Host.ID) async {
        followRecords.removeHost(hostID)
        workspacePins.removePins(hostID: hostID)
        let previous = chatCacheRetention
        let task = Task { [chatCache, hostFileCache] in
            await previous?.value
            await chatCache.removeHost(hostID)
            await hostFileCache.removeHost(hostID)
        }
        chatCacheRetention = task
        await task.value
    }

    package func settleCacheRetention() async {
        await chatCacheRetention?.value
    }

    package func resume() async {
        await activate(revalidating: false)
    }

    /// Foreground activation: activates whatever is suspended, and re-proves
    /// whatever is not. A session the app was still holding when it went away
    /// comes back believing it is connected even when its link died in the
    /// meantime, and `resume()` has nothing to re-activate on it — so without
    /// the second half the Console shows a connection that is already gone
    /// until the keepalive gets round to noticing, up to its interval plus a
    /// request timeout later (#142). A Host already stopped on a
    /// non-retryable failure is asked once more here too: `resume()` no-ops on
    /// it as well, so on a return that no suspension preceded, nothing else
    /// would ask it again (#147).
    package func reactivate() async {
        await activate(revalidating: true)
    }

    package func prepareForForegroundActivation() {
        guard !isActive else { return }
        let suspendedIDs = hostStates.values.map(\.projection).compactMap { projection -> Host.ID? in
            projection.status == .suspended ? projection.host.id : nil
        }
        guard !suspendedIDs.isEmpty else { return }
        foregroundResumingHostIDs.formUnion(suspendedIDs)
        if isAgentListScrollActive {
            scheduleRebuild()
        } else {
            rebuild()
        }
    }

    package func cancelForegroundActivationPreparation() {
        guard !foregroundResumingHostIDs.isEmpty else { return }
        foregroundResumingHostIDs.removeAll()
        if isAgentListScrollActive {
            scheduleRebuild()
        } else {
            rebuild()
        }
    }

    private func activate(revalidating: Bool) async {
        await enqueueLifecycleTransition { [self] in
            let wasActive = isActive
            isActive = true
            for store in chatStores.values { store.resume() }
            let projections = Array(self.hostStates.values.map(\.projection))
            let suspendedIDs = projections.compactMap { $0.status == .suspended ? $0.host.id : nil }
            if !suspendedIDs.isEmpty {
                foregroundResumingHostIDs.formUnion(suspendedIDs)
            }
            if !projections.isEmpty, !wasActive || !suspendedIDs.isEmpty {
                if isAgentListScrollActive {
                    scheduleRebuild()
                } else {
                    rebuild()
                }
            }
            await withTaskGroup(of: Void.self) { group in
                for projection in projections {
                    group.addTask { await projection.resume() }
                }
            }
            agyTitles.bumpRefreshEpoch()
            reconcileAgyAnnotationTitles()
            reconcilePendingTitleRenames()
            guard revalidating else {
                refreshStaleWidgetUsage()
                prewarmUsageLimits()
                return
            }
            // Every Host, not only one the user has navigated to: recovery
            // that depends on navigation just trades the Retry button for
            // another hidden step, and the Console is a single list across
            // all Hosts anyway, so it has no notion of one being on screen.
            // The population this costs anything for is the Hosts currently
            // *failed*, which is normally none (#147).
            //
            // Revalidation schedules connection-owned probes without waiting
            // for their replies. Leaving again must still reach suspend() at
            // the existing grace deadline. Failed Hosts enqueue their restart
            // here, before a later lifecycle transition can overtake it.
            await withTaskGroup(of: Void.self) { group in
                for projection in projections {
                    group.addTask { await projection.revalidate() }
                }
            }
            refreshStaleWidgetUsage()
            prewarmUsageLimits()
        }
    }

    package func suspend() async {
        await enqueueLifecycleTransition { [self] in
            isActive = false
            networkPausedHostIDs.removeAll()
            foregroundResumingHostIDs.removeAll()
            pauseRecoveryGraceForSuspend()
            resumeAllForegroundChatLoadWaiters()
            coreHostMemory.flush()
            for refresh in widgetUsageRefreshes.values { refresh.task.cancel() }
            widgetUsageRefreshes.removeAll()
            for prewarm in limitsPrewarmTasks.values { prewarm.task.cancel() }
            limitsPrewarmTasks.removeAll()
            cancelAllPendingTitleRenameWork()
            for store in chatStores.values { store.suspend() }
            for session in composerSessions.values { session.didSuspend() }
            let currentProjections = Array(hostStates.values.map(\.projection))
            suspendingHostIDs = Set(currentProjections.map { $0.host.id })
            await withTaskGroup(of: Void.self) { group in
                for projection in currentProjections {
                    group.addTask { await projection.pauseHealthChecks() }
                }
            }
            async let suspendTerminals: Void = terminalConnections.suspend()
            async let suspendAgentTerminals: Void = agentTerminals.suspend()
            _ = await (suspendTerminals, suspendAgentTerminals)
            agyTitles.suspendAll()
            let wasScrolling = isAgentListScrollActive
            isAgentListScrollActive = false
            hasDeferredRebuild = false
            hasDeferredAgentOrderRebuild = false
            hasDeferredAgentListPublication = false
            deferredLatencyHostIDs.removeAll()
            if wasScrolling {
                rowChanges.setScrollActive(false)
            }
            for continuation in agentListScrollWaiters.takeAll() {
                continuation.resume()
            }
            sidebarSnapshots.invalidateAll()
            rebuild()
            await withTaskGroup(of: Host.ID.self) { group in
                for projection in currentProjections {
                    let hostID = projection.host.id
                    group.addTask {
                        await projection.suspend()
                        return hostID
                    }
                }
                for await hostID in group {
                    finishSuspendTeardown(on: hostID)
                }
            }
            flushScheduledRebuild()
            coreHostMemory.flush()
        }
    }

    package func flushCoreHostMemory() {
        coreHostMemory.flush()
    }

    package func reloadIfAwaitingProtectedData() {
        rowLayouts.reloadIfAwaitingProtectedData()
        composerButtons.reloadIfAwaitingProtectedData()
        pins.reloadIfAwaitingProtectedData()
        workspacePins.reloadIfAwaitingProtectedData()
    }

    package func saveUnsentText() {
        unsentText.save()
    }

    package func handleMemoryWarning() {
        pruneHiddenChatStores(limit: 0)
        for store in chatStores.values where !store.isVisible {
            store.shedInactiveMemory()
        }
        skillsCache.removeAll()
        resumeLists.removeAll()
        for id in hostStates.keys {
            hostStates[id]?.agyModelsCache = nil
            // The ask order stays, so an ask out across the warning that
            // started before one already answered keeps nothing.
            hostStates[id]?.agentDetection?.kinds = nil
            hostStates[id]?.agentDetection?.templates = []
        }
        accountDirectoriesCache.removeAll()
        sessionUsageStores.removeAll()
        sessionUsageOrder.removeAll()
        for attach in agentTerminals.attachStores {
            attach.forgetKeptLastFrame()
        }
        for entry in terminalConnections.entries.values {
            entry.store.forgetKeptLastFrame()
        }
        Task { @MainActor [weak self] in
            await self?.terminalBudget.evictAllIdle()
        }
    }

    /// Chains `transition` behind the previously enqueued one and waits for
    /// it. Enqueueing is synchronous on the main actor, so the chain order is
    /// the call order.
    private func enqueueLifecycleTransition(
        _ transition: @escaping @MainActor () async -> Void
    ) async {
        let previous = lifecycleTask
        let task = Task { @MainActor in
            await previous?.value
            await transition()
        }
        lifecycleTask = task
        await task.value
    }

    package func networkPathDidChange(isSatisfied: Bool = true) async {
        await enqueueLifecycleTransition { [self] in
            guard isActive else { return }
            if !isSatisfied {
                let pausing = hostStates.values.map(\.projection).filter { projection in
                    switch projection.status {
                    case .reconnecting, .connecting:
                        return true
                    case .connected, .failed, .suspended, .ended, nil:
                        return false
                    }
                }
                await withTaskGroup(of: Void.self) { group in
                    for projection in pausing {
                        networkPausedHostIDs.insert(projection.host.id)
                        group.addTask { await projection.cancelConnecting() }
                    }
                }
                return
            }
            let resumedFromOffline = networkPausedHostIDs
            let resumingSuspendedIDs = Set(
                hostStates.values.map(\.projection).compactMap { projection -> Host.ID? in
                    guard projection.status == .suspended, resumedFromOffline.contains(projection.host.id) else {
                        return nil
                    }
                    return projection.host.id
                })
            foregroundResumingHostIDs.formUnion(resumingSuspendedIDs)
            networkPausedHostIDs.removeAll()
            let active = hostStates.values.map(\.projection).filter { projection in
                switch projection.status {
                case .connected, .reconnecting, .connecting:
                    return true
                case .suspended:
                    return resumedFromOffline.contains(projection.host.id)
                case .failed, .ended, nil:
                    return false
                }
            }
            await withTaskGroup(of: Void.self) { group in
                for projection in active {
                    if projection.status == .suspended, resumedFromOffline.contains(projection.host.id) {
                        group.addTask { await projection.retry() }
                    } else {
                        group.addTask { await projection.handleNetworkPathChange() }
                    }
                }
            }
        }
    }

    /// A Server that just lost its connection puts the route in doubt for the
    /// Host's other Servers, which share it (ADR 0058). Each is asked now
    /// rather than at its next keepalive: until they notice, they hold the
    /// route, and the Server reconnecting would follow it nowhere.
    private func revalidateHostsLosingAServer(
        from previous: [Host.ID: EventsSessionStatus],
        to next: [Host.ID: EventsSessionStatus],
        among current: [any ConsoleHostProjection]
    ) {
        let dropped = current.filter { projection in
            guard previous[projection.host.id] == .connected,
                case .reconnecting = next[projection.host.id]
            else { return false }
            return true
        }
        guard !dropped.isEmpty else { return }
        let machines = Set(dropped.map { HostMachine.Connection($0.host) })
        for projection in current
        where next[projection.host.id] == .connected
            && machines.contains(HostMachine.Connection(projection.host))
        {
            Task { await projection.revalidate() }
        }
    }

    /// Reconnect on Host detail: the Host forgets its route and every Server
    /// that is on dials again, so the routes race once and the Servers settle
    /// on the winner together (ADR 0058). It also forgets that its SSH
    /// server refused SFTP, so the new connections ask once more (#596).
    package func reconnect(
        _ machine: HostMachine, leases: HostRouteLeases = .shared, sftpRefusals: HostSFTPRefusals = .shared
    ) async {
        sftpRefusals.refusal(for: machine.id).forget()
        await leases.release(machine.id)
        for server in machine.servers {
            await retryHost(server.id)
        }
    }

    /// Stop on Host detail: every Server of the Host that is still dialing
    /// stops at once. A connected one is left alone.
    package func stopConnecting(_ machine: HostMachine) async {
        for server in machine.servers {
            await cancelHostConnection(server.id)
        }
    }

    package func retryFailedHosts() async {
        for projection in hostStates.values.map(\.projection) {
            await projection.retry()
        }
    }

    /// Restarts one Host without disturbing other Hosts that may be connected,
    /// reconnecting, or waiting for their own repair.
    package func retryHost(_ id: Host.ID) async {
        await hostStates[id]?.projection.retry()
    }

    package func redialForLaunch(_ id: Host.ID, timeout: Duration = .seconds(30)) async {
        await retryHost(id)
        flushScheduledRebuild()
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while hostStatuses[id] == .connecting {
            guard clock.now < deadline, await waitForNextRebuild(until: deadline) else { return }
        }
    }

    package func launchAvailability(of server: Host) -> LaunchServerAvailability {
        LaunchServerAvailability(
            server: server, status: hostStatuses[server.id],
            standingFailure: hostStandingFailures[server.id], kernel: hostCoreKernels[server.id])
    }

    /// Retries every Host whose connection failed due to a missing, expired, or corrupt
    /// SSH certificate, or that stopped or had its certificate rejected while using the
    /// changed profile, once its assigned Certificate Profile holds a valid certificate.
    package func retryHostsWithRenewedCertificates(
        profileID changedProfileID: String? = nil,
        profileStore: SSHCertificateProfileStore = .shared
    ) async {
        for (hostID, status) in hostStatuses {
            let failure: TransportError? = switch status {
            case .failed(let error): error
            case .reconnecting(_, _, let error): error
            default: nil
            }
            let isStopped = if case .failed = status { true } else { false }
            guard let failure, let host = hostStates[hostID]?.projection.host else { continue }
            let waitsOnChangedProfile = changedProfileID != nil
                && host.certificateProfileID == changedProfileID
                && (isStopped || Self.isAuthenticationRejection(failure))
            guard failure.isDeviceCertificateFailure || waitsOnChangedProfile else { continue }
            let canRetryNow: Bool
            if let profileID = host.certificateProfileID, !profileID.isEmpty {
                canRetryNow = profileStore.cachedCertificate(for: profileID)?.isValid() == true
            } else {
                // Profile was deleted or unassigned (Host returned to Device Key).
                canRetryNow = true
            }
            if canRetryNow {
                await retryHost(hostID)
            }
        }
    }

    private static func isAuthenticationRejection(_ error: TransportError) -> Bool {
        switch error {
        case .authenticationFailed:
            true
        case .jumpHostFailed(let underlying):
            isAuthenticationRejection(underlying)
        case .noRouteReached(let failures):
            !failures.isEmpty && failures.allSatisfy { isAuthenticationRejection($0.error) }
        default:
            false
        }
    }

    package func cancelHostConnection(_ id: Host.ID) async {
        networkPausedHostIDs.remove(id)
        foregroundResumingHostIDs.remove(id)
        clearRecoveryGrace(for: id)
        await hostStates[id]?.projection.cancelConnecting()
    }

    /// The returned runner resolves the Host's live projection on every
    /// call: editing a Host replaces its projection (and session), and a
    /// runner captured by a long-lived Attach screen must follow it there
    /// instead of staying bound to the ended session. Its pipeline keeps to one
    /// core, for a Server Kind that has them, however many projections it sees.
    package func terminalRunner(
        for hostID: Host.ID, keepingTo corePin: TerminalCorePin? = nil
    ) -> TerminalSessionRunner {
        let pin = corePin ?? TerminalCorePin()
        return { [weak self] request, handler in
            try await self?.waitForSuspendTeardown(on: hostID)
            guard let runner = await self?.liveTerminalRunner(for: hostID) else {
                throw TransportError.sshUnreachable(
                    detail: String(localized: "The Host is not connected."))
            }
            try await runner(request, handler.keeping(to: pin))
        }
    }

    private func waitForSuspendTeardown(on hostID: Host.ID) async throws {
        while suspendingHostIDs.contains(hostID) {
            let waiterID = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                    if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                    } else if suspendingHostIDs.contains(hostID) {
                        suspendTeardownWaiters[waiterID] = (hostID, continuation)
                    } else {
                        continuation.resume()
                    }
                }
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.suspendTeardownWaiters.removeValue(forKey: waiterID)?.continuation
                        .resume(throwing: CancellationError())
                }
            }
        }
    }

    private func finishSuspendTeardown(on hostID: Host.ID) {
        suspendingHostIDs.remove(hostID)
        for (waiterID, waiter) in suspendTeardownWaiters where waiter.hostID == hostID {
            suspendTeardownWaiters[waiterID] = nil
            waiter.continuation.resume()
        }
    }

    /// A pin naming the core whose inventory this Host shows now, for a detail
    /// opening on one of its rows. A Herdr TUI Host has no core to name.
    package func coreProjection(on hostID: Host.ID) -> HerdrCoreConsoleProjection? {
        hostStates[hostID]?.projection as? HerdrCoreConsoleProjection
    }

    package func tmuxProjection(on hostID: Host.ID) -> TmuxConsoleProjection? {
        hostStates[hostID]?.projection as? TmuxConsoleProjection
    }

    /// Whether an address on this Host can come to mean another Terminal, as the
    /// Host's projection answers it. A detail there keeps to the one it opened on.
    package func keepsDetailsToCores(on hostID: Host.ID) -> Bool {
        hostStates[hostID]?.projection.keepsDetailsToInventory == true
    }

    package func corePin(on hostID: Host.ID) -> TerminalCorePin {
        TerminalCorePin(joined: hostCores[hostID])
    }

    /// Whether this Host has moved on from the core `pin` keeps to. An address then
    /// means another Terminal, so nothing a detail holding `pin` does may go by it.
    package func hasLeftCore(_ pin: TerminalCorePin?, on hostID: Host.ID) -> Bool {
        guard let pin, let core = hostCores[hostID] else { return false }
        return !pin.admits(core)
    }

    /// What an ended terminal says in a detail that keeps to `corePin`, or nil for
    /// its own words.
    package func terminalEndedMessage(keepingTo corePin: TerminalCorePin?, on hostID: Host.ID) -> String? {
        guard hasLeftCore(corePin, on: hostID) else { return nil }
        return hostStates[hostID]?.projection.leftInventoryMessage ?? TerminalStatusPresentation.coreGoneMessage
    }

    /// What an action from a detail that `hasLeftCore` throws, as the Host's
    /// projection names what its addresses belong to. A Host gone from the
    /// catalog answers as a core Host.
    package func leftCoreError(on hostID: Host.ID) -> TransportError {
        hostStates[hostID]?.projection.leftInventoryError ?? .herdrCoreTerminalGone
    }

    /// What Agent Ended says for `id`, when it has more to say than its plain
    /// words: another core's exit at the address is no word about this Terminal.
    package func agentEndedMessage(of id: ConsoleAgent.ID, keepingTo corePin: TerminalCorePin?) -> String? {
        if let message = terminalEndedMessage(keepingTo: corePin, on: id.hostID) { return message }
        // The exit lives in the inventory, which a reconnect empties for a while.
        // Its rows are what say it changed, so the open dialog redraws.
        _ = terminals
        return programExit(of: id)?.code.map(TerminalStatusPresentation.finishedMessage(exitCode:))
    }

    /// Late-bound for the same reason as `terminalRunner(for:)`: a retryable
    /// upload taken before a Host edit must stage over the new session.
    package func imageStager(
        for hostID: Host.ID, beside paneID: String, keepingTo corePin: TerminalCorePin
    ) -> ImageStager {
        { [weak self] image, reporter in
            guard let stager = await self?.hostStates[hostID]?.projection.imageStager(beside: paneID, keepingTo: corePin) else {
                throw TransportError.sshUnreachable(
                    detail: String(localized: "The Host is not connected."))
            }
            return try await stager(image, reporter)
        }
    }

    package func fileStager(
        for hostID: Host.ID, beside paneID: String, keepingTo corePin: TerminalCorePin
    ) -> FileStager {
        { [weak self] file, reporter in
            guard let stager = await self?.hostStates[hostID]?.projection.fileStager(beside: paneID, keepingTo: corePin) else {
                throw TransportError.sshUnreachable(
                    detail: String(localized: "The Host is not connected."))
            }
            return try await stager(file, reporter)
        }
    }

    private func liveTerminalRunner(for hostID: Host.ID) -> TerminalSessionRunner? {
        hostStates[hostID]?.projection.terminalRunner()
    }

    /// Ranged Host-file reads for the terminal usage strip (#325). Late-bound
    /// for the same reason as `imageStager(for:beside:keepingTo:)`: the strip refreshes on a
    /// timer, and a reconnect between two refreshes must not leave it reading
    /// through the transport that was replaced.
    package func sessionFileReader(for hostID: Host.ID) -> SessionFileReader {
        { [weak self] range in
            guard let reader = await self?.liveSessionFileReader(for: hostID) else {
                throw TransportError.sshUnreachable(
                    detail: String(localized: "The Host is not connected."))
            }
            return try await reader(range)
        }
    }

    package func resolveOMPSessionFilePath(for agent: ConsoleAgent) async -> String? {
        if let path = agent.sessionFilePath { return path }
        guard agent.agent.kind == ConsoleAgent.sessionFileAgent,
            hostPlatforms[agent.hostID] == .posix,
            let projection = hostStates[agent.hostID]?.projection,
            projection.usesProcessBoundChat,
            capabilities(for: agent.hostID).offersChat(for: .omp)
        else { return nil }
        guard let evidence = try? await projection.checkChatSession(paneID: agent.agent.paneID, program: .omp)
        else { return nil }
        let sessionID: String
        let transcriptRoot: String?
        let directory: String?
        switch evidence {
        case .bound(let id, let root, let dir):
            sessionID = id
            transcriptRoot = root
            directory = dir
        case .picked(let id, let root):
            sessionID = id
            transcriptRoot = root
            directory = nil
        case .pickUnconfirmed, .unavailable, .launching:
            return nil
        }
        if sessionID.hasPrefix("/") {
            guard RemoteFilePath.isAcceptable(sessionID), sessionID.hasSuffix(".jsonl") else { return nil }
            return sessionID
        }
        let reference = ConversationReference(program: .omp, sessionID: sessionID)
        let directories = [directory, agent.directory, agent.agent.cwd].compactMap { $0 }
        let locator = PiTranscriptLocator(files: chatHostFiles(for: agent.hostID))
        guard let result = try? await locator.locate(
            reference: reference,
            directories: directories,
            sessionsRoot: transcriptRoot,
            searchesEveryProject: transcriptRoot == nil),
            case .success(let path) = result
        else { return nil }
        return path
    }

    private func liveSessionFileReader(for hostID: Host.ID) -> SessionFileReader? {
        hostStates[hostID]?.projection.sessionFileReader()
    }

    /// Model window lookups for the terminal usage strip (#325), late-bound
    /// like `sessionFileReader(for:)`.
    package func modelContextWindowResolver(for hostID: Host.ID) -> ModelContextWindowResolver {
        { [weak self] selector in
            guard let resolver = await self?.liveModelContextWindowResolver(for: hostID) else {
                throw TransportError.sshUnreachable(
                    detail: String(localized: "The Host is not connected."))
            }
            return try await resolver(selector)
        }
    }

    private func liveModelContextWindowResolver(
        for hostID: Host.ID
    ) -> ModelContextWindowResolver? {
        hostStates[hostID]?.projection.modelContextWindowResolver()
    }

    package func workspaces(for hostID: Host.ID) -> [ConsoleWorkspace] {
        access(keyPath: \.workspacesByHost)
        return hostStates[hostID]?.workspaces ?? []
    }

    package func movableWorkspaces(for hostID: Host.ID) -> [ConsoleWorkspace] {
        let all = workspaces(for: hostID)
        guard let allowed = hostStates[hostID]?.projection.movableWorkspaceIDs else { return all }
        return all.filter { allowed.contains($0.id) }
    }

    /// The projection behind every Host-scoped RPC; an unconnected Host
    /// fails loudly instead of silently dropping the action.
    package func knownHomeDirectory(on hostID: Host.ID) -> String? {
        (hostStates[hostID]?.projection as? RexConsoleProjection)?.knownHomeDirectory
    }

    package func rexBannerRecipient(for id: ConsoleAgent.ID) -> RexBannerRecipient? {
        (hostStates[id.hostID]?.projection as? RexConsoleProjection)?.bannerRecipient(for: id.paneID)
    }

    package func verifyRexBannerRecipient(_ captured: RexBannerRecipient, for id: ConsoleAgent.ID) async -> Bool {
        guard let rex = hostStates[id.hostID]?.projection as? RexConsoleProjection,
            await rex.verifyBannerRecipient(captured, for: id.paneID)
        else { return false }
        return hostStates[id.hostID]?.projection === rex
    }

    package func runAgentMessage(_ script: Data, on hostID: Host.ID) async throws -> String {
        try await projection(for: hostID).withHostServices { try await $0.runAgentMessage(script) }
    }

    package func piModelSwitcher(for agent: ConsoleAgent, sessionID: String) -> PiModelSwitcher {
        if let existing = piModelSwitchers[agent.id], existing.sessionID == sessionID { return existing }
        let hostID = agent.hostID
        let switcher = PiModelSwitcher(sessionID: sessionID) { [weak self] script in
            guard let self else { throw CancellationError() }
            return try await self.runPiModelBridge(script, on: hostID)
        }
        piModelSwitchers[agent.id] = switcher
        return switcher
    }

    package func runPiModelBridge(_ script: Data, on hostID: Host.ID) async throws -> String {
        try await projection(for: hostID).withHostServices { try await $0.runPiModelBridge(script) }
    }

    private func projection(for hostID: Host.ID) throws -> any ConsoleHostProjection {
        guard let projection = hostStates[hostID]?.projection else {
            throw TransportError.sshUnreachable(
                detail: String(localized: "The Host is not connected."))
        }
        return projection
    }

    package func readHostSystemMetrics(for hostID: Host.ID) async throws -> HostSystemMetrics {
        try await projection(for: hostID).readHostSystemMetrics()
    }

    /// Learns the Host's platform on its current connection, at most once
    /// per connection. A failure keeps the last answer and lets the next
    /// call ask again.
    package func resolveHostPlatform(_ hostID: Host.ID) async {
        guard let projection = hostStates[hostID]?.projection else { return }
        let generation = projection.transportGeneration
        guard hostStates[hostID]?.platformGeneration != generation else { return }
        hostStates[hostID]?.platformGeneration = generation
        let platform: HostPlatform
        do {
            platform = try await projection.withHostServices { services in
                try await services.hostPlatform()
            }
        } catch {
            if hostStates[hostID]?.projection === projection,
                hostStates[hostID]?.platformGeneration == generation
            {
                hostStates[hostID]?.platformGeneration = nil
            }
            return
        }
        await yieldToActiveAgentListScroll()
        guard hostStates[hostID]?.projection === projection,
            projection.transportGeneration == generation
        else { return }
        if updateHostField(\.platform, for: hostID, to: platform, notifying: \.hostPlatforms) {
            rebuildCapabilities()
        }
        syncCachedChats([projection])
        reconcileChatPrefetches([projection])
        reconcileAgyAnnotationTitles()
    }

    package func availableAgentKinds(on hostID: Host.ID) async throws -> [SupportedAgentKind] {
        let projection = try projection(for: hostID)
        agentDetectionAsks &+= 1
        let ask = agentDetectionAsks
        let revision = projection.agentDetectionRevision
        let kinds = try await projection.availableAgentKinds()
        rememberDetection(on: projection) { detection in
            // An answer the Host has since dropped its part of is not kept:
            // the form that asked still has it, and the next open asks again.
            guard ask > detection.kindsAsk, projection.agentDetectionRevision == revision else { return }
            detection.kinds = kinds
            detection.kindsAsk = ask
            detection.revision = revision
        }
        return kinds
    }

    package func availableTemplates(on hostID: Host.ID) async throws -> [AgentTemplate] {
        let projection = try projection(for: hostID)
        agentDetectionAsks &+= 1
        let ask = agentDetectionAsks
        let templates = try await projection.availableTemplates()
        rememberDetection(on: projection) { detection in
            guard ask > detection.templatesAsk else { return }
            detection.templates = templates
            detection.templatesAsk = ask
        }
        return templates
    }

    /// What `hostID` last answered, on this connection or one before it: its
    /// Agent kinds, unless it has since dropped what a launch from that list
    /// needs, and its Templates. Templates alone are an answer, since a Host
    /// whose shell fails detection still starts them. Nil when neither is.
    package func detectedAgents(on hostID: Host.ID) -> StartAgentStore.DetectedAgents? {
        guard let state = hostStates[hostID], let detection = state.agentDetection else { return nil }
        let kinds = detection.revision == state.projection.agentDetectionRevision ? detection.kinds : nil
        guard kinds != nil || !detection.templates.isEmpty else { return nil }
        return StartAgentStore.DetectedAgents(kinds: kinds ?? [], templates: detection.templates)
    }

    /// Keeps an answer only while the Host that gave it is still listed as it
    /// was then.
    private func rememberDetection(
        on projection: any ConsoleHostProjection,
        _ update: (inout HostRuntimeState.AgentDetection) -> Void
    ) {
        let hostID = projection.host.id
        guard hostStates[hostID]?.projection === projection else { return }
        var detection = hostStates[hostID]?.agentDetection ?? HostRuntimeState.AgentDetection()
        update(&detection)
        hostStates[hostID]?.agentDetection = detection
    }

    @discardableResult
    package func startTemplate(
        _ request: TemplateLaunchRequest, on hostID: Host.ID
    ) async throws -> Agent {
        let agent = try await projection(for: hostID).startTemplate(request)
        flushScheduledRebuild()
        return agent
    }

    /// See `ConsoleHostProjection.launchDirectory(ofWorkspace:asked:)`.
    package func launchDirectory(ofWorkspace workspaceID: String, asked: String, on hostID: Host.ID) -> String {
        hostStates[hostID]?.projection.launchDirectory(ofWorkspace: workspaceID, asked: asked) ?? asked
    }

    /// See `ConsoleHostProjection.programExit(ofPane:)`.
    package func programExit(of id: ConsoleAgent.ID) -> ProgramExit? {
        hostStates[id.hostID]?.projection.programExit(ofPane: id.paneID)
    }

    /// The names a new Agent's generated default keeps clear of on `hostID`.
    package func takenAgentNames(on hostID: Host.ID) -> Set<String> {
        Set(agents.filter { $0.hostID == hostID }.compactMap { $0.agent.name })
            .union(hostStates[hostID]?.projection.heldTerminalNames ?? [])
    }

    /// Resolves the Host's remote home directory for the New Workspace
    /// directory browser (#280). Throws the error's own presentation,
    /// including homeDirectoryUnresolvable when the probe fails.
    package func remoteHomeDirectory(on hostID: Host.ID) async throws -> String {
        try await projection(for: hostID).remoteHomeDirectory()
    }

    /// Saves New Agent's long first prompt in private Host temporary storage,
    /// as an attached file is saved, and returns its path there.
    package func stagePrompt(_ prompt: String, on hostID: Host.ID) async throws -> String {
        let data = Data(prompt.utf8)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).md")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let file = PreparedFile(
            fileURL: url, fileExtension: "md", byteCount: Int64(data.count), pickedName: "prompt.md")
        return try await projection(for: hostID).withHostServices { services in
            try await services.stageFile(file) { _ in }.path
        }
    }

    /// Lists one absolute remote path's subdirectories for the New Workspace
    /// directory browser (#280).
    package func listRemoteDirectories(at path: String, on hostID: Host.ID) async throws -> RemoteDirectoryListing {
        try await projection(for: hostID).listRemoteDirectories(at: path)
    }

    package func makeRemoteDirectory(at path: String, on hostID: Host.ID) async throws {
        try await projection(for: hostID).makeRemoteDirectory(at: path)
    }

    private struct SkillsCacheKey: Hashable {
        let hostID: Host.ID
        let generation: UInt64
        let kind: SupportedAgentKind
        let projectRoot: String?
    }

    /// The Skills pane's data source: probes the Host over its live Console
    /// connection, cached per (connection, kind, project root) until the
    /// connection is replaced. `forceRefresh` is the pane's manual refresh.
    package func fetchSkills(
        kind: SupportedAgentKind,
        projectRoot: String?,
        on hostID: Host.ID,
        forceRefresh: Bool = false
    ) async throws -> [AgentSkill] {
        let generation = hostConnectionGenerations[hostID] ?? 0
        let key = SkillsCacheKey(
            hostID: hostID, generation: generation, kind: kind, projectRoot: projectRoot)
        if !forceRefresh, let cached = skillsCache[key] {
            return cached
        }
        let query = SkillListQuery(kind: kind, projectRoot: projectRoot)
        let skills = try await projection(for: hostID).withProjectReads { services in
            try await services.listSkills(query)
        }
        skillsCache = skillsCache.filter {
            $0.key.hostID != hostID || $0.key.generation == generation
        }
        skillsCache[key] = skills
        return skills
    }

    /// The skill content sheet's data source: reads one skill document over
    /// the Host's live Console connection. Uncached — it is user-triggered,
    /// one file at a time.
    package func readSkillFile(path: String, on hostID: Host.ID) async throws -> String {
        try await projection(for: hostID).withProjectReads { services in
            try await services.readSkillFile(atPath: path)
        }
    }

    /// Antigravity CLI's model catalog on a Host (`agy models`), cached per
    /// Host connection once non-empty so subsequent agy Chats open the menu
    /// immediately while an unauthenticated or transient empty read retries.
    package func fetchAgyModels(on hostID: Host.ID) async throws -> [AgyModelCatalog.Choice] {
        let generation = hostStates[hostID]?.connectionGeneration ?? 0
        if let cached = hostStates[hostID]?.agyModelsCache, cached.generation == generation {
            return cached.models
        }
        let models: [AgyModelCatalog.Choice]
        if let rex = hostStates[hostID]?.projection as? RexConsoleProjection {
            models = try await rex.listAgyModels()
        } else {
            models = try await projection(for: hostID).withHostServices { services in
                try await services.listAgyModels()
            }
        }
        if !models.isEmpty {
            hostStates[hostID]?.agyModelsCache = HostRuntimeState.CachedAgyModels(
                generation: generation, models: models)
        }
        return models
    }

    package func gitExecGate(for hostID: Host.ID) -> GitExecGate {
        hostStates[hostID]?.gitExecGate ?? GitExecGate()
    }

    /// The Changes view's listing for one untracked directory. Uncached, like
    /// the document itself: the expansion lives only in the view's store.
    package func listUntrackedDirectory(
        _ request: UntrackedDirectoryRequest, on hostID: Host.ID
    ) async throws -> UntrackedDirectoryListing {
        try await projection(for: hostID).withProjectReads { services in
            try await services.listUntrackedDirectory(request)
        }
    }

    /// The Changes view's and the Agents list's data source: one git read
    /// over the Host's live Console connection. Uncached: each document
    /// lives only in the store that asked for it.
    package func readChanges(
        _ request: ChangesReadRequest, on hostID: Host.ID
    ) async throws -> CheckoutChangesRead {
        try await projection(for: hostID).withProjectReads { services in
            try await services.readChanges(request)
        }
    }

    /// Reads only the open file through the Host's existing connection.
    package func readFilePatch(
        _ request: FilePatchRequest, on hostID: Host.ID
    ) async throws -> FilePatch {
        try await projection(for: hostID).withProjectReads { services in
            try await services.readFilePatch(request)
        }
    }

    package func readCommitLog(
        _ request: CommitLogRequest, on hostID: Host.ID
    ) async throws -> CommitLogPage {
        try await projection(for: hostID).withProjectReads { services in
            try await services.readCommitLog(request)
        }
    }

    package func readCommit(
        _ request: CommitDetailRequest, on hostID: Host.ID
    ) async throws -> CommitDetail {
        try await projection(for: hostID).withProjectReads { services in
            try await services.readCommit(request)
        }
    }

    /// Composer's one-shot delivery source. Prompts borrow the Host's current
    /// Console connection rather than dialing a parallel connection or holding
    /// an RPC open for Agent completion.
    package func promptAgent(_ params: AgentPromptParams, on hostID: Host.ID) async throws -> Agent {
        try requireNoTitleRename(.init(hostID: hostID, paneID: params.target))
        return try await projection(for: hostID).promptAgent(params)
    }

    /// The Agent's screen as herdr renders it now, colors kept
    /// (`agent.read`). Chat reads it around a send instead of the Attach
    /// PTY, which it never touches.
    package func readAgentScreen(
        _ paneID: String, on hostID: Host.ID, keepingTo corePin: TerminalCorePin? = nil
    ) async throws -> ANSIScreen {
        guard !hasLeftCore(corePin, on: hostID) else { throw leftCoreError(on: hostID) }
        return try await projection(for: hostID).readAgentScreen(paneID)
    }

    package func sessionUsageStore(for agentID: ConsoleAgent.ID) -> AgentSessionUsageStore {
        if let existing = sessionUsageStores[agentID] {
            if let index = sessionUsageOrder.firstIndex(of: agentID) {
                sessionUsageOrder.remove(at: index)
            }
            sessionUsageOrder.append(agentID)
            return existing
        }
        let created = AgentSessionUsageStore()
        if sessionUsageStores.count >= Self.maximumSessionUsageStores,
            let oldest = sessionUsageOrder.first
        {
            sessionUsageOrder.removeFirst()
            sessionUsageStores.removeValue(forKey: oldest)
        }
        sessionUsageStores[agentID] = created
        sessionUsageOrder.append(agentID)
        return created
    }

    package func localTerminalScreen(_ paneID: String, on hostID: Host.ID) -> ANSIScreen? {
        guard let text = agentTerminals.localViewportText(hostID: hostID, paneID: paneID)
            ?? terminalConnections.localViewportText(hostID: hostID, paneID: paneID)
        else { return nil }
        return ANSIScreenDecoder.decode(text)
    }

    package func readTerminalScreens(_ paneIDs: [String], on hostID: Host.ID) async -> [String: ANSIScreen]? {
        guard let tmux = hostStates[hostID]?.projection as? TmuxConsoleProjection else { return nil }
        return try? await tmux.capturePaneScreens(paneIDs)
    }

    package func readTerminalScreen(_ paneID: String, on hostID: Host.ID) async throws -> ANSIScreen {
        try await projection(for: hostID).readTerminalScreen(paneID)
    }

    package func agentStatus(of terminal: ConsoleTerminal) -> AgentStatus? {
        guard let id = terminal.agentID else { return nil }
        return agents.first { $0.id == id }?.agent.status
    }

    /// Presses keys in the Agent's program (`agent.send_keys`): a Blocked
    /// card's answers and the Agent controls, never through the Attach PTY.
    package func sendAgentKeys(
        _ keys: [String], to paneID: String, on hostID: Host.ID, keepingTo corePin: TerminalCorePin? = nil
    ) async throws {
        try requireNoTitleRename(.init(hostID: hostID, paneID: paneID))
        guard !hasLeftCore(corePin, on: hostID) else {
            throw HerdrCoreChatTyping.Refusal(message: leftCoreError(on: hostID).presentation.message)
        }
        try requireReadyForInput(hostID)
        let currentAgent = (hostStates[hostID]?.projection as? TmuxConsoleProjection)?.agentsByPane[paneID]?.agent
        let declines =
            keys == ["esc"]
            && TmuxConsoleProjection.toolsEscapeDeclines(
                kind: currentAgent?.kind, status: currentAgent?.status ?? .unknown)
        try await projection(for: hostID).sendAgentKeys(keys, to: paneID)
        if declines, !hasLeftCore(corePin, on: hostID),
            let tmux = hostStates[hostID]?.projection as? TmuxConsoleProjection
        {
            _ = await tmux.recordHeelerAnswer(declines: true, on: paneID)
        }
    }

    /// Types one line of text into the Agent's pane (`pane.send_input`): a
    /// Blocked card's note or typed answer.
    package func pasteIntoAgent(_ text: String, paneID: String, on hostID: Host.ID) async throws {
        try requireNoTitleRename(.init(hostID: hostID, paneID: paneID))
        try requireReadyForInput(hostID)
        try await projection(for: hostID).pasteIntoAgent(text, paneID: paneID)
    }

    /// Recovery rejects new input rather than holding it for the replacement.
    /// Nothing left Heeler, which a core Host's Chat tells from a key that may have gone.
    private func requireReadyForInput(_ hostID: Host.ID) throws {
        guard isHostReadyForInput(hostID) else {
            if hostStates[hostID]?.projection.usesProcessBoundChat == true {
                throw HerdrCoreChatTyping.Refusal(message: String(localized: "The Host is not ready."))
            }
            throw TransportError.sshUnreachable(detail: String(localized: "The Host is not ready."))
        }
    }

    /// One Composer and staging per selected Agent for the lifetime of its
    /// Host catalog entry. A failed Host's placeholder may replace the Console
    /// detail; retaining the session here keeps its entirely local draft intact.
    package func composerSession(for agent: ConsoleAgent) -> AgentComposerSession {
        let hostID = agent.hostID
        // Another core's Agent is another Agent. A detail still open on the old
        // one keeps its own session, which keeps to the old core (`ConsoleDetailCores`).
        if let existing = composerSessions[agent.id] {
            if !hasLeftCore(existing.corePin, on: hostID) { return existing }
            existing.end()
        }
        let corePin = self.corePin(on: hostID)
        let checkedSend = hostStates[hostID]?.projection.checkedComposerSend(
            for: agent.agent.paneID, keepingTo: corePin,
            live: { [weak self] in self?.hostStates[hostID]?.projection })
        let composer = AgentComposerStore(
            target: agent.agent.paneID,
            initialStatus: agent.agent.status,
            statusUpdates: agentStatusUpdates(for: agent.id),
            checkedSend: checkedSend,
            unsent: unsentText.text(of: agent.id)
        ) { [weak self] params in
            guard let self else { throw TransportError.cancelled }
            return try await self.promptAgent(params, on: hostID)
        }
        composer.offersStopWhileBlocked = catalog.first(where: { $0.id == hostID })?.serverKind == .tmux
        composer.isConnectionAvailable = isHostReadyForInput(hostID)
        composer.isConnectionRecovering = connectionRecoveryTitle(for: hostID) != nil
        let paneID = agent.agent.paneID
        let session = AgentComposerSession(
            composer: composer,
            stageImage: imageStager(for: hostID, beside: paneID, keepingTo: corePin),
            stageFile: fileStager(for: hostID, beside: paneID, keepingTo: corePin),
            corePin: corePin,
            saysTransportFailures: hostStates[hostID]?.projection.stagingSaysTransportFailures == true,
            filePreparer: WindowsCoreFilePreparer(isOnWindows: { [weak self] in
                self?.capabilities(for: hostID).isNativeWindowsCore == true
            }),
            // Weak: the store holds the session, which holds the keys.
            sendAgentKeys: { [weak self] keys in
                guard let self else { throw TransportError.cancelled }
                try await self.sendAgentKeys(keys, to: paneID, on: hostID, keepingTo: corePin)
            })
        composerSessions[agent.id] = session
        requestHostPlatforms(Array(hostStates.values.map(\.projection)))
        return session
    }

    package func sendAntigravitySettingCommand(
        _ command: String, for agent: ConsoleAgent, keepingTo corePin: TerminalCorePin,
        verifying: ComposerWriteVerification
    ) async -> CheckedSendOutcome {
        let hostID = agent.hostID
        guard let sender = hostStates[hostID]?.projection.checkedComposerSend(
            for: agent.agent.paneID, keepingTo: corePin,
            live: { [weak self] in self?.hostStates[hostID]?.projection })
        else {
            return .failed(String(localized: "The Host is not connected."))
        }
        return await sender.send(command, route: .chat, attach: nil, verifying: verifying)
    }

    package func shellCommandScreenIO(
        for agent: ConsoleAgent,
        fallback: BlockedScreenIO,
        keepingTo corePin: TerminalCorePin,
        verifying: ComposerWriteVerification?
    ) -> BlockedScreenIO {
        guard let rex = hostStates[agent.hostID]?.projection as? RexConsoleProjection else {
            return fallback
        }
        guard rex.admits(corePin), let typing = try? rex.chatTyping(at: agent.agent.paneID) else {
            var unavailable = BlockedScreenIO.unavailable
            unavailable.readScreen = { throw TransportError.rexServerGone }
            return unavailable
        }
        return typing.shellCommandScreen(verifying: verifying)
    }

    /// Whether this Host keeps Program Status on its own tmux socket, so a
    /// decline or another answer from Heeler can write it.
    package func recordsHeelerAnswers(on hostID: Host.ID) -> Bool {
        hostStates[hostID]?.projection is TmuxConsoleProjection
    }

    /// Writes idle when `declines`, otherwise working. A Host that does not
    /// record answers writes nothing.
    @discardableResult
    package func recordHeelerAnswer(declines: Bool, for agent: ConsoleAgent) async -> TmuxStatusWrite.Outcome {
        guard let tmux = hostStates[agent.hostID]?.projection as? TmuxConsoleProjection else { return .failed }
        return await tmux.recordHeelerAnswer(declines: declines, on: agent.agent.paneID)
    }

    /// The terminal Composer's Stop, or nil to keep Send. A projection that
    /// supplies Stop says whether this Pane gets one. One that does not keeps
    /// Esc, which Grok Build does not take. `pressEsc` is that Esc.
    package func terminalInterrupt(
        for agent: ConsoleAgent,
        keepingTo corePin: TerminalCorePin? = nil,
        attach: AgentAttachStore? = nil,
        pressEsc: @escaping @MainActor () async -> AgentInterruptOutcome
    ) -> AgentComposerInterrupt? {
        guard capabilities(for: agent.hostID).composerStop else { return nil }
        let hostID = agent.hostID
        let pin = corePin ?? TerminalCorePin()
        if let tmux = hostStates[hostID]?.projection as? TmuxConsoleProjection {
            return tmux.terminalStop(
                for: agent.agent.paneID, keepingTo: pin, attach: attach,
                live: { [weak self] in self?.hostStates[hostID]?.projection }
            ).map { flushingRebuildAfter($0) }
        }
        switch hostStates[hostID]?.projection.checkedTerminalStop(
            for: agent.agent.paneID, keepingTo: pin,
            live: { [weak self] in self?.hostStates[hostID]?.projection }
        ) {
        case .interrupt(let interrupt): return flushingRebuildAfter(interrupt)
        case .keepSend: return nil
        case nil: return .terminal(forAgentKind: agent.agent.kind, pressEsc)
        }
    }

    private func flushingRebuildAfter(_ interrupt: AgentComposerInterrupt) -> AgentComposerInterrupt {
        var wrapped = interrupt
        let perform = interrupt.perform
        wrapped.perform = { [weak self] in
            let outcome = await perform()
            self?.flushScheduledRebuild()
            return outcome
        }
        return wrapped
    }

    package func composerStore(for agent: ConsoleAgent) -> AgentComposerStore {
        composerSession(for: agent).composer
    }

    /// The live process's opt-in, never a saved transcript or a terminal's launch command.
    package func claudePermissionLaunch(
        for agent: ConsoleAgent, corePin: TerminalCorePin
    ) async throws -> ClaudePermissionMode.Launch? {
        let projection = try projection(for: agent.hostID)
        if projection.usesProcessBoundChat {
            guard !hasLeftCore(corePin, on: agent.hostID) else { return nil }
            return try await projection.claudePermissionLaunch(paneID: agent.agent.paneID)
        }
        let info = try await projection.processInfo(paneID: agent.agent.paneID)
        guard let pid = ClaudePermissionMode.processID(in: info) else { return nil }
        let facts = try await projection.withHostServices {
            try await $0.readProcesses(ClaudePermissionMode.request(pid: pid))
        }
        let current = try await projection.processInfo(paneID: agent.agent.paneID)
        guard ClaudePermissionMode.processID(in: current) == pid, let process = facts[pid] else { return nil }
        return ClaudePermissionMode.Launch(pid: pid, facts: process)
    }

    /// The Agent's Chat (ADR 0024), made on first use and kept while the
    /// Agent and its Host entry last. Nil when the Host is not in the
    /// catalog or the program has no transcript adapter.
    package func existingChatStore(for id: ConsoleAgent.ID) -> AgentChatStore? {
        chatStores[id]
    }

    package func isPrefetchingChat(on hostID: Host.ID) -> Bool {
        chatPrefetchTasks[hostID] != nil
    }

    package func chatStore(for agent: ConsoleAgent, program: ChatProgram) -> AgentChatStore? {
        let capabilities = capabilities(for: agent.hostID)
        let savedChat = isSavedChat(agent.id)
        if let existing = chatStores[agent.id], existing.program == program {
            touchChatStore(agent.id)
            return existing
        }
        guard savedChat
            || (capabilities.chat && capabilities.offersChat(for: program) && knownChatPlatform(on: agent.hostID) != nil)
        else { return nil }
        guard let hostProjection = hostStates[agent.hostID]?.projection, let adapter = chatAdapter(program) else {
            return nil
        }
        let host = hostProjection.host
        let processBound = hostProjection.usesProcessBoundChat ? hostProjection : nil
        let resolvedCoreScope = processBound.flatMap {
            $0.chatCacheScope ?? (savedChat ? cachedChats.cachedCoreScope(for: agent.agent, on: host) : nil)
        }
        if processBound != nil, resolvedCoreScope == nil { return nil }
        chatStores[agent.id]?.end()
        let hostID = agent.hostID
        let paneID = agent.agent.paneID
        var files = chatHostFiles(for: hostID, agentID: agent.id)
        if program == .amp {
            guard hostProjection is any AmpChatProjection else { return nil }
            let readOnly = capabilities.readOnlyChatPrograms.contains(.amp)
            files.amp = AmpChatConnection(pane: paneID, readOnly: readOnly) { [weak self, weak hostProjection] in
                guard let live = self?.hostStates[hostID]?.projection, !readOnly || live === hostProjection,
                      let amp = live as? any AmpChatProjection else { throw TransportError.cancelled }
                return amp
            }
        }
        var source = AgentChatSource(
            hostID: hostID, socketLocation: host.socketLocation,
            files: files,
            agentInfo: { [weak self] in
                guard let self else { throw TransportError.cancelled }
                return try await self.liveChatAgentInfo(hostID: hostID, paneID: paneID)
            },
            cache: chatCache, adapter: adapter, fileCache: hostFileCache,
            cachedSession: { [weak self] agent in
                guard let self else { return nil }
                if let seed = await self.resumeSeed(for: ConsoleAgent.ID(hostID: hostID, paneID: paneID)) {
                    return seed
                }
                return await self.cachedChats.cachedSession(for: agent, on: host, coreScope: resolvedCoreScope)
            },
            processInfo: { [weak self] in
                guard let self else { throw TransportError.cancelled }
                return try await self.projection(for: hostID).processInfo(paneID: paneID)
            },
            screen: BlockedScreenIO(
                readScreen: { [weak self] in
                    guard let self else { throw TransportError.cancelled }
                    return try await self.readAgentScreen(paneID, on: hostID)
                },
                sendKeys: { [weak self] keys in
                    guard let self else { throw TransportError.cancelled }
                    try await self.sendAgentKeys(keys, to: paneID, on: hostID)
                },
                paste: { [weak self] text in
                    guard let self else { throw TransportError.cancelled }
                    try await self.pasteIntoAgent(text, paneID: paneID, on: hostID)
                }))
        source.requiresIndependentInputSession = hostProjection is RexConsoleProjection
        if program == .claude, hostProjection is HostConsoleProjection {
            let live = HerdrTUIClaudeSession(
                files: files,
                processInfo: { [weak self] in
                    guard let self else { throw TransportError.cancelled }
                    return try await self.projection(for: hostID).processInfo(paneID: paneID)
                },
                processes: { [weak self] request in
                    guard let self else { throw TransportError.cancelled }
                    return try await self.projection(for: hostID)
                        .withHostServices { try await $0.readProcesses(request) }
                })
            source.agentInfo = { [weak self] in
                guard let self else { throw TransportError.cancelled }
                return try await self.liveChatAgentInfo(hostID: hostID, paneID: paneID, following: live)
            }
            source.movedTranscriptRoot = { live.configRoot(for: $0) }
        }
        if let typing = hostProjection.checkedChatTyping(at: paneID) {
            source.screen = typing.blockedScreen
        }
        if program == .agy, !(hostProjection is RexConsoleProjection) {
            let projection = hostProjection
            source.screen.answerAgy = { [weak self] request, conversation in
                guard let self else { throw TransportError.cancelled }
                if await self.hostPlatforms[hostID] == .nativeWindows { return .absent }
                let info = try? await self.projection(for: hostID).processInfo(paneID: paneID)
                let pids = info?.foregroundProcesses?.map(\.pid) ?? []
                guard !pids.isEmpty else { return .absent }
                let script = AgyAnswer.deliveryScript(
                    processIDs: pids, request: request, conversation: conversation)
                let output: String
                do {
                    output = try await projection.withHostServices { try await $0.runPiQuestionAnswer(script) }
                } catch TransportError.hostFeatureUnavailable {
                    return .absent
                }
                return AgyAnswer.outcome(stdout: output)
            }
        }
        if program == .agy {
            source.memberApprovals = .live(
                canAnswer: hostProjection.answersAgyMembers,
                processIDs: { [weak self] in
                    guard let self else { throw TransportError.cancelled }
                    if await self.hostPlatforms[hostID] == .nativeWindows {
                        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Chat"))
                    }
                    return try await self.projection(for: hostID).agyProcessIDs(paneID: paneID)
                },
                run: { [weak self] script, isAnswer in
                    guard let self else { throw TransportError.cancelled }
                    return try await self.projection(for: hostID).runAgyMemberScript(script, isAnswer: isAnswer)
                })
        }
        if program == .claude, hostProjection is HostConsoleProjection {
            let projection = hostProjection
            let availability = ClaudeAnswer.Availability()
            source.screen.prepareClaudeAnswer = { [weak self] choice, request in
                guard let self, await !availability.skips else { return nil }
                let info = try await self.projection(for: hostID).processInfo(paneID: paneID)
                let pids = info.foregroundProcesses?.map(\.pid) ?? []
                guard !pids.isEmpty else { return nil }
                let listing = ClaudeAnswer.listScript(processIDs: pids)
                let output = try await projection.withHostServices { try await $0.runPiQuestionAnswer(listing) }
                if ClaudeAnswer.isOff(stdout: output) { await availability.noteOff() }
                guard let decision = ClaudeAnswer.decision(choice, for: request, among: ClaudeAnswer.waiting(stdout: output))
                else { return nil }
                let script = ClaudeAnswer.deliveryScript(name: decision.name, payload: decision.payload)
                return {
                    ClaudeAnswer.outcome(
                        stdout: try await projection.withHostServices { try await $0.runPiQuestionAnswer(script) })
                }
            }
        }
        if program == .codex, hostProjection is HostConsoleProjection {
            source.screen.answerCodex = { [weak self] choice in
                guard let self,
                    let tui = try await self.projection(for: hostID) as? HostConsoleProjection,
                    let path = try await tui.codexSharedServerSocketPath(paneID: paneID)
                else { return .absent }
                let socket = try await tui.withHostServices { try await $0.openWebSocket(socketPath: path) }
                return await CodexAnswer.deliver(choice, over: socket)
            }
        }
        if program == .pi || program == .omp, !(hostProjection is RexConsoleProjection) {
            let projection = hostProjection
            source.screen.answerPiQuestion = { callID, payload in
                let script = PiQuestionAnswer.deliveryScript(callID: callID, payload: payload)
                let output = try await projection.withHostServices { try await $0.runPiQuestionAnswer(script) }
                return PiQuestionAnswer.outcome(stdout: output)
            }
            if program == .omp {
                source.screen.piQuestionWaiting = { callID in
                    let script = PiQuestionAnswer.waitingScript(callID: callID)
                    let output = try? await projection.withHostServices { try await $0.runPiQuestionAnswer(script) }
                    return output.map(PiQuestionAnswer.isWaiting(stdout:)) ?? false
                }
            }
        }
        if program == .claude, hostProjection is HostConsoleProjection {
            source.screen.readHistory = { [weak self] in
                guard let self, let tui = try await self.projection(for: hostID) as? HostConsoleProjection else {
                    throw TransportError.cancelled
                }
                return try await tui.readAgentHistory(paneID, lines: 200)
            }
        }
        if program.pinsComposerToSession {
            source.screen.hostName = host.name
            source.screen.droidTarget = { [weak self] in
                guard let live = await self?.hostStates[hostID]?.projection else { return nil }
                return try await live.chatInputTarget(paneID: paneID, program: program)
            }
        }
        if program.pinsComposerToSession, let tui = hostProjection as? HostConsoleProjection {
            source.sessionEvidence = { try await tui.droidSessionEvidence(paneID: paneID, program: program) }
        }
        source.sessionSeed = { [weak self] in
            self?.sessionSeed(for: ConsoleAgent.ID(hostID: hostID, paneID: paneID))
        }
        source.onConversationFollowed = { [weak self] in
            self?.endedResumes.clearNewLaunch(ConsoleAgent.ID(hostID: hostID, paneID: paneID))
        }
        source.rememberSwitch = { [weak self] reported, target in
            self?.rememberSwitch(
                of: ConsoleAgent.ID(hostID: hostID, paneID: paneID), program: program, reported: reported, target: target)
        }
        source.forgetSwitch = { [weak self] in
            self?.followRecords.remove(ConsoleAgent.ID(hostID: hostID, paneID: paneID))
        }
        if program == .codex, hostProjection is HostConsoleProjection {
            let agentID = agent.id
            source.isSavedChat = { [weak self] in
                self?.isSavedChat(agentID) ?? false
            }
            source.codexThreadHold = { [weak self] in
                guard let self else { throw TransportError.cancelled }
                guard !(await self.isSavedChat(agentID)),
                    let tui = try await self.projection(for: hostID) as? HostConsoleProjection
                else { return nil }
                return try await tui.codexThreadHold(paneID: paneID)
            }
        }
        if let processBound {
            source.processInfo = nil
            source.coreScope = resolvedCoreScope
            source.sessionEvidence = { [weak self] in
                guard let self else { throw TransportError.cancelled }
                return try await self.checkChatSession(paneID: paneID, program: program, on: hostID)
            }
            source.picks = chatPicks(paneID: paneID, program: program, on: hostID, scope: resolvedCoreScope)
            source.onProcessSessionBound = { [weak self] session, scope in
                guard let self, let projection = self.hostStates[hostID]?.projection,
                    projection.usesProcessBoundChat,
                    self.hostPlatforms[hostID] == .posix,
                    let snapshot = projection.agentsByPane[paneID]
                else { return }
                let fresh = Agent(
                    terminalID: snapshot.agent.terminalID,
                    kind: snapshot.agent.kind,
                    title: snapshot.agent.title,
                    status: snapshot.agent.status,
                    workspaceID: snapshot.agent.workspaceID,
                    tabID: snapshot.agent.tabID,
                    paneID: snapshot.agent.paneID,
                    cwd: snapshot.agent.cwd,
                    revision: snapshot.agent.revision,
                    name: snapshot.agent.name,
                    terminalTitle: snapshot.agent.terminalTitle,
                    terminalTitleStripped: snapshot.agent.terminalTitleStripped,
                    paneTitle: snapshot.agent.paneTitle,
                    agentSession: session,
                    tokens: snapshot.agent.tokens,
                    stateLabels: snapshot.agent.stateLabels,
                    stateChangeSeq: snapshot.agent.stateChangeSeq,
                    foregroundCwd: snapshot.agent.foregroundCwd)
                let resolvedTitle =
                    self.agyTitles.knownTitle(for: fresh, id: agent.id)
                    ?? (self.agyTitles.hasResolvedState(for: snapshot)
                        ? nil
                        : self.cachedChats.cachedConversationTitle(
                            for: fresh, on: projection.host,
                            coreScope: scope ?? projection.chatCacheScope))
                let cachedFresh = resolvedTitle.map(fresh.applyingConversationTitle) ?? fresh
                self.cachedChats.confirm(
                    cachedFresh, for: snapshot, conversationTitle: resolvedTitle,
                    coreScope: scope ?? projection.chatCacheScope, on: projection.host)
            }
            chatSessionEventRevisions[agent.id] = processBound.sessionEventRevision(of: paneID)
        }
        if program == .agy, capabilities.checksAntigravityChat {
            source.picks = nil
        }
        if let amp = files.amp {
            if amp.isReadOnly { source.screen = .unavailable }
            source.picks = nil
            source.sessionEvidence = { try await amp.evidence() }
        }
        if program == .agy {
            source.onAgyConversationBound = { [weak self] root, rootID in
                guard let self, let projection = self.hostStates[hostID]?.projection,
                    let current = projection.agentsByPane[paneID] ?? projection.departedAgentsByPane[paneID]
                else { return }
                // Ignore a binding reported by a Chat store whose `agentSession`
                // has not yet caught up with a newer snapshot on the projection,
                // so the previous conversation never aliases the new session id.
                if let chat = self.chatStores[agent.id],
                    chat.agent.agentSession != current.agent.agentSession
                {
                    return
                }
                let clearedProcessBinding =
                    projection.usesProcessBoundChat
                    && current.agent.agentSession == nil
                    && (root == nil || rootID == nil)
                let hadAgyTitle = self.agyTitles.knownTitle(for: current.agent, id: agent.id) != nil
                var hadCachedTitle = false
                if clearedProcessBinding, let live = projection.agentsByPane[paneID] {
                    hadCachedTitle =
                        self.cachedChats.cachedConversationTitle(
                            for: live.agent, on: projection.host, coreScope: projection.chatCacheScope) != nil
                    self.cachedChats.confirm(
                        live.agent, for: live, conversationTitle: nil,
                        coreScope: projection.chatCacheScope, on: projection.host)
                }
                self.agyTitles.noteChatBinding(
                    for: agent.id, agent: current.agent,
                    generation: projection.transportGeneration,
                    root: root, rootID: rootID)
                if hadCachedTitle, !hadAgyTitle, !self.isRebuilding {
                    self.scheduleRebuild(hostID: hostID)
                }
                self.reconcileAgyAnnotationTitles()
            }
        }
        if program.promotesBackgroundWorkToWorking {
            source.onRunningBackgroundWorkChanged = { [weak self] _ in
                guard let self, !self.isRebuilding else { return }
                self.scheduleRebuild(hostID: hostID)
            }
        }
        source.onDidBecomeVisible = { [weak self] in
            self?.touchChatStore(agent.id)
            self?.preemptBackgroundPrefetchForVisibleChat(agent.id)
        }
        source.onWillPerformVisibleRead = { [weak self] in
            self?.preemptBackgroundPrefetchForVisibleChat(agent.id)
        }
        source.yieldToVisibleChat = { [weak self] in
            await self?.yieldToForegroundChatLoad(on: hostID)
        }
        source.hasVisibleChatOnHost = { [weak self] in
            self?.hasVisibleChat(on: hostID) == true
        }
        source.yieldBeforeBackgroundPublish = { [weak self] in
            await self?.yieldToActiveAgentListScroll()
        }
        let rawAgent =
            hostStates[hostID]?.projection.agentsByPane[paneID].map { applyingAgyAnnotationTitle(to: $0).agent }
            ?? agent.agent
        let store = AgentChatStore(
            agentID: agent.id, agent: rawAgent, program: program, source: source,
            timing: chatTiming, now: chatNow)
        store.workspaceRoot = agent.checkoutPath
        let agentID = agent.id
        store.blocked.unsentAnswers = unsentText.text(of: agentID)
        store.blocked.onRecoverUnsentAnswer = { [weak self] text in
            guard let self else { return }
            if let session = self.composerSessions[agentID] {
                session.composer.recoverUnsentAnswer(text)
            } else {
                self.unsentText.text(of: agentID).appendToDraft(text)
            }
        }
        store.hostConnectionChanged(hostStatuses[hostID] == .connected)
        if let hold = restoredSwitchHolds[agent.id] { store.restoreSwitchHold(hold) }
        if !isActive { store.suspend() }
        chatStores[agent.id] = store
        touchChatStore(agent.id)
        pruneHiddenChatStores(limit: Self.maximumHiddenChatStores)
        return store
    }

    private func touchChatStore(_ id: ConsoleAgent.ID) {
        chatStoreAccessSequence &+= 1
        chatStoreRecency[id] = chatStoreAccessSequence
    }

    private func rememberSwitch(of id: ConsoleAgent.ID, program: ChatProgram, reported: String?, target: String) {
        guard let projection = hostStates[id.hostID]?.projection as? HostConsoleProjection,
            let terminalID = projection.agentsByPane[id.paneID]?.agent.terminalID
        else { return }
        checkedFollowRecords.insert(id)
        let recordedAt = followRecords.now()
        Task { [weak self] in
            guard let info = try? await projection.processInfo(paneID: id.paneID),
                let group = info.foregroundProcessGroupID, let self, self.hostStates[id.hostID]?.projection === projection
            else { return }
            self.followRecords.save(
                ChatFollowRecord(
                    kind: .conversationSwitch, hostID: id.hostID, paneID: id.paneID, terminalID: terminalID,
                    program: program, reported: reported, follows: target, processGroupID: group,
                    recordedAt: recordedAt),
                listed: true)
        }
    }

    package func rememberResume(of started: Agent, on hostID: Host.ID, program: ChatProgram, sessionID: String) {
        guard let projection = hostStates[hostID]?.projection as? HostConsoleProjection else { return }
        let id = ConsoleAgent.ID(hostID: hostID, paneID: started.paneID)
        checkedFollowRecords.insert(id)
        let recordedAt = followRecords.now()
        let terminalID = started.terminalID
        Task { [weak self] in
            for attempt in 0..<10 {
                if attempt > 0 { try? await Task.sleep(for: .seconds(1)) }
                guard !Task.isCancelled, self?.hostStates[hostID]?.projection === projection else { return }
                guard let info = try? await projection.processInfo(paneID: id.paneID),
                    let group = info.foregroundProcessGroupID,
                    info.foregroundProcesses?.contains(where: {
                        $0.argv?.contains(sessionID) == true || $0.cmdline?.contains(sessionID) == true
                    }) == true
                else { continue }
                guard let self else { return }
                self.followRecords.save(
                    ChatFollowRecord(
                        kind: .resume, hostID: hostID, paneID: id.paneID, terminalID: terminalID, program: program,
                        reported: nil, follows: sessionID, processGroupID: group, recordedAt: recordedAt),
                    listed: projection.agentsByPane[id.paneID] != nil)
                return
            }
        }
    }

    private func reconcileFollowRecords(_ current: [any ConsoleHostProjection]) {
        guard !followRecords.isEmpty else {
            if !restoredSwitchHolds.isEmpty { restoredSwitchHolds = [:] }
            return
        }
        for projection in current {
            let hostID = projection.host.id
            guard projection is HostConsoleProjection, hostStatuses[hostID] == .connected,
                !hostsAwaitingSnapshot.contains(hostID), followRecords.hasRecords(on: hostID)
            else { continue }
            followRecords.retain(on: hostID, agents: projection.agentsByPane.mapValues(\.agent))
            for record in followRecords.records(on: hostID) where !checkedFollowRecords.contains(record.agentID) {
                checkedFollowRecords.insert(record.agentID)
                Task { [weak self] in await self?.restoreFollow(record) }
            }
        }
        let held = restoredSwitchHolds.filter { followRecords.record(for: $0.key) != nil }
        if held.count != restoredSwitchHolds.count { restoredSwitchHolds = held }
    }

    private func restoreFollow(_ record: ChatFollowRecord) async {
        let id = record.agentID
        guard let projection = hostStates[id.hostID]?.projection as? HostConsoleProjection else {
            checkedFollowRecords.remove(id)
            return
        }
        let info: PaneProcessInfo
        do {
            info = try await projection.processInfo(paneID: id.paneID)
        } catch {
            if case .hostFeatureUnavailable? = error as? TransportError {
                followRecords.remove(id)
            } else {
                checkedFollowRecords.remove(id)
            }
            return
        }
        guard followRecords.record(for: id) == record, hostStates[id.hostID]?.projection === projection else { return }
        guard info.foregroundProcessGroupID == record.processGroupID else {
            followRecords.remove(id)
            return
        }
        if record.program == .codex, let hold = try? await projection.codexThreadHold(paneID: id.paneID),
            !hold.threads.isEmpty,
            !hold.threads.contains(where: { $0.caseInsensitiveCompare(record.follows) == .orderedSame })
        {
            if followRecords.record(for: id) == record { followRecords.remove(id) }
            return
        }
        guard followRecords.record(for: id) == record, hostStates[id.hostID]?.projection === projection else { return }
        switch record.kind {
        case .conversationSwitch:
            let hold = ChatSwitchHold(
                left: record.reported.map {
                    ConversationReference.Resolution.bound(ConversationReference(program: record.program, sessionID: $0))
                } ?? .noSession,
                target: ConversationReference(program: record.program, sessionID: record.follows))
            restoredSwitchHolds[id] = hold
            chatStores[id]?.restoreSwitchHold(hold)
        case .resume:
            guard resumeSeed(for: id) == nil else { return }
            seedResume(id, program: ResumableProgram(record.program), sessionID: record.follows)
            chatStores[id]?.resumedSessionMayHaveChanged()
        }
    }

    private func shedHiddenChatStore(_ id: ConsoleAgent.ID, store: AgentChatStore) {
        store.end()
        chatStores[id] = nil
        chatStoreRecency[id] = nil
        chatSessionEventRevisions[id] = nil
    }

    private func pruneHiddenChatStores(limit: Int) {
        let eligible = chatStores.compactMap { id, store -> (id: ConsoleAgent.ID, store: AgentChatStore, recency: UInt64)? in
            guard !store.isVisible,
                chatPrefetchActiveAgent[id.hostID] != id,
                !store.hasRunningBackgroundWork
            else { return nil }
            return (id, store, chatStoreRecency[id] ?? 0)
        }
        guard eligible.count > limit else { return }
        let ordered = eligible.sorted { $0.recency < $1.recency }
        for entry in ordered.prefix(eligible.count - limit) {
            shedHiddenChatStore(entry.id, store: entry.store)
        }
    }

    /// Chat's Stop for this Agent (ADR 0024). On a herdr-core Template's Terminal
    /// it presses the Template's stop key (ADR 0035).
    package func chatStopPlan(for agent: ConsoleAgent, program: ChatProgram) -> ChatStopPlan {
        let plan = ChatStopPlan.standard(for: program)
        guard program != .devin, let core = hostStates[agent.hostID]?.projection as? HerdrCoreConsoleProjection,
            let stopKey = core.terminalRecord(at: agent.agent.paneID)?.stop
        else { return plan }
        return plan.pressing(templateStopKey: stopKey)
    }

    /// Chat's Stop interrupt for this Agent, keeping to `corePin`.
    package func chatInterrupt(
        for agent: ConsoleAgent,
        program: ChatProgram,
        keepingTo corePin: TerminalCorePin,
        context: @escaping @MainActor () async throws -> ChatStopContext,
        agentKeys: ChatAgentKeysStore,
        followThrough: (@MainActor () -> ChatStopFollowThrough?)? = nil
    ) -> AgentComposerInterrupt {
        let hostID = agent.hostID
        let unverified: ChatStopVerification = { false }
        let verification: ChatStopVerification?
        if hostStates[hostID]?.projection is RexConsoleProjection {
            verification = chatStores[agent.id]?.rexStopVerification() ?? unverified
        } else if program.pinsComposerToSession {
            verification = chatStores[agent.id]?.droidStopVerification() ?? unverified
        } else if hostStates[hostID]?.projection.usesProcessBoundChat == true {
            verification = chatStores[agent.id]?.processBoundStopVerification()
        } else {
            verification = nil
        }
        if let stop = hostStates[hostID]?.projection.checkedChatStop(
            for: agent.agent.paneID,
            program: program,
            keepingTo: corePin,
            agentKeys: agentKeys,
            followThrough: followThrough,
            confirmTarget: verification,
            live: { [weak self] in self?.hostStates[hostID]?.projection })
        {
            return flushingRebuildAfter(stop)
        }
        return chatStopPlan(for: agent, program: program).composerInterrupt(
            context: context, agentKeys: agentKeys, followThrough: followThrough, confirmTarget: verification)
    }

    package func agent(
        holdingConversation sessionID: String, program: ChatProgram, on hostID: Host.ID,
        except agentID: ConsoleAgent.ID
    ) -> ConsoleAgent? {
        func names(_ other: String?) -> Bool {
            other?.caseInsensitiveCompare(sessionID) == .orderedSame
        }
        return agents.first { other in
            guard other.id != agentID, other.hostID == hostID, other.agent.kind == program.rawValue,
                !isSavedChat(other.id)
            else { return false }
            let left = switchedAway(of: other)
            for session in [other.agent.agentSession, standingResumeSeed(for: other)] {
                if case .bound(let reference) = ConversationReference.resolve(session), reference != left,
                    names(reference.draftSessionID)
                {
                    return true
                }
            }
            return names(chatStores[other.id]?.currentConversationID)
        }
    }

    /// A confirmation is an action a detail takes on an address, so it keeps to the
    /// detail's core (ADR 0031).
    private func chatPicks(paneID: String, program: ChatProgram, on hostID: Host.ID, scope: String?) -> ChatPickIO {
        ChatPickIO(
            list: { [weak self] pin in
                guard let self, let projection = self.hostStates[hostID]?.projection, projection.usesProcessBoundChat else {
                    throw TransportError.cancelled
                }
                guard !self.hasLeftCore(pin, on: hostID) else { throw self.leftCoreError(on: hostID) }
                return try await projection.chatCandidates(paneID: paneID, program: program)
            },
            confirm: { [weak self] candidate, list, pin in
                guard let self, let projection = self.hostStates[hostID]?.projection, projection.usesProcessBoundChat else {
                    throw TransportError.cancelled
                }
                guard !self.hasLeftCore(pin, on: hostID) else { throw self.leftCoreError(on: hostID) }
                try await projection.writeChatPick(candidate, of: list, paneID: paneID)
            },
            drop: { [weak self] in
                guard let projection = self?.hostStates[hostID]?.projection, projection.usesProcessBoundChat else { return }
                projection.dropChatPick(paneID: paneID, scope: scope, program: program)
            },
            cannotTell: { [weak self] in
                guard let projection = self?.hostStates[hostID]?.projection, projection.usesProcessBoundChat else {
                    return .cannotTellSession(program)
                }
                return projection.chatCannotTell(program)
            })
    }

    private func checkChatSession(
        paneID: String, program: ChatProgram, on hostID: Host.ID
    ) async throws -> ChatSessionEvidence {
        guard let projection = hostStates[hostID]?.projection, projection.usesProcessBoundChat else {
            throw TransportError.cancelled
        }
        return try await projection.checkChatSession(paneID: paneID, program: program)
    }

    package nonisolated static let backgroundPrefetchReadChunk = 1 << 20

    private func isBackgroundPrefetchRead(for agentID: ConsoleAgent.ID, on hostID: Host.ID) -> Bool {
        chatPrefetchActiveAgent[hostID] == agentID && chatStores[agentID]?.isVisible != true
    }

    /// Chat's transcript reads and store queries on the Host's live
    /// connection, resolved on every call like `sessionFileReader(for:)`.
    package func chatHostFiles(for hostID: Host.ID, agentID: ConsoleAgent.ID? = nil) -> ChatHostFiles {
        var files = ChatHostFiles(
            status: { [weak self] path in
                try Task.checkCancellation()
                guard let self else { throw TransportError.cancelled }
                return try await liveChatHostFiles(for: hostID).status(path)
            },
            list: { [weak self] request in
                try Task.checkCancellation()
                guard let self else { throw TransportError.cancelled }
                return try await liveChatHostFiles(for: hostID).list(request)
            },
            read: { [weak self] range in
                try Task.checkCancellation()
                guard let self else { throw TransportError.cancelled }
                var boundedRange = range
                if let agentID,
                    boundedRange.maxBytes > Self.backgroundPrefetchReadChunk,
                    await self.isBackgroundPrefetchRead(for: agentID, on: hostID)
                {
                    boundedRange = RemoteFileRange(
                        path: range.path,
                        offset: range.offset,
                        maxBytes: Self.backgroundPrefetchReadChunk,
                        skipFileSize: range.skipFileSize)
                }
                return try await liveChatHostFiles(for: hostID).read(boundedRange)
            },
            home: { [weak self] in
                guard let self else { throw TransportError.cancelled }
                let home = try await liveChatHostFiles(for: hostID).home()
                await self.recordHostHome(home, for: hostID)
                return home
            },
            queryDevin: { [weak self] query in
                guard let self, let read = try await liveChatHostFiles(for: hostID).queryDevin else { throw TransportError.cancelled }
                return try await read(query)
            },
            queryOpenCode: { [weak self] query in
                guard let self else { throw TransportError.cancelled }
                guard let queryOpenCode = try await liveChatHostFiles(for: hostID).queryOpenCode else {
                    throw TransportError.hostFeatureUnavailable(feature: String(localized: "Chat"))
                }
                var query = query
                if let agentID {
                    query.database = await declaredOpenCodeDatabase(of: agentID)
                }
                return try await queryOpenCode(query)
            },
            accountDirectories: { [weak self] kind in
                guard let self else { throw TransportError.cancelled }
                return try await self.cachedAccountDirectories(for: kind, on: hostID)
            },
            retrySFTP: { [weak self] in
                guard let host = self?.hostStates[hostID]?.projection.host else { return }
                HostSFTPRefusals.shared.refusal(for: HostMachine.Connection(host)).forget()
            })
        files.scanConversations = { [weak self] request in
            try Task.checkCancellation()
            guard let self, let scan = try await liveChatHostFiles(for: hostID).scanConversations else {
                throw TransportError.hostFeatureUnavailable(feature: String(localized: "Resume Conversation"))
            }
            return try await scan(request)
        }
        files.skimTranscript = { [weak self] request in
            try Task.checkCancellation()
            guard let self else { throw TransportError.cancelled }
            guard let skim = try await liveChatHostFiles(for: hostID).skimTranscript else {
                throw TransportError.hostFeatureUnavailable(feature: String(localized: "Chat"))
            }
            return try await skim(request)
        }
        files.scanSwarm = { [weak self] request in
            try Task.checkCancellation()
            guard let self else { throw TransportError.cancelled }
            guard let scan = try await liveChatHostFiles(for: hostID).scanSwarm else {
                throw TransportError.hostFeatureUnavailable(feature: String(localized: "Chat"))
            }
            return try await scan(request)
        }
        files.readHeadAndTail = { [weak self] path, headBytes, tailBytes, expectedSize in
            try Task.checkCancellation()
            guard let self else { throw TransportError.cancelled }
            guard let readHeadAndTail = try await liveChatHostFiles(for: hostID).readHeadAndTail else {
                return .unsupported
            }
            return try await readHeadAndTail(path, headBytes, tailBytes, expectedSize)
        }
        let roots = claudeTaskRoots[hostID] ?? ClaudeTaskRoots()
        claudeTaskRoots[hostID] = roots
        files.claudeTaskRoots = roots
        return files
    }

    private func declaredOpenCodeDatabase(of agentID: ConsoleAgent.ID) -> String? {
        hostStates[agentID.hostID]?.projection.agentsByPane[agentID.paneID]?.agent.openCodeDeclaration?.database
    }

    private func liveChatHostFiles(for hostID: Host.ID) throws -> ChatHostFiles {
        try projection(for: hostID).chatHostFiles()
    }

    private static let accountDirectoriesCacheTTL: Duration = .seconds(60)

    private func invalidateCachedAccountDirectories(on hostID: Host.ID) {
        if hostStates[hostID] != nil {
            hostStates[hostID]?.accountDirectoriesRevision &+= 1
        }
        accountDirectoriesCache = accountDirectoriesCache.filter { $0.key.hostID != hostID }
        accountDirectoriesInFlight = accountDirectoriesInFlight.filter { $0.key.hostID != hostID }
    }

    private func cachedAccountDirectories(
        for kind: SupportedAgentKind, on hostID: Host.ID
    ) async throws -> [String] {
        let generation = try projection(for: hostID).transportGeneration
        let revision = hostStates[hostID]?.accountDirectoriesRevision ?? 0
        let key = AccountDirectoriesCacheKey(
            hostID: hostID, generation: generation, revision: revision, kind: kind)
        accountDirectoriesCache = accountDirectoriesCache.filter {
            $0.key.hostID != hostID || ($0.key.generation == generation && $0.key.revision == revision)
        }
        if let hit = accountDirectoriesCache[key],
            ContinuousClock.now - hit.loadedAt < Self.accountDirectoriesCacheTTL
        {
            return hit.directories
        }
        if let inFlight = accountDirectoriesInFlight[key] {
            let directories = try await inFlight.value
            try Task.checkCancellation()
            return directories
        }
        let task = Task<[String], any Error> { [weak self] in
            guard let self else { throw TransportError.cancelled }
            return try await self.liveChatHostFiles(for: hostID).accountDirectories(kind)
        }
        accountDirectoriesInFlight[key] = task
        defer {
            if accountDirectoriesInFlight[key] != nil {
                accountDirectoriesInFlight[key] = nil
            }
        }
        let directories = try await task.value
        try Task.checkCancellation()
        if hostStates[hostID]?.projection.transportGeneration == generation,
            (hostStates[hostID]?.accountDirectoriesRevision ?? 0) == revision
        {
            accountDirectoriesCache[key] = (directories, ContinuousClock.now)
        }
        return directories
    }

    package func hasVisibleChat(on hostID: Host.ID) -> Bool {
        chatStores.contains { $0.key.hostID == hostID && $0.value.isVisible }
    }

    package func hasForegroundChatInitialLoad(on hostID: Host.ID) -> Bool {
        chatStores.contains {
            $0.key.hostID == hostID
                && ($0.value.isPerformingForegroundInitialLoad
                    || $0.value.isPerformingVisibleStep
                    || $0.value.hasPendingPreemptingVisibleRead)
        }
    }

    package nonisolated static let foregroundChatLoadYieldCap: Duration = .seconds(60)

    package func yieldToForegroundChatLoad(
        on hostID: Host.ID,
        maximumWait: Duration = foregroundChatLoadYieldCap
    ) async {
        guard !Task.isCancelled, isActive, hasForegroundChatInitialLoad(on: hostID) else { return }
        let waiterID = UUID()
        let timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: maximumWait)
            guard !Task.isCancelled else { return }
            self?.resumeForegroundChatLoadWaiter(waiterID, on: hostID)
        }
        defer { timeoutTask.cancel() }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                guard !Task.isCancelled, isActive, hasForegroundChatInitialLoad(on: hostID) else {
                    continuation.resume()
                    return
                }
                foregroundChatLoadWaiters[hostID, default: [:]][waiterID] = continuation
                armForegroundChatLoadObserver(on: hostID)
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.resumeForegroundChatLoadWaiter(waiterID, on: hostID)
            }
        }
    }

    package func notifyForegroundChatLoadStateChanged(on hostID: Host.ID) {
        guard foregroundChatLoadWaiters[hostID]?.isEmpty == false else { return }
        if !isActive || !hasForegroundChatInitialLoad(on: hostID) {
            resumeAllForegroundChatLoadWaiters(on: hostID)
        } else {
            armForegroundChatLoadObserver(on: hostID)
        }
    }

    private func armForegroundChatLoadObserver(on hostID: Host.ID) {
        guard foregroundChatLoadWaiters[hostID]?.isEmpty == false else { return }
        let stores = Set(chatStores.keys.filter { $0.hostID == hostID })
        var stillLoading = hasForegroundChatInitialLoad(on: hostID)
        if foregroundChatLoadObservers[hostID]?.stores != stores {
            let observerID = UUID()
            foregroundChatLoadObservers[hostID] = ForegroundChatLoadObserver(id: observerID, stores: stores)
            stillLoading = withObservationTracking {
                var loading = false
                for (id, store) in chatStores where id.hostID == hostID {
                    if store.isPerformingForegroundInitialLoad
                        || store.isPerformingVisibleStep
                        || store.hasPendingPreemptingVisibleRead
                    {
                        loading = true
                    }
                }
                return loading
            } onChange: { [weak self] in
                Task { @MainActor in
                    guard let self, self.foregroundChatLoadObservers[hostID]?.id == observerID else { return }
                    self.foregroundChatLoadObservers[hostID] = nil
                    self.notifyForegroundChatLoadStateChanged(on: hostID)
                }
            }
        }
        if !stillLoading || !isActive {
            resumeAllForegroundChatLoadWaiters(on: hostID)
            return
        }
        let onlyVisibleStep = !chatStores.contains {
            $0.key.hostID == hostID && $0.value.isPerformingForegroundInitialLoad
        }
        if onlyVisibleStep, foregroundChatLoadPolledHosts.insert(hostID).inserted {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(100))
                guard let self else { return }
                self.foregroundChatLoadPolledHosts.remove(hostID)
                self.notifyForegroundChatLoadStateChanged(on: hostID)
            }
        }
    }

    private func resumeForegroundChatLoadWaiter(_ waiterID: UUID, on hostID: Host.ID) {
        guard let continuation = foregroundChatLoadWaiters[hostID]?.removeValue(forKey: waiterID) else { return }
        if foregroundChatLoadWaiters[hostID]?.isEmpty == true {
            foregroundChatLoadWaiters[hostID] = nil
            foregroundChatLoadObservers[hostID] = nil
        }
        continuation.resume()
    }

    private func resumeAllForegroundChatLoadWaiters(on hostID: Host.ID) {
        foregroundChatLoadObservers[hostID] = nil
        guard let waiters = foregroundChatLoadWaiters.removeValue(forKey: hostID) else { return }
        for continuation in waiters.values {
            continuation.resume()
        }
    }

    private func resumeAllForegroundChatLoadWaiters() {
        foregroundChatLoadObservers.removeAll()
        let allWaiters = foregroundChatLoadWaiters
        foregroundChatLoadWaiters.removeAll()
        for waiters in allWaiters.values {
            for continuation in waiters.values {
                continuation.resume()
            }
        }
    }

    /// Cancels an in-flight background `prefetch()` of another Agent on the
    /// same Host when a Chat opens on screen or performs a visible read and
    /// needs the SFTP channel immediately, resuming background prefetches once
    /// foreground work settles.
    private func preemptBackgroundPrefetchForVisibleChat(_ visibleAgentID: ConsoleAgent.ID) {
        let hostID = visibleAgentID.hostID
        guard let chat = chatStores[visibleAgentID],
            chat.shouldPreemptBackgroundPrefetch
        else { return }
        var preemptedPrefetch = false
        if let runningTask = chatPrefetchTasks[hostID],
            let activePrefetch = chatPrefetchActiveAgent[hostID],
            activePrefetch != visibleAgentID
        {
            runningTask.cancel()
            chatPrefetchTasks[hostID] = nil
            chatPrefetchActiveAgent[hostID] = nil
            chatPrefetched[activePrefetch] = nil
            preemptedPrefetch = true
        }
        let preemptedAgyTitles =
            chat.isPerformingForegroundInitialLoad ? agyTitles.cancelInFlight(on: hostID) : false
        guard preemptedPrefetch || preemptedAgyTitles else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.yieldToForegroundChatLoad(on: hostID)
            guard self.isActive else { return }
            if preemptedPrefetch {
            self.reconcileChatPrefetches(self.hostStates[hostID].map { [$0.projection] } ?? [])
        }
            if preemptedAgyTitles { self.reconcileAgyAnnotationTitles() }
        }
    }

    private func liveChatAgentInfo(
        hostID: Host.ID, paneID: String, following claude: HerdrTUIClaudeSession? = nil
    ) async throws -> Agent {
        let origin = try projection(for: hostID)
        let generation = origin.transportGeneration
        let snapshot = origin.agentsByPane[paneID]
        var fresh = try await origin.agentInfo(paneID: paneID)
        if let claude, hostPlatforms[hostID] == .posix {
            fresh = await claude.follow(fresh)
        }
        guard hostStates[hostID]?.projection === origin, origin.transportGeneration == generation,
            !origin.isAwaitingSnapshot else { throw TransportError.cancelled }
        let agentID = ConsoleAgent.ID(hostID: hostID, paneID: paneID)
        let defersUncachedAgyLocate =
            chatStores[agentID]?.isPerformingForegroundInitialLoad == true
            && !agyTitles.hasCachedResolution(for: fresh, paneID: paneID, on: hostID, generation: generation)
        var snapshotRowForAgy = snapshot
        snapshotRowForAgy?.agent = fresh
        let skipsSteadyIdleAgyRecheck =
            snapshotRowForAgy.map { row in
                fresh.kind == ChatProgram.agy.rawValue
                    && fresh.agentSession != nil
                    && fresh.agentSession == snapshot?.agent.agentSession
                    && agyTitles.hasResolvedState(for: row)
                    && titleRenamesInFlight[agentID] == nil
            } ?? false
        let enriched: Agent
        if defersUncachedAgyLocate {
            enriched = fresh
        } else if skipsSteadyIdleAgyRecheck {
            enriched =
                agyTitles.knownTitle(for: fresh, id: agentID).map(fresh.applyingConversationTitle)
                ?? (snapshotRowForAgy.map(agyTitles.isKnownUntitled) == true
                    ? fresh.clearingUntrackedConversationTitle()
                    : fresh)
        } else {
            enriched = await readAgyTitleForRename(
                fresh: fresh, paneID: paneID, hostID: hostID, generation: generation)
        }
        guard hostStates[hostID]?.projection === origin, origin.transportGeneration == generation,
            !origin.isAwaitingSnapshot else { throw TransportError.cancelled }
        if hostPlatforms[hostID] == .posix, let snapshot,
            origin.agentsByPane[paneID]?.agent.agentSession == snapshot.agent.agentSession,
            origin.agentsByPane[paneID]?.agent.terminalID == snapshot.agent.terminalID,
            origin.agentsByPane[paneID]?.agent.workspaceID == snapshot.agent.workspaceID,
            origin.agentsByPane[paneID]?.agent.tabID == snapshot.agent.tabID {
            var freshRow = snapshot
            freshRow.agent = fresh
            let resolvedTitle =
                agyTitles.knownTitle(for: fresh, id: agentID)
                ?? (agyTitles.hasResolvedState(for: freshRow)
                    ? nil
                    : cachedChats.cachedConversationTitle(
                        for: fresh, on: origin.host, coreScope: origin.chatCacheScope))
            let cachedFresh = resolvedTitle.map(fresh.applyingConversationTitle) ?? fresh
            cachedChats.confirm(
                cachedFresh, for: snapshot, conversationTitle: resolvedTitle, on: origin.host)
            if defersUncachedAgyLocate {
                return cachedFresh
            }
        }
        return enriched
    }

    /// A latest-value view of the existing `pane.agent_status_changed`
    /// subscription for one Agent. Composer consumes it for delivery
    /// transitions without opening another event channel.
    package func agentStatusUpdates(for id: ConsoleAgent.ID) -> AsyncStream<AgentStatusUpdate> {
        let observerID = UUID()
        let (stream, continuation) = AsyncStream.makeStream(
            of: AgentStatusUpdate.self, bufferingPolicy: .bufferingNewest(1))
        agentStatusObservers[id, default: [:]][observerID] = continuation
        let initial = agentStatusUpdate(for: id, agent: agents.first(where: { $0.id == id }))
        lastPublishedAgentStatuses[id] = initial
        continuation.yield(initial)
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in
                self?.removeAgentStatusObserver(observerID, for: id)
            }
        }
        return stream
    }

    package func sessionSeed(for id: ConsoleAgent.ID) -> AgentSessionSeed? {
        endedResumes.seed(for: id)
    }

    package func resumeSeed(for id: ConsoleAgent.ID) -> AgentSessionInfo? {
        endedResumes.seed(for: id)?.session
    }

    private func switchedAway(of row: ConsoleAgent) -> ConversationReference? {
        let hold = chatStores[row.id].map(\.switchHold) ?? restoredSwitchHolds[row.id]
        guard case .bound(let left) = hold?.left else { return nil }
        return left
    }

    private func standingResumeSeed(for row: ConsoleAgent) -> AgentSessionInfo? {
        guard row.agent.agentSession == nil, chatStores[row.id]?.followedConversation == nil else { return nil }
        return resumeSeed(for: row.id)
    }

    package func leaveResume(_ id: ConsoleAgent.ID) {
        endedResumes.dropSeed(id)
        if followRecords.record(for: id)?.kind == .resume { followRecords.remove(id) }
    }

    private struct PreparedTUILaunch {
        let request: AgentLaunchRequest
        let program: ChatProgram
        let sessionID: String
        let transcriptRoot: String?
    }

    private func prepareTUILaunch(_ request: AgentLaunchRequest, on hostID: Host.ID) -> PreparedTUILaunch? {
        guard hostStates[hostID]?.projection is HostConsoleProjection,
            let kind = SupportedAgentKind(rawValue: request.kind),
            let launch = HerdrCoreLaunch.tuiSessionStart(kind: kind, arguments: request.arguments)
        else { return nil }
        var modified = request
        modified.arguments = launch.flags + request.arguments
        return PreparedTUILaunch(
            request: modified,
            program: launch.program,
            sessionID: launch.sessionID,
            transcriptRoot: Self.launchTranscriptRoot(for: launch.program, environment: request.environment))
    }

    private func recordTUILaunchSeed(_ prepared: PreparedTUILaunch?, for agent: Agent, on hostID: Host.ID) {
        guard let prepared else { return }
        let id = ConsoleAgent.ID(hostID: hostID, paneID: agent.paneID)
        let naming = prepared.program.sessionNaming
        endedResumes.seed(
            id,
            with: AgentSessionInfo(agent: naming.agent, kind: .id, source: naming.source, value: prepared.sessionID),
            isNewLaunch: true,
            transcriptRoot: prepared.transcriptRoot)
        chatStores[id]?.resumedSessionMayHaveChanged()
    }

    package nonisolated static func normalizedTranscriptRoot(_ raw: String?) -> String? {
        guard let raw else { return nil }
        var path = RemoteFilePath.windowsForSFTP(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return RemoteFilePath.isAcceptable(path) ? path : nil
    }

    package nonisolated static func launchTranscriptRoot(
        for program: ChatProgram, environment: [String: String]
    ) -> String? {
        switch program {
        case .claude:
            return normalizedTranscriptRoot(environment["CLAUDE_CONFIG_DIR"])
        case .pi:
            if let flat = normalizedTranscriptRoot(environment["PI_CODING_AGENT_SESSION_DIR"]) {
                return flat
            }
            return normalizedTranscriptRoot(environment["PI_CODING_AGENT_DIR"]).map {
                RemoteFilePath.join($0, "sessions")
            }
        default:
            return nil
        }
    }

    @discardableResult
    package func startAgent(
        _ request: AgentLaunchRequest,
        on hostID: Host.ID
    ) async throws -> Agent {
        let base = DevinSession.localLaunch(request, platform: hostPlatforms[hostID])
        let prepared = prepareTUILaunch(base, on: hostID)
        let agent = try await projection(for: hostID).startAgent(prepared?.request ?? base)
        recordTUILaunchSeed(prepared, for: agent, on: hostID)
        flushScheduledRebuild()
        return agent
    }

    package func refreshTerminalInventory(on hostID: Host.ID) async {
        await hostStates[hostID]?.projection.refreshTerminalInventory()
        flushScheduledRebuild()
        agyTitles.bumpRefreshEpoch(for: hostID)
        reconcileAgyAnnotationTitles()
    }

    package func createShellTerminal(
        _ request: ShellTerminalCreationRequest,
        on hostID: Host.ID
    ) async throws -> ShellTerminalIdentity {
        let identity = try await projection(for: hostID).createShellTerminal(request)
        flushScheduledRebuild()
        return identity
    }

    package func createShellWorkspace(
        _ workspace: NewWorkspaceSpec, tabLabel: String?, on hostID: Host.ID
    ) async throws -> ShellTerminalIdentity {
        let identity = try await projection(for: hostID).createShellWorkspace(
            workspace, tabLabel: tabLabel)
        flushScheduledRebuild()
        return identity
    }

    package func recallShellTerminal(
        forWorkspaceID workspaceID: String, on hostID: Host.ID
    ) -> ShellTerminalIdentity? {
        shellTerminals[ShellTerminalKey(hostID: hostID, workspaceID: workspaceID)]
    }

    package func rememberShellTerminal(
        _ identity: ShellTerminalIdentity,
        forWorkspaceID workspaceID: String,
        on hostID: Host.ID
    ) {
        shellTerminals[ShellTerminalKey(hostID: hostID, workspaceID: workspaceID)] =
            identity
    }

    package func forgetShellTerminal(
        forWorkspaceID workspaceID: String, on hostID: Host.ID
    ) {
        shellTerminals[ShellTerminalKey(hostID: hostID, workspaceID: workspaceID)] = nil
    }

    package func shellTerminalStillExists(
        _ identity: ShellTerminalIdentity, on hostID: Host.ID
    ) async throws -> Bool {
        try await projection(for: hostID).paneExists(identity.paneID)
    }

    @discardableResult
    package func startAgentInNewWorktree(
        _ request: AgentLaunchRequest,
        worktree: WorktreeSpec,
        on hostID: Host.ID
    ) async throws -> Agent {
        let base = DevinSession.localLaunch(request, platform: hostPlatforms[hostID])
        let prepared = prepareTUILaunch(base, on: hostID)
        let agent = try await projection(for: hostID).startAgentInNewWorktree(
            prepared?.request ?? base, worktree: worktree)
        recordTUILaunchSeed(prepared, for: agent, on: hostID)
        flushScheduledRebuild()
        return agent
    }

    @discardableResult
    package func startAgentInNewWorkspace(
        _ request: AgentLaunchRequest,
        workspace: NewWorkspaceSpec,
        on hostID: Host.ID
    ) async throws -> Agent {
        let base = DevinSession.localLaunch(request, platform: hostPlatforms[hostID])
        let prepared = prepareTUILaunch(base, on: hostID)
        let agent = try await projection(for: hostID).startAgentInNewWorkspace(
            prepared?.request ?? base, workspace: workspace)
        recordTUILaunchSeed(prepared, for: agent, on: hostID)
        flushScheduledRebuild()
        return agent
    }

    package func recordLaunchPreset(_ name: String, for id: ConsoleAgent.ID) {
        hostStates[id.hostID]?.projection.recordLaunchPreset(name, paneID: id.paneID)
    }

    /// Suspends until `id` is reported by its Host's sync machinery, its program
    /// has ended for good, or the timeout elapses. The new-agent flow (#12) opens the started Agent's
    /// terminal, and the row it navigates to exists only once the post-start
    /// resync lands — waiting keeps the detail column from flashing its
    /// missing-Agent placeholder over a launch that just succeeded. A row
    /// whose launch shell has not started the program yet is not reported.
    package func waitForAgent(_ id: ConsoleAgent.ID, timeout: Duration = .seconds(5)) async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !hasStarted(id), programExit(of: id) == nil {
            guard clock.now < deadline else { return }
            guard await waitForNextRebuild(until: deadline) else { return }
        }
    }

    private func hasStarted(_ id: ConsoleAgent.ID) -> Bool {
        agents.contains { $0.id == id } && hostStates[id.hostID]?.projection.isStartingProgram(ofPane: id.paneID) != true
    }

    package func waitForTerminal(
        _ identity: ShellTerminalIdentity, on hostID: Host.ID,
        timeout: Duration = .seconds(5)
    ) async -> ConsoleTerminal? {
        await waitForTerminal(timeout: timeout) {
            $0.hostID == hostID && $0.terminalID == identity.terminalID
        }
    }

    package func waitForTerminal(
        paneID: String, on hostID: Host.ID, timeout: Duration = .seconds(5)
    ) async -> ConsoleTerminal? {
        await waitForTerminal(timeout: timeout) { $0.hostID == hostID && $0.paneID == paneID }
    }

    private func waitForTerminal(
        timeout: Duration, where matches: (ConsoleTerminal) -> Bool
    ) async -> ConsoleTerminal? {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while true {
            if let terminal = terminals.first(where: matches) {
                return terminal
            }
            guard clock.now < deadline else { return nil }
            guard await waitForNextRebuild(until: deadline) else { return nil }
        }
    }

    private func waitForNextRebuild(until deadline: ContinuousClock.Instant) async -> Bool {
        guard !Task.isCancelled else { return false }
        let id = UUID()
        let waiters = rebuildWaiters
        let timeoutTask = Task {
            do {
                try await Task.sleep(until: deadline, clock: .continuous)
            } catch {
                return
            }
            waiters.take(id)?.resume()
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                if !waiters.register(continuation, id: id) {
                    continuation.resume()
                }
            }
        } onCancel: {
            waiters.take(id)?.resume()
        }
        timeoutTask.cancel()
        return !Task.isCancelled
    }

    private func notifyRebuildWaiters() {
        for continuation in rebuildWaiters.takeAll() {
            continuation.resume()
        }
    }

    /// `corePin` is a detail's: a row acts on the inventory it came from.
    package func closePane(
        _ paneID: String, on hostID: Host.ID, keepingTo corePin: TerminalCorePin? = nil
    ) async throws {
        guard !hasLeftCore(corePin, on: hostID) else { throw leftCoreError(on: hostID) }
        let closing = terminalIDs(of: agents.filter { $0.hostID == hostID && $0.agent.paneID == paneID })
        try await projection(for: hostID).closePane(paneID)
        forgetFiles(openedBy: closing, on: hostID)
        flushScheduledRebuild()
    }

    /// Moves an Agent's or a Terminal's Pane to another Workspace of its Host
    /// and answers the id it has there, carrying its pin along. The
    /// projection's resync brings the row to its new Workspace.
    package func movePane(
        _ paneID: String, on hostID: Host.ID, to destination: PaneMoveDestination,
        keepingTo instance: String? = nil, from workspace: String? = nil
    ) async throws -> String {
        if let instance, hostCores[hostID] != instance { throw leftCoreError(on: hostID) }
        if instance != nil, let workspace, terminals.first(where: { $0.hostID == hostID && $0.paneID == paneID })?.workspaceID != workspace {
            throw TransportError.malformedResponse(String(localized: "The Pane has left this Workspace."))
        }
        let movedPaneID = try await projection(for: hostID).movePane(paneID, to: destination)
        pins.movePin(hostID: hostID, from: paneID, to: movedPaneID)
        rebuild()
        return movedPaneID
    }

    /// Whether the Console row's close takes the Agent's whole tab: only
    /// when its pane is the tab's last one. Beside other panes (shells
    /// count), only the Agent's own pane closes.
    package func closesTab(of agent: ConsoleAgent) -> Bool {
        agent.tabPaneCount <= 1
    }

    /// Whether the Console row's close also closes the Workspace: it takes
    /// the whole tab and that tab is the workspace's last one (shell tabs
    /// count), which herdr turns into a workspace close.
    package func closesWorkspaceWithTab(of agent: ConsoleAgent) -> Bool {
        closesWorkspaceWithTab(of: agent, considering: liveDeferredCloseAgents)
    }

    private func closesWorkspaceWithTab(
        of agent: ConsoleAgent,
        considering deferredAgents: [ConsoleAgent]
    ) -> Bool {
        guard closesTabAccountingForDeferredCloses(of: agent, considering: deferredAgents) else { return false }
        var pendingPanesByOtherTab: [String: (paneCount: Int, paneIDs: Set<String>)] = [:]
        for pending in deferredAgents {
            guard pending.hostID == agent.hostID,
                pending.agent.workspaceID == agent.agent.workspaceID,
                pending.agent.tabID != agent.agent.tabID
            else { continue }
            var entry = pendingPanesByOtherTab[pending.agent.tabID] ?? (pending.tabPaneCount, [])
            entry.paneCount = min(entry.paneCount, pending.tabPaneCount)
            entry.paneIDs.insert(pending.agent.paneID)
            pendingPanesByOtherTab[pending.agent.tabID] = entry
        }
        let closingTabCount = pendingPanesByOtherTab.values
            .filter { $0.paneCount - $0.paneIDs.count <= 0 }
            .count
        return agent.workspaceTabCount - closingTabCount <= 1
    }

    private var liveDeferredCloseAgents: [ConsoleAgent] {
        liveDeferredCloseAgents(from: deferredCloseAgents)
    }

    private func liveDeferredCloseAgents(from agents: [ConsoleAgent]) -> [ConsoleAgent] {
        agents.compactMap { pending in
            if let live = rawLiveAgent(for: pending.id) {
                return live
            }
            return isDeferredCloseHostRecovering(pending.hostID) ? pending : nil
        }
    }

    private func closesTabAccountingForDeferredCloses(
        of agent: ConsoleAgent,
        considering deferredAgents: [ConsoleAgent]
    ) -> Bool {
        var otherPendingPaneIDs: Set<String> = []
        for pending in deferredAgents {
            guard pending.hostID == agent.hostID,
                pending.agent.tabID == agent.agent.tabID,
                pending.agent.paneID != agent.agent.paneID
            else { continue }
            otherPendingPaneIDs.insert(pending.agent.paneID)
        }
        return agent.tabPaneCount - otherPendingPaneIDs.count <= 1
    }

    private var nonStashDeferredCloseAgents: [ConsoleAgent] {
        var result = Array(committingDeferredCloseAgents.values)
        result.append(contentsOf: deferredCloseAwaitingRecovery.values.map(\.pending.agent))
        if let pending = pendingAgentClose {
            result.append(pending.agent)
        }
        return result
    }

    private var deferredCloseAgents: [ConsoleAgent] {
        var result = nonStashDeferredCloseAgents
        if let stash = pendingStash {
            result.append(contentsOf: stash.closes.map(\.agent))
        }
        return result
    }

    private var deferredCloseHiddenIDs: Set<ConsoleAgent.ID> {
        var ids = Set(committingDeferredCloseAgents.keys)
        ids.formUnion(deferredCloseAwaitingRecovery.keys)
        if let pending = pendingAgentClose {
            ids.insert(pending.agent.id)
        }
        if let stash = pendingStash {
            ids.formUnion(stash.closes.map(\.agent.id))
        }
        return ids
    }

    package func scheduleDeferredClose(_ agent: ConsoleAgent, title: String) {
        let live = rawLiveAgent(for: agent.id) ?? agent
        if pendingAgentClose?.agent.id == live.id
            || committingDeferredCloseAgents[live.id] != nil
            || deferredCloseAwaitingRecovery[live.id] != nil
            || closingAgentIDs.contains(live.id)
        {
            return
        }
        guard closeRequest(for: live) == .closeAgent(losing: []) else { return }
        commitPendingStashNow()
        if pendingAgentClose != nil {
            commitPendingAgentCloseNow()
        }
        let hostConnection = (hostStates[live.hostID]?.projection.host).map(HostMachine.Connection.init)
        let conversationIDs = synchronousConversationIDs(for: live)
        let previouslyDone: Set<ResumableConversation.ID> =
            if let hostConnection {
                Set(conversationIDs.filter { doneConversations.isDone($0, on: hostConnection) })
            } else {
                []
            }
        let pending = PendingAgentClose(
            agent: live,
            title: title,
            hostConnection: hostConnection,
            conversationIDs: conversationIDs,
            isMarkedDone: !conversationIDs.isEmpty && previouslyDone.count == conversationIDs.count)
        deferredClosePreviouslyDoneIDs = previouslyDone
        deferredCloseDidToggleDone = false
        pendingAgentClose = pending
        armDeferredCloseTimer(for: pending.id, delay: deferredCloseDelay)
        enrichDeferredCloseConversations(for: pending)
        rebuild()
    }

    package func toggleDeferredCloseMarkedDone() {
        guard var pending = pendingAgentClose,
            pending.canMarkDone,
            let hostConnection = pending.hostConnection
        else { return }
        pending.isMarkedDone.toggle()
        deferredCloseDidToggleDone = true
        if pending.isMarkedDone {
            doneConversations.markDone(pending.conversationIDs, on: hostConnection)
        } else {
            doneConversations.unmarkDone(pending.conversationIDs, on: hostConnection)
        }
        pendingAgentClose = pending
        armDeferredCloseTimer(for: pending.id, delay: max(deferredCloseDelay / 2, .milliseconds(1)))
    }

    package func undoDeferredClose() {
        guard let pending = pendingAgentClose else { return }
        let previouslyDone = deferredClosePreviouslyDoneIDs
        clearPendingCloseState()
        revertMarkedDoneIfNeeded(pending, previouslyDone: previouslyDone)
        rebuild()
    }

    package func cancelDeferredClose(ifMatching id: ConsoleAgent.ID) {
        if pendingAgentClose?.agent.id == id {
            undoDeferredClose()
            return
        }
        if let waiting = deferredCloseAwaitingRecovery.removeValue(forKey: id) {
            revertMarkedDoneIfNeeded(waiting.pending, previouslyDone: waiting.previouslyDone)
            removeFromStashIfNeeded(waiting.pending)
            rebuild()
            return
        }
        guard let pending = pendingStash,
            pending.closes.contains(where: { $0.agent.id == id })
        else { return }
        let kept = zip(pending.closes, pending.stash.agents).filter { $0.0.agent.id != id }
        guard !kept.isEmpty else {
            undoStash()
            return
        }
        let stash = Stash(
            id: pending.stash.id,
            hostConnection: pending.stash.hostConnection,
            serverID: pending.stash.serverID,
            title: pending.stash.title,
            directory: pending.stash.directory,
            createdAt: pending.stash.createdAt,
            agents: kept.map(\.1))
        pendingStash = PendingStash(
            id: pending.id,
            stash: stash,
            closes: kept.map(\.0),
            stayingCount: pending.stayingCount + (pending.closes.count - kept.count))
        rebuild()
    }

    package func commitPendingAgentCloseNow() {
        guard let pending = pendingAgentClose else { return }
        let previouslyDone = deferredClosePreviouslyDoneIDs
        clearPendingCloseState()
        commitDeferredClose(pending, previouslyDone: previouslyDone)
    }

    package func flushPendingAgentCloseForBackground() {
        guard pendingAgentClose != nil || pendingStash != nil || !committingDeferredCloseInFlight.isEmpty else { return }
        if deferredCloseBackgroundToken == nil {
            deferredCloseBackgroundToken = backgroundGranter.begin { [weak self] in
                self?.releaseDeferredCloseBackgroundToken()
            }
        }
        commitPendingStashNow()
        commitPendingAgentCloseNow()
        if committingDeferredCloseInFlight.isEmpty {
            releaseDeferredCloseBackgroundToken()
        }
    }

    private func armDeferredCloseTimer(for pendingID: UUID, delay: Duration) {
        deferredCloseTask?.cancel()
        deferredCloseTask = Task { [weak self, deferredCloseSleep] in
            do {
                try await deferredCloseSleep(delay)
            } catch {
                return
            }
            guard !Task.isCancelled, let self, self.pendingAgentClose?.id == pendingID else { return }
            self.commitPendingAgentCloseNow()
        }
    }

    private func enrichDeferredCloseConversations(for pending: PendingAgentClose) {
        deferredCloseSessionEnrichTask?.cancel()
        guard let projection = hostStates[pending.agent.hostID]?.projection,
            let chatProgram = ChatProgram(rawValue: pending.agent.agent.kind)
        else { return }
        let host = projection.host
        let coreScope = projection.usesProcessBoundChat ? projection.chatCacheScope : nil
        let usesProcessBoundChat = projection.usesProcessBoundChat
        let agent = pending.agent
        let pendingID = pending.id
        deferredCloseSessionEnrichTask = Task { [weak self] in
            guard let self else { return }
            let followed = self.chatStores[agent.id]?.followedConversation
            guard !usesProcessBoundChat || (coreScope != nil && followed == nil) else { return }
            let cached = await self.cachedChats.cachedSession(for: agent.agent, on: host, coreScope: coreScope)
            guard !Task.isCancelled,
                var current = self.pendingAgentClose,
                current.id == pendingID,
                case .bound(let bound) = ConversationReference.resolve(cached),
                bound.program == chatProgram,
                bound != self.switchedAway(of: agent)
            else { return }
            let program = ResumableProgram(chatProgram)
            let resolvedID = ResumableConversation(
                program: program,
                sessionID: ConversationReference.canonicalUUID(bound.draftSessionID) ?? bound.draftSessionID
            ).id
            guard !current.conversationIDs.contains(resolvedID) else { return }
            current.conversationIDs.append(resolvedID)
            if let connection = current.hostConnection {
                if self.doneConversations.isDone(resolvedID, on: connection) {
                    self.deferredClosePreviouslyDoneIDs.insert(resolvedID)
                }
                if self.deferredCloseDidToggleDone {
                    if current.isMarkedDone {
                        self.doneConversations.markDone(resolvedID, on: connection)
                    } else {
                        self.doneConversations.unmarkDone(resolvedID, on: connection)
                    }
                } else {
                    current.isMarkedDone =
                        self.deferredClosePreviouslyDoneIDs.count == current.conversationIDs.count
                }
            }
            self.pendingAgentClose = current
        }
    }

    private func clearPendingCloseState() {
        deferredCloseTask?.cancel()
        deferredCloseTask = nil
        deferredCloseSessionEnrichTask?.cancel()
        deferredCloseSessionEnrichTask = nil
        pendingAgentClose = nil
        deferredClosePreviouslyDoneIDs = []
        deferredCloseDidToggleDone = false
    }

    private func revertMarkedDoneIfNeeded(
        _ pending: PendingAgentClose,
        previouslyDone: Set<ResumableConversation.ID>
    ) {
        guard let hostConnection = pending.hostConnection else { return }
        if pending.isMarkedDone {
            let toUnmark = pending.conversationIDs.filter { !previouslyDone.contains($0) }
            doneConversations.unmarkDone(toUnmark, on: hostConnection)
        } else {
            let toRestore = pending.conversationIDs.filter {
                previouslyDone.contains($0) && !doneConversations.isDone($0, on: hostConnection)
            }
            doneConversations.markDone(toRestore, on: hostConnection)
        }
    }

    private func removeFromStashIfNeeded(_ pending: PendingAgentClose) {
        guard let stashID = pending.stashID, !pending.conversationIDs.isEmpty else { return }
        stashes.removeAgents(Set(pending.conversationIDs), from: stashID)
    }

    private nonisolated static func isDefinitiveCloseRefusal(_ error: any Error) -> Bool {
        switch error {
        case is HerdrCoreCloseRefusal:
            return true
        case let apiError as HerdrAPIError:
            return !apiError.code.hasSuffix("not_found")
        case TransportError.apiRejected(let code, _):
            return !code.hasSuffix("not_found")
        default:
            return false
        }
    }

    @discardableResult
    private func commitDeferredClose(
        _ pending: PendingAgentClose,
        previouslyDone: Set<ResumableConversation.ID>,
        shouldRebuild: Bool = true
    ) -> Bool {
        guard let live = rawLiveAgent(for: pending.agent.id) else {
            if isDeferredCloseHostRecovering(pending.agent.hostID) {
                deferredCloseAwaitingRecovery[pending.agent.id] = (pending, previouslyDone)
                if shouldRebuild { rebuild() }
                return true
            } else if !isHostSettledConnected(pending.agent.hostID) {
                revertMarkedDoneIfNeeded(pending, previouslyDone: previouslyDone)
            }
            if shouldRebuild { rebuild() }
            return false
        }
        guard live.agent.terminalID == pending.agent.agent.terminalID,
            live.agent.kind == pending.agent.agent.kind
        else {
            if shouldRebuild { rebuild() }
            return false
        }
        let blockedByStatus =
            live.agent.status == .working
            || live.agent.status == .blocked
            || (pending.stashID != nil && live.agent.status == .unknown)
        if blockedByStatus
            || closesWorkspaceWithTab(of: live) || closingAgentIDs.contains(live.id)
        {
            revertMarkedDoneIfNeeded(pending, previouslyDone: previouslyDone)
            if isHostSettledConnected(pending.agent.hostID) {
                removeFromStashIfNeeded(pending)
            }
            if shouldRebuild { rebuild() }
            return false
        }
        let agentID = live.id
        let generationBeforeClose = hostStates[agentID.hostID]?.projection.transportGeneration
        stashCloseAwaitingConfirmation.removeValue(forKey: agentID)
        committingDeferredCloseAgents[agentID] = live
        committingDeferredCloseInFlight.insert(agentID)
        if shouldRebuild { rebuild() }
        Task { [weak self] in
            guard let self else { return }
            defer {
                self.committingDeferredCloseInFlight.remove(agentID)
                if self.committingDeferredCloseInFlight.isEmpty {
                    self.releaseDeferredCloseBackgroundToken()
                }
            }
            do {
                try await self.closeAgent(live)
                self.committingDeferredCloseInFlight.remove(agentID)
                if self.rawLiveAgent(for: agentID) == nil, self.isHostSettledConnected(agentID.hostID) {
                    self.committingDeferredCloseAgents.removeValue(forKey: agentID)
                    self.rebuild()
                }
            } catch {
                self.committingDeferredCloseInFlight.remove(agentID)
                self.committingDeferredCloseAgents.removeValue(forKey: agentID)
                self.revertMarkedDoneIfNeeded(pending, previouslyDone: previouslyDone)
                if pending.stashID != nil {
                    if Self.isDefinitiveCloseRefusal(error),
                        self.isHostSettledConnected(agentID.hostID),
                        self.rawLiveAgent(for: agentID)?.agent.terminalID == live.agent.terminalID
                    {
                        self.removeFromStashIfNeeded(pending)
                    } else {
                        self.stashCloseAwaitingConfirmation[agentID] = StashCloseConfirmation(
                            pending: pending,
                            generation: generationBeforeClose,
                            awaitedFreshReport: !self.isHostSettledConnected(agentID.hostID))
                    }
                }
                self.rebuild()
                self.enqueueOutcomeNotice(
                    ConsoleOutcomeNotice(
                        title: String(localized: "Couldn't Close Agent"),
                        message: Self.tabCloseFailureMessage(for: error)))
            }
        }
        return true
    }

    private func enqueueOutcomeNotice(_ notice: ConsoleOutcomeNotice) {
        guard !outcomeNotices.contains(where: {
            $0.title == notice.title && $0.message == notice.message
        }) else { return }
        outcomeNotices.append(notice)
    }

    private func matchesDeferredCloseIdentity(
        _ pending: PendingAgentClose,
        live: ConsoleAgent
    ) -> Bool {
        guard live.agent.terminalID == pending.agent.agent.terminalID,
            live.agent.kind == pending.agent.agent.kind
        else { return false }
        guard !pending.conversationIDs.isEmpty else { return true }
        let liveIDs = liveDeferredCloseConversationIDs(for: live)
        guard !liveIDs.isEmpty else { return true }
        return !Set(liveIDs).isDisjoint(with: pending.conversationIDs)
    }

    private func liveDeferredCloseConversationIDs(for row: ConsoleAgent) -> [ResumableConversation.ID] {
        if let chatProgram = ChatProgram(rawValue: row.agent.kind),
            chatProgram != .agy,
            case .bound(let reported) = ConversationReference.resolve(row.agent.agentSession),
            reported.program == chatProgram,
            reported != switchedAway(of: row)
        {
            let program = ResumableProgram(chatProgram)
            let sessionID = ConversationReference.canonicalUUID(reported.draftSessionID) ?? reported.draftSessionID
            return [ResumableConversation(program: program, sessionID: sessionID).id]
        }
        return synchronousConversationIDs(for: row)
    }

    private func releaseDeferredCloseBackgroundToken() {
        guard let token = deferredCloseBackgroundToken else { return }
        deferredCloseBackgroundToken = nil
        backgroundGranter.end(token)
    }

    private func rawLiveAgent(for id: ConsoleAgent.ID) -> ConsoleAgent? {
        guard let row = hostStates[id.hostID]?.projection.agentsByPane[id.paneID] else { return nil }
        return applyingBackgroundWork(to: applyingClientTitles(to: row))
    }

    private func isDeferredCloseHostRecovering(_ hostID: Host.ID) -> Bool {
        guard let projection = hostStates[hostID]?.projection else { return false }
        if isRecoveringHost(projection) { return true }
        return (hostStatuses[hostID] ?? projection.status) == .suspended
    }

    private func isHostSettledConnected(_ hostID: Host.ID) -> Bool {
        guard let projection = hostStates[hostID]?.projection else { return false }
        return (hostStatuses[hostID] ?? projection.status) == .connected && !projection.isAwaitingSnapshot
    }

    private func reconcileDeferredCloses(against rawAgents: [ConsoleAgent]) {
        let rawByID = Dictionary(uniqueKeysWithValues: rawAgents.map { ($0.id, $0) })
        for id in Array(committingDeferredCloseAgents.keys) {
            if rawByID[id] == nil
                && !committingDeferredCloseInFlight.contains(id)
                && !isDeferredCloseHostRecovering(id.hostID)
            {
                committingDeferredCloseAgents.removeValue(forKey: id)
            }
        }
        for (id, waiting) in Array(deferredCloseAwaitingRecovery) {
            if let live = rawByID[id] {
                if isHostSettledConnected(id.hostID) {
                    deferredCloseAwaitingRecovery.removeValue(forKey: id)
                    if matchesDeferredCloseIdentity(waiting.pending, live: live) {
                        commitDeferredClose(
                            waiting.pending,
                            previouslyDone: waiting.previouslyDone,
                            shouldRebuild: false)
                    }
                }
            } else if isDeferredCloseHostRecovering(id.hostID) {
                continue
            } else {
                deferredCloseAwaitingRecovery.removeValue(forKey: id)
                if !isHostSettledConnected(id.hostID) {
                    revertMarkedDoneIfNeeded(waiting.pending, previouslyDone: waiting.previouslyDone)
                    if waiting.pending.stashID != nil {
                        stashCloseAwaitingConfirmation[id] = StashCloseConfirmation(
                            pending: waiting.pending,
                            generation: hostStates[id.hostID]?.projection.transportGeneration,
                            awaitedFreshReport: true)
                    }
                }
            }
        }
        for (id, var awaiting) in Array(stashCloseAwaitingConfirmation) {
            guard let projection = hostStates[id.hostID]?.projection else {
                stashCloseAwaitingConfirmation.removeValue(forKey: id)
                continue
            }
            let settled = isHostSettledConnected(id.hostID)
            if !settled || projection.transportGeneration != awaiting.generation {
                awaiting.awaitedFreshReport = true
                stashCloseAwaitingConfirmation[id] = awaiting
            }
            guard settled else { continue }
            guard let live = rawByID[id], matchesDeferredCloseIdentity(awaiting.pending, live: live) else {
                stashCloseAwaitingConfirmation.removeValue(forKey: id)
                continue
            }
            if awaiting.awaitedFreshReport {
                stashCloseAwaitingConfirmation.removeValue(forKey: id)
                removeFromStashIfNeeded(awaiting.pending)
            }
        }
        reconcilePendingStash(against: rawByID)
        guard let pending = pendingAgentClose else { return }
        guard let live = rawByID[pending.agent.id] else {
            if isDeferredCloseHostRecovering(pending.agent.hostID) {
                return
            }
            let previouslyDone = deferredClosePreviouslyDoneIDs
            clearPendingCloseState()
            if !isHostSettledConnected(pending.agent.hostID) {
                revertMarkedDoneIfNeeded(pending, previouslyDone: previouslyDone)
            }
            return
        }
        if live.agent.status == .working || live.agent.status == .blocked || closesWorkspaceWithTab(of: live) {
            let previouslyDone = deferredClosePreviouslyDoneIDs
            clearPendingCloseState()
            revertMarkedDoneIfNeeded(pending, previouslyDone: previouslyDone)
        }
    }

    private func reconcilePendingStash(against rawByID: [ConsoleAgent.ID: ConsoleAgent]) {
        guard let pending = pendingStash else { return }
        var activeDeferred = liveDeferredCloseAgents(from: nonStashDeferredCloseAgents)
        var keptCloses: [PendingAgentClose] = []
        var keptAgents: [StashedAgent] = []
        var addedStaying = 0
        for (close, saved) in zip(pending.closes, pending.stash.agents) {
            guard let live = rawByID[close.agent.id] else {
                if isDeferredCloseHostRecovering(close.agent.hostID) {
                    keptCloses.append(close)
                    keptAgents.append(saved)
                    activeDeferred.append(close.agent)
                }
                continue
            }
            if live.agent.status == .working
                || live.agent.status == .blocked
                || live.agent.status == .unknown
                || closingAgentIDs.contains(live.id)
                || closesWorkspaceWithTab(of: live, considering: activeDeferred)
            {
                addedStaying += 1
                continue
            }
            keptCloses.append(close)
            keptAgents.append(saved)
            activeDeferred.append(live)
        }
        if keptCloses.isEmpty {
            stashTask?.cancel()
            stashTask = nil
            pendingStash = nil
        } else if keptCloses.count != pending.closes.count || addedStaying != 0 {
            let stash = Stash(
                id: pending.stash.id,
                hostConnection: pending.stash.hostConnection,
                serverID: pending.stash.serverID,
                title: pending.stash.title,
                directory: pending.stash.directory,
                createdAt: pending.stash.createdAt,
                agents: keptAgents)
            pendingStash = PendingStash(
                id: pending.id,
                stash: stash,
                closes: keptCloses,
                stayingCount: pending.stayingCount + addedStaying)
        }
    }

    private func synchronousConversations(for row: ConsoleAgent) -> [ResumableConversation] {
        guard let chatProgram = ChatProgram(rawValue: row.agent.kind) else { return [] }
        let program = ResumableProgram(chatProgram)
        var sessions: [String] = []
        if program == .agy, let root = agyTitles.rootConversationID(for: row) {
            sessions.append(root)
        }
        if let followed = chatStores[row.id]?.followedConversation, followed.program == chatProgram {
            sessions.append(followed.draftSessionID)
        }
        let left = switchedAway(of: row)
        for session in [row.agent.agentSession, standingResumeSeed(for: row)] {
            if case .bound(let reported) = ConversationReference.resolve(session),
                reported.program == chatProgram,
                reported != left
            {
                sessions.append(reported.draftSessionID)
            }
        }
        let accountDirectory = stashAccountDirectory(for: row, program: chatProgram)
        var seen: Set<ResumableConversation.ID> = []
        var conversations: [ResumableConversation] = []
        for session in sessions {
            let conversation = ResumableConversation(
                program: program,
                sessionID: ConversationReference.canonicalUUID(session) ?? session,
                directory: row.directory,
                accountDirectory: accountDirectory)
            if seen.insert(conversation.id).inserted {
                conversations.append(conversation)
            }
        }
        return conversations
    }

    private func synchronousConversationIDs(for row: ConsoleAgent) -> [ResumableConversation.ID] {
        synchronousConversations(for: row).map(\.id)
    }

    /// Closes the Agent from its Console row's swipe action: its pane when
    /// the tab holds others, otherwise the whole tab. Every agent on the
    /// Host that closes with it loses its pin — a deliberate close must not
    /// leave a pin that would re-pin a herdr-reused id. The projection's
    /// resync refreshes the list.
    package func closeAgent(_ agent: ConsoleAgent) async throws {
        guard closingAgentIDs.insert(agent.id).inserted else { return }
        let isDirectClose = !committingDeferredCloseInFlight.contains(agent.id)
        let closesWholeTabWithPending =
            isDirectClose
            && closesWorkspaceWithTab(of: agent)
            && !closesTab(of: agent)
            && pendingAgentClose.map {
                $0.agent.hostID == agent.hostID && $0.agent.agent.tabID == agent.agent.tabID
            } == true
            && !committingDeferredCloseInFlight.contains {
                $0.hostID == agent.hostID
                    && committingDeferredCloseAgents[$0]?.agent.tabID == agent.agent.tabID
            }
        var carriedPending: (
            pending: PendingAgentClose, previouslyDone: Set<ResumableConversation.ID>, didToggleDone: Bool
        )?
        if closesWholeTabWithPending, let pending = pendingAgentClose {
            carriedPending = (pending, deferredClosePreviouslyDoneIDs, deferredCloseDidToggleDone)
            clearPendingCloseState()
            committingDeferredCloseAgents[pending.agent.id] = rawLiveAgent(for: pending.agent.id) ?? pending.agent
            committingDeferredCloseInFlight.insert(pending.agent.id)
            rebuild()
        } else if isDirectClose,
            let pending = pendingAgentClose,
            pending.agent.hostID == agent.hostID,
            pending.agent.agent.workspaceID == agent.agent.workspaceID,
            closesWorkspaceWithTab(of: agent)
        {
            commitPendingAgentCloseNow()
        }
        do {
            try await closePaneOrTab(of: agent, closingWholeTab: closesWholeTabWithPending)
            if let carried = carriedPending {
                let carriedID = carried.pending.agent.id
                committingDeferredCloseInFlight.remove(carriedID)
                if rawLiveAgent(for: carriedID) == nil, isHostSettledConnected(carriedID.hostID) {
                    committingDeferredCloseAgents.removeValue(forKey: carriedID)
                }
                finishCarriedDeferredClose()
            }
        } catch {
            if let carried = carriedPending {
                let carriedID = carried.pending.agent.id
                committingDeferredCloseInFlight.remove(carriedID)
                committingDeferredCloseAgents.removeValue(forKey: carriedID)
                if pendingAgentClose == nil {
                    deferredClosePreviouslyDoneIDs = carried.previouslyDone
                    deferredCloseDidToggleDone = carried.didToggleDone
                    pendingAgentClose = carried.pending
                    armDeferredCloseTimer(
                        for: carried.pending.id, delay: max(deferredCloseDelay / 2, .milliseconds(1)))
                } else {
                    revertMarkedDoneIfNeeded(carried.pending, previouslyDone: carried.previouslyDone)
                }
                finishCarriedDeferredClose()
            }
            closingAgentIDs.remove(agent.id)
            throw error
        }
    }

    private func finishCarriedDeferredClose() {
        if committingDeferredCloseInFlight.isEmpty {
            releaseDeferredCloseBackgroundToken()
        }
        rebuild()
    }

    private func closePaneOrTab(of agent: ConsoleAgent, closingWholeTab: Bool = false) async throws {
        let hostID = agent.hostID
        let closesWholeTab =
            closingWholeTab
            || closesTab(of: agent)
            || (rawLiveAgent(for: agent.id)?.tabPaneCount ?? Int.max) <= 1
        guard closesWholeTab else {
            let paneID = agent.agent.paneID
            try await projection(for: hostID).closePane(paneID)
            pins.removePin(hostID: hostID, paneID: paneID)
            forgetFiles(openedBy: [agent.agent.terminalID], on: hostID)
            rebuild()
            return
        }
        let tabID = agent.agent.tabID
        let liveInTab = hostStates[hostID]?.projection.agentsByPane.values.filter { $0.agent.tabID == tabID } ?? []
        let closing = agents.filter { $0.hostID == hostID && $0.agent.tabID == tabID } + liveInTab + [agent]
        let pinnedPaneIDs = Set(closing.map(\.agent.paneID))
            .filter { pins.isPinned(hostID: hostID, paneID: $0) }
        try await projection(for: hostID).closeTab(tabID)
        for paneID in pinnedPaneIDs {
            pins.removePin(hostID: hostID, paneID: paneID)
        }
        forgetFiles(openedBy: terminalIDs(of: closing), on: hostID)
        rebuild()
    }

    private func terminalIDs(of agents: [ConsoleAgent]) -> Set<String> {
        Set(agents.map(\.agent.terminalID))
    }

    /// Deletes the Host files these Agents (by terminal id) opened that no
    /// other Agent opened too. Only closing an Agent or removing its saved
    /// Chat forgets: one that ends on the Host leaves its copies to age out.
    private func forgetFiles(openedBy terminalIDs: Set<String>, on hostID: Host.ID) {
        guard !terminalIDs.isEmpty else { return }
        Task { [hostFileCache] in await hostFileCache.forget(openers: terminalIDs, on: hostID) }
    }

    /// What a Close Agent dialog opened now asks for.
    package func closeRequest(for agent: ConsoleAgent) -> AgentCloseRequest {
        if isSavedChat(agent.id) { return .removeSavedChat }
        let live = agents.first { $0.id == agent.id } ?? agent
        var loss: AgentCloseLoss = []
        if live.agent.status == .working || live.agent.status == .blocked {
            loss.insert(.turn)
        }
        if !listsConversationsInResume(of: live) {
            loss.insert(.conversation)
        }
        if closesWorkspaceWithTab(of: live) {
            loss.insert(.workspace)
        }
        return .closeAgent(losing: loss)
    }

    private func listsConversationsInResume(of agent: ConsoleAgent) -> Bool {
        guard let program = ChatProgram(rawValue: agent.agent.kind) else { return false }
        if let declaration = agent.agent.openCodeDeclaration, declaration.hasOwnName || declaration.database != nil {
            return false
        }
        return capabilities(for: agent.hostID).startsAgents && readsConversations(of: program, on: agent.hostID)
    }

    /// Removes a saved Chat entry from this device, which needs no Host and
    /// never asks one to close anything. False, with nothing changed, once
    /// the entry is no longer saved: a Host that connected behind the
    /// confirmation lists the live Agent, which only `closeAgent` closes.
    @discardableResult
    package func removeSavedChat(_ agent: ConsoleAgent) -> Bool {
        guard isSavedChat(agent.id), let host = hostStates[agent.hostID]?.projection.host else { return false }
        if let store = chatStores[agent.id] {
            shedHiddenChatStore(agent.id, store: store)
        }
        cachedChats.remove(paneID: agent.agent.paneID, on: host)
        pins.removePin(hostID: agent.hostID, paneID: agent.agent.paneID)
        forgetFiles(openedBy: [agent.agent.terminalID], on: agent.hostID)
        rebuild()
        return true
    }

    /// Whether a Terminals row's close takes the shell's whole tab: only when
    /// no other pane, Agent or shell, shares it.
    package func closesTab(of terminal: ConsoleTerminal) -> Bool {
        Self.closesTab(of: terminal, terminals: terminals, agents: agents)
    }

    /// Whether that close also ends the Workspace: herdr closes a Workspace
    /// with its last tab.
    package func closesWorkspaceWithTab(of terminal: ConsoleTerminal) -> Bool {
        Self.closesWorkspaceWithTab(of: terminal, terminals: terminals, agents: agents)
    }

    package nonisolated static func closesTab(
        of terminal: ConsoleTerminal, terminals: [ConsoleTerminal], agents: [ConsoleAgent]
    ) -> Bool {
        let panes = Set(
            terminals.filter { $0.hostID == terminal.hostID && $0.tabID == terminal.tabID }
                .map(\.paneID)
                + agents.filter { $0.hostID == terminal.hostID && $0.agent.tabID == terminal.tabID }
                .map(\.agent.paneID))
        return panes.subtracting([terminal.paneID]).isEmpty
    }

    package nonisolated static func closesWorkspaceWithTab(
        of terminal: ConsoleTerminal, terminals: [ConsoleTerminal], agents: [ConsoleAgent]
    ) -> Bool {
        guard closesTab(of: terminal, terminals: terminals, agents: agents) else { return false }
        let tabs = Set(
            terminals.filter {
                $0.hostID == terminal.hostID && $0.workspaceID == terminal.workspaceID
            }.map(\.tabID)
                + agents.filter {
                    $0.hostID == terminal.hostID && $0.agent.workspaceID == terminal.workspaceID
                }.map(\.agent.tabID))
        return tabs.subtracting([terminal.tabID]).isEmpty
    }

    /// Closes a shell from its Terminals row: its pane beside others, else
    /// its tab. A retained connection to it is dropped rather than left to
    /// expire against a pane that no longer exists.
    package func closeTerminal(_ terminal: ConsoleTerminal) async throws {
        let projection = try projection(for: terminal.hostID)
        if closesTab(of: terminal) {
            try await projection.closeTab(terminal.tabID)
        } else {
            try await projection.closePane(terminal.paneID)
        }
        pins.removePin(hostID: terminal.hostID, paneID: terminal.paneID)
        await terminalConnections.remove(
            hostID: terminal.hostID,
            identity: ShellTerminalIdentity(
                paneID: terminal.paneID, tabID: terminal.tabID, terminalID: terminal.terminalID))
        flushScheduledRebuild()
    }

    /// A close nobody answered may have happened, so it is left to the user to
    /// check, and nothing sends it again.
    package static let closeUnconfirmedMessage =
        String(localized: "The Host did not confirm the close. The Terminal may already have ended, so check it before trying again.")

    /// User-facing copy for a failed `tab.close`. `TransportError` is not a
    /// `LocalizedError`, so `localizedDescription` would read as an opaque
    /// Foundation code; mirror the rename path's mapping instead.
    package static func tabCloseFailureMessage(for error: any Error) -> String {
        switch error {
        case TransportError.sshUnreachable:
            String(localized: "The Host is not connected.")
        case TransportError.timedOut:
            String(localized: "The Host did not answer in time.")
        case TransportError.coreMutationOutcomeUnknown:
            closeUnconfirmedMessage
        case let refusal as HerdrCoreCloseRefusal:
            String(localized: "Herdr Core rejected the close: \(refusal.message)")
        case let apiError as HerdrAPIError:
            String(localized: "Herdr rejected the close: \(apiError.message)")
        case TransportError.apiRejected(_, let message):
            String(localized: "Herdr rejected the close: \(message)")
        default:
            TransportError.herdrCoreLinkMessage(for: error)
                ?? String(localized: "Closing failed: \(String(describing: error))")
        }
    }

    package func listWorktrees(
        forWorkspaceID workspaceID: String, on hostID: Host.ID
    ) async throws -> WorktreeListResponse {
        try await projection(for: hostID).listWorktrees(forWorkspaceID: workspaceID)
    }

    package func removeWorktree(
        _ request: WorktreeRemovalRequest, on hostID: Host.ID, keepingTo corePin: TerminalCorePin? = nil
    ) async throws -> WorktreeRemovalReceipt {
        guard !hasLeftCore(corePin, on: hostID) else { throw leftCoreError(on: hostID) }
        let receipt = try await projection(for: hostID).removeWorktree(request)
        flushScheduledRebuild()
        return receipt
    }

    /// Where a core Host's close or removal says how it ended once the screen that
    /// asked has gone. Nil on a Herdr TUI Host, whose screens stay as they were.
    package func outcomeReporter(on hostID: Host.ID, title: String) -> ((String) -> Void)? {
        guard catalog.contains(where: { $0.id == hostID && $0.serverKind == .herdrCore }) else {
            return nil
        }
        return { [weak self] message in
            self?.enqueueOutcomeNotice(ConsoleOutcomeNotice(title: title, message: message))
        }
    }

    package func dismissOutcomeNotice(_ notice: ConsoleOutcomeNotice) {
        outcomeNotices.removeAll { $0.id == notice.id }
    }

    /// The other Workspaces on this Worktree's checkout. Removing it ends only its
    /// own Workspace (ADR 0032), so the confirmation names these.
    package func workspaceLabels(sharingCheckoutOf identity: WorktreeIdentity) -> [String] {
        workspaces(for: identity.hostID)
            .filter { $0.id != identity.workspaceID && $0.checkoutPath == identity.checkoutPath }
            .map(\.label)
    }

    package func worktreeRemovalRisk(
        _ request: WorktreeRemovalRequest, on hostID: Host.ID
    ) async throws -> WorktreeRemovalRisk? {
        try await projection(for: hostID).worktreeRemovalRisk(request)
    }

    package func focusAgent(_ paneID: String, on hostID: Host.ID) async throws {
        try await projection(for: hostID).focusAgent(paneID)
    }

    /// Which Agent one Agent detail shows now, on either surface, nil once it
    /// shows none. On a core, tmux or Rex Host this is what Done per device
    /// reads: a shown Agent's turns are seen as they end, whichever window
    /// shows it.
    package func setAgentShown(_ agent: ConsoleAgent.ID?, viewer: UUID, scene: UUID?) {
        // A window that ended may still run a late update.
        let shown = scene.map(endedScenes.contains) == true ? nil : agent
        let previous = agentViewers[viewer]?.agent
        guard previous != shown else { return }
        agentViewers[viewer] = shown.map { AgentViewer(agent: $0, scene: scene) }
        for hostID in Set([previous?.hostID, shown?.hostID].compactMap(\.self)) {
            hostStates[hostID]?.projection.setShownAgents(shownAgents(on: hostID))
        }
        flushScheduledRebuild()
    }

    private func shownAgents(on hostID: Host.ID) -> Set<String> {
        Set(agentViewers.values.lazy.filter { $0.agent.hostID == hostID }.map(\.agent.paneID))
    }

    private var titleRenamesInFlight: [ConsoleAgent.ID: UUID] = [:]

    private func requireNoTitleRename(_ id: ConsoleAgent.ID) throws {
        guard titleRenamesInFlight[id] == nil else {
            throw AgentTitleRenameError(message: String(localized: "Wait for the title rename to finish before sending input."))
        }
    }

    package func offersTitleRename(for agent: ConsoleAgent) -> Bool {
        capabilities(for: agent.hostID).renamesConversationTitles
            && ChatProgram(rawValue: agent.agent.kind).map(AgentTitleNaming.supportsRename) == true
    }

    package func titleRenameStore(for agent: ConsoleAgent) -> AgentTitleRenameStore? {
        guard offersTitleRename(for: agent), let program = ChatProgram(rawValue: agent.agent.kind),
            let origin = try? projection(for: agent.hostID) else { return nil }
        let generation = origin.transportGeneration
        func connection() throws -> any ConsoleHostProjection {
            try requireReadyForInput(agent.hostID)
            let current = try projection(for: agent.hostID)
            guard current === origin, current.transportGeneration == generation else {
                throw AgentTitleRenameError(message: String(localized: "The Host connection changed. Reopen Rename."))
            }
            return current
        }
        var seeded = applyingClientTitles(to: agent).agent
        if !pendingTitleRenames.hasUndispatched(for: agent), agyTitles.isKnownUntitled(for: agent) {
            seeded = seeded.clearingUntrackedConversationTitle()
        }
        let lockID = UUID()
        let paneID = agent.agent.paneID
        let isProcessBound = origin.usesProcessBoundChat
        var io = AgentTitleRenameIO(
            agent: { [weak self] in
                guard let self else { throw TransportError.cancelled }
                let current = try connection()
                let fresh = try await current.titleRenameAgentInfo(paneID: paneID)
                return await self.readAgyTitleForRename(
                    fresh: fresh, paneID: paneID,
                    hostID: agent.hostID, generation: generation)
            },
            screen: { try await connection().readAgentScreen(paneID) },
            prompt: { text in
                try await connection().titleRenamePrompt(text, paneID: paneID)
            },
            keys: { try await connection().sendAgentKeys($0, to: paneID) },
            paste: { try await connection().pasteIntoAgent($0, paneID: paneID) },
            refresh: { [weak self] in
                self?.agyTitles.bumpRefreshEpoch(for: agent.hostID)
                self?.reconcileAgyAnnotationTitles()
                await origin.refreshSidebarMetadata()
            },
            initialTitle: (program == .agy || origin is TmuxConsoleProjection) ? { [weak self] in
                guard let self, let current = try? connection() else { return nil }
                guard let fresh = try? await current.titleRenameAgentInfo(paneID: paneID) else {
                    return nil
                }
                let updated = await self.readAgyTitleForRename(
                    fresh: fresh, paneID: paneID,
                    hostID: agent.hostID, generation: generation)
                return AgentTitleNaming.title(of: updated, program: program)
            } : nil,
            isBusyInConsole: { [weak self] in
                self?.isAgentBusyInConsole(agent.id) == true
            },
            queueWhenIdle: { [weak self] liveAgent, title in
                self?.enqueuePendingTitleRename(
                    for: agent.id, liveAgent: liveAgent, program: program, title: title)
            },
            clearQueued: { [weak self] in
                self?.clearPendingTitleRename(for: agent.id)
            },
            hasQueuedRename: { [weak self] in
                guard let self else { return false }
                let current = self.hostStates[agent.hostID]?.projection.agentsByPane[paneID] ?? agent
                return self.pendingTitleRenames.hasUndispatched(for: current)
            },
            shouldSuppressBusyNotice: { [weak self] in
                self?.pendingTitleRenames.suppressBusyNotice == true
            },
            setSuppressBusyNotice: { [weak self] suppress in
                self?.pendingTitleRenames.suppressBusyNotice = suppress
            },
            acquire: { [weak self] in
                guard let self else { return false }
                if self.pendingTitleRenameTasks[agent.id] != nil,
                    !self.pendingTitleRenames.isDispatched(agent.id)
                {
                    self.pendingTitleRenameTasks.removeValue(forKey: agent.id)?.task.cancel()
                    self.titleRenamesInFlight[agent.id] = nil
                }
                guard self.titleRenamesInFlight[agent.id] == nil else { return false }
                self.titleRenamesInFlight[agent.id] = lockID
                return true
            },
            release: { [weak self] in
                guard let self else { return }
                if self.titleRenamesInFlight[agent.id] == lockID {
                    self.titleRenamesInFlight[agent.id] = nil
                }
                if !self.isRebuilding {
                    self.reconcilePendingTitleRenames()
                }
            },
            sleep: pendingTitleRenameSleep)
        if isProcessBound {
            io.sessionToken = { (try? connection())?.titleRenameSessionToken(paneID: paneID) }
        }
        io.queueWhenIdleWithToken = { [weak self] liveAgent, title, token in
            self?.enqueuePendingTitleRename(
                for: agent.id, liveAgent: liveAgent, program: program, title: title, sessionToken: token)
        }
        return AgentTitleRenameStore(
            agent: seeded, program: program, io: io, tabRename: tabRenameOption(for: agent))
    }

    private func tabRenameOption(for agent: ConsoleAgent) -> AgentTitleRenameStore.TabRenameOption? {
        guard capabilities(for: agent.hostID).renamesExistingTabs,
            !isSavedChat(agent.id),
            agent.agent.tabID != RexOrganization.detachedTabID(ofSession: agent.agent.workspaceID)
        else { return nil }
        let hostID = agent.hostID, tabID = agent.agent.tabID, instance = hostCores[hostID]
        let isOn = agent.tabPaneCount <= 1 && agent.customTabLabel == nil
        return AgentTitleRenameStore.TabRenameOption(isOn: isOn) { [weak self] name in
            guard let self else { throw TransportError.cancelled }
            try await self.renameTab(tabID, label: name, on: hostID, keepingTo: instance)
        }
    }

    private func applyingAgyAnnotationTitle(to row: ConsoleAgent) -> ConsoleAgent {
        let resolved = agyTitles.applying(to: row)
        if resolved != row || row.agent.kind != ChatProgram.agy.rawValue
            || agyTitles.hasResolvedState(for: row)
        {
            return resolved
        }
        guard let projection = hostStates[row.hostID]?.projection,
            let saved = cachedChats.cachedConversationTitle(
                for: row.agent, on: projection.host, coreScope: projection.chatCacheScope)
        else { return row }
        var copy = row
        copy.agent = copy.agent.applyingConversationTitle(saved)
        return copy
    }

    private func applyingClientTitles(to row: ConsoleAgent) -> ConsoleAgent {
        pendingTitleRenames.applying(to: applyingAgyAnnotationTitle(to: row))
    }

    private func isAgentBusyInConsole(_ id: ConsoleAgent.ID) -> Bool {
        guard let row = hostStates[id.hostID]?.projection.agentsByPane[id.paneID] else { return false }
        let status = applyingBackgroundWork(to: row).agent.status
        return status == .working || status == .blocked
    }

    private func enqueuePendingTitleRename(
        for id: ConsoleAgent.ID, liveAgent: Agent, program: ChatProgram, title: String,
        sessionToken: String? = nil
    ) {
        cancelPendingTitleRenameWork(for: id)
        var item = PendingAgentTitleRename(
            hostID: id.hostID,
            paneID: liveAgent.paneID,
            terminalID: liveAgent.terminalID,
            workspaceID: liveAgent.workspaceID,
            tabID: liveAgent.tabID,
            program: program,
            session: liveAgent.agentSession,
            title: title)
        item.sessionToken = sessionToken
        pendingTitleRenames.enqueue(item)
        if !isRebuilding {
            rebuild()
        }
    }

    private func clearPendingTitleRename(for id: ConsoleAgent.ID) {
        cancelPendingTitleRenameWork(for: id)
        if pendingTitleRenames.remove(id), !isRebuilding {
            rebuild()
        }
    }

    private func cancelPendingTitleRenameWork(for id: ConsoleAgent.ID) {
        pendingTitleRenameTasks.removeValue(forKey: id)?.task.cancel()
        pendingTitleRenameCleanupTasks.removeValue(forKey: id)?.task.cancel()
        pendingTitleRenameDeclinedKeys[id] = nil
    }

    private func cancelPendingTitleRenameWork(on hostID: Host.ID) {
        for id in Array(pendingTitleRenameTasks.keys) where id.hostID == hostID {
            pendingTitleRenameTasks.removeValue(forKey: id)?.task.cancel()
        }
        for id in Array(pendingTitleRenameCleanupTasks.keys) where id.hostID == hostID {
            pendingTitleRenameCleanupTasks.removeValue(forKey: id)?.task.cancel()
        }
        pendingTitleRenameDeclinedKeys = pendingTitleRenameDeclinedKeys.filter { $0.key.hostID != hostID }
        pendingTitleRenames.removeDispatched(on: hostID)
    }

    private func cancelAllPendingTitleRenameWork() {
        for entry in pendingTitleRenameTasks.values { entry.task.cancel() }
        pendingTitleRenameTasks.removeAll()
        for entry in pendingTitleRenameCleanupTasks.values { entry.task.cancel() }
        pendingTitleRenameCleanupTasks.removeAll()
        pendingTitleRenameDeclinedKeys.removeAll()
        pendingTitleRenames.removeDispatched()
    }

    private func pruneStalePendingTitleRenames() {
        guard !pendingTitleRenames.entries.isEmpty else { return }
        for (id, pending) in Array(pendingTitleRenames.entries) {
            guard let projection = hostStates[id.hostID]?.projection,
                projection.status == .connected,
                !projection.isAwaitingSnapshot
            else { continue }
            guard let liveRow = projection.agentsByPane[id.paneID],
                pending.matchesIdentity(of: liveRow.agent)
            else {
                cancelPendingTitleRenameWork(for: id)
                pendingTitleRenames.remove(id)
                continue
            }
            if pending.session == nil, let observed = liveRow.agent.agentSession {
                pendingTitleRenames.noteObservedSession(observed, for: id)
            }
            if pendingTitleRenameTasks[id] == nil {
                let hostTitled = agyTitles.applying(to: liveRow).agent
                if AgentTitleNaming.matches(hostTitled, program: pending.program, title: pending.title) {
                    cancelPendingTitleRenameWork(for: id)
                    pendingTitleRenames.remove(id)
                }
            }
        }
    }

    private func reconcilePendingTitleRenames() {
        guard isActive, !pendingTitleRenames.entries.isEmpty else { return }
        for (id, pending) in Array(pendingTitleRenames.entries) {
            guard !pendingTitleRenames.isDispatched(id),
                pendingTitleRenameTasks[id] == nil,
                titleRenamesInFlight[id] == nil,
                isHostReadyForInput(id.hostID),
                let origin = hostStates[id.hostID]?.projection,
                !origin.isAwaitingSnapshot,
                let liveRow = origin.agentsByPane[id.paneID],
                pending.matchesIdentity(of: liveRow.agent),
                offersTitleRename(for: liveRow)
            else { continue }
            let effectiveStatus = applyingBackgroundWork(to: liveRow).agent.status
            guard effectiveStatus == .idle || effectiveStatus == .done else {
                pendingTitleRenameDeclinedKeys[id] = nil
                continue
            }
            let attemptKey =
                "\(origin.transportGeneration):\(liveRow.agent.terminalID):\(effectiveStatus):\(liveRow.agent.agentSession?.value ?? pending.sessionToken ?? ""):\(pending.title)"
            guard pendingTitleRenameDeclinedKeys[id] != attemptKey else { continue }
            startPendingTitleRenameFlush(
                id: id, pending: pending, liveRow: liveRow, origin: origin, attemptKey: attemptKey)
        }
    }

    private func startPendingTitleRenameFlush(
        id: ConsoleAgent.ID,
        pending: PendingAgentTitleRename,
        liveRow: ConsoleAgent,
        origin: any ConsoleHostProjection,
        attemptKey: String
    ) {
        let generation = origin.transportGeneration
        func connection() throws -> any ConsoleHostProjection {
            try requireReadyForInput(id.hostID)
            let current = try projection(for: id.hostID)
            guard current === origin, current.transportGeneration == generation else {
                throw AgentTitleRenameError(message: String(localized: "The Host connection changed. Reopen Rename."))
            }
            return current
        }
        var expectedAgent = liveRow.agent
        if let pinnedSession = pending.session {
            expectedAgent = Agent(
                terminalID: expectedAgent.terminalID,
                kind: expectedAgent.kind,
                title: expectedAgent.title,
                status: expectedAgent.status,
                workspaceID: expectedAgent.workspaceID,
                tabID: expectedAgent.tabID,
                paneID: expectedAgent.paneID,
                cwd: expectedAgent.cwd,
                revision: expectedAgent.revision,
                name: expectedAgent.name,
                terminalTitle: expectedAgent.terminalTitle,
                terminalTitleStripped: expectedAgent.terminalTitleStripped,
                paneTitle: expectedAgent.paneTitle,
                agentSession: pinnedSession,
                tokens: expectedAgent.tokens,
                stateLabels: expectedAgent.stateLabels,
                stateChangeSeq: expectedAgent.stateChangeSeq,
                foregroundCwd: expectedAgent.foregroundCwd)
        }
        let lockID = UUID()
        let isProcessBound = origin.usesProcessBoundChat
        var io = AgentTitleRenameIO(
            agent: { [weak self] in
                guard let self else { throw TransportError.cancelled }
                let current = try connection()
                let fresh = try await current.titleRenameAgentInfo(paneID: id.paneID)
                return await self.readAgyTitleForRename(
                    fresh: fresh, paneID: id.paneID,
                    hostID: id.hostID, generation: generation)
            },
            screen: { try await connection().readAgentScreen(id.paneID) },
            prompt: { text in
                try await connection().titleRenamePrompt(text, paneID: id.paneID)
            },
            keys: { try await connection().sendAgentKeys($0, to: id.paneID) },
            paste: { try await connection().pasteIntoAgent($0, paneID: id.paneID) },
            refresh: { [weak self] in
                self?.agyTitles.bumpRefreshEpoch(for: id.hostID)
                self?.reconcileAgyAnnotationTitles()
                await origin.refreshSidebarMetadata()
            },
            isBusyInConsole: { [weak self] in
                self?.isAgentBusyInConsole(id) == true
            },
            onWillDispatch: { [weak self] in
                self?.pendingTitleRenames.markDispatched(id)
            },
            waitForSendableScreen: true,
            acquire: { [weak self] in
                guard let self, self.titleRenamesInFlight[id] == nil else { return false }
                self.titleRenamesInFlight[id] = lockID
                return true
            },
            release: { [weak self] in
                guard let self else { return }
                if self.titleRenamesInFlight[id] == lockID {
                    self.titleRenamesInFlight[id] = nil
                }
            },
            sleep: pendingTitleRenameSleep)
        if isProcessBound {
            io.sessionToken = { (try? connection())?.titleRenameSessionToken(paneID: id.paneID) }
        }
        io.expectedSessionToken = pending.sessionToken
        let flusher = AgentTitleRenameStore(
            agent: expectedAgent,
            program: pending.program,
            io: io)
        flusher.input = pending.title
        let taskToken = UUID()
        let task = Task { @MainActor [weak self] in
            await flusher.save()
            guard let self, self.pendingTitleRenameTasks[id]?.token == taskToken else { return }
            self.pendingTitleRenameTasks[id] = nil
            if flusher.state == .renamed {
                self.pendingTitleRenameDeclinedKeys[id] = nil
                if let currentRow = self.hostStates[id.hostID]?.projection.agentsByPane[id.paneID],
                    AgentTitleNaming.matches(
                        self.agyTitles.applying(to: currentRow).agent,
                        program: pending.program,
                        title: pending.title)
                {
                    self.pendingTitleRenames.remove(id)
                } else {
                    self.pendingTitleRenames.markCompleted(id)
                    self.scheduleCompletedPendingTitleRenameCleanup(for: id)
                }
                if !self.isRebuilding { self.scheduleRebuild(hostID: id.hostID) }
                return
            }
            if self.pendingTitleRenames.isDispatched(id) {
                self.pendingTitleRenameDeclinedKeys[id] = nil
                self.pendingTitleRenames.remove(id)
                if !self.isRebuilding { self.scheduleRebuild(hostID: id.hostID) }
                return
            }
            guard !Task.isCancelled else { return }
            if let projection = self.hostStates[id.hostID]?.projection,
                projection.status == .connected,
                !projection.isAwaitingSnapshot
            {
                if let currentRow = projection.agentsByPane[id.paneID],
                    pending.matchesIdentity(of: currentRow.agent)
                {
                    let status = self.applyingBackgroundWork(to: currentRow).agent.status
                    if status == .idle || status == .done {
                        self.pendingTitleRenameDeclinedKeys[id] = attemptKey
                    }
                } else {
                    self.pendingTitleRenames.remove(id)
                    if !self.isRebuilding { self.scheduleRebuild(hostID: id.hostID) }
                }
            }
        }
        pendingTitleRenameTasks[id] = (taskToken, task)
    }

    private func scheduleCompletedPendingTitleRenameCleanup(for id: ConsoleAgent.ID) {
        pendingTitleRenameCleanupTasks.removeValue(forKey: id)?.task.cancel()
        let token = UUID()
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await self.pendingTitleRenameSleep(.seconds(5))
            guard !Task.isCancelled, self.pendingTitleRenameCleanupTasks[id]?.token == token else { return }
            self.pendingTitleRenameCleanupTasks[id] = nil
            if self.pendingTitleRenames.isCompleted(id), self.pendingTitleRenames.remove(id), !self.isRebuilding {
                self.scheduleRebuild(hostID: id.hostID)
            }
        }
        pendingTitleRenameCleanupTasks[id] = (token, task)
    }

    /// The presented sheet keeps the block and foreground it was opened for.
    package func agentNameStore(for agent: ConsoleAgent, keepingTo pin: TerminalCorePin?) -> RenameStore {
        let rex = hostStates[agent.hostID]?.projection as? RexConsoleProjection
        let block = rex?.renameBlockAction(for: agent.agent.paneID)
        return RenameStore(subject: .agent(detectedKind: agent.agent.kind), currentValue: agent.agent.name ?? "") { name in
            if let rex {
                guard !self.hasLeftCore(pin, on: agent.hostID) else { throw self.leftCoreError(on: agent.hostID) }
                guard self.hostStates[agent.hostID]?.projection === rex, let block else { throw TransportError.rexServerGone }
                try await block(name)
            } else {
                try await self.renameAgent(agent.agent.paneID, name: name, on: agent.hostID, keepingTo: pin)
            }
        }
    }

    package func renameAgent(
        _ paneID: String, name: String?, on hostID: Host.ID, keepingTo corePin: TerminalCorePin? = nil
    ) async throws {
        guard !hasLeftCore(corePin, on: hostID) else { throw leftCoreError(on: hostID) }
        try await projection(for: hostID).renameAgent(paneID, name: name)
        flushScheduledRebuild()
    }

    package func renameWorkspace(
        _ workspaceID: String, label: String, on hostID: Host.ID, keepingTo corePin: TerminalCorePin? = nil
    ) async throws {
        guard !hasLeftCore(corePin, on: hostID) else { throw leftCoreError(on: hostID) }
        try await projection(for: hostID).renameWorkspace(workspaceID, label: label)
        flushScheduledRebuild()
    }

    package func renameTab(
        _ tabID: String, label: String, on hostID: Host.ID, keepingTo instance: String?
    ) async throws {
        guard hostCores[hostID] == instance else { throw leftCoreError(on: hostID) }
        try await projection(for: hostID).renameTab(tabID, label: label)
        flushScheduledRebuild()
    }

    /// Asks a core Host whether its desktop app is running now, for a surface
    /// about to offer a name.
    package func checkDesktopApp(on hostID: Host.ID) async {
        await (hostStates[hostID]?.projection as? HerdrCoreConsoleProjection)?.checkDesktopApp()
        flushScheduledRebuild()
    }

    /// What New Agent offers a core Host waits on its platform (Worktrees) and
    /// its desktop app (names), so the form asks for both as it opens.
    package func checkNewAgentOffers(on hostID: Host.ID) async {
        guard hostStates[hostID]?.projection is HerdrCoreConsoleProjection else { return }
        await resolveHostPlatform(hostID)
        await checkDesktopApp(on: hostID)
    }

    private func startProjection(for host: Host) {
        let onChange: @MainActor @Sendable () -> Void = { [weak self, id = host.id] in
            self?.scheduleRebuild(hostID: id)
        }
        let onLatencyChange: @MainActor @Sendable () -> Void = { [weak self, id = host.id] in
            self?.updateHostLatency(for: id)
        }
        let gitGate = hostStates[host.id]?.gitExecGate ?? GitExecGate()
        let projection: any ConsoleHostProjection =
            if let makeProjection {
                makeProjection(host)
            } else {
                switch host.serverKind {
                case .herdrCore:
                    HerdrCoreConsoleProjection(
                        host: host, session: makeCoreSession(host), memory: coreHostMemory, pins: pins,
                        workspacePins: workspacePins,
                        gitGate: gitGate, herdrAppRename: herdrAppRename,
                        chatTypingClock: coreSendClock,
                        isNativeWindows: { [weak self] in
                            self?.capabilities(for: host.id).isNativeWindowsCore == true
                        },
                        stopClock: coreStopClock,
                        onSeenMarksChanged: { [weak self, id = host.id] core, marks in
                            self?.onCoreSeenMarksChanged?(id, core, marks)
                        },
                        onLatencyChange: onLatencyChange,
                        onChange: onChange)
                case .tmux:
                    TmuxConsoleProjection(
                        host: host, session: makeTmuxSession(host), memory: coreHostMemory, pins: pins,
                        workspacePins: workspacePins,
                        gitGate: gitGate,
                        sendClock: coreSendClock,
                        onPathsResolved: { [weak self, id = host.id] paths in
                            self?.onTmuxPathsResolved?(id, paths)
                        },
                        onSeenMarksChanged: { [weak self, id = host.id] core, marks in
                            self?.onCoreSeenMarksChanged?(id, core, marks)
                        },
                        onLatencyChange: onLatencyChange,
                        onChange: onChange)
                case .rex:
                    RexConsoleProjection(
                        host: host, session: makeRexSession(host), memory: coreHostMemory, pins: pins,
                        workspacePins: workspacePins,
                        gitGate: gitGate,
                        onSeenMarksChanged: { [weak self, id = host.id] core, marks in
                            self?.onCoreSeenMarksChanged?(id, core, marks)
                        },
                        onLatencyChange: onLatencyChange,
                        onChange: onChange)
                case .herdrTUI, .unconfirmed:
                    HostConsoleProjection(
                        host: host,
                        session: makeSession(host, HostConsoleProjection.subscriptions(paneIDs: [])),
                        snapshotRetryDelay: snapshotRetryDelay,
                        onLatencyChange: onLatencyChange,
                        onChange: onChange)
                }
            }
        withMutation(keyPath: \.hostRuntimeStates) {
            hostStates[host.id] = HostRuntimeState(projection: projection, gitExecGate: gitGate)
        }
        projection.setShownAgents(shownAgents(on: host.id))
        projection.start(isActive: isActive)
    }

    private func updateHostLatency(for hostID: Host.ID) {
        if isAgentListScrollActive {
            deferredLatencyHostIDs.insert(hostID)
            return
        }
        guard let projection = hostStates[hostID]?.projection else { return }
        let latest = projection.latency
        _ = updateHostField(\.latency, for: hostID, to: latest, notifying: \.hostLatencies)
    }

    #if DEBUG
    package func requestRebuildForBench() {
        scheduleRebuild()
    }

    package func flushRebuildForBench() {
        flushScheduledRebuild()
    }
    #endif

    private func setAgentListScrollActive(_ active: Bool) {
        guard isAgentListScrollActive != active else { return }
        isAgentListScrollActive = active
        guard !active else { return }
        let waiters = agentListScrollWaiters.takeAll()
        if !deferredLatencyHostIDs.isEmpty {
            let latencyHosts = deferredLatencyHostIDs
            deferredLatencyHostIDs.removeAll(keepingCapacity: true)
            for hostID in latencyHosts {
                updateHostLatency(for: hostID)
            }
        }
        let hadTitleChange = agyTitles.consumePendingReconcileChange()
        if hasDeferredRebuild || hadTitleChange {
            if hadTitleChange {
                needsFullRebuild = true
            }
            hasDeferredRebuild = false
            hasDeferredAgentOrderRebuild = false
            hasDeferredAgentListPublication = false
            rebuildFromScheduled(deferListPublicationIfScrolling: false)
        } else if hasDeferredAgentOrderRebuild {
            hasDeferredAgentOrderRebuild = false
            hasDeferredAgentListPublication = false
            rebuildAgentOrder(deferListPublicationIfScrolling: false)
        } else if hasDeferredAgentListPublication {
            hasDeferredAgentListPublication = false
            rebuildChatDisplayAgents(deferIfScrolling: false)
        }
        for continuation in waiters {
            continuation.resume()
        }
    }

    package func yieldToActiveAgentListScroll() async {
        while !Task.isCancelled, isActive, isAgentListScrollActive {
            let waiterID = UUID()
            let waiters = agentListScrollWaiters
            await withTaskCancellationHandler {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    guard !Task.isCancelled, isActive, isAgentListScrollActive else {
                        continuation.resume()
                        return
                    }
                    if !waiters.register(continuation, id: waiterID) {
                        continuation.resume()
                    }
                }
            } onCancel: {
                waiters.take(waiterID)?.resume()
            }
        }
    }

    private func scheduleRebuild(hostID: Host.ID? = nil) {
        if let hostID {
            dirtyHostIDs.insert(hostID)
        } else {
            needsFullRebuild = true
        }
        if isAgentListScrollActive {
            hasDeferredRebuild = true
            rebuildCoalesceTask?.cancel()
            rebuildCoalesceTask = nil
            return
        }
        guard rebuildCoalesceTask == nil else { return }
        rebuildCoalesceTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, !Task.isCancelled else { return }
            self.rebuildCoalesceTask = nil
            if self.isAgentListScrollActive {
                self.hasDeferredRebuild = true
                return
            }
            self.rebuildFromScheduled(deferListPublicationIfScrolling: true)
        }
    }

    private func flushScheduledRebuild() {
        guard rebuildCoalesceTask != nil || hasDeferredRebuild else { return }
        rebuildFromScheduled(deferListPublicationIfScrolling: false)
    }

    private func rebuildFromScheduled(deferListPublicationIfScrolling: Bool) {
        let scoped: Set<Host.ID>? = needsFullRebuild || dirtyHostIDs.isEmpty ? nil : dirtyHostIDs
        rebuild(scopedHostIDs: scoped, deferListPublicationIfScrolling: deferListPublicationIfScrolling)
    }

    private func rebuild(scopedHostIDs: Set<Host.ID>? = nil, deferListPublicationIfScrolling: Bool = false) {
        dirtyHostIDs.removeAll()
        needsFullRebuild = false
        hasDeferredRebuild = false
        rebuildCoalesceTask?.cancel()
        rebuildCoalesceTask = nil
        #if DEBUG
        rebuildCountForTesting += 1
        #endif
        let span = PerfTrace.begin("console.rebuild")
        isRebuilding = true
        publishedUsageWidgetsInRebuild = false
        defer {
            isRebuilding = false
            PerfTrace.end(span)
        }
        let current = Array(hostStates.values.map(\.projection))
        let targetProjections: [any ConsoleHostProjection] =
            scopedHostIDs.map { ids in current.filter { ids.contains($0.host.id) } } ?? current
        let nextCoreKernels = Dictionary(
            uniqueKeysWithValues: current.compactMap { projection in
                projection.kernel.map { (projection.host.id, Optional($0)) }
            })
        _ = updateHostFacet(\.coreKernel, notifying: \.hostCoreKernels, from: nextCoreKernels, defaultValue: nil)
        for projection in targetProjections {
            let hostID = projection.host.id
            switch projection.host.serverKind {
            case .tmux:
                _ = updateHostField(\.platform, for: hostID, to: .posix, notifying: \.hostPlatforms)
            case .rex:
                let inferred: HostPlatform? =
                    switch projection.kernel {
                    case HerdrCoreLocator.macOSKernel, HerdrCoreLocator.linuxKernel: .posix
                    case HerdrCoreLocator.windowsKernel: .nativeWindows
                    default: projection.host.rexSocket?.isWindowsPipe == true ? .nativeWindows : nil
                    }
                if let inferred {
                    _ = updateHostField(\.platform, for: hostID, to: inferred, notifying: \.hostPlatforms)
                }
            case .herdrTUI, .herdrCore, .unconfirmed:
                break
            }
        }
        let nextCores = Dictionary(
            uniqueKeysWithValues: current.compactMap { projection in
                projection.inventoryCore.map { (projection.host.id, Optional($0)) }
            })
        _ = updateHostFacet(\.core, notifying: \.hostCores, from: nextCores, defaultValue: nil)
        reconcileTerminalConnections(targetProjections)
        requestHostPlatforms(targetProjections)
        let previousStatuses = hostStatuses
        var nextStatuses: [Host.ID: EventsSessionStatus] = [:]
        nextStatuses.reserveCapacity(current.count)
        for projection in current {
            let id = projection.host.id
            if projection.status == .suspended, foregroundResumingHostIDs.contains(id) {
                nextStatuses[id] = .connecting
            } else {
                foregroundResumingHostIDs.remove(id)
                nextStatuses[id] = projection.status ?? .connecting
            }
        }
        let previousConnected = previousStatuses.mapValues { $0 == .connected }
        let previousWidgetReadable = Dictionary(
            uniqueKeysWithValues: current.map {
                let id = $0.host.id
                return (id, canReadUsageForWidgets(id, status: previousStatuses[id]))
            })
        _ = updateHostFacet(
            \.status, notifying: \.hostStatuses,
            from: nextStatuses.mapValues(Optional.some), defaultValue: nil)
        revalidateHostsLosingAServer(from: previousStatuses, to: nextStatuses, among: current)
        for (id, store) in agentUsageStores
        where nextStatuses[id] == .connected && previousStatuses[id] != .connected {
            store.connectionBecameUsable()
        }
        let nextConnected = nextStatuses.mapValues { $0 == .connected }
        let nextWidgetReadable = Dictionary(
            uniqueKeysWithValues: current.map {
                let id = $0.host.id
                return (id, canReadUsageForWidgets(id, status: nextStatuses[id]))
            })
        if nextConnected != previousConnected {
            publishUsageWidgets()
            publishedUsageWidgetsInRebuild = true
            refreshStaleWidgetUsage()
            prewarmUsageLimits()
        } else if nextWidgetReadable != previousWidgetReadable {
            refreshStaleWidgetUsage()
        }
        let nextStandingFailures = Dictionary(
            uniqueKeysWithValues: current.compactMap { projection in
                projection.standingFailure.map { (projection.host.id, Optional($0)) }
            })
        _ = updateHostFacet(
            \.standingFailure, notifying: \.hostStandingFailures,
            from: nextStandingFailures, defaultValue: nil)
        let nextLatencies = Dictionary(
            uniqueKeysWithValues: current.compactMap { projection in
                projection.latency.map { (projection.host.id, Optional($0)) }
            })
        _ = updateHostFacet(
            \.latency, notifying: \.hostLatencies,
            from: nextLatencies, defaultValue: nil)
        let nextCheckingConnection = Set(current.filter(\.isCheckingConnection).map(\.host.id))
        _ = updateHostBoolFacet(
            \.isCheckingConnection, notifying: \.hostsCheckingConnection,
            from: nextCheckingConnection)
        let nextRouteIDs = Dictionary(
            uniqueKeysWithValues: current.compactMap { projection in
                projection.routeID.map { (projection.host.id, Optional($0)) }
            })
        _ = updateHostFacet(
            \.routeID, notifying: \.hostRouteIDs,
            from: nextRouteIDs, defaultValue: nil)
        let nextSyncErrors = Dictionary(
            uniqueKeysWithValues: current.compactMap { projection in
                projection.syncError.map { (projection.host.id, Optional($0)) }
            })
        _ = updateHostFacet(
            \.syncError, notifying: \.hostSyncErrors,
            from: nextSyncErrors, defaultValue: nil)
        let nextEnvironmentNotices = Dictionary(
            uniqueKeysWithValues: current.compactMap { projection in
                HerdrCoreEnvironmentNotice(names: projection.leakedEnvironmentNames)
                    .map { (projection.host.id, Optional($0)) }
            })
        _ = updateHostFacet(
            \.coreEnvironmentNotice, notifying: \.hostCoreEnvironmentNotices,
            from: nextEnvironmentNotices, defaultValue: nil)
        let nextExplanations = Dictionary(
            uniqueKeysWithValues: current.lazy.flatMap { projection in
                projection.statusExplanations.map {
                    (ConsoleAgent.ID(hostID: projection.host.id, paneID: $0.key), $0.value)
                }
            })
        if coreStatusExplanations != nextExplanations {
            coreStatusExplanations = nextExplanations
        }
        let nextDesktopAppNaming = Dictionary(
            uniqueKeysWithValues: current.lazy.compactMap { $0 as? HerdrCoreConsoleProjection }
                .compactMap { projection in
                    projection.desktopAppNaming.map { (projection.host.id, Optional($0)) }
                })
        _ = updateHostFacet(
            \.desktopAppNaming, notifying: \.hostDesktopAppNaming,
            from: nextDesktopAppNaming, defaultValue: nil)
        let previousGenerations = Dictionary(
            uniqueKeysWithValues: hostStates.compactMap { id, state in
                state.connectionGeneration.map { (id, $0) }
            })
        let nextGenerations = Dictionary(
            uniqueKeysWithValues: current.map {
                ($0.host.id, $0.transportGeneration)
            })
        if updateHostFacet(
            \.connectionGeneration, notifying: \.hostConnectionGenerations,
            from: nextGenerations.mapValues(Optional.some), defaultValue: nil)
        {
            for (id, generation) in nextGenerations where previousGenerations[id] != generation {
                invalidateHostIntegrationCaches(for: id)
            }
        }
        let nextAwaitingSnapshot = Set(
            current.lazy.filter(\.isAwaitingSnapshot).map(\.host.id))
        updateAwaitingSnapshot(nextAwaitingSnapshot)
        reconcileFollowRecords(targetProjections)
        let nextAwaitingForeground = Set(
            current.lazy.flatMap { projection in
                projection.panesAwaitingForeground.map { ConsoleAgent.ID(hostID: projection.host.id, paneID: $0) }
            })
        if panesAwaitingForeground != nextAwaitingForeground {
            panesAwaitingForeground = nextAwaitingForeground
        }
        let nextAwaitingFreshSnapshot = Set(
            current.lazy.filter(\.isAwaitingFreshSnapshot).map(\.host.id))
        updateAwaitingFreshSnapshot(nextAwaitingFreshSnapshot)
        rebuildCapabilities()
        rebuildHostIssues()
        for (id, session) in composerSessions where scopedHostIDs == nil || scopedHostIDs?.contains(id.hostID) == true {
            let ready = isHostReadyForInput(id.hostID)
            if session.composer.isConnectionAvailable != ready {
                session.composer.isConnectionAvailable = ready
            }
            let recovering = connectionRecoveryTitle(for: id.hostID) != nil
            if session.composer.isConnectionRecovering != recovering {
                session.composer.isConnectionRecovering = recovering
            }
        }
        for entry in agentTerminals.entries.values where scopedHostIDs == nil || scopedHostIDs?.contains(entry.agentID.hostID) == true {
            let ready = isHostReadyForInput(entry.agentID.hostID)
            if entry.attach.input.isEnabled != ready {
                entry.attach.input.isEnabled = ready
            }
        }
        let nextWorkspacesByHost = Dictionary(
            uniqueKeysWithValues: current.map {
                ($0.host.id, Optional($0.workspaces))
            })
        if updateHostFacet(
            \.workspaces, notifying: \.workspacesByHost,
            from: nextWorkspacesByHost, defaultValue: nil)
        {
            workspacesRevision &+= 1
        }
        var nextWorkspaceFallbacks: [Host.ID: [String: String]?] = [:]
        nextWorkspaceFallbacks.reserveCapacity(current.count)
        for projection in current {
            let host = projection.host
            var dirs: [String: String] = [:]
            for agent in projection.agentsByPane.values {
                let workspaceID = agent.agent.workspaceID
                guard dirs[workspaceID] == nil else { continue }
                let cwd = agent.agent.cwd
                if host.reportedDirectoryStartsTerminals(cwd) {
                    dirs[workspaceID] = cwd
                }
            }
            if !dirs.isEmpty {
                nextWorkspaceFallbacks[host.id] = dirs
            }
        }
        _ = updateHostFacet(
            \.workspaceFallbackDirectories, notifying: \.workspaceFallbackDirectories,
            from: nextWorkspaceFallbacks, defaultValue: nil)
        let nextRemovedWorktreesByAgent = current.reduce(into: [:]) { result, projection in
            result.merge(projection.removedWorktreesByAgent) { _, latest in latest }
        }
        if removedWorktreesByAgent != nextRemovedWorktreesByAgent {
            removedWorktreesByAgent = nextRemovedWorktreesByAgent
        }
        let sidebarConnections = Dictionary(uniqueKeysWithValues: current.compactMap { projection
            -> (Host.ID, HerdrSidebarSnapshotStore.Connection)? in
            guard projection.host.capabilities.syncLayoutFromPlugin, isActive,
                projection.status == .connected, !projection.isAwaitingSnapshot,
                let generation = hostConnectionGenerations[projection.host.id]
            else { return nil }
            return (projection.host.id, HerdrSidebarSnapshotStore.Connection(
                generation: generation, revision: projection.sidebarLayoutRevision))
        })
        sidebarSnapshots.reconcile(
            sidebarConnections,
            transports: self,
            yieldBeforeRead: { [weak self] hostID in
                guard let self else { return }
                await self.yieldToForegroundChatLoad(on: hostID)
                await self.yieldToActiveAgentListScroll()
            },
            yieldBeforePublish: { [weak self] in
                await self?.yieldToActiveAgentListScroll()
            }
        ) { [weak self] in
            self?.rebuildAgentOrder(deferListPublicationIfScrolling: true)
        }
        let nextTerminals = current.flatMap { $0.terminalsByPane.values }.sorted { lhs, rhs in
            if lhs.hostName != rhs.hostName { return lhs.hostName < rhs.hostName }
            if lhs.hostID != rhs.hostID { return lhs.hostID.uuidString < rhs.hostID.uuidString }
            if lhs.workspaceOrder != rhs.workspaceOrder {
                return lhs.workspaceOrder < rhs.workspaceOrder
            }
            if lhs.tabPosition != rhs.tabPosition {
                return (lhs.tabPosition ?? Int.max) < (rhs.tabPosition ?? Int.max)
            }
            if lhs.snapshotOrder != rhs.snapshotOrder {
                return lhs.snapshotOrder < rhs.snapshotOrder
            }
            return lhs.paneID < rhs.paneID
        }
        publishTerminals(nextTerminals)
        reconcileAgyAnnotationTitles()
        pruneStalePendingTitleRenames()
        let nextDeparted = current.flatMap { $0.departedAgentsByPane.values }
            .map { applyingClientTitles(to: $0) }
            .sorted { ($0.hostID.uuidString, $0.agent.paneID) < ($1.hostID.uuidString, $1.agent.paneID) }
        if departedAgents != nextDeparted { departedAgents = nextDeparted }
        publishChatAgents(scopedHostIDs: scopedHostIDs, targetProjections: targetProjections)
        syncCachedChats(targetProjections)
        rebuildAgentOrder(deferListPublicationIfScrolling: deferListPublicationIfScrolling)
        endedResumes.retainSeeds(listed: listedAgentIDs.union(deferredCloseHiddenIDs))
        pruneComposerSessions(scopedHostIDs: scopedHostIDs)
        pruneUnsentText(scopedHostIDs: scopedHostIDs)
        publishAgentStatuses(scopedHostIDs: scopedHostIDs)
        reconcileChatPrefetches(targetProjections)
        reconcilePendingTitleRenames()
        let liveAgents = Set(agents.map(\.id)).union(deferredCloseHiddenIDs)
        let awaiting = hostsAwaitingSnapshot
        let awaitingForeground = panesAwaitingForeground
        rowChanges.retain {
            liveAgents.contains($0) || awaiting.contains($0.hostID) || awaitingForeground.contains($0)
        }
        notifyRebuildWaiters()
    }

    private func publishTerminals(_ next: [ConsoleTerminal]) {
        let settled = runningCommands.settle(next, now: .now)
        if terminals != settled.terminals { terminals = settled.terminals }
        runningCommandCheck?.cancel()
        runningCommandCheck = settled.nextCheck.map { deadline in
            Task { @MainActor [weak self] in
                try? await Task.sleep(until: deadline, clock: .continuous)
                guard let self, !Task.isCancelled else { return }
                runningCommandCheck = nil
                publishTerminals(terminals)
            }
        }
    }

    private func pruneComposerSessions(scopedHostIDs: Set<Host.ID>?) {
        guard !composerSessions.isEmpty else { return }
        let departedIDs = Set(departedAgents.map(\.id))
        let shownIDs = Set(agentViewers.values.map(\.agent))
        let hiddenDeferred = deferredCloseHiddenIDs
        for (id, session) in Array(composerSessions) {
            if let scopedHostIDs, !scopedHostIDs.contains(id.hostID) { continue }
            guard hostStatuses[id.hostID] == .connected,
                !hostsAwaitingSnapshot.contains(id.hostID),
                !listedAgentIDs.contains(id),
                !hiddenDeferred.contains(id),
                !departedIDs.contains(id),
                !panesAwaitingForeground.contains(id),
                !shownIDs.contains(id),
                !session.hasUnsentDraft
            else { continue }
            session.end()
            composerSessions[id] = nil
        }
    }

    private func pruneUnsentText(scopedHostIDs: Set<Host.ID>?) {
        let readyHostIDs = hostStates.keys.filter { hostID in
            scopedHostIDs?.contains(hostID) != false && hostStatuses[hostID] == .connected
                && !hostsAwaitingSnapshot.contains(hostID) && !hostsAwaitingFreshSnapshot.contains(hostID)
        }
        guard !readyHostIDs.isEmpty else { return }
        let readySet = Set(readyHostIDs)
        let hostIDs = unsentText.hostIDs.filter { readySet.contains($0) }
        guard !hostIDs.isEmpty else { return }
        let present = listedAgentIDs.union(deferredCloseHiddenIDs).union(departedAgents.map(\.id))
            .union(panesAwaitingForeground).union(composerSessions.keys).union(chatStores.keys)
        for hostID in hostIDs {
            unsentText.retainAgents(Set(present.lazy.filter { $0.hostID == hostID }.map(\.paneID)), on: hostID)
        }
    }

    private func reconcileTerminalConnections(_ current: [any ConsoleHostProjection]) {
        for projection in current {
            let hostID = projection.host.id
            let generation = projection.transportGeneration
            if terminalTransportGenerations[hostID] != generation {
                terminalTransportGenerations[hostID] = generation
                Task { [weak self, weak projection] in
                    guard let self, let projection, hostStates[hostID]?.projection === projection,
                        projection.transportGeneration == generation
                    else { return }
                    let isCurrent: @MainActor () -> Bool = { [weak self, weak projection] in
                        guard let self, let projection else { return false }
                        return hostStates[hostID]?.projection === projection
                            && projection.transportGeneration == generation
                    }
                    await terminalConnections.transportGenerationDidChange(
                        generation, for: hostID, isCurrent: isCurrent)
                    await agentTerminals.transportGenerationDidChange(
                        generation, for: hostID, isCurrent: isCurrent)
                }
            }
            guard !projection.isAwaitingSnapshot,
                projection.status == .connected,
                terminalSnapshotRevisions[hostID] != projection.sidebarRevision
            else { continue }
            terminalSnapshotRevisions[hostID] = projection.sidebarRevision
            // An Agent's terminal is its detail's, on a Rex Host too (ADR 0056):
            // each block has one holder.
            let identities = Set(
                projection.terminalsByPane.values.filter { !$0.isAgent }.map {
                    ShellTerminalIdentity(
                        paneID: $0.paneID, tabID: $0.tabID, terminalID: $0.terminalID)
                })
            let revision = projection.sidebarRevision
            // A tmux or Rex Host can restart its server on the same SSH connection,
            // and a tmux one reuse an address such as `%0`, without bumping
            // `transportGeneration`.
            let kind = projection.host.serverKind
            let serverInstance = kind == .tmux || kind == .rex ? projection.inventoryCore : nil
            let tmuxServerInstance = kind == .tmux ? serverInstance : nil
            // A detail stays on a departed Agent, and so does its terminal.
            let agents = Array(projection.agentsByPane.values)
                + Array(projection.departedAgentsByPane.values)
            let isCurrent: @MainActor () -> Bool = { [weak self, weak projection] in
                guard let self, let projection else { return false }
                return hostStates[hostID]?.projection === projection && !projection.isAwaitingSnapshot
                    && projection.status == .connected && projection.sidebarRevision == revision
            }
            Task {
                await terminalConnections.reconcile(
                    hostID: hostID, identities: identities, serverInstance: serverInstance,
                    isCurrent: isCurrent)
                await agentTerminals.reconcile(
                    hostID: hostID, agents: agents, tmuxServerInstance: tmuxServerInstance, isCurrent: isCurrent)
            }
        }
    }

    /// Chat needs each Host's platform before it can offer itself. Asking as
    /// soon as a connection lists a Claude or Codex Agent means a detail
    /// opening on Chat rarely has to show the terminal first. The answer is
    /// usually already known to the transport, which learned it connecting.
    /// A core Host's Add needs it too, once an Agent has a Composer to show it.
    private func requestHostPlatforms(_ current: [any ConsoleHostProjection]) {
        for projection in current
        where projection.status == .connected && !projection.isAwaitingSnapshot {
            let hostID = projection.host.id
            // A Rex Host is POSIX without a probe (ADR 0056).
            guard projection.host.serverKind != .rex,
                projection.host.serverKind != .tmux,
                hostStates[hostID]?.platformGeneration != projection.transportGeneration,
                mayOfferChat(on: projection)
                    || (projection.host.serverKind == .herdrCore
                        && (herdrAppRename || composerSessions.keys.contains { $0.hostID == hostID }))
            else { continue }
            Task { [weak self] in await self?.resolveHostPlatform(hostID) }
        }
    }

    private func mayOfferChat(on projection: any ConsoleHostProjection) -> Bool {
        let chat =
            projection.host.serverKind == .herdrCore
            ? prefetchesProcessBoundChats
                && (projection.kernel == HerdrCoreLocator.linuxKernel || projection.kernel == HerdrCoreLocator.macOSKernel)
            : projection.host.capabilities.chat
        return chat
            && projection.agentsByPane.values.contains(where: {
                AgentChatAvailability.mayOfferChat(for: $0.agent, hasAdapter: { chatAdapter($0) != nil })
            })
    }

    /// All current terminal Panes, including Agents, across the Workspace's Tabs.
    package func terminals(on hostID: Host.ID, workspaceID: String) -> [ConsoleTerminal] {
        terminals.filter { $0.hostID == hostID && $0.workspaceID == workspaceID }
    }

    package func effectiveSidebarSnapshot(for hostID: Host.ID) -> AgentRowLayoutSnapshot? {
        if let snapshot = sidebarSnapshots.snapshot(for: hostID) {
            return snapshot
        }
        guard let host = hostStates[hostID]?.projection.host,
            let cached = cachedChats.sidebarSnapshot(on: host),
            isActive || !cachedChats.agents(on: host).isEmpty
        else { return nil }
        if case .loaded(nil) = sidebarSnapshots.states[hostID] {
            return nil
        }
        return cached
    }

    /// A core, tmux or Rex Host follows no plugin, and starts from
    /// `rowLayoutWithoutPlugin`.
    package func rowLayout(for hostID: Host.ID) -> AgentRowLayout {
        rowLayouts.resolvedLayout(
            for: hostID, pluginSnapshot: effectiveSidebarSnapshot(for: hostID),
            followsPlugin: followsSidebarPlugin(hostID), withoutPlugin: rowLayoutWithoutPlugin(for: hostID))
    }

    package func followsSidebarPlugin(_ hostID: Host.ID) -> Bool {
        let kind = catalog.first { $0.id == hostID }?.serverKind
        return kind == nil || kind == .herdrTUI
    }

    /// Where the rows of a Host that follows no plugin start until it saves
    /// its own, which Agent List Fields starts editing from too.
    package func rowLayoutWithoutPlugin(for hostID: Host.ID) -> AgentRowLayout {
        .withoutPlugin(on: catalog.first { $0.id == hostID }?.serverKind)
    }

    /// The fields this Host's Live Activity carries. Label fields are only for
    /// a core Host, whose Helper reads them: a Herdr TUI Host has no label to
    /// show, and plugin 0.8.0 reads a field it does not know as a malformed
    /// layout, which costs that Host all of its Live Activity rows.
    package func liveActivityRowLayout(for hostID: Host.ID) -> AgentRowLayout {
        let layout = rowLayout(for: hostID)
        return coreHost(hostID) == nil ? layout.droppingTerminalLabels() : layout
    }

    /// The labels on the Host's Terminals right now, offered as row fields.
    package func terminalLabelKeys(on hostID: Host.ID) -> [String] {
        hostStates[hostID]?.projection.terminalLabelKeys ?? []
    }

    package func refreshSidebarLayouts() async {
        let current = Array(hostStates.values.map(\.projection))
        await withTaskGroup(of: Void.self) { group in
            for projection in current {
                group.addTask { await projection.refreshSidebarMetadata() }
            }
        }
        flushScheduledRebuild()
        agyTitles.bumpRefreshEpoch()
        reconcileAgyAnnotationTitles()
        await sidebarSnapshots.refresh(transports: self) { [weak self] in
            self?.rebuildAgentOrder()
        }
    }

    package func invalidateHostIntegrationCaches(for hostID: Host.ID? = nil) {
        let cache = integrationReadCache
        let machine = hostID.flatMap { id in
            catalog.first(where: { $0.id == id }).map(HostMachine.Connection.init)
        }
        Task {
            if let hostID {
                await cache.invalidate(hostID: hostID, machine: machine)
            } else {
                await cache.invalidateAll()
            }
        }
    }

    package func invalidatePluginCache(for hostID: Host.ID) {
        AgentUsageDiskCache.defaultIfEnabled?.savePlugin(nil, for: hostID)
        Task { [weak self] in
            await self?.invalidatePluginCacheNow(for: hostID)
        }
    }

    package func invalidatePluginCacheNow(for hostID: Host.ID) async {
        let machine = catalog.first(where: { $0.id == hostID }).map(HostMachine.Connection.init)
        await AgentUsageDiskCache.defaultIfEnabled?.removePluginNow(for: hostID)
        await integrationReadCache.invalidate(hostID: hostID, machine: machine)
        agentUsageStores[hostID]?.notePluginChanged()
    }

    package func notePluginStatus(_ status: HeelerPluginStatus, for hostID: Host.ID) {
        Task { [weak self] in
            await self?.notePluginStatusNow(status, for: hostID)
        }
    }

    package func notePluginStatusNow(_ status: HeelerPluginStatus, for hostID: Host.ID) async {
        switch status {
        case .checking, .unavailable:
            return
        case .notInstalled, .unsupportedPlatform, .unsupportedServerKind:
            let diskChanged = await AgentUsageDiskCache.defaultIfEnabled?.reconcilePluginNow(status, for: hostID) ?? false
            let memoryChanged = await integrationReadCache.invalidatePlugin(for: hostID)
            let storeChanged = usageStoreNeedsRefresh(for: status, hostID: hostID)
            if diskChanged || memoryChanged || storeChanged {
                agentUsageStores[hostID]?.notePluginChanged()
            }
        case .installed(let installation):
            let reported = AgentUsageStore.ResolvedPlugin(installation)
            let diskChanged = await AgentUsageDiskCache.defaultIfEnabled?.reconcilePluginNow(status, for: hostID) ?? false
            let memoryChanged = await integrationReadCache.reconcilePlugin(reported, for: hostID)
            let storeChanged = usageStoreNeedsRefresh(for: status, hostID: hostID)
            if diskChanged || memoryChanged || storeChanged {
                agentUsageStores[hostID]?.notePluginChanged()
            }
        }
    }

    private func usageStoreNeedsRefresh(for status: HeelerPluginStatus, hostID: Host.ID) -> Bool {
        guard let store = agentUsageStores[hostID] else { return false }
        switch status {
        case .checking, .unavailable:
            return false
        case .notInstalled, .unsupportedPlatform, .unsupportedServerKind:
            return store.pluginVersion != nil
        case .installed(let installation):
            if let reported = AgentUsageStore.ResolvedPlugin(installation) {
                if let currentVersion = store.pluginVersion, currentVersion != reported.version {
                    return true
                }
                if case .requirement = store.state {
                    return true
                }
                return false
            }
            return store.pluginVersion != nil
        }
    }

    package func invalidateHostIntegrationCachesNow(for machine: HostMachine.ID) async {
        let hostIDs = Set(catalog.filter { HostMachine.Connection($0) == machine }.map(\.id))
        await integrationReadCache.invalidate(machine: machine, hostIDs: hostIDs)
    }

    package func noteHostHelperReading(_ reading: HostHelperReading, for machine: HostMachine.ID) async {
        let hostIDs = Set(catalog.filter { HostMachine.Connection($0) == machine }.map(\.id))
        await integrationReadCache.storeHelper(reading, for: machine, invalidatingPluginsFor: hostIDs)
    }

    package func agentUsageStore(for hostID: Host.ID) -> AgentUsageStore {
        if let store = agentUsageStores[hostID] { return store }
        let cache = integrationReadCache
        let diskCache = AgentUsageDiskCache.defaultIfEnabled
        let readFull: @MainActor (String, Bool, Bool, Bool, Bool) async throws -> AgentUsageStore.Reading = { [weak self] timeZone, claudeLimits, codexLimits, agyLimits, forceRefresh in
            guard let self else { throw TransportError.cancelled }
            if let host = self.coreHost(hostID) {
                return try await self.withCoreConnection(host) { transport in
                    try await AgentUsageStore.reading(
                        overHelper: transport.hostHelperHost, session: host.sessionName,
                        timeZone: timeZone, claudeLimits: claudeLimits,
                        codexLimits: codexLimits, agyLimits: agyLimits, forceRefresh: forceRefresh)
                }
            }
            if let host = self.tmuxHost(hostID) {
                return try await self.withTmuxConnection(host) { transport in
                    try await AgentUsageStore.reading(
                        overHelper: transport.hostHelperHost, tmuxSocket: host.tmuxSocketName,
                        tmuxPaths: host.storedTmuxPaths, timeZone: timeZone,
                        claudeLimits: claudeLimits, codexLimits: codexLimits, agyLimits: agyLimits,
                        forceRefresh: forceRefresh)
                }
            }
            if let host = self.rexHost(hostID) {
                return try await self.withRexHelperConnection(host) { helperHost, _, rexSocket in
                    try await AgentUsageStore.reading(
                        overHelper: helperHost, rexSocket: rexSocket,
                        timeZone: timeZone, claudeLimits: claudeLimits,
                        codexLimits: codexLimits, agyLimits: agyLimits, forceRefresh: forceRefresh)
                }
            }
            let generation =
                self.hostConnectionGenerations[hostID] ?? self.hostStates[hostID]?.projection.transportGeneration ?? 0
            let pluginKey = HostIntegrationReadCache.PluginKey(hostID: hostID, generation: generation)
            let (cachedPlugin, pluginEpoch) = await cache.resolvedPlugin(for: pluginKey)
            return try await self.withNotificationTransport(for: hostID) { transport in
                try await AgentUsageStore.reading(
                    over: transport, timeZone: timeZone, claudeLimits: claudeLimits,
                    codexLimits: codexLimits, agyLimits: agyLimits, forceRefresh: forceRefresh,
                    cachedPlugin: cachedPlugin,
                    onPluginResolved: { plugin in
                        await cache.storeResolvedPlugin(plugin, for: pluginKey, ifEpoch: pluginEpoch)
                    })
            }
        }
        let limitsReader = AgentUsageStore.LimitsReader(
            readSnapshot: { [weak self] in
                guard let self else { throw TransportError.cancelled }
                if let host = self.coreHost(hostID) {
                    return try await self.withCoreConnection(host) { transport in
                        try await AgentUsageStore.readLimitsSnapshot(
                            overHelper: transport.hostHelperHost,
                            files: HostHelperFiles(host: transport.hostHelperHost, session: host.sessionName),
                            hostID: hostID, cache: diskCache)
                    }
                }
                if let host = self.tmuxHost(hostID) {
                    return try await self.withTmuxConnection(host) { transport in
                        try await AgentUsageStore.readLimitsSnapshot(
                            overHelper: transport.hostHelperHost,
                            files: HostHelperFiles(
                                host: transport.hostHelperHost, tmuxSocket: host.tmuxSocketName,
                                tmuxPaths: host.storedTmuxPaths),
                            hostID: hostID, cache: diskCache)
                    }
                }
                if let host = self.rexHost(hostID) {
                    return try await self.withRexHelperConnection(host) { helperHost, _, rexSocket in
                        try await AgentUsageStore.readLimitsSnapshot(
                            overHelper: helperHost,
                            files: HostHelperFiles(host: helperHost, rexSocket: rexSocket),
                            hostID: hostID, cache: diskCache)
                    }
                }
                return try await self.withNotificationTransport(for: hostID) { transport in
                    try await AgentUsageStore.readLimitsSnapshot(
                        over: transport, hostID: hostID, cache: diskCache)
                }
            },
            readLimitsOnly: { [weak self] timeZone, claudeLimits, codexLimits, agyLimits, forceRefresh in
                guard let self else { throw TransportError.cancelled }
                if let host = self.coreHost(hostID) {
                    return try await self.withCoreConnection(host) { transport in
                        try await AgentUsageStore.readLimitsOnly(
                            overHelper: transport.hostHelperHost,
                            files: HostHelperFiles(host: transport.hostHelperHost, session: host.sessionName),
                            timeZone: timeZone, claudeLimits: claudeLimits,
                            codexLimits: codexLimits, agyLimits: agyLimits,
                            forceRefresh: forceRefresh, hostID: hostID, cache: diskCache)
                    }
                }
                if let host = self.tmuxHost(hostID) {
                    return try await self.withTmuxConnection(host) { transport in
                        try await AgentUsageStore.readLimitsOnly(
                            overHelper: transport.hostHelperHost,
                            files: HostHelperFiles(
                                host: transport.hostHelperHost, tmuxSocket: host.tmuxSocketName,
                                tmuxPaths: host.storedTmuxPaths),
                            timeZone: timeZone, claudeLimits: claudeLimits,
                            codexLimits: codexLimits, agyLimits: agyLimits,
                            forceRefresh: forceRefresh, hostID: hostID, cache: diskCache)
                    }
                }
                if let host = self.rexHost(hostID) {
                    return try await self.withRexHelperConnection(host) { helperHost, _, rexSocket in
                        try await AgentUsageStore.readLimitsOnly(
                            overHelper: helperHost,
                            files: HostHelperFiles(host: helperHost, rexSocket: rexSocket),
                            timeZone: timeZone, claudeLimits: claudeLimits,
                            codexLimits: codexLimits, agyLimits: agyLimits,
                            forceRefresh: forceRefresh, hostID: hostID, cache: diskCache)
                    }
                }
                let generation =
                    self.hostConnectionGenerations[hostID] ?? self.hostStates[hostID]?.projection.transportGeneration ?? 0
                let pluginKey = HostIntegrationReadCache.PluginKey(hostID: hostID, generation: generation)
                let (cachedPlugin, pluginEpoch) = await cache.resolvedPlugin(for: pluginKey)
                return try await self.withNotificationTransport(for: hostID) { transport in
                    try await AgentUsageStore.readLimitsOnly(
                        over: transport, timeZone: timeZone, claudeLimits: claudeLimits,
                        codexLimits: codexLimits, agyLimits: agyLimits, forceRefresh: forceRefresh,
                        hostID: hostID, cache: diskCache, cachedPlugin: cachedPlugin,
                        onPluginResolved: { plugin in
                            await cache.storeResolvedPlugin(plugin, for: pluginKey, ifEpoch: pluginEpoch)
                        })
                }
            },
            readFull: readFull,
            withSession: { body in
                await UsageConnectionSession.run(body)
            })
        let store = AgentUsageStore(
            hostID: hostID,
            reader: .init { timeZone, claudeLimits, codexLimits, agyLimits in
                try await readFull(timeZone, claudeLimits, codexLimits, agyLimits, false)
            },
            limits: usageSettings.choice(for: usageRecordIDs(sharingHostWith: hostID)).limits,
            diskCache: diskCache,
            limitsReader: limitsReader,
            freshnessTTL: AgentUsageStore.autoRefreshFreshnessTTL)
        store.onInvalidateCache = {
            Task { await cache.invalidate(hostID: hostID) }
        }
        store.onInvalidatePluginCache = {
            await cache.invalidatePlugin(for: hostID)
        }
        store.didChange = { [weak self] in self?.publishUsageWidgets() }
        agentUsageStores[hostID] = store
        return store
    }

    package func agentUsageStoreIfRead(for hostID: Host.ID) -> AgentUsageStore? {
        guard isUsageEnabled, usageSettings.choice(for: usageRecordIDs(sharingHostWith: hostID)).readsUsage else {
            return nil
        }
        return agentUsageStore(for: hostID)
    }

    package func usageChoice(for host: AgentUsageHost) -> AgentUsageHostChoice {
        usageSettings.choice(for: host.records.map(\.id))
    }

    package func setUsageChoice(_ choice: AgentUsageHostChoice, for host: AgentUsageHost) {
        let records = host.records.map(\.id)
        guard choice != usageSettings.choice(for: records) else { return }
        usageSettings.setChoice(choice, for: records)
        applyUsageChoice(choice, to: records)
        publishUsageWidgets()
        refreshStaleWidgetUsage()
        prewarmUsageLimits()
    }

    private func applyUsageChoice(_ choice: AgentUsageHostChoice, to records: [Host.ID]) {
        for id in records {
            if choice.readsUsage {
                agentUsageStores[id]?.limits = choice.limits
            } else {
                widgetUsageRefreshes.removeValue(forKey: id)?.task.cancel()
                limitsPrewarmTasks.removeValue(forKey: id)?.task.cancel()
                agentUsageStores.removeValue(forKey: id)?.invalidate()
            }
        }
    }

    private func applyUsageChoices() {
        for machine in HostMachine.grouped(catalog.filter(\.serverKind.hasHostIntegrations)) {
            let records = machine.members.map(\.id)
            applyUsageChoice(usageSettings.choice(for: records), to: records)
        }
    }

    private func usageRecordIDs(sharingHostWith id: Host.ID) -> [Host.ID] {
        HostMachine.grouped(catalog.filter(\.serverKind.hasHostIntegrations))
            .first { $0.members.contains { $0.id == id } }?.members.map(\.id) ?? [id]
    }

    package var usageHosts: [AgentUsageHost] {
        AgentUsageHost.grouped(catalog.filter(\.serverKind.hasHostIntegrations))
    }

    package var everyUsageHostIsOff: Bool {
        let hosts = usageHosts
        return !hosts.isEmpty && hosts.allSatisfy { !usageChoice(for: $0).readsUsage }
    }

    package func readsUsageOverHostHelper(_ host: AgentUsageHost) -> Bool {
        Self.readsUsageOverHostHelper(usageRecord(of: host))
    }

    package func claudeAccountsRequirement(for host: AgentUsageHost) -> String? {
        agentUsageStores[usageRecord(of: host).id]?.claudeAccountsRequirement
    }

    private static func readsUsageOverHostHelper(_ record: Host) -> Bool {
        record.serverKind == .herdrCore || record.serverKind == .tmux || record.serverKind == .rex
    }

    package func agentUsageEntries(for records: [Host]) -> [AgentUsageHostEntry] {
        AgentUsageHost.grouped(records).filter { usageChoice(for: $0).readsUsage }.map { host in
            let record = usageRecord(of: host)
            let store = agentUsageStore(for: record.id)
            return AgentUsageHostEntry(
                id: host.id, name: host.name, store: store,
                isConnected: usageHasConnection(record, state: store.state),
                readsOverHostHelper: Self.readsUsageOverHostHelper(record),
                recordID: record.id,
                servers: host.records.map { .init(id: $0.id, store: agentUsageStore(for: $0.id)) })
        }
    }

    package func usageRecord(of host: AgentUsageHost) -> Host {
        let chosen = AgentUsageHost.chosen(among: host.records.map { record in
            let state = agentUsageStores[record.id]?.state ?? .idle
            return (state, usageHasConnection(record, state: state))
        })
        return host.records[chosen]
    }

    private func usageHasConnection(_ host: Host, state: AgentUsageStore.State) -> Bool {
        if hostStatuses[host.id] == .connected { return true }
        return (host.serverKind == .herdrCore || host.serverKind == .tmux || host.serverKind == .rex) && !state.couldNotReachHost
    }

    package func hostAccountsStore(for hostID: Host.ID) -> HostAccountsStore {
        if let store = hostAccountsStores[hostID] { return store }
        let store = HostAccountsStore(
            hostID: hostID,
            onHost: { [weak self] operation in
                guard let self else { throw TransportError.cancelled }
                try await self.withUsageHost(for: hostID, operation)
            },
            fileGate: usageAccountFileGate,
            usage: { [weak self] in self?.agentUsageStoreIfRead(for: hostID) })
        hostAccountsStores[hostID] = store
        return store
    }

    package func accountVariable(for kind: SupportedAgentKind, on hostID: Host.ID) async throws -> String? {
        if hostStates[hostID]?.projection is RexConsoleProjection, isNativeWindows(hostID) {
            return kind.configDirectoryVariable
        }
        let store = hostAccountsStore(for: hostID)
        try await store.load()
        return store.variable(for: kind)
    }

    /// One Account a Launch Preset can name: its folder with `~` for the
    /// home, so one preset serves every Host that keeps it there.
    package struct PresetAccountChoice: Hashable, Identifiable {
        package let name: String
        package let directory: String
        package let hostName: String
        package var id: String { directory }

        package init(
            name: String,
            directory: String,
            hostName: String
        ) {
            self.name = name
            self.directory = directory
            self.hostName = hostName
        }
    }

    /// Loads every Host's Accounts, for a preset's Account picker.
    package func loadAllHostAccounts() async {
        for host in catalog { try? await hostAccountsStore(for: host.id).load() }
    }

    /// The Accounts of `kind` the Hosts loaded so far keep, each folder once.
    package func presetAccountChoices(for kind: SupportedAgentKind) -> [PresetAccountChoice] {
        var choices: [PresetAccountChoice] = []
        for host in catalog {
            guard let store = hostAccountsStores[host.id] else { continue }
            for account in store.file.accounts(for: kind) {
                let directory = AccountsListing.displayDirectory(account.directory, home: store.hostHome)
                guard !choices.contains(where: { $0.directory == directory }) else { continue }
                choices.append(.init(name: account.name, directory: directory, hostName: host.displayName))
            }
        }
        return choices
    }

    /// Whether Usage is on: its tab, its Host section, and its reads.
    package var isUsageEnabled: Bool { usageSettings.isEnabled }

    /// Turning Usage off ends its reads and forgets its figures, here and in
    /// the widgets. Each Host's Usage choices stay for when it returns, and
    /// the widgets read again then if any is installed.
    package func setUsageEnabled(_ enabled: Bool) {
        guard enabled != isUsageEnabled else { return }
        usageSettings.setEnabled(enabled)
        if !enabled {
            for refresh in widgetUsageRefreshes.values { refresh.task.cancel() }
            widgetUsageRefreshes.removeAll()
            for prewarm in limitsPrewarmTasks.values { prewarm.task.cancel() }
            limitsPrewarmTasks.removeAll()
            for store in agentUsageStores.values { store.invalidate() }
            agentUsageStores.removeAll()
        }
        publishUsageWidgets()
        refreshStaleWidgetUsage()
        prewarmUsageLimits()
    }

    package var isGitHubEnabled: Bool { gitHub.settings.isEnabled }

    /// Turning GitHub off stops its reads and removes every list, here and
    /// on the device; the chosen Host stays for when it returns.
    package func setGitHubEnabled(_ enabled: Bool) {
        guard enabled != isGitHubEnabled else { return }
        gitHub.settings.setEnabled(enabled)
        if !enabled {
            gitHub.reset()
            gitHubDesktopRoutes.removeAll()
        }
    }

    /// Hands every catalog Host's current Usage reading to the widgets, each
    /// Host once through the Server it is read through now.
    private func publishUsageWidgets() {
        guard let usageWidgets else { return }
        guard isUsageEnabled else {
            usageWidgets.publishUsageOff(hosts: usageCatalog)
            return
        }
        usageWidgets.publish(AgentUsageHost.grouped(usageCatalog).map { host in
            let record = usageRecord(of: host)
            let store = agentUsageStores[record.id]
            let state = store?.state ?? .idle
            return AgentUsageWidgetReading(
                id: host.id, name: host.name, state: state, readAt: store?.readAt,
                isConnected: usageHasConnection(record, state: state),
                keepsLastAnswerUntilRead: record.serverKind == .herdrCore || record.serverKind == .tmux || record.serverKind == .rex)
        })
    }

    private var usageCatalog: [Host] {
        HostMachine.grouped(catalog.filter(\.serverKind.hasHostIntegrations)).flatMap { machine in
            usageSettings.choice(for: machine.members.map(\.id)).readsUsage ? machine.members : []
        }
    }

    private func canReadUsageForWidgets(_ id: Host.ID) -> Bool {
        PerfTrace.count("console.widget-status-map")
        return canReadUsageForWidgets(id, status: hostStatuses[id])
    }

    private func canReadUsageForWidgets(_ id: Host.ID, status: EventsSessionStatus?) -> Bool {
        switch status {
        case .connected:
            true
        case .reconnecting(_, _, .herdrCoreNotRunning), .failed(.hostFeatureUnavailable):
            coreHost(id) != nil
        case .reconnecting(_, _, .tmuxServerNotRunning):
            tmuxHost(id) != nil
        case .reconnecting(_, _, .rexServerNotRunning):
            rexHost(id) != nil
        default:
            false
        }
    }

    private func isWidgetUsageStale(for hostID: AgentUsageHost.ID) -> Bool {
        guard let usageWidgets,
            let group = AgentUsageHost.grouped(usageCatalog).first(where: { $0.id == hostID })
        else { return false }
        let readAt = group.records.compactMap { agentUsageStores[$0.id]?.figuresReadAt }.max()
        return usageWidgets.isStale(hostID, readAt: readAt)
    }

    private func refreshStaleWidgetUsage() {
        guard let usageWidgets, isActive, isUsageEnabled else { return }
        let staleGroups = AgentUsageHost.grouped(usageCatalog).compactMap { host -> (hostID: AgentUsageHost.ID, records: [Host.ID])? in
            let readAt = host.records.compactMap { agentUsageStores[$0.id]?.figuresReadAt }.max()
            guard usageWidgets.isStale(host.id, readAt: readAt) else { return nil }
            let records = host.records.map(\.id).filter { id in
                canReadUsageForWidgets(id) && widgetUsageRefreshes[id] == nil
                    && agentUsageStores[id]?.isLoading != true
            }
            return records.isEmpty ? nil : (host.id, records)
        }
        for group in staleGroups {
            for id in group.records {
                let refresh = UUID()
                let task = Task { [weak self] in
                    defer {
                        if self?.widgetUsageRefreshes[id]?.id == refresh { self?.widgetUsageRefreshes[id] = nil }
                    }
                    guard await usageWidgets.widgetsInstalled(), !Task.isCancelled, let self,
                        canReadUsageForWidgets(id),
                        isWidgetUsageStale(for: group.hostID)
                    else { return }
                    await yieldToForegroundChatLoad(on: id)
                    await yieldToActiveAgentListScroll()
                    try? await Task.sleep(for: Self.widgetUsageGraceDelay)
                    await yieldToActiveAgentListScroll()
                    guard !Task.isCancelled, isActive, canReadUsageForWidgets(id),
                        isWidgetUsageStale(for: group.hostID)
                    else { return }
                    await agentUsageStore(for: id).refresh()
                }
                widgetUsageRefreshes[id] = (refresh, task)
            }
        }
    }

    private func prewarmUsageLimits() {
        guard isActive, isUsageEnabled else { return }
        for host in AgentUsageHost.grouped(usageCatalog) {
            let record = usageRecord(of: host)
            let id = record.id
            guard hostStatuses[id] == .connected,
                limitsPrewarmTasks[id] == nil,
                agentUsageStores[id]?.isLoading != true
            else { continue }
            let token = UUID()
            let task = Task { [weak self] in
                defer {
                    if self?.limitsPrewarmTasks[id]?.id == token { self?.limitsPrewarmTasks[id] = nil }
                }
                guard let self, !Task.isCancelled else { return }
                await self.yieldToForegroundChatLoad(on: id)
                await self.yieldToActiveAgentListScroll()
                try? await Task.sleep(for: Self.limitsPrewarmGraceDelay)
                await self.yieldToActiveAgentListScroll()
                guard !Task.isCancelled, self.isActive, self.isUsageEnabled,
                    self.hostStatuses[id] == .connected
                else { return }
                await self.agentUsageStore(for: id).prewarmLimits()
            }
            limitsPrewarmTasks[id] = (token, task)
        }
    }

    /// Settings' plugin requirement notes: each Host's plugin, read on its
    /// current connection.
    package func refreshPluginStatuses(for hostIDs: [Host.ID]) async {
        await pluginStatuses.refresh(hostIDs, transports: self)
        for id in hostIDs {
            if let status = pluginStatuses.status(for: id) {
                await notePluginStatusNow(status, for: id)
            }
        }
    }

    /// Settings' Sync from plugin: one Host's layout file, on its current
    /// connection. nil means the Host has no connection to read from.
    package func refreshSidebarLayout(for hostID: Host.ID) async -> HerdrSidebarSnapshotStore.HostState? {
        await sidebarSnapshots.refresh(hostID, transports: self) { [weak self] in
            self?.rebuildAgentOrder()
        }
    }

    /// Antigravity CLI and Claude Code report `Idle` or `Done` once a
    /// foreground turn finishes, even while their Subagents, Workflows,
    /// Swarm task workers, background commands, or Monitors keep running.
    /// Present the Agent as `Working` across Console and Composer surfaces
    /// while a live connected transcript confirms running, non-stale
    /// Background Work.
    private func applyingBackgroundWork(to row: ConsoleAgent) -> ConsoleAgent {
        guard let program = ChatProgram(rawValue: row.agent.kind),
            program.promotesBackgroundWorkToWorking,
            row.agent.status == .idle || row.agent.status == .done,
            hostStatuses[row.hostID] == .connected,
            !hostsAwaitingSnapshot.contains(row.hostID),
            let store = chatStores[row.id],
            store.program == program,
            store.hasRunningBackgroundWork,
            store.agent.terminalID == row.agent.terminalID,
            store.agent.workspaceID == row.agent.workspaceID,
            store.agent.tabID == row.agent.tabID,
            store.agent.paneID == row.agent.paneID
        else {
            return row
        }
        var copy = row
        copy.agent.status = .working
        return copy
    }

    private func catalogServerOrder() -> [Host.ID: Int] {
        Dictionary(catalog.enumerated().map { ($0.element.id, $0.offset) }) { first, _ in first }
    }

    private func rebuildAgentOrder(deferListPublicationIfScrolling: Bool = false) {
        if deferListPublicationIfScrolling, isAgentListScrollActive {
            hasDeferredAgentOrderRebuild = true
            return
        }
        if !isRebuilding, rebuildCoalesceTask != nil || hasDeferredRebuild {
            rebuildFromScheduled(deferListPublicationIfScrolling: deferListPublicationIfScrolling)
            return
        }
        hasDeferredAgentOrderRebuild = false
        let span = PerfTrace.begin("console.rebuild.order")
        defer { PerfTrace.end(span) }
        let rawUnsorted = hostStates.values.map(\.projection).flatMap { $0.agentsByPane.values }
            .map { applyingBackgroundWork(to: applyingClientTitles(to: $0)) }
        reconcileDeferredCloses(against: rawUnsorted)
        let hiddenDeferred = deferredCloseHiddenIDs
        let unsorted = hiddenDeferred.isEmpty ? rawUnsorted : rawUnsorted.filter { !hiddenDeferred.contains($0.id) }
        let serverOrder = catalogServerOrder()
        let pinRanks = Dictionary(uniqueKeysWithValues: unsorted.compactMap { agent in
            pins.pinRank(hostID: agent.hostID, paneID: agent.agent.paneID)
                .map { (agent.id, $0) }
        })
        let nextAgents = unsorted.consoleSorted(serverOrder: serverOrder) { pinRanks[$0.id] }
        if agents != nextAgents { agents = nextAgents }
        let listed = Set(unsorted.map(\.id))
        if listedAgentIDs != listed { listedAgentIDs = listed }
        closingAgentIDs.formIntersection(Set(rawUnsorted.map(\.id)))
        reconcileRecoveryGrace(liveAgents: nextAgents)
        reconcileInitialConnectGrace()
        rebuildChatDisplayAgents(deferIfScrolling: deferListPublicationIfScrolling)
    }

    private func rebuildCapabilities() {
        var next: [Host.ID: HostCapabilities?] = [:]
        next.reserveCapacity(catalog.count)
        var beganReading: Set<Host.ID> = []
        for host in catalog {
            let state = hostStates[host.id]
            let offers = HostCapabilities(
                serverKind: host.serverKind,
                platform: state?.platform,
                desktopAppNaming: state?.desktopAppNaming,
                coreKernel: state?.coreKernel,
                coreLinuxChatPrograms: coreLinuxChatPrograms,
                coreMacOSChatPrograms: coreMacOSChatPrograms,
                coreWindowsChatPrograms: coreWindowsChatPrograms,
                isLocatingCore: state?.status == .connecting,
                rexAcceptsCommand: (state?.projection as? RexConsoleProjection)?.acceptsAgentCommand == true,
                rexAPIRevision: (state?.projection as? RexConsoleProjection)?.apiRevision)
            next[host.id] = offers
            if offers.rowsReadChanges && state?.capabilities?.rowsReadChanges == false {
                beganReading.insert(host.id)
            }
        }
        if updateHostFacet(\.capabilities, notifying: \.hostCapabilities, from: next, defaultValue: nil) {
            gitHub.refreshHosts()
            if !beganReading.isEmpty {
                rowChanges.readsBegan(for: agents.filter { beganReading.contains($0.hostID) })
            }
        }
    }

    private func rebuildHostIssues() {
        let awaiting = hostsAwaitingAgentSnapshot
        let next = PerfTrace.span("console.host-issues") {
            catalog.compactMap { host in
                ConsoleHostStatusPresentation(
                    host: host,
                    status: hostStatuses[host.id],
                    standingFailure: hostStandingFailures[host.id],
                    isAwaitingSnapshot: awaiting.contains(host.id),
                    syncError: hostSyncErrors[host.id])
            }
        }
        if hostIssues != next {
            hostIssues = next
        }
        let nextMachines = perHostIssues(for: catalog)
        if machineIssues != nextMachines {
            machineIssues = nextMachines
        }
    }

    /// One condition for each Host among `hosts`, reusing `machineIssues`
    /// when `hosts` matches the synced `catalog`.
    package func machineIssues(for hosts: [Host]) -> [ConsoleHostStatusPresentation] {
        hosts == catalog ? machineIssues : perHostIssues(for: hosts)
    }

    private func perHostIssues(for hosts: [Host]) -> [ConsoleHostStatusPresentation] {
        let awaiting = hostsAwaitingAgentSnapshot
        return PerfTrace.span("console.machine-issues") {
            ConsoleHostStatusPresentation.perHost(
                hosts, statuses: hostStatuses, standingFailures: hostStandingFailures,
                awaitingSnapshot: awaiting, syncErrors: hostSyncErrors)
        }
    }

    /// Actionable status presentations for `hosts`, reusing `hostIssues` when
    /// `hosts` matches the synced `catalog`.
    package func hostIssues(for hosts: [Host]) -> [ConsoleHostStatusPresentation] {
        if hosts == catalog {
            return hostIssues
        }
        let awaiting = hostsAwaitingAgentSnapshot
        return PerfTrace.span("console.host-issues") {
            hosts.compactMap { host in
                ConsoleHostStatusPresentation(
                    host: host,
                    status: hostStatuses[host.id],
                    standingFailure: hostStandingFailures[host.id],
                    isAwaitingSnapshot: awaiting.contains(host.id),
                    syncError: hostSyncErrors[host.id])
            }
        }
    }

    private func clearRecoveryGrace(for hostID: Host.ID) {
        recoveryGraceTasks.removeValue(forKey: hostID)?.cancel()
        recoveryGraceExpiredHosts.remove(hostID)
        initialConnectGraceTasks.removeValue(forKey: hostID)?.cancel()
        initialConnectGraceExpiredHosts.remove(hostID)
        retainedLiveAgentsByHost.removeValue(forKey: hostID)
        _ = updateHostField(\.isInRecoveryGrace, for: hostID, to: false, notifying: \.recoveryGraceHostIDs)
    }

    private func pauseRecoveryGraceForSuspend() {
        for task in recoveryGraceTasks.values {
            task.cancel()
        }
        recoveryGraceTasks.removeAll()
        for id in recoveryGraceExpiredHosts {
            retainedLiveAgentsByHost.removeValue(forKey: id)
            initialConnectGraceExpiredHosts.insert(id)
        }
        recoveryGraceExpiredHosts.removeAll()
        for task in initialConnectGraceTasks.values {
            task.cancel()
        }
        initialConnectGraceTasks.removeAll()
    }

    private func isRecoveringHost(_ projection: any ConsoleHostProjection) -> Bool {
        let hostID = projection.host.id
        switch hostStatuses[hostID] ?? projection.status {
        case .reconnecting, .connecting:
            return true
        case .connected:
            return projection.isAwaitingSnapshot || !projection.panesAwaitingForeground.isEmpty
        case .suspended:
            return !isActive || networkPausedHostIDs.contains(hostID) || foregroundResumingHostIDs.contains(hostID)
        case .failed, .ended, nil:
            return false
        }
    }

    private func isWithinRecoveryGrace(for hostID: Host.ID) -> Bool {
        guard let projection = hostStates[hostID]?.projection,
            isRecoveringHost(projection),
            !recoveryGraceExpiredHosts.contains(hostID),
            let retained = retainedLiveAgentsByHost[hostID],
            !retained.isEmpty
        else { return false }
        return true
    }

    private func reconcileRecoveryGrace(liveAgents: [ConsoleAgent]) {
        let liveByHost = Dictionary(grouping: liveAgents, by: \.hostID)
        var nextGraceHosts: Set<Host.ID> = []
        for projection in hostStates.values.map(\.projection) {
            let hostID = projection.host.id
            if projection.status == .connected
                && !projection.isAwaitingSnapshot
                && projection.panesAwaitingForeground.isEmpty
            {
                recoveryGraceTasks.removeValue(forKey: hostID)?.cancel()
                recoveryGraceExpiredHosts.remove(hostID)
                if let rows = liveByHost[hostID], !rows.isEmpty {
                    retainedLiveAgentsByHost[hostID] = rows
                } else {
                    retainedLiveAgentsByHost.removeValue(forKey: hostID)
                }
            } else if isRecoveringHost(projection),
                let retained = retainedLiveAgentsByHost[hostID],
                !retained.isEmpty
            {
                if projection.lastKnownAgentsByPane.isEmpty {
                    recoveryGraceTasks.removeValue(forKey: hostID)?.cancel()
                    recoveryGraceExpiredHosts.remove(hostID)
                    retainedLiveAgentsByHost.removeValue(forKey: hostID)
                    continue
                }
                if !recoveryGraceExpiredHosts.contains(hostID) {
                    if !isActive {
                        recoveryGraceTasks.removeValue(forKey: hostID)?.cancel()
                        nextGraceHosts.insert(hostID)
                    } else if weakNetworkGracePeriod <= .zero {
                        recoveryGraceExpiredHosts.insert(hostID)
                    } else {
                        nextGraceHosts.insert(hostID)
                        if recoveryGraceTasks[hostID] == nil {
                            let delay = weakNetworkGracePeriod
                            recoveryGraceTasks[hostID] = Task { [weak self] in
                                try? await Task.sleep(for: delay)
                                guard !Task.isCancelled, let self else { return }
                                self.recoveryGraceTasks[hostID] = nil
                                self.recoveryGraceExpiredHosts.insert(hostID)
                                self.rebuildAgentOrder(deferListPublicationIfScrolling: true)
                            }
                        }
                    }
                }
            } else {
                recoveryGraceTasks.removeValue(forKey: hostID)?.cancel()
                recoveryGraceExpiredHosts.remove(hostID)
                retainedLiveAgentsByHost.removeValue(forKey: hostID)
            }
        }
        _ = updateHostBoolFacet(\.isInRecoveryGrace, notifying: \.recoveryGraceHostIDs, from: nextGraceHosts)
    }

    private func reconcileInitialConnectGrace() {
        for projection in hostStates.values.map(\.projection) {
            let hostID = projection.host.id
            let status = hostStatuses[hostID] ?? projection.status
            if status == .connected {
                initialConnectGraceTasks.removeValue(forKey: hostID)?.cancel()
                if !projection.isAwaitingSnapshot && projection.panesAwaitingForeground.isEmpty {
                    initialConnectGraceExpiredHosts.remove(hostID)
                } else if recoveryGraceExpiredHosts.contains(hostID) {
                    initialConnectGraceExpiredHosts.insert(hostID)
                }
            } else if isWithinRecoveryGrace(for: hostID) {
                initialConnectGraceTasks.removeValue(forKey: hostID)?.cancel()
            } else if status == .connecting,
                hostStandingFailures[hostID] == nil,
                !recoveryGraceExpiredHosts.contains(hostID)
            {
                if !initialConnectGraceExpiredHosts.contains(hostID) {
                    if !isActive {
                        initialConnectGraceTasks.removeValue(forKey: hostID)?.cancel()
                    } else if initialConnectGracePeriod <= .zero {
                        initialConnectGraceExpiredHosts.insert(hostID)
                    } else if initialConnectGraceTasks[hostID] == nil {
                        let delay = initialConnectGracePeriod
                        initialConnectGraceTasks[hostID] = Task { [weak self] in
                            try? await Task.sleep(for: delay)
                            guard !Task.isCancelled, let self else { return }
                            self.initialConnectGraceTasks[hostID] = nil
                            self.initialConnectGraceExpiredHosts.insert(hostID)
                            self.rebuildAgentOrder(deferListPublicationIfScrolling: true)
                        }
                    }
                }
            } else {
                initialConnectGraceTasks.removeValue(forKey: hostID)?.cancel()
                if let status {
                    let isPaused = status == .suspended
                        && (!isActive || networkPausedHostIDs.contains(hostID)
                            || foregroundResumingHostIDs.contains(hostID))
                    if !isPaused {
                        initialConnectGraceExpiredHosts.insert(hostID)
                    }
                }
            }
        }
    }

    private func isAwaitingAgentForegrounds(for projection: any ConsoleHostProjection) -> Bool {
        projection.status == .connected
            && !projection.isAwaitingSnapshot
            && !projection.panesAwaitingForeground.isEmpty
    }

    private func isConnectedAwaitingInventory(_ projection: any ConsoleHostProjection) -> Bool {
        (hostStatuses[projection.host.id] ?? projection.status) == .connected
            && (projection.isAwaitingSnapshot || !projection.panesAwaitingForeground.isEmpty)
    }

    private func isAnchoredSavedHost(_ projection: any ConsoleHostProjection) -> Bool {
        let hostID = projection.host.id
        if isConnectedAwaitingInventory(projection) {
            return !initialConnectGraceExpiredHosts.contains(hostID)
                && !recoveryGraceExpiredHosts.contains(hostID)
        }
        guard (hostStatuses[hostID] ?? projection.status) == .connecting,
            hostStandingFailures[hostID] == nil,
            !initialConnectGraceExpiredHosts.contains(hostID),
            !recoveryGraceExpiredHosts.contains(hostID)
        else { return false }
        return true
    }
    private func showsSavedChats(for projection: any ConsoleHostProjection) -> Bool {
        let awaitingSnapshot = projection.status != .connected || projection.isAwaitingSnapshot
        let awaitingForegrounds = isAwaitingAgentForegrounds(for: projection)
        guard awaitingSnapshot || awaitingForegrounds else { return false }
        guard !recoveryGraceHostIDs.contains(projection.host.id) else { return false }
        let host = projection.host
        if awaitingForegrounds {
            return cachedChats.containsAnyAgent(withPaneIDs: projection.panesAwaitingForeground, on: host)
        }
        return capabilities(for: host.id).chat || cachedChats.hasAgents(on: host)
    }

    private func rebuildChatDisplayAgents(deferIfScrolling: Bool = false) {
        if deferIfScrolling, isAgentListScrollActive {
            hasDeferredAgentListPublication = true
            return
        }
        hasDeferredAgentListPublication = false
        let span = PerfTrace.begin("console.chat-display-agents")
        defer { PerfTrace.end(span) }
        let live = listedAgentIDs
        let hiddenDeferred = deferredCloseHiddenIDs
        var inGraceAgents: [ConsoleAgent] = []
        var recoveringSavedPairs: [(agent: ConsoleAgent, readiness: HostReadiness)] = []
        var offlineSavedPairs: [(agent: ConsoleAgent, readiness: HostReadiness)] = []
        var savedSortBuckets: [ConsoleAgent.ID: Int] = [:]
        for projection in hostStates.values.map(\.projection) {
            let hostID = projection.host.id
            if isWithinRecoveryGrace(for: hostID), let retained = retainedLiveAgentsByHost[hostID] {
                for row in retained where !live.contains(row.id) && !hiddenDeferred.contains(row.id) {
                    inGraceAgents.append(applyingClientTitles(to: row))
                }
                continue
            }
            guard showsSavedChats(for: projection) else { continue }
            let awaitingOnly = isAwaitingAgentForegrounds(for: projection)
            let awaitingPanes = projection.panesAwaitingForeground
            let saved = cachedChats.agents(on: projection.host)
                .filter { entry in
                    !live.contains(entry.id)
                        && !hiddenDeferred.contains(entry.id)
                        && (!awaitingOnly || awaitingPanes.contains(entry.agent.paneID))
                }
                .map { pendingTitleRenames.applying(to: $0) }
            guard !saved.isEmpty else { continue }
            for (agentID, bucket) in cachedChats.sortBuckets(on: projection.host) {
                savedSortBuckets[agentID] = bucket
            }
            let hostReadiness = readiness(of: projection.host)
            if isAnchoredSavedHost(projection),
                let retained = retainedLiveAgentsByHost[hostID],
                !retained.isEmpty
            {
                let retainedStatusByID = Dictionary(uniqueKeysWithValues: retained.map { ($0.id, $0.agent.status) })
                let preserved = saved.map { entry -> ConsoleAgent in
                    guard let status = retainedStatusByID[entry.id] else { return entry }
                    var copy = entry
                    copy.agent.status = status
                    return copy
                }
                recoveringSavedPairs.append(contentsOf: preserved.map { ($0, hostReadiness) })
            } else if isAnchoredSavedHost(projection) {
                recoveringSavedPairs.append(contentsOf: saved.map { ($0, hostReadiness) })
            } else {
                offlineSavedPairs.append(contentsOf: saved.map { ($0, hostReadiness) })
            }
        }
        let allSavedPairs = recoveringSavedPairs + offlineSavedPairs
        let nextDisplay: [ConsoleAgent]
        let nextSavedEntries: [ConsoleAgent.ID: HostReadiness]
        let nextOfflineSavedIDs: Set<ConsoleAgent.ID>
        if inGraceAgents.isEmpty && allSavedPairs.isEmpty {
            nextDisplay = agents
            nextSavedEntries = [:]
            nextOfflineSavedIDs = []
        } else {
            let serverOrder = catalogServerOrder()
            let anchoredUnsorted = agents + inGraceAgents + recoveringSavedPairs.map(\.agent)
            let anchored = Self.sortConsoleAgents(
                anchoredUnsorted,
                serverOrder: serverOrder,
                sortBucket: { agent in
                    if agent.agent.status != .unknown { return agent.agent.status.consoleSortBucket }
                    return savedSortBuckets[agent.id] ?? agent.agent.status.consoleSortBucket
                }
            ) { [pins] in
                pins.pinRank(hostID: $0.id.hostID, paneID: $0.id.paneID)
            }
            let offline = Self.sortConsoleAgents(
                offlineSavedPairs.map(\.agent),
                serverOrder: serverOrder,
                sortBucket: { agent in
                    savedSortBuckets[agent.id] ?? agent.agent.status.consoleSortBucket
                }
            ) { [pins] in
                pins.pinRank(hostID: $0.id.hostID, paneID: $0.id.paneID)
            }
            nextDisplay = anchored + offline
            nextSavedEntries = Dictionary(allSavedPairs.map { ($0.agent.id, $0.readiness) }) {
                first, _ in first
            }
            nextOfflineSavedIDs = Set(offlineSavedPairs.map(\.agent.id))
        }
        if chatDisplayAgents != nextDisplay {
            chatDisplayAgents = nextDisplay
            chatDisplayAgentsRevision &+= 1
        }
        if savedChatEntries != nextSavedEntries { savedChatEntries = nextSavedEntries }
        if offlineSavedAgentIDs != nextOfflineSavedIDs { offlineSavedAgentIDs = nextOfflineSavedIDs }
        var nextStructures: [Host.ID: [ChatCachedWorkspace]?] = [:]
        for projection in hostStates.values.map(\.projection)
        where showsSavedChats(for: projection) || projection.isAwaitingCheckouts {
            let structure = cachedChats.structure(on: projection.host)
            if !structure.isEmpty { nextStructures[projection.host.id] = structure }
        }
        if updateHostFacet(
            \.savedWorkspaceStructure, notifying: \.savedWorkspaceStructures,
            from: nextStructures, defaultValue: nil)
        {
            savedWorkspaceStructuresRevision &+= 1
        }
    }

    private static func sortConsoleAgents(
        _ list: [ConsoleAgent],
        serverOrder: [Host.ID: Int],
        sortBucket: (ConsoleAgent) -> Int,
        pinRank: (ConsoleAgent) -> Int?
    ) -> [ConsoleAgent] {
        list.sorted { lhs, rhs in
            let lhsRank = pinRank(lhs)
            let rhsRank = pinRank(rhs)
            switch (lhsRank, rhsRank) {
            case (let lhsRank?, let rhsRank?):
                if lhsRank != rhsRank { return lhsRank < rhsRank }
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                break
            }
            let lhsBucket = sortBucket(lhs)
            let rhsBucket = sortBucket(rhs)
            if lhsBucket != rhsBucket { return lhsBucket < rhsBucket }
            if lhs.hostName != rhs.hostName { return lhs.hostName < rhs.hostName }
            if lhs.hostID != rhs.hostID {
                let lhsServer = serverOrder[lhs.hostID] ?? Int.max
                let rhsServer = serverOrder[rhs.hostID] ?? Int.max
                if lhsServer != rhsServer { return lhsServer < rhsServer }
                return lhs.hostID.uuidString < rhs.hostID.uuidString
            }
            let lhsOrder = lhs.snapshotOrder ?? Int.max
            let rhsOrder = rhs.snapshotOrder ?? Int.max
            if lhsOrder != rhsOrder { return lhsOrder < rhsOrder }
            let lhsWorkspace = lhs.workspaceLabel ?? ""
            let rhsWorkspace = rhs.workspaceLabel ?? ""
            if lhsWorkspace != rhsWorkspace { return lhsWorkspace < rhsWorkspace }
            return lhs.agent.paneID < rhs.agent.paneID
        }
    }

    /// What a detail column shows for this selection: an Agent on the list, the
    /// Agent as last listed while its Host recovers, a saved Chat, or a departed
    /// Agent, which no list shows. A selected terminal stays mounted through
    /// automatic recovery, without stale metadata reading as live inventory on
    /// other surfaces.
    package func detailAgent(for id: ConsoleAgent.ID) -> ConsoleAgent? {
        if let live = agents.first(where: { $0.id == id }) { return live }
        if let projection = hostStates[id.hostID]?.projection {
            let isRecovering: Bool
            switch hostStatuses[id.hostID] {
            // Leaving past the grace period tears the terminal down, not the
            // screen: the detail acquires a new one when the app is active.
            case .connecting, .reconnecting, .suspended:
                isRecovering = true
            case .connected:
                isRecovering = hostsAwaitingSnapshot.contains(id.hostID)
            default:
                isRecovering = false
            }
            if isRecovering, let previous = projection.lastKnownAgentsByPane[id.paneID] {
                return applyingClientTitles(to: previous)
            }
        }
        if let shown = chatDisplayAgents.first(where: { $0.id == id }) ?? departedAgents.first(where: { $0.id == id }) {
            return shown
        }
        guard panesAwaitingForeground.contains(id), let projection = hostStates[id.hostID]?.projection else { return nil }
        return cachedChats.agent(for: id, on: projection.host).map { pendingTitleRenames.applying(to: $0) }
    }

    package func hostName(for hostID: Host.ID) -> String? {
        catalogHost(hostID)?.displayName
    }

    /// Returns the Host's assigned SSH Certificate Profile ID, or `nil` for standard Device Key / other auth.
    package func certificateProfileID(for hostID: Host.ID) -> String? {
        guard let host = catalogHost(hostID), host.authMethod == .deviceKey else { return nil }
        return host.certificateProfileID
    }

    package func isRestoringSavedChats(on hostID: Host.ID) -> Bool {
        cachedChats.restoringHosts.contains(hostID)
    }

    /// What became of an Agent a detail stays open on, for its Chat to say. Nil
    /// while the Agent is there.
    package func chatDeparture(of id: ConsoleAgent.ID) -> ChatAgentDeparture? {
        guard departedAgents.contains(where: { $0.id == id }) else { return nil }
        // The Console hides a finished Terminal.
        guard let terminal = terminals.first(where: { $0.hostID == id.hostID && $0.paneID == id.paneID }) else {
            return .ended
        }
        return terminal.isRestarting ? .restarting : .shell
    }

    package func isHostReadyForInput(_ hostID: Host.ID) -> Bool {
        hostStatuses[hostID] == .connected && !hostsCheckingConnection.contains(hostID)
            && !hostsAwaitingFreshSnapshot.contains(hostID)
    }

    /// Replaces a detail's title while its Host is not ready for input.
    package func connectionRecoveryTitle(for hostID: Host.ID) -> String? {
        if hostsCheckingConnection.contains(hostID) { return String(localized: "Connection slow…") }
        switch hostStatuses[hostID] {
        case .connecting, .reconnecting:
            return String(localized: "Reconnecting…")
        case .connected where hostsAwaitingFreshSnapshot.contains(hostID):
            return String(localized: "Updating session…")
        default:
            return nil
        }
    }

    package func isSavedChat(_ id: ConsoleAgent.ID) -> Bool {
        guard !listedAgentIDs.contains(id),
            let projection = hostStates[id.hostID]?.projection,
            showsSavedChats(for: projection)
        else { return false }
        if isAwaitingAgentForegrounds(for: projection),
            !projection.panesAwaitingForeground.contains(id.paneID)
        {
            return false
        }
        return cachedChats.containsAgent(id, on: projection.host)
    }

    /// The branch the latest Changes read of the Host's checkout at `path`
    /// found, saved with the Workspace structure, so a card titles the
    /// checkout as it last did until a read of this launch lands.
    package func savedBranch(on hostID: Host.ID, atCheckoutPath path: String?) -> CheckoutHead.Branch? {
        guard let path, let host = hostStates[hostID]?.projection.host else { return nil }
        return cachedChats.structure(on: host).first { $0.checkout.checkoutPath == path }?.branch
    }

    private func readiness(of host: Host) -> HostReadiness {
        let isAwaitingSnapshot = hostsAwaitingAgentSnapshot.contains(host.id)
        let issue = ConsoleHostStatusPresentation(
            host: host, status: hostStatuses[host.id],
            standingFailure: hostStandingFailures[host.id],
            isAwaitingSnapshot: isAwaitingSnapshot, syncError: hostSyncErrors[host.id])
        return ConsoleHostSectionHeaderPresentation.readiness(
            connectionStatus: hostStatuses[host.id], isAwaitingSnapshot: isAwaitingSnapshot,
            statusSeverity: issue?.severity, isEmpty: false, inventoryNoun: "Agents")
    }

    /// A window closed, or the system disconnected it. What it shows still
    /// reads as selected, so its screens never let go of a core Terminal on
    /// their own, and one that did not would stay a viewer the Terminal sizes
    /// to. A Herdr TUI Host keeps its window rules, which go through
    /// `HostTerminalOwnership`.
    package func sceneDidEnd(_ sceneID: UUID) {
        endedScenes.insert(sceneID)
        for (viewer, shown) in agentViewers where shown.scene == sceneID {
            setAgentShown(nil, viewer: viewer, scene: sceneID)
        }
        agentTerminals.sceneDidEnd(sceneID)
        terminalConnections.sceneDidEnd(sceneID) { [self] hostID in
            !capabilities(for: hostID).takeOver
        }
    }

    /// SwiftUI can pair a window's root `onDisappear` with an `onAppear`.
    package func sceneDidStart(_ sceneID: UUID) {
        endedScenes.remove(sceneID)
    }

    /// A window that ended may still run a load it started or a late update.
    /// Its screens ask this before showing a core Terminal again.
    package func hasSceneEnded(_ sceneID: UUID?, on hostID: Host.ID) -> Bool {
        guard let sceneID, endedScenes.contains(sceneID) else { return false }
        return !capabilities(for: hostID).takeOver
    }

    /// What the Host offers. A detail can outlive its Host's catalog entry for
    /// a moment; its actions stay as they were and fail as not connected.
    package func capabilities(for hostID: Host.ID) -> HostCapabilities {
        access(keyPath: \.hostCapabilities)
        return hostStates[hostID]?.capabilities ?? HostCapabilities(serverKind: .herdrTUI)
    }

    package func capabilities(for host: Host) -> HostCapabilities {
        access(keyPath: \.hostCapabilities)
        return hostStates[host.id]?.capabilities ?? HostCapabilities(serverKind: host.serverKind)
    }

    /// Add Host found a native Windows machine here. A Unix Host says nothing until
    /// its first attempt has, as nothing could start before that attempt. This one's
    /// first attempt may never reach it, and offers must not wait.
    package func noteWindowsCore(on hostID: Host.ID) {
        coreHostMemory.noteKernel(HerdrCoreLocator.windowsKernel, for: hostID)
    }

    // MARK: Harness configuration edits

    /// The Grok Build edit an Unknown Grok Build Agent offers. `process` is the
    /// Agent's, whose `GROK_HOME` says which file its program reads.
    /// The edit this explanation may offer, where its Host can make it: it reads
    /// the Agent's environment and writes a POSIX path, neither of which a native
    /// Windows core Host serves (ADRs 0033 and 0046).
    package func grokBuildEditFlow(
        for explanation: HerdrCoreStatusExplanation, on hostID: Host.ID
    ) -> HarnessConfigEditFlow? {
        guard explanation.offersGrokBuildEdit, capabilities(for: hostID).readsProjects else {
            return nil
        }
        return grokBuildEditFlow(on: hostID, process: explanation.agentProcess)
    }

    package func grokBuildEditFlow(on hostID: Host.ID, process: Int?) -> HarnessConfigEditFlow {
        HarnessConfigEditFlow(
            hostID: hostID, editID: GrokBuildProgramStatusEdit.id, store: harnessEdits,
            services: { [weak self] in
                guard let self else { throw TransportError.cancelled }
                if let rex = self.hostStates[hostID]?.projection as? RexConsoleProjection {
                    return try await rex.grokBuildEditFiles()
                }
                return try await self.harnessEditServices(on: hostID)
            },
            makeEdit: { [weak self] in
                guard let self else { throw TransportError.cancelled }
                return try await self.grokBuildEdit(on: hostID, process: process)
            })
    }

    /// What a Chat that can't bind a Pi or Oh My Pi offers where no Host Helper
    /// brings Heeler's extension: a Rex Host's flow, else a native Windows core
    /// Host's.
    package func heelersExtensionFlow(
        for agentID: ConsoleAgent.ID, keepingTo corePin: TerminalCorePin? = nil
    ) -> HeelersExtensionFlow {
        hostStates[agentID.hostID]?.projection is RexConsoleProjection
            ? rexExtensionFlow(for: agentID, keepingTo: corePin)
            : windowsExtensionFlow(for: agentID, keepingTo: corePin)
    }

    /// Heeler's extension for the Pi or Oh My Pi in a Rex terminal (ADR 0056): the one
    /// folder that Agent loads its extensions from, found from its own process, and
    /// one file written there over SFTP once the user confirms. A detail keeps to its
    /// own server: one that has moved on writes nothing.
    package func rexExtensionFlow(
        for agentID: ConsoleAgent.ID, keepingTo corePin: TerminalCorePin? = nil
    ) -> HeelersExtensionFlow {
        let hostID = agentID.hostID
        func rex(of store: ConsoleStore) throws -> RexConsoleProjection {
            guard !store.hasLeftCore(corePin, on: hostID) else { throw store.leftCoreError(on: hostID) }
            guard let rex = store.hostStates[hostID]?.projection as? RexConsoleProjection else {
                throw TransportError.cancelled
            }
            return rex
        }
        return HeelersExtensionFlow(
            readyFooter: String(
                localized: "Expect this Agent's program to load what is in this folder for every session on this Host. In a Rex terminal the extension keeps which conversation a session is in, in a small file of its own under heeler-session beside this folder, and Chat reads it there."),
            locate: { [weak self] in
                guard let self else { throw TransportError.cancelled }
                return [try await rex(of: self).chatExtensionFolder(paneID: agentID.paneID)]
            },
            write: { [weak self] folders in
                guard let self else { throw TransportError.cancelled }
                guard let contents = try self.hostHelperBundle().files[HostHelperScript.extensionPath] else {
                    throw HostHelperBundle.LoadError.unreadable(HostHelperScript.extensionPath)
                }
                for folder in folders {
                    try await rex(of: self).placeChatExtension(contents, inFolder: folder, keepingTo: corePin)
                }
            })
    }

    /// Heeler's extension on a native Windows core Host (ADR 0033). A detail keeps to
    /// its own core: a Host that has moved on writes nothing more, even part way.
    package func windowsExtensionFlow(
        for agentID: ConsoleAgent.ID, keepingTo corePin: TerminalCorePin? = nil
    ) -> HeelersExtensionFlow {
        let hostID = agentID.hostID
        func core(of store: ConsoleStore) throws -> HerdrCoreConsoleProjection {
            guard !store.hasLeftCore(corePin, on: hostID) else { throw store.leftCoreError(on: hostID) }
            guard let core = store.hostStates[hostID]?.projection as? HerdrCoreConsoleProjection else {
                throw TransportError.cancelled
            }
            return core
        }
        return HeelersExtensionFlow(
            locate: { [weak self] in
                guard let self else { throw TransportError.cancelled }
                return try await core(of: self).windowsExtensionFolders()
            },
            write: { [weak self] folders in
                guard let self else { throw TransportError.cancelled }
                guard let contents = try self.hostHelperBundle().files[HerdrCoreWindowsExtensions.bundlePath] else {
                    throw HostHelperBundle.LoadError.unreadable(HerdrCoreWindowsExtensions.bundlePath)
                }
                for folder in folders {
                    try await core(of: self).writeWindowsExtension(contents, to: folder)
                }
            })
    }

    /// The OpenCode edit a Chat that can't bind offers. It keeps to `corePin`, as
    /// anything a detail does: past that core there is no Agent left to do it for.
    package func openCodePluginEditFlow(
        for agentID: ConsoleAgent.ID, keepingTo corePin: TerminalCorePin? = nil
    ) -> HarnessConfigEditFlow {
        let hostID = agentID.hostID
        return HarnessConfigEditFlow(
            hostID: hostID, editID: OpenCodePluginEdit.id, store: harnessEdits,
            services: { [weak self] in
                guard let self else { throw TransportError.cancelled }
                guard !self.hasLeftCore(corePin, on: hostID) else { throw self.leftCoreError(on: hostID) }
                return try await self.harnessConfigFileAccess(on: hostID)
            },
            makeEdit: { [weak self] in
                guard let self else { throw TransportError.cancelled }
                guard !self.hasLeftCore(corePin, on: hostID) else { throw self.leftCoreError(on: hostID) }
                return try await self.openCodePluginEdit(paneID: agentID.paneID, on: hostID)
            })
    }

    /// A Host detail row's own way to its edit, which can only undo it.
    package func harnessEditFlow(for edit: HarnessConfigAppliedEdit, on hostID: Host.ID) -> HarnessConfigEditFlow {
        HarnessConfigEditFlow(
            hostID: hostID, listing: edit, store: harnessEdits,
            services: { [weak self] in
                guard let self else { throw TransportError.cancelled }
                return try await self.harnessConfigFileAccess(on: hostID)
            })
    }

    /// Host detail's Claude Code hooks on a tmux Host (ADR 0046): it reads and
    /// writes through the harness edit seam, and finds and places Heeler's script
    /// through the Host's tmux projection.
    package func claudeCodeHooksFlow(on hostID: Host.ID) -> ClaudeCodeHooksFlow {
        func tmux(of store: ConsoleStore) throws -> TmuxConsoleProjection {
            guard let tmux = store.hostStates[hostID]?.projection as? TmuxConsoleProjection else {
                throw TransportError.sshUnreachable(detail: String(localized: "The Host is not connected."))
            }
            return tmux
        }
        return ClaudeCodeHooksFlow(
            services: { [weak self] in
                guard let self else { throw TransportError.cancelled }
                return try await self.harnessEditServices(on: hostID)
            },
            locate: { [weak self] in
                guard let self else { throw TransportError.cancelled }
                return try await tmux(of: self).claudeCodeHookLocations()
            },
            place: { [weak self] in
                guard let self else { throw TransportError.cancelled }
                _ = try await tmux(of: self).placeClaudeCodeHooks()
            })
    }

    package func claudeAnswerHooksFlow(on hostID: Host.ID) -> ClaudeCodeHooksFlow {
        let services: @MainActor @Sendable () async throws -> any HostServices = { [weak self] in
            guard let self else { throw TransportError.cancelled }
            return try await self.harnessEditServices(on: hostID)
        }
        return ClaudeCodeHooksFlow(
            purpose: .answers,
            services: services,
            locate: {
                let output = try await services().runPiQuestionAnswer(Data("printf '%s' \"$HOME\"\n".utf8))
                guard output.hasPrefix("/") else {
                    throw TransportError.hostFeatureUnavailable(feature: String(localized: "Chat"))
                }
                return HostHelperProbe.Locations(home: output, dataHome: output, configHome: output)
            },
            place: {
                let check = "[ -r \"$HOME/\(ClaudeAnswer.folder)/hook.sh\" ] && echo yes\n"
                guard try await services().runPiQuestionAnswer(Data(check.utf8)).hasPrefix("yes") else {
                    throw ClaudeAnswerHooks.ScriptMissing()
                }
            })
    }

    package func configureDroidChatHook(_ action: DroidChatHook.Action, on hostID: Host.ID, keepingTo pin: TerminalCorePin?) async throws {
        guard capabilities(for: hostID).offersDroidChatHook else {
            throw TransportError.hostFeatureUnavailable(feature: String(localized: "Droid Chat hooks"))
        }
        guard !hasLeftCore(pin, on: hostID) else {
            throw leftCoreError(on: hostID)
        }
        if let rex = hostStates[hostID]?.projection as? RexConsoleProjection {
            return try await rex.configureDroidChatHook(action, keepingTo: pin)
        }
        if let tmux = hostStates[hostID]?.projection as? TmuxConsoleProjection {
            _ = try await tmux.configureDroidChatHook(action, keepingTo: pin)
            return
        }
        let services = try await harnessEditServices(on: hostID)
        guard !hasLeftCore(pin, on: hostID) else { throw leftCoreError(on: hostID) }
        _ = try await services.prepareDroidChatHook(action)
    }

    private func harnessEditServices(on hostID: Host.ID) async throws -> any HostServices {
        try await projection(for: hostID).withHostServices { $0 }
    }

    private func harnessConfigFileAccess(on hostID: Host.ID) async throws -> any HarnessConfigFileAccess {
        if let rex = hostStates[hostID]?.projection as? RexConsoleProjection {
            return try await rex.openCodeEditServices()
        }
        return try await harnessEditServices(on: hostID)
    }

    private func reconcileAgyAnnotationTitles() {
        agyTitles.reconcile(
            projections: hostStates.mapValues(\.projection),
            isActive: isActive,
            hostPlatforms: hostPlatforms,
            offersAgyChat: { [weak self] hostID in
                self?.capabilities(for: hostID).offersChat(for: .agy) == true
            },
            files: { [weak self] hostID in
                guard let self else {
                    return ChatHostFiles(
                        status: { _ in throw TransportError.cancelled },
                        list: { _ in throw TransportError.cancelled },
                        read: { _ in throw TransportError.cancelled },
                        home: { throw TransportError.cancelled })
                }
                return self.chatHostFiles(for: hostID)
            },
            isProjectionCurrent: { [weak self] hostID, expected, generation in
                guard let self else { return false }
                return self.isActive
                    && self.hostStates[hostID]?.projection === expected
                    && expected.status == .connected
                    && !expected.isAwaitingSnapshot
                    && expected.transportGeneration == generation
            },
            awaitForegroundReady: { [weak self] hostID in
                await self?.yieldToForegroundChatLoad(on: hostID)
            },
            shouldDeferPublish: { [weak self] in
                self?.isAgentListScrollActive == true
            },
            awaitPublishReady: { [weak self] in
                await self?.yieldToActiveAgentListScroll()
            },
            onReconcileNeeded: { [weak self] in
                self?.reconcileAgyAnnotationTitles()
            })
    }

    private func readAgyTitleForRename(
        fresh: Agent, paneID: String, hostID: Host.ID, generation: UInt64
    ) async -> Agent {
        guard fresh.kind == ChatProgram.agy.rawValue,
            capabilities(for: hostID).offersChat(for: .agy),
            hostPlatforms[hostID] == .posix
        else { return fresh }
        let files = chatHostFiles(for: hostID)
        do {
            let outcome = try await agyTitles.readLive(
                for: fresh, paneID: paneID, hostID: hostID, generation: generation, files: files,
                isCurrent: { [weak self] in
                    guard let self, let projection = self.hostStates[hostID]?.projection else { return false }
                    return projection.transportGeneration == generation
                        && !projection.isAwaitingSnapshot
                })
            switch outcome {
            case .titled(_, _, let title):
                return fresh.applyingConversationTitle(title)
            case .untitled:
                return fresh.clearingUntrackedConversationTitle()
            case .unresolved:
                return fresh
            }
        } catch {
            return fresh
        }
    }

    private func grokBuildEdit(on hostID: Host.ID, process: Int?) async throws -> HarnessConfigEdit {
        let grokHome: String?
        let home: String
        if let core = hostStates[hostID]?.projection as? HerdrCoreConsoleProjection {
            guard let process else { throw HarnessConfigEditError.agentEnvironmentUnavailable }
            switch await core.processVariable("GROK_HOME", pid: process) {
            case .value(let value): grokHome = value
            case .unset: grokHome = nil
            case .unavailable: throw HarnessConfigEditError.agentEnvironmentUnavailable
            }
            home = try await harnessEditServices(on: hostID).hostHomeDirectory()
        } else if let tmux = hostStates[hostID]?.projection as? TmuxConsoleProjection {
            guard let process else { throw HarnessConfigEditError.agentEnvironmentUnavailable }
            switch await tmux.grokBuildProcessVariable("GROK_HOME", paneProcessID: process) {
            case .value(let value): grokHome = value
            case .unset: grokHome = nil
            case .unavailable: throw HarnessConfigEditError.agentEnvironmentUnavailable
            }
            home = try await harnessEditServices(on: hostID).hostHomeDirectory()
        } else if let rex = hostStates[hostID]?.projection as? RexConsoleProjection {
            guard let process else { throw HarnessConfigEditError.agentEnvironmentUnavailable }
            let context = try await rex.grokBuildEditContext(process: process)
            grokHome = context.grokHome
            home = context.home
        } else {
            throw TransportError.hostFeatureUnavailable(feature: String(localized: "Editing Host files"))
        }
        guard let path = GrokBuildProgramStatusEdit.configPath(grokHome: grokHome, home: home) else {
            throw HarnessConfigEditError.unresolvedPath
        }
        return GrokBuildProgramStatusEdit.edit(path: path)
    }

    private func openCodePluginEdit(paneID: String, on hostID: Host.ID) async throws -> HarnessConfigEdit {
        let version: String?
        let home: String
        let xdgConfigHome: String?
        if let core = hostStates[hostID]?.projection as? HerdrCoreConsoleProjection {
            guard let foreground = core.foreground(of: paneID), let process = foreground.pid else {
                throw HarnessConfigEditError.agentEnvironmentUnavailable
            }
            let path: String?
            switch await core.processVariable("PATH", pid: process) {
            case .value(let value): path = value
            case .unset: path = nil
            case .unavailable: throw HarnessConfigEditError.agentEnvironmentUnavailable
            }
            version = try await core.openCodeVersion(
                running: OpenCodePluginEdit.program(running: foreground.argv), path: path, directory: foreground.cwd)
            let services = try await harnessEditServices(on: hostID)
            switch await core.processVariable("HOME", pid: process) {
            case .value(let value): home = value
            case .unset: home = try await services.hostHomeDirectory()
            case .unavailable: throw HarnessConfigEditError.agentEnvironmentUnavailable
            }
            switch await core.processVariable("XDG_CONFIG_HOME", pid: process) {
            case .value(let value): xdgConfigHome = value
            case .unset: xdgConfigHome = nil
            case .unavailable: throw HarnessConfigEditError.agentEnvironmentUnavailable
            }
        } else if let tmux = hostStates[hostID]?.projection as? TmuxConsoleProjection {
            let context = try await tmux.openCodeEditContext(paneID: paneID)
            version = context.version
            home = context.home
            xdgConfigHome = context.xdgConfigHome
        } else if let rex = hostStates[hostID]?.projection as? RexConsoleProjection {
            let context = try await rex.openCodeEditContext(paneID: paneID)
            version = context.version
            home = context.home
            xdgConfigHome = context.xdgConfigHome
        } else {
            throw TransportError.hostFeatureUnavailable(feature: String(localized: "Editing Host files"))
        }
        guard let form = OpenCodePluginEdit.ConfigForm.of(version: version) else {
            throw HarnessConfigEditError.openCodeVersionUnknown
        }
        let files = try await harnessConfigFileAccess(on: hostID)
        guard let directory = OpenCodePluginEdit.configDirectory(xdgConfigHome: xdgConfigHome, home: home) else {
            throw HarnessConfigEditError.unresolvedPath
        }
        return OpenCodePluginEdit.edit(
            configDirectory: directory,
            fileName: try await OpenCodePluginEdit.fileName(in: directory, form: form, over: files),
            form: form, files: try OpenCodePluginEdit.pluginFiles(from: try hostHelperBundle()))
    }

    package func chatProgram(for agent: ConsoleAgent, keepingTo corePin: TerminalCorePin? = nil) -> ChatProgram? {
        guard let program = ChatProgram(rawValue: agent.agent.kind), chatAdapter(program) != nil else {
            return nil
        }
        if isSavedChat(agent.id) || hasLeftCore(corePin, on: agent.hostID) {
            return program
        }
        let capabilities = capabilities(for: agent.hostID)
        guard !hasKnownUnsupportedChat(for: program, on: agent.hostID, capabilities: capabilities) else {
            return nil
        }
        return program
    }

    private func hasKnownUnsupportedChat(
        for program: ChatProgram, on hostID: Host.ID, capabilities: HostCapabilities
    ) -> Bool {
        if capabilities.chat {
            if !capabilities.offersChat(for: program) { return true }
            if let platform = knownChatPlatform(on: hostID) {
                return !AgentChatAvailability.reads(
                    program, platform: platform,
                    readsChatOnNativeWindows: readsChatOnNativeWindows(on: hostID, capabilities),
                    hasAdapter: { chatAdapter($0) != nil })
            }
            return false
        }
        let host = catalog.first(where: { $0.id == hostID })
        switch host?.serverKind {
        case .rex:
            if hostCoreKernels[hostID] != nil { return true }
            if host?.rexSocket?.isWindowsPipe == true {
                return !HostCapabilities.rexWindowsChatPrograms.contains(program)
            }
            return false
        case .tmux:
            return hostCoreKernels[hostID] != nil
        case .herdrCore:
            if hostCoreKernels[hostID] != nil { return true }
            return hostPlatforms[hostID] == .nativeWindows
        case .herdrTUI, .unconfirmed, nil:
            return false
        }
    }

    private func knownChatPlatform(on hostID: Host.ID) -> HostPlatform? {
        let host = catalog.first(where: { $0.id == hostID })
        if host?.serverKind == .rex, host?.rexSocket?.isWindowsPipe == true { return .nativeWindows }
        return hostPlatforms[hostID]
    }

    private func chatPlatform(on hostID: Host.ID) -> HostPlatform? {
        let host = catalog.first(where: { $0.id == hostID })
        let kind = host?.serverKind
        if kind == .rex, host?.rexSocket?.isWindowsPipe == true { return .nativeWindows }
        return hostPlatforms[hostID] ?? (kind == .tmux || kind == .rex ? .posix : nil)
    }

    private func readsChatOnNativeWindows(on hostID: Host.ID, _ capabilities: HostCapabilities) -> Bool {
        capabilities.isNativeWindowsCore || capabilities.isNativeWindowsTUI
            || catalog.first(where: { $0.id == hostID })?.serverKind == .rex
    }

    private func syncCachedChats(_ targetProjections: [any ConsoleHostProjection]) {
        for projection in targetProjections {
            let host = projection.host
            guard capabilities(for: host.id).chat, isActive,
                projection.status == .connected, !projection.isAwaitingSnapshot
            else { continue }
            guard hostPlatforms[host.id] == .posix else { continue }
            if chatCacheValidatedGenerations[host.id] != projection.transportGeneration {
                chatCacheValidatedGenerations[host.id] = projection.transportGeneration
                cachedChats.revalidate(on: host)
            }
            var conversationTitles: [ConsoleAgent.ID: String] = [:]
            let observed = projection.agentsByPane.values.map { rawRow -> ConsoleAgent in
                let row = applyingBackgroundWork(to: rawRow)
                if let title = agyTitles.knownTitle(for: row.agent, id: row.id) {
                    conversationTitles[row.id] = title
                    var copy = row
                    copy.agent = copy.agent.applyingConversationTitle(title)
                    return copy
                }
                if row.agent.kind == ChatProgram.agy.rawValue, !agyTitles.hasResolvedState(for: row),
                    let saved = cachedChats.cachedConversationTitle(
                        for: row.agent, on: host, coreScope: projection.chatCacheScope)
                {
                    conversationTitles[row.id] = saved
                    var copy = row
                    copy.agent = copy.agent.applyingConversationTitle(saved)
                    return copy
                }
                return row
            }
            cachedChats.observe(
                observed, workspaces: projection.workspaces, conversationTitles: conversationTitles,
                coreScope: projection.chatCacheScope,
                awaitingPaneIDs: projection.panesAwaitingForeground,
                preservingWorkspaceStructure: projection.isAwaitingCheckouts,
                on: host)
        }
    }

    private func reconcileChatPrefetches(_ targetProjections: [any ConsoleHostProjection]) {
        let span = PerfTrace.begin("console.rebuild.chat-cache")
        defer { PerfTrace.end(span) }
        for projection in targetProjections {
            let host = projection.host
            let processBound = projection.usesProcessBoundChat
            let scope = processBound ? projection.chatCacheScope : nil
            let prefetches =
                processBound
                ? prefetchesProcessBoundChats && capabilities(for: host.id).chat && scope != nil
                : host.capabilities.chat
            guard prefetches, isActive,
                projection.status == .connected, !projection.isAwaitingSnapshot else {
                chatPrefetchTasks[host.id]?.cancel()
                chatPrefetchTasks[host.id] = nil
                chatPrefetchActiveAgent[host.id] = nil
                chatPrefetched = chatPrefetched.filter { $0.key.hostID != host.id }
                chatPrefetchRetries = chatPrefetchRetries.filter { $0.key.hostID != host.id }
                chatPrefetchAwaitingTurnStatus = chatPrefetchAwaitingTurnStatus.filter {
                    $0.key.hostID != host.id
                }
                continue
            }
            guard hostPlatforms[host.id] == .posix else { continue }
            for agent in projection.agentsByPane.values {
                if let priorStatus = chatPrefetchAwaitingTurnStatus[agent.id],
                    priorStatus != agent.agent.status
                {
                    chatPrefetchAwaitingTurnStatus[agent.id] = nil
                    chatPrefetched[agent.id] = nil
                    chatPrefetchRetries[agent.id] = nil
                }
            }
            guard chatPrefetchTasks[host.id] == nil else { continue }
            let generation = projection.transportGeneration
            let agentOrder = Dictionary(agents.enumerated().map { ($0.element.id, $0.offset) }) { first, _ in first }
            let candidates = projection.agentsByPane.values.filter { agent in
                let offered =
                    processBound
                    ? chatProgram(for: agent) != nil
                    : AgentChatAvailability.mayOfferChat(for: agent.agent, hasAdapter: { chatAdapter($0) != nil })
                guard offered else { return false }
                guard ChatProgram(rawValue: agent.agent.kind).flatMap(chatAdapter)?.readsByQuery != true
                else { return false }
                return chatPrefetched[agent.id] != chatPrefetchKey(agent, generation: generation, scope: scope)
            }.sorted { lhs, rhs in
                let leftOrder = agentOrder[lhs.id] ?? Int.max
                let rightOrder = agentOrder[rhs.id] ?? Int.max
                if leftOrder != rightOrder { return leftOrder < rightOrder }
                return lhs.agent.paneID < rhs.agent.paneID
            }
            guard !candidates.isEmpty else { continue }
            chatPrefetchTasks[host.id] = Task { [weak self, weak projection] in
                guard let self, let projection else { return }
                var needsRetry = false
                for (index, agent) in candidates.enumerated() {
                    guard !Task.isCancelled, isActive, hostStates[host.id]?.projection === projection,
                        projection.status == .connected, !projection.isAwaitingSnapshot,
                        projection.transportGeneration == generation, projection.chatCacheScope == scope else { break }
                    guard let program = ChatProgram(rawValue: agent.agent.kind) else { continue }
                    if processBound, chatStores[agent.id]?.isVisible != true {
                        await yieldToForegroundChatLoad(on: host.id)
                        await yieldToActiveAgentListScroll()
                        guard !Task.isCancelled, isActive, hostStates[host.id]?.projection === projection,
                            projection.status == .connected, !projection.isAwaitingSnapshot,
                            projection.transportGeneration == generation, projection.chatCacheScope == scope,
                            chatProgram(for: agent) == program else { break }
                    }
                    guard projection.agentsByPane[agent.agent.paneID]?.agent.kind == agent.agent.kind else { continue }
                    let existing = chatStores[agent.id]
                    guard let chat = chatStore(for: agent, program: program) else { continue }
                    if !processBound, !chat.isVisible {
                        await yieldToForegroundChatLoad(on: host.id)
                        await yieldToActiveAgentListScroll()
                        guard !Task.isCancelled, isActive, hostStates[host.id]?.projection === projection,
                            projection.status == .connected, !projection.isAwaitingSnapshot,
                            projection.transportGeneration == generation else { break }
                    }
                    let key = chatPrefetchKey(agent, generation: generation, scope: scope)
                    chatPrefetched[agent.id] = key
                    chatPrefetchActiveAgent[host.id] = agent.id
                    let read = PerfTrace.beginInterval("chat.prefetch", "pane=\(agent.agent.paneID)")
                    let shouldWarmTimeline = index < Self.warmTimelinePrefetchLimit && !hasVisibleChat(on: host.id)
                    let outcome: AgentChatStore.BindingPrefetch =
                        if processBound {
                            await chat.prefetchBinding()
                        } else {
                            .read(await chat.prefetch(warmTimeline: shouldWarmTimeline))
                        }
                    PerfTrace.endInterval(
                        read, "outcome=\(outcome) entries=\(chat.conversation.transcript.entries.count)")
                    if chatPrefetchActiveAgent[host.id] == agent.id {
                        chatPrefetchActiveAgent[host.id] = nil
                    }
                    if !chat.isVisible {
                        await yieldToActiveAgentListScroll()
                    }
                    guard chatStores[agent.id] === chat else {
                        chatPrefetched[agent.id] = nil
                        continue
                    }
                    let prefetched: Bool?
                    switch outcome {
                    case .read(let completed):
                        prefetched = completed
                    case .unchecked, .unbound:
                        prefetched = nil
                        if existing !== chat, !chat.hasBeenShown {
                            shedHiddenChatStore(agent.id, store: chat)
                        }
                    }
                    guard !Task.isCancelled else { return }
                    let latestStatus = projection.agentsByPane[agent.agent.paneID]?.agent.status ?? agent.agent.status
                    if case .unbound(let evidence) = outcome {
                        chatPrefetchAwaitingTurnStatus[agent.id] =
                            Self.chatPrefetchBindsAfterATurn(evidence) ? latestStatus : nil
                        chatPrefetchRetries[agent.id] = nil
                        continue
                    }
                    let snapshot = chat.conversation
                    if prefetched != nil {
                        chatPrefetchAwaitingTurnStatus[agent.id] =
                            Self.chatPrefetchRearmsOnStatusChange(snapshot) ? latestStatus : nil
                    }
                    let retries = chatPrefetchRetries[agent.id].flatMap { $0.key == key ? $0.count : nil } ?? 0
                    if prefetched != true {
                        if processBound {
                            chatPrefetchRetries[agent.id] = (key, retries + 1)
                            if retries < Self.processBoundPrefetchRetries {
                                chatPrefetched[agent.id] = nil
                                needsRetry = true
                            }
                        } else {
                            chatPrefetched[agent.id] = nil
                            needsRetry = true
                        }
                    } else {
                        let tracksRetry = snapshot.readFailure != nil || Self.chatPrefetchWaits(on: snapshot.phase)
                        chatPrefetchRetries[agent.id] = tracksRetry ? (key, retries + 1) : nil
                        if Self.chatPrefetchRetries(after: retries, snapshot: snapshot) {
                            chatPrefetched[agent.id] = nil
                            needsRetry = true
                        }
                    }
                    pruneHiddenChatStores(limit: Self.maximumHiddenChatStores)
                }
                if needsRetry { try? await Task.sleep(for: chatPrefetchRetryDelay) }
                guard !Task.isCancelled, hostStates[host.id]?.projection === projection else { return }
                chatPrefetchTasks[host.id] = nil
                reconcileChatPrefetches([projection])
            }
        }
    }

    package nonisolated static let processBoundPrefetchRetries = 3

    package nonisolated static func chatPrefetchBindsAfterATurn(_ evidence: ChatSessionEvidence) -> Bool {
        switch evidence {
        case .launching, .unavailable(.noConversationYet): true
        default: false
        }
    }

    /// Whether a subsequent Agent status change should re-arm a completed
    /// background prefetch: only when the Host answered cleanly
    /// (`readFailure == nil`) and the bound conversation is genuinely awaiting
    /// its transcript file to be created by a turn — never on SFTP/read
    /// timeouts or sessionless (`.noSession` / deferred `.locating`) panes.
    package nonisolated static func chatPrefetchRearmsOnStatusChange(
        _ snapshot: ChatConversationSnapshot
    ) -> Bool {
        guard snapshot.readFailure == nil else { return false }
        switch snapshot.phase {
        case .unavailable(.awaitingFirstMessage), .unavailable(.notFound):
            return true
        default:
            return false
        }
    }

    /// Whether a prefetch that ended in `phase` looks again in a while: the
    /// session or its transcript may still appear. A new conversation's file
    /// comes only with a turn, whose status change prefetches again.
    package nonisolated static func chatPrefetchWaits(on phase: ChatConversationSnapshot.Phase) -> Bool {
        switch phase {
        case .locating: true
        case .unavailable(.noSession), .unavailable(.notFound), .unavailable(.droidSessionUnconfirmed): true
        default: false
        }
    }

    /// Whether a prefetch that ended in `phase`, after `retries` earlier
    /// ones for the same key, looks again. A conversation still missing
    /// after a few looks waits for a change to its Agent, a new connection,
    /// or its Chat, which keeps looking while it shows.
    package nonisolated static func chatPrefetchRetries(after retries: Int, phase: ChatConversationSnapshot.Phase) -> Bool {
        chatPrefetchWaits(on: phase) && retries < 3
    }

    /// Whether a completed prefetch pass for `snapshot` should retry in the
    /// background after `retries` earlier attempts for the same key.
    package nonisolated static func chatPrefetchRetries(
        after retries: Int,
        snapshot: ChatConversationSnapshot
    ) -> Bool {
        if let failure = snapshot.readFailure {
            if case .hostFeatureUnavailable = failure { return false }
            return retries < 3
        }
        return chatPrefetchRetries(after: retries, phase: snapshot.phase)
    }

    private func chatPrefetchKey(_ agent: ConsoleAgent, generation: UInt64, scope: String?) -> String {
        let key = "\(generation):\(agent.agent.terminalID):\(agent.agent.kind):\(agent.agent.agentSession?.value ?? "")"
        return scope.map { "\(key):\($0)" } ?? key
    }

    private func publishChatAgents(
        scopedHostIDs: Set<Host.ID>?,
        targetProjections: [any ConsoleHostProjection]
    ) {
        guard !chatStores.isEmpty else { return }
        let span = PerfTrace.begin("console.rebuild.chat-agents")
        defer { PerfTrace.end(span) }
        let current = Dictionary(
            targetProjections.flatMap { $0.agentsByPane.values }
                .map { row in
                    let titled = applyingAgyAnnotationTitle(to: row)
                    return (titled.id, titled)
                }
        ) { first, _ in first }
        let departedByID = Dictionary(departedAgents.map { ($0.id, $0.agent) }) { first, _ in first }
        var affectedWaiterHosts: Set<Host.ID> = []
        for (id, store) in Array(chatStores) {
            if let scopedHostIDs, !scopedHostIDs.contains(id.hostID) { continue }
            let connected = hostStatuses[id.hostID] == .connected
            store.hostConnectionChanged(connected)
            if !connected { affectedWaiterHosts.insert(id.hostID) }
            let processBound = hostStates[id.hostID].flatMap { $0.projection.usesProcessBoundChat ? $0.projection : nil }
            if let processBound, let liveScope = processBound.chatCacheScope,
                !Self.coreScope(store.coreScope, belongsTo: liveScope)
            {
                let viewers = store.viewerTokens
                shedHiddenChatStore(id, store: store)
                affectedWaiterHosts.insert(id.hostID)
                if !viewers.isEmpty, let agent = current[id],
                    let next = chatStore(for: agent, program: store.program)
                {
                    for viewer in viewers { next.show(viewer) }
                }
                continue
            }
            if let processBound {
                let revision = processBound.sessionEventRevision(of: id.paneID)
                if chatSessionEventRevisions.updateValue(revision, forKey: id) != revision {
                    store.sessionEvidenceMayHaveChanged()
                }
            }
            if let agent = current[id]?.agent ?? departedByID[id] {
                store.agentDidChange(agent)
            } else if connected,
                !hostsAwaitingSnapshot.contains(id.hostID),
                !panesAwaitingForeground.contains(id)
            {
                shedHiddenChatStore(id, store: store)
                affectedWaiterHosts.insert(id.hostID)
                if store.hasBeenShown { processBound?.settleChatPick(paneID: id.paneID, program: store.program) }
            }
        }
        for hostID in affectedWaiterHosts {
            notifyForegroundChatLoadStateChanged(on: hostID)
        }
    }

    private static func coreScope(_ storeScope: String?, belongsTo liveScope: String) -> Bool {
        guard let storeScope else { return false }
        return storeScope == liveScope || storeScope.hasPrefix(liveScope + "/")
    }

    private func publishAgentStatuses(scopedHostIDs: Set<Host.ID>?) {
        guard !agentStatusObservers.isEmpty else { return }
        let agentsByID = Dictionary(agents.map { ($0.id, $0) }) { first, _ in first }
        for (id, observers) in agentStatusObservers {
            if let scopedHostIDs, !scopedHostIDs.contains(id.hostID) { continue }
            let update = agentStatusUpdate(for: id, agent: agentsByID[id])
            guard lastPublishedAgentStatuses[id] != update else { continue }
            lastPublishedAgentStatuses[id] = update
            for continuation in observers.values {
                continuation.yield(update)
            }
        }
    }

    private func agentStatusUpdate(for id: ConsoleAgent.ID, agent: ConsoleAgent?) -> AgentStatusUpdate {
        let status = agent?.agent.status
        return AgentStatusUpdate(
            status: status,
            liveUpdatesAvailable: status != nil
                && hostStatuses[id.hostID] == .connected
                && !hostsAwaitingSnapshot.contains(id.hostID),
            connectionGeneration: hostConnectionGenerations[id.hostID],
            isWorkingInBackgroundOnly: isWorkingInBackgroundOnly(id, agent: agent))
    }

    package func isWorkingInBackgroundOnly(_ id: ConsoleAgent.ID) -> Bool {
        isWorkingInBackgroundOnly(id, agent: agents.first(where: { $0.id == id }))
    }

    private func isWorkingInBackgroundOnly(_ id: ConsoleAgent.ID, agent: ConsoleAgent?) -> Bool {
        guard agent?.agent.status == .working,
            let reported = hostStates[id.hostID]?.projection.agentsByPane[id.paneID]?.agent.status
        else { return false }
        return reported == .idle || reported == .done
    }

    private func removeAgentStatusObserver(_ observerID: UUID, for id: ConsoleAgent.ID) {
        agentStatusObservers[id]?[observerID] = nil
        if agentStatusObservers[id]?.isEmpty == true {
            agentStatusObservers[id] = nil
            lastPublishedAgentStatuses[id] = nil
        }
    }
}

extension ConsoleStore: NotificationTransportProvider {
    /// Notification Registration work borrows the Host's live Console
    /// connection (#75) instead of dialing a second one; an unconnected Host
    /// fails loudly like every other Host-scoped RPC here. A herdr-core Host's
    /// projection says it has no plugin, and its plugin surfaces say so.
    package func withNotificationTransport<Value: Sendable>(
        for hostID: Host.ID,
        _ operation: @escaping @Sendable (any Transport) async throws -> Value
    ) async throws -> Value {
        try await projection(for: hostID).withNotificationTransport(operation)
    }

    /// The root follows the Server Kind: a herdr-core or tmux Host's files are
    /// the Host Helper's, every other Host's the plugin's, over its live connection.
    package func withNotificationFiles<Value: Sendable>(
        for hostID: Host.ID,
        _ operation: @escaping @Sendable (any HostNotificationFiles) async throws -> Value
    ) async throws -> Value {
        let erased = try await withNotificationFilesErased(for: hostID) { files in
            ErasedSendable(try await operation(files))
        }
        return try erased.unwrap(as: Value.self)
    }

    @inline(never)
    private func withNotificationFilesErased(
        for hostID: Host.ID,
        _ operation: @escaping @Sendable (any HostNotificationFiles) async throws -> ErasedSendable
    ) async throws -> ErasedSendable {
        let cache = integrationReadCache
        let generation = hostConnectionGenerations[hostID] ?? hostStates[hostID]?.projection.transportGeneration ?? 0
        if let host = coreHost(hostID) {
            let helperKey = HostIntegrationReadCache.HelperKey(
                machine: HostMachine.Connection(host), generation: generation)
            return try await withCoreConnectionErased(host) { transport in
                let files = CoalescingNotificationFiles(
                    base: HostHelperFiles(host: transport.hostHelperHost, session: host.sessionName),
                    cache: cache, helperKey: helperKey)
                return try await operation(files)
            }
        }
        if let host = tmuxHost(hostID) {
            let helperKey = HostIntegrationReadCache.HelperKey(
                machine: HostMachine.Connection(host), generation: generation)
            let projectionPaths = (hostStates[hostID]?.projection as? TmuxConsoleProjection)?.host.storedTmuxPaths
            return try await withTmuxConnectionErased(host) { transport in
                let paths = await transport.hostFacts().paths ?? projectionPaths ?? host.storedTmuxPaths
                let files = CoalescingNotificationFiles(
                    base: HostHelperFiles(
                        host: transport.hostHelperHost, tmuxSocket: host.tmuxSocketName,
                        tmuxPaths: paths),
                    cache: cache, helperKey: helperKey)
                return try await operation(files)
            }
        }
        if let host = rexHost(hostID) {
            let helperKey = HostIntegrationReadCache.HelperKey(
                machine: HostMachine.Connection(host), generation: generation)
            return try await withRexHelperConnectionErased(host) { helperHost, _, rexSocket in
                let files = CoalescingNotificationFiles(
                    base: HostHelperFiles(host: helperHost, rexSocket: rexSocket),
                    cache: cache, helperKey: helperKey)
                return try await operation(files)
            }
        }
        return try await projection(for: hostID).withNotificationTransport { transport in
            try await operation(transport)
        }
    }

    fileprivate func withUsageHost(
        for hostID: Host.ID,
        _ operation: @escaping @Sendable (any HostServices & HostNotificationFiles) async throws -> Void
    ) async throws {
        defer { invalidateCachedAccountDirectories(on: hostID) }
        if let host = coreHost(hostID) {
            try await withCoreConnection(host) { transport in
                try await operation(HostHelperUsageHost(
                    services: transport.hostServices,
                    files: HostHelperFiles(host: transport.hostHelperHost, session: host.sessionName)))
            }
            return
        }
        if let host = tmuxHost(hostID) {
            let projectionPaths = (hostStates[hostID]?.projection as? TmuxConsoleProjection)?.host.storedTmuxPaths
            try await withTmuxConnection(host) { transport in
                let paths = await transport.hostFacts().paths ?? projectionPaths ?? host.storedTmuxPaths
                try await operation(HostHelperUsageHost(
                    services: transport.hostServices,
                    files: HostHelperFiles(
                        host: transport.hostHelperHost, tmuxSocket: host.tmuxSocketName,
                        tmuxPaths: paths)))
            }
            return
        }
        if let host = rexHost(hostID) {
            try await withRexHelperConnection(host) { helperHost, services, rexSocket in
                try await operation(HostHelperUsageHost(
                    services: services,
                    files: HostHelperFiles(host: helperHost, rexSocket: rexSocket)))
            }
            return
        }
        try await withNotificationTransport(for: hostID) { try await operation($0) }
    }

    package func coreSeenMarks(on hostID: Host.ID) -> (core: String, marks: [String: HerdrCoreTurnState.Mark])? {
        if let core = (hostStates[hostID]?.projection as? HerdrCoreConsoleProjection)?.currentSeenMarks {
            return core
        }
        if let tmux = (hostStates[hostID]?.projection as? TmuxConsoleProjection)?.currentSeenMarks {
            return tmux
        }
        return (hostStates[hostID]?.projection as? RexConsoleProjection)?.currentSeenMarks
    }

    package func canReachNotificationFiles(_ hostID: Host.ID) -> Bool {
        switch hostStatuses[hostID] {
        case .connected: true
        case .reconnecting(_, _, .herdrCoreNotRunning): coreHost(hostID) != nil
        case .reconnecting(_, _, .tmuxServerNotRunning): tmuxHost(hostID) != nil
        case .reconnecting(_, _, .rexServerNotRunning): rexHost(hostID) != nil
        default: false
        }
    }

    /// The server a tmux Host's socket answers with, while one does. Nil on any
    /// other Host.
    package func tmuxServer(on hostID: Host.ID) -> TmuxServerStatus? {
        (hostStates[hostID]?.projection as? TmuxConsoleProjection)?.server
    }

    /// Whether links to this Host's loopback interface open in a preview,
    /// and its menus list Ports. A native Windows machine waits for a test
    /// there, as its Files do.
    package func offersPortPreview(for hostID: Host.ID) -> Bool {
        connectPortPreview != nil && !isNativeWindows(hostID)
            && !capabilities(for: hostID).isNativeWindowsCore
            && catalog.contains { $0.id == hostID }
    }

    /// The connection a port preview keeps to this Host while it is open.
    /// Each dial reads the catalog again, so a route edited meanwhile is the
    /// one it takes.
    package func portPreviewLink(for hostID: Host.ID) -> PortPreviewLink? {
        guard let connectPortPreview, offersPortPreview(for: hostID) else { return nil }
        return PortPreviewLink { [weak self] in
            guard let host = await self?.catalogHost(hostID) else {
                throw TransportError.sshUnreachable(detail: String(localized: "The Host is not connected."))
            }
            return try await connectPortPreview(host)
        }
    }

    /// A port preview of this Host: `target`'s page, or Ports alone when it
    /// is nil. `directory` is where the Agent or terminal it opens from works.
    package func portPreviewSession(
        for hostID: Host.ID, directory: String?, target: PortPreviewTarget?
    ) -> PortPreviewSession? {
        guard let link = portPreviewLink(for: hostID), let host = catalogHost(hostID) else { return nil }
        return PortPreviewSession(link: link, hostName: host.machineName, directory: directory, target: target)
    }

    package func catalogHost(_ hostID: Host.ID) -> Host? {
        catalog.first { $0.id == hostID }
    }

    fileprivate func coreHost(_ hostID: Host.ID) -> Host? {
        catalog.first { $0.id == hostID && $0.serverKind == .herdrCore }
    }

    fileprivate func tmuxHost(_ hostID: Host.ID) -> Host? {
        catalog.first { $0.id == hostID && $0.serverKind == .tmux }
    }

    fileprivate func rexHost(_ hostID: Host.ID) -> Host? {
        catalog.first { $0.id == hostID && $0.serverKind == .rex }
    }

    private struct RexHelperLink: Sendable {
        let helperHost: any HostHelperHost
        let services: any HostServices
        let socket: RexSocket
    }

    private struct ResolvedRexHelperLink: Sendable {
        let helperHost: any HostHelperHost
        let services: any HostServices
        let socket: RexSocket?
        let ephemeralTransport: (any HerdrCoreTransport)?
    }

    @inline(never)
    private func resolveRexHelperLink(_ host: Host) async throws -> ResolvedRexHelperLink {
        let projection = hostStates[host.id]?.projection as? RexConsoleProjection
        let fallbackSocket = projection?.host.rexSocket ?? host.rexSocket
        if let live = await liveRexHelperLink(host) {
            return live
        }
        if let usageSession = UsageConnectionSession.current,
            let existing = await usageSession.rexLink(for: host.id)
        {
            return ResolvedRexHelperLink(
                helperHost: existing.helperHost, services: existing.services, socket: existing.socket,
                ephemeralTransport: nil)
        }
        if await waitForSecondFactorSignIns(on: [host.id], endpoints: host.secondFactorEndpoints),
            let live = await liveRexHelperLink(host)
        {
            return live
        }
        let transport = try await connectCore(host)
        if let usageSession = UsageConnectionSession.current {
            await usageSession.storeRex(
                helperHost: transport.hostHelperHost, services: transport.hostServices,
                socket: fallbackSocket, transport: transport, for: host.id)
            return ResolvedRexHelperLink(
                helperHost: transport.hostHelperHost, services: transport.hostServices,
                socket: fallbackSocket, ephemeralTransport: nil)
        }
        return ResolvedRexHelperLink(
            helperHost: transport.hostHelperHost, services: transport.hostServices,
            socket: fallbackSocket, ephemeralTransport: transport)
    }

    private func liveRexHelperLink(_ host: Host) async -> ResolvedRexHelperLink? {
        guard let session = (hostStates[host.id]?.projection as? RexConsoleProjection)?.session,
            let live = (try? await session.withConnection({ connection -> RexHelperLink? in
                guard await connection.transport.isConnected,
                    let helperHost = connection.transport.hostHelperHost,
                    let services = connection.transport.hostServices
                else { return nil }
                return RexHelperLink(
                    helperHost: helperHost, services: services, socket: connection.transport.socket)
            })) ?? nil
        else { return nil }
        return ResolvedRexHelperLink(
            helperHost: live.helperHost, services: live.services, socket: live.socket,
            ephemeralTransport: nil)
    }

    fileprivate func withRexHelperConnection<Value: Sendable>(
        _ host: Host,
        _ operation: @escaping @Sendable (any HostHelperHost, any HostServices, RexSocket?) async throws -> Value
    ) async throws -> Value {
        let erased = try await withRexHelperConnectionErased(host) { helperHost, services, socket in
            ErasedSendable(try await operation(helperHost, services, socket))
        }
        return try erased.unwrap(as: Value.self)
    }

    @inline(never)
    private func withRexHelperConnectionErased(
        _ host: Host,
        _ operation: @escaping @Sendable (any HostHelperHost, any HostServices, RexSocket?) async throws -> ErasedSendable
    ) async throws -> ErasedSendable {
        let resolved = try await resolveRexHelperLink(host)
        do {
            let value = try await operation(resolved.helperHost, resolved.services, resolved.socket)
            if let transport = resolved.ephemeralTransport { try? await transport.close() }
            return value
        } catch {
            if let transport = resolved.ephemeralTransport { try? await transport.close() }
            throw error
        }
    }

    @inline(never)
    private func resolveCoreConnection(_ host: Host) async throws -> (transport: any HerdrCoreTransport, shouldClose: Bool) {
        if let live = await liveCoreTransport(host) {
            return (live, false)
        }
        if let usageSession = UsageConnectionSession.current,
            let existing = await usageSession.core(for: host.id)
        {
            return (existing, false)
        }
        if await waitForSecondFactorSignIns(on: [host.id], endpoints: host.secondFactorEndpoints),
            let live = await liveCoreTransport(host)
        {
            return (live, false)
        }
        let transport = try await connectCore(host)
        if let usageSession = UsageConnectionSession.current {
            await usageSession.storeCore(transport, for: host.id)
            return (transport, false)
        }
        return (transport, true)
    }

    private func liveCoreTransport(_ host: Host) async -> (any HerdrCoreTransport)? {
        guard let session = (hostStates[host.id]?.projection as? HerdrCoreConsoleProjection)?.session,
            let live = try? await session.withTransport({ $0 }), await live.isConnected
        else { return nil }
        return live
    }

    fileprivate func withCoreConnection<Value: Sendable>(
        _ host: Host,
        _ operation: @escaping @Sendable (any HerdrCoreTransport) async throws -> Value
    ) async throws -> Value {
        let erased = try await withCoreConnectionErased(host) { transport in
            ErasedSendable(try await operation(transport))
        }
        return try erased.unwrap(as: Value.self)
    }

    @inline(never)
    private func withCoreConnectionErased(
        _ host: Host,
        _ operation: @escaping @Sendable (any HerdrCoreTransport) async throws -> ErasedSendable
    ) async throws -> ErasedSendable {
        let (transport, shouldClose) = try await resolveCoreConnection(host)
        do {
            let value = try await operation(transport)
            if shouldClose { try? await transport.close() }
            return value
        } catch {
            if shouldClose { try? await transport.close() }
            throw error
        }
    }

    @inline(never)
    private func resolveTmuxConnection(_ host: Host) async throws -> (transport: any TmuxTransport, shouldClose: Bool) {
        if let live = await liveTmuxTransport(host) {
            return (live, false)
        }
        if let usageSession = UsageConnectionSession.current,
            let existing = await usageSession.tmux(for: host.id)
        {
            return (existing, false)
        }
        if await waitForSecondFactorSignIns(on: [host.id], endpoints: host.secondFactorEndpoints),
            let live = await liveTmuxTransport(host)
        {
            return (live, false)
        }
        let transport = try await connectTmux(host)
        if let usageSession = UsageConnectionSession.current {
            await usageSession.storeTmux(transport, for: host.id)
            return (transport, false)
        }
        return (transport, true)
    }

    private func liveTmuxTransport(_ host: Host) async -> (any TmuxTransport)? {
        guard let session = (hostStates[host.id]?.projection as? TmuxConsoleProjection)?.session,
            let live = try? await session.withTransport({ $0 }), await live.isConnected
        else { return nil }
        return live
    }

    fileprivate func withTmuxConnection<Value: Sendable>(
        _ host: Host,
        _ operation: @escaping @Sendable (any TmuxTransport) async throws -> Value
    ) async throws -> Value {
        let erased = try await withTmuxConnectionErased(host) { transport in
            ErasedSendable(try await operation(transport))
        }
        return try erased.unwrap(as: Value.self)
    }

    @inline(never)
    private func withTmuxConnectionErased(
        _ host: Host,
        _ operation: @escaping @Sendable (any TmuxTransport) async throws -> ErasedSendable
    ) async throws -> ErasedSendable {
        let (transport, shouldClose) = try await resolveTmuxConnection(host)
        do {
            let value = try await operation(transport)
            if shouldClose { try? await transport.close() }
            return value
        } catch {
            if shouldClose { try? await transport.close() }
            throw error
        }
    }

    package func liveHostHelperConnection(
        for machine: HostMachine.ID,
        preferring hostID: Host.ID? = nil
    ) async -> (any HostHelperConnection)? {
        if let live = await liveHostHelperConnectionNow(for: machine, preferring: hostID) {
            return live
        }
        guard await waitForSecondFactorSignIns(on: machine) else { return nil }
        return await liveHostHelperConnectionNow(for: machine, preferring: hostID)
    }

    package func liveDetectionConnection(
        for machine: HostMachine.ID,
        preferring hostID: Host.ID? = nil
    ) async -> (any ServerKindDetectionConnection)? {
        if let helper = await liveHostHelperConnection(for: machine, preferring: hostID),
            let connection = helper.hostServices as? any ServerKindDetectionConnection
        {
            return BorrowedDetectionConnection(base: connection)
        }
        for candidate in catalog
        where candidate.serverKind == .herdrTUI && HostMachine.Connection(candidate) == machine
            && hostStatuses[candidate.id] == .connected
        {
            guard let projection = hostStates[candidate.id]?.projection,
                let live = (try? await projection.withNotificationTransport({ transport in
                    transport as? any ServerKindDetectionConnection
                })) ?? nil
            else { continue }
            return BorrowedDetectionConnection(base: live)
        }
        return nil
    }

    private func waitForSecondFactorSignIns(on machine: HostMachine.ID) async -> Bool {
        let members = catalog.filter { HostMachine.Connection($0) == machine }
        guard let host = members.first else { return false }
        return await waitForSecondFactorSignIns(on: members.map(\.id), endpoints: host.secondFactorEndpoints)
    }

    private func waitForSecondFactorSignIns(
        on hostIDs: [Host.ID], endpoints: Set<SecondFactorEndpoint>
    ) async -> Bool {
        guard await KeyboardInteractivePrompts.shared.waitForSignIns(to: endpoints) else { return false }
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while ContinuousClock.now < deadline, !Task.isCancelled,
            hostIDs.contains(where: { id in
                switch hostStatuses[id] {
                case .connecting, .reconnecting: true
                default: false
                }
            })
        {
            try? await Task.sleep(for: .milliseconds(200))
        }
        return true
    }

    private func liveHostHelperConnectionNow(
        for machine: HostMachine.ID,
        preferring hostID: Host.ID?
    ) async -> (any HostHelperConnection)? {
        var candidates = catalog.filter { HostMachine.Connection($0) == machine }
        if let hostID, let index = candidates.firstIndex(where: { $0.id == hostID }), index != 0 {
            let preferred = candidates.remove(at: index)
            candidates.insert(preferred, at: 0)
        }
        for candidate in candidates {
            switch candidate.serverKind {
            case .herdrCore:
                if let session = (hostStates[candidate.id]?.projection as? HerdrCoreConsoleProjection)?.session,
                    let live = try? await session.withTransport({ $0 }),
                    await live.isConnected
                {
                    return BorrowedHostHelperConnection(
                        hostServices: live.hostServices,
                        hostHelperHost: live.hostHelperHost)
                }
            case .tmux:
                if let session = (hostStates[candidate.id]?.projection as? TmuxConsoleProjection)?.session,
                    let live = try? await session.withTransport({ $0 }),
                    await live.isConnected
                {
                    return BorrowedHostHelperConnection(
                        hostServices: live.hostServices,
                        hostHelperHost: live.hostHelperHost)
                }
            case .rex:
                if let session = (hostStates[candidate.id]?.projection as? RexConsoleProjection)?.session,
                    let live = (try? await session.withConnection({ connection -> BorrowedHostHelperConnection? in
                        guard await connection.transport.isConnected,
                            let helperHost = connection.transport.hostHelperHost,
                            let services = connection.transport.hostServices
                        else { return nil }
                        return BorrowedHostHelperConnection(
                            hostServices: services,
                            hostHelperHost: helperHost)
                    })) ?? nil
                {
                    return live
                }
            case .herdrTUI, .unconfirmed:
                continue
            }
        }
        return nil
    }
}

extension ConsoleStore {
    /// A core Host's connection, from the catalog's credentials. As for the
    /// session factory, a key that still needs trusting is declined.
    package static func sshCoreConnector(
        connector: any TransportConnector = SSHTransportConnector(),
        knownHosts: any KnownHostsStore = UserDefaultsKnownHostsStore.shared,
        credentials: HostCredentialsProvider = HostCredentialsProvider(),
        overlays: any OverlayRouteResolver = OverlayRouteDefaults.current()
    ) -> @Sendable (Host) async throws -> any HerdrCoreTransport {
        { host in
            try await connector.connectCore(
                settings: consoleSettings(
                    for: host, knownHosts: knownHosts, credentials: credentials, overlays: overlays))
        }
    }

    /// The tmux Hosts' equivalent, with the same trust rules.
    package static func sshTmuxConnector(
        connector: any TransportConnector = SSHTransportConnector(),
        knownHosts: any KnownHostsStore = UserDefaultsKnownHostsStore.shared,
        credentials: HostCredentialsProvider = HostCredentialsProvider(),
        overlays: any OverlayRouteResolver = OverlayRouteDefaults.current()
    ) -> @Sendable (Host) async throws -> any TmuxTransport {
        { host in
            try await connector.connectTmux(
                settings: consoleSettings(
                    for: host, knownHosts: knownHosts, credentials: credentials, overlays: overlays))
        }
    }

    /// A Host's connection for a port preview, with the same trust rules.
    package static func sshPortPreviewConnector(
        connector: any TransportConnector = SSHTransportConnector(),
        knownHosts: any KnownHostsStore = UserDefaultsKnownHostsStore.shared,
        credentials: HostCredentialsProvider = HostCredentialsProvider(),
        overlays: any OverlayRouteResolver = OverlayRouteDefaults.current()
    ) -> @Sendable (Host) async throws -> any PortPreviewConnection {
        { host in
            try await connector.connectForPortPreview(
                settings: consoleSettings(
                    for: host, knownHosts: knownHosts, credentials: credentials, overlays: overlays))
        }
    }

    /// Which of a Host's routes, by index, reaches it now, under the
    /// Console's trust rules: a key that still needs trusting is declined
    /// (ADR 0058).
    package static func sshRouteProbe(
        connector: any TransportConnector = SSHTransportConnector(),
        knownHosts: any KnownHostsStore = UserDefaultsKnownHostsStore.shared,
        credentials: HostCredentialsProvider = HostCredentialsProvider(),
        overlays: any OverlayRouteResolver = OverlayRouteDefaults.current()
    ) -> @Sendable (Host, [Int]) async -> Int? {
        { host, candidates in
            guard
                let settings = try? consoleSettings(
                    for: host, knownHosts: knownHosts, credentials: credentials, overlays: overlays)
            else { return nil }
            return await connector.reachableRoute(among: candidates, settings: settings)
        }
    }

    /// The production session factory: SSH transports built from the Host
    /// catalog's credentials. TOFU is restricted to already-trusted
    /// fingerprints; the Console never prompts.
    package static func sshSessionFactory(
        connector: any TransportConnector = SSHTransportConnector(),
        knownHosts: any KnownHostsStore = UserDefaultsKnownHostsStore.shared,
        credentials: HostCredentialsProvider = HostCredentialsProvider(),
        overlays: any OverlayRouteResolver = OverlayRouteDefaults.current()
    ) -> @Sendable (Host, [EventSubscription]) -> EventsSession {
        { host, subscriptions in
            EventsSession(subscriptions: subscriptions) {
                try await connector.connect(
                    settings: consoleSettings(
                        for: host, knownHosts: knownHosts, credentials: credentials, overlays: overlays))
            }
        }
    }

    /// The herdr-core Hosts' equivalent, with the same trust rules.
    package static func coreSessionFactory(
        connector: any TransportConnector = SSHTransportConnector(),
        knownHosts: any KnownHostsStore = UserDefaultsKnownHostsStore.shared,
        credentials: HostCredentialsProvider = HostCredentialsProvider(),
        overlays: any OverlayRouteResolver = OverlayRouteDefaults.current()
    ) -> @Sendable (Host) -> HerdrCoreHostSession {
        { host in
            HerdrCoreHostSession {
                try await connector.connectCore(
                    settings: consoleSettings(
                        for: host, knownHosts: knownHosts, credentials: credentials, overlays: overlays))
            }
        }
    }

    /// The tmux Hosts' equivalent, with the same trust rules. Each connection
    /// starts from the paths the session holds, which it keeps as they move.
    package static func tmuxSessionFactory(
        connector: any TransportConnector = SSHTransportConnector(),
        knownHosts: any KnownHostsStore = UserDefaultsKnownHostsStore.shared,
        credentials: HostCredentialsProvider = HostCredentialsProvider(),
        overlays: any OverlayRouteResolver = OverlayRouteDefaults.current()
    ) -> @Sendable (Host) -> TmuxHostSession {
        { host in
            TmuxHostSession(storedPaths: host.storedTmuxPaths) { paths in
                var settings = try consoleSettings(
                    for: host, knownHosts: knownHosts, credentials: credentials, overlays: overlays)
                settings.tmuxPaths = paths
                return try await connector.connectTmux(settings: settings)
            }
        }
    }

    /// The Rex Hosts' equivalent, with the same trust rules. Each connection
    /// starts from the socket the session holds: the catalog's, then the one
    /// a connection found.
    package static func rexSessionFactory(
        connector: any TransportConnector = SSHTransportConnector(),
        knownHosts: any KnownHostsStore = UserDefaultsKnownHostsStore.shared,
        credentials: HostCredentialsProvider = HostCredentialsProvider(),
        overlays: any OverlayRouteResolver = OverlayRouteDefaults.current()
    ) -> @Sendable (Host) -> RexHostSession {
        { host in
            RexHostSession(storedSocket: host.rexSocket) { socket, previous in
                var settings = try consoleSettings(
                    for: host, knownHosts: knownHosts, credentials: credentials, overlays: overlays)
                settings.rexSocket = socket
                return try await connector.connectRex(settings: settings, resuming: previous)
            }
        }
    }

    nonisolated private static func consoleSettings(
        for host: Host, knownHosts: any KnownHostsStore, credentials: HostCredentialsProvider,
        overlays: any OverlayRouteResolver
    ) throws -> SSHTransportSettings {
        let resolved: SSHCredentials
        do {
            resolved = try credentials.credentials(for: host)
        } catch HostCredentialsError.passwordNotSet {
            throw TransportError.authenticationFailed
        } catch {
            if let failure = TransportError(credentialStoreError: error) {
                throw failure
            }
            throw error
        }
        let policy = HostKeyPolicy(knownHosts: knownHosts) { _ in false }
            .answeringKeyboardInteractive(hostName: host.displayName)
        return SSHTransportSettings(
            host: host,
            credentials: resolved,
            hostKeyPolicy: policy,
            overlays: overlays)
    }
}

// MARK: - gh on the Hosts (ADR 0065)
extension ConsoleStore: GitHubHostAccess {
    package func isConnected(_ recordID: Host.ID) -> Bool {
        hostStatuses[recordID] == .connected && hostStates[recordID]?.projection != nil
    }

    /// A Rex Host reached by a Windows named pipe (ADR 0049) is one from
    /// its record: its connection reports no platform of its own.
    package func isNativeWindows(_ recordID: Host.ID) -> Bool {
        catalog.first(where: { $0.id == recordID })?.rexSocket?.isWindowsPipe == true
            || hostPlatforms[recordID] == .nativeWindows
            || hostCoreKernels[recordID] == HerdrCoreLocator.windowsKernel
    }

    /// Straight to the desktop session on a connection whose gh needed it
    /// before; the exec first otherwise. A write is sent once. git always
    /// tries the exec first and leaves the route as it was: a fetch over
    /// ssh, or of a public repository, needs no desktop session where gh
    /// does.
    package func runGitHub(_ request: GitHubCLIRequest, on recordID: Host.ID) async throws -> GitHubCLIOutcome {
        let projection = try projection(for: recordID)
        let generation = projection.transportGeneration
        let isGH = request.program == .gh
        let mode: GitHubCLIScript.Mode = isGH && gitHubDesktopRoutes[recordID] == generation ? .desktop : .auto
        let nonce = GitProbe.makeNonce()
        let result = try await projection.runGitHubScript(
            GitHubCLIScript.script(for: request, mode: mode, nonce: nonce), isMutation: request.isMutation)
        guard let outcome = GitHubCLIOutcome(stdout: result.stdout, nonce: nonce) else {
            throw GitHubCLIError.unreadableOutput
        }
        guard isGH, hostStates[recordID]?.projection === projection else { return outcome }
        switch outcome.run?.route {
        case .ran(.desktop):
            gitHubDesktopRoutes[recordID] = generation
        case .ran(.exec), .desktopUnavailable:
            gitHubDesktopRoutes[recordID] = nil
        case .desktopTimedOut, .failed, nil:
            break
        }
        return outcome
    }

    package func runGitHubSeamScript(_ script: Data, on recordID: Host.ID) async throws -> GitExecResult {
        try await projection(for: recordID).runGitHubScript(script, isMutation: false)
    }

    package func forgetGitHubRoutes(_ recordIDs: [Host.ID]) {
        for id in recordIDs { gitHubDesktopRoutes[id] = nil }
    }

    /// The Agents GitHub's Send to Agent offers on a Host: the live ones on
    /// any of its Servers whose Composer can send.
    package func gitHubSendTargets(on records: [Host.ID]) -> [ConsoleAgent] {
        agents.filter { agent in
            records.contains(agent.hostID) && !isSavedChat(agent.id) && capabilities(for: agent.hostID).composerSend
        }
    }
}

extension ConsoleStore {
    package func bookmarkableConversation(of agent: ConsoleAgent) async -> ResumableConversation? {
        guard let id = await conversationHolders(on: agent.hostID).first(where: { $0.value.id == agent.id })?.key,
            let separator = id.firstIndex(of: ":"),
            let program = ResumableProgram(rawValue: String(id[..<separator]))
        else { return nil }
        return ResumableConversation(
            program: program, sessionID: String(id[id.index(after: separator)...]), directory: agent.directory)
    }

    @discardableResult
    package func bookmarkConversation(of agent: ConsoleAgent) async -> Bool {
        guard let host = hostStates[agent.hostID]?.projection.host,
            let conversation = await bookmarkableConversation(of: agent)
        else {
            enqueueOutcomeNotice(
                ConsoleOutcomeNotice(
                    title: String(localized: "Couldn't Bookmark"),
                    message: String(
                        localized: "Heeler can't tell which conversation this Agent is in yet. Try again once it has answered.")))
            return false
        }
        bookmarks.add(conversation, on: HostMachine.Connection(host))
        return true
    }

    package func chatTranscriptAdapter(for program: ChatProgram) -> ChatTranscriptAdapter? {
        chatAdapter(program)
    }

    package func knowsHostPlatform(_ hostID: Host.ID) -> Bool {
        chatPlatform(on: hostID) != nil
    }

    package func readsConversations(of program: ChatProgram, on hostID: Host.ID) -> Bool {
        let capabilities = capabilities(for: hostID)
        guard capabilities.offersChat(for: program) else { return false }
        return AgentChatAvailability.reads(
            program, platform: chatPlatform(on: hostID),
            readsChatOnNativeWindows: readsChatOnNativeWindows(on: hostID, capabilities),
            hasAdapter: { chatAdapter($0) != nil })
    }

    package func conversationHolders(on hostID: Host.ID) async -> [ResumableConversation.ID: ConsoleAgent] {
        guard let projection = hostStates[hostID]?.projection else { return [:] }
        let host = projection.host
        let coreScope = projection.usesProcessBoundChat ? projection.chatCacheScope : nil
        var holders: [ResumableConversation.ID: ConsoleAgent] = [:]
        for row in projection.agentsByPane.values {
            guard let chatProgram = ChatProgram(rawValue: row.agent.kind) else { continue }
            let program = ResumableProgram(chatProgram)
            var sessions: [String] = []
            if program == .agy, let root = agyTitles.rootConversationID(for: row) { sessions.append(root) }
            let followed = chatStores[row.id]?.followedConversation
            if let followed, followed.program == chatProgram {
                sessions.append(followed.draftSessionID)
            }
            let left = switchedAway(of: row)
            for session in [row.agent.agentSession, standingResumeSeed(for: row)] {
                if case .bound(let reported) = ConversationReference.resolve(session), reported.program == chatProgram,
                    reported != left
                {
                    sessions.append(reported.draftSessionID)
                }
            }
            if !projection.usesProcessBoundChat || (coreScope != nil && followed == nil),
                case .bound(let cached) = ConversationReference.resolve(
                    await cachedChats.cachedSession(for: row.agent, on: host, coreScope: coreScope)),
                cached.program == chatProgram, cached != switchedAway(of: row)
            {
                sessions.append(cached.draftSessionID)
            }
            for session in sessions {
                let id = ResumableConversation(
                    program: program, sessionID: ConversationReference.canonicalUUID(session) ?? session
                ).id
                if holders[id] == nil { holders[id] = row }
            }
        }
        return holders
    }
}

private actor HostIntegrationReadCache {
    struct HelperKey: Hashable, Sendable {
        let machine: HostMachine.Connection
        let generation: UInt64
    }

    struct PluginKey: Hashable, Sendable {
        let hostID: Host.ID
        let generation: UInt64
    }

    private static let pluginTTL: Duration = .seconds(60)
    private static let helperTTL: Duration = .seconds(5)
    private var helperInFlight: [HelperKey: (id: UUID, task: Task<HostHelperReading?, any Error>)] = [:]
    private var recentHelpers: [HostMachine.ID: (reading: HostHelperReading, notedAt: ContinuousClock.Instant)] = [:]
    private var resolvedPlugins: [PluginKey: (plugin: AgentUsageStore.ResolvedPlugin, resolvedAt: ContinuousClock.Instant)] = [:]
    private var pluginEpochs: [Host.ID: UInt64] = [:]

    func coalesceHostHelper(
        key: HelperKey,
        fetch: @escaping @Sendable () async throws -> HostHelperReading?
    ) async throws -> HostHelperReading? {
        if let cached = recentHelpers[key.machine], cached.notedAt.duration(to: .now) < Self.helperTTL {
            return cached.reading
        }
        if let existing = helperInFlight[key] {
            return try await existing.task.value
        }
        let id = UUID()
        let task = Task { try await fetch() }
        helperInFlight[key] = (id, task)
        defer {
            if helperInFlight[key]?.id == id {
                helperInFlight[key] = nil
            }
        }
        return try await task.value
    }

    func storeHelper(
        _ reading: HostHelperReading,
        for machine: HostMachine.ID,
        invalidatingPluginsFor hostIDs: Set<Host.ID>
    ) {
        for hostID in hostIDs {
            pluginEpochs[hostID, default: 0] &+= 1
        }
        resolvedPlugins = resolvedPlugins.filter { !hostIDs.contains($0.key.hostID) }
        helperInFlight = helperInFlight.filter { $0.key.machine != machine }
        recentHelpers[machine] = (reading, .now)
    }

    func resolvedPlugin(for key: PluginKey) -> (plugin: AgentUsageStore.ResolvedPlugin?, epoch: UInt64) {
        let epoch = pluginEpochs[key.hostID, default: 0]
        guard let entry = resolvedPlugins[key], entry.resolvedAt.duration(to: .now) < Self.pluginTTL else {
            return (nil, epoch)
        }
        return (entry.plugin, epoch)
    }

    func storeResolvedPlugin(_ plugin: AgentUsageStore.ResolvedPlugin?, for key: PluginKey, ifEpoch epoch: UInt64) {
        guard pluginEpochs[key.hostID, default: 0] == epoch else { return }
        if let plugin {
            resolvedPlugins[key] = (plugin, .now)
        } else {
            resolvedPlugins[key] = nil
        }
    }

    @discardableResult
    func invalidatePlugin(for hostID: Host.ID) -> Bool {
        pluginEpochs[hostID, default: 0] &+= 1
        let before = resolvedPlugins.count
        resolvedPlugins = resolvedPlugins.filter { $0.key.hostID != hostID }
        return resolvedPlugins.count != before
    }

    @discardableResult
    func reconcilePlugin(_ reported: AgentUsageStore.ResolvedPlugin?, for hostID: Host.ID) -> Bool {
        let matching = resolvedPlugins.filter { $0.key.hostID == hostID }
        guard !matching.isEmpty else { return false }
        let differs = matching.values.contains { $0.plugin != reported }
        guard differs else { return false }
        pluginEpochs[hostID, default: 0] &+= 1
        resolvedPlugins = resolvedPlugins.filter { $0.key.hostID != hostID }
        return true
    }

    func invalidate(hostID: Host.ID, machine: HostMachine.ID? = nil) {
        pluginEpochs[hostID, default: 0] &+= 1
        resolvedPlugins = resolvedPlugins.filter { $0.key.hostID != hostID }
        if let machine {
            helperInFlight = helperInFlight.filter { $0.key.machine != machine }
            recentHelpers[machine] = nil
        }
    }

    func invalidate(machine: HostMachine.ID, hostIDs: Set<Host.ID>) {
        for hostID in hostIDs {
            pluginEpochs[hostID, default: 0] &+= 1
        }
        resolvedPlugins = resolvedPlugins.filter { !hostIDs.contains($0.key.hostID) }
        helperInFlight = helperInFlight.filter { $0.key.machine != machine }
        recentHelpers[machine] = nil
    }

    func invalidateAll() {
        for hostID in Set(resolvedPlugins.keys.map(\.hostID)).union(pluginEpochs.keys) {
            pluginEpochs[hostID, default: 0] &+= 1
        }
        resolvedPlugins.removeAll()
        helperInFlight.removeAll()
        recentHelpers.removeAll()
    }
}

private struct BorrowedHostHelperConnection: HostHelperConnection {
    let hostServices: any HostServices
    let hostHelperHost: any HostHelperHost

    func close() async throws {}
}

private struct BorrowedDetectionConnection: ServerKindDetectionConnection {
    let base: any ServerKindDetectionConnection

    func corePlatform() async throws -> HostPlatform {
        try await base.corePlatform()
    }

    func runServerKindDetection(_ script: Data) async throws -> GitExecResult {
        try await base.runServerKindDetection(script)
    }

    func runWindowsCommand(_ command: String, for purpose: WindowsHostExec) async throws -> GitExecResult {
        try await base.runWindowsCommand(command, for: purpose)
    }

    func close() async throws {}
}

private struct CoalescingNotificationFiles: HostNotificationFiles {
    let base: any HostNotificationFiles
    let cache: HostIntegrationReadCache
    let helperKey: HostIntegrationReadCache.HelperKey

    func readNotificationRegistration() async throws -> Data? {
        try await base.readNotificationRegistration()
    }

    func replaceNotificationRegistration(_ contents: Data) async throws {
        try await base.replaceNotificationRegistration(contents)
    }

    func readNotificationConfig() async throws -> Data? {
        try await base.readNotificationConfig()
    }

    func replaceNotificationConfig(_ contents: Data) async throws {
        try await base.replaceNotificationConfig(contents)
    }

    func readAgentUsage(
        timeZone: String, claudeLimits: Bool, codexLimits: Bool, agyLimits: Bool, pluginRoot: String
    ) async throws -> AgentUsageReport {
        try await base.readAgentUsage(
            timeZone: timeZone, claudeLimits: claudeLimits, codexLimits: codexLimits,
            agyLimits: agyLimits, pluginRoot: pluginRoot)
    }

    func readAgentUsage(
        timeZone: String, claudeLimits: Bool, codexLimits: Bool, agyLimits: Bool,
        forceRefresh: Bool, pluginRoot: String
    ) async throws -> AgentUsageReport {
        try await base.readAgentUsage(
            timeZone: timeZone, claudeLimits: claudeLimits, codexLimits: codexLimits,
            agyLimits: agyLimits, forceRefresh: forceRefresh, pluginRoot: pluginRoot)
    }

    func readUsageLimitsSnapshot(cachedRuntimeDirectory: String?) async throws -> AgentUsageLimitsSnapshot? {
        try await base.readUsageLimitsSnapshot(cachedRuntimeDirectory: cachedRuntimeDirectory)
    }

    func readAgentUsageLimits(
        timeZone: String, claudeLimits: Bool, codexLimits: Bool, agyLimits: Bool,
        forceRefresh: Bool, pluginRoot: String
    ) async throws -> AgentUsageLimitsSnapshot? {
        try await base.readAgentUsageLimits(
            timeZone: timeZone, claudeLimits: claudeLimits, codexLimits: codexLimits,
            agyLimits: agyLimits, forceRefresh: forceRefresh, pluginRoot: pluginRoot)
    }

    func cachedUsageRuntimeDirectory() async -> String? {
        await base.cachedUsageRuntimeDirectory()
    }

    func readUsageAccountFile() async throws -> Data? {
        try await base.readUsageAccountFile()
    }

    func replaceUsageAccountFile(_ contents: Data) async throws {
        try await base.replaceUsageAccountFile(contents)
    }

    func readHostHelper() async throws -> HostHelperReading? {
        try await cache.coalesceHostHelper(key: helperKey) { [base] in
            try await base.readHostHelper()
        }
    }

    func replaceSeenMarks(_ contents: Data, keyID: String) async throws {
        try await base.replaceSeenMarks(contents, keyID: keyID)
    }

    func removeSeenMarks(keyID: String) async throws {
        try await base.removeSeenMarks(keyID: keyID)
    }
}

private actor UsageConnectionSession {
    @TaskLocal static var current: UsageConnectionSession?

    struct RexEntry: Sendable {
        let helperHost: any HostHelperHost
        let services: any HostServices
        let socket: RexSocket?
        let transport: any HerdrCoreTransport
    }

    private var coreTransports: [Host.ID: any HerdrCoreTransport] = [:]
    private var tmuxTransports: [Host.ID: any TmuxTransport] = [:]
    private var rexEntries: [Host.ID: RexEntry] = [:]

    static func run(_ body: @MainActor () async -> Void) async {
        if current != nil {
            await body()
            return
        }
        let session = UsageConnectionSession()
        await $current.withValue(session) {
            await body()
        }
        await session.closeAll()
    }

    func core(for hostID: Host.ID) async -> (any HerdrCoreTransport)? {
        guard let transport = coreTransports[hostID] else { return nil }
        if await transport.isConnected { return transport }
        coreTransports.removeValue(forKey: hostID)
        try? await transport.close()
        return nil
    }

    func storeCore(_ transport: any HerdrCoreTransport, for hostID: Host.ID) async {
        if let previous = coreTransports.updateValue(transport, forKey: hostID) {
            try? await previous.close()
        }
    }

    func tmux(for hostID: Host.ID) async -> (any TmuxTransport)? {
        guard let transport = tmuxTransports[hostID] else { return nil }
        if await transport.isConnected { return transport }
        tmuxTransports.removeValue(forKey: hostID)
        try? await transport.close()
        return nil
    }

    func storeTmux(_ transport: any TmuxTransport, for hostID: Host.ID) async {
        if let previous = tmuxTransports.updateValue(transport, forKey: hostID) {
            try? await previous.close()
        }
    }

    func rexLink(for hostID: Host.ID) async -> RexEntry? {
        guard let entry = rexEntries[hostID] else { return nil }
        if await entry.transport.isConnected { return entry }
        rexEntries.removeValue(forKey: hostID)
        try? await entry.transport.close()
        return nil
    }

    func storeRex(
        helperHost: any HostHelperHost, services: any HostServices, socket: RexSocket?,
        transport: any HerdrCoreTransport, for hostID: Host.ID
    ) async {
        let entry = RexEntry(helperHost: helperHost, services: services, socket: socket, transport: transport)
        if let previous = rexEntries.updateValue(entry, forKey: hostID) {
            try? await previous.transport.close()
        }
    }

    func closeAll() async {
        let cores = Array(coreTransports.values)
        let tmuxes = Array(tmuxTransports.values)
        let rexes = Array(rexEntries.values)
        coreTransports.removeAll()
        tmuxTransports.removeAll()
        rexEntries.removeAll()
        for transport in cores { try? await transport.close() }
        for transport in tmuxes { try? await transport.close() }
        for entry in rexes { try? await entry.transport.close() }
    }
}

extension ConsoleStore {
    package nonisolated static func accountDirectory(
        fromTranscriptRoot transcriptRoot: String?, for program: ChatProgram
    ) -> String? {
        guard let root = normalizedTranscriptRoot(transcriptRoot) else { return nil }
        switch program {
        case .claude, .codex, .grok, .agy:
            return root
        case .pi, .omp:
            if root.hasSuffix("/sessions"), root.count > "/sessions".count {
                return String(root.dropLast("/sessions".count))
            }
            return root
        case .opencode, .droid, .devin, .amp:
            return nil
        }
    }

    private func recordHostHome(_ raw: String, for hostID: Host.ID) {
        guard let normalized = Self.normalizedTranscriptRoot(raw) else { return }
        hostStates[hostID]?.homeDirectory = normalized
    }

    package nonisolated static func isDefaultAccountDirectory(
        _ directory: String, for program: ChatProgram, hostHome: String? = nil
    ) -> Bool {
        let suffix: String
        switch program {
        case .claude: suffix = ".claude"
        case .codex: suffix = ".codex"
        case .grok: suffix = ".grok"
        case .pi: suffix = ".pi/agent"
        case .omp: suffix = ".omp/agent"
        case .agy: suffix = AgyTranscriptLocator.defaultRoot
        case .opencode, .droid, .devin, .amp: return true
        }
        if directory == "~/" + suffix { return true }
        if let home = normalizedTranscriptRoot(hostHome) {
            return directory == RemoteFilePath.join(home, suffix)
        }
        return directory.hasSuffix("/" + suffix)
    }

    private func stashAccountDirectory(for row: ConsoleAgent, program: ChatProgram) -> String? {
        let hostHome = hostStates[row.hostID]?.homeDirectory
        if let seededRoot = endedResumes.seed(for: row.id)?.transcriptRoot,
            let directory = Self.accountDirectory(fromTranscriptRoot: seededRoot, for: program)
        {
            return Self.isDefaultAccountDirectory(directory, for: program, hostHome: hostHome) ? nil : directory
        }
        if let chatRoot = chatStores[row.id]?.knownTranscriptRoot,
            let directory = Self.accountDirectory(fromTranscriptRoot: chatRoot, for: program),
            !Self.isDefaultAccountDirectory(directory, for: program, hostHome: hostHome)
        {
            return directory
        }
        return nil
    }

    private func cachedStashConversation(
        from session: AgentSessionInfo?,
        for row: ConsoleAgent,
        program chatProgram: ChatProgram
    ) -> ResumableConversation? {
        guard case .bound(let cached) = ConversationReference.resolve(session),
            cached.program == chatProgram,
            cached != switchedAway(of: row)
        else { return nil }
        return ResumableConversation(
            program: ResumableProgram(chatProgram),
            sessionID: ConversationReference.canonicalUUID(cached.draftSessionID) ?? cached.draftSessionID,
            directory: row.directory,
            accountDirectory: stashAccountDirectory(for: row, program: chatProgram))
    }

    private func synchronousStashConversation(for row: ConsoleAgent) -> ResumableConversation? {
        guard listsConversationsInResume(of: row),
            let chatProgram = ChatProgram(rawValue: row.agent.kind)
        else { return nil }
        if let first = synchronousConversations(for: row).first {
            return first
        }
        guard let projection = hostStates[row.hostID]?.projection else { return nil }
        let followed = chatStores[row.id]?.followedConversation
        let coreScope = projection.usesProcessBoundChat ? projection.chatCacheScope : nil
        guard !projection.usesProcessBoundChat || (coreScope != nil && followed == nil) else { return nil }
        let cached = cachedChats.loadedCachedSession(for: row.agent, on: projection.host, coreScope: coreScope)
        return cachedStashConversation(from: cached, for: row, program: chatProgram)
    }

    private func resolvedStashConversation(for row: ConsoleAgent) async -> ResumableConversation? {
        guard listsConversationsInResume(of: row),
            let chatProgram = ChatProgram(rawValue: row.agent.kind)
        else { return nil }
        if let first = synchronousConversations(for: row).first {
            return first
        }
        guard let projection = hostStates[row.hostID]?.projection else { return nil }
        let followed = chatStores[row.id]?.followedConversation
        let coreScope = projection.usesProcessBoundChat ? projection.chatCacheScope : nil
        guard !projection.usesProcessBoundChat || (coreScope != nil && followed == nil) else { return nil }
        let cached = await cachedChats.cachedSession(for: row.agent, on: projection.host, coreScope: coreScope)
        return cachedStashConversation(from: cached, for: row, program: chatProgram)
    }

    package func stashableCount(for agents: [ConsoleAgent]) -> Int {
        let liveAgents = agents.compactMap { rawLiveAgent(for: $0.id) }
        var conversations: [ConsoleAgent.ID: ResumableConversation] = [:]
        for agent in liveAgents {
            if let conversation = synchronousStashConversation(for: agent) {
                conversations[agent.id] = conversation
            }
        }
        return StashPlan.make(agents: liveAgents, conversations: conversations).goes.count
    }

    package func stashPlan(for agents: [ConsoleAgent]) async -> StashPlan {
        for hostID in Set(agents.map(\.hostID)) {
            await resolveHostPlatform(hostID)
            if hostStates[hostID]?.homeDirectory == nil,
                let home = try? await liveChatHostFiles(for: hostID).home()
            {
                recordHostHome(home, for: hostID)
            }
        }
        let liveAgents = agents.compactMap { rawLiveAgent(for: $0.id) }
        var conversations: [ConsoleAgent.ID: ResumableConversation] = [:]
        for agent in liveAgents {
            if let conversation = await resolvedStashConversation(for: agent) {
                conversations[agent.id] = conversation
            }
        }
        return StashPlan.make(agents: liveAgents, conversations: conversations)
    }

    package func beginStash(_ plan: StashPlan, title: String) {
        let hasEligible = plan.goes.contains { item in
            guard let live = rawLiveAgent(for: item.agent.id),
                hostStates[live.hostID]?.projection.host != nil
            else { return false }
            guard live.agent.status != .working,
                live.agent.status != .blocked,
                live.agent.status != .unknown,
                !closingAgentIDs.contains(live.id)
            else { return false }
            return synchronousStashConversation(for: live) != nil || item.conversation != nil
        }
        guard hasEligible else { return }
        commitPendingStashNow()
        if pendingAgentClose != nil { commitPendingAgentCloseNow() }
        var activeDeferred = liveDeferredCloseAgents(from: nonStashDeferredCloseAgents)
        var saved: [StashedAgent] = []
        var closes: [PendingAgentClose] = []
        var extraStaying = 0
        var firstAgent: ConsoleAgent?
        var connection: HostMachine.Connection?
        let stashID = UUID()
        for item in plan.goes {
            guard let live = rawLiveAgent(for: item.agent.id) else { continue }
            if live.agent.status == .working
                || live.agent.status == .blocked
                || live.agent.status == .unknown
                || closingAgentIDs.contains(live.id)
                || closesWorkspaceWithTab(of: live, considering: activeDeferred)
            {
                extraStaying += 1
                continue
            }
            guard let conversation = synchronousStashConversation(for: live) ?? item.conversation else {
                extraStaying += 1
                continue
            }
            if firstAgent == nil {
                guard let host = hostStates[live.hostID]?.projection.host else { continue }
                firstAgent = live
                connection = HostMachine.Connection(host)
            }
            guard let connection else { continue }
            var merged = conversation
            if merged.title == nil, let prior = item.conversation, prior.id == merged.id {
                merged.title = prior.title
            }
            saved.append(StashedAgent(merged, name: live.agent.displayName))
            closes.append(
                PendingAgentClose(
                    agent: live, title: live.agent.displayName, hostConnection: connection,
                    stashID: stashID, conversationIDs: [merged.id]))
            activeDeferred.append(live)
        }
        guard let first = firstAgent, let connection, !closes.isEmpty else { return }
        let stash = Stash(
            id: stashID, hostConnection: connection, serverID: first.hostID, title: title, directory: first.directory,
            createdAt: Date(), agents: saved)
        let pending = PendingStash(
            id: stash.id, stash: stash, closes: closes, stayingCount: plan.stays.count + extraStaying)
        pendingStash = pending
        stashTask?.cancel()
        stashTask = Task { [weak self, deferredCloseSleep, deferredCloseDelay] in
            do {
                try await deferredCloseSleep(deferredCloseDelay)
            } catch {
                return
            }
            guard !Task.isCancelled, let self, self.pendingStash?.id == pending.id else { return }
            self.commitPendingStashNow()
        }
        rebuild()
    }

    package func undoStash() {
        guard pendingStash != nil else { return }
        stashTask?.cancel()
        stashTask = nil
        pendingStash = nil
        rebuild()
    }

    package func commitPendingStashNow() {
        guard let pending = pendingStash else { return }
        stashTask?.cancel()
        stashTask = nil
        pendingStash = nil
        var committedAgents: [StashedAgent] = []
        for (close, saved) in zip(pending.closes, pending.stash.agents) {
            var currentClose = close
            var currentSaved = saved
            if let live = rawLiveAgent(for: close.agent.id),
                let fresh = synchronousStashConversation(for: live)
            {
                var updated = StashedAgent(fresh, name: live.agent.displayName)
                if updated.title == nil, updated.id == saved.id {
                    updated.title = saved.title
                }
                currentSaved = updated
                currentClose.conversationIDs = [updated.id]
            }
            if commitDeferredClose(currentClose, previouslyDone: [], shouldRebuild: false) {
                committedAgents.append(currentSaved)
            }
        }
        if !committedAgents.isEmpty {
            let stash = Stash(
                id: pending.stash.id,
                hostConnection: pending.stash.hostConnection,
                serverID: pending.stash.serverID,
                title: pending.stash.title,
                directory: pending.stash.directory,
                createdAt: pending.stash.createdAt,
                agents: committedAgents)
            stashes.add(stash)
        }
        rebuild()
    }
}
