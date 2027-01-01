import CoreGraphics
import Testing
import UIKit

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

    @Test(
        "Short inline formulas keep visible ink inside their image bounds",
        arguments: [
            "\\ldots",
            "\\dots",
            ".",
            "\\_",
            "\\rule{1cm}{1pt}",
            "\\rule{1cm}{0.5pt}",
            "\\cdots",
            "\\cdot",
            "=",
            "-",
            ",",
            "x",
        ])
    func rendersShortInlineFormulasWithVisiblePixels(_ latex: String) throws {
        for size in [CGFloat(15), 17, 28, 53] {
            let drawing = try #require(ChatMathRenderer.inlineDrawing(latex, size: size))
            #expect(drawing.baseline >= 0)
            #expect(drawing.baseline <= drawing.image.size.height)
            #expect(Self.opaquePixelCount(in: drawing.image) > 0)
        }
    }

    @Test("Thin 2cm inline rules keep visible ink at standard sizes")
    func rendersThinInlineRulesWithVisiblePixels() throws {
        for latex in ["\\rule{2cm}{1pt}", "\\rule{2cm}{0.5pt}"] {
            for size in [CGFloat(15), 17, 28] {
                let drawing = try #require(ChatMathRenderer.inlineDrawing(latex, size: size))
                #expect(drawing.baseline >= 0)
                #expect(drawing.baseline <= drawing.image.size.height)
                #expect(Self.opaquePixelCount(in: drawing.image) > 0)
            }
        }
    }

    @Test("Short display formulas keep visible ink inside their image bounds")
    func rendersShortDisplayFormulasWithVisiblePixels() throws {
        for latex in ["\\ldots", "\\dots", "\\rule{2cm}{0.5pt}"] {
            let drawing = try #require(ChatMathRenderer.drawing(latex, size: 17, isDisplay: true))
            #expect(Self.opaquePixelCount(in: drawing.image) > 0)
        }
    }

    @Test(
        "Inline radical degrees, standalone scripts, and accented symbols keep full vertical ink clearance",
        arguments: [
            "\\sqrt[3]{x}",
            "\\sqrt[3]{8} = 2",
            "\\sqrt[10]{x}",
            "\\sqrt[5]{x}",
            "\\sqrt[3]{27}",
            "\\sqrt[4]{16}",
            "\\sqrt[n]{a}",
            "\\sqrt[\\frac{1}{2}]{x}",
            "_2",
            "_{n+1}",
            "^2",
            "\\ldots",
            "\\dots",
            ".",
            "\\_",
            "\\hat{A}",
            "\\widetilde{M}",
            "\\vec{x}",
            "\\overline{x+y}",
        ])
    func preservesFullVerticalInkForInlineFormulas(_ latex: String) throws {
        for size in [CGFloat(15), 17, 28, 53] {
            let drawing = try #require(ChatMathRenderer.inlineDrawing(latex, size: size))
            let (count, minRow, maxRow, pixelHeight) = Self.inkProfile(in: drawing.image)
            let clearance = max(Int(drawing.image.scale.rounded()), 1)
            #expect(count > 0)
            #expect(minRow >= clearance)
            #expect(maxRow <= pixelHeight - 1 - clearance)
            #expect(drawing.baseline > 0)
            #expect(drawing.baseline < drawing.image.size.height)
        }
    }

    @Test("Normal inline formulas keep compact heights without extra vertical padding")
    func keepsCompactHeightsForNormalInlineFormulas() throws {
        for latex in ["x", "x^2", "\\alpha_6", "s_1 = 1", "1, \\ldots, n", "E = mc^2", "x_2"] {
            let drawing = try #require(ChatMathRenderer.inlineDrawing(latex, size: 17))
            #expect(drawing.image.size.height <= 18)
        }
        for latex in ["\\sqrt{2}", "\\sqrt[n]{a}"] {
            let drawing = try #require(ChatMathRenderer.inlineDrawing(latex, size: 17))
            #expect(drawing.image.size.height <= 21)
        }
    }

    @Test(
        "Display formulas keep full vertical margin clearance without clipping",
        arguments: [
            "\\sqrt[3]{x} + \\sqrt[10]{y}",
            "\\sqrt[\\frac{1}{2}]{x}",
            "_2",
            "\\ldots",
            "\\sum_{k=1}^n \\frac{1}{k}",
        ])
    func preservesFullVerticalInkForDisplayFormulas(_ latex: String) throws {
        for size in [CGFloat(17), 28] {
            let drawing = try #require(ChatMathRenderer.drawing(latex, size: size, isDisplay: true))
            let (count, minRow, maxRow, pixelHeight) = Self.inkProfile(in: drawing.image)
            let marginPx = Int(ceil((size / 4).rounded(.up) * drawing.image.scale))
            #expect(count > 0)
            #expect(minRow >= marginPx)
            #expect(maxRow <= pixelHeight - 1 - marginPx)
            #expect(drawing.baseline > 0)
            #expect(drawing.baseline < drawing.image.size.height)
        }
    }

    private static func opaquePixelCount(in image: UIImage) -> Int {
        inkProfile(in: image).count
    }

    private static func inkProfile(in image: UIImage) -> (count: Int, minRow: Int, maxRow: Int, height: Int) {
        guard let cgImage = image.cgImage else { return (0, 0, -1, 0) }
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return (0, 0, -1, 0) }
        var bytes = [UInt8](repeating: 0, count: width * height)
        guard let context = CGContext(
            data: &bytes,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue
        ) else { return (0, 0, -1, height) }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        var count = 0
        var minRow = height
        var maxRow = -1
        for row in 0..<height {
            let start = row * width
            var rowInk = false
            for col in 0..<width where bytes[start + col] > 0 {
                count += 1
                rowInk = true
            }
            if rowInk {
                if minRow == height { minRow = row }
                maxRow = row
            }
        }
        return (count, minRow, maxRow, height)
    }
}
