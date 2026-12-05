import Foundation
import Testing

@testable import HeelerCore
import HeelerCoreTestSupport

@MainActor
@Suite("Attach user message index")
struct AttachUserMessageIndexTests {
    @Test func assemblesALineAcrossChunksIncludingAUTF8BoundarySplit() {
        let index = AttachUserMessageIndex()
        let text = "请实现这个解析器功能"
        let bytes = Array(text.utf8)
        #expect(bytes.count > 4)

        index.observeOutgoing(Data(bytes.prefix(1)))
        #expect(index.entries.isEmpty)
        index.observeOutgoing(Data(bytes.dropFirst(1).dropLast(2)))
        index.observeOutgoing(Data(bytes.suffix(2)))
        #expect(index.entries.isEmpty)

        index.observeOutgoing(Data([0x0D]))
        #expect(index.entries.map(\.rawText) == [text])
    }

    @Test func assemblesASCIIAcrossSeveralChunksThenCloses() {
        let index = AttachUserMessageIndex()
        index.observeOutgoing(Data("please ".utf8))
        index.observeOutgoing(Data("implement ".utf8))
        index.observeOutgoing(Data("the parser".utf8))
        index.observeOutgoing(Data([0x0D]))
        #expect(index.entries.map(\.rawText) == ["please implement the parser"])
    }

    @Test(arguments: [UInt8(0x7F), UInt8(0x08)])
    func backspaceRemovesTheLastCharacterBeforeSubmit(_ backspace: UInt8) {
        let index = AttachUserMessageIndex()
        index.observeOutgoing(Data("please implement the parserx".utf8))
        index.observeOutgoing(Data([backspace]))
        index.observeOutgoing(Data([0x0D]))
        #expect(index.entries.map(\.rawText) == ["please implement the parser"])
    }

    @Test func backspaceEditsAChineseCharacterNotItsUTF8Bytes() {
        let index = AttachUserMessageIndex()
        index.observeOutgoing(Data("请实现这个解析器功错".utf8))
        index.observeOutgoing(Data([0x7F]))
        index.observeOutgoing(Data("能".utf8))
        index.observeOutgoing(Data([0x0D]))
        #expect(index.entries.map(\.rawText) == ["请实现这个解析器功能"])
    }

    @Test(arguments: [
        [UInt8(0x1B), 0x5B, 0x44],
        [UInt8(0x1B), 0x5B, 0x31, 0x3B, 0x32, 0x43],
        [UInt8(0x1B), 0x4F, 0x41],
    ])
    func controlSequencesDoNotLandInTheIndexedText(_ sequence: [UInt8]) throws {
        let index = AttachUserMessageIndex()
        index.observeOutgoing(Data("please ".utf8))
        index.observeOutgoing(Data(sequence))
        index.observeOutgoing(Data("implement the parser".utf8))
        index.observeOutgoing(Data([0x0D]))
        let raw = try #require(index.entries.first).rawText
        #expect(raw == "please implement the parser")
        #expect(!raw.contains("\u{1B}"))
    }

    @Test func aCSISequenceSplitAcrossChunksIsStillSkipped() {
        let index = AttachUserMessageIndex()
        index.observeOutgoing(Data("please ".utf8))
        index.observeOutgoing(Data([0x1B]))
        index.observeOutgoing(Data([0x5B, 0x44]))
        index.observeOutgoing(Data("implement the parser".utf8))
        index.observeOutgoing(Data([0x0D]))
        #expect(index.entries.map(\.rawText) == ["please implement the parser"])
    }

    @Test func csiIntermediateBytesAreSkipped() {
        let index = AttachUserMessageIndex()
        index.observeOutgoing(Data("please ".utf8))
        // CSI 2 SP q (DECSCUSR): SP is an intermediate byte (0x20).
        index.observeOutgoing(Data([0x1B, 0x5B, 0x32, 0x20, 0x71]))
        index.observeOutgoing(Data("implement the parser".utf8))
        index.observeOutgoing(Data([0x0D]))
        #expect(index.entries.map(\.rawText) == ["please implement the parser"])
    }

