import Foundation
import Observation
import HeelerCore

package typealias ShellTerminalCreator =
    @Sendable (ShellTerminalCreationRequest) async throws -> ShellTerminalIdentity

extension ConsoleAgent {
    /// A shell must open in a directory tied to the selected Agent. A missing
    /// directory disables Open Terminal instead of letting herdr inherit some
    /// other focused Pane's cwd.
    package var shellTerminalCreationRequest: ShellTerminalCreationRequest? {
        if isAbsoluteNonEmptyPath(agent.cwd) {
            return ShellTerminalCreationRequest(
                workspaceID: agent.workspaceID,
                cwd: agent.cwd)
        }
        if isLinkedWorktree,
            let checkoutPath,
            isAbsoluteNonEmptyPath(checkoutPath)
        {
            return ShellTerminalCreationRequest(
                workspaceID: agent.workspaceID,
                cwd: checkoutPath)
        }
        return nil
    }

    private func isAbsoluteNonEmptyPath(_ value: String) -> Bool {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return RemoteHostPath.isStartDirectory(value, allowingWindows: startsTerminalsInWindowsDirectories)
    }
}

/// Agent Detail owns this destination identity locally. It deliberately does
/// not widen notification routing, whose path continues to identify Agents.
package enum AgentDetailDestination: Hashable, Sendable {
    case agent(ConsoleAgent.ID)
    case shell(ShellTerminalIdentity)
}

package struct OpenTerminalFailure: Identifiable, Equatable {
    package enum Kind: Equatable {
        case rejected
        case ambiguous
    }

    package let kind: Kind
    package let message: String

    package var id: String { "\(kind)-\(message)" }

    package init(
        kind: Kind,
        message: String
    ) {
        self.kind = kind
        self.message = message
    }
}

