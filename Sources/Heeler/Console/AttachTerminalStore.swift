import Foundation
import Observation
import Synchronization

typealias TerminalSessionOperation =
    @MainActor @Sendable (TerminalAttachSession) async throws -> Void
typealias TerminalSessionRunner =
    @Sendable (TerminalAttachRequest, TerminalSessionHandler) async throws -> Void

/// What a runner found became of the program under an attach. Only a Server Kind
/// that reports programs apart from their attaches throws these (ADR 0032).
enum TerminalProgramEnd: Error, Equatable {
    /// A new program runs at the same address, so the attach can come back.
    case restarted
    /// The program exited and its Terminal ended for good.
    case finished
}

/// The core a terminal pipeline first joined, across every attach and store it
/// takes. Its screen and any input on it belong to that core's Terminal. A detail
/// holds one from the moment it opens, naming the core whose row it opened on, and
/// every address-keyed action it takes keeps to it (ADR 0031).
@MainActor
final class TerminalCorePin {
    private(set) var joined: String?

    init(joined: String? = nil) {
        self.joined = joined
    }

    func admits(_ coreID: String) -> Bool {
        guard let joined else {
            joined = coreID
            return true
        }
        return joined == coreID
    }

    func keepsToSameCore(as other: TerminalCorePin) -> Bool {
        joined == other.joined
    }
}

struct TerminalSessionHandler: Sendable {
    private let operation: TerminalSessionOperation
    private let transportReady: @MainActor @Sendable (UInt64) -> Void
    private let programLost: @MainActor @Sendable () -> Void
    private var coreAdmission: @MainActor @Sendable (String) -> Bool = { _ in true }
    private var sizeFitOnOpen: @MainActor @Sendable () -> Bool = { false }
    #if DEBUG
    private let traceEvents: AttachRestorationTraceEvents?
    #endif

    init(
        transportReady: @escaping @MainActor @Sendable (UInt64) -> Void = { _ in },
        programLost: @escaping @MainActor @Sendable () -> Void = {},
        _ operation: @escaping TerminalSessionOperation
    ) {
        self.transportReady = transportReady
        self.programLost = programLost
        self.operation = operation
        #if DEBUG
        traceEvents = nil
        #endif
    }

    #if DEBUG
    init(
        transportReady: @escaping @MainActor @Sendable (UInt64) -> Void = { _ in },
        programLost: @escaping @MainActor @Sendable () -> Void = {},
        traceEvents: AttachRestorationTraceEvents,
        _ operation: @escaping TerminalSessionOperation
    ) {
        self.transportReady = transportReady
        self.programLost = programLost
        self.traceEvents = traceEvents
        self.operation = operation
    }
    #endif

    @MainActor
    func transportDidBecomeReady(_ generation: UInt64) {
        transportReady(generation)
    }

    /// Whether this pipeline may join a Terminal of this core. An address means
    /// another Terminal on another core, whatever a surface already shows.
    @MainActor
    func admitsCore(_ coreID: String) -> Bool {
        coreAdmission(coreID)
    }

    /// This handler, for a pipeline `pin` keeps to the one core it first joined.
    func keeping(to pin: TerminalCorePin) -> TerminalSessionHandler {
        var handler = self
        handler.coreAdmission = { pin.admits($0) }
        return handler
    }

    /// Whether the attach opening now takes its terminal's size for the view
    /// before its first output, on a Server Kind whose terminals keep their
    /// own size (ADR 0053): the view shows the terminal, and has not given
    /// the size up while it does. Asked once per attach, just before it
    /// opens; a yes is the attach's to carry out.
    @MainActor
    func takesSizeOnOpen() -> Bool {
        sizeFitOnOpen()
    }

    /// This handler, for a pipeline whose view says by `decide` whether an
    /// attach takes the size as it opens.
    func fittingSize(when decide: @escaping @MainActor @Sendable () -> Bool) -> TerminalSessionHandler {
        var handler = self
        handler.sizeFitOnOpen = decide
        return handler
    }

    /// The Terminal has no program for now, and will get a new one.
    @MainActor
    func programWasLost() {
        programLost()
    }

    #if DEBUG
    @MainActor
    func attachRequestDidStart() {
        traceEvents?.attachRequestDidStart()
    }

    @MainActor
    func attachChannelDidOpen() {
        traceEvents?.attachChannelDidOpen()
    }
    #endif

    @MainActor
    func run(_ session: TerminalAttachSession) async throws {
        try await operation(session)
    }

    /// One complete session lifetime with owned teardown: runs the handler,
    /// then ends the channel — on success and on every failure except a
    /// `terminalChannelAlreadyOpen` refusal. That refusal means this
    /// consumer never owned the session: another consumer holds the output,
    /// the transport has already refused only this reader, and `end()` here
    /// would reach through the shared channel and tear down the legitimate
    /// consumer's live terminal (#151). The refusal itself still propagates,
    /// so the offending surface shows it rather than swallowing it (#141).
    func runEndingSession(_ session: TerminalAttachSession) async throws {
        do {
            try await run(session)
        } catch TransportError.terminalChannelAlreadyOpen {
            throw TransportError.terminalChannelAlreadyOpen
        } catch {
            await session.end()
            throw error
        }
        await session.end()
    }
}

