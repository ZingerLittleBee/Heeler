import Foundation
import HeelerExtensionCore

/// The app-side abstraction that executes herdr API requests over SSH.
/// UI code talks to Transport, never to SSH primitives (ADR 0011).
package protocol Transport: HostServices, HostNotificationFiles, AmpChatHost {
    /// The catalog route this connection reached (ADR 0022); nil where the
    /// transport does not know one.
    var routeID: UUID? { get }

    /// Verifies the server speaks a protocol version we support and returns
    /// its identity. Must be the first herdr API call on every new connection
    /// path; Host-local session discovery may run before it.
    func ping() async throws -> ServerInfo

    /// A liveness probe has its own budget, independent of ordinary requests.
    /// Its soft deadline must not cancel a still-recoverable SSH channel open.
    func ping(timeout: Duration) async throws -> ServerInfo

    func ping(onRequestWritten: @escaping @Sendable () async -> Void) async throws -> ServerInfo

    /// Lists the local herdr sessions visible to this SSH account. This is a
    /// Host-level capability and does not depend on the currently selected
    /// API socket, so onboarding can recover from a stale manual selection.
    func listSessions() async throws -> [HerdrSession]

    /// Lists the Agents herdr has detected across all workspaces.
    func listAgents() async throws -> [Agent]

    /// Lists the supported Agent kinds whose canonical executables are
    /// currently available on this Host. SSH transports probe the Host's
    /// effective PATH; alternative transports without a Host process
    /// environment report no detected kinds by default.
    func availableAgentKinds() async throws -> [SupportedAgentKind]

    /// The full session tree in one call: agents plus the workspace context
    /// (labels, worktrees) that `listAgents()` lacks. The Console's snapshot
    /// source (#8) — re-fetched on every events-session `.connected`.
    func sessionSnapshot() async throws -> SessionSnapshot

    /// Reads a Pane's recent terminal output for the Console card snippet.
    func readPane(_ params: PaneReadParams) async throws -> PaneReadResult

    func readPanes(_ params: [PaneReadParams]) async throws -> [PaneReadResult?]?

    /// Reads an Agent's terminal output. Unlike `pane.read`, this preserves
    /// history semantics for alternate-screen Agents: history-capable sources
    /// fail honestly while the Agent is working instead of silently degrading
    /// to the visible screen.
    func readAgent(_ params: AgentReadParams) async throws -> PaneReadResult

    /// Delivers one complete local draft through `agent.prompt`. The request
    /// deliberately omits `wait`: the response acknowledges delivery into
    /// the Agent's pane, while Agent Status events report subsequent work.
    func promptAgent(_ params: AgentPromptParams) async throws -> Agent

    /// Sends control keys to an Agent (`agent.send_keys`). Key names are
    /// herdr's own spellings, shared with `pane.send_keys` / `pane.send_input`.
    func sendAgentKeys(_ params: AgentSendKeysParams) async throws

    /// Types text into a Pane (`pane.send_input`), bracketed as a paste when
    /// the program enabled bracketed paste. herdr passes it on unchecked, so
    /// callers send one line of safe text and never keys this way.
    func sendPaneInput(_ params: PaneSendInputParams) async throws

    /// Starts a new Agent: the new-agent flow (#12, User Story 8 — dispatch
    /// work from the road). Creates a fresh herdr tab in the chosen workspace,
    /// starts the requested agent in its root pane, and returns the Agent once
    /// the server acknowledges. The new pane also surfaces in the
    /// Console through the normal snapshot/delta machinery (a membership
    /// event triggers a re-snapshot), so callers do not thread the return
    /// value into the list themselves.
    func startAgent(_ request: AgentLaunchRequest) async throws -> Agent

    /// Creates one ordinary shell tab in an existing Workspace. The concrete
    /// directory is mandatory so herdr cannot inherit an unrelated focused
    /// Pane's cwd. The returned identity is sufficient to attach the shell;
    /// no Agent is started and the Pane is not projected into the Console.
    func createShellTerminal(
        _ request: ShellTerminalCreationRequest
    ) async throws -> ShellTerminalIdentity

    /// Opens a new Workspace at a remote directory and returns its root
    /// pane, which `workspace.create` already starts as the user's shell, so
    /// no `tab.create` follows. `tabLabel` renames that first tab; nil keeps
    /// herdr's default.
    func createShellWorkspace(
        _ workspace: NewWorkspaceSpec, tabLabel: String?
    ) async throws -> ShellTerminalIdentity

    /// Starts a new Agent in a fresh git worktree (#97): `worktree.create`
    /// resolves the repository from the source workspace's cwd (a non-git cwd
    /// fails with `not_git_worktree`) and returns a new workspace whose root
    /// pane already runs a shell, so this variant skips `tab.create` and
    /// starts the agent in that pane directly (the shell-readiness retry on
    /// `agent_pane_busy` and on herdr 0.9.4's canonical-mode refusal still
    /// applies). `request.workspaceID` is the *source*
    /// workspace; the started agent lives in the returned worktree workspace
    /// and surfaces through the normal snapshot/delta machinery.
    func startAgentInNewWorktree(
        _ request: AgentLaunchRequest, worktree: WorktreeSpec
    ) async throws -> Agent

    /// Starts a new Agent in a freshly created Workspace (#230):
    /// `workspace.create` opens the remote directory as its own Workspace
    /// (no existing Workspace required) and returns a root pane already
    /// running a shell, so this variant skips `tab.create` and starts the
    /// agent in that pane directly (the shell-readiness retry on
    /// `agent_pane_busy` and on herdr 0.9.4's canonical-mode refusal still
    /// applies). `request.workspaceID` is unused; the started agent
    /// lives in the returned Workspace and surfaces through the normal
    /// snapshot/delta machinery.
    func startAgentInNewWorkspace(
        _ request: AgentLaunchRequest, workspace: NewWorkspaceSpec
    ) async throws -> Agent

    /// Closes a Pane (`pane.close`): the Agent detail screen's destructive
    /// close action (#13, User Story 9 — a Done agent must not be destroyed
    /// by a stray swipe, so the UI gates this behind an explicit
    /// confirmation). herdr removes the pane and its agent everywhere; the
    /// removal surfaces in the Console through the normal snapshot/delta
    /// machinery (a `pane.closed` membership event triggers a re-snapshot),
    /// so callers do not prune the list themselves. Targeted by the Pane's
    /// id; returns once the server acknowledges.
    func closePane(_ params: PaneTarget) async throws

    /// Closes a Tab (`tab.close`): the Console row's swipe-to-close action.
    /// herdr removes the tab and every pane in it; when it was the
    /// workspace's last tab, herdr also closes the workspace server-side, so
    /// no compensation call is needed. The removal surfaces in the Console
    /// through the normal snapshot/delta machinery. Targeted by the Tab's
    /// id; returns once the server acknowledges.
    func closeTab(_ params: TabTarget) async throws

    /// Moves a Pane into a new Tab of another Workspace, or into a Workspace
    /// of its own (`pane.move`). What runs in the Pane keeps running; a Pane
    /// that changes Workspace gets a new id, which the result names. The move
    /// surfaces in the Console through the normal snapshot/delta machinery (a
    /// `pane.moved` membership event triggers a re-snapshot).
    func movePane(_ params: PaneMoveParams) async throws -> PaneMoveResponse

    /// Lists git worktrees for the repository containing `workspaceID`.
    /// Console detail uses this only to obtain branch presentation because
    /// `session.snapshot` already carries repository and checkout identity.
    func listWorktrees(forWorkspaceID workspaceID: String) async throws -> WorktreeListResponse

    /// Removes one exact confirmed linked Worktree. `authorize` is invoked
    /// after the stream-local channel opens but before its first request byte;
    /// `onDispatched` runs only after the complete request line is written.
    /// Both receive the immutable request that crosses this Transport seam.
    func removeWorktree(
        _ request: WorktreeRemovalRequest,
        authorize: @escaping @Sendable (WorktreeRemovalRequest) async throws -> Void,
        onDispatched: @escaping @Sendable (WorktreeRemovalRequest) async -> Void
    ) async throws -> WorktreeRemovedResponse

    /// Marks the viewed Agent seen through `agent.focus`. herdr makes the
    /// Agent's Tab the server's active Tab and marks every Pane in it seen.
    /// It emits no status event for that change, although a Pane-scoped
    /// `pane.agent_status_changed` subscription still reports the new
    /// statuses from its own polling. Callers must refresh the entire Host
    /// rather than synthesize a selected-row status. Later completions in
    /// that Tab read Idle, not Done, while no herdr client is attached or the
    /// attached one has focus. On every supported herdr except 0.9.0 the call
    /// also moves attached herdr clients, and their next keystrokes, to that
    /// Tab: through the shared view on 0.8.x and earlier, and through the
    /// client focus projection since 0.9.1. A direct `agent attach` or
    /// `terminal attach` stays on its terminal.
    func focusAgent(_ target: AgentTarget) async throws

    /// Renames an Agent (`agent.rename`): the Console management action
    /// (#98). A nil name clears the custom name back to the detected kind
    /// (verified live against herdr 0.7.5: omitting the key clears). The
    /// server enforces `^[a-z][a-z0-9_-]{0,31}$` on non-nil names and
    /// rejects violations with `invalid_agent_name`; non-agent targets fail
    /// with `agent_not_found`. The new name does NOT travel on events — the
    /// `pane.updated` this fires omits the agent name (verified live) — so
    /// consumers re-snapshot after the call instead of mutating local state
    /// or waiting on a delta.
    func renameAgent(_ params: AgentRenameParams) async throws

    func renameTab(_ params: TabRenameParams) async throws -> TabInfoResponse

    func reportPaneMetadata(_ params: PaneReportMetadataParams) async throws

    /// Renames a workspace (`workspace.rename`): the Console management
    /// action (#98). The server accepts any label — empty, whitespace, and
    /// very long labels all pass (verified live against herdr 0.7.5); the
    /// only rejection is `workspace_not_found`. The new label surfaces
    /// through `workspace.renamed`, so callers do not mutate local state
    /// themselves.
    func renameWorkspace(_ params: WorkspaceRenameParams) async throws

    /// Opens this Host's dedicated long-lived events channel and subscribes.
    /// Returns once the server acknowledges the subscription; the stream then
    /// carries events in canonical naming until `end()` closes the channel
    /// explicitly. One events channel per Host: a second call while one is
    /// live throws `.eventsChannelAlreadyOpen`.
    ///
    /// Await subscription acknowledgement before requesting the initial
    /// snapshot, and consume events throughout the snapshot request. Repeat
    /// this sequence after reconnect or subscription replacement. herdr 0.9.0
    /// lifecycle subscriptions are live-only (version-tagged source review);
    /// they do not replay retained events from before request acceptance.
    /// The live-observed replay on 0.7.5 (absent on 0.7.4) is historical, not
    /// a recovery guarantee. Use snapshots for authoritative convergence.
    func subscribeToEvents(_ subscriptions: [EventSubscription]) async throws -> HerdrEventStream

    /// Opens an interactive PTY Attach. Each target permits one live channel;
    /// a duplicate target throws `.terminalChannelAlreadyOpen`. Distinct
    /// targets share the bounded Host channel admission budget.
    func attachTerminal(_ request: TerminalAttachRequest) async throws -> TerminalAttachSession

    /// Reads the plugin's `sidebar.json` snapshot (v1, `plugin/README.md`)
    /// from this Host's Heeler plugin config dir; nil when the file is
    /// absent, including Hosts whose plugin predates the snapshot. Throws
    /// `NotificationRegistrationError.pluginNotInstalled` when the plugin
    /// itself is absent, matching the other plugin-config reads.
    func readSidebarLayout() async throws -> Data?

    /// Reads the Heeler plugin's entry from herdr's `plugin.list`, under its
    /// current id or a legacy one; nil when neither is installed. Disabled
    /// plugins are still reported. Throws `TransportError.hostFeatureUnavailable`
    /// on Hosts the plugin does not support (native Windows).
    func readHeelerPlugin() async throws -> HeelerPluginInstallation?

    /// Runs one change to the Host's Heeler plugin: the herdr CLI for install
    /// and uninstall, the session's `plugin.enable` request for enable.
    /// Throws `HeelerPluginStepError` when herdr refuses or fails the step,
    /// and `TransportError.hostFeatureUnavailable` on native Windows Hosts.
    func runHeelerPluginStep(_ step: HeelerPluginStep) async throws

    /// The version the plugin branch holds now, read with the Host's own
    /// git, which herdr's install also uses. Throws `PluginBranchVersionError`
    /// when the Host cannot fetch or parse it, and
    /// `TransportError.hostFeatureUnavailable` on native Windows Hosts.
    func readPluginBranchVersion() async throws -> PluginVersion

    /// Reads one Agent's current record (`agent.get`). Chat re-reads it to
    /// notice the Agent's session changing, which no event reports.
    func agentInfo(_ target: AgentTarget) async throws -> Agent

    /// The processes in a Pane's foreground job (`pane.process_info`). Chat
    /// reads how the Agent's program was launched from their arguments.
    func paneProcessInfo(paneID: String) async throws -> PaneProcessInfo

    /// The context window, in tokens, of the model an Agent's session names
    /// as `provider/model`, as the Agent's own CLI on the Host reports it.
    /// `nil` when the CLI is absent or does not know the model; a session
    /// figure is then shown without its window (#325).
    func modelContextWindow(selector: String) async throws -> Int?

    /// Whether the underlying connection to the Host is still alive. The
    /// reconnect machinery (#18) decides "re-subscribe on this connection or
    /// re-establish it" from this flag.
    var isConnected: Bool { get async }

    func homeMovedSinceRemembered() async -> Bool

    /// Tears the connection down explicitly, ending every channel it
    /// carries. Terminal: a closed Transport is not reusable.
    func close() async throws

    /// Tears down an unresponsive or superseded connection without waiting
    /// for graceful protocol shutdown over a dead link.
    func abandon() async
}

