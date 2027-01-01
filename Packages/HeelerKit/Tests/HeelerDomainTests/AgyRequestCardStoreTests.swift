import Foundation
import Testing

import HeelerCore
import HeelerChatCore
import HeelerDomain
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport

@MainActor
@Suite("Antigravity CLI cards built from the request", .timeLimit(.minutes(1)))
struct AgyRequestCardStoreTests {
    private static func open(
        cascade: String = "root", step: Int = 3, kind: String = "permission", action: String = "command",
        target: String = "npm test", tool: String = "run_command", isCut: Bool = false,
        questions: [[String: Any]]? = nil
    ) -> AgentRequest.Open {
        var object: [String: Any] = [
            "cascade": cascade, "trajectory": "traj", "step": step, "kind": kind, "tool": tool, "action": action,
            "target": target, "isCut": isCut, "mark": "m", "waited": 1.0, "argumentsAreCut": false,
        ]
        if let questions { object["questions"] = questions }
        return AgentRequest.Open(
            name: "\(cascade).\(step).m", input: (try? JSONSerialization.data(withJSONObject: object)) ?? Data())
    }

    private static func fruit(_ text: String = "Which fruit?", options: [String] = ["apple", "banana"]) -> [String: Any] {
        ["question": text, "options": options, "multi": false]
    }

    private static func store(
        _ host: RequestHost, screen: ANSIScreen? = nil, conversation: String? = "root", reads: Bool = true
    ) -> BlockedCardStore {
        var io = BlockedScreenIO(
            readScreen: {
                await host.noteScreenRead()
                if let screen { return screen }
                throw TransportError.cancelled
            },
            sendKeys: { keys in await host.noteKeys(keys) },
            paste: { _ in },
            recordAnswer: { kind in await host.record(kind) })
        if reads { io.readRequests = { try await host.read() } }
        io.answerAgy = { request, conversation, target in await host.deliver(request, conversation, target) }
        let store = BlockedCardStore(program: .agy, io: io, clock: ManualClock().clock)
        store.agyConversation = { conversation }
        return store
    }

    @Test(
        "The Agent's own open request gets its card when the screen gives none",
        arguments: [ChatAgentActivity.working, .idle, .blocked])
    func openRequestGetsACard(_ activity: ChatAgentActivity) async {
        let host = RequestHost([Self.open()])
        let store = Self.store(host)
        store.update(activity: activity)
        await store.refresh()

        guard case .card(let card) = store.content else {
            Issue.record("Expected a card while \(activity), got \(store.content)")
            return
        }
        #expect(card.takesRequest)
        #expect(card.dialog.kind == .agyCommand)
        #expect(card.dialog.subject.command == "npm test")
        #expect(store.replacesComposer)
    }

    @Test("A screen card is never replaced or doubled by the request")
    func screenCardWins() async throws {
        let host = RequestHost([Self.open(target: "sleep 40; echo probe-done")])
        let screen = try ScreenFixture.screen("agy-30-perm-run-command-default-120x40")
        let store = Self.store(host, screen: screen)
        let pending = ChatPendingRequest(
            entryID: ChatEntryID("agy:1"), callID: "call-1", kind: .command, toolName: "run_command",
            summary: "sleep 40; echo probe-done")
        store.update(transcript: ChatTranscript(entries: [], pendingRequests: [pending]))
        store.update(activity: .blocked)
        await store.refresh()

        guard case .card(let card) = store.content else {
            Issue.record("Expected a card, got \(store.content)")
            return
        }
        #expect(!card.takesRequest)
        #expect(await host.reads == 0)
    }

    @Test("Another conversation's request, or none known, is not this Agent's card")
    func onlyTheConversationsOwnRequestShows() async {
        let host = RequestHost([Self.open(cascade: "member-1")])
        let store = Self.store(host)
        store.update(activity: .working)
        await store.refresh()
        #expect(store.content == .none)
        #expect(await host.reads == 1)

        let unknown = Self.store(host, conversation: nil)
        unknown.update(activity: .working)
        await unknown.refresh()
        #expect(unknown.content == .none)

        await host.set([Self.open(cascade: "member-1"), Self.open(cascade: "root", step: 7)])
        await store.refresh()
        guard case .card(let card) = store.content else {
            Issue.record("Expected a card, got \(store.content)")
            return
        }
        #expect(card.requestName == "root.7.m")
    }

    @Test("A Host that lists no requests, or a request cut short, gives no card")
    func nothingToShow() async {
        let host = RequestHost([Self.open(isCut: true)])
        let store = Self.store(host)
        store.update(activity: .working)
        await store.refresh()
        #expect(store.content == .none)

        let silent = RequestHost([Self.open()])
        let without = Self.store(silent, reads: false)
        without.update(activity: .working)
        await without.refresh()
        #expect(without.content == .none)
        #expect(await silent.reads == 0)
    }