/// The identity of one terminal pipeline, and so of the SwiftUI surface built
/// on top of it.
///
/// Deliberately not `ObjectIdentifier(store)`. That is the store's *address*,
/// and the allocator hands a freed address straight back to the next
/// allocation of the same shape — 200 stores built and dropped in a row
/// produced two distinct `ObjectIdentifier`s between them. SwiftUI compares
/// against the identity it recorded at its *last render*, not against the
/// store that is currently live, so a store landing on an address any earlier
/// generation held presents an identity SwiftUI has already seen; it sees
/// nothing change, keeps the surface it already built, and never calls
/// `makeUIView` again. That call is the only place a feed acquires a sink, so
/// the replacement's bytes buffer forever behind a stale screen while the
/// session reads as live (#143).
struct TerminalSurfaceID: Hashable, Sendable {
    private let value = UUID()

    init() {}
}

/// Reconciles the two independently scheduled signals that identify a
/// foreground recovery's Transport. Readiness is projected before terminal
/// waiters resume, so either signal may arrive first. A decision is made only
/// after both belong to the same terminal pipeline.
struct TerminalRecoveryGenerationLatch {
    enum Decision: Equatable {
        case pending
        case acknowledge(UInt64)
        case replace(UInt64)
        case retain(UInt64)
    }

    private(set) var isActive = false
    private var pipelineID: TerminalSurfaceID?
    private var acquiredGeneration: UInt64?
    private var projectedGeneration: UInt64?

    mutating func begin(projectedGeneration: UInt64?) {
        guard !isActive else { return }
        isActive = true
        pipelineID = nil
        acquiredGeneration = nil
        self.projectedGeneration = projectedGeneration
    }

    mutating func bind(to pipelineID: TerminalSurfaceID) {
        guard isActive else { return }
        self.pipelineID = pipelineID
        acquiredGeneration = nil
    }

    mutating func recordProjection(_ generation: UInt64) -> Decision? {
        guard isActive else { return nil }
        projectedGeneration = max(projectedGeneration ?? generation, generation)
        return reconcile()
    }

    mutating func recordAcquisition(
        _ generation: UInt64,
        by pipelineID: TerminalSurfaceID
    ) -> Decision? {
        guard isActive, self.pipelineID == pipelineID else { return nil }
        acquiredGeneration = generation
        return reconcile()
    }

    mutating func clear(boundTo pipelineID: TerminalSurfaceID) {
        guard self.pipelineID == pipelineID else { return }
        clear()
    }

    mutating func clear() {
        isActive = false
        pipelineID = nil
        acquiredGeneration = nil
        projectedGeneration = nil
    }

    private mutating func reconcile() -> Decision {
        guard let acquiredGeneration, let projectedGeneration else {
            return .pending
        }
        defer { clear() }
        if projectedGeneration == acquiredGeneration {
            return .acknowledge(acquiredGeneration)
        }
        if projectedGeneration > acquiredGeneration {
            return .replace(projectedGeneration)
        }
        return .retain(acquiredGeneration)
    }
}

/// The Agent detail screen's session pipeline: a full interactive terminal
/// over the Host's terminal channel — raw PTY bytes into the view through a
/// `TerminalByteFeed`, keystrokes back out, geometry changes as SSH
/// window-change on the live channel.
///
/// Nothing starts until the terminal view's first size report (the PTY opens
/// with real cols/rows). A later resize never
/// restarts anything: it rides in-band, which is the whole point of the PTY.
/// One session per run; the remote attach exiting (the user detached inside
/// the TUI, the pane closed) surfaces as `.ended` with reattach offered.
@MainActor
@Observable
final class AttachTerminalStore {
    enum Status: Equatable {
        /// Waiting for the terminal view's first layout to report cols/rows.
        case waitingForSize
        /// Opening the attach channel, and waiting for the remote attach to
        /// say something. Nothing is on the terminal yet.
        case connecting
        /// The new PTY Attach has produced output and owns the current input writer.
        case live
        /// The Host's connection dropped under the session; the store
        /// reattaches on its own once the Host has a new Transport (#523).
        case reconnecting
        /// The session ended remotely (clean detach or channel death); the
        /// message is user-facing and `retry()` reattaches.
        case ended(String)
        /// A kept Terminal lost its program. The attach comes back on its own
        /// once the new shell is up.
        case restarting
        /// The Terminal's program exited, so there is nothing to attach to.
        case finished
        /// `stop()` was called; terminal.
        case stopped
    }

    /// Where a surface stands in showing its terminal, on a Server Kind whose
    /// terminals keep their own size (ADR 0053): shown means fitted. A showing
    /// begins when the surface comes on screen in a foreground scene, and
    /// ends when it goes off screen or its scene goes to the background. A
    /// store that replaces this one carries it on, as it does `isViewed`.
    struct SizeShowing: Equatable, Sendable {
        /// The surface's scene went to the background and has not come back.
        var isSceneInBackground = false
        /// This showing takes the terminal's size on its own: as each attach
        /// opens, and for one it finds open. False once another client took
        /// the size during the showing, a take made on its own did not go
        /// through, or the user kept the other device's size; then only the
        /// notice's tap takes it, until the next showing.
        var fitsOnItsOwn = true
    }

    private(set) var status: Status = .waitingForSize
    /// How the terminal's size stands with a server that keeps its own, from
    /// the last session that said; nil for a Server Kind that sizes to the view.
    private(set) var sizeReport: TerminalSizeReport?
    private(set) var sizeShowing: SizeShowing
    /// What the view says while the live terminal shows at a size another
    /// device set, once that has held for a moment (ADR 0053); nil otherwise.
    private(set) var sizeNotice: TerminalSizeNotice?
    /// The byte pipe the terminal view consumes.
    let feed = TerminalByteFeed()
    /// What the remote program has asked of its terminal in this session.
    var modes: TerminalModeTracker { feed.modes.tracker }
    /// What the screen identifies this pipeline's surface by. Owned by the
    /// store and unique for its lifetime, so a replacement is always a
    /// different surface to SwiftUI.
    let surfaceID = TerminalSurfaceID()

