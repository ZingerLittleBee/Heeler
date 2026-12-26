import Foundation
import Testing

import HeelerCore
import HeelerExtensionCore
import HeelerChatCore
import HeelerTransport
import HeelerDomain
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport
import HeelerTransportTestSupport
import HeelerDomainTestSupport

/// The Resume sheet makes a store each time it opens. A Host's last list
/// outlives the sheet in memory, so the next open shows it while it scans.
@MainActor
@Suite struct ResumeConversationStoreTests {
    private static let first = "11111111-1111-4111-8111-111111111111"
    private static let second = "22222222-2222-4222-8222-222222222222"
    private static let third = "33333333-3333-4333-8333-333333333333"

    @Test func aFirstOpenShowsLoadingUntilTheScanAnswers() async throws {
        let rig = try await Rig()
        defer { rig.end() }
        let scan = rig.scan(rig.host)
        await scan.setRows([.init(session: Self.first, title: "One")])
        await scan.hold()
        let store = rig.open()
        #expect(store.listings.isEmpty)

        let load = Task { await store.load() }
        try await Self.waitUntil { await scan.isWaiting }

        #expect(store.listings[.claude] == .loading)
        #expect(store.isLoading)
        await scan.release()
        await load.value
        #expect(Self.claudeSessions(store) == [Self.first])
        #expect(!store.isLoading)
    }

    @Test func aSecondOpenShowsTheLastListWhileTheScanRuns() async throws {
        let rig = try await Rig()
        defer { rig.end() }
        let scan = rig.scan(rig.host)
        await scan.setRows([.init(session: Self.first, title: "One"), .init(session: Self.second, title: "Two")])
        let opened = rig.open()
        await opened.load()
        // A program whose scan failed has no list to show again, so it alone waits.
        let unlisted = Set(opened.failures.map(\.program))
        #expect(!unlisted.contains(.claude))

        await scan.setRows([.init(session: Self.third, title: "Three"), .init(session: Self.first, title: "One")])
        await scan.hold()
        let reopened = rig.open()
        #expect(Self.claudeSessions(reopened) == [Self.first, Self.second])
        #expect(Set(reopened.listings.filter { $0.value == .loading }.keys) == unlisted)

        let load = Task { await reopened.load() }
        try await Self.waitUntil { await scan.isWaiting }
        #expect(Self.claudeSessions(reopened) == [Self.first, Self.second])
        #expect(Set(reopened.listings.filter { $0.value == .loading }.keys) == unlisted)
        #expect(reopened.groups.flatMap(\.conversations).map(\.conversation.sessionID) == [Self.first, Self.second])

        await scan.release()
        await load.value
        #expect(Self.claudeSessions(reopened) == [Self.third, Self.first])
        #expect(reopened.failures.filter { $0.program == .claude }.isEmpty)
    }

    @Test func aFailedRescanKeepsTheLastListAndSaysItFailed() async throws {
        let rig = try await Rig()
        defer { rig.end() }
        let scan = rig.scan(rig.host)
        await scan.setRows([.init(session: Self.first, title: "One")])
        await rig.open().load()

        await scan.setDown(true)
        let reopened = rig.open()
        await reopened.load()

        #expect(Self.claudeSessions(reopened) == [Self.first])
        #expect(reopened.failures.contains { $0.program == .claude })
        #expect(!reopened.isLoading)

        let again = rig.open()
        #expect(Self.claudeSessions(again) == [Self.first])
        #expect(again.failures.isEmpty)

        await scan.setDown(false)
        reopened.reload()
        await reopened.load()
        #expect(Self.claudeSessions(reopened) == [Self.first])
        #expect(reopened.failures.filter { $0.program == .claude }.isEmpty)
    }

    @Test func aFirstLoadThatFailsLeavesNothingToShowNextTime() async throws {
        let rig = try await Rig()
        defer { rig.end() }
        let scan = rig.scan(rig.host)
        await scan.setDown(true)
        let store = rig.open()
        await store.load()
        #expect(Self.claudeSessions(store) == nil)
        #expect(store.failures.contains { $0.program == .claude })

        #expect(rig.open().listings.isEmpty)
    }

    @Test func anotherHostShowsOnlyItsOwnList() async throws {
        let rig = try await Rig()
        defer { rig.end() }
        await rig.scan(rig.host).setRows([.init(session: Self.first, title: "One")])
        await rig.open().load()

        let other = rig.scan(rig.otherHost)
        await other.setRows([.init(session: Self.second, title: "Two")])
        await other.hold()
        let store = rig.open()
        store.selectedHostConnection = connection(rig.otherHost)
        #expect(store.listings.isEmpty)

        let load = Task { await store.load() }
        try await Self.waitUntil { await other.isWaiting }
        #expect(store.listings[.claude] == .loading)
        #expect(store.isLoading)
        #expect(store.groups.isEmpty)
        await other.release()
        await load.value
        #expect(Self.claudeSessions(store) == [Self.second])

        store.selectedHostConnection = connection(rig.host)
        #expect(Self.claudeSessions(store) == [Self.first])
        store.selectedHostConnection = connection(rig.otherHost)
        #expect(Self.claudeSessions(store) == [Self.second])
    }

    /// Every Server of a Host lists the same conversations, but the list is
    /// kept for the Server it was read through: one kept through another
    /// Server never shows in its place.
    @Test func aListKeptThroughOneServerDoesNotShowThroughAnother() async throws {
        let rig = try await Rig()
        defer { rig.end() }
        await rig.scan(rig.host).setRows([.init(session: Self.first, title: "One")])
        await rig.open().load()

        let sibling = rig.scan(rig.sibling)
        await sibling.setRows([.init(session: Self.second, title: "Two")])
        await sibling.hold()
        let store = ResumeConversationStore(hosts: [rig.sibling, rig.otherHost], console: rig.console)
        store.selectedHostConnection = connection(rig.sibling)
        #expect(store.readerHostID == rig.sibling.id)
        #expect(store.listings.isEmpty)

        let load = Task { await store.load() }
        try await Self.waitUntil { await sibling.isWaiting }
        #expect(store.listings[.claude] == .loading)
        await sibling.release()
        await load.value
        #expect(Self.claudeSessions(store) == [Self.second])
        #expect(Self.claudeSessions(rig.open()) == [Self.first])
    }

