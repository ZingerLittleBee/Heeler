import Foundation
import HeelerChatCore
import HeelerCore
import HeelerExtensionCore

package struct HostRuntimeState {
    package enum SnapshotPhase: Equatable, Sendable {
        case ready
        case awaitingInitial
        case awaitingFresh
        case awaitingInitialAndFresh

        package var isAwaitingInitial: Bool {
            switch self {
            case .awaitingInitial, .awaitingInitialAndFresh: true
            case .ready, .awaitingFresh: false
            }
        }

        package var isAwaitingFresh: Bool {
            switch self {
            case .awaitingFresh, .awaitingInitialAndFresh: true
            case .ready, .awaitingInitial: false
            }
        }

        package init(awaitingInitial: Bool, awaitingFresh: Bool) {
            switch (awaitingInitial, awaitingFresh) {
            case (true, true): self = .awaitingInitialAndFresh
            case (true, false): self = .awaitingInitial
            case (false, true): self = .awaitingFresh
            case (false, false): self = .ready
            }
        }
    }

    package struct CachedAgyModels: Equatable, Sendable {
        package var generation: UInt64
        package var models: [AgyModelCatalog.Choice]

        package init(generation: UInt64, models: [AgyModelCatalog.Choice]) {
            self.generation = generation
            self.models = models
        }
    }

    /// What the Host last reported of its Agent kinds and Templates, so New
    /// Agent opens on it while it asks again. It lives as long as the
    /// projection, so it outlives a connection replaced on a return from the
    /// background. A memory warning drops its answers, and a Host that dropped what
    /// detection told it (`agentDetectionRevision`) no longer offers its kinds.
    package struct AgentDetection: Sendable {
        /// Nil until the Host has answered for its kinds.
        package var kinds: [SupportedAgentKind]?
        /// The projection's `agentDetectionRevision` when the kinds landed.
        package var revision: UInt64 = 0
        package var templates: [AgentTemplate] = []
        /// Which ask each answer came from, so that one asked earlier never
        /// replaces one asked later, on the same connection or an older one.
        package var kindsAsk: UInt64 = 0
        package var templatesAsk: UInt64 = 0

        package init() {}
    }

    package var projection: any ConsoleHostProjection
    package var status: EventsSessionStatus?
    package var standingFailure: TransportError?
    package var latency: Duration?
    package var isCheckingConnection: Bool = false
    package var routeID: HostRoute.ID?
    package var syncError: String?
    package var coreEnvironmentNotice: HerdrCoreEnvironmentNotice?
    package var connectionGeneration: UInt64?
    package var snapshotPhase: SnapshotPhase = .ready
    package var workspaces: [ConsoleWorkspace]?
    package var workspaceFallbackDirectories: [String: String]?
    package var platform: HostPlatform?
    package var homeDirectory: String?
    package var desktopAppNaming: HerdrAppNaming?
    package var coreKernel: String?
    package var core: String?
    package var capabilities: HostCapabilities?
    package var isInRecoveryGrace: Bool = false
    package var savedWorkspaceStructure: [ChatCachedWorkspace]?
    package var platformGeneration: UInt64?
    package var agyModelsCache: CachedAgyModels?
    package var agentDetection: AgentDetection?
    package var accountDirectoriesRevision: UInt64 = 0
    package var gitExecGate: GitExecGate

    package init(
        projection: any ConsoleHostProjection,
        gitExecGate: GitExecGate = GitExecGate()
    ) {
        self.projection = projection
        self.gitExecGate = gitExecGate
    }
}