package extension Transport {
    var routeID: UUID? { nil }

    func abandon() async {
        try? await close()
    }

    func homeMovedSinceRemembered() async -> Bool { false }

    func ping(timeout: Duration) async throws -> ServerInfo {
        try await ping()
    }

    func ping(onRequestWritten: @escaping @Sendable () async -> Void) async throws -> ServerInfo {
        await onRequestWritten()
        return try await ping()
    }

    /// Test doubles and alternative transports that do not expose Host-level
    /// session discovery can opt out without inventing sessions.
    func listSessions() async throws -> [HerdrSession] { [] }

    func movePane(_ params: PaneMoveParams) async throws -> PaneMoveResponse {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Move to Workspace"))
    }

    func readPanes(_ params: [PaneReadParams]) async throws -> [PaneReadResult?]? {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Overview"))
    }

    func availableAgentKinds() async throws -> [SupportedAgentKind] {
        []
    }

    func createShellTerminal(
        _ request: ShellTerminalCreationRequest
    ) async throws -> ShellTerminalIdentity {
        throw TransportError.channelFailed(
            detail: "This transport cannot create shell terminals.")
    }

    func createShellWorkspace(
        _ workspace: NewWorkspaceSpec, tabLabel: String?
    ) async throws -> ShellTerminalIdentity {
        throw TransportError.channelFailed(
            detail: "This transport cannot create shell terminals.")
    }

    /// A transport without Host commands knows no model windows.
    func modelContextWindow(selector: String) async throws -> Int? { nil }

    func agentInfo(_ target: AgentTarget) async throws -> Agent {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Chat"))
    }

    func paneProcessInfo(paneID: String) async throws -> PaneProcessInfo {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Chat"))
    }

    func sendPaneInput(_ params: PaneSendInputParams) async throws {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Chat"))
    }

    /// Test doubles and alternative transports without a Host-side plugin
    /// report an absent snapshot rather than emulating the plugin CLI.
    func readSidebarLayout() async throws -> Data? { nil }

    /// A transport without herdr's plugin registry cannot tell whether the
    /// plugin is installed, which is not the same as reporting it absent.
    func readHeelerPlugin() async throws -> HeelerPluginInstallation? {
        throw TransportError.channelFailed(
            detail: "This transport cannot list herdr plugins.")
    }

    func runHeelerPluginStep(_ step: HeelerPluginStep) async throws {
        throw TransportError.channelFailed(
            detail: "This transport cannot change herdr plugins.")
    }

    func readPluginBranchVersion() async throws -> PluginVersion {
        throw TransportError.channelFailed(
            detail: "This transport cannot read the plugin branch.")
    }

    func listWorktrees(forWorkspaceID workspaceID: String) async throws -> WorktreeListResponse {
        throw TransportError.channelFailed(
            detail: "This transport cannot list worktrees.")
    }

    func removeWorktree(
        _ request: WorktreeRemovalRequest,
        authorize: @escaping @Sendable (WorktreeRemovalRequest) async throws -> Void,
        onDispatched: @escaping @Sendable (WorktreeRemovalRequest) async -> Void
    ) async throws -> WorktreeRemovedResponse {
        throw TransportError.channelFailed(
            detail: "This transport cannot remove worktrees.")
    }
}

