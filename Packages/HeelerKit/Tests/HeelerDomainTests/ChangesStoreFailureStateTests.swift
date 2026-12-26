import Foundation
import Testing

import HeelerCore
import HeelerChatCore
import HeelerTransport
import HeelerDomain
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport
import HeelerTransportTestSupport
import HeelerDomainTestSupport

@MainActor
@Suite("Changes store failure states")
struct ChangesStoreFailureStateTests {
    private static func store(_ transport: ScriptedTransport) -> ChangesStore {
        ChangesStore(directory: { "/home/dev/src/app/pkg" }) { request in
            try await transport.readChanges(request)
        }
    }

    @Test func failuresHaveDistinctStatesAndAPullTriesAgain() async throws {
        let cases: [(ChangesReadError, ChangesStore.Phase)] = [
            (.gitMissing, .gitMissing),
            (.gitTooOld("2.16.6"), .gitTooOld("2.16.6")),
            (.notOwnedByAccount, .notOwnedByAccount),
            (.directoryMissing, .directoryMissing),
            (.incomplete, .incomplete),
            (.notAGitWorkingTree, .notAGitWorkingTree),
            (.gitFailed("fatal: unable to read tree object"), .failed("fatal: unable to read tree object")),
            (.unavailable, .failed(ChangesReadError.unavailable.message)),
        ]
        let clean = try ChangesStoreTests.read(GitProbeRecordings.clean)
        for (error, expected) in cases {
            let transport = ScriptedTransport()
            await transport.scriptChangesReads([.success(clean), .failure(error), .success(clean)])
            let store = Self.store(transport)
            await store.appear()
            await store.refresh()
            #expect(store.phase == expected)
            #expect(store.checkout == nil)
            #expect(!store.timedOutKeepingContent)
            #expect(!store.isRefreshing)
            await store.appear()
            #expect(await transport.changesReadRequests.count == 2)
            await store.refresh()
            #expect(store.phase == .loaded(clean.changes))
            #expect(await transport.changesReadRequests.count == 3)
        }
    }

    @Test func aTimedOutFirstReadWaitsForAPullRatherThanRetryingOnAppear() async throws {
        let transport = ScriptedTransport()
        let clean = try ChangesStoreTests.read(GitProbeRecordings.clean)
        await transport.scriptChangesReads([.failure(TransportError.gitTimedOut), .success(clean)])
        let store = Self.store(transport)
        await store.appear()
        #expect(store.phase == .timedOut)
        #expect(!store.timedOutKeepingContent)
        await store.appear()
        #expect(store.phase == .timedOut)
        #expect(await transport.changesReadRequests.count == 1)
        await store.refresh()
        #expect(store.phase == .loaded(clean.changes))
        #expect(await transport.changesReadRequests.count == 2)
    }

    @Test func aTimedOutRefreshKeepsTheReadUntilASuccessfulPull() async throws {
        let transport = ScriptedTransport()
        let first = try ChangesStoreTests.read(GitProbeRecordings.subdir)
        let next = try ChangesStoreTests.read(GitProbeRecordings.clean)
        await transport.scriptChangesReads([
            .success(first), .failure(TransportError.gitTimedOut), .success(next),
        ])
        let store = Self.store(transport)
        await store.appear()
        await store.refresh()
        #expect(store.phase == .loaded(first.changes))
        #expect(store.checkout == first.changes.checkout)
        #expect(store.directoryPrefix == first.directoryPrefix)
        #expect(store.timedOutKeepingContent)
        #expect(!store.isRefreshing)
        await store.appear()
        #expect(await transport.changesReadRequests.count == 2)

        let gate = ScriptedTransportCallGate()
        await transport.gateNextChangesRead(using: gate)
        let pull = Task { await store.refresh() }
        await gate.waitForEntry()
        #expect(store.phase == .loaded(first.changes))
        #expect(store.timedOutKeepingContent)
        #expect(store.isRefreshing)
        await gate.open()
        await pull.value
        #expect(store.phase == .loaded(next.changes))
        #expect(!store.timedOutKeepingContent)
        #expect(!store.isRefreshing)
    }

    @Test func aDifferentFailureReplacesTheKeptReadAndTimeoutNotice() async throws {
        let transport = ScriptedTransport()
        await transport.scriptChangesReads([
            .success(try ChangesStoreTests.read(GitProbeRecordings.clean)),
            .failure(TransportError.gitTimedOut), .failure(ChangesReadError.directoryMissing),
        ])
        let store = Self.store(transport)
        await store.appear()
        await store.refresh()
        #expect(store.timedOutKeepingContent)
        await store.refresh()
        #expect(store.phase == .directoryMissing)
        #expect(!store.timedOutKeepingContent)
        #expect(store.directoryPrefix.isEmpty)
    }

    /// A read that finds no Checkout closes the open diff, which would
    /// otherwise cover the failure; a failure that says nothing about the
    /// Checkout keeps it.
    @Test func aCheckoutThatIsGoneClosesTheOpenDiff() async throws {
        let read = try ChangesStoreTests.read(GitProbeRecordings.tracking)
        let file = try #require(read.changes.files.first { !$0.isUntrackedDirectory })
        let cases: [(ChangesReadError, closes: Bool)] = [
            (.notAGitWorkingTree, true), (.directoryMissing, true),
            (.incomplete, false), (.gitFailed("fatal: bad object"), false),
        ]
        for (error, closes) in cases {
            let transport = ScriptedTransport()
            await transport.scriptChangesReads([.success(read), .failure(error)])
            let store = Self.store(transport)
            await store.appear()
            store.openDiff(file)
            #expect(store.fileDiff.current != nil)
            await store.refresh()
            #expect((store.fileDiff.current == nil) == closes, "\(error)")
        }
    }
}
