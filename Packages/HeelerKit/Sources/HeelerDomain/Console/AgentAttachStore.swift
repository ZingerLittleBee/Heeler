import Foundation
import Observation
#if canImport(UIKit)
import UIKit
#endif
import UniformTypeIdentifiers
import HeelerChatCore
import HeelerCore

package typealias AttachmentStageProgressHandler = @Sendable (AttachmentStageProgress) async -> Void
package typealias ImageStager =
    @Sendable (PreparedImage, AttachmentStageProgressReporter) async throws -> StagedImage
package typealias FileStager =
    @Sendable (PreparedFile, AttachmentStageProgressReporter) async throws -> StagedFile

package struct AttachmentStageProgressReporter: Sendable {
    private let handler: AttachmentStageProgressHandler

    package init(_ handler: @escaping AttachmentStageProgressHandler) {
        self.handler = handler
    }

    package func report(_ progress: AttachmentStageProgress) async {
        await handler(progress)
    }
}

@MainActor
package protocol AttachmentClipboard {
    func copy(_ path: String) throws
}

@MainActor
package struct SystemAttachmentClipboard: AttachmentClipboard {
    package static let lifetime: TimeInterval = 24 * 60 * 60

    package func copy(_ path: String) throws {
        #if canImport(UIKit)
        UIPasteboard.general.setItems(
            [[UTType.plainText.identifier: path]],
            options: [
                .localOnly: true,
                .expirationDate: Date().addingTimeInterval(Self.lifetime),
            ])
        #endif
    }
}

package typealias AttachLinkOpener = @MainActor @Sendable (URL) async -> Bool

package struct AttachLinkOpenFailure: Identifiable, Equatable {
    package let link: AttachLink

    package var id: String { link.id }
    package var message: String {
        String(localized: "The link to \(link.host) couldn't be opened. You can copy it instead.")
    }

    package init(
        link: AttachLink
    ) {
        self.link = link
    }
}