/// Owns creation and the local Agent-to-shell stage transition. Creation is
/// single-flight. Once it succeeds, the remote identity is retained before
/// Agent Attach is torn down, so every later attach/reconnect targets the same
/// terminal and can never create another tab implicitly.
///
/// The Workspace's shell tab is remembered in the Console (surviving Back and
/// the detail screen itself), so a later Open Terminal reattaches to it
/// instead of accumulating a new tab per visit. The remembered tab is
/// verified before reuse — one closed on the desktop, or lost to a server
/// restart, is forgotten and recreated under the same explicit tap.
@MainActor
@Observable
package final class AgentOpenTerminalStore {
    package let agentID: ConsoleAgent.ID
    package let creationRequest: ShellTerminalCreationRequest?

    package private(set) var shell: ShellTerminalStore?
    package private(set) var isOpening = false
    package private(set) var isReturning = false
    package private(set) var isClosingTerminal = false
    package private(set) var failure: OpenTerminalFailure?
    package private(set) var closeFailureMessage: String?

    @ObservationIgnored private let createTerminal: ShellTerminalCreator
    @ObservationIgnored private let runTerminal: TerminalSessionRunner
    @ObservationIgnored private let leaveAgent: @MainActor () -> Task<Void, Never>
    @ObservationIgnored private let rejoinAgent: @MainActor () -> Void
    @ObservationIgnored private let isDetailOnStage: () -> Bool
    @ObservationIgnored private let recallTerminal: @MainActor () -> ShellTerminalIdentity?
    @ObservationIgnored private let rememberTerminal: @MainActor (ShellTerminalIdentity) -> Void
    @ObservationIgnored private let forgetTerminal: @MainActor () -> Void
    @ObservationIgnored private let verifyTerminal:
        @Sendable (ShellTerminalIdentity) async throws -> Bool
    @ObservationIgnored private let closeRemoteTerminal:
        @Sendable (ShellTerminalIdentity) async throws -> Void
    @ObservationIgnored private var transportGeneration: UInt64?

    package init(
        agent: ConsoleAgent,
        transportGeneration: UInt64?,
        isDetailOnStage: @escaping () -> Bool,
        createTerminal: @escaping ShellTerminalCreator,
        runTerminal: @escaping TerminalSessionRunner,
        leaveAgent: @escaping @MainActor () -> Task<Void, Never>,
        rejoinAgent: @escaping @MainActor () -> Void,
        recallTerminal: @escaping @MainActor () -> ShellTerminalIdentity? = { nil },
        rememberTerminal: @escaping @MainActor (ShellTerminalIdentity) -> Void = { _ in },
        forgetTerminal: @escaping @MainActor () -> Void = {},
        verifyTerminal: @escaping @Sendable (ShellTerminalIdentity) async throws -> Bool = {
            _ in true
        },
        closeRemoteTerminal: @escaping @Sendable (ShellTerminalIdentity) async throws -> Void = {
            _ in
        }
    ) {
        agentID = agent.id
        creationRequest = agent.shellTerminalCreationRequest
        self.transportGeneration = transportGeneration
        self.isDetailOnStage = isDetailOnStage
        self.createTerminal = createTerminal
        self.runTerminal = runTerminal
        self.leaveAgent = leaveAgent
        self.rejoinAgent = rejoinAgent
        self.recallTerminal = recallTerminal
        self.rememberTerminal = rememberTerminal
        self.forgetTerminal = forgetTerminal
        self.verifyTerminal = verifyTerminal
        self.closeRemoteTerminal = closeRemoteTerminal
    }

    package var destination: AgentDetailDestination {
        if let shell { return .shell(shell.identity) }
        return .agent(agentID)
    }

    package var canOpen: Bool {
        creationRequest != nil && shell == nil && !isOpening
    }

    package func open() {
        guard canOpen, let creationRequest else { return }
        failure = nil
        isOpening = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isOpening = false
            }
            do {
                let identity = try await self.resolveTerminal(creationRequest)
                // A tab now exists. From here on cancellation must not turn a
                // partial success into another create attempt: remember it and
                // complete the terminal handoff using this exact identity.
                await self.leaveAgent().value
                self.shell = self.makeShell(identity: identity)
            } catch {
                self.failure = Self.presentation(for: error)
            }
        }
    }

    /// The Workspace's remembered tab, when it is still alive; a fresh one
    /// otherwise. Recreation happens only here, under the user's explicit
    /// Open Terminal — never implicitly from a reconnect.
    private func resolveTerminal(
        _ creationRequest: ShellTerminalCreationRequest
    ) async throws -> ShellTerminalIdentity {
        if let remembered = recallTerminal() {
            if try await verifyTerminal(remembered) {
                return remembered
            }
            forgetTerminal()
        }
        let identity = try await createTerminal(creationRequest)
        rememberTerminal(identity)
        return identity
    }

    package func dismissFailure() {
        failure = nil
    }

    /// Closes the remote tab and returns to the Agent: the reclaim path for a
    /// terminal not worth keeping for desktop handoff. Remote first — if the
    /// Host cannot be reached, the attach is still alive and the user stays
    /// in the shell with an explanation instead of losing it locally while
    /// the tab lives on.
    package func closeTerminal() {
        guard let shell, !isReturning, !isClosingTerminal else { return }
        closeFailureMessage = nil
        isClosingTerminal = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isClosingTerminal = false
            }
            do {
                try await self.closeRemoteTerminal(shell.identity)
            } catch let refusal as HerdrCoreCloseRefusal {
                self.closeFailureMessage = ConsoleStore.tabCloseFailureMessage(for: refusal)
                return
            } catch is HerdrAPIError {
                // The server no longer knows the pane: closed on the desktop,
                // or lost to a restart. Either way it is gone, which is the
                // outcome the user asked for.
            } catch TransportError.apiRejected {
                // Same definitive answer, surfaced through the other layer.
            } catch TransportError.coreMutationOutcomeUnknown {
                self.closeFailureMessage = ConsoleStore.closeUnconfirmedMessage
                return
            } catch TransportError.herdrCoreTerminalGone {
                self.closeFailureMessage = TransportError.herdrCoreTerminalGone.presentation.message
                return
            } catch {
                self.closeFailureMessage =
                    String(localized: "The Host couldn't be reached. The tab is still open there.")
                return
            }
            self.forgetTerminal()
            await self.returnToAgent()
        }
    }

    package func dismissCloseFailure() {
        closeFailureMessage = nil
    }

    /// Back is a local stage transition. It first waits for the shell's PTY
    /// channel and Host terminal lease to finish, then restores Agent Attach.
    package func returnToAgent() async {
        guard let shell, !isReturning else { return }
        isReturning = true
        await shell.leave().value
        guard self.shell === shell else {
            isReturning = false
            return
        }
        self.shell = nil
        isReturning = false
        rejoinAgent()
    }

    package func transportGenerationDidChange(_ generation: UInt64?) {
        transportGeneration = generation
        shell?.transportGenerationDidChange(generation)
    }

    private func makeShell(identity: ShellTerminalIdentity) -> ShellTerminalStore {
        ShellTerminalStore(
            identity: identity,
            transportGeneration: transportGeneration,
            isOnStage: { [weak self] in
                guard let self else { return false }
                return self.isDetailOnStage() && self.shell?.identity == identity
            },
            runTerminal: runTerminal)
    }

    package static func presentation(for error: any Error) -> OpenTerminalFailure {
        switch error {
        case let api as HerdrAPIError:
            OpenTerminalFailure(
                kind: .rejected,
                message: String(localized: "Herdr couldn't create the terminal: \(api.message)"))
        case TransportError.apiRejected(_, let message):
            OpenTerminalFailure(
                kind: .rejected,
                message: String(localized: "Herdr couldn't create the terminal: \(message)"))
        case TransportError.hostFeatureUnavailable(let feature):
            OpenTerminalFailure(kind: .rejected, message: feature)
        default:
            OpenTerminalFailure(
                kind: .ambiguous,
                message:
                    String(localized: "The request did not finish clearly. A new tab may already exist on the Host. Check the Host before trying again.")
            )
        }
    }
}