    /// The Server picked in the preview decides where a conversation resumes,
    /// not what the list shows.
    @Test func pickingAnotherServerKeepsTheListShowing() async throws {
        let rig = try await Rig()
        defer { rig.end() }
        await rig.scan(rig.host).setRows([.init(session: Self.first, title: "One")])
        await rig.scan(rig.sibling).setRows([.init(session: Self.first, title: "One")])
        let store = ResumeConversationStore(hosts: [rig.host, rig.sibling, rig.otherHost], console: rig.console)
        store.selectedHostConnection = connection(rig.host)
        await store.load()
        let key = store.loadKey
        let picked = try #require(store.selectedServerID)

        store.selectedServerID = picked == rig.host.id ? rig.sibling.id : rig.host.id
        #expect(store.selectedServerID != picked)
        #expect(store.loadKey == key)
        #expect(Self.claudeSessions(store) == [Self.first])
    }

    @Test func aTitleReadOnceIsNotReadAgain() async throws {
        let rig = try await Rig()
        defer { rig.end() }
        await rig.scan(rig.host).setRows([.init(session: Self.first, title: nil)])
        await rig.files.write(
            Self.userLine("Fix the flaky test", session: Self.first),
            at: "/home/dev/.claude/projects/-home-dev-app/\(Self.first).jsonl")
        let store = rig.open()
        await store.load()
        let listed = try #require(store.groups.first?.conversations.first)
        await store.readTitle(of: listed)
        #expect(store.title(of: listed) == "Fix the flaky test")

        await rig.files.clearRecords()
        let reopened = rig.open()
        let shown = try #require(reopened.groups.first?.conversations.first)
        #expect(reopened.title(of: shown) == "Fix the flaky test")
        await reopened.readTitle(of: shown)
        await reopened.load()
        let rescanned = try #require(reopened.groups.first?.conversations.first)
        await reopened.readTitle(of: rescanned)

        #expect(reopened.title(of: rescanned) == "Fix the flaky test")
        #expect(await rig.files.reads.isEmpty)
        #expect(await rig.files.listings.isEmpty)
        #expect(await rig.files.statuses.isEmpty)
    }

    /// A title read from the transcript, such as its newest prompt, is read
    /// again once the scan finds the transcript changed.
    @Test func aRowThatChangedReadsItsTitleAgain() async throws {
        let rig = try await Rig()
        defer { rig.end() }
        let scan = rig.scan(rig.host)
        await scan.setRows([.init(session: Self.first, title: nil, age: 600)])
        await rig.files.write(Self.userLine("Fix the flaky test", session: Self.first), at: Self.transcript(Self.first))
        let store = rig.open()
        await store.load()
        let listed = try #require(store.groups.first?.conversations.first)
        await store.readTitle(of: listed)
        #expect(store.title(of: listed) == "Fix the flaky test")

        await rig.files.write(Self.userLine("Ship the release", session: Self.first), at: Self.transcript(Self.first))
        await scan.setRows([.init(session: Self.first, title: nil, age: 0)])
        let reopened = rig.open()
        await reopened.load()
        let changed = try #require(reopened.groups.first?.conversations.first)
        #expect(changed != listed)
        await reopened.readTitle(of: changed)
        #expect(reopened.title(of: changed) == "Ship the release")

        #expect(rig.open().title(of: changed) == "Ship the release")
    }

    /// Two windows can read one row's title while a scan changes the row: a
    /// title read for the row as it was is not kept for the row as it is.
    @Test func aTitleReadForARowSinceReplacedIsNotKept() throws {
        let cache = ResumeListCache()
        let host = Host(address: "one.example", username: "dev")
        let conversation = ResumableConversation(program: .claude, sessionID: Self.first, modified: Date(timeIntervalSince1970: 1))
        let old = ListedConversation(conversation: conversation, root: "/home/dev/.claude/projects")
        var changed = conversation
        changed.modified = Date(timeIntervalSince1970: 2)
        let new = ListedConversation(conversation: changed, root: old.root)
        cache.keep([new], of: .claude, on: host.id, epoch: 0, scan: cache.beginScan())

        cache.keep(title: "New prompt", of: new, on: host.id, epoch: 0)
        cache.keep(title: "Old prompt", of: old, on: host.id, epoch: 0)

        #expect(cache.titles(on: host.id) == [new.id: "New prompt"])
    }

    /// The Server the sheet reads through can change while it is open, for
    /// example when it goes away and another Server of the Host takes over.
    /// What was read through the first never shows through the second.
    @Test func anotherReaderOnAnOpenSheetShowsOnlyItsOwnReads() async throws {
        let rig = try await Rig()
        defer { rig.end() }
        let recents = RecentLaunchStore()
        recents.rememberHost(rig.host.id)
        await rig.scan(rig.host).setRows([.init(session: Self.first, title: nil)])
        await rig.files.write(Self.userLine("Fix the flaky test", session: Self.first), at: Self.transcript(Self.first))
        let store = ResumeConversationStore(hosts: [rig.host, rig.sibling, rig.otherHost], console: rig.console)
        store.selectedHostConnection = connection(rig.host)
        #expect(store.readerHostID == rig.host.id)
        await store.load()
        let listed = try #require(store.groups.first?.conversations.first)
        await store.readTitle(of: listed)
        #expect(store.title(of: listed) == "Fix the flaky test")

        let sibling = rig.scan(rig.sibling)
        await sibling.setRows([.init(session: Self.second, title: nil), .init(session: Self.first, title: nil)])
        await sibling.hold()
        recents.rememberHost(rig.sibling.id)
        #expect(store.readerHostID == rig.sibling.id)
        #expect(store.listings.isEmpty)
        #expect(store.groups.isEmpty)

        let load = Task { await store.load() }
        try await Self.waitUntil { await sibling.isWaiting }
        #expect(store.readTitles.isEmpty)
        await sibling.release()
        await load.value
        #expect(Self.claudeSessions(store) == [Self.second, Self.first])
        #expect(store.readTitles.isEmpty)
    }

    @Test func theHomeDirectoryLearnedOnceShortensPathsAtOnce() async throws {
        let rig = try await Rig()
        defer { rig.end() }
        await rig.scan(rig.host).setRows([.init(session: Self.first, title: "One")])
        let store = rig.open()
        await store.load()
        #expect(store.displayPath("/home/dev/app") == "/home/dev/app")
        await store.loadDetails()
        #expect(store.displayPath("/home/dev/app") == "~/app")

        #expect(rig.open().displayPath("/home/dev/app") == "~/app")
        let other = rig.open()
        other.selectedHostConnection = connection(rig.otherHost)
        #expect(other.displayPath("/home/dev/app") == "/home/dev/app")
    }

    @Test func aMemoryWarningForgetsTheLastList() async throws {
        let rig = try await Rig()
        defer { rig.end() }
        let scan = rig.scan(rig.host)
        await scan.setRows([.init(session: Self.first, title: "One")])
        await rig.open().load()

        rig.console.handleMemoryWarning()

        await scan.hold()
        let store = rig.open()
        #expect(store.listings.isEmpty)
        let load = Task { await store.load() }
        try await Self.waitUntil { await scan.isWaiting }
        #expect(store.listings[.claude] == .loading)
        await scan.release()
        await load.value
    }

