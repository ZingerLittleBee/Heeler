import HeelerCore
import HeelerDomain
import SwiftUI

private struct ConsoleRepositoryAgentKey: Equatable, Sendable {
    let row: ConsoleAgentRowKey
    let isDimmed: Bool
    let isRemembered: Bool
    let newAgentOrigin: StartAgentStore.LaunchOrigin?
}

private struct ConsoleRepositoryTerminalKey: Equatable, Sendable {
    let pass: Int
    let terminal: ConsoleTerminal
    let showsTab: Bool
    let isPinned: Bool
    let isSelected: Bool
    let isDimmed: Bool
    let isRemembered: Bool
    let closes: Bool
}

private struct ConsoleBranchReadID: Hashable {
    let places: [ConsoleWorkspacePlace.ID]
    let generation: UInt64?
}

enum ConsoleRepositoryMetrics {
    static let edge: CGFloat = 16
    static let selectionMargin: CGFloat = 4
    static let sidebarWidth: CGFloat = 392
    static let rowInsets = EdgeInsets(top: 4, leading: edge, bottom: 4, trailing: edge)
    static let tileSide: CGFloat = 34
}

extension ConsoleView {
    func repositoryPage(_ entry: ConsoleWorkspaceEntry) -> some View {
        let folds = entry.places.count > 1
        let isDimmed = entry.link == .offline
        let pass = rowBuilderPass
        let saved = console.savedChatEntries
        let qualifiers = listPresentation.titleQualifiers(
            for: entry.agents, isByWorkspace: true,
            savedStructures: console.savedWorkspaceStructures,
            rowLayout: { console.rowLayout(for: $0) })
        return List(selection: selectedItem) {
            ForEach(entry.places) { @Sendable place in
                MainActorContent {
                    let isFirst = place.id == entry.places.first?.id
                    let isLast = place.id == entry.places.last?.id
                    let isCollapsed = folds && !place.isEmpty && listPresentation.isPlaceCollapsed(place.id)
                    Section {
                        repositoryRows(
                            place, isCollapsed: isCollapsed, isDimmed: isDimmed, pass: pass,
                            qualifiers: qualifiers, saved: saved)
                        if !isLast {
                            Color.clear
                                .frame(height: 12)
                                .listRowInsets(EdgeInsets())
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                                .selectionDisabled()
                                .accessibilityHidden(true)
                        }
                    } header: {
                        placeHeader(
                            place, in: entry, isFirst: isFirst, folds: folds && !place.isEmpty,
                            isCollapsed: isCollapsed)
                    }
                    .listSectionSeparator(.hidden)
                }
            }
        }
        .listStyle(.plain)
        .listSectionSpacing(.custom(0))
        .contentMargins(.top, 0, for: .scrollContent)
        .environment(\.defaultMinListRowHeight, 0)
        .environment(\.defaultMinListHeaderHeight, 0)
        .scrollContentBackground(.hidden)
        .modifier(ConsoleSidebarListTint())
        .modifier(
            ConsoleAgentListScrollFreeze(
                presentation: listPresentation,
                rowChanges: console.rowChanges,
                mode: .byWorkspace,
                scrollActivity: ui.agentListScrollActivity))
        .task(
            id: ConsoleBranchReadID(
                places: entry.isOnline ? entry.places.filter(\.isOpen).map(\.id) : [],
                generation: console.hostConnectionGenerations[entry.hostID])
        ) {
            guard entry.isOnline else { return }
            await readBranches(of: entry)
        }
        .accessibilityIdentifier("console.workspace.page")
    }

    private func readBranches(of entry: ConsoleWorkspaceEntry) async {
        guard let host = hosts.consoleHosts.first(where: { $0.id == entry.hostID }) else { return }
        let reader = console.sessionFileReader(for: entry.hostID)
        for place in entry.places {
            guard !Task.isCancelled else { return }
            guard let path = place.checkout?.checkoutPath ?? place.directory, !path.isEmpty,
                place.agents.isEmpty || place.checkout == nil || place.branch == nil,
                place.kind != .worktree || place.branch == nil
            else { continue }
            await console.workspaceMemory.readBranch(
                on: host, atCheckoutPath: path, isLinkedWorktree: place.kind == .worktree, using: reader)
        }
    }

