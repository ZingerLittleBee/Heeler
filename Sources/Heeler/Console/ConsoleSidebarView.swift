import SwiftUI
import UIKit

extension ConsoleView {
    func hostList(
        origin: HostListOrigin? = nil, onDone: (@MainActor () -> Void)? = nil
    ) -> some View {
        HostListView(
            store: hosts,
            initialHostID: hostsTabRequest?.hostID,
            opensHostHelper: hostsTabRequest?.opensHostHelper ?? false,
            usageStore: { console.agentUsageStoreIfRead(for: $0) },
            openUsage: { openUsage(for: $0) },
            showsSetupGuide: hostsTabRequest?.showsSetupGuide ?? false,
            connectionStatuses: console.hostStatuses,
            standingFailures: console.hostStandingFailures,
            latencies: console.hostLatencies,
            routeIDs: console.hostRouteIDs,
            syncIssues: console.hostSyncErrors,
            coreEnvironmentNotices: console.hostCoreEnvironmentNotices,
            harnessEdits: console,
            manualReconnectInFlightHostIDs: manualReconnectInFlightHostIDs,
            retryConnection: { await reconnectHost($0) },
            reconnectHost: { await reconnectMachine($0) },
            stopConnecting: { await console.cancelHostConnection($0) },
            origin: origin,
            settings: onDone == nil && settingsUnderHosts && !usesSidebarNavigation
                ? HostListSettingsLink(
                    page: { AnyView(settingsView(isPushed: true)) },
                    isShownInitially: hostsTabRequest?.showsSettings ?? false,
                    onShownChange: { isSettingsShownUnderHosts = $0 })
                : nil,
            onDone: onDone)
        .id(hostsTabRequest?.id)
    }

    func settingsView(onDone: (@MainActor () -> Void)? = nil, isPushed: Bool = false) -> some View {
        SettingsView(
            terminal: terminal,
            appearance: appearance,
            pushRegistration: pushRegistration,
            notificationPreferences: notificationPreferences,
            relaySettings: relaySettings,
            liveActivities: liveActivities,
            console: console,
            hosts: hosts.integratedHosts,
            rowLayoutHosts: hosts.rowLayoutHosts,
            onHostAdded: { openHostFromSettings($0) },
            openHostHelper: { openHostFromSettings($0, opensHostHelper: true) },
            onDone: onDone,
            isPushed: isPushed)
    }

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

