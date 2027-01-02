import Foundation
import Observation
import HeelerCore

/// The Console's bottom tabs (#316). Hosts is Host management, the screen
/// the toolbar's Hosts button used to present, and Settings the sheet its
/// gear used to. Agents and Terminals each search their own list. With both
/// GitHub and Usage on, Settings opens from the Hosts tab instead (ADR 0065).
package enum ConsoleTab: String, CaseIterable, Identifiable, Sendable {
    case agents
    case terminals
    case github
    case usage
    case hosts
    case settings

    package var id: Self { self }

    package var title: String {
        switch self {
        case .agents: String(localized: "Agents")
        case .terminals: String(localized: "Terminals")
        case .github: String(localized: "GitHub")
        case .usage: String(localized: "Usage")
        case .hosts: String(localized: "Hosts")
        case .settings: String(localized: "Settings")
        }
    }

    /// The GitHub tab's symbol, wherever the tab is named.
    package static let gitHubSymbol = "arrow.triangle.pull"

    /// Agents and Terminals are the lists the Console reopens on; GitHub,
    /// Usage, Hosts and Settings sit on top of the remembered one.
    package var isList: Bool { self == .agents || self == .terminals }
}

package enum TerminalListPresentationMode: String, CaseIterable, Identifiable, Sendable {
    case flat
    case byHost
    case byWorkspace
    case byGroup

    package var id: Self { self }

    package var title: String {
        switch self {
        case .flat: String(localized: "All Terminals")
        case .byWorkspace: String(localized: "By Workspace")
        case .byHost: String(localized: "By Host")
        case .byGroup: String(localized: "By Group")
        }
    }

    /// Beside the title in the picker, and alone on the toolbar button so
    /// it shows the current choice.
    package var systemImage: String {
        switch self {
        case .flat: "list.bullet"
        case .byWorkspace: "rectangle.3.group"
        case .byHost: "list.bullet.indent"
        case .byGroup: "folder"
        }
    }
}

/// One Workspace card: its ordinary shell panes, in tab order, then New
/// Terminal where its Host starts terminals. Agent panes stay on the Agents
/// tab, so a Workspace running only Agents holds New Terminal alone, and on a
/// Host that starts none it would hold nothing and is not listed.
package struct TerminalWorkspaceGroup: Identifiable, Equatable {
    /// Workspace ids are opaque and scoped to their Host.
    package struct ID: Hashable, Sendable {
        package let hostID: Host.ID
        package let workspaceID: String

        package init(
            hostID: Host.ID,
            workspaceID: String
        ) {
            self.hostID = hostID
            self.workspaceID = workspaceID
        }
    }

    package let hostID: Host.ID
    package let hostName: String
    package let workspaceID: String
    package let title: String
    package let terminals: [ConsoleTerminal]
    /// Where a new shell tab opens from the card's New Terminal: the
    /// Workspace's checkout, else a shell's launch directory, else an
    /// Agent's. Nil when nothing in the Workspace reports an absolute path.
    package let directory: String?
    package let isCollapsed: Bool
    package let isPinned: Bool
    package let pinKeys: [String]
    package let pinnedPaneIDs: Set<String>
    package let repoKey: String?
    package let repoMemberWorkspaceIDs: [String]

    package var id: ID { ID(hostID: hostID, workspaceID: workspaceID) }
    package var primaryPinKey: String { pinKeys.first ?? workspaceID }
    package var aliasPinKeys: [String] { Array(pinKeys.dropFirst()) }

    package var groupMemberIDs: [ConsoleWorkspaceSection.ID] {
        let primary = ConsoleWorkspaceSection.ID(hostID: hostID, workspaceID: workspaceID)
        guard let repoKey else { return [primary] }
        let repo = ConsoleWorkspaceSection.ID(
            hostID: hostID,
            workspaceID: PinnedWorkspacesStore.repositoryKey(repoKey))
        var result: [ConsoleWorkspaceSection.ID] = [repo]
        var seen: Set<ConsoleWorkspaceSection.ID> = [repo]
        if seen.insert(primary).inserted {
            result.append(primary)
        }
        for siblingID in repoMemberWorkspaceIDs {
            let member = ConsoleWorkspaceSection.ID(hostID: hostID, workspaceID: siblingID)
            if seen.insert(member).inserted {
                result.append(member)
            }
        }
        return result
    }

    /// What VoiceOver hears for the card's header.
    package var headerAccessibilityValue: String {
        let state = isCollapsed ? String(localized: "Collapsed") : String(localized: "Expanded")
        let running = runningCount > 0 ? TerminalRunningCount.text(runningCount) : nil
        return [
            isPinned ? String(localized: "Pinned") : nil,
            TerminalCount.text(terminals.count),
            running,
            state,
        ].compactMap { $0 }.joined(separator: ", ")
    }

    package var runningCount: Int { terminals.count(where: { $0.runningCommand != nil }) }

    package init(
        hostID: Host.ID,
        hostName: String,
        workspaceID: String,
        title: String,
        terminals: [ConsoleTerminal],
        directory: String?,
        isCollapsed: Bool,
        isPinned: Bool = false,
        pinKeys: [String] = [],
        pinnedPaneIDs: Set<String> = [],
        repoKey: String? = nil,
        repoMemberWorkspaceIDs: [String] = []
    ) {
        self.hostID = hostID
        self.hostName = hostName
        self.workspaceID = workspaceID
        self.title = title
        self.terminals = terminals
        self.directory = directory
        self.isCollapsed = isCollapsed
        self.isPinned = isPinned
        self.pinKeys = pinKeys
        self.pinnedPaneIDs = pinnedPaneIDs
        self.repoKey = repoKey
        self.repoMemberWorkspaceIDs = repoMemberWorkspaceIDs
    }
}

