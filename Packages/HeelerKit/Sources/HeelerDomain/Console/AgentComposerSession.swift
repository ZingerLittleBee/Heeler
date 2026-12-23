import Foundation
import Observation
import HeelerCore
import HeelerChatCore

/// One Agent's Composer, the staging its picks and drops upload through, and
/// the keys queue Chat presses its program's keys in.
///
/// The Console owns one per Agent, above every view that shows it: a rebuilt
/// detail, a retained terminal's release or eviction, a reconnect, Changes
/// pushed over the detail and Chat in the terminal's place all leave an
/// upload alone. The last detail leaving the Agent cancels it; suspension
/// interrupts it, for Retry once the app is back.
@MainActor
package final class AgentComposerSession {
    package enum DraftKind: Sendable {
        case message
        case sideQuestion
    }

    package let composer: AgentComposerStore
    /// Holds the Composer strongly; the Composer holds it weakly.
    package let staging: ComposerStagingStore
    package let sideQuestion: AgentComposerStore
    package let sideQuestionStaging: ComposerStagingStore
    /// The core this Composer's Agent runs on, which the details showing it keep to.
    package let corePin: TerminalCorePin
    /// Chat's confirmed status-line switches, which every Chat showing this
    /// Agent reads, and a rebuilt one keeps.
    package let settingOverrides = AgentSettingOverrides()
    package let swarmPanel = ChatSwarmPanelState()
    private var swarmPanelOwner: String?
    /// The keys Chat presses in this Agent's program, one queue for every
    /// Chat and window, so work queued there holds a send from any of them.
    package let agentKeys: ChatAgentKeysStore
    /// The details showing this Agent, one key per window.
    private var presence: Set<UUID> = []
    private var leaveTask: Task<Void, Never>?
    private var leaveGeneration: UInt64 = 0

    /// - Parameter sendAgentKeys: Presses keys in the Agent's program
    ///   (`ConsoleStore.sendAgentKeys`); by default nothing is reached.
    package init(
        composer: AgentComposerStore,
        stageImage: @escaping ImageStager,
        stageFile: @escaping FileStager,
        corePin: TerminalCorePin = TerminalCorePin(),
        saysTransportFailures: Bool = false,
        filePreparer: any FilePreparing = FilePreparer(),
        sendAgentKeys: @escaping @MainActor ([String]) async throws -> Void = { _ in throw TransportError.cancelled }
    ) {
        self.composer = composer
        self.corePin = corePin
        agentKeys = ChatAgentKeysStore(send: sendAgentKeys)
        staging = ComposerStagingStore(
            filePreparer: filePreparer, stageImage: stageImage, stageFile: stageFile, composer: composer,
            saysTransportFailures: saysTransportFailures)
        composer.bindStaging(staging)
        sideQuestion = AgentComposerStore(target: "") { _ in throw TransportError.cancelled }
        sideQuestionStaging = ComposerStagingStore(
            filePreparer: filePreparer, stageImage: stageImage, stageFile: stageFile, composer: sideQuestion,
            saysTransportFailures: saysTransportFailures)
        sideQuestion.bindStaging(sideQuestionStaging)
    }

    package func composer(for kind: DraftKind) -> AgentComposerStore {
        switch kind {
        case .message: composer
        case .sideQuestion: sideQuestion
        }
    }

    package func staging(for kind: DraftKind) -> ComposerStagingStore {
        switch kind {
        case .message: staging
        case .sideQuestion: sideQuestionStaging
        }
    }

    package func claimSwarmPanel(for swarmID: String?) {
        guard let swarmID, swarmID != swarmPanelOwner else { return }
        if swarmPanelOwner != nil { swarmPanel.reset() }
        swarmPanelOwner = swarmID
    }

    package var hasUnsentDraft: Bool {
        composer.hasUnsentDraft || sideQuestion.hasUnsentDraft
    }

    /// Why a Composer send waits, from Chat or the terminal page in any
    /// window: Stop's follow-through types into the Agent's input meanwhile
    /// (Antigravity CLI's `/tasks`), where the send's paste would land
    /// between its keys. Nil when nothing holds it. Once the follow-through
    /// ends, the hold's notice says to send again. Called before any await,
    /// so a follow-through that starts later finds the send typing and stops.
    package func heldSend() -> ComposerRefusal? {
        agentKeys.holdSend(
            saying: AgyBackgroundTaskStop.sendHold, then: AgyBackgroundTaskStop.sendHoldEnded, in: composer)
    }

    /// The terminal page's Send. `attach` is that window's Attach, which a
    /// herdr-core Send types into, since another window can show the same
    /// Agent's Composer.
    package func terminalSendPolicy(
        attach: AgentAttachStore?, kind: String? = nil,
        readScreen: (@MainActor () async throws -> ANSIScreen)? = nil
    ) -> ComposerDeliveryPolicy {
        var policy = ComposerDeliveryPolicy.terminal
        policy.coreAttach = attach
        let settings = settingOverrides
        let isClaude = kind == nil || kind == "claude"
        let program = isClaude ? ChatProgram.claude : kind.flatMap(ChatProgram.init(rawValue:))
        if let program, SideNote.isDrawn(by: program), let readScreen {
            policy.typesAsKey = { text in
                guard text.count == 1, let screen = try? await readScreen() else { return false }
                return SideNote.read(screen, program: program)?.choice(typed: text) != nil
            }
        }
        policy.preflight = { [weak self] text in
            if settings.switchingSetting != nil {
                return .inputNotReady(
                    isClaude
                        ? String(localized: "Claude Code is reading or changing a setting. Try again in a moment.")
                        : String(
                            localized: "The Agent is reading or changing a setting. Try again in a moment.",
                            comment: "Terminal input refusal while an Agent reads or changes a setting."))
            }
            if let held = self?.heldSend() { return held }
            guard program == .agy, let readScreen, let screen = try? await readScreen(),
                let survey = AgyScreen(screen).feedbackSurvey, survey.choice(typed: text) == nil
            else { return nil }
            return .inputNotReady(AgyInputBoxDetector.surveyHold)
        }
        return policy
    }

    /// Routes clipboard media to file staging (when a video is present) or
    /// image staging, so copied videos never degrade into their poster frame.
    package func pasteClipboard(_ attachment: ClipboardAttachment, into kind: DraftKind = .message) {
        let composer = composer(for: kind)
        switch attachment {
        case .file(let selection):
            if staging(for: kind).begin(.fileSelection(selection)) == nil {
                composer.enqueueFile(selection)
            }
        case .image(let selection):
            composer.enqueueImages([selection])
        }
    }

    /// Enqueues photos and videos picked from the Photos library in selection
    /// order: photos and videos both appear as Composer pills above the input,
    /// with photos staging through `ImagePreparer` and videos through `FilePreparer`.
    package func enqueuePickedMedia(_ items: [PickedMedia], into kind: DraftKind = .message) {
        guard !items.isEmpty else { return }
        let composer = composer(for: kind)
        for item in items {
            switch item {
            case .image(let selection):
                composer.enqueueImages([selection])
            case .file(let selection):
                composer.enqueueFile(selection)
            }
        }
    }

    package func detailDidAppear(_ key: UUID) {
        presence.insert(key)
    }

    /// The last detail to leave cancels the staging; returns that leave.
    @discardableResult
    package func detailDidDisappear(_ key: UUID) -> Task<Void, Never>? {
        guard presence.remove(key) != nil, presence.isEmpty else { return nil }
        return leaveStaging()
    }

    /// Cancels the upload and the drops still queued, then lets drops start
    /// again once the staging has settled. Leaves run in order, and only the
    /// latest lets drops start, so one still ahead of it cannot. Voice Input
    /// is dropped too: its text would land in a draft nobody is looking at.
    @discardableResult
    package func leaveStaging() -> Task<Void, Never> {
        for draft in [composer, sideQuestion] {
            draft.voice.cancel()
            draft.abandonDroppedImagesForTeardown()
        }
        leaveGeneration &+= 1
        let generation = leaveGeneration
        let previous = leaveTask
        let task = Task { @MainActor [weak self, composer, staging, sideQuestion, sideQuestionStaging] in
            await previous?.value
            await staging.leave()
            await sideQuestionStaging.leave()
            guard self?.leaveGeneration == generation else { return }
            composer.resumeDroppedImages()
            sideQuestion.resumeDroppedImages()
        }
        leaveTask = task
        return task
    }

    /// The app is suspending: an upload in flight stops as interrupted and
    /// keeps what Retry needs. Only once the grace period has run out: an
    /// upload is exactly the work worth finishing while the app is briefly
    /// out of sight.
    package func didSuspend() {
        composer.suspendPrefetches()
        sideQuestion.suspendPrefetches()
        staging.didEnterBackground()
        sideQuestionStaging.didEnterBackground()
    }
}

