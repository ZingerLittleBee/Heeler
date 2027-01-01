import Foundation
import Observation
import HeelerCore

/// One Host in a launch sheet's Host picker: the Host's name alone, and the
/// Servers it offers there (ADR 0047).
package struct LaunchHostChoice: Identifiable, Equatable, Sendable {
    package let id: HostMachine.Connection
    package let name: String
    package let servers: [Host]

    package static func grouped(_ hosts: [Host]) -> [Self] {
        return HostMachine.grouped(hosts).map { machine in
            Self(
                id: machine.id,
                name: machine.members.compactMap(\.sharedHostName).first ?? machine.name,
                servers: machine.members)
        }
    }

    package static func serverLabel(for server: Host) -> String {
        server.serverKey?.label ?? server.serverKind.displayName
    }
}

/// The new-agent flow's form logic (#12, User Story 8): pick a Host, pick a
/// launch target (an existing Workspace, or a new one at a remote directory),
/// detect and select an installed Agent, parse its native arguments, and
/// dispatch it via the Transport launch flow. The started pane surfaces in
/// the Console through the store's normal snapshot/delta machinery; on
/// success the store reports the started Agent's Console identity so the
/// owning screen can open it right away.
///
/// Kept off the SSH types (standing repo rule): it talks to injected closures
/// over the `ConsoleStore`, so it is testable against a scripted transport.
@MainActor
@Observable
package final class StartAgentStore {
    package enum State: Equatable {
        /// Editing the form; no start in flight.
        case editing
        /// An `agent.start` RPC is in flight.
        case starting
        /// The last start failed; the message is user-facing.
        case failed(String)
        /// The start succeeded; the payload is the started Agent's Console
        /// identity, which the owner opens after the screen dismisses.
        case started(ConsoleAgent.ID)
        /// A Template started a program that is running and is no Agent until it
        /// reports. Its row is in the Terminals list, and an Agent detail would
        /// read as gone.
        case startedAsTerminal
    }

    package enum AgentDiscoveryState: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    /// The Agent kinds and Templates a Host reported when it was last asked.
    package struct DetectedAgents: Equatable, Sendable {
        package let kinds: [SupportedAgentKind]
        package let templates: [AgentTemplate]

        package init(kinds: [SupportedAgentKind], templates: [AgentTemplate] = []) {
            self.kinds = kinds
            self.templates = templates
        }
    }

    /// What the form's Agent picker can hold. Choosing a preset jumps the
    /// picker to that preset's harness and selects the preset.
    package enum AgentChoice: Hashable {
        case kind(SupportedAgentKind)
        case preset(LaunchPreset.ID)
        case template(AgentTemplate)
    }

    /// A complete choice, with what it starts under, read once at submit.
    private enum Launch {
        case kind(SupportedAgentKind, arguments: [String], name: String)
        case template(AgentTemplate, name: String?)

        var kind: SupportedAgentKind? {
            if case .kind(let kind, _, _) = self { kind } else { nil }
        }
    }

    /// Context inherited when the flow opens from an agent's own screen: the
    /// launch reuses that agent's Host, workspace, and working directory
    /// instead of asking for all three again. The new agent lands in a fresh
    /// tab beside the one it was started from, in the same directory.
    package struct LaunchOrigin: Equatable, Sendable {
        package let hostID: Host.ID
        package let workspaceID: String
        package let cwd: String

        package init(
            hostID: Host.ID,
            workspaceID: String,
            cwd: String
        ) {
            self.hostID = hostID
            self.workspaceID = workspaceID
            self.cwd = cwd
        }
    }

    package struct Place: Equatable, Sendable {
        package let hostID: Host.ID
        package let workspaceID: String?
        package let directory: String
        package let startsInNewWorktree: Bool

        package init(
            hostID: Host.ID, workspaceID: String?, directory: String, startsInNewWorktree: Bool
        ) {
            self.hostID = hostID
            self.workspaceID = workspaceID
            self.directory = directory
            self.startsInNewWorktree = startsInNewWorktree
        }
    }

    /// New Agent from Send to Agent on a pull request or an issue (ADR 0065):
    /// where the form opens, and how its Worktree follows the item while the
    /// chosen Workspace is a checkout of the item's repository. The message
    /// goes to the new Agent's Composer from the sheet, not from here.
    package struct GitHubLaunch {
        /// A checkout of the item's repository that one of the Host's Agents
        /// works in, from Send to Agent's checkout read.
        package struct Checkout: Equatable, Sendable {
            package let hostID: Host.ID
            package let workspaceID: String
            /// The Agent that works in it, as its row names it.
            package let agentName: String
            /// git's top level, where the starting commit is fetched.
            package let topLevel: String
            /// The remote that names the item's repository.
            package let remote: String
            /// Each branch checked out in one of the repository's
            /// Worktrees, this checkout among them, with that Worktree's
            /// directory as the Agent's row shows one.
            package let checkedOut: [String: String]

            package init(
                hostID: Host.ID,
                workspaceID: String,
                agentName: String,
                topLevel: String,
                remote: String,
                checkedOut: [String: String]
            ) {
                self.hostID = hostID
                self.workspaceID = workspaceID
                self.agentName = agentName
                self.topLevel = topLevel
                self.remote = remote
                self.checkedOut = checkedOut
            }
        }

        /// `owner/name`.
        package let repository: String
        /// The Host's name, for the Workspace footer.
        package let hostName: String
        /// The Server the form opens on.
        package let hostID: Host.ID?
        /// The Workspace the form opens on; nil leaves the form's own choice.
        package let workspaceID: String?
        /// What a Worktree starts from; nil leaves the Worktree to the
        /// form's own rules, as for an issue whose repository's default
        /// branch is unknown.
        package let source: GitHubWorktreeStart.Source?
        /// The repository's default branch, when the detail read it.
        package let defaultBranch: String?
        /// Every checkout of the repository the Host's Agents work in.
        package let checkouts: [Checkout]
        /// Fetches the starting commit on a Server
        /// (`GitHubStore.worktreeStart`).
        package let worktreeStart: (GitHubWorktreeStart, Host.ID) async throws -> String

        package init(
            repository: String,
            hostName: String,
            hostID: Host.ID?,
            workspaceID: String?,
            source: GitHubWorktreeStart.Source?,
            defaultBranch: String?,
            checkouts: [Checkout],
            worktreeStart: @escaping (GitHubWorktreeStart, Host.ID) async throws -> String
        ) {
            self.repository = repository
            self.hostName = hostName
            self.hostID = hostID
            self.workspaceID = workspaceID
            self.source = source
            self.defaultBranch = defaultBranch
            self.checkouts = checkouts
            self.worktreeStart = worktreeStart
        }
    }

    /// Where a Console-originated launch should create the Agent (#230).
    /// Origin launches skip this choice: they inherit the origin Workspace.
    package enum LaunchTarget: Equatable, Hashable {
        case existingWorkspace
        case newWorkspace
    }

    /// The Transport variant `submit()` dispatches. Invalid combinations
    /// (a Worktree of a Workspace that does not exist yet) cannot be
    /// represented.
    package enum LaunchDestination: Equatable, Sendable {
        case existingWorkspace
        case newWorktree(WorktreeSpec)
        case newWorkspace(NewWorkspaceSpec)
    }

    package enum ArgumentError: Error, Equatable {
        case danglingEscape
        case unclosedSingleQuote
        case unclosedDoubleQuote
        case controlCharacter

        package var message: String {
            switch self {
            case .danglingEscape:
                String(localized: "Arguments end with an unfinished escape.")
            case .unclosedSingleQuote:
                String(localized: "Arguments contain an unclosed single quote.")
            case .unclosedDoubleQuote:
                String(localized: "Arguments contain an unclosed double quote.")
            case .controlCharacter:
                String(localized: "Arguments contain an unsupported control character.")
            }
        }
    }

    /// The Servers the user can dispatch to, grouped into `hostChoices`.
    package private(set) var hosts: [Host]
    /// Each Host once, by its name alone, holding the Servers it offers here.
    package var hostChoices: [LaunchHostChoice] { LaunchHostChoice.grouped(hosts) }

    /// Non-nil when the flow was opened from an agent rather than the
    /// Console: Host, workspace, and working directory are already decided,
    /// so the form collapses to the agent fields.
    package let origin: LaunchOrigin?

    /// Non-nil when the flow was opened from a pull request or an issue.
    package let gitHubLaunch: GitHubLaunch?

    private let place: Place?

    /// Whether a change of `selectedHostID` is someone's pick, to remember.
    /// The pick `init` makes is a default: remembered, it would write the
    /// defaults each time a sheet's parent builds the form again, and on
    /// iOS 27.3 that write invalidates the parent's `@AppStorage`, which
    /// builds the form again, without end.
    @ObservationIgnored private var remembersHostPicks = false
    @ObservationIgnored private var isApplyingAutomaticPreset = false

    package var selectedHostID: Host.ID? {
        didSet {
            directories.connection = selectedHostConnection
            // A workspace belongs to one Host; switching Hosts drops a stale
            // pick so it can never target the wrong session.
            if selectedHostID != oldValue {
                if remembersHostPicks, origin == nil, let selectedHostID,
                    hosts.contains(where: { $0.id == selectedHostID })
                {
                    recents.rememberHost(selectedHostID)
                }
                pickedWorkspaceID = nil
                agentDiscoveryRun &+= 1
                isRefreshingAgents = false
                agentRefreshFailed = false
                clearAgents()
                agentDiscoveryState = .idle
                restoreLaunchTarget()
                newWorkspaceLabel = ""
                startsInNewWorktree = false
                worktreeBranch = ""
                worktreeBase = ""
            }
        }
    }

    package var selectedHostChoice: LaunchHostChoice? {
        guard let selectedHostID else { return nil }
        return hostChoices.first { choice in
            choice.servers.contains { $0.id == selectedHostID }
        }
    }

    package var serversForSelectedHost: [Host] {
        selectedHostChoice?.servers ?? []
    }

    /// Shown only when the selected Host offers more than one Server here.
    package var offersServerChoice: Bool {
        serversForSelectedHost.count > 1
    }

    package var selectedHostConnection: HostMachine.Connection? {
        get { selectedHostChoice?.id }
        set {
            guard let newValue else {
                selectedHostID = nil
                return
            }
            selectHost(newValue)
        }
    }

    package var launchUnavailableMessage: String? { selectedHost.flatMap { capabilities($0).rexAgentLaunchUnavailable } }

    package var serverAvailabilities: [Host.ID: LaunchServerAvailability] {
        serversForSelectedHost.reduce(into: [:]) { $0[$1.id] = serverAvailability($1) }
    }

    package var selectedServerAvailability: LaunchServerAvailability {
        selectedHost.map(serverAvailability) ?? .ready
    }

    package var selectedServerNotice: LaunchServerNotice? {
        guard let server = selectedHost else { return nil }
        let availability = serverAvailability(server)
        guard !availability.isReady else { return nil }
        let redialedFrom = redialingServers[server.id]
        let shown = availability.readiness == .connecting ? redialedFrom ?? availability : availability
        guard let title = shown.title else { return nil }
        return LaunchServerNotice(
            id: server.id, title: title, suggestion: shown.suggestion, detail: shown.detail,
            isChecking: redialedFrom != nil || availability.readiness == .connecting,
            offersRetry: availability.offersRetry && redialedFrom == nil)
    }

    package var offersServerRecheck: Bool {
        isCheckingServers || serversForSelectedHost.contains { serverAvailability($0).offersRetry }
    }

    package var isCheckingServers: Bool {
        serversForSelectedHost.contains { redialingServers[$0.id] != nil }
    }

    package func recheckSelectedServerIfUnavailable() async {
        guard !selectedServerAvailability.isReady else { return }
        await beginRecheckUnavailableServers()?.value
    }

    @discardableResult
    package func beginRecheckUnavailableServers() -> Task<Void, Never>? {
        let targets = serversForSelectedHost.filter {
            serverAvailability($0).offersRetry && redialingServers[$0.id] == nil
        }
        guard !targets.isEmpty else { return nil }
        for target in targets {
            redialingServers[target.id] = serverAvailability(target)
        }
        let ids = targets.map(\.id)
        return Task {
            let dials = ids.map { id in
                Task {
                    await self.redialServer(id)
                    self.redialingServers[id] = nil
                }
            }
            for dial in dials {
                await dial.value
            }
        }
    }

    package func retryServer(_ id: Host.ID) async {
        guard let server = hosts.first(where: { $0.id == id }) else { return }
        let siblings = serverAvailability(server).failureScope == .host
            ? serversForSelectedHost.filter { sibling in
                let availability = serverAvailability(sibling)
                return sibling.id != id && availability.offersRetry && availability.failureScope == .host
            }
            : []
        let targets = ([server] + siblings).filter { redialingServers[$0.id] == nil }
        for target in targets {
            redialingServers[target.id] = serverAvailability(target)
        }
        let dials = targets.map { target in Task { await self.redialServer(target.id) } }
        for dial in dials {
            await dial.value
        }
        for target in targets {
            redialingServers[target.id] = nil
        }
    }

    package func rediscoverAgentsAfterReconnect() async {
        guard selectedServerAvailability.isReady else { return }
        // Lists that show stay, with any pick made in them, while the Host is
        // asked again: after an ask behind them failed, whether or not it left
        // its failure over them, and while one is still out, since the link
        // it went out on may be the one that was replaced.
        if agentRefreshFailed || isRefreshingAgents, let hostID = discoveryHostID {
            await refreshAgents(on: hostID)
        } else if case .failed = agentDiscoveryState {
            await discoverAgents()
        }
    }

    package var discoveryHostID: Host.ID? {
        guard let selectedHost, capabilities(selectedHost).rexAgentLaunchUnavailable == nil else { return nil }
        return selectedHost.id
    }

    package func updateHosts(_ next: [Host]) {
        guard next != hosts else { return }
        hosts = next
        if let selectedHostID, !next.contains(where: { $0.id == selectedHostID }) {
            self.selectedHostID = nil
        }
        directories.connection = selectedHostConnection
    }

    package func selectHost(_ connection: HostMachine.Connection) {
        guard let choice = hostChoices.first(where: { $0.id == connection }),
            selectedHostChoice?.id != connection
        else { return }
        selectedHostID = recents.preferredHostID(in: choice.servers) ?? choice.servers.first?.id
    }

    /// The existing Workspace the agent starts in: what the user picked, else
    /// the one they last started an agent in on this Host, else the Host's
    /// first.
    ///
    /// Nil while the Host reports no Workspaces at all. Existing-Workspace
    /// and origin launches cannot submit until a concrete Workspace is
    /// available; New Workspace does not use this pick.
    package var selectedWorkspaceID: String? {
        get {
            // The origin agent is living proof its workspace exists, so it
            // wins outright rather than being filtered against a snapshot
            // that may not have landed yet.
            if let origin { return origin.workspaceID }
            let available = workspaces
            if let pickedWorkspaceID,
                available.contains(where: { $0.id == pickedWorkspaceID })
            {
                return pickedWorkspaceID
            }
            if let selectedHostID, let remembered = recents.workspaceID(for: selectedHostID),
                available.contains(where: { $0.id == remembered })
            {
                return remembered
            }
            return available.first?.id
        }
        set { pickedWorkspaceID = newValue }
    }

    /// The user's explicit pick; nil means "follow the default above". Kept
    /// separate so a snapshot arriving after the sheet opens still gets to
    /// supply the default.
    private var pickedWorkspaceID: String?
    /// The unique live-agent name required by herdr protocol 17. Optional in
    /// the form: empty falls back to a kind-derived name (`claude`,
    /// `claude-2`, …), mirroring how the herdr TUI labels unnamed agents.
    package var name: String = ""
    /// The canonical kind selected from the Host availability probe. Each
    /// probe defaults it to the kind last started, when this Host has it,
    /// else the Host's first. Switching harnesses restores that harness's
    /// remembered Launch Preset when available.
    package var selectedAgentKind: SupportedAgentKind? {
        didSet {
            if !isChoosingAgent { agentWasPicked = true }
            if selectedAgentKind != nil { selectedTemplate = nil }
            guard selectedAgentKind != oldValue else { return }
            if let selectedPreset, selectedPreset.kind == selectedAgentKind {
                return
            }
            applyRememberedPreset(for: selectedAgentKind)
        }
    }
    /// The Launch Preset the Agent starts from (#622); nil starts the
    /// harness as the form describes it. Picking one picks its harness and
    /// remembers the choice for that harness.
    package var selectedPresetID: LaunchPreset.ID? {
        didSet {
            guard !isApplyingAutomaticPreset else { return }
            if !isChoosingAgent { agentWasPicked = true }
            if selectedPresetID == nil {
                if oldValue != nil, let selectedAgentKind {
                    recents.rememberPreset(nil, for: selectedAgentKind)
                }
                return
            }
            guard let selectedPreset else {
                withAutomaticPreset { selectedPresetID = nil }
                return
            }
            if selectedAgentKind != selectedPreset.kind {
                selectedAgentKind = selectedPreset.kind
            }
            recents.rememberPreset(selectedPreset.id, for: selectedPreset.kind)
        }
    }

    private func withAutomaticPreset(_ body: () -> Void) {
        let previous = isApplyingAutomaticPreset
        isApplyingAutomaticPreset = true
        defer { isApplyingAutomaticPreset = previous }
        body()
    }

    private func applyRememberedPreset(for kind: SupportedAgentKind?) {
        let chosen: LaunchPreset.ID?
        if let kind {
            let matching = availablePresets.filter { $0.kind == kind }
            switch recents.presetChoice(for: kind) {
            case .preset(let id) where matching.contains(where: { $0.id == id }):
                chosen = id
            case .noPreset:
                chosen = nil
            case .preset, nil:
                chosen = matching.count == 1 ? matching[0].id : nil
            }
        } else {
            chosen = nil
        }
        withAutomaticPreset {
            selectedPresetID = chosen
        }
    }
    /// The Template selected in place of a kind.
    package var selectedTemplate: AgentTemplate? {
        didSet {
            if !isChoosingAgent { agentWasPicked = true }
            if selectedTemplate != nil { selectedAgentKind = nil }
        }
    }
    /// Whether the kind, Launch Preset or Template was picked in the form
    /// since detection last chose one. A choice detection made is made again
    /// from each new answer; a pick is kept while the Host still has it.
    @ObservationIgnored private var agentWasPicked = false
    @ObservationIgnored private var isChoosingAgent = false

    private func choosingAgent(_ body: () -> Void) {
        let previous = isChoosingAgent
        isChoosingAgent = true
        defer { isChoosingAgent = previous }
        body()
    }
    /// Either one, as the form's picker holds it. Choosing a preset from the
    /// menu selects both the preset and its harness, so the picker reads back
    /// as `.kind(preset.kind)`.
    package var selectedAgent: AgentChoice? {
        get {
            selectedTemplate.map(AgentChoice.template) ?? selectedAgentKind.map(AgentChoice.kind)
        }
        set {
            switch newValue {
            case .kind(let kind): selectedAgentKind = kind
            case .preset(let id): selectedPresetID = id
            case .template(let template): selectedTemplate = template
            case nil:
                selectedAgentKind = nil
                selectedTemplate = nil
            }
        }
    }
    /// Optional native arguments, parsed into argv without invoking a shell.
    /// The editor disables smart punctuation at the UIKit input-trait layer;
    /// parsing still normalizes any smart characters supplied by paste or a
    /// third-party keyboard without mutating the live editing buffer.
    package var arguments: String = ""
    /// Optional first prompt for the new Agent. Sent as launch arguments
    /// after the Arguments field and any Launch Preset, so it needs no quoting.
    package var prompt: String = ""
    /// The most the prompt may take of the launch line. Linux cuts a line past
    /// 4,095 bytes, without an error, while a new Pane's shell is still
    /// starting; the rest is left for the program and its other arguments.
    /// A longer prompt is saved on the Host as a file for the Agent to read.
    package static let inlinePromptByteLimit = 3000
    /// The most the form takes at all.
    package static let promptByteLimit = 100_000
    /// Existing Workspace vs New Workspace on the Console-originated form.
    /// Switching target drops an incompatible Worktree request so it cannot
    /// ride along with a launch that has no source Workspace.
    package var launchTarget: LaunchTarget = .existingWorkspace {
        didSet {
            if launchTarget != oldValue {
                startsInNewWorktree = false
                worktreeBranch = ""
                worktreeBase = ""
            }
        }
    }
    /// Remote directory for a New Workspace launch. Optional: empty resolves
    /// to the Host's home directory at submit. Trimmed before use.
    package var newWorkspaceDirectory: String = ""
    package var initialBrowseDirectory: String? {
        Self.nonEmptyTrimmed(newWorkspaceDirectory).flatMap { RemoteHostPath.isAbsolute($0) ? $0 : nil }
    }

    /// Selecting a directory switches the draft destination without starting
    /// an Agent, and remembers the path for this Host. Dismissing the browser
    /// never changes the current selection.
    package func selectDirectory(_ path: String) {
        guard offersNewWorkspace, RemoteHostPath.isAbsolute(path) else { return }
        newWorkspaceDirectory = path
        directories.use(path)
        selectNewWorkspace()
    }

    /// Switches the draft destination to a New Workspace launch. Allowed
    /// without a browsed directory: a name-only workspace resolves to the
    /// Host's home directory at submit.
    package func selectNewWorkspace() {
        guard offersNewWorkspace else { return }
        launchTarget = .newWorkspace
    }

    package func selectExistingWorkspace(_ id: String) {
        guard origin == nil, workspaces.contains(where: { $0.id == id }) else { return }
        selectedWorkspaceID = id
        launchTarget = .existingWorkspace
    }
    /// Optional label for a New Workspace launch. Empty or whitespace
    /// becomes nil so herdr applies its default.
    package var newWorkspaceLabel: String = ""
    /// Optional label for the tab the launch creates. Empty or whitespace
    /// becomes nil so herdr or a title plugin names the tab. Unlike the
    /// agent's name it is free text: herdr's slug rule applies to agents,
    /// not tabs.
    package var tabLabel: String = ""
    /// Whether the launch targets a fresh git worktree of the selected
    /// workspace's repository instead of the workspace itself (#97).
    /// Turning it on populates an empty branch with a generated
    /// `<adjective>-<noun>-<4hex>` name.
    package var startsInNewWorktree = false {
        didSet {
            if startsInNewWorktree, !oldValue, offersWorktree,
                Self.nonEmptyTrimmed(worktreeBranch) == nil
            {
                worktreeBranch = suggestedGitHubBranch ?? generateWorktreeBranch()
            }
        }
    }
    /// Branch for the new worktree, pre-filled with a generated
    /// `<adjective>-<noun>-<4hex>` name when enabled; empty on Herdr TUI still
    /// falls back to herdr's server-generated branch. Validated client-side
    /// because herdr folds every git failure into one raw-stderr error code.
    package var worktreeBranch: String = ""
    /// Optional base commit-ish for the new branch; empty branches off HEAD.
    /// Not validated: any rev syntax is legal here, so the server's message
    /// passthrough is the honest feedback.
    package var worktreeBase: String = ""

    /// Replaces the worktree branch with a fresh random
    /// `<adjective>-<noun>-<4hex>` name, avoiding repeating the current value
    /// when the generator produces another.
    package func regenerateWorktreeBranch() {
        let previous = Self.nonEmptyTrimmed(worktreeBranch)
        var candidate = generateWorktreeBranch()
        if let previous, candidate == previous {
            candidate = generateWorktreeBranch()
        }
        worktreeBranch = candidate
    }

    package private(set) var state: State = .editing
    package private(set) var agentDiscoveryState: AgentDiscoveryState = .idle
    package private(set) var availableAgentKinds: [SupportedAgentKind] = []
    /// The Host's Templates, offered beside the kinds.
    package private(set) var availableTemplates: [AgentTemplate] = []
    /// Whether the Host is being asked again behind lists that already show.
    package private(set) var isRefreshingAgents = false
    /// Whether the last ask behind showing lists failed, so it is made again
    /// once the Host is back.
    @ObservationIgnored private var agentRefreshFailed = false
    /// Counts the asks, so that only the latest one's answer lands.
    @ObservationIgnored private var agentDiscoveryRun: UInt64 = 0

    private let workspacesProvider: (Host.ID) -> [ConsoleWorkspace]
    /// The names already live on a Host, so a generated default never collides
    /// with them. A herdr-core Host's Terminals hold theirs whether or not they
    /// are Agents. herdr's duplicate check ignores detected kind labels, but the
    /// Console reports those as names too, and skipping them merely bumps the
    /// suffix.
    private let existingAgentNames: (Host.ID) -> Set<String>
    private let discoverAgentKinds: (Host.ID) async throws -> [SupportedAgentKind]
    private let discoverTemplates: (Host.ID) async throws -> [AgentTemplate]
    /// What a Host reported the last time it was asked, if it was and a launch
    /// from that list is still sound: the form opens on it while it asks again.
    private let knownAgents: (Host.ID) -> DetectedAgents?
    /// Resolves the Host's home directory for a name-only New Workspace
    /// launch; fetched at submit so an unreachable Host never blocks editing.
    private let remoteHome: (Host.ID) async throws -> String
    /// Whether a Host's desktop app could apply a typed Workspace name now.
    private let offersDesktopAppNames: (Host.ID) -> Bool
    /// Whether a connected Host serves Worktrees, which a herdr-core Host's
    /// platform decides.
    private let offersConnectedWorktrees: (Host.ID) -> Bool
    private let capabilities: (Host) -> HostCapabilities
    private let serverAvailability: (Host) -> LaunchServerAvailability
    private let redialServer: (Host.ID) async -> Void
    private var redialingServers: [Host.ID: LaunchServerAvailability] = [:]
    /// Dispatches the assembled request through the matching Transport
    /// launch variant.
    private let start: (AgentLaunchRequest, LaunchDestination, Host.ID) async throws -> Agent
    private let startTemplate: (TemplateLaunchRequest, Host.ID) async throws -> Agent
    /// Suspends (bounded) until the started Agent is visible in the Console.
    /// The row the owner navigates to exists only after the post-start resync
    /// lands; waiting here keeps the opened detail from flashing its
    /// missing-Agent placeholder over a launch that just succeeded.
    private let awaitAgentVisible: (ConsoleAgent.ID) async -> Void
    private let isAgentListed: (ConsoleAgent.ID) -> Bool
    private let programExit: (ConsoleAgent.ID) -> ProgramExit?
    private let recordLaunchPreset: (String, ConsoleAgent.ID) -> Void
    @ObservationIgnored private let recents: RecentLaunchStore
    package let directories: WorkspaceDirectories
    /// The device's Launch Presets, read when the form shows them.
    private let presetsProvider: () -> [LaunchPreset]
    /// The variable a harness's Accounts set on a Host (its Accounts'
    /// `variable`, else the harness's own); nil when neither is known.
    private let accountVariable: (Host.ID, SupportedAgentKind) async throws -> String?
    /// Saves a prompt too long for the launch line on the Host; returns its path.
    private let stagePrompt: (String, Host.ID) async throws -> String
    /// Generates a random default worktree branch matching herdr TUI.
    private let generateWorktreeBranch: () -> String
    /// In-flight guard flipped synchronously before the first await, so a
    /// double-tap cannot dispatch the same command twice through the window
    /// before `state == .starting` disables the button.
    private var isStarting = false

    package init(
        hosts: [Host],
        workspaces: @escaping (Host.ID) -> [ConsoleWorkspace],
        existingAgentNames: @escaping (Host.ID) -> Set<String>,
        discoverAgentKinds: @escaping (Host.ID) async throws -> [SupportedAgentKind],
        discoverTemplates: @escaping (Host.ID) async throws -> [AgentTemplate] = { _ in [] },
        knownAgents: @escaping (Host.ID) -> DetectedAgents? = { _ in nil },
        startTemplate: @escaping (TemplateLaunchRequest, Host.ID) async throws -> Agent = { _, _ in
            throw TransportError.hostFeatureUnavailable(feature: String(localized: "Templates"))
        },
        remoteHome: @escaping (Host.ID) async throws -> String,
        start: @escaping (AgentLaunchRequest, LaunchDestination, Host.ID) async throws -> Agent,
        awaitAgentVisible: @escaping (ConsoleAgent.ID) async -> Void,
        isAgentListed: @escaping (ConsoleAgent.ID) -> Bool = { _ in true },
        programExit: @escaping (ConsoleAgent.ID) -> ProgramExit? = { _ in nil },
        recordLaunchPreset: @escaping (String, ConsoleAgent.ID) -> Void = { _, _ in },
        origin: LaunchOrigin? = nil,
        gitHubLaunch: GitHubLaunch? = nil,
        place: Place? = nil,
        recents: RecentLaunchStore = RecentLaunchStore(),
        offersDesktopAppNames: @escaping (Host.ID) -> Bool = { _ in false },
        offersConnectedWorktrees: @escaping (Host.ID) -> Bool = { _ in false },
        capabilities: @escaping (Host) -> HostCapabilities = \.capabilities,
        serverAvailability: @escaping (Host) -> LaunchServerAvailability = { _ in .ready },
        redialServer: @escaping (Host.ID) async -> Void = { _ in },
        presets: @escaping () -> [LaunchPreset] = { [] },
        accountVariable: @escaping (Host.ID, SupportedAgentKind) async throws -> String? = { _, kind in
            kind.configDirectoryVariable
        },
        generateWorktreeBranch: @escaping () -> String = { GitBranchName.generatedWorktreeBranch() },
        stagePrompt: @escaping (String, Host.ID) async throws -> String = { _, _ in
            throw AttachmentStagingError.transferFailed
        }
    ) {
        self.stagePrompt = stagePrompt
        self.offersDesktopAppNames = offersDesktopAppNames
        self.offersConnectedWorktrees = offersConnectedWorktrees
        self.presetsProvider = presets
        self.accountVariable = accountVariable
        self.generateWorktreeBranch = generateWorktreeBranch
        let hostChoices = LaunchHostChoice.grouped(hosts)
        self.hosts = hosts
        self.capabilities = capabilities
        self.serverAvailability = serverAvailability
        self.redialServer = redialServer
        self.origin = origin
        self.gitHubLaunch = gitHubLaunch
        self.place = place
        self.workspacesProvider = workspaces
        self.existingAgentNames = existingAgentNames
        self.discoverAgentKinds = discoverAgentKinds
        self.discoverTemplates = discoverTemplates
        self.knownAgents = knownAgents
        self.remoteHome = remoteHome
        self.start = start
        self.startTemplate = startTemplate
        self.awaitAgentVisible = awaitAgentVisible
        self.isAgentListed = isAgentListed
        self.programExit = programExit
        self.recordLaunchPreset = recordLaunchPreset
        self.recents = recents
        self.directories = WorkspaceDirectories(recents: recents)
        // Origin wins; else the item's Server; else the Server last chosen
        // here; else the one Host's first Server when there is only one Host.
        self.selectedHostID =
            origin?.hostID
            ?? gitHubLaunch?.hostID
            ?? place?.hostID
            ?? recents.preferredHostID(in: hosts)
            ?? (hostChoices.count == 1 ? hostChoices.first?.servers.first?.id : nil)
        pickedWorkspaceID = gitHubLaunch?.workspaceID ?? place?.workspaceID
        directories.connection = selectedHostConnection
        restoreLaunchTarget()
        remembersHostPicks = true
    }

    private func restoreLaunchTarget() {
        if let place, place.hostID == selectedHostID {
            launchTarget = place.workspaceID == nil ? .newWorkspace : .existingWorkspace
            newWorkspaceDirectory = place.workspaceID == nil ? place.directory : ""
            startsInNewWorktree = place.startsInNewWorktree
        } else if origin == nil, gitHubLaunch == nil, let selectedHostID,
            let source = recents.worktreeSource(for: selectedHostID)
        {
            launchTarget = .newWorkspace
            newWorkspaceDirectory = source
        } else {
            launchTarget = .existingWorkspace
            newWorkspaceDirectory = ""
        }
    }

    // MARK: From a pull request or an issue

    /// The checkout of the item's repository that the chosen Workspace is,
    /// while the Agent starts in an existing Workspace.
    package var gitHubCheckout: GitHubLaunch.Checkout? {
        guard let gitHubLaunch, origin == nil, launchTarget == .existingWorkspace,
            let selectedHostID, let selectedWorkspaceID
        else { return nil }
        return gitHubLaunch.checkouts.first { $0.hostID == selectedHostID && $0.workspaceID == selectedWorkspaceID }
    }

    /// The Worktree follows the item: its branch, what it starts from, and
    /// what the footer says. Only in a checkout of the item's repository.
    package var followsGitHubItem: Bool {
        offersWorktree && gitHubWorktreeSource != nil
    }

    private var gitHubWorktreeSource: GitHubWorktreeStart.Source? {
        guard gitHubCheckout != nil else { return nil }
        return gitHubLaunch?.source
    }

    /// The directory on the Host where a checkout of the repository has
    /// `branch` checked out, where git would refuse it a second time.
    private func gitHubHolder(of branch: String) -> String? {
        gitHubLaunch?.checkouts.lazy.compactMap { $0.checkedOut[branch] }.first
    }

    /// The pull request's branch, which a Worktree can check out at the pull
    /// request's commits. A fork's branch named as the repository's default
    /// one is not: on the Host that name is the user's own branch.
    private var gitHubPullRequestBranch: String? {
        guard case .pullRequest(_, let head, let isCrossRepository) = gitHubWorktreeSource, !head.isEmpty,
            !(isCrossRepository && head == gitHubLaunch?.defaultBranch)
        else { return nil }
        return head
    }

    /// A pull request's own branch while no checkout on the Host holds it,
    /// else a generated one; nil when the Worktree does not follow the item.
    private var suggestedGitHubBranch: String? {
        guard followsGitHubItem else { return nil }
        if let head = gitHubPullRequestBranch, gitHubHolder(of: head) == nil {
            return head
        }
        return generateWorktreeBranch()
    }

    /// The Workspace footer when opened from an item: which Agent's
    /// checkout of the repository it is, or that the Host has none.
    package var gitHubWorkspaceNote: String? {
        guard let gitHubLaunch, origin == nil, launchTarget == .existingWorkspace else { return nil }
        if let checkout = gitHubCheckout {
            return String(localized: "The checkout of \(gitHubLaunch.repository) that \(checkout.agentName) works in.")
        }
        guard gitHubLaunch.checkouts.isEmpty else { return nil }
        return String(localized: "No Agent on \(gitHubLaunch.hostName) works in \(gitHubLaunch.repository) yet. Choose a folder.")
    }

    /// The Worktree footer while it follows the item and the branch is
    /// usable; `worktreeBranchErrorMessage` says what is wrong otherwise.
    package var gitHubWorktreeNote: String? {
        guard followsGitHubItem, let gitHubLaunch, let source = gitHubWorktreeSource else { return nil }
        guard startsInNewWorktree else {
            return String(localized: "Run the Agent in a clean checkout instead of the one above.")
        }
        let repository = gitHubLaunch.repository
        let branch = worktreeBranch.trimmingCharacters(in: .whitespacesAndNewlines)
        switch source {
        case .pullRequest(_, let head, _):
            if branch == gitHubPullRequestBranch {
                return String(localized: "A fresh checkout of \(repository) on this pull request's branch.")
            }
            // The new branch starts from the commits fetched at Start, never
            // from a local branch of the same name, which may have diverged.
            if let holder = gitHubHolder(of: head) {
                return String(localized: "\(head) is checked out in \(holder), so the worktree gets a new branch that starts from the pull request's latest commits.")
            }
            return String(localized: "A fresh checkout of \(repository) on a new branch that starts from the pull request's latest commits.")
        case .defaultBranch(let name):
            return String(localized: "A fresh checkout of \(repository) on a new branch that starts from \(name).")
        }
    }

    /// The Agent footer when opened from an item.
    package var gitHubAgentNote: String? {
        guard gitHubLaunch != nil else { return nil }
        return String(localized: "The message goes into the new Agent's Composer once it starts. Nothing is sent until you send it.")
    }

    /// What `submit()` fetches before it makes a Worktree that follows the
    /// item.
    private var pendingGitHubWorktreeStart: GitHubWorktreeStart? {
        guard followsGitHubItem, startsInNewWorktree, let checkout = gitHubCheckout,
            let source = gitHubWorktreeSource, let branch = Self.nonEmptyTrimmed(worktreeBranch)
        else { return nil }
        return GitHubWorktreeStart(
            directory: checkout.topLevel, remote: checkout.remote, source: source, branch: branch,
            isPullRequestBranch: branch == gitHubPullRequestBranch)
    }

    /// Whether the fresh-worktree variant is offered. An origin launch is
    /// defined by landing in the origin agent's directory, and a worktree
    /// launch lands in a brand-new checkout instead — the two cannot both
    /// hold, so the origin flow drops the option rather than silently
    /// ignoring the requested directory.
    package var offersWorktree: Bool {
        origin == nil
            && (selectedHost?.capabilities.worktrees != false
                || selectedHostID.map(offersConnectedWorktrees) == true)
    }

    package var canStartInNewWorktree: Bool {
        switch launchTarget {
        case .existingWorkspace: selectedWorkspaceID != nil
        case .newWorkspace: worktreeSourceDirectory != nil
        }
    }

    private var worktreeSourceDirectory: String? {
        guard launchTarget == .newWorkspace else { return nil }
        return Self.nonEmptyTrimmed(newWorkspaceDirectory)
    }

    /// Whether the form asks for Workspace and tab names. Its Agent name is
    /// independent of them.
    package var offersWorkspaceAndTabNames: Bool {
        selectedHost.map { capabilities($0).tabNames } != false
    }

    /// Whether New Workspace asks for a name. A herdr-core Host has none of its
    /// own, so only while its desktop app can apply one.
    package var offersWorkspaceName: Bool {
        offersWorkspaceAndTabNames || selectedHostID.map(offersDesktopAppNames) == true
    }

    /// A herdr-core Host, and a tmux Host, find Agents through the user's
    /// interactive shell (ADR 0032), not the Host's PATH.
    package var discoversThroughUserShell: Bool {
        selectedHost?.serverKind == .herdrCore || selectedHost?.serverKind == .tmux || selectedHost?.serverKind == .rex
    }

    private var selectedHost: Host? {
        hosts.first(where: { $0.id == selectedHostID })
    }

    /// Whether the form offers Existing vs New Workspace. Origin launches
    /// inherit the origin agent's Workspace and directory, so the choice
    /// would contradict that inheritance.
    package var offersNewWorkspace: Bool { origin == nil }

    /// The workspaces the selected Host knows; empty when no Host is picked.
    package var workspaces: [ConsoleWorkspace] {
        guard let selectedHostID else { return [] }
        return workspacesProvider(selectedHostID)
    }

    package var parsedArguments: Result<[String], ArgumentError> {
        Self.parseArguments(Self.normalizeSmartPunctuation(arguments))
    }

    package var argumentErrorMessage: String? {
        guard case .failure(let error) = parsedArguments else { return nil }
        return error.message
    }

    /// User-facing name feedback; nil while the field is empty (empty means
    /// "use the generated default").
    package var nameErrorMessage: String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return AgentName.validationError(trimmed)
    }

    /// The name `submit()` falls back to while the field is empty; nil until
    /// a Host and Agent are selected. Shown as the field's placeholder so the
    /// fallback is never a surprise.
    package var defaultAgentName: String? {
        guard let selectedHostID else { return nil }
        let taken = existingAgentNames(selectedHostID)
        if let selectedTemplate {
            return Self.defaultAgentName(forTemplate: selectedTemplate.name, taken: taken)
        }
        guard let kind = selectedAgentKind else { return nil }
        let base = selectedPreset.flatMap(Self.agentNameBase) ?? kind.rawValue
        return Self.defaultAgentName(base: base, taken: taken)
    }

    private var selectedHostRecordID: Host.ID? {
        selectedHostChoice?.servers.first?.id
    }

    /// The presets of the harnesses the selected Host has, offered in the
    /// Agent picker to jump straight to a preset and its harness.
    package var availablePresets: [LaunchPreset] {
        let hostRecordID = selectedHostRecordID
        return presetsProvider().filter {
            availableAgentKinds.contains($0.kind)
                && ($0.hostID == nil || $0.hostID == hostRecordID)
        }
    }

    /// The presets for the currently selected harness, offered by the Preset
    /// picker so another harness's presets never appear under it.
    package var selectedAgentPresets: [LaunchPreset] {
        guard let selectedAgentKind else { return [] }
        return availablePresets.filter { $0.kind == selectedAgentKind }
    }

    package var selectedPreset: LaunchPreset? {
        guard let selectedPresetID else { return nil }
        return availablePresets.first { $0.id == selectedPresetID }
    }

    /// A preset's name as an Agent name when herdr accepts it lowercased
    /// (`Work` gives `work`); nil otherwise.
    private static func agentNameBase(_ preset: LaunchPreset) -> String? {
        let name = preset.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return AgentName.validationError(name) == nil ? name : nil
    }

    /// A Template's command is its own, so the form asks for no arguments.
    package var offersArguments: Bool { selectedTemplate == nil }

    /// The Prompt field shows only for an Agent whose first prompt Heeler
    /// knows how to pass at launch.
    package var offersPrompt: Bool {
        selectedTemplate == nil && selectedAgentKind?.firstPromptArguments("") != nil
    }

    /// herdr types the launch into the Pane's shell and refuses an argument
    /// holding any control character (Unicode Cc), so the prompt goes as one
    /// line: line breaks and tabs separate it, and the rest are dropped.
    /// `CharacterSet.controlCharacters` also holds format characters such as
    /// the joiner inside an emoji, which herdr takes.
    private static func singleLinePrompt(_ prompt: String) -> String {
        prompt.components(separatedBy: CharacterSet.newlines.union(CharacterSet(charactersIn: "\t")))
            .map { line in
                var kept = String.UnicodeScalarView()
                kept.append(contentsOf: line.unicodeScalars.filter { $0.properties.generalCategory != .control })
                return String(kept).trimmingCharacters(in: .whitespaces)
            }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// A Template's start can wait out the program's first report, long enough
    /// for the form to say so.
    package var isStartingTemplate: Bool { state == .starting && selectedTemplate != nil }

    /// User-facing branch feedback; nil while the toggle is off or the field
    /// is empty (empty means "use herdr's generated branch").
    package var worktreeBranchErrorMessage: String? {
        guard startsInNewWorktree else { return nil }
        let branch = worktreeBranch.trimmingCharacters(in: .whitespacesAndNewlines)
        // Following an item, the branch is the user's to name: there is no
        // generated one to fall back to, and one checked out on the Host
        // cannot be checked out again.
        if followsGitHubItem {
            if let problem = GitBranchName.validationError(branch) { return problem }
            if let holder = gitHubHolder(of: branch) {
                return String(localized: "\(branch) is already checked out in \(holder).")
            }
            return nil
        }
        guard !branch.isEmpty else { return nil }
        return GitBranchName.validationError(branch)
    }

    /// User-facing prompt feedback; nil while it fits.
    package var promptErrorMessage: String? {
        guard offersPrompt, prompt.utf8.count > Self.promptByteLimit else { return nil }
        return String(localized: "The prompt is too long. Shorten it, or attach it as a file after the Agent starts.")
    }

    /// Whether the form is complete enough to dispatch.
    package var canSubmit: Bool {
        discoveryHostID != nil && hasLaunchTarget
            && selectedServerAvailability.isReady
            && nameErrorMessage == nil
            && promptErrorMessage == nil
            && hasCompleteAgentChoice
            && worktreeBranchErrorMessage == nil
            && state != .starting
    }

    /// A Template goes through no shell, so it stays open when discovery failed.
    private var hasCompleteAgentChoice: Bool {
        if selectedTemplate != nil { return true }
        return selectedAgentKind != nil && argumentErrorMessage == nil
            && agentDiscoveryState == .loaded
    }

    private var pendingLaunch: Launch? {
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let typedName = typed.isEmpty ? nil : typed
        if let selectedTemplate {
            return .template(selectedTemplate, name: typedName ?? defaultAgentName)
        }
        guard let selectedAgentKind, case .success(let arguments) = parsedArguments,
            let agentName = typedName ?? defaultAgentName
        else { return nil }
        return .kind(selectedAgentKind, arguments: arguments, name: agentName)
    }

    /// Existing Workspace and origin launches need a reported Workspace;
    /// a New Workspace launch is complete as chosen, because a name-only
    /// launch resolves its directory at submit.
    private var hasLaunchTarget: Bool {
        if origin != nil { return selectedWorkspaceID != nil }
        switch launchTarget {
        case .existingWorkspace:
            return selectedWorkspaceID != nil
        case .newWorkspace:
            // Directory is optional: a name-only launch falls back to the
            // Host's home directory at submit.
            return true
        }
    }

    /// Whether the sheet may be dismissed without abandoning an in-flight
    /// launch whose server-side outcome may already be committed.
    package var canDismiss: Bool {
        state != .starting
    }

    /// Opens on what the Host last reported, when it reported any Agent, and
    /// asks it again behind that. A Host not asked yet is asked behind the
    /// spinner.
    package func discoverAgents() async {
        guard let hostID = discoveryHostID, let known = knownAgents(hostID),
            !known.kinds.isEmpty || !known.templates.isEmpty
        else {
            await detectAgentsAgain()
            return
        }
        clearAgents()
        availableTemplates = known.templates
        availableAgentKinds = known.kinds
        selectDefaultAgent()
        agentDiscoveryState = .loaded
        await refreshAgents(on: hostID)
    }

    /// Asks the Host behind the spinner, whatever it last reported.
    package func detectAgentsAgain() async {
        agentDiscoveryRun &+= 1
        let run = agentDiscoveryRun
        isRefreshingAgents = false
        agentRefreshFailed = false
        clearAgents()
        guard let hostID = discoveryHostID else {
            agentDiscoveryState = .idle
            return
        }
        agentDiscoveryState = .loading
        // Heeler's own list does not depend on this one, so an ask that fails
        // leaves the form with Heeler's agents.
        let templates = (try? await discoverTemplates(hostID)) ?? []
        guard isCurrentDiscovery(run, on: hostID) else { return }
        availableTemplates = templates
        do {
            let kinds = try await discoverAgentKinds(hostID)
            guard isCurrentDiscovery(run, on: hostID) else { return }
            availableAgentKinds = kinds
            selectDefaultAgent()
            agentDiscoveryState = .loaded
        } catch is CancellationError {
            guard isCurrentDiscovery(run, on: hostID) else { return }
            agentDiscoveryState = .idle
        } catch {
            guard isCurrentDiscovery(run, on: hostID) else { return }
            choosingAgent { selectedTemplate = templates.first }
            agentDiscoveryState = .failed(Self.discoveryMessage(for: error))
        }
    }

    /// Asks the Host again behind the lists that show. An ask that fails
    /// leaves them as they are: the Host's own notice says when it is away.
    private func refreshAgents(on hostID: Host.ID) async {
        agentDiscoveryRun &+= 1
        let run = agentDiscoveryRun
        isRefreshingAgents = true
        agentRefreshFailed = false
        defer {
            if run == agentDiscoveryRun { isRefreshingAgents = false }
        }
        let asked = try? await discoverTemplates(hostID)
        guard isCurrentDiscovery(run, on: hostID) else { return }
        do {
            let kinds = try await discoverAgentKinds(hostID)
            // A launch already under way keeps the lists it was made from.
            guard isCurrentDiscovery(run, on: hostID), state != .starting else { return }
            availableTemplates = asked ?? availableTemplates
            availableAgentKinds = kinds
            keepAgentChoice()
            agentDiscoveryState = .loaded
        } catch is CancellationError {
        } catch {
            guard isCurrentDiscovery(run, on: hostID) else { return }
            agentRefreshFailed = true
            guard state != .starting else { return }
            // Templates the Host did answer replace the remembered ones.
            availableTemplates = asked ?? availableTemplates
            keepAgentChoice()
            // With no kind showing there is no list for the failure to hide:
            // this is the Host whose shell fails and whose Templates start
            // without it, and it ends as an open that waited does.
            guard availableAgentKinds.isEmpty else { return }
            agentDiscoveryState = .failed(Self.discoveryMessage(for: error))
        }
    }

    private func isCurrentDiscovery(_ run: UInt64, on hostID: Host.ID) -> Bool {
        !Task.isCancelled && run == agentDiscoveryRun && discoveryHostID == hostID
    }

    private func clearAgents() {
        availableAgentKinds = []
        availableTemplates = []
        clearAgentChoice()
    }

    private func clearAgentChoice() {
        choosingAgent {
            withAutomaticPreset {
                selectedAgentKind = nil
                selectedPresetID = nil
            }
            selectedTemplate = nil
        }
        agentWasPicked = false
    }

    /// The kind last started when the Host has it, else its first; a Host with
    /// no kind starts on its first Template.
    private func selectDefaultAgent() {
        choosingAgent {
            if let remembered = recents.agentKind, availableAgentKinds.contains(remembered) {
                selectedAgentKind = remembered
            } else {
                selectedAgentKind = availableAgentKinds.first
            }
            if availableAgentKinds.isEmpty { selectedTemplate = availableTemplates.first }
        }
    }

    /// Across a new answer, keeps a pick made in the form while the Host
    /// still has it. A choice nobody made, and a pick the Host no longer has,
    /// are chosen again as detection chooses, so an untouched form starts
    /// what it would have had it waited for this answer.
    private func keepAgentChoice() {
        if agentWasPicked {
            if let picked = selectedTemplate {
                if let current = availableTemplates.first(where: { $0.id == picked.id }) {
                    if current != picked { choosingAgent { selectedTemplate = current } }
                    return
                }
            } else if let selectedAgentKind, availableAgentKinds.contains(selectedAgentKind) {
                return
            }
        }
        clearAgentChoice()
        selectDefaultAgent()
    }

    /// Dispatches the command via `agent.start`. Incomplete forms are ignored;
    /// on success the state flips to `.started` carrying the new Agent's
    /// Console identity for the screen to dismiss and open.
    package func submit() async {
        guard
            !isStarting,
            let hostID = discoveryHostID,
            selectedServerAvailability.isReady,
            let launch = pendingLaunch,
            worktreeBranchErrorMessage == nil,
            nameErrorMessage == nil,
            promptErrorMessage == nil
        else { return }
        let preset = selectedPreset
        let typedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        isStarting = true
        defer { isStarting = false }
        // A name-only New Workspace launch has no browsed directory: fall
        // back to the Host's home directory, resolved at submit so an
        // unreachable Host is reported here instead of blocking the form.
        // isStarting flips before the first await so a double-tap cannot
        // dispatch twice while the probe is in flight.
        if origin == nil, launchTarget == .newWorkspace,
            Self.nonEmptyTrimmed(newWorkspaceDirectory) == nil
        {
            state = .starting
            do {
                let home = try await remoteHome(hostID)
                // The form stays editable while the probe is in flight;
                // discard the answer if it no longer applies.
                guard selectedHostID == hostID,
                    launchTarget == .newWorkspace,
                    Self.nonEmptyTrimmed(newWorkspaceDirectory) == nil
                else {
                    state = .editing
                    return
                }
                guard RemoteHostPath.isAbsolute(home) else {
                    state = .failed(
                        String(localized: "The Host's home directory is not a usable path: \(home)"))
                    return
                }
                newWorkspaceDirectory = home
            } catch {
                state = .failed(Self.homeProbeMessage(for: error))
                return
            }
        }
        guard let formDestination = launchDestination else { return }
        // A preset may await the Host below while the form stays editable:
        // what the launch is sent to is fixed here, and a form changed
        // meanwhile is not launched.
        let target = SubmittedTarget(destination: formDestination, workspaceID: selectedWorkspaceID, tabLabel: tabLabel)
        let worktreeStart = pendingGitHubWorktreeStart
        state = .starting
        var launchArguments: [String] = []
        if case .kind(_, let arguments, _) = launch { launchArguments = arguments }
        var environment: [String: String] = [:]
        if let preset {
            do {
                let home = preset.needsHome ? try await remoteHome(hostID) : nil
                let variable: String?
                do {
                    variable = preset.accountDirectory == nil ? nil : try await accountVariable(hostID, preset.kind)
                } catch {
                    state = .failed(HostAccountsStore.changeMessage(for: error))
                    return
                }
                guard selectedHostID == hostID, selectedPresetID == preset.id,
                    launchDestination.map({
                        SubmittedTarget(destination: $0, workspaceID: selectedWorkspaceID, tabLabel: tabLabel)
                    }) == target
                else {
                    state = .editing
                    return
                }
                let presetLaunch = try preset.launch(formArguments: launchArguments, home: home, accountVariable: variable)
                launchArguments = presetLaunch.arguments
                environment = presetLaunch.environment
            } catch let problem as LaunchPreset.Problem {
                state = .failed(problem.message)
                return
            } catch {
                state = .failed(Self.homeProbeMessage(for: error))
                return
            }
        }
        let firstPrompt = Self.singleLinePrompt(typedPrompt)
        if case .kind(let kind, _, _) = launch, !firstPrompt.isEmpty, kind.firstPromptArguments("") != nil {
            var argument = firstPrompt
            // The shell quoting turns each apostrophe into four bytes.
            if firstPrompt.utf8.count + 3 * firstPrompt.utf8.filter({ $0 == UInt8(ascii: "'") }).count
                > Self.inlinePromptByteLimit
                || kind.cannotCarryOnLaunchLine(firstPrompt)
            {
                do {
                    // The file keeps the line breaks the launch line cannot.
                    let path = try await stagePrompt(typedPrompt, hostID)
                    argument = "Read \(path) and follow the instructions in it."
                } catch {
                    state = .failed(
                        String(localized: "Couldn't save the long prompt on the Host. Try again, or shorten it."))
                    return
                }
                guard selectedHostID == hostID,
                    launchDestination.map({
                        SubmittedTarget(destination: $0, workspaceID: selectedWorkspaceID, tabLabel: tabLabel)
                    }) == target
                else {
                    state = .editing
                    return
                }
            }
            launchArguments += kind.firstPromptArguments(argument) ?? []
        }
        // Following an item, the Worktree starts from the commit fetched now,
        // and the form must still say what was submitted once it arrives.
        var destination = formDestination
        if let worktreeStart, let gitHubLaunch, case .newWorktree(let spec) = formDestination {
            do {
                let commit = try await gitHubLaunch.worktreeStart(worktreeStart, hostID)
                guard selectedHostID == hostID, pendingGitHubWorktreeStart == worktreeStart,
                    launchDestination.map({
                        SubmittedTarget(destination: $0, workspaceID: selectedWorkspaceID, tabLabel: tabLabel)
                    }) == target
                else {
                    state = .editing
                    return
                }
                destination = .newWorktree(
                    WorktreeSpec(branch: spec.branch, base: commit, sourceDirectory: spec.sourceDirectory))
            } catch let failure as GitHubWorktreeStartFailure {
                state = .failed(failure.message)
                return
            } catch {
                state = .failed(
                    GitHubWorktreeStartFailure.unreachable(Self.ownWords(of: error) ?? String(describing: error)).message)
                return
            }
        }
        if case .newWorktree(let spec) = destination,
            spec.branch == nil,
            selectedHost?.serverKind != .herdrTUI
        {
            destination = .newWorktree(
                WorktreeSpec(
                    branch: "worktree/" + generateWorktreeBranch(),
                    base: spec.base,
                    sourceDirectory: spec.sourceDirectory))
        }
        let workspaceID: String?
        switch destination {
        case .newWorkspace:
            workspaceID = nil
        case .newWorktree(let spec) where spec.sourceDirectory != nil:
            workspaceID = nil
        case .existingWorkspace, .newWorktree:
            workspaceID = target.workspaceID
        }
        do {
            let agent: Agent
            switch launch {
            case .kind(let kind, _, let agentName):
                agent = try await start(
                    AgentLaunchRequest(
                        kind: kind.rawValue,
                        name: agentName,
                        arguments: launchArguments,
                        workspaceID: workspaceID,
                        cwd: origin?.cwd,
                        tabLabel: offersWorkspaceAndTabNames ? Self.nonEmptyTrimmed(target.tabLabel) : nil,
                        environment: environment),
                    destination, hostID)
            case .template(let template, let agentName):
                var newWorkspace: NewWorkspaceSpec?
                if case .newWorkspace(let spec) = destination { newWorkspace = spec }
                var worktree: WorktreeSpec?
                if case .newWorktree(let spec) = destination { worktree = spec }
                agent = try await startTemplate(
                    TemplateLaunchRequest(
                        template: template.name, name: agentName, workspaceID: workspaceID,
                        cwd: origin?.cwd, newWorkspace: newWorkspace, worktree: worktree),
                    hostID)
            }
            if origin == nil {
                recents.rememberHost(hostID)
            }
            if case .newWorktree(let spec) = destination, let source = spec.sourceDirectory {
                recents.rememberWorktreeSource(source, for: hostID)
            } else {
                recents.rememberWorkspace(workspaceID ?? agent.workspaceID, for: hostID)
            }
            if case .kind(let kind, _, _) = launch {
                recents.rememberAgentKind(kind)
                if let preset {
                    recents.rememberPreset(preset.id, for: kind)
                } else if availablePresets.contains(where: { $0.kind == kind }) {
                    recents.rememberPreset(nil, for: kind)
                }
            }
            let startedID = ConsoleAgent.ID(hostID: hostID, paneID: agent.paneID)
            if case .kind = launch, let preset {
                recordLaunchPreset(preset.name, startedID)
            }
            // The wait is bounded; on timeout the owner still navigates and
            // the row catches up with the next resync.
            await awaitAgentVisible(startedID)
            if let exit = programExit(startedID) {
                // The words of an end before the launch returned, which only
                // the Host's timing tells apart from this one.
                var ended: any Error = ProgramEndedAtLaunch(exit: exit)
                if case .newWorktree = destination {
                    ended = WorktreeAgentStartFailure(checkoutPath: agent.cwd, underlying: ended)
                }
                state = .failed(Self.message(for: ended, launched: launch))
            } else if case .template = launch {
                state = isAgentListed(startedID) ? .started(startedID) : .startedAsTerminal
            } else {
                state = .started(startedID)
            }
        } catch {
            state = .failed(Self.message(for: error, launched: launch))
        }
    }

    /// Where a submitted launch goes, as the form said when it was submitted.
    private struct SubmittedTarget: Equatable {
        let destination: LaunchDestination
        let workspaceID: String?
        let tabLabel: String
    }

    /// Assembles the Transport variant from the current form. Nil when the
    /// chosen target is incomplete, so `submit()` is a no-op rather than
    /// inventing a Workspace id.
    private var launchDestination: LaunchDestination? {
        if origin != nil {
            guard selectedWorkspaceID != nil else { return nil }
            return .existingWorkspace
        }
        switch launchTarget {
        case .existingWorkspace:
            guard selectedWorkspaceID != nil else { return nil }
            if offersWorktree && startsInNewWorktree {
                return .newWorktree(
                    WorktreeSpec(
                        branch: Self.nonEmptyTrimmed(worktreeBranch),
                        base: followsGitHubItem ? nil : Self.nonEmptyTrimmed(worktreeBase)))
            }
            return .existingWorkspace
        case .newWorkspace:
            guard let directory = Self.nonEmptyTrimmed(newWorkspaceDirectory) else {
                return nil
            }
            if offersWorktree && startsInNewWorktree, let source = worktreeSourceDirectory {
                return .newWorktree(
                    WorktreeSpec(
                        branch: Self.nonEmptyTrimmed(worktreeBranch),
                        base: followsGitHubItem ? nil : Self.nonEmptyTrimmed(worktreeBase),
                        sourceDirectory: source))
            }
            return .newWorkspace(
                NewWorkspaceSpec(
                    directory: directory,
                    label: offersWorkspaceName ? Self.nonEmptyTrimmed(newWorkspaceLabel) : nil))
        }
    }

    /// Parses a familiar shell-like argument string into argv without ever
    /// passing it through a shell. Quotes group whitespace, adjacent quoted
    /// and unquoted segments join one argument, and backslash escapes the next
    /// character. Empty quoted arguments are preserved.
    package nonisolated static func parseArguments(_ input: String) -> Result<[String], ArgumentError> {
        enum Quote {
            case single
            case double
        }

        var result: [String] = []
        var current = ""
        var hasCurrent = false
        var quote: Quote?
        var escaping = false

        for character in input {
            if escaping {
                guard !isControl(character) else {
                    return .failure(.controlCharacter)
                }
                current.append(character)
                hasCurrent = true
                escaping = false
                continue
            }

            switch quote {
            case .single:
                if character == "'" {
                    quote = nil
                } else {
                    guard !isControl(character) else {
                        return .failure(.controlCharacter)
                    }
                    current.append(character)
                }
                hasCurrent = true
            case .double:
                if character == "\"" {
                    quote = nil
                } else if character == "\\" {
                    escaping = true
                } else {
                    guard !isControl(character) else {
                        return .failure(.controlCharacter)
                    }
                    current.append(character)
                }
                hasCurrent = true
            case nil:
                if character == "'" {
                    quote = .single
                    hasCurrent = true
                } else if character == "\"" {
                    quote = .double
                    hasCurrent = true
                } else if character == "\\" {
                    escaping = true
                    hasCurrent = true
                } else if character.isWhitespace {
                    if hasCurrent {
                        result.append(current)
                        current = ""
                        hasCurrent = false
                    }
                } else {
                    guard !isControl(character) else {
                        return .failure(.controlCharacter)
                    }
                    current.append(character)
                    hasCurrent = true
                }
            }
        }

        guard !escaping else { return .failure(.danglingEscape) }
        switch quote {
        case .single: return .failure(.unclosedSingleQuote)
        case .double: return .failure(.unclosedDoubleQuote)
        case nil: break
        }
        if hasCurrent {
            result.append(current)
        }
        return .success(result)
    }

    /// The fallback for an empty name field: the kind itself, then `kind-2`,
    /// `kind-3`, … skipping names already live on the Host. Kind identifiers
    /// are lowercase ASCII, so the result always passes herdr's name rule.
    package static func defaultAgentName(for kind: SupportedAgentKind, taken: Set<String>) -> String {
        defaultAgentName(base: kind.rawValue, taken: taken)
    }

    /// A Template's file name may be no agent name, or leave no room for a
    /// suffix: that Agent goes unnamed, and its row shows what it runs.
    package static func defaultAgentName(forTemplate template: String, taken: Set<String>) -> String? {
        let name = defaultAgentName(base: template, taken: taken)
        // A suffix that would shorten the Template's name names no Agent.
        guard name.hasPrefix(template) else { return nil }
        return AgentName.validationError(name) == nil ? name : nil
    }

    package static func defaultAgentName(base: String, taken: Set<String>) -> String {
        guard taken.contains(base) else { return base }
        var suffix = 2
        while taken.contains(suffixed(base, suffix)) { suffix += 1 }
        return suffixed(base, suffix)
    }

    /// `base-n`, the base shortened so the whole stays within herdr's
    /// 32-character name limit (a preset's name can use all 32).
    private static func suffixed(_ base: String, _ suffix: Int) -> String {
        let tail = "-\(suffix)"
        return String(base.prefix(max(1, agentNameLimit - tail.count))) + tail
    }

    private static let agentNameLimit = 32

    /// Normalizes smart punctuation that arrives through paste or a
    /// third-party keyboard. The editor itself disables these substitutions;
    /// this is a defensive parse-boundary fallback, never an edit-time write.
    package nonisolated static func normalizeSmartPunctuation(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count + 2)
        for character in text {
            switch character {
            case "\u{201C}", "\u{201D}":  // curly double quotes
                result.append("\"")
            case "\u{2018}", "\u{2019}":  // curly single quotes
                result.append("'")
            case "\u{2014}":  // em dash, iOS's replacement for "--"
                result.append("--")
            case "\u{2013}":  // en dash
                result.append("-")
            default:
                result.append(character)
            }
        }
        return result
    }

    private static func nonEmptyTrimmed(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private nonisolated static func isControl(_ character: Character) -> Bool {
        character.unicodeScalars.contains {
            CharacterSet.controlCharacters.contains($0)
        }
    }

    private static func discoveryMessage(for error: any Error) -> String {
        switch error {
        case TransportError.sshUnreachable:
            String(localized: "The Host is not connected.")
        case TransportError.timedOut:
            String(localized: "Agent detection timed out.")
        case TransportError.hostFeatureUnavailable(let feature):
            feature
        default:
            ownWords(of: error) ?? String(localized: "Detecting Agents failed: \(String(describing: error))")
        }
    }

    /// An error's own words, when it has some: what tmux or a core said when
    /// it refused, or a TransportError's presentation. Nil for an error only
    /// its description names.
    private static func ownWords(of error: any Error) -> String? {
        switch error {
        case TransportError.malformedResponse(let detail):
            // Its presentation names herdr, which a tmux refusal is not.
            detail
        case let transportError as TransportError:
            transportError.presentation.message
        default:
            nil
        }
    }

    /// User-facing copy for a failed home-directory probe: the same
    /// TransportError arms the launch path maps, with the probe's subject.
    package static func homeProbeMessage(for error: any Error) -> String {
        switch error {
        case TransportError.sshUnreachable:
            String(localized: "The Host is not connected, so its home directory could not be resolved.")
        case TransportError.timedOut:
            String(localized: "Resolving the Host's home directory timed out.")
        default:
            String(localized: "Could not determine the Host's home directory: \(ownWords(of: error) ?? String(describing: error))")
        }
    }

    /// The core reports a command `sh -c` could not find as exit code 127.
    private static func message(forTemplate template: String, endedWith exit: ProgramExit) -> String {
        message(
            for: template, endedWith: exit,
            commandNotFound: String(localized: "That code means its command was not found: a Template runs without your shell, so it needs a full path or a PATH of its own."))
    }

    /// A kind goes through the Host's login shell, so its 127 is that shell's.
    private static func message(forKind kind: SupportedAgentKind, endedWith exit: ProgramExit) -> String {
        message(
            for: kind.displayName, endedWith: exit,
            commandNotFound: String(localized: "That code means the Host's shell could not find its command."))
    }

    private static func message(
        for program: String, endedWith exit: ProgramExit, commandNotFound: String
    ) -> String {
        switch exit.code {
        case 0:
            String(localized: "\(program) finished right after it started, so no Agent is running.")
        case 127:
            String(localized: "\(program) ended right after it started, with exit code 127, so no Agent is running. \(commandNotFound)")
        case let code?:
            String(localized: "\(program) ended right after it started, with exit code \(code), so no Agent is running.")
        case nil:
            String(localized: "\(program) ended right after it started, so no Agent is running.")
        }
    }

    private static func message(for launch: Launch, endedWith exit: ProgramExit) -> String {
        switch launch {
        case .kind(let kind, _, _): message(forKind: kind, endedWith: exit)
        case .template(let template, _): message(forTemplate: template.name, endedWith: exit)
        }
    }

    package static func launchFailureMessage(for error: any Error, starting kind: SupportedAgentKind) -> String {
        if let failure = error as? ResumeFailure { return failure.message }
        return message(for: error, launched: .kind(kind, arguments: [], name: kind.rawValue))
    }

    private static func message(for error: any Error, launched launch: Launch) -> String {
        switch error {
        case TransportError.sshUnreachable:
            String(localized: "The Host is not connected.")
        case TransportError.timedOut:
            String(localized: "The Host did not answer in time.")
        case TransportError.gitTimedOut:
            String(localized: "The Host's git did not answer in time.")
        case TransportError.coreMutationOutcomeUnknown:
            String(localized: "The Host did not confirm the launch. The Agent may still have started, so check the Host before trying again.")
        case TransportError.hostFeatureUnavailable(let feature):
            feature
        case let worktree as HerdrCoreWorktreeError:
            worktree.message
        case let template as HerdrCoreTemplateError:
            template.message
        case let ended as ProgramEndedAtLaunch:
            message(for: launch, endedWith: ended.exit)
        case let failure as WorktreeAgentStartFailure:
            String(localized: "The worktree is ready at \(failure.checkoutPath), but the Agent did not start. \(message(for: failure.underlying, launched: launch))")
        case let apiError as HerdrAPIError where apiError.code == "not_git_worktree":
            // The one dedicated worktree.create error code (#97); everything
            // else collapses into worktree_create_failed with raw git stderr,
            // which the passthrough below surfaces as-is.
            String(localized: "This workspace is not inside a Git repository, so no worktree can be created from it.")
        case let apiError as HerdrAPIError where apiError.code == "worktree_create_failed":
            String(localized: "Creating the worktree failed: \(apiError.message)")
        case let apiError as HerdrAPIError
            where apiError.code == "unsupported_agent_kind" && launch.kind == .muse:
            // Kind captured at submit, not the picker after await. Discovery
            // does not prove herdr supports Muse (#289); keep the server
            // reason and tell the user how to recover.
            String(localized: "Herdr rejected the command: \(apiError.message). Update Herdr on this Host to v0.9.0 or later for Muse support, or choose another supported Agent.")
        case let apiError as HerdrAPIError where apiError.isCanonicalModeRefusal:
            // The Transport resends this refusal for its whole shell-readiness
            // wait, so it lands here only once that wait ran out; "10 seconds"
            // mirrors `HeelerSSHTransport.shellReadinessBudget`.
            String(localized: "The Host's shell didn't accept a launch command this long within 10 seconds. On a Mac, Herdr accepts at most 1,024 bytes until the shell's line editor starts, and some shells, such as dash, never start one. Shorten the arguments and try again.")
        case let apiError as HerdrAPIError:
            String(localized: "Herdr rejected the command: \(apiError.message)")
        default:
            ownWords(of: error) ?? String(localized: "Starting the agent failed: \(String(describing: error))")
        }
    }
}

extension StartAgentStore.LaunchOrigin {
    /// Beside `agent`: its Host, Workspace, and the directory a launch there
    /// starts in, which for a derived core Workspace is the Workspace's own.
    @MainActor package init(beside agent: ConsoleAgent, in console: ConsoleStore) {
        self.init(
            hostID: agent.hostID, workspaceID: agent.agent.workspaceID,
            cwd: console.launchDirectory(
                ofWorkspace: agent.agent.workspaceID, asked: agent.agent.cwd, on: agent.hostID))
    }
}