/// Which ends of a By Host Workspace card a row closes. That plain list draws
/// no cards, so each row rounds its own slice: the first row the top, the
/// last the bottom. New Terminal ends a card where its Host starts terminals;
/// otherwise the last shell does, as the grouped By Workspace list closes it.
package struct TerminalCardEdges: Equatable {
    package let isFirst: Bool
    package let isLast: Bool

    /// The shell at `index` of a card listing `count` shells.
    package static func shell(at index: Int, of count: Int, endsInNewTerminal: Bool) -> Self {
        Self(isFirst: index == 0, isLast: !endsInNewTerminal && index == count - 1)
    }

    /// New Terminal, after the card's `shellCount` shells.
    package static func newTerminal(afterShells shellCount: Int) -> Self {
        Self(isFirst: shellCount == 0, isLast: true)
    }

    package init(
        isFirst: Bool,
        isLast: Bool
    ) {
        self.isFirst = isFirst
        self.isLast = isLast
    }
}

/// A count of shells as the Terminals list words it.
package enum TerminalCount {
    package static func text(_ count: Int) -> String {
        count == 1 ? String(localized: "1 terminal") : String(localized: "\(count) terminals")
    }
}

package struct TerminalWorkspaceCustomGroup: Identifiable, Equatable {
    package let id: ConsoleWorkspaceGroup.ID
    package let name: String
    package let hostIDs: [Host.ID]
    package let workspaces: [TerminalWorkspaceGroup]
    package let isCollapsed: Bool
    package let isAutomatic: Bool

    package var terminalCount: Int { workspaces.reduce(0) { $0 + $1.terminals.count } }
    package var runningCount: Int { workspaces.reduce(0) { $0 + $1.runningCount } }

    package var accessibilityValue: String {
        let state = isCollapsed ? String(localized: "Collapsed") : String(localized: "Expanded")
        let running = runningCount > 0 ? TerminalRunningCount.text(runningCount) : nil
        return [TerminalCount.text(terminalCount), running, state].compactMap { $0 }.joined(separator: ", ")
    }

    package init(
        id: ConsoleWorkspaceGroup.ID,
        name: String,
        hostIDs: [Host.ID],
        workspaces: [TerminalWorkspaceGroup],
        isCollapsed: Bool,
        isAutomatic: Bool
    ) {
        self.id = id
        self.name = name
        self.isAutomatic = isAutomatic
        self.hostIDs = hostIDs
        self.workspaces = workspaces
        self.isCollapsed = isCollapsed
    }
}

/// One Host section of the By Host presentation: a Host as the Hosts tab
/// shows it, holding the Workspaces of every Server it has on (ADR 0047).
package struct TerminalHostGroup: Identifiable, Equatable {
    /// The first Server's record, which stands for the Host where one id is
    /// asked for: the Hosts tab opens the Host from any of them.
    package let hostID: Host.ID
    /// The Host's name alone, whichever of its Servers are listed.
    package let hostName: String
    package let icon: HostIcon
    /// The Servers listed, in catalog order, `hostID`'s first.
    package let servers: [ConsoleHostServerState]
    package let readiness: HostReadiness
    /// A failing Host opens its connection sheet instead of expanding. Only
    /// a Host with one Server on: one with more expands, and each Server's
    /// problem opens its own sheet from its row.
    package let opensConnectionDetail: Bool
    package let workspaces: [TerminalWorkspaceGroup]
    package let isCollapsed: Bool

    package var id: Host.ID { hostID }
    package var hostIDs: [Host.ID] { servers.map(\.hostID) }
    /// The Servers' conditions, in their order.
    package var issues: [ConsoleHostStatusPresentation] { servers.compactMap(\.issue) }
    package var terminalCount: Int { workspaces.reduce(0) { $0 + $1.terminals.count } }
    package var runningCount: Int { workspaces.reduce(0) { $0 + $1.runningCount } }

    package init(
        hostID: Host.ID,
        hostName: String,
        icon: HostIcon = .server,
        servers: [ConsoleHostServerState],
        readiness: HostReadiness,
        opensConnectionDetail: Bool,
        workspaces: [TerminalWorkspaceGroup],
        isCollapsed: Bool
    ) {
        self.hostID = hostID
        self.hostName = hostName
        self.icon = icon
        self.servers = servers
        self.readiness = readiness
        self.opensConnectionDetail = opensConnectionDetail
        self.workspaces = workspaces
        self.isCollapsed = isCollapsed
    }
}

