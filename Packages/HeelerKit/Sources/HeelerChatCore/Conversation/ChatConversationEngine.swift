import Foundation
import HeelerCore

/// Why Chat cannot show a conversation from the Host. Each case has its own
/// explanation; none of them is an error the user caused.
package enum ChatUnavailableReason: Equatable, Sendable {
    case amp(AmpChatProblem)
    /// herdr has reported no session ID for the Agent. This does not establish
    /// whether the program's integration is installed.
    case noSession(ChatProgram)
    /// The session record names something other than a session id the
    /// program's naming accepts, such as a Codex thread name after
    /// `resume <name>`. The program words the explanation.
    case unidentifiedSession(ChatProgram)
    /// The session record is not one Chat reads.
    case unsupportedSession
    /// No transcript was found. `searchedAll` is false when the search was
    /// cut short, so the file may still exist.
    case notFound(searchedAll: Bool)
    /// The program started the conversation but writes its file only with
    /// the first message (Claude Code) or the first reply (Pi, Oh My Pi):
    /// the conversation is new, and a message starts it.
    case awaitingFirstMessage(ChatProgram)
    /// Codex compressed the rollout, which Chat does not read.
    case compressed
    /// A file under the session's name holds another conversation.
    case mismatched
    /// The transcript is in a format Chat does not read.
    case unsupportedFormat(String)
    /// The store the program keeps its conversations in, which Chat reads
    /// by query (ADR 0025), cannot give this one.
    case sessionStore(ChatProgram, ChatSessionStoreProblem)
    /// The program shows its home screen, where the conversation herdr
    /// still reports is no longer open: OpenCode keeps reporting one after
    /// `/new` or `/clear` (ADR 0025).
    case startScreen(ChatProgram)
    /// Nothing on the Host shows which conversation a herdr-core Agent is in,
    /// and Chat never guesses (ADR 0034).
    case cannotTellSession(ChatProgram)
    /// The Agent's process holds more than one conversation (for example after
    /// `/new` in Codex or Grok Build), so Chat can't tell which one is on
    /// screen (ADR 0034). `offersPick` is false on Windows, which has no picker.
    case multipleSessions(ChatProgram, offersPick: Bool = true)
    /// The same on a native Windows Host, which has no Host Helper to offer.
    case cannotTellSessionOnWindows(ChatProgram)
    /// The same for a Pi or Oh My Pi that hasn't loaded Heeler's extension, which is
    /// in its extension folder: it runs with its extensions turned off, as
    /// `turnedOff` says its arguments show, or started before the extension was there.
    case extensionNotLoaded(ChatProgram, turnedOff: Bool)
    /// The same because the read of the Agent's process failed on that Host, which
    /// its extension would not change (ADR 0034).
    case cannotReadProcessesOnWindows(ChatProgram)
    /// The same for a Pi or Oh My Pi in a Rex terminal, whose Server has no Host
    /// Helper to bring the extension that names its session, so Chat offers it
    /// (ADR 0056). `extensionInPlace` says the Agent's own extension folder holds
    /// one that reports there, which this process then has not loaded.
    case cannotTellSessionOnRex(ChatProgram, extensionInPlace: Bool)
    case droidSessionUnconfirmed
    /// The Agent's process carries a variable that stops the program keeping
    /// a Transcript, so there is no file to wait for (ADR 0034).
    case transcriptOff(ChatTranscriptOffVariable, coreCarriesIt: Bool)
    /// A Codex on the shared daemon, whose windows' sessions look alike from
    /// outside. Only reopening it with `--no-daemon` offers Chat (ADR 0034, ADR 0068).
    case codexSharedDaemon
    case codexReportedElsewhere
    /// A herdr-core program that shows no conversation yet and makes one with its
    /// first message: Antigravity CLI before its first prompt (ADR 0034). There is
    /// nothing to choose, and a Send starts it.
    case noConversationYet(ChatProgram)

    /// Whether Chat shows the explanation in the conversation's place even
    /// over saved messages, which stay in memory until the program shows
    /// the conversation again.
    package var hidesConversation: Bool {
        switch self {
        case .startScreen, .amp, .codexReportedElsewhere: true
        default: false
        }
    }

    /// Nothing exact names the conversation on a POSIX core Host, which is where a
    /// pick can stand in for it (ADR 0034).
    package var leavesItToAPick: Bool {
        switch self {
        case .cannotTellSession(.droid): false
        case .cannotTellSession, .extensionNotLoaded: true
        case .multipleSessions(_, let offersPick): offersPick
        default: false
        }
    }
}

/// Variables that stop Claude Code keeping a Transcript when it inherits them,
/// as from a core started inside a Claude Code session (ADR 0034).
package enum ChatTranscriptOffVariable: String, CaseIterable, Equatable, Sendable {
    /// No registry entry and no Transcript, for the values Claude Code honors.
    /// Read only once no registry entry turned up.
    case childSession = "CLAUDE_CODE_CHILD_SESSION"
    /// No Transcript.
    case skipPromptHistory = "CLAUDE_CODE_SKIP_PROMPT_HISTORY"
}

package extension ChatProgram {
    /// Whether a new conversation's file comes only with the first reply,
    /// as Pi and Oh My Pi write it, rather than with the first message, as
    /// Claude Code does: a message waits for its record as long as the
    /// reply takes.
    var writesNewConversationWithFirstReply: Bool {
        switch self {
        case .pi, .omp: true
        case .claude, .codex, .grok, .opencode, .agy, .droid, .devin, .amp: false
        }
    }

    /// Whether what names the running session is Heeler's own extension, which
    /// Pi and Oh My Pi load from their extension folders (ADR 0033).
    var namesItsSessionThroughHeelersExtension: Bool {
        switch self {
        case .pi, .omp: true
        case .claude, .codex, .grok, .opencode, .agy, .droid, .devin, .amp: false
        }
    }
}

/// Why a program's session store cannot give Chat the conversation herdr
/// reports (ADR 0025).
package enum ChatSessionStoreProblem: Equatable, Sendable {
    package init(_ problem: OpenCodeStoreProblem) {
        self =
            switch problem {
            case .noStore(let path): .noStore(path: path)
            case .noDeclaredStore(let path): .noDeclaredStore(path: path)
            case .noReader: .noReader
            case .readerTooOld(let version): .readerTooOld(version)
            case .storeClosed: .storeClosed
            case .olderOpenCode: .olderOpenCode
            case .layout(let missing): .unsupportedLayout(missing.joined(separator: ", "))
            }
    }

    /// No database where Chat reads it, the path shown with `~` for home.
    case noStore(path: String)
    case noDeclaredStore(path: String)
    /// The database has no conversation with the reported id.
    /// `otherStores` names the store files beside it, which Chat never reads.
    case sessionMissing(otherStores: [String])
    /// The Host has neither `sqlite3` nor a `python3` Chat can use.
    case noReader
    /// The reader's SQLite, at this version, is too old or lacks JSON.
    case readerTooOld(String)
    /// The database's side files are gone: OpenCode isn't running.
    case storeClosed
    /// The database holds only OpenCode 1.x tables.
    case olderOpenCode
    /// Tables or columns Chat reads are missing, named in the text.
    case unsupportedLayout(String)
    /// herdr reports a subagent's session; Chat follows the root's.
    case subagentSession

    /// Whether the user can fix it on the Host, so Chat offers Retry.
    package var isRetryable: Bool {
        switch self {
        case .noStore, .noDeclaredStore, .sessionMissing, .noReader, .readerTooOld, .storeClosed: true
        case .olderOpenCode, .unsupportedLayout, .subagentSession: false
        }
    }

    /// Whether the store may answer later without the user doing anything,
    /// as when OpenCode starts, so Chat looks again by itself. The rest wait
    /// for Retry, a status change or a send.
    package var reopensByItself: Bool {
        switch self {
        case .noStore, .noDeclaredStore, .sessionMissing, .storeClosed: true
        case .noReader, .readerTooOld, .olderOpenCode, .unsupportedLayout, .subagentSession: false
        }
    }
}

/// Whether earlier messages exist above the ones shown.
package enum ChatOlderHistory: Equatable, Sendable {
    case reachedStart
    case available
    case loading
    case failed(String)
}

/// Why an expanded row's output could not be read again.
package enum ChatToolOutputFailure: Error, Equatable, Sendable {
    /// No transcript is open to read it from.
    case notFollowing
    /// Its line is longer than `ChatToolPreview.maximumFetchBytes`.
    case tooLong
    /// The line no longer holds the call: the file was rewritten or is
    /// gone.
    case gone
    /// The Host could not be read, for this reason.
    case unreadable(String)

    /// What the row says.
    package var message: String {
        switch self {
        case .notFollowing: String(localized: "Output is available when connected.")
        case .tooLong: String(localized: "This output is too long to show here.")
        case .gone: String(localized: "Output is no longer available.")
        case .unreadable(let reason): String(localized: "Couldn't load output: \(reason)")
        }
    }

    /// Whether reading again could succeed: a line too long, or no longer
    /// there, stays so.
    package var canRetry: Bool {
        switch self {
        case .notFollowing, .unreadable: true
        case .tooLong, .gone: false
        }
    }
}

/// What one conversation looks like after its engine's last step.
package struct ChatConversationSnapshot: Equatable, Sendable {
    package enum Phase: Equatable, Sendable {
        /// Looking for the transcript; entries the device kept may show.
        case locating
        /// Following the transcript at this path, or the conversation a
        /// source read by query gives as its path.
        case following(path: String)
        case unavailable(ChatUnavailableReason)
    }

    package var phase: Phase = .locating
    package var isReadByQuery = false
    package var transcript = ChatTranscript()
    /// Every entry shown comes from the device: the Host has not confirmed
    /// them on this visit, or the file has since gone.
    package var isFromCache = false
    package var older: ChatOlderHistory = .reachedStart
    /// Earlier messages load only when the user asks: a request the
    /// timeline made by itself, for a program that bounds such requests
    /// (`TranscriptFollower.Limits.automaticOlderSearch`), read its limit
    /// without reaching the opener of the turn the window starts in. A
    /// request that brings an opener clears it, and so does a fresh tail.
    package var olderAwaitsUser = false
    package var seeksLatestPrompt = false
    /// The last read failed this way. Whatever was read before still shows.
    package var readFailure: TransportError?
    /// How far the transcript has been read. A prompt the program records
    /// after a send lands at or after the offset read when it was sent.
    package var readOffset: UInt64 = 0
    /// The last read stopped at its budget, short of what the source holds.
    package var hasUnreadRecords = false
    /// The live window starts at the source's first record, so nothing it holds is
    /// before what was read.
    package var readsFromStart = false
    package var windowStart: UInt64?
    package var continuation: String?
    /// Bumped when offsets read before may now locate other records: the
    /// file was rewritten, replaced or moved, or is shorter than the saved
    /// document read it to.
    package var layoutGeneration = 0
    package var revision = 0
    package var entriesVersion: UInt64 = 0

    package init(phase: Phase = .locating) {
        self.phase = phase
    }
}

/// What a reducer is built from: the file it reads and, for a program whose
/// records depend on it, the file's first line, which a tail window starts
/// after.
package struct ChatReducerSeed: Sendable {
    package let path: String
    package let firstLine: ChatLine?
}

