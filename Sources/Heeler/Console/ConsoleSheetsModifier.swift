import GameController
import SwiftUI
import UIKit
import HeelerCore
import HeelerDomain

struct ConsoleConnectionDetailRequest: Identifiable, Equatable {
    let id: Host.ID
    var lastFailure: TransportError?
}

struct ConsoleHostsTabRequest {
    let id = UUID()
    var hostID: Host.ID?
    var showsSetupGuide = false
    var initialAction: HostSetupGuideAction? = nil
    var opensHostHelper = false
    var showsSettings = false
    let origin: ConsoleTab?
}

enum ConsoleActiveSheet: Identifiable {
    enum Kind: Equatable {
        case titleRename
        case tabRename
        case movePane
        case handOff
        case gitHubSend
        case gitHubWrite
        case startAgent
        case resumeConversation
        case stashes
        case stash
        case newTerminal
        case connectionDetail
        case hostIssues
        case hosts
        case settings
    }

    case titleRename(AgentTitleRenameStore)
    case tabRename(TabRenameRequest)
    case movePane(MovePaneRequest)
    case handOff(HandOffRequest)
    case gitHubSend(GitHubSendRequest)
    case gitHubWrite(GitHubWriteSheetRequest)
    case startAgent(StartAgentRequest)
    case resumeConversation
    case stashes
    case stash(StashRequest)
    case newTerminal
    case connectionDetail(ConsoleConnectionDetailRequest)
    case hostIssues
    case hosts
    case settings

    var kind: Kind {
        switch self {
        case .titleRename: .titleRename
        case .tabRename: .tabRename
        case .movePane: .movePane
        case .handOff: .handOff
        case .gitHubSend: .gitHubSend
        case .gitHubWrite: .gitHubWrite
        case .startAgent: .startAgent
        case .resumeConversation: .resumeConversation
        case .stashes: .stashes
        case .stash: .stash
        case .newTerminal: .newTerminal
        case .connectionDetail: .connectionDetail
        case .hostIssues: .hostIssues
        case .hosts: .hosts
        case .settings: .settings
        }
    }

    var id: String {
        switch self {
        case .titleRename(let store): "titleRename-\(store.id.uuidString)"
        case .tabRename(let request): "tabRename-\(request.hostID.uuidString)-\(request.tabID)"
        case .movePane(let request): "movePane-\(request.hostID.uuidString)-\(request.paneID)"
        case .handOff(let request): "handOff-\(request.source.hostID.uuidString)-\(request.source.agent.paneID)"
        case .gitHubSend(let request): "gitHubSend-\(request.id.uuidString)"
        case .gitHubWrite(let request): "gitHubWrite-\(request.id.uuidString)"
        case .startAgent(let request): "startAgent-\(request.id.uuidString)"
        case .resumeConversation: "resumeConversation"
        case .stashes: "stashes"
        case .stash(let request): "stash-\(request.id.uuidString)"
        case .newTerminal: "newTerminal"
        case .connectionDetail(let request): "connectionDetail-\(request.id.uuidString)"
        case .hostIssues: "hostIssues"
        case .hosts: "hosts"
        case .settings: "settings"
        }
    }
}

struct ConsoleBannerOverlay: View {
    let bannerStore: AgentNotificationBannerStore
    let onOpen: @MainActor (AgentNotificationTarget, Bool) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let banner = bannerStore.banner {
                AgentNotificationBannerView(
                    banner: banner,
                    onDismiss: { bannerStore.dismiss() }
                ) {
                    Task { @MainActor in
                        await bannerStore.open(banner) { target in
                            onOpen(target, banner.rexRecipient != nil)
                        }
                    }
                }
                .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .snappy, value: bannerStore.banner)
    }
}

struct ConsoleDeferredAuxiliaryHost: View {
    let deps: ConsoleDependencies
    let ui: ConsoleViewState
    let usesSidebarNavigation: Bool
    let currentTab: () -> ConsoleTab
    let shownListTab: () -> ConsoleTab
    let settingsUnderHosts: () -> Bool
    let isPresentingOverConsole: @MainActor () -> Bool
    let onPickFromList: (ConsoleSelection?) -> Void
    let onRouterPathChanged: ([ConsoleAgent.ID], [ConsoleAgent.ID]) -> Void
    let onRepeatLandings: () -> Void
    let onUsesSidebarChanged: (Bool) -> Void
    let onSelectTab: (ConsoleTab) -> Void
    let onSelectAgent: (ConsoleAgent.ID) -> Void
    let onOpenStartedAgent: (ConsoleAgent.ID) -> Void
    let onOpenStartedTerminal: (ConsoleTerminal) -> Void
    let onFollowMovedAgent: (MovePaneRequest, String) -> Void
    let onOpenUsage: (Host.ID) -> Void
    let onOpenHostFromSettings: (Host.ID, Bool) -> Void
    let onPresentHosts: (Host.ID?, Bool) -> Void
    let onReconnectHost: @MainActor @Sendable (Host.ID) async -> Void
    let onReconnectMachine: @MainActor @Sendable (HostMachine) async -> Void
    let onRetryConnection: @MainActor @Sendable (Host.ID) async -> Void
    let onStopConnecting: @MainActor @Sendable (Host.ID) async -> Void
    let onLeaveUsage: () -> Void
    let onLeaveGitHub: () -> Void
    let onMoveSettings: (Bool) -> Void
    let onCloseAgent: (ConsoleAgent) -> Void
    let onRemoveSavedChat: (ConsoleAgent) -> Void
    let onWhatsNewAction: @MainActor (WhatsNewAction) -> Void

