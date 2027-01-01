import Foundation
import Testing

import HeelerCore
import HeelerChatCore
import HeelerDomain
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport
import HeelerDomainTestSupport

private actor CodexRequestHost {
    private var waiting: [AgentRequest.Open]
    private let outcome: CodexAnswer.Outcome
    private let keepsDelivered: Bool
    private let screen: ANSIScreen?
    private var failing = false
    private(set) var reads = 0
    private(set) var screenReads = 0
    private(set) var keys = 0
    private(set) var choices: [CodexAnswer.Choice] = []
    private(set) var recorded: [BlockedAnswerKind] = []

    init(
        _ waiting: [AgentRequest.Open], outcome: CodexAnswer.Outcome = .delivered, keepsDelivered: Bool = false,
        screen: ANSIScreen? = nil
    ) {
        self.waiting = waiting
        self.outcome = outcome
        self.keepsDelivered = keepsDelivered
        self.screen = screen
    }

    func set(_ waiting: [AgentRequest.Open]) { self.waiting = waiting }
    func failReads() { failing = true }
    func typed() { keys += 1 }
    func record(_ kind: BlockedAnswerKind) { recorded.append(kind) }

    func readScreen() throws -> ANSIScreen {
        screenReads += 1
        return screen ?? ANSIScreen(rows: [])
    }

    func read() throws -> [AgentRequest.Open] {
        reads += 1
        if failing { throw TransportError.cancelled }
        return waiting
    }

    func deliver(_ choice: CodexAnswer.Choice) -> CodexAnswer.Outcome {
        choices.append(choice)
        if outcome == .delivered, !keepsDelivered { waiting = [] }
        return outcome
    }
}

@MainActor
@Suite("Codex cards built from the request", .timeLimit(.minutes(1)))
struct CodexRequestCardStoreTests {
    private static func request(
        _ method: String = "item/commandExecution/requestApproval", id: Int = 0,
        params: [String: Any] = ["command": "touch /tmp/probe", "availableDecisions": ["accept", "cancel"]]
    ) -> AgentRequest.Open {
        let body: [String: Any] = ["thread": "one", "request": ["id": id, "method": method, "params": params]]
        return AgentRequest.Open(
            name: "one#\(id)", input: (try? JSONSerialization.data(withJSONObject: body)) ?? Data())
    }

    private static func store(_ host: CodexRequestHost, program: ChatProgram = .codex) -> BlockedCardStore {
        var io = BlockedScreenIO(
            readScreen: { try await host.readScreen() },
            sendKeys: { _ in await host.typed() },
            paste: { _ in await host.typed() })
        io.readRequests = { try await host.read() }
        io.answerCodex = { choice in await host.deliver(choice) }
        io.recordAnswer = { kind in await host.record(kind) }
        return BlockedCardStore(program: program, io: io, clock: ManualClock().clock)
    }

    private static func card(_ store: BlockedCardStore) -> BlockedCard? {
        if case .card(let card) = store.content { return card }
        return nil
    }

    @Test func aWorkingCodexWithAnOpenRequestGetsItsCard() async throws {
        let host = CodexRequestHost([Self.request()])
        let store = Self.store(host)
        store.update(activity: .working)
        await store.refresh()

        let card = try #require(Self.card(store))
        #expect(card.takesRequest)
        #expect(card.dialog.kind == .codexExec)
        #expect(card.dialog.subject.command == "touch /tmp/probe")
        #expect(await host.keys == 0)
    }

    @Test func anIdleCodexReadsNoRequest() async {
        let host = CodexRequestHost([Self.request()])
        let store = Self.store(host)
        store.update(activity: .idle)
        await store.refresh()

        #expect(store.content == .none)
        #expect(await host.reads == 0)
    }

    @Test func aProgramWithNoRequestReaderReadsNone() async {
        let host = CodexRequestHost([Self.request()])
        let store = Self.store(host, program: .grok)
        store.update(activity: .working)
        await store.refresh()

        #expect(await host.reads == 0)
    }

