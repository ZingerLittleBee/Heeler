import Foundation
import Testing

import HeelerCore
import HeelerChatCore
import HeelerDomain
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport
import HeelerDomainTestSupport

/// Pi's question add-on: the card comes from the transcript's open call and
/// the answers go to Heeler's extension as data, with no key sent.
@MainActor
@Suite("Pi question card", .timeLimit(.minutes(1)))
struct PiQuestionCardTests {
    private static let request = ChatPendingRequest(
        entryID: ChatEntryID("pi:1"), callID: "call|1", kind: .question, toolName: "ask_user_question",
        summary: "Which size range?",
        questions: [
            ChatQuestion(header: "Size", text: "Which size range?", options: ["Small", "Large"]),
            ChatQuestion(header: "Color", text: "Which colors?", options: ["Red", "Blue"], isMultiSelect: true),
        ])

    /// What the fake Host's extension did, and what reached it.
    private actor Host {
        var outcome: PiQuestionAnswer.Outcome
        var delivered: [(String, String)] = []
        var keys: [[String]] = []
        init(_ outcome: PiQuestionAnswer.Outcome) { self.outcome = outcome }
        func deliver(_ callID: String, _ payload: Data) -> PiQuestionAnswer.Outcome {
            delivered.append((callID, String(decoding: payload, as: UTF8.self)))
            return outcome
        }
        func record(_ pressed: [String]) { keys.append(pressed) }
    }

    private static func store(_ host: Host, delivers: Bool = true) -> BlockedCardStore {
        var io = BlockedScreenIO(
            readScreen: { ANSIScreen(rows: []) },
            sendKeys: { keys in await host.record(keys) },
            paste: { _ in })
        if delivers {
            io.answerPiQuestion = { callID, payload in await host.deliver(callID, payload) }
        }
        return BlockedCardStore(program: .pi, io: io, clock: ManualClock().clock)
    }

    private static func shown(_ store: BlockedCardStore) async -> BlockedCard? {
        store.update(transcript: ChatTranscript(entries: [], pendingRequests: [request]))
        store.update(activity: .blocked)
        await store.refresh()
        if case .card(let card) = store.content { return card }
        return nil
    }

    @Test func anOpenCallShowsAFormCardFromTheTranscript() async throws {
        let store = Self.store(Host(.delivered))
        let card = try #require(await Self.shown(store))
        #expect(card.dialog.kind == .piQuestion)
        #expect(card.request?.callID == "call|1")
        let form = try #require(QuestionForm(card: card))
        #expect(form.questions.count == 2)
        #expect(form.writesInWithSelection)
        #expect(!form.skipsPageByPage)
    }

    @Test func aSingleQuestionIsAFormToo() async throws {
        var single = Self.request
        single.questions.removeLast()
        let card = BlockedCard(dialog: try #require(PiQuestionAnswer.dialog(for: single)), request: single)
        #expect(QuestionForm(card: card) != nil)
    }

    @Test func aHostThatCannotDeliverShowsNoCard() async {
        let store = Self.store(Host(.delivered), delivers: false)
        #expect(await Self.shown(store) == nil)
    }

    @Test func submitDeliversTheAnswersOnceAndSendsNoKey() async throws {
        let host = Host(.delivered)
        let store = Self.store(host)
        let card = try #require(await Self.shown(store))
        await store.submit([.option(1), .options([0, 1], text: "Green")], shownCard: card)
        let delivered = await host.delivered
        #expect(delivered.count == 1)
        #expect(delivered[0].0 == "call|1")
        #expect(
            delivered[0].1
                == #"{"answers":[{"optionIndexes":[1],"questionIndex":0},{"optionIndexes":[0,1],"questionIndex":1,"text":"Green"}]}"#)
        #expect(await host.keys.isEmpty)
        #expect(store.content == .none)
        // The call stays open in the transcript for a moment: no card again.
        store.update(transcript: ChatTranscript(entries: [], pendingRequests: [Self.request]))
        await store.refresh()
        #expect(store.content == .none)
    }

    @Test func aRefusedAnswerKeepsTheCardWithTheAddOnsReason() async throws {
        let host = Host(.refused(code: "invalid_answer", reason: "no answer for question 2"))
        let store = Self.store(host)
        let card = try #require(await Self.shown(store))
        await store.submit([.option(0), .options([1])], shownCard: card)
        #expect(store.notice == "no answer for question 2")
        #expect(store.content == .card(card))
        #expect(store.progress == .ready)
    }

    @Test func anExtensionThatHasNoSuchQuestionStepsAsideForTheTerminal() async throws {
        let host = Host(.absent)
        let store = Self.store(host)
        let card = try #require(await Self.shown(store))
        await store.submit([.option(0), .options([0])], shownCard: card)
        #expect(store.content == .none)
        #expect(store.notice?.contains("terminal") == true)
        #expect(await host.keys.isEmpty)
    }

    @Test func stopDeclinesTheQuestionnaireAsData() async throws {
        let host = Host(.delivered)
        let store = Self.store(host)
        let card = try #require(await Self.shown(store))
        await store.perform(.dismiss, shownCard: card)
        #expect(await host.delivered.map(\.1) == [#"{"cancel":true}"#])
        #expect(await host.keys.isEmpty)
    }

    // MARK: The wire

    @Test func theStemSpellsACallIdTheWayTheExtensionDoes() {
        #expect(PiQuestionAnswer.stem(for: "toolu_01AB-c") == "toolu_01AB-c")
        #expect(PiQuestionAnswer.stem(for: "call|x/../y") == "call_x____y")
        #expect(PiQuestionAnswer.stem(for: String(repeating: "a", count: 300)).count == 120)
    }

    @Test func aSkippedQuestionCannotGoOut() {
        #expect(PiQuestionAnswer.payload(for: [.option(0), .skipped]) == nil)
    }

    @Test func theScriptQuotesTheAnswerAndNamesTheStem() throws {
        let payload = Data(#"{"answers":[{"questionIndex":0,"text":"it's"}]}"#.utf8)
        let script = String(decoding: PiQuestionAnswer.deliveryScript(callID: "call|1", payload: payload), as: UTF8.self)
        #expect(script.contains("s='call_1'"))
        #expect(script.contains(#"it'\''s"#))
        #expect(script.contains("HEELER_PI_ANSWERS_DIR"))
    }

    @Test func theOutcomeReadsTheScriptsOutput() {
        #expect(PiQuestionAnswer.outcome(stdout: "HEELER_PI_ABSENT\n") == .absent)
        #expect(PiQuestionAnswer.outcome(stdout: "HEELER_PI_RESULT\n{\"ok\":true}\n") == .delivered)
        #expect(
            PiQuestionAnswer.outcome(stdout: "HEELER_PI_RESULT\n{\"ok\":false,\"code\":\"invalid_answer\",\"reason\":\"r\"}\n")
                == .refused(code: "invalid_answer", reason: "r"))
        #expect(PiQuestionAnswer.outcome(stdout: "HEELER_PI_RESULT\n{\"ok\":false,\"code\":\"not_found\"}\n") == .absent)
        #expect(PiQuestionAnswer.outcome(stdout: "HEELER_PI_PENDING\n") == .unknown)
        #expect(PiQuestionAnswer.outcome(stdout: "") == .unknown)
    }
}