    var body: some View {
        if ui.didMountAuxiliaryHosts
            || ui.hasActiveAuxiliaryPresentation(router: deps.notificationRouter, console: deps.console)
        {
            ConsoleAuxiliaryHosts(
                deps: deps,
                ui: ui,
                usesSidebarNavigation: usesSidebarNavigation,
                currentTab: currentTab,
                shownListTab: shownListTab(),
                settingsUnderHosts: settingsUnderHosts(),
                isPresentingOverConsole: isPresentingOverConsole,
                onPickFromList: onPickFromList,
                onRouterPathChanged: onRouterPathChanged,
                onRepeatLandings: onRepeatLandings,
                onUsesSidebarChanged: onUsesSidebarChanged,
                onSelectTab: onSelectTab,
                onSelectAgent: onSelectAgent,
                onOpenStartedAgent: onOpenStartedAgent,
                onOpenStartedTerminal: onOpenStartedTerminal,
                onFollowMovedAgent: onFollowMovedAgent,
                onOpenUsage: onOpenUsage,
                onOpenHostFromSettings: onOpenHostFromSettings,
                onPresentHosts: onPresentHosts,
                onReconnectHost: onReconnectHost,
                onReconnectMachine: onReconnectMachine,
                onRetryConnection: onRetryConnection,
                onStopConnecting: onStopConnecting,
                onLeaveUsage: onLeaveUsage,
                onLeaveGitHub: onLeaveGitHub,
                onMoveSettings: onMoveSettings,
                onCloseAgent: onCloseAgent,
                onRemoveSavedChat: onRemoveSavedChat,
                onWhatsNewAction: onWhatsNewAction)
            .onAppear {
                if !ui.didMountAuxiliaryHosts {
                    ui.didMountAuxiliaryHosts = true
                }
            }
        } else {
            Color.clear
                .task {
                    await Task.yield()
                    ui.didMountAuxiliaryHosts = true
                }
        }
    }
}

struct ConsoleAuxiliaryHosts: View {
    let deps: ConsoleDependencies
    let ui: ConsoleViewState
    let usesSidebarNavigation: Bool
    let currentTab: () -> ConsoleTab
    let shownListTab: ConsoleTab
    let settingsUnderHosts: Bool
    let isPresentingOverConsole: @MainActor () -> Bool
    let onPickFromList: (ConsoleSelection?) -> Void
    let onRouterPathChanged: ([ConsoleAgent.ID], [ConsoleAgent.ID]) -> Void
    let onRepeatLandings: () -> Void
    let onUsesSidebarChanged: (Bool) -> Void
    let onSelectTab: (ConsoleTab) -> Void
    let onSelectAgent: (ConsoleAgent.ID) -> Void
    let onOpenStartedAgent: (ConsoleAgent.ID) -> Void
    let onOpenStartedTerminal: (ConsoleTerminal) -> Void
    let onFollowMovedAgent: (MovePaneRequest, String) -> Void
    let onOpenUsage: (Host.ID) -> Void
    let onOpenHostFromSettings: (Host.ID, Bool) -> Void
    let onPresentHosts: (Host.ID?, Bool) -> Void
    let onReconnectHost: @MainActor @Sendable (Host.ID) async -> Void
    let onReconnectMachine: @MainActor @Sendable (HostMachine) async -> Void
    let onRetryConnection: @MainActor @Sendable (Host.ID) async -> Void
    let onStopConnecting: @MainActor @Sendable (Host.ID) async -> Void
    let onLeaveUsage: () -> Void
    let onLeaveGitHub: () -> Void
    let onMoveSettings: (Bool) -> Void
    let onCloseAgent: (ConsoleAgent) -> Void
    let onRemoveSavedChat: (ConsoleAgent) -> Void
    let onWhatsNewAction: @MainActor (WhatsNewAction) -> Void

    @State private var sheetActions = ConsoleSheetActions()

    var body: some View {
        let _ = updateSheetActions()
        ZStack {
            ConsoleSheetHost(deps: deps, ui: ui, shownListTab: shownListTab, actions: sheetActions)
            ConsoleAlertsHost(
                console: deps.console,
                ui: ui,
                onCloseAgent: onCloseAgent,
                onRemoveSavedChat: onRemoveSavedChat)
            ConsoleNavigationObservers(
                deps: deps,
                ui: ui,
                usesSidebarNavigation: usesSidebarNavigation,
                currentTab: currentTab,
                onPickFromList: onPickFromList,
                onRouterPathChanged: onRouterPathChanged,
                onRepeatLandings: onRepeatLandings,
                onUsesSidebarChanged: onUsesSidebarChanged,
                onLeaveUsage: onLeaveUsage,
                onLeaveGitHub: onLeaveGitHub,
                onMoveSettings: onMoveSettings)
            ConsoleHostIssuesResetHost(hosts: deps.hosts, console: deps.console, ui: ui)
            ConsoleHostUpdatesHost(
                ui: ui,
                notificationRouter: deps.notificationRouter,
                usesSidebarNavigation: usesSidebarNavigation,
                isPresentingOverConsole: isPresentingOverConsole)
            ConsoleWhatsNewHost(
                hosts: deps.hosts,
                console: deps.console,
                ui: ui,
                notificationRouter: deps.notificationRouter,
                usesSidebarNavigation: usesSidebarNavigation,
                currentTab: currentTab,
                isPresentingOverConsole: isPresentingOverConsole,
                onAction: onWhatsNewAction)
        }
    }

    private func updateSheetActions() {
        sheetActions.currentTab = currentTab
        sheetActions.onSelectTab = onSelectTab
        sheetActions.onSelectAgent = onSelectAgent
        sheetActions.onOpenStartedAgent = onOpenStartedAgent
        sheetActions.onOpenStartedTerminal = onOpenStartedTerminal
        sheetActions.onFollowMovedAgent = onFollowMovedAgent
        sheetActions.onOpenUsage = onOpenUsage
        sheetActions.onOpenHostFromSettings = onOpenHostFromSettings
        sheetActions.onPresentHosts = onPresentHosts
        sheetActions.onReconnectHost = onReconnectHost
        sheetActions.onReconnectMachine = onReconnectMachine
        sheetActions.onRetryConnection = onRetryConnection
        sheetActions.onStopConnecting = onStopConnecting
    }
}

