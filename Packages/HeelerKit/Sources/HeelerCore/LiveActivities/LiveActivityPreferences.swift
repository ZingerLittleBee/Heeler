import Foundation
import Observation

/// Per-Host Live Activity opt-in, persisted in UserDefaults. Missing Hosts
/// read as off — fail closed, same as a missing notify flag.
@MainActor
@Observable
package final class LiveActivityPreferences {
    private static let defaultsKey = "live-activity.enabled-hosts"

    private var enabledIDs: Set<UUID> = []
    package private(set) var isAwaitingProtectedData = false
    @ObservationIgnored private nonisolated(unsafe) let defaults: UserDefaults

    @ObservationIgnored private let isProtectedDataAvailable: @MainActor () -> Bool

    package init(
        defaults: UserDefaults = .standard,
        isProtectedDataAvailable: @escaping @MainActor () -> Bool = { ProtectedData.isAvailable }
    ) {
        self.defaults = defaults
        self.isProtectedDataAvailable = isProtectedDataAvailable
        if defaults.stringArray(forKey: Self.defaultsKey) == nil, !isProtectedDataAvailable() {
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
        return true
    }

    private func load() {
        let stored = defaults.stringArray(forKey: Self.defaultsKey) ?? []
        enabledIDs = Set(stored.compactMap(UUID.init(uuidString:)))
    }

    package func isEnabled(for hostID: Host.ID) -> Bool {
        enabledIDs.contains(hostID)
    }

    /// Writes only a change, and drops the key once no Host is left, so a
    /// removed Host that never opted in leaves nothing behind.
    package func setEnabled(_ enabled: Bool, for hostID: Host.ID) {
        reloadIfAwaitingProtectedData()
        guard !isAwaitingProtectedData else { return }
        let changed = enabled ? enabledIDs.insert(hostID).inserted : enabledIDs.remove(hostID) != nil
        guard changed else { return }
        if enabledIDs.isEmpty {
            defaults.removeObject(forKey: Self.defaultsKey)
        } else {
            defaults.set(enabledIDs.map(\.uuidString).sorted(), forKey: Self.defaultsKey)
        }
    }
}
