import SwiftUI

struct MissingAgentPresentation: Equatable {
    enum Cause: Hashable {
        case hostSuspended
        case hostConnecting
        case hostReconnecting
        case hostFailed
        case hostLoadingAgents
        case paneGone
    }

    enum RenderingMode: Equatable {
        case progress
        case staticUnavailable
    }

    let cause: Cause
    let title: String
    let systemImage: String
    let message: String

    var renderingMode: RenderingMode {
        switch cause {
        case .hostConnecting, .hostReconnecting, .hostLoadingAgents:
            .progress
        case .hostSuspended, .hostFailed, .paneGone:
            .staticUnavailable
        }
    }

    var awaitsHost: Bool { cause != .paneGone }

    init(
        agentID: ConsoleAgent.ID,
        hostStatuses: [Host.ID: EventsSessionStatus],
        hosts: [Host],
        hostsAwaitingSnapshot: Set<Host.ID> = [],
        panesAwaitingForeground: Set<ConsoleAgent.ID> = [],
        hostStandingFailures: [Host.ID: TransportError] = [:]
    ) {
        let host = hosts.first { $0.id == agentID.hostID }
        let hostName = host?.displayName
        let usesHerdrEndpoint = host?.herdrEndpoint != nil
        func named(_ text: String) -> String {
            hostName.map { "\($0): \(text)" } ?? text
        }
        func applyFailed(_ failure: TransportError) -> (
            Cause, String, String, String
        ) {
            (
                .hostFailed,
                String(localized: "Host Unavailable"),
                failure.isHostKeySecurityFailure
                    ? "exclamationmark.shield.fill" : "exclamationmark.triangle.fill",
                named(failure.presentation(usesHerdrEndpoint: usesHerdrEndpoint).message)
            )
        }
        let hostStatus = hostStatuses[agentID.hostID]
        let standingFailure = hostStandingFailures[agentID.hostID]
        switch hostStatus {
        case .suspended:
            cause = .hostSuspended
            title = String(localized: "Connection Paused")
            systemImage = "pause.circle"
            message = named(String(localized: "The connection is paused until Heeler becomes active."))
        case .connecting:
            if let standingFailure {
                (cause, title, systemImage, message) = applyFailed(standingFailure)
            } else {
                cause = .hostConnecting
                title = String(localized: "Connecting…")
                systemImage = "dot.radiowaves.left.and.right"
                message = named(String(localized: "Opening the connection."))
            }
        case .reconnecting(_, _, let failure):
            cause = .hostReconnecting
            title = String(localized: "Reconnecting…")
            systemImage = "arrow.trianglehead.2.clockwise"
            message = named(failure.presentation.summary)
        case .failed(let failure):
            (cause, title, systemImage, message) = applyFailed(failure)
        case .connected:
            if hostsAwaitingSnapshot.contains(agentID.hostID) || panesAwaitingForeground.contains(agentID) {
                cause = .hostLoadingAgents
                title = String(localized: "Loading Agents…")
                systemImage = "hourglass"
                message = named(String(localized: "Fetching the latest Agents."))
            } else {
                cause = .paneGone
                title = String(localized: "Agent Gone")
                systemImage = "rectangle.on.rectangle.slash"
                message = Self.paneGoneMessage
            }
        case .ended, nil:
            cause = .paneGone
            title = String(localized: "Agent Gone")
            systemImage = "rectangle.on.rectangle.slash"
            message = Self.unreportedMessage
        }
    }

    static let paneGoneMessage =
        String(localized: "The Agent in this pane has exited, or the pane was closed. It shows here again if an Agent starts in the pane.")

    static let unreportedMessage = String(localized: "This Agent's pane is no longer reported.")

    @MainActor
    init(agentID: ConsoleAgent.ID, console: ConsoleStore, hosts: HostStore) {
        self.init(
            agentID: agentID,
            hostStatuses: console.hostStatuses,
            hosts: hosts.consoleHosts,
            hostsAwaitingSnapshot: console.hostsAwaitingSnapshot,
            panesAwaitingForeground: console.panesAwaitingForeground,
            hostStandingFailures: console.hostStandingFailures)
    }
}