@MainActor
private final class ConsoleSheetActions {
    var currentTab: () -> ConsoleTab = { .agents }
    var onSelectTab: (ConsoleTab) -> Void = { _ in }
    var onSelectAgent: (ConsoleAgent.ID) -> Void = { _ in }
    var onOpenStartedAgent: (ConsoleAgent.ID) -> Void = { _ in }
    var onOpenStartedTerminal: (ConsoleTerminal) -> Void = { _ in }
    var onFollowMovedAgent: (MovePaneRequest, String) -> Void = { _, _ in }
    var onOpenUsage: (Host.ID) -> Void = { _ in }
    var onOpenHostFromSettings: (Host.ID, Bool) -> Void = { _, _ in }
    var onPresentHosts: (Host.ID?, Bool) -> Void = { _, _ in }
    var onReconnectHost: @MainActor @Sendable (Host.ID) async -> Void = { _ in }
    var onReconnectMachine: @MainActor @Sendable (HostMachine) async -> Void = { _ in }
    var onRetryConnection: @MainActor @Sendable (Host.ID) async -> Void = { _ in }
    var onStopConnecting: @MainActor @Sendable (Host.ID) async -> Void = { _ in }
}

private struct ConsoleSheetHost: View {
    let deps: ConsoleDependencies
    let ui: ConsoleViewState
    let shownListTab: ConsoleTab
    let actions: ConsoleSheetActions

    private var activeSheet: ConsoleActiveSheet? {
        if let store = ui.titleRename { return .titleRename(store) }
        if let request = ui.tabRename { return .tabRename(request) }
        if let request = ui.movePaneRequest { return .movePane(request) }
        if let request = ui.handOffRequest { return .handOff(request) }
        if let request = ui.gitHubSendRequest { return .gitHubSend(request) }
        if let request = ui.gitHubWriteRequest { return .gitHubWrite(request) }
        if let request = ui.startAgentRequest { return .startAgent(request) }
        if ui.isResumingConversation { return .resumeConversation }
        if ui.isShowingStashes { return .stashes }
        if let request = ui.stashRequest { return .stash(request) }
        if ui.isStartingTerminal { return .newTerminal }
        if let request = ui.connectionDetailRequest { return .connectionDetail(request) }
        if ui.isShowingHostIssues { return .hostIssues }
        if ui.isShowingHostsSheet { return .hosts }
        if ui.isShowingSettingsSheet { return .settings }
        return nil
    }

    private var activeSheetBinding: Binding<ConsoleActiveSheet?> {
        Binding(
            get: { activeSheet },
            set: { next in
                guard next == nil else { return }
                clearSheet(ui.lastPresentedSheetKind ?? activeSheet?.kind)
            })
    }

    var body: some View {
        Color.clear
            .sheet(item: activeSheetBinding, onDismiss: handleDismiss) { sheet in
                ConsoleSheetDestinationView(
                    sheet: sheet,
                    deps: deps,
                    ui: ui,
                    currentTab: { actions.currentTab() },
                    shownListTab: shownListTab,
                    onSelectTab: { actions.onSelectTab($0) },
                    onSelectAgent: { actions.onSelectAgent($0) },
                    onOpenStartedAgent: { actions.onOpenStartedAgent($0) },
                    onOpenStartedTerminal: { actions.onOpenStartedTerminal($0) },
                    onFollowMovedAgent: { actions.onFollowMovedAgent($0, $1) },
                    onOpenUsage: { actions.onOpenUsage($0) },
                    onOpenHostFromSettings: { actions.onOpenHostFromSettings($0, $1) },
                    onPresentHosts: { actions.onPresentHosts($0, $1) },
                    onReconnectHost: { await actions.onReconnectHost($0) },
                    onReconnectMachine: { await actions.onReconnectMachine($0) },
                    onRetryConnection: { await actions.onRetryConnection($0) },
                    onStopConnecting: { await actions.onStopConnecting($0) })
            }
    }

    private func clearSheet(_ kind: ConsoleActiveSheet.Kind?) {
        switch kind {
        case .titleRename: ui.titleRename = nil
        case .tabRename: ui.tabRename = nil
        case .movePane: ui.movePaneRequest = nil
        case .handOff: ui.handOffRequest = nil
        case .gitHubSend: ui.gitHubSendRequest = nil
        case .gitHubWrite: ui.gitHubWriteRequest = nil
        case .startAgent: ui.startAgentRequest = nil
        case .resumeConversation: ui.isResumingConversation = false
        case .stashes: ui.isShowingStashes = false
        case .stash: ui.stashRequest = nil
        case .newTerminal: ui.isStartingTerminal = false
        case .connectionDetail: ui.connectionDetailRequest = nil
        case .hostIssues: ui.isShowingHostIssues = false
        case .hosts: ui.isShowingHostsSheet = false
        case .settings: ui.isShowingSettingsSheet = false
        case nil: break
        }
    }

    private func handleDismiss() {
        let dismissed = ui.lastPresentedSheetKind
        ui.lastPresentedSheetKind = nil
        switch dismissed {
        case .newTerminal:
            ui.gitHubTerminalHostID = nil
        case .hosts:
            ui.hostsTabRequest = nil
        case .settings:
            if let pending = ui.pendingSettingsHost {
                ui.pendingSettingsHost = nil
                actions.onPresentHosts(pending.id, pending.opensHostHelper)
            }
        case .gitHubWrite:
            showNextGitHubWriteReport()
        default:
            break
        }
    }

    private func showNextGitHubWriteReport() {
        Task { @MainActor in
            let isSheetUp = ui.isConsoleSheetUp
            guard actions.currentTab() == .github, !isSheetUp, ui.gitHubWriteRequest == nil,
                let report = deps.console.gitHub.takeReport()
            else { return }
            ui.gitHubWriteRequest = GitHubWriteSheetRequest(
                host: report.host, item: report.result.item, kind: .result(report.result))
        }
    }
}

