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
import HeelerExtensionCore

@MainActor
@Suite("Agy local server answer card", .timeLimit(.minutes(1)))
struct AgyAnswerCardTests {
    private actor Host {
        var screen: ANSIScreen
        var outcome: AgyAnswer.Outcome
        var failure: (any Error)?
        var closesAfterDelivery: Bool
        var requests: [AgyAnswer.Request] = []
        var keys: [[String]] = []
        var recordedAnswers: [BlockedAnswerKind] = []

        init(
            screen: ANSIScreen, outcome: AgyAnswer.Outcome, failure: (any Error)? = nil,
            closesAfterDelivery: Bool = true
        ) {
            self.screen = screen
            self.outcome = outcome
            self.failure = failure
            self.closesAfterDelivery = closesAfterDelivery
        }

        func read() -> ANSIScreen { screen }

        func setScreen(_ next: ANSIScreen) {
            screen = next
        }

        func setOutcome(_ next: AgyAnswer.Outcome, failure: (any Error)? = nil) {
            outcome = next
            self.failure = failure
        }

        func deliver(_ request: AgyAnswer.Request) throws -> AgyAnswer.Outcome {
            requests.append(request)
            if let failure { throw failure }
            if outcome == .delivered, closesAfterDelivery {
                screen = ANSIScreen(rows: [])
            }
            return outcome
        }

        func press(_ pressed: [String]) {
            keys.append(pressed)
            screen = ANSIScreen(rows: [])
        }

        func record(_ kind: BlockedAnswerKind) {
            recordedAnswers.append(kind)
        }
    }

    private static func makeStore(_ host: Host) -> BlockedCardStore {
        var io = BlockedScreenIO(
            readScreen: { await host.read() },
            sendKeys: { keys in await host.press(keys) },
            paste: { _ in },
            recordAnswer: { kind in await host.record(kind) })
        io.answerAgy = { request, _, target in
            #expect(target == nil)
            return try await host.deliver(request)
        }
        return BlockedCardStore(program: .agy, io: io, clock: ManualClock().clock)
    }

    private static func commandCard(_ store: BlockedCardStore) async throws -> BlockedCard {
        let request = ChatPendingRequest(
            entryID: ChatEntryID("agy:1"), callID: "call-1", kind: .command, toolName: "run_command",
            summary: "sleep 40; echo probe-done")
        store.update(transcript: ChatTranscript(entries: [], pendingRequests: [request]))
        store.update(activity: .blocked)
        await store.refresh()
        guard case .card(let card) = store.content else {
            throw CancellationError()
        }
        return card
    }

    @Test func commandApprovalRecordsHistoryAndSkipsKeys() async throws {
        let screen = try ScreenFixture.screen("agy-30-perm-run-command-default-120x40")
        let host = Host(screen: screen, outcome: .delivered)
        let store = Self.makeStore(host)
        let card = try await Self.commandCard(store)

        await store.perform(.choose(ordinal: 1), shownCard: card)

        #expect(await host.requests == [.command("sleep 40; echo probe-done", allow: true)])
        #expect(await host.keys.isEmpty)
        #expect(await host.recordedAnswers == [.answer])
        #expect(store.content == .none)
        #expect(store.composerFocusRequest == 0)
        let tool = ChatEntry(
            id: ChatEntryID("tool:call-1"), sourceOffset: 0,
            content: .tool(ChatToolActivity(
                kind: .command, name: "run_command", title: "sleep 40; echo probe-done",
                status: .succeeded, callID: "call-1")))
        guard case .tool(let marked) = store.history.marking([tool]).first?.content else {
            Issue.record("Expected marked tool entry")
            return
        }
        #expect(marked.cardAnswer == .allowed)
    }

    @Test func commandDeclineRecordsDeclineAndFocusesComposer() async throws {
        let screen = try ScreenFixture.screen("agy-30-perm-run-command-default-120x40")
        let host = Host(screen: screen, outcome: .delivered)
        let store = Self.makeStore(host)
        let card = try await Self.commandCard(store)

        await store.perform(.choose(ordinal: 4), shownCard: card)

        #expect(await host.requests == [.command("sleep 40; echo probe-done", allow: false)])
        #expect(await host.keys.isEmpty)
        #expect(await host.recordedAnswers == [.decline])
        #expect(store.content == .none)
        #expect(store.composerFocusRequest == 1)
        #expect(!store.replacesComposer)
    }

