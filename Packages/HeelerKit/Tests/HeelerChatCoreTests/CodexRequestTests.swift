import Foundation
import Testing

@testable import HeelerCore
@testable import HeelerChatCore

private actor RequestSocket: HostWebSocket {
    private var incoming: [String]
    private(set) var sent: [String] = []
    private(set) var closed = false

    init(_ incoming: [String]) {
        self.incoming = incoming
    }

    func send(_ text: String) {
        sent.append(text)
    }

    func receive() throws -> String {
        guard !incoming.isEmpty else { throw CancellationError() }
        return incoming.removeFirst()
    }

    func close() {
        closed = true
    }

    var methods: [String] {
        sent.compactMap { line in
            ((try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any])?["method"] as? String
        }
    }

    var answers: [String] {
        sent.filter { $0.contains("\"result\"") }
    }
}

@Suite("Codex requests read from the shared server")
struct CodexRequestTests {
    private static let initialized = #"{"id":1,"result":{}}"#
    private static let resumed = #"{"id":3,"result":{"thread":{"id":"one"}}}"#
    private static let command =
        #"{"id":0,"method":"item/commandExecution/requestApproval","params":{"threadId":"one","itemId":"call_1","command":"touch /tmp/probe","availableDecisions":["accept","cancel"]}}"#
    private static let question =
        #"{"id":5,"method":"item/tool/requestUserInput","params":{"threadId":"one","itemId":"call_2","questions":[{"id":"size","question":"Which size range?","options":[{"label":"Small"},{"label":"Large"}]}]}}"#

    private static func read(_ status: String) -> String {
        #"{"id":2,"result":{"thread":{"id":"one","status":\#(status)}}}"#
    }

