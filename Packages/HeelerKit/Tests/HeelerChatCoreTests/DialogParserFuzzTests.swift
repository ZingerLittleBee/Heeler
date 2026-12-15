import Foundation
import Testing
import HeelerCore
import HeelerChatCore
import HeelerCoreTestSupport

@Suite("Dialog and screen parser fuzz tests")
struct DialogParserFuzzTests {
    private static func makeStructuredDialogScreen(rng: inout SeededPRNG) -> String {
        switch rng.nextInt(in: 0...5) {
        case 0:
            let rule = String(repeating: "─", count: rng.nextInt(in: 12...60))
            let title = FuzzGenerators.displayText(rng: &rng, tokenCountRange: 1...6)
            let cmd = FuzzGenerators.displayText(rng: &rng, tokenCountRange: 1...10)
            return [
                "\u{1B}[38;5;244m\(rule)\u{1B}[0m",
                "\u{1B}[1m\(title)\u{1B}[0m",
                "  \(cmd)",
                "\u{1B}[38;5;75m❯\u{1B}[0m \u{1B}[38;5;244m1.\u{1B}[0m Yes",
                "  \u{1B}[38;5;244m2.\u{1B}[0m No",
                "\u{1B}[38;5;244mEsc to cancel\u{1B}[0m",
            ].joined(separator: "\r\n")
        case 1:
            let header = rng.pick(from: ["Folder access", "Question 1/2", "Implement this plan?", "Would you like to run"]) ?? "Question 1/2"
            let footer = rng.pick(from: [
                "Press enter to confirm or esc to cancel",
                "enter submit · esc skip",
                "enter continue",
                "enter to submit answer",
            ]) ?? "Press enter to confirm or esc to cancel"
            return [
                "\u{1B}[1m\(header)\u{1B}[0m",
                "  \(FuzzGenerators.displayText(rng: &rng, tokenCountRange: 1...8))",
                "\u{1B}[7m› 1. Yes, proceed (y)\u{1B}[0m",
                "  2. No, cancel (n)",
                "\u{1B}[2m\(footer)\u{1B}[0m",
            ].joined(separator: "\r\n")
        case 2:
            let title = rng.pick(from: ["Command", "Pending edit", "Create file", "Question", "Accessing workspace:", "Unknown"]) ?? "Command"
            let rule = String(repeating: "─", count: rng.nextInt(in: 16...60))
            return [
                "\u{1B}[1m\(title)\u{1B}[0m",
                rule,
                "Requesting permission for:",
                "   \(FuzzGenerators.displayText(rng: &rng, tokenCountRange: 1...8))",
                "\u{1B}[1mRun this command?\u{1B}[0m",
                "> 1. Yes",
                "  2. No, cancel",
                "\u{1B}[2menter Submit · esc Back\u{1B}[0m",
            ].joined(separator: "\r\n")
        case 3:
            let heading = rng.pick(from: ["△ Permission required", "△ Reject permission", "Questions", "Panel"]) ?? "△ Permission required"
            return [
                "\u{1B}[48;5;236m┃ \u{1B}[0m",
                "\u{1B}[48;5;236m┃ \(heading)\u{1B}[0m",
                "\u{1B}[48;5;236m┃ → Read \(FuzzGenerators.safeIdentifier(rng: &rng, lengthRange: 1...12))\u{1B}[0m",
                "\u{1B}[48;5;236m┃ \u{1B}[0m",
                "\u{1B}[48;5;235m┃ Allow once  Always allow  Reject\u{1B}[0m",
                "\u{1B}[48;5;236m┃ \u{1B}[0m",
            ].joined(separator: "\r\n")
        case 4:
            let title = rng.pick(from: ["Allow tool: bash", "Ask", "1/3 Ask", "Other Panel"]) ?? "Allow tool: bash"
            let width = rng.nextInt(in: 24...60)
            let fill = String(repeating: "─", count: max(1, width - title.count - 4))
            return [
                "╭─ \(title) \(fill)╮",
                "│ Command: \(FuzzGenerators.displayText(rng: &rng, tokenCountRange: 1...5)) │",
                "├─\(String(repeating: "─", count: max(1, width - 2)))┤",
                "│ ctrl+q approve · esc deny │",
                "╰─\(String(repeating: "─", count: max(1, width - 2)))╯",
            ].joined(separator: "\r\n")
        default:
            return [
                "\u{1B}[48;5;237m┃ Approve command?\u{1B}[0m",
                "\u{1B}[48;5;238m┃ \u{1B}[1m1 (●) Yes\u{1B}[0m",
                "\u{1B}[48;5;237m┃ 2 (○) No\u{1B}[0m",
                "\u{1B}[2m1-2 select · esc cancel\u{1B}[0m",
            ].joined(separator: "\r\n")
        }
    }

