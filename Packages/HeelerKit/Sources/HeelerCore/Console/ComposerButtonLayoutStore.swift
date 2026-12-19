import Foundation
import Observation

package enum ComposerButtonLayoutStoreError: Error, Equatable {
    case catalogUnreadable
    case awaitingProtectedData
    case invalidLayout
}

@MainActor
@Observable
package final class ComposerButtonLayoutStore {
    private static let defaultsKey = "composer-button-layouts"
    private static let catalogVersion = 1

    private struct PersistedCatalog: Encodable {
        let version: Int
        let hostLayouts: [Host.ID: ComposerButtonLayout]
    }

    private struct LoadedCatalog: Decodable {
        let version: Int
        let hostLayouts: [Host.ID: ComposerButtonLayout.Lenient]
    }

    package private(set) var hostLayouts: [Host.ID: ComposerButtonLayout] = [:]
    package private(set) var catalogLoadError: ComposerButtonLayoutStoreError?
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
                throw ComposerButtonLayoutStoreError.catalogUnreadable
            }
            hostLayouts = catalog.hostLayouts.mapValues(\.layout)
        } catch {
            catalogLoadError = .catalogUnreadable
        }
    }

    package func resetUnreadableCatalog() {
        guard catalogLoadError != nil else { return }
        defaults.removeObject(forKey: Self.defaultsKey)
        hostLayouts = [:]
        catalogLoadError = nil
    }

    package func layout(for hostID: Host.ID) -> ComposerButtonLayout {
        hostLayouts[hostID] ?? .standard
    }

    package func setLayout(_ layout: ComposerButtonLayout, for hostID: Host.ID) throws {
        try setLayouts([hostID: layout])
    }

    package func setLayouts(_ changes: [Host.ID: ComposerButtonLayout]) throws {
        reloadIfAwaitingProtectedData()
        guard !isAwaitingProtectedData else { throw ComposerButtonLayoutStoreError.awaitingProtectedData }
        guard catalogLoadError == nil else { throw ComposerButtonLayoutStoreError.catalogUnreadable }
        guard changes.values.allSatisfy(\.isValid) else { throw ComposerButtonLayoutStoreError.invalidLayout }
        var updated = hostLayouts
        for (hostID, layout) in changes { updated[hostID] = layout }
        let encoded = try JSONEncoder().encode(PersistedCatalog(
            version: Self.catalogVersion, hostLayouts: updated))
        defaults.set(encoded, forKey: Self.defaultsKey)
        hostLayouts = updated
    }

    @discardableResult
    package func apply(from sourceID: Host.ID, to hostIDs: [Host.ID]) throws -> Int {
        let source = layout(for: sourceID)
        let changes = hostIDs.filter { $0 != sourceID && layout(for: $0) != source }
        guard !changes.isEmpty else { return 0 }
        try setLayouts(Dictionary(uniqueKeysWithValues: changes.map { ($0, source) }))
        return changes.count
    }
}
