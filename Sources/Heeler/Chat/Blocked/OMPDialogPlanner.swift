import Foundation

/// Oh My Pi's keys for a card action. OMP binds no digits to its panels, so
/// no plan sends one; a list row is reached by arrow keys, each checked.
struct OMPDialogPlanner {
    let dialog: BlockedDialog
    /// The matched `ask` call, whose result confirms an answer.
    var toolUseID: String? = nil

    func plan(_ action: DialogAction) throws(DialogPlanError) -> DialogActionPlan {
        switch dialog.kind {
        case .ompApproval:
            try approval(action)
        case .ompQuestion, .ompQuestionReview:
            try question(action)
        case .claudeBash, .claudeFileEdit, .claudeFileCreate, .claudeFileRead, .claudeFetch, .claudePlan,
            .claudeQuestion, .claudeQuestionReview, .claudeWorkspaceTrust, .codexExec, .codexPatch, .codexNetwork,
            .codexQuestion, .codexAsyncCollapsed, .codexAsyncQuestion, .codexWorkspaceTrust, .grokPermission,
            .grokQuestion, .grokCancelTurn, .grokFork, .openCodePermission, .openCodeQuestion, .agyCommand,
            .agyFileEdit, .agyFileCreate, .agyQuestion, .agyWorkspaceTrust, .devinWorkspaceTrust, .devinPermission, .devinQuestion, .devinPlan, .droidWorkspaceTrust, .droidPermission, .droidQuestion,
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
        case .submitSelection, .expandQuestions, .skipQuestion, .focus:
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
    /// the review page. On OMP 19.2.1's `HtmlFormDialog`, checkbox groups
    /// toggle each differing option with Space before Enter, and Esc while
    /// the form holds focus first releases focus to the composer where a
    /// second Esc cancels the ask and ends the turn. While the prompt below
    /// holds a draft or already holds focus, every key but a single Esc goes
    /// to the composer.
    private func question(_ action: DialogAction) throws(DialogPlanError) -> DialogActionPlan {
        if action == .dismiss {
            if dialog.subject.escReleasesFocus, !dialog.focus.keysMissOptions, !dialog.focus.composerDraftGuard {
                return DialogActionPlan(
                    steps: [.keys(["esc"]), .expect(.focusReleased), .keys(["esc"])],
                    confirmation: confirmation)
            }
            return DialogActionPlan(steps: [.keys(["esc"])], confirmation: confirmation)
        }
        guard !dialog.focus.composerDraftGuard else { throw .composerDraft }
        guard !dialog.focus.keysMissOptions else { throw Self.unfocusedQuestion }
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
                throw Self.typedAnswer
            default:
                throw .noSuchOption(ordinal)
            }
        case .submitSelection(let ordinals, let text):
            return try submitSelection(ordinals, text: text)
        case .respond, .amend:
            throw Self.typedAnswer
        case .dismiss, .approvePlan, .expandQuestions, .skipQuestion, .focus:
            throw .unsupported(String(localized: "The question has no such action."))
        }
    }

    private func submitSelection(
        _ ordinals: Set<Int>, text: String?
    ) throws(DialogPlanError) -> DialogActionPlan {
        guard dialog.isMultiSelect else {
            throw .unsupported(String(localized: "The question has no such action."))
        }
        guard text == nil else { throw Self.typedAnswer }
        guard !ordinals.isEmpty else { throw .emptySelection }
        for ordinal in ordinals.sorted() {
            guard let option = dialog.option(ordinal) else { throw .noSuchOption(ordinal) }
            guard option.role == .answer else {
                throw .unsupported(String(localized: "Option \(ordinal) is not an answer Heeler can check."))
            }
        }
        let toggles = dialog.options.filter {
            $0.role == .answer && ordinals.contains($0.ordinal) != dialog.focus.checked.contains($0.ordinal)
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
}
