import Foundation
import HeelerExtensionCore
import HeelerCore
import HeelerChatCore

/// One Host's share of the Console, whichever Server Kind it runs. Each
/// conforming type owns its connection and convergence and fills the Console's
/// models; `ConsoleStore` aggregates what it publishes and forwards Host-scoped
/// actions to it (ADR 0032).
@MainActor
package protocol ConsoleHostProjection: AnyObject, Sendable {
    var host: Host { get }

    // MARK: What the Console's rebuild reads

    var status: EventsSessionStatus? { get }
    var standingFailure: TransportError? { get }
    var latency: Duration? { get }
    var routeID: UUID? { get }
    var syncError: String? { get }
    /// What the connected core inherited, by name only (ADR 0034).
    var leakedEnvironmentNames: Set<String> { get }
    var transportGeneration: UInt64 { get }
    /// Counts the times the projection dropped what Agent detection told it
    /// and a launch uses. An answer from before the last drop is no list to
    /// launch from until the Host is asked again.
    var agentDetectionRevision: UInt64 { get }
    var isAwaitingSnapshot: Bool { get }
    /// Whether input must wait: unlike `isAwaitingSnapshot`, this also covers a
    /// connection replaced without any non-connected status.
    var isAwaitingFreshSnapshot: Bool { get }
    /// Listed Panes whose foreground the Host has yet to say, on a Server
    /// Kind that lists a Pane before it reads what holds it. Whether one
    /// hosts an Agent is not known either way, so a detail open on one waits.
    var panesAwaitingForeground: Set<String> { get }
    var isAwaitingCheckouts: Bool { get }
    /// A slow connection is being probed, so input pauses.
    var isCheckingConnection: Bool { get }
    var workspaces: [ConsoleWorkspace] { get }
    var removedWorktreesByAgent: [ConsoleAgent.ID: WorktreeRemovalReceipt] { get }
    var terminalsByPane: [String: ConsoleTerminal] { get }
    var agentsByPane: [String: ConsoleAgent] { get }
    /// Agents off the list whose program was lost or ended, for a detail open
    /// on one to say so (ADR 0032).
    var departedAgentsByPane: [String: ConsoleAgent] { get }
    /// Display-only metadata for a selected detail during recovery. Never used
    /// as live inventory, and replaced even by an empty fresh snapshot.
    var lastKnownAgentsByPane: [String: ConsoleAgent] { get }
    /// Why each Agent reading Unknown does, by Pane id (ADRs 0034 and 0046).
    var statusExplanations: [String: HerdrCoreStatusExplanation] { get }
    /// What this inventory's Pane ids belong to, on a Host whose ids repeat
    /// under another: a herdr-core Host's core, a tmux Host's server instance.
    /// Nil on a Herdr TUI Host, and before the first one is known.
    var inventoryCore: String? { get }
    var sidebarRevision: UInt64 { get }
    var sidebarLayoutRevision: UInt64 { get }
    var terminalLabelKeys: [String] { get }

    // MARK: What a detail keeps to

    /// Whether an address on this Host can come to mean another Terminal, as a
    /// herdr-core Host's does under another core and a tmux Host's under another
    /// server instance. A detail there keeps to the inventory it opened on.
    var keepsDetailsToInventory: Bool { get }
    /// What an ended terminal says in a detail kept to an inventory this Host
    /// has left (`inventoryCore` moved on).
    var leftInventoryMessage: String { get }
    /// What an action from such a detail throws. Nothing was sent.
    var leftInventoryError: TransportError { get }

    // MARK: Lifecycle

    func start(isActive: Bool)
    func resume() async
    func revalidate() async
    /// Reacts to an OS network path change: probes a live link with a short
    /// deadline, or wakes a `.reconnecting` session out of backoff immediately.
    func handleNetworkPathChange() async
    func suspend() async
    func pauseHealthChecks() async
    func retry() async
    func cancelConnecting() async
    func end()

    // MARK: Inventory

    func refreshTerminalInventory() async
    func refreshSidebarMetadata() async

    // MARK: Host-scoped actions

    func availableAgentKinds() async throws -> [SupportedAgentKind]
    /// The Host's Templates, which only a herdr-core Host has.
    func availableTemplates() async throws -> [AgentTemplate]
    @discardableResult func startTemplate(_ request: TemplateLaunchRequest) async throws -> Agent
    /// How the program at `paneID` ended, once it has for good and the Host still
    /// knows it. A herdr-core Host keeps that; a tmux Host knows only that a
    /// program New Agent just started ended before it showed running.
    func programExit(ofPane paneID: String) -> ProgramExit?
    /// Whether the Agent listed at `paneID` is a launch whose shell has not yet
    /// started its program, which New Agent waits through. Only a tmux Host
    /// tells.
    func isStartingProgram(ofPane paneID: String) -> Bool
    /// The names the Host's live Terminals hold, beyond those its Agents show.
    /// A herdr-core Host refuses to give any of them out again.
    var heldTerminalNames: Set<String> { get }
    @discardableResult func startAgent(_ request: AgentLaunchRequest) async throws -> Agent
    @discardableResult func startAgentInNewWorktree(
        _ request: AgentLaunchRequest, worktree: WorktreeSpec
    ) async throws -> Agent
    @discardableResult func startAgentInNewWorkspace(
        _ request: AgentLaunchRequest, workspace: NewWorkspaceSpec
    ) async throws -> Agent
    func createShellTerminal(
        _ request: ShellTerminalCreationRequest
    ) async throws -> ShellTerminalIdentity
    func createShellWorkspace(
        _ workspace: NewWorkspaceSpec, tabLabel: String?
    ) async throws -> ShellTerminalIdentity
    func paneExists(_ paneID: String) async throws -> Bool
    func closePane(_ paneID: String) async throws
    func closeTab(_ tabID: String) async throws
    /// Moves a Pane to another Workspace and answers the id it has there,
    /// which differs from `paneID` on a Host whose ids name the Workspace.
    func movePane(_ paneID: String, to destination: PaneMoveDestination) async throws -> String
    func offersNewPane(beside paneID: String) -> Bool
    func createPane(beside paneID: String, cwd: String) async throws -> ShellTerminalIdentity
    var movableWorkspaceIDs: Set<String>? { get }
    func listWorktrees(forWorkspaceID workspaceID: String) async throws -> WorktreeListResponse
    func removeWorktree(_ request: WorktreeRemovalRequest) async throws -> WorktreeRemovalReceipt
    /// What removing this Worktree would lose, to warn of. Nil where the Host
    /// refuses such a removal instead.
    func worktreeRemovalRisk(_ request: WorktreeRemovalRequest) async throws -> WorktreeRemovalRisk?
    /// Where a launch asked into this directory of this Workspace would start.
    func launchDirectory(ofWorkspace workspaceID: String, asked: String) -> String
    func focusAgent(_ paneID: String) async throws
    /// The Agents some Agent detail on this device shows now.
    func setShownAgents(_ paneIDs: Set<String>)
    func renameAgent(_ paneID: String, name: String?) async throws
    func renameTab(_ tabID: String, label: String) async throws
    func renameWorkspace(_ workspaceID: String, label: String) async throws
    func recordLaunchPreset(_ name: String, paneID: String)

    // MARK: One Agent

    func agentInfo(paneID: String) async throws -> Agent
    func titleRenameAgentInfo(paneID: String) async throws -> Agent
    func titleRenamePrompt(_ text: String, paneID: String) async throws
    func titleRenameSessionToken(paneID: String) -> String?
    func processInfo(paneID: String) async throws -> PaneProcessInfo
    func promptAgent(_ params: AgentPromptParams) async throws -> Agent
    func readAgentScreen(_ paneID: String) async throws -> ANSIScreen
    func readTerminalScreen(_ paneID: String) async throws -> ANSIScreen
    func sendAgentKeys(_ keys: [String], to paneID: String) async throws
    func pasteIntoAgent(_ text: String, paneID: String) async throws

    // MARK: The live connection

    func terminalRunner() -> TerminalSessionRunner
    /// `paneID` and `corePin` are for a Host whose files go through the Terminal.
    func imageStager(beside paneID: String, keepingTo corePin: TerminalCorePin) -> ImageStager
    func fileStager(beside paneID: String, keepingTo corePin: TerminalCorePin) -> FileStager
    /// Whether staging shows `TransportError`s in their own words, as a Host
    /// whose uploads ride its own RPC link does, and a Rex Host, whose uploads
    /// keep to a server instance.
    var stagingSaysTransportFailures: Bool { get }
    func sessionFileReader() -> SessionFileReader
    func modelContextWindowResolver() -> ModelContextWindowResolver
    func chatHostFiles() -> ChatHostFiles
    func remoteHomeDirectory() async throws -> String
    func listRemoteDirectories(at path: String) async throws -> RemoteDirectoryListing
    func makeRemoteDirectory(at path: String) async throws

    func withProjectReads<Value: Sendable>(
        _ operation: @escaping @Sendable (any HostProjectReading) async throws -> Value
    ) async throws -> Value

    /// Borrows the Host's exec and SFTP services, whichever Server Kind runs.
    func withHostServices<Value: Sendable>(
        _ operation: @escaping @Sendable (any HostServices) async throws -> Value
    ) async throws -> Value

    func readHostSystemMetrics() async throws -> HostSystemMetrics

    /// Runs one gh script on the Host for the GitHub tab, whichever Server
    /// Kind runs (ADR 0065). A mutation is sent once: no layer runs it again
    /// on a replacement connection.
    func runGitHubScript(_ script: Data, isMutation: Bool) async throws -> GitExecResult

    /// Borrows the connection for the plugin's Notification, Usage and sidebar
    /// files, which only a Herdr TUI Host has.
    func withNotificationTransport<Value: Sendable>(
        _ operation: @escaping @Sendable (any Transport) async throws -> Value
    ) async throws -> Value

    // MARK: Checked input

    /// Checked Composer Send for this Pane, or nil to send with `promptAgent`.
    /// `live` is the Host's projection at the moment a step runs, which may
    /// have replaced this one.
    func checkedComposerSend(
        for paneID: String,
        keepingTo corePin: TerminalCorePin,
        live: @escaping @MainActor () -> (any ConsoleHostProjection)?
    ) -> (any CheckedComposerSend)?

    /// Terminal Stop for this Pane. Nil means this projection does not supply
    /// Stop, so the caller uses Esc. `.keepSend` means it does, and this Pane
    /// gets none. `live` is the Host's projection when Stop runs.
    func checkedTerminalStop(
        for paneID: String,
        keepingTo corePin: TerminalCorePin,
        live: @escaping @MainActor () -> (any ConsoleHostProjection)?
    ) -> TerminalStopOffer?

    /// How Chat types into this Pane, or nil to use `readAgentScreen`,
    /// `sendAgentKeys` and `pasteIntoAgent`.
    func checkedChatTyping(at paneID: String) -> (any CheckedChatTyping)?

    /// Chat's Stop for this Pane when the projection runs the Stop plan itself
    /// (as tmux does over Chat's own Attach), or nil to run `ChatStopPlan`
    /// through `agentKeys`.
    func checkedChatStop(
        for paneID: String,
        program: ChatProgram,
        keepingTo corePin: TerminalCorePin,
        agentKeys: ChatAgentKeysStore?,
        followThrough: (@MainActor () -> ChatStopFollowThrough?)?,
        confirmTarget: ChatStopVerification?,
        live: @escaping @MainActor () -> (any ConsoleHostProjection)?
    ) -> AgentComposerInterrupt?

    // MARK: Process-bound Chat (ADR 0034)

    var kernel: String? { get }
    var usesProcessBoundChat: Bool { get }
    var chatCacheScope: String? { get }
    func sessionEventRevision(of paneID: String) -> UInt64
    func checkChatSession(paneID: String, program: ChatProgram) async throws -> ChatSessionEvidence
    func chatCannotTell(_ program: ChatProgram) -> ChatUnavailableReason
    func chatCandidates(paneID: String, program: ChatProgram) async throws -> ChatCandidatesAnswer
    func writeChatPick(_ candidate: ChatSessionCandidate, of list: ChatSessionCandidates, paneID: String) async throws
    func dropChatPick(paneID: String, scope: String?, program: ChatProgram)
    func settleChatPick(paneID: String, program: ChatProgram)
    func droidDialogTarget(paneID: String) async throws -> DroidDialogTarget?
    func chatInputTarget(paneID: String, program: ChatProgram) async throws -> DroidDialogTarget?
    func claudePermissionLaunch(paneID: String) async throws -> ClaudePermissionMode.Launch?

    var answersAgyMembers: Bool { get }
    func agyProcessIDs(paneID: String) async throws -> [Int]
    func runAgyMemberScript(_ script: Data, isAnswer: Bool) async throws -> String
}