private struct ConsoleSheetDestinationView: View {
    let sheet: ConsoleActiveSheet
    let deps: ConsoleDependencies
    let ui: ConsoleViewState
    let currentTab: () -> ConsoleTab
    let shownListTab: ConsoleTab
    let onSelectTab: (ConsoleTab) -> Void
    let onSelectAgent: (ConsoleAgent.ID) -> Void
    let onOpenStartedAgent: (ConsoleAgent.ID) -> Void
    let onOpenStartedTerminal: (ConsoleTerminal) -> Void
    let onFollowMovedAgent: (MovePaneRequest, String) -> Void
    let onOpenUsage: (Host.ID) -> Void
    let onOpenHostFromSettings: (Host.ID, Bool) -> Void
    let onPresentHosts: (Host.ID?, Bool) -> Void
    let onReconnectHost: @MainActor @Sendable (Host.ID) async -> Void
    let onReconnectMachine: @MainActor @Sendable (HostMachine) async -> Void
    let onRetryConnection: @MainActor @Sendable (Host.ID) async -> Void
    let onStopConnecting: @MainActor @Sendable (Host.ID) async -> Void

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var sheetPresentation: ConsoleSheetPresentation {
        ConsoleSheetPresentation(horizontalSizeClass: horizontalSizeClass)
    }

    var body: some View {
        content
            .onAppear {
                ui.lastPresentedSheetKind = sheet.kind
            }
    }

    @ViewBuilder
    private var content: some View {
        switch sheet {
        case .titleRename(let store):
            AgentTitleRenameSheet(store: store)
                .modifier(ConsoleSheetPresentationModifier(presentation: sheetPresentation))
        case .tabRename(let request):
            RenameSheetView(
                title: String(localized: "Rename Tab"),
                store: RenameStore(subject: .tab, currentValue: request.label) { [console = deps.console] label in
                    guard let label else { return }
                    try await console.renameTab(
                        request.tabID, label: label, on: request.hostID, keepingTo: request.instance)
                })
                .modifier(ConsoleSheetPresentationModifier(presentation: sheetPresentation))
        case .movePane(let request):
            MovePaneSheet(
                store: MovePaneStore(request: request) { [console = deps.console] destination in
                    try await console.movePane(
                        request.paneID, on: request.hostID, to: destination,
                        keepingTo: request.instance, from: request.workspaceID)
                },
                workspaces: deps.console.movableWorkspaces(for: request.hostID),
                onMoved: { onFollowMovedAgent(request, $0) }
            )
            .modifier(ConsoleSheetPresentationModifier(presentation: sheetPresentation))
        case .handOff(let request):
            let newAgentHosts = deps.hosts.consoleHosts.offeringNewItem(
                listsTerminals: false, capabilities: { deps.console.capabilities(for: $0) })
            ConsoleSheetContent(sheetPresentation) { presentation in
                HandOffSheet(
                    store: HandOffStore(
                        source: request.source,
                        read: { [console = deps.console] in try await console.handOffSource(for: request.source) },
                        deliver: { [console = deps.console] record, message, id in
                            try await console.deliverHandOff(record, message: message, to: id)
                        }),
                    console: deps.console, hosts: newAgentHosts, onHandedOff: onSelectAgent
                )
                .modifier(ConsoleSheetPresentationModifier(presentation: presentation))
            }
        case .gitHubSend(let request):
            let newAgentHosts = deps.hosts.consoleHosts.offeringNewItem(
                listsTerminals: false, capabilities: { deps.console.capabilities(for: $0) })
            ConsoleSheetContent(sheetPresentation) { presentation in
                GitHubSendSheet(
                    store: GitHubSendStore(
                        request: request,
                        readCheckouts: { [gitHub = deps.console.gitHub] directories in
                            await gitHub.readCheckouts(directories, on: request.host)
                        },
                        deliver: { [console = deps.console] message, id in
                            try await console.deliverDraft(message, to: id)
                        }),
                    gitHub: deps.console.gitHub, console: deps.console, hosts: newAgentHosts, onSent: onSelectAgent
                )
                .modifier(ConsoleSheetPresentationModifier(presentation: presentation))
            }
        case .gitHubWrite(let request):
            ConsoleSheetContent(sheetPresentation) { presentation in
                GitHubWriteSheet(request: request, store: deps.console.gitHub) {
                    if ui.gitHubWriteRequest?.id == request.id { ui.gitHubWriteRequest = nil }
                }
                .modifier(ConsoleSheetPresentationModifier(presentation: presentation))
            }
        case .startAgent(let request):
            ConsoleSheetContent(sheetPresentation) { presentation in
                StartAgentView(
                    hosts: deps.hosts.consoleHosts.newAgentDestinations { deps.console.capabilities(for: $0) },
                    console: deps.console, origin: request.origin,
                    onStarted: onOpenStartedAgent
                )
                .modifier(ConsoleSheetPresentationModifier(presentation: presentation, fitsContent: true))
            }
        case .resumeConversation:
            ConsoleSheetContent(sheetPresentation) { presentation in
                ResumeConversationView(
                    hosts: deps.hosts.consoleHosts.newAgentDestinations { deps.console.capabilities(for: $0) },
                    console: deps.console,
                    onOpen: onOpenStartedAgent
                )
                .modifier(ConsoleSheetPresentationModifier(presentation: presentation))
            }
        case .stashes:
            ConsoleSheetContent(sheetPresentation) { presentation in
                StashesView(
                    hosts: deps.hosts.consoleHosts.newAgentDestinations { deps.console.capabilities(for: $0) },
                    console: deps.console)
                .modifier(ConsoleSheetPresentationModifier(presentation: presentation))
            }
        case .stash(let request):
            ConsoleSheetContent(sheetPresentation) { presentation in
                StashConfirmSheet(request: request, console: deps.console)
                    .modifier(ConsoleSheetPresentationModifier(presentation: presentation, fitsContent: true))
            }
        case .newTerminal:
            let offered = deps.hosts.consoleHosts.offeringNewItem(
                listsTerminals: true, capabilities: { deps.console.capabilities(for: $0) })
            let filteredHosts: [HostMachine] = {
                let filter = ui.listPresentation.hostFilter
                guard !filter.isEmpty else { return [] }
                return deps.hosts.machines.filter { $0.isSelected(by: filter) }
            }()
            let defaultHostID = ConsoleView.newTerminalHostID(offered: offered, filteredTo: filteredHosts)
            ConsoleSheetContent(sheetPresentation) { presentation in
                NewTerminalView(
                    hosts: offered,
                    console: deps.console,
                    initialHostID: ui.gitHubTerminalHostID ?? defaultHostID,
                    onCreated: onOpenStartedTerminal
                )
                .modifier(ConsoleSheetPresentationModifier(presentation: presentation, fitsContent: true))
            }
        case .connectionDetail(let request):
            ConsoleSheetContent(sheetPresentation) { presentation in
                if let detail = ConsoleView.connectionDetail(for: request, hosts: deps.hosts, console: deps.console),
                    let host = deps.hosts.consoleHosts.first(where: { $0.id == detail.hostID })
                {
                    HostConnectionDetailView(
                        presentation: detail,
                        host: host,
                        catalog: deps.hosts,
                        sheetPresentation: presentation,
                        isRetryInFlight: isRetryingConnection(ofHostContaining: request.id),
                        onStop: { Task { await onStopConnecting(request.id) } }
                    ) {
                        ui.connectionDetailRequest?.lastFailure = detail.failure
                        Task { await onRetryConnection(request.id) }
                    }
                }
            }
        case .hostIssues:
            ConsoleSheetContent(sheetPresentation) { presentation in
                hostIssuesContent(presentation: presentation)
            }
        case .hosts:
            ConsoleSheetContent(sheetPresentation) { presentation in
                ConsoleHostsTabView(
                    deps: deps,
                    ui: ui,
                    settingsUnderHosts: false,
                    selectTab: onSelectTab,
                    onOpenUsage: onOpenUsage,
                    onOpenHostFromSettings: onOpenHostFromSettings,
                    onReconnectHost: onReconnectHost,
                    onReconnectMachine: onReconnectMachine,
                    onDone: { ui.isShowingHostsSheet = false })
                    .modifier(ConsoleSheetPresentationModifier(presentation: presentation))
            }
        case .settings:
            ConsoleSheetContent(sheetPresentation) { presentation in
                ConsoleSettingsTabView(
                    deps: deps,
                    ui: ui,
                    onOpenHostFromSettings: onOpenHostFromSettings,
                    onDone: { ui.isShowingSettingsSheet = false })
                    .modifier(ConsoleSheetPresentationModifier(presentation: presentation))
            }
        }
    }

