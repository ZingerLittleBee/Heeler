import Foundation
import Observation
import HeelerCore
import HeelerChatCore

/// Chat's answer to herdr's Blocked (ADR 0024): the dialog on the Agent's
/// screen as a native card, answered with keys.
///
/// The screen decides everything a card offers. While Chat shows a Blocked
/// Agent the store reads it every second, and also an idle Claude whose
/// AskUserQuestion call is open (see `readsIdleQuestion`) or that has just
/// turned idle or come on screen idle (`readsIdleOnce`), an idle
/// Antigravity CLI with a call that asks the user open
/// (`readsIdleGatedCall`) or that herdr has just moved from Working to idle
/// (`readsIdleOnce`), an idle Codex or Antigravity CLI that has
/// reported no session (`readsIdleTrust`), and an Antigravity CLI without
/// a session that herdr has no status for (`readsUnknownTrust`). An action reads it
/// again first and sends nothing if the dialog changed, waits until the
/// dialog has shown for a moment, sends the plan's keys while checking
/// each of its expectations, then watches for the effect. Nothing is ever
/// resent: a dialog that does not respond keeps its answers off until the
/// screen shows something else or the transcript shows the answer took.
@MainActor
@Observable
package final class BlockedCardStore {
    package struct Timing: Sendable {
        package var watchInterval: Duration = .seconds(1)
        /// Between reads while an action checks its steps and effect.
        package var pollInterval: Duration = .milliseconds(150)
        package var expectationWindow: Duration = .milliseconds(1_500)
        package var confirmationWindow: Duration = .seconds(3)
        /// How long a dialog must have shown before the first key: a key
        /// sent as the dialog draws can land on the screen before it.
        package var grace: Duration = .milliseconds(150)
        /// Oh My Pi ignores ctrl+q for 500 ms after drawing an approval.
        /// That time starts before Heeler first sees the panel, so waiting
        /// this long from then is conservative.
        package var approvalArm: Duration = .milliseconds(650)
        /// How long the Agent may be Blocked with no dialog on screen before
        /// the card says it can't read one. herdr reports Blocked a moment
        /// before the program draws its dialog, and a moment after an
        /// answer removed it.
        package var unreadableAfter: Duration = .seconds(2)
        /// How long the reading sign may stand in the Composer's place for
        /// an Antigravity CLI herdr has no status for: past it the Composer
        /// comes back while the read goes on.
        package var firstUnknownRead: Duration = .seconds(5)
        package var requestInterval: Duration = .seconds(3)
        package var claudeDismissalWindow: Duration = .seconds(5)

        package init() {}
    }

    package enum Content: Equatable {
        case none
        case card(BlockedCard)
        /// Something dialog-like the parsers could not name or trust: its
        /// rows verbatim, with a button per numbered option.
        case generic(GenericDialogExcerpt)
        /// herdr reports the Agent Blocked, but its screen shows nothing
        /// Heeler recognizes as a dialog.
        case unreadable
    }

    package enum Progress: Equatable {
        case ready
        /// Keys are going out; every control waits.
        case acting
        /// The keys went out and the Agent has not shown their effect. Only
        /// Stop acts until a read shows another screen or a waiting call
        /// resolves (on Grok Build, one the card could be answering starts
        /// or resolves): the keys may still land.
        case unconfirmed
    }

    package let program: ChatProgram
    package private(set) var content: Content = .none
    /// What the `.unreadable` card says in place of its sentence and key
    /// pad, for a program whose prompt would act on the pad's keys (see
    /// `ChatProgram.offersKeysWhenBlockedWithoutDialog`). nil keeps both.
    package private(set) var unreadableNote: String?
    @MainActor @Observable
    package final class DroidRevision {
        package let session: String
        package var text = ""
        package var isSending = false
        package var outcomeUnknown = false
        package var notice: String?
        package init(session: String) { self.session = session }
    }
    @ObservationIgnored private var waitingForms: Set<String> = []
    @ObservationIgnored private var unreachableForms: Set<String> = []
    package var droidRevision: DroidRevision?
    @ObservationIgnored package var unsentAnswers: UnsentText?
    @ObservationIgnored package var onRecoverUnsentAnswer: (@MainActor (String) -> Void)?

    private func recoverUnsentAnswers(excluding activeFingerprint: String? = nil) {
        guard let unsentAnswers, let onRecoverUnsentAnswer else { return }
        let recovered = unsentAnswers.takeAnswers(otherThan: activeFingerprint)
        guard !recovered.isEmpty else { return }
        onRecoverUnsentAnswer(recovered.joined(separator: "\n\n"))
    }

    package func typedAnswer(field: Int, on card: BlockedCard) -> String {
        unsentAnswers?.answer(to: card.dialog.fingerprint.value, field: field) ?? ""
    }

    package func keepTypedAnswer(_ text: String, field: Int, on card: BlockedCard) {
        unsentAnswers?.keepAnswer(text, to: card.dialog.fingerprint.value, field: field)
    }
    @ObservationIgnored private var terminalPreamble: String?
    @ObservationIgnored private var recentProse: [String] = []
    @ObservationIgnored private var lastEntryID: ChatEntryID?
    @ObservationIgnored private var preambleAnchor: ChatEntryID?
    @ObservationIgnored private var preambleGeneration: Int?
    @ObservationIgnored package private(set) var preambleRead: Task<Void, Never>?
    package private(set) var droidStartupStep: String?
    package private(set) var droidHooksDisabled = false
    package private(set) var progress: Progress = .ready
    /// Why the last action sent nothing or stopped part way.
    package private(set) var notice: String?
    package private(set) var closedPromptNotice: String?
    package private(set) var autoBlock: AutoBlockDeadline?
    @ObservationIgnored private var autoBlockSeen: ContinuousClock.Instant?
    @ObservationIgnored private var answeredGeneration: Int?
    /// Bumped when an answer hands the turn back to the user (a Codex
    /// decline or interrupt), so Chat focuses its Composer.
    package private(set) var composerFocusRequest = 0
    /// Confirmed answers the transcript can't show, for the timeline.
    package private(set) var history = BlockedHistory()
    /// Folded to a bar; a new dialog unfolds it.
    package var isCollapsed = false
    @ObservationIgnored private var keptDraft: (generation: Int, draft: QuestionFormDraft)?
    @ObservationIgnored private var keptSelection: (generation: Int, ordinals: Set<Int>)?

    package func formDraft(for form: QuestionForm) -> QuestionFormDraft? {
        guard let keptDraft, keptDraft.generation == dialogGeneration, keptDraft.draft.form == form else {
            return nil
        }
        return keptDraft.draft
    }

    package func keepFormDraft(_ draft: QuestionFormDraft, on card: BlockedCard) {
        keptDraft = (dialogGeneration, draft)
        for index in draft.form.questions.indices {
            keepTypedAnswer(draft.persistedText(at: index), field: index, on: card)
        }
    }

    package func checkedSelection() -> Set<Int>? {
        keptSelection?.generation == dialogGeneration ? keptSelection?.ordinals : nil
    }

    package func keepCheckedSelection(_ ordinals: Set<Int>) {
        keptSelection = (dialogGeneration, ordinals)
    }
    /// Bumped when another dialog shows, and not when the same one's focus
    /// moves, which on OpenCode swaps a permission's lines for its rule's.
    /// The card's identity, so a note or choice made on one dialog's card
    /// never carries to the next.
    /// A Rex card can show the terminal's current prompt beside an older
    /// manually selected conversation. Keep the displayed session with it.
    package typealias RexSessionCheck = (sessionID: String, verify: ChatSessionInputCheck)
    @ObservationIgnored package var captureSessionCheck: (@MainActor () -> RexSessionCheck?)?
    @ObservationIgnored package var agyConversation: (@MainActor () -> String?)?
    @ObservationIgnored package var isAwaitingRexSessionCheck: (@MainActor () -> Bool)?
    @ObservationIgnored package var isOnNativeWindows: @MainActor () -> Bool = { false }
    /// Rex's live, fully read record.
    @ObservationIgnored package var readRexRequests: (@MainActor () async -> [ChatPendingRequest]?)?
    @ObservationIgnored package var readRexRecordEnd: (@MainActor () async -> UInt64?)?
    private enum RexAnswerKey: Hashable {
        case call(String)
        case scriptStep(String, dialog: String)
        case recordEnd(UInt64, dialog: String?)
        case beforeConversation
    }
    @ObservationIgnored private var rexRecordEnd: UInt64?
    @ObservationIgnored private var displayedRexKey: RexAnswerKey?
    @ObservationIgnored private var actingRexCard: BlockedCard?
    @ObservationIgnored private var answeredRexKeys: [String: Set<RexAnswerKey>] = [:]
    @ObservationIgnored private var shownSessionCheck: RexSessionCheck?
    @ObservationIgnored private var actingSessionCheck: RexSessionCheck?
    @ObservationIgnored private var inputConversationGeneration = 0

    package func displayedInputSessionChanged() {
        guard captureSessionCheck != nil else { return }
        inputConversationGeneration += 1
        consecutiveCleanIdleReads = 0
        firstSeen = nil
        shownSessionCheck = nil
        if progress != .acting { clear() }
        if progress != .acting, isVisible, !isSuspended, readsScreen {
            stopWatching()
            updateWatching()
        }
    }

    package private(set) var dialogGeneration = 0

    /// Whether Stop acts: also after an answer that showed no effect, as a
    /// way out of a dialog that keeps the card waiting.
    package var canStop: Bool { readRexRequests == nil ? progress != .acting : progress == .ready }

    /// Whether the card takes the Composer's place: while it shows, and
    /// while herdr reports Blocked before a read has decided it, when the
    /// card's place shows that Chat is reading. A Blocked Agent takes no
    /// message, and its dialog is one read away. So is the trust prompt of
    /// an Antigravity CLI herdr has no status for, until the first read
    /// (`readsUnknownTrust`). An idle Agent read for a dialog keeps the
    /// Composer until a card shows: most of those reads find none. Nor does
    /// a Blocked one whose answer just handed the turn back
    /// (`answerHandedTurnBack`).
    package var replacesComposer: Bool {
        content != .none || (activity == .blocked && !answerHandedTurnBack) || awaitsFirstUnknownRead
    }

    @ObservationIgnored private let io: BlockedScreenIO
    @ObservationIgnored private let timing = Timing()
    @ObservationIgnored private let clock: BlockedCardClock
    private var activity: ChatAgentActivity = .unknown
    /// An answer that hands the turn back (a decline or Esc) took its dialog
    /// off the screen. herdr can report Blocked a moment longer, so the
    /// Composer comes back with that read rather than herdr's next status,
    /// and the focus the answer asks for lands on it. The next status ends
    /// it, and so does another card.
    private var answerHandedTurnBack = false
    package private(set) var confirmedAnswerCount = 0
    @ObservationIgnored private var leftBlockedSinceAnswer = false
    @ObservationIgnored private var blockedReenteredSinceAnswer = false
    /// An idle Agent read once for a dialog herdr reports idle on, and on
    /// while a read names one. The next status change ends it, and so does
    /// a read that names no dialog, or one that fails before any shows.
    ///
    /// An Antigravity CLI that herdr has just moved from Working to idle,
    /// before the transcript shows its call (`readsIdleGatedCall`).
    ///
    /// A Claude that herdr has just moved to idle, or that Chat comes to
    /// show idle. herdr 0.9.5 reports Claude Code 2.1.330 idle on a
    /// question with previews once its footer wraps, as on a phone's grid,
    /// and Claude Code 2.1.330 writes a call only once it is answered, so
    /// no open call stands in for Blocked there (`readsIdleQuestion`).
    @ObservationIgnored private var readsIdleOnce = false
    /// See `readsUnknownTrust`: set as an Antigravity CLI comes to be read
    /// for its trust prompt with no status, and ended by the first read,
    /// whatever it found or if it failed, by `Timing.firstUnknownRead`, and
    /// once the Agent has a status or a session.
    private var awaitsFirstUnknownRead = false
    @ObservationIgnored private var firstUnknownReadLimit: Task<Void, Never>?
    @ObservationIgnored private var awaitingSession = false
    @ObservationIgnored private var pendingRequests: [ChatPendingRequest] = []
    private enum DismissedClaudeRequest: Equatable {
        case dialog(BlockedDialog)
        case bash
    }
    private struct PendingClaudeDismissal: Equatable {
        let request: DismissedClaudeRequest
        let at: ContinuousClock.Instant
    }
    @ObservationIgnored private var answeredRequests: Set<String> = []
    @ObservationIgnored private var dismissedRequestRecords: [String: ChatPendingRequest] = [:]
    @ObservationIgnored private var startedRequests: Set<String> = []
    @ObservationIgnored private var pendingClaudeDismissal: PendingClaudeDismissal?
    @ObservationIgnored private var dismissedClaudeInCurrentBlock = false
    @ObservationIgnored private var lastRequestRead: ContinuousClock.Instant?
    @ObservationIgnored private var requestEpoch = 0
    @ObservationIgnored private var piCallsWithoutCard: Set<String> = []
    @ObservationIgnored private var latestTurnOpenCallIDs: Set<ChatEntryID> = []
    @ObservationIgnored private var consecutiveCleanIdleReads = 0
    /// Antigravity CLI permission calls a confirmed answer went to, until
    /// the transcript resolves them. agy writes a call's result only once
    /// it has run, and can draw the next dialog before Chat reads that
    /// result: a second edit of the same file would match the answered
    /// call first. The answer took the dialog, so even one just like it
    /// is the next call's.
    @ObservationIgnored private var answeredCalls: Set<String> = []
    /// The Antigravity CLI permission each open call's card showed, by
    /// call: until the transcript resolves it, the call matches only a
    /// read of that dialog. A dialog answered in the terminal or another
    /// client, or dismissed there, leaves its call open just as a card's
    /// answer does (`answeredCalls`), and the next dialog for the same file
    /// or command must not take it. A read that fails, or shows no dialog
    /// or one Heeler can't read, changes nothing, and the dialog read
    /// again, resized or with a line cut, keeps its call
    /// (`BlockedRequestMatch.agyMayShowOneDialog`). After an answer
    /// elsewhere, a next dialog just like the answered one still goes to
    /// its call: the screen can't tell them apart.
    @ObservationIgnored private var shownDialogs: [String: BlockedDialog] = [:]
    /// Why the newest turn failed, for a program whose card explains a
    /// block without a dialog.
    @ObservationIgnored private var latestFailure: String?
    @ObservationIgnored private var resolvedToolUseIDs: Set<String> = []
    /// Calls the transcript shows past their approval: running or resolved.
    @ObservationIgnored private var startedToolUseIDs: Set<String> = []
    /// The calls that waited for approval when an action's keys went out,
    /// on Grok Build only those the card could be answering (see
    /// `waitingCalls(answering:)`).
    @ObservationIgnored private var waitingWhenSent: Set<String> = []
    @ObservationIgnored private var isVisible = false
    @ObservationIgnored private var isSuspended = false
    @ObservationIgnored private var watcher: Task<Void, Never>?
    @ObservationIgnored private var watchSleep: Task<Void, Never>?
    @ObservationIgnored private var watchingScreen = false
    @ObservationIgnored private var pendingWatchWake = false
    /// The dialog an answer showed no effect on, while it stays on screen.
    @ObservationIgnored private var unconfirmedFingerprint: DialogFingerprint?
    /// The dialog on screen and when it first showed.
    @ObservationIgnored private var firstSeen: (fingerprint: DialogFingerprint, at: ContinuousClock.Instant)?
    /// A dialog an action gave up on part way, shown as the generic card
    /// until another dialog replaces it.
    @ObservationIgnored private var degraded: (fingerprint: DialogFingerprint, reason: String)?
    /// Since when a screen without a dialog may be Blocked for a reason
    /// the card can't read: Blocked starting, or an answer taking effect.
    @ObservationIgnored private var quietSince: ContinuousClock.Instant?

    package init(program: ChatProgram, io: BlockedScreenIO, clock: BlockedCardClock = .live) {
        self.program = program
        self.io = io
        self.clock = clock
    }

    // MARK: Inputs

    /// A Chat view shows the Agent: watch it while it is Blocked, while an
    /// idle Claude has an open AskUserQuestion call or an idle Antigravity
    /// CLI an open call that asks the user, or while an idle Codex or
    /// Antigravity CLI, or an agy without a status, awaits its session. An
    /// idle Claude is read once (`readsIdleOnce`).
    package func show() {
        isVisible = true
        consecutiveCleanIdleReads = 0
        if program == .claude, activity == .idle, content == .none { readsIdleOnce = true }
        updateWatching()
        if activity != .unknown, !readsScreen, !replacesComposer {
            recoverUnsentAnswers(excluding: nil)
        }
    }

    package func hide() {
        isVisible = false
        if pendingClaudeDismissal?.request == .bash { pendingClaudeDismissal = nil }
        updateWatching()
    }

    package func suspend() {
        isSuspended = true
        if pendingClaudeDismissal?.request == .bash { pendingClaudeDismissal = nil }
        updateWatching()
    }

    package func resume() {
        isSuspended = false
        consecutiveCleanIdleReads = 0
        updateWatching()
    }

    /// The Agent or its Host is gone.
    package func end() {
        requestEpoch += 1
        answeredRequests.removeAll()
        dismissedRequestRecords.removeAll()
        startedRequests.removeAll()
        pendingClaudeDismissal = nil
        dismissedClaudeInCurrentBlock = false
        isVisible = false
        updateWatching()
        clear()
        endFirstUnknownRead()
    }

    /// herdr's latest status. Leaving Blocked clears the card unless an
    /// action is still checking its effect, or an idle Claude still has an
    /// open AskUserQuestion call (an idle Antigravity CLI a call that asks
    /// the user). A Claude turning idle keeps a dialog's card for the read
    /// that says whether the dialog is still there (`readsIdleOnce`), as
    /// when a narrower screen wraps its footer, and nothing else.
    package func update(activity: ChatAgentActivity) {
        guard activity != self.activity else { return }
        consecutiveCleanIdleReads = 0
        let previous = self.activity
        let readUnknown = readsUnknownTrust
        let previousCard: BlockedCard? =
            if case .card(let card) = content, !card.takesRequest { card } else { nil }
        let wasHoldingRequest = holdsRequestCard
        self.activity = activity
        if activity != .blocked {
            leftBlockedSinceAnswer = true
        } else if leftBlockedSinceAnswer {
            blockedReenteredSinceAnswer = true
        }
        if answerHandedTurnBack { answerHandedTurnBack = false }
        readsIdleOnce =
            switch program {
            case .agy: previous == .working && activity == .idle
            case .claude: activity == .idle
            default: false
            }
        if activity == .blocked {
            quietSince = clock.now()
            dismissedClaudeInCurrentBlock = false
            pendingClaudeDismissal = nil
        } else if activity == .idle {
            pendingClaudeDismissal = nil
        }
        if program == .claude, io.readRequests != nil, previous == .blocked, activity == .working, !wasHoldingRequest {
            if let previousCard {
                if previousCard.dialog.kind == .claudeBash {
                    noteClaudeDismissal(.dialog(previousCard.dialog))
                }
            } else if isVisible, !isSuspended, !dismissedClaudeInCurrentBlock {
                noteClaudeDismissal(.bash)
            }
        }
        if progress != .acting {
            if !readsScreen, !holdsRequestCard {
                let ranOut = activity != .unknown && autoBlockRanOut
                clear(recoveringUnsentAnswers: activity != .unknown)
                if ranOut { closedPromptNotice = Self.autoBlockedMessage }
            } else if program == .claude, activity == .idle, !showsCard {
                clear()
            }
        }
        noteUnknownTrust(wasRead: readUnknown)
        updateWatching()
    }

    /// The conversation as last read: requests a card can match, and calls
    /// whose results confirm an answer or, on Grok Build, whose starts show
    /// it took.
    package func update(transcript: ChatTranscript, recordEnd: UInt64? = nil) {
        let previousPending = pendingRequests
        let waiting = Set(pendingRequests.compactMap(\.callID))
        pendingRequests = transcript.pendingRequests
        let prose = transcript.entries.suffix(20).compactMap { entry -> String? in
            switch entry.content {
            case .assistant(let message): message.text
            case .reasoning(let reasoning): reasoning.text
            default: nil
            }
        }
        recentProse = prose
        lastEntryID = transcript.entries.last?.id
        if terminalPreamble != nil, !showsQuestionCard, lastEntryID != preambleAnchor {
            terminalPreamble = nil
        }
        publishPreamble()
        rexRecordEnd = recordEnd
        let openCalls = Set(pendingRequests.compactMap(\.callID))
        if openCalls != waiting { consecutiveCleanIdleReads = 0 }
        if let lastUserIndex = transcript.entries.lastIndex(where: {
            if case .user = $0.content { return true }
            return false
        }) {
            latestTurnOpenCallIDs = Set(transcript.entries[lastUserIndex...].map(\.id))
        } else {
            latestTurnOpenCallIDs = Set(transcript.entries.map(\.id))
        }
        answeredCalls.formIntersection(openCalls)
        shownDialogs = shownDialogs.filter { openCalls.contains($0.key) }
        if !program.offersKeysWhenBlockedWithoutDialog { latestFailure = Self.latestFailure(in: transcript) }
        var resolved: Set<String> = []
        var started: Set<String> = []
        for entry in transcript.entries {
            switch entry.content {
            case .tool(let tool):
                if let id = tool.callID, !Self.isOpen(tool.status) { resolved.insert(id) }
                if let id = tool.callID, tool.status != .awaitingApproval { started.insert(id) }
            case .plan(let plan):
                if let id = plan.callID, !Self.isOpen(plan.status) { resolved.insert(id) }
            default:
                break
            }
        }
        // A request is open whatever its row says: Antigravity CLI offers
        // every call without a result, and an idle agy's command row reads
        // `no result` while its dialog may still be on screen.
        resolved.subtract(openCalls)
        startedToolUseIDs = started
        releaseIfAWaitingCallStarted()
        // Two identical dialogs in a row look unchanged on screen, so an
        // answer that showed no effect took once a call that waited
        // resolves. A call that only starts waiting proves nothing: the
        // transcript can catch up with the dialog answered. On Grok Build
        // the release above counts a resolved call too, and only one the
        // card could be answering: the previous card's call can resolve in
        // a late read.
        if program != .grok, progress == .unconfirmed,
            !waiting.isDisjoint(with: resolved.subtracting(resolvedToolUseIDs))
        {
            progress = .ready
            unconfirmedFingerprint = nil
        }
        resolvedToolUseIDs = resolved
        if case .card(let shown) = content, shown.takesRequest, !shown.requestIsSubagent,
            let request = shown.request,
            progress != .acting, isRequestResolvedInTranscript(request)
        {
            clear(recoveringUnsentAnswers: activity != .unknown)
        }
        // An idle Claude's question reads only while its call is open.
        if !readsScreen, !holdsRequestCard, progress != .acting, content != .none { clear(recoveringUnsentAnswers: activity != .unknown) }
        updateWatching()
        if !startedRequests.isEmpty, readsRequests, pendingRequests != previousPending {
            wakeWatcher()
        }
    }

    /// Whether herdr reports no session for the Agent yet. Codex reports
    /// one only after its first prompt.
    package func update(awaitingSession: Bool) {
        guard awaitingSession != self.awaitingSession else { return }
        consecutiveCleanIdleReads = 0
        let readUnknown = readsUnknownTrust
        self.awaitingSession = awaitingSession
        if !awaitingSession { droidStartupStep = nil; droidHooksDisabled = false }
        if !readsScreen, !holdsRequestCard, progress != .acting { clear(recoveringUnsentAnswers: activity != .unknown) }
        noteUnknownTrust(wasRead: readUnknown)
        updateWatching()
    }

    /// herdr 0.9.5 reports Claude Code 2.1.301 idle, not Blocked, on some
    /// AskUserQuestion screens: the review page, and a question with
    /// previews. An open AskUserQuestion call stands in for Blocked there.
    /// Claude Code 2.1.330 writes the call only once it is answered
    /// (`readsIdleOnce`).
    private var readsIdleQuestion: Bool {
        program == .claude && activity == .idle && pendingRequests.contains { $0.toolName == "AskUserQuestion" }
    }

    private var readsWorkingQuestion: Bool {
        program == .claude && activity == .working && pendingRequests.contains { $0.toolName == "AskUserQuestion" }
    }

    /// herdr 0.9.5 reports Antigravity CLI 1.5.3 idle, not Blocked, on its
    /// file edit and file creation dialogs, on a command's note field, on a
    /// question's `Your answer:` field, and on a multi-select page whose
    /// hint row the screen cuts. agy writes a call that asks the user as
    /// its dialog opens and its result only once answered, so an open one
    /// stands in for Blocked there. A command sent to the background has
    /// its result and keeps no card. The transcript shows the call only a
    /// poll after herdr's idle, so an agy that herdr has just moved from
    /// Working to idle is also read once (`readsIdleOnce`).
    private var readsIdleGatedCall: Bool {
        program == .agy && activity == .idle
            && pendingRequests.contains {
                AgyToolCall.userGatedTools.contains($0.toolName)
                    && (latestTurnOpenCallIDs.isEmpty || latestTurnOpenCallIDs.contains($0.entryID))
            }
    }

    /// herdr 0.9.5 reports Codex 0.165.0's folder-trust screen idle, not
    /// Blocked, once its question wraps, as on a phone's grid, and
    /// Antigravity CLI 1.5.3's at 40 columns. The screen shows before the
    /// program reports a session, so an idle Agent without one is read for
    /// that screen alone (`observe`).
    private var readsIdleTrust: Bool {
        activity == .idle && (([.codex, .agy, .pi].contains(program) && awaitingSession)
            || (program.pinsComposerToSession && pendingRequests.isEmpty))
    }

    /// herdr 0.9.5 reports a typed Antigravity CLI 1.5.3 neither idle nor
    /// Blocked for about 3 s after it draws its trust prompt, and New
    /// Agent's for a similar time. An agy awaiting its session with no
    /// status is read for that prompt alone, as `readsIdleTrust`, and its
    /// first read takes the Composer's place (`awaitsFirstUnknownRead`):
    /// Chat would hold a message there anyway, since agy shows no empty
    /// input box under the prompt.
    private var readsUnknownTrust: Bool {
        ([.agy, .pi].contains(program) || program.pinsComposerToSession) && activity == .unknown && awaitingSession
    }

    private var readsWorkingTrust: Bool {
        io.checksTrustWithStaleWorkingReport && program.pinsComposerToSession
            && activity == .working && awaitingSession && pendingRequests.isEmpty
    }

    private var openPiQuestion: ChatPendingRequest? {
        guard program == .pi, io.answerPiQuestion != nil else { return nil }
        return pendingRequests.first { request in
            request.callID.map { !piCallsWithoutCard.contains($0) } == true && PiQuestionAnswer.dialog(for: request) != nil
        }
    }

    /// Whether the screen may show a dialog the card answers.
    private var readsScreen: Bool {
        if openPiQuestion != nil { return true }
        let canReadPending = activity != .unknown
            || (program == .devin || program == .droid && isOnNativeWindows()) && !io.holdsDialogsWhileUnknown
        return (program.pinsComposerToSession && !pendingRequests.isEmpty && canReadPending) || activity == .blocked || readsIdleQuestion || readsWorkingQuestion || readsIdleGatedCall || readsIdleTrust || readsUnknownTrust
            || readsWorkingTrust || readsIdleOnce
    }

    private var readsRequests: Bool {
        AgentRequest.dialect(for: program) != nil && io.readRequests != nil && [.working, .idle, .blocked].contains(activity)
    }

    private var holdsRequestCard: Bool {
        if case .card(let card) = content { card.takesRequest } else { false }
    }

    /// Puts the reading sign in the Composer's place as an Antigravity CLI
    /// comes to be read with no status, and takes it away once it is not.
    private func noteUnknownTrust(wasRead: Bool) {
        if !readsUnknownTrust {
            endFirstUnknownRead()
        } else if !wasRead, content == .none {
            awaitsFirstUnknownRead = true
        }
    }

    /// Starts `Timing.firstUnknownRead` as the first read begins, so a read
    /// that hangs gives the Composer back while it goes on.
    private func limitFirstUnknownRead() {
        guard awaitsFirstUnknownRead, firstUnknownReadLimit == nil else { return }
        let clock = clock
        let limit = timing.firstUnknownRead
        firstUnknownReadLimit = Task { [weak self] in
            try? await clock.sleep(limit)
            guard !Task.isCancelled else { return }
            self?.endFirstUnknownRead()
        }
    }

    private func endFirstUnknownRead() {
        firstUnknownReadLimit?.cancel()
        firstUnknownReadLimit = nil
        if awaitsFirstUnknownRead { awaitsFirstUnknownRead = false }
    }

    // MARK: Actions

    /// Answers the card's dialog. After an answer that showed no effect only
    /// Stop goes until the screen changes, so a second tap is never a
    /// resend.
    package func perform(_ action: DialogAction, shownCard: BlockedCard? = nil) async {
        guard progress == .ready || (action == .dismiss && canStop), case .card(let shown) = content else { return }
        if shown.dialog.kind == .piQuestion {
            if action == .dismiss, let cancel = try? JSONSerialization.data(withJSONObject: ["cancel": true]) {
                await answerPi(cancel, on: shown, declines: true)
            }
            return
        }
        if shown.takesRequest {
            if program == .omp {
                await answerOmpRequest(action, on: shown, shownCard: shownCard)
            } else {
                await answerRequest(action, on: shown, shownCard: shownCard)
            }
            return
        }
        if let saved = shownCard?.conversationGeneration, saved != inputConversationGeneration {
            notice = Self.changedMessage
            return
        }
        if shownCard == nil || shownCard == shown, let request = AgyAnswer.request(action, on: shown.dialog),
           await answeredAgy(request, on: shown) {
            return
        }
        if shownCard == nil || shownCard == shown, let request = shown.request,
           let choice = ClaudeAnswer.choice(action, on: shown.dialog, request: request),
           await answeredClaude(choice, request, on: shown, action: action) {
            return
        }
        if program == .omp, shown.dialog.kind == .ompQuestion, shownCard == nil || shownCard == shown,
           let request = shown.request, request.questions.count == 1,
           let answer = Self.formAnswer(action, on: shown.dialog),
           await answeredForm([answer], request, on: shown, action: action) {
            return
        }
        if shownCard == nil || shownCard == shown, let choice = CodexAnswer.choice(action, on: shown.dialog),
           await answeredCodex(choice, on: shown, action: action) {
            return
        }
        guard beginRexAnswer(shown, from: shownCard) else { return }
        defer { actingRexCard = nil }
        if program.pinsComposerToSession, shownCard != shown {
            notice = Self.changedMessage
            return
        }
        if program.pinsComposerToSession {
            guard actingDroidCard == nil, shown.target != nil else { return }
            actingDroidCard = shown
        }
        defer { actingDroidCard = nil }
        if program == .droid, let command = shown.dialog.subject.command, let full = shown.request?.summary,
           command != full, DroidDialog.elidedCommand(command, matches: full) {
            progress = .acting
            notice = nil
            guard await checkDroidApprovalDetails(shown, command: full) else {
                finish(
                    notice: String(
                        localized: "Review the full command in this Droid terminal. Chat could not verify its approval details."))
                return
            }
        }
        var answered: BlockedCard?
        var answerKind: BlockedAnswerKind = .unknown
        let isConfirmed = await act(
            on: shown.dialog.fingerprint,
            pasting: (shown.dialog.fingerprint.value, 0),
            onSent: { [self] in
                switch action {
                case .focus, .openNote, .expandQuestions: break
                default:
                    keptDraft = nil
                    unsentAnswers?.forgetAnswers(to: shown.dialog.fingerprint.value)
                }
                if answerKind != .unknown { holdAnsweredRexCall() }
                await io.recordAnswer?(answerKind)
            }
        ) { observation throws(DialogPlanError) in
            guard let dialog = observation.result.dialog else { throw .unsupported(Self.changedMessage) }
            let request = matchingRequest(for: dialog)
            if readRexRequests != nil, request != shown.request || unrecordedRexEnd(for: dialog) != shown.rexRecordEnd {
                throw .unsupported(Self.changedMessage)
            }
            if program.pinsComposerToSession, observedDroidTarget != shown.target || request?.callID != shown.request?.callID { throw .unsupported(Self.changedMessage) }
            // Each program's planner decides whether the call's result
            // confirms the answer.
            let plan = try DialogActionPlanner.plan(action, for: dialog, toolUseID: request?.callID)
            answered = BlockedCard(dialog: dialog, request: request)
            answerKind = Self.answerKind(action, on: dialog, plan: plan)
            return plan
        }
        if isConfirmed, let answered {
            if Self.countsAsAnswer(action, kind: answerKind, on: answered.dialog), content == .none { noteConfirmedAnswer() }
            record(action, on: answered)
            if case .choose(let ordinal) = action, let session = shown.target?.draftID(for: program),
               (answered.dialog.kind == .droidSpec && ordinal == 5) || (answered.dialog.kind == .devinPlan && ordinal == 3) {
                droidRevision = DroidRevision(session: session)
            }
        }
    }

    private func checkDroidApprovalDetails(_ card: BlockedCard, command: String) async -> Bool {
        guard let target = card.target, let session = target.sessionID, let request = card.request else { return false }
        let popup: @Sendable (ANSIScreen) -> Bool = { screen in
            guard let dialog = DroidDialog.parse(screen).dialog else { return false }
            return dialog.fingerprint == card.dialog.fingerprint && dialog.focus == card.dialog.focus
        }
        let details: @Sendable (ANSIScreen) -> Bool = { DroidDialog.details($0, show: command) }
        func key(_ key: String, on matches: @escaping @Sendable (ANSIScreen) -> Bool) async throws {
            guard try await io.droidTarget?() == target, await droidCallStillOpen?(request, session) == true,
                  matches(try await io.readScreen()) else { throw TransportError.cancelled }
            try await typeDroid(.keys([key]), on: card, whileShowing: matches)
        }
        func appears(_ matches: (ANSIScreen) -> Bool) async throws {
            for _ in 0..<12 {
                if matches(try await io.readScreen()) { return }
                try await Task.sleep(for: .milliseconds(100))
            }
            throw TransportError.cancelled
        }
        do {
            try await key("alt+e", on: popup)
            try await appears(details)
            try await key("esc", on: details)
            try await appears(popup)
            return true
        } catch { return false }
    }

    /// Keeps what the transcript won't show of an answer that took effect.
    private func record(_ action: DialogAction, on card: BlockedCard) {
        let dialog = card.dialog
        switch action {
        case .choose(let ordinal) where dialog.kind == .codexAsyncQuestion:
            let title = DialogRowScanner.comparable(dialog.title)
            guard let option = dialog.option(ordinal),
                let question = card.request?.questions.first(where: { DialogRowScanner.comparable($0.text) == title }),
                let id = question.id
            else { return }
            history.queue(option.label, forQuestion: id)
        case .choose(let ordinal), .amend(let ordinal, _):
            // Claude records a plan's approval itself ("User has approved
            // your plan"), whichever button gave it.
            let allows: Set<DialogOptionRole> = [.approve, .approvePersistent, .approveModeSwitch]
            guard dialog.kind != .claudePlan, let id = card.request?.callID, let role = dialog.option(ordinal)?.role,
                allows.contains(role)
            else { return }
            history.record(.allowed, forCall: id)
        case .dismiss:
            // Oh My Pi's Esc denies the call and goes on, Grok Build's
            // reject row ends the turn, OpenCode's rejects a permission or
            // dismisses a question, and Antigravity CLI's skips a question,
            // as their transcripts record. Esc on Antigravity CLI's
            // permission records nothing, so the card keeps the stop.
            guard let id = card.request?.callID,
                ![.ompApproval, .grokPermission, .openCodePermission, .openCodeQuestion, .agyQuestion].contains(
                    dialog.kind)
            else {
                return
            }
            history.record(.stopped, forCall: id)
        case .respond, .approvePlan, .submitSelection, .expandQuestions, .skipQuestion, .focus, .openNote:
            break
        }
    }

    /// Answers a question form: each page in turn, checked against its
    /// question before its keys and turned by them, then Claude's review
    /// page once it lists the same answers. A page that shows anything else
    /// stops the answers there, on the generic card.
    package func submit(_ answers: [QuestionFormAnswer], shownCard: BlockedCard? = nil) async {
        guard progress == .ready, case .card(let shown) = content, let form = QuestionForm(card: shown),
            answers.count == form.questions.count
        else { return }
        if shown.dialog.kind == .piQuestion {
            guard let payload = PiQuestionAnswer.payload(for: answers) else { return }
            await answerPi(payload, on: shown)
            return
        }
        if shown.dialog.kind == .agyQuestion, shownCard == nil || shownCard == shown,
           let request = AgyAnswer.request(questions: form.questions.map(\.text), answers: answers),
           await answeredAgy(request, on: shown) {
            return
        }
        if shown.dialog.kind == .claudeQuestion, shownCard == nil || shownCard == shown, let request = shown.request,
           let choice = ClaudeAnswer.answers(for: request, answers),
           await answeredClaude(choice, request, on: shown) {
            return
        }
        if shown.takesRequest {
            if shownCard != nil, shownCard != shown {
                finish(notice: Self.changedMessage)
                return
            }
            if program == .omp, let request = shown.request, await answeredForm(answers, request, on: shown) {
                return
            }
            let sendable = shown.request.flatMap { ClaudeAnswer.answers(for: $0, answers) } != nil
            if sendable { closedPromptNotice = Self.closedMessage }
            finish(notice: sendable ? Self.closedMessage : Self.cannotSendMessage)
            return
        }
        if program == .omp, shown.takesData || shown.dialog.kind == .ompQuestion,
           shownCard == nil || shownCard == shown,
           let request = shown.request, await answeredForm(answers, request, on: shown) {
            return
        }
        if shown.takesData {
            finish(notice: Self.changedMessage)
            return
        }
        guard beginRexAnswer(shown, from: shownCard) else { return }
        actingSessionCheck = shownSessionCheck
        defer {
            actingRexCard = nil
            actingSessionCheck = nil
        }
        progress = .acting
        notice = nil
        closedPromptNotice = nil
        // A text the dialog won't take would stop the answers part way.
        for text in answers.compactMap(\.typedText) {
            do {
                _ = try DialogActionPlanner.fieldText(text)
            } catch {
                finish(notice: error.message)
                return
            }
        }
        guard var current = await observeBeforeActing() else {
            finish(notice: Self.unreadMessage)
            return
        }
        present(current)
        guard current.result.fingerprint == shown.dialog.fingerprint, var page = current.result.dialog else {
            if current.result.dialog == nil, current.result.excerpt?.isQuestion != true {
                closedPromptNotice = Self.closedMessage
            }
            finish(notice: Self.changedMessage)
            return
        }
        let toolUseID = shown.request?.callID
        if readRexRequests != nil {
            expectedStepFocus = page.focus.focusedOrdinal
            expectedStepText = page.focus.inputText
        }
        await waitOutGrace(for: page.fingerprint, kind: page.kind)
        waitingWhenSent = waitingCalls(answering: page)
        if form.sendsAllKeysAtOnce {
            guard form.batchSteps(for: answers) != nil else {
                finish(notice: String(localized: "Question \(1) doesn't take that answer."))
                return
            }
            let ompNoTypedAnswer = String(
                localized: "Heeler doesn't type into Oh My Pi's questions. Write your own answer or a note in the terminal.")
            if answers[0].typedText != nil, !page.options.contains(where: { $0.role == .otherText && $0.input != nil }) {
                finish(notice: ompNoTypedAnswer)
                return
            }
            guard QuestionForm.canBatchStart(on: page) else {
                finish(notice: Self.ompBatchStartNotice(for: page))
                return
            }
            let stopped = String(
                localized: "Heeler stopped at the review: Oh My Pi's form didn't show the answers as expected. Finish here or in the terminal.")
            let answered = String(
                localized: "Heeler sent the answers and can't read Oh My Pi's review. Finish here or in the terminal.")
            var starts = [0]
            for index in 1..<answers.count {
                if answers[index].typedText != nil {
                    starts.append(index)
                }
            }
            for segmentIndex in starts.indices {
                let start = starts[segmentIndex]
                let end = segmentIndex + 1 < starts.count ? starts[segmentIndex + 1] : answers.count
                guard let batch = form.batchSteps(for: answers, in: start..<end) else {
                    stopPartWay(on: page.fingerprint, last: current, reason: stopped)
                    return
                }
                if end == answers.count {
                    guard
                        case .sent(let turned) = await send(
                            batch + [.expect(.page(OMPDialogParser.reviewTitle))], to: page.fingerprint,
                            stopReason: stopped, turnedReason: answered, continuingForm: form),
                        let turned, let review = turned.result.dialog
                    else {
                        return
                    }
                    keptDraft = nil
                    unsentAnswers?.forgetAnswers(to: shown.dialog.fingerprint.value)
                    current = turned
                    page = review
                } else {
                    guard case .sent = await send(batch, to: page.fingerprint, stopReason: stopped, continuingForm: form) else {
                        return
                    }
                    let check = await poll(within: timing.expectationWindow) { observation in
                        guard let nextDialog = observation.result.dialog else { return false }
                        return form.page(nextDialog, shows: end)
                    }
                    guard check.isMet, let nextObs = check.last, let nextDialog = nextObs.result.dialog else {
                        let reason =
                            check.last?.result.dialog == nil
                            ? String(
                                localized: "Heeler answered question \(end) and can't read question \(end + 1). Finish here or in the terminal.")
                            : String(
                                localized: "Heeler stopped at question \(end + 1): the dialog didn't respond the way it expected. Finish here or in the terminal.")
                        stopPartWay(on: page.fingerprint, last: check.last, reason: reason)
                        return
                    }
                    guard nextDialog.options.contains(where: { $0.role == .otherText && $0.input != nil }) else {
                        stopPartWay(on: nextDialog.fingerprint, last: nextObs, reason: ompNoTypedAnswer)
                        return
                    }
                    guard QuestionForm.canBatchStart(on: nextDialog) else {
                        stopPartWay(
                            on: nextDialog.fingerprint, last: nextObs, reason: Self.ompBatchStartNotice(for: nextDialog))
                        return
                    }
                    current = nextObs
                    page = nextDialog
                    if readRexRequests != nil {
                        expectedStepFocus = nextDialog.focus.focusedOrdinal
                        expectedStepText = nextDialog.focus.inputText
                    }
                    try? await clock.sleep(timing.grace)
                }
            }
        }
        for index in form.sendsAllKeysAtOnce ? [] : Array(form.questions.indices) {
            let stopped = String(
                localized: "Heeler stopped at question \(index + 1): the dialog didn't respond the way it expected. Finish here or in the terminal.")
            let answered =
                index == form.questions.count - 1
                ? String(
                    localized: "Heeler answered question \(index + 1) and can't read Claude's review. Finish here or in the terminal.")
                : String(
                    localized: "Heeler answered question \(index + 1) and can't read question \(index + 2). Finish here or in the terminal.")
            let plan: DialogActionPlan
            do {
                plan = try DialogActionPlanner.plan(
                    form.action(answers[index], forQuestion: index, on: page), for: page, toolUseID: toolUseID)
            } catch {
                if index == 0 {
                    finish(notice: error.message)
                } else {
                    stopPartWay(on: page.fingerprint, last: current, reason: Self.finishThere(after: error.message))
                }
                return
            }
            guard
                case .sent(let turned) = await send(
                    plan.steps, to: page.fingerprint, stopReason: stopped, turnedReason: answered,
                    pasting: (shown.dialog.fingerprint.value, index))
            else {
                return
            }
            if index == 0 {
                keptDraft = nil
                unsentAnswers?.forgetAnswers(to: shown.dialog.fingerprint.value)
            }
            // Codex and Antigravity CLI submit every answer with the last
            // one.
            if index == form.questions.count - 1, program == .codex || program == .agy {
                holdAnsweredRexCall()
                await io.recordAnswer?(.answer)
                if await confirm(plan, on: page.fingerprint), content == .none { noteConfirmedAnswer() }
                return
            }
            guard let turned, let next = turned.result.dialog else {
                stopPartWay(on: page.fingerprint, last: turned ?? current, reason: stopped)
                return
            }
            current = turned
            page = next
            // The page just drew: a key now could land before it.
            try? await clock.sleep(timing.grace)
        }
        let difference = form.reviewDifference(page, from: answers)
        guard difference == nil, let submitOption = page.options.first(where: { $0.role == .submit }),
            let plan = try? DialogActionPlanner.plan(
                .choose(ordinal: submitOption.ordinal), for: page, toolUseID: toolUseID)
        else {
            stopPartWay(on: page.fingerprint, last: current, reason: Self.reviewProblem(difference, program: program))
            return
        }
        guard case .sent = await send(plan.steps, to: page.fingerprint) else { return }
        holdAnsweredRexCall()
        await io.recordAnswer?(.answer)
        if await confirm(plan, on: page.fingerprint), content == .none { noteConfirmedAnswer() }
    }

    private func answerPi(_ payload: Data, on shown: BlockedCard, declines: Bool = false) async {
        guard let callID = shown.request?.callID, let deliver = io.answerPiQuestion else { return }
        progress = .acting
        notice = nil
        let outcome: PiQuestionAnswer.Outcome
        do {
            outcome = try await deliver(callID, payload)
        } catch {
            finish(notice: Self.sendFailure(error))
            return
        }
        switch outcome {
        case .delivered:
            keptDraft = nil
            unsentAnswers?.forgetAnswers(to: shown.dialog.fingerprint.value)
            piCallsWithoutCard.insert(callID)
            answeredRequests.insert(PiQuestionAnswer.stem(for: callID))
            await io.recordAnswer?(.answer)
            clear()
            if !declines { noteConfirmedAnswer() }
        case .refused(_, let reason):
            finish(notice: reason ?? String(localized: "Pi's question add-on didn't accept the answers. Check them or answer in the terminal."))
        case .absent:
            piCallsWithoutCard.insert(callID)
            answeredRequests.insert(PiQuestionAnswer.stem(for: callID))
            clear()
            notice = String(localized: "Heeler's extension can't reach this question. Answer it in the terminal.")
        case .unknown:
            finish(notice: String(localized: "Heeler sent the answers but Pi hasn't confirmed them yet. Check the terminal before sending again."))
        }
    }

    private func answeredAgy(_ request: AgyAnswer.Request, on shown: BlockedCard) async -> Bool {
        guard let deliver = io.answerAgy else { return false }
        progress = .acting
        notice = nil
        closedPromptNotice = nil
        let fingerprint = shown.dialog.fingerprint
        guard let fresh = await observeBeforeActing() else {
            finish(notice: Self.unreadMessage)
            return true
        }
        present(fresh)
        guard fresh.result.fingerprint == fingerprint, fresh.result.dialog != nil else {
            if fresh.result.dialog == nil, fresh.result.excerpt?.isQuestion != true {
                closedPromptNotice = Self.closedMessage
            }
            finish(notice: Self.changedMessage)
            return true
        }
        let outcome: AgyAnswer.Outcome
        do {
            outcome = try await deliver(request, agyConversation?())
        } catch TransportError.hostFeatureUnavailable {
            progress = .ready
            return false
        } catch TransportError.hostFileTimedOut {
            outcome = .unknown
        } catch {
            finish(notice: Self.sendFailure(error))
            return true
        }
        switch outcome {
        case .delivered:
            keptDraft = nil
            unsentAnswers?.forgetAnswers(to: fingerprint.value)
            let declines: Bool
            switch request {
            case .questions:
                declines = false
            case .command(_, let allow), .file(_, let allow):
                declines = !allow
            }
            await io.recordAnswer?(declines ? .decline : .answer)
            let closed = await poll(within: timing.confirmationWindow) { $0.result.fingerprint?.matches(fingerprint) != true }
            if closed.isMet, let last = closed.last {
                progress = .ready
                unconfirmedFingerprint = nil
                quietSince = clock.now()
                switch request {
                case .questions:
                    break
                case .command(_, let allow), .file(_, let allow):
                    if let id = shown.request?.callID {
                        answeredCalls.insert(id)
                        if allow { history.record(.allowed, forCall: id) }
                    }
                }
                present(last)
                if !declines, content == .none { noteConfirmedAnswer() }
                if declines {
                    if content == .none { answerHandedTurnBack = true }
                    composerFocusRequest += 1
                }
            } else {
                unconfirmedFingerprint = fingerprint
                if let last = closed.last?.result.fingerprint, last.matches(fingerprint) {
                    unconfirmedFingerprint = fingerprint.merging(last)
                }
                finish(notice: String(localized: "The Agent hasn't responded yet. Answer in the terminal if it stays."))
            }
        case .unknown:
            unconfirmedFingerprint = fingerprint
            finish(notice: String(localized: "Heeler sent the answers but Antigravity hasn't confirmed them yet. Check the terminal before sending again."))
        case .absent:
            progress = .ready
            return false
        }
        return true
    }

    private func answerRequest(_ action: DialogAction, on shown: BlockedCard, shownCard: BlockedCard?) async {
        switch action {
        case .focus, .openNote, .expandQuestions: return
        default: break
        }
        guard shownCard == nil || shownCard == shown, let request = shown.request else {
            notice = Self.changedMessage
            return
        }
        let choice = action == .dismiss ? ClaudeAnswer.Choice.deny : ClaudeAnswer.choice(action, on: shown.dialog, request: request)
        guard let choice else {
            notice = Self.cannotSendMessage
            return
        }
        if await !answeredClaude(choice, request, on: shown, action: action) {
            notice = Self.closedMessage
            closedPromptNotice = Self.closedMessage
        }
    }

    private func answerOmpRequest(_ action: DialogAction, on shown: BlockedCard, shownCard: BlockedCard?) async {
        guard shownCard == nil || shownCard == shown, let request = shown.request else {
            notice = Self.changedMessage
            return
        }
        guard request.questions.count == 1, let answer = Self.formAnswer(action, on: shown.dialog),
            await answeredForm([answer], request, on: shown, action: action)
        else {
            if !isCardOnlyAction(action) { notice = Self.cannotSendMessage }
            return
        }
    }

    private func isCardOnlyAction(_ action: DialogAction) -> Bool {
        switch action {
        case .focus, .openNote, .expandQuestions: true
        default: false
        }
    }

    private func answeredClaude(
        _ choice: ClaudeAnswer.Choice, _ request: ChatPendingRequest, on shown: BlockedCard,
        action: DialogAction? = nil
    ) async -> Bool {
        guard let prepare = io.prepareClaudeAnswer else { return false }
        progress = .acting
        notice = nil
        closedPromptNotice = nil
        let fingerprint = shown.dialog.fingerprint
        let deliver: ClaudeAnswer.Delivery?
        do {
            deliver = try await prepare(choice, request)
        } catch {
            if shown.takesRequest {
                finish(notice: Self.sendFailure(error))
                return true
            }
            progress = .ready
            return false
        }
        guard let deliver else {
            progress = .ready
            return false
        }
        if !shown.takesRequest {
            guard let current = await observeBeforeActing(), current.result.fingerprint == fingerprint else {
                progress = .ready
                return false
            }
        }
        let outcome: ClaudeAnswer.Outcome
        do {
            outcome = try await deliver()
        } catch {
            answeredGeneration = dialogGeneration
            finish(notice: Self.sendFailure(error))
            return true
        }
        switch outcome {
        case .absent:
            progress = .ready
            return false
        case .unknown:
            answeredGeneration = dialogGeneration
            unsentAnswers?.forgetAnswers(to: fingerprint.value)
            unconfirmedFingerprint = fingerprint
            finish(notice: String(localized: "Heeler sent the answer but Claude Code hasn't confirmed it yet. Check the terminal before sending again."))
        case .delivered:
            answeredGeneration = dialogGeneration
            unsentAnswers?.forgetAnswers(to: fingerprint.value)
            await io.recordAnswer?(choice.declines ? .decline : .answer)
            if let name = shown.requestName {
                answeredRequests.insert(name)
                quietSince = clock.now()
                clear()
                return true
            }
            let closed = await poll(within: timing.confirmationWindow) { $0.result.fingerprint != fingerprint }
            if closed.isMet, let last = closed.last {
                progress = .ready
                unconfirmedFingerprint = nil
                quietSince = clock.now()
                dismissedClaudeInCurrentBlock = true
                if let action { record(action, on: shown) }
                present(last)
                if !choice.declines, content == .none { noteConfirmedAnswer() }
            } else {
                unconfirmedFingerprint = fingerprint
                if let last = closed.last?.result.fingerprint, last.matches(fingerprint) {
                    unconfirmedFingerprint = fingerprint.merging(last)
                }
                finish(notice: String(localized: "The Agent hasn't responded yet. Answer in the terminal if it stays."))
            }
        }
        return true
    }

    private static func formAnswer(_ action: DialogAction, on dialog: BlockedDialog) -> QuestionFormAnswer? {
        switch action {
        case .choose(let ordinal) where dialog.option(ordinal)?.role == .answer: .option(ordinal - 1)
        case .respond(let ordinal, let text) where dialog.option(ordinal)?.role == .otherText: .text(text)
        default: nil
        }
    }

    private func answeredForm(
        _ answers: [QuestionFormAnswer], _ request: ChatPendingRequest, on shown: BlockedCard,
        action: DialogAction? = nil
    ) async -> Bool {
        guard let deliver = io.answerPiQuestion, let callID = request.callID,
              let payload = PiQuestionAnswer.formPayload(for: request, answers)
        else { return false }
        progress = .acting
        notice = nil
        closedPromptNotice = nil
        let fingerprint = shown.dialog.fingerprint
        if !shown.takesRequest {
            guard let current = await observeBeforeActing(), current.result.fingerprint == fingerprint else {
                progress = .ready
                return false
            }
        }
        let outcome: PiQuestionAnswer.Outcome
        do {
            outcome = try await deliver(callID, payload)
        } catch {
            progress = .ready
            return false
        }
        switch outcome {
        case .absent where shown.takesData:
            waitingForms.remove(callID)
            unreachableForms.insert(callID)
            finish(notice: String(localized: "Heeler's extension can't reach this question. Answer it in the terminal."))
        case .refused(_, let reason) where shown.takesRequest:
            finish(notice: reason ?? Self.cannotSendMessage)
        case .absent, .refused:
            progress = .ready
            return false
        case .unknown:
            finish(notice: String(localized: "Heeler sent the answers but Oh My Pi hasn't confirmed them yet. Check the terminal before sending again."))
        case .delivered:
            keptDraft = nil
            unsentAnswers?.forgetAnswers(to: fingerprint.value)
            await io.recordAnswer?(.answer)
            if let name = shown.requestName {
                answeredRequests.insert(name)
                progress = .ready
                clear()
                return true
            }
            let closed = await poll(within: timing.confirmationWindow) { $0.result.fingerprint != fingerprint }
            progress = .ready
            unconfirmedFingerprint = nil
            if closed.isMet, let last = closed.last {
                if let action { record(action, on: shown) }
                present(last)
                if content == .none { noteConfirmedAnswer() }
            } else {
                finish(notice: String(localized: "The Agent hasn't responded yet. Answer in the terminal if it stays."))
            }
        }
        return true
    }

    private func answeredCodex(
        _ choice: CodexAnswer.Choice, on shown: BlockedCard, action: DialogAction
    ) async -> Bool {
        guard let deliver = io.answerCodex else { return false }
        progress = .acting
        notice = nil
        closedPromptNotice = nil
        let fingerprint = shown.dialog.fingerprint
        guard let current = await observeBeforeActing(), current.result.fingerprint == fingerprint else {
            progress = .ready
            return false
        }
        let outcome: CodexAnswer.Outcome
        do {
            outcome = try await deliver(choice)
        } catch {
            progress = .ready
            return false
        }
        switch outcome {
        case .absent:
            progress = .ready
            return false
        case .unknown:
            unconfirmedFingerprint = fingerprint
            finish(notice: String(localized: "Heeler sent the answer but Codex hasn't confirmed it yet. Check the terminal before sending again."))
        case .delivered:
            let isDecline = choice.reply == .cancel || choice.reply == .decline
            unsentAnswers?.forgetAnswers(to: fingerprint.value)
            await io.recordAnswer?(isDecline ? .decline : .answer)
            let closed = await poll(within: timing.confirmationWindow) { $0.result.fingerprint != fingerprint }
            if closed.isMet, let last = closed.last {
                progress = .ready
                unconfirmedFingerprint = nil
                quietSince = clock.now()
                record(action, on: shown)
                present(last)
                if !isDecline, content == .none { noteConfirmedAnswer() }
                if isDecline {
                    if content == .none { answerHandedTurnBack = true }
                    composerFocusRequest += 1
                }
            } else {
                unconfirmedFingerprint = fingerprint
                if let last = closed.last?.result.fingerprint, last.matches(fingerprint) {
                    unconfirmedFingerprint = fingerprint.merging(last)
                }
                finish(notice: String(localized: "The Agent hasn't responded yet. Answer in the terminal if it stays."))
            }
        }
        return true
    }

    /// The generic card's option button.
    package func press(number: Int) async {
        guard progress == .ready, case .generic(let shown) = content else { return }
        let program = program
        let requests = pendingRequests
        var answerKind: BlockedAnswerKind = .unknown
        let isConfirmed = await act(
            on: shown.fingerprint,
            onSent: { [io] in
                await io.recordAnswer?(answerKind)
            }
        ) { [degraded] observation throws(DialogPlanError) in
            let excerpt: GenericDialogExcerpt
            switch observation.result {
            case .unrecognized(let fresh):
                excerpt = fresh
                answerKind = Self.genericOptionKind(
                    fresh.numbered[number], in: fresh, pendingRequests: requests)
            case .dialog(let dialog):
                excerpt = Self.excerpt(of: dialog, on: observation.screen, reason: degraded?.reason ?? "")
                answerKind = Self.dialogOptionKind(number: number, on: dialog)
            case .none:
                throw .unsupported(Self.changedMessage)
            }
            return try DialogActionPlanner.plan(number: number, for: excerpt, program: program)
        }
        if isConfirmed, answerKind == .answer, content == .none { noteConfirmedAnswer() }
    }

    private func noteConfirmedAnswer() {
        leftBlockedSinceAnswer = activity != .blocked
        blockedReenteredSinceAnswer = false
        confirmedAnswerCount += 1
    }

    package func canLeaveAfterAnswer() async -> Bool {
        let answerCount = confirmedAnswerCount
        guard content == .none, progress == .ready else { return false }
        if blockedReenteredSinceAnswer, activity == .blocked { return false }
        guard let observation = await observe() else {
            return confirmedAnswerCount == answerCount
                && content == .none
                && progress == .ready
                && activity != .blocked
        }
        guard confirmedAnswerCount == answerCount, content == .none, progress == .ready else {
            return false
        }
        if readsScreen {
            releaseIfChanged(observation)
            present(observation)
        }
        if observation.result != .none || content != .none {
            return false
        }
        if blockedReenteredSinceAnswer, activity == .blocked {
            return false
        }
        return true
    }

    /// The key pad: keys the user picks, sent as they are, then a fresh read.
    /// Without options to press they answer the dialog, so they go only over what
    /// the card shows: its dialog, or still none where it could read none.
    package func sendKeys(_ keys: [String]) async {
        guard progress != .acting else { return }
        progress = .acting
        notice = nil
        var refusal: String?
        var didSend = false
        do {
            try await type(.keys(keys), over: shownFingerprint)
            didSend = true
        } catch let error as HerdrCoreChatTyping.Refusal {
            refusal = error.message
        } catch {
            notice = Self.sendFailure(error)
        }
        if didSend,
            keys == ["esc"],
            TmuxConsoleProjection.toolsEscapeDeclines(
                kind: program.rawValue, status: activity == .blocked ? .blocked : .unknown)
        {
            await io.recordAnswer?(.decline)
        }
        try? await clock.sleep(timing.pollInterval)
        if let observation = await observe() {
            progress = unconfirmedFingerprint == nil ? .ready : .unconfirmed
            releaseIfChanged(observation)
            let dismissed = claudeDismissalBeforeClosing()
            present(observation)
            if let dismissed, claudeDismissalTriggered(dismissed) {
                noteClaudeDismissal(dismissed)
                let savedProgress = progress
                progress = .acting
                await absorbPendingClaudeDismissal()
                progress = savedProgress
                clearStaleScreenCardAfterActing()
            }
        } else {
            progress = unconfirmedFingerprint == nil ? .ready : .unconfirmed
        }
        // A read that shows another dialog clears the notice, and a refusal is
        // about that dialog. A failed send's key may have gone, so it gives way.
        if let refusal { notice = refusal }
    }

    private var showsCard: Bool {
        switch content {
        case .card: true
        case .generic(let excerpt): excerpt.isQuestion
        case .none, .unreadable: false
        }
    }

    /// The dialog the card shows, nil when it shows none.
    private var shownFingerprint: DialogFingerprint? {
        switch content {
        case .card(let card): card.dialog.fingerprint
        case .generic(let excerpt): excerpt.fingerprint
        case .unreadable, .none: nil
        }
    }

    // MARK: Watching

    private var currentWatchInterval: Duration {
        if !readsScreen, readsRequests, !holdsRequestCard { return timing.requestInterval }
        if program == .agy, content == .none, awaitingSession,
           readsUnknownTrust || activity == .blocked
        {
            switch consecutiveCleanIdleReads {
            case ..<6: return min(timing.watchInterval, .milliseconds(500))
            case ..<10: return timing.watchInterval
            case 10: return timing.watchInterval * 2
            default: return timing.watchInterval * 5
            }
        }
        guard activity != .blocked, content == .none else { return timing.watchInterval }
        switch consecutiveCleanIdleReads {
        case ..<2: return timing.watchInterval
        case 2: return timing.watchInterval * 2
        default: return timing.watchInterval * 5
        }
    }

    private func stopWatching() {
        watchSleep?.cancel()
        watchSleep = nil
        watcher?.cancel()
        watcher = nil
        watchingScreen = false
        pendingWatchWake = false
    }

    private func wakeWatcher() {
        guard watcher != nil else { return }
        pendingWatchWake = true
        watchSleep?.cancel()
    }

    private func updateWatching() {
        let shouldWatch = isVisible && !isSuspended && (readsScreen || readsRequests || holdsRequestCard)
        if shouldWatch, watcher == nil {
            watchingScreen = readsScreen
            pendingWatchWake = false
            watcher = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    self.pendingWatchWake = false
                    await self.refresh()
                    guard !Task.isCancelled else { return }
                    if self.pendingWatchWake { continue }
                    let interval = self.currentWatchInterval
                    let sleep = Task<Void, Never> { [clock = self.clock] in
                        try? await clock.sleep(interval)
                    }
                    self.watchSleep = sleep
                    await sleep.value
                    if self.watchSleep == sleep { self.watchSleep = nil }
                }
            }
        } else if shouldWatch {
            if (readsScreen && !watchingScreen) || activeClaudeDismissal != nil {
                wakeWatcher()
            }
            watchingScreen = readsScreen
        } else if watcher != nil {
            stopWatching()
        }
    }

    /// One watch read; an action in flight reads for itself. Internal for
    /// tests, which drive reads directly.
    package func refresh() async {
        guard progress != .acting else { return }
        let readScreen = readsScreen
        if readScreen { await refreshScreen() }
        guard progress != .acting, readsRequests || holdsRequestCard else { return }
        if case .card(let shown) = content, !shown.takesRequest { return }
        let now = clock.now()
        if readScreen, !holdsRequestCard, activeClaudeDismissal == nil,
            let last = lastRequestRead, now - last < timing.requestInterval
        {
            return
        }
        lastRequestRead = now
        await refreshRequest()
    }

    private func refreshScreen() async {
        guard progress != .acting, readsScreen else { return }
        limitFirstUnknownRead()
        let observation = await observe()
        await noteWaitingForm(observation)
        let awaitingRexSessionCheck = readRexRequests != nil && isAwaitingRexSessionCheck?() == true
        let holdsAwaitingRexTrust =
            readRexRequests != nil
            && observation?.result.dialog.map { Self.answeredBeforeConversation.contains($0.kind) } == true
            && captureSessionCheck?() == nil
            && (activity != .blocked || awaitingRexSessionCheck)
        let holdsAgyStartup =
            program == .agy && awaitingSession && observation?.result == .none
            && (observation.map { AgyScreen($0.screen).showsSigningIn } == true || awaitingRexSessionCheck)
        defer { if !holdsAwaitingRexTrust && !holdsAgyStartup { endFirstUnknownRead() } }
        guard progress != .acting, readsScreen else { return }
        guard let observation else {
            if activity == .blocked, content == .none, !isQuiet {
                let note = whyBlocked(on: nil)
                if note != unreadableNote { unreadableNote = note }
                content = .unreadable
                if answerHandedTurnBack { answerHandedTurnBack = false }
            }
            if content == .none {
                if activity != .blocked { consecutiveCleanIdleReads += 1 }
                endIdleRead(didObserveScreen: false)
            } else {
                consecutiveCleanIdleReads = 0
            }
            return
        }
        releaseIfChanged(observation)
        if holdsRequestCard, observation.result.dialog == nil {
            consecutiveCleanIdleReads = 0
            endIdleRead(didObserveScreen: true)
            return
        }
        let dismissed = claudeDismissalBeforeClosing()
        present(observation)
        if let dismissed, claudeDismissalTriggered(dismissed) {
            noteClaudeDismissal(dismissed)
        }
        if holdsAwaitingRexTrust || holdsAgyStartup {
            consecutiveCleanIdleReads = 0
        } else if observation.result.dialog == nil, observation.result.excerpt?.isQuestion != true {
            if activity != .blocked, content == .none {
                consecutiveCleanIdleReads += 1
            } else {
                consecutiveCleanIdleReads = 0
            }
            endIdleRead(didObserveScreen: true)
        } else {
            consecutiveCleanIdleReads = 0
        }
    }

    private var activeClaudeDismissal: PendingClaudeDismissal? {
        guard let pendingClaudeDismissal else { return nil }
        if clock.now() - pendingClaudeDismissal.at >= timing.claudeDismissalWindow {
            return nil
        }
        return pendingClaudeDismissal
    }

    private func refreshRequest() async {
        guard let dialect = AgentRequest.dialect(for: program), let read = io.readRequests else { return }
        let epoch = requestEpoch
        let dismissal = activeClaudeDismissal
        if pendingClaudeDismissal != nil, dismissal == nil { pendingClaudeDismissal = nil }
        let waiting = try? await read()
        guard epoch == requestEpoch, progress != .acting, let waiting else { return }
        let liveNames = Set(waiting.map(\.name))
        answeredRequests.formIntersection(liveNames)
        dismissedRequestRecords = dismissedRequestRecords.filter { answeredRequests.contains($0.key) }
        if let dismissal {
            absorb(dismissal.request, in: waiting)
            if pendingClaudeDismissal == dismissal { pendingClaudeDismissal = nil }
        }
        startedRequests = suppressedRequestNames(in: waiting, dialect: dialect)
        var heldName: String?
        if case .card(let shown) = content { heldName = shown.requestName }
        let built = dialect.first(
            in: waiting.filter { !answeredRequests.contains($0.name) && !startedRequests.contains($0.name) },
            preferring: heldName)
        if case .card(let shown) = content, !shown.takesRequest { return }
        guard let built, readsRequests || holdsRequestCard else {
            if holdsRequestCard { clear(recoveringUnsentAnswers: true) }
            return
        }
        presentRequest(built)
    }

    private func claudeDismissalBeforeClosing() -> DismissedClaudeRequest? {
        guard program == .claude, io.readRequests != nil else { return nil }
        switch content {
        case .card(let card) where !card.takesRequest: return .dialog(card.dialog)
        case .generic: return .bash
        case .card, .none, .unreadable: return nil
        }
    }

    private func claudeDialogClosed(_ dialog: BlockedDialog) -> Bool {
        guard program == .claude, io.readRequests != nil else { return false }
        switch content {
        case .card(let current):
            if [.claudeQuestion, .claudeQuestionReview].contains(dialog.kind),
                [.claudeQuestion, .claudeQuestionReview].contains(current.dialog.kind)
            {
                return false
            }
            return !current.dialog.fingerprint.matches(dialog.fingerprint)
        case .generic:
            return false
        case .none, .unreadable:
            return true
        }
    }

    private func claudeDismissalTriggered(_ dismissed: DismissedClaudeRequest) -> Bool {
        switch dismissed {
        case .dialog(let dialog): return claudeDialogClosed(dialog)
        case .bash:
            if case .generic = content { return false }
            return true
        }
    }

    private func noteClaudeDismissal(_ dismissed: DismissedClaudeRequest) {
        dismissedClaudeInCurrentBlock = true
        pendingClaudeDismissal = PendingClaudeDismissal(request: dismissed, at: clock.now())
    }

    private func reopenDismissedClaudeRequests(matching dialog: BlockedDialog) {
        guard program == .claude, io.readRequests != nil else { return }
        if let pending = pendingClaudeDismissal {
            switch pending.request {
            case .dialog(let prev) where prev.fingerprint.matches(dialog.fingerprint):
                pendingClaudeDismissal = nil
            case .bash where dialog.kind == .claudeBash:
                pendingClaudeDismissal = nil
            default:
                break
            }
        }
        guard !dismissedRequestRecords.isEmpty else { return }
        for (name, request) in dismissedRequestRecords {
            if BlockedRequestMatch.request(for: dialog, in: [request]) != nil {
                answeredRequests.remove(name)
                dismissedRequestRecords.removeValue(forKey: name)
            }
        }
    }

    private func recordDismissedClaudeRequest(_ built: AgentRequest.Built) {
        answeredRequests.insert(built.name)
        dismissedRequestRecords[built.name] = built.request
    }

    private func absorb(_ dismissal: DismissedClaudeRequest, in waiting: [AgentRequest.Open]) {
        guard program == .claude else { return }
        let unignored = waiting.filter { !answeredRequests.contains($0.name) }
        let built = unignored.compactMap(ClaudeRequestCard.built)
        let mainBuilt = built.filter { !$0.isSubagent }
        switch dismissal {
        case .dialog(let dialog):
            let primary = mainBuilt.isEmpty ? built : mainBuilt
            if let matched = BlockedRequestMatch.request(for: dialog, in: primary.map(\.request)),
                let name = AgentRequest.name(of: matched),
                let item = primary.first(where: { $0.name == name })
            {
                recordDismissedClaudeRequest(item)
            } else if !mainBuilt.isEmpty,
                let matched = BlockedRequestMatch.request(for: dialog, in: built.map(\.request)),
                let name = AgentRequest.name(of: matched),
                let item = built.first(where: { $0.name == name })
            {
                recordDismissedClaudeRequest(item)
            }
        case .bash:
            for item in mainBuilt where item.dialog.kind == .claudeBash {
                recordDismissedClaudeRequest(item)
            }
        }
    }

    private func suppressedRequestNames(in waiting: [AgentRequest.Open], dialect: AgentRequest.Dialect) -> Set<String> {
        if program == .claude { return startedClaudeRequestNames(in: waiting) }
        guard !resolvedToolUseIDs.isEmpty else { return [] }
        return Set(waiting.compactMap { open in
            guard !answeredRequests.contains(open.name),
                let callID = dialect.card(open)?.request.callID,
                resolvedToolUseIDs.contains(callID)
            else { return nil }
            return open.name
        })
    }

    private func isRequestResolvedInTranscript(_ request: ChatPendingRequest) -> Bool {
        if program == .claude { return isClaudeRequestStarted(request) }
        guard let callID = request.callID else { return false }
        return resolvedToolUseIDs.contains(callID)
    }

    private func startedClaudeRequestNames(in waiting: [AgentRequest.Open]) -> Set<String> {
        guard program == .claude, !pendingRequests.isEmpty || !resolvedToolUseIDs.isEmpty else { return [] }
        let unignored = waiting.filter { !answeredRequests.contains($0.name) }
        let built = unignored.compactMap(ClaudeRequestCard.built)
        var startedNames: Set<String> = []
        var byKey: [(request: ChatPendingRequest, names: [String])] = []
        for item in built {
            if item.isSubagent { continue }
            if let callID = item.request.callID {
                if resolvedToolUseIDs.contains(callID)
                    || pendingRequests.contains(where: { $0.callID == callID && $0.isStarted })
                {
                    startedNames.insert(item.name)
                }
                continue
            }
            if let index = byKey.firstIndex(where: { Self.matchesClaudeHookRequest($0.request, item.request) }) {
                byKey[index].names.append(item.name)
            } else {
                byKey.append((item.request, [item.name]))
            }
        }
        for group in byKey {
            let matching = pendingRequests.filter { Self.matchesClaudeHookRequest($0, group.request) }
            let started = matching.filter(\.isStarted).count
            let unstarted = matching.count - started
            let excess = min(started, max(0, group.names.count - unstarted))
            for name in group.names.prefix(excess) {
                startedNames.insert(name)
            }
        }
        return startedNames
    }

    private func clearStaleScreenCardAfterActing() {
        guard progress != .acting else { return }
        if !readsScreen, !holdsRequestCard {
            guard content != .none else { return }
            let ranOut = activity != .unknown && autoBlockRanOut
            clear(recoveringUnsentAnswers: activity != .unknown)
            if ranOut { closedPromptNotice = Self.autoBlockedMessage }
            updateWatching()
        } else if program == .claude, activity == .idle, !showsCard {
            clear()
            updateWatching()
        }
    }

    private func isClaudeRequestStarted(_ request: ChatPendingRequest) -> Bool {
        if let callID = request.callID {
            return resolvedToolUseIDs.contains(callID)
                || pendingRequests.contains { $0.callID == callID && $0.isStarted }
        }
        let matching = pendingRequests.filter { Self.matchesClaudeHookRequest($0, request) }
        return !matching.isEmpty && matching.allSatisfy(\.isStarted)
    }

    private static func matchesClaudeHookRequest(_ transcriptCall: ChatPendingRequest, _ hookRequest: ChatPendingRequest) -> Bool {
        guard transcriptCall.toolName == hookRequest.toolName else { return false }
        if let hookCallID = hookRequest.callID, let transcriptCallID = transcriptCall.callID {
            return hookCallID == transcriptCallID
        }
        if hookRequest.toolName == "ExitPlanMode" { return true }
        if hookRequest.toolName == "AskUserQuestion" {
            return transcriptCall.questions.map(\.text) == hookRequest.questions.map(\.text)
        }
        return transcriptCall.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            == hookRequest.summary.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func absorbPendingClaudeDismissal() async {
        guard program == .claude, let dismissal = activeClaudeDismissal, let read = io.readRequests else {
            if pendingClaudeDismissal != nil { pendingClaudeDismissal = nil }
            return
        }
        let epoch = requestEpoch
        let waiting = try? await read()
        guard epoch == requestEpoch, let waiting else { return }
        lastRequestRead = clock.now()
        let liveNames = Set(waiting.map(\.name))
        answeredRequests.formIntersection(liveNames)
        dismissedRequestRecords = dismissedRequestRecords.filter { answeredRequests.contains($0.key) }
        absorb(dismissal.request, in: waiting)
        if pendingClaudeDismissal == dismissal { pendingClaudeDismissal = nil }
    }

    private func presentRequest(_ built: AgentRequest.Built) {
        if case .card(let shown) = content, shown.requestName == built.name { return }
        dialogGeneration += 1
        keptDraft = nil
        isCollapsed = false
        closedPromptNotice = nil
        notice = nil
        unreadableNote = nil
        firstSeen = nil
        progress = .ready
        unconfirmedFingerprint = nil
        var card = BlockedCard(dialog: built.dialog, request: built.request)
        card.requestName = built.name
        card.takesData = built.dialog.kind == .ompQuestion
        card.requestIsSubagent = built.isSubagent
        content = .card(card)
        recoverUnsentAnswers(excluding: built.dialog.fingerprint.value)
    }

    private func noteWaitingForm(_ observation: DialogObservation?) async {
        guard program == .omp, let isWaiting = io.piQuestionWaiting, let dialog = observation?.result.dialog,
            [.ompQuestion, .ompQuestionReview].contains(dialog.kind),
            let callID = matchingRequest(for: dialog)?.callID,
            !waitingForms.contains(callID), !unreachableForms.contains(callID),
            await isWaiting(callID)
        else { return }
        waitingForms.insert(callID)
    }

    /// The idle read found no dialog it names, or failed: it was the one
    /// read (`readsIdleOnce`). Unless another reason reads the screen, the
    /// card clears, so a screen Heeler can't name never stays a generic
    /// card there.
    private func endIdleRead(didObserveScreen: Bool) {
        guard readsIdleOnce else { return }
        readsIdleOnce = false
        if !readsScreen, !holdsRequestCard, progress != .acting { clear(recoveringUnsentAnswers: didObserveScreen) }
        updateWatching()
    }

    /// Brings the controls back once the dialog an answer showed no effect
    /// on has gone.
    private func releaseIfChanged(_ observation: DialogObservation) {
        guard progress == .unconfirmed, let unconfirmed = unconfirmedFingerprint else { return }
        if let fresh = observation.result.fingerprint, unconfirmed.matches(fresh) {
            unconfirmedFingerprint = unconfirmed.merging(fresh)
            return
        }
        progress = .ready
        unconfirmedFingerprint = nil
    }

    /// Grok Build can follow an answered card with one just like it, as for
    /// parallel subagents with one description, and herdr stays Blocked
    /// between them, so the answer shows no effect on screen. Grok writes a
    /// call's start only once it runs, after any approval, so a call the
    /// card could be answering that waited when the keys went out and has
    /// started or resolved since shows they took. Another call starting or
    /// resolving shows nothing: the previous card's call read late, or a
    /// call that needs no approval, which reads as waiting until it starts
    /// while herdr reports Blocked. The other programs' open calls read
    /// waiting or running from herdr's status alone, so their answers wait
    /// for a call to resolve or the screen to change.
    private func releaseIfAWaitingCallStarted() {
        guard program == .grok, progress == .unconfirmed, !waitingWhenSent.isDisjoint(with: startedToolUseIDs)
        else { return }
        progress = .ready
        unconfirmedFingerprint = nil
        notice = nil
    }

    /// The waiting calls whose start would show an answer to `dialog`
    /// took: on Grok Build those the card could be answering
    /// (`BlockedRequestMatch.requests(answering:in:)`), or every waiting
    /// call where it matches none, as on the other programs.
    private func waitingCalls(answering dialog: BlockedDialog?) -> Set<String> {
        let waiting = Set(pendingRequests.compactMap(\.callID))
        guard program == .grok, let dialog else { return waiting }
        let answering = Set(BlockedRequestMatch.requests(answering: dialog, in: pendingRequests).compactMap(\.callID))
        return answering.isEmpty ? waiting : answering
    }

    // MARK: Acting

    /// Whether the plan's effect showed.
    @discardableResult
    private func act(
        on shown: DialogFingerprint,
        pasting typedAnswer: (question: String, field: Int)? = nil,
        onSent: (@MainActor () async -> Void)? = nil,
        plan makePlan: (DialogObservation) throws(DialogPlanError) -> DialogActionPlan
    ) async -> Bool {
        actingSessionCheck = shownSessionCheck
        defer { actingSessionCheck = nil }
        progress = .acting
        notice = nil
        closedPromptNotice = nil
        guard let fresh = await observeBeforeActing() else {
            finish(notice: Self.unreadMessage)
            return false
        }
        present(fresh)
        guard fresh.result.fingerprint == shown else {
            if fresh.result.dialog == nil, fresh.result.excerpt?.isQuestion != true, closedPromptNotice == nil {
                closedPromptNotice = Self.closedMessage
            }
            finish(notice: Self.changedMessage)
            return false
        }
        let plan: DialogActionPlan
        do {
            plan = try makePlan(fresh)
        } catch {
            finish(notice: error.message)
            return false
        }
        await waitOutGrace(for: shown, kind: fresh.result.dialog?.kind)
        if program.pinsComposerToSession || readRexRequests != nil {
            expectedStepFocus = fresh.result.dialog?.focus.focusedOrdinal
            expectedStepText = fresh.result.dialog?.focus.inputText
        }
        waitingWhenSent = waitingCalls(answering: fresh.result.dialog)
        guard case .sent = await send(plan.steps, to: shown, pasting: typedAnswer) else { return false }
        await onSent?()
        return await confirm(plan, on: shown)
    }

    package static func answerKind(
        _ action: DialogAction, on dialog: BlockedDialog, plan: DialogActionPlan
    ) -> BlockedAnswerKind {
        if action == .expandQuestions { return .unknown }
        // An Oh My Pi option note saves or closes inside the form, which
        // still waits on its answers. Stop still cancels the whole form.
        if dialog.kind == .ompQuestion, dialog.focus.notesText != nil, action != .dismiss { return .unknown }
        if plan.steps.contains(where: {
            if case .expect(.page) = $0 { return true }
            return false
        }) {
            return .unknown
        }
        switch action {
        case .dismiss:
            return dialog.kind == .agyQuestion ? .answer : .decline
        case .choose(let ordinal):
            guard let option = dialog.option(ordinal) else { return .unknown }
            if dialog.kind == .grokCancelTurn { return .decline }
            return roleKind(option.role)
        case .amend(let ordinal, _):
            guard let option = dialog.option(ordinal), [.approve, .decline, .answer].contains(option.role)
            else { return .unknown }
            return .answer
        case .respond(let ordinal, _):
            guard let option = dialog.option(ordinal), option.role == .otherText else { return .unknown }
            return .answer
        case .approvePlan:
            return .answer
        case .submitSelection(let ordinals, let text):
            let hasText = text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            return (ordinals.isEmpty && !hasText) ? .unknown : .answer
        case .skipQuestion:
            return .answer
        case .expandQuestions, .focus, .openNote:
            return .unknown
        }
    }

    private static func dialogOptionKind(number: Int, on dialog: BlockedDialog) -> BlockedAnswerKind {
        guard let option = dialog.options.first(where: { $0.number == number }) else { return .unknown }
        if dialog.kind == .grokCancelTurn { return .decline }
        if option.role == .answer {
            if dialog.kind == .claudeQuestion, dialog.options.contains(where: { $0.role == .next }) {
                return .unknown
            }
            if isIntermediateQuestionPage(dialog) {
                return .unknown
            }
        }
        return roleKind(option.role)
    }

    private static func isIntermediateQuestionPage(_ dialog: BlockedDialog) -> Bool {
        switch dialog.kind {
        case .claudeQuestion, .ompQuestion:
            return dialog.subject.questionHeaders.count > 1
        case .codexQuestion, .agyQuestion:
            guard let progress = dialog.progress, progress.hasPrefix("Question ") else { return false }
            let numbers = progress.dropFirst("Question ".count).split(separator: "/").compactMap { Int($0) }
            return numbers.count == 2 && numbers[0] < numbers[1]
        default:
            return false
        }
    }

    package static func countsAsAnswer(_ action: DialogAction, kind: BlockedAnswerKind, on dialog: BlockedDialog) -> Bool {
        guard kind == .answer, action != .dismiss else { return false }
        if case .amend(let ordinal, _) = action, let option = dialog.option(ordinal),
           roleKind(option.role) == .decline {
            return false
        }
        return true
    }

    private static func roleKind(_ role: DialogOptionRole) -> BlockedAnswerKind {
        switch role {
        case .decline, .cancel, .chat, .exitProgram:
            .decline
        case .approve, .approvePersistent, .approveModeSwitch, .answer, .submit, .trust, .next:
            .answer
        case .otherText:
            .unknown
        }
    }

    private static func genericOptionKind(
        _ label: String?, in excerpt: GenericDialogExcerpt, pendingRequests: [ChatPendingRequest]
    ) -> BlockedAnswerKind {
        guard let raw = label?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return .unknown
        }
        let (stripped, shortcut) = DialogRowScanner.splitShortcut(raw)
        if let role = DialogRowScanner.permissionRole(for: stripped, shortcut: shortcut) {
            return roleKind(role)
        }
        if shortcut == "esc" {
            return .decline
        }
        if matchesSingleQuestionOption(stripped, in: excerpt, pendingRequests: pendingRequests) {
            return .answer
        }
        let folded = stripped.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        if matchesPrefixOrExact(
            folded,
            phrases: [
                "deny", "don't allow", "do not allow", "reject", "decline", "cancel",
                "never allow",
            ])
            || folded == "quit"
            || folded == "exit"
            || folded == "back to agent command center"
            || folded == "chat about this"
        {
            return .decline
        }
        if matchesPrefixOrExact(
            folded,
            phrases: [
                "allow", "always allow", "approve", "accept",
            ])
            || folded == "submit"
            || folded == "submit answers"
            || folded == "trust and continue"
            || folded == "trust this folder"
        {
            return .answer
        }
        return .unknown
    }

    private static func matchesPrefixOrExact(_ folded: String, phrases: [String]) -> Bool {
        phrases.contains {
            folded == $0 || folded.hasPrefix($0 + ",") || folded.hasPrefix($0 + " ") || folded.hasPrefix($0 + ":")
        }
    }

    private static func matchesSingleQuestionOption(
        _ label: String, in excerpt: GenericDialogExcerpt, pendingRequests: [ChatPendingRequest]
    ) -> Bool {
        guard !label.hasPrefix("["), !label.hasPrefix("☐"), !label.hasPrefix("☒") else { return false }
        let rawComparable = DialogRowScanner.comparable(label)
        let baseComparable = DialogRowScanner.comparable(droppingRecommendedSuffix(label))
        guard !rawComparable.isEmpty else { return false }
        let screenComparable = DialogRowScanner.comparable(excerpt.rows.map(\.trimmedText).joined())
        for request in pendingRequests where request.questions.count == 1 {
            let question = request.questions[0]
            guard !question.isMultiSelect, !question.options.isEmpty else { continue }
            let asked = DialogRowScanner.comparable(question.text)
            guard !asked.isEmpty, screenComparable.contains(String(asked.prefix(min(24, asked.count)))) else {
                continue
            }
            if question.options.contains(where: { option in
                let candidate = DialogRowScanner.comparable(option.label)
                return !candidate.isEmpty && (candidate == rawComparable || candidate == baseComparable)
            }) {
                return true
            }
        }
        return false
    }

    private static func droppingRecommendedSuffix(_ label: String) -> String {
        for suffix in [" (Recommended)", " (recommended)"] where label.hasSuffix(suffix) {
            return String(label.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
        }
        return label
    }

    private enum StepsOutcome {
        /// Every step went out. Carries the read that met the last step
        /// when that step was a check.
        case sent(DialogObservation?)
        /// A check failed or a send did; the card says so.
        case stopped
    }

    /// Sends `steps` to the dialog with `fingerprint`, checking each
    /// expectation before the next step.
    ///
    /// - Parameter turnedReason: Why it stopped when a page turn's check
    ///   failed on a screen with no dialog Heeler reads: the keys took, and
    ///   the next page is one it can't read. Another dialog it reads keeps
    ///   `stopReason`.
    private func send(
        _ steps: [DialogStep], to fingerprint: DialogFingerprint,
        stopReason: String = BlockedCardStore.stoppedMessage, turnedReason: String? = nil,
        pasting typedAnswer: (question: String, field: Int)? = nil,
        continuingForm: QuestionForm? = nil
    ) async -> StepsOutcome {
        var checked: DialogObservation?
        var sentAny = false
        for step in steps {
            do {
                switch step {
                case .keys(let keys):
                    if sentAny, let continuingForm {
                        try await type(.keys(keys), in: continuingForm)
                    } else {
                        try await type(.keys(keys), over: fingerprint)
                    }
                    sentAny = true
                    answeredGeneration = dialogGeneration
                    checked = nil
                case .paste(let text):
                    if sentAny, let continuingForm {
                        try await type(.paste(text), in: continuingForm)
                    } else {
                        try await type(.paste(text), over: fingerprint)
                    }
                    sentAny = true
                    if let typedAnswer { unsentAnswers?.forgetAnswer(to: typedAnswer.question, field: typedAnswer.field) }
                    checked = nil
                case .expect(let expectation):
                    let check = await poll(within: timing.expectationWindow) {
                        expectation.isMet(by: $0, fingerprint: fingerprint)
                    }
                    guard check.isMet else {
                        var reason = stopReason
                        if case .page = expectation, let turnedReason, let last = check.last,
                            last.result.dialog == nil
                        {
                            reason = turnedReason
                        }
                        stopPartWay(on: fingerprint, last: check.last, reason: reason)
                        return .stopped
                    }
                    checked = check.last
                    if program.pinsComposerToSession || readRexRequests != nil {
                        expectedStepFocus = checked?.result.dialog?.focus.focusedOrdinal
                        expectedStepText = checked?.result.dialog?.focus.inputText
                    }
                }
            } catch {
                if program.pinsComposerToSession { unconfirmedFingerprint = fingerprint }
                if !(error is HerdrCoreChatTyping.Refusal) { answeredGeneration = dialogGeneration }
                if actingRexCard != nil, !(error is HerdrCoreChatTyping.Refusal) {
                    holdAnsweredRexCall()
                    unconfirmedFingerprint = fingerprint
                }
                finish(notice: Self.sendFailure(error))
                return .stopped
            }
        }
        return .sent(checked)
    }

    private func type(_ typing: BlockedScreenIO.Typing, in form: QuestionForm) async throws {
        let program = program
        let needsOtherInput = if case .paste = typing { true } else { false }
        let check: @Sendable (ANSIScreen) -> Bool = { screen in
            guard let dialog = DialogObservation(screen: screen, program: program).result.dialog else {
                return false
            }
            guard form.questions.indices.contains(where: { form.page(dialog, shows: $0) }) else {
                return false
            }
            if needsOtherInput {
                return dialog.options.contains { $0.role == .otherText && $0.input != nil }
            }
            return true
        }
        try await type(typing, matching: check)
    }

    /// Types over the dialog with `fingerprint`, or over a screen that shows none.
    private func type(_ typing: BlockedScreenIO.Typing, over fingerprint: DialogFingerprint?) async throws {
        let program = program
        let checksFocus = program.pinsComposerToSession || actingRexCard != nil
        let leavesDialogsToCards = readRexRequests != nil && actingRexCard == nil
        let expectedFocus = expectedStepFocus
        let expectedText = expectedStepText
        let check: @Sendable (ANSIScreen) -> Bool = { screen in
            let parsed = DialogObservation(screen: screen, program: program).result
            if leavesDialogsToCards, parsed.dialog != nil { return false }
            if checksFocus {
                guard let dialog = parsed.dialog, dialog.focus.focusedOrdinal == expectedFocus,
                      dialog.focus.inputText == expectedText else { return false }
            }
            let now = parsed.fingerprint
            guard let fingerprint else { return now == nil }
            return now?.matches(fingerprint) == true
        }
        try await type(typing, matching: check)
    }

    private func type(
        _ typing: BlockedScreenIO.Typing, matching check: @escaping @Sendable (ANSIScreen) -> Bool
    ) async throws {
        let program = program
        let leavesDialogsToCards = readRexRequests != nil && actingRexCard == nil
        if program.pinsComposerToSession {
            guard let card = actingDroidCard else { throw TransportError.cancelled }
            try await typeDroid(typing, on: card, whileShowing: check)
        } else if let readRexRequests, let card = actingRexCard {
            guard let session = actingSessionCheck, let key = Self.rexKey(of: card) else {
                throw TransportError.cancelled
            }
            let io = io
            let readRexRecordEnd = readRexRecordEnd
            let verify: @Sendable (ANSIScreen) async -> Bool = { [weak self] screen in
                guard check(screen), await session.verify(), let latest = try? await io.readScreen(), check(latest),
                      let current = DialogObservation(screen: latest, program: program).result.dialog else { return false }
                switch key {
                case .call, .scriptStep:
                    guard let calls = await readRexRequests(), Self.uniqueRequest(for: current, in: calls) == card.request
                    else { return false }
                case .recordEnd(let end, _):
                    guard let readRexRecordEnd, await readRexRecordEnd() == end else { return false }
                case .beforeConversation:
                    break
                }
                guard let self, await self.stillAnswersRex(card) else { return false }
                return true
            }
            if io.typeWhileShowing == nil {
                guard try await verify(io.readScreen()) else { throw HerdrCoreChatTyping.Refusal(message: Self.changedMessage) }
            }
            try await io.type(typing, whileShowing: verify)
        } else {
            if leavesDialogsToCards, io.typeWhileShowing == nil {
                guard try await check(io.readScreen()) else { throw HerdrCoreChatTyping.Refusal(message: Self.changedMessage) }
            }
            try await io.type(typing, whileShowing: { check($0) })
        }
    }

    private func beginRexAnswer(_ current: BlockedCard, from displayed: BlockedCard?) -> Bool {
        guard readRexRequests != nil else { return true }
        guard displayed == current, canAnswerRex(Self.rexKey(of: current), in: shownSessionCheck) else {
            notice = Self.changedMessage
            return false
        }
        actingRexCard = current
        return true
    }

    private static func rexKey(
        request: ChatPendingRequest?, recordEnd: UInt64?, dialog: BlockedDialog?
    ) -> RexAnswerKey? {
        if let request, let id = request.callID {
            guard request.toolName == BlockedRequestMatch.grokScript, let dialog else { return .call(id) }
            return .scriptStep(id, dialog: dialog.fingerprint.value)
        }
        guard let dialog else { return nil }
        if let recordEnd {
            return .recordEnd(recordEnd, dialog: dialog.kind.isClaudePermission ? dialog.fingerprint.value : nil)
        }
        return answeredBeforeConversation.contains(dialog.kind) ? .beforeConversation : nil
    }

    private static func rexKey(of card: BlockedCard) -> RexAnswerKey? {
        rexKey(request: card.request, recordEnd: card.rexRecordEnd, dialog: card.dialog)
    }

    private static func onlyRecordEndMoved(from old: RexAnswerKey?, to new: RexAnswerKey?) -> Bool {
        guard case .recordEnd(_, let old?) = old, case .recordEnd(_, let new?) = new else { return false }
        return old == new
    }

    private static let answeredBeforeConversation: Set<BlockedDialogKind> = [
        .agyWorkspaceTrust, .claudeWorkspaceTrust, .piWorkspaceTrust,
    ]

    private static func answersUnderRecordEnd(_ dialog: BlockedDialog) -> Bool {
        switch dialog.kind {
        case .claudeQuestion, .claudeQuestionReview: true
        default: dialog.kind.isClaudePermission && !dialog.subject.isRequestCut
        }
    }

    private func unrecordedRexEnd(for dialog: BlockedDialog) -> UInt64? {
        guard readRexRecordEnd != nil, Self.answersUnderRecordEnd(dialog),
              BlockedRequestMatch.requests(answering: dialog, in: pendingRequests).isEmpty else { return nil }
        return rexRecordEnd
    }

    private func canAnswerRex(_ key: RexAnswerKey?, in session: RexSessionCheck?) -> Bool {
        guard let key, let session else { return false }
        return answeredRexKeys[session.sessionID]?.contains(key) != true
    }

    private func stillAnswersRex(_ card: BlockedCard) -> Bool {
        let allowsUnknown = Self.rexKey(of: card) == .beforeConversation
        return !Task.isCancelled && (activity != .unknown || allowsUnknown) && actingRexCard == card
            && card.conversationGeneration == inputConversationGeneration
            && canAnswerRex(Self.rexKey(of: card), in: actingSessionCheck)
    }

    private func holdAnsweredRexCall() {
        guard let card = actingRexCard, let key = Self.rexKey(of: card), let session = actingSessionCheck else { return }
        answeredRexKeys[session.sessionID, default: []].insert(key)
    }

    private func releaseAnsweredClaudeStart() {
        guard program == .claude, let card = actingRexCard, Self.rexKey(of: card) == .beforeConversation,
            let session = actingSessionCheck
        else { return }
        answeredRexKeys[session.sessionID]?.remove(.beforeConversation)
    }

    private func typeDroid(_ typing: BlockedScreenIO.Typing, on card: BlockedCard,
                           whileShowing check: @escaping @Sendable (ANSIScreen) -> Bool) async throws {
        let io = io
        let verify: @Sendable (ANSIScreen) async -> Bool = { [weak self] screen in
            guard check(screen), let self, await self.canStillAnswer(card),
                  let latest = try? await io.readScreen() else { return false }
            return check(latest)
        }
        if io.typeWhileShowing == nil {
            guard await canStillAnswer(card), try await check(io.readScreen()) else { throw TransportError.cancelled }
        }
        try await io.type(typing, whileShowing: verify)
    }

    private func canStillAnswer(_ card: BlockedCard) async -> Bool {
        guard let target = card.target, (try? await io.droidTarget?()) == target else { return false }
        if [.devinWorkspaceTrust, .droidWorkspaceTrust].contains(card.dialog.kind) { return target.shows(card.dialog) }
        if program == .devin, let path = card.dialog.subject.filePath {
            let absolute = path.hasPrefix("./") ? target.directory + "/" + path.dropFirst(2) : path
            guard absolute == card.request?.summary else { return false }
        }
        guard let request = card.request, let session = target.sessionID,
              await droidCallStillOpen?(request, session) == true else { return false }
        if card.dialog.subject.command != nil {
            switch DroidDialog.patchReview(command: request.summary, directory: target.directory) {
            case .ordinaryCommand: break
            case .terminal: return false
            case .file(let path):
                guard let shown = card.patch, await readDroidPatch?(path) == shown else { return false }
            }
        }
        return true
    }

    /// Watches for the plan's effect on the dialog with `fingerprint`, and
    /// says whether it showed.
    @discardableResult
    private func confirm(_ plan: DialogActionPlan, on fingerprint: DialogFingerprint) async -> Bool {
        let confirmation = await poll(within: timing.confirmationWindow) {
            plan.confirmation.isMet(by: $0, fingerprint: fingerprint)
        }
        guard confirmation.isMet, let confirmed = confirmation.last else {
            holdAnsweredRexCall()
            progress = .unconfirmed
            // The last read can show lines the first didn't, as OpenCode's
            // rule in place of the request once Always allow has focus.
            unconfirmedFingerprint = fingerprint
            if let last = confirmation.last?.result.fingerprint, last.matches(fingerprint) {
                unconfirmedFingerprint = fingerprint.merging(last)
            }
            notice = String(localized: "The Agent hasn't responded yet. Answer in the terminal if it stays.")
            // A start the transcript showed while the effect was checked.
            releaseIfAWaitingCallStarted()
            return false
        }
        releaseAnsweredClaudeStart()
        unconfirmedFingerprint = nil
        quietSince = clock.now()
        if case .card(let card) = content, card.dialog.fingerprint.matches(fingerprint),
            Self.answersOneCall.contains(card.dialog.kind), let id = card.request?.callID
        {
            answeredCalls.insert(id)
        }
        let dismissed = claudeDismissalBeforeClosing()
        present(confirmed)
        if plan.focusesComposer {
            if content == .none { answerHandedTurnBack = true }
            composerFocusRequest += 1
        }
        if let dismissed, claudeDismissalTriggered(dismissed) {
            noteClaudeDismissal(dismissed)
            await absorbPendingClaudeDismissal()
        }
        progress = .ready
        clearStaleScreenCardAfterActing()
        return true
    }

    /// Antigravity CLI's permissions, each the only dialog its call shows.
    /// A question's call shows a page per question.
    private static let answersOneCall: Set<BlockedDialogKind> = [.agyCommand, .agyFileEdit, .agyFileCreate]

    /// The open call `dialog` on screen asks about.
    private func matchingRequest(for dialog: BlockedDialog) -> ChatPendingRequest? {
        if readRexRequests != nil { return Self.uniqueRequest(for: dialog, in: pendingRequests) }
        return BlockedRequestMatch.request(for: dialog, in: matchableRequests(for: dialog))
    }

    nonisolated private static func uniqueRequest(for dialog: BlockedDialog, in calls: [ChatPendingRequest]) -> ChatPendingRequest? {
        let matches = BlockedRequestMatch.requests(answering: dialog, in: calls)
        guard matches.count == 1, let request = matches.first, let id = request.callID, !id.isEmpty else { return nil }
        if dialog.kind == .codexExec, request.toolName == "exec_command", dialog.subject.command != request.summary {
            return nil
        }
        return request
    }

    /// The open calls `dialog` can be asking about, any whose card showed
    /// it first: not one a confirmed answer went to, nor one whose card
    /// showed another dialog (`shownDialogs`).
    private func matchableRequests(for dialog: BlockedDialog) -> [ChatPendingRequest] {
        guard !answeredCalls.isEmpty || !shownDialogs.isEmpty else { return pendingRequests }
        var own: [ChatPendingRequest] = []
        var others: [ChatPendingRequest] = []
        for request in pendingRequests {
            guard let id = request.callID else {
                others.append(request)
                continue
            }
            if answeredCalls.contains(id) { continue }
            if let shown = shownDialogs[id] {
                if BlockedRequestMatch.agyMayShowOneDialog(shown, dialog) { own.append(request) }
            } else {
                others.append(request)
            }
        }
        return own + others
    }

    /// Keeps the Antigravity CLI permission a call's card shows, as the
    /// read that cut the least of it: a read cut at a narrower width shows
    /// too little to tell the next dialog from this one. A read that
    /// shows every row as far as the kept one takes its place.
    private func noteShown(_ dialog: BlockedDialog, forCall id: String) {
        guard Self.answersOneCall.contains(dialog.kind) else { return }
        if let kept = shownDialogs[id], !BlockedRequestMatch.agyRead(dialog, showsAsMuchAs: kept) { return }
        shownDialogs[id] = dialog
    }

    package func dismissClosedPromptNotice() {
        closedPromptNotice = nil
    }

    package func noteClosedPrompt() {
        closedPromptNotice = Self.closedMessage
    }

    private func finish(notice: String) {
        progress = unconfirmedFingerprint == nil ? .ready : .unconfirmed
        self.notice = notice
    }

    /// A step the dialog did not answer as expected: nothing more is sent,
    /// and the dialog falls back to the generic card with the reason.
    private func stopPartWay(
        on fingerprint: DialogFingerprint, last: DialogObservation?, reason: String = BlockedCardStore.stoppedMessage
    ) {
        degraded = (fingerprint, reason)
        progress = .ready
        unconfirmedFingerprint = nil
        if let last { present(last) }
        notice = reason
    }

    /// Waits until the dialog has shown long enough to take a key: the
    /// grace, or an Oh My Pi approval's arm.
    private func waitOutGrace(for fingerprint: DialogFingerprint, kind: BlockedDialogKind?) async {
        guard let firstSeen, firstSeen.fingerprint.matches(fingerprint) else { return }
        let settle = kind == .ompApproval ? max(timing.grace, timing.approvalArm) : timing.grace
        let wait = firstSeen.at + settle - clock.now()
        if wait > .zero { try? await clock.sleep(wait) }
    }

    /// Reads until `isMet` holds or the window closes, with the last read.
    private func poll(
        within window: Duration, until isMet: (DialogObservation) -> Bool
    ) async -> (isMet: Bool, last: DialogObservation?) {
        let deadline = clock.now() + window
        let target = isOnNativeWindows() ? actingDroidCard?.target : nil
        var last: DialogObservation?
        while true {
            if let observation = await observe(of: target) {
                last = observation
                if isMet(observation) { return (true, observation) }
            }
            if clock.now() >= deadline || Task.isCancelled { return (false, last) }
            try? await clock.sleep(timing.pollInterval)
        }
    }

    /// The read an answer starts from, tried once more when it fails: on a core it is
    /// an observe attach whose first paint has a send step's 5 s, which a slow link
    /// can miss. It reads only, and no key has gone yet, so nothing is sent twice.
    private func observeBeforeActing() async -> DialogObservation? {
        if let observation = await observe() { return observation }
        guard !Task.isCancelled else { return nil }
        return await observe()
    }

    /// A fresh read. While an idle Codex or Antigravity CLI, or an agy
    /// herdr has no status for, awaits its session, anything but the trust
    /// screen reads as no dialog: its start screen and lists are no prompt
    /// to answer.
    @ObservationIgnored private var expectedStepFocus: Int?
    @ObservationIgnored private var cutScreen: ANSIScreen?
    @ObservationIgnored private var expectedStepText: String?
    @ObservationIgnored private var observedDroidTarget: DroidDialogTarget?
    @ObservationIgnored private var actingDroidCard: BlockedCard?
    package var hostName: String? { io.hostName }
    @ObservationIgnored private var observedDroidPatch: String?
    package var readDroidPatch: (@MainActor (String) async -> String?)?
    package var droidCallStillOpen: (@MainActor (ChatPendingRequest, String) async -> Bool)?

    private func observe(of checked: DroidDialogTarget? = nil) async -> DialogObservation? {
        if let request = openPiQuestion, let dialog = PiQuestionAnswer.dialog(for: request) {
            return DialogObservation(
                screen: ANSIScreen(rows: []), result: .dialog(dialog), activity: activity,
                resolvedToolUseIDs: resolvedToolUseIDs)
        }
        guard var screen = try? await io.readScreen() else {
            if program == .droid, awaitingSession { droidStartupStep = nil; droidHooksDisabled = false }
            return nil
        }
        if program == .claude { screen = await completed(screen) }
        if program == .droid, awaitingSession {
            droidStartupStep = DroidInputBox.startupGuidance(screen.rows.map(\.trimmedText))
            if !isOnNativeWindows(), DroidInputBox.read(screen).isSendable, let target = try? await io.droidTarget?() {
                droidHooksDisabled = target.userHooksDisabled
            } else {
                droidHooksDisabled = false
            }
        }
        let observation = DialogObservation(
            screen: screen, program: program, activity: activity, resolvedToolUseIDs: resolvedToolUseIDs)
        if program.pinsComposerToSession, let dialog = observation.result.dialog {
            let read: DroidDialogTarget? = if let checked { checked } else { try? await io.droidTarget?() }
            guard let target = read, target.shows(dialog),
                  matchingRequest(for: dialog) != nil
                    || !DroidDialog.needsRequest(dialog, on: screen, directory: target.directory)
            else {
                observedDroidTarget = nil
                return observation.withoutDialog
            }
            observedDroidTarget = target
            observedDroidPatch = nil
            if let displayed = dialog.subject.command {
                let command = matchingRequest(for: dialog)?.summary ?? displayed
                switch DroidDialog.patchReview(command: command, directory: target.directory) {
                case .ordinaryCommand: break
                case .file(let path):
                    observedDroidPatch = await readDroidPatch?(path)
                    if observedDroidPatch != nil { break }
                    fallthrough
                case .terminal:
                    return observation.requiringTerminal(Self.excerpt(of: dialog, on: observation.screen,
                        reason: String(localized: "Open this Agent’s terminal to review the complete patch and answer.")))
                }
            }
        }
        guard readsIdleTrust || readsUnknownTrust || readsWorkingTrust else { return observation }
        switch observation.result.dialog?.kind {
        case .codexWorkspaceTrust, .agyWorkspaceTrust, .devinWorkspaceTrust, .droidWorkspaceTrust, .piWorkspaceTrust:
            return observation
        default: return observation.withoutDialog
        }
    }

    private func completed(_ screen: ANSIScreen) async -> ANSIScreen {
        guard let readHistory = io.readHistory, ClaudeCutDialog.needsRows(above: screen) else { return screen }
        if progress != .acting, let cutScreen, ClaudeCutDialog.showsSame(cutScreen.rows, screen.rows) {
            return screen.with(rowsAbove: cutScreen.rowsAbove)
        }
        guard let history = try? await readHistory() else { return screen }
        let completed = screen.with(rowsAbove: ClaudeCutDialog.rows(above: screen, in: history))
        cutScreen = completed
        return completed
    }

    // MARK: Presenting

    private func present(_ observation: DialogObservation) {
        let fingerprint = observation.result.fingerprint
        let request = observation.result.dialog.flatMap(matchingRequest)
        let recordEnd = observation.result.dialog.flatMap(unrecordedRexEnd)
        let rexKey = Self.rexKey(request: request, recordEnd: recordEnd, dialog: observation.result.dialog)
        let changedCall = readRexRequests != nil && displayedRexKey != rexKey
        let keepsCard = changedCall && Self.onlyRecordEndMoved(from: displayedRexKey, to: rexKey)
        let shownGeneration = dialogGeneration
        if fingerprint == nil, autoBlockRanOut {
            quietSince = clock.now()
            closedPromptNotice = Self.autoBlockedMessage
        }
        if changedCall {
            displayedRexKey = rexKey
            if !keepsCard { degraded = nil }
            if progress == .unconfirmed, canAnswerRex(displayedRexKey, in: shownSessionCheck) {
                progress = .ready
                unconfirmedFingerprint = nil
            }
        }
        if !changedCall, let seen = firstSeen, let fingerprint, seen.fingerprint.matches(fingerprint) {
            firstSeen = (seen.fingerprint.merging(fingerprint), seen.at)
            if shownSessionCheck == nil { shownSessionCheck = captureSessionCheck?() }
        } else if fingerprint != nil || firstSeen != nil {
            firstSeen = fingerprint.map { ($0, clock.now()) }
            shownSessionCheck = fingerprint == nil ? nil : captureSessionCheck?()
            if !keepsCard {
                dialogGeneration += 1
                keptDraft = nil
                if let degraded, fingerprint.map(degraded.fingerprint.matches) != true { self.degraded = nil }
                if fingerprint != nil {
                    isCollapsed = false
                    closedPromptNotice = nil
                }
            }
            notice = nil
        }
        let awaitingRexSessionCheck = readRexRequests != nil && isAwaitingRexSessionCheck?() == true
        let next: Content
        switch observation.result {
        case .dialog(let dialog):
            if readRexRequests != nil, rexKey == .beforeConversation, shownSessionCheck == nil,
               activity != .blocked || awaitingRexSessionCheck
            {
                firstSeen = nil
                next = .none
            } else if readRexRequests != nil,
               !canAnswerRex(rexKey, in: shownSessionCheck) || degraded?.fingerprint.matches(dialog.fingerprint) == true {
                next = .unreadable
            } else if let degraded, degraded.fingerprint.matches(dialog.fingerprint) {
                next = .generic(Self.excerpt(of: dialog, on: observation.screen, reason: degraded.reason))
            } else {
                if let id = request?.callID { noteShown(dialog, forCall: id) }
                var card = BlockedCard(conversationGeneration: captureSessionCheck == nil ? nil : inputConversationGeneration,
                    target: observedDroidTarget, patch: observedDroidPatch, dialog: dialog, request: request,
                    rexRecordEnd: recordEnd)
                card.takesData = request?.callID.map(waitingForms.contains) ?? false
                next = .card(card)
            }
        case .unrecognized(let excerpt):
            next = .generic(excerpt)
        case .none:
            if program == .agy, awaitingSession,
               AgyScreen(observation.screen).showsSigningIn || awaitingRexSessionCheck
            {
                quietSince = clock.now()
                next = .none
            } else {
                next = observation.activity == .blocked && !isQuiet ? .unreadable : .none
            }
        }
        let note = next == .unreadable ? whyBlocked(on: observation.screen, showsDialog: observation.result.dialog != nil) : nil
        if note != unreadableNote { unreadableNote = note }
        if next != .none, answerHandedTurnBack { answerHandedTurnBack = false }
        if next != content { content = next }
        if case .card(let card) = content, !card.takesRequest {
            reopenDismissedClaudeRequests(matching: card.dialog)
            if shownGeneration != dialogGeneration {
                dismissedClaudeInCurrentBlock = false
            }
        }
        syncAutoBlock(observation.autoBlock, continuesDialog: shownGeneration == dialogGeneration)
        readPreambleIfNeeded()
        switch content {
        case .card(let card):
            recoverUnsentAnswers(excluding: card.dialog.fingerprint.value)
        case .none where !replacesComposer:
            recoverUnsentAnswers(excluding: nil)
        case .none, .generic, .unreadable:
            break
        }
    }

    private func syncAutoBlock(_ countdown: AutoBlockCountdown?, continuesDialog: Bool) {
        guard case .card = content, let countdown else {
            autoBlockSeen = nil
            if autoBlock != nil { autoBlock = nil }
            return
        }
        let now = clock.now()
        autoBlockSeen = now
        let read = AutoBlockDeadline(countdown, readAt: now)
        if continuesDialog, let autoBlock, autoBlock.agrees(with: read) { return }
        autoBlock = read
    }

    private var autoBlockRanOut: Bool {
        guard isVisible, !isSuspended, answeredGeneration != dialogGeneration, let autoBlock, let autoBlockSeen else {
            return false
        }
        return clock.now() >= autoBlock.instant - .seconds(4) && autoBlockSeen >= autoBlock.instant - .seconds(10)
    }

    private var showsQuestionCard: Bool {
        if case .card(let card) = content { card.dialog.kind == .claudeQuestion } else { false }
    }

    private func readPreambleIfNeeded() {
        guard case .card(let card) = content, card.dialog.kind == .claudeQuestion,
              let readHistory = io.readHistory
        else {
            preambleRead?.cancel()
            preambleRead = nil
            return
        }
        let generation = dialogGeneration
        guard preambleGeneration != generation else { return }
        preambleRead?.cancel()
        preambleGeneration = generation
        terminalPreamble = nil
        publishPreamble()
        preambleRead = Task { [weak self] in
            let screen = try? await readHistory()
            guard !Task.isCancelled, let self,
                  self.dialogGeneration == generation,
                  self.preambleGeneration == generation,
                  self.showsQuestionCard,
                  let screen,
                  let dialog = ClaudeDialogParser.parse(screen).dialog, dialog.title == card.dialog.title
            else { return }
            self.terminalPreamble = ClaudeQuestionPreamble.text(above: dialog.rows.lowerBound, in: screen)
            self.preambleAnchor = self.lastEntryID
            self.publishPreamble()
        }
    }

    private func publishPreamble() {
        let shown = terminalPreamble.flatMap { text -> BlockedHistory.TerminalReply? in
            guard !ClaudeQuestionPreamble.isShown(text, in: recentProse) else { return nil }
            return .init(id: ChatEntryID("terminal-reply-\(preambleGeneration ?? 0)"), text: text)
        }
        if history.terminalReply != shown { history.terminalReply = shown }
    }

    /// Why the Agent is Blocked, said in place of the key pad, for a
    /// program whose prompt would act on its keys: only OpenCode. The
    /// first that applies: a subagent panel on `screen` covering the
    /// request, the newest turn's failure, or a likely failed model
    /// request.
    private func whyBlocked(on screen: ANSIScreen?, showsDialog: Bool = false) -> String? {
        if readRexRequests != nil, showsDialog || screen == nil {
            return String(localized: "Open this Agent’s terminal to review the current prompt. Chat needs one verified, unanswered request.")
        }
        if program == .devin {
            if let screen, let hint = DevinInputBox.guidance(screen) { return hint }
            return latestFailure ?? String(localized: "Open this terminal to review Devin’s current prompt.")
        }
        if program == .droid {
            if let screen, let specific = DroidInputBox.terminalGuidance(screen.rows.map(\.trimmedText)) { return specific }
            if let latestFailure { return latestFailure }
            return String(localized: "Open this Agent’s terminal to check the prompt. Chat could not verify a Droid action on this screen.")
        }
        guard !program.offersKeysWhenBlockedWithoutDialog else { return nil }
        if let screen, OpenCodeScreenReader.read(screen).route == .subagentPanel {
            return String(localized: "OpenCode's subagent panel covers its request. Close the panel in the terminal to answer it.")
        }
        if let latestFailure {
            // A question, an exclamation, an ellipsis or a full-width
            // period ends the sentence by itself; otherwise the note's own
            // period, in the note's language, ends it.
            return Self.endsSentence(latestFailure)
                ? String(
                    localized: "OpenCode stopped with an error: \(latestFailure) Chat sends no messages while OpenCode reports Blocked, so continue in the terminal.")
                : String(
                    localized: "OpenCode stopped with an error: \(latestFailure). Chat sends no messages while OpenCode reports Blocked, so continue in the terminal.")
        }
        return String(localized: "OpenCode reports Blocked, but its screen shows no question. This usually means the model request failed. Check the terminal.")
    }

    /// Within the moment around a dialog appearing or going, when Blocked
    /// with nothing on screen is expected.
    private var isQuiet: Bool {
        guard let quietSince else { return false }
        return clock.now() - quietSince < timing.unreadableAfter
    }

    private func clear(recoveringUnsentAnswers: Bool = false) {
        if content != .none { content = .none }
        if unreadableNote != nil { unreadableNote = nil }
        if progress != .ready { progress = .ready }
        unconfirmedFingerprint = nil
        waitingWhenSent = []
        if notice != nil { notice = nil }
        if autoBlock != nil { autoBlock = nil }
        autoBlockSeen = nil
        isCollapsed = false
        firstSeen = nil
        shownSessionCheck = nil
        displayedRexKey = nil
        degraded = nil
        keptDraft = nil
        if recoveringUnsentAnswers, !replacesComposer {
            recoverUnsentAnswers(excluding: nil)
        }
    }

    /// A recognized dialog as the generic card shows it.
    private static func excerpt(of dialog: BlockedDialog, on screen: ANSIScreen, reason: String) -> GenericDialogExcerpt {
        let rows = dialog.rows.clamped(to: screen.rows.indices)
        var numbered: [Int: String] = [:]
        let focused = dialog.focus.focusedOrdinal.flatMap(dialog.option)
        let focusTakesDigits = focused?.input == nil && focused?.role != .chat && !dialog.subject.showsPreviews
        for option in dialog.options where focusTakesDigits && option.input == nil {
            if let number = option.number { numbered[number] = option.label }
        }
        return GenericDialogExcerpt(
            rows: Array(screen.rows[rows]), numbered: numbered, reason: reason, fingerprint: dialog.fingerprint)
    }

    private static func isOpen(_ status: ChatToolActivity.Status) -> Bool {
        status == .running || status == .awaitingApproval
    }

    /// The newest turn's error, when that turn ended failed or its newest
    /// entry is the error: on one line, and cut after 200 characters.
    private static func latestFailure(in transcript: ChatTranscript) -> String? {
        // Without a turn of their own, the loaded entries are the turn
        // opened above them.
        let start =
            transcript.turns.last.flatMap { turn in transcript.entries.lastIndex { $0.id == turn.firstEntryID } } ?? 0
        let ending = transcript.turns.isEmpty ? transcript.precedingTurnEnd?.ending : transcript.turns.last?.ending
        let newestIsError = transcript.entries.last.flatMap(errorMessage) != nil
        guard ending == .failed || newestIsError,
            let message = transcript.entries[start...].reversed().lazy.compactMap(errorMessage).first
        else { return nil }
        var line = message.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if line.count > 200 {
            line = String(line.prefix(200)) + "…"
        } else if line.hasSuffix(".") {
            // The note's own period ends it.
            line.removeLast()
        }
        return line.isEmpty ? nil : line
    }

    private static func errorMessage(_ entry: ChatEntry) -> String? {
        guard case .notice(let notice) = entry.content, notice.kind == .error else { return nil }
        return notice.title
    }

    /// Whether `text` already ends its sentence, in English or Japanese
    /// punctuation, so the note adds no period of its own.
    private static func endsSentence(_ text: String) -> Bool {
        ["?", "!", "…", "。", "？", "！"].contains { text.hasSuffix($0) }
    }

    package static let changedMessage = String(localized: "This prompt changed. Check it before answering.")
    package static let cannotSendMessage = String(localized: "Heeler can't send that from here. Answer it in the terminal.")
    package static let closedMessage = String(localized: "The prompt had already closed, so your answer wasn't sent.")
    package static let autoBlockedMessage = String(
        localized: "No one answered in time, so Claude Code blocked the request.")
    private static let unreadMessage = String(localized: "Heeler couldn't read the Agent's screen, so nothing was sent.")
    private static let stoppedMessage = String(
        localized: "The dialog didn't respond the way Heeler expected, so it stopped. Finish here or in the terminal.")

    /// Why the answers stopped part way, then where to finish them.
    private static func finishThere(after reason: String) -> String {
        String(localized: "\(reason) Finish here or in the terminal.")
    }

    private static func reviewProblem(_ difference: QuestionForm.ReviewDifference?, program: ChatProgram) -> String {
        if program == .omp {
            guard case .question(let index) = difference else {
                return String(
                    localized: "Oh My Pi's review lists other answers than the card's, so Heeler didn't submit them. Check them here or in the terminal.")
            }
            return String(
                localized: "Oh My Pi's review doesn't match the card at question \(index + 1), so Heeler didn't submit the answers. Check them here or in the terminal.")
        }
        guard case .question(let index) = difference else {
            return String(
                localized: "Claude's review lists other answers than the card's, so Heeler didn't submit them. Check them here or in the terminal.")
        }
        return String(
            localized: "Claude's review doesn't match the card at question \(index + 1), so Heeler didn't submit the answers. Check them here or in the terminal.",
            comment: "Blocked card notice when Claude's review page lists another question or answer; %lld is the question number")
    }

    private static func ompBatchStartNotice(for page: BlockedDialog) -> String {
        if page.answersHeldByDraft {
            return DialogPlanError.composerDraft.message
        }
        if page.answersHeld {
            return String(localized: "Oh My Pi's question doesn't have focus. Answer it in the terminal.")
        }
        if page.focus.notesText != nil {
            return String(localized: "Save or close Oh My Pi's note editor before answering.")
        }
        if page.hasTypedText {
            return DialogPlanError.textFieldNotEmpty.message
        }
        return Self.changedMessage
    }

    private static func sendFailure(_ error: any Error) -> String {
        if let refusal = error as? HerdrCoreChatTyping.Refusal { return refusal.message }
        guard let error = error as? TransportError else {
            return String(localized: "Heeler couldn't reach the Agent, so the answer may not have gone.")
        }
        return String(
            localized: "Heeler couldn't reach the Agent, so the answer may not have gone. \(error.presentation.explanation)")
    }
}

extension DialogPlanError {
    /// Why a card sent nothing, for the card.
    package var message: String {
        switch self {
        case .unsupported(let reason): reason
        case .noSuchOption: String(localized: "That option isn't on the screen any more.")
        case .noFocus: String(localized: "Heeler can't tell which option is selected. Answer in the terminal.")
        case .textFieldNotEmpty:
            String(localized: "The dialog holds text typed in the terminal. Finish it there; Heeler never clears it.")
        case .needsText: String(localized: "Type an answer for this option first.")
        case .emptyText: String(localized: "Type something first.")
        case .multilineText: String(localized: "Use one line. A line break would answer early.")
        case .unsafeText: String(localized: "Remove tabs and control characters. The program would read them as keys.")
        case .emptySelection: String(localized: "Pick at least one answer.")
        case .composerDraft:
            String(localized: "Oh My Pi's input box holds a draft, so keys would go into it. Press Enter in the terminal to queue it, or clear it, then answer.")
        case .inputBoxText: Self.inputBoxTextNotice
        }
    }
}