/// Composer Send a projection checks itself, in place of `promptAgent`.
@MainActor
package protocol CheckedComposerSend: AnyObject {
    func send(
        _ text: String, route: ComposerRoute, attach: AgentAttachStore?, verifying: ComposerWriteVerification?
    ) async -> CheckedSendOutcome
    func sendAnyway(_ text: String, attach: AgentAttachStore?) async -> CheckedSendOutcome
    func clearUnknownOutcomeLock()
}

extension CheckedComposerSend {
    package func send(_ text: String, route: ComposerRoute, attach: AgentAttachStore?) async -> CheckedSendOutcome {
        await send(text, route: route, attach: attach, verifying: nil)
    }

    package func sendAnyway(_ text: String, attach: AgentAttachStore?) async -> CheckedSendOutcome {
        await send(text, route: .chat, attach: attach, verifying: nil)
    }

    package func clearUnknownOutcomeLock() {}
}

/// A projection's terminal Stop for one Pane. `.keepSend` is a Pane that gets
/// none, which is different from a projection that does not supply Stop at all.
package enum TerminalStopOffer {
    case keepSend
    case interrupt(AgentComposerInterrupt)
}

/// Chat's way into a Pane when the projection checks the typing itself.
@MainActor
package protocol CheckedChatTyping: AnyObject {
    var blockedScreen: BlockedScreenIO { get }
}

