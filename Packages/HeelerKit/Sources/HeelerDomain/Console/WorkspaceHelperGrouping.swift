import Foundation

package enum WorkspaceHelperGrouping {
    package static let marker: Character = "└"

    package static func isHelper(label: String) -> Bool {
        label.trimmingCharacters(in: .whitespacesAndNewlines).first == marker
    }

    package static func leads(in workspaces: [(id: String, label: String)]) -> [String: String] {
        var leadOf: [String: String] = [:]
        var current: String?
        for workspace in workspaces {
            if isHelper(label: workspace.label) {
                if let current { leadOf[workspace.id] = current }
            } else {
                current = workspace.id
            }
        }
        return leadOf
    }

    package static func arrange(
        _ ids: [String], leadOf: [String: String], herdrOrder: [String: Int]
    ) -> [(id: String, group: String)] {
        let present = Set(ids)
        func groupKey(_ id: String) -> String {
            if let lead = leadOf[id], present.contains(lead) { return lead }
            return id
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