    @Test func absentOutcomeFallsBackToTypingKeys() async throws {
        let screen = try ScreenFixture.screen("agy-30-perm-run-command-default-120x40")
        let host = Host(screen: screen, outcome: .absent)
        let store = Self.makeStore(host)
        let card = try await Self.commandCard(store)

        await store.perform(.choose(ordinal: 1), shownCard: card)

        #expect(await host.requests == [.command("sleep 40; echo probe-done", allow: true)])
        #expect(await host.keys == [["1"]])
        #expect(store.content == .none)
    }

    @Test func unknownOutcomeBlocksASecondTapFromResending() async throws {
        let screen = try ScreenFixture.screen("agy-30-perm-run-command-default-120x40")
        let host = Host(screen: screen, outcome: .unknown)
        let store = Self.makeStore(host)
        let card = try await Self.commandCard(store)

        await store.perform(.choose(ordinal: 1), shownCard: card)

        #expect(await host.requests == [.command("sleep 40; echo probe-done", allow: true)])
        #expect(await host.keys.isEmpty)
        #expect(store.progress == .unconfirmed)
        #expect(store.notice?.contains("Antigravity") == true)
        #expect(store.content == .card(card))

        await host.setOutcome(.absent)
        await store.perform(.choose(ordinal: 1), shownCard: card)

        #expect(await host.requests.count == 1)
        #expect(await host.keys.isEmpty)

        await host.setScreen(ANSIScreen(rows: []))
        await store.refresh()
        #expect(store.progress == .ready)
    }

    @Test func timedOutDeliveryBlocksASecondTapFromResending() async throws {
        let screen = try ScreenFixture.screen("agy-30-perm-run-command-default-120x40")
        let host = Host(screen: screen, outcome: .delivered, failure: TransportError.hostFileTimedOut)
        let store = Self.makeStore(host)
        let card = try await Self.commandCard(store)

        await store.perform(.choose(ordinal: 1), shownCard: card)

        #expect(await host.requests == [.command("sleep 40; echo probe-done", allow: true)])
        #expect(await host.keys.isEmpty)
        #expect(store.progress == .unconfirmed)
        #expect(store.notice?.contains("Antigravity") == true)
        #expect(store.content == .card(card))

        await host.setOutcome(.absent, failure: nil)
        await store.perform(.choose(ordinal: 1), shownCard: card)

        #expect(await host.requests.count == 1)
        #expect(await host.keys.isEmpty)

        await host.setScreen(ANSIScreen(rows: []))
        await store.refresh()
        #expect(store.progress == .ready)
    }

    @Test func deliveredAnswerIsNotTypedAgainWhileTheDialogStillShows() async throws {
        let screen = try ScreenFixture.screen("agy-30-perm-run-command-default-120x40")
        let host = Host(screen: screen, outcome: .delivered, closesAfterDelivery: false)
        let store = Self.makeStore(host)
        let card = try await Self.commandCard(store)

        await store.perform(.choose(ordinal: 1), shownCard: card)

        #expect(await host.requests == [.command("sleep 40; echo probe-done", allow: true)])
        #expect(await host.keys.isEmpty)
        #expect(store.progress == .unconfirmed)
        #expect(store.content == .card(card))
        #expect(store.notice != nil)

        await store.refresh()
        #expect(store.progress == .unconfirmed)

        await host.setOutcome(.absent)
        await store.perform(.choose(ordinal: 1), shownCard: card)

        #expect(await host.requests.count == 1)
        #expect(await host.keys.isEmpty)

        await host.setScreen(ANSIScreen(rows: []))
        await store.refresh()
        #expect(store.progress == .ready)
    }

