import Foundation
import Testing

@testable import HeelerCore
@testable import HeelerChatCore
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport

@Suite("Oh My Pi requests read from the extension's markers")
struct OmpRequestTests {
    private static let radio = """
        <form><fieldset><legend>Which size?</legend>
        <label><input type="radio" name="size" value="s"> Small</label>
        <label><input type="radio" name="size" value="l"> Large</label></fieldset></form>
        """
    private static let text = #"<form><label>Your name <input type="text" name="name"></label></form>"#
    private static let select = """
        <form><label>Size <select name="size"><option value="s">Small</option><option value="l">Large</option></select></label></form>
        """
    private static let several = """
        <form>
        <fieldset><legend>Which size?</legend>
        <label><input type="radio" name="size" value="s"> Small</label>
        <label><input type="radio" name="size" value="l"> Large</label></fieldset>
        <label>Your name <input type="text" name="name"></label>
        <fieldset><legend>Toppings</legend>
        <label><input type="checkbox" name="top" value="a"> Anchovy</label>
        <label><input type="checkbox" name="top" value="b"> Basil</label></fieldset>
        </form>
        """
    private static let checkboxes = """
        <form><fieldset><legend>Toppings</legend>
        <label><input type="checkbox" name="top" value="a"> Anchovy</label>
        <label><input type="checkbox" name="top" value="b"> Basil</label></fieldset></form>
        """

    private static func marker(
        _ html: String?, kind: String = "form", call: String = "call-1", version: Int = 1, tooLarge: Bool = false
    ) -> AgentRequest.Open {
        var object: [String: Any] = ["v": version, "pid": 4242, "toolCallId": call, "kind": kind]
        if let html { object["html"] = html }
        if tooLarge { object["tooLarge"] = true }
        return AgentRequest.Open(
            name: call, input: (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data())
    }

    @Test func aRadioFormBecomesAnOmpQuestionCard() throws {
        let built = try #require(OmpRequest.card(from: Self.marker(Self.radio)))

        #expect(built.name == "call-1")
        #expect(built.dialog.kind == .ompQuestion)
        #expect(built.dialog.title == "Which size?")
        #expect(built.dialog.options.map(\.label) == ["Small", "Large", "Other (type your own)"])
        #expect(built.dialog.options.map(\.role) == [.answer, .answer, .otherText])
        #expect(built.dialog.program == .omp)
        #expect(built.request.callID == "call-1")
        #expect(built.request.toolName == "ask")
        #expect(built.request.entryID == ChatEntryID("request:call-1"))
        #expect(built.request.questions.map(\.id) == ["size"])
        #expect(built.request.questions.first?.fieldKind == .radio)
        #expect(built.request.questions.first?.options.map(\.value) == ["s", "l"])
    }

    @Test func aTextFormAndASelectFormBecomeCardsToo() throws {
        let text = try #require(OmpRequest.card(from: Self.marker(Self.text)))
        #expect(text.dialog.options.map(\.role) == [.otherText])
        #expect(text.request.questions.first?.fieldKind == .text)

        let select = try #require(OmpRequest.card(from: Self.marker(Self.select)))
        #expect(select.dialog.options.map(\.label) == ["Small", "Large"])
        #expect(select.request.questions.first?.fieldKind == .select)
    }

    @Test func aFormWithSeveralFieldsKeepsEveryQuestion() throws {
        let built = try #require(OmpRequest.card(from: Self.marker(Self.several)))

        #expect(built.request.questions.map(\.id) == ["size", "name", "top"])
        #expect(built.request.questions.map(\.fieldKind) == [.radio, .text, .checkbox])
        #expect(built.dialog.title == "Which size?")
    }

    @Test func aFormThatCannotBeAnsweredFromHereBuildsNoCard() {
        let deck = #"<form><booldeck yes="Ship" no="Hold"><card name="release"><p>Publish v2?</p></card></booldeck></form>"#
        let fallback = #"<form><fieldset><legend>Review the checklist</legend><p>Confirm manually</p><button type="submit">OK</button></fieldset></form>"#
        let cases: [AgentRequest.Open] = [
            Self.marker(deck), Self.marker(fallback), Self.marker(Self.checkboxes), Self.marker(""), Self.marker(nil),
            Self.marker(Self.radio, tooLarge: true), Self.marker(Self.radio, kind: "question"),
            Self.marker(Self.radio, version: 2), Self.marker(Self.radio, call: ""),
            AgentRequest.Open(name: "call-1", input: Data("not json".utf8)),
            AgentRequest.Open(name: "call-1", input: Data(#"{"toolCallId":"call-1","pid":4242}"#.utf8)),
        ]
        for open in cases { #expect(OmpRequest.card(from: open) == nil, "\(String(decoding: open.input, as: UTF8.self))") }
    }

    @Test func eachProgramReadsItsOwnDialect() {
        #expect(AgentRequest.dialect(for: .claude)?.program == .claude)
        #expect(AgentRequest.dialect(for: .pi)?.program == .pi)
        #expect(AgentRequest.dialect(for: .omp)?.program == .omp)
        #expect(AgentRequest.dialect(for: .codex) == nil)
        let output = "HEELER_PI_OPEN call-1 12\n{\"v\":1}\n"
        #expect(AgentRequest.dialect(for: .omp)?.openProcessIDs(output) == [12])
        #expect(AgentRequest.dialect(for: .omp)?.waiting(output).map(\.name) == ["call-1"])
    }
}
