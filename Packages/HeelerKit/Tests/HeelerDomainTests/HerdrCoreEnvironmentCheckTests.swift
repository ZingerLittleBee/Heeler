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

/// The leaked-environment check through the Host session, over the real framed
/// transport and link, with the exec and the core scripted.
/// `scripts/test-herdr-core-environment-check.py` runs the script itself.
@Suite(.timeLimit(.minutes(1)))
struct HerdrCoreEnvironmentCheckTests {
    private final class Reader: @unchecked Sendable {
        private var updates: AsyncStream<HerdrCoreHostSessionUpdate>.Iterator
        private var answers: AsyncStream<Void>.Iterator

        init(_ session: HerdrCoreHostSession) {
            updates = session.updates.makeAsyncIterator()
            answers = session.leakedEnvironmentUpdates.makeAsyncIterator()
        }

        func nextSnapshot() async {
            while let update = await updates.next() {
                if case .snapshot = update { return }
            }
        }

        func next() async -> HerdrCoreHostSessionUpdate? {
            await updates.next()
        }

        func nextStatus() async -> EventsSessionStatus? {
            while let update = await updates.next() {
                if case .status(let status) = update { return status }
            }
            return nil
        }

        /// The next time the check answers.
        func nextAnswer() async {
            _ = await answers.next()
        }
    }

    private let clock = ManualClock()

    private func session(on host: ScriptedCoreHost) -> HerdrCoreHostSession {
        HerdrCoreHostSession(
            connect: {
                await host.setConnected(true)
                return host.transport()
            },
            keepalive: nil,
            initialLeakedEnvironmentDelay: nil,
            sleep: clock.parkedSleep(for:))
    }

    private func reads(_ host: ScriptedCoreHost) async -> Int {
        await host.log.filter { $0 == "process-read" }.count
    }