    @ObservationIgnored private let target: TerminalAttachTarget
    @ObservationIgnored private let takeover: Bool
    @ObservationIgnored private var nextViewer: TerminalViewerRole
    @ObservationIgnored private var hasTakenOutput = false
    var hasRenderedOutput: Bool { hasTakenOutput }
    @ObservationIgnored private(set) var latestViewportText: String?
    private(set) var isViewed: Bool
    @ObservationIgnored private let input: TerminalInputController
    @ObservationIgnored private let observeOutput: @MainActor @Sendable (Data) -> Void
    @ObservationIgnored private let finishOutput: @MainActor @Sendable () -> Void
    @ObservationIgnored private let transportReady: @MainActor @Sendable (TerminalSurfaceID, UInt64) -> Void
    @ObservationIgnored private let runDidFinish: @MainActor @Sendable (TerminalSurfaceID) -> Void
    @ObservationIgnored private let runTerminal: TerminalSessionRunner

    @ObservationIgnored private var cols: Int?
    @ObservationIgnored private var rows: Int?
    private(set) var transportGeneration: UInt64?
    private(set) var acquiredTransportGeneration: UInt64?
    @ObservationIgnored private var attemptTransportGeneration: UInt64?
    var isAwaitingReattachTransport: Bool {
        (status == .reconnecting || status == .restarting) && attemptTransportGeneration == nil
    }
    @ObservationIgnored private var stopRequested = false
    @ObservationIgnored private var preservesPendingPasteOnStop = false
    @ObservationIgnored private var session: TerminalAttachSession?
    @ObservationIgnored private var inputGeneration: TerminalInputController.SessionGeneration?
    @ObservationIgnored private var sizeReportTask: Task<Void, Never>?
    @ObservationIgnored private let settleSizeNotice: @Sendable () async throws -> Void
    @ObservationIgnored private var sizeNoticeTask: Task<Void, Never>?
    @ObservationIgnored private var keptSizeOwner: String?
    @ObservationIgnored private var showingNumber: UInt64 = 0
    @ObservationIgnored private var opensFitted = false
    @ObservationIgnored private var fittedSession: TerminalAttachSession?
    @ObservationIgnored private var isFitting = false
    @ObservationIgnored private var isBeingReplaced = false
    @ObservationIgnored private var takenAwaySeen = 0
    @ObservationIgnored private var runTask: Task<Void, Never>?
    #if DEBUG
    private(set) var restorationTrace = AttachRestorationTrace()

    func adoptRestorationTrace(_ trace: AttachRestorationTrace) {
        restorationTrace = trace
    }
    #endif

    init(
        target: TerminalAttachTarget, takeover: Bool = false,
        viewer: TerminalViewerRole = .interactive, isViewed: Bool = true,
        sizeShowing: SizeShowing = SizeShowing(),
        input: TerminalInputController = TerminalInputController(),
        transportGeneration: UInt64? = nil,
        observeOutput: @escaping @MainActor @Sendable (Data) -> Void = { _ in },
        finishOutput: @escaping @MainActor @Sendable () -> Void = {},
        transportReady: @escaping @MainActor @Sendable (TerminalSurfaceID, UInt64) -> Void = {
            _, _ in
        },
        runDidFinish: @escaping @MainActor @Sendable (TerminalSurfaceID) -> Void = { _ in },
        settleSizeNotice: @escaping @Sendable () async throws -> Void = {
            try await Task.sleep(for: AttachTerminalStore.sizeNoticeSettle)
        },
        runTerminal: @escaping TerminalSessionRunner
    ) {
        self.target = target
        self.takeover = takeover
        nextViewer = viewer
        self.isViewed = isViewed
        self.sizeShowing = sizeShowing
        self.input = input
        self.transportGeneration = transportGeneration
        self.observeOutput = observeOutput
        self.finishOutput = finishOutput
        self.transportReady = transportReady
        self.runDidFinish = runDidFinish
        self.settleSizeNotice = settleSizeNotice
        self.runTerminal = runTerminal
        feed.onDisplayFactsChange = { [weak self] facts in
            guard let self, self.isViewed else { return }
            self.session?.setPresence(.factsChanged(facts))
        }
    }

    convenience init(
        target: String, takeover: Bool = false,
        input: TerminalInputController = TerminalInputController(),
        transportGeneration: UInt64? = nil,
        observeOutput: @escaping @MainActor @Sendable (Data) -> Void = { _ in },
        finishOutput: @escaping @MainActor @Sendable () -> Void = {},
        transportReady: @escaping @MainActor @Sendable (TerminalSurfaceID, UInt64) -> Void = {
            _, _ in
        },
        runDidFinish: @escaping @MainActor @Sendable (TerminalSurfaceID) -> Void = { _ in },
        runTerminal: @escaping TerminalSessionRunner
    ) {
        self.init(
            target: .agentPane(target),
            takeover: takeover,
            input: input,
            transportGeneration: transportGeneration,
            observeOutput: observeOutput,
            finishOutput: finishOutput,
            transportReady: transportReady,
            runDidFinish: runDidFinish,
            runTerminal: runTerminal)
    }

