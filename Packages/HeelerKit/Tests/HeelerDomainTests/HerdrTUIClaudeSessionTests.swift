import Foundation
import Synchronization
import Testing

import HeelerCore
import HeelerChatCore
import HeelerTransport
import HeelerDomain
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport
import HeelerDomainTestSupport
import HeelerExtensionCore

@MainActor
@Suite("herdr TUI Claude session")
struct HerdrTUIClaudeSessionTests {
    private static let old = "e951205e-24af-4a5e-baa7-3ccbebd2de2c"
    private static let new = "9b27a1d4-61c0-45e9-8f12-7ef4120a91b3"
    private static let other = "1c4f0f57-6f0a-4f7e-9d8a-2a2f3b0c9d11"
    private nonisolated static let root = "/home/dev/.claude-second"

    private final class Rig: Sendable {
        let files = VirtualHostFiles()
        let state = Mutex(State())

        struct State {
            var processes = [PaneProcessInfoProcess(name: "claude", pid: 42)]
            var group = 42
            var start = "1000"
            var factReads = 0
            var failsProcessInfo = false
            var readsEnvironment = true
            var configDir: String? = HerdrTUIClaudeSessionTests.root
        }

        @MainActor func session() -> HerdrTUIClaudeSession {
            HerdrTUIClaudeSession(
                files: files.hostFiles(),
                processInfo: { [self] in
                    try self.state.withLock { state in
                        if state.failsProcessInfo { throw TransportError.timedOut }
                        return PaneProcessInfo(
                            paneID: "w1:p1", foregroundProcessGroupID: state.group,
                            foregroundProcesses: state.processes)
                    }
                },
                processes: { [self] request in
                    self.state.withLock { state in
                        state.factReads += 1
                        return Dictionary(
                            uniqueKeysWithValues: request.pids.map {
                                (
                                    $0,
                                    state.readsEnvironment
                                        ? HerdrTUIClaudeSessionTests.facts(start: state.start, configDir: state.configDir)
                                        : HostProcessReader.Facts(start: .value(state.start), variables: [:])
                                )
                            })
                    }
                })
        }

        func register(_ sessionID: String, pid: Int = 42, start: String = "1000") async {
            await files.write(
                #"{"pid":\#(pid),"sessionId":"\#(sessionID)","procStart":"\#(start)"}"#,
                at: "\(HerdrTUIClaudeSessionTests.root)/sessions/\(pid).json")
        }
    }

    private nonisolated static func facts(start: String, configDir: String? = root) -> HostProcessReader.Facts {
        .init(
            start: .value(start),
            variables: [
                "HOME": .value("/home/dev"),
                "CLAUDE_CONFIG_DIR": configDir.map { .value($0) } ?? .unset,
            ])
    }

    private func record(_ sessionID: String?, kind: String = "claude") -> Agent {
        Agent(
            AgentInfo(
                agentStatus: .idle, focused: false, paneID: "w1:p1", revision: 1,
                tabID: "t1", terminalID: "term-1", workspaceID: "w1", agent: kind,
                agentSession: sessionID.map {
                    AgentSessionInfo(agent: kind, kind: .id, source: "herdr:\(kind)", value: $0)
                },
                cwd: "/home/dev/proj"))
    }

