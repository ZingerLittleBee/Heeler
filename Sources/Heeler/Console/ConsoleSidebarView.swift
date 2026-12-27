import SwiftUI
import UIKit
import HeelerExtensionCore
import HeelerCore
import HeelerDomain

struct HostUpdatesBadgeOverlay: View {
    @Environment(HostUpdatesStore.self) private var hostUpdates: HostUpdatesStore?

    private var label: Text? {
        switch hostUpdates?.snapshot.badge {
        case .count(let count): Text(verbatim: "\(count)")
        case .failed: Text(verbatim: "!")
        case nil: nil
        }
    }

    var body: some View {
        SidebarIconBadge(label: label)
    }
}

struct ConsoleTabSidebarFooter: View {
    let onShowHosts: () -> Void
    let onShowSettings: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button(ConsoleTab.hosts.title, systemImage: "server.rack") { onShowHosts() }
                .overlay(alignment: .topTrailing) { HostUpdatesBadgeOverlay() }
            Button(ConsoleTab.settings.title, systemImage: "gearshape") { onShowSettings() }
            Spacer(minLength: 0)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(SidebarIconButtonStyle())
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }
}

struct ConsoleHostsTabView: View {
    let deps: ConsoleDependencies
    let ui: ConsoleViewState
    var settingsUnderHosts = false
    var selectTab: (ConsoleTab) -> Void = { _ in }
    let onOpenUsage: (Host.ID) -> Void
    let onOpenHostFromSettings: (Host.ID, Bool) -> Void
    let onReconnectHost: @MainActor @Sendable (Host.ID) async -> Void
    let onReconnectMachine: @MainActor @Sendable (HostMachine) async -> Void
    var onDone: (@MainActor () -> Void)? = nil

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @AppStorage(ConsoleIPadLayoutMode.defaultsKey) private var iPadLayoutMode = ConsoleIPadLayoutMode.sidebar

    private var usesSidebarNavigation: Bool {
        ConsoleIPadLayoutPolicy(
            mode: iPadLayoutMode,
            isRegularWidth: horizontalSizeClass == .regular,
            isPad: UIDevice.current.userInterfaceIdiom == .pad
        ).usesSidebarNavigation
    }

    private var isMounted: Bool {
        onDone != nil || ui.isHostsTabSelected || ui.visitedTabs.contains(.hosts)
    }

    var body: some View {
        if isMounted {
            mountedBody
                .id(onDone == nil ? ui.hostsTabGeneration : 0)
        } else {
            Color.clear
                .onAppear {
                    ui.visitedTabs.insert(.hosts)
                }
        }
    }

    @ViewBuilder
    private var mountedBody: some View {
        let origin: HostListOrigin? =
            onDone == nil
            ? ui.hostsTabRequest?.origin.map { origin in
                HostListOrigin(title: origin.title) { selectTab(origin) }
            }
            : nil
        HostListView(
            store: deps.hosts,
            initialHostID: ui.hostsTabRequest?.hostID,
            opensHostHelper: ui.hostsTabRequest?.opensHostHelper ?? false,
            usageStore: { deps.console.agentUsageStoreIfRead(for: $0) },
            openUsage: onOpenUsage,
            showsSetupGuide: ui.hostsTabRequest?.showsSetupGuide ?? false,
            initialAction: ui.hostsTabRequest?.initialAction,
            connectionStatuses: deps.console.hostStatuses,
            standingFailures: deps.console.hostStandingFailures,
            latencies: deps.console.hostLatencies,
            routeIDs: deps.console.hostRouteIDs,
            syncIssues: deps.console.hostSyncErrors,
            coreEnvironmentNotices: deps.console.hostCoreEnvironmentNotices,
            harnessEdits: deps.console,
            manualReconnectInFlightHostIDs: ui.manualReconnectInFlightHostIDs,
            retryConnection: onReconnectHost,
            reconnectHost: onReconnectMachine,
            stopConnecting: { await deps.console.cancelHostConnection($0) },
            origin: origin,
            settings: onDone == nil && settingsUnderHosts && !usesSidebarNavigation
                ? HostListSettingsLink(
                    page: {
                        AnyView(
                            ConsoleSettingsTabView(
                                deps: deps,
                                ui: ui,
                                onOpenHostFromSettings: onOpenHostFromSettings,
                                isPushed: true))
                    },
                    isShownInitially: ui.hostsTabRequest?.showsSettings ?? false,
                    onShownChange: { ui.isSettingsShownUnderHosts = $0 })
                : nil,
            onDone: onDone)
        .id(ui.hostsTabRequest?.id)
    }
}

struct ConsoleSettingsTabView: View {
    let deps: ConsoleDependencies
    let ui: ConsoleViewState
    let onOpenHostFromSettings: (Host.ID, Bool) -> Void
    var onDone: (@MainActor () -> Void)? = nil
    var isPushed = false

    private var isMounted: Bool {
        onDone != nil || isPushed || ui.isSettingsTabSelected || ui.visitedTabs.contains(.settings)
    }

    var body: some View {
        if isMounted {
            SettingsView(
                terminal: deps.terminal,
                appearance: deps.appearance,
                pushRegistration: deps.pushRegistration,
                notificationPreferences: deps.notificationPreferences,
                relaySettings: deps.relaySettings,
                liveActivities: deps.liveActivities,
                console: deps.console,
                hosts: deps.hosts.integratedHosts,
                rowLayoutHosts: deps.hosts.rowLayoutHosts,
                onHostAdded: { onOpenHostFromSettings($0, false) },
                openHostHelper: { onOpenHostFromSettings($0, true) },
                onDone: onDone,
                isPushed: isPushed)
                .id(onDone == nil && !isPushed ? ui.settingsTabGeneration : 0)
        } else {
            Color.clear
                .onAppear {
                    ui.visitedTabs.insert(.settings)
                }
        }
    }
}

struct ConsoleGitHubTabView: View {
    let deps: ConsoleDependencies
    let ui: ConsoleViewState
    let shownSidebarLists: [ConsoleTab]
    let selectTab: (ConsoleTab) -> Void
    let onShowHosts: () -> Void
    let onShowSettings: () -> Void

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @AppStorage(ConsoleIPadLayoutMode.defaultsKey) private var iPadLayoutMode = ConsoleIPadLayoutMode.sidebar

    private var usesSidebarNavigation: Bool {
        ConsoleIPadLayoutPolicy(
            mode: iPadLayoutMode,
            isRegularWidth: horizontalSizeClass == .regular,
            isPad: UIDevice.current.userInterfaceIdiom == .pad
        ).usesSidebarNavigation
    }

    private var shownSelection: GitHubItemLink? {
        ui.gitHubSelection.flatMap { $0.host.id == deps.console.gitHub.selectedHost?.id ? $0 : nil }
    }

