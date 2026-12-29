import Foundation
import Testing

import HeelerCore
import HeelerChatCore
import HeelerDomain
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport

@MainActor
@Suite("Pi question cards built from the request", .timeLimit(.minutes(1)))
struct PiRequestCardStoreTests {
    private static func marker(call: String = "call-1", text: String = "Which size?") -> AgentRequest.Open {
        let json =
            #"{"v":1,"pid":4242,"toolCallId":"\#(call)","kind":"question","questions":[{"header":"Size","question":"\#(text)","multiSelect":false,"options":[{"label":"Small","description":"","hasPreview":false},{"label":"Large","description":"","hasPreview":false}]}]}"#
        return AgentRequest.Open(name: call, input: Data(json.utf8))
    }

    private static func transcriptRequest(call: String = "call-1") -> ChatPendingRequest {
        ChatPendingRequest(
            entryID: ChatEntryID("pi:1"), callID: call, kind: .question, toolName: PiQuestionAnswer.toolName,
            summary: "Which size?", questions: [ChatQuestion(header: "Size", text: "Which size?", options: ["Small", "Large"])])
    }

    private static func store(_ host: PiRequestHost, clock: ManualClock = ManualClock()) -> BlockedCardStore {
        var io = BlockedScreenIO(
            readScreen: {
                await host.noteScreenRead()
                throw TransportError.cancelled
            },
            sendKeys: { keys in await host.noteKeys(keys) },
            paste: { _ in })
        io.readRequests = { try await host.read() }
        io.answerPiQuestion = { callID, payload in await host.deliver(callID, payload) }
        return BlockedCardStore(program: .pi, io: io, clock: clock.clock)
    }

    @Test("An open request gets its card while Pi works, and the card is Pi's own question card")
    func openRequestGetsACard() async throws {
        let host = PiRequestHost([Self.marker()])
        let store = Self.store(host)
        store.update(activity: .working)
        await store.refresh()

        guard case .card(let card) = store.content else {
            Issue.record("Expected a card, got \(store.content)")
            return
        }
        #expect(card.takesRequest)
        #expect(card.requestName == "call-1")
        #expect(card.dialog.kind == .piQuestion)
        #expect(card.request?.callID == "call-1")
        #expect(store.replacesComposer)
        #expect(await host.screenReads == 0)
    }

    @Test("A question the transcript already shows is never replaced or doubled by the request")
    func transcriptCardStaysFirst() async {
        let host = PiRequestHost([Self.marker()])
        let store = Self.store(host)
        store.update(transcript: ChatTranscript(entries: [], pendingRequests: [Self.transcriptRequest()]))
        store.update(activity: .blocked)
        await store.refresh()
        guard case .card(let shown) = store.content else {
            Issue.record("Expected the transcript's card, got \(store.content)")
            return
        }
        #expect(!shown.takesRequest)

        await store.refresh()

        #expect(store.content == .card(shown))
        #expect(await host.reads == 0)
    }

    @Test("A tap on the request card answers through the extension with the call id and sends no key")
    func answerGoesThroughTheExtension() async throws {
        let host = PiRequestHost([Self.marker()])
        let store = Self.store(host)
        store.update(activity: .working)
        await store.refresh()
        guard case .card(let card) = store.content, let form = QuestionForm(card: card) else {
            Issue.record("Expected a form card, got \(store.content)")
            return
        }
        #expect(form.questions.count == 1)

        await store.submit([.option(1)], shownCard: card)

        #expect(await host.delivered == [.init(callID: "call-1", payload: #"{"answers":[{"optionIndexes":[1],"questionIndex":0}]}"#)])
        #expect(await host.keys.isEmpty)
        #expect(store.content == .none)
    }

    @Test("Stop on the request card sends cancel and no key")
    func stopCancels() async {
        let host = PiRequestHost([Self.marker()])
        let store = Self.store(host)
        store.update(activity: .working)
        await store.refresh()
        guard case .card(let card) = store.content else {
            Issue.record("Expected a card, got \(store.content)")
            return
        }

        await store.perform(.dismiss, shownCard: card)

        #expect(await host.delivered.map(\.payload) == [#"{"cancel":true}"#])
        #expect(await host.keys.isEmpty)
    }