struct ConsoleHostSectionHeaderView: View {
    let presentation: ConsoleHostSectionHeaderPresentation
    var hasPartialServerFailure = false
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 8) {
                HostStatusGlyph(tone: presentation.readiness.tone)
                Text(presentation.hostName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(presentation.readiness.nameEmphasis.color)
                    .lineLimit(1)
                if presentation.readiness.tone != .connected {
                    Text(presentation.readiness.text)
                        .font(.footnote)
                        .foregroundStyle(presentation.readiness.tone.tint)
                        .lineLimit(1)
                } else if hasPartialServerFailure {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(HostConnectionTone.warning.tint)
                        .accessibilityHidden(true)
                }
                Spacer(minLength: 0)
                if presentation.showsStatusPills {
                    ConsoleHostStatusCountPills(items: presentation.statusItems)
                        .accessibilityHidden(true)
                }
                Image(systemName: presentation.disclosureSystemImage)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.secondary)
                    .frame(width: 12, alignment: .center)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
            .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            hasPartialServerFailure && presentation.readiness.tone == .connected
                ? String(localized: "\(presentation.accessibilityLabel), server issue")
                : presentation.accessibilityLabel)
        .accessibilityValue(presentation.accessibilityValue)
        .accessibilityHint(presentation.accessibilityHint)
        .accessibilityAddTraits(.isHeader)
    }
}

struct AgentDetailStage {
    let isVisible: () -> Bool
    let terminalAccess: () -> HostTerminalAccess

    func isOnStage() -> Bool {
        isVisible() && terminalAccess() == .holds
    }
}

extension AgentDetailStage {
    @MainActor
    init(
        isVisible: @escaping () -> Bool,
        hostID: Host.ID,
        console: ConsoleStore,
        sceneRouting: AgentSceneRouting?
    ) {
        self.init(
            isVisible: isVisible,
            terminalAccess: {
                console.capabilities(for: hostID)
                    .terminalAccess(sceneRouting?.terminalAccess(for: hostID))
            })
    }
}

struct ConsoleHostStatusCountPills: View {
    let items: [ConsoleHostAgentStatusCount]
    var wraps = false

    var body: some View {
        if wraps {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 5) { pills }
                VStack(alignment: .leading, spacing: 4) { pills }
            }
        } else {
            HStack(spacing: 5) { pills }
        }
    }

    private var pills: some View {
        ForEach(items) { @Sendable item in
            Text(item.text)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Color(item.status.inkUIColor))
                .fixedSize()
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    Color(item.status.tintUIColor).opacity(0.15),
                    in: Capsule())
        }
    }
}

struct ConsoleRowBuilderStamp: Equatable {
    let console: ObjectIdentifier
    let hosts: ObjectIdentifier
    let horizontalSizeClass: UserInterfaceSizeClass?
    let colorScheme: ColorScheme
    let reduceMotion: Bool
    let dynamicTypeSize: DynamicTypeSize
    let supportsMultipleWindows: Bool
    let hasSceneRouting: Bool
}

struct ConsoleDetailBuilderStamp: Equatable {
    let console: ObjectIdentifier
    let hosts: ObjectIdentifier
    let terminalThemes: ObjectIdentifier
    let inputMode: ObjectIdentifier
    let detailSurface: ObjectIdentifier
    let activity: ObjectIdentifier
    let currentTab: ConsoleTab
    let horizontalSizeClass: UserInterfaceSizeClass?
    let colorScheme: ColorScheme
    let themeAppearance: ColorScheme
    let reduceMotion: Bool
    let dynamicTypeSize: DynamicTypeSize
    let scenePhase: ScenePhase
    let supportsMultipleWindows: Bool
    let hasSceneRouting: Bool
    let shellRoute: AgentShellRoute?
}

@MainActor
final class ConsolePassTracker {
    private var lastRowStamp: ConsoleRowBuilderStamp?
    private var rowGeneration = 0
    private var lastDetailStamp: ConsoleDetailBuilderStamp?
    private var detailGeneration = 0

    func rowPass(for stamp: ConsoleRowBuilderStamp) -> Int {
        if lastRowStamp != stamp {
            lastRowStamp = stamp
            rowGeneration &+= 1
        }
        return rowGeneration
    }

    func detailPass(for stamp: ConsoleDetailBuilderStamp) -> Int {
        if lastDetailStamp != stamp {
            lastDetailStamp = stamp
            detailGeneration &+= 1
        }
        return detailGeneration
    }
}

struct ConsoleAgentRowDisplay: Equatable, Sendable {
    let id: ConsoleAgent.ID
    let terminalID: String
    let kind: String
    let displayName: String
    let status: AgentStatus
    let hostName: String
    let workspaceID: String
    let workspaceLabel: String?
    let directory: String?
    let cwd: String
    let checkout: RepositoryCheckout?
    let presentation: AgentCardPresentation
    let offersHandOff: Bool
    let closeActionTitle: String
}

