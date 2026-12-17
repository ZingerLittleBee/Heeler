import Foundation
import Testing

@testable import HeelerCore
import HeelerCoreTestSupport

@MainActor
@Suite("Pinned agents store")
struct PinnedAgentsStoreTests {
    @Test func launchBeforeFirstUnlockKeepsSavedPins() throws {
        let saved = InMemoryUserDefaults()
        let host = UUID()
        PinnedAgentsStore(defaults: saved).togglePin(hostID: host, paneID: "w1:p1")
        let data = try #require(saved.data(forKey: "pinned-agents"))

        let defaults = InMemoryUserDefaults()
        var isUnlocked = false
        let store = PinnedAgentsStore(defaults: defaults, isProtectedDataAvailable: { isUnlocked })
        store.togglePin(hostID: host, paneID: "w1:p2")
        #expect(defaults.data(forKey: "pinned-agents") == nil)

        defaults.set(data, forKey: "pinned-agents")
        isUnlocked = true
        store.togglePin(hostID: host, paneID: "w1:p2")
        #expect(store.pinnedPaneIDs(for: host) == ["w1:p2", "w1:p1"])
    }

    @Test func togglePersistsAcrossInstances() throws {
        let defaults = InMemoryUserDefaults()
        let hostID = UUID()

        let store = PinnedAgentsStore(defaults: defaults)
        store.togglePin(hostID: hostID, paneID: "w1:p1")
        store.togglePin(hostID: hostID, paneID: "w1:p2")
        #expect(store.revision == 2)

        let reloaded = PinnedAgentsStore(defaults: defaults)
        #expect(reloaded.pinnedPaneIDs(for: hostID) == ["w1:p2", "w1:p1"])
        #expect(reloaded.isPinned(hostID: hostID, paneID: "w1:p2"))
        #expect(reloaded.pinRank(hostID: hostID, paneID: "w1:p2") == 0)
        #expect(reloaded.pinRank(hostID: hostID, paneID: "w1:p1") == 1)
    }

    @Test func togglePinsThenUnpins() throws {
        let defaults = InMemoryUserDefaults()
        let hostID = UUID()
        let store = PinnedAgentsStore(defaults: defaults)

        #expect(!store.isPinned(hostID: hostID, paneID: "w1:p1"))
        #expect(store.pinRank(hostID: hostID, paneID: "w1:p1") == nil)

        store.togglePin(hostID: hostID, paneID: "w1:p1")
        #expect(store.isPinned(hostID: hostID, paneID: "w1:p1"))
        #expect(store.pinRank(hostID: hostID, paneID: "w1:p1") == 0)

        store.togglePin(hostID: hostID, paneID: "w1:p1")
        #expect(!store.isPinned(hostID: hostID, paneID: "w1:p1"))
        #expect(store.pinnedPaneIDs(for: hostID).isEmpty)
        #expect(PinnedAgentsStore(defaults: defaults).pinnedPaneIDs(for: hostID).isEmpty)
    }

    @Test func rePinMovesTheEntryToMostRecent() throws {
        let defaults = InMemoryUserDefaults()
        let hostID = UUID()
        let store = PinnedAgentsStore(defaults: defaults)

        store.togglePin(hostID: hostID, paneID: "w1:p1")
        store.togglePin(hostID: hostID, paneID: "w1:p2")
        #expect(store.pinnedPaneIDs(for: hostID) == ["w1:p2", "w1:p1"])

        // Unpin then pin again: the new pin is most-recent, ahead of p2.
        store.togglePin(hostID: hostID, paneID: "w1:p1")
        store.togglePin(hostID: hostID, paneID: "w1:p1")
        #expect(store.pinnedPaneIDs(for: hostID) == ["w1:p1", "w1:p2"])
        #expect(store.pinRank(hostID: hostID, paneID: "w1:p1") == 0)
        #expect(store.pinRank(hostID: hostID, paneID: "w1:p2") == 1)
    }

    @Test func pinsAreIsolatedPerHost() throws {
        let defaults = InMemoryUserDefaults()
        let hostA = UUID()
        let hostB = UUID()
        let store = PinnedAgentsStore(defaults: defaults)

        store.togglePin(hostID: hostA, paneID: "w1:p1")
        store.togglePin(hostID: hostB, paneID: "w1:p1")
        store.togglePin(hostID: hostB, paneID: "w2:p9")

        #expect(store.pinnedPaneIDs(for: hostA) == ["w1:p1"])
        #expect(store.pinnedPaneIDs(for: hostB) == ["w2:p9", "w1:p1"])
        #expect(store.pinRank(hostID: hostB, paneID: "w2:p9") == 0)
        #expect(store.pinRank(hostID: hostB, paneID: "w1:p1") == 1)
        #expect(store.pinRank(hostID: hostA, paneID: "w1:p1") == 2)
        #expect(!store.isPinned(hostID: hostA, paneID: "w2:p9"))
        #expect(store.pinnedPaneIDs(for: UUID()).isEmpty)
    }

    @Test func retainingDropsOnlyThatHostsOtherPinsAndKeepsTheOrder() throws {
        let defaults = InMemoryUserDefaults()
        let store = PinnedAgentsStore(defaults: defaults)
        let hostA = UUID()
        let hostB = UUID()
        store.togglePin(hostID: hostA, paneID: "t1")
        store.togglePin(hostID: hostB, paneID: "t1")
        store.togglePin(hostID: hostA, paneID: "t2")
        store.togglePin(hostID: hostA, paneID: "t3")
        let revision = store.revision

        store.retainPins(hostID: hostA, paneIDs: ["t1", "t3", "t9"])

        #expect(store.pinnedPaneIDs(for: hostA) == ["t3", "t1"])
        #expect(store.pinnedPaneIDs(for: hostB) == ["t1"])
        #expect(store.revision == revision + 1)
        #expect(PinnedAgentsStore(defaults: defaults).pinnedPaneIDs(for: hostA) == ["t3", "t1"])
    }

