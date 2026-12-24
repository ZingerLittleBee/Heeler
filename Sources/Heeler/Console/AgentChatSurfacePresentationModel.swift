import Foundation
import HeelerChatCore
import HeelerCore
import HeelerDomain
import HeelerExtensionCore
import Observation
import SwiftUI

struct ChatSwitchQuestion: Equatable, Sendable {
    let id = UUID()
    let title: String
    let detail: String
    let yes: String
    let yesIsFocused: Bool
    var answer: AsyncStream<Bool>.Continuation?

    init(
        title: String,
        detail: String,
        yes: String,
        yesIsFocused: Bool
    ) {
        self.title = title
        self.detail = detail
        self.yes = yes
        self.yesIsFocused = yesIsFocused
    }

    init?(_ screen: ANSIScreen) {
        let rows = screen.rows.map { $0.text.trimmingCharacters(in: .whitespaces) }
        guard let top = rows.lastIndex(where: { $0.hasSuffix("?") && $0.hasPrefix("Switch ") }),
            let option = rows[top...].firstIndex(where: { $0.contains("Yes, switch to") })
        else { return nil }
        title = rows[top]
        detail = rows[(top + 1)..<option].filter { !$0.isEmpty }.joined(separator: " ")
        yes = rows[option].range(of: "Yes, switch to").map { String(rows[option][$0.lowerBound...]) } ?? "Yes"
        yesIsFocused = rows[option].hasPrefix("❯")
    }

    static func == (a: ChatSwitchQuestion, b: ChatSwitchQuestion) -> Bool {
        (a.title, a.detail, a.yes, a.yesIsFocused) == (b.title, b.detail, b.yes, b.yesIsFocused)
    }

    func answering(with continuation: AsyncStream<Bool>.Continuation) -> ChatSwitchQuestion {
        var copy = self
        copy.answer = continuation
        return copy
    }
}

struct ChatCheckAgainHold {
    static let minimum: Duration = .milliseconds(800)
    static let limit: Duration = .seconds(8)
    static let animation = Animation.smooth(duration: 0.35)

    let id = UUID()
    let presentation: ChatSurfacePresentation

    @MainActor
    static func wait(
        minimum: Duration = Self.minimum,
        limit: Duration = Self.limit,
        poll: Duration = .milliseconds(50),
        until isAnswered: @MainActor () -> Bool
    ) async {
        let deadline = ContinuousClock.now + limit
        try? await Task.sleep(for: minimum)
        while !Task.isCancelled, !isAnswered(), ContinuousClock.now < deadline {
            let remaining = ContinuousClock.now.duration(to: deadline)
            try? await Task.sleep(for: min(poll, max(.zero, remaining)))
        }
    }
}

enum ChatPanelKind: Equatable, Sendable {
    case sideChat
    case swarm
}

@MainActor
@Observable
final class AgentChatSurfacePresentationModel {
    let viewerID = UUID()

    var sharedModals = AgentSurfaceModalState()
    var isConfirmingClose = false
    var closeRequest = AgentCloseRequest.closeAgent(losing: [])
    var openCodeEditFlow: HarnessConfigEditFlow?
    var extensionFlow: HeelersExtensionFlow?
    var showsDroidHook = false
    var ampInstall: AmpPluginInstallSheet.Request?
    var previewedFile: HostFilePreview?
    @ObservationIgnored var previewPace = HostFilePace()
    var switchQuestion: ChatSwitchQuestion?
    var permissionErrorMessage: String?
    var isShowingTerminalOverview = false
    var terminalOverviewCarriesKeyboard = false
    var isShowingBackgroundWork = false
    var backgroundWorkFocus: String?
    var openPanel: ChatPanelKind?
    var previewedImage: ChatPanelImage?
    let swarmStage = ChatSwarmStage()
    let swarmPull = ChatPanelPull()
    var isSwarmFullScreen = false
    var pendingReminder: ChatSwarmReminder?
    var memberCardTookKeyboard = false
    var composerFocusRequest = 0
    var isSideChatFullScreen = false
    var sideChatOverlapsHeader = false
    let sideChatPull = ChatPanelPull()
    var sideChatNotice: String?
    var isSendingSideQuestion = false
    var focusesSideChatOnOpen = false
    var keyboardServesSideChat = false
    var isShowingSteps = false
    var isShowingArtifacts = false
    var isChoosingConversation = false
    var conversationSwitch: ChatSwitchRequest?
    var isShowingTimelineStatus = false
    var shownTimelineStatus: ChatTimelineStatus?
    @ObservationIgnored private var timelineStatusFollowUp: (@MainActor () -> Void)?