    @Test func anEditedHostForgetsItsLastList() async throws {
        let rig = try await Rig()
        defer { rig.end() }
        let scan = rig.scan(rig.host)
        await scan.setRows([.init(session: Self.first, title: "One")])
        await rig.open().load()

        let edited = Host(id: rig.host.id, address: "moved.example", username: "dev")
        rig.console.setHosts([edited, rig.otherHost])
        await rig.console.resolveHostPlatform(edited.id)

        await scan.hold()
        let store = ResumeConversationStore(hosts: [edited, rig.otherHost], console: rig.console)
        store.selectedHostConnection = connection(edited)
        #expect(store.listings.isEmpty)
        let load = Task { await store.load() }
        try await Self.waitUntil { await scan.isWaiting }
        #expect(store.listings[.claude] == .loading)
        await scan.release()
        await load.value
        #expect(Self.claudeSessions(store) == [Self.first])
    }

    // MARK: A Host replaced under a read

    @Test func aScanAnsweredAfterItsHostWasEditedLeavesNothingBehind() async throws {
        let rig = try await Rig()
        defer { rig.end() }
        let scan = rig.scan(rig.host)
        await scan.setRows([.init(session: Self.first, title: "One")])
        let store = rig.open()
        await scan.hold()
        let load = Task { await store.load() }
        try await Self.waitUntil { await scan.isWaiting }

        let edited = await rig.edit()
        await scan.release()
        await load.value

        #expect(Self.claudeSessions(store) == nil)
        #expect(rig.open(edited).listings.isEmpty)
    }

    @Test func aTitleReadAfterItsHostWasEditedIsNotKept() async throws {
        let rig = try await Rig()
        defer { rig.end() }
        let scan = rig.scan(rig.host)
        await scan.setRows([.init(session: Self.first, title: nil)])
        await rig.files.write(Self.userLine("Fix the flaky test", session: Self.first), at: Self.transcript(Self.first))
        let store = rig.open()
        await store.load()
        let listed = try #require(store.groups.first?.conversations.first)
        await scan.hold(.read)
        let read = Task { await store.readTitle(of: listed) }
        try await Self.waitUntil { await scan.isWaiting(.read) }

        let edited = await rig.edit()
        await rig.open(edited).load()
        await scan.release(.read)
        await read.value

        #expect(store.title(of: listed) != "Fix the flaky test")
        let next = rig.open(edited)
        let shown = try #require(next.groups.first?.conversations.first)
        #expect(next.title(of: shown) != "Fix the flaky test")
    }

    @Test func aHomeReadAfterItsHostWasEditedIsNotKept() async throws {
        let rig = try await Rig()
        defer { rig.end() }
        let scan = rig.scan(rig.host)
        await scan.setRows([.init(session: Self.first, title: "One")])
        let store = rig.open()
        await scan.hold(.home)
        let details = Task { await store.loadDetails() }
        try await Self.waitUntil { await scan.isWaiting(.home) }

        let edited = await rig.edit()
        await scan.release(.home)
        await details.value

        #expect(store.displayPath("/home/dev/app") == "/home/dev/app")
        await rig.open(edited).load()
        #expect(rig.open(edited).displayPath("/home/dev/app") == "/home/dev/app")
    }

    // MARK: Two sheets on one Host

    @Test func anOlderScanAnsweringLastDoesNotReplaceANewerList() async throws {
        let rig = try await Rig()
        defer { rig.end() }
        let scan = rig.scan(rig.host)
        await scan.hold()
        await scan.setRows([.init(session: Self.first, title: "One")])
        let older = rig.open()
        let olderLoad = Task { await older.load() }
        try await Self.waitUntil { await scan.waiting(.scan) == 1 }
        await scan.setRows([.init(session: Self.second, title: "Two")])
        let newer = rig.open()
        let newerLoad = Task { await newer.load() }
        try await Self.waitUntil { await scan.waiting(.scan) == 2 }

        await scan.releaseNewest(.scan)
        await newerLoad.value
        await scan.release()
        await olderLoad.value

        #expect(Self.claudeSessions(older) == [Self.first])
        #expect(Self.claudeSessions(newer) == [Self.second])
        #expect(Self.claudeSessions(rig.open()) == [Self.second])
    }

    // MARK: Search, filter and resume over a list that changes

    @Test func aFreshUntitledRowAsksForTheTitleSearchAgain() async throws {
        let rig = try await Rig()
        defer { rig.end() }
        let scan = rig.scan(rig.host)
        await scan.setRows([.init(session: Self.first, title: "One")])
        let store = rig.open()
        store.searchText = "flaky"
        await store.load()
        let key = store.untitledSearchKey

        await scan.setRows([.init(session: Self.second, title: nil), .init(session: Self.first, title: "One")])
        await rig.files.write(Self.userLine("Fix the flaky test", session: Self.second), at: Self.transcript(Self.second))
        store.reload()
        await store.load()

        #expect(store.untitledSearchKey != key)
        await store.readUntitledTitles()
        #expect(store.groups.flatMap(\.conversations).map(\.conversation.sessionID) == [Self.second])
    }

    @Test func anotherHostAsksForTheTitleSearchAgain() async throws {
        let rig = try await Rig()
        defer { rig.end() }
        await rig.scan(rig.host).setRows([.init(session: Self.first, title: nil)])
        await rig.scan(rig.otherHost).setRows([.init(session: Self.first, title: nil)])
        let store = rig.open()
        store.searchText = "flaky"
        await store.load()
        let key = store.untitledSearchKey

        store.selectedHostConnection = connection(rig.otherHost)
        await store.load()

        #expect(store.untitledSearchKey != key)
    }

    @Test func aTitleSearchStopsReadingWhenTheHostChanges() async throws {
        let rig = try await Rig()
        defer { rig.end() }
        let sessions = (1...6).map { "0000000\($0)-0000-4000-8000-000000000000" }
        let scan = rig.scan(rig.host)
        await scan.setRows(sessions.map { .init(session: $0, title: nil) })
        for session in sessions {
            await rig.files.write(Self.userLine("Fix the flaky test", session: session), at: Self.transcript(session))
        }
        let store = rig.open()
        await store.load()
        store.searchText = "flaky"
        await rig.files.clearRecords()
        await scan.hold(.read)
        let search = Task { await store.readUntitledTitles() }
        try await Self.waitUntil { await scan.waiting(.read) == 4 }

        store.selectedHostConnection = connection(rig.otherHost)
        await scan.release(.read)
        await search.value

        let read = Set(await rig.files.reads.map(\.path))
        #expect(read.count <= 4)
        #expect(store.readTitles.isEmpty)
    }

