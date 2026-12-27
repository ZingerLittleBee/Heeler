import Foundation
import Testing

import HeelerCore
import HeelerChatCore
import HeelerDomain
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport

@MainActor
@Suite("Claude question cards when herdr does not report Blocked", .timeLimit(.minutes(1)))
struct ClaudeOpenQuestionCardTests {
    nonisolated private static let stems = [
        "claude-62-ask-single-narrow-52", "claude-63-ask-multiselect-narrow-46", "claude-64-ask-multiselect-phone-67",
    ]

    private static func request(multiSelect: Bool) -> ChatPendingRequest {
        ChatPendingRequest(
            entryID: ChatEntryID("tool:toolu_q"), callID: "toolu_q", kind: .question, toolName: "AskUserQuestion",
            summary: "Which color do you pick?",
            questions: [
                ChatQuestion(
                    header: "Pick", text: "Which color do you pick?",
                    options: ["Red", "Green", "Blue"].map { ChatQuestion.Option(label: $0) }, isMultiSelect: multiSelect)
            ])
    }

    private static func store(reading screen: ANSIScreen, reads: ReadCount) -> BlockedCardStore {
        let io = BlockedScreenIO(
            readScreen: {
                await reads.note()
                return screen
            },
            sendKeys: { _ in },
            paste: { _ in })
        return BlockedCardStore(program: .claude, io: io, clock: ManualClock().clock)
    }

    @Test(
        "An open question gets its card whether herdr says Idle or Working",
        arguments: [ChatAgentActivity.idle, .working], stems)
    func openQuestionGetsACard(_ activity: ChatAgentActivity, _ stem: String) async throws {
        let reads = ReadCount()
        let store = Self.store(reading: try ScreenFixture.screen(stem), reads: reads)
        let multiSelect = stem.contains("multiselect")
        store.update(transcript: ChatTranscript(entries: [], pendingRequests: [Self.request(multiSelect: multiSelect)]))
        store.update(activity: activity)
        await store.refresh()

        guard case .card(let card) = store.content else {
            Issue.record("Expected a card for \(stem) while \(activity), got \(store.content)")
            return
        }
        #expect(card.dialog.kind == .claudeQuestion)
        #expect(card.dialog.isMultiSelect == multiSelect)
        #expect(card.dialog.options.map(\.label).prefix(4) == ["Red", "Green", "Blue", "Type something else"])
    }

    @Test("A Working Claude with no open question is not read")
    func workingWithoutAQuestionIsNotRead() async throws {
        let reads = ReadCount()
        let store = Self.store(reading: try ScreenFixture.screen(Self.stems[0]), reads: reads)
        store.update(transcript: ChatTranscript(entries: [], pendingRequests: []))
        store.update(activity: .working)
        await store.refresh()

        #expect(store.content == .none)
        #expect(await reads.count == 0)
    }

    @Test("A Working Claude's card goes once its question is answered")
    func workingCardGoesWithItsQuestion() async throws {
        let reads = ReadCount()
        let store = Self.store(reading: try ScreenFixture.screen(Self.stems[1]), reads: reads)
        store.update(transcript: ChatTranscript(entries: [], pendingRequests: [Self.request(multiSelect: true)]))
        store.update(activity: .working)
        await store.refresh()
        guard case .card = store.content else {
            Issue.record("Expected a card, got \(store.content)")
            return
        }

        store.update(transcript: ChatTranscript(entries: [], pendingRequests: []))

        #expect(store.content == .none)
    }

    @Test("Other programs keep reading a Working screen only as before")
    func otherProgramsAreNotRead() async throws {
        let reads = ReadCount()
        let io = BlockedScreenIO(
            readScreen: {
                await reads.note()
                return try ScreenFixture.screen(Self.stems[0])
            },
            sendKeys: { _ in },
            paste: { _ in })
        let store = BlockedCardStore(program: .codex, io: io, clock: ManualClock().clock)
        store.update(transcript: ChatTranscript(entries: [], pendingRequests: [Self.request(multiSelect: false)]))
        store.update(activity: .working)
        await store.refresh()

        #expect(await reads.count == 0)
    }
}

private actor ReadCount {
    private(set) var count = 0

    func note() {
        count += 1
    }
}