    var jumpRequest = 0
    var previousMessageRequest = 0
    var nextMessageRequest = 0
    var topJumpRequest = 0
    var isHoldingTopJump = false
    var followRequest = 0
    var collapseRequest = 0
    var entryJumpRequest: ChatTimelineEntryJumpRequest?
    @ObservationIgnored private(set) var entryJumpSequence = 0
    var hasOfferedWorkspaceDrawer = false
    var composerKeyboardPresentation: AgentComposerKeyboardPresentation = .hidden
    var isOpening = true
    var composerKeyboardDismissRequest = 0
    var welcomeModel: String?
    var welcomeEffort: String?
    var agyModels: [AgyModelCatalog.Choice] = []

    var checkAgain: ChatCheckAgainHold?

    @ObservationIgnored private var stageExitTask: Task<Void, Never>?
    @ObservationIgnored private var switchTask: Task<Void, Never>?
    @ObservationIgnored private var switchTaskID: UUID?
    @ObservationIgnored private var pendingSettingsWatcherTask: Task<Void, Never>?
    @ObservationIgnored private var pendingSettingsWatcherID: UUID?
    @ObservationIgnored private var checkAgainTask: Task<Void, Never>?

    var hasActiveSwitchTask: Bool { switchTask != nil }
    var hasPendingSettingsWatcher: Bool { pendingSettingsWatcherTask != nil }
    var hasActiveStageExit: Bool { stageExitTask != nil }

    func isPresentingModal(certRenewalPendingManualPaste: Bool) -> Bool {
        sharedModals.isPresenting
            || isConfirmingClose
            || isShowingBackgroundWork
            || (openPanel == .sideChat && isSideChatFullScreen)
            || isShowingSteps
            || isShowingArtifacts
            || switchQuestion != nil
            || openCodeEditFlow != nil
            || extensionFlow != nil
            || showsDroidHook
            || ampInstall != nil
            || isChoosingConversation
            || isShowingTimelineStatus
            || conversationSwitch != nil
            || previewedFile != nil
            || previewedImage != nil
            || isShowingTerminalOverview
            || permissionErrorMessage != nil
            || certRenewalPendingManualPaste
    }

    func requestJumpToEntry(_ entryID: ChatEntryID) {
        entryJumpSequence += 1
        entryJumpRequest = ChatTimelineEntryJumpRequest(token: entryJumpSequence, entryID: entryID)
    }

    func dismissComposerKeyboard() {
        composerKeyboardDismissRequest += 1
    }

    func openTerminalOverview(keyboardIsUp: Bool) {
        terminalOverviewCarriesKeyboard = keyboardIsUp
        composerKeyboardDismissRequest += 1
        isShowingTerminalOverview = true
    }

    func openBackgroundWork(focus: String? = nil) {
        backgroundWorkFocus = focus
        isShowingBackgroundWork = true
    }

    func showTimelineStatus(_ status: ChatTimelineStatus) {
        timelineStatusFollowUp = nil
        shownTimelineStatus = status
        isShowingTimelineStatus = true
    }

    func timelineStatusDidChange(to status: ChatTimelineStatus?) {
        if let status {
            shownTimelineStatus = status
        } else if isShowingTimelineStatus {
            timelineStatusFollowUp = nil
            isShowingTimelineStatus = false
        }
    }

    func closeTimelineStatus(then followUp: (@MainActor () -> Void)? = nil) {
        timelineStatusFollowUp = followUp
        isShowingTimelineStatus = false
    }

    func timelineStatusDidDismiss() {
        let followUp = timelineStatusFollowUp
        timelineStatusFollowUp = nil
        followUp?()
    }

    func requestCloseConfirmation(_ request: AgentCloseRequest) {
        closeRequest = request
        isConfirmingClose = true
    }

    func dismissPermissionError() {
        permissionErrorMessage = nil
    }

