import Foundation
import Observation
import HeelerExtensionCore
import HeelerCore
import HeelerChatCore
import HeelerTransport

/// What one Agent's Chat reads through. ConsoleStore binds the closures
/// late to the Host's live connection, so a reconnect never strands them.
package struct AgentChatSource: Sendable {
    package let hostID: Host.ID
    /// The herdr session the Host connects to, which keys the cache.
    package let socketLocation: HerdrSocketLocation
    package let files: ChatHostFiles
    /// Re-reads the Agent's record (`agent.get`). herdr reports a changed
    /// session through no event, so Chat asks after status changes, and
    /// every few seconds while it shows an idle Agent.
    package var agentInfo: @Sendable () async throws -> Agent
    package let cache: any ChatTranscriptCache
    package let adapter: ChatTranscriptAdapter
    /// Where images Chat reads whole from the Host are kept, so showing one
    /// again does not read it again; nil keeps none.
    package var fileCache: HostFileCache? = nil
    /// Looks up only a saved binding for this exact Agent identity, waiting
    /// for the local directory to load. It never confirms a live session.
    package var cachedSession: @Sendable (Agent) async -> AgentSessionInfo? = { _ in nil }
    /// The processes in the Agent's foreground job (`pane.process_info`),
    /// which say how its program was launched; nil where nothing can read
    /// them.
    package var processInfo: (@Sendable () async throws -> PaneProcessInfo)?
    package var codexThreadHold: (@Sendable () async throws -> CodexThreadHold?)?
    package var isSavedChat: (@MainActor @Sendable () -> Bool)? = nil
    package var sessionSeed: @MainActor @Sendable () -> AgentSessionSeed? = { nil }
    package var movedTranscriptRoot: (@MainActor @Sendable (ConversationReference) -> String?)? = nil
    package var onConversationFollowed: (@MainActor @Sendable () -> Void)? = nil
    package var rememberSwitch: (@MainActor @Sendable (_ reported: String?, _ target: String) -> Void)? = nil
    package var forgetSwitch: (@MainActor @Sendable () -> Void)? = nil
    /// The Agent's pane, which a Blocked card reads and answers.
    package var screen: BlockedScreenIO = .unavailable
    package var memberApprovals: AgyMemberApprovalIO? = nil
    /// A herdr-core Host reports no session, so Chat checks the Agent's process
    /// in place of `agentInfo`, and only when Chat opens or an event says the
    /// answer may have changed, never on a timer (ADR 0034).
    package var sessionEvidence: (@Sendable () async throws -> ChatSessionEvidence)?
    /// Rex can read a manually selected rollout while its terminal is showing
    /// a different conversation held by the same foreground process.
    package var requiresIndependentInputSession = false
    /// The core session and core id, which key the cache beside the Host: nil
    /// on Herdr TUI, whose session the socket location names.
    package var coreScope: String?
    /// Listing and confirming candidates, where a check can find nothing (ADR 0034).
    package var picks: ChatPickIO?
    /// Notifies listeners when an Antigravity CLI chat binds or resolves its root conversation.
    package var onAgyConversationBound: (@MainActor @Sendable (_ root: String?, _ rootID: String?) -> Void)? = nil
    package var onProcessSessionBound: (@MainActor @Sendable (_ session: AgentSessionInfo, _ coreScope: String?) -> Void)? = nil
    /// Notifies listeners when live non-stale Background Work starts or stops holding active pace.
    package var onRunningBackgroundWorkChanged: (@MainActor @Sendable (Bool) -> Void)? = nil
    /// Notifies listeners when a Chat becomes visible so in-flight background
    /// prefetches of other Agents on the same Host can yield the SFTP channel.
    package var onDidBecomeVisible: (@MainActor @Sendable () -> Void)? = nil
    /// Notifies listeners when a visible Chat begins a network poll/open step so
    /// in-flight background prefetches yield SFTP immediately.
    package var onWillPerformVisibleRead: (@MainActor @Sendable () -> Void)? = nil
    package var onTranscriptAdvanced: (@MainActor @Sendable () -> Void)? = nil
    /// Yields hidden background-work loops while a foreground Chat is reading.
    package var yieldToVisibleChat: (@MainActor @Sendable () async -> Void)? = nil
    /// Whether any Chat on this Host is currently visible on screen.
    package var hasVisibleChatOnHost: (@MainActor @Sendable () -> Bool)? = nil
    package var isOnNativeWindows: @MainActor @Sendable () -> Bool = { false }
    package var yieldBeforeBackgroundPublish: (@MainActor @Sendable () async -> Void)? = nil

    package init(
        hostID: Host.ID,
        socketLocation: HerdrSocketLocation,
        files: ChatHostFiles,
        agentInfo: @escaping @Sendable () async throws -> Agent,
        cache: any ChatTranscriptCache,
        adapter: ChatTranscriptAdapter,
        fileCache: HostFileCache? = nil,
        cachedSession: @escaping @Sendable (Agent) async -> AgentSessionInfo? = { _ in nil },
        processInfo: (@Sendable () async throws -> PaneProcessInfo)? = nil,
        screen: BlockedScreenIO = .unavailable,
        sessionEvidence: (@Sendable () async throws -> ChatSessionEvidence)? = nil,
        requiresIndependentInputSession: Bool = false,
        coreScope: String? = nil,
        onRunningBackgroundWorkChanged: (@MainActor @Sendable (Bool) -> Void)? = nil
    ) {
        self.hostID = hostID
        self.socketLocation = socketLocation
        self.files = files
        self.agentInfo = agentInfo
        self.cache = cache
        self.adapter = adapter
        self.fileCache = fileCache
        self.cachedSession = cachedSession
        self.processInfo = processInfo
        self.screen = screen
        self.sessionEvidence = sessionEvidence
        self.requiresIndependentInputSession = requiresIndependentInputSession
        self.coreScope = coreScope
        self.onRunningBackgroundWorkChanged = onRunningBackgroundWorkChanged
    }
}

/// What a confirmed candidate goes through, keeping to the detail's core.
package struct ChatPickIO: Sendable {
    package var list: @MainActor @Sendable (TerminalCorePin?) async throws -> ChatCandidatesAnswer
    package var confirm:
        @MainActor @Sendable (ChatSessionCandidate, ChatSessionCandidates, TerminalCorePin?) async throws -> Void
    /// The send guard failed: forgets the choice on this device and removes its label.
    package var drop: @MainActor @Sendable () -> Void
    /// What Chat says once the choice is gone, in this Host's form.
    package var cannotTell: @MainActor @Sendable () -> ChatUnavailableReason
}

/// Chat's candidate list on request.
package enum ChatCandidatesState: Equatable, Sendable {
    case notAsked
    case loading
    case listed(ChatSessionCandidates)
    /// Why there is nothing to choose from.
    case unavailable(String)
}

/// Where the user's confirmation stands.
package enum ChatPickConfirmation: Equatable, Sendable {
    case none
    case saving
    case confirmed
    /// The core refused, or the write never went.
    case failed(String)
    /// The write went and no answer came. It may have landed, so it is not repeated.
    case outcomeUnknown
}

/// What a candidate holds, for the user to read before choosing it.
package enum ChatCandidatePreview: Equatable, Sendable {
    case conversation(title: String?, entries: [ChatEntry])
    case unreadable(String)
    case missing(String)

    private static let entryLimit = 40

    package static func read(
        _ reference: ConversationReference, cacheKey: ChatCacheKey, files: ChatHostFiles,
        adapter: ChatTranscriptAdapter, transcriptRoot: String?, directories: [String],
        context: ChatProjectionContext, reportsMissing: Bool = false, now: @escaping @Sendable () -> Date
    ) async -> Self {
        let engine = ChatConversationEngine(
            reference: reference, cacheKey: cacheKey, files: files, cache: VolatileChatTranscriptCache(),
            adapter: adapter, transcriptRoot: transcriptRoot, now: now)
        let snapshot = await engine.open(directories: directories, context: context)
        if case .unavailable(let reason) = snapshot.phase {
            switch reason {
            case .notFound(searchedAll: true), .awaitingFirstMessage:
                return reportsMissing ? .missing(reason.explanation) : .unreadable(reason.explanation)
            default: return .unreadable(reason.explanation)
            }
        }
        if let failure = snapshot.readFailure { return .unreadable(failure.presentation.message) }
        let entries = snapshot.transcript.entries.filter { entry in
            switch entry.content {
            case .user, .assistant: true
            default: false
            }
        }
        guard !entries.isEmpty else { return .unreadable(String(localized: "This conversation has no messages to show yet.")) }
        return .conversation(title: snapshot.transcript.title, entries: Array(entries.suffix(entryLimit)))
    }
}

package struct ChatTimeoutRetry: Equatable, Sendable {
    package static let persistentAttempts = 3

    package let attempts: Int
    package let nextAttempt: Date

    package var isPersistent: Bool { attempts >= Self.persistentAttempts }
}

