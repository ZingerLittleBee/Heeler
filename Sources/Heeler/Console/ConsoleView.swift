import Observation
import SwiftUI
import UIKit
import HeelerExtensionCore
import HeelerCore
import HeelerDomain

struct ConsoleDependencies {
    let hosts: HostStore
    let console: ConsoleStore
    let terminal: TerminalSettings
    let inputMode: AgentInputModeSettings
    let detailSurface: AgentDetailSurfaceSettings
    let appearance: AppAppearanceSettings
    let pushRegistration: PushRegistrationStore
    let notificationPreferences: NotificationPreferencesStore
    let relaySettings: NotificationRelaySettings
    let notificationRouter: AgentNotificationRouter
    let liveActivities: HostLiveActivityCoordinator
    let activity: AppActivityCoordinator
}

@MainActor
@Observable
final class ConsoleViewState {
    var selectedTerminal: ConsoleTerminal? = nil
    var titleRename: AgentTitleRenameStore? = nil
    var listTab: ConsoleTab? = nil
    var isHostsTabSelected = false
    var isSettingsTabSelected = false
    var isUsageTabSelected = false
    var isGitHubTabSelected = false
    var isShowingGitHubListMenu = false
    var gitHubListMenuTitleFrame: CGRect? = nil
    var isSettingsShownUnderHosts = false
    var gitHubTerminalHostID: Host.ID? = nil
    var gitHubSelection: GitHubItemLink? = nil
    var gitHubSendRequest: GitHubSendRequest? = nil
    var gitHubWriteRequest: GitHubWriteSheetRequest? = nil
    var usageScopeHostID: Host.ID? = nil
    var usageMetric = AgentUsageMetric.cost
    var usageShowsLimits = false
    var usageLimitsRequested = false
    var isShowingUsageListMenu = false
    var usageListMenuTitleFrame: CGRect? = nil
    var isShowingHostsSheet = false
    var isShowingSettingsSheet = false
    var isTryingDemo = false
    var pendingSettingsHost: (id: Host.ID, opensHostHelper: Bool)? = nil
    var isShowingListMenu = false
    var listMenuTitleFrame: CGRect? = nil
    var isStartingTerminal = false
    var homeOverview: HomeOverviewEntry? = nil
    @ObservationIgnored var homeOverviewPick: TerminalOverviewPick? = nil
    @ObservationIgnored var homeOverviewOrigin: HomeOverviewEntry? = nil
    var detailBar = NavigationBarBand()
    var agentShowingChanges: ConsoleAgent.ID? = nil
    var leavingSection: ConsoleWorkspaceSection.ID? = nil
    var foldingSection: ConsoleWorkspaceSection.ID? = nil
    var foldGeneration = 0
    var agentShowingChat: ConsoleAgent.ID? = nil
    var agentShellRoute: AgentShellRoute? = nil
    var rememberedSelections: [ConsoleTab: ParkedSelection] = [:]
    var detailOpening = 0
    var hostsTabRequest: ConsoleHostsTabRequest? = nil
    var hostsTabGeneration = 0
    var settingsTabGeneration = 0
    var startAgentRequest: StartAgentRequest? = nil
    var isResumingConversation = false
    var tabRename: TabRenameRequest? = nil
    var movePaneRequest: MovePaneRequest? = nil
    var handOffRequest: HandOffRequest? = nil
    var workspaceGroupRequest: ConsoleWorkspaceGroupRequest? = nil
    var repositoryIconRequest: ConsoleRepositoryIconRequest? = nil
    var connectionDetailRequest: ConsoleConnectionDetailRequest? = nil
    var isShowingHostIssues = false
    var hostIssuesLastFailures: [Host.ID: TransportError] = [:]
    var manualReconnectInFlightHostIDs: Set<Host.ID> = []
    var filterPopoverTab: ConsoleTab? = nil
    var filterAnchorFrame: CGRect? = nil
    var filterAnchorItem: String? = nil
    var agentSearchText = ""
    var terminalSearchText = ""
    var isAgentSearchPresented = false
    var isTerminalSearchPresented = false
    var tabCloseError: String? = nil
    var pendingTabClose: ConsoleAgent? = nil
    var pendingSavedChatRemoval: ConsoleAgent? = nil
    var splitVisibilities: [ConsoleTab: ConsoleSplitVisibilityState] = [:]
    var listPick: ConsoleListPick? = nil
    var hasVisitedTerminals = false
    var didMountAuxiliaryHosts = false
    var visitedTabs: Set<ConsoleTab> = []
    var hostsTabBadge: HostUpdatesSnapshot.Badge? = nil

    @ObservationIgnored let listBarItems = BarItemLocator()
    @ObservationIgnored var isInBackground = false
    @ObservationIgnored var initialListTab: ConsoleTab? = nil
    @ObservationIgnored var lastPresentedSheet: ConsoleActiveSheet? = nil
    @ObservationIgnored private let listPresentationDefaults: UserDefaults
    @ObservationIgnored private var _terminalPresentation: TerminalListPresentationStore?
    @ObservationIgnored private var _keyboardInset: TerminalKeyboardInset?
    @ObservationIgnored let detailCores = ConsoleDetailCores()
    @ObservationIgnored let commandRegistry = ConsoleCommandRegistry()
    @ObservationIgnored let listPresentation: ConsoleListPresentationStore
    @ObservationIgnored let terminalRowActions = TerminalRowActions()
    @ObservationIgnored let repositoryPull = ConsoleRepositoryPull()
    @ObservationIgnored let railExpansion = ConsoleRailExpansion()
    @ObservationIgnored var selectionSeenInRail: ConsoleSelection?
    @ObservationIgnored let agentListScrollActivity = ConsoleScrollActivity()
    @ObservationIgnored let keyboardHandoff = TerminalKeyboardHandoff(hardwareKeyboard: .system)
    @ObservationIgnored let detailCrossfade = DetailCrossfade()
    @ObservationIgnored let agentSwitcherScroll = TerminalAgentSwitcherScroll()
    @ObservationIgnored let tabBarRequest = ConsoleTabBarBridge.Request()
    @ObservationIgnored let tabDock = ConsoleTabDockState()
    @ObservationIgnored let detailDeparture = ConsoleDetailDepartureProbe.Request()
    @ObservationIgnored let compactPop = CompactPop()
    @ObservationIgnored let passTracker = ConsolePassTracker()

    init(listPresentationDefaults: UserDefaults = .standard) {
        self.listPresentationDefaults = listPresentationDefaults
        listPresentation = ConsoleListPresentationStore(defaults: listPresentationDefaults)
    }

    var terminalPresentation: TerminalListPresentationStore {
        if let existing = _terminalPresentation { return existing }
        let created = TerminalListPresentationStore(defaults: listPresentationDefaults)
        _terminalPresentation = created
        return created
    }

