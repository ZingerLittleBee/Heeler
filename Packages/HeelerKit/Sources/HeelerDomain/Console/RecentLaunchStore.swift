import Foundation
import HeelerCore

/// What the user last chose or launched, so the new-agent sheet opens on it
/// (#12, #601): launching several agents on the same Host and into the same
/// project, with the same Agent, is the common case, and re-picking them every
/// time is pure tax.
///
/// Hosts are kept in recency order by Server record ID, so both the last Host
/// and the last Server picked on each multi-Server Host are remembered. The
/// Workspace is remembered per Server record because a workspace ID only means
/// something inside one session. Browsed directories belong to the Host's
/// filesystem and are remembered per Host machine across its Servers. The Agent
/// kind and each kind's Launch Preset are device preferences across Hosts: a
/// Host that lacks the kind or a deleted preset falls back cleanly.
package struct RecentLaunchStore {
    package enum PresetChoice: Equatable, Sendable {
        case noPreset
        case preset(LaunchPreset.ID)
    }

    package struct RememberedDirectories: Equatable, Sendable {
        package static let recentLimit = 5

        package var saved: [String] = []
        package var recent: [String] = []

        package init(saved: [String] = [], recent: [String] = []) {
            self.saved = saved
            self.recent = recent
        }
    }

    private struct RememberedDirectory: Codable, Equatable, Sendable {
        private enum CodingKeys: String, CodingKey {
            case connection, saved, recent, path
        }

        var connection: HostMachine.Connection
        var directories: RememberedDirectories

        init(connection: HostMachine.Connection, directories: RememberedDirectories) {
            self.connection = connection
            self.directories = directories
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            connection = try container.decode(HostMachine.Connection.self, forKey: .connection)
            let legacy = try container.decodeIfPresent(String.self, forKey: .path)
            directories = RememberedDirectories(
                saved: try container.decodeIfPresent([String].self, forKey: .saved) ?? [],
                recent: try container.decodeIfPresent([String].self, forKey: .recent) ?? legacy.map { [$0] } ?? [])
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(connection, forKey: .connection)
            try container.encode(directories.saved, forKey: .saved)
            try container.encode(directories.recent, forKey: .recent)
        }
    }

    private static let hostIDsKey = "recent-host-ids"
    private static let workspaceKey = "recent-workspace-by-host"
    private static let worktreeSourceKey = "recent-worktree-source-by-host"
    private static let directoryKey = "recent-directory-by-host"
    private static let agentKindKey = "recent-agent-kind"
    private static let presetKey = "recent-preset-by-agent-kind"
    private static let nonePresetValue = "none"

    private let defaults: UserDefaults

    package init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// The most recently chosen Server among `hosts`, if any still exists.
    package func preferredHostID(in hosts: [Host]) -> Host.ID? {
        let available = Set(hosts.map(\.id))
        return hostIDs.first { available.contains($0) }
    }

    package func rememberHost(_ hostID: Host.ID) {
        let key = hostID.uuidString
        var updated = rawHostIDs.filter { $0 != key }
        updated.insert(key, at: 0)
        defaults.set(updated, forKey: Self.hostIDsKey)
    }

    /// Remove Host or turning a Server off forgets its remembered entry.
    package func forgetHost(_ hostID: Host.ID) {
        let key = hostID.uuidString
        let current = rawHostIDs
        guard current.contains(key) else { return }
        let updated = current.filter { $0 != key }
        if updated.isEmpty {
            defaults.removeObject(forKey: Self.hostIDsKey)
        } else {
            defaults.set(updated, forKey: Self.hostIDsKey)
        }
    }

    package func workspaceID(for hostID: Host.ID) -> String? {
        workspacesByHost[hostID.uuidString]
    }

    package func rememberWorkspace(_ workspaceID: String, for hostID: Host.ID) {
        var updated = workspacesByHost
        updated[hostID.uuidString] = workspaceID
        defaults.set(updated, forKey: Self.workspaceKey)
        removeWorktreeSource(for: hostID)
    }

    package func worktreeSource(for hostID: Host.ID) -> String? {
        worktreeSourcesByHost[hostID.uuidString]
    }

    package func rememberWorktreeSource(_ directory: String, for hostID: Host.ID) {
        var updated = worktreeSourcesByHost
        updated[hostID.uuidString] = directory
        defaults.set(updated, forKey: Self.worktreeSourceKey)
    }

    package func directories(for connection: HostMachine.Connection) -> RememberedDirectories {
        guard let remembered = directoriesByHost.first(where: { $0.connection == connection })?.directories else {
            return RememberedDirectories()
        }
        return RememberedDirectories(
            saved: remembered.saved.filter(RemoteHostPath.isAbsolute),
            recent: remembered.recent.filter(RemoteHostPath.isAbsolute))
    }

    package func useDirectory(_ path: String, for connection: HostMachine.Connection) {
        guard RemoteHostPath.isAbsolute(path) else { return }
        updateDirectories(for: connection) { directories in
            if let index = directories.saved.firstIndex(of: path) {
                directories.saved.remove(at: index)
                directories.saved.insert(path, at: 0)
            } else {
                directories.recent.removeAll { $0 == path }
                directories.recent.insert(path, at: 0)
                directories.recent = Array(directories.recent.prefix(RememberedDirectories.recentLimit))
            }
        }
    }

    package func saveDirectory(_ path: String, for connection: HostMachine.Connection) {
        guard RemoteHostPath.isAbsolute(path) else { return }
        updateDirectories(for: connection) { directories in
            directories.recent.removeAll { $0 == path }
            directories.saved.removeAll { $0 == path }
            directories.saved.insert(path, at: 0)
        }
    }

    package func unsaveDirectory(_ path: String, for connection: HostMachine.Connection) {
        updateDirectories(for: connection) { $0.saved.removeAll { $0 == path } }
    }

    package func forgetRecentDirectory(_ path: String, for connection: HostMachine.Connection) {
        updateDirectories(for: connection) { $0.recent.removeAll { $0 == path } }
    }

    package func forgetDirectory(for connection: HostMachine.Connection) {
        var updated = directoriesByHost
        let before = updated.count
        updated.removeAll { $0.connection == connection }
        guard updated.count != before else { return }
        saveDirectories(updated)
    }

    /// Nil until the first successful launch, or when a later version drops
    /// the stored kind.
    package var agentKind: SupportedAgentKind? {
        defaults.string(forKey: Self.agentKindKey).flatMap(SupportedAgentKind.init(rawValue:))
    }

    package func rememberAgentKind(_ kind: SupportedAgentKind) {
        defaults.set(kind.rawValue, forKey: Self.agentKindKey)
    }

    package func presetChoice(for kind: SupportedAgentKind) -> PresetChoice? {
        guard let raw = presetsByAgentKind[kind.rawValue] else { return nil }
        if raw == Self.nonePresetValue { return .noPreset }
        return UUID(uuidString: raw).map(PresetChoice.preset)
    }

    package func rememberPreset(_ presetID: LaunchPreset.ID?, for kind: SupportedAgentKind) {
        var updated = presetsByAgentKind
        updated[kind.rawValue] = presetID?.uuidString ?? Self.nonePresetValue
        defaults.set(updated, forKey: Self.presetKey)
    }

    /// Remove Host forgets its workspace. Entries left by Hosts removed before it
    /// did stay, since nothing here knows which Hosts exist.
    package func forgetWorkspace(for hostID: Host.ID) {
        removeWorktreeSource(for: hostID)
        var updated = workspacesByHost
        guard updated.removeValue(forKey: hostID.uuidString) != nil else { return }
        if updated.isEmpty {
            defaults.removeObject(forKey: Self.workspaceKey)
        } else {
            defaults.set(updated, forKey: Self.workspaceKey)
        }
    }

    package func moveHost(from source: Host.ID, to destination: Host.ID) {
        guard source != destination else { return }
        let sourceKey = source.uuidString
        let destinationKey = destination.uuidString
        if rawHostIDs.contains(sourceKey) {
            var updated = rawHostIDs
            if let index = updated.firstIndex(of: sourceKey) {
                updated[index] = destinationKey
                var seen = Set<String>()
                updated = updated.filter { seen.insert($0).inserted }
            }
            defaults.set(updated, forKey: Self.hostIDsKey)
        }
        var workspaces = workspacesByHost
        if let workspace = workspaces.removeValue(forKey: sourceKey) {
            if workspaces[destinationKey] == nil { workspaces[destinationKey] = workspace }
            defaults.set(workspaces, forKey: Self.workspaceKey)
        }
        var sources = worktreeSourcesByHost
        if let directory = sources.removeValue(forKey: sourceKey) {
            if sources[destinationKey] == nil { sources[destinationKey] = directory }
            defaults.set(sources, forKey: Self.worktreeSourceKey)
        }
    }

    package func mergeDirectories(from sources: [HostMachine.Connection], to destination: HostMachine.Connection) {
        var merged = RememberedDirectories()
        var all = directoriesByHost
        for connection in sources + [destination] {
            guard let remembered = all.first(where: { $0.connection == connection })?.directories else { continue }
            merged.saved += remembered.saved.filter { !merged.saved.contains($0) }
            merged.recent += remembered.recent.filter { !merged.recent.contains($0) && !merged.saved.contains($0) }
        }
        merged.recent = Array(merged.recent.prefix(RememberedDirectories.recentLimit))
        all.removeAll { sources.contains($0.connection) || $0.connection == destination }
        if !merged.saved.isEmpty || !merged.recent.isEmpty {
            all.append(RememberedDirectory(connection: destination, directories: merged))
        }
        saveDirectories(all)
    }

    private var hostIDs: [Host.ID] {
        rawHostIDs.compactMap(UUID.init(uuidString:))
    }

    private var rawHostIDs: [String] {
        defaults.stringArray(forKey: Self.hostIDsKey) ?? []
    }

    private var workspacesByHost: [String: String] {
        defaults.dictionary(forKey: Self.workspaceKey) as? [String: String] ?? [:]
    }

    private var worktreeSourcesByHost: [String: String] {
        defaults.dictionary(forKey: Self.worktreeSourceKey) as? [String: String] ?? [:]
    }

    private func removeWorktreeSource(for hostID: Host.ID) {
        var updated = worktreeSourcesByHost
        guard updated.removeValue(forKey: hostID.uuidString) != nil else { return }
        if updated.isEmpty {
            defaults.removeObject(forKey: Self.worktreeSourceKey)
        } else {
            defaults.set(updated, forKey: Self.worktreeSourceKey)
        }
    }

    private var directoriesByHost: [RememberedDirectory] {
        guard let data = defaults.data(forKey: Self.directoryKey) else { return [] }
        return (try? JSONDecoder().decode([RememberedDirectory].self, from: data)) ?? []
    }

    private func updateDirectories(
        for connection: HostMachine.Connection, _ change: (inout RememberedDirectories) -> Void
    ) {
        var updated = directoriesByHost
        let index = updated.firstIndex { $0.connection == connection }
        var directories = index.map { updated[$0].directories } ?? RememberedDirectories()
        change(&directories)
        let isEmpty = directories.saved.isEmpty && directories.recent.isEmpty
        switch (index, isEmpty) {
        case (let index?, true): updated.remove(at: index)
        case (let index?, false): updated[index].directories = directories
        case (nil, false): updated.append(RememberedDirectory(connection: connection, directories: directories))
        case (nil, true): return
        }
        saveDirectories(updated)
    }

    private func saveDirectories(_ directories: [RememberedDirectory]) {
        if directories.isEmpty {
            defaults.removeObject(forKey: Self.directoryKey)
        } else if let data = try? JSONEncoder().encode(directories) {
            defaults.set(data, forKey: Self.directoryKey)
        }
    }

    private var presetsByAgentKind: [String: String] {
        defaults.dictionary(forKey: Self.presetKey) as? [String: String] ?? [:]
    }
}
