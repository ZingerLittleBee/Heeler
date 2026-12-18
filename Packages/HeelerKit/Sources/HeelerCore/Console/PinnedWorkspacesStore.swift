import Foundation
import Observation

/// Pins the user has chosen on Workspace cards across Agents and Terminals,
/// keyed by `(hostID, workspaceKey)`. Array order is recency: most recently
/// pinned first. Git repository cards use `repositoryKey(_:)` so linked
/// worktrees stay pinned together even when the main checkout closes.
@MainActor
@Observable
package final class PinnedWorkspacesStore {
    private static let defaultsKey = "pinned-workspaces"
    private static let blobVersion = 1

    private struct PersistedBlob: Codable {
        let version: Int
        let entries: [Entry]
    }

    private struct Entry: Codable, Equatable {
        let hostID: UUID
        let workspaceKey: String
    }

    private struct Key: Hashable {
        let hostID: Host.ID
        let workspaceKey: String
    }

    private var entries: [Entry] = []
    @ObservationIgnored private var ranksByKey: [Key: Int] = [:]
    /// Increments on every change so list caches and views rebuild immediately.
    package private(set) var revision: UInt64 = 0
    // UserDefaults is documented thread-safe; Sendable modulo that promise.
    @ObservationIgnored private nonisolated(unsafe) let defaults: UserDefaults

    package private(set) var isAwaitingProtectedData = false
    @ObservationIgnored private let isProtectedDataAvailable: @MainActor () -> Bool

    package nonisolated static func repositoryKey(_ repoKey: String) -> String {
        "repository:\(repoKey)"
    }

    package init(
        defaults: UserDefaults = .standard,
        isProtectedDataAvailable: @escaping @MainActor () -> Bool = { ProtectedData.isAvailable }
    ) {
        self.defaults = defaults
        self.isProtectedDataAvailable = isProtectedDataAvailable
        if defaults.data(forKey: Self.defaultsKey) == nil, !isProtectedDataAvailable() {
            isAwaitingProtectedData = true
        } else {
            load()
        }
    }

    @discardableResult
    package func reloadIfAwaitingProtectedData() -> Bool {
        guard isAwaitingProtectedData, isProtectedDataAvailable() else { return false }
        isAwaitingProtectedData = false
        load()
        revision += 1
        return true
    }

    private func load() {
        guard let data = defaults.data(forKey: Self.defaultsKey) else { return }
        do {
            let blob = try JSONDecoder().decode(PersistedBlob.self, from: data)
            guard blob.version == Self.blobVersion else {
                entries = []
                ranksByKey = [:]
                return
            }
            entries = blob.entries
            rebuildRanks()
        } catch {
            entries = []
            ranksByKey = [:]
        }
    }

    package func isPinned(hostID: Host.ID, workspaceKeys: [String]) -> Bool {
        pinRank(hostID: hostID, workspaceKeys: workspaceKeys) != nil
    }

    /// Best (lowest) position in the global pin recency order across the given
    /// keys. Comparable across Hosts.
    package func pinRank(hostID: Host.ID, workspaceKeys: [String]) -> Int? {
        _ = revision
        return workspaceKeys.lazy
            .filter { !$0.isEmpty }
            .compactMap { self.ranksByKey[Key(hostID: hostID, workspaceKey: $0)] }
            .min()
    }

    /// Plain value snapshot of ranks per Host for non-isolated projections.
    package func ranksSnapshot() -> [Host.ID: [String: Int]] {
        _ = revision
        var snapshot: [Host.ID: [String: Int]] = [:]
        for (key, rank) in ranksByKey {
            snapshot[key.hostID, default: [:]][key.workspaceKey] = rank
        }
        return snapshot
    }

    /// Unpins every matching key if any key is currently pinned; otherwise pins
    /// `primaryKey` as most recent.
    package func togglePin(hostID: Host.ID, primaryKey: String, aliasKeys: [String] = []) {
        reloadIfAwaitingProtectedData()
        guard !isAwaitingProtectedData else { return }
        let matched = Set(([primaryKey] + aliasKeys).filter { !$0.isEmpty })
        guard !matched.isEmpty else { return }
        if entries.contains(where: { $0.hostID == hostID && matched.contains($0.workspaceKey) }) {
            entries.removeAll { $0.hostID == hostID && matched.contains($0.workspaceKey) }
        } else {
            guard !primaryKey.isEmpty else { return }
            entries.insert(Entry(hostID: hostID, workspaceKey: primaryKey), at: 0)
        }
        rebuildRanks()
        persist()
        revision += 1
    }

    /// Drops all workspace pins belonging to a removed Host.
    package func removePins(hostID: Host.ID) {
        let kept = entries.filter { $0.hostID != hostID }
        guard kept.count != entries.count else { return }
        entries = kept
        rebuildRanks()
        persist()
        revision += 1
    }

    private func rebuildRanks() {
        var next: [Key: Int] = [:]
        next.reserveCapacity(entries.count)
        for (index, entry) in entries.enumerated() {
            let key = Key(hostID: entry.hostID, workspaceKey: entry.workspaceKey)
            if next[key] == nil {
                next[key] = index
            }
        }
        ranksByKey = next
    }

    private func persist() {
        let blob = PersistedBlob(version: Self.blobVersion, entries: entries)
        guard let data = try? JSONEncoder().encode(blob) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}
