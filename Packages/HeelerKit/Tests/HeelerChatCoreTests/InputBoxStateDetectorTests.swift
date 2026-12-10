import Foundation
import Testing

@testable import HeelerCore
@testable import HeelerChatCore
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport

@Suite("Input box state detector")
struct InputBoxStateDetectorTests {
    static let claudeEmpty = [
        "claude-01-ready", "claude-15-c9-enterplanmode", "claude-21-c6-after", "claude-23-c7-after-esc",
        "claude-25-c8-after-digit3", "claude-29-c3-after-immediate",
    ]
    static let codexEmpty = ["codex-00-ready", "codex-03-x2-after-esc", "codex-11-x4-after-skip"]
    static let codexPlanPrompt = "codex-19-x3-implement-plan"
    static let dialogScreens = ScreenFixture.all.filter {
        !claudeEmpty.contains($0) && !codexEmpty.contains($0) && $0 != codexPlanPrompt
    }

    private static let cursor = SGR.reverse + " " + SGR.reset

    private func state(_ stem: String) throws -> InputBoxState {
        InputBoxStateDetector.detect(try ScreenFixture.screen(stem), program: ScreenFixture.program(stem))
    }

    @Test("Claude's empty box", arguments: claudeEmpty)
    func claudeEmptyBox(stem: String) throws {
        #expect(try state(stem) == .empty(placeholder: nil))
    }

    @Test("Codex's empty composer", arguments: codexEmpty)
    func codexEmptyComposer(stem: String) throws {
        #expect(try state(stem) == .empty(placeholder: "Ask Codex to do anything"))
    }

    @Test("A dialog in place of the box", arguments: dialogScreens)
    func dialog(stem: String) throws {
        #expect(try state(stem) == .dialog(title: nil))
    }

    @Test("Codex's plan selector is a dialog named by its title")
    func codexPlanPromptIsNamed() throws {
        #expect(try state(Self.codexPlanPrompt) == .dialog(title: "Implement this plan?"))
    }

    @Test("Only an empty box is sendable")
    func sendable() {
        #expect(InputBoxState.empty(placeholder: nil).isSendable)
        #expect(!InputBoxState.text("draft").isSendable)
        #expect(!InputBoxState.dialog(title: nil).isSendable)
        #expect(!InputBoxState.unknown("why").isSendable)
    }

    @Test("Oh My Pi: an approval resting on the band is a dialog, with or without a draft", arguments: [
        "omp-23-approval-a-ctrlq-early", "omp-24-approval-a-dialog", "omp-24-approval-d-typed-abc",
    ])
    func ompApprovalWithComposerBelowIsDialog(stem: String) throws {
        #expect(try state(stem) == .dialog(title: nil))
    }

    @Test("Oh My Pi: the plan review is a dialog")
    func ompPlanReviewIsDialog() throws {
        #expect(try state("omp-31-plan-review") == .dialog(title: nil))
    }

    /// Every Grok Build card holds a send as a dialog, the ones Heeler
    /// answers and the ones it leaves to the terminal alike.
    @Test("Grok Build: a card in the composer's place is a dialog", arguments: [
        "grok-12-permission-command", "grok-13-permission-compound", "grok-14-permission-edit", "grok-15-question",
        "grok-16-subagent-panel", "grok-23-rewind-confirm", "grok-25-fork-question",
    ])
    func grokCardsReadAsDialogs(stem: String) throws {
        #expect(try state(stem) == .dialog(title: nil))
    }

    /// The box's reader holds a send on every Antigravity CLI dialog,
    /// whether or not a card answers it: herdr 0.9.5 reports the file edit
    /// dialog idle, and Enter there accepts the edit.
    @Test("Antigravity CLI: a dialog in the box's place is a dialog", arguments: [
        "agy-30-perm-run-command-default-120x40", "agy-41-ask-question-single-120x40",
        "agy-44-ask-question-multi-120x40", "agy-47-perm-file-edit-default-120x40",
        "agy-48-perm-file-edit-default-40x30", "agy-52-perm-run-command-amend-120x40",
        "agy-12-trust-prompt-no-selected-40x30",
    ])
    func agyDialogsReadAsDialogs(stem: String) throws {
        #expect(try state(stem) == .dialog(title: nil))
    }