    private var path: Binding<[GitHubItemLink]> {
        Binding(
            get: { shownSelection.map { [$0] } ?? [] },
            set: { ui.gitHubSelection = $0.last })
    }

    private var selectionID: Binding<GitHubItem.ID?> {
        Binding(
            get: { shownSelection?.item.id },
            set: { id in
                guard let id else {
                    ui.gitHubSelection = nil
                    return
                }
                guard let host = deps.console.gitHub.selectedHost,
                    let item = deps.console.gitHub.listItem(id, on: host)
                else { return }
                ui.gitHubSelection = GitHubItemLink(host: host, item: item)
            })
    }

    private var send: GitHubSendLink {
        GitHubSendLink { ui.gitHubSendRequest = $0 }
    }

    private var write: GitHubWriteLink {
        GitHubWriteLink { ui.gitHubWriteRequest = $0 }
    }

    private var terminals: GitHubTerminalLink {
        let offered = deps.hosts.consoleHosts.offeringNewItem(
            listsTerminals: true, capabilities: { deps.console.capabilities(for: $0) })
        return GitHubTerminalLink(
            record: { host in offered.first { host.records.contains($0.id) }?.id },
            open: { id in
                ui.gitHubTerminalHostID = id
                ui.isStartingTerminal = true
            })
    }

    private var isMounted: Bool {
        ui.isGitHubTabSelected || ui.visitedTabs.contains(.github)
    }

    var body: some View {
        if isMounted {
            mountedBody
        } else {
            Color.clear
                .onAppear {
                    ui.visitedTabs.insert(.github)
                }
        }
    }

    @ViewBuilder
    private var mountedBody: some View {
        if usesSidebarNavigation {
            let shown = shownSelection
            NavigationSplitView {
                GitHubListScreen(
                    store: deps.console.gitHub, terminals: terminals, selection: selectionID, onAddHost: onShowHosts)
                    .environment(\.isSidebarColumn, true)
                    .modifier(SidebarListChrome(
                        shown: .github, lists: shownSidebarLists,
                        isPresented: Bindable(ui).isShowingGitHubListMenu,
                        titleFrame: Bindable(ui).gitHubListMenuTitleFrame,
                        select: selectTab,
                        footer: ConsoleTabSidebarFooter(
                            onShowHosts: onShowHosts, onShowSettings: onShowSettings)))
            } detail: {
                NavigationStack {
                    if let shown {
                        GitHubItemScreen(
                            store: deps.console.gitHub, host: shown.host, item: shown.item, send: send,
                            write: write
                        )
                        .id(shown.item.id)
                    } else {
                        ContentUnavailableView {
                            Label(ConsoleTab.github.title, systemImage: ConsoleTab.gitHubSymbol)
                        } description: {
                            Text("The pull requests and issues that involve you, as gh reads them on your Hosts.")
                        }
                    }
                }
                .readableColumn()
            }
            .background {
                ConsoleTabBarBridge(chromeScheme: nil, hidesBar: true, request: ui.tabBarRequest)
            }
            .toolbarVisibility(.hidden, for: .tabBar)
        } else {
            let hidesBar = shownSelection != nil
            GitHubTabView(
                store: deps.console.gitHub, path: path, terminals: terminals, send: send,
                write: write, onAddHost: onShowHosts)
                .background {
                    ConsoleTabBarBridge(chromeScheme: nil, hidesBar: hidesBar, request: ui.tabBarRequest)
                }
                .toolbarVisibility(hidesBar ? .hidden : .automatic, for: .tabBar)
        }
    }
}

struct ConsoleUsageTabView: View {
    let deps: ConsoleDependencies
    let ui: ConsoleViewState
    let shownSidebarLists: [ConsoleTab]
    let selectTab: (ConsoleTab) -> Void
    let onShowHosts: () -> Void
    let onShowSettings: () -> Void

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @AppStorage(ConsoleIPadLayoutMode.defaultsKey) private var iPadLayoutMode = ConsoleIPadLayoutMode.sidebar

    private var usesSidebarNavigation: Bool {
        ConsoleIPadLayoutPolicy(
            mode: iPadLayoutMode,
            isRegularWidth: horizontalSizeClass == .regular,
            isPad: UIDevice.current.userInterfaceIdiom == .pad
        ).usesSidebarNavigation
    }

    private var entries: [AgentUsageHostEntry] {
        deps.console.agentUsageEntries(for: deps.hosts.integratedHosts)
    }

    private var scope: Binding<Host.ID?> {
        Binding(
            get: {
                guard let id = ui.usageScopeHostID, let machine = deps.hosts.machine(containing: id) else {
                    return ui.usageScopeHostID
                }
                return entries.first { machine.contains($0.id) }?.id
            },
            set: { ui.usageScopeHostID = $0 })
    }

    private var isMounted: Bool {
        ui.isUsageTabSelected || ui.visitedTabs.contains(.usage)
    }

    var body: some View {
        if isMounted {
            content
                .environment(\.hostAccounts, HostAccountsProvider { [console = deps.console] in
                    console.hostAccountsStore(for: $0)
                })
                .environment(\.usageConsole, deps.console)
        } else {
            Color.clear
                .onAppear {
                    ui.visitedTabs.insert(.usage)
                }
        }
    }

    @ViewBuilder
    private var content: some View {
        if usesSidebarNavigation {
            NavigationSplitView {
                AgentUsageSidebar(entries: entries, scopeHostID: scope, metric: ui.usageMetric)
                    .modifier(SidebarListChrome(
                        shown: .usage, lists: shownSidebarLists,
                        isPresented: Bindable(ui).isShowingUsageListMenu,
                        titleFrame: Bindable(ui).usageListMenuTitleFrame,
                        select: selectTab,
                        footer: ConsoleTabSidebarFooter(
                            onShowHosts: onShowHosts, onShowSettings: onShowSettings)))
            } detail: {
                NavigationStack {
                    AgentUsageDashboard(
                        entries: entries,
                        scopeHostID: scope,
                        metric: Bindable(ui).usageMetric,
                        showsLimits: Bindable(ui).usageShowsLimits,
                        limitsRequested: Bindable(ui).usageLimitsRequested,
                        allowsColumns: true,
                        onAddHost: onShowHosts)
                        .navigationTitle(
                            scope.wrappedValue.flatMap { id in entries.first { $0.id == id }?.name }
                                ?? String(localized: "All Hosts"))
                        .toolbarTitleDisplayMode(.inlineLarge)
                }
            }
            .background {
                ConsoleTabBarBridge(chromeScheme: nil, hidesBar: true, request: ui.tabBarRequest)
            }
            .toolbarVisibility(.hidden, for: .tabBar)
        } else {
            AgentUsageTabView(
                entries: entries,
                scopeHostID: scope,
                metric: Bindable(ui).usageMetric,
                limitsRequested: Bindable(ui).usageLimitsRequested,
                onAddHost: onShowHosts)
        }
    }
}