extension ConsoleHostProjection {
    package func withProjectReads<Value: Sendable>(
        _ operation: @escaping @Sendable (any HostProjectReading) async throws -> Value
    ) async throws -> Value {
        try await withHostServices { services in try await operation(services) }
    }

    package func readHostSystemMetrics() async throws -> HostSystemMetrics {
        try await withHostServices { try await $0.readHostSystemMetrics() }
    }

    package var departedAgentsByPane: [String: ConsoleAgent] { [:] }

    package func makeRemoteDirectory(at path: String) async throws {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Creating directories"))
    }

    /// For a Server Kind whose `withHostServices` never runs an operation
    /// again on a new connection; one that does runs a mutation itself.
    package func runGitHubScript(_ script: Data, isMutation: Bool) async throws -> GitExecResult {
        try await withHostServices { try await $0.runGitHubScript(script, isMutation: isMutation) }
    }

    package var statusExplanations: [String: HerdrCoreStatusExplanation] { [:] }

    package var inventoryCore: String? { nil }

    package var sidebarLayoutRevision: UInt64 { 0 }

    package var panesAwaitingForeground: Set<String> { [] }

    package var isAwaitingCheckouts: Bool { false }

    /// Until a snapshot proves what the Host runs, its Console rows may be saved
    /// Chat entries, on a Host that offers Chat at all.
    package var showsSavedChats: Bool {
        host.capabilities.chat && (status != .connected || isAwaitingSnapshot)
    }