/// Heeler's catalog of interactive Agent kinds.
///
/// The raw value is the canonical `agent.start.kind`; `executable` mirrors
/// the command herdr launches for that kind. Keeping both explicit matters
/// for kinds such as Cursor and Kiro whose executable is not their canonical
/// protocol label.
package enum SupportedAgentKind: String, CaseIterable, Identifiable, Sendable, Equatable {
    case pi
    case claude
    case codex
    case gemini
    case cursor
    case devin
    case antigravity = "agy"
    case cline
    case omp
    case mastracode
    case opencode
    case copilot
    case kimi
    case kiro
    case droid
    case amp
    case grok
    case hermes
    case kilo
    case qodercli
    case maki
    case muse
    case qwen

    package var id: String { rawValue }

    /// Product names, the same in every language.
    package var displayName: String {
        switch self {
        case .pi: "Pi"
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .gemini: "Gemini CLI"
        case .cursor: "Cursor Agent"
        case .devin: "Devin CLI"
        case .antigravity: "Antigravity"
        case .cline: "Cline"
        case .omp: "OMP"
        case .mastracode: "Mastra Code"
        case .opencode: "OpenCode"
        case .copilot: "GitHub Copilot CLI"
        case .kimi: "Kimi CLI"
        case .kiro: "Kiro CLI"
        case .droid: "Droid"
        case .amp: "Amp"
        case .grok: "Grok Build"
        case .hermes: "Hermes Agent"
        case .kilo: "Kilo Code"
        case .qodercli: "Qoder CLI"
        case .maki: "Maki"
        case .muse: "Muse"
        case .qwen: "Qwen Code"
        }
    }

    package var executable: String {
        switch self {
        case .cursor: "cursor-agent"
        case .kiro: "kiro-cli"
        default: rawValue
        }
    }

    package var installerBinDirectory: String? {
        switch self {
        case .kimi: "${KIMI_CODE_HOME:-$HOME/.kimi-code}/bin"
        default: nil
        }
    }

    /// The launch arguments that hand `prompt` to this Agent as its first
    /// prompt, or nil where Heeler does not know a way to do it. Positional
    /// prompts come after `--` so a prompt that starts with a dash, or
    /// follows a variadic flag typed in Arguments, still reads as a prompt.
    package func firstPromptArguments(_ prompt: String) -> [String]? {
        switch self {
        case .claude, .codex, .pi, .omp, .devin: ["--", prompt]
        case .droid: [prompt]
        case .hermes: ["chat", "--query=\(prompt)"]
        case .gemini, .qwen, .qodercli, .antigravity: ["--prompt-interactive=\(prompt)"]
        case .copilot: ["--interactive=\(prompt)"]
        case .opencode, .kilo: ["--prompt=\(prompt)"]
        default: nil
        }
    }

    package func cannotCarryOnLaunchLine(_ prompt: String) -> Bool {
        switch self {
        case .pi, .omp: prompt.hasPrefix("@")
        case .droid: prompt.hasPrefix("-")
        default: false
        }
    }
}

/// App-domain request for launching a fresh coding agent.
///
/// herdr protocol 17 split the old topology-changing `agent.start` into
/// `tab.create` followed by a pane-targeted `agent.start`. Keeping that wire
/// choreography behind `Transport` prevents UI code from depending on the
/// server's transport-level request shapes.
package struct AgentLaunchRequest: Sendable, Equatable {
    package let kind: String
    package let name: String
    package var arguments: [String]
    package let workspaceID: String?
    /// Working directory for the fresh tab, carried when the launch starts
    /// from another agent's screen and should land in the same place. Nil
    /// lets herdr fall back to the workspace's own directory.
    package let cwd: String?
    /// Explicit label for the tab the launch creates. Nil leaves the tab
    /// unnamed so herdr or a plugin can title it. Kept separate from the
    /// slug-constrained agent name because a tab label accepts any text.
    package let tabLabel: String?
    /// Environment for the shell herdr types the Agent into, as a Launch
    /// Preset sets it (#622): an Account's folder variable and any others.
    /// It rides on the call that creates the pane; values are passed as
    /// given, the home folder already expanded.
    package let environment: [String: String]

    package init(
        kind: String, name: String, arguments: [String] = [], workspaceID: String? = nil,
        cwd: String? = nil, tabLabel: String? = nil, environment: [String: String] = [:]
    ) {
        self.kind = kind
        self.name = name
        self.arguments = arguments
        self.workspaceID = workspaceID
        self.cwd = cwd
        self.tabLabel = tabLabel
        self.environment = environment
    }

    /// The creating call's `env`; nil keeps it off the wire.
    package var environmentParameter: [String: String]? { environment.isEmpty ? nil : environment }
}

/// An agent role saved on a herdr-core Host, by the name New Agent starts it with.
package struct AgentTemplate: Sendable, Hashable, Identifiable {
    package let name: String
    package let description: String

    package var id: String { name }

    package init(name: String, description: String) {
        self.name = name
        self.description = description
    }
}

/// How a Terminal's program ended for good. A nil `code`: no exit, as after a kill.
package struct ProgramExit: Sendable, Equatable {
    package let code: Int?

    package init(code: Int?) {
        self.code = code
    }
}

/// A launch whose program ended before the launch finished: before Heeler
/// finished setting up what it started (on tmux, the window closed with its
/// program, and the session with it, before the session was marked), or
/// before the program showed running. tmux keeps no exit code, so `exit` has
/// none there.
package struct ProgramEndedAtLaunch: Error, Equatable {
    package let exit: ProgramExit

    package init(exit: ProgramExit) {
        self.exit = exit
    }
}

/// A Template launch on a herdr-core Host. Its name goes out as the core's
/// `terminal.run` wants it, so it has no kind or arguments, and a nil `name` leaves
/// the Terminal unnamed. `newWorkspace` is a browsed directory, in place of
/// `workspaceID`, and `worktree` a new checkout of `workspaceID`'s repository.
package struct TemplateLaunchRequest: Sendable, Equatable {
    package let template: String
    package let name: String?
    package let workspaceID: String?
    package let cwd: String?
    package let newWorkspace: NewWorkspaceSpec?
    package let worktree: WorktreeSpec?

    package init(
        template: String, name: String?, workspaceID: String?, cwd: String?,
        newWorkspace: NewWorkspaceSpec? = nil, worktree: WorktreeSpec? = nil
    ) {
        self.template = template
        self.name = name
        self.workspaceID = workspaceID
        self.cwd = cwd
        self.newWorkspace = newWorkspace
        self.worktree = worktree
    }
}

/// The one-shot API request behind Open Terminal and New Terminal. `cwd` is
/// concrete by construction; callers disable the action when they cannot
/// resolve one honestly. `label` names the new tab; nil keeps herdr's
/// positional default.
package struct ShellTerminalCreationRequest: Sendable, Equatable {
    package let workspaceID: String
    package let cwd: String
    package let label: String?

    package init(workspaceID: String, cwd: String, label: String? = nil) {
        self.workspaceID = workspaceID
        self.cwd = cwd
        self.label = label
    }
}

/// Stable remote identity retained after `tab.create` succeeds. Attach retry
/// and Host-generation replacement use `terminalID`; Pane and Tab ids remain
/// available without inventing a `ConsoleAgent` for the shell.
package struct ShellTerminalIdentity: Sendable, Equatable, Hashable {
    package let paneID: String
    package let tabID: String
    package let terminalID: String

    package init(paneID: String, tabID: String, terminalID: String) {
        self.paneID = paneID
        self.tabID = tabID
        self.terminalID = terminalID
    }
}

/// What the skills probe needs to know: whose sources to walk and where the
/// agent's project lives. The project root is the *launch* directory context
/// (worktree checkout or agent cwd), deliberately not the live foreground
/// cwd — agents load project skills from where they started, and a `cd`
/// inside the session does not change that set.
package struct SkillListQuery: Sendable, Equatable {
    package let kind: SupportedAgentKind
    /// Absolute project root, or nil when the agent's project is unknown;
    /// nil skips project sources rather than failing the probe.
    package let projectRoot: String?

    package init(kind: SupportedAgentKind, projectRoot: String? = nil) {
        self.kind = kind
        self.projectRoot = projectRoot
    }
}

/// A byte range of one Host file, addressed from its start.
package struct RemoteFileRange: Sendable, Equatable {
    package let path: String
    package let offset: UInt64
    package let maxBytes: Int
    package let bytesInFlight: Int?
    package let skipFileSize: Bool
    package private(set) var containingDirectory: String?
    package private(set) var maximumFileSize: UInt64 = 0

    package init(
        path: String, offset: UInt64, maxBytes: Int, bytesInFlight: Int? = nil, skipFileSize: Bool = false
    ) {
        self.path = path
        self.offset = offset
        self.maxBytes = maxBytes
        self.bytesInFlight = bytesInFlight
        self.skipFileSize = skipFileSize
    }

    package init?(
        relativePath: String, within directory: String, offset: UInt64 = 0, maxBytes: Int,
        maximumFileSize: UInt64? = nil
    ) {
        let root = RemoteFilePath.windowsForSFTP(directory)
        let path = RemoteFilePath.join(root, relativePath)
        guard maxBytes > 0, !relativePath.isEmpty, !relativePath.hasPrefix("/"), !relativePath.hasSuffix("/"),
            !relativePath.contains("\\"), !relativePath.contains(":"),
            !root.contains("\\"), RemoteFilePath.isAcceptable(root), RemoteFilePath.isAcceptable(path)
        else { return nil }
        self.init(path: path, offset: offset, maxBytes: maxBytes)
        containingDirectory = root
        self.maximumFileSize = maximumFileSize ?? UInt64(maxBytes - 1)
    }
}

