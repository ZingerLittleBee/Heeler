import Foundation
import Observation
import os
import HeelerExtensionCore
import HeelerCore
import HeelerChatCore
import HeelerTransport

/// Local draft operations shared by the plain-text Composer, Snippet and Skill
/// insertion, file path insertion, and staged image attachments.
@MainActor
package protocol ComposerDraftOperations: AnyObject {
    func replaceDraft(with text: String)
    func insertIntoDraft(_ text: String)
    /// Inserts a staged Host path as a word of its own (ADR 0006).
    func insertPathIntoDraft(_ path: String)
    /// True when staged images are held as visual Composer attachments
    /// instead of raw path insertions into `draft`.
    var retainsImageAttachments: Bool { get }
    func imageStagingDidBegin(operationID: UInt64)
    func imageStagingDidBegin(operationID: UInt64, kind: ComposerImageAttachment.MediaKind)
    func imageStagingDidPrepare(
        operationID: UInt64,
        preview: ComposerImageAttachment.Preview,
        progress: AttachmentStageProgress)
    func imageStagingDidUpdatePreview(
        operationID: UInt64,
        fileURL: URL,
        preview: ComposerImageAttachment.Preview)
    func imageStagingDidProgress(operationID: UInt64, progress: AttachmentStageProgress)
    func imageStagingDidComplete(
        operationID: UInt64,
        path: String,
        preview: ComposerImageAttachment.Preview?)
    func imageStagingDidFail(
        operationID: UInt64,
        failure: ComposerStagingStore.Failure,
        preview: ComposerImageAttachment.Preview?)
    func imageStagingDidCancel(operationID: UInt64)
    func imageStagingDidDismiss(operationID: UInt64)
    func stagingDidSettle()
}

extension ComposerDraftOperations {
    package var retainsImageAttachments: Bool { false }
    package func imageStagingDidBegin(operationID: UInt64) {}
    package func imageStagingDidBegin(operationID: UInt64, kind: ComposerImageAttachment.MediaKind) {
        imageStagingDidBegin(operationID: operationID)
    }
    package func imageStagingDidPrepare(
        operationID: UInt64,
        preview: ComposerImageAttachment.Preview,
        progress: AttachmentStageProgress
    ) {}
    package func imageStagingDidUpdatePreview(
        operationID: UInt64,
        fileURL: URL,
        preview: ComposerImageAttachment.Preview
    ) {}
    package func imageStagingDidProgress(operationID: UInt64, progress: AttachmentStageProgress) {}
    package func imageStagingDidComplete(
        operationID: UInt64,
        path: String,
        preview: ComposerImageAttachment.Preview?
    ) {}
    package func imageStagingDidFail(
        operationID: UInt64,
        failure: ComposerStagingStore.Failure,
        preview: ComposerImageAttachment.Preview?
    ) {}
    package func imageStagingDidCancel(operationID: UInt64) {}
    package func imageStagingDidDismiss(operationID: UInt64) {}
    package func stagingDidSettle() {}
}