    @Test func aFilterWhoseLastRowGoesIsCleared() async throws {
        let rig = try await Rig()
        defer { rig.end() }
        let scan = rig.scan(rig.host)
        await scan.setRows([.init(session: Self.first, title: "One")])
        await rig.open().load()

        await scan.setRows([])
        await scan.hold()
        let store = rig.open()
        store.programFilter = .claude
        let load = Task { await store.load() }
        try await Self.waitUntil { await scan.isWaiting }
        #expect(store.programFilter == .claude)
        await scan.release()
        await load.value

        #expect(store.programFilter == nil)
    }

    @Test func aFilterKeepsToAProgramWhoseRescanFailed() async throws {
        let rig = try await Rig()
        defer { rig.end() }
        let scan = rig.scan(rig.host)
        await scan.setRows([.init(session: Self.first, title: "One")])
        await rig.open().load()

        await scan.setDown(true)
        let store = rig.open()
        store.programFilter = .claude
        await store.load()

        #expect(store.programFilter == .claude)
        #expect(store.groups.flatMap(\.conversations).map(\.conversation.sessionID) == [Self.first])
    }

    @Test func resumingAConversationAnAgentHasOpenOpensThatAgent() async throws {
        let rig = try await Rig()
        defer { rig.end() }
        await rig.scan(rig.host).setRows([.init(session: Self.first, title: "One")])
        await rig.open().load()
        let holder = ConsoleAgent(
            hostID: rig.host.id, hostName: rig.host.displayName,
            agent: Agent(
                terminalID: "t1", kind: "claude", title: "One", status: .idle, workspaceID: "w1", tabID: "tab1",
                paneID: "w1:p1", cwd: "/home/dev/app", revision: 1,
                agentSession: AgentSessionInfo(agent: "claude", kind: .id, source: "herdr:claude", value: Self.first)),
            workspaceLabel: "App", repositoryCheckout: nil)
        rig.projection(rig.host)?.agentsByPane = [holder.agent.paneID: holder]

        // The list shows before the sheet has asked who holds what.
        let store = rig.open()
        let listed = try #require(store.groups.first?.conversations.first)
        #expect(store.holder(of: listed) == nil)
        await store.resume(listed)

        #expect(store.resumeState == .started(holder.id))
        #expect(rig.projection(rig.host)?.launches == 0)
    }


