import Foundation
import HeelerChatCore
import HeelerCore
import HeelerExtensionCore

package struct ConsoleWorkspacePlace: Identifiable, Equatable, Sendable {
    package typealias ID = ConsoleWorkspaceSection.ID

    package enum Kind: Equatable, Sendable {
        case mainCheckout, worktree, folder
    }

    package let id: ID
    package let kind: Kind
    package let title: ConsoleCheckoutTitle
    package let branch: CheckoutHead.Branch?
    package let label: String
    package let checkout: RepositoryCheckout?
    package let directory: String?
    package let pathText: String?
    package let isOpen: Bool
    package let agents: [ConsoleAgent]
    package let terminals: [ConsoleTerminal]
    package let rememberedPaneIDs: Set<String>
    package var leadID: String? = nil

    package var isEmpty: Bool { agents.isEmpty && terminals.isEmpty }
    package var statusCounts: ConsoleHostAgentStatusCounts { .init(agents: agents) }

    package func matchesSearch(_ needle: String) -> Bool {
        [title.title, title.detail, label, directory].contains {
            $0?.range(of: needle, options: .caseInsensitive) != nil
        }
    }
}

package struct ConsoleWorkspaceEntry: Identifiable, Equatable, Sendable {
    package typealias ID = ConsoleWorkspaceSection.ID

    package enum Link: Equatable, Sendable {
        case online, connecting, offline

        package init(
            _ status: EventsSessionStatus?, isAwaitingSnapshot: Bool = false, hasStandingFailure: Bool,
            isInRecoveryGrace: Bool = false
        ) {
            switch status {
            case .connected?: self = isAwaitingSnapshot ? .connecting : .online
            case nil, .connecting?: self = hasStandingFailure ? .offline : .connecting
            case .reconnecting(let attempt, _, _)?:
                self = isInRecoveryGrace || (attempt < 3 && !hasStandingFailure) ? .connecting : .offline
            case .suspended?: self = isInRecoveryGrace ? .connecting : .offline
            case .failed?, .ended?: self = .offline
            }
        }
    }

    package let id: ID
    package let title: String
    package let hostName: String
    package let machineHostIDs: [Host.ID]
    package let link: Link
    package let places: [ConsoleWorkspacePlace]
    package let pinKeys: [String]
    package let isPinned: Bool

    package var hostID: Host.ID { id.hostID }
    package var isOnline: Bool { link == .online }
    package var agents: [ConsoleAgent] { places.flatMap(\.agents) }
    package var isRepository: Bool { PinnedWorkspacesStore.isRepositoryKey(id.workspaceID) }
    package var directory: String? { places.first?.directory }

    package var leadIDs: [ID] {
        places.compactMap { $0.leadID.map { ID(hostID: hostID, workspaceID: $0) } }
    }

    package var memberIDs: [ID] {
        var seen: Set<ID> = []
        return ([id] + places.map(\.id)).filter { seen.insert($0).inserted }
    }

    package var urgentStatus: AgentStatus? {
        agents.map(\.agent.status)
            .filter { $0.consoleSortBucket < AgentStatus.idle.consoleSortBucket }
            .min { $0.consoleSortBucket < $1.consoleSortBucket }
    }

    package var asksForAttention: Bool {
        isOnline && urgentStatus?.consoleSortBucket == AgentStatus.blocked.consoleSortBucket
    }

    package var iconGlyph: String {
        if let first = title.first,
            first.unicodeScalars.contains(where: {
                $0.properties.isEmojiPresentation || $0.value == 0xFE0F || $0.value == 0x20E3
            })
        {
            return String(first)
        }
        guard let letter = title.first(where: \.isLetter) else { return title.first.map(String.init) ?? "?" }
        let uppercase = letter.uppercased()
        return uppercase.count == 1 ? uppercase : String(letter)
    }
}

