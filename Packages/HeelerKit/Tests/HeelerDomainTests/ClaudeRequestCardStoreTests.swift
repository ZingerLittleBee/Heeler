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
        _ name: String = "10.20", tool: String = "AskUserQuestion", input: [String: Any]? = nil,
        agentID: String? = nil
    ) -> AgentRequest.Open {
        var object: [String: Any] = [
            "hook_event_name": "PermissionRequest", "tool_name": tool,
            "tool_input": input ?? ["questions": [question()]],
        ]
        if let agentID { object["agent_id"] = agentID }
        return AgentRequest.Open(name: name, input: (try? JSONSerialization.data(withJSONObject: object)) ?? Data())
    }

    private static func store(
        _ host: RequestHost, program: ChatProgram = .claude, screen: ANSIScreen? = nil,
        clock: ManualClock = ManualClock(), parkedClock: Bool = false
    ) -> BlockedCardStore {
        var io = BlockedScreenIO(
            readScreen: {
                await host.noteScreenRead()
                if let dynamic = await host.currentScreen { return dynamic }
                if let screen { return screen }
                throw TransportError.cancelled
            },
            sendKeys: { keys in await host.noteKeys(keys) },
            paste: { _ in })
        io.readRequests = { try await host.read() }
        io.prepareClaudeAnswer = { choice, request in
            if await host.preparesFail { throw TransportError.cancelled }
            guard let found = ClaudeAnswer.decision(choice, for: request, among: await host.current) else { return nil }
            return { await host.deliver(found.name, choice) }
        }
        let cardClock =
            parkedClock
            ? BlockedCardClock(now: clock.clock.now, sleep: clock.parkedSleep)
            : clock.clock
        return BlockedCardStore(program: program, io: io, clock: cardClock)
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

    @Test("Approving a Bash screen card with keys keeps its lingering request hidden while Working")
    func keysApprovalSuppressesLingeringBashRequest() async throws {
        let bashScreen = try ScreenFixture.screen("claude-03-bash-touch-permission")
        let bashRequest = Self.waiting("10.20", tool: "Bash", input: ["command": "touch heeler-probe.txt"])
        let host = RequestHost([bashRequest], screen: bashScreen, clearScreenOnKeys: true)
        let store = Self.store(host)
        store.update(activity: .blocked)
        await store.refresh()

        guard case .card(let card) = store.content else {
            Issue.record("Expected a screen card, got \(store.content)")
            return
        }
        #expect(!card.takesRequest)
        let alwaysAllow = try #require(card.dialog.options.first { $0.role == .approvePersistent })

        await store.perform(.choose(ordinal: alwaysAllow.ordinal), shownCard: card)

        #expect(await !host.keys.isEmpty)
        #expect(await host.delivered.isEmpty)
        #expect(store.content == .none)

        await store.refresh()
        #expect(store.content == .none)

        store.update(activity: .working)
        await store.refresh()
        #expect(store.content == .none)

        let nextRequest = Self.waiting("10.21", tool: "AskUserQuestion")
        await host.set([bashRequest, nextRequest])
        await store.refresh()

        guard case .card(let nextCard) = store.content else {
            Issue.record("Expected next card, got \(store.content)")
            return
        }
        #expect(nextCard.requestName == "10.21")
    }

    @Test("Approving in the terminal keeps a lingering Bash request hidden")
    func terminalApprovalSuppressesLingeringBashRequest() async throws {
        let bashScreen = try ScreenFixture.screen("claude-03-bash-touch-permission")
        let bashRequest = Self.waiting("10.20", tool: "Bash", input: ["command": "touch heeler-probe.txt"])

        do {
            let host = RequestHost([bashRequest], screen: bashScreen)
            let store = Self.store(host)
            store.update(activity: .blocked)
            await store.refresh()
            #expect(store.content != .none)

            await host.setScreen(ANSIScreen(rows: []))
            await store.refresh()
            #expect(store.content == .none)

            store.update(activity: .working)
            await store.refresh()
            #expect(store.content == .none)
        }

        do {
            let host = RequestHost([bashRequest], screen: bashScreen)
            let store = Self.store(host)
            store.update(activity: .blocked)
            await store.refresh()
            #expect(store.content != .none)

            store.update(activity: .working)
            await store.refresh()
            #expect(store.content == .none)
        }

        do {
            let host = RequestHost([bashRequest])
            let clock = ManualClock()
            let store = Self.store(host, clock: clock, parkedClock: true)
            defer { store.hide() }
            store.show()
            store.update(activity: .blocked)
            store.update(activity: .working)
            await store.refresh()
            #expect(store.content == .none)

            await host.set([Self.waiting("10.21", tool: "Bash", input: ["command": "echo next"])])
            await store.refresh()
            guard case .card(let nextCard) = store.content else {
                Issue.record("Expected next Bash card, got \(store.content)")
                return
            }
            #expect(nextCard.requestName == "10.21")
        }
    }

    @Test("A full screen card replaces a slim request card once the Agent is Blocked")
    func screenCardReplacesHeldRequestCardOnBlocked() async throws {
        let bashScreen = try ScreenFixture.screen("claude-03-bash-touch-permission")
        let bashRequest = Self.waiting("10.20", tool: "Bash", input: ["command": "touch heeler-probe.txt"])
        let host = RequestHost([bashRequest])
        let store = Self.store(host)
        store.update(activity: .working)
        await store.refresh()

        guard case .card(let slim) = store.content else {
            Issue.record("Expected slim request card, got \(store.content)")
            return
        }
        #expect(slim.takesRequest)
        #expect(!slim.dialog.options.contains { $0.role == .approvePersistent })

        await host.setScreen(bashScreen)
        store.update(activity: .blocked)
        await store.refresh()

        guard case .card(let full) = store.content else {
            Issue.record("Expected upgraded screen card, got \(store.content)")
            return
        }
        #expect(!full.takesRequest)
        #expect(full.dialog.options.contains { $0.role == .approvePersistent })
        let readsBefore = await host.reads
        await store.refresh()
        #expect(await host.reads == readsBefore)
    }

    @Test("An unreadable Blocked screen keeps a held request card")
    func unreadableBlockedScreenKeepsRequestCard() async {
        let host = RequestHost([Self.waiting("10.20")], screen: ANSIScreen(rows: []))
        let store = Self.store(host)
        store.update(activity: .working)
        await store.refresh()

        guard case .card(let initial) = store.content else {
            Issue.record("Expected request card, got \(store.content)")
            return
        }
        #expect(initial.takesRequest)

        store.update(activity: .blocked)
        await store.refresh()

        guard case .card(let kept) = store.content else {
            Issue.record("Expected request card to stay, got \(store.content)")
            return
        }
        #expect(kept.takesRequest)
        #expect(kept.requestName == "10.20")
    }

    @Test("Entering Blocked wakes a watcher sleeping on the request interval")
    func enteringBlockedWakesSleepingWatcher() async throws {
        let bashScreen = try ScreenFixture.screen("claude-03-bash-touch-permission")
        let host = RequestHost([])
        let clock = ManualClock()
        let store = Self.store(host, clock: clock, parkedClock: true)
        defer { store.hide() }

        store.update(activity: .working)
        store.show()
        #expect(await clock.parks(for: .seconds(3)))
        #expect(await host.screenReads == 0)

        await host.setScreen(bashScreen)
        store.update(activity: .blocked)

        var budget = PollBudget(.seconds(2))
        while budget.hasTimeLeft {
            if case .card(let card) = store.content, !card.takesRequest { break }
            try? await budget.nextPoll()
        }

        guard case .card(let card) = store.content else {
            Issue.record("Expected screen card without waiting out the 3s request sleep, got \(store.content)")
            return
        }
        #expect(!card.takesRequest)
        #expect(await host.screenReads >= 1)
    }

    private static func claudeTranscript(lines: [String], activity: ChatAgentActivity = .working) -> ChatTranscript {
        var reducer = ClaudeTranscriptReducer()
        var offset: UInt64 = 0
        var chatLines: [ChatLine] = []
        for raw in lines {
            let data = Data(raw.utf8)
            chatLines.append(ChatLine(offset: offset, length: data.count, data: data))
            offset += UInt64(data.count + 1)
        }
        reducer.append(chatLines)
        return reducer.transcript(ChatProjectionContext(activity: activity))
    }

    @Test("A cold-started store suppresses a Bash request whose call has started in the transcript")
    func startedCallSuppressesRequestOnColdStart() async {
        let command = "touch waited.txt && sleep 45"
        let transcript = Self.claudeTranscript(lines: [
            #"{"parentUuid":null,"isSidechain":false,"type":"user","uuid":"u1","message":{"role":"user","content":"run it"}}"#,
            #"{"parentUuid":"u1","isSidechain":false,"type":"assistant","uuid":"a1","message":{"id":"m1","role":"assistant","content":[{"type":"tool_use","id":"toolu_bash_1","name":"Bash","input":{"command":"touch waited.txt && sleep 45","description":"Create a file and wait"}}]}}"#,
            #"{"type":"call-started","sessionId":"s1","timestamp":"2026-12-27T14:25:30.881Z","toolUseId":"toolu_bash_1","name":"Bash","input":{"command":"touch waited.txt && sleep 45"}}"#,
        ])
        #expect(transcript.diagnostics.unknownRecordTypes.isEmpty)
        #expect(transcript.pendingRequests.count == 1)
        #expect(transcript.pendingRequests.first?.isStarted == true)

        let host = RequestHost([Self.waiting("10.20", tool: "Bash", input: ["command": command])])
        let store = Self.store(host)
        store.update(activity: .working)
        store.update(transcript: transcript)
        await store.refresh()

        #expect(store.content == .none)
        #expect(!store.replacesComposer)
    }

    @Test("A late call-started transcript row clears an already displayed request card")
    func lateStartedCallClearsShownRequestCard() async {
        let command = "touch waited.txt && sleep 45"
        let beforeApproval = Self.claudeTranscript(lines: [
            #"{"parentUuid":null,"isSidechain":false,"type":"user","uuid":"u1","message":{"role":"user","content":"run it"}}"#,
            #"{"parentUuid":"u1","isSidechain":false,"type":"assistant","uuid":"a1","message":{"id":"m1","role":"assistant","content":[{"type":"tool_use","id":"toolu_bash_1","name":"Bash","input":{"command":"touch waited.txt && sleep 45"}}]}}"#,
        ])
        let afterApproval = Self.claudeTranscript(lines: [
            #"{"parentUuid":null,"isSidechain":false,"type":"user","uuid":"u1","message":{"role":"user","content":"run it"}}"#,
            #"{"parentUuid":"u1","isSidechain":false,"type":"assistant","uuid":"a1","message":{"id":"m1","role":"assistant","content":[{"type":"tool_use","id":"toolu_bash_1","name":"Bash","input":{"command":"touch waited.txt && sleep 45"}}]}}"#,
            #"{"type":"call-started","sessionId":"s1","toolUseId":"toolu_bash_1","name":"Bash","input":{"command":"touch waited.txt && sleep 45"}}"#,
        ])

        let host = RequestHost([Self.waiting("10.20", tool: "Bash", input: ["command": command])])
        let store = Self.store(host)
        store.update(activity: .working)
        store.update(transcript: beforeApproval)
        await store.refresh()

        guard case .card(let card) = store.content else {
            Issue.record("Expected request card before call-started, got \(store.content)")
            return
        }
        #expect(card.takesRequest)

        store.update(transcript: afterApproval)
        #expect(store.content == .none)
        #expect(!store.replacesComposer)

        await store.refresh()
        #expect(store.content == .none)
    }

    @Test("Resuming after suspend suppresses a request whose call started while disconnected")
    func startedCallSuppressesRequestAfterSuspendAndResume() async {
        let command = "touch waited.txt && sleep 45"
        let startedTranscript = Self.claudeTranscript(lines: [
            #"{"parentUuid":null,"isSidechain":false,"type":"user","uuid":"u1","message":{"role":"user","content":"run it"}}"#,
            #"{"parentUuid":"u1","isSidechain":false,"type":"assistant","uuid":"a1","message":{"id":"m1","role":"assistant","content":[{"type":"tool_use","id":"toolu_bash_1","name":"Bash","input":{"command":"touch waited.txt && sleep 45"}}]}}"#,
            #"{"type":"call-started","sessionId":"s1","toolUseId":"toolu_bash_1","name":"Bash","input":{"command":"touch waited.txt && sleep 45"}}"#,
        ])

        do {
            let host = RequestHost([])
            let store = Self.store(host)
            store.update(activity: .working)
            store.suspend()

            await host.set([Self.waiting("10.20", tool: "Bash", input: ["command": command])])
            store.resume()
            store.update(transcript: startedTranscript)
            await store.refresh()
            #expect(store.content == .none)
        }

        do {
            let host = RequestHost([])
            let store = Self.store(host)
            store.update(activity: .working)
            store.suspend()

            await host.set([Self.waiting("10.20", tool: "Bash", input: ["command": command])])
            store.resume()
            await store.refresh()
            #expect(store.content != .none)

            store.update(transcript: startedTranscript)
            #expect(store.content == .none)
            await store.refresh()
            #expect(store.content == .none)
        }
    }

    @Test("A repeated command in a later turn still shows its request card before call-started")
    func repeatedCommandInLaterTurnShowsRequestCard() async {
        let command = "touch waited.txt && sleep 45"
        let transcript = Self.claudeTranscript(lines: [
            #"{"parentUuid":null,"isSidechain":false,"type":"user","uuid":"u1","message":{"role":"user","content":"run 1"}}"#,
            #"{"parentUuid":"u1","isSidechain":false,"type":"assistant","uuid":"a1","message":{"id":"m1","role":"assistant","content":[{"type":"tool_use","id":"toolu_bash_1","name":"Bash","input":{"command":"touch waited.txt && sleep 45"}}]}}"#,
            #"{"type":"call-started","sessionId":"s1","toolUseId":"toolu_bash_1","name":"Bash","input":{"command":"touch waited.txt && sleep 45"}}"#,
            #"{"parentUuid":"a1","isSidechain":false,"type":"user","uuid":"r1","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_bash_1","content":"ok"}]}}"#,
            #"{"parentUuid":"r1","isSidechain":false,"type":"user","uuid":"u2","message":{"role":"user","content":"run 2"}}"#,
            #"{"parentUuid":"u2","isSidechain":false,"type":"assistant","uuid":"a2","message":{"id":"m2","role":"assistant","content":[{"type":"tool_use","id":"toolu_bash_2","name":"Bash","input":{"command":"touch waited.txt && sleep 45"}}]}}"#,
        ])

        let host = RequestHost([Self.waiting("10.21", tool: "Bash", input: ["command": command])])
        let store = Self.store(host)
        store.update(activity: .working)
        store.update(transcript: transcript)
        await store.refresh()

        guard case .card(let card) = store.content else {
            Issue.record("Expected card for second turn's unstarted Bash command, got \(store.content)")
            return
        }
        #expect(card.requestName == "10.21")
    }

    @Test("Parallel identical Bash calls hide only the started one")
    func parallelIdenticalCommandsKeepUnstartedRequest() async {
        let command = "echo same"
        let transcript = Self.claudeTranscript(lines: [
            #"{"parentUuid":null,"isSidechain":false,"type":"user","uuid":"u1","message":{"role":"user","content":"run two"}}"#,
            #"{"parentUuid":"u1","isSidechain":false,"type":"assistant","uuid":"a1","message":{"id":"m1","role":"assistant","content":[{"type":"tool_use","id":"toolu_1","name":"Bash","input":{"command":"echo same"}},{"type":"tool_use","id":"toolu_2","name":"Bash","input":{"command":"echo same"}}]}}"#,
            #"{"type":"call-started","sessionId":"s1","toolUseId":"toolu_1","name":"Bash","input":{"command":"echo same"}}"#,
        ])

        let host = RequestHost([
            Self.waiting("10.20", tool: "Bash", input: ["command": command]),
            Self.waiting("10.21", tool: "Bash", input: ["command": command]),
        ])
        let store = Self.store(host)
        store.update(activity: .working)
        store.update(transcript: transcript)
        await store.refresh()
        await store.refresh()

        guard case .card(let card) = store.content else {
            Issue.record("Expected unstarted parallel Bash card, got \(store.content)")
            return
        }
        #expect(card.requestName == "10.21")
    }

    @Test("A stale Blocked-to-Working dismissal does not swallow a later Bash request")
    func staleDismissalKeepsLaterBashRequest() async {
        do {
            let host = RequestHost([])
            let store = Self.store(host)
            store.update(activity: .blocked)
            store.update(activity: .working)

            await host.set([Self.waiting("10.900", tool: "Bash", input: ["command": "git push"])])
            await store.refresh()

            guard case .card(let card) = store.content else {
                Issue.record("Expected later Bash card after hidden transition, got \(store.content)")
                return
            }
            #expect(card.requestName == "10.900")
        }

        do {
            let host = RequestHost([])
            let clock = ManualClock()
            let store = Self.store(host, clock: clock, parkedClock: true)
            defer { store.hide() }
            store.show()
            store.update(activity: .blocked)
            store.update(activity: .working)

            clock.advance(.seconds(6))
            await host.set([Self.waiting("10.901", tool: "Bash", input: ["command": "git push"])])
            await store.refresh()

            guard case .card(let card) = store.content else {
                Issue.record("Expected later Bash card after dismissal window expired, got \(store.content)")
                return
            }
            #expect(card.requestName == "10.901")
        }
    }

    @Test("A subagent Bash request survives when the main conversation runs the same command")
    func subagentRequestSurvivesSameCommandRunningInMain() async {
        let command = "sleep 5"
        let transcript = Self.claudeTranscript(lines: [
            #"{"parentUuid":null,"isSidechain":false,"type":"user","uuid":"u1","message":{"role":"user","content":"run it"}}"#,
            #"{"parentUuid":"u1","isSidechain":false,"type":"assistant","uuid":"a1","message":{"id":"m1","role":"assistant","content":[{"type":"tool_use","id":"toolu_main","name":"Bash","input":{"command":"sleep 5"}}]}}"#,
            #"{"type":"call-started","sessionId":"s1","toolUseId":"toolu_main","name":"Bash","input":{"command":"sleep 5"}}"#,
        ])

        let host = RequestHost([Self.waiting("10.900", tool: "Bash", input: ["command": command], agentID: "sub-1")])
        let store = Self.store(host)
        store.update(activity: .working)
        store.update(transcript: transcript)
        await store.refresh()

        guard case .card(let card) = store.content else {
            Issue.record("Expected subagent Bash card, got \(store.content)")
            return
        }
        #expect(card.requestName == "10.900")
        #expect(card.requestIsSubagent)

        store.update(transcript: transcript)
        guard case .card(let kept) = store.content else {
            Issue.record("Expected subagent Bash card to stay after transcript update, got \(store.content)")
            return
        }
        #expect(kept.requestName == "10.900")
    }

    @Test("A running main command is suppressed instead of a pending subagent request with the same command")
    func runningMainCommandIsNotOfferedInPlaceOfSubagentRequest() async {
        let command = "sleep 5"
        let transcript = Self.claudeTranscript(lines: [
            #"{"parentUuid":null,"isSidechain":false,"type":"user","uuid":"u1","message":{"role":"user","content":"run it"}}"#,
            #"{"parentUuid":"u1","isSidechain":false,"type":"assistant","uuid":"a1","message":{"id":"m1","role":"assistant","content":[{"type":"tool_use","id":"toolu_main","name":"Bash","input":{"command":"sleep 5"}}]}}"#,
            #"{"type":"call-started","sessionId":"s1","toolUseId":"toolu_main","name":"Bash","input":{"command":"sleep 5"}}"#,
        ])

        let host = RequestHost([
            Self.waiting("10.900", tool: "Bash", input: ["command": command], agentID: "sub-1"),
            Self.waiting("10.200", tool: "Bash", input: ["command": command]),
        ])
        let store = Self.store(host)
        store.update(activity: .working)
        store.update(transcript: transcript)
        await store.refresh()

        guard case .card(let card) = store.content else {
            Issue.record("Expected subagent Bash card, got \(store.content)")
            return
        }
        #expect(card.requestName == "10.900")
        #expect(card.requestName != "10.200")
    }

    @Test("A transport error while preparing a request answer does not claim the prompt closed")
    func offlineAnswerDoesNotClaimPromptClosed() async {
        let host = RequestHost([Self.waiting()])
        let store = Self.store(host)
        store.update(activity: .working)
        await store.refresh()

        guard case .card(let card) = store.content else {
            Issue.record("Expected a card, got \(store.content)")
            return
        }
        await host.failPrepares()
        await store.perform(.choose(ordinal: 1), shownCard: card)

        #expect(store.closedPromptNotice == nil)
        #expect(store.notice != nil)
        #expect(store.notice != BlockedCardStore.closedMessage)
        #expect(store.progress == .ready)
        #expect(store.content == .card(card))
    }

    @Test("A key that closes an unconfirmed screen dialog frees the controls immediately")
    func keyThatClosesAnUnconfirmedDialogFreesTheControls() async throws {
        let bashScreen = try ScreenFixture.screen("claude-03-bash-touch-permission")
        let host = RequestHost([], screen: bashScreen)
        let store = Self.store(host)
        store.update(activity: .blocked)
        await store.refresh()

        guard case .card(let card) = store.content else {
            Issue.record("Expected a screen card, got \(store.content)")
            return
        }
        await store.perform(.choose(ordinal: 1), shownCard: card)
        #expect(store.progress == .unconfirmed)

        await host.setClearScreenOnKeys(true)
        await store.sendKeys(["2"])

        #expect(store.progress == .ready)
        #expect(store.content != .card(card))
    }

    @Test("A Blocked-to-Working flicker does not suppress an open question request")
    func workingFlickerDoesNotSuppressOpenQuestionRequest() async throws {
        let questionScreen = try ScreenFixture.screen("claude-51-ask-multiselect-checked")
        let questionRequest = Self.waiting(
            "10.50", tool: "AskUserQuestion", input: ["questions": [Self.question(multiSelect: true)]])
        let host = RequestHost([questionRequest], screen: questionScreen)
        let store = Self.store(host)
        store.update(activity: .blocked)
        await store.refresh()

        guard case .card(let screenCard) = store.content else {
            Issue.record("Expected screen card, got \(store.content)")
            return
        }
        #expect(!screenCard.takesRequest)

        store.update(activity: .working)
        await store.refresh()

        guard case .card(let requestCard) = store.content else {
            Issue.record("Expected question request card to remain available while Working, got \(store.content)")
            return
        }
        #expect(requestCard.takesRequest)
        #expect(requestCard.requestName == "10.50")
    }

    private static func shrunkGenericScreen(of screen: ANSIScreen, rows count: Int = 6) -> ANSIScreen {
        let nonEmpty = screen.rows.filter { !$0.trimmedText.isEmpty }
        let tail = nonEmpty.suffix(count)
        return ANSIScreen(
            rows: tail.enumerated().map { index, row in
                ScreenRow(index: index, runs: row.runs)
            })
    }

    @Test("A Bash prompt still open after the terminal shrinks falls back to its request card")
    func bashStillOpenAfterTerminalShrinksKeepsItsRequest() async throws {
        let bashScreen = try ScreenFixture.screen("claude-03-bash-touch-permission")
        let bashRequest = Self.waiting("10.20", tool: "Bash", input: ["command": "touch heeler-probe.txt"])
        let host = RequestHost([bashRequest], screen: bashScreen)
        let store = Self.store(host)
        store.update(activity: .blocked)
        await store.refresh()

        guard case .card(let screenCard) = store.content, !screenCard.takesRequest else {
            Issue.record("Expected full Bash screen card, got \(store.content)")
            return
        }

        await host.setScreen(Self.shrunkGenericScreen(of: bashScreen))
        await store.refresh()

        guard case .card(let requestCard) = store.content else {
            Issue.record("Expected Bash request card after terminal shrunk, got \(store.content)")
            return
        }
        #expect(requestCard.takesRequest)
        #expect(requestCard.requestName == "10.20")

        await store.refresh()
        guard case .card(let keptCard) = store.content else {
            Issue.record("Expected Bash request card to stay while terminal remains shrunk, got \(store.content)")
            return
        }
        #expect(keptCard.requestName == "10.20")
    }

    @Test("A question still open after the terminal shrinks falls back to its request card")
    func questionStillOpenAfterTerminalShrinksKeepsItsRequest() async throws {
        let questionScreen = try ScreenFixture.screen("claude-51-ask-multiselect-checked")
        let questionRequest = Self.waiting(
            "10.50", tool: "AskUserQuestion", input: ["questions": [Self.question(multiSelect: true)]])
        let host = RequestHost([questionRequest], screen: questionScreen)
        let store = Self.store(host)
        store.update(activity: .blocked)
        await store.refresh()

        guard case .card(let screenCard) = store.content, !screenCard.takesRequest else {
            Issue.record("Expected full question screen card, got \(store.content)")
            return
        }

        await host.setScreen(Self.shrunkGenericScreen(of: questionScreen))
        await store.refresh()

        guard case .card(let requestCard) = store.content else {
            Issue.record("Expected question request card after terminal shrunk, got \(store.content)")
            return
        }
        #expect(requestCard.takesRequest)
        #expect(requestCard.requestName == "10.50")
    }

    @Test("A rerun of a command is offered once the transcript catches up after resume")
    func rerunOfACommandIsOfferedOnceTheTranscriptCatchesUpAfterResume() async {
        let command = "touch waited.txt && sleep 45"
        let staleTranscript = Self.claudeTranscript(lines: [
            #"{"parentUuid":null,"isSidechain":false,"type":"user","uuid":"u1","message":{"role":"user","content":"run 1"}}"#,
            #"{"parentUuid":"u1","isSidechain":false,"type":"assistant","uuid":"a1","message":{"id":"m1","role":"assistant","content":[{"type":"tool_use","id":"toolu_bash_1","name":"Bash","input":{"command":"touch waited.txt && sleep 45"}}]}}"#,
            #"{"type":"call-started","sessionId":"s1","toolUseId":"toolu_bash_1","name":"Bash","input":{"command":"touch waited.txt && sleep 45"}}"#,
        ])
        let caughtUpTranscript = Self.claudeTranscript(lines: [
            #"{"parentUuid":null,"isSidechain":false,"type":"user","uuid":"u1","message":{"role":"user","content":"run 1"}}"#,
            #"{"parentUuid":"u1","isSidechain":false,"type":"assistant","uuid":"a1","message":{"id":"m1","role":"assistant","content":[{"type":"tool_use","id":"toolu_bash_1","name":"Bash","input":{"command":"touch waited.txt && sleep 45"}}]}}"#,
            #"{"type":"call-started","sessionId":"s1","toolUseId":"toolu_bash_1","name":"Bash","input":{"command":"touch waited.txt && sleep 45"}}"#,
            #"{"parentUuid":"a1","isSidechain":false,"type":"user","uuid":"r1","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_bash_1","content":"ok"}]}}"#,
            #"{"parentUuid":"r1","isSidechain":false,"type":"user","uuid":"u2","message":{"role":"user","content":"run 2"}}"#,
            #"{"parentUuid":"u2","isSidechain":false,"type":"assistant","uuid":"a2","message":{"id":"m2","role":"assistant","content":[{"type":"tool_use","id":"toolu_bash_2","name":"Bash","input":{"command":"touch waited.txt && sleep 45"}}]}}"#,
        ])

        let host = RequestHost([Self.waiting("10.900", tool: "Bash", input: ["command": command])])
        let store = Self.store(host)
        store.update(activity: .working)
        store.update(transcript: staleTranscript)
        store.suspend()
        store.resume()
        await store.refresh()
        #expect(store.content == .none)

        store.update(transcript: caughtUpTranscript)
        await store.refresh()

        guard case .card(let card) = store.content else {
            Issue.record("Expected rerun Bash card once transcript caught up, got \(store.content)")
            return
        }
        #expect(card.requestName == "10.900")
    }

    @Test("A subagent Bash request survives an unrelated Blocked-to-Working transition")
    func subagentBashSurvivesBlockedToWorkingWithoutMainBash() async {
        let subagentBash = Self.waiting("10.900", tool: "Bash", input: ["command": "git status"], agentID: "sub-1")
        let host = RequestHost([subagentBash])
        let clock = ManualClock()
        let store = Self.store(host, clock: clock, parkedClock: true)
        defer { store.hide() }
        store.show()
        store.update(activity: .blocked)
        store.update(activity: .working)
        await store.refresh()

        guard case .card(let card) = store.content else {
            Issue.record("Expected subagent Bash card to survive, got \(store.content)")
            return
        }
        #expect(card.requestName == "10.900")
        #expect(card.requestIsSubagent)
    }

    @Test("A subagent Bash request survives closing an unrelated generic prompt")
    func subagentBashSurvivesGenericCardClosingWithoutMainBash() async throws {
        let editScreen = try ScreenFixture.screen("claude-22-c7-edit")
        let subagentBash = Self.waiting("10.900", tool: "Bash", input: ["command": "git status"], agentID: "sub-1")
        let host = RequestHost([], screen: Self.shrunkGenericScreen(of: editScreen), clearScreenOnKeys: true)
        let store = Self.store(host)
        store.update(activity: .blocked)
        await store.refresh()

        guard case .generic = store.content else {
            Issue.record("Expected generic card, got \(store.content)")
            return
        }

        await host.set([subagentBash])
        await store.press(number: 1)
        store.update(activity: .working)
        await store.refresh()

        guard case .card(let card) = store.content else {
            Issue.record("Expected subagent Bash card after generic prompt closed, got \(store.content)")
            return
        }
        #expect(card.requestName == "10.900")
        #expect(card.requestIsSubagent)
    }

    @Test("A question seen again after one blank screen read stays answerable while Working")
    func questionSeenAgainAfterOneBlankReadStaysAnswerableWhileWorking() async throws {
        let questionScreen = try ScreenFixture.screen("claude-51-ask-multiselect-checked")
        let questionRequest = Self.waiting(
            "10.50", tool: "AskUserQuestion", input: ["questions": [Self.question(multiSelect: true)]])
        let host = RequestHost([questionRequest], screen: questionScreen)
        let store = Self.store(host)
        store.update(activity: .blocked)
        await store.refresh()
        guard case .card(let initial) = store.content, !initial.takesRequest else {
            Issue.record("Expected initial screen card, got \(store.content)")
            return
        }

        await host.setScreen(ANSIScreen(rows: []))
        await store.refresh()

        await host.setScreen(questionScreen)
        await store.refresh()
        guard case .card(let reopened) = store.content, !reopened.takesRequest else {
            Issue.record("Expected screen card to reappear, got \(store.content)")
            return
        }

        store.update(activity: .working)
        await store.refresh()

        guard case .card(let requestCard) = store.content else {
            Issue.record("Expected question request card while Working after reopening, got \(store.content)")
            return
        }
        #expect(requestCard.takesRequest)
        #expect(requestCard.requestName == "10.50")
    }

    @Test("A next screen card clears when its prompt closes during the lingering request read")
    func nextScreenCardLeavesWhenItsPromptClosesDuringTheLingeringRequestRead() async throws {
        let bashScreen = try ScreenFixture.screen("claude-03-bash-touch-permission")
        let editScreen = try ScreenFixture.screen("claude-22-c7-edit")
        let bashRequest = Self.waiting("10.20", tool: "Bash", input: ["command": "touch heeler-probe.txt"])

        do {
            let gate = Gate()
            let host = RequestHost([bashRequest], screen: bashScreen, nextScreenOnKeys: editScreen, gate: gate)
            let store = Self.store(host)
            store.update(activity: .blocked)
            await store.refresh()

            guard case .card(let card) = store.content, !card.takesRequest else {
                Issue.record("Expected initial Bash screen card, got \(store.content)")
                return
            }
            let alwaysAllow = try #require(card.dialog.options.first { $0.role == .approvePersistent })
            let acting = Task { await store.perform(.choose(ordinal: alwaysAllow.ordinal), shownCard: card) }
            for _ in 0..<100_000 where await host.reads < 1 { await Task.yield() }

            store.update(activity: .working)
            await gate.release()
            await acting.value

            #expect(store.content == .none)
            #expect(store.progress == .ready)
        }

        do {
            let gate = Gate()
            let host = RequestHost([bashRequest], screen: bashScreen, nextScreenOnKeys: editScreen, gate: gate)
            let store = Self.store(host)
            store.update(activity: .blocked)
            await store.refresh()
            guard case .card(let card) = store.content, !card.takesRequest else {
                Issue.record("Expected initial Bash screen card, got \(store.content)")
                return
            }

            let acting = Task { await store.sendKeys(["2"]) }
            for _ in 0..<100_000 where await host.reads < 1 { await Task.yield() }

            store.update(activity: .working)
            await gate.release()
            await acting.value

            #expect(store.content == .none)
            #expect(store.progress == .ready)
        }
    }
}