    var keyboardInset: TerminalKeyboardInset {
        if let existing = _keyboardInset { return existing }
        let created = TerminalKeyboardInset()
        _keyboardInset = created
        return created
    }
}

struct ConsoleView: View {
    let deps: ConsoleDependencies
    let bannerStore: AgentNotificationBannerStore

    @State var ui: ConsoleViewState
    @State private var whatsNewActions = WhatsNewConsoleActions()
    @SceneStorage("console.list-tab") var sceneListTab = ""
    @AppStorage("console.last-list-tab") var lastListTab: ConsoleTab = .agents
    @AppStorage(ConsoleIPadLayoutMode.defaultsKey) var iPadLayoutMode = ConsoleIPadLayoutMode.sidebar
    @FocusState var focusedSearch: ConsoleTab?
    @Environment(\.horizontalSizeClass) var horizontalSizeClass
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.themeAppearance) var themeAppearance
    @Environment(\.themeColors) var themeColors
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.dynamicTypeSize) var dynamicTypeSize
    @Environment(\.sceneWindow) var sceneWindow
    @Environment(\.openWindow) var openWindow
    @Environment(\.supportsMultipleWindows) var supportsMultipleWindows
    @Environment(\.agentSceneRouting) var sceneRouting
    @Environment(\.openURL) var openURL

    init(
        hosts: HostStore,
        console: ConsoleStore,
        terminal: TerminalSettings,
        inputMode: AgentInputModeSettings,
        detailSurface: AgentDetailSurfaceSettings,
        appearance: AppAppearanceSettings,
        pushRegistration: PushRegistrationStore,
        notificationPreferences: NotificationPreferencesStore,
        relaySettings: NotificationRelaySettings,
        notificationRouter: AgentNotificationRouter,
        bannerStore: AgentNotificationBannerStore,
        liveActivities: HostLiveActivityCoordinator,
        activity: AppActivityCoordinator,
        listPresentationDefaults: UserDefaults = .standard
    ) {
        _ui = State(initialValue: ConsoleViewState(listPresentationDefaults: listPresentationDefaults))
        self.deps = ConsoleDependencies(
            hosts: hosts,
            console: console,
            terminal: terminal,
            inputMode: inputMode,
            detailSurface: detailSurface,
            appearance: appearance,
            pushRegistration: pushRegistration,
            notificationPreferences: notificationPreferences,
            relaySettings: relaySettings,
            notificationRouter: notificationRouter,
            liveActivities: liveActivities,
            activity: activity)
        self.bannerStore = bannerStore
    }

    var hosts: HostStore { deps.hosts }
    var console: ConsoleStore { deps.console }
    var terminal: TerminalSettings { deps.terminal }
    var inputMode: AgentInputModeSettings { deps.inputMode }
    var detailSurface: AgentDetailSurfaceSettings { deps.detailSurface }
    var notificationRouter: AgentNotificationRouter { deps.notificationRouter }
    var activity: AppActivityCoordinator { deps.activity }

    var selectedTerminal: ConsoleTerminal? {
        get { ui.selectedTerminal }
        nonmutating set { ui.selectedTerminal = newValue }
    }
    var titleRename: AgentTitleRenameStore? {
        get { ui.titleRename }
        nonmutating set { ui.titleRename = newValue }
    }
    var listTab: ConsoleTab? {
        get { ui.listTab }
        nonmutating set { ui.listTab = newValue }
    }
    var isHostsTabSelected: Bool {
        get { ui.isHostsTabSelected }
        nonmutating set { ui.isHostsTabSelected = newValue }
    }
    var isSettingsTabSelected: Bool {
        get { ui.isSettingsTabSelected }
        nonmutating set { ui.isSettingsTabSelected = newValue }
    }
    var isUsageTabSelected: Bool {
        get { ui.isUsageTabSelected }
        nonmutating set { ui.isUsageTabSelected = newValue }
    }
    var isGitHubTabSelected: Bool {
        get { ui.isGitHubTabSelected }
        nonmutating set { ui.isGitHubTabSelected = newValue }
    }
    var isShowingGitHubListMenu: Bool {
        get { ui.isShowingGitHubListMenu }
        nonmutating set { ui.isShowingGitHubListMenu = newValue }
    }
    var isSettingsShownUnderHosts: Bool {
        get { ui.isSettingsShownUnderHosts }
        nonmutating set { ui.isSettingsShownUnderHosts = newValue }
    }
    var gitHubSelection: GitHubItemLink? {
        get { ui.gitHubSelection }
        nonmutating set { ui.gitHubSelection = newValue }
    }
    var gitHubSendRequest: GitHubSendRequest? {
        get { ui.gitHubSendRequest }
        nonmutating set { ui.gitHubSendRequest = newValue }
    }
    var gitHubWriteRequest: GitHubWriteSheetRequest? {
        get { ui.gitHubWriteRequest }
        nonmutating set { ui.gitHubWriteRequest = newValue }
    }
    var usageScopeHostID: Host.ID? {
        get { ui.usageScopeHostID }
        nonmutating set { ui.usageScopeHostID = newValue }
    }
    var usageShowsLimits: Bool {
        get { ui.usageShowsLimits }
        nonmutating set { ui.usageShowsLimits = newValue }
    }
    var usageLimitsRequested: Bool {
        get { ui.usageLimitsRequested }
        nonmutating set { ui.usageLimitsRequested = newValue }
    }
    var isShowingUsageListMenu: Bool {
        get { ui.isShowingUsageListMenu }
        nonmutating set { ui.isShowingUsageListMenu = newValue }
    }
    var isShowingHostsSheet: Bool {
        get { ui.isShowingHostsSheet }
        nonmutating set { ui.isShowingHostsSheet = newValue }
    }
    var isShowingSettingsSheet: Bool {
        get { ui.isShowingSettingsSheet }
        nonmutating set { ui.isShowingSettingsSheet = newValue }
    }
    var pendingSettingsHost: (id: Host.ID, opensHostHelper: Bool)? {
        get { ui.pendingSettingsHost }
        nonmutating set { ui.pendingSettingsHost = newValue }
    }
    var listMenuTitleFrame: CGRect? {
        get { ui.listMenuTitleFrame }
        nonmutating set { ui.listMenuTitleFrame = newValue }
    }
    var isStartingTerminal: Bool {
        get { ui.isStartingTerminal }
        nonmutating set { ui.isStartingTerminal = newValue }
    }
    var terminalPresentation: TerminalListPresentationStore { ui.terminalPresentation }
    var detailBar: NavigationBarBand {
        get { ui.detailBar }
        nonmutating set { ui.detailBar = newValue }
    }
    var agentShowingChanges: ConsoleAgent.ID? {
        get { ui.agentShowingChanges }
        nonmutating set { ui.agentShowingChanges = newValue }
    }
    var leavingSection: ConsoleWorkspaceSection.ID? {
        get { ui.leavingSection }
        nonmutating set { ui.leavingSection = newValue }
    }
    var foldingSection: ConsoleWorkspaceSection.ID? {
        get { ui.foldingSection }
        nonmutating set { ui.foldingSection = newValue }
    }
    var foldGeneration: Int {
        get { ui.foldGeneration }
        nonmutating set { ui.foldGeneration = newValue }
    }
    var agentShowingChat: ConsoleAgent.ID? {
        get { ui.agentShowingChat }
        nonmutating set { ui.agentShowingChat = newValue }
    }
    var agentShellRoute: AgentShellRoute? {
        get { ui.agentShellRoute }
        nonmutating set { ui.agentShellRoute = newValue }
    }
    var rememberedSelections: [ConsoleTab: ParkedSelection] {
        get { ui.rememberedSelections }
        nonmutating set { ui.rememberedSelections = newValue }
    }
    var detailCores: ConsoleDetailCores { ui.detailCores }
    var detailOpening: Int {
        get { ui.detailOpening }
        nonmutating set { ui.detailOpening = newValue }
    }
    var hostsTabRequest: ConsoleHostsTabRequest? {
        get { ui.hostsTabRequest }
        nonmutating set { ui.hostsTabRequest = newValue }
    }
    var hostsTabGeneration: Int {
        get { ui.hostsTabGeneration }
        nonmutating set { ui.hostsTabGeneration = newValue }
    }
    var settingsTabGeneration: Int {
        get { ui.settingsTabGeneration }
        nonmutating set { ui.settingsTabGeneration = newValue }
    }
    var startAgentRequest: StartAgentRequest? {
        get { ui.startAgentRequest }
        nonmutating set { ui.startAgentRequest = newValue }
    }
    var isResumingConversation: Bool {
        get { ui.isResumingConversation }
        nonmutating set { ui.isResumingConversation = newValue }
    }
    var tabRename: TabRenameRequest? {
        get { ui.tabRename }
        nonmutating set { ui.tabRename = newValue }
    }
    var movePaneRequest: MovePaneRequest? {
        get { ui.movePaneRequest }
        nonmutating set { ui.movePaneRequest = newValue }
    }
    var handOffRequest: HandOffRequest? {
        get { ui.handOffRequest }
        nonmutating set { ui.handOffRequest = newValue }
    }
    var connectionDetailRequest: ConsoleConnectionDetailRequest? {
        get { ui.connectionDetailRequest }
        nonmutating set { ui.connectionDetailRequest = newValue }
    }
    var isShowingHostIssues: Bool {
        get { ui.isShowingHostIssues }
        nonmutating set { ui.isShowingHostIssues = newValue }
    }
    var manualReconnectInFlightHostIDs: Set<Host.ID> {
        get { ui.manualReconnectInFlightHostIDs }
        nonmutating set { ui.manualReconnectInFlightHostIDs = newValue }
    }
    var filterPopoverTab: ConsoleTab? {
        get { ui.filterPopoverTab }
        nonmutating set { ui.filterPopoverTab = newValue }
    }
    var agentSearchText: String {
        get { ui.agentSearchText }
        nonmutating set { ui.agentSearchText = newValue }
    }
    var terminalSearchText: String {
        get { ui.terminalSearchText }
        nonmutating set { ui.terminalSearchText = newValue }
    }
    var isAgentSearchPresented: Bool {
        get { ui.isAgentSearchPresented }
        nonmutating set { ui.isAgentSearchPresented = newValue }
    }
    var isTerminalSearchPresented: Bool {
        get { ui.isTerminalSearchPresented }
        nonmutating set { ui.isTerminalSearchPresented = newValue }
    }
    var commandRegistry: ConsoleCommandRegistry { ui.commandRegistry }
    var tabCloseError: String? {
        get { ui.tabCloseError }
        nonmutating set { ui.tabCloseError = newValue }
    }
    var pendingTabClose: ConsoleAgent? {
        get { ui.pendingTabClose }
        nonmutating set { ui.pendingTabClose = newValue }
    }
    var pendingSavedChatRemoval: ConsoleAgent? {
        get { ui.pendingSavedChatRemoval }
        nonmutating set { ui.pendingSavedChatRemoval = newValue }
    }
    var listPresentation: ConsoleListPresentationStore { ui.listPresentation }
    var keyboardHandoff: TerminalKeyboardHandoff { ui.keyboardHandoff }
    var splitVisibilities: [ConsoleTab: ConsoleSplitVisibilityState] {
        get { ui.splitVisibilities }
        nonmutating set { ui.splitVisibilities = newValue }
    }
    var detailCrossfade: DetailCrossfade { ui.detailCrossfade }
    var agentSwitcherScroll: TerminalAgentSwitcherScroll { ui.agentSwitcherScroll }
    var tabBarRequest: ConsoleTabBarBridge.Request { ui.tabBarRequest }
    var detailDeparture: ConsoleDetailDepartureProbe.Request { ui.detailDeparture }
    var compactPop: CompactPop { ui.compactPop }
    var passTracker: ConsolePassTracker { ui.passTracker }

    var hostFilter: Set<Host.ID> { listPresentation.hostFilter }

    var hostFilterBinding: Binding<Set<Host.ID>> {
        Binding(
            get: { listPresentation.hostFilter },
            set: { listPresentation.setHostFilter($0) })
    }

    var rowBuilderPass: Int {
        passTracker.rowPass(
            for: ConsoleRowBuilderStamp(
                console: ObjectIdentifier(console),
                hosts: ObjectIdentifier(hosts),
                horizontalSizeClass: horizontalSizeClass,
                colorScheme: colorScheme,
                reduceMotion: reduceMotion,
                dynamicTypeSize: dynamicTypeSize,
                supportsMultipleWindows: supportsMultipleWindows,
                hasSceneRouting: sceneRouting != nil,
                usesFullScreenPush: usesFullScreenPush))
    }

    func detailBuilderPass(scenePhase: ScenePhase) -> Int {
        passTracker.detailPass(
            for: ConsoleDetailBuilderStamp(
                console: ObjectIdentifier(console),
                hosts: ObjectIdentifier(hosts),
                terminalThemes: ObjectIdentifier(terminal.themes),
                inputMode: ObjectIdentifier(inputMode),
                detailSurface: ObjectIdentifier(detailSurface),
                activity: ObjectIdentifier(activity),
                currentTab: currentTab,
                horizontalSizeClass: horizontalSizeClass,
                colorScheme: colorScheme,
                themeAppearance: themeAppearance,
                reduceMotion: reduceMotion,
                dynamicTypeSize: dynamicTypeSize,
                scenePhase: scenePhase,
                supportsMultipleWindows: supportsMultipleWindows,
                hasSceneRouting: sceneRouting != nil,
                shellRoute: agentShellRoute))
    }

    var body: some View {
        let _ = PerfTrace.count("ConsoleView.body")
        let _ = whatsNewActions.perform = { performWhatsNewAction($0) }
        tabViewContent
            .gesture(ConsoleTabDockDismissal(dock: ui.tabDock, animates: !reduceMotion))
            .overlay {
                if usesTabDock {
                    ConsoleTabDock(
                        dock: ui.tabDock, tabs: { dockedTabs }, current: { currentTab },
                        badge: { hostUpdatesBadge }, isShown: { showsTabDock },
                        onSelect: { tab in
                            if tab == currentTab {
                                ConsoleTabReturn.perform(in: ui.tabDock.window)
                            } else {
                                selectedTab.wrappedValue = tab
                            }
                        })
                }
            }
            .onChange(of: pickedDetail) { _, _ in ui.tabDock.detailDidChange() }
            .onChange(of: usesTabDock) { _, usesDock in ui.tabDock.takeOver(usesDock, animated: !reduceMotion) }
            .modifier(ConsoleStatusBarHost(scheme: { terminalStatusBarColorScheme }))
            .fullScreenCover(item: Bindable(ui).homeOverview, onDismiss: completeHomeOverview) { entry in
                MainActorContent { homeOverview(from: entry) }
            }
            .overlay(alignment: .top) {
                ConsoleBannerOverlay(bannerStore: bannerStore) { target, requiresKnownAgent in
                    openNotificationTarget(target, requiresKnownAgent: requiresKnownAgent)
                }
            }
            .overlay(alignment: .bottom) {
                if currentTab == .agents, detailShowsSidebarToggle(for: .agents) {
                    AgentCloseUndoOverlay(console: console)
                }
            }
            .background {
                ZStack {
                    if !usesSidebarNavigation {
                        ConsoleHostUpdatesBadgeObserver(ui: ui)
                    }
                    ConsoleDeferredAuxiliaryHost(
                        deps: deps,
                        ui: ui,
                        usesSidebarNavigation: usesSidebarNavigation,
                        currentTab: { currentTab },
                        shownListTab: { shownListTab },
                        isPresentingOverConsole: { isPresentingOverConsole },
                        onPickFromList: { pickFromList($0) },
                        onRouterPathChanged: { old, path in handleRouterPathChanged(old: old, path: path) },
                        onRepeatLandings: { bringAgentForward(parking: parkedSelection) },
                        onUsesSidebarChanged: { handleUsesSidebarChanged($0) },
                        onSelectAgent: { selectAgent($0) },
                        onOpenStartedAgent: { id in
                            console.cancelDeferredClose(ifMatching: id)
                            if currentTab != .agents { selectedTab.wrappedValue = .agents }
                            openAnew(.agent(id))
                            notificationRouter.path = [id]
                            detailDidOpenFromSidebar()
                        },
                        onOpenStartedTerminal: { terminal in
                            selectTerminal(terminal)
                            detailDidOpenFromSidebar()
                        },
                        onFollowMovedAgent: { request, paneID in followMovedAgent(request, to: paneID) },
                        onOpenUsage: { openUsage(for: $0) },
                        onOpenHostFromSettings: { id, opensHelper in
                            openHostFromSettings(id, opensHostHelper: opensHelper)
                        },
                        onPresentHosts: { id, opensHelper in presentHosts(id, opensHostHelper: opensHelper) },
                        onReconnectHost: { await reconnectHost($0) },
                        onReconnectMachine: { await reconnectMachine($0) },
                        onRetryConnection: { await retryConnection(ofHostContaining: $0) },
                        onStopConnecting: { await stopConnecting(hostContaining: $0) },
                        onLeaveUsage: { leaveUsage() },
                        onLeaveGitHub: { leaveGitHub() },
                        onMoveSettings: { moveSettings(underHosts: $0) },
                        onCloseAgent: { closeTabNow($0) },
                        onRemoveSavedChat: { removeSavedChat($0) },
                        onWhatsNewAction: { performWhatsNewAction($0) })
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .onOpenURL { url in
                guard let link = UsageWidgetLink.target(from: url) else { return }
                openUsage(link)
            }
            .environment(\.consoleCommandRegistry, commandRegistry)
            .environment(\.whatsNewActions, whatsNewActions)
            .modifier(ConsoleCommandTargetHost(makeTarget: { commandTarget }))
            .fullScreenCover(isPresented: Bindable(ui).isTryingDemo) {
                DemoScreenshotRootView(
                    onAddYourHost: {
                        ui.isTryingDemo = false
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(350))
                            presentHosts(action: .scanToPair)
                        }
                    },
                    onExitDemo: {
                        ui.isTryingDemo = false
                    })
            }
    }

    var hostUpdatesBadge: Text? {
        switch ui.hostsTabBadge {
        case .count(let count): Text(verbatim: "\(count)")
        case .failed: Text(verbatim: "!")
        case nil: nil
        }
    }

    private var tabViewContent: some View {
        TabView(selection: tabViewSelection) {
            Tab(ConsoleTab.agents.title, systemImage: ConsoleTab.agents.symbol, value: ConsoleTab.agents) {
                ConsoleListTabHost(
                    tab: .agents,
                    ui: ui,
                    isActive: {
                        usesSidebarNavigation
                            ? (currentTab.isList || currentTab == .hosts || currentTab == .settings)
                            : currentTab == .agents
                    },
                    content: { splitView(for: usesSidebarNavigation ? shownListTab : .agents) })
            }
            Tab(value: ConsoleTab.terminals) {
                if !usesSidebarNavigation {
                    ConsoleListTabHost(
                        tab: .terminals,
                        ui: ui,
                        isActive: { currentTab == .terminals },
                        content: { splitView(for: .terminals) })
                } else {
                    Color.clear.toolbarVisibility(.hidden, for: .tabBar)
                }
            } label: {
                Label(ConsoleTab.terminals.title, systemImage: ConsoleTab.terminals.symbol)
                    .environment(\.symbolVariants, .none)
            }
            Tab(ConsoleTab.github.title, systemImage: ConsoleTab.github.symbol, value: ConsoleTab.github) {
                ConsoleGitHubTabView(
                    deps: deps,
                    ui: ui,
                    shownSidebarLists: shownSidebarLists,
                    selectTab: { selectedTab.wrappedValue = $0 },
                    onShowHosts: { showHosts() },
                    onShowSettings: { showSettings() })
            }
            .hidden(!console.isGitHubEnabled)
            Tab(ConsoleTab.usage.title, systemImage: ConsoleTab.usage.symbol, value: ConsoleTab.usage) {
                ConsoleUsageTabView(
                    deps: deps,
                    ui: ui,
                    shownSidebarLists: shownSidebarLists,
                    selectTab: { selectedTab.wrappedValue = $0 },
                    onShowHosts: { showHosts() },
                    onShowSettings: { showSettings() })
            }
            .hidden(!console.isUsageEnabled)
            Tab(ConsoleTab.hosts.title, systemImage: ConsoleTab.hosts.symbol, value: ConsoleTab.hosts) {
                ConsoleHostsTabView(
                    deps: deps,
                    ui: ui,
                    settingsUnderHosts: settingsUnderHosts,
                    selectTab: { selectedTab.wrappedValue = $0 },
                    onOpenUsage: { openUsage(for: $0) },
                    onOpenHostFromSettings: { openHostFromSettings($0, opensHostHelper: $1) },
                    onReconnectHost: { await reconnectHost($0) },
                    onReconnectMachine: { await reconnectMachine($0) })
            }
            .badge(usesSidebarNavigation ? nil : hostUpdatesBadge)
            Tab(value: ConsoleTab.settings) {
                ConsoleSettingsTabView(
                    deps: deps,
                    ui: ui,
                    onOpenHostFromSettings: { openHostFromSettings($0, opensHostHelper: $1) })
            } label: {
                Label(ConsoleTab.settings.title, systemImage: ConsoleTab.settings.symbol)
                    .environment(\.symbolVariants, .none)
            }
            .hidden(settingsUnderHosts)
        }
        // Rebuild the tab bar controller when toggling iPad layout mode so
        // switching from the visible floating top tab bar back to Sidebar
        // never carries a stale top safe-area inset into NavigationSplitView.
        .id(iPadLayoutMode)
        .onAppear {
            if ui.initialListTab == nil {
                ui.initialListTab = ConsoleTab(rawValue: sceneListTab) ?? lastListTab
            }
            keyboardHandoff.isCovered = { [sceneWindow] in Self.isPresenting(over: sceneWindow) }
        }
    }

    func handleRouterPathChanged(old: [ConsoleAgent.ID], path: [ConsoleAgent.ID]) {
        if agentShellRoute?.agentID != path.last { agentShellRoute = nil }
        guard !path.isEmpty else { return }
        bringAgentForward(
            parking: old.last.map { .agent($0) } ?? selectedTerminal.map { .terminal($0) })
    }

    func handleUsesSidebarChanged(_ usesSidebar: Bool) {
        guard usesSidebar else {
            rememberedSelections.removeAll()
            return
        }
        if isHostsTabSelected, isSettingsShownUnderHosts {
            hostsTabRequest = nil
            hostsTabGeneration += 1
            isSettingsShownUnderHosts = false
            isShowingSettingsSheet = true
            isHostsTabSelected = false
        } else if isHostsTabSelected {
            hostsTabRequest = hostsTabRequest.map {
                ConsoleHostsTabRequest(
                    hostID: $0.hostID, showsSetupGuide: $0.showsSetupGuide, origin: nil)
            }
            isShowingHostsSheet = true
            isHostsTabSelected = false
        }
        if isSettingsTabSelected {
            isShowingSettingsSheet = true
            isSettingsTabSelected = false
        }
    }

    var selectedTab: Binding<ConsoleTab> {
        Binding(
            get: {
                if isHostsTabSelected { return .hosts }
                if isSettingsTabSelected { return settingsUnderHosts ? .hosts : .settings }
                if isUsageTabSelected, console.isUsageEnabled { return .usage }
                if isGitHubTabSelected, console.isGitHubEnabled { return .github }
                return shownListTab
            },
            set: { requested in
                var tab = requested
                if tab == .usage && !console.isUsageEnabled || tab == .github && !console.isGitHubEnabled {
                    tab = shownListTab
                }
                if tab == .settings, settingsUnderHosts, !usesSidebarNavigation {
                    if !isSettingsShownUnderHosts {
                        hostsTabRequest = ConsoleHostsTabRequest(showsSettings: true, origin: nil)
                    }
                    tab = .hosts
                }
                let leavingList = shownListTab
                if tab != currentTab { focusedSearch = nil }
                ui.visitedTabs.insert(tab)
                isHostsTabSelected = tab == .hosts
                isSettingsTabSelected = tab == .settings
                isUsageTabSelected = tab == .usage
                isGitHubTabSelected = tab == .github
                guard tab.isList else { return }
                if tab != leavingList, usesSplitColumns {
                    swapListSelection(from: leavingList, to: tab)
                }
                pinListTab(tab)
            })
    }

    var currentTab: ConsoleTab { selectedTab.wrappedValue }

    var tabViewSelection: Binding<ConsoleTab> {
        Binding(
            get: {
                let tab = currentTab
                if usesSidebarNavigation, tab.isList || tab == .hosts || tab == .settings {
                    return .agents
                }
                return tab
            },
            set: { tab in
                guard !(usesSidebarNavigation && tab.isList) else { return }
                selectedTab.wrappedValue = tab
            })
    }

    var iPadLayoutPolicy: ConsoleIPadLayoutPolicy {
        ConsoleIPadLayoutPolicy(
            mode: iPadLayoutMode,
            isRegularWidth: horizontalSizeClass == .regular,
            isPad: UIDevice.current.userInterfaceIdiom == .pad)
    }

    var usesSidebarNavigation: Bool { iPadLayoutPolicy.usesSidebarNavigation }
    var usesFullScreenPush: Bool { iPadLayoutPolicy.usesFullScreenPush }
    var pushesDetailOverList: Bool { iPadLayoutPolicy.pushesDetailOverList }
    var usesSplitColumns: Bool { iPadLayoutPolicy.usesSplitColumns }

    var settingsUnderHosts: Bool { console.isUsageEnabled && console.isGitHubEnabled }

    func moveSettings(underHosts: Bool) {
        guard !usesSidebarNavigation else { return }
        if underHosts {
            guard isSettingsTabSelected else { return }
            hostsTabRequest = ConsoleHostsTabRequest(showsSettings: true, origin: nil)
            isSettingsTabSelected = false
            isHostsTabSelected = true
        } else if isSettingsShownUnderHosts {
            hostsTabRequest = nil
            hostsTabGeneration += 1
            isSettingsShownUnderHosts = false
            if isHostsTabSelected {
                isHostsTabSelected = false
                isSettingsTabSelected = true
            }
        }
    }

    func switchList(to tab: ConsoleTab) {
        guard tab != currentTab else { return }
        let leaving = splitVisibility(for: currentTab)
        selectedTab.wrappedValue = tab
        splitVisibilities[tab, default: ConsoleSplitVisibilityState()]
            .keepSidebar(from: leaving)
    }

    func showHosts() {
        if usesSidebarNavigation {
            isShowingHostsSheet = true
        } else {
            selectedTab.wrappedValue = .hosts
        }
    }

    func showSettings() {
        if usesSidebarNavigation {
            isShowingSettingsSheet = true
        } else {
            selectedTab.wrappedValue = .settings
        }
    }

    var shownListTab: ConsoleTab {
        if let listTab { return listTab }
        if let restored = ConsoleTab(rawValue: sceneListTab) { return restored }
        if let initial = ui.initialListTab { return initial }
        return lastListTab
    }

    func pinListTab(_ tab: ConsoleTab) {
        listTab = tab
        sceneListTab = tab.rawValue
        lastListTab = tab
    }

    func showAgentsList(parking parked: ParkedSelection?) {
        let shown = shownListTab
        guard shown != .agents else { return }
        if usesSplitColumns { rememberedSelections[shown] = parked }
        pinListTab(.agents)
    }

    func bringAgentForward(parking parked: ParkedSelection?) {
        let ownsPresentation = startAgentRequest != nil || isResumingConversation || isStartingTerminal
            || connectionDetailRequest != nil || isShowingHostIssues
            || isShowingHostsSheet || isShowingSettingsSheet || ui.homeOverview != nil
        if isPresentingOverConsole, !ownsPresentation {
            if isHostsTabSelected {
                hostsTabGeneration += 1
                isSettingsShownUnderHosts = false
            }
            if isSettingsTabSelected { settingsTabGeneration += 1 }
        }
        showAgentsList(parking: parked)
        selectedTerminal = nil
        isHostsTabSelected = false
        isSettingsTabSelected = false
        isUsageTabSelected = false
        isGitHubTabSelected = false
        startAgentRequest = nil
        isResumingConversation = false
        isStartingTerminal = false
        connectionDetailRequest = nil
        isShowingHostIssues = false
        isShowingHostsSheet = false
        pendingSettingsHost = nil
        isShowingSettingsSheet = false
        ui.homeOverview = nil
    }

    var detailOnStage: ConsoleSelection? {
        if let id = notificationRouter.path.last { return .agent(id) }
        return selectedTerminal.map { .terminal($0.id) }
    }

    var heldDetails: Set<ConsoleSelection> {
        var held = Set(rememberedSelections.values.map(\.selection))
        if let detailOnStage { held.insert(detailOnStage) }
        return held
    }

    func openAnew(_ selection: ConsoleSelection) {
        if detailCores.openAnew(selection, console: console) { detailOpening += 1 }
    }

    var parkedSelection: ParkedSelection? {
        if let id = notificationRouter.path.last { return .agent(id) }
        return selectedTerminal.map { .terminal($0) }
    }

    func swapListSelection(from leaving: ConsoleTab, to arriving: ConsoleTab) {
        rememberedSelections[leaving] = parkedSelection
        switch rememberedSelections[arriving] {
        case .agent(let id)
        where console.agents.contains(where: { $0.id == id })
            || console.departedAgents.contains(where: { $0.id == id }) || isUnreported(id):
            selectedTerminal = nil
            notificationRouter.path = [id]
        case .terminal(let parked) where isRestorable(parked):
            notificationRouter.path = []
            selectedTerminal = console.terminals.first(where: { $0.id == parked.id }) ?? parked
        default:
            notificationRouter.path = []
            selectedTerminal = nil
        }
    }

    func isRestorable(_ parked: ConsoleTerminal) -> Bool {
        if let live = console.terminals.first(where: { $0.id == parked.id }) {
            return !live.isAgent
        }
        return isUnreported(ConsoleAgent.ID(hostID: parked.hostID, paneID: parked.paneID))
    }

    func isUnreported(_ id: ConsoleAgent.ID) -> Bool {
        MissingAgentPresentation(agentID: id, console: console, hosts: hosts).awaitsHost
    }

    func splitVisibility(for tab: ConsoleTab) -> ConsoleSplitVisibilityState {
        splitVisibilities[tab] ?? ConsoleSplitVisibilityState()
    }

    func splitVisibilityBinding(
        for tab: ConsoleTab, presentation: ConsoleSplitPresentation
    ) -> Binding<NavigationSplitViewVisibility> {
        Binding(
            get: { splitVisibility(for: tab).visibility },
            set: {
                guard !ui.isInBackground else { return }
                splitVisibilities[tab, default: ConsoleSplitVisibilityState()]
                    .systemDidChangeVisibility($0, presentation: presentation)
            })
    }

    var tabBarChromeScheme: ColorScheme? {
        horizontalSizeClass == .regular ? terminalStatusBarColorScheme : nil
    }

    var usesTabDock: Bool {
        currentTab == .agents && showsGroups && !usesSidebarNavigation && !usesFullScreenPush
    }
    var listDockRoom: CGFloat { usesTabDock && !usesSplitColumns ? ConsoleTabDock.room : 0 }

    private var dockedTabs: [ConsoleTab] {
        ConsoleTab.allCases.filter { tab in
            switch tab {
            case .github: console.isGitHubEnabled
            case .usage: console.isUsageEnabled
            case .settings: !settingsUnderHosts
            case .agents, .terminals, .hosts: true
            }
        }
    }

    private var showsTabDock: Bool {
        if usesSplitColumns { return splitVisibility(for: .agents).isSidebarVisible != false }
        return pickedDetail == nil || ui.tabDock.isListReturning
    }

    private func listWillReturn() {
        if usesTabDock { ui.tabDock.listWillReturn() } else { tabBarRequest.detailWillLeave() }
    }

    var hidesTabBar: Bool {
        if usesSidebarNavigation || usesTabDock { return true }
        if currentTab == .github { return gitHubShownSelection != nil }
        return pushesDetailOverList && selectedItem.wrappedValue != nil
    }

    func detailSurfaceEdges(for tab: ConsoleTab) -> Edge.Set {
        !sidebarFloatsOverDetail && usesSplitColumns
            && splitVisibility(for: tab).isSidebarVisible != false
            ? [.vertical, .trailing] : .all
    }

    var sidebarFloatsOverDetail: Bool {
        if #available(iOS 26.0, *) { true } else { false }
    }

    func detailTopInset(for tab: ConsoleTab) -> CGFloat {
        splitVisibility(for: tab).isSidebarVisible == false ? detailBar.bottom : detailBar.top
    }

    func detailShowsSidebarToggle(for tab: ConsoleTab) -> Bool {
        usesSplitColumns && splitVisibility(for: tab).isSidebarVisible == false
    }

    func compactColumn(for tab: ConsoleTab) -> Binding<NavigationSplitViewColumn> {
        Binding(
            get: {
                guard let shown = pickedDetail else { return .sidebar }
                if let leaving = compactPop.leaving, leaving.tab == tab,
                    leaving.detail == shown
                {
                    return .sidebar
                }
                return .detail
            },
            set: { column in
                if column == .sidebar, horizontalSizeClass == .compact, let shown = pickedDetail {
                    let existing = compactPop.leaving
                    let closingAgent = existing?.tab == tab && existing?.detail == shown
                        ? existing?.closingAgent : nil
                    compactPop.leaving = CompactPop.Leaving(
                        tab: tab, detail: shown, closingAgent: closingAgent)
                } else {
                    compactPop.leaving = nil
                }
            })
    }

    func fullScreenDetailPresented(for tab: ConsoleTab) -> Binding<Bool> {
        Binding(
            get: {
                guard tab == currentTab, let shown = pickedDetail else { return false }
                if let leaving = compactPop.leaving, leaving.tab == tab,
                    leaving.detail == shown
                {
                    return false
                }
                return true
            },
            set: { presented in
                if !presented, tab == currentTab, let shown = pickedDetail {
                    let existing = compactPop.leaving
                    let closingAgent = existing?.tab == tab && existing?.detail == shown
                        ? existing?.closingAgent : nil
                    compactPop.leaving = CompactPop.Leaving(
                        tab: tab, detail: shown, closingAgent: closingAgent)
                } else if presented {
                    compactPop.leaving = nil
                }
            })
    }

    func leaveDetail(in tab: ConsoleTab, closingAgent: ConsoleAgent? = nil) {
        guard pushesDetailOverList, let shown = pickedDetail else {
            clearSelection()
            return
        }
        compactPop.leaving = CompactPop.Leaving(
            tab: tab, detail: shown, closingAgent: closingAgent)
        if reduceMotion, let origin = ui.homeOverviewOrigin {
            ui.homeOverviewOrigin = nil
            showHomeOverview(origin)
        }
        let popped = detailDeparture.popToList(in: tab, animated: !reduceMotion) {
            detailColumnDidDisappear(in: tab)
        }
        if popped {
            listWillReturn()
        } else {
            clearSelection()
        }
    }

    func detailWillDepart(alongside departure: UIViewControllerTransitionCoordinator, in window: UIWindow) {
        guard let origin = ui.homeOverviewOrigin, ui.homeOverview == nil else { return }
        ui.homeOverviewOrigin = nil
        let isCovered = detailCrossfade.beginReturn(in: window, alongside: departure, fades: reduceMotion) {
            ui.homeOverviewOrigin = origin
            showHomeOverview(nil)
        }
        if isCovered { showHomeOverview(origin) }
    }

    private func showHomeOverview(_ entry: HomeOverviewEntry?) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { ui.homeOverview = entry }
    }

    func detailWillLeaveForList(in tab: ConsoleTab) {
        if compactPop.leaving == nil, let shown = pickedDetail {
            compactPop.leaving = CompactPop.Leaving(tab: tab, detail: shown)
        }
        listWillReturn()
    }

    func changesDidClose(in tab: ConsoleTab) {
        guard compactPop.leaving?.tab == tab else { return }
        compactPop.leaving = nil
    }

    func detailColumnDidDisappear(in tab: ConsoleTab) {
        ui.homeOverviewOrigin = nil
        let leaving = compactPop.leaving
        compactPop.leaving = nil
        guard let leaving, leaving.tab == tab, tab == currentTab,
            leaving.detail == detailOnStage, pushesDetailOverList
        else { return }
        clearSelection()
    }

    var commandTarget: ConsoleCommandTarget {
        ConsoleCommandTarget(
            registry: commandRegistry,
            context: {
                .init(
                    selection: !currentTab.isList
                        ? nil
                        : notificationRouter.path.last ?? selectedTerminal.map {
                            ConsoleAgent.ID(hostID: $0.hostID, paneID: $0.paneID)
                        },
                    agents: visibleAgentIDs,
                    isSearchFocused: focusedSearch != nil,
                    isCovered: startAgentRequest != nil || isResumingConversation || isStartingTerminal
                        || connectionDetailRequest != nil || isShowingHostIssues
                        || isShowingHostsSheet || isShowingSettingsSheet
                        || ui.homeOverview != nil || isPresentingOverConsole,
                    inputMode: inputMode.mode,
                    navigationAnchor: agentsListAnchor,
                    offersNewItem: offersNewItem(on: currentTab),
                    offersResume: offersNewItem(on: .agents))
            },
            titles: ConsoleCommandTitles(
                listsTerminals: currentTab == .terminals,
                showsShell: currentTab.isList && notificationRouter.path.isEmpty
                    && selectedTerminal != nil),
            navigate: { id in
                if currentTab != .agents { selectedTab.wrappedValue = .agents }
                guard id != notificationRouter.path.last else { return }
                if commandRegistry.terminal?.isFocused == true
                    || commandRegistry.composer?.isFocused == true
                {
                    keyboardHandoff.arm(for: id)
                }
                notificationRouter.path = [id]
            },
            focusSearch: {
                let tab: ConsoleTab = currentTab == .terminals ? .terminals : .agents
                selectedTab.wrappedValue = tab
                if usesSplitColumns {
                    splitVisibilities[tab, default: ConsoleSplitVisibilityState()].showSidebar()
                } else if usesFullScreenPush, detailOnStage != nil {
                    ui.homeOverviewOrigin = nil
                    leaveDetail(in: tab)
                }
                if tab == .terminals {
                    isTerminalSearchPresented = true
                } else {
                    isAgentSearchPresented = true
                }
                focusedSearch = tab
            },
            newAgent: {
                if currentTab == .terminals {
                    isStartingTerminal = true
                } else {
                    startAgentRequest = StartAgentRequest()
                }
            },
            settings: { showSettings() },
            hosts: { presentHosts() },
            closeAgent: { leaveDetail(in: currentTab) },
            resumeConversation: { isResumingConversation = true })
    }

    var selectedItem: Binding<ConsoleSelection?> {
        Binding(
            get: {
                if let listPick = ui.listPick { return listPick.selection }
                return listSelection(showing: detailOnStage)
            },
            set: {
                compactPop.leaving = nil
                ui.listPick = ConsoleListPick(selection: $0)
            })
    }

    private var pickedDetail: ConsoleSelection? {
        if let listPick = ui.listPick { return listPick.selection }
        return detailOnStage
    }

    private func listSelection(showing shown: ConsoleSelection?) -> ConsoleSelection? {
        guard let shown else { return nil }
        return usesSplitColumns
            ? detailCores.listSelection(for: shown, console: console) : shown
    }

    func pickFromList(_ selection: ConsoleSelection?) {
        switch selection {
        case .agent(let id): selectAgent(id)
        case .terminal(let id):
            if let terminal = console.terminals.first(where: { $0.id == id }) {
                selectTerminal(terminal)
            }
        case .leftBehind: break
        case nil: clearSelection()
        }
        guard selection != nil else { return }
        ui.homeOverviewOrigin = nil
        detailDidOpenFromSidebar()
    }

    func detailDidOpenFromSidebar(animated: Bool = true) {
        var transaction = Transaction(animation: reduceMotion || !animated ? nil : .snappy)
        transaction.disablesAnimations = !animated
        withTransaction(transaction) {
            splitVisibilities[currentTab]?.selectionDidOpenDetail()
        }
    }

    func openTerminal(
        _ terminal: ConsoleTerminal, from tab: ConsoleTab, bySidebar: Bool = false
    ) {
        if shownListTab == tab {
            selectTerminal(terminal)
            if bySidebar, currentTab == tab { detailDidOpenFromSidebar() }
        } else if usesSplitColumns, !terminal.isAgent {
            rememberedSelections[tab] = .terminal(terminal)
        }
    }

    var isPresentingOverConsole: Bool {
        Self.isPresenting(over: sceneWindow)
    }

    static func isPresenting(over sceneWindow: WindowReference?) -> Bool {
        guard let presented = sceneWindow?.window?.rootViewController?.presentedViewController
        else { return false }
        return !(presented is UISearchController)
    }

    var agentsListAnchor: ConsoleAgent.ID? {
        guard currentTab != .agents else { return nil }
        if shownListTab == .agents { return notificationRouter.path.last }
        if case .agent(let id) = rememberedSelections[.agents] { return id }
        return nil
    }

    func shellRoute(over id: ConsoleAgent.ID) -> Binding<WorkspaceTerminalRoute?> {
        Binding(
            get: { agentShellRoute?.agentID == id ? agentShellRoute?.route : nil },
            set: { route in
                if let route {
                    agentShellRoute = AgentShellRoute(agentID: id, route: route)
                } else if agentShellRoute?.agentID == id {
                    agentShellRoute = nil
                }
            })
    }

    func selectAgent(_ id: ConsoleAgent.ID) {
        console.cancelDeferredClose(ifMatching: id)
        changeSelection {
            openAnew(.agent(id))
            showAgentsList(parking: parkedSelection)
            selectedTerminal = nil
            notificationRouter.path = [id]
        }
    }

    func followMovedAgent(_ request: MovePaneRequest, to paneID: String) {
        guard paneID != request.paneID, notificationRouter.path.last == request.id else { return }
        selectAgent(ConsoleAgent.ID(hostID: request.hostID, paneID: paneID))
    }

    func selectTerminal(_ terminal: ConsoleTerminal) {
        if let agentID = terminal.agentID {
            selectAgent(agentID)
        } else {
            changeSelection {
                openAnew(.terminal(terminal.id))
                notificationRouter.path = []
                selectedTerminal = terminal
            }
        }
    }

    func clearSelection() {
        changeSelection {
            notificationRouter.path = []
            selectedTerminal = nil
        }
    }

    func changeSelection(_ change: () -> Void) {
        compactPop.leaving = nil
        let before = listSelection(showing: detailOnStage)
        change()
        let after = listSelection(showing: detailOnStage)
        guard let before, let after, before != after,
              let window = sceneWindow?.window
        else { return }
        detailCrossfade.beginSwap(in: window)
    }

    var terminalStatusBarColorScheme: ColorScheme? {
        terminalOwnsTopEdge ? stagedTerminalChromeScheme : nil
    }

    var terminalOwnsTopEdge: Bool {
        usesFullScreenPush
            || horizontalSizeClass != .regular
            || UIDevice.current.userInterfaceIdiom != .pad
            || sidebarFloatsOverDetail
            || splitVisibility(for: currentTab).isSidebarVisible != true
            || stagedTerminalChromeScheme.map { $0 == colorScheme } ?? true
    }

    func sidebarReveal(for tab: ConsoleTab) -> (@MainActor @Sendable () -> Void)? {
        guard usesSplitColumns else { return nil }
        return { [ui, reduceMotion] in
            withAnimation(reduceMotion ? nil : .snappy) {
                ui.splitVisibilities[tab, default: ConsoleSplitVisibilityState()]
                    .showSidebar()
            }
        }
    }

    var stagedTerminalChromeScheme: ColorScheme? {
        guard currentTab.isList else { return nil }
        if selectedTerminal != nil {
            return terminal.themes.selection(for: themeAppearance)
                .chromeColorScheme(for: themeAppearance)
        }
        guard let id = notificationRouter.path.last, agentShowingChanges != id,
            agentShowingChat != id
        else { return nil }
        let showsTerminalSurface = console.listedAgentIDs.contains(id)
            || console.departedAgents.contains(where: { $0.id == id })
        let showsTerminalSyncSurface = !showsTerminalSurface
            && MissingAgentPresentation(agentID: id, console: console, hosts: hosts)
                .renderingMode == .progress
        guard showsTerminalSurface || showsTerminalSyncSurface else { return nil }
        return terminal.themes.selection(for: themeAppearance)
            .chromeColorScheme(for: themeAppearance)
    }

    func openInNewWindow(_ agent: ConsoleAgent) {
        if sceneRouting?.directory.activateScene(presenting: agent.id) == true { return }
        openWindow(value: AgentRoute(agentID: agent.id))
    }

    func openNotificationTarget(_ target: AgentNotificationTarget, requiresKnownAgent: Bool) {
        console.cancelDeferredClose(
            ifMatching: ConsoleAgent.ID(hostID: target.hostID, paneID: target.paneID))
        if let sceneRouting {
            sceneRouting.open(target, requiresKnownAgent: requiresKnownAgent)
        } else {
            notificationRouter.open(target, requiresKnownAgent: requiresKnownAgent)
        }
    }
}