    @Test func anSS3SequenceSplitAfterEscapeIsStillSkipped() {
        let index = AttachUserMessageIndex()
        index.observeOutgoing(Data("please ".utf8))
        index.observeOutgoing(Data([0x1B]))
        index.observeOutgoing(Data([0x4F, 0x41]))
        index.observeOutgoing(Data("implement the parser".utf8))
        index.observeOutgoing(Data([0x0D]))
        #expect(index.entries.map(\.rawText) == ["please implement the parser"])
    }

    @Test func anSS3SequenceSplitAfterTheIntroducerIsStillSkipped() {
        let index = AttachUserMessageIndex()
        index.observeOutgoing(Data("please ".utf8))
        index.observeOutgoing(Data([0x1B, 0x4F]))
        index.observeOutgoing(Data([0x41]))
        index.observeOutgoing(Data("implement the parser".utf8))
        index.observeOutgoing(Data([0x0D]))
        #expect(index.entries.map(\.rawText) == ["please implement the parser"])
    }

    @Test(arguments: [UInt8(0x0D), UInt8(0x0A)])
    func carriageReturnAndLineFeedBothCloseALine(_ terminator: UInt8) {
        let index = AttachUserMessageIndex()
        index.observeOutgoing(Data("please implement the parser".utf8))
        index.observeOutgoing(Data([terminator]))
        #expect(index.entries.map(\.rawText) == ["please implement the parser"])
    }

    @Test func aComposerInsertedMultilineDraftIsOneEntryAtSubmit() {
        let index = AttachUserMessageIndex()
        index.observeOutgoing(
            Data("please approve\nthen continue".utf8),
            source: .composerInsert)
        #expect(index.entries.isEmpty)
        index.observeOutgoing(Data([0x0D]))
        #expect(index.entries.map(\.rawText) == ["please approve\nthen continue"])
    }

    @Test(arguments: [
        "",
        "   ",
        "\t\t",
        "ok",
        "y",
        "1234567",
    ])
    func rejectsEmptyAndShortLines(_ text: String) {
        let index = AttachUserMessageIndex()
        index.observeOutgoing(Data(text.utf8))
        index.observeOutgoing(Data([0x0D]))
        #expect(index.entries.isEmpty)
    }

    @Test func acceptsALineAtTheMinimumCharacterCount() {
        let index = AttachUserMessageIndex()
        index.observeOutgoing(Data("12345678".utf8))
        index.observeOutgoing(Data([0x0D]))
        #expect(index.entries.map(\.rawText) == ["12345678"])
    }

    @Test func crlfClosesOnce() {
        let index = AttachUserMessageIndex()
        index.observeOutgoing(Data("please implement the parser\r\n".utf8))
        #expect(index.entries.map(\.rawText) == ["please implement the parser"])
    }

    @Test(arguments: [
        ("❯ please implement the parser", "please implement the parser"),
        ("› please implement the parser", "please implement the parser"),
        ("> please implement the parser", "please implement the parser"),
        ("▎ please implement the parser", "please implement the parser"),
        ("  please implement the parser", "please implement the parser"),
        ("│ please implement the parser", "please implement the parser"),
        ("▎❯ please implement the parser", "please implement the parser"),
    ])
    func normalizeStripsLeadingPromptAndBoxGlyphs(_ input: String, _ expected: String) {
        #expect(AttachUserMessageIndex.normalize(input) == expected)
    }

    @Test func normalizeJoinsASoftWrappedBoxSoItMatchesTheTypedLine() {
        let typed = "please implement the parser for user messages"
        let frame = """
            ▎ please implement the
            ▎ parser for user messages
            """
        #expect(AttachUserMessageIndex.normalize(frame) == typed)

        let index = AttachUserMessageIndex()
        index.record(submitted: typed)
        #expect(index.frameContainsMessage(frame))
    }