private struct ConsoleTerminalSidebarView: View {
    let hosts: HostStore
    let console: ConsoleStore
    let ui: ConsoleViewState
    let selection: Binding<ConsoleSelection?>
    let usesMultiColumnGrid: Bool
    let onOpen: (ConsoleTerminal) -> Void
    let onOpenHost: (Host.ID) -> Void
    let onRetryIssues: ([ConsoleHostStatusPresentation]) -> Void
    let isRetryingIssues: ([ConsoleHostStatusPresentation]) -> Bool

    private var visibleIssues: [ConsoleHostStatusPresentation] {
        guard ui.terminalSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return []
        }
        return ui.terminalPresentation.projection(hosts: hosts.consoleHosts, console: console)
            .issues(filteredHostIDs: ui.listPresentation.hostFilter)
    }

    var body: some View {
        let issues = visibleIssues
        TerminalListView(
            hosts: hosts.consoleHosts,
            console: console,
            presentation: ui.terminalPresentation,
            workspaceGroups: ui.listPresentation.workspaceGroups,
            filteredHostIDs: ui.listPresentation.hostFilter,
            searchQuery: ui.terminalSearchText,
            selection: selection,
            usesMultiColumnGrid: usesMultiColumnGrid,
            onOpen: onOpen,
            onOpenHost: onOpenHost,
            onShowHostIssues: { ui.isShowingHostIssues = true },
            onNewTerminal: { ui.isStartingTerminal = true },
            onRetryHostIssues: { onRetryIssues(issues) },
            isRetryingHostIssues: isRetryingIssues(issues),
            onOpenWorkspaceGroups: { ui.workspaceGroupsSheet = $0 })
    }
}

private struct ConsoleAgentDetailHost: View {
    let agent: ConsoleAgent
    let deps: ConsoleDependencies
    let ui: ConsoleViewState
    let tab: ConsoleTab
    let currentTab: () -> ConsoleTab
    let makeDetailBuilderPass: (ScenePhase) -> Int
    let sceneRouting: AgentSceneRouting?
    let shellRoute: Binding<WorkspaceTerminalRoute?>
    let onSwitch: (ConsoleAgent.ID) -> Void
    let onClosed: () -> Void
    let onSelectTerminal: (ConsoleTerminal) -> Void
    let onChangesDidClose: () -> Void

    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let id = agent.id
        let consoleHosts = deps.hosts.consoleHosts
        let repeatLandings = deps.notificationRouter.repeatLandings
        let session = ui.detailCores.session(for: agent, console: deps.console)
        KeyedContent(
            key: ConsoleAgentDetailKey(
                pass: makeDetailBuilderPass(scenePhase), tab: tab, agent: agent, hosts: consoleHosts,
                repeatLandings: repeatLandings, session: ObjectIdentifier(session),
                opening: ui.detailOpening)
        ) {
            AgentDetailView(
                agent: agent,
                console: deps.console,
                terminal: deps.terminal,
                inputMode: deps.inputMode,
                detailSurface: deps.detailSurface,
                hosts: consoleHosts,
                activity: deps.activity,
                keyboardHandoff: ui.keyboardHandoff,
                keyboardInset: ui.keyboardInset,
                stage: AgentDetailStage(
                    isVisible: { [notificationRouter = deps.notificationRouter, console = deps.console, currentTab] in
                        notificationRouter.path.last == id
                            && console.detailAgent(for: id) != nil
                            && currentTab() == tab
                    },
                    hostID: id.hostID,
                    console: deps.console,
                    sceneRouting: sceneRouting),
                onSwitch: onSwitch,
                onClosed: onClosed,
                onSelectTerminal: onSelectTerminal,
                onShowsChanges: { shows in
                    if shows {
                        ui.agentShowingChanges = id
                    } else {
                        if ui.agentShowingChanges == id { ui.agentShowingChanges = nil }
                        onChangesDidClose()
                    }
                },
                onShowsChat: { shows in
                    if shows {
                        ui.agentShowingChat = id
                    } else if ui.agentShowingChat == id {
                        ui.agentShowingChat = nil
                    }
                },
                repeatLandings: repeatLandings,
                shellRoute: shellRoute,
                composerSession: session
            )
            .id(ConsoleDetailIdentity(shown: .agent(id), opening: ui.detailOpening))
        }
        .equatable()
    }
}

private struct ConsoleTerminalDetailKey: Equatable, Sendable {
    let terminal: ConsoleTerminal
    let corePin: ObjectIdentifier
    let opening: Int
    let tab: ConsoleTab
}

private struct ConsoleTerminalDetailHost: View {
    let selectedTerminal: ConsoleTerminal
    let deps: ConsoleDependencies
    let ui: ConsoleViewState
    let tab: ConsoleTab
    let currentTab: () -> ConsoleTab
    let onSelectAgent: (ConsoleAgent.ID) -> Void
    let onSelectTerminal: (ConsoleTerminal) -> Void
    let onBack: () -> Void

    var body: some View {
        let resolvedTerminal = deps.console.terminals.first(where: { $0.id == selectedTerminal.id })
            ?? selectedTerminal
        let corePin = ui.detailCores.pin(for: selectedTerminal, console: deps.console)
        KeyedContent(
            key: ConsoleTerminalDetailKey(
                terminal: resolvedTerminal,
                corePin: ObjectIdentifier(corePin),
                opening: ui.detailOpening,
                tab: tab)
        ) {
            WorkspaceTerminalDetailView(
                terminal: resolvedTerminal,
                console: deps.console,
                corePin: corePin,
                settings: deps.terminal,
                activity: deps.activity,
                onSelectAgent: onSelectAgent,
                onSelectTerminal: onSelectTerminal,
                isSelected: { [ui, deps, currentTab] in
                    ui.selectedTerminal?.id == selectedTerminal.id
                        && deps.notificationRouter.path.isEmpty
                        && currentTab() == tab
                },
                keyboardHandoff: ui.keyboardHandoff,
                agentSurface: deps.detailSurface,
                onBack: onBack)
                .id(ConsoleDetailIdentity(shown: .terminal(selectedTerminal.id), opening: ui.detailOpening))
        }
        .equatable()
    }
}

extension ConsoleView {
    func openHostFromSettings(_ id: Host.ID, opensHostHelper: Bool = false) {
        if isShowingSettingsSheet {
            pendingSettingsHost = (id, opensHostHelper)
            isShowingSettingsSheet = false
        } else {
            presentHosts(id, opensHostHelper: opensHostHelper)
        }
    }