    private func isRetryingConnection(ofHostContaining id: Host.ID) -> Bool {
        let serverIDs = ConsoleView.hostGroup(containing: id, in: deps.hosts)?.servers.map(\.id) ?? [id]
        return !ui.manualReconnectInFlightHostIDs.isDisjoint(with: serverIDs)
    }

    private func hostIssuesContent(presentation: ConsoleSheetPresentation) -> some View {
        let filter = ui.listPresentation.hostFilter
        let filteredAgentIssues = ConsoleView.filteredHostIssues(
            hosts: deps.hosts, console: deps.console, hostFilter: filter)
        let sheetIssues =
            shownListTab == .terminals && currentTab() == .terminals
            ? ui.terminalPresentation.projection(hosts: deps.hosts.consoleHosts, console: deps.console)
                .issues(filteredHostIDs: filter)
            : filteredAgentIssues
        let explained = Set(filteredAgentIssues.map(\.hostID).filter { id in
            ConsoleView.connectionDetail(
                for: ConsoleConnectionDetailRequest(id: id, lastFailure: ui.hostIssuesLastFailures[id]),
                hosts: deps.hosts, console: deps.console) != nil
        })
        return ConsoleHostIssuesSheet(
            issues: sheetIssues,
            explained: explained,
            sheetPresentation: presentation,
            onOpenHost: { id in
                ui.isShowingHostIssues = false
                onPresentHosts(id, false)
            }
        ) { id in
            if let detail = ConsoleView.connectionDetail(
                for: ConsoleConnectionDetailRequest(id: id, lastFailure: ui.hostIssuesLastFailures[id]),
                hosts: deps.hosts, console: deps.console),
                let host = deps.hosts.consoleHosts.first(where: { $0.id == detail.hostID })
            {
                HostConnectionDetailContent(
                    presentation: detail,
                    host: host,
                    catalog: deps.hosts,
                    sheetPresentation: presentation,
                    isRetryInFlight: isRetryingConnection(ofHostContaining: id),
                    onStop: { Task { await onStopConnecting(id) } }
                ) {
                    ui.hostIssuesLastFailures[id] = detail.failure
                    Task { await onRetryConnection(id) }
                }
            }
        }
    }
}

private struct ConsoleAlertsHost: View {
    let console: ConsoleStore
    let ui: ConsoleViewState
    let onCloseAgent: (ConsoleAgent) -> Void
    let onRemoveSavedChat: (ConsoleAgent) -> Void

    private enum ActiveAlert {
        case tabClose(ConsoleAgent)
        case savedChatRemoval(ConsoleAgent)
        case tabCloseError(String)
    }

    private var activeAlert: ActiveAlert? {
        if let agent = ui.pendingTabClose { return .tabClose(agent) }
        if let agent = ui.pendingSavedChatRemoval { return .savedChatRemoval(agent) }
        if let message = ui.tabCloseError { return .tabCloseError(message) }
        return nil
    }

    private var alertTitle: String {
        switch activeAlert {
        case .tabClose(let agent):
            ConsoleView.closeScope(for: agent, in: console).confirmationTitle
        case .savedChatRemoval:
            SavedChatRemovalCopy.question
        case .tabCloseError:
            String(localized: "Could Not Close")
        case nil:
            ""
        }
    }

    private var isPresented: Binding<Bool> {
        Binding(
            get: { activeAlert != nil },
            set: { shown in
                guard !shown else { return }
                switch activeAlert {
                case .tabClose: ui.pendingTabClose = nil
                case .savedChatRemoval: ui.pendingSavedChatRemoval = nil
                case .tabCloseError: ui.tabCloseError = nil
                case nil: break
                }
            })
    }

