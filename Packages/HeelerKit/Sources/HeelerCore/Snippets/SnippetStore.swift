import Foundation
import Observation

package enum SnippetStoreError: Error, Equatable {
    /// `update`/`remove` addressed a Snippet id the catalog does not contain.
    case unknownSnippet
    /// Persisted bytes could not be decoded. They are deliberately left
    /// untouched so a later write cannot turn a recoverable catalog into loss.
    case catalogUnreadable
}

/// Owns the Snippet catalog: add/edit/remove/reorder plus persistence. One
/// global set, deliberately not scoped to a Host or an Agent — these describe
/// how the user talks, not what they are talking to.
///
/// Order is the user's, never usage-derived: the value of a Snippet is that
/// your thumb knows where it is, and a list that re-sorts itself destroys
/// exactly that.
@MainActor
@Observable
package final class SnippetStore {
    private static let defaultsKey = "snippets"
    private static let catalogVersion = 1

    private struct PersistedCatalog: Codable {
        let version: Int
        let snippets: [Snippet]
    }

    private var revision: UInt64 = 0
    @ObservationIgnored private var isLoaded = false
    @ObservationIgnored private var loadedSnippets: [Snippet] = []
    @ObservationIgnored private var loadedCatalogLoadError: SnippetStoreError?
    @ObservationIgnored private nonisolated(unsafe) let defaults: UserDefaults

    package var snippets: [Snippet] {
        _ = revision
        ensureLoaded()
        return loadedSnippets
    }

    package var catalogLoadError: SnippetStoreError? {
        _ = revision
        ensureLoaded()
        return loadedCatalogLoadError
    }

    package init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private func ensureLoaded() {
        guard !isLoaded else { return }
        isLoaded = true
        guard let data = defaults.data(forKey: Self.defaultsKey) else {
            loadedSnippets = []
            return
        }
        do {
            let catalog = try JSONDecoder().decode(PersistedCatalog.self, from: data)
            guard catalog.version == Self.catalogVersion else {
                throw SnippetStoreError.catalogUnreadable
            }
            loadedSnippets = catalog.snippets
        } catch {
            loadedSnippets = []
            loadedCatalogLoadError = .catalogUnreadable
        }
    }

    package func add(_ snippet: Snippet) throws {
        ensureLoaded()
        try ensureCatalogIsWritable()
        loadedSnippets.append(snippet)
        try persist()
        revision &+= 1
    }

    package func update(_ snippet: Snippet) throws {
        ensureLoaded()
        try ensureCatalogIsWritable()
        guard let index = loadedSnippets.firstIndex(where: { $0.id == snippet.id }) else {
            throw SnippetStoreError.unknownSnippet
        }
        loadedSnippets[index] = snippet
        try persist()
        revision &+= 1
    }

    package func remove(_ id: Snippet.ID) throws {
        ensureLoaded()
        try ensureCatalogIsWritable()
        guard let index = loadedSnippets.firstIndex(where: { $0.id == id }) else {
            throw SnippetStoreError.unknownSnippet
        }
        loadedSnippets.remove(at: index)
        try persist()
        revision &+= 1
    }

    package func move(fromOffsets source: IndexSet, toOffset destination: Int) throws {
        ensureLoaded()
        try ensureCatalogIsWritable()
        let moved = source.map { loadedSnippets[$0] }
        let adjustedDestination = destination - source.count(in: 0..<destination)
        for index in source.reversed() {
            loadedSnippets.remove(at: index)
        }
        loadedSnippets.insert(contentsOf: moved, at: adjustedDestination)
        try persist()
        revision &+= 1
    }

    package func matching(_ query: String) -> [Snippet] {
        let all = snippets
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return all }
        return all.filter { snippet in
            snippet.title.localizedStandardContains(trimmed)
                || snippet.body.localizedStandardContains(trimmed)
        }
    }

    package func applyMerged(_ merged: [Snippet]) throws {
        ensureLoaded()
        try ensureCatalogIsWritable()
        guard merged != loadedSnippets else { return }
        loadedSnippets = merged
        try persist()
        revision &+= 1
    }

    private func ensureCatalogIsWritable() throws {
        if loadedCatalogLoadError != nil {
            throw SnippetStoreError.catalogUnreadable
        }
    }

    private func persist() throws {
        let encoded = try JSONEncoder().encode(
            PersistedCatalog(version: Self.catalogVersion, snippets: loadedSnippets))
        defaults.set(encoded, forKey: Self.defaultsKey)
    }
}