    @Test func aBookmarkOutlivesTheListAndAListedOneTakesTheListsRow() async throws {
        let rig = try await Rig()
        defer { rig.end() }
        let scan = rig.scan(rig.host)
        await scan.setRows([.init(session: Self.first, title: "One"), .init(session: Self.second, title: "Two")])
        let store = rig.open()
        await store.load()
        let machine = try #require(connection(rig.host))
        rig.console.bookmarks.add(
            ResumableConversation(program: .claude, sessionID: Self.third, title: "Old", directory: "/home/dev/app"),
            on: machine)
        store.toggleBookmark(try #require(Self.listedRows(store).first { $0.conversation.sessionID == Self.first }))

        let rows = store.bookmarkedRows
        #expect(rows.map(\.listed.conversation.sessionID) == [Self.first, Self.third])
        #expect(rows.map(\.transcript) == [.present, .unchecked])
        #expect(rows.first?.listed.conversation.modified != nil)
        #expect(rows.last?.listed.conversation.title == "Old")
        #expect(Self.claudeSessions(store) == [Self.first, Self.second])
    }

    @Test func bookmarksBelongToTheHostTheyWereSavedOn() async throws {
        let rig = try await Rig()
        defer { rig.end() }
        let machine = try #require(connection(rig.host))
        rig.console.bookmarks.add(ResumableConversation(program: .claude, sessionID: Self.first, title: "One"), on: machine)

        #expect(rig.open().bookmarkedRows.count == 1)
        #expect(rig.open(rig.otherHost).bookmarkedRows.isEmpty)
    }

    @Test func removingABookmarkTakesItOutOfTheSection() async throws {
        let rig = try await Rig()
        defer { rig.end() }
        let machine = try #require(connection(rig.host))
        let store = rig.open()
        let saved = ResumableConversation(program: .claude, sessionID: Self.first, title: "One")
        rig.console.bookmarks.add(saved, on: machine)
        let row = try #require(store.bookmarkedRows.first)
        #expect(store.isBookmarked(row.listed))

        store.removeBookmark(row.listed)

        #expect(store.bookmarkedRows.isEmpty)
        #expect(!store.isBookmarked(row.listed))
    }

    @Test func theSearchAndProgramFilterNarrowTheBookmarkedSection() async throws {
        let rig = try await Rig()
        defer { rig.end() }
        let machine = try #require(connection(rig.host))
        let store = rig.open()
        rig.console.bookmarks.add(ResumableConversation(program: .claude, sessionID: Self.first, title: "Webhook retries"), on: machine)
        rig.console.bookmarks.add(ResumableConversation(program: .codex, sessionID: Self.second, title: "Audit export"), on: machine)

        store.searchText = "webhook"
        #expect(store.bookmarkedRows.map(\.listed.conversation.sessionID) == [Self.first])
        store.searchText = ""
        store.programFilter = .codex
        #expect(store.bookmarkedRows.map(\.listed.conversation.sessionID) == [Self.second])
    }

    @Test func aBookmarkWhoseTranscriptTheHostLacksIsMarkedMissing() async throws {
        let rig = try await Rig()
        defer { rig.end() }
        let scan = rig.scan(rig.host)
        await scan.setRows([.init(session: Self.first, title: "One")])
        let store = rig.open()
        await store.load()
        await store.loadDetails()
        let machine = try #require(connection(rig.host))
        rig.console.bookmarks.add(
            ResumableConversation(program: .claude, sessionID: Self.third, title: "Gone", directory: "/home/dev/app"),
            on: machine)
        #expect(store.bookmarkCheckKey?.unlisted == ["claude:" + Self.third])

        await store.checkBookmarkedTranscripts()

        #expect(store.bookmarkedRows.map(\.transcript) == [.missing])
        #expect(store.bookmarkedRows.first?.isMissing == true)
    }

    @Test func missingBookmarkCheckStillRunsWhileFilteredOut() async throws {
        let rig = try await Rig()
        defer { rig.end() }
        let scan = rig.scan(rig.host)
        await scan.setRows([.init(session: Self.first, title: "One")])
        let store = rig.open()
        await store.load()
        await store.loadDetails()
        let machine = try #require(connection(rig.host))
        rig.console.bookmarks.add(
            ResumableConversation(program: .claude, sessionID: Self.third, title: "Gone", directory: "/home/dev/app"),
            on: machine)
        store.searchText = "unrelated"

        await store.checkBookmarkedTranscripts()

        store.searchText = ""
        #expect(store.bookmarkedRows.map(\.transcript) == [.missing])
    }

    @Test(arguments: [ResumableProgram.pi, .omp])
    func aPiOrOmpBookmarkInAnAdditionalAccountIsFoundWhenUnlisted(program: ResumableProgram) async throws {
        let rig = try await Rig()
        defer { rig.end() }
        let account = program == .omp ? "/home/dev/.omp-work" : "/home/dev/.pi-work"
        let transcript = "\(account)/sessions/--home-dev-app--/2026-10-15_\(Self.third).jsonl"
        let lines = [
            #"{"type":"session","version":3,"id":"\#(Self.third)","cwd":"/home/dev/app"}"#,
            #"{"type":"message","id":"u1","parentId":null,"message":{"role":"user","content":"From work account"}}"#,
            #"{"type":"message","id":"a1","parentId":"u1","message":{"role":"assistant","content":[{"type":"text","text":"Done"}],"stopReason":"stop"}}"#,
        ]
        await rig.files.write(Data((lines.joined(separator: "\n") + "\n").utf8), at: transcript)
        let store = rig.open()
        await store.load()
        await store.loadDetails()
        let machine = try #require(connection(rig.host))
        rig.console.bookmarks.add(
            ResumableConversation(
                program: program, sessionID: Self.third, directory: "/home/dev/app", accountDirectory: account),
            on: machine)
        let row = try #require(store.bookmarkedRows.first)
        #expect(row.listed.root == "\(account)/sessions")

        await store.checkBookmarkedTranscripts()
        await store.readBookmarkTitle(of: row)

        #expect(store.bookmarkedRows.map(\.transcript) == [.present])
        #expect(store.bookmarkedRows.first?.isMissing == false)
        #expect(store.title(of: row.listed) == "From work account")
    }

    @Test func aDroidBookmarkInAnAdditionalAccountUsesNoReportedFolder() async throws {
        let rig = try await Rig()
        defer { rig.end() }
        let store = rig.open()
        let machine = try #require(connection(rig.host))
        rig.console.bookmarks.add(
            ResumableConversation(
                program: .droid, sessionID: Self.third, title: "Droid work", directory: "/home/dev/app",
                accountDirectory: "/home/dev/.factory-work"),
            on: machine)

        let row = try #require(store.bookmarkedRows.first)
        #expect(row.listed.root.isEmpty)
    }

    private static func listedRows(_ store: ResumeConversationStore) -> [ListedConversation] {
        guard case .listed(let rows) = store.listings[.claude] else { return [] }
        return rows
    }

    @Test func markingEveryLoadedRowDoneFetchesEarlierUndonePages() async throws {
        let rig = try await Rig()
        defer { rig.end() }
        let sessions = (1...25).map { String(format: "%08x-0000-4000-8000-000000000000", $0) }
        await rig.scan(rig.host).setRows(sessions.enumerated().map { index, session in
            .init(session: session, title: "Chat \(index + 1)", age: UInt32(index * 60))
        })
        let store = rig.open()
        await store.load()
        let firstPage = store.groups.flatMap(\.conversations)
        #expect(firstPage.count == HostConversationReader.limit)
        #expect(store.canLoadMoreFolders)

        for row in firstPage {
            store.toggleDone(row)
        }
        try await Self.waitUntil { !store.isLoadingMore && !store.groups.isEmpty }

        let visible = store.groups.flatMap(\.conversations).map(\.conversation.sessionID)
        #expect(visible == Array(sessions.dropFirst(HostConversationReader.limit)))
        #expect(store.hiddenDoneCount == HostConversationReader.limit)
        #expect(!store.canLoadMoreFolders)
    }

    @Test func loadingWhenFirstPageIsAllDoneAutomaticallyFetchesEarlierPage() async throws {
        let rig = try await Rig()
        defer { rig.end() }
        let sessions = (1...25).map { String(format: "%08x-0000-4000-8000-000000000000", $0) }
        await rig.scan(rig.host).setRows(sessions.enumerated().map { index, session in
            .init(session: session, title: String(format: "Chat %02d", index + 1), age: UInt32(index * 60))
        })
        let hostConnection = try #require(connection(rig.host))
        let firstPageIDs = sessions.prefix(HostConversationReader.limit).map {
            ResumableConversation(program: .claude, sessionID: $0).id
        }
        rig.console.doneConversations.markDone(firstPageIDs, on: hostConnection)

        let store = rig.open()
        await store.load()
        let expected = Array(sessions.dropFirst(HostConversationReader.limit))
        #expect(store.groups.flatMap(\.conversations).map(\.conversation.sessionID) == expected)
        #expect(store.hiddenDoneCount == HostConversationReader.limit)

        let titleSorted = rig.open()
        titleSorted.sortOrder = .titleAscending
        await titleSorted.load()
        #expect(titleSorted.groups.flatMap(\.conversations).map(\.conversation.sessionID) == expected)
    }

    @Test func allDoneBeyondAutoBackfillCapStillOffersEarlierPages() async throws {
        let rig = try await Rig()
        defer { rig.end() }
        let total = HostConversationReader.limit * 4 + 5
        let sessions = (1...total).map { String(format: "%08x-0000-4000-8000-000000000000", $0) }
        await rig.scan(rig.host).setRows(sessions.enumerated().map { index, session in
            .init(session: session, title: "Chat \(index + 1)", age: UInt32(index * 60))
        })
        let hostConnection = try #require(connection(rig.host))
        let doneIDs = sessions.prefix(HostConversationReader.limit * 4).map {
            ResumableConversation(program: .claude, sessionID: $0).id
        }
        rig.console.doneConversations.markDone(doneIDs, on: hostConnection)

        let store = rig.open()
        await store.load()
        #expect(store.groups.isEmpty)
        #expect(store.canLoadMoreFolders)
        #expect(store.canLoadMore)

        store.loadMoreFolders()
        try await Self.waitUntil { !store.isLoadingMore && !store.groups.isEmpty }

        let visible = store.groups.flatMap(\.conversations).map(\.conversation.sessionID)
        #expect(visible == Array(sessions.suffix(5)))
        #expect(!store.canLoadMoreFolders)
    }

    @Test func restoreAllPlacesAntigravityInMatchingWorkspaceOrSavedDirectory() async throws {
        let rig = try await Rig()
        defer { rig.end() }
        let projection = try #require(rig.projection(rig.host))
        projection.launchSucceeds = true
        projection.workspaces = [
            ConsoleWorkspace(id: "w-proj", label: "Proj", launchDirectory: "/home/dev/proj")
        ]
        rig.console.setHosts([rig.host, rig.otherHost, rig.sibling])
        await rig.console.resolveHostPlatform(rig.host.id)
        let agyLine = #"{"type":"user_input","timestamp":"2026-11-01T00:00:00.000Z","content":"hi"}"# + "\n"
        for session in [Self.first, Self.second] {
            let folder = AgyTranscriptLocator.folder(
                in: "/home/dev/\(AgyTranscriptLocator.defaultRoot)", id: session)
            let path = AgyTranscriptLocator.transcriptPath(inFolder: folder)
            await rig.files.write(agyLine, at: path)
        }
        let hostConnection = try #require(connection(rig.host))
        let stash = Stash(
            hostConnection: hostConnection, serverID: rig.host.id, title: "Agy", directory: "/home/dev/proj",
            createdAt: Date(timeIntervalSince1970: 1),
            agents: [
                StashedAgent(
                    ResumableConversation(program: .agy, sessionID: Self.first, directory: "~/proj"), name: "in-ws"),
                StashedAgent(
                    ResumableConversation(program: .agy, sessionID: Self.second, directory: "/home/dev/other"),
                    name: "new-ws"),
            ])
        let model = StashRestoreModel(hosts: [rig.host], console: rig.console)
        await model.restoreAll(stash)

        #expect(projection.startedInWorkspace.map(\.workspaceID) == ["w-proj"])
        #expect(projection.startedNewWorkspaces.map(\.directory) == ["/home/dev/other"])
        #expect(model.restoredCount(in: stash) == 2)
    }

    @Test func restoreAllTargetsOriginServerAndChecksEveryServerForOpenConversations() async throws {
        let rig = try await Rig()
        defer { rig.end() }
        let hostProjection = try #require(rig.projection(rig.host))
        let siblingProjection = try #require(rig.projection(rig.sibling))
        hostProjection.launchSucceeds = true
        siblingProjection.launchSucceeds = true
        await rig.files.write(Self.userLine("One", session: Self.first), at: Self.transcript(Self.first))
        await rig.files.write(Self.userLine("Two", session: Self.second), at: Self.transcript(Self.second))
        await rig.files.write("ok", at: "/home/dev/app/README.md")
        await rig.scan(rig.host).setRows([
            .init(session: Self.first, title: "One"),
            .init(session: Self.second, title: "Two"),
        ])
        await rig.scan(rig.sibling).setRows([
            .init(session: Self.first, title: "One"),
            .init(session: Self.second, title: "Two"),
        ])
        hostProjection.agentsByPane["w1:p2"] = ConsoleAgent(
            hostID: rig.host.id, hostName: rig.host.displayName,
            agent: Agent(
                terminalID: "term-2", kind: "claude", title: "Two", status: .idle,
                workspaceID: "w1", tabID: "w1:t2", paneID: "w1:p2", cwd: "/home/dev/app", revision: 1,
                agentSession: AgentSessionInfo(
                    agent: "claude", kind: .id, source: "herdr:claude", value: Self.second)),
            workspaceLabel: "App", repositoryCheckout: nil)

        let hostConnection = try #require(connection(rig.host))
        let stash = Stash(
            hostConnection: hostConnection, serverID: rig.sibling.id, title: "App", directory: "/home/dev/app",
            createdAt: Date(timeIntervalSince1970: 1),
            agents: [
                StashedAgent(
                    ResumableConversation(program: .claude, sessionID: Self.first, directory: "/home/dev/app"),
                    name: "One"),
                StashedAgent(
                    ResumableConversation(program: .claude, sessionID: Self.second, directory: "/home/dev/app"),
                    name: "Two"),
            ])
        let model = StashRestoreModel(hosts: [rig.host, rig.sibling], console: rig.console)
        await model.restoreAll(stash)

        #expect(hostProjection.launches == 0)
        #expect(siblingProjection.launches == 1)
        #expect(model.outcomes[stash.id]?[stash.agents[1].id] == .alreadyOpen)
        #expect(model.restoredCount(in: stash) == 2)
    }

    @Test func restoreAllUsesSecondAccountDirectoryFromListingOrUnlistedRoot() async throws {
        let rig = try await Rig()
        defer { rig.end() }
        let projection = try #require(rig.projection(rig.host))
        projection.launchSucceeds = true
        let secondAccount = "/home/dev/.claude-work"
        await rig.files.write("ok", at: "/home/dev/app/README.md")
        await rig.files.write(
            Self.userLine("Listed work", session: Self.first),
            at: "\(secondAccount)/projects/-home-dev-app/\(Self.first).jsonl")
        await rig.files.write(
            Self.userLine("Unlisted work", session: Self.second),
            at: "\(secondAccount)/projects/-home-dev-app/\(Self.second).jsonl")
        projection.extraConfigRoots[.claude] = [secondAccount]
        await rig.scan(rig.host).setSecondAccountRows(
            [.init(session: Self.first, title: "Listed work")], atRootIndex: 1)

        let hostConnection = try #require(connection(rig.host))
        let stash = Stash(
            hostConnection: hostConnection, serverID: rig.host.id, title: "Work", directory: "/home/dev/app",
            createdAt: Date(timeIntervalSince1970: 1),
            agents: [
                StashedAgent(
                    ResumableConversation(program: .claude, sessionID: Self.first, directory: "/home/dev/app"),
                    name: "One"),
                StashedAgent(
                    ResumableConversation(
                        program: .claude, sessionID: Self.second, directory: "/home/dev/app",
                        accountDirectory: secondAccount),
                    name: "Two"),
            ])
        let model = StashRestoreModel(hosts: [rig.host], console: rig.console)
        await model.restoreAll(stash)

        #expect(model.restoredCount(in: stash) == 2)
        #expect(
            projection.startedRequests.map { $0.environment["CLAUDE_CONFIG_DIR"] }
                == [secondAccount, secondAccount])
    }

