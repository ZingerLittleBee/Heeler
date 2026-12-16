import SwiftUI
import HeelerCore
import HeelerDomain

extension ConsoleView {
    @ViewBuilder
    var content: some View {
        let _ = PerfTrace.count("ConsoleView.content")
        let mode = listPresentation.mode
        let groupedSections = mode == .grouped ? hostSections : []
        let hostWorkspace = mode == .byHostAndWorkspace ? hostWorkspaceSections : []
        let projectedSectionCount = mode == .grouped ? groupedSections.count : hostWorkspace.count
        let filtered = mode.usesHostSections ? [] : filteredAgents
        let visibleIssues = !mode.usesHostSections && filtered.isEmpty ? visibleHostIssues : []
        switch agentsSurface(
            mode: mode,
            filteredCount: filtered.count,
            visibleIssueCount: visibleIssues.count,
            projectedSectionCount: projectedSectionCount
        ) {
        case .noHosts:
            noHostsView
        case .noAgents:
            ContentUnavailableView {
                Label("No Agents", systemImage: "rectangle.on.rectangle.slash")
            } description: {
                Text("Agents detected on your Hosts appear here.")
            } actions: {
                if offersNewItem(on: .agents) {
                    EmptyStateActions {
                        EmptyStateButton("New Agent", prominence: .primary) { startAgentRequest = StartAgentRequest() }
                        EmptyStateButton("Resume") { isResumingConversation = true }
                    }
                }
            }
        case .noAgentsOnHost(let hostName):
            ContentUnavailableView {
                Label(
                    !hostName.isEmpty
                        ? String(localized: "No Agents on \(hostName)")
                        : hostFilter.count == 1
                            ? String(localized: "No Agents on this Host")
                            : String(localized: "No Agents on the Selected Hosts"),
                    systemImage: "line.3.horizontal.decrease.circle")
            } actions: {
                Button("Show All Hosts") { listPresentation.clearHostFilter() }
                    .hoverEffect(.highlight)
            }
        case .noSearchResults:
            if agentSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ContentUnavailableView {
                    Label("No Matching Agents", systemImage: "line.3.horizontal.decrease.circle")
                } actions: {
                    Button("Show All") { listPresentation.clearStatusFilter() }
                        .hoverEffect(.highlight)
                        .accessibilityIdentifier("agents.status-filter.clear-empty")
                }
            } else if !listPresentation.statusFilter.isEmpty {
                ContentUnavailableView {
                    Label("No Results for \u{201C}\(agentSearchText)\u{201D}", systemImage: "magnifyingglass")
                } description: {
                    Text("The status filter is on.")
                } actions: {
                    Button("Show All Statuses") { listPresentation.clearStatusFilter() }
                        .hoverEffect(.highlight)
                        .accessibilityIdentifier("agents.status-filter.clear-search")
                }
            } else {
                ContentUnavailableView.search(text: agentSearchText)
            }
        case .rows:
            if !mode.usesHostSections && filtered.isEmpty && !visibleIssues.isEmpty {
                ConsoleOfflineHostsEmptyView(
                    issues: visibleIssues,
                    onShowIssues: { isShowingHostIssues = true },
                    onOpenHost: { openHostIssue($0) },
                    onRetry: { retryVisibleHostIssues(visibleIssues) },
                    isRetrying: isRetryingAnyHost(in: visibleIssues))
            } else if usesFullScreenPush {
                agentsGrid(
                    mode: mode,
                    filtered: filtered,
                    groupedSections: groupedSections,
                    hostWorkspaceSections: hostWorkspace)
            } else {
                List(selection: selectedItem) {
                    switch mode {
                    case .flat: flatAgentListRows(filtered: filtered)
                    case .grouped: groupedAgentListRows(sections: groupedSections)
                    case .byWorkspace: workspaceAgentListRows
                    case .byHostAndWorkspace: hostWorkspaceAgentListRows(sections: hostWorkspace)
                    }
                }
                .modifier(ConsoleAgentListStyle(mode: mode))
                .modifier(ConsoleSidebarListTint())
                .modifier(
                    ConsoleAgentListScrollFreeze(
                        presentation: listPresentation,
                        rowChanges: console.rowChanges,
                        mode: mode,
                        scrollActivity: ui.agentListScrollActivity))
                .searchDrawerStartsTucked()
            }
        }
    }

    var noHostsView: some View {
        ContentUnavailableView {
            Label("No Hosts", systemImage: "server.rack")
        } description: {
            Text("Add a machine that runs Herdr, Tmux or Rex to see its Agents and Terminals here.")
        } actions: {
            NoHostsEmptyActions(
                onScanToPair: { presentHosts(action: .scanToPair) },
                onAddManually: { presentHosts(action: .addManually) },
                onSetupGuide: { presentHostSetupGuide() },
                onTryDemo: { ui.isTryingDemo = true }
            )
        }
    }

    @ViewBuilder
    var agentHostIssueCornerOverlay: some View {
        if ConsoleHostIssuePlacement(mode: listPresentation.mode) == .floatingCorner,
            !hosts.consoleHosts.isEmpty
        {
            let issues = visibleHostIssues
            ConsoleHostIssueCornerBadge(
                issues: issues,
                onOpenHost: { openHostIssue($0) },
                onShowAll: { isShowingHostIssues = true },
                scrollActivity: ui.agentListScrollActivity
            )
            .padding(.trailing, 13)
            .padding(.bottom, 9)
            .animation(
                reduceMotion || ui.agentListScrollActivity.isScrolling ? nil : .snappy(duration: 0.24),
                value: issues.isEmpty)
        }
    }

    @ViewBuilder
    var terminalHostIssueCornerOverlay: some View {
        if ConsoleHostIssuePlacement(mode: terminalPresentation.mode) == .floatingCorner,
            !hosts.consoleHosts.isEmpty
        {
            let issues = visibleTerminalHostIssues
            ConsoleHostIssueCornerBadge(
                issues: issues,
                onOpenHost: { openHostIssue($0) },
                onShowAll: { isShowingHostIssues = true },
                accessibilityID: "terminals.hostIssues.badge"
            )
            .padding(.trailing, 13)
            .padding(.bottom, 9)
            .animation(reduceMotion ? nil : .snappy(duration: 0.24), value: issues.isEmpty)
        }
    }

    func makeAgentRowKeys(
        for agents: [ConsoleAgent], pass: Int,
        qualifiers: [ConsoleAgent.ID: String], saved: [ConsoleAgent.ID: HostReadiness]
    ) -> [ConsoleAgentRowKey] {
        let selection = selectedItem.wrappedValue
        let shownAgentID = notificationRouter.path.last
        var layouts: [Host.ID: AgentRowLayout] = [:]
        var capabilitiesByHost: [Host.ID: HostCapabilities] = [:]
        var pinnedByHost: [Host.ID: Set<String>] = [:]
        let keys = agents.map { agent in
            let layout = layouts[agent.hostID] ?? {
                let resolved = console.rowLayout(for: agent.hostID)
                layouts[agent.hostID] = resolved
                return resolved
            }()
            let capabilities = capabilitiesByHost[agent.hostID] ?? {
                let resolved = console.capabilities(for: agent.hostID)
                capabilitiesByHost[agent.hostID] = resolved
                return resolved
            }()
            let pinnedPaneIDs = pinnedByHost[agent.hostID] ?? {
                let resolved = Set(console.pins.pinnedPaneIDs(for: agent.hostID))
                pinnedByHost[agent.hostID] = resolved
                return resolved
            }()
            let offers = ConsoleAgentRowOffers(
                capabilities: capabilities,
                supportsMultipleWindows: supportsMultipleWindows)
            let renamesTitle =
                capabilities.renamesConversationTitles
                && ChatProgram(rawValue: agent.agent.kind).map(AgentTitleNaming.supportsRename) == true
            let savedEntry = saved[agent.id]
            let presentation = passTracker.presentation(for: agent, layout: layout, hiding: [])
            let display = makeAgentRowDisplay(
                agent, presentation: presentation, capabilities: capabilities, isSaved: savedEntry != nil)
            return ConsoleAgentRowKey(
                pass: pass,
                agent: agent,
                display: display,
                qualifier: qualifiers[agent.id],
                saved: savedEntry,
                layout: layout,
                isPinned: pinnedPaneIDs.contains(agent.agent.paneID),
                isSelected: selection == .agent(agent.id),
                isShownInWindow: shownAgentID == agent.id,
                renamesTitle: renamesTitle,
                offers: offers)
        }
        passTracker.prunePresentationsIfNeeded(keeping: agents.count) {
            Set(agents.map(\.id))
        }
        return keys
    }

    func makeAgentRowDisplay(
        _ agent: ConsoleAgent, presentation: AgentCardPresentation,
        capabilities: HostCapabilities, isSaved: Bool
    ) -> ConsoleAgentRowDisplay {
        ConsoleAgentRowDisplay(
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
            offersHandOff: !isSaved && capabilities.uploads && capabilities.chat && console.offersHandOff(for: agent),
            renamesExistingTabs: !isSaved && capabilities.renamesExistingTabs,
            copyablePaneID: !isSaved && capabilities.copiesPaneID
                ? capabilities.copyablePaneID(agent.agent.paneID) : nil,
            closeActionTitle: !isSaved && capabilities.closeTab ? closeScope(for: agent).actionTitle : "")
    }

    @ViewBuilder
    func flatAgentListRows(filtered: [ConsoleAgent]) -> some View {
        let keys = makeAgentRowKeys(
            for: filtered, pass: rowBuilderPass,
            qualifiers: agentTitleQualifiers, saved: console.savedChatEntries)
        ForEach(keys, id: \.agent.id) { @Sendable key in
            KeyedContent(key: key) {
                agentRow(key)
            }
        }
    }

    @ViewBuilder
    var workspaceAgentListRows: some View {
        let qualifiers = agentTitleQualifiers
        let saved = console.savedChatEntries
        let pass = rowBuilderPass
        let selectedAgentID = notificationRouter.path.last
        ForEach(workspaceCards) { @Sendable card in
            MainActorContent {
                let hostIDs = serverIDs(ofHostContaining: card.primary.id.hostID)
                let keys = makeWorkspaceRowKeys(
                    for: card, pass: pass, selectedAgentID: selectedAgentID,
                    qualifiers: qualifiers, saved: saved,
                    drawsOwnCard: false, showsHost: true, hostIDs: hostIDs)
                Section {
                    ForEach(keys, id: \.placed.id) { @Sendable key in
                        KeyedContent(key: key) {
                            workspaceCardRow(key)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    func hostWorkspaceAgentListRows(sections: [ConsoleHostWorkspaceSection]) -> some View {
        let hasExpandedAgents = sections.contains { !$0.isCollapsed && !$0.host.agents.isEmpty }
        let qualifiers = hasExpandedAgents ? agentTitleQualifiers : [:]
        let saved = console.savedChatEntries
        let pass = rowBuilderPass
        let selectedAgentID = notificationRouter.path.last
        ForEach(sections) { @Sendable section in
            MainActorContent {
                let opensDetail = section.host.servers.count == 1 && connectionDetail(for: section.hostID) != nil
                Section {
                    if !section.isCollapsed && !opensDetail {
                        ForEach(section.workspaceGroups) { @Sendable group in
                            MainActorContent {
                                ConsoleWorkspaceGroupHeaderView(
                                    name: group.name,
                                    isCollapsed: group.isCollapsed,
                                    countText: String(group.agents.count),
                                    statusItems: group.statusCounts.items,
                                    accessibilityValue: group.accessibilityValue
                                ) {
                                    toggleWorkspaceGroup(group.id)
                                }
                                .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 2, trailing: 20))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                                .selectionDisabled()
                                .contextMenu {
                                    workspaceGroupHeaderContextMenu(groupID: group.id, hostIDs: group.hostIDs)
                                }
                                if !group.isCollapsed {
                                    ForEach(group.cards) { @Sendable card in
                                        MainActorContent {
                                            let keys = makeWorkspaceRowKeys(
                                                for: card, pass: pass, selectedAgentID: selectedAgentID,
                                                qualifiers: qualifiers, saved: saved,
                                                drawsOwnCard: true, showsHost: false, hostIDs: section.hostIDs)
                                            ForEach(keys, id: \.placed.id) { @Sendable key in
                                                KeyedContent(key: key) {
                                                    workspaceCardRow(key)
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        if !section.workspaceGroups.isEmpty && !section.ungroupedCards.isEmpty {
                            ConsoleWorkspaceUngroupedHeaderView()
                        }
                        ForEach(section.ungroupedCards) { @Sendable card in
                            MainActorContent {
                                let keys = makeWorkspaceRowKeys(
                                    for: card, pass: pass, selectedAgentID: selectedAgentID,
                                    qualifiers: qualifiers, saved: saved,
                                    drawsOwnCard: true, showsHost: false, hostIDs: section.hostIDs)
                                ForEach(keys, id: \.placed.id) { @Sendable key in
                                    KeyedContent(key: key) {
                                        workspaceCardRow(key)
                                    }
                                }
                            }
                        }
                    }
                } header: {
                    ConsoleHostSectionHeaderView(
                        presentation: ConsoleHostSectionHeaderPresentation(
                            section: section.host, opensConnectionDetail: opensDetail)
                    ) {
                        if opensDetail {
                            openHostIssue(section.hostID)
                        } else {
                            toggleHostSection(section.hostIDs)
                        }
                    }
                    .textCase(nil)
                    .contextMenu {
                        hostWorkspaceGroupMenu(hostIDs: section.hostIDs)
                    }
                }
            }
        }
    }

    func makeWorkspaceRowKeys(
        for card: ConsoleWorkspaceCard, pass: Int, selectedAgentID: ConsoleAgent.ID?,
        qualifiers: [ConsoleAgent.ID: String], saved: [ConsoleAgent.ID: HostReadiness],
        drawsOwnCard: Bool = false, showsHost: Bool = true, hostIDs: [Host.ID] = []
    ) -> [ConsoleWorkspaceRowKey] {
        let groupRevision = listPresentation.workspaceGroups.revision
        var layouts: [Host.ID: AgentRowLayout] = [:]
        var capabilitiesByHost: [Host.ID: HostCapabilities] = [:]
        var pinnedByHost: [Host.ID: Set<String>] = [:]
        let summariesForCollapsed: [ConsoleCheckoutSummary]? =
            card.isRepository && card.isCollapsed ? checkoutSummaries(card) : nil
        let summarySlicesForCollapsed: [ConsoleWorkspaceRowKey.CheckoutSummarySlice] =
            (summariesForCollapsed ?? []).map { summary in
                .init(
                    id: summary.id,
                    title: summary.title,
                    checkout: summary.checkout,
                    statuses: summary.agents.map(\.agent.status),
                    accessibilityText: summary.accessibilityText)
            }

        return card.rows.map { placed in
            let geometry = ConsoleWorkspaceRowKey.PlacedGeometry(
                id: placed.id,
                rule: placed.rule,
                isFirst: placed.isFirst,
                isLast: placed.isLast,
                followsHeader: placed.followsHeader)
            let reveal = foldReveal(placed, in: card)
            let foldState = ConsoleWorkspaceRowKey.FoldState(
                isLeaving: reveal.isLeaving,
                isRevealing: reveal.isRevealing,
                delay: reveal.delay)

            switch placed.row {
            case .header:
                let primary = card.primary
                let title = card.isRepository ? primary.checkout?.repoName ?? primary.title : primary.title
                let subtitle = showsHost
                    ? [primary.hostName, primary.pathText].compactMap { $0 }.joined(separator: " · ")
                    : (primary.pathText ?? "")
                let isPinned = console.workspacePins.isPinned(
                    hostID: primary.id.hostID, workspaceKeys: card.pinKeys)
                return ConsoleWorkspaceRowKey(
                    pass: pass,
                    placed: placed,
                    card: card,
                    geometry: geometry,
                    foldState: foldState,
                    slice: .header(
                        title: title,
                        subtitle: subtitle,
                        agentCount: card.agents.count,
                        isCollapsed: card.isCollapsed,
                        isPinned: isPinned,
                        accessibilityValue: card.accessibilityValue,
                        checkouts: summarySlicesForCollapsed),
                    drawsOwnCard: drawsOwnCard,
                    showsHost: showsHost,
                    hostIDs: hostIDs,
                    workspaceGroupRevision: groupRevision,
                    collapsedSummaries: summariesForCollapsed ?? [],
                    isPinned: isPinned)
            case .summary:
                let summaries = summariesForCollapsed ?? (card.isRepository ? checkoutSummaries(card) : [])
                let slices = summariesForCollapsed != nil
                    ? summarySlicesForCollapsed
                    : summaries.map { summary in
                        ConsoleWorkspaceRowKey.CheckoutSummarySlice(
                            id: summary.id,
                            title: summary.title,
                            checkout: summary.checkout,
                            statuses: summary.agents.map(\.agent.status),
                            accessibilityText: summary.accessibilityText)
                    }
                return ConsoleWorkspaceRowKey(
                    pass: pass,
                    placed: placed,
                    card: card,
                    geometry: geometry,
                    foldState: foldState,
                    slice: .summary(
                        statusItems: ConsoleHostAgentStatusCounts(agents: card.agents).items,
                        checkouts: slices),
                    drawsOwnCard: drawsOwnCard,
                    showsHost: showsHost,
                    hostIDs: hostIDs,
                    workspaceGroupRevision: groupRevision,
                    collapsedSummaries: summaries)
            case .checkout(let section):
                let title = checkoutTitle(section)
                return ConsoleWorkspaceRowKey(
                    pass: pass,
                    placed: placed,
                    card: card,
                    geometry: geometry,
                    foldState: foldState,
                    slice: .checkout(
                        sectionID: section.id,
                        isNested: section.isNested,
                        isCollapsed: section.isCollapsed,
                        checkout: section.checkout,
                        title: title,
                        agentCount: section.agents.count,
                        collapsedStatuses: section.isCollapsed ? section.agents.map(\.agent.status) : [],
                        accessibilityValue: section.isNested
                            ? section.accessibilityValue
                            : (section.agents.count == 1 ? "1 Agent" : "\(section.agents.count) Agents")),
                    drawsOwnCard: drawsOwnCard,
                    showsHost: showsHost,
                    hostIDs: hostIDs,
                    workspaceGroupRevision: groupRevision,
                    resolvedCheckoutTitle: title)
            case .agent(let agent, let section, let standsAlone):
                let layout = layouts[agent.hostID] ?? {
                    let resolved = console.rowLayout(for: agent.hostID)
                    layouts[agent.hostID] = resolved
                    return resolved
                }()
                let capabilities = capabilitiesByHost[agent.hostID] ?? {
                    let resolved = console.capabilities(for: agent.hostID)
                    capabilitiesByHost[agent.hostID] = resolved
                    return resolved
                }()
                let savedEntry = saved[agent.id]
                let origin = savedEntry == nil && capabilities.startsAgents
                    ? StartAgentStore.LaunchOrigin(beside: agent, in: console) : nil
                let renamesTitle =
                    capabilities.renamesConversationTitles
                    && ChatProgram(rawValue: agent.agent.kind).map(AgentTitleNaming.supportsRename) == true
                let agentShowsHost = showsHost && standsAlone && !card.isRepository
                let hiddenTokens = ConsoleWorkspaceCard.hiddenTokens(
                    for: agent, checkoutPath: section.checkout?.checkoutPath, showsHost: agentShowsHost)
                let presentation = passTracker.presentation(
                    for: agent, layout: layout, hiding: hiddenTokens)
                let display = makeAgentRowDisplay(
                    agent, presentation: presentation, capabilities: capabilities, isSaved: savedEntry != nil)
                let headingTitle = standsAlone
                    ? (card.isRepository ? checkoutTitle(section) : ConsoleCheckoutTitle(title: section.title))
                    : nil
                let pinnedPaneIDs = pinnedByHost[agent.hostID] ?? {
                    let resolved = Set(console.pins.pinnedPaneIDs(for: agent.hostID))
                    pinnedByHost[agent.hostID] = resolved
                    return resolved
                }()
                let isPinned = pinnedPaneIDs.contains(agent.agent.paneID)
                let isSelected = selectedAgentID == agent.id
                let offers = ConsoleAgentRowOffers(
                    capabilities: capabilities, supportsMultipleWindows: supportsMultipleWindows)
                return ConsoleWorkspaceRowKey(
                    pass: pass,
                    placed: placed,
                    card: card,
                    geometry: geometry,
                    foldState: foldState,
                    slice: .agent(
                        display: display,
                        standsAlone: standsAlone,
                        isRepository: card.isRepository,
                        headingTitle: headingTitle,
                        sectionCheckout: section.checkout,
                        qualifier: standsAlone ? nil : qualifiers[agent.id],
                        saved: savedEntry,
                        rowGap: layout.rowGap,
                        isPinned: isPinned,
                        isSelected: isSelected,
                        isShownInWindow: isSelected,
                        renamesTitle: renamesTitle,
                        offers: offers,
                        newAgentOrigin: origin),
                    drawsOwnCard: drawsOwnCard,
                    showsHost: showsHost,
                    hostIDs: hostIDs,
                    workspaceGroupRevision: groupRevision,
                    resolvedCheckoutTitle: headingTitle,
                    agentPresentation: presentation,
                    qualifier: qualifiers[agent.id],
                    saved: savedEntry,
                    layout: layout,
                    isPinned: isPinned,
                    isSelected: isSelected,
                    isShownInWindow: isSelected,
                    renamesTitle: renamesTitle,
                    offers: offers,
                    newAgentOrigin: origin)
            }
        }
    }

    @ViewBuilder
    func workspaceCardRow(_ key: ConsoleWorkspaceRowKey) -> some View {
        let _ = PerfTrace.count("ConsoleView.workspaceRow")
        let placed = key.placed
        let card = key.card
        let reveal = ConsoleFoldReveal(
            isLeaving: key.foldState.isLeaving,
            isRevealing: key.foldState.isRevealing,
            delay: key.foldState.delay)
        switch placed.row {
        case .header:
            let primary = card.primary
            let title = card.isRepository ? primary.checkout?.repoName ?? primary.title : primary.title
            let subtitle = key.showsHost
                ? [primary.hostName, primary.pathText].compactMap { $0 }.joined(separator: " · ")
                : (primary.pathText ?? "")
            ConsoleWorkspaceCardHeader(
                card: card, title: title,
                subtitle: subtitle,
                checkouts: key.collapsedSummaries,
                isPinned: key.isPinned,
                onToggle: { toggleWorkspaceSection(primary.id) }
            )
            .modifier(ConsoleWorkspaceCardRow(
                placed: placed, indent: .icon, top: 8, bottom: 4, drawsOwnCard: key.drawsOwnCard))
            .selectionDisabled()
            .contextMenu {
                workspacePinMenuButton(card, isPinned: key.isPinned)
                workspaceGroupMenu(for: card, hostIDs: key.hostIDs)
            }
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                Button {
                    toggleWorkspacePinAfterSwipe(card)
                } label: {
                    Label(
                        PinMenuCopy.workspace(isPinned: key.isPinned),
                        systemImage: key.isPinned ? "pin.slash.fill" : "pin.fill")
                }
                .tint(.orange)
            }
        case .summary:
            ConsoleWorkspaceCardSummary(
                card: card,
                checkouts: key.collapsedSummaries,
                onToggle: { toggleWorkspaceSection(card.primary.id) }
            )
            .modifier(reveal)
            .modifier(
                ConsoleWorkspaceCardRow(
                    placed: placed, indent: .text, top: 0, bottom: 6,
                    fillsShortestRow: false, drawsOwnCard: key.drawsOwnCard))
            .selectionDisabled()
        case .checkout(let section):
            ConsoleCheckoutHeader(
                section: section, title: key.resolvedCheckoutTitle ?? checkoutTitle(section),
                onToggle: section.isNested ? { toggleWorkspaceSection(section.id) } : nil
            )
            .modifier(reveal)
            .modifier(ConsoleWorkspaceCardRow(
                placed: placed, indent: .icon, top: 0, bottom: 0, drawsOwnCard: key.drawsOwnCard))
            .selectionDisabled()
        case .agent(let agent, let section, let standsAlone):
            let layout = key.layout ?? .consoleDefault
            let offers = key.offers ?? ConsoleAgentRowOffers(opensInNewWindow: false, closes: false)
            let topPadding: CGFloat = standsAlone ? (placed.followsHeader ? 0 : 6) : 2
            let bottomPadding: CGFloat = standsAlone ? 6 : 4
            let display = key.slice.agentDisplay
            agentLink(
                agent,
                isSaved: key.saved != nil,
                isPinned: key.isPinned,
                isShownInWindow: key.isShownInWindow,
                renamesTitle: key.renamesTitle,
                offers: offers,
                offersHandOff: display?.offersHandOff ?? false,
                renamesExistingTabs: display?.renamesExistingTabs ?? false,
                copyablePaneID: display?.copyablePaneID,
                closeActionTitle: display?.closeActionTitle ?? "",
                newAgentOrigin: key.newAgentOrigin,
                liftsCard: key.drawsOwnCard,
                workspaceGroupTarget: (card, key.hostIDs),
                background: ConsoleWorkspaceCardRow(
                    placed: placed, indent: .icon,
                    top: 0, bottom: 0,
                    isSelected: key.isSelected,
                    drawsOwnCard: key.drawsOwnCard)
            ) {
                cardAgentLabel(
                    agent, of: section, standsAlone: standsAlone, in: card,
                    layout: layout, isPinned: key.isPinned,
                    qualifier: key.qualifier, saved: key.saved,
                    headingTitle: key.resolvedCheckoutTitle,
                    precomputedPresentation: key.agentPresentation,
                    readsChanges: true,
                    showsHostInCard: key.showsHost)
                .padding(.top, topPadding)
                .padding(.bottom, bottomPadding)
                .modifier(reveal)
            } preview: {
                cardAgentLabel(
                    agent, of: section, standsAlone: standsAlone, in: card,
                    layout: layout, isPinned: key.isPinned,
                    qualifier: key.qualifier, saved: key.saved,
                    headingTitle: key.resolvedCheckoutTitle,
                    precomputedPresentation: key.agentPresentation,
                    readsChanges: false,
                    showsHostInCard: key.showsHost)
            }
        }
    }

    func cardAgentLabel(
        _ agent: ConsoleAgent, of section: ConsoleWorkspaceSection, standsAlone: Bool,
        in card: ConsoleWorkspaceCard, layout: AgentRowLayout, isPinned: Bool,
        qualifier: String?, saved: HostReadiness?,
        headingTitle: ConsoleCheckoutTitle? = nil,
        precomputedPresentation: AgentCardPresentation? = nil,
        readsChanges: Bool,
        showsHostInCard: Bool = true
    ) -> some View {
        let showsHost = showsHostInCard && standsAlone && !card.isRepository
        let heading = standsAlone
            ? AgentCardHeading(
                title: headingTitle
                    ?? (card.isRepository ? checkoutTitle(section) : ConsoleCheckoutTitle(title: section.title)),
                isProminent: !card.isRepository,
                systemImage: ConsoleWorkspaceCardIcon.systemName(for: section.checkout))
            : nil
        return AgentCardView(
            agent: agent,
            layout: layout,
            isPinned: isPinned,
            changes: readsChanges ? console.rowChanges.store(for: agent) : nil,
            qualifier: standsAlone ? nil : qualifier,
            saved: saved,
            hiddenTokens: ConsoleWorkspaceCard.hiddenTokens(
                for: agent, checkoutPath: section.checkout?.checkoutPath, showsHost: showsHost),
            heading: heading,
            showsHost: showsHost,
            lead: .card,
            precomputedPresentation: precomputedPresentation)
    }

    func checkoutTitle(_ section: ConsoleWorkspaceSection) -> ConsoleCheckoutTitle {
        let path = section.checkout?.checkoutPath
        return ConsoleCheckoutTitle(
            label: section.title,
            isMainCheckout: section.checkout?.isLinkedWorktree != true,
            branch: console.rowChanges.branch(at: path, for: section.agents)
                ?? console.savedBranch(on: section.id.hostID, atCheckoutPath: path))
    }

    func checkoutSummaries(_ card: ConsoleWorkspaceCard) -> [ConsoleCheckoutSummary] {
        card.checkouts.map { section in
            ConsoleCheckoutSummary(
                id: section.id, title: checkoutTitle(section), checkout: section.checkout,
                agents: section.agents)
        }
    }

    func toggleWorkspaceSection(_ id: ConsoleWorkspaceSection.ID) {
        guard agentSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard !reduceMotion else {
            listPresentation.toggleWorkspace(id)
            return
        }
        guard leavingSection == nil else { return }
        let cards = listPresentation.mode == .byHostAndWorkspace
            ? hostWorkspaceSections.flatMap(\.allCards)
            : workspaceCards
        let opensWorktree = cards.lazy.flatMap(\.nested).first { $0.id == id }?.isCollapsed == true
        guard !opensWorktree else {
            fold(id)
            return
        }
        withAnimation(.easeOut(duration: 0.12)) { leavingSection = id }
        Task {
            try? await Task.sleep(for: .milliseconds(120))
            fold(id)
        }
    }

    func fold(_ id: ConsoleWorkspaceSection.ID) {
        foldGeneration += 1
        let generation = foldGeneration
        withAnimation(.snappy) {
            leavingSection = nil
            foldingSection = id
            listPresentation.toggleWorkspace(id)
        }
        Task {
            try? await Task.sleep(for: .milliseconds(800))
            if foldGeneration == generation { foldingSection = nil }
        }
    }

    func fold(
        _ section: ConsoleWorkspaceSection.ID?, moves placed: ConsoleWorkspaceCard.Placed,
        in card: ConsoleWorkspaceCard
    ) -> Bool {
        guard let section else { return false }
        return switch placed.row {
        case .header: false
        case .summary, .checkout: section == card.id
        case .agent(_, let agentSection, _): section == card.id || section == agentSection.id
        }
    }

    func foldReveal(_ placed: ConsoleWorkspaceCard.Placed, in card: ConsoleWorkspaceCard) -> ConsoleFoldReveal {
        let isLeaving = fold(leavingSection, moves: placed, in: card)
        guard fold(foldingSection, moves: placed, in: card) else {
            return ConsoleFoldReveal(isLeaving: isLeaving, isRevealing: false, delay: 0)
        }
        let order = card.rows.prefix { $0.id != placed.id }
            .filter { fold(foldingSection, moves: $0, in: card) }.count
        return ConsoleFoldReveal(isLeaving: isLeaving, isRevealing: true, delay: Double(order) * 0.04)
    }

    @ViewBuilder
    func groupedAgentListRows(sections: [ConsoleHostSection]) -> some View {
        let hasExpandedAgents = sections.contains { !$0.isCollapsed && !$0.agents.isEmpty }
        let qualifiers = hasExpandedAgents ? agentTitleQualifiers : [:]
        let saved = console.savedChatEntries
        let pass = rowBuilderPass
        ForEach(sections) { @Sendable section in
            MainActorContent {
                let opensDetail = section.servers.count == 1 && connectionDetail(for: section.hostID) != nil
                Section {
                    if !section.isCollapsed && !opensDetail {
                        let keys = makeAgentRowKeys(
                            for: section.agents, pass: pass,
                            qualifiers: qualifiers, saved: saved)
                        ForEach(keys, id: \.agent.id) { @Sendable key in
                            KeyedContent(key: key) {
                                agentRow(key)
                            }
                        }
                    }
                } header: {
                    ConsoleHostSectionHeaderView(
                        presentation: ConsoleHostSectionHeaderPresentation(
                            section: section, opensConnectionDetail: opensDetail)
                    ) {
                        if opensDetail {
                            openHostIssue(section.hostID)
                        } else {
                            toggleHostSection(section.hostIDs)
                        }
                    }
                    .textCase(nil)
                    .contextMenu {
                        hostWorkspaceGroupMenu(hostIDs: section.hostIDs)
                    }
                }
            }
        }
    }

    func agentRow(_ key: ConsoleAgentRowKey) -> some View {
        let _ = PerfTrace.count("ConsoleView.agentRow")
        return agentLink(
            key.agent,
            isSaved: key.saved != nil,
            isPinned: key.isPinned,
            isShownInWindow: key.isShownInWindow,
            renamesTitle: key.renamesTitle,
            offers: key.offers,
            offersHandOff: key.display.offersHandOff,
            renamesExistingTabs: key.display.renamesExistingTabs,
            copyablePaneID: key.display.copyablePaneID,
            closeActionTitle: key.display.closeActionTitle,
            background: ConsoleRowSelectionBackground(isSelected: key.isSelected)
        ) {
            AgentCardView(
                agent: key.agent,
                layout: key.layout,
                isPinned: key.isPinned,
                changes: console.rowChanges.store(for: key.agent),
                qualifier: key.qualifier,
                saved: key.saved,
                precomputedPresentation: key.display.presentation)
        } preview: {
            AgentCardView(
                agent: key.agent,
                layout: key.layout,
                isPinned: key.isPinned,
                qualifier: key.qualifier,
                saved: key.saved,
                precomputedPresentation: key.display.presentation)
        }
        .listRowSeparator(.hidden)
        .modifier(ListRowVerticalInsets(4))
    }

    func currentAgent(_ fallback: ConsoleAgent) -> ConsoleAgent {
        console.chatDisplayAgents.first { $0.id == fallback.id } ?? fallback
    }

    func agentLink<RowContent: View, Background: ViewModifier, Preview: View>(
        _ agent: ConsoleAgent, isSaved: Bool, isPinned: Bool,
        isShownInWindow: Bool, renamesTitle: Bool, offers: ConsoleAgentRowOffers,
        offersHandOff: Bool, renamesExistingTabs: Bool,
        copyablePaneID: String?, closeActionTitle: String,
        newAgentOrigin: StartAgentStore.LaunchOrigin? = nil,
        liftsCard: Bool = false,
        workspaceGroupTarget: (card: ConsoleWorkspaceCard, hostIDs: [Host.ID])? = nil,
        background: Background,
        @ViewBuilder label: () -> RowContent, @ViewBuilder preview: @escaping () -> Preview
    ) -> some View {
        NavigationLink(value: ConsoleSelection.agent(agent.id)) {
            label()
                .modifier(ConsoleRowSelectionContent())
        }
        .onAppear { console.rowChanges.rowAppeared(agent) }
        .onDisappear { console.rowChanges.rowDisappeared(agent.id) }
        .onChange(of: agent.directory == nil) { _, lacksDirectory in
            if !lacksDirectory { console.rowChanges.agentReportedDirectory(agent) }
        }
        .modifier(background)
        .hoverEffect(.highlight)
        .modifier(
            ConsoleRowContextMenu(liftsCard: liftsCard) {
                agentContextMenuItems(
                    agent,
                    isSaved: isSaved,
                    isPinned: isPinned,
                    isShownInWindow: isShownInWindow,
                    renamesTitle: renamesTitle,
                    offers: offers,
                    offersHandOff: offersHandOff,
                    renamesExistingTabs: renamesExistingTabs,
                    copyablePaneID: copyablePaneID,
                    closeActionTitle: closeActionTitle,
                    newAgentOrigin: newAgentOrigin,
                    workspaceGroupTarget: workspaceGroupTarget)
            } preview: {
                preview()
            })
        .modifier(
            AgentWindowDrag(
                route: AgentRoute(agentID: agent.id),
                title: agent.agent.displayName,
                isEnabled: offers.opensInNewWindow))
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                togglePinAfterSwipe(currentAgent(agent))
            } label: {
                Label(
                    PinMenuCopy.agent(isPinned: isPinned),
                    systemImage: isPinned ? "pin.slash.fill" : "pin.fill")
            }
            .tint(.orange)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            if isSaved || offers.closes {
                Button {
                    let latest = currentAgent(agent)
                    if isSaved {
                        pendingSavedChatRemoval = latest
                    } else {
                        requestTabClose(latest)
                    }
                } label: {
                    Label(isSaved ? SavedChatRemovalCopy.confirm : String(localized: "Close"), systemImage: "trash")
                }
                .tint(.red)
            }
        }
    }

    func togglePinAfterSwipe(_ agent: ConsoleAgent) {
        Task {
            try? await Task.sleep(for: .milliseconds(1000))
            withAnimation(reduceMotion ? nil : .snappy) {
                console.togglePin(hostID: agent.hostID, paneID: agent.agent.paneID)
            }
        }
    }

    func workspacePinMenuButton(_ card: ConsoleWorkspaceCard, isPinned: Bool) -> some View {
        Button(
            PinMenuCopy.workspace(isPinned: isPinned),
            systemImage: PinMenuCopy.symbol(isPinned: isPinned)
        ) {
            toggleWorkspacePin(card)
        }
    }

    func toggleWorkspacePin(_ card: ConsoleWorkspaceCard) {
        withAnimation(reduceMotion ? nil : .snappy) {
            console.toggleWorkspacePin(
                hostID: card.primary.id.hostID,
                primaryKey: card.primaryPinKey,
                aliasKeys: card.aliasPinKeys)
        }
    }

    func toggleWorkspacePinAfterSwipe(_ card: ConsoleWorkspaceCard) {
        Task {
            try? await Task.sleep(for: .milliseconds(1000))
            toggleWorkspacePin(card)
        }
    }

    func agentsSurface(
        mode: ConsoleListPresentationMode,
        filteredCount: Int,
        visibleIssueCount: Int,
        projectedSectionCount: Int
    ) -> ConsoleAgentsSurface {
        ConsoleAgentsSurface(
            hostCount: hosts.consoleHosts.count,
            filteredHostName: hostFilter.isEmpty ? nil : filteredHostName,
            filteredAgentCount: filteredCount,
            visibleIssueCount: visibleIssueCount,
            presentationMode: mode,
            projectedSectionCount: projectedSectionCount,
            searchQuery: agentSearchText,
            isStatusFiltered: !listPresentation.statusFilter.isEmpty)
    }

    var hostSections: [ConsoleHostSection] {
        listPresentation.sectionsWithVisibleIDs(
            hosts: hosts.consoleHosts,
            console: console,
            filteredHostIDs: hostFilter,
            searchQuery: agentSearchText
        ).sections
    }

    var workspaceCards: [ConsoleWorkspaceCard] {
        listPresentation.workspaceCardsWithVisibleIDs(
            hosts: hosts.consoleHosts,
            console: console,
            filteredHostIDs: hostFilter,
            searchQuery: agentSearchText
        ).cards
    }

    var hostWorkspaceSections: [ConsoleHostWorkspaceSection] {
        listPresentation.hostWorkspaceSectionsWithVisibleIDs(
            hosts: hosts.consoleHosts,
            console: console,
            filteredHostIDs: hostFilter,
            searchQuery: agentSearchText
        ).sections
    }

    var visibleAgentIDs: [ConsoleAgent.ID] {
        switch listPresentation.mode {
        case .flat:
            listPresentation.filteredAgentSlice(
                in: console,
                filteredHostIDs: hostFilter,
                searchQuery: agentSearchText
            ).filteredIDs
        case .grouped:
            listPresentation.sectionsWithVisibleIDs(
                hosts: hosts.consoleHosts,
                console: console,
                filteredHostIDs: hostFilter,
                searchQuery: agentSearchText
            ).visibleAgentIDs
        case .byWorkspace:
            listPresentation.workspaceCardsWithVisibleIDs(
                hosts: hosts.consoleHosts,
                console: console,
                filteredHostIDs: hostFilter,
                searchQuery: agentSearchText
            ).visibleAgentIDs
        case .byHostAndWorkspace:
            listPresentation.hostWorkspaceSectionsWithVisibleIDs(
                hosts: hosts.consoleHosts,
                console: console,
                filteredHostIDs: hostFilter,
                searchQuery: agentSearchText
            ).visibleAgentIDs
        }
    }

    func toggleWorkspaceGroup(_ id: ConsoleWorkspaceGroup.ID) {
        guard agentSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        if reduceMotion {
            listPresentation.workspaceGroups.toggleCollapsed(id)
        } else {
            withAnimation(.snappy) {
                listPresentation.workspaceGroups.toggleCollapsed(id)
            }
        }
    }

    @ViewBuilder
    func workspaceGroupMenu(for card: ConsoleWorkspaceCard, hostIDs: [Host.ID]) -> some View {
        let resolvedHostIDs = hostIDs.isEmpty ? serverIDs(ofHostContaining: card.primary.id.hostID) : hostIDs
        let title = card.isRepository
            ? (card.primary.checkout?.repoName ?? card.primary.title)
            : card.primary.title
        ConsoleWorkspaceGroupAssignmentMenu(
            hostIDs: resolvedHostIDs,
            memberIDs: card.groupMemberIDs,
            workspaceTitle: title,
            workspaceSubtitle: card.primary.pathText,
            store: listPresentation.workspaceGroups,
            onOpenSheet: { workspaceGroupsSheet = $0 })
    }

    @ViewBuilder
    func hostWorkspaceGroupMenu(hostIDs: [Host.ID]) -> some View {
        Button("New Workspace Group…", systemImage: "folder.badge.plus") {
            workspaceGroupsSheet = .create(hostIDs: hostIDs)
        }
        Button("Manage Workspace Groups…", systemImage: "slider.horizontal.3") {
            workspaceGroupsSheet = .manage(hostIDs: hostIDs)
        }
    }

    @ViewBuilder
    func workspaceGroupHeaderContextMenu(
        groupID: ConsoleWorkspaceGroup.ID,
        hostIDs: [Host.ID]
    ) -> some View {
        Button("Edit Group…", systemImage: "pencil") {
            workspaceGroupsSheet = .edit(groupID: groupID, hostIDs: hostIDs)
        }
        Button("Manage Workspace Groups…", systemImage: "slider.horizontal.3") {
            workspaceGroupsSheet = .manage(hostIDs: hostIDs)
        }
        Divider()
        Button("Delete Group", systemImage: "trash", role: .destructive) {
            listPresentation.workspaceGroups.deleteGroup(groupID)
        }
    }

    var presentationModeBinding: Binding<ConsoleListPresentationMode> {
        Binding(
            get: { listPresentation.mode },
            set: { listPresentation.select($0) })
    }

    func toggleHostSection(_ hostIDs: [Host.ID]) {
        guard agentSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        if reduceMotion {
            listPresentation.toggleCollapsed(hostIDs)
        } else {
            withAnimation(.snappy) {
                listPresentation.toggleCollapsed(hostIDs)
            }
        }
    }

    var hostFilteredAgents: [ConsoleAgent] {
        listPresentation.filteredAgentSlice(
            in: console,
            filteredHostIDs: hostFilter,
            searchQuery: agentSearchText
        ).hostFiltered
    }

    var searchedAgents: [ConsoleAgent] {
        listPresentation.filteredAgentSlice(
            in: console,
            filteredHostIDs: hostFilter,
            searchQuery: agentSearchText
        ).searched
    }

    var filteredAgents: [ConsoleAgent] {
        listPresentation.filteredAgentSlice(
            in: console,
            filteredHostIDs: hostFilter,
            searchQuery: agentSearchText
        ).filtered
    }

    var statusFilterCounts: [ConsoleAgentStatusFilter: Int] {
        Dictionary(grouping: searchedAgents.compactMap { ConsoleAgentStatusFilter($0.agent.status) }) { $0 }
            .mapValues(\.count)
    }

    var agentTitleQualifiers: [ConsoleAgent.ID: String] {
        let span = PerfTrace.begin("console.list.title-qualifiers")
        defer { PerfTrace.end(span) }
        let isByWorkspace = listPresentation.mode.usesWorkspaceCards
        let savedStructures = isByWorkspace ? console.savedWorkspaceStructures : [:]
        return listPresentation.titleQualifiers(
            for: hostFilteredAgents,
            isByWorkspace: isByWorkspace,
            savedStructures: savedStructures,
            rowLayout: { console.rowLayout(for: $0) })
    }

    var visibleHostIssues: [ConsoleHostStatusPresentation] {
        guard agentSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return []
        }
        return filteredHostIssues
    }

    var visibleTerminalHostIssues: [ConsoleHostStatusPresentation] {
        guard terminalSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return []
        }
        return terminalPresentation.projection(hosts: hosts.consoleHosts, console: console)
            .issues(filteredHostIDs: hostFilter)
    }

    var filteredHostIssues: [ConsoleHostStatusPresentation] {
        Self.filteredHostIssues(hosts: hosts, console: console, hostFilter: hostFilter)
    }

    static func filteredHostIssues(
        hosts: HostStore, console: ConsoleStore, hostFilter: Set<Host.ID>
    ) -> [ConsoleHostStatusPresentation] {
        let listed = hosts.consoleHosts
        return console.machineIssues(
            for: hostFilter.isEmpty ? listed : listed.filter { hostFilter.contains($0.id) })
    }

    static func hostFilterChoices(in hosts: HostStore) -> [HostMachine] {
        let listed = Set(hosts.consoleHosts.map(\.id))
        return hosts.machines.filter { $0.isSelected(by: listed) }
    }

    var filteredHosts: [HostMachine] {
        let filter = hostFilter
        guard !filter.isEmpty else { return [] }
        return hosts.machines.filter { $0.isSelected(by: filter) }
    }

    var filteredHostName: String {
        let filtered = filteredHosts
        guard filtered.count == 1 else { return "" }
        return filtered.first?.name ?? ""
    }

    var newTerminalHostID: Host.ID? {
        Self.newTerminalHostID(
            offered: hosts.consoleHosts.offeringNewItem(
                listsTerminals: true, capabilities: { console.capabilities(for: $0) }),
            filteredTo: filteredHosts)
    }

    static func newTerminalHostID(offered: [Host], filteredTo filtered: [HostMachine]) -> Host.ID? {
        guard filtered.count == 1, let host = filtered.first else { return nil }
        return offered.first { host.contains($0.id) }?.id
    }

    private var agentGridColumns: [GridItem] {
        [GridItem(
            .adaptive(minimum: CGFloat(ConsoleIPadLayoutPolicy.gridMinimumCardWidth)),
            spacing: CGFloat(ConsoleIPadLayoutPolicy.gridColumnSpacing),
            alignment: .top)]
    }

    @ViewBuilder
    private func agentsGrid(
        mode: ConsoleListPresentationMode,
        filtered: [ConsoleAgent],
        groupedSections: [ConsoleHostSection],
        hostWorkspaceSections: [ConsoleHostWorkspaceSection]
    ) -> some View {
        ScrollView {
            Group {
                switch mode {
                case .flat:
                    let keys = makeAgentRowKeys(
                        for: filtered, pass: rowBuilderPass,
                        qualifiers: agentTitleQualifiers, saved: console.savedChatEntries)
                    LazyVGrid(
                        columns: agentGridColumns,
                        spacing: CGFloat(ConsoleIPadLayoutPolicy.gridRowSpacing)
                    ) {
                        ForEach(keys, id: \.agent.id) { @Sendable key in
                            KeyedContent(key: key) {
                                agentGridCard(key)
                            }
                        }
                    }
                case .grouped:
                    let hasExpandedAgents = groupedSections.contains { !$0.isCollapsed && !$0.agents.isEmpty }
                    let qualifiers = hasExpandedAgents ? agentTitleQualifiers : [:]
                    let saved = console.savedChatEntries
                    let pass = rowBuilderPass
                    LazyVStack(alignment: .leading, spacing: 20) {
                        ForEach(groupedSections) { @Sendable section in
                            MainActorContent {
                                let opensDetail = section.servers.count == 1 && connectionDetail(for: section.hostID) != nil
                                VStack(alignment: .leading, spacing: 10) {
                                    ConsoleHostSectionHeaderView(
                                        presentation: ConsoleHostSectionHeaderPresentation(
                                            section: section, opensConnectionDetail: opensDetail)
                                    ) {
                                        if opensDetail {
                                            openHostIssue(section.hostID)
                                        } else {
                                            toggleHostSection(section.hostIDs)
                                        }
                                    }
                                    if !section.isCollapsed && !opensDetail {
                                        let keys = makeAgentRowKeys(
                                            for: section.agents, pass: pass,
                                            qualifiers: qualifiers, saved: saved)
                                        LazyVGrid(
                                            columns: agentGridColumns,
                                            spacing: CGFloat(ConsoleIPadLayoutPolicy.gridRowSpacing)
                                        ) {
                                            ForEach(keys, id: \.agent.id) { @Sendable key in
                                                KeyedContent(key: key) {
                                                    agentGridCard(key)
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                case .byWorkspace:
                    workspaceCardGrid(
                        workspaceCards,
                        pass: rowBuilderPass,
                        selectedAgentID: notificationRouter.path.last,
                        qualifiers: agentTitleQualifiers,
                        saved: console.savedChatEntries,
                        showsHost: true,
                        hostIDs: [])
                case .byHostAndWorkspace:
                    let hasExpandedAgents = hostWorkspaceSections.contains {
                        !$0.isCollapsed && !$0.host.agents.isEmpty
                    }
                    let qualifiers = hasExpandedAgents ? agentTitleQualifiers : [:]
                    let saved = console.savedChatEntries
                    let pass = rowBuilderPass
                    let selectedAgentID = notificationRouter.path.last
                    LazyVStack(alignment: .leading, spacing: 20) {
                        ForEach(hostWorkspaceSections) { @Sendable section in
                            MainActorContent {
                                let opensDetail = section.host.servers.count == 1
                                    && connectionDetail(for: section.hostID) != nil
                                VStack(alignment: .leading, spacing: 10) {
                                    ConsoleHostSectionHeaderView(
                                        presentation: ConsoleHostSectionHeaderPresentation(
                                            section: section.host, opensConnectionDetail: opensDetail)
                                    ) {
                                        if opensDetail {
                                            openHostIssue(section.hostID)
                                        } else {
                                            toggleHostSection(section.hostIDs)
                                        }
                                    }
                                    if !section.isCollapsed && !opensDetail {
                                        ForEach(section.workspaceGroups) { @Sendable group in
                                            MainActorContent {
                                                VStack(alignment: .leading, spacing: 8) {
                                                    ConsoleWorkspaceGroupHeaderView(
                                                        name: group.name,
                                                        isCollapsed: group.isCollapsed,
                                                        countText: String(group.agents.count),
                                                        statusItems: group.statusCounts.items,
                                                        accessibilityValue: group.accessibilityValue
                                                    ) {
                                                        toggleWorkspaceGroup(group.id)
                                                    }
                                                    .contextMenu {
                                                        workspaceGroupHeaderContextMenu(
                                                            groupID: group.id, hostIDs: group.hostIDs)
                                                    }
                                                    if !group.isCollapsed {
                                                        workspaceCardGrid(
                                                            group.cards,
                                                            pass: pass,
                                                            selectedAgentID: selectedAgentID,
                                                            qualifiers: qualifiers,
                                                            saved: saved,
                                                            showsHost: false,
                                                            hostIDs: section.hostIDs)
                                                    }
                                                }
                                            }
                                        }
                                        if !section.workspaceGroups.isEmpty && !section.ungroupedCards.isEmpty {
                                            ConsoleWorkspaceUngroupedHeaderView()
                                        }
                                        if !section.ungroupedCards.isEmpty {
                                            workspaceCardGrid(
                                                section.ungroupedCards,
                                                pass: pass,
                                                selectedAgentID: selectedAgentID,
                                                qualifiers: qualifiers,
                                                saved: saved,
                                                showsHost: false,
                                                hostIDs: section.hostIDs)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, CGFloat(ConsoleIPadLayoutPolicy.gridHorizontalPadding))
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .modifier(
            ConsoleAgentListScrollFreeze(
                presentation: listPresentation,
                rowChanges: console.rowChanges,
                mode: mode,
                scrollActivity: ui.agentListScrollActivity))
        .searchDrawerStartsTucked()
    }

    private func agentGridCard(_ key: ConsoleAgentRowKey) -> some View {
        let _ = PerfTrace.count("ConsoleView.agentGridCard")
        let agent = key.agent
        let cardShape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return Button {
            pickFromList(.agent(agent.id))
        } label: {
            AgentCardView(
                agent: agent,
                layout: key.layout,
                isPinned: key.isPinned,
                changes: console.rowChanges.store(for: agent),
                qualifier: key.qualifier,
                saved: key.saved,
                precomputedPresentation: key.display.presentation)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(ListCard.fill, in: cardShape)
        }
        .buttonStyle(.plain)
        .contentShape(.hoverEffect, cardShape)
        .contentShape(.contextMenuPreview, cardShape)
        .hoverEffect(.highlight)
        .onAppear { console.rowChanges.rowAppeared(agent) }
        .onDisappear { console.rowChanges.rowDisappeared(agent.id) }
        .onChange(of: agent.directory == nil) { _, lacksDirectory in
            if !lacksDirectory { console.rowChanges.agentReportedDirectory(agent) }
        }
        .contextMenu {
            agentContextMenuItems(
                agent,
                isSaved: key.saved != nil,
                isPinned: key.isPinned,
                isShownInWindow: key.isShownInWindow,
                renamesTitle: key.renamesTitle,
                offers: key.offers,
                offersHandOff: key.display.offersHandOff,
                renamesExistingTabs: key.display.renamesExistingTabs,
                copyablePaneID: key.display.copyablePaneID,
                closeActionTitle: key.display.closeActionTitle,
                newAgentOrigin: nil)
        }
        .modifier(
            AgentWindowDrag(
                route: AgentRoute(agentID: agent.id),
                title: agent.agent.displayName,
                isEnabled: key.offers.opensInNewWindow))
    }

    private func workspaceCardGrid(
        _ cards: [ConsoleWorkspaceCard],
        pass: Int,
        selectedAgentID: ConsoleAgent.ID?,
        qualifiers: [ConsoleAgent.ID: String],
        saved: [ConsoleAgent.ID: HostReadiness],
        showsHost: Bool,
        hostIDs: [Host.ID]
    ) -> some View {
        LazyVGrid(
            columns: agentGridColumns,
            spacing: CGFloat(ConsoleIPadLayoutPolicy.gridRowSpacing)
        ) {
            ForEach(cards) { @Sendable card in
                MainActorContent {
                    workspaceGridCard(
                        card, pass: pass, selectedAgentID: selectedAgentID,
                        qualifiers: qualifiers, saved: saved,
                        showsHost: showsHost, hostIDs: hostIDs)
                }
            }
        }
    }

    private func workspaceGridCard(
        _ card: ConsoleWorkspaceCard,
        pass: Int,
        selectedAgentID: ConsoleAgent.ID?,
        qualifiers: [ConsoleAgent.ID: String],
        saved: [ConsoleAgent.ID: HostReadiness],
        showsHost: Bool = true,
        hostIDs: [Host.ID] = []
    ) -> some View {
        let resolvedHostIDs = hostIDs.isEmpty ? serverIDs(ofHostContaining: card.primary.id.hostID) : hostIDs
        let keys = makeWorkspaceRowKeys(
            for: card, pass: pass, selectedAgentID: selectedAgentID,
            qualifiers: qualifiers, saved: saved,
            showsHost: showsHost, hostIDs: resolvedHostIDs)
        let cardShape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(keys, id: \.placed.id) { @Sendable key in
                KeyedContent(key: key) {
                    workspaceGridRow(key)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ListCard.fill, in: cardShape)
        .clipShape(cardShape)
    }

    @ViewBuilder
    private func workspaceGridRow(_ key: ConsoleWorkspaceRowKey) -> some View {
        let _ = PerfTrace.count("ConsoleView.workspaceGridRow")
        let placed = key.placed
        let card = key.card
        let reveal = ConsoleFoldReveal(
            isLeaving: key.foldState.isLeaving,
            isRevealing: key.foldState.isRevealing,
            delay: key.foldState.delay)
        switch placed.row {
        case .header:
            let primary = card.primary
            let title = card.isRepository ? primary.checkout?.repoName ?? primary.title : primary.title
            let subtitle = key.showsHost
                ? [primary.hostName, primary.pathText].compactMap { $0 }.joined(separator: " · ")
                : (primary.pathText ?? "")
            ConsoleWorkspaceCardHeader(
                card: card, title: title,
                subtitle: subtitle,
                checkouts: key.collapsedSummaries,
                isPinned: key.isPinned,
                onToggle: { toggleWorkspaceSection(primary.id) }
            )
            .modifier(ConsoleWorkspaceGridRow(placed: placed, indent: .icon, top: 8, bottom: 4))
            .contentShape(Rectangle())
            .contextMenu {
                workspacePinMenuButton(card, isPinned: key.isPinned)
                workspaceGroupMenu(for: card, hostIDs: key.hostIDs)
            }
        case .summary:
            ConsoleWorkspaceCardSummary(
                card: card,
                checkouts: key.collapsedSummaries,
                onToggle: { toggleWorkspaceSection(card.primary.id) }
            )
            .modifier(reveal)
            .modifier(
                ConsoleWorkspaceGridRow(
                    placed: placed, indent: .text, top: 0, bottom: 6, fillsShortestRow: false))
        case .checkout(let section):
            ConsoleCheckoutHeader(
                section: section, title: key.resolvedCheckoutTitle ?? checkoutTitle(section),
                onToggle: section.isNested ? { toggleWorkspaceSection(section.id) } : nil
            )
            .modifier(reveal)
            .modifier(ConsoleWorkspaceGridRow(placed: placed, indent: .icon, top: 0, bottom: 0))
        case .agent(let agent, let section, let standsAlone):
            let layout = key.layout ?? .consoleDefault
            let offers = key.offers ?? ConsoleAgentRowOffers(opensInNewWindow: false, closes: false)
            let topPadding: CGFloat = standsAlone ? (placed.followsHeader ? 0 : 6) : 2
            let bottomPadding: CGFloat = standsAlone ? 6 : 4
            let display = key.slice.agentDisplay
            Button {
                pickFromList(.agent(agent.id))
            } label: {
                cardAgentLabel(
                    agent, of: section, standsAlone: standsAlone, in: card,
                    layout: layout, isPinned: key.isPinned,
                    qualifier: key.qualifier, saved: key.saved,
                    headingTitle: key.resolvedCheckoutTitle,
                    precomputedPresentation: key.agentPresentation,
                    readsChanges: true,
                    showsHostInCard: key.showsHost)
                    .padding(.top, topPadding)
                    .padding(.bottom, bottomPadding)
                    .modifier(reveal)
                    .modifier(ConsoleWorkspaceGridRow(placed: placed, indent: .icon, top: 0, bottom: 0))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
            .onAppear { console.rowChanges.rowAppeared(agent) }
            .onDisappear { console.rowChanges.rowDisappeared(agent.id) }
            .onChange(of: agent.directory == nil) { _, lacksDirectory in
                if !lacksDirectory { console.rowChanges.agentReportedDirectory(agent) }
            }
            .contextMenu {
                agentContextMenuItems(
                    agent,
                    isSaved: key.saved != nil,
                    isPinned: key.isPinned,
                    isShownInWindow: key.isShownInWindow,
                    renamesTitle: key.renamesTitle,
                    offers: offers,
                    offersHandOff: display?.offersHandOff ?? false,
                    renamesExistingTabs: display?.renamesExistingTabs ?? false,
                    copyablePaneID: display?.copyablePaneID,
                    closeActionTitle: display?.closeActionTitle ?? "",
                    newAgentOrigin: key.newAgentOrigin,
                    workspaceGroupTarget: (card, key.hostIDs))
            }
            .modifier(
                AgentWindowDrag(
                    route: AgentRoute(agentID: agent.id),
                    title: agent.agent.displayName,
                    isEnabled: offers.opensInNewWindow))
        }
    }

    @ViewBuilder
    private func agentContextMenuItems(
        _ agent: ConsoleAgent,
        isSaved: Bool,
        isPinned: Bool,
        isShownInWindow: Bool,
        renamesTitle: Bool,
        offers: ConsoleAgentRowOffers,
        offersHandOff: Bool,
        renamesExistingTabs: Bool,
        copyablePaneID: String?,
        closeActionTitle: String,
        newAgentOrigin: StartAgentStore.LaunchOrigin?,
        workspaceGroupTarget: (card: ConsoleWorkspaceCard, hostIDs: [Host.ID])? = nil
    ) -> some View {
        Button(
            PinMenuCopy.agent(isPinned: isPinned),
            systemImage: PinMenuCopy.symbol(isPinned: isPinned)
        ) {
            console.togglePin(
                hostID: agent.hostID, paneID: agent.agent.paneID)
        }
        if !isSaved, ChatProgram(rawValue: agent.agent.kind) != nil {
            Button("Bookmark Conversation", systemImage: "bookmark") {
                let latest = currentAgent(agent)
                Task { await console.bookmarkConversation(of: latest) }
            }
        }
        if renamesTitle {
            Button("Rename", systemImage: "pencil") {
                titleRename = console.titleRenameStore(for: currentAgent(agent))
            }
        }
        if renamesExistingTabs {
            Button("Rename Tab", systemImage: "rectangle.and.pencil.and.ellipsis") {
                tabRename = TabRenameRequest(
                    hostID: agent.hostID, tabID: agent.agent.tabID,
                    label: agent.tabLabel ?? "", instance: console.hostCores[agent.hostID])
            }
        }
        if offers.opensInNewWindow, !isShownInWindow {
            Button("Open in New Window", systemImage: "plus.rectangle.on.rectangle") {
                openInNewWindow(currentAgent(agent))
            }
        }
        if let newAgentOrigin {
            Button("New Agent", systemImage: "plus") {
                let latest = currentAgent(agent)
                let freshOrigin = StartAgentStore.LaunchOrigin(beside: latest, in: console)
                startAgentRequest = StartAgentRequest(origin: freshOrigin ?? newAgentOrigin)
            }
        }
        if offersHandOff {
            Button(HandOffCopy.action, systemImage: HandOffCopy.symbol) {
                handOffRequest = HandOffRequest(source: currentAgent(agent))
            }
        }
        if offers.moves, !isSaved {
            Button(MovePaneCopy.action, systemImage: MovePaneCopy.symbol) {
                movePaneRequest = MovePaneRequest(
                    agent: currentAgent(agent), instance: console.hostCores[agent.hostID])
            }
        }
        if let target = workspaceGroupTarget {
            workspaceGroupMenu(for: target.card, hostIDs: target.hostIDs)
        }
        if let paneID = copyablePaneID {
            CopyPaneIDButton(paneID: paneID)
        }
        if isSaved {
            Divider()
            Button(SavedChatRemovalCopy.action, systemImage: "trash", role: .destructive) {
                pendingSavedChatRemoval = currentAgent(agent)
            }
        } else if offers.closes {
            Divider()
            Button(
                closeActionTitle, systemImage: "trash",
                role: .destructive
            ) {
                requestTabClose(currentAgent(agent))
            }
        }
    }
}

private struct ConsoleWorkspaceGridRow: ViewModifier {
    let placed: ConsoleWorkspaceCard.Placed
    let indent: ConsoleWorkspaceCardRow.Indent
    let top: CGFloat
    let bottom: CGFloat
    var fillsShortestRow = true
    private var iconWidth = CardIconWidth()
    @Environment(\.displayScale) private var displayScale
    @Environment(\.defaultMinListRowHeight) private var minRowHeight

    private typealias Metrics = ConsoleWorkspaceCardMetrics

    func body(content: Content) -> some View {
        content
            .frame(
                maxWidth: .infinity,
                minHeight: fillsShortestRow ? max(0, max(44, minRowHeight) - top - bottom) : nil,
                alignment: .leading)
            .padding(.top, (placed.isFirst ? Metrics.endPadding : 0) + top)
            .padding(.bottom, (padsBottom ? Metrics.endPadding : 0) + bottom)
            .padding(.leading, indent == .text ? iconWidth.textInset : Metrics.padding)
            .padding(.trailing, Metrics.padding)
            .overlay(alignment: .top) {
                if placed.rule == .full {
                    Rectangle()
                        .fill(Color(uiColor: .separator))
                        .frame(height: 1 / displayScale)
                        .padding(.leading, indent == .text ? iconWidth.textInset : Metrics.padding)
                        .padding(.trailing, Metrics.padding)
                }
            }
    }

    private var padsBottom: Bool {
        switch placed.row {
        case .header, .checkout: false
        case .summary, .agent: placed.isLast
        }
    }
}