    @Test func theScreensCardStaysFirst() async throws {
        let screen = try ScreenFixture.screen("codex-01-x1-exec")
        let host = CodexRequestHost([Self.request(params: ["command": "touch x1.txt"])], screen: screen)
        let store = Self.store(host)
        store.update(activity: .blocked)
        await store.refresh()

        let card = try #require(Self.card(store))
        #expect(card.takesRequest == false)
        #expect(card.dialog.kind == .codexExec)
        #expect(await host.reads == 0)
    }

    @Test func whenTheScreenGivesNoCardTheRequestFillsTheGap() async throws {
        let host = CodexRequestHost([Self.request()])
        let store = Self.store(host)
        store.update(activity: .blocked)
        await store.refresh()

        let card = try #require(Self.card(store))
        #expect(card.takesRequest)
        #expect(await host.screenReads > 0)
    }

    @Test func aTapSendsTheAnswerAsDataAndClearsTheCard() async throws {
        let host = CodexRequestHost([Self.request()])
        let store = Self.store(host)
        store.update(activity: .working)
        await store.refresh()
        let card = try #require(Self.card(store))

        await store.perform(.choose(ordinal: 1), shownCard: card)

        #expect(await host.choices.map(\.prompt) == [.command("touch /tmp/probe")])
        #expect(await host.choices.map(\.reply) == [.accept])
        #expect(await host.choices.map(\.requestName) == ["one#0"])
        #expect(await host.keys == 0)
        #expect(await host.recorded == [.answer])
        #expect(store.content == .none)
        #expect(store.progress == .ready)
    }

    @Test func aDeclineIsRecordedAsOne() async throws {
        let host = CodexRequestHost([Self.request()])
        let store = Self.store(host)
        store.update(activity: .working)
        await store.refresh()
        let card = try #require(Self.card(store))
        let decline = try #require(card.dialog.options.first { $0.role == .decline })

        await store.perform(.choose(ordinal: decline.ordinal), shownCard: card)

        #expect(await host.choices.map(\.reply) == [.cancel])
        #expect(await host.recorded == [.decline])
    }

    @Test func anAnsweredRequestTheServerStillListsIsNotShownAgain() async throws {
        let host = CodexRequestHost([Self.request()], keepsDelivered: true)
        let store = Self.store(host)
        store.update(activity: .working)
        await store.refresh()
        let card = try #require(Self.card(store))
        await store.perform(.choose(ordinal: 1), shownCard: card)

        await store.refresh()

        #expect(store.content == .none)
    }

    @Test func anAnswerTheServerHasNotConfirmedKeepsTheCardAndBlocksResending() async throws {
        let host = CodexRequestHost([Self.request()], outcome: .unknown, keepsDelivered: true)
        let store = Self.store(host)
        store.update(activity: .working)
        await store.refresh()
        let card = try #require(Self.card(store))
        await store.perform(.choose(ordinal: 1), shownCard: card)

        #expect(store.progress == .unconfirmed)
        #expect(Self.card(store) != nil)
        await store.perform(.choose(ordinal: 1), shownCard: card)
        #expect(await host.choices.count == 1)
    }

    @Test func aTapOnARequestTheServerNoLongerHoldsSaysSoAndSendsNoKeys() async throws {
        let host = CodexRequestHost([Self.request()], outcome: .absent)
        let store = Self.store(host)
        store.update(activity: .working)
        await store.refresh()
        let card = try #require(Self.card(store))

        await store.perform(.choose(ordinal: 1), shownCard: card)

        #expect(store.notice == BlockedCardStore.closedMessage)
        #expect(await host.keys == 0)
        #expect(store.progress == .ready)
    }

    @Test func emptyNoneOfTheAboveSendsOtherAndClearsTheCard() async throws {
        let question: [String: Any] = [
            "questions": [
                [
                    "id": "size", "question": "Which size range?", "isOther": true,
                    "options": [["label": "Small"], ["label": "Large"]],
                ]
            ]
        ]
        let host = CodexRequestHost([Self.request("item/tool/requestUserInput", params: question)])
        let store = Self.store(host)
        store.update(activity: .working)
        await store.refresh()
        let card = try #require(Self.card(store))
        #expect(card.dialog.kind == .codexQuestion)

        await store.perform(.choose(ordinal: 3), shownCard: card)

        #expect(await host.choices.map(\.prompt) == [.question("Which size range?")])
        #expect(await host.choices.map(\.reply) == [.other])
        #expect(await host.keys == 0)
        #expect(await host.recorded == [.answer])
        #expect(store.content == .none)
        #expect(store.progress == .ready)
    }