    // MARK: Rig

    @MainActor
    private struct Rig {
        let console: ConsoleStore
        let host = Host(address: "one.example", username: "dev")
        let otherHost = Host(address: "two.example", username: "dev")
        /// Another Server of `host`'s machine.
        let sibling = Host(address: "one.example", username: "dev")
        let files = VirtualHostFiles()
        private let scans: [Host.ID: ScriptedScan]
        private let projections = Projections()

        init() async throws {
            let scans = [host.id: ScriptedScan(), otherHost.id: ScriptedScan(), sibling.id: ScriptedScan()]
            self.scans = scans
            let files = files
            let projections = projections
            console = ConsoleStore(
                makeProjection: { host in
                    let projection = ResumeProjection(host: host, scan: scans[host.id] ?? ScriptedScan(), files: files)
                    projections.byHost[host.id] = projection
                    return projection
                })
            console.setHosts([host, otherHost, sibling])
            await console.resolveHostPlatform(host.id)
            await console.resolveHostPlatform(otherHost.id)
            await console.resolveHostPlatform(sibling.id)
            let programs = ResumableProgram.allCases.filter { console.readsConversations(of: $0.chatProgram, on: host.id) }
            try #require(programs.contains(.claude))
        }

        func scan(_ host: Host) -> ScriptedScan {
            scans[host.id] ?? ScriptedScan()
        }