/// The mode, model and effort a status-line switch confirmed, each over the
/// transcript's value for it when it was made: once the transcript records
/// another, the transcript's stands again.
@MainActor
@Observable
package final class AgentSettingOverrides {
    package enum Setting: Int { case permissionMode, model, effort }

    private var values: [String?] = [nil, nil, nil]
    private var recorded: [Setting: [String?]] = [:]
    /// A switch's paste or key got no answer, so it may still reach the
    /// Agent's input; the next input waits until the Host answers a read.
    package var lastSwitchHasNoAnswer = false
    /// Shared by all Chat windows while a menu reads or changes the terminal.
    package var switchingSetting: Setting?
    package var isSwitchingConversation = false
    package var pendingModel: String?
    package var pendingEffort: String?
    package var inFlightModel: String?
    package var inFlightEffort: String?

    package var hasPendingModelOrEffort: Bool {
        pendingModel != nil || pendingEffort != nil
    }

    package var targetModel: String? {
        pendingModel ?? inFlightModel
    }

    package var targetEffort: String? {
        pendingEffort ?? inFlightEffort
    }

    package func clearPendingModelAndEffort() {
        pendingModel = nil
        pendingEffort = nil
    }

    package private(set) var permissionLaunch: ClaudePermissionMode.Launch?
    private var livePermissionMode: String?
    private var bypassMissingFromCycle: ClaudePermissionMode.ProcessIdentity?

    package var allowsBypassPermissions: Bool {
        if livePermissionMode == "bypassPermissions" { return true }
        guard let permissionLaunch, permissionLaunch.process != bypassMissingFromCycle else { return false }
        return permissionLaunch.optsIntoBypass
    }

    package func refreshPermissionLaunch(_ launch: ClaudePermissionMode.Launch?, liveMode: String?) {
        if let launch, let previous = permissionLaunch, launch.process != previous.process {
            bypassMissingFromCycle = nil
        }
        permissionLaunch = launch
        livePermissionMode = liveMode
    }

    package func bypassWasMissingFromCycle() {
        bypassMissingFromCycle = permissionLaunch?.process
        livePermissionMode = nil
    }

    package func value(_ setting: Setting, over now: [String?]) -> String? {
        guard let snapshot = recorded[setting], snapshot.count == now.count else { return nil }
        switch setting {
        case .permissionMode:
            return snapshot.first == now.first ? values[setting.rawValue] : nil
        case .model, .effort:
            return Array(snapshot.dropFirst()) == Array(now.dropFirst()) ? values[setting.rawValue] : nil
        }
    }

    package func set(_ setting: Setting, _ value: String?, over now: [String?]) {
        values[setting.rawValue] = value
        recorded[setting] = now
    }

    package init() {}
}
