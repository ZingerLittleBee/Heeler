import Foundation
import HeelerCore

/// Turns a card action into the keys, pastes and checks that perform it on
/// the dialog as last read.
///
/// Plans stay as short as the dialog allows: a digit where the program binds
/// one, otherwise one arrow key per row with a re-read after each, so a key
/// that lands somewhere unexpected stops the plan before Enter. Text typed
/// in the terminal stops every plan that would send keys past it, since
/// Heeler never clears it.
package enum DialogActionPlanner {
    /// - Parameter toolUseID: The matched request's `tool_use` id. Each
    ///   program's planner decides what it is for: a Claude card or an
    ///   Oh My Pi question confirms by the request's result, OpenCode sends
    ///   Esc only for a matched call, and Codex, Grok Build and Antigravity
    ///   CLI ignore it.
    package static func plan(
        _ action: DialogAction, for dialog: BlockedDialog, toolUseID: String? = nil
    ) throws(DialogPlanError) -> DialogActionPlan {
        switch dialog.program {
        case .claude: try ClaudeDialogPlanner(dialog: dialog, toolUseID: toolUseID).plan(action)
        case .codex: try CodexDialogPlanner(dialog: dialog).plan(action)
        case .omp: try OMPDialogPlanner(dialog: dialog, toolUseID: toolUseID).plan(action)
        case .opencode: try OpenCodeDialogPlanner(dialog: dialog, toolUseID: toolUseID).plan(action)
        case .agy: try AgyDialogPlanner(dialog: dialog).plan(action)
        case .droid: try DroidDialog.plan(action, dialog, callID: toolUseID)
        case .devin: try DevinDialog.plan(action, dialog, call: toolUseID)
        case .pi: try PiDialogPlanner(dialog: dialog).plan(action)
        case .amp: throw .unsupported(String(localized: "Answer this dialog in the Agent terminal."))
        case .grok: try GrokDialogPlanner(dialog: dialog, toolUseID: toolUseID).plan(action)
        }
    }

    /// The generic card's option button: the digit of an option the excerpt
    /// lists.
    package static func plan(
        number: Int, for excerpt: GenericDialogExcerpt, program: ChatProgram
    ) throws(DialogPlanError) -> DialogActionPlan {
        guard program == .claude || program == .codex else {
            throw .unsupported(String(localized: "Answer this dialog in the Agent terminal."))
        }
        // Claude draws its text cursor in reverse video. With a field
        // focused, the digit would be typed rather than pressed.
        if program == .claude, excerpt.rows.contains(where: { $0.runs.contains(where: \.style.isReverse) }) {
            throw .unsupported(String(localized: "A text field in the dialog has the cursor, so a digit would be typed into it."))
        }
        guard excerpt.numbered[number] != nil else { throw .noSuchOption(number) }
        guard let digit = digitKey(number) else {
            throw .unsupported(String(localized: "Option \(number) has no digit key."))
        }
        let confirmation: ConfirmationRule = program == .claude ? .fingerprintChange : .fingerprintChangeOrUnblocked
        return DialogActionPlan(steps: [.keys([digit])], confirmation: confirmation)
    }

    /// The key for an option number; programs bind digits 1 to 9 only.
    package static func digitKey(_ number: Int?) -> String? {
        guard let number, (1...9).contains(number) else { return nil }
        return String(number)
    }

    /// `text` as a dialog field takes it: one line, trimmed, with no
    /// character the program would read as a key. Without bracketed paste a
    /// Tab or line break would act on the dialog.
    package static func fieldText(_ text: String) throws(DialogPlanError) -> String {
        let normalized = TerminalTextSafety.normalizingNewlines(text)
        let hasLineSeparator = normalized.unicodeScalars.contains { $0 == "\u{2028}" || $0 == "\u{2029}" }
        if TerminalTextSafety.isMultiline(normalized) || hasLineSeparator { throw .multilineText }
        guard TerminalTextSafety.containsOnlySafeScalars(normalized), !normalized.unicodeScalars.contains("\t")
        else { throw .unsafeText }
        let trimmed = normalized.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { throw .emptyText }
        return trimmed
    }

    /// `text` as a multi-line textarea takes it over bracketed paste: line
    /// breaks normalized to LF, outer whitespace trimmed, and control
    /// characters (including Tab and Esc) rejected.
    package static func multilineFieldText(_ text: String) throws(DialogPlanError) -> String {
        let normalized = TerminalTextSafety.normalizingNewlines(text)
            .replacingOccurrences(of: "\u{2028}", with: "\n")
            .replacingOccurrences(of: "\u{2029}", with: "\n")
        guard TerminalTextSafety.containsOnlySafeScalars(normalized), !normalized.unicodeScalars.contains("\t")
        else { throw .unsafeText }
        let trimmed = normalized.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw .emptyText }
        return trimmed
    }
}

