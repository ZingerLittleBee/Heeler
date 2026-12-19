import Foundation
import HeelerChatCore
import HeelerCore
import Testing

@Suite struct ChatSideChatTests {
    private static let start = Date(timeIntervalSince1970: 1_000_000)

    private static func at(_ seconds: TimeInterval) -> Date {
        start.addingTimeInterval(seconds)
    }

    private static func asked(_ question: String) -> (ChatSideChat, UUID) {
        var thread = ChatSideChat()
        let entry = thread.ask(question, at: start)
        thread.sent(entry.id, messageID: UUID())
        return (thread, entry.id)
    }

    @Test func aSentQuestionClaimsTheMatchingObservationAndKeepsItsAnswer() throws {
        var (thread, id) = Self.asked("Why  is the build slow?")
        #expect(thread.entry(id)?.state == .answering)
        #expect(thread.isAnswering)

        thread.observe([.init(id: "side-1", question: "Why is the build slow?", phase: .answering)], at: Self.at(2))
        #expect(thread.entry(id)?.sourceID == "side-1")
        #expect(thread.entries.count == 1)

        thread.observe(
            [.init(id: "side-1", question: "Why is the build slow?", phase: .answered("Disk."), finishedAt: Self.at(9))],
            at: Self.at(10))
        let entry = try #require(thread.entry(id))
        #expect(entry.answer == "Disk.")
        #expect(entry.answerDuration == 9)
        #expect(entry.isUnread)
        #expect(thread.unreadCount == 1)
        #expect(thread.lastAnswer == "Disk.")
        #expect(!thread.isAnswering)

        thread.observe([], at: Self.at(20))
        #expect(thread.entry(id)?.answer == "Disk.", "agy forgets a dismissed side question; the thread keeps it")

        thread.markRead()
        #expect(thread.unreadCount == 0)
    }

    @Test func aQuestionAskedInTheTerminalJoinsTheThreadWithoutCountingAsUnread() throws {
        var thread = ChatSideChat()

        thread.observe([.init(id: "side-1", question: nil, phase: .answering)], at: Self.at(1))
        #expect(thread.isEmpty, "a question is shown once its text is known")

        thread.observe([.init(id: "side-1", question: "What changed?", phase: .answering)], at: Self.at(2))
        let entry = try #require(thread.entries.first)
        #expect(entry.origin == .terminal)
        #expect(entry.state == .answering)

        thread.observe([.init(id: "side-1", question: "What changed?", phase: .answered("Two files."))], at: Self.at(3))
        #expect(thread.entries.first?.answer == "Two files.")
        #expect(thread.unreadCount == 0)
        #expect(thread.entries.first?.answerDuration == nil)
    }

    @Test func aSideQuestionThatVanishesWhileAnsweringIsCancelled() {
        var (thread, id) = Self.asked("Why?")
        thread.observe([.init(id: "side-1", question: "Why?", phase: .answering)], at: Self.at(1))

        thread.observe([], at: Self.at(2))

        #expect(thread.entry(id)?.state == .cancelled)
    }

    @Test func aQuestionWithNoSideQuestionInAMinuteIsUnconfirmedUntilOneArrives() {
        var (thread, id) = Self.asked("Why?")

        thread.expireUnmatched(at: Self.at(59))
        #expect(thread.entry(id)?.state == .answering)
        thread.expireUnmatched(at: Self.at(60))
        #expect(thread.entry(id)?.state == .unconfirmed)

        thread.observe([.init(id: "side-1", question: "Why?", phase: .answered("Because."))], at: Self.at(70))

        #expect(thread.entries.count == 1)
        #expect(thread.entry(id)?.answer == "Because.")
    }

    @Test func anEndedSideQuestionWithNoAnswerIsUnconfirmedAndAFailureIsShown() {
        var (thread, id) = Self.asked("One")
        let second = thread.ask("Two", at: Self.at(1)).id
        thread.sent(second, messageID: nil)

        thread.observe(
            [
                .init(id: "a", question: "One", phase: .ended),
                .init(id: "b", question: "Two", phase: .failed("Quota exceeded.")),
            ], at: Self.at(5))

        #expect(thread.entry(id)?.state == .unconfirmed)
        #expect(thread.entry(second)?.state == .failed("Quota exceeded."))
    }