struct ConsoleListPick: Equatable {
    let id = UUID()
    let selection: ConsoleSelection?
}

private struct ConsoleStatusBarHost: ViewModifier {
    let scheme: () -> ColorScheme?

    func body(content: Content) -> some View {
        content.modifier(ConsoleStatusBarModifier(scheme: scheme()))
    }
}

private struct ConsoleCommandTargetHost: ViewModifier {
    let makeTarget: () -> ConsoleCommandTarget

    func body(content: Content) -> some View {
        content.focusedSceneValue(\.consoleCommandTarget, makeTarget())
    }
}

private struct ConsoleHostUpdatesBadgeObserver: View {
    let ui: ConsoleViewState
    @Environment(HostUpdatesStore.self) private var hostUpdates: HostUpdatesStore?

    private static let idleKey = "console.hostsTabBadge"

    var body: some View {
        let next = hostUpdates?.snapshot.badge
        Color.clear
            .onChange(of: next, initial: true) { _, badge in
                if ui.hostsTabBadge == badge {
                    ui.agentListScrollActivity.cancelIdle(key: Self.idleKey)
                    return
                }
                ui.agentListScrollActivity.runWhenIdle(key: Self.idleKey) {
                    if ui.hostsTabBadge != badge {
                        ui.hostsTabBadge = badge
                    }
                }
            }
            .onDisappear {
                ui.agentListScrollActivity.cancelIdle(key: Self.idleKey)
            }
    }
}

private struct ConsoleListTabHost<Content: View>: View {
    let tab: ConsoleTab
    let ui: ConsoleViewState
    let isActive: () -> Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        if isActive() || ui.visitedTabs.contains(tab) {
            content()
        } else {
            Color.clear
                .onAppear {
                    ui.visitedTabs.insert(tab)
                }
        }
    }
}
