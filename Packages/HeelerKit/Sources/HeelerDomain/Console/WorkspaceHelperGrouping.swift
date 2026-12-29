import Foundation
import HeelerCore

package enum WorkspaceHelperGrouping {
    package static let marker: Character = "└"

    package static func isHelper(label: String) -> Bool {
        label.trimmingCharacters(in: .whitespacesAndNewlines).first == marker
    }

    package static func leads(in workspaces: [ConsoleWorkspace]) -> [String: String] {
        var leadOf: [String: String] = [:]
        var declared: [String: String] = [:]
        var current: String?
        for workspace in workspaces {
            if case .declared(let lead) = workspace.helperLead, !lead.isEmpty {
                declared[workspace.id] = lead
                continue
            }
            if workspace.isLeadPicked {
                current = workspace.id
                continue
            }
            guard isHelper(label: workspace.label) else {
                current = workspace.id
                continue
            }
            if case .listedBefore = workspace.helperLead, let current {
                leadOf[workspace.id] = current
            }
        }
        let present = Set(workspaces.map(\.id))
        let validDeclared = declared.filter { helper, lead in
            lead != helper && present.contains(lead)
        }
        for (helper, lead) in validDeclared {
            var cursor = lead
            var seen: Set<String> = [helper]
            var cyclic = false
            while let next = validDeclared[cursor] {
                guard seen.insert(cursor).inserted else {
                    cyclic = true
                    break
                }
                cursor = next
            }
            if !cyclic, !seen.contains(cursor) {
                leadOf[helper] = lead
            }
        }
        return leadOf
    }

    package static func arrange(
        _ ids: [String], leadOf: [String: String], herdrOrder: [String: Int]
    ) -> [(id: String, group: String)] {
        let present = Set(ids)
        func groupKey(_ id: String) -> String {
            var best = id
            var cursor = id
            var seen: Set<String> = [id]
            while let next = leadOf[cursor] {
                guard seen.insert(next).inserted else { return id }
                if present.contains(next) { best = next }
                cursor = next
            }
            return best
        }
        var members: [String: [String]] = [:]
        for id in ids { members[groupKey(id), default: []].append(id) }
        var emitted: Set<String> = []
        var arranged: [(id: String, group: String)] = []
        for id in ids {
            let key = groupKey(id)
            guard emitted.insert(key).inserted else { continue }
            let group = (members[key] ?? []).sorted { lhs, rhs in
                if lhs == key { return true }
                if rhs == key { return false }
                return (herdrOrder[lhs] ?? Int.max) < (herdrOrder[rhs] ?? Int.max)
            }
            arranged.append(contentsOf: group.map { (id: $0, group: key) })
        }
        return arranged
    }
}
