import Foundation
import Observation
import HeelerCore

/// A user-defined folder that organizes Workspaces belonging to one Host
/// (across all Server records of that Host per ADR 0047).
package struct ConsoleWorkspaceGroup: Identifiable, Equatable, Codable, Sendable {
    package let id: UUID
    package var name: String
    /// Catalog Server record ids of the Host that owns this group. Holding
    /// every Server id keeps the group intact across Host renames and
    /// multi-Server Hosts, matching `ConsoleListPresentationStore.hostFilter`.
    package var hostIDs: Set<Host.ID>
    /// Workspaces assigned to this group. Each Workspace belongs to at most
    /// one group on its Host.
    package var workspaceIDs: Set<ConsoleWorkspaceSection.ID>

    package init(
        id: UUID = UUID(),
        name: String,
        hostIDs: Set<Host.ID>,
        workspaceIDs: Set<ConsoleWorkspaceSection.ID> = []
    ) {
        self.id = id
        self.name = name
        self.hostIDs = hostIDs
        self.workspaceIDs = workspaceIDs
    }

    /// Trims surrounding whitespace; returns nil when blank.
    package static func normalizedName(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Whether this group belongs to the Host whose Servers have `serverIDs`.
    package func belongs(to serverIDs: [Host.ID]) -> Bool {
        !hostIDs.isDisjoint(with: serverIDs)
    }

    /// Partitions one Host's items into custom groups (in stored group order,
    /// omitting groups that have no items to show) and remaining ungrouped
    /// items. Each item provides prioritized member keys (e.g. primary
    /// Workspace first, repository stand-in second, nested worktrees next).
    package static func partition<Item>(
        _ items: [Item],
        hostIDs: [Host.ID],
        groups: [ConsoleWorkspaceGroup],
        memberIDs: (Item) -> [ConsoleWorkspaceSection.ID]
    ) -> (grouped: [(group: ConsoleWorkspaceGroup, items: [Item])], ungrouped: [Item]) {
        let hostGroups = groups.filter { $0.belongs(to: hostIDs) }
        guard !hostGroups.isEmpty else { return ([], items) }

        var buckets: [ConsoleWorkspaceGroup.ID: [Item]] = [:]
        var ungrouped: [Item] = []
        for item in items {
            let keys = memberIDs(item)
            if let matched = match(memberIDs: keys, in: hostGroups) {
                buckets[matched.id, default: []].append(item)
            } else {
                ungrouped.append(item)
            }
        }
        let grouped = hostGroups.compactMap { group -> (group: ConsoleWorkspaceGroup, items: [Item])? in
            guard let members = buckets[group.id], !members.isEmpty else { return nil }
            return (group, members)
        }
        return (grouped, ungrouped)
    }

    /// Finds the first group matching the highest-priority member key.
    package static func match(
        memberIDs: [ConsoleWorkspaceSection.ID],
        in hostGroups: [ConsoleWorkspaceGroup]
    ) -> ConsoleWorkspaceGroup? {
        for key in memberIDs {
            if let group = hostGroups.first(where: { $0.workspaceIDs.contains(key) }) {
                return group
            }
        }
        return nil
    }
}

/// One user-defined Workspace group projected inside a Host section of the
/// Agents tab's By Host & Workspace presentation.
package struct ConsoleWorkspaceGroupSection: Identifiable, Equatable, Sendable {
    package let id: ConsoleWorkspaceGroup.ID
    package let name: String
    package let hostIDs: [Host.ID]
    package let cards: [ConsoleWorkspaceCard]
    package let isCollapsed: Bool

    package var agents: [ConsoleAgent] { cards.flatMap(\.agents) }
    package var statusCounts: ConsoleHostAgentStatusCounts { .init(agents: agents) }
    package var visibleAgentIDs: [ConsoleAgent.ID] {
        isCollapsed ? [] : cards.flatMap(\.visibleAgentIDs)
    }

    package var accessibilityValue: String {
        let count = agents.count == 1 ? String(localized: "1 Agent") : String(localized: "\(agents.count) Agents")
        return [
            count,
            isCollapsed ? String(localized: "Collapsed") : String(localized: "Expanded"),
            ConsoleHostSectionHeaderPresentation.statusText(items: statusCounts.items),
        ]
        .compactMap { $0 }
        .joined(separator: ", ")
    }

    package init(
        id: ConsoleWorkspaceGroup.ID,
        name: String,
        hostIDs: [Host.ID],
        cards: [ConsoleWorkspaceCard],
        isCollapsed: Bool
    ) {
        self.id = id
        self.name = name
        self.hostIDs = hostIDs
        self.cards = cards
        self.isCollapsed = isCollapsed
    }
}

/// One Host section in the Agents tab's By Host & Workspace presentation:
/// carries the Host's header state along with its custom Workspace groups and
/// remaining ungrouped Workspace cards.
package struct ConsoleHostWorkspaceSection: Identifiable, Equatable {
    package let host: ConsoleHostSection
    package let workspaceGroups: [ConsoleWorkspaceGroupSection]
    package let ungroupedCards: [ConsoleWorkspaceCard]

    package var id: Host.ID { host.id }
    package var hostID: Host.ID { host.hostID }
    package var hostIDs: [Host.ID] { host.hostIDs }
    package var hostName: String { host.hostName }
    package var isCollapsed: Bool { host.isCollapsed }

    package var allCards: [ConsoleWorkspaceCard] {
        workspaceGroups.flatMap(\.cards) + ungroupedCards
    }

    package var visibleAgentIDs: [ConsoleAgent.ID] {
        guard !isCollapsed else { return [] }
        return workspaceGroups.flatMap(\.visibleAgentIDs)
            + ungroupedCards.flatMap(\.visibleAgentIDs)
    }

    package init(
        host: ConsoleHostSection,
        workspaceGroups: [ConsoleWorkspaceGroupSection],
        ungroupedCards: [ConsoleWorkspaceCard]
    ) {
        self.host = host
        self.workspaceGroups = workspaceGroups
        self.ungroupedCards = ungroupedCards
    }
}

extension ConsoleWorkspaceCard {
    /// Prioritized identifiers for per-Host Workspace group membership: the
    /// card's primary Workspace first, its repository stand-in second (so
    /// membership survives closing the main checkout while linked worktrees
    /// remain open), and then each linked worktree.
    package var groupMemberIDs: [ConsoleWorkspaceSection.ID] {
        var result: [ConsoleWorkspaceSection.ID] = [primary.id]
        var seen: Set<ConsoleWorkspaceSection.ID> = [primary.id]
        if let repoKey = primary.checkout?.repoKey {
            let repoID = ConsoleWorkspaceSection.ID(
                hostID: primary.id.hostID,
                workspaceID: ConsoleListPresentationStore.repositoryWorkspaceID(repoKey))
            if seen.insert(repoID).inserted {
                result.append(repoID)
            }
        }
        for section in nested where seen.insert(section.id).inserted {
            result.append(section.id)
        }
        return result
    }
}

/// Persists user-defined per-Host Workspace groups and their collapse state.
/// Shared by the Agents tab (`By Host & Workspace`) and the Terminals tab
/// (`By Host`) so grouping a Workspace organizes both views consistently.
@MainActor
@Observable
package final class ConsoleWorkspaceGroupStore {
    private static let groupsDefaultsKey = "console-list.workspace-groups"
    private static let collapsedGroupsDefaultsKey = "console-list.collapsed-workspace-groups"

    package private(set) var groups: [ConsoleWorkspaceGroup]
    package private(set) var collapsedGroupIDs: Set<ConsoleWorkspaceGroup.ID>
    package private(set) var revision: UInt64 = 0

    // UserDefaults is documented thread-safe; Sendable modulo that promise.
    @ObservationIgnored private nonisolated(unsafe) let defaults: UserDefaults

    package init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        groups = defaults.data(forKey: Self.groupsDefaultsKey)
            .flatMap { try? JSONDecoder().decode([ConsoleWorkspaceGroup].self, from: $0) } ?? []
        collapsedGroupIDs = Set(
            (defaults.stringArray(forKey: Self.collapsedGroupsDefaultsKey) ?? [])
                .compactMap(UUID.init(uuidString:)))
    }

    package func groups(for hostIDs: [Host.ID]) -> [ConsoleWorkspaceGroup] {
        groups.filter { $0.belongs(to: hostIDs) }
    }

    package func group(with id: ConsoleWorkspaceGroup.ID) -> ConsoleWorkspaceGroup? {
        groups.first { $0.id == id }
    }

    package func group(
        containing memberIDs: [ConsoleWorkspaceSection.ID],
        on hostIDs: [Host.ID]
    ) -> ConsoleWorkspaceGroup? {
        ConsoleWorkspaceGroup.match(memberIDs: memberIDs, in: groups(for: hostIDs))
    }

    @discardableResult
    package func createGroup(
        name: String,
        hostIDs: [Host.ID],
        workspaceIDs: [ConsoleWorkspaceSection.ID] = []
    ) -> ConsoleWorkspaceGroup? {
        guard let normalized = ConsoleWorkspaceGroup.normalizedName(name), !hostIDs.isEmpty else {
            return nil
        }
        let hostSet = Set(hostIDs)
        let memberSet = Set(workspaceIDs)
        if !memberSet.isEmpty {
            removeMembersLocked(memberSet, on: hostIDs)
        }
        let created = ConsoleWorkspaceGroup(name: normalized, hostIDs: hostSet, workspaceIDs: memberSet)
        groups.append(created)
        persistGroups()
        return created
    }

    @discardableResult
    package func renameGroup(_ id: ConsoleWorkspaceGroup.ID, to name: String) -> Bool {
        guard let normalized = ConsoleWorkspaceGroup.normalizedName(name),
            let index = groups.firstIndex(where: { $0.id == id })
        else { return false }
        guard groups[index].name != normalized else { return true }
        groups[index].name = normalized
        persistGroups()
        return true
    }

    package func deleteGroup(_ id: ConsoleWorkspaceGroup.ID) {
        let removedGroup = groups.contains { $0.id == id }
        let removedCollapse = collapsedGroupIDs.remove(id) != nil
        guard removedGroup || removedCollapse else { return }
        if removedGroup {
            groups.removeAll { $0.id == id }
            persistGroups()
        }
        if removedCollapse {
            persistCollapsedGroups()
        }
    }

    /// Assigns `workspaceIDs` to `groupID`, removing them from any other group
    /// on the same Host so a Workspace belongs to at most one group per Host.
    package func assign(
        _ workspaceIDs: [ConsoleWorkspaceSection.ID],
        to groupID: ConsoleWorkspaceGroup.ID,
        hostIDs: [Host.ID]
    ) {
        guard !workspaceIDs.isEmpty,
            let targetIndex = groups.firstIndex(where: { $0.id == groupID })
        else { return }
        let memberSet = Set(workspaceIDs)
        let effectiveHostIDs = hostIDs.isEmpty ? Array(groups[targetIndex].hostIDs) : hostIDs
        removeMembersLocked(memberSet, on: effectiveHostIDs, excluding: groupID)
        groups[targetIndex].hostIDs.formUnion(effectiveHostIDs)
        groups[targetIndex].workspaceIDs.formUnion(memberSet)
        persistGroups()
    }

    /// Removes `workspaceIDs` from any group on the Host.
    package func remove(
        _ workspaceIDs: [ConsoleWorkspaceSection.ID],
        fromGroupsOn hostIDs: [Host.ID]
    ) {
        guard !workspaceIDs.isEmpty else { return }
        let changed = removeMembersLocked(Set(workspaceIDs), on: hostIDs)
        if changed {
            persistGroups()
        }
    }

    package func isCollapsed(_ id: ConsoleWorkspaceGroup.ID) -> Bool {
        collapsedGroupIDs.contains(id)
    }

    package func toggleCollapsed(_ id: ConsoleWorkspaceGroup.ID) {
        if !collapsedGroupIDs.insert(id).inserted {
            collapsedGroupIDs.remove(id)
        }
        persistCollapsedGroups()
    }

    package func moveGroups(
        on hostIDs: [Host.ID],
        fromOffsets source: IndexSet,
        toOffset destination: Int
    ) {
        let matchingIndices = groups.indices.filter { groups[$0].belongs(to: hostIDs) }
        guard !matchingIndices.isEmpty else { return }
        var reordered = matchingIndices.map { groups[$0] }
        let moving = source.sorted().compactMap { index -> ConsoleWorkspaceGroup? in
            reordered.indices.contains(index) ? reordered[index] : nil
        }
        guard !moving.isEmpty else { return }
        let removedBeforeDestination = source.filter { $0 < destination }.count
        for index in source.sorted(by: >) where reordered.indices.contains(index) {
            reordered.remove(at: index)
        }
        let clampedDestination = min(max(0, destination - removedBeforeDestination), reordered.count)
        reordered.insert(contentsOf: moving, at: clampedDestination)
        for (slot, group) in zip(matchingIndices, reordered) {
            groups[slot] = group
        }
        persistGroups()
    }

    @discardableResult
    private func removeMembersLocked(
        _ memberSet: Set<ConsoleWorkspaceSection.ID>,
        on hostIDs: [Host.ID],
        excluding excludedID: ConsoleWorkspaceGroup.ID? = nil
    ) -> Bool {
        var changed = false
        for index in groups.indices {
            if groups[index].id == excludedID { continue }
            guard hostIDs.isEmpty || groups[index].belongs(to: hostIDs) else { continue }
            let before = groups[index].workspaceIDs.count
            groups[index].workspaceIDs.subtract(memberSet)
            if groups[index].workspaceIDs.count != before {
                changed = true
            }
        }
        return changed
    }

    private func persistGroups() {
        revision &+= 1
        if groups.isEmpty {
            defaults.removeObject(forKey: Self.groupsDefaultsKey)
        } else {
            defaults.set(try? JSONEncoder().encode(groups), forKey: Self.groupsDefaultsKey)
        }
    }

    private func persistCollapsedGroups() {
        revision &+= 1
        if collapsedGroupIDs.isEmpty {
            defaults.removeObject(forKey: Self.collapsedGroupsDefaultsKey)
        } else {
            defaults.set(
                collapsedGroupIDs.map(\.uuidString).sorted(),
                forKey: Self.collapsedGroupsDefaultsKey)
        }
    }
}
