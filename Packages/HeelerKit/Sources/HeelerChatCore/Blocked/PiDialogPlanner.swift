import Foundation

/// Pi's keys for a card action.
///
/// The trust prompt's options have no digits: arrow keys reach one and Enter
/// picks it; Esc cancels.
package struct PiDialogPlanner {
    package let dialog: BlockedDialog

    package init(dialog: BlockedDialog) {
        self.dialog = dialog
    }

    package func plan(_ action: DialogAction) throws(DialogPlanError) -> DialogActionPlan {
        switch dialog.kind {
        case .piWorkspaceTrust:
            try trust(action)
        case .claudeBash, .claudeFileEdit, .claudeFileCreate, .claudeFileRead, .claudeFetch, .claudePlan,
            .claudeQuestion, .claudeQuestionReview, .claudeWorkspaceTrust, .codexExec, .codexPatch, .codexNetwork,
            .codexQuestion, .codexAsyncCollapsed, .codexAsyncQuestion, .codexWorkspaceTrust, .ompApproval, .ompQuestion,
            .ompQuestionReview, .grokPermission, .grokQuestion, .grokCancelTurn, .grokFork, .openCodePermission,
            .openCodeQuestion, .agyCommand, .agyFileEdit, .agyFileCreate, .agyQuestion, .agyWorkspaceTrust,
            .devinWorkspaceTrust, .devinPermission, .devinQuestion, .devinPlan, .droidWorkspaceTrust, .droidPermission,
            .droidQuestion, .droidQuestionReview, .droidSpec, .droidSpecFeedback, .droidSpecAutonomy:
            throw .unsupported(String(localized: "Not a Pi dialog."))
        }
    }

    private func trust(_ action: DialogAction) throws(DialogPlanError) -> DialogActionPlan {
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
            throw .unsupported(String(localized: "The trust prompt has no such action."))
        }
    }
}
