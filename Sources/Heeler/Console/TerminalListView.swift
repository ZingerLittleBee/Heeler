import SwiftUI
import UIKit
import HeelerExtensionCore
import HeelerCore
import HeelerDomain

/// The Console's Terminals tab (#316): ordinary shell panes as one card per
/// Workspace, either flat By Workspace or nested under collapsible Host
/// sections By Host. Rows share the split view's selection with Agent rows,
/// so a tap opens the Shell Terminal in the detail column.
struct TerminalListView: View {
    let hosts: [Host]
    let console: ConsoleStore
    let presentation: TerminalListPresentationStore
    let filteredHostIDs: Set<Host.ID>
    /// Keeps matching shells only, in either presentation.
    var searchQuery = ""
    @Binding var selection: ConsoleSelection?
    var usesMultiColumnGrid = false
    /// Opens a terminal the list just created.
    let onOpen: (ConsoleTerminal) -> Void
    let onOpenHost: (Host.ID) -> Void
    let onShowHostIssues: () -> Void
    let onNewTerminal: () -> Void
    let onOpenWorkspaceGroup: (ConsoleWorkspaceGroupRequest) -> Void
    var onRetryHostIssues: (() -> Void)? = nil
    var isRetryingHostIssues = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isSidebarColumn) private var isSidebarColumn
    @Environment(\.isSidebarListShown) private var isSidebarListShown
    @Environment(\.defaultMinListRowHeight) private var minRowHeight
    @State private var rowActions = TerminalRowActions()
    @State private var workspaceRename: RenameStore?
    @State private var hiddenSidebarCache = HiddenTerminalListCache()

    private var projection: TerminalListProjection {
        presentation.projection(
            hosts: hosts, console: console,
            workspaceGroups: presentation.mode == .byGroup ? console.workspaceGroups.groups : [])
    }

    var body: some View {
        Group {
            switch presentation.mode {
            case .flat: flat
            case .byWorkspace: byWorkspace(showsGroups: false)
            case .byHost: byHost
            case .byGroup: byWorkspace(showsGroups: true)
            }
        }
        .modifier(TerminalRowActionsPresenter(actions: rowActions, console: console, selection: $selection))
        .sheet(isPresented: isPresented($workspaceRename)) {
            if let workspaceRename {
                RenameSheetView(title: String(localized: "Rename Workspace"), store: workspaceRename)
            }
        }
    }

    @ViewBuilder
    private func byWorkspace(showsGroups: Bool) -> some View {
        let (groups, workspaces, visibleIssues) = resolvedByWorkspace(showsGroups: showsGroups)
        let isEmpty = groups.isEmpty && workspaces.isEmpty
        if isEmpty && visibleIssues.isEmpty {
            emptyState
        } else if isEmpty {
            ConsoleOfflineHostsEmptyView(
                issues: visibleIssues,
                onShowIssues: onShowHostIssues,
                onOpenHost: onOpenHost,
                onRetry: onRetryHostIssues,
                isRetrying: isRetryingHostIssues)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(isSidebarColumn ? .clear : Color(uiColor: .systemGroupedBackground))
        } else if usesMultiColumnGrid {
            byWorkspaceGrid(showsGroups: showsGroups, groups: groups, workspaces: workspaces)
        } else {
            List(selection: $selection) {
                ForEach(groups) { @Sendable group in
                    MainActorContent { groupRows(group, among: groups) }
                }
                ForEach(workspaces) { @Sendable workspace in
                    MainActorContent { workspaceRows(workspace, showsHost: true, nested: false) }
                }
            }
            .listStyle(.plain)
            .environment(\.defaultMinListRowHeight, showsGroups ? 0 : minRowHeight)
            .environment(\.terminalRowSurface, showsGroups ? .page : nil)
            .scrollContentBackground(.hidden)
            .background(isSidebarColumn ? .clear : Color(uiColor: .systemGroupedBackground))
            .modifier(ConsoleSidebarListTint())
            .searchDrawerStartsTucked()
        }
    }

    @ViewBuilder
    private var flat: some View {
        let (shells, visibleIssues) = resolvedFlat()
        if shells.isEmpty && visibleIssues.isEmpty {
            emptyState
        } else if shells.isEmpty {
            ConsoleOfflineHostsEmptyView(
                issues: visibleIssues,
                onShowIssues: onShowHostIssues,
                onOpenHost: onOpenHost,
                onRetry: onRetryHostIssues,
                isRetrying: isRetryingHostIssues)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(isSidebarColumn ? .clear : Color(uiColor: .systemGroupedBackground))
        } else if usesMultiColumnGrid {
            flatGrid(shells: shells)
        } else {
            List(selection: $selection) {
                let keys = makeTerminalRowKeys(
                    shells, showsTab: false, showsWorkspace: true,
                    endsInNewTerminal: false)
                ForEach(keys, id: \.terminal.id) { @Sendable key in
                    KeyedContent(key: key) {
                        terminalRow(
                            key.terminal, isPinned: key.isPinned,
                            showsTab: false, showsWorkspace: true)
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(isSidebarColumn ? .clear : Color(uiColor: .systemGroupedBackground))
            .modifier(ConsoleSidebarListTint())
            .searchDrawerStartsTucked()
        }
    }

    private func flatGrid(shells: [ConsoleTerminal]) -> some View {
        let cardShape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return ScrollView {
            LazyVGrid(
                columns: gridColumns,
                spacing: CGFloat(ConsoleIPadLayoutPolicy.gridRowSpacing)
            ) {
                ForEach(shells) { @Sendable terminal in
                    MainActorContent {
                        let isPinned = console.pins.isPinned(
                            hostID: terminal.hostID, paneID: terminal.paneID)
                        terminalGridRow(
                            terminal, isPinned: isPinned, showsTab: false, showsWorkspace: true)
                            .background(ListCard.fill, in: cardShape)
                            .clipShape(cardShape)
                    }
                }
            }
            .padding(.horizontal, CGFloat(ConsoleIPadLayoutPolicy.gridHorizontalPadding))
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .searchDrawerStartsTucked()
    }

    @ViewBuilder
    private var byHost: some View {
        let (groups, emptyIssues) = resolvedByHost()
        let hasWorkspaces = groups.contains { !$0.workspaces.isEmpty }
        if !hasWorkspaces && emptyIssues.isEmpty {
            emptyState
        } else if !hasWorkspaces {
            ConsoleOfflineHostsEmptyView(
                issues: emptyIssues,
                onShowIssues: onShowHostIssues,
                onOpenHost: onOpenHost,
                onRetry: onRetryHostIssues,
                isRetrying: isRetryingHostIssues)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(isSidebarColumn ? .clear : Color(uiColor: .systemGroupedBackground))
        } else if usesMultiColumnGrid {
            byHostGrid(groups: groups)
        } else {
            // A plain list, as in the Agents tab, so each Host's header pins
            // while its Workspaces scroll under it. Workspaces are rows of the
            // Host's section, drawn as cards by `TerminalCardRow`, while Host
            // connection conditions float in the bottom-trailing corner.
            List(selection: $selection) {
                ForEach(groups) { @Sendable group in
                    MainActorContent {
                        Section {
                            if !isFolded(group) {
                                ForEach(group.workspaces) { @Sendable workspace in
                                    MainActorContent { workspaceRows(workspace) }
                                }
                            }
                        } header: {
                            TerminalHostHeader(group: group) {
                                if group.opensConnectionDetail {
                                    onOpenHost(group.hostID)
                                } else {
                                    toggle(group.hostIDs)
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            // The sidebar's glass, as By Workspace and the Agents list show.
            .background(isSidebarColumn ? .clear : Color(uiColor: .systemGroupedBackground))
            .modifier(ConsoleSidebarListTint())
            .searchDrawerStartsTucked()
        }
    }

    private func resolvedByWorkspace(showsGroups: Bool) -> HiddenTerminalListCache.ByWorkspace {
        if !isSidebarListShown, let cached = hiddenSidebarCache.byWorkspace {
            return cached
        }
        let current = projection
        let (groups, workspaces) = showsGroups
            ? current.groupedWorkspaces(filteredHostIDs: filteredHostIDs, searchQuery: searchQuery)
            : ([], current.workspaces(filteredHostIDs: filteredHostIDs, searchQuery: searchQuery))
        let visibleIssues: [ConsoleHostStatusPresentation] =
            groups.isEmpty && workspaces.isEmpty && searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? current.emptyStateIssues(filteredHostIDs: filteredHostIDs)
            : []
        let result = (groups, workspaces, visibleIssues)
        hiddenSidebarCache.byWorkspace = result
        return result
    }

    private func resolvedFlat() -> (shells: [ConsoleTerminal], visibleIssues: [ConsoleHostStatusPresentation]) {
        if !isSidebarListShown, let cached = hiddenSidebarCache.flat {
            return cached
        }
        let current = projection
        let shells = current.shells(filteredHostIDs: filteredHostIDs, searchQuery: searchQuery)
        let visibleIssues: [ConsoleHostStatusPresentation] =
            shells.isEmpty && searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? current.emptyStateIssues(filteredHostIDs: filteredHostIDs)
            : []
        let result = (shells, visibleIssues)
        hiddenSidebarCache.flat = result
        return result
    }

    private func resolvedByHost() -> (groups: [TerminalHostGroup], emptyIssues: [ConsoleHostStatusPresentation]) {
        if !isSidebarListShown, let cached = hiddenSidebarCache.byHost {
            return cached
        }
        let current = projection
        let groups = current.hostGroups(
            filteredHostIDs: filteredHostIDs, searchQuery: searchQuery)
        let hasWorkspaces = groups.contains { !$0.workspaces.isEmpty }
        let emptyIssues: [ConsoleHostStatusPresentation] =
            !hasWorkspaces && searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? current.emptyStateIssues(filteredHostIDs: filteredHostIDs)
            : []
        let result = (groups, emptyIssues)
        hiddenSidebarCache.byHost = result
        return result
    }

    private func workspaceHeader(
        _ workspace: TerminalWorkspaceGroup,
        showsHost: Bool,
        nested: Bool = false
    ) -> some View {
        HStack(spacing: 4) {
            TerminalWorkspaceHeader(
                workspace: workspace, showsHost: showsHost, isNested: nested, onToggle: { toggle(workspace.id) }
            )
            .contextMenu {
                workspacePinMenuButton(workspace)
                if presentation.mode == .byGroup {
                    ConsoleWorkspaceGroupAssignmentMenu(
                        hostIDs: serverIDs(containing: workspace.hostID),
                        memberIDs: workspace.groupMemberIDs,
                        byLead: groupPlacement(of: workspace),
                        store: console.workspaceGroups,
                        onOpen: onOpenWorkspaceGroup)
                }
            }
            if hosts.first(where: { $0.id == workspace.hostID })?.serverKind == .rex,
                console.capabilities(for: workspace.hostID).renameWorkspace(id: workspace.workspaceID) {
                Button {
                    let pin = console.corePin(on: workspace.hostID)
                    workspaceRename = .workspace(currentLabel: workspace.title) { label in
                        try await console.renameWorkspace(workspace.workspaceID, label: label,
                                                          on: workspace.hostID, keepingTo: pin)
                    }
                } label: {
                    Image(systemName: "pencil")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Rename Workspace")
                .accessibilityValue(workspace.title)
                .accessibilityIdentifier("terminals.renameWorkspace.\(workspace.workspaceID)")
            }
        }
    }

    private func groupPlacement(of workspace: TerminalWorkspaceGroup) -> ConsoleDisplayedGroup? {
        projection.groupedWorkspaces(filteredHostIDs: filteredHostIDs, searchQuery: searchQuery).groups
            .first { group in group.workspaces.contains { $0.id == workspace.id } }
            .map { ConsoleDisplayedGroup(id: $0.id, name: $0.name, isAutomatic: $0.isAutomatic) }
    }

    private func serverIDs(containing hostID: Host.ID) -> [Host.ID] {
        ConsoleHostSectionGroup.grouping(hosts)
            .first { group in group.servers.contains { $0.id == hostID } }?
            .servers.map(\.id) ?? [hostID]
    }

    @ViewBuilder
    private func groupRows(
        _ group: TerminalWorkspaceCustomGroup, among groups: [TerminalWorkspaceCustomGroup]
    ) -> some View {
        groupHeader(group)
            .modifier(TerminalGroupHeaderRow(isCollapsed: group.isCollapsed))
            .contextMenu { groupMenu(group, among: groups) }
            .selectionDisabled()
        if !group.isCollapsed {
            ForEach(group.workspaces) { @Sendable workspace in
                MainActorContent {
                    workspaceRows(workspace, nested: false)
                        .environment(\.terminalRowSurface, .group)
                }
            }
            Color.clear
                .frame(height: TerminalGroupSlice.radius)
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(TerminalGroupSlice(bottom: TerminalGroupSlice.radius))
                .selectionDisabled()
                .accessibilityHidden(true)
        }
    }

    private func groupHeader(_ group: TerminalWorkspaceCustomGroup) -> some View {
        TerminalWorkspaceGroupHeader(group: group, hostName: group.workspaces.first?.hostName) {
            toggleWorkspaceGroup(group)
        }
    }

    @ViewBuilder
    private func groupMenu(
        _ group: TerminalWorkspaceCustomGroup, among groups: [TerminalWorkspaceCustomGroup]
    ) -> some View {
        if !group.isAutomatic {
            ConsoleWorkspaceGroupMenu(
                id: group.id, hostIDs: group.hostIDs,
                shownIDs: groups.filter { $0.hostIDs == group.hostIDs && !$0.isAutomatic }.map(\.id),
                store: console.workspaceGroups, onOpen: onOpenWorkspaceGroup)
        }
    }

    @ViewBuilder
    private func workspaceRows(
        _ workspace: TerminalWorkspaceGroup,
        showsHost: Bool = false,
        nested: Bool = true
    ) -> some View {
        workspaceHeader(workspace, showsHost: showsHost, nested: nested)
        .listRowInsets(
            EdgeInsets(
                top: nested ? 4 : 3,
                leading: nested ? TerminalCardRow.contentInset : TerminalCardRow.margin,
                bottom: nested ? 0 : 3,
                trailing: TerminalCardRow.margin))
        .listRowSeparator(.hidden)
        .modifier(TerminalSectionHeaderRow())
        .selectionDisabled()
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                toggleWorkspacePinAfterSwipe(workspace)
            } label: {
                Label(
                    PinMenuCopy.workspace(isPinned: workspace.isPinned),
                    systemImage: workspace.isPinned ? "pin.slash.fill" : "pin.fill")
            }
            .tint(.orange)
        }
        if !workspace.isCollapsed {
            let terminals = workspace.terminals
            // Where the Host cannot start a terminal now, its last shell
            // closes the card.
            let endsInNewTerminal = console.capabilities(for: workspace.id.hostID).startsTerminals
            let keys = makeTerminalRowKeys(
                terminals, in: workspace, showsTab: terminals.count > 1,
                endsInNewTerminal: endsInNewTerminal)
            ForEach(keys, id: \.terminal.id) { @Sendable key in
                KeyedContent(key: key) {
                    terminalRow(
                        key.terminal, in: workspace, isPinned: key.isPinned,
                        showsTab: key.showsTab, liftsCard: true)
                        .modifier(
                            TerminalCardRow(
                                isFirst: key.isFirst, isLast: key.isLast,
                                isSelected: key.isSelected))
                }
            }
            if endsInNewTerminal {
                let edges = TerminalCardEdges.newTerminal(afterShells: terminals.count)
                newTerminalRow(workspace)
                    .modifier(TerminalCardRow(isFirst: edges.isFirst, isLast: edges.isLast))
            }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            ContentUnavailableView.search(text: query)
        } else {
            noTerminals
        }
    }

    private var noTerminals: some View {
        ContentUnavailableView {
            Label("No Terminals", systemImage: "terminal")
        } description: {
            Text("Shell panes on your Hosts appear here, grouped by Workspace.")
        } actions: {
            if !hosts.offeringNewItem(
                listsTerminals: true, capabilities: { console.capabilities(for: $0.id) }
            ).isEmpty {
                EmptyStateActions {
                    EmptyStateButton("New Terminal", prominence: .primary, action: onNewTerminal)
                }
            }
        }
    }

    private func makeTerminalRowKeys(
        _ terminals: [ConsoleTerminal], in workspace: TerminalWorkspaceGroup? = nil,
        showsTab: Bool, showsWorkspace: Bool = false,
        endsInNewTerminal: Bool
    ) -> [TerminalRowKey] {
        var capabilitiesByHost: [Host.ID: HostCapabilities] = [:]
        return terminals.enumerated().map { index, terminal in
            let capabilities = capabilitiesByHost[terminal.hostID] ?? {
                let resolved = console.capabilities(for: terminal.hostID)
                capabilitiesByHost[terminal.hostID] = resolved
                return resolved
            }()
            let edges = TerminalCardEdges.shell(
                at: index, of: terminals.count, endsInNewTerminal: endsInNewTerminal)
            let rowPresentation = TerminalRowPresentation(
                terminal: terminal, showsWorkspace: showsWorkspace, showsTab: showsTab)
            let isPinned = workspace?.pinnedPaneIDs.contains(terminal.paneID)
                ?? console.pins.isPinned(hostID: terminal.hostID, paneID: terminal.paneID)
            return TerminalRowKey(
                terminal: terminal,
                workspaceID: terminal.workspaceID,
                title: rowPresentation.title,
                subtitle: rowPresentation.subtitle,
                displayCwd: terminal.displayCwd,
                displayTabTitle: terminal.displayTabTitle,
                workspaceLabel: terminal.workspaceLabel,
                hostName: terminal.hostName,
                cwd: terminal.cwd,
                isRestarting: terminal.isRestarting,
                runningCommand: terminal.runningCommand,
                showsTab: showsTab,
                isFirst: edges.isFirst,
                isLast: edges.isLast,
                isSelected: isShownSelected(terminal),
                isSidebarColumn: isSidebarColumn,
                capabilities: capabilities,
                closeActionTitle: TerminalRowActions.closeScope(for: terminal, in: console).actionTitle,
                isPinned: isPinned,
                isWorkspacePinned: workspace?.isPinned ?? false)
        }
    }

    private func isFolded(_ group: TerminalHostGroup) -> Bool {
        group.isCollapsed || group.opensConnectionDetail
    }

    /// The card row on stage beside the sidebar; see `ConsoleRowSelection`.
    private func isShownSelected(_ terminal: ConsoleTerminal) -> Bool {
        isSidebarColumn && selection == .terminal(terminal.id)
    }

    /// `liftsCard`: a By Host row, whose card is a slice drawn inside a
    /// wider plain-list cell, lifts that card, not the whole cell.
    private func terminalRow(
        _ terminal: ConsoleTerminal, in workspace: TerminalWorkspaceGroup? = nil, isPinned: Bool,
        showsTab: Bool, showsWorkspace: Bool = false, liftsCard: Bool = false
    ) -> some View {
        terminalRowContent(terminal, isPinned: isPinned, showsTab: showsTab, showsWorkspace: showsWorkspace)
        .hoverEffect(.highlight)
        .modifier(
            ConsoleRowContextMenu(liftsCard: liftsCard) {
                terminalContextMenuItems(terminal, in: workspace, isPinned: isPinned)
            } preview: {
                TerminalRowView(
                    terminal: terminal, showsWorkspace: showsWorkspace,
                    showsTab: showsTab, isPinned: isPinned)
            })
        .modifier(TerminalCloseSwipe(terminal: terminal, console: console, actions: rowActions))
    }

    private var gridColumns: [GridItem] {
        [GridItem(
            .adaptive(minimum: CGFloat(ConsoleIPadLayoutPolicy.gridMinimumCardWidth)),
            spacing: CGFloat(ConsoleIPadLayoutPolicy.gridColumnSpacing),
            alignment: .top)]
    }

    private func byWorkspaceGrid(
        showsGroups: Bool, groups: [TerminalWorkspaceCustomGroup], workspaces: [TerminalWorkspaceGroup]
    ) -> some View {
        ScrollView {
            Group {
                if showsGroups {
                    LazyVStack(alignment: .leading, spacing: 20) {
                        ForEach(groups) { @Sendable group in
                            MainActorContent { groupGrid(group, among: groups) }
                        }
                        terminalCardGrid(workspaces, showsHost: true)
                    }
                } else {
                    terminalCardGrid(workspaces, showsHost: true)
                }
            }
            .padding(.horizontal, CGFloat(ConsoleIPadLayoutPolicy.gridHorizontalPadding))
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .searchDrawerStartsTucked()
    }

    private func byHostGrid(groups: [TerminalHostGroup]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                ForEach(groups) { @Sendable group in
                    MainActorContent {
                        VStack(alignment: .leading, spacing: 10) {
                            TerminalHostHeader(group: group) {
                                if group.opensConnectionDetail {
                                    onOpenHost(group.hostID)
                                } else {
                                    toggle(group.hostIDs)
                                }
                            }
                            if !isFolded(group) {
                                terminalCardGrid(group.workspaces, showsHost: false)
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
        .searchDrawerStartsTucked()
    }

    private func groupGrid(
        _ group: TerminalWorkspaceCustomGroup, among groups: [TerminalWorkspaceCustomGroup]
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            groupHeader(group)
                .contextMenu { groupMenu(group, among: groups) }
            if !group.isCollapsed {
                terminalCardGrid(group.workspaces, showsHost: false)
            }
        }
        .padding(12)
        .background(
            TerminalGroupSlice.fill,
            in: RoundedRectangle(cornerRadius: TerminalGroupSlice.radius, style: .continuous))
    }

    private func terminalCardGrid(_ workspaces: [TerminalWorkspaceGroup], showsHost: Bool) -> some View {
        LazyVGrid(
            columns: gridColumns,
            spacing: CGFloat(ConsoleIPadLayoutPolicy.gridRowSpacing)
        ) {
            ForEach(workspaces) { @Sendable workspace in
                MainActorContent {
                    terminalWorkspaceGridCard(workspace, showsHost: showsHost)
                }
            }
        }
    }

    private func terminalWorkspaceGridCard(
        _ workspace: TerminalWorkspaceGroup,
        showsHost: Bool
    ) -> some View {
        let terminals = workspace.terminals
        let endsInNewTerminal = console.capabilities(for: workspace.id.hostID).startsTerminals
        let keys = makeTerminalRowKeys(
            terminals, in: workspace, showsTab: terminals.count > 1,
            endsInNewTerminal: endsInNewTerminal)
        let cardShape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            workspaceHeader(workspace, showsHost: showsHost, nested: false)
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
            if !workspace.isCollapsed {
                Divider()
                ForEach(keys, id: \.terminal.id) { @Sendable key in
                    KeyedContent(key: key) {
                        VStack(spacing: 0) {
                            if !key.isFirst {
                                Divider()
                                    .padding(.leading, 58)
                            }
                            terminalGridRow(
                                key.terminal, in: workspace, isPinned: key.isPinned,
                                showsTab: key.showsTab)
                        }
                    }
                }
                if endsInNewTerminal {
                    Divider()
                        .padding(.leading, 58)
                    newTerminalGridRow(workspace)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ListCard.fill, in: cardShape)
        .clipShape(cardShape)
    }

    private func terminalGridRow(
        _ terminal: ConsoleTerminal, in workspace: TerminalWorkspaceGroup? = nil, isPinned: Bool,
        showsTab: Bool, showsWorkspace: Bool = false
    ) -> some View {
        Button {
            selection = .terminal(terminal.id)
        } label: {
            TerminalRowView(
                terminal: terminal, showsWorkspace: showsWorkspace,
                showsTab: showsTab, isPinned: isPinned)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .contextMenu {
            terminalContextMenuItems(terminal, in: workspace, isPinned: isPinned)
        }
    }

    private func terminalContextMenuItems(
        _ terminal: ConsoleTerminal, in workspace: TerminalWorkspaceGroup?, isPinned: Bool
    ) -> some View {
        TerminalRowMenu(terminal: terminal, isPinned: isPinned, console: console, actions: rowActions) {
            if let workspace {
                workspacePinMenuButton(workspace)
            }
        }
    }

    private func terminalRowContent(
        _ terminal: ConsoleTerminal, isPinned: Bool, showsTab: Bool, showsWorkspace: Bool
    ) -> some View {
        NavigationLink(value: ConsoleSelection.terminal(terminal.id)) {
            TerminalRowView(
                terminal: terminal, showsWorkspace: showsWorkspace,
                showsTab: showsTab, isPinned: isPinned)
                // Across the row, as an Agent's card is: the context menu
                // lifts a card as wide as the row it measures.
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(ConsoleRowSelectionContent())
        }
    }

    private func newTerminalGridRow(_ workspace: TerminalWorkspaceGroup) -> some View {
        Button {
            if let directory = workspace.directory {
                create(in: workspace, cwd: directory)
            } else {
                onNewTerminal()
            }
        } label: {
            newTerminalRowLabel(workspace)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .disabled(rowActions.creating.contains(workspace.id))
        .hoverEffect(.highlight)
    }

    private func newTerminalRow(_ workspace: TerminalWorkspaceGroup) -> some View {
        Button {
            if let directory = workspace.directory {
                create(in: workspace, cwd: directory)
            } else {
                onNewTerminal()
            }
        } label: {
            newTerminalRowLabel(workspace)
        }
        .foregroundStyle(.secondary)
        .disabled(rowActions.creating.contains(workspace.id))
        .hoverEffect(.highlight)
    }

    private func newTerminalRowLabel(_ workspace: TerminalWorkspaceGroup) -> some View {
        // A quiet secondary action: the card's shells stay the focus.
        // The plus keeps the tile column so the label lines up with
        // the rows' titles.
        HStack(spacing: 12) {
            Image(systemName: "plus")
                .font(.system(size: 15, weight: .medium))
                .frame(width: 30)
                .accessibilityHidden(true)
            Text("New Terminal")
                .font(.subheadline)
            Spacer(minLength: 0)
            if rowActions.creating.contains(workspace.id) {
                ProgressView()
            }
        }
    }

    /// A search opens every card and Host holding a match, so a toggle
    /// then would change nothing on screen, only what the list comes back
    /// to once the search ends.
    private var isSearching: Bool {
        !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func toggle(_ id: TerminalWorkspaceGroup.ID) {
        guard !isSearching else { return }
        withAnimation(reduceMotion ? nil : .snappy) { presentation.toggleCollapsed(id) }
    }

    /// Folds or unfolds a Host, given its Servers' records.
    private func toggle(_ hostIDs: [Host.ID]) {
        guard !isSearching else { return }
        withAnimation(reduceMotion ? nil : .snappy) { presentation.toggleCollapsed(hostIDs) }
    }

    private func workspacePinMenuButton(_ workspace: TerminalWorkspaceGroup) -> some View {
        Button(
            PinMenuCopy.workspace(isPinned: workspace.isPinned),
            systemImage: PinMenuCopy.symbol(isPinned: workspace.isPinned)
        ) {
            toggleWorkspacePin(workspace)
        }
    }

    private func toggleWorkspacePin(_ workspace: TerminalWorkspaceGroup) {
        withAnimation(reduceMotion ? nil : .snappy) {
            console.toggleWorkspacePin(
                hostID: workspace.hostID,
                primaryKey: workspace.primaryPinKey,
                aliasKeys: workspace.aliasPinKeys)
        }
    }

    private func toggleWorkspacePinAfterSwipe(_ workspace: TerminalWorkspaceGroup) {
        Task {
            try? await Task.sleep(for: .milliseconds(1000))
            toggleWorkspacePin(workspace)
        }
    }

    private func toggleWorkspaceGroup(_ group: TerminalWorkspaceCustomGroup) {
        guard !isSearching else { return }
        withAnimation(reduceMotion ? nil : .snappy) {
            presentation.toggleCollapsedWorkspaceGroup(group.id, isAutomatic: group.isAutomatic)
        }
    }

    private func create(in workspace: TerminalWorkspaceGroup, cwd: String) {
        rowActions.create(for: workspace.id, console: console, onOpen: onOpen) {
            try await console.createShellTerminal(
                ShellTerminalCreationRequest(workspaceID: workspace.workspaceID, cwd: cwd),
                on: workspace.hostID)
        }
    }

    private func isPresented<Value>(_ value: Binding<Value?>) -> Binding<Bool> {
        Binding(
            get: { value.wrappedValue != nil },
            set: { if !$0 { value.wrappedValue = nil } })
    }
}

/// One shell row: its named Tab or terminal title in the terminal's own
/// monospaced face over its current directory (see `TerminalRowPresentation`).
struct TerminalRowView: View {
    let terminal: ConsoleTerminal
    /// Search results mix Workspaces, so each row names its own.
    var showsWorkspace = false
    /// Set when the row shares its card with other shells.
    var showsTab = false
    var isPinned = false
    var tileSide: CGFloat = 30

    private var presentation: TerminalRowPresentation {
        TerminalRowPresentation(
            terminal: terminal, showsWorkspace: showsWorkspace, showsTab: showsTab)
    }

    var body: some View {
        let presentation = presentation
        HStack(spacing: 12) {
            TerminalTile(
                systemImage: terminal.isRestarting ? "arrow.clockwise" : "terminal", tint: .secondary,
                side: tileSide)
            VStack(alignment: .leading, spacing: 2) {
                if let command = terminal.runningCommand {
                    HStack(spacing: 8) {
                        titleLine(presentation.title)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        CappedWidth(maxWidth: 140) {
                            TerminalRunningBadge(text: command)
                        }
                        .layoutPriority(1)
                    }
                } else {
                    titleLine(presentation.title)
                }
                Text(presentation.subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(presentation.title)
        .accessibilityValue(
            isPinned ? "\(String(localized: "Pinned")), \(spokenValue)" : spokenValue)
    }

    private func titleLine(_ text: String) -> some View {
        HStack(spacing: 6) {
            title(text)
            if isPinned {
                Image(systemName: "pin.fill")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .layoutPriority(1)
            }
        }
    }

    private func title(_ text: String) -> some View {
        SearchHighlightedText(text: text)
            .font(.subheadline.monospaced().weight(.medium))
            .lineLimit(1)
    }

    /// The path and Tab, after "Restarting" while the shell restarts.
    private var spokenValue: String {
        let path = terminal.displayCwd.isEmpty ? String(localized: "Path unavailable") : terminal.displayCwd
        let tab = terminal.displayTabTitle
        if terminal.isRestarting {
            return String(localized: "Restarting, \(path), \(tab)")
        }
        if let command = terminal.runningCommand {
            return String(
                localized: "Running \(command), \(path), \(tab)",
                comment: "VoiceOver value of a Terminal row running a command. The first %@ is the command, the second its path, the third its tab.")
        }
        return "\(path), \(tab)"
    }
}

struct TerminalRunningBadge: View {
    let text: String
    var isCommand = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var ink: Color { Color(uiColor: AgentStatus.working.inkUIColor) }

    var body: some View {
        HStack(spacing: 4) {
            Group {
                if reduceMotion {
                    Circle().fill(Color(uiColor: AgentStatus.working.markUIColor)).frame(width: 6, height: 6)
                } else {
                    AgentWorkingArc(lineWidth: 1.5)
                }
            }
            .frame(width: 10, height: 10)
            Text(text)
                .font(isCommand ? .caption2.monospaced().weight(.medium) : .caption2.weight(.semibold))
                .lineLimit(1)
        }
        .padding(.leading, 5)
        .padding(.trailing, 7)
        .padding(.vertical, 2)
        .foregroundStyle(ink)
        .background(Color(uiColor: AgentStatus.working.tintUIColor).opacity(0.15), in: Capsule())
        .accessibilityHidden(true)
    }
}


private struct CappedWidth: Layout {
    let maxWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        return subview.sizeThatFits(capped(proposal))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }

    private func capped(_ proposal: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(width: min(proposal.width ?? maxWidth, maxWidth), height: proposal.height)
    }
}

struct TerminalTile: View {
    let systemImage: String
    let tint: Color
    var side: CGFloat = 30

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: side, height: side)
            .background(
                tint == .secondary ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(tint.opacity(0.16)),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// The card color of the Terminals and Hosts lists.
enum ListCard {
    /// Grouped cards, toned down in light mode: full white glares against
    /// the grouped background there. Dark mode keeps the system card.
    static let fill = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? .secondarySystemGroupedBackground
                : UIColor.white.withAlphaComponent(0.65)
        })

    /// The sidebar wears the terminal's theme beside a detail, so its cards
    /// are a veil over it rather than a colour of their own.
    static func fill(inSidebar: Bool) -> Color {
        inSidebar ? ThemeVeil.card : fill
    }
}

/// One row of a By Host Workspace card. The plain list that lets Host
/// headers pin has no cards of its own, so each row draws its slice: the
/// first rounds the top, the last the bottom, and the rest a separator.
private struct TerminalCardRow: ViewModifier {
    /// From the screen edge to the card, as the Host header's inset.
    static let margin: CGFloat = 16
    private static let padding: CGFloat = 16
    /// From the screen edge to a row's content.
    static let contentInset = margin + padding
    private static let radius: CGFloat = 20
    /// From the card's edge to a row's title, past the 30-point tile.
    private static let separatorInset: CGFloat = 16 + 30 + 12

    let isFirst: Bool
    let isLast: Bool
    var isSelected = false
    @Environment(\.displayScale) private var displayScale
    @Environment(\.isSidebarColumn) private var isSidebarColumn
    @Environment(\.terminalRowSurface) private var surface

    func body(content: Content) -> some View {
        let top = isFirst ? Self.radius : 0
        let bottom = isLast ? Self.radius : 0
        let slice = UnevenRoundedRectangle(
            topLeadingRadius: top, bottomLeadingRadius: bottom,
            bottomTrailingRadius: bottom, topTrailingRadius: top,
            style: .continuous)
        content
            .listRowInsets(
                EdgeInsets(
                    top: 12, leading: Self.contentInset, bottom: 12,
                    trailing: Self.contentInset))
            .listRowSeparator(.hidden)
            .listRowBackground(
                slice
                .fill(ListCard.fill(inSidebar: isSidebarColumn))
                .background { if isSidebarColumn { ListRowFocusHalo(shape: slice) } }
                .overlay {
                    if isSelected { slice.fill(ConsoleRowSelection.fill) }
                }
                .overlay(alignment: .bottom) {
                    if !isLast {
                        Rectangle()
                            .fill(Color(uiColor: .separator))
                            .frame(height: 1 / displayScale)
                            .padding(.leading, Self.separatorInset)
                            .padding(.trailing, Self.padding)
                    }
                }
                .padding(.horizontal, Self.margin)
                .background { TerminalRowBackdrop(surface: surface) })
    }
}

private enum TerminalRowSurface {
    case page, group
}

extension EnvironmentValues {
    @Entry fileprivate var terminalRowSurface: TerminalRowSurface?
}

private struct TerminalPageFill: View {
    @Environment(\.isSidebarColumn) private var isSidebarColumn
    @Environment(\.themeColors) private var themeColors

    var body: some View {
        isSidebarColumn ? themeColors.raised : Color(uiColor: .systemGroupedBackground)
    }
}

private struct TerminalGroupSlice: View {
    static let fill = Color(uiColor: .tertiarySystemFill)
    static let radius: CGFloat = 22
    static let gap: CGFloat = 8
    static let margin: CGFloat = 8

    var top: CGFloat = 0
    var bottom: CGFloat = 0

    var body: some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: top, bottomLeadingRadius: bottom,
            bottomTrailingRadius: bottom, topTrailingRadius: top,
            style: .continuous)
        TerminalPageFill()
            .overlay(Self.fill)
            .clipShape(shape)
            .padding(.horizontal, Self.margin)
    }
}

private struct TerminalGroupHeaderShape: Shape {
    func path(in rect: CGRect) -> Path {
        RoundedRectangle(cornerRadius: TerminalGroupSlice.radius, style: .continuous).path(
            in: CGRect(
                x: rect.minX + TerminalGroupSlice.margin, y: rect.minY + TerminalGroupSlice.gap,
                width: rect.width - TerminalGroupSlice.margin * 2, height: rect.height - TerminalGroupSlice.gap))
    }
}

private struct TerminalGroupHeaderRow: ViewModifier {
    let isCollapsed: Bool

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, TerminalCardRow.margin)
            .background {
                TerminalGroupSlice(
                    top: TerminalGroupSlice.radius, bottom: isCollapsed ? TerminalGroupSlice.radius : 0)
            }
            .padding(.top, TerminalGroupSlice.gap)
            .contentShape(.contextMenuPreview, TerminalGroupHeaderShape())
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}

private struct TerminalRowBackdrop: View {
    let surface: TerminalRowSurface?

    var body: some View {
        switch surface {
        case .group: TerminalGroupSlice()
        case .page: TerminalPageFill()
        case nil: Color.clear
        }
    }
}

private struct TerminalSectionHeaderRow: ViewModifier {
    @Environment(\.terminalRowSurface) private var surface

    func body(content: Content) -> some View {
        content.listRowBackground(TerminalRowBackdrop(surface: surface))
    }
}

private struct TerminalWorkspaceGroupHeader: View {
    let group: TerminalWorkspaceCustomGroup
    let hostName: String?
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 8) {
                Image(systemName: group.isAutomatic ? "link" : "folder.fill")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(verbatim: group.name)
                    .font(.headline)
                    .foregroundStyle(Color.primary)
                    .layoutPriority(1)
                if let hostName {
                    Text(verbatim: hostName)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                if group.isCollapsed {
                    Text(verbatim: String(group.terminalCount))
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                    if group.runningCount > 0 {
                        TerminalRunningBadge(
                            text: TerminalRunningCount.text(group.runningCount), isCommand: false
                        )
                        .fixedSize()
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.secondary)
                    .rotationEffect(.degrees(group.isCollapsed ? 0 : 90))
                    .frame(width: 12)
            }
            .lineLimit(1)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: [group.name, hostName].compactMap { $0 }.joined(separator: ", ")))
        .accessibilityValue(
            [group.accessibilityValue, group.isAutomatic ? String(localized: "Automatic group") : nil]
                .compactMap { $0 }.joined(separator: ", ")
        )
        .accessibilityHint(
            group.isCollapsed
                ? String(localized: "Expands this Workspace Group.")
                : String(localized: "Collapses this Workspace Group."))
        .accessibilityAddTraits(.isHeader)
        .textCase(nil)
    }
}

/// A Workspace card's header: name, a quiet Host, and the chevron that
/// collapses the card. New Terminal lives in the card itself.
private struct TerminalWorkspaceHeader: View {
    let workspace: TerminalWorkspaceGroup
    let showsHost: Bool
    /// Under a Host header, a level below it: a quieter title, so the two
    /// headers never read as peers.
    var isNested = false
    let onToggle: () -> Void

    private var detail: String? {
        var parts: [String] = []
        if showsHost { parts.append(workspace.hostName) }
        if workspace.isCollapsed { parts.append(String(workspace.terminals.count)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        // Collapsing is the header's frequent action, so the whole row
        // toggles and the chevron takes the trailing, thumb-side slot.
        Button(action: onToggle) {
            HStack(spacing: 6) {
                Text(workspace.title)
                    .font(.subheadline.weight(isNested ? .medium : .semibold))
                    .foregroundStyle(isNested ? Color.secondary : Color.primary)
                if workspace.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .layoutPriority(1)
                        .accessibilityHidden(true)
                }
                if let detail {
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(Color(uiColor: .tertiaryLabel))
                }
                if workspace.isCollapsed, workspace.runningCount > 0 {
                    TerminalRunningBadge(text: TerminalRunningCount.text(workspace.runningCount), isCommand: false)
                        .fixedSize()
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.secondary)
                    .rotationEffect(.degrees(workspace.isCollapsed ? 0 : 90))
                    // The Host header's chevron width, so both line up; the
                    // whole row is the tap target.
                    .frame(width: 12)
            }
            .lineLimit(1)
            // The whole 44-point band toggles, not just the label's line.
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            showsHost ? "\(workspace.title), \(workspace.hostName)" : workspace.title)
        .accessibilityValue(workspace.headerAccessibilityValue)
        .accessibilityHint(
            workspace.isCollapsed ? "Expands this Workspace." : "Collapses this Workspace.")
        .accessibilityAddTraits(.isHeader)
        .textCase(nil)
    }
}

/// By Host section header, styled as `ConsoleHostSectionHeaderView` so the
/// Agents and Terminals tabs show a Host the same way. Hierarchical styles,
/// not fixed colors, so both take the section header's tint.
private struct TerminalHostHeader: View {
    let group: TerminalHostGroup
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 8) {
                HostStatusGlyph(tone: group.readiness.tone, icon: group.icon)
                Text(group.hostName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(group.readiness.nameEmphasis.color)
                    .lineLimit(1)
                if group.readiness.tone != .connected {
                    Text(group.readiness.text)
                        .font(.footnote)
                        .foregroundStyle(group.readiness.tone.tint)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if group.isCollapsed, group.terminalCount > 0 {
                    Text(TerminalCount.text(group.terminalCount))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(.fill.tertiary, in: Capsule())
                    if group.runningCount > 0 {
                        TerminalRunningBadge(text: TerminalRunningCount.text(group.runningCount), isCommand: false)
                            .fixedSize()
                    }
                }
                // The Workspace chevrons' weight and ink, as the Agents
                // tab's Host header draws it.
                Image(systemName: isFolded ? "chevron.right" : "chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.secondary)
                    .frame(width: 12, alignment: .center)
            }
            .contentShape(Rectangle())
            .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .textCase(nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(group.hostName), \(group.readiness.text)")
        .accessibilityValue(hostAccessibilityValue)
        .accessibilityHint(
            group.opensConnectionDetail
                ? String(localized: "Shows why this Host can't connect.")
                : group.isCollapsed ? String(localized: "Expands this Host.") : String(localized: "Collapses this Host."))
        .accessibilityAddTraits(.isHeader)
    }

    /// A failing Host never expands; its chevron points at the sheet.
    private var isFolded: Bool { group.isCollapsed || group.opensConnectionDetail }

    private var hostAccessibilityValue: String {
        if group.opensConnectionDetail { return "" }
        guard group.isCollapsed else { return String(localized: "Expanded") }
        guard group.runningCount > 0 else { return String(localized: "Collapsed") }
        return [String(localized: "Collapsed"), TerminalRunningCount.text(group.runningCount)].joined(separator: ", ")
    }
}

@MainActor
private final class HiddenTerminalListCache {
    var flat: (shells: [ConsoleTerminal], visibleIssues: [ConsoleHostStatusPresentation])?
    typealias ByWorkspace = (
        groups: [TerminalWorkspaceCustomGroup], workspaces: [TerminalWorkspaceGroup],
        visibleIssues: [ConsoleHostStatusPresentation]
    )
    var byWorkspace: ByWorkspace?
    var byHost: (groups: [TerminalHostGroup], emptyIssues: [ConsoleHostStatusPresentation])?
}

private struct TerminalRowKey: Equatable, Sendable {
    let terminal: ConsoleTerminal
    let workspaceID: String
    let title: String
    let subtitle: String
    let displayCwd: String
    let displayTabTitle: String
    let workspaceLabel: String?
    let hostName: String
    let cwd: String?
    let isRestarting: Bool
    let runningCommand: String?
    let showsTab: Bool
    let isFirst: Bool
    let isLast: Bool
    let isSelected: Bool
    let isSidebarColumn: Bool
    let capabilities: HostCapabilities
    let closeActionTitle: String
    let isPinned: Bool
    let isWorkspacePinned: Bool

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.terminal.id == rhs.terminal.id
            && lhs.workspaceID == rhs.workspaceID
            && lhs.title == rhs.title
            && lhs.subtitle == rhs.subtitle
            && lhs.displayCwd == rhs.displayCwd
            && lhs.displayTabTitle == rhs.displayTabTitle
            && lhs.workspaceLabel == rhs.workspaceLabel
            && lhs.hostName == rhs.hostName
            && lhs.cwd == rhs.cwd
            && lhs.isRestarting == rhs.isRestarting
            && lhs.runningCommand == rhs.runningCommand
            && lhs.showsTab == rhs.showsTab
            && lhs.isFirst == rhs.isFirst
            && lhs.isLast == rhs.isLast
            && lhs.isSelected == rhs.isSelected
            && lhs.isSidebarColumn == rhs.isSidebarColumn
            && lhs.capabilities == rhs.capabilities
            && lhs.closeActionTitle == rhs.closeActionTitle
            && lhs.isPinned == rhs.isPinned
            && lhs.isWorkspacePinned == rhs.isWorkspacePinned
    }
}