/// What one shell row shows. An idle shell's terminal title is its
/// directory, so shells side by side in one directory would read alike: a
/// Tab the user named leads the row, and a card holding several shells
/// names each row's Tab beside its path. The Workspace drawer names shells
/// by the same rules, so one shell reads alike one tap apart.
package struct TerminalRowPresentation: Equatable {
    package let title: String
    package let subtitle: String
    /// The shell's Tab, for a surface that shows it beside the title; nil
    /// when the title already is the Tab's name.
    package let tab: String?

    package init(terminal: ConsoleTerminal, showsWorkspace: Bool = false, showsTab: Bool = false) {
        let namedTitle = terminal.paneLabel.flatMap { $0.isEmpty ? nil : $0 }
        let namedTab = terminal.tabLabelIsAutomatic ? nil : terminal.customTabLabel
        title = namedTitle ?? namedTab ?? terminal.displayTitle
        let titleIsTab = namedTitle == nil && namedTab != nil
        tab = titleIsTab ? nil : terminal.displayTabTitle
        var parts: [String] = []
        if showsWorkspace { parts.append(terminal.workspaceLabel ?? terminal.hostName) }
        if showsTab, let tab { parts.append(tab) }
        if terminal.isRestarting { parts.append(String(localized: "Restarting")) }
        parts.append(terminal.displayCwd.isEmpty ? String(localized: "Path unavailable") : terminal.displayCwd)
        subtitle = parts.joined(separator: " · ")
    }
}

/// How far closing one shell, or an Agent's pane, reaches, widest first.
package enum TerminalCloseScope: Equatable {
    case workspace
    case tab
    case pane

    /// The close action: a menu item or the confirmation's button.
    package var actionTitle: String {
        switch self {
        case .workspace: String(localized: "Close Workspace")
        case .tab: String(localized: "Close Tab")
        case .pane: String(localized: "Close Pane")
        }
    }

    /// The confirmation's title.
    package var confirmationTitle: String {
        switch self {
        case .workspace: String(localized: "Close Workspace?")
        case .tab: String(localized: "Close Tab?")
        case .pane: String(localized: "Close Pane?")
        }
    }

    /// Names the Tab and Workspace being closed, since rows in one directory
    /// can share a title.
    package func message(for terminal: ConsoleTerminal) -> String {
        let tab = terminal.displayTabTitle
        switch (self, terminal.workspaceLabel) {
        case (.workspace, let workspace):
            return Self.workspaceMessage(naming: workspace)
        case (.tab, nil):
            return String(localized: "Closes \(tab) in this Workspace.")
        case (.tab, let workspace?):
            return String(localized: "Closes \(tab) in \(workspace).")
        case (.pane, nil):
            return String(localized: "Closes this pane of \(tab) in this Workspace. The tab's other panes stay open.")
        case (.pane, let workspace?):
            return String(localized: "Closes this pane of \(tab) in \(workspace). The tab's other panes stay open.")
        }
    }

    package static func workspaceMessage(naming workspace: String?) -> String {
        guard let workspace else {
            return String(localized: "Are you sure you want to also close this workspace? It is the workspace's last tab.")
        }
        return String(localized: "Are you sure you want to also close workspace \(workspace)? It is the workspace's last tab.")
    }
}