/// Owns the complete Agent Attach interaction: terminal lifetime, reconnect
/// replacement, close, and deterministic leave ordering. The view only
/// forwards UI events. The Composer and its staging belong to the Agent's
/// `AgentComposerSession`, which outlives any one Attach.
@MainActor
@Observable
package final class AgentAttachStore {
    /// Attach presence and leave cleanup are related, but not interchangeable.
    /// A recovery may become invalid off stage before SwiftUI delivers the
    /// real leave callback. That transition requires a later full terminal
    /// replacement, while `leave()` still owns the interaction cleanup.
    private enum LifecycleState {
        case active
        case rejoinRequired
        case left
    }

    private let target: String
    private let runTerminal: TerminalSessionRunner
    private let linkIndex: AttachLinkIndex
    private struct FileVerdict: Equatable {
        enum State { case exists, missing, unknown }

        let state: State
        var status: RemoteFileStatus?
    }

    private static let unsettledFileRecheck = Duration.seconds(10)
    private let now: @Sendable () -> ContinuousClock.Instant
    private var verdictDirectory: String?
    private var fileVerdicts: [String: FileVerdict] = [:]
    @ObservationIgnored private var fileCheckTimes: [String: ContinuousClock.Instant] = [:]
    /// Whether this screen is still the Console's current detail. The
    /// router's path is the ground truth SwiftUI's appear/disappear
    /// callbacks lack: they hand out spurious pairs amid navigation churn,
    /// on departing screens as well as staying ones.
    private let isOnStage: () -> Bool
    /// The picture of a live terminal the screen took as its scene left the
    /// foreground. Only a return after a possible suspension uses it, in
    /// this store or, once the teardown evicted it, in the store that
    /// replaces it; any other return throws it away (#446).
    private let lastFrames: TerminalLastFrameKeeper

    package private(set) var terminal: AttachTerminalStore
    package let input: TerminalInputController
    package let close: ClosePaneStore
    package private(set) var attachLinkOpenFailure: AttachLinkOpenFailure?

    private var transportGeneration: UInt64?
    private var lifecycleTask: Task<Void, Never>?
    private var lifecycleID: UInt64 = 0
    private var attachLinkOpenTask: Task<Void, Never>?
    private var attachLinkOpenID: UInt64 = 0
    private var lifecycleState = LifecycleState.active
    @ObservationIgnored private var reportedGrid: (cols: Int, rows: Int)?
    @ObservationIgnored private var uncoveredRows: Int?
    /// Owns recovery presentation for the latest scheduled replacement. Its
    /// predecessor may still be stopping, but an older queued transition cannot
    /// clear the token a newer transition installed. This is presentation
    /// state, not a transport claim: while it exists the screen must show
    /// recovery instead of the predecessor's stale `.live` state and its empty
    /// overlay.
    private var terminalRecoveryOwner: UUID?
    /// A possible-suspension activation observed by the selected screen is also
    /// a claim that this lifecycle is current. SwiftUI can still deliver a
    /// delayed disappear from the foreground mount after that claim, without a
    /// balancing appear. Only that recovery may survive such an on-stage leave;
    /// ordinary replacement and rejoin transitions keep their existing teardown
    /// semantics.
    private var activationRecoveryOwnsOnStageLifecycle = false
    /// Joins the independently scheduled readiness projection and terminal
    /// waiter for the exact foreground-recovery pipeline.
    private var activationRecovery = TerminalRecoveryGenerationLatch()
    /// The app activation this store last answered. A screen rebuilt over
    /// the same store, as on the way back from Changes, reports the latest
    /// activation again; answering it twice would replace a live terminal.
    private var answeredActivation: UInt64?
    #if DEBUG
    /// Created at the possible-suspension activation edge and retained until
    /// the replacement that actually publishes adopts it, or recovery is
    /// definitively abandoned off stage.
    package private(set) var pendingForegroundRecoveryTrace: AttachRestorationTrace?
    /// Replacement pipelines published so far: a transition that lost
    /// ownership must publish none.
    package private(set) var publishedReplacementCount = 0
    #endif

    package init(
        target: String,
        paneTitle: String,
        transportGeneration: UInt64?,
        isOnStage: @escaping () -> Bool,
        runTerminal: @escaping TerminalSessionRunner,
        closePane: @escaping () async throws -> Void,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) {
        let input = TerminalInputController()
        self.target = target
        self.now = now
        let lastFrames = TerminalLastFrameKeeper(sleep: sleep, now: now)
        self.lastFrames = lastFrames
        self.isOnStage = isOnStage
        self.runTerminal = runTerminal
        self.transportGeneration = transportGeneration
        self.input = input
        let linkIndex = AttachLinkIndex()
        self.linkIndex = linkIndex
        terminal = Self.makeTerminal(
            target: target, input: input, transportGeneration: transportGeneration,
            runTerminal: runTerminal, linkIndex: linkIndex,
            runDidFinish: { pipelineID in lastFrames.pipelineDidFinish(pipelineID) })
        close = ClosePaneStore(paneTitle: paneTitle, close: closePane)
        lastFrames.onPipelineFinish = { [weak self] pipelineID in
            self?.recoveryPipelineDidFinish(pipelineID)
        }
    }

    package var terminalID: TerminalSurfaceID {
        terminal.surfaceID
    }

    /// What the screen should say about the terminal.
    ///
    /// A stopped terminal on a screen that has *not* left is one `rejoin()` is
    /// already replacing, so it reads as connecting: the alternative is a black
    /// surface with no overlay and nothing to say for itself. A screen that has
    /// left or is no longer the router's current detail keeps the real status —
    /// it is on its way off stage and must not flash a spinner on the way out.
    package var terminalStatus: AttachTerminalStore.Status {
        guard lifecycleState == .active, isOnStage() else { return terminal.status }
        if terminalRecoveryOwner != nil {
            return .connecting
        }
        if terminal.status == .stopped {
            return .connecting
        }
        return terminal.status
    }

    package var terminalFeed: TerminalByteFeed {
        terminal.feed
    }

    // MARK: The last frame (#446)

    /// Keeps a picture of the terminal as it last drew, taken as the scene
    /// leaves the foreground. Only a live terminal that has drawn is worth
    /// keeping: a picture of a connecting or ended one would say something
    /// it no longer means.
    package func keepLastFrame(_ frame: TerminalLastFrame) {
        guard lifecycleState == .active, terminalRecoveryOwner == nil,
            terminal.status == .live, terminal.hasRenderedOutput
        else {
            // Nor may an older picture answer for what the terminal is now.
            lastFrames.forgetKept()
            return
        }
        lastFrames.keep(frame, of: terminal.surfaceID)
    }

    package func forgetKeptLastFrame() {
        lastFrames.forgetKept()
    }

    /// What the screen shows in place of the terminal while a foreground
    /// recovery rebuilds it, or nil when the terminal speaks for itself.
    ///
    /// The picture stands in only while the replacement is on its way: it
    /// goes for good once the new terminal's surface shows text, and never
    /// covers a terminal that ended, finished or is no longer this screen's,
    /// so a Host that did not come back is never shown as one that did.
    package var lastFrame: TerminalLastFrame? {
        guard lifecycleState == .active, isOnStage() else { return nil }
        if terminalRecoveryOwner != nil { return lastFrames.shownFrame }
        return lastFrames.frame(over: terminal.surfaceID, status: terminal.status)
    }

    /// Gives up the picture this store kept, for the store that replaces it
    /// after the grace period's teardown evicted this one (#446). Only once,
    /// and only a picture of the pipeline this store still holds.
    package func takeLastFrame() -> TerminalLastFrame? {
        lastFrames.handOver(of: terminal.surfaceID)
    }

    /// Shows the picture an evicted store handed over while this store's
    /// first attach connects, on the same terms as its own recovery: until
    /// its surface shows text, its attach ends, or the limit passes.
    package func showLastFrame(_ frame: TerminalLastFrame) {
        guard lifecycleState == .active, !terminal.showsText else { return }
        lastFrames.showHanded(frame)
    }

    /// A recovery pipeline's run ended. Only the terminal on screen ending on
    /// its own ends the picture: a pipeline stopped for its replacement, by
    /// a newer Transport or a later recovery, hands the same wait on, and
    /// one stopped because the store left hands it to the store that
    /// replaces this one.
    private func recoveryPipelineDidFinish(_ pipelineID: TerminalSurfaceID) {
        guard lifecycleState == .active, terminalRecoveryOwner == nil, terminal.surfaceID == pipelineID
        else { return }
        lastFrames.drop()
        lastFrames.forgetCarried(of: pipelineID)
    }

    #if DEBUG
    package func terminalDidBecomeVisible() {
        terminal.restorationTrace.emit(.agentDetailVisible, generation: terminal.transportGeneration)
    }

    package func agentSnapshotSwitcherDidBecomeAvailable() {
        terminal.restorationTrace.emit(
            .agentSnapshotSwitcherAvailable,
            generation: terminal.transportGeneration)
    }

    package func terminalSurfaceDidAttach() {
        terminal.restorationTrace.emit(.terminalSurfaceAttached, generation: terminal.transportGeneration)
    }
    #endif

    package var attachLinks: [AttachLink] {
        linkIndex.links
    }

    package var scannedFilePaths: [String] {
        linkIndex.filePaths
    }

    package var attachFiles: [AttachFile] {
        let listed = linkIndex.filePaths.filter {
            guard let state = fileVerdicts[$0]?.state else { return false }
            return state != .missing
        }
        return AttachFilePathCheck.droppingFragments(of: listed).map { path in
            let status = fileVerdicts[path]?.status
            return AttachFile(
                path: path, isDirectory: status?.kind == .directory,
                modified: status?.modificationTime.map { Date(timeIntervalSince1970: TimeInterval($0)) })
        }
    }

    package var uncheckedFilePathCount: Int {
        linkIndex.filePaths.count { fileVerdicts[$0] == nil }
    }

    package var nextFilePathRecheckDelay: Duration? {
        let scanned = linkIndex.filePaths
        var earliest: ContinuousClock.Instant?
        for path in scanned {
            guard let verdict = fileVerdicts[path], let checkedAt = fileCheckTimes[path] else { return .zero }
            guard verdict.state != .exists else { continue }
            if let current = earliest {
                if checkedAt < current { earliest = checkedAt }
            } else {
                earliest = checkedAt
            }
        }
        guard let earliest else { return nil }
        let remaining = Self.unsettledFileRecheck - earliest.duration(to: now())
        return remaining > .zero ? remaining + .milliseconds(50) : .milliseconds(100)
    }

    package func checkFilePaths(directory: String?, files: ChatHostFiles, force: Bool = false) async {
        if directory != verdictDirectory {
            verdictDirectory = directory
            fileVerdicts.removeAll()
            fileCheckTimes.removeAll()
        }
        let scanned = linkIndex.filePaths
        for path in fileVerdicts.keys where !scanned.contains(path) {
            fileVerdicts[path] = nil
            fileCheckTimes[path] = nil
        }
        let currentNow = now()
        let pending = scanned.filter { path in
            guard let verdict = fileVerdicts[path], let checkedAt = fileCheckTimes[path] else { return true }
            guard verdict.state != .exists else { return false }
            return force || checkedAt.duration(to: currentNow) >= Self.unsettledFileRecheck
        }
        guard !pending.isEmpty else { return }
        let home = try? await files.home()
        for path in pending {
            guard !Task.isCancelled else { return }
            let verdict: FileVerdict
            do {
                switch try await AttachFilePathCheck.check(path, directory: directory, home: home, files: files) {
                case .exists(let status): verdict = FileVerdict(state: .exists, status: status)
                case .missing: verdict = FileVerdict(state: .missing)
                case .unresolved: verdict = FileVerdict(state: .unknown)
                }
            } catch is CancellationError {
                return
            } catch {
                verdict = FileVerdict(state: .unknown)
            }
            fileCheckTimes[path] = now()
            if fileVerdicts[path] != verdict { fileVerdicts[path] = verdict }
        }
    }

    package var pendingPaste: TerminalInputController.PasteReview? {
        input.pendingPaste
    }

    package var canConfirmPaste: Bool {
        terminal.status == .live && input.canConfirmPaste && acceptsInput
    }

    /// Input reaches the terminal only once it speaks for itself: while the
    /// last frame stands in for it, what the user types answers a screen the
    /// Agent may have moved on from (#446).
    private var acceptsInput: Bool { lastFrame == nil }

    package var pasteErrorMessage: String? {
        input.pasteErrorMessage
    }

    package var closeFailureMessage: String? {
        guard case .failed(let message) = close.state else { return nil }
        return message
    }

    /// A size report from a screen that has left or moved off stage must not
    /// start anything: a departed view still lays out during its exit
    /// transition, before SwiftUI necessarily delivers `onDisappear`.
    package func viewDidResize(cols: Int, rows: Int, uncoveredRows: Int? = nil) {
        guard lifecycleState == .active, isOnStage() else { return }
        reportedGrid = (cols, rows)
        self.uncoveredRows = uncoveredRows
        terminal.viewDidResize(cols: cols, rows: rows)
    }

    @discardableResult
    private func uncoverGrid() -> Bool {
        guard lifecycleState == .active, let reportedGrid, let uncoveredRows, uncoveredRows > reportedGrid.rows
        else { return false }
        self.uncoveredRows = nil
        self.reportedGrid = (reportedGrid.cols, uncoveredRows)
        terminal.viewDidResize(cols: reportedGrid.cols, rows: uncoveredRows)
        return true
    }

    package var hasRenderedOutput: Bool {
        terminal.hasRenderedOutput
    }

    package var localViewportText: String? {
        terminal.latestViewportText
    }

    /// `surface` is the pipeline the reporting surface was built for: one
    /// being replaced can report its old screen once more on its way out,
    /// and that is not the current terminal's text.
    package func viewportTextDidChange(_ text: String, from surface: TerminalSurfaceID? = nil) {
        guard lifecycleState == .active, surface.map({ $0 == terminal.surfaceID }) ?? true else { return }
        terminal.recordViewportText(text)
        linkIndex.receiveViewportText(text, columns: terminal.gridColumns)
        // The replacement's surface shows something: from here on it is
        // newer than the picture, whatever becomes of it (#446).
        if terminalRecoveryOwner == nil { lastFrames.viewportDidChange(on: terminal) }
    }

    package func openAttachLink(_ link: AttachLink, using open: @escaping AttachLinkOpener) {
        guard lifecycleState == .active else { return }
        attachLinkOpenFailure = nil
        invalidateAttachLinkOpen()
        let openID = attachLinkOpenID
        attachLinkOpenTask = Task { @MainActor [weak self] in
            let accepted = await open(link.url)
            guard
                let self,
                !Task.isCancelled,
                self.lifecycleState == .active,
                self.attachLinkOpenID == openID
            else {
                return
            }
            self.attachLinkOpenTask = nil
            guard !accepted else { return }
            self.attachLinkOpenFailure = AttachLinkOpenFailure(link: link)
        }
    }

    package func copyFailedAttachLink(using copy: (String) -> Void) {
        guard let failure = attachLinkOpenFailure else { return }
        copy(failure.link.target)
        attachLinkOpenFailure = nil
    }

    package func dismissAttachLinkOpenFailure() {
        attachLinkOpenFailure = nil
    }

    /// Everything the surface writes: the user's keys, which the surface
    /// itself holds while the last frame stands in, and the terminal's own
    /// replies to the program's queries, which must reach it even then.
    package func send(_ keystrokes: Data) {
        terminal.send(keystrokes)
    }

    /// False when no live writer took the byte.
    @discardableResult
    package func sendEscapeKey() -> Bool {
        guard acceptsInput else { return false }
        return input.sendEscapeKey()
    }

    /// The Esc quick key, once the byte has left.
    @discardableResult
    package func sendEscapeKeyAcknowledged() async -> Bool {
        guard acceptsInput else { return false }
        return await input.sendEscapeKeyAcknowledged()
    }

    package func scroll(_ sequence: Data, rows: Int) {
        guard acceptsInput else { return }
        input.scroll(sequence, rows: rows)
    }

    package func requestPaste(_ text: String, bracketedPaste: Bool) {
        guard acceptsInput else { return }
        _ = input.requestPaste(text, bracketedPaste: bracketedPaste)
    }

    package func insertSnippet(_ text: String, bracketedPaste: Bool) {
        guard acceptsInput else { return }
        _ = input.insertSnippet(text, bracketedPaste: bracketedPaste)
    }

    package func insertReference(_ text: String) {
        guard acceptsInput else { return }
        input.insertReferenceWhenLive(text)
    }

    package func cancelPaste() {
        input.cancelPaste()
    }

    package func confirmPaste() {
        guard canConfirmPaste else { return }
        _ = input.confirmPaste()
    }

    package func clearPasteError() {
        input.clearPasteError()
    }

    /// A short foreground bounce keeps the current PTY and asks it to repaint.
    /// Once the app may have suspended, replace the complete terminal pipeline
    /// immediately: PTY Attach, input session ownership, byte feed and surface
    /// identity. The surrounding Attach interaction remains the same owner, so
    /// links and a reviewed Paste survive the recovery.
    /// `activation` identifies the app activation, answered once per store.
    package func didBecomeActive(activation: UInt64? = nil, afterPossibleSuspension: Bool = false) {
        guard lifecycleState == .active, isOnStage() else { return }
        if let activation {
            guard activation != answeredActivation else { return }
            answeredActivation = activation
        }
        guard !afterPossibleSuspension else {
            #if DEBUG
            if !activationRecovery.isActive {
                beginPendingForegroundRecoveryTrace()
            }
            #endif
            // A recovery already under way had no live terminal to picture
            // when the scene left; it keeps whatever it is showing.
            if activationRecovery.isActive {
                lastFrames.forgetKept()
                activationRecoveryOwnsOnStageLifecycle = true
                return
            }
            if terminalRecoveryOwner != nil {
                // A replacement for a newer Transport began after the
                // picture was taken: the picture covers it as well.
                lastFrames.showKept(replacing: terminal.surfaceID)
                activationRecoveryOwnsOnStageLifecycle = true
                activationRecovery.begin(
                    projectedGeneration: transportGeneration)
                return
            }
            input.detachSessionForReplacement()
            activationRecovery.begin(
                projectedGeneration: transportGeneration)
            lastFrames.showKept(replacing: terminal.surfaceID)
            replaceTerminal(ownsOnStageLifecycle: true) { [weak self] in
                guard let self else { return false }
                return self.lifecycleState == .active && self.isOnStage()
            }
            return
        }
        lastFrames.forgetKept()
        terminal.didBecomeActive()
    }

    /// A new Transport requires a new terminal pipeline. The replacement is
    /// serialized behind any earlier transition and starts only after the
    /// old terminal has finished.
    package func transportGenerationDidChange(_ generation: UInt64?) {
        guard let generation, lifecycleState == .active else { return }
        if let decision = activationRecovery.recordProjection(generation) {
            advanceTransportGeneration(to: generation)
            applyActivationRecovery(decision)
            return
        }
        if terminal.transportGeneration == generation {
            transportGeneration = generation
            return
        }
        if terminal.isAwaitingReattachTransport {
            // The Attach loop already waits for the replacement Transport.
            // Keep its feed and emulator, including the user's scroll position,
            // instead of racing it with a second pipeline replacement.
            transportGeneration = generation
            return
        }
        guard generation != transportGeneration else { return }
        transportGeneration = generation
        replaceTerminal { [weak self] in
            guard let self else { return false }
            return self.lifecycleState == .active && self.transportGeneration == generation
        }
    }

    private func terminalTransportDidBecomeReady(
        pipelineID: TerminalSurfaceID,
        generation: UInt64
    ) {
        guard
            let decision = activationRecovery.recordAcquisition(
                generation, by: pipelineID)
        else { return }
        applyActivationRecovery(decision)
    }

    private func applyActivationRecovery(
        _ decision: TerminalRecoveryGenerationLatch.Decision
    ) {
        switch decision {
        case .pending:
            return
        case .acknowledge(let generation), .retain(let generation):
            advanceTransportGeneration(to: generation)
        case .replace(let generation):
            advanceTransportGeneration(to: generation)
            replaceTerminal { [weak self] in
                guard let self else { return false }
                return self.lifecycleState == .active
                    && self.transportGeneration == generation
            }
        }
    }

    private func advanceTransportGeneration(to generation: UInt64) {
        guard transportGeneration.map({ generation > $0 }) ?? true else { return }
        transportGeneration = generation
    }

    /// Tears the terminal pipeline down and builds a fresh one, serialized
    /// behind any earlier transition. `isStillWanted` is re-asked when the
    /// queued operation starts and after teardown: the route can change both
    /// while this waits for an earlier transition and while `stop()` awaits.
    ///
    /// The new pipeline carries a new `TerminalSurfaceID`, which is what makes
    /// SwiftUI build a new terminal view rather than reuse the one on screen.
    private func replaceTerminal(
        ownsOnStageLifecycle: Bool = false,
        while isStillWanted: @escaping @MainActor () -> Bool
    ) {
        guard isStillWanted() else { return }
        // Synchronous on purpose. `previous.stop()` can wait on the SSH channel
        // teardown, and the user must see recovery throughout that wait rather
        // than the predecessor's `.live` status and an EmptyView overlay.
        let recoveryOwner = UUID()
        terminalRecoveryOwner = recoveryOwner
        activationRecoveryOwnsOnStageLifecycle =
            activationRecoveryOwnsOnStageLifecycle || ownsOnStageLifecycle
        // Before the stop below gets its turn: a showing that began just now,
        // as the screen came back, takes nothing for the old attach (ADR 0053).
        terminal.willBeReplaced()
        enqueueLifecycleTransition { [weak self] in
            guard let self else { return }
            guard isStillWanted() else {
                if !self.isOnStage() {
                    self.abortTerminalRecoveryOffStage(ownedBy: recoveryOwner)
                } else {
                    self.finishTerminalRecovery(ownedBy: recoveryOwner)
                }
                return
            }
            let previous = self.terminal
            if let acquired = previous.acquiredTransportGeneration,
                let current = self.transportGeneration,
                acquired != current
            {
                previous.stopDetached(preservingPendingPaste: true)
            } else {
                await previous.stop(preservingPendingPaste: true)
            }
            guard isStillWanted() else {
                if !self.isOnStage() {
                    self.abortTerminalRecoveryOffStage(ownedBy: recoveryOwner)
                } else {
                    self.finishTerminalRecovery(ownedBy: recoveryOwner)
                }
                return
            }
            #if DEBUG
            if !self.isOnStage(), self.pendingForegroundRecoveryTrace != nil {
                self.abortTerminalRecoveryOffStage(ownedBy: recoveryOwner)
                return
            }
            #endif
            guard self.terminalRecoveryOwner == recoveryOwner else { return }
            let replacement = Self.makeTerminal(
                target: self.target,
                viewer: .resumed,
                isViewed: previous.isViewed,
                sizeShowing: previous.sizeShowing,
                input: self.input,
                transportGeneration: self.transportGeneration,
                runTerminal: self.runTerminal,
                linkIndex: self.linkIndex,
                transportReady: { [weak self] pipelineID, generation in
                    self?.terminalTransportDidBecomeReady(
                        pipelineID: pipelineID, generation: generation)
                },
                runDidFinish: { [weak self] pipelineID in
                    self?.activationRecovery.clear(boundTo: pipelineID)
                    // An attach that ended says so itself; a Reattach after
                    // it is a new attempt the picture does not cover.
                    self?.recoveryPipelineDidFinish(pipelineID)
                })
            #if DEBUG
            self.publishReplacement(replacement)
            #else
            self.terminal = replacement
            #endif
            self.lastFrames.carryKept(from: previous.surfaceID, to: replacement.surfaceID)
            self.activationRecovery.bind(to: replacement.surfaceID)
            self.finishTerminalRecovery(ownedBy: recoveryOwner)
        }
    }

    private func finishTerminalRecovery(ownedBy owner: UUID) {
        guard terminalRecoveryOwner == owner else { return }
        terminalRecoveryOwner = nil
        activationRecoveryOwnsOnStageLifecycle = false
    }

    #if DEBUG
    private func beginPendingForegroundRecoveryTrace() {
        guard pendingForegroundRecoveryTrace == nil else { return }
        let trace = AttachRestorationTrace()
        trace.emit(.foregroundRecoveryStarted, generation: transportGeneration)
        pendingForegroundRecoveryTrace = trace
    }

    private func publishReplacement(_ replacement: AttachTerminalStore) {
        if let trace = pendingForegroundRecoveryTrace {
            replacement.adoptRestorationTrace(trace)
            pendingForegroundRecoveryTrace = nil
        }
        terminal = replacement
        publishedReplacementCount += 1
    }

    private func abortPendingForegroundRecoveryTrace() {
        guard let trace = pendingForegroundRecoveryTrace else { return }
        trace.emit(.foregroundRecoveryAborted, generation: transportGeneration)
        pendingForegroundRecoveryTrace = nil
    }
    #endif

    package func retryTerminal() {
        terminal.retry()
    }

    /// A Composer Send needs a live Attach: brings back one that ended or left.
    /// Any other state is already on its way, or has nothing to attach to.
    package func openForSend() {
        if lifecycleState != .active {
            rejoin()
        } else {
            retryTerminal()
        }
    }

    package func confirmClose() async -> Bool {
        await close.confirmClose()
        guard close.state == .closed else { return false }
        await leave().value
        return true
    }

    /// The Attach screen came back after `leave()` or an off-stage recovery
    /// abort.
    ///
    /// `leave()` rides `onDisappear`, which SwiftUI also fires for removals the
    /// user never made — and the state that comes back is the one that left. A
    /// torn-down store cannot serve it: its terminal is stopped for good, which
    /// draws as a black surface with no overlay, no error and no way back. A
    /// fresh terminal pipeline is exactly what an Agent switch would have
    /// built, so build one.
    ///
    /// Only the screen the Console still has on stage may rejoin. SwiftUI
    /// hands spurious appears to *departing* screens too (an Agent switch, a
    /// notification deep link), and a departed screen's view keeps laying out
    /// through the transition — a resurrected pipeline would attach unseen
    /// and hold the Host's only terminal channel, leaving the screen the user
    /// is actually looking at queued behind it on "Connecting…" forever.
    package func rejoin() {
        guard lifecycleState != .active, isOnStage() else { return }
        activationRecovery.clear()
        // The picture belonged to the recovery that left or was abandoned.
        lastFrames.drop()
        lastFrames.forgetKept()
        let requiresFullReplacement = lifecycleState == .rejoinRequired
        lifecycleState = .active
        // A rejoin is the latest terminal transition even when it is queued
        // behind an in-flight recovery and the teardown leave enqueued after
        // it. Take presentation ownership synchronously so the recovery task
        // cannot expose its intermediate pipeline before this one lands.
        let recoveryOwner = UUID()
        terminalRecoveryOwner = recoveryOwner
        enqueueLifecycleTransition { [weak self] in
            guard let self else { return }
            guard self.lifecycleState == .active else {
                self.finishTerminalRecovery(ownedBy: recoveryOwner)
                return
            }
            guard self.isOnStage() else {
                self.abortTerminalRecoveryOffStage(ownedBy: recoveryOwner)
                return
            }
            if requiresFullReplacement, self.terminal.status != .stopped {
                await self.terminal.stop(preservingPendingPaste: true)
                guard self.terminalRecoveryOwner == recoveryOwner else { return }
                guard self.lifecycleState == .active else {
                    self.finishTerminalRecovery(ownedBy: recoveryOwner)
                    return
                }
                guard self.isOnStage() else {
                    self.abortTerminalRecoveryOffStage(ownedBy: recoveryOwner)
                    return
                }
            }
            guard self.terminal.status == .stopped else {
                #if DEBUG
                self.abortPendingForegroundRecoveryTrace()
                #endif
                self.finishTerminalRecovery(ownedBy: recoveryOwner)
                return
            }
            guard self.terminalRecoveryOwner == recoveryOwner else { return }
            let replacement = Self.makeTerminal(
                target: self.target,
                isViewed: self.terminal.isViewed,
                sizeShowing: self.terminal.sizeShowing,
                input: self.input,
                transportGeneration: self.transportGeneration,
                runTerminal: self.runTerminal,
                linkIndex: self.linkIndex,
                transportReady: { [weak self] pipelineID, generation in
                    self?.terminalTransportDidBecomeReady(
                        pipelineID: pipelineID, generation: generation)
                },
                runDidFinish: { [weak self] pipelineID in
                    self?.activationRecovery.clear(boundTo: pipelineID)
                })
            #if DEBUG
            self.publishReplacement(replacement)
            #else
            self.terminal = replacement
            #endif
            self.activationRecovery.bind(to: replacement.surfaceID)
            self.finishTerminalRecovery(ownedBy: recoveryOwner)
        }
    }

    /// A terminal transition that became invalid off stage never completed,
    /// whether it aborted before or after stopping its predecessor. Record
    /// that outcome so a later on-stage appearance can try again even if
    /// SwiftUI has not delivered the departing screen's delayed
    /// `onDisappear` yet. Only the transition that still owns recovery may
    /// change this state; a stale operation must not turn a newer on-stage
    /// transition back into a leave.
    private func abortTerminalRecoveryOffStage(ownedBy owner: UUID) {
        guard terminalRecoveryOwner == owner, lifecycleState == .active,
            !isOnStage()
        else { return }
        lifecycleState = .rejoinRequired
        #if DEBUG
        abortPendingForegroundRecoveryTrace()
        #endif
        activationRecovery.clear()
        finishTerminalRecovery(ownedBy: owner)
    }

    /// The retained terminal came on or off screen.
    package func setTerminalViewed(_ viewed: Bool) {
        // A picture standing in when the user left for another screen must
        // not cover the terminal when they come back.
        if !viewed { lastFrames.drop() }
        terminal.setViewed(viewed)
    }

    // MARK: The size of a terminal that keeps its own (ADR 0053)

    /// What the view says while the terminal shows at a size another device
    /// set, as on a Rex Agent's Terminal surface; nil when there is nothing
    /// to say, and always on a Server Kind that sizes to the view.
    package var sizeNotice: TerminalSizeNotice? { terminal.sizeNotice }

    /// Takes the terminal's size for this view, at the user's tap.
    package func takeTerminalSize() { terminal.takeSize() }

    /// Keeps the size the other device set, and hides the notice.
    package func dismissSizeNotice() { terminal.dismissSizeNotice() }

    /// The scene went to the background: a size the view took is given back.
    package func sceneDidEnterBackground() { terminal.sceneDidEnterBackground() }

    /// The scene came back from the background: the terminal still on its
    /// screen is shown again, and takes the size again.
    package func sceneDidBecomeActive() { terminal.sceneDidBecomeActive() }

    /// Cancels view-owned interaction while a retained PTY continues receiving
    /// output. Returning to this terminal keeps its feed and emulator intact.
    package func leaveInteractionsForRetention() {
        uncoverGrid()
        invalidateAttachLinkOpen()
        attachLinkOpenFailure = nil
        input.cancelPaste()
        input.discardHeldInsertion()
    }

    /// Leaves the screen: records the departure and enqueues the teardown,
    /// then returns the teardown for callers that must wait for it.
    ///
    /// Recording is synchronous on purpose. SwiftUI can hand out a spurious
    /// disappear/appear pair back-to-back in one transaction, and `rejoin()`
    /// can only undo a departure that is already visible when it runs — a
    /// leave deferred behind a Task hop runs *after* the rejoin has already
    /// no-opped, and strands a visible screen on a permanently stopped
    /// terminal: black, no overlay, no way back.
    @discardableResult
    package func leave() -> Task<Void, Never> {
        leave(preservingOnStageActivationRecovery: true)
    }

    /// Nothing will come back to this store's terminal unless it rejoins.
    package var hasLeft: Bool { lifecycleState == .left }

    /// A deliberate local destination handoff is not SwiftUI navigation churn.
    /// It must tear down even while a foreground recovery owns the on-stage
    /// lifecycle, because the shell cannot take the Host terminal lease until
    /// this Attach has explicitly released it.
    @discardableResult
    package func leaveForTerminalHandoff() -> Task<Void, Never> {
        leave(preservingOnStageActivationRecovery: false)
    }

    private func leave(
        preservingOnStageActivationRecovery: Bool
    ) -> Task<Void, Never> {
        guard lifecycleState != .left else {
            input.discardHeldInsertion()
            return lifecycleTask ?? Task {}
        }
        if preservingOnStageActivationRecovery,
            lifecycleState == .active,
            activationRecoveryOwnsOnStageLifecycle,
            terminalRecoveryOwner != nil,
            isOnStage()
        {
            return lifecycleTask ?? Task {}
        }
        #if DEBUG
        abortPendingForegroundRecoveryTrace()
        #endif
        let uncovered = uncoverGrid()
        lifecycleState = .left
        // A picture kept, or standing in, stays under its limit: the store
        // that replaces this one may take it (a teardown can come after the
        // return, once the picture already shows).
        terminalRecoveryOwner = nil
        activationRecoveryOwnsOnStageLifecycle = false
        activationRecovery.clear()
        invalidateAttachLinkOpen()
        attachLinkOpenFailure = nil
        linkIndex.clear()
        input.cancelPaste()
        input.discardHeldInsertion()
        // Strongly captured on purpose: the owner is `@State` on a view
        // SwiftUI discards right after `onDisappear`, so this task is often
        // the store's last holder. A weak capture silently skips the
        // teardown once the store deallocates — the live session then holds
        // the Host's terminal channel forever and every later attach queues
        // behind it on "Connecting…". The retain is temporary and
        // self-breaking: the task releases the store when the teardown ends.
        return enqueueLifecycleTransition { [self] in
            if uncovered { await terminal.outputSettles() }
            await terminal.stop()
            linkIndex.clear()
        }
    }

    @discardableResult
    private func enqueueLifecycleTransition(
        _ operation: @escaping @MainActor @Sendable () async -> Void
    ) -> Task<Void, Never> {
        let previous = lifecycleTask
        lifecycleID &+= 1
        let id = lifecycleID
        let task = Task { @MainActor in
            await previous?.value
            await operation()
        }
        lifecycleTask = task
        Task { @MainActor [weak self] in
            await task.value
            guard self?.lifecycleID == id else { return }
            self?.lifecycleTask = nil
        }
        return task
    }

    private func invalidateAttachLinkOpen() {
        attachLinkOpenID &+= 1
        attachLinkOpenTask?.cancel()
        attachLinkOpenTask = nil
    }

    private static func makeTerminal(
        target: String,
        viewer: TerminalViewerRole = .interactive,
        isViewed: Bool = true,
        sizeShowing: AttachTerminalStore.SizeShowing = AttachTerminalStore.SizeShowing(),
        input: TerminalInputController,
        transportGeneration: UInt64?,
        runTerminal: @escaping TerminalSessionRunner,
        linkIndex: AttachLinkIndex,
        transportReady: @escaping @MainActor @Sendable (TerminalSurfaceID, UInt64) -> Void = {
            _, _ in
        },
        runDidFinish: @escaping @MainActor @Sendable (TerminalSurfaceID) -> Void = { _ in }
    ) -> AttachTerminalStore {
        AttachTerminalStore(
            target: .agentPane(target),
            takeover: true,
            viewer: viewer,
            isViewed: isViewed,
            sizeShowing: sizeShowing,
            input: input,
            transportGeneration: transportGeneration,
            observeOutput: { data in linkIndex.receive(data) },
            finishOutput: { linkIndex.finishOutput() },
            transportReady: transportReady,
            runDidFinish: runDidFinish,
            runTerminal: runTerminal)
    }
}