package extension BlockedDialog {
    /// Whether one of the dialog's fields holds typed text.
    var hasTypedText: Bool {
        if let notes = focus.notesText, !notes.isEmpty { return true }
        return focus.inputText != nil
            || options.contains { option in
                if case .text = option.input { return true }
                return false
            }
    }
}

/// Collects steps while tracking where focus will be once they have run.
package struct StepBuilder {
    package let dialog: BlockedDialog
    package private(set) var steps: [DialogStep] = []
    package private(set) var focus: Int?

    package init(dialog: BlockedDialog) {
        self.dialog = dialog
        focus = dialog.focus.focusedOrdinal
    }

    package mutating func keys(_ key: String) {
        steps.append(.keys([key]))
    }

    package mutating func paste(_ text: String) {
        steps.append(.paste(text))
    }

    package mutating func expect(_ expectation: DialogExpectation) {
        steps.append(.expect(expectation))
    }

    package mutating func append(_ more: [DialogStep]) {
        steps.append(contentsOf: more)
    }

    /// How a dialog lays out its options: in a column, or in a row like
    /// OpenCode's permission.
    package enum Axis {
        case vertical, horizontal
    }

    /// One arrow key per option from the focus to `target`, each checked.
    package mutating func move(to target: Int, axis: Axis = .vertical) throws(DialogPlanError) {
        guard var current = focus else { throw .noFocus }
        while current != target {
            let isForward = target > current
            current += isForward ? 1 : -1
            switch axis {
            case .vertical: keys(isForward ? "down" : "up")
            case .horizontal: keys(isForward ? "right" : "left")
            }
            expect(.focus(ordinal: current))
        }
        focus = target
    }

    /// Steps off a focused text field, where digits would be typed rather
    /// than pressed. Arrow keys still move focus from a field.
    package mutating func leaveField() throws(DialogPlanError) {
        guard let current = focus, dialog.option(current)?.input != nil else { return }
        let neighbor = current > 1 ? current - 1 : current + 1
        guard dialog.option(neighbor) != nil else {
            throw .unsupported(String(localized: "The focused text field has no option next to it to step to."))
        }
        try move(to: neighbor)
    }

    /// Presses an option: its digit, or arrow keys and Enter.
    package mutating func press(_ option: DialogOption) throws(DialogPlanError) {
        if let digit = DialogActionPlanner.digitKey(option.number) {
            try leaveField()
            keys(digit)
        } else {
            try move(to: option.ordinal)
            keys("enter")
        }
    }

    /// Focuses an empty text field. Its digit only focuses it, since the
    /// program submits a field by digit only once it holds text.
    package mutating func focusField(_ option: DialogOption) throws(DialogPlanError) {
        guard focus != option.ordinal else { return }
        if let digit = DialogActionPlanner.digitKey(option.number) {
            keys(digit)
            expect(.focus(ordinal: option.ordinal))
            focus = option.ordinal
        } else {
            try move(to: option.ordinal)
        }
    }
}

private struct ClaudeDialogPlanner {
    let dialog: BlockedDialog
    let toolUseID: String?

    private var confirmation: ConfirmationRule {
        toolUseID.map { .toolResult(id: $0) } ?? .fingerprintChange
    }

