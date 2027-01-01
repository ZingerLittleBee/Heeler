import Foundation
import Testing

@testable import HeelerCore
@testable import HeelerChatCore
import HeelerChatCoreTestSupport

@Suite("Codex answers")
struct CodexAnswerTests {
    private static let initialized = #"{"id":1,"result":{}}"#
    private static let loaded = #"{"id":2,"result":{"data":["one","two"]}}"#
    private static let resumed = #"{"id":3,"result":{}}"#
    private static let refused = #"{"id":4,"error":{"code":-32600,"message":"no rollout found"}}"#
    private static let asked =
        #"{"id":0,"method":"item/tool/requestUserInput","params":{"threadId":"one","turnId":"turn_1","questions":[{"id":"size","question":"Which size range?","isOther":true,"options":[{"label":"Small"},{"label":"Large"}]}]}}"#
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
        await CodexAnswer.deliver(choice, over: socket, wait: .seconds(5), settle: .milliseconds(200))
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

    @Test func emptyNoneOfTheAboveSendsNoneOfTheAboveWithoutNote() async throws {
        let socket = ScriptedWebSocket(
            [Self.initialized, Self.loaded, Self.resumed, Self.asked, Self.refused], after: Self.resolved)

        #expect(await Self.deliver(Self.size(.other), socket) == .delivered)
        let answers = try #require(try await Self.replies(socket).first?["answers"] as? [String: [String: [String]]])
        #expect(answers == ["size": ["answers": ["None of the above"]]])
    }