    @ViewBuilder
    private func repositoryRows(
        _ place: ConsoleWorkspacePlace, isCollapsed: Bool, isDimmed: Bool, pass: Int,
        qualifiers: [ConsoleAgent.ID: String], saved: [ConsoleAgent.ID: HostReadiness]
    ) -> some View {
        let capabilities = console.capabilities(for: place.id.hostID)
        let checkoutPath = place.checkout?.checkoutPath
        let selection = selectedItem.wrappedValue
        let shown = { (row: ConsoleSelection) in !isCollapsed || (usesSplitColumns && row == selection) }
        let agents = makeAgentRowKeys(
            for: place.agents.filter { shown(.agent($0.id)) }, pass: pass, qualifiers: qualifiers, saved: saved,
            hiding: { ConsoleWorkspaceCard.hiddenTokens(for: $0, checkoutPath: checkoutPath, showsHost: false) }
        ).map { row in
            ConsoleRepositoryAgentKey(
                row: row, isDimmed: isDimmed,
                isRemembered: place.rememberedPaneIDs.contains(row.agent.agent.paneID),
                newAgentOrigin: row.saved == nil && capabilities.startsAgents
                    ? StartAgentStore.LaunchOrigin(beside: row.agent, in: console) : nil)
        }
        let pinned = Set(console.pins.pinnedPaneIDs(for: place.id.hostID))
        let terminals = place.terminals.filter { shown(.terminal($0.id)) }.map { terminal in
            ConsoleRepositoryTerminalKey(
                pass: pass, terminal: terminal, showsTab: place.terminals.count > 1,
                isPinned: pinned.contains(terminal.paneID),
                isSelected: selection == .terminal(terminal.id),
                isDimmed: isDimmed, isRemembered: place.rememberedPaneIDs.contains(terminal.paneID),
                closes: capabilities.closeTab)
        }
        ForEach(agents, id: \.row.agent.id) { @Sendable key in
            KeyedContent(key: key) {
                if key.isRemembered {
                    rememberedRow(isDimmed: key.isDimmed) { repositoryAgentCard(key.row, readsChanges: false) }
                } else {
                    repositoryAgentRow(key)
                }
            }
        }
        ForEach(terminals, id: \.terminal.id) { @Sendable key in
            KeyedContent(key: key) {
                if key.isRemembered {
                    rememberedRow(isDimmed: key.isDimmed) {
                        TerminalRowView(
                            terminal: key.terminal, showsWorkspace: false, showsTab: key.showsTab,
                            isPinned: key.isPinned, tileSide: ConsoleRepositoryMetrics.tileSide)
                            .padding(.vertical, 4)
                    }
                } else {
                    repositoryTerminalRow(key)
                }
            }
        }
    }

    private func rememberedRow<Row: View>(isDimmed: Bool, @ViewBuilder row: () -> Row) -> some View {
        row()
            .frame(maxWidth: .infinity, alignment: .leading)
            .opacity(isDimmed ? 0.45 : 1)
            .modifier(ConsoleRowSelectionContent())
            .modifier(ConsoleRowSelectionBackground(isSelected: false, margin: ConsoleRepositoryMetrics.selectionMargin))
            .selectionDisabled()
            .listRowSeparator(.hidden)
            .listRowInsets(ConsoleRepositoryMetrics.rowInsets)
    }