    private var isMultiSelect: Bool {
        dialog.kind == .claudeQuestion && dialog.options.contains { $0.role == .next }
    }

    /// A question whose options have previews: a digit only moves the
    /// focus, and Enter answers with the focused option.
    private var showsPreviews: Bool {
        dialog.kind == .claudeQuestion && dialog.subject.showsPreviews
    }

    private var chatHasFocus: Bool {
        dialog.focus.focusedOrdinal.flatMap(dialog.option)?.role == .chat
    }

    func plan(_ action: DialogAction) throws(DialogPlanError) -> DialogActionPlan {
        switch action {
        case .dismiss where showsPreviews && dialog.focus.notesText != nil:
            // Esc in the open notes field only closes it; the next cancels.
            DialogActionPlan(
                steps: [.keys(["esc"]), .expect(.notesClosed), .keys(["esc"])], confirmation: confirmation)
        case .dismiss:
            // Esc cancels rather than submits, so it goes through even when
            // a field holds text.
            DialogActionPlan(steps: [.keys(["esc"])], confirmation: confirmation)
        case .choose(let ordinal):
            try choose(ordinal)
        case .amend(let ordinal, let note):
            try amend(ordinal, note: note)
        case .respond(let ordinal, let text):
            try respond(ordinal, text: text, submitKey: "enter")
        case .approvePlan(let note):
            try approvePlan(note: note)
        case .submitSelection(let ordinals, let text):
            try submitSelection(ordinals, text: text)
        case .focus(let ordinal):
            try focus(ordinal)
        case .expandQuestions, .skipQuestion:
            throw .unsupported(String(localized: "Only Codex queues questions."))
        case .openNote:
            throw .unsupported(String(localized: "The question has no such action."))
        }
    }

    /// Moves the focus beside the previews to an answer, which draws that
    /// answer's preview and gives none.
    private func focus(_ ordinal: Int) throws(DialogPlanError) -> DialogActionPlan {
        guard let option = dialog.option(ordinal) else { throw .noSuchOption(ordinal) }
        guard showsPreviews, option.role == .answer else {
            throw .unsupported(String(localized: "The question has no such action."))
        }
        guard dialog.focus.notesText == nil else {
            throw .unsupported(String(localized: "Claude's notes field is open, so keys would be typed into it."))
        }
        var builder = StepBuilder(dialog: dialog)
        try focusAnswer(option, with: &builder)
        return DialogActionPlan(steps: builder.steps, confirmation: .stepsChecked)
    }

    /// An answer beside the previews takes the focus by its digit, except
    /// from `Chat about this`, which ignores digits and `n`: only arrow
    /// keys leave it.
    private func focusAnswer(_ option: DialogOption, with builder: inout StepBuilder) throws(DialogPlanError) {
        if chatHasFocus {
            try builder.move(to: option.ordinal)
        } else {
            try builder.focusField(option)
        }
    }

    private func choose(_ ordinal: Int) throws(DialogPlanError) -> DialogActionPlan {
        guard let option = dialog.option(ordinal) else { throw .noSuchOption(ordinal) }
        if showsPreviews { return try answerBesidePreview(option, note: nil) }
        guard !dialog.hasTypedText else { throw .textFieldNotEmpty }
        var builder = StepBuilder(dialog: dialog)
        switch option.role {
        case .otherText:
            throw .needsText
        case .answer where isMultiSelect:
            throw .unsupported(String(localized: "A multi-select question takes its answers as a set."))
        case .next, .answer where chatHasFocus:
            try builder.move(to: ordinal)
            builder.keys("enter")
            builder.append(pageTurn())
        case .answer:
            try builder.press(option)
            builder.append(pageTurn())
        default:
            try builder.press(option)
        }
        return DialogActionPlan(steps: builder.steps, confirmation: confirmation)
    }