private actor RequestHost {
    struct Delivery: Equatable {
        var name: String
        var choice: ClaudeAnswer.Choice
    }

    private var waiting: [AgentRequest.Open]
    private var screen: ANSIScreen?
    private var clearScreenOnKeys: Bool
    private var nextScreenOnKeys: ANSIScreen?
    private let keepsDelivered: Bool
    private let outcome: ClaudeAnswer.Outcome
    private let gate: Gate?
    private var failing = false
    private(set) var preparesFail = false
    private(set) var reads = 0
    private(set) var screenReads = 0
    private(set) var keys: [[String]] = []
    private(set) var delivered: [Delivery] = []

    init(
        _ waiting: [AgentRequest.Open], screen: ANSIScreen? = nil, clearScreenOnKeys: Bool = false,
        nextScreenOnKeys: ANSIScreen? = nil,
        keepsDelivered: Bool = false, outcome: ClaudeAnswer.Outcome = .delivered,
        gate: Gate? = nil
    ) {
        self.waiting = waiting
        self.screen = screen
        self.clearScreenOnKeys = clearScreenOnKeys
        self.nextScreenOnKeys = nextScreenOnKeys
        self.keepsDelivered = keepsDelivered
        self.outcome = outcome
        self.gate = gate
    }

    var current: [AgentRequest.Open] { waiting }
    var currentScreen: ANSIScreen? { screen }

    func set(_ waiting: [AgentRequest.Open]) { self.waiting = waiting }
    func setScreen(_ screen: ANSIScreen?) { self.screen = screen }
    func setClearScreenOnKeys(_ value: Bool) { self.clearScreenOnKeys = value }
    func failReads() { failing = true }
    func failPrepares() { preparesFail = true }
    func noteScreenRead() { screenReads += 1 }
    func noteKeys(_ keys: [String]) {
        self.keys.append(keys)
        if let next = nextScreenOnKeys {
            screen = next
            nextScreenOnKeys = nil
        } else if clearScreenOnKeys {
            screen = ANSIScreen(rows: [])
        }
    }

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