    private func repositoryAgentRow(_ key: ConsoleRepositoryAgentKey) -> some View {
        let row = key.row
        return agentLink(
            row.agent,
            isSaved: row.saved != nil,
            isPinned: row.isPinned,
            isShownInWindow: row.isShownInWindow,
            renamesTitle: row.renamesTitle,
            offers: row.offers,
            offersHandOff: row.display.offersHandOff,
            renamesExistingTabs: row.display.renamesExistingTabs,
            copyablePaneID: row.display.copyablePaneID,
            closeActionTitle: row.display.closeActionTitle,
            newAgentOrigin: key.newAgentOrigin,
            background: ConsoleRowSelectionBackground(
                isSelected: row.isSelected, margin: ConsoleRepositoryMetrics.selectionMargin)
        ) {
            repositoryAgentCard(row, readsChanges: true)
                .opacity(key.isDimmed ? 0.45 : 1)
        } preview: {
            repositoryAgentCard(row, readsChanges: false)
        }
        .listRowSeparator(.hidden)
        .listRowInsets(ConsoleRepositoryMetrics.rowInsets)
    }

    private func repositoryAgentCard(_ row: ConsoleAgentRowKey, readsChanges: Bool) -> some View {
        AgentCardView(
            agent: row.agent,
            layout: row.layout,
            isPinned: row.isPinned,
            changes: readsChanges ? console.rowChanges.store(for: row.agent) : nil,
            qualifier: row.qualifier,
            saved: row.saved,
            showsHost: false,
            stacksTrailing: showsNarrowPage,
            precomputedPresentation: row.display.presentation)
    }

    private func repositoryTerminalRow(_ key: ConsoleRepositoryTerminalKey) -> some View {
        terminalLink(
            key.terminal, showsWorkspace: false, showsTab: key.showsTab, isPinned: key.isPinned,
            isSelected: key.isSelected, isDimmed: key.isDimmed)
            .listRowInsets(ConsoleRepositoryMetrics.rowInsets)
    }

