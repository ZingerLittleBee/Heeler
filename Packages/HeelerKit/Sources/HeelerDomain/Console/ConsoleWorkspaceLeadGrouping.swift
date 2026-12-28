import CryptoKit
import Foundation
import HeelerCore

package struct ConsoleWorkspaceFolderPart<Item> {
    package let id: ConsoleWorkspaceGroup.ID
    package let name: String
    package let isAutomatic: Bool
    package let items: [Item]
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
        leadIDs: (Item) -> [ConsoleWorkspaceSection.ID] = { _ in [] },
        title: (Item) -> String = { _ in "" }
    ) -> (grouped: [ConsoleWorkspaceFolderPart<Item>], ungrouped: [Item]) {
        let hostGroups = groups.filter { $0.belongs(to: hostIDs) }
        let members = items.map(memberIDs)
        let userGroups = members.map { ConsoleWorkspaceGroup.match(memberIDs: $0, in: hostGroups) }
        let parents = parents(members: members, leads: items.map(leadIDs))

        var userBuckets: [ConsoleWorkspaceGroup.ID: [Int]] = [:]
        var autoBuckets: [Int: [Int]] = [:]
        var loose: [Int] = []
        for index in items.indices {
            if let group = userGroups[index] {
                userBuckets[group.id, default: []].append(index)
                continue
            }
            switch destination(of: index, parents: parents, userGroups: userGroups) {
            case .group(let group)?: userBuckets[group.id, default: []].append(index)
            case .root(let root)?: autoBuckets[root, default: []].append(index)
            case nil: loose.append(index)
            }
        }

        var folders = hostGroups.compactMap { group -> ConsoleWorkspaceFolderPart<Item>? in
            guard let indices = userBuckets[group.id], !indices.isEmpty else { return nil }
            return ConsoleWorkspaceFolderPart(
                id: group.id, name: group.name, isAutomatic: false, items: indices.map { items[$0] })
        }
        for root in autoBuckets.keys.sorted() {
            let indices = (autoBuckets[root] ?? []) + [root]
            folders.append(
                ConsoleWorkspaceFolderPart(
                    id: automaticID(for: members[root].first),
                    name: title(items[root]), isAutomatic: true,
                    items: indices.sorted().map { items[$0] }))
        }
        let roots = Set(autoBuckets.keys)
        return (folders, loose.filter { !roots.contains($0) }.map { items[$0] })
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

    private static func parents(
        members: [[ConsoleWorkspaceSection.ID]], leads: [[ConsoleWorkspaceSection.ID]]
    ) -> [Int?] {
        var owner: [ConsoleWorkspaceSection.ID: Int] = [:]
        for (index, ids) in members.enumerated() {
            for id in ids where owner[id] == nil { owner[id] = index }
        }
        return leads.enumerated().map { index, declared in
            let hosts = Set(members[index].map(\.hostID))
            let targets = Set(declared.filter { hosts.contains($0.hostID) }.compactMap { owner[$0] }.filter { $0 != index })
            return targets.count == 1 ? targets.first : nil
        }
    }

    private static func destination(
        of start: Int, parents: [Int?], userGroups: [ConsoleWorkspaceGroup?]
    ) -> Destination? {
        var chain: [Int] = []
        var seen: Set<Int> = [start]
        var current = start
        while let next = parents[current] {
            guard seen.insert(next).inserted else { return nil }
            chain.append(next)
            current = next
        }
        if let owner = chain.lazy.compactMap({ userGroups[$0] }).first { return .group(owner) }
        return chain.isEmpty ? nil : .root(current)
    }
}