    @Test func frameContainsMessageIsFalseWhenTheFrameHasNoIndexedText() {
        let index = AttachUserMessageIndex()
        index.record(submitted: "please implement the parser")
        #expect(
            !index.frameContainsMessage(
                "the agent is thinking about a completely different topic"))
    }

    @Test func frameContainsMessageIsTrueWhenTheAgentQuotesTheUser() {
        let index = AttachUserMessageIndex()
        index.record(submitted: "please implement the parser")
        #expect(
            index.frameContainsMessage(
                "The user asked: please implement the parser\nI'll start there."))
    }

    @Test func frameContainsMessageMatchesABoundedPrefixOfALongEntry() {
        let long = String(repeating: "a", count: 120)
        let index = AttachUserMessageIndex()
        index.record(submitted: long)
        #expect(
            index.frameContainsMessage(
                String(repeating: "a", count: AttachUserMessageIndex.matchPrefixCharacterCount)))
        #expect(!index.frameContainsMessage(String(repeating: "b", count: 64)))
    }

    /// Round 1 of testloop, against a live Grok TUI at phone width. The TUI
    /// right-aligns the send time into the message's own first row, so the
    /// whole-frame join reads `...reply with the 7:49 PM word Charlie...` and
    /// no 64-character head of the submitted text is a substring of it.
    @Test func frameContainsMessageSurvivesAGutterTimestampOnTheMessageRow() {
        let submitted = "Test loop probe Charlie, reply with the word Charlie and change nothing"
        let frame = """
            ❯ Test loop probe Charlie, reply with the        7:49 PM
              word Charlie and change nothing
            """
        let index = AttachUserMessageIndex()
        index.record(submitted: submitted)

        #expect(!AttachUserMessageIndex.normalize(frame).contains(submitted))
        #expect(index.frameContainsMessage(frame))
    }

    /// The extension asked for after Round 1: history the user scrolled back
    /// through is jumpable even though this session submitted none of it.
    @Test func promptLinesAreTargetsWithoutAnySubmittedMessage() {
        let index = AttachUserMessageIndex()
        let keys = index.visibleMessageKeys(
            """
            ❯ what does the transport do when preflight fails
              and the host denies forwarding
            The answer is in ADR 0011.
            › a second question from another device
            """)

        #expect(index.entries.isEmpty)
        #expect(keys.count == 2)
    }

    /// A prompt line's key must not change as its message scrolls in a row at
    /// a time, or the jump loop reads one message as several.
    @Test func promptLineKeyIsStableAsTheMessageScrollsIn() {
        let index = AttachUserMessageIndex()
        let firstRowOnly = index.visibleMessageKeys(
            "❯ what does the transport do when preflight fails        7:49 PM")
        let fullyVisible = index.visibleMessageKeys(
            """
            ❯ what does the transport do when preflight fails        7:52 PM
              and the host denies forwarding
            """)

        #expect(!firstRowOnly.isEmpty)
        #expect(firstRowOnly == fullyVisible)
    }

    /// Captured from a live Claude Code pane scrolled back by wheel reports.
    /// Its user turns carry `❯`, its own turns `⏺`, and its tool output `⎿` —
    /// only the first is a jump target. `refs #268`.
    @Test func aScrolledClaudeFrameYieldsItsUserTurnsOnly() {
        let index = AttachUserMessageIndex()
        let keys = index.visibleMessageKeys(
            """
            ❯ herdr 没办法动

            ⏺ herdr 不动的话，iOS 这边只剩一条路径，先验证它有没有数据。

            ⎿  $ herdr pane read w2:p3 --source recent --lines 400
                 > /tmp/out.txt

            ❯ 从 ios 方面想办法

            ────────────────────────────────────────────
            ❯
            ────────────────────────────────────────────
            """)

        #expect(keys == ["line:herdr 没办法动", "line:从 ios 方面想办法"])
    }

    /// The length gate counted characters, so an ordinary Chinese prompt was
    /// silently not a jump target: `安装到我手机上` is seven characters but a
    /// whole sentence. Reported from device use. `refs #268`.
    @Test func aShortChineseMessageIsStillAJumpTarget() {
        let index = AttachUserMessageIndex()
        #expect(!index.visibleMessageKeys("❯ 安装到我手机上").isEmpty)

        index.record(submitted: "安装到我手机上")
        #expect(index.entries.count == 1)
    }

    /// The gate still has to drop the messages it exists for: keys are the
    /// message's own text, so two identical short replies collide into one
    /// target.
    @Test func aTwoCharacterReplyIsNotAJumpTarget() {
        let index = AttachUserMessageIndex()
        #expect(index.visibleMessageKeys("❯ 继续").isEmpty)
        #expect(index.visibleMessageKeys("> ok").isEmpty)

        index.record(submitted: "继续")
        #expect(index.entries.isEmpty)
    }

    /// An empty input box is drawn on every frame; it must not be a target.
    @Test func anEmptyPromptLineIsNotATarget() {
        let index = AttachUserMessageIndex()
        #expect(index.visibleMessageKeys("❯\n───────────").isEmpty)
    }

    /// Codex opens its session with `>_ OpenAI Codex (v0.152.0)`, which the
    /// walk stopped on until a prompt glyph had to be followed by a space.
    @Test func aGlyphNotFollowedByASpaceIsNotAPrompt() {
        let index = AttachUserMessageIndex()
        #expect(index.visibleMessageKeys(">_ OpenAI Codex (v0.152.0)").isEmpty)
        #expect(!index.visibleMessageKeys("> a genuine question from the user").isEmpty)
    }

    @Test func recordSubmittedIndexesComposerTextWithoutATerminator() {
        let index = AttachUserMessageIndex()
        index.record(submitted: "please implement the parser")
        #expect(index.entries.map(\.rawText) == ["please implement the parser"])
        #expect(index.entries.map(\.normalizedText) == ["please implement the parser"])
    }

    @Test func resetClearsEntriesAndPendingBytes() {
        let index = AttachUserMessageIndex()
        index.record(submitted: "please implement the parser")
        index.observeOutgoing(Data("leftover pending".utf8))
        index.reset()
        #expect(index.entries.isEmpty)

        index.observeOutgoing(Data("please implement the parser".utf8))
        index.observeOutgoing(Data([0x0D]))
        #expect(index.entries.map(\.rawText) == ["please implement the parser"])
    }

    @Test func escapeCancelsAComposerInsertedPendingLine() {
        let index = AttachUserMessageIndex()
        index.observeOutgoing(Data("please approve".utf8), source: .composerInsert)
        index.observeOutgoing(Data([0x1B]), source: .escapeKey)
        index.observeOutgoing(Data([0x0D]))
        #expect(index.entries.isEmpty)
    }

    @Test func escapeThenANewRequestDoesNotKeepComposerInsertedText() {
        let index = AttachUserMessageIndex()
        index.observeOutgoing(Data("please approve".utf8), source: .composerInsert)
        index.observeOutgoing(Data([0x1B]), source: .escapeKey)
        index.observeOutgoing(Data("new request".utf8))
        index.observeOutgoing(Data([0x0D]))
        #expect(index.entries.map(\.rawText) == ["new request"])
    }

    @Test func escapeKeyThenABracketRequestDoesNotKeepComposerInsertedText() {
        let index = AttachUserMessageIndex()
        index.observeOutgoing(Data("please approve".utf8), source: .composerInsert)
        index.observeOutgoing(Data([0x1B]), source: .escapeKey)
        index.observeOutgoing(Data("[review] do it".utf8))
        index.observeOutgoing(Data([0x0D]))
        #expect(index.entries.map(\.rawText) == ["[review] do it"])
    }

    @Test func keystrokeEscapeAfterComposerInsertCancelsBeforeABracketRequest() {
        let index = AttachUserMessageIndex()
        index.observeOutgoing(Data("please approve".utf8), source: .composerInsert)
        index.observeOutgoing(Data([0x1B]))
        index.observeOutgoing(Data("[review] do it".utf8))
        index.observeOutgoing(Data([0x0D]))
        #expect(index.entries.map(\.rawText) == ["[review] do it"])
    }

    @Test func keystrokeEscapePreservesPendingText() {
        let index = AttachUserMessageIndex()
        index.observeOutgoing(Data("please implement ".utf8))
        index.observeOutgoing(Data([0x1B]))
        index.observeOutgoing(Data("the parser".utf8))
        index.observeOutgoing(Data([0x0D]))
        #expect(index.entries.map(\.rawText) == ["please implement the parser"])
    }

    @Test func capsEntriesByDroppingTheOldest() {
        let index = AttachUserMessageIndex()
        for i in 0...AttachUserMessageIndex.maximumEntryCount {
            let n = String(format: "%03d", i)
            index.record(submitted: "message number \(n) is long enough")
        }
        #expect(index.entries.count == AttachUserMessageIndex.maximumEntryCount)
        #expect(index.entries.first?.rawText == "message number 001 is long enough")
        #expect(index.entries.last?.rawText == "message number 200 is long enough")
    }
}