struct ConsoleAgentRowKey: Equatable, Sendable {
    let pass: Int
    let agent: ConsoleAgent
    let display: ConsoleAgentRowDisplay
    let qualifier: String?
    let saved: HostReadiness?
    let layout: AgentRowLayout
    let isPinned: Bool
    let isSelected: Bool
    let isShownInWindow: Bool
    let renamesTitle: Bool
    let offers: ConsoleAgentRowOffers

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.pass == rhs.pass
            && lhs.display == rhs.display
            && lhs.qualifier == rhs.qualifier
            && lhs.saved == rhs.saved
            && lhs.layout.rowGap == rhs.layout.rowGap
            && lhs.isPinned == rhs.isPinned
            && lhs.isSelected == rhs.isSelected
            && lhs.isShownInWindow == rhs.isShownInWindow
            && lhs.renamesTitle == rhs.renamesTitle
            && lhs.offers == rhs.offers
    }

    static func makeForTesting(
        _ agent: ConsoleAgent,
        pass: Int = 1,
        layout: AgentRowLayout = .consoleDefault,
        qualifier: String? = nil,
        isPinned: Bool = false,
        isSelected: Bool = false
    ) -> Self {
        let presentation = AgentCardPresentation(
            agent: agent, layout: layout, hiding: [], leadsWithMark: true)
        let display = ConsoleAgentRowDisplay(
            id: agent.id,
            terminalID: agent.agent.terminalID,
            kind: agent.agent.kind,
            displayName: agent.agent.displayName,
            status: agent.agent.status,
            hostName: agent.hostName,
            workspaceID: agent.agent.workspaceID,
            workspaceLabel: agent.workspaceLabel,
            directory: agent.directory,
            cwd: agent.agent.cwd,
            checkout: agent.repositoryCheckout,
            presentation: presentation,
            offersHandOff: false,
            closeActionTitle: TerminalCloseScope.tab.actionTitle)
        return Self(
            pass: pass,
            agent: agent,
            display: display,
            qualifier: qualifier,
            saved: nil,
            layout: layout,
            isPinned: isPinned,
            isSelected: isSelected,
            isShownInWindow: isSelected,
            renamesTitle: false,
            offers: ConsoleAgentRowOffers(opensInNewWindow: false, closes: true))
    }
}

struct ConsoleAgentDetailKey: Equatable, Sendable {
    let pass: Int
    let tab: ConsoleTab
    let agent: ConsoleAgent
    let hosts: [Host]
    let repeatLandings: Int
    let session: ObjectIdentifier
    let opening: Int
}

struct ConsoleWorkspaceRowKey: Equatable, Sendable {
    struct PlacedGeometry: Equatable, Sendable {
        let id: ConsoleWorkspaceCard.Placed.ID
        let rule: ConsoleWorkspaceCard.Rule
        let isFirst: Bool
        let isLast: Bool
        let followsHeader: Bool
    }

    struct FoldState: Equatable, Sendable {
        let isLeaving: Bool
        let isRevealing: Bool
        let delay: Double
    }

    struct CheckoutSummarySlice: Equatable, Sendable {
        let id: ConsoleWorkspaceSection.ID
        let title: ConsoleCheckoutTitle
        let checkout: RepositoryCheckout?
        let statuses: [AgentStatus]
        let accessibilityText: String
    }

    enum Slice: Equatable, Sendable {
        case header(
            title: String,
            subtitle: String,
            agentCount: Int,
            isCollapsed: Bool,
            accessibilityValue: String,
            checkouts: [CheckoutSummarySlice])
        case summary(
            statusItems: [ConsoleHostAgentStatusCount],
            checkouts: [CheckoutSummarySlice])
        case checkout(
            sectionID: ConsoleWorkspaceSection.ID,
            isNested: Bool,
            isCollapsed: Bool,
            checkout: RepositoryCheckout?,
            title: ConsoleCheckoutTitle,
            agentCount: Int,
            collapsedStatuses: [AgentStatus],
            accessibilityValue: String)
        case agent(
            display: ConsoleAgentRowDisplay,
            standsAlone: Bool,
            isRepository: Bool,
            headingTitle: ConsoleCheckoutTitle?,
            sectionCheckout: RepositoryCheckout?,
            qualifier: String?,
            saved: HostReadiness?,
            rowGap: Int,
            isPinned: Bool,
            isSelected: Bool,
            isShownInWindow: Bool,
            renamesTitle: Bool,
            offers: ConsoleAgentRowOffers,
            newAgentOrigin: StartAgentStore.LaunchOrigin?)
    }