/// Projects the Console's terminal inventory into Workspace cards. Pure, so
/// ordering, grouping, and search stay testable without hosting a List.
package struct TerminalListProjection {
    package let hosts: [Host]
    package let terminals: [ConsoleTerminal]
    package let workspacesByHost: [Host.ID: [ConsoleWorkspace]]
    package let agents: [ConsoleAgent]
    package let hostStatuses: [Host.ID: EventsSessionStatus]
    package let hostStandingFailures: [Host.ID: TransportError]
    package let hostsAwaitingSnapshot: Set<Host.ID>
    package let hostSyncErrors: [Host.ID: String]
    package var collapsedWorkspaces: Set<TerminalWorkspaceGroup.ID> = []
    package var collapsedHosts: Set<Host.ID> = []
    package var workspaceGroups: [ConsoleWorkspaceGroup] = []
    package var collapsedWorkspaceGroups: Set<ConsoleWorkspaceGroup.ID> = []
    package var workspaceFallbackDirectories: [Host.ID: [String: String]]? = nil
    package var pinnedWorkspaceRanks: [Host.ID: [String: Int]] = [:]
    package var pinnedPaneRanks: [ConsoleAgent.ID: Int] = [:]

    package func workspaces(filteredHostIDs: Set<Host.ID> = [], searchQuery: String = "")
        -> [TerminalWorkspaceGroup]
    {
        let shellsByHost = indexedShellsByHost()
        return sortingPinnedFirst(
            visibleGroups(filteredHostIDs).flatMap(\.servers)
                .flatMap { workspaces(on: $0, shells: shellsByHost[$0.id] ?? [], searchQuery: searchQuery) })
    }

    package func groupedWorkspaces(filteredHostIDs: Set<Host.ID> = [], searchQuery: String = "")
        -> (groups: [TerminalWorkspaceCustomGroup], ungrouped: [TerminalWorkspaceGroup])
    {
        var ungrouped = workspaces(filteredHostIDs: filteredHostIDs, searchQuery: searchQuery)
        var groups: [TerminalWorkspaceCustomGroup] = []
        for machine in visibleGroups(filteredHostIDs) {
            let hostIDs = machine.servers.map(\.id)
            let found = customGroups(
                of: ungrouped.filter { hostIDs.contains($0.hostID) }, on: hostIDs, searchQuery: searchQuery
            ).groups
            let placed = Set(found.flatMap { $0.workspaces.map(\.id) })
            ungrouped.removeAll { placed.contains($0.id) }
            groups += found
        }
        return (groups, ungrouped)
    }

    private func customGroups(
        of cards: [TerminalWorkspaceGroup], on hostIDs: [Host.ID], searchQuery: String
    ) -> (groups: [TerminalWorkspaceCustomGroup], ungrouped: [TerminalWorkspaceGroup]) {
        let isSearching = !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let leads = declaredLeads(on: hostIDs)
        let repositoryNames = Dictionary(
            hostIDs.map { hostID in
                (
                    hostID,
                    (workspacesByHost[hostID] ?? []).reduce(into: [String: String]()) { names, workspace in
                        if let name = workspace.checkout?.repoName, !name.isEmpty { names[workspace.id] = name }
                    }
                )
            }, uniquingKeysWith: { first, _ in first })
        let parts = ConsoleWorkspaceLeadGrouping.partition(
            cards, hostIDs: hostIDs, groups: workspaceGroups, memberIDs: \.groupMemberIDs,
            leadIDs: { card in
                Set([card.workspaceID] + card.repoMemberWorkspaceIDs).compactMap { id in
                    leads[card.hostID]?[id].map { ConsoleWorkspaceSection.ID(hostID: card.hostID, workspaceID: $0) }
                }
            },
            title: { card in repositoryNames[card.hostID]?[card.workspaceID] ?? card.title })
        let groups = parts.grouped.map { part in
            TerminalWorkspaceCustomGroup(
                id: part.id,
                name: part.name,
                hostIDs: hostIDs,
                workspaces: part.items,
                isCollapsed: !isSearching && collapsedWorkspaceGroups.contains(part.id),
                isAutomatic: part.isAutomatic)
        }
        return (groups, parts.ungrouped)
    }

    private func declaredLeads(on hostIDs: [Host.ID]) -> [Host.ID: [String: String]] {
        Dictionary(
            hostIDs.map { hostID in
                (
                    hostID,
                    (workspacesByHost[hostID] ?? []).reduce(into: [:]) { leads, workspace in
                        if let lead = workspace.leadID { leads[workspace.id] = lead }
                    }
                )
            }, uniquingKeysWith: { first, _ in first })
    }

    package func shells(filteredHostIDs: Set<Host.ID> = [], searchQuery: String = "")
        -> [ConsoleTerminal]
    {
        workspaces(filteredHostIDs: filteredHostIDs, searchQuery: searchQuery).flatMap(\.terminals)
    }

    package func hostGroups(filteredHostIDs: Set<Host.ID> = [], searchQuery: String = "")
        -> [TerminalHostGroup]
    {
        let isSearching = !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let shellsByHost = indexedShellsByHost()
        return visibleGroups(filteredHostIDs).compactMap { group in
            guard let first = group.servers.first else { return nil }
            let cards = sortingPinnedFirst(
                group.servers.flatMap {
                    workspaces(on: $0, shells: shellsByHost[$0.id] ?? [], searchQuery: searchQuery)
                })
            let servers = group.servers.map { host in
                ConsoleHostServerState(
                    hostID: host.id, connectionStatus: hostStatuses[host.id],
                    isAwaitingSnapshot: hostsAwaitingSnapshot.contains(host.id), issue: issue(for: host))
            }
            if cards.isEmpty
                && (isSearching || !group.keepsEmptySection(servers, listsTerminals: true))
            {
                return nil
            }
            return TerminalHostGroup(
                hostID: first.id,
                hostName: group.name,
                icon: group.icon,
                servers: servers,
                readiness: ConsoleHostSectionHeaderPresentation.readiness(
                    servers: servers, isEmpty: cards.isEmpty, inventoryNoun: "Terminals"),
                opensConnectionDetail: group.servers.count == 1
                    && HostConnectionDetailPresentation(
                        host: first, status: hostStatuses[first.id],
                        standingFailure: hostStandingFailures[first.id]) != nil,
                workspaces: cards,
                isCollapsed: !isSearching && group.servers.contains { collapsedHosts.contains($0.id) })
        }
    }

    /// Host problems, one for each Host (ADR 0058), in the order of the
    /// cards, for the status tile that floats over both presentations.
    package func issues(filteredHostIDs: Set<Host.ID> = []) -> [ConsoleHostStatusPresentation] {
        visibleGroups(filteredHostIDs).compactMap {
            ConsoleHostStatusPresentation.ranked(
                $0, statuses: hostStatuses, standingFailures: hostStandingFailures,
                awaitingSnapshot: hostsAwaitingSnapshot, syncErrors: hostSyncErrors,
                inventoryNoun: "Terminals"
            ).first
        }
    }

    package func emptyStateIssues(filteredHostIDs: Set<Host.ID> = []) -> [ConsoleHostStatusPresentation] {
        visibleGroups(filteredHostIDs).compactMap { group in
            if let ranked = ConsoleHostStatusPresentation.ranked(
                group, statuses: hostStatuses, standingFailures: hostStandingFailures,
                awaitingSnapshot: hostsAwaitingSnapshot, syncErrors: hostSyncErrors,
                inventoryNoun: "Terminals"
            ).first {
                return ranked
            }
            return group.servers.compactMap { server -> ConsoleHostStatusPresentation? in
                guard let condition = ConsoleHostStatusPresentation(
                    host: server, speakingFor: group, status: hostStatuses[server.id],
                    standingFailure: hostStandingFailures[server.id],
                    isAwaitingSnapshot: hostsAwaitingSnapshot.contains(server.id),
                    syncError: hostSyncErrors[server.id], inventoryNoun: "Terminals")
                else { return nil }
                switch condition.condition {
                case .connecting, .reconnecting, .loadingTerminals:
                    return condition
                case .paused, .cannotConnect, .syncIssue, .loadingAgents:
                    return nil
                }
            }.first
        }
    }

    private func visibleGroups(_ filteredHostIDs: Set<Host.ID>) -> [ConsoleHostSectionGroup] {
        ConsoleHostSectionGroup.grouping(
            hosts.filter { filteredHostIDs.isEmpty || filteredHostIDs.contains($0.id) })
    }

    private func indexedShellsByHost() -> [Host.ID: [ConsoleTerminal]] {
        var result: [Host.ID: [ConsoleTerminal]] = [:]
        for terminal in terminals where !terminal.isAgent {
            result[terminal.hostID, default: []].append(terminal)
        }
        return result
    }

    private func workspaces(
        on host: Host, shells hostShells: [ConsoleTerminal], searchQuery: String
    ) -> [TerminalWorkspaceGroup] {
        let needle = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let shells = hostShells
            .sorted {
                ($0.workspaceOrder, $0.tabPosition ?? Int.max, $0.snapshotOrder)
                    < ($1.workspaceOrder, $1.tabPosition ?? Int.max, $1.snapshotOrder)
            }
        let shellsByWorkspace = Dictionary(grouping: shells, by: \.workspaceID)
        let known = (workspacesByHost[host.id] ?? []).sorted { $0.order < $1.order }
        var repoMembersByKey: [String: [String]] = [:]
        var seenRepoMembers: [String: Set<String>] = [:]
        func recordRepoMember(repoKey: String, workspaceID: String) {
            guard !repoKey.isEmpty else { return }
            if seenRepoMembers[repoKey, default: []].insert(workspaceID).inserted {
                repoMembersByKey[repoKey, default: []].append(workspaceID)
            }
        }
        for workspace in known {
            if let repoKey = workspace.checkout?.repoKey {
                recordRepoMember(repoKey: repoKey, workspaceID: workspace.id)
            }
        }
        for agent in agents where agent.hostID == host.id {
            if let repoKey = agent.repositoryCheckout?.repoKey {
                recordRepoMember(repoKey: repoKey, workspaceID: agent.agent.workspaceID)
            }
        }
        var ordered: [(id: String, workspace: ConsoleWorkspace?)] = known.map { ($0.id, $0) }
        var seenWorkspaceIDs = Set(known.map(\.id))
        for shell in shells where seenWorkspaceIDs.insert(shell.workspaceID).inserted {
            ordered.append((shell.workspaceID, nil))
        }
        var agentCheckoutByWorkspace: [String: RepositoryCheckout] = [:]
        var agentCheckouts: [(workspaceID: String, checkout: RepositoryCheckout)] = []
        for agent in agents where agent.hostID == host.id {
            guard let checkout = agent.repositoryCheckout else { continue }
            agentCheckouts.append((workspaceID: agent.agent.workspaceID, checkout: checkout))
            if agentCheckoutByWorkspace[agent.agent.workspaceID] == nil {
                agentCheckoutByWorkspace[agent.agent.workspaceID] = checkout
            }
        }
        let pinScope = RepositoryPinScope(
            checkouts: known.compactMap { workspace in
                workspace.checkout.map { (workspaceID: workspace.id, checkout: $0) }
            } + agentCheckouts)
        let offersNewTerminal = host.capabilities.startsTerminals
        return ordered.compactMap { id, workspace in
            let all = shellsByWorkspace[id] ?? []
            if all.isEmpty && !offersNewTerminal { return nil }
            let matching = needle.isEmpty ? all : all.filter { $0.matchesSearch(needle) }
            if !needle.isEmpty && matching.isEmpty { return nil }
            let label = (workspace?.label ?? all.first?.workspaceLabel)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let groupID = TerminalWorkspaceGroup.ID(hostID: host.id, workspaceID: id)
            let checkout = workspace?.checkout ?? agentCheckoutByWorkspace[id]
            let pinRepoKey: String? = if let checkout,
                pinScope.usesRepositoryKey(workspaceID: id, checkout: checkout)
            {
                PinnedWorkspacesStore.repositoryKey(checkout.repoKey)
            } else {
                nil
            }
            let pinKeys: [String]
            if let pinRepoKey {
                pinKeys = !id.isEmpty && id != pinRepoKey ? [pinRepoKey, id] : [pinRepoKey]
            } else {
                pinKeys = id.isEmpty ? [] : [id]
            }
            let repoKey = checkout.flatMap { $0.repoKey.isEmpty ? nil : $0.repoKey }
            return TerminalWorkspaceGroup(
                hostID: host.id,
                hostName: host.hostName,
                workspaceID: id,
                title: label.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "Workspace \(id)"),
                terminals: pinnedShellsFirst(matching),
                directory: directory(of: workspace, host: host, workspaceID: id, shells: all),
                isCollapsed: needle.isEmpty && collapsedWorkspaces.contains(groupID),
                isPinned: pinRank(hostID: host.id, keys: pinKeys) != nil,
                pinKeys: pinKeys,
                pinnedPaneIDs: Set(matching.map(\.paneID).filter {
                    pinnedPaneRanks[ConsoleAgent.ID(hostID: host.id, paneID: $0)] != nil
                }),
                repoKey: repoKey,
                repoMemberWorkspaceIDs: repoKey.flatMap { repoMembersByKey[$0] } ?? [])
        }
    }

    private func pinRank(hostID: Host.ID, keys: [String]) -> Int? {
        guard let hostRanks = pinnedWorkspaceRanks[hostID] else { return nil }
        return keys.compactMap { hostRanks[$0] }.min()
    }

    private func sortingPinnedFirst(_ groups: [TerminalWorkspaceGroup]) -> [TerminalWorkspaceGroup] {
        guard !pinnedWorkspaceRanks.isEmpty || !pinnedPaneRanks.isEmpty else { return groups }
        return groups.enumerated()
            .sorted { lhs, rhs in
                let lhsRank = pinRank(hostID: lhs.element.hostID, keys: lhs.element.pinKeys) ?? Int.max
                let rhsRank = pinRank(hostID: rhs.element.hostID, keys: rhs.element.pinKeys) ?? Int.max
                let lhsShell = paneRank(lhs.element.terminals.first) ?? Int.max
                let rhsShell = paneRank(rhs.element.terminals.first) ?? Int.max
                return (lhsRank, lhsShell, lhs.offset) < (rhsRank, rhsShell, rhs.offset)
            }
            .map(\.element)
    }

    private func paneRank(_ terminal: ConsoleTerminal?) -> Int? {
        terminal.flatMap { pinnedPaneRanks[ConsoleAgent.ID(hostID: $0.hostID, paneID: $0.paneID)] }
    }

    private func pinnedShellsFirst(
        _ shells: [ConsoleTerminal]
    ) -> [ConsoleTerminal] {
        guard !pinnedPaneRanks.isEmpty else { return shells }
        return shells.enumerated()
            .sorted { lhs, rhs in
                (paneRank(lhs.element) ?? Int.max, lhs.offset)
                    < (paneRank(rhs.element) ?? Int.max, rhs.offset)
            }
            .map(\.element)
    }

    private func directory(
        of workspace: ConsoleWorkspace?, host: Host, workspaceID: String,
        shells: [ConsoleTerminal]
    ) -> String? {
        if let checkout = workspace?.checkoutPath, host.reportedDirectoryStartsTerminals(checkout) {
            return checkout
        }
        if let shellDir = shells.lazy.compactMap(\.pane.cwd).first(where: host.reportedDirectoryStartsTerminals) {
            return shellDir
        }
        if let fallback = workspaceFallbackDirectories?[host.id]?[workspaceID] {
            return fallback
        }
        return agents.lazy
            .filter { $0.hostID == host.id && $0.agent.workspaceID == workspaceID }
            .map(\.agent.cwd)
            .first(where: host.reportedDirectoryStartsTerminals)
    }

    private func issue(for host: Host) -> ConsoleHostStatusPresentation? {
        ConsoleHostStatusPresentation(
            host: host,
            status: hostStatuses[host.id],
            standingFailure: hostStandingFailures[host.id],
            isAwaitingSnapshot: hostsAwaitingSnapshot.contains(host.id),
            syncError: hostSyncErrors[host.id],
            inventoryNoun: "Terminals")
    }

    package init(
        hosts: [Host],
        terminals: [ConsoleTerminal],
        workspacesByHost: [Host.ID: [ConsoleWorkspace]],
        agents: [ConsoleAgent],
        hostStatuses: [Host.ID: EventsSessionStatus],
        hostStandingFailures: [Host.ID: TransportError],
        hostsAwaitingSnapshot: Set<Host.ID>,
        hostSyncErrors: [Host.ID: String],
        collapsedWorkspaces: Set<TerminalWorkspaceGroup.ID> = [],
        collapsedHosts: Set<Host.ID> = [],
        workspaceGroups: [ConsoleWorkspaceGroup] = [],
        collapsedWorkspaceGroups: Set<ConsoleWorkspaceGroup.ID> = [],
        workspaceFallbackDirectories: [Host.ID: [String: String]]? = nil,
        pinnedWorkspaceRanks: [Host.ID: [String: Int]] = [:],
        pinnedPaneRanks: [ConsoleAgent.ID: Int] = [:]
    ) {
        self.hosts = hosts
        self.terminals = terminals
        self.workspacesByHost = workspacesByHost
        self.agents = agents
        self.hostStatuses = hostStatuses
        self.hostStandingFailures = hostStandingFailures
        self.hostsAwaitingSnapshot = hostsAwaitingSnapshot
        self.hostSyncErrors = hostSyncErrors
        self.collapsedWorkspaces = collapsedWorkspaces
        self.collapsedHosts = collapsedHosts
        self.workspaceGroups = workspaceGroups
        self.collapsedWorkspaceGroups = collapsedWorkspaceGroups
        self.workspaceFallbackDirectories = workspaceFallbackDirectories
        self.pinnedWorkspaceRanks = pinnedWorkspaceRanks
        self.pinnedPaneRanks = pinnedPaneRanks
    }
}

