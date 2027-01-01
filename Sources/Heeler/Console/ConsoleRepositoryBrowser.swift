import HeelerCore
import HeelerDomain
import HeelerExtensionCore
import SwiftUI

extension ConsoleView {
    var workspaceBrowser: ConsoleWorkspaceBrowser {
        ConsoleWorkspaceBrowser(hosts: hosts.consoleHosts, console: console, presentation: listPresentation)
    }

    var showsGroups: Bool {
        listPresentation.mode == .byGroup && !hosts.consoleHosts.isEmpty
    }

    var showsNarrowPage: Bool { showsGroups && ui.railExpansion.hasNarrowPage }

    var showsAllAgents: Bool {
        !showsGroups || workspaceBrowser.entry(listPresentation.selectedWorkspaceID) == nil
    }

    func drawsOwnHeader(for tab: ConsoleTab) -> Bool {
        tab == .agents && showsGroups && !usesSplitColumns
    }

    var visibleAgentIDsBesideRail: [ConsoleAgent.ID] {
        let query = agentSearchQuery
        if !query.isEmpty {
            return workspaceBrowser.search(query).rows.compactMap { match in
                if case .agent(let agent, _, _) = match { agent.id } else { nil }
            }
        }
        if let entry = workspaceBrowser.entry(listPresentation.selectedWorkspaceID) {
            let selection = usesSplitColumns ? selectedItem.wrappedValue : nil
            return entry.places.flatMap { place in
                let isCollapsed = entry.places.count > 1 && listPresentation.isPlaceCollapsed(place.id)
                return place.agents.filter {
                    !place.rememberedPaneIDs.contains($0.agent.paneID)
                        && (!isCollapsed || selection == .agent($0.id))
                }.map(\.id)
            }
        }
        return listPresentation.filteredAgentSlice(in: console, filteredHostIDs: hostFilter).filteredIDs
    }