    @Test("Yes sends through the sender with the conversation, never the keys, and the card does not return")
    func yesSendsThroughTheSender() async {
        let host = RequestHost([Self.open()], keepsDelivered: true)
        let store = Self.store(host)
        store.update(activity: .working)
        await store.refresh()
        guard case .card(let card) = store.content else {
            Issue.record("Expected a card, got \(store.content)")
            return
        }
        let screenReads = await host.screenReads

        await store.perform(.choose(ordinal: 1), shownCard: card)

        #expect(
            await host.delivered
                == [
                    .init(
                        request: .command("npm test", allow: true), conversation: "root",
                        target: AgyAnswer.Target(cascade: "root", trajectory: "traj", step: 3, mark: "m"))
                ])
        #expect(await host.keys.isEmpty)
        #expect(await host.screenReads == screenReads)
        #expect(await host.recorded == [.answer])
        #expect(store.content == .none)
        #expect(store.progress == .ready)

        await store.refresh()
        #expect(store.content == .none)
        await host.set([])
        await store.refresh()
        await host.set([Self.open()])
        await store.refresh()
        #expect(store.content != .none)
    }

    @Test("No, and Stop on a permission, decline it and hand the turn back")
    func declineAndStop() async {
        for action in [DialogAction.choose(ordinal: 2), .dismiss] {
            let host = RequestHost([Self.open()])
            let store = Self.store(host)
            store.update(activity: .blocked)
            await store.refresh()
            guard case .card(let card) = store.content else {
                Issue.record("Expected a card, got \(store.content)")
                return
            }

            await store.perform(action, shownCard: card)

            #expect(
                await host.delivered
                    == [
                        .init(
                            request: .command("npm test", allow: false), conversation: "root",
                            target: AgyAnswer.Target(cascade: "root", trajectory: "traj", step: 3, mark: "m"))
                    ])
            #expect(await host.keys.isEmpty)
            #expect(await host.recorded == [.decline])
            #expect(store.content == .none)
            #expect(store.composerFocusRequest == 1)
        }
    }

    @Test("A question card sends its pick, and a several-question form sends all its answers")
    func questionsAreAnsweredThroughTheSender() async {
        let single = RequestHost([Self.open(kind: "question", action: "", target: "Which fruit?", tool: "ask_question", questions: [Self.fruit()])])
        let store = Self.store(single)
        store.update(activity: .working)
        await store.refresh()
        guard case .card(let card) = store.content else {
            Issue.record("Expected a card, got \(store.content)")
            return
        }
        #expect(card.dialog.kind == .agyQuestion)
        await store.perform(.choose(ordinal: 2), shownCard: card)
        #expect(
            await single.delivered
                == [
                    .init(
                        request: .questions([AgyAnswer.Question(text: "Which fruit?", selected: [1])]),
                        conversation: "root",
                        target: AgyAnswer.Target(cascade: "root", trajectory: "traj", step: 3, mark: "m"))
                ])
        #expect(await single.keys.isEmpty)
        #expect(store.content == .none)

        let several = RequestHost([
            Self.open(
                kind: "question", action: "", target: "Which fruit?\nWhich size?", tool: "ask_question",
                questions: [Self.fruit(), Self.fruit("Which size?", options: ["small", "large"])])
        ])
        let form = Self.store(several)
        form.update(activity: .working)
        await form.refresh()
        guard case .card(let formCard) = form.content else {
            Issue.record("Expected a card, got \(form.content)")
            return
        }
        await form.submit([.option(0), .option(1)], shownCard: formCard)
        #expect(
            await several.delivered
                == [
                    .init(
                        request: .questions([
                            AgyAnswer.Question(text: "Which fruit?", selected: [0]),
                            AgyAnswer.Question(text: "Which size?", selected: [1]),
                        ]), conversation: "root",
                        target: AgyAnswer.Target(cascade: "root", trajectory: "traj", step: 3, mark: "m"))
                ])
        #expect(await several.keys.isEmpty)
        #expect(form.content == .none)
    }

    @Test("A request that has gone is not answered, and no key stands in for it")
    func aGoneRequestIsNotAnswered() async {
        let host = RequestHost([Self.open()], outcome: .absent)
        let store = Self.store(host)
        store.update(activity: .working)
        await store.refresh()
        guard case .card(let card) = store.content else {
            Issue.record("Expected a card, got \(store.content)")
            return
        }
        await host.set([])

        await store.perform(.choose(ordinal: 1), shownCard: card)

        #expect(await host.keys.isEmpty)
        #expect(store.notice == BlockedCardStore.closedMessage)
        #expect(store.progress == .ready)
        await store.refresh()
        #expect(store.content == .none)

        let goneFormHost = RequestHost(
            [
                Self.open(
                    kind: "question", action: "", target: "Which fruit?\nWhich size?", tool: "ask_question",
                    questions: [Self.fruit(), Self.fruit("Which size?", options: ["small", "large"])])
            ], outcome: .absent)
        let goneForm = Self.store(goneFormHost)
        goneForm.update(activity: .working)
        await goneForm.refresh()
        guard case .card(let goneFormCard) = goneForm.content else {
            Issue.record("Expected a form card, got \(goneForm.content)")
            return
        }
        await goneFormHost.set([])
        await goneForm.submit([.option(0), .option(1)], shownCard: goneFormCard)
        #expect(goneForm.notice == BlockedCardStore.closedMessage)
        #expect(goneForm.closedPromptNotice == BlockedCardStore.closedMessage)
    }

    @Test("Stop on a question has no answer from here and says so")
    func stopOnAQuestionSaysSo() async {
        let host = RequestHost([
            Self.open(kind: "question", action: "", target: "Which fruit?", tool: "ask_question", questions: [Self.fruit()])
        ])
        let store = Self.store(host)
        store.update(activity: .working)
        await store.refresh()
        guard case .card(let card) = store.content else {
            Issue.record("Expected a card, got \(store.content)")
            return
        }

        await store.perform(.dismiss, shownCard: card)

        #expect(await host.delivered.isEmpty)
        #expect(await host.keys.isEmpty)
        #expect(store.notice == BlockedCardStore.cannotSendMessage)
        #expect(store.content != .none)
    }

    @Test("A failed read keeps the card, and a list with no request takes it away")
    func failuresKeepAndAnEmptyListClears() async {
        let host = RequestHost([Self.open()])
        let store = Self.store(host)
        store.update(activity: .working)
        await store.refresh()
        #expect(store.content != .none)

        await host.failReads()
        await store.refresh()
        #expect(store.content != .none)

        await host.heal()
        await host.set([])
        await store.refresh()
        #expect(store.content == .none)
    }

    @Test("A command or file request with hidden characters shows escaped text and delivers raw text with its target")
    func hiddenCharactersShowEscapedAndDeliverRaw() async {
        let rawCommand = "echo \u{202E}safe\u{200B}"
        let host = RequestHost([Self.open(step: 5, target: rawCommand)])
        let store = Self.store(host)
        store.update(activity: .working)
        await store.refresh()
        guard case .card(let card) = store.content else {
            Issue.record("Expected a card, got \(store.content)")
            return
        }
        #expect(card.dialog.subject.command == "echo \\u{202E}safe\\u{200B}")
        #expect(card.dialog.body == ["echo \\u{202E}safe\\u{200B}"])
        #expect(card.request?.summary == "echo \\u{202E}safe\\u{200B}")

        await store.perform(.choose(ordinal: 1), shownCard: card)

        #expect(
            await host.delivered
                == [
                    .init(
                        request: .command(rawCommand, allow: true), conversation: "root",
                        target: AgyAnswer.Target(cascade: "root", trajectory: "traj", step: 5, mark: "m"))
                ])
    }
}

