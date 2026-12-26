import SwiftUI
import UIKit
import HeelerCore
import HeelerChatCore
import HeelerDomain

/// Stable in-process seam for exercising Agent-detail behavior without relying
/// on hosted SwiftUI accessibility. iOS 26 does not materialize those elements
/// without an assistive client; button wiring remains UI-test coverage.
@MainActor
final class AgentTerminalInteractionProbe {
    private var switchAgentAction: ((ConsoleAgent.ID) -> Void)?
    private var selectInputModeAction: ((AgentInputMode) -> Void)?
    private var sendQuickKeyAction: ((AgentQuickKey) -> Void)?
    private var toggleDirectKeyboardAction: (() -> Void)?
    private var switchDirectKeyboardAction: (() -> Void)?
    private var jumpOlderAction: (() -> Void)?
    private var jumpNewerAction: (() -> Void)?
    private var stopAgentAction: (() -> Void)?
    private(set) var directInputChromeMountCount = 0

    var isConnected: Bool { selectInputModeAction != nil }

    @discardableResult
    func selectInputMode(_ mode: AgentInputMode) -> Bool {
        guard let selectInputModeAction else { return false }
        selectInputModeAction(mode)
        return true
    }

    @discardableResult
    func sendQuickKey(_ key: AgentQuickKey) -> Bool {
        guard let sendQuickKeyAction else { return false }
        sendQuickKeyAction(key)
        return true
    }

    @discardableResult
    func toggleDirectKeyboard() -> Bool {
        guard let toggleDirectKeyboardAction else { return false }
        toggleDirectKeyboardAction()
        return true
    }

    @discardableResult
    func switchDirectKeyboard() -> Bool {
        guard let switchDirectKeyboardAction else { return false }
        switchDirectKeyboardAction()
        return true
    }

    @discardableResult
    func jumpOlderMessage() -> Bool {
        guard let jumpOlderAction else { return false }
        jumpOlderAction()
        return true
    }

    @discardableResult
    func jumpNewerMessage() -> Bool {
        guard let jumpNewerAction else { return false }
        jumpNewerAction()
        return true
    }

    /// Viewport frames delivered to the jump controller through Agent detail's
    /// production `onViewportTextChanged` seam.
    private(set) var messageJumpViewportFrames: [String] = []

    /// Latest frame retained by ``AgentMessageJumpWiring`` after a viewport
    /// delivery — proves the production path reached the wiring, not only a
    /// probe tap beside it.
    private var messageJumpLastViewportFrame: (() -> String?)?

    var lastMessageJumpViewportFrame: String? {
        messageJumpLastViewportFrame?()
    }

    @discardableResult
    func switchAgent(_ id: ConsoleAgent.ID) -> Bool {
        guard let switchAgentAction else { return false }
        switchAgentAction(id)
        return true
    }

    /// The Composer's Stop, as its button runs it.
    @discardableResult
    func stopAgent() -> Bool {
        guard let stopAgentAction else { return false }
        stopAgentAction()
        return true
    }

    fileprivate func connect(
        selectInputMode: @escaping (AgentInputMode) -> Void,
        switchAgent: @escaping (ConsoleAgent.ID) -> Void,
        stopAgent: @escaping () -> Void
    ) {
        selectInputModeAction = selectInputMode
        switchAgentAction = switchAgent
        stopAgentAction = stopAgent
    }

    fileprivate func connectMessageJump(
        jumpOlder: @escaping () -> Void,
        jumpNewer: @escaping () -> Void,
        lastViewportFrame: @escaping () -> String?
    ) {
        jumpOlderAction = jumpOlder
        jumpNewerAction = jumpNewer
        messageJumpLastViewportFrame = lastViewportFrame
    }

    fileprivate func messageJumpDidReceiveViewportText(_ text: String) {
        messageJumpViewportFrames.append(text)
    }

    fileprivate func directInputChromeDidAppear(
        sendQuickKey: @escaping (AgentQuickKey) -> Void,
        toggleDirectKeyboard: @escaping () -> Void,
        switchDirectKeyboard: (() -> Void)?
    ) {
        directInputChromeMountCount += 1
        sendQuickKeyAction = sendQuickKey
        toggleDirectKeyboardAction = toggleDirectKeyboard
        switchDirectKeyboardAction = switchDirectKeyboard
    }

    fileprivate func disconnect() {
        selectInputModeAction = nil
        switchAgentAction = nil
        stopAgentAction = nil
        sendQuickKeyAction = nil
        toggleDirectKeyboardAction = nil
        switchDirectKeyboardAction = nil
        jumpOlderAction = nil
        jumpNewerAction = nil
        messageJumpLastViewportFrame = nil
        messageJumpViewportFrames = []
        directInputChromeMountCount = 0
    }

    fileprivate func directInputChromeDidDisappear() {
        directInputChromeMountCount = max(0, directInputChromeMountCount - 1)
        guard directInputChromeMountCount == 0 else { return }
        sendQuickKeyAction = nil
        toggleDirectKeyboardAction = nil
        switchDirectKeyboardAction = nil
    }

    fileprivate func updateSwitchDirectKeyboard(_ action: (() -> Void)?) {
        guard directInputChromeMountCount > 0 else { return }
        switchDirectKeyboardAction = action
    }
}

@MainActor
private final class WeakAgentTerminalInteractionProbe {
    weak var value: AgentTerminalInteractionProbe?

    init(_ value: AgentTerminalInteractionProbe) {
        self.value = value
    }
}

/// The live Ghostty surface used by Agent detail. Composer mode keeps the
/// terminal display-only and routes authored text through the local draft;
/// Direct Input (ADR 0016) enables Ghostty local input so the system keyboard
/// types the live Attach PTY while the Composer card stays hidden.
struct AgentTerminalView: View {
    let agent: ConsoleAgent
    private let console: ConsoleStore
    private let terminal: TerminalSettings
    private let inputMode: AgentInputModeSettings
    /// The Host catalog. The new-agent sheet keeps its Host picker for the
    /// Console's own entry point even though this screen pre-selects one, and
    /// Worktree Details reads this Agent's Host's herdr session from it.
    private let hosts: [Host]
    private let activity: AppActivityCoordinator
    /// Keeps the keyboard up across the terminal rebuild an Agent switch
    /// forces; owned by the Console so it survives that rebuild.
    private let keyboardHandoff: TerminalKeyboardHandoff
    /// False for the placeholder Agent detail builds before its retained
    /// terminal is prepared; see `AgentComposerView.inheritsKeyboardHandoff`.
    private let inheritsKeyboardHandoff: Bool
    /// How much of the bottom edge the keyboard covers. Console-owned for the
    /// same reason as the handoff: a switch that inherits a raised keyboard
    /// must lay the terminal out at the right height on its first frame.
    private let keyboardInset: TerminalKeyboardInset
    /// Router truth used to distinguish a real navigation from SwiftUI's
    /// same-screen disappear/appear churn.
    private let isOnStage: () -> Bool
    /// Whether this screen's presentations gate the window's keyboard
    /// commands; defaults to `isOnStage`.
    private let isCommandOnStage: () -> Bool
    /// Opens another Agent from the terminal's switcher strip. The owner moves
    /// the selection, exactly as a tap in the Agent list would.
    private let onSwitch: (ConsoleAgent.ID) -> Void
    /// Leaves the screen after a confirmed close. A callback rather than
    /// `dismiss`: as a split view's detail root this view has nothing to
    /// dismiss — the owner clears the sidebar selection instead, which also
    /// pops the collapsed stack on iPhone.
    private let onClosed: () -> Void
    /// Opens Changes in place of this screen; nil hides the menu entry.
    private let showChanges: (() -> Void)?
    /// Opens Files over this screen; nil hides the menu entry.
    private let showFiles: (() -> Void)?
    private let showArtifacts: (() -> Void)?
    /// Opens Changes for a Worktree directory after its sheet has dismissed.
    private let showWorktreeChanges: ((String) -> Void)?
    /// Swaps this screen for Chat in place; nil for an Agent without Chat,
    /// which hides the switcher button and the menu entry.
    private let showChat: (() -> Void)?
    private let session: AgentComposerSession
    private var composer: AgentComposerStore { session.composer }
    private let interactionProbe: WeakAgentTerminalInteractionProbe?
    private let retainedSurface: TerminalSurfaceRetention?
    /// Called with whether the next screen takes the keyboard over, so the
    /// retained surface knows not to dismiss it on the way out.
    private let onRetainDeparture: ((_ keepingKeyboard: Bool) -> Void)?
    /// Edge-docked Workspace navigation; nil where the detail cannot route
    /// to other terminals.
    private let workspaceDrawer: WorkspaceTerminalDrawer?
    /// Which other Agents' screens open on Chat rather than their terminal,
    /// and where a departure for one waits for the keyboard to go down; nil
    /// counts every Agent as opening on its terminal. See `leave(_:)`.
    private let chatDepartures: AgentChatDepartures<AgentDeparture>?

    /// Another Agent's screen this one leaves for: one picked in the switcher
    /// strip or started from the new-agent sheet.
    enum AgentDeparture: Equatable {
        case switched(ConsoleAgent.ID)

        var agentID: ConsoleAgent.ID {
            switch self {
            case .switched(let id): id
            }
        }
    }

    @State private var composerKeyboardDismissRequest = 0
    private let sessionUsage: AgentSessionUsageStore
    @State private var attach: AgentAttachStore

    /// Nil for agent kinds without a skills source catalog.
    @State private var skillsStore: SkillsPaneStore?
    @State private var keyboardControl = TerminalKeyboardControl()
    @State private var messageJump: AgentMessageJumpWiring
    @State private var composerKeyboardPresentation: AgentComposerKeyboardPresentation = .hidden
    /// Keeps Composer mounted while its visible system keyboard moves to the
    /// terminal. Direct Input becomes the rendered mode only after the
    /// terminal confirms first-responder ownership.
    @State private var composerToDirectHandoffID: UUID?
    /// Keeps Direct Input active while the newly mounted Composer takes over
    /// its visible software keyboard.
    @State private var directToComposerHandoffID: UUID?
    /// This view's handoff after the destination responder has accepted it but
    /// before that responder's own keyboard frame settles. The inset is shared
    /// by the Console, so ownership must never be inferred from its active ID.
    @State private var settlingKeyboardHandoffID: UUID?
    /// Direct Input's tools dock, separate from Composer focus presentation.
    @State private var usesDirectToolsKeyboard = false
    /// Keeps reverse-handoff preloading from adopting Composer's taller layout
    /// before Composer actually owns keyboard input.
    @State private var directInputChromeHeight: CGFloat?
    @State private var suggestionsCoverHeader = false
    /// Holds `.system` presentation across the Tools→iOS coalesce window so
    /// the terminal does not expand then shrink while UIKit re-shows the
    /// software keyboard. Cleared once `keyboardInset.height` becomes positive
    /// (or on resign / mode change). Never set for bare first-responder /
    /// hardware.
    @State private var expectsDirectSystemKeyboard = false
    /// Survives same-screen terminal replacement so a raised Direct Input
    /// keyboard is reclaimed without raising one that was down.
    @State private var directKeyboardIntent = DirectInputKeyboardIntent()
    @State private var sharedModals = AgentSurfaceModalState()
    @State private var isConfirmingClose = false
    @State private var closeRequest = AgentCloseRequest.closeAgent(losing: [])
    @State private var isShowingWorktree = false
    @State private var worktreeStore: WorktreeDetailStore?
    @State private var worktreeChangesHandoff = WorktreeChangesHandoff()
    @State private var attachLinksOrigin: AttachLinksOrigin?
    @State private var previewPace = HostFilePace()
    @State private var certProfileStore = SSHCertificateProfileStore.shared
    @State private var certRenewal = SSHCertificateRenewalController()
    @State private var pendingCertRetry = false
    @Environment(\.themeAppearance) private var themeAppearance
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    /// This screen's own hold on the Agent's Composer, which other windows
    /// and Chat share (#446).
    @State private var staleTerminalHold = UUID()
    @Environment(\.portPreviewOpener) private var portPreview
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    /// The scene root's window, known before this screen first renders.
    @Environment(\.sceneWindow) private var sceneWindow
    @Environment(\.detailCrossfade) private var detailCrossfade
    @Environment(\.consoleHostFilter) private var hostFilter
    @Environment(\.showsDetailBackButton) private var showsBackButton
    @Environment(\.usesVerticalToolbar) private var usesVerticalToolbar
    /// Whether the back header is out, or folded into its one button.
    /// Folded until the user shows it, so it covers no output by default,
    /// then remembered across Agents as a reading preference.
    @AppStorage("agent.back-header-expanded") private var isBackHeaderExpanded = false
    @State private var isShowingTerminalOverview = false
    @State private var terminalOverviewKeyboard: TerminalKeyboardMode?
    /// Where a terminal that keeps its own size, a Rex Agent's, shows the
    /// notice that another device set it (ADR 0053): away from where the
    /// output ends.
    @State private var sizeNoticeEdge: VerticalEdge = .top
    /// Where the message-jump buttons sit, for the drawer handle to clear.
    @State private var messageJumpFrame: CGRect?
    /// Where the Attach Links button sits, for the drawer handle to clear.
    @State private var attachLinksFrame: CGRect?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// This view's own window, for hosts without a scene root.
    @State private var mountedWindow = WindowReference()
    @Environment(\.detailTopChromeInset) private var topChromeInset
    @Environment(\.detailBarRow) private var barRow
    @Environment(\.detailSurfaceEdges) private var surfaceEdges
    /// The window's own controls over this screen's top-leading corner, on
    /// a windowed iPad; see `onWindowControlsHeightChange`.
    @State private var windowControlsHeight: CGFloat = 0
    /// Nil outside a scene root, where this screen always holds its Host's
    /// terminal channel.
    @Environment(\.agentSceneRouting) private var sceneRouting