    var body: some View {
        ZStack {
            Color.clear
                .alert(alertTitle, isPresented: isPresented) {
                    switch activeAlert {
                    case .tabClose(let agent):
                        Button(ConsoleView.closeScope(for: agent, in: console).actionTitle, role: .destructive) {
                            ui.pendingTabClose = nil
                            onCloseAgent(agent)
                        }
                        Button("Cancel", role: .cancel) { ui.pendingTabClose = nil }
                    case .savedChatRemoval(let agent):
                        Button(SavedChatRemovalCopy.confirm, role: .destructive) {
                            ui.pendingSavedChatRemoval = nil
                            onRemoveSavedChat(agent)
                        }
                        Button("Cancel", role: .cancel) { ui.pendingSavedChatRemoval = nil }
                    case .tabCloseError:
                        Button("OK", role: .cancel) { ui.tabCloseError = nil }
                    case nil:
                        EmptyView()
                    }
                } message: {
                    switch activeAlert {
                    case .tabClose(let agent):
                        Text(ConsoleView.tabCloseMessage(for: agent, in: console))
                    case .savedChatRemoval(let agent):
                        Text(ConsoleView.savedChatRemovalMessage(for: agent, in: console))
                    case .tabCloseError(let message):
                        Text(message)
                    case nil:
                        Text("")
                    }
                }
            Color.clear
                .modifier(ConsoleOutcomeNoticeAlert(console: console))
        }
    }
}

private struct ConsoleNavigationObservers: View {
    let deps: ConsoleDependencies
    let ui: ConsoleViewState
    let usesSidebarNavigation: Bool
    let currentTab: () -> ConsoleTab
    let onPickFromList: (ConsoleSelection?) -> Void
    let onRouterPathChanged: ([ConsoleAgent.ID], [ConsoleAgent.ID]) -> Void
    let onRepeatLandings: () -> Void
    let onUsesSidebarChanged: (Bool) -> Void
    let onLeaveUsage: () -> Void
    let onLeaveGitHub: () -> Void
    let onMoveSettings: (Bool) -> Void

    @Environment(WhatsNewStore.self) private var whatsNew: WhatsNewStore?

    private var heldDetails: Set<ConsoleSelection> {
        var held = Set(ui.rememberedSelections.values.map(\.selection))
        if let id = deps.notificationRouter.path.last {
            held.insert(.agent(id))
        } else if let terminal = ui.selectedTerminal {
            held.insert(.terminal(terminal.id))
        }
        return held
    }

    var body: some View {
        ZStack {
            Color.clear
                .onChange(of: ui.listPick, initial: true) {
                    guard let pick = ui.listPick else { return }
                    onPickFromList(pick.selection)
                    if ui.listPick == pick { ui.listPick = nil }
                }
                .onChange(of: deps.notificationRouter.path, initial: true) { old, path in
                    onRouterPathChanged(old == path ? [] : old, path)
                }
                .onChange(of: deps.notificationRouter.repeatLandings, initial: true) { _, landings in
                    guard landings > 0 else { return }
                    onRepeatLandings()
                }
                .onChange(of: ui.isHostsTabSelected) { _, isSelected in
                    if !isSelected, !ui.isShowingHostsSheet { ui.hostsTabRequest = nil }
                }
                .onChange(of: usesSidebarNavigation) { _, usesSidebar in
                    onUsesSidebarChanged(usesSidebar)
                }
                .onReceive(NotificationCenter.default.publisher(for: .GCKeyboardDidConnect)) { _ in
                    ui.keyboardHandoff.keyboardCameUp()
                }
            Color.clear
                .onChange(of: deps.hosts.consoleHosts, initial: true) { _, consoleHosts in
                    guard !deps.hosts.isAwaitingProtectedData,
                        deps.hosts.catalogLoadError == nil,
                        deps.hosts.coreCatalogLoadError == nil,
                        deps.hosts.tmuxCatalogLoadError == nil,
                        deps.hosts.rexCatalogLoadError == nil
                    else { return }
                    ui.listPresentation.pruneHostFilter(keeping: consoleHosts)
                    whatsNew?.seed(isNewInstall: deps.hosts.hosts.isEmpty)
                }
                .onChange(of: heldDetails) { _, held in
                    ui.detailCores.keep(only: held)
                }
                .onChange(of: deps.console.isUsageEnabled) { _, enabled in
                    if !enabled { onLeaveUsage() }
                }
                .onChange(of: deps.console.isGitHubEnabled) { _, enabled in
                    if !enabled { onLeaveGitHub() }
                }
                .onChange(of: deps.console.isUsageEnabled && deps.console.isGitHubEnabled) { _, underHosts in
                    onMoveSettings(underHosts)
                }
            if deps.console.isGitHubEnabled {
                ConsoleGitHubWriteWatcher(
                    store: deps.console.gitHub,
                    ui: ui,
                    currentTab: currentTab)
            }
        }
    }
}

private struct ConsoleGitHubWriteWatcher: View {
    let store: GitHubStore
    let ui: ConsoleViewState
    let currentTab: () -> ConsoleTab

    private var mayShowResult: Bool {
        currentTab() == .github && !ui.isConsoleSheetUp
    }

    var body: some View {
        Color.clear
            .onAppear(perform: showNext)
            .onChange(of: mayShowResult) { showNext() }
            .onChange(of: store.reports) { showNext() }
    }

    private func showNext() {
        Task { @MainActor in
            guard mayShowResult, ui.gitHubWriteRequest == nil, let report = store.takeReport() else { return }
            ui.gitHubWriteRequest = GitHubWriteSheetRequest(
                host: report.host, item: report.result.item, kind: .result(report.result))
        }
    }
}

private struct ConsoleHostIssuesResetHost: View {
    let hosts: HostStore
    let console: ConsoleStore
    let ui: ConsoleViewState

