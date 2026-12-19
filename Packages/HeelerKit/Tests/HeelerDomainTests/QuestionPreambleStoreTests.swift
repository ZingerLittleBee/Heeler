import Testing

import HeelerCore
import HeelerChatCore
import HeelerDomain
import HeelerChatCoreTestSupport

@MainActor
@Suite("Question preamble", .timeLimit(.minutes(1)))
struct QuestionPreambleStoreTests {
    private static let reply = [
        "\u{1b}[0m\u{1b}[38;2;255;255;255m● \u{1b}[0mDiesel generators burn fuel through compression ignition, so they",
        "  need no spark plugs, and they suit standby power because they start",
        "  and take load fast. Keeping one reliable means sampling and filtering",
        "  stored fuel and running it under load on a schedule.\u{1b}[0m\u{1b}[38;2;168;168;168m · summary\u{1b}[0m",
        "",
        "",
        "",
        "",
        "",
        "",
        "",
        "",
        "",
        "",
        "",
        "",
        "",
        "",
        "",
        "",
    ]

    private static let question = [
        "───────────────────────────────────────────────────────────────────────",
        "  \u{1b}[0m\u{1b}[1mAsk\u{1b}[0m\u{1b}[38;2;168;168;168m · \u{1b}[0mVisible?",
        "",
        "  \u{1b}[0m\u{1b}[2m│ \u{1b}[0mDid the two paragraphs and the bullet list show up above this",
        "  \u{1b}[0m\u{1b}[2m│ \u{1b}[0mquestion card?",
        "  \u{1b}[0m\u{1b}[38;2;177;185;249m❯ \u{1b}[0m\u{1b}[38;2;168;168;168m1. \u{1b}[0m\u{1b}[38;2;177;185;249mYes, all of it\u{1b}[0m",
        "       \u{1b}[0m\u{1b}[38;2;168;168;168mBoth paragraphs and both bullets are visible.\u{1b}[0m",
        "    \u{1b}[0m\u{1b}[38;2;168;168;168m2. \u{1b}[0mNo or partly",
        "       \u{1b}[0m\u{1b}[38;2;168;168;168mSome or all of the text is missing or shortened.\u{1b}[0m",
        "    \u{1b}[0m\u{1b}[38;2;168;168;168m3. Type something else\u{1b}[0m",
        "",
        "  \u{1b}[0m\u{1b}[38;2;168;168;168m↑/↓ to navigate · enter to select · esc to cancel\u{1b}[0m",
    ]

    private static let expected =
        "Diesel generators burn fuel through compression ignition, so they need no spark plugs, and they suit "
        + "standby power because they start and take load fast. Keeping one reliable means sampling and filtering "
        + "stored fuel and running it under load on a schedule."

    @Test func theReplyAboveAQuestionShowsUntilTheConversationHasIt() async throws {
        let screen = ANSIScreenDecoder.decode(Self.question.joined(separator: "\n"))
        let history = ANSIScreenDecoder.decode((Self.reply + Self.question).joined(separator: "\n"))
        var io = BlockedScreenIO(readScreen: { screen }, sendKeys: { _ in }, paste: { _ in })
        io.readHistory = { history }
        let store = BlockedCardStore(program: .claude, io: io, clock: ManualClock().clock)
        store.update(activity: .blocked)
        await store.refresh()
        guard case .card(let card) = store.content else {
            Issue.record("Expected a card, got \(store.content)")
            return
        }
        #expect(card.dialog.kind == .claudeQuestion)
        await store.preambleRead?.value
        #expect(store.history.terminalReply?.text == Self.expected)
        let shown = store.history.marking([])
        #expect(shown.map(\.content) == [.assistant(ChatAssistantMessage(text: Self.expected))])

        store.update(
            transcript: ChatTranscript(
                entries: [
                    ChatEntry(
                        id: ChatEntryID("reply"), sourceOffset: 0,
                        content: .reasoning(ChatReasoning(text: Self.expected + "\n")))
                ],
                pendingRequests: []))
        #expect(store.history.terminalReply == nil)
    }

    @Test func aStaleHistoryReadAfterClosingDoesNotPublish() async throws {
        let questionScreen = ANSIScreenDecoder.decode(Self.question.joined(separator: "\n"))
        let emptyScreen = ANSIScreenDecoder.decode("❯ ")
        let history = ANSIScreenDecoder.decode((Self.reply + Self.question).joined(separator: "\n"))
        let gate = AsyncStream<Void>.makeStream()
        let started = AsyncStream<Void>.makeStream()
        var currentScreen = questionScreen
        var io = BlockedScreenIO(
            readScreen: { await MainActor.run { currentScreen } },
            sendKeys: { _ in },
            paste: { _ in })
        io.readHistory = {
            started.continuation.yield()
            var iterator = gate.stream.makeAsyncIterator()
            _ = await iterator.next()
            return history
        }
        let store = BlockedCardStore(program: .claude, io: io, clock: ManualClock().clock)
        store.update(activity: .blocked)
        await store.refresh()
        var startedIterator = started.stream.makeAsyncIterator()
        _ = await startedIterator.next()

        currentScreen = emptyScreen
        store.update(activity: .idle)
        await store.refresh()
        gate.continuation.yield()
        gate.continuation.finish()
        await Task.yield()
        #expect(store.history.terminalReply == nil)
    }
}
