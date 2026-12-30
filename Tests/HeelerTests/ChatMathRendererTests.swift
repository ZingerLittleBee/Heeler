import CoreGraphics
import Testing

@testable import Heeler

@Suite("Chat math renderer")
@MainActor
struct ChatMathRendererTests {
    @Test(
        "Row spacing lengths after double backslashes are stripped",
        arguments: [
            ("a \\\\[2pt] b", "a \\\\ b"),
            ("a \\\\[-0.5em] b", "a \\\\ b"),
            ("a \\\\[.5ex] b", "a \\\\ b"),
            ("a \\\\[+10 px] b", "a \\\\ b"),
            ("a \\\\ [4pt] b", "a \\\\ b"),
            ("a \\\\*[4pt] b", "a \\\\ b"),
            ("a \\\\[\\jot] b", "a \\\\ b"),
            ("a \\\\[2\\jot] b", "a \\\\ b"),
            ("a \\\\\\\\[2pt] b", "a \\\\\\\\ b"),
        ])
    func stripsRowSpacing(_ input: String, _ expected: String) {
        #expect(ChatMathRenderer.strippingRowSpacing(input) == expected)
    }

    @Test(
        "Bracketed expressions that are not row spacing lengths stay intact",
        arguments: [
            "\\begin{pmatrix} a \\\\ [b] \\end{pmatrix}",
            "\\begin{aligned} x &= 1 \\\\ [0, 1] &\\subset \\mathbb{R} \\end{aligned}",
            "a \\\\ [1] b",
            "a \\\\\\[2pt]",
            "\\sqrt[3]{x}",
            "\\rule[2pt]{1em}{1pt}",
        ])
    func keepsNonRowSpacingBrackets(_ input: String) {
        #expect(ChatMathRenderer.strippingRowSpacing(input) == input)
    }

    @Test("Multi-line equations with row spacing render at the same width as without row spacing")
    func rowSpacingMatchesPlainRowBreakWidth() throws {
        let pairs = [
            (
                "\\begin{aligned}\na_1 &= b_1 \\\\[2pt]\nc_1 &= d_1\n\\end{aligned}",
                "\\begin{aligned}\na_1 &= b_1 \\\\\nc_1 &= d_1\n\\end{aligned}"
            ),
            (
                "\\begin{cases} 1 & x > 0 \\\\[4pt] 0 & x \\le 0 \\end{cases}",
                "\\begin{cases} 1 & x > 0 \\\\ 0 & x \\le 0 \\end{cases}"
            ),
            ("a \\\\[1em] b", "a \\\\ b"),
        ]
        for (spaced, plain) in pairs {
            let spacedDrawing = try #require(ChatMathRenderer.drawing(spaced, size: 17, isDisplay: true))
            let plainDrawing = try #require(ChatMathRenderer.drawing(plain, size: 17, isDisplay: true))
            #expect(spacedDrawing.image.size.width == plainDrawing.image.size.width)
        }
        let bracketed = try #require(
            ChatMathRenderer.drawing("\\begin{pmatrix} a \\\\ [b] \\end{pmatrix}", size: 17, isDisplay: true))
        let unbracketed = try #require(
            ChatMathRenderer.drawing("\\begin{pmatrix} a \\\\ b \\end{pmatrix}", size: 17, isDisplay: true))
        #expect(bracketed.image.size.width > unbracketed.image.size.width)
    }

    @Test(
        "Oversized layout commands return nil before allocating a huge bitmap",
        arguments: [
            "\\rule{60cm}{60cm}",
            "\\rule{1pt}{60cm}",
            "\\rule{100cm}{1pt}",
            "\\raisebox{60cm}{x}",
            "\\bbox[60cm]{x}",
            "\\enclose{box}[padding=60cm]{x}",
        ])
    func rejectsOversizedFormulas(_ latex: String) {
        #expect(ChatMathRenderer.drawing(latex, size: 17, isDisplay: true) == nil)
        #expect(ChatMathRenderer.drawing(latex, size: 17, isDisplay: false) == nil)
    }

    @Test("Normal equations, small rules, raiseboxes, escaped %/#, and hex colors render")
    func rendersNormalAndSmallSizedFormulas() throws {
        for latex in [
            "E = mc^2",
            "\\frac{a}{b}",
            "p = 95\\%",
            "O(\\#n)",
            "\\color{#ff0000}{x}",
            "\\rule{2cm}{1pt}",
            "\\raisebox{2pt}{x}",
        ] {
            #expect(ChatMathRenderer.drawing(latex, size: 17, isDisplay: true) != nil)
            #expect(ChatMathRenderer.inlineDrawing(latex, size: 17) != nil)
        }
        let wide = (1...25).map { "a_{\($0)}" }.joined(separator: " + ")
        let wideDrawing = try #require(ChatMathRenderer.drawing(wide, size: 17, isDisplay: true))
        #expect(wideDrawing.image.size.width > 400)
    }
}
