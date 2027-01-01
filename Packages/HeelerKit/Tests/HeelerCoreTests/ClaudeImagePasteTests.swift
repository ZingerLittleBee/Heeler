import Testing

@testable import HeelerCore

/// Most shapes were pasted into Claude Code 2.1.319 live (2026-11-10), the
/// rest follow its paste handler.
@Suite("Claude image paste")
struct ClaudeImagePasteTests {
    private static func paste(_ imagePaths: String..., text: String) -> ClaudeImagePaste.Paste {
        ClaudeImagePaste.Paste(imagePaths: imagePaths, text: text)
    }

    @Test func aPathAloneOnItsLineLeavesTheTextBelowIt() {
        #expect(ClaudeImagePaste.parse("/tmp/a.png \nwhat changed here ") == Self.paste("/tmp/a.png", text: "what changed here "))
        #expect(ClaudeImagePaste.parse("/tmp/a.png\nwhat changed here") == Self.paste("/tmp/a.png", text: "what changed here"))
    }

    @Test func aPathWithWordsAfterItOnItsLineStaysText() {
        #expect(ClaudeImagePaste.parse("/tmp/a.png what changed here ") == nil)
        #expect(ClaudeImagePaste.parse("see /tmp/a.png\nhere") == nil)
        #expect(ClaudeImagePaste.parse("no image\nat all") == nil)
    }

    @Test func imagesComeOutInOrderFromAnywhereInTheText() {
        #expect(
            ClaudeImagePaste.parse("intro line\n/tmp/a.png\nafter line")
                == Self.paste("/tmp/a.png", text: "intro line\nafter line"))
        #expect(ClaudeImagePaste.parse("hello line\n/tmp/a.png ") == Self.paste("/tmp/a.png", text: "hello line"))
        #expect(
            ClaudeImagePaste.parse("/tmp/a.png \n/tmp/b.jpg \nhello")
                == Self.paste("/tmp/a.png", "/tmp/b.jpg", text: "hello"))
        #expect(
            ClaudeImagePaste.parse("/tmp/a.png /tmp/b.jpg\nhello") == Self.paste("/tmp/a.png", "/tmp/b.jpg", text: "hello"))
    }

    @Test func blankLinesGoAndOtherLinesKeepTheirIndent() {
        #expect(
            ClaudeImagePaste.parse("/tmp/a.png\n\nhello line\n\n  indented line")
                == Self.paste("/tmp/a.png", text: "hello line\n  indented line"))
    }

    @Test func anotherPathOnAnImageLineBecomesALineOfText() {
        #expect(
            ClaudeImagePaste.parse("/tmp/a.png /tmp/notes.txt\nhello")
                == Self.paste("/tmp/a.png", text: "/tmp/notes.txt\nhello"))
    }

    @Test func aQuotedOrEscapedPathIsTheFileItNames() {
        #expect(ClaudeImagePaste.parse("'/tmp/a shot.png'\nhello") == Self.paste("/tmp/a shot.png", text: "hello"))
        #expect(ClaudeImagePaste.parse(#"/tmp/a\ shot.PNG"# + "\nhello") == Self.paste("/tmp/a shot.PNG", text: "hello"))
    }

    @Test func parseExtractsImagePathsInPlaceholderOrder() {
        let staged = "/var/folders/rm/2k0dww5x7w145cb1qctpswr80000gn/T//heeler.0puL6rLo/stage-ab86ed77/image.jpg"
        #expect(ClaudeImagePaste.parse("\(staged) ") == Self.paste(staged, text: ""))
        #expect(
            ClaudeImagePaste.parse("看看这个报错\n\(staged) /tmp/second.png ")
                == Self.paste(staged, "/tmp/second.png", text: "看看这个报错"))
        #expect(ClaudeImagePaste.parse("看看这个报错 \(staged) ") == nil)
    }
}