    let pass: Int
    let placed: ConsoleWorkspaceCard.Placed
    let card: ConsoleWorkspaceCard
    let geometry: PlacedGeometry
    let foldState: FoldState
    let slice: Slice
    var collapsedSummaries: [ConsoleCheckoutSummary] = []
    var resolvedCheckoutTitle: ConsoleCheckoutTitle?
    var agentPresentation: AgentCardPresentation?
    var qualifier: String?
    var saved: HostReadiness?
    var layout: AgentRowLayout?
    var isPinned = false
    var isSelected = false
    var isShownInWindow = false
    var renamesTitle = false
    var offers: ConsoleAgentRowOffers?
    var newAgentOrigin: StartAgentStore.LaunchOrigin?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.pass == rhs.pass
            && lhs.geometry == rhs.geometry
            && lhs.foldState == rhs.foldState
            && lhs.slice == rhs.slice
    }

    static func makeAgentKeysForTesting(
        in card: ConsoleWorkspaceCard,
        pass: Int = 1,
        layout: AgentRowLayout = .consoleDefault
    ) -> [ConsoleAgent.ID: Self] {
        var result: [ConsoleAgent.ID: Self] = [:]
        for placed in card.rows {
            guard case .agent(let agent, let section, let standsAlone) = placed.row else { continue }
            let showsHost = standsAlone && !card.isRepository
            let hiddenTokens = ConsoleWorkspaceCard.hiddenTokens(
                for: agent, checkoutPath: section.checkout?.checkoutPath, showsHost: showsHost)
            let presentation = AgentCardPresentation(
                agent: agent, layout: layout, hiding: hiddenTokens, leadsWithMark: true)
            let display = ConsoleAgentRowDisplay(
                id: agent.id,
                terminalID: agent.agent.terminalID,
                kind: agent.agent.kind,
                displayName: agent.agent.displayName,
                status: agent.agent.status,
                hostName: agent.hostName,
                workspaceID: agent.agent.workspaceID,
                workspaceLabel: agent.workspaceLabel,
                directory: agent.directory,
                cwd: agent.agent.cwd,
                checkout: agent.repositoryCheckout,
                presentation: presentation,
                offersHandOff: false,
                closeActionTitle: TerminalCloseScope.tab.actionTitle)
            let headingTitle = standsAlone ? ConsoleCheckoutTitle(title: section.title) : nil
            let offers = ConsoleAgentRowOffers(opensInNewWindow: false, closes: true)
            result[agent.id] = Self(
                pass: pass,
                placed: placed,
                card: card,
                geometry: PlacedGeometry(
                    id: placed.id,
                    rule: placed.rule,
                    isFirst: placed.isFirst,
                    isLast: placed.isLast,
                    followsHeader: placed.followsHeader),
                foldState: FoldState(isLeaving: false, isRevealing: false, delay: 0),
                slice: .agent(
                    display: display,
                    standsAlone: standsAlone,
                    isRepository: card.isRepository,
                    headingTitle: headingTitle,
                    sectionCheckout: section.checkout,
                    qualifier: nil,
                    saved: nil,
                    rowGap: layout.rowGap,
                    isPinned: false,
                    isSelected: false,
                    isShownInWindow: false,
                    renamesTitle: false,
                    offers: offers,
                    newAgentOrigin: nil),
                resolvedCheckoutTitle: headingTitle,
                agentPresentation: presentation,
                layout: layout,
                offers: offers)
        }
        return result
    }
}

@MainActor
final class CompactPop {
    struct Leaving {
        let tab: ConsoleTab
        let detail: ConsoleSelection
    }

    var leaving: Leaving?
}

enum ConsoleSelection: Hashable {
    case agent(ConsoleAgent.ID)
    case terminal(ConsoleTerminal.ID)
    indirect case leftBehind(ConsoleSelection)
}

struct ConsoleDetailIdentity: Hashable {
    let shown: ConsoleSelection
    let opening: Int
}

struct StartAgentRequest: Identifiable {
    let id = UUID()
    var origin: StartAgentStore.LaunchOrigin?
}

enum ParkedSelection {
    case agent(ConsoleAgent.ID)
    case terminal(ConsoleTerminal)

    var selection: ConsoleSelection {
        switch self {
        case .agent(let id): .agent(id)
        case .terminal(let terminal): .terminal(terminal.id)
        }
    }
}