    var agentsBrowser: some View {
        let browser = workspaceBrowser
        let isSearching = isSearchingAgents
        return ZStack {
            repositoryColumns(browser)
                .animation(nil, value: isSearching)
                .overlay {
                    ConsoleRepositoryOpaqueFill(isOnPane: false)
                        .ignoresSafeArea()
                        .animation(
                            isSearching ? .easeOut(duration: 0.12) : .easeOut(duration: 0.14).delay(0.08)
                        ) { $0.opacity(isSearching ? 1 : 0) }
                }
                .ignoresSafeArea(usesSplitColumns ? [] : .keyboard)
                .allowsHitTesting(!isSearching)
                .accessibilityHidden(isSearching)
            if isSearching {
                MainActorContent { [query = agentSearchQuery] in repositorySearch(query, in: browser) }
                    .transition(ConsoleStaggeredFade())
                    .zIndex(1)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isSearching)
        .modifier(ConsoleWindowControlsClearance(isNeeded: drawsOwnHeader(for: .agents)))
        .toolbarVisibility(drawsOwnHeader(for: .agents) ? .hidden : .automatic, for: .navigationBar)
        .modifier(
            TerminalRowActionsPresenter(
                actions: ui.terminalRowActions, console: console, selection: selectedItem))
        .onChange(of: abandonedWorkspaceID(in: browser), initial: true) { _, abandoned in
            if abandoned != nil { listPresentation.selectWorkspace(nil) }
        }
        .onChange(of: openedInRail(browser), initial: true) { _, opened in
            guard let opened, opened.selection != ui.selectionSeenInRail,
                browser.entry(listPresentation.selectedWorkspaceID) != nil
            else { return }
            ui.selectionSeenInRail = opened.selection
            showRepository(opened.entryID, in: browser)
        }
    }

    private func openedInRail(_ browser: ConsoleWorkspaceBrowser) -> ConsoleRailOpenedItem? {
        guard usesSplitColumns, let selection = selectedItem.wrappedValue,
            let entry = browser.entries.first(where: { $0.places.contains { $0.holds(selection) } })
        else { return nil }
        return ConsoleRailOpenedItem(selection: selection, entryID: entry.id)
    }

    private func abandonedWorkspaceID(in browser: ConsoleWorkspaceBrowser) -> ConsoleWorkspaceEntry.ID? {
        guard let id = listPresentation.selectedWorkspaceID, browser.entry(id) == nil else { return nil }
        guard hosts.consoleHosts.contains(where: { $0.id == id.hostID }),
            hostFilter.isEmpty || hostFilter.contains(id.hostID)
        else { return id }
        return console.hasCurrentListing(of: id.hostID) ? id : nil
    }

    private func repositoryColumns(_ browser: ConsoleWorkspaceBrowser) -> some View {
        let entry = browser.entry(listPresentation.selectedWorkspaceID)
        return ConsoleRepositoryColumns(
            isInSidebar: usesSplitColumns,
            showsRail: !browser.isEmpty || browser.isHostFiltered,
            expansion: ui.railExpansion,
            onSettle: { setRailOpen($0) },
            rail: { joint in
                ConsoleRepositoryRail(
                    browser: browser,
                    selected: entry?.id,
                    console: console,
                    onSelect: { id in
                        setRailOpen(false)
                        showRepository(id, in: browser)
                    },
                    onToggleFolder: { console.workspaceGroups.toggleCollapsed($0) },
                    onOpenGroup: { ui.workspaceGroupRequest = $0 },
                    dockRoom: listDockRoom,
                    expansion: ui.railExpansion,
                    joint: joint,
                    entryMenu: { repositoryMenu($0, in: browser) },
                    folderMenu: { id, hostIDs in
                        let folders = browser.machines.first { $0.hostIDs == hostIDs }?.folders ?? []
                        if folders.first(where: { $0.id == id })?.isAutomatic != true {
                            ConsoleWorkspaceGroupMenu(
                                id: id, hostIDs: hostIDs,
                                shownIDs: folders.filter { !$0.isAutomatic }.map(\.id),
                                store: console.workspaceGroups,
                                onOpen: { ui.workspaceGroupRequest = $0 })
                        }
                    })
            },
            pane: {
                MainActorContent { repositoryPane(entry, in: browser) }
            })
    }

    private func repositoryPane(
        _ entry: ConsoleWorkspaceEntry?, in browser: ConsoleWorkspaceBrowser
    ) -> some View {
        let order = [nil] + browser.shownEntries(selected: entry?.id).map(Optional.some)
        let index = order.firstIndex { $0?.id == entry?.id } ?? 0
        let previous = index > 0 ? order[index - 1] : nil
        let hasNext = index + 1 < order.count
        let next = hasNext ? order[index + 1] : nil
        return VStack(spacing: 0) {
            repositoryHeader(entry, in: browser)
            ZStack {
                ZStack {
                    if let entry {
                        repositoryPage(entry)
                            .modifier(
                                ConsoleRepositoryPullTracking(
                                    pull: ui.repositoryPull, turn: ui.repositoryPull.turn
                                ) { edge, distance in
                                    guard distance >= ConsoleRepositoryPull.threshold,
                                        edge == .top || hasNext
                                    else { return .springBack }
                                    return showRepository(edge == .top ? previous?.id : next?.id, in: browser)
                                        ? .hold : .springBack
                                })
                    } else {
                        allAgentsPage(next: hasNext ? next : nil, in: browser)
                    }
                }
                .id(entry?.id)
                .transition(
                    ConsoleRepositoryPageTransition(pull: ui.repositoryPull, travel: reduceMotion ? 0 : 90))
            }
            .clipShape(ConsoleRepositoryPageClip())
            .overlay(alignment: .top) {
                if entry != nil {
                    ConsoleRepositoryPullPill(
                        pull: ui.repositoryPull, edge: .top, entry: previous, console: console)
                        .padding(.top, 4)
                        .id(previous?.id)
                }
            }
            .overlay(alignment: .bottom) {
                if hasNext {
                    ConsoleRepositoryPullPill(
                        pull: ui.repositoryPull, edge: .bottom, entry: next, console: console)
                        .padding(.bottom, 12)
                        .id(next?.id)
                }
            }
        }
    }

    private func allAgentsPage(
        next: ConsoleWorkspaceEntry?, in browser: ConsoleWorkspaceBrowser
    ) -> some View {
        let offersField = drawsOwnHeader(for: .agents)
        let showsField = offersField && ui.repositoryPull.showsSearchField
        let fieldHeight = ui.repositoryPull.searchFieldHeight
        return MainActorContent { content }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .modifier(
                ConsoleRepositoryPullTracking(
                    pull: ui.repositoryPull, turn: ui.repositoryPull.turn, restsBelowField: showsField
                ) { edge, distance in
                    if edge == .top {
                        guard offersField, !showsField, distance >= fieldHeight / 2 else { return .springBack }
                        ui.repositoryPull.showsSearchField = true
                        return .rest(below: fieldHeight)
                    }
                    guard let next, distance >= ConsoleRepositoryPull.threshold else { return .springBack }
                    return showRepository(next.id, in: browser) ? .hold : .springBack
                } onSettle: { offset in
                    if offset > 60, ui.repositoryPull.showsSearchField {
                        ui.repositoryPull.showsSearchField = false
                    }
                })
            .overlay(alignment: .top) {
                if offersField {
                    ConsoleRepositorySearchReveal(pull: ui.repositoryPull, isShown: showsField) {
                        presentAgentSearch()
                    }
                }
            }
            .overlay(alignment: .bottomTrailing) {
                MainActorContent { agentHostIssueCornerOverlay }
            }
    }

    @ViewBuilder
    private func repositoryHeader(_ entry: ConsoleWorkspaceEntry?, in browser: ConsoleWorkspaceBrowser) -> some View {
        if let entry {
            ConsoleRepositoryHeader(
                title: entry.title, hostName: entry.hostName, link: entry.link,
                onOpenHost: { openHostIssue(entry.hostID) }
            ) {
                if !usesSplitColumns {
                    Button("Search", systemImage: "magnifyingglass") { presentAgentSearch() }
                        .accessibilityIdentifier("console.workspace.search")
                }
                Menu {
                    repositoryMenu(entry, in: browser)
                } label: {
                    Label("Workspace Actions", systemImage: "ellipsis")
                }
                .accessibilityIdentifier("console.workspace.actions")
            }
            .transition(ConsoleStaggeredFade())
        } else if !usesSplitColumns {
            ConsoleRepositoryHeader(title: ConsoleTab.agents.title) {
                if offersFilters(for: .agents), !foldsListFilters {
                    presentingFilterChoices(filterButton(for: .agents), for: .agents)
                }
                presentingFilterChoices(
                    presentationMenu(for: .agents), for: .agents, when: foldsListFilters)
                overviewButton(for: .agents)
                newItemButton(for: .agents)
            }
            .transition(ConsoleStaggeredFade())
        }
    }

    @ViewBuilder
    private func repositoryMenu(_ entry: ConsoleWorkspaceEntry, in browser: ConsoleWorkspaceBrowser) -> some View {
        Button(
            PinMenuCopy.workspace(isPinned: entry.isPinned),
            systemImage: PinMenuCopy.symbol(isPinned: entry.isPinned)
        ) {
            withAnimation(reduceMotion ? nil : .snappy) {
                console.toggleWorkspacePin(
                    hostID: entry.hostID, primaryKey: entry.pinKeys[0],
                    aliasKeys: Array(entry.pinKeys.dropFirst()))
            }
        }
        ConsoleWorkspaceGroupAssignmentMenu(
            hostIDs: entry.machineHostIDs, memberIDs: entry.memberIDs,
            byLead: browser.storedFolder(of: entry.id) == nil
                ? browser.folder(of: entry.id).map {
                    ConsoleDisplayedGroup(id: $0.id, name: $0.name, isAutomatic: $0.isAutomatic)
                } : nil,
            store: console.workspaceGroups,
            onOpen: { ui.workspaceGroupRequest = $0 })
        if let source = ConsoleRepositoryIconSource(entry) {
            Button("Choose Icon…", systemImage: "photo") {
                ui.repositoryIconRequest = ConsoleRepositoryIconRequest(entry: entry, source: source)
            }
        }
    }

    @discardableResult
    func showRepository(_ id: ConsoleWorkspaceEntry.ID?, in browser: ConsoleWorkspaceBrowser) -> Bool {
        let current = browser.entry(listPresentation.selectedWorkspaceID)?.id
        guard id != current else { return false }
        ui.selectionSeenInRail = selectedItem.wrappedValue
        let order = browser.entries.map(\.id)
        let position = { (id: ConsoleWorkspaceEntry.ID?) in id.flatMap { order.firstIndex(of: $0) } ?? -1 }
        ui.repositoryPull.turnPage(forward: position(id) > position(current))
        ui.repositoryPull.showsSearchField = false
        withAnimation(reduceMotion ? .easeOut(duration: 0.15) : ConsoleRailExpansion.slide) {
            listPresentation.selectWorkspace(id)
        }
        return true
    }

    func setRailOpen(_ isOpen: Bool) {
        ui.railExpansion.setOpen(isOpen, animated: !reduceMotion)
    }

    func presentAgentSearch() {
        isAgentSearchPresented = true
    }
}

private struct ConsoleRailOpenedItem: Equatable {
    let selection: ConsoleSelection
    let entryID: ConsoleWorkspaceEntry.ID
}

extension ConsoleWorkspacePlace {
    fileprivate func holds(_ selection: ConsoleSelection) -> Bool {
        switch selection {
        case .agent(let id): agents.contains { $0.id == id }
        case .terminal(let id): terminals.contains { $0.id == id }
        case .leftBehind: false
        }
    }
}

private struct ConsoleWindowControlsClearance: ViewModifier {
    let isNeeded: Bool
    @State private var height: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .safeAreaPadding(.top, isNeeded ? height : 0)
            .onWindowControlsHeightChange(belowSafeArea: true) { height = $0 }
    }
}