    var shownSidebarLists: [ConsoleTab] {
        var lists: [ConsoleTab] = [.agents, .terminals]
        if console.isGitHubEnabled { lists.append(.github) }
        if console.isUsageEnabled { lists.append(.usage) }
        return lists
    }

    var gitHubShownSelection: GitHubItemLink? {
        gitHubSelection.flatMap { $0.host.id == console.gitHub.selectedHost?.id ? $0 : nil }
    }

    func leaveGitHub() {
        if isGitHubTabSelected { selectedTab.wrappedValue = shownListTab }
        isShowingGitHubListMenu = false
        gitHubSelection = nil
        gitHubSendRequest = nil
        gitHubWriteRequest = nil
    }

    func openUsage(for hostID: Host.ID) {
        usageScopeHostID = hostID
        isShowingHostsSheet = false
        selectedTab.wrappedValue = .usage
    }

    func openUsage(_ link: UsageWidgetLink.Target) {
        guard console.isUsageEnabled else { return }
        let hostID = link.hostID.flatMap { id in hosts.consoleHosts.contains { $0.id == id } ? id : nil }
        usageScopeHostID = hostID
        isShowingHostsSheet = false
        isShowingSettingsSheet = false
        selectedTab.wrappedValue = .usage
        usageLimitsRequested = link.showsLimits && hostID != nil
    }

    func leaveUsage() {
        if isUsageTabSelected { selectedTab.wrappedValue = shownListTab }
        usageScopeHostID = nil
        usageShowsLimits = false
        usageLimitsRequested = false
        isShowingUsageListMenu = false
    }

    @ViewBuilder
    func splitView(for tab: ConsoleTab) -> some View {
        if usesFullScreenPush || (tab == .agents && usesPhoneAgentsNavigation) {
            fullScreenStack(for: tab)
        } else {
            splitColumnView(for: tab)
        }
    }

    private func fullScreenStack(for tab: ConsoleTab) -> some View {
        let phoneAgents = tab == .agents && usesPhoneAgentsNavigation
        return NavigationStack {
            sidebarLists(showing: tab)
                .environment(\.isSidebarColumn, false)
                .navigationTitle(phoneAgents ? "" : tab.title)
                .navigationBarTitleDisplayMode(phoneAgents ? .inline : .automatic)
                .toolbar { toolbar(for: tab) }
                .overlay {
                    if toolbarHoldsListFilters(for: tab) { filterChoicesAnchor(for: tab) }
                }
                .navigationDestination(item: phoneAgents ? Bindable(ui).selectedWorkspaceID : .constant(nil)) { _ in
                    MainActorContent {
                        if let workspace = selectedWorkspace {
                            workspaceDetail(workspace)
                                .navigationTitle(workspace.title)
                                .navigationBarTitleDisplayMode(.large)
                                .toolbar {
                                    if let origin = workspaceLaunchOrigin(workspace) {
                                        ToolbarItem(placement: .topBarTrailing) {
                                            workspaceNewAgentButton(origin)
                                        }
                                    }
                                }
                        }
                    }
                    .navigationDestination(isPresented: fullScreenDetailPresented(for: tab, inWorkspace: true)) {
                        fullScreenDetail(for: tab)
                    }
                }
                .navigationDestination(isPresented: fullScreenDetailPresented(for: tab)) {
                    fullScreenDetail(for: tab)
                }
        }
        .environment(\.detailCrossfade, detailCrossfade)
        .background {
            ConsoleTabBarBridge(
                chromeScheme: tabBarChromeScheme, hidesBar: hidesTabBar, request: tabBarRequest)
        }
        .toolbarVisibility(hidesTabBar ? .hidden : .automatic, for: .tabBar)
    }