    /// A Host without a health probe has a link that goes with its inventory.
    package var isAwaitingFreshSnapshot: Bool { isAwaitingSnapshot }

    package var isCheckingConnection: Bool { false }

    /// Most Hosts keep what detection told them for as long as they are listed.
    package var agentDetectionRevision: UInt64 { 0 }

    package func pauseHealthChecks() async {}

    package func availableTemplates() async throws -> [AgentTemplate] { [] }

    package func movePane(_ paneID: String, to destination: PaneMoveDestination) async throws -> String {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Move to Workspace"))
    }

    package func offersNewPane(beside paneID: String) -> Bool { false }

    package func createPane(beside paneID: String, cwd: String) async throws -> ShellTerminalIdentity {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Create Pane"))
    }

    package var movableWorkspaceIDs: Set<String>? { nil }

    package func titleRenameAgentInfo(paneID: String) async throws -> Agent {
        try await agentInfo(paneID: paneID)
    }

    package func titleRenamePrompt(_ text: String, paneID: String) async throws {
        _ = try await promptAgent(AgentPromptParams(target: paneID, text: text))
    }

    package func titleRenameSessionToken(paneID _: String) -> String? { nil }

    package func launchDirectory(ofWorkspace workspaceID: String, asked: String) -> String { asked }

