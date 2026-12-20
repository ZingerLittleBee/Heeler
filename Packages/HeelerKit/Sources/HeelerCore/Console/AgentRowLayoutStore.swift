import Foundation
import Observation

package enum AgentRowLayoutStoreError: Error, Equatable {
    case catalogUnreadable
    case awaitingProtectedData
}

/// Per-Host whole-layout choices. Plugin snapshots belong to the connection
/// that fetched them and are deliberately not persisted in this catalog.
@MainActor
@Observable
package final class AgentRowLayoutStore {
    private static let defaultsKey = "agent-row-layouts"
    private static let catalogVersion = 1

    /// Earlier version-1 catalogs also carried a `globalLayout`. It is
    /// ignored on load and dropped by the next write, so a hidden legacy
    /// choice can never override a Host's herdr fields.
    private struct PersistedCatalog: Encodable {
        let version: Int
        let hostLayouts: [Host.ID: AgentRowLayout]
    }

    /// Field names come from whichever build last saved on this device, so a
    /// name this build does not know is dropped on load and by the next
    /// write rather than making the catalog unreadable (#320). Structural
    /// problems still do: they keep the original bytes and refuse writes.
    private struct LoadedCatalog: Decodable {
        let version: Int
        let hostLayouts: [Host.ID: AgentRowLayout.Lenient]
    }

    package private(set) var hostLayouts: [Host.ID: AgentRowLayout] = [:]
    package private(set) var catalogLoadError: AgentRowLayoutStoreError?
    package private(set) var isAwaitingProtectedData = false
    @ObservationIgnored private nonisolated(unsafe) let defaults: UserDefaults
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
        return true
    }

    private func load() {
        guard let data = defaults.data(forKey: Self.defaultsKey) else { return }
        do {
            let catalog = try JSONDecoder().decode(LoadedCatalog.self, from: data)
            guard catalog.version == Self.catalogVersion else {
                throw AgentRowLayoutStoreError.catalogUnreadable
            }
            hostLayouts = catalog.hostLayouts.mapValues(\.layout)
        } catch {
            catalogLoadError = .catalogUnreadable
        }
    }

    /// Discards an unreadable catalog so every Host follows its herdr fields
    /// again and writes are accepted. The only way out of `catalogLoadError`;
    /// a readable catalog is left alone.
    package func resetUnreadableCatalog() {
        guard catalogLoadError != nil else { return }
        defaults.removeObject(forKey: Self.defaultsKey)
        hostLayouts = [:]
        catalogLoadError = nil
    }

    /// nil removes this Host's choice so its herdr fields apply again.
    package func setLayout(_ layout: AgentRowLayout?, for hostID: Host.ID) throws {
        try setLayouts([hostID: layout])
    }

    /// One validated write for every Host in `changes`; either all of them
    /// are saved or none is.
    package func setLayouts(_ changes: [Host.ID: AgentRowLayout?]) throws {
        reloadIfAwaitingProtectedData()
        guard !isAwaitingProtectedData else { throw AgentRowLayoutStoreError.awaitingProtectedData }
        var updated = hostLayouts
        for (hostID, layout) in changes { updated[hostID] = layout }
        try persist(hostLayouts: updated)
        hostLayouts = updated
    }

    package func moveLayout(from source: Host.ID, to destination: Host.ID) throws {
        guard source != destination, let layout = hostLayouts[source] else { return }
        var changes: [Host.ID: AgentRowLayout?] = [source: nil]
        if hostLayouts[destination] == nil { changes[destination] = layout }
        try setLayouts(changes)
    }

    package func resolvedLayout(
        for hostID: Host.ID, pluginSnapshot: AgentRowLayoutSnapshot?, followsPlugin: Bool = true,
        withoutPlugin: AgentRowLayout = .hostWithoutPluginDefault
    ) -> AgentRowLayout {
        AgentRowLayoutResolver.resolve(
            hostLayout: hostLayouts[hostID], pluginSnapshot: pluginSnapshot, followsPlugin: followsPlugin,
            withoutPlugin: withoutPlugin)
    }

    private func persist(hostLayouts: [Host.ID: AgentRowLayout]) throws {
        guard catalogLoadError == nil else { throw AgentRowLayoutStoreError.catalogUnreadable }
        for layout in hostLayouts.values { try layout.validate() }
        let encoded = try JSONEncoder().encode(PersistedCatalog(
            version: Self.catalogVersion, hostLayouts: hostLayouts))
        defaults.set(encoded, forKey: Self.defaultsKey)
    }
}