    /// The terminal view's geometry, reported on first layout and on every
    /// change (rotation, split view, keyboard). The first report opens the
    /// session; later changes ride the live channel as window-change.
    func viewDidResize(cols: Int, rows: Int) {
        guard cols > 0, rows > 0, cols != self.cols || rows != self.rows else { return }
        self.cols = cols
        self.rows = rows
        if runTask == nil {
            if status == .waitingForSize {
                #if DEBUG
                restorationTrace.emit(.initialResize, generation: transportGeneration)
                #endif
                start()
            }
            // .ended waits for retry(); .stopped is terminal.
        } else {
            session?.resize(cols: cols, rows: rows)
        }
    }

    /// Keystrokes from the terminal view, forwarded raw. Dropped while no
    /// session is live — there is nothing to type into yet.
    func send(_ keystrokes: Data) {
        input.send(keystrokes)
    }

    /// The app returned to the foreground.
    ///
    /// A short bounce asks the remote TUI to repaint without replacing the
    /// current session. Extended absences are recovered at the owner boundary
    /// instead, because this store cannot observe presentation and must not
    /// treat a byte handed to a sink object as proof that a frame was drawn.
    func recordViewportText(_ text: String) {
        latestViewportText = text
    }

    func didBecomeActive() {
        guard status == .live, let session, let cols, let rows, cols > 1 else { return }
        if session.isCoreViewer {
            if isViewed { session.setPresence(.viewed(feed.displayFacts)) }
            return
        }
        if session.sizeOwnership != nil || session.tmuxSend != nil {
            return
        }
        session.resize(cols: cols - 1, rows: rows)
        session.resize(cols: cols, rows: rows)
    }

    /// Reattaches after the session ended remotely.
    func retry() {
        guard case .ended = status, runTask == nil else { return }
        nextViewer = .interactive
        start()
    }

    /// The surface came on or off screen while its session stays attached.
    /// Going off gives back a size the view took; coming back in a foreground
    /// scene begins a showing, which takes it again (ADR 0053).
    func setViewed(_ viewed: Bool) {
        guard viewed != isViewed else { return }
        let wasShowing = isShowing
        isViewed = viewed
        session?.setPresence(viewed ? .viewed(feed.displayFacts) : .hidden)
        if !viewed { session?.sizeOwnership?.viewerLeft() }
        if !wasShowing, isShowing { beginShowing() }
    }

    /// The scene went to the background, the surface still on its screen: a
    /// size the view took is given back, and the showing ends. The notice
    /// goes with it: shown in the background, it would greet the user on the
    /// way back, just before the next showing takes the size again.
    func sceneDidEnterBackground() {
        sizeShowing.isSceneInBackground = true
        session?.sizeOwnership?.viewerLeft()
        updateSizeNotice()
    }

    /// The scene came back from the background: a surface still on its
    /// screen begins a new showing, which takes the size again.
    func sceneDidBecomeActive() {
        guard sizeShowing.isSceneInBackground else { return }
        sizeShowing.isSceneInBackground = false
        if isShowing { beginShowing() }
        updateSizeNotice()
    }

    /// The screen's owner is about to stop this store and open another in
    /// its place, as after a possible suspension. A showing that begins now,
    /// as the screen comes back, takes nothing for this store's attach, which
    /// would only give the size back as it stops: the attach that replaces
    /// it takes the size as it opens (ADR 0053).
    func willBeReplaced() {
        isBeingReplaced = true
        updateSizeNotice()
    }

    // MARK: Shown means fitted

    /// Someone sees the terminal: the surface is on screen, in a scene in
    /// the foreground. Nothing else ever takes the size on its own.
    private var isShowing: Bool { isViewed && !sizeShowing.isSceneInBackground }

    private func beginShowing() {
        showingNumber &+= 1
        sizeShowing.fitsOnItsOwn = true
        fittedSession = nil
        fitOpenSession()
    }

    /// Asked by the runner as an attach opens: whether it takes the size
    /// before its first output, so the first paint comes at the view's grid.
    private func fitsAsItOpens() -> Bool {
        guard isShowing, sizeShowing.fitsOnItsOwn, !stopRequested, !isBeingReplaced else { return false }
        opensFitted = true
        return true
    }

    /// Takes the size on its own for the session in hand, which did not take
    /// it as it opened: once per showing and session, while the showing
    /// still does.
    private func fitOpenSession() {
        guard isShowing, sizeShowing.fitsOnItsOwn, !stopRequested, !isBeingReplaced, let session,
            fittedSession !== session, let ownership = session.sizeOwnership
        else { return }
        let fit = beginFit(of: session)
        updateSizeNotice()
        Task { [weak self] in
            guard let self else { return }
            // What began the showing can be followed at once by the screen
            // replacing this pipeline, as on coming back after a possible
            // suspension, or by the showing ending: the take then stays
            // home, since the attach would give it back as it stops.
            guard self.stillFits(fit, session) else {
                self.fitDropped(fit)
                return
            }
            let outcome = await ownership.fit()
            self.fitEnded(outcome, fit)
        }
    }

    /// Whether a take made on its own, about to go out, still has a showing
    /// to fit: the same showing and session, not stopping or being replaced.
    private func stillFits(_ fit: Fit, _ session: TerminalAttachSession) -> Bool {
        fit.showing == showingNumber && isShowing && !stopRequested && !isBeingReplaced && self.session === session
    }