    var body: some View {
        let hostFilter = ui.listPresentation.hostFilter
        let needsFilteredIssues = !ui.hostIssuesLastFailures.isEmpty || ui.isShowingHostIssues
        let filteredIssues: [ConsoleHostStatusPresentation] =
            if needsFilteredIssues {
                ConsoleView.filteredHostIssues(hosts: hosts, console: console, hostFilter: hostFilter)
            } else {
                []
            }
        let staleFailureIDs: Set<Host.ID> =
            if ui.hostIssuesLastFailures.isEmpty {
                []
            } else {
                Set(
                    ui.hostIssuesLastFailures.keys.filter { id in
                        !filteredIssues.contains(where: { $0.hostID == id })
                            || ConsoleView.connectionDetail(
                                for: .init(id: id, lastFailure: ui.hostIssuesLastFailures[id]),
                                hosts: hosts, console: console) == nil
                    })
            }
        let shouldDismissHostIssues = ui.isShowingHostIssues && filteredIssues.isEmpty
        let shouldDismissConnectionDetail =
            if let request = ui.connectionDetailRequest {
                ConsoleView.connectionDetail(for: request, hosts: hosts, console: console) == nil
            } else {
                false
            }
        Color.clear
            .onChange(of: staleFailureIDs) { _, staleIDs in
                guard !staleIDs.isEmpty else { return }
                var next = ui.hostIssuesLastFailures
                for id in staleIDs {
                    next.removeValue(forKey: id)
                }
                if next != ui.hostIssuesLastFailures {
                    ui.hostIssuesLastFailures = next
                }
            }
            .onChange(of: shouldDismissHostIssues) { _, dismiss in
                if dismiss, ui.isShowingHostIssues {
                    ui.isShowingHostIssues = false
                }
            }
            .onChange(of: shouldDismissConnectionDetail) { _, dismiss in
                if dismiss, ui.connectionDetailRequest != nil {
                    ui.connectionDetailRequest = nil
                }
            }
    }
}

private struct ConsoleHostUpdatesHost: View {
    let ui: ConsoleViewState
    let notificationRouter: AgentNotificationRouter
    let usesSidebarNavigation: Bool
    let isPresentingOverConsole: @MainActor () -> Bool

    @Environment(HostUpdatesStore.self) private var hostUpdates: HostUpdatesStore?

    private var isAtRoot: Bool {
        usesSidebarNavigation || (notificationRouter.path.isEmpty && ui.selectedTerminal == nil)
    }

    var body: some View {
        Color.clear
            .modifier(
                HostUpdatesPrompt(
                    updates: hostUpdates,
                    isAtRoot: isAtRoot,
                    isCovered: isPresentingOverConsole))
    }
}

private struct ConsoleWhatsNewHost: View {
    let hosts: HostStore
    let console: ConsoleStore
    let ui: ConsoleViewState
    let notificationRouter: AgentNotificationRouter
    let usesSidebarNavigation: Bool
    let currentTab: () -> ConsoleTab
    let isPresentingOverConsole: @MainActor () -> Bool
    let onAction: @MainActor (WhatsNewAction) -> Void

    @Environment(WhatsNewStore.self) private var whatsNew: WhatsNewStore?
    @Environment(HostUpdatesStore.self) private var hostUpdates: HostUpdatesStore?

    private var context: WhatsNewContext {
        let consoleHosts = hosts.consoleHosts
        return WhatsNewContext(
            resumesConversations: !consoleHosts.newAgentDestinations { console.capabilities(for: $0) }.isEmpty,
            switchesChatConversations: consoleHosts.contains { host in
                let capabilities = console.capabilities(for: host)
                return ResumableProgram.allCases.contains {
                    capabilities.offersConversationSwitch(for: $0.chatProgram)
                }
            },
            showsLiveActivities: UIDevice.current.userInterfaceIdiom == .phone && !consoleHosts.isEmpty)
    }

    private var isEligible: Bool {
        hostUpdates?.isPromptDue != true && currentTab().isList
            && (usesSidebarNavigation || (notificationRouter.path.isEmpty && ui.selectedTerminal == nil))
    }

    var body: some View {
        Color.clear
            .onChange(of: context, initial: true) { _, next in
                whatsNew?.context = next
            }
            .modifier(
                WhatsNewPrompt(
                    store: whatsNew,
                    isEligible: isEligible,
                    lastRoutedAt: { notificationRouter.lastOpenedAt },
                    isCovered: { isPresentingOverConsole() || ui.isConsoleSheetUp },
                    perform: onAction))
    }
}

extension ConsoleViewState {
    var isConsoleSheetUp: Bool {
        titleRename != nil || movePaneRequest != nil || handOffRequest != nil || gitHubSendRequest != nil
            || startAgentRequest != nil || isResumingConversation || isStartingTerminal
            || isShowingStashes || stashRequest != nil
            || connectionDetailRequest != nil
            || isShowingHostIssues || isShowingHostsSheet || isShowingSettingsSheet
    }

    func hasActiveAuxiliaryPresentation(
        router: AgentNotificationRouter, console: ConsoleStore
    ) -> Bool {
        isConsoleSheetUp || tabRename != nil || gitHubWriteRequest != nil
            || pendingTabClose != nil || pendingSavedChatRemoval != nil || tabCloseError != nil
            || !console.outcomeNotices.isEmpty || listPick != nil || !router.path.isEmpty
            || router.repeatLandings > 0
    }
}

extension ConsoleView {
    var isConsoleSheetUp: Bool { ui.isConsoleSheetUp }

    var sheetPresentation: ConsoleSheetPresentation {
        ConsoleSheetPresentation(horizontalSizeClass: horizontalSizeClass)
    }

    func connectionDetail(for id: Host.ID) -> HostConnectionDetailPresentation? {
        connectionDetail(for: ConsoleConnectionDetailRequest(id: id))
    }

    func connectionDetail(
        for request: ConsoleConnectionDetailRequest
    ) -> HostConnectionDetailPresentation? {
        Self.connectionDetail(for: request, hosts: hosts, console: console)
    }

    static func connectionDetail(
        for request: ConsoleConnectionDetailRequest, hosts: HostStore, console: ConsoleStore
    ) -> HostConnectionDetailPresentation? {
        guard let group = hostGroup(containing: request.id, in: hosts) else { return nil }
        return HostConnectionDetailPresentation(
            group: group,
            statuses: console.hostStatuses,
            standingFailures: console.hostStandingFailures,
            lastFailure: request.lastFailure)
    }

    static func hostGroup(
        containing id: Host.ID, in hosts: HostStore
    ) -> ConsoleHostSectionGroup? {
        ConsoleHostSectionGroup.grouping(hosts.consoleHosts).first { group in
            group.servers.contains { $0.id == id }
        }
    }