    /// Tab on a `Yes` or `No` row opens its note field: `Yes, and tell
    /// Claude what to do next`, `No, and tell Claude what to do
    /// differently`.
    private func amend(_ ordinal: Int, note: String) throws(DialogPlanError) -> DialogActionPlan {
        if showsPreviews {
            guard let option = dialog.option(ordinal) else { throw .noSuchOption(ordinal) }
            return try answerBesidePreview(option, note: note)
        }
        guard [.claudeBash, .claudeFileEdit, .claudeFileCreate, .claudeFileRead].contains(dialog.kind) else {
            throw .unsupported(String(localized: "Only Claude's Bash and file dialogs take a note with the answer."))
        }
        guard let option = dialog.option(ordinal) else { throw .noSuchOption(ordinal) }
        guard option.role == .approve || option.role == .decline else {
            throw .unsupported(String(localized: "Only the Yes and No rows take a note."))
        }
        let text = try DialogActionPlanner.fieldText(note)
        guard !dialog.hasTypedText else { throw .textFieldNotEmpty }
        var builder = StepBuilder(dialog: dialog)
        // A row already turned into an empty note field skips the Tab.
        if dialog.focus.feedbackOrdinal != ordinal {
            try builder.move(to: ordinal)
            builder.keys("tab")
            builder.expect(.feedbackMode(ordinal: ordinal))
        }
        builder.paste(text)
        builder.expect(.inputText(text))
        builder.keys("enter")
        return DialogActionPlan(steps: builder.steps, confirmation: confirmation)
    }

    /// Answers a question with previews: the option's digit moves the
    /// focus to it and Enter answers. With a note, `n` opens the question's
    /// notes first, which Enter sends with the answer.
    ///
    /// The open notes field takes digits and arrows as text, so only the
    /// option that already has the focus can be answered then. Enter in it
    /// would send its notes without that answer unless the focus had moved,
    /// and on a page answered before it answers that page's earlier choice,
    /// so Esc closes the field first and the answer goes as with it closed.
    /// Esc keeps notes typed in the terminal to go with that answer, as the
    /// card shows them.
    private func answerBesidePreview(_ option: DialogOption, note: String?) throws(DialogPlanError) -> DialogActionPlan {
        var text: String?
        if let note { text = try DialogActionPlanner.fieldText(note) }
        var builder = StepBuilder(dialog: dialog)
        if let open = dialog.focus.notesText {
            guard option.role == .answer, dialog.focus.focusedOrdinal == option.ordinal else {
                throw .unsupported(String(localized: "Claude's notes field is open, so keys would be typed into it."))
            }
            guard open.isEmpty || text == nil else { throw .textFieldNotEmpty }
            builder.keys("esc")
            builder.expect(open.isEmpty ? .notesClosed : .notesSaved)
        }
        switch option.role {
        case .answer:
            if text != nil, dialog.focus.focusedOrdinal == option.ordinal,
                let other = dialog.options.first(where: { $0.role == .answer && $0.ordinal != option.ordinal })
            {
                try builder.focusField(other)
            }
            try focusAnswer(option, with: &builder)
            if let text {
                // `n` on notes the field keeps would add to them.
                guard dialog.focus.savedNotes == nil else { throw .textFieldNotEmpty }
                builder.keys("n")
                builder.expect(.notes(""))
                builder.paste(text)
                builder.expect(.notes(text))
            }
        case .chat where text == nil:
            try builder.move(to: option.ordinal)
        default:
            throw .unsupported(String(localized: "Only an answer takes notes."))
        }
        builder.keys("enter")
        if option.role == .answer { builder.append(pageTurn()) }
        return DialogActionPlan(steps: builder.steps, confirmation: confirmation)
    }

    private func respond(_ ordinal: Int, text: String, submitKey: String) throws(DialogPlanError) -> DialogActionPlan {
        guard let option = dialog.option(ordinal) else { throw .noSuchOption(ordinal) }
        guard option.role == .otherText, option.input != nil else {
            throw .unsupported(String(localized: "Option \(ordinal) is not a text field."))
        }
        guard !isMultiSelect else {
            throw .unsupported(String(localized: "Heeler does not type into a multi-select question's Other row."))
        }
        let text = try DialogActionPlanner.fieldText(text)
        guard !dialog.hasTypedText else { throw .textFieldNotEmpty }
        var builder = StepBuilder(dialog: dialog)
        try focusAnswer(option, with: &builder)
        builder.paste(text)
        builder.expect(.inputText(text))
        builder.keys(submitKey)
        if submitKey == "enter" { builder.append(pageTurn()) }
        return DialogActionPlan(steps: builder.steps, confirmation: confirmation)
    }

