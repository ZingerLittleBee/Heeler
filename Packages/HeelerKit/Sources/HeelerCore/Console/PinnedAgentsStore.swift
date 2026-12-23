import Foundation
import Observation

/// Pins the user has chosen on Console rows, keyed by `(hostID, paneID)` —
/// the same identity as `ConsoleAgent.ID`. Array order is recency: most
/// recently pinned first. A Herdr TUI Host's entries are never pruned; a pane
/// that has closed leaves a dangling pin so the same pane id coming back after
/// a herdr restart is still pinned. A herdr-core Host's projection prunes its
/// own, since an address is never reused (ADR 0031).
@MainActor
@Observable
package final class PinnedAgentsStore {
    private static let defaultsKey = "pinned-agents"
    private static let blobVersion = 1

    private struct PersistedBlob: Codable {
        let version: Int
        let entries: [Entry]
    }

    private struct Entry: Codable, Hashable {
        let hostID: UUID
        let paneID: String
    }

    private var entries: [Entry] = []
    @ObservationIgnored private var ranksByAgent: [ConsoleAgent.ID: Int] = [:]
    /// Increments on every pin toggle so observers (Live Activity) can
    /// rebuild without waiting for the Console list to change identity.
    package private(set) var revision: UInt64 = 0
    // UserDefaults is documented thread-safe; Sendable modulo that promise.
    @ObservationIgnored private nonisolated(unsafe) let defaults: UserDefaults

    package private(set) var isAwaitingProtectedData = false
    @ObservationIgnored private let isProtectedDataAvailable: @MainActor () -> Bool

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
                // Pins are cheap to lose: unknown versions start empty and the next write clobbers them, unlike SnippetStore's no-write policy.
                entries = []
                return
            }
            entries = blob.entries
            rebuildRanks()
        } catch {
            entries = []
        }
    }

    package func isPinned(hostID: Host.ID, paneID: String) -> Bool {
        pinRank(hostID: hostID, paneID: paneID) != nil
    }

    /// Pins when unpinned, unpins when pinned. Pinning again moves the
    /// entry to most-recent.
    package func togglePin(hostID: Host.ID, paneID: String) {
        reloadIfAwaitingProtectedData()
        guard !isAwaitingProtectedData else { return }
        if isPinned(hostID: hostID, paneID: paneID) {
            entries.removeAll { $0.hostID == hostID && $0.paneID == paneID }
        } else {
            pin(hostID: hostID, paneID: paneID)
        }
        rebuildRanks()
        persist()
        revision += 1
    }

    /// Pane ids pinned for this Host, most-recently-pinned first.
    package func pinnedPaneIDs(for hostID: Host.ID) -> [String] {
        entries.compactMap { $0.hostID == hostID ? $0.paneID : nil }
    }

    /// Position in the global pin recency order (lower = more recent).
    /// Comparable across Hosts; not an index into `pinnedPaneIDs(for:)`.
    package func pinRank(hostID: Host.ID, paneID: String) -> Int? {
        _ = revision
        return ranksByAgent[ConsoleAgent.ID(hostID: hostID, paneID: paneID)]
    }

    package func ranksSnapshot() -> [ConsoleAgent.ID: Int] {
        _ = revision
        return ranksByAgent
    }

    /// Drops one pin because the user destroyed its pane on purpose (tab
    /// close). Unlike a pane that vanishes on its own, an explicitly closed
    /// tab should not resurrect as a pin if herdr reuses the id later. A
    /// herdr-core Host also calls this when the core removes a Terminal.
    package func removePin(hostID: Host.ID, paneID: String) {
        guard isPinned(hostID: hostID, paneID: paneID) else { return }
        entries.removeAll { $0.hostID == hostID && $0.paneID == paneID }
        rebuildRanks()
        persist()
        revision += 1
    }

    /// Carries a pin to the id its pane has after a move to another
    /// Workspace, keeping its place in the recency order. Without it the pin
    /// would stay on the id the pane left, and the moved Agent would lose it.
    package func movePin(hostID: Host.ID, from paneID: String, to movedPaneID: String) {
        guard paneID != movedPaneID,
            let index = entries.firstIndex(where: { $0.hostID == hostID && $0.paneID == paneID })
        else { return }
        let moved = Entry(hostID: hostID, paneID: movedPaneID)
        entries[index] = moved
        // A pin left on the new id by an earlier pane would now be a second one.
        var isKept = false
        entries.removeAll { entry in
            guard entry == moved else { return false }
            defer { isKept = true }
            return isKept
        }
        rebuildRanks()
        persist()
        revision += 1
    }

    /// Drops this Host's pins on panes outside `paneIDs`. Only herdr-core, tmux
    /// and Rex Hosts call this: their addresses and pane ids never return once gone.
    package func retainPins(hostID: Host.ID, paneIDs: Set<String>) {
        drop { $0.hostID == hostID && !paneIDs.contains($0.paneID) }
    }

    /// Drops all of this Host's pins. Only herdr-core, tmux and Rex Hosts call
    /// this: another core's addresses, or another server's pane ids, are not these.
    package func removePins(hostID: Host.ID) {
        drop { $0.hostID == hostID }
    }

    package func moveHost(from source: Host.ID, to destination: Host.ID) {
        guard source != destination, entries.contains(where: { $0.hostID == source }) else { return }
        var seen = Set<Entry>()
        entries = entries.compactMap { entry in
            let moved = entry.hostID == source ? Entry(hostID: destination, paneID: entry.paneID) : entry
            return seen.insert(moved).inserted ? moved : nil
        }
        rebuildRanks()
        persist()
        revision += 1
    }

    private func drop(where shouldDrop: (Entry) -> Bool) {
        let kept = entries.filter { !shouldDrop($0) }
        guard kept.count != entries.count else { return }
        entries = kept
        rebuildRanks()
        persist()
        revision += 1
    }

    private func pin(hostID: Host.ID, paneID: String) {
        entries.insert(Entry(hostID: hostID, paneID: paneID), at: 0)
    }

    private func rebuildRanks() {
        var next: [ConsoleAgent.ID: Int] = [:]
        next.reserveCapacity(entries.count)
        for (index, entry) in entries.enumerated() {
            let id = ConsoleAgent.ID(hostID: entry.hostID, paneID: entry.paneID)
            if next[id] == nil {
                next[id] = index
            }
        }
        ranksByAgent = next
    }

    private func persist() {
        let blob = PersistedBlob(version: Self.blobVersion, entries: entries)
        guard let data = try? JSONEncoder().encode(blob) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}
