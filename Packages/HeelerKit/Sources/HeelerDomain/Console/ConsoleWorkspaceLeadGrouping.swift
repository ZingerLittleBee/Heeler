import CryptoKit
import Foundation
import HeelerCore

package struct ConsoleWorkspaceFolderPart<Item> {
    package let id: ConsoleWorkspaceGroup.ID
    package let name: String
    package let isAutomatic: Bool
    package let items: [Item]
    package let placedByLead: [Bool]
}

package enum ConsoleWorkspaceLeadGrouping {
    private enum Destination {
        case group(ConsoleWorkspaceGroup)
        case root(Int)
    }

    package static func partition<Item>(
        _ items: [Item],
        hostIDs: [Host.ID],
        groups: [ConsoleWorkspaceGroup],
        memberIDs: (Item) -> [ConsoleWorkspaceSection.ID],
        leadIDs: (Item) -> [ConsoleWorkspaceSection.ID],
        title: (Item) -> String
    ) -> (grouped: [ConsoleWorkspaceFolderPart<Item>], ungrouped: [Item]) {
        let hostGroups = groups.filter { $0.belongs(to: hostIDs) }
        let members = items.map(memberIDs)
        let leads = items.map(leadIDs)
        let userGroups = members.map { ConsoleWorkspaceGroup.match(memberIDs: $0, in: hostGroups) }
        let cluster = clusters(of: members)
        var nodeGroups: [Int: ConsoleWorkspaceGroup] = [:]
        for index in items.indices {
            if let group = userGroups[index], nodeGroups[cluster[index]] == nil {
                nodeGroups[cluster[index]] = group
            }
        }
        let parents = parents(members: members, leads: leads, cluster: cluster)

        var userBuckets: [ConsoleWorkspaceGroup.ID: [(index: Int, byLead: Bool)]] = [:]
        var autoRoots: Set<Int> = []
        var autoMembers: [Int: [Int]] = [:]
        var loose: [Int] = []
        for index in items.indices {
            if let group = userGroups[index] {
                userBuckets[group.id, default: []].append((index, false))
                continue
            }
            switch destination(of: cluster[index], parents: parents, nodeGroups: nodeGroups) {
            case .group(let group)?: userBuckets[group.id, default: []].append((index, true))
            case .root(let root)?:
                autoRoots.insert(root)
                autoMembers[root, default: []].append(index)
            case nil: loose.append(index)
            }
        }

        var folders = hostGroups.compactMap { group -> ConsoleWorkspaceFolderPart<Item>? in
            guard let placed = userBuckets[group.id], !placed.isEmpty else { return nil }
            return ConsoleWorkspaceFolderPart(
                id: group.id, name: group.name, isAutomatic: false,
                items: placed.map { items[$0.index] }, placedByLead: placed.map(\.byLead))
        }
        var folded: Set<Int> = []
        for root in autoRoots.sorted() {
            let indices = (autoMembers[root] ?? []) + items.indices.filter { cluster[$0] == root }
            folded.formUnion(indices)
            folders.append(
                ConsoleWorkspaceFolderPart(
                    id: automaticID(for: members[root].first),
                    name: title(items[root]), isAutomatic: true,
                    items: indices.sorted().map { items[$0] },
                    placedByLead: indices.map { _ in true }))
        }
        return (folders, loose.filter { !folded.contains($0) }.map { items[$0] })
    }

    package static func leadRoots(
        members: [[ConsoleWorkspaceSection.ID]], leads: [[ConsoleWorkspaceSection.ID]],
        hasCard: (Int) -> Bool
    ) -> [Int: Int] {
        let parents = parents(members: members, leads: leads, cluster: Array(members.indices))
        var roots: [Int: Int] = [:]
        for start in members.indices where hasCard(start) {
            var seen: Set<Int> = [start]
            var current = start
            var nearest: Int?
            var closed = true
            while let next = parents[current] {
                guard seen.insert(next).inserted else {
                    closed = false
                    break
                }
                if hasCard(next) { nearest = next }
                current = next
            }
            if closed, let nearest { roots[start] = nearest }
        }
        return roots
    }

    package static func automaticID(for member: ConsoleWorkspaceSection.ID?) -> ConsoleWorkspaceGroup.ID {
        let key = member.map { "\($0.hostID.uuidString)/\($0.workspaceID)" } ?? ""
        var bytes = Array(SHA256.hash(data: Data("heeler-auto-group/\(key)".utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(
            uuid: (
                bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
            ))
    }

    private static func clusters(of members: [[ConsoleWorkspaceSection.ID]]) -> [Int] {
        var representative = Array(members.indices)
        func find(_ index: Int) -> Int {
            var root = index
            while representative[root] != root { root = representative[root] }
            return root
        }
        var first: [ConsoleWorkspaceSection.ID: Int] = [:]
        for (index, ids) in members.enumerated() {
            for id in ids {
                guard let seen = first[id] else {
                    first[id] = index
                    continue
                }
                let (a, b) = (find(seen), find(index))
                if a != b { representative[max(a, b)] = min(a, b) }
            }
        }
        return members.indices.map(find)
    }

    private static func parents(
        members: [[ConsoleWorkspaceSection.ID]], leads: [[ConsoleWorkspaceSection.ID]], cluster: [Int]
    ) -> [Int: Int] {
        var owner: [ConsoleWorkspaceSection.ID: Int] = [:]
        var declared: [Int: Set<ConsoleWorkspaceSection.ID>] = [:]
        var hosts: [Int: Set<Host.ID>] = [:]
        for (index, ids) in members.enumerated() {
            for id in ids where owner[id] == nil { owner[id] = cluster[index] }
            declared[cluster[index], default: []].formUnion(leads[index])
            hosts[cluster[index], default: []].formUnion(ids.map(\.hostID))
        }
        var parents: [Int: Int] = [:]
        for (node, ids) in declared {
            let named = ids.filter { hosts[node]?.contains($0.hostID) == true && owner[$0] != node }
            guard named.count == 1, let target = named.first.flatMap({ owner[$0] }) else { continue }
            parents[node] = target
        }
        return parents
    }

    private static func destination(
        of start: Int, parents: [Int: Int], nodeGroups: [Int: ConsoleWorkspaceGroup]
    ) -> Destination? {
        var seen: Set<Int> = [start]
        var current = start
        while let next = parents[current] {
            guard seen.insert(next).inserted else { return nil }
            if let group = nodeGroups[next] { return .group(group) }
            current = next
        }
        return current == start ? nil : .root(current)
    }
}
