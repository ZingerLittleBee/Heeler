import Foundation
import Testing

import HeelerCore
import HeelerChatCore
import HeelerDomain
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport

@MainActor
@Suite("Oh My Pi question cards built from the request", .timeLimit(.minutes(1)))
struct OmpRequestCardStoreTests {
    private static let radio = """
        <form><fieldset><legend>Which size?</legend>
        <label><input type="radio" name="size" value="s"> Small</label>
        <label><input type="radio" name="size" value="l"> Large</label></fieldset></form>
        """
    private static let text = #"<form><label>Your name <input type="text" name="name"></label></form>"#
    private static let several = """
        <form>
        <fieldset><legend>Which size?</legend>
        <label><input type="radio" name="size" value="s"> Small</label>
        <label><input type="radio" name="size" value="l"> Large</label></fieldset>
        <label>Your name <input type="text" name="name"></label>
        </form>
        """

    private static func marker(_ html: String, call: String = "call-1") -> AgentRequest.Open {
        let object: [String: Any] = ["v": 1, "pid": 4242, "toolCallId": call, "kind": "form", "html": html]
        return AgentRequest.Open(
            name: call, input: (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data())
    }

    private static func store(_ host: OmpRequestHost) -> BlockedCardStore {
        var io = BlockedScreenIO(
            readScreen: {
                await host.noteScreenRead()
                throw TransportError.cancelled
            },
            sendKeys: { keys in await host.noteKeys(keys) },
            paste: { _ in })
        io.readRequests = { await host.read() }
        io.answerPiQuestion = { callID, payload in await host.deliver(callID, payload) }
        return BlockedCardStore(program: .omp, io: io, clock: ManualClock().clock)
    }

    private static func shown(_ store: BlockedCardStore, activity: ChatAgentActivity = .working) async -> BlockedCard? {
        store.update(activity: activity)
        await store.refresh()
        if case .card(let card) = store.content { return card }
        return nil
    }

    @Test("An open form request gets a card that takes data, whatever the screen can be read as")
    func openRequestGetsACard() async throws {
        let host = OmpRequestHost([Self.marker(Self.radio)])
        let store = Self.store(host)
        let card = try #require(await Self.shown(store))

        #expect(card.takesRequest)
        #expect(card.takesData)
        #expect(card.requestName == "call-1")
        #expect(card.dialog.kind == .ompQuestion)
        #expect(card.request?.callID == "call-1")
        #expect(store.replacesComposer)
        #expect(await host.screenReads == 0)
    }

    @Test("A blocked Agent whose screen reads as nothing gets the request card in its place")
    func requestFillsAnUnreadableScreen() async throws {
        let host = OmpRequestHost([Self.marker(Self.radio)])
        let store = Self.store(host)
        let card = try #require(await Self.shown(store, activity: .blocked))

        #expect(card.takesRequest)
        #expect(await host.screenReads > 0)
    }

    @Test("A tap on an option answers through the extension as data, with no screen read and no key")
    func optionAnswersThroughTheExtension() async throws {
        let host = OmpRequestHost([Self.marker(Self.radio)], keepsMarker: true)
        let store = Self.store(host)
        let card = try #require(await Self.shown(store))

        await store.perform(.choose(ordinal: 2), shownCard: card)

        #expect(await host.delivered == [.init(callID: "call-1", payload: #"{"data":{"size":"l"}}"#)])
        #expect(await host.keys.isEmpty)
        #expect(await host.screenReads == 0)
        #expect(store.content == .none)
        #expect(store.progress == .ready)

        await store.refresh()
        #expect(store.content == .none)
    }

    @Test("A typed answer to a single text field goes as data")
    func typedAnswerGoesAsData() async throws {
        let host = OmpRequestHost([Self.marker(Self.text)])
        let store = Self.store(host)
        let card = try #require(await Self.shown(store))

        await store.perform(.respond(ordinal: 1, text: "Ada"), shownCard: card)

        #expect(await host.delivered == [.init(callID: "call-1", payload: #"{"data":{"name":"Ada"}}"#)])
        #expect(await host.keys.isEmpty)
    }

    @Test("A form with several fields is filled in on the card and sent as one answer")
    func severalFieldsGoTogether() async throws {
        let host = OmpRequestHost([Self.marker(Self.several)])
        let store = Self.store(host)
        let card = try #require(await Self.shown(store))
        let form = try #require(QuestionForm(card: card))
        #expect(form.takesData)
        #expect(form.questions.map(\.id) == ["size", "name"])

        await store.submit([.option(0), .text("Ada")], shownCard: card)

        #expect(await host.delivered == [.init(callID: "call-1", payload: #"{"data":{"name":"Ada","size":"s"}}"#)])
        #expect(await host.keys.isEmpty)
        #expect(await host.screenReads == 0)
        #expect(store.content == .none)
    }

    @Test("Stop on a request card sends nothing and says to answer in the terminal")
    func stopSendsNothing() async throws {
        let host = OmpRequestHost([Self.marker(Self.radio)])
        let store = Self.store(host)
        let card = try #require(await Self.shown(store))

        await store.perform(.dismiss, shownCard: card)

        #expect(await host.delivered.isEmpty)
        #expect(await host.keys.isEmpty)
        #expect(store.notice == BlockedCardStore.cannotSendMessage)
        #expect(store.content == .card(card))
    }

    @Test("An answer the extension cannot place says so and sends no key")
    func absentAnswerIsReported() async throws {
        let host = OmpRequestHost([Self.marker(Self.radio)], outcome: .absent, keepsMarker: true)
        let store = Self.store(host)
        let card = try #require(await Self.shown(store))

        await store.perform(.choose(ordinal: 1), shownCard: card)

        #expect(await host.delivered.count == 1)
        #expect(await host.keys.isEmpty)
        #expect(store.notice?.contains("terminal") == true)
    }

    @Test("An answer the extension refuses shows its reason and keeps the card")
    func refusedAnswerShowsTheReason() async throws {
        let host = OmpRequestHost(
            [Self.marker(Self.radio)], outcome: .refused(code: "invalid_payload", reason: "size is required"),
            keepsMarker: true)
        let store = Self.store(host)
        let card = try #require(await Self.shown(store))

        await store.perform(.choose(ordinal: 1), shownCard: card)

        #expect(await host.delivered.count == 1)
        #expect(await host.keys.isEmpty)
        #expect(store.notice == "size is required")
        #expect(store.content == .card(card))
        #expect(store.progress == .ready)
    }

    @Test("A request that is no longer listed takes its card away")
    func goneRequestClears() async throws {
        let host = OmpRequestHost([Self.marker(Self.radio)])
        let store = Self.store(host)
        _ = try #require(await Self.shown(store))

        await host.set([])
        await store.refresh()

        #expect(store.content == .none)
    }

    @Test("An ask form the transcript shows answered gets no new card and clears a shown one")
    func anAskFormTheTranscriptShowsAnsweredGetsNoNewCard() async throws {
        let answered = ChatTranscript(
            entries: [
                ChatEntry(
                    id: ChatEntryID("pi:tool:call-1"), sourceOffset: 0,
                    content: .tool(
                        ChatToolActivity(
                            kind: .question, name: "ask", title: "Which size?",
                            status: .succeeded, callID: "call-1")))
            ],
            pendingRequests: [])

        let coldHost = OmpRequestHost([Self.marker(Self.radio, call: "call-1")])
        let coldStore = Self.store(coldHost)
        coldStore.update(activity: .working)
        coldStore.update(transcript: answered)
        await coldStore.refresh()
        #expect(coldStore.content == .none)

        let liveHost = OmpRequestHost([Self.marker(Self.radio, call: "call-1")])
        let liveStore = Self.store(liveHost)
        _ = try #require(await Self.shown(liveStore))

        liveStore.update(transcript: answered)
        #expect(liveStore.content == .none)
        await liveStore.refresh()
        #expect(liveStore.content == .none)
    }
}

private actor OmpRequestHost {
    struct Delivery: Equatable {
        var callID: String
        var payload: String
    }

    private var waiting: [AgentRequest.Open]
    private let outcome: PiQuestionAnswer.Outcome
    private let keepsMarker: Bool
    private(set) var screenReads = 0
    private(set) var keys: [[String]] = []
    private(set) var delivered: [Delivery] = []

    init(_ waiting: [AgentRequest.Open], outcome: PiQuestionAnswer.Outcome = .delivered, keepsMarker: Bool = false) {
        self.waiting = waiting
        self.outcome = outcome
        self.keepsMarker = keepsMarker
    }

    func set(_ waiting: [AgentRequest.Open]) { self.waiting = waiting }
    func noteKeys(_ keys: [String]) { self.keys.append(keys) }
    func noteScreenRead() { screenReads += 1 }
    func read() -> [AgentRequest.Open] { waiting }

    func deliver(_ callID: String, _ payload: Data) -> PiQuestionAnswer.Outcome {
        delivered.append(Delivery(callID: callID, payload: String(decoding: payload, as: UTF8.self)))
        if !keepsMarker { waiting.removeAll { $0.name == PiQuestionAnswer.stem(for: callID) } }
        return outcome
    }
}