        func projection(_ host: Host) -> ResumeProjection? {
            projections.byHost[host.id]
        }

        /// What presenting the sheet does: a new store, on `host`.
        func open(_ host: Host? = nil) -> ResumeConversationStore {
            let host = host ?? self.host
            let store = ResumeConversationStore(hosts: [host, otherHost], console: console)
            store.selectedHostConnection = connection(host)
            return store
        }

        /// `host` under the same id at another address, as an edit saves it:
        /// the Console ends its connection and starts one for the new entry.
        func edit() async -> Host {
            let edited = Host(id: host.id, address: "moved.example", username: "dev")
            console.setHosts([edited, otherHost, sibling])
            await console.resolveHostPlatform(edited.id)
            return edited
        }

        func end() {
            console.setHosts([])
        }
    }

    private static func claudeSessions(_ store: ResumeConversationStore) -> [String]? {
        guard case .listed(let conversations) = store.listings[.claude] else { return nil }
        return conversations.map(\.conversation.sessionID)
    }

    private static func userLine(_ text: String, session: String) -> String {
        let uuid = UUID().uuidString.lowercased()
        return
            #"{"type":"user","uuid":"\#(uuid)","parentUuid":null,"timestamp":"2026-11-01T00:00:00.000Z","cwd":"/home/dev/app","sessionId":"\#(session)","message":{"role":"user","content":"\#(text)"}}"#
            + "\n"
    }

    private static func transcript(_ session: String) -> String {
        "/home/dev/.claude/projects/-home-dev-app/\(session).jsonl"
    }

    private static func waitUntil(_ condition: () async -> Bool) async throws {
        for _ in 0..<400 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("The condition never held.")
    }
}

/// The Host a sheet picks in its title menu: the machine `host` is a Server of.
@MainActor
private func connection(_ host: Host) -> HostMachine.Connection? {
    LaunchHostChoice.grouped([host]).first?.id
}