    @Test func cancelledAndClearedSideQuestionsStayForgotten() {
        var (thread, id) = Self.asked("Why?")
        thread.observe([.init(id: "side-1", question: "Why?", phase: .answering)], at: Self.at(1))
        thread.cancel(id)

        thread.observe([.init(id: "side-1", question: "Why?", phase: .answered("Late."))], at: Self.at(2))
        #expect(thread.entry(id)?.state == .cancelled)
        #expect(thread.entries.count == 1)

        thread.observe([.init(id: "side-2", question: "Other?", phase: .answered("Yes."))], at: Self.at(3))
        #expect(thread.entries.count == 2)
        thread.clear(Set(thread.entries.map(\.id)))
        thread.observe([.init(id: "side-2", question: "Other?", phase: .answered("Yes."))], at: Self.at(4))

        #expect(thread.isEmpty)
    }

    @Test func aQuestionCancelledOrClearedBeforeAgyRecordsItDoesNotReturnFromTheTerminal() {
        var (cancelled, id) = Self.asked("Why?")
        cancelled.cancel(id)
        cancelled.observe([.init(id: "side-1", question: "Why?", phase: .answered("Late."))], at: Self.at(1))
        #expect(cancelled.entries.count == 1)
        #expect(cancelled.entry(id)?.state == .cancelled)

        var (cleared, _) = Self.asked("Why?")
        cleared.clear(Set(cleared.entries.map(\.id)))
        cleared.observe([.init(id: "side-1", question: "Why?", phase: .answered("Late."))], at: Self.at(1))
        #expect(cleared.isEmpty)

        cleared.observe(
            [
                .init(id: "side-1", question: "Why?", phase: .answered("Late.")),
                .init(id: "side-2", question: "Why?", phase: .answering),
            ],
            at: Self.at(2))
        #expect(cleared.entries.map(\.origin) == [.terminal])
    }

    @Test func aQuestionAskedAgainAfterAnEarlyCancelTakesTheNewerSideQuestion() {
        var (thread, first) = Self.asked("Why?")
        thread.cancel(first)
        let second = thread.ask("Why?", at: Self.at(1)).id
        thread.sent(second, messageID: UUID())

        thread.observe(
            [
                .init(id: "side-1", question: "Why?", phase: .answered("Old.")),
                .init(id: "side-2", question: "Why?", phase: .answered("New.")),
            ],
            at: Self.at(2))

        #expect(thread.entry(second)?.answer == "New.")
        #expect(thread.entries.count == 2)

        var (dismissed, cancelled) = Self.asked("Why?")
        dismissed.cancel(cancelled)
        let again = dismissed.ask("Why?", at: Self.at(1)).id
        dismissed.sent(again, messageID: UUID())
        dismissed.observe([.init(id: "side-2", question: "Why?", phase: .answered("New."))], at: Self.at(2))

        #expect(dismissed.entry(again)?.answer == "New.")
    }

    @Test func aQuestionCancelledBeforeAgyRecordedItDoesNotHideLaterOnes() {
        var (thread, first) = Self.asked("Why?")
        thread.cancel(first)
        let second = thread.ask("Why?", at: Self.at(1)).id
        thread.sent(second, messageID: UUID())
        thread.observe([.init(id: "side-2", question: "Why?", phase: .answered("New."))], at: Self.at(2))

        thread.observe(
            [
                .init(id: "side-2", question: "Why?", phase: .answered("New.")),
                .init(id: "side-3", question: "Why?", phase: .answering),
            ],
            at: Self.at(3))

        #expect(thread.entries.map(\.origin) == [.chat, .chat, .terminal])
        #expect(thread.entries.last?.sourceID == "side-3")
    }

