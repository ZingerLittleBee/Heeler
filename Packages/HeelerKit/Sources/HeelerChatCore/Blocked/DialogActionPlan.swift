import Foundation
import HeelerCore

/// What the user asked a card to do. The planner turns it into keys for the
/// dialog as last read, or refuses with the reason.
package enum DialogAction: Sendable, Hashable {
    /// Picks an option: its digit when it has one, otherwise arrow keys and
    /// Enter.
    case choose(ordinal: Int)
    /// Claude's Bash and file dialogs: Tab turns a `Yes` or `No` row into a
    /// note field, then `note` goes in and Enter answers with it. Claude's
    /// question with previews: `n` opens the question's notes, then `note`
    /// goes in and Enter answers with the option and the notes.
    case amend(ordinal: Int, note: String)
    /// Types `text` into a text option and submits it: a question's Other
    /// row, the plan's feedback row, Codex's `None of the above` notes.
    case respond(ordinal: Int, text: String)
    /// Claude plan: types `note` into the feedback row and approves with
    /// shift+tab, which takes the first approval option.
    case approvePlan(note: String)
    /// A multi-select question: leaves exactly these answers checked, then
    /// presses Claude's `Next` or `Submit` button, or Antigravity CLI's
    /// Enter. On Antigravity CLI `text` goes into the `Write-in...` field
    /// first and is submitted with the checked answers; Claude's planner
    /// refuses it.
    case submitSelection(Set<Int>, text: String? = nil)
    /// Esc. Claude declines and stops the turn, and quits on the trust
    /// dialog; Codex declines an approval or interrupts the turn.
    case dismiss
    /// Codex: opens the questions folded above the composer.
    case expandQuestions
    /// Codex: skips the asynchronous question on screen.
    case skipQuestion
    /// Claude's question with previews: moves the focus to an answer
    /// without giving it, so the box draws that answer's preview.
    case focus(ordinal: Int)
    /// Oh My Pi 19.2.1's `HtmlFormDialog`: moves the highlight to a radio or
    /// checkbox option without picking it and presses `n`, which opens that
    /// option's note editor, holding its saved note if it has one.
    case openNote(ordinal: Int)
}

/// One thing a card does to the pane, in order.
package enum DialogStep: Sendable, Hashable {
    /// `agent.send_keys` with these herdr key names.
    case keys([String])
    /// `pane.send_input` with text only. Selection keys never go this way:
    /// a bracketed paste does not press them.
    case paste(String)
    /// Re-read the screen until it shows this, polling briefly; when it
    /// never does, stop and send nothing more.
    case expect(DialogExpectation)
}

/// What a fresh read must show before the next step.
package enum DialogExpectation: Sendable, Hashable {
    /// The same dialog with focus on this option.
    case focus(ordinal: Int)
    /// Oh My Pi 19.2.1's `HtmlFormDialog`: Esc released keyboard focus from
    /// the form to the composer, leaving the same dialog on screen without
    /// focus so a second Esc cancels the ask.
    case focusReleased
    /// Claude: the same dialog, Tab having turned this option's row into an
    /// empty note field.
    case feedbackMode(ordinal: Int)
    /// The same dialog, its focused field holding this text.
    case inputText(String)
    /// Codex, and Claude's question with previews: the same question, its
    /// notes field open and holding this text.
    case notes(String)
    /// Claude's question with previews: the same question, its notes field
    /// closed, so keys reach the options again.
    case notesClosed
    case notesSaved
    /// Oh My Pi 19.2.1's `HtmlFormDialog`: the same dialog with this
    /// option highlighted and its note editor open, whatever it holds.
    case noteOpen(ordinal: Int)
    /// Oh My Pi 19.2.1's `HtmlFormDialog`: a `<select>` dropdown overlay has
    /// closed back to its inline value row.
    case dropdownClosed
    /// The same dialog with exactly these options checked.
    case checked(Set<Int>)
    /// A dialog on this page: Claude's active question tab or `Review your
    /// answers`, Codex's `Question i/n`.
    case page(String)
    /// Codex: the queued-messages notice lists an answer to this question.
    case queuedNotice(String)
}