    /// A take made on its own that never went out: it did not fail, so the
    /// showing still takes the size on its own, as a replacement opens.
    private func fitDropped(_ fit: Fit) {
        if fit.number == fitNumber { isFitting = false }
        updateSizeNotice()
    }

    /// A session that took the size as it opened: how that went counts as
    /// this showing's take. A showing that ended while it opened gives back
    /// what it took.
    private func followOpeningFit(of session: TerminalAttachSession, _ ownership: TerminalSizeOwnership) {
        let fit = beginFit(of: session)
        Task { [weak self] in
            let outcome = await ownership.opened()
            guard let self else { return }
            guard let outcome else {
                // It took nothing after all: take it now, as for any open one.
                guard self.fitNumber == fit.number else { return }
                self.isFitting = false
                self.fittedSession = nil
                self.fitOpenSession()
                self.updateSizeNotice()
                return
            }
            self.fitEnded(outcome, fit)
        }
        if !isShowing { ownership.viewerLeft() }
    }

    /// One take made on its own: the showing it counts for, and its place
    /// among them, since only the last one out holds the notice back.
    private struct Fit {
        let showing: UInt64
        let number: UInt64
    }

    @ObservationIgnored private var fitNumber: UInt64 = 0

    private func beginFit(of session: TerminalAttachSession) -> Fit {
        fittedSession = session
        isFitting = true
        fitNumber &+= 1
        return Fit(showing: showingNumber, number: fitNumber)
    }

    /// A take made on its own that did not go through is never made again on
    /// its own in the same showing: the notice offers it instead. One that
    /// this store's stop cut short, unsent or with its answer no longer
    /// awaited, did not fail: the stop was Heeler's, as when the screen's
    /// pipeline is replaced while shown, and the store that replaces this one
    /// takes the size as its attach opens. A refusal is the server's answer,
    /// whenever it comes.
    private func fitEnded(_ outcome: TerminalSizeTake, _ fit: Fit) {
        if fit.number == fitNumber { isFitting = false }
        let cutShort = stopRequested && outcome != .refused
        if outcome != .taken, fit.showing == showingNumber, !cutShort { sizeShowing.fitsOnItsOwn = false }
        updateSizeNotice()
    }

    // MARK: Size set elsewhere

    /// How long a size set elsewhere holds before the notice shows.
    nonisolated static let sizeNoticeSettle: Duration = .seconds(1)

    /// Takes the terminal's size for this view, as the notice offers. Sent
    /// once; the notice says how it ended, and only another tap tries again.
    func takeSize() {
        guard var notice = sizeNotice, notice.phase != .taking, let session,
            let ownership = session.sizeOwnership
        else { return }
        notice.phase = .taking
        sizeNotice = notice
        let takenAway = takenAwaySeen
        Task { [weak self] in
            let outcome = await ownership.take()
            self?.sizeTakeEnded(outcome, on: session, takenAwayAtTap: takenAway)
        }
    }

    /// The user chose to keep the size the other device set: the notice
    /// stays away until another client takes the size, or the sizes agree,
    /// and this showing takes it on its own no more.
    func dismissSizeNotice() {
        guard sizeNotice != nil || sizeNoticeTask != nil else { return }
        keptSizeOwner = sizeReport?.owner
        if isShowing { sizeShowing.fitsOnItsOwn = false }
        hideSizeNotice()
    }

    private func receiveSizeReport(_ report: TerminalSizeReport, from session: TerminalAttachSession) {
        guard self.session === session else { return }
        // Another client took the size while this showing had it, or was
        // taking it: it stays theirs until the user taps, for the rest of the
        // showing, a reattach included.
        if report.takenAway > takenAwaySeen, isShowing { sizeShowing.fitsOnItsOwn = false }
        takenAwaySeen = report.takenAway
        sizeReport = report
        updateSizeNotice()
    }

    /// Shows the notice once a live terminal's size has been set elsewhere
    /// for a moment, and hides it as soon as it is not.
    private func updateSizeNotice() {
        if sizeReport?.isSetElsewhere != true || sizeReport?.owner != keptSizeOwner {
            keptSizeOwner = nil
        }
        guard wantsSizeNotice, let server = sizeReport?.server else {
            hideSizeNotice()
            return
        }
        if var notice = sizeNotice {
            notice.server = server
            sizeNotice = notice
            return
        }
        guard sizeNoticeTask == nil else { return }
        sizeNoticeTask = Task { [weak self, settle = settleSizeNotice] in
            do { try await settle() } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.sizeNoticeTask = nil
            guard self.wantsSizeNotice, self.sizeNotice == nil, let server = self.sizeReport?.server else { return }
            self.sizeNotice = TerminalSizeNotice(server: server, phase: .offered)
        }
    }

    /// A live terminal at a size set elsewhere, with nothing of its own on
    /// the way: no take out, no replacement coming, and its scene in the
    /// foreground, where the next showing would take the size anyway.
    private var wantsSizeNotice: Bool {
        status == .live && session?.sizeOwnership != nil && sizeReport?.isSetElsewhere == true
            && keptSizeOwner == nil && !isFitting && !isBeingReplaced && !sizeShowing.isSceneInBackground
    }

    private func hideSizeNotice() {
        sizeNoticeTask?.cancel()
        sizeNoticeTask = nil
        sizeNotice = nil
    }