    func terminalLink(
        _ terminal: ConsoleTerminal, showsWorkspace: Bool, showsTab: Bool, isPinned: Bool,
        isSelected: Bool, isDimmed: Bool
    ) -> some View {
        let row = TerminalRowView(
            terminal: terminal, showsWorkspace: showsWorkspace, showsTab: showsTab, isPinned: isPinned,
            tileSide: ConsoleRepositoryMetrics.tileSide)
        return listLink(.terminal(terminal.id)) {
            row
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .opacity(isDimmed ? 0.45 : 1)
                .modifier(ConsoleRowSelectionContent())
        }
        .modifier(
            ConsoleRowSelectionBackground(
                isSelected: isSelected, margin: ConsoleRepositoryMetrics.selectionMargin))
        .hoverEffect(.highlight)
        .modifier(
            ConsoleRowContextMenu {
                TerminalRowMenu(
                    terminal: terminal, isPinned: isPinned, console: console,
                    actions: ui.terminalRowActions
                ) {}
            } preview: {
                row
            })
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                togglePinAfterSwipe(hostID: terminal.hostID, paneID: terminal.paneID)
            } label: {
                Label(
                    PinMenuCopy.terminal(isPinned: isPinned),
                    systemImage: isPinned ? "pin.slash.fill" : "pin.fill")
            }
            .tint(.orange)
        }
        .modifier(TerminalCloseSwipe(terminal: terminal, console: console, actions: ui.terminalRowActions))
        .listRowSeparator(.hidden)
    }

    private func placeHeader(
        _ place: ConsoleWorkspacePlace, in entry: ConsoleWorkspaceEntry, isFirst: Bool, folds: Bool,
        isCollapsed: Bool
    ) -> some View {
        ConsolePlaceHeader(
            place: place, isFirst: isFirst, folds: folds, isCollapsed: isCollapsed,
            isDimmed: entry.link == .offline,
            onToggle: {
                withAnimation(reduceMotion ? nil : .snappy) {
                    listPresentation.setPlace(place.id, collapsed: !isCollapsed)
                }
            }
        ) {
            switch entry.link {
            case .online:
                newInPlaceMenu(place)
            case .connecting:
                EmptyView()
            case .offline:
                if isFirst { reconnectButton(entry.hostID) }
            }
        }
    }

    private func reconnectButton(_ hostID: Host.ID) -> some View {
        let isRetrying = isRetryingConnection(ofHostContaining: hostID)
        return Button {
            Task { await retryConnection(ofHostContaining: hostID) }
        } label: {
            Text("Reconnect")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color.accentColor)
                .opacity(isRetrying ? 0 : 1)
                .overlay { if isRetrying { ProgressView() } }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(isRetrying)
        .padding(.trailing, 8)
        .accessibilityIdentifier("console.workspace.reconnect")
    }

    @ViewBuilder
    private func newInPlaceMenu(_ place: ConsoleWorkspacePlace) -> some View {
        let capabilities = console.capabilities(for: place.id.hostID)
        let isCreating = ui.terminalRowActions.creating.contains(terminalGroupID(of: place))
        if capabilities.startsAgents || capabilities.startsTerminals {
            Menu {
                if capabilities.startsAgents {
                    Button("New Agent", systemImage: "sparkles") { startAgent(in: place) }
                }
                if capabilities.startsTerminals {
                    Button("New Terminal", systemImage: "terminal") { startTerminal(in: place) }
                }
                if place.kind == .mainCheckout, capabilities.startsAgents, capabilities.createsWorktrees,
                    let directory = place.directory
                {
                    Button("New Worktree…", systemImage: "arrow.triangle.branch") {
                        startAgentRequest = StartAgentRequest(
                            place: StartAgentStore.Place(
                                hostID: place.id.hostID,
                                workspaceID: place.isOpen ? place.id.workspaceID : nil,
                                directory: directory, startsInNewWorktree: true))
                    }
                }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(.secondary)
                    .opacity(isCreating ? 0 : 1)
                    .overlay { if isCreating { ProgressView() } }
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .menuStyle(.button)
            .roundPointerHighlight()
            .disabled(isCreating)
            .accessibilityLabel(Text("New in \(place.spokenTitle)"))
            .accessibilityIdentifier("console.workspace.new")
        }
    }

    private func terminalGroupID(of place: ConsoleWorkspacePlace) -> TerminalWorkspaceGroup.ID {
        .init(hostID: place.id.hostID, workspaceID: place.id.workspaceID)
    }

    private func startAgent(in place: ConsoleWorkspacePlace) {
        guard let directory = place.directory else {
            startAgentRequest = StartAgentRequest()
            return
        }
        startAgentRequest = place.isOpen
            ? StartAgentRequest(
                origin: StartAgentStore.LaunchOrigin(
                    hostID: place.id.hostID, workspaceID: place.id.workspaceID, cwd: directory))
            : StartAgentRequest(
                place: StartAgentStore.Place(
                    hostID: place.id.hostID, workspaceID: nil, directory: directory,
                    startsInNewWorktree: false))
    }

    private func startTerminal(in place: ConsoleWorkspacePlace) {
        guard let directory = place.directory else {
            isStartingTerminal = true
            return
        }
        ui.terminalRowActions.create(
            for: terminalGroupID(of: place), console: console,
            onOpen: { openTerminal($0, from: .agents, bySidebar: true) }
        ) {
            if place.isOpen {
                try await console.createShellTerminal(
                    ShellTerminalCreationRequest(workspaceID: place.id.workspaceID, cwd: directory),
                    on: place.id.hostID)
            } else {
                try await console.createShellWorkspace(
                    NewWorkspaceSpec(directory: directory), tabLabel: nil, on: place.id.hostID)
            }
        }
    }
}

extension ConsoleWorkspacePlace {
    fileprivate var showsPathAsTitle: Bool { kind == .folder && pathText != nil }

    fileprivate var spokenTitle: String {
        showsPathAsTitle ? pathText ?? title.accessibilityLabel : title.accessibilityLabel
    }
}