    private static let approval = read(#"{"type":"active","activeFlags":["waitingOnApproval"]}"#)

    private static func open(_ socket: RequestSocket, thread: String = "one") async throws -> [AgentRequest.Open] {
        try await CodexRequest.open(thread: thread, over: socket, wait: .seconds(5), settle: .milliseconds(100))
    }

    @Test func aFlaggedThreadGivesItsOpenRequestAndNothingIsAnswered() async throws {
        let socket = RequestSocket([Self.initialized, Self.approval, Self.resumed, Self.command])

        let open = try await Self.open(socket)

        #expect(open.map(\.name) == ["one#0"])
        #expect(await socket.methods == ["initialize", "initialized", "thread/read", "thread/resume"])
        #expect(await socket.answers.isEmpty)
        #expect(await socket.closed)
    }

    @Test(arguments: [
        #"{"type":"idle"}"#, #"{"type":"notLoaded"}"#, #"{"type":"active","activeFlags":[]}"#,
        #"{"type":"systemError"}"#,
    ])
    func aThreadWithoutTheFlagIsNotResumed(status: String) async throws {
        let socket = RequestSocket([Self.initialized, Self.read(status), Self.resumed, Self.command])

        let open = try await Self.open(socket)

        #expect(open.isEmpty)
        #expect(await socket.methods == ["initialize", "initialized", "thread/read"])
    }

    @Test func aThreadWaitingOnAnAnswerIsResumedToo() async throws {
        let waiting = Self.read(#"{"type":"active","activeFlags":["waitingOnUserInput"]}"#)
        let socket = RequestSocket([Self.initialized, waiting, Self.resumed, Self.question])

        #expect(try await Self.open(socket).map(\.name) == ["one#5"])
    }

    @Test func aThreadTheServerRefusesToReadHasNoRequest() async throws {
        let refused = #"{"id":2,"error":{"code":-32600,"message":"thread not found"}}"#
        let socket = RequestSocket([Self.initialized, refused, Self.resumed, Self.command])

        #expect(try await Self.open(socket).isEmpty)
        #expect(await socket.methods.contains("thread/resume") == false)
    }

    @Test func aResumeTheServerRefusesHasNoRequest() async throws {
        let refused = #"{"id":3,"error":{"code":-32600,"message":"no rollout found"}}"#
        let socket = RequestSocket([Self.initialized, Self.approval, refused, Self.command])

        #expect(try await Self.open(socket).isEmpty)
    }

    @Test func aRequestTheServerResolvedIsNotOpen() async throws {
        let resolved = #"{"method":"serverRequest/resolved","params":{"threadId":"one","requestId":0}}"#
        let socket = RequestSocket([Self.initialized, Self.approval, Self.resumed, Self.command, resolved])

        #expect(try await Self.open(socket).isEmpty)
    }

    @Test func aRequestOfAnotherThreadIsNotThisThreads() async throws {
        let other = Self.command.replacingOccurrences(of: #""threadId":"one""#, with: #""threadId":"two""#)
        let socket = RequestSocket([Self.initialized, Self.approval, Self.resumed, other])

        #expect(try await Self.open(socket).isEmpty)
    }

    @Test func aFileChangeCarriesTheItsPathsFromTheResume() async throws {
        let resumed =
            #"{"id":3,"result":{"initialTurnsPage":{"data":[{"items":[{"type":"fileChange","id":"call_1","changes":[{"path":"/work/notes.md"}]}]}]}}}"#
        let edit =
            #"{"id":0,"method":"item/fileChange/requestApproval","params":{"threadId":"one","itemId":"call_1"}}"#
        let socket = RequestSocket([Self.initialized, Self.approval, resumed, edit])

        let open = try #require(try await Self.open(socket).first)

        let body = try #require(try JSONSerialization.jsonObject(with: open.input) as? [String: Any])
        #expect(body["paths"] as? [String] == ["/work/notes.md"])
    }

    @Test func aServerThatDoesNotAnswerIsNotAnAnswerOfNoRequest() async {
        let socket = RequestSocket([])

        await #expect(throws: CancellationError.self) { _ = try await Self.open(socket) }
        #expect(await socket.closed)
    }
}

@Suite("Codex request cards")
struct CodexRequestCardTests {
    private static func open(
        _ method: String, _ params: [String: Any], paths: [String]? = nil, id: Int = 0
    ) -> AgentRequest.Open {
        var body: [String: Any] = ["thread": "one", "request": ["id": id, "method": method, "params": params]]
        if let paths { body["paths"] = paths }
        return AgentRequest.Open(name: "one#\(id)", input: (try? JSONSerialization.data(withJSONObject: body)) ?? Data())
    }

    private static let command = "item/commandExecution/requestApproval"
    private static let edit = "item/fileChange/requestApproval"
    private static let ask = "item/tool/requestUserInput"
    private static var rule: [String: Any] { ["acceptWithExecpolicyAmendment": ["execpolicy_amendment": ["touch"]]] }

    private static func size(_ extra: [String: Any] = [:]) -> [String: Any] {
        let question: [String: Any] = [
            "id": "size", "question": "Which size range?", "isOther": true,
            "options": [["label": "Small", "description": "A few"], ["label": "Large"]],
        ]
        return ["questions": [question.merging(extra) { _, new in new }]]
    }

    private static func choice(
        _ prompt: CodexAnswer.Choice.Prompt, _ reply: CodexAnswer.Choice.Reply
    ) -> CodexAnswer.Choice {
        CodexAnswer.Choice(prompt: prompt, reply: reply)
    }

    private static func dialog(_ request: AgentRequest.Open) throws -> BlockedDialog {
        try #require(CodexRequestCard.built(from: request)).dialog
    }

    @Test func aCommandCardAnswersAsTheScreensDoes() throws {
        let built = try #require(
            CodexRequestCard.built(
                from: Self.open(
                    Self.command,
                    [
                        "command": "/bin/bash -lc 'touch /tmp/probe'", "reason": "Needs to write",
                        "commandActions": [["command": "touch /tmp/probe"]],
                        "availableDecisions": ["accept", Self.rule, "cancel"],
                    ])))
        let dialog = built.dialog

        #expect(dialog.kind == .codexExec)
        #expect(dialog.subject.command == "touch /tmp/probe")
        #expect(dialog.subject.reason == "Needs to write")
        #expect(dialog.options.map(\.role) == [.approve, .approvePersistent, .decline])
        #expect(built.request.entryID.rawValue == "request:one#0")
        let command = CodexAnswer.Choice.Prompt.command("touch /tmp/probe")
        #expect(CodexAnswer.choice(.choose(ordinal: 1), on: dialog) == Self.choice(command, .accept))
        #expect(CodexAnswer.choice(.choose(ordinal: 2), on: dialog) == Self.choice(command, .acceptAlways))
        #expect(CodexAnswer.choice(.choose(ordinal: 3), on: dialog) == Self.choice(command, .cancel))
    }

    @Test func aCommandCardOffersOnlyWhatTheServerOffers() throws {
        let plain = try Self.dialog(Self.open(Self.command, ["command": "ls", "availableDecisions": ["accept", "cancel"]]))
        let more = try Self.dialog(
            Self.open(
                Self.command, ["command": "ls", "availableDecisions": ["accept", "acceptForSession", "decline", "cancel"]]))

        #expect(plain.options.map(\.shortcut) == ["y", "esc"])
        #expect(more.options.map(\.shortcut) == ["y", "a", "d", "esc"])
        #expect(CodexAnswer.choice(.choose(ordinal: 2), on: more)?.reply == .acceptForSession)
        #expect(CodexAnswer.choice(.choose(ordinal: 3), on: more)?.reply == .decline)
    }

    @Test func aNetworkApprovalGetsNoCardForItsAnswerIsNotSentAsData() {
        let network = Self.open(Self.command, ["command": "curl example.com", "networkApprovalContext": ["host": "example.com"]])

        #expect(CodexRequestCard.built(from: network) == nil)
    }

    @Test func anEditCardNamesItsFilesAndAnswersAsTheScreensDoes() throws {
        let built = try #require(
            CodexRequestCard.built(from: Self.open(Self.edit, ["itemId": "call_1"], paths: ["/work/notes.md"])))

        #expect(built.dialog.kind == .codexPatch)
        #expect(built.dialog.subject.destinations == ["/work/notes.md"])
        let edit = CodexAnswer.Choice.Prompt.edit(["/work/notes.md"])
        #expect(CodexAnswer.choice(.choose(ordinal: 1), on: built.dialog) == Self.choice(edit, .accept))
        #expect(CodexAnswer.choice(.choose(ordinal: 2), on: built.dialog) == Self.choice(edit, .acceptForSession))
    }

    @Test func anEditWhoseFilesAreUnknownGetsNoCard() {
        #expect(CodexRequestCard.built(from: Self.open(Self.edit, ["itemId": "call_1"])) == nil)
    }

    @Test func aQuestionCardAnswersWithAnOptionOrANote() throws {
        let built = try #require(CodexRequestCard.built(from: Self.open(Self.ask, Self.size())))
        let dialog = built.dialog

        #expect(dialog.kind == .codexQuestion)
        #expect(dialog.progress == "Question 1/1")
        #expect(dialog.options.map(\.label) == ["Small", "Large", "None of the above"])
        #expect(dialog.options.map(\.role) == [.answer, .answer, .otherText])
        #expect(dialog.options.first?.detail == "A few")
        let question = CodexAnswer.Choice.Prompt.question("Which size range?")
        #expect(CodexAnswer.choice(.choose(ordinal: 2), on: dialog) == Self.choice(question, .option("Large")))
        #expect(
            CodexAnswer.choice(.respond(ordinal: 3, text: "mine"), on: dialog) == Self.choice(question, .note("mine")))
    }