/// One ranged read's answer: the bytes that range holds, and the file's size
/// at that moment. `length` is nil only when the file is absent, which is how
/// a follower tells "nothing appended yet" from "the file is gone".
package struct RemoteFileSlice: Sendable, Equatable {
    package let data: Data
    package let length: UInt64?

    package init(data: Data, length: UInt64?) {
        self.data = data
        self.length = length
    }
}

/// A late-bound ranged read. Resolved per call rather than captured, so a
/// reconnect cannot leave a follower reading through a dead transport.
package typealias SessionFileReader = @Sendable (RemoteFileRange) async throws -> RemoteFileSlice

/// A late-bound `modelContextWindow(selector:)`, resolved per call for the
/// same reason as `SessionFileReader`.
package typealias ModelContextWindowResolver = @Sendable (String) async throws -> Int?

/// App-domain refinements for the fresh-worktree launch variant (#97). Nil
/// fields use herdr's defaults, verified live against 0.7.5: branch
/// `worktree/<generated-name>` off HEAD, checkout under herdr's worktree
/// root. An existing branch is checked out, not rejected; it only fails when
/// another worktree already has it checked out.
package struct WorktreeSpec: Sendable, Equatable {
    package let branch: String?
    package let base: String?
    package let sourceDirectory: String?

    package init(branch: String? = nil, base: String? = nil, sourceDirectory: String? = nil) {
        self.branch = branch
        self.base = base
        self.sourceDirectory = sourceDirectory
    }
}

/// App-domain refinements for the new-Workspace launch variant (#230).
/// `directory` is the remote path `workspace.create` opens; `label` is
/// optional and omitted on the wire when nil so herdr applies its default.
package struct NewWorkspaceSpec: Sendable, Equatable {
    package let directory: String
    package let label: String?

    package init(directory: String, label: String? = nil) {
        self.directory = directory
        self.label = label
    }
}

/// herdr server identity as reported by `ping`.
package struct ServerInfo: Sendable, Equatable {
    package let version: String
    package let protocolVersion: Int
    /// The Host speaks a protocol newer than the schema snapshot this build
    /// was generated against. Purely advisory: the connection is usable, and
    /// herdr's additions have been additive, but features introduced after
    /// this build cannot be driven. Consumers surface it, never refuse on it.
    package let exceedsGeneratedProtocol: Bool

    package init(version: String, protocolVersion: Int, exceedsGeneratedProtocol: Bool = false) {
        self.version = version
        self.protocolVersion = protocolVersion
        self.exceedsGeneratedProtocol = exceedsGeneratedProtocol
    }
}

/// One entry from `herdr session list --json` on a Host.
package struct HerdrSession: Sendable, Equatable, Decodable {
    package let name: String
    package let isDefault: Bool
    package let isRunning: Bool

    package init(name: String, isDefault: Bool, isRunning: Bool) {
        self.name = name
        self.isDefault = isDefault
        self.isRunning = isRunning
    }

    private enum CodingKeys: String, CodingKey {
        case name
        case isDefault = "default"
        case isRunning = "running"
    }
}

/// The grammar enforced by herdr 0.7.4 for named sessions. Keeping it at the
/// transport boundary prevents malformed discovery output from becoming part
/// of a remote socket path; forms reuse it for immediate feedback.
package enum HerdrSessionName {
    package static let maximumUTF8Length = 64

    package static func isValid(_ name: String) -> Bool {
        guard !name.isEmpty, name != ".", name != ".." else { return false }
        guard name.utf8.count <= maximumUTF8Length else { return false }
        return name.utf8.allSatisfy { byte in
            (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte)
                || (0x61...0x7A).contains(byte)
                || byte == 0x2E || byte == 0x5F || byte == 0x2D
        }
    }
}

/// Paths passed through the Host's login shell use the conservative quoting
/// subset shared by POSIX shells and fish. Spaces are safe inside single
/// quotes; quote, backslash, and control characters are refused because their
/// single-quote behavior differs across those shells.
package enum RemoteShellPath {
    package static func quotedAbsolute(_ path: String) -> String? {
        guard path.hasPrefix("/") else { return nil }
        guard path.unicodeScalars.allSatisfy(isQuotable) else { return nil }
        return "'\(path)'"
    }

    package static func isQuotableAbsolute(_ path: String) -> Bool {
        quotedAbsolute(path) != nil
    }

    private static func isQuotable(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value >= 0x20 && scalar.value != 0x7F
            && scalar.value != 0x27 && scalar.value != 0x5C
    }
}

/// Absolute paths in a Host's filesystem, independent of the iOS filesystem.
/// Windows drive and UNC paths travel as literal values; POSIX paths retain
/// the existing conservative login-shell quoting policy.
package enum RemoteHostPath {
    package static func isAbsolute(_ path: String) -> Bool {
        if windowsRoot(of: path) != nil { return isSafeWindowsPath(path) }
        return RemoteShellPath.isQuotableAbsolute(path)
    }

    package static func isWindowsAbsolute(_ path: String) -> Bool {
        hasWindowsRoot(path) && isSafeWindowsPath(path)
    }

    package static func hasWindowsRoot(_ path: String) -> Bool {
        windowsRoot(of: path) != nil
    }

    /// Whether a Terminal or a session can start in this directory: an absolute POSIX
    /// path always, and a Windows one where the caller says its Host may have them.
    package static func isStartDirectory(_ path: String, allowingWindows: Bool) -> Bool {
        path.hasPrefix("/") || (allowingWindows && isWindowsAbsolute(path))
    }

    package static func childPath(_ parent: String, name: String) -> String {
        let separator = windowsRoot(of: parent)?.separator ?? "/"
        if let last = parent.last, isSeparator(last, windows: windowsRoot(of: parent) != nil) {
            return parent + name
        }
        return parent + String(separator) + name
    }

    package static func parentPath(of path: String) -> String? {
        guard isAbsolute(path) else { return nil }
        guard let root = windowsRoot(of: path) else {
            guard path != "/" else { return nil }
            let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
            guard trimmed != "/", !trimmed.isEmpty else { return nil }
            let parent = (trimmed as NSString).deletingLastPathComponent
            return parent.isEmpty ? "/" : parent
        }
        let trimmed = trimmingSeparators(in: path, after: root.end, windows: true)
        guard trimmed.endIndex > root.end else { return nil }
        guard let separator = trimmed.lastIndex(where: { isSeparator($0, windows: true) }) else {
            return nil
        }
        let end = max(separator, root.end)
        return String(path[..<end])
    }

    package static func abbreviatingHome(_ path: String, home: String?) -> String {
        guard var home, !home.isEmpty else { return path }
        while home.count > 1, let last = home.last, last == "/" || last == "\\" { home.removeLast() }
        guard home.count > 1 else { return path }
        if path == home { return "~" }
        guard path.hasPrefix(home), let next = path.dropFirst(home.count).first, next == "/" || next == "\\" else {
            return path
        }
        return "~" + path.dropFirst(home.count)
    }

    /// A folder label that recognizes the Host's separators rather than the
    /// local device's POSIX path conventions. Roots keep their useful name.
    package static func lastComponent(of path: String) -> String {
        let root = windowsRoot(of: path)
        let rootEnd = root?.end ?? (path.hasPrefix("/") ? path.index(after: path.startIndex) : path.startIndex)
        let trimmed = trimmingSeparators(in: path, after: rootEnd, windows: root != nil)
        if trimmed.endIndex == rootEnd { return String(trimmed) }
        return trimmed.split(whereSeparator: { isSeparator($0, windows: root != nil) })
            .last.map(String.init) ?? path
    }

    package static func windowsRelativePath(_ path: String, to directory: String) -> String? {
        guard hasWindowsRoot(path), hasWindowsRoot(directory) else { return nil }
        let child = path.replacingOccurrences(of: "\\", with: "/")
        let parent = trimmingWindowsSeparators(directory).replacingOccurrences(of: "\\", with: "/")
        let prefix = parent.hasSuffix("/") ? parent : parent + "/"
        guard let match = child.range(of: prefix, options: [.anchored, .caseInsensitive]),
            match.upperBound < child.endIndex
        else { return nil }
        return String(path.suffix(child[match.upperBound...].count))
    }

    package static func trimmingWindowsSeparators(_ path: String) -> String {
        guard let root = windowsRoot(of: path) else { return path }
        return String(trimmingSeparators(in: path, after: root.end, windows: true))
    }

    private struct WindowsRoot {
        let end: String.Index
        let separator: Character
    }

    private static func windowsRoot(of path: String) -> WindowsRoot? {
        let prefix = Array(path.prefix(3))
        if prefix.count == 3,
            prefix[0].asciiValue.map({ (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) }) == true,
            prefix[1] == ":", isSeparator(prefix[2], windows: true)
        {
            return WindowsRoot(end: path.index(path.startIndex, offsetBy: 3), separator: prefix[2])
        }
        // UNC paths stop at the share root. Device namespaces are deliberately
        // excluded, so Back cannot turn a filesystem path into a device path.
        guard path.hasPrefix("\\\\") else { return nil }
        let serverStart = path.index(path.startIndex, offsetBy: 2)
        guard let serverEnd = path[serverStart...].firstIndex(where: { isSeparator($0, windows: true) }),
            serverEnd > serverStart
        else { return nil }
        let server = path[serverStart..<serverEnd]
        guard server != ".", server != "..", server != "?" else { return nil }
        let shareStart = path.index(after: serverEnd)
        let shareEnd = path[shareStart...].firstIndex(where: { isSeparator($0, windows: true) }) ?? path.endIndex
        let share = path[shareStart..<shareEnd]
        guard !share.isEmpty, share != ".", share != ".." else { return nil }
        return WindowsRoot(end: shareEnd, separator: "\\")
    }

    private static func isSafeWindowsPath(_ path: String) -> Bool {
        path.unicodeScalars.allSatisfy {
            $0.value >= 0x20 && $0.value != 0x7F && $0.value != 0x27 && $0.value != 0x22
        }
    }

    private static func isSeparator(_ character: Character, windows: Bool) -> Bool {
        character == "/" || (windows && character == "\\")
    }

    private static func trimmingSeparators(
        in path: String, after rootEnd: String.Index, windows: Bool
    ) -> Substring {
        var end = path.endIndex
        while end > rootEnd {
            let previous = path.index(before: end)
            guard isSeparator(path[previous], windows: windows) else { break }
            end = previous
        }
        return path[..<end]
    }
}

