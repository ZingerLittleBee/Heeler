import Foundation
import Testing

import HeelerCore
import HeelerChatCore
import HeelerDomain
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport

@MainActor
@Suite("Claude question cards built from the request", .timeLimit(.minutes(1)))
struct ClaudeRequestCardStoreTests {
    private static func question(multiSelect: Bool = false, text: String = "Which color do you pick?") -> [String: Any] {
        [
            "question": text, "header": "Pick", "multiSelect": multiSelect,
            "options": [
                ["label": "Red", "description": "Choose Red"], ["label": "Green", "description": "Choose Green"],
                ["label": "Blue", "description": "Choose Blue"],
            ],
        ]
    }

    private static func waiting(
        _ name: String = "10.20", tool: String = "AskUserQuestion", input: [String: Any]? = nil
    ) -> AgentRequest.Open {
        let object: [String: Any] = [
            "hook_event_name": "PermissionRequest", "tool_name": tool,
            "tool_input": input ?? ["questions": [question()]],
        ]
        return AgentRequest.Open(name: name, input: (try? JSONSerialization.data(withJSONObject: object)) ?? Data())
    }

    private static func store(
        _ host: RequestHost, program: ChatProgram = .claude, screen: ANSIScreen? = nil,
        clock: ManualClock = ManualClock()
    ) -> BlockedCardStore {
        var io = BlockedScreenIO(
            readScreen: {
                await host.noteScreenRead()
                if let screen { return screen }
                throw TransportError.cancelled
            },
            sendKeys: { keys in await host.noteKeys(keys) },
            paste: { _ in })
        io.readRequests = { try await host.read() }
        io.prepareClaudeAnswer = { choice, request in
            guard let found = ClaudeAnswer.decision(choice, for: request, among: await host.current) else { return nil }
            return { await host.deliver(found.name, choice) }
        }
        return BlockedCardStore(program: program, io: io, clock: clock.clock)
    }

    @Test(
        "An open request gets its card whatever herdr reports",
        arguments: [ChatAgentActivity.working, .idle])
    func openRequestGetsACard(_ activity: ChatAgentActivity) async {
        let host = RequestHost([Self.waiting()])
        let store = Self.store(host)
        store.update(activity: activity)
        await store.refresh()

        guard case .card(let card) = store.content else {
            Issue.record("Expected a card while \(activity), got \(store.content)")
            return
        }
        #expect(card.takesRequest)
        #expect(card.dialog.kind == .claudeQuestion)
        #expect(card.dialog.subject.question == "Which color do you pick?")
        #expect(store.replacesComposer)
        #expect(await host.screenReads == (activity == .idle ? 1 : 0))
    }

    @Test("A multi-select question gets its card and its answer reaches the hook")
    func multiSelectIsAnsweredThroughTheHook() async throws {
        let waiting = Self.waiting(input: ["questions": [Self.question(multiSelect: true)]])
        let host = RequestHost([waiting])
        let store = Self.store(host)
        store.update(activity: .idle)
        await store.refresh()
        guard case .card(let card) = store.content else {
            Issue.record("Expected a card, got \(store.content)")
            return
        }
        #expect(card.dialog.isMultiSelect)

        await store.perform(.submitSelection([1, 3]), shownCard: card)

        #expect(await host.delivered == [.init(name: "10.20", choice: .answers(["Red, Blue"]))])
        #expect(await host.keys.isEmpty)
        #expect(store.content == .none)
        #expect(store.progress == .ready)
    }

    @Test("Answering a request card never sends keys when the request has gone")
    func aGoneRequestIsNotAnswered() async {
        let host = RequestHost([Self.waiting()])
        let store = Self.store(host)
        store.update(activity: .working)
        await store.refresh()
        guard case .card(let card) = store.content else {
            Issue.record("Expected a card, got \(store.content)")
            return
        }
        await host.set([])

        await store.perform(.choose(ordinal: 1), shownCard: card)

        #expect(await host.delivered.isEmpty)
        #expect(await host.keys.isEmpty)
        #expect(await host.screenReads == 0)
        #expect(store.notice == BlockedCardStore.closedMessage)
        #expect(store.progress == .ready)

        await store.refresh()
        #expect(store.content == .none)
        #expect(store.closedPromptNotice == BlockedCardStore.closedMessage)
    }

