import Foundation
import Testing

@testable import Heeler

@MainActor
@Suite("AgentChatSurfacePresentationModel")
struct AgentChatSurfacePresentationModelTests {
    @Test func modalPresentationReflectsEveryActiveSurface() {
        let model = AgentChatSurfacePresentationModel()
        #expect(!model.isPresentingModal(certRenewalPendingManualPaste: false))

        #expect(model.isPresentingModal(certRenewalPendingManualPaste: true))

        model.isConfirmingClose = true
        #expect(model.isPresentingModal(certRenewalPendingManualPaste: false))
        model.isConfirmingClose = false

        model.openBackgroundWork(focus: "job-1")
        #expect(model.isShowingBackgroundWork)
        #expect(model.backgroundWorkFocus == "job-1")
        #expect(model.isPresentingModal(certRenewalPendingManualPaste: false))
        model.isShowingBackgroundWork = false

        model.isShowingSwarm = true
        #expect(model.isPresentingModal(certRenewalPendingManualPaste: false))
        model.isShowingSwarm = false

        model.isShowingSteps = true
        #expect(model.isPresentingModal(certRenewalPendingManualPaste: false))
        model.isShowingSteps = false

        model.isShowingArtifacts = true
        #expect(model.isPresentingModal(certRenewalPendingManualPaste: false))
        model.isShowingArtifacts = false

        model.isChoosingConversation = true
        #expect(model.isPresentingModal(certRenewalPendingManualPaste: false))
        model.isChoosingConversation = false

        model.showsDroidHook = true
        #expect(model.isPresentingModal(certRenewalPendingManualPaste: false))
        model.showsDroidHook = false

        model.permissionErrorMessage = "Failed"
        #expect(model.isPresentingModal(certRenewalPendingManualPaste: false))
        model.dismissPermissionError()
        #expect(model.permissionErrorMessage == nil)

        model.openTerminalOverview(keyboardIsUp: true)
        #expect(model.isShowingTerminalOverview)
        #expect(model.terminalOverviewCarriesKeyboard)
        #expect(model.composerKeyboardDismissRequest == 1)
        #expect(model.isPresentingModal(certRenewalPendingManualPaste: false))
        model.isShowingTerminalOverview = false

        #expect(!model.isPresentingModal(certRenewalPendingManualPaste: false))
    }

    @Test func entryJumpAndCloseConfirmationActionsUpdateStateDeterministically() {
        let model = AgentChatSurfacePresentationModel()
        let entryA = ChatEntryID(rawValue: "entry-a")
        let entryB = ChatEntryID(rawValue: "entry-b")
        model.requestJumpToEntry(entryA)
        #expect(model.entryJumpSequence == 1)
        #expect(model.entryJumpRequest == ChatTimelineEntryJumpRequest(token: 1, entryID: entryA))

        model.requestJumpToEntry(entryB)
        #expect(model.entryJumpSequence == 2)
        #expect(model.entryJumpRequest == ChatTimelineEntryJumpRequest(token: 2, entryID: entryB))

        model.dismissComposerKeyboard()
        #expect(model.composerKeyboardDismissRequest == 1)

        let closeRequest = AgentCloseRequest.closeAgent(losing: [])
        model.requestCloseConfirmation(closeRequest)
        #expect(model.isConfirmingClose)
        #expect(model.closeRequest == closeRequest)
    }

    @Test func askSwitchQuestionAnswersAndIgnoresMismatchedIDs() async throws {
        let model = AgentChatSurfacePresentationModel()
        let question = ChatSwitchQuestion(
            title: "Switch model?",
            detail: "Changes active model for this conversation.",
            yes: "Yes, switch to sonnet",
            yesIsFocused: true
        )

        let pending = Task { @MainActor in
            await model.askSwitchQuestion(
                question,
                isOnStage: { true },
                timeout: .seconds(5),
                pollInterval: .milliseconds(10)
            )
        }

        while model.switchQuestion == nil {
            await Task.yield()
        }
        #expect(model.isPresentingModal(certRenewalPendingManualPaste: false))

        model.answerSwitch(false, id: UUID())
        #expect(model.switchQuestion != nil)

        let activeID = try #require(model.switchQuestion?.id)
        model.answerSwitch(true, id: activeID)

        let accepted = await pending.value
        #expect(accepted)
        #expect(model.switchQuestion == nil)
    }

    @Test func askSwitchQuestionDeclinesWhenOffStageOrTimedOut() async {
        let model = AgentChatSurfacePresentationModel()
        let question = ChatSwitchQuestion(
            title: "Switch model?",
            detail: "Detail",
            yes: "Yes, switch to opus",
            yesIsFocused: false
        )

        let immediate = await model.askSwitchQuestion(question, isOnStage: { false })
        #expect(!immediate)
        #expect(model.switchQuestion == nil)

        let timedOut = await model.askSwitchQuestion(
            question,
            isOnStage: { true },
            timeout: .milliseconds(25),
            pollInterval: .milliseconds(5)
        )
        #expect(!timedOut)
        #expect(model.switchQuestion == nil)
    }

