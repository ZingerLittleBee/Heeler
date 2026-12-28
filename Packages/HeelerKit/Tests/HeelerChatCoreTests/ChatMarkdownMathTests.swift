import Foundation
import Testing

@testable import HeelerChatCore

@Suite("Chat Markdown math")
struct ChatMarkdownMathTests {
    private func inlineLatex(_ content: AttributedString) -> [String] {
        content.runs.compactMap { $0[ChatMathAttribute.self]?.formula.latex }
    }

    @Test("Display math splits its paragraph and keeps its backslashes")
    func display() {
        let blocks = ChatMarkdown.blocks(from: "Before\n\\[\na \\\\ b_1 * c_1 * d\n\\]\nafter\n\nend")
        #expect(
            blocks.map(\.kind) == [.paragraph, .math(latex: "a \\\\ b_1 * c_1 * d"), .paragraph, .paragraph])
        #expect(blocks.map(\.text) == ["Before", "\\[\na \\\\ b_1 * c_1 * d\n\\]", "after", "end"])
        #expect(blocks.map(\.blankLineBefore) == [false, false, false, true])
    }

    @Test("Inline math stays in its paragraph, marked")
    func inline() {
        let blocks = ChatMarkdown.blocks(from: "Let **$x_1$** and \\(y\\)\\(y\\) be *real*.")
        #expect(blocks.map(\.kind) == [.paragraph])
        #expect(blocks.map(\.text) == ["Let $x_1$ and \\(y\\)\\(y\\) be real."])
        #expect(blocks.map { inlineLatex($0.content) } == [["x_1", "y", "y"]])
    }

    @Test("Adjacent identical formulas stay separate equations")
    func adjacentFormulas() {
        let paragraph = ChatMarkdown.blocks(from: "\\(y\\)\\(y\\)")
        #expect(paragraph.map { inlineLatex($0.content) } == [["y", "y"]])
        let table = ChatMarkdown.blocks(from: "| a |\n| - |\n| \\(y\\)\\(y\\) |")
        #expect(table.first?.table.map { inlineLatex($0.rows[1][0]) } == ["y", "y"])
    }

    @Test("Lists keep their markers, numbers and depth")
    func lists() {
        let blocks = ChatMarkdown.blocks(from: "1. $$x$$\n2. two\n\n   $$\n   y\n   $$\n3. three")
        #expect(
            blocks.map(\.kind) == [
                .listItem(marker: "1."), .math(latex: "x"), .listItem(marker: "2."), .math(latex: "y"),
                .listItem(marker: "3."),
            ])
        #expect(blocks.map(\.listDepth) == [1, 1, 1, 1, 1])
        #expect(blocks[0].text == "1.")
    }

    @Test("Quoted math keeps its depth")
    func quotes() {
        let blocks = ChatMarkdown.blocks(from: "> $$\n> x\n> $$")
        #expect(blocks.map(\.kind) == [.math(latex: "x")])
        #expect(blocks.map(\.quoteDepth) == [1])
    }

    @Test("Table cells hold inline math and the table keeps its source")
    func tables() {
        let source = "| a | b |\n| - | - |\n| $x$ | 1 |"
        let blocks = ChatMarkdown.blocks(from: source)
        #expect(blocks.map(\.text) == [source])
        #expect(blocks.first?.table?.hasMath == true)
        #expect(blocks.first?.table.map { inlineLatex($0.rows[1][0]) } == ["x"])
    }

    @Test("Code, HTML and links keep their source")
    func literal() {
        #expect(ChatMarkdown.blocks(from: "- a\n\n      $x$").map(\.text) == ["• a", "$x$"])
        #expect(ChatMarkdown.blocks(from: "<div>$x$</div>").map(\.text) == ["<div>$x$</div>"])
        #expect(ChatMarkdown.blocks(from: "`$x$` for $5").map(\.text) == ["$x$ for $5"])
        let link = ChatMarkdown.blocks(from: "[$x$](https://a.b/$c$)").first?.content.runs.first?.link
        #expect(link?.absoluteString == "https://a.b/$c$")
    }

    @Test("An unfinished formula shows as written")
    func unfinished() {
        let blocks = ChatMarkdown.blocks(from: "So\n\n\\[\na_1 \\\\ *b*")
        #expect(blocks.map(\.kind) == [.paragraph, .paragraph])
        #expect(blocks.map(\.text) == ["So", "\\[\na_1 \\\\ *b*"])
        #expect(blocks.map(\.hasMath) == [false, false])
    }
}