/// One Agent's Chat (ADR 0024): the conversation herdr says the Agent is
/// in, followed while Chat shows.
///
/// A single loop makes every engine call in turn. The view's requests, an
/// older page or a retry, only set a flag and wake the loop, so a poll, a
/// page and a save never interleave on one transcript.
@MainActor
@Observable
package final class AgentChatStore {
    package var ampConnection: AmpChatConnection? { source.files.amp }
    private var ampBinding: AmpChatTarget?

    package var displayedAmpBinding: AmpChatTarget? {
        guard isHostConnected, !conversation.isFromCache, conversation.readFailure == nil,
            case .following(let path) = conversation.phase, let target = ampBinding,
            let thread = target.binding.thread, path == AmpRecordSource(thread: thread).path,
            followed?.sessionID == thread else { return nil }
        return target
    }
    package struct Timing: Sendable {
        package var activeInterval: Duration = .seconds(1)
        package var idleInterval: Duration = .seconds(4)
        package var visibleIdleInterval: Duration = .seconds(2)
        /// The active pace of a conversation read by query, each read an
        /// exec on the Host (ADR 0025).
        package var queryActiveInterval: Duration = .seconds(2)
        package var appendedRepollInterval: Duration = .milliseconds(250)
        package var appendedRepollBurst = 4
        package var timeoutBackoff: [TimeInterval] = [5, 10, 20, 30]
        /// How long after a change, a send or a status change polling stays
        /// at the active interval.
        package var activeLinger: TimeInterval = 15
        /// Waits before looking for a transcript again, one per failed look;
        /// the last repeats.
        package var locateBackoff: [TimeInterval] = [2, 4, 8, 16, 30]
        /// How often the Agent's record is re-read while it reports no
        /// session Chat can follow.
        package var sessionRecheck: TimeInterval = 5
        /// How often the record of an idle Agent is re-read while Chat
        /// shows it: `/clear`, `/new` or `/resume` typed in the terminal
        /// moves an idle Agent to another session without a status change.
        package var idleSessionRecheck: TimeInterval = 5
        /// How long after delivery a sent prompt may stay unrecorded before
        /// its echo says so, counted on the send's echo clock.
        package var echoTimeout: TimeInterval = 10
        /// How long after delivery the program's prompt log is first read
        /// for a send delivered while herdr reported the Agent neither
        /// Working nor Blocked (`ChatTranscriptAdapter.sendWitness`). The
        /// last read comes when the send's echo clock reaches `echoTimeout`.
        package var witnessFirstRead: TimeInterval = 2
        /// How long the log's size, a send's mark, may take to read. A mark
        /// still on its way when the send goes is dropped.
        package var witnessMarkTimeout: Duration = .seconds(1)
        package var witnessReadTimeout: Duration = .seconds(3)
        /// How long Pi or Oh My Pi stays idle before Chat looks in its input
        /// box for unrecorded sends, overdue or not, that the turn which
        /// just ended put back.
        package var returnCheckDelay: TimeInterval = 1
        /// How long after a confirmed pick's turn ends a read must start before its
        /// send guard judges the Transcript: the program may still be writing, a
        /// queued send may be about to start the next turn, and Pi's return check
        /// runs in this time.
        package var pickGuardSettle: TimeInterval = 2
        /// On herdr-core, how long after the Agent reports idle Chat checks its
        /// process once more while it can't tell, for a program that writes its
        /// evidence just after: Grok Build its `active_sessions.json` row, and Oh
        /// My Pi without its extension the open of its session file (ADR 0034).
        package var lateEvidenceCheck: [ChatProgram: TimeInterval] = [.grok: 3, .omp: 10]
        /// How long after a check that couldn't tell which conversation an Agent
        /// is in Chat checks again, one wait after another, when what names it
        /// comes with no event. On a Rex Host, Heeler's extension names a Pi or
        /// Oh My Pi conversation in a file just after the program starts (ADR
        /// 0056). On herdr-core, tmux and Rex, Droid 1.26.0 writes the log line
        /// that confirms the session its hook named 13 to 20 seconds later, in
        /// a batch. They count from the last check anything else asked for.
        package var unannouncedEvidenceChecks: [TimeInterval] = [2, 4, 8, 16]
        /// How often Chat reads an Antigravity CLI pane's screen to confirm or
        /// retire running Background Work while Chat is visible vs hidden.
        package var agyBackgroundTaskScreenCheckVisible: TimeInterval = 15
        package var agyBackgroundTaskScreenCheckHidden: TimeInterval = 30
        /// How long an Antigravity CLI subagent's own transcript stays idle
        /// before standing in for a missing parent `SYSTEM_MESSAGE`.
        package var agySubagentIdleSettle: TimeInterval = 5
        package var backgroundWorkStaleness = ChatBackgroundWork.Staleness()
        package var swarmWake: Duration = .seconds(1)
        package var swarmRetry: Duration = .seconds(5)
        package var swarmHidden: Duration = .seconds(10)
        package var swarmResting: Duration = .seconds(30)

        package init(
            activeInterval: Duration = .seconds(1),
            idleInterval: Duration = .seconds(4),
            locateBackoff: [TimeInterval] = [2, 4, 8, 16, 30],
            sessionRecheck: TimeInterval = 5,
            idleSessionRecheck: TimeInterval = 5,
            witnessMarkTimeout: Duration = .seconds(1),
            witnessReadTimeout: Duration = .seconds(3),
            agyBackgroundTaskScreenCheckVisible: TimeInterval = 15,
            agyBackgroundTaskScreenCheckHidden: TimeInterval = 30,
            agySubagentIdleSettle: TimeInterval = 5,
            backgroundWorkStaleness: ChatBackgroundWork.Staleness = ChatBackgroundWork.Staleness()
        ) {
            self.activeInterval = activeInterval
            self.idleInterval = idleInterval
            self.locateBackoff = locateBackoff
            self.sessionRecheck = sessionRecheck
            self.idleSessionRecheck = idleSessionRecheck
            self.witnessMarkTimeout = witnessMarkTimeout
            self.witnessReadTimeout = witnessReadTimeout
            self.agyBackgroundTaskScreenCheckVisible = agyBackgroundTaskScreenCheckVisible
            self.agyBackgroundTaskScreenCheckHidden = agyBackgroundTaskScreenCheckHidden
            self.agySubagentIdleSettle = agySubagentIdleSettle
            self.backgroundWorkStaleness = backgroundWorkStaleness
        }
    }

    /// A message in Chat's Composer, as the store matches it against the
    /// prompts the transcript records.
    package struct SentMessage: Equatable, Sendable {
        package let id: UUID
        /// What herdr typed: the draft after Chat's rewrite.
        package let text: String
        /// `agent.prompt` took it, or a herdr-core step got no answer: either
        /// way the program may record it.
        package let isDelivered: Bool
        /// It stayed in the Agent's input box, or a herdr-core step got no answer, so it
        /// may never have reached the program, and a Transcript without it proves nothing.
        package var mayNotHaveGone = false

        package init(
            id: UUID,
            text: String,
            isDelivered: Bool,
            mayNotHaveGone: Bool = false
        ) {
            self.id = id
            self.text = text
            self.isDelivered = isDelivered
            self.mayNotHaveGone = mayNotHaveGone
        }
    }

    /// Where a sent message stands against the transcript.
    package enum SendStatus: Equatable, Sendable {
        case awaiting
        /// The transcript recorded it; its entry replaces the echo.
        case recorded
        /// Still unrecorded once its echo clock reaches `Timing.echoTimeout`.
        case overdue
        /// Unrecorded, and its text sits in the idle Agent's input box: Pi
        /// and Oh My Pi put a steer the turn had not taken back there when
        /// Esc stops the turn, and never record it. A recorded copy still
        /// wins, and a later read of the box that no longer finds it makes
        /// it discarded.
        case returned
        /// Returned, then gone from the input box without the transcript
        /// recording it, such as when the user cleared it in the terminal.
        /// The box is not looked at for it again; only a recorded copy,
        /// such as one the terminal sent, still settles it.
        case discarded
        /// Overdue, and the program said on screen that it would not do
        /// it, saying so here: Pi and Oh My Pi print "Compaction failed"
        /// for a `/compact` with nothing to compact and record nothing. A
        /// recorded copy still wins.
        case refused(String)
        /// Unrecorded, and the program's prompt log names one other session
        /// as the one that took it (`ChatTranscriptAdapter.sendWitness`). A
        /// recorded copy, such as one the terminal sent, still wins.
        case misdirected
        /// Unrecorded and no longer worth an echo: it went into an earlier
        /// conversation, was sent before this store was watching, or was
        /// discarded, refused or misdirected and the transcript has recorded
        /// a prompt since.
        case abandoned
    }

    /// Who asked for earlier messages.
    private enum OlderRequest {
        /// The timeline, as the reader neared the top.
        case automatic
        /// The user: Load Earlier Messages or Retry.
        case user
        case send
        case latestPrompt
    }

    package let agentID: ConsoleAgent.ID
    package let program: ChatProgram
    /// Built timeline rows, Markdown memos, and measured row heights kept
    /// across surface mounts while this Agent's Chat store lives.
    package let timeline = ChatTimelineModel()
    package let swarm = ChatSwarmModel()
    /// The conversation as last read, or why there is none.
    package private(set) var conversation: ChatConversationSnapshot
    /// Whether a Chat view is showing this conversation.
    package private(set) var isVisible = false
    package private(set) var isReadingSavedCopy = true
    /// Changes whenever Chat starts following another conversation, which
    /// the timeline opens at its end instead of diffing into.
    package private(set) var conversationGeneration = 0
    package private(set) var followGeneration = 0
    @ObservationIgnored private var lastFollow = Follow(generation: 0, follows: false)
    /// Each message `updateSends(_:)` reported, by Composer message id.
    package private(set) var sendStatuses: [UUID: SendStatus] = [:]

    package func isSendRecorded(_ id: UUID) -> Bool {
        sendStatuses[id] == .recorded
    }
    /// The dialog the Agent waits on while herdr reports it Blocked.
    package let blocked: BlockedCardStore
    package let memberApprovals: AgyMemberApprovalStore
    package let sideNote: SideNoteStore?
    /// Output read again for expanded tool rows in this conversation.
    package private(set) var outputs = ChatToolOutputs()
    package private(set) var shellCommands = ChatShellCommandHistory()
    /// The Subagents, Workflows, and background commands the conversation's
    /// program runs beside it, as last read.
    package private(set) var backgroundWork = ChatBackgroundWork()
    private struct RetiredFinishedWorkKey: Hashable {
        let id: String
        let state: ChatBackgroundWorkItem.State
        let endOffset: UInt64?
        let endedAt: Date?

        init(_ item: ChatBackgroundWorkItem) {
            id = item.id
            state = item.state
            endOffset = item.endOffset
            endedAt = item.endedAt
        }
    }
    private var retiredStripWork: Set<RetiredFinishedWorkKey> = []
    private var retiredStripStepsOffset: UInt64?

    package var isFinishedBackgroundWorkRetiredFromStrip: Bool {
        if hasAwaitingSendOnClosedTurn { return true }
        let finished = backgroundWork.rows.filter { !$0.isRunning }
        guard !finished.isEmpty else { return false }
        return finished.allSatisfy { retiredStripWork.contains(RetiredFinishedWorkKey($0.item)) }
    }

    package var isStripStepsRetired: Bool {
        if hasAwaitingSendOnClosedTurn { return true }
        guard let steps = conversation.transcript.steps else { return false }
        return retiredStripStepsOffset == steps.updatedAtOffset
    }

    private var hasAwaitingSendOnClosedTurn: Bool {
        let statuses = sendStatuses
        let latestTurnEnding =
            conversation.transcript.turns.isEmpty
            ? conversation.transcript.precedingTurnEnd?.ending
            : conversation.transcript.turns.last?.ending
        guard !statuses.isEmpty, latestTurnEnding != nil else { return false }
        return sends.contains { send in
            send.generation == conversationGeneration
                && !send.isOrphan
                && statuses[send.id] == .awaiting
        }
    }
    package private(set) var agySideQuestions: AgySideQuestionSnapshot?
    package private(set) var sideChat = ChatSideChat()
    @ObservationIgnored private var stoppingSideQuestions: [UUID: Task<ChatSideQuestionControl.Outcome, Never>] = [:]
    @ObservationIgnored private var dismissingSideQuestionOverlays: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var dismissedSideQuestionOverlays: Set<UUID> = []
    @ObservationIgnored private var sideQuestionsHoldActivePace = false
    @ObservationIgnored private var sideQuestionScreenCheck: SideQuestionScreenCheck?
    package private(set) var artifacts = ChatArtifactSnapshot()
    /// Isolated boolean for `ChatTurnSignals.isBackgroundWorkRunning` so 1-second
    /// Background Work progress updates do not invalidate `AgentChatSurfaceView`.
    package private(set) var isBackgroundWorkRunningForTurns = false

    /// Whether a visible Chat is still confirming its initial transcript open
    /// or filling its initial screen, so background prefetches and secondary
    /// Host reads yield the SFTP channel until the screen settles.
    package var isPerformingForegroundInitialLoad: Bool {
        guard isVisible, !isSuspended, isHostConnected else { return false }
        if olderRequest == .automatic || olderRequest == .latestPrompt { return true }
        if conversation.isFromCache, conversation.readFailure == nil { return true }
        if case .locating = conversation.phase, conversation.readFailure == nil { return true }
        return false
    }

    @ObservationIgnored package private(set) var isPerformingVisibleStep = false
    @ObservationIgnored package private(set) var isPerformingPreemptingVisibleStep = false
    @ObservationIgnored private var needsUserRequestedVisibleRead = false
    @ObservationIgnored private var isRunningUnviewedPrefetch = false

    package var hasPendingPreemptingVisibleRead: Bool {
        guard isVisible, !isSuspended, isHostConnected else { return false }
        if needsFastInitialOpen || needsUserRequestedVisibleRead || isRetrying { return true }
        return olderRequest != nil && !isBackingOffTimeout
    }

    package var shouldPreemptBackgroundPrefetch: Bool {
        isPerformingForegroundInitialLoad || isPerformingPreemptingVisibleStep || hasPendingPreemptingVisibleRead
    }
    @ObservationIgnored private var warmedPrefetchKey: (generation: Int, revision: Int, turns: Int)?
    @ObservationIgnored private var prefetchEntriesRevision = 0

    package var hasRunningBackgroundWork: Bool {
        isHostConnected
            && ((backgroundWork.holdsActivePace && canRetireBackgroundWork) || swarm.holdsActivePace)
    }

    private var canRetireBackgroundWork: Bool {
        program != .agy || hasBeenShown || !source.screen.readOpensAttach
    }
    /// Codex's visible model catalog (`models_cache.json` on the Host, or
    /// built-in presets before a cache file exists).
    package private(set) var codexModelCatalog = CodexModelCatalog.fallback
    /// A send the program recorded in another session, which holds every
    /// send until the user is back in this conversation. Only the prompt
    /// log sets it; what the screen shows is read afresh at each send.
    package private(set) var sessionConcern: ChatSessionConcern?
    /// Why the conversation herdr reports may not be the one in the Agent's
    /// terminal, read from how the program was launched. It describes the
    /// process, so it outlives a change of conversation.
    package private(set) var launchNotice: ChatLaunchNotice?
    /// Whether a read of the launch has finished, so a missing notice
    /// means none rather than not known yet.
    package private(set) var hasCheckedLaunch = false
    /// The candidate list the user asked for.
    package private(set) var candidates = ChatCandidatesState.notAsked
    /// Where the user's confirmation of a candidate stands.
    package private(set) var pickConfirmation = ChatPickConfirmation.none
    package private(set) var switchListing = ChatSwitchListing.notAsked
    @ObservationIgnored package private(set) var switchHold: ChatSwitchHold?
    @ObservationIgnored private var hasReportedSession = false
    @ObservationIgnored private var switchFollowTask: Task<Void, Never>?
    @ObservationIgnored private var switchConfirmTask: Task<Void, Never>?
    @ObservationIgnored private var pendingSwitchTarget: String?
    /// From `retry()` until a turn of the loop that began after it ends,
    /// so Check Again shows the look it asked for.
    package private(set) var isRetrying = false
    package private(set) var timeoutRetry: ChatTimeoutRetry?

    /// Until the first read of the launch, waiting for a session may be
    /// the notice's case, which a prompt won't end: Chat keeps looking
    /// rather than ask for one.
    package var isCheckingLaunch: Bool {
        program.mayShareSessionServer && source.processInfo != nil && !hasCheckedLaunch
    }

    /// On herdr-core, a check found the program in another conversation of
    /// its own (`/clear` in Claude Code) and Chat moved there with no Send
    /// waiting on it. The draft may have been written for the last one, so
    /// the next Send stops once, as a Send whose own check moves Chat does,
    /// unless the draft changed since.
    @ObservationIgnored private var movedSinceDraft = false
    /// The Composer's draft as last seen (`draftDidChange`), and what it held
    /// when Chat moved: a refused Send puts the same text back, which is no
    /// draft written since.
    @ObservationIgnored private var composerDraft = ""
    @ObservationIgnored private var draftAtMove = ""
    /// When the one check `Timing.lateEvidenceCheck` allows after an idle report
    /// is due. Only a running loop, which a Chat on screen keeps, takes it; one
    /// overdue when Chat opens is the check opening makes anyway.
    @ObservationIgnored private var lateEvidenceCheckAt: Date?
    /// How many of `Timing.unannouncedEvidenceChecks` were taken since a check
    /// that an event, the user or opening Chat asked for.
    @ObservationIgnored private var unannouncedEvidenceChecksTaken = 0
    @ObservationIgnored private var isLaunchingEvidence = false
    package var droidSessionID: String? { program.pinsComposerToSession ? followed?.sessionID : nil }
    package var tracksConversationDraft: Bool { program.pinsComposerToSession || source.requiresIndependentInputSession }

    /// A Rex socket can start serving a different instance. Even a matching
    /// program session ID there must not inherit the old server's draft.
    package var composerSessionID: String? {
        if program.pinsComposerToSession {
            if source.requiresIndependentInputSession {
                guard let scope = source.coreScope, let target = displayedDroidTarget, target.rexServerScope == scope else { return nil }
                return target.draftID(for: program)
            }
            return program == .devin ? displayedDroidTarget?.draftID(for: program) : droidSessionID
        }
        guard source.requiresIndependentInputSession, let scope = source.coreScope else { return nil }
        if let followed { return [scope, program.rawValue, followed.draftSessionID].joined(separator: "\0") }
        guard case .noConversationYet = evidenceReason else { return nil }
        return [scope, program.rawValue, "", firstDraftID.uuidString].joined(separator: "\0")
    }

    /// The first prompt can start a conversation. Its provisional owner is
    /// local to this Chat, until a host check supplies a real session ID.
    private let firstDraftID = UUID()

    package func confirmSessionBeforeSend(
        for composer: AgentComposerStore,
        prefetchedDroidTarget: DroidDialogTarget? = nil
    ) async -> String? {
        if let reason = await confirmSessionBeforeSend(prefetchedDroidTarget: prefetchedDroidTarget) {
            return reason
        }
        return tracksConversationDraft && !composer.draftMatches(composerSessionID) ? program.draftOwnerGuidance : nil
    }

    package func composerWriteCheck(for composer: AgentComposerStore) -> ComposerSessionCheck? {
        guard let check = composerSessionInputCheck else { return nil }
        let owner = composerSessionID
        let shown = followed
        return { [weak self, weak composer] checkedTarget in
            guard let self, let composer, let owner, !Task.isCancelled, self.composerSessionID == owner,
                  composer.draftMatches(owner) else { return false }
            if let target = checkedTarget {
                // The same fresh target used to verify the input box also names
                // the official conversation. A later key gets its own read.
                guard self.program.pinsComposerToSession, self.source.requiresIndependentInputSession,
                      let scope = self.source.coreScope, target.rexServerScope == scope,
                      self.displayedDroidTarget == target, target.draftID(for: self.program) == owner,
                      let shown, let id = target.sessionID,
                      self.followed?.namesSameSession(as: shown) == true else { return false }
                return shown.namesSameSession(as: ConversationReference(program: self.program, sessionID: id))
            }
            guard await check() else { return false }
            return !Task.isCancelled && self.composerSessionID == owner && composer.draftMatches(owner)
        }
    }
    package private(set) var displayedDroidTarget: DroidDialogTarget?

    /// A Stop button belongs to the recorded turn on screen, even when the
    /// same Droid process opens another conversation or starts another turn.
    package func droidStopVerification() -> ChatStopVerification {
        let session = composerSessionID
        let turn = activeRecordedTurn
        return { [weak self] in
            guard let self, let session, let turn, self.composerSessionID == session,
                  self.activeRecordedTurn == turn, await self.confirmSessionBeforeSend() == nil else { return false }
            guard await self.performVerifiedStep() else { return false }
            return self.composerSessionID == session && self.activeRecordedTurn == turn
        }
    }

    package static let rexReadOnlyConversation = String(localized: "This conversation is open for reading. Use the terminal for input until Rex can verify the active conversation.")
    package static let rexUnconfirmedConversation = String(localized: "Heeler couldn't confirm that the terminal is still in this conversation, so it sent nothing. Check the terminal, then try again.")
    package static let rexUnconfirmedAfterPaste = String(localized: "Heeler couldn't confirm that the terminal is still in this conversation, so the message was not submitted. The text may still be in the Agent's input.")

    package var composerSessionInputCheck: ChatSessionInputCheck? {
        if ampConnection?.isReadOnly == true { return { false } }
        return source.requiresIndependentInputSession ? independentInputSession(allowFirstPrompt: true) : nil
    }

    private func independentInputSession(allowFirstPrompt: Bool = false) -> ChatSessionInputCheck {
        let shown = followed
        return { [weak self] in
            guard let self, let read = self.source.sessionEvidence else { return false }
            let fresh = try? await ProcessIdentityCache.withCache(self.processIdentityCache) {
                try await read()
            }
            guard let fresh, !Task.isCancelled else { return false }
            switch fresh {
            case .bound(let id, _, _), .picked(let id, _):
                guard let shown, self.followed?.namesSameSession(as: shown) == true else { return false }
                return ConversationReference(program: self.program, sessionID: id).namesSameSession(as: shown)
            case .unavailable(.noConversationYet):
                return allowFirstPrompt && shown == nil && self.followed == nil && !self.program.pinsComposerToSession
            default:
                return false
            }
        }
    }

    private func unnamedInputSession(_ reason: ChatUnavailableReason) -> ChatSessionInputCheck {
        { [weak self] in
            guard let self, let read = self.source.sessionEvidence else { return false }
            let fresh = try? await ProcessIdentityCache.withCache(self.processIdentityCache) {
                try await read()
            }
            return !Task.isCancelled && fresh == .unavailable(reason) && self.followed == nil
        }
    }

    private func readRexRecord() async -> ChatConversationSnapshot? {
        guard let engine, let followed else { return nil }
        let snapshot = await engine.poll(context: projectionContext)
        guard case .following(let file) = snapshot.phase, snapshot.readFailure == nil,
              !snapshot.isFromCache, !snapshot.hasUnreadRecords, snapshot.readOffset > 0 else { return nil }
        if !snapshot.isReadByQuery {
            // A JSONL writer can append a result while the card is open, or leave its newest line incomplete.
            let end = try? await source.files.read(.init(path: file, offset: snapshot.readOffset - 1, maxBytes: 2))
            guard end?.length == snapshot.readOffset, end?.data == Data([0x0a]) else { return nil }
        }
        guard !Task.isCancelled, engine === self.engine, self.followed?.namesSameSession(as: followed) == true
        else { return nil }
        return snapshot
    }

    /// A Rex Stop is addressed to the independently bound conversation and
    /// its open recorded turn. A manual pick can show either of two rollouts
    /// the same process is holding, while Esc always goes to its current one.
    package func rexStopVerification() -> ChatStopVerification {
        if ampConnection?.isReadOnly == true { return { false } }
        return openTurnStopVerification(admitsPick: false)
    }

    package func processBoundStopVerification() -> ChatStopVerification {
        guard conversation.transcript.turns.isEmpty else {
            let verify = openTurnStopVerification(admitsPick: program != .codex)
            return { [weak self] in
                guard await verify(), let self else { return false }
                return !self.program.confirmsSessionBeforeSend || self.coreTitleConcern == nil
            }
        }
        let generation = conversationGeneration
        return { [weak self] in
            guard let self else { return false }
            return !Task.isCancelled && self.conversationGeneration == generation
                && self.conversation.transcript.turns.isEmpty
        }
    }

    private func openTurnStopVerification(admitsPick: Bool) -> ChatStopVerification {
        let shown = followed
        let turn = activeRecordedTurn
        let pinnedSession = composerSessionID
        return { [weak self] in
            guard let self, let shown, let turn, let evidence = self.source.sessionEvidence,
                  self.followed?.namesSameSession(as: shown) == true, self.activeRecordedTurn == turn,
                  !self.program.pinsComposerToSession || (pinnedSession != nil && self.composerSessionID == pinnedSession)
            else { return false }
            guard await self.performVerifiedStep(), self.activeRecordedTurn == turn else { return false }
            let liveEvidence = try? await ProcessIdentityCache.withCache(self.processIdentityCache) {
                try await evidence()
            }
            guard let id = Self.stopSessionID(in: liveEvidence, admitsPick: admitsPick) else { return false }
            return !Task.isCancelled && ConversationReference(program: self.program, sessionID: id).namesSameSession(as: shown)
                && self.followed?.namesSameSession(as: shown) == true && self.activeRecordedTurn == turn
                && (!self.program.pinsComposerToSession || self.composerSessionID == pinnedSession)
        }
    }

    private static func stopSessionID(in evidence: ChatSessionEvidence?, admitsPick: Bool) -> String? {
        switch evidence {
        case .bound(let id, _, _)?: id
        case .picked(let id, _)? where admitsPick: id
        default: nil
        }
    }

    package var hasActivePinnedTurn: Bool { program.pinsComposerToSession && activeRecordedTurn != nil }
    package var isWorkingWithoutStatus: Bool {
        isDroidWithoutStatus && hasActivePinnedTurn && !lastTurnPredatesDroid
    }
    package var turnActivity: ChatAgentActivity {
        isDroidWithoutStatus && lastTurnPredatesDroid ? .idle : ChatAgentActivity(agent.status)
    }

    private var isDroidWithoutStatus: Bool {
        program == .droid && ChatAgentActivity(agent.status) == .unknown
            && !source.screen.holdsDialogsWhileUnknown && source.isOnNativeWindows()
    }

    private var lastTurnPredatesDroid: Bool {
        guard let turnStart = conversation.transcript.turns.last?.startedAt,
              let droidStart = displayedDroidTarget.flatMap({ HerdrCoreSessionBinder.date(ofWindowsFileTime: $0.start) })
        else { return false }
        return turnStart < droidStart
    }

    private var activeRecordedTurn: ChatEntryID? {
        guard case .following = conversation.phase, !conversation.isFromCache, !conversation.hasUnreadRecords,
              conversation.readFailure == nil, let last = conversation.transcript.turns.last,
              last.ending == nil else { return nil }
        return last.firstEntryID
    }
    package var droidScreen: BlockedScreenIO { source.screen }
    package var droidTaskActionInFlight = false
    @ObservationIgnored package var droidTaskStops: Set<String> = []
    @ObservationIgnored private let source: AgentChatSource
    @ObservationIgnored private let processIdentityCache: ProcessIdentityCache
    package var identityCache: ProcessIdentityCache { processIdentityCache }

    @MainActor
    private final class InFlightEvidenceRead {
        let id = UUID()
        let revision: Int
        let leavesLabels: Bool
        var task: Task<Void, Never>?
        var continuations: [UUID: CheckedContinuation<(ChatSessionEvidence, DroidDialogTarget?), any Error>] = [:]
        var result: Result<(ChatSessionEvidence, DroidDialogTarget?), any Error>?

        init(revision: Int, leavesLabels: Bool) {
            self.revision = revision
            self.leavesLabels = leavesLabels
        }
    }

    @ObservationIgnored private var inFlightEvidenceRead: InFlightEvidenceRead?
    /// Where this Agent's images are kept, as `source.fileCache` allows.
    @ObservationIgnored private let keptFiles: ChatImagePreviewReader.Kept?
    /// The pane as a Blocked card types into it: on a herdr-core Host, each
    /// step only while the process read last still holds the terminal.
    package var screenIO: BlockedScreenIO { source.screen }
    /// The pictures image rows show, read over the same Host connection.
    @ObservationIgnored package let thumbnails: ChatImageThumbnails
    @ObservationIgnored private let timing: Timing
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored package private(set) var agent: Agent
    @ObservationIgnored package var workspaceRoot: String?
    /// Whether this conversation has had a live read. Until then the
    /// Background Work list stays empty: saved work alone could have ended
    /// long ago (ADR 0024).
    @ObservationIgnored private var hasReadLive = false
    /// What herdr last said the Agent's session is.
    @ObservationIgnored private var resolution: ConversationReference.Resolution
    /// A session the transcript says the conversation continued in, until
    /// herdr reports a session of its own.
    @ObservationIgnored private var continuedSession: ConversationReference?
    private var followed: ConversationReference?

    package var followedConversation: ConversationReference? {
        if program == .agy, let agyRootSessionID { return ConversationReference(program: .agy, sessionID: agyRootSessionID) }
        return followed
    }
    /// The root conversation's id for the Antigravity CLI transcript now
    /// followed, and every session id (root or subagent) already found to
    /// resolve to it. herdr's `PreInvocation` hook reports each subagent step
    /// under the subagent's own `conversationId` while the terminal stays in
    /// the root conversation.
    @ObservationIgnored private var agyRootSessionID: String?
    @ObservationIgnored private var agySessionFamily: Set<String> = []
    /// The conversation herdr still reports after the program left it for
    /// its home screen, and the terminal title it had there. Reports of it
    /// read as no report until the program shows it again or herdr reports
    /// another (`checkStartScreen`).
    @ObservationIgnored private var staleSession: ConversationReference?
    @ObservationIgnored private var staleTitle: String?
    private enum CodexReportCheck: Equatable {
        case held(ConversationReference)
        case unverified(ConversationReference)
        case foreign(ConversationReference, onSharedServer: Bool)

        var reference: ConversationReference {
            switch self {
            case .held(let reference), .unverified(let reference), .foreign(let reference, _): reference
            }
        }
    }
    @ObservationIgnored private var codexReportCheck: CodexReportCheck?
    @ObservationIgnored private var codexHoldUnreadable = false
    @ObservationIgnored private var needsCodexHoldCheck = false
    @ObservationIgnored private var codexHoldCheckFailedAt: Date?
    /// Whether the last check bound a confirmed pick, which a send guard watches.
    private var followsPick = false
    /// Sends made on the pick, until a turn's end says whether each arrived.
    @ObservationIgnored private var pickGuardSends: Set<UUID> = []
    @ObservationIgnored private var pickGuardTurnEnd: Date?
    /// When the last read began that reached the end of what the source holds. Only
    /// such a read shows a message is not there, or which turn is the open one
    /// (`hasReadSinceTurnStarted`).
    @ObservationIgnored private var readToEndStartedAt: Date?
    /// Candidates the user has read, the only ones a confirmation may name.
    @ObservationIgnored private var previewedCandidates: Set<String> = []
    /// Why the last check of the Agent's process bound nothing.
    private var evidenceReason: ChatUnavailableReason? {
        didSet {
            guard followed == nil,
                  Self.awaitsFirstPrompt(oldValue) != Self.awaitsFirstPrompt(evidenceReason)
                    || (oldValue == nil) != (evidenceReason == nil)
            else { return }
            blocked.displayedInputSessionChanged()
        }
    }

    @ObservationIgnored private var hasRunSinceEvidence = false

    private static func awaitsFirstPrompt(_ reason: ChatUnavailableReason?) -> Bool {
        guard case .noConversationYet? = reason else { return false }
        return true
    }
    /// Where the last check that bound says the Agent keeps its Transcripts,
    /// and the directory it filed this conversation under, if it said.
    @ObservationIgnored private var evidenceRoot: String?
    @ObservationIgnored private var evidenceDirectory: String?
    @ObservationIgnored private var engineTranscriptRoot: String?
    /// Retry asks the start-screen watch for a look at the screen.
    @ObservationIgnored private var screenCheckRequested = false
    /// Counts calls to `retry()`, so a turn ends `isRetrying` only when
    /// no retry came after it began.
    @ObservationIgnored private var retryRequests = 0
    /// Whether the next visible step reads how the program was launched.
    @ObservationIgnored private var needsLaunchCheck = true
    @ObservationIgnored private var lastLaunchCheck: Date?
    /// Whether the last read of the launch failed, which the next session
    /// recheck tries again.
    @ObservationIgnored private var launchCheckFailed = false
    /// The transport reads no processes, so Chat stops asking.
    @ObservationIgnored private var launchCheckUnavailable = false
    @ObservationIgnored private var engine: ChatConversationEngine?
    @ObservationIgnored private var restored = false
    @ObservationIgnored private var appliedRevision: Int?
    @ObservationIgnored private var needsAgentRefresh = true
    @ObservationIgnored private var needsDeferredAgentRefresh = false
    @ObservationIgnored private var needsFastInitialOpen = false
    @ObservationIgnored private var earlyOpen: EarlyOpen?
    @ObservationIgnored private var sessionRecordRevision = 0
    @ObservationIgnored private var lastAgentRefresh: Date?
    @ObservationIgnored private var lastAgentSnapshotAt: Date
    /// Agent queries and transcript reads recover independently.
    @ObservationIgnored private var agentRefreshFailure: TransportError?
    /// One Agent query lost to the link can be a passing stall, which the
    /// connection owner handles and shows by itself. A second in a row, in the
    /// same stretch on screen, is news.
    @ObservationIgnored private var consecutiveAgentRefreshLinkFailures = 0
    @ObservationIgnored private var transcriptReadFailure: TransportError?
    /// A page above the oldest message shown that waits for the loop, by
    /// who asked for it.
    @ObservationIgnored private var olderRequest: OlderRequest?
    @ObservationIgnored private var sendReadBackStart: (layout: Int, windowStart: UInt64)?
    @ObservationIgnored private var latestPromptSearchStart: (layout: Int, windowStart: UInt64)?
    /// A long request for older history takes turns with looking for what
    /// the Agent writes, so the newest rows never wait for the oldest.
    @ObservationIgnored private var pollsBeforeNextOlderPage = false
    /// Look for the transcript's file again before the next read: Codex
    /// continues an undone thread in a new file and leaves the old one
    /// unchanged, so following it alone never shows the new turns.
    @ObservationIgnored private var needsRelocate = false
    @ObservationIgnored private var nextOpen: Date?
    @ObservationIgnored private var failedOpens = 0
    @ObservationIgnored private var stepReadTheHost = false
    @ObservationIgnored private var lastActivity: Date?
    @ObservationIgnored private var appendingPollStreak = 0
    @ObservationIgnored private var lastPollSeconds: TimeInterval = 0
    @ObservationIgnored private var lastSnapshotReadAt: Date?
    @ObservationIgnored private var isSuspended = false
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var loopID: UUID?
    @ObservationIgnored private var isWatchingWhileHidden = false
    @ObservationIgnored private var hasPrefetched = false
    @ObservationIgnored package private(set) var hasBeenShown = false
    @ObservationIgnored private var hasEnded = false
    private var isUnseenBackgroundRead: Bool { !hasBeenShown && (isWatchingWhileHidden || isRunningUnviewedPrefetch) }
    @ObservationIgnored private var lastReportedRunningBackgroundWork = false
    @ObservationIgnored private var finishing: Task<Void, Never>?
    @ObservationIgnored private var postOpenSaveTask: Task<Void, Never>?
    @ObservationIgnored private var shellCommandPollTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var postOpenSecondaryTask: Task<Void, Never>?
    @ObservationIgnored private var postOpenSecondaryToken: UUID?
    @ObservationIgnored private var postOpenSecondaryNeedsRefresh = false
    @ObservationIgnored private var postOpenParallelRefreshTask: Task<ParallelRefreshResult, Never>?
    @ObservationIgnored private var sleeper: Task<Void, Never>?
    @ObservationIgnored private var wakeRequested = false
    /// The Chat views on screen; the conversation is followed while any is.
    @ObservationIgnored private var viewers: Set<UUID> = []
    @ObservationIgnored private var sends: [TrackedSend] = []
    @ObservationIgnored private var recordedEntryBySend: [UUID: ChatEntryID] = [:]
    @ObservationIgnored private var withdrawnSends: [TrackedSend] = []
    @ObservationIgnored private var withdrawnEntries: Set<ChatEntryID> = []
    @ObservationIgnored private var withdrawnRevision = 0
    /// Sends the input box was last seen holding, which stay `.returned`
    /// until the transcript records them or a later read of the box no
    /// longer finds them.
    @ObservationIgnored private var returnedSends: Set<UUID> = []
    /// Returned sends a later read of the box no longer found, which stay
    /// `.discarded` unless the transcript records them.
    @ObservationIgnored private var discardedSends: Set<UUID> = []
    /// Returned sends the box was seen holding among more text, which the
    /// user added in the terminal: a recorded prompt that contains one
    /// settles it, since what the user sent is that text and more.
    @ObservationIgnored private var extendedSends: Set<UUID> = []
    /// Sends already looked for in the input box since the Agent last
    /// turned idle: each idle spell reads the screen once for them.
    @ObservationIgnored private var returnChecked: Set<UUID> = []
    /// What the program said on screen about each refused send.
    @ObservationIgnored private var refusedSends: [UUID: String] = [:]
    /// Overdue `/compact` sends already looked for on the screen, once each.
    @ObservationIgnored private var compactChecked: Set<UUID> = []
    /// When the screen last showed a `/compact` send's compaction running:
    /// its echo waits `Timing.echoTimeout` from then, not from delivery.
    @ObservationIgnored private var compactingSeen: [UUID: Date] = [:]
    /// Each send's witness, for a program that logs its prompts.
    @ObservationIgnored private var witnesses: [UUID: WitnessState] = [:]
    /// The latest mark taken for each send, kept so tests can wait for them.
    @ObservationIgnored private var witnessMarks: [UUID: Task<Void, Never>] = [:]
    /// Sends the prompt log says another session took.
    @ObservationIgnored private var misdirectedSends: Set<UUID> = []
    /// When the last transcript read applied to this conversation started:
    /// a session check trusts the transcript once one started after herdr
    /// last reported the Agent idle.
    @ObservationIgnored private var lastReadStartedAt: Date?
    /// Transcript reads begun, and the latest of them that applied to this
    /// conversation, numbered in order (`readAgain(within:until:)`).
    @ObservationIgnored private var readsBegun = 0
    @ObservationIgnored private var lastAppliedRead = 0
    @ObservationIgnored private var stepGateOccupied = false
    @ObservationIgnored private var stepGateWaiters: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []
    /// When herdr last reported the Agent idle, while it still is.
    @ObservationIgnored private var idleSince: Date?
    /// When herdr last reported a turn starting. Esc puts back only the
    /// steers queued in the turn it stops, so sends delivered before this
    /// are never looked for in the box.
    @ObservationIgnored private var turnStartedAt: Date?
    /// When herdr last reported the Agent Working or Blocked, while it
    /// still does, and the earlier spells it did so that ended after the
    /// oldest send still awaiting its echo was delivered: a program whose
    /// echo clock stops while it works leaves them out of that clock.
    @ObservationIgnored private var busySince: Date?
    @ObservationIgnored private var busySpells: [(start: Date, end: Date)] = []
    /// Recorded prompts already taken by a send in the current
    /// conversation: one recorded copy answers one send. Keyed by entry for
    /// a program whose entries outlive a rewrite of its file, otherwise by
    /// offset within one layout of the file. The value is when the send
    /// that took it was delivered.
    @ObservationIgnored private var claimedPrompts: [String: Date] = [:]
    /// Image paths carried by sends that claimed prompts in the current
    /// conversation, keyed by the same claim key as ``claimedPrompts``.
    @ObservationIgnored private var claimedPromptImages: [String: [String]] = [:]
    @ObservationIgnored private var claimedShellCommands: Set<String> = []
    /// Monotonic bump when ``claimedPromptImages`` enriches transcript entries
    /// without a new engine snapshot.
    @ObservationIgnored private var claimedImageRevision = 0
    @ObservationIgnored private var claimedGeneration = 0
    @ObservationIgnored private var claimedLayout = 0
    @ObservationIgnored private var skillNames: Set<String> = []
    /// Rows expanded before the transcript was open, or while the Host was
    /// not connected, read once both are.
    @ObservationIgnored private var waitingOutputs: Set<ChatEntryID> = []
    /// What the Console last said of the Host's connection. A saved
    /// conversation keeps following offline, but its outputs cannot be read.
    @ObservationIgnored private var isHostConnected = true
    /// The latest read for each row, kept so tests can wait for them.
    @ObservationIgnored private var outputReads: [ChatEntryID: (token: UUID, task: Task<Void, Never>)] = [:]
    /// What each listed Workflow's journal showed, by the Workflow's id.
    @ObservationIgnored private var workflowProgress: [String: ChatWorkflowProgress] = [:]
    /// Live SFTP end-of-run evidence for Claude Code Workflows.
    @ObservationIgnored private var claudeWorkflowEvidence: [String: ChatBackgroundWorkEvidence] = [:]
    /// When each running Claude Code background command last wrote its
    /// output file, from SFTP.
    @ObservationIgnored private var claudeCommandEvidence: [String: ChatBackgroundWorkEvidence] = [:]
    /// What each Claude Code teammate's own transcript shows, from SFTP.
    @ObservationIgnored private var claudeTeammateEvidence: [String: ChatBackgroundWorkEvidence] = [:]
    /// Live SFTP and screen evidence for Antigravity CLI Background Work.
    @ObservationIgnored private var agyFileEvidence: [String: ChatBackgroundWorkEvidence] = [:]
    @ObservationIgnored private var agyScreenEvidence: [String: ChatBackgroundWorkEvidence] = [:]
    @ObservationIgnored private var swarmState: AgySwarmState?
    @ObservationIgnored private var hintedSwarmMembers: Set<String> = []
    @ObservationIgnored private var hasFreshSwarmState = false
    @ObservationIgnored private var isSwarmStateCurrent = false
    @ObservationIgnored private var swarmReadOffset: UInt64?
    @ObservationIgnored private var swarmLoop: Task<Void, Never>?
    @ObservationIgnored private var swarmLoopID: UUID?
    @ObservationIgnored private var finishingSwarmLoop: Task<Void, Never>?
    @ObservationIgnored private var swarmSleeper: Task<Void, Never>?
    @ObservationIgnored private var swarmRest = Duration.zero
    @ObservationIgnored private var isSwarmLookDue = false
    @ObservationIgnored private var rawAgySideQuestions: AgySideQuestionSnapshot?
    @ObservationIgnored private var artifactSideScan = ChatArtifactSideScanResult()
    @ObservationIgnored private var artifactRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var needsAgyScreenCheck = true
    @ObservationIgnored private var lastAgyScreenCheck: Date?
    @ObservationIgnored private var agyScreenCheckUnavailable = false
    @ObservationIgnored private var loadedCodexCatalogScope: String?
    @ObservationIgnored private var codexCatalogTask: Task<Void, Never>?

    private enum ParallelRefreshResult: Sendable {
        case record(Agent)
        case evidence(ChatSessionEvidence, DroidDialogTarget?)
        case failure(any Error)
    }

    private struct TrackedSend {
        let id: UUID
        let key: String
        /// What herdr typed, looked for in the input box.
        let text: String
        /// The conversation it went into, how its file was laid out, and
        /// how far it had been read: while that layout holds, the program
        /// records the prompt at or after this offset.
        var generation: Int
        var layout: Int
        var floor: UInt64
        /// The entries showing when it was sent, none of which can record
        /// it, wherever a rewrite moves them.
        let knownEntries: Set<ChatEntryID>
        /// First seen already delivered, so its floor is unknown.
        let isOrphan: Bool
        var deliveredAt: Date?
        var mayNotHaveGone: Bool
    }

    /// Where a send's witness stands: its mark, taken when the send first
    /// shows and kept only if it landed before the check that let the send
    /// go, and which of its reads have run.
    private struct WitnessState {
        enum Mark {
            case taking
            case taken(ChatSendWitnessMark)
            case sealed(ChatSendWitnessMark)
            case unavailable
        }

        var mark: Mark = .taking
        /// herdr reported the Agent neither Working nor Blocked when it went:
        /// the program submitted it at once, so its line is soon there.
        var deliveredWhileIdle = false
        var firstReadDone = false
        var lastReadDone = false
    }

    /// Callers that only ever show one Chat for this Agent.
    package static let soleViewer = UUID()

    package init(
        agentID: ConsoleAgent.ID,
        agent: Agent,
        program: ChatProgram,
        source: AgentChatSource,
        timing: Timing = Timing(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.agentID = agentID
        self.agent = agent
        self.program = program
        self.source = source
        self.processIdentityCache = ProcessIdentityCache(serverInstance: source.coreScope)
        let keptFiles = source.fileCache.map {
            ChatImagePreviewReader.Kept(cache: $0, hostID: source.hostID, opener: agent.terminalID)
        }
        self.keptFiles = keptFiles
        thumbnails = ChatImageThumbnails(
            source: .init(files: source.files, kept: keptFiles),
            yieldToText: source.yieldToVisibleChat ?? {})
        self.timing = timing
        self.now = now
        self.lastAgentSnapshotAt = now()
        self.hasReportedSession = source.sessionEvidence == nil && agent.agentSession != nil
        let resolution: ConversationReference.Resolution = source.sessionEvidence != nil
            ? .noSession
            : Self.resolve(agent.agentSession, seeded: source.sessionSeed()?.session, program: program)
        self.resolution = resolution
        conversation = ChatConversationSnapshot()
        blocked = BlockedCardStore(program: program, io: source.screen)
        memberApprovals = AgyMemberApprovalStore(io: source.memberApprovals)
        sideNote = SideNote.isDrawn(by: program) ? SideNoteStore(io: source.screen, program: program) : nil
        if source.requiresIndependentInputSession, !program.pinsComposerToSession {
            blocked.captureSessionCheck = { [weak self] in
                guard let self else { return nil }
                if let session = followed?.sessionID { return (session, self.independentInputSession()) }
                guard let reason = evidenceReason else { return nil }
                if case .noConversationYet = reason {
                    return (firstDraftID.uuidString, self.independentInputSession(allowFirstPrompt: true))
                }
                guard program == .claude else { return nil }
                return (firstDraftID.uuidString, self.unnamedInputSession(reason))
            }
            blocked.isAwaitingRexSessionCheck = { [weak self] in
                guard let self else { return false }
                return self.followed == nil && self.evidenceReason == nil
            }
            blocked.readRexRequests = { [weak self] in
                await self?.readRexRecord()?.transcript.pendingRequests
            }
            blocked.readRexRecordEnd = { [weak self] in
                await self?.readRexRecord()?.readOffset
            }
        }
        if program.pinsComposerToSession {
            blocked.readDroidPatch = { path in
                guard let size = try? await source.files.status(path)?.size, size > 0, size <= 32 << 10,
                      let chunk = try? await source.files.read(.init(path: path, offset: 0, maxBytes: Int(size))),
                      chunk.length == size, chunk.data.count == size, !chunk.data.contains(0),
                      let patch = String(data: chunk.data, encoding: .utf8),
                      TerminalTextSafety.containsOnlySafeScalars(patch), !patch.contains("GIT binary patch"),
                      patch.contains("--- "), patch.contains("\n+++ "), patch.contains("\n@@ ") else { return nil }
                return patch
            }
        }
        if program == .droid {
            blocked.isOnNativeWindows = source.isOnNativeWindows
            blocked.droidCallStillOpen = { [weak self] request, session in
                guard let self, followed?.sessionID == session, case .following(let file) = conversation.phase,
                      let offset = conversation.transcript.entries.first(where: { $0.id == request.entryID })?.sourceOffset,
                      let call = request.callID else { return false }
                return (try? await DroidTranscriptReducer.stillOpen(call: call, at: offset, file: file, files: source.files)) == true
            }
        }
        if program == .devin {
            blocked.droidCallStillOpen = { [weak self] request, session in
                guard let self, followed?.sessionID == session, let target = displayedDroidTarget,
                      target.sessionID == session, let root = target.transcriptFolder, let callID = request.callID,
                      let query = source.files.queryDevin,
                      let page = try? await query(.init(session: session, root: root, limit: 24)),
                      let last = page.rows.last, last.role == "assistant",
                      let call = last.calls.first(where: { $0.id == callID }), call.complete,
                      call.name == request.toolName, call.subject == request.summary,
                      call.questions == request.questions, call.activity.fileChanges == request.fileChanges else { return false }
                return true
            }
        }
        if program == .agy {
            blocked.agyConversation = { [weak self] in self?.agyRootSessionID }
            memberApprovals.onClosedBeforeAnswer = { [weak blocked = self.blocked] in blocked?.noteClosedPrompt() }
        }
        blocked.update(activity: ChatAgentActivity(agent.status))
        sideNote?.update(activity: ChatAgentActivity(agent.status))
        blocked.update(awaitingSession: resolution == .noSession)
        switch ChatAgentActivity(agent.status) {
        case .idle: idleSince = now()
        case .working: turnStartedAt = now()
        default: break
        }
        noteActivity(ChatAgentActivity(agent.status))
        followReference()
    }

    // MARK: View lifecycle

    /// A Chat view is on screen: follow the conversation. Each view passes
    /// its own token, so one window leaving does not stop another's.
    package func show(_ viewer: UUID = AgentChatStore.soleViewer) {
        if viewers.isEmpty {
            if hasRunSinceEvidence, awaitsEvidence, resolution == .noSession {
                conversation.phase = .locating
            }
            consecutiveAgentRefreshLinkFailures = 0
            needsFastInitialOpen = true
            if conversation.readFailure != nil {
                nextOpen = nil
                failedOpens = 0
                readTimedOutConversationNow()
            } else {
                switch conversation.phase {
                case .locating, .unavailable(.notFound):
                    nextOpen = nil
                    failedOpens = 0
                default:
                    break
                }
            }
        }
        viewers.insert(viewer)
        isVisible = true
        hasBeenShown = true
        if hasFreshBindingForShow {
            needsDeferredAgentRefresh = true
        } else {
            needsAgentRefresh = true
        }
        needsLaunchCheck = true
        needsAgyScreenCheck = true
        source.onDidBecomeVisible?()
        refreshCodexModelCatalogIfNeeded()
        if isWatchingWhileHidden {
            isWatchingWhileHidden = false
            wake()
        }
        startLoop()
        wakeSwarm()
        blocked.show()
        memberApprovals.show()
        sideNote?.show()
    }

    /// A Chat view left the screen. The last one out stops reading, saving
    /// what showed, unless Background Work still holds the Agent's status at
    /// Working.
    package func hide(_ viewer: UUID = AgentChatStore.soleViewer) {
        viewers.remove(viewer)
        guard viewers.isEmpty else { return }
        isVisible = false
        needsFastInitialOpen = false
        needsUserRequestedVisibleRead = false
        stopLoop()
        startLoop(afterPause: true)
        if !swarm.holdsActivePace { stopSwarmLoop() }
        blocked.hide()
        memberApprovals.hide()
        sideNote?.hide()
    }

    /// The Chat views on screen, for a store that takes this one's place.
    package var viewerTokens: Set<UUID> { viewers }

    /// The app went to the background; Chat keeps its place.
    package func suspend() {
        isSuspended = true
        stopLoop()
        stopSwarmLoop()
        blocked.suspend()
        memberApprovals.suspend()
        sideNote?.suspend()
    }

    package func resume() {
        isSuspended = false
        consecutiveAgentRefreshLinkFailures = 0
        needsAgentRefresh = true
        needsLaunchCheck = true
        needsAgyScreenCheck = true
        refreshCodexModelCatalogIfNeeded()
        startLoop()
        if watchesSwarm { wakeSwarm() }
        blocked.resume()
        memberApprovals.resume()
        sideNote?.resume()
    }

    /// The Agent or its Host is gone.
    package func end() {
        hasEnded = true
        switchFollowTask?.cancel()
        switchFollowTask = nil
        switchConfirmTask?.cancel()
        switchConfirmTask = nil
        viewers.removeAll()
        isVisible = false
        needsFastInitialOpen = false
        needsUserRequestedVisibleRead = false
        needsDeferredAgentRefresh = false
        warmedPrefetchKey = nil
        postOpenSaveTask?.cancel()
        postOpenSaveTask = nil
        cancelShellCommandPolls()
        shellCommands = ChatShellCommandHistory()
        cancelPostOpenSecondary()
        stopLoop()
        cancelOutputReads()
        timeline.reset()
        blocked.end()
        memberApprovals.end()
        sideNote?.end()
        backgroundWork = ChatBackgroundWork()
        retiredStripWork.removeAll()
        retiredStripStepsOffset = nil
        resetSwarm()
        rawAgySideQuestions = nil
        agySideQuestions = nil
        sideQuestionsHoldActivePace = false
        cancelSideQuestionOverlayDismissals()
        if sideChat != ChatSideChat() { sideChat = ChatSideChat() }
        artifactRefreshTask?.cancel()
        artifactRefreshTask = nil
        artifactSideScan = ChatArtifactSideScanResult()
        if !artifacts.isEmpty || artifacts.isIncomplete || artifacts.directoryFailure != nil || artifacts.isScanningEarlier {
            artifacts = ChatArtifactSnapshot()
        }
        if isBackgroundWorkRunningForTurns { isBackgroundWorkRunningForTurns = false }
        notifyRunningBackgroundWorkIfNeeded()
    }

    package func shedInactiveMemory() {
        guard !isVisible else { return }
        warmedPrefetchKey = nil
        timeline.reset()
        if !outputs.isEmpty {
            outputs = ChatToolOutputs()
        }
    }

    private func warmTimelineFromPrefetch() async {
        guard !isVisible, !conversation.transcript.entries.isEmpty else { return }
        if source.hasVisibleChatOnHost?() == true { return }
        let key = (generation: conversationGeneration, revision: conversation.revision, turns: timelineTurnsRevision)
        if let warmedPrefetchKey, warmedPrefetchKey == key { return }
        let transcript = conversation.transcript
        let markedEntries = outputs.marking(blocked.history.marking(transcript.entries))
        let foldsFinishedTurns =
            (UserDefaults.standard.object(forKey: ChatFoldSettings.defaultsKey) as? Bool) ?? true
        var isReady = !transcript.entries.isEmpty
        if case .locating = conversation.phase {} else { isReady = true }
        let signals = ChatTurnSignals(
            activity: turnActivity,
            isBackgroundWorkRunning: isBackgroundWorkRunningForTurns,
            foldsFinishedTurns: foldsFinishedTurns,
            isLive: isHostConnected && !conversation.isFromCache,
            olderAwaitsUser: conversation.olderAwaitsUser || conversation.seeksLatestPrompt)
        prefetchEntriesRevision &-= 1
        timeline.updateIfNeeded(
            conversation: conversationGeneration,
            input: ChatTimelineInput(
                entries: markedEntries,
                pending: [],
                older: conversation.older,
                entriesRevision: prefetchEntriesRevision),
            turns: timelineTurns,
            precedingTurnEnd: transcript.precedingTurnEnd,
            signals: signals,
            isReady: isReady)
        await timeline.settled()
        warmedPrefetchKey = key
    }

    @discardableResult
    package func prefetch(
        refreshingAgent: Bool = true, warmTimeline: Bool = false, reader: HostReadBatch? = nil
    ) async -> Bool {
        guard !hasEnded, !isSuspended, !Task.isCancelled else { return false }
        if isVisible { return loop.map { !$0.isCancelled } ?? false }
        if isWatchingWhileHidden {
            needsAgentRefresh = true
            wake()
            return loop.map { !$0.isCancelled } ?? false
        }
        guard loop == nil else { return false }
        hasPrefetched = true
        if refreshingAgent { needsAgentRefresh = true }
        let previous = finishing
        let id = UUID()
        loopID = id
        let task = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            if !Task.isCancelled {
                self.pollsBeforeNextOlderPage = true
                self.isRunningUnviewedPrefetch = !self.isVisible
                await HostReadBatch.lend(reader) { await self.step() }
                self.isRunningUnviewedPrefetch = false
                await self.engine?.save(force: true)
                if warmTimeline, !Task.isCancelled {
                    if !self.isVisible,
                        let yieldBeforeBackgroundPublish = self.source.yieldBeforeBackgroundPublish
                    {
                        await yieldBeforeBackgroundPublish()
                    }
                    if !Task.isCancelled, !self.isVisible {
                        await self.warmTimelineFromPrefetch()
                    }
                }
            }
            guard self.loopID == id else { return }
            self.loop = nil
            self.loopID = nil
            self.startLoop(afterPause: !self.isVisible)
        }
        loop = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        return !Task.isCancelled && !task.isCancelled
    }

    package enum BindingPrefetch: Equatable {
        case read(Bool)
        case unchecked
        case unbound(ChatSessionEvidence)
    }

    package func prefetchBinding() async -> BindingPrefetch {
        guard let sessionEvidence = source.sessionEvidence, !isVisible, !isWatchingWhileHidden else {
            return .read(await prefetch())
        }
        if let finishing { await finishing.value }
        guard !hasEnded, !isSuspended, !Task.isCancelled, !isVisible, loop == nil else { return .unchecked }
        let recordRevision = sessionRecordRevision
        let read: (ChatSessionEvidence, DroidDialogTarget?)
        do {
            read = try await HerdrCoreSessionBinder.$leavesLabels.withValue(true) {
                try await readEvidence(sessionEvidence)
            }
        } catch {
            return .unchecked
        }
        if !isVisible, let yieldBeforeBackgroundPublish = source.yieldBeforeBackgroundPublish {
            await yieldBeforeBackgroundPublish()
        }
        guard !hasEnded, !Task.isCancelled, !isSuspended, !isVisible, loop == nil,
            recordRevision == sessionRecordRevision
        else { return .unchecked }
        let (evidence, target) = read
        switch evidence {
        case .bound, .picked: break
        default: return .unbound(evidence)
        }
        lastAgentRefresh = now()
        agentRefreshFailure = nil
        updateReadFailure()
        adoptEvidence(evidence, droid: target)
        needsAgentRefresh = false
        return .read(await prefetch(refreshingAgent: false))
    }

    // MARK: Requests

    /// Host file access shared with the transcript loop, used by Chat media
    /// previews (such as playing a staged video).
    package var hostFiles: ChatHostFiles { source.files }

    package func refreshArtifacts(retryingSFTP: Bool = false) {
        artifactRefreshTask?.cancel()
        artifactRefreshTask = Task { [weak self] in
            await self?.refreshArtifactsAsync(retryingSFTP: retryingSFTP)
        }
    }

    package func refreshArtifactsAsync(retryingSFTP: Bool = false) async {
        guard let engine, !hasEnded else { return }
        if !retryingSFTP,
            artifacts.directoryFailure == .unavailable || artifacts.directoryFailure == .denied
        {
            return
        }
        if retryingSFTP, artifacts.directoryFailure == .unavailable {
            source.files.retrySFTP()
        }
        let scan = await engine.followArtifacts(
            isActive: true,
            hintMarker: artifactHintMarker(for: conversation),
            forceRefresh: true)
        guard !Task.isCancelled, engine === self.engine, !hasEnded else { return }
        artifactSideScan = scan
        recomputeArtifacts()
        await engine.save(force: true)
    }

    /// Preview reads use the same Host connection as the transcript;
    /// thumbnails come from ``thumbnails``. A path a message names may be
    /// relative to the Agent's directory or start at `~` (`ChatImageLink`).
    package func readImage(at path: String) async throws -> Data {
        let resolved = try await resolveImagePath(path)
        let files = source.files
        let kept = keptFiles
        return try await thumbnails.previewing(resolved) {
            try await ChatImagePreviewReader.read(path: resolved, files: files, kept: kept)
        }
    }

    package func resolveImagePath(_ path: String) async throws -> String {
        let written = path.trimmingCharacters(in: .whitespaces)
        if written.hasPrefix("/") { return path }
        if let rooted = ChatImagePath.resolve(written, cwd: nil, home: nil) {
            return RemoteFilePath.windowsForSFTP(rooted)
        }
        if written.hasPrefix("~/") {
            guard let resolved = ChatImagePath.resolve(written, cwd: nil, home: try await source.files.home()) else {
                throw ChatImagePreviewError.invalidPath
            }
            return RemoteFilePath.windowsForSFTP(resolved)
        }
        let search = try await findImage(written)
        guard let match = search.matches.first else { throw ChatImagePreviewError.missing }
        guard search.matches.count == 1 else { throw ChatImagePreviewError.ambiguous }
        return match.path
    }

    package func findImage(
        _ path: String, after earlier: ChatImageSearch? = nil
    ) async throws -> ChatImageSearch {
        if let earlier {
            var looker = ImageLooker(files: source.files, search: earlier)
            let unanswered = earlier.folders.filter { $0.result == .noAnswer }.map(\.file)
            looker.search.folders.removeAll { $0.result == .noAnswer }
            looker.search.unchecked = []
            for candidate in unanswered + earlier.unchecked { try await looker.look(at: candidate) }
            return try looker.finished()
        }
        let written = path.trimmingCharacters(in: .whitespaces)
        let home = try? await source.files.home()
        let directories = [agent.foregroundCwd.flatMap { $0.isEmpty ? nil : $0 } ?? agent.cwd, workspaceRoot]
            .compactMap { $0 }.filter { !$0.isEmpty }
        guard
            let plan = ChatImageCandidates.plan(
                written: written, home: home, directories: directories, known: sessionKnownPaths(home: home))
        else { throw ChatImagePreviewError.invalidPath }
        guard let name = plan.name else {
            guard let rooted = plan.direct.first else { throw ChatImagePreviewError.invalidPath }
            let file = RemoteFilePath.windowsForSFTP(rooted)
            return ChatImageSearch(
                name: RemoteHostPath.lastComponent(of: file),
                matches: [.init(path: file, folder: RemoteHostPath.parentPath(of: file) ?? file)], home: home)
        }
        var looker = ImageLooker(
            files: source.files,
            search: ChatImageSearch(
                name: name, base: plan.direct.first.map { ChatImageCandidates.folder(of: $0, name: name) },
                home: home))
        for candidate in plan.direct {
            try await looker.look(at: candidate)
            if !looker.search.matches.isEmpty { return try looker.finished() }
        }
        for candidate in plan.session { try await looker.look(at: candidate) }
        var later = plan.later[...]
        while looker.search.matches.isEmpty, let candidate = later.popFirst() {
            try await looker.look(at: candidate)
        }
        looker.search.unchecked = Array(later)
        return try looker.finished()
    }

    private struct ImageLooker {
        let files: ChatHostFiles
        var search: ChatImageSearch
        private var hostIsSilent = false

        init(files: ChatHostFiles, search: ChatImageSearch) {
            self.files = files
            self.search = search
        }

        mutating func look(at candidate: String) async throws {
            let folder = ChatImageCandidates.folder(of: candidate, name: search.name)
            switch try await answer(at: candidate) {
            case .found(let status):
                search.matches.append(
                    .init(
                        path: candidate, folder: folder, size: status.size,
                        modified: status.modificationTime.map { Date(timeIntervalSince1970: TimeInterval($0)) }))
            case .missed(let result):
                search.folders.append(.init(path: folder, file: candidate, result: result))
            }
        }

        func finished() throws -> ChatImageSearch {
            try Task.checkCancellation()
            var search = search
            search.matches = search.matches.enumerated().sorted { left, right in
                let earlier = left.element.modified ?? .distantPast
                let later = right.element.modified ?? .distantPast
                return earlier == later ? left.offset < right.offset : earlier > later
            }.map(\.element)
            return search
        }

        private enum Answer {
            case found(RemoteFileStatus)
            case missed(ChatImageSearch.Folder.Result)
        }

        private mutating func answer(at candidate: String) async throws -> Answer {
            try Task.checkCancellation()
            guard !hostIsSilent else { return .missed(.noAnswer) }
            do {
                guard let status = try await files.status(candidate), status.kind == .regular else {
                    return .missed(.absent)
                }
                return .found(status)
            } catch {
                if HostFilesFailure.isCancellation(error) { throw error }
                switch HostFilesFailure(error) {
                case .denied: return .missed(.noAccess)
                case .missing: return .missed(.absent)
                case .unavailable, .other:
                    if case TransportError.hostFileUnreadable = error {} else { hostIsSilent = true }
                    return .missed(.noAnswer)
                }
            }
        }
    }

    private func sessionKnownPaths(home: String?) -> ChatImageCandidates.Known {
        var known = ChatImageCandidates.Known()
        for entry in conversation.transcript.entries.reversed().prefix(200) {
            switch entry.content {
            case .user(let message):
                for path in message.imagePaths { known.add(file: path) }
                known.add(text: message.text, home: home)
            case .assistant(let message):
                known.add(text: message.text, home: home)
            case .tool(let tool):
                if let directory = tool.directory { known.add(directory: directory) }
                if let path = tool.imagePath { known.add(file: path) }
                if let changes = tool.fileChanges {
                    if let directory = changes.directory { known.add(directory: directory) }
                    for change in changes.files { known.add(file: change.path) }
                }
                known.add(text: tool.title, home: home)
                if let subtitle = tool.subtitle { known.add(text: subtitle, home: home) }
            default:
                break
            }
            if known.isFull { break }
        }
        return known
    }

    package func resolveHostPath(_ path: String, files: ChatHostFiles? = nil) async throws -> String {
        if path.hasPrefix("/") { return path }
        let home = path.hasPrefix("~/") ? try await (files ?? source.files).home() : nil
        let directory = agent.foregroundCwd.flatMap { $0.isEmpty ? nil : $0 } ?? agent.cwd
        guard let resolved = ChatImagePath.resolve(path, cwd: directory, home: home) else {
            throw ChatImagePreviewError.invalidPath
        }
        return RemoteFilePath.windowsForSFTP(resolved)
    }

    /// Whether a user request for earlier history can start right now.
    package var canLoadOlder: Bool {
        guard case .following = conversation.phase else { return false }
        return conversation.older == .available || isFailedOlder
    }

    /// Reads above the oldest message shown, a page per turn of the loop, for
    /// the user or, `automatic`, for a timeline whose rows do not fill the
    /// screen. Leaving Chat keeps the request; it goes on when Chat returns.
    package func loadOlder(automatic: Bool = false) {
        // The timeline asks as the user does, unless the program bounds
        // what it loads by itself: then it never retries a failure, and
        // stops asking once earlier messages wait for the user.
        let canLoad =
            automatic && source.adapter.limits.automaticOlderSearch != nil
            ? conversation.older == .available && !conversation.olderAwaitsUser
            : (conversation.older == .available || isFailedOlder) && !(automatic && conversation.olderAwaitsUser)
        guard canLoad, case .following = conversation.phase else { return }
        olderRequest = !automatic ? .user : conversation.seeksLatestPrompt ? .latestPrompt : .automatic
        conversation.older = .loading
        if !automatic { requestUserVisibleRead() }
        wake()
    }

    /// Reads a tool's output again for its expanded row, once the
    /// transcript is open and the Host connected. A read that failed is
    /// tried again. Reads run beside the loop: they change nothing it
    /// follows.
    package func loadOutput(_ id: ChatEntryID) {
        guard case .tool(let tool)? = conversation.transcript.entries.last(where: { $0.id == id })?.content,
            let reference = tool.output, outputs.needsRead(id, at: reference)
        else { return }
        guard case .following = conversation.phase, isHostConnected, let engine else {
            waitingOutputs.insert(id)
            return
        }
        waitingOutputs.remove(id)
        outputs.begin(id, at: reference)
        outputReads.removeValue(forKey: id)?.task.cancel()
        let token = UUID()
        let generation = conversationGeneration
        let task = Task { [weak self] in
            let result = await engine.output(of: tool)
            guard let self else { return }
            if outputReads[id]?.token == token {
                outputReads.removeValue(forKey: id)
            }
            guard !Task.isCancelled, conversationGeneration == generation else { return }
            outputs.finish(id, at: reference, with: result)
        }
        outputReads[id] = (token: token, task: task)
    }

    private func cancelOutputReads() {
        for entry in outputReads.values {
            entry.task.cancel()
        }
        outputReads.removeAll()
    }

    package func loadSwarmConversation(
        conversationID: String, isWorking: Bool, loadsEarlier: Bool
    ) async -> Result<ChatTranscript, ChatToolOutputFailure> {
        guard program == .agy, case .following = conversation.phase, isHostConnected, let engine else {
            return .failure(.notFollowing)
        }
        return await engine.agySwarmTranscript(
            of: conversationID, isWorking: isWorking, loadsEarlier: loadsEarlier)
    }

    package func loadSwarmConversationOutput(
        conversationID: String, tool: ChatToolActivity
    ) async -> Result<ChatExpandedOutput, ChatToolOutputFailure> {
        guard program == .agy, case .following = conversation.phase, isHostConnected, let engine else {
            return .failure(.notFollowing)
        }
        return await engine.agySwarmOutput(of: conversationID, tool: tool)
    }

    private var watchesSwarm: Bool {
        isVisible || swarm.holdsActivePace || swarmState?.holdsActivePace == true
    }

    private var canReadSwarm: Bool {
        guard program == .agy, engine != nil, !hasEnded, !isSuspended, isHostConnected, !isAwaitingSession,
            case .following = conversation.phase, !conversation.isFromCache, conversation.readFailure == nil
        else { return false }
        return swarmState != nil || conversation.transcript.hasSwarmActivity || !conversation.readsFromStart
    }

    private var swarmAgentStatus: AgySwarmAgentStatus {
        switch agent.status {
        case .working: .working
        case .blocked: .blocked
        case .idle, .done, .error: .idle
        default: conversation.transcript.turns.last.map { $0.ending == nil } == true ? .working : .idle
        }
    }

    private func followSwarm() {
        guard canReadSwarm else { return }
        let hasNewSteps = swarmReadOffset != conversation.readOffset && newestTurnConcernsSwarm
        swarmReadOffset = conversation.readOffset
        if swarmLoop == nil {
            if hasNewSteps || watchesSwarm { startSwarmLoop() }
        } else if isVisible, hasNewSteps && swarmRest > .seconds(2) || swarmState != nil && !isSwarmStateCurrent {
            wakeSwarm()
        }
    }

    private var newestTurnConcernsSwarm: Bool {
        guard swarmState?.rounds.last?.isFinished == true else { return true }
        guard let turn = conversation.transcript.turns.last?.swarm else { return false }
        return turn.isWake || !turn.added.isEmpty || !turn.posts.isEmpty
    }

    private func wakeSwarm() {
        isSwarmLookDue = true
        if swarmLoop == nil {
            startSwarmLoop()
        } else {
            swarmSleeper?.cancel()
        }
    }

    private func startSwarmLoop() {
        guard swarmLoop == nil, canReadSwarm else { return }
        let previous = finishingSwarmLoop
        finishingSwarmLoop = nil
        let id = UUID()
        swarmLoopID = id
        swarmLoop = Task { [weak self] in
            await previous?.value
            while !Task.isCancelled {
                guard let self, self.canReadSwarm, let engine = self.engine else { break }
                if !self.isVisible {
                    await self.source.yieldToVisibleChat?()
                    guard !Task.isCancelled, self.canReadSwarm, engine === self.engine else { break }
                }
                self.isSwarmLookDue = false
                let look = await engine.lookAtAgySwarm(agent: self.swarmAgentStatus)
                guard !Task.isCancelled, engine === self.engine else { break }
                self.takeSwarm(look)
                guard self.watchesSwarm else { break }
                await self.pauseSwarm(for: self.swarmPause(after: look))
            }
            guard let self, self.swarmLoopID == id else { return }
            self.swarmLoop = nil
            self.swarmLoopID = nil
        }
    }

    private func stopSwarmLoop() {
        guard let swarmLoop else { return }
        swarmLoop.cancel()
        swarmSleeper?.cancel()
        finishingSwarmLoop = swarmLoop
        self.swarmLoop = nil
        swarmLoopID = nil
    }

    private func pauseSwarm(for duration: Duration) async {
        let rest = isSwarmLookDue ? min(duration, timing.swarmWake) : duration
        swarmRest = rest
        let sleeper = Task<Void, Never> { try? await Task.sleep(for: rest) }
        swarmSleeper = sleeper
        await sleeper.value
        swarmSleeper = nil
    }

    private func swarmPause(after look: AgySwarmLook?) -> Duration {
        guard isVisible else { return timing.swarmHidden }
        if let look { return look.nextLook ?? timing.swarmResting }
        return swarmState != nil || conversation.transcript.hasSwarmActivity ? timing.swarmRetry : timing.swarmResting
    }

    private func takeSwarm(_ look: AgySwarmLook?) {
        guard let look else { return }
        swarmState = look.state
        hintedSwarmMembers = look.hintedMembers
        hasFreshSwarmState = true
        refreshBackgroundWork()
        if !isVisible { startLoop(afterPause: true) }
    }

    private func publishSwarm(isLive: Bool) {
        guard hasReadLive, let swarmState else {
            swarm.reset()
            return
        }
        let isFresh = hasFreshSwarmState
        hasFreshSwarmState = false
        isSwarmStateCurrent = isLive && (isFresh || isSwarmStateCurrent)
        guard isFresh || swarm.isLive != isSwarmStateCurrent else { return }
        swarm.apply(swarmState, isLive: isSwarmStateCurrent)
        var told: [String: Int] = [:]
        for post in swarm.posts where post.isAgent {
            for name in post.recipients { told[name] = post.seq }
        }
        memberApprovals.update(
            members: swarm.members, hinted: hintedSwarmMembers, told: told, isLive: isSwarmStateCurrent)
    }

    private func resetSwarm() {
        stopSwarmLoop()
        swarmState = nil
        hintedSwarmMembers = []
        hasFreshSwarmState = false
        isSwarmStateCurrent = false
        swarmReadOffset = nil
        swarm.reset()
    }

    package var supportsSideChat: Bool {
        ChatSideQuestionRules.supports(program)
    }

    @discardableResult
    package func beginSideQuestion(_ question: String, id: UUID = UUID()) -> UUID {
        sideChat.ask(question, id: id, at: now())
        return id
    }

    package func sideQuestionDidSend(_ id: UUID, messageID: UUID?) {
        sideChat.sent(id, messageID: messageID)
        Task { [engine] in await engine?.wakeSideQuestions() }
        wake()
    }

    package func sideQuestionWasRefused(_ id: UUID) {
        sideChat.withdraw(id)
    }

    package func sideQuestionDidFail(_ id: UUID, reason: String) {
        sideChat.fail(id, reason: reason)
    }

    package func syncSideQuestionDelivery(_ states: [UUID: AgentComposerStore.DeliveryState]) {
        for entry in sideChat.entries where entry.state.isActive && entry.sourceID == nil {
            guard let messageID = entry.messageID, let state = states[messageID] else { continue }
            switch state {
            case .failed(let detail):
                sideChat.fail(entry.id, reason: detail)
            case .undelivered:
                sideChat.fail(entry.id, reason: Self.sideQuestionNotTaken)
            case .outcomeUnknown:
                sideChat.markUnconfirmed(entry.id)
            case .sending, .delivered:
                break
            }
        }
    }

    package func isSideQuestionObserved(_ messageID: UUID) -> Bool {
        sideChat.entries.contains { $0.messageID == messageID && $0.sourceID != nil }
    }

    package var observedSideQuestionMessages: Set<UUID> {
        Set(sideChat.entries.filter { $0.sourceID != nil }.compactMap(\.messageID))
    }

    package func stopSideQuestion(_ id: UUID) async -> ChatSideQuestionControl.Outcome {
        if let stopping = stoppingSideQuestions[id] { return await stopping.value }
        guard let entry = sideChat.entry(id), entry.state == .answering else { return .notShowing }
        let stopping = Task { [program, screenIO] in
            await ChatSideQuestionControl.stop(question: entry.question, program: program, io: screenIO)
        }
        stoppingSideQuestions[id] = stopping
        let outcome = await stopping.value
        stoppingSideQuestions[id] = nil
        switch outcome {
        case .sent:
            sideChat.cancel(id)
            scheduleSideQuestionOverlayDismissal(id: id, question: entry.question)
            Task { [engine] in await engine?.wakeSideQuestions() }
            wake()
        case .notShowing:
            Task { [engine] in await engine?.wakeSideQuestions() }
            wake()
        case .failed:
            break
        }
        return outcome
    }

    package func clearSideChat() async -> String? {
        let cleared = Set(sideChat.entries.map(\.id))
        if let active = sideChat.activeEntry,
            case .failed(let reason) = await stopSideQuestion(active.id)
        {
            return reason
        }
        sideChat.clear(cleared)
        return nil
    }

    package func markSideChatRead() {
        guard sideChat.unreadCount > 0 else { return }
        sideChat.markRead()
    }

    private func observeSideQuestions(_ poll: ChatSideQuestionPoll) {
        guard isHostConnected, poll.isLive else { return }
        let previous = sideChat
        var next = sideChat
        next.observe(poll.observations, at: now())
        next.expireUnmatched(at: now(), after: ChatSideQuestionRules.unconfirmedAfter(program))
        if next != sideChat { sideChat = next }
        for entry in next.entries where entry.origin == .chat && !dismissedSideQuestionOverlays.contains(entry.id) {
            guard !entry.state.isActive, entry.state != .unconfirmed else { continue }
            let wasPending = previous.entry(entry.id).map { $0.state.isActive || $0.state == .unconfirmed } ?? false
            guard wasPending else { continue }
            scheduleSideQuestionOverlayDismissal(id: entry.id, question: entry.question)
        }
    }

    private struct SideQuestionScreenCheck {
        var id: UUID
        var misses = 0
        var lastLook: Date
    }

    private static let sideQuestionScreenInterval: TimeInterval = 2
    private static let sideQuestionScreenMisses = 3

    private func confirmSideQuestionOnScreen() async {
        guard isHostConnected, ChatSideQuestionRules.confirmsOnScreen(program),
            let entry = sideChat.awaitingConfirmation
        else {
            sideQuestionScreenCheck = nil
            return
        }
        if sideQuestionScreenCheck?.id != entry.id { sideQuestionScreenCheck = nil }
        let date = now()
        if let check = sideQuestionScreenCheck,
            date.timeIntervalSince(check.lastLook) < Self.sideQuestionScreenInterval
        {
            return
        }
        guard let screen = try? await screenIO.readScreen(), sideChat.awaitingConfirmation?.id == entry.id
        else { return }
        var check = sideQuestionScreenCheck ?? SideQuestionScreenCheck(id: entry.id, lastLook: date)
        check.lastLook = date
        let isShowing = ChatSideQuestionCard.read(screen, program: program)?.shows(entry.question) == true
        check.misses = isShowing ? 0 : check.misses + 1
        if check.misses >= Self.sideQuestionScreenMisses {
            sideQuestionScreenCheck = nil
            sideChat.markUnconfirmed(entry.id)
        } else {
            sideQuestionScreenCheck = check
        }
    }

    private static let sideQuestionDismissalDelays: [Duration] = [
        .milliseconds(150), .milliseconds(250), .milliseconds(600), .seconds(1), .seconds(2), .seconds(2),
    ]

    private func scheduleSideQuestionOverlayDismissal(id: UUID, question: String) {
        guard dismissedSideQuestionOverlays.insert(id).inserted else { return }
        let generation = conversationGeneration
        let program = program
        let screenIO = screenIO
        dismissingSideQuestionOverlays[id] = Task { [weak self] in
            defer { self?.dismissingSideQuestionOverlays[id] = nil }
            for delay in Self.sideQuestionDismissalDelays {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled, let self, self.conversationGeneration == generation, !self.hasEnded else { return }
                if await ChatSideQuestionControl.dismiss(question: question, program: program, io: screenIO) == .sent {
                    return
                }
            }
        }
    }

    private func cancelSideQuestionOverlayDismissals() {
        for task in dismissingSideQuestionOverlays.values {
            task.cancel()
        }
        dismissingSideQuestionOverlays.removeAll()
        dismissedSideQuestionOverlays.removeAll()
    }

    package static let sideQuestionNotTaken = String(localized: "The Agent's input box didn't take the side question.")

    package func loadAgentTranscript(
        agentID: String, isWorking: Bool, loadsEarlier: Bool = false
    ) async -> Result<ChatTranscript, ChatToolOutputFailure> {
        guard program == .claude, case .following = conversation.phase, isHostConnected, let engine else {
            return .failure(.notFollowing)
        }
        return await engine.claudeAgentTranscript(of: agentID, isWorking: isWorking, loadsEarlier: loadsEarlier)
    }

    package func loadAgentOutput(
        agentID: String, tool: ChatToolActivity
    ) async -> Result<ChatExpandedOutput, ChatToolOutputFailure> {
        guard program == .claude, case .following = conversation.phase, isHostConnected, let engine else {
            return .failure(.notFollowing)
        }
        return await engine.claudeAgentOutput(of: agentID, tool: tool)
    }

    /// The Console's Host status changed. Rows expanded while it was not
    /// connected are read once it is.
    package func hostConnectionChanged(_ isConnected: Bool) {
        thumbnails.hostConnectionChanged(isConnected)
        guard isConnected != isHostConnected else { return }
        processIdentityCache.invalidateAll()
        isHostConnected = isConnected
        refreshBackgroundWork()
        guard isConnected else {
            dropEarlyOpen()
            if isWatchingWhileHidden { stopLoop() }
            stopSwarmLoop()
            return
        }
        if watchesSwarm { wakeSwarm() }
        // Whatever happened meanwhile sent no event this Chat saw, and opens
        // that failed while offline backed off against no Host rather than a
        // missing transcript.
        if agentRefreshFailure != nil || consecutiveAgentRefreshLinkFailures > 0 {
            consecutiveAgentRefreshLinkFailures = 0
            needsAgentRefresh = true
        }
        if conversation.readFailure != nil {
            nextOpen = nil
            failedOpens = 0
            readTimedOutConversationNow()
        } else {
            switch conversation.phase {
            case .locating, .unavailable(.notFound):
                nextOpen = nil
                failedOpens = 0
            default:
                break
            }
        }
        sessionEvidenceMayHaveChanged()
        refreshCodexModelCatalogIfNeeded()
        if isVisible {
            wake()
            startLoop()
        } else if hasPrefetched {
            startLoop()
        }
        let waiting = waitingOutputs
        for id in waiting {
            loadOutput(id)
        }
    }

    /// Resolves once every output read so far has finished, for tests.
    package func outputReadsSettled() async {
        let reads = Array(outputReads.values.map(\.task))
        for read in reads {
            await read.value
        }
    }

    /// Resolves once every witness mark taken so far has landed or timed
    /// out, for tests.
    package func witnessMarksSettled() async {
        for mark in witnessMarks.values {
            await mark.value
        }
    }

    /// Looks for the transcript again now, after a failure or an
    /// unavailable state the user may have fixed, such as a program shown
    /// on its home screen that shows the conversation again, or a Host
    /// whose SSH server refused SFTP and now offers it.
    package func retry() {
        cancelPostOpenSecondary()
        needsDeferredAgentRefresh = false
        source.files.retrySFTP()
        needsAgentRefresh = true
        nextOpen = nil
        failedOpens = 0
        screenCheckRequested = true
        needsLaunchCheck = true
        needsCodexHoldCheck = true
        needsAgyScreenCheck = true
        loadedCodexCatalogScope = nil
        refreshCodexModelCatalogIfNeeded()
        readTimedOutConversationNow()
        retryRequests += 1
        isRetrying = true
        requestUserVisibleRead()
        wake()
    }

    /// Wakes Chat for a fresh Antigravity CLI screen check, such as right
    /// after Stop's `/tasks` follow-through ends background commands.
    package func noteAgyBackgroundWorkMayHaveChanged() {
        guard program == .agy else { return }
        needsAgyScreenCheck = true
        wake()
    }

    /// Reads the transcript now, rather than at the loop's pace, and waits
    /// up to `window` for a read that began after this call to apply, or
    /// for `isEnough`. Returns whether either came. Antigravity CLI's Stop
    /// needs a step agy wrote just before the tap, which Chat's read under
    /// way may have begun too early to see.
    package func readAgain(within window: Duration, until isEnough: @MainActor () -> Bool = { false }) async -> Bool {
        let begun = readsBegun
        requestUserVisibleRead()
        wake()
        let deadline = ContinuousClock.now + window
        while lastAppliedRead <= begun, !isEnough() {
            guard ContinuousClock.now < deadline, !Task.isCancelled else { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    /// Whether a read that reached the end of the transcript began after
    /// herdr last reported a turn starting, so the open turn it shows is the
    /// running one; with no turn reported, whether any did. A prompt typed in
    /// the terminal starts a turn that Chat reads seconds later. This takes a
    /// prompt to be written by the time herdr reports its turn, as Antigravity
    /// CLI's `USER_INPUT` was when herdr first had its session (live).
    package var hasReadSinceTurnStarted: Bool {
        guard let read = readToEndStartedAt else { return false }
        guard let turnStartedAt else { return true }
        return read >= turnStartedAt
    }

    /// A prompt was just sent: the Agent is about to write, and may start a
    /// session Chat has not seen.
    package func noteSent() {
        lastActivity = now()
        // A check of a process waits for an event: a Send had its own just now.
        if source.sessionEvidence == nil { needsAgentRefresh = true }
        nextOpen = nil
        failedOpens = 0
        requestUserVisibleRead()
        wake()
    }

    /// The messages Chat's Composer holds, oldest first. Each one's place in
    /// the transcript is taken when it first appears, before it is sent, so
    /// only prompts recorded after that can match it.
    package func updateSends(_ messages: [SentMessage]) {
        let ids = Set(messages.map(\.id))
        sends.removeAll { !ids.contains($0.id) }
        recordedEntryBySend = recordedEntryBySend.filter { ids.contains($0.key) }
        returnedSends.formIntersection(ids)
        discardedSends.formIntersection(ids)
        extendedSends.formIntersection(ids)
        returnChecked.formIntersection(ids)
        pickGuardSends.formIntersection(ids)
        refusedSends = refusedSends.filter { ids.contains($0.key) }
        compactChecked.formIntersection(ids)
        compactingSeen = compactingSeen.filter { ids.contains($0.key) }
        witnesses = witnesses.filter { ids.contains($0.key) }
        witnessMarks = witnessMarks.filter { ids.contains($0.key) }
        misdirectedSends.formIntersection(ids)
        for message in messages {
            if let index = sends.firstIndex(where: { $0.id == message.id }) {
                sends[index].mayNotHaveGone = message.mayNotHaveGone
                guard message.isDelivered != (sends[index].deliveredAt != nil) else { continue }
                sends[index].deliveredAt = message.isDelivered ? now() : nil
                if message.isDelivered {
                    if followsPick, !Self.isCommand(message.text) { pickGuardSends.insert(message.id) }
                    witnessDelivery(of: message.id)
                    noteSent()
                }
            } else {
                withdrawnSends = []
                let transcript = conversation.transcript
                let knownEntries = Set(transcript.entries.map(\.id) + transcript.recordedPrompts.compactMap(\.entryID))
                sends.append(
                    TrackedSend(
                        id: message.id, key: source.adapter.echoKey(message.text), text: message.text,
                        generation: conversationGeneration, layout: conversation.layoutGeneration,
                        floor: conversation.readOffset, knownEntries: knownEntries,
                        isOrphan: message.isDelivered, deliveredAt: message.isDelivered ? now() : nil,
                        mayNotHaveGone: message.mayNotHaveGone))
                if !message.isDelivered { takeWitnessMark(for: message.id) }
            }
        }
        matchSends()
    }

    package func withdraw(_ id: UUID) {
        guard let index = sends.firstIndex(where: { $0.id == id }) else { return }
        let send = sends.remove(at: index)
        sendStatuses[id] = nil
        if let entry = recordedEntryBySend.removeValue(forKey: id) {
            withdrawnEntries.insert(entry)
            var next = conversation
            if hideWithdrawnEntries(in: &next.transcript) {
                withdrawnRevision &+= 1
                next.revision &+= 1
                next.entriesVersion &+= 1
                conversation = next
            }
        } else if send.generation == conversationGeneration {
            withdrawnSends.append(send)
        }
    }

    private func hideWithdrawnEntries(in transcript: inout ChatTranscript) -> Bool {
        guard !withdrawnEntries.isEmpty, transcript.entries.contains(where: { withdrawnEntries.contains($0.id) })
        else { return false }
        transcript.entries.removeAll { withdrawnEntries.contains($0.id) }
        transcript.recordedPrompts.removeAll { $0.entryID.map(withdrawnEntries.contains) ?? false }
        transcript.turns.removeAll { withdrawnEntries.contains($0.firstEntryID) }
        return true
    }

    /// Why a send the input box would take waits all the same, from what
    /// the box doesn't show: a send the program recorded in another session
    /// (`sessionConcern`), or a screen showing another session
    /// (`ChatTranscriptAdapter.sessionCheck`). Nil lets it go, and keeps the
    /// witness mark of the newest unsent send of that text if it landed
    /// before this; one still on its way is dropped, so no mark postdates
    /// the paste. Synchronous: nothing is awaited between the screen read
    /// and the paste.
    package func sendConcern(for outgoing: String, after screen: ANSIScreen) -> String? {
        var verdict = ChatScreenSessionVerdict.unknown
        if let check = source.adapter.sessionCheck { verdict = check(screen, sessionCheckInput) }
        switch verdict {
        case .thisSession:
            sessionConcern = nil
        case .otherSession:
            // herdr may have adopted the session already (a `/new` since its
            // last idle recheck): asking now rebinds Chat within one step.
            needsAgentRefresh = true
            requestUserVisibleRead()
            wake()
        case .unknown:
            break
        }
        if let sessionConcern { return sessionConcern.reason }
        if case .otherSession(let reason) = verdict { return reason }
        let key = source.adapter.echoKey(outgoing)
        guard let send = sends.last(where: { $0.deliveredAt == nil && $0.key == key }) else { return nil }
        if case .text = InputBoxStateDetector.detect(screen, program: program) {
            extendedSends.insert(send.id)
        }
        if var witness = witnesses[send.id] {
            switch witness.mark {
            case .taken(let mark): witness.mark = .sealed(mark)
            case .taking: witness.mark = .unavailable
            case .sealed, .unavailable: break
            }
            witnesses[send.id] = witness
        }
        return nil
    }

    package var homeStartsConversation: Bool {
        program == .opencode && conversation.phase == .unavailable(.awaitingFirstMessage(.opencode))
    }

    /// What a session check reads besides the screen, while herdr reports a
    /// session Chat follows.
    private var sessionCheckInput: ChatSessionCheckInput? {
        guard let sessionID = followed?.sessionID, !isAwaitingSession else { return nil }
        let date = now()
        let unrecorded = sends.filter { send in
            send.generation == conversationGeneration && send.deliveredAt != nil && sendStatuses[send.id] != .recorded
        }
        let recent = unrecorded.filter { send in
            send.deliveredAt.map { date.timeIntervalSince($0) < timing.echoTimeout } ?? false
        }
        return ChatSessionCheckInput(
            sessionID: sessionID, transcript: conversation.transcript, activity: ChatAgentActivity(agent.status),
            polledSinceIdle: idleSince.flatMap { idle in lastReadStartedAt.map { $0 >= idle } } ?? false,
            unrecordedSendKeys: Set(recent.map(\.key)),
            misdirectedSendKeys: Set(unrecorded.filter { misdirectedSends.contains($0.id) }.map(\.key)),
            followsSessionMoves: source.sessionEvidence == nil,
            askedForNewSession: unrecorded.last.map { ["/new", "/clear"].contains($0.key) } ?? false)
    }

    /// The skills the Host offers, so a Codex `$name` prompt shows as the
    /// command it invoked.
    package func skillsDidLoad(_ names: Set<String>) {
        guard names != skillNames else { return }
        skillNames = names
        wake()
    }

    /// The core whose Transcripts this Chat keeps; see `AgentChatSource`.
    package var coreScope: String? { source.coreScope }

    /// A status, turn or foreground event of the Agent's Terminal: the next
    /// step checks its process again, however many arrived by then.
    package func sessionEvidenceMayHaveChanged() {
        guard source.sessionEvidence != nil else { return }
        needsAgentRefresh = true
        wake()
    }

    /// The Console's latest record of the Agent, from a snapshot or a status
    /// change.
    package func agentDidChange(_ next: Agent) {
        let statusChanged = next.status != agent.status
        let sessionChanged = next.agentSession != agent.agentSession
        let identityChanged = !sameIdentity(agent, next)
        if identityChanged {
            processIdentityCache.invalidateAll()
            forgetStaleSession()
            forgetSwitch()
            codexReportCheck = nil
            hasReportedSession = false
            evidenceReason = nil
            agyScreenCheckUnavailable = false
            needsAgyScreenCheck = true
            sessionEvidenceMayHaveChanged()
        }
        let reported = resolveReported(next.agentSession)
        // While the start screen marks a conversation stale, the same record
        // handed over again is no report: OpenCode changes its conversation
        // without a status change, so the Console's record can be older than
        // the answer herdr gave Chat (`checkStartScreen`).
        let checksProcess = source.sessionEvidence != nil
        let bindingReturned = !checksProcess && isAwaitingSession && staleSession == nil && reported != .noSession
        let previous = ChatAgentActivity(agent.status)
        if program == .droid, next.terminalTitle != agent.terminalTitle,
            next.terminalTitle?.hasPrefix("⛬") == true, source.isOnNativeWindows()
        {
            sessionEvidenceMayHaveChanged()
        }
        if program == .claude, next.terminalTitleStripped != agent.terminalTitleStripped {
            needsAgentRefresh = true
            wake()
        }
        agent = next
        lastAgentSnapshotAt = now()
        if statusChanged || sessionChanged || identityChanged {
            needsLaunchCheck = true
            needsCodexHoldCheck = true
        }
        if sessionChanged || identityChanged || bindingReturned {
            let savedRecordEnded =
                checksProcess && !identityChanged && isAwaitingSession && next.agentSession == nil
            if !savedRecordEnded { sessionRecordRevision += 1 }
            if checksProcess {
                if identityChanged { adopt(.noSession, replacingAgent: true) }
                sessionEvidenceMayHaveChanged()
            } else {
                adopt(reported, replacingAgent: identityChanged)
            }
            wake()
        } else if let followed, awaitsCodexHold(followed) {
            needsCodexHoldCheck = true
            followReference()
            wake()
        }
        guard statusChanged else { return }
        reconcileRetiredStripContent()
        let activity = ChatAgentActivity(next.status)
        if [.working, .blocked].contains(activity) { hasRunSinceEvidence = true }
        blocked.update(activity: activity)
        sideNote?.update(activity: activity)
        noteActivity(activity)
        notePickGuardActivity(from: previous, to: activity)
        idleSince = activity == .idle ? now() : nil
        if activity == .idle { needsAgyScreenCheck = true }
        lateEvidenceCheckAt =
            activity == .idle && source.sessionEvidence != nil
            ? timing.lateEvidenceCheck[program].map { now().addingTimeInterval($0) } : nil
        // Answering a dialog resumes the turn it interrupted.
        if activity == .working, previous != .working, previous != .blocked { turnStartedAt = now() }
        returnChecked = []
        lastActivity = now()
        refreshSwarmRelays()
        // A turn starting or ending is when a session changes (`/clear`,
        // `/resume`), when a missing transcript appears, and when a turn
        // after an undo writes to the thread's new file. A dialog opening
        // or answered inside a turn is neither: the poll alone brings its
        // request, without an `agent.get` and a search going out beside the
        // card's own screen read (herdr TUI, ADR 0024).
        if !Self.isWithinTurn(from: previous, to: activity) {
            needsAgentRefresh = true
            needsRelocate = true
        }
        nextOpen = nil
        failedOpens = 0
        wake()
        if isVisible || swarmState != nil { wakeSwarm() }
    }

    /// Working to Blocked or back: a dialog the turn opened, or its answer.
    private static func isWithinTurn(from previous: ChatAgentActivity, to next: ChatAgentActivity) -> Bool {
        (previous == .working && next == .blocked) || (previous == .blocked && next == .working)
    }

    // MARK: Loop

    /// One turn of the loop: restores local entries before asking the Host,
    /// then makes at most one read of the transcript, and after a poll that
    /// worked, a few reads of Workflow journals. Internal for tests, which
    /// drive turns directly.
    package func step() async {
        await step(deferSecondaryAfterInitialOpen: false)
    }

    private func step(deferSecondaryAfterInitialOpen: Bool) async {
        guard await acquireStepGate() else { return }
        defer { releaseStepGate() }
        await performStep(deferSecondaryAfterInitialOpen: deferSecondaryAfterInitialOpen)
    }

    private struct EarlyOpen {
        let engine: ChatConversationEngine
        let read: Int
        let startedAt: Date
        let lostAMessage: Bool
        let requiresLiveBody: Bool
        let task: Task<ChatConversationSnapshot, Never>
    }

    private func openWhileCheckingSession() {
        guard isVisible, isHostConnected, isAwaitingSession, let engine, earlyOpen?.engine !== engine,
            source.sessionEvidence != nil, source.files.amp == nil, evidenceReason == nil,
            needsAgentRefresh || sessionRecheckIsDue, !hasUnresolvedAgySession,
            conversation.isFromCache, conversation.phase == .locating, openIsDue, olderRequest == nil
        else { return }
        dropEarlyOpen()
        readsBegun += 1
        let directories = directories
        let context = projectionContext
        let lostAMessage = hasLostAMessage
        let requiresLiveBody = hasUnsettledSends
        earlyOpen = EarlyOpen(
            engine: engine, read: readsBegun, startedAt: now(), lostAMessage: lostAMessage,
            requiresLiveBody: requiresLiveBody,
            task: Task {
                await SSHOperationContext.$priority.withValue(.interactive) {
                    await engine.open(
                        directories: directories, context: context, lostAMessage: lostAMessage,
                        requiresLiveBody: requiresLiveBody)
                }
            })
    }

    private func dropEarlyOpen() {
        earlyOpen?.task.cancel()
        earlyOpen = nil
    }

    private func earlyOpenRoot(for evidence: ChatSessionEvidence) async -> String? {
        guard let earlyOpen, earlyOpen.engine === engine, isAwaitingSession, evidenceRoot == nil, program != .devin,
            case .bound(let sessionID, let root?, _) = evidence,
            followed == ConversationReference(program: program, sessionID: sessionID),
            await earlyOpen.engine.confine(to: root)
        else { return nil }
        return root
    }

    private func takeEarlyOpen(
        by engine: ChatConversationEngine, context: ChatProjectionContext
    ) async -> (open: EarlyOpen, snapshot: ChatConversationSnapshot)? {
        guard let open = earlyOpen else { return nil }
        earlyOpen = nil
        guard open.engine === engine, open.lostAMessage == hasLostAMessage,
            open.requiresLiveBody == hasUnsettledSends
        else {
            open.task.cancel()
            return nil
        }
        let opened = await withTaskCancellationHandler {
            await open.task.value
        } onCancel: {
            open.task.cancel()
        }
        guard case .following = opened.phase, opened.readFailure == nil else { return nil }
        if let evidenceRoot, await !engine.confine(to: evidenceRoot) { return nil }
        return (open, await engine.reproject(context: context))
    }

    private func performVerifiedStep() async -> Bool {
        guard await acquireStepGate() else { return false }
        defer { releaseStepGate() }
        let previousRead = readsBegun
        await performStep(deferSecondaryAfterInitialOpen: false)
        return !Task.isCancelled && lastAppliedRead > previousRead
    }

    private func acquireStepGate() async -> Bool {
        if Task.isCancelled { return false }
        if !stepGateOccupied {
            stepGateOccupied = true
            return true
        }
        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                } else if !stepGateOccupied {
                    stepGateOccupied = true
                    continuation.resume(returning: true)
                } else {
                    stepGateWaiters.append((id: waiterID, continuation: continuation))
                }
            }
        } onCancel: {
            Task { @MainActor in
                self.cancelStepWaiter(waiterID)
            }
        }
    }

    private func cancelStepWaiter(_ id: UUID) {
        guard let index = stepGateWaiters.firstIndex(where: { $0.id == id }) else { return }
        stepGateWaiters.remove(at: index).continuation.resume(returning: false)
    }

    private func releaseStepGate() {
        if stepGateWaiters.isEmpty {
            stepGateOccupied = false
        } else {
            stepGateWaiters.removeFirst().continuation.resume(returning: true)
        }
    }

    private var hasFreshBindingForShow: Bool {
        guard engine != nil, !isAwaitingSession, agentRefreshFailure == nil, evidenceReason == nil else {
            return false
        }
        let current = now()
        if let lastAgentRefresh, current.timeIntervalSince(lastAgentRefresh) < 2 {
            return true
        }
        if source.sessionEvidence == nil, current.timeIntervalSince(lastAgentSnapshotAt) < 2 {
            return true
        }
        return false
    }

    private func performStep(deferSecondaryAfterInitialOpen: Bool = false) async {
        if postOpenSecondaryTask != nil {
            let restoreRefresh = postOpenSecondaryNeedsRefresh
            cancelPostOpenSecondary()
            if restoreRefresh {
                needsAgentRefresh = true
            }
        }
        let runningVisible = isVisible
        let retries = retryRequests
        let backingOff = isBackingOffTimeout
        if runningVisible {
            let fastInitialOpen = deferSecondaryAfterInitialOpen || needsFastInitialOpen
            let userRequested = needsUserRequestedVisibleRead
            needsUserRequestedVisibleRead = false
            let preemptsPrefetch =
                fastInitialOpen
                || isPerformingForegroundInitialLoad
                || isRetrying
                || (olderRequest != nil && !backingOff)
                || userRequested
            isPerformingVisibleStep = true
            isPerformingPreemptingVisibleStep = preemptsPrefetch
            needsFastInitialOpen = false
            if preemptsPrefetch {
                source.onWillPerformVisibleRead?()
            }
        }
        if !backingOff, timeoutRetry != nil {
            nextOpen = nil
            if agentRefreshFailure != nil { needsAgentRefresh = true }
        }
        stepReadTheHost = false
        var parallelRefresh: (revision: Int, task: Task<ParallelRefreshResult, Never>)?
        var handedOffParallelRefresh = false
        var shouldDeferAgentRefresh = false
        defer {
            if !handedOffParallelRefresh {
                parallelRefresh?.task.cancel()
                if parallelRefresh != nil || shouldDeferAgentRefresh {
                    needsAgentRefresh = true
                }
            }
            if runningVisible {
                isPerformingVisibleStep = false
                isPerformingPreemptingVisibleStep = false
            }
            if isRetrying, retries == retryRequests, !Task.isCancelled { isRetrying = false }
            if stepReadTheHost, !Task.isCancelled {
                noteReadOutcome()
                if retries != retryRequests { readTimedOutConversationNow() }
            }
        }
        await restoreIfNeeded()
        guard !Task.isCancelled else { return }
        if needsAgentRefresh { unannouncedEvidenceChecksTaken = 0 }
        if let due = lateEvidenceCheckAt, now() >= due {
            lateEvidenceCheckAt = nil
            if evidenceReason != nil { needsAgentRefresh = true }
        }
        if !backingOff { openWhileCheckingSession() }
        let canOpenOrPollImmediately: Bool
        if case .following = conversation.phase {
            canOpenOrPollImmediately = true
        } else {
            canOpenOrPollImmediately = openIsDue
        }
        let canBypassBlockingAgentRefresh =
            deferSecondaryAfterInitialOpen
            && !backingOff
            && engine != nil
            && !isAwaitingSession
            && evidenceReason == nil
            && agentRefreshFailure == nil
            && !hasUnresolvedAgySession
            && canOpenOrPollImmediately
            && (olderRequest == nil || pollsBeforeNextOlderPage)
        if canBypassBlockingAgentRefresh {
            if needsAgentRefresh || sessionRecheckIsDue {
                if hasFreshBindingForShow {
                    needsAgentRefresh = false
                    needsDeferredAgentRefresh = false
                    shouldDeferAgentRefresh = true
                } else {
                    needsDeferredAgentRefresh = false
                    parallelRefresh = startParallelAgentRefresh()
                }
            } else if needsDeferredAgentRefresh {
                needsDeferredAgentRefresh = false
                shouldDeferAgentRefresh = true
            }
        } else if !backingOff, needsAgentRefresh || sessionRecheckIsDue || needsDeferredAgentRefresh {
            needsDeferredAgentRefresh = false
            if let fresh = await refreshAgent() {
                guard !Task.isCancelled else { return }
                await checkStartScreen(fresh)
            }
        }
        guard !Task.isCancelled else { return }
        await resolvePendingAgySessionIfNeeded()
        guard !Task.isCancelled, !hasUnresolvedAgySession else { return }
        if !backingOff, codexHoldCheckIsDue { await checkCodexHold() }
        guard !Task.isCancelled else { return }
        await restoreIfNeeded()
        guard !Task.isCancelled else { return }
        if let pendingSave = postOpenSaveTask {
            postOpenSaveTask = nil
            await pendingSave.value
            guard !Task.isCancelled else { return }
        }
        guard let engine, !isAwaitingSession else {
            if !isVisible, let yieldBeforeBackgroundPublish = source.yieldBeforeBackgroundPublish {
                await yieldBeforeBackgroundPublish()
                guard !Task.isCancelled else { return }
            }
            matchSends()
            refreshBackgroundWork()
            if !backingOff, launchCheckIsDue { await checkLaunch() }
            return
        }
        let context = projectionContext
        let snapshot: ChatConversationSnapshot
        var readStart = now()
        readsBegun += 1
        var read = readsBegun
        var polled = false
        var opened = false
        var didRead = true
        var readOlder = false
        let pollsFirst = pollsBeforeNextOlderPage
        pollsBeforeNextOlderPage = false
        let engineRead = PerfTrace.beginInterval("chat.read", "pane=\(agent.paneID)")
        if backingOff {
            pollsBeforeNextOlderPage = pollsFirst
            snapshot = await engine.reproject(context: context)
            didRead = false
        } else if let request = olderRequest, !pollsFirst {
            snapshot = await engine.loadOlder(
                context: context, automatic: request == .automatic, seeksPrompt: request == .latestPrompt)
            readOlder = true
            pollsBeforeNextOlderPage = true
        } else if case .following = conversation.phase {
            if needsRelocate {
                needsRelocate = false
                snapshot = await engine.relocate(context: context)
                if snapshot.readFailure != nil, !Task.isCancelled, engine === self.engine { needsRelocate = true }
            } else {
                snapshot = await engine.poll(context: context)
            }
            polled = true
        } else if openIsDue {
            if let early = await takeEarlyOpen(by: engine, context: context) {
                snapshot = early.snapshot
                readStart = early.open.startedAt
                read = early.open.read
            } else {
                let opensForViewer = runningVisible && conversation.phase == .locating
                snapshot = await SSHOperationContext.$priority.withValue(
                    opensForViewer ? .interactive : SSHOperationContext.priority
                ) {
                    await engine.open(
                        directories: directories, context: context, lostAMessage: hasLostAMessage,
                        requiresLiveBody: hasUnsettledSends)
                }
            }
            if !Task.isCancelled, engine === self.engine { scheduleNextOpen(after: snapshot) }
            opened = true
        } else {
            snapshot = await engine.reproject(context: context)
            didRead = false
        }
        PerfTrace.endInterval(
            engineRead,
            "kind=\(readOlder ? "older" : polled ? "poll" : opened ? "open" : "reproject") entries=\(snapshot.transcript.entries.count)"
        )
        if !isVisible, let yieldBeforeBackgroundPublish = source.yieldBeforeBackgroundPublish {
            await yieldBeforeBackgroundPublish()
        }
        guard !Task.isCancelled, engine === self.engine, !isAwaitingSession else { return }
        if didRead { stepReadTheHost = true }
        if readOlder, snapshot.older != .loading {
            olderRequest = nil
            pollsBeforeNextOlderPage = false
            appliedRevision = nil
        }
        let versionBeforeApply = conversation.entriesVersion
        apply(snapshot, from: engine)
        if polled {
            notePoll(
                appended: conversation.entriesVersion != versionBeforeApply,
                seconds: now().timeIntervalSince(readStart))
        }
        if polled || opened, case .following = snapshot.phase, snapshot.readFailure == nil {
            lastReadStartedAt = readStart
            lastAppliedRead = read
            if !snapshot.hasUnreadRecords { readToEndStartedAt = readStart }
        }
        matchSends()
        if startSendReadBack() { matchSends() }
        startLatestPromptSearch()
        if hasReadLive { refreshBackgroundWork() }
        if deferSecondaryAfterInitialOpen, opened || polled {
            postOpenSaveTask?.cancel()
            let saveEngine = engine
            postOpenSaveTask = Task(priority: .utility) {
                await saveEngine.save()
            }
            await checkReturnedSends()
            guard !Task.isCancelled, engine === self.engine, !isAwaitingSession else { return }
            await checkRefusedCompactions()
            guard !Task.isCancelled, engine === self.engine, !isAwaitingSession else { return }
            await checkSendWitnesses()
            guard !Task.isCancelled, engine === self.engine, !isAwaitingSession else { return }
            judgePickGuard()
            guard engine === self.engine, !isAwaitingSession else { return }
            refreshBackgroundWork()
            handedOffParallelRefresh = true
            schedulePostOpenSecondary(
                engine: engine,
                snapshot: snapshot,
                polled: polled,
                opened: opened,
                backingOff: backingOff,
                parallelRefresh: parallelRefresh,
                shouldDeferAgentRefresh: shouldDeferAgentRefresh)
            return
        }
        await engine.save()
        guard !Task.isCancelled, engine === self.engine, !isAwaitingSession else { return }
        await checkReturnedSends()
        guard !Task.isCancelled, engine === self.engine, !isAwaitingSession else { return }
        await checkRefusedCompactions()
        guard !Task.isCancelled, engine === self.engine, !isAwaitingSession else { return }
        await checkSendWitnesses()
        guard !Task.isCancelled, engine === self.engine, !isAwaitingSession else { return }
        judgePickGuard()
        guard engine === self.engine, !isAwaitingSession else { return }
        await runSecondaryBackgroundWorkScans(
            engine: engine, snapshot: snapshot, polled: polled, opened: opened)
        if !isVisible, let yieldBeforeBackgroundPublish = source.yieldBeforeBackgroundPublish {
            await yieldBeforeBackgroundPublish()
        }
        guard !Task.isCancelled, engine === self.engine, !isAwaitingSession else { return }
        refreshBackgroundWork()
        guard !Task.isCancelled else { return }
        if !backingOff, launchCheckIsDue { await checkLaunch() }
    }

    private func runSecondaryBackgroundWorkScans(
        engine: ChatConversationEngine, snapshot: ChatConversationSnapshot, polled: Bool, opened: Bool
    ) async {
        if olderRequest == nil, polled, case .following = snapshot.phase, snapshot.readFailure == nil {
            let progress = await engine.followWorkflows()
            if engine === self.engine { workflowProgress = progress }
            if program == .claude {
                let workflowEnds = await engine.followClaudeWorkflowEnds()
                if engine === self.engine {
                    claudeWorkflowEvidence = stampingEndPromptOffsets(workflowEnds, previous: claudeWorkflowEvidence)
                }
            }
        }
        if olderRequest == nil, program == .claude, polled || opened,
            case .following = snapshot.phase, snapshot.readFailure == nil
        {
            if !snapshot.readsFromStart {
                await engine.followClaudeBackgroundCommands()
            }
            if snapshot.transcript.backgroundWork.contains(where: { $0.kind == .command })
                || !claudeCommandEvidence.isEmpty
            {
                let commandOutputs = await engine.followClaudeCommandOutputs()
                if engine === self.engine { claudeCommandEvidence = commandOutputs }
            }
            if !snapshot.readsFromStart
                || snapshot.transcript.backgroundWork.contains(where: { $0.kind == .teammate })
                || !claudeTeammateEvidence.isEmpty
            {
                let teammates = await engine.followClaudeTeammates()
                if engine === self.engine {
                    claudeTeammateEvidence = stampingEndPromptOffsets(teammates, previous: claudeTeammateEvidence)
                }
            }
        }
        if olderRequest == nil, program == .agy, polled || opened,
            case .following = snapshot.phase, snapshot.readFailure == nil
        {
            if !snapshot.transcript.backgroundWork.isEmpty || !agyFileEvidence.isEmpty {
                let fileEvidence = await engine.followAgyBackgroundWork()
                if engine === self.engine {
                    agyFileEvidence = stampingEndPromptOffsets(fileEvidence, previous: agyFileEvidence)
                }
            }
        }
        if olderRequest == nil, ChatSideQuestionRules.supports(program), polled || opened,
            case .following = snapshot.phase, snapshot.readFailure == nil
        {
            let poll = await engine.followSideQuestions(expectingActivity: sideChat.isAnswering)
            if engine === self.engine {
                rawAgySideQuestions = poll.agySnapshot
                sideQuestionsHoldActivePace = poll.holdsActivePace
                observeSideQuestions(poll)
                await confirmSideQuestionOnScreen()
            }
        }
        guard !Task.isCancelled, engine === self.engine, !isAwaitingSession else { return }
        if olderRequest == nil, polled || opened,
            case .following = snapshot.phase, snapshot.readFailure == nil,
            program == .agy || program == .omp || program == .codex || program == .claude
        {
            let isActive = agent.status == .working || snapshot.transcript.turns.last?.ending == nil
            let scan = await engine.followArtifacts(
                isActive: isActive,
                hintMarker: artifactHintMarker(for: snapshot))
            if engine === self.engine {
                let changed = scan != artifactSideScan
                artifactSideScan = scan
                recomputeArtifacts()
                if changed {
                    Task(priority: .utility) {
                        await engine.save()
                    }
                }
            }
        }
        guard !Task.isCancelled, engine === self.engine, !isAwaitingSession else { return }
        if olderRequest == nil {
            await checkAgyBackgroundWorkScreen(from: engine)
        }
    }

    private func schedulePostOpenSecondary(
        engine: ChatConversationEngine,
        snapshot: ChatConversationSnapshot,
        polled: Bool,
        opened: Bool,
        backingOff: Bool,
        parallelRefresh: (revision: Int, task: Task<ParallelRefreshResult, Never>)?,
        shouldDeferAgentRefresh: Bool
    ) {
        cancelPostOpenSecondary()
        postOpenParallelRefreshTask = parallelRefresh?.task
        postOpenSecondaryNeedsRefresh = parallelRefresh != nil || shouldDeferAgentRefresh
        let token = UUID()
        postOpenSecondaryToken = token
        postOpenSecondaryTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard !Task.isCancelled, let self, self.postOpenSecondaryToken == token,
                !self.hasEnded, !self.isSuspended
            else { return }
            defer {
                if self.postOpenSecondaryToken == token {
                    self.postOpenSecondaryToken = nil
                    self.postOpenSecondaryTask = nil
                    self.postOpenSecondaryNeedsRefresh = false
                    self.postOpenParallelRefreshTask = nil
                }
            }
            guard await self.acquireStepGate() else { return }
            defer { self.releaseStepGate() }
            guard !Task.isCancelled, self.postOpenSecondaryToken == token,
                !self.hasEnded, !self.isSuspended
            else { return }
            if let parallelRefresh {
                let result = await parallelRefresh.task.value
                guard !Task.isCancelled, self.postOpenSecondaryToken == token,
                    !self.hasEnded, !self.isSuspended
                else { return }
                self.postOpenSecondaryNeedsRefresh = false
                let previousEngine = self.engine
                await self.applyParallelAgentRefresh(revision: parallelRefresh.revision, result: result)
                if self.engine !== previousEngine {
                    if !self.hasEnded, !self.isSuspended { self.wake() }
                    return
                }
            } else if shouldDeferAgentRefresh {
                self.postOpenSecondaryNeedsRefresh = false
                let previousEngine = self.engine
                if let fresh = await self.refreshAgent() {
                    if self.engine !== previousEngine {
                        if !self.hasEnded, !self.isSuspended { self.wake() }
                        return
                    }
                    guard !Task.isCancelled, self.postOpenSecondaryToken == token else { return }
                    await self.checkStartScreen(fresh)
                }
                if self.engine !== previousEngine {
                    if !self.hasEnded, !self.isSuspended { self.wake() }
                    return
                }
            }
            guard !Task.isCancelled, self.postOpenSecondaryToken == token,
                engine === self.engine, !self.isAwaitingSession
            else { return }
            await self.runSecondaryBackgroundWorkScans(
                engine: engine, snapshot: snapshot, polled: polled, opened: opened)
            guard !Task.isCancelled, self.postOpenSecondaryToken == token,
                engine === self.engine, !self.isAwaitingSession
            else { return }
            self.refreshBackgroundWork()
            guard !Task.isCancelled, self.postOpenSecondaryToken == token else { return }
            if !backingOff, self.launchCheckIsDue {
                await self.checkLaunch()
            }
        }
    }

    private func cancelPostOpenSecondary() {
        postOpenSecondaryToken = nil
        postOpenSecondaryTask?.cancel()
        postOpenSecondaryTask = nil
        postOpenSecondaryNeedsRefresh = false
        postOpenParallelRefreshTask?.cancel()
        postOpenParallelRefreshTask = nil
    }

    private func startParallelAgentRefresh() -> (revision: Int, task: Task<ParallelRefreshResult, Never>) {
        needsAgentRefresh = false
        lastAgentRefresh = now()
        let recordRevision = sessionRecordRevision
        if let sessionEvidence = source.sessionEvidence {
            let program = program
            let isOnNativeWindows = source.isOnNativeWindows()
            let droidTarget = source.screen.droidTarget
            let cache = processIdentityCache
            let task = Task.detached(priority: .userInitiated) { () async -> ParallelRefreshResult in
                do {
                    let (evidence, target): (ChatSessionEvidence, DroidDialogTarget?) =
                        try await ProcessIdentityCache.withCache(cache) { () async throws -> (ChatSessionEvidence, DroidDialogTarget?) in
                            try await AgentChatStore.evidence(
                                for: program, isOnNativeWindows: isOnNativeWindows, target: droidTarget,
                                otherwise: sessionEvidence)
                        }
                    return .evidence(evidence, target)
                } catch {
                    return .failure(error)
                }
            }
            return (recordRevision, task)
        }
        let agentInfo = source.agentInfo
        let task = Task.detached(priority: .userInitiated) { () async -> ParallelRefreshResult in
            do {
                return .record(try await agentInfo())
            } catch {
                return .failure(error)
            }
        }
        return (recordRevision, task)
    }

    private func applyParallelAgentRefresh(revision recordRevision: Int, result: ParallelRefreshResult) async {
        guard !Task.isCancelled, recordRevision == sessionRecordRevision else { return }
        switch result {
        case .evidence(let evidence, let target):
            agentRefreshFailure = nil
            updateReadFailure()
            adoptEvidence(evidence, droid: target)
        case .record(let fresh):
            consecutiveAgentRefreshLinkFailures = 0
            agentRefreshFailure = nil
            updateReadFailure()
            adoptRecord(fresh)
            await checkStartScreen(fresh)
        case .failure(let error):
            guard !(error is CancellationError), error as? TransportError != .cancelled else { return }
            let failure: TransportError =
                switch error {
                case let error as TransportError:
                    error == .timedOut && source.sessionEvidence != nil ? .hostFileTimedOut : error
                case RexControlError.deadlineExceeded:
                    .hostFileTimedOut
                default:
                    .channelFailed(detail: String(describing: type(of: error)))
                }
            if source.sessionEvidence == nil {
                consecutiveAgentRefreshLinkFailures =
                    failure.isLinkFailure ? consecutiveAgentRefreshLinkFailures + 1 : 0
                guard consecutiveAgentRefreshLinkFailures != 1 else { return }
            }
            agentRefreshFailure = failure
            updateReadFailure()
        }
    }

    private func restoreIfNeeded() async {
        while engine == nil, resolution == .noSession {
            let recordRevision = sessionRecordRevision
            let session = await source.cachedSession(agent)
            guard !Task.isCancelled else { return }
            guard recordRevision == sessionRecordRevision else { continue }
            guard engine == nil, resolution == .noSession, evidenceReason == nil,
                case .bound(let reference) = ConversationReference.resolve(session), reference.program == program,
                !awaitsCodexHold(reference)
            else { break }
            followReference(cachedReference: reference)
        }
        while !restored, let engine {
            let snapshot = await engine.restore()
            guard !Task.isCancelled else { return }
            // A Console update can switch sessions during a disk read.
            // Finish restoring the new identity before doing remote work.
            guard engine === self.engine else { continue }
            restored = true
            apply(snapshot, from: engine)
            matchSends()
            refreshBackgroundWork()
        }
        if isReadingSavedCopy { isReadingSavedCopy = false }
    }

    /// Antigravity CLI and Claude Code report `Idle` or `Done` once a
    /// foreground turn finishes, even while their Subagents, Workflows,
    /// background commands, or Monitors keep running. Keep polling gently
    /// while hidden until they finish so the Console's Working adaptation
    /// clears on time.
    private var watchesBackgroundWorkWhileHidden: Bool {
        guard program.promotesBackgroundWorkToWorking else { return false }
        if hasRunningBackgroundWork { return true }
        return isHostConnected && conversation.readFailure != nil && swarmState?.holdsActivePace == true
    }

    private var shouldRunLoop: Bool {
        isVisible || watchesBackgroundWorkWhileHidden
    }

    private func startLoop(afterPause: Bool = false) {
        guard shouldRunLoop, !isSuspended, loop == nil else { return }
        let previous = finishing
        let id = UUID()
        loopID = id
        isWatchingWhileHidden = !isVisible
        loop = Task { [weak self] in
            await previous?.value
            if afterPause, let self, !Task.isCancelled, !self.isVisible, self.shouldRunLoop {
                await self.pause(self.timing.idleInterval)
            }
            while !Task.isCancelled {
                guard let self, self.shouldRunLoop else { break }
                if !self.isVisible {
                    await self.source.yieldToVisibleChat?()
                    guard !Task.isCancelled, self.shouldRunLoop else { break }
                }
                self.isWatchingWhileHidden = !self.isVisible
                let fastInitialOpen = self.isVisible && self.needsFastInitialOpen
                await self.step(deferSecondaryAfterInitialOpen: fastInitialOpen)
                guard !Task.isCancelled, self.shouldRunLoop else { break }
                // The next page of a request doesn't wait for the pace.
                if self.isVisible, self.olderRequest != nil, self.engine != nil, !self.isAwaitingSession,
                    !self.isBackingOffTimeout
                {
                    continue
                }
                await self.pause(self.isVisible ? self.interval : self.timing.idleInterval)
                self.endAppendedRepollBurstIfSpent()
            }
            guard let self, !Task.isCancelled else { return }
            if let pendingSave = self.postOpenSaveTask {
                self.postOpenSaveTask = nil
                await pendingSave.value
            }
            await self.engine?.save(force: true)
            if self.loopID == id {
                self.loop = nil
                self.loopID = nil
                self.isWatchingWhileHidden = false
            }
        }
    }

    private func stopLoop() {
        codexCatalogTask?.cancel()
        codexCatalogTask = nil
        cancelPostOpenSecondary()
        dropEarlyOpen()
        isWatchingWhileHidden = false
        guard let loop else { return }
        loop.cancel()
        sleeper?.cancel()
        self.loop = nil
        loopID = nil
        let engine = engine
        let pendingSave = postOpenSaveTask
        postOpenSaveTask = nil
        finishing = Task {
            await loop.value
            await pendingSave?.value
            await engine?.save(force: true)
        }
    }

    private func pause(_ duration: Duration) async {
        if wakeRequested {
            wakeRequested = false
            return
        }
        let sleeper = Task<Void, Never> { try? await Task.sleep(for: duration) }
        self.sleeper = sleeper
        await sleeper.value
        self.sleeper = nil
        wakeRequested = false
    }

    private func wake() {
        if let sleeper {
            sleeper.cancel()
        } else {
            wakeRequested = true
        }
    }

    private func requestUserVisibleRead() {
        guard isVisible, !hasEnded else { return }
        needsUserRequestedVisibleRead = true
        if !isSuspended, isHostConnected {
            source.onWillPerformVisibleRead?()
        }
    }

    /// The pause after each turn. Internal for tests.
    ///
    /// A conversation read by query keeps its own active pace (ADR 0025).
    package var interval: Duration {
        if let timeoutRetry, isBackingOffTimeout {
            return .seconds(timeoutRetry.nextAttempt.timeIntervalSince(now()))
        }
        guard let due = lateEvidenceCheckAt else { return loopPace }
        return min(loopPace, .seconds(max(0, due.timeIntervalSince(now()))))
    }

    private var loopPace: Duration {
        if engine == nil {
            return .seconds(isLaunchingEvidence ? min(timing.sessionRecheck, 0.5) : timing.sessionRecheck)
        }
        if source.adapter.readsByQuery || conversation.isReadByQuery { return pace(active: timing.queryActiveInterval) }
        let active = timing.activeInterval
        let paced = pace(active: active)
        return paced == active ? appendedRepollPace(active: active) : paced
    }

    private func appendedRepollPace(active: Duration) -> Duration {
        guard (1...max(1, timing.appendedRepollBurst)).contains(appendingPollStreak) else {
            return active
        }
        let scaled = Duration.seconds(lastPollSeconds / 2)
        return min(active, max(timing.appendedRepollInterval, scaled))
    }

    package func endAppendedRepollBurstIfSpent() {
        if appendingPollStreak > timing.appendedRepollBurst { appendingPollStreak = 0 }
    }

    private func notePoll(appended: Bool, seconds: TimeInterval) {
        lastPollSeconds = seconds
        appendingPollStreak = appended ? appendingPollStreak + 1 : 0
    }

    private var isBackingOffTimeout: Bool {
        timeoutRetry.map { now() < $0.nextAttempt } ?? false
    }

    private func pace(active: Duration) -> Duration {
        if [.working, .blocked].contains(agent.status) || isWorkingWithoutStatus { return active }
        if let lastActivity, now().timeIntervalSince(lastActivity) < timing.activeLinger {
            return active
        }
        // herdr can report the Agent idle while its program still runs
        // work in the background.
        if backgroundWork.holdsActivePace
            || swarm.holdsActivePace
            || agySideQuestions?.holdsActivePace == true
            || sideQuestionsHoldActivePace
            || sideChat.isAnswering
        { return active }
        return isVisible
            ? max(active, min(timing.idleInterval, timing.visibleIdleInterval))
            : timing.idleInterval
    }

    private func readTimedOutConversationNow() {
        guard let timeoutRetry else { return }
        self.timeoutRetry = ChatTimeoutRetry(attempts: timeoutRetry.attempts, nextAttempt: now())
    }

    private func noteReadOutcome() {
        guard conversation.readFailure == .hostFileTimedOut else {
            timeoutRetry = nil
            return
        }
        let attempts = (timeoutRetry?.attempts ?? 0) + 1
        let delays = timing.timeoutBackoff
        let delay = delays.isEmpty ? 0 : delays[min(attempts, delays.count) - 1]
        timeoutRetry = ChatTimeoutRetry(attempts: attempts, nextAttempt: now().addingTimeInterval(delay))
    }

    // MARK: Session

    private var sessionRecheckIsDue: Bool {
        if agentRefreshFailure != nil {
            guard let lastAgentRefresh else { return true }
            return now().timeIntervalSince(lastAgentRefresh) >= timing.sessionRecheck
        }
        if isLaunchingEvidence, isVisible {
            guard let lastAgentRefresh else { return true }
            return now().timeIntervalSince(lastAgentRefresh) >= min(timing.sessionRecheck, 0.5)
        }
        // Devin can replace the ACP writer during /resume without changing
        // the pane's status or the last session reported by a hook.
        let watchesForeground = isVisible
            && (program == .amp || program == .devin || (program == .agy && agent.status == .unknown))
        guard source.sessionEvidence == nil || watchesForeground else { return false }
        let interval: TimeInterval
        if engine == nil || isUnavailable || consecutiveAgentRefreshLinkFailures > 0 {
            interval = timing.sessionRecheck
        } else if watchesForeground || (isVisible && ChatAgentActivity(agent.status) == .idle) {
            interval = timing.idleSessionRecheck
        } else {
            return false
        }
        guard let lastAgentRefresh else { return true }
        return now().timeIntervalSince(lastAgentRefresh) >= interval
    }

    /// Re-reads the Agent's record and adopts the session it reports.
    /// Returns the record, unless reading it failed or a newer Console
    /// record overtook it.
    private func refreshAgent() async -> Agent? {
        needsAgentRefresh = false
        lastAgentRefresh = now()
        let recordRevision = sessionRecordRevision
        do {
            if let sessionEvidence = source.sessionEvidence {
                if isRunningUnviewedPrefetch, !isVisible, agent.agentSession == nil, engine == nil {
                    needsAgentRefresh = true
                    return nil
                }
                stepReadTheHost = true
                let (evidence, target) = try await HerdrCoreSessionBinder.$leavesLabels.withValue(isUnseenBackgroundRead) {
                    try await readEvidence(sessionEvidence)
                }
                guard !Task.isCancelled, recordRevision == sessionRecordRevision else { return nil }
                let earlyRoot = await earlyOpenRoot(for: evidence)
                guard !Task.isCancelled, recordRevision == sessionRecordRevision else { return nil }
                if let earlyRoot {
                    evidenceRoot = earlyRoot
                    engineTranscriptRoot = earlyRoot
                }
                agentRefreshFailure = nil
                updateReadFailure()
                adoptEvidence(evidence, droid: target)
                if isAwaitingSession { dropEarlyOpen() }
                return nil
            }
            stepReadTheHost = true
            let fresh = try await source.agentInfo()
            guard !Task.isCancelled, recordRevision == sessionRecordRevision else { return nil }
            consecutiveAgentRefreshLinkFailures = 0
            agentRefreshFailure = nil
            updateReadFailure()
            adoptRecord(fresh)
            return fresh
        } catch {
            guard !Task.isCancelled, recordRevision == sessionRecordRevision,
                !(error is CancellationError), error as? TransportError != .cancelled
            else { return nil }
            let failure: TransportError =
                switch error {
                case let error as TransportError:
                    error == .timedOut && source.sessionEvidence != nil ? .hostFileTimedOut : error
                case RexControlError.deadlineExceeded:
                    .hostFileTimedOut
                default:
                    .channelFailed(detail: String(describing: type(of: error)))
                }
            // A core Host's check never runs on a timer, so no second one would
            // come to say so: it says so now.
            if source.sessionEvidence == nil {
                consecutiveAgentRefreshLinkFailures =
                    failure.isLinkFailure ? consecutiveAgentRefreshLinkFailures + 1 : 0
                guard consecutiveAgentRefreshLinkFailures != 1 else { return nil }
            }
            agentRefreshFailure = failure
            updateReadFailure()
            return nil
        }
    }

    /// Adopts the session in a record herdr just answered with. The
    /// Console's record keeps whatever its last snapshot said; herdr's
    /// answer here is newer, and only a later change to that record
    /// overrides it.
    private func adoptRecord(_ fresh: Agent) {
        let identityChanged = !sameIdentity(agent, fresh)
        if identityChanged {
            processIdentityCache.invalidateAll()
            agent = fresh
            blocked.update(activity: ChatAgentActivity(fresh.status))
            sideNote?.update(activity: ChatAgentActivity(fresh.status))
            noteActivity(ChatAgentActivity(fresh.status))
            forgetStaleSession()
            forgetSwitch()
            codexReportCheck = nil
            hasReportedSession = false
            needsLaunchCheck = true
            needsCodexHoldCheck = true
        }
        adopt(resolveReported(fresh.agentSession), replacingAgent: identityChanged)
        followUnderLiveRoot()
    }

    private func followUnderLiveRoot() {
        guard source.sessionEvidence == nil, let followed,
            let root = source.movedTranscriptRoot?(followed), root != engineTranscriptRoot
        else { return }
        if case .following = conversation.phase { return }
        followReference(force: true)
    }

    private nonisolated static func evidence(
        for program: ChatProgram, isOnNativeWindows: Bool,
        target read: (@Sendable () async throws -> DroidDialogTarget?)?,
        otherwise fallback: @Sendable () async throws -> ChatSessionEvidence
    ) async throws -> (ChatSessionEvidence, DroidDialogTarget?) {
        if program.pinsComposerToSession, let target = try? await read?() {
            if let id = target.sessionID {
                return (
                    .bound(
                        sessionID: id, transcriptRoot: target.transcriptFolder, directory: target.directory),
                    target)
            }
            if program == .droid, isOnNativeWindows {
                return (.unavailable(.cannotTellSessionOnWindows(program)), nil)
            }
        }
        return (try await fallback(), nil)
    }

    private func readEvidence(_ fallback: @escaping @Sendable () async throws -> ChatSessionEvidence) async throws
        -> (ChatSessionEvidence, DroidDialogTarget?)
    {
        try Task.checkCancellation()
        let revision = sessionRecordRevision
        let leavesLabels = HerdrCoreSessionBinder.leavesLabels
        let flight: InFlightEvidenceRead
        if let existing = inFlightEvidenceRead,
            existing.revision == revision,
            existing.leavesLabels == leavesLabels,
            existing.result == nil
        {
            flight = existing
        } else {
            let created = InFlightEvidenceRead(revision: revision, leavesLabels: leavesLabels)
            let program = program
            let isOnNativeWindows = source.isOnNativeWindows()
            let droidTarget = source.screen.droidTarget
            let cache = processIdentityCache
            let priority = SSHOperationContext.priority
            inFlightEvidenceRead = created
            created.task = Task { @MainActor [weak self, weak created] in
                let outcome: Result<(ChatSessionEvidence, DroidDialogTarget?), any Error>
                do {
                    let value: (ChatSessionEvidence, DroidDialogTarget?) =
                        try await SSHOperationContext.$priority.withValue(priority) { () async throws -> (ChatSessionEvidence, DroidDialogTarget?) in
                            try await ProcessIdentityCache.withCache(cache) { () async throws -> (ChatSessionEvidence, DroidDialogTarget?) in
                                try await HerdrCoreSessionBinder.$leavesLabels.withValue(leavesLabels) { () async throws -> (ChatSessionEvidence, DroidDialogTarget?) in
                                    try await AgentChatStore.evidence(
                                        for: program, isOnNativeWindows: isOnNativeWindows, target: droidTarget,
                                        otherwise: fallback)
                                }
                            }
                        }
                    outcome = .success(value)
                } catch {
                    outcome = .failure(error)
                }
                guard let created else { return }
                created.result = outcome
                if self?.inFlightEvidenceRead?.id == created.id {
                    self?.inFlightEvidenceRead = nil
                }
                let waiters = created.continuations
                created.continuations.removeAll()
                for continuation in waiters.values {
                    continuation.resume(with: outcome)
                }
            }
            flight = created
        }
        let waiterID = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    if flight.continuations.isEmpty, flight.result == nil {
                        if self.inFlightEvidenceRead?.id == flight.id {
                            self.inFlightEvidenceRead = nil
                        }
                        flight.task?.cancel()
                    }
                    return
                }
                if let outcome = flight.result {
                    continuation.resume(with: outcome)
                    return
                }
                flight.continuations[waiterID] = continuation
            }
        } onCancel: {
            Task { @MainActor [weak self, weak flight] in
                guard let flight, let continuation = flight.continuations.removeValue(forKey: waiterID) else {
                    return
                }
                continuation.resume(throwing: CancellationError())
                if flight.continuations.isEmpty, flight.result == nil {
                    if self?.inFlightEvidenceRead?.id == flight.id {
                        self?.inFlightEvidenceRead = nil
                    }
                    flight.task?.cancel()
                }
            }
        }
    }

    private func adoptEvidence(_ evidence: ChatSessionEvidence, droid: DroidDialogTarget? = nil) {
        if program.pinsComposerToSession { displayedDroidTarget = droid }
        hasRunSinceEvidence = false
        if let amp = source.files.amp {
            if let before = ampBinding, let after = amp.current, before != after,
                before.binding.thread == after.binding.thread {
                adopt(.noSession)
            }
            ampBinding = amp.current
        }
        switch evidence {
        case .bound(let sessionID, let transcriptRoot, let directory):
            isLaunchingEvidence = false
            forgetPick()
            let shown = followed
            let continuation = linkedContinuation
            adoptBinding(sessionID: sessionID, transcriptRoot: transcriptRoot, directory: directory)
            if !source.requiresIndependentInputSession, let shown, let followed,
                !followed.namesSameSession(as: shown), followed != continuation
            {
                movedSinceDraft = true
                draftAtMove = composerDraft
            }
            reportBoundProcessSession(sessionID: sessionID)
            if program == .agy {
                source.onAgyConversationBound?(
                    evidenceRoot ?? transcriptRoot,
                    agyRootSessionID ?? followed?.sessionID ?? sessionID)
            }
        case .picked(let sessionID, let transcriptRoot):
            isLaunchingEvidence = false
            followsPick = true
            adoptBinding(sessionID: sessionID, transcriptRoot: transcriptRoot, directory: nil)
            if !source.requiresIndependentInputSession {
                reportBoundProcessSession(sessionID: sessionID)
            }
            if program == .agy {
                source.onAgyConversationBound?(
                    evidenceRoot ?? transcriptRoot,
                    agyRootSessionID ?? followed?.sessionID ?? sessionID)
            }
        case .unavailable(let reason):
            isLaunchingEvidence = false
            let leavesPick = followsPick
            forgetPick()
            evidenceReason = reason
            if program == .agy {
                source.onAgyConversationBound?(nil, nil)
            }
            if leavesPick || (source.files.amp?.isReadOnly == true && followed != nil) {
                leaveUnconfirmedConversation()
            } else {
                awaitSession(reason)
            }
            scheduleUnannouncedEvidenceCheck(after: reason)
        case .pickUnconfirmed(let reason):
            isLaunchingEvidence = false
            evidenceReason = reason
            if program == .agy {
                source.onAgyConversationBound?(nil, nil)
            }
            awaitSession(reason)
        case .launching:
            isLaunchingEvidence = true
            let leavesPick = followsPick
            forgetPick()
            evidenceReason = nil
            if program == .agy {
                source.onAgyConversationBound?(nil, nil)
            }
            if leavesPick {
                leaveUnconfirmedConversation()
            } else if resolution != .noSession {
                adopt(.noSession)
            } else if isAwaitingSession {
                conversation.phase = awaitingPhase
            } else {
                showUnavailable()
            }
        }
    }

    /// The next of `Timing.unannouncedEvidenceChecks`, while any is left: what a
    /// Pi or Oh My Pi's extension keeps on a Rex Host, and the log line that
    /// confirms a Droid's session, arrive with no event, so nothing else would
    /// bring the check that reads them.
    private func scheduleUnannouncedEvidenceCheck(after reason: ChatUnavailableReason) {
        let arrivesUnannounced = switch reason {
        case .cannotTellSessionOnRex, .droidSessionUnconfirmed, .cannotTellSessionOnWindows(.droid),
            .cannotTellSession(.grok), .cannotTellSessionOnWindows(.grok): true
        default: false
        }
        guard arrivesUnannounced, unannouncedEvidenceChecksTaken < timing.unannouncedEvidenceChecks.count
        else { return }
        lateEvidenceCheckAt = now().addingTimeInterval(timing.unannouncedEvidenceChecks[unannouncedEvidenceChecksTaken])
        unannouncedEvidenceChecksTaken += 1
    }

    /// Nothing the check found names a session. Whatever Chat has been showing stays
    /// readable (`isAwaitingSession`).
    private func awaitSession(_ reason: ChatUnavailableReason) {
        guard resolution == .noSession else {
            adopt(.noSession)
            return
        }
        if isAwaitingSession {
            conversation.phase = .unavailable(reason)
        } else {
            showUnavailable()
        }
    }

    private func adoptBinding(sessionID: String, transcriptRoot: String?, directory: String?) {
        evidenceReason = nil
        evidenceDirectory = directory
        let reference = ConversationReference(program: program, sessionID: sessionID)
        // Its id and its file, in either order, are the conversation Chat is reading.
        if case .following = conversation.phase, let followed, resolution == .bound(followed),
            followed != reference, followed.namesSameSession(as: reference)
        {
            return
        }
        // The same id under another root is another file.
        let movedRoot = followed != nil && evidenceRoot != transcriptRoot
        let rootsSavedCopy =
            movedRoot && evidenceRoot == nil && resolution == .noSession && followed == reference
        let savedScope = transcriptCacheScope
        evidenceRoot = transcriptRoot
        refreshCodexModelCatalogIfNeeded()
        if rootsSavedCopy, transcriptCacheScope == savedScope, let followed {
            dropEarlyOpen()
            cancelPostOpenSecondary()
            postOpenSaveTask = nil
            engine = makeEngine(followed)
            restored = false
            appliedRevision = nil
            adopt(.bound(reference))
        } else {
            adopt(.bound(reference), replacingAgent: movedRoot)
        }
    }

    private var codexCatalogScope: String {
        source.sessionEvidence == nil
            ? (followed.flatMap(activeSessionSeed(for:))?.transcriptRoot ?? "tui")
            : (evidenceRoot ?? "default")
    }

    package func refreshCodexModelCatalogIfNeeded() {
        guard program == .codex, isVisible, !isSuspended, isHostConnected else { return }
        let scope = codexCatalogScope
        guard loadedCodexCatalogScope != scope, codexCatalogTask == nil else { return }
        let configRoot = source.sessionEvidence == nil
            ? followed.flatMap(activeSessionSeed(for:))?.transcriptRoot
            : evidenceRoot
        let files = source.files
        codexCatalogTask = Task { [weak self] in
            do {
                let catalog = try await CodexModelCatalog.read(files: files, configRoot: configRoot)
                guard let self, !Task.isCancelled else { return }
                self.codexCatalogTask = nil
                self.loadedCodexCatalogScope = scope
                self.codexModelCatalog = catalog ?? .fallback
                if self.codexCatalogScope != scope {
                    self.refreshCodexModelCatalogIfNeeded()
                }
            } catch {
                guard let self else { return }
                self.codexCatalogTask = nil
            }
        }
    }

    /// Due while Chat shows the conversation, after anything that may mean
    /// the program was started again, and every session recheck while the
    /// placeholder shows a notice, so it clears once the user restarts the
    /// program, or after a failed read.
    private var launchCheckIsDue: Bool {
        guard program.mayShareSessionServer, isVisible, source.processInfo != nil, !launchCheckUnavailable else {
            return false
        }
        if needsLaunchCheck { return true }
        let showsNotice: Bool
        if case .unavailable(let reason) = conversation.phase {
            showsNotice = reason.launchNotice(launchNotice) != nil
        } else {
            showsNotice = false
        }
        guard showsNotice || launchCheckFailed, let lastLaunchCheck else { return false }
        return now().timeIntervalSince(lastLaunchCheck) >= timing.sessionRecheck
    }

    /// Reads whether Codex in the Agent's pane runs on its shared server:
    /// launched without an option that keeps it off one, while one runs. A
    /// failed read keeps the last answer; Chat itself never depends on it.
    private func checkLaunch() async {
        guard let processInfo = source.processInfo else { return }
        needsLaunchCheck = false
        lastLaunchCheck = now()
        let info: PaneProcessInfo
        do {
            info = try await processInfo()
        } catch {
            guard !Task.isCancelled else { return }
            if case .hostFeatureUnavailable? = error as? TransportError {
                launchCheckUnavailable = true
                launchNotice = nil
            } else {
                launchCheckFailed = true
            }
            hasCheckedLaunch = true
            return
        }
        var notice: ChatLaunchNotice?
        if CodexLaunch.launchesOnSharedServer(info) == true {
            do {
                let socket = CodexLaunch.controlSocketPath(home: try await source.files.home())
                if try await source.files.status(socket) != nil { notice = .codexSharedServer }
            } catch {
                guard !Task.isCancelled else { return }
                launchCheckFailed = true
                hasCheckedLaunch = true
                return
            }
        }
        guard !Task.isCancelled else { return }
        launchCheckFailed = false
        if launchNotice != notice { launchNotice = notice }
        hasCheckedLaunch = true
    }

    private func awaitsCodexHold(_ reference: ConversationReference) -> Bool {
        guard source.codexThreadHold != nil, !codexHoldUnreadable else { return false }
        if source.isSavedChat?() == true { return false }
        switch codexReportCheck {
        case .held(reference)?, .unverified(reference)?: return false
        default: return true
        }
    }

    private var codexHoldCheckIsDue: Bool {
        guard source.codexThreadHold != nil, !codexHoldUnreadable, source.isSavedChat?() != true,
            case .bound(let reference) = resolution,
            codexReportCheck != .held(reference)
        else { return false }
        if needsCodexHoldCheck { return true }
        if let codexHoldCheckFailedAt {
            return now().timeIntervalSince(codexHoldCheckFailedAt) >= timing.sessionRecheck
        }
        return codexReportCheck?.reference != reference
    }

    private func checkCodexHold() async {
        guard let read = source.codexThreadHold, case .bound(let reference) = resolution else { return }
        needsCodexHoldCheck = false
        let recordRevision = sessionRecordRevision
        let hold: CodexThreadHold?
        do {
            hold = try await read()
        } catch {
            guard !Task.isCancelled, recordRevision == sessionRecordRevision, resolution == .bound(reference),
                !(error is CancellationError)
            else { return }
            let failure = error as? TransportError
            if let failure, failure == .cancelled || failure.isLinkFailure {
                codexHoldCheckFailedAt = now()
                return
            }
            if case .hostFeatureUnavailable? = failure { codexHoldUnreadable = true }
            hold = nil
        }
        guard !Task.isCancelled, recordRevision == sessionRecordRevision, resolution == .bound(reference) else {
            return
        }
        codexHoldCheckFailedAt = nil
        let check: CodexReportCheck =
            if let hold, let thread = ConversationReference.canonicalUUID(reference.sessionID) {
                if hold.threads.contains(thread) {
                    .held(reference)
                } else if !hold.threads.isEmpty || hold.launchesOnSharedServer {
                    .foreign(reference, onSharedServer: hold.threads.isEmpty)
                } else {
                    .unverified(reference)
                }
            } else {
                .unverified(reference)
            }
        guard check != codexReportCheck else { return }
        codexReportCheck = check
        followReference()
    }

    private func sameIdentity(_ lhs: Agent, _ rhs: Agent) -> Bool {
        lhs.terminalID == rhs.terminalID && lhs.workspaceID == rhs.workspaceID
            && lhs.tabID == rhs.tabID && lhs.kind == rhs.kind && lhs.paneID == rhs.paneID
    }

    /// An unreported binding does not prove that this Agent changed its
    /// conversation. Keep its last document readable, but stop remote reads
    /// until the Host supplies an explicit binding again. A report of a
    /// stale conversation counts as none (`resolveReported`).
    private var isAwaitingSession: Bool {
        resolution == .noSession && followed != nil
    }

    /// What herdr's report means here: a report of the conversation the
    /// program left for its home screen reads as none.
    private func resolveReported(_ session: AgentSessionInfo?) -> ConversationReference.Resolution {
        if session != nil { hasReportedSession = true }
        let resolved = reportedResolution(session)
        if let switchHold {
            if resolved == switchHold.left { return .bound(switchHold.target) }
            self.switchHold = nil
        }
        if let staleSession, resolved == .bound(staleSession) { return .noSession }
        return resolved
    }

    private func reportedResolution(_ session: AgentSessionInfo?) -> ConversationReference.Resolution {
        guard !hasReportedSession, source.sessionEvidence == nil else { return ConversationReference.resolve(session) }
        return Self.resolve(session, seeded: source.sessionSeed()?.session, program: program)
    }

    private func activeSessionSeed(for reference: ConversationReference) -> AgentSessionSeed? {
        guard source.sessionEvidence == nil,
            let seed = source.sessionSeed(),
            case .bound(let seeded) = ConversationReference.resolve(seed.session),
            seeded.program == program,
            reference.namesSameSession(as: seeded)
        else { return nil }
        return seed
    }

    private static func resolve(
        _ session: AgentSessionInfo?, seeded: AgentSessionInfo?, program: ChatProgram
    ) -> ConversationReference.Resolution {
        guard session == nil, case .bound(let launched) = ConversationReference.resolve(seeded),
            launched.program == program
        else { return ConversationReference.resolve(session) }
        return .bound(launched)
    }

    package func followSwitch(
        to candidate: ChatSessionCandidate, in list: ChatSwitchList, keepingTo pin: TerminalCorePin? = nil
    ) async {
        let target = ConversationReference(program: program, sessionID: candidate.conversationID)
        pendingSwitchTarget = candidate.sessionID
        switchListing = .notAsked
        switchConfirmTask?.cancel()
        switchConfirmTask = Task { [weak self] in
            try? await Task.sleep(for: ChatSwitchFollow.confirmWithin)
            guard !Task.isCancelled, let self, self.pendingSwitchTarget == candidate.sessionID else { return }
            self.pendingSwitchTarget = nil
            guard self.currentConversationID?.caseInsensitiveCompare(candidate.sessionID) != .orderedSame else { return }
            self.releaseUnconfirmedHold(on: target)
        }
        guard source.sessionEvidence != nil else {
            let reported = reportedResolution(agent.agentSession)
            switchHold = reported == .bound(target) ? nil : ChatSwitchHold(left: reported, target: target)
            if switchHold != nil { rememberSwitch(to: target) }
            needsCodexHoldCheck = true
            adopt(resolveReported(agent.agentSession))
            needsAgentRefresh = true
            requestUserVisibleRead()
            wake()
            return
        }
        if program != .claude, let picks = source.picks, let process = list.process {
            try? await picks.confirm(candidate, process, pin)
        }
        requestUserVisibleRead()
        sessionEvidenceMayHaveChanged()
        switchFollowTask?.cancel()
        switchFollowTask = Task { [weak self] in
            for delay in ChatSwitchFollow.followChecks {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled, let self, self.currentConversationID != candidate.sessionID else { return }
                self.sessionEvidenceMayHaveChanged()
            }
        }
    }

    private func releaseUnconfirmedHold(on target: ConversationReference) {
        guard switchHold?.target == target else { return }
        switchHold = nil
        source.forgetSwitch?()
        needsCodexHoldCheck = true
        adopt(resolveReported(agent.agentSession))
        needsAgentRefresh = true
        wake()
    }

    package func resumedSessionMayHaveChanged() {
        guard source.sessionEvidence == nil, !hasReportedSession, !hasEnded else { return }
        needsCodexHoldCheck = true
        adopt(resolveReported(agent.agentSession))
        needsAgentRefresh = true
        wake()
    }

    package func restoreSwitchHold(_ hold: ChatSwitchHold) {
        guard source.sessionEvidence == nil, switchHold == nil, pendingSwitchTarget == nil, !hasEnded else { return }
        switchHold = hold
        needsCodexHoldCheck = true
        adopt(resolveReported(agent.agentSession))
        needsAgentRefresh = true
        wake()
    }

    private func rememberSwitch(to target: ConversationReference) {
        guard let remember = source.rememberSwitch else { return }
        switch ConversationReference.resolve(agent.agentSession) {
        case .noSession: remember(nil, target.sessionID)
        case .bound(let reference) where reference.program == program: remember(reference.sessionID, target.sessionID)
        default: break
        }
    }

    private func forgetSwitch() {
        switchHold = nil
        pendingSwitchTarget = nil
        switchFollowTask?.cancel()
        switchFollowTask = nil
        switchConfirmTask?.cancel()
        switchConfirmTask = nil
    }

    /// Why Chat shows no conversation while it awaits a session from herdr:
    /// none reported, or only the one the program left for its home screen.
    private var awaitingReason: ChatUnavailableReason {
        evidenceReason ?? (staleSession == nil ? .noSession(program) : .startScreen(program))
    }

    private var awaitsEvidence: Bool {
        source.sessionEvidence != nil
            && (evidenceReason == nil || hasRunSinceEvidence && Self.awaitsFirstPrompt(evidenceReason))
    }

    private var awaitingPhase: ChatConversationSnapshot.Phase {
        awaitsEvidence ? .locating : .unavailable(awaitingReason)
    }

    private var showsAwaitingPhase: Bool {
        switch conversation.phase {
        case .locating:
            source.sessionEvidence != nil
        case .unavailable(.noSession), .unavailable(.startScreen), .unavailable(.cannotTellSession),
            .unavailable(.multipleSessions), .unavailable(.noConversationYet),
            .unavailable(.cannotTellSessionOnWindows), .unavailable(.cannotReadProcessesOnWindows),
            .unavailable(.extensionNotLoaded), .unavailable(.transcriptOff), .unavailable(.codexSharedDaemon),
            .unavailable(.cannotTellSessionOnRex), .unavailable(.droidSessionUnconfirmed):
            true
        default: false
        }
    }

    private func adopt(_ next: ConversationReference.Resolution, replacingAgent: Bool = false) {
        guard next != resolution || replacingAgent else { return }
        if next != .noSession { forgetStaleSession() }
        resolution = next
        noteFollow()
        blocked.update(awaitingSession: next == .noSession)
        if !replacingAgent, isAwaitingSession {
            conversation.phase = awaitingPhase
            conversation.isFromCache = !conversation.transcript.entries.isEmpty
            if conversation.older == .loading { conversation.older = .available }
            olderRequest = nil
            appliedRevision = nil
            refreshBackgroundWork()
            return
        }
        if !replacingAgent, source.sessionEvidence == nil, program == .agy, agyRootSessionID != nil,
            case .bound(let reference) = next, reference.program == .agy
        {
            if showsAwaitingPhase {
                conversation.phase = .locating
                appliedRevision = nil
                nextOpen = nil
                failedOpens = 0
            }
            return
        }
        continuedSession = nil
        followReference(force: replacingAgent)
    }

    private var hasUnresolvedAgySession: Bool {
        guard program == .agy, agyRootSessionID != nil,
            case .bound(let reported) = resolution, reported.program == .agy
        else { return false }
        return !agySessionFamily.contains(reported.sessionID)
    }

    /// Checks whether a newly reported Antigravity CLI session still resolves
    /// to the root conversation already followed, before replacing the engine.
    private func resolvePendingAgySessionIfNeeded() async {
        guard program == .agy, let rootID = agyRootSessionID,
            case .bound(let reported) = resolution, reported.program == .agy,
            !agySessionFamily.contains(reported.sessionID)
        else { return }
        let recordRevision = sessionRecordRevision
        let configRoot = source.sessionEvidence == nil
            ? followed.flatMap(activeSessionSeed(for:))?.transcriptRoot
            : evidenceRoot
        do {
            switch try await AgyTranscriptLocator(files: source.files).locate(
                sessionID: reported.sessionID, configRoot: configRoot)
            {
            case .success(let path) where AgyTranscriptLocator.sessionID(ofTranscript: path) == rootID:
                guard !Task.isCancelled, recordRevision == sessionRecordRevision else { return }
                agySessionFamily.insert(reported.sessionID)
                transcriptReadFailure = nil
                updateReadFailure()
            case .success, .failure(.notWritten), .failure(.notFound):
                guard !Task.isCancelled, recordRevision == sessionRecordRevision else { return }
                continuedSession = nil
                followReference(force: true)
            }
        } catch {
            guard !Task.isCancelled, recordRevision == sessionRecordRevision,
                !(error is CancellationError), error as? TransportError != .cancelled
            else { return }
            transcriptReadFailure =
                error as? TransportError
                ?? .channelFailed(detail: String(describing: type(of: error)))
            updateReadFailure()
        }
    }

    /// Points the engine at the conversation to follow, starting a new one
    /// when it changed.
    private func followReference(force: Bool = false, cachedReference: ConversationReference? = nil) {
        var target = cachedReference
        if case .bound(let reference) = resolution, reference.program == program {
            target = awaitsCodexHold(reference) ? nil : continuedSession ?? reference
        }
        guard target != followed || force else {
            if target == nil {
                showUnavailable()
            } else if showsAwaitingPhase {
                // Resume the same timeline rather than changing its identity
                // or clearing the entries while the Host is being read.
                conversation.phase = .locating
                appliedRevision = nil
                nextOpen = nil
                failedOpens = 0
            }
            return
        }
        if let engine { Task { await engine.save(force: true) } }
        let previousFollowed = followed
        let previousPhase = conversation.phase
        let previousConversation = conversation
        let sameSession = target.map { previousFollowed?.namesSameSession(as: $0) == true } == true
        let continues = target != nil && target == linkedContinuation
        let unfollowedGeneration =
            (previousFollowed == nil || continues || (sameSession && !hasReadLive)) ? conversationGeneration : nil
        followed = target
        if !sameSession {
            cancelSideQuestionOverlayDismissals()
            if sideChat != ChatSideChat() { sideChat = ChatSideChat() }
        }
        let seed = target.flatMap(activeSessionSeed(for:))
        let startsAwaitingFirstMessage =
            seed?.isNewLaunch == true
            && !hasReadLive
            && (previousFollowed == nil
                || (sameSession && previousPhase == .unavailable(.awaitingFirstMessage(program))))
        blocked.displayedInputSessionChanged()
        memberApprovals.reset()
        droidTaskStops.removeAll()
        agyRootSessionID = nil
        agySessionFamily = []
        pickGuardSends = []
        pickGuardTurnEnd = nil
        transcriptReadFailure = nil
        conversationGeneration += 1
        cancelShellCommandPolls()
        if !shellCommands.isEmpty {
            shellCommands = ChatShellCommandHistory()
        }
        noteFollow()
        sessionConcern = nil
        lastReadStartedAt = nil
        readToEndStartedAt = nil
        cancelPostOpenSecondary()
        dropEarlyOpen()
        postOpenSaveTask = nil
        engine = target.map { makeEngine($0, seed: seed, startsAwaitingFirstMessage: startsAwaitingFirstMessage) }
        restored = startsAwaitingFirstMessage
        if startsAwaitingFirstMessage, isReadingSavedCopy { isReadingSavedCopy = false }
        appliedRevision = nil
        claimedImageRevision = 0
        withdrawnSends = []
        withdrawnEntries = []
        withdrawnRevision = 0
        olderRequest = nil
        sendReadBackStart = nil
        latestPromptSearchStart = nil
        pollsBeforeNextOlderPage = false
        needsRelocate = false
        nextOpen = nil
        failedOpens = 0
        timeoutRetry = nil
        cancelOutputReads()
        outputs = ChatToolOutputs()
        waitingOutputs = []
        workflowProgress = [:]
        claudeWorkflowEvidence = [:]
        claudeCommandEvidence = [:]
        claudeTeammateEvidence = [:]
        agyFileEvidence = [:]
        agyScreenEvidence = [:]
        resetSwarm()
        rawAgySideQuestions = nil
        agySideQuestions = nil
        sideQuestionsHoldActivePace = false
        artifactRefreshTask?.cancel()
        artifactRefreshTask = nil
        artifactSideScan = ChatArtifactSideScanResult()
        if !artifacts.isEmpty || artifacts.isIncomplete || artifacts.directoryFailure != nil || artifacts.isScanningEarlier {
            artifacts = ChatArtifactSnapshot()
        }
        needsAgyScreenCheck = true
        lastAgyScreenCheck = nil
        backgroundWork = ChatBackgroundWork()
        retiredStripWork.removeAll()
        retiredStripStepsOffset = nil
        if isBackgroundWorkRunningForTurns { isBackgroundWorkRunningForTurns = false }
        hasReadLive = false
        notifyRunningBackgroundWorkIfNeeded()
        if target == nil {
            showUnavailable()
        } else {
            conversation = ChatConversationSnapshot(
                phase: startsAwaitingFirstMessage ? .unavailable(.awaitingFirstMessage(program)) : .locating)
            if continues { keepRows(of: previousConversation) }
            if let unfollowedGeneration { adoptSends(of: unfollowedGeneration) }
            if isAwaitingSession { conversation.phase = awaitingPhase }
            updateReadFailure()
        }
    }

    private var linkedContinuation: ConversationReference? {
        conversation.transcript.links.continuedInSessionID
            .flatMap(program.sessionNaming.sessionID)
            .map { ConversationReference(program: program, sessionID: $0) }
    }

    private func keepRows(of previous: ChatConversationSnapshot) {
        var transcript = previous.transcript
        transcript.entries = transcript.recordedEntries
        transcript.unrecordedEntryIDs = []
        transcript.recordedPrompts = []
        transcript.pendingRequests = []
        transcript.openTurnBackgroundCommands = []
        transcript.links = ChatTranscriptLinks()
        guard !transcript.entries.isEmpty else { return }
        conversation.transcript = transcript
        conversation.isFromCache = true
        conversation.older = previous.older == .loading ? .available : previous.older
    }

    private func adoptSends(of generation: Int) {
        let date = now()
        for index in sends.indices where sends[index].generation == generation {
            sends[index].generation = conversationGeneration
            sends[index].layout = conversation.layoutGeneration
            sends[index].floor = 0
            if sends[index].deliveredAt != nil { sends[index].deliveredAt = date }
        }
    }

    private func showUnavailable() {
        var next = ChatConversationSnapshot()
        // Before its first check a core Agent still may bind, with no herdr to
        // wait for: it stays looking.
        if !awaitsEvidence, let reason = unavailableReason {
            next.phase = .unavailable(reason)
        }
        next.readFailure = agentRefreshFailure
        if conversation != next { conversation = next }
    }

    private var unavailableReason: ChatUnavailableReason? {
        switch resolution {
        case .noSession: evidenceReason ?? .noSession(program)
        case .unidentified: .unidentifiedSession(program)
        case .bound(let reference) where awaitsCodexHold(reference): foreignCodexReason(reference)
        case .unsupported, .bound: .unsupportedSession
        }
    }

    private func foreignCodexReason(_ reference: ConversationReference) -> ChatUnavailableReason? {
        guard case .foreign(reference, let onSharedServer)? = codexReportCheck else { return nil }
        return onSharedServer ? .codexSharedDaemon : .codexReportedElsewhere
    }

    private func reportBoundProcessSession(sessionID: String) {
        guard let onBound = source.onProcessSessionBound else { return }
        let resolvedID = followed?.sessionID ?? sessionID
        let naming = program.sessionNaming
        let kind: AgentSessionRefKind =
            naming.acceptsTranscriptPath && resolvedID.hasPrefix("/") ? .path : .id
        let info = AgentSessionInfo(
            agent: naming.agent, kind: kind, source: naming.source, value: resolvedID)
        guard case .bound(let reference) = ConversationReference.resolve(info),
            reference.program == program
        else { return }
        onBound(info, transcriptCacheScope)
    }

    private var transcriptCacheScope: String? {
        guard program == .devin, let evidenceRoot else { return source.coreScope }
        let base = source.coreScope.map { scope in
            scope.range(of: "/devin-store:").map { String(scope[..<$0.lowerBound]) } ?? scope
        } ?? ""
        return base + "/devin-store:" + evidenceRoot
    }

    private func makeEngine(
        _ reference: ConversationReference,
        seed: AgentSessionSeed? = nil,
        startsAwaitingFirstMessage: Bool = false
    ) -> ChatConversationEngine {
        var agyLimits = AgyBackgroundWorkFollower.Limits()
        agyLimits.subagentIdleSettle = timing.agySubagentIdleSettle
        let resolvedSeed = seed ?? activeSessionSeed(for: reference)
        let root = source.sessionEvidence == nil
            ? source.movedTranscriptRoot?(reference) ?? resolvedSeed?.transcriptRoot : evidenceRoot
        engineTranscriptRoot = root
        return ChatConversationEngine(
            reference: reference,
            cacheKey: ChatCacheKey(
                hostID: source.hostID, socketLocation: source.socketLocation, reference: reference,
                coreScope: transcriptCacheScope),
            files: source.files, cache: source.cache, adapter: source.adapter,
            agyBackgroundWorkLimits: agyLimits,
            transcriptRoot: root,
            sessionMayPrecedeItsStore: source.sessionEvidence != nil || resolvedSeed?.isNewLaunch == true,
            startsAwaitingFirstMessage: startsAwaitingFirstMessage, now: now)
    }

    // MARK: Candidates

    /// Whether Chat can list candidates: a check on a core found nothing exact. A
    /// Codex on its shared daemon reads as another reason and gets no list, and
    /// Herdr TUI has no picks to make (ADR 0034).
    package var offersCandidates: Bool {
        guard acceptsPicks else { return false }
        guard case .unavailable(let reason) = conversation.phase else { return false }
        return reason.leavesItToAPick
    }

    /// Whether this Chat's Host keeps a pick at all, which only a core does.
    package var acceptsPicks: Bool { source.picks != nil }

    /// Lists candidates, on the user's request. Nothing about the Chat changes until
    /// the user confirms one.
    package func listCandidates(keepingTo pin: TerminalCorePin? = nil) async {
        guard let picks = source.picks, offersCandidates else { return }
        candidates = .loading
        pickConfirmation = .none
        previewedCandidates = []
        do {
            switch try await picks.list(pin) {
            case .listed(let list):
                candidates = .listed(list)
            case .sharedDaemon:
                candidates = .unavailable(ChatUnavailableReason.codexSharedDaemon.explanation)
            case .noProcess:
                candidates = .unavailable(
                    String(localized: "Heeler can't read this Agent's process, and a choice needs it. Check that the program still runs in its terminal. On a Mac, a program started through a script that Apple's /bin/sh or /bin/zsh keeps running can't be read, so start it directly instead."))
            }
        } catch {
            candidates = .unavailable(Self.message(for: error))
        }
    }

    /// Reads a candidate's conversation, for the user to read before choosing it.
    /// It touches nothing Chat follows, and its read is kept nowhere.
    package func previewCandidate(_ candidate: ChatSessionCandidate) async -> ChatCandidatePreview {
        guard case .listed(let list) = candidates else { return .unreadable(String(localized: "This list is out of date.")) }
        let preview = await readPreview(of: candidate, transcriptRoot: list.transcriptRoot, directories: list.directories)
        if case .conversation = preview { previewedCandidates.insert(candidate.id) }
        return preview
    }

    private func readPreview(
        of candidate: ChatSessionCandidate, transcriptRoot: String?, directories: [String]
    ) async -> ChatCandidatePreview {
        let reference = ConversationReference(program: program, sessionID: candidate.conversationID)
        return await ChatCandidatePreview.read(
            reference,
            cacheKey: ChatCacheKey(
                hostID: source.hostID, socketLocation: source.socketLocation, reference: reference,
                coreScope: transcriptCacheScope),
            files: source.files, adapter: source.adapter, transcriptRoot: transcriptRoot,
            directories: directories, context: projectionContext, now: now)
    }

    package var offersConversationSwitch: Bool {
        ResumableProgram(program).switchesInPlace
    }

    package var currentConversationID: String? {
        guard let followed, resolution != .noSession else { return nil }
        return agyRootSessionID ?? followed.draftSessionID
    }

    package func listSwitchCandidates(keepingTo pin: TerminalCorePin? = nil) async {
        guard offersConversationSwitch else { return }
        switchListing = .loading
        do {
            switchListing = try await readSwitchListing(keepingTo: pin)
        } catch {
            switchListing = .unavailable(Self.message(for: error))
        }
    }

    private func readSwitchListing(keepingTo pin: TerminalCorePin?) async throws -> ChatSwitchListing {
        let binder = HerdrCoreSessionBinder(
            program: program, processes: { _ in [:] }, foregroundDroid: nil, files: source.files,
            clearLabels: { _ in }, now: now)
        guard let picks = source.picks, !program.pinsComposerToSession else {
            let root = try await switchTranscriptRoot()
            let directories = directories
            let recent = try await binder.recentSwitchCandidates(root: root, directories: directories)
            return .listed(
                ChatSwitchList(
                    transcriptRoot: program == .droid ? nil : root, directories: directories,
                    conversations: ChatSwitchList.newestFirst(recent), process: nil))
        }
        switch try await picks.list(pin) {
        case .listed(let process):
            let kept = process.candidates.filter { !$0.origins.isSubset(of: [.programStatus]) }
            let recent =
                program == .agy
                ? try await binder.recentSwitchCandidates(root: process.transcriptRoot, directories: process.directories)
                : []
            return .listed(
                ChatSwitchList(
                    transcriptRoot: process.transcriptRoot, directories: process.directories,
                    conversations: ChatSwitchList.newestFirst(kept + recent), process: process))
        case .sharedDaemon:
            return .unavailable(ChatUnavailableReason.codexSharedDaemon.explanation)
        case .noProcess:
            return .unavailable(
                String(localized: "Heeler can't read this Agent's process, so it can't list the conversations it could switch to. Check that the program still runs in its terminal."))
        }
    }

    private func switchTranscriptRoot() async throws -> String? {
        if source.sessionEvidence != nil, let evidenceRoot { return evidenceRoot }
        if let seededRoot = followed.flatMap(activeSessionSeed(for:))?.transcriptRoot {
            return seededRoot
        }
        if case .following(let path) = conversation.phase,
            let root = ChatSwitchList.transcriptRoot(ofTranscript: path, program: program)
        {
            return root
        }
        let home = try await source.files.home()
        switch program {
        case .claude: return RemoteFilePath.join(home, ".claude")
        case .codex: return RemoteFilePath.join(home, ".codex")
        case .agy: return RemoteFilePath.join(home, AgyTranscriptLocator.defaultRoot)
        case .pi: return RemoteFilePath.join(home, ".pi", "agent", "sessions")
        case .omp: return RemoteFilePath.join(home, ".omp", "agent", "sessions")
        case .grok: return RemoteFilePath.join(home, ".grok")
        case .devin: return RemoteFilePath.join(home, DevinSession.defaultRoot)
        case .opencode, .droid, .amp: return nil
        }
    }

    package func switchTitle(of candidate: ChatSessionCandidate, in list: ChatSwitchList) async -> String? {
        if let title = candidate.title, !title.isEmpty { return title }
        if program == .agy, let root = list.transcriptRoot,
            case .titled(_, _, let title)? = try? await AgyAnnotationTitle.readAnnotation(
                in: root, rootID: candidate.sessionID, files: source.files)
        {
            return title
        }
        if program == .pi || program == .omp, let file = candidate.file,
            let head = try? await source.files.read(
                RemoteFileRange(path: file, offset: 0, maxBytes: HostConversationReader.piHeadBytes)),
            let title = PiSessionHead(inHead: head.data)?.title
        {
            return title
        }
        let reference = ConversationReference(program: program, sessionID: candidate.conversationID)
        return await ChatSwitchList.readTitle(
            reference,
            cacheKey: ChatCacheKey(
                hostID: source.hostID, socketLocation: source.socketLocation, reference: reference,
                coreScope: transcriptCacheScope),
            files: source.files, adapter: source.adapter, transcriptRoot: list.transcriptRoot,
            directories: list.directories, context: projectionContext, now: now)
    }

    package func previewSwitchCandidate(_ candidate: ChatSessionCandidate, in list: ChatSwitchList) async -> ChatCandidatePreview {
        await readPreview(of: candidate, transcriptRoot: list.transcriptRoot, directories: list.directories)
    }

    package func forgetSwitchListing() {
        switchListing = .notAsked
    }

    /// Stores the user's choice as the Terminal's label, which the next check adopts
    /// on this device and any other. Only a candidate the user has read can go, and
    /// a write that gets no answer goes once: asking again takes a fresh list.
    package func confirmCandidate(_ candidate: ChatSessionCandidate, keepingTo pin: TerminalCorePin? = nil) async {
        guard let picks = source.picks, case .listed(let list) = candidates, list.candidates.contains(candidate),
            previewedCandidates.contains(candidate.id), pickConfirmation != .saving,
            pickConfirmation != .outcomeUnknown
        else { return }
        pickConfirmation = .saving
        do {
            try await picks.confirm(candidate, list, pin)
            pickConfirmation = .confirmed
            candidates = .notAsked
            requestUserVisibleRead()
            sessionEvidenceMayHaveChanged()
        } catch TransportError.coreMutationOutcomeUnknown {
            pickConfirmation = .outcomeUnknown
            // If it landed, the core's labels event brings it to the next check.
            requestUserVisibleRead()
            sessionEvidenceMayHaveChanged()
        } catch {
            pickConfirmation = .failed(Self.message(for: error))
        }
    }

    private static func message(for error: any Error) -> String {
        if let refusal = error as? HerdrAPIError { return refusal.message }
        if let failure = error as? TransportError { return failure.presentation.message }
        if let failure = error as? ChatSourceUnavailable { return failure.reason.explanation }
        return String(localized: "Heeler couldn't reach this Host. Try again.")
    }

    private func forgetPick() {
        followsPick = false
        pickGuardSends = []
        pickGuardTurnEnd = nil
    }

    /// A withdrawn pick or an unavailable read-only Amp plugin no longer identifies
    /// the displayed thread. Release its reader and show the current explanation.
    private func leaveUnconfirmedConversation() {
        resolution = .noSession
        noteFollow()
        continuedSession = nil
        followReference()
    }

    private struct Follow: Equatable {
        let generation: Int
        let follows: Bool
    }

    @discardableResult
    package func recordSentShellCommand(_ command: String, isQueued: Bool = false) -> UUID {
        let anchor = conversation.transcript.entries.last?.id
        var updated = shellCommands
        let id = updated.appendSent(command: command, anchor: anchor, isQueued: isQueued)
        shellCommands = updated
        return id
    }

    package func updateShellCommands(from screen: ANSIScreen) {
        guard program == .agy else { return }
        let trailing = AgyScreen(screen).trailingShellCommands
        guard !trailing.isEmpty else { return }
        let anchor = conversation.transcript.entries.last?.id
        var updated = shellCommands
        if updated.merge(trailing: trailing, anchor: anchor) {
            shellCommands = updated
        }
    }

    package func pollShellCommandOutput(
        id: UUID,
        baselineCount: Int,
        readScreen: @escaping @MainActor () async throws -> ANSIScreen,
        activity: @escaping @MainActor () -> ChatAgentActivity
    ) {
        guard program == .agy else { return }
        shellCommandPollTasks[id]?.cancel()
        let generation = conversationGeneration
        let delays: [Duration] = [
            .milliseconds(150),
            .milliseconds(250),
            .milliseconds(400),
            .milliseconds(600),
            .milliseconds(800),
            .milliseconds(1_000),
            .milliseconds(1_000),
            .milliseconds(1_500),
            .milliseconds(1_500),
            .milliseconds(2_000),
            .milliseconds(2_000),
            .milliseconds(2_000),
            .milliseconds(2_000),
        ]
        shellCommandPollTasks[id] = Task { @MainActor [weak self] in
            defer {
                if let self, !Task.isCancelled {
                    self.shellCommandPollTasks[id] = nil
                }
            }
            while self?.shellCommands.isQueued(id) == true {
                let now = activity()
                guard now == .working || now == .blocked else { break }
                do {
                    try await Task.sleep(for: Self.queuedShellCommandPollInterval)
                } catch {
                    return
                }
                guard let self, !Task.isCancelled, self.conversationGeneration == generation else { return }
            }
            for delay in delays {
                do {
                    try await Task.sleep(for: delay)
                } catch {
                    return
                }
                guard let self, !Task.isCancelled, self.conversationGeneration == generation else { return }
                guard let screen = try? await readScreen() else { continue }
                guard !Task.isCancelled, self.conversationGeneration == generation else { return }
                let trailing = AgyScreen(screen).trailingShellCommands
                var updated = self.shellCommands
                let outcome = updated.updateSent(
                    id: id, from: trailing, baselineCount: baselineCount,
                    anchor: self.conversation.transcript.entries.last?.id)
                if outcome.changed {
                    self.shellCommands = updated
                }
                if outcome.finished {
                    return
                }
            }
            guard let self, !Task.isCancelled, self.conversationGeneration == generation else { return }
            var updated = self.shellCommands
            if updated.finishRunning(id: id) {
                self.shellCommands = updated
            }
        }
    }

    private static let queuedShellCommandPollInterval: Duration = .seconds(1)

    private func cancelShellCommandPolls() {
        for task in shellCommandPollTasks.values {
            task.cancel()
        }
        shellCommandPollTasks = [:]
    }

    private func noteFollow() {
        let follow = Follow(generation: conversationGeneration, follows: followed != nil && resolution != .noSession)
        guard follow != lastFollow else { return }
        lastFollow = follow
        followGeneration += 1
    }

    /// A `/` command is the program's to answer, and many never reach a Transcript,
    /// so it says nothing about which conversation took it.
    private static func isCommand(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("/")
    }

    private func notePickGuardActivity(from previous: ChatAgentActivity, to next: ChatAgentActivity) {
        switch next {
        case .working, .blocked:
            pickGuardTurnEnd = nil
        case .idle:
            if previous == .working || previous == .blocked, !pickGuardSends.isEmpty { pickGuardTurnEnd = now() }
        case .unknown:
            break
        }
    }

    /// The send guard: once the Agent's turn has ended and a read has started since,
    /// a message Chat sent that the bound Transcript still does not hold says the
    /// pick is wrong, and Chat stops showing it. A message the program put back or
    /// refused went nowhere, and one left in the input box or with no answer may not
    /// have gone at all, so those prove nothing, unless the program's own log says
    /// another session took it (ADR 0034). The read has to prove it too: one stopped
    /// by its budget has not reached the message, and a source reopened at a tail short
    /// of its start since the send may have left it before the window.
    private func judgePickGuard() {
        guard followsPick, let turnEnd = pickGuardTurnEnd, !pickGuardSends.isEmpty,
            let read = readToEndStartedAt, read >= turnEnd.addingTimeInterval(timing.pickGuardSettle)
        else { return }
        var missing = false
        for send in sends where pickGuardSends.contains(send.id) {
            guard let delivered = send.deliveredAt, delivered <= turnEnd else { continue }
            pickGuardSends.remove(send.id)
            switch sendStatuses[send.id] {
            case .misdirected?: missing = true
            case .awaiting?, .overdue?:
                let isInReadWindow =
                    conversation.readsFromStart
                    || (send.layout == conversation.layoutGeneration && !isAboveWindow(send))
                missing = missing || (!send.mayNotHaveGone && isInReadWindow)
            default: break
            }
        }
        pickGuardTurnEnd = nil
        guard missing else { return }
        // A check on its way read the label as it was.
        sessionRecordRevision += 1
        source.picks?.drop()
        adoptEvidence(.unavailable(source.picks?.cannotTell() ?? .cannotTellSession(program)))
    }

    // MARK: Start screen

    /// The start-screen watch (ADR 0025), on Herdr TUI, for a program that leaves
    /// its conversation without herdr reporting it
    /// (`ChatProgram.leavesSessionWithoutReport`): after OpenCode's `/new`
    /// herdr keeps reporting the conversation OpenCode left for its home
    /// screen. Each record read while Chat shows the idle Agent reads the
    /// screen once, unless the terminal title is the followed
    /// conversation's own, and the home screen marks the conversation
    /// stale: reports of it read as none, and Chat shows no conversation.
    /// The mark clears when herdr reports another conversation (`adopt`),
    /// when the screen shows a conversation under the stale one's title,
    /// unless that is the title the home screen has too, and when it shows
    /// one on the first read after Retry.
    private func checkStartScreen(_ fresh: Agent) async {
        let retried = screenCheckRequested
        screenCheckRequested = false
        guard program.leavesSessionWithoutReport, isVisible, ChatAgentActivity(fresh.status) == .idle else {
            return
        }
        let title = fresh.terminalTitleStripped
        let recordRevision = sessionRecordRevision
        if let staleSession {
            let showsStaleTitle = staleTitle != OpenCodeTerminalTitle.untitled && title == staleTitle
            guard showsStaleTitle || retried else { return }
            let route = await screenRoute()
            guard !Task.isCancelled, recordRevision == sessionRecordRevision, self.staleSession == staleSession,
                route == .session
            else { return }
            clearStaleSession(reporting: fresh.agentSession)
            return
        }
        guard case .bound(let reference) = resolution, reference == followed else { return }
        let sessionTitle = conversation.transcript.title
        guard OpenCodeTerminalTitle.verdict(terminalTitle: title, sessionTitle: sessionTitle) != .matches else {
            return
        }
        let route = await screenRoute()
        guard !Task.isCancelled, recordRevision == sessionRecordRevision, resolution == .bound(reference),
            followed == reference, route == .home
        else { return }
        staleSession = reference
        staleTitle = OpenCodeTerminalTitle.expected(sessionTitle: sessionTitle)
        adopt(.noSession)
    }

    /// The route the Agent's screen shows, or nil when it can't be read.
    private func screenRoute() async -> OpenCodeScreen.Route? {
        guard let screen = try? await source.screen.readScreen() else { return nil }
        return OpenCodeScreenReader.read(screen).route
    }

    /// Drops the stale mark and adopts what herdr reports now. A report of
    /// the same conversation resumes its kept timeline (`followReference`).
    private func clearStaleSession(reporting session: AgentSessionInfo?) {
        forgetStaleSession()
        let next = resolveReported(session)
        guard next != resolution else {
            // herdr reports none: Chat waits for one, as for any program.
            if isAwaitingSession { conversation.phase = awaitingPhase }
            return
        }
        adopt(next)
    }

    private func forgetStaleSession() {
        staleSession = nil
        staleTitle = nil
    }

    /// The check before each send, for a program that can leave its
    /// conversation without herdr reporting it
    /// (`ChatProgram.confirmsSessionBeforeSend`), and on herdr-core for any
    /// program (`confirmBindingBeforeSend`): reads the Agent's record
    /// once and adopts it, so Chat follows a session herdr newly reports,
    /// then compares the terminal title with the conversation's. Returns
    /// why the message would land outside the conversation Chat shows, or
    /// nil to go on.
    package func confirmSessionBeforeSend(prefetchedDroidTarget: DroidDialogTarget? = nil) async -> String? {
        postOpenParallelRefreshTask?.cancel()
        postOpenParallelRefreshTask = nil
        if let sessionEvidence = source.sessionEvidence {
            return await confirmBindingBeforeSend(
                sessionEvidence,
                prefetchedDroidTarget: prefetchedDroidTarget ?? ChatPreflightSnapshot.current?.droidTarget)
        }
        guard program.confirmsSessionBeforeSend else { return nil }
        let shown = followed
        let recordRevision = sessionRecordRevision
        // A newer Console record during the read may have moved Chat too.
        guard let fresh = try? await source.agentInfo(), !Task.isCancelled,
            recordRevision == sessionRecordRevision
        else { return Self.uncheckedSessionReason(program) }
        let before = resolution
        adoptRecord(fresh)
        if resolution != before { wake() }
        let name = program.chatName
        if followed != shown {
            return String(
                localized: "Herdr now reports another \(name) conversation for this Agent. Chat is switching to it; check it, then send again.")
        }
        if program == .droid {
            guard fresh.kind == program.rawValue, let shown,
                  ConversationReference.resolve(fresh.agentSession) == .bound(shown) else {
                return Self.cannotTellSessionReason(program)
            }
            return nil
        }
        if staleSession != nil {
            return String(localized: "\(name) is on its home screen, so this conversation isn't open there. Open it in the terminal first.")
        }
        let verdict = OpenCodeTerminalTitle.verdict(
            terminalTitle: fresh.terminalTitleStripped, sessionTitle: conversation.transcript.title)
        if case .differs(let title) = verdict { return otherConversationReason(title) }
        return nil
    }

    private func otherConversationReason(_ title: String) -> String {
        String(localized: "\(program.chatName)'s terminal shows another conversation (\(title)). Open this one in the terminal, then send again.")
    }

    /// Whether each send first checks the conversation. No server reports a move
    /// on herdr-core, so there a send always asks the Host again (ADR 0034).
    package var confirmsSessionBeforeSend: Bool {
        source.sessionEvidence != nil || program.confirmsSessionBeforeSend
    }

    /// On herdr-core, while Chat shows no conversation and can't tell, the check
    /// before a Send refuses whatever it finds: a binding it newly finds reads as
    /// another conversation, and anything else as one it can't tell. So the Send is
    /// refused before any await, and its message never shows as Sending through the
    /// check's exec. The next step checks again instead, which ends a reason a new
    /// process has outlived. Never while there is no conversation yet, since the
    /// first Send starts it (ADR 0034).
    package func sessionRefusalBeforeCheck() -> String? {
        guard source.sessionEvidence != nil, followed == nil, case .unavailable(let reason) = conversation.phase
        else { return nil }
        switch reason {
        case .cannotTellSession, .multipleSessions, .extensionNotLoaded, .cannotTellSessionOnWindows,
            .cannotReadProcessesOnWindows, .transcriptOff, .codexSharedDaemon, .cannotTellSessionOnRex,
            .droidSessionUnconfirmed:
            sessionEvidenceMayHaveChanged()
            return Self.cannotTellSessionReason(program)
        default:
            return nil
        }
    }

    /// On herdr-core: one more check of what the Host shows about the process,
    /// then, for a program that can leave its conversation with nothing there
    /// saying so, what its terminal's title says.
    private func confirmBindingBeforeSend(
        _ sessionEvidence: @escaping @Sendable () async throws -> ChatSessionEvidence,
        prefetchedDroidTarget: DroidDialogTarget? = nil
    ) async -> String? {
        let shown = followed
        let continuation = linkedContinuation
        let movedUnseen = movedSinceDraft
        let recordRevision = sessionRecordRevision
        let evidence: ChatSessionEvidence
        let target: DroidDialogTarget?
        if program.pinsComposerToSession, let prefetched = prefetchedDroidTarget, let id = prefetched.sessionID {
            evidence = .bound(
                sessionID: id,
                transcriptRoot: prefetched.transcriptFolder,
                directory: prefetched.directory)
            target = prefetched
        } else {
            guard let read = try? await readEvidence(sessionEvidence), !Task.isCancelled,
                recordRevision == sessionRecordRevision
            else { return Self.uncheckedSessionReason(program) }
            (evidence, target) = read
        }
        let before = resolution
        adoptEvidence(evidence, droid: target)
        if resolution != before { wake() }
        let name = program.chatName
        switch evidence {
        // The message starts the conversation, and the check its turn brings
        // binds it (ADR 0034).
        case .unavailable(.noConversationYet) where shown == nil && !program.pinsComposerToSession:
            return nil
        case .unavailable(.noConversationYet):
            return String(
                localized: "\(name) hasn't started a conversation here yet, while Chat still shows an earlier one. Send its first message in the terminal.",
                comment: "Why a Chat send went nowhere: the program's name")
        case .unavailable, .pickUnconfirmed:
            return Self.cannotTellSessionReason(program)
        case .launching:
            return String(
                localized: "\(name) is still starting, so Heeler sent nothing. Send again once it's running.",
                comment: "Why a Chat send went nowhere: the program's name")
        case .bound, .picked:
            break
        }
        let isSameConversation =
            switch (followed, shown) {
            case (let followed?, let shown?): followed.namesSameSession(as: shown) || followed == continuation
            default: followed == shown
            }
        if !isSameConversation {
            movedSinceDraft = false
            return String(localized: "\(name) now shows another conversation. Chat is switching to it; check it, then send again.")
        }
        if movedUnseen, movedSinceDraft {
            movedSinceDraft = false
            return String(localized: "\(name) moved to another conversation, which Chat now shows. Check it, then send again.")
        }
        return program.confirmsSessionBeforeSend ? coreTitleConcern : nil
    }

    /// The Composer's draft changed. Text written since Chat moved is for the
    /// conversation it shows now. Emptying it, as a Send does, says nothing,
    /// and nor does a refused Send putting the same text back.
    package func draftDidChange(to draft: String) {
        composerDraft = draft
        guard !draft.isEmpty, draft != draftAtMove else { return }
        movedSinceDraft = false
    }

    /// No herdr reports OpenCode's moves on a core and its argv keeps the id it
    /// started with, so the check above still binds that conversation and the title
    /// is what is left to tell (ADR 0034). It reads the Console's latest record, which
    /// the core's title events keep, and is stricter than Herdr TUI's about
    /// `OpenCode`, where herdr reports the conversation that title may stand for.
    private var coreTitleConcern: String? {
        let title = agent.terminalTitle.map(TerminalTitleGlyphs.strip)
        let sessionTitle = conversation.transcript.title
        if case .differs(let shown) = OpenCodeTerminalTitle.verdict(terminalTitle: title, sessionTitle: sessionTitle) {
            return otherConversationReason(shown)
        }
        guard title == OpenCodeTerminalTitle.untitled,
            OpenCodeTerminalTitle.expected(sessionTitle: sessionTitle) != OpenCodeTerminalTitle.untitled
        else { return nil }
        return String(localized: "\(program.chatName)'s terminal isn't showing this conversation. Open it in the terminal, then send again.")
    }

    /// Why a send that couldn't be checked sent nothing: the Agent's record
    /// couldn't be read, or there is no Chat to check with.
    package static func uncheckedSessionReason(_ program: ChatProgram) -> String {
        String(localized: "Heeler couldn't check which conversation \(program.chatName) shows, so it sent nothing. Try again.")
    }

    /// Why a send that nothing on the Host could place sent nothing.
    package static func cannotTellSessionReason(_ program: ChatProgram) -> String {
        String(localized: "Heeler can't tell which conversation \(program.chatName) shows, so it sent nothing.")
    }

    // MARK: Snapshots

    package static let followingReadGap: TimeInterval = 15

    package static func isNewOutput(
        previous: ChatEntryID?, latest: ChatEntryID?, sinceLastRead: TimeInterval?
    ) -> Bool {
        guard let previous, let latest, previous != latest, let sinceLastRead else { return false }
        return sinceLastRead <= followingReadGap
    }

    private func apply(_ snapshot: ChatConversationSnapshot, from origin: ChatConversationEngine) {
        var sinceLastRead: TimeInterval?
        if origin === engine {
            let readAt = now()
            sinceLastRead = lastSnapshotReadAt.map { readAt.timeIntervalSince($0) }
            lastSnapshotReadAt = readAt
        }
        // A session switch may have replaced the engine during the read.
        guard origin === engine,
            snapshot.revision != appliedRevision || snapshot.readFailure != transcriptReadFailure,
            !isAwaitingSession || snapshot.isFromCache
        else { return }
        let span = PerfTrace.begin("chat.store.apply")
        defer { PerfTrace.end(span) }
        appliedRevision = snapshot.revision
        transcriptReadFailure = snapshot.readFailure
        var next = snapshot
        if next.phase == .locating, conversation.phase == .locating, conversation.isFromCache,
            next.transcript.entries.isEmpty
        {
            next.transcript = conversation.transcript
            next.isFromCache = true
            next.older = conversation.older
        }
        next.revision &+= claimedImageRevision &+ withdrawnRevision
        next.entriesVersion &+= UInt64(truncatingIfNeeded: claimedImageRevision &+ withdrawnRevision)
        _ = applyClaimedPrompts(to: &next.transcript, layoutGeneration: next.layoutGeneration)
        _ = hideWithdrawnEntries(in: &next.transcript)
        next.readFailure = transcriptReadFailure ?? agentRefreshFailure
        if isAwaitingSession { next.phase = awaitingPhase }
        if olderRequest != nil, next.older == .available { next.older = .loading }
        if next.entriesVersion != conversation.entriesVersion {
            lastActivity = now()
            PerfTrace.event("chat.append", "entries=\(next.transcript.entries.count) offset=\(next.readOffset)")
        }
        if !conversation.isFromCache, !next.isFromCache,
            Self.isNewOutput(
                previous: conversation.transcript.entries.last?.id, latest: next.transcript.entries.last?.id,
                sinceLastRead: sinceLastRead)
        {
            source.onTranscriptAdvanced?()
        }
        if conversation.isFromCache, !next.isFromCache, artifactSideScan.directoryItems.isEmpty,
            case .following = next.phase, snapshot.readFailure == nil
        {
            let cachedDirectory = conversation.transcript.artifacts.filter { $0.source == .sessionDirectory }
            if !cachedDirectory.isEmpty {
                artifactSideScan.directoryItems = cachedDirectory
            }
        }
        conversation = next
        recomputeArtifacts()
        // A prompt the transcript recorded since: the terminal is back in
        // this conversation.
        if let concern = sessionConcern, let latest = next.transcript.latestPromptOffset,
            latest >= concern.promptFloor
        {
            sessionConcern = nil
        }
        let recordEnd: UInt64? =
            if case .following = next.phase, snapshot.readFailure == nil, !next.isFromCache, !next.hasUnreadRecords,
               next.readOffset > 0 { next.readOffset } else { nil }
        blocked.update(transcript: next.transcript, recordEnd: recordEnd)
        if program == .agy, !hasUnresolvedAgySession, case .following(let path) = next.phase,
            let rootID = AgyTranscriptLocator.sessionID(ofTranscript: path)
        {
            agyRootSessionID = rootID
            agySessionFamily.insert(rootID)
            if let followedID = followed?.sessionID { agySessionFamily.insert(followedID) }
            if case .bound(let reported) = resolution, reported.program == .agy {
                agySessionFamily.insert(reported.sessionID)
            }
            if !next.isFromCache {
                source.onAgyConversationBound?(AgyTranscriptLocator.root(ofTranscript: path), rootID)
            }
        }
        if case .following = next.phase {
            source.onConversationFollowed?()
            if !waitingOutputs.isEmpty {
                let waiting = waitingOutputs
                waitingOutputs = []
                for id in waiting {
                    loadOutput(id)
                }
            }
        }
        if let linked = snapshot.continuation, linked != followed?.sessionID {
            continuedSession = ConversationReference(program: program, sessionID: linked)
            followReference()
        }
    }

    private func updateReadFailure() {
        let next = transcriptReadFailure ?? agentRefreshFailure
        guard conversation.readFailure != next else { return }
        conversation.readFailure = next
        refreshBackgroundWork()
    }

    private var isUnavailable: Bool {
        if case .unavailable = conversation.phase { return true }
        return false
    }

    private func refreshBackgroundWork() {
        var isLive = conversation.readFailure == nil && !conversation.isFromCache
        if case .following = conversation.phase {} else { isLive = false }
        if isLive { hasReadLive = true }
        let next =
            hasReadLive
            ? ChatBackgroundWork(
                transcript: conversation.transcript, progress: workflowProgress,
                evidence: mergedBackgroundWorkEvidence(), isLive: isLive, now: now(),
                staleness: timing.backgroundWorkStaleness)
            : ChatBackgroundWork()
        if next != backgroundWork { backgroundWork = next }
        reconcileRetiredStripContent()
        publishSwarm(isLive: isLive && isHostConnected)
        let nextSideQuestions: AgySideQuestionSnapshot?
        if hasReadLive, var raw = rawAgySideQuestions, !raw.items.isEmpty {
            let effectiveLive = isLive && isHostConnected
            if !effectiveLive {
                raw.isLive = false
                for index in raw.items.indices {
                    raw.items[index].status = .idle
                }
            }
            nextSideQuestions = raw
        } else {
            nextSideQuestions = nil
        }
        if nextSideQuestions != agySideQuestions {
            agySideQuestions = nextSideQuestions
        }
        if !(isLive && isHostConnected), sideQuestionsHoldActivePace {
            sideQuestionsHoldActivePace = false
        }
        let nextRunningForTurns = next.rows.contains { $0.isRunning && !$0.isStale }
        if nextRunningForTurns != isBackgroundWorkRunningForTurns {
            isBackgroundWorkRunningForTurns = nextRunningForTurns
        }
        notifyRunningBackgroundWorkIfNeeded()
        refreshTimelineTurns()
        followSwarm()
    }

    @ObservationIgnored private var turnSwarms = ChatTurnSwarmResolver()
    package private(set) var timelineTurnsRevision = 0
    package private(set) var swarmRelays: [ChatSwarmRelay] = []
    @ObservationIgnored private var relayTimeout: Task<Void, Never>?

    package var timelineTurns: [ChatTurn] {
        turnSwarms.marking(conversation.transcript.turns, conversation: conversationGeneration)
    }

    private func refreshTimelineTurns() {
        guard program == .agy else { return }
        let hasChanged = turnSwarms.update(
            conversation.transcript.turns, conversation: conversationGeneration, revision: conversation.revision,
            swarm: swarm)
        refreshSwarmRelays()
        guard hasChanged else { return }
        timelineTurnsRevision &+= 1
        let shown = turnSwarms.shown
        Task { [engine] in await engine?.keepTurnSwarms(shown) }
    }

    private func refreshSwarmRelays() {
        relayTimeout?.cancel()
        relayTimeout = nil
        let prompts = turnSwarms.unpassedPrompts
        let patience = relayPatience(for: prompts)
        var relays: [ChatSwarmRelay] = []
        if patience > 0 {
            relays = prompts.compactMap { id in
                guard case .user(let message)? = conversation.transcript.entries.last(where: { $0.id == id })?.content
                else { return nil }
                return ChatSwarmRelay(prompt: message.text, swarm: swarm)
            }
        }
        if swarmRelays != relays { swarmRelays = relays }
        guard !relays.isEmpty, patience.isFinite else { return }
        relayTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(patience)) } catch { return }
            self?.refreshSwarmRelays()
        }
    }

    private func relayPatience(for prompts: [ChatEntryID]) -> TimeInterval {
        guard let newest = prompts.last else { return 0 }
        switch ChatAgentActivity(agent.status) {
        case .working, .blocked: return .infinity
        case .idle, .unknown: break
        }
        let askedAt = conversation.transcript.turns.last { $0.firstEntryID == newest }?.startedAt
        let sinceAsked = askedAt.map { now().timeIntervalSince($0) } ?? 0
        let sinceStep = lastActivity.map { now().timeIntervalSince($0) } ?? sinceAsked
        return min(Self.quietRelayInterval - sinceStep, Self.longestQuietRelay - sinceAsked)
    }

    private static let quietRelayInterval: TimeInterval = 30
    private static let longestQuietRelay: TimeInterval = 600

    private var isForegroundTurnActiveForStrip: Bool {
        switch agent.status {
        case .working, .blocked:
            true
        case .idle, .done, .error:
            false
        default:
            conversation.transcript.turns.last.map { $0.ending == nil } ?? false
        }
    }

    private func reconcileRetiredStripContent() {
        let finishedKeys = Set(
            backgroundWork.rows.compactMap { row in
                row.isRunning ? nil : RetiredFinishedWorkKey(row.item)
            })
        var nextRetiredWork = retiredStripWork.intersection(finishedKeys)
        let steps = conversation.transcript.steps
        var nextRetiredStepsOffset =
            steps.flatMap { $0.updatedAtOffset == retiredStripStepsOffset ? retiredStripStepsOffset : nil }
        if backgroundWork.isLive, !isForegroundTurnActiveForStrip {
            if !backgroundWork.hasUnfinished {
                nextRetiredWork.formUnion(finishedKeys)
            }
            if let steps,
                !steps.showsInStrip(
                    latestPromptOffset: conversation.transcript.latestPromptOffset,
                    showsFinished: false,
                    hasRunningBackgroundWork: backgroundWork.hasUnfinished)
            {
                nextRetiredStepsOffset = steps.updatedAtOffset
            }
        }
        if nextRetiredWork != retiredStripWork {
            retiredStripWork = nextRetiredWork
        }
        if nextRetiredStepsOffset != retiredStripStepsOffset {
            retiredStripStepsOffset = nextRetiredStepsOffset
        }
    }

    private func artifactHintMarker(for snapshot: ChatConversationSnapshot) -> UInt64 {
        var latest: UInt64 = 0
        for entry in snapshot.transcript.entries {
            switch entry.content {
            case .tool(let tool):
                if tool.kind == .fileWrite || tool.kind == .fileEdit || tool.kind == .image {
                    latest = max(latest, entry.sourceOffset)
                }
            case .plan:
                latest = max(latest, entry.sourceOffset)
            default:
                break
            }
        }
        return latest
    }

    private func recomputeArtifacts() {
        let merged = ChatArtifactMerger.merge(
            transcript: conversation.transcript.artifacts,
            earlier: artifactSideScan.backscannedItems,
            directory: artifactSideScan.directoryItems)
        let missingFrameCount: Int
        if program == .claude, let expected = conversation.transcript.expectedFrameLinkCount, expected > 0 {
            let resolved = Set(
                merged.compactMap { artifact -> String? in
                    if case .webURL(let url, _) = artifact.target {
                        return url.absoluteString
                    }
                    return nil
                }).count
            missingFrameCount = max(0, expected - resolved)
        } else {
            missingFrameCount = 0
        }
        let isIncomplete =
            conversation.older != .reachedStart
            && (missingFrameCount > 0 || artifactSideScan.hitBackscanCap || program == .claude || program == .codex)
        let next = ChatArtifactSnapshot(
            items: merged,
            isIncomplete: isIncomplete,
            missingFrameCount: missingFrameCount,
            isScanningEarlier: artifactSideScan.isScanningEarlier,
            directoryFailure: artifactSideScan.directoryFailure)
        if next != artifacts {
            artifacts = next
        }
    }

    private func mergedBackgroundWorkEvidence() -> [String: ChatBackgroundWorkEvidence] {
        switch program {
        case .claude:
            // A Workflow's run file, a command's output file and a
            // teammate's transcript never share an id.
            return claudeWorkflowEvidence.merging(claudeCommandEvidence) { $0.merging($1) }
                .merging(claudeTeammateEvidence) { $0.merging($1) }
        case .agy:
            var merged = agyFileEvidence
            for (id, screen) in agyScreenEvidence {
                merged[id] = merged[id]?.merging(screen) ?? screen
            }
            return merged
        default:
            return [:]
        }
    }

    private func stampingEndPromptOffsets(
        _ incoming: [String: ChatBackgroundWorkEvidence],
        previous: [String: ChatBackgroundWorkEvidence]
    ) -> [String: ChatBackgroundWorkEvidence] {
        let prompt = conversation.transcript.latestPromptOffset ?? 0
        var stamped: [String: ChatBackgroundWorkEvidence] = [:]
        for (id, var entry) in incoming {
            if entry.endedState != nil {
                if let prior = previous[id], prior.endedState != nil, prior.endedAt == entry.endedAt {
                    entry.endPromptOffset = prior.endPromptOffset ?? prompt
                } else {
                    entry.endPromptOffset = prompt
                }
            }
            stamped[id] = entry
        }
        return stamped
    }

    /// Reads the Antigravity CLI pane's screen when needed to confirm silent
    /// long-running tasks stay alive or to retire tasks/subagents that ended
    /// on the Host without writing a `SYSTEM_MESSAGE` yet.
    private func checkAgyBackgroundWorkScreen(from engine: ChatConversationEngine) async {
        guard program == .agy,
            isHostConnected,
            !agyScreenCheckUnavailable,
            !(isUnseenBackgroundRead && source.screen.readOpensAttach),
            case .following = conversation.phase,
            !conversation.isFromCache,
            conversation.readFailure == nil
        else { return }

        let listedItems = conversation.transcript.listedBackgroundWork
        var runningByID: [String: ChatBackgroundWorkItem] = [:]
        for item in listedItems where item.state == .running {
            runningByID[item.id] = item
        }
        agyScreenEvidence = agyScreenEvidence.filter { runningByID[$0.key] != nil }
        for (id, item) in runningByID {
            if let latestStart = [item.launchedAt, item.lastActivityAt].compactMap(\.self).max(),
                let endedAt = agyScreenEvidence[id]?.endedAt,
                endedAt < latestStart
            {
                agyScreenEvidence[id]?.endedState = nil
                agyScreenEvidence[id]?.endedAt = nil
                agyScreenEvidence[id]?.endPromptOffset = nil
            }
        }

        let mergedBefore = mergedBackgroundWorkEvidence()
        let unresolved = listedItems.filter { item in
            guard item.state == .running,
                item.id.hasPrefix("agy:task:") || item.id.hasPrefix("agy:subagent:")
            else { return false }
            guard mergedBefore[item.id]?.endedState != nil else { return true }
            guard let endedAt = mergedBefore[item.id]?.endedAt,
                let start = [item.launchedAt, item.lastActivityAt].compactMap(\.self).max()
            else { return false }
            return endedAt < start
        }
        guard !unresolved.isEmpty else {
            needsAgyScreenCheck = false
            return
        }

        let date = now()
        let interval = isVisible ? timing.agyBackgroundTaskScreenCheckVisible : timing.agyBackgroundTaskScreenCheckHidden
        let intervalElapsed = lastAgyScreenCheck.map { date.timeIntervalSince($0) >= interval } ?? true
        let isAgentIdle = ChatAgentActivity(agent.status) == .idle || agent.status == .error
        let hasTask = unresolved.contains { $0.id.hasPrefix("agy:task:") }
        let hasAgingTask = unresolved.contains { item in
            guard item.id.hasPrefix("agy:task:") else { return false }
            let lastSeen = [item.launchedAt, item.lastActivityAt, mergedBefore[item.id]?.lastSeenAt]
                .compactMap(\.self).max()
            guard let lastSeen else { return true }
            let limit =
                item.kind == .workflow
                ? timing.backgroundWorkStaleness.workflowQuiet
                : timing.backgroundWorkStaleness.subagentRun
            return date.timeIntervalSince(lastSeen) >= limit / 2
        }
        let hasQuietSubagent = unresolved.contains { item in
            guard item.id.hasPrefix("agy:subagent:") else { return false }
            let lastSeen = [item.launchedAt, item.lastActivityAt, mergedBefore[item.id]?.lastSeenAt]
                .compactMap(\.self).max()
            guard let lastSeen else { return true }
            return date.timeIntervalSince(lastSeen) >= timing.agyBackgroundTaskScreenCheckHidden
        }

        guard
            (needsAgyScreenCheck && (hasTask || hasQuietSubagent) && (isAgentIdle || hasAgingTask))
                || (intervalElapsed && ((isAgentIdle && (hasTask || hasQuietSubagent)) || hasAgingTask))
        else { return }

        let screen: ANSIScreen
        do {
            screen = try await source.screen.readScreen()
        } catch {
            guard !Task.isCancelled else { return }
            if case .hostFeatureUnavailable? = error as? TransportError {
                agyScreenCheckUnavailable = true
                needsAgyScreenCheck = false
            }
            return
        }
        guard !Task.isCancelled, engine === self.engine, !isAwaitingSession else { return }

        let checkDate = now()
        needsAgyScreenCheck = false
        lastAgyScreenCheck = checkDate
        let agy = AgyScreen(screen)
        var freshEvidence = agy.backgroundWorkEvidence(for: unresolved, at: checkDate)
        guard !freshEvidence.isEmpty else { return }

        if freshEvidence.values.contains(where: { $0.endedState != nil }) {
            let repolled = await engine.poll(context: projectionContext)
            if !isVisible, let yieldBeforeBackgroundPublish = source.yieldBeforeBackgroundPublish {
                await yieldBeforeBackgroundPublish()
            }
            guard !Task.isCancelled, engine === self.engine, !isAwaitingSession else { return }
            apply(repolled, from: engine)
            matchSends()
            let stillRunning = conversation.transcript.listedBackgroundWork.filter { $0.state == .running }
            freshEvidence = agy.backgroundWorkEvidence(for: stillRunning, at: checkDate)
        }

        let promptOffset = conversation.transcript.latestPromptOffset ?? 0
        for (id, observed) in freshEvidence {
            var current = agyScreenEvidence[id] ?? ChatBackgroundWorkEvidence()
            if let seenAt = observed.lastSeenAt {
                current.lastSeenAt = [current.lastSeenAt, seenAt].compactMap(\.self).max()
            }
            if let endedState = observed.endedState {
                if current.endedState == nil || current.endedAt != observed.endedAt {
                    current.endPromptOffset = promptOffset
                }
                current.endedState = endedState
                current.endedAt = observed.endedAt
            }
            agyScreenEvidence[id] = current
        }
    }

    private func notifyRunningBackgroundWorkIfNeeded() {
        let current = hasRunningBackgroundWork
        guard current != lastReportedRunningBackgroundWork else { return }
        lastReportedRunningBackgroundWork = current
        source.onRunningBackgroundWorkChanged?(current)
    }

    private var isFailedOlder: Bool {
        if case .failed = conversation.older { return true }
        return false
    }

    private var openIsDue: Bool {
        nextOpen.map { now() >= $0 } ?? true
    }

    /// A message sent into this conversation went overdue: for Claude Code,
    /// which records one as it takes it, a session with no file then saves
    /// none rather than waiting for its first message.
    private var hasLostAMessage: Bool {
        sends.contains { $0.generation == conversationGeneration && sendStatuses[$0.id] == .overdue }
    }

    /// Whether Composer messages still wait to be matched against live
    /// `recordedPrompts`, so `open` reads the live tail body instead of
    /// confirming from cached entries alone.
    private var hasUnsettledSends: Bool {
        sends.contains { send in
            guard send.deliveredAt != nil, !send.isOrphan else { return false }
            let status = sendStatuses[send.id]
            return status != .recorded && status != .abandoned
        }
    }

    private func isAboveWindow(_ send: TrackedSend) -> Bool {
        guard !source.adapter.readsByQuery, !conversation.isReadByQuery, send.generation == conversationGeneration,
            send.layout == conversation.layoutGeneration, let windowStart = conversation.windowStart
        else { return false }
        return send.floor < windowStart
    }

    private func isWithinSendReadBack(_ send: TrackedSend) -> Bool {
        guard isAboveWindow(send), let windowStart = conversation.windowStart else { return false }
        return windowStart - send.floor <= UInt64(source.adapter.limits.sendReadBack)
    }

    private func startSendReadBack() -> Bool {
        guard isVisible, olderRequest == nil, case .following = conversation.phase, conversation.older == .available,
            let windowStart = conversation.windowStart
        else { return false }
        let layout = conversation.layoutGeneration
        if let start = sendReadBackStart, start.layout == layout, start.windowStart <= windowStart { return false }
        let wanted = sends.contains { send in
            guard send.deliveredAt != nil, !send.isOrphan, isWithinSendReadBack(send) else { return false }
            return sendStatuses[send.id] == .awaiting || sendStatuses[send.id] == .overdue
        }
        guard wanted else { return false }
        sendReadBackStart = (layout, windowStart)
        olderRequest = .send
        conversation.older = .loading
        return true
    }

    private func startLatestPromptSearch() {
        guard isVisible, olderRequest == nil, case .following = conversation.phase, conversation.older == .available,
            conversation.seeksLatestPrompt, let windowStart = conversation.windowStart
        else { return }
        let layout = conversation.layoutGeneration
        if let start = latestPromptSearchStart, start.layout == layout, start.windowStart == windowStart { return }
        latestPromptSearchStart = (layout, windowStart)
        olderRequest = .latestPrompt
        conversation.older = .loading
    }

    private func scheduleNextOpen(after snapshot: ChatConversationSnapshot) {
        switch snapshot.phase {
        case .following, .unavailable(.awaitingFirstMessage):
            // A new conversation's file comes with the first message or
            // reply, during a turn that keeps the active pace: look on
            // every pass. For Claude that stats only the Agent's
            // directories, past one search of every project directory
            // each time herdr reports another status.
            nextOpen = nil
            failedOpens = 0
            return
        case .unavailable(.sessionStore(_, let problem)) where !problem.reopensByItself:
            // Nothing on the Host fixes this unprompted: open again on Retry
            // or a status change.
            nextOpen = .distantFuture
            return
        default:
            break
        }
        let delays = timing.locateBackoff
        let delay = delays.isEmpty ? 0 : delays[min(failedOpens, delays.count - 1)]
        failedOpens += 1
        nextOpen = now().addingTimeInterval(delay)
        // Not found may mean the session moved on: ask herdr again first. A
        // check of a process waits for an event, or this would be its timer.
        if source.sessionEvidence == nil { needsAgentRefresh = true }
    }

    private var directories: [String] {
        var directories: [String] = []
        for directory in [evidenceDirectory, agent.foregroundCwd, agent.cwd].compactMap(\.self)
        where !directory.isEmpty && !directories.contains(directory) {
            directories.append(directory)
        }
        return directories
    }

    private var projectionContext: ChatProjectionContext {
        ChatProjectionContext(
            activity: turnActivity, skillNames: skillNames,
            requiresIndependentInputSession: source.requiresIndependentInputSession)
    }

    // MARK: Sent prompts

    /// Matches sends to the prompts the transcript recorded: first in, first
    /// out, one to one, equal keys, and only prompts recorded after the
    /// send. A send that went into an earlier conversation may match
    /// anywhere in the current one, as may one sent before the file was
    /// rewritten; an entry already showing at the send never matches it. A
    /// discarded or misdirected send takes only a prompt no other send
    /// matches, so sending its text again settles the new send; a returned
    /// send the user added to in the box takes a prompt that contains it.
    /// Conservative on purpose: a wrong match would hide a prompt that never
    /// arrived. A discarded, refused or misdirected send that any prompt
    /// recorded after it overtakes, unmatched or matched by a later send, is
    /// abandoned: it is no longer the conversation's latest message. A send
    /// from before it recorded late does not overtake it.
    private func matchSends() {
        let span = PerfTrace.begin("chat.store.match-sends")
        defer { PerfTrace.end(span) }
        let byEntry = source.adapter.echoesByEntry
        let layout = conversation.layoutGeneration
        if claimedGeneration != conversationGeneration || (!byEntry && claimedLayout != layout) {
            claimedGeneration = conversationGeneration
            claimedLayout = layout
            claimedPrompts = [:]
            claimedPromptImages = [:]
            claimedShellCommands = []
        }
        struct Candidate {
            let claim: String
            let offset: UInt64
            let entryID: ChatEntryID?
        }
        func candidate(offset: UInt64, entryID: ChatEntryID?) -> Candidate? {
            guard byEntry else { return Candidate(claim: "@\(offset)", offset: offset, entryID: entryID) }
            return entryID.map { Candidate(claim: $0.rawValue, offset: offset, entryID: $0) }
        }
        let transcript = conversation.transcript
        typealias RecordedPromptCandidate = (
            candidate: Candidate, key: String, text: String,
            rawText: String, imagePaths: [String]?, namedImagePaths: [String],
            hasUnresolvedImagePlaceholders: Bool
        )
        var cachedRecorded: [RecordedPromptCandidate]?
        func recordedPrompts() -> [RecordedPromptCandidate] {
            if let cachedRecorded { return cachedRecorded }
            let built = transcript.recordedPrompts.compactMap { prompt in
                candidate(offset: prompt.offset, entryID: prompt.entryID).map {
                    (
                        candidate: $0, key: source.adapter.echoKey(prompt.text), text: String(Self.squeezed(prompt.text)),
                        rawText: prompt.text, imagePaths: prompt.pastedImagePaths,
                        namedImagePaths: prompt.namedImagePaths,
                        hasUnresolvedImagePlaceholders: prompt.hasUnresolvedImagePlaceholders
                    )
                }
            }
            cachedRecorded = built
            return built
        }
        // Codex records no prompt for `/compact`, only the compaction.
        var cachedCompactions: [Candidate]?
        func compactionCandidates() -> [Candidate] {
            if let cachedCompactions { return cachedCompactions }
            let built = transcript.entries.compactMap { entry -> Candidate? in
                guard case .divider(let divider) = entry.content, divider.kind == .compaction else { return nil }
                return candidate(offset: entry.sourceOffset, entryID: entry.id)
            }
            cachedCompactions = built
            return built
        }
        let date = now()
        // A new Pi or Oh My Pi conversation records nothing until the
        // program writes its file, however long the first reply takes.
        // Claude Code writes it with the message, so its echo times out.
        var isUnwritten = false
        if case .unavailable(.awaitingFirstMessage(let program)) = conversation.phase {
            isUnwritten = program.writesNewConversationWithFirstReply
        }
        var boundWithdrawals: Set<UUID> = []
        for send in withdrawnSends where send.generation == conversationGeneration {
            let floor = send.layout == layout ? send.floor : 0
            let record = recordedPrompts().first { prompt in
                prompt.key == send.key && prompt.candidate.offset >= floor
                    && !(prompt.candidate.entryID.map(send.knownEntries.contains) ?? false)
                    && claimedPrompts[prompt.candidate.claim] == nil
            }
            guard let match = record?.candidate, let entry = match.entryID else { continue }
            claimedPrompts[match.claim] = send.deliveredAt ?? date
            withdrawnEntries.insert(entry)
            boundWithdrawals.insert(send.id)
        }
        withdrawnSends.removeAll { boundWithdrawals.contains($0.id) || $0.generation != conversationGeneration }
        var statuses: [UUID: SendStatus] = [:]
        var becameOverdue = false
        let matchedLast = discardedSends.union(misdirectedSends)
        let ordered = sends.filter { !matchedLast.contains($0.id) } + sends.filter { matchedLast.contains($0.id) }
        for send in ordered {
            if sendStatuses[send.id] == .recorded {
                statuses[send.id] = .recorded
                continue
            }
            guard let deliveredAt = send.deliveredAt else {
                statuses[send.id] = .awaiting
                continue
            }
            if send.isOrphan {
                statuses[send.id] = .abandoned
                continue
            }
            let recorded = recordedPrompts()
            let isSameConversation = send.generation == conversationGeneration
            let floor = isSameConversation && send.layout == layout ? send.floor : 0
            func isAfter(_ candidate: Candidate) -> Bool {
                guard candidate.offset >= floor else { return false }
                guard isSameConversation, let entryID = candidate.entryID else { return true }
                return !send.knownEntries.contains(entryID)
            }
            func isOpen(_ candidate: Candidate) -> Bool {
                isAfter(candidate) && claimedPrompts[candidate.claim] == nil
            }
            // A prompt that a send from before this one took is that send's
            // late record, not a message after this one.
            var isOvertaken: Bool {
                recorded.contains { prompt in
                    isAfter(prompt.candidate) && claimedPrompts[prompt.candidate.claim].map { $0 > deliveredAt } ?? true
                }
            }
            var matchedImagePaths: [String] = []
            var match = recorded.first { $0.key == send.key && isOpen($0.candidate) }?.candidate
            // A compaction recorded after a prompt recorded since the send
            // is a later `/compact`'s, however long this one stays in the
            // Composer.
            if match == nil, send.key == "/compact" {
                let compactions = compactionCandidates()
                match = compactions.first { compaction in
                    isOpen(compaction)
                        && !recorded.contains { isAfter($0.candidate) && $0.candidate.offset < compaction.offset }
                }
            }
            // A path pasted alone becomes `[Image #N]` plus the image, which
            // may name the path only as the program read it, or not at all.
            if match == nil, let path = ChatRecordedPrompt.pastedPath(in: send.text) {
                match = recorded.first { prompt in
                    guard let paths = prompt.imagePaths, isOpen(prompt.candidate) else { return false }
                    return paths.isEmpty || paths.contains(path)
                }?.candidate
                if match != nil, ChatImagePath.hasImageExtension(path) {
                    matchedImagePaths = [path]
                }
            }
            if match == nil, let paste = source.adapter.pastedImages(send.text) {
                let paths = paste.imagePaths
                func wording(_ text: String) -> String { Self.wording(of: text, besides: paths) }
                let sent = wording(source.adapter.echoKey(paste.text))
                let holding = recorded.filter { prompt in
                    guard isOpen(prompt.candidate) else { return false }
                    if !prompt.namedImagePaths.isEmpty { return prompt.namedImagePaths == paths }
                    return prompt.hasUnresolvedImagePlaceholders
                        && prompt.rawText.matches(of: #/\[Image #[0-9]+\]/#).count == paths.count
                }
                func isAnotherSends(_ prompt: RecordedPromptCandidate) -> Bool {
                    let recordedWording = wording(prompt.key)
                    return sends.contains { other in
                        guard other.id != send.id, let otherPaste = source.adapter.pastedImages(other.text) else { return false }
                        return otherPaste.imagePaths == paths
                            && wording(source.adapter.echoKey(otherPaste.text)) == recordedWording
                    }
                }
                match = (holding.first { wording($0.key) == sent }
                    ?? holding.first { !$0.namedImagePaths.isEmpty && !isAnotherSends($0) })?.candidate
                if match != nil {
                    matchedImagePaths = paths
                }
            }
            if match == nil, extendedSends.contains(send.id) {
                let text = String(Self.squeezed(send.text))
                match = recorded.first { !text.isEmpty && $0.text.contains(text) && isOpen($0.candidate) }?.candidate
            }
            if let match {
                claimedPrompts[match.claim] = deliveredAt
                if !matchedImagePaths.isEmpty {
                    claimedPromptImages[match.claim] = matchedImagePaths
                }
                if send.text.hasPrefix("!") {
                    claimedShellCommands.insert(match.claim)
                }
                if let entryID = match.entryID { recordedEntryBySend[send.id] = entryID }
                statuses[send.id] = .recorded
            } else if misdirectedSends.contains(send.id) {
                statuses[send.id] =
                    send.generation == conversationGeneration && !isOvertaken ? .misdirected : .abandoned
            } else if returnedSends.contains(send.id), send.generation == conversationGeneration {
                statuses[send.id] = .returned
            } else if discardedSends.contains(send.id), send.generation == conversationGeneration {
                statuses[send.id] = isOvertaken ? .abandoned : .discarded
            } else if returnedSends.contains(send.id) || discardedSends.contains(send.id) {
                // Put back or cleared in an earlier conversation: the new
                // one, still unwritten, is not waiting for it.
                statuses[send.id] = .abandoned
            } else if let refusal = refusedSends[send.id] {
                statuses[send.id] =
                    send.generation == conversationGeneration && !isOvertaken ? .refused(refusal) : .abandoned
            } else if send.key == "/compact", program.recordsCompactionBeforeNextPrompt, isOvertaken {
                // The program records a compaction before the next prompt,
                // and a refused one nowhere: with a prompt after it and no
                // compaction, it never ran, whatever the screen read found.
                statuses[send.id] = .abandoned
            } else if isUnwritten || echoClock(for: send, at: date) < timing.echoTimeout
                || awaitsCompaction(send, at: date) || (olderRequest == .send && isWithinSendReadBack(send))
            {
                statuses[send.id] = .awaiting
            } else if send.generation == conversationGeneration {
                statuses[send.id] = .overdue
                becameOverdue = becameOverdue || sendStatuses[send.id] != .overdue
            } else {
                statuses[send.id] = .abandoned
            }
        }
        if statuses != sendStatuses { sendStatuses = statuses }
        var revised = conversation.transcript
        let claimed = applyClaimedPrompts(to: &revised, layoutGeneration: layout)
        let hidden = hideWithdrawnEntries(in: &revised)
        if claimed || hidden {
            var next = conversation
            next.transcript = revised
            if claimed {
                claimedImageRevision &+= 1
                next.revision &+= 1
                next.entriesVersion &+= 1
            }
            if hidden {
                withdrawnRevision &+= 1
                next.revision &+= 1
                next.entriesVersion &+= 1
            }
            conversation = next
        }
        // The send that raised the concern was recorded here after all.
        if let concern = sessionConcern, statuses[concern.raisedBy] == .recorded { sessionConcern = nil }
        // Only an awaiting send's clock still decides anything, so spells
        // that ended before the oldest one was delivered go. Dropping
        // spells only moves a clock on, past a timeout it already reached.
        let oldestAwaiting = sends.compactMap { statuses[$0.id] == .awaiting ? $0.deliveredAt : nil }.min()
        busySpells.removeAll { spell in oldestAwaiting.map { spell.end <= $0 } ?? true }
        // The program may have forked into a session herdr has not
        // reported through the snapshot yet. A check of a process waits for
        // an event, or this clock would be its timer.
        if becameOverdue {
            if source.sessionEvidence == nil { needsAgentRefresh = true }
            needsRelocate = true
            wake()
        }
    }

    /// Fills in pasted image paths on bubbles whose transcript records do not
    /// name them yet (a Claude Code `enqueue` while queued, or a mid-turn
    /// `queued_command` attachment). Returns whether any entry changed.
    private func applyClaimedPrompts(to transcript: inout ChatTranscript, layoutGeneration: Int) -> Bool {
        guard !claimedPromptImages.isEmpty || !claimedShellCommands.isEmpty,
            claimedGeneration == conversationGeneration,
            source.adapter.echoesByEntry || claimedLayout == layoutGeneration
        else { return false }

        let byEntry = source.adapter.echoesByEntry
        var pathsByEntry: [ChatEntryID: [String]] = [:]
        var shellCommandEntries: Set<ChatEntryID> = []
        for prompt in transcript.recordedPrompts {
            guard let entryID = prompt.entryID else { continue }
            let claim = byEntry ? entryID.rawValue : "@\(prompt.offset)"
            if let paths = claimedPromptImages[claim], !paths.isEmpty {
                pathsByEntry[entryID] = paths
            }
            if claimedShellCommands.contains(claim) {
                shellCommandEntries.insert(entryID)
            }
        }
        guard !pathsByEntry.isEmpty || !shellCommandEntries.isEmpty else { return false }

        var changed = false
        for index in transcript.entries.indices {
            let entryID = transcript.entries[index].id
            guard case .user(var message) = transcript.entries[index].content else { continue }
            var isUpdated = false
            if shellCommandEntries.contains(entryID), message.delivery == .queued, message.command == nil,
                !message.text.hasPrefix("!")
            {
                message.text = "!\(message.text)"
                isUpdated = true
            }
            if let paths = pathsByEntry[entryID], message.imagePaths.isEmpty {
                let sourceText = message.command?.arguments ?? message.text
                let placeholderCount = sourceText.matches(of: #/\[Image #[0-9]+\]/#).count
                if placeholderCount == paths.count {
                    message.imagePaths = paths
                    if message.imageCount < paths.count {
                        message.imageCount = paths.count
                    }
                    isUpdated = true
                }
            }
            guard isUpdated else { continue }
            transcript.entries[index].content = .user(message)
            changed = true
        }
        return changed
    }

    /// Opens a busy spell when herdr reports the Agent Working or Blocked,
    /// and closes it when herdr reports anything else.
    private func noteActivity(_ activity: ChatAgentActivity) {
        let isBusy = activity == .working || activity == .blocked
        if isBusy, busySince == nil {
            busySince = now()
        } else if !isBusy, let start = busySince {
            busySpells.append((start: start, end: now()))
            busySince = nil
        }
    }

    /// How long `send` has waited for its record by `date`: the time since
    /// delivery or, for a program whose echo clock stops while it works
    /// (`ChatTranscriptAdapter.echoClockStopsWhileWorking`), only the part
    /// of it herdr reported the Agent neither Working nor Blocked.
    private func echoClock(for send: TrackedSend, at date: Date) -> TimeInterval {
        guard let deliveredAt = send.deliveredAt else { return 0 }
        let waited = date.timeIntervalSince(deliveredAt)
        let queuesWhileWorking = program == .codex && send.key == "/compact"
        guard source.adapter.echoClockStopsWhileWorking || queuesWhileWorking else { return waited }
        let spells = busySpells + (busySince.map { [(start: $0, end: date)] } ?? [])
        return spells.reduce(waited) { clock, spell in
            clock - max(0, min(spell.end, date).timeIntervalSince(max(spell.start, deliveredAt)))
        }
    }

    // MARK: Send witness

    /// Reads the size of the program's prompt log beside the followed
    /// transcript for a send that just showed, alongside the check before
    /// it goes and never awaited by it. The read makes no engine call.
    private func takeWitnessMark(for id: UUID) {
        guard let witness = source.adapter.sendWitness, case .following(let path) = conversation.phase else { return }
        witnesses[id] = WitnessState()
        let files = source.files
        let timeout = timing.witnessMarkTimeout
        witnessMarks[id] = Task { [weak self] in
            let mark = await Self.witnessRead(within: timeout) {
                try await witness.mark(forTranscript: path, files: files)
            } ?? nil
            // The check before the send may have dropped it meanwhile.
            guard let self, var state = self.witnesses[id], case .taking = state.mark else { return }
            state.mark = mark.map { .taken($0) } ?? .unavailable
            self.witnesses[id] = state
        }
    }

    /// Reads the Host for a witness within `timeout`, and never cancels
    /// the read: a cancelled SFTP request can leave its reply for the next
    /// request on the channel, so a read that outlives its deadline or its
    /// step runs on, and its answer is dropped. The transport's own request
    /// timeout still ends it.
    private static func witnessRead<Value: Sendable>(
        within timeout: Duration, _ read: @escaping @Sendable () async throws -> Value
    ) async -> Value? {
        let uncancelled = Task { try await read() }
        return try? await AsyncDeadline.run(for: timeout) { try await uncancelled.value }
    }

    /// A send went: a mark the check before it did not keep is dropped.
    private func witnessDelivery(of id: UUID) {
        guard var state = witnesses[id] else { return }
        state.deliveredWhileIdle = busySince == nil
        if case .sealed = state.mark {} else { state.mark = .unavailable }
        witnesses[id] = state
    }

    /// Reads what the program's prompt log gained since each unrecorded
    /// send's mark: once `Timing.witnessFirstRead` after a send delivered
    /// while the Agent was idle, which the program submitted at once, and
    /// once its echo clock reaches `Timing.echoTimeout`, by when a queued
    /// send's turn has run. A log that names one other session for the send
    /// makes it misdirected, and holds later sends until the terminal is
    /// back in this conversation. The lines are compared and dropped. A
    /// read counts once it returns, timed out or not: one a cancelled step
    /// cut short is the next step's to take.
    private func checkSendWitnesses() async {
        guard let witness = source.adapter.sendWitness,
            let sessionID = agyRootSessionID ?? followed?.sessionID
        else { return }
        let date = now()
        var due: [(send: TrackedSend, mark: ChatSendWitnessMark, isLast: Bool)] = []
        for send in sends where send.generation == conversationGeneration {
            guard let deliveredAt = send.deliveredAt, let state = witnesses[send.id],
                case .sealed(let mark) = state.mark,
                sendStatuses[send.id] == .awaiting || sendStatuses[send.id] == .overdue
            else { continue }
            let isFirst =
                !state.firstReadDone && state.deliveredWhileIdle
                && date.timeIntervalSince(deliveredAt) >= timing.witnessFirstRead
            let isLast =
                !state.lastReadDone
                && (sendStatuses[send.id] == .overdue || echoClock(for: send, at: date) >= timing.echoTimeout)
            guard isFirst || isLast else { continue }
            due.append((send, mark, isLast))
        }
        guard !due.isEmpty else { return }
        let generation = conversationGeneration
        let files = source.files
        for (send, mark, isLast) in due {
            let appended = await Self.witnessRead(within: timing.witnessReadTimeout) {
                try await witness.appended(since: mark, files: files)
            } ?? nil
            guard !Task.isCancelled, generation == conversationGeneration else { return }
            witnesses[send.id]?.firstReadDone = true
            if isLast { witnesses[send.id]?.lastReadDone = true }
            guard let appended else { continue }
            switch witness.verdict(
                lines: appended.lines, key: send.key, sessionID: sessionID, isWholeAppend: appended.isWholeAppend,
                echoKey: source.adapter.echoKey)
            {
            case .here:
                // Later reads would find the same line.
                witnesses[send.id]?.lastReadDone = true
            case .elsewhere:
                misdirectedSends.insert(send.id)
                sessionConcern = ChatSessionConcern(
                    reason: String(
                        localized: "Your last message went to another \(program.chatName) session. Switch back to this conversation in the terminal, so its newest message shows there, or send from the terminal; then send again here."),
                    raisedBy: send.id, promptFloor: conversation.readOffset)
            case .unknown:
                break
            }
        }
        matchSends()
    }

    /// Esc in Pi or Oh My Pi puts the steers its turn had not taken back
    /// into the input box, and the transcript never records them. Once the
    /// Agent has been idle a moment, the screen is read once for the sends
    /// from the turn that just ended that are still unrecorded, overdue or
    /// not (a Stop right after a steer ends the turn inside the echo
    /// timeout, and the user may add to the box before it runs out), and
    /// for the sends already found there, which the user may have sent or
    /// cleared in the terminal since. Only programs whose Stop is known to
    /// hand steers back opt in (`ChatProgram.stopReturnsUntakenSends`).
    private func checkReturnedSends() async {
        guard program.stopReturnsUntakenSends, let idleSince,
            now().timeIntervalSince(idleSince) >= timing.returnCheckDelay
        else { return }
        let candidates = sends.filter { send in
            guard !returnChecked.contains(send.id) else { return false }
            switch sendStatuses[send.id] {
            case .returned:
                return true
            case .overdue:
                guard let deliveredAt = send.deliveredAt, let turnStartedAt else { return false }
                return deliveredAt >= turnStartedAt
            case .awaiting:
                // A send still in time is read early only when it went in
                // while the turn ran; one made since is the next turn's.
                guard let deliveredAt = send.deliveredAt, let turnStartedAt else { return false }
                return deliveredAt >= turnStartedAt && deliveredAt <= idleSince
            default:
                return false
            }
        }
        guard !candidates.isEmpty else { return }
        let ids = Set(candidates.map(\.id))
        returnChecked.formUnion(ids)
        guard let screen = try? await source.screen.readScreen(), !Task.isCancelled,
            self.idleSince == idleSince
        else { return }
        observeInputBox(InputBoxStateDetector.detect(screen, program: program), for: ids)
    }

    /// Whether a `/compact` past its echo timeout still waits, in a program
    /// that declines one only on screen: until the screen has been read for
    /// it while the Agent is idle, or while the compaction last seen running
    /// there is recent.
    private func awaitsCompaction(_ send: TrackedSend, at date: Date) -> Bool {
        guard program.declinesCompactOnScreen, send.key == "/compact" else { return false }
        if let seen = compactingSeen[send.id] { return date.timeIntervalSince(seen) < timing.echoTimeout }
        return !compactChecked.contains(send.id) && ChatAgentActivity(agent.status) == .idle
    }

    /// Pi and Oh My Pi refuse a `/compact` with nothing to compact on
    /// screen ("Error: Compaction failed: Nothing to compact (session too
    /// small)") and record nothing, so its echo would stay overdue; Grok
    /// Build does the same for one Stop cancelled ("Compaction cancelled.").
    /// The
    /// Agent often never leaves idle for it, so the screen is read once for
    /// each `/compact` past its echo timeout while herdr reports the Agent
    /// idle, whenever it last turned so; the echo awaits that read. herdr
    /// stays idle through a compaction that runs too ("Compacting
    /// context...", 10 to 18 s for a small Pi session): a read that finds
    /// its spinner keeps the echo awaiting and the next step reads again,
    /// and once it is gone the echo waits the echo timeout from the last
    /// read that saw it, for the compaction's record.
    private func checkRefusedCompactions() async {
        guard program.declinesCompactOnScreen, ChatAgentActivity(agent.status) == .idle else { return }
        let date = now()
        let candidates = sends.filter { send in
            guard send.key == "/compact", !compactChecked.contains(send.id), let deliveredAt = send.deliveredAt,
                sendStatuses[send.id] == .awaiting || sendStatuses[send.id] == .overdue
            else { return false }
            return compactingSeen[send.id] != nil || date.timeIntervalSince(deliveredAt) >= timing.echoTimeout
        }
        guard !candidates.isEmpty else { return }
        let ids = Set(candidates.map(\.id))
        let screen = try? await source.screen.readScreen()
        guard !Task.isCancelled else { return }
        compactChecked.formUnion(ids)
        defer { matchSends() }
        guard let screen else { return }
        if screen.rows.contains(where: { Self.showsRunningCompaction($0.text) }) {
            compactChecked.subtract(ids)
            for id in ids { compactingSeen[id] = now() }
            return
        }
        guard let failure = Self.latestCompactionFailure(in: screen, program: program) else { return }
        let refusal =
            if failure.text.contains(Self.grokCompactionCancelled) {
                String(localized: "The compaction was cancelled.")
            } else if failure.text.contains("Nothing to compact") {
                String(localized: "\(program.chatName) had nothing to compact.")
            } else {
                String(localized: "\(program.chatName) couldn't compact.")
            }
        for send in candidates {
            refusedSends[send.id] = refusal
        }
    }

    /// Pi 0.85.1's and Oh My Pi 18.11's row while a compaction runs, Pi's
    /// countdown before it retries a failed summarization call ("Retrying
    /// (1/3) in 2s... (escape to cancel)"), or Grok Build 1.0.62's turn
    /// status row ("⠼ Compacting…  1.0s ⇣26.1k [stop]"). Grok's
    /// "Compacting conversation…" row stays after the compaction ends.
    private static func showsRunningCompaction(_ row: String) -> Bool {
        row.contains(compactingSpinner) || row.contains(grokCompactingStatus)
            || row.contains(/Retrying \(\d+\/\d+\) in \d+s\.\.\./)
    }

    /// Pi's and Oh My Pi's English row text; it is matched, never shown.
    private static let compactingSpinner = "Compacting context..."
    private static let grokCompactingStatus = "Compacting…"
    /// Grok Build's own English text; it is matched, never shown.
    private static let grokCompactionCancelled = "Compaction cancelled."

    /// The last "Compaction failed:" row (Grok Build's "Compaction
    /// cancelled."), when nothing but blank rows, the message's own wrapped
    /// rows (drawn in its color: at the phone's 62 columns `small)` wraps),
    /// Oh My Pi's dim italic session title and Grok's scrollbar thumb
    /// separate it from the input box (Pi's rule, Oh My Pi's box or status
    /// band, Grok's box). One with conversation below it is an earlier
    /// attempt's.
    private static func latestCompactionFailure(in screen: ANSIScreen, program: ChatProgram) -> ScreenRow? {
        let rows = screen.rows
        let marker = program == .grok ? grokCompactionCancelled : "Compaction failed:"
        guard let index = rows.lastIndex(where: { $0.text.contains(marker) }) else { return nil }
        let color = rows[index].runs.first { $0.text.contains(marker) }?.style.foreground
        func drawn(_ row: ScreenRow, _ matches: (ScreenStyle) -> Bool) -> Bool {
            let runs = row.runs.filter { !$0.text.allSatisfy(\.isWhitespace) }
            return !runs.isEmpty && runs.allSatisfy { matches($0.style) }
        }
        let next = rows[(index + 1)...].first { row in
            !row.isBlank && !(color != nil && drawn(row) { $0.foreground == color })
                && !(program == .omp && drawn(row) { $0.isDim && $0.isItalic })
                && !(program == .grok && row.trimmedText.allSatisfy { $0 == "█" })
        }
        guard let next else { return rows[index] }
        let text = next.trimmedText
        let isInputBox =
            text.allSatisfy { $0 == "─" } || text.hasPrefix("╭")
            || (program == .omp && PiInputBoxDetector.isOMPStatusBand(next))
        return isInputBox ? rows[index] : nil
    }

    /// A read of the Agent's screen made for another reason, such as the
    /// check before a send: a returned send it no longer finds in the input
    /// box is discarded. It never finds new ones.
    package func inputBoxWasRead(_ screen: ANSIScreen) {
        guard program.stopReturnsUntakenSends, !returnedSends.isEmpty else { return }
        observeInputBox(InputBoxStateDetector.detect(screen, program: program), for: returnedSends)
    }

    /// Settles which of `ids` the input box holds. Only an empty box or
    /// one showing text says so; any other state leaves them as they were.
    /// A returned send the box no longer holds left it undelivered, but
    /// text that shows one of them among more, such as one the user added
    /// to in the terminal, says nothing about which left.
    private func observeInputBox(_ state: InputBoxState, for ids: Set<UUID>) {
        let box: String
        switch state {
        case .text(let draft): box = draft
        case .empty: box = ""
        default: return
        }
        let held = Self.sends(in: box, among: sends.filter { ids.contains($0.id) })
        let returned = sends.filter { ids.contains($0.id) && returnedSends.contains($0.id) }
        let mentioned = Self.mentioned(in: box, among: returned)
        if held.isEmpty, !mentioned.isEmpty {
            extendedSends.formUnion(mentioned)
            return
        }
        let left = returnedSends.intersection(ids).subtracting(held)
        let next = returnedSends.subtracting(ids).union(held)
        guard next != returnedSends else { return }
        returnedSends = next
        discardedSends.formUnion(left)
        matchSends()
    }

    /// The sends, oldest first, whose texts make up all of `box`. Pi
    /// returns every queued steer at once, joined by blank lines in the
    /// order they were sent; the editor also wraps and trims what it shows,
    /// so spacing says nothing. Text the box holds beyond them, such as a
    /// draft, means none of them can be told apart from it.
    private static func sends(in box: String, among sends: [TrackedSend]) -> Set<UUID> {
        let target = squeezed(box)
        let texts = sends.map { squeezed($0.text) }
        guard !target.isEmpty else { return [] }
        var dead: Set<Int> = []
        // Indices of the sends that spell `target` from `start` on, using
        // only sends from `first` on.
        func spell(from start: Int, first: Int) -> [Int]? {
            if start == target.count { return [] }
            let key = start * (texts.count + 1) + first
            guard !dead.contains(key) else { return nil }
            for index in first..<texts.count where !texts[index].isEmpty {
                let end = start + texts[index].count
                guard end <= target.count, target[start..<end].elementsEqual(texts[index]),
                    let rest = spell(from: end, first: index + 1)
                else { continue }
                return [index] + rest
            }
            dead.insert(key)
            return nil
        }
        guard let indices = spell(from: 0, first: 0) else { return [] }
        return Set(indices.map { sends[$0].id })
    }

    /// Those of `sends` that show anywhere in `box`, spacing aside.
    private static func mentioned(in box: String, among sends: [TrackedSend]) -> Set<UUID> {
        let target = String(squeezed(box))
        return Set(
            sends.filter { send in
                let text = String(squeezed(send.text))
                return !text.isEmpty && target.contains(text)
            }.map(\.id))
    }

    private static func wording(of text: String, besides imagePaths: [String]) -> String {
        var wording = text.replacing(#/\[Image #[0-9]+\]/#, with: "")
        for path in imagePaths { wording = wording.replacing(path, with: "") }
        return String(squeezed(wording))
    }

    /// `text` without its whitespace, which the editor's wrapping changes.
    private static func squeezed(_ text: String) -> [Character] { Array(text.filter { !$0.isWhitespace }) }
}

extension ChatProgram {
    /// Whether Stop puts the steers its turn had not taken back into the
    /// input box, unrecorded (Pi's and Oh My Pi's Esc). Opting in reads
    /// the screen once the Agent idles, for the sends delivered while that
    /// turn ran, never the turn's opener.
    package var stopReturnsUntakenSends: Bool {
        switch self {
        // Antigravity CLI 1.5.3's Esc puts a message queued during the turn
        // back in the box, and its transcript never records it.
        case .pi, .omp, .agy: true
        case .claude, .codex, .grok: false
        // OpenCode 2.0.32's Esc interrupt resumes: a steer still waiting
        // runs after the stop rather than coming back to the box.
        case .opencode, .droid, .devin, .amp: false
        }
    }

    /// Whether an accepted `/compact` is always recorded before the next
    /// prompt, so one a later prompt overtook with no compaction never ran
    /// (Pi 0.85.1, Oh My Pi 18.11, Grok Build 1.0.62, OpenCode 2.0.32, which
    /// records its compaction rows and then the turn's end).
    package var recordsCompactionBeforeNextPrompt: Bool {
        switch self {
        case .pi, .omp, .grok, .opencode: true
        // Antigravity CLI 1.5.3 records `/compact` as a prompt and then its
        // checkpoint; a refused one was not observed.
        case .claude, .codex, .agy, .droid, .devin, .amp: false
        }
    }

    /// Whether a declined `/compact` shows only on screen, so an overdue
    /// one is looked for there while the Agent idles (Pi 0.85.1,
    /// Oh My Pi 18.11, and Grok Build 1.0.62 for one Stop cancelled).
    /// Opting in also needs the program's rows in
    /// `showsRunningCompaction` and `latestCompactionFailure`. OpenCode
    /// 2.0.32 records its refusal (`Nothing to compact yet`) as a failed
    /// compaction row, so that refusal does not show only on screen.
    package var declinesCompactOnScreen: Bool {
        switch self {
        case .pi, .omp, .grok: true
        case .claude, .codex, .opencode, .agy, .droid, .devin, .amp: false
        }
    }

    /// Whether the Blocked card offers its key pad when herdr reports
    /// Blocked and the screen shows no dialog. OpenCode 2.0.32's prompt
    /// would act on those keys: Up recalls the last prompt for Enter to
    /// send again, Shift+Tab switches the agent, Down opens the subagent
    /// panel, and Enter on an empty box sends a queued prompt. Its card
    /// says why it is Blocked instead (`BlockedCardStore.unreadableNote`).
    package var offersKeysWhenBlockedWithoutDialog: Bool {
        switch self {
        case .claude, .codex, .pi, .omp, .grok, .agy: true
        case .opencode, .droid, .devin, .amp: false
        }
    }

    /// Whether the program can leave its conversation without herdr
    /// reporting it, so Chat watches for its home screen while the Agent
    /// idles (`AgentChatStore.checkStartScreen`). OpenCode 2.0.32's `/new`
    /// opens its home screen, where herdr's integration reports nothing and
    /// herdr keeps the conversation it left (ADR 0025). Opting in needs the
    /// program's screen reader and terminal title in the watch. It runs on
    /// Herdr TUI only: a core has no record to re-read (ADR 0034).
    package var leavesSessionWithoutReport: Bool {
        switch self {
        case .claude, .codex, .pi, .omp, .grok, .agy, .droid, .devin, .amp: false
        case .opencode: true
        }
    }

    /// Whether each send first checks that the program still shows the
    /// conversation Chat shows (`AgentChatStore.confirmSessionBeforeSend`),
    /// which a program that leaves it without a report may not. Opting in
    /// needs fresh session evidence. Droid reports its UUID at startup and
    /// OpenCode also checks the terminal title.
    package var confirmsSessionBeforeSend: Bool {
        switch self {
        case .claude, .codex, .pi, .omp, .grok, .agy, .amp: false
        case .opencode, .droid, .devin: true
        }
    }

    /// Whether the program can run on a shared background server whose
    /// hooks report sessions for the wrong pane, which Chat reads from how
    /// it was launched (`AgentChatStore.checkLaunch`).
    package var mayShareSessionServer: Bool {
        switch self {
        case .codex: true
        case .claude, .pi, .omp, .grok, .opencode, .agy, .droid, .devin, .amp: false
        }
    }
}

package struct ChatShellCommandHistory: Equatable, Sendable {
    package struct Record: Equatable, Sendable {
        package var id: UUID
        package var command: String
        package var output: String?
        package var isRunning: Bool
        package var anchorEntryID: ChatEntryID?
        package var isQueued = false
    }

    package init() {}

    package private(set) var records: [Record] = []

    package var isEmpty: Bool { records.isEmpty }

    mutating func appendSent(command: String, anchor: ChatEntryID?, isQueued: Bool = false) -> UUID {
        let id = UUID()
        records.append(
            Record(
                id: id, command: command, output: nil, isRunning: true, anchorEntryID: anchor,
                isQueued: isQueued))
        return id
    }

    func isQueued(_ id: UUID) -> Bool {
        records.first { $0.id == id }?.isQueued ?? false
    }

    mutating func updateSent(
        id: UUID,
        from trailing: [AgyScreen.ShellCommand],
        baselineCount: Int,
        anchor: ChatEntryID?
    ) -> (changed: Bool, finished: Bool) {
        guard let index = records.firstIndex(where: { $0.id == id }) else {
            return (false, true)
        }
        let target = records[index].command
        guard
            let matched = trailing.dropFirst(baselineCount).first(where: { Self.commandsMatch($0.command, target) })
                ?? trailing.last(where: { Self.commandsMatch($0.command, target) })
        else { return (false, false) }
        let previous = records[index]
        records[index].output = matched.output
        records[index].isRunning = matched.isRunning
        if records[index].isQueued {
            records[index].isQueued = false
            records[index].anchorEntryID = anchor
        }
        return (records[index] != previous, !matched.isRunning)
    }

    mutating func finishRunning(id: UUID) -> Bool {
        guard let index = records.firstIndex(where: { $0.id == id }),
            records[index].isRunning || records[index].isQueued
        else {
            return false
        }
        records[index].isRunning = false
        records[index].isQueued = false
        return true
    }

    mutating func merge(trailing: [AgyScreen.ShellCommand], anchor: ChatEntryID?) -> Bool {
        guard !trailing.isEmpty else { return false }
        let before = records
        let anchoredIndices = records.indices.filter { records[$0].anchorEntryID == anchor }
        var existingCursor = 0
        for item in trailing {
            var matchedIndex: Int?
            while existingCursor < anchoredIndices.count {
                let candidateIndex = anchoredIndices[existingCursor]
                existingCursor += 1
                if Self.commandsMatch(records[candidateIndex].command, item.command) {
                    matchedIndex = candidateIndex
                    break
                }
            }
            if matchedIndex == nil,
                let queued = records.firstIndex(where: { $0.isQueued && Self.commandsMatch($0.command, item.command) })
            {
                records[queued].isQueued = false
                records[queued].anchorEntryID = anchor
                matchedIndex = queued
            }
            if let matchedIndex {
                if item.output != nil || !item.isRunning {
                    records[matchedIndex].output = item.output
                }
                records[matchedIndex].isRunning = item.isRunning
            } else {
                records.append(
                    Record(
                        id: UUID(), command: item.command, output: item.output,
                        isRunning: item.isRunning, anchorEntryID: anchor))
            }
        }
        return records != before
    }

    package func merging(
        into entries: [ChatEntry], turns: [ChatTurn]
    ) -> (entries: [ChatEntry], turns: [ChatTurn]) {
        guard !records.isEmpty else { return (entries, turns) }
        var leading: [Record] = []
        var byAnchor: [ChatEntryID: [Record]] = [:]
        for record in records {
            if let anchor = record.anchorEntryID {
                byAnchor[anchor, default: []].append(record)
            } else {
                leading.append(record)
            }
        }
        var mergedEntries: [ChatEntry] = []
        mergedEntries.reserveCapacity(entries.count + records.count)
        var mergedTurns = turns
        mergedTurns.reserveCapacity(turns.count + records.count)

        func emit(_ record: Record, sourceOffset: UInt64) {
            let entryID = ChatEntryID("shell:\(record.id.uuidString)")
            let detail =
                record.output
                ?? (record.isQueued
                    ? ChatUserMessage.queuedLabel
                    : record.isRunning ? String(localized: "Running…") : nil)
            mergedEntries.append(
                ChatEntry(
                    id: entryID,
                    sourceOffset: sourceOffset,
                    content: .notice(ChatNotice(kind: .shellCommand, title: record.command, detail: detail))))
            mergedTurns.append(
                ChatTurn(firstEntryID: entryID, startedAt: nil, endedAt: nil, ending: .completed))
        }

        for record in leading {
            emit(record, sourceOffset: 0)
        }
        var consumedAnchors: Set<ChatEntryID> = []
        for entry in entries {
            mergedEntries.append(entry)
            if let anchored = byAnchor[entry.id] {
                consumedAnchors.insert(entry.id)
                for record in anchored {
                    emit(record, sourceOffset: entry.sourceOffset)
                }
            }
        }
        let tailOffset = entries.last?.sourceOffset ?? 0
        for record in records {
            guard let anchor = record.anchorEntryID, !consumedAnchors.contains(anchor) else { continue }
            emit(record, sourceOffset: tailOffset)
        }
        return (mergedEntries, mergedTurns)
    }

    private static func commandsMatch(_ lhs: String, _ rhs: String) -> Bool {
        let a = lhs.filter { !$0.isWhitespace }
        let b = rhs.filter { !$0.isWhitespace }
        guard !a.isEmpty, !b.isEmpty else { return false }
        return a == b
    }
}