package struct ConsoleWorkspaceBrowser: Equatable {
    package struct Folder: Identifiable, Equatable {
        package let id: ConsoleWorkspaceGroup.ID
        package let name: String
        package let isAutomatic: Bool
        package let isCollapsed: Bool
        package let entries: [ConsoleWorkspaceEntry]
        package let leadPlaced: Set<ConsoleWorkspaceEntry.ID>

        package var storedEntries: [ConsoleWorkspaceEntry] { entries.filter { !leadPlaced.contains($0.id) } }
    }

    package struct Machine: Identifiable, Equatable {
        package let hostIDs: [Host.ID]
        package let name: String
        package let icon: HostIcon
        package let folders: [Folder]
        package let ungrouped: [ConsoleWorkspaceEntry]

        package var id: Host.ID { hostIDs[0] }
        package var entries: [ConsoleWorkspaceEntry] { folders.flatMap(\.entries) + ungrouped }
    }

    package enum SearchMatch: Identifiable, Equatable {
        case workspace(ConsoleWorkspaceEntry)
        case place(ConsoleWorkspacePlace, in: ConsoleWorkspaceEntry)
        case agent(ConsoleAgent, at: ConsoleWorkspacePlace, in: ConsoleWorkspaceEntry)
        case terminal(ConsoleTerminal, at: ConsoleWorkspacePlace, in: ConsoleWorkspaceEntry)

        package var id: String {
            switch self {
            case .workspace(let entry): "workspace:\(entry.id.hostID):\(entry.id.workspaceID)"
            case .place(let place, _): "place:\(place.id.hostID):\(place.id.workspaceID)"
            case .agent(let agent, _, _): "agent:\(agent.id.hostID):\(agent.id.paneID)"
            case .terminal(let terminal, _, _): "terminal:\(terminal.id.hostID):\(terminal.id.paneID)"
            }
        }
    }

    package let machines: [Machine]
    package let isHostFiltered: Bool

    package var namesHosts: Bool { machines.count > 1 || isHostFiltered }
    package var entries: [ConsoleWorkspaceEntry] { machines.flatMap(\.entries) }
    package var isEmpty: Bool { machines.isEmpty }

    package func entry(_ id: ConsoleWorkspaceEntry.ID?) -> ConsoleWorkspaceEntry? {
        guard let id else { return nil }
        let entries = entries
        return entries.first { $0.id == id } ?? entries.first { $0.places.contains { $0.id == id } }
    }

    package func machine(of id: ConsoleWorkspaceEntry.ID) -> Machine? {
        machines.first { $0.entries.contains { $0.id == id } }
    }

    package func folder(of id: ConsoleWorkspaceEntry.ID) -> Folder? {
        machines.lazy.flatMap(\.folders).first { $0.entries.contains { $0.id == id } }
    }

    package func storedFolder(of id: ConsoleWorkspaceEntry.ID) -> Folder? {
        machines.lazy.flatMap(\.folders).first { $0.storedEntries.contains { $0.id == id } }
    }

    package func shownEntries(selected: ConsoleWorkspaceEntry.ID?) -> [ConsoleWorkspaceEntry] {
        machines.flatMap { machine in
            machine.folders.flatMap { folder in
                folder.isCollapsed ? folder.entries.filter { $0.id == selected } : folder.entries
            } + machine.ungrouped
        }
    }

    package func search(_ query: String) -> (workspaces: [SearchMatch], rows: [SearchMatch]) {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return ([], []) }
        var workspaces: [SearchMatch] = []
        var rows: [SearchMatch] = []
        for entry in entries {
            let names = [entry.title] + entry.places.filter { $0.kind != .worktree }.map(\.label)
            if names.contains(where: { $0.range(of: needle, options: .caseInsensitive) != nil }) {
                workspaces.append(.workspace(entry))
            }
            for place in entry.places {
                if place.kind == .worktree, place.matchesSearch(needle) {
                    workspaces.append(.place(place, in: entry))
                }
                let remembered = place.rememberedPaneIDs
                rows += place.agents
                    .filter { !remembered.contains($0.agent.paneID) && $0.matchesAgentSearch(needle) }
                    .map { .agent($0, at: place, in: entry) }
                rows += place.terminals
                    .filter { !remembered.contains($0.paneID) && $0.matchesSearch(needle) }
                    .map { .terminal($0, at: place, in: entry) }
            }
        }
        return (workspaces, rows)
    }

    package init(
        hosts: [Host],
        agents: [ConsoleAgent],
        terminals: [ConsoleTerminal],
        workspacesByHost: [Host.ID: [ConsoleWorkspace]],
        savedStructures: [Host.ID: [ChatCachedWorkspace]] = [:],
        links: [Host.ID: ConsoleWorkspaceEntry.Link],
        groups: [ConsoleWorkspaceGroup] = [],
        collapsedGroupIDs: Set<ConsoleWorkspaceGroup.ID> = [],
        pinnedWorkspaceRanks: [Host.ID: [String: Int]] = [:],
        pinnedPaneRanks: [ConsoleAgent.ID: Int] = [:],
        rememberedPanes: Set<ConsoleAgent.ID> = [],
        isHostFiltered: Bool = false,
        directory: (ConsoleWorkspacePlace.ID) -> String? = { _ in nil },
        branch: (String, [ConsoleAgent], Host) -> CheckoutHead.Branch? = { _, _, _ in nil }
    ) {
        self.isHostFiltered = isHostFiltered
        let agentsByHost = Dictionary(grouping: agents, by: \.hostID)
        let shellsByHost = Dictionary(grouping: terminals.filter { !$0.isAgent }, by: \.hostID)
        machines = ConsoleHostSectionGroup.grouping(hosts).compactMap { machine in
            let machineHostIDs = machine.servers.map(\.id)
            let hasMultipleServers = machine.servers.filter(\.serverKind.isConfirmed).count > 1
            let ranked = machine.servers.flatMap { host in
                Self.entries(
                    on: host,
                    hostName: Self.hostFieldName(for: host, hasMultipleServers: hasMultipleServers),
                    machineHostIDs: machineHostIDs,
                    link: links[host.id] ?? .connecting,
                    agents: agentsByHost[host.id] ?? [],
                    shells: shellsByHost[host.id] ?? [],
                    workspaces: workspacesByHost[host.id],
                    saved: savedStructures[host.id] ?? [],
                    pinnedWorkspaceRanks: pinnedWorkspaceRanks[host.id] ?? [:],
                    pinnedPaneRanks: pinnedPaneRanks,
                    rememberedPanes: rememberedPanes,
                    directory: directory,
                    branch: branch)
            }
            guard !ranked.isEmpty else { return nil }
            let ordered = ranked.enumerated()
                .sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }
                .map(\.element.entry)
            let parts = ConsoleWorkspaceLeadGrouping.partition(
                ordered, hostIDs: machineHostIDs, groups: groups, memberIDs: \.memberIDs,
                leadIDs: \.leadIDs, title: \.title)
            return Machine(
                hostIDs: machineHostIDs,
                name: machine.name,
                icon: machine.icon,
                folders: parts.grouped.map { part in
                    Folder(
                        id: part.id, name: part.name, isAutomatic: part.isAutomatic,
                        isCollapsed: collapsedGroupIDs.contains(part.id), entries: part.items,
                        leadPlaced: Set(zip(part.items, part.placedByLead).filter(\.1).map(\.0.id)))
                },
                ungrouped: parts.ungrouped)
        }
    }

    package static func hostFieldName(for host: Host, hasMultipleServers: Bool) -> String {
        guard hasMultipleServers else { return host.displayName }
        var labeledHost = host
        labeledHost.serverLabel = host.serverKey?.label
        return labeledHost.displayName
    }

    private static func entries(
        on host: Host,
        hostName: String,
        machineHostIDs: [Host.ID],
        link: ConsoleWorkspaceEntry.Link,
        agents: [ConsoleAgent],
        shells: [ConsoleTerminal],
        workspaces: [ConsoleWorkspace]?,
        saved: [ChatCachedWorkspace],
        pinnedWorkspaceRanks: [String: Int],
        pinnedPaneRanks: [ConsoleAgent.ID: Int],
        rememberedPanes: Set<ConsoleAgent.ID>,
        directory hostDirectory: (ConsoleWorkspacePlace.ID) -> String?,
        branch: (String, [ConsoleAgent], Host) -> CheckoutHead.Branch?
    ) -> [(entry: ConsoleWorkspaceEntry, rank: Int)] {
        let agentsByWorkspace = Dictionary(grouping: agents, by: \.agent.workspaceID)
        let agentPaneIDs = Set(agents.map(\.id.paneID))
        let shellsByWorkspace = Dictionary(
            grouping: shells.filter { !agentPaneIDs.contains($0.paneID) }, by: \.workspaceID)
        let open = (workspaces ?? []).sorted { $0.order < $1.order }
        let openByID = Dictionary(open.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let savedByID = Dictionary(saved.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let listedShells = shells.sorted {
            ($0.workspaceOrder, $0.snapshotOrder) < ($1.workspaceOrder, $1.snapshotOrder)
        }
        let mainCheckoutLabel = String(localized: "Main checkout")
        var seen: Set<String> = []
        let savedIDs = workspaces == nil ? saved.map(\.id) : []
        let ids = (open.map(\.id) + savedIDs + agents.map(\.agent.workspaceID).sorted()
            + listedShells.map(\.workspaceID))
            .filter { seen.insert($0).inserted }
        var checkouts: [String: RepositoryCheckout] = [:]
        for id in ids {
            checkouts[id] = openByID[id]?.checkout
                ?? agentsByWorkspace[id]?.lazy.compactMap(\.repositoryCheckout).first
                ?? savedByID[id]?.checkout
        }
        let pinScope = RepositoryPinScope(checkouts: ids.compactMap { id in checkouts[id].map { (id, $0) } })

        func label(_ id: String) -> String? {
            ([openByID[id]?.label] + (agentsByWorkspace[id] ?? []).map(\.workspaceLabel)
                + [savedByID[id]?.label, shellsByWorkspace[id]?.first?.workspaceLabel])
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }
        }

        func place(_ id: String, sharesMainCheckout: Bool) -> ConsoleWorkspacePlace {
            let members = agentsByWorkspace[id] ?? []
            let shells = (shellsByWorkspace[id] ?? []).sorted { lhs, rhs in
                let ranks = [lhs, rhs].map {
                    pinnedPaneRanks[.init(hostID: host.id, paneID: $0.paneID)] ?? Int.max
                }
                return (ranks[0], lhs.tabPosition ?? Int.max, lhs.snapshotOrder)
                    < (ranks[1], rhs.tabPosition ?? Int.max, rhs.snapshotOrder)
            }
            let name = label(id) ?? (id.isEmpty ? String(localized: "Unknown Workspace") : id)
            let checkout = checkouts[id]
            let placeID = ConsoleWorkspacePlace.ID(hostID: host.id, workspaceID: id)
            let directory = [
                checkout?.checkoutPath, openByID[id]?.launchDirectory, hostDirectory(placeID),
                members.first?.agent.cwd, shells.first?.cwd,
            ].lazy.compactMap { $0 }.first { !$0.isEmpty }
            let head = (checkout?.checkoutPath ?? directory).flatMap { branch($0, members, host) }
            let kind: ConsoleWorkspacePlace.Kind
            let title: ConsoleCheckoutTitle
            if let checkout, checkout.isLinkedWorktree {
                kind = .worktree
                title = Self.worktreeTitle(label: name, checkoutPath: checkout.checkoutPath, branch: head)
            } else if checkout != nil || head != nil {
                kind = .mainCheckout
                title = ConsoleCheckoutTitle(
                    label: sharesMainCheckout ? name : mainCheckoutLabel, isMainCheckout: !sharesMainCheckout,
                    branch: head)
            } else {
                kind = .folder
                title = ConsoleCheckoutTitle(title: name)
            }
            return ConsoleWorkspacePlace(
                id: placeID,
                kind: kind,
                title: title, branch: head, label: name, checkout: checkout, directory: directory,
                pathText: directory.map { displayPath($0, on: host) },
                isOpen: true, agents: members, terminals: shells,
                rememberedPaneIDs: rememberedPanes.isEmpty
                    ? []
                    : Set(
                        (members.map(\.agent.paneID) + shells.map(\.paneID)).filter {
                            rememberedPanes.contains(.init(hostID: host.id, paneID: $0))
                        }),
                leadID: openByID[id]?.leadID)
        }

        func closedMainCheckout(of checkout: RepositoryCheckout) -> ConsoleWorkspacePlace {
            let main = RepositoryCheckout(
                repoKey: checkout.repoKey, repoName: checkout.repoName, repoRoot: checkout.repoRoot,
                checkoutPath: checkout.repoRoot, isLinkedWorktree: false)
            let saved = branch(main.checkoutPath, [], host)
            return ConsoleWorkspacePlace(
                id: .init(
                    hostID: host.id, workspaceID: PinnedWorkspacesStore.repositoryKey(checkout.repoKey)),
                kind: .mainCheckout,
                title: ConsoleCheckoutTitle(
                    label: mainCheckoutLabel, isMainCheckout: true, branch: saved),
                branch: saved, label: checkout.repoName, checkout: main, directory: main.checkoutPath,
                pathText: main.checkoutPath.isEmpty ? nil : displayPath(main.checkoutPath, on: host),
                isOpen: false, agents: [], terminals: [], rememberedPaneIDs: [])
        }

        var membersByRepo: [String: [String]] = [:]
        for id in ids {
            if let key = checkouts[id]?.repoKey, !key.isEmpty { membersByRepo[key, default: []].append(id) }
        }
        var emittedRepos: Set<String> = []
        return ids.compactMap { id in
            let checkout = checkouts[id].flatMap { $0.repoKey.isEmpty ? nil : $0 }
            var members = [id]
            var places: [ConsoleWorkspacePlace] = []
            if let checkout {
                guard emittedRepos.insert(checkout.repoKey).inserted else { return nil }
                let repoMembers = membersByRepo[checkout.repoKey] ?? [id]
                let mains = repoMembers.filter { checkouts[$0]?.isLinkedWorktree != true }
                let worktrees = repoMembers.filter { checkouts[$0]?.isLinkedWorktree == true }
                members = mains + worktrees
                places = members.map { place($0, sharesMainCheckout: mains.count > 1) }
                if mains.isEmpty { places.insert(closedMainCheckout(of: checkout), at: 0) }
            } else {
                places = [place(id, sharesMainCheckout: false)]
            }
            let repositoryKey = checkout.map { PinnedWorkspacesStore.repositoryKey($0.repoKey) }
            var pinKeys = members.filter { !$0.isEmpty }
            if let checkout, let repositoryKey {
                let usesRepositoryKey = pinScope.usesRepositoryKey(
                    workspaceID: members[0], checkout: checkouts[members[0]] ?? checkout)
                pinKeys.insert(repositoryKey, at: usesRepositoryKey ? 0 : pinKeys.endIndex)
            }
            let rank = pinKeys.compactMap { pinnedWorkspaceRanks[$0] }.min()
            let repositoryName = checkout.flatMap { $0.repoName.isEmpty ? nil : $0.repoName }
            let title = repositoryName ?? places[0].label
            return (
                ConsoleWorkspaceEntry(
                    id: .init(hostID: host.id, workspaceID: repositoryKey ?? id),
                    title: title, hostName: hostName, machineHostIDs: machineHostIDs, link: link,
                    places: places, pinKeys: pinKeys, isPinned: rank != nil),
                rank ?? Int.max
            )
        }
    }

    private static func worktreeTitle(
        label: String, checkoutPath: String, branch: CheckoutHead.Branch?
    ) -> ConsoleCheckoutTitle {
        if case .named(let name)? = branch, checkoutPath.split(whereSeparator: { "/\\".contains($0) }).last ?? "" == label {
            return ConsoleCheckoutTitle(title: name, role: .worktree)
        }
        return ConsoleCheckoutTitle(label: label, isMainCheckout: false, branch: branch)
    }

    private static func displayPath(_ path: String, on host: Host) -> String {
        guard !host.username.isEmpty else { return path }
        let homes = host.username == "root"
            ? ["/root"] : ["/Users/\(host.username)", "/home/\(host.username)"]
        return homes.lazy.map { RemoteHostPath.abbreviatingHome(path, home: $0) }.first { $0 != path } ?? path
    }
}