    @Test func stopOnAQuestionRequestCardCancelsAndHandsTurnBack() async throws {
        let question: [String: Any] = [
            "questions": [
                [
                    "id": "size", "question": "Which size range?", "isOther": true,
                    "options": [["label": "Small"], ["label": "Large"]],
                ]
            ]
        ]
        let host = CodexRequestHost([Self.request("item/tool/requestUserInput", params: question)])
        let store = Self.store(host)
        store.update(activity: .blocked)
        await store.refresh()
        let card = try #require(Self.card(store))

        await store.perform(.dismiss, shownCard: card)

        #expect(await host.choices.map(\.prompt) == [.question("Which size range?")])
        #expect(await host.choices.map(\.reply) == [.cancel])
        #expect(await host.keys == 0)
        #expect(await host.recorded == [.decline])
        #expect(store.content == .none)
        #expect(store.composerFocusRequest == 1)
        #expect(store.replacesComposer == false)
    }

    @Test func aTapThatCannotGoAsDataSaysSoAndSendsNoKeys() async throws {
        let question: [String: Any] = [
            "questions": [
                [
                    "id": "size", "question": "Which size range?", "isOther": true,
                    "options": [["label": "Small"], ["label": "Large"]],
                ]
            ]
        ]
        let host = CodexRequestHost([Self.request("item/tool/requestUserInput", params: question)])
        let store = Self.store(host)
        store.update(activity: .working)
        await store.refresh()
        let card = try #require(Self.card(store))

        await store.perform(.respond(ordinal: 3, text: "   "), shownCard: card)

        #expect(store.notice == BlockedCardStore.cannotSendMessage)
        #expect(await host.choices.isEmpty)
        #expect(await host.keys == 0)
    }

    @Test func stopOnACommandRequestCardCancelsAndClearsTheCard() async throws {
        let host = CodexRequestHost([Self.request()])
        let store = Self.store(host)
        store.update(activity: .blocked)
        await store.refresh()
        let card = try #require(Self.card(store))

        await store.perform(.dismiss, shownCard: card)

        #expect(await host.choices.map(\.reply) == [.cancel])
        #expect(await host.keys == 0)
        #expect(await host.recorded == [.decline])
        #expect(store.content == .none)
        #expect(store.composerFocusRequest == 1)
        #expect(store.replacesComposer == false)
    }

    @Test func aHeldCodexRequestCardIsWatchedAtTheRequestIntervalNotTheScreensPace() async throws {
        let host = CodexRequestHost([Self.request()])
        let store = Self.store(host)
        store.update(activity: .working)
        await store.refresh()
        _ = try #require(Self.card(store))

        let timing = BlockedCardStore.Timing()
        #expect(store.currentWatchInterval == timing.requestInterval)
        #expect(timing.requestInterval > timing.watchInterval)
    }

    @Test func aRequestTheServerNoLongerHoldsRemovesItsCard() async {
        let host = CodexRequestHost([Self.request()])
        let store = Self.store(host)
        store.update(activity: .working)
        await store.refresh()
        #expect(Self.card(store) != nil)

        await host.set([])
        await store.refresh()

        #expect(store.content == .none)
    }

    @Test func aServerThatCannotBeReadKeepsTheCard() async {
        let host = CodexRequestHost([Self.request()])
        let store = Self.store(host)
        store.update(activity: .working)
        await store.refresh()
        await host.failReads()

        await store.refresh()

        #expect(Self.card(store) != nil)
    }

    @Test func aRequestWithNoCardLeavesTheScreenAlone() async {
        let host = CodexRequestHost([Self.request("item/permissions/requestApproval", params: ["reason": "Network"])])
        let store = Self.store(host)
        store.update(activity: .working)
        await store.refresh()

        #expect(store.content == .none)
    }

