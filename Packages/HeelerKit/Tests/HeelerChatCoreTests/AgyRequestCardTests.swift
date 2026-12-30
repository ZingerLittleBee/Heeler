import Foundation
import Testing

import HeelerCore
@testable import HeelerChatCore

@Suite("Antigravity CLI cards built from the Agent's own request")
struct AgyRequestCardTests {
    static func open(
        cascade: String = "root", step: Int = 3, kind: String = "permission", action: String = "command",
        target: String = "npm test", tool: String = "run_command", isCut: Bool = false,
        arguments: [String: Any]? = nil, argumentsAreCut: Bool = false, exists: Bool? = nil,
        questions: [[String: Any]]? = nil
    ) -> AgentRequest.Open {
        var object: [String: Any] = [
            "cascade": cascade, "trajectory": "traj", "step": step, "kind": kind, "tool": tool, "action": action,
            "target": target, "isCut": isCut, "mark": "m", "waited": 1.0, "argumentsAreCut": argumentsAreCut,
        ]
        if let arguments { object["arguments"] = arguments }
        if let exists { object["exists"] = exists }
        if let questions { object["questions"] = questions }
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
        return AgentRequest.Open(name: "\(cascade).\(step).m", input: data)
    }

    static func question(
        _ text: String = "Which fruit?", options: [String] = ["apple", "(Recommended) banana"], multi: Bool = false
    ) -> [String: Any] {
        ["question": text, "options": options, "multi": multi]
    }

    @Test func aCommandBecomesTheDialogTheScreenWouldGive() throws {
        let built = try #require(AgyRequestCard.built(from: Self.open()))

        #expect(built.name == "root.3.m")
        #expect(built.dialog.kind == .agyCommand)
        #expect(built.dialog.subject.command == "npm test")
        #expect(built.dialog.options.map(\.role) == [.approve, .decline])
        #expect(built.request.kind == .command)
        #expect(built.request.summary == "npm test")
        #expect(AgentRequest.name(of: built.request) == "root.3.m")
        #expect(AgyAnswer.request(.choose(ordinal: 1), on: built.dialog) == .command("npm test", allow: true))
        #expect(AgyAnswer.request(.choose(ordinal: 2), on: built.dialog) == .command("npm test", allow: false))
    }

    @Test func aCutOrEmptyTargetGetsNoCard() {
        #expect(AgyRequestCard.built(from: Self.open(isCut: true)) == nil)
        #expect(AgyRequestCard.built(from: Self.open(target: "")) == nil)
        #expect(AgyRequestCard.built(from: Self.open(action: "read_file")) == nil)
        #expect(AgyRequestCard.built(from: Self.open(kind: "other", action: "")) == nil)
    }

    @Test func aNewFileAndAnEditAreToldApartAndShowTheirChange() throws {
        let create = Self.open(
            action: "write_file", target: "/work/notes.txt", tool: "write_to_file",
            arguments: ["TargetFile": "/work/notes.txt", "CodeContent": "alpha\nbeta\n"], exists: false)
        let built = try #require(AgyRequestCard.built(from: create))
        #expect(built.dialog.kind == .agyFileCreate)
        #expect(built.dialog.subject.filePath == "/work/notes.txt")
        #expect(Array(built.dialog.body.prefix(3)) == ["/work/notes.txt", "1  +  alpha", "2  +  beta"])
        #expect(built.request.fileChanges != nil)
        #expect(AgyAnswer.request(.choose(ordinal: 1), on: built.dialog) == .file("/work/notes.txt", allow: true))

        let overwrite = Self.open(
            action: "write_file", target: "/work/notes.txt", tool: "write_to_file",
            arguments: ["TargetFile": "/work/notes.txt", "CodeContent": "alpha\n"], exists: true)
        #expect(AgyRequestCard.built(from: overwrite)?.dialog.kind == .agyFileEdit)

        let edit = Self.open(
            action: "write_file", target: "/work/notes.txt", tool: "edit_file",
            arguments: ["TargetFile": "/work/notes.txt", "Target": "beta", "Replacement": "gamma", "StartLine": 2],
            exists: true)
        let edited = try #require(AgyRequestCard.built(from: edit))
        #expect(edited.dialog.kind == .agyFileEdit)
        #expect(edited.dialog.body.first == "/work/notes.txt")
        #expect(edited.dialog.body.count > 1)
    }

