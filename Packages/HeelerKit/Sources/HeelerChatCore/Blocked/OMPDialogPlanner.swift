import Foundation

/// Oh My Pi's keys for a card action. OMP binds no digits to its panels, so
/// no plan sends one; a list row is reached by arrow keys, each checked.
package struct OMPDialogPlanner {
    package let dialog: BlockedDialog
    /// The matched `ask` call, whose result confirms an answer.
    package var toolUseID: String? = nil

    package func plan(_ action: DialogAction) throws(DialogPlanError) -> DialogActionPlan {
        switch dialog.kind {
        case .ompApproval:
            try approval(action)
        case .ompQuestion, .ompQuestionReview:
            try question(action)
        case .claudeBash, .claudeFileEdit, .claudeFileCreate, .claudeFileRead, .claudeFetch, .claudePlan,
            .claudeQuestion, .claudeQuestionReview, .claudeWorkspaceTrust, .codexExec, .codexPatch, .codexNetwork,
            .codexQuestion, .codexAsyncCollapsed, .codexAsyncQuestion, .codexWorkspaceTrust, .grokPermission,
            .grokQuestion, .grokCancelTurn, .grokFork, .openCodePermission, .openCodeQuestion, .agyCommand,
            .agyFileEdit, .agyFileCreate, .agyQuestion, .agyWorkspaceTrust, .piQuestion, .piWorkspaceTrust, .devinWorkspaceTrust, .devinPermission, .devinQuestion, .devinPlan, .droidWorkspaceTrust, .droidPermission, .droidQuestion,
            .droidQuestionReview, .droidSpec, .droidSpecAutonomy, .droidSpecFeedback:
            throw .unsupported(String(localized: "Not an Oh My Pi dialog."))
        }
    }

    /// ctrl+q approves once, whichever row has focus; ctrl+enter reads as
    /// Enter without kitty keys. Esc denies, and OMP goes on with the turn,
    /// so the Composer keeps its focus. Oh My Pi 18.12's session approval
    /// has no key of its own: one arrow key per row to it, each checked,
    /// then Enter. While the prompt holds a draft, arrow keys and Enter go
    /// to the draft, so only Approve and Deny go. Leaving Blocked confirms
    /// any of them.
    private func approval(_ action: DialogAction) throws(DialogPlanError) -> DialogActionPlan {
        switch action {
        case .choose(let ordinal):
            guard let option = dialog.option(ordinal) else { throw .noSuchOption(ordinal) }
            switch option.role {
            case .approve:
                return DialogActionPlan(steps: [.keys(["ctrl+q"])], confirmation: .fingerprintChangeOrUnblocked)
            case .approvePersistent:
                guard !dialog.focus.composerDraftGuard else { throw Self.sessionUnderDraft }
                var builder = StepBuilder(dialog: dialog)
                try builder.press(option)
                return DialogActionPlan(steps: builder.steps, confirmation: .fingerprintChangeOrUnblocked)
            case .decline:
                return Self.deny
            default:
                throw .noSuchOption(ordinal)
            }
        case .dismiss:
            return Self.deny
        case .amend, .respond, .approvePlan:
            throw .unsupported(String(localized: "Oh My Pi takes no note with an approval."))
        case .submitSelection, .expandQuestions, .skipQuestion, .focus, .openNote:
            throw .unsupported(String(localized: "The approval has no such action."))
        }
    }

    private static let deny = DialogActionPlan(steps: [.keys(["esc"])], confirmation: .fingerprintChangeOrUnblocked)

    private static let sessionUnderDraft = DialogPlanError.unsupported(
        String(localized: "Oh My Pi's input box holds a draft, which would take the arrow keys. Clear it in the terminal to approve for the session."))

    private var confirmation: ConfirmationRule {
        toolUseID.map { .toolResult(id: $0) } ?? .fingerprintChangeOrUnblocked
    }

    /// Digits do nothing on a question: one arrow key per row, each checked,
    /// then Enter, which answers and turns to the next page, or submits on
    /// the review page. On OMP 19.2.1's `HtmlFormDialog`:
    /// - checkbox groups and `<select multiple>` toggle differing options with
    ///   Space before Enter (optionally pasting into `Other:`),
    /// - `<select>` dropdowns close any open overlay with Esc, step with
    ///   Left/Right, and submit with Enter,
    /// - `<input>` / `<textarea>` fields paste text (preserving newlines in
    ///   `<textarea>`) and submit with Enter,
    /// - `n` on a highlighted radio or checkbox option opens its note editor
    ///   without picking it,
    /// - an open inline option note saves with Enter or closes with Esc, and
    /// - Esc while the form holds focus first releases focus to the composer
    ///   where a second Esc cancels the ask and ends the turn.
    private func question(_ action: DialogAction) throws(DialogPlanError) -> DialogActionPlan {
        if action == .dismiss {
            return dismissQuestion()
        }
        guard !dialog.focus.composerDraftGuard else { throw .composerDraft }
        guard !dialog.focus.keysMissOptions else { throw Self.unfocusedQuestion }
        if dialog.focus.notesText != nil {
            return try openNoteAction(action)
        }
        switch dialog.subject.ompFieldKind {
        case .select(_, let total, _, _):
            return try selectQuestion(action, total: total)
        case .text(let isMultiline, _, let isRequired, _, _):
            return try textQuestion(action, isMultiline: isMultiline, isRequired: isRequired)
        case .choice, nil:
            break
        }
        guard !dialog.hasTypedText else { throw .textFieldNotEmpty }
        switch action {
        case .choose(let ordinal):
            guard let option = dialog.option(ordinal) else { throw .noSuchOption(ordinal) }
            switch option.role {
            case .answer:
                guard !dialog.isMultiSelect else {
                    throw .unsupported(String(localized: "A multi-select question takes its answers as a set."))
                }
                var builder = StepBuilder(dialog: dialog)
                try builder.press(option)
                builder.append(pageTurn())
                return DialogActionPlan(steps: builder.steps, confirmation: confirmation)
            case .submit:
                var builder = StepBuilder(dialog: dialog)
                try builder.press(option)
                return DialogActionPlan(steps: builder.steps, confirmation: confirmation)
            case .otherText:
                throw option.input != nil ? .needsText : Self.typedAnswer
            default:
                throw .noSuchOption(ordinal)
            }
        case .respond(let ordinal, let text):
            guard let option = dialog.option(ordinal) else { throw .noSuchOption(ordinal) }
            guard option.role == .otherText, option.input != nil else { throw Self.typedAnswer }
            guard !dialog.isMultiSelect else {
                throw .unsupported(String(localized: "A multi-select question takes its answers as a set."))
            }
            let clean = try DialogActionPlanner.fieldText(text)
            return try typedAnswer(clean, on: option)
        case .submitSelection(let ordinals, let text):
            return try submitSelection(ordinals, text: text)
        case .openNote(let ordinal):
            guard let option = dialog.option(ordinal) else { throw .noSuchOption(ordinal) }
            guard case .choice = dialog.subject.ompFieldKind, option.role == .answer else {
                throw .unsupported(String(localized: "Oh My Pi takes notes only on the question's options."))
            }
            // Up and Down only move the highlight; Space and Enter pick.
            var builder = StepBuilder(dialog: dialog)
            try builder.move(to: ordinal)
            builder.keys("n")
            builder.expect(.noteOpen(ordinal: ordinal))
            return DialogActionPlan(steps: builder.steps, confirmation: .stepsChecked)
        case .amend:
            throw Self.typedAnswer
        case .dismiss, .approvePlan, .expandQuestions, .skipQuestion, .focus:
            throw .unsupported(String(localized: "The question has no such action."))
        }
    }

    private func dismissQuestion() -> DialogActionPlan {
        guard dialog.subject.escReleasesFocus else {
            return DialogActionPlan(steps: [.keys(["esc"])], confirmation: confirmation)
        }
        var steps: [DialogStep] = []
        if dialog.focus.notesText != nil {
            steps.append(.keys(["esc"]))
            steps.append(.expect(.notesClosed))
        }
        if dialog.focus.dropdownOpen {
            steps.append(.keys(["esc"]))
            steps.append(.expect(.dropdownClosed))
        }
        if !dialog.focus.keysMissOptions, !dialog.focus.composerDraftGuard {
            steps.append(.keys(["esc"]))
            steps.append(.expect(.focusReleased))
        }
        steps.append(.keys(["esc"]))
        return DialogActionPlan(steps: steps, confirmation: confirmation)
    }

    /// The open note's Save and Keep. Save puts the card's text in place of
    /// what the editor holds, so editing a saved note replaces it: ctrl+u
    /// clears the editor first, its caret being at the end of the note
    /// `n` opened. Blank text removes the note, as in the terminal.
    private func openNoteAction(_ action: DialogAction) throws(DialogPlanError) -> DialogActionPlan {
        switch action {
        case .amend(let ordinal, let note):
            guard dialog.option(ordinal) != nil else { throw .noSuchOption(ordinal) }
            let open = dialog.focus.notesText ?? ""
            var steps: [DialogStep] = []
            if !open.isEmpty {
                steps += [.keys(["ctrl+u"]), .expect(.notes(""))]
            }
            if note.trimmingCharacters(in: .whitespaces).isEmpty, !open.isEmpty {
                steps += [.keys(["enter"]), .expect(.notesClosed)]
                return DialogActionPlan(steps: steps, confirmation: .stepsChecked)
            }
            let clean = try DialogActionPlanner.fieldText(note)
            steps += [.paste(clean), .expect(.notes(clean)), .keys(["enter"]), .expect(.notesClosed)]
            return DialogActionPlan(steps: steps, confirmation: .stepsChecked)
        case .choose(let ordinal):
            guard dialog.option(ordinal) != nil else { throw .noSuchOption(ordinal) }
            return DialogActionPlan(steps: [.keys(["enter"]), .expect(.notesClosed)], confirmation: .stepsChecked)
        case .focus(let ordinal):
            guard dialog.option(ordinal) != nil else { throw .noSuchOption(ordinal) }
            return DialogActionPlan(steps: [.keys(["esc"]), .expect(.notesClosed)], confirmation: .stepsChecked)
        case .dismiss, .respond, .approvePlan, .submitSelection, .expandQuestions, .skipQuestion, .openNote:
            throw .unsupported(String(localized: "Save or close Oh My Pi's note editor before answering."))
        }
    }

    private func selectQuestion(_ action: DialogAction, total: Int) throws(DialogPlanError) -> DialogActionPlan {
        switch action {
        case .choose(let ordinal):
            guard (1...total).contains(ordinal) else { throw .noSuchOption(ordinal) }
            var builder = StepBuilder(dialog: dialog)
            if dialog.focus.dropdownOpen {
                builder.keys("esc")
                builder.expect(.dropdownClosed)
            }
            try builder.move(to: ordinal, axis: .horizontal)
            builder.keys("enter")
            builder.append(pageTurn())
            return DialogActionPlan(steps: builder.steps, confirmation: confirmation)
        case .focus(let ordinal):
            guard (1...total).contains(ordinal) else { throw .noSuchOption(ordinal) }
            var builder = StepBuilder(dialog: dialog)
            if dialog.focus.dropdownOpen {
                builder.keys("esc")
                builder.expect(.dropdownClosed)
            }
            try builder.move(to: ordinal, axis: .horizontal)
            return DialogActionPlan(steps: builder.steps, confirmation: .stepsChecked)
        case .dismiss, .amend, .respond, .approvePlan, .submitSelection, .expandQuestions, .skipQuestion, .openNote:
            throw .unsupported(String(localized: "The question has no such action."))
        }
    }

    private func textQuestion(
        _ action: DialogAction, isMultiline: Bool, isRequired: Bool
    ) throws(DialogPlanError) -> DialogActionPlan {
        switch action {
        case .respond(let ordinal, let text):
            guard ordinal == 1 else { throw .noSuchOption(ordinal) }
            guard !dialog.hasTypedText else { throw .textFieldNotEmpty }
            let clean =
                if isMultiline {
                    try DialogActionPlanner.multilineFieldText(text)
                } else {
                    try DialogActionPlanner.fieldText(text)
                }
            var builder = StepBuilder(dialog: dialog)
            builder.paste(clean)
            builder.expect(.inputText(clean))
            builder.keys("enter")
            builder.append(pageTurn())
            return DialogActionPlan(steps: builder.steps, confirmation: confirmation)
        case .choose(let ordinal):
            guard ordinal == 1 else { throw .noSuchOption(ordinal) }
            guard dialog.focus.inputText != nil || !isRequired else { throw .needsText }
            var builder = StepBuilder(dialog: dialog)
            builder.keys("enter")
            builder.append(pageTurn())
            return DialogActionPlan(steps: builder.steps, confirmation: confirmation)
        case .dismiss, .amend, .approvePlan, .submitSelection, .expandQuestions, .skipQuestion, .focus, .openNote:
            throw .unsupported(String(localized: "The question has no such action."))
        }
    }

    private func submitSelection(
        _ ordinals: Set<Int>, text: String?
    ) throws(DialogPlanError) -> DialogActionPlan {
        guard dialog.isMultiSelect else {
            throw .unsupported(String(localized: "The question has no such action."))
        }
        var cleanText: String?
        var otherOption: DialogOption?
        if let text {
            guard let other = dialog.options.first(where: { $0.role == .otherText && $0.input != nil }) else {
                throw Self.typedAnswer
            }
            cleanText = try DialogActionPlanner.fieldText(text)
            otherOption = other
        }
        guard !ordinals.isEmpty || cleanText != nil else { throw .emptySelection }
        for ordinal in ordinals.sorted() {
            guard let option = dialog.option(ordinal) else { throw .noSuchOption(ordinal) }
            guard option.role == .answer else {
                throw .unsupported(String(localized: "Option \(ordinal) is not an answer Heeler can check."))
            }
        }
        let toggles = dialog.options.filter {
            $0.role == .answer && ordinals.contains($0.ordinal) != dialog.focus.checked.contains($0.ordinal)
        }
        if let cleanText, let otherOption {
            return try typedAnswer(cleanText, on: otherOption, toggling: toggles)
        }
        var builder = StepBuilder(dialog: dialog)
        var checked = dialog.focus.checked
        for option in toggles {
            try builder.move(to: option.ordinal)
            builder.keys("space")
            checked.formSymmetricDifference([option.ordinal])
            builder.expect(.checked(checked))
        }
        if toggles.isEmpty, let focused = dialog.focus.focusedOrdinal,
            dialog.option(focused)?.role != .answer,
            let answer = dialog.options.last(where: { $0.role == .answer })
        {
            try builder.move(to: answer.ordinal)
        }
        builder.keys("enter")
        builder.append(pageTurn())
        return DialogActionPlan(steps: builder.steps, confirmation: confirmation)
    }

    private func typedAnswer(
        _ text: String, on other: DialogOption, toggling toggles: [DialogOption] = []
    ) throws(DialogPlanError) -> DialogActionPlan {
        guard var row = dialog.focus.focusedOrdinal else { throw .noFocus }
        var keys: [String] = []
        var checked = dialog.focus.checked
        func move(to target: Int) {
            keys += Array(repeating: target > row ? "down" : "up", count: abs(target - row))
            row = target
        }
        for option in toggles {
            move(to: option.ordinal)
            keys.append("space")
            checked.formSymmetricDifference([option.ordinal])
        }
        move(to: other.ordinal)
        var steps: [DialogStep] = []
        if !keys.isEmpty {
            steps.append(.keys(keys))
            if !toggles.isEmpty { steps.append(.expect(.checked(checked))) }
            steps.append(.expect(.focus(ordinal: other.ordinal)))
        }
        steps += [.paste(text), .expect(.inputText(text)), .keys(["enter"])] + pageTurn()
        return DialogActionPlan(steps: steps, confirmation: confirmation)
    }

    private static let typedAnswer = DialogPlanError.unsupported(
        String(localized: "Heeler doesn't type into Oh My Pi's questions. Write your own answer or a note in the terminal."))

    private static let unfocusedQuestion = DialogPlanError.unsupported(
        String(localized: "Oh My Pi's question doesn't have focus. Answer it in the terminal."))

    /// Answering a page shows the next one, and after the last the review.
    private func pageTurn() -> [DialogStep] {
        guard dialog.kind == .ompQuestion else { return [] }
        if let (index, count) = dialog.questionPage, count > 1 {
            let next = index < count ? "Question \(index + 1)/\(count)" : OMPDialogParser.reviewTitle
            return [.expect(.page(next))]
        }
        let headers = dialog.subject.questionHeaders
        guard headers.count > 1, let current = dialog.progress,
            let index = headers.firstIndex(of: current)
        else { return [] }
        let next = headers.indices.contains(index + 1) ? headers[index + 1] : OMPDialogParser.reviewTitle
        return [.expect(.page(next))]
    }

    package init(dialog: BlockedDialog, toolUseID: String? = nil) {
        self.dialog = dialog
        self.toolUseID = toolUseID
    }
}
