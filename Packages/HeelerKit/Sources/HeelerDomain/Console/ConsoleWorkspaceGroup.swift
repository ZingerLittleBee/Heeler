import Foundation
import Observation
import HeelerCore
import HeelerChatCore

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
    /// Sibling checkout Workspace ids recorded alongside each repository
    /// stand-in key (`repository:<repoKey>`), so reassigning or removing any
    /// linked worktree atomically moves or removes every checkout of that
    /// repository on the Host (including closed or Agents-only checkouts).
    package var repoMembers: [ConsoleWorkspaceSection.ID: Set<ConsoleWorkspaceSection.ID>]

    package init(
        id: UUID = UUID(),
        name: String,
        hostIDs: Set<Host.ID>,
        workspaceIDs: Set<ConsoleWorkspaceSection.ID> = [],
        repoMembers: [ConsoleWorkspaceSection.ID: Set<ConsoleWorkspaceSection.ID>] = [:]
    ) {
        self.id = id
        self.name = name
        self.hostIDs = hostIDs
        self.workspaceIDs = workspaceIDs
        self.repoMembers = repoMembers
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, hostIDs, workspaceIDs, repoMembers
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        hostIDs = try container.decode(Set<Host.ID>.self, forKey: .hostIDs)
        workspaceIDs = try container.decode(Set<ConsoleWorkspaceSection.ID>.self, forKey: .workspaceIDs)
        repoMembers =
            try container.decodeIfPresent(
                [ConsoleWorkspaceSection.ID: Set<ConsoleWorkspaceSection.ID>].self,
                forKey: .repoMembers) ?? [:]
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
    /// repository stand-in first when present (so repository membership stays
    /// unified across main checkouts and linked worktrees), then the card's
    /// primary Workspace and each linked worktree.
    package var groupMemberIDs: [ConsoleWorkspaceSection.ID] {
        var result: [ConsoleWorkspaceSection.ID] = []
        var seen: Set<ConsoleWorkspaceSection.ID> = []
        if let repoKey = primary.checkout?.repoKey {
            let repoID = ConsoleWorkspaceSection.ID(
                hostID: primary.id.hostID,
                workspaceID: ConsoleListPresentationStore.repositoryWorkspaceID(repoKey))
            if seen.insert(repoID).inserted {
                result.append(repoID)
            }
        }
        if seen.insert(primary.id).inserted {
            result.append(primary.id)
        }
        for section in nested where seen.insert(section.id).inserted {
            result.append(section.id)
        }
        return result
    }
}

