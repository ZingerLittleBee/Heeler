import Foundation
import Testing

import HeelerCore
import HeelerChatCore
import HeelerExtensionCore
#if canImport(HeelerCoreTestSupport)
import HeelerCoreTestSupport
#endif

/// Scripted `Transport` for Console and EventsSession protocol-level tests:
/// the test scripts the snapshot and pane text, and drives the event stream
/// by hand. No SSH anywhere.
package final actor ScriptedTransport: Transport {
    package private(set) var isClosed = false
    /// Liveness is scripted separately from `close()`, so a test can model a
    /// degraded connection (dead link, live events reader) before the session
    /// decides to replace the transport.
    private var connectionAlive = true
    /// Every subscription set received, in order; the Console's
    /// resubscribe-on-membership-change behavior asserts on this.
    package private(set) var capturedSubscriptions: [[EventSubscription]] = []
    package private(set) var paneReadParams: [PaneReadParams] = []
    package private(set) var agentReadCount = 0
    private var chatFiles: ChatHostFiles?
    private var chatAgent: Agent?
    package private(set) var chatAgentReads: [AgentTarget] = []

    package func scriptChat(files: ChatHostFiles, agent: Agent) {
        chatFiles = files
        chatAgent = agent
    }

    private var paneProcesses: PaneProcessInfo?
    private var processFacts: [String: HostProcessReader.Facts] = [:]

    package func scriptProcesses(_ info: PaneProcessInfo, facts: [String: HostProcessReader.Facts]) {
        paneProcesses = info
        processFacts = facts
    }

    package func paneProcessInfo(paneID: String) async throws -> PaneProcessInfo {
        guard let paneProcesses else { throw TransportError.hostFeatureUnavailable(feature: "Chat") }
        return paneProcesses
    }

    package func readProcesses(_ request: HostProcessReader.Request) async throws -> [String: HostProcessReader.Facts] {
        guard paneProcesses != nil else { throw TransportError.hostFeatureUnavailable(feature: "Chat") }
        return processFacts
    }

    package func agentInfo(_ target: AgentTarget) async throws -> Agent {
        chatAgentReads.append(target)
        guard let chatAgent, chatAgent.paneID == target.target else {
            throw TransportError.hostFeatureUnavailable(feature: "Chat")
        }
        return chatAgent
    }

    package func hostHomeDirectory() async throws -> String {
        guard let chatFiles else { throw TransportError.hostFeatureUnavailable(feature: "Chat") }
        return try await chatFiles.home()
    }

    /// Host paths `fileStatus` answers when no Chat files are scripted;
    /// any other path does not exist.
    private var scriptedFileStatuses: [String: RemoteFileStatus]?
    package private(set) var fileStatusPaths: [String] = []

    package func setFileStatuses(_ statuses: [String: RemoteFileStatus]) {
        scriptedFileStatuses = statuses
    }

    package func fileStatus(atPath path: String) async throws -> RemoteFileStatus? {
        fileStatusPaths.append(path)
        if chatFiles == nil, let scriptedFileStatuses { return scriptedFileStatuses[path] }
        guard let chatFiles else { throw TransportError.hostFeatureUnavailable(feature: "Chat") }
        return try await chatFiles.status(path)
    }

    package func listFiles(_ request: RemoteFileListingRequest) async throws -> RemoteFileListing? {
        guard let chatFiles else { throw TransportError.hostFeatureUnavailable(feature: "Chat") }
        return try await chatFiles.list(request)
    }

    package func readHostFileRange(_ range: RemoteFileRange) async throws -> RemoteFileSlice {
        guard let chatFiles else { throw TransportError.hostFeatureUnavailable(feature: "Chat") }
        return try await chatFiles.read(range)
    }
    package private(set) var agentPromptParams: [AgentPromptParams] = []
    /// Every `agent.send_keys` received, in order.
    package private(set) var agentSendKeysParams: [AgentSendKeysParams] = []
    /// Every `pane.send_input` received, in order.
    package private(set) var paneSendInputs: [PaneSendInputParams] = []
    /// Every `agent.start` received, in order; the new-agent flow (#12)
    /// asserts on the params it forwarded.
    package private(set) var agentStarts: [AgentLaunchRequest] = []
    package private(set) var shellTerminalCreations: [ShellTerminalCreationRequest] = []
    /// Every worktree launch received, in order; the new-worktree flow (#97)
    /// asserts on the request/spec pairs it forwarded.
    package private(set) var worktreeStarts: [(request: AgentLaunchRequest, worktree: WorktreeSpec)] = []
    /// Every new-Workspace launch received, in order; the new-Workspace flow
    /// (#230) asserts on the request/spec pairs it forwarded.
    package private(set) var workspaceStarts: [(request: AgentLaunchRequest, workspace: NewWorkspaceSpec)] =
        []
    package private(set) var agentDiscoveryCount = 0
    private var availableKinds = SupportedAgentKind.allCases
    private var agentDiscoveryFailure: TransportError?
    private var nextAgentDiscoveryGate: ScriptedTransportCallGate?
    /// Every `pane.close` received, in order; the close-pane flow (#13)
    /// asserts on the pane it targeted (and that the cancel path never
    /// appends here).
    package private(set) var closedPanes: [PaneTarget] = []
    package private(set) var closedTabs: [TabTarget] = []
    private var closeFailure: TransportError?
    package private(set) var listedWorktreeWorkspaceIDs: [String] = []
    package private(set) var removedWorktreeRequests: [WorktreeRemovalRequest] = []
    private var worktreeListResponse: WorktreeListResponse?
    private var worktreeListFailure: (any Error)?
    private var worktreeRemoveFailure: (any Error)?
    private var worktreeRemoveResponsePath: String?
    private var nextWorktreeAuthorizationGate: ScriptedTransportCallGate?
    package private(set) var agentFocuses: [AgentTarget] = []
    private var focusFailure: TransportError?
    private var nextFocusGate: ScriptedTransportCallGate?
    /// Every `agent.rename` / `workspace.rename` received, in order; the
    /// rename flows (#98) assert on the params they forwarded.
    package private(set) var agentRenames: [AgentRenameParams] = []
    package private(set) var workspaceRenames: [WorkspaceRenameParams] = []
    package private(set) var tabRenames: [TabRenameParams] = []
    package private(set) var paneMetadataReports: [PaneReportMetadataParams] = []
    private var paneMetadataFailure: TransportError?
    private var renameFailure: TransportError?
    private var startFailure: TransportError?
    private var startedAgent: AgentInfo?
    private var shellTerminalIdentity = ShellTerminalIdentity(
        paneID: "w1:p-shell",
        tabID: "w1:t-shell",
        terminalID: "term-shell")
    private var shellTerminalCreationFailure: (any Error)?
    private var nextShellTerminalCreationGate: ScriptedTransportCallGate?
    package private(set) var snapshotFetchCount = 0
    /// Records acknowledgement readiness at each snapshot's request boundary.
    package private(set) var snapshotHadLiveSubscription: [Bool] = []
    /// Every attach request received, in order; the Attach store's
    /// open-once behavior asserts on this.
    package private(set) var attachRequests: [TerminalAttachRequest] = []
    /// Everything sent down the live attach session, in order — keystrokes
    /// and resizes interleaved exactly as the store issued them.
    package private(set) var attachInputs: [TerminalAttachInput] = []

    /// Every `ping` received, in order of arrival; the keepalive tests assert
    /// on how many the idle loop generated.
    package private(set) var pingCount = 0
    private var pingFailures: [Int: TransportError] = [:]
    private var pingGate: ScriptedTransportCallGate?
    private var closeGate: ScriptedTransportCallGate?
    private var nextPaneOrTabCloseGate: ScriptedTransportCallGate?

    private var serverInfo: ServerInfo
    private var snapshot: SessionSnapshot
    private var snapshotFailure: TransportError?
    private var nextSnapshotGate: ScriptedTransportCallGate?
    private var paneTexts: [String: String] = [:]
    private var paneReadFailure: TransportError?
    private var agentPromptFailure: (any Error)?
    private var agentPromptFailures: [any Error] = []
    private var nextAgentPromptGate: ScriptedTransportCallGate?
    private var missingPaneIDs: Set<String> = []
    private var refusedSubscriptions: [EventSubscription] = []
    private var nextSubscriptionFailure: TransportError?
    private var nextStreamID: UInt64 = 0
    private var liveStreamID: UInt64?
    private var eventContinuation: AsyncThrowingStream<HerdrEvent, any Error>.Continuation?
    private var subscriptionObservers: [UUID: AsyncStream<[EventSubscription]>.Continuation] = [:]
    private var nextSubscriptionGate: ScriptedTransportCallGate?
    private var nextEventEndGate: ScriptedTransportCallGate?
    private var nextAttachID: UInt64 = 0
    private var liveAttachID: UInt64?
    private var nextAttachGate: ScriptedTransportCallGate?
    private var nextAttachSessionGate: ScriptedTransportCallGate?
    private var attachContinuation: AsyncThrowingStream<Data, any Error>.Continuation?
    private var attachInputTask: Task<Void, Never>?
    private var nextAttachEndGate: ScriptedTransportCallGate?
    package private(set) var stageRequests: [PreparedImage] = []
    private var stageOutcomes: [Result<StagedImage, AttachmentStagingError>] = []
    private var stageGate: ScriptedTransportCallGate?
    package private(set) var fileStageRequests: [PreparedFile] = []
    private var fileStageOutcomes: [Result<StagedFile, AttachmentStagingError>] = []
    private var fileStageGate: ScriptedTransportCallGate?
    /// The Host's current Notification Registration file bytes; nil scripts
    /// "no device registered yet".
    package private(set) var notificationRegistration: Data?
    /// Every whole-file replace received, in order; the ceremony tests
    /// assert on what would have landed on the Host.
    package private(set) var replacedNotificationRegistrations: [Data] = []
    package private(set) var notificationRegistrationReads = 0
    private var notificationRegistrationReadFailure: NotificationRegistrationError?
    private var notificationRegistrationWriteFailure: NotificationRegistrationError?
    private var notificationRegistrationWriteFailsAfterLanding = false
    private var notificationRegistrationWriteGate: CancellablePhaseGate?
    package private(set) var notificationRegistrationWriteIsBlocked = false
    /// The Host's current `notify.json` bytes; nil scripts "no config yet".
    /// The relay-URL write path (#76) asserts on what the ceremony merged in.
    package private(set) var notificationConfig: Data?
    /// Every `notify.json` replace received, in order.
    package private(set) var replacedNotificationConfigs: [Data] = []
    package private(set) var notificationConfigReads = 0
    /// The Host's current `sidebar.json` bytes; nil scripts "no snapshot yet"
    /// so layout precedence can fall through.
    package private(set) var sidebarLayout: Data?
    package private(set) var sidebarLayoutReads = 0
    private var nextSidebarLayoutGate: ScriptedTransportCallGate?
    private var sidebarLayoutReadFailure: (any Error)?
    /// The Host's `plugin.list` answer for the Heeler plugin; nil scripts
    /// "not installed".
    private var heelerPlugin: Result<HeelerPluginInstallation?, any Error> = .success(nil)
    package private(set) var heelerPluginReads = 0
    private var nextHeelerPluginGate: ScriptedTransportCallGate?
    /// Every untracked-directory listing received, in order.
    package private(set) var untrackedDirectoryRequests: [UntrackedDirectoryRequest] = []
    /// Consumed one per listing; an unscripted listing reports Changes as
    /// unavailable, like a Transport without git.
    private var untrackedDirectoryOutcomes: [Result<UntrackedDirectoryListing, any Error>] = []
    private var nextUntrackedDirectoryGate: ScriptedTransportCallGate?
    /// Every Changes read received, in order.
    package private(set) var changesReadRequests: [ChangesReadRequest] = []
    /// Consumed one per read; an unscripted read reports Changes as
    /// unavailable, like a Transport without git.
    private var changesReadOutcomes: [Result<CheckoutChangesRead, any Error>] = []
    private var nextChangesReadGate: ScriptedTransportCallGate?

    /// Every lazy file-patch read received, in order.
    package private(set) var filePatchRequests: [FilePatchRequest] = []
    private var filePatchReadOutcomes: [Result<FilePatch, any Error>] = []
    private var nextFilePatchReadGate: ScriptedTransportCallGate?

    /// The catalog route this fake reports reaching (ADR 0022).
    package nonisolated let routeID: UUID?

    package init(
        snapshot: SessionSnapshot = .fixture(),
        serverInfo: ServerInfo = ServerInfo(version: "0.7.5-fake", protocolVersion: 17),
        routeID: UUID? = nil
    ) {
        self.snapshot = snapshot
        self.serverInfo = serverInfo
        self.routeID = routeID
    }

    // MARK: Scripting

    /// Replaces the snapshot subsequent `sessionSnapshot()` calls return.
    package func setSnapshot(_ snapshot: SessionSnapshot) {
        self.snapshot = snapshot
    }

    /// Makes every subsequent `sessionSnapshot` throw `failure`.
    package func setSnapshotFailure(_ failure: TransportError?) {
        snapshotFailure = failure
    }

    /// Pauses the next snapshot after capturing its response, so tests can
    /// deterministically deliver events while that stale response is in flight.
    package func gateNextSnapshot(using gate: ScriptedTransportCallGate) {
        nextSnapshotGate = gate
    }

    /// Scripts the text `readPane` returns for `paneID`.
    package func setPaneText(_ text: String, paneID: String) {
        paneTexts[paneID] = text
    }

    /// Makes every subsequent `readPane` throw `failure`.
    package func setPaneReadFailure(_ failure: TransportError?) {
        paneReadFailure = failure
    }

    /// Makes every subsequent `promptAgent` throw `failure`.
    package func setAgentPromptFailure(_ failure: (any Error)?) {
        agentPromptFailure = failure
    }

    /// Scripts one-shot `promptAgent` failures consumed in order, one per
    /// call, before any persistent failure applies: a call whose queue is
    /// non-empty throws the head and the rest stays queued. Lets a test
    /// model herdr refusing the first prompts of a booting agent and then
    /// accepting.
    package func setAgentPromptFailures(_ failures: [any Error]) {
        agentPromptFailures = failures
    }

    /// Pauses the next Agent prompt after recording its params.
    package func gateNextAgentPrompt(using gate: ScriptedTransportCallGate) {
        nextAgentPromptGate = gate
    }

    /// Scripts the `AgentInfo` `startAgent` returns; without it the fake
    /// synthesizes a Working agent from the start params.
    package func setStartedAgent(_ agent: AgentInfo) {
        startedAgent = agent
    }

    /// Makes every subsequent `startAgent` throw `failure`.
    package func setStartFailure(_ failure: TransportError?) {
        startFailure = failure
    }

    package func configureShellTerminalCreation(
        identity: ShellTerminalIdentity = ShellTerminalIdentity(
            paneID: "w1:p-shell",
            tabID: "w1:t-shell",
            terminalID: "term-shell"),
        failure: (any Error)? = nil,
        gate: ScriptedTransportCallGate? = nil
    ) {
        shellTerminalIdentity = identity
        shellTerminalCreationFailure = failure
        nextShellTerminalCreationGate = gate
    }

    package func setAvailableAgentKinds(
        _ kinds: [SupportedAgentKind],
        failure: TransportError? = nil,
        gate: ScriptedTransportCallGate? = nil
    ) {
        availableKinds = kinds
        agentDiscoveryFailure = failure
        nextAgentDiscoveryGate = gate
    }

    /// Makes every subsequent `closePane` throw `failure`.
    package func setCloseFailure(_ failure: TransportError?) {
        closeFailure = failure
    }

    package func configureWorktreeList(
        _ response: WorktreeListResponse?, failure: (any Error)? = nil
    ) {
        worktreeListResponse = response
        worktreeListFailure = failure
    }

    package func setWorktreeRemoveFailure(_ failure: (any Error)?) {
        worktreeRemoveFailure = failure
    }

    package func setWorktreeRemoveResponsePath(_ path: String?) {
        worktreeRemoveResponsePath = path
    }

    package func gateNextWorktreeAuthorization(using gate: ScriptedTransportCallGate) {
        nextWorktreeAuthorizationGate = gate
    }

    /// Makes every subsequent rename (agent or workspace) throw `failure`.
    package func setFocusFailure(_ failure: TransportError?) {
        focusFailure = failure
    }

    package func gateNextFocus(using gate: ScriptedTransportCallGate) {
        nextFocusGate = gate
    }

    package func setRenameFailure(_ failure: TransportError?) {
        renameFailure = failure
    }

    package func configureImageStaging(
        outcomes: [Result<StagedImage, AttachmentStagingError>],
        gate: ScriptedTransportCallGate? = nil
    ) {
        stageOutcomes = outcomes
        stageGate = gate
    }

    package func configureFileStaging(
        outcomes: [Result<StagedFile, AttachmentStagingError>],
        gate: ScriptedTransportCallGate? = nil
    ) {
        fileStageOutcomes = outcomes
        fileStageGate = gate
    }

    package func gateNextAttachEnd(on gate: ScriptedTransportCallGate) {
        nextAttachEndGate = gate
    }

    /// Pauses the next events subscription after recording its requested set.
    package func gateNextSubscription(using gate: ScriptedTransportCallGate) {
        nextSubscriptionGate = gate
    }

    package func gateNextEventEnd(using gate: ScriptedTransportCallGate) {
        nextEventEndGate = gate
    }

    /// Wait for actual stream installation, not merely a captured request.
    /// AsyncStream cancellation ends the wait if the test is canceled.
    package func waitForLiveSubscription(containing expected: [EventSubscription]) async throws {
        if liveStreamID != nil, let current = capturedSubscriptions.last,
            expected.allSatisfy(current.contains)
        { return }
        let id = UUID()
        let updates = AsyncStream<[EventSubscription]>.makeStream()
        subscriptionObservers[id] = updates.continuation
        defer {
            subscriptionObservers[id] = nil
            updates.continuation.finish()
        }
        for await current in updates.stream {
            if expected.allSatisfy(current.contains) { return }
        }
        throw CancellationError()
    }

    /// Pushes one event onto the live stream; false if none is live.
    @discardableResult
    package func emit(_ event: HerdrEvent) -> Bool {
        guard let eventContinuation else { return false }
        eventContinuation.yield(event)
        return true
    }

    /// Kills the live stream with `failure`, as a remotely dropped events
    /// channel would.
    package func failEventStream(_ failure: TransportError) {
        eventContinuation?.finish(throwing: failure)
        eventContinuation = nil
        liveStreamID = nil
    }

    /// Pushes raw PTY bytes onto the live attach session; false if none is
    /// live.
    @discardableResult
    package func emitAttachOutput(_ bytes: Data) -> Bool {
        guard let attachContinuation else { return false }
        attachContinuation.yield(bytes)
        return true
    }

    /// Ends the live attach session gracefully, as the remote attach exiting
    /// cleanly (the user detached inside the TUI) would.
    package func endAttachFromRemote() {
        attachContinuation?.finish()
        attachContinuation = nil
        liveAttachID = nil
    }

    /// Kills the live attach session with `failure`, as a remotely dropped
    /// terminal channel would.
    package func failAttachStream(_ failure: TransportError) {
        attachContinuation?.finish(throwing: failure)
        attachContinuation = nil
        liveAttachID = nil
    }

    /// Whether an attach session is currently live.
    package var hasLiveAttachSession: Bool {
        attachContinuation != nil
    }

    /// Scripts the registration file the Host currently holds.
    package func setNotificationRegistration(_ data: Data?) {
        notificationRegistration = data
    }

    /// Makes every subsequent registration read throw `failure`.
    package func setNotificationRegistrationReadFailure(_ failure: NotificationRegistrationError?) {
        notificationRegistrationReadFailure = failure
    }

    /// Makes every subsequent registration replace throw `failure`.
    package func setNotificationRegistrationWriteFailure(_ failure: NotificationRegistrationError?) {
        notificationRegistrationWriteFailure = failure
        notificationRegistrationWriteFailsAfterLanding = false
    }

    /// Makes every subsequent registration replace land on the Host and then
    /// throw `failure`, like a write whose exit status is lost after the
    /// atomic rename. Pass nil to restore normal writes.
    package func setNotificationRegistrationWriteFailsAfterLanding(_ failure: NotificationRegistrationError?) {
        notificationRegistrationWriteFailure = failure
        notificationRegistrationWriteFailsAfterLanding = failure != nil
    }

    package func holdNotificationRegistrationWrites(on gate: CancellablePhaseGate) {
        notificationRegistrationWriteGate = gate
    }

    /// Scripts the `notify.json` config the Host currently holds.
    package func setNotificationConfig(_ data: Data?) {
        notificationConfig = data
    }

    /// Scripts the `sidebar.json` snapshot the Host currently holds.
    package func setSidebarLayout(_ data: Data?) {
        sidebarLayout = data
    }

    /// Makes every subsequent sidebar layout read throw `failure`.
    package func setSidebarLayoutReadFailure(_ failure: (any Error)?) {
        sidebarLayoutReadFailure = failure
    }

    /// The Host's `usage-accounts.json` bytes; nil scripts "no Account added".
    package private(set) var usageAccountFile: Data?
    /// Every Account file replace received, in order.
    package private(set) var replacedUsageAccountFiles: [Data] = []
    package private(set) var usageAccountFileReads = 0
    private var usageAccountFileReadFailure: (any Error)?
    private var usageAccountFileWriteFailure: (any Error)?
    private var nextUsageAccountFileWriteGate: ScriptedTransportCallGate?

    package func setUsageAccountFile(_ data: Data?) {
        usageAccountFile = data
    }

    package func setUsageAccountFileReadFailure(_ failure: (any Error)?) {
        usageAccountFileReadFailure = failure
    }

    /// Makes every subsequent Account file replace throw `failure` without
    /// landing.
    package func setUsageAccountFileWriteFailure(_ failure: (any Error)?) {
        usageAccountFileWriteFailure = failure
    }

    /// Holds the next Account file replace, after it is counted, until
    /// `gate` opens.
    package func gateNextUsageAccountFileWrite(_ gate: ScriptedTransportCallGate) {
        nextUsageAccountFileWriteGate = gate
    }

    package func readUsageAccountFile() async throws -> Data? {
        usageAccountFileReads += 1
        if let usageAccountFileReadFailure { throw usageAccountFileReadFailure }
        return usageAccountFile
    }

    package func replaceUsageAccountFile(_ contents: Data) async throws {
        let gate = nextUsageAccountFileWriteGate
        nextUsageAccountFileWriteGate = nil
        if let gate { await gate.waitUntilOpen() }
        if let usageAccountFileWriteFailure { throw usageAccountFileWriteFailure }
        usageAccountFile = contents
        replacedUsageAccountFiles.append(contents)
    }

    /// Scripts what every subsequent Heeler plugin read answers.
    private var agentUsage: Result<AgentUsageReport, any Error> = .failure(AgentUsageError.invalidReport)
    package private(set) var agentUsageReads = 0
    package private(set) var agentUsageClaudeLimits: [Bool] = []
    package private(set) var agentUsageCodexLimits: [Bool] = []
    package private(set) var agentUsageAgyLimits: [Bool] = []
    package private(set) var agentUsageTimeZones: [String] = []
    package private(set) var agentUsagePluginRoots: [String] = []
    private var nextAgentUsageGate: ScriptedTransportCallGate?

    package func gateNextAgentUsageRead(_ gate: ScriptedTransportCallGate) {
        nextAgentUsageGate = gate
    }

    package func setAgentUsage(_ result: Result<AgentUsageReport, any Error>) {
        agentUsage = result
    }

    package func readAgentUsage(
        timeZone: String, claudeLimits: Bool, codexLimits: Bool = true,
        agyLimits: Bool = true, pluginRoot: String
    ) async throws -> AgentUsageReport {
        agentUsageReads += 1
        agentUsageClaudeLimits.append(claudeLimits)
        agentUsageCodexLimits.append(codexLimits)
        agentUsageAgyLimits.append(agyLimits)
        agentUsageTimeZones.append(timeZone)
        agentUsagePluginRoots.append(pluginRoot)
        let result = agentUsage
        let gate = nextAgentUsageGate
        nextAgentUsageGate = nil
        if let gate { await gate.waitUntilOpen() }
        return try result.get()
    }

    package func setHeelerPlugin(_ result: Result<HeelerPluginInstallation?, any Error>) {
        heelerPlugin = result
    }

    package func gateNextHeelerPluginRead(_ gate: ScriptedTransportCallGate) {
        nextHeelerPluginGate = gate
    }

    package func readHeelerPlugin() async throws -> HeelerPluginInstallation? {
        heelerPluginReads += 1
        let result = heelerPlugin
        let gate = nextHeelerPluginGate
        nextHeelerPluginGate = nil
        if let gate { await gate.waitUntilOpen() }
        return try result.get()
    }

    /// Makes the `ordinal`-th `ping` on this transport throw `failure`. A real
    /// Transport turns a request the connection never answers into
    /// `.timedOut` at its deadline, so scripting that outcome exercises the
    /// same seam the session sees without putting a test on the clock.
    package func failPing(atCall ordinal: Int, with failure: TransportError) {
        pingFailures[ordinal] = failure
    }

    /// Parks the next `ping` on `gate`, after counting it, so a test can hold
    /// one Host's liveness proof in flight while inspecting another's.
    package func gateNextPing(using gate: ScriptedTransportCallGate) {
        pingGate = gate
    }

    /// Parks the next `close()` on `gate` — which records the entry before
    /// waiting — so a test can pin a session teardown mid-flight.
    package func gateNextClose(using gate: ScriptedTransportCallGate) {
        closeGate = gate
    }

    package func gateNextPaneOrTabClose(using gate: ScriptedTransportCallGate) {
        nextPaneOrTabCloseGate = gate
    }

    private func passPaneOrTabCloseGate() async {
        let gate = nextPaneOrTabCloseGate
        nextPaneOrTabCloseGate = nil
        await gate?.waitUntilOpen()
    }

    /// Parks the next terminal open after recording its request. Tests use the
    /// gate's entry edge as a deterministic proof that Attach startup began.
    package func gateNextAttach(using gate: ScriptedTransportCallGate) {
        nextAttachGate = gate
    }

    /// Parks the next terminal open after its session exists but before the
    /// caller receives it. This lets tests drive buffered output without
    /// polling for actor scheduling.
    package func gateNextAttachSession(using gate: ScriptedTransportCallGate) {
        nextAttachSessionGate = gate
    }

    /// Scripts panes that no longer exist on the Host. herdr fails an entire
    /// `events.subscribe` when one pane-scoped entry names a pane that has
    /// exited (verified against a live 0.7.5 server), so the fake rejects the
    /// same way instead of quietly skipping the entry.
    package func setMissingPanes(_ paneIDs: Set<String>) {
        missingPaneIDs = paneIDs
    }

    /// Scripts entries the Host refuses for a reason other than a missing
    /// pane, such as a kind its protocol does not know. An
    /// `events.subscribe` that carries one fails whole with `invalid_request`.
    package func setRefusedSubscriptions(_ subscriptions: [EventSubscription]) {
        refusedSubscriptions = subscriptions
    }

    /// Fails the next `events.subscribe` at the link, without an answer from
    /// the Host.
    package func failNextSubscription(with failure: TransportError) {
        nextSubscriptionFailure = failure
    }

    // MARK: Transport

    package func ping() async throws -> ServerInfo {
        // A real Transport's ping fails on a link its events reader has not
        // reported dead yet; the scripted one must too, or callers that race
        // a replacement see a phantom success from the transport that is
        // about to be replaced.
        guard connectionAlive else {
            throw TransportError.sshUnreachable(detail: "connection is dead")
        }
        pingCount += 1
        let failure = pingFailures[pingCount]
        let gate = pingGate
        pingGate = nil
        await gate?.waitUntilOpen()
        if let failure { throw failure }
        return serverInfo
    }

    package func listAgents() async throws -> [Agent] {
        snapshot.agents.map(Agent.init)
    }

    package func availableAgentKinds() async throws -> [SupportedAgentKind] {
        agentDiscoveryCount += 1
        // The answer is the one scripted when the ask arrived, however long
        // its gate holds it.
        let kinds = availableKinds
        let failure = agentDiscoveryFailure
        let gate = nextAgentDiscoveryGate
        nextAgentDiscoveryGate = nil
        await gate?.waitUntilOpen()
        if let failure { throw failure }
        return kinds
    }

    package func sessionSnapshot() async throws -> SessionSnapshot {
        snapshotFetchCount += 1
        snapshotHadLiveSubscription.append(liveStreamID != nil)
        let response = snapshot
        let failure = snapshotFailure
        let gate = nextSnapshotGate
        nextSnapshotGate = nil
        await gate?.waitUntilOpen()
        if let failure { throw failure }
        return response
    }

    package func readPane(_ params: PaneReadParams) async throws -> PaneReadResult {
        paneReadParams.append(params)
        let responseText = paneTexts[params.paneID] ?? ""
        if let failure = paneReadFailure { throw failure }
        return PaneReadResult(
            format: .text, paneID: params.paneID, revision: 0,
            source: params.source, tabID: "t", text: responseText,
            truncated: false, workspaceID: "w")
    }

    package func readAgent(_ params: AgentReadParams) async throws -> PaneReadResult {
        agentReadCount += 1
        return PaneReadResult(
            format: params.format ?? .text, paneID: params.target, revision: 0,
            source: params.source, tabID: "t", text: paneTexts[params.target] ?? "",
            truncated: false, workspaceID: "w")
    }

    package func promptAgent(_ params: AgentPromptParams) async throws -> Agent {
        agentPromptParams.append(params)
        let oneShotFailure = agentPromptFailures.isEmpty ? nil : agentPromptFailures.removeFirst()
        let failure = agentPromptFailure
        let gate = nextAgentPromptGate
        nextAgentPromptGate = nil
        await gate?.waitUntilOpen()
        if let oneShotFailure { throw oneShotFailure }
        if let failure { throw failure }
        return Agent(.fixture(paneID: params.target, status: .working))
    }

    package func sendAgentKeys(_ params: AgentSendKeysParams) async throws {
        agentSendKeysParams.append(params)
    }

    package func sendPaneInput(_ params: PaneSendInputParams) async throws {
        paneSendInputs.append(params)
    }

    package func startAgent(_ request: AgentLaunchRequest) async throws -> Agent {
        agentStarts.append(request)
        if let startFailure { throw startFailure }
        if let startedAgent { return Agent(startedAgent) }
        // Synthesize a freshly-Working agent so the caller and the follow-up
        // snapshot see the same pane the real server would report.
        return Agent(
            .fixture(
                paneID: "\(request.workspaceID ?? "w1"):pnew", status: .working,
                workspaceID: request.workspaceID ?? "w1", kind: request.kind,
                title: request.name))
    }

    package func startAgentInNewWorktree(
        _ request: AgentLaunchRequest, worktree: WorktreeSpec
    ) async throws -> Agent {
        worktreeStarts.append((request, worktree))
        if let startFailure { throw startFailure }
        if let startedAgent { return Agent(startedAgent) }
        // The real server answers with an agent in the *new* worktree
        // workspace, not the source one.
        return Agent(
            .fixture(
                paneID: "wt1:pnew", status: .working, workspaceID: "wt1",
                kind: request.kind, title: request.name))
    }

    package func startAgentInNewWorkspace(
        _ request: AgentLaunchRequest, workspace: NewWorkspaceSpec
    ) async throws -> Agent {
        workspaceStarts.append((request, workspace))
        if let startFailure { throw startFailure }
        if let startedAgent { return Agent(startedAgent) }
        return Agent(
            .fixture(
                paneID: "nw1:pnew", status: .working, workspaceID: "nw1",
                kind: request.kind, title: request.name))
    }

    package func closePane(_ params: PaneTarget) async throws {
        await passPaneOrTabCloseGate()
        if let closeFailure { throw closeFailure }
        closedPanes.append(params)
    }

    package func closeTab(_ params: TabTarget) async throws {
        await passPaneOrTabCloseGate()
        if let closeFailure { throw closeFailure }
        closedTabs.append(params)
    }

    package func listWorktrees(forWorkspaceID workspaceID: String) async throws -> WorktreeListResponse {
        listedWorktreeWorkspaceIDs.append(workspaceID)
        if let worktreeListFailure { throw worktreeListFailure }
        guard let worktreeListResponse else {
            throw TransportError.channelFailed(detail: "no worktree list scripted")
        }
        return worktreeListResponse
    }

    package func removeWorktree(
        _ request: WorktreeRemovalRequest,
        authorize: @escaping @Sendable (WorktreeRemovalRequest) async throws -> Void,
        onDispatched: @escaping @Sendable (WorktreeRemovalRequest) async -> Void
    ) async throws -> WorktreeRemovedResponse {
        let gate = nextWorktreeAuthorizationGate
        nextWorktreeAuthorizationGate = nil
        await gate?.waitUntilOpen()
        try await authorize(request)
        removedWorktreeRequests.append(request)
        await onDispatched(request)
        if let worktreeRemoveFailure { throw worktreeRemoveFailure }
        return WorktreeRemovedResponse(
            forced: false,
            path: worktreeRemoveResponsePath ?? request.identity.checkoutPath,
            workspaceID: request.identity.workspaceID)
    }

    package func focusAgent(_ target: AgentTarget) async throws {
        if let gate = nextFocusGate {
            nextFocusGate = nil
            await gate.waitUntilOpen()
            try Task.checkCancellation()
        }
        agentFocuses.append(target)
        if let focusFailure { throw focusFailure }
    }

    package func renameAgent(_ params: AgentRenameParams) async throws {
        if let renameFailure { throw renameFailure }
        agentRenames.append(params)
    }

    package func renameTab(_ params: TabRenameParams) async throws -> TabInfoResponse {
        if let renameFailure { throw renameFailure }
        tabRenames.append(params)
        return TabInfoResponse(tab: TabInfo(
            agentStatus: .unknown, focused: false, label: params.label, number: 1, paneCount: 1,
            tabID: params.tabID, workspaceID: "w1"))
    }

    package func renameWorkspace(_ params: WorkspaceRenameParams) async throws {
        if let renameFailure { throw renameFailure }
        workspaceRenames.append(params)
    }

    package func setPaneMetadataFailure(_ failure: TransportError?) {
        paneMetadataFailure = failure
    }

    package func reportPaneMetadata(_ params: PaneReportMetadataParams) async throws {
        paneMetadataReports.append(params)
        if let paneMetadataFailure { throw paneMetadataFailure }
    }

    package func createShellTerminal(
        _ request: ShellTerminalCreationRequest
    ) async throws -> ShellTerminalIdentity {
        shellTerminalCreations.append(request)
        let gate = nextShellTerminalCreationGate
        nextShellTerminalCreationGate = nil
        await gate?.waitUntilOpen()
        if let shellTerminalCreationFailure { throw shellTerminalCreationFailure }
        return shellTerminalIdentity
    }

    package func subscribeToEvents(_ subscriptions: [EventSubscription]) async throws -> HerdrEventStream {
        guard liveStreamID == nil else {
            throw TransportError.eventsChannelAlreadyOpen
        }
        capturedSubscriptions.append(subscriptions)
        let gate = nextSubscriptionGate
        nextSubscriptionGate = nil
        await gate?.waitUntilOpen()
        if let failure = nextSubscriptionFailure {
            nextSubscriptionFailure = nil
            throw failure
        }
        if let missing = subscriptions.firstMissingPane(in: missingPaneIDs) {
            throw HerdrAPIError(code: "pane_not_found", message: "pane \(missing) not found")
        }
        if subscriptions.contains(where: refusedSubscriptions.contains) {
            throw HerdrAPIError(code: "invalid_request", message: "unknown subscription")
        }
        nextStreamID += 1
        let streamID = nextStreamID
        let (events, continuation) = AsyncThrowingStream<HerdrEvent, any Error>.makeStream()
        liveStreamID = streamID
        eventContinuation = continuation
        for observer in subscriptionObservers.values { observer.yield(subscriptions) }
        return HerdrEventStream(events: events) {
            await self.endStream(id: streamID)
        }
    }

    package func attachTerminal(_ request: TerminalAttachRequest) async throws -> TerminalAttachSession {
        guard liveAttachID == nil else {
            throw TransportError.terminalChannelAlreadyOpen
        }
        attachRequests.append(request)
        let gate = nextAttachGate
        nextAttachGate = nil
        await gate?.waitUntilOpen()
        nextAttachID += 1
        let attachID = nextAttachID
        let (output, outputContinuation) = AsyncThrowingStream<Data, any Error>.makeStream()
        let input = TerminalAttachInputQueue()
        let endGate = nextAttachEndGate
        nextAttachEndGate = nil
        let sessionGate = nextAttachSessionGate
        nextAttachSessionGate = nil
        liveAttachID = attachID
        attachContinuation = outputContinuation
        attachInputTask = Task {
            while let item = await input.next() {
                self.recordAttachInput(item)
            }
        }
        await sessionGate?.waitUntilOpen()
        return TerminalAttachSession(output: { output }, input: input) {
            await endGate?.waitUntilOpen()
            await self.endAttach(id: attachID)
        }
    }

    package func stageImage(
        _ image: PreparedImage,
        progress: @escaping @Sendable (AttachmentStageProgress) async -> Void
    ) async throws -> StagedImage {
        stageRequests.append(image)
        await progress(
            AttachmentStageProgress(transferredBytes: 0, totalBytes: image.byteCount))
        let gate = stageGate
        stageGate = nil
        await gate?.waitUntilOpen()
        try Task.checkCancellation()
        await progress(
            AttachmentStageProgress(
                transferredBytes: image.byteCount,
                totalBytes: image.byteCount))
        guard !stageOutcomes.isEmpty else {
            throw AttachmentStagingError.transferFailed
        }
        return try stageOutcomes.removeFirst().get()
    }

    package func stageFile(
        _ file: PreparedFile,
        progress: @escaping @Sendable (AttachmentStageProgress) async -> Void
    ) async throws -> StagedFile {
        fileStageRequests.append(file)
        await progress(
            AttachmentStageProgress(transferredBytes: 0, totalBytes: file.byteCount))
        let gate = fileStageGate
        fileStageGate = nil
        await gate?.waitUntilOpen()
        try Task.checkCancellation()
        await progress(
            AttachmentStageProgress(
                transferredBytes: file.byteCount,
                totalBytes: file.byteCount))
        guard !fileStageOutcomes.isEmpty else {
            throw AttachmentStagingError.transferFailed
        }
        return try fileStageOutcomes.removeFirst().get()
    }

    package func readNotificationRegistration() async throws -> Data? {
        notificationRegistrationReads += 1
        if let failure = notificationRegistrationReadFailure { throw failure }
        return notificationRegistration
    }

    package func replaceNotificationRegistration(_ contents: Data) async throws {
        if let gate = notificationRegistrationWriteGate {
            notificationRegistrationWriteIsBlocked = true
            await gate.enterAndHold()
            notificationRegistrationWriteIsBlocked = false
        }
        try Task.checkCancellation()
        if let failure = notificationRegistrationWriteFailure,
            !notificationRegistrationWriteFailsAfterLanding
        {
            throw failure
        }
        notificationRegistration = contents
        replacedNotificationRegistrations.append(contents)
        if let failure = notificationRegistrationWriteFailure { throw failure }
    }

    package func readNotificationConfig() async throws -> Data? {
        notificationConfigReads += 1
        if let failure = notificationRegistrationReadFailure { throw failure }
        return notificationConfig
    }

    package func replaceNotificationConfig(_ contents: Data) async throws {
        if let failure = notificationRegistrationWriteFailure { throw failure }
        notificationConfig = contents
        replacedNotificationConfigs.append(contents)
    }

    /// Queues the outcomes of the next untracked-directory listings, in order.
    package func scriptUntrackedDirectoryListings(
        _ outcomes: [Result<UntrackedDirectoryListing, any Error>]
    ) {
        untrackedDirectoryOutcomes.append(contentsOf: outcomes)
    }

    /// Holds the next listing, after it is recorded, until `gate` opens.
    package func gateNextUntrackedDirectoryListing(using gate: ScriptedTransportCallGate) {
        nextUntrackedDirectoryGate = gate
    }

    package func listUntrackedDirectory(
        _ request: UntrackedDirectoryRequest
    ) async throws -> UntrackedDirectoryListing {
        untrackedDirectoryRequests.append(request)
        let outcome: Result<UntrackedDirectoryListing, any Error> =
            untrackedDirectoryOutcomes.isEmpty
            ? .failure(ChangesReadError.unavailable) : untrackedDirectoryOutcomes.removeFirst()
        let gate = nextUntrackedDirectoryGate
        nextUntrackedDirectoryGate = nil
        if let gate { await gate.waitUntilOpen() }
        return try outcome.get()
    }

    /// Queues the outcomes of the next Changes reads, in order.
    package func scriptChangesReads(_ outcomes: [Result<CheckoutChangesRead, any Error>]) {
        changesReadOutcomes.append(contentsOf: outcomes)
    }

    /// Holds the next Changes read, after it is recorded, until `gate` opens.
    package func gateNextChangesRead(using gate: ScriptedTransportCallGate) {
        nextChangesReadGate = gate
    }

    package func readChanges(_ request: ChangesReadRequest) async throws -> CheckoutChangesRead {
        changesReadRequests.append(request)
        let outcome: Result<CheckoutChangesRead, any Error> =
            changesReadOutcomes.isEmpty
            ? .failure(ChangesReadError.unavailable) : changesReadOutcomes.removeFirst()
        let gate = nextChangesReadGate
        nextChangesReadGate = nil
        if let gate { await gate.waitUntilOpen() }
        return try outcome.get()
    }

    /// Queues the outcomes of the next file-patch reads, in order.
    package func scriptFilePatchReads(_ outcomes: [Result<FilePatch, any Error>]) {
        filePatchReadOutcomes.append(contentsOf: outcomes)
    }

    /// Holds the next file-patch read until `gate` opens, even if cancelled.
    package func gateNextFilePatchRead(using gate: ScriptedTransportCallGate) {
        nextFilePatchReadGate = gate
    }

    package func readFilePatch(_ request: FilePatchRequest) async throws -> FilePatch {
        filePatchRequests.append(request)
        let outcome: Result<FilePatch, any Error> =
            filePatchReadOutcomes.isEmpty
            ? .failure(ChangesReadError.unavailable) : filePatchReadOutcomes.removeFirst()
        let gate = nextFilePatchReadGate
        nextFilePatchReadGate = nil
        if let gate { await gate.waitUntilOpen() }
        return try outcome.get()
    }

    /// Only a herdr-core projection asks for Checkouts.
    package func checkouts(for directories: [String]) async throws -> [String: HostCheckout] {
        Issue.record("A Herdr TUI path asked for Checkouts: \(directories)")
        throw ChangesReadError.unavailable
    }

    /// Only a herdr-core Worktree runs git commands: herdr runs its own.
    package func runGitCommand(_ command: GitCommand) async throws -> GitCommandResult {
        Issue.record("A Herdr TUI path ran git: \(command.arguments)")
        throw ChangesReadError.unavailable
    }

    package func gateNextSidebarLayoutRead(_ gate: ScriptedTransportCallGate) {
        nextSidebarLayoutGate = gate
    }

    package func readSidebarLayout() async throws -> Data? {
        sidebarLayoutReads += 1
        let data = sidebarLayout
        let failure = sidebarLayoutReadFailure
        let gate = nextSidebarLayoutGate
        nextSidebarLayoutGate = nil
        if let gate { await gate.waitUntilOpen() }
        if let failure { throw failure }
        return data
    }

    package var isConnected: Bool {
        connectionAlive && !isClosed
    }

    /// Scripts the connection's liveness independently of the events stream,
    /// so a test can hold the session's silent transport-replacement path
    /// open (a degraded connection its events reader has not reported yet).
    package func setConnectionAlive(_ alive: Bool) {
        connectionAlive = alive
    }

    package func close() async throws {
        let gate = closeGate
        closeGate = nil
        await gate?.waitUntilOpen()
        isClosed = true
        eventContinuation?.finish()
        eventContinuation = nil
        liveStreamID = nil
        attachContinuation?.finish()
        attachContinuation = nil
        liveAttachID = nil
    }

    /// Explicit `end()` on the stream: finishes it gracefully, exactly like
    /// the real channel closed by its consumer.
    private func endStream(id: UInt64) async {
        let gate = nextEventEndGate
        nextEventEndGate = nil
        await gate?.waitUntilOpen()
        guard liveStreamID == id else { return }
        eventContinuation?.finish()
        eventContinuation = nil
        liveStreamID = nil
    }

    private func recordAttachInput(_ input: TerminalAttachInput) {
        attachInputs.append(input)
    }

    /// Explicit `end()` on the session: finishes it gracefully, exactly like
    /// the real channel closed by its consumer. Drains the input recording
    /// first — `end()` finishes the input queue before calling this — so
    /// tests can assert on `attachInputs` without polling.
    private func endAttach(id: UInt64) async {
        await attachInputTask?.value
        attachInputTask = nil
        guard liveAttachID == id else { return }
        attachContinuation?.finish()
        attachContinuation = nil
        liveAttachID = nil
    }
}