    private func sizeTakeEnded(
        _ outcome: TerminalSizeTake, on session: TerminalAttachSession, takenAwayAtTap: Int
    ) {
        guard self.session === session else { return }
        guard let failure = Self.sizeTakeFailure(outcome) else {
            // The user took it back: this showing fits it on its own again,
            // as a reattach opens, unless another client took it after the
            // tap. The take's own owner change usually hid the notice before
            // its answer came.
            if isShowing, takenAwaySeen == takenAwayAtTap {
                sizeShowing.fitsOnItsOwn = true
                fittedSession = session
            }
            if sizeNotice?.phase == .taking { hideSizeNotice() }
            return
        }
        guard var notice = sizeNotice, notice.phase == .taking else { return }
        notice.phase = .failed(failure)
        sizeNotice = notice
    }

    /// What the notice says of a take that did not go through.
    static func sizeTakeFailure(_ outcome: TerminalSizeTake) -> String? {
        switch outcome {
        case .taken:
            nil
        case .refused:
            String(localized: "The Host turned down the new size.")
        case .notSent:
            String(localized: "The Host isn't connected right now.")
        case .unknown:
            String(localized: "The Host didn't answer. The size may still change.")
        }
    }

    /// Ends the session by explicit close (only `end()` runs the channel's
    /// teardown; abandoning the session does not) and waits for the teardown.
    /// Terminal: the detail screen creates a fresh store after a Host
    /// reconnect.
    ///
    /// The run task is also cancelled: before a session exists it can be
    /// queued for the Host's terminal channel, and teardown must abort that
    /// wait rather than sit behind whoever holds the channel — a stop must
    /// never depend on the channel becoming available.
    func stop(preservingPendingPaste: Bool = false) async {
        stopRequested = true
        preservesPendingPasteOnStop = preservingPendingPaste
        if let session {
            await session.end()
        }
        if let task = runTask {
            task.cancel()
            await task.value
        }
        status = .stopped
    }

    func stopDetached(preservingPendingPaste: Bool = false) {
        stopRequested = true
        preservesPendingPasteOnStop = preservingPendingPaste
        let activeSession = session
        let activeTask = runTask
        finishSession(inputGeneration)
        activeTask?.cancel()
        status = .stopped
        if activeSession != nil || activeTask != nil {
            Task.detached(priority: .utility) {
                if let activeSession {
                    await activeSession.end()
                }
                await activeTask?.value
            }
        }
    }

    private func start() {
        status = .connecting
        runTask = Task { await self.run() }
    }

    /// One session lifetime: open at the current geometry, pump output until
    /// the stream ends, surface how it ended.
    ///
    /// A connection lost under a session that had its Transport reattaches
    /// instead of ending (#523): the Host redials behind a status that still
    /// reads connected, so "Session Ended" would sit over a Host that is
    /// already coming back. The runner waits for the next Transport, so the
    /// wait ends in a new session or in the Host's own failure. A lost attach
    /// also makes the Host redial, so reattaches that never get the remote to
    /// paint are bounded: a link that keeps failing ends the session rather
    /// than redialing the Host forever.
    private func run() async {
        defer {
            runTask = nil
            runDidFinish(surfaceID)
        }
        var reattachesSinceLive = 0
        var lastFailedGeneration: UInt64?
        var sameGenerationRetries = 0
        while true {
            guard let cols, let rows else { return }
            attemptTransportGeneration = nil
            do {
                try await attach(cols: cols, rows: rows)
            } catch TmuxPaneFeed.End.moved {
                guard !stopRequested else { return }
                status = .connecting
                nextViewer = .resumed
                continue
            } catch TerminalProgramEnd.restarted {
                guard !stopRequested else { return }
                reattachesSinceLive = 0
                lastFailedGeneration = nil
                sameGenerationRetries = 0
                status = .restarting
                nextViewer = .resumed
                continue
            } catch TerminalProgramEnd.finished {
                guard !stopRequested else { return }
                status = .finished
                return
            } catch {
                guard !stopRequested else { return }
                if status == .live {
                    reattachesSinceLive = 0
                    lastFailedGeneration = nil
                    sameGenerationRetries = 0
                }
                if let failedGeneration = attemptTransportGeneration, Self.isConnectionLoss(error) {
                    if failedGeneration == lastFailedGeneration {
                        if sameGenerationRetries < Self.sameGenerationReattachLimit {
                            let retryIndex = sameGenerationRetries
                            sameGenerationRetries += 1
                            status = .reconnecting
                            nextViewer = .resumed
                            let backoff = Self.sameGenerationBackoff(for: retryIndex)
                            do {
                                try await Task.sleep(for: backoff)
                            } catch {
                                return
                            }
                            guard !stopRequested else { return }
                            continue
                        }
                    } else if reattachesSinceLive < Self.reattachLimit {
                        lastFailedGeneration = failedGeneration
                        sameGenerationRetries = 0
                        reattachesSinceLive += 1
                        status = .reconnecting
                        nextViewer = .resumed
                        continue
                    }
                }
                status = .ended(Self.message(for: error))
                return
            }
            guard !stopRequested else { return }
            status = .ended(String(localized: "The session ended."))
            return
        }
    }

