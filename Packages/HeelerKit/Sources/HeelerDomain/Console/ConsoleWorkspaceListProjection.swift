import Foundation
import HeelerCore

package enum ConsoleListScope: String, CaseIterable, Identifiable, Sendable {
    case agents, workspaces

    package var id: Self { self }
}

package enum ConsoleWorkspaceListMode: String, CaseIterable, Identifiable, Sendable {
    case byHost, allWorkspaces

    package var id: Self { self }
}

package struct ConsoleWorkspaceListItem: Identifiable, Equatable {
    package typealias ID = ConsoleWorkspaceSection.ID

    package let id: ID
    package let title: String
    package let hostName: String
    package let parentID: ID?
    package let checkout: RepositoryCheckout?
    package let launchDirectory: String?
    package let agents: [ConsoleAgent]
    package let terminals: [ConsoleTerminal]
    package let pinKeys: [String]
    package let isPinned: Bool

    package var hostID: Host.ID { id.hostID }
    package var workspaceID: String { id.workspaceID }
    package var statusCounts: ConsoleHostAgentStatusCounts { .init(agents: agents) }

    package var iconGlyph: String {
        if let first = title.first,
            first.unicodeScalars.contains(where: {
                $0.properties.isEmojiPresentation || $0.value == 0xFE0F || $0.value == 0x20E3
            })
        {
            return String(first)
        }
        guard let letter = title.first(where: \.isLetter) else { return "?" }
        let uppercase = letter.uppercased()
        return uppercase.count == 1 ? uppercase : String(letter)
    }

    package var iconColor: UInt32 {
        let colors: [UInt32] = [0x1B8A7E, 0xC8653A, 0x3F74D9, 0x7461E0, 0x2F8F55, 0xC24F84]
        let index = workspaceID.utf8.reduce(0) { ($0 * 31 + Int($1)) % colors.count }
        return colors[index]
    }
}