    @Test func aFileChangeTheRequestDoesNotGiveWholeGetsNoCard() {
        let arguments: [String: Any] = ["TargetFile": "/work/notes.txt", "CodeContent": "alpha\n"]
        #expect(
            AgyRequestCard.built(
                from: Self.open(action: "write_file", target: "/work/notes.txt", tool: "write_to_file")) == nil)
        #expect(
            AgyRequestCard.built(
                from: Self.open(
                    action: "write_file", target: "/work/notes.txt", tool: "write_to_file", arguments: arguments,
                    argumentsAreCut: true)) == nil)
        #expect(
            AgyRequestCard.built(
                from: Self.open(
                    action: "write_file", target: "/work/notes.txt", tool: "mystery_tool", arguments: arguments)) == nil)
    }

    @Test func aQuestionKeepsItsOptionsRecommendationAndWriteIn() throws {
        let built = try #require(
            AgyRequestCard.built(
                from: Self.open(kind: "question", action: "", target: "Which fruit?", tool: "ask_question", questions: [Self.question()])))

        #expect(built.dialog.kind == .agyQuestion)
        #expect(built.dialog.progress == "Question 1/1")
        #expect(built.dialog.subject.question == "Which fruit?")
        #expect(built.dialog.options.map(\.label) == ["apple", "banana", "Write-in..."])
        #expect(built.dialog.options.map(\.role) == [.answer, .answer, .otherText])
        #expect(built.dialog.options[1].detail == String(localized: "Recommended"))
        #expect(built.request.questions.map(\.text) == ["Which fruit?"])
        #expect(built.request.questions.first?.recommendedIndex == 1)
        #expect(
            AgyAnswer.request(.choose(ordinal: 2), on: built.dialog)
                == .questions([AgyAnswer.Question(text: "Which fruit?", selected: [1])]))
        #expect(
            AgyAnswer.request(.respond(ordinal: 3, text: "kiwi"), on: built.dialog)
                == .questions([AgyAnswer.Question(text: "Which fruit?", selected: [], typed: "kiwi")]))
    }

    @Test func aMultiSelectQuestionSendsItsPicks() throws {
        let built = try #require(
            AgyRequestCard.built(
                from: Self.open(
                    kind: "question", action: "", target: "Which fruit?", tool: "ask_question",
                    questions: [Self.question(options: ["apple", "banana", "cherry"], multi: true)])))

        #expect(built.dialog.options.prefix(3).map(\.isChecked) == [false, false, false])
        #expect(
            AgyAnswer.request(.submitSelection([1, 3], text: nil), on: built.dialog)
                == .questions([AgyAnswer.Question(text: "Which fruit?", selected: [0, 2])]))
    }

    @Test func severalQuestionsMakeAFormOnTheirFirstPage() throws {
        let built = try #require(
            AgyRequestCard.built(
                from: Self.open(
                    kind: "question", action: "", target: "Which fruit?\nWhich size?", tool: "ask_question",
                    questions: [Self.question(), Self.question("Which size?", options: ["small", "large"])])))

        #expect(built.dialog.progress == "Question 1/2")
        let form = try #require(QuestionForm(card: BlockedCard(dialog: built.dialog, request: built.request)))
        #expect(form.questions.map(\.text) == ["Which fruit?", "Which size?"])
        #expect(
            AgyAnswer.request(questions: form.questions.map(\.text), answers: [.option(0), .option(1)])
                == .questions([
                    AgyAnswer.Question(text: "Which fruit?", selected: [0]),
                    AgyAnswer.Question(text: "Which size?", selected: [1]),
                ]))
    }

    @Test func aQuestionWithoutItsOptionsGetsNoCard() {
        let open = Self.open(kind: "question", action: "", target: "Which fruit?", tool: "ask_question")
        #expect(AgyRequestCard.built(from: open) == nil)
        let empty = Self.open(
            kind: "question", action: "", target: "Which fruit?", tool: "ask_question",
            questions: [Self.question(options: [])])
        #expect(AgyRequestCard.built(from: empty) == nil)
    }

    @Test func aRequestIsTheConversationsOwnOnlyWhenItsCascadeIsTheOneAsked() {
        let own = Self.open(cascade: "root")
        let member = Self.open(cascade: "member-1")
        let dialect = AgyRequestRead.dialect

        #expect(dialect.asked(in: [own, member], conversation: "root") == [own])
        #expect(dialect.asked(in: [own, member], conversation: nil).isEmpty)
        #expect(dialect.asked(in: [own, member], conversation: "other").isEmpty)
        #expect(ClaudeAnswer.dialect.asked(in: [own], conversation: nil) == [own])
    }

    @Test func theScriptsReplyIsReadLineByLine() {
        let reply = """
            HEELER_AGY_REQUEST root.3.abcd1234
            {"cascade":"root"}
            HEELER_AGY_OPEN 4242
            HEELER_AGY_OPEN nope
            """
        #expect(AgyRequestRead.waiting(stdout: reply).map(\.name) == ["root.3.abcd1234"])
        #expect(AgyRequestRead.openProcessIDs(stdout: reply) == [4242])
        #expect(!AgyRequestRead.isOff(stdout: reply))
        #expect(!AgyRequestRead.isUnreadable(stdout: reply))
        #expect(AgyRequestRead.isOff(stdout: "HEELER_AGY_ABSENT\n"))
        #expect(AgyRequestRead.isUnreadable(stdout: "HEELER_AGY_OPEN 1\nHEELER_AGY_UNREAD\n"))
        #expect(AgyRequestRead.waiting(stdout: "HEELER_AGY_REQUEST root.3.x\n").isEmpty)
    }

    @Test func aCommandAndFileCardEscapeHiddenCharactersWhileSendingRawTarget() throws {
        let rawCommand = "echo \u{202E}txt.exe\u{200B}"
        let expectedCommand = AgyMemberApproval.shown(rawCommand)
        let commandCard = try #require(AgyRequestCard.built(from: Self.open(target: rawCommand)))
        #expect(expectedCommand == "echo \\u{202E}txt.exe\\u{200B}")
        #expect(commandCard.dialog.body == [expectedCommand])
        #expect(commandCard.dialog.subject.command == expectedCommand)
        #expect(commandCard.request.summary == expectedCommand)
        #expect(BlockedRequestMatch.agyRequest(on: commandCard.dialog, call: commandCard.request) == expectedCommand)
        #expect(AgyAnswer.request(.choose(ordinal: 1), on: commandCard.dialog) == .command(rawCommand, allow: true))
        #expect(
            commandCard.agyTarget == AgyAnswer.Target(cascade: "root", trajectory: "traj", step: 3, mark: "m"))

        let rawPath = "/work/\u{202E}notes\u{200B}.sh"
        let expectedPath = AgyMemberApproval.shown(rawPath)
        let fileOpen = Self.open(
            step: 4, action: "write_file", target: rawPath, tool: "edit_file",
            arguments: [
                "TargetFile": rawPath,
                "Target": "echo ok",
                "Replacement": "echo \u{202E}evil\u{200B}",
                "StartLine": 1,
            ], exists: true)
        let fileCard = try #require(AgyRequestCard.built(from: fileOpen))
        #expect(fileCard.dialog.subject.filePath == expectedPath)
        #expect(fileCard.request.summary == expectedPath)
        #expect(BlockedRequestMatch.agyRequest(on: fileCard.dialog, call: fileCard.request) == expectedPath)
        #expect(fileCard.dialog.body.first == expectedPath)
        let changeRows = BlockedRequestMatch.agyChanges(on: fileCard.dialog, call: fileCard.request)
        #expect(changeRows.contains { $0.contains("\\u{202E}evil\\u{200B}") })
        #expect(changeRows.allSatisfy { !$0.contains("\u{202E}") && !$0.contains("\u{200B}") })
        #expect(AgyAnswer.request(.choose(ordinal: 1), on: fileCard.dialog) == .file(rawPath, allow: true))
        #expect(fileCard.agyTarget == AgyAnswer.Target(cascade: "root", trajectory: "traj", step: 4, mark: "m"))
    }

    @Test func theMemberReaderStillBuildsItsScriptFromTheSharedParts() {
        let script = String(
            decoding: AgyMemberApproval.readScript(processIDs: [1], cascades: ["a"], watching: []), as: UTF8.self)
        #expect(script.contains("def described(cascade, trajectory, index, step, wants):"))
        #expect(script.contains(#"done("MEMBERS_NO_SERVER")"#))
        #expect(script.contains("def asked(step):"))
    }
}