    private func attach(cols: Int, rows: Int) async throws {
        let wasViewed = isViewed
        let viewer = isViewed ? nextViewer : .resumed
        // A viewer back from a dropped line takes the size only once someone
        // acts on it. One attached hidden that came into view while it was
        // opening is someone acting on it.
        let reportsOnceOpen = !isViewed || viewer == .interactive
        let request = TerminalAttachRequest(
            target: target, takeover: takeover, viewer: viewer, isViewed: isViewed,
            displayFacts: isViewed ? feed.displayFacts : nil,
            surfaceHasHistory: hasTakenOutput, cols: cols, rows: rows)
        let operation: TerminalSessionOperation = { [weak self] session in
            guard let self else {
                await session.end()
                return
            }
            try await self.consume(
                session, wasViewed: wasViewed, reportsOnceOpen: reportsOnceOpen,
                initialCols: cols, initialRows: rows)
        }
        let transportReady: @MainActor @Sendable (UInt64) -> Void = { [weak self] generation in
            guard let self else { return }
            self.transportGeneration = generation
            self.acquiredTransportGeneration = generation
            self.attemptTransportGeneration = generation
            self.transportReady(self.surfaceID, generation)
            #if DEBUG
            self.restorationTrace.emit(.transportAcquired, generation: generation)
            #endif
        }
        let programLost: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self, !self.stopRequested else { return }
            self.status = .restarting
        }
        #if DEBUG
        let handler = TerminalSessionHandler(
            transportReady: transportReady,
            programLost: programLost,
            traceEvents: AttachRestorationTraceEvents(
                trace: restorationTrace,
                generation: { [weak self] in self?.acquiredTransportGeneration }),
            operation)
        #else
        let handler = TerminalSessionHandler(
            transportReady: transportReady, programLost: programLost, operation)
        #endif
        opensFitted = false
        try await runTerminal(request, handler.fittingSize { [weak self] in self?.fitsAsItOpens() ?? false })
    }

    /// Reattaches in a row that may fail before the remote paints: one for
    /// the loss itself and one more for a redial that lands on a link still
    /// recovering.
    private static let reattachLimit = 2
    private static let sameGenerationReattachLimit = 2

    private static func sameGenerationBackoff(for retryIndex: Int) -> Duration {
        let baseMillis: Int = retryIndex == 0 ? 250 : 750
        let jitterMillis = Int.random(in: 0...100)
        return .milliseconds(baseMillis + jitterMillis)
    }

    /// The connection under the session dropped or was replaced, as opposed
    /// to the remote attach ending or refusing: the Host's next Transport
    /// can carry a reattach.
    private static func isConnectionLoss(_ error: any Error) -> Bool {
        switch error as? TransportError {
        case .sshUnreachable, .timedOut, .cancelled, .herdrCoreInventoryStale: true
        default: false
        }
    }

    private func consume(
        _ session: TerminalAttachSession,
        wasViewed: Bool,
        reportsOnceOpen: Bool,
        initialCols: Int,
        initialRows: Int
    ) async throws {
        defer { finishOutput() }
        if stopRequested {
            await session.end()
            return
        }
        self.session = session
        takenAwaySeen = 0
        if let reports = session.sizeReports {
            sizeReportTask = Task { [weak self] in
                for await report in reports {
                    self?.receiveSizeReport(report, from: session)
                }
            }
        }
        if let ownership = session.sizeOwnership {
            if opensFitted {
                followOpeningFit(of: session, ownership)
            } else {
                fitOpenSession()
            }
        }
        opensFitted = false
        // A new attach sets its own modes; the old attach's are not its.
        feed.modes.reset()
        func beginInput() -> TerminalInputController.SessionGeneration? {
            let generation = input.beginSession(
                writer: { data in session.send(data) },
                scroller: { sequence, rows in
                    session.scroll(sequence, rows: rows)
                },
                discardPendingScroll: { session.discardPendingScroll() },
                acknowledgedWriter: { data in try await session.sendAcknowledged(data) },
                tmuxSend: session.tmuxSend,
                paster: session.paster)
            self.inputGeneration = generation
            return generation
        }
        // A reattach opens its channel while the screen still shows the lost
        // session, and a kept restart shows the program that ended. A key typed
        // at that screen would answer whatever the pane has moved on to, so its
        // input begins with the new output, as a session's does whose first
        // output is its first paint.
        var inputGeneration =
            status == .reconnecting || status == .restarting || session.inputBeginsWithOutput
            ? nil : beginInput()
        if let latestCols = cols, let latestRows = rows,
            latestCols != initialCols || latestRows != initialRows
        {
            // The view resized while the channel was coming up; catch the
            // remote PTY up to the latest geometry.
            session.resize(cols: latestCols, rows: latestRows)
        }
        if isViewed, reportsOnceOpen {
            session.setPresence(.viewed(feed.displayFacts))
        } else if !isViewed, wasViewed {
            // The window left while the attach was opening, before there was
            // a session to receive setViewed(false). Retain it without focus.
            session.setPresence(.hidden)
        }

        let (coalescedOutput, outputProducer) = CoalescedOutput.stream(from: session.output)
        defer { outputProducer.cancel() }

        do {
            for try await bytes in coalescedOutput {
                if status == .connecting || status == .reconnecting || status == .restarting {
                    inputGeneration = inputGeneration ?? beginInput()
                    status = .live
                    if let inputGeneration { input.sessionDidBecomeLive(inputGeneration) }
                    updateSizeNotice()
                }
                #if DEBUG
                restorationTrace.emit(.firstOutputBytes, generation: acquiredTransportGeneration)
                #endif
                if !bytes.isEmpty {
                    observeOutput(bytes)
                }
                if !hasTakenOutput {
                    hasTakenOutput = true
                }
                feed.write(bytes, consumed: { session.outputConsumed($0) })
                if let inputGeneration, modes.hasNamedWin32InputMode {
                    input.sessionDidPaint(inputGeneration)
                }
            }
        } catch {
            finishSession(inputGeneration)
            throw error
        }
        finishSession(inputGeneration)
    }

    private func finishSession(_ inputGeneration: TerminalInputController.SessionGeneration?) {
        self.session = nil
        sizeReportTask?.cancel()
        sizeReportTask = nil
        fittedSession = nil
        isFitting = false
        hideSizeNotice()
        guard let inputGeneration else { return }
        input.endSession(
            inputGeneration,
            preservingPendingPaste: preservesPendingPasteOnStop)
        if self.inputGeneration == inputGeneration {
            self.inputGeneration = nil
        }
    }

    static func message(for error: any Error) -> String {
        switch error {
        case TransportError.sshUnreachable:
            String(localized: "The Host is not connected.")
        case TransportError.terminalChannelAlreadyOpen:
            String(localized: "Another terminal is already open on this Host.")
        case TransportError.timedOut:
            String(localized: "The Host did not answer in time.")
        case TransportError.cancelled:
            // Attach is cancelled under the user when the Host's connection
            // is replaced or wound down, not when the user cancels.
            String(localized: "The Host's connection was reset.")
        case let error as TransportError:
            // Includes `attachExited`, which quotes herdr's own last line
            // (#431), and `herdrBinaryNotFound`.
            error.presentation.message
        default:
            String(localized: "The session failed.")
        }
    }
}