package struct ConsoleWorkspaceListProjection {
    package struct HostGroup: Identifiable {
        package let host: ConsoleHostSection
        package let workspaces: [ConsoleWorkspaceListItem]

        package var id: Host.ID { host.id }
    }

    private let groups: [ConsoleHostSectionGroup]
    private let serverStates: [Host.ID: ConsoleHostServerState]
    private let inventory: [ConsoleWorkspaceListItem]

    package init(
        hosts: [Host],
        agents: [ConsoleAgent],
        terminals: [ConsoleTerminal],
        workspacesByHost: [Host.ID: [ConsoleWorkspace]],
        serverStates: [Host.ID: ConsoleHostServerState] = [:],
        pinnedWorkspaceRanks: [Host.ID: [String: Int]] = [:],
        pinnedPaneRanks: [ConsoleAgent.ID: Int] = [:]
    ) {
        let groups = ConsoleHostSectionGroup.grouping(hosts)
        self.groups = groups
        self.serverStates = serverStates

        let agentsByHost = Dictionary(grouping: agents, by: \.hostID)
        let shellsByHost = Dictionary(grouping: terminals.filter { !$0.isAgent }, by: \.hostID)
        let workspaceHosts = groups.flatMap { group in
            let hasMultipleServers = group.servers.filter(\.serverKind.isConfirmed).count > 1
            return group.servers.map { host in
                (host, Self.hostFieldName(for: host, hasMultipleServers: hasMultipleServers))
            }
        }
        let trees = workspaceHosts.flatMap { host, hostName
            -> [(rows: [ConsoleWorkspaceListItem], pin: Int, status: Int)] in
            let hostAgents = agentsByHost[host.id] ?? []
            let hostShells = (shellsByHost[host.id] ?? []).sorted {
                ($0.workspaceOrder, $0.tabPosition ?? Int.max, $0.snapshotOrder)
                    < ($1.workspaceOrder, $1.tabPosition ?? Int.max, $1.snapshotOrder)
            }
            let members = Dictionary(grouping: hostAgents, by: \.agent.workspaceID)
            let shells = Dictionary(grouping: hostShells, by: \.workspaceID)
            let workspaces = (workspacesByHost[host.id] ?? []).sorted { $0.order < $1.order }
            let known = Dictionary(workspaces.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var seen: Set<String> = []
            let ids = (workspaces.map(\.id) + hostAgents.map(\.agent.workspaceID) + hostShells.map(\.workspaceID))
                .filter { seen.insert($0).inserted }
            let checkouts = Dictionary(uniqueKeysWithValues: ids.compactMap { id in
                (known[id]?.checkout ?? members[id]?.lazy.compactMap(\.repositoryCheckout).first)
                    .map { (id, $0) }
            })
            let pinScope = RepositoryPinScope(
                checkouts: ids.compactMap { id in checkouts[id].map { (id, $0) } })
            var roots = pinScope.mainWorkspaceIDByRepo
            var children: [String: [String]] = [:]
            var childIDs: Set<String> = []
            for id in ids {
                guard let checkout = checkouts[id], checkout.isLinkedWorktree, !checkout.repoKey.isEmpty
                else { continue }
                let root = roots[checkout.repoKey, default: id]
                roots[checkout.repoKey] = root
                if root != id {
                    children[root, default: []].append(id)
                    childIDs.insert(id)
                }
            }

            return ids.filter { !childIDs.contains($0) }.map { id in
                let checkout = checkouts[id]
                let idsInTree = [id] + (children[id] ?? [])
                let ranks = pinnedWorkspaceRanks[host.id] ?? [:]
                var keys = idsInTree.filter { !$0.isEmpty }
                if let checkout, pinScope.usesRepositoryKey(workspaceID: id, checkout: checkout) {
                    keys.insert(PinnedWorkspacesStore.repositoryKey(checkout.repoKey), at: 0)
                }
                let pin = keys.compactMap { ranks[$0] }.min()
                let parentID = ConsoleWorkspaceListItem.ID(hostID: host.id, workspaceID: id)
                let rows = idsInTree.map { memberID in
                    let workspaceAgents = members[memberID] ?? []
                    let workspaceShells = shells[memberID] ?? []
                    let title = ([known[memberID]?.label] + workspaceAgents.map(\.workspaceLabel)
                        + [workspaceShells.first?.workspaceLabel])
                        .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .first { !$0.isEmpty }
                    let agentPaneIDs = Set(workspaceAgents.map(\.id.paneID))
                    let distinctShells = workspaceShells.filter { !agentPaneIDs.contains($0.paneID) }
                    return ConsoleWorkspaceListItem(
                        id: .init(hostID: host.id, workspaceID: memberID),
                        title: title ?? (memberID.isEmpty ? String(localized: "Unknown Workspace") : memberID),
                        hostName: hostName,
                        parentID: memberID != id && checkout?.isLinkedWorktree == false ? parentID : nil,
                        checkout: checkouts[memberID], launchDirectory: known[memberID]?.launchDirectory,
                        agents: workspaceAgents,
                        terminals: distinctShells.sorted {
                            let lhsPin = pinnedPaneRanks[.init(hostID: host.id, paneID: $0.paneID)] ?? Int.max
                            let rhsPin = pinnedPaneRanks[.init(hostID: host.id, paneID: $1.paneID)] ?? Int.max
                            return lhsPin < rhsPin
                        },
                        pinKeys: keys, isPinned: pin != nil)
                }
                let status = rows.lazy.flatMap(\.agents).map(\.agent.status.consoleSortBucket).min() ?? Int.max
                return (rows, pin ?? Int.max, status)
            }
        }
        inventory = trees.sorted { ($0.pin, $0.status) < ($1.pin, $1.status) }.flatMap(\.rows)
    }

    package static func hostFieldName(for host: Host, hasMultipleServers: Bool) -> String {
        guard hasMultipleServers else { return host.displayName }
        var labeledHost = host
        labeledHost.serverLabel = host.serverKey?.label
        return labeledHost.displayName
    }

    package func workspace(_ id: ConsoleWorkspaceListItem.ID) -> ConsoleWorkspaceListItem? {
        inventory.first { $0.id == id }
    }

    package func workspaces(
        filteredHostIDs: Set<Host.ID> = [], searchQuery: String = "",
        statusFilter: Set<ConsoleAgentStatusFilter> = []
    ) -> [ConsoleWorkspaceListItem] {
        let hostIDs = Set(visibleGroups(filteredHostIDs).flatMap(\.servers).map(\.id))
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return inventory.filter { workspace in
            hostIDs.contains(workspace.hostID)
                && (statusFilter.isEmpty || workspace.agents.contains(where: statusFilter.admits))
                && (query.isEmpty || workspace.title.localizedCaseInsensitiveContains(query)
                    || workspace.agents.contains { $0.matchesAgentSearch(query) })
        }
    }

    package func hostGroups(
        filteredHostIDs: Set<Host.ID> = [], searchQuery: String = "",
        statusFilter: Set<ConsoleAgentStatusFilter> = []
    ) -> [HostGroup] {
        let isNarrowed = !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !statusFilter.isEmpty
        let rows = workspaces(filteredHostIDs: filteredHostIDs, searchQuery: searchQuery, statusFilter: statusFilter)
        return visibleGroups(filteredHostIDs).compactMap { group in
            guard let first = group.servers.first else { return nil }
            let servers = group.servers.map {
                serverStates[$0.id] ?? .init(hostID: $0.id, connectionStatus: nil, isAwaitingSnapshot: false, issue: nil)
            }
            let ids = Set(group.servers.map(\.id))
            let matchingRows = rows.filter { ids.contains($0.hostID) }
            if matchingRows.isEmpty && (isNarrowed || !group.keepsEmptySection(servers, listsTerminals: false)) {
                return nil
            }
            let agents = matchingRows.flatMap(\.agents)
            return HostGroup(
                host: ConsoleHostSection(
                    hostID: first.id, hostName: group.name, icon: group.icon, servers: servers,
                    agents: agents, isCollapsed: false, statusCounts: .init(agents: agents)),
                workspaces: matchingRows)
        }
    }

    package func showsHostHeaders(filteredHostIDs: Set<Host.ID> = []) -> Bool {
        visibleGroups(filteredHostIDs).count > 1
    }

    private func visibleGroups(_ filteredHostIDs: Set<Host.ID>) -> [ConsoleHostSectionGroup] {
        guard !filteredHostIDs.isEmpty else { return groups }
        return groups.filter { $0.servers.contains { filteredHostIDs.contains($0.id) } }
    }
}

extension ConsoleWorkspaceListProjection {
    @MainActor
    package init(hosts: [Host], console: ConsoleStore) {
        let issues = Dictionary(
            console.hostIssues(for: hosts).map { ($0.hostID, $0) }, uniquingKeysWith: { first, _ in first })
        let states = Dictionary(hosts.map { host in
            (host.id, ConsoleHostServerState(
                hostID: host.id, connectionStatus: console.hostStatuses[host.id],
                isAwaitingSnapshot: console.hostsAwaitingAgentSnapshot.contains(host.id), issue: issues[host.id]))
        }, uniquingKeysWith: { first, _ in first })
        self.init(
            hosts: hosts, agents: console.chatDisplayAgents, terminals: console.terminals,
            workspacesByHost: console.workspacesByHost, serverStates: states,
            pinnedWorkspaceRanks: console.workspacePins.ranksSnapshot(),
            pinnedPaneRanks: console.pins.ranksSnapshot())
    }
}