    @Test("A delivered answer does not come back while its marker lingers, and may come back for a new marker")
    func deliveredAnswerStaysGone() async throws {
        let host = PiRequestHost([Self.marker()], keepsMarker: true)
        let store = Self.store(host)
        store.update(activity: .working)
        await store.refresh()
        guard case .card(let card) = store.content else {
            Issue.record("Expected a card, got \(store.content)")
            return
        }
        await store.submit([.option(0)], shownCard: card)
        #expect(store.content == .none)

        await store.refresh()
        #expect(store.content == .none)

        await host.set([])
        await store.refresh()
        await host.set([Self.marker()])
        await store.refresh()
        #expect(store.content != .none)
    }

    @Test("An answer the extension cannot place clears the card and the lingering marker does not bring it back")
    func absentAnswerStaysGone() async throws {
        let host = PiRequestHost([Self.marker()], outcome: .absent, keepsMarker: true)
        let store = Self.store(host)
        store.update(activity: .working)
        await store.refresh()
        guard case .card(let card) = store.content else {
            Issue.record("Expected a card, got \(store.content)")
            return
        }
        await store.submit([.option(0)], shownCard: card)
        #expect(store.content == .none)
        #expect(store.notice?.contains("terminal") == true)

        await store.refresh()
        #expect(store.content == .none)
    }

    @Test("A request that is not listed, as when its process is gone, shows no card and takes the card away")
    func goneRequestShowsNoCard() async {
        let host = PiRequestHost([])
        let store = Self.store(host)
        store.update(activity: .working)
        await store.refresh()
        #expect(store.content == .none)

        await host.set([Self.marker()])
        await store.refresh()
        #expect(store.content != .none)

        await host.set([])
        await store.refresh()
        #expect(store.content == .none)
    }

    @Test("A Pi Agent that is not working, idle or blocked reads no request")
    func unknownActivityReadsNothing() async {
        let host = PiRequestHost([Self.marker()])
        let store = Self.store(host)
        store.update(activity: .unknown)
        await store.refresh()

        #expect(store.content == .none)
        #expect(await host.reads == 0)
    }

    @Test("A question the transcript shows answered gets no new card and clears a shown one")
    func aQuestionTheTranscriptShowsAnsweredGetsNoNewCard() async {
        let answered = ChatTranscript(
            entries: [
                ChatEntry(
                    id: ChatEntryID("pi:tool:call-1"), sourceOffset: 0,
                    content: .tool(
                        ChatToolActivity(
                            kind: .question, name: PiQuestionAnswer.toolName, title: "Which size?",
                            status: .succeeded, callID: "call-1")))
            ],
            pendingRequests: [])

        let coldHost = PiRequestHost([Self.marker(call: "call-1")])
        let coldStore = Self.store(coldHost)
        coldStore.update(activity: .working)
        coldStore.update(transcript: answered)
        await coldStore.refresh()
        #expect(coldStore.content == .none)

        let liveHost = PiRequestHost([Self.marker(call: "call-1")])
        let liveStore = Self.store(liveHost)
        liveStore.update(activity: .working)
        await liveStore.refresh()
        #expect(liveStore.content != .none)

        liveStore.update(transcript: answered)
        #expect(liveStore.content == .none)
        await liveStore.refresh()
        #expect(liveStore.content == .none)
    }
}

private actor PiRequestHost {
    struct Delivery: Equatable {
        var callID: String
        var payload: String
    }

    private var waiting: [AgentRequest.Open]
    private let outcome: PiQuestionAnswer.Outcome
    private let keepsMarker: Bool
    private(set) var reads = 0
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

    func read() -> [AgentRequest.Open] {
        reads += 1
        return waiting
    }

    func deliver(_ callID: String, _ payload: Data) -> PiQuestionAnswer.Outcome {
        delivered.append(Delivery(callID: callID, payload: String(decoding: payload, as: UTF8.self)))
        if !keepsMarker { waiting.removeAll { $0.name == PiQuestionAnswer.stem(for: callID) } }
        return outcome
    }
}