/// How a card knows its keys took effect. Leaving Blocked proves little on
/// its own: Claude can hold the next queued dialog without leaving it.
package enum ConfirmationRule: Sendable, Hashable {
    /// Claude with a matched request: the transcript shows its
    /// `tool_result`, or the dialog left the screen.
    case toolResult(id: String)
    /// The screen no longer shows the dialog: another one, a page turn, or
    /// none. Two identical dialogs in a row look unchanged, so a card
    /// without a matched request can end up unconfirmed until the
    /// transcript shows a waiting call resolve.
    case fingerprintChange
    /// Codex: the dialog left the screen, or herdr reports the Agent idle
    /// or working. Grok Build can draw the next card just like the last
    /// while herdr stays Blocked, so there a call the card could be
    /// answering that waited starting or resolving also releases an answer
    /// that showed no effect (`BlockedCardStore.waitingCalls(answering:)`).
    case fingerprintChangeOrUnblocked
    /// Codex asynchronous answers: the queued-messages notice lists an
    /// answer to this question, or the question left the screen. Codex
    /// 0.162.1 hands a waiting tool call the answer at once and draws no
    /// notice; 0.160.1 lists it until the next tool call.
    case queuedNotice(String)
    /// The plan answers nothing, so its steps' own checks are all there is
    /// to confirm: a focus moved to show another preview.
    case stepsChecked
}

package struct DialogActionPlan: Sendable, Hashable {
    package let steps: [DialogStep]
    package let confirmation: ConfirmationRule
    /// Codex ends the turn on a decline or an interrupt and waits for the
    /// user to say what to do instead, so the card focuses Chat's composer.
    package let focusesComposer: Bool

    package init(steps: [DialogStep], confirmation: ConfirmationRule, focusesComposer: Bool = false) {
        self.steps = steps
        self.confirmation = confirmation
        self.focusesComposer = focusesComposer
    }

    /// Every key name the plan sends, in order.
    package var keys: [String] {
        steps.flatMap { step -> [String] in
            if case .keys(let keys) = step { return keys }
            return []
        }
    }
}

/// Why the planner sent nothing.
package enum DialogPlanError: Error, Sendable, Hashable {
    /// The action does not apply to this dialog; why, for the card.
    case unsupported(String)
    /// The dialog has no option at this ordinal.
    case noSuchOption(Int)
    /// The action needs arrow keys, but no option shows focus.
    case noFocus
    /// One of the dialog's fields holds text typed in the terminal. Heeler
    /// never clears it, and keys sent now would mix with it.
    case textFieldNotEmpty
    /// The option is a text field: answer it with `respond`.
    case needsText
    /// The text is empty once trimmed.
    case emptyText
    /// The text has a line break; dialog fields take one line, and a
    /// newline would submit early.
    case multilineText
    /// The text has a control character, such as Esc or Tab, that the
    /// program would read as a key.
    case unsafeText
    /// A multi-select page needs at least one answer.
    case emptySelection
    /// Oh My Pi: the prompt below the question holds a draft, which would
    /// take the keys.
    case composerDraft
    case inputBoxText
}

extension DialogPlanError {
    package static var inputBoxTextNotice: String {
        String(localized: "Claude Code's input box holds text that hasn't been sent, so a key would be typed into it. Send or clear that text in the terminal first, then answer here.")
    }
}

/// A fresh read of the Agent while a card acts, which expectations and
/// confirmation rules are checked against.
package struct DialogObservation: Sendable {
    package let screen: ANSIScreen
    package let result: DialogParseResult
    package let activity: ChatAgentActivity
    /// Tool uses whose results the transcript shows.
    package let resolvedToolUseIDs: Set<String>
    package let autoBlock: AutoBlockCountdown?

    package init(
        screen: ANSIScreen, program: ChatProgram, activity: ChatAgentActivity = .unknown,
        resolvedToolUseIDs: Set<String> = []
    ) {
        self.screen = screen
        result = BlockedDialogParser.parse(screen, program: program)
        autoBlock = result.dialog.flatMap { ClaudeDialogParser.autoBlock(on: screen, asking: $0) }
        self.activity = activity
        self.resolvedToolUseIDs = resolvedToolUseIDs
    }

    package init(
        screen: ANSIScreen, result: DialogParseResult, activity: ChatAgentActivity, resolvedToolUseIDs: Set<String>
    ) {
        self.screen = screen
        self.result = result
        autoBlock = result.dialog.flatMap { ClaudeDialogParser.autoBlock(on: screen, asking: $0) }
        self.activity = activity
        self.resolvedToolUseIDs = resolvedToolUseIDs
    }

    /// The same read with nothing on screen taken as a dialog.
    package var withoutDialog: DialogObservation {
        DialogObservation(screen: screen, result: .none, activity: activity, resolvedToolUseIDs: resolvedToolUseIDs)
    }

    package func requiringTerminal(_ excerpt: GenericDialogExcerpt) -> DialogObservation {
        DialogObservation(screen: screen, result: .unrecognized(excerpt), activity: activity, resolvedToolUseIDs: resolvedToolUseIDs)
    }
}