    @Test func allDialogParsersResistFuzzedAndMutatedScreens() throws {
        try FuzzRunner.check(
            label: "all-dialog-parsers",
            baseSeed: 0xD1A1_0001,
            iterations: 250,
            generate: { rng -> String in
                switch rng.nextInt(in: 0...3) {
                case 0:
                    return FuzzGenerators.ansiScreen(rng: &rng, rowCountRange: 0...32)
                case 1:
                    return Self.makeStructuredDialogScreen(rng: &rng)
                case 2:
                    let structured = Self.makeStructuredDialogScreen(rng: &rng)
                    return ByteMutator.mutateUTF8(structured, steps: rng.nextInt(in: 1...4), rng: &rng)
                default:
                    let raw = FuzzGenerators.interestingBytes(rng: &rng, countRange: 0...300)
                    return String(decoding: raw, as: UTF8.self)
                }
            },
            shrink: { text, fails in
                FuzzShrinker.shrinkString(text, fails: fails)
            },
            describe: { FuzzRunner.preview($0) },
            property: { raw in
                let screen = ANSIScreenDecoder.decode(raw)
                let results: [DialogParseResult] = [
                    ClaudeDialogParser.parse(screen),
                    CodexDialogParser.parse(screen),
                    AgyDialogParser.parse(screen),
                    OpenCodeDialogParser.parse(screen),
                    GrokDialogParser.parse(screen),
                    OMPDialogParser.parse(screen),
                    PiDialogParser.parse(screen),
                ]
                for result in results {
                    if case .dialog(let dialog) = result {
                        guard dialog.fingerprint.value.count == 64 else {
                            throw FuzzInvariantViolation("parsed dialog fingerprint length \(dialog.fingerprint.value.count) != 64")
                        }
                    }
                }
                _ = ClaudeInputBox.locate(in: screen)
                _ = CodexComposer.locate(in: screen)
                _ = CodexPlanPrompt.shows(in: screen)
                _ = CodexQueuedNotice.shows(answerTo: "question", in: screen)
                for row in screen.rows {
                    _ = DialogRowScanner.numberedOption(in: row, pointer: DialogRowScanner.claudePointer)
                    _ = DialogRowScanner.numberedOption(in: row, pointer: DialogRowScanner.codexPointer)
                }
            }
        )
    }

    @Test func dialogParsersHandleEmptyAndExtremeDimensionScreens() throws {
        let edgeScreens = [
            "",
            "\n\n\n",
            "\r\n\r\n",
            String(repeating: "─", count: 500),
            String(repeating: "中", count: 300),
            String(repeating: "\u{1B}[38;2;255;0;128m", count: 200),
            (0..<120).map { "\($0). option \($0)" }.joined(separator: "\n"),
        ]
        for raw in edgeScreens {
            let screen = ANSIScreenDecoder.decode(raw)
            _ = ClaudeDialogParser.parse(screen)
            _ = CodexDialogParser.parse(screen)
            _ = AgyDialogParser.parse(screen)
            _ = OpenCodeDialogParser.parse(screen)
            _ = GrokDialogParser.parse(screen)
            _ = OMPDialogParser.parse(screen)
            _ = PiDialogParser.parse(screen)
        }
    }
}