    package func renameTab(_ tabID: String, label: String) async throws {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Rename Tab"))
    }

    package func recordLaunchPreset(_ name: String, paneID: String) {}

    package func startTemplate(_ request: TemplateLaunchRequest) async throws -> Agent {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Templates"))
    }

    package func programExit(ofPane paneID: String) -> ProgramExit? { nil }

    package func isStartingProgram(ofPane paneID: String) -> Bool { false }

    package var heldTerminalNames: Set<String> { [] }

    package var stagingSaysTransportFailures: Bool { false }

    package func checkedComposerSend(
        for _: String,
        keepingTo _: TerminalCorePin,
        live _: @escaping @MainActor () -> (any ConsoleHostProjection)?
    ) -> (any CheckedComposerSend)? { nil }

    package func checkedTerminalStop(
        for _: String,
        keepingTo _: TerminalCorePin,
        live _: @escaping @MainActor () -> (any ConsoleHostProjection)?
    ) -> TerminalStopOffer? { nil }

    package func checkedChatTyping(at _: String) -> (any CheckedChatTyping)? { nil }

    package func checkedChatStop(
        for _: String,
        program _: ChatProgram,
        keepingTo _: TerminalCorePin,
        agentKeys _: ChatAgentKeysStore? = nil,
        followThrough _: (@MainActor () -> ChatStopFollowThrough?)? = nil,
        confirmTarget _: ChatStopVerification? = nil,
        live _: @escaping @MainActor () -> (any ConsoleHostProjection)?
    ) -> AgentComposerInterrupt? { nil }

    package var kernel: String? { nil }

    package var usesProcessBoundChat: Bool { false }

    package var chatCacheScope: String? { nil }

    package func sessionEventRevision(of _: String) -> UInt64 { 0 }

    package func checkChatSession(paneID _: String, program _: ChatProgram) async throws -> ChatSessionEvidence {
        throw TransportError.cancelled
    }

    package func chatCannotTell(_ program: ChatProgram) -> ChatUnavailableReason {
        .cannotTellSession(program)
    }

    package func chatCandidates(paneID _: String, program _: ChatProgram) async throws -> ChatCandidatesAnswer {
        throw TransportError.cancelled
    }

    package func writeChatPick(
        _: ChatSessionCandidate, of _: ChatSessionCandidates, paneID _: String
    ) async throws {
        throw TransportError.cancelled
    }

    package func dropChatPick(paneID _: String, scope _: String?, program _: ChatProgram) {}

    package func settleChatPick(paneID _: String, program _: ChatProgram) {}

    package func handleNetworkPathChange() async {
        await revalidate()
    }

    package func droidDialogTarget(paneID _: String) async throws -> DroidDialogTarget? { nil }

    package func chatInputTarget(paneID: String, program: ChatProgram) async throws -> DroidDialogTarget? {
        guard program == .droid else { return nil }
        return try await droidDialogTarget(paneID: paneID)
    }
    package func claudePermissionLaunch(paneID _: String) async throws -> ClaudePermissionMode.Launch? { nil }

    package var answersAgyMembers: Bool { true }

    package func agyProcessIDs(paneID: String) async throws -> [Int] {
        try await processInfo(paneID: paneID).foregroundProcesses?.map(\.pid) ?? []
    }

    package func runAgyMemberScript(_ script: Data, isAnswer: Bool) async throws -> String {
        try await withHostServices { try await $0.runAgyMemberScript(script, isAnswer: isAnswer) }
    }
}