/// One Workspace entry offered in the Manage / New Workspace Group sheet.
package struct ConsoleWorkspaceGroupChoice: Identifiable, Hashable, Sendable {
    package let id: ConsoleWorkspaceSection.ID
    package let title: String
    package let subtitle: String?
    package let memberIDs: [ConsoleWorkspaceSection.ID]

    package init(
        id: ConsoleWorkspaceSection.ID,
        title: String,
        subtitle: String?,
        memberIDs: [ConsoleWorkspaceSection.ID]
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.memberIDs = memberIDs
    }

    /// Resolves `preselected` against collapsed `liveChoices`, deduplicating by
    /// overlapping `memberIDs` so opening New Group from a linked worktree in
    /// Terminals or from a closed-main repository card in Agents selects the
    /// collapsed repository entry instead of inserting a duplicate row.
    package static func resolvingAvailableChoices(
        _ liveChoices: [Self],
        preselected: Self?
    ) -> (choices: [Self], preselectedID: ConsoleWorkspaceSection.ID?) {
        guard let preselected else { return (liveChoices, nil) }
        var preselectedMembers = Set(preselected.memberIDs)
        preselectedMembers.insert(preselected.id)

        if let index = liveChoices.firstIndex(where: { choice in
            if choice.id == preselected.id { return true }
            var choiceMembers = Set(choice.memberIDs)
            choiceMembers.insert(choice.id)
            return !choiceMembers.isDisjoint(with: preselectedMembers)
        }) {
            var resolved = liveChoices
            let existing = resolved[index]
            var mergedMembers = existing.memberIDs
            var seen = Set(mergedMembers)
            for member in preselected.memberIDs where seen.insert(member).inserted {
                mergedMembers.append(member)
            }
            if mergedMembers.count != existing.memberIDs.count {
                resolved[index] = Self(
                    id: existing.id,
                    title: existing.title,
                    subtitle: existing.subtitle,
                    memberIDs: mergedMembers)
            }
            return (resolved, existing.id)
        }
        return ([preselected] + liveChoices, preselected.id)
    }

    /// Collects all known live and saved Workspaces for a Host's Server
    /// records, collapsing linked worktrees of the same repository on a Server
    /// into one entry so assigning it covers the whole repository card.
    @MainActor
    package static func choices(for hostIDs: [Host.ID], console: ConsoleStore) -> [Self] {
        choices(
            for: hostIDs,
            workspacesByHost: console.workspacesByHost,
            agents: console.chatDisplayAgents,
            savedStructures: console.savedWorkspaceStructures,
            terminals: console.terminals)
    }

    package static func choices(
        for hostIDs: [Host.ID],
        workspacesByHost: [Host.ID: [ConsoleWorkspace]],
        agents: [ConsoleAgent],
        savedStructures: [Host.ID: [ChatCachedWorkspace]],
        terminals: [ConsoleTerminal]
    ) -> [Self] {
        let hostSet = Set(hostIDs)
        var result: [Self] = []

        for hostID in hostIDs {
            var order: [String] = []
            var seen: Set<String> = []
            var labelByID: [String: String] = [:]
            var checkoutByID: [String: RepositoryCheckout] = [:]
            var directoryByID: [String: String] = [:]

            func record(
                workspaceID: String,
                label: String?,
                checkout: RepositoryCheckout?,
                directory: String?
            ) {
                guard !workspaceID.isEmpty else { return }
                if seen.insert(workspaceID).inserted {
                    order.append(workspaceID)
                }
                if labelByID[workspaceID] == nil,
                    let trimmed = label?.trimmingCharacters(in: .whitespacesAndNewlines),
                    !trimmed.isEmpty
                {
                    labelByID[workspaceID] = trimmed
                }
                if checkoutByID[workspaceID] == nil, let checkout {
                    checkoutByID[workspaceID] = checkout
                }
                if directoryByID[workspaceID] == nil,
                    let dir = directory?.trimmingCharacters(in: .whitespacesAndNewlines),
                    !dir.isEmpty
                {
                    directoryByID[workspaceID] = dir
                }
            }

            let openWorkspaces = (workspacesByHost[hostID] ?? []).sorted { $0.order < $1.order }
            for ws in openWorkspaces {
                record(workspaceID: ws.id, label: ws.label, checkout: ws.checkout, directory: ws.launchDirectory)
            }
            for agent in agents where agent.hostID == hostID {
                record(
                    workspaceID: agent.agent.workspaceID,
                    label: agent.workspaceLabel,
                    checkout: agent.repositoryCheckout,
                    directory: agent.directory)
            }
            for saved in savedStructures[hostID] ?? [] {
                record(workspaceID: saved.id, label: saved.label, checkout: saved.checkout, directory: nil)
            }
            for terminal in terminals where terminal.hostID == hostID {
                record(
                    workspaceID: terminal.workspaceID,
                    label: terminal.workspaceLabel,
                    checkout: nil,
                    directory: terminal.displayCwd)
            }

            var emittedRepos: Set<String> = []
            var repoWorkspaces: [String: [String]] = [:]
            for wsID in order {
                if let repoKey = checkoutByID[wsID]?.repoKey {
                    repoWorkspaces[repoKey, default: []].append(wsID)
                }
            }

            for wsID in order {
                if let checkout = checkoutByID[wsID] {
                    guard emittedRepos.insert(checkout.repoKey).inserted else { continue }
                    let groupedIDs = repoWorkspaces[checkout.repoKey] ?? [wsID]
                    let hasLinkedWorktree = groupedIDs.contains { checkoutByID[$0]?.isLinkedWorktree == true }
                    let primaryID = groupedIDs.first { checkoutByID[$0]?.isLinkedWorktree != true } ?? wsID
                    let repoMember = ConsoleWorkspaceSection.ID(
                        hostID: hostID,
                        workspaceID: ConsoleListPresentationStore.repositoryWorkspaceID(checkout.repoKey))
                    let primaryMember = ConsoleWorkspaceSection.ID(hostID: hostID, workspaceID: primaryID)
                    var members: [ConsoleWorkspaceSection.ID] = [repoMember]
                    var memberSeen: Set<ConsoleWorkspaceSection.ID> = [repoMember]
                    if memberSeen.insert(primaryMember).inserted {
                        members.append(primaryMember)
                    }
                    for memberWS in groupedIDs {
                        let member = ConsoleWorkspaceSection.ID(hostID: hostID, workspaceID: memberWS)
                        if memberSeen.insert(member).inserted {
                            members.append(member)
                        }
                    }
                    let title: String =
                        if hasLinkedWorktree {
                            checkout.repoName.isEmpty
                                ? (labelByID[primaryID] ?? primaryID)
                                : checkout.repoName
                        } else {
                            labelByID[primaryID]
                                ?? (checkout.repoName.isEmpty ? primaryID : checkout.repoName)
                        }
                    let subtitle: String? =
                        groupedIDs.count > 1
                        ? String(localized: "\(groupedIDs.count) checkouts")
                        : directoryByID[primaryID] ?? checkout.repoRoot
                    result.append(Self(
                        id: primaryMember,
                        title: title,
                        subtitle: subtitle,
                        memberIDs: members))
                } else {
                    let sectionID = ConsoleWorkspaceSection.ID(hostID: hostID, workspaceID: wsID)
                    let title = labelByID[wsID] ?? wsID
                    result.append(Self(
                        id: sectionID,
                        title: title,
                        subtitle: directoryByID[wsID],
                        memberIDs: [sectionID]))
                }
            }
        }

        var seenChoiceIDs: Set<ConsoleWorkspaceSection.ID> = []
        return result.filter { hostSet.contains($0.id.hostID) && seenChoiceIDs.insert($0.id).inserted }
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
        createGroup(
            name: name,
            hostIDs: hostIDs,
            memberGroups: workspaceIDs.isEmpty ? [] : [workspaceIDs])
    }

    @discardableResult
    package func createGroup(
        name: String,
        hostIDs: [Host.ID],
        memberGroups: [[ConsoleWorkspaceSection.ID]]
    ) -> ConsoleWorkspaceGroup? {
        guard let normalized = ConsoleWorkspaceGroup.normalizedName(name), !hostIDs.isEmpty else {
            return nil
        }
        let hostSet = Set(hostIDs)
        var allMembers: Set<ConsoleWorkspaceSection.ID> = []
        var repoMembers: [ConsoleWorkspaceSection.ID: Set<ConsoleWorkspaceSection.ID>] = [:]
        for unit in memberGroups where !unit.isEmpty {
            let expanded = expandRepositoryMembers(of: Set(unit), on: hostIDs)
            removeMembersLocked(expanded, on: hostIDs)
            allMembers.formUnion(expanded)
            Self.recordRepoMembership(for: expanded, into: &repoMembers)
        }
        let created = ConsoleWorkspaceGroup(
            name: normalized,
            hostIDs: hostSet,
            workspaceIDs: allMembers,
            repoMembers: repoMembers)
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

    /// Assigns `workspaceIDs` to `groupID`, removing them (and any sibling
    /// checkouts previously associated with the same repository on that Host)
    /// from any other group on the same Host so a Workspace or repository
    /// belongs to at most one group per Host.
    package func assign(
        _ workspaceIDs: [ConsoleWorkspaceSection.ID],
        to groupID: ConsoleWorkspaceGroup.ID,
        hostIDs: [Host.ID]
    ) {
        guard !workspaceIDs.isEmpty,
            let targetIndex = groups.firstIndex(where: { $0.id == groupID })
        else { return }
        let effectiveHostIDs = hostIDs.isEmpty ? Array(groups[targetIndex].hostIDs) : hostIDs
        let expanded = expandRepositoryMembers(of: Set(workspaceIDs), on: effectiveHostIDs)
        removeMembersLocked(expanded, on: effectiveHostIDs, excluding: groupID)
        groups[targetIndex].hostIDs.formUnion(effectiveHostIDs)
        groups[targetIndex].workspaceIDs.formUnion(expanded)
        Self.recordRepoMembership(for: expanded, into: &groups[targetIndex].repoMembers)
        persistGroups()
    }

    /// Removes `workspaceIDs` (and any sibling checkouts previously associated
    /// with the same repository on that Host) from any group on the Host.
    package func remove(
        _ workspaceIDs: [ConsoleWorkspaceSection.ID],
        fromGroupsOn hostIDs: [Host.ID]
    ) {
        guard !workspaceIDs.isEmpty else { return }
        let expanded = expandRepositoryMembers(of: Set(workspaceIDs), on: hostIDs)
        let changed = removeMembersLocked(expanded, on: hostIDs)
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

    private func expandRepositoryMembers(
        of memberSet: Set<ConsoleWorkspaceSection.ID>,
        on hostIDs: [Host.ID]
    ) -> Set<ConsoleWorkspaceSection.ID> {
        var expanded = memberSet
        var grew = true
        while grew {
            grew = false
            for group in groups {
                guard hostIDs.isEmpty || group.belongs(to: hostIDs) else { continue }
                for (repoID, siblings) in group.repoMembers {
                    if expanded.contains(repoID) || !expanded.isDisjoint(with: siblings) {
                        let before = expanded.count
                        expanded.insert(repoID)
                        expanded.formUnion(siblings)
                        if expanded.count != before {
                            grew = true
                        }
                    }
                }
            }
        }
        return expanded
    }

    private static func recordRepoMembership(
        for memberSet: Set<ConsoleWorkspaceSection.ID>,
        into repoMembers: inout [ConsoleWorkspaceSection.ID: Set<ConsoleWorkspaceSection.ID>]
    ) {
        let repoIDs = memberSet.filter {
            ConsoleListPresentationStore.isRepositoryWorkspaceID($0.workspaceID)
        }
        guard repoIDs.count == 1, let repoID = repoIDs.first else { return }
        let siblings = memberSet.filter { $0.hostID == repoID.hostID && $0 != repoID }
        guard !siblings.isEmpty else { return }
        repoMembers[repoID, default: []].formUnion(siblings)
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
            if !groups[index].repoMembers.isEmpty {
                var updated = groups[index].repoMembers
                for (repoID, siblings) in groups[index].repoMembers {
                    if memberSet.contains(repoID) {
                        updated.removeValue(forKey: repoID)
                        changed = true
                    } else {
                        let remaining = siblings.subtracting(memberSet)
                        if remaining.count != siblings.count {
                            changed = true
                            if remaining.isEmpty {
                                updated.removeValue(forKey: repoID)
                            } else {
                                updated[repoID] = remaining
                            }
                        }
                    }
                }
                groups[index].repoMembers = updated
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
