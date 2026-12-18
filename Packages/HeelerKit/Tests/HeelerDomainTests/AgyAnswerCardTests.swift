import Foundation
import Testing

import HeelerCore
import HeelerChatCore
import HeelerDomain
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport

@MainActor
@Suite("Agy local server answer card", .timeLimit(.minutes(1)))
struct AgyAnswerCardTests {
    private actor Host {
        var screen: ANSIScreen
        var outcome: AgyAnswer.Outcome
        var requests: [AgyAnswer.Request] = []
        var keys: [[String]] = []
        var recordedAnswers: [BlockedAnswerKind] = []

        init(screen: ANSIScreen, outcome: AgyAnswer.Outcome) {
            self.screen = screen
            self.outcome = outcome
        }

        func read() -> ANSIScreen { screen }

        func deliver(_ request: AgyAnswer.Request) -> AgyAnswer.Outcome {
            requests.append(request)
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
        io.answerAgy = { request in await host.deliver(request) }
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

    @Test func unknownOutcomeShowsNoticeWithoutTypingKeys() async throws {
        let screen = try ScreenFixture.screen("agy-30-perm-run-command-default-120x40")
        let host = Host(screen: screen, outcome: .unknown)
        let store = Self.makeStore(host)
        let card = try await Self.commandCard(store)

        await store.perform(.choose(ordinal: 1), shownCard: card)

        #expect(await host.requests == [.command("sleep 40; echo probe-done", allow: true)])
        #expect(await host.keys.isEmpty)
        #expect(store.notice?.contains("Antigravity") == true)
        #expect(store.content == .card(card))
    }
}