    /// shift+tab in the plan's feedback row approves with the note, taking
    /// the first approval option; the card names that option's mode.
    private func approvePlan(note: String) throws(DialogPlanError) -> DialogActionPlan {
        guard dialog.kind == .claudePlan, let field = dialog.options.last(where: { $0.role == .otherText }),
            field.detail?.hasPrefix("shift+tab to approve") == true
        else { throw .unsupported(String(localized: "This dialog does not offer approving with feedback.")) }
        return try respond(field.ordinal, text: note, submitKey: "shift+tab")
    }

    /// Toggles answers by digit (focus stays put), then moves to the page's
    /// button and presses Enter. Claude Code's written answer is pasted into
    /// the Other row on the way, which checks it.
    private func submitSelection(_ ordinals: Set<Int>, text: String?) throws(DialogPlanError) -> DialogActionPlan {
        guard isMultiSelect, let button = dialog.options.first(where: { $0.role == .next }) else {
            throw .unsupported(String(localized: "Only a multi-select question takes a set of answers."))
        }
        var written: (field: DialogOption, text: String)?
        if let text {
            guard dialog.kind == .claudeQuestion,
                let field = dialog.options.first(where: { $0.role == .otherText && $0.input != nil })
            else {
                throw .unsupported(String(localized: "Heeler does not type into a multi-select question's Other row."))
            }
            written = (field, try DialogActionPlanner.fieldText(text))
        }
        guard !ordinals.isEmpty || written != nil else { throw .emptySelection }
        for ordinal in ordinals.sorted() {
            guard let option = dialog.option(ordinal) else { throw .noSuchOption(ordinal) }
            guard option.role == .answer else {
                throw .unsupported(String(localized: "Option \(ordinal) is not an answer Heeler can check."))
            }
        }
        guard !dialog.hasTypedText else { throw .textFieldNotEmpty }
        if dialog.options.contains(where: { $0.role == .otherText && $0.isChecked == true }) {
            throw .unsupported(String(localized: "The typed answer is checked; finish it in the terminal."))
        }
        var builder = StepBuilder(dialog: dialog)
        if chatHasFocus, let answer = dialog.options.last(where: { $0.role == .answer }) {
            try builder.move(to: answer.ordinal)
        } else {
            try builder.leaveField()
        }
        var checked = dialog.focus.checked
        for option in dialog.options
        where option.role == .answer && ordinals.contains(option.ordinal) != checked.contains(option.ordinal) {
            guard let digit = DialogActionPlanner.digitKey(option.number) else {
                throw .unsupported(String(localized: "Option \(option.ordinal) has no digit key."))
            }
            checked.formSymmetricDifference([option.ordinal])
            builder.keys(digit)
            builder.expect(.checked(checked))
        }
        if let written {
            try builder.move(to: written.field.ordinal)
            builder.paste(written.text)
            builder.expect(.inputText(written.text))
        }
        try builder.move(to: button.ordinal)
        builder.keys("enter")
        builder.append(pageTurn())
        return DialogActionPlan(steps: builder.steps, confirmation: confirmation)
    }

    /// Answering a page of several questions shows the next question, and
    /// after the last one the review page.
    private func pageTurn() -> [DialogStep] {
        let headers = dialog.subject.questionHeaders
        guard dialog.kind == .claudeQuestion, headers.count > 1, let current = dialog.progress,
            let index = headers.firstIndex(of: current)
        else { return [] }
        let next = headers.indices.contains(index + 1) ? headers[index + 1] : ClaudeDialogParser.reviewPage
        return [.expect(.page(next))]
    }
}

private struct CodexDialogPlanner {
    let dialog: BlockedDialog