private actor RequestHost {
    struct Delivery: Equatable {
        var request: AgyAnswer.Request
        var conversation: String?
        var target: AgyAnswer.Target?
    }

    private var waiting: [AgentRequest.Open]
    private let keepsDelivered: Bool
    private let outcome: AgyAnswer.Outcome
    private var failing = false
    private(set) var reads = 0
    private(set) var screenReads = 0
    private(set) var keys: [[String]] = []
    private(set) var delivered: [Delivery] = []
    private(set) var recorded: [BlockedAnswerKind] = []

    init(_ waiting: [AgentRequest.Open], keepsDelivered: Bool = false, outcome: AgyAnswer.Outcome = .delivered) {
        self.waiting = waiting
        self.keepsDelivered = keepsDelivered
        self.outcome = outcome
    }

    func set(_ waiting: [AgentRequest.Open]) { self.waiting = waiting }
    func failReads() { failing = true }
    func heal() { failing = false }
    func noteScreenRead() { screenReads += 1 }
    func noteKeys(_ keys: [String]) { self.keys.append(keys) }
    func record(_ kind: BlockedAnswerKind) { recorded.append(kind) }

    func read() throws -> [AgentRequest.Open] {
        reads += 1
        if failing { throw TransportError.cancelled }
        return waiting
    }

    func deliver(
        _ request: AgyAnswer.Request, _ conversation: String?, _ target: AgyAnswer.Target?
    ) -> AgyAnswer.Outcome {
        delivered.append(Delivery(request: request, conversation: conversation, target: target))
        if outcome == .delivered, !keepsDelivered { waiting = [] }
        return outcome
    }
}