    private var isDirectInput: Bool { inputMode.isDirect }

    /// The status bar height of the window this terminal is in. Another
    /// window's inset is wrong under Stage Manager, where windows sit at
    /// different distances from the status bar.
    private var statusBarInset: CGFloat {
        sceneWindow?.topSafeAreaInset ?? mountedWindow.topSafeAreaInset ?? 0
    }

    init(
        agent: ConsoleAgent,
        console: ConsoleStore,
        terminal: TerminalSettings,
        inputMode: AgentInputModeSettings,
        hosts: [Host],
        activity: AppActivityCoordinator,
        keyboardHandoff: TerminalKeyboardHandoff,
        keyboardInset: TerminalKeyboardInset,
        isOnStage: @escaping () -> Bool,
        isCommandOnStage: (() -> Bool)? = nil,
        onSwitch: @escaping (ConsoleAgent.ID) -> Void,
        onClosed: @escaping () -> Void,
        showChanges: (() -> Void)? = nil,
        showFiles: (() -> Void)? = nil,
        showArtifacts: (() -> Void)? = nil,
        showWorktreeChanges: ((String) -> Void)? = nil,
        showChat: (() -> Void)? = nil,
        session: AgentComposerSession,
        attachStore: AgentAttachStore? = nil,
        retainedSurface: TerminalSurfaceRetention? = nil,
        onRetainDeparture: ((_ keepingKeyboard: Bool) -> Void)? = nil,
        workspaceDrawer: WorkspaceTerminalDrawer? = nil,
        chatDepartures: AgentChatDepartures<AgentDeparture>? = nil,
        inheritsKeyboardHandoff: Bool = true,
        interactionProbe: AgentTerminalInteractionProbe? = nil
    ) {
        self.agent = agent
        self.console = console
        self.terminal = terminal
        self.inputMode = inputMode
        self.hosts = hosts
        self.activity = activity
        self.keyboardHandoff = keyboardHandoff
        self.inheritsKeyboardHandoff = inheritsKeyboardHandoff
        self.keyboardInset = keyboardInset
        _usesDirectToolsKeyboard = State(
            initialValue: inputMode.isDirect && keyboardHandoff.mode(for: agent.id) == .controls)
        self.isOnStage = isOnStage
        self.isCommandOnStage = isCommandOnStage ?? isOnStage
        self.onSwitch = onSwitch
        self.onClosed = onClosed
        self.showChanges = showChanges
        self.showFiles = showFiles
        self.showArtifacts = showArtifacts
        self.showWorktreeChanges = showWorktreeChanges
        self.showChat = showChat
        self.session = session
        self.interactionProbe = interactionProbe.map(WeakAgentTerminalInteractionProbe.init)
        self.retainedSurface = retainedSurface
        self.onRetainDeparture = onRetainDeparture
        self.workspaceDrawer = workspaceDrawer
        self.chatDepartures = chatDepartures
        self.sessionUsage = console.sessionUsageStore(for: agent.id)
        _attach = State(
            initialValue: attachStore ?? AgentAttachStore(
                target: agent.agent.paneID,
                paneTitle: Self.displayTitle(for: agent),
                transportGeneration: console.hostConnectionGenerations[agent.hostID],
                isOnStage: isOnStage,
                runTerminal: console.terminalRunner(for: agent.hostID, keepingTo: session.corePin)
            ) {
                try await console.closePane(agent.agent.paneID, on: agent.hostID, keepingTo: session.corePin)
            })
        _skillsStore = State(initialValue: Self.makeSkillsStore(for: agent, console: console))
        _messageJump = State(
            initialValue: AgentMessageJumpWiring(
                profile: .forAgentKind(agent.agent.kind),
                measuredRTT: { [console, hostID = agent.hostID] in
                    console.hostLatencies[hostID]
                }))
    }

    /// What every Skills entry here reads: nil hides them, the Keys keyboard's
    /// tab included. Read here because this Host's platform may be unknown when
    /// the store is made.
    private var skills: SkillsPaneStore? {
        console.capabilities(for: agent.hostID).readsProjects ? skillsStore : nil
    }

    /// The Skills pane's store, or nil when this agent's kind has no skills
    /// source catalog. Captures its context once, on purpose: the project
    /// root is `skillsProjectRoot` when the store is made, never the pane's
    /// live foreground cwd.
    /// `include` narrows what the store lists.
    static func makeSkillsStore(
        for agent: ConsoleAgent, console: ConsoleStore,
        include: @escaping (AgentSkill) -> Bool = { _ in true }
    ) -> SkillsPaneStore? {
        guard let kind = SupportedAgentKind(rawValue: agent.agent.kind) else { return nil }
        let sources = SkillSourceCatalog.sources(for: kind)
        guard !sources.isEmpty else { return nil }
        let projectRoot = agent.skillsProjectRoot
        return SkillsPaneStore(
            commandPrefixes: sources.map(\.commandPrefix), include: include
        ) { [console] forceRefresh in
            try await console.fetchSkills(
                kind: kind,
                projectRoot: projectRoot,
                on: agent.hostID,
                forceRefresh: forceRefresh)
        }
    }

    private struct SessionUsageFollowKey: Equatable {
        let agentID: ConsoleAgent.ID
        let kind: String
        let path: String?
        let isActive: Bool
        let isConnected: Bool
        let isLive: Bool
    }

    private func followSessionUsage() async {
        guard attach.terminalStatus == .live else { return }
        let path: String?
        if let direct = agent.sessionFilePath {
            path = direct
        } else {
            path = await console.resolveOMPSessionFilePath(for: agent)
        }
        guard !Task.isCancelled, let path else {
            sessionUsage.clear()
            return
        }
        let isActive = agent.agent.status == .working || agent.agent.status == .blocked
        let read = console.sessionFileReader(for: agent.hostID)
        let resolveContextWindow = console.modelContextWindowResolver(for: agent.hostID)
        while !Task.isCancelled {
            let isWeakLink = console.hostLatencies[agent.hostID].map { $0 > Self.weakUsageLatencyThreshold } ?? false
            let chunkBytes = isWeakLink
                ? AgentSessionUsageStore.weakChunkBytes
                : AgentSessionUsageStore.chunkBytes
            await sessionUsage.refresh(
                path: path,
                read: read,
                resolveContextWindow: resolveContextWindow,
                chunkBytes: chunkBytes)
            if sessionUsage.fileIsMissing || (!isActive && sessionUsage.isCaughtUp) {
                return
            }
            let interval = isWeakLink ? Self.weakSessionUsageInterval : Self.sessionUsageInterval
            do {
                try await Task.sleep(for: .seconds(interval))
            } catch {
                return
            }
        }
    }

    private static let sessionUsageInterval: Double = 5
    private static let weakSessionUsageInterval: Double = 15
    private static let weakUsageLatencyThreshold: Duration = .milliseconds(150)
    private static let surfaceSpace = "agent-terminal-surface"

    private var terminalScreen: TerminalScreenView {
        var screen = TerminalScreenView(feed: attach.terminalFeed)
        screen.retention = retainedSurface
        #if DEBUG
        screen.onSurfaceAttached = {
            attach.terminalSurfaceDidAttach()
        }
        #endif
        screen.onSizeChanged = { cols, rows in
            let covered = composerKeyboardLayout.contentInset
            attach.viewDidResize(
                cols: cols, rows: rows,
                uncoveredRows: covered > 0 ? keyboardControl.terminal?.rows(uncovering: covered) : nil)
        }
        let surface = attach.terminalID
        screen.onViewportTextChanged = { [attach, messageJump, interactionProbe, noticeEdge = $sizeNoticeEdge] text in
            attach.viewportTextDidChange(text, from: surface)
            messageJump.deliverViewportText(text)
            interactionProbe?.value?.messageJumpDidReceiveViewportText(text)
            if attach.sizeNotice != nil || attach.terminal.sizeReport?.isSetElsewhere == true {
                let edge = TerminalSizeNotice.edge(forViewport: text)
                if edge != noticeEdge.wrappedValue { noticeEdge.wrappedValue = edge }
            }
        }
        screen.onSend = { keystrokes in attach.send(keystrokes) }
        screen.onScroll = { sequence, rows in
            attach.scroll(sequence, rows: rows)
        }
        screen.onPaste = { text, bracketed in
            attach.requestPaste(text, bracketedPaste: bracketed)
        }
        screen.keyboardControl = keyboardControl
        screen.scrollControl = messageJump.scrollControl
        // Agent input is natural-language authored text in both Composer and
        // Direct Input. Matching the Composer's sentence case lets UIKit
        // retain one Apple keyboard context across the responder transfer
        // (only the Composer autocorrects); Shell terminals keep the
        // command-oriented defaults.
        screen.textInputStyle = .naturalLanguage
        screen.initialKeyboardMode = usesDirectToolsKeyboard ? .controls : .text
        // Keep the destination terminal enabled until Composer-to-Direct has
        // fully settled. The reverse handoff must disable this outgoing
        // terminal as soon as Composer accepts first responder.
        // Recovery gates what reaches the Host in the input controller. It
        // must not touch first responder: a slow reply cannot take the keyboard.
        screen.isLocalInputEnabled = isDirectInput || composerToDirectHandoffID != nil
        screen.isRemoteScrollEnabled = attach.input.isEnabled && attach.terminalStatus == .live
        // Its last frame stands in for it: keys typed against that picture
        // go nowhere, while the terminal's own replies still reach it (#446).
        screen.holdsUserInput = attach.lastFrame != nil
        screen.claimsKeyboard = {
            [
                keyboardHandoff,
                inheritsKeyboardHandoff,
                agent,
                inputMode,
                directKeyboardIntent,
                composerToDirectHandoffID,
                keyboardInset,
                usesDirectToolsKeyboard,
            ] in
            if composerToDirectHandoffID != nil {
                return directKeyboardIntent.wantsKeyboard
            }
            guard inputMode.isDirect else { return false }
            // The shared inset can still be paused by the outgoing Agent.
            // Adopt this surface's mode before UIKit sends its first frame.
            if usesDirectToolsKeyboard {
                keyboardInset.pauseHeightCapture()
            } else {
                keyboardInset.resumeHeightCapture()
            }
            // A placeholder build leaves the one-shot for the real screen.
            guard inheritsKeyboardHandoff else { return directKeyboardIntent.wantsKeyboard }
            // An iPad tools dock stands without a responder; the token is
            // still consumed so it cannot raise a later surface.
            if usesDirectToolsKeyboard, TerminalKeyboardMode.controlsReleaseFirstResponder {
                _ = keyboardHandoff.consume(agent.id)
                return false
            }
            if keyboardHandoff.consume(agent.id) {
                directKeyboardIntent.setWantsKeyboard(true)
                return true
            }
            // No handoff, but a hardware keyboard: the terminal opens taking
            // its keys, as the keyboard button would leave it.
            if keyboardHandoff.opensFocused {
                directKeyboardIntent.setWantsKeyboard(true)
                return true
            }
            // Same-screen pipeline replacement: reclaim only while Direct
            // Input still owns raised intent. Cold persisted Direct stays down.
            return directKeyboardIntent.wantsKeyboard
        }
        screen.keyboardHandoffID = composerToDirectHandoffID
        screen.isKeyboardHandoffCurrent = { id in
            isOnStage()
                && keyboardInset.activeResponderHandoffID == id
                && composerToDirectHandoffID == id
        }
        screen.onKeyboardHandoffResult = { id, succeeded in
            guard composerToDirectHandoffID == id else { return }
            if succeeded {
                settlingKeyboardHandoffID = id
                // The terminal that accepted is the one the request was
                // delivered to; its leash starts with the request.
                keyboardInset.acceptResponderHandoff(
                    id, destinationTimeout: HeelerTerminalView.keyboardTransitionFallbackDelay)
                applyInputMode(.direct, preservingKeyboardHandoff: true)
            } else {
                cancelKeyboardHandoff(id)
            }
        }
        screen.onKeyboardHandoffEnded = { id, outcome in
            switch outcome {
            case .settled, .timedOut:
                endKeyboardHandoff(id)
            case .cancelled:
                cancelKeyboardHandoff(id)
            }
        }
        screen.theme = terminal.themes.terminalTheme(for: themeAppearance)
        screen.displayColors = terminal.themes.colors(for: themeAppearance)
        screen.fontSize = terminal.zoom.fontSize
        screen.fontFamily = terminal.fonts.familyName
        screen.onFontSizeChanged = { fontSize in terminal.zoom.setFontSize(fontSize) }
        return screen
    }