    @Test("A request that is gone, or whose hook died, shows no card")
    func staleRequestShowsNoCard() async {
        let host = RequestHost([])
        let store = Self.store(host)
        store.update(activity: .working)
        await store.refresh()
        #expect(store.content == .none)

        await host.set([Self.waiting()])
        await store.refresh()
        #expect(store.content != .none)

        await host.set([])
        await store.refresh()
        #expect(store.content == .none)
    }

    @Test("The same request keeps one card, and typed text survives refreshes")
    func theCardStaysTheSame() async {
        let host = RequestHost([Self.waiting()])
        let store = Self.store(host)
        store.unsentAnswers = UnsentTextStore(file: nil).text(of: ConsoleAgent.ID(hostID: UUID(), paneID: "w1:p1"))
        store.update(activity: .working)
        await store.refresh()
        guard case .card(let card) = store.content else {
            Issue.record("Expected a card, got \(store.content)")
            return
        }
        store.keepTypedAnswer("my own answer", field: 0, on: card)
        let generation = store.dialogGeneration
        await store.refresh()
        await store.refresh()

        #expect(store.dialogGeneration == generation)
        #expect(store.typedAnswer(field: 0, on: card) == "my own answer")
        #expect(await host.reads == 3)
    }

    @Test("A request that sorts first does not replace the card the user is working on")
    func heldCardIsKept() async {
        let host = RequestHost([Self.waiting("10.20")])
        let store = Self.store(host)
        store.update(activity: .working)
        await store.refresh()
        let generation = store.dialogGeneration
        let other = Self.waiting("9.9", tool: "Bash", input: ["command": "ls"])
        await host.set([other, Self.waiting("10.20")])
        await store.refresh()

        guard case .card(let card) = store.content else {
            Issue.record("Expected a card, got \(store.content)")
            return
        }
        #expect(card.requestName == "10.20")
        #expect(store.dialogGeneration == generation)
    }

    @Test("A new request frees the controls an unconfirmed answer disabled")
    func newRequestResetsUnconfirmed() async {
        let host = RequestHost([Self.waiting()], outcome: .unknown)
        let store = Self.store(host)
        store.update(activity: .working)
        await store.refresh()
        guard case .card(let card) = store.content else {
            Issue.record("Expected a card, got \(store.content)")
            return
        }
        await store.perform(.choose(ordinal: 1), shownCard: card)
        #expect(store.progress == .unconfirmed)

        await host.set([Self.waiting("11.30", input: ["questions": [Self.question(text: "Which size?")]])])
        await store.refresh()

        #expect(store.progress == .ready)
        guard case .card(let next) = store.content else {
            Issue.record("Expected a card, got \(store.content)")
            return
        }
        #expect(next.requestName == "11.30")
    }

    @Test("A Blocked Agent with no screen card reads requests no faster than the request interval")
    func blockedReadsRequestsAtTheRequestInterval() async {
        let host = RequestHost([])
        let clock = ManualClock()
        let store = Self.store(host, clock: clock)
        store.update(activity: .blocked)
        await store.refresh()
        await store.refresh()
        #expect(await host.reads == 1)

        clock.advance(.seconds(4))
        await store.refresh()
        #expect(await host.reads == 2)
    }

    @Test("A held Claude request card is watched at the screen's pace")
    func heldClaudeCardKeepsTheWatchInterval() async {
        let host = RequestHost([Self.waiting()])
        let store = Self.store(host)
        store.update(activity: .working)
        await store.refresh()
        #expect(store.content != .none)

        #expect(store.currentWatchInterval == BlockedCardStore.Timing().watchInterval)
    }

    @Test("A read that returns after the Agent has ended shows no card")
    func readAfterEndShowsNothing() async {
        let gate = Gate()
        let host = RequestHost([Self.waiting()], gate: gate)
        let store = Self.store(host)
        store.update(activity: .working)
        let refreshing = Task { await store.refresh() }
        for _ in 0..<100_000 where await host.reads < 1 { await Task.yield() }

        store.end()
        await gate.release()
        await refreshing.value

        #expect(store.content == .none)
    }

