import Foundation
import Observation
import HeelerCore
import HeelerChatCore

package struct ConsoleWorkspaceGroup: Identifiable, Equatable, Codable, Sendable {
    package let id: UUID
    package var name: String
    package var hostIDs: Set<Host.ID>
    package var workspaceIDs: Set<ConsoleWorkspaceSection.ID>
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

    package static func normalizedName(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    package func belongs(to serverIDs: [Host.ID]) -> Bool {
        !hostIDs.isDisjoint(with: serverIDs)
    }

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

package struct ConsoleDisplayedGroup: Equatable {
    package let id: ConsoleWorkspaceGroup.ID
    package let name: String
    package let isAutomatic: Bool

    package init(id: ConsoleWorkspaceGroup.ID, name: String, isAutomatic: Bool) {
        self.id = id
        self.name = name
        self.isAutomatic = isAutomatic
    }
}

package struct ConsoleWorkspaceGroupChoice: Equatable {
    package let selected: ConsoleDisplayedGroup?
    package let offersNoGroup: Bool

    package init(stored: ConsoleWorkspaceGroup?, byLead: ConsoleDisplayedGroup?) {
        if let stored {
            selected = ConsoleDisplayedGroup(id: stored.id, name: stored.name, isAutomatic: false)
            offersNoGroup = true
        } else if let byLead {
            selected = byLead.isAutomatic ? nil : byLead
            offersNoGroup = false
        } else {
            selected = nil
            offersNoGroup = true
        }
    }
}

@MainActor
@Observable
package final class ConsoleWorkspaceGroupStore {
    private static let groupsDefaultsKey = "console-list.workspace-groups"
    private static let collapsedGroupsDefaultsKey = "console-list.collapsed-workspace-groups"

    package private(set) var groups: [ConsoleWorkspaceGroup]
    package private(set) var storedCollapsedGroupIDs: Set<ConsoleWorkspaceGroup.ID>
    package private(set) var collapsedAutomaticGroupIDs: Set<ConsoleWorkspaceGroup.ID> = []

    package var collapsedGroupIDs: Set<ConsoleWorkspaceGroup.ID> {
        storedCollapsedGroupIDs.union(collapsedAutomaticGroupIDs)
    }

    package private(set) var isAwaitingProtectedData = false

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let isProtectedDataAvailable: @MainActor () -> Bool

    package init(
        defaults: UserDefaults = .standard,
        isProtectedDataAvailable: @escaping @MainActor () -> Bool = { ProtectedData.isAvailable }
    ) {
        self.defaults = defaults
        self.isProtectedDataAvailable = isProtectedDataAvailable
        groups = Self.savedGroups(in: defaults)
        storedCollapsedGroupIDs = Self.savedCollapsedGroupIDs(in: defaults)
        isAwaitingProtectedData =
            defaults.data(forKey: Self.groupsDefaultsKey) == nil && !isProtectedDataAvailable()
    }

    @discardableResult
    package func reloadIfAwaitingProtectedData() -> Bool {
        guard isAwaitingProtectedData, isProtectedDataAvailable() else { return false }
        isAwaitingProtectedData = false
        groups = Self.savedGroups(in: defaults)
        storedCollapsedGroupIDs = Self.savedCollapsedGroupIDs(in: defaults)
        return true
    }

    private static func savedGroups(in defaults: UserDefaults) -> [ConsoleWorkspaceGroup] {
        defaults.data(forKey: groupsDefaultsKey)
            .flatMap { try? JSONDecoder().decode([ConsoleWorkspaceGroup].self, from: $0) } ?? []
    }

    private static func savedCollapsedGroupIDs(in defaults: UserDefaults) -> Set<ConsoleWorkspaceGroup.ID> {
        Set(
            (defaults.stringArray(forKey: collapsedGroupsDefaultsKey) ?? [])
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
        reloadIfAwaitingProtectedData()
        guard !isAwaitingProtectedData, let normalized = ConsoleWorkspaceGroup.normalizedName(name),
            !hostIDs.isEmpty
        else { return nil }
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
        let removedCollapse = storedCollapsedGroupIDs.remove(id) != nil
        guard removedGroup || removedCollapse else { return }
        if removedGroup {
            groups.removeAll { $0.id == id }
            persistGroups()
        }
        if removedCollapse {
            persistCollapsedGroups()
        }
    }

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

    package func place(
        _ workspaceIDs: [ConsoleWorkspaceSection.ID],
        in groupID: ConsoleWorkspaceGroup.ID?,
        hostIDs: [Host.ID]
    ) {
        if let groupID {
            assign(workspaceIDs, to: groupID, hostIDs: hostIDs)
        } else {
            remove(workspaceIDs, fromGroupsOn: hostIDs)
        }
        deleteEmptyGroups()
    }

    package func removeWorkspaceIDs(hostID: Host.ID) {
        reloadIfAwaitingProtectedData()
        let stale = groups.reduce(into: Set<ConsoleWorkspaceSection.ID>()) { stale, group in
            for members in [group.workspaceIDs] + group.repoMembers.values {
                stale.formUnion(
                    members.filter {
                        $0.hostID == hostID && !PinnedWorkspacesStore.isRepositoryKey($0.workspaceID)
                    })
            }
        }
        guard removeMembersLocked(stale, on: []) else { return }
        persistGroups()
        deleteEmptyGroups()
    }

    package func deleteEmptyGroups() {
        for group in groups where group.workspaceIDs.isEmpty {
            deleteGroup(group.id)
        }
    }

    package func isCollapsed(_ id: ConsoleWorkspaceGroup.ID) -> Bool {
        collapsedGroupIDs.contains(id)
    }

    package func toggleCollapsed(_ id: ConsoleWorkspaceGroup.ID) {
        guard groups.contains(where: { $0.id == id }) || storedCollapsedGroupIDs.contains(id) else {
            if !collapsedAutomaticGroupIDs.insert(id).inserted {
                collapsedAutomaticGroupIDs.remove(id)
            }
            return
        }
        if !storedCollapsedGroupIDs.insert(id).inserted {
            storedCollapsedGroupIDs.remove(id)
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
            PinnedWorkspacesStore.isRepositoryKey($0.workspaceID)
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
        if groups.isEmpty {
            defaults.removeObject(forKey: Self.groupsDefaultsKey)
        } else {
            defaults.set(try? JSONEncoder().encode(groups), forKey: Self.groupsDefaultsKey)
        }
    }

    private func persistCollapsedGroups() {
        if storedCollapsedGroupIDs.isEmpty {
            defaults.removeObject(forKey: Self.collapsedGroupsDefaultsKey)
        } else {
            defaults.set(
                storedCollapsedGroupIDs.map(\.uuidString).sorted(),
                forKey: Self.collapsedGroupsDefaultsKey)
        }
    }
}