/// Directories-only listing of one remote directory, for the remote
/// directory browser (#280). Names are sorted; `truncated` reports that more
/// directories exist than fit in the surfaced cap.
package struct RemoteDirectoryListing: Sendable, Equatable {
    package let directories: [String]
    package let truncated: Bool
    /// The names in `directories` that are symbolic links to a directory.
    /// Only a listing that follows links has any.
    package var symbolicLinks: Set<String> = []

    package init(directories: [String], truncated: Bool, symbolicLinks: Set<String> = []) {
        self.directories = directories
        self.truncated = truncated
        self.symbolicLinks = symbolicLinks
    }
}

/// A coding agent process running inside a herdr Pane.
///
/// The domain view of the generated wire type `AgentInfo`: only the fields
/// the app consumes, with wire-level optionality resolved. `AgentStatus` is
/// the generated raw-string wrapper; Blocked drives sort order and (later)
/// notifications.
package struct Agent: Sendable, Equatable {
    package let terminalID: String
    /// The agent program herdr detected: "claude", "codex", ... Behavior
    /// stays keyed off this; labels prefer `displayName`.
    package let kind: String
    /// The server-reported agent name the herdr TUI shows (`display_agent`,
    /// falling back to `name`); nil when the server reports neither.
    package let name: String?
    /// Terminal title with spinner/status glyphs stripped.
    package private(set) var title: String
    /// Raw OSC title, kept separately from the legacy `title` presentation.
    package private(set) var terminalTitle: String?
    /// herdr's stripped title; an explicitly empty wire value stays empty.
    package private(set) var terminalTitleStripped: String?
    /// Pane presentation/manual title (`AgentInfo.title`), not a pane id.
    package private(set) var paneTitle: String?
    /// Where herdr says this Agent's own session lives, when it detects one.
    /// For `omp` that is the session transcript (#325).
    package let agentSession: AgentSessionInfo?
    package let tokens: [String: String]
    package let stateLabels: [String: String]
    /// Snapshot ordering metadata for Agent panel sort consumers.
    package let stateChangeSeq: Int?
    package static let statusTimeToken = "heeler_status"

    package var statusChangedAt: Date? {
        let parts = tokens[Self.statusTimeToken]?.split(separator: ":") ?? []
        guard parts.count == 2, let stateChangeSeq, Int(parts[0]) == stateChangeSeq,
            let milliseconds = Int64(parts[1])
        else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(milliseconds) / 1000)
    }
    /// Mutable: the Console applies `pane.agent_status_changed` deltas in
    /// place between snapshots.
    package var status: AgentStatus
    package let workspaceID: String
    package let tabID: String
    /// The Pane address used for per-pane subscriptions and attach.
    package let paneID: String
    package let cwd: String
    /// The Agent process's directory in the last snapshot, separate from
    /// `cwd`, which Open Terminal, Skills and Agent rows use: herdr's launch
    /// directory on a Herdr TUI Host, and on herdr-core this same sample
    /// once there is one.
    package let foregroundCwd: String?
    package let launchPending: Bool
    package let revision: Int

    /// The card's primary label (#41): the server-reported name when present,
    /// otherwise the detected kind.
    package var displayName: String { name ?? kind }

    package var openCodeDeclaration: OpenCodeDeclaration? {
        OpenCodeDeclaration(agent: tokens[OpenCodeDeclaration.agentToken], tokens: tokens)
    }

    package var reportedKind: String { openCodeDeclaration?.agent ?? kind }

    package init(
        terminalID: String, kind: String, title: String, status: AgentStatus,
        workspaceID: String, tabID: String, paneID: String, cwd: String, revision: Int,
        name: String? = nil,
        terminalTitle: String? = nil, terminalTitleStripped: String? = nil,
        paneTitle: String? = nil, agentSession: AgentSessionInfo? = nil,
        tokens: [String: String] = [:],
        stateLabels: [String: String] = [:], stateChangeSeq: Int? = nil,
        foregroundCwd: String? = nil,
        launchPending: Bool = false
    ) {
        self.terminalID = terminalID
        self.kind = kind
        self.name = name
        self.title = title
        self.terminalTitle = terminalTitle
        self.terminalTitleStripped = terminalTitleStripped
            ?? terminalTitle.map(Self.strippedSidebarTitle)
        self.paneTitle = paneTitle
        self.agentSession = agentSession
        self.tokens = tokens
        self.stateLabels = stateLabels
        self.stateChangeSeq = stateChangeSeq
        self.status = status
        self.workspaceID = workspaceID
        self.tabID = tabID
        self.paneID = paneID
        self.cwd = cwd
        self.foregroundCwd = foregroundCwd
        self.launchPending = launchPending
        self.revision = revision
    }

    /// Maps the generated wire type onto the domain view. Wire-optional
    /// fields degrade instead of failing: herdr's API has no stability
    /// guarantee, and a missing title must not drop the Agent from the list.
    package init(_ info: AgentInfo) {
        let tokens = info.tokens ?? [:]
        let declaration = OpenCodeDeclaration(agent: info.agent, tokens: tokens)
        let ownName = declaration.flatMap { $0.hasOwnName ? $0.agent : nil }
        let titles = Self.programTitles(raw: info.terminalTitle, stripped: info.terminalTitleStripped)
        self.init(
            terminalID: info.terminalID,
            kind: declaration == nil ? info.agent ?? "unknown" : ChatProgram.opencode.rawValue,
            title: Self.shownTitle(stripped: titles.stripped, raw: titles.raw),
            status: info.agentStatus,
            workspaceID: info.workspaceID,
            tabID: info.tabID,
            paneID: info.paneID,
            cwd: info.cwd ?? "",
            revision: info.revision,
            name: Self.nonEmpty(info.displayAgent) ?? Self.nonEmpty(info.name) ?? ownName,
            terminalTitle: titles.raw,
            terminalTitleStripped: titles.stripped,
            paneTitle: info.title,
            agentSession: info.agentSession ?? declaration?.agentSession,
            tokens: declaration == nil ? OpenCodeDeclaration.removed(from: tokens) : tokens,
            stateLabels: info.stateLabels ?? [:],
            stateChangeSeq: info.stateChangeSeq,
            foregroundCwd: info.foregroundCwd,
            launchPending: info.launchPending ?? false
        )
    }

    package mutating func adoptTitles(of pane: PaneInfo) {
        let titles = Self.programTitles(raw: pane.terminalTitle, stripped: pane.terminalTitleStripped)
        title = Self.shownTitle(stripped: titles.stripped, raw: titles.raw)
        terminalTitle = titles.raw
        terminalTitleStripped = titles.stripped ?? titles.raw.map(Self.strippedSidebarTitle)
        paneTitle = pane.title
    }

    package func withRawTerminalTitle(_ raw: String?) -> Agent {
        var copy = self
        copy.terminalTitle = raw
        return copy
    }

    private static func programTitles(raw: String?, stripped: String?) -> (raw: String?, stripped: String?) {
        guard let raw else { return (nil, stripped) }
        return programTitle(raw).map { ($0, stripped) } ?? (nil, nil)
    }

    package static func programTitle(_ title: String?) -> String? {
        guard let title, title != "Windows PowerShell" else { return nil }
        let launched = title.components(separatedBy: " - ")[0]
        guard launched.lowercased().hasSuffix(".exe"), RemoteHostPath.isWindowsAbsolute(launched) else {
            return title
        }
        return nil
    }

    private static func shownTitle(stripped: String?, raw: String?) -> String {
        TerminalTitleGlyphs.strip(stripped ?? raw ?? "")
    }

    /// herdr 0.8.2 removes one activity glyph only when followed by whitespace
    /// or end-of-title. Keep legacy `title` consumers on TerminalTitleGlyphs.
    private static func strippedSidebarTitle(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.unicodeScalars.first,
            (0x2800...0x28ff).contains(first.value) || "·✢✳✶✻✽◐◓◑◒".unicodeScalars.contains(first)
        else { return trimmed }
        let rest = String(trimmed.unicodeScalars.dropFirst())
        let startsWithWhitespace = rest.unicodeScalars.first.map {
            CharacterSet.whitespacesAndNewlines.contains($0)
        } ?? false
        guard rest.isEmpty || startsWithWhitespace
        else { return trimmed }
        return rest.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// An empty wire string carries no name; treating it as missing keeps the
    /// fallback chain from rendering a blank card label.
    private static func nonEmpty(_ value: String?) -> String? {
        value.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Returns a copy carrying an external conversation title (such as Antigravity CLI's
    /// annotation title) in place of the terminal's OSC title.
    package func applyingConversationTitle(_ conversationTitle: String) -> Agent {
        Agent(
            terminalID: terminalID,
            kind: kind,
            title: conversationTitle,
            status: status,
            workspaceID: workspaceID,
            tabID: tabID,
            paneID: paneID,
            cwd: cwd,
            revision: revision,
            name: name,
            terminalTitle: conversationTitle,
            terminalTitleStripped: conversationTitle,
            paneTitle: paneTitle,
            agentSession: agentSession,
            tokens: tokens,
            stateLabels: stateLabels,
            stateChangeSeq: stateChangeSeq,
            foregroundCwd: foregroundCwd
        )
    }

    package func applyingAgentSession(_ agentSession: AgentSessionInfo) -> Agent {
        Agent(
            terminalID: terminalID,
            kind: kind,
            title: title,
            status: status,
            workspaceID: workspaceID,
            tabID: tabID,
            paneID: paneID,
            cwd: cwd,
            revision: revision,
            name: name,
            terminalTitle: terminalTitle,
            terminalTitleStripped: terminalTitleStripped,
            paneTitle: paneTitle,
            agentSession: agentSession,
            tokens: tokens,
            stateLabels: stateLabels,
            stateChangeSeq: stateChangeSeq,
            foregroundCwd: foregroundCwd
        )
    }

    /// Returns a copy with untracked terminal-title fields cleared so a confirmed untitled
    /// conversation does not fall back to the shell directory during Rename.
    package func clearingUntrackedConversationTitle() -> Agent {
        Agent(
            terminalID: terminalID,
            kind: kind,
            title: "",
            status: status,
            workspaceID: workspaceID,
            tabID: tabID,
            paneID: paneID,
            cwd: cwd,
            revision: revision,
            name: name,
            terminalTitle: nil,
            terminalTitleStripped: nil,
            paneTitle: paneTitle,
            agentSession: agentSession,
            tokens: tokens,
            stateLabels: stateLabels,
            stateChangeSeq: stateChangeSeq,
            foregroundCwd: foregroundCwd
        )
    }
}

/// Where the herdr API socket lives on a Host. Home-relative locations are
/// resolved against the remote home directory, which the Transport resolves
/// over exec once per Host and caches.
package enum HerdrSocketLocation: Sendable, Hashable {
    /// The default herdr session: `~/.config/herdr/herdr.sock`.
    case defaultSession
    /// A named session: `~/.config/herdr/sessions/<name>/herdr.sock`.
    case namedSession(String)
    /// An absolute path known in advance; needs no remote resolution.
    case absolutePath(String)

    /// The absolute socket path, given the Host's home directory.
    package func path(homeDirectory: String) -> String {
        let home =
            homeDirectory.hasSuffix("/") ? String(homeDirectory.dropLast()) : homeDirectory
        switch self {
        case .defaultSession:
            return "\(home)/.config/herdr/herdr.sock"
        case .namedSession(let name):
            return "\(home)/.config/herdr/sessions/\(name)/herdr.sock"
        case .absolutePath(let path):
            return path
        }
    }
}

/// Transport-level failures: a closed taxonomy so every screen maps errors to
/// user guidance consistently instead of string-matching.
package indirect enum TransportError: Error, Sendable, Equatable {
    /// The SSH server could not be reached: connection refused, no route,
    /// or the connection died before authentication.
    case sshUnreachable(detail: String)
    /// The first hop failed: the Host may be perfectly healthy, but the
    /// Jump Host in front of it is unreachable, rejected our key, or presented
    /// an unexpected host key. Carries the underlying failure so screens can
    /// reuse the existing guidance while naming the Jump Host as the culprit.
    case jumpHostFailed(TransportError)
    /// The Host's Overlay Network could not carry the first hop: it is gone,
    /// not signed in, failed to start, or could not reach the peer. Never
    /// wrapped in `.jumpHostFailed` — the overlay sits in front of the Jump
    /// Host, which was never contacted (ADR 0021).
    case overlayFailed(network: String, reason: OverlayFailure)
    /// Every one of the Host's routes failed (ADR 0022). Each failure is
    /// that route's own, named by the route; a Host with a single route
    /// reports its failure directly instead.
    case noRouteReached([RouteFailure])
    /// The Jump Host accepted SSH authentication but its server or key policy
    /// prohibits the direct-tcpip channel required to reach the Host.
    case tcpForwardingUnavailable
    /// The Host rejected our credentials (key not authorized, wrong
    /// password, or the offered auth method is unavailable).
    case authenticationFailed
    case secondFactorFailed
    case secondFactorCancelled
    case secondFactorTimedOut
    /// The device's stored Ed25519 private key cannot be decoded. Reconnecting
    /// cannot repair it; the user must explicitly replace the Device Key.
    case deviceKeyCorrupt
    /// The Device Key's stored OpenSSH user certificate has expired. Reconnecting
    /// cannot succeed until the user renews the certificate or switches auth.
    case deviceCertificateExpired(expiredAt: Date, profileName: String? = nil)
    /// The Device Key's stored OpenSSH user certificate is not valid yet.
    case deviceCertificateNotYetValid(validAfter: Date, profileName: String? = nil)
    /// The Host is assigned to a Certificate Profile that does not have an active certificate yet.
    case deviceCertificateMissing(profileName: String? = nil)
    /// The stored OpenSSH certificate for the assigned Certificate Profile is corrupt or mismatched.
    case deviceCertificateCorrupt(profileName: String? = nil)
    /// The stored RSA identity cannot be decoded. It must be replaced
    /// explicitly and the replacement public key registered with every Host.
    case rsaKeyCorrupt
    /// RSA Key authentication found no RSA-SHA2-512 signature the Host would
    /// take: it advertised only other RSA signature algorithms, or none at
    /// all. No signature was sent, so registering the key again cannot help.
    case rsaSignatureUnsupported
    /// First connect to an unknown Host and the user declined its key
    /// fingerprint; nothing was stored.
    case hostKeyRejected(presented: HostKeyFingerprint)
    /// The Host presented a key that differs from the trusted fingerprint —
    /// possibly a man-in-the-middle. Hard failure; the stored fingerprint is
    /// left untouched.
    case hostKeyMismatch(known: HostKeyFingerprint, presented: HostKeyFingerprint)
    /// The herdr API socket path does not exist on the Host: herdr is not
    /// installed there, or the socket path is wrong.
    case socketNotFound(path: String)
    /// The herdr CLI is not on the SSH session's PATH and was not found in
    /// the well-known install prefixes. The API socket can still work — that
    /// is why the Console may list Agents while Attach fails (#206).
    case herdrBinaryNotFound
    /// The launcher of the Host's herdr endpoint (Pairing Code v2, ADR 0023)
    /// could not run: exit 126 or 127, so it is missing, not executable, or
    /// could not start herdr. Carries the launcher's path.
    case herdrLauncherNotFound(path: String)
    /// libssh2 cannot distinguish a listening Unix socket rejected by SSH
    /// policy from a stale socket file. The Host needs either herdr started or
    /// stream-local forwarding enabled; presenting a narrower cause would be
    /// fabricated precision.
    case streamLocalOpenFailed(path: String)
    /// The server speaks a herdr protocol version this build does not support.
    case protocolVersionMismatch(server: Int, supported: Int)
    /// The remote home directory could not be resolved, so a home-relative
    /// socket location has no path.
    case homeDirectoryUnresolvable(detail: String)
    /// A directory-browsing request carried a path that cannot be passed to
    /// the Host's login shell: empty, relative, or holding NUL, quote,
    /// backslash, or control characters. Rejected before any channel opens.
    case invalidDirectoryPath(path: String)
    /// A second events channel was requested while one is live; each Host
    /// keeps exactly one dedicated events channel (ADR 0011 headroom).
    case eventsChannelAlreadyOpen
    /// A second terminal channel was requested while one is live, or a
    /// second reader tried to consume a terminal session that already has
    /// one; each Host keeps exactly one interactive terminal surface at a
    /// time, and each session serves exactly one of them.
    case terminalChannelAlreadyOpen
    /// The request exceeded its per-request deadline; the channel it held was
    /// closed.
    case timedOut
    /// A Changes script exceeded its own deadline. This says nothing about
    /// link health and must not trigger a redial or an automatic retry: the
    /// exec can remain alive until its remote watchdog ends the process group.
    case gitTimedOut
    /// A core mutation, or input written to a Rex block, may already have
    /// run. Never automatically replay it.
    case coreMutationOutcomeUnknown
    /// No program on the exec's PATH or at the installer's path identifies
    /// itself as herdr-core.
    case herdrCoreNotInstalled
    /// Nothing answered at the core's socket. Connecting never starts a core.
    /// A socket file left behind has two causes that SSH cannot tell apart: a
    /// stopped or crashed core, or an SSH server refusing socket forwarding.
    case herdrCoreNotRunning(socketPath: String, socketFilePresent: Bool)
    /// The core just reported itself running and SSH still refuses its socket,
    /// which leaves one cause of the two `herdrCoreNotRunning` cannot tell apart.
    case herdrCoreForwardingRefused(socketPath: String)
    /// The core cannot serve this app. `command` is `herdr-core update` by the
    /// probed path. Never retried: the same core gives the same answer.
    case herdrCoreUpdateRequired(command: String)
    /// The core's socket path does not fit this Host's limit, so nothing can
    /// connect to it however often the app tries.
    case herdrCoreSocketPathTooLong(path: String, limit: Int)
    /// The core, or on native Windows the exec's `cmd` line, cannot take the Host's
    /// session name, so nothing ran. `reason` is whole sentences saying why.
    case herdrCoreSessionNameRefused(reason: String)
    /// Nothing was sent: the action came from one core's Terminals and the link
    /// now reaches another, or none yet. Addresses are only unique within a core,
    /// so it waits for that link's snapshot instead (ADR 0031).
    case herdrCoreInventoryStale
    /// Nothing was sent: the action came from a detail opened on one core's
    /// Terminal and the Host now serves another, whose Terminal has that address.
    /// Unlike `.herdrCoreInventoryStale` no snapshot mends it (ADR 0031).
    case herdrCoreTerminalGone
    /// The Host's login shell finds no program that says it is tmux (ADR 0044).
    case tmuxNotInstalled
    /// The Host's tmux is older than `TmuxVersion.minimum`. `version` is the one
    /// found. Never retried: the same tmux gives the same answer.
    case tmuxUpdateRequired(version: String)
    /// No tmux server answers on the Host's socket. Connecting never starts one,
    /// and the user starting one is all it takes, so it is retried.
    case tmuxServerNotRunning(socketName: String)
    /// New Workspace on a Mac whose server is not running. A server started
    /// over SSH would sit outside the Mac's login session (ADR 0044).
    case tmuxStartOnMac
    /// The Pane an Attach showed is gone, or Heeler's session no longer holds
    /// it: its window closed, or it moved to another (ADR 0045).
    case tmuxPaneGone
    /// Nothing was sent: the action came from a detail opened on one tmux
    /// server's Pane, and the Host now runs another server, whose pane ids
    /// start over. The tmux Host's `.herdrCoreTerminalGone`.
    case tmuxServerGone
    /// A Rex terminal's output stopped, and starting its stream again did not
    /// bring it back (ADR 0051). Reattach opens it afresh.
    case rexTerminalOutputUnavailable
    /// A Rex terminal's redraw, its whole history, is too long to paint
    /// (ADR 0051). Reattaching meets the same history until it is cleared.
    case rexTerminalHistoryTooLong
    /// Nothing was sent: the action came from a detail opened on one Rex
    /// server's terminal, and the Host now runs another server. The Rex
    /// Host's `.tmuxServerGone`.
    case rexServerGone
    /// A Rex Host stores no socket, and looking for one found no Rex on the
    /// Host (ADR 0049).
    case rexNotInstalled
    /// Looking for a Rex Host's socket failed. `reason` is one sentence.
    case rexLookupFailed(reason: String)
    /// No Rex server listens at the socket, or none was found. Connecting never
    /// starts one, and the user starting one is all it takes, so it is retried.
    case rexServerNotRunning(socketPath: String?)
    /// A server listens at the socket and SSH still refuses to open it: the SSH
    /// server does not allow stream-local forwarding.
    case rexForwardingRefused(socketPath: String)
    /// SSH refused the socket, and the Host could not say whether a server
    /// listens there, which leaves both causes open.
    case rexSocketUnreachable(socketPath: String)
    /// Rex refused this SSH account, or the account may not use the socket
    /// found, named when it is a socket's permissions that refuse it.
    case rexAccountRefused(socketPath: String?)
    case rexEndpointFailed(RexEndpointFailure)
    /// Rex does not speak the API revision this build does. `offered` is the
    /// newest revision it named, nil when it named none. Never retried.
    case rexUnsupportedRevision(offered: Int?)
    /// Rex answered a request with an error, in its own words and code. The
    /// Rex Host's `.apiRejected`, retried for the same reason.
    case rexRejected(code: String, message: String)
    /// Rex answered in a shape this build cannot read. The Rex Host's
    /// `.malformedResponse`. `detail` is one sentence.
    case rexAnswerUnreadable(String)
    /// Chat could not read a Rex terminal's screen with certainty: Rex's
    /// answer showed something this build does not decode, or the grid
    /// changed under the read (ADR 0055). Nothing was typed. It names no
    /// version, since a screen showing what this build was never shown says
    /// nothing about Rex's.
    case rexScreenUnreadable
    /// A Chat transcript operation exceeded its own deadline. Like
    /// `.gitTimedOut` this says nothing about link health: a slow file read
    /// over a weak link must not redial the Host and rebuild its terminals.
    case hostFileTimedOut
    /// The Host refused a Chat transcript operation with an SFTP status other
    /// than "no such file", such as permission denied.
    case hostFileUnreadable(status: UInt64)
    /// OpenCode's database answered a Chat query with a failure that is not
    /// a store problem Chat names on its own: it is busy, it cannot be
    /// opened, or the reader failed. `detail` is one sentence for the user.
    case hostStoreUnreadable(detail: String)
    /// The request's task was cancelled before completing. Resource cleanup
    /// may outlive the caller; a dispatched git exec waits for its bounded
    /// remote exit instead of abandoning the channel.
    case cancelled
    /// The channel produced bytes that do not decode as a herdr response.
    case malformedResponse(String)
    /// herdr answered with an error envelope: the request arrived intact and
    /// the server rejected it on its own terms.
    case apiRejected(code: String, message: String)
    /// The channel failed outside the known failure shapes; carries the
    /// underlying description for diagnostics.
    case channelFailed(detail: String)
    /// The remote attach command exited nonzero. Carries the line herdr last
    /// printed outside its alternate screen, when there was one, because the
    /// status alone cannot say which herdr failed or why (#431). A native
    /// Windows terminal controller's exit carries no line: its stderr is not
    /// kept, and its stdout is JSON records, not terminal output.
    case attachExited(status: Int32, output: String?)
    case hostFeatureUnavailable(feature: String)

    /// Whether reconnecting without user intervention can plausibly recover.
    /// Configuration, trust, authentication, and protocol failures instead
    /// stop so the UI can explain the required action.
    /// `.streamLocalOpenFailed` is configuration-class: neither of the two
    /// causes it cannot tell apart — a stopped herdr, disabled stream-local
    /// forwarding — resolves without the user acting on the Host (ADR 0011).
    package var isRetryable: Bool {
        switch self {
        // A rejection is retryable because herdr's error codes are open-ended
        // and most of them describe a target that moved, not a broken setup.
        case .sshUnreachable, .timedOut, .cancelled, .channelFailed,
            .attachExited, .apiRejected, .herdrCoreNotRunning, .herdrCoreInventoryStale,
            .tmuxServerNotRunning, .rexServerNotRunning, .rexSocketUnreachable, .rexRejected:
            true
        case .authenticationFailed, .secondFactorFailed, .secondFactorCancelled, .secondFactorTimedOut, .tcpForwardingUnavailable,
            .deviceKeyCorrupt, .deviceCertificateExpired, .deviceCertificateNotYetValid, .deviceCertificateMissing, .deviceCertificateCorrupt,
            .rsaKeyCorrupt, .rsaSignatureUnsupported,
            .hostKeyRejected, .hostKeyMismatch,
            .socketNotFound, .herdrBinaryNotFound, .herdrLauncherNotFound,
            .protocolVersionMismatch,
            .streamLocalOpenFailed, .gitTimedOut, .hostFileTimedOut, .hostFileUnreadable,
            .hostStoreUnreadable, .hostFeatureUnavailable, .coreMutationOutcomeUnknown,
            .herdrCoreNotInstalled, .herdrCoreUpdateRequired, .herdrCoreSocketPathTooLong,
            .herdrCoreSessionNameRefused,
            .herdrCoreForwardingRefused, .herdrCoreTerminalGone,
            .tmuxNotInstalled, .tmuxUpdateRequired, .tmuxPaneGone, .tmuxServerGone, .tmuxStartOnMac,
            .rexTerminalOutputUnavailable, .rexTerminalHistoryTooLong, .rexServerGone, .rexNotInstalled,
            .rexLookupFailed, .rexForwardingRefused,
            .rexAccountRefused, .rexUnsupportedRevision, .homeDirectoryUnresolvable, .invalidDirectoryPath,
            .eventsChannelAlreadyOpen,
            .terminalChannelAlreadyOpen, .malformedResponse, .rexAnswerUnreadable, .rexScreenUnreadable:
            false
        // A Jump Host is retryable exactly when the failure behind it is: a
        // rebooting VPS should reconnect on its own, a rejected key should not.
        case .jumpHostFailed(let underlying):
            underlying.isRetryable
        // Any route that may come back on its own is worth another race: the
        // LAN address refused away from home must not stop the overlay route.
        // A changed key on a route that cannot reach another machine stops
        // the race, as it stops a single route, until the user decides.
        case .noRouteReached(let failures):
            !failures.contains(where: \.isHostKeySecurityFailure)
                && !failures.contains(where: \.isSecondFactorFailure)
                && failures.contains { $0.error.isRetryable }
        case .rexEndpointFailed(let reason):
            switch reason {
            case .unreachable, .sshServerFailed: true
            case .certificateRefused, .notOverTailscale, .accountRefused, .notRex, .sshServerMissing, .noSession,
                .windowsNeedsSSH: false
            }
        // A peer that is asleep, a slow node, or a device awaiting approval
        // can recover on its own; a missing network, a sign-in, a malformed
        // setting, an address the network never reaches, or a start failure
        // that outlasted its retries needs the user.
        case .overlayFailed(_, let reason):
            switch reason {
            case .unreachable, .timedOut, .notReady:
                true
            case .notConfigured, .catalogUnreadable, .misconfigured, .invalidDestination,
                .loginRequired, .signedOut, .startFailed:
                false
            }
        }
    }
    package var isSecondFactorFailure: Bool {
        switch self {
        case .secondFactorFailed, .secondFactorCancelled, .secondFactorTimedOut:
            true
        case .jumpHostFailed(let underlying):
            underlying.isSecondFactorFailure
        case .noRouteReached(let failures):
            failures.contains { $0.error.isSecondFactorFailure }
        default:
            false
        }
    }
}

/// One route's failure in `TransportError.noRouteReached`.
package struct RouteFailure: Sendable, Equatable {
    /// The route as `SSHRoute.label` names it.
    package let route: String
    /// Whether the route's address may name another machine on the
    /// device's current network (`SSHRoute.mayNameAnotherMachine`).
    package let mayNameAnotherMachine: Bool
    package let error: TransportError
    /// The catalog route that failed (`SSHRoute.id`), when known.
    package var routeID: UUID? = nil

    /// A changed host key on a route whose address names the same machine
    /// wherever the device is: an Overlay Network address, one resolved by a
    /// Jump Host, or a public address or DNS name. A LAN address can be
    /// answered by another machine away from home, so its changed key is
    /// excused.
    package var isHostKeySecurityFailure: Bool {
        !mayNameAnotherMachine && error.isHostKeySecurityFailure
    }

    package var isSecondFactorFailure: Bool {
        error.isSecondFactorFailure
    }

    package init(route: String, mayNameAnotherMachine: Bool, error: TransportError, routeID: UUID? = nil) {
        self.route = route
        self.mayNameAnotherMachine = mayNameAnotherMachine
        self.error = error
        self.routeID = routeID
    }
}

/// An error returned by the herdr server inside a response envelope.
package struct HerdrAPIError: Error, Sendable, Equatable {
    /// Normalized to a string; the wire schema promises `{"code","message"}`
    /// without pinning the code's JSON type.
    package let code: String
    package let message: String

    /// herdr 0.9.4's macOS refusal of an `agent.start` whose launch line is
    /// longer than the terminal's canonical input limit while the fresh
    /// shell is still in canonical mode. Only "canonical mode" marks it: the
    /// sibling "could not determine canonical input capacity" is a different
    /// failure.
    package var isCanonicalModeRefusal: Bool {
        code == "agent_start_input_failed" && message.contains("canonical mode")
    }

    package init(code: String, message: String) {
        self.code = code
        self.message = message
    }
}

extension TransportError {
    /// Maps local key/certificate store failures that have dedicated
    /// `TransportError` cases so every connection path surfaces them uniformly.
    package init?(credentialStoreError error: any Error) {
        switch error {
        case DeviceKeyStoreError.storedKeyCorrupt:
            self = .deviceKeyCorrupt
        case RSAKeyStoreError.storedKeyCorrupt:
            self = .rsaKeyCorrupt
        case HostCredentialsError.deviceCertificateExpired(let expiredAt, let profileName):
            self = .deviceCertificateExpired(expiredAt: expiredAt, profileName: profileName)
        case HostCredentialsError.deviceCertificateNotYetValid(let validAfter, let profileName):
            self = .deviceCertificateNotYetValid(validAfter: validAfter, profileName: profileName)
        case HostCredentialsError.deviceCertificateMissing(_, let profileName):
            self = .deviceCertificateMissing(profileName: profileName)
        case HostCredentialsError.deviceCertificateCorrupt(_, let profileName):
            self = .deviceCertificateCorrupt(profileName: profileName)
        default:
            return nil
        }
    }

    /// True when the failure is a local SSH certificate issue (directly, on a Jump Host,
    /// or uniformly across every attempted Route).
    package var isDeviceCertificateFailure: Bool {
        switch self {
        case .deviceCertificateExpired, .deviceCertificateNotYetValid,
             .deviceCertificateMissing, .deviceCertificateCorrupt:
            true
        case .jumpHostFailed(let underlying):
            underlying.isDeviceCertificateFailure
        case .noRouteReached(let failures):
            !failures.isEmpty && failures.allSatisfy { $0.error.isDeviceCertificateFailure }
        default:
            false
        }
    }

    /// True when renewing or pasting a certificate can resolve this failure (excludes `.notYetValid`).
    package var isActionableCertificateFailure: Bool {
        switch self {
        case .deviceCertificateExpired, .deviceCertificateMissing, .deviceCertificateCorrupt:
            true
        case .jumpHostFailed(let underlying):
            underlying.isActionableCertificateFailure
        case .noRouteReached(let failures):
            !failures.isEmpty && failures.allSatisfy { $0.error.isActionableCertificateFailure }
        default:
            false
        }
    }
}

package struct PaneReportMetadataParams: Encodable, Equatable, Sendable {
    package let paneID: String
    package let source: String
    package let tokens: [String: String]

    package init(paneID: String, source: String, tokens: [String: String]) {
        self.paneID = paneID
        self.source = source
        self.tokens = tokens
    }

    private enum CodingKeys: String, CodingKey {
        case paneID = "pane_id"
        case source, tokens
    }
}

extension Transport {
    package func renameTab(_ params: TabRenameParams) async throws -> TabInfoResponse {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Rename Tab"))
    }

    package func reportPaneMetadata(_ params: PaneReportMetadataParams) async throws {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Launch Presets"))
    }
}
