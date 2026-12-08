import Foundation

import HeelerCore
import HeelerChatCore
import HeelerTransport
import HeelerExtensionCore
#if canImport(HeelerCoreTestSupport)
import HeelerCoreTestSupport
#endif
#if canImport(HeelerChatCoreTestSupport)
import HeelerChatCoreTestSupport
#endif

/// Scripted `Transport` for store tests: protocol-level, no SSH.
package final actor FakeTransport: Transport {
    private let pingResult: Result<ServerInfo, TransportError>
    private let sessions: [HerdrSession]
    /// nil leaves the plugin read unscripted, like a transport without
    /// herdr's plugin registry.
    private var plugin: Result<HeelerPluginInstallation?, TransportError>?
    private let pluginSteps: FakePluginSteps
    package private(set) var isClosed = false
    /// Whether the connection was still open at each plugin read.
    package private(set) var pluginReadsWhileOpen: [Bool] = []
    /// The plugin steps run, in order.
    package private(set) var ranPluginSteps: [HeelerPluginStep] = []
    package private(set) var pluginBranchReads = 0

    package init(
        pingResult: Result<ServerInfo, TransportError>, sessions: [HerdrSession] = [],
        plugin: Result<HeelerPluginInstallation?, TransportError>? = nil,
        pluginSteps: FakePluginSteps = FakePluginSteps()
    ) {
        self.pingResult = pingResult
        self.sessions = sessions
        self.plugin = plugin
        self.pluginSteps = pluginSteps
    }

    package func runHeelerPluginStep(_ step: HeelerPluginStep) async throws {
        ranPluginSteps.append(step)
        if let after = pluginSteps.pluginAfterStep[ranPluginSteps.count - 1] {
            plugin = after
        }
        if let failure = pluginSteps.failures[ranPluginSteps.count - 1] {
            throw failure
        }
    }

    package func readPluginBranchVersion() async throws -> PluginVersion {
        pluginBranchReads += 1
        return try pluginSteps.branchVersion.get()
    }

    package func readHeelerPlugin() async throws -> HeelerPluginInstallation? {
        pluginReadsWhileOpen.append(!isClosed)
        guard let plugin else {
            throw TransportError.channelFailed(detail: "FakeTransport does not script plugins")
        }
        return try plugin.get()
    }

    package func ping() async throws -> ServerInfo {
        try pingResult.get()
    }

    package func listSessions() async throws -> [HerdrSession] {
        sessions
    }

    package func listAgents() async throws -> [Agent] {
        []
    }

    /// Ranged Host-file reads (#325): scripted answers, in order.
    private var scriptedFileSlices: [RemoteFileSlice] = []
    package private(set) var fileRanges: [RemoteFileRange] = []

    package func setFileSlices(_ slices: [RemoteFileSlice]) {
        scriptedFileSlices = slices
    }

    package func readFileSlice(_ range: RemoteFileRange) async throws -> RemoteFileSlice {
        fileRanges.append(range)
        guard !scriptedFileSlices.isEmpty else {
            throw TransportError.channelFailed(
                detail: "FakeTransport does not script file slices")
        }
        return scriptedFileSlices.removeFirst()
    }

    /// Model window lookups (#325): scripted per selector; unscripted ones
    /// are unknown, as with a model omp does not list.
    private var scriptedContextWindows: [String: Int] = [:]
    package private(set) var contextWindowSelectors: [String] = []

    package func setContextWindows(_ windows: [String: Int]) {
        scriptedContextWindows = windows
    }

    package func modelContextWindow(selector: String) async throws -> Int? {
        contextWindowSelectors.append(selector)
        return scriptedContextWindows[selector]
    }

    package func sessionSnapshot() async throws -> SessionSnapshot {
        SessionSnapshot(
            agents: [], layouts: [], panes: [], protocolVersion: 17, tabs: [],
            version: "0.7.5-fake", workspaces: [])
    }

    package func readPane(_ params: PaneReadParams) async throws -> PaneReadResult {
        throw TransportError.channelFailed(detail: "FakeTransport does not script pane reads")
    }

    package func readAgent(_ params: AgentReadParams) async throws -> PaneReadResult {
        throw TransportError.channelFailed(detail: "FakeTransport does not script Agent reads")
    }

    package func promptAgent(_ params: AgentPromptParams) async throws -> Agent {
        throw TransportError.channelFailed(detail: "FakeTransport does not script Agent prompts")
    }

    package func sendAgentKeys(_ params: AgentSendKeysParams) async throws {
        throw TransportError.channelFailed(detail: "FakeTransport does not script Agent send-keys")
    }

    package func subscribeToEvents(_ subscriptions: [EventSubscription]) async throws -> HerdrEventStream {
        throw TransportError.channelFailed(detail: "FakeTransport does not script events")
    }

    package func attachTerminal(_ request: TerminalAttachRequest) async throws -> TerminalAttachSession {
        throw TransportError.channelFailed(detail: "FakeTransport does not script attach")
    }

    package func startAgent(_ request: AgentLaunchRequest) async throws -> Agent {
        throw TransportError.channelFailed(detail: "FakeTransport does not script agent starts")
    }

    package func startAgentInNewWorktree(
        _ request: AgentLaunchRequest, worktree: WorktreeSpec
    ) async throws -> Agent {
        throw TransportError.channelFailed(detail: "FakeTransport does not script agent starts")
    }

    package func startAgentInNewWorkspace(
        _ request: AgentLaunchRequest, workspace: NewWorkspaceSpec
    ) async throws -> Agent {
        throw TransportError.channelFailed(detail: "FakeTransport does not script agent starts")
    }

    package func closePane(_ params: PaneTarget) async throws {
        throw TransportError.channelFailed(detail: "FakeTransport does not script closes")
    }

    package func closeTab(_ params: TabTarget) async throws {
        throw TransportError.channelFailed(detail: "FakeTransport does not script closes")
    }

    package func focusAgent(_ target: AgentTarget) async throws {
        throw TransportError.channelFailed(detail: "FakeTransport does not script focus")
    }

    package func renameAgent(_ params: AgentRenameParams) async throws {
        throw TransportError.channelFailed(detail: "FakeTransport does not script renames")
    }

    package func renameWorkspace(_ params: WorkspaceRenameParams) async throws {
        throw TransportError.channelFailed(detail: "FakeTransport does not script renames")
    }

    package var isConnected: Bool {
        !isClosed
    }

    package func close() async throws {
        isClosed = true
    }
}

