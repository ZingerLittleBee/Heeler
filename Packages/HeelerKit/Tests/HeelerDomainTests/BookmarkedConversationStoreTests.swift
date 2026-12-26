import Foundation
import Testing

import HeelerCore
import HeelerCoreTestSupport
import HeelerDomain

@MainActor
@Suite struct BookmarkedConversationStoreTests {
    private let machine = HostMachine.Connection(Host(address: "one.example", username: "dev"))
    private let other = HostMachine.Connection(Host(address: "two.example", username: "dev"))
    private let first = ResumableConversation(
        program: .claude, sessionID: "11111111-1111-4111-8111-111111111111", title: "One", directory: "/home/dev/app")
    private let second = ResumableConversation(
        program: .codex, sessionID: "22222222-2222-4222-8222-222222222222", title: "Two", accountDirectory: "/home/dev/.codex-work")

    @Test func bookmarksListNewestFirstPerHost() {
        var tick = 0
        let store = BookmarkedConversationStore(now: { tick += 1; return Date(timeIntervalSince1970: Double(tick)) })
        store.add(first, on: machine)
        store.add(second, on: machine)
        store.add(first, on: other)

        #expect(store.bookmarks(on: machine).map(\.id) == [second.id, first.id])
        #expect(store.bookmarks(on: other).map(\.id) == [first.id])
        #expect(store.isBookmarked(first.id, on: machine))
        #expect(!store.isBookmarked(second.id, on: other))
    }

    @Test func bookmarkingAgainMovesItToTheTopWithoutADuplicate() {
        let store = BookmarkedConversationStore()
        store.add(first, on: machine)
        store.add(second, on: machine)

        var retitled = first
        retitled.title = nil
        store.add(retitled, on: machine)

        let kept = store.bookmarks(on: machine)
        #expect(kept.map(\.id) == [first.id, second.id])
        #expect(kept.first?.title == "One")
    }

    @Test func removingOneBookmarkLeavesTheRest() {
        let store = BookmarkedConversationStore()
        store.add(first, on: machine)
        store.add(second, on: machine)

        store.remove(first.id, on: machine)

        #expect(store.bookmarks(on: machine).map(\.id) == [second.id])
    }

    @Test func removingAHostsBookmarksLeavesOtherHosts() {
        let store = BookmarkedConversationStore()
        store.add(first, on: machine)
        store.add(first, on: other)

        store.removeAll(on: machine)

        #expect(store.bookmarks(on: machine).isEmpty)
        #expect(store.bookmarks(on: other).count == 1)
    }

    @Test func bookmarksSurviveARelaunchWithTheirPointer() throws {
        let defaults = InMemoryUserDefaults()
        let store = BookmarkedConversationStore(defaults: defaults)
        store.add(first, on: machine)
        store.add(second, on: machine)

        let reopened = BookmarkedConversationStore(defaults: defaults)
        let kept = reopened.bookmarks(on: machine)

        #expect(kept.map(\.id) == [second.id, first.id])
        let conversation = try #require(kept.last?.conversation)
        #expect(conversation.sessionID == first.sessionID)
        #expect(conversation.title == "One")
        #expect(conversation.directory == "/home/dev/app")
        #expect(kept.first?.conversation?.accountDirectory == "/home/dev/.codex-work")
    }

    @Test func aSavedListFromAnotherVersionIsLeftUntouched() throws {
        let defaults = InMemoryUserDefaults()
        let future = Data(#"{"version":99,"entries":[]}"#.utf8)
        defaults.set(future, forKey: BookmarkedConversationStore.defaultsKey)
        let store = BookmarkedConversationStore(defaults: defaults)
        #expect(store.bookmarks(on: machine).isEmpty)

        store.add(first, on: machine)

        #expect(store.isBookmarked(first.id, on: machine))
        #expect(defaults.data(forKey: BookmarkedConversationStore.defaultsKey) == future)
    }

    @Test func theListKeepsAtMostTheNewestThousand() throws {
        let connection = try Self.connectionJSON(machine)
        let maximum = BookmarkedConversationStore.maxEntries
        let saved = (0..<maximum).reversed().map { index in
            #"{"hostConnection":\#(connection),"program":"claude","sessionID":"s\#(index)","bookmarkedAt":0}"#
        }.joined(separator: ",")
        let defaults = InMemoryUserDefaults()
        defaults.set(Data(#"{"version":1,"entries":[\#(saved)]}"#.utf8), forKey: BookmarkedConversationStore.defaultsKey)
        let store = BookmarkedConversationStore(defaults: defaults)

        for index in maximum..<(maximum + 5) {
            store.add(ResumableConversation(program: .claude, sessionID: "s\(index)"), on: machine)
        }

        let kept = store.bookmarks(on: machine)
        #expect(kept.count == maximum)
        #expect(kept.first?.sessionID == "s\(maximum + 4)")
    }

    @Test func aBookmarkOfAProgramThisVersionLacksHasNoConversation() throws {
        let data = Data(
            #"{"version":1,"entries":[{"hostConnection":\#(try Self.connectionJSON(machine)),"program":"future","sessionID":"x","bookmarkedAt":0}]}"#.utf8)
        let defaults = InMemoryUserDefaults()
        defaults.set(data, forKey: BookmarkedConversationStore.defaultsKey)

        let store = BookmarkedConversationStore(defaults: defaults)

        #expect(store.bookmarks(on: machine).count == 1)
        #expect(store.bookmarks(on: machine).first?.conversation == nil)
    }

    private static func connectionJSON(_ connection: HostMachine.Connection) throws -> String {
        String(decoding: try JSONEncoder().encode(connection), as: UTF8.self)
    }
}