    @Test func theRequestAsksForNamesAndNeverForAValue() {
        let request = HerdrCoreEnvironmentCheck.request(pids: [9001, 9002])
        #expect(request.pids == ["9001", "9002"])
        #expect(request.valuesOf.isEmpty)
        #expect(!request.readsStart && !request.readsOpenFiles)
        #expect(request.descendantsOf == nil)
        #expect(request.namesWithPrefix == ["HERDR_"])
        // NO_COLOR only changes how a program draws, and agy's readers read both.
        #expect(Set(request.namesOf) == [
            "CLAUDE_CODE_CHILD_SESSION", "CLAUDE_CODE_SKIP_PROMPT_HISTORY", "CLAUDECODE", "TMUX", "STY", "ZELLIJ",
            "CURSOR_TRACE_ID", "VSCODE_GIT_ASKPASS_MAIN", "CODEX_THREAD_ID", "OMPCODE", "PI_PROGRAM_STATUS",
        ])
    }

    @Test func theCoreComesFirstThenEachHoldOnceAndNoPidTheReaderRefuses() {
        #expect(HerdrCoreEnvironmentCheck.processIDs(core: 9001, holders: [9002, 9001, 9003, 9002]) == [
            9001, 9002, 9003,
        ])
        // A pid the reader refuses would refuse the whole read.
        #expect(HerdrCoreEnvironmentCheck.processIDs(core: 0, holders: [9002]) == [9002])
        #expect(HerdrCoreEnvironmentCheck.processIDs(core: 9001, holders: [-4, 99_999_999_999]) == [9001])
        #expect(HerdrCoreEnvironmentCheck.processIDs(core: 0, holders: []).isEmpty)
        let many = HerdrCoreEnvironmentCheck.processIDs(core: 1, holders: Array(2...40))
        #expect(many == Array(1...HerdrCoreEnvironmentCheck.processCap))
    }

    /// A Mac core started under launchd held 19 names and none that leak, while
    /// its hold, which every Terminal inherits from, held the starter's (#644).
    @Test func theCheckReadsTheHoldsTerminalsStartFrom() async throws {
        let host = ScriptedCoreHost(
            processRead: .namesByPID([9001: [], 9002: ["TMUX", "HERDR_PANE_ID"]]),
            channel: .core(.init(pid: 9001, holders: [9002])))
        let session = session(on: host)
        let reader = Reader(session)
        await session.resume()

        await reader.nextAnswer()
        #expect(session.currentLeakedEnvironment == ["TMUX", "HERDR_PANE_ID"])
        #expect(await reads(host) == 1)
        let script = try #require(await host.scripts.last)
        #expect(script.contains("\ne 9001\n"))
        #expect(script.contains("\ne 9002\n"))
        await session.end()
    }

    @Test func aHoldThatCannotBeReadLeavesTheCoresNames() async throws {
        let host = ScriptedCoreHost(
            processRead: .namesByPID([9001: ["CLAUDECODE"]]),
            channel: .core(.init(pid: 9001, holders: [9002])))
        let session = session(on: host)
        let reader = Reader(session)
        await session.resume()

        await reader.nextAnswer()
        #expect(session.currentLeakedEnvironment == ["CLAUDECODE"])
        await session.end()
    }

    /// `holder` is null and `holders` empty until a first Terminal, which can come
    /// long after the link's first read.
    @Test func aHoldThatAppearsWithTheFirstTerminalIsChecked() async throws {
        let host = ScriptedCoreHost(
            processRead: .namesByPID([9001: [], 9002: ["CODEX_THREAD_ID"]]),
            channel: .core(.init(pid: 9001)))
        let session = session(on: host)
        let reader = Reader(session)
        await session.resume()
        await reader.nextSnapshot()
        await reader.nextAnswer()
        #expect(session.currentLeakedEnvironment.isEmpty)

        await host.setHolders([9002])
        try await host.deliverEvent(Self.created("t1", sequence: 1))
        await reader.nextAnswer()
        #expect(session.currentLeakedEnvironment == ["CODEX_THREAD_ID"])
        #expect(await reads(host) == 2)
        #expect(await host.sockets.count == 1)

        // Another Terminal under the same hold asks again and runs no exec.
        try await host.deliverEvent(Self.created("t2", sequence: 2))
        await reader.nextAnswer()
        #expect(session.currentLeakedEnvironment == ["CODEX_THREAD_ID"])
        #expect(await reads(host) == 2)
        await session.end()
    }

    private static func created(_ address: String, sequence: Int) -> Data {
        Data(
            #"{"jsonrpc":"2.0","method":"event","params":{"seq":\#(sequence),"type":"created","terminal":"\#(address)","data":{"address":"\#(address)","cwd":"/work","state":"live","pid":7}}}"#
                .utf8)
    }

    @Test func theCheckRunsAfterHelloInOneExecAgainstTheStatusPid() async throws {
        let host = ScriptedCoreHost(
            processRead: .names(["TMUX", "CLAUDE_CODE_CHILD_SESSION"]), channel: .core(.init(pid: 9001)))
        let session = session(on: host)
        let reader = Reader(session)
        await session.resume()

        await reader.nextAnswer()
        #expect(session.currentLeakedEnvironment == ["TMUX", "CLAUDE_CODE_CHILD_SESSION"])

        let log = await host.log
        let opened = try #require(log.firstIndex(of: "open \(ScriptedCoreHost.socketPath)"))
        let read = try #require(log.firstIndex(of: "process-read"))
        #expect(opened < read)
        #expect(await reads(host) == 1)
        #expect(await host.methods.contains("server.status"))
        let script = try #require(await host.scripts.last)
        #expect(script.contains("\ne 9001\n"))
        // Linux's and macOS's ways of asking for a value.
        #expect(!script.contains("W[\""))
        #expect(script.contains("qw();"))
        await session.end()
    }

    @Test func aFreshSnapshotOnTheSameLinkRunsNoSecondExec() async throws {
        let host = ScriptedCoreHost(processRead: .names(["TMUX"]), channel: .core(.init()))
        let session = session(on: host)
        let reader = Reader(session)
        await session.resume()
        await reader.nextSnapshot()
        await reader.nextAnswer()

        await host.setProcessRead(.names([]))
        await session.resubscribe()
        await reader.nextSnapshot()
        await reader.nextAnswer()

        #expect(await reads(host) == 1)
        #expect(await host.sockets.count == 1)
        #expect(session.currentLeakedEnvironment == ["TMUX"])
        await session.end()
    }

    @Test func aNewLinkChecksAgainAndACoreRestartedCleanlyClearsIt() async throws {
        let host = ScriptedCoreHost(processRead: .names(["TMUX"]), channel: .core(.init(pid: 100)))
        let session = session(on: host)
        let reader = Reader(session)
        await session.resume()
        await reader.nextSnapshot()
        await reader.nextAnswer()
        #expect(session.currentLeakedEnvironment == ["TMUX"])
        let firstSocket = try #require(await host.socket)

        await host.setChannel(.core(.init(pid: 200)))
        await host.setProcessRead(.names([]))
        await firstSocket.deliverEndOfFile()
        await reader.nextSnapshot()
        await reader.nextAnswer()

        #expect(session.currentLeakedEnvironment.isEmpty)
        #expect(await reads(host) == 2)
        let script = try #require(await host.scripts.last)
        #expect(script.contains("\ne 200\n"))
        await session.end()
    }

    @Test func aCheckThatFindsNothingUsableLeavesTheHostConnectedAndNamesNothing() async throws {
        let failures: [ScriptedCoreHost.ProcessRead] = [
            .unreadable,
            .exits(status: 1, stdout: ""),
            // A whole answer from an exec that then failed is no answer.
            .exits(
                status: 1,
                stdout: """
                    __HEELER_PROC_BEGIN_\(ScriptedCoreHost.nonce)
                    N 4242 TMUX
                    E 4242 ok

                    __HEELER_PROC_END_\(ScriptedCoreHost.nonce)

                    """),
            .exits(status: 0, stdout: "TMUX=/tmp/from-a-banner\n"),
            .throwsError(.timedOut),
            .throwsError(.channelFailed(detail: "refused")),
            .throwsError(.hostFeatureUnavailable(feature: "Herdr Core Hosts")),
        ]
        for failure in failures {
            let host = ScriptedCoreHost(
                processRead: failure, channel: .core(.init(terminals: [.object([
                    "address": .string("t1"), "cwd": .string("/work"), "state": .string("live"),
                    "pid": .number(7),
                ])])))
            let session = session(on: host)
            let reader = Reader(session)
            await session.resume()
            #expect(await reader.nextStatus() == .connecting)
            #expect(await reader.nextStatus() == .connected)
            await reader.nextSnapshot()
            await reader.nextAnswer()
            #expect(session.currentLeakedEnvironment.isEmpty, "\(failure)")

            // The link is the one it was, and still carries events.
            try await host.deliverEvent(
                Data(
                    #"{"jsonrpc":"2.0","method":"event","params":{"seq":1,"type":"size","terminal":"t1","data":{"cols":90,"rows":30}}}"#
                        .utf8))
            #expect(await reader.next() == .event(.size(terminal: "t1", columns: 90, rows: 30)), "\(failure)")
            #expect(await host.log.filter { $0 == "close" }.isEmpty, "\(failure)")
            #expect(await host.sockets.count == 1, "\(failure)")
            await session.end()
        }
    }

    @Test func aStatusPidTheReaderRefusesRunsNoExec() async throws {
        let host = ScriptedCoreHost(processRead: .names(["TMUX"]), channel: .core(.init(pid: 0)))
        let session = session(on: host)
        let reader = Reader(session)
        await session.resume()
        await reader.nextAnswer()
        #expect(session.currentLeakedEnvironment.isEmpty)
        #expect(await reads(host) == 0)
        await session.end()
    }

    @Test func theConnectionDoesNotWaitForTheCheck() async throws {
        let host = ScriptedCoreHost(processRead: .names(["TMUX"]), channel: .core(.init()))
        await host.holdProcessReads()
        let session = session(on: host)
        let reader = Reader(session)
        await session.resume()

        #expect(await reader.nextStatus() == .connecting)
        #expect(await reader.nextStatus() == .connected)
        await reader.nextSnapshot()
        #expect(session.currentLeakedEnvironment.isEmpty)

        await host.releaseProcessReads()
        await reader.nextAnswer()
        #expect(session.currentLeakedEnvironment == ["TMUX"])
        await session.end()
    }

    @Test func leavingConnectedForgetsWhatTheCheckFound() async throws {
        let host = ScriptedCoreHost(processRead: .names(["TMUX"]), channel: .core(.init()))
        let session = session(on: host)
        let reader = Reader(session)
        await session.resume()
        await reader.nextSnapshot()
        await reader.nextAnswer()
        #expect(session.currentLeakedEnvironment == ["TMUX"])

        await session.suspend()
        #expect(session.currentLeakedEnvironment.isEmpty)
        await session.end()
    }

    @Test func anAnswerFromALinkThatEndedIsNotBelieved() async throws {
        let host = ScriptedCoreHost(processRead: .names(["TMUX"]), channel: .core(.init(pid: 100)))
        await host.holdProcessReads()
        let transport = host.transport()
        _ = try await transport.hello()
        let stale = Task { await transport.leakedEnvironmentNames() }
        await host.waitForProcessRead(count: 1)

        await host.setChannel(.core(.init(pid: 200)))
        await host.setProcessRead(.names([]))
        let firstSocket = try #require(await host.socket)
        await firstSocket.deliverEndOfFile()
        while await host.sockets.count < 2 {
            _ = try await transport.hello()
            await Task.yield()
        }
        let current = Task { await transport.leakedEnvironmentNames() }
        await host.waitForProcessRead(count: 2)
        await host.releaseProcessReads()

        #expect(await stale.value == nil)
        #expect(await current.value == [])
        try await transport.close()
    }

    @Test func noLinkMeansNoCheckAndOpensNone() async throws {
        let host = ScriptedCoreHost(processRead: .names(["TMUX"]), channel: .core(.init()))
        let transport = host.transport()
        #expect(await transport.leakedEnvironmentNames() == nil)
        #expect(await host.log.isEmpty)
    }
}

