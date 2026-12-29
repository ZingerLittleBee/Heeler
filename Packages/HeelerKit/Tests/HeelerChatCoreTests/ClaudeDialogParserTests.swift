import Foundation
import Testing

@testable import HeelerCore
@testable import HeelerChatCore
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport

@Suite("Claude dialog parser")
struct ClaudeDialogParserTests {
    private static let probeDirectory = "/private/tmp/heeler-tmp-chat2/probe-claude"

    private func dialog(_ stem: String) throws -> BlockedDialog {
        let result = ClaudeDialogParser.parse(try ScreenFixture.screen(stem))
        return try #require(result.dialog, "\(stem) parsed as \(result)")
    }

    @Test("A multi-select answer typed into the Other row, and its review")
    func multiSelectTypedAnswer() throws {
        let focused = try dialog("claude-52-ask-multiselect-typed")
        #expect(focused.isMultiSelect)
        #expect(focused.focus.inputText == "Mango, kiwi")
        #expect(focused.options.first { $0.role == .otherText }?.isChecked == true)
        for stem in ["claude-53-ask-multiselect-typed-submit", "claude-54-ask-multiselect-typed-next"] {
            let left = try dialog(stem)
            #expect(left.options.first { $0.ordinal == left.focus.focusedOrdinal }?.role == .next)
            #expect(left.options.first { $0.role == .otherText }?.input == .text("Mango, kiwi"))
        }
        let review = try dialog("claude-55-ask-multiselect-typed-review")
        #expect(review.kind == .claudeQuestionReview)
        #expect(review.subject.reviewAnswers.map(\.answer) == [#"Red, "Mango, kiwi""#, #""extra \"large\"""#])
    }