    // MARK: Claude, synthetic until captured

    /// Claude's box between its rules, with the mode line under it.
    private func claude(_ inputRows: [String], below: [String] = []) -> InputBoxState {
        let rows =
            ["⏺ Done.", "", SGR.claudeRule(60)] + inputRows + [SGR.claudeRule(60)] + below
            + ["  " + SGR.claudeInactive + "⏸ manual mode on" + SGR.reset]
        return InputBoxStateDetector.detect(ScreenFixture.synthetic(rows), program: .claude)
    }

    @Test("Claude: typed text, around or before the cursor (synthetic)")
    func claudeText() {
        #expect(claude(["❯\u{00A0}fix the tests" + Self.cursor]) == .text("fix the tests"))
        #expect(claude(["❯\u{00A0}fix " + SGR.reverse + "t" + SGR.reset + "he tests"]) == .text("fix the tests"))
        #expect(claude(["❯\u{00A0}first line", "  second line" + Self.cursor]) == .text("first line\nsecond line"))
    }

    @Test("Claude: a placeholder is empty, except the queued-message edit hint (synthetic)")
    func claudePlaceholder() {
        func hint(_ text: String) -> String {
            "❯\u{00A0}" + SGR.reverse + String(text.prefix(1)) + SGR.reset + SGR.dim + String(text.dropFirst()) + SGR.reset
        }
        #expect(claude([hint("Try \"fix lint errors\"")]) == .empty(placeholder: "Try \"fix lint errors\""))
        #expect(
            claude([hint("Press up to edit queued messages")])
                == .empty(placeholder: "Press up to edit queued messages"))
        // Enter would edit the selected queued message instead of sending.
        #expect(
            claude([hint("Press Enter to edit the selected message")])
                == .overlay("Press Enter to edit the selected message"))
        #expect(claude([hint("Something new")]) == .empty(placeholder: "Something new"))
    }

    /// After a turn Claude may fill the empty box with a prompt suggestion:
    /// any text, dim like a placeholder, which typing replaces. Claude Code
    /// 2.1.311 draws it dim with no color in every theme, with no cursor
    /// cell while the pane is unfocused (live, 2026-10-27).
    @Test("Claude: a prompt suggestion is an empty box (synthetic)")
    func claudePromptSuggestion() {
        let suggestion = "draft the email to the partner team"
        #expect(
            claude(["❯\u{00A0}" + SGR.reset + SGR.dim + suggestion + SGR.reset])
                == .empty(placeholder: suggestion))
        #expect(
            claude(["❯\u{00A0}" + SGR.reverse + "d" + SGR.reset + SGR.dim + suggestion.dropFirst() + SGR.reset])
                == .empty(placeholder: suggestion))
    }

    private static func ompScreen(_ after: String, above: [String] = []) -> ANSIScreen {
        let band = SGR.bg(15, 18, 22) + " π > model > ~/project ▶──2%──────┃──1M─ " + SGR.reset
        return ScreenFixture.synthetic(above + [band, "╰─ " + after])
    }

    @Test("Oh My Pi: a faint prediction is an empty box (synthetic)")
    func ompPrediction() {
        let ghost = SGR.dim + "run the tests" + SGR.reset
        #expect(InputBoxStateDetector.detect(Self.ompScreen(ghost), program: .omp) == .empty(placeholder: nil))
        let hint = "   \u{F0636} \u{F0312} " + SGR.italic + "to see 1 running agent" + SGR.reset
        #expect(InputBoxStateDetector.detect(Self.ompScreen(ghost + hint), program: .omp) == .empty(placeholder: nil))
        #expect(
            InputBoxStateDetector.detect(
                Self.ompScreen("run" + SGR.dim + " the tests" + SGR.reset), program: .omp) == .text("run"))
        #expect(
            InputBoxStateDetector.detect(
                Self.ompScreen("run" + SGR.dim + " the tests" + SGR.reset + hint), program: .omp) == .text("run"))
        #expect(
            InputBoxStateDetector.detect(Self.ompScreen("run the tests"), program: .omp) == .text("run the tests"))
        #expect(
            InputBoxStateDetector.detect(Self.ompScreen(ghost, above: ["╰──────╯"]), program: .omp)
                == .dialog(title: nil))
        #expect(
            InputBoxStateDetector.detect(
                Self.ompScreen(ghost, above: ["╭──────╮", "│ item │", "╰──────╯"]), program: .omp)
                == .overlay("╰──────╯"))
    }

    @Test("Claude: shell mode, empty or with a command (synthetic)")
    func claudeShellMode() {
        #expect(claude(["!\u{00A0}ls -la" + Self.cursor]) == .shellMode("ls -la"))
        #expect(claude(["!\u{00A0}" + Self.cursor]) == .shellMode(""))
    }

    @Test("Claude: suggestions under an empty box (synthetic)")
    func claudeSuggestions() {
        let row = "  /compact     Clear conversation history but keep a summary"
        #expect(claude(["❯\u{00A0}" + Self.cursor], below: [row]) == .overlay(row.trimmingCharacters(in: .whitespaces)))
    }

    @Test("Claude: a past prompt on its background is not the box (synthetic)")
    func claudeHistoryPrompt() {
        let history = SGR.bg(55, 55, 55) + "❯ fix the tests" + SGR.reset
        #expect(claude([history]) == .unknown("Claude's input box is not on screen."))
        let screen = ScreenFixture.synthetic(["⏺ Working on it…", "", "  ⎿  Running tests"])
        #expect(InputBoxStateDetector.detect(screen, program: .claude) == .unknown("Claude's input box is not on screen."))
    }

    // MARK: Codex, synthetic until captured

    /// Codex's composer rows, a blank row, `below`, and the footer.
    private func codex(_ rows: [String], above: [String] = [], below: [String] = []) -> InputBoxState {
        let screen = ScreenFixture.synthetic(
            ["• Done.", ""] + above + rows + [""] + below + ["  " + SGR.bold + "? " + SGR.reset + "for shortcuts"])
        return InputBoxStateDetector.detect(screen, program: .codex)
    }

    private static let prompt = SGR.bold + "›" + SGR.reset + " "

    @Test("Codex: a draft, on one row or wrapped (synthetic)")
    func codexText() {
        #expect(codex([Self.prompt + "fix the tests"]) == .text("fix the tests"))
        #expect(codex([Self.prompt + "first line", "  second line"]) == .text("first line\nsecond line"))
    }

    @Test("Codex: placeholders, including one cut short (synthetic)")
    func codexPlaceholder() {
        func placeholder(_ text: String) -> String { Self.prompt + SGR.dim + text + SGR.reset }
        #expect(codex([placeholder("Ask a follow-up question")]) == .empty(placeholder: "Ask a follow-up question"))
        #expect(codex([placeholder("Ask Codex to do a…")]) == .empty(placeholder: "Ask Codex to do a…"))
        #expect(
            codex([placeholder("Something else")])
                == .unknown("The composer shows \u{201C}Something else\u{201D}, which Heeler does not know."))
    }

    @Test("Codex: shell mode and disabled input (synthetic)")
    func codexModes() {
        #expect(codex([SGR.bold + SGR.fg(255, 100, 100) + "!" + SGR.reset + " ls"]) == .shellMode("ls"))
        #expect(codex([SGR.dim + "› Input disabled." + SGR.reset]) == .disabled("Input disabled."))
        let subAgent = "Viewing sub-agent \u{2014} direct input is disabled"
        #expect(codex([SGR.dim + "› " + subAgent + SGR.reset]) == .disabled(subAgent))
    }

    @Test("Codex: hints and popups around an empty composer (synthetic)")
    func codexOverlays() {
        let empty = Self.prompt + SGR.dim + "Ask Codex to do anything" + SGR.reset
        #expect(
            codex([empty], below: ["  esc again to edit previous message"])
                == .overlay("esc again to edit previous message"))
        #expect(
            codex([empty], above: ["  /model    choose what model to use", "  /review   review my changes", ""])
                == .overlay("/review   review my changes"))
    }

    @Test("Codex: no composer on screen (synthetic)")
    func codexMissing() {
        let screen = ScreenFixture.synthetic([
            "• Working (3s • esc to interrupt)", "", SGR.bold + SGR.dim + "›" + SGR.reset + " an earlier prompt",
        ])
        #expect(InputBoxStateDetector.detect(screen, program: .codex) == .unknown("Codex's composer is not on screen."))
    }

    /// Codex's panel in the composer's place while another app holds the
    /// conversation: Send holds with what to do there. The 62-column rows
    /// are as seen with codex-cli 0.169.0 on 2026-11-18, their emoji's glyph,
    /// background and where the key hints wrap assumed; the 100-column rows
    /// follow Codex's own snapshot of the panel
    /// (`external_writer_command_center_100`), its background assumed. The
    /// conversation above is invented.
    @Test("Codex: a conversation open in another app holds with what to do (synthetic)")
    func codexConversationOpenElsewhere() {
        let reason =
            "Codex reports this conversation open in another app. Close it there, then press R in the terminal. If no other app has it, Codex's shared server may hold it: codex app\u{2011}server daemon stop frees it, ending any other Codex on that server."
        let conversation = ["• Renamed the parser token kinds and updated every call site.", "  The lexer tests pass.", ""]
        func panel(_ text: String, width: Int) -> String {
            SGR.bg(52, 52, 52) + text.padding(toLength: width, withPad: " ", startingAt: 0) + SGR.reset
        }
        let narrow = ScreenFixture.synthetic(
            conversation + [
                panel("⚠ This conversation is open in another app", width: 62), panel("  r to retry", width: 62),
                panel("  Close it there and press R to continue here.", width: 62), "",
                "  r retry   f fork   ←/esc command center   ^c/q exit", "  ^t transcript",
            ])
        #expect(narrow.columns == 62)
        #expect(InputBoxStateDetector.detect(narrow, program: .codex) == .noComposer(reason))

        let title = "  🔒  This conversation is open in another app"
        let wide = ScreenFixture.synthetic(
            conversation + [
                panel("", width: 100), panel(title + String(repeating: " ", count: 42) + "r to retry", width: 100),
                panel("      Close it there and press R to continue here.", width: 100), panel("", width: 100),
                "   r retry   f fork   ←/esc command center   ⌃c/q exit   ⌃t transcript",
            ])
        #expect(wide.columns == 100)
        #expect(InputBoxStateDetector.detect(wide, program: .codex) == .noComposer(reason))

        // Quoted in the conversation, it is no panel: above an empty composer;
        // and where the composer is missing for another reason, within a line
        // even with the panel's other lines below it, after a bullet, with
        // other words after it, or alone.
        let empty = Self.prompt + SGR.dim + "Ask Codex to do anything" + SGR.reset
        let quotedPanel = "  It said: This conversation is open in another app, r to retry."
        #expect(codex([empty], above: [quotedPanel, ""]) == .empty(placeholder: "Ask Codex to do anything"))
        let quotes = [
            [quotedPanel, "  Close it there and press R to continue here.", "", "  r retry   f fork"],
            ["• This conversation is open in another app", "  r to retry is what it offers."],
            ["  This conversation is open in another app. Then r to retry worked."],
            ["  It said: This conversation is open in another app."],
        ]
        for quote in quotes {
            let screen = ScreenFixture.synthetic(["• Working (3s • esc to interrupt)", ""] + quote)
            #expect(InputBoxStateDetector.detect(screen, program: .codex) == .unknown("Codex's composer is not on screen."))
        }
    }
}
