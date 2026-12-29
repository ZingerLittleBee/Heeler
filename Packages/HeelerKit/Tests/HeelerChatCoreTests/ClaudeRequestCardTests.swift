import Foundation
import Testing

@testable import HeelerCore
@testable import HeelerChatCore
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport

@Suite("Claude Code request cards")
struct ClaudeRequestCardTests {
    static func waiting(_ name: String = "10.20", tool: String, input: [String: Any]) -> ClaudeAnswer.Waiting {
        let object: [String: Any] = ["hook_event_name": "PermissionRequest", "tool_name": tool, "tool_input": input]
        return ClaudeAnswer.Waiting(name: name, input: (try? JSONSerialization.data(withJSONObject: object)) ?? Data())
    }

    static func question(multiSelect: Bool = false, text: String = "Which color do you pick?") -> [String: Any] {
        [
            "question": text, "header": "Pick", "multiSelect": multiSelect,
            "options": [
                ["label": "Red", "description": "Choose Red"], ["label": "Green", "description": "Choose Green"],
                ["label": "Blue", "description": "Choose Blue"],
            ],
        ]
    }

    @Test func aSingleSelectQuestionBecomesAQuestionCard() throws {
        let built = try #require(
            ClaudeRequestCard.built(from: Self.waiting(tool: "AskUserQuestion", input: ["questions": [Self.question()]])))
        #expect(built.name == "10.20")
        #expect(built.dialog.kind == .claudeQuestion)
        #expect(built.dialog.title == "Which color do you pick?")
        #expect(built.dialog.progress == "Pick")
        #expect(built.dialog.options.map(\.label) == ["Red", "Green", "Blue", "Type something else"])
        #expect(built.dialog.options.map(\.role) == [.answer, .answer, .answer, .otherText])
        #expect(built.dialog.options.map(\.detail).prefix(3) == ["Choose Red", "Choose Green", "Choose Blue"])
        #expect(!built.dialog.isMultiSelect)
        #expect(built.request.toolName == "AskUserQuestion")
        #expect(built.request.questions.count == 1)
    }

    @Test func aMultiSelectQuestionGetsItsSubmitButton() throws {
        let built = try #require(
            ClaudeRequestCard.built(
                from: Self.waiting(tool: "AskUserQuestion", input: ["questions": [Self.question(multiSelect: true)]])))
        #expect(built.dialog.isMultiSelect)
        #expect(built.dialog.options.map(\.role) == [.answer, .answer, .answer, .otherText, .next])
        #expect(built.dialog.options.last?.label == "Submit")
        #expect(built.dialog.options.prefix(4).allSatisfy { $0.isChecked == false })
    }

    @Test func severalQuestionsMakeTheFirstPageOfAForm() throws {
        let second = Self.question(text: "Which size?")
        let built = try #require(
            ClaudeRequestCard.built(
                from: Self.waiting(tool: "AskUserQuestion", input: ["questions": [Self.question(), second]])))
        let card = BlockedCard(dialog: built.dialog, request: built.request)
        let form = try #require(QuestionForm(card: card))
        #expect(form.questions.count == 2)
        #expect(built.dialog.subject.questionHeaders == ["Pick", "Pick"])
    }

    @Test func theCardsFingerprintIsTheScreensForTheSameQuestion() throws {
        let screen = try ScreenFixture.screen("claude-51-ask-multiselect-checked")
        let read = try #require(ClaudeDialogParser.parse(screen).dialog)
        let built = try #require(
            ClaudeRequestCard.built(
                from: Self.waiting(tool: "AskUserQuestion", input: ["questions": [Self.question(multiSelect: true)]])))
        #expect(built.dialog.fingerprint.matches(read.fingerprint))
    }

    @Test func aBashPermissionBecomesAYesNoCard() throws {
        let built = try #require(
            ClaudeRequestCard.built(
                from: Self.waiting(tool: "Bash", input: ["command": "touch 'a b'", "description": "Make a file"])))
        #expect(built.dialog.kind == .claudeBash)
        #expect(built.dialog.options.map(\.role) == [.approve, .decline])
        #expect(built.request.summary == "touch 'a b'")
        #expect(built.request.detail == "Make a file")
    }

    @Test func aPlanApprovalOffersTheDecisionsTheHookTakes() throws {
        let built = try #require(
            ClaudeRequestCard.built(from: Self.waiting(tool: "ExitPlanMode", input: ["plan": "# Plan\n- one"])))
        #expect(built.dialog.kind == .claudePlan)
        #expect(built.request.summary == "# Plan\n- one")
        let plan = built.request
        let approvals = built.dialog.options.filter { [.approve, .approveModeSwitch].contains($0.role) }
        let choices = approvals.map { ClaudeAnswer.choice(.choose(ordinal: $0.ordinal), on: built.dialog, request: plan) }
        #expect(choices.contains(.approvePlan(mode: "default")) && choices.contains(.approvePlan(mode: "acceptEdits")))
        let feedback = try #require(built.dialog.options.first { $0.role == .otherText })
        #expect(
            ClaudeAnswer.choice(.respond(ordinal: feedback.ordinal, text: "add a test"), on: built.dialog, request: plan)
                == .revisePlan("add a test"))
    }

    @Test func answersFromTheCardMatchTheWaitingHook() throws {
        let waiting = Self.waiting(tool: "AskUserQuestion", input: ["questions": [Self.question(multiSelect: true)]])
        let built = try #require(ClaudeRequestCard.built(from: waiting))
        let choice = try #require(
            ClaudeAnswer.choice(.submitSelection([1, 3]), on: built.dialog, request: built.request))
        #expect(choice == .answers(["Red, Blue"]))
        #expect(ClaudeAnswer.decision(choice, for: built.request, among: [waiting])?.name == "10.20")
    }

    @Test func toolsTheCardDoesNotBuildAreLeftToTheScreen() {
        #expect(ClaudeRequestCard.built(from: Self.waiting(tool: "Write", input: ["file_path": "/tmp/a", "content": "x"])) == nil)
        #expect(ClaudeRequestCard.built(from: Self.waiting(tool: "WebFetch", input: ["url": "https://example.com"])) == nil)
        #expect(ClaudeRequestCard.built(from: Self.waiting(tool: "Bash", input: ["command": ""])) == nil)
        #expect(ClaudeRequestCard.built(from: Self.waiting(tool: "AskUserQuestion", input: ["questions": []])) == nil)
        #expect(
            ClaudeRequestCard.built(from: ClaudeAnswer.Waiting(name: "1.2", input: Data("not json".utf8))) == nil)
    }

    @Test func aQuestionWithPreviewsAndAPlanWithoutTextStayOnTheScreen() {
        var withPreview = Self.question()
        withPreview["options"] = [["label": "Red", "description": "x", "preview": "```\nred\n```"], ["label": "Blue"]]
        #expect(ClaudeRequestCard.built(from: Self.waiting(tool: "AskUserQuestion", input: ["questions": [withPreview]])) == nil)
        #expect(ClaudeRequestCard.built(from: Self.waiting(tool: "ExitPlanMode", input: [:])) == nil)
        #expect(ClaudeRequestCard.built(from: Self.waiting(tool: "ExitPlanMode", input: ["plan": ""])) == nil)
    }

    @Test func aHostWithoutTheHookIsProbedAgainAfterAWhile() async {
        let clock = ManualClock()
        let availability = ClaudeAnswer.Availability(now: clock.clock.now, retryAfter: .seconds(60))
        #expect(await !availability.skips)
        await availability.noteOff()
        #expect(await availability.skips)
        clock.advance(.seconds(61))
        #expect(await !availability.skips)
    }

    @Test func theFirstBuildableRequestWins() throws {
        let ignored = Self.waiting("1.1", tool: "Write", input: ["file_path": "/tmp/a"])
        let asked = Self.waiting("1.2", tool: "AskUserQuestion", input: ["questions": [Self.question()]])
        #expect(ClaudeRequestCard.first(in: [ignored, asked])?.name == "1.2")
        #expect(ClaudeRequestCard.first(in: []) == nil)
        let later = Self.waiting("1.3", tool: "AskUserQuestion", input: ["questions": [Self.question(text: "Which size?")]])
        #expect(ClaudeRequestCard.first(in: [asked, later], preferring: "1.3")?.name == "1.3")
        #expect(ClaudeRequestCard.first(in: [asked, later], preferring: "9.9")?.name == "1.2")
    }

    @Test func aSubagentRequestCarriesItsSubagentFlag() throws {
        let main = try #require(
            ClaudeRequestCard.built(from: Self.waiting("1.1", tool: "Bash", input: ["command": "echo hi"])))
        #expect(!main.isSubagent)

        let subagentPayload: [String: Any] = [
            "hook_event_name": "PermissionRequest",
            "tool_name": "Bash",
            "agent_id": "agent-sub-1",
            "tool_input": ["command": "echo hi"],
        ]
        let subagentData = try JSONSerialization.data(withJSONObject: subagentPayload)
        let subagent = try #require(
            ClaudeRequestCard.built(from: ClaudeAnswer.Waiting(name: "1.2", input: subagentData)))
        #expect(subagent.isSubagent)
    }
}