    @ViewBuilder
    func gitHubTab() -> some View {
        if usesSidebarNavigation {
            let shown = gitHubShownSelection
            NavigationSplitView {
                GitHubListScreen(store: console.gitHub, terminals: gitHubTerminals, selection: gitHubSelectionID)
                    .environment(\.isSidebarColumn, true)
                    .modifier(SidebarListChrome(
                        shown: .github, lists: shownSidebarLists,
                        isPresented: $isShowingGitHubListMenu, titleFrame: $gitHubListMenuTitleFrame,
                        select: { selectedTab.wrappedValue = $0 }, footer: tabSidebarFooter))
            } detail: {
                NavigationStack {
                    if let shown {
                        GitHubItemScreen(
                            store: console.gitHub, host: shown.host, item: shown.item, send: gitHubSend,
                            write: gitHubWrite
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
                ConsoleTabBarBridge(chromeScheme: nil, hidesBar: true, request: tabBarRequest)
            }
            .toolbarVisibility(.hidden, for: .tabBar)
        } else {
            GitHubTabView(
                store: console.gitHub, path: gitHubPath, terminals: gitHubTerminals, send: gitHubSend,
                write: gitHubWrite)
                .background {
                    ConsoleTabBarBridge(chromeScheme: nil, hidesBar: hidesTabBar, request: tabBarRequest)
                }
                .toolbarVisibility(hidesTabBar ? .hidden : .automatic, for: .tabBar)
        }
    }

    var gitHubShownSelection: GitHubItemLink? {
        gitHubSelection.flatMap { $0.host.id == console.gitHub.selectedHost?.id ? $0 : nil }
    }

    var gitHubPath: Binding<[GitHubItemLink]> {
        Binding(
            get: { gitHubShownSelection.map { [$0] } ?? [] },
            set: { gitHubSelection = $0.last })
    }

    var gitHubSelectionID: Binding<GitHubItem.ID?> {
        Binding(
            get: { gitHubShownSelection?.item.id },
            set: { id in
                guard let id else {
                    gitHubSelection = nil
                    return
                }
                guard let host = console.gitHub.selectedHost, let item = console.gitHub.listItem(id, on: host) else {
                    return
                }
                gitHubSelection = GitHubItemLink(host: host, item: item)
            })
    }

    var gitHubSend: GitHubSendLink {
        GitHubSendLink { gitHubSendRequest = $0 }
    }

    var gitHubWrite: GitHubWriteLink {
        GitHubWriteLink { gitHubWriteRequest = $0 }
    }

    var gitHubTerminals: GitHubTerminalLink {
        let offered = hosts.consoleHosts.offeringNewItem(
            listsTerminals: true, capabilities: { console.capabilities(for: $0) })
        return GitHubTerminalLink(
            record: { host in offered.first { host.records.contains($0.id) }?.id },
            open: { id in
                gitHubTerminalHostID = id
                isStartingTerminal = true
            })
    }

    func leaveGitHub() {
        if isGitHubTabSelected { selectedTab.wrappedValue = shownListTab }
        isShowingGitHubListMenu = false
        gitHubSelection = nil
        gitHubSendRequest = nil
        gitHubWriteRequest = nil
    }

    var usageEntries: [AgentUsageHostEntry] {
        console.agentUsageEntries(for: hosts.integratedHosts)
    }

    var usageScope: Binding<Host.ID?> {
        Binding(
            get: {
                guard let id = usageScopeHostID, let machine = hosts.machine(containing: id) else {
                    return usageScopeHostID
                }
                return usageEntries.first { machine.contains($0.id) }?.id
            },
            set: { usageScopeHostID = $0 })
    }

    func usageTab() -> some View {
        usageTabContent()
            .environment(\.hostAccounts, HostAccountsProvider { [console] in console.hostAccountsStore(for: $0) })
            .environment(\.usageConsole, console)
    }

    @ViewBuilder
    func usageTabContent() -> some View {
        if usesSidebarNavigation {
            NavigationSplitView {
                AgentUsageSidebar(entries: usageEntries, scopeHostID: usageScope, metric: usageMetric)
                    .modifier(SidebarListChrome(
                        shown: .usage, lists: shownSidebarLists,
                        isPresented: $isShowingUsageListMenu, titleFrame: $usageListMenuTitleFrame,
                        select: { selectedTab.wrappedValue = $0 }, footer: tabSidebarFooter))
            } detail: {
                NavigationStack {
                    AgentUsageDashboard(
                        entries: usageEntries, scopeHostID: usageScope, metric: $usageMetric,
                        showsLimits: $usageShowsLimits, limitsRequested: $usageLimitsRequested,
                        allowsColumns: true)
                        .navigationTitle(
                            usageScope.wrappedValue.flatMap { id in usageEntries.first { $0.id == id }?.name }
                                ?? String(localized: "All Hosts"))
                        .toolbarTitleDisplayMode(.inlineLarge)
                }
            }
            .background {
                ConsoleTabBarBridge(chromeScheme: nil, hidesBar: true, request: tabBarRequest)
            }
            .toolbarVisibility(.hidden, for: .tabBar)
        } else {
            AgentUsageTabView(
                entries: usageEntries, scopeHostID: usageScope, metric: $usageMetric,
                limitsRequested: $usageLimitsRequested)
        }
    }

    var tabSidebarFooter: some View {
        HStack(spacing: 4) {
            Button(ConsoleTab.hosts.title, systemImage: "server.rack") { showHosts() }
                .overlay(alignment: .topTrailing) { SidebarIconBadge(label: hostUpdatesBadge) }
            Button(ConsoleTab.settings.title, systemImage: "gearshape") { showSettings() }
            Spacer(minLength: 0)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(SidebarIconButtonStyle())
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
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

    func splitView(for tab: ConsoleTab) -> some View {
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
                    .environment(\.consoleListShowsDisclosure, !presentation.usesRegularColumns)
                    .navigationTitle(tab.title)
                    .navigationSplitViewColumnWidth(
                        min: presentation.sidebarWidth.minimum,
                        ideal: presentation.sidebarWidth.ideal,
                        max: presentation.sidebarWidth.maximum)
                    .navigationBarTitleDisplayMode(usesSidebarNavigation ? .inline : .automatic)
                    .toolbar { toolbar(for: tab) }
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
                            .toolbar {
                                if usesSidebarNavigation,
                                    splitVisibility(for: tab).isSidebarVisible == false
                                {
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
            .onChange(of: presentation, initial: true) { _, presentation in
                guard scenePhase != .background else { return }
                splitVisibilities[tab, default: ConsoleSplitVisibilityState()]
                    .update(from: presentation)
            }
            .onChange(of: scenePhase) { _, phase in
                guard phase != .background else { return }
                splitVisibilities[tab, default: ConsoleSplitVisibilityState()]
                    .update(from: presentation)
            }
            .onChange(of: tab) { _, tab in
                splitVisibilities[tab, default: ConsoleSplitVisibilityState()]
                    .update(from: presentation)
            }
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
                ForEach([ConsoleTab.agents, .terminals], id: \.self) { @Sendable list in
                    MainActorContent {
                        sidebar(for: list)
                            .modifier(SidebarListShown(isShown: tab == list))
                    }
                }
            }
            .searchable(
                text: tab == .terminals ? $terminalSearchText : $agentSearchText,
                isPresented: tab == .terminals
                    ? $isTerminalSearchPresented : $isAgentSearchPresented,
                placement: .navigationBarDrawer(displayMode: .automatic),
                prompt: tab == .terminals ? String(localized: "Search Terminals") : String(localized: "Search Agents"))
            .searchFocused($focusedSearch, equals: tab)
            .sidebarSearchDrawer(following: tab)
            .overlay {
                GeometryReader { proxy in
                    let anchor = SidebarListMenu.anchor(
                        under: listMenuTitleFrame, in: proxy.frame(in: .global))
                    Color.clear
                        .frame(width: 1, height: 1)
                        .popover(isPresented: $isShowingListMenu, arrowEdge: .top) {
                            SidebarListChoices(
                                shown: tab, lists: shownSidebarLists,
                                isPresented: $isShowingListMenu, select: switchList(to:))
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
            MainActorContent { content }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .bottomTrailing) {
                    MainActorContent { agentHostIssueCornerOverlay }
                }
                .modifier(ConsoleListSearch(
                    text: $agentSearchText, isPresented: $isAgentSearchPresented,
                    focus: $focusedSearch, tab: .agents,
                    prompt: "Search Agents", showsField: !usesSidebarNavigation))
        case .terminals:
            if hosts.consoleHosts.isEmpty {
                noHostsView
            } else {
                MainActorContent {
                    let terminalIssues = visibleTerminalHostIssues
                    TerminalListView(
                        hosts: hosts.consoleHosts,
                        console: console,
                        presentation: terminalPresentation,
                        filteredHostIDs: hostFilter,
                        searchQuery: terminalSearchText,
                        selection: selectedItem,
                        onOpen: { openTerminal($0, from: .terminals, bySidebar: true) },
                        onOpenHost: { openHostIssue($0) },
                        onShowHostIssues: { isShowingHostIssues = true },
                        onNewTerminal: { isStartingTerminal = true },
                        onRetryHostIssues: { retryVisibleHostIssues(terminalIssues) },
                        isRetryingHostIssues: isRetryingAnyHost(in: terminalIssues))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .bottomTrailing) {
                    MainActorContent { terminalHostIssueCornerOverlay }
                }
                .modifier(ConsoleListSearch(
                    text: $terminalSearchText, isPresented: $isTerminalSearchPresented,
                    focus: $focusedSearch, tab: .terminals,
                    prompt: "Search Terminals", showsField: !usesSidebarNavigation))
            }
        case .github, .usage, .hosts, .settings:
            EmptyView()
        }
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

    func filterButton(for tab: ConsoleTab) -> some View {
        let isFiltered = !hostFilter.isEmpty || (tab == .agents && !listPresentation.statusFilter.isEmpty)
        return Button {
            filterPopoverTab = tab
        } label: {
            Label(
                tab == .agents ? "Filter Agents" : "Filter by Host",
                systemImage: isFiltered
                    ? "line.3.horizontal.decrease.circle.fill"
                    : "line.3.horizontal.decrease.circle")
        }
        .accessibilityValue(isFiltered ? "Filtered" : "All")
        .popover(isPresented: filterIsPresented(for: tab)) {
            filterChoices(for: tab)
        }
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
                if foldsListFilters, offersFilters(for: tab) {
                    Section {
                        Button("Filter by Host", systemImage: "line.3.horizontal.decrease.circle") {
                            filterPopoverTab = tab
                        }
                    }
                }
            } label: {
                Label("Presentation", systemImage: terminalPresentation.mode.systemImage)
            }
            .accessibilityLabel("Terminal list presentation")
            .accessibilityValue(terminalPresentation.mode.title)
            .popover(isPresented: foldsListFilters ? filterIsPresented(for: tab) : .constant(false)) {
                filterChoices(for: tab)
            }
        } else {
            Menu {
                Picker("Presentation", selection: presentationModeBinding) {
                    ForEach(ConsoleListPresentationMode.allCases) { @Sendable mode in
                        Label(mode.title, systemImage: mode.systemImage).tag(mode)
                    }
                }
                if foldsListFilters, offersFilters(for: tab) {
                    Section {
                        Button("Filter Agents", systemImage: "line.3.horizontal.decrease.circle") {
                            filterPopoverTab = tab
                        }
                    }
                }
            } label: {
                Label("Presentation", systemImage: listPresentation.mode.systemImage)
            }
            .accessibilityLabel("Agent list presentation")
            .accessibilityValue(listPresentation.mode.title)
            .popover(isPresented: foldsListFilters ? filterIsPresented(for: tab) : .constant(false)) {
                filterChoices(for: tab)
            }
        }
    }

    @ToolbarContentBuilder
    func toolbar(for tab: ConsoleTab) -> some ToolbarContent {
        if usesSidebarNavigation {
            ToolbarItem(placement: .topBarLeading) {
                SidebarListMenu(
                    shown: tab, lists: shownSidebarLists,
                    isPresented: $isShowingListMenu, frame: $listMenuTitleFrame)
            }
            .toolbarItemBackground(.hidden)
        }
        if !usesSidebarNavigation, horizontalSizeClass != .regular,
           offersFilters(for: tab), !foldsListFilters {
            ToolbarItem(placement: .primaryAction) {
                filterButton(for: tab).hoverEffect(.highlight)
            }
        }
        if !usesSidebarNavigation, horizontalSizeClass != .regular, !hosts.consoleHosts.isEmpty {
            ToolbarItem(placement: .primaryAction) {
                presentationMenu(for: tab).hoverEffect(.highlight)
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
        } else if horizontalSizeClass != .regular, !hosts.consoleHosts.isEmpty {
            ToolbarItem(placement: .primaryAction) {
                newItemButton(for: tab).hoverEffect(.highlight)
            }
        }
    }

    func wideSidebarListMenus(for tab: ConsoleTab) -> some View {
        HStack(spacing: 4) {
            Spacer(minLength: 0)
            if offersFilters(for: tab), !foldsListFilters {
                filterButton(for: tab).roundPointerHighlight()
            }
            if !hosts.consoleHosts.isEmpty {
                presentationMenu(for: tab).roundPointerHighlight()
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
                .overlay(alignment: .topTrailing) { SidebarIconBadge(label: hostUpdatesBadge) }
            Button(ConsoleTab.settings.title, systemImage: "gearshape") { showSettings() }
            Spacer(minLength: 0)
            if offersFilters(for: tab), !foldsListFilters {
                filterButton(for: tab).roundPointerHighlight()
            }
            if !hosts.consoleHosts.isEmpty {
                presentationMenu(for: tab).roundPointerHighlight()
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
                removedWorktreeSurface(receipt)
            } else if let agent = console.detailAgent(for: id) {
                let consoleHosts = hosts.consoleHosts
                let repeatLandings = notificationRouter.repeatLandings
                let session = detailCores.session(for: agent, console: console)
                KeyedContent(
                    key: ConsoleAgentDetailKey(
                        pass: detailBuilderPass, tab: tab, agent: agent, hosts: consoleHosts,
                        repeatLandings: repeatLandings, session: ObjectIdentifier(session),
                        opening: detailOpening)
                ) {
                    AgentDetailView(
                        agent: agent,
                        console: console,
                        terminal: terminal,
                        inputMode: inputMode,
                        detailSurface: detailSurface,
                        hosts: consoleHosts,
                        activity: activity,
                        keyboardHandoff: keyboardHandoff,
                        keyboardInset: keyboardInset,
                        stage: AgentDetailStage(
                            isVisible: { [notificationRouter] in
                                notificationRouter.path.last == id
                                    && console.detailAgent(for: id) != nil
                                    && currentTab == tab
                            },
                            hostID: id.hostID,
                            console: console,
                            sceneRouting: sceneRouting),
                        onSwitch: { selectAgent($0) },
                        onClosed: { clearSelection() },
                        onSelectTerminal: { selectTerminal($0) },
                        onShowsChanges: { shows in
                            if shows {
                                agentShowingChanges = id
                            } else {
                                if agentShowingChanges == id { agentShowingChanges = nil }
                                changesDidClose(in: tab)
                            }
                        },
                        onShowsChat: { shows in
                            if shows {
                                agentShowingChat = id
                            } else if agentShowingChat == id {
                                agentShowingChat = nil
                            }
                        },
                        repeatLandings: repeatLandings,
                        shellRoute: shellRoute(over: id),
                        composerSession: session
                    )
                    .id(ConsoleDetailIdentity(shown: .agent(id), opening: detailOpening))
                }
                .equatable()
            } else {
                let presentation = MissingAgentPresentation(
                    agentID: id, console: console, hosts: hosts)
                missingAgentSurface(
                    presentation, isRestoring: console.isRestoringSavedChats(on: id.hostID))
            }
        } else if let selectedTerminal {
            WorkspaceTerminalDetailView(
                terminal: console.terminals.first(where: { $0.id == selectedTerminal.id })
                    ?? selectedTerminal,
                console: console,
                corePin: detailCores.pin(for: selectedTerminal, console: console),
                settings: terminal,
                activity: activity,
                onSelectAgent: { selectAgent($0) },
                onSelectTerminal: { openTerminal($0, from: tab) },
                isSelected: {
                    self.selectedTerminal?.id == selectedTerminal.id
                        && notificationRouter.path.isEmpty
                        && currentTab == tab
                },
                keyboardHandoff: keyboardHandoff,
                agentSurface: detailSurface,
                onBack: { clearSelection() })
                .id(ConsoleDetailIdentity(shown: .terminal(selectedTerminal.id), opening: detailOpening))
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
        _ receipt: WorktreeRemovalReceipt
    ) -> some View {
        ContentUnavailableView {
            Label("Worktree Removed", systemImage: "checkmark.circle")
        } description: {
            Text(
                "The checkout at \(receipt.request.identity.checkoutPath) was removed and its workspace was closed. No branch was deleted."
            )
        } actions: {
            Button("Back to Console") { notificationRouter.path = [] }
                .buttonStyle(.borderedProminent)
                .hoverEffect(.highlight)
        }
    }

    @ViewBuilder
    func missingAgentSurface(
        _ presentation: MissingAgentPresentation, isRestoring: Bool
    ) -> some View {
        if isRestoring || presentation.renderingMode == .progress {
            MissingAgentProgressView(
                presentation: presentation,
                theme: terminal.themes.selection(for: themeAppearance),
                appearance: themeAppearance,
                showsStatus: !isRestoring)
        } else {
            ContentUnavailableView {
                Label(presentation.title, systemImage: presentation.systemImage)
            } description: {
                Text(presentation.message)
            } actions: {
                if presentation.cause == .paneGone {
                    Button("Back to Agents") { clearSelection() }
                        .buttonStyle(UnavailableCapsuleStyle(prominence: .primary))
                        .fixedSize(horizontal: true, vertical: false)
                        .hoverEffect(.highlight)
                        .accessibilityIdentifier("console.agentGone.backToAgents")
                }
            }
        }
    }
}