    var body: some View {
        GeometryReader { proxy in
            lifecycleSurface
                .frame(
                    width: proxy.size.width,
                    height: proxy.size.height,
                    alignment: .top)
        }
        // Keyboard avoidance is owned by `TerminalKeyboardInset`. The fixed
        // geometry reader must ignore UIKit's keyboard safe area itself;
        // otherwise replacing the system keyboard changes the proposal that
        // reaches Ghostty even when our explicit inset is unchanged.
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .modifier(AgentSessionUsageFollower(
            key: {
                SessionUsageFollowKey(
                    agentID: agent.id,
                    kind: agent.agent.kind,
                    path: agent.sessionFilePath,
                    isActive: agent.agent.status == .working || agent.agent.status == .blocked,
                    isConnected: console.hostStatuses[agent.hostID] == .connected,
                    isLive: attach.terminalStatus == .live)
            },
            follow: { await followSessionUsage() }))
        .modifier(ConsoleTerminalCommandRegistration(
            agentID: agent.id,
            isFocused: keyboardControl.isFirstResponder,
            isPresenting: sharedModals.isPresenting
                || isShowingTerminalOverview
                || isConfirmingClose
                || isShowingWorktree
                || attachLinksOrigin != nil
                || attach.pendingPaste != nil
                || attach.pasteErrorMessage != nil
                || attach.attachLinkOpenFailure != nil
                || certRenewal.pendingManualPaste != nil,
            isOnStage: { @MainActor in isCommandOnStage() },
            toggleInputMode: { selectInputMode(inputMode.isDirect ? .composer : .direct) }))
        .workspaceTerminalOverview(
            isPresented: $isShowingTerminalOverview, scope: .agents,
            drawer: workspaceDrawer,
            screenColors: {
                terminal.themes.selection(for: themeAppearance).screenColors(for: themeAppearance)
            },
            localScreen: { [console, hostID = agent.hostID] paneID in
                console.localTerminalScreen(paneID, on: hostID)
            },
            readBatch: { [console, hostID = agent.hostID] paneIDs in
                await console.readTerminalScreens(paneIDs, on: hostID)
            },
            hostLatency: { [console, hostID = agent.hostID] in
                console.hostLatencies[hostID]
            },
            onPick: pickFromTerminalOverview)
        .task { composer.open() }
        .task(id: FilePathCheckKey(paths: attach.scannedFilePaths, directory: agent.directory)) {
            guard showFiles != nil, !attach.scannedFilePaths.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(300))
            while !Task.isCancelled {
                await attach.checkFilePaths(
                    directory: agent.directory,
                    files: console.chatHostFiles(for: agent.hostID).finishingEachRequest)
                guard !Task.isCancelled, let delay = attach.nextFilePathRecheckDelay else { break }
                try? await Task.sleep(for: delay)
            }
        }
        .task(id: attachLinksOrigin) {
            guard attachLinksOrigin != nil, showFiles != nil, !attach.scannedFilePaths.isEmpty else { return }
            await attach.checkFilePaths(
                directory: agent.directory,
                files: console.chatHostFiles(for: agent.hostID).finishingEachRequest,
                force: true)
        }
    }

    private struct FilePathCheckKey: Equatable {
        let paths: [String]
        let directory: String?
    }

    private var presentedSurface: some View {
        terminalSurface
        .modifier(AgentSurfaceSheetsModifier(
            modals: $sharedModals,
            agent: agent,
            console: console,
            terminal: terminal,
            hosts: hosts,
            session: session,
            skills: skills,
            onInsertSkill: { composer.insertIntoDraft($0.insertionText) },
            onInsertSnippet: { insertToolsText($0.body) },
            onSwitchAgent: { switchToAgent($0) },
            onDismissCloseFailure: { attach.close.dismissFailure() }))
        .sheet(isPresented: $isShowingWorktree, onDismiss: {
            worktreeChangesHandoff.openChangesAfterDismissal { directory in
                showWorktreeChanges?(directory)
            }
        }) {
            if let worktreeStore {
                WorktreeDetailView(
                    store: worktreeStore,
                    reportAfterLeaving: console.outcomeReporter(
                        on: agent.hostID, title: String(localized: "Couldn't Remove Worktree"))
                ) { _ in
                    isShowingWorktree = false
                }
                .modifier(ConsoleSheetPresentationModifier(
                    presentation: ConsoleSheetPresentation(
                        horizontalSizeClass: horizontalSizeClass)))
            }
        }
        .sheet(
            isPresented: Binding(
                get: { attach.pendingPaste != nil },
                set: { if !$0 { attach.cancelPaste() } })
        ) {
            pasteReviewSheet
        }
        .sshCertificateRenewalSheets(controller: certRenewal)
        .retryAfterCertificateReconnect(
            pending: $pendingCertRetry,
            isHostConnected: console.hostStatuses[agent.hostID] == .connected
        ) {
            attach.retryTerminal()
        }
    }

    private var alertSurface: some View {
        presentedSurface
        .alert(
            "Paste Blocked",
            isPresented: Binding(
                get: { attach.pasteErrorMessage != nil },
                set: { if !$0 { attach.clearPasteError() } })
        ) {
            Button("OK", role: .cancel) {
                attach.clearPasteError()
            }
        } message: {
            Text(attach.pasteErrorMessage ?? "")
        }
        .alert(
            "Couldn't Open Link",
            isPresented: Binding(
                get: { attach.attachLinkOpenFailure != nil },
                set: { if !$0 { attach.dismissAttachLinkOpenFailure() } })
        ) {
            Button("Copy Link") {
                attach.copyFailedAttachLink {
                    UIPasteboard.general.string = $0
                }
            }
            Button("Cancel", role: .cancel) {
                attach.dismissAttachLinkOpenFailure()
            }
        } message: {
            Text(
                attach.attachLinkOpenFailure?.message
                    ?? String(localized: "This link couldn't be opened."))
        }
    }

    private var lifecycleSurface: some View {
        alertSurface
        .onChange(of: activity.activationCount, initial: true) { _, _ in
            handleActivation()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { keepLastFrame() }
        }
        // The Composer is the Agent's, shared with Chat: only this screen,
        // while its terminal's last frame stands in for it, holds it (#446).
        .onChange(of: attach.lastFrame != nil, initial: true) { _, isStale in
            composer.holdForStaleTerminal(staleTerminalHold, isStale)
        }
        .onChange(of: console.hostConnectionGenerations[agent.hostID]) { _, generation in
            armDirectKeyboardClaimIfNeeded()
            attach.transportGenerationDidChange(generation)
        }
        // Paired with the leave below: SwiftUI hands out onDisappear for
        // removals the user never made, and the state that comes back is the
        // one that left. Rejoining is what makes that survivable — and both
        // calls must stay synchronous, because the spurious pair can land in
        // one transaction and rejoin() can only undo a leave it can see.
        .onAppear {
            // The build before retention swaps `attach` in is a placeholder;
            // the dissolve waits for the one with the surface.
            if inheritsKeyboardHandoff { detailCrossfade?.contentDidAppear() }
            interactionProbe?.value?.connect(
                selectInputMode: { mode in selectInputMode(mode) },
                switchAgent: { id in switchToAgent(id) },
                stopAgent: { stopFromProbe() })
            interactionProbe?.value?.connectMessageJump(
                jumpOlder: { jumpToOlderMessage() },
                jumpNewer: { jumpToNewerMessageOrLive() },
                lastViewportFrame: { messageJump.lastViewportFrame })
            composer.bindAttachInput(attach.input)
            // Arm before rejoin so a full pipeline replacement can claim the
            // keyboard while Direct Input still owns raised intent.
            if isOnStage() {
                prepareComposerKeyboardPresentation(
                    isDirectInput
                        ? (usesDirectToolsKeyboard ? .tools : .hidden)
                        : composerKeyboardPresentation)
                armDirectKeyboardClaimIfNeeded()
            }
            attach.rejoin()
            attach.close.didReturnToScreen()
        }
        .onDisappear {
            composer.holdForStaleTerminal(staleTerminalHold, false)
            attach.close.didLeaveScreen(
                reportingTo: console.outcomeReporter(
                    on: agent.hostID, title: String(localized: "Couldn't Close Agent")))
            interactionProbe?.value?.disconnect()
            messageJump.resetSession()
            if let onRetainDeparture {
                let keepingKeyboard = keyboardHandoff.isArmed
                if !isOnStage() {
                    onRetainDeparture(keepingKeyboard)
                } else {
                    Task { @MainActor in
                        await Task.yield()
                        guard !isOnStage() else { return }
                        onRetainDeparture(keepingKeyboard)
                    }
                }
            } else {
                attach.leave()
            }
            Task { @MainActor in
                await Task.yield()
                guard !isOnStage() else { return }
                composer.voice.composerDidLeaveScreen()
                directKeyboardIntent.setWantsKeyboard(false)
                keyboardControl.dismissKeyboard()
                usesDirectToolsKeyboard = false
                expectsDirectSystemKeyboard = false
                keyboardHandoff.cancel(for: agent.id)
                cancelKeyboardHandoffs()
            }
        }
        .onChange(of: inputMode.isDirect) { _, isDirect in
            // Direct Input writes straight to the PTY; there is no draft
            // for Voice Input's text to wait in.
            if isDirect { composer.voice.cancel() }
        }
        .onChange(of: agent.agent.status) { _, status in
            // A new turn may have pushed the conversation past the screen;
            // re-offer Up if an earlier walk had found nothing above.
            if status == .working {
                messageJump.noteConversationGrew()
            }
        }
        .onChange(of: attach.terminalID) { _, _ in
            messageJump.resetSession()
            cancelKeyboardHandoffs()
            guard isDirectInput else { return }
            expectsDirectSystemKeyboard = false
            keyboardControl.setKeyboardMode(usesDirectToolsKeyboard ? .controls : .text)
            prepareComposerKeyboardPresentation(usesDirectToolsKeyboard ? .tools : .hidden)
            // Do not re-arm TerminalKeyboardHandoff here: claimsKeyboard already
            // consumed any pre-armed token or reclaimed via same-screen intent.
            // Arming again leaves a stale one-shot that can raise a dismissed
            // keyboard on a later replacement.
        }
        #if DEBUG
        .onChange(of: attach.terminalID, initial: true) { _, _ in
            attach.terminalDidBecomeVisible()
            recordSwitcherAvailabilityIfPossible()
        }
        .modifier(AgentSwitcherAvailabilityObserver(
            console: console,
            onAgentsChanged: { recordSwitcherAvailabilityIfPossible() }))
        #endif
        .onChange(of: keyboardControl.isFirstResponder) { _, isUp in
            guard isDirectInput else { return }
            if isUp {
                keyboardHandoff.keyboardCameUp()
                // On iPad the tools dock stands without a responder, so a tap
                // on the terminal's input row asks for the system keyboard.
                guard usesDirectToolsKeyboard, toolsDockReleasesFocus else { return }
                showDirectSystemKeyboard()
                return
            }
            // Tools→iOS keeps first responder across the coalesce window; a
            // real dismiss resigns and must drop the pre-show `.system` hold.
            expectsDirectSystemKeyboard = false
        }
        .onChange(of: keyboardInset.height) { _, height in
            // Release the Tools→iOS pre-show hold only after the software
            // keyboard has actually appeared. Clearing while height is still
            // zero would dip through `.hidden`; clearing once height is
            // positive keeps `.system` via the live measurement. A later
            // hardware-keyboard hide can then drop to zero inset cleanly.
            guard isDirectInput, expectsDirectSystemKeyboard, height > 0 else { return }
            expectsDirectSystemKeyboard = false
        }
    }

    private var agentSwitcher: TerminalAgentSwitcher {
        TerminalAgentSwitcher(
            items: TerminalAgentSwitcherItem.items(
                for: console.agents, onHosts: hostFilter, showing: agent.id,
                pins: console.pins,
                layout: { console.rowLayout(for: $0) }),
            selectedID: agent.id,
            onSelect: switchToAgent,
            onTogglePin: { id in
                console.togglePin(hostID: id.hostID, paneID: id.paneID)
            })
    }

    #if DEBUG
    private func recordSwitcherAvailabilityIfPossible() {
        guard console.agents.contains(where: { $0.id == agent.id }) else { return }
        attach.agentSnapshotSwitcherDidBecomeAvailable()
    }
    #endif

    private var terminalKeysContext: TerminalKeysContext {
        TerminalKeysContext(
            settings: terminal,
            skills: skills.map { store in
                TerminalSkillsContext(store: store) { skill in
                    sharedModals.viewingSkill = skill
                }
            }
        ) {
            sharedModals.isManagingSnippets = true
        }
    }

    /// Read inside the view body so it follows `ConsoleStore`'s observation:
    /// a fresh keepalive measurement re-renders this row and nothing else.
    /// No request of its own — the Host's connection measured this already.
    private var hostTelemetry: HostTelemetryPresentation? {
        HostTelemetryPresentation(
            status: console.hostStatuses[agent.hostID],
            latency: console.hostLatencies[agent.hostID])
    }

    /// The Agent's list store, so the status line shows the row's totals
    /// and opens Changes when tapped.
    private var statusChanges: AgentDetailChanges {
        AgentDetailChanges(rows: console.rowChanges, agent: agent, open: showChanges)
    }

    private var directInputPresentation: AgentDirectInputPresentation {
        AgentDirectInputPresentation.resolve(
            usesToolsKeyboard: usesDirectToolsKeyboard,
            expectsSystemKeyboard: expectsDirectSystemKeyboard,
            currentHeight: keyboardInset.height,
            lastPresentedHeight: keyboardInset.lastPresentedHeight,
            softwareKeyboardUndocked: keyboardInset.isSoftwareKeyboardUndocked)
    }

    private var activeKeyboardPresentation: AgentComposerKeyboardPresentation {
        if isDirectInput, directToComposerHandoffID == nil {
            return directInputPresentation.keyboardPresentation
        }
        return composerKeyboardPresentation
    }

    private var composerKeyboardLayout: AgentComposerKeyboardLayout {
        if isDirectInput {
            // Single seam: never rebuild layout beside the resolved presentation.
            return directInputPresentation.layout
        }
        return AgentComposerKeyboardLayout(
            currentHeight: keyboardInset.height,
            lastPresentedHeight: keyboardInset.lastPresentedHeight,
            presentation: composerKeyboardPresentation,
            softwareKeyboardDismissed: keyboardInset.releasesLastPresentedHeight)
    }

    private var composerActions: AgentComposerActions {
        let capabilities = console.capabilities(for: agent.hostID)
        let removesSavedChat = console.isSavedChat(agent.id)
        let offers = AgentDetailMenuOffers(
            capabilities: capabilities, workspaceID: agent.agent.workspaceID, removesSavedChat: removesSavedChat)
        return AgentComposerActions(
            canBegin: session.staging.canBegin,
            attachLinkCount: linkCount,
            addImage: offers.attachments ? { sharedModals.isSelectingPhoto = true } : nil,
            pasteImage: offers.attachments
                ? { session.pasteClipboard() } : nil,
            takePhoto: offers.attachments && ComposerCamera.isAvailable
                ? { sharedModals.isTakingPhoto = true } : nil,
            addFile: offers.attachments ? { sharedModals.isSelectingFile = true } : nil,
            showAttachLinks: { attachLinksOrigin = .composerChip },
            startAgent: offers.newAgent ? { sharedModals.isStartingAgent = true } : nil,
            manageSnippets: { sharedModals.isManagingSnippets = true },
            showSkills: skills != nil ? { sharedModals.isShowingSkillsPicker = true } : nil,
            showWorktreeDetails: agent.isLinkedWorktree && capabilities.worktrees
                ? {
                    if let checkout = agent.repositoryCheckout {
                        worktreeStore = makeWorktreeStore(checkout: checkout)
                        isShowingWorktree = true
                    }
                } : nil,
            renameAgent: offers.renameAgent ? { sharedModals.isRenamingAgent = true } : nil,
            renameWorkspace: offers.renameWorkspace ? { sharedModals.isRenamingWorkspace = true } : nil,
            closeAgent: offers.close
                ? {
                    let request = console.closeRequest(for: agent)
                    guard request.asksFirst else {
                        Task { await performClose() }
                        return
                    }
                    closeRequest = request
                    isConfirmingClose = true
                } : nil,
            closeConfirmation: offers.close
                ? AgentCloseConfirmation(
                    title: title,
                    isPresented: $isConfirmingClose,
                    request: closeRequest,
                    workspace: agent.workspaceLabel,
                    removeSavedChat: { if console.removeSavedChat(agent) { onClosed() } },
                    closeAgent: { Task { await performClose() } })
                : nil,
            removesSavedChat: removesSavedChat)
    }

    private func makeWorktreeStore(checkout: RepositoryCheckout) -> WorktreeDetailStore {
        let handoff = worktreeChangesHandoff
        let openWorktreeChanges: ((String) -> Void)? = showWorktreeChanges.map { _ in
            { directory in
                isShowingWorktree = handoff.stage(directory)
            }
        }
        return .forWorkspace(
            agent.agent.workspaceID, label: agent.workspaceLabel, checkout: checkout,
            on: agent.hostID, host: hosts.first(where: { $0.id == agent.hostID }), console: console,
            corePin: session.corePin, showChanges: openWorktreeChanges)
    }

    private var terminalSurface: some View {
        terminalScreen
            .portPreviewLinks(portPreview) { hideKeyboard() }
            .id(attach.terminalID)
        // Right over the terminal it stands in for, under everything else:
        // the header still says what is happening (#446).
        .overlay {
            if let frame = attach.lastFrame {
                TerminalLastFrameCover(frame: frame, background: themePalette.background)
            }
        }
        // A terminal that keeps its own size, a Rex Agent's, says when
        // another device set it, as its Terminals screen does (ADR 0053).
        // Over the output, under the floating buttons, the status dialog,
        // the drawer and the back header.
        .modifier(TerminalSizeNoticeOverlay(
            store: attach, palette: themePalette,
            colorScheme: terminal.themes.selection(for: themeAppearance)
                .chromeColorScheme(for: themeAppearance),
            edge: sizeNoticeEdge,
            top: max(backHeaderTop + AgentDetailHeader.controlSize, terminalTopInset) + 8 - terminalTopInset,
            bottom: 8))
        .onChange(of: attach.sizeNotice != nil, initial: true) { _, hasNotice in
            if hasNotice {
                let edge = TerminalSizeNotice.edge(forViewport: attach.localViewportText ?? "")
                if edge != sizeNoticeEdge { sizeNoticeEdge = edge }
            }
        }
        // Above alternateScreenBottomRegion; only the buttons take hits —
        // see MessageJumpChromeContainer.
        .overlay {
            MainActorContent { messageJumpChrome }
        }
        .overlay(alignment: .bottomTrailing) {
            MainActorContent { attachLinksChrome }
        }
        .overlay {
            MainActorContent { statusOverlay }
        }
        // Above the floating buttons and the status dialog: the open panel
        // covers them, and an ended terminal's dim would take every touch
        // meant for the handle, when the next step is often another of the
        // Workspace's terminals.
        .overlay {
            if let workspaceDrawer, !isBackHeaderExpanded {
                workspaceDrawer.opening(openTerminalOverview).palette(themePalette)
                    .clearing([messageJumpFrame, attachLinksFrame].compactMap { $0.map { $0.minY...$0.maxY } })
            }
        }
        .coordinateSpace(.named(Self.surfaceSpace))
        .safeAreaInset(edge: .bottom, spacing: 0) {
            ComposerStagingStatusBar(staging: session.staging)
                .ridesKeyboard(
                    keyboardInset, layoutInset: composerKeyboardLayout.contentInset,
                    isEnabled: composerRidesKeyboard)
        }
        // Below the keyboard's own inset, so the strip rides above the
        // keyboard while it is up and rests on the screen's edge once it is
        // down. It outlives the keyboard on purpose: an Agent is worth
        // switching to whether or not the user is typing.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            MainActorContent { inputChrome }
                .ridesKeyboard(
                    keyboardInset, layoutInset: composerKeyboardLayout.contentInset,
                    isEnabled: composerRidesKeyboard)
        }
        // Not SwiftUI's keyboard avoidance: it retracts in two stages and the
        // terminal would resize twice per dismissal. See TerminalKeyboardInset.
        .modifier(
            AgentTerminalKeyboardInsetModifier(
                height: composerKeyboardLayout.contentInset))
        // This dock is always present at the system keyboard's last complete
        // height. In iOS mode it is transparent behind the system keyboard;
        // in Tools mode it is already in place when UIKit removes its native
        // candidate row, so no intermediate gap is ever exposed.
        .overlay(alignment: .bottom) {
            if activeKeyboardPresentation != .hidden {
                let isToolsShown = activeKeyboardPresentation == .tools
                AgentToolsKeyboard(
                    insertText: insertToolsText,
                    context: terminalKeysContext,
                    keyboardControl: keyboardControl,
                    inputMode: inputMode.mode,
                    height: composerKeyboardLayout.availableToolsHeight,
                    quickKeysEnabled: true,
                    sendQuickKey: sendAgentQuickKey)
                .opacity(isToolsShown ? 1 : 0)
                .disabled(!isToolsShown)
                .allowsHitTesting(isToolsShown)
                .accessibilityElement(children: isToolsShown ? .contain : .ignore)
                .accessibilityHidden(!isToolsShown)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            MainActorContent {
                AgentUsageStrip(
                    model: sessionUsage.usage.model,
                    contextText: sessionUsage.contextText,
                    costText: sessionUsage.usage.costText,
                    rateText: sessionUsage.showsTokenRate ? sessionUsage.usage.rateText : nil,
                    isReserved: agent.sessionFilePath != nil,
                    palette: themePalette)
            }
        }
        .padding(.top, terminalTopInset)
        .overlay(alignment: .top) {
            MainActorContent {
                ZStack(alignment: .top) {
                    if headerControlPlacement == .floating || isBackHeaderExpanded || connectionRecoveryTitle != nil {
                        LinearGradient(
                            stops: [
                                .init(color: themePalette.background.opacity(0.72), location: 0),
                                .init(color: themePalette.background.opacity(0.42), location: 0.65),
                                .init(color: themePalette.background.opacity(0), location: 1),
                            ],
                            startPoint: .top,
                            endPoint: .bottom)
                        .frame(height: backHeaderTop + AgentDetailHeader.controlSize + 18)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                    AgentDetailHeader(
                        palette: themePalette,
                        isExpanded: $isBackHeaderExpanded,
                        onBack: showsBackButton && !usesVerticalToolbar ? { dismiss() } : nil,
                        actions: backHeaderActions,
                        agentActions: composerActions,
                        surfaceSwitch: chatSurfaceSwitch,
                        title: AgentDetailHeaderTitle(agent),
                        status: connectionRecoveryTitle.map { AgentDetailHeaderStatus(title: $0) },
                        controlPlacement: headerControlPlacement)
                    .environment(
                        \.colorScheme,
                        terminal.themes.selection(for: themeAppearance).chromeColorScheme(for: themeAppearance))
                    .padding(.horizontal, 12)
                    .padding(.top, backHeaderTop)
                }
                .modifier(CoveredByChatPanel(isCovered: suggestionsCoverHeader))
            }
        }
        .onWindowControlsHeightChange { windowControlsHeight = $0 }
        .background {
            // Keyboard geometry and the status bar inset follow this view's
            // own window, not whichever window of the app is key. The reader
            // also anchors the keyboard measurement to this screen's own
            // bottom edge, which a tab bar can hold above the window's (see
            // `TerminalKeyboardInset.contentBottomInset`).
            WindowReader(
                onWindow: { window in
                    keyboardInset.attach(to: window)
                    mountedWindow.attach(window)
                },
                onView: { window, view in
                    keyboardInset.attach(to: window, contentAnchor: view)
                })
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        // Through every safe-area region, not only the container's: SwiftUI
        // can take the home-indicator inset for a keyboard's, and a
        // container-only background then leaves it the app's own color.
        .background {
            terminal.themes.selection(for: themeAppearance)
                .surfaceBackground(for: themeAppearance)
                .ignoresSafeArea(.all, edges: surfaceEdges)
        }
        .ignoresSafeArea(.container, edges: .top)
        .toolbarColorScheme(
            terminal.themes.selection(for: themeAppearance)
                .chromeColorScheme(for: themeAppearance),
            for: .navigationBar)
        .interactivePopGestureEnabled(showsBackButton)
        .detailHeaderNavigationBar(headerControlPlacement)
        .modifier(AgentDetailHeaderBarControlsHost(
            placement: headerControlPlacement,
            palette: themePalette,
            isExpanded: $isBackHeaderExpanded,
            actions: { backHeaderActions },
            agentActions: { composerActions },
            surfaceSwitch: chatSurfaceSwitch,
            onBack: showsBackButton && usesVerticalToolbar ? { dismiss() } : nil))
        .prioritizesVerticalDetailToolbar()
    }

    private var headerSharesBar: Bool { AgentDetailHeader.levelsWithBar(barRow) }

    private var headerControlPlacement: AgentDetailHeaderControlPlacement {
        AgentDetailHeaderControlPlacement(
            headerSharesBar: headerSharesBar, usesVerticalToolbar: usesVerticalToolbar)
    }

    private var terminalTopInset: CGFloat {
        max(statusBarInset, topChromeInset, windowControlsHeight)
    }

    private var backHeaderTop: CGFloat {
        AgentDetailHeader.top(outputTop: terminalTopInset, barRow: barRow)
    }

    private var backHeaderActions: [AgentDetailHeaderAction] {
        var actions: [AgentDetailHeaderAction] = []
        if workspaceDrawer != nil {
            actions.append(AgentDetailHeaderAction(
                id: "terminals", title: "Overview", systemImage: "square.grid.2x2",
                showsInRow: true
            ) {
                openTerminalOverview()
            })
        }
        if let showChanges {
            actions.append(AgentDetailHeaderAction(
                id: "changes", title: "Changes", systemImage: "arrow.triangle.branch", showsInRow: true,
                perform: showChanges))
        }
        if let showFiles {
            actions.append(AgentDetailHeaderAction(
                id: "files", title: "Files", systemImage: "folder", showsInRow: true
            ) {
                hideKeyboard()
                showFiles()
            })
        }
        if let showArtifacts {
            actions.append(AgentDetailHeaderAction(
                id: "artifacts", title: "Artifacts", systemImage: "cube"
            ) {
                hideKeyboard()
                showArtifacts()
            })
        }
        if let portPreview, portPreview.isOffered {
            actions.append(AgentDetailHeaderAction(id: "ports", title: "Ports", systemImage: PortPreviewCopy.symbol) {
                hideKeyboard()
                portPreview.showPorts()
            })
        }
        if console.offersTitleRename(for: agent) {
            actions.append(AgentDetailHeaderAction(id: "rename", title: "Rename", systemImage: "pencil") {
                sharedModals.titleRename = console.titleRenameStore(for: agent)
            })
        }
        if console.capabilities(for: agent.hostID).renamesExistingTabs, !console.isSavedChat(agent.id) {
            actions.append(AgentDetailHeaderAction(
                id: "rename-tab", title: "Rename Tab", systemImage: "rectangle.and.pencil.and.ellipsis"
            ) {
                sharedModals.tabRename = TabRenameRequest(hostID: agent.hostID, tabID: agent.agent.tabID,
                                                          label: agent.tabLabel ?? "", instance: session.corePin.joined)
            })
        }
        if console.offersHandOff(for: agent) {
            actions.append(AgentDetailHeaderAction(id: "hand-off", title: "Hand Off", systemImage: HandOffCopy.symbol) {
                sharedModals.handOffRequest = HandOffRequest(source: agent)
            })
        }
        let offers = AgentDetailMenuOffers(
            capabilities: console.capabilities(for: agent.hostID), workspaceID: agent.agent.workspaceID,
            removesSavedChat: console.isSavedChat(agent.id))
        if offers.movePane {
            actions.append(AgentDetailHeaderAction(id: "move-pane", title: "Move to Workspace", systemImage: MovePaneCopy.symbol) {
                sharedModals.movePaneRequest = MovePaneRequest(agent: agent, instance: session.corePin.joined)
            })
        }
        if offers.copyPaneID, let paneID = console.capabilities(for: agent.hostID).copyablePaneID(agent.agent.paneID) {
            actions.append(AgentDetailHeaderAction(
                id: "copy-pane-id", title: "Copy Pane ID", systemImage: PaneIDCopy.symbol,
                subtitle: PaneIDCopy.menuSubtitle(paneID)
            ) {
                PaneIDCopy.copy(paneID)
            })
        }
        return actions
    }

    /// Direct Input keeps its own keyboard handling, and the tools dock is
    /// not a keyboard that moves.
    private var composerRidesKeyboard: Bool {
        !isDirectInput && directToComposerHandoffID == nil && composerKeyboardPresentation != .tools
    }

    private func prepareComposerKeyboardPresentation(
        _ presentation: AgentComposerKeyboardPresentation
    ) {
        switch presentation {
        case .tools:
            keyboardInset.pauseHeightCapture()
        case .hidden:
            keyboardInset.resumeHeightCapture()
        case .system:
            keyboardInset.resumeHeightCapture()
            keyboardInset.expectSoftwareKeyboard()
        }
        if composerKeyboardPresentation == .tools, presentation != .tools {
            keyboardInset.skipKeyboardRideLeavingToolsDock()
        }
    }

    @ViewBuilder
    private var inputChrome: some View {
        if isDirectInput, directToComposerHandoffID == nil {
            directInputChrome
        } else {
            ZStack(alignment: .bottom) {
                composerChrome
                    .opacity(directToComposerHandoffID == nil ? 1 : 0)
                    .allowsHitTesting(directToComposerHandoffID == nil)
                    .accessibilityElement(children: directToComposerHandoffID == nil ? .contain : .ignore)
                    .accessibilityHidden(directToComposerHandoffID != nil)
                if directToComposerHandoffID != nil {
                    // Composer is mounted underneath so its UITextView can take
                    // first responder, but the visible chrome keeps describing
                    // the terminal that still owns hardware input until then.
                    directInputChrome
                }
            }
            .frame(
                height: directToComposerHandoffID == nil ? nil : directInputChromeHeight,
                alignment: .bottom)
            .clipShape(Rectangle().inset(by: directToComposerHandoffID == nil ? -2_000 : 0))
        }
    }

    private var directInputChrome: some View {
        AgentDirectInputChrome(
            context: AgentDirectInputChromeContext(
                presentation: .init(
                    status: agent.agent.status,
                    hostTelemetry: hostTelemetry,
                    changes: statusChanges,
                    chromeColorScheme: terminal.themes.selection(for: themeAppearance)
                        .chromeColorScheme(for: themeAppearance),
                    isKeyboardUp: directSwitcherKeyboardIsUp,
                    isToolsKeyboardPresented: usesDirectToolsKeyboard),
                interactions: .init(
                    switcher: agentSwitcher,
                    actions: composerActions,
                    toggleKeyboard: toggleDirectKeyboard,
                    switchKeyboard: directKeyboardSwitchAction,
                    sendQuickKey: sendAgentQuickKey,
                    paste: { text in keyboardControl.paste(text) },
                    showComposer: { selectInputMode(.composer) },
                    restoreComposerThen: restoreComposerThen)))
            .onAppear {
                interactionProbe?.value?.directInputChromeDidAppear(
                    sendQuickKey: { key in sendAgentQuickKey(key) },
                    toggleDirectKeyboard: { toggleDirectKeyboard() },
                    switchDirectKeyboard: presentedDirectKeyboardSwitchAction)
            }
            .onDisappear { interactionProbe?.value?.directInputChromeDidDisappear() }
            .onChange(of: isDirectKeyboardSwitchPresented) { _, _ in
                interactionProbe?.value?.updateSwitchDirectKeyboard(
                    presentedDirectKeyboardSwitchAction)
            }
            .onGeometryChange(for: CGFloat.self) { geometry in
                geometry.size.height
            } action: { height in
                directInputChromeHeight = height
            }
    }

    /// This window's Attach, since another window can show the same Agent's Composer.
    private var sendPolicy: ComposerDeliveryPolicy {
        let paneID = agent.agent.paneID
        let hostID = agent.hostID
        let corePin = session.corePin
        return session.terminalSendPolicy(attach: attach, kind: agent.agent.kind) { [console] in
            try await console.readAgentScreen(paneID, on: hostID, keepingTo: corePin)
        }
    }

    private var composerChrome: some View {
        AgentComposerView(
            store: composer,
            status: agent.agent.status,
            hostTelemetry: hostTelemetry,
            changes: statusChanges,
            chromeColorScheme: terminal.themes.selection(for: themeAppearance)
                .chromeColorScheme(for: themeAppearance),
            switcher: agentSwitcher,
            keyboardHandoff: keyboardHandoff,
            inheritsKeyboardHandoff: inheritsKeyboardHandoff,
            keyboardHeight: composerKeyboardLayout.availableToolsHeight,
            actions: composerActions,
            attachLinksPopover: attachLinksPopover(from: .composerChip),
            skills: skills,
            keyboardPresentation: $composerKeyboardPresentation,
            prepareKeyboardPresentation: prepareComposerKeyboardPresentation,
            modeControl: composerModeControl,
            keyboardHandoffID: directToComposerHandoffID,
            isKeyboardHandoffCurrent: { id in
                isOnStage()
                    && keyboardInset.activeResponderHandoffID == id
                    && directToComposerHandoffID == id
            },
            onFirstResponderRequest: composerFirstResponderRequest,
            onKeyboardHandoffSettled: composerKeyboardHandoffSettled,
            sendPolicy: sendPolicy,
            keyboardDismissRequest: composerKeyboardDismissRequest,
            collapsesWithoutKeyboard: false,
            interrupt: stopInterrupt,
            offersSend: console.capabilities(for: agent.hostID).composerSend,
            buttonLayout: console.composerButtons.layout(for: agent.hostID),
            sendTo: AgentComposerSendTo(from: agent, console: console, open: { id in onSwitch(id) }),
            keyboardInset: keyboardInset,
            suggestionCeiling: max(terminalTopInset, backHeaderTop + AgentDetailHeader.controlSize + 4),
            suggestionsCoverCeiling: { suggestionsCoverHeader = $0 },
            keyPath: AgentComposerKeyPath(
                route: console.sendsAgentKeysAsHerdrNames(on: agent.hostID) ? .herdrNames : .encoded,
                keys: session.agentKeys))
    }

    /// The Composer's Stop: one Esc over the Attach PTY, or on a core Host the
    /// core's own interrupt, or nil to keep Send (`ConsoleStore.terminalInterrupt`).
    private var stopInterrupt: AgentComposerInterrupt? {
        console.terminalInterrupt(for: agent, keepingTo: session.corePin, attach: attach) { interruptAgent() }
    }

    /// The interaction probe's Stop, as the Composer's button runs it: the
    /// same interrupt and wait, and nothing when there is no interrupt.
    private func stopFromProbe() {
        guard let interrupt = stopInterrupt, composer.acceptsDelivery else { return }
        composer.stop.stop(waiting: interrupt.wait, using: interrupt.perform)
    }

    /// Attached to the control itself: a popover on the whole detail anchors
    /// to the detail's bounds and floats detached from the chip on iPad.
    private func attachLinksPopover(from origin: AttachLinksOrigin) -> AttachLinksPopover {
        AttachLinksPopover(
            origin: origin,
            presentedOrigin: $attachLinksOrigin,
            links: attach.attachLinks,
            open: { link in openAttachLink(link) },
            copy: { link in UIPasteboard.general.string = link.target },
            previews: { [portPreview] link in portPreview?.accepts(link.url) ?? false },
            files: offeredFiles,
            uncheckedFiles: showFiles != nil ? attach.uncheckedFilePathCount : 0,
            filePreview: { path in makeFilePreview(path) },
            insertPath: canInsertFilePath ? { path in insertFilePath(path) } : nil)
    }

    private var offeredFiles: [AttachFile] {
        showFiles != nil ? attach.attachFiles : []
    }

    private var linkCount: Int {
        attach.attachLinks.count + offeredFiles.count
    }

    private var canInsertFilePath: Bool {
        !console.isSavedChat(agent.id) && console.capabilities(for: agent.hostID).composerSend
    }

    private func makeFilePreview(_ path: String) -> HostFilePreview {
        let files = console.chatHostFiles(for: agent.hostID).finishingEachRequest
        let written = path.hasPrefix("./") ? String(path.dropFirst(2)) : path
        let directory = agent.directory
        return HostFilePreview(
            path: written, name: RemoteHostPath.lastComponent(of: written), size: nil, modified: nil,
            files: files, hostID: agent.hostID, openedBy: agent.agent.terminalID,
            cache: console.hostFileCache, pace: previewPace,
            resolvePath: {
                if written.hasPrefix("/") { return RemoteFilePath.windowsForSFTP(written) }
                let home = written.hasPrefix("~/") ? try await files.home() : nil
                guard let resolved = ChatImagePath.resolve(written, cwd: directory, home: home) else {
                    throw ChatImagePreviewError.invalidPath
                }
                return RemoteFilePath.windowsForSFTP(resolved)
            })
    }

    private func insertFilePath(_ path: String) {
        let usesWindowsFiles = console.capabilities(for: agent.hostID).offersWindowsFiles
        let reference = agent.directory.map {
            HostFilesBrowser.reference(
                to: path, from: usesWindowsFiles ? RemoteFilePath.windowsForSFTP($0) : $0)
        } ?? path
        composer.insertIntoDraft(reference)
        attachLinksOrigin = nil
    }

    /// Chat and this terminal, for an Agent that has Chat. Chat always uses
    /// the Composer, so leaving Direct Input this way keeps the saved mode.
    private var chatSurfaceSwitch: AgentDetailSurfaceSwitch? {
        showChat.map { showChat in
            AgentDetailSurfaceSwitch(current: .terminal) { _ in
                armSameAgentKeyboardHandoffIfKeyboardIsUp()
                showChat()
            }
        }
    }

    private var composerModeControl: TerminalAgentSwitcherModeControl {
        .button(
            systemImage: "rectangle.bottomhalf.inset.filled",
            accessibilityLabel: AgentDirectInputPresentation.hideComposerAccessibilityLabel,
            accessibilityHint: AgentDirectInputPresentation.hideComposerAccessibilityHint,
            action: { selectInputMode(.direct) })
    }

    /// Switcher toggle glyph: first responder or tools, not software inset alone.
    private var directSwitcherKeyboardIsUp: Bool {
        keyboardControl.isKeyboardUp || usesDirectToolsKeyboard || keyboardInset.height > 0
    }

    private var directKeyboardSwitchAction: (() -> Void)? {
        guard isDirectKeyboardSwitchAvailable else { return nil }
        return { switchDirectKeyboard() }
    }

    private var presentedDirectKeyboardSwitchAction: (() -> Void)? {
        guard isDirectKeyboardSwitchPresented else { return nil }
        return directKeyboardSwitchAction
    }

    private var isDirectKeyboardSwitchPresented: Bool {
        directSwitcherKeyboardIsUp && isDirectKeyboardSwitchAvailable
    }

    private var isDirectKeyboardSwitchAvailable: Bool {
        composerKeyboardLayout.availableToolsHeight > 0
            || keyboardInset.lastPresentedHeight > 0
            || keyboardControl.isKeyboardUp
    }

    /// Tools author into the active input surface without adding Enter or
    /// restoring the hidden Composer. Reuse Snippet validation and paste framing.
    private func insertToolsText(_ text: String) {
        if isDirectInput {
            guard let terminal = keyboardControl.terminal else { return }
            keyboardControl.noteReliableInputBegan()
            attach.insertSnippet(text, bracketedPaste: terminal.usesBracketedPaste)
        } else {
            composer.insertIntoDraft(text)
        }
    }

    /// Esc is a known key, not a raw `0x1B` that might start CSI/SS3.
    /// With no modifiers armed this stays on the attach fast path
    /// byte-for-byte; armed ⌃/⌥ (#270) routes through the control so the
    /// next key's bytes carry the xterm modifier and consume the one-shot.
    private func sendAgentQuickKey(_ key: AgentQuickKey) {
        if key == .escape, keyboardControl.pendingModifiers.isEmpty {
            keyboardControl.noteReliableInputBegan()
            if console.recordsHeelerAnswers(on: agent.hostID),
                TmuxConsoleProjection.toolsEscapeDeclines(kind: agent.agent.kind, status: agent.agent.status)
            {
                let agent = agent
                let attach = attach
                let console = console
                Task {
                    guard await attach.sendEscapeKeyAcknowledged() else { return }
                    await console.recordHeelerAnswer(declines: true, for: agent)
                }
                return
            }
            attach.sendEscapeKey()
            return
        }
        keyboardControl.sendQuickKey(key)
    }

    /// The Composer's Stop: Esc on the attach fast path, always plain. An
    /// armed ⌃/⌥ stays for the key it was armed for.
    private func interruptAgent() -> AgentInterruptOutcome {
        keyboardControl.noteReliableInputBegan()
        return attach.sendEscapeKey()
            ? .sent : .failed(String(localized: "The terminal isn't connected, so Esc wasn't sent."))
    }

    private func selectInputMode(_ mode: AgentInputMode) {
        guard mode != inputMode.mode else { return }
        guard composerToDirectHandoffID == nil,
              directToComposerHandoffID == nil,
              settlingKeyboardHandoffID == nil
        else { return }
        if mode == .direct, composerKeyboardPresentation == .system {
            directKeyboardIntent.setWantsKeyboard(true)
            keyboardControl.setKeyboardMode(.text)
            let id = keyboardInset.beginDestinationOwnedResponderHandoff(
                currentHeight: currentWindowKeyboardHeight
            ) { expiredID in
                cancelKeyboardHandoff(expiredID)
            }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                composerToDirectHandoffID = id
            }
            return
        }
        if mode == .composer,
           isDirectInput,
           keyboardControl.isFirstResponder,
           !usesDirectToolsKeyboard
        {
            let id = keyboardInset.beginResponderHandoff(
                currentHeight: currentWindowKeyboardHeight
            ) { expiredID in
                cancelKeyboardHandoff(expiredID)
            }
            keyboardHandoff.arm(for: agent.id)
            composerKeyboardPresentation = .system
            directToComposerHandoffID = id
            return
        }
        applyInputMode(mode)
    }

    private func applyInputMode(
        _ mode: AgentInputMode,
        preservingKeyboardHandoff: Bool = false
    ) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            switch mode {
            case .direct:
                if !preservingKeyboardHandoff {
                    prepareComposerKeyboardPresentation(.hidden)
                    composerToDirectHandoffID = nil
                }
                composerKeyboardPresentation = .hidden
                usesDirectToolsKeyboard = false
                expectsDirectSystemKeyboard = false
                keyboardControl.setKeyboardMode(.text)
                inputMode.select(.direct)
            case .composer:
                usesDirectToolsKeyboard = false
                expectsDirectSystemKeyboard = false
                directKeyboardIntent.setWantsKeyboard(false)
                keyboardControl.setKeyboardMode(.text)
                if !preservingKeyboardHandoff {
                    keyboardControl.dismissKeyboard()
                    keyboardInset.resumeHeightCapture()
                }
                inputMode.select(.composer)
                directToComposerHandoffID = nil
                // Composer onAppear consumes this and focuses the draft.
                if !preservingKeyboardHandoff {
                    keyboardHandoff.arm(for: agent.id)
                }
            }
        }
        switch mode {
        case .direct:
            UIAccessibility.post(
                notification: .announcement,
                argument: String(localized: "Keyboard. Typing into the Agent."))
            if !keyboardControl.isFirstResponder {
                Task { @MainActor in
                    await Task.yield()
                    guard isOnStage(), isDirectInput else { return }
                    directKeyboardIntent.setWantsKeyboard(true)
                    keyboardControl.requestKeyboard()
                }
            }
        case .composer:
            UIAccessibility.post(notification: .announcement, argument: String(localized: "Composer."))
        }
    }

    /// Drops this view's handoff and releases the inset's freeze. A switch
    /// the destination already accepted stands. The inset's guard calls this
    /// after it has released and reconciled the freeze itself, so for an
    /// accepted handoff this only clears the view's state.
    private func cancelKeyboardHandoff(_ id: UUID) {
        let destinationAccepted = settlingKeyboardHandoffID == id
        var ownsHandoff = false
        if composerToDirectHandoffID == id {
            composerToDirectHandoffID = nil
            if !destinationAccepted {
                directKeyboardIntent.setWantsKeyboard(false)
            }
            ownsHandoff = true
        }
        if directToComposerHandoffID == id {
            directToComposerHandoffID = nil
            keyboardHandoff.cancel(for: agent.id)
            ownsHandoff = true
        }
        if settlingKeyboardHandoffID == id {
            settlingKeyboardHandoffID = nil
            ownsHandoff = true
        }
        guard ownsHandoff else { return }
        keyboardInset.cancelResponderHandoff(
            id, currentHeight: currentWindowKeyboardHeight)
    }

    private func currentWindowKeyboardHeight() -> CGFloat? {
        guard let window = keyboardControl.terminal?.window else { return nil }
        return keyboardInset.keyboardHeight(in: window)
    }

    private func cancelKeyboardHandoffs() {
        if let id = composerToDirectHandoffID
            ?? directToComposerHandoffID
            ?? settlingKeyboardHandoffID
        {
            cancelKeyboardHandoff(id)
        }
    }

    private func composerFirstResponderRequest(_ id: UUID, _ succeeded: Bool) {
        guard directToComposerHandoffID == id else { return }
        guard succeeded else {
            cancelKeyboardHandoff(id)
            return
        }
        settlingKeyboardHandoffID = id
        // The Composer has no timeout of its own; the inset's is its.
        keyboardInset.acceptResponderHandoff(id)
        applyInputMode(.composer, preservingKeyboardHandoff: true)
    }

    private func composerKeyboardHandoffSettled(_ id: UUID) {
        endKeyboardHandoff(id)
    }

    private func endKeyboardHandoff(_ id: UUID) {
        guard settlingKeyboardHandoffID == id else { return }
        settlingKeyboardHandoffID = nil
        if composerToDirectHandoffID == id {
            composerToDirectHandoffID = nil
        }
        keyboardInset.endResponderHandoff(
            id, currentHeight: currentWindowKeyboardHeight)
    }

    private func restoreComposerThen(_ action: @escaping () -> Void) {
        selectInputMode(.composer)
        Task { @MainActor in
            await Task.yield()
            action()
        }
    }

    private func toggleDirectKeyboard() {
        guard isOnStage() else { return }
        if usesDirectToolsKeyboard || keyboardControl.isKeyboardUp {
            hideDirectKeyboard()
            keyboardHandoff.keyboardWasPutAway()
        } else {
            keyboardHandoff.keyboardCameUp()
            directKeyboardIntent.setWantsKeyboard(true)
            keyboardControl.requestKeyboard()
        }
    }

    private func hideDirectKeyboard() {
        if usesDirectToolsKeyboard {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                usesDirectToolsKeyboard = false
                expectsDirectSystemKeyboard = false
                keyboardInset.resumeHeightCapture()
                keyboardControl.setKeyboardMode(.text)
            }
        } else {
            expectsDirectSystemKeyboard = false
        }
        directKeyboardIntent.setWantsKeyboard(false)
        keyboardControl.dismissKeyboard()
    }

    /// See `TerminalKeyboardMode.controlsReleaseFirstResponder`.
    private var toolsDockReleasesFocus: Bool {
        TerminalKeyboardMode.controlsReleaseFirstResponder
    }

    private func switchDirectKeyboard() {
        guard isOnStage() else { return }
        guard !usesDirectToolsKeyboard else {
            showDirectSystemKeyboard()
            return
        }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            expectsDirectSystemKeyboard = false
            keyboardInset.pauseHeightCapture()
            usesDirectToolsKeyboard = true
            keyboardControl.setKeyboardMode(.controls)
        }
        if toolsDockReleasesFocus {
            directKeyboardIntent.setWantsKeyboard(false)
            keyboardControl.dismissKeyboard()
        } else {
            directKeyboardIntent.setWantsKeyboard(true)
            keyboardControl.requestKeyboard()
        }
    }

    /// Tools → iOS keyboard. Holds `.system` through UIKit's coalesce window
    /// so content inset stays at lastPresentedHeight instead of dipping to
    /// zero. On iPad the dock released first responder, so the keyboard is
    /// requested again unless the tap that raised it already did.
    private func showDirectSystemKeyboard() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            expectsDirectSystemKeyboard = true
            keyboardInset.resumeHeightCapture()
            usesDirectToolsKeyboard = false
            keyboardControl.setKeyboardMode(.text)
        }
        directKeyboardIntent.setWantsKeyboard(true)
        if toolsDockReleasesFocus, !keyboardControl.isFirstResponder {
            keyboardControl.requestKeyboard()
        }
    }

    private func armDirectKeyboardClaimIfNeeded() {
        guard isDirectInput else { return }
        guard AgentDirectInputPresentation.shouldClaimKeyboard(
            wantsKeyboard: directKeyboardIntent.wantsKeyboard,
            isKeyboardUp: keyboardControl.isKeyboardUp,
            usesToolsKeyboard: usesDirectToolsKeyboard,
            softwareKeyboardHeight: keyboardInset.height)
        else { return }
        // Same-screen replacements read this intent directly. Arming another
        // one-shot here would survive consumption and reopen a later visit.
        directKeyboardIntent.setWantsKeyboard(true)
    }

    /// Takes a picture of the terminal as it last drew, for a return after a
    /// possible suspension to show while it rebuilds the terminal (#446).
    /// The store keeps it only from a live terminal that has drawn.
    private func keepLastFrame() {
        guard attach.terminalStatus == .live, attach.hasRenderedOutput,
            let view = keyboardControl.terminal, let frame = TerminalLastFrame.capture(view)
        else { return }
        attach.keepLastFrame(frame)
    }

    private func handleActivation() {
        let afterPossibleSuspension = activity.lastAbsenceMayHaveSuspended
        if afterPossibleSuspension {
            armDirectKeyboardClaimIfNeeded()
        }
        attach.didBecomeActive(
            activation: activity.activationCount,
            afterPossibleSuspension: afterPossibleSuspension)
    }

    private func openAttachLink(_ link: AttachLink) {
        let openURL = openURL
        let portPreview = portPreview
        attach.openAttachLink(link) { url in
            guard !Task.isCancelled else { return false }
            // A page on the Host's own loopback interface: the browser
            // would look for it on this device.
            if let portPreview, portPreview.accepts(url) {
                hideKeyboard()
                return portPreview.open(url)
            }
            let (results, continuation) = AsyncStream<Bool>.makeStream(
                bufferingPolicy: .bufferingNewest(1))
            openURL(url) { accepted in
                continuation.yield(accepted)
                continuation.finish()
            }
            return await withTaskCancellationHandler {
                for await accepted in results {
                    return accepted
                }
                return false
            } onCancel: {
                continuation.finish()
            }
        }
    }

    /// Opens another Agent from the switcher strip or the new-agent sheet;
    /// see `leave(_:)`.
    private func switchToAgent(_ id: ConsoleAgent.ID) {
        guard id != agent.id else { return }
        leave(.switched(id))
    }

    /// Another Agent's screen takes this one over. The selection change
    /// rebuilds this screen from scratch: an Agent that opens on its terminal
    /// claims the keyboard through the handoff as it comes up, and one that
    /// opens on Chat comes in once the keyboard has gone down here, brought
    /// in by the detail around this screen (`AgentKeyboardDeparture`).
    private func leave(_ departure: AgentDeparture) {
        chatDepartures?.awaitingKeyboardHide.wrappedValue = nil
        guard departure.agentID != agent.id, let chatDepartures,
              chatDepartures.opensOnChat(departure.agentID), keyboardIsUpForHandoff
        else {
            armAgentKeyboardHandoffIfKeyboardIsUp(for: departure.agentID)
            complete(departure)
            return
        }
        // A focused Composer's own switcher arms the handoff before it asks
        // for the switch.
        keyboardHandoff.cancel(for: departure.agentID)
        // A hardware keyboard, or a tools dock without a responder, leaves
        // nothing for UIKit to animate. Waiting is set before the hide.
        let animatesHide = keyboardInset.height > 0
        if animatesHide { chatDepartures.awaitingKeyboardHide.wrappedValue = departure }
        hideKeyboard()
        if !animatesHide { complete(departure) }
    }

    /// Routes a departure that has nothing to wait for.
    private func complete(_ departure: AgentDeparture) {
        switch departure {
        case .switched(let id):
            onSwitch(id)
        }
    }

    /// Hides whichever keyboard is up, the tools dock included, as the
    /// switcher row's keyboard button does.
    private func hideKeyboard() {
        if isDirectInput {
            hideDirectKeyboard()
        } else {
            composerKeyboardDismissRequest += 1
        }
    }

    /// Whether leaving this screen should bring the keyboard up on the next
    /// one. The strip and drawer outlive the keyboard, so a move made with
    /// the keyboard down must not raise one on the other side. Direct Input
    /// may keep first responder with a hardware keyboard and a zero inset.
    private var keyboardIsUpForHandoff: Bool {
        isDirectInput
            ? AgentDirectInputPresentation.shouldClaimKeyboard(
                wantsKeyboard: directKeyboardIntent.wantsKeyboard,
                isKeyboardUp: keyboardControl.isKeyboardUp,
                usesToolsKeyboard: usesDirectToolsKeyboard,
                softwareKeyboardHeight: keyboardInset.height)
            : keyboardInset.isKeyboardShown
    }

    private func armAgentKeyboardHandoffIfKeyboardIsUp(for id: ConsoleAgent.ID) {
        guard id != agent.id, keyboardIsUpForHandoff else { return }
        keyboardHandoff.arm(
            for: id, mode: isDirectInput && usesDirectToolsKeyboard ? .controls : .text)
    }

    /// For Chat replacing this screen on the same Agent. Chat always types
    /// through its Composer, so the keyboard it inherits is the text one.
    private func armSameAgentKeyboardHandoffIfKeyboardIsUp() {
        guard keyboardIsUpForHandoff else { return }
        keyboardHandoff.arm(for: agent.id, mode: .text)
    }

    private func armShellTerminalKeyboardHandoff(_ carriesKeyboard: Bool) {
        if carriesKeyboard {
            keyboardHandoff.armShellTerminal()
        } else {
            keyboardHandoff.cancelShellTerminal()
        }
    }

    private func openTerminalOverview() {
        terminalOverviewKeyboard = keyboardIsUpForHandoff
            ? (isDirectInput && usesDirectToolsKeyboard ? .controls : .text) : nil
        hideKeyboard()
        isShowingTerminalOverview = true
    }

    private func pickFromTerminalOverview(_ pick: TerminalOverviewPick) {
        guard let workspaceDrawer else { return }
        let keyboard = terminalOverviewKeyboard
        switch pick {
        case .terminal(let target):
            if let agentID = target.agentID {
                if let keyboard, agentID != agent.id {
                    if chatDepartures?.opensOnChat(agentID) == true {
                        keyboardHandoff.cancel(for: agentID)
                    } else {
                        keyboardHandoff.arm(for: agentID, mode: keyboard)
                    }
                }
            } else {
                armShellTerminalKeyboardHandoff(keyboard != nil)
            }
            workspaceDrawer.onSelect(target)
        case .newTerminal:
            guard let onNewTerminal = workspaceDrawer.onNewTerminal else { return }
            armShellTerminalKeyboardHandoff(keyboard != nil)
            onNewTerminal()
        }
    }

    private func performClose() async {
        if await attach.confirmClose() {
            onClosed()
        } else {
            sharedModals.closeErrorMessage = attach.closeFailureMessage
        }
    }

    /// The dialog wears the terminal's theme, not the system's.
    private var themePalette: TerminalThemePalette {
        terminal.themes.selection(for: themeAppearance).palette(for: themeAppearance)
    }

    private var messageJumpAvailability: MessageJumpControlAvailability {
        MessageJumpControlAvailability.evaluate(
            isAlternateScreen: messageJump.scrollControl.isAlternateScreen,
            canScrollRemoteContent: messageJump.scrollControl.canScrollRemoteContent,
            reach: messageJump.reach,
            runningDirection: messageJump.runningDirection)
    }

    @ViewBuilder
    private var attachLinksChrome: some View {
        if isDirectInput,
           let links = AgentComposerLinkPresentation(count: linkCount)
        {
            Button {
                attachLinksOrigin = .floatingButton
            } label: {
                Image(systemName: "link")
                    .font(.system(size: 15, weight: .semibold))
                    .opacity(TerminalFloatingButtonStyle.iconOpacity)
            }
            .buttonStyle(TerminalFloatingButtonStyle(highlight: themePalette.foreground))
            .background {
                TerminalFloatingControlBackground(palette: themePalette)
            }
            .foregroundStyle(themePalette.foreground)
            .hoverEffect(.highlight)
            .accessibilityLabel("Attach Links")
            .accessibilityValue(links.accessibilityValue)
            .modifier(attachLinksPopover(from: .floatingButton))
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.surfaceSpace)) } action: {
                attachLinksFrame = $0
            }
            .onDisappear { attachLinksFrame = nil }
            .padding(.trailing, MessageJumpPlacement.trailingPadding)
            .padding(.bottom, 8)
        }
    }

    @ViewBuilder
    private var messageJumpChrome: some View {
        MessageJumpChromeOverlay(
            availability: messageJumpAvailability,
            runningDirection: messageJump.runningDirection,
            palette: themePalette,
            minimumBottomInset: isDirectInput && linkCount > 0
                ? MessageJumpControlView.buttonSize + 16 : 0,
            edgeFraction: terminal.edgeDock.fraction(for: .messageJump),
            onOlder: { jumpToOlderMessage() },
            onNewer: { jumpToNewerMessageOrLive() },
            onDock: { terminal.edgeDock.setFraction($0, for: .messageJump) },
            // Reported from UIKit layout, so the state changes after it.
            onFrameChange: { frame in Task { @MainActor in messageJumpFrame = frame } })
        // Hit-test only while enabled. The in-flight spinner must not eat
        // terminal drags. Placement and pass-through live in
        // MessageJumpChromeContainer.
        .allowsHitTesting(messageJumpAvailability.isEnabled)
    }

    private func jumpToOlderMessage() {
        let availability = messageJumpAvailability
        guard availability.isEnabled, availability.showsOlder else { return }
        messageJump.runJump(.older) { session in
            // Entry generation/cancellation already checked inside runJump
            // before this body is entered.
            _ = await self.messageJump.jumpOlder(in: session)
        }
    }

    /// Walks toward live one user message at a time. When no newer message
    /// remains, finishes the trip with ``returnToLive()`` so the same button
    /// covers both "next message" and "back to live" (issue #268). The follow-up
    /// is abandoned if the Attach session was replaced while `jump` was awaited.
    private func jumpToNewerMessageOrLive() {
        let availability = messageJumpAvailability
        guard availability.isEnabled, availability.showsNewer else { return }
        messageJump.runJump(.newer) { session in
            _ = await self.messageJump.jumpNewerOrLive(in: session)
        }
    }

    private var liveInAnotherWindow: LiveInAnotherWindowPresentation? {
        LiveInAnotherWindowPresentation(
            access: console.capabilities(for: agent.hostID)
                .terminalAccess(sceneRouting?.terminalAccess(for: agent.hostID)))
    }

    private var connectionRecoveryTitle: String? {
        if liveInAnotherWindow == nil, attach.lastFrame == nil, !attach.hasRenderedOutput,
            [.waitingForSize, .connecting, .reconnecting].contains(attach.terminalStatus)
        {
            return nil
        }
        if attach.terminalStatus == .reconnecting { return String(localized: "Reconnecting…") }
        if let title = console.connectionRecoveryTitle(for: agent.hostID) { return title }
        // The last frame stands in for the terminal a foreground return is
        // rebuilding: the small header status says so in place of the full
        // connecting card, which the title being set keeps away (#446).
        if attach.lastFrame != nil {
            return console.hostStatuses[agent.hostID] == .connected
                ? String(localized: "Updating session…") : String(localized: "Reconnecting…")
        }
        return nil
    }

    @ViewBuilder
    private var statusOverlay: some View {
        if let away = liveInAnotherWindow {
            // Ahead of the terminal status: this window released its Attach
            // on purpose, so its stopped terminal says nothing useful.
            TerminalStatusDialog(
                systemImage: away.systemImage,
                title: away.title,
                message: away.message,
                palette: themePalette
            ) {
                if away.showsTakeOver {
                    Button(LiveInAnotherWindowPresentation.takeOverTitle) {
                        sceneRouting?.takeOverTerminal(for: agent.hostID)
                    }
                    .buttonStyle(.terminalStatusPrimary)
                }
            }
        } else if connectionRecoveryTitle == nil,
            let presentation = TerminalStatusPresentation(status: attach.terminalStatus)
        {
            switch presentation.kind {
            case .connecting:
                HostLinkStatus(
                    link: presentation.hostLink,
                    hostName: hosts.first { $0.id == agent.hostID }?.displayName,
                    title: presentation.title,
                    detail: presentation.message,
                    theme: terminal.themes.selection(for: themeAppearance),
                    appearance: themeAppearance,
                    backdrop: true)
            case .ended:
                if console.hostStatuses[agent.hostID] != .connected,
                    let certIssue = certProfileStore.actionableIssue(
                        forProfileID: console.certificateProfileID(for: agent.hostID))
                {
                    SSHCertificateTerminalStatusDialog(
                        issue: certIssue,
                        controller: certRenewal,
                        hostName: hosts.first { $0.id == agent.hostID }?.displayName,
                        palette: themePalette,
                        dimsBackground: presentation.dimsBackground,
                        sourceID: "agentTerminal.\(agent.hostID.uuidString)",
                        accessibilityID: "agentTerminal.renewCertificate",
                        onRenewed: { _, _ in pendingCertRetry = true })
                } else {
                    TerminalStatusDialog(
                        systemImage: "cable.connector.slash",
                        title: presentation.title,
                        message: presentation.message,
                        palette: themePalette,
                        dimsBackground: presentation.dimsBackground
                    ) {
                        Button("Reattach") { attach.retryTerminal() }
                            .buttonStyle(.terminalStatusPrimary)
                    }
                }
            case .finished:
                TerminalStatusDialog(
                    systemImage: "stop.circle",
                    title: String(localized: "Agent Ended"),
                    message: console.agentEndedMessage(of: agent.id, keepingTo: session.corePin)
                        ?? presentation.message,
                    palette: themePalette,
                    dimsBackground: presentation.dimsBackground)
            }
        } else {
            // .live needs nothing, and .stopped only reaches the view while the
            // screen is on its way off stage (see `AgentAttachStore.terminalStatus`).
            EmptyView()
        }
    }

    @ViewBuilder
    private var pasteReviewSheet: some View {
        if let review = attach.pendingPaste {
            NavigationStack {
                VStack(alignment: .leading, spacing: 12) {
                    Text(
                        "\(review.lineCount) lines, \(review.characterCount) characters")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    ScrollView {
                        Text(review.preview)
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(12)
                    .background(.quaternary, in: .rect(cornerRadius: 10))
                }
                .padding()
                .navigationTitle("Review Paste")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel", role: .cancel) { attach.cancelPaste() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Paste") { attach.confirmPaste() }
                            .disabled(!attach.canConfirmPaste)
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
    }

    private var title: String {
        Self.displayTitle(for: agent)
    }

    static func displayTitle(for agent: ConsoleAgent) -> String {
        AgentTerminalDisplayTitle.title(for: agent)
    }
}

/// The control an Attach Links popover belongs to. Only the control that
/// opened the list presents it, so a mode switch that briefly shows both
/// controls cannot present the list twice.
enum AttachLinksOrigin: Equatable {
    case composerChip
    case floatingButton

    func presents(_ presented: AttachLinksOrigin?) -> Bool {
        presented == self
    }

    /// The presented origin after this control's popover reports dismissal.
    func dismissing(_ presented: AttachLinksOrigin?) -> AttachLinksOrigin? {
        presented == self ? nil : presented
    }
}

struct AttachLinksPopover: ViewModifier {
    let origin: AttachLinksOrigin
    @Binding var presentedOrigin: AttachLinksOrigin?
    let links: [AttachLink]
    let open: (AttachLink) -> Void
    let copy: (AttachLink) -> Void
    /// Whether a link opens in the Port Preview: a page on the Host itself.
    var previews: (AttachLink) -> Bool = { _ in false }
    var files: [AttachFile] = []
    var uncheckedFiles = 0
    var filePreview: ((String) -> HostFilePreview)?
    var insertPath: ((String) -> Void)?

    func body(content: Content) -> some View {
        content.popover(
            isPresented: Binding(
                get: { origin.presents(presentedOrigin) },
                set: { if !$0 { presentedOrigin = origin.dismissing(presentedOrigin) } })
        ) {
            AttachLinksView(
                links: links, open: open, copy: copy, previews: previews,
                files: files, uncheckedFiles: uncheckedFiles, filePreview: filePreview, insertPath: insertPath)
                // Regular width keeps the popover; only compact size classes adapt.
                .presentationCompactAdaptation(.sheet)
        }
    }
}

private struct AttachLinksView: View {
    let links: [AttachLink]
    let open: (AttachLink) -> Void
    let copy: (AttachLink) -> Void
    let previews: (AttachLink) -> Bool
    let files: [AttachFile]
    let uncheckedFiles: Int
    let filePreview: ((String) -> HostFilePreview)?
    let insertPath: ((String) -> Void)?

    @State private var previewedFile: HostFilePreview?

    var body: some View {
        let now = Date.now
        NavigationStack {
            List {
                if !links.isEmpty {
                    Section("Attach Links") {
                        ForEach(links) { link in
                            linkRow(link)
                        }
                    }
                }
                if !files.isEmpty || uncheckedFiles > 0 {
                    Section {
                        ForEach(files) { file in
                            fileRow(file, now: now)
                        }
                    } header: {
                        Text("File Links")
                    } footer: {
                        if uncheckedFiles > 0 {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("Checking \(uncheckedFiles) more path…")
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("attach.links.checking")
                        }
                    }
                }
            }
            .navigationTitle("Links")
            .navigationBarTitleDisplayMode(.inline)
        }
        .frame(idealWidth: 460, idealHeight: 520)
        .fullScreenCover(item: $previewedFile) { preview in
            HostFilePreviewView(
                preview: preview,
                insertPath: insertPath.map { insert in
                    {
                        previewedFile = nil
                        insert(preview.path)
                    }
                }
            )
            .onDisappear { preview.discard() }
        }
    }

    private func fileRow(_ file: AttachFile, now: Date) -> some View {
        let path = file.path
        let name = RemoteHostPath.lastComponent(of: path)
        let folder = Self.folder(of: path, name: name)
        return Button {
            previewedFile = filePreview?(path)
        } label: {
            HStack(spacing: 12) {
                Group {
                    if file.isDirectory {
                        Image(systemName: "folder.fill")
                            .foregroundStyle(.tint)
                    } else {
                        Image(systemName: HostFileKind(name: name).symbol)
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.title3)
                .frame(width: 28)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: name)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let folder {
                        Text(verbatim: folder)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                }
                Spacer(minLength: 8)
                HostFileRecency(modified: file.modified, now: now)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityValue(path)
        .accessibilityHint(Text("Opens in a preview"))
        .accessibilityAction(named: "Copy Path") {
            UIPasteboard.general.string = path
        }
        .contextMenu {
            Button("Copy Path", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = path
            }
        }
    }

    private static func folder(of path: String, name: String) -> String? {
        guard path.hasSuffix(name) else { return nil }
        var folder = Substring(path.dropLast(name.count))
        while folder.count > 1, let last = folder.last, last == "/" || last == "\\" { folder.removeLast() }
        return folder.isEmpty || folder == "." ? nil : String(folder)
    }

    private func linkRow(_ link: AttachLink) -> some View {
        let opensPreview = previews(link)
        return Button {
            open(link)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "link")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(width: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: link.host)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(verbatim: link.target)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                if !opensPreview {
                    Image(systemName: "arrow.up.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(link.host)
        .accessibilityValue(link.target)
        .accessibilityHint(
            opensPreview ? Text("Opens in a preview") : Text("Opens in your default browser"))
        .accessibilityAction(named: "Copy Link") {
            copy(link)
        }
        .contextMenu {
            Button("Copy Link", systemImage: "doc.on.doc") {
                copy(link)
            }
        }
    }
}

private struct AgentTerminalKeyboardInsetModifier: ViewModifier {
    let height: CGFloat

    func body(content: Content) -> some View {
        content
            .padding(.bottom, height)
    }
}

private struct AgentSessionUsageFollower<Key: Equatable>: ViewModifier {
    let key: @MainActor () -> Key
    let follow: @MainActor () async -> Void

    func body(content: Content) -> some View {
        content.task(id: key()) {
            await follow()
        }
    }
}

private struct AgentDetailHeaderBarControlsHost: ViewModifier {
    let placement: AgentDetailHeaderControlPlacement
    let palette: TerminalThemePalette
    @Binding var isExpanded: Bool
    let actions: @MainActor () -> [AgentDetailHeaderAction]
    let agentActions: @MainActor () -> AgentComposerActions?
    let surfaceSwitch: AgentDetailSurfaceSwitch?
    let onBack: (() -> Void)?

    func body(content: Content) -> some View {
        content.detailHeaderBarControls(
            placement,
            palette: palette,
            isExpanded: $isExpanded,
            actions: actions(),
            agentActions: agentActions(),
            surfaceSwitch: surfaceSwitch,
            onBack: onBack)
    }
}

#if DEBUG
private struct AgentSwitcherAvailabilityObserver: ViewModifier {
    let console: ConsoleStore
    let onAgentsChanged: @MainActor () -> Void

    func body(content: Content) -> some View {
        content.onChange(of: console.agents) { _, _ in
            onAgentsChanged()
        }
    }
}
#endif