    @Test func hostFeatureUnavailableFallsBackToTypingKeys() async throws {
        let screen = try ScreenFixture.screen("agy-30-perm-run-command-default-120x40")
        let host = Host(
            screen: screen, outcome: .delivered,
            failure: TransportError.hostFeatureUnavailable(feature: "Chat is not yet supported on native Windows"))
        let store = Self.makeStore(host)
        let card = try await Self.commandCard(store)

        await store.perform(.choose(ordinal: 1), shownCard: card)

        #expect(await host.requests == [.command("sleep 40; echo probe-done", allow: true)])
        #expect(await host.keys == [["1"]])
        #expect(store.notice == nil)
        #expect(store.content == .none)
    }

    @Test func closedDialogReReadsScreenAndSkipsDelivery() async throws {
        let screen = try ScreenFixture.screen("agy-30-perm-run-command-default-120x40")
        let host = Host(screen: screen, outcome: .delivered)
        let store = Self.makeStore(host)
        let card = try await Self.commandCard(store)

        await host.setScreen(ANSIScreen(rows: []))
        await store.perform(.choose(ordinal: 1), shownCard: card)

        #expect(await host.requests.isEmpty)
        #expect(await host.keys.isEmpty)
        #expect(store.content == .none)
        #expect(store.closedPromptNotice != nil)
        #expect(store.notice != nil)
    }

    @Test func changedDialogReReadsScreenAndSkipsDelivery() async throws {
        let screen = try ScreenFixture.screen("agy-30-perm-run-command-default-120x40")
        let other = try ScreenFixture.screen("agy-47-perm-file-edit-default-120x40")
        let host = Host(screen: screen, outcome: .delivered)
        let store = Self.makeStore(host)
        let card = try await Self.commandCard(store)

        await host.setScreen(other)
        await store.perform(.choose(ordinal: 1), shownCard: card)

        #expect(await host.requests.isEmpty)
        #expect(await host.keys.isEmpty)
        #expect(store.closedPromptNotice == nil)
        #expect(store.notice != nil)
        guard case .card(let refreshed) = store.content else {
            Issue.record("Expected refreshed card")
            return
        }
        #expect(refreshed.dialog.kind == .agyFileEdit)
    }

    @Test func nonPOSIXHerdrTUIHostReturnsAbsentFromConsoleAnswerAgy() async throws {
        let agentInfo = AgentInfo.fixture(paneID: "w1:p1", status: .blocked, kind: "agy")
        let snapshot = SessionSnapshot.fixture(
            agents: [agentInfo],
            workspaces: [.fixture(workspaceID: "w1", label: "app")])
        let transport = ScriptedTransport(snapshot: snapshot)
        await transport.scriptChat(files: VirtualHostFiles(home: "/home/dev").hostFiles(), agent: Agent(agentInfo))
        await transport.scriptProcesses(
            PaneProcessInfo(paneID: "w1:p1", foregroundProcesses: [PaneProcessInfoProcess(name: "agy", pid: 4242)]),
            facts: [:])
        let host = HeelerCore.Host(address: "win.example", username: "dev")
        let store = ConsoleStore(
            prefetchesProcessBoundChats: false,
            chatCache: VolatileChatTranscriptCache(),
            makeSession: { _, subscriptions in
                EventsSession(
                    subscriptions: subscriptions,
                    connect: { transport },
                    keepalive: nil)
            })
        store.setHosts([host])
        defer { store.setHosts([]) }
        await store.resume()
        var budget = PollBudget(.seconds(20))
        while budget.hasTimeLeft, store.hostsAwaitingSnapshot.contains(host.id) {
            try await budget.nextPoll()
        }
        await store.resolveHostPlatform(host.id)
        var platformBudget = PollBudget(.seconds(20))
        while platformBudget.hasTimeLeft, store.hostPlatforms[host.id] == nil {
            try await platformBudget.nextPoll()
        }
        let agent = try #require(store.agents.first)
        let chat = try #require(store.chatStore(for: agent, program: .agy))
        let answerAgy = try #require(chat.screenIO.answerAgy)
        let outcome = try await answerAgy(.command("echo hi", allow: true), nil, nil)
        #expect(outcome == .absent)
    }
}