    @Test func aCancelledQuestionAgyHasNotNamedYetDoesNotReturnAfterTheNextOne() {
        var (thread, first) = Self.asked("Why?")
        thread.observe([.init(id: "side-1", question: nil, phase: .answering)], at: Self.at(1))
        thread.cancel(first)
        let second = thread.ask("Next?", at: Self.at(2)).id
        thread.sent(second, messageID: UUID())
        thread.observe(
            [
                .init(id: "side-1", question: nil, phase: .answering),
                .init(id: "side-2", question: "Next?", phase: .answering),
            ],
            at: Self.at(3))

        thread.observe(
            [
                .init(id: "side-1", question: "Why?", phase: .answered("Old.")),
                .init(id: "side-2", question: "Next?", phase: .answering),
            ],
            at: Self.at(4))

        #expect(thread.entries.map(\.origin) == [.chat, .chat])
        #expect(thread.entry(second)?.sourceID == "side-2")
    }

    @Test func aLateSendFailureLeavesASideQuestionAgyIsAnswering() {
        var thread = ChatSideChat()
        let id = thread.ask("Why?", at: Self.start).id
        thread.observe([.init(id: "side-1", question: "Why?", phase: .answering)], at: Self.at(1))

        thread.fail(id, reason: "Timed out.")
        thread.markUnconfirmed(id)

        #expect(thread.entry(id)?.state == .answering)
        #expect(thread.entry(id)?.sourceID == "side-1")
    }

    @Test func aCancelledQuestionDoesNotHideATerminalOneThatWasThereBeforeIt() {
        var thread = ChatSideChat()
        thread.observe([.init(id: "side-0", question: nil, phase: .answering)], at: Self.at(1))
        let id = thread.ask("Why?", at: Self.at(2)).id
        thread.sent(id, messageID: UUID())
        thread.cancel(id)

        thread.observe([.init(id: "side-0", question: "Why?", phase: .answered("Earlier."))], at: Self.at(3))
        thread.observe(
            [
                .init(id: "side-0", question: "Why?", phase: .answered("Earlier.")),
                .init(id: "side-1", question: "Why?", phase: .answered("Cancelled.")),
            ],
            at: Self.at(4))

        #expect(thread.entries.map(\.origin) == [.chat, .terminal])
        #expect(thread.entries.last?.sourceID == "side-0")
    }

    @Test func aNewQuestionDoesNotTakeASideQuestionThatWasThereBeforeIt() {
        var thread = ChatSideChat()
        thread.observe([.init(id: "side-1", question: nil, phase: .answering)], at: Self.at(1))
        let id = thread.ask("What changed?", at: Self.at(2)).id
        thread.sent(id, messageID: UUID())

        thread.observe([.init(id: "side-1", question: "What changed?", phase: .answered("Old."))], at: Self.at(3))
        #expect(thread.entry(id)?.sourceID == nil)
        #expect(thread.entries.map(\.origin) == [.chat, .terminal])

        thread.observe(
            [
                .init(id: "side-1", question: "What changed?", phase: .answered("Old.")),
                .init(id: "side-2", question: "What changed?", phase: .answered("New.")),
            ],
            at: Self.at(4))
        #expect(thread.entry(id)?.answer == "New.")
    }

    @Test func aLongQuestionMatchesTheShortenedTextAgyRecords() {
        let question = String(repeating: "word ", count: 1000)
        var (thread, id) = Self.asked(question)
        let recorded = String(ChatSideQuestionRules.normalized(question).prefix(3999)) + "…"

        thread.observe([.init(id: "side-1", question: recorded, phase: .answered("Done."))], at: Self.at(2))

        #expect(thread.entries.count == 1)
        #expect(thread.entry(id)?.answer == "Done.")
    }

