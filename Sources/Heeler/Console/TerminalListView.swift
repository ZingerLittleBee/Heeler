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
    var workspaceGroups: ConsoleWorkspaceGroupStore? = nil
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
    var onRetryHostIssues: (() -> Void)? = nil
    var isRetryingHostIssues = false
    var onOpenWorkspaceGroups: ((ConsoleWorkspaceGroupsSheetRequest) -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isSidebarColumn) private var isSidebarColumn
    @Environment(\.isSidebarListShown) private var isSidebarListShown
    @State private var creating: Set<TerminalWorkspaceGroup.ID> = []
    @State private var createFailure: String?
    @State private var workspaceRename: RenameStore?
    @State private var pendingClose: ConsoleTerminal?
    @State private var tabRename: TabRenameRequest?
    @State private var movePaneRequest: MovePaneRequest?
    @State private var closeFailure: String?
    @State private var hiddenSidebarCache = HiddenTerminalListCache()

    private func capabilities(of terminal: ConsoleTerminal) -> HostCapabilities {
        console.capabilities(for: terminal.hostID)
    }

    private var projection: TerminalListProjection {
        presentation.projection(hosts: hosts, console: console, workspaceGroups: workspaceGroups)
    }

    var body: some View {
        Group {
            switch presentation.mode {
            case .flat: flat
            case .byWorkspace: byWorkspace
            case .byHost: byHost
            }
        }
        .modifier(TabRenameSheetPresenter(request: $tabRename, console: console))
        .modifier(
            MovePaneSheetPresenter(request: $movePaneRequest, console: console) { request, paneID in
                // The Terminal beside the list has a new id in its new
                // Workspace; the one it left would read as closed.
                let left = ConsoleTerminal.ID(hostID: request.hostID, paneID: request.paneID)
                if paneID != request.paneID, selection == .terminal(left) { selection = nil }
            })
        .sheet(isPresented: isPresented($workspaceRename)) {
            if let workspaceRename {
                RenameSheetView(title: String(localized: "Rename Workspace"), store: workspaceRename)
            }
        }
        .alert(pendingCloseScope.confirmationTitle, isPresented: isPresented($pendingClose)) {
            Button(pendingCloseScope.actionTitle, role: .destructive) {
                confirmClose()
            }
            Button("Cancel", role: .cancel) { pendingClose = nil }
        } message: {
            Text(pendingClose.map(closeMessage(for:)) ?? "")
        }
        .alert("Couldn't Close Terminal", isPresented: isPresented($closeFailure)) {
            Button("OK", role: .cancel) { closeFailure = nil }
        } message: {
            Text(closeFailure ?? "")
        }
        .alert("Couldn't Open Terminal", isPresented: isPresented($createFailure)) {
            Button("OK", role: .cancel) { createFailure = nil }
        } message: {
            Text(createFailure ?? "")
        }
    }

    @ViewBuilder
    private var byWorkspace: some View {
        let (workspaces, visibleIssues) = resolvedByWorkspace()
        if workspaces.isEmpty && visibleIssues.isEmpty {
            emptyState
        } else if workspaces.isEmpty {
            ConsoleOfflineHostsEmptyView(
                issues: visibleIssues,
                onShowIssues: onShowHostIssues,
                onOpenHost: onOpenHost,
                onRetry: onRetryHostIssues,
                isRetrying: isRetryingHostIssues)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(isSidebarColumn ? .clear : Color(uiColor: .systemGroupedBackground))
        } else if usesMultiColumnGrid {
            byWorkspaceGrid(workspaces: workspaces)
        } else {
            List(selection: $selection) {
                ForEach(workspaces) { @Sendable workspace in
                    MainActorContent { workspaceRows(workspace, showsHost: true, nested: false) }
                }
            }
            .listStyle(.plain)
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
                    liftsCard: false, endsInNewTerminal: false)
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
                                ForEach(group.workspaceGroups) { @Sendable customGroup in
                                    MainActorContent {
                                        ConsoleWorkspaceGroupHeaderView(
                                            name: customGroup.name,
                                            isCollapsed: customGroup.isCollapsed,
                                            countText: String(customGroup.terminalCount),
                                            runningBadgeText: customGroup.isCollapsed && customGroup.runningCount > 0
                                                ? TerminalRunningCount.text(customGroup.runningCount) : nil,
                                            accessibilityValue: customGroup.accessibilityValue
                                        ) {
                                            toggleWorkspaceGroup(customGroup.id)
                                        }
                                        .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 2, trailing: 20))
                                        .listRowSeparator(.hidden)
                                        .listRowBackground(Color.clear)
                                        .selectionDisabled()
                                        .contextMenu {
                                            workspaceGroupHeaderContextMenu(customGroup)
                                        }
                                        if !customGroup.isCollapsed {
                                            ForEach(customGroup.workspaces) { @Sendable workspace in
                                                MainActorContent { workspaceRows(workspace, hostIDs: group.hostIDs) }
                                            }
                                        }
                                    }
                                }
                                if !group.workspaceGroups.isEmpty && !group.ungroupedWorkspaces.isEmpty {
                                    ConsoleWorkspaceUngroupedHeaderView()
                                }
                                ForEach(group.ungroupedWorkspaces) { @Sendable workspace in
                                    MainActorContent { workspaceRows(workspace, hostIDs: group.hostIDs) }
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
                            .contextMenu {
                                if let onOpenWorkspaceGroups {
                                    Button("New Workspace Group…", systemImage: "folder.badge.plus") {
                                        onOpenWorkspaceGroups(.create(hostIDs: group.hostIDs))
                                    }
                                    Button("Manage Workspace Groups…", systemImage: "slider.horizontal.3") {
                                        onOpenWorkspaceGroups(.manage(hostIDs: group.hostIDs))
                                    }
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

    private func resolvedByWorkspace() -> (workspaces: [TerminalWorkspaceGroup], visibleIssues: [ConsoleHostStatusPresentation]) {
        if !isSidebarListShown, let cached = hiddenSidebarCache.byWorkspace {
            return cached
        }
        let current = projection
        let workspaces = current.workspaces(
            filteredHostIDs: filteredHostIDs, searchQuery: searchQuery)
        let visibleIssues: [ConsoleHostStatusPresentation] =
            workspaces.isEmpty && searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? current.emptyStateIssues(filteredHostIDs: filteredHostIDs)
            : []
        let result = (workspaces, visibleIssues)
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
        nested: Bool = false,
        hostIDs: [Host.ID]? = nil
    ) -> some View {
        HStack(spacing: 4) {
            TerminalWorkspaceHeader(
                workspace: workspace, showsHost: showsHost, isNested: nested, onToggle: { toggle(workspace.id) }
            )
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
        .contextMenu {
            workspacePinMenuButton(workspace)
            if let workspaceGroups, let onOpenWorkspaceGroups {
                let resolvedHostIDs = hostIDs ?? serverIDs(containing: workspace.hostID)
                ConsoleWorkspaceGroupAssignmentMenu(
                    hostIDs: resolvedHostIDs,
                    memberIDs: workspace.groupMemberIDs,
                    workspaceTitle: workspace.title,
                    workspaceSubtitle: workspace.directory,
                    store: workspaceGroups,
                    onOpenSheet: onOpenWorkspaceGroups)
            }
        }
    }

    private func serverIDs(containing hostID: Host.ID) -> [Host.ID] {
        ConsoleHostSectionGroup.grouping(hosts)
            .first { group in group.servers.contains { $0.id == hostID } }?
            .servers.map(\.id) ?? [hostID]
    }

    @ViewBuilder
    private func workspaceRows(
        _ workspace: TerminalWorkspaceGroup,
        showsHost: Bool = false,
        nested: Bool = true,
        hostIDs: [Host.ID]? = nil
    ) -> some View {
        workspaceHeader(workspace, showsHost: showsHost, nested: nested, hostIDs: hostIDs)
        .listRowInsets(
            EdgeInsets(
                top: nested ? 4 : 3,
                leading: nested ? TerminalCardRow.contentInset : TerminalCardRow.margin,
                bottom: nested ? 0 : 3,
                trailing: TerminalCardRow.margin))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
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
                liftsCard: true, endsInNewTerminal: endsInNewTerminal)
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
        liftsCard: Bool, endsInNewTerminal: Bool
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
                paneID: terminal.paneID,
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
                liftsCard: liftsCard,
                isFirst: edges.isFirst,
                isLast: edges.isLast,
                isSelected: isShownSelected(terminal),
                isSidebarColumn: isSidebarColumn,
                capabilities: capabilities,
                closeActionTitle: closeLabel(for: terminal),
                isPinned: isPinned,
                isWorkspacePinned: workspace?.isPinned ?? false)
        }
    }

    private func currentTerminal(_ fallback: ConsoleTerminal) -> ConsoleTerminal {
        console.terminals.first { $0.id == fallback.id } ?? fallback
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
        // Every close asks first. No `.destructive` role: List would animate
        // the row out while the confirmation is still up.
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            if capabilities(of: terminal).closeTab {
                Button {
                    pendingClose = currentTerminal(terminal)
                } label: {
                    Label("Close", systemImage: "trash")
                }
                .tint(.red)
            }
        }
    }

    private var gridColumns: [GridItem] {
        [GridItem(
            .adaptive(minimum: CGFloat(ConsoleIPadLayoutPolicy.gridMinimumCardWidth)),
            spacing: CGFloat(ConsoleIPadLayoutPolicy.gridColumnSpacing),
            alignment: .top)]
    }

    @ViewBuilder
    private func workspaceGroupHeaderContextMenu(_ customGroup: TerminalWorkspaceCustomGroup) -> some View {
        if let workspaceGroups, let onOpenWorkspaceGroups {
            Button("Edit Group…", systemImage: "pencil") {
                onOpenWorkspaceGroups(
                    .edit(groupID: customGroup.id, hostIDs: customGroup.hostIDs))
            }
            Button("Manage Workspace Groups…", systemImage: "slider.horizontal.3") {
                onOpenWorkspaceGroups(.manage(hostIDs: customGroup.hostIDs))
            }
            Divider()
            Button("Delete Group", systemImage: "trash", role: .destructive) {
                workspaceGroups.deleteGroup(customGroup.id)
            }
        }
    }

    private func byWorkspaceGrid(workspaces: [TerminalWorkspaceGroup]) -> some View {
        ScrollView {
            terminalCardGrid(workspaces, showsHost: true, hostIDs: nil)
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
                                ForEach(group.workspaceGroups) { @Sendable customGroup in
                                    MainActorContent {
                                        VStack(alignment: .leading, spacing: 8) {
                                            ConsoleWorkspaceGroupHeaderView(
                                                name: customGroup.name,
                                                isCollapsed: customGroup.isCollapsed,
                                                countText: String(customGroup.terminalCount),
                                                runningBadgeText: customGroup.isCollapsed && customGroup.runningCount > 0
                                                    ? TerminalRunningCount.text(customGroup.runningCount) : nil,
                                                accessibilityValue: customGroup.accessibilityValue
                                            ) {
                                                toggleWorkspaceGroup(customGroup.id)
                                            }
                                            .contextMenu {
                                                workspaceGroupHeaderContextMenu(customGroup)
                                            }
                                            if !customGroup.isCollapsed {
                                                terminalCardGrid(
                                                    customGroup.workspaces,
                                                    showsHost: false,
                                                    hostIDs: group.hostIDs)
                                            }
                                        }
                                    }
                                }
                                if !group.workspaceGroups.isEmpty && !group.ungroupedWorkspaces.isEmpty {
                                    ConsoleWorkspaceUngroupedHeaderView()
                                }
                                if !group.ungroupedWorkspaces.isEmpty {
                                    terminalCardGrid(
                                        group.ungroupedWorkspaces,
                                        showsHost: false,
                                        hostIDs: group.hostIDs)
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
        .searchDrawerStartsTucked()
    }

    private func terminalCardGrid(
        _ workspaces: [TerminalWorkspaceGroup],
        showsHost: Bool,
        hostIDs: [Host.ID]?
    ) -> some View {
        LazyVGrid(
            columns: gridColumns,
            spacing: CGFloat(ConsoleIPadLayoutPolicy.gridRowSpacing)
        ) {
            ForEach(workspaces) { @Sendable workspace in
                MainActorContent {
                    terminalWorkspaceGridCard(workspace, showsHost: showsHost, hostIDs: hostIDs)
                }
            }
        }
    }

    private func terminalWorkspaceGridCard(
        _ workspace: TerminalWorkspaceGroup,
        showsHost: Bool,
        hostIDs: [Host.ID]? = nil
    ) -> some View {
        let terminals = workspace.terminals
        let endsInNewTerminal = console.capabilities(for: workspace.id.hostID).startsTerminals
        let keys = makeTerminalRowKeys(
            terminals, in: workspace, showsTab: terminals.count > 1,
            liftsCard: false, endsInNewTerminal: endsInNewTerminal)
        let cardShape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            workspaceHeader(workspace, showsHost: showsHost, nested: false, hostIDs: hostIDs)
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

    @ViewBuilder
    private func terminalContextMenuItems(
        _ terminal: ConsoleTerminal, in workspace: TerminalWorkspaceGroup?, isPinned: Bool
    ) -> some View {
        Section(
            "\(terminal.displayTabTitle) · \(terminal.workspaceLabel ?? String(localized: "Workspace")) · \(terminal.hostName)"
        ) {
            Button(
                PinMenuCopy.terminal(isPinned: isPinned),
                systemImage: PinMenuCopy.symbol(isPinned: isPinned)
            ) {
                withAnimation(reduceMotion ? nil : .snappy) {
                    console.togglePin(hostID: terminal.hostID, paneID: terminal.paneID)
                }
            }
            if let workspace {
                workspacePinMenuButton(workspace)
            }
            if capabilities(of: terminal).startsIn(terminal.cwd) {
                Button("Copy Path", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = currentTerminal(terminal).cwd
                }
            }
            if console.capabilities(for: terminal.hostID).renamesExistingTabs {
                Button("Rename Tab", systemImage: "rectangle.and.pencil.and.ellipsis") {
                    tabRename = TabRenameRequest(
                        hostID: terminal.hostID, tabID: terminal.tabID,
                        label: terminal.tabLabel ?? "", instance: console.hostCores[terminal.hostID])
                }
            }
            if capabilities(of: terminal).movesPanes {
                Button(MovePaneCopy.action, systemImage: MovePaneCopy.symbol) {
                    movePaneRequest = MovePaneRequest(
                        terminal: currentTerminal(terminal), instance: console.hostCores[terminal.hostID])
                }
            }
            if let paneID = capabilities(of: terminal).copyablePaneID(terminal.paneID) {
                CopyPaneIDButton(paneID: paneID)
            }
        }
        if capabilities(of: terminal).closeTab {
            Button(closeLabel(for: terminal), systemImage: "trash", role: .destructive) {
                pendingClose = currentTerminal(terminal)
            }
        }
    }

    /// A link to the Terminal's detail.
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
        .disabled(creating.contains(workspace.id))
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
        .disabled(creating.contains(workspace.id))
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
            if creating.contains(workspace.id) {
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

    private func toggleWorkspaceGroup(_ id: ConsoleWorkspaceGroup.ID) {
        guard !isSearching, let workspaceGroups else { return }
        withAnimation(reduceMotion ? nil : .snappy) { workspaceGroups.toggleCollapsed(id) }
    }

    // MARK: Creating

    private func create(in workspace: TerminalWorkspaceGroup, cwd: String) {
        create(
            id: workspace.id,
            request: ShellTerminalCreationRequest(workspaceID: workspace.workspaceID, cwd: cwd))
    }

    private func create(id: TerminalWorkspaceGroup.ID, request: ShellTerminalCreationRequest) {
        guard creating.insert(id).inserted else { return }
        Task { @MainActor in
            defer { creating.remove(id) }
            do {
                let identity = try await console.createShellTerminal(request, on: id.hostID)
                guard let terminal = await console.waitForTerminal(identity, on: id.hostID)
                else {
                    createFailure =
                        String(localized: "The terminal was created, but its Workspace hasn't refreshed yet.")
                    return
                }
                onOpen(terminal)
            } catch {
                createFailure = AgentOpenTerminalStore.presentation(for: error).message
            }
        }
    }

    // MARK: Closing

    private func closeScope(for terminal: ConsoleTerminal) -> TerminalCloseScope {
        if console.closesWorkspaceWithTab(of: terminal) { return .workspace }
        return console.closesTab(of: terminal) ? .tab : .pane
    }

    private func closeLabel(for terminal: ConsoleTerminal) -> String {
        closeScope(for: terminal).actionTitle
    }

    /// The pending close's reach; a Tab's while the alert dismisses.
    private var pendingCloseScope: TerminalCloseScope {
        pendingClose.map(closeScope(for:)) ?? .tab
    }

    private func closeMessage(for terminal: ConsoleTerminal) -> String {
        closeScope(for: terminal).message(for: terminal)
    }

    private func confirmClose() {
        guard let terminal = pendingClose else { return }
        pendingClose = nil
        Task { @MainActor in
            do {
                try await console.closeTerminal(terminal)
            } catch {
                closeFailure = ConsoleStore.tabCloseFailureMessage(for: error)
            }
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

    private var presentation: TerminalRowPresentation {
        TerminalRowPresentation(
            terminal: terminal, showsWorkspace: showsWorkspace, showsTab: showsTab)
    }

    var body: some View {
        let presentation = presentation
        HStack(spacing: 12) {
            TerminalTile(
                systemImage: terminal.isRestarting ? "arrow.clockwise" : "terminal", tint: .secondary)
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
        Text(text)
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
                    Circle().fill(ink).frame(width: 6, height: 6)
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

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: 30, height: 30)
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
                .padding(.horizontal, Self.margin))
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
    var byWorkspace: (workspaces: [TerminalWorkspaceGroup], visibleIssues: [ConsoleHostStatusPresentation])?
    var byHost: (groups: [TerminalHostGroup], emptyIssues: [ConsoleHostStatusPresentation])?
}

private struct TerminalRowKey: Equatable, Sendable {
    let terminal: ConsoleTerminal
    let paneID: String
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
    let liftsCard: Bool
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
            && lhs.paneID == rhs.paneID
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
            && lhs.liftsCard == rhs.liftsCard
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