    /// Every snapshot asks, and the Live Activity rebuilds on a revision.
    @Test func retainingWhatIsAllStillThereChangesNothing() throws {
        let defaults = InMemoryUserDefaults()
        let store = PinnedAgentsStore(defaults: defaults)
        let hostID = UUID()
        store.togglePin(hostID: hostID, paneID: "t1")
        let revision = store.revision

        store.retainPins(hostID: hostID, paneIDs: ["t1", "t2"])
        store.retainPins(hostID: UUID(), paneIDs: [])

        #expect(store.revision == revision)
        #expect(store.pinnedPaneIDs(for: hostID) == ["t1"])
    }

    @Test func removingAHostsPinsLeavesOtherHosts() throws {
        let defaults = InMemoryUserDefaults()
        let store = PinnedAgentsStore(defaults: defaults)
        let hostA = UUID()
        let hostB = UUID()
        store.togglePin(hostID: hostA, paneID: "t1")
        store.togglePin(hostID: hostB, paneID: "t1")
        store.togglePin(hostID: hostA, paneID: "t2")
        let revision = store.revision

        store.removePins(hostID: hostA)
        store.removePins(hostID: hostA)

        #expect(store.pinnedPaneIDs(for: hostA).isEmpty)
        #expect(store.pinnedPaneIDs(for: hostB) == ["t1"])
        #expect(store.revision == revision + 1)
        #expect(PinnedAgentsStore(defaults: defaults).pinnedPaneIDs(for: hostA).isEmpty)
        #expect(PinnedAgentsStore(defaults: defaults).pinnedPaneIDs(for: hostB) == ["t1"])
    }

    @Test func malformedDataStartsEmptyWithoutCrashing() throws {
        let defaults = InMemoryUserDefaults()
        defaults.set(Data("not json".utf8), forKey: "pinned-agents")

        let store = PinnedAgentsStore(defaults: defaults)
        #expect(store.pinnedPaneIDs(for: UUID()).isEmpty)

        let hostID = UUID()
        store.togglePin(hostID: hostID, paneID: "w1:p1")
        #expect(store.isPinned(hostID: hostID, paneID: "w1:p1"))
        #expect(PinnedAgentsStore(defaults: defaults).isPinned(hostID: hostID, paneID: "w1:p1"))
    }

    @Test func unknownVersionStartsEmptyWithoutCrashing() throws {
        let defaults = InMemoryUserDefaults()
        let hostID = UUID()
        let blob: [String: Any] = [
            "version": 99,
            "entries": [
                ["hostID": hostID.uuidString, "paneID": "w1:p1"]
            ],
        ]
        defaults.set(
            try JSONSerialization.data(withJSONObject: blob), forKey: "pinned-agents")

        let store = PinnedAgentsStore(defaults: defaults)
        #expect(!store.isPinned(hostID: hostID, paneID: "w1:p1"))
        #expect(store.pinnedPaneIDs(for: hostID).isEmpty)
    }

    @Test func danglingEntriesAreRetainedUntilUnpinned() throws {
        let defaults = InMemoryUserDefaults()
        let hostID = UUID()
        let store = PinnedAgentsStore(defaults: defaults)
        store.togglePin(hostID: hostID, paneID: "gone:pane")

        // The store never sees a live Agent list, so a closed pane cannot
        // drop its pin. Reload keeps the dangling entry.
        let reloaded = PinnedAgentsStore(defaults: defaults)
        #expect(reloaded.isPinned(hostID: hostID, paneID: "gone:pane"))
        #expect(reloaded.pinnedPaneIDs(for: hostID) == ["gone:pane"])
        #expect(reloaded.pinRank(hostID: hostID, paneID: "gone:pane") == 0)
    }

    @Test func rankLookupUpdatesContiguouslyAcrossRemoveAndRetain() throws {
        let defaults = InMemoryUserDefaults()
        let hostA = UUID()
        let hostB = UUID()
        let store = PinnedAgentsStore(defaults: defaults)

        store.togglePin(hostID: hostA, paneID: "p1")
        store.togglePin(hostID: hostB, paneID: "p2")
        store.togglePin(hostID: hostA, paneID: "p3")
        // Order now: A:p3 (0), B:p2 (1), A:p1 (2)
        #expect(store.pinRank(hostID: hostA, paneID: "p3") == 0)
        #expect(store.pinRank(hostID: hostB, paneID: "p2") == 1)
        #expect(store.pinRank(hostID: hostA, paneID: "p1") == 2)

        store.removePin(hostID: hostB, paneID: "p2")
        #expect(store.pinRank(hostID: hostB, paneID: "p2") == nil)
        #expect(store.pinRank(hostID: hostA, paneID: "p3") == 0)
        #expect(store.pinRank(hostID: hostA, paneID: "p1") == 1)

        store.retainPins(hostID: hostA, paneIDs: ["p1"])
        #expect(store.pinRank(hostID: hostA, paneID: "p3") == nil)
        #expect(store.pinRank(hostID: hostA, paneID: "p1") == 0)
    }
}