private extension Sequence<EventSubscription> {
    /// The first pane-scoped entry naming a pane in `missing`, if any.
    func firstMissingPane(in missing: Set<String>) -> String? {
        for subscription in self {
            guard case .pane(_, let paneID) = subscription, missing.contains(paneID) else {
                continue
            }
            return paneID
        }
        return nil
    }
}

/// Hands scripted transports to an `EventsSession`'s `connect` closure in
/// order, one per dial, and counts the dials. The last entry repeats if the
/// session reconnects more often than the test scripted.
package actor SequencedTransportConnector {
    private let transports: [ScriptedTransport]
    package private(set) var connectCount = 0

    package init(_ transports: [ScriptedTransport]) {
        precondition(!transports.isEmpty)
        self.transports = transports
    }

    package func connect() async throws -> any Transport {
        let transport = transports[min(connectCount, transports.count - 1)]
        connectCount += 1
        return transport
    }
}

/// A one-shot test gate that exposes when a scripted transport call has
/// captured its response, then holds that response until the test releases it.
package actor ScriptedTransportCallGate {
    package init() {}
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var entryWaiters: [
        (count: Int, continuation: CheckedContinuation<Void, Never>)
    ] = []
    package private(set) var entryCount = 0

    package func waitUntilOpen() async {
        entryCount += 1
        let reached = entryWaiters.filter { entryCount >= $0.count }
        entryWaiters.removeAll { entryCount >= $0.count }
        for waiter in reached {
            waiter.continuation.resume()
        }
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    package func waitForEntry(count: Int = 1) async {
        guard entryCount < count else { return }
        await withCheckedContinuation { continuation in
            entryWaiters.append((count, continuation))
        }
    }

    package func open() {
        isOpen = true
        let resuming = waiters
        waiters.removeAll()
        for waiter in resuming { waiter.resume() }
    }
}