extension TerminalListProjection {
    /// Reads the observable Console inputs on each render, as the Agents
    /// sections do, so status and inventory changes re-project directly.
    @MainActor
    package init(
        hosts: [Host], console: ConsoleStore,
        collapsedWorkspaces: Set<TerminalWorkspaceGroup.ID> = [],
        collapsedHosts: Set<Host.ID> = [],
        workspaceGroups: [ConsoleWorkspaceGroup] = [],
        collapsedWorkspaceGroups: Set<ConsoleWorkspaceGroup.ID> = []
    ) {
        var statuses = console.hostStatuses
        var awaiting = console.hostsAwaitingSnapshot
        for host in hosts where statuses[host.id] == nil {
            statuses[host.id] = .connecting
            awaiting.insert(host.id)
        }
        self.init(
            hosts: hosts,
            terminals: console.terminals,
            workspacesByHost: console.workspacesByHost,
            agents: [],
            hostStatuses: statuses,
            hostStandingFailures: console.hostStandingFailures,
            hostsAwaitingSnapshot: awaiting,
            hostSyncErrors: console.hostSyncErrors,
            collapsedWorkspaces: collapsedWorkspaces,
            collapsedHosts: collapsedHosts,
            workspaceGroups: workspaceGroups,
            collapsedWorkspaceGroups: collapsedWorkspaceGroups,
            workspaceFallbackDirectories: console.workspaceFallbackDirectories,
            pinnedWorkspaceRanks: console.workspacePins.ranksSnapshot(),
            pinnedPaneRanks: console.pins.ranksSnapshot())
    }
}