    @Test func followsTheSessionTheProcessRegistered() async {
        let rig = Rig()
        await rig.register(Self.new)
        let session = rig.session()

        let followed = await session.follow(record(Self.old))

        #expect(followed.agentSession?.value == Self.new)
        #expect(followed.agentSession?.source == "herdr:claude")
        #expect(
            session.configRoot(for: ConversationReference(program: .claude, sessionID: Self.new))
                == Self.root)
    }

    @Test func keepsTheRecordThatAgreesRecordsItsConfigFolderAndReadsTheProcessOnce() async {
        let rig = Rig()
        await rig.register(Self.old)
        let session = rig.session()

        for _ in 0..<2 {
            let followed = await session.follow(record(Self.old))
            #expect(followed.agentSession?.value == Self.old)
        }

        #expect(rig.state.withLock { $0.factReads } == 1)
        #expect(
            session.configRoot(for: ConversationReference(program: .claude, sessionID: Self.old))
                == Self.root)
    }

    @Test func readsTheProcessAgainWhenItsPidIsReused() async {
        let rig = Rig()
        await rig.register(Self.new)
        let session = rig.session()
        _ = await session.follow(record(Self.old))
        rig.state.withLock { $0.start = "2000" }
        await rig.register(Self.other, start: "2000")

        let followed = await session.follow(record(Self.old))

        #expect(followed.agentSession?.value == Self.other)
    }

    @Test func aFailedReadKeepsTheLastAnswerUntilHerdrReportsAnotherSession() async {
        let rig = Rig()
        await rig.register(Self.new)
        let session = rig.session()
        _ = await session.follow(record(Self.old))
        rig.state.withLock { $0.failsProcessInfo = true }

        let kept = await session.follow(record(Self.old))
        let moved = await session.follow(record(Self.other))

        #expect(kept.agentSession?.value == Self.new)
        #expect(moved.agentSession?.value == Self.other)
    }

    @Test func picksTheForegroundLeaderOrTheOnlyClaudeCodeOfTheJob() async {
        let rig = Rig()
        await rig.register(Self.new)
        rig.state.withLock {
            $0.processes = [.init(name: "bash", pid: 41), .init(name: "claude", pid: 42)]
            $0.group = 41
        }
        let launched = await rig.session().follow(record(Self.old))
        rig.state.withLock {
            $0.processes = [.init(name: "claude", pid: 42), .init(name: "claude", pid: 43)]
        }
        let ambiguous = await rig.session().follow(record(Self.old))

        #expect(launched.agentSession?.value == Self.new)
        #expect(ambiguous.agentSession?.value == Self.old)
    }

    @Test func leavesARecordWithoutAClaudeSessionAlone() async {
        let rig = Rig()
        await rig.register(Self.new)
        let session = rig.session()

        let unreported = await session.follow(record(nil))
        let codex = await session.follow(record(Self.old, kind: "codex"))

        #expect(unreported.agentSession == nil)
        #expect(codex.agentSession?.value == Self.old)
        #expect(rig.state.withLock { $0.factReads } == 0)
    }

    @Test func recordsTheConfigFolderOfAProcessWhoseSessionAgreesWithHerdr() async {
        let rig = Rig()
        await rig.register(Self.old)
        let session = rig.session()

        _ = await session.follow(record(Self.old))

        #expect(
            session.configRoot(for: ConversationReference(program: .claude, sessionID: Self.old))
                == Self.root)
    }

    @Test func recordsNoConfigFolderWhenTheProcessEnvironmentCannotBeRead() async {
        let rig = Rig()
        await rig.register(Self.old)
        rig.state.withLock { $0.readsEnvironment = false }
        let session = rig.session()

        let followed = await session.follow(record(Self.old))

        #expect(followed.agentSession?.value == Self.old)
        #expect(session.configRoot(for: ConversationReference(program: .claude, sessionID: Self.old)) == nil)
    }

    @Test func recordsNoConfigFolderForASessionTheProcessDoesNotName() async {
        let rig = Rig()
        await rig.register(Self.new)
        let session = rig.session()

        _ = await session.follow(record(Self.old))

        #expect(session.configRoot(for: ConversationReference(program: .claude, sessionID: Self.old)) == nil)
    }

    @Test(arguments: ["/home/dev/.claude", "/home/dev/.claude/", String?.none])
    func recordsNoConfigFolderForAnAgreeingSessionUnderTheDefaultFolder(configDir: String?) async {
        let rig = Rig()
        rig.state.withLock { $0.configDir = configDir }
        await rig.files.write(
            #"{"pid":42,"sessionId":"\#(Self.old)","procStart":"1000"}"#,
            at: "/home/dev/.claude/sessions/42.json")
        let session = rig.session()

        let followed = await session.follow(record(Self.old))

        #expect(followed.agentSession?.value == Self.old)
        #expect(session.configRoot(for: ConversationReference(program: .claude, sessionID: Self.old)) == nil)
    }

    @Test func recordsTheDefaultFolderOfAProcessWhoseSessionChanged() async {
        let rig = Rig()
        rig.state.withLock { $0.configDir = "/home/dev/.claude" }
        await rig.files.write(
            #"{"pid":42,"sessionId":"\#(Self.new)","procStart":"1000"}"#,
            at: "/home/dev/.claude/sessions/42.json")
        let session = rig.session()

        let followed = await session.follow(record(Self.old))

        #expect(followed.agentSession?.value == Self.new)
        #expect(
            session.configRoot(for: ConversationReference(program: .claude, sessionID: Self.new))
                == "/home/dev/.claude")
    }

    private static let awaitingFirstMessage: @MainActor (ChatConversationSnapshot) -> Bool = {
        $0.phase == .unavailable(.awaitingFirstMessage(.claude))
    }

    private static func showing(_ marker: String) -> @MainActor (ChatConversationSnapshot) -> Bool {
        { $0.transcript.entries.map { "\($0.id)" }.joined().contains(marker) }
    }

    private func openChat(
        reported: String, files: VirtualHostFiles, configDir: String = root,
        until isDone: @MainActor (ChatConversationSnapshot) -> Bool
    ) async throws -> (shown: [String], phase: ChatConversationSnapshot.Phase) {
        let host = Host.fixture()
        let agent = AgentInfo(
            agentStatus: .idle, focused: false, paneID: "w1:p1", revision: 1,
            tabID: "t1", terminalID: "term-1", workspaceID: "w1", agent: "claude",
            agentSession: AgentSessionInfo(agent: "claude", kind: .id, source: "herdr:claude", value: reported),
            cwd: "/home/dev/proj")
        let transport = ScriptedTransport(snapshot: .fixture(agents: [agent]))
        await transport.scriptChat(files: files.hostFiles(), agent: Agent(agent))
        await transport.scriptProcesses(
            PaneProcessInfo(
                paneID: "w1:p1", foregroundProcessGroupID: 42,
                foregroundProcesses: [.init(name: "claude", pid: 42)]),
            facts: ["42": Self.facts(start: "1000", configDir: configDir)])
        let store = ConsoleStore(
            snapshotRetryDelay: .milliseconds(10),
            makeSession: { _, subscriptions in
                EventsSession(subscriptions: subscriptions, connect: { transport }, keepalive: nil)
            },
            chatAdapter: { _ in NumberedChatReducer.adapter() })
        defer { store.setHosts([]) }
        store.setHosts([host])
        await store.resume()
        var budget = PollBudget(.seconds(15))
        while store.hostPlatforms[host.id] != .posix || store.agents.isEmpty, budget.hasTimeLeft {
            try await budget.nextPoll()
        }
        let row = try #require(store.agents.first)
        let chat = try #require(store.chatStore(for: row, program: .claude))
        let viewer = UUID()
        chat.show(viewer)
        defer { chat.hide(viewer) }

        budget = PollBudget(.seconds(15))
        func shown() -> [String] { chat.conversation.transcript.entries.map { "\($0.id)" } }
        while !isDone(chat.conversation), budget.hasTimeLeft {
            try await budget.nextPoll()
        }
        return (shown(), chat.conversation.phase)
    }

    @Test func chatReadsTheCopiedSessionUnderItsOwnConfigFolder() async throws {
        let files = VirtualHostFiles()
        await files.write(
            NumberedChatReducer.lines(0..<3), at: "/home/dev/.claude/projects/-home-dev-proj/\(Self.old).jsonl")
        await files.write(
            NumberedChatReducer.lines(10..<13), at: "\(Self.root)/projects/-home-dev-proj/\(Self.new).jsonl")
        await files.write(
            #"{"pid":42,"sessionId":"\#(Self.new)","procStart":"1000"}"#, at: "\(Self.root)/sessions/42.json")

        let opened = try await openChat(reported: Self.old, files: files, until: Self.showing("n-12"))

        let joined = opened.shown.joined()
        #expect(["n-10", "n-11", "n-12"].allSatisfy { joined.contains($0) })
        #expect(!joined.contains("n-0"))
    }

    @Test func chatReadsAnAgreeingSessionUnderAnUnlistedConfigFolder() async throws {
        let files = VirtualHostFiles()
        await files.write(
            NumberedChatReducer.lines(10..<13), at: "\(Self.root)/projects/-home-dev-proj/\(Self.new).jsonl")
        await files.write(
            #"{"pid":42,"sessionId":"\#(Self.new)","procStart":"1000"}"#, at: "\(Self.root)/sessions/42.json")

        let opened = try await openChat(reported: Self.new, files: files, until: Self.showing("n-12"))

        let joined = opened.shown.joined()
        #expect(["n-10", "n-11", "n-12"].allSatisfy { joined.contains($0) })
    }

    @Test func chatAwaitsTheFirstMessageOfAnAgreeingSessionWithNoFileYet() async throws {
        let files = VirtualHostFiles()
        await files.write(
            #"{"pid":42,"sessionId":"\#(Self.new)","procStart":"1000"}"#, at: "\(Self.root)/sessions/42.json")

        let opened = try await openChat(reported: Self.new, files: files, until: Self.awaitingFirstMessage)

        #expect(opened.shown.isEmpty)
        #expect(opened.phase == .unavailable(.awaitingFirstMessage(.claude)), "\(opened.phase)")
    }

    @Test func chatReadsAnAgreeingSessionUnderTheDefaultConfigFolder() async throws {
        let defaultRoot = "/home/dev/.claude"
        let files = VirtualHostFiles()
        await files.write(
            NumberedChatReducer.lines(10..<13), at: "\(defaultRoot)/projects/-home-dev-proj/\(Self.new).jsonl")
        await files.write(
            #"{"pid":42,"sessionId":"\#(Self.new)","procStart":"1000"}"#, at: "\(defaultRoot)/sessions/42.json")

        let opened = try await openChat(
            reported: Self.new, files: files, configDir: defaultRoot, until: Self.showing("n-12"))

        let joined = opened.shown.joined()
        #expect(["n-10", "n-11", "n-12"].allSatisfy { joined.contains($0) })
    }
}