    func plan(_ action: DialogAction) throws(DialogPlanError) -> DialogActionPlan {
        switch dialog.kind {
        case .codexExec, .codexPatch, .codexNetwork:
            try approval(action)
        case .codexQuestion:
            try question(action)
        case .codexAsyncCollapsed:
            try collapsedQuestions(action)
        case .codexAsyncQuestion:
            try asyncQuestion(action)
        case .codexWorkspaceTrust:
            try workspaceTrust(action)
        case .claudeBash, .claudeFileEdit, .claudeFileCreate, .claudeFileRead, .claudeFetch, .claudePlan,
            .claudeQuestion, .claudeQuestionReview, .claudeWorkspaceTrust, .ompApproval, .ompQuestion,
            .ompQuestionReview, .grokPermission, .grokQuestion, .grokCancelTurn, .grokFork, .openCodePermission,
            .openCodeQuestion, .agyCommand, .agyFileEdit, .agyFileCreate, .agyQuestion, .agyWorkspaceTrust, .piQuestion, .piWorkspaceTrust,
            .devinWorkspaceTrust, .devinPermission, .devinQuestion, .devinPlan, .droidWorkspaceTrust, .droidPermission, .droidQuestion, .droidQuestionReview, .droidSpec, .droidSpecFeedback, .droidSpecAutonomy:
            throw .unsupported(String(localized: "Not a Codex dialog."))
        }
    }

    /// A digit acts at once. Declining ends the turn, and Codex then waits
    /// for the user to say what to do differently in the composer.
    private func approval(_ action: DialogAction) throws(DialogPlanError) -> DialogActionPlan {
        switch action {
        case .choose(let ordinal):
            guard let option = dialog.option(ordinal) else { throw .noSuchOption(ordinal) }
            var builder = StepBuilder(dialog: dialog)
            try builder.press(option)
            return DialogActionPlan(
                steps: builder.steps, confirmation: .fingerprintChangeOrUnblocked,
                focusesComposer: option.role == .decline)
        case .dismiss:
            return DialogActionPlan(
                steps: [.keys(["esc"])], confirmation: .fingerprintChangeOrUnblocked, focusesComposer: true)
        case .amend, .respond, .approvePlan:
            throw .unsupported(
                String(localized: "Codex ignores text on approvals; decline, then tell Codex in the composer."))
        case .submitSelection, .expandQuestions, .skipQuestion, .focus, .openNote:
            throw .unsupported(String(localized: "The approval has no such action."))
        }
    }

    /// A digit answers and moves to the next question. Tab opens the
    /// highlighted option's notes; with notes open, keys go to the notes
    /// instead, and Esc clears them.
    private func question(_ action: DialogAction) throws(DialogPlanError) -> DialogActionPlan {
        let notes = dialog.focus.notesText
        if let notes, !notes.isEmpty { throw .textFieldNotEmpty }
        switch action {
        case .choose(let ordinal):
            guard let option = dialog.option(ordinal) else { throw .noSuchOption(ordinal) }
            guard notes == nil else {
                throw .unsupported(String(localized: "Codex's notes field is open, so keys would be typed into it."))
            }
            var builder = StepBuilder(dialog: dialog)
            try builder.press(option)
            builder.append(nextQuestion())
            return DialogActionPlan(steps: builder.steps, confirmation: .fingerprintChangeOrUnblocked)
        case .respond(let ordinal, let text):
            guard let option = dialog.option(ordinal) else { throw .noSuchOption(ordinal) }
            guard option.role == .otherText else {
                throw .unsupported(String(localized: "Heeler adds notes only to None of the above."))
            }
            let text = try DialogActionPlanner.fieldText(text)
            var builder = StepBuilder(dialog: dialog)
            if notes != nil {
                // The open notes belong to the highlighted option.
                guard dialog.focus.focusedOrdinal == ordinal else {
                    throw .unsupported(String(localized: "Codex's notes field is open on another option."))
                }
            } else {
                try builder.move(to: ordinal)
                // Codex 0.162.1 drops a paste while the options have focus,
                // so Tab opens the highlighted option's notes first.
                builder.keys("tab")
                builder.expect(.notes(""))
            }
            builder.paste(text)
            builder.expect(.notes(text))
            builder.keys("enter")
            builder.append(nextQuestion())
            return DialogActionPlan(steps: builder.steps, confirmation: .fingerprintChangeOrUnblocked)
        case .dismiss:
            guard notes == nil else {
                throw .unsupported(String(localized: "Esc would clear Codex's notes rather than interrupt."))
            }
            return DialogActionPlan(
                steps: [.keys(["esc"])], confirmation: .fingerprintChangeOrUnblocked, focusesComposer: true)
        case .amend, .approvePlan, .submitSelection, .expandQuestions, .skipQuestion, .focus, .openNote:
            throw .unsupported(String(localized: "The question has no such action."))
        }
    }

