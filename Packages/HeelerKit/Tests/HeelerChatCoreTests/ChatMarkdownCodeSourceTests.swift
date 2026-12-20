import Testing

@testable import HeelerChatCore

@Suite("Chat Markdown code source")
struct ChatMarkdownCodeSourceTests {
    private func sources(_ markdown: String) -> [String?] {
        ChatMarkdown.blocks(from: markdown).map(\.codeSource)
    }

    @Test("A multi-line block keeps its line breaks")
    func multiLine() {
        let markdown = "```sh\nbrew update\nbrew install tmux\n```"
        #expect(sources(markdown) == ["brew update\nbrew install tmux"])
    }

    @Test("A block keeps its indentation")
    func indented() {
        let markdown = "```swift\nfunc run() {\n    if ready {\n        go()\n    }\n}\n```"
        #expect(sources(markdown) == ["func run() {\n    if ready {\n        go()\n    }\n}"])
    }

    @Test("A long line stays on one line")
    func longLine() {
        let command = "ssh -o StrictHostKeyChecking=accept-new -L 8080:localhost:8080 "
            + String(repeating: "very-long-host-name.", count: 12) + "example.com"
        #expect(sources("```\n\(command)\n```") == [command])
    }

    @Test("Blank lines inside a block stay")
    func blankLines() {
        #expect(sources("```\none\n\ntwo\n```") == ["one\n\ntwo"])
    }

    @Test("Other blocks have no code source")
    func otherBlocks() {
        #expect(sources("Some **text**\n\n# Title") == [nil, nil])
    }

    @Test("Each block copies its own source")
    func severalBlocks() {
        let markdown = "First:\n\n```\na\n```\n\nThen:\n\n```py\nb = 1\n```"
        #expect(sources(markdown) == [nil, "a", nil, "b = 1"])
    }
}