package struct TerminalTabGroup: Identifiable, Equatable {
    package let id: String
    package let title: String
    package let shortTitle: String
    package let terminals: [ConsoleTerminal]

    package static func groups(of terminals: [ConsoleTerminal]) -> [Self] {
        var order: [String] = []
        let byTab = Dictionary(grouping: terminals, by: \.tabID)
        for terminal in terminals where !order.contains(terminal.tabID) { order.append(terminal.tabID) }
        return order.compactMap { id in
            guard let members = byTab[id], let first = members.first else { return nil }
            return Self(id: id, title: first.customTabLabel ?? first.displayTabTitle,
                shortTitle: first.customTabLabel ?? first.tabPosition.map(String.init) ?? first.displayTabTitle,
                terminals: members)
        }
    }
}

package enum TerminalOverviewScope: CaseIterable, Identifiable, Sendable {
    case all
    case agents
    case terminals

    package var id: Self { self }

    package var title: String {
        switch self {
        case .all: String(localized: "All")
        case .agents: String(localized: "Agents")
        case .terminals: String(localized: "Terminals")
        }
    }

    package func shown(_ terminals: [ConsoleTerminal]) -> [ConsoleTerminal] {
        switch self {
        case .all: terminals
        case .agents: terminals.filter(\.isAgent)
        case .terminals: terminals.filter { !$0.isAgent }
        }
    }
}