    @Test func aRefusedQuestionLeavesTheThreadAndAFailedSendIsShown() {
        var thread = ChatSideChat()
        let refused = thread.ask("Refused", at: Self.start).id
        let failed = thread.ask("Failed", at: Self.start).id

        thread.withdraw(refused)
        thread.fail(failed, reason: "Offline.")

        #expect(thread.entries.map(\.id) == [failed])
        #expect(thread.entry(failed)?.state == .failed("Offline."))
        #expect(!thread.isAnswering)
    }

    @Test func agyItemsBecomeObservations() {
        let snapshot = AgySideQuestionSnapshot(
            items: [
                .init(id: "a", title: "", status: .working, question: "Q1"),
                .init(id: "b", title: "", status: .idle, question: "Q2", answer: "A2"),
                .init(id: "c", title: "", status: .idle, question: "Q3", failure: "F3"),
                .init(id: "d", title: "", status: .idle, question: "Q4"),
            ], isLive: true)

        #expect(
            ChatSideQuestionObservation.agy(snapshot).map(\.phase) == [
                .answering, .answered("A2"), .failed("F3"), .ended,
            ])
    }

    @Test func aSideQuestionIsSentAsBtwWithItsWhitespaceFolded() {
        #expect(ChatSideQuestionRules.outgoingText("  why\n is  it slow? ") == "/btw why is it slow? ")
        #expect(ChatSideQuestionRules.validate(" \n ", program: .agy) == .invalidText("Type a question first."))
        #expect(ChatSideQuestionRules.validate("\u{200B}", program: .agy) == .invalidText("Type a question first."))
        #expect(
            ChatSideQuestionRules.validate("a\u{1B}[2J", program: .agy)
                == .invalidText("The message contains terminal control characters."))
        #expect(ChatSideQuestionRules.validate("why?", program: .agy) == nil)
    }

    @Test func agyGrokAndOmpOfferSideChat() {
        #expect(ChatProgram.allCases.filter(ChatSideQuestionRules.supports) == [.omp, .grok, .agy])
    }

    private static func agyScreen(_ card: [String]) -> ANSIScreen {
        let rows = ["  Antigravity CLI"] + card + [String(repeating: "─", count: 60), ">", String(repeating: "─", count: 60)]
        return ANSIScreenDecoder.decode(rows.joined(separator: "\r\n"))
    }

    private static let working = agyScreen([
        " ┃ /btw what is 2+2? answer in one", " ┃ short sentence", " ┃", " ┃ ⣽  Working... (Enter/Esc to cancel)",
    ])

    private static let answered = agyScreen([
        " ┃ /btw what is 2+2?", " ┃", " ┃   It is 4.", " ┃ Tab to expand · Enter/Esc to dismiss",
    ])

    @Test func agysSideQuestionCardIsRead() throws {
        let working = try #require(ChatSideQuestionCard.read(Self.working, program: .agy))
        #expect(working == ChatSideQuestionCard(question: "what is 2+2? answer in one short sentence", phase: .answering))
        #expect(working.shows("what is 2+2?  answer in one short sentence"))
        #expect(!working.shows("what is 3+3?"))

        #expect(
            ChatSideQuestionCard.read(Self.answered, program: .agy)
                == ChatSideQuestionCard(question: "what is 2+2?", phase: .answered))
        #expect(ChatSideQuestionCard.read(Self.agyScreen([" ┃ plain quote"]), program: .agy) == nil)
        #expect(ChatSideQuestionCard.read(Self.working, program: .grok) == nil)
    }

    @Test func aCardWithNoBlankRowBeforeItsHintReadsOnlyTheQuestion() async {
        let compact = Self.agyScreen([" ┃ /btw what is 2+2?", " ┃ ⣽  Working... (Enter/Esc to cancel)"])
        let terminal = Terminal([compact])

        #expect(
            ChatSideQuestionCard.read(compact, program: .agy)
                == ChatSideQuestionCard(question: "what is 2+2?", phase: .answering))
        #expect(await ChatSideQuestionControl.stop(question: "what is 2+2?", program: .agy, io: Self.io(terminal)) == .sent)
    }

    @Test func stopFindsACardWhoseQuestionHasEmojiJoinersAndVariationSelectors() async {
        let question = "is \u{2764}\u{FE0F} or \u{1F469}\u{200D}\u{1F4BB} faster?"
        let terminal = Terminal([Self.agyScreen([" ┃ /btw \(question)", " ┃", " ┃ ⣽  Working... (Enter/Esc to cancel)"])])

        #expect(await ChatSideQuestionControl.stop(question: question, program: .agy, io: Self.io(terminal)) == .sent)
        #expect(await terminal.keys == [["esc"]])
    }

    @Test func aCardThatGoesAwayBeforeTheKeyIsReportedAsNotShowing() async {
        let terminal = Terminal([Self.working, Self.answered])
        let io = BlockedScreenIO(
            readScreen: { await terminal.read() },
            sendKeys: { await terminal.send($0) },
            paste: { _ in },
            typeWhileShowing: { typing, stillShows in
                guard await stillShows(await terminal.read()) else { throw CardChanged() }
                if case .keys(let keys) = typing { await terminal.send(keys) }
            })

        #expect(
            await ChatSideQuestionControl.stop(
                question: "what is 2+2? answer in one short sentence", program: .agy, io: io) == .notShowing)
        #expect(await terminal.keys.isEmpty)
    }

    private struct CardChanged: Error {}

    @Test func aCardLeftAboveAnExitedAgyIsNotRead() async {
        let exited = ANSIScreenDecoder.decode(
            [
                "  Antigravity CLI", " ┃ /btw what is 2+2?", " ┃ ⣽  Working... (Enter/Esc to cancel)",
                String(repeating: "─", count: 60), ">", String(repeating: "─", count: 60),
                "Resume with -c (or command below):", "agy -c", "$",
            ].joined(separator: "\r\n"))
        let terminal = Terminal([exited])

        #expect(ChatSideQuestionCard.read(exited, program: .agy) == nil)
        #expect(await ChatSideQuestionControl.preflight(program: .agy, io: Self.io(terminal)) == nil)
        #expect(await ChatSideQuestionControl.stop(question: "what is 2+2?", program: .agy, io: Self.io(terminal)) == .notShowing)
        #expect(await terminal.keys.isEmpty)
    }

    private actor Terminal {
        var screens: [ANSIScreen]
        var keys: [[String]] = []

        init(_ screens: [ANSIScreen]) { self.screens = screens }

        func read() -> ANSIScreen {
            screens.count > 1 ? screens.removeFirst() : screens[0]
        }

        func send(_ keys: [String]) { self.keys.append(keys) }
    }

    private static func io(_ terminal: Terminal) -> BlockedScreenIO {
        BlockedScreenIO(
            readScreen: { await terminal.read() },
            sendKeys: { await terminal.send($0) },
            paste: { _ in })
    }

    @Test func stopPressesEscapeOnlyWhileTheCardStillAnswersThatQuestion() async {
        let answering = Terminal([Self.working])
        #expect(
            await ChatSideQuestionControl.stop(
                question: "what is 2+2? answer in one short sentence", program: .agy, io: Self.io(answering)) == .sent)
        #expect(await answering.keys == [["esc"]])

        let other = Terminal([Self.working])
        #expect(await ChatSideQuestionControl.stop(question: "Different?", program: .agy, io: Self.io(other)) == .notShowing)
        #expect(await other.keys.isEmpty)

        let finished = Terminal([Self.answered])
        #expect(await ChatSideQuestionControl.stop(question: "what is 2+2?", program: .agy, io: Self.io(finished)) == .notShowing)
        #expect(await finished.keys.isEmpty)
    }

    @Test func anotherSideQuestionWaitsWhileOneIsAnswering() async {
        #expect(
            await ChatSideQuestionControl.preflight(program: .agy, io: Self.io(Terminal([Self.working])))
                == .inputNotReady(ChatSideQuestionControl.busyReason))
        #expect(await ChatSideQuestionControl.preflight(program: .agy, io: Self.io(Terminal([Self.answered]))) == nil)
    }
}