struct ConsoleStaggeredFade: Transition {
    func body(content: Content, phase: TransitionPhase) -> some View {
        let isShown = phase.isIdentity
        return content.animation(isShown ? .easeOut(duration: 0.18).delay(0.08) : .easeOut(duration: 0.1)) {
            @Sendable fade in
            fade.opacity(isShown ? 1 : 0)
        }
    }
}

private struct ConsoleRenderedOffset: GeometryEffect {
    var y: CGFloat

    var animatableData: CGFloat {
        get { y }
        set { y = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 0, y: y))
    }
}

private struct ConsoleRepositoryPageTransition: Transition {
    let pull: ConsoleRepositoryPull
    let travel: CGFloat

    func body(content: Content, phase: TransitionPhase) -> some View {
        ConsoleStaggeredFade().apply(
            content: content.modifier(ConsoleRenderedOffset(y: offset(phase)).ignoredByLayout()), phase: phase)
    }

    private func offset(_ phase: TransitionPhase) -> CGFloat {
        let step = pull.movesForward ? travel : -travel
        return switch phase {
        case .willAppear: step
        case .identity: 0
        case .didDisappear: -step
        }
    }
}

private struct ConsoleRepositoryPageClip: Shape {
    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height + 200))
    }
}

private struct ConsoleRepositoryColumns<Rail: View, Pane: View>: View {
    let isInSidebar: Bool
    let showsRail: Bool
    let expansion: ConsoleRailExpansion
    let onSettle: (Bool) -> Void
    @ViewBuilder let rail: (ConsoleRailJoint) -> Rail
    @ViewBuilder let pane: () -> Pane