/// Persists the Terminals tab's grouping and collapsed Workspace cards and
/// Host sections. Like the Agents tab's store, collapsed ids outlive a Host
/// disconnecting so a reconnect restores the choice.
@MainActor
@Observable
package final class TerminalListPresentationStore {
    private static let modeDefaultsKey = "terminal-list.presentation-mode"
    private static let collapsedWorkspacesDefaultsKey = "terminal-list.collapsed-workspaces"
    private static let collapsedHostsDefaultsKey = "terminal-list.collapsed-hosts"
    private static let collapsedWorkspaceGroupsDefaultsKey = "terminal-list.collapsed-workspace-groups"

    package private(set) var mode: TerminalListPresentationMode
    package private(set) var collapsedWorkspaces: Set<TerminalWorkspaceGroup.ID>
    package private(set) var collapsedHosts: Set<Host.ID>
    package private(set) var collapsedWorkspaceGroups: Set<ConsoleWorkspaceGroup.ID>
    package private(set) var collapsedAutomaticWorkspaceGroups: Set<ConsoleWorkspaceGroup.ID> = []
    // UserDefaults is documented thread-safe; Sendable modulo that promise.
    @ObservationIgnored private nonisolated(unsafe) let defaults: UserDefaults

    package init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        mode =
            defaults.string(forKey: Self.modeDefaultsKey)
            .flatMap(TerminalListPresentationMode.init(rawValue:)) ?? .byWorkspace
        collapsedWorkspaces = Set(
            (defaults.stringArray(forKey: Self.collapsedWorkspacesDefaultsKey) ?? [])
                .compactMap(Self.workspaceID(from:)))
        collapsedHosts = Set(
            (defaults.stringArray(forKey: Self.collapsedHostsDefaultsKey) ?? [])
                .compactMap(UUID.init(uuidString:)))
        collapsedWorkspaceGroups = Set(
            (defaults.stringArray(forKey: Self.collapsedWorkspaceGroupsDefaultsKey) ?? [])
                .compactMap(UUID.init(uuidString:)))
    }

    package func select(_ mode: TerminalListPresentationMode) {
        guard mode != self.mode else { return }
        self.mode = mode
        defaults.set(mode.rawValue, forKey: Self.modeDefaultsKey)
    }

    package func toggleCollapsed(_ id: TerminalWorkspaceGroup.ID) {
        if collapsedWorkspaces.remove(id) == nil { collapsedWorkspaces.insert(id) }
        defaults.set(
            collapsedWorkspaces.map(Self.key(for:)).sorted(),
            forKey: Self.collapsedWorkspacesDefaultsKey)
    }

    /// Unfolds the Host whose Servers have the records `hostIDs`, folded while
    /// any of them is, by dropping them all, or folds it by holding them all,
    /// as the Agents list does.
    package func toggleCollapsed(_ hostIDs: [Host.ID]) {
        if hostIDs.contains(where: collapsedHosts.contains) {
            collapsedHosts.subtract(hostIDs)
        } else {
            collapsedHosts.formUnion(hostIDs)
        }
        defaults.set(
            collapsedHosts.map(\.uuidString).sorted(),
            forKey: Self.collapsedHostsDefaultsKey)
    }

    package func toggleCollapsedWorkspaceGroup(_ id: ConsoleWorkspaceGroup.ID, isAutomatic: Bool) {
        if isAutomatic {
            if collapsedAutomaticWorkspaceGroups.remove(id) == nil { collapsedAutomaticWorkspaceGroups.insert(id) }
            return
        }
        if collapsedWorkspaceGroups.remove(id) == nil { collapsedWorkspaceGroups.insert(id) }
        defaults.set(
            collapsedWorkspaceGroups.map(\.uuidString).sorted(),
            forKey: Self.collapsedWorkspaceGroupsDefaultsKey)
    }

    package func projection(
        hosts: [Host],
        console: ConsoleStore,
        workspaceGroups: [ConsoleWorkspaceGroup] = []
    ) -> TerminalListProjection {
        TerminalListProjection(
            hosts: hosts, console: console,
            collapsedWorkspaces: collapsedWorkspaces, collapsedHosts: collapsedHosts,
            workspaceGroups: workspaceGroups,
            collapsedWorkspaceGroups: collapsedWorkspaceGroups.union(collapsedAutomaticWorkspaceGroups))
    }

    /// Host UUID first: it never contains the separator, so everything after
    /// the first one is the opaque Workspace id, whatever it contains.
    private static func key(for id: TerminalWorkspaceGroup.ID) -> String {
        "\(id.hostID.uuidString)/\(id.workspaceID)"
    }

    private static func workspaceID(from key: String) -> TerminalWorkspaceGroup.ID? {
        guard let separator = key.firstIndex(of: "/"),
            let hostID = UUID(uuidString: String(key[..<separator]))
        else { return nil }
        return .init(hostID: hostID, workspaceID: String(key[key.index(after: separator)...]))
    }
}