extension ConsoleWorkspaceBrowser {
    @MainActor
    package init(hosts: [Host], console: ConsoleStore, presentation: ConsoleListPresentationStore) {
        let filter = presentation.hostFilter
        let hosts = filter.isEmpty ? hosts : hosts.filter { filter.contains($0.id) }
        let groupStore = console.workspaceGroups
        let rowChanges = console.rowChanges
        let memory = console.workspaceMemory
        var agents = presentation.orderedAgents(in: console)
        var terminals = console.terminals
        var workspacesByHost = console.workspacesByHost
        var rememberedPanes: Set<ConsoleAgent.ID> = []
        let awaitingSnapshot = console.hostsAwaitingSnapshot
        let awaitingForeground = console.panesAwaitingForeground
        let recoveryGrace = console.recoveryGraceHostIDs
        let closing = console.deferredCloseHiddenIDs
        let links = Dictionary(
            hosts.map { host in
                (
                    host.id,
                    ConsoleWorkspaceEntry.Link(
                        console.hostStatuses[host.id],
                        isAwaitingSnapshot: awaitingSnapshot.contains(host.id),
                        hasStandingFailure: console.hostStandingFailures[host.id] != nil,
                        isInRecoveryGrace: recoveryGrace.contains(host.id))
                )
            },
            uniquingKeysWith: { first, _ in first })
        for host in hosts {
            let remembered = memory.workspaces(on: host)
            if console.hasCurrentListing(of: host.id) {
                let waiting = memory.agents(on: host.id).filter { last in
                    awaitingForeground.contains(last.id) && !closing.contains(last.id)
                        && !agents.contains { $0.id == last.id }
                }
                agents += waiting
                rememberedPanes.formUnion(waiting.map(\.id))
                guard let remembered else { continue }
                let checkouts = Dictionary(
                    remembered.map { ($0.id, $0.checkout) }, uniquingKeysWith: { first, _ in first })
                workspacesByHost[host.id] = workspacesByHost[host.id]?.map { workspace in
                    guard workspace.checkout == nil, let checkout = checkouts[workspace.id] ?? nil
                    else { return workspace }
                    return ConsoleWorkspace(
                        id: workspace.id, label: workspace.label, order: workspace.order, checkout: checkout,
                        launchDirectory: workspace.launchDirectory, leadID: workspace.leadID)
                }
                continue
            }
            workspacesByHost[host.id] = remembered
            let shown = Dictionary(
                agents.lazy.filter { $0.hostID == host.id }.map { ($0.id, $0) },
                uniquingKeysWith: { first, _ in first })
            let last = memory.agents(on: host.id).filter { !closing.contains($0.id) }
            let lastIDs = Set(last.map(\.id))
            agents = agents.filter { $0.hostID != host.id || !lastIDs.contains($0.id) }
                + last.map { agent in
                    if let shown = shown[agent.id] { return shown }
                    guard links[host.id] == .offline else { return agent }
                    var quiet = agent
                    quiet.agent.status = .unknown
                    return quiet
                }
            rememberedPanes.formUnion(lastIDs.filter { shown[$0] == nil })
            let live = Set(terminals.lazy.filter { $0.hostID == host.id }.map(\.id))
            let missing = memory.terminals(on: host.id).filter { !live.contains($0.id) }
            terminals += missing
            rememberedPanes.formUnion(
                missing.map { .init(hostID: host.id, paneID: $0.paneID) }.filter { shown[$0] == nil })
        }
        self.init(
            hosts: hosts,
            agents: agents,
            terminals: terminals,
            workspacesByHost: workspacesByHost,
            savedStructures: console.savedWorkspaceStructures,
            links: links,
            groups: groupStore.groups,
            collapsedGroupIDs: groupStore.collapsedGroupIDs,
            pinnedWorkspaceRanks: console.workspacePins.ranksSnapshot(),
            pinnedPaneRanks: console.pins.ranksSnapshot(),
            rememberedPanes: rememberedPanes,
            isHostFiltered: !filter.isEmpty,
            directory: { console.coreProjection(on: $0.hostID)?.desktopWorkspacePath($0.workspaceID) },
            branch: { path, agents, host in
                rowChanges.branch(at: path, for: agents)
                    ?? memory.branch(on: host, atCheckoutPath: path)
                    ?? console.savedBranch(on: host.id, atCheckoutPath: path)
            })
    }
}
