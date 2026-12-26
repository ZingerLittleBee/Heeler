import Testing

@testable import HeelerChatCore

@Suite("Chat Markdown code source")
struct ChatMarkdownCodeSourceTests {
    private func sources(_ markdown: String) -> [String?] {
        ChatMarkdown.blocks(from: markdown).map(\.codeSource)
    }

    @Test("A block keeps its indentation")
    func indented() {
        let markdown = "```swift\nfunc run() {\n    if ready {\n        go()\n    }\n}\n```"
        #expect(sources(markdown) == ["func run() {\n    if ready {\n        go()\n    }\n}"])
    }

    @Test("Blank lines inside a block stay")
    func blankLines() {
        #expect(sources("```\none\n\ntwo\n```") == ["one\n\ntwo"])
    }

    @Test("Each block copies its own source")
    func severalBlocks() {
        let markdown = "First:\n\n```\na\n```\n\nThen:\n\n```py\nb = 1\n```"
        #expect(sources(markdown) == [nil, "a", nil, "b = 1"])
    }
}