    @Test func cancellingAQuestionInterruptsItsTurn() async throws {
        let socket = ScriptedWebSocket(
            [Self.initialized, Self.loaded, Self.resumed, Self.asked, Self.refused],
            after: Self.resolved, trigger: "interrupt")

        #expect(await Self.deliver(Self.size(.cancel), socket) == .delivered)
        let sent = await socket.sent
        let interrupt = try #require(
            sent.compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
                .first { $0["method"] as? String == "turn/interrupt" })
        let params = try #require(interrupt["params"] as? [String: String])
        #expect(params == ["threadId": "one", "turnId": "turn_1"])
    }

    @Test func aRefusedQuestionInterruptReturnsAbsent() async throws {
        let refusedInterrupt = #"{"id":5,"error":{"code":-32600,"message":"turn already finished"}}"#
        let socket = ScriptedWebSocket(
            [Self.initialized, Self.loaded, Self.resumed, Self.asked, Self.refused],
            after: refusedInterrupt, trigger: "interrupt")

        #expect(await Self.deliver(Self.size(.cancel), socket) == .absent)
    }

    @Test func dontAskAgainSendsTheRuleTheServerOffers() async throws {
        let request =
            #"{"id":0,"method":"item/commandExecution/requestApproval","params":{"command":"touch /tmp/probe","availableDecisions":["accept",{"acceptWithExecpolicyAmendment":{"execpolicy_amendment":["touch"]}},"cancel"]}}"#
        let socket = ScriptedWebSocket(
            [Self.initialized, Self.loaded, Self.resumed, request, Self.refused], after: Self.resolved)
        let choice = CodexAnswer.Choice(prompt: .command("touch /tmp/probe"), reply: .acceptAlways)

        #expect(await Self.deliver(choice, socket) == .delivered)
        let decision = try #require(try await Self.replies(socket).first?["decision"] as? [String: [String: [String]]])
        #expect(decision == ["acceptWithExecpolicyAmendment": ["execpolicy_amendment": ["touch"]]])
    }

    @Test(arguments: [(["notes.md"], true), (["/work/notes.md"], true), (["other.md"], false)])
    func aFileChangeIsMatchedByItsPaths(destinations: [String], matches: Bool) async throws {
        let resumed =
            #"{"id":3,"result":{"initialTurnsPage":{"data":[{"items":[{"type":"fileChange","id":"call_1","changes":[{"path":"/work/notes.md"}]}]}]}}}"#
        let request =
            #"{"id":0,"method":"item/fileChange/requestApproval","params":{"threadId":"one","itemId":"call_1"}}"#
        let socket = ScriptedWebSocket(
            [Self.initialized, Self.loaded, resumed, request, Self.refused], after: Self.resolved)
        let choice = CodexAnswer.Choice(prompt: .edit(destinations), reply: .acceptForSession)

        #expect(await Self.deliver(choice, socket) == (matches ? .delivered : .absent))
        #expect(try await Self.replies(socket).count == (matches ? 1 : 0))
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

    @Test func declineOptionsAreDistinguishedByShortcut() throws {
        let screen = ScreenFixture.synthetic([
            "  " + SGR.bold + "Would you like to run the following command?" + SGR.reset,
            "",
            "  $ touch /tmp/probe",
            "",
            SGR.bold + SGR.reverse + "› 1. Yes, proceed (y)" + String(repeating: " ", count: 30) + SGR.reset,
            "  2. No, continue without running it (d)",
            "  3. No, and tell Codex what to do differently (" + SGR.bold + "esc" + SGR.reset + ")",
            "",
            CodexRows.approvalFooter,
        ])
        let dialog = try #require(CodexDialogParser.parse(screen).dialog)

        #expect(CodexAnswer.choice(.choose(ordinal: 1), on: dialog)?.reply == .accept)
        #expect(CodexAnswer.choice(.choose(ordinal: 2), on: dialog)?.reply == .decline)
        #expect(CodexAnswer.choice(.choose(ordinal: 3), on: dialog)?.reply == .cancel)

        let unknownShortcutScreen = ScreenFixture.synthetic([
            "  " + SGR.bold + "Would you like to run the following command?" + SGR.reset,
            "",
            "  $ touch /tmp/probe",
            "",
            SGR.bold + SGR.reverse + "› 1. Yes, proceed (y)" + String(repeating: " ", count: 30) + SGR.reset,
            "  2. No, continue without running it",
            "",
            CodexRows.approvalFooter,
        ])
        let unknownShortcutDialog = try #require(CodexDialogParser.parse(unknownShortcutScreen).dialog)

        #expect(CodexAnswer.choice(.choose(ordinal: 2), on: unknownShortcutDialog) == nil)
    }

    @Test func aDeclineSendsDeclineWhenOffered() async throws {
        let request =
            #"{"id":0,"method":"item/commandExecution/requestApproval","params":{"command":"touch /tmp/probe","availableDecisions":["accept","decline","cancel"]}}"#
        let socket = ScriptedWebSocket(
            [Self.initialized, Self.loaded, Self.resumed, request, Self.refused], after: Self.resolved)
        let choice = CodexAnswer.Choice(prompt: .command("touch /tmp/probe"), reply: .decline)

        #expect(await Self.deliver(choice, socket) == .delivered)
        #expect(try await Self.replies(socket).first?["decision"] as? String == "decline")
    }

    @Test(arguments: [
        #"{"id":0,"method":"item/commandExecution/requestApproval","params":{"command":"touch /tmp/probe","availableDecisions":["accept","cancel"]}}"#,
        #"{"id":0,"method":"item/commandExecution/requestApproval","params":{"command":"touch /tmp/probe"}}"#,
    ])
    func aDeclineIsLeftToTheKeysWhenNotOffered(request: String) async throws {
        let socket = ScriptedWebSocket(
            [Self.initialized, Self.loaded, Self.resumed, request, Self.refused], after: Self.resolved)
        let choice = CodexAnswer.Choice(prompt: .command("touch /tmp/probe"), reply: .decline)

        #expect(await Self.deliver(choice, socket) == .absent)
        #expect(try await Self.replies(socket).isEmpty)
    }

    @Test func aFileChangeCanBeDeclined() async throws {
        let resumed =
            #"{"id":3,"result":{"initialTurnsPage":{"data":[{"items":[{"type":"fileChange","id":"call_1","changes":[{"path":"/work/notes.md"}]}]}]}}}"#
        let request =
            #"{"id":0,"method":"item/fileChange/requestApproval","params":{"threadId":"one","itemId":"call_1"}}"#
        let socket = ScriptedWebSocket(
            [Self.initialized, Self.loaded, resumed, request, Self.refused], after: Self.resolved)
        let choice = CodexAnswer.Choice(prompt: .edit(["notes.md"]), reply: .decline)

        #expect(await Self.deliver(choice, socket) == .delivered)
        #expect(try await Self.replies(socket).first?["decision"] as? String == "decline")
    }

    @Test(arguments: [
        (["/work/a.txt", "/tmp/k9-moved.txt"], true),
        (["a.txt", "/tmp/k9-moved.txt"], true),
        (["/work/a.txt"], false),
    ])
    func aFileChangeMoveMatchesBothSourceAndDestination(destinations: [String], matches: Bool) async throws {
        let resumed =
            #"{"id":3,"result":{"initialTurnsPage":{"data":[{"items":[{"type":"fileChange","id":"call_1","changes":[{"path":"/work/a.txt","kind":{"type":"update","move_path":"/tmp/k9-moved.txt"}}]}]}]}}}"#
        let request =
            #"{"id":0,"method":"item/fileChange/requestApproval","params":{"threadId":"one","itemId":"call_1"}}"#
        let socket = ScriptedWebSocket(
            [Self.initialized, Self.loaded, resumed, request, Self.refused], after: Self.resolved)
        let choice = CodexAnswer.Choice(prompt: .edit(destinations), reply: .accept)

        #expect(await Self.deliver(choice, socket) == (matches ? .delivered : .absent))
    }

    @Test func aNamedRequestAnswersOnlyItsOwnThreadAndRequestID() async throws {
        let oneRequest =
            #"{"id":7,"method":"item/commandExecution/requestApproval","params":{"threadId":"one","command":"touch /tmp/probe"}}"#
        let twoRequest =
            #"{"id":8,"method":"item/commandExecution/requestApproval","params":{"threadId":"two","command":"touch /tmp/probe"}}"#
        let resolved = #"{"method":"serverRequest/resolved","params":{"threadId":"one","requestId":7}}"#
        let socket = ScriptedWebSocket(
            [Self.initialized, Self.loaded, Self.resumed, oneRequest, twoRequest], after: resolved)
        let choice = CodexAnswer.Choice(prompt: .command("touch /tmp/probe"), reply: .accept, requestName: "one#7")

        #expect(await Self.deliver(choice, socket) == .delivered)
        let sent = await socket.sent.compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        let answer = try #require(sent.first { $0["result"] != nil })
        #expect(answer["id"] as? Int == 7)
    }

    @Test func aStaleNamedRequestNeverApprovesAnotherThreadOrNewerRequest() async throws {
        let otherThread =
            #"{"id":7,"method":"item/commandExecution/requestApproval","params":{"threadId":"two","command":"touch /tmp/probe"}}"#
        let newerID =
            #"{"id":8,"method":"item/commandExecution/requestApproval","params":{"threadId":"one","command":"touch /tmp/probe"}}"#
        let socket = ScriptedWebSocket([Self.initialized, Self.loaded, Self.resumed, otherThread, newerID])
        let choice = CodexAnswer.Choice(prompt: .command("touch /tmp/probe"), reply: .accept, requestName: "one#7")

        #expect(await Self.deliver(choice, socket) == .absent)
        #expect(try await Self.replies(socket).isEmpty)
    }
}

private actor ScriptedWebSocket: HostWebSocket {
    private var incoming: [String]
    private let confirmation: String?
    private let trigger: String
    private let backgroundNotification: String?
    private(set) var sent: [String] = []
    private(set) var closed = false

    init(
        _ incoming: [String], after confirmation: String? = nil, trigger: String = "\"result\"",
        backgroundNotification: String? = nil
    ) {
        self.incoming = incoming
        self.confirmation = confirmation
        self.trigger = trigger
        self.backgroundNotification = backgroundNotification
    }

    func send(_ text: String) {
        sent.append(text)
        if let confirmation, text.contains(trigger) { incoming.append(confirmation) }
    }

    func receive() async throws -> String {
        while incoming.isEmpty {
            if backgroundNotification == nil,
                confirmation == nil || sent.contains(where: { $0.contains(trigger) }) {
                throw CancellationError()
            }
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