    @State private var joint = ConsoleRailJoint()

    var body: some View {
        ZStack(alignment: .topLeading) {
            if showsRail {
                rail(joint)
                    .overlay(alignment: .top) { railCap }
                    .modifier(ConsoleRailClip(expansion: expansion))
            }
            pane()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .modifier(
                    ConsoleRepositoryPaneSurface(
                        isInSidebar: isInSidebar, showsRail: showsRail, expansion: expansion, joint: joint,
                        onClose: { onSettle(false) }))
                .padding(.leading, showsRail ? ConsoleRailLayout.width : 0)
                .modifier(ConsoleRepositoryPaneSlide(showsRail: showsRail, expansion: expansion))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { expansion.fit(in: $0) }
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.leading } action: { expansion.leadingInset = $0 }
        .modifier(ConsoleRepositoryColumnClip(isNeeded: isInSidebar, expansion: expansion))
        .gesture(ConsoleRailPan(isEnabled: showsRail, expansion: expansion, settle: onSettle))
        .background {
            if !isInSidebar {
                (showsRail ? ConsoleRepositoryColors.shelf : ConsoleRepositoryColors.pane).ignoresSafeArea()
            }
        }
    }

    @ViewBuilder
    private var railCap: some View {
        if !isInSidebar {
            Color.clear
                .frame(height: 0)
                .background(ConsoleRepositoryColors.shelf, ignoresSafeAreaEdges: .top)
                .allowsHitTesting(false)
        }
    }
}

private struct ConsoleRailClip: ViewModifier {
    let expansion: ConsoleRailExpansion

    func body(content: Content) -> some View {
        content.clipShape(ConsoleRailWindow(width: expansion.width))
    }
}

private struct ConsoleRepositoryColumnClip: ViewModifier {
    let isNeeded: Bool
    let expansion: ConsoleRailExpansion

    func body(content: Content) -> some View {
        if isNeeded {
            content
                .padding(.leading, expansion.leadingInset)
                .clipShape(Rectangle())
                .padding(.leading, -expansion.leadingInset)
        } else {
            content
        }
    }
}

private struct ConsoleRepositoryPaneSlide: ViewModifier {
    let showsRail: Bool
    let expansion: ConsoleRailExpansion

    func body(content: Content) -> some View {
        content
            .geometryGroup()
            .offset(x: showsRail ? expansion.travel * expansion.progress : 0)
    }
}

private struct ConsoleRepositoryPaneSurface: ViewModifier {
    let isInSidebar: Bool
    let showsRail: Bool
    let expansion: ConsoleRailExpansion
    let joint: ConsoleRailJoint
    let onClose: () -> Void

