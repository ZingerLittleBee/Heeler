import Testing

@testable import HeelerChatCore

@Suite("Chat math scanner")
struct ChatMathScannerTests {
    private func formulas(_ markdown: String) -> [ChatMathFormula] {
        ChatMathScanner.scan(markdown).formulas
    }

    private func latex(_ markdown: String, _ kind: ChatMathFormula.Kind) -> [String] {
        formulas(markdown).filter { $0.kind == kind }.map(\.latex)
    }

    private func isUntouched(_ markdown: String) -> Bool {
        ChatMathScanner.scan(markdown) == ChatMathScanner.Scan(text: markdown, formulas: [])
    }

    @Test(
        "A formula alone on its lines is display math",
        arguments: [
            "$$E = mc^2$$",
            "$$\nE = mc^2\n$$",
            "\\[E = mc^2\\]",
            "\\[\n  E = mc^2\n\\]",
            "Energy:\n$$E = mc^2$$\nwhere",
            "Energy: $$\nE = mc^2\n$$",
            "- $$E = mc^2$$",
            "1. Energy\n\n   \\[\n   E = mc^2\n   \\]",
            "> $$\n> E = mc^2\n> $$",
        ])
    func display(_ markdown: String) {
        #expect(latex(markdown, .display) == ["E = mc^2"])
        #expect(formulas(markdown).count == 1)
    }

    @Test(
        "A formula within a sentence is inline math",
        arguments: [
            "Let $x$ be real.",
            "Let \\(x\\) be real.",
            "Let $$x$$ be real.",
            "($x$)",
            "**$x$**",
            "the $x$-axis",
            "设$x$为实数",
            "# On $x$",
            "| a | b |\n| - | - |\n| $x$ | 1 |",
        ])
    func inline(_ markdown: String) {
        #expect(latex(markdown, .inline) == ["x"])
        #expect(formulas(markdown).count == 1)
    }

    @Test(
        "Inline formulas keep their contents",
        arguments: [
            "a + b", "x, y", "n - 1", "f(x)", "2 - x", "3", "\\alpha", "a_1 < b_2", "\\$5 + x", "\\frac{1}{2}",
            "x^+", "0^-", "A^*", "[0, n)", "[lo, hi)", "(0, 1]", "x \\in [0, 1)", "\\left[0, 1\\right)",
        ])
    func inlineContents(_ source: String) {
        #expect(latex("So $\(source)$ holds.", .inline) == [source])
    }

    @Test("Adjacent half-open intervals keep surrounding text intact")
    func halfOpenIntervalsInProse() {
        let markdown = "把数组分成$[0,m)$和$[m,n)$两段。"
        let scan = ChatMathScanner.scan(markdown)
        #expect(scan.formulas.map(\.kind) == [.inline, .inline])
        #expect(scan.formulas.map(\.latex) == ["[0,m)", "[m,n)"])
        #expect(ChatMathScanner.restoring(scan.text, formulas: scan.formulas) == markdown)
        #expect(scan.text.contains("和"))
    }

    @Test("Chinese and Korean prices followed by inline math keep the price literal")
    func chinesePriceBeforeMath() {
        let alpha = ChatMathScanner.scan("单价$5，于是$\\alpha$很小。")
        #expect(alpha.formulas.map(\.kind) == [.inline])
        #expect(alpha.formulas.map(\.latex) == ["\\alpha"])
        #expect(alpha.text.contains("单价$5，于是"))

        let withEquals = ChatMathScanner.scan("单价$5，数量n=3，于是$\\alpha$很小。")
        #expect(withEquals.formulas.map(\.kind) == [.inline])
        #expect(withEquals.formulas.map(\.latex) == ["\\alpha"])
        #expect(withEquals.text.contains("单价$5，数量n=3，于是"))

        let korean = ChatMathScanner.scan("가격은$5이고$\\alpha$")
        #expect(korean.formulas.map(\.kind) == [.inline])
        #expect(korean.formulas.map(\.latex) == ["\\alpha"])
        #expect(korean.text.contains("가격은$5이고"))

        let interval = ChatMathScanner.scan("单价$5，范围$[0, 1)$。")
        #expect(interval.formulas.map(\.kind) == [.inline])
        #expect(interval.formulas.map(\.latex) == ["[0, 1)"])
        #expect(interval.text.contains("单价$5，范围"))

        #expect(latex("共$5\\text{元}$。", .inline) == ["5\\text{元}"])
        #expect(latex("从$a$到$b$", .inline) == ["a", "b"])
        #expect(latex("$速度 = 距离 / 时间$", .inline) == ["速度 = 距离 / 时间"])

        let mixed = ChatMathScanner.scan("$O(n)$(平均)，$\\Theta(n^2)$")
        #expect(mixed.formulas.map(\.kind) == [.inline])
        #expect(mixed.formulas.map(\.latex) == ["\\Theta(n^2)"])
        #expect(mixed.text.contains("(平均)，"))
    }