    @Test func aQuestionThatTakesNoOtherAnswerHasNoNoteOption() throws {
        let dialog = try Self.dialog(Self.open(Self.ask, Self.size(["isOther": false])))

        #expect(dialog.options.map(\.label) == ["Small", "Large"])
    }

    @Test func requestsTheCardCannotAnswerOrShowWellGetNoCard() {
        let two: [String: Any] = [
            "questions": [
                ["id": "a", "question": "One?", "options": [["label": "Yes"]]],
                ["id": "b", "question": "Two?", "options": [["label": "Yes"]]],
            ]
        ]
        let free: [String: Any] = ["questions": [["id": "a", "question": "Name?"]]]

        #expect(CodexRequestCard.built(from: Self.open(Self.ask, two)) == nil)
        #expect(CodexRequestCard.built(from: Self.open(Self.ask, Self.size(["isSecret": true]))) == nil)
        #expect(CodexRequestCard.built(from: Self.open(Self.ask, free)) == nil)
        let unnamed: [String: Any] = ["questions": [["question": "Name?", "options": [["label": "Yes"]]]]]
        #expect(CodexRequestCard.built(from: Self.open(Self.ask, unnamed)) == nil)
        #expect(CodexRequestCard.built(from: Self.open("item/permissions/requestApproval", ["reason": "Network"])) == nil)
        #expect(CodexRequestCard.built(from: Self.open("mcpServer/elicitation/request", ["message": "Sign in"])) == nil)
        #expect(CodexRequestCard.built(from: AgentRequest.Open(name: "one#0", input: Data("not json".utf8))) == nil)
    }

    @Test func theSameRequestBuildsTheSameCard() throws {
        let one = Self.open(Self.command, ["command": "ls"])

        #expect(try Self.dialog(one).fingerprint == Self.dialog(one).fingerprint)
    }
}
