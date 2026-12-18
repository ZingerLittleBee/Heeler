import Foundation
import Testing

@testable import HeelerCore
@testable import HeelerChatCore

@Suite("Codex answers")
struct CodexAnswerTests {
    private static let questions = ChatPendingRequest(
        entryID: ChatEntryID("codex:ask"), callID: "call_1", kind: .question, toolName: "request_user_input",
        summary: "Which size range?",
        questions: [
            ChatQuestion(text: "Which size range?", options: ["Small", "Large"]),
            ChatQuestion(text: "Which color?", options: ["Red", "Blue"]),
        ])

    private static let initialized = #"{"id":1,"result":{}}"#
    private static let loaded = #"{"id":2,"result":{"data":["one","two"]}}"#
    private static let resumed = #"{"id":3,"result":{}}"#
    private static let refused = #"{"id":4,"error":{"code":-32600,"message":"no rollout found"}}"#
    private static let asked =
        #"{"id":0,"method":"item/tool/requestUserInput","params":{"itemId":"call_1","questions":[{"id":"size"},{"id":"color"}]}}"#
    private static let command =
        #"{"id":0,"method":"item/commandExecution/requestApproval","params":{"itemId":"call_1","command":"ls"}}"#
    private static let resolved = #"{"method":"serverRequest/resolved","params":{"threadId":"one","requestId":0}}"#

    private static func deliver(_ choice: CodexAnswer.Choice, _ socket: ScriptedWebSocket) async -> CodexAnswer.Outcome {
        await CodexAnswer.deliver(
            choice, callID: "call_1", over: socket, wait: .milliseconds(200), settle: .milliseconds(50))
    }

    private static func reply(_ socket: ScriptedWebSocket) async throws -> [String: Any]? {
        for line in await socket.sent {
            let object = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            if object["id"] as? Int == 0 { return object["result"] as? [String: Any] }
        }
        return nil
    }

    @Test func theReplayedRequestIsAnsweredByQuestionID() async throws {
        let socket = ScriptedWebSocket(
            [Self.initialized, Self.loaded, Self.resumed, Self.asked, Self.refused, Self.resolved])

        let outcome = await Self.deliver(
            try #require(CodexAnswer.answers(for: Self.questions, [.option(1), .text(" mine ")])), socket)

        #expect(outcome == .delivered)
        let answers = try #require(try await Self.reply(socket)?["answers"] as? [String: [String: [String]]])
        #expect(answers == ["size": ["answers": ["Large"]], "color": ["answers": ["None of the above", "user_note: mine"]]])
        #expect(await socket.closed)
    }

    @Test func anApprovalSendsItsDecision() async throws {
        let socket = ScriptedWebSocket([Self.initialized, Self.loaded, Self.resumed, Self.command, Self.resolved])

        #expect(await Self.deliver(.cancel, socket) == .delivered)
        #expect(try await Self.reply(socket)?["decision"] as? String == "cancel")
    }

    @Test func nothingIsSentWithoutTheCallsRequest() async throws {
        let socket = ScriptedWebSocket([Self.initialized, Self.loaded, Self.resumed, Self.refused])

        #expect(await Self.deliver(.accept, socket) == .absent)
        #expect(try await Self.reply(socket) == nil)
    }

    @Test func anApprovalNeverAnswersAQuestion() async throws {
        let socket = ScriptedWebSocket([Self.initialized, Self.loaded, Self.resumed, Self.asked])

        #expect(await Self.deliver(.accept, socket) == .absent)
        #expect(try await Self.reply(socket) == nil)
    }

    @Test func anUnconfirmedReplyIsUnknown() async {
        let socket = ScriptedWebSocket([Self.initialized, Self.loaded, Self.resumed, Self.command])

        #expect(await Self.deliver(.accept, socket) == .unknown)
    }

    @Test func multiSelectAndSkippedAnswersGoAsKeys() {
        #expect(CodexAnswer.answers(for: Self.questions, [.options([0]), .option(0)]) == nil)
        #expect(CodexAnswer.answers(for: Self.questions, [.skipped, .option(0)]) == nil)
    }
}

private actor ScriptedWebSocket: HostWebSocket {
    private var incoming: [String]
    private(set) var sent: [String] = []
    private(set) var closed = false

    init(_ incoming: [String]) {
        self.incoming = incoming
    }

    func send(_ text: String) {
        sent.append(text)
    }

    func receive() async throws -> String {
        if incoming.isEmpty {
            try await Task.sleep(for: .seconds(60))
        }
        return incoming.removeFirst()
    }

    func close() {
        closed = true
    }
}
