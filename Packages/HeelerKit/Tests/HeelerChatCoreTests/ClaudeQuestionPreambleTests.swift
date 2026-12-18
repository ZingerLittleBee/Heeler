import Testing

@testable import HeelerCore
@testable import HeelerChatCore

@Suite("Claude question preamble")
struct ClaudeQuestionPreambleTests {
    private static let rule = String(repeating: "─", count: 72)

    private static func screen(_ above: [String]) -> ANSIScreen {
        ANSIScreenDecoder.decode((above + [rule]).joined(separator: "\n"))
    }

    private func text(_ above: [String]) -> String? {
        ClaudeQuestionPreamble.text(above: above.count, in: Self.screen(above))
    }

    @Test("Wrapped rows join, paragraphs and list items keep their breaks")
    func wholeReply() {
        #expect(
            text([
                "❯ Explain it", "", "● Diesel generators need no", "  spark plugs.", "", "  - one", "  - two",
                "", "",
            ]) == "Diesel generators need no spark plugs.\n\n- one\n- two")
    }

    @Test("A summary line loses its marker")
    func summary() {
        #expect(
            text(["  Ran 1 shell command", "", "● They start fast. · summary", "", ""]) == "They start fast.")
        #expect(
            text(["● They start fast. ·\u{00a0}summary", "", ""]) == "They start fast.")
    }

    @Test(
        "Nothing is read where no reply sits above the question",
        arguments: [
            ["● Bash(date)", "  ⎿  Fri Dec 18", ""],
            ["● server - lookup (MCP)(q: \"x\")", ""],
            ["❯ Ask me something", ""],
            [],
        ])
    func nothingToRead(above: [String]) {
        #expect(text(above) == nil)
    }

    @Test("A conversation that already has the reply hides it, however it is wrapped")
    func alreadyShown() {
        let preamble = "Diesel generators need no spark plugs."
        #expect(ClaudeQuestionPreamble.isShown(preamble, in: ["**Diesel generators** need no\nspark plugs. More."]))
        #expect(!ClaudeQuestionPreamble.isShown(preamble, in: ["Something else"]))
        #expect(!ClaudeQuestionPreamble.isShown(preamble, in: []))
    }
}