/// Thin ordinary-shell owner around the shared PTY pipeline. It adds only the
/// lifecycle needed to replace that pipeline across Host generations and to
/// wait for teardown before the local destination changes.
@MainActor
@Observable
package final class ShellTerminalStore {
    private enum LifecycleState {
        case active
        case rejoinRequired
        case left
    }

    package let identity: ShellTerminalIdentity
    package let input = TerminalInputController()
    package let composerDraft = ShellComposerDraft()
    package private(set) var terminal: AttachTerminalStore

    @ObservationIgnored private var takeover: Bool
    @ObservationIgnored private let runTerminal: TerminalSessionRunner
    @ObservationIgnored private let isOnStage: @MainActor () -> Bool
    @ObservationIgnored private var transportGeneration: UInt64?
    private var lifecycleState = LifecycleState.active
    @ObservationIgnored private var lifecycleTask: Task<Void, Never>?
    @ObservationIgnored private var lifecycleID: UInt64 = 0
    private var isReplacing = false
    @ObservationIgnored private var replacementID: UInt64 = 0
    @ObservationIgnored private var activationRecovery = TerminalRecoveryGenerationLatch()
    @ObservationIgnored private var answeredActivation: UInt64?
    /// The picture of a live terminal the screen took as its scene left the
    /// foreground, as an Agent detail's (#446).
    private let lastFrames: TerminalLastFrameKeeper

    package init(
        identity: ShellTerminalIdentity,
        transportGeneration: UInt64?,
        takeover: Bool = true,
        isOnStage: @escaping @MainActor () -> Bool,
        runTerminal: @escaping TerminalSessionRunner,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) {
        self.identity = identity
        let lastFrames = TerminalLastFrameKeeper(sleep: sleep, now: now)
        self.lastFrames = lastFrames
        self.takeover = takeover
        self.transportGeneration = transportGeneration
        self.isOnStage = isOnStage
        self.runTerminal = runTerminal
        terminal = Self.makeTerminal(
            terminalID: identity.terminalID,
            takeover: takeover,
            input: input,
            transportGeneration: transportGeneration,
            runTerminal: runTerminal,
            runDidFinish: { pipelineID in lastFrames.pipelineDidFinish(pipelineID) })
        lastFrames.onPipelineFinish = { [weak self] pipelineID in
            self?.pipelineDidFinish(pipelineID)
        }
    }

    package var terminalID: TerminalSurfaceID { terminal.surfaceID }
    package var terminalFeed: TerminalByteFeed { terminal.feed }

    package var terminalStatus: AttachTerminalStore.Status {
        guard lifecycleState == .active, isOnStage() else { return terminal.status }
        if isReplacing || terminal.status == .stopped { return .connecting }
        return terminal.status
    }

    package var pendingPaste: TerminalInputController.PasteReview? { input.pendingPaste }
    package var canConfirmPaste: Bool { terminal.status == .live && input.canConfirmPaste && acceptsInput }
    package var pasteErrorMessage: String? { input.pasteErrorMessage }

    package var hasRenderedOutput: Bool { terminal.hasRenderedOutput }
    package var localViewportText: String? { terminal.latestViewportText }

    /// `surface` is the pipeline the reporting surface was built for: one
    /// being replaced can report its old screen once more on its way out,
    /// and that is not the current terminal's text.
    package func viewportTextDidChange(_ text: String, from surface: TerminalSurfaceID? = nil) {
        guard lifecycleState == .active, surface.map({ $0 == terminal.surfaceID }) ?? true else { return }
        terminal.recordViewportText(text)
        lastFrames.viewportDidChange(on: terminal)
    }

    // MARK: The last frame (#446)

    /// Keeps a picture of the terminal as it last drew, taken as the scene
    /// leaves the foreground. Only a live terminal that has drawn is worth
    /// keeping: a picture of a connecting or ended one would say something
    /// it no longer means.
    package func keepLastFrame(_ frame: TerminalLastFrame) {
        guard lifecycleState == .active, !isReplacing,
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
    package var lastFrame: TerminalLastFrame? {
        guard lifecycleState == .active, isOnStage() else { return nil }
        // The old pipeline stops before its replacement is built: the
        // picture covers that wait too.
        if isReplacing { return lastFrames.shownFrame }
        return lastFrames.frame(over: terminal.surfaceID, status: terminal.status)
    }

    /// Gives up the picture this store kept, for the store that replaces it
    /// after the grace period's teardown emptied the terminal pool. Only
    /// once, and only a picture of the pipeline this store still holds.
    package func takeLastFrame() -> TerminalLastFrame? {
        lastFrames.handOver(of: terminal.surfaceID)
    }

    /// The picture this store, evicted by the grace period's teardown, shows
    /// while its screen opens the store that replaces it (#446): one left
    /// standing in when the teardown came after the return, or the one
    /// `showLastFrameWhileReopening()` put up. Nil while the store is on
    /// screen, which shows `lastFrame` instead.
    package var reopeningFrame: TerminalLastFrame? {
        guard lifecycleState == .left else { return nil }
        return lastFrames.shownFrame
    }

    /// The teardown left this store before the return: its kept picture
    /// stands in while the screen opens the store that replaces it.
    package func showLastFrameWhileReopening() {
        guard lifecycleState == .left else { return }
        lastFrames.showKeptWhileReopening(of: terminal.surfaceID)
    }

    /// Shows the picture an evicted store handed over while this store's
    /// first attach connects, on the same terms as its own recovery.
    package func showLastFrame(_ frame: TerminalLastFrame) {
        guard lifecycleState == .active, !terminal.showsText else { return }
        lastFrames.showHanded(frame)
    }

    /// A pipeline's run ended. Only the terminal on screen ending on its own
    /// ends the picture: a pipeline stopped for its replacement hands the
    /// same wait on, and one stopped because the store left hands it to the
    /// store that replaces this one.
    private func pipelineDidFinish(_ pipelineID: TerminalSurfaceID) {
        guard lifecycleState == .active, !isReplacing, terminal.surfaceID == pipelineID else { return }
        lastFrames.drop()
        lastFrames.forgetCarried(of: pipelineID)
    }

    /// Input reaches the terminal only once it speaks for itself: while the
    /// last frame stands in for it, what the user types answers a screen
    /// the shell may have moved on from (#446).
    private var acceptsInput: Bool { lastFrame == nil }

    package func viewDidResize(cols: Int, rows: Int) {
        guard lifecycleState == .active, isOnStage() else { return }
        terminal.viewDidResize(cols: cols, rows: rows)
    }

    package func send(_ data: Data) { terminal.send(data) }

    package func scroll(_ sequence: Data, rows: Int) {
        guard acceptsInput else { return }
        input.scroll(sequence, rows: rows)
    }

    package func requestPaste(_ text: String, bracketedPaste: Bool) {
        guard acceptsInput else { return }
        _ = input.requestPaste(text, bracketedPaste: bracketedPaste)
    }

    package func cancelPaste() { input.cancelPaste() }
    package func clearPasteError() { input.clearPasteError() }

    package func confirmPaste() {
        guard canConfirmPaste else { return }
        _ = input.confirmPaste()
    }

    /// Whether what the view sends can reach the pane now: the session is live
    /// and took the view's input. A Rex terminal's does from its first paint
    /// (ADR 0052).
    package var takesInput: Bool {
        terminal.status == .live && input.isEnabled && input.liveGeneration != nil && acceptsInput
    }

    /// How the terminal's size stands with a server that keeps its own, such
    /// as a Rex Host's: what it shows, what this view asked for, and who owns it.
    package var sizeReport: TerminalSizeReport? { terminal.sizeReport }

    /// What the view says while the terminal shows at a size another device
    /// set (ADR 0053); nil when there is nothing to say.
    package var sizeNotice: TerminalSizeNotice? { terminal.sizeNotice }

    /// Takes the terminal's size for this view, at the user's tap.
    package func takeTerminalSize() { terminal.takeSize() }

    /// Keeps the size the other device set, and hides the notice.
    package func dismissSizeNotice() { terminal.dismissSizeNotice() }

    /// The scene went to the background: a size the view took is given back.
    package func sceneDidEnterBackground() { terminal.sceneDidEnterBackground() }

    /// The scene came back from the background: the terminal still on its
    /// screen is shown again, and takes the size again (ADR 0053).
    package func sceneDidBecomeActive() { terminal.sceneDidBecomeActive() }

    /// Whether a password typed into the sheet can reach the pane now.
    package var canInsertPassword: Bool { takesInput }

    /// See `TerminalInputController.insertSecret`.
    package func insertPassword(_ password: String) -> Bool {
        guard canInsertPassword else { return false }
        return input.insertSecret(password)
    }

    package func retryTerminal() { terminal.retry() }

    /// The retained terminal came on or off screen.
    package func setTerminalViewed(_ viewed: Bool) {
        // A picture standing in when the user left for another screen must
        // not cover the terminal when they come back.
        if !viewed { lastFrames.drop() }
        terminal.setViewed(viewed)
    }

    /// Explicitly displaces another writable attach owner after a normal
    /// attachment was refused. Merely viewing an existing shell never does.
    package func takeOverTerminal() {
        takeover = true
        replaceTerminal()
    }

    package func didBecomeActive(activation: UInt64? = nil, afterPossibleSuspension: Bool = false) {
        guard isOnStage() else { return }
        if lifecycleState == .rejoinRequired {
            if let activation {
                answeredActivation = activation
            }
            rejoin()
            return
        }
        guard lifecycleState == .active else { return }
        if let activation {
            guard activation != answeredActivation else { return }
            answeredActivation = activation
        }
        if afterPossibleSuspension {
            // A recovery already under way had no live terminal to picture
            // when the scene left; it keeps whatever it is showing.
            if activationRecovery.isActive {
                lastFrames.forgetKept()
                return
            }
            if isReplacing {
                // A replacement for a newer Transport began after the
                // picture was taken: the picture covers it as well.
                lastFrames.showKept(replacing: terminal.surfaceID)
                activationRecovery.begin(
                    projectedGeneration: transportGeneration)
                return
            }
            if terminal.transportGeneration == transportGeneration,
                terminal.status == .waitingForSize || terminal.status == .connecting
            {
                // A pipeline built for a newer Transport while the scene was
                // away has not drawn yet: the picture stands in for it.
                lastFrames.showKept(over: terminal.surfaceID)
                return
            }
            input.detachSessionForReplacement()
            activationRecovery.begin(
                projectedGeneration: transportGeneration)
            lastFrames.showKept(replacing: terminal.surfaceID)
            replaceTerminal()
        } else {
            lastFrames.forgetKept()
            terminal.didBecomeActive()
        }
    }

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
            // The Attach loop takes the replacement Transport itself. Keep its
            // feed instead of racing it with a second pipeline.
            transportGeneration = generation
            return
        }
        guard generation != transportGeneration else { return }
        transportGeneration = generation
        replaceTerminal()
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
            replaceTerminal()
        }
    }

    private func advanceTransportGeneration(to generation: UInt64) {
        guard transportGeneration.map({ generation > $0 }) ?? true else { return }
        transportGeneration = generation
    }

    private func replaceTerminal() {
        guard lifecycleState == .active, isOnStage() else { return }
        replacementID &+= 1
        let replacementID = replacementID
        isReplacing = true
        // Before the stop below gets its turn: a showing that began just
        // now, as the screen came back, takes nothing for the old attach.
        terminal.willBeReplaced()
        enqueueLifecycleTransition { [weak self] in
            guard let self else { return }
            guard self.replacementID == replacementID else { return }
            let previous = self.terminal
            if let acquired = previous.acquiredTransportGeneration,
                let current = self.transportGeneration,
                acquired != current
            {
                previous.stopDetached(preservingPendingPaste: true)
            } else {
                await previous.stop(preservingPendingPaste: true)
            }
            guard self.replacementID == replacementID,
                self.lifecycleState == .active,
                self.isOnStage()
            else {
                self.abortReplacementOffStage(replacementID: replacementID)
                return
            }
            let replacement = Self.makeTerminal(
                terminalID: self.identity.terminalID,
                takeover: self.takeover,
                viewer: .resumed,
                isViewed: previous.isViewed,
                sizeShowing: previous.sizeShowing,
                input: self.input,
                transportGeneration: self.transportGeneration,
                runTerminal: self.runTerminal,
                transportReady: { [weak self] pipelineID, generation in
                    self?.terminalTransportDidBecomeReady(
                        pipelineID: pipelineID, generation: generation)
                },
                runDidFinish: { [weak self] pipelineID in
                    self?.activationRecovery.clear(boundTo: pipelineID)
                    // An attach that ended says so itself; a Reattach after
                    // it is a new attempt the picture does not cover.
                    self?.pipelineDidFinish(pipelineID)
                })
            self.terminal = replacement
            self.lastFrames.carryKept(from: previous.surfaceID, to: replacement.surfaceID)
            self.activationRecovery.bind(to: replacement.surfaceID)
            self.isReplacing = false
        }
    }

    package func rejoin() {
        guard lifecycleState != .active, isOnStage() else { return }
        activationRecovery.clear()
        // The picture belonged to the recovery that left or was abandoned.
        lastFrames.drop()
        lastFrames.forgetKept()
        lifecycleState = .active
        replacementID &+= 1
        let replacementID = replacementID
        isReplacing = true
        enqueueLifecycleTransition { [weak self] in
            guard let self else { return }
            guard self.replacementID == replacementID,
                self.lifecycleState == .active,
                self.isOnStage()
            else {
                self.abortReplacementOffStage(replacementID: replacementID)
                return
            }
            if self.terminal.status != .stopped {
                await self.terminal.stop(preservingPendingPaste: true)
            }
            guard self.replacementID == replacementID,
                self.lifecycleState == .active,
                self.isOnStage()
            else {
                self.abortReplacementOffStage(replacementID: replacementID)
                return
            }
            let replacement = Self.makeTerminal(
                terminalID: self.identity.terminalID,
                takeover: self.takeover,
                isViewed: self.terminal.isViewed,
                sizeShowing: self.terminal.sizeShowing,
                input: self.input,
                transportGeneration: self.transportGeneration,
                runTerminal: self.runTerminal,
                transportReady: { [weak self] pipelineID, generation in
                    self?.terminalTransportDidBecomeReady(
                        pipelineID: pipelineID, generation: generation)
                },
                runDidFinish: { [weak self] pipelineID in
                    self?.activationRecovery.clear(boundTo: pipelineID)
                    // An attach that ended says so itself; a Reattach after
                    // it is a new attempt the picture does not cover.
                    self?.pipelineDidFinish(pipelineID)
                })
            self.terminal = replacement
            self.activationRecovery.bind(to: replacement.surfaceID)
            self.isReplacing = false
        }
    }

    /// A queued replacement can become invalid after its predecessor has
    /// stopped but before SwiftUI delivers a balancing disappear/appear pair.
    /// Preserve that incomplete outcome so the next on-stage signal rebuilds
    /// the same remembered terminal instead of leaving a stopped pipeline.
    private func abortReplacementOffStage(replacementID: UInt64) {
        guard self.replacementID == replacementID else { return }
        isReplacing = false
        activationRecovery.clear()
        guard lifecycleState == .active, !isOnStage() else { return }
        lifecycleState = .rejoinRequired
    }

    @discardableResult
    package func leave() -> Task<Void, Never> {
        guard lifecycleState != .left else {
            return lifecycleTask ?? Task {}
        }
        lifecycleState = .left
        replacementID &+= 1
        isReplacing = false
        activationRecovery.clear()
        // A picture kept, or standing in, stays under its limit: the store
        // that replaces this one may take it (a teardown can come after the
        // return, once the picture already shows).
        input.cancelPaste()
        // The view may disappear immediately after scheduling this work. A
        // temporary strong capture guarantees the PTY and terminal lease are
        // still explicitly ended before this task releases the owner.
        return enqueueLifecycleTransition { [self] in
            await terminal.stop()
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

    private static func makeTerminal(
        terminalID: String,
        takeover: Bool,
        viewer: TerminalViewerRole = .interactive,
        isViewed: Bool = true,
        sizeShowing: AttachTerminalStore.SizeShowing = AttachTerminalStore.SizeShowing(),
        input: TerminalInputController,
        transportGeneration: UInt64?,
        runTerminal: @escaping TerminalSessionRunner,
        transportReady: @escaping @MainActor @Sendable (TerminalSurfaceID, UInt64) -> Void = {
            _, _ in
        },
        runDidFinish: @escaping @MainActor @Sendable (TerminalSurfaceID) -> Void = { _ in }
    ) -> AttachTerminalStore {
        AttachTerminalStore(
            target: .terminal(terminalID),
            takeover: takeover,
            viewer: viewer,
            isViewed: isViewed,
            sizeShowing: sizeShowing,
            input: input,
            transportGeneration: transportGeneration,
            transportReady: transportReady,
            runDidFinish: runDidFinish,
            runTerminal: runTerminal)
    }
}