    @Test func aStaleCardNeverApprovesAnotherThreadsSameCommand() async throws {
        let server = MockCodexServer(threads: [
            "one": [],
            "two": [MockCodexServer.Pending(id: 9, command: "touch /tmp/probe")],
        ])
        let host = CodexRequestHost([Self.request(id: 7)])
        var io = BlockedScreenIO(
            readScreen: { try await host.readScreen() },
            sendKeys: { _ in await host.typed() },
            paste: { _ in await host.typed() })
        io.readRequests = { try await host.read() }
        io.answerCodex = { choice in
            await CodexAnswer.deliver(choice, over: server.connect(), wait: .seconds(5), settle: .milliseconds(100))
        }
        let store = BlockedCardStore(program: .codex, io: io, clock: ManualClock().clock)
        store.update(activity: .working)
        await store.refresh()
        let card = try #require(Self.card(store))

        await store.perform(.choose(ordinal: 1), shownCard: card)

        #expect(await server.answered == [])
        #expect(store.notice == BlockedCardStore.closedMessage)
    }

    @Test func twoThreadsWaitingOnTheSameCommandAnswerTheirOwnRequest() async throws {
        let server = MockCodexServer(threads: [
            "one": [MockCodexServer.Pending(id: 7, command: "touch /tmp/probe")],
            "two": [MockCodexServer.Pending(id: 9, command: "touch /tmp/probe")],
        ])
        let host = CodexRequestHost([Self.request(id: 7)])
        var io = BlockedScreenIO(
            readScreen: { try await host.readScreen() },
            sendKeys: { _ in await host.typed() },
            paste: { _ in await host.typed() })
        io.readRequests = { try await host.read() }
        io.answerCodex = { choice in
            await CodexAnswer.deliver(choice, over: server.connect(), wait: .seconds(5), settle: .milliseconds(100))
        }
        let store = BlockedCardStore(program: .codex, io: io, clock: ManualClock().clock)
        store.update(activity: .working)
        await store.refresh()
        let card = try #require(Self.card(store))

        await store.perform(.choose(ordinal: 1), shownCard: card)

        #expect(await server.answered == [7])
        #expect(store.content == .none)
    }
}

private actor MockCodexServer {
    struct Pending: Sendable {
        let id: Int
        let command: String
    }

    private let threads: [String: [Pending]]
    private(set) var answered: [Int] = []

    init(threads: [String: [Pending]]) {
        self.threads = threads
    }

    nonisolated func connect() -> any HostWebSocket {
        Connection(server: self)
    }

    func handle(_ line: String) -> [String] {
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else {
            return []
        }
        if let method = obj["method"] as? String {
            switch method {
            case "initialize":
                return [CodexAnswer.text(["id": obj["id"] as Any, "result": [String: Any]()])]
            case "thread/loaded/list":
                return [CodexAnswer.text(["id": obj["id"] as Any, "result": ["data": Array(threads.keys).sorted()]])]
            case "thread/resume":
                let thread = (obj["params"] as? [String: Any])?["threadId"] as? String ?? ""
                var out = [CodexAnswer.text(["id": obj["id"] as Any, "result": [String: Any]()])]
                for pending in threads[thread] ?? [] {
                    out.append(
                        CodexAnswer.text([
                            "id": pending.id,
                            "method": "item/commandExecution/requestApproval",
                            "params": [
                                "threadId": thread,
                                "command": pending.command,
                                "availableDecisions": ["accept", "cancel"],
                            ],
                        ]))
                }
                return out
            default:
                return []
            }
        }
        if let id = obj["id"] as? Int, obj["result"] != nil {
            answered.append(id)
            let thread = threads.first { $0.value.contains { $0.id == id } }?.key ?? ""
            return [
                CodexAnswer.text([
                    "method": "serverRequest/resolved",
                    "params": ["threadId": thread, "requestId": id],
                ])
            ]
        }
        return []
    }

    private actor Connection: HostWebSocket {
        private let server: MockCodexServer
        private var queue: [String] = []
        private var isClosed = false

        init(server: MockCodexServer) {
            self.server = server
        }

        func send(_ text: String) async throws {
            let replies = await server.handle(text)
            queue.append(contentsOf: replies)
        }

        func receive() async throws -> String {
            while queue.isEmpty {
                if isClosed { throw CancellationError() }
                try await Task.sleep(for: .milliseconds(5))
            }
            return queue.removeFirst()
        }

        func close() async {
            isClosed = true
        }
    }
}