    @Test func switchTaskSupersedesPreviousTaskWithoutClearingActiveState() async {
        let model = AgentChatSurfacePresentationModel()
        var firstCancelled = false

        model.beginSwitchTask {
            do {
                try await Task.sleep(for: .seconds(5))
            } catch {
                firstCancelled = true
            }
        }
        #expect(model.hasActiveSwitchTask)

        var secondFinished = false
        model.beginSwitchTask {
            try? await Task.sleep(for: .milliseconds(25))
            secondFinished = true
        }
        #expect(model.hasActiveSwitchTask)

        let deadline = ContinuousClock.now + .seconds(2)
        while model.hasActiveSwitchTask && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }

        #expect(firstCancelled)
        #expect(secondFinished)
        #expect(!model.hasActiveSwitchTask)
    }

    @Test func pendingSettingsWatcherDeduplicatesAndCancelsCleanly() async {
        let model = AgentChatSurfacePresentationModel()
        var starts = 0

        model.startPendingSettingsWatcher {
            starts += 1
            try? await Task.sleep(for: .seconds(5))
        }
        model.startPendingSettingsWatcher {
            starts += 1
        }
        #expect(model.hasPendingSettingsWatcher)

        let startDeadline = ContinuousClock.now + .seconds(1)
        while starts == 0 && ContinuousClock.now < startDeadline {
            await Task.yield()
        }
        #expect(starts == 1)

        model.cancelPendingSettingsWatcher()
        #expect(!model.hasPendingSettingsWatcher)
    }

    @Test func checkAgainHoldsUntilAnsweredAndIgnoresDuplicateStarts() async {
        let model = AgentChatSurfacePresentationModel()
        var retries = 0
        var answered = false

        model.startCheckAgain(
            presentation: .locating,
            minimum: .milliseconds(20),
            limit: .seconds(2),
            poll: .milliseconds(5),
            onRetry: { retries += 1 },
            isAnswered: { answered }
        )
        model.startCheckAgain(
            presentation: .locating,
            minimum: .milliseconds(20),
            limit: .seconds(2),
            poll: .milliseconds(5),
            onRetry: { retries += 1 },
            isAnswered: { answered }
        )

        #expect(retries == 1)
        #expect(model.checkAgain != nil)

        answered = true
        let deadline = ContinuousClock.now + .seconds(2)
        while model.checkAgain != nil && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(model.checkAgain == nil)
    }

    @Test func handleStageLeftCancelsAllOrchestrationAndRunsLeaveHook() async {
        let model = AgentChatSurfacePresentationModel()
        model.isHoldingTopJump = true

        model.beginSwitchTask {
            try? await Task.sleep(for: .seconds(5))
        }
        model.startPendingSettingsWatcher {
            try? await Task.sleep(for: .seconds(5))
        }
        model.startCheckAgain(
            presentation: .locating,
            minimum: .seconds(5),
            limit: .seconds(10),
            onRetry: {},
            isAnswered: { false }
        )
        let questionTask = Task { @MainActor in
            await model.askSwitchQuestion(
                ChatSwitchQuestion(title: "Switch?", detail: "Detail", yes: "Yes", yesIsFocused: true),
                isOnStage: { true },
                timeout: .seconds(5),
                pollInterval: .milliseconds(10)
            )
        }
        while model.switchQuestion == nil {
            await Task.yield()
        }

        var leftCount = 0
        model.handleStageLeft {
            leftCount += 1
        }

        let questionResult = await questionTask.value
        #expect(!questionResult)
        #expect(leftCount == 1)
        #expect(!model.isHoldingTopJump)
        #expect(!model.hasActiveSwitchTask)
        #expect(!model.hasPendingSettingsWatcher)
        #expect(model.switchQuestion == nil)
        #expect(model.checkAgain == nil)
        #expect(!model.hasActiveStageExit)
    }

    @Test func aRefusedSideQuestionKeepsItsNoticeUntilTheDraftIsEdited() {
        let model = AgentChatSurfacePresentationModel()
        model.sideChatDraft = "typed meanwhile"

        model.restoreSideQuestion("Why?", notice: "The Agent is busy.")

        #expect(model.sideChatDraft == "Why?\ntyped meanwhile")
        #expect(model.sideChatNotice == "The Agent is busy.")

        model.editSideChatDraft("Why now?")

        #expect(model.sideChatDraft == "Why now?")
        #expect(model.sideChatNotice == nil)
    }

    @Test func switchQuestionParsesScreenDialogAndRejectsUnrelatedScreens() throws {
        let screen = ANSIScreenDecoder.decode(
            "Switch to Sonnet 4?\nContext stays intact.\n❯ Yes, switch to Sonnet 4\n  No, keep current"
        )
        let parsed = try #require(ChatSwitchQuestion(screen))
        #expect(parsed.title == "Switch to Sonnet 4?")
        #expect(parsed.detail == "Context stays intact.")
        #expect(parsed.yes == "Yes, switch to Sonnet 4")
        #expect(parsed.yesIsFocused)

        let unrelated = ANSIScreenDecoder.decode("All tests passed.")
        #expect(ChatSwitchQuestion(unrelated) == nil)
    }
}