/// How Chat reads one program's transcript.
package struct ChatTranscriptAdapter: Sendable {
    /// Bumped when the program's normalization changes.
    package var revision: Int
    /// The framing limits for this program's lines.
    package var limits = TranscriptFollower.Limits()
    /// Whether `makeReducer` needs the file's first line.
    package var wantsFirstLine = false
    /// Tree transcripts must prove ancestry from live records before
    /// restoring earlier entries: a cached prefix may belong to an old branch.
    package var joinsCachedHistory = true
    package var makeReducer: @Sendable (ChatReducerSeed) -> any ChatTranscriptReducer
    /// What a sent prompt and a recorded one are compared on: the text as
    /// the program records it, which drops what Heeler adds when it sends.
    package var echoKey: @Sendable (String) -> String = { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// The image files a send gives up as `[Image #N]` placeholders, in
    /// placeholder order, and the text left; nil when it gives up none.
    package var pastedImages: @Sendable (String) -> ClaudeImagePaste.Paste? = { _ in nil }
    /// Names the conversation from the file's first bytes, for a program
    /// that rewrites them; nil compares the bytes.
    package var identity: TranscriptFollower.Identity?
    /// Whether a recorded prompt keeps its entry when the program rewrites
    /// its file, so sends are matched to entries rather than to offsets.
    package var echoesByEntry = false
    /// Makes the source for a program whose conversations are read from its
    /// store by query rather than from a transcript file (ADR 0025); it
    /// returns nil for a session id the store cannot be asked about. Nil
    /// for a program whose transcript file the engine finds and follows.
    package var makeRecordSource: (@Sendable (_ sessionID: String, _ transcriptRoot: String?) -> (any ChatTranscriptSource)?)? = nil

    /// Whether the conversation is read by query, so there is no file to
    /// look for.
    package var readsByQuery: Bool { makeRecordSource != nil }
    /// Whether the program can leave a send unrecorded for as long as herdr
    /// reports the Agent Working or Blocked, so its echo times out on the
    /// time herdr reports neither rather than on the time since delivery.
    package var echoClockStopsWhileWorking = false
    /// Reads the Agent's screen before a send, for a program whose screen
    /// can move to another session without herdr reporting it. The input
    /// is nil while herdr reports no session Chat follows.
    package var sessionCheck: (@Sendable (ANSIScreen, ChatSessionCheckInput?) -> ChatScreenSessionVerdict)? = nil
    /// The program's log of the prompts it submits, which names the
    /// session that took each one.
    package var sendWitness: ChatSendWitness? = nil
    /// Converts older entries when the saved document contains all the source
    /// information required by the current revision.
    package var migrateCache: (@Sendable (ChatCacheDocument) -> ChatCacheDocument?)? = nil
    package var extractsTranscriptArtifacts = false

    package init(
        revision: Int,
        limits: TranscriptFollower.Limits = TranscriptFollower.Limits(),
        wantsFirstLine: Bool = false,
        joinsCachedHistory: Bool = true,
        makeReducer: @escaping @Sendable (ChatReducerSeed) -> any ChatTranscriptReducer,
        echoKey: @escaping @Sendable (String) -> String = { $0.trimmingCharacters(in: .whitespacesAndNewlines) },
        pastedImages: @escaping @Sendable (String) -> ClaudeImagePaste.Paste? = { _ in nil },
        identity: TranscriptFollower.Identity? = nil,
        echoesByEntry: Bool = false,
        makeRecordSource: (@Sendable (_ sessionID: String, _ transcriptRoot: String?) -> (any ChatTranscriptSource)?)? = nil,
        echoClockStopsWhileWorking: Bool = false,
        sessionCheck: (@Sendable (ANSIScreen, ChatSessionCheckInput?) -> ChatScreenSessionVerdict)? = nil,
        sendWitness: ChatSendWitness? = nil,
        migrateCache: (@Sendable (ChatCacheDocument) -> ChatCacheDocument?)? = nil,
        extractsTranscriptArtifacts: Bool = false
    ) {
        self.revision = revision
        self.limits = limits
        self.wantsFirstLine = wantsFirstLine
        self.joinsCachedHistory = joinsCachedHistory
        self.makeReducer = makeReducer
        self.echoKey = echoKey
        self.pastedImages = pastedImages
        self.identity = identity
        self.echoesByEntry = echoesByEntry
        self.makeRecordSource = makeRecordSource
        self.echoClockStopsWhileWorking = echoClockStopsWhileWorking
        self.sessionCheck = sessionCheck
        self.sendWitness = sendWitness
        self.migrateCache = migrateCache
        self.extractsTranscriptArtifacts = extractsTranscriptArtifacts
    }
}

package struct ChatArtifactSideScanResult: Equatable, Sendable {
    package var directoryItems: [ChatArtifact]
    package var backscannedItems: [ChatArtifact]
    package var isScanningEarlier: Bool
    package var hitBackscanCap: Bool
    package var directoryFailure: HostFilesFailure?

    package init(
        directoryItems: [ChatArtifact] = [],
        backscannedItems: [ChatArtifact] = [],
        isScanningEarlier: Bool = false,
        hitBackscanCap: Bool = false,
        directoryFailure: HostFilesFailure? = nil
    ) {
        self.directoryItems = directoryItems
        self.backscannedItems = backscannedItems
        self.isScanningEarlier = isScanningEarlier
        self.hitBackscanCap = hitBackscanCap
        self.directoryFailure = directoryFailure
    }
}

/// One conversation's transcript on its Host: finds the file and follows
/// it, or follows the source the adapter makes for a store read by query
/// (ADR 0025). It feeds the program's reducer and keeps what it showed in
/// the device cache. It also reads the journals of the Workflows the
/// transcript lists.
///
/// The owner makes one call at a time and waits for it. Each call may read
/// the Host several times, and a second call interleaved at one of those
/// awaits would follow the file from a stale offset. `output(of:)` is the
/// exception: it changes nothing, so it may run alongside.
package actor ChatConversationEngine {
    /// How Workflow journals are read beside the transcript.
    package struct WorkflowLimits: Sendable {
        package var follower = WorkflowJournalFollower.Limits()
        /// The most one journal reads in one call.
        package var journalBudget = 128 << 10
        /// The most all journals read in one call, and how many are looked
        /// at, least recently looked at first.
        package var callBudget = 256 << 10
        package var journalsPerCall = 2
        /// How often `<session>/workflows/<runId>.json` is stat'd while a
        /// Workflow still reads running, and how long it settles so a
        /// `<task-notification>` in the main transcript lands first.
        package var runEndCheckInterval: TimeInterval = 5
        package var runEndSettle: TimeInterval = 5
        /// How many running background commands' output files one call
        /// stats, least recently looked at first, and how long one waits
        /// before it is looked at again: its time only keeps a command
        /// that has run for hours from reading as quiet.
        package var commandOutputsPerCall = 4
        package var commandOutputCheckInterval: TimeInterval = 30
        /// How often `<session>/subagents/` is listed for teammates, and how
        /// many new meta files one call reads.
        package var teammateListInterval: TimeInterval = 60
        package var teammateMetasPerCall = 8
        /// How many teammate transcripts one call stats, least recently
        /// looked at first, how long one waits before it is looked at again,
        /// a running one sooner, and how much of a changed one's end is read.
        package var teammatesPerCall = 4
        package var runningTeammateCheckInterval: TimeInterval = 10
        package var idleTeammateCheckInterval: TimeInterval = 30
        package var teammateTailBytes = 64 << 10
        /// A teammate whose launch is not loaded joins the list only when
        /// its transcript changed this recently: one whose Claude Code
        /// stopped mid-turn leaves a transcript that never ends.
        package var foundTeammateQuiet: TimeInterval = 30 * 60
        package var commandCandidateSettle: TimeInterval = 20
        package var commandCandidates = 16
        package var commandSearchBudget = 8 << 20
        package var commandSearchChunk = 256 << 10
        package var commandSearchBytesPerCall = 1 << 20
        package var commandSearchLineCap = 8 << 20
        /// Waits after a failed look at a journal, one per failure; the
        /// last repeats.
        package var backoff: [TimeInterval] = [2, 4, 8, 16, 30]
    }

    /// One Workflow journal and what it showed.
    private struct FollowedJournal {
        var follower: WorkflowJournalFollower
        var journal = ClaudeWorkflowJournal()
        /// What shows: the journal as of the last time it was read to its
        /// end, so counts never climb through a first read.
        var progress: ChatWorkflowProgress?
        /// The call that last looked at it.
        var lastLook = 0
        var failures = 0
        var nextLook: Date?
        /// Read to its end after the Workflow ended: nothing more comes.
        var isSettled = false
        /// Too large, or the Host refuses it: not looked at again.
        var isUnreadable = false
    }

    /// One running Claude Workflow's end-of-run state file
    /// (`<session>/workflows/<runId>.json`), written only when the run ends.
    private struct FollowedWorkflowRunEnd {
        let path: String
        var launchedAt: Date?
        var lastLook = 0
        var failures = 0
        var nextLook: Date?
        var isUnreadable = false
        var firstSeenAt: Date?
        var settledEvidence: ChatBackgroundWorkEvidence?
    }

    /// One running Claude Code background command's output file
    /// (`<tasks>/<task id>.output`), which the command writes as it runs.
    private struct FollowedCommandOutput {
        let path: String
        var lastLook = 0
        var failures = 0
        var nextLook: Date?
        var isUnreadable = false
        /// When the Host last wrote the file, as of the last look.
        var lastSeenAt: Date?
    }

    /// One Claude Code teammate under `<session>/subagents/`, followed in
    /// its own transcript.
    private struct FollowedTeammate {
        let name: String
        let title: String?
        /// When its meta file was written, as it was spawned.
        let spawnedAt: Date?
        let path: String
        var size: UInt64?
        var turn: ClaudeTeammateTurn?
        /// When the Host last wrote its transcript, as of the last look.
        var lastSeenAt: Date?
        var lastLook = 0
        var failures = 0
        var nextLook: Date?
        var isUnreadable = false
    }

    private enum CommandSearch {
        case listing
        case settling(folder: String, open: [String: String], since: Date)
        case scanning(ClaudeBackgroundCommandScan)
        case done
    }

    /// One request for older history, across the calls that read its pages.
    private struct OlderSearch {
        var pageLength: Int
        /// What a bounded automatic request may still read.
        var allowance: Int?
        var seeksPrompt = false
    }

    package let reference: ConversationReference
    package let cacheKey: ChatCacheKey
    private let files: ChatHostFiles
    private let cache: any ChatTranscriptCache
    private let adapter: ChatTranscriptAdapter
    private let now: @Sendable () -> Date
    /// How often entries that keep changing are saved.
    private let saveInterval: TimeInterval = 10

    /// Where the Agent runs and was launched, which Claude files sessions
    /// under, and the newest directory the transcript says it moved to.
    private var directories: [String] = []
    private var relocatedDirectory: String?
    private var source: (any ChatTranscriptSource)?
    private var reducer: (any ChatTranscriptReducer)?
    /// True while `.following` is confirmed against `cached` without having
    /// downloaded and reduced the tail window yet.
    private var isCacheBacked = false
    /// A transcript was followed: one missing now has gone, not yet to come.
    private var hasFollowed = false
    private var hasAttemptedLocate = false
    private var nextGrokStoreLook: Date?
    /// What herdr reported the Agent doing when a search of every Claude
    /// project directory last looked for the new conversation's file. It
    /// comes with a prompt, under a directory the Agent reports, so until
    /// the Agent does something else, looking there is enough.
    private var newConversationActivity: ChatAgentActivity?
    private var continuationSearchActivity: ChatAgentActivity?
    /// The last open's word that a delivered message went unrecorded.
    /// Claude Code writes a message as it takes it, so a session that lost
    /// one saves nothing, and is not a new conversation still to start.
    private var lostAMessage = false
    /// Set by `open` when unconfirmed Composer sends require `recordedPrompts`
    /// from a live tail read.
    private var requiresLiveBody = false
    /// The document last restored or saved. Its entries older than the
    /// live window show above it once the window reaches what it covers.
    private var cached: ChatCacheDocument?
    /// The line before the window is too long to page past.
    private var olderUnreadable = false
    private var historyBase: HistoryBase?
    /// The request for older history still reading, between its pages.
    private var olderSearch: OlderSearch?
    private var context = ChatProjectionContext()
    private var needsProjection = false
    private var snapshot = ChatConversationSnapshot()
    private var nextEntriesVersion: UInt64 = 0
    private var lastSave: (revision: Int, date: Date)?
    private var lastSavedArtifacts: [ChatArtifact]?
    private var turnSwarms: [ChatEntryID: ChatTurnSwarm.Shown] = [:]
    private var codexRoot: String?
    private let artifactDirectoryLimits = ChatArtifactDirectoryFollower.Limits()
    private var artifactDirectoryFollower = ChatArtifactDirectoryFollower()
    private var restoredDirectoryArtifacts: [ChatArtifact]?
    private let claudeArtifactBackscanLimits = ClaudeArtifactBackscan.Limits()
    private var claudeArtifactBackscan = ClaudeArtifactBackscan()
    private var backscannedArtifacts: [ChatArtifact] = []
    private var artifactScanCoverageStart: UInt64?
    private let workflowLimits: WorkflowLimits
    /// Journals by the Workflow's id, for the Workflows the transcript
    /// lists.
    private var journals: [String: FollowedJournal] = [:]
    private var journalCalls = 0
    private var workflowRunEnds: [String: FollowedWorkflowRunEnd] = [:]
    private var workflowRunEndCalls = 0
    private var commandOutputs: [String: FollowedCommandOutput] = [:]
    private var commandOutputCalls = 0
    /// The `subagents/` folder the teammates below are in.
    private var teammateFolder: String?
    /// Teammates by agent id, and the named agents whose meta names none.
    private var teammates: [String: FollowedTeammate] = [:]
    private var notTeammates: Set<String> = []
    private var teammatesListedAt: Date?
    private var teammateCalls = 0
    /// Teammates the Host showed running that no loaded record launched,
    /// by agent id, carried into every projection like saved work.
    private var foundTeammates: [String: ChatBackgroundWorkItem] = [:]
    private var commandSearchPath: String?
    private var commandSearch = CommandSearch.listing
    private var commandSearchFailures = 0
    private var commandSearchNextLook: Date?
    private var foundCommands: [String: ChatBackgroundWorkItem] = [:]
    private let agyBackgroundWorkLimits: AgyBackgroundWorkFollower.Limits
    private var agyBackgroundWork = AgyBackgroundWorkFollower()
    private struct PeekedConversation {
        let path: String
        var follower: TranscriptFollower
        var reducer: any ChatTranscriptReducer
        var cachedTranscript: ChatTranscript?
        var cachedIsWorking: Bool?
        var earlierUnreadable = false
        var hasStart = false
    }

    private static let keptMemberPeeks = 8
    private static let startSearchPages = 8

    private var agySwarm = AgySwarmFollower()
    private var agySwarmFold = AgySwarmFold()
    private var agySwarmTranscriptPath: String?
    private var agyMemberPeeks: [PeekedConversation] = []
    private var agySideQuestions = AgySideQuestionFollower()
    private var agySideQuestionWakes = 0
    private var grokSideQuestions = GrokSideQuestionFollower()
    private var ompSideQuestions = OmpSideQuestionFollower()
    private var sideQuestionWakes = 0
    private var claudeAgentPeek: PeekedConversation?
    /// Where the Agent's own program keeps Transcripts, from a check of its process
    /// (ADR 0034): Claude Code's config dir, or Pi's or Oh My Pi's sessions folder.
    /// Nil looks in the Host's default place.
    private var transcriptRoot: String?
    /// Heeler can name an id before the program has written it (ADR 0034).
    private let sessionMayPrecedeItsStore: Bool
    private let startsAwaitingFirstMessage: Bool
    /// The localization entries are worded in now, which a saved document
    /// must match to join live rows (`ChatCacheDocument.localization`).
    private let localization: String
    private var mutationGateOccupied = false
    private var mutationGateWaiters: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []

    package init(
        reference: ConversationReference,
        cacheKey: ChatCacheKey,
        files: ChatHostFiles,
        cache: any ChatTranscriptCache,
        adapter: ChatTranscriptAdapter,
        workflowLimits: WorkflowLimits = WorkflowLimits(),
        agyBackgroundWorkLimits: AgyBackgroundWorkFollower.Limits = AgyBackgroundWorkFollower.Limits(),
        transcriptRoot: String? = nil,
        sessionMayPrecedeItsStore: Bool = false,
        startsAwaitingFirstMessage: Bool = false,
        localization: String = ChatCacheDocument.currentLocalization,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.transcriptRoot = transcriptRoot
        self.sessionMayPrecedeItsStore = sessionMayPrecedeItsStore
        self.startsAwaitingFirstMessage = startsAwaitingFirstMessage
        if startsAwaitingFirstMessage {
            self.snapshot = ChatConversationSnapshot(
                phase: .unavailable(.awaitingFirstMessage(reference.program)))
        }
        self.localization = localization
        self.reference = reference
        self.cacheKey = cacheKey
        self.files = files
        self.cache = cache
        self.adapter = adapter
        self.workflowLimits = workflowLimits
        self.agyBackgroundWorkLimits = agyBackgroundWorkLimits
        self.now = now
    }

    /// Shows what the device kept from an earlier visit, before the Host
    /// answers. A document the current adapter cannot read is discarded. One
    /// worded in another language still shows, since a Saved Chat's
    /// messages live only here, but never joins live rows (`joinedCache`),
    /// so the next save words it anew.
    private static func restoredTranscript(from document: ChatCacheDocument) -> ChatTranscript {
        var transcript = ChatTranscript(
            entries: document.entries, title: document.title,
            needsOlderHistory: !document.reachedStart,
            backgroundWork: document.backgroundWork ?? [], latestPromptOffset: document.latestPromptOffset,
            turns: document.turns ?? [], precedingTurnEnd: document.precedingTurnEnd)
        transcript.model = document.model
        transcript.effort = document.effort
        transcript.permissionMode = document.permissionMode
        transcript.steps = document.steps
        transcript.artifacts = document.artifacts ?? []
        transcript.hasSwarmActivity = document.hasSwarmActivity ?? false
        return transcript
    }

    package func restore() async -> ChatConversationSnapshot {
        guard await acquireMutationGate() else { return snapshot }
        defer { releaseMutationGate() }
        switch await cache.load(cacheKey) {
        case .hit(let saved):
            guard let document = saved.adapterRevision == adapter.revision ? saved : adapter.migrateCache?(saved),
                  document.adapterRevision == adapter.revision else {
                await cache.remove(cacheKey)
                break
            }
            cached = document
            artifactScanCoverageStart = document.artifactScanCoverageStart
            update(mayChangeEntries: true) {
                $0.transcript = Self.restoredTranscript(from: document)
                $0.readOffset = document.coverageEnd
                $0.isFromCache = !document.entries.isEmpty
                $0.olderAwaitsUser = document.olderAwaitsUser ?? false
                $0.older = document.reachedStart ? .reachedStart : .available
            }
        case .miss, .unavailable:
            break
        }
        return snapshot
    }

    /// Finds the transcript and reads its tail, or, for a store read by
    /// query, opens the adapter's source without looking for a file.
    /// `directories` are where the Agent runs and was launched, most
    /// current first. `lostAMessage` says a message delivered to the
    /// Agent went unrecorded past its echo timeout.
    package func open(
        directories: [String], context: ChatProjectionContext, lostAMessage: Bool = false,
        requiresLiveBody: Bool = false
    ) async -> ChatConversationSnapshot {
        guard await acquireMutationGate() else { return snapshot }
        defer { releaseMutationGate() }
        return await openLocked(
            directories: directories, context: context, lostAMessage: lostAMessage,
            requiresLiveBody: requiresLiveBody)
    }

    private func openLocked(
        directories: [String], context: ChatProjectionContext, lostAMessage: Bool = false,
        requiresLiveBody: Bool = false
    ) async -> ChatConversationSnapshot {
        self.directories = directories
        self.lostAMessage = lostAMessage
        self.requiresLiveBody = requiresLiveBody
        setContext(context)
        do {
            if let makeRecordSource = adapter.makeRecordSource {
                if let source = makeRecordSource(reference.sessionID, transcriptRoot) {
                    try await follow(source)
                } else {
                    stop(.unidentifiedSession(reference.program))
                }
            } else if let store = try await grokStore() {
                try await follow(store)
            } else if let preloaded = try await fastLocateCachedFile() {
                try await follow(
                    preloaded.path, preloadedStatus: preloaded.status, preloadedHead: preloaded.head,
                    preloadedAnchor: preloaded.anchor, preloadedAnchorEnd: preloaded.anchorEnd,
                    skims: preloaded.skims, opened: preloaded.opened)
            } else {
                let predicted = try await followPredictedClaudeFile()
                if predicted != .followed {
                    switch try await locate() {
                    case .found(let path):
                        try await follow(path, skims: predicted == .unskimmable ? false : nil)
                    case .unavailable(let reason):
                        stop(reason)
                    }
                }
            }
        } catch let unavailable as ChatSourceUnavailable {
            stop(
                isConversationStillToStart(unavailable.reason)
                    ? .awaitingFirstMessage(reference.program) : unavailable.reason)
        } catch {
            recordFailure(error)
        }
        noteReadProgress()
        projectIfNeeded()
        await locateContinuation(searchesEveryProject: false)
        return snapshot
    }

    package func confine(to root: String) -> Bool {
        guard transcriptRoot == nil || transcriptRoot == root,
            let path = source?.path ?? cached?.transcriptPath, Self.pathIsUnderRoot(path, root: root)
        else { return false }
        transcriptRoot = root
        return true
    }

    /// Reads what the program appended since the last look. Without a
    /// source to follow it changes nothing; the owner opens again.
    package func poll(context: ChatProjectionContext) async -> ChatConversationSnapshot {
        guard await acquireMutationGate() else { return snapshot }
        defer { releaseMutationGate() }
        return await pollLocked(context: context)
    }

    private func pollLocked(context: ChatProjectionContext) async -> ChatConversationSnapshot {
        setContext(context)
        if var source {
            do {
                if isCacheBacked, needsLiveHydrationForCurrentContext {
                    try await hydrateFromCache()
                    update { $0.readFailure = nil }
                    noteReadProgress()
                    projectIfNeeded()
                    return snapshot
                }
                switch try await source.poll(files) {
                case .unchanged:
                    self.source = source
                    if let store = try await grokStoreReplacingTranscript() { try await follow(store) }
                case .appended(let lines):
                    if isCacheBacked {
                        try await hydrateFromCache()
                    } else {
                        self.source = source
                        reducer?.append(lines)
                        needsProjection = true
                    }
                case .reset(let lines, _):
                    try await start(source, lines: lines)
                case .skippedAhead(let lines):
                    try await start(source, lines: lines, keepsOffsets: true)
                case .missing:
                    return await openLocked(
                        directories: directories, context: context, lostAMessage: lostAMessage,
                        requiresLiveBody: requiresLiveBody)
                }
                update { $0.readFailure = nil }
            } catch let unavailable as ChatSourceUnavailable {
                stop(unavailable.reason)
            } catch {
                recordFailure(error)
            }
        }
        noteReadProgress()
        projectIfNeeded()
        await locateContinuation(searchesEveryProject: continuationSearchActivity != context.activity)
        return snapshot
    }

    private func locateContinuation(searchesEveryProject: Bool) async {
        guard reference.program == .claude, case .following = snapshot.phase,
            let linked = snapshot.transcript.links.continuedInSessionID
                .flatMap(reference.program.sessionNaming.sessionID),
            linked != reference.sessionID
        else {
            update { $0.continuation = nil }
            return
        }
        guard snapshot.continuation != linked,
            let found = try? await ClaudeTranscriptLocator(files: files).locate(
                sessionID: linked, directories: claudeDirectories, searchesEveryProject: searchesEveryProject,
                configRoot: transcriptRoot)
        else { return }
        if searchesEveryProject { continuationSearchActivity = context.activity }
        guard case .success = found else {
            update { $0.continuation = nil }
            return
        }
        update { $0.continuation = linked }
    }

    private func noteReadProgress() {
        update {
            $0.hasUnreadRecords = source?.hasUnreadRecords ?? false
            $0.readsFromStart = source?.windowStart == 0
        }
    }

    /// Looks for the transcript again, then reads it: a Codex undo
    /// continues the thread in a new `_<rollout>` file and leaves the one
    /// followed unchanged, so a poll alone would never show the turns
    /// written since (ADR 0024). Follows the new file when the live one
    /// moved, else polls. A search that fails is a read failure, so the
    /// owner can look again. Other programs only poll.
    package func relocate(context: ChatProjectionContext) async -> ChatConversationSnapshot {
        guard await acquireMutationGate() else { return snapshot }
        defer { releaseMutationGate() }
        guard reference.program == .codex, !adapter.readsByQuery, let current = source?.path else {
            return await pollLocked(context: context)
        }
        setContext(context)
        do {
            if case .found(let path) = try await locate(), path != current {
                try await follow(path)
                projectIfNeeded()
                return snapshot
            }
        } catch {
            recordFailure(error)
            projectIfNeeded()
            return snapshot
        }
        return await pollLocked(context: context)
    }

    private func follow(
        _ path: String, preloadedStatus: RemoteFileStatus? = nil, preloadedHead: Data? = nil,
        preloadedAnchor: Data? = nil, preloadedAnchorEnd: UInt64? = nil, skims: Bool? = nil,
        opened: (follower: TranscriptFollower, lines: [ChatLine])? = nil
    ) async throws {
        if try await confirmUnchangedCache(
            path: path, preloadedStatus: preloadedStatus, preloadedHead: preloadedHead,
            preloadedAnchor: preloadedAnchor, preloadedAnchorEnd: preloadedAnchorEnd)
        {
            return
        }
        if let opened {
            try await start(opened.follower, lines: opened.lines)
            return
        }
        var follower = TranscriptFollower(path: path, limits: adapter.limits, identity: adapter.identity, skims: skims)
        if let lines = try await follower.open(
            files, preloadedStatus: preloadedStatus, preloadedHead: preloadedHead)
        {
            try await start(follower, lines: lines)
        } else {
            stop(.notFound(searchedAll: true))
        }
    }

    private enum PredictedOpen {
        case followed
        case absent
        case unskimmable
    }

    private func followPredictedClaudeFile() async throws -> PredictedOpen {
        guard reference.program == .claude, cached?.transcriptPath.isEmpty != false, adapter.limits.skim != nil,
            files.skimTranscript != nil
        else { return .absent }
        if case .unavailable = snapshot.phase { return .absent }
        let sessionID = reference.sessionID
        let paths = try await ClaudeTranscriptLocator(files: files).predictedPaths(
            sessionID: sessionID, directories: claudeDirectories, configRoot: transcriptRoot)
        switch try await TranscriptFollower.openFirstFound(
            files, paths: paths, limits: adapter.limits, identity: adapter.identity,
            probe: ClaudeTranscriptLocator.chainRecordProbe, probeLimit: ClaudeTranscriptLocator.headProbeLimit,
            accepts: { ClaudeTranscriptLocator.headVerdict($0, sessionID: sessionID) == true })
        {
        case .opened(let follower, let lines):
            try await start(follower, lines: lines)
            return .followed
        case .unsupported:
            return .unskimmable
        case .notFound, .unchanged:
            return .absent
        }
    }

    private var claudeDirectories: [String] {
        var candidates = directories
        if let relocatedDirectory {
            candidates.removeAll { $0 == relocatedDirectory }
            candidates.insert(relocatedDirectory, at: 0)
        }
        return candidates
    }

    /// Reads the newest records of `source` and follows it.
    private func follow(_ source: any ChatTranscriptSource) async throws {
        var source = source
        if let lines = try await source.open(files) {
            try await start(source, lines: lines)
        } else {
            stop(isUnstartedGrok ? .awaitingFirstMessage(.grok) : .notFound(searchedAll: true))
        }
    }

    private static let grokStoreLookInterval: TimeInterval = 10

    private var isUnstartedGrok: Bool {
        reference.program == .grok && !hasFollowed && cached == nil && !lostAMessage
    }

    private func grokStore() async throws -> GrokStoreRecordSource? {
        guard reference.program == .grok, files.queryGrokStore != nil else { return nil }
        nextGrokStoreLook = now().addingTimeInterval(Self.grokStoreLookInterval)
        return try await GrokStoreLocator(files: files).locate(
            sessionID: reference.sessionID, configRoot: transcriptRoot
        ).map { GrokStoreRecordSource(session: reference.sessionID, path: $0) }
    }

    private func grokStoreReplacingTranscript() async throws -> GrokStoreRecordSource? {
        guard source is TranscriptFollower, nextGrokStoreLook.map({ now() >= $0 }) ?? true else { return nil }
        return try await grokStore()
    }

    /// Reads one page of history above the oldest line read. A request goes
    /// on, with `older` staying `.loading`, until it brings the opener of a
    /// turn not shown before, the file's head or the saved entries are
    /// reached, or the source has spent the request's search; the owner calls
    /// again for each page. A long turn can span tens of MiB, so each page
    /// shows as it comes and the owner may poll between pages, as what the
    /// Agent writes meanwhile matters more than what it wrote before.
    ///
    /// A request the timeline makes by itself (`automatic`) reads as the
    /// user's does, unless the source bounds it (`automaticOlderSearch`): then
    /// it reads at most that many bytes, and one that reads them all inside a
    /// turn leaves earlier history to the user's requests (`olderAwaitsUser`).
    /// A cancelled read costs the request nothing: the next call reads the
    /// page again.
    package func loadOlder(
        context: ChatProjectionContext, automatic: Bool = false, seeksPrompt: Bool = false
    ) async -> ChatConversationSnapshot {
        guard await acquireMutationGate() else { return snapshot }
        defer { releaseMutationGate() }
        setContext(context)
        if isCacheBacked {
            do {
                try await hydrateFromCache()
                projectIfNeeded()
            } catch let unavailable as ChatSourceUnavailable {
                stop(unavailable.reason)
                return snapshot
            } catch {
                guard !Self.isCancellation(error) else { return snapshot }
                recordFailure(error)
                let message =
                    (error as? TransportError)?.presentation.summary
                    ?? String(localized: "Earlier messages could not be read")
                olderSearch = nil
                update { $0.older = .failed(message) }
                projectIfNeeded()
                return snapshot
            }
        }
        // So the opener compared below can only come from this page.
        projectIfNeeded()
        if olderSearch == nil {
            guard var first = source, first.hasOlder || pendingHistoryBase != nil, !olderUnreadable,
                !((automatic || seeksPrompt) && snapshot.olderAwaitsUser)
            else { return snapshot }
            let allowance: Int?
            if seeksPrompt {
                guard snapshot.seeksLatestPrompt, let bound = first.latestPromptSearch else { return snapshot }
                allowance = bound
            } else {
                allowance = automatic ? first.automaticOlderSearch : nil
            }
            first.beginOlderSearch()
            source = first
            historyBase?.follower.beginOlderSearch()
            // Each page projects everything loaded again, so a long search
            // reads larger pages.
            olderSearch = OlderSearch(
                pageLength: first.olderPageLengths.first, allowance: allowance, seeksPrompt: seeksPrompt)
            update { $0.older = .loading }
        }
        guard var source, var search = olderSearch else { return snapshot }
        let oldestOpener = snapshot.transcript.turns.first?.firstEntryID
        // A bounded request's pages read no more than their length, so this
        // counts every byte, the lines page boundaries cut and read again
        // included.
        let limit = search.allowance.map { min(search.pageLength, $0) }
        search.allowance = search.allowance.map { $0 - (limit ?? 0) }
        do {
            if !source.hasOlder, let base = pendingHistoryBase {
                try await loadHistoryBase(base, length: limit ?? search.pageLength, limit: limit)
            } else {
                switch try await source.loadOlder(files, length: limit ?? search.pageLength, limit: limit) {
                case .lines(let lines):
                    self.source = source
                    reducer?.prepend(lines)
                case .headReached:
                    self.source = source
                case .unreadable:
                    olderUnreadable = true
                case .beyondLimit:
                    // A line longer than this page; the next is larger.
                    break
                case .missing, .rewritten:
                    endOlderSearch()
                    return await openLocked(
                        directories: directories, context: context, lostAMessage: lostAMessage,
                        requiresLiveBody: requiresLiveBody)
                }
            }
            needsProjection = true
            update { $0.readFailure = nil }
        } catch let unavailable as ChatSourceUnavailable {
            stop(unavailable.reason)
            return snapshot
        } catch {
            guard !Self.isCancellation(error) else { return snapshot }
            recordFailure(error)
            let message =
                (error as? TransportError)?.presentation.summary
                ?? String(localized: "Earlier messages could not be read")
            olderSearch = nil
            update { $0.older = .failed(message) }
            projectIfNeeded()
            return snapshot
        }
        search.pageLength = min(search.pageLength * 2, source.olderPageLengths.maximum)
        olderSearch = search
        projectIfNeeded()
        // Reopened, the window starts over at the tail below the saved rows
        // it reads again. Those bring nothing new, so they spend no search.
        if let current = self.source, joinedCache(windowStart: current.windowStart ?? current.readOffset) != nil {
            self.source?.beginOlderSearch()
        }
        let reachedGoal =
            search.seeksPrompt
            ? snapshot.transcript.holdsDirectPrompt
            : snapshot.transcript.turns.first?.firstEntryID != oldestOpener
        if reachedGoal {
            update { $0.olderAwaitsUser = false }
            endOlderSearch()
        } else if snapshot.older == .reachedStart || olderUnreadable
            || (self.source?.hasOlder != true && pendingHistoryBase == nil)
        {
            endOlderSearch()
        } else if olderSearchExhausted {
            if search.seeksPrompt { update { $0.olderAwaitsUser = true } }
            endOlderSearch()
        } else if search.allowance == 0 {
            // Further pages would only grow the turn's run of steps.
            update { $0.olderAwaitsUser = true }
            endOlderSearch()
        }
        return snapshot
    }

    private struct HistoryBase {
        let rolloutID: String
        let firstLine: ChatLine
        var follower: TranscriptFollower
    }

    private var pendingHistoryBase: CodexHistoryBase? {
        (reducer as? CodexRolloutReducer)?.pendingHistoryBase
    }

    private var olderSearchExhausted: Bool {
        guard let source else { return true }
        guard !source.hasOlder, let historyBase else { return source.olderSearchExhausted }
        return historyBase.follower.olderSearchExhausted
    }

    private func loadHistoryBase(_ base: CodexHistoryBase, length: Int, limit: Int?) async throws {
        guard var codex = reducer as? CodexRolloutReducer else { return }
        if historyBase?.rolloutID != base.baseRolloutID {
            historyBase = try await openHistoryBase(base)
        }
        var lines: [ChatLine] = []
        if var opened = historyBase {
            switch try await opened.follower.loadOlder(files, length: length, limit: limit) {
            case .lines(let page):
                historyBase = opened
                lines = page
            case .beyondLimit:
                return
            case .headReached, .unreadable, .missing, .rewritten:
                break
            }
        }
        codex.setBaseSegment(
            rolloutID: base.baseRolloutID, path: historyBase?.follower.path ?? "", lines: lines,
            firstLine: historyBase?.firstLine)
        reducer = codex
    }

    private func openHistoryBase(_ base: CodexHistoryBase) async throws -> HistoryBase? {
        guard let livePath = source?.path,
            let root = codexRoot ?? CodexTranscriptLocator.root(ofRolloutPath: livePath),
            let path = try await CodexTranscriptLocator(files: files, now: now).path(
                ofRollout: base.baseRolloutID, root: root),
            case .line(let head)? = try await files.firstLine(of: path, initialBytes: 64 << 10, limit: 1 << 20)
        else { return nil }
        var follower = TranscriptFollower.reading(path, before: base.endByteOffset, limits: adapter.limits)
        follower.beginOlderSearch()
        return HistoryBase(
            rolloutID: base.baseRolloutID, firstLine: ChatLine(offset: 0, data: head), follower: follower)
    }

    private func endOlderSearch() {
        olderSearch = nil
        update { if $0.older == .loading { $0.older = .available } }
    }

    /// Projects again without reading, for a change only the context
    /// carries: the Agent's activity decides whether a tool is still running.
    package func reproject(context: ChatProjectionContext) -> ChatConversationSnapshot {
        setContext(context)
        projectIfNeeded()
        return snapshot
    }

    package func keepTurnSwarms(_ shown: [ChatEntryID: ChatTurnSwarm.Shown]) {
        guard turnSwarms != shown else { return }
        turnSwarms = shown
        lastSave = nil
    }

    private func savedTurns(_ turns: [ChatTurn]) -> [ChatTurn] {
        guard !turnSwarms.isEmpty else { return turns }
        return turns.map { turn in
            guard let shown = turnSwarms[turn.firstEntryID] else { return turn }
            var turn = turn
            turn.swarm?.shown = shown
            return turn
        }
    }

    /// Saves what shows, at most once per save interval unless `force`.
    package func save(force: Bool = false) async {
        guard await acquireMutationGate() else { return }
        defer { releaseMutationGate() }
        var entries = snapshot.transcript.recordedEntries
        var turns = snapshot.transcript.turns
        let codex = reducer as? CodexRolloutReducer
        if let codex, codex.holdsHistoryBase {
            entries.removeAll { codex.isInHistoryBase($0.id) }
            turns.removeAll { codex.isInHistoryBase($0.firstEntryID) }
        }
        guard case .following(let path) = snapshot.phase, let source,
            let head = source.head, !entries.isEmpty
        else { return }
        let date = now()
        let windowStart = source.windowStart ?? source.readOffset
        let joined = joinedCache(windowStart: windowStart)
        let coverageStart = joined.map { min($0.coverageStart, windowStart) } ?? windowStart
        let transcript = snapshot.transcript
        let mergedArtifacts = ChatArtifactMerger.merge(
            transcript: transcript.artifacts,
            earlier: backscannedArtifacts,
            directory: restoredDirectoryArtifacts ?? artifactDirectoryFollower.currentResult.items)
        if let lastSave {
            if lastSave.revision == snapshot.revision, lastSavedArtifacts == mergedArtifacts { return }
            if !force, date.timeIntervalSince(lastSave.date) < saveInterval { return }
        }
        let continuesHistoryBase = codex?.holdsHistoryBase == true || codex?.pendingHistoryBase != nil
        let reachedStart = (joined?.reachedStart ?? (windowStart == 0 && !continuesHistoryBase)) || olderUnreadable
        let savedArtifactScanCoverage = reachedStart ? 0 : min(artifactScanCoverageStart ?? windowStart, windowStart)
        let hadTransientState =
            !transcript.unrecordedEntryIDs.isEmpty
            || !transcript.pendingRequests.isEmpty
            || !transcript.openTurnBackgroundCommands.isEmpty
            || transcript.links.continuedInSessionID != nil
            || snapshot.hasUnreadRecords
        let document = ChatCacheDocument(
            key: cacheKey, adapterRevision: adapter.revision, transcriptPath: path, head: head,
            coverageStart: coverageStart, coverageEnd: source.readOffset,
            reachedStart: reachedStart,
            title: transcript.title, entries: entries, savedAt: date,
            backgroundWork: transcript.savedBackgroundWork.filter { item in
                item.taskID.flatMap { foundTeammates[$0] }?.id != item.id
            },
            steps: transcript.steps,
            latestPromptOffset: transcript.latestPromptOffset, turns: savedTurns(turns),
            precedingTurnEnd: codex?.holdsHistoryBase == true ? nil : transcript.precedingTurnEnd,
            model: transcript.model,
            effort: transcript.effort, permissionMode: transcript.permissionMode,
            tailAnchor: source.savedTailAnchor, hadTransientState: hadTransientState,
            olderAwaitsUser: snapshot.olderAwaitsUser ? true : nil,
            artifacts: mergedArtifacts,
            artifactScanCoverageStart: savedArtifactScanCoverage,
            hasSwarmActivity: transcript.hasSwarmActivity ? true : nil,
            localization: localization)
        await cache.save(document)
        cached = document
        lastSave = (snapshot.revision, date)
        lastSavedArtifacts = mergedArtifacts
    }

    // MARK: Workflows

    /// Reads the journals of the Workflows the transcript lists, a few per
    /// call and within a budget, and returns what each shows by the
    /// Workflow's id. Only while the transcript itself reads: a journal
    /// adds nothing to work Chat cannot see. Never throws and never changes
    /// the snapshot, so a journal that cannot be read only stops showing
    /// progress.
    package func followWorkflows() async -> [String: ChatWorkflowProgress] {
        guard case .following = snapshot.phase, !snapshot.isFromCache, snapshot.readFailure == nil else {
            return workflowProgress
        }
        var listed: [String: String] = [:]
        for item in snapshot.transcript.listedBackgroundWork where item.kind == .workflow {
            if let path = item.journalPath { listed[item.id] = path }
        }
        journals = journals.filter { listed[$0.key] == $0.value.follower.path }
        for (id, path) in listed where journals[id] == nil {
            journals[id] = FollowedJournal(follower: WorkflowJournalFollower(path: path, limits: workflowLimits.follower))
        }
        let running = Set(snapshot.transcript.listedBackgroundWork.filter { $0.state == .running }.map(\.id))
        journalCalls += 1
        let date = now()
        let due = journals
            .filter { !$0.value.isSettled && !$0.value.isUnreadable && $0.value.nextLook.map { date >= $0 } ?? true }
            .sorted { ($0.value.lastLook, $0.key) < ($1.value.lastLook, $1.key) }
            .prefix(workflowLimits.journalsPerCall)
        var budget = workflowLimits.callBudget
        for (id, var followed) in due where budget > 0 {
            followed.lastLook = journalCalls
            var follower = followed.follower
            let before = follower.readOffset
            do {
                let change = try await follower.poll(files, budget: min(budget, workflowLimits.journalBudget))
                budget -= Int(follower.readOffset >= before ? follower.readOffset - before : follower.readOffset)
                followed.follower = follower
                switch change {
                case .unchanged:
                    break
                case .appended(let lines):
                    followed.journal.apply(lines)
                case .restarted(let lines):
                    followed.journal = ClaudeWorkflowJournal()
                    followed.journal.apply(lines)
                case .missing:
                    // Whatever showed stays, and ages toward stale.
                    backOff(&followed, at: date)
                    journals[id] = followed
                    continue
                case .tooLarge:
                    followed.isUnreadable = true
                }
                followed.failures = 0
                followed.nextLook = nil
                if follower.isCaughtUp {
                    followed.progress = followed.journal.progress(
                        updatedAt: follower.modificationTime.map { Date(timeIntervalSince1970: TimeInterval($0)) })
                    // One last read to its end after the Workflow ended.
                    if !running.contains(id) { followed.isSettled = true }
                }
            } catch {
                if Self.isCancellation(error) { return workflowProgress }
                if case .hostFileUnreadable? = error as? TransportError {
                    followed.isUnreadable = true
                } else {
                    backOff(&followed, at: date)
                }
            }
            journals[id] = followed
        }
        return workflowProgress
    }

    private var workflowProgress: [String: ChatWorkflowProgress] {
        journals.compactMapValues(\.progress)
    }

    private func backOff(_ followed: inout FollowedJournal, at date: Date) {
        let delays = workflowLimits.backoff
        let delay = delays.isEmpty ? 0 : delays[min(followed.failures, delays.count - 1)]
        followed.failures += 1
        followed.nextLook = date.addingTimeInterval(delay)
    }

    /// Checks `<session>/workflows/<runId>.json` for running Claude Code
    /// Workflows so a run that ended without a matched `<task-notification>`
    /// retires once its run file settles.
    package func followClaudeWorkflowEnds() async -> [String: ChatBackgroundWorkEvidence] {
        guard reference.program == .claude else { return [:] }
        guard case .following = snapshot.phase, !snapshot.isFromCache, snapshot.readFailure == nil else {
            return claudeWorkflowEndEvidence
        }
        var running: [String: (path: String, launchedAt: Date?)] = [:]
        for item in snapshot.transcript.listedBackgroundWork
        where item.kind == .workflow && item.state == .running {
            guard let journalPath = item.journalPath,
                let runFile = ClaudeTranscriptLocation.workflowRunFile(forJournalPath: journalPath)
            else { continue }
            running[item.id] = (runFile, item.launchedAt)
        }
        workflowRunEnds = workflowRunEnds.filter { running[$0.key]?.path == $0.value.path }
        guard !running.isEmpty else { return [:] }
        for (id, entry) in running {
            if var existing = workflowRunEnds[id] {
                existing.launchedAt = entry.launchedAt
                workflowRunEnds[id] = existing
            } else {
                workflowRunEnds[id] = FollowedWorkflowRunEnd(path: entry.path, launchedAt: entry.launchedAt)
            }
        }
        workflowRunEndCalls += 1
        let date = now()
        let due = workflowRunEnds
            .filter {
                $0.value.settledEvidence == nil
                    && !$0.value.isUnreadable
                    && ($0.value.nextLook.map { date >= $0 } ?? true)
            }
            .sorted { ($0.value.lastLook, $0.key) < ($1.value.lastLook, $1.key) }
            .prefix(workflowLimits.journalsPerCall)
        for (id, var followed) in due {
            followed.lastLook = workflowRunEndCalls
            do {
                guard let status = try await files.status(followed.path) else {
                    followed.failures = 0
                    followed.firstSeenAt = nil
                    followed.nextLook = date.addingTimeInterval(workflowLimits.runEndCheckInterval)
                    workflowRunEnds[id] = followed
                    continue
                }
                followed.failures = 0
                let seenAt = followed.firstSeenAt ?? date
                followed.firstSeenAt = seenAt
                if date.timeIntervalSince(seenAt) >= workflowLimits.runEndSettle {
                    let endedState = await resolvedWorkflowRunState(id: id, path: followed.path)
                    let mtimeDate = status.modificationTime.map { Date(timeIntervalSince1970: TimeInterval($0)) }
                    let rawEndedAt = mtimeDate ?? seenAt
                    let endedAt = followed.launchedAt.map { max($0, rawEndedAt) } ?? rawEndedAt
                    followed.settledEvidence = ChatBackgroundWorkEvidence(endedState: endedState, endedAt: endedAt)
                    followed.nextLook = nil
                } else {
                    followed.nextLook = seenAt.addingTimeInterval(workflowLimits.runEndSettle)
                }
            } catch {
                if Self.isCancellation(error) { return claudeWorkflowEndEvidence }
                if case .hostFileUnreadable? = error as? TransportError {
                    followed.isUnreadable = true
                } else {
                    let delays = workflowLimits.backoff
                    let delay = delays.isEmpty ? 0 : delays[min(followed.failures, delays.count - 1)]
                    followed.failures += 1
                    followed.nextLook = date.addingTimeInterval(delay)
                }
            }
            workflowRunEnds[id] = followed
        }
        return claudeWorkflowEndEvidence
    }

    private var claudeWorkflowEndEvidence: [String: ChatBackgroundWorkEvidence] {
        workflowRunEnds.compactMapValues(\.settledEvidence)
    }

    private func resolvedWorkflowRunState(id: String, path: String) async -> ChatBackgroundWorkItem.State {
        struct RunStatusPayload: Decodable {
            var status: String?
        }
        if let slice = try? await files.read(RemoteFileRange(path: path, offset: 0, maxBytes: 16 << 10)),
            let payload = try? JSONDecoder().decode(RunStatusPayload.self, from: slice.data),
            let rawStatus = payload.status?.lowercased()
        {
            switch rawStatus {
            case "failed", "error":
                return .failed
            case "stopped", "killed", "cancelled", "canceled":
                return .stopped
            case "completed", "succeeded", "done":
                return .completed
            default:
                break
            }
        }
        if let agents = journals[id]?.journal.agents, !agents.isEmpty {
            if agents.contains(where: { $0.state == .running }) { return .stopped }
            if agents.contains(where: { $0.state == .failed }) { return .failed }
        }
        return .completed
    }

    /// Stats the output files of running Claude Code background commands, a
    /// few a call and each at most once an interval, so one that still
    /// writes shows when it last did. The command's end comes from the
    /// transcript; nothing is read from the file.
    package func followClaudeCommandOutputs() async -> [String: ChatBackgroundWorkEvidence] {
        guard reference.program == .claude else { return [:] }
        guard case .following = snapshot.phase, !snapshot.isFromCache, snapshot.readFailure == nil else {
            return claudeCommandOutputEvidence
        }
        var running: [String: String] = [:]
        for item in snapshot.transcript.listedBackgroundWork
        where item.kind == .command && item.state == .running {
            guard let path = item.outputPath, RemoteFilePath.isAcceptable(path) else { continue }
            running[item.id] = path
        }
        commandOutputs = commandOutputs.filter { running[$0.key] == $0.value.path }
        guard !running.isEmpty else { return [:] }
        for (id, path) in running where commandOutputs[id] == nil {
            commandOutputs[id] = FollowedCommandOutput(path: path)
        }
        commandOutputCalls += 1
        let date = now()
        let due = commandOutputs
            .filter { !$0.value.isUnreadable && ($0.value.nextLook.map { date >= $0 } ?? true) }
            .sorted { ($0.value.lastLook, $0.key) < ($1.value.lastLook, $1.key) }
            .prefix(workflowLimits.commandOutputsPerCall)
        for (id, var followed) in due {
            followed.lastLook = commandOutputCalls
            do {
                if let status = try await files.status(followed.path) {
                    followed.failures = 0
                    followed.nextLook = date.addingTimeInterval(workflowLimits.commandOutputCheckInterval)
                    let writtenAt = status.modificationTime.map { Date(timeIntervalSince1970: TimeInterval($0)) }
                    followed.lastSeenAt = [followed.lastSeenAt, writtenAt].compactMap(\.self).max()
                } else {
                    backOff(&followed.failures, &followed.nextLook, at: date)
                }
            } catch {
                if Self.isCancellation(error) { return claudeCommandOutputEvidence }
                if case .hostFileUnreadable? = error as? TransportError {
                    followed.isUnreadable = true
                } else {
                    backOff(&followed.failures, &followed.nextLook, at: date)
                }
            }
            commandOutputs[id] = followed
        }
        return claudeCommandOutputEvidence
    }

    /// Follows the session's teammates in their own transcripts under
    /// `<session>/subagents/`, which say when a turn ends before the lead's
    /// transcript does, and when another teammate's message starts one,
    /// which it never records. Lists the folder now and then, reads a new
    /// teammate's meta once, and stats a few transcripts a call, reading the
    /// end of one that grew. A teammate the Host shows running that no
    /// loaded record launched joins the transcript's Background Work.
    package func followClaudeTeammates() async -> [String: ChatBackgroundWorkEvidence] {
        guard reference.program == .claude else { return [:] }
        guard case .following(let path) = snapshot.phase, !snapshot.isFromCache, snapshot.readFailure == nil,
            let folder = ClaudeTranscriptLocation.subagentsDirectory(transcriptPath: path)
        else { return claudeTeammateEvidence }
        if folder != teammateFolder {
            teammateFolder = folder
            teammates = [:]
            notTeammates = []
            teammatesListedAt = nil
            foundTeammates = [:]
        }
        let date = now()
        if teammatesListedAt.map({ date.timeIntervalSince($0) >= workflowLimits.teammateListInterval }) ?? true {
            do {
                try await listTeammates(in: folder, at: date)
            } catch {
                if Self.isCancellation(error) { return claudeTeammateEvidence }
                teammatesListedAt = date
            }
        }
        teammateCalls += 1
        let due = teammates
            .filter { !$0.value.isUnreadable && ($0.value.nextLook.map { date >= $0 } ?? true) }
            .sorted { ($0.value.lastLook, $0.key) < ($1.value.lastLook, $1.key) }
            .prefix(workflowLimits.teammatesPerCall)
        for (id, var followed) in due {
            followed.lastLook = teammateCalls
            do {
                if let status = try await files.status(followed.path), let size = status.size {
                    followed.failures = 0
                    if size != followed.size {
                        let tail = UInt64(workflowLimits.teammateTailBytes)
                        let start = size > tail ? size - tail : 0
                        let slice = try await files.read(
                            RemoteFileRange(path: followed.path, offset: start, maxBytes: Int(size - start)))
                        followed.size = size
                        if let turn = ClaudeTeammateTurn.latest(in: slice.data, startsAtFileStart: start == 0) {
                            // A tail that missed the prompt keeps the start an
                            // earlier look read.
                            let keepsStart =
                                if case .running(nil) = turn, case .running(_?)? = followed.turn { true } else { false }
                            if !keepsStart { followed.turn = turn }
                        }
                    }
                    let writtenAt = status.modificationTime.map { Date(timeIntervalSince1970: TimeInterval($0)) }
                    followed.lastSeenAt = [followed.lastSeenAt, writtenAt].compactMap(\.self).max()
                    let isRunning = if case .running? = followed.turn { true } else { false }
                    followed.nextLook = date.addingTimeInterval(
                        isRunning
                            ? workflowLimits.runningTeammateCheckInterval : workflowLimits.idleTeammateCheckInterval)
                } else {
                    backOff(&followed.failures, &followed.nextLook, at: date)
                }
            } catch {
                if Self.isCancellation(error) { return claudeTeammateEvidence }
                if case .hostFileUnreadable? = error as? TransportError {
                    followed.isUnreadable = true
                } else {
                    backOff(&followed.failures, &followed.nextLook, at: date)
                }
            }
            teammates[id] = followed
        }
        addFoundTeammates(at: date)
        return claudeTeammateEvidence
    }

    /// Lists `folder` for named agents' meta files and reads a few new ones
    /// a call, keeping the teammates. The folder is listed again once every
    /// meta it names has been read and the interval has passed.
    private func listTeammates(in folder: String, at date: Date) async throws {
        guard
            let listing = try await files.list(
                RemoteFileListingRequest(directory: folder, kinds: [.regular], nameSuffixes: [".meta.json"]))
        else {
            teammatesListedAt = date
            return
        }
        var unread = 0
        for entry in listing.entries {
            guard let agentID = ClaudeTeammateFiles.agentID(metaFileName: entry.name),
                teammates[agentID] == nil, !notTeammates.contains(agentID)
            else { continue }
            guard unread < workflowLimits.teammateMetasPerCall else {
                unread += 1
                continue
            }
            unread += 1
            let slice = try await files.read(
                RemoteFileRange(path: RemoteFilePath.join(folder, entry.name), offset: 0, maxBytes: 16 << 10))
            guard let meta = ClaudeTeammateFiles.teammate(meta: slice.data) else {
                notTeammates.insert(agentID)
                continue
            }
            teammates[agentID] = FollowedTeammate(
                name: meta.name, title: meta.description,
                spawnedAt: entry.status.modificationTime.map { Date(timeIntervalSince1970: TimeInterval($0)) },
                path: RemoteFilePath.join(folder, "agent-\(agentID).jsonl"))
        }
        if unread <= workflowLimits.teammateMetasPerCall { teammatesListedAt = date }
    }

    /// Adds each teammate the Host shows running that the transcript has no
    /// row for: its launch is above the window, and no saved conversation
    /// carried it. A conversation read from its start launched all of its.
    private func addFoundTeammates(at date: Date) {
        guard let source, (source.windowStart ?? source.readOffset) > 0 else { return }
        let known = Set(snapshot.transcript.backgroundWork.compactMap { $0.kind == .teammate ? $0.taskID : nil })
        var found: [ChatBackgroundWorkItem] = []
        for (agentID, followed) in teammates.sorted(by: { $0.key < $1.key })
        where foundTeammates[agentID] == nil && !known.contains(agentID) {
            guard case .running(let since)? = followed.turn, let seenAt = followed.lastSeenAt,
                date.timeIntervalSince(seenAt) <= workflowLimits.foundTeammateQuiet
            else { continue }
            var item = ChatBackgroundWorkItem(
                id: "teammate:\(agentID)", kind: .teammate,
                title: followed.title ?? String(localized: "Teammate @\(followed.name)"), subtitle: followed.name,
                launchOffset: 0, launchedAt: since ?? followed.spawnedAt)
            item.taskID = agentID
            foundTeammates[agentID] = item
            found.append(item)
        }
        guard !found.isEmpty else { return }
        let windowStart = source.windowStart ?? source.readOffset
        update { $0.transcript.carryBackgroundWork(found, launchedBefore: windowStart, latestPromptOffset: nil) }
    }

    package func followClaudeBackgroundCommands() async {
        guard reference.program == .claude, case .following(let path) = snapshot.phase, !snapshot.isFromCache,
            snapshot.readFailure == nil, let windowStart = source?.windowStart, windowStart > 0
        else { return }
        if path != commandSearchPath {
            commandSearchPath = path
            commandSearch = .listing
            commandSearchFailures = 0
            commandSearchNextLook = nil
            foundCommands = [:]
        }
        let date = now()
        if let next = commandSearchNextLook, date < next { return }
        do {
            switch commandSearch {
            case .listing:
                guard let folder = try await claudeTaskFolder(transcriptPath: path) else {
                    commandSearch = .done
                    return
                }
                let open = try await openCommandOutputs(in: folder)
                commandSearch = open.isEmpty ? .done : .settling(folder: folder, open: open, since: date)
            case .settling(let folder, let open, let since):
                guard date.timeIntervalSince(since) >= workflowLimits.commandCandidateSettle else { return }
                let stillOpen = try await openCommandOutputs(in: folder).filter { open[$0.key] != nil }
                commandSearch =
                    stillOpen.isEmpty
                    ? .done : .scanning(ClaudeBackgroundCommandScan(open: stillOpen, windowStart: windowStart))
            case .scanning(var scan):
                guard try await continueCommandScan(&scan, path: path) else {
                    commandSearch = .done
                    return
                }
                if scan.isFinished(budget: workflowLimits.commandSearchBudget) {
                    commandSearch = .done
                    addFoundCommands(scan.search.results)
                } else {
                    commandSearch = .scanning(scan)
                }
            case .done:
                return
            }
            commandSearchFailures = 0
            commandSearchNextLook = nil
        } catch {
            if Self.isCancellation(error) { return }
            if case .hostFileUnreadable? = error as? TransportError {
                commandSearch = .done
            } else {
                backOff(&commandSearchFailures, &commandSearchNextLook, at: date)
            }
        }
    }

    private func claudeTaskFolder(transcriptPath: String) async throws -> String? {
        for item in snapshot.transcript.backgroundWork where item.kind == .command {
            guard let outputPath = item.outputPath, let slash = outputPath.lastIndex(of: "/") else { continue }
            return String(outputPath[..<slash])
        }
        return try await (files.claudeTaskRoots ?? ClaudeTaskRoots()).folder(transcriptPath: transcriptPath, files: files)
    }

    private func scanCommands(_ request: HostCommandScan.Request) async throws -> HostCommandScan.Answer? {
        guard let scan = files.scanCommands else { return nil }
        do {
            return try await scan(request)
        } catch TransportError.hostFeatureUnavailable {
            return nil
        } catch HostCommandScan.Failure.unusable {
            return nil
        }
    }

    private func openCommandOutputs(in folder: String) async throws -> [String: String] {
        let suffix = ".output"
        let known = Set(snapshot.transcript.backgroundWork.compactMap(\.taskID))
        let request = HostCommandScan.Request.outputs(
            folder: folder, known: known.filter(ClaudeTranscriptLocation.isSafeComponent).sorted(),
            limit: workflowLimits.commandCandidates, tailLength: ClaudeTaskOutputEnd.tailLength)
        if case .outputs(let outputs)? = try await scanCommands(request) {
            return outputs.reduce(into: [:]) { open, output in
                guard output.size == 0 || ClaudeTaskOutputEnd(tail: output.tail) == .open else { return }
                open[output.taskID] = RemoteFilePath.join(folder, output.taskID + suffix)
            }
        }
        guard
            let listing = try await files.list(
                RemoteFileListingRequest(directory: folder, kinds: [.regular], namePrefix: "b", nameSuffixes: [suffix]))
        else { return [:] }
        let candidates = listing.entries
            .filter { entry in
                let taskID = String(entry.name.dropLast(suffix.count))
                return ClaudeTranscriptLocation.isSafeComponent(taskID) && !known.contains(taskID)
            }
            .sorted { ($0.status.modificationTime ?? 0, $0.name) > ($1.status.modificationTime ?? 0, $1.name) }
            .prefix(workflowLimits.commandCandidates)
        var open: [String: String] = [:]
        for entry in candidates {
            let path = RemoteFilePath.join(folder, entry.name)
            let size = entry.status.size ?? 0
            if size > 0 {
                let tail = UInt64(ClaudeTaskOutputEnd.tailLength)
                let start = size > tail ? size - tail : 0
                let slice = try await files.read(
                    RemoteFileRange(path: path, offset: start, maxBytes: Int(size - start)))
                guard slice.length != nil, ClaudeTaskOutputEnd(tail: slice.data) == .open else { continue }
            }
            open[String(entry.name.dropLast(suffix.count))] = path
        }
        return open
    }

    private func continueCommandScan(_ scan: inout ClaudeBackgroundCommandScan, path: String) async throws -> Bool {
        let limits = workflowLimits
        let request = HostCommandScan.Request.launches(
            transcript: path, end: scan.end, length: limits.commandSearchBudget - scan.spent, terms: scan.search.terms)
        if case .launches(let lines, let first)? = try await scanCommands(request) {
            scan.consume(newestFirst: lines, downTo: first)
            return true
        }
        var read = 0
        while !scan.isFinished(budget: limits.commandSearchBudget), read < limits.commandSearchBytesPerCall {
            let chunk = UInt64(limits.commandSearchChunk)
            let start = scan.end > chunk ? scan.end - chunk : 0
            let length = Int(scan.end - start)
            let slice = try await files.read(RemoteFileRange(path: path, offset: start, maxBytes: length))
            guard slice.data.count == length else { return false }
            scan.consume(slice.data, at: start, lineCap: limits.commandSearchLineCap)
            read += length
        }
        return true
    }

    private func addFoundCommands(_ found: [ChatBackgroundWorkItem]) {
        guard !found.isEmpty, let source else { return }
        for item in found {
            if let taskID = item.taskID { foundCommands[taskID] = item }
        }
        let windowStart = source.windowStart ?? source.readOffset
        update { $0.transcript.carryBackgroundWork(found, launchedBefore: windowStart, latestPromptOffset: nil) }
    }

    /// What each teammate's own transcript shows, for its row: when it
    /// last wrote, and that its latest turn ended or that one runs.
    private var claudeTeammateEvidence: [String: ChatBackgroundWorkEvidence] {
        var rows: [String: String] = [:]
        for item in snapshot.transcript.backgroundWork where item.kind == .teammate {
            if let agentID = item.taskID { rows[agentID] = item.id }
        }
        var evidence: [String: ChatBackgroundWorkEvidence] = [:]
        for (agentID, followed) in teammates {
            guard let id = rows[agentID], let turn = followed.turn else { continue }
            var entry = ChatBackgroundWorkEvidence(lastSeenAt: followed.lastSeenAt)
            switch turn {
            case .running(let since):
                entry.resumedAt = since
            case .ended(let at, let state):
                entry.endedState = state
                entry.endedAt = at
            }
            evidence[id] = entry
        }
        return evidence
    }

    private var claudeCommandOutputEvidence: [String: ChatBackgroundWorkEvidence] {
        commandOutputs.compactMapValues { followed in
            followed.lastSeenAt.map { ChatBackgroundWorkEvidence(lastSeenAt: $0) }
        }
    }

    private func backOff(_ failures: inout Int, _ nextLook: inout Date?, at date: Date) {
        let delays = workflowLimits.backoff
        let delay = delays.isEmpty ? 0 : delays[min(failures, delays.count - 1)]
        failures += 1
        nextLook = date.addingTimeInterval(delay)
    }

    /// Reads SFTP side files of an Antigravity CLI conversation's running
    /// Background Work (`tasks/task-<N>.log` and subagent transcripts) within
    /// a bounded budget, never throwing and never changing the snapshot.
    package func followAgyBackgroundWork() async -> [String: ChatBackgroundWorkEvidence] {
        guard reference.program == .agy else { return [:] }
        let date = now()
        guard case .following(let path) = snapshot.phase,
            !snapshot.isFromCache,
            snapshot.readFailure == nil,
            AgyTranscriptLocator.sessionID(ofTranscript: path) != nil
        else {
            return agyBackgroundWork.snapshotEvidence(at: date, limits: agyBackgroundWorkLimits)
        }
        var follower = agyBackgroundWork
        let evidence = await follower.poll(
            root: AgyTranscriptLocator.root(ofTranscript: path),
            items: snapshot.transcript.listedBackgroundWork,
            files: files,
            limits: agyBackgroundWorkLimits,
            at: date)
        if case .following(let currentPath) = snapshot.phase, currentPath == path {
            agyBackgroundWork = follower
            return evidence
        }
        return agyBackgroundWork.snapshotEvidence(at: date, limits: agyBackgroundWorkLimits)
    }

    package func lookAtAgySwarm(agent: AgySwarmAgentStatus) async -> AgySwarmLook? {
        guard reference.program == .agy,
            case .following(let path) = snapshot.phase,
            !snapshot.isFromCache,
            snapshot.readFailure == nil,
            let coordinatorID = AgyTranscriptLocator.sessionID(ofTranscript: path)
        else { return nil }
        if agySwarmTranscriptPath != path {
            agySwarmTranscriptPath = path
            agySwarm = AgySwarmFollower()
            agySwarmFold.reset()
        }
        var follower = agySwarm
        let evidence = await follower.look(
            root: AgyTranscriptLocator.root(ofTranscript: path),
            coordinatorID: coordinatorID,
            files: files,
            now: now)
        guard case .following(let currentPath) = snapshot.phase, currentPath == path, agySwarmTranscriptPath == path
        else { return nil }
        agySwarm = follower
        guard let evidence else { return nil }
        let date = now()
        let state = agySwarmFold.update(evidence, agent: agent, now: date)
        return AgySwarmLook(
            state: state, hintedMembers: follower.hintedMembers,
            nextLook: AgySwarmPace.next(
                after: state, evidence: evidence, agent: agent, isFailing: follower.isFailing, now: date))
    }

    package func wakeAgySideQuestions() {
        agySideQuestionWakes += 1
        agySideQuestions.wake()
    }

    package func wakeSideQuestions() {
        switch reference.program {
        case .agy:
            wakeAgySideQuestions()
        case .grok:
            sideQuestionWakes += 1
            grokSideQuestions.wake()
        case .omp:
            sideQuestionWakes += 1
            ompSideQuestions.wake()
        case .claude, .codex, .pi, .opencode, .droid, .devin, .amp:
            break
        }
    }

    package func followSideQuestions(expectingActivity: Bool = false) async -> ChatSideQuestionPoll {
        switch reference.program {
        case .agy:
            let snapshot = await followAgySideQuestions(expectingActivity: expectingActivity)
            return ChatSideQuestionPoll(
                observations: snapshot.map(ChatSideQuestionObservation.agy) ?? [],
                isLive: snapshot?.isLive ?? true,
                agySnapshot: snapshot)
        case .grok:
            let date = now()
            guard case .following(let path) = snapshot.phase,
                !snapshot.isFromCache,
                snapshot.readFailure == nil
            else {
                return grokSideQuestions.snapshot(isLive: false)
            }
            var follower = grokSideQuestions
            let wakes = sideQuestionWakes
            let result = await follower.poll(
                transcriptPath: path,
                sessionID: reference.sessionID,
                parentPrompts: (source as? GrokStoreRecordSource)?.promptHashes ?? [],
                files: files,
                expectingActivity: expectingActivity,
                at: date)
            if case .following(let currentPath) = snapshot.phase, currentPath == path {
                if sideQuestionWakes != wakes { follower.wake() }
                grokSideQuestions = follower
                return result
            }
            return grokSideQuestions.snapshot(isLive: false)
        case .omp:
            let date = now()
            guard case .following(let path) = snapshot.phase,
                !snapshot.isFromCache,
                snapshot.readFailure == nil
            else {
                return ompSideQuestions.snapshot(isLive: false, at: date)
            }
            var follower = ompSideQuestions
            let wakes = sideQuestionWakes
            let result = await follower.poll(
                transcriptPath: path,
                files: files,
                expectingActivity: expectingActivity,
                at: date)
            if case .following(let currentPath) = snapshot.phase, currentPath == path {
                if sideQuestionWakes != wakes { follower.wake() }
                ompSideQuestions = follower
                return result
            }
            return ompSideQuestions.snapshot(isLive: false, at: date)
        case .claude, .codex, .pi, .opencode, .droid, .devin, .amp:
            return ChatSideQuestionPoll()
        }
    }

    package func followAgySideQuestions(expectingActivity: Bool = false) async -> AgySideQuestionSnapshot? {
        guard reference.program == .agy else { return nil }
        let date = now()
        guard case .following(let path) = snapshot.phase,
            !snapshot.isFromCache,
            snapshot.readFailure == nil,
            let parentID = AgyTranscriptLocator.sessionID(ofTranscript: path)
        else {
            return agySideQuestions.snapshot(isLive: false, at: date)
        }
        var follower = agySideQuestions
        let wakes = agySideQuestionWakes
        let result = await follower.poll(
            root: AgyTranscriptLocator.root(ofTranscript: path),
            parentID: parentID,
            parentOffset: snapshot.readOffset,
            files: files,
            expectingActivity: expectingActivity,
            at: date)
        if case .following(let currentPath) = snapshot.phase, currentPath == path {
            if agySideQuestionWakes != wakes { follower.wake() }
            agySideQuestions = follower
            return result
        }
        return agySideQuestions.snapshot(isLive: false, at: date)
    }

    package func followArtifacts(
        isActive: Bool,
        hintMarker: UInt64,
        forceRefresh: Bool = false
    ) async -> ChatArtifactSideScanResult {
        let date = now()
        guard case .following(let path) = snapshot.phase,
            !snapshot.isFromCache,
            snapshot.readFailure == nil
        else {
            let currentDir = artifactDirectoryFollower.currentResult
            let currentBackscan = claudeArtifactBackscan.currentStatus
            return ChatArtifactSideScanResult(
                directoryItems: restoredDirectoryArtifacts ?? currentDir.items,
                backscannedItems: backscannedArtifacts,
                isScanningEarlier: false,
                hitBackscanCap: currentBackscan.hitBudgetCap,
                directoryFailure: currentDir.failure)
        }

        switch reference.program {
        case .agy, .omp, .codex:
            var follower = artifactDirectoryFollower
            let result = await follower.poll(
                program: reference.program,
                transcriptPath: path,
                sessionID: reference.sessionID,
                codexRoot: codexRoot,
                isActive: isActive,
                hintMarker: hintMarker,
                forceRefresh: forceRefresh,
                files: files,
                limits: artifactDirectoryLimits,
                at: date)
            if case .following(let currentPath) = snapshot.phase, currentPath == path {
                artifactDirectoryFollower = follower
                if follower.hasCompletedScan {
                    restoredDirectoryArtifacts = nil
                }
            }
            return ChatArtifactSideScanResult(
                directoryItems: restoredDirectoryArtifacts ?? result.items,
                backscannedItems: backscannedArtifacts,
                isScanningEarlier: false,
                hitBackscanCap: false,
                directoryFailure: result.failure)
        case .claude:
            let windowStart = snapshot.windowStart ?? source?.windowStart ?? 0
            let knownFrameURLs = Set(
                snapshot.transcript.artifacts.compactMap { artifact -> String? in
                    if case .webURL(let url, _) = artifact.target {
                        return url.absoluteString
                    }
                    return nil
                })
            var scanner = claudeArtifactBackscan
            let status = await scanner.poll(
                path: path,
                windowStart: windowStart,
                expectedCount: snapshot.transcript.expectedFrameLinkCount,
                knownFrameURLs: knownFrameURLs,
                priorCoverageStart: artifactScanCoverageStart ?? cached?.artifactScanCoverageStart,
                forceRefresh: forceRefresh,
                files: files,
                limits: claudeArtifactBackscanLimits,
                at: date)
            if case .following(let currentPath) = snapshot.phase, currentPath == path {
                claudeArtifactBackscan = scanner
                backscannedArtifacts = status.found
                if let coverage = status.coverageStart {
                    artifactScanCoverageStart = min(artifactScanCoverageStart ?? coverage, coverage)
                }
            }
            return ChatArtifactSideScanResult(
                directoryItems: [],
                backscannedItems: backscannedArtifacts,
                isScanningEarlier: status.isScanning,
                hitBackscanCap: status.hitBudgetCap,
                directoryFailure: nil)
        default:
            return ChatArtifactSideScanResult()
        }
    }

    package func agySwarmTranscript(
        of conversationID: String, isWorking: Bool, loadsEarlier: Bool = false
    ) async -> Result<ChatTranscript, ChatToolOutputFailure> {
        let memberPath: String
        switch agySwarmPath(conversationID) {
        case .success(let path): memberPath = path
        case .failure(let failure): return .failure(failure)
        }
        let (peek, result) = await peekedTranscript(
            agyMemberPeeks.first { $0.path == memberPath }, path: memberPath, isWorking: isWorking,
            loadsEarlier: loadsEarlier, isStart: Self.isMemberStart, makeReducer: { AgyTranscriptReducer() })
        agyMemberPeeks.removeAll { $0.path == memberPath }
        if let peek { agyMemberPeeks.append(peek) }
        if agyMemberPeeks.count > Self.keptMemberPeeks {
            agyMemberPeeks.removeFirst(agyMemberPeeks.count - Self.keptMemberPeeks)
        }
        return result
    }

    private static let memberStartMark = Data(AgySwarmDigestStep.startNotice.utf8)

    private static func isMemberStart(_ line: ChatLine) -> Bool {
        guard line.data.range(of: memberStartMark) != nil else { return false }
        return AgyStep.decode(line)?.systemMessageText?.hasPrefix(AgySwarmDigestStep.startNotice) == true
    }

    private func agySwarmPath(_ conversationID: String) -> Result<String, ChatToolOutputFailure> {
        guard reference.program == .agy,
            case .following(let path) = snapshot.phase
        else {
            return .failure(.notFollowing)
        }
        let root = AgyTranscriptLocator.root(ofTranscript: path)
        guard let memberPath = AgySwarmFollower.fullTranscriptPath(in: root, conversationID: conversationID) else {
            return .failure(.gone)
        }
        return .success(memberPath)
    }

    package func claudeAgentTranscript(
        of agentID: String, isWorking: Bool, loadsEarlier: Bool = false
    ) async -> Result<ChatTranscript, ChatToolOutputFailure> {
        let agentPath: String
        switch claudeAgentPath(agentID) {
        case .success(let path): agentPath = path
        case .failure(let failure): return .failure(failure)
        }
        let (peek, result) = await peekedTranscript(
            claudeAgentPeek, path: agentPath, isWorking: isWorking, loadsEarlier: loadsEarlier,
            makeReducer: { ClaudeTranscriptReducer(role: .subagent) })
        claudeAgentPeek = peek
        return result
    }

    private func claudeAgentPath(_ agentID: String) -> Result<String, ChatToolOutputFailure> {
        guard reference.program == .claude,
            case .following(let path) = snapshot.phase
        else {
            return .failure(.notFollowing)
        }
        guard ClaudeTranscriptLocation.isSafeComponent(agentID),
            let folder = ClaudeTranscriptLocation.subagentsDirectory(transcriptPath: path)
        else {
            return .failure(.gone)
        }
        let agentPath = RemoteFilePath.join(folder, "agent-\(agentID).jsonl")
        guard RemoteFilePath.isAcceptable(agentPath) else { return .failure(.gone) }
        return .success(agentPath)
    }

    private func peekedTranscript(
        _ current: PeekedConversation?, path: String, isWorking: Bool, loadsEarlier: Bool = false,
        isStart: ((ChatLine) -> Bool)? = nil, makeReducer: () -> any ChatTranscriptReducer
    ) async -> (PeekedConversation?, Result<ChatTranscript, ChatToolOutputFailure>) {
        do {
            var peek: PeekedConversation
            if let current, current.path == path {
                peek = current
                if loadsEarlier {
                    guard try await loadEarlierPages(of: &peek, isStart: isStart) else {
                        return (nil, .failure(.gone))
                    }
                }
                switch try await peek.follower.poll(files) {
                case .unchanged:
                    if let cached = peek.cachedTranscript, peek.cachedIsWorking == isWorking {
                        return (peek, .success(cached))
                    }
                case .appended(let lines):
                    peek.reducer.append(lines)
                case .reset(let lines, _), .skippedAhead(let lines):
                    peek.reducer = makeReducer()
                    peek.reducer.append(lines)
                    peek.earlierUnreadable = false
                    peek.hasStart = isStart.map { lines.contains(where: $0) } ?? false
                case .missing:
                    return (nil, .failure(.gone))
                }
            } else {
                var follower = TranscriptFollower(path: path, limits: adapter.limits, identity: adapter.identity)
                guard let lines = try await follower.open(files) else { return (nil, .failure(.gone)) }
                peek = PeekedConversation(path: path, follower: follower, reducer: makeReducer())
                peek.reducer.append(lines)
                peek.hasStart = isStart.map { lines.contains(where: $0) } ?? false
            }
            var projectionContext = ChatProjectionContext(activity: isWorking ? .working : .idle)
            projectionContext.windowStart = peek.follower.windowStart ?? 0
            var built = peek.reducer.transcript(projectionContext)
            if peek.earlierUnreadable {
                built.entries.insert(
                    ChatEntry(
                        id: ChatEntryID("history-unavailable"), sourceOffset: projectionContext.windowStart,
                        content: .divider(ChatDivider(kind: .historyUnavailable))),
                    at: 0)
                built.needsOlderHistory = false
            } else if peek.hasStart {
                built.needsOlderHistory = false
            }
            peek.cachedTranscript = built
            peek.cachedIsWorking = isWorking
            return (peek, .success(built))
        } catch {
            return (
                current,
                .failure(
                    .unreadable(
                        (error as? TransportError)?.presentation.summary
                            ?? String(localized: "The Host could not be read."))))
        }
    }

    private func loadEarlierPages(
        of peek: inout PeekedConversation, isStart: ((ChatLine) -> Bool)?
    ) async throws -> Bool {
        let maximum = isStart == nil ? 1 : Self.startSearchPages
        var pages = 0
        while pages < maximum, !peek.earlierUnreadable, !peek.hasStart {
            let page: TranscriptFollower.OlderPage
            do {
                page = try await peek.follower.loadOlder(files, length: peek.follower.limits.tailWindow)
            } catch {
                if pages == 0 || Self.isCancellation(error) { throw error }
                return true
            }
            switch page {
            case .lines(let lines):
                peek.reducer.prepend(lines)
                peek.cachedTranscript = nil
                pages += 1
                if let isStart { peek.hasStart = lines.contains(where: isStart) }
            case .unreadable:
                peek.earlierUnreadable = true
                peek.cachedTranscript = nil
            case .missing:
                return false
            case .headReached, .rewritten, .beyondLimit:
                return true
            }
        }
        return true
    }

    // MARK: Output

    /// A tool's output read again for an expanded row: the line its row
    /// references, read through the source and decoded up to
    /// `ChatToolPreview.expandedLimits` and `ChatFileChanges.expandedLimits`,
    /// or the start of the file the program moved a long output to.
    package func output(of tool: ChatToolActivity) async -> Result<ChatExpandedOutput, ChatToolOutputFailure> {
        guard let reference = tool.output, source != nil else {
            return .failure(.notFollowing)
        }
        guard reference.length <= ChatToolPreview.maximumFetchBytes else {
            return await skimmedOutput(of: tool, at: reference) ?? .failure(.tooLong)
        }
        do {
            let currentSource: any ChatTranscriptSource
            let activeReducer: any ChatTranscriptReducer
            if isCacheBacked, self.reference.program == .claude, tool.fileChanges != nil {
                guard await acquireMutationGate() else {
                    return .failure(.unreadable(String(localized: "The Host could not be read.")))
                }
                defer { releaseMutationGate() }
                if isCacheBacked {
                    try await hydrateFromCache()
                    projectIfNeeded()
                }
                guard let source else { return .failure(.notFollowing) }
                currentSource = source
                if let reducer {
                    activeReducer = reducer
                } else {
                    activeReducer = adapter.makeReducer(
                        ChatReducerSeed(path: source.path, firstLine: try await firstLine(for: source)))
                }
            } else {
                guard let source else { return .failure(.notFollowing) }
                currentSource = source
                if let reducer {
                    activeReducer = reducer
                } else {
                    activeReducer = adapter.makeReducer(
                        ChatReducerSeed(path: source.path, firstLine: try await firstLine(for: source)))
                }
            }
            guard let line = try await currentSource.line(at: reference, files: files) else { return .failure(.gone) }
            return try await expandedOutput(of: tool, in: line, reducer: activeReducer)
        } catch let failure as ChatToolOutputFailure {
            return .failure(failure)
        } catch {
            return .failure(
                .unreadable((error as? TransportError)?.presentation.summary ?? String(localized: "The Host could not be read.")))
        }
    }

    package func agySwarmOutput(
        of conversationID: String, tool: ChatToolActivity
    ) async -> Result<ChatExpandedOutput, ChatToolOutputFailure> {
        guard let reference = tool.output,
            case .success(let memberPath) = agySwarmPath(conversationID),
            let peek = agyMemberPeeks.last(where: { $0.path == memberPath })
        else {
            return .failure(.notFollowing)
        }
        return await peekedOutput(of: tool, at: reference, in: peek)
    }

    package func claudeAgentOutput(
        of agentID: String, tool: ChatToolActivity
    ) async -> Result<ChatExpandedOutput, ChatToolOutputFailure> {
        guard let reference = tool.output, let peek = claudeAgentPeek,
            case .success(let agentPath) = claudeAgentPath(agentID), peek.path == agentPath
        else {
            return .failure(.notFollowing)
        }
        return await peekedOutput(of: tool, at: reference, in: peek)
    }

    private func peekedOutput(
        of tool: ChatToolActivity, at reference: ChatOutputReference, in peek: PeekedConversation
    ) async -> Result<ChatExpandedOutput, ChatToolOutputFailure> {
        guard reference.length <= ChatToolPreview.maximumFetchBytes else {
            return await skimmedOutput(of: tool, at: reference, defaultPath: peek.path, reducer: peek.reducer)
                ?? .failure(.tooLong)
        }
        do {
            guard let line = try await peek.follower.line(at: reference, files: files) else { return .failure(.gone) }
            return try await expandedOutput(of: tool, in: line, reducer: peek.reducer)
        } catch let failure as ChatToolOutputFailure {
            return .failure(failure)
        } catch {
            return .failure(
                .unreadable((error as? TransportError)?.presentation.summary ?? String(localized: "The Host could not be read.")))
        }
    }

    private func skimmedOutput(
        of tool: ChatToolActivity, at reference: ChatOutputReference,
        defaultPath: String? = nil, reducer overrideReducer: (any ChatTranscriptReducer)? = nil
    ) async -> Result<ChatExpandedOutput, ChatToolOutputFailure>? {
        let resolvedPath = defaultPath ?? source?.path
        let activeReducer = overrideReducer ?? reducer
        guard var profile = adapter.limits.skim, let skim = files.skimTranscript,
            let resolvedPath, let activeReducer
        else {
            return nil
        }
        profile.detailCap = ChatToolPreview.expandedLimits.bytes
        profile.bulkCap = profile.detailCap
        let request = HostTranscriptSkim.Request(
            path: reference.path ?? resolvedPath, start: reference.offset,
            end: reference.offset + UInt64(reference.length) + 1, profile: profile)
        do {
            guard case .lines(let window) = try await skim(request), let line = window.lines.first,
                line.offset == reference.offset, line.length == reference.length
            else { return .failure(.gone) }
            return try await expandedOutput(of: tool, in: line, reducer: activeReducer)
        } catch {
            return nil
        }
    }

    private func expandedOutput(
        of tool: ChatToolActivity, in line: ChatLine, reducer: any ChatTranscriptReducer
    ) async throws -> Result<ChatExpandedOutput, ChatToolOutputFailure> {
        let output = ChatToolPreview.$limits.withValue(ChatToolPreview.expandedLimits) {
            ChatFileChanges.$limits.withValue(ChatFileChanges.expandedLimits) {
                reducer.output(of: line, for: tool)
            }
        }
        switch output {
        case .preview(let preview, let fileChanges)?:
            return .success(ChatExpandedOutput(preview: preview, fileChanges: fileChanges))
        case .file(let file, let fallback, let fileChanges)?:
            return .success(
                ChatExpandedOutput(preview: try await spilledOutput(file) ?? fallback, fileChanges: fileChanges))
        case nil:
            return .failure(.gone)
        }
    }

    /// The start of a file a long output was moved to, capped like a line's
    /// output; nil when the file is gone. A few bytes past the cap say
    /// whether there is more, and keep a character cut at the end of the
    /// read out of what shows.
    private func spilledOutput(_ path: String) async throws -> ChatToolPreview? {
        let limits = ChatToolPreview.expandedLimits
        guard let data = try await files.read(path: path, from: 0, to: UInt64(limits.bytes + 4), chunk: 256 << 10)
        else { return nil }
        return ChatToolPreview.$limits.withValue(limits) {
            ChatToolPreview(capping: String(decoding: data, as: UTF8.self))
        }
    }

    /// On herdr-core Heeler can know an OpenCode session's id before its first
    /// prompt makes the row, so a store without it has a conversation to start, not
    /// one that went missing (ADR 0034). Herdr TUI reports only ids that exist.
    private func isConversationStillToStart(_ reason: ChatUnavailableReason) -> Bool {
        mayStillBeToStart && reason == .sessionStore(.opencode, .sessionMissing(otherStores: []))
    }

    private func acquireMutationGate() async -> Bool {
        if Task.isCancelled { return false }
        if !mutationGateOccupied {
            mutationGateOccupied = true
            return true
        }
        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                } else if !mutationGateOccupied {
                    mutationGateOccupied = true
                    continuation.resume(returning: true)
                } else {
                    mutationGateWaiters.append((id: waiterID, continuation: continuation))
                }
            }
        } onCancel: {
            Task { await self.cancelMutationWaiter(waiterID) }
        }
    }

    private func cancelMutationWaiter(_ id: UUID) {
        guard let index = mutationGateWaiters.firstIndex(where: { $0.id == id }) else { return }
        mutationGateWaiters.remove(at: index).continuation.resume(returning: false)
    }

    private func releaseMutationGate() {
        if mutationGateWaiters.isEmpty {
            mutationGateOccupied = false
        } else {
            mutationGateWaiters.removeFirst().continuation.resume(returning: true)
        }
    }

    /// Whether nothing found under an id Host evidence named can mean its first message
    /// is still to come. Once Chat has shown it, or the device kept it, it went missing.
    /// A message that went in and never showed says Chat looks in the wrong place.
    private var mayStillBeToStart: Bool {
        sessionMayPrecedeItsStore && !hasFollowed && cached == nil && !lostAMessage
    }

    // MARK: Locating

    private enum Location {
        case found(String)
        case unavailable(ChatUnavailableReason)
    }

    private func locate() async throws -> Location {
        switch reference.program {
        case .claude:
            let candidates = claudeDirectories
            let isNew = !lostAMessage && snapshot.phase == .unavailable(.awaitingFirstMessage(.claude))
            let isNewLaunchFirstLook = startsAwaitingFirstMessage && mayStillBeToStart && !hasAttemptedLocate
            let isFirstLookAtARunningSession =
                isNewLaunchFirstLook || (mayStillBeToStart && snapshot.phase == .locating)
            hasAttemptedLocate = true
            if startsAwaitingFirstMessage, mayStillBeToStart, newConversationActivity == .unknown,
                context.activity == .idle
            {
                newConversationActivity = .idle
            }
            let searchesEveryProject =
                !isFirstLookAtARunningSession && (!isNew || context.activity != newConversationActivity)
            if isNewLaunchFirstLook {
                newConversationActivity = context.activity
            }
            if isNew, searchesEveryProject { newConversationActivity = context.activity }
            switch try await ClaudeTranscriptLocator(files: files).locate(
                sessionID: reference.sessionID, directories: candidates, searchesEveryProject: searchesEveryProject,
                configRoot: transcriptRoot)
            {
            case .success(let location): return .found(location.transcriptPath)
            case .failure(.notFound) where !searchesEveryProject || mayStillBeToStart:
                if startsAwaitingFirstMessage || searchesEveryProject {
                    newConversationActivity = context.activity
                }
                return .unavailable(.awaitingFirstMessage(.claude))
            case .failure(.notFound(let searchedAll)):
                return .unavailable(.notFound(searchedAll: searchedAll))
            case .failure(.notWritten):
                // A file shown before, or saved on the device, that is gone
                // now is not a conversation still to start.
                guard !hasFollowed, cached == nil, !lostAMessage else {
                    return .unavailable(.notFound(searchedAll: true))
                }
                newConversationActivity = context.activity
                return .unavailable(.awaitingFirstMessage(.claude))
            case .failure(.mismatched): return .unavailable(.mismatched)
            }
        case .codex:
            switch try await CodexTranscriptLocator(files: files, now: now).locate(
                threadID: reference.sessionID, configRoot: transcriptRoot)
            {
            case .success(let location):
                guard let live = location.live else { return .unavailable(.notFound(searchedAll: true)) }
                if !location.root.isEmpty { codexRoot = location.root }
                return .found(live.path)
            case .failure(.notFound): return .unavailable(.notFound(searchedAll: true))
            case .failure(.compressed): return .unavailable(.compressed)
            case .failure(.mismatched): return .unavailable(.mismatched)
            }
        case .pi, .omp:
            let isNew = !lostAMessage && snapshot.phase == .unavailable(.awaitingFirstMessage(reference.program))
            let isNewLaunchFirstLook = startsAwaitingFirstMessage && mayStillBeToStart && !hasAttemptedLocate
            hasAttemptedLocate = true
            if startsAwaitingFirstMessage, mayStillBeToStart, newConversationActivity == .unknown,
                context.activity == .idle
            {
                newConversationActivity = .idle
            }
            let searchesEveryProject =
                !isNewLaunchFirstLook && (!isNew || context.activity != newConversationActivity)
            if isNewLaunchFirstLook {
                newConversationActivity = context.activity
            }
            if isNew, searchesEveryProject { newConversationActivity = context.activity }
            switch try await PiTranscriptLocator(files: files).locate(
                reference: reference, directories: directories, sessionsRoot: transcriptRoot,
                searchesEveryProject: searchesEveryProject)
            {
            case .success(let path): return .found(path)
            case .failure(.notFound) where !searchesEveryProject || mayStillBeToStart:
                newConversationActivity = context.activity
                return .unavailable(.awaitingFirstMessage(reference.program))
            case .failure(.notFound(let searchedAll)): return .unavailable(.notFound(searchedAll: searchedAll))
            case .failure(.notWritten):
                // A file shown before, or saved on the device, that is gone
                // now is not a conversation still to start.
                return .unavailable(
                    hasFollowed || cached != nil
                        ? .notFound(searchedAll: true) : .awaitingFirstMessage(reference.program))
            case .failure(.mismatched): return .unavailable(.mismatched)
            case .failure(.unsupportedVersion(let version)):
                let name = reference.program == .omp ? "Oh My Pi" : "Pi"
                return .unavailable(.unsupportedFormat(String(localized: "\(name) session version \(version)")))
            }
        case .droid:
            return .found(try await DroidTranscriptLocator(files: files).locate(
                sessionID: reference.sessionID, directories: directories, reportedFolder: transcriptRoot))
        case .grok:
            let isNew = isUnstartedGrok && snapshot.phase == .unavailable(.awaitingFirstMessage(.grok))
            let searchesEveryGroup = !isNew || context.activity != newConversationActivity
            switch try await GrokTranscriptLocator(files: files).locate(
                sessionID: reference.sessionID, directories: directories, configRoot: transcriptRoot,
                searchesEveryGroup: searchesEveryGroup)
            {
            case .success(let path): return .found(path)
            case .failure(.notFound(let searchedAll))
            where !searchesEveryGroup || (mayStillBeToStart && !searchedAll)
                || (isUnstartedGrok && GrokStoreLocator.namesUnifiedSession(reference.sessionID)):
                newConversationActivity = context.activity
                return .unavailable(.awaitingFirstMessage(.grok))
            case .failure(.notFound(let searchedAll)):
                return .unavailable(.notFound(searchedAll: searchedAll))
            case .failure(.mismatched): return .unavailable(.mismatched)
            }
        case .agy:
            switch try await AgyTranscriptLocator(files: files).locate(
                sessionID: reference.sessionID, configRoot: transcriptRoot)
            {
            case .success(let path): return .found(path)
            case .failure(.notWritten):
                // A file shown before, or saved on the device, that is gone
                // now is not a conversation still to start.
                guard !hasFollowed, cached == nil, !lostAMessage else {
                    return .unavailable(.notFound(searchedAll: true))
                }
                return .unavailable(.awaitingFirstMessage(.agy))
            case .failure(.notFound) where mayStillBeToStart:
                return .unavailable(.awaitingFirstMessage(.agy))
            case .failure(.notFound):
                return .unavailable(.notFound(searchedAll: true))
            }
        case .opencode, .devin, .amp:
            // Its store is read by query, so `open` never looks for a file.
            return .unavailable(.unsupportedSession)
        }
    }

    // MARK: Following

    private var needsLiveHydrationForCurrentContext: Bool {
        if context.activity == .blocked { return true }
        if !context.skillNames.isEmpty, reference.program == .codex { return true }
        return false
    }

    private static func pathIsUnderRoot(_ path: String, root: String) -> Bool {
        var cleanRoot = root
        while cleanRoot.count > 1, cleanRoot.hasSuffix("/") || cleanRoot.hasSuffix("\\") {
            cleanRoot.removeLast()
        }
        guard path.hasPrefix(cleanRoot), path.count > cleanRoot.count else { return false }
        let separator = path[path.index(path.startIndex, offsetBy: cleanRoot.count)]
        return separator == "/" || separator == "\\"
    }

    private struct FastLocatedFile {
        let path: String
        let status: RemoteFileStatus
        let head: Data
        let anchor: Data?
        let anchorEnd: UInt64?
        var skims: Bool? = nil
        var opened: (follower: TranscriptFollower, lines: [ChatLine])? = nil
    }

    private static func statusOptional(files: ChatHostFiles, path: String) async throws -> RemoteFileStatus? {
        do {
            return try await files.status(path)
        } catch TransportError.hostFileUnreadable {
            return nil
        }
    }

    private static func readOptional(
        files: ChatHostFiles, path: String, from start: UInt64, to end: UInt64, chunk: Int
    ) async throws -> Data? {
        do {
            return try await files.read(path: path, from: start, to: end, chunk: chunk)
        } catch TransportError.hostFileUnreadable {
            return nil
        }
    }

    private static func readOptionalAnchor(
        files: ChatHostFiles, path: String, range: (start: UInt64, end: UInt64)?, chunk: Int
    ) async throws -> Data? {
        guard let range else { return nil }
        return try await readOptional(files: files, path: path, from: range.start, to: range.end, chunk: chunk)
    }

    private func canConfirmUnchangedCache(for path: String) -> (cached: ChatCacheDocument, savedAnchor: Data)? {
        guard !adapter.readsByQuery,
            !requiresLiveBody,
            let cached,
            cached.transcriptPath == path,
            cached.isWorded(in: localization),
            let savedAnchor = cached.tailAnchor,
            !savedAnchor.isEmpty,
            cached.coverageEnd >= UInt64(savedAnchor.count),
            cached.hadTransientState != true,
            !adapter.extractsTranscriptArtifacts || cached.artifacts != nil,
            !cached.entries.isEmpty,
            context.activity != .blocked,
            context.skillNames.isEmpty || reference.program != .codex,
            (cached.reachedStart
                || adapter.joinsCachedHistory
                || cached.coverageEnd - cached.coverageStart <= UInt64(adapter.limits.tailWindow)),
            !cached.entries.contains(where: { entry in
                if case .tool(let tool) = entry.content { return tool.status == .running }
                return false
            })
        else { return nil }
        return (cached, savedAnchor)
    }

    private func fastLocateCachedFile() async throws -> FastLocatedFile? {
        guard reference.program != .codex, !adapter.readsByQuery,
            let cached, !cached.transcriptPath.isEmpty, !GrokStoreLocator.isStore(cached.transcriptPath)
        else { return nil }
        let path = cached.transcriptPath
        if let transcriptRoot, !Self.pathIsUnderRoot(path, root: transcriptRoot) {
            return nil
        }
        let headLimit = UInt64(adapter.limits.headLength)
        let readChunk = adapter.limits.readChunk
        let anchorRange: (start: UInt64, end: UInt64)?
        let candidate = canConfirmUnchangedCache(for: path)
        if let candidate, candidate.cached.coverageEnd > headLimit {
            anchorRange = (
                candidate.cached.coverageEnd - UInt64(candidate.savedAnchor.count),
                candidate.cached.coverageEnd
            )
        } else {
            anchorRange = nil
        }
        let files = self.files
        var skims: Bool?
        if reference.program == .claude, adapter.limits.skim != nil, files.skimTranscript != nil {
            let sessionID = reference.sessionID
            let cachedHead = cached.head
            let identity = adapter.identity
            switch try await TranscriptFollower.openFirstFound(
                files, paths: [path], limits: adapter.limits, identity: identity, probe: "", probeLimit: 0,
                knownSize: anchorRange?.end,
                accepts: { head in
                    TranscriptFollower.sameConversation(cachedHead, head, identity: identity)
                        && ClaudeTranscriptLocator.headVerdict(head, sessionID: sessionID) != false
                })
            {
            case .opened(let follower, let lines):
                guard let head = follower.head else { break }
                return FastLocatedFile(
                    path: path,
                    status: RemoteFileStatus(
                        kind: .regular, size: follower.knownSize, modificationTime: follower.modificationTime),
                    head: head, anchor: nil, anchorEnd: nil, opened: (follower, lines))
            case .unchanged(let size, let modificationTime, let head, let anchor):
                let length = candidate?.savedAnchor.count ?? 0
                let tail = anchor.flatMap { $0.count >= length && length > 0 ? Data($0.suffix(length)) : nil }
                return FastLocatedFile(
                    path: path,
                    status: RemoteFileStatus(kind: .regular, size: size, modificationTime: modificationTime),
                    head: head, anchor: tail, anchorEnd: tail == nil ? nil : size)
            case .notFound:
                break
            case .unsupported:
                skims = false
            }
        }
        if let readHeadAndTail = files.readHeadAndTail {
            let tailBytes = anchorRange != nil ? (candidate?.savedAnchor.count ?? 0) : 0
            let expectedSize = anchorRange?.end
            let lookup: RemoteFileHeadAndTailResult
            do {
                lookup = try await readHeadAndTail(
                    path,
                    adapter.limits.headLength,
                    tailBytes,
                    expectedSize)
            } catch TransportError.hostFileUnreadable {
                return nil
            }
            switch lookup {
            case .missing:
                return nil
            case .found(let result):
                guard ClaudeTranscriptLocator.isUsable(result.status) else { return nil }
                guard TranscriptFollower.sameConversation(
                    cached.head, result.head, identity: adapter.identity)
                else { return nil }
                if reference.program == .claude,
                    ClaudeTranscriptLocator.headVerdict(result.head, sessionID: reference.sessionID) == false
                {
                    return nil
                }
                let anchor: Data?
                if let expectedSize, tailBytes > 0, result.status.size == expectedSize {
                    anchor = result.tail
                } else {
                    anchor = nil
                }
                return FastLocatedFile(
                    path: path, status: result.status, head: result.head,
                    anchor: anchor, anchorEnd: anchor != nil ? expectedSize : nil, skims: skims)
            case .unsupported:
                break
            }
        }
        async let statusTask = Self.statusOptional(files: files, path: path)
        async let headTask = Self.readOptional(files: files, path: path, from: 0, to: headLimit, chunk: readChunk)
        async let anchorTask = Self.readOptionalAnchor(files: files, path: path, range: anchorRange, chunk: readChunk)

        guard let status = try await statusTask, ClaudeTranscriptLocator.isUsable(status) else { return nil }
        guard let head = try await headTask,
            TranscriptFollower.sameConversation(cached.head, head, identity: adapter.identity)
        else { return nil }
        if reference.program == .claude,
            ClaudeTranscriptLocator.headVerdict(head, sessionID: reference.sessionID) == false
        {
            return nil
        }
        let anchor: Data?
        if let anchorRange, status.size == anchorRange.end {
            anchor = try await anchorTask
        } else {
            anchor = nil
        }
        return FastLocatedFile(
            path: path, status: status, head: head, anchor: anchor, anchorEnd: anchor != nil ? anchorRange?.end : nil,
            skims: skims)
    }

    private func confirmUnchangedCache(
        path: String, preloadedStatus: RemoteFileStatus?, preloadedHead: Data?,
        preloadedAnchor: Data? = nil, preloadedAnchorEnd: UInt64? = nil
    ) async throws -> Bool {
        guard let (cached, savedAnchor) = canConfirmUnchangedCache(for: path) else { return false }

        let headLimit = UInt64(adapter.limits.headLength)
        let readChunk = adapter.limits.readChunk
        var status: RemoteFileStatus?
        var head: Data?
        var resolvedAnchor = preloadedAnchorEnd == cached.coverageEnd ? preloadedAnchor : nil

        if preloadedStatus == nil, preloadedHead == nil {
            let files = self.files
            var usedFastPath = false
            if let readHeadAndTail = files.readHeadAndTail {
                let tailBytes = cached.coverageEnd > headLimit ? savedAnchor.count : 0
                switch try await readHeadAndTail(
                    path,
                    adapter.limits.headLength,
                    tailBytes,
                    cached.coverageEnd)
                {
                case .missing:
                    return false
                case .found(let result):
                    guard let size = result.status.size, size == cached.coverageEnd else { return false }
                    guard TranscriptFollower.sameConversation(
                        cached.head, result.head, identity: adapter.identity)
                    else { return false }
                    status = result.status
                    head = result.head
                    if UInt64(result.head.count) == size {
                        resolvedAnchor = Data(result.head.suffix(savedAnchor.count))
                    } else if tailBytes > 0 {
                        resolvedAnchor = result.tail
                    }
                    usedFastPath = true
                case .unsupported:
                    break
                }
            }
            if !usedFastPath {
                let anchorRange: (start: UInt64, end: UInt64)? =
                    cached.coverageEnd > headLimit
                    ? (cached.coverageEnd - UInt64(savedAnchor.count), cached.coverageEnd)
                    : nil
                async let statusTask = files.status(path)
                async let headTask = files.read(path: path, from: 0, to: headLimit, chunk: readChunk)
                async let anchorTask = Self.readOptionalAnchor(files: files, path: path, range: anchorRange, chunk: readChunk)
                status = try await statusTask
                guard let status, let size = status.size, size == cached.coverageEnd else { return false }
                head = try await headTask
                guard let head,
                    TranscriptFollower.sameConversation(cached.head, head, identity: adapter.identity)
                else { return false }
                if UInt64(head.count) == size {
                    resolvedAnchor = Data(head.suffix(savedAnchor.count))
                } else if anchorRange != nil {
                    resolvedAnchor = try await anchorTask
                }
            }
        } else {
            if let preloadedStatus {
                status = preloadedStatus
            } else {
                status = try await files.status(path)
            }
            guard let status, let size = status.size, size == cached.coverageEnd else { return false }

            if let preloadedHead {
                head = preloadedHead
            } else {
                head = try await files.read(path: path, from: 0, to: headLimit, chunk: readChunk)
            }
            guard let head,
                TranscriptFollower.sameConversation(cached.head, head, identity: adapter.identity)
            else { return false }

            if UInt64(head.count) == size {
                resolvedAnchor = Data(head.suffix(savedAnchor.count))
            } else if resolvedAnchor == nil {
                resolvedAnchor = try await files.read(
                    path: path, from: size - UInt64(savedAnchor.count), to: size, chunk: readChunk)
            }
        }

        guard let status, let head, resolvedAnchor == savedAnchor else { return false }

        let follower = TranscriptFollower.confirmedFromCache(
            path: path, limits: adapter.limits, identity: adapter.identity, status: status, head: head,
            windowStart: cached.coverageStart, readOffset: cached.coverageEnd, tailAnchor: savedAnchor)
        let movedLayout = hasFollowed && snapshot.phase != .following(path: path)
        source = follower
        reducer = nil
        isCacheBacked = true
        hasFollowed = true
        olderUnreadable = false
        historyBase = nil
        olderSearch = nil
        needsProjection = false
        var restored = Self.restoredTranscript(from: cached)
        let directoryArtifacts = restored.artifacts.filter { $0.source == .sessionDirectory }
        restored.artifacts.removeAll { $0.source == .sessionDirectory }
        if movedLayout || !artifactDirectoryFollower.hasCompletedScan {
            restoredDirectoryArtifacts = directoryArtifacts
        }
        update(mayChangeEntries: true) {
            $0.transcript = restored
            $0.phase = .following(path: path)
            $0.isReadByQuery = false
            $0.readFailure = nil
            $0.isFromCache = false
            $0.olderAwaitsUser = cached.olderAwaitsUser ?? false
            $0.older = cached.reachedStart ? .reachedStart : .available
            $0.readOffset = cached.coverageEnd
            $0.windowStart = cached.coverageStart
            if movedLayout { $0.layoutGeneration += 1 }
        }
        lastSave = (snapshot.revision, now())
        return true
    }

    /// Loads the live tail window and reducer when an operation (`poll` after
    /// new writes, `loadOlder`, or context re-projection) needs live records
    /// after a cache-backed open.
    private func hydrateFromCache() async throws {
        guard isCacheBacked, let currentPath = source?.path else { return }
        var follower = TranscriptFollower(path: currentPath, limits: adapter.limits, identity: adapter.identity)
        guard let lines = try await follower.open(files) else {
            stop(.notFound(searchedAll: true))
            return
        }
        try await start(follower, lines: lines, keepsOffsets: true)
    }

    /// Starts over on a freshly opened source: a new reducer over its tail
    /// window. Nothing changes if building it fails.
    private func start(
        _ source: any ChatTranscriptSource, lines: [ChatLine], keepsOffsets: Bool = false
    ) async throws {
        let firstLine = try await firstLine(for: source)
        if reference.program == .droid {
            let header = firstLine ?? lines.first
            guard let header, header.offset == 0, DroidTranscriptLocator.sessionID(inHead: header.data) == reference.sessionID else {
                throw ChatSourceUnavailable(reason: .mismatched)
            }
        }
        var reducer = adapter.makeReducer(
            ChatReducerSeed(path: source.path, firstLine: firstLine))
        reducer.append(lines)
        if let format = reducer.unsupportedFormat {
            stop(.unsupportedFormat(format))
            return
        }
        var movedLayout = (hasFollowed && !keepsOffsets) || snapshot.readOffset > source.readOffset
        if let cached,
            !TranscriptFollower.sameConversation(cached.head, source.head, identity: adapter.identity)
        {
            // Another conversation now has this name.
            self.cached = nil
            lastSave = nil
            movedLayout = true
            await cache.remove(cacheKey)
        }
        self.source = source
        self.reducer = reducer
        isCacheBacked = false
        hasFollowed = true
        olderUnreadable = false
        historyBase = nil
        olderSearch = nil
        needsProjection = true
        update {
            $0.phase = .following(path: source.path)
            $0.isReadByQuery = !(source is TranscriptFollower)
            $0.readFailure = nil
            $0.isFromCache = false
            // A fresh tail loads earlier messages by itself again.
            $0.olderAwaitsUser = false
            if movedLayout { $0.layoutGeneration += 1 }
        }
    }

    /// A tail window that starts past the file's first line still needs it
    /// when the program's records depend on it. Only a file has one.
    private func firstLine(for source: any ChatTranscriptSource) async throws -> ChatLine? {
        guard adapter.wantsFirstLine, let follower = source as? TranscriptFollower, follower.windowStart != 0 else {
            return nil
        }
        if let head = follower.head {
            if let newline = head.firstIndex(of: 0x0A) {
                return ChatLine(offset: 0, data: Data(head[head.startIndex..<newline]))
            }
            if let size = follower.knownSize, UInt64(head.count) == size {
                return nil
            }
        }
        if let skimmed = follower.skimmedFirstLine {
            return ChatLine(offset: 0, data: skimmed)
        }
        guard case .line(let data)? = try await files.firstLine(
            of: follower.path, initialBytes: 64 << 10, limit: 1 << 20)
        else { return nil }
        return ChatLine(offset: 0, data: Data(data))
    }

    /// Stops following, keeping whatever shows.
    private func stop(_ reason: ChatUnavailableReason) {
        endOlderSearch()
        source = nil
        reducer = nil
        historyBase = nil
        isCacheBacked = false
        update {
            $0.phase = .unavailable(reason)
            $0.readFailure = nil
            $0.isFromCache = !$0.transcript.entries.isEmpty
        }
    }

    // MARK: Projecting

    private func setContext(_ context: ChatProjectionContext) {
        guard context.activity != self.context.activity || context.skillNames != self.context.skillNames
        else { return }
        self.context = context
        needsProjection = true
    }

    /// The saved document when its entries continue the live window without
    /// a gap, in the words the live rows use.
    private func joinedCache(windowStart: UInt64) -> ChatCacheDocument? {
        guard adapter.joinsCachedHistory, let cached, cached.isWorded(in: localization), windowStart > 0,
            cached.coverageEnd >= windowStart, cached.coverageStart < windowStart
        else { return nil }
        return cached
    }

    /// Rebuilds the transcript from the reducer, after the saved entries the
    /// live window has not reached yet.
    private func projectIfNeeded() {
        guard needsProjection, let reducer, let source else { return }
        needsProjection = false
        let windowStart = source.windowStart ?? source.readOffset
        var context = context
        context.windowStart = windowStart
        var transcript = reducer.transcript(context)
        var reachedStart = windowStart == 0 && pendingHistoryBase == nil
        var gaveUpSeekingPrompt = false
        if let joined = joinedCache(windowStart: windowStart) {
            let live = Set(transcript.entries.map(\.id))
            let earlier = joined.entries.filter { $0.sourceOffset < windowStart && !live.contains($0.id) }
            transcript.entries = earlier + transcript.entries
            // Turns opened above the window, ahead of the ones it opens.
            let earlierIDs = Set(earlier.map(\.id))
            var earlierTurns = (joined.turns ?? []).filter { earlierIDs.contains($0.firstEntryID) }
            // The saved record of the turn the window opens inside may
            // predate its end.
            if let end = transcript.precedingTurnEnd, let last = earlierTurns.indices.last,
                earlierTurns[last].ending != .interrupted
            {
                earlierTurns[last].ending = end.ending
                earlierTurns[last].endedAt = end.endedAt ?? earlierTurns[last].endedAt
            }
            // The window's end belongs to the rows above the first turn
            // only when the saved rows above the window open none.
            if joined.turns == nil || !earlierTurns.isEmpty { transcript.precedingTurnEnd = nil }
            transcript.turns = earlierTurns + transcript.turns
            if transcript.title == nil { transcript.title = joined.title }
            // Work launched above the window still runs, or ends in it.
            transcript.carryBackgroundWork(
                joined.backgroundWork ?? [], launchedBefore: windowStart,
                latestPromptOffset: joined.latestPromptOffset)
            if transcript.steps == nil, let earlierSteps = joined.steps {
                let newerPrompt = transcript.latestPromptOffset ?? 0
                if earlierSteps.hasUnfinished || newerPrompt <= earlierSteps.updatedAtOffset {
                    transcript.steps = earlierSteps
                }
            }
            transcript.carryArtifacts(joined.artifacts ?? [], before: windowStart)
            if joined.hasSwarmActivity == true { transcript.hasSwarmActivity = true }
            reachedStart = joined.reachedStart
            gaveUpSeekingPrompt =
                joined.olderAwaitsUser == true && olderSearch == nil && source.latestPromptSearch != nil
                && !transcript.holdsDirectPrompt
        } else if olderUnreadable {
            transcript.entries.insert(
                ChatEntry(
                    id: ChatEntryID("history-unavailable"), sourceOffset: windowStart,
                    content: .divider(ChatDivider(kind: .historyUnavailable))),
                at: 0)
            reachedStart = true
        }
        if !foundTeammates.isEmpty {
            transcript.carryBackgroundWork(
                foundTeammates.values.sorted { $0.id < $1.id }, launchedBefore: windowStart, latestPromptOffset: nil)
        }
        if !foundCommands.isEmpty {
            transcript.carryBackgroundWork(
                foundCommands.values.sorted { $0.launchOffset < $1.launchOffset }, launchedBefore: windowStart,
                latestPromptOffset: nil)
        }
        if !backscannedArtifacts.isEmpty {
            transcript.carryArtifacts(backscannedArtifacts, before: windowStart)
        }
        if let directory = transcript.links.relocatedCwd { relocatedDirectory = directory }
        let older: ChatOlderHistory =
            switch (reachedStart, snapshot.older) {
            case (true, _): .reachedStart
            case (false, .failed(let message)): .failed(message)
            case (false, .loading) where olderSearch != nil: .loading
            case (false, _): .available
            }
        update(mayChangeEntries: true) {
            $0.transcript = transcript
            $0.older = older
            if gaveUpSeekingPrompt { $0.olderAwaitsUser = true }
            $0.readOffset = source.readOffset
            $0.windowStart = windowStart
        }
    }

    private func seeksLatestPrompt(in snapshot: ChatConversationSnapshot) -> Bool {
        guard case .following = snapshot.phase, snapshot.older != .reachedStart, !snapshot.olderAwaitsUser,
            source?.latestPromptSearch != nil
        else { return false }
        return !snapshot.transcript.holdsDirectPrompt
    }

    private func recordFailure(_ error: any Error) {
        if Self.isCancellation(error) { return }
        let failure =
            error as? TransportError
            ?? .channelFailed(detail: String(describing: type(of: error)))
        update { $0.readFailure = failure }
    }

    private static func isCancellation(_ error: any Error) -> Bool {
        error is CancellationError || error as? TransportError == .cancelled
    }

    private func update(mayChangeEntries: Bool = false, _ change: (inout ChatConversationSnapshot) -> Void) {
        var next = snapshot
        change(&next)
        next.seeksLatestPrompt = seeksLatestPrompt(in: next)
        if mayChangeEntries {
            if next.transcript.entries != snapshot.transcript.entries {
                nextEntriesVersion &+= 1
                next.entriesVersion = nextEntriesVersion
            } else if next == snapshot {
                return
            }
        } else if next == snapshot {
            return
        }
        next.revision = snapshot.revision + 1
        snapshot = next
    }
}