/// What Host detail reads, from the Host session through the Console.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct HerdrCoreEnvironmentNoticeTests {
    private let host = Host(address: "box.example", username: "dev", serverKind: .herdrCore)

    private func store(on core: ScriptedCoreHost) -> ConsoleStore {
        ConsoleStore(
            makeSession: { _, subscriptions in
                EventsSession(
                    subscriptions: subscriptions,
                    connect: { throw TransportError.sshUnreachable(detail: "not a Herdr TUI Host") },
                    keepalive: nil)
            },
            makeCoreSession: { _ in
                HerdrCoreHostSession(
                    connect: {
                        await core.setConnected(true)
                        return core.transport()
                    },
                    keepalive: nil,
                    initialLeakedEnvironmentDelay: nil)
            })
    }

    private func waitUntil(
        _ what: String, _ condition: @MainActor () async -> Bool,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        var budget = PollBudget(.seconds(15))
        while budget.hasTimeLeft {
            if await condition() { return }
            try await budget.nextPoll()
        }
        if await condition() { return }
        Issue.record("Timed out waiting for \(what)", sourceLocation: sourceLocation)
    }

    // MARK: The copy

    @Test func eachVariableSaysWhatItBreaks() throws {
        let notice = try #require(
            HerdrCoreEnvironmentNotice(names: [
                "TMUX", "CLAUDE_CODE_CHILD_SESSION", "HERDR_PANE_ID", "HERDR_ENV", "HERDR_CHECK",
                "PI_PROGRAM_STATUS",
            ]))
        // Only HERDR_PANE_ID names a pane. Windows saw HERDR_CHECK explained as if
        // it did (#557).
        let herdr = "Terminals here inherit it, so a program that reads Herdr's variables may act as if it runs inside Herdr."
        #expect(notice.variables == [
            .init(
                name: "CLAUDE_CODE_CHILD_SESSION",
                breaks: "Set to 1, Claude Code keeps no session record and saves no conversation, so Chat has nothing to show."),
            .init(name: "HERDR_CHECK", breaks: herdr),
            .init(name: "HERDR_ENV", breaks: herdr),
            .init(
                name: "HERDR_PANE_ID",
                breaks: "Herdr's agent hooks report to the pane this names, not to the Terminal they run in."),
            .init(
                name: "TMUX",
                breaks: "Grok Build turns its status off inside Tmux, so its Agents read Unknown."),
            .init(
                name: "PI_PROGRAM_STATUS",
                breaks: "Set to 0, it turns Pi's status off, so its Agents read Unknown."),
        ])
    }

    @Test func everyVariableTheCheckAsksForHasItsOwnReason() throws {
        let names = HerdrCoreEnvironmentCheck.names + ["HERDR_ENV", "HERDR_PANE_ID"]
        let notice = try #require(HerdrCoreEnvironmentNotice(names: Set(names)))
        #expect(notice.variables.count == names.count)
        #expect(Set(notice.variables.map(\.breaks)).count == names.count)
    }

    @Test func theFixIsTheUsersOwnRestart() {
        #expect(
            HerdrCoreEnvironmentNotice.fix
                == "Restarting the core from your own terminal fixes this. Heeler does not restart it.")
    }

    @Test func nothingLeakedIsNoNotice() {
        #expect(HerdrCoreEnvironmentNotice(names: []) == nil)
    }

    // MARK: Through the Console

    @Test func hostDetailReadsTheLeakAndALaterCleanLinkClearsIt() async throws {
        let core = ScriptedCoreHost(
            processRead: .names(["TMUX", "CLAUDE_CODE_CHILD_SESSION"]), channel: .core(.init(pid: 100)))
        let store = store(on: core)
        defer { store.setHosts([]) }
        store.setHosts([host])
        await store.resume()

        try await waitUntil("the notice") { store.hostCoreEnvironmentNotices[host.id] != nil }
        #expect(
            store.hostCoreEnvironmentNotices[host.id]?.variables.map(\.name)
                == ["CLAUDE_CODE_CHILD_SESSION", "TMUX"])

        let firstSocket = try #require(await core.socket)
        await core.setChannel(.core(.init(pid: 200)))
        await core.setProcessRead(.names([]))
        await firstSocket.deliverEndOfFile()

        try await waitUntil("the notice to clear") { store.hostCoreEnvironmentNotices[host.id] == nil }
        #expect(store.hostStatuses[host.id] == .connected)
        #expect(await core.log.filter { $0 == "process-read" }.count == 2)
    }

    @Test func aFailedCheckOnALaterLinkAlsoClearsIt() async throws {
        let core = ScriptedCoreHost(processRead: .names(["TMUX"]), channel: .core(.init()))
        let store = store(on: core)
        defer { store.setHosts([]) }
        store.setHosts([host])
        await store.resume()
        try await waitUntil("the notice") { store.hostCoreEnvironmentNotices[host.id] != nil }

        let firstSocket = try #require(await core.socket)
        await core.setChannel(.core(.init()))
        await core.setProcessRead(.throwsError(.timedOut))
        await firstSocket.deliverEndOfFile()

        try await waitUntil("the notice to clear") { store.hostCoreEnvironmentNotices[host.id] == nil }
        #expect(store.hostStatuses[host.id] == .connected)
    }

    @Test func anUnreadableEnvironmentShowsNoNoticeOnAConnectedHost() async throws {
        let core = ScriptedCoreHost(processRead: .unreadable, channel: .core(.init()))
        let store = store(on: core)
        defer { store.setHosts([]) }
        store.setHosts([host])
        await store.resume()

        try await waitUntil("the check") { await core.log.contains("process-read") }
        try await waitUntil("the first snapshot") { !store.hostsAwaitingSnapshot.contains(host.id) }
        #expect(store.hostCoreEnvironmentNotices.isEmpty)
        #expect(store.hostStatuses[host.id] == .connected)
    }

    @Test func aHostThatLeavesConnectedHasNoNotice() async throws {
        let core = ScriptedCoreHost(processRead: .names(["TMUX"]), channel: .core(.init()))
        let store = store(on: core)
        defer { store.setHosts([]) }
        store.setHosts([host])
        await store.resume()
        try await waitUntil("the notice") { store.hostCoreEnvironmentNotices[host.id] != nil }

        await store.suspend()
        try await waitUntil("the notice to clear") { store.hostCoreEnvironmentNotices[host.id] == nil }
    }
}
