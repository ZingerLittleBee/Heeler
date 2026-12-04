import GameController
import SwiftUI
import UIKit

struct ConsoleView: View {
    let hosts: HostStore
    let console: ConsoleStore
    let terminal: TerminalSettings
    let inputMode: AgentInputModeSettings
    let detailSurface: AgentDetailSurfaceSettings
    let appearance: AppAppearanceSettings
    let pushRegistration: PushRegistrationStore
    let notificationPreferences: NotificationPreferencesStore
    let relaySettings: NotificationRelaySettings
    @Bindable var notificationRouter: AgentNotificationRouter
    let bannerStore: AgentNotificationBannerStore
    let liveActivities: HostLiveActivityCoordinator
    let activity: AppActivityCoordinator

    @State var selectedTerminal: ConsoleTerminal? = nil
    @State var titleRename: AgentTitleRenameStore? = nil
    @SceneStorage("console.list-tab") var sceneListTab = ""
    @AppStorage("console.last-list-tab") var lastListTab: ConsoleTab = .agents
    @State var listTab: ConsoleTab? = nil
    @State var isHostsTabSelected = false
    @State var isSettingsTabSelected = false
    @State var isUsageTabSelected = false
    @State var isGitHubTabSelected = false
    @State var isShowingGitHubListMenu = false
    @State var gitHubListMenuTitleFrame: CGRect? = nil
    @State var isSettingsShownUnderHosts = false
    @State var gitHubTerminalHostID: Host.ID? = nil
    @State var gitHubSelection: GitHubItemLink? = nil
    @State var gitHubSendRequest: GitHubSendRequest? = nil
    @State var gitHubWriteRequest: GitHubWriteSheetRequest? = nil
    @State var usageScopeHostID: Host.ID? = nil
    @State var usageMetric = AgentUsageMetric.cost
    @State var usageShowsLimits = false
    @State var usageLimitsRequested = false
    @State var isShowingUsageListMenu = false
    @State var usageListMenuTitleFrame: CGRect? = nil
    @State var isShowingHostsSheet = false
    @State var isShowingSettingsSheet = false
    @State var pendingSettingsHost: (id: Host.ID, opensHostHelper: Bool)? = nil
    @State var isShowingListMenu = false
    @State var listMenuTitleFrame: CGRect? = nil
    @State var isStartingTerminal = false
    @State var terminalPresentation = TerminalListPresentationStore()
    @State var detailBar = NavigationBarBand()
    @State var agentShowingChanges: ConsoleAgent.ID? = nil
    @State var leavingSection: ConsoleWorkspaceSection.ID? = nil
    @State var foldingSection: ConsoleWorkspaceSection.ID? = nil
    @State var foldGeneration = 0
    @State var agentShowingChat: ConsoleAgent.ID? = nil
    @State var agentShellRoute: AgentShellRoute? = nil
    @State var rememberedSelections: [ConsoleTab: ParkedSelection] = [:]
    @State var detailCores = ConsoleDetailCores()
    @State var detailOpening = 0
    @State var hostsTabRequest: ConsoleHostsTabRequest? = nil
    @State var hostsTabGeneration = 0
    @State var settingsTabGeneration = 0
    @State var startAgentRequest: StartAgentRequest? = nil
    @State var isResumingConversation = false
    @State var tabRename: TabRenameRequest? = nil
    @State var movePaneRequest: MovePaneRequest? = nil
    @State var handOffRequest: HandOffRequest? = nil
    @State var connectionDetailRequest: ConsoleConnectionDetailRequest? = nil
    @State var isShowingHostIssues = false
    @State var hostIssuesLastFailures: [Host.ID: TransportError] = [:]
    @State var manualReconnectInFlightHostIDs: Set<Host.ID> = []
    @State var filterPopoverTab: ConsoleTab? = nil
    @State var agentSearchText = ""
    @State var terminalSearchText = ""
    @State var isAgentSearchPresented = false
    @State var isTerminalSearchPresented = false
    @FocusState var focusedSearch: ConsoleTab?
    @State var commandRegistry = ConsoleCommandRegistry()
    @State var tabCloseError: String? = nil
    @State var pendingTabClose: ConsoleAgent? = nil
    @State var pendingSavedChatRemoval: ConsoleAgent? = nil
    @State var listPresentation = ConsoleListPresentationStore()
    @State var keyboardHandoff = TerminalKeyboardHandoff(hardwareKeyboard: .system)
    @State var keyboardInset = TerminalKeyboardInset()
    @State var splitVisibilities: [ConsoleTab: ConsoleSplitVisibilityState] = [:]
    @Environment(\.horizontalSizeClass) var horizontalSizeClass
    @Environment(\.scenePhase) var scenePhase
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.themeAppearance) var themeAppearance
    @Environment(\.themeColors) var themeColors
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.dynamicTypeSize) var dynamicTypeSize
    @Environment(\.sceneWindow) var sceneWindow
    @State var detailCrossfade = DetailCrossfade()
    @State var agentSwitcherScroll = TerminalAgentSwitcherScroll()
    @State var tabBarRequest = ConsoleTabBarBridge.Request()
    @State var compactPop = CompactPop()
    @State private var listPick: ConsoleListPick?
    @State var passTracker = ConsolePassTracker()
    @Environment(\.openWindow) var openWindow
    @Environment(\.supportsMultipleWindows) var supportsMultipleWindows
    @Environment(\.agentSceneRouting) var sceneRouting
    @Environment(HostUpdatesStore.self) var hostUpdates: HostUpdatesStore?
    @Environment(WhatsNewStore.self) var whatsNew: WhatsNewStore?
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
        activity: AppActivityCoordinator
    ) {
        self.hosts = hosts
        self.console = console
        self.terminal = terminal
        self.inputMode = inputMode
        self.detailSurface = detailSurface
        self.appearance = appearance
        self.pushRegistration = pushRegistration
        self.notificationPreferences = notificationPreferences
        self.relaySettings = relaySettings
        self._notificationRouter = Bindable(wrappedValue: notificationRouter)
        self.bannerStore = bannerStore
        self.liveActivities = liveActivities
        self.activity = activity
    }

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
                hasSceneRouting: sceneRouting != nil))
    }

    var detailBuilderPass: Int {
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
        tabs.modifier(ConsoleDetailCoresRetention(cores: detailCores, held: heldDetails))
            .modifier(
                HostUpdatesPrompt(
                    updates: hostUpdates,
                    isAtRoot: usesSidebarNavigation || detailOnStage == nil,
                    isCovered: { isPresentingOverConsole }))
            .modifier(
                WhatsNewPrompt(
                    store: whatsNew,
                    isEligible: isWhatsNewPromptEligible,
                    lastRoutedAt: { notificationRouter.lastOpenedAt },
                    isCovered: { isPresentingOverConsole || isConsoleSheetUp },
                    perform: performWhatsNewAction))
            .environment(\.whatsNewResume, WhatsNewResumeAction { resumeFromWhatsNew() })
    }

    var hostUpdatesBadge: Text? {
        switch hostUpdates?.snapshot.badge {
        case .count(let count): Text(verbatim: "\(count)")
        case .failed: Text(verbatim: "!")
        case nil: nil
        }
    }

    private var tabs: some View {
        applyingConsoleSheets(to: tabViewContent)
            .onOpenURL { url in
                guard let link = UsageWidgetLink.target(from: url) else { return }
                openUsage(link)
            }
            .modifier(ConsoleStatusBarModifier(scheme: terminalStatusBarColorScheme))
            .overlay(alignment: .top) {
                if let banner = bannerStore.banner {
                    AgentNotificationBannerView(
                        banner: banner,
                        onDismiss: { bannerStore.dismiss() }
                    ) {
                        Task { @MainActor in
                            await bannerStore.open(banner) { target in
                                openNotificationTarget(target, requiresKnownAgent: banner.rexRecipient != nil)
                            }
                        }
                    }
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : .snappy, value: bannerStore.banner)
            .onChange(of: listPick) {
                guard let pick = listPick else { return }
                pickFromList(pick.selection)
                if listPick == pick { listPick = nil }
            }
            .onChange(of: notificationRouter.path) { old, path in
                if agentShellRoute?.agentID != path.last { agentShellRoute = nil }
                guard !path.isEmpty else { return }
                bringAgentForward(
                    parking: old.last.map { .agent($0) } ?? selectedTerminal.map { .terminal($0) })
            }
            .onChange(of: notificationRouter.repeatLandings) {
                bringAgentForward(parking: parkedSelection)
            }
            .onChange(of: isHostsTabSelected) { _, isSelected in
                if !isSelected, !isShowingHostsSheet { hostsTabRequest = nil }
            }
            .onChange(of: usesSidebarNavigation) { _, usesSidebar in
                guard usesSidebar else { return }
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
            .onChange(of: hosts.consoleHosts, initial: true) { _, consoleHosts in
                guard !hosts.isAwaitingProtectedData,
                    hosts.catalogLoadError == nil,
                    hosts.coreCatalogLoadError == nil,
                    hosts.tmuxCatalogLoadError == nil,
                    hosts.rexCatalogLoadError == nil
                else { return }
                listPresentation.pruneHostFilter(keeping: consoleHosts)
                whatsNew?.seed(isNewInstall: hosts.hosts.isEmpty)
            }
            .onChange(of: whatsNewContext, initial: true) { _, context in
                whatsNew?.context = context
            }
            .environment(\.consoleCommandRegistry, commandRegistry)
            .focusedSceneValue(\.consoleCommandTarget, commandTarget)
    }

    private var tabViewContent: some View {
        TabView(selection: tabViewSelection) {
            Tab(ConsoleTab.agents.title, systemImage: "sparkles", value: ConsoleTab.agents) {
                splitView(for: usesSidebarNavigation ? shownListTab : .agents)
            }
            Tab(value: ConsoleTab.terminals) {
                if !usesSidebarNavigation {
                    splitView(for: .terminals)
                } else {
                    Color.clear.toolbarVisibility(.hidden, for: .tabBar)
                }
            } label: {
                Label(ConsoleTab.terminals.title, systemImage: "terminal")
                    .environment(\.symbolVariants, .none)
            }
            Tab(ConsoleTab.github.title, systemImage: ConsoleTab.gitHubSymbol, value: ConsoleTab.github) {
                MainActorContent { gitHubTab() }
            }
            .hidden(!console.isGitHubEnabled)
            Tab(ConsoleTab.usage.title, systemImage: "chart.bar.xaxis", value: ConsoleTab.usage) {
                MainActorContent { usageTab() }
            }
            .hidden(!console.isUsageEnabled)
            Tab(ConsoleTab.hosts.title, systemImage: "server.rack", value: ConsoleTab.hosts) {
                MainActorContent {
                    hostList(
                        origin: hostsTabRequest?.origin.map { origin in
                            HostListOrigin(title: origin.title) { selectedTab.wrappedValue = origin }
                        })
                }
                .id(hostsTabGeneration)
            }
            .badge(hostUpdatesBadge)
            Tab(value: ConsoleTab.settings) {
                MainActorContent { settingsView() }
                    .id(settingsTabGeneration)
            } label: {
                Label(ConsoleTab.settings.title, systemImage: "gearshape")
                    .environment(\.symbolVariants, .none)
            }
            .hidden(settingsUnderHosts)
        }
        .onAppear {
            if listTab == nil { listTab = shownListTab }
            keyboardHandoff.isCovered = { [sceneWindow] in Self.isPresenting(over: sceneWindow) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .GCKeyboardDidConnect)) { _ in
            keyboardHandoff.keyboardCameUp()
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
                isHostsTabSelected = tab == .hosts
                isSettingsTabSelected = tab == .settings
                isUsageTabSelected = tab == .usage
                isGitHubTabSelected = tab == .github
                guard tab.isList else { return }
                if tab != leavingList, horizontalSizeClass == .regular {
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
                return usesSidebarNavigation && tab.isList ? .agents : tab
            },
            set: { tab in
                guard !(usesSidebarNavigation && tab.isList) else { return }
                selectedTab.wrappedValue = tab
            })
    }

    var usesSidebarNavigation: Bool {
        horizontalSizeClass == .regular && UIDevice.current.userInterfaceIdiom == .pad
    }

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
        listTab ?? ConsoleTab(rawValue: sceneListTab) ?? lastListTab
    }

    func pinListTab(_ tab: ConsoleTab) {
        listTab = tab
        sceneListTab = tab.rawValue
        lastListTab = tab
    }

    func showAgentsList(parking parked: ParkedSelection?) {
        let shown = shownListTab
        guard shown != .agents else { return }
        if horizontalSizeClass == .regular { rememberedSelections[shown] = parked }
        pinListTab(.agents)
    }

    func bringAgentForward(parking parked: ParkedSelection?) {
        let ownsPresentation = startAgentRequest != nil || isResumingConversation || isStartingTerminal
            || connectionDetailRequest != nil || isShowingHostIssues
            || isShowingHostsSheet || isShowingSettingsSheet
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
                guard scenePhase != .background else { return }
                splitVisibilities[tab, default: ConsoleSplitVisibilityState()]
                    .systemDidChangeVisibility($0, presentation: presentation)
            })
    }

    var tabBarChromeScheme: ColorScheme? {
        horizontalSizeClass == .regular ? terminalStatusBarColorScheme : nil
    }

    var hidesTabBar: Bool {
        if usesSidebarNavigation { return true }
        if currentTab == .github { return gitHubShownSelection != nil }
        return horizontalSizeClass == .compact && selectedItem.wrappedValue != nil
    }

    func detailSurfaceEdges(for tab: ConsoleTab) -> Edge.Set {
        !sidebarFloatsOverDetail && horizontalSizeClass == .regular
            && splitVisibility(for: tab).isSidebarVisible != false
            ? [.vertical, .trailing] : .all
    }

    var sidebarFloatsOverDetail: Bool {
        if #available(iOS 26.0, *) { true } else { false }
    }

    func detailTopInset(for tab: ConsoleTab) -> CGFloat {
        splitVisibility(for: tab).isSidebarVisible == false ? detailBar.bottom : detailBar.top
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
                compactPop.leaving =
                    if column == .sidebar, horizontalSizeClass == .compact, let shown = pickedDetail {
                        CompactPop.Leaving(tab: tab, detail: shown)
                    } else {
                        nil
                    }
            })
    }

    func changesDidClose(in tab: ConsoleTab) {
        guard compactPop.leaving?.tab == tab else { return }
        compactPop.leaving = nil
    }

    func detailColumnDidDisappear(in tab: ConsoleTab) {
        let leaving = compactPop.leaving
        compactPop.leaving = nil
        guard let leaving, leaving.tab == tab, tab == currentTab,
            leaving.detail == detailOnStage, horizontalSizeClass == .compact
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
                        || isPresentingOverConsole,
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
                if horizontalSizeClass == .regular {
                    splitVisibilities[tab, default: ConsoleSplitVisibilityState()].showSidebar()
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
            closeAgent: { clearSelection() },
            resumeConversation: { isResumingConversation = true })
    }

    var selectedItem: Binding<ConsoleSelection?> {
        Binding(
            get: {
                if let listPick { return listPick.selection }
                return listSelection(showing: detailOnStage)
            },
            set: {
                compactPop.leaving = nil
                listPick = ConsoleListPick(selection: $0)
            })
    }

    private var pickedDetail: ConsoleSelection? {
        if let listPick { return listPick.selection }
        return detailOnStage
    }

    private func listSelection(showing shown: ConsoleSelection?) -> ConsoleSelection? {
        guard let shown else { return nil }
        return horizontalSizeClass == .regular
            ? detailCores.listSelection(for: shown, console: console) : shown
    }

    private func pickFromList(_ selection: ConsoleSelection?) {
        switch selection {
        case .agent(let id): selectAgent(id)
        case .terminal(let id):
            if let terminal = console.terminals.first(where: { $0.id == id }) {
                selectTerminal(terminal)
            }
        case .leftBehind: break
        case nil: clearSelection()
        }
        if selection != nil { detailDidOpenFromSidebar() }
    }

    func detailDidOpenFromSidebar() {
        withAnimation(reduceMotion ? nil : .snappy) {
            splitVisibilities[currentTab]?.selectionDidOpenDetail()
        }
    }

    func openTerminal(
        _ terminal: ConsoleTerminal, from tab: ConsoleTab, bySidebar: Bool = false
    ) {
        if shownListTab == tab {
            selectTerminal(terminal)
            if bySidebar, currentTab == tab { detailDidOpenFromSidebar() }
        } else if horizontalSizeClass == .regular, !terminal.isAgent {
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
        horizontalSizeClass != .regular
            || UIDevice.current.userInterfaceIdiom != .pad
            || sidebarFloatsOverDetail
            || splitVisibility(for: currentTab).isSidebarVisible != true
            || stagedTerminalChromeScheme.map { $0 == colorScheme } ?? true
    }

    func sidebarReveal(for tab: ConsoleTab) -> (@MainActor @Sendable () -> Void)? {
        guard horizontalSizeClass == .regular else { return nil }
        return { [splitVisibilities = $splitVisibilities, reduceMotion] in
            withAnimation(reduceMotion ? nil : .snappy) {
                splitVisibilities.wrappedValue[tab, default: ConsoleSplitVisibilityState()]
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
        if let sceneRouting {
            sceneRouting.open(target, requiresKnownAgent: requiresKnownAgent)
        } else {
            notificationRouter.open(target, requiresKnownAgent: requiresKnownAgent)
        }
    }
}

private struct ConsoleListPick: Equatable {
    let id = UUID()
    let selection: ConsoleSelection?
}