    func beginSwitchTask(_ work: @escaping @MainActor () async -> Void) {
        switchTask?.cancel()
        let taskID = UUID()
        switchTaskID = taskID
        switchTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.switchTaskID == taskID {
                    self.switchTask = nil
                    self.switchTaskID = nil
                }
            }
            await work()
        }
    }

    func cancelSwitchTask() {
        switchTask?.cancel()
        switchTask = nil
        switchTaskID = nil
    }

    func startPendingSettingsWatcher(_ work: @escaping @MainActor () async -> Void) {
        guard pendingSettingsWatcherTask == nil else { return }
        let watcherID = UUID()
        pendingSettingsWatcherID = watcherID
        pendingSettingsWatcherTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.pendingSettingsWatcherID == watcherID {
                    self.pendingSettingsWatcherTask = nil
                    self.pendingSettingsWatcherID = nil
                }
            }
            await work()
        }
    }

    func cancelPendingSettingsWatcher() {
        pendingSettingsWatcherTask?.cancel()
        pendingSettingsWatcherTask = nil
        pendingSettingsWatcherID = nil
    }

    func askSwitchQuestion(
        _ question: ChatSwitchQuestion,
        isOnStage: @escaping () -> Bool,
        timeout: Duration = .seconds(60),
        pollInterval: Duration = .seconds(1)
    ) async -> Bool {
        guard !Task.isCancelled, isOnStage() else { return false }
        let (answers, continuation) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let pending = question.answering(with: continuation)
        let questionID = pending.id
        switchQuestion = pending
        let watchdog = Task { @MainActor [weak self] in
            let deadline = ContinuousClock.now + timeout
            while !Task.isCancelled {
                if !isOnStage() || ContinuousClock.now >= deadline {
                    self?.answerSwitch(false, id: questionID)
                    return
                }
                try? await Task.sleep(for: pollInterval)
            }
        }
        defer {
            watchdog.cancel()
            if switchQuestion?.id == questionID {
                switchQuestion = nil
            }
            continuation.finish()
        }
        return await withTaskCancellationHandler {
            for await accepted in answers {
                return accepted
            }
            return false
        } onCancel: {
            continuation.finish()
        }
    }

    func answerSwitch(_ yes: Bool, id: UUID? = nil) {
        guard let question = switchQuestion, id == nil || question.id == id else { return }
        switchQuestion = nil
        question.answer?.yield(yes)
        question.answer?.finish()
    }

    func startCheckAgain(
        presentation: ChatSurfacePresentation,
        minimum: Duration = ChatCheckAgainHold.minimum,
        limit: Duration = ChatCheckAgainHold.limit,
        poll: Duration = .milliseconds(50),
        onRetry: () -> Void,
        isAnswered: @escaping @MainActor () -> Bool
    ) {
        guard checkAgain == nil else { return }
        let hold = ChatCheckAgainHold(presentation: presentation)
        withAnimation(ChatCheckAgainHold.animation) {
            checkAgain = hold
        }
        onRetry()
        checkAgainTask?.cancel()
        checkAgainTask = Task { @MainActor [weak self] in
            await ChatCheckAgainHold.wait(minimum: minimum, limit: limit, poll: poll, until: isAnswered)
            guard let self, !Task.isCancelled, self.checkAgain?.id == hold.id else { return }
            withAnimation(ChatCheckAgainHold.animation) {
                self.checkAgain = nil
            }
            self.checkAgainTask = nil
        }
    }

    func cancelCheckAgain() {
        checkAgainTask?.cancel()
        checkAgainTask = nil
        checkAgain = nil
    }

    func cancelStageExit() {
        stageExitTask?.cancel()
        stageExitTask = nil
    }

    func watchStageExit(
        isOnStage: @escaping () -> Bool,
        onLeave: @escaping @MainActor () -> Void
    ) {
        stageExitTask?.cancel()
        stageExitTask = ChatStageExit.watch(isOnStage: isOnStage) { [weak self] in
            guard let self else { return }
            self.handleStageLeft(onLeave: onLeave)
        }
    }

    func handleStageLeft(onLeave: @MainActor () -> Void) {
        isHoldingTopJump = false
        cancelSwitchTask()
        cancelPendingSettingsWatcher()
        answerSwitch(false)
        cancelCheckAgain()
        stageExitTask = nil
        onLeave()
    }
}