/// Scripted `TransportConnector` that replays the TOFU dance the real
/// validator performs — evaluate the presented key against the known-hosts
/// store, prompt via `confirmFirstConnect` when unknown, persist on trust —
/// so onboarding tests exercise the fingerprint flow without sshd.
package final actor FakeTransportConnector: TransportConnector {
    package enum Outcome: Sendable {
        case connectFails(TransportError)
        case connects(pingResult: Result<ServerInfo, TransportError>)
        /// The connect ignores cancellation for this long (an Overlay
        /// Network still coming up), then times out.
        case hangs(Duration)
    }

    private var outcome: Outcome
    /// The host key the fake "server" presents; nil skips host key
    /// evaluation entirely.
    private let presentedKeyBlob: Data?
    /// The key the first route's Jump Host presents, evaluated before the
    /// Host's under the Jump Host's endpoint; nil skips it.
    private let presentedJumpKeyBlob: Data?
    private let sessions: [HerdrSession]
    private let plugin: Result<HeelerPluginInstallation?, TransportError>?
    private let pluginSteps: FakePluginSteps
    private let core: ScriptedCoreHost?
    private let tmux: ScriptedTmuxHost?
    private let rex: ScriptedRexHost?
    package private(set) var capturedSettings: [SSHTransportSettings] = []
    package private(set) var transports: [FakeTransport] = []

    package init(
        outcome: Outcome, presentedKeyBlob: Data? = nil, presentedJumpKeyBlob: Data? = nil,
        sessions: [HerdrSession] = [],
        plugin: Result<HeelerPluginInstallation?, TransportError>? = nil,
        pluginSteps: FakePluginSteps = FakePluginSteps(),
        core: ScriptedCoreHost? = nil,
        tmux: ScriptedTmuxHost? = nil,
        rex: ScriptedRexHost? = nil
    ) {
        self.core = core
        self.tmux = tmux
        self.rex = rex
        self.outcome = outcome
        self.presentedKeyBlob = presentedKeyBlob
        self.presentedJumpKeyBlob = presentedJumpKeyBlob
        self.sessions = sessions
        self.plugin = plugin
        self.pluginSteps = pluginSteps
    }

    /// The Host changes between checks: it goes out of reach, say.
    package func setOutcome(_ outcome: Outcome) {
        self.outcome = outcome
    }

    /// The real framed transport over a scripted Host, for this Host's session.
    package func connectCore(settings: SSHTransportSettings) async throws -> any HerdrCoreTransport {
        capturedSettings.append(settings)
        switch outcome {
        case .connectFails(let error):
            throw error
        case .hangs(let duration):
            await Task.detached { try? await Task.sleep(for: duration) }.value
            throw TransportError.timedOut
        case .connects:
            break
        }
        guard let core else {
            throw TransportError.hostFeatureUnavailable(feature: "Herdr Core Hosts")
        }
        return core.transport(session: settings.coreSessionName)
    }

    package func connectForDetection(
        settings: SSHTransportSettings
    ) async throws -> any ServerKindDetectionConnection {
        capturedSettings.append(settings)
        try await evaluateJumpHostKey(settings: settings)
        if let presentedKeyBlob {
            try await evaluateHostKey(
                HostKeyFingerprint(publicKeyBlob: presentedKeyBlob), settings: settings)
        }
        switch outcome {
        case .connectFails(let error):
            throw error
        case .hangs(let duration):
            await Task.detached { try? await Task.sleep(for: duration) }.value
            throw TransportError.timedOut
        case .connects:
            break
        }
        if let tmux, core == nil { return tmux }
        guard let core else {
            throw TransportError.hostFeatureUnavailable(feature: "Server Kind detection")
        }
        return core
    }

    /// The real tmux transport over a scripted Host, for this Host's socket.
    package func connectTmux(settings: SSHTransportSettings) async throws -> any TmuxTransport {
        capturedSettings.append(settings)
        switch outcome {
        case .connectFails(let error):
            throw error
        case .hangs(let duration):
            await Task.detached { try? await Task.sleep(for: duration) }.value
            throw TransportError.timedOut
        case .connects:
            break
        }
        guard let tmux else {
            throw TransportError.hostFeatureUnavailable(feature: "Tmux Hosts")
        }
        return await tmux.transport(socketName: settings.tmuxSocketName, storedPaths: settings.tmuxPaths)
    }

    /// The real Rex transport over a scripted Host, for this Host's socket.
    package func connectRex(
        settings: SSHTransportSettings, resuming previous: RexControlLink?
    ) async throws -> any RexTransport {
        capturedSettings.append(settings)
        switch outcome {
        case .connectFails(let error):
            throw error
        case .hangs(let duration):
            await Task.detached { try? await Task.sleep(for: duration) }.value
            throw TransportError.timedOut
        case .connects:
            break
        }
        guard let rex else {
            throw TransportError.hostFeatureUnavailable(feature: "Rex Hosts")
        }
        return try await RexSSHTransport.connect(
            over: rex, socket: settings.rexSocket, resuming: previous, options: .testing)
    }

    package func connect(settings: SSHTransportSettings) async throws -> any Transport {
        capturedSettings.append(settings)
        try await evaluateJumpHostKey(settings: settings)
        if let presentedKeyBlob {
            try await evaluateHostKey(
                HostKeyFingerprint(publicKeyBlob: presentedKeyBlob), settings: settings)
        }
        switch outcome {
        case .connectFails(let error):
            throw error
        case .hangs(let duration):
            await Task.detached { try? await Task.sleep(for: duration) }.value
            throw TransportError.timedOut
        case .connects(let pingResult):
            let transport = FakeTransport(
                pingResult: pingResult, sessions: sessions, plugin: plugin,
                pluginSteps: pluginSteps)
            transports.append(transport)
            return transport
        }
    }

    /// The first route's Jump Host shows its key before the Host does. Its
    /// trust is kept by the endpoint dialled: a key not seen there is asked
    /// about, a changed one refused, and either failure names the Jump Host.
    private func evaluateJumpHostKey(settings: SSHTransportSettings) async throws {
        guard let presentedJumpKeyBlob, let jump = settings.routes.first?.jump else { return }
        let presented = HostKeyFingerprint(publicKeyBlob: presentedJumpKeyBlob)
        let policy = settings.hostKeyPolicy
        if let known = await policy.knownHosts.fingerprint(host: jump.host, port: jump.port) {
            guard known == presented else {
                throw TransportError.jumpHostFailed(
                    .hostKeyMismatch(known: known, presented: presented))
            }
            return
        }
        let candidate = HostKeyCandidate(host: jump.host, port: jump.port, fingerprint: presented)
        guard await policy.confirmFirstConnect(candidate) else {
            throw TransportError.jumpHostFailed(.hostKeyRejected(presented: presented))
        }
        await policy.knownHosts.setFingerprint(presented, host: jump.host, port: jump.port)
    }

    /// Mirrors `HeelerSSHHostKeyVerifier.verify` at the policy level,
    /// including a catalog Host adopting its endpoint's pre-Routes trust.
    private func evaluateHostKey(
        _ fingerprint: HostKeyFingerprint, settings: SSHTransportSettings
    ) async throws {
        let policy = settings.hostKeyPolicy
        let key = settings.hostKeyTrust.storageKey(host: settings.host, port: settings.port)
        if settings.hostKeyTrust != .endpoint,
           await policy.knownHosts.fingerprints(host: key.host, port: key.port).isEmpty
        {
            for adopted in await policy.knownHosts.fingerprints(
                host: settings.host, port: settings.port)
            {
                await policy.knownHosts.setFingerprint(adopted, host: key.host, port: key.port)
            }
        }
        if let known = await policy.knownHosts.fingerprint(host: key.host, port: key.port) {
            guard known == fingerprint else {
                throw TransportError.hostKeyMismatch(known: known, presented: fingerprint)
            }
            return
        }
        let candidate = HostKeyCandidate(
            host: settings.host, port: settings.port, fingerprint: fingerprint)
        guard await policy.confirmFirstConnect(candidate) else {
            throw TransportError.hostKeyRejected(presented: fingerprint)
        }
        await policy.knownHosts.setFingerprint(fingerprint, host: key.host, port: key.port)
    }
}

/// How a `FakeTransport` answers plugin steps, by the step's index on
/// that connection: the plugin a step leaves on the Host, and the error it
/// throws after. `branchVersion` answers the plugin branch read.
package struct FakePluginSteps: Sendable {
    package var pluginAfterStep: [Int: Result<HeelerPluginInstallation?, TransportError>] = [:]
    package var failures: [Int: any Error] = [:]
    package var branchVersion: Result<PluginVersion, any Error> = .success(HeelerPluginCompatibility.bundled)

    package init(
        pluginAfterStep: [Int: Result<HeelerPluginInstallation?, TransportError>] = [:],
        failures: [Int: any Error] = [:],
        branchVersion: Result<PluginVersion, any Error> = .success(HeelerPluginCompatibility.bundled)
    ) {
        self.pluginAfterStep = pluginAfterStep
        self.failures = failures
        self.branchVersion = branchVersion
    }
}

extension KnownHostsStore {
    /// The fingerprint trusted for `host` itself, whichever route reached it.
    package func fingerprint(trustedFor host: HeelerCore.Host) async -> HostKeyFingerprint? {
        let key = HostKeyTrust.hostKey(host.id)
        return await fingerprint(host: key.host, port: key.port)
    }
}
