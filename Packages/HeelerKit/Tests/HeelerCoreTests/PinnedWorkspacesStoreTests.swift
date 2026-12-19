import Foundation
import Testing

@testable import HeelerCore
import HeelerCoreTestSupport

@MainActor
@Suite("Pinned workspaces store")
struct PinnedWorkspacesStoreTests {
    @Test func launchBeforeFirstUnlockKeepsSavedPins() throws {
        let saved = InMemoryUserDefaults()
        let host = UUID()
        PinnedWorkspacesStore(defaults: saved).togglePin(hostID: host, primaryKey: "w1")
        let data = try #require(saved.data(forKey: "pinned-workspaces"))

        let defaults = InMemoryUserDefaults()
        var isUnlocked = false
        let store = PinnedWorkspacesStore(defaults: defaults, isProtectedDataAvailable: { isUnlocked })
        store.togglePin(hostID: host, primaryKey: "w2")
        #expect(defaults.data(forKey: "pinned-workspaces") == nil)

        defaults.set(data, forKey: "pinned-workspaces")
        isUnlocked = true
        store.togglePin(hostID: host, primaryKey: "w2")
        #expect(store.ranksSnapshot()[host] == ["w2": 0, "w1": 1])
    }

    @Test func togglePersistsAcrossInstancesAndTracksRecency() throws {
        let defaults = InMemoryUserDefaults()
        let hostA = UUID()
        let hostB = UUID()

        let store = PinnedWorkspacesStore(defaults: defaults)
        store.togglePin(hostID: hostA, primaryKey: "w1")
        store.togglePin(hostID: hostB, primaryKey: "w2")
        #expect(store.revision == 2)

        let reloaded = PinnedWorkspacesStore(defaults: defaults)
        #expect(reloaded.isPinned(hostID: hostB, workspaceKeys: ["w2"]))
        #expect(reloaded.pinRank(hostID: hostB, workspaceKeys: ["w2"]) == 0)
        #expect(reloaded.pinRank(hostID: hostA, workspaceKeys: ["w1"]) == 1)
        #expect(reloaded.ranksSnapshot()[hostB]?["w2"] == 0)
        #expect(reloaded.ranksSnapshot()[hostA]?["w1"] == 1)

        reloaded.togglePin(hostID: hostA, primaryKey: "w1")
        reloaded.togglePin(hostID: hostA, primaryKey: "w1")
        #expect(reloaded.pinRank(hostID: hostA, workspaceKeys: ["w1"]) == 0)
        #expect(reloaded.pinRank(hostID: hostB, workspaceKeys: ["w2"]) == 1)
    }

    @Test func aliasKeysMatchBestRankAndUnpinAllMatchingAliases() {
        let defaults = InMemoryUserDefaults()
        let host = UUID()
        let repoKey = PinnedWorkspacesStore.repositoryKey("/src/heeler/.git")
        let store = PinnedWorkspacesStore(defaults: defaults)

        store.togglePin(hostID: host, primaryKey: "wt-a")
        store.togglePin(hostID: host, primaryKey: "other")
        store.togglePin(hostID: host, primaryKey: repoKey)

        #expect(store.isPinned(hostID: host, workspaceKeys: [repoKey, "wt-a"]))
        #expect(store.pinRank(hostID: host, workspaceKeys: [repoKey, "wt-a"]) == 0)

        store.togglePin(hostID: host, primaryKey: repoKey, aliasKeys: ["main", "wt-a"])
        #expect(!store.isPinned(hostID: host, workspaceKeys: [repoKey, "main", "wt-a"]))
        #expect(store.ranksSnapshot()[host] == ["other": 0])
    }

    @Test func removePinsClearsOnlyTargetHost() {
        let defaults = InMemoryUserDefaults()
        let hostA = UUID()
        let hostB = UUID()
        let store = PinnedWorkspacesStore(defaults: defaults)

        store.togglePin(hostID: hostA, primaryKey: "w1")
        store.togglePin(hostID: hostB, primaryKey: "w1")
        let revision = store.revision

        store.removePins(hostID: hostA)
        store.removePins(hostID: hostA)

        #expect(store.ranksSnapshot()[hostA] == nil)
        #expect(store.ranksSnapshot()[hostB] == ["w1": 0])
        #expect(store.revision == revision + 1)
        #expect(PinnedWorkspacesStore(defaults: defaults).ranksSnapshot()[hostB] == ["w1": 0])
    }

    @Test func removeWorkspaceIDPinsClearsOnlyTransientKeysForTargetHost() {
        let defaults = InMemoryUserDefaults()
        let hostA = UUID()
        let hostB = UUID()
        let repoKey = PinnedWorkspacesStore.repositoryKey("/src/heeler/.git")
        let store = PinnedWorkspacesStore(defaults: defaults)

        store.togglePin(hostID: hostA, primaryKey: "$0")
        store.togglePin(hostID: hostA, primaryKey: repoKey)
        store.togglePin(hostID: hostA, primaryKey: "$1")
        store.togglePin(hostID: hostB, primaryKey: "$0")
        let revision = store.revision

        store.removeWorkspaceIDPins(hostID: hostA)
        store.removeWorkspaceIDPins(hostID: hostA)

        #expect(store.ranksSnapshot()[hostA] == [repoKey: 1])
        #expect(store.ranksSnapshot()[hostB] == ["$0": 0])
        #expect(store.revision == revision + 1)

        let reloaded = PinnedWorkspacesStore(defaults: defaults)
        #expect(reloaded.isPinned(hostID: hostA, workspaceKeys: [repoKey]))
        #expect(!reloaded.isPinned(hostID: hostA, workspaceKeys: ["$0", "$1"]))
        #expect(reloaded.isPinned(hostID: hostB, workspaceKeys: ["$0"]))
    }

    @Test func malformedDataUnknownVersionAndEmptyKeysAreSafe() throws {
        let defaults = InMemoryUserDefaults()
        defaults.set(Data("bad json".utf8), forKey: "pinned-workspaces")
        let store = PinnedWorkspacesStore(defaults: defaults)
        #expect(store.ranksSnapshot().isEmpty)

        let host = UUID()
        store.togglePin(hostID: host, primaryKey: "")
        #expect(store.revision == 0)
        #expect(store.ranksSnapshot().isEmpty)

        let blob: [String: Any] = [
            "version": 99,
            "entries": [["hostID": host.uuidString, "workspaceKey": "w1"]],
        ]
        defaults.set(try JSONSerialization.data(withJSONObject: blob), forKey: "pinned-workspaces")
        let unknown = PinnedWorkspacesStore(defaults: defaults)
        #expect(!unknown.isPinned(hostID: host, workspaceKeys: ["w1"]))
    }
}