    @Test("A Bash permission dialog")
    func bash() throws {
        let dialog = try dialog("claude-02-c1-bash-blocked")
        #expect(dialog.kind == .claudeBash)
        #expect(dialog.program == .claude)
        #expect(dialog.title == "Bash command")
        #expect(dialog.sourceSuffix == nil)
        #expect(dialog.positionLabel == nil)
        #expect(dialog.body == ["Create empty file c1.txt", "touch c1.txt", "Do you want to proceed?"])
        #expect(
            dialog.options.map(\.label) == [
                "Yes", "Yes, and always allow access to \(Self.probeDirectory) from this project",
                "Yes, and switch to auto mode", "No",
            ])
        #expect(dialog.options.map(\.number) == [1, 2, 3, 4])
        #expect(dialog.options.map(\.ordinal) == [1, 2, 3, 4])
        #expect(dialog.options.map(\.role) == [.approve, .approvePersistent, .approveModeSwitch, .decline])
        #expect(dialog.options[2].detail == "auto mode handles these prompts for you")
        #expect(dialog.focus == DialogFocusState(focusedOrdinal: 1))
        #expect(dialog.subject.command == "touch c1.txt")
        #expect(dialog.subject.commandDescription == "Create empty file c1.txt")
        #expect(dialog.rows == 11..<25)
    }

    @Test("A Read file dialog names its path, wrapped at the phone's width")
    func readFile() throws {
        let dialog = try dialog("claude-43-c12-read-file")
        #expect(dialog.kind == .claudeFileRead)
        #expect(dialog.title == "Read file")
        #expect(
            dialog.subject.filePath
                == "/var/folders/zz/probe0placeholder00000000000gn/T/heeler.hnDAu48H/"
                + "stage-474a20ea-59f3-48eb-8639-56c1977b6d41/image.jpg")
        #expect(dialog.options.map(\.label) == ["Yes", "No"])
        #expect(dialog.options.map(\.role) == [.approve, .decline])
        #expect(dialog.focus == DialogFocusState(focusedOrdinal: 1))
    }

    @Test("A persistent approval says what it keeps")
    func persistenceNotes() throws {
        let folder = try dialog("claude-02-c1-bash-blocked").options[1]
        #expect(folder.persistenceNote(program: .claude) == "Lets Claude work in this folder for the session.")
        // Wrapped at the phone's width.
        let narrow = try dialog("claude-28-n1-narrow-bash-later").options[1]
        #expect(narrow.role == .approvePersistent)
        #expect(narrow.persistenceNote(program: .claude) == "Lets Claude work in this folder for the session.")
        let domain = try dialog("claude-24-c8-webfetch").options[1]
        #expect(domain.role == .approvePersistent)
        #expect(domain.persistenceNote(program: .claude) == "Saves a rule, so this isn't asked again.")
        let codex = try #require(
            CodexDialogParser.parse(try ScreenFixture.screen("codex-01-x1-exec")).dialog?.options[1])
        #expect(codex.role == .approvePersistent)
        #expect(codex.persistenceNote(program: .codex) == "Saves a rule, so this isn't asked again.")
    }

    @Test(
        "Bash dialogs from every probe name their command",
        arguments: [
            "claude-03-c1-focus-no", "claude-03-bash-touch-permission", "claude-26-c10-subagent-ask",
            "claude-27-n1-narrow-bash", "claude-28-n1-narrow-bash-later", "claude-30-par-first",
            "claude-31-par-second",
        ])
    func bashCommands(stem: String) throws {
        let expected: [String: (command: String, description: String)] = [
            "claude-03-c1-focus-no": ("touch c1.txt", "Create empty file c1.txt"),
            "claude-03-bash-touch-permission": ("touch heeler-probe.txt", "Create empty probe file"),
            "claude-26-c10-subagent-ask": ("touch sub.txt && echo ok", "Create empty file sub.txt"),
            "claude-27-n1-narrow-bash": ("touch n1.txt", "Create empty file n1.txt"),
            "claude-28-n1-narrow-bash-later": ("touch n1.txt", "Create empty file n1.txt"),
            "claude-30-par-first": ("touch par-a.txt", "Create empty file par-a.txt"),
            "claude-31-par-second": ("touch par-b.txt", "Create empty file par-b.txt"),
        ]
        let want = try #require(expected[stem])
        let dialog = try dialog(stem)
        #expect(dialog.kind == .claudeBash)
        #expect(dialog.title == "Bash command")
        #expect(dialog.subject.command == want.command)
        #expect(dialog.subject.commandDescription == want.description)
        #expect(dialog.body == [want.description, want.command, "Do you want to proceed?"])
        #expect(dialog.options.map(\.role) == [.approve, .approvePersistent, .approveModeSwitch, .decline])
    }

    @Test(
        "A 40-column redraw: residue after No, a path cut mid-word, a cut description",
        arguments: [
            "claude-27-n1-narrow-bash", "claude-28-n1-narrow-bash-later", "claude-30-par-first",
            "claude-31-par-second",
        ])
    func narrowRedraw(stem: String) throws {
        let dialog = try dialog(stem)
        // `4. No` is followed by a stale grey `r you`.
        #expect(dialog.options[3].label == "No")
        #expect(dialog.options[3].detail == nil)
        // The path breaks at the box's edge: `…/prob` + `e-claude`.
        #expect(dialog.options[1].label == "Yes, and always allow access to \(Self.probeDirectory) from this project")
        #expect(dialog.options[2].label == "Yes, and switch to auto mode")
        #expect(dialog.options[2].detail == "auto mode handles these prompts")
    }

    @Test("The arrow keys move focus without changing the dialog")
    func focusMoves() throws {
        let start = try dialog("claude-02-c1-bash-blocked")
        let onNo = try dialog("claude-03-c1-focus-no")
        #expect(onNo.focus == DialogFocusState(focusedOrdinal: 4))
        #expect(onNo.options.map(\.isFocused) == [false, false, false, true])
        #expect(onNo.fingerprint == start.fingerprint)
    }

    @Test("Tab turns the No row into a note field")
    func declineNoteField() throws {
        let start = try dialog("claude-02-c1-bash-blocked")
        let empty = try dialog("claude-04-c1-tab-on-no")
        #expect(empty.options[3].label == "No")
        #expect(empty.options[3].role == .decline)
        #expect(empty.options[3].input == .placeholder("and tell Claude what to do differently"))
        #expect(empty.focus == DialogFocusState(focusedOrdinal: 4, feedbackOrdinal: 4))

        let note = "Do not create it; reply with the single word skipped"
        let typed = try dialog("claude-05-c1-pasted-feedback")
        #expect(typed.options[3].label == "No")
        #expect(typed.options[3].input == .text(note))
        #expect(typed.focus == DialogFocusState(focusedOrdinal: 4, inputText: note, feedbackOrdinal: 4))
        #expect(empty.fingerprint == start.fingerprint)
        #expect(typed.fingerprint == start.fingerprint)
    }

    @Test("Tab turns the Yes row into a note field")
    func approveNoteField() throws {
        let empty = try dialog("claude-06-c2-tab-on-yes")
        #expect(empty.options[0].label == "Yes")
        #expect(empty.options[0].role == .approve)
        #expect(empty.options[0].input == .placeholder("and tell Claude what to do next"))
        #expect(empty.focus == DialogFocusState(focusedOrdinal: 1, feedbackOrdinal: 1))

        let typed = try dialog("claude-07-c2-pasted")
        #expect(typed.focus.inputText == "after it succeeds, reply with the single word created")
        #expect(typed.focus.feedbackOrdinal == 1)
        #expect(typed.fingerprint == empty.fingerprint)
    }

    @Test("A question with the session's name in the rule under it")
    func questionOverALabeledRule() throws {
        // Claude Code 2.1.301 at the phone's 62-column grid, in a named session.
        let dialog = try dialog("claude-39-c8-phone-question-titled-rule")
        #expect(dialog.kind == .claudeQuestion)
        #expect(dialog.title == "Which size?")
        #expect(dialog.options.map(\.label) == ["Small", "Large", "Type something.", "Chat about this"])
        #expect(dialog.options.map(\.role) == [.answer, .answer, .otherText, .chat])
        #expect(dialog.focus == DialogFocusState(focusedOrdinal: 1))
    }

    @Test("A later question page with blank rows above the session's rule")
    func laterQuestionPageOverAPaddedLabeledRule() throws {
        // The second of two questions keeps the first page's height, so
        // four blank rows separate its footer from the rule.
        let dialog = try dialog("claude-41-c8-phone-question2-padded-rule")
        #expect(dialog.kind == .claudeQuestion)
        #expect(dialog.title == "Which size?")
        #expect(dialog.progress == "Size")
        #expect(dialog.options.map(\.label) == ["Small", "Large", "Type something.", "Chat about this"])
        #expect(dialog.options.map(\.role) == [.answer, .answer, .otherText, .chat])
        #expect(dialog.focus == DialogFocusState(focusedOrdinal: 1))
    }

    @Test("A question whose top is off screen offers its answers' digits unless its field has the focus")
    func questionWithItsTopOffScreen() throws {
        let onField = try #require(
            ClaudeDialogParser.parse(try ScreenFixture.screen("claude-48-c14-keyboard-question-clipped-field")).excerpt)
        #expect(onField.isQuestion)
        #expect(onField.numbered.isEmpty)
        let onOption = try #require(
            ClaudeDialogParser.parse(try ScreenFixture.screen("claude-49-c14-keyboard-question-clipped")).excerpt)
        #expect(onOption.isQuestion)
        #expect(onOption.numbered == [1: "Small", 2: "Medium", 3: "Large"])
    }

    @Test("A question beside the diff panel reads at the dialog's own width")
    func questionBesideTheDiffPanel() throws {
        let dialog = try #require(
            ClaudeDialogParser.parse(try ScreenFixture.screen("claude-56-diff-panel-question")).dialog)
        #expect(dialog.kind == .claudeQuestion)
        #expect(dialog.options.map(\.label).prefix(2) == ["Keep", "Revert"])
        let divided = try #require(
            ClaudeDialogParser.parse(try ScreenFixture.screen("claude-57-diff-panel-divider-question")).dialog)
        #expect(divided.options.map(\.label).prefix(2) == ["Keep", "Revert"])
        let short = try #require(
            ClaudeDialogParser.parse(try ScreenFixture.screen("claude-58-diff-panel-short-pane-question")).dialog)
        #expect(short.options.map(\.label).prefix(2) == ["One", "Two"])
    }

    @Test("A question over an input box that holds text reads as a held card")
    func questionOverDraftInBox() throws {
        let held = try dialog("claude-59-question-over-draft-in-box")
        let free = try dialog("claude-60-question-no-draft")
        #expect(held.kind == .claudeQuestion)
        #expect(held.title == "Which color do you pick?")
        #expect(held.options.map(\.label) == free.options.map(\.label))
        #expect(held.options.map(\.label) == ["Red", "Green", "Blue", "Type something else"])
        #expect(held.focus.composerDraftGuard)
        #expect(held.answersHeld)
        #expect(held.note == DialogPlanError.inputBoxTextNotice)
        #expect(!free.focus.composerDraftGuard)
        #expect(!free.answersHeld)
        #expect(free.note == nil)
    }

    @Test("The first of two questions over an input box that holds text is held too")
    func twoQuestionsOverDraftInBox() throws {
        let held = try dialog("claude-61-two-questions-over-draft-in-box")
        #expect(held.kind == .claudeQuestion)
        #expect(held.options.map(\.label) == ["Red", "Green", "Blue", "Type something else"])
        #expect(held.subject.questionHeaders == ["Pick", "Size"])
        #expect(held.focus.composerDraftGuard)
        #expect(held.answersHeld)
    }

    @Test(
        "A question whose footer Claude Code cuts to fit a narrow screen still reads",
        arguments: [
            ("claude-62-ask-single-narrow-52", false),
            ("claude-63-ask-multiselect-narrow-46", true),
            ("claude-64-ask-multiselect-phone-67", true),
        ])
    func questionWithACutFooter(_ stem: String, _ multiSelect: Bool) throws {
        let question = try dialog(stem)
        #expect(question.kind == .claudeQuestion)
        #expect(question.title == "Which color do you pick?")
        #expect(question.isMultiSelect == multiSelect)
        #expect(question.options.map(\.label).prefix(4) == ["Red", "Green", "Blue", "Type something else"])
    }

    @Test("An input box under a screen that is not a held question is still no dialog")
    func boxWithoutQuestionIsNoDialog() throws {
        var rows = try ScreenFixture.text("claude-59-question-over-draft-in-box").components(separatedBy: "\r\n")
        let footer = try #require(rows.firstIndex { $0.contains("Send or clear your message") })
        rows[footer] = ""
        #expect(ClaudeDialogParser.parse(ScreenFixture.synthetic(rows)) == .none)
    }

    @Test("Any other colored row over the footer is not a live question")
    func questionOverAStrayRow() throws {
        var rows = try ScreenFixture.text("claude-39-c8-phone-question-titled-rule").components(separatedBy: "\r\n")
        let footer = try #require(rows.lastIndex { $0.contains("Esc to cancel") })
        rows[footer - 1] = SGR.reset + " " + SGR.fg(229, 192, 123) + "3 more lines to go" + SGR.reset
        #expect(ClaudeDialogParser.parse(ScreenFixture.synthetic(rows)).dialog == nil)
    }

    @Test("A question with previews")
    func questionWithPreviews() throws {
        // Claude Code 2.1.301 draws the focused option's preview in a box
        // beside the list, the question's notes under it, and `Chat about
        // this` without a number.
        let dialog = try dialog("claude-42-c8-phone-question-previews")
        #expect(dialog.kind == .claudeQuestion)
        #expect(dialog.title == "Which layout?")
        #expect(dialog.progress == "Layout")
        #expect(dialog.options.map(\.label) == ["A", "B", "Chat about this"])
        #expect(dialog.options.map(\.role) == [.answer, .answer, .chat])
        #expect(dialog.options.map(\.number) == [1, 2, nil])
        #expect(dialog.subject.showsPreviews)
        #expect(dialog.subject.previewLines == ["header", "content"])
        #expect(dialog.focus == DialogFocusState(focusedOrdinal: 1))
    }

    @Test("A question with previews whose open, empty notes show the cursor on their placeholder")
    func questionWithPreviewsNotesOpenUnderCursor() throws {
        let dialog = try dialog("claude-50-preview-notes-open-cursor")
        #expect(dialog.subject.showsPreviews)
        #expect(dialog.focus == DialogFocusState(focusedOrdinal: 1, notesText: ""))
    }

    @Test("A multi-select question page")
    func multiSelectQuestion() throws {
        let dialog = try dialog("claude-08-c4-auq-q1")
        #expect(dialog.kind == .claudeQuestion)
        #expect(dialog.title == "Which colors?")
        #expect(dialog.body.isEmpty)
        #expect(dialog.progress == "Colors")
        #expect(dialog.subject.question == "Which colors?")
        #expect(dialog.subject.questionHeaders == ["Colors", "Size"])
        #expect(
            dialog.options.map(\.label) == ["Red", "Green", "Blue", "Type something", "Next", "Chat about this"])
        #expect(dialog.options.map(\.number) == [1, 2, 3, 4, nil, 5])
        #expect(dialog.options.map(\.ordinal) == [1, 2, 3, 4, 5, 6])
        #expect(dialog.options.map(\.role) == [.answer, .answer, .answer, .otherText, .next, .chat])
        #expect(dialog.options.map(\.isChecked) == [false, false, false, false, nil, nil])
        #expect(dialog.options.map(\.detail) == ["Red", "Green", "Blue", nil, nil, nil])
        #expect(dialog.options[3].input == .placeholder("Type something"))
        #expect(dialog.focus == DialogFocusState(focusedOrdinal: 1))
        #expect(dialog.rows == 23..<40)
    }

    @Test("Digits check answers in place; arrows reach Next")
    func multiSelectChecks() throws {
        let start = try dialog("claude-08-c4-auq-q1")
        let toggled = try dialog("claude-09-c4-toggled")
        #expect(toggled.options.map(\.isChecked) == [true, false, true, false, nil, nil])
        #expect(toggled.focus == DialogFocusState(focusedOrdinal: 1, checked: [1, 3]))

        let onNext = try dialog("claude-10-c4-focus-next")
        #expect(onNext.options[4].isFocused)
        #expect(onNext.focus == DialogFocusState(focusedOrdinal: 5, checked: [1, 3]))
        #expect(toggled.fingerprint == start.fingerprint)
        #expect(onNext.fingerprint == start.fingerprint)
    }

    @Test("A single-select page and its Other row as the user types into it")
    func singleSelectQuestion() throws {
        let page = try dialog("claude-11-c4-q2")
        #expect(page.kind == .claudeQuestion)
        #expect(page.title == "Which size?")
        #expect(page.progress == "Size")
        #expect(page.options.map(\.label) == ["Small", "Large", "Type something.", "Chat about this"])
        #expect(page.options.map(\.number) == [1, 2, 3, 4])
        #expect(page.options.map(\.role) == [.answer, .answer, .otherText, .chat])
        #expect(page.options.map(\.isChecked) == [nil, nil, nil, nil])
        #expect(page.options[2].input == .placeholder("Type something."))
        #expect(page.focus == DialogFocusState(focusedOrdinal: 1))

        let focused = try dialog("claude-12-c4-q2-digit3")
        #expect(focused.focus == DialogFocusState(focusedOrdinal: 3))
        #expect(focused.options[2].input == .placeholder("Type something."))

        let typed = try dialog("claude-13-c4-q2-pasted")
        #expect(typed.options[2].label == "Type something.")
        #expect(typed.options[2].input == .text("Medium"))
        #expect(typed.focus == DialogFocusState(focusedOrdinal: 3, inputText: "Medium"))
        #expect(focused.fingerprint == page.fingerprint)
        #expect(typed.fingerprint == page.fingerprint)
    }

    @Test("A review page over the rule with the session's name, with no footer")
    func reviewOverALabeledRule() throws {
        let dialog = try dialog("claude-40-c8-phone-review-titled-rule")
        #expect(dialog.kind == .claudeQuestionReview)
        #expect(dialog.body == ["● Which colors?", "→ Red, Blue", "Ready to submit your answers?"])
        #expect(dialog.options.map(\.label) == ["Submit answers", "Cancel"])
    }

    @Test("The review page after the last question")
    func reviewPage() throws {
        let dialog = try dialog("claude-14-c4-review")
        #expect(dialog.kind == .claudeQuestionReview)
        #expect(dialog.title == "Review your answers")
        #expect(dialog.progress == "Review your answers")
        #expect(
            dialog.body == [
                "● Which colors?", "→ Red, Blue", "● Which size?", "→ Medium", "Ready to submit your answers?",
            ])
        #expect(dialog.options.map(\.label) == ["Submit answers", "Cancel"])
        #expect(dialog.options.map(\.role) == [.submit, .cancel])
        #expect(dialog.focus == DialogFocusState(focusedOrdinal: 1))
        #expect(dialog.subject.questionHeaders == ["Colors", "Size"])
        #expect(
            dialog.subject.reviewAnswers == [
                .init(question: "Which colors?", answer: "Red, Blue"), .init(question: "Which size?", answer: "Medium"),
            ])
    }

    @Test("A review at the phone's grid: long questions behind a quote bar, answers wrapped at the arrow")
    func reviewWrappedAtPhoneWidth() throws {
        let dialog = try dialog("claude-45-c13-phone-long-review-wrapped")
        #expect(dialog.kind == .claudeQuestionReview)
        #expect(dialog.options.map(\.role) == [.submit, .cancel])
        #expect(
            dialog.subject.reviewAnswers == [
                .init(
                    question:
                        "Which storage approach should the sync service use for offline drafts, given that the app must keep working on flaky networks and older devices?",
                    answer: "SQLite with a write-ahead log, synced in batches (Recommended)"),
                .init(
                    question:
                        "How should conflicts be resolved when the same draft was edited on two devices before either of them reconnected to the server?",
                    answer: "Last writer wins, keeping the older copy in history (Recommended)"),
                .init(
                    question:
                        "When should the app retry uploads that failed, and how long should it keep trying before it gives up and tells the user about the failure?",
                    answer: "Exponential backoff up to an hour, then notify (Recommended)"),
            ])
    }

    @Test("A path the quote-bar box cuts mid-word is rejoined without a space")
    func questionPathCutByTheBox() throws {
        var rows = try ScreenFixture.text("claude-44-c13-phone-long-q1").components(separatedBy: "\r\n")
        let first = try #require(rows.lastIndex { $0.contains("Which storage approach") })
        let bar = SGR.reset + SGR.dim + "\u{2502}" + SGR.reset + " " + SGR.reset + SGR.bold
        let paths = [
            "/home/anon/projects/app/data/mockups-1277/shots/A-icon-pill.png",
            "/home/anon/projects/app/data/mockups-1277/shots/B-long-press-menu.png",
        ]
        let gap = SGR.reset + SGR.dim + "\u{2502}" + SGR.reset
        var drawn = [bar + "Which mockup should the app use? Shots:" + SGR.reset, gap]
        for path in paths {
            var rest = Substring(path)
            while !rest.isEmpty {
                let cut = rest.prefix(57)
                drawn.append(bar + cut + SGR.reset)
                rest = rest.dropFirst(57)
            }
            drawn.append(gap)
        }
        drawn.removeLast()
        rows.replaceSubrange(first..<first + 3, with: drawn)
        let dialog = try #require(ClaudeDialogParser.parse(ScreenFixture.synthetic(rows)).dialog)
        #expect(dialog.title == "Which mockup should the app use? Shots: \(paths[0]) \(paths[1])")
    }

    @Test("A question card shows the call's own text where the rows the screen wrapped read differently")
    func questionCardTextFollowsTheCall() throws {
        var rows = try ScreenFixture.text("claude-44-c13-phone-long-q1").components(separatedBy: "\r\n")
        let first = try #require(rows.lastIndex { $0.contains("Which storage approach") })
        let bar = SGR.reset + SGR.dim + "\u{2502}" + SGR.reset + " " + SGR.reset + SGR.bold
        let question =
            "The analysis is finished as a local document, /home/user/projects/app/data/mockups-1277/shots/ANALYSIS_20261226d.md, with no issue or PR."
        var drawn: [String] = []
        var line = ""
        for word in question.split(separator: " ") {
            var rest = Substring(word)
            while !rest.isEmpty {
                let room = 57 - line.count - (line.isEmpty ? 0 : 1)
                if rest.count <= room {
                    line += (line.isEmpty ? "" : " ") + rest
                    rest = ""
                } else if rest.count <= 57 {
                    drawn.append(bar + line + SGR.reset)
                    line = String(rest)
                    rest = ""
                } else {
                    let take = max(room - 1, 0)
                    line += (line.isEmpty ? "" : " ") + rest.prefix(take)
                    rest = rest.dropFirst(take)
                    drawn.append(bar + line + SGR.reset)
                    line = ""
                }
            }
        }
        drawn.append(bar + line + SGR.reset)
        rows.replaceSubrange(first..<first + 3, with: drawn)
        let dialog = try #require(ClaudeDialogParser.parse(ScreenFixture.synthetic(rows)).dialog)
        let call = ChatPendingRequest(
            entryID: ChatEntryID("claude:1:tool:0"), callID: "toolu_1", kind: .question, toolName: "AskUserQuestion",
            summary: question, questions: [ChatQuestion(text: question, options: ["Yes", "No"])])
        let other = ChatPendingRequest(
            entryID: ChatEntryID("claude:1:tool:1"), callID: "toolu_2", kind: .question, toolName: "AskUserQuestion",
            summary: "Another question", questions: [ChatQuestion(text: "Another question", options: ["Yes", "No"])])
        #expect(BlockedCard(dialog: dialog, request: call).questionText == question)
        #expect(BlockedCard(dialog: dialog, request: other).questionText == dialog.title)
        #expect(BlockedCard(dialog: dialog, request: nil).questionText == dialog.title)
    }

    @Test("A 49-character path on its own row and an exact-width path both keep surrounding spaces")
    func questionStandaloneAndExactWidthPathsKeepSpaces() throws {
        let rule = String(repeating: "\u{2500}", count: 57)
        let bar = "  " + SGR.dim + "\u{2502}" + SGR.reset + " "
        func parseQuestion(_ body: [String]) throws -> String {
            let rows =
                [
                    rule,
                    "  " + SGR.bold + "Ask" + SGR.reset + SGR.claudeInactive + " \u{00B7} " + SGR.reset + "Next step",
                    "",
                ]
                + body.map { bar + $0 }
                + [
                    "  " + SGR.claudeAccent + "\u{276F} " + SGR.claudeInactive + "1. " + SGR.claudeAccent
                        + "Keep the file as-is" + SGR.reset,
                    "    " + SGR.claudeInactive + "2. " + SGR.reset + "Open a follow-up PR",
                    "",
                    "  " + SGR.claudeInactive + "\u{2191}/\u{2193} to navigate \u{00B7} enter to select \u{00B7} esc to cancel"
                        + SGR.reset,
                ]
            return try #require(ClaudeDialogParser.parse(ScreenFixture.synthetic(rows)).dialog?.title)
        }

        #expect(
            try parseQuestion([
                "Should we delete the old archived report folder at",
                "/private/tmp/hvap/proj/reports/longterm-analys.md",
                "now or keep it?",
            ])
                == "Should we delete the old archived report folder at /private/tmp/hvap/proj/reports/longterm-analys.md now or keep it?")
        #expect(
            try parseQuestion([
                "Should we delete the old archived report folder at",
                "/private/tmp/hvap/proj/reports/longterm-analysis.md",
                "before the next release?",
            ])
                == "Should we delete the old archived report folder at /private/tmp/hvap/proj/reports/longterm-analysis.md before the next release?")
        #expect(
            try parseQuestion([
                "Move /private/tmp/hvap/proj/reports/longterm-ana.md",
                "before the next release?",
            ]) == "Move /private/tmp/hvap/proj/reports/longterm-ana.md before the next release?")
    }

    @Test("Bash approval commands keep spaces after standalone paths and indented soft wraps")
    func bashCommandPathsKeepSpaces() throws {
        let rule = String(repeating: "\u{2500}", count: 57)
        let dashed = SGR.fg(80, 80, 80) + String(repeating: "\u{254C}", count: 57) + SGR.reset
        let bar = " " + SGR.dim + "\u{2502}" + SGR.reset + " "
        func parseCommand(_ body: [String]) throws -> String {
            let rows =
                [
                    rule,
                    " " + SGR.bold + SGR.claudeAccent + "Bash command" + SGR.reset,
                    dashed,
                ]
                + body
                + [
                    dashed,
                    " Do you want to proceed?",
                    " " + SGR.claudeAccent + "\u{276F} " + SGR.claudeInactive + "1. " + SGR.claudeAccent + "Yes"
                        + SGR.reset,
                    "   " + SGR.claudeInactive + "2. " + SGR.reset + "No",
                    "",
                    " " + SGR.claudeInactive + "Esc to cancel \u{00B7} Tab to amend" + SGR.reset,
                ]
            return try #require(ClaudeDialogParser.parse(ScreenFixture.synthetic(rows)).dialog?.subject.command)
        }

        #expect(
            try parseCommand([
                " rmdir",
                "  /private/tmp/hvap/proj/reports/longterm-analysis.md",
                "  old new",
            ]) == "rmdir /private/tmp/hvap/proj/reports/longterm-analysis.md old new")
        #expect(
            try parseCommand([
                bar + "touch /private/tmp/hvap/proj/reports/longterm-anal.md",
                bar + " /private/tmp/hvap/proj/reports/longterm-a.md",
            ]) == "touch /private/tmp/hvap/proj/reports/longterm-anal.md /private/tmp/hvap/proj/reports/longterm-a.md")
    }

    @Test("A long path wrapped after prose in a quoted question stays intact without a pending call")
    func questionPathWrappedAfterProseWithoutCall() throws {
        let rule = String(repeating: "\u{2500}", count: 57)
        let bar = "  " + SGR.dim + "\u{2502}" + SGR.reset + " "
        let rows = [
            rule,
            "  " + SGR.bold + "Ask" + SGR.reset + SGR.claudeInactive + " \u{00B7} " + SGR.reset + "Next step",
            "",
            bar + "Should we check /private/tmp/hab/proj/heeler-blocke",
            bar + "d-longterm/reports/rnotes/ANALYSIS_20261226d.md,",
            bar + "with no issue or PR yet?",
            "  " + SGR.claudeAccent + "\u{276F} " + SGR.claudeInactive + "1. " + SGR.claudeAccent + "Keep the file as-is" + SGR.reset,
            "       " + SGR.claudeInactive + "Leave the document untouched." + SGR.reset,
            "    " + SGR.claudeInactive + "2. " + SGR.reset + "Open a follow-up PR",
            "       " + SGR.claudeInactive + "Start implementing." + SGR.reset,
            "    " + SGR.claudeInactive + "3. Type something else" + SGR.reset,
            "",
            "  " + SGR.claudeInactive + "\u{2191}/\u{2193} to navigate \u{00B7} enter to select \u{00B7} esc to cancel" + SGR.reset,
        ]
        let dialog = try #require(ClaudeDialogParser.parse(ScreenFixture.synthetic(rows)).dialog)
        let expected =
            "Should we check /private/tmp/hab/proj/heeler-blocked-longterm/reports/rnotes/ANALYSIS_20261226d.md, with no issue or PR yet?"
        #expect(dialog.title == expected)
        #expect(BlockedCard(dialog: dialog, request: nil).questionText == expected)
    }

    @Test("A wrapped path ending with a comma at the box edge keeps the space before the next word")
    func questionPathCommaAtBoxEdgeKeepsSpace() throws {
        let rule = String(repeating: "\u{2500}", count: 57)
        let bar = "  " + SGR.dim + "\u{2502}" + SGR.reset + " "
        let rows = [
            rule,
            "  " + SGR.bold + "Ask" + SGR.reset + SGR.claudeInactive + " \u{00B7} " + SGR.reset + "Next step",
            "",
            bar + "Should we check /private/tmp/hab/proj/heeler-blocke",
            bar + "d-longterm/reports/rnotes/ANALYSIS_20261226d_ab.md,",
            bar + "with no issue or PR yet?",
            "  " + SGR.claudeAccent + "\u{276F} " + SGR.claudeInactive + "1. " + SGR.claudeAccent + "Keep the file as-is" + SGR.reset,
            "    " + SGR.claudeInactive + "2. " + SGR.reset + "Open a follow-up PR",
            "    " + SGR.claudeInactive + "3. Type something else" + SGR.reset,
            "",
            "  " + SGR.claudeInactive + "\u{2191}/\u{2193} to navigate \u{00B7} enter to select \u{00B7} esc to cancel" + SGR.reset,
        ]
        let dialog = try #require(ClaudeDialogParser.parse(ScreenFixture.synthetic(rows)).dialog)
        let expected =
            "Should we check /private/tmp/hab/proj/heeler-blocked-longterm/reports/rnotes/ANALYSIS_20261226d_ab.md, with no issue or PR yet?"
        #expect(dialog.title == expected)
        #expect(BlockedCard(dialog: dialog, request: nil).questionText == expected)
    }

    @Test("A review listing checked labels that hold a comma or a quote in quotes")
    func reviewQuotesCheckedLabels() throws {
        let dialog = try dialog("claude-47-c13-phone-mixed-review-quoted")
        #expect(
            dialog.subject.reviewAnswers == [
                .init(question: "Which size?", answer: "Large"),
                .init(
                    question:
                        "Which platforms should the first release support, given that the team has only two engineers and a fixed launch date in the spring?",
                    answer:
                        #""iPhone and iPad, sharing one universal build (Recommended)", "Mac, through Catalyst, if it costs under a week", "Apple Watch \"lite\" for notifications""#
                ),
                .init(
                    question: "What should the app be called on the store?",
                    answer: "Paper Trail, for drafts (working title)"),
            ])
    }

    @Test("A plan, whose numbered steps are not options")
    func plan() throws {
        let dialog = try dialog("claude-16-c6-exitplan-1")
        #expect(dialog.kind == .claudePlan)
        #expect(dialog.title == "Ready to code?")
        #expect(
            dialog.body == [
                "1. Create p.txt in \(Self.probeDirectory) containing the single word \"probe\".",
                "2. Verify by reading p.txt back and confirming its content is \"probe\".",
                "Claude has written up a plan and is ready to execute. Would you like to proceed?",
            ])
        #expect(
            dialog.options.map(\.label) == [
                "Yes, and use auto mode", "Yes, manually approve edits", "Tell Claude what to change",
            ])
        #expect(dialog.options.map(\.number) == [1, 2, 3])
        #expect(dialog.options.map(\.role) == [.approveModeSwitch, .approve, .otherText])
        #expect(dialog.options[2].detail == "shift+tab to approve with this feedback")
        #expect(dialog.options[2].input == .placeholder("Tell Claude what to change"))
        #expect(dialog.subject.planFilePath == "~/.claude/plans/spicy-dazzling-crescent.md")
        #expect(dialog.focus == DialogFocusState(focusedOrdinal: 1))
        #expect(dialog.rows == 4..<40)
    }

    @Test("The plan's feedback row as the user types into it")
    func planFeedbackRow() throws {
        let start = try dialog("claude-16-c6-exitplan-1")
        let focused = try dialog("claude-17-c6-digit3")
        #expect(focused.focus == DialogFocusState(focusedOrdinal: 3))

        let typed = try dialog("claude-18-c6-pasted")
        #expect(typed.options[2].label == "Tell Claude what to change")
        #expect(typed.options[2].input == .text("Name the file q.txt instead"))
        #expect(typed.focus == DialogFocusState(focusedOrdinal: 3, inputText: "Name the file q.txt instead"))
        #expect(focused.fingerprint == start.fingerprint)
        #expect(typed.fingerprint == start.fingerprint)

        let revised = try dialog("claude-20-c6-pasted-2")
        #expect(revised.body.first == "1. Create q.txt in \(Self.probeDirectory) containing the single word \"probe\".")
        #expect(revised.focus.inputText == "Also reply with the word done at the end")
    }

    @Test("A file edit, with the session option's key hint split off")
    func fileEdit() throws {
        let dialog = try dialog("claude-22-c7-edit")
        #expect(dialog.kind == .claudeFileEdit)
        #expect(dialog.title == "Edit file")
        #expect(dialog.subject.filePath == "q.txt")
        #expect(dialog.body == ["q.txt", "1 -probe", "1 +probe2", "Do you want to make this edit to q.txt?"])
        #expect(
            dialog.options.map(\.label) == [
                "Yes",
                "Yes, and switch to accept edits (auto-approve file edits and common file commands) for this session",
                "No",
            ])
        #expect(dialog.options.map(\.shortcut) == [nil, "shift+tab", nil])
        #expect(dialog.options.map(\.role) == [.approve, .approveModeSwitch, .decline])
    }

    @Test("A web fetch, which has no footer")
    func webFetch() throws {
        let dialog = try dialog("claude-24-c8-webfetch")
        #expect(dialog.kind == .claudeFetch)
        #expect(dialog.title == "Fetch")
        #expect(
            dialog.body == [
                "Claude wants to fetch content from example.com", "url: https://example.com/",
                "prompt: What is the page title (the <title> text)?",
                "Do you want to allow Claude to fetch this content?",
            ])
        #expect(dialog.subject.url == "https://example.com/")
        #expect(dialog.subject.prompt == "What is the page title (the <title> text)?")
        #expect(
            dialog.options.map(\.label) == [
                "Yes", "Yes, and don't ask again for example.com", "No, and tell Claude what to do differently",
            ])
        #expect(dialog.options.map(\.shortcut) == [nil, nil, "esc"])
        #expect(dialog.options.map(\.role) == [.approve, .approvePersistent, .decline])
        #expect(dialog.rows == 29..<40)
    }

    @Test("A subagent's request names the agent after the title")
    func subagentSuffix() throws {
        let dialog = try dialog("claude-26-c10-subagent-ask")
        #expect(dialog.title == "Bash command")
        #expect(dialog.sourceSuffix == "from the general-purpose agent")
        #expect(dialog.positionLabel == nil)
        #expect(dialog.options[2].detail == "auto mode handles these prompts for you")
    }

    @Test("The folder trust dialog at startup")
    func workspaceTrust() throws {
        let dialog = try dialog("claude-00-trust")
        #expect(dialog.kind == .claudeWorkspaceTrust)
        #expect(dialog.title == "Accessing workspace:")
        #expect(dialog.subject.workspacePath == Self.probeDirectory)
        #expect(dialog.body.first == Self.probeDirectory)
        #expect(dialog.body.last == "Claude Code'll be able to read, edit, and execute files here.")
        #expect(dialog.options.map(\.label) == ["No, exit", "Yes, I trust this folder"])
        #expect(dialog.options.map(\.number) == [nil, nil])
        #expect(dialog.options.map(\.role) == [.exitProgram, .trust])
        #expect(dialog.focus == DialogFocusState(focusedOrdinal: 1))
    }

    @Test(
        "Screens with the input box show no dialog",
        arguments: [
            "claude-01-ready", "claude-15-c9-enterplanmode", "claude-21-c6-after", "claude-23-c7-after-esc",
            "claude-25-c8-after-digit3", "claude-29-c3-after-immediate",
        ])
    func inputBoxScreens(stem: String) throws {
        #expect(ClaudeDialogParser.parse(try ScreenFixture.screen(stem)) == DialogParseResult.none)
    }

    // MARK: Synthetic screens

    @Test("Numbered lines in a reply are not options (synthetic)")
    func replyNumbers() {
        let screen = ScreenFixture.synthetic([
            "⏺ Here is the plan:",
            "  1. Create the file",
            "  2. Verify it",
            "",
        ])
        #expect(ClaudeDialogParser.parse(screen) == DialogParseResult.none)
    }

    @Test("Default-colored text about cancelling is not a dialog footer (synthetic)")
    func plainCancelText() {
        let screen = ScreenFixture.synthetic([
            "⏺ Pick one:",
            " ❯ the first",
            "   the second",
            "",
            "Press Esc to cancel the run.",
        ])
        #expect(ClaudeDialogParser.parse(screen) == DialogParseResult.none)
    }

    @Test("A dialog Heeler does not know goes to the generic card (synthetic)")
    func unknownTitle() throws {
        let screen = ClaudeDialogRows.screen(
            title: "Tool use", body: ["1. Run the migration"], options: ["Yes", "No"])
        let excerpt = try #require(ClaudeDialogParser.parse(screen).excerpt)
        #expect(excerpt.reason == "Heeler does not know the dialog \u{201C}Tool use\u{201D}.")
        // The body's plain `1.` is not an option; the colored numbers are.
        #expect(excerpt.numbered == [1: "Yes", 2: "No"])
        #expect(excerpt.rows.first?.trimmedText.hasPrefix("───") == true)
        #expect(excerpt.rows.last?.trimmedText == "Esc to cancel · Tab to amend")
    }

    @Test("A dialog whose title isn't bold says so rather than quote nothing (synthetic)")
    func untitled() throws {
        let screen = ClaudeDialogRows.screen(title: "", body: ["Run the migration"], options: ["Yes", "No"])
        let excerpt = try #require(ClaudeDialogParser.parse(screen).excerpt)
        #expect(excerpt.reason == "The dialog's title could not be read.")
        #expect(excerpt.numbered == [1: "Yes", 2: "No"])
    }

    @Test("An unknown option label sends a known dialog to the generic card (synthetic)")
    func unknownLabel() throws {
        let screen = ClaudeDialogRows.screen(title: "Bash command", options: ["Yes", "Maybe later", "No"])
        let excerpt = try #require(ClaudeDialogParser.parse(screen).excerpt)
        #expect(excerpt.reason == "Option 2 reads \u{201C}Maybe later\u{201D}, which is not a label Heeler knows.")
        #expect(excerpt.numbered == [1: "Yes", 2: "Maybe later", 3: "No"])
    }

    @Test("A remapped key in the footer sends the dialog to the generic card (synthetic)")
    func reboundFooter() throws {
        let screen = ClaudeDialogRows.screen(
            title: "Bash command", options: ["Yes", "No"], footer: "Esc to cancel · ctrl+t to amend")
        let excerpt = try #require(ClaudeDialogParser.parse(screen).excerpt)
        #expect(excerpt.reason.contains("ctrl+t to amend"))
    }

    @Test("Options that do not start at 1 may be scrolled (synthetic)")
    func scrolledOptions() throws {
        let screen = ClaudeDialogRows.screen(title: "Bash command", options: ["Yes", "No"], firstNumber: 3)
        let excerpt = try #require(ClaudeDialogParser.parse(screen).excerpt)
        #expect(excerpt.reason == "The options do not start at 1, so the list may be scrolled.")
    }

    @Test("A dialog without Yes or No goes to the generic card (synthetic)")
    func missingDecline() throws {
        let screen = ClaudeDialogRows.screen(title: "Bash command", options: ["Yes", "Yes, and don't ask again"])
        let excerpt = try #require(ClaudeDialogParser.parse(screen).excerpt)
        #expect(excerpt.reason == "The dialog lacks a Yes or a No option.")
    }

    @Test("Moving focus keeps a generic excerpt's fingerprint (synthetic)")
    func genericFingerprint() throws {
        let first = ClaudeDialogRows.screen(title: "Tool use", options: ["Yes", "No"], focused: 1)
        let second = ClaudeDialogRows.screen(title: "Tool use", options: ["Yes", "No"], focused: 2)
        let other = ClaudeDialogRows.screen(title: "Tool use", options: ["Yes", "Never"], focused: 1)
        let firstExcerpt = try #require(ClaudeDialogParser.parse(first).excerpt)
        let secondExcerpt = try #require(ClaudeDialogParser.parse(second).excerpt)
        let otherExcerpt = try #require(ClaudeDialogParser.parse(other).excerpt)
        #expect(firstExcerpt.fingerprint == secondExcerpt.fingerprint)
        #expect(firstExcerpt.fingerprint != otherExcerpt.fingerprint)
    }

    @Test("Unnumbered options outside the trust dialog go to the generic card (synthetic)")
    func unnumberedOptions() throws {
        let screen = ScreenFixture.synthetic([
            SGR.claudeAccent + String(repeating: "─", count: 60) + SGR.reset,
            " " + SGR.bold + SGR.claudeAccent + "Enter plan mode?" + SGR.reset,
            "",
            " " + SGR.claudeAccent + "❯ Yes, enter plan mode" + SGR.reset,
            "   No, start implementing now",
            "",
            " " + SGR.claudeInactive + "Enter to confirm · Esc to cancel" + SGR.reset,
        ])
        let excerpt = try #require(ClaudeDialogParser.parse(screen).excerpt)
        #expect(excerpt.reason == "The dialog's options are not numbered.")
        #expect(excerpt.numbered.isEmpty)
    }

    @Test("A multiline quoted Bash dialog strips its quote bars and ignores countdown ticks (synthetic)")
    func quotedBashWithAutoBlockCountdown() throws {
        let first = ClaudeDialogRows.quotedBashScreen(countdown: "1:16")
        let dialog = try #require(ClaudeDialogParser.parse(first).dialog)
        #expect(dialog.kind == .claudeBash)
        #expect(
            dialog.subject.commandDescription
                == "Run the workflow self-test and exercise the build-finished gate on sample phase files")
        let expectedCommand =
            "cd /Users/developer/worktree/Heeler/704 && make test-ci-diagnostic-controls 2>&1 | tail -6; echo "
            + "\"make status=$?\"; T=$(mktemp -d /private/tmp/claude-501/-Users-developer-Documents-Heeler/"
            + "89ec3b9a-6cd9-457b-813e-7916029e55da/scratchpad/gate.XXXX); rm -rf $T"
        #expect(dialog.subject.command == expectedCommand)
        #expect(
            dialog.body == [
                "Run the workflow self-test and exercise the build-finished gate on sample phase files",
                expectedCommand,
                "This shell -c script runs rm and could not be checked",
                "Do you want to proceed?",
            ])

        for countdown in ["1:15", "0:59", "0:00"] {
            let ticked = try #require(
                ClaudeDialogParser.parse(ClaudeDialogRows.quotedBashScreen(countdown: countdown)).dialog,
                "\(countdown)")
            #expect(ticked == dialog, "\(countdown)")
            #expect(ticked.fingerprint == dialog.fingerprint, "\(countdown)")
        }
        for countdown in ["about 2 minutes", "about 1 minute", "about 45 seconds", "about 1 second"] {
            let ticked = try #require(
                ClaudeDialogParser.parse(ClaudeDialogRows.quotedBashScreen(countdown: countdown)).dialog,
                "\(countdown)")
            #expect(ticked.body == dialog.body, "\(countdown)")
            #expect(ticked.fingerprint == dialog.fingerprint, "\(countdown)")
        }
    }

    @Test("Quoted Fetch and Read file dialogs strip their left quote bars (synthetic)")
    func quotedFetchAndRead() throws {
        let width = 52
        let bar = " " + SGR.dim + "│" + SGR.reset + " "
        let dashed = SGR.fg(80, 80, 80) + String(repeating: "╌", count: width) + SGR.reset
        let fetchScreen = ScreenFixture.synthetic([
            SGR.claudeAccent + String(repeating: "─", count: width) + SGR.reset,
            " " + SGR.bold + SGR.claudeAccent + "Fetch" + SGR.reset,
            bar + SGR.claudeInactive + "Claude wants to fetch content from" + SGR.reset,
            bar + SGR.claudeInactive + "docs.example.com" + SGR.reset,
            dashed,
            bar + "url: https://docs.example.com/guides/getting-sta",
            bar + "rted/installation",
            bar + "prompt: Read the installation requirements and",
            bar + "list the supported macOS versions",
            dashed,
            " Do you want to allow Claude to fetch this content?",
            " " + SGR.claudeAccent + "❯ " + SGR.claudeInactive + "1. " + SGR.claudeAccent + "Yes" + SGR.reset,
            "   " + SGR.claudeInactive + "2. " + SGR.reset + "No",
        ])
        let fetch = try #require(ClaudeDialogParser.parse(fetchScreen).dialog)
        #expect(fetch.kind == .claudeFetch)
        #expect(fetch.subject.url == "https://docs.example.com/guides/getting-started/installation")
        #expect(fetch.subject.prompt == "Read the installation requirements and list the supported macOS versions")

        let readScreen = ScreenFixture.synthetic([
            SGR.claudeAccent + String(repeating: "─", count: width) + SGR.reset,
            " " + SGR.bold + SGR.claudeAccent + "Read file" + SGR.reset,
            dashed,
            bar + "Read(/var/folders/zz/probe0placeholder0000000000",
            bar + "0gn/T/heeler.XmwZZZ97/stage-39f04d1c/image.jpg)",
            dashed,
            " Do you want to proceed?",
            " " + SGR.claudeAccent + "❯ " + SGR.claudeInactive + "1. " + SGR.claudeAccent + "Yes" + SGR.reset,
            "   " + SGR.claudeInactive + "2. " + SGR.reset + "No",
            "",
            " " + SGR.claudeInactive + "Esc to cancel · Tab to amend" + SGR.reset,
        ])
        let read = try #require(ClaudeDialogParser.parse(readScreen).dialog)
        #expect(read.kind == .claudeFileRead)
        #expect(
            read.subject.filePath
                == "/var/folders/zz/probe0placeholder00000000000gn/T/heeler.XmwZZZ97/stage-39f04d1c/image.jpg")
    }

    @Test("An Edit file dialog keeps its diff lines separate from an auto-block countdown (synthetic)")
    func editFileWithAutoBlockCountdown() throws {
        let width = 58
        let dashed = SGR.fg(80, 80, 80) + String(repeating: "╌", count: width) + SGR.reset
        let warning = SGR.fg(229, 192, 123)
        let screen = ScreenFixture.synthetic([
            SGR.claudeAccent + String(repeating: "─", count: width) + SGR.reset,
            " " + SGR.bold + SGR.claudeAccent + "Edit file" + SGR.reset,
            " " + SGR.claudeInactive + "q.txt" + SGR.reset,
            dashed,
            " 1 -probe",
            " 1 +probe2",
            dashed,
            " " + warning + "⚠ Claude Code will automatically block this request in" + SGR.reset,
            " " + warning + "1:16, to avoid holding up an unattended session" + SGR.reset,
            "",
            " Do you want to make this edit to q.txt?",
            " " + SGR.claudeAccent + "❯ " + SGR.claudeInactive + "1. " + SGR.claudeAccent + "Yes" + SGR.reset,
            "   " + SGR.claudeInactive + "2. " + SGR.reset + "No",
            "",
            " " + SGR.claudeInactive + "Esc to cancel · Tab to amend" + SGR.reset,
        ])
        let dialog = try #require(ClaudeDialogParser.parse(screen).dialog)
        #expect(dialog.kind == .claudeFileEdit)
        #expect(dialog.subject.filePath == "q.txt")
        #expect(dialog.subject.changeLines == ["1 -probe", "1 +probe2"])
    }

    @Test("A generic excerpt keeps its fingerprint when an auto-block countdown wraps differently across ticks (synthetic)")
    func genericExcerptWithAutoBlockCountdown() throws {
        let tenMinutes = ClaudeDialogRows.screen(
            title: "Tool use",
            body: [
                "⚠ Claude Code will automatically",
                "block this request in 10:00, to",
                "avoid holding up an unattended",
                "session",
                "",
            ],
            options: ["Yes", "No"],
            width: 38)
        let nineFiftyNine = ClaudeDialogRows.screen(
            title: "Tool use",
            body: [
                "⚠ Claude Code will automatically",
                "block this request in 9:59, to avoid",
                "holding up an unattended session",
                "",
            ],
            options: ["Yes", "No"],
            width: 38)
        let first = try #require(ClaudeDialogParser.parse(tenMinutes).excerpt)
        let second = try #require(ClaudeDialogParser.parse(nineFiftyNine).excerpt)
        #expect(first.fingerprint == second.fingerprint)
        #expect(first.rows.map(\.trimmedText).contains("block this request in 10:00, to"))
        #expect(second.rows.map(\.trimmedText).contains("block this request in 9:59, to avoid"))
    }
}