/// A Host's answer to the conversation scan: Claude Code rows, newest first,
/// which a test can hold back or fail along with the Host's other reads.
private actor ScriptedScan {
    struct Row {
        let session: String
        let title: String?
        /// When the transcript last changed, seconds before a fixed time.
        var age: UInt32?
    }

    struct Down: Error {}

    enum Step: Hashable {
        case scan, read, home, status, accounts, launch
    }

    private var rows: [Row] = []
    private var secondAccountRows: [Int: [Row]] = [:]
    private var isDown = false
    private var held: Set<Step> = []
    private var waiters: [Step: [CheckedContinuation<Void, Never>]] = [:]

    var isWaiting: Bool { waiting(.scan) > 0 }

    func isWaiting(_ step: Step) -> Bool { waiting(step) > 0 }

    func waiting(_ step: Step) -> Int { waiters[step]?.count ?? 0 }

    func setRows(_ rows: [Row]) {
        self.rows = rows
    }

    func setSecondAccountRows(_ rows: [Row], atRootIndex index: Int) {
        secondAccountRows[index] = rows
    }

    func setDown(_ isDown: Bool) {
        self.isDown = isDown
    }

    /// Every such step from now on waits for `release`.
    func hold(_ step: Step = .scan) {
        held.insert(step)
    }

    func release(_ step: Step = .scan) {
        held.remove(step)
        for waiter in waiters.removeValue(forKey: step) ?? [] { waiter.resume() }
    }

    /// Lets the step that began last answer, leaving the earlier ones waiting.
    func releaseNewest(_ step: Step) {
        waiters[step]?.popLast()?.resume()
    }

    func pass(_ step: Step) async {
        guard held.contains(step) else { return }
        await withCheckedContinuation { waiters[step, default: []].append($0) }
    }

    func home() async throws -> String {
        await pass(.home)
        if isDown { throw Down() }
        return "/home/dev"
    }

    func listing(for request: HostConversationScan.Request) async throws -> HostConversationScan.Listing {
        // What the Host holds when the scan starts is what it answers with.
        let rows = rows
        let extraRows = secondAccountRows
        await pass(.scan)
        if isDown { throw Down() }
        let now: UInt32 = 1_800_000_000
        var lines = [HostConversationScan.beginMarker(request.nonce)]
        for program in HostConversationScan.Program.allCases {
            for index in (request.roots[program] ?? []).indices {
                lines.append("P \(program.rawValue) \(index)")
                let sectionRows = program == .claude ? (index == 0 ? rows : (extraRows[index] ?? [])) : []
                for (age, row) in sectionRows.enumerated() {
                    lines.append("F \(now - (row.age ?? UInt32(age) * 60)) \(row.session).jsonl")
                    lines.append(
                        #"L {"type":"user","uuid":"\#(UUID().uuidString.lowercased())","parentUuid":null,"cwd":"/home/dev/app","sessionId":"\#(row.session)","message":{"role":"user","content":"hi"}}"#)
                    if let title = row.title {
                        lines.append(#"L {"type":"custom-title","customTitle":"\#(title)","sessionId":"\#(row.session)"}"#)
                    }
                }
                lines.append("E \(program.rawValue) \(index)")
            }
        }
        lines.append(HostConversationScan.endMarker(request.nonce))
        return try HostConversationScan.parse(stdout: Data(lines.joined(separator: "\n").utf8), request: request)
    }
}

@MainActor
private final class Projections {
    var byHost: [Host.ID: ResumeProjection] = [:]
}

/// A connected POSIX Host that answers the scan and serves its files.
@MainActor
private final class ResumeProjection: ConsoleHostProjection {
    static let launchedPane = "w9:p9"

    var host: Host
    var launches = 0
    var launchSucceeds = false
    var startedRequests: [AgentLaunchRequest] = []
    var startedInWorkspace: [AgentLaunchRequest] = []
    var startedNewWorkspaces: [NewWorkspaceSpec] = []
    var extraConfigRoots: [SupportedAgentKind: [String]] = [:]
    private let accounts = ScriptedTransport()
    let scan: ScriptedScan
    let files: VirtualHostFiles
    var status: EventsSessionStatus? = .connected
    var standingFailure: TransportError? = nil
    var latency: Duration? = nil
    var routeID: UUID? = nil
    var syncError: String? = nil
    var leakedEnvironmentNames: Set<String> = []
    var transportGeneration: UInt64 = 0
    var isAwaitingSnapshot = false
    var workspaces: [ConsoleWorkspace] = []
    var removedWorktreesByAgent: [ConsoleAgent.ID: WorktreeRemovalReceipt] = [:]
    var terminalsByPane: [String: ConsoleTerminal] = [:]
    var agentsByPane: [String: ConsoleAgent] = [:]
    var lastKnownAgentsByPane: [String: ConsoleAgent] = [:]
    var sidebarRevision: UInt64 = 0
    var terminalLabelKeys: [String] = []
    let keepsDetailsToInventory = false
    let leftInventoryMessage = TerminalStatusPresentation.coreGoneMessage
    let leftInventoryError = TransportError.herdrCoreTerminalGone

    init(host: Host, scan: ScriptedScan, files: VirtualHostFiles) {
        self.host = host
        self.scan = scan
        self.files = files
    }

    func start(isActive _: Bool) {}
    func resume() async {}
    func revalidate() async {}
    func handleNetworkPathChange() async {}
    func suspend() async {}
    func retry() async {}
    func cancelConnecting() async {}
    func end() {}
    func refreshTerminalInventory() async {}
    func refreshSidebarMetadata() async {}
    func setShownAgents(_: Set<String>) {}
    func promptAgent(_: AgentPromptParams) async throws -> Agent { throw TransportError.cancelled }
    func availableAgentKinds() async throws -> [SupportedAgentKind] { throw TransportError.cancelled }
    func startAgent(_ request: AgentLaunchRequest) async throws -> Agent {
        launches += 1
        startedRequests.append(request)
        startedInWorkspace.append(request)
        await scan.pass(.launch)
        if launchSucceeds {
            let pane = "w\(launches):p\(launches)"
            return Agent(
                terminalID: "t\(launches)", kind: request.kind, title: "", status: .unknown,
                workspaceID: request.workspaceID ?? "w9", tabID: "tab\(launches)",
                paneID: pane, cwd: request.cwd ?? "/home/dev/app", revision: 0)
        }
        throw TransportError.cancelled
    }
    func startAgentInNewWorktree(_: AgentLaunchRequest, worktree _: WorktreeSpec) async throws -> Agent {
        throw TransportError.cancelled
    }
    func startAgentInNewWorkspace(_ request: AgentLaunchRequest, workspace: NewWorkspaceSpec) async throws -> Agent {
        launches += 1
        startedRequests.append(request)
        startedNewWorkspaces.append(workspace)
        await scan.pass(.launch)
        if launchSucceeds {
            return Agent(
                terminalID: "t9", kind: request.kind, title: "", status: .unknown, workspaceID: "w9", tabID: "tab9",
                paneID: Self.launchedPane, cwd: workspace.directory, revision: 0)
        }
        throw TransportError.cancelled
    }
    func createShellTerminal(_: ShellTerminalCreationRequest) async throws -> ShellTerminalIdentity {
        throw TransportError.cancelled
    }
    func createShellWorkspace(_: NewWorkspaceSpec, tabLabel _: String?) async throws -> ShellTerminalIdentity {
        throw TransportError.cancelled
    }
    func paneExists(_: String) async throws -> Bool { throw TransportError.cancelled }
    func closePane(_: String) async throws {}
    func closeTab(_: String) async throws {}
    func listWorktrees(forWorkspaceID _: String) async throws -> WorktreeListResponse {
        throw TransportError.cancelled
    }
    func removeWorktree(_: WorktreeRemovalRequest) async throws -> WorktreeRemovalReceipt {
        throw TransportError.cancelled
    }
    func worktreeRemovalRisk(_: WorktreeRemovalRequest) async throws -> WorktreeRemovalRisk? {
        throw TransportError.cancelled
    }
    func focusAgent(_: String) async throws {}
    func renameAgent(_: String, name _: String?) async throws {}
    func renameWorkspace(_: String, label _: String) async throws {}
    func agentInfo(paneID _: String) async throws -> Agent { throw TransportError.cancelled }
    func processInfo(paneID _: String) async throws -> PaneProcessInfo { throw TransportError.cancelled }
    func readAgentScreen(_: String) async throws -> ANSIScreen { throw TransportError.cancelled }
    func readTerminalScreen(_: String) async throws -> ANSIScreen { throw TransportError.cancelled }
    func sendAgentKeys(_: [String], to _: String) async throws {}
    func pasteIntoAgent(_: String, paneID _: String) async throws {}
    func terminalRunner() -> TerminalSessionRunner { { _, _ in } }
    func imageStager(beside _: String, keepingTo _: TerminalCorePin) -> ImageStager {
        { _, _ in throw TransportError.cancelled }
    }
    func fileStager(beside _: String, keepingTo _: TerminalCorePin) -> FileStager {
        { _, _ in throw TransportError.cancelled }
    }
    func sessionFileReader() -> SessionFileReader { { _ in throw TransportError.cancelled } }
    func modelContextWindowResolver() -> ModelContextWindowResolver { { _ in throw TransportError.cancelled } }
    func chatHostFiles() -> ChatHostFiles {
        let scan = scan
        let served = files.hostFiles()
        let extraRoots = extraConfigRoots
        var files = ChatHostFiles(
            status: { path in
                await scan.pass(.status)
                return try await served.status(path)
            },
            list: served.list,
            read: { range in
                await scan.pass(.read)
                return try await served.read(range)
            },
            home: { try await scan.home() },
            accountDirectories: { kind in extraRoots[kind] ?? [] })
        files.scanConversations = { try await scan.listing(for: $0) }
        return files
    }
    func remoteHomeDirectory() async throws -> String { throw TransportError.cancelled }
    func listRemoteDirectories(at _: String) async throws -> RemoteDirectoryListing {
        throw TransportError.cancelled
    }
    func withHostServices<Value: Sendable>(
        _ operation: @escaping @Sendable (any HostServices) async throws -> Value
    ) async throws -> Value {
        try await operation(ScriptedCoreServices(home: "/home/dev"))
    }
    /// Where the Host's Account file is read from.
    func withNotificationTransport<Value: Sendable>(
        _ operation: @escaping @Sendable (any Transport) async throws -> Value
    ) async throws -> Value {
        await scan.pass(.accounts)
        return try await operation(accounts)
    }
}