    @Test("Two identical requests stay answerable: the answer goes to the one the card shows")
    func duplicateRequestsAreAnsweredByName() async {
        let bash = ["command": "touch 'a b'"]
        let host = RequestHost([Self.waiting("1.1", tool: "Bash", input: bash), Self.waiting("1.2", tool: "Bash", input: bash)])
        let store = Self.store(host)
        store.update(activity: .working)
        await store.refresh()
        guard case .card(let card) = store.content else {
            Issue.record("Expected a card, got \(store.content)")
            return
        }
        await store.perform(.choose(ordinal: 1), shownCard: card)

        #expect(await host.delivered == [.init(name: "1.1", choice: .allow)])
    }

    @Test("An answer the hook cannot take says nothing was sent")
    func unsendableAnswerSaysSo() async {
        let host = RequestHost([Self.waiting()])
        let store = Self.store(host)
        store.update(activity: .working)
        await store.refresh()
        guard case .card(let card) = store.content else {
            Issue.record("Expected a card, got \(store.content)")
            return
        }
        await store.perform(.respond(ordinal: 4, text: "   "), shownCard: card)

        #expect(store.notice == BlockedCardStore.cannotSendMessage)
        #expect(await host.delivered.isEmpty)
        #expect(await host.keys.isEmpty)
    }

    @Test("The card survives the Agent's status and transcript changes")
    func cardSurvivesStatusChanges() async {
        let host = RequestHost([Self.waiting()])
        let store = Self.store(host)
        store.update(activity: .working)
        await store.refresh()
        let generation = store.dialogGeneration

        store.update(activity: .idle)
        store.update(transcript: ChatTranscript(entries: [], pendingRequests: []))
        store.update(awaitingSession: false)
        store.update(activity: .working)

        #expect(store.content != .none)
        #expect(store.dialogGeneration == generation)
    }

    @Test("A screen card is never replaced or doubled by the request")
    func screenCardWins() async throws {
        let host = RequestHost([Self.waiting()])
        let screen = try ScreenFixture.screen("claude-51-ask-multiselect-checked")
        let store = Self.store(host, screen: screen)
        store.update(activity: .blocked)
        await store.refresh()

        guard case .card(let card) = store.content else {
            Issue.record("Expected a card, got \(store.content)")
            return
        }
        #expect(!card.takesRequest)
        #expect(await host.reads == 0)
    }

    @Test("When the screen gives no card, a Blocked Agent gets the request's")
    func blockedWithUnreadableScreenUsesTheRequest() async {
        let host = RequestHost([Self.waiting()])
        let store = Self.store(host)
        store.update(activity: .blocked)
        await store.refresh()

        guard case .card(let card) = store.content else {
            Issue.record("Expected a card, got \(store.content)")
            return
        }
        #expect(card.takesRequest)
    }

    @Test("A failed read keeps the card, and other programs are never asked")
    func failuresAndOtherPrograms() async {
        let host = RequestHost([Self.waiting()])
        let store = Self.store(host)
        store.update(activity: .working)
        await store.refresh()
        await host.failReads()
        await store.refresh()
        #expect(store.content != .none)

        let otherHost = RequestHost([Self.waiting()])
        let other = Self.store(otherHost, program: .grok)
        other.update(activity: .working)
        await other.refresh()
        #expect(other.content == .none)
        #expect(await otherHost.reads == 0)
    }

    @Test("An Agent with no status, or a hook that lists nothing, is left alone")
    func unknownActivityIsNotRead() async {
        let host = RequestHost([Self.waiting()])
        let store = Self.store(host)
        await store.refresh()
        #expect(store.content == .none)
        #expect(await host.reads == 0)
    }

    @Test("A delivered answer is not shown again while its request lingers")
    func deliveredRequestStaysHidden() async {
        let host = RequestHost([Self.waiting()], keepsDelivered: true)
        let store = Self.store(host)
        store.update(activity: .working)
        await store.refresh()
        guard case .card(let card) = store.content else {
            Issue.record("Expected a card, got \(store.content)")
            return
        }
        await store.perform(.choose(ordinal: 2), shownCard: card)
        #expect(await host.delivered == [.init(name: "10.20", choice: .answers(["Green"]))])

        await store.refresh()
        #expect(store.content == .none)
    }