private enum CoalescedOutput {
    private static let maximumBatchBytes = 96 * 1_024
    private static let burstThresholdBytes = 1_024
    private static let burstWindow = Duration.milliseconds(5)

    private struct Buffer: ~Copyable {
        var chunks: [Data] = []
        var totalBytes = 0
        var finished = false
        var failure: (any Error)?
        var waiter: CheckedContinuation<Void, Never>?
        var deliveredCount = 0
        var lastDeliveredBytes = 0
    }

    private final class StateBox: Sendable {
        let state = Mutex(Buffer())
    }

    static func stream(
        from source: AsyncThrowingStream<Data, any Error>
    ) -> (stream: AsyncThrowingStream<Data, any Error>, producer: Task<Void, Never>) {
        let box = StateBox()
        let producer = Task.detached(priority: .userInitiated) {
            do {
                for try await chunk in source {
                    let waiter = box.state.withLock { buffer -> CheckedContinuation<Void, Never>? in
                        buffer.chunks.append(chunk)
                        buffer.totalBytes += chunk.count
                        let pending = buffer.waiter
                        buffer.waiter = nil
                        return pending
                    }
                    waiter?.resume()
                }
                let waiter = box.state.withLock { buffer -> CheckedContinuation<Void, Never>? in
                    buffer.finished = true
                    let pending = buffer.waiter
                    buffer.waiter = nil
                    return pending
                }
                waiter?.resume()
            } catch {
                let waiter = box.state.withLock { buffer -> CheckedContinuation<Void, Never>? in
                    buffer.failure = error
                    buffer.finished = true
                    let pending = buffer.waiter
                    buffer.waiter = nil
                    return pending
                }
                waiter?.resume()
            }
        }
        let output = AsyncThrowingStream<Data, any Error> { continuation in
            let consumer = Task.detached(priority: .userInitiated) {
                while !Task.isCancelled {
                    let needsWait = box.state.withLock { buffer in
                        buffer.chunks.isEmpty && !buffer.finished
                    }
                    if needsWait {
                        await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
                            let parked = box.state.withLock { buffer -> Bool in
                                guard buffer.chunks.isEmpty && !buffer.finished else { return false }
                                buffer.waiter = waiter
                                return true
                            }
                            if !parked { waiter.resume() }
                        }
                    }
                    if Task.isCancelled { break }
                    let shouldCoalesce = box.state.withLock { buffer -> Bool in
                        buffer.deliveredCount > 0
                            && buffer.lastDeliveredBytes >= Self.burstThresholdBytes
                            && !buffer.finished
                            && buffer.totalBytes < Self.maximumBatchBytes
                    }
                    if shouldCoalesce {
                        try? await Task.sleep(for: Self.burstWindow)
                    }
                    let outcome = box.state.withLock { buffer -> (Data?, Bool, (any Error)?) in
                        if !buffer.chunks.isEmpty {
                            let batch: Data
                            if buffer.chunks.count == 1 {
                                batch = buffer.chunks[0]
                            } else {
                                var combined = Data()
                                combined.reserveCapacity(buffer.totalBytes)
                                for chunk in buffer.chunks {
                                    combined.append(chunk)
                                }
                                batch = combined
                            }
                            buffer.chunks.removeAll(keepingCapacity: true)
                            buffer.totalBytes = 0
                            buffer.deliveredCount &+= 1
                            buffer.lastDeliveredBytes = batch.count
                            return (batch, false, nil)
                        }
                        if buffer.finished {
                            return (nil, true, buffer.failure)
                        }
                        return (nil, false, nil)
                    }
                    if let batch = outcome.0 {
                        continuation.yield(batch)
                    } else if outcome.1 {
                        if let failure = outcome.2 {
                            continuation.finish(throwing: failure)
                        } else {
                            continuation.finish()
                        }
                        return
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                consumer.cancel()
                producer.cancel()
                let waiter = box.state.withLock { buffer -> CheckedContinuation<Void, Never>? in
                    buffer.finished = true
                    let pending = buffer.waiter
                    buffer.waiter = nil
                    return pending
                }
                waiter?.resume()
            }
        }
        return (output, producer)
    }
}