    func body(content: Content) -> some View {
        let isOpen = showsRail && expansion.isOpen
        let progress = showsRail ? expansion.progress : 0
        let share = joint.cornerShare + (1 - joint.cornerShare) * progress
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: showsRail ? ConsoleRailJoint.cornerHeight * share : 0,
            bottomLeadingRadius: isInSidebar && showsRail ? ConsoleRailJoint.cornerHeight : 0,
            style: .continuous)
        let fill = shape.fill(ConsoleRepositoryColors.pane(inSidebar: isInSidebar))
        let covered = content
            .allowsHitTesting(!isOpen)
            .accessibilityHidden(isOpen)
            .overlay {
                Group {
                    if isInSidebar {
                        ConsoleRepositoryOpaqueFill(isOnPane: true)
                    } else {
                        fill.ignoresSafeArea(.container, edges: [.bottom, .trailing])
                    }
                }
                .opacity(progress * 0.6)
                .allowsHitTesting(false)
            }
            .overlay {
                if isOpen {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture(perform: onClose)
                        .accessibilityElement()
                        .accessibilityLabel("Hide Names")
                        .accessibilityAddTraits(.isButton)
                        .transition(.identity)
                }
            }
        if isInSidebar {
            covered.background { fill }.clipShape(shape)
        } else {
            covered.background { fill.ignoresSafeArea(.container, edges: [.bottom, .trailing]) }
        }
    }
}

struct ConsoleRepositoryHeader<Controls: View>: View {
    let title: String
    var hostName: String?
    var link = ConsoleWorkspaceEntry.Link.online
    var onOpenHost: () -> Void = {}
    @ViewBuilder let controls: () -> Controls

    @Environment(\.isSidebarColumn) private var isSidebarColumn
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @ScaledMetric(relativeTo: .title2) private var titleSize: CGFloat = 25
    @ScaledMetric(relativeTo: .title3) private var sidebarTitleSize: CGFloat = 20

    private var isOneLine: Bool { !isSidebarColumn && verticalSizeClass == .compact }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            ZStack(alignment: .topLeading) {
                heading
                    .id([title, hostName])
                    .transition(ConsoleStaggeredFade())
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, hostName == nil || isOneLine ? 14 : 8)
            HStack(spacing: 0) {
                controls()
            }
            .labelStyle(.iconOnly)
            .buttonStyle(SidebarIconButtonStyle())
            .menuStyle(.button)
            .padding(.horizontal, isSidebarColumn ? 0 : 4)
            .modifier(ConsoleRepositoryControlsGlass(isShown: !isSidebarColumn))
            .padding(.top, isOneLine ? 3 : 8)
        }
        .padding(.leading, 16)
        .padding(.trailing, isSidebarColumn ? 6 : 10)
        .frame(minHeight: isOneLine ? 50 : isSidebarColumn ? 60 : 62, alignment: .top)
    }

    @ViewBuilder
    private var heading: some View {
        if isOneLine {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                titleText
                host
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                titleText
                host
            }
        }
    }

    private var titleText: some View {
        Text(verbatim: title)
            .font(.system(size: isSidebarColumn ? sidebarTitleSize : titleSize, weight: .bold))
            .lineLimit(1)
            .minimumScaleFactor(0.72)
            .layoutPriority(1)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("console.workspace.title")
    }

    @ViewBuilder
    private var host: some View {
        if let hostName {
            if link == .online {
                hostText(hostName)
            } else {
                Button(action: onOpenHost) { hostText(hostName) }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
            }
        }
    }

    private func hostText(_ name: String) -> some View {
        ConsoleRepositoryHostText(name: name, link: link)
            .font(.footnote)
    }
}

struct ConsoleRepositoryHostText: View {
    let name: String
    let link: ConsoleWorkspaceEntry.Link

    var body: some View {
        HStack(spacing: 0) {
            Text(verbatim: name)
                .foregroundStyle(.secondary)
            ConsoleRepositoryLinkText(link: link)
                .layoutPriority(1)
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}

struct ConsoleRepositoryLinkText: View {
    let link: ConsoleWorkspaceEntry.Link

    var body: some View {
        if link != .online {
            HStack(spacing: 0) {
                Text(verbatim: " · ").foregroundStyle(.secondary)
                if link == .offline {
                    Text("Offline").foregroundStyle(Color(uiColor: AgentStatus.blocked.inkUIColor))
                } else {
                    Text("Connecting…").foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct ConsoleRepositoryControlsGlass: ViewModifier {
    let isShown: Bool

    func body(content: Content) -> some View {
        if isShown {
            content.headerGlass(in: Capsule(), opacity: 1)
        } else {
            content
        }
    }
}