/// Owns Agent detail's local draft and delivery state. Draft edits do not
/// touch Transport. Send delivers through one `agent.prompt` RPC, except
/// when Agent Status is Blocked: then the terminal's policy inserts into the
/// live Attach PTY without Enter, and Chat's refuses.
///
/// Both surfaces share the one draft; each message remembers which surface
/// sent it.
@MainActor
@Observable
package final class AgentComposerStore: ComposerDraftOperations {
    package struct Message: Identifiable, Equatable {
        package let id: UUID
        package let text: String
        package let route: ComposerRoute
        package let stagedImagePaths: [String]
        package var isCommandMode: Bool = false
        package var isSideQuestion: Bool = false
        fileprivate var droidSessionID: String? = nil
        fileprivate var shownOwnerAtSend: String? = nil
        fileprivate var member: String? = nil
        fileprivate let draftText: String
        fileprivate var stagedImages: [ComposerImageAttachment]
        fileprivate(set) var agentWasWorkingAtSend: Bool
        fileprivate var statusRevisionAtSend: UInt64
        fileprivate var observedWorkingAfterSend: Bool
        /// Attach-inserted Blocked drafts are acked by the PTY write. They
        /// do not claim Working/Done from later status pushes.
        fileprivate var tracksAgentProgress: Bool
        package fileprivate(set) var state: DeliveryState
    }

    package enum DeliveryState: Equatable {
        case sending
        case delivered(AgentProgress)
        case failed(String)
        /// `agent.prompt` succeeded but the text stayed in the Agent's input
        /// box. Never resent: the user decides in the terminal.
        case undelivered
        /// A herdr-core step got no answer, so the paste or its submit may
        /// still reach the program. Retry refuses it: the user decides what the
        /// terminal shows.
        case outcomeUnknown
    }

    package enum AgentProgress: Equatable {
        case acknowledged
        case working
        case done
    }

    /// How Send finished. `.deliveredViaAttach` is the view's cue to present
    /// the tools keyboard so the user can Enter or Esc themselves.
    package enum SendResult: Equatable {
        case ignored
        case deliveredViaPrompt
        case deliveredViaAttach
        case pressedKey
        /// A checked Send pasted and pressed the submit key after its checks.
        case submittedViaAttach
        case failed
        /// The policy declined the draft, which is back in the Composer.
        case refused(ComposerRefusal)
        /// A checked step got no answer. The message stays as it is.
        case outcomeUnknown
    }

    package enum Recipient: Equatable, Sendable {
        case agent(SendToTarget)
        case member(String)

        package var member: String? {
            if case .member(let name) = self { return name }
            return nil
        }

        package var agent: SendToTarget? {
            if case .agent(let target) = self { return target }
            return nil
        }
    }

    package struct ChatSend: Equatable, Sendable {
        package let id: UUID
        package let member: String?
    }

    package private(set) var messages: [Message] = []
    package private(set) var lastChatSend: ChatSend?
    package private(set) var isCheckingSendToAgent = false
    package var recipient: Recipient? {
        didSet {
            if recipient != oldValue, recipient != nil {
                uneditedReply = nil
                interruptedSendTo = nil
            }
        }
    }
    package private(set) var mentions: [ComposerMention] = []
    package private(set) var draft = "" {
        didSet {
            if draft != oldValue {
                if uneditedReply?.expectedDraft != draft {
                    uneditedReply = nil
                }
                notice = nil
                keepUnsentDrafts()
            }
        }
    }
    /// Staged and uploading images attached above the text input.
    package private(set) var isCommandMode: Bool = false
    @ObservationIgnored private var savedChatDraft: (text: String, selection: NSRange)?
    @ObservationIgnored private var savedCommandDraft: (text: String, selection: NSRange)?
    package private(set) var imageAttachments: [ComposerImageAttachment] = []
    private struct StoredDraft {
        var text: String
        var selection: NSRange
        var attachments: [ComposerImageAttachment]
        var recipient: Recipient? = nil
    }

    private struct UneditedReply {
        var replies: [String]
        var baseText: String
        var baseSelection: NSRange
        var expectedDraft: String
        var expectedAttachmentIDs: [UUID]
        var stashedDraft: StoredDraft? = nil
    }

    private struct InterruptedSendTo {
        var sentText: String
        var draftOwner: String?
    }

    @ObservationIgnored private var uneditedReply: UneditedReply?
    @ObservationIgnored private var interruptedSendTo: InterruptedSendTo?

    @ObservationIgnored private var stashedDraft: StoredDraft? {
        didSet { keepUnsentDrafts() }
    }
    private var prefilledText: String?
    package private(set) var inputFocusRequests = 0
    @ObservationIgnored private var isSendingOverStash = false
    @ObservationIgnored private var sendHeldUntil: ContinuousClock.Instant?
    private static let sendHoldAfterRestore: Duration = .milliseconds(500)

    @ObservationIgnored private var parkedDrafts: [String: StoredDraft] = [:] {
        didSet { keepUnsentDrafts() }
    }
    private var draftOwner: String? {
        didSet { keepUnsentDrafts() }
    }
    @ObservationIgnored private var unsent: UnsentText?
    private var draftForeground: String?
    private var tracksDraftSession = false

    package func draftMatches(_ foreground: String?) -> Bool {
        foreground != nil && foreground == draftOwner && foreground == draftForeground
    }

    /// Keep terminal input and staged files with the conversation that
    /// owned the Composer when they were picked. Let active upload callbacks
    /// settle on that draft before parking it.
    private var draftProgram: ChatProgram = .droid

    package func bindChatDraft(to session: String?, program: ChatProgram? = nil) {
        if let program { draftProgram = program }
        tracksDraftSession = true
        draftForeground = session
        guard let session, session != draftOwner else { return }
        if let old = draftOwner {
            guard !hasPendingAttachments else { return }
            if isCommandMode { setCommandMode(false) }
            leavePrefill()
            let movedReply = takeUneditedReply()
            let parkedText = movedReply?.baseText ?? draft
            let parkedSelection = movedReply?.baseSelection ?? draftSelection
            if !parkedText.isEmpty || !imageAttachments.isEmpty {
                parkedDrafts[old] = .init(text: parkedText, selection: parkedSelection, attachments: imageAttachments)
            }
            let kept = parkedDrafts.removeValue(forKey: session)
            replaceDraft(with: kept?.text ?? "")
            if let kept { draftSelection = kept.selection }
            imageAttachments = kept?.attachments ?? []
            if let movedReply {
                reapplyMovedReply(movedReply)
            }
        } else {
            guard !isEditorComposing || parkedDrafts[session] == nil else { return }
            if let kept = parkedDrafts.removeValue(forKey: session) {
                if !isCommandMode, stashedDraft == nil, recipient?.agent != nil,
                    !draft.isEmpty || !imageAttachments.isEmpty
                {
                    stashedDraft = kept
                } else {
                    let movedReply = takeUneditedReply()
                    if let movedReply {
                        replaceDraft(with: movedReply.baseText)
                        draftSelection = movedReply.baseSelection
                    }
                    if let interrupted = interruptedSendTo {
                        restoreParkedDraftKeepingSentPrefix(kept, sentText: interrupted.sentText)
                        if let movedReply {
                            reapplyMovedReply(movedReply, stashedDraft: movedReply.stashedDraft ?? kept)
                        }
                    } else {
                        restoreParkedDraft(kept)
                        if let movedReply {
                            reapplyMovedReply(movedReply)
                        }
                    }
                }
            }
            if interruptedSendTo?.draftOwner == nil {
                interruptedSendTo?.draftOwner = session
            }
        }
        draftOwner = session
    }

    private func takeUneditedReply() -> UneditedReply? {
        guard !isCommandMode, stashedDraft == nil, recipient == nil,
            let reply = uneditedReply,
            reply.expectedDraft == draft,
            reply.expectedAttachmentIDs == imageAttachments.map(\.id)
        else {
            uneditedReply = nil
            return nil
        }
        uneditedReply = nil
        return reply
    }

    private func reapplyMovedReply(_ movedReply: UneditedReply, stashedDraft: StoredDraft? = nil) {
        let baseText = draft
        let baseSelection = draftSelection
        for reply in movedReply.replies {
            recoverUnsentAnswer(reply)
        }
        uneditedReply = UneditedReply(
            replies: movedReply.replies,
            baseText: baseText,
            baseSelection: baseSelection,
            expectedDraft: draft,
            expectedAttachmentIDs: imageAttachments.map(\.id),
            stashedDraft: stashedDraft)
    }

    private func restoreParkedDraftKeepingSentPrefix(_ kept: StoredDraft, sentText: String) {
        if stashedDraft != nil {
            restoreParkedDraft(kept)
            return
        }
        if isCommandMode {
            let existing = savedChatDraft?.text ?? ""
            if let merged = Self.mergingParkedDraft(kept.text, afterSentPrefix: sentText, in: existing) {
                savedChatDraft = (merged, NSRange(location: (merged as NSString).length, length: 0))
                imageAttachments = kept.attachments + imageAttachments
            } else {
                restoreParkedDraft(kept)
            }
            return
        }
        if let merged = Self.mergingParkedDraft(kept.text, afterSentPrefix: sentText, in: draft) {
            replaceDraft(with: merged)
            imageAttachments = kept.attachments + imageAttachments
        } else {
            restoreParkedDraft(kept)
        }
    }

    private static func mergingParkedDraft(
        _ parkedText: String, afterSentPrefix sentText: String, in current: String
    ) -> String? {
        guard !sentText.isEmpty, current.hasPrefix(sentText) else { return nil }
        if parkedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return current
        }
        let tail = String(current.dropFirst(sentText.count).drop(while: \.isWhitespace))
        let afterSent = tail.isEmpty ? parkedText : UnsentText.mergingRecoveredAnswer(tail, into: parkedText)
        return UnsentText.mergingRecoveredAnswer(afterSent, into: sentText)
    }

    private func restoreParkedDraft(_ kept: StoredDraft) {
        if var stashed = stashedDraft {
            if stashed.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                stashed.text = kept.text
                stashed.selection = kept.selection
            } else {
                let merged = UnsentText.mergingRecoveredAnswer(stashed.text, into: kept.text)
                stashed.text = merged
                stashed.selection = NSRange(location: (merged as NSString).length, length: 0)
            }
            stashed.attachments = kept.attachments + stashed.attachments
            stashedDraft = stashed
            return
        }
        if isCommandMode {
            let existing = savedChatDraft?.text ?? ""
            if existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                savedChatDraft = (kept.text, kept.selection)
            } else {
                let merged = UnsentText.mergingRecoveredAnswer(existing, into: kept.text)
                savedChatDraft = (merged, NSRange(location: (merged as NSString).length, length: 0))
            }
            imageAttachments = kept.attachments + imageAttachments
            return
        }
        if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            replaceDraft(with: kept.text)
            draftSelection = kept.selection
        } else {
            replaceDraft(with: UnsentText.mergingRecoveredAnswer(draft, into: kept.text))
        }
        imageAttachments = kept.attachments + imageAttachments
    }

    /// A rejected proposal opens Droid's Spec composer. Its reply uses the
    /// same checked delivery path without taking text or files from Chat.
    package func sendDroidRevision(_ revision: BlockedCardStore.DroidRevision, policy: ComposerDeliveryPolicy,
                           readScreen: @escaping @MainActor () async throws -> ANSIScreen) async -> Bool {
        guard !revision.isSending, !revision.outcomeUnknown, draftMatches(revision.session),
              !revision.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        revision.isSending = true
        defer { revision.isSending = false }
        let sender = AgentComposerStore(target: target, initialStatus: agentStatus, checkedSend: checkedSend, prompt: prompt)
        sender.bindChatDraft(to: revision.session, program: draftProgram)
        sender.replaceDraft(with: revision.text)
        var delivery = policy
        delivery.requiresSpec = true
        if delivery.droidScreen == nil {
            delivery.droidScreen = readScreen
        }
        delivery.prependingPreflight { _ in
            guard self.draftMatches(revision.session) else {
                return .inputNotReady(String(localized: "Open this proposal’s empty message field in the terminal."))
            }
            return nil
        }
        switch await sender.send(policy: delivery) {
        case .deliveredViaPrompt, .deliveredViaAttach, .submittedViaAttach, .pressedKey: return true
        case .outcomeUnknown, .failed:
            revision.outcomeUnknown = true
            revision.notice = String(localized: "Check the terminal to see whether your feedback arrived.")
        default:
            revision.notice = String(localized: "Check the proposal’s message field in the terminal before sending feedback.")
        }
        return false
    }

    private func draftRefusal(owner: String?, policy: ComposerDeliveryPolicy) -> SendResult? {
        guard tracksDraftSession, policy.route == .chat, !policy.sendsAnyway,
            owner == nil || owner != draftForeground
        else { return nil }
        return .refused(.unconfirmedInputBox(draftProgram.draftOwnerGuidance))
    }

    /// Recovery keeps the draft editable, but never queues it for delivery.
    package var isConnectionAvailable = true
    /// The Agent detail presentations showing their terminal's last frame
    /// while a foreground return rebuilds it (#446), one token each: a
    /// message written against that picture waits, like one written while
    /// the Host reconnects. Each presentation holds and lets go of its own.
    private var staleTerminalHolds: Set<UUID> = []
    package var isHeldForStaleTerminal: Bool { !staleTerminalHolds.isEmpty }

    package func holdForStaleTerminal(_ token: UUID, _ isHeld: Bool) {
        if isHeld {
            staleTerminalHolds.insert(token)
        } else if staleTerminalHolds.contains(token) {
            staleTerminalHolds.remove(token)
        }
    }

    /// Whether a message, or a Stop, may leave now.
    package var acceptsDelivery: Bool { isConnectionAvailable && !isHeldForStaleTerminal }
    package var isConnectionRecovering = false
    /// tmux offers Stop while the Agent is Blocked as well as Working.
    package var offersStopWhileBlocked = false
    /// Why the last Send or Retry was refused. Changing the draft ends it,
    /// as does the next Send that goes; a transient refusal also ends when
    /// Agent Status changes, since the Agent it described has moved on.
    package private(set) var notice: ComposerNotice?
    /// UTF-16 caret/selection, matching the Composer text view.
    package private(set) var draftSelection = NSRange(location: 0, length: 0) {
        didSet {
            if draftSelection != oldValue { keepUnsentDrafts() }
        }
    }
    /// Stop's wait, per Agent like the draft: the other surface, a rebuilt
    /// one or a reconnect finds an Esc still waiting on the Agent.
    package let stop: AgentComposerStopStore
    /// Voice Input for this draft (ADR 0036). Send waits while it records
    /// or transcribes, so the text always has a draft to land in.
    package let voice: ComposerVoiceInput
    @ObservationIgnored private var voiceSend: (@MainActor () async -> Void)?
    /// Bumped when On Device's Stop has landed its text; the view puts the
    /// caret in the input.
    package private(set) var voiceFocusRequests = 0

    private let target: String
    package private(set) var agentStatus: AgentStatus
    package private(set) var isWorkingInBackgroundOnly = false
    private var statusRevision: UInt64 = 0
    private let statusUpdates: AsyncStream<ConsoleStore.AgentStatusUpdate>?
    private let prompt: @Sendable (AgentPromptParams) async throws -> Agent
    /// How this Host's projection delivers instead of `prompt`, when it checks
    /// Send itself (ADR 0035).
    @ObservationIgnored private let checkedSend: (any CheckedComposerSend)?
    @ObservationIgnored private var hasOpened = false
    @ObservationIgnored private var statusTask: Task<Void, Never>?
    /// The detail screen's live Attach writer. Weak: Composer outlives any
    /// one Attach pipeline (reconnect replacement), and a dead writer must
    /// fail the Blocked path rather than retain a stale session.
    @ObservationIgnored private weak var attachInput: TerminalInputController?
    /// ADR 0006 picker path. Weak through the bind so staging can keep the
    /// Composer as its draft owner without a retain cycle.
    @ObservationIgnored private weak var staging: ComposerStagingStore?
    /// Queued image selections waiting for `ComposerStagingStore.begin(_:)`.
    @ObservationIgnored private var queuedImageSelections: [UUID: any ImageSelection] = [:]
    /// Queued video file selections represented as pills in `imageAttachments`.
    @ObservationIgnored private var queuedVideoSelections: [UUID: any FileSelection] = [:]
    /// Queued non-video file selections waiting for `ComposerStagingStore.begin(_:)`.
    private var queuedFileSelections: [any FileSelection] = []
    /// Maps active `ComposerStagingStore` operation ids to attachment ids.
    @ObservationIgnored private var activeImageOperations: [UInt64: UUID] = [:]
    @ObservationIgnored private var prefetchWork: [UUID: Task<ComposerStagingStore.PreparedPayload, any Error>] = [:]
    @ObservationIgnored private var prefetchWatchers: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var prefetchedPayloads: [UUID: Result<ComposerStagingStore.PreparedPayload, any Error>] = [:]
    @ObservationIgnored private var claimedPrefetchIDs: Set<UUID> = []
    @ObservationIgnored private let retainedPrefetchURLs = OSAllocatedUnfairLock(initialState: Set<URL>())
    private static let maximumPrefetchCount = 1
    /// Identifies the queued attachment currently entering `staging.begin(_:)`.
    @ObservationIgnored private var startingQueuedAttachmentID: UUID?
    /// Set by ``abandonDroppedImagesForTeardown()`` so leave/cancel events
    /// cannot start the next queued upload.
    @ObservationIgnored private var isTearingDownImages = false
    /// Tracks local `PreparedImage` files owned by this store so `deinit`
    /// removes any uncollected temporary copies safely across isolation.
    @ObservationIgnored private let retainedPreviewURLs = OSAllocatedUnfairLock(initialState: Set<URL>())
    /// Tracks temporary inbox directories for queued file selections so `deinit`
    /// removes unstarted drop copies safely across isolation.
    @ObservationIgnored private let retainedInboxURLs = OSAllocatedUnfairLock(initialState: Set<URL>())
    /// The editor holds marked text. Writing the draft then would destroy
    /// it, so Voice Input's text waits until the composition ends.
    @ObservationIgnored private var isEditorComposing = false
    @ObservationIgnored private var deferredDraftBindTask: Task<Void, Never>?

    package init(
        target: String,
        initialStatus: AgentStatus = .idle,
        statusUpdates: AsyncStream<ConsoleStore.AgentStatusUpdate>? = nil,
        stop: AgentComposerStopStore = AgentComposerStopStore(),
        checkedSend: (any CheckedComposerSend)? = nil,
        voice: ComposerVoiceInput = ComposerVoiceInput(),
        unsent: UnsentText? = nil,
        prompt: @escaping @Sendable (AgentPromptParams) async throws -> Agent
    ) {
        self.target = target
        agentStatus = initialStatus
        self.statusUpdates = statusUpdates
        self.stop = stop
        self.checkedSend = checkedSend
        self.voice = voice
        self.prompt = prompt
        voice.onTranscript = { [weak self] in self?.insertVoiceTextIfReady() }
        restoreUnsentDrafts(from: unsent)
        self.unsent = unsent
    }

    private func restoreUnsentDrafts(from unsent: UnsentText?) {
        guard let unsent else { return }
        for (owner, kept) in unsent.drafts() {
            let end = NSRange(location: (kept.text as NSString).length, length: 0)
            let selection = Self.clamped(kept.selection ?? end, to: kept.text)
            for mention in kept.mentions ?? [] { remember(mention) }
            if let owner {
                parkedDrafts[owner] = .init(text: kept.text, selection: selection, attachments: [])
            } else {
                draft = kept.text
                draftSelection = selection
            }
        }
    }

    private func keepUnsentDrafts() {
        guard let unsent else { return }
        var drafts: [String?: UnsentTextStore.Kept] = [:]
        for (owner, parked) in parkedDrafts {
            drafts[owner] = kept(parked.text, selection: parked.selection)
        }
        if let stashedDraft {
            drafts[draftOwner] = kept(stashedDraft.text, selection: stashedDraft.selection)
            if prefilledText == nil, draftOwner != nil {
                let active = isCommandMode
                    ? (savedChatDraft ?? (text: "", selection: NSRange(location: 0, length: 0)))
                    : (text: draft, selection: draftSelection)
                if !active.text.isEmpty {
                    drafts[nil] = kept(active.text, selection: active.selection)
                }
            }
        } else if isCommandMode {
            let chat = savedChatDraft ?? (text: "", selection: NSRange(location: 0, length: 0))
            drafts[draftOwner] = kept(chat.text, selection: chat.selection)
        } else {
            drafts[draftOwner] = kept(draft, selection: draftSelection)
        }
        unsent.keepDrafts(drafts)
    }

    private func kept(_ text: String, selection: NSRange) -> UnsentTextStore.Kept {
        let present = mentions.present(in: text)
        return .init(text: text, selection: selection, mentions: present.isEmpty ? nil : present)
    }

    /// The shell-readiness wait in `HeelerSSHTransport.startAgentAwaitingShell`
    /// ends once herdr accepts `agent.start`, and since 0.8.0 herdr accepts it
    /// while the agent is still booting (`launch_pending`), so the first
    /// `agent.prompt` can race the launch; the composer waits that out with
    /// the same pace and budget.
    private static let defaultAgentNotReadyRetryDelay: Duration = .milliseconds(500)
    private static let defaultAgentNotReadyRetryBudget: Duration = .seconds(10)

    deinit {
        statusTask?.cancel()
        deferredDraftBindTask?.cancel()
        for watcher in prefetchWatchers.values {
            watcher.cancel()
        }
        for work in prefetchWork.values {
            Self.cancelAndCleanupPrefetch(work)
        }
        let urls = retainedPreviewURLs.withLock { urls -> Set<URL> in
            let copy = urls
            urls.removeAll()
            return copy
        }
        let inboxURLs = retainedInboxURLs.withLock { urls -> Set<URL> in
            let copy = urls
            urls.removeAll()
            return copy
        }
        let prefetchURLs = retainedPrefetchURLs.withLock { urls -> Set<URL> in
            let copy = urls
            urls.removeAll()
            return copy
        }
        for url in urls.union(inboxURLs).union(prefetchURLs) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    package var retainsImageAttachments: Bool { true }

    package var readyImagePaths: [String] {
        imageAttachments.compactMap(\.phase.readyPath)
    }

    package var hasPendingImages: Bool {
        imageAttachments.contains(where: \.phase.isPending)
    }

    package var hasPendingAttachments: Bool {
        hasPendingImages || staging?.activeBusyMedium != nil || !queuedFileSelections.isEmpty
    }

    package var hasUnsentDraft: Bool {
        !draft.isEmpty
            || !(savedChatDraft?.text.isEmpty ?? true)
            || !(savedCommandDraft?.text.isEmpty ?? true)
            || stashedDraft != nil
            || !imageAttachments.isEmpty
            || !parkedDrafts.isEmpty
            || !queuedImageSelections.isEmpty
            || !queuedVideoSelections.isEmpty
            || !queuedFileSelections.isEmpty
            || staging?.activeBusyMedium != nil
            || !activeImageOperations.isEmpty
            || voice.blocksSend
            || messages.contains(where: { $0.state == .sending })
    }

    /// The text Send delivers: typed prose plus any ready staged image paths.
    package var composedDraft: String {
        if isCommandMode { return draft }
        return Self.composePrompt(draft: mentions.expanded(in: draft), imagePaths: readyImagePaths)
    }

    package static func composePrompt(draft: String, imagePaths: [String]) -> String {
        guard !imagePaths.isEmpty else { return draft }
        let joinedPaths = imagePaths.joined(separator: " ") + " "
        guard draft.contains(where: { !$0.isWhitespace }) else { return joinedPaths }
        if let last = draft.last, last.isWhitespace {
            return draft + joinedPaths
        }
        return "\(draft) \(joinedPaths)"
    }

    package var canSend: Bool {
        if isCommandMode {
            return acceptsDelivery
                && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return acceptsDelivery && isDraftReady
    }

    package var hasDraftContent: Bool {
        !readyImagePaths.isEmpty || draft.contains(where: { !$0.isWhitespace })
    }

    package var isDraftReady: Bool {
        hasDraftContent && !hasPendingAttachments && !voice.blocksSend
    }

    package struct TakenDraft {
        fileprivate let text: String
        fileprivate let attachments: [ComposerImageAttachment]
    }

    package func takeDraft() -> TakenDraft {
        let taken = TakenDraft(text: draft, attachments: imageAttachments)
        draft = ""
        draftSelection = NSRange(location: 0, length: 0)
        imageAttachments = []
        return taken
    }

    package func returnDraft(_ taken: TakenDraft) {
        prependToDraft(taken.text, attachments: taken.attachments)
    }

    package func discardDraft(_ taken: TakenDraft) {
        for attachment in taken.attachments {
            releaseLocalPreviewIfUnreferenced(attachment.preview)
        }
    }

    private func prependToDraft(_ text: String, attachments: [ComposerImageAttachment]) {
        if !attachments.isEmpty {
            imageAttachments.insert(contentsOf: attachments, at: 0)
        }
        guard !text.isEmpty else { return }
        draft = draft.isEmpty ? text : "\(text)\n\(draft)"
        draftSelection = NSRange(location: (draft as NSString).length, length: 0)
    }

    package var sendAccessibilityHint: String {
        if !isConnectionAvailable {
            return String(localized: "Waiting for the Host connection")
        }
        if isCommandMode {
            return String(localized: "Runs the shell command in the Agent's terminal")
        }
        if hasPendingImages {
            let hasPendingImage = imageAttachments.contains { $0.kind == .image && $0.phase.isPending }
            if !hasPendingImage, imageAttachments.contains(where: { $0.kind == .video && $0.phase.isPending }) {
                return String(localized: "Waiting for video…")
            }
            return String(localized: "Waiting for image…")
        }
        if hasPendingAttachments {
            if staging?.activeBusyMedium == .image {
                return String(localized: "Waiting for image…")
            }
            return String(localized: "Waiting for file…")
        }
        return voice.blocksSend
            ? String(localized: "Waiting for Voice Input…")
            : String(localized: "Delivers the complete draft to the Agent")
    }

    package func setCommandMode(_ enabled: Bool) {
        guard enabled != isCommandMode else { return }
        if enabled {
            guard agentStatus != .blocked else { return }
            if voice.phase != .idle {
                voice.cancel()
            }
            savedChatDraft = (draft, draftSelection)
            isCommandMode = true
            let restored = savedCommandDraft ?? (text: "", selection: NSRange(location: 0, length: 0))
            let clamped = Self.clamped(restored.selection, to: restored.text)
            if draft != restored.text { draft = restored.text }
            if draftSelection != clamped { draftSelection = clamped }
            if notice != nil { notice = nil }
        } else {
            savedCommandDraft = (draft, draftSelection)
            let restored = savedChatDraft ?? (text: "", selection: NSRange(location: 0, length: 0))
            savedChatDraft = nil
            isCommandMode = false
            let clamped = Self.clamped(restored.selection, to: restored.text)
            if draft != restored.text { draft = restored.text }
            if draftSelection != clamped { draftSelection = clamped }
            if notice != nil { notice = nil }
        }
    }

    package func toggleCommandMode() {
        setCommandMode(!isCommandMode)
    }

    private func finishCommandModeDelivery() {
        savedCommandDraft = nil
        guard isCommandMode else { return }
        let restored = savedChatDraft ?? (text: "", selection: NSRange(location: 0, length: 0))
        savedChatDraft = nil
        isCommandMode = false
        let clamped = Self.clamped(restored.selection, to: restored.text)
        if draft != restored.text { draft = restored.text }
        if draftSelection != clamped { draftSelection = clamped }
        if notice != nil { notice = nil }
    }

    package func replaceDraft(with text: String) {
        draft = text
        draftSelection = NSRange(location: (text as NSString).length, length: 0)
    }

    package var isPrefillUntouched: Bool {
        guard let prefilledText else { return false }
        return !isCommandMode && draft == prefilledText && imageAttachments.isEmpty
    }

    package var isSendHeld: Bool {
        guard let sendHeldUntil else { return false }
        return ContinuousClock.now < sendHeldUntil
    }

    package func prefill(_ text: String, member: String?) {
        guard !voice.blocksSend, !hasPendingAttachments else {
            notice = ComposerNotice(
                refusal: .inputNotReady(sendAccessibilityHint), route: .chat, conversation: nil, retried: nil)
            return
        }
        setCommandMode(false)
        if !isPrefillUntouched, !draft.isEmpty || !imageAttachments.isEmpty {
            if var stashed = stashedDraft {
                stashed.text = [stashed.text, draft].filter { !$0.isEmpty }.joined(separator: "\n")
                stashed.selection = NSRange(location: (stashed.text as NSString).length, length: 0)
                stashed.attachments += imageAttachments
                stashedDraft = stashed
            } else {
                stashedDraft = StoredDraft(
                    text: draft, selection: draftSelection, attachments: imageAttachments, recipient: recipient)
            }
            imageAttachments = []
        }
        recipient = member.map(Recipient.member)
        prefilledText = text
        replaceDraft(with: text)
        inputFocusRequests += 1
    }

    package func withdrawPrefill() {
        guard isPrefillUntouched, !isSendingOverStash else { return }
        draft = ""
        draftSelection = NSRange(location: 0, length: 0)
        settleRecipient()
    }

    private func resumePrefill(_ text: String?) {
        guard let text, !isCommandMode, draft == text else { return }
        prefilledText = text
    }

    package func address(_ member: String) {
        guard !isCommandMode, draft.isEmpty, stashedDraft == nil,
            recipient?.agent == nil, recipient?.member != member
        else { return }
        recipient = .member(member)
    }

    package func settleRecipient() {
        guard draft.isEmpty, imageAttachments.isEmpty, !isCommandMode, !voice.blocksSend, !isSendingOverStash
        else { return }
        prefilledText = nil
        if stashedDraft != nil {
            restoreStashedDraft()
        } else if recipient?.member != nil {
            recipient = nil
        }
    }

    package var agentRecipient: SendToTarget? {
        isCommandMode ? nil : recipient?.agent
    }

    package struct RecipientDraft {
        package let text: String
        fileprivate let typed: String
        fileprivate let attachments: [ComposerImageAttachment]
        fileprivate let owner: String?
    }

    package func draftForRecipient() -> RecipientDraft? {
        guard !isCommandMode, canSend, !isSendHeld else { return nil }
        return RecipientDraft(
            text: composedDraft.trimmingCharacters(in: .whitespacesAndNewlines),
            typed: draft, attachments: imageAttachments, owner: draftOwner)
    }

    package func didSend(_ sent: RecipientDraft, to target: SendToTarget) {
        if recipient?.agent?.id == target.id { recipient = nil }
        let interrupted = interruptedSendTo
        interruptedSendTo = nil
        let sentIDs = Set(sent.attachments.map(\.id))
        let owner = sent.owner ?? interrupted?.draftOwner
        if let owner, owner != draftOwner {
            if var kept = parkedDrafts[owner] {
                let updated = Self.removingSentPrefix(sent.typed, from: kept.text, selection: kept.selection)
                kept.text = updated.text
                kept.selection = updated.selection
                kept.attachments.removeAll { sentIDs.contains($0.id) }
                parkedDrafts[owner] = kept.text.isEmpty && kept.attachments.isEmpty ? nil : kept
            }
        } else if let movedReply = takeUneditedReply() {
            imageAttachments.removeAll { sentIDs.contains($0.id) }
            let updatedBase = Self.removingSentPrefix(
                sent.typed, from: movedReply.baseText, selection: movedReply.baseSelection)
            if let stashed = movedReply.stashedDraft, stashedDraft == nil,
                updatedBase.text == stashed.text
            {
                let replacedAttachments = imageAttachments
                replaceDraft(with: "")
                imageAttachments = []
                stashedDraft = stashed
                settleRecipient()
                for attachment in replacedAttachments {
                    releaseLocalPreviewIfUnreferenced(attachment.preview)
                }
            } else {
                draft = updatedBase.text
                draftSelection = updatedBase.selection
                settleRecipient()
            }
            reapplyMovedReply(movedReply)
        } else {
            imageAttachments.removeAll { sentIDs.contains($0.id) }
            if isCommandMode {
                if let saved = savedChatDraft {
                    let updated = Self.removingSentPrefix(sent.typed, from: saved.text, selection: saved.selection)
                    savedChatDraft = updated.text.isEmpty ? nil : updated
                    keepUnsentDrafts()
                }
            } else {
                let updated = Self.removingSentPrefix(sent.typed, from: draft, selection: draftSelection)
                if updated.text != draft || updated.selection != draftSelection {
                    draft = updated.text
                    draftSelection = updated.selection
                }
            }
            settleRecipient()
        }
        for attachment in sent.attachments {
            releaseLocalPreviewIfUnreferenced(attachment.preview)
        }
    }

    private static func removingSentPrefix(
        _ sentText: String, from text: String, selection: NSRange
    ) -> (text: String, selection: NSRange) {
        guard !sentText.isEmpty, text.hasPrefix(sentText) else {
            return (text, clamped(selection, to: text))
        }
        let remaining = String(text.dropFirst(sentText.count).drop(while: \.isWhitespace))
        let removedUTF16 = (text as NSString).length - (remaining as NSString).length
        let start = max(0, selection.location - removedUTF16)
        let end = max(start, NSMaxRange(selection) - removedUTF16)
        return (remaining, clamped(NSRange(location: start, length: end - start), to: remaining))
    }

    private func restoreStashedDraft() {
        guard let stashed = stashedDraft else { return }
        draft = stashed.text
        draftSelection = Self.clamped(stashed.selection, to: stashed.text)
        imageAttachments = stashed.attachments
        recipient = stashed.recipient
        stashedDraft = nil
        sendHeldUntil = ContinuousClock.now.advanced(by: Self.sendHoldAfterRestore)
    }

    private func leavePrefill() {
        if isPrefillUntouched {
            draft = ""
            draftSelection = NSRange(location: 0, length: 0)
        }
        prefilledText = nil
        if let stashed = stashedDraft {
            let written = draft
            imageAttachments.append(contentsOf: stashed.attachments)
            draft = [written, stashed.text].filter { !$0.isEmpty }.joined(separator: "\n")
            draftSelection = NSRange(location: (draft as NSString).length, length: 0)
            recipient = stashed.recipient
            stashedDraft = nil
        }
        if recipient?.member != nil { recipient = nil }
    }

    private static func addressed(_ text: String, to member: String) -> String {
        String(
            localized: "To \(member): \(text)",
            comment: "Message to the Agent that it passes on to a member of its swarm: member name, message")
    }

    package func adoptPendingReply(
        _ replies: [String], baseText: String, baseSelection: NSRange, expectedDraft: String
    ) {
        guard !replies.isEmpty, draft == expectedDraft else { return }
        uneditedReply = UneditedReply(
            replies: replies,
            baseText: baseText,
            baseSelection: Self.clamped(baseSelection, to: baseText),
            expectedDraft: draft,
            expectedAttachmentIDs: imageAttachments.map(\.id))
    }

    package func keepReplyDraft(_ text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        voice.cancelScheduledSend()
        voiceSend = nil
        setCommandMode(false)
        let isInterruptingSendTo = recipient?.agent != nil
        if isInterruptingSendTo {
            interruptedSendTo = InterruptedSendTo(sentText: draft, draftOwner: draftOwner)
        }
        let stashedForSendTo = isInterruptingSendTo ? stashedDraft : nil
        leavePrefill()
        recipient = nil
        let attachmentIDs = imageAttachments.map(\.id)
        let previous = uneditedReply.flatMap {
            $0.expectedDraft == draft && $0.expectedAttachmentIDs == attachmentIDs ? $0 : nil
        }
        let baseText = previous?.baseText ?? draft
        let baseSelection = previous?.baseSelection ?? draftSelection
        let replies = (previous?.replies ?? []) + [text]
        recoverUnsentAnswer(text)
        uneditedReply = UneditedReply(
            replies: replies,
            baseText: baseText,
            baseSelection: baseSelection,
            expectedDraft: draft,
            expectedAttachmentIDs: attachmentIDs,
            stashedDraft: previous?.stashedDraft ?? stashedForSendTo)
    }

    package func recoverUnsentAnswer(_ text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if isCommandMode {
            let existing = savedChatDraft?.text ?? ""
            let merged = UnsentText.mergingRecoveredAnswer(text, into: existing)
            savedChatDraft = (merged, NSRange(location: (merged as NSString).length, length: 0))
            keepUnsentDrafts()
        } else {
            let merged = UnsentText.mergingRecoveredAnswer(text, into: draft)
            draft = merged
            draftSelection = NSRange(location: (merged as NSString).length, length: 0)
        }
    }

    /// Inserts at the current caret, or replaces the current selection. This
    /// is the Snippet / Skill / staged-path insertion path: the draft changes
    /// and nothing is submitted.
    package func insertIntoDraft(_ text: String) {
        let range = Self.clamped(draftSelection, to: draft)
        draft = (draft as NSString).replacingCharacters(in: range, with: text)
        draftSelection = NSRange(
            location: range.location + (text as NSString).length,
            length: 0)
    }

    /// At the caret, with a space before it unless the text there already ends
    /// in whitespace, and one after it, so the path never runs into a word.
    package func insertPathIntoDraft(_ path: String) {
        let range = Self.clamped(draftSelection, to: draft)
        insertIntoDraft(Self.pathInsertion(path, after: (draft as NSString).substring(to: range.location)))
    }

    private static func pathInsertion(_ path: String, after text: String) -> String {
        guard let last = text.last, !last.isWhitespace else { return "\(path) " }
        return " \(path) "
    }

    /// Typing and selection changes from the Composer text view. Unlike
    /// ``replaceDraft(with:)``, this keeps the view's caret.
    package func applyEditorDraft(_ text: String, selection: NSRange) {
        let clamped = Self.clamped(selection, to: text)
        guard draft != text || draftSelection != clamped else { return }
        draft = text
        draftSelection = clamped
    }

    /// Whether the editor holds marked text, from the input method.
    package func setEditorComposing(_ composing: Bool) {
        guard isEditorComposing != composing else { return }
        isEditorComposing = composing
        if composing {
            deferredDraftBindTask?.cancel()
            deferredDraftBindTask = nil
        } else if tracksDraftSession, draftOwner != draftForeground {
            deferredDraftBindTask?.cancel()
            deferredDraftBindTask = Task { @MainActor [weak self] in
                guard let self, !Task.isCancelled else { return }
                self.deferredDraftBindTask = nil
                guard !self.isEditorComposing else { return }
                if self.tracksDraftSession {
                    self.bindChatDraft(to: self.draftForeground)
                }
                self.insertVoiceTextIfReady()
            }
        } else {
            insertVoiceTextIfReady()
        }
    }

    /// The recorder's Send: stops recording, and once the text lands sends
    /// the draft through `policy`, the Send of the surface it was tapped on.
    package func sendVoice(using session: VoiceInputSession, policy: ComposerDeliveryPolicy) {
        sendVoice(using: session) { [weak self] in _ = await self?.send(policy: policy) }
    }

    package func sendVoice(using session: VoiceInputSession, deliver: @escaping @MainActor () async -> Void) {
        voiceSend = deliver
        session.stop(voice, sending: true)
    }

    private func insertVoiceTextIfReady() {
        guard !isEditorComposing, let landed = voice.takeDraftText() else { return }
        let deliver = voiceSend
        voiceSend = nil
        if !landed.text.isEmpty {
            insertVoiceText(landed.text)
        }
        if landed.sends, let deliver {
            Task { await deliver() }
        } else if voice.streams, !landed.text.isEmpty {
            voiceFocusRequests += 1
        }
    }

    private func insertVoiceText(_ text: String) {
        let range = Self.clamped(draftSelection, to: draft)
        let characters = draft as NSString
        let before = range.location > 0
            ? characters.substring(
                with: characters.rangeOfComposedCharacterSequence(at: range.location - 1)).last
            : nil
        let end = NSMaxRange(range)
        let after = end < characters.length
            ? characters.substring(with: characters.rangeOfComposedCharacterSequence(at: end)).first
            : nil
        insertIntoDraft(VoiceInputSpacing.fitted(text, after: before, before: after))
    }

    /// Binds ``ComposerStagingStore`` so queued picks, pastes, and drops stage
    /// one operation at a time and feed visual attachments above the input.
    /// `AgentComposerSession` binds its staging once.
    package func bindStaging(_ staging: ComposerStagingStore) {
        self.staging = staging
        isTearingDownImages = false
        startNextQueuedImageIfNeeded()
    }

    /// Queues one or more image selections (Photos picker, Paste Image, or drop)
    /// as visual attachments above the input, staging them sequentially.
    package func enqueueImages(_ selections: [any ImageSelection]) {
        guard !selections.isEmpty else { return }
        for selection in selections {
            enqueueQueuedSelection(selection)
        }
        startNextQueuedImageIfNeeded()
    }

    /// Queues one file selection (e.g., a pasted or dropped video) for staging
    /// through `FilePreparer` / `stageFile`.
    package func enqueueFile(_ selection: any FileSelection) {
        enqueueQueuedFile(selection)
        startNextQueuedImageIfNeeded()
    }

    /// Maps a drop onto draft text insertion, queued image attachments, and/or
    /// queued video/file uploads. Empty and unsupported items are skipped
    /// without touching the draft or submitting it.
    package func acceptDrop(_ items: [ComposerDropItem]) {
        for item in items {
            switch item {
            case .text(let text):
                guard !text.isEmpty else { continue }
                insertIntoDraft(text)
            case .image(let data, _):
                guard !data.isEmpty else { continue }
                enqueueQueuedSelection(DataImageSelection(data: data))
            case let .file(url, cleanupURL):
                enqueueQueuedFile(URLFileSelection(url: url, cleanupURL: cleanupURL))
            case .oversizedFile:
                enqueueQueuedFile(FailingFileSelection(error: .sourceTooLarge, isVideo: true))
            case .unsupported:
                continue
            }
        }
        startNextQueuedImageIfNeeded()
    }

    package func removeImageAttachment(id: UUID) {
        guard let index = imageAttachments.firstIndex(where: { $0.id == id }) else { return }
        switch imageAttachments[index].phase {
        case .queued:
            queuedImageSelections[id] = nil
            if let video = queuedVideoSelections.removeValue(forKey: id) {
                if let cleanupURL = video.cleanupURL {
                    _ = retainedInboxURLs.withLock { $0.remove(cleanupURL) }
                }
                video.discard()
            }
            discardPrefetch(for: id)
            let removed = imageAttachments.remove(at: index)
            releaseLocalPreviewIfUnreferenced(removed.preview)
            prefetchQueuedAttachmentsIfNeeded()
        case .preparing, .uploading:
            if let staging {
                staging.perform(.cancel)
            } else {
                activeImageOperations = activeImageOperations.filter { $0.value != id }
                let removed = imageAttachments.remove(at: index)
                releaseLocalPreviewIfUnreferenced(removed.preview)
            }
        case .failed:
            if let staging {
                staging.perform(.dismiss)
            } else {
                activeImageOperations = activeImageOperations.filter { $0.value != id }
                let removed = imageAttachments.remove(at: index)
                releaseLocalPreviewIfUnreferenced(removed.preview)
            }
        case .ready(let path):
            let removed = imageAttachments.remove(at: index)
            notice = nil
            releaseLocalPreviewIfUnreferenced(removed.preview)
            if let staging,
                case .completed(let outcome) = staging.state,
                outcome.path == path
            {
                staging.perform(.dismiss)
            }
        }
    }

    package func retryImageAttachment(id: UUID) {
        guard activeImageOperations.values.contains(id),
            let attachment = imageAttachments.first(where: { $0.id == id }),
            case .failed(_, let isRetryable) = attachment.phase,
            isRetryable
        else { return }
        staging?.perform(.retry)
    }

    /// Clears pending/queued image and file uploads before staging teardown
    /// while preserving any image attachments that have already finished staging.
    package func abandonDroppedImagesForTeardown() {
        isTearingDownImages = true
        queuedImageSelections.removeAll()
        let abandonedVideos = Array(queuedVideoSelections.values)
        queuedVideoSelections.removeAll()
        let abandonedFiles = queuedFileSelections
        queuedFileSelections.removeAll()
        discardAllPrefetches()
        for file in abandonedVideos + abandonedFiles {
            if let cleanupURL = file.cleanupURL {
                _ = retainedInboxURLs.withLock { $0.remove(cleanupURL) }
            }
            file.discard()
        }
        for operationID in activeImageOperations.keys {
            staging?.cancelVideoPreview(for: operationID)
        }
        activeImageOperations.removeAll()
        startingQueuedAttachmentID = nil
        imageAttachments.removeAll { $0.phase.isPending }
    }

    package func suspendPrefetches() {
        let watchers = Array(prefetchWatchers.values)
        prefetchWatchers.removeAll()
        for watcher in watchers {
            watcher.cancel()
        }
        let works = Array(prefetchWork.values)
        prefetchWork.removeAll()
        for work in works {
            Self.cancelAndCleanupPrefetch(work)
        }
    }

    /// Called once the staging's leave has finished: later uploads may start.
    package func resumeDroppedImages() {
        isTearingDownImages = false
        startNextQueuedImageIfNeeded()
    }

    /// Completes an inline Skill suggestion: swaps the typed trigger token at
    /// the end of the draft for the full invocation. A draft that no longer
    /// ends with the token — edited under a stale suggestion — is left alone
    /// rather than mangled.
    package func replaceTrailingToken(_ token: String, with text: String) {
        guard !token.isEmpty, draft.hasSuffix(token) else { return }
        draft.removeLast(token.count)
        draft.append(text)
        draftSelection = NSRange(location: (draft as NSString).length, length: 0)
    }

    package func mention(_ mention: ComposerMention, replacing token: String) {
        guard !token.isEmpty, draft.hasSuffix(token) else { return }
        remember(mention)
        replaceTrailingToken(token, with: mention.token + " ")
    }

    private func remember(_ mention: ComposerMention) {
        mentions.removeAll { $0.label == mention.label }
        mentions.append(mention)
    }

    package func open() {
        guard !hasOpened else { return }
        hasOpened = true
        guard let statusUpdates else { return }
        statusTask = Task { [weak self] in
            for await update in statusUpdates {
                guard !Task.isCancelled, let self else { return }
                if let status = update.status {
                    self.agentStatusDidChange(status)
                }
                self.workingInBackgroundOnlyDidChange(update.isWorkingInBackgroundOnly)
            }
        }
    }

    package func end() {
        unsent = nil
        statusTask?.cancel()
        statusTask = nil
        voice.cancel()
        abandonDroppedImagesForTeardown()
        staging?.cancelAllVideoPreviews()
    }

    /// The already-open Attach PTY writer owned by Agent detail. Blocked
    /// Send uses the same pipe as the tools keyboard.
    package func bindAttachInput(_ input: TerminalInputController?) {
        attachInput = input
    }

    @discardableResult
    package func send(policy: ComposerDeliveryPolicy = .terminal) async -> SendResult {
        guard !isSendHeld else { return .ignored }
        let result = await SSHOperationContext.withInteractive {
            await HerdrCoreSendLeaseContext.withLease {
                await sendDraft(policy: policy)
            }
        }
        return noting(result, policy: policy)
    }

    package var canSendAnyway: Bool {
        guard let notice, notice.refusal.allowsSendAnyway else { return false }
        if let id = notice.retried {
            guard acceptsDelivery,
                let message = messages.first(where: { $0.id == id }),
                case .failed = message.state
            else { return false }
            return true
        }
        return canSend
    }

    @discardableResult
    package func sendAnyway(policy: ComposerDeliveryPolicy) async -> SendResult {
        guard canSendAnyway, let notice, notice.route == policy.route else { return .ignored }
        let admitting = policy.sendingAnyway()
        if let id = notice.retried {
            return await retry(id, policy: admitting)
        }
        return await send(policy: admitting)
    }

    private func sendDraft(policy: ComposerDeliveryPolicy) async -> SendResult {
        guard canSend else { return .ignored }
        if let refused = draftRefusal(owner: draftOwner, policy: policy) { return refused }
        let commandMode = isCommandMode
        if !commandMode, let opensPicker = policy.opensPicker, opensPicker(draft) {
            draft = ""
            draftSelection = NSRange(location: 0, length: 0)
            settleRecipient()
            return .ignored
        }
        let member = commandMode ? nil : recipient?.member
        let promptText = member.map { Self.addressed(composedDraft, to: $0) } ?? composedDraft
        if let refusal = policy.validate(promptText) { return .refused(refusal) }
        let message = Message(
            id: UUID(),
            text: promptText,
            route: policy.route,
            stagedImagePaths: commandMode ? [] : readyImagePaths,
            isCommandMode: commandMode,
            droidSessionID: draftOwner,
            shownOwnerAtSend: policy.shownDraftOwner?(),
            member: member,
            draftText: draft,
            stagedImages: commandMode ? [] : imageAttachments,
            agentWasWorkingAtSend: agentStatus == .working,
            statusRevisionAtSend: statusRevision,
            observedWorkingAfterSend: false,
            tracksAgentProgress: true,
            state: .sending)
        let prefilled = prefilledText
        interruptedSendTo = nil
        draft = ""
        draftSelection = NSRange(location: 0, length: 0)
        if !commandMode {
            imageAttachments = []
            prefilledText = nil
            if member != nil { recipient = nil }
            isSendingOverStash = stashedDraft != nil
        }
        stop.holdAfterSend()
        messages.append(message)
        isCheckingSendToAgent = member == nil
        var policy = policy
        let refusal = await policy.prepare(message.text, for: message.droidSessionID)
        isCheckingSendToAgent = false
        if let refusal {
            isSendingOverStash = false
            returnRefused(message.id, policy: policy)
            resumePrefill(prefilled)
            return .refused(refusal)
        }
        lastChatSend = ChatSend(id: message.id, member: member)
        let result = await deliver(message.id, policy: policy)
        if commandMode, result == .deliveredViaPrompt || result == .submittedViaAttach {
            finishCommandModeDelivery()
        }
        if !commandMode {
            isSendingOverStash = false
            if stashedDraft != nil { settleRecipient() }
        }
        if case .refused = result { resumePrefill(prefilled) }
        return result
    }

    @discardableResult
    package func sendSideQuestion(
        _ question: String, id: UUID = UUID(), policy: ComposerDeliveryPolicy
    ) async -> SendResult {
        await SSHOperationContext.withInteractive {
            await HerdrCoreSendLeaseContext.withLease {
                await deliverSideQuestion(question, id: id, policy: policy)
            }
        }
    }

    private func deliverSideQuestion(_ question: String, id: UUID, policy: ComposerDeliveryPolicy) async -> SendResult {
        guard acceptsDelivery else { return .ignored }
        guard agentStatus != .blocked else { return .refused(.agentBlocked) }
        if let refused = draftRefusal(owner: draftOwner, policy: policy) { return refused }
        if let refusal = policy.validate(question) { return .refused(refusal) }
        let message = Message(
            id: id,
            text: question,
            route: policy.route,
            stagedImagePaths: [],
            isSideQuestion: true,
            droidSessionID: draftOwner,
            shownOwnerAtSend: policy.shownDraftOwner?(),
            draftText: "",
            stagedImages: [],
            agentWasWorkingAtSend: agentStatus == .working,
            statusRevisionAtSend: statusRevision,
            observedWorkingAfterSend: false,
            tracksAgentProgress: false,
            state: .sending)
        messages.append(message)
        var policy = policy
        if let refusal = await policy.prepare(message.text, for: message.droidSessionID) {
            messages.removeAll { $0.id == id }
            return .refused(refusal)
        }
        return await deliver(id, policy: policy)
    }

    package func sideQuestionState(_ id: Message.ID) -> DeliveryState? {
        messages.first { $0.id == id && $0.isSideQuestion }?.state
    }

    /// Sends a failed message again. The policy should be the one for the
    /// message's own route. A refusal leaves the message's failure as it
    /// was and becomes the notice.
    @discardableResult
    package func retry(_ id: Message.ID, policy: ComposerDeliveryPolicy = .terminal) async -> SendResult {
        let result = await SSHOperationContext.withInteractive {
            await HerdrCoreSendLeaseContext.withLease {
                await retryMessage(id, policy: policy)
            }
        }
        return noting(result, policy: policy, retried: id)
    }

    private func retryMessage(_ id: Message.ID, policy: ComposerDeliveryPolicy) async -> SendResult {
        guard acceptsDelivery else { return .ignored }
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return .ignored }
        if let refused = draftRefusal(owner: messages[index].droidSessionID, policy: policy) { return refused }
        guard case .failed(let reason) = messages[index].state, messages[index].route == policy.route else {
            return .ignored
        }
        let commandMode = messages[index].isCommandMode
        if commandMode != isCommandMode {
            return .refused(
                .inputNotReady(
                    commandMode
                        ? String(localized: "Switch to Command Mode to retry this shell command.")
                        : String(localized: "Exit Command Mode to retry this message.")))
        }
        if let refusal = policy.validate(messages[index].text) { return .refused(refusal) }
        messages[index].agentWasWorkingAtSend = agentStatus == .working
        messages[index].statusRevisionAtSend = statusRevision
        messages[index].observedWorkingAfterSend = false
        messages[index].tracksAgentProgress = true
        messages[index].shownOwnerAtSend = policy.shownDraftOwner?()
        messages[index].state = .sending
        var policy = policy
        if let refusal = await policy.prepare(messages[index].text, for: messages[index].droidSessionID) {
            // The message keeps the failure it was retried for; the refusal
            // is the notice, which ends as any notice does. As the message's
            // failure it would outlast a passing hold.
            fail(id, message: reason)
            return .refused(refusal)
        }
        let result = await deliver(id, policy: policy)
        if commandMode, result == .deliveredViaPrompt || result == .submittedViaAttach {
            finishCommandModeDelivery()
        }
        return result
    }

    /// Keeps a refusal as the notice; any other outcome ends the last one.
    /// A refusal shows even when Agent Status changed under the Send: the
    /// draft came back, and the notice is the only word of why. The next
    /// change that ends it still does.
    @ObservationIgnored package var onDelivered: (@MainActor () -> Void)?

    private func noting(
        _ result: SendResult, policy: ComposerDeliveryPolicy, retried: Message.ID? = nil
    ) -> SendResult {
        switch result {
        case .deliveredViaPrompt, .deliveredViaAttach, .submittedViaAttach: onDelivered?()
        default: break
        }
        if case .refused(let refusal) = result {
            notice = ComposerNotice(
                refusal: refusal, route: policy.route, conversation: policy.conversation?(), retried: retried)
        } else {
            notice = nil
        }
        return result
    }

    /// Chat follows another conversation, or none: a refusal about the
    /// input box described the one it followed, so it ends. Noted after the
    /// change, as when the Send's own check moved Chat, it stays.
    package func conversationDidChange(to conversation: Int) {
        guard let notice, let noted = notice.conversation, noted != conversation,
            notice.refusal.clearsOnConversationChange
        else { return }
        self.notice = nil
    }

    /// What `refusal` held the Send for is over, with no Agent Status
    /// change or edit to say so: its notice gives way to `replacement`, for
    /// the same surface and conversation, which ends as any notice does.
    /// Any other notice stays.
    package func endNotice(_ refusal: ComposerRefusal) {
        guard notice?.refusal == refusal else { return }
        notice = nil
    }

    package func replaceNotice(_ refusal: ComposerRefusal, with replacement: ComposerRefusal) {
        guard let notice, notice.refusal == refusal else { return }
        self.notice = ComposerNotice(
            refusal: replacement, route: notice.route, conversation: notice.conversation, retried: notice.retried)
    }

    /// Removes a failed or unanswered echo and restores all of its text to the
    /// draft. If the user has already started another draft, both are kept in
    /// order. An unanswered one is the user's call, having seen the terminal.
    package func withdrawToDraft(_ id: Message.ID) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        switch messages[index].state {
        case .failed, .outcomeUnknown: returnToDraft(id)
        case .sending, .delivered, .undelivered: break
        }
    }

    package func returnWithdrawnToDraft(_ id: Message.ID) {
        guard let index = messages.firstIndex(where: { $0.id == id }), case .delivered = messages[index].state
        else { return }
        if messages[index].stagedImages.isEmpty {
            messages[index].stagedImages = messages[index].stagedImagePaths.map { path in
                let isVideo = HostFileKind(name: (path as NSString).lastPathComponent) == .video
                return ComposerImageAttachment(kind: isVideo ? .video : .image, phase: .ready(path: path))
            }
        }
        returnToDraft(id)
    }

    private func returnRefused(_ id: Message.ID, policy: ComposerDeliveryPolicy) {
        if let index = messages.firstIndex(where: { $0.id == id }), let owner = messages[index].droidSessionID,
           messages[index].shownOwnerAtSend == owner, let shown = policy.shownDraftOwner?(), shown != owner {
            bindChatDraft(to: shown)
            if draftOwner == shown { messages[index].droidSessionID = shown }
        }
        returnToDraft(id)
    }

    /// Removes an echo and puts its text and staged images back in front of
    /// whatever has been added since.
    private func returnToDraft(_ id: Message.ID) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        let removed = messages.remove(at: index)
        if removed.isSideQuestion { return }
        if removed.isCommandMode {
            let text = removed.draftText
            if !text.isEmpty {
                if isCommandMode {
                    draft = draft.isEmpty ? text : "\(text) \(draft)"
                    draftSelection = NSRange(location: (draft as NSString).length, length: 0)
                } else {
                    let existing = savedCommandDraft?.text ?? ""
                    let combined = existing.isEmpty ? text : "\(text) \(existing)"
                    savedCommandDraft = (combined, NSRange(location: (combined as NSString).length, length: 0))
                }
            }
            return
        }
        if let owner = removed.droidSessionID, owner != draftOwner {
            var kept = parkedDrafts[owner] ?? .init(text: "", selection: NSRange(location: 0, length: 0), attachments: [])
            kept.text = [removed.draftText, kept.text].filter { !$0.isEmpty }.joined(separator: "\n")
            kept.selection = NSRange(location: (kept.text as NSString).length, length: 0)
            kept.attachments.insert(contentsOf: removed.stagedImages, at: 0)
            parkedDrafts[owner] = kept
            return
        }
        let isDraftFree = draft.isEmpty && imageAttachments.isEmpty
        if let member = removed.member, !isDraftFree {
            prependToDraft(Self.addressed(removed.draftText, to: member), attachments: removed.stagedImages)
            return
        }
        prependToDraft(removed.draftText, attachments: removed.stagedImages)
        if let member = removed.member {
            recipient = .member(member)
        } else if isDraftFree, recipient?.member != nil {
            recipient = nil
        }
    }

    /// The Transcript recorded these, so a step with no answer reached the
    /// program after all, and nothing is left to decide about them.
    package func settleUnknownOutcomes(recorded: Set<Message.ID>) {
        var settledUnknown = false
        for index in messages.indices where recorded.contains(messages[index].id) {
            switch messages[index].state {
            case .outcomeUnknown:
                messages[index].state = .delivered(.acknowledged)
                releaseStagedImages(ofMessageAt: index)
                settledUnknown = true
            case .undelivered:
                messages[index].state = .delivered(.acknowledged)
                releaseStagedImages(ofMessageAt: index)
            default:
                break
            }
        }
        if settledUnknown, !messages.contains(where: { $0.state == .outcomeUnknown && !$0.isSideQuestion }) {
            checkedSend?.clearUnknownOutcomeLock()
        }
    }

    package func isMessageConfirmed(_ id: Message.ID) -> Bool {
        guard let message = messages.first(where: { $0.id == id }) else { return false }
        if message.observedWorkingAfterSend { return true }
        if case .delivered(let progress) = message.state {
            return progress == .working || progress == .done
        }
        return false
    }

    package func workingInBackgroundOnlyDidChange(_ isBackgroundOnly: Bool) {
        guard isWorkingInBackgroundOnly != isBackgroundOnly else { return }
        isWorkingInBackgroundOnly = isBackgroundOnly
        if isBackgroundOnly {
            stop.agentStatusChanged(to: .idle, keepWaitingWhileBlocked: offersStopWhileBlocked)
        }
    }

    package func agentStatusDidChange(_ status: AgentStatus) {
        guard agentStatus != status else { return }
        agentStatus = status
        if isCommandMode && status == .blocked {
            setCommandMode(false)
        }
        statusRevision &+= 1
        stop.agentStatusChanged(to: status, keepWaitingWhileBlocked: offersStopWhileBlocked)
        if notice?.refusal.endsWhenStatusBecomes(status) == true { notice = nil }
        for index in messages.indices {
            guard messages[index].tracksAgentProgress else { continue }
            if status == .working,
                messages[index].statusRevisionAtSend != statusRevision
            {
                messages[index].observedWorkingAfterSend = true
            }
            guard case .delivered(let progress) = messages[index].state else { continue }
            switch status {
            case .working
                where progress != .done && messages[index].observedWorkingAfterSend:
                messages[index].state = .delivered(.working)
            case .done
                where messages[index].observedWorkingAfterSend
                    || !messages[index].agentWasWorkingAtSend:
                messages[index].state = .delivered(.done)
            case .idle where messages[index].observedWorkingAfterSend:
                messages[index].state = .delivered(.done)
            default:
                break
            }
        }
    }

    private func deliver(_ id: Message.ID, policy: ComposerDeliveryPolicy) async -> SendResult {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return .ignored }
        if let refusal = draftRefusal(owner: messages[index].droidSessionID, policy: policy) {
            returnToDraft(id)
            return refusal
        }
        let text = messages[index].text
        if let typesAsKey = policy.typesAsKey, await typesAsKey(text) {
            let result = deliverThroughAttach(id, text: text)
            return result == .deliveredViaAttach ? .pressedKey : result
        }
        if let submit = policy.submitChat {
            guard agentStatus != .blocked else { return deliverWhileBlocked(id, text: text, policy: policy) }
            let outgoing = policy.outgoingText(text)
            let outcome = await submit(id, outgoing)
            return finishChecked(id, outgoing: outgoing, policy: policy, outcome: outcome, success: .deliveredViaPrompt)
        }
        if let checkedSend {
            return await deliverChecked(id, text: text, policy: policy, using: checkedSend)
        }
        if agentStatus == .blocked {
            return deliverWhileBlocked(id, text: text, policy: policy)
        }
        let outgoing = policy.outgoingText(text)
        let input = attachInput
        let generation = input?.liveGeneration
        do {
            let params = AgentPromptParams(target: target, text: outgoing)
            if policy.requiresSinglePrompt {
                if let refusal = await policy.writeVerification?.refusal() {
                    returnToDraft(id)
                    return .refused(refusal)
                }
                _ = try await prompt(params)
            }
            else { _ = try await promptWaitingOutLaunch(params) }
            guard let acknowledgedIndex = messages.firstIndex(where: { $0.id == id }) else {
                return .ignored
            }
            messages[acknowledgedIndex].state = .delivered(
                progressAfterAcknowledgment(for: messages[acknowledgedIndex]))
            releaseStagedImages(ofMessageAt: acknowledgedIndex)
            if let input, let generation {
                input.recordSubmitted(outgoing, generation: generation)
            }
            if let verify = policy.verify {
                Task { [weak self] in
                    let delivered = await HerdrCoreSendLeaseContext.withoutLease {
                        await SSHOperationContext.$priority.withValue(.normal) {
                            await ComposerDeliveryVerificationContext.$messageID.withValue(id) {
                                await verify(outgoing)
                            }
                        }
                    }
                    guard !delivered else { return }
                    self?.markUndelivered(id)
                }
            }
            return .deliveredViaPrompt
        } catch {
            if Self.isAgentBlocked(error) {
                return deliverWhileBlocked(id, text: text, policy: policy)
            }
            if policy.requiresSinglePrompt {
                if Self.isAgentNotReady(error) || error is HerdrAPIError {
                    returnToDraft(id)
                    return .refused(.inputNotReady(Self.message(for: error)))
                }
                return finishChecked(id, outgoing: outgoing, policy: policy, outcome: .outcomeUnknown, success: .deliveredViaPrompt)
            }
            return fail(id, message: Self.message(for: error))
        }
    }

    private func deliverChecked(
        _ id: Message.ID, text: String, policy: ComposerDeliveryPolicy, using checkedSend: any CheckedComposerSend
    ) async -> SendResult {
        let outgoing = policy.outgoingText(text)
        guard TerminalTextSafety.containsOnlySafeScalars(outgoing) else {
            return fail(id, message: Self.unsafeTextMessage)
        }
        let outcome = policy.sendsAnyway
            ? await checkedSend.sendAnyway(outgoing, attach: policy.coreAttach)
            : await checkedSend.send(
                outgoing, route: policy.route, attach: policy.coreAttach, verifying: policy.writeVerification)
        return finishChecked(id, outgoing: outgoing, policy: policy, outcome: outcome, success: .submittedViaAttach)
    }

    private func finishChecked(
        _ id: Message.ID, outgoing: String, policy: ComposerDeliveryPolicy, outcome: CheckedSendOutcome, success: SendResult
    ) -> SendResult {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return .ignored }
        switch outcome {
        case .submitted:
            messages[index].state = .delivered(progressAfterAcknowledgment(for: messages[index]))
            releaseStagedImages(ofMessageAt: index)
            if let verify = policy.verify {
                Task { [weak self] in
                    let delivered = await HerdrCoreSendLeaseContext.withoutLease {
                        await SSHOperationContext.$priority.withValue(.normal) {
                            await ComposerDeliveryVerificationContext.$messageID.withValue(id) {
                                await verify(outgoing)
                            }
                        }
                    }
                    guard !delivered else { return }
                    self?.markUndelivered(id)
                }
            }
            return success
        case .refused(let refusal):
            returnRefused(id, policy: policy)
            return .refused(refusal)
        case .failed(let message):
            return fail(id, message: message)
        case .outcomeUnknown:
            messages[index].tracksAgentProgress = false
            messages[index].state = .outcomeUnknown
            return .outcomeUnknown
        }
    }

    private func deliverWhileBlocked(
        _ id: Message.ID, text: String, policy: ComposerDeliveryPolicy
    ) -> SendResult {
        guard policy.insertsIntoAttachWhenBlocked else {
            returnToDraft(id)
            return .refused(.agentBlocked)
        }
        return deliverThroughAttach(id, text: text)
    }

    private func markUndelivered(_ id: Message.ID) {
        guard let index = messages.firstIndex(where: { $0.id == id }),
            case .delivered = messages[index].state
        else { return }
        messages[index].tracksAgentProgress = false
        messages[index].state = .undelivered
        releaseStagedImages(ofMessageAt: index)
    }

    /// Delivers one `agent.prompt` request, waiting out a fresh launch's
    /// `agent_not_ready` rejections first. herdr 0.8.0+ answers `agent.start`
    /// while the pane's agent is still booting (`launch_pending`), so the
    /// first prompt of a just-started Agent can beat the agent's registration
    /// on the Host and be refused with "agent wX:pY is not an active named
    /// agent" — the pane id is correct, and re-entering the session later
    /// finds it active because only time was missing. Retrying on that code
    /// alone, at a fixed pace inside a bounded budget (the transport's
    /// shell-readiness wait shape), keeps that bubble off the user's first
    /// send while a genuinely absent Agent (`agent_not_found`) still fails
    /// immediately.
    private func promptWaitingOutLaunch(
        _ params: AgentPromptParams
    ) async throws -> Agent {
        let deadline = ContinuousClock.now + Self.defaultAgentNotReadyRetryBudget
        while true {
            do {
                return try await prompt(params)
            } catch let error where Self.isAgentNotReady(error) {
                guard ContinuousClock.now + Self.defaultAgentNotReadyRetryDelay < deadline else {
                    throw error
                }
                try await Task.sleep(for: Self.defaultAgentNotReadyRetryDelay)
            }
        }
    }

    /// Types the draft into the live Attach PTY without submitting. Matches
    /// tools-keyboard writes: UTF-8 bytes, no bracketed paste, no Enter.
    /// Those bytes already cross `TerminalInputController`'s writer, which
    /// indexes them; do not also `record(submitted:)` here.
    private func deliverThroughAttach(_ id: Message.ID, text: String) -> SendResult {
        guard TerminalTextSafety.containsOnlySafeScalars(text) else {
            return fail(id, message: Self.unsafeTextMessage)
        }
        guard let attachInput, attachInput.insertComposerDraft(text) else {
            return fail(id, message: Self.missingAttachMessage)
        }
        guard let deliveredIndex = messages.firstIndex(where: { $0.id == id }) else {
            return .ignored
        }
        messages[deliveredIndex].tracksAgentProgress = false
        messages[deliveredIndex].state = .delivered(.acknowledged)
        releaseStagedImages(ofMessageAt: deliveredIndex)
        return .deliveredViaAttach
    }

    @discardableResult
    private func fail(_ id: Message.ID, message: String) -> SendResult {
        guard let failedIndex = messages.firstIndex(where: { $0.id == id }) else {
            return .ignored
        }
        messages[failedIndex].state = .failed(message)
        return .failed
    }

    private static func isAgentNotReady(_ error: any Error) -> Bool {
        if let apiError = error as? HerdrAPIError {
            return apiError.code == "agent_not_ready"
        }
        if let transportError = error as? TransportError,
            case .apiRejected(let code, _) = transportError
        {
            return code == "agent_not_ready"
        }
        return false
    }

    private static func isAgentBlocked(_ error: any Error) -> Bool {
        if let apiError = error as? HerdrAPIError {
            return apiError.code == "agent_blocked"
        }
        if let transportError = error as? TransportError,
            case .apiRejected(let code, _) = transportError
        {
            return code == "agent_blocked"
        }
        return false
    }

    private func progressAfterAcknowledgment(for message: Message) -> AgentProgress {
        guard message.tracksAgentProgress else { return .acknowledged }
        if message.observedWorkingAfterSend {
            switch agentStatus {
            case .working:
                return .working
            case .done, .idle:
                return .done
            default:
                break
            }
        } else if !message.agentWasWorkingAtSend,
            message.statusRevisionAtSend != statusRevision,
            agentStatus == .done
        {
            // The status stream keeps only the newest event. A fast
            // working-to-done pair can therefore arrive as Done alone.
            return .done
        }
        return .acknowledged
    }

    private static let missingAttachMessage =
        String(localized: "The message could not be sent. Check the connection and retry.")
    private static let unsafeTextMessage =
        String(localized: "The message contains unsafe terminal control characters.")

    package func imageStagingDidBegin(operationID: UInt64) {
        imageStagingDidBegin(operationID: operationID, kind: .image)
    }

    package func imageStagingDidBegin(operationID: UInt64, kind: ComposerImageAttachment.MediaKind) {
        if let queuedID = startingQueuedAttachmentID,
            let index = imageAttachments.firstIndex(where: { $0.id == queuedID })
        {
            startingQueuedAttachmentID = nil
            queuedImageSelections[queuedID] = nil
            queuedVideoSelections[queuedID] = nil
            activeImageOperations[operationID] = queuedID
            imageAttachments[index].phase = .preparing
            return
        }
        startingQueuedAttachmentID = nil
        let id = UUID()
        activeImageOperations[operationID] = id
        imageAttachments.append(ComposerImageAttachment(id: id, kind: kind, preview: nil, phase: .preparing))
    }

    package func imageStagingDidPrepare(
        operationID: UInt64,
        preview: ComposerImageAttachment.Preview,
        progress: AttachmentStageProgress
    ) {
        guard let attachmentID = activeImageOperations[operationID],
            let index = imageAttachments.firstIndex(where: { $0.id == attachmentID })
        else { return }
        imageAttachments[index].preview = preview
        imageAttachments[index].phase = .uploading(progress)
    }

    package func imageStagingDidUpdatePreview(
        operationID: UInt64,
        fileURL: URL,
        preview: ComposerImageAttachment.Preview
    ) {
        if let attachmentID = activeImageOperations[operationID],
            let index = imageAttachments.firstIndex(where: { $0.id == attachmentID })
        {
            imageAttachments[index].preview = preview
            return
        }
        if let index = imageAttachments.firstIndex(where: { $0.preview?.fileURL == fileURL }) {
            imageAttachments[index].preview = preview
            return
        }
        for owner in parkedDrafts.keys {
            guard var parked = parkedDrafts[owner] else { continue }
            var changed = false
            for index in parked.attachments.indices where parked.attachments[index].preview?.fileURL == fileURL {
                parked.attachments[index].preview = preview
                changed = true
            }
            if changed {
                parkedDrafts[owner] = parked
            }
        }
        if let index = stashedDraft?.attachments.firstIndex(where: { $0.preview?.fileURL == fileURL }) {
            stashedDraft?.attachments[index].preview = preview
        }
        for messageIndex in messages.indices {
            for attachmentIndex in messages[messageIndex].stagedImages.indices
                where messages[messageIndex].stagedImages[attachmentIndex].preview?.fileURL == fileURL
            {
                messages[messageIndex].stagedImages[attachmentIndex].preview = preview
            }
        }
    }

    package func imageStagingDidProgress(operationID: UInt64, progress: AttachmentStageProgress) {
        guard let attachmentID = activeImageOperations[operationID],
            let index = imageAttachments.firstIndex(where: { $0.id == attachmentID })
        else { return }
        imageAttachments[index].phase = .uploading(progress)
    }

    package func imageStagingDidComplete(
        operationID: UInt64,
        path: String,
        preview: ComposerImageAttachment.Preview?
    ) {
        retainLocalPreview(preview)
        if let attachmentID = activeImageOperations.removeValue(forKey: operationID),
            let index = imageAttachments.firstIndex(where: { $0.id == attachmentID })
        {
            claimedPrefetchIDs.remove(attachmentID)
            if let preview {
                imageAttachments[index].preview = preview
            }
            imageAttachments[index].phase = .ready(path: path)
        } else if !isTearingDownImages {
            imageAttachments.append(
                ComposerImageAttachment(id: UUID(), preview: preview, phase: .ready(path: path)))
        } else {
            releaseLocalPreviewIfUnreferenced(preview)
        }
        notice = nil
    }

    package func imageStagingDidFail(
        operationID: UInt64,
        failure: ComposerStagingStore.Failure,
        preview: ComposerImageAttachment.Preview?
    ) {
        guard let attachmentID = activeImageOperations[operationID],
            let index = imageAttachments.firstIndex(where: { $0.id == attachmentID })
        else { return }
        if failure.isRetryable, let preview {
            imageAttachments[index].preview = preview
            imageAttachments[index].phase = .failed(
                message: failure.message,
                isRetryable: true)
            return
        }
        activeImageOperations[operationID] = nil
        claimedPrefetchIDs.remove(attachmentID)
        let removed = imageAttachments.remove(at: index)
        releaseLocalPreviewIfUnreferenced(removed.preview)
    }

    package func imageStagingDidCancel(operationID: UInt64) {
        if let attachmentID = activeImageOperations.removeValue(forKey: operationID),
            let index = imageAttachments.firstIndex(where: { $0.id == attachmentID })
        {
            claimedPrefetchIDs.remove(attachmentID)
            let removed = imageAttachments.remove(at: index)
            releaseLocalPreviewIfUnreferenced(removed.preview)
        }
    }

    package func imageStagingDidDismiss(operationID: UInt64) {
        if let attachmentID = activeImageOperations.removeValue(forKey: operationID),
            let index = imageAttachments.firstIndex(where: { $0.id == attachmentID })
        {
            claimedPrefetchIDs.remove(attachmentID)
            let removed = imageAttachments.remove(at: index)
            releaseLocalPreviewIfUnreferenced(removed.preview)
        }
    }

    package func stagingDidSettle() {
        startNextQueuedImageIfNeeded()
        if tracksDraftSession { bindChatDraft(to: draftForeground) }
    }

    private func enqueueQueuedSelection(_ selection: any ImageSelection) {
        let id = UUID()
        queuedImageSelections[id] = selection
        imageAttachments.append(ComposerImageAttachment(id: id, preview: nil, phase: .queued))
    }

    private func enqueueQueuedFile(_ selection: any FileSelection) {
        if let cleanupURL = selection.cleanupURL {
            _ = retainedInboxURLs.withLock { $0.insert(cleanupURL) }
        }
        if selection.isVideo {
            let id = UUID()
            queuedVideoSelections[id] = selection
            imageAttachments.append(ComposerImageAttachment(id: id, kind: .video, preview: nil, phase: .queued))
        } else {
            queuedFileSelections.append(selection)
        }
    }

    private func startNextQueuedImageIfNeeded() {
        guard let staging, !isTearingDownImages else { return }
        guard activeImageOperations.isEmpty else {
            prefetchQueuedAttachmentsIfNeeded()
            return
        }
        switch staging.state {
        case .idle, .completed:
            break
        case .failed, .backgroundInterrupted:
            return
        case .preparing, .uploading:
            prefetchQueuedAttachmentsIfNeeded()
            return
        }
        if let next = imageAttachments.first(where: { $0.phase == .queued }) {
            let medium: ComposerStagingStore.Medium = next.kind == .image ? .image : .file
            if let result = prefetchedPayloads.removeValue(forKey: next.id) {
                if case .success(let payload) = result {
                    _ = retainedPrefetchURLs.withLock { $0.remove(payload.fileURL) }
                }
                startingQueuedAttachmentID = next.id
                if staging.beginPrefetched(
                    result,
                    medium: medium,
                    pillKind: next.kind,
                    insertPathIntoComposer: false) == nil
                {
                    startingQueuedAttachmentID = nil
                    prefetchedPayloads[next.id] = result
                    if case .success(let payload) = result {
                        _ = retainedPrefetchURLs.withLock { $0.insert(payload.fileURL) }
                    }
                } else if case .success = result {
                    prefetchQueuedAttachmentsIfNeeded()
                }
                return
            }
            if let work = prefetchWork.removeValue(forKey: next.id) {
                prefetchWatchers.removeValue(forKey: next.id)?.cancel()
                claimedPrefetchIDs.insert(next.id)
                let claimedVideoCleanupURL = queuedVideoSelections[next.id]?.cleanupURL
                if let claimedVideoCleanupURL {
                    _ = retainedInboxURLs.withLock { $0.remove(claimedVideoCleanupURL) }
                }
                startingQueuedAttachmentID = next.id
                if staging.beginPrefetching(
                    work,
                    medium: medium,
                    pillKind: next.kind,
                    insertPathIntoComposer: false) == nil
                {
                    claimedPrefetchIDs.remove(next.id)
                    startingQueuedAttachmentID = nil
                    if let claimedVideoCleanupURL {
                        _ = retainedInboxURLs.withLock { $0.insert(claimedVideoCleanupURL) }
                    }
                    prefetchWork[next.id] = work
                    prefetchWatchers[next.id] = makePrefetchWatcher(id: next.id, work: work)
                } else {
                    prefetchQueuedAttachmentsIfNeeded()
                }
                return
            }
            if let selection = queuedImageSelections[next.id] {
                startingQueuedAttachmentID = next.id
                if staging.begin(.photo(selection), insertPathIntoComposer: false) == nil {
                    startingQueuedAttachmentID = nil
                } else {
                    prefetchQueuedAttachmentsIfNeeded()
                }
                return
            }
            if let video = queuedVideoSelections[next.id] {
                startingQueuedAttachmentID = next.id
                if let cleanupURL = video.cleanupURL {
                    _ = retainedInboxURLs.withLock { $0.remove(cleanupURL) }
                }
                if staging.begin(.fileSelection(video), insertPathIntoComposer: false) == nil {
                    startingQueuedAttachmentID = nil
                    if let cleanupURL = video.cleanupURL {
                        _ = retainedInboxURLs.withLock { $0.insert(cleanupURL) }
                    }
                } else {
                    prefetchQueuedAttachmentsIfNeeded()
                }
                return
            }
        }
        if !queuedFileSelections.isEmpty {
            let nextFile = queuedFileSelections.removeFirst()
            if let cleanupURL = nextFile.cleanupURL {
                _ = retainedInboxURLs.withLock { $0.remove(cleanupURL) }
            }
            if staging.begin(.fileSelection(nextFile)) == nil {
                nextFile.discard()
            }
        }
    }

    private func prefetchQueuedAttachmentsIfNeeded() {
        guard let staging, !isTearingDownImages else { return }
        switch staging.state {
        case .idle, .completed, .preparing, .uploading:
            break
        case .failed, .backgroundInterrupted:
            return
        }
        var activeOrReadyCount = prefetchWork.count + prefetchedPayloads.count
        guard activeOrReadyCount < Self.maximumPrefetchCount else { return }

        for attachment in imageAttachments where attachment.phase == .queued {
            guard activeOrReadyCount < Self.maximumPrefetchCount else { break }
            let id = attachment.id
            guard prefetchWork[id] == nil, prefetchedPayloads[id] == nil else { continue }

            let source: ComposerStagingStore.Source
            if let imageSelection = queuedImageSelections[id] {
                source = .photo(imageSelection)
            } else if let videoSelection = queuedVideoSelections[id], videoSelection.cleanupURL == nil {
                source = .fileSelection(videoSelection)
            } else {
                continue
            }

            let work = staging.startPrefetch(source)
            prefetchWork[id] = work
            prefetchWatchers[id] = makePrefetchWatcher(id: id, work: work)
            activeOrReadyCount += 1
        }
    }

    private func makePrefetchWatcher(
        id: UUID,
        work: Task<ComposerStagingStore.PreparedPayload, any Error>
    ) -> Task<Void, Never> {
        Task { [weak self] in
            let result = await work.result
            guard !Task.isCancelled else { return }
            guard let self else {
                if case .success(let payload) = result {
                    try? payload.remove()
                }
                return
            }
            self.prefetchDidFinish(id: id, result: result)
        }
    }

    private func prefetchDidFinish(
        id: UUID,
        result: Result<ComposerStagingStore.PreparedPayload, any Error>
    ) {
        guard !Task.isCancelled else { return }
        if claimedPrefetchIDs.remove(id) != nil {
            prefetchWatchers.removeValue(forKey: id)
            return
        }
        prefetchWatchers.removeValue(forKey: id)
        guard prefetchWork.removeValue(forKey: id) != nil else {
            return
        }
        guard !isTearingDownImages,
            let index = imageAttachments.firstIndex(where: { $0.id == id && $0.phase == .queued })
        else {
            if case .success(let payload) = result {
                try? payload.remove()
            }
            return
        }
        if case .failure(let error) = result, error is CancellationError {
            return
        }
        queuedImageSelections[id] = nil
        if let video = queuedVideoSelections.removeValue(forKey: id),
            let cleanupURL = video.cleanupURL
        {
            _ = retainedInboxURLs.withLock { $0.remove(cleanupURL) }
        }
        prefetchedPayloads[id] = result
        if case .success(let payload) = result {
            let fileURL = payload.fileURL
            _ = retainedPrefetchURLs.withLock { $0.insert(fileURL) }
            if imageAttachments[index].kind == .image, let preview = payload.imagePreview {
                imageAttachments[index].preview = preview
            }
        }
    }

    private func discardPrefetch(for id: UUID) {
        prefetchWatchers.removeValue(forKey: id)?.cancel()
        if let work = prefetchWork.removeValue(forKey: id) {
            Self.cancelAndCleanupPrefetch(work)
        }
        if let result = prefetchedPayloads.removeValue(forKey: id),
            case .success(let payload) = result
        {
            _ = retainedPrefetchURLs.withLock { $0.remove(payload.fileURL) }
            try? payload.remove()
        }
        claimedPrefetchIDs.remove(id)
    }

    private func discardAllPrefetches() {
        let watchers = Array(prefetchWatchers.values)
        prefetchWatchers.removeAll()
        for watcher in watchers {
            watcher.cancel()
        }
        let works = Array(prefetchWork.values)
        prefetchWork.removeAll()
        for work in works {
            Self.cancelAndCleanupPrefetch(work)
        }
        let results = Array(prefetchedPayloads.values)
        prefetchedPayloads.removeAll()
        for result in results {
            if case .success(let payload) = result {
                _ = retainedPrefetchURLs.withLock { $0.remove(payload.fileURL) }
                try? payload.remove()
            }
        }
        claimedPrefetchIDs.removeAll()
    }

    private nonisolated static func cancelAndCleanupPrefetch(
        _ work: Task<ComposerStagingStore.PreparedPayload, any Error>
    ) {
        work.cancel()
        Task.detached(priority: .utility) {
            if case .success(let payload) = await work.result {
                try? payload.remove()
            }
        }
    }

    private func retainLocalPreview(_ preview: ComposerImageAttachment.Preview?) {
        guard let url = preview?.fileURL else { return }
        _ = retainedPreviewURLs.withLock { $0.insert(url) }
    }

    private func releaseStagedImages(ofMessageAt index: Int) {
        let released = messages[index].stagedImages
        guard !released.isEmpty else { return }
        messages[index].stagedImages = []
        for attachment in released {
            releaseLocalPreviewIfUnreferenced(attachment.preview)
        }
    }

    private func releaseLocalPreviewIfUnreferenced(_ preview: ComposerImageAttachment.Preview?) {
        guard let preview else { return }
        let url = preview.fileURL
        let stillReferencedInDraft = imageAttachments.contains { $0.preview?.fileURL == url }
            || parkedDrafts.values.contains { $0.attachments.contains { $0.preview?.fileURL == url } }
            || (stashedDraft?.attachments.contains { $0.preview?.fileURL == url } ?? false)
        let stillReferencedInMessages = messages.contains { message in
            message.stagedImages.contains { $0.preview?.fileURL == url }
        }
        guard !stillReferencedInDraft, !stillReferencedInMessages else { return }
        staging?.cancelVideoPreview(for: url)
        let removedFromTracking = retainedPreviewURLs.withLock { $0.remove(url) != nil }
        if removedFromTracking {
            preview.removeLocalFile()
        }
    }

    private static func clamped(_ range: NSRange, to text: String) -> NSRange {
        let length = (text as NSString).length
        guard range.location != NSNotFound else {
            return NSRange(location: length, length: 0)
        }
        let location = min(max(range.location, 0), length)
        let remaining = length - location
        let clampedLength = min(max(range.length, 0), remaining)
        return NSRange(location: location, length: clampedLength)
    }

    package static func message(for error: any Error) -> String {
        switch error {
        case TransportError.sshUnreachable:
            String(localized: "The Host is not connected. Check the connection and retry.")
        case TransportError.timedOut:
            String(localized: "The Host did not answer. Check the connection and retry.")
        case let error as HerdrAPIError:
            String(localized: "Herdr rejected the message: \(error.message)")
        case let error as TransportError:
            error.presentation.message
        default:
            missingAttachMessage
        }
    }
}

extension AgentComposerSession {
    package func end() {
        leaveStaging()
        composer.end()
        sideQuestion.end()
    }
}