package extension DialogExpectation {
    /// Whether `observation` shows this. Expectations about the same dialog
    /// fail once its fingerprint no longer matches, so later keys never
    /// land on a dialog the user did not see.
    func isMet(by observation: DialogObservation, fingerprint: DialogFingerprint) -> Bool {
        switch self {
        case .page(let page):
            return observation.result.dialog?.progress.map(DialogRowScanner.comparable)
                == DialogRowScanner.comparable(page)
        case .queuedNotice(let title):
            return CodexQueuedNotice.shows(answerTo: title, in: observation.screen)
        case .focus, .focusReleased, .feedbackMode, .inputText, .notes, .notesClosed, .notesSaved, .noteOpen,
            .dropdownClosed, .checked:
            break
        }
        guard let dialog = observation.result.dialog, dialog.fingerprint.matches(fingerprint) else { return false }
        let focus = dialog.focus
        switch self {
        case .focus(let ordinal):
            return focus.focusedOrdinal == ordinal
        case .focusReleased:
            return focus.focusedOrdinal == nil && focus.keysMissOptions
        case .feedbackMode(let ordinal):
            return focus.focusedOrdinal == ordinal && focus.feedbackOrdinal == ordinal && focus.inputText == nil
        case .inputText(let text):
            guard let shown = focus.inputText else { return false }
            // Wrapping moves spaces around, so compare without them. A note
            // too long for its row shows only its start, cut off with `…`.
            let expected = DialogRowScanner.comparable(text)
            if shown.hasSuffix("…"), !expected.hasSuffix("…") {
                let start = DialogRowScanner.comparable(String(shown.dropLast()))
                return !start.isEmpty && expected.hasPrefix(start)
            }
            if DialogRowScanner.comparable(shown) == expected { return true }
            // A multi-line textarea clips individual long lines with `…`.
            let shownLines = shown.split(separator: "\n", omittingEmptySubsequences: false)
            let expectedLines = text.split(separator: "\n", omittingEmptySubsequences: false)
            if shownLines.count == expectedLines.count, shownLines.count > 1 {
                return zip(shownLines, expectedLines).allSatisfy { shownLine, expectedLine in
                    let exp = DialogRowScanner.comparable(String(expectedLine))
                    if shownLine.hasSuffix("…"), !exp.hasSuffix("…") {
                        let start = DialogRowScanner.comparable(String(shownLine.dropLast()))
                        return !start.isEmpty && exp.hasPrefix(start)
                    }
                    return DialogRowScanner.comparable(String(shownLine)) == exp
                }
            }
            return false
        case .notes(let text):
            guard let shown = focus.notesText.map(DialogRowScanner.comparable) else { return false }
            let expected = DialogRowScanner.comparable(text)
            if shown == expected { return true }
            return dialog.subject.showsPreviews && !shown.isEmpty && expected.hasSuffix(shown)
        case .notesClosed:
            return focus.notesText == nil
        case .notesSaved:
            return focus.notesText == nil && focus.savedNotes != nil
        case .noteOpen(let ordinal):
            return focus.focusedOrdinal == ordinal && focus.notesText != nil
        case .dropdownClosed:
            return !focus.dropdownOpen
        case .checked(let ordinals):
            return focus.checked == ordinals
        case .page, .queuedNotice:
            return false
        }
    }
}

package extension ConfirmationRule {
    /// Whether `observation` confirms the keys sent for the dialog with
    /// `fingerprint`.
    func isMet(by observation: DialogObservation, fingerprint: DialogFingerprint) -> Bool {
        let dialogLeft = observation.result.fingerprint?.matches(fingerprint) != true
        switch self {
        case .toolResult(let id):
            return observation.resolvedToolUseIDs.contains(id) || dialogLeft
        case .fingerprintChange:
            return dialogLeft
        case .fingerprintChangeOrUnblocked:
            return dialogLeft || observation.activity == .idle || observation.activity == .working
        case .queuedNotice(let title):
            return CodexQueuedNotice.shows(answerTo: title, in: observation.screen) || dialogLeft
        case .stepsChecked:
            return true
        }
    }
}