    /// `? N questions` above the composer: shift+left opens them; Esc
    /// interrupts the running turn, as from the composer.
    private func collapsedQuestions(_ action: DialogAction) throws(DialogPlanError) -> DialogActionPlan {
        switch action {
        case .expandQuestions:
            DialogActionPlan(steps: [.keys(["shift+left"])], confirmation: .fingerprintChange)
        case .dismiss:
            DialogActionPlan(steps: [.keys(["esc"])], confirmation: .fingerprintChangeOrUnblocked, focusesComposer: true)
        case .choose, .amend, .respond, .approvePlan, .submitSelection, .skipQuestion, .focus, .openNote:
            throw .unsupported(String(localized: "Open the questions first."))
        }
    }

    /// A digit queues the answer, which Codex sends after the next tool
    /// call; ctrl+] skips the question without a record.
    private func asyncQuestion(_ action: DialogAction) throws(DialogPlanError) -> DialogActionPlan {
        switch action {
        case .choose(let ordinal):
            guard let option = dialog.option(ordinal) else { throw .noSuchOption(ordinal) }
            guard option.role == .answer else {
                throw .unsupported(String(localized: "Heeler does not answer with Codex's Other yet."))
            }
            var builder = StepBuilder(dialog: dialog)
            try builder.press(option)
            return DialogActionPlan(steps: builder.steps, confirmation: .queuedNotice(dialog.title))
        case .skipQuestion:
            return DialogActionPlan(steps: [.keys(["ctrl+]"])], confirmation: .fingerprintChangeOrUnblocked)
        case .dismiss, .amend, .respond, .approvePlan, .submitSelection, .expandQuestions, .focus, .openNote:
            throw .unsupported(String(localized: "Codex offers only an answer or a skip here."))
        }
    }

    /// Codex 0.165.0's trust screen ignores `1`, so an option goes by arrow
    /// keys and Enter; Esc quits, or goes back to the Agent Command Center.
    /// herdr can report the screen Idle throughout, so only the screen
    /// changing confirms.
    private func workspaceTrust(_ action: DialogAction) throws(DialogPlanError) -> DialogActionPlan {
        switch action {
        case .choose(let ordinal):
            guard dialog.option(ordinal) != nil else { throw .noSuchOption(ordinal) }
            var builder = StepBuilder(dialog: dialog)
            try builder.move(to: ordinal)
            builder.keys("enter")
            return DialogActionPlan(steps: builder.steps, confirmation: .fingerprintChange)
        case .dismiss:
            return DialogActionPlan(steps: [.keys(["esc"])], confirmation: .fingerprintChange)
        case .amend, .respond, .approvePlan, .submitSelection, .expandQuestions, .skipQuestion, .focus, .openNote:
            throw .unsupported(String(localized: "The trust screen has no such action."))
        }
    }

    /// `Question i/n` turns to `Question i+1/n` while questions remain.
    private func nextQuestion() -> [DialogStep] {
        guard let progress = dialog.progress, progress.hasPrefix("Question ") else { return [] }
        let numbers = progress.dropFirst("Question ".count).split(separator: "/").compactMap { Int($0) }
        guard numbers.count == 2, numbers[0] < numbers[1] else { return [] }
        return [.expect(.page("Question \(numbers[0] + 1)/\(numbers[1])"))]
    }
}