    @ViewBuilder
    private func fullScreenDetail(for tab: ConsoleTab) -> some View {
        if tab == currentTab {
            MainActorContent { detail(in: tab) }
                .readsVerticalToolbar()
                .environment(\.detailTopChromeInset, 0)
                .environment(\.detailBarRow, nil)
                .environment(\.detailSurfaceEdges, .all)
                .environment(\.revealDetailSidebar, nil)
                .environment(\.consoleHostFilter, hostFilter)
                .environment(\.agentSwitcherScroll, agentSwitcherScroll)
                .environment(\.showsDetailBackButton, true)
                .environment(\.showsDetailSidebarToggle, false)
                .background {
                    ConsoleDetailDepartureProbe(
                        tab: tab,
                        request: detailDeparture,
                        onDepart: { detailWillDepart(alongside: $0, in: $1) },
                        onLeaveForList: { detailWillLeaveForList(in: tab) }
                    )
                        .frame(width: 0, height: 0)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .onDisappear { detailColumnDidDisappear(in: tab) }
        }
    }

    private func splitColumnView(for tab: ConsoleTab) -> some View {
        GeometryReader { geometry in
            let presentation = ConsoleSplitPresentation(
                horizontalSizeClass: horizontalSizeClass,
                size: geometry.size,
                safeAreaInsets: geometry.safeAreaInsets)
            NavigationSplitView(
                columnVisibility: splitVisibilityBinding(for: tab, presentation: presentation),
                preferredCompactColumn: compactColumn(for: tab)
            ) {
                sidebarLists(showing: tab)
                    .environment(\.isSidebarColumn, presentation.usesRegularColumns)
                    .navigationTitle(tab.title)
                    .navigationBarTitleDisplayMode(usesSidebarNavigation ? .inline : .automatic)
                    .toolbar { toolbar(for: tab) }
                    .overlay {
                        if toolbarHoldsListFilters(for: tab) { filterChoicesAnchor(for: tab) }
                    }
                    .toolbar(removing: usesSidebarNavigation ? .title : nil)
                    .bottomBar {
                        if usesSidebarNavigation {
                            sidebarFooter(for: tab)
                        } else if horizontalSizeClass == .regular {
                            wideSidebarListMenus(for: tab)
                        }
                    }
                    .toolbar(removing: usesSidebarNavigation ? .sidebarToggle : nil)
                    .modifier(SplitColumnTheme(
                        colors: presentation.usesRegularColumns ? themeColors : nil, fill: \.raised))
                    .navigationSplitViewColumnWidth(
                        min: presentation.sidebarWidth.minimum,
                        ideal: presentation.sidebarWidth.ideal,
                        max: presentation.sidebarWidth.maximum)
            } detail: {
                if tab == currentTab {
                    NavigationStack {
                        MainActorContent { detail(in: tab) }
                            .readsVerticalToolbar()
                            .environment(
                                \.detailTopChromeInset,
                                horizontalSizeClass == .regular ? detailTopInset(for: tab) : 0)
                            .environment(
                                \.detailBarRow, horizontalSizeClass == .regular ? detailBar : nil)
                            .environment(\.detailSurfaceEdges, detailSurfaceEdges(for: tab))
                            .environment(\.revealDetailSidebar, sidebarReveal(for: tab))
                            .environment(\.consoleHostFilter, hostFilter)
                            .environment(\.agentSwitcherScroll, agentSwitcherScroll)
                            .environment(
                                \.showsDetailBackButton, !presentation.usesRegularColumns)
                            .environment(\.showsDetailSidebarToggle, detailShowsSidebarToggle(for: tab))
                            .toolbar {
                                if usesSidebarNavigation, detailShowsSidebarToggle(for: tab) {
                                    ToolbarItem(placement: .topBarLeading) {
                                        Button("Show Sidebar", systemImage: "sidebar.left") {
                                            withAnimation(reduceMotion ? nil : .snappy) {
                                                splitVisibilities[
                                                    tab, default: ConsoleSplitVisibilityState()
                                                ].showSidebar()
                                            }
                                        }
                                    }
                                }
                            }
                            .background {
                                if horizontalSizeClass == .regular {
                                    NavigationBarTopReader { detailBar = $0 }
                                } else {
                                    ConsoleDetailDepartureProbe(
                                        tab: tab,
                                        request: detailDeparture,
                                        onDepart: { detailWillDepart(alongside: $0, in: $1) },
                                        onLeaveForList: { detailWillLeaveForList(in: tab) }
                                    )
                                        .frame(width: 0, height: 0)
                                        .allowsHitTesting(false)
                                        .accessibilityHidden(true)
                                }
                            }
                            .modifier(SplitColumnTheme(
                                colors: presentation.usesRegularColumns ? themeColors : nil,
                                fill: \.background))
                            .overlay(alignment: .top) {
                                if horizontalSizeClass == .regular, !terminalOwnsTopEdge {
                                    Color(uiColor: .systemBackground)
                                        .frame(height: detailBar.top)
                                        .ignoresSafeArea(.container, edges: .top)
                                        .allowsHitTesting(false)
                                        .accessibilityHidden(true)
                                }
                            }
                    }
                    .onDisappear { detailColumnDidDisappear(in: tab) }
                }
            }
            .navigationSplitViewStyle(.automatic)
            .environment(\.detailCrossfade, detailCrossfade)
            .modifier(ConsoleSplitVisibilitySync(ui: ui, tab: tab, presentation: presentation))
        }
        .ignoresSafeArea(.container, edges: horizontalSizeClass == .regular ? .top : [])
        .background {
            ConsoleTabBarBridge(
                chromeScheme: tabBarChromeScheme, hidesBar: hidesTabBar, request: tabBarRequest)
        }
        .toolbarVisibility(hidesTabBar ? .hidden : .automatic, for: .tabBar)
    }

    @ViewBuilder
    func sidebarLists(showing tab: ConsoleTab) -> some View {
        if usesSidebarNavigation {
            ZStack {
                MainActorContent {
                    sidebar(for: .agents)
                        .modifier(SidebarListShown(isShown: tab == .agents))
                }
                if ui.hasVisitedTerminals || tab == .terminals {
                    MainActorContent {
                        sidebar(for: .terminals)
                            .modifier(SidebarListShown(isShown: tab == .terminals))
                    }
                }
            }
            .onChange(of: tab, initial: true) { _, active in
                if active == .terminals, !ui.hasVisitedTerminals {
                    ui.hasVisitedTerminals = true
                }
            }
            .searchable(
                text: tab == .terminals ? Bindable(ui).terminalSearchText : Bindable(ui).agentSearchText,
                isPresented: tab == .terminals
                    ? Bindable(ui).isTerminalSearchPresented : Bindable(ui).isAgentSearchPresented,
                placement: .navigationBarDrawer(displayMode: .automatic),
                prompt: tab == .terminals ? String(localized: "Search Terminals")
                    : listPresentation.scope == .workspaces ? String(localized: "Search Workspaces")
                    : String(localized: "Search Agents"))
            .searchFocused($focusedSearch, equals: tab)
            .sidebarSearchDrawer(following: tab)
            .overlay {
                GeometryReader { proxy in
                    let anchor = SidebarListMenu.anchor(
                        under: listMenuTitleFrame, in: proxy.frame(in: .global))
                    Color.clear
                        .frame(width: 1, height: 1)
                        .popover(isPresented: Bindable(ui).isShowingListMenu, arrowEdge: .top) {
                            SidebarListChoices(
                                shown: tab, lists: shownSidebarLists,
                                isPresented: Bindable(ui).isShowingListMenu, select: switchList(to:))
                        }
                        .position(anchor)
                }
                .ignoresSafeArea(.container, edges: .top)
                .allowsHitTesting(false)
            }
        } else {
            sidebar(for: tab)
        }
    }

    @ViewBuilder
    func sidebar(for tab: ConsoleTab) -> some View {
        switch tab {
        case .agents:
            MainActorContent {
                if usesPhoneAgentsNavigation {
                    phoneAgentsList
                } else if let workspace = selectedWorkspace, listPresentation.scope == .workspaces {
                    workspaceDetail(workspace)
                } else {
                    VStack(spacing: 0) {
                        consoleScopePicker
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                        MainActorContent {
                            switch listPresentation.scope {
                            case .agents: content
                            case .workspaces: workspaceList
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .overlay(alignment: .bottomTrailing) {
                            MainActorContent { agentHostIssueCornerOverlay }
                        }
                    }
                    .modifier(ConsoleListSearch(
                        text: Bindable(ui).agentSearchText, isPresented: Bindable(ui).isAgentSearchPresented,
                        focus: $focusedSearch, tab: .agents,
                        prompt: listPresentation.scope == .workspaces ? "Search Workspaces" : "Search Agents",
                        showsField: !usesSidebarNavigation, scrollActivity: ui.agentListScrollActivity))
                }
            }
            .onChange(of: selectedWorkspace != nil) { _, exists in
                if !exists, ui.selectedWorkspaceID != nil {
                    if usesPhoneAgentsNavigation { clearSelection() }
                    ui.selectedWorkspaceID = nil
                }
            }
        case .terminals:
            if hosts.consoleHosts.isEmpty {
                noHostsView
            } else {
                ConsoleTerminalSidebarView(
                    hosts: hosts,
                    console: console,
                    ui: ui,
                    selection: selectedItem,
                    usesMultiColumnGrid: usesFullScreenPush,
                    onOpen: { openTerminal($0, from: .terminals, bySidebar: true) },
                    onOpenHost: { openHostIssue($0) },
                    onRetryIssues: { retryVisibleHostIssues($0) },
                    isRetryingIssues: { isRetryingAnyHost(in: $0) })
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .bottomTrailing) {
                    MainActorContent { terminalHostIssueCornerOverlay }
                }
                .modifier(ConsoleListSearch(
                    text: Bindable(ui).terminalSearchText, isPresented: Bindable(ui).isTerminalSearchPresented,
                    focus: $focusedSearch, tab: .terminals,
                    prompt: "Search Terminals", showsField: !usesSidebarNavigation))
            }
        case .github, .usage, .hosts, .settings:
            EmptyView()
        }
    }

    private var phoneAgentsList: some View {
        VStack(spacing: 0) {
            consoleScopePicker
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            phoneAgentsSearch
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            ZStack {
                switch listPresentation.scope {
                case .agents:
                    MainActorContent { content }
                        .transition(reduceMotion ? .identity : .move(edge: .leading))
                case .workspaces:
                    MainActorContent { workspaceList }
                        .transition(reduceMotion ? .identity : .move(edge: .trailing))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: listPresentation.scope)
            .overlay(alignment: .bottomTrailing) {
                MainActorContent { agentHostIssueCornerOverlay }
            }
        }
    }

    private var phoneAgentsSearch: some View {
        let prompt: LocalizedStringKey = listPresentation.scope == .workspaces ? "Search Workspaces" : "Search Agents"
        return HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(
                prompt, text: Bindable(ui).agentSearchText, prompt: Text(prompt).foregroundStyle(.secondary))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($focusedSearch, equals: .agents)
                .onSubmit { focusedSearch = nil }
                .accessibilityIdentifier("console.agents-search")
            if !agentSearchText.isEmpty {
                Button("Clear Search", systemImage: "xmark.circle.fill") { ui.agentSearchText = "" }
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.secondary)
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(minHeight: 44)
        .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
    }

    var filtersByHost: Bool { Self.hostFilterChoices(in: hosts).count > 1 }

    func offersFilters(for tab: ConsoleTab) -> Bool {
        !hosts.consoleHosts.isEmpty && (tab == .agents || filtersByHost)
    }

    var foldsListFilters: Bool {
        !usesSidebarNavigation && dynamicTypeSize >= .xxLarge
    }

    func filterIsPresented(for tab: ConsoleTab) -> Binding<Bool> {
        Binding(
            get: { filterPopoverTab == tab },
            set: { shown in
                if shown {
                    filterPopoverTab = tab
                } else if filterPopoverTab == tab {
                    filterPopoverTab = nil
                }
            })
    }

    func filterChoices(for tab: ConsoleTab) -> some View {
        ConsoleListFilterChoices(
            hosts: Self.hostFilterChoices(in: hosts), hostFilter: hostFilterBinding,
            agentStatuses: tab == .agents ? listPresentation : nil,
            counts: statusFilterCounts)
            .presentationCompactAdaptation(.popover)
    }

    static let listFiltersItemID = "console.list-filters"
    static let listPresentationItemID = "console.list-presentation"

    func toolbarHoldsListFilters(for tab: ConsoleTab) -> Bool {
        !usesSidebarNavigation && (!usesSplitColumns || (tab == .agents && usesPhoneAgentsNavigation))
    }

    func openFilterChoices(for tab: ConsoleTab, from itemID: String) {
        if toolbarHoldsListFilters(for: tab) {
            ui.filterAnchorItem = itemID
            ui.filterAnchorFrame = ui.listBarItems.frame(ofItem: itemID)
        }
        filterPopoverTab = tab
    }

    func relocateFilterChoices() {
        guard let item = ui.filterAnchorItem else { return }
        Task { @MainActor in
            ui.filterAnchorFrame = ui.listBarItems.frame(ofItem: item) ?? ui.filterAnchorFrame
        }
    }

    func presentingFilterChoices(
        _ control: some View, for tab: ConsoleTab, when presents: Bool = true
    ) -> some View {
        control.popover(isPresented: presents ? filterIsPresented(for: tab) : .constant(false)) {
            filterChoices(for: tab)
        }
    }

    func filterChoicesAnchor(for tab: ConsoleTab) -> some View {
        GeometryReader { proxy in
            Color.clear
                .frame(width: 1, height: 1)
                .popover(isPresented: filterIsPresented(for: tab), arrowEdge: .top) {
                    filterChoices(for: tab)
                }
                .position(ConsoleListFilterChoices.anchor(
                    under: ui.filterAnchorFrame, in: proxy.frame(in: .global)))
        }
        .background(BarItemLocatorView(locator: ui.listBarItems))
        .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in relocateFilterChoices() }
        .ignoresSafeArea(.container, edges: .top)
        .allowsHitTesting(false)
    }

    func filterButton(for tab: ConsoleTab) -> some View {
        let isFiltered = !hostFilter.isEmpty || (tab == .agents && !listPresentation.statusFilter.isEmpty)
        return Button {
            openFilterChoices(for: tab, from: Self.listFiltersItemID)
        } label: {
            Label(
                tab == .agents ? (listPresentation.scope == .workspaces ? "Filter Workspaces" : "Filter Agents")
                    : "Filter by Host",
                systemImage: isFiltered
                    ? "line.3.horizontal.decrease.circle.fill"
                    : "line.3.horizontal.decrease.circle")
        }
        .accessibilityValue(isFiltered ? "Filtered" : "All")
    }

    @ViewBuilder
    func presentationMenu(for tab: ConsoleTab) -> some View {
        if tab == .terminals {
            Menu {
                Picker("Terminal presentation", selection: terminalPresentationBinding) {
                    ForEach(TerminalListPresentationMode.allCases) { @Sendable mode in
                        Label(mode.title, systemImage: mode.systemImage).tag(mode)
                    }
                }
                Section {
                    Button("Workspace Groups…", systemImage: "folder") {
                        workspaceGroupsSheet = .manage(hostIDs: nil)
                    }
                }
                if foldsListFilters, offersFilters(for: tab) {
                    Section {
                        Button("Filter by Host", systemImage: "line.3.horizontal.decrease.circle") {
                            openFilterChoices(for: tab, from: Self.listPresentationItemID)
                        }
                    }
                }
            } label: {
                Label("Presentation", systemImage: terminalPresentation.mode.systemImage)
            }
            .accessibilityLabel("Terminal list presentation")
            .accessibilityValue(terminalPresentation.mode.title)
        } else {
            let showsWorkspaces = listPresentation.scope == .workspaces
            Menu {
                if showsWorkspaces {
                    Picker("Presentation", selection: Binding(
                        get: { listPresentation.workspaceMode },
                        set: { listPresentation.selectWorkspaceMode($0) }
                    )) {
                        ForEach(ConsoleWorkspaceListMode.allCases) { @Sendable mode in
                            Label(mode.title, systemImage: mode.systemImage).tag(mode)
                        }
                    }
                } else {
                    Picker("Presentation", selection: presentationModeBinding) {
                        ForEach(ConsoleListPresentationMode.allCases) { @Sendable mode in
                            Label(mode.title, systemImage: mode.systemImage).tag(mode)
                        }
                    }
                }
                Section {
                    Button("Workspace Groups…", systemImage: "folder") {
                        workspaceGroupsSheet = .manage(hostIDs: nil)
                    }
                }
                if foldsListFilters, offersFilters(for: tab) {
                    Section {
                        Button(
                            showsWorkspaces ? "Filter Workspaces" : "Filter Agents",
                            systemImage: "line.3.horizontal.decrease.circle"
                        ) {
                            openFilterChoices(for: tab, from: Self.listPresentationItemID)
                        }
                    }
                }
            } label: {
                Label("Presentation", systemImage: "list.bullet")
            }
            .accessibilityLabel(showsWorkspaces ? "Workspace list presentation" : "Agent list presentation")
            .accessibilityValue(showsWorkspaces ? listPresentation.workspaceMode.title : listPresentation.mode.title)
        }
    }

    func overviewButton(for tab: ConsoleTab) -> some View {
        Button("Overview", systemImage: "square.grid.2x2") {
            ui.homeOverview = HomeOverviewEntry(tab: tab, visit: TerminalOverviewVisit())
        }
        .accessibilityIdentifier("console.overview")
    }

    @ToolbarContentBuilder
    func toolbar(for tab: ConsoleTab) -> some ToolbarContent {
        let phoneAgents = tab == .agents && usesPhoneAgentsNavigation
        let listPlacement: ToolbarItemPlacement = usesFullScreenPush ? .topBarLeading : .primaryAction
        if usesSidebarNavigation {
            ToolbarItem(placement: .topBarLeading) {
                SidebarListMenu(
                    shown: tab, lists: shownSidebarLists,
                    isPresented: Bindable(ui).isShowingListMenu, frame: Bindable(ui).listMenuTitleFrame)
            }
            .toolbarItemBackground(.hidden)
        }
        if toolbarHoldsListFilters(for: tab), offersFilters(for: tab), !foldsListFilters {
            ToolbarItem(placement: listPlacement) {
                filterButton(for: tab)
                    .hoverEffect(.highlight)
                    .accessibilityIdentifier(Self.listFiltersItemID)
            }
        }
        if toolbarHoldsListFilters(for: tab), !hosts.consoleHosts.isEmpty {
            ToolbarItem(placement: listPlacement) {
                presentationMenu(for: tab)
                    .hoverEffect(.highlight)
                    .accessibilityIdentifier(Self.listPresentationItemID)
            }
            ToolbarItem(placement: listPlacement) {
                overviewButton(for: tab)
                    .hoverEffect(.highlight)
            }
        }
        if usesSidebarNavigation {
            ToolbarItem(placement: .primaryAction) {
                HStack(spacing: 0) {
                    if !hosts.consoleHosts.isEmpty { newItemButton(for: tab) }
                    Button("Hide Sidebar", systemImage: "sidebar.left") {
                        withAnimation(reduceMotion ? nil : .snappy) {
                            splitVisibilities[tab, default: ConsoleSplitVisibilityState()]
                                .hideSidebar()
                        }
                    }
                }
                .buttonStyle(SidebarIconButtonStyle())
            }
            .toolbarItemBackground(.hidden)
        } else if phoneAgents || !usesSplitColumns, !hosts.consoleHosts.isEmpty {
            ToolbarItem(placement: .primaryAction) {
                newItemButton(for: tab).hoverEffect(.highlight)
            }
        } else if !usesSidebarNavigation, settingsUnderHosts, hosts.consoleHosts.isEmpty {
            ToolbarItem(placement: .primaryAction) {
                Button(ConsoleTab.settings.title, systemImage: "gearshape") {
                    showSettings()
                }
                .accessibilityIdentifier("console.empty.settings")
            }
        }
    }

    func wideSidebarListMenus(for tab: ConsoleTab) -> some View {
        HStack(spacing: 4) {
            Spacer(minLength: 0)
            if offersFilters(for: tab), !foldsListFilters {
                presentingFilterChoices(filterButton(for: tab), for: tab).roundPointerHighlight()
            }
            if !hosts.consoleHosts.isEmpty {
                presentingFilterChoices(presentationMenu(for: tab), for: tab, when: foldsListFilters)
                    .roundPointerHighlight()
                overviewButton(for: tab).roundPointerHighlight()
                newItemButton(for: tab)
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(SidebarIconButtonStyle())
        .menuStyle(.button)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    func newItemButton(for tab: ConsoleTab) -> some View {
        MainActorContent {
            if offersNewItem(on: tab) {
                if tab == .terminals {
                    Button("New Terminal", systemImage: "plus") { isStartingTerminal = true }
                } else if !usesPhoneAgentsNavigation, listPresentation.scope == .workspaces,
                    let workspace = selectedWorkspace
                {
                    if let origin = workspaceLaunchOrigin(workspace) {
                        workspaceNewAgentButton(origin)
                    }
                } else {
                    Menu {
                        Button("New Agent", systemImage: "plus") { startAgentRequest = StartAgentRequest() }
                        Button("Resume", systemImage: "clock.arrow.circlepath") {
                            isResumingConversation = true
                        }
                        if offersNewItem(on: .terminals) {
                            Button("New Terminal", systemImage: "terminal") { isStartingTerminal = true }
                        }
                    } label: {
                        Label("New", systemImage: "plus")
                    }
                    .menuStyle(.button)
                }
            }
        }
    }

    func offersNewItem(on tab: ConsoleTab) -> Bool {
        hosts.consoleHosts.offersNewItem(
            listsTerminals: tab == .terminals, capabilities: { console.capabilities(for: $0) })
    }

    func sidebarFooter(for tab: ConsoleTab) -> some View {
        HStack(spacing: 4) {
            Button(ConsoleTab.hosts.title, systemImage: "server.rack") { showHosts() }
                .overlay(alignment: .topTrailing) { HostUpdatesBadgeOverlay() }
            Button(ConsoleTab.settings.title, systemImage: "gearshape") { showSettings() }
            Spacer(minLength: 0)
            if offersFilters(for: tab), !foldsListFilters {
                presentingFilterChoices(filterButton(for: tab), for: tab).roundPointerHighlight()
            }
            if !hosts.consoleHosts.isEmpty {
                presentationMenu(for: tab).roundPointerHighlight()
                overviewButton(for: tab).roundPointerHighlight()
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(SidebarIconButtonStyle())
        .menuStyle(.button)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    var terminalPresentationBinding: Binding<TerminalListPresentationMode> {
        Binding(
            get: { terminalPresentation.mode },
            set: { mode in
                withAnimation(reduceMotion ? nil : .snappy) { terminalPresentation.select(mode) }
            })
    }

    @ViewBuilder
    func detail(in tab: ConsoleTab) -> some View {
        if let id = notificationRouter.path.last {
            if let receipt = matchingRemovedWorktreeReceipt(for: id) {
                removedWorktreeSurface(receipt, in: tab)
            } else if let agent = console.detailAgent(for: id) ?? compactPop.closingAgent(for: id) {
                ConsoleAgentDetailHost(
                    agent: agent,
                    deps: deps,
                    ui: ui,
                    tab: tab,
                    currentTab: { currentTab },
                    makeDetailBuilderPass: { detailBuilderPass(scenePhase: $0) },
                    sceneRouting: sceneRouting,
                    shellRoute: shellRoute(over: id),
                    onSwitch: { selectAgent($0) },
                    onClosed: { leaveDetail(in: tab, closingAgent: agent) },
                    onSelectTerminal: { selectTerminal($0) },
                    onChangesDidClose: { changesDidClose(in: tab) })
            } else {
                let presentation = MissingAgentPresentation(
                    agentID: id, console: console, hosts: hosts)
                missingAgentSurface(
                    presentation,
                    isRestoring: console.isRestoringSavedChats(on: id.hostID),
                    in: tab)
            }
        } else if let selectedTerminal {
            ConsoleTerminalDetailHost(
                selectedTerminal: selectedTerminal,
                deps: deps,
                ui: ui,
                tab: tab,
                currentTab: { currentTab },
                onSelectAgent: { selectAgent($0) },
                onSelectTerminal: { openTerminal($0, from: tab) },
                onBack: { leaveDetail(in: tab) })
        } else {
            ConsoleEmptyDetailView(
                presentation: ConsoleEmptyDetailPresentation(
                    hasHosts: !hosts.consoleHosts.isEmpty,
                    showsAgentsAction: splitVisibility(for: tab).showsAgentsAction,
                    listsTerminals: tab == .terminals,
                    offersNewItem: offersNewItem(on: tab))
            ) { action in
                switch action {
                case .showAgents:
                    withAnimation(reduceMotion ? nil : .snappy) {
                        splitVisibilities[tab, default: ConsoleSplitVisibilityState()]
                            .showSidebar()
                    }
                case .newAgent:
                    if tab == .terminals {
                        isStartingTerminal = true
                    } else {
                        startAgentRequest = StartAgentRequest()
                    }
                case .hosts: presentHosts()
                }
            }
        }
    }

    func matchingRemovedWorktreeReceipt(
        for id: ConsoleAgent.ID
    ) -> WorktreeRemovalReceipt? {
        RemovedWorktreeSelection.receipt(
            for: id,
            agents: console.agents,
            receipts: console.removedWorktreesByAgent)
    }

    func removedWorktreeSurface(
        _ receipt: WorktreeRemovalReceipt,
        in tab: ConsoleTab
    ) -> some View {
        ContentUnavailableView {
            Label("Worktree Removed", systemImage: "checkmark.circle")
        } description: {
            Text(
                "The checkout at \(receipt.request.identity.checkoutPath) was removed and its workspace was closed. No branch was deleted."
            )
        } actions: {
            Button("Back to Console") { leaveDetail(in: tab) }
                .buttonStyle(.borderedProminent)
                .hoverEffect(.highlight)
        }
    }

    @ViewBuilder
    func missingAgentSurface(
        _ presentation: MissingAgentPresentation,
        isRestoring: Bool,
        in tab: ConsoleTab
    ) -> some View {
        let isCertBlocked = !isRestoring
            && (presentation.cause == .hostFailed || presentation.cause == .hostReconnecting)
            && SSHCertificateProfileStore.shared.actionableIssue(
                forProfileID: presentation.certificateProfileID) != nil
        if isCertBlocked {
            MissingAgentUnavailableView(presentation: presentation) { leaveDetail(in: tab) }
        } else if isRestoring || presentation.renderingMode == .progress {
            MissingAgentProgressView(
                presentation: presentation,
                theme: terminal.themes.selection(for: themeAppearance),
                appearance: themeAppearance,
                showsStatus: !isRestoring)
        } else {
            MissingAgentUnavailableView(presentation: presentation) { leaveDetail(in: tab) }
        }
    }
}

private struct MissingAgentUnavailableView: View {
    let presentation: MissingAgentPresentation
    let onBack: () -> Void

    @State private var profileStore = SSHCertificateProfileStore.shared
    @State private var renewal = SSHCertificateRenewalController()

    private var actionableCertIssue: ActionableSSHCertificateIssue? {
        guard presentation.cause == .hostFailed || presentation.cause == .hostReconnecting else {
            return nil
        }
        return profileStore.actionableIssue(forProfileID: presentation.certificateProfileID)
    }

    var body: some View {
        Group {
            if let certIssue = actionableCertIssue {
                SSHCertificateUnavailableView(
                    issue: certIssue,
                    controller: renewal,
                    hostName: presentation.hostName,
                    sourceID: "missingAgent.\(certIssue.profile.id)",
                    accessibilityID: "console.agentUnavailable.renewCertificate")
            } else {
                ContentUnavailableView {
                    Label(presentation.title, systemImage: presentation.systemImage)
                } description: {
                    Text(presentation.message)
                } actions: {
                    if presentation.cause == .paneGone {
                        Button("Back to Agents", action: onBack)
                            .buttonStyle(UnavailableCapsuleStyle(prominence: .primary))
                            .fixedSize(horizontal: true, vertical: false)
                            .hoverEffect(.highlight)
                            .accessibilityIdentifier("console.agentGone.backToAgents")
                    }
                }
            }
        }
        .sshCertificateRenewalSheets(controller: renewal)
    }
}

private struct ConsoleSplitVisibilitySync: ViewModifier {
    let ui: ConsoleViewState
    let tab: ConsoleTab
    let presentation: ConsoleSplitPresentation

    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .onChange(of: scenePhase, initial: true) { _, phase in
                ui.isInBackground = phase == .background
                guard phase != .background else { return }
                sync(tab: tab, presentation: presentation)
            }
            .onChange(of: presentation, initial: true) { _, presentation in
                guard scenePhase != .background else { return }
                sync(tab: tab, presentation: presentation)
            }
            .onChange(of: tab) { _, tab in
                sync(tab: tab, presentation: presentation)
            }
    }

    private func sync(tab: ConsoleTab, presentation: ConsoleSplitPresentation) {
        var state = ui.splitVisibilities[tab] ?? ConsoleSplitVisibilityState()
        if state.update(from: presentation) {
            ui.splitVisibilities[tab] = state
        }
    }
}