    @Test("A multi-question form is answered through the hook in one go")
    func formIsAnsweredThroughTheHook() async {
        let questions = [Self.question(), Self.question(text: "Which size?")]
        let host = RequestHost([Self.waiting(input: ["questions": questions])])
        let store = Self.store(host)
        store.update(activity: .working)
        await store.refresh()

        await store.submit([.option(0), .text(" XL ")])

        #expect(await host.delivered == [.init(name: "10.20", choice: .answers(["Red", "XL"]))])
        #expect(await host.keys.isEmpty)
        #expect(store.content == .none)
    }

    @Test("A Bash permission is allowed or stopped through the hook")
    func bashPermission() async {
        let bash = Self.waiting(tool: "Bash", input: ["command": "touch 'a b'"])
        for (action, expected) in [(DialogAction.choose(ordinal: 1), ClaudeAnswer.Choice.allow), (.dismiss, .deny)] {
            let host = RequestHost([bash])
            let store = Self.store(host)
            store.update(activity: .working)
            await store.refresh()
            guard case .card(let card) = store.content else {
                Issue.record("Expected a card, got \(store.content)")
                return
            }
            await store.perform(action, shownCard: card)
            #expect(await host.delivered == [.init(name: "10.20", choice: expected)])
            #expect(await host.keys.isEmpty)
        }
    }

    @Test("A note can decline a Bash permission but not allow it")
    func noteOnBashPermission() async {
        let bash = Self.waiting(tool: "Bash", input: ["command": "touch 'a b'"])
        let host = RequestHost([bash])
        let store = Self.store(host)
        store.update(activity: .working)
        await store.refresh()
        guard case .card(let card) = store.content else {
            Issue.record("Expected a card, got \(store.content)")
            return
        }
        await store.perform(.amend(ordinal: 1, note: "use a safer command"), shownCard: card)
        #expect(store.notice == BlockedCardStore.cannotSendMessage)
        #expect(await host.delivered.isEmpty)

        await store.perform(.amend(ordinal: 2, note: "use a safer command"), shownCard: card)
        #expect(await host.delivered == [.init(name: "10.20", choice: .denyWithNote("use a safer command"))])
        #expect(await host.keys.isEmpty)
    }

    @Test("Moving the focus of a request card sends nothing")
    func focusSendsNothing() async {
        let host = RequestHost([Self.waiting()])
        let store = Self.store(host)
        store.update(activity: .working)
        await store.refresh()
        guard case .card(let card) = store.content else {
            Issue.record("Expected a card, got \(store.content)")
            return
        }
        await store.perform(.focus(ordinal: 4), shownCard: card)

        #expect(await host.keys.isEmpty)
        #expect(await host.delivered.isEmpty)
        #expect(store.content == .card(card))
    }
}

private actor RequestHost {
    struct Delivery: Equatable {
        var name: String
        var choice: ClaudeAnswer.Choice
    }

    private var waiting: [AgentRequest.Open]
    private let keepsDelivered: Bool
    private let outcome: ClaudeAnswer.Outcome
    private let gate: Gate?
    private var failing = false
    private(set) var reads = 0
    private(set) var screenReads = 0
    private(set) var keys: [[String]] = []
    private(set) var delivered: [Delivery] = []

    init(
        _ waiting: [AgentRequest.Open], keepsDelivered: Bool = false, outcome: ClaudeAnswer.Outcome = .delivered,
        gate: Gate? = nil
    ) {
        self.waiting = waiting
        self.keepsDelivered = keepsDelivered
        self.outcome = outcome
        self.gate = gate
    }

    var current: [AgentRequest.Open] { waiting }

    func set(_ waiting: [AgentRequest.Open]) { self.waiting = waiting }
    func failReads() { failing = true }
    func noteScreenRead() { screenReads += 1 }
    func noteKeys(_ keys: [String]) { self.keys.append(keys) }

    func read() async throws -> [AgentRequest.Open] {
        reads += 1
        if failing { throw TransportError.cancelled }
        let result = waiting
        if let gate { await gate.wait() }
        return result
    }

    func deliver(_ name: String, _ choice: ClaudeAnswer.Choice) -> ClaudeAnswer.Outcome {
        delivered.append(Delivery(name: name, choice: choice))
        if outcome == .delivered, !keepsDelivered { waiting.removeAll { $0.name == name } }
        return outcome
    }
}

private actor Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        isOpen = true
        for waiter in waiters { waiter.resume() }
        waiters = []
    }
}