private struct ConsolePlaceHeader<Accessory: View>: View {
    let place: ConsoleWorkspacePlace
    let isFirst: Bool
    let folds: Bool
    let isCollapsed: Bool
    let isDimmed: Bool
    let onToggle: () -> Void
    @ViewBuilder let accessory: () -> Accessory

    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .headline) private var plainHeight: CGFloat = 48
    @ScaledMetric(relativeTo: .headline) private var pathHeight: CGFloat = 56

    private var showsPath: Bool { place.kind == .mainCheckout && place.pathText != nil }
    private var titleHeight: CGFloat { showsPath ? pathHeight : plainHeight }

    var body: some View {
        VStack(spacing: 0) {
            if !isFirst {
                Rectangle()
                    .fill(Color(uiColor: .separator))
                    .frame(height: 1 / displayScale)
                    .padding(.bottom, 4)
                    .accessibilityHidden(true)
            }
            HStack(alignment: .top, spacing: 0) {
                if folds {
                    Button(action: onToggle) { heading }
                        .buttonStyle(.plain)
                        .hoverEffect(.highlight)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text(verbatim: place.spokenTitle))
                        .accessibilityValue(Text(verbatim: spokenValue))
                        .accessibilityHint(
                            isCollapsed
                                ? Text("Expands this Workspace.") : Text("Collapses this Workspace."))
                        .accessibilityAddTraits(.isHeader)
                } else {
                    heading
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isHeader)
                }
                accessory()
                    .frame(minHeight: titleHeight)
                    .animation(nil, value: isCollapsed)
            }
            .padding(.trailing, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .foregroundStyle(Color.primary)
        .background { ConsoleRepositoryOpaqueFill(isOnPane: true) }
        .textCase(nil)
        .listRowInsets(EdgeInsets())
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 0) {
            titleRow
                .animation(nil, value: isCollapsed)
            if folds {
                summary
                    .padding(.top, showsPath ? -3 : -9)
                    .padding(.leading, 32)
                    .padding(.bottom, 8)
                    .animation(isCollapsed ? .easeOut(duration: 0.16).delay(0.12) : .easeOut(duration: 0.1)) {
                        $0.opacity(isCollapsed ? 1 : 0)
                    }
                    .frame(height: isCollapsed ? nil : 0, alignment: .top)
            }
        }
        .opacity(isDimmed ? 0.45 : 1)
        .padding(.leading, ConsoleRepositoryMetrics.edge + 7)
        .contentShape(Rectangle())
    }

    private var titleRow: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: glyph)
                .font(.system(size: 16))
                .foregroundStyle(.secondary)
                .frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    title
                    if folds {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.tertiary)
                            .animation(reduceMotion ? nil : .snappy) {
                                $0.rotationEffect(.degrees(isCollapsed ? -90 : 0))
                            }
                            .accessibilityHidden(true)
                    }
                }
                if showsPath, let path = place.pathText {
                    Text(verbatim: path)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: titleHeight)
    }

    @ViewBuilder
    private var title: some View {
        if place.showsPathAsTitle, let path = place.pathText {
            Text(verbatim: path)
                .font(.headline)
                .foregroundStyle(Color.primary)
                .lineLimit(1)
                .truncationMode(.middle)
        } else {
            ConsoleCheckoutTitleText(title: place.title, font: .headline, fadesWhilePending: false)
        }
    }

    @ViewBuilder
    private var summary: some View {
        let items = place.statusCounts.items
        if !items.isEmpty {
            ConsoleHostStatusCountPills(items: items, wraps: true)
        } else if let content = [place].contentSummary {
            Text(verbatim: content)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var glyph: String {
        switch place.kind {
        case .mainCheckout, .worktree: ConsoleWorkspaceCardIcon.systemName(for: place.checkout)
        case .folder: ConsoleWorkspaceCardIcon.folder
        }
    }

    private var spokenValue: String {
        let state = isCollapsed ? String(localized: "Collapsed") : String(localized: "Expanded")
        let counts = place.statusCounts.items.map(\.text)
        return ([showsPath ? place.pathText : nil, state, counts.isEmpty ? [place].contentSummary : nil]
            .compactMap { $0 } + counts).joined(separator: ", ")
    }
}
