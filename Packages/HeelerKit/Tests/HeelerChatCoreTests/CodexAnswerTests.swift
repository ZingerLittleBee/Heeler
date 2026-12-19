import Foundation
import Testing

@testable import HeelerCore
@testable import HeelerChatCore

@Suite("Codex answers")
struct CodexAnswerTests {
    private static let initialized = #"{"id":1,"result":{}}"#
    private static let loaded = #"{"id":2,"result":{"data":["one","two"]}}"#
    private static let resumed = #"{"id":3,"result":{}}"#
    private static let refused = #"{"id":4,"error":{"code":-32600,"message":"no rollout found"}}"#
    private static let asked =
        #"{"id":0,"method":"item/tool/requestUserInput","params":{"questions":[{"id":"size","question":"Which size range?","isOther":true,"options":[{"label":"Small"},{"label":"Large"}]}]}}"#
    private static let command =
        #"{"id":0,"method":"item/commandExecution/requestApproval","params":{"command":"/bin/bash -lc 'touch /tmp/probe'","commandActions":[{"command":"touch /tmp/probe"}]}}"#
    private static let twin =
        #"{"id":1,"method":"item/commandExecution/requestApproval","params":{"command":"touch /tmp/probe"}}"#
    private static let resolved = #"{"method":"serverRequest/resolved","params":{"threadId":"one","requestId":0}}"#

    private static let run = CodexAnswer.Choice(prompt: .command("touch /tmp/ probe"), reply: .accept)

    private static func size(_ reply: CodexAnswer.Choice.Reply) -> CodexAnswer.Choice {
        CodexAnswer.Choice(prompt: .question("Which size range?"), reply: reply)
    }

    private static func deliver(_ choice: CodexAnswer.Choice, _ socket: ScriptedWebSocket) async -> CodexAnswer.Outcome {
        await CodexAnswer.deliver(choice, over: socket, wait: .milliseconds(300), settle: .milliseconds(100))
    }

    private static func replies(_ socket: ScriptedWebSocket) async throws -> [[String: Any]] {
        try await socket.sent.compactMap { line in
            let object = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            return object["method"] == nil ? object["result"] as? [String: Any] : nil
        }
    }

    @Test func theMatchingRequestIsAnsweredByItsOption() async throws {
        let socket = ScriptedWebSocket(
            [Self.initialized, Self.loaded, Self.resumed, Self.asked, Self.refused], after: Self.resolved)

        #expect(await Self.deliver(Self.size(.option("Large")), socket) == .delivered)
        let answers = try #require(try await Self.replies(socket).first?["answers"] as? [String: [String: [String]]])
        #expect(answers == ["size": ["answers": ["Large"]]])
        #expect(await socket.closed)
    }

    @Test func aNoteGoesAsNoneOfTheAbove() async throws {
        let socket = ScriptedWebSocket(
            [Self.initialized, Self.loaded, Self.resumed, Self.asked, Self.refused], after: Self.resolved)

        #expect(await Self.deliver(Self.size(.note("mine")), socket) == .delivered)
        let answers = try #require(try await Self.replies(socket).first?["answers"] as? [String: [String: [String]]])
        #expect(answers == ["size": ["answers": ["None of the above", "user_note: mine"]]])
    }

    @Test func aCommandIsMatchedWithoutItsWrapping() async throws {
        let socket = ScriptedWebSocket(
            [Self.initialized, Self.loaded, Self.resumed, Self.command, Self.refused], after: Self.resolved)

        #expect(await Self.deliver(Self.run, socket) == .delivered)
        #expect(try await Self.replies(socket).first?["decision"] as? String == "accept")
    }

    @Test func twoRequestsThatReadTheSameAreLeftToTheKeys() async throws {
        let socket = ScriptedWebSocket(
            [Self.initialized, Self.loaded, Self.resumed, Self.command, Self.refused, Self.twin])

        #expect(await Self.deliver(Self.run, socket) == .absent)
        #expect(try await Self.replies(socket).isEmpty)
    }

    @Test func anotherPromptIsNotAnswered() async throws {
        let socket = ScriptedWebSocket([Self.initialized, Self.loaded, Self.resumed, Self.asked, Self.refused])

        #expect(await Self.deliver(Self.run, socket) == .absent)
        #expect(try await Self.replies(socket).isEmpty)
    }

    @Test func anUnconfirmedReplyIsUnknown() async {
        let socket = ScriptedWebSocket([Self.initialized, Self.loaded, Self.resumed, Self.command, Self.refused])

        #expect(await Self.deliver(Self.run, socket) == .unknown)
    }

    @Test func streamingNotificationsDoNotStallSettling() async throws {
        let socket = ScriptedWebSocket(
            [Self.initialized, Self.loaded, Self.resumed, Self.command, Self.refused],
            after: Self.resolved,
            backgroundNotification: #"{"method":"item/agentMessage/delta","params":{"delta":"x"}}"#)

        #expect(await Self.deliver(Self.run, socket) == .delivered)
        #expect(try await Self.replies(socket).first?["decision"] as? String == "accept")
    }

    @Test func streamingNotificationsDoNotStallUnconfirmedReply() async {
        let socket = ScriptedWebSocket(
            [Self.initialized, Self.loaded, Self.resumed, Self.command, Self.refused],
            backgroundNotification: #"{"method":"item/agentMessage/delta","params":{"delta":"x"}}"#)

        #expect(await Self.deliver(Self.run, socket) == .unknown)
    }
}

private actor ScriptedWebSocket: HostWebSocket {
    private var incoming: [String]
    private let confirmation: String?
    private let backgroundNotification: String?
    private(set) var sent: [String] = []
    private(set) var closed = false

    init(_ incoming: [String], after confirmation: String? = nil, backgroundNotification: String? = nil) {
        self.incoming = incoming
        self.confirmation = confirmation
        self.backgroundNotification = backgroundNotification
    }

    func send(_ text: String) {
        sent.append(text)
        if let confirmation, text.contains("\"result\"") { incoming.append(confirmation) }
    }

    func receive() async throws -> String {
        while incoming.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
            if incoming.isEmpty, let backgroundNotification {
                return backgroundNotification
            }
        }
        return incoming.removeFirst()
    }

    func close() {
        closed = true
    }
}
