import Foundation
import Observation

package enum WorkspaceRowField: String, CaseIterable, Codable, Identifiable, Sendable {
    case workspace, host
    case statusBadge = "status_badge"
    case agentCount = "agent_count"
    case agents, path

    package var id: Self { self }
}

package struct WorkspaceRowLayout: Codable, Equatable, Sendable {
    package struct RepositoryIcon: Codable, Equatable, Sendable {
        package static let defaultFile = ".herdr/icon.png"
        package var isEnabled: Bool
        package var file: String

        package init(isEnabled: Bool = false, file: String = Self.defaultFile) {
            self.isEnabled = isEnabled
            self.file = file
        }
    }

    package struct Row: Codable, Equatable, Sendable {
        package var leading: [WorkspaceRowField]
        package var trailing: [WorkspaceRowField]

        package init(leading: [WorkspaceRowField] = [], trailing: [WorkspaceRowField] = []) {
            self.leading = leading
            self.trailing = trailing
        }
    }

    package var rows: [Row]
    package var repositoryIcon: RepositoryIcon?

    package init(rows: [Row]) {
        self.rows = rows
    }

    package static let standard = Self(rows: [
        .init(leading: [.workspace], trailing: [.host]),
        .init(leading: [.agentCount, .statusBadge], trailing: [.agents]),
        .init(),
    ])

    package var fields: [WorkspaceRowField] {
        rows.flatMap { $0.leading + $0.trailing }
    }

    fileprivate var isValid: Bool {
        rows.count == Self.standard.rows.count && rows.allSatisfy { row in
            let fields = row.leading + row.trailing
            return Set(fields).count == fields.count
        }
    }

    package func visibleRows(agentCount: Int, blockedCount: Int, path: String?) -> [Row] {
        func shows(_ field: WorkspaceRowField) -> Bool {
            switch field {
            case .workspace, .host, .agentCount: true
            case .agents: agentCount > 0
            case .statusBadge: blockedCount > 0
            case .path: path?.isEmpty == false
            }
        }
        let visible = rows.map { Row(leading: $0.leading.filter(shows), trailing: $0.trailing.filter(shows)) }
        return visible.allSatisfy { $0.leading.isEmpty && $0.trailing.isEmpty }
            ? [.init(leading: [.workspace])]
            : visible
    }

    package static func ringLimit(agentCount: Int) -> Int {
        min(agentCount, 5)
    }
}

package enum WorkspaceRowLayoutStoreError: Error {
    case catalogUnreadable, awaitingProtectedData, invalidLayout
}

@MainActor
@Observable
package final class WorkspaceRowLayoutStore {
    private static let defaultsKey = "workspace-row-layouts"
    private var layouts: [Host.ID: WorkspaceRowLayout] = [:]
    package private(set) var catalogUnreadable = false
    package private(set) var isAwaitingProtectedData = false
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let isProtectedDataAvailable: @MainActor () -> Bool

    package init(
        defaults: UserDefaults = .standard,
        isProtectedDataAvailable: @escaping @MainActor () -> Bool = { ProtectedData.isAvailable }
    ) {
        self.defaults = defaults
        self.isProtectedDataAvailable = isProtectedDataAvailable
        isAwaitingProtectedData = defaults.data(forKey: Self.defaultsKey) == nil && !isProtectedDataAvailable()
        if !isAwaitingProtectedData { load() }
    }

    package func reloadIfAwaitingProtectedData() {
        guard isAwaitingProtectedData, isProtectedDataAvailable() else { return }
        isAwaitingProtectedData = false
        load()
    }

    private func load() {
        guard let data = defaults.data(forKey: Self.defaultsKey) else { return }
        guard let saved = try? JSONDecoder().decode([Host.ID: WorkspaceRowLayout].self, from: data),
            saved.values.allSatisfy(\.isValid)
        else {
            catalogUnreadable = true
            return
        }
        layouts = saved
    }

    package func resetUnreadableCatalog() {
        guard catalogUnreadable else { return }
        defaults.removeObject(forKey: Self.defaultsKey)
        catalogUnreadable = false
    }

    package func layout(for hostID: Host.ID) -> WorkspaceRowLayout {
        layouts[hostID] ?? .standard
    }

    package func setLayout(_ layout: WorkspaceRowLayout, for hostID: Host.ID) throws {
        try save(to: [hostID]) { $0 = layout }
    }

    @discardableResult
    package func apply(from sourceID: Host.ID, to hostIDs: [Host.ID]) throws -> Int {
        reloadIfAwaitingProtectedData()
        let rows = layout(for: sourceID).rows
        let others = Set(hostIDs).filter { $0 != sourceID && self.layout(for: $0).rows != rows }
        if !others.isEmpty {
            try save(to: others) { $0.rows = rows }
        }
        return others.count
    }

    private func save(to hostIDs: some Sequence<Host.ID>, change: (inout WorkspaceRowLayout) -> Void) throws {
        reloadIfAwaitingProtectedData()
        guard !isAwaitingProtectedData else { throw WorkspaceRowLayoutStoreError.awaitingProtectedData }
        guard !catalogUnreadable else { throw WorkspaceRowLayoutStoreError.catalogUnreadable }
        var updated = layouts
        for id in hostIDs {
            var next = layout(for: id)
            change(&next)
            guard next.isValid else { throw WorkspaceRowLayoutStoreError.invalidLayout }
            updated[id] = next
        }
        defaults.set(try JSONEncoder().encode(updated), forKey: Self.defaultsKey)
        layouts = updated
    }
}