    func serverIDs(ofHostContaining id: Host.ID) -> [Host.ID] {
        Self.hostGroup(containing: id, in: hosts)?.servers.map(\.id) ?? [id]
    }

    func isRetryingConnection(ofHostContaining id: Host.ID) -> Bool {
        !manualReconnectInFlightHostIDs.isDisjoint(with: serverIDs(ofHostContaining: id))
    }

    func isRetryingAnyHost(in issues: [ConsoleHostStatusPresentation]) -> Bool {
        issues.contains { isRetryingConnection(ofHostContaining: $0.hostID) }
    }

    func retryVisibleHostIssues(_ issues: [ConsoleHostStatusPresentation]) {
        let hostIDs = Set(issues.map(\.hostID))
        for id in hostIDs {
            Task { await retryConnection(ofHostContaining: id) }
        }
    }

    func openHostIssue(_ id: Host.ID) {
        if connectionDetail(for: id) != nil {
            connectionDetailRequest = ConsoleConnectionDetailRequest(id: id)
        } else {
            presentHosts(id)
        }
    }

    func presentHosts(_ id: Host.ID? = nil, opensHostHelper: Bool = false) {
        if let id {
            hostsTabRequest = ConsoleHostsTabRequest(
                hostID: id,
                opensHostHelper: opensHostHelper,
                origin: usesSidebarNavigation || currentTab == .hosts ? nil : currentTab)
        }
        showHosts()
    }

    func presentHosts(action: HostSetupGuideAction) {
        hostsTabRequest = ConsoleHostsTabRequest(initialAction: action, origin: nil)
        showHosts()
    }

    func presentHostSetupGuide() {
        hostsTabRequest = ConsoleHostsTabRequest(showsSetupGuide: true, origin: nil)
        showHosts()
    }

    func reconnectHost(_ id: Host.ID) async {
        guard manualReconnectInFlightHostIDs.insert(id).inserted else { return }
        await console.retryHost(id)
        try? await Task.sleep(for: .milliseconds(1_200))
        manualReconnectInFlightHostIDs.remove(id)
    }

    func retryConnection(ofHostContaining id: Host.ID) async {
        let servers = serverIDs(ofHostContaining: id).filter { console.hostStatuses[$0] != .connected }
        guard !servers.isEmpty, manualReconnectInFlightHostIDs.isDisjoint(with: servers) else { return }
        manualReconnectInFlightHostIDs.formUnion(servers)
        for server in servers {
            await console.retryHost(server)
        }
        try? await Task.sleep(for: .milliseconds(1_200))
        manualReconnectInFlightHostIDs.subtract(servers)
    }

    func stopConnecting(hostContaining id: Host.ID) async {
        for server in serverIDs(ofHostContaining: id) {
            await console.cancelHostConnection(server)
        }
    }

    func reconnectMachine(_ machine: HostMachine) async {
        let servers = Set(machine.servers.map(\.id))
        guard manualReconnectInFlightHostIDs.isDisjoint(with: servers) else { return }
        manualReconnectInFlightHostIDs.formUnion(servers)
        await console.reconnect(machine)
        try? await Task.sleep(for: .milliseconds(1_200))
        manualReconnectInFlightHostIDs.subtract(servers)
    }

    func requestTabClose(_ agent: ConsoleAgent) {
        let live = currentAgent(agent)
        let request = console.closeRequest(for: live)
        switch request {
        case .removeSavedChat:
            pendingSavedChatRemoval = live
        case .closeAgent:
            if request.asksFirst {
                pendingTabClose = live
            } else {
                let title = AgentCardPresentation(
                    agent: live, layout: console.rowLayout(for: live.hostID)
                ).switcherTitle
                let isSelected = notificationRouter.path.last == live.id
                console.scheduleDeferredClose(live, title: title)
                if isSelected { clearSelection() }
            }
        }
    }

    func closeTabNow(_ agent: ConsoleAgent) {
        Task {
            do {
                try await console.closeAgent(agent)
            } catch {
                tabCloseError = ConsoleStore.tabCloseFailureMessage(for: error)
            }
        }
    }

    func confirmTabClose() {
        guard let agent = pendingTabClose else { return }
        pendingTabClose = nil
        closeTabNow(agent)
    }

    func savedChatRemovalMessage(for agent: ConsoleAgent) -> String {
        Self.savedChatRemovalMessage(for: agent, in: console)
    }

    static func savedChatRemovalMessage(for agent: ConsoleAgent, in console: ConsoleStore) -> String {
        SavedChatRemovalCopy.message(
            naming: AgentCardPresentation(
                agent: agent, layout: console.rowLayout(for: agent.hostID)
            ).switcherTitle)
    }

    func removeSavedChat(_ agent: ConsoleAgent) {
        let isSelected = notificationRouter.path.last == agent.id
        if console.removeSavedChat(agent), isSelected { clearSelection() }
    }

    func closeScope(for agent: ConsoleAgent) -> TerminalCloseScope {
        Self.closeScope(for: agent, in: console)
    }

    static func closeScope(for agent: ConsoleAgent, in console: ConsoleStore) -> TerminalCloseScope {
        if console.closesWorkspaceWithTab(of: agent) { return .workspace }
        return console.closesTab(of: agent) ? .tab : .pane
    }

    func tabCloseMessage(for agent: ConsoleAgent) -> String {
        Self.tabCloseMessage(for: agent, in: console)
    }

    static func tabCloseMessage(for agent: ConsoleAgent, in console: ConsoleStore) -> String {
        let name = AgentCardPresentation(
            agent: agent, layout: console.rowLayout(for: agent.hostID)
        ).switcherTitle
        if console.closesWorkspaceWithTab(of: agent) {
            return TerminalCloseScope.workspaceMessage(naming: agent.workspaceLabel)
        }
        if console.closesTab(of: agent) {
            return String(localized: "Closes the tab running \u{201C}\(name)\u{201D}.")
        }
        return String(localized: "Closes the pane running \u{201C}\(name)\u{201D}. The tab's other panes stay open.")
    }
}