    @Test("Backslashes, underscores and rows survive")
    func backslashes() {
        let body = "\\begin{aligned}\na_1 &= b_1 \\\\[2pt]\nc_1 &= d_1\n\\end{aligned}"
        #expect(latex("\\[\n\(body)\n\\]", .display) == [body])
    }

    @Test("Punctuation after a display formula joins it")
    func punctuation() {
        #expect(
            formulas("$$x + 1$$.") == [ChatMathFormula(kind: .display, latex: "x + 1.", source: "$$x + 1$$.")])
    }

    @Test(
        "Prices, shell variables and escapes are untouched",
        arguments: [
            "It costs $5 and $10.",
            "Between $5-$10 or $5/$10.",
            "Pay $5 now or 10$ later",
            "Pay $5 million, not 6$.",
            "From US$5 to US$6",
            "$HOME and $PATH",
            "$HOME/bin:$PATH",
            "\"$HOME\"/\"$USER\"",
            "cp $SRC $DST",
            "$1$2 ${A}${B} $(pwd)$(id)",
            "kill $$",
            "kill $$ and echo $$",
            "PID=$$; echo $$",
            "$$ is the PID, and $$ again",
            "\\$x\\$",
            "$$$ and $$$",
            "\\[optional\\] and \\(optional\\)",
            "See \\[1\\] and \\[2\\].",
            "- \\[x\\] shipped",
            "Opened by dependabot\\[bot\\] in v2",
            "The report has three columns: Price ($), Cost ($) and Margin (%).",
            "Revenue ($) and profit ($) both grew.",
            "Pricing is $/1M tokens ($/1K for images).",
            "Replace $.ajax/$.get with fetch.",
            "The $-sign and the €/$ pair.",
            "表格有三列：价格（$）、成本（$）和利润（%）。",
            "用$表示美元，用$表示加元。",
            "变量名必须以$开头，不能以$结尾。",
            "单位是$/百万 token，不是$/千 token。",
            "単位は$で、価格は$です。",
            "Set \\[max_tokens\\] in the config.",
            "Rename \\[old_name\\] first.",
            "usage: tool \\[--flag=x\\]",
            "Set \\[foo\\_bar\\] here.",
            "- $$ is the current PID\n- stop it with kill $$",
            "- First item\n  $$\n- Second item\n  $$\n\nAfter.",
            "- $$\n- Next item\n$$\n\nAfter.",
            "Thanks @dependabot\\[bot] for [the fix](https://example.com/a_b) in **v2**",
            "- \\[WIP] first step\n- **second** uses a_b\n- third",
            "a \\\\(b\\\\)",
            "$ x $",
            "$$$$",
        ])
    func notMath(_ markdown: String) {
        #expect(isUntouched(markdown))
    }

    @Test(
        "Code and links are untouched",
        arguments: [
            "```\n$$x$$\n```",
            "```sh\necho $x$\n\n$$\ny\n$$\n```",
            "~~~\n```\n$$x$$\n~~~",
            "````\n```\n$$x$$\n````",
            "- item\n\n  ```\n  $$x$$\n  ```",
            "> ```\n> $$x$$\n> ```",
            "```\n$$x$$",
            "Text\n\n    $$x$$\n    \\[y\\]",
            "`$x$` and ``\\(`x\\)``",
            "`$$` then `$$`",
            "`a\n$x$ b`",
            "$`x`$",
            "[a](/b$x$c) https://a.b/$x$/",
        ])
    func code(_ markdown: String) {
        #expect(isUntouched(markdown))
    }

    @Test("Math after code is found")
    func afterCode() {
        #expect(latex("```\n$a$\n```\n$b$ `$c$` $d$\n\n    $e$\n\n$f$", .inline) == ["b", "d", "f"])
        #expect(latex("> ```\n> $a$\n\n$b$", .inline) == ["b"])
    }

    @Test(
        "An unfinished formula is kept as source",
        arguments: [
            "$$", "$$\n", "$$\nE = mc^2", "\\[", "\\[\nE = m", "\\[ \\frac{a", "$$\nE = mc^2\n$",
        ])
    func unfinished(_ formula: String) {
        let scan = ChatMathScanner.scan("So\n\n\(formula)")
        #expect(scan.formulas.map(\.kind) == [.unrendered])
        #expect(ChatMathScanner.restoring(scan.text, formulas: scan.formulas) == "So\n\n\(formula)")
    }

    @Test("Display math keeps leading minus and plus lines inside lists while inline brackets require math marks")
    func displayMinusAndInlineBrackets() {
        #expect(latex("$$\na\n- b\n$$", .display) == ["a\n- b"])
        #expect(
            latex("- Update rule:\n  $$\n  w_{t+1} = w_t\n  - \\eta \\nabla L\n  $$\n- Next item", .display)
                == ["w_{t+1} = w_t\n  - \\eta \\nabla L"])
        #expect(
            latex("- Update rule:\n  $$\n  w_{t+1} = w_t\n  + \\eta \\nabla L\n  $$\n- Next item", .display)
                == ["w_{t+1} = w_t\n  + \\eta \\nabla L"])
        #expect(latex("See \\[x^2 + 1\\] here.", .inline) == ["x^2 + 1"])
        #expect(latex("See \\[E = mc^2\\] here.", .inline) == ["E = mc^2"])
        #expect(latex("See \\[\\frac{a}{b}\\] here.", .inline) == ["\\frac{a}{b}"])
        #expect(latex("See \\[x_{\\text{max}} = 1\\] here.", .inline) == ["x_{\\text{max}} = 1"])
        #expect(latex("\\[total_loss = a + b\\]", .display) == ["total_loss = a + b"])
        let scan = ChatMathScanner.scan("- \\[ \\frac{a\n- **second**")
        #expect(scan.formulas == [ChatMathFormula(kind: .unrendered, latex: "", source: "\\[ \\frac{a")])
        #expect(ChatMathScanner.restoring(scan.text, formulas: scan.formulas) == "- \\[ \\frac{a\n- **second**")
    }

    @Test("Every prefix of a streamed message restores to itself")
    func streaming() {
        let message = "Let $x_1$ be\n\n$$\n\\frac{a}{b}\n$$\n\n- \\(y\\) and `$z$`\n- \\[\n  a \\\\\n  b\n  \\]\n"
        for end in message.indices {
            let prefix = String(message[..<end])
            let scan = ChatMathScanner.scan(prefix)
            #expect(ChatMathScanner.restoring(scan.text, formulas: scan.formulas) == prefix)
        }
        #expect(formulas(message).map(\.kind) == [.inline, .display, .inline, .display])
    }

    @Test("A blank line ends a formula")
    func blankLine() {
        #expect(latex("$$\na\n\nb\n$$", .display).isEmpty)
        #expect(latex("$$\na\n\n$b$", .inline) == ["b"])
    }

    @Test("A quoted formula loses its quote markers")
    func quoted() {
        #expect(
            formulas("> > \\[\n> > a\n> > > b\n> > \\]")
                == [ChatMathFormula(kind: .display, latex: "a\n> b", source: "\\[\na\n> b\n\\]")])
    }

    @Test("Pipes in a table end its cells unless escaped")
    func tables() {
        let head = "| a | b |\n| - | - |\n"
        #expect(isUntouched("\(head)| $a | b$ |"))
        #expect(latex("\(head)| $\\|a\\|$ | b |", .inline) == ["|a|"])
        #expect(latex("So $|a|$ holds.", .inline) == ["|a|"])
    }

    @Test(
        "Formulas too long, too deep, or with unescaped % or # are kept as source",
        arguments: [
            String(repeating: "x+", count: 3_000),
            String(repeating: "{", count: 50) + String(repeating: "}", count: 50),
            String(repeating: "\\sqrt", count: 50) + " x",
            String(repeating: "\\left(", count: 50) + String(repeating: "\\right)", count: 50),
            "p = 95%",
            "5%",
            "O(#n)",
            "a \\\\ % comment",
            "\\color{#ff0000}{95%}",
        ])
    func undrawable(_ body: String) {
        let source = "$$\(body)$$"
        #expect(formulas(source) == [ChatMathFormula(kind: .unrendered, latex: "", source: source)])
    }

    @Test(
        "Escaped % and # and hex color arguments remain drawable",
        arguments: [
            "p = 95\\%",
            "5\\%",
            "O(\\#n)",
            "\\color{#ff0000}{x}",
            "\\textcolor{#00aa00}{y}",
            "\\colorbox{#ffff00}{z}",
        ])
    func escapedPercentHashAndHexColors(_ body: String) {
        #expect(latex("$\(body)$", .inline) == [body])
    }

    @Test("Placeholders split and restore text")
    func placeholders() {
        let scan = ChatMathScanner.scan("a $x$ b $y$")
        #expect(ChatMathScanner.pieces(of: scan.text) == [.text("a "), .formula(0), .text(" b "), .formula(1)])
        #expect(ChatMathScanner.restoring(scan.text, formulas: scan.formulas) == "a $x$ b $y$")
        #expect(isUntouched("\u{E002}0\u{E003} $x$"))
        #expect(ChatMathScanner.pieces(of: "\u{E002}0") == [.text("\u{E002}0")])
    }

    @Test(
        "Large hostile sources scan quickly", .timeLimit(.minutes(1)),
        arguments: ["$", "$a ", "\\[", "\\(a ", "`", "](", "$$ a\n", "> ", "$$\n", "- $$a\n"])
    func hostile(_ unit: String) {
        let source = String(repeating: unit, count: 48 * 1_024 / unit.utf8.count)
        let scan = ChatMathScanner.scan(source)
        #expect(ChatMathScanner.restoring(scan.text, formulas: scan.formulas).utf8.count <= source.utf8.count)
    }
}
