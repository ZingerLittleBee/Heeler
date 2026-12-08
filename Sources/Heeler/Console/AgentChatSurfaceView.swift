import SwiftUI
import UIKit

/// Agent detail's Chat surface (ADR 0024): the Agent's conversation, read
/// from the transcript its own program writes, in place of the terminal.
/// It never types into the Agent's PTY; the terminal stays retained per
/// ADR 0017 while Chat shows. The geometry, top chrome and Composer copy the
/// terminal's, so the two swap in place, but in system colors rather than
/// the terminal theme.
struct AgentChatSurfaceView: View {
    let agent: ConsoleAgent
    let program: ChatProgram
    private let console: ConsoleStore
    private let terminal: TerminalSettings
    private let hosts: [Host]
    /// The Composer and staging the terminal shares, so a draft or an
    /// upload carries across a surface switch.
    private let session: AgentComposerSession
    private var composer: AgentComposerStore { session.composer }
    private let keyboardHandoff: TerminalKeyboardHandoff
    private let keyboardInset: TerminalKeyboardInset
    /// Router truth: the detail shows, with Chat as its surface.
    private let isOnStage: () -> Bool
    private let onSwitch: (ConsoleAgent.ID) -> Void
    private let onClosed: () -> Void
    private let openTerminal: () -> Void
    private let showChanges: (() -> Void)?
    /// Opens Files over this screen; nil hides the menu entry.
    private let showFiles: (() -> Void)?
    private let workspaceDrawer: WorkspaceTerminalDrawer?
    /// Swaps the detail back to the Agent terminal.
    private let selectSurface: (AgentDetailSurface) -> Void

    @State private var fallbackTimeline = ChatTimelineModel()
    private var activeTimeline: ChatTimelineModel { chat?.timeline ?? fallbackTimeline }
    @State private var skillsStore: SkillsPaneStore?
    @State private var closer: ClosePaneStore
    /// This view's token with the Chat store, which follows the
    /// conversation while any window shows it.
    @State private var viewerID = UUID()
    /// Waits, after a disappear, for the router to say Chat left.
    @State private var stageExit: Task<Void, Never>?
    @State private var floatingControls = ChatFloatingControlsState()
    @State private var entriesMemo = ChatTimelineEntriesMemo()
    /// The banners' height over the timeline's top edge.
    @State private var bannerHeight: CGFloat = 0
    @State private var pinnedPromptHeight: CGFloat = 0
    @State private var messageJumpRequest: ChatTimelineRowJumpRequest?
    /// Where the Composer and what sits on it begin, in the global space,
    /// and how far it is from there to the screen's bottom.
    @State private var bottomEdge = ChatTimelineBottomEdge()
    @State private var surfaceHeight: CGFloat = 0
    @State private var jumpRequest = 0
    @State private var previousMessageRequest = 0
    @State private var nextMessageRequest = 0
    @State private var topJumpRequest = 0
    @State private var isHoldingTopJump = false
    @State private var followRequest = 0
    @State private var collapseRequest = 0
    @State private var collapseControlHeight: CGFloat = 0
    @State private var artifactControlHeight: CGFloat = 0
    @State private var entryJumpRequest: ChatTimelineEntryJumpRequest?
    @State private var entryJumpSequence = 0
    /// Whether this Chat has offered the Workspace terminals drawer
    /// (`edgeHandleReserve`).
    @State private var hasOfferedWorkspaceDrawer = false
    @State private var composerKeyboardPresentation: AgentComposerKeyboardPresentation = .hidden
    /// Until the Composer has opened; see `condensesBackgroundWork`.
    @State private var isOpening = true
    /// Bumped to put the Composer's keyboard away before Files covers it.
    @State private var composerKeyboardDismissRequest = 0
    @State private var isConfirmingClose = false
    @State private var openCodeEditFlow: HarnessConfigEditFlow?
    @State private var extensionFlow: HeelersExtensionFlow?
    @State private var showsDroidHook = false
    @State private var ampInstall: AmpPluginInstallSheet.Request?
    @State private var closeRequest = AgentCloseRequest.closeAgent(losing: [])
    @State private var sharedModals = AgentSurfaceModalState()
    @State private var previewedFile: HostFilePreview?
    @State private var previewPace = HostFilePace()
    @State private var switchQuestion: SwitchQuestion?
    @State private var switchTask: Task<Void, Never>?
    @State private var switchTaskID: UUID?
    @State private var pendingSettingsWatcher: Task<Void, Never>?
    @State private var pendingSettingsWatcherID: UUID?
    private var switchingSetting: AgentSettingOverrides.Setting? {
        get { session.settingOverrides.switchingSetting }
        nonmutating set { session.settingOverrides.switchingSetting = newValue }
    }
    private var isSwitchingSetting: Bool {
        switchingSetting != nil || session.settingOverrides.isSwitchingConversation
    }
    @State private var welcomeModel: String?
    @State private var welcomeEffort: String?
    @State private var agyModels: [AgyModelCatalog.Choice] = []
    private var codexModelCatalog: CodexModelCatalog { chat?.codexModelCatalog ?? .fallback }
    @State private var permissionErrorMessage: String?
    @State private var isShowingTerminalOverview = false
    @State private var terminalOverviewCarriesKeyboard = false
    /// The Background Work strip's height over the staging bar; zero while
    /// it lists nothing.
    @State private var backgroundWorkHeight: CGFloat = 0
    @State private var isShowingBackgroundWork = false
    @State private var isShowingSwarm = false
    @State private var isShowingSteps = false
    @State private var isShowingArtifacts = false
    @State private var isChoosingConversation = false
    @State private var conversationSwitch: ChatSwitchRequest?
    /// The row the Background Work sheet opened from.
    @State private var backgroundWorkFocus: String?
    /// This view's own window, for hosts without a scene root.
    @State private var mountedWindow = WindowReference()
    @State private var windowControlsHeight: CGFloat = 0
    @State private var checkAgain: ChatCheckAgainHold?
    @State private var checkAgainTask: Task<Void, Never>?
    @State private var certProfileStore = SSHCertificateProfileStore.shared
    @State private var certRenewal = SSHCertificateRenewalController()
    /// Shared with the terminal: one reading preference across surfaces.
    @AppStorage("agent.back-header-expanded") private var isBackHeaderExpanded = false
    @AppStorage(ChatFoldSettings.defaultsKey) private var foldsFinishedTurns = true
    @AppStorage(ChatBackgroundWorkStyle.foldedDefaultsKey) private var foldsBackgroundWork = false
    @AppStorage(ChatStepsStyle.foldedDefaultsKey) private var foldsSteps = false
    @AppStorage(ChatTextSettings.sizeOffsetKey) private var textSizeOffset = ChatTextSettings.defaultSizeOffset
    @AppStorage(ChatTextSettings.fontKey) private var chatFont = ChatFontOption.system
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.themeAppearance) private var themeAppearance
    /// The terminal's theme for this appearance, which Chat wears too.
    @Environment(\.themeColors) private var themeColors
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.portPreviewOpener) private var portPreview
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.sceneWindow) private var sceneWindow
    @Environment(\.detailCrossfade) private var detailCrossfade
    @Environment(\.consoleHostFilter) private var hostFilter
    @Environment(\.revealDetailSidebar) private var revealDetailSidebar
    @Environment(\.showsDetailBackButton) private var showsBackButton
    @Environment(\.usesVerticalToolbar) private var usesVerticalToolbar
    @Environment(\.detailTopChromeInset) private var topChromeInset
    @Environment(\.detailBarRow) private var barRow
    @Environment(\.detailSurfaceEdges) private var surfaceEdges
    @Environment(WhatsNewStore.self) private var whatsNew: WhatsNewStore?

    init(
        agent: ConsoleAgent,
        program: ChatProgram,
        console: ConsoleStore,
        terminal: TerminalSettings,
        hosts: [Host],
        session: AgentComposerSession,
        keyboardHandoff: TerminalKeyboardHandoff,
        keyboardInset: TerminalKeyboardInset,
        isOnStage: @escaping () -> Bool,
        onSwitch: @escaping (ConsoleAgent.ID) -> Void,
        onClosed: @escaping () -> Void,
        openTerminal: @escaping () -> Void,
        showChanges: (() -> Void)?,
        showFiles: (() -> Void)? = nil,
        workspaceDrawer: WorkspaceTerminalDrawer?,
        selectSurface: @escaping (AgentDetailSurface) -> Void
    ) {
        self.agent = agent
        self.program = program
        self.console = console
        self.terminal = terminal
        self.hosts = hosts
        self.session = session
        self.keyboardHandoff = keyboardHandoff
        self.keyboardInset = keyboardInset
        self.isOnStage = isOnStage
        self.onSwitch = onSwitch
        self.onClosed = onClosed
        self.openTerminal = openTerminal
        self.showChanges = showChanges
        self.showFiles = showFiles
        self.workspaceDrawer = workspaceDrawer
        self.selectSurface = selectSurface
        // Chat lists only the skills its `/` menu sends, in the menu, the
        // Skills sheet and the tools keyboard alike.
        _skillsStore = State(
            initialValue: AgentTerminalView.makeSkillsStore(for: agent, console: console) {
                ChatCommandMenu.offers($0, for: program)
            })
        let paneID = agent.agent.paneID
        let hostID = agent.hostID
        let corePin = session.corePin
        _closer = State(
            initialValue: ClosePaneStore(paneTitle: AgentTerminalView.displayTitle(for: agent)) {
                [console] in
                try await console.closePane(paneID, on: hostID, keepingTo: corePin)
            })
    }

    private var hasLeftCore: Bool {
        console.hasLeftCore(session.corePin, on: agent.hostID)
    }

    private var chatDeparture: ChatAgentDeparture? {
        if hasLeftCore {
            return .leftCore(
                console.terminalEndedMessage(keepingTo: session.corePin, on: agent.hostID)
                    ?? TerminalStatusPresentation.coreGoneMessage)
        }
        return console.chatDeparture(of: agent.id)
    }

    private var chat: AgentChatStore? {
        guard !hasLeftCore else { return nil }
        return console.chatStore(for: agent, program: program)
    }

    var body: some View {
        let _ = PerfTrace.count("AgentChatSurfaceView.body")
        GeometryReader { proxy in
            presentedSurface
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
        }
        .confirmationDialog(
            switchQuestion?.title ?? "", isPresented: switchQuestionShown, titleVisibility: .visible,
            presenting: switchQuestion
        ) { question in
            Button(question.yes) { answerSwitch(true) }
            Button("No, go back", role: .cancel) { answerSwitch(false) }
        } message: { question in
            Text(verbatim: question.detail)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { surfaceHeight = $0 }
        // Keyboard avoidance is `TerminalKeyboardInset`'s, as on the
        // terminal, so swapping surfaces never changes the proposal.
        .ignoresSafeArea(.keyboard, edges: .bottom)
        // Registered so the Composer's ⌘↩ has a surface to belong to; ⌘E
        // has nothing to toggle here.
        .modifier(ConsoleTerminalCommandRegistration(
            agentID: agent.id,
            isFocused: false,
            isPresenting: sharedModals.isPresenting
                || isConfirmingClose
                || isShowingBackgroundWork
                || isShowingSwarm
                || isShowingSteps
                || isShowingArtifacts
                || switchQuestion != nil
                || openCodeEditFlow != nil
                || extensionFlow != nil
                || showsDroidHook
                || ampInstall != nil
                || isChoosingConversation
                || conversationSwitch != nil
                || previewedFile != nil
                || isShowingTerminalOverview
                || permissionErrorMessage != nil
                || certRenewal.pendingManualPaste != nil,
            isOnStage: { @MainActor in isOnStage() },
            toggleInputMode: nil,
            inputMode: .composer))
        .task { composer.open() }
        .sheet(item: $openCodeEditFlow) { flow in
            OpenCodePluginEditSheet(flow: flow)
        }
    }

    private var presentedSurface: some View {
        lifecycleSurface
        .modifier(AgentSurfaceSheetsModifier(
            modals: $sharedModals,
            agent: agent,
            console: console,
            terminal: terminal,
            hosts: hosts,
            session: session,
            skills: skills,
            onInsertSkill: { composer.insertIntoDraft($0.chatInsertionText) },
            onInsertSnippet: { composer.insertIntoDraft($0.body) },
            onSwitchAgent: { switchToAgent($0) },
            onDismissCloseFailure: { closer.dismissFailure() }))
        .sheet(isPresented: $isShowingBackgroundWork) {
            if let chat {
                ConsoleSheetContent(ConsoleSheetPresentation(horizontalSizeClass: horizontalSizeClass)) {
                    ChatBackgroundWorkSheet(
                        chat: chat, isHostConnected: isHostConnected, focus: backgroundWorkFocus,
                        sheetPresentation: $0)
                }
            }
        }
        .sheet(isPresented: $isShowingSwarm) {
            if let chat {
                ConsoleSheetContent(ConsoleSheetPresentation(horizontalSizeClass: horizontalSizeClass)) {
                    ChatSwarmSheet(
                        chat: chat, isHostConnected: isHostConnected, sheetPresentation: $0)
                }
            }
        }
        .sheet(isPresented: $isShowingSteps) {
            if let chat {
                ConsoleSheetContent(ConsoleSheetPresentation(horizontalSizeClass: horizontalSizeClass)) {
                    ChatStepsSheet(chat: chat, sheetPresentation: $0)
                }
            }
        }
        .sheet(isPresented: $isShowingArtifacts) {
            if let chat {
                ChatArtifactsListView(
                    chat: chat,
                    isHostConnected: isHostConnected,
                    offersFiles: showFiles != nil,
                    canInsertPath: showsChatInput && !console.isSavedChat(agent.id),
                    agentDirectory: agent.directory,
                    usesWindowsFiles: console.capabilities(for: agent.hostID).offersWindowsFiles,
                    hostID: agent.hostID,
                    openerTerminalID: agent.agent.terminalID,
                    hostFileCache: console.hostFileCache,
                    onOpenURL: { url in
                        if let portPreview, portPreview.accepts(url) {
                            composerKeyboardDismissRequest += 1
                            if portPreview.open(url) { return }
                        }
                        openURL(url)
                    },
                    onInsertPath: { path in
                        composer.insertIntoDraft(path)
                    },
                    onJumpToEntry: { entryID in
                        entryJumpSequence += 1
                        entryJumpRequest = ChatTimelineEntryJumpRequest(token: entryJumpSequence, entryID: entryID)
                    },
                    onLoadOlder: chat.canLoadOlder ? { chat.loadOlder() } : nil
                )
            }
        }
        .sheet(isPresented: $isChoosingConversation) {
            if let chat {
                ChatCandidatePickerView(chat: chat, corePin: session.corePin)
            }
        }
        .sheet(item: $conversationSwitch) { request in
            if let chat {
                ChatConversationSwitchSheet(
                    chat: chat, program: ResumableProgram(program), corePin: session.corePin, query: request.query,
                    blockReason: { switchRefusal },
                    holder: { switchHolder(of: $0) },
                    openAgent: { switchToAgent($0) },
                    perform: { await switchConversation($0) })
            }
        }
        .fullScreenCover(item: $previewedFile) { preview in
            filePreview(preview)
        }
        .workspaceTerminalOverview(
            isPresented: $isShowingTerminalOverview, drawer: workspaceDrawer,
            screenColors: terminal.themes.selection(for: themeAppearance).screenColors(for: themeAppearance),
            onPick: pickFromTerminalOverview)
        .alert("Couldn't Change Setting", isPresented: Binding(
            get: { permissionErrorMessage != nil },
            set: { if !$0 { permissionErrorMessage = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(permissionErrorMessage ?? "")
        }
        .sshCertificateRenewalSheets(controller: certRenewal)
    }

    private func filePreview(_ preview: HostFilePreview) -> some View {
        let insert: () -> Void = {
            let usesWindowsFiles = console.capabilities(for: agent.hostID).offersWindowsFiles
            let path = agent.directory.map {
                HostFilesBrowser.reference(
                    to: preview.path,
                    from: usesWindowsFiles ? RemoteFilePath.windowsForSFTP($0) : $0)
            } ?? preview.path
            composer.insertIntoDraft(path)
            previewedFile = nil
        }
        return HostFilePreviewView(
            preview: preview,
            insertPath: showFiles != nil && showsChatInput && !console.isSavedChat(agent.id) ? insert : nil
        )
            .onDisappear { preview.discard() }
    }

    /// Hides the Chat in place once the router says Chat left.
    private func watchStageExit() {
        stageExit?.cancel()
        stageExit = ChatStageExit.watch(isOnStage: isOnStage) { [chat, viewerID, composer] in
            isHoldingTopJump = false
            chat?.hide(viewerID)
            composer.voice.composerDidLeaveScreen()
            switchTask?.cancel()
            cancelPendingSettingsWatcher()
            session.settingOverrides.clearPendingModelAndEffort()
            composer.setCommandMode(false)
            answerSwitch(false)
            cancelCheckAgain()
            stageExit = nil
        }
    }

    private var lifecycleSurface: some View {
        chatSurface
        .wearsTheme(themeColors)
        .onAppear {
            isOpening = false
            closer.didReturnToScreen()
            stageExit?.cancel()
            stageExit = nil
            if isOnStage() {
                prepareComposerKeyboardPresentation(composerKeyboardPresentation)
                chat?.show(viewerID)
                if session.settingOverrides.hasPendingModelOrEffort {
                    schedulePendingSettingsFlush()
                }
            }
            // The dissolve waits for the list's first positioned layout;
            // anything else is in place as it appears.
            if presentation != .timeline { detailCrossfade?.contentDidAppear() }
        }
        .onDisappear {
            closer.didLeaveScreen(
                reportingTo: console.outcomeReporter(
                    on: agent.hostID, title: String(localized: "Couldn't Close Agent")))
            // SwiftUI also hands out disappears nobody caused; the router
            // says whether Chat really left.
            watchStageExit()
        }
        .onChange(of: timelineFeed, initial: true) { _, feed in
            let span = PerfTrace.begin("chat.surface.feed")
            defer { PerfTrace.end(span) }
            let transcript = chat?.conversation.transcript
            let resolved = entriesMemo.resolve(
                generation: feed.generation,
                revision: feed.revision,
                history: feed.history,
                outputs: feed.outputs,
                shellCommands: feed.shellCommands,
                rawEntries: transcript?.entries ?? [],
                rawTurns: transcript?.turns ?? [])
            activeTimeline.updateIfNeeded(
                conversation: feed.generation,
                input: ChatTimelineInput(
                    entries: resolved.entries,
                    pending: feed.pending,
                    older: feed.older,
                    entriesRevision: resolved.entriesRevision),
                turns: resolved.turns, precedingTurnEnd: transcript?.precedingTurnEnd, signals: feed.signals,
                isReady: feed.isReady)
        }
        .onChange(of: sentMessages, initial: true) { previous, messages in
            chat?.updateSends(messages)
            // A new message shows at the end, so the list follows it there.
            let earlier = Set(previous.map(\.id))
            if messages.contains(where: { !earlier.contains($0.id) }) { followRequest += 1 }
        }
        .modifier(ComposerDraftWatch(chat: chat, composer: composer, skills: skills))
        .onChange(of: chat.map(ObjectIdentifier.init)) {
            ChatStageEntry.chatDidChange(to: chat, viewer: viewerID, isOnStage: isOnStage())
            // A wait after a disappear holds the Chat it began with, so it
            // would hide only the ended one and leave this one reading.
            if stageExit != nil { watchStageExit() }
        }
        // The writer's lock can become readable after Chat has loaded the
        // session. Bind when its displayed draft owner becomes available.
        .onChange(of: chat?.composerSessionID, initial: true) { _, session in
            if program.pinsComposerToSession || chat?.tracksConversationDraft == true {
                composer.bindChatDraft(to: session, program: program)
            }
        }
        .onChange(of: chat?.conversationGeneration, initial: true) { previous, generation in
            guard generation != nil else { return }
            welcomeModel = nil
            welcomeEffort = nil
            if previous != generation {
                cancelPendingSettingsWatcher()
                session.settingOverrides.clearPendingModelAndEffort()
            }
        }
        .modifier(ComposerFollowWatch(chat: chat, composer: composer))
        .modifier(SideNoteNoticeWatch(chat: chat, composer: composer))
        .onChange(of: chat?.sendStatuses, initial: true) { _, statuses in
            guard let statuses else { return }
            composer.settleUnknownOutcomes(recorded: Set(statuses.filter { $0.value == .recorded }.keys))
        }
        .onChange(of: conversationSwitch != nil) { _, isSwitching in
            if isSwitching { whatsNew?.chatResumeTipDidFinish() }
        }
        .onChange(of: showsBlockedCard) { _, isReplaced in
            if isReplaced {
                composer.voice.cancel()
                composer.setCommandMode(false)
            }
            guard isReplaced, composerKeyboardPresentation == .tools else { return }
            prepareComposerKeyboardPresentation(.hidden)
            composerKeyboardPresentation = .hidden
        }
        .onChange(of: supportsCommandMode) { _, supported in
            if !supported, composer.isCommandMode {
                composer.setCommandMode(false)
            }
        }
        .onChange(of: skillNames, initial: true) { _, names in
            chat?.skillsDidLoad(names)
        }
        .onChange(of: isHostConnected, initial: true) { _, isConnected in
            if isConnected {
                previewPace.reset()
            } else {
                cancelPendingSettingsWatcher()
                session.settingOverrides.clearPendingModelAndEffort()
            }
            chat?.hostConnectionChanged(isConnected)
        }
        // The transcript records the mode as snapshots, and not every change
        // (plan approval moves to auto unrecorded); the footer shows it live.
        .task(id: "\(agent.agent.status)-\(chat?.agent.status.rawValue ?? "")-\(chat?.conversationGeneration ?? 0)-\(console.hostConnectionGenerations[agent.hostID] ?? 0)-\(console.isHostReadyForInput(agent.hostID))") {
            await readSessionSettingsFromScreen()
        }
        .task(id: "\(program)-\(console.hostConnectionGenerations[agent.hostID] ?? 0)-\(console.isHostReadyForInput(agent.hostID))") {
            await loadAgyModels()
        }
    }

    // MARK: Layout

    private var themePalette: TerminalThemePalette {
        terminal.themes.selection(for: themeAppearance).palette(for: themeAppearance)
    }

    private var chromeColorScheme: ColorScheme {
        themeColors.colorScheme ?? themeAppearance
    }

    private var isCheckedAntigravity: Bool {
        program == .agy && console.capabilities(for: agent.hostID).checksAntigravityChat
    }

    private var headerStatus: AgentDetailHeaderStatus? {
        if let title = console.connectionRecoveryTitle(for: agent.hostID) {
            return AgentDetailHeaderStatus(title: title)
        }
        for line in statusLines {
            guard let status = line.titleStatus else { continue }
            var header = AgentDetailHeaderStatus(
                title: status.title, systemImage: status.systemImage, detail: status.detail.map { .text($0) })
            switch line {
            case .readFailure:
                header.recovery = .init(explanation: line.text, actionTitle: String(localized: "Retry"))
            case .readTimedOut:
                header.detail = .retryCountdown(nextAttempt: chat?.timeoutRetry?.nextAttempt)
                header.recovery = .init(explanation: line.text, actionTitle: String(localized: "Retry Now"))
            case .notConnected, .unavailable, .launch, .departure:
                break
            }
            return header
        }
        return nil
    }

    private var showsChatInput: Bool {
        !console.capabilities(for: agent.hostID).readOnlyChatPrograms.contains(program)
    }

    private var supportsCommandMode: Bool {
        switch program {
        case .agy, .claude, .codex, .pi, .omp, .grok, .opencode:
            !console.isSavedChat(agent.id) && showsChatInput
        case .amp, .droid, .devin:
            false
        }
    }

    private var chatSurface: some View {
        conversation
        .overlay(alignment: .bottom) { floatingTimelineControls }
        .overlay(alignment: .bottom) {
            if let whatsNew, offersConversationSwitch, showsChatInput, presentation == .timeline,
                !showsBlockedCard
            {
                WhatsNewChatResumeTip(
                    store: whatsNew, keyboardInset: keyboardInset,
                    isInputFocused: composerKeyboardPresentation == .system)
                    .padding(.trailing, edgeHandleReserve)
            }
        }
        .overlay {
            if let workspaceDrawer, !isBackHeaderExpanded {
                workspaceDrawer.opening(openTerminalOverview).palette(themePalette)
            }
        }
        // Above the staging bar, which stays next to the Composer it feeds.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            backgroundWorkStrip
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            ComposerStagingStatusBar(staging: session.staging)
                .frame(maxWidth: ChatTimelineMetrics.maximumContentWidth)
                .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            // On the chrome alone: the list keeps its frame and follows through
            // its bottom inset, as resizing it each frame is slow and leaves it
            // out of step with the edge it measures against. The tools dock is
            // not a keyboard that moves.
            //
            // Keyed on the Composer's own inputs, with Host telemetry and the
            // Agent switcher isolated to their own child slots so 1-second
            // transcript polls, scroll-state changes, and other Agents' status
            // updates never rebuild `AgentComposerView` or re-measure the draft.
            if showsChatInput {
                KeyedContent(key: composerChromeKey) { composerChrome }
                    .equatable()
                    // Its own background, so the fade rides every change of the
                    // Composer's place and height with it: the keyboard, the
                    // input's fold, the strip of work folding over it.
                    .background {
                        ChatBottomFade(color: themeColors.background)
                            .ignoresSafeArea(.container, edges: .horizontal)
                    }
                    .keyboardLiftPadding(
                        keyboardInset, restingInset: composerKeyboardLayout.contentInset,
                        isEnabled: composerKeyboardPresentation != .tools)
            }
        }
        // The Composer's fold and the condensed background work change the
        // chrome's height with the keyboard. Out here, so the conversation
        // above them eases along instead of jumping to the final layout.
        .animation(
            reduceMotion ? nil : .spring(response: 0.266, dampingFraction: 1),
            value: condensesBackgroundWork)
        // Folding the background work by hand gives the conversation the
        // same room, the same way.
        .animation(
            reduceMotion ? nil : .spring(response: 0.266, dampingFraction: 1),
            value: foldsBackgroundWork)
        .animation(
            reduceMotion ? nil : .spring(response: 0.266, dampingFraction: 1),
            value: foldsSteps)
        // In place at the system keyboard's last height, as on the terminal,
        // and shown only while the Composer has switched to it.
        .overlay(alignment: .bottom) {
            if showsChatInput, composerKeyboardPresentation != .hidden {
                let isToolsShown = composerKeyboardPresentation == .tools
                AgentChatToolsKeyboard(
                    insertText: { composer.insertIntoDraft($0) },
                    skills: skills.map { store in
                        TerminalSkillsContext(store: store) { sharedModals.viewingSkill = $0 }
                    },
                    snippets: terminal.snippets,
                    manageSnippets: { sharedModals.isManagingSnippets = true },
                    agentKeys: isCheckedAntigravity ? nil : session.agentKeys,
                    height: composerKeyboardLayout.availableToolsHeight)
                .opacity(isToolsShown ? 1 : 0)
                .disabled(!isToolsShown)
                .allowsHitTesting(isToolsShown)
                .accessibilityElement(children: isToolsShown ? .contain : .ignore)
                .accessibilityHidden(!isToolsShown)
            }
        }
        .padding(.top, topInset)
        .overlay(alignment: .top) {
            KeyedContent(key: headerChromeKey) {
                AgentDetailHeader(
                    palette: themePalette,
                    isExpanded: $isBackHeaderExpanded,
                    onBack: showsBackButton && !usesVerticalToolbar ? { dismiss() } : nil,
                    actions: backHeaderActions,
                    agentActions: composerActions,
                    surfaceSwitch: terminalSurfaceSwitch,
                    title: AgentDetailHeaderTitle(agent, sessionID: chatSessionID),
                    status: headerStatus,
                    recoverStatus: { chat?.retry() },
                    sessionSettings: sessionSettings,
                    sessionControls: sessionControls,
                    controlPlacement: headerControlPlacement)
            }
            .equatable()
            .padding(.horizontal, 12)
            .padding(.top, backHeaderTop)
            .onChange(of: isBackHeaderExpanded) { _, expanded in
                if expanded, (sessionSettings?.model ?? "").isEmpty {
                    Task { await readSessionSettingsFromScreen() }
                }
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
        .background {
            themeColors.background
                .ignoresSafeArea(.all, edges: surfaceEdges)
        }
        .ignoresSafeArea(.container, edges: .top)
        .interactivePopGestureEnabled(showsBackButton)
        .detailHeaderNavigationBar(headerControlPlacement)
        .detailHeaderBarControls(
            headerControlPlacement,
            palette: themePalette,
            isExpanded: $isBackHeaderExpanded,
            actions: backHeaderActions,
            agentActions: composerActions,
            surfaceSwitch: terminalSurfaceSwitch,
            onBack: showsBackButton && usesVerticalToolbar ? { dismiss() } : nil)
        .prioritizesVerticalDetailToolbar()
    }

    /// Over the list's bottom edge, which keeps the floating controls' bottom
    /// band clear of rows while either shows at the end.
    private var floatingTimelineControls: some View {
        ChatFloatingTimelineControlsOverlay(
            controls: floatingControls,
            timeline: activeTimeline,
            chat: chat,
            showsTimeline: presentation == .timeline,
            isHoldingTopJump: isHoldingTopJump,
            onCollapseHeightChange: { collapseControlHeight = $0 },
            onArtifactHeightChange: { height in
                if artifactControlHeight != height { artifactControlHeight = height }
            },
            collapse: { collapseRequest += 1 },
            openArtifacts: {
                composerKeyboardDismissRequest += 1
                isShowingArtifacts = true
            },
            jumpPrevious: { previousMessageRequest += 1 },
            jumpTop: { topJumpRequest += 1 },
            jumpTopHoldingChanged: { isHoldingTopJump = $0 },
            jumpNext: { nextMessageRequest += 1 },
            jumpLatest: { jumpRequest += 1 })
        .onChange(of: workspaceDrawer != nil, initial: true) { _, offers in
            if offers, !hasOfferedWorkspaceDrawer { hasOfferedWorkspaceDrawer = true }
        }
    }

    /// How much further than their own margin Chat's rows keep from the
    /// trailing edge, for the Workspace terminals handle resting there. Kept
    /// while the back header is out and the handle hides, so folding the
    /// header does not re-measure every row, and once offered, through a
    /// reconnect that empties the Workspace's Terminals for a moment, so the
    /// rows do not re-wrap twice.
    private var edgeHandleReserve: CGFloat {
        guard workspaceDrawer != nil || hasOfferedWorkspaceDrawer else { return 0 }
        return max(0, WorkspaceTerminalDrawer.contentClearance - ChatTimelineMetrics.horizontalPadding)
    }

    /// The timeline runs edge to edge: under the status bar, the back
    /// header and the banners over its top, and under the Composer and the
    /// home indicator below. At rest its rows sit between them.
    private var conversation: some View {
        ZStack(alignment: .top) {
            ChatTimelineView(
                state: activeTimeline.state,
                timelineModel: activeTimeline,
                jumpRequest: jumpRequest,
                previousMessageRequest: previousMessageRequest,
                nextMessageRequest: nextMessageRequest,
                topJumpRequest: topJumpRequest,
                isHoldingTopJump: isHoldingTopJump,
                followRequest: followRequest,
                collapseRequest: collapseRequest,
                topObstruction: topInset + headerObstruction + bannerHeight,
                bottomEdge: bottomEdge,
                collapseControlClearance: collapseControlHeight,
                jumpControlClearance: AgentDetailHeader.controlSize,
                artifactControlClearance: artifactControlHeight,
                entryJumpRequest: entryJumpRequest,
                messageJumpRequest: messageJumpRequest,
                pinnedPromptHeight: pinnedPromptHeight,
                trailingReserve: edgeHandleReserve,
                textSize: ChatTextSettings.size(system: dynamicTypeSize, offset: textSizeOffset),
                font: chatFont,
                hidesFromAccessibility: presentation != .timeline,
                actions: timelineActions)
            .padding(.top, -topInset)
            .ignoresSafeArea(.container, edges: .bottom)
            // Check Again's answer may fill the timeline under the held
            // placeholder; it shows when the hold eases to the answer.
            .modifier(HiddenConversation(isHidden: hidesConversation || checkAgain != nil))
            if presentation != .timeline {
                GeometryReader { proxy in
                    ScrollView {
                        placeholder
                            .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }
                // The scroll view reaches under the Composer, whose glass
                // shows what passes beneath: a placeholder taller than the
                // room the keyboard leaves ran under it. It still passes
                // under the header and banners above.
                .mask(alignment: .bottom) {
                    Rectangle().padding(.top, -(topInset + headerObstruction + bannerHeight))
                }
                .padding(.top, headerObstruction + bannerHeight)
            }
            ChatScrollEdgeEffect(
                controls: floatingControls,
                showsTimeline: presentation == .timeline,
                height: topInset + headerObstruction,
                solid: topInset,
                bandTop: topInset + headerObstruction + bannerHeight)
                .padding(.top, -topInset)
            VStack(spacing: 0) {
                banners
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bannerHeight = $0 }
                ChatPinnedPromptOverlay(
                    controls: floatingControls,
                    showsTimeline: presentation == .timeline,
                    trailingReserve: edgeHandleReserve,
                    textSize: ChatTextSettings.size(system: dynamicTypeSize, offset: textSizeOffset),
                    font: chatFont,
                    jump: { id in
                        messageJumpRequest = ChatTimelineRowJumpRequest(
                            token: (messageJumpRequest?.token ?? 0) + 1, rowID: id)
                    })
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { pinnedPromptHeight = $0 }
            }
            .padding(.top, headerObstruction)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { edge in
            bottomEdge.update(
                edge: edge, keyboardLift: keyboardLift,
                keyboardIsFalling: keyboardInset.keyboardRideTarget == 0)
        }
    }

    /// Whether the reason Chat shows takes the place of rows it keeps, such
    /// as OpenCode on its home screen: the placeholder over them has no
    /// background of its own.
    private var hidesConversation: Bool {
        if case .unavailable(let reason) = presentation { return reason.hidesConversation }
        return false
    }

    /// Hides the timeline and keeps touches off it, without rebuilding it,
    /// so the conversation comes back where it was.
    private struct HiddenConversation: ViewModifier {
        let isHidden: Bool

        func body(content: Content) -> some View {
            content
                .opacity(isHidden ? 0 : 1)
                .allowsHitTesting(!isHidden)
        }
    }

    /// The back header's band over the conversation's top edge. Level with
    /// the bar, the header can sit wholly above that edge.
    private var headerObstruction: CGFloat {
        max(0, backHeaderTop + AgentDetailHeader.controlSize + 4 - topInset)
    }

    @ViewBuilder
    private var placeholder: some View {
        if chat?.isReadingSavedCopy == true, presentation != .timeline {
            ProgressView()
        } else {
            presentationPlaceholder
        }
    }

    private var actionableCertificateIssueForAgent: ActionableSSHCertificateIssue? {
        guard !isHostConnected else { return nil }
        return certProfileStore.actionableIssue(forProfileID: console.certificateProfileID(for: agent.hostID))
    }

    private var showsFullScreenCertificateUnavailable: Bool {
        guard actionableCertificateIssueForAgent != nil else { return false }
        switch presentation {
        case .awaitingHost, .disconnected, .empty:
            return true
        case .unavailable(let reason) where reason.isAwaitingFirstMessage:
            return true
        default:
            return false
        }
    }

    private func chatCertificateUnavailableView(_ certIssue: ActionableSSHCertificateIssue) -> some View {
        SSHCertificateUnavailableView(
            issue: certIssue,
            controller: certRenewal,
            hostName: agent.hostName,
            sourceID: "chat.placeholder.\(agent.hostID.uuidString)",
            accessibilityID: "chat.renewCertificate",
            secondaryActions: {
                Button(action: { showAgentTerminal() }) {
                    Text(AgentDetailSurface.terminal.showTitle)
                }
                .buttonStyle(UnavailableCapsuleStyle(prominence: .secondary))
            })
    }

    @ViewBuilder
    private var presentationPlaceholder: some View {
        switch presentation {
        case .timeline:
            EmptyView()
        case .readFailed:
            if let failure = chat?.conversation.readFailure, !failure.isLinkFailure {
                ChatReadFailedView(
                    explanation: failure.presentation.message, isChecking: checkAgain != nil,
                    retry: { startCheckAgain() },
                    showAgentTerminal: { showAgentTerminal() })
            } else {
                ChatLocatingView()
            }
        case .departed(let departure):
            ContentUnavailableView {
                Label(departure.title, systemImage: departure.systemImage)
            } description: {
                Text(departure.explanation)
            } actions: {
                Button(action: { showAgentTerminal() }) {
                    Text(AgentDetailSurface.terminal.showTitle)
                }
                .buttonStyle(UnavailableCapsuleStyle(prominence: .secondary))
            }
            .accessibilityIdentifier("chat.departed")
        case .locating:
            ChatLocatingView()
        case .readTimedOut:
            ChatReadTimeoutView(
                timeoutRetry: chat?.timeoutRetry, isChecking: checkAgain != nil,
                retryNow: { startCheckAgain() },
                showAgentTerminal: { showAgentTerminal() })
        case .awaitingHost:
            if let certIssue = actionableCertificateIssueForAgent {
                chatCertificateUnavailableView(certIssue)
                    .accessibilityIdentifier("chat.awaitingHost")
            } else {
                ContentUnavailableView {
                    Label("Nothing Saved Yet", systemImage: "tray")
                } description: {
                    Text("Chat shows this conversation once its Host connects. This device hasn't saved any of it.")
                } actions: {
                    Button(action: { showAgentTerminal() }) {
                        Text(AgentDetailSurface.terminal.showTitle)
                    }
                    .buttonStyle(UnavailableCapsuleStyle(prominence: .secondary))
                }
                .accessibilityIdentifier("chat.awaitingHost")
            }
        case .empty:
            if let certIssue = actionableCertificateIssueForAgent {
                chatCertificateUnavailableView(certIssue)
                    .accessibilityIdentifier("chat.empty")
            } else {
                ChatEmptyConversationView()
            }
        case .unavailable(let reason) where reason.isAwaitingFirstMessage:
            if let certIssue = actionableCertificateIssueForAgent {
                chatCertificateUnavailableView(certIssue)
            } else {
                // A new conversation: the Composer starts it.
                ChatEmptyConversationView(description: reason.explanation)
            }
        case .unavailable(let reason):
            ChatUnavailableView(
                reason: reason, launchNotice: chat?.launchNotice, isChecking: checkAgain != nil,
                retry: { startCheckAgain() },
                showAgentTerminal: { showAgentTerminal() },
                chooseConversation: offersCandidates ? { isChoosingConversation = true } : nil,
                reviewEdit: openCodeEditAction,
                addExtension: { extensionFlow = console.heelersExtensionFlow(for: agent.id, keepingTo: session.corePin) },
                installDroidHook: console.capabilities(for: agent.hostID).offersDroidChatHook ? { showsDroidHook = true } : nil,
                installAmp: {
                    if let place = chat?.ampConnection?.location {
                        ampInstall = .init(place: place, updating: reason == .amp(.update))
                    }
                },
                droidStartupStep: chat?.blocked.droidStartupStep)
            .sheet(item: $extensionFlow) { flow in
                HeelersExtensionSheet(flow: flow)
            }
            .sheet(isPresented: $showsDroidHook) {
                DroidHookSheet(host: agent.hostName) { action in
                    try await console.configureDroidChatHook(action, on: agent.hostID, keepingTo: session.corePin)
                }
            }
            .sheet(item: $ampInstall) { request in
                if let connection = chat?.ampConnection {
                    AmpPluginInstallSheet(host: agent.hostName, account: hosts.first { $0.id == agent.hostID }?.username,
                                          place: request.place, updating: request.updating, connection: connection,
                                          installed: { chat?.retry() })
                }
            }
        case .disconnected:
            if let certIssue = actionableCertificateIssueForAgent {
                chatCertificateUnavailableView(certIssue)
                    .accessibilityIdentifier("chat.disconnected")
            } else {
                ContentUnavailableView {
                    Label("Not Connected", systemImage: "wifi.slash")
                } description: {
                    Text("Chat shows the conversation once this Agent's Host connects.")
                } actions: {
                    Button(action: { showAgentTerminal() }) {
                        Text(AgentDetailSurface.terminal.showTitle)
                    }
                    .buttonStyle(UnavailableCapsuleStyle(prominence: .secondary))
                }
                .accessibilityIdentifier("chat.disconnected")
            }
        }
    }

    private var openCodeEditAction: (() -> Void)? {
        guard !console.capabilities(for: agent.hostID).readOnlyChatPrograms.contains(.opencode) else { return nil }
        return { reviewOpenCodeEdit() }
    }

    private func reviewOpenCodeEdit() {
        openCodeEditFlow = console.openCodePluginEditFlow(for: agent.id, keepingTo: session.corePin)
    }

    /// Listing keeps to this detail's core, as everything it does on an address does.
    private var offersCandidates: Bool {
        (chat?.offersCandidates ?? false) && !console.hasLeftCore(session.corePin, on: agent.hostID)
    }

    private var explainsDroidStartup: Bool {
        switch presentation {
        case .unavailable(.droidSessionUnconfirmed): true
        case .unavailable(.cannotTellSession(.droid)): chat?.blocked.droidStartupStep != nil
        default: false
        }
    }

    /// Always present, so its measured height drops to zero with the last
    /// banner.
    private var banners: some View {
        let banners = bannerContent
        return VStack(spacing: 6) {
            if let chat, let revision = chat.blocked.droidRevision, revision.session == chat.composerSessionID {
                @Bindable var draft = revision
                VStack(alignment: .leading) {
                    TextField(program == .devin ? String(localized: "Plan feedback") : String(localized: "Spec feedback"), text: $draft.text, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                    if let notice = revision.notice { Text(verbatim: notice).font(.caption) }
                    Button("Send Feedback") {
                        Task {
                            if await composer.sendDroidRevision(revision, policy: sendPolicy, readScreen: readAgentScreen),
                               chat.blocked.droidRevision === revision { chat.blocked.droidRevision = nil }
                        }
                    }
                    .disabled(revision.text.isEmpty || revision.isSending || revision.outcomeUnknown)
                }
                .padding(.horizontal, 12)
            }
            if let reason = chat?.blocked.droidStartupGuidance, chat?.droidSessionID == nil, !explainsDroidStartup {
                Button(action: openTerminal) {
                    Label {
                        Text(verbatim: agent.hostName + " · " + agent.agent.paneID + "\n" + reason)
                            .font(.caption).multilineTextAlignment(.leading)
                    } icon: { Image(systemName: "terminal") }
                }
                .padding(.horizontal, 12)
            }
            ForEach(banners) { @Sendable banner in
                MainActorContent {
                    ChatBanner(
                        systemImage: banner.systemImage, text: banner.text,
                        showsProgress: banner.showsProgress, actionTitle: banner.actionTitle,
                        action: banner.action, secondaryActionTitle: banner.secondaryActionTitle,
                        secondaryAction: banner.secondaryAction, dismiss: banner.dismiss)
                }
            }
        }
        .chatContentColumn()
        .padding(.top, banners.isEmpty ? 0 : 6)
        .padding(.bottom, banners.isEmpty ? 0 : 2)
    }

    /// Main-actor isolated, and so Sendable for `banners`' `@Sendable`
    /// rows, like `AgentDetailHeaderAction` (#471).
    @MainActor
    private struct Banner: Identifiable {
        let id: String
        let systemImage: String
        let text: String
        var showsProgress = false
        var actionTitle: String?
        var action: (() -> Void)?
        var secondaryActionTitle: String?
        var secondaryAction: (() -> Void)?
        var dismiss: (() -> Void)?
    }

    private func certificateRenewalBanner(for issue: ActionableSSHCertificateIssue, id: String) -> Banner {
        let sourceID = "chat.banner.\(agent.hostID.uuidString)"
        let isBusy = certRenewal.isRenewing && certRenewal.renewingSourceID == sourceID
        return Banner(
            id: id,
            systemImage: "key.fill",
            text: certRenewal.errorMessage ?? issue.headline,
            showsProgress: isBusy,
            actionTitle: issue.buttonTitle(isBusy: isBusy),
            action: { certRenewal.startRenewal(for: issue.profile, sourceID: sourceID) })
    }

    private var statusLines: [ChatBannerLine] {
        ChatBannerLine.lines(
            hostStatus: console.hostStatuses[agent.hostID], conversation: chat?.conversation,
            hasPendingEchoes: !pendingEchoes.isEmpty || !(chat?.shellCommands.isEmpty ?? true),
            launchNotice: chat?.visibleLaunchNotice,
            departure: chatDeparture
        )
    }

    private var bannerContent: [Banner] {
        let certIssue = actionableCertificateIssueForAgent
        let suppressesNotConnectedBanner = showsFullScreenCertificateUnavailable
        var emittedCertificateBanner = false
        var banners: [Banner] = statusLines.compactMap { line in
            var banner = Banner(
                id: line.id, systemImage: line.systemImage, text: line.text, showsProgress: line.showsProgress)
            switch line {
            case .notConnected:
                guard let certIssue, !suppressesNotConnectedBanner else { return nil }
                emittedCertificateBanner = true
                return certificateRenewalBanner(for: certIssue, id: line.id)
            case .readFailure, .readTimedOut:
                return nil
            case .unavailable(let reason, _):
                if offersCandidates {
                    banner.actionTitle = ChatCandidatePickerView.title
                    banner.action = { isChoosingConversation = true }
                } else if !reason.isWaiting {
                    banner.actionTitle = AgentDetailSurface.terminal.showTitle
                    banner.action = { showAgentTerminal() }
                }
                if reason.offersOpenCodePluginEdit, let openCodeEditAction {
                    banner.secondaryActionTitle = OpenCodePluginEdit.offerTitle
                    banner.secondaryAction = openCodeEditAction
                }
            case .departure:
                banner.actionTitle = AgentDetailSurface.terminal.showTitle
                banner.action = { showAgentTerminal() }
            // The terminal shows nothing wrong, so the guide says what
            // is happening and how to fix it.
            case .launch(let notice):
                if let guide = notice.guideURL {
                    banner.actionTitle = String(localized: "Read More")
                    banner.action = { openURL(guide) }
                }
                banner.dismiss = {
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.24)) {
                        chat?.dismissLaunchNotice()
                    }
                }
            }
            return banner
        }
        // Saved Chats stay on `.timeline` even while the Host is `.connecting` or `.reconnecting`,
        // where `ChatBannerLine.lines` emits no `.notConnected` line.
        if let certIssue, !emittedCertificateBanner, !suppressesNotConnectedBanner, presentation == .timeline {
            banners.insert(certificateRenewalBanner(for: certIssue, id: "cert-offline"), at: 0)
        }
        if chat?.ampConnection?.isReadOnly == true, chat?.displayedAmpBinding != nil {
            banners.append(Banner(id: "rex-amp-read-only", systemImage: "eye", text: AmpChatProblem.readOnly.explanation,
                actionTitle: AgentDetailSurface.terminal.showTitle, action: { showAgentTerminal() }))
        }
        if let chat, let left = chat.leftConversation, let banner = switchBanner(left, chat: chat) {
            banners.append(banner)
        }
        return banners
    }

    private func switchBanner(_ left: ChatLeftConversation, chat: AgentChatStore) -> Banner? {
        let current = chat.currentConversationID
        let arrived = current?.caseInsensitiveCompare(left.targetID) == .orderedSame
        let leaving = current == nil || current?.caseInsensitiveCompare(left.left.sessionID ?? "") == .orderedSame
        guard arrived || leaving else { return nil }
        if !arrived, left.isUnconfirmed {
            return Banner(
                id: "conversation-switch", systemImage: "exclamationmark.bubble",
                text: String(localized: "Chat couldn't confirm the switch. Check the terminal."),
                actionTitle: AgentDetailSurface.terminal.showTitle, action: { showAgentTerminal() },
                dismiss: { chat.dismissLeftConversation() })
        }
        let text: String
        if arrived {
            text = left.left.title.map { String(localized: "Left “\($0)”") }
                ?? String(localized: "Left the previous conversation")
        } else {
            text = left.targetTitle.map { String(localized: "Switching to “\($0)”…") }
                ?? String(localized: "Switching conversations…")
        }
        return Banner(
            id: "conversation-switch", systemImage: "arrow.left.arrow.right", text: text, showsProgress: !arrived,
            dismiss: { chat.dismissLeftConversation() })
    }

    // MARK: Conversation

    /// What Chat shows: Check Again holds what it showed while it looks.
    private var presentation: ChatSurfacePresentation {
        checkAgain?.presentation ?? livePresentation
    }

    private var livePresentation: ChatSurfacePresentation {
        ChatSurfacePresentation(
            conversation: chat?.conversation,
            hasPendingEchoes: !pendingEchoes.isEmpty || !(chat?.shellCommands.isEmpty ?? true),
            isHostConnected: isHostConnected, checkingLaunch: chat?.isCheckingLaunch ?? false,
            departure: chatDeparture)
    }

    private func startCheckAgain() {
        guard let chat, checkAgain == nil else { return }
        if isOnStage() { chat.show(viewerID) }
        let hold = ChatCheckAgainHold(presentation: presentation)
        withAnimation(ChatCheckAgainHold.animation) {
            checkAgain = hold
        }
        chat.retry()
        // Run outside `.task(id:)`: SwiftUI can send a spurious `onDisappear`
        // on iPhone without a matching `onAppear`, after which `.task` and
        // `.onChange` stop running while Chat stays on stage.
        checkAgainTask?.cancel()
        checkAgainTask = Task { @MainActor in
            await ChatCheckAgainHold.wait { !chat.isRetrying }
            guard !Task.isCancelled, checkAgain?.id == hold.id else { return }
            withAnimation(ChatCheckAgainHold.animation) { checkAgain = nil }
            checkAgainTask = nil
        }
    }

    private func cancelCheckAgain() {
        checkAgainTask?.cancel()
        checkAgainTask = nil
        checkAgain = nil
    }

    /// Check Again's look: what Chat showed when it was tapped, held with
    /// the button busy until the store has looked again and the look has
    /// shown for `minimum`, so a quick answer doesn't cut it short. At
    /// `limit` the hold ends whatever the store is doing.
    struct ChatCheckAgainHold {
        static let minimum: Duration = .milliseconds(800)
        static let limit: Duration = .seconds(8)
        /// Both into the look and out of it to the answer.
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

    /// What the timeline is rebuilt from; anything else it shows comes
    /// with these.
    private struct TimelineFeed: Equatable {
        var generation: Int
        var revision: Int
        var older: ChatOlderHistory
        var pending: [ChatPendingEcho]
        /// Blocked card answers the entries can't show by themselves.
        var history: BlockedHistory
        /// Output expanded rows read again.
        var outputs: ChatToolOutputs
        var shellCommands: ChatShellCommandHistory
        var signals: ChatTurnSignals
        var isReady: Bool
    }

    private var timelineFeed: TimelineFeed {
        let span = PerfTrace.begin("chat.surface.timeline-feed")
        defer { PerfTrace.end(span) }
        guard let chat else {
            return TimelineFeed(
                generation: 0, revision: 0, older: .reachedStart, pending: [], history: BlockedHistory(),
                outputs: ChatToolOutputs(), shellCommands: ChatShellCommandHistory(),
                signals: ChatTurnSignals(), isReady: false)
        }
        let conversation = chat.conversation
        let pending = pendingEchoes
        var isReady = !conversation.transcript.entries.isEmpty || !pending.isEmpty || !chat.shellCommands.isEmpty
        if case .locating = conversation.phase {} else { isReady = true }
        let signals = ChatTurnSignals(
            activity: ChatAgentActivity(chat.agent.status),
            isBackgroundWorkRunning: chat.isBackgroundWorkRunningForTurns,
            foldsFinishedTurns: foldsFinishedTurns,
            isLive: ChatTurnSignals.isLive(hostStatus: console.hostStatuses[agent.hostID], conversation: conversation),
            olderAwaitsUser: conversation.olderAwaitsUser)
        return TimelineFeed(
            generation: chat.conversationGeneration, revision: conversation.revision,
            older: conversation.older, pending: pending, history: chat.blocked.history, outputs: chat.outputs,
            shellCommands: chat.shellCommands,
            signals: signals, isReady: isReady)
    }

    private var timelineActions: ChatTimelineActions {
        ChatTimelineActions(
            loadOlder: { chat?.loadOlder() },
            canLoadOlder: { chat?.canLoadOlder ?? false },
            loadOlderAutomatically: { chat?.loadOlder(automatic: true) },
            followingChanged: { floatingControls.isFollowing = $0 },
            firstPositionedLayout: { detailCrossfade?.contentDidAppear() },
            loadOutput: { chat?.loadOutput($0) },
            missingOutputText: missingOutputText,
            loadImage: { [weak chat] path in
                guard let chat else { throw ChatImagePreviewError.unavailable }
                return try await chat.readImage(at: path)
            },
            previewFile: { [weak chat] path, title in
                guard let chat else { return }
                let files = chat.hostFiles.finishingEachRequest
                let written = path.hasPrefix("./") ? String(path.dropFirst(2)) : path
                let name = RemoteHostPath.lastComponent(of: ChatImagePath.resolve(written, cwd: nil) ?? written)
                composerKeyboardDismissRequest += 1
                previewedFile?.discard()
                previewedFile = HostFilePreview(
                    path: path, name: name, displayTitle: title, size: nil, modified: nil,
                    files: files, hostID: agent.hostID, openedBy: agent.agent.terminalID,
                    cache: console.hostFileCache, pace: previewPace,
                    resolvePath: { try await chat.resolveHostPath(written, files: files) })
            },
            offersFiles: showFiles != nil,
            thumbnails: chat?.thumbnails,
            openHostLink: { [portPreview] link in
                guard let portPreview, portPreview.accepts(link) else { return false }
                // With the keyboard down, as Files opens.
                composerKeyboardDismissRequest += 1
                return portPreview.open(link)
            },
            collapseAvailabilityChanged: { floatingControls.canCollapseTrajectory = $0 },
            previousMessageAvailabilityChanged: { floatingControls.canJumpToPreviousMessage = $0 },
            pinnedPromptChanged: { floatingControls.pinnedPrompt = $0.flatMap(ChatPinnedPrompt.init(row:)) })
    }

    /// What an expanded row whose output was never read says until it can
    /// be: saved entries keep no tool output, and a row expanded before the
    /// transcript opens is read once it does.
    private var missingOutputText: String {
        guard console.hostStatuses[agent.hostID] == .connected else { return String(localized: "Output is available when connected.") }
        if case .unavailable = chat?.conversation.phase { return ChatToolOutputFailure.gone.message }
        return String(localized: "Loading output…")
    }

    private var pendingEchoes: [ChatPendingEcho] {
        ChatComposerEchoes.pending(composer.messages, statuses: chat?.sendStatuses ?? [:])
    }

    private var sentMessages: [AgentChatStore.SentMessage] {
        ChatComposerEchoes.sentMessages(composer.messages, rules: sendRules)
    }

    // MARK: Composer

    /// What every Skills entry here reads: nil hides them, the `/` menu's included.
    private var skills: SkillsPaneStore? {
        console.capabilities(for: agent.hostID).readsProjects ? skillsStore : nil
    }

    /// The `/` menu: the Host's skills once loaded, plus `/compact`.
    private var commands: [ChatCommand] {
        let agentIsIdle = ChatAgentActivity(agent.agent.status) == .idle
        return ChatCommandMenu.commands(
            skills: skills?.skills ?? [],
            agentIsIdle: agentIsIdle,
            program: program,
            switchesConversations: offersConversationSwitch)
    }

    private var offersConversationSwitch: Bool {
        guard let chat, chat.offersConversationSwitch, !console.isSavedChat(agent.id),
            !console.hasLeftCore(session.corePin, on: agent.hostID)
        else { return false }
        return console.capabilities(for: agent.hostID).offersConversationSwitch(for: program)
    }

    private var skillNames: Set<String> {
        Set(skills?.skills.map(\.name) ?? [])
    }

    private var sendRules: ChatSendRules {
        ChatSendRules(program: program, commands: commands)
    }

    private var sendPolicy: ComposerDeliveryPolicy {
        if composer.isCommandMode, supportsCommandMode {
            return commandSendPolicy
        }
        return chatSendPolicy
    }

    @MainActor
    private final class SettledScreenBox {
        var screen: ANSIScreen?
    }

    private var chatSendPolicy: ComposerDeliveryPolicy {
        let settledBox = SettledScreenBox()
        let rawReadScreen = readRawAgentScreen
        let readScreenForChat: @MainActor () async throws -> ANSIScreen = {
            if let screen = settledBox.screen {
                settledBox.screen = nil
                return screen
            }
            return try await rawReadScreen()
        }
        let chatStore = chat
        let composerStore = composer
        let identityCache = chatStore?.identityCache
        let baseDroidTarget = chatStore?.droidScreen.droidTarget
        let cachedDroidTarget: (@Sendable () async throws -> DroidDialogTarget?)?
        if let baseDroidTarget {
            cachedDroidTarget = { @Sendable in
                try await ProcessIdentityCache.withCache(identityCache) {
                    try await baseDroidTarget()
                }
            }
        } else {
            cachedDroidTarget = nil
        }
        var policy = ComposerDeliveryPolicy.chat(
            rules: sendRules,
            activity: agentActivity,
            readScreen: readScreenForChat,
            droidTarget: cachedDroidTarget,
            displayedDroidTarget: { [chatStore] in chatStore?.displayedDroidTarget },
            confirmSession: confirmSession,
            heldSession: heldSession,
            sendConcern: sendConcern,
            willReadScreen: registerSends,
            conversation: conversationStamp,
            parallelPreflight: true,
            onScreenConfirmed: { [chatStore] screen in chatStore?.inputBoxWasRead(screen) },
            isAlreadyConfirmed: { [chatStore, composerStore] in
                guard let id = ComposerDeliveryVerificationContext.messageID else { return false }
                return composerStore.isMessageConfirmed(id) || chatStore?.isSendRecorded(id) == true
            },
            confirmNotDeliveredDelay: DeliveryCheck.confirmNotDeliveredDelay,
            pressKeys: { [chatStore] keys, stillShows in
                guard let chatStore else { throw TransportError.cancelled }
                try await chatStore.screenIO.type(.keys(keys), whileShowing: stillShows)
            })
        policy.sessionWrite = chatStore?.composerWriteCheck(for: composer)
        if let chatStore, chatStore.tracksConversationDraft, !program.pinsComposerToSession {
            policy.shownDraftOwner = { chatStore.composerSessionID }
        }
        if offersConversationSwitch {
            let switchRules = sendRules
            policy.opensPicker = { draft in
                guard case .command(let command, let arguments) = switchRules.read(draft),
                    command.kind == .conversationSwitch
                else { return false }
                conversationSwitch = ChatSwitchRequest(query: arguments)
                return true
            }
        }
        if program == .amp {
            let connection = chatStore?.ampConnection
            let displayed = chatStore?.displayedAmpBinding
            policy.submitChat = { id, text in
                guard let connection else { return .refused(.inputNotReady(AmpChatProblem.changed.explanation)) }
                return await ProcessIdentityCache.withCache(identityCache) {
                    await connection.send(id: id, text: text, target: displayed, preflightVerified: true)
                }
            }
            policy.verify = nil
            let hasFiles = !composer.imageAttachments.isEmpty
            policy.prependingPreflight { _ in
                hasFiles ? .inputNotReady(String(localized: "Send attachments from the Amp terminal.")) : nil
            }
        }
        return wrapSendPolicy(policy, settledBox: settledBox)
    }

    private var commandSendPolicy: ComposerDeliveryPolicy {
        let settledBox = SettledScreenBox()
        return wrapSendPolicy(shellCommandPolicy(settledBox: settledBox), settledBox: settledBox)
    }

    private func wrapSendPolicy(
        _ policy: ComposerDeliveryPolicy,
        settledBox: SettledScreenBox? = nil
    ) -> ComposerDeliveryPolicy {
        var policy = policy
        let isSwitching = { isSwitchingSetting }
        let settle = settleUnansweredSwitch(savingEmptyScreenInto: settledBox)
        let session = session
        let isClaude = program == .claude
        let isSwitchingConversation = { session.settingOverrides.isSwitchingConversation }
        policy.prependingPreflight { _ in
            if isSwitchingConversation() {
                return .inputNotReady(
                    String(localized: "The Agent is switching conversations. Try again in a moment."))
            }
            if isSwitching() {
                return .inputNotReady(
                    isClaude
                        ? String(localized: "Claude Code is switching a setting. Try again in a moment.")
                        : String(
                            localized: "The Agent is switching a setting. Try again in a moment.",
                            comment: "Chat status when input is refused because the Agent is switching a setting."))
            }
            if let hold = session.heldSend() { return hold }
            if let reason = await settle() { return .inputNotReady(reason) }
            return nil
        }
        return policy
    }

    private func shellCommandPolicy(settledBox: SettledScreenBox) -> ComposerDeliveryPolicy {
        let program = program
        let activity = agentActivity
        let rawReadScreen = readRawAgentScreen
        let readScreen: @MainActor () async throws -> ANSIScreen = {
            if let screen = settledBox.screen {
                settledBox.screen = nil
                return screen
            }
            return try await rawReadScreen()
        }
        let readFreshScreen = readAgentScreen
        let confirmSession = confirmSession
        let heldSession = heldSession
        let sendConcern = sendConcern
        let willReadScreen = registerSends
        let isCheckedAgy = isCheckedAntigravity
        let chatStore = chat
        let writeCheck = chatStore?.composerWriteCheck(for: composer)
        let verifying = writeCheck.map { ComposerWriteVerification(session: $0, droid: nil) }
        let fallbackIO = chatStore?.screenIO ?? .unavailable
        let io = console.shellCommandScreenIO(
            for: agent, fallback: fallbackIO, keepingTo: session.corePin, verifying: verifying)
        let conversation = conversationStamp
        let baseline = ShellCommandBaseline()
        let runPreflight: @MainActor (String) async -> ComposerRefusal? = { text in
            if activity() == .blocked { return .agentBlocked }
            if isCheckedAgy, writeCheck == nil {
                return .inputNotReady(AgentChatStore.rexReadOnlyConversation)
            }
            if let reason = heldSession?() { return .inputNotReady(reason) }
            willReadScreen()
            let screen: ANSIScreen
            if let confirmSession {
                let (sessionReason, screenResult) = await SSHOperationContext.withInteractive {
                    () async -> (String?, Result<ANSIScreen, any Error>) in
                    async let sessionTask = confirmSession()
                    async let screenTask = Self.readScreenResult(readScreen)
                    if let reason = await sessionTask {
                        return (reason, .failure(CancellationError()))
                    }
                    return (nil, await screenTask)
                }
                if let reason = sessionReason { return .inputNotReady(reason) }
                switch screenResult {
                case .success(let value): screen = value
                case .failure(let error):
                    if let error = error as? TransportError {
                        return .inputNotReady(
                            String(localized: "Heeler couldn't check the Agent's input box. \(error.presentation.explanation)"))
                    }
                    return .inputNotReady(String(localized: "Heeler couldn't check the Agent's input box."))
                }
            } else {
                let screenResult = await SSHOperationContext.withInteractive {
                    await Self.readScreenResult(readScreen)
                }
                switch screenResult {
                case .success(let value): screen = value
                case .failure(let error):
                    if let error = error as? TransportError {
                        return .inputNotReady(
                            String(localized: "Heeler couldn't check the Agent's input box. \(error.presentation.explanation)"))
                    }
                    return .inputNotReady(String(localized: "Heeler couldn't check the Agent's input box."))
                }
            }
            chatStore?.inputBoxWasRead(screen)
            if program == .agy {
                baseline.count = AgyScreen(screen).trailingShellCommands.count
            }
            switch PreSendGate.check(screen, program: program, activity: activity()) {
            case .send:
                let outgoing = "!\(ChatShellCommandSender.outgoingText(text))"
                return sendConcern(outgoing, screen).map { .inputNotReady($0) }
            case .holdBlocked:
                return .agentBlocked
            case .hold(let state):
                return .inputNotReady(state.holdReason(for: program))
            }
        }
        var policy = ComposerDeliveryPolicy(
            route: .chat,
            insertsIntoAttachWhenBlocked: false,
            outgoingText: { ChatShellCommandSender.outgoingText($0) },
            validate: { ChatShellCommandSender.validate($0) },
            preflight: runPreflight,
            verify: nil)
        policy.conversation = conversation
        policy.sessionWrite = writeCheck
        if let chatStore, chatStore.tracksConversationDraft, !program.pinsComposerToSession {
            policy.shownDraftOwner = { chatStore.composerSessionID }
        }
        policy.submitChat = { _, command in
            let isQueued = activity() == .working
            let outcome = await SSHOperationContext.withInteractive {
                await ChatShellCommandSender.send(command, program: program, io: io, activity: activity)
            }
            if outcome == .submitted, program == .agy, let chatStore {
                let clean = ChatShellCommandSender.outgoingText(command)
                let recordID = chatStore.recordSentShellCommand(clean, isQueued: isQueued)
                followRequest += 1
                chatStore.pollShellCommandOutput(
                    id: recordID, baselineCount: baseline.count, readScreen: readFreshScreen, activity: activity)
            }
            return outcome
        }
        return policy
    }

    @MainActor
    private static func readScreenResult(
        _ readScreen: @MainActor () async throws -> ANSIScreen
    ) async -> Result<ANSIScreen, any Error> {
        do {
            return .success(try await readScreen())
        } catch {
            return .failure(error)
        }
    }

    /// Which conversation Chat follows, noted with a refusal.
    private var conversationStamp: (@MainActor () -> Int)? {
        guard let chat else { return nil }
        return { chat.followGeneration }
    }

    /// Whether the program still shows the conversation Chat shows, for a
    /// program that can leave it without herdr reporting it, and for any on a
    /// herdr-core Host. Without a store there is nothing to check with, so
    /// nothing is sent.
    private var confirmSession: (@MainActor () async -> String?)? {
        guard let chat else {
            let program = program
            return { AgentChatStore.uncheckedSessionReason(program) }
        }
        guard chat.confirmsSessionBeforeSend else { return nil }
        let composer = composer
        return { await chat.confirmSessionBeforeSend(for: composer) }
    }

    /// The refusal Chat already knows the check would give, before any await.
    private var heldSession: (@MainActor () -> String?)? {
        guard let chat else { return nil }
        return { chat.sessionRefusalBeforeCheck() }
    }

    /// Hands Chat the Composer's messages as a send's check starts, ahead
    /// of the change that follows the next render, so a new send's witness
    /// mark is on its way before the screen read.
    private var registerSends: @MainActor () -> Void {
        let chat = chat
        let composer = composer
        let rules = sendRules
        return { chat?.updateSends(ChatComposerEchoes.sentMessages(composer.messages, rules: rules)) }
    }

    /// What holds a send the input box would take: a screen showing
    /// another session, or a send the Agent recorded in another one.
    private var sendConcern: @MainActor (String, ANSIScreen) -> String? {
        let chat = chat
        return { text, screen in chat?.sendConcern(for: text, after: screen) }
    }

    /// What herdr reports the Agent doing when asked, not when this view
    /// last rendered.
    private var agentActivity: @MainActor () -> ChatAgentActivity {
        let agentID = agent.id
        return { [console] in
            ChatAgentActivity(console.agents.first { $0.id == agentID }?.agent.status)
        }
    }

    private var readRawAgentScreen: @MainActor () async throws -> ANSIScreen {
        let paneID = agent.agent.paneID
        let hostID = agent.hostID
        let corePin = session.corePin
        return { [console] in
            try await console.readAgentScreen(paneID, on: hostID, keepingTo: corePin)
        }
    }

    private var readAgentScreen: @MainActor () async throws -> ANSIScreen {
        let raw = readRawAgentScreen
        let chat = chat
        return {
            let screen = try await raw()
            chat?.inputBoxWasRead(screen)
            return screen
        }
    }

    private var liveAgent: ConsoleAgent {
        console.agents.first { $0.id == agent.id } ?? agent
    }

    private var isSessionControlsEnabled: Bool {
        let status = agent.agent.status
        return (status == .idle || status == .done)
            && !isSwitchingSetting && !isComposerSending && !session.agentKeys.isRunningQueuedWork
    }

    private var isModelControlsEnabled: Bool {
        chat != nil
            && chatDeparture == nil
            && showsChatInput
            && !console.isSavedChat(agent.id)
            && console.isHostReadyForInput(agent.hostID)
            && !session.settingOverrides.isSwitchingConversation
    }

    private var hasQueuedModelOrEffort: Bool {
        session.settingOverrides.hasPendingModelOrEffort && !isSwitchingSetting
    }

    private var headerChromeKey: HeaderChromeKey {
        let palette = themePalette
        let settings = sessionSettings
        let controls = sessionControls
        let modelChoices = (controls?.modelChoices ?? []).map {
            HeaderModelChoiceKey(id: $0.id, title: $0.title)
        }
        let effortChoices = controls?.effortChoices ?? []
        let selectedModelID = controls.flatMap { controls in
            controls.modelChoices.first { controls.modelMatches(settings?.model, $0.id) }?.id
        } ?? ""
        return HeaderChromeKey(
            title: AgentDetailHeaderTitle(agent, sessionID: chatSessionID),
            program: program,
            paletteBackground: palette.background,
            paletteForeground: palette.foreground,
            paletteAccent: palette.accent,
            paletteSuccess: palette.success,
            isExpanded: isBackHeaderExpanded,
            showsBackButton: showsBackButton,
            usesVerticalToolbar: usesVerticalToolbar,
            headerSharesBar: headerSharesBar,
            backHeaderTop: backHeaderTop,
            status: headerStatus,
            headerModel: settings?.model,
            headerEffort: settings?.effort,
            hasQueuedModelOrEffort: controls?.hasQueuedModelOrEffort ?? false,
            isModelControlsEnabled: controls?.isModelControlsEnabled ?? false,
            modelChoices: modelChoices,
            effortChoices: effortChoices,
            selectedModelID: selectedModelID,
            hasWorkspaceDrawer: workspaceDrawer != nil,
            hasChanges: showChanges != nil,
            hasFiles: showFiles != nil,
            offersPorts: portPreview?.isOffered ?? false,
            offersTitleRename: console.offersTitleRename(for: agent),
            offersHandOff: console.offersHandOff(for: agent),
            capabilities: console.capabilities(for: agent.hostID),
            isSavedChat: console.isSavedChat(agent.id),
            agentWorkspaceID: agent.agent.workspaceID,
            agentTabID: agent.agent.tabID,
            agentPaneID: agent.agent.paneID,
            agentTabLabel: agent.tabLabel,
            isConfirmingClose: isConfirmingClose,
            closeRequest: closeRequest)
    }

    private var composerChromeKey: ComposerChromeKey {
        let showsBlocked = showsBlockedCard
        let blockedAllowance: CGFloat =
            showsBlocked
            ? max(120, (surfaceHeight - composerKeyboardLayout.contentInset) * 0.4 - backgroundWorkHeight)
            : 0
        return ComposerChromeKey(
            agent: agent,
            program: program,
            chromeColorScheme: chromeColorScheme,
            availableToolsHeight: composerKeyboardLayout.availableToolsHeight,
            canBeginStaging: session.staging.canBegin,
            hasChanges: showChanges != nil,
            hasSkills: skills != nil,
            commands: commands,
            capabilities: console.capabilities(for: agent.hostID),
            sessionSettings: sessionSettings,
            isSessionControlsEnabled: isSessionControlsEnabled,
            switchingSettingRaw: switchingSetting?.rawValue,
            allowsBypassPermissions: session.settingOverrides.allowsBypassPermissions,
            agyModelsCount: agyModels.count,
            codexChoicesCount: codexModelCatalog.choices.count,
            showsBlockedCard: showsBlocked,
            blockedAllowance: blockedAllowance,
            keyboardPresentation: composerKeyboardPresentation,
            focusRequest: chat?.blocked.composerFocusRequest ?? 0,
            keyboardDismissRequest: composerKeyboardDismissRequest,
            keyboardIsLeaving: keyboardIsLeaving,
            supportsCommandMode: supportsCommandMode)
    }

    private var composerStatus: AgentStatus {
        if program == .devin, [.unknown, .idle, .done].contains(agent.agent.status),
           console.tmuxProjection(on: agent.hostID) != nil, chat?.hasActivePinnedTurn == true { return .working }
        return agent.agent.status
    }

    private var composerChrome: some View {
        let hostID = agent.hostID
        return AgentComposerView(
            store: composer,
            status: composerStatus,
            hostTelemetry: nil,
            hostTelemetryProvider: { [console] in
                HostTelemetryPresentation(
                    status: console.hostStatuses[hostID],
                    latency: console.hostLatencies[hostID])
            },
            changes: AgentDetailChanges(rows: console.rowChanges, agent: agent, open: showChanges),
            session: sessionSettings,
            sessionControls: sessionControls,
            chromeColorScheme: chromeColorScheme,
            switcher: TerminalAgentSwitcher(
                items: [],
                selectedID: agent.id,
                onSelect: switchToAgent,
                onTogglePin: { id in
                    console.togglePin(hostID: id.hostID, paneID: id.paneID)
                }),
            switcherProvider: { agentSwitcher },
            keyboardHandoff: keyboardHandoff,
            keyboardHeight: composerKeyboardLayout.availableToolsHeight,
            actions: composerActions,
            attachLinksPopover: AttachLinksPopover(
                origin: .composerChip, presentedOrigin: .constant(nil), links: [],
                open: { _ in }, copy: { _ in }),
            // The `/` menu takes the inline Skill suggestions' place.
            skills: nil,
            keyboardPresentation: $composerKeyboardPresentation,
            prepareKeyboardPresentation: prepareComposerKeyboardPresentation,
            sendPolicy: chatSendPolicy,
            commandSendPolicy: supportsCommandMode ? { commandSendPolicy } : nil,
            commandMenu: commands,
            openAgentTerminal: { showAgentTerminal() },
            inputReplacement: blockedCard,
            focusRequest: chat?.blocked.composerFocusRequest ?? 0,
            keyboardDismissRequest: composerKeyboardDismissRequest,
            collapsesWithoutKeyboard: true,
            keyboardIsLeaving: keyboardIsLeaving,
            floatsOverConversation: true,
            interrupt: stopInterrupt,
            supportsCommandMode: supportsCommandMode)
        .frame(maxWidth: ChatTimelineMetrics.maximumContentWidth)
        .frame(maxWidth: .infinity)
    }

    /// Yields briefly while a visible Chat is confirming its initial transcript
    /// or filling the first screen, so secondary SSH execs (`readAgentScreen`,
    /// `claudePermissionLaunch`, `agy models`) do not contend with the initial
    /// SFTP transcript open.
    private func waitForInitialTranscriptLoad() async {
        guard let chat else { return }
        let deadline = ContinuousClock.now + ConsoleStore.foregroundChatLoadYieldCap
        while !Task.isCancelled, ContinuousClock.now < deadline, chat.isPerformingForegroundInitialLoad {
            do {
                try await Task.sleep(for: .milliseconds(25))
            } catch {
                return
            }
        }
    }

    /// Runs a Host script, so only where the Host runs them.
    private func loadAgyModels() async {
        guard program == .agy, console.capabilities(for: agent.hostID).readsProjects,
            console.isHostReadyForInput(agent.hostID)
        else { return }
        if agyModels.isEmpty {
            await waitForInitialTranscriptLoad()
            guard !Task.isCancelled, console.isHostReadyForInput(agent.hostID) else { return }
        }
        if let models = try? await console.fetchAgyModels(on: agent.hostID), !models.isEmpty {
            agyModels = models
        }
    }

    private var agyModelChoices: [AgyModelCatalog.Choice] {
        agyModels.isEmpty ? AgyModelCatalog.defaultChoices : agyModels
    }

    private var confirmedSessionSettings: AgentSessionSettings? {
        guard chat != nil else { return nil }
        var model = override(.model) ?? chat?.conversation.transcript.model ?? welcomeModel
        if program == .agy, let raw = model,
            let choice = agyModelChoices.first(where: { $0.id.caseInsensitiveCompare(raw) == .orderedSame })
        {
            model = choice.title
        } else if program == .codex, let raw = model {
            model = codexModelCatalog.displayTitle(for: raw)
        }
        let permissionMode = override(.permissionMode) ?? chat?.conversation.transcript.permissionMode
        let effort: String?
        if let overridden = override(.effort) {
            effort = overridden.isEmpty ? nil : overridden
        } else if let recorded = chat?.conversation.transcript.effort {
            effort = recorded
        } else if override(.model) == nil, chat?.conversation.transcript.model == nil {
            effort = welcomeEffort
        } else {
            effort = nil
        }
        return AgentSessionSettings(model: model, permissionMode: permissionMode, effort: effort)
    }

    private var sessionSettings: AgentSessionSettings? {
        guard let confirmed = confirmedSessionSettings else { return nil }
        let overrides = session.settingOverrides
        let model = overrides.targetModel.map(displayTitle(forModelChoiceID:)) ?? confirmed.model
        let allowedEfforts = effortChoices(forModel: model, fallbackEffort: confirmed.effort)
        let effort: String?
        if allowedEfforts.isEmpty {
            effort = nil
        } else if let targeted = overrides.targetEffort, allowedEfforts.contains(targeted) {
            effort = targeted
        } else if let confirmedEffort = confirmed.effort, !confirmedEffort.isEmpty,
            allowedEfforts.contains(confirmedEffort)
        {
            effort = confirmedEffort
        } else {
            effort = nil
        }
        return AgentSessionSettings(model: model, permissionMode: confirmed.permissionMode, effort: effort)
    }

    private func override(_ setting: AgentSettingOverrides.Setting) -> String? {
        session.settingOverrides.value(setting, over: recordedSettings)
    }

    private func setOverride(_ setting: AgentSettingOverrides.Setting, _ value: String?) {
        session.settingOverrides.set(setting, value, over: recordedSettings)
    }

    private var recordedSettings: [String?] {
        let transcript = chat?.conversation.transcript
        return [transcript?.permissionMode, transcript?.model, transcript?.effort]
    }

    private func modelChoiceMatches(_ model: String?, choiceID: String) -> Bool {
        switch program {
        case .claude:
            AgentSessionSettings.model(model, is: choiceID)
        case .agy:
            agyModelChoices.first(where: { $0.id == choiceID })?.matches(model: model) == true
        case .codex:
            codexModelCatalog.selectedChoiceID(for: model) == choiceID
        default:
            false
        }
    }

    private func displayTitle(forModelChoiceID id: String) -> String {
        switch program {
        case .claude:
            AgentSessionSettings.modelTitle(id)
        case .agy:
            agyModelChoices.first(where: { $0.id == id })?.title ?? id
        case .codex:
            codexModelCatalog.displayTitle(for: id)
        default:
            id
        }
    }

    private func effortChoices(forModel model: String?, fallbackEffort: String? = nil) -> [String] {
        switch program {
        case .claude:
            return AgentSessionSettings.effortChoices
        case .agy:
            let choices = agyModelChoices
            if let matched = choices.first(where: { $0.matches(model: model) }) {
                return matched.efforts
            }
            if let effort = fallbackEffort ?? confirmedSessionSettings?.effort, !effort.isEmpty {
                return AgyModelCatalog.effortOrder
            }
            return []
        case .codex:
            return codexModelCatalog.effortChoices(for: model)
        default:
            return []
        }
    }

    private var sessionControls: AgentSessionControls? {
        let isEnabled = isSessionControlsEnabled
        let modelControlsEnabled = isModelControlsEnabled
        let hasQueued = hasQueuedModelOrEffort
        switch program {
        case .claude:
            return AgentSessionControls(
                isEnabled: isEnabled,
                isModelControlsEnabled: modelControlsEnabled,
                hasQueuedModelOrEffort: hasQueued,
                isSwitchingPermissionMode: switchingSetting == .permissionMode,
                allowsBypassPermissions: session.settingOverrides.allowsBypassPermissions,
                setPermissionMode: { target in switchSetting(.permissionMode) { await switchPermissionMode(to: target) } },
                setModel: { id in enqueueModel(id) },
                setEffort: { level in enqueueEffort(level) })
        case .agy:
            if isCheckedAntigravity, chat == nil || console.isSavedChat(agent.id) { return nil }
            let choices = agyModelChoices
            guard !choices.isEmpty else { return nil }
            let current = sessionSettings
            let efforts = effortChoices(forModel: current?.model)
            return AgentSessionControls(
                isEnabled: isEnabled,
                isModelControlsEnabled: modelControlsEnabled,
                hasQueuedModelOrEffort: hasQueued,
                modelChoices: choices.map { (id: $0.id, title: $0.title) },
                effortChoices: efforts,
                modelMatches: { model, choiceID in
                    choices.first(where: { $0.id == choiceID })?.matches(model: model) == true
                },
                setPermissionMode: nil,
                setModel: { id in enqueueModel(id) },
                setEffort: { level in enqueueEffort(level) })
        case .codex:
            let catalog = codexModelCatalog
            let activeModel = sessionSettings?.model
            return AgentSessionControls(
                isEnabled: isEnabled,
                isModelControlsEnabled: modelControlsEnabled,
                hasQueuedModelOrEffort: hasQueued,
                modelChoices: catalog.choices.map { (id: $0.id, title: $0.title) },
                effortChoices: catalog.effortChoices(for: activeModel),
                modelMatches: { model, choiceID in
                    catalog.selectedChoiceID(for: model) == choiceID
                },
                setPermissionMode: nil,
                setModel: { id in enqueueModel(id) },
                setEffort: { level in enqueueEffort(level) })
        default:
            return nil
        }
    }

    private func enqueueModel(_ id: String) {
        guard isModelControlsEnabled, !id.isEmpty else { return }
        let overrides = session.settingOverrides
        let confirmed = confirmedSessionSettings
        if let inFlight = overrides.inFlightModel {
            if inFlight.caseInsensitiveCompare(id) == .orderedSame {
                overrides.pendingModel = nil
            } else {
                overrides.pendingModel = id
            }
        } else if modelChoiceMatches(confirmed?.model, choiceID: id) {
            overrides.pendingModel = nil
        } else {
            overrides.pendingModel = id
        }

        let effectiveModel = overrides.targetModel.map(displayTitle(forModelChoiceID:)) ?? confirmed?.model
        let allowedEfforts = effortChoices(forModel: effectiveModel, fallbackEffort: confirmed?.effort)
        if allowedEfforts.isEmpty {
            overrides.pendingEffort = nil
        } else if let pendingEffort = overrides.pendingEffort {
            if !allowedEfforts.contains(pendingEffort) {
                overrides.pendingEffort = nil
            } else if overrides.pendingModel == nil, overrides.inFlightModel == nil, overrides.inFlightEffort == nil,
                confirmed?.effort?.caseInsensitiveCompare(pendingEffort) == .orderedSame
            {
                overrides.pendingEffort = nil
            }
        }

        schedulePendingSettingsFlush()
    }

    private func enqueueEffort(_ level: String) {
        guard isModelControlsEnabled, !level.isEmpty else { return }
        let overrides = session.settingOverrides
        let confirmed = confirmedSessionSettings
        let effectiveModel = overrides.targetModel.map(displayTitle(forModelChoiceID:)) ?? confirmed?.model
        let allowedEfforts = effortChoices(forModel: effectiveModel, fallbackEffort: confirmed?.effort)
        guard allowedEfforts.contains(level) else { return }

        if let inFlightEffort = overrides.inFlightEffort {
            if inFlightEffort.caseInsensitiveCompare(level) == .orderedSame {
                overrides.pendingEffort = nil
            } else {
                overrides.pendingEffort = level
            }
        } else if overrides.pendingModel != nil || overrides.inFlightModel != nil {
            overrides.pendingEffort = level
        } else if confirmed?.effort?.caseInsensitiveCompare(level) == .orderedSame {
            overrides.pendingEffort = nil
        } else {
            overrides.pendingEffort = level
        }

        schedulePendingSettingsFlush()
    }

    private var canFlushPendingModelOrEffortNow: Bool {
        isOnStage()
            && chat != nil
            && chatDeparture == nil
            && console.isHostReadyForInput(agent.hostID)
            && !session.settingOverrides.isSwitchingConversation
            && !isSwitchingSetting
            && !isComposerSending
            && !session.agentKeys.isRunningQueuedWork
            && agentActivity() == .idle
    }

    private enum PendingSettingsReadiness {
        case ready
        case waiting
        case discard
        case done
    }

    private func evaluatePendingSettingsReadiness(generation: Int?) -> PendingSettingsReadiness {
        let overrides = session.settingOverrides
        guard overrides.hasPendingModelOrEffort else { return .done }
        guard isOnStage(),
            let chat,
            chat.conversationGeneration == generation,
            chatDeparture == nil,
            isHostConnected
        else { return .discard }
        guard console.isHostReadyForInput(agent.hostID),
            !overrides.isSwitchingConversation,
            !isSwitchingSetting,
            !isComposerSending,
            !session.agentKeys.isRunningQueuedWork,
            agentActivity() == .idle
        else { return .waiting }
        return .ready
    }

    private func waitForPendingSettingsReadiness(generation: Int?) async -> PendingSettingsReadiness {
        while !Task.isCancelled {
            let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
            let state = withObservationTracking {
                evaluatePendingSettingsReadiness(generation: generation)
            } onChange: {
                continuation.yield()
                continuation.finish()
            }
            if state != .waiting {
                continuation.finish()
                return state
            }
            await withTaskCancellationHandler {
                for await _ in stream {
                    break
                }
            } onCancel: {
                continuation.finish()
            }
            await Task.yield()
        }
        return .done
    }

    private func cancelPendingSettingsWatcher() {
        pendingSettingsWatcher?.cancel()
        pendingSettingsWatcher = nil
        pendingSettingsWatcherID = nil
    }

    private func startPendingSettingsWatcher() {
        guard session.settingOverrides.hasPendingModelOrEffort, pendingSettingsWatcher == nil else { return }
        let startGeneration = chat?.conversationGeneration
        let watcherID = UUID()
        let overrides = session.settingOverrides
        pendingSettingsWatcherID = watcherID
        pendingSettingsWatcher = Task { @MainActor in
            defer {
                if pendingSettingsWatcherID == watcherID {
                    pendingSettingsWatcher = nil
                    pendingSettingsWatcherID = nil
                }
            }
            let state = await waitForPendingSettingsReadiness(generation: startGeneration)
            guard !Task.isCancelled else { return }
            switch state {
            case .ready:
                startPendingSettingsDrain()
            case .discard:
                overrides.clearPendingModelAndEffort()
            case .waiting, .done:
                break
            }
        }
    }

    private func schedulePendingSettingsFlush() {
        let overrides = session.settingOverrides
        guard overrides.hasPendingModelOrEffort else {
            cancelPendingSettingsWatcher()
            return
        }
        if canFlushPendingModelOrEffortNow {
            startPendingSettingsDrain()
            return
        }
        if switchTask != nil,
            overrides.switchingSetting == .model || overrides.switchingSetting == .effort
        {
            return
        }
        startPendingSettingsWatcher()
    }

    private func popNextPendingSetting() -> AgentSettingOverrides.Setting? {
        let overrides = session.settingOverrides
        if let nextModel = overrides.pendingModel {
            overrides.pendingModel = nil
            if !modelChoiceMatches(confirmedSessionSettings?.model, choiceID: nextModel) {
                overrides.inFlightModel = nextModel
                return .model
            }
        }
        if let nextEffort = overrides.pendingEffort {
            overrides.pendingEffort = nil
            let allowedEfforts = effortChoices(forModel: confirmedSessionSettings?.model)
            if allowedEfforts.contains(nextEffort),
                confirmedSessionSettings?.effort?.caseInsensitiveCompare(nextEffort) != .orderedSame
            {
                overrides.inFlightEffort = nextEffort
                return .effort
            }
        }
        return nil
    }

    private func startPendingSettingsDrain() {
        let overrides = session.settingOverrides
        guard canFlushPendingModelOrEffortNow else {
            if overrides.hasPendingModelOrEffort {
                startPendingSettingsWatcher()
            }
            return
        }
        guard let initialSetting = popNextPendingSetting() else {
            cancelPendingSettingsWatcher()
            return
        }
        cancelPendingSettingsWatcher()
        overrides.switchingSetting = initialSetting
        let settle = settleUnansweredSwitch
        let taskID = UUID()
        switchTaskID = taskID
        switchTask = Task { @MainActor in
            var shouldRetryWhenIdle = false
            defer {
                overrides.inFlightModel = nil
                overrides.inFlightEffort = nil
                if overrides.switchingSetting == .model || overrides.switchingSetting == .effort {
                    overrides.switchingSetting = nil
                }
                if switchTaskID == taskID {
                    switchTask = nil
                    switchTaskID = nil
                }
                if !Task.isCancelled, overrides.hasPendingModelOrEffort {
                    if shouldRetryWhenIdle {
                        startPendingSettingsWatcher()
                    } else {
                        schedulePendingSettingsFlush()
                    }
                }
            }
            if await settle() != nil {
                overrides.clearPendingModelAndEffort()
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                return
            }
            while !Task.isCancelled {
                if let modelID = overrides.inFlightModel {
                    let outcome = await applyModelChoice(modelID)
                    overrides.inFlightModel = nil
                    switch outcome {
                    case .applied:
                        break
                    case .retryWhenIdle:
                        if overrides.pendingModel == nil {
                            overrides.pendingModel = modelID
                        }
                        shouldRetryWhenIdle = true
                        return
                    case .failed:
                        overrides.clearPendingModelAndEffort()
                        return
                    }
                } else if let effortLevel = overrides.inFlightEffort {
                    let outcome = await applyEffortLevel(effortLevel)
                    overrides.inFlightEffort = nil
                    switch outcome {
                    case .applied:
                        break
                    case .retryWhenIdle:
                        if overrides.pendingEffort == nil {
                            overrides.pendingEffort = effortLevel
                        }
                        shouldRetryWhenIdle = true
                        return
                    case .failed:
                        overrides.pendingEffort = nil
                        return
                    }
                }

                guard !Task.isCancelled, overrides.hasPendingModelOrEffort else { return }
                guard isOnStage(), chat != nil, chatDeparture == nil, isHostConnected else {
                    overrides.clearPendingModelAndEffort()
                    return
                }
                guard console.isHostReadyForInput(agent.hostID),
                    !overrides.isSwitchingConversation,
                    !isComposerSending,
                    !session.agentKeys.isRunningQueuedWork,
                    agentActivity() == .idle
                else {
                    shouldRetryWhenIdle = true
                    return
                }
                guard let nextSetting = popNextPendingSetting() else { return }
                overrides.switchingSetting = nextSetting
            }
        }
    }

    private func applyModelChoice(_ id: String) async -> SettingCommandOutcome<Void> {
        switch program {
        case .claude:
            switch await typeCommand("/model \(id)", done: "Set model to", kept: "Kept model as") {
            case .applied(let model):
                setOverride(.model, model)
                return .applied(())
            case .retryWhenIdle:
                return .retryWhenIdle
            case .failed:
                return .failed
            }
        case .agy:
            let choices = agyModelChoices
            let preferredEffort = session.settingOverrides.pendingEffort ?? confirmedSessionSettings?.effort
            let slug = choices.first(where: { $0.id == id })?.slug(preferringEffort: preferredEffort) ?? id
            switch await typeAgyCommand("/model \(slug)", kind: .model) {
            case .applied(let confirmed):
                let resolved = AgyModelCatalog.resolveDisplayLabel(confirmed.label, in: choices)
                let confirmedModel = confirmed.footer?.model ?? resolved.model
                let confirmedEffort = confirmed.footer != nil ? confirmed.footer?.effort : resolved.effort
                setOverride(.model, confirmedModel)
                setOverride(.effort, confirmedEffort ?? "")
                if let queuedEffort = session.settingOverrides.pendingEffort,
                    confirmedEffort?.caseInsensitiveCompare(queuedEffort) == .orderedSame
                {
                    session.settingOverrides.pendingEffort = nil
                }
                return .applied(())
            case .retryWhenIdle:
                return .retryWhenIdle
            case .failed:
                return .failed
            }
        case .codex:
            switch await typeCodexSettingCommand("/model \(id)") {
            case .applied(let confirmed):
                setOverride(.model, confirmed.model)
                setOverride(.effort, confirmed.effort ?? "")
                if let queuedEffort = session.settingOverrides.pendingEffort,
                    confirmed.effort?.caseInsensitiveCompare(queuedEffort) == .orderedSame
                {
                    session.settingOverrides.pendingEffort = nil
                }
                return .applied(())
            case .retryWhenIdle:
                return .retryWhenIdle
            case .failed:
                return .failed
            }
        default:
            return .failed
        }
    }

    private func applyEffortLevel(_ level: String) async -> SettingCommandOutcome<Void> {
        switch program {
        case .claude:
            switch await typeCommand("/effort \(level)", done: "Set effort level to", kept: "Kept effort level as") {
            case .applied:
                setOverride(.effort, level)
                return .applied(())
            case .retryWhenIdle:
                return .retryWhenIdle
            case .failed:
                return .failed
            }
        case .agy:
            switch await typeAgyCommand("/effort \(level)", kind: .effort) {
            case .applied(let confirmed):
                if let footer = confirmed.footer {
                    setOverride(.model, footer.model)
                    setOverride(.effort, footer.effort ?? "")
                } else {
                    setOverride(.effort, confirmed.label.lowercased())
                }
                return .applied(())
            case .retryWhenIdle:
                return .retryWhenIdle
            case .failed:
                return .failed
            }
        case .codex:
            switch await typeCodexSettingCommand("/model --reasoning=\(level)") {
            case .applied(let confirmed):
                setOverride(.model, confirmed.model)
                setOverride(.effort, confirmed.effort ?? "")
                return .applied(())
            case .retryWhenIdle:
                return .retryWhenIdle
            case .failed:
                return .failed
            }
        default:
            return .failed
        }
    }

    private var isComposerSending: Bool {
        composer.messages.contains { $0.state == .sending }
    }

    private func switchSetting(
        _ setting: AgentSettingOverrides.Setting, _ work: @escaping @MainActor () async -> Void
    ) {
        guard !isSwitchingSetting, !isComposerSending, !session.agentKeys.isRunningQueuedWork,
            agentActivity() == .idle
        else { return }
        switchingSetting = setting
        let settle = settleUnansweredSwitch
        let overrides = session.settingOverrides
        let taskID = UUID()
        switchTaskID = taskID
        switchTask = Task {
            defer {
                if overrides.switchingSetting == setting {
                    overrides.switchingSetting = nil
                }
                if switchTaskID == taskID {
                    switchTask = nil
                    switchTaskID = nil
                }
                if !Task.isCancelled, overrides.hasPendingModelOrEffort {
                    schedulePendingSettingsFlush()
                }
            }
            if await settle() != nil {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            } else {
                await work()
            }
        }
    }

    private var switchRefusal: String? {
        if let refusal = ChatConversationSwitch.refusal(for: ChatAgentActivity(agent.agent.status)) { return refusal }
        if isSwitchingSetting || isComposerSending || session.agentKeys.isRunningQueuedWork {
            return String(localized: "Wait until what Chat is typing into the Agent's terminal is done.")
        }
        guard console.isHostReadyForInput(agent.hostID) else {
            return String(localized: "The Host is not connected.")
        }
        return nil
    }

    private func switchHolder(of candidate: ChatSessionCandidate) -> ChatSwitchHolder? {
        guard
            let holder = console.agent(
                holdingConversation: candidate.sessionID, program: program, on: agent.hostID, except: agent.id)
        else { return nil }
        return ChatSwitchHolder(id: holder.id, name: AgentTerminalView.displayTitle(for: holder))
    }

    private func switchConversation(_ choice: ChatSwitchChoice) async -> ChatSwitchOutcome {
        guard let chat, offersConversationSwitch else {
            return .refused(String(localized: "This Agent can't switch conversations from Chat."))
        }
        let resumable = ResumableProgram(program)
        if let reason = switchRefusal { return .refused(reason) }
        if let holder = switchHolder(of: choice.candidate) {
            return .refused(
                String(localized: "\(holder.name) already has this conversation open. Go to that Agent instead."))
        }
        let overrides = session.settingOverrides
        cancelPendingSettingsWatcher()
        overrides.clearPendingModelAndEffort()
        overrides.isSwitchingConversation = true
        defer { overrides.isSwitchingConversation = false }
        if let reason = await settleUnansweredSwitch() { return .refused(reason) }
        let generation = chat.conversationGeneration
        var runner = ChatConversationSwitch(
            program: resumable, io: chat.screenIO, activity: agentActivity,
            mayContinue: {
                isOnStage() && chat.conversationGeneration == generation
                    && !session.agentKeys.isRunningQueuedWork && !isComposerSending
            })
        if isCheckedAntigravity {
            guard let writeCheck = chat.composerWriteCheck(for: composer) else {
                return .refused(AgentChatStore.rexUnconfirmedConversation)
            }
            let agent = agent
            let corePin = session.corePin
            let console = console
            runner.sendChecked = { command in
                await console.sendAntigravitySettingCommand(
                    command, for: agent, keepingTo: corePin,
                    verifying: ComposerWriteVerification(session: writeCheck, droid: nil))
            }
        }
        let leaving = ChatLeftConversation.Side(sessionID: chat.currentConversationID, title: choice.leftTitle)
        let outcome = await runner.run(to: choice.candidate.sessionID)
        switch outcome {
        case .switched:
            console.leaveResume(agent.id)
            await chat.followSwitch(
                to: choice.candidate, in: choice.list, leaving: leaving, targetTitle: choice.title,
                keepingTo: session.corePin)
        case .unanswered:
            overrides.lastSwitchHasNoAnswer = true
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        case .refused:
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
        return outcome
    }

    private func settleUnansweredSwitch(
        savingEmptyScreenInto box: SettledScreenBox? = nil
    ) -> @MainActor () async -> String? {
        let overrides = session.settingOverrides
        let io = chat?.screenIO
        let program = program
        let activity = agentActivity
        return {
            box?.screen = nil
            guard overrides.lastSwitchHasNoAnswer else { return nil }
            guard let io, let screen = try? await io.readScreen() else {
                return String(localized: "The Host has not answered the last setting change.")
            }
            overrides.lastSwitchHasNoAnswer = false
            if PreSendGate.check(screen, program: program, activity: activity()) == .send {
                box?.screen = screen
                return nil
            }
            return String(localized: "The last setting command may still be in the Agent's input. Check the terminal.")
        }
    }

    private var settleUnansweredSwitch: @MainActor () async -> String? {
        settleUnansweredSwitch(savingEmptyScreenInto: nil)
    }

    /// Types one step of a switch. A refusal typed nothing; any other failure
    /// may still arrive, so it is kept until settled.
    private func typeSwitchStep(
        _ io: BlockedScreenIO, _ typing: BlockedScreenIO.Typing,
        whileShowing check: @escaping @Sendable (ANSIScreen) -> Bool
    ) async throws {
        do {
            try await io.type(typing, whileShowing: check)
        } catch let refusal as HerdrCoreChatTyping.Refusal {
            throw refusal
        } catch {
            session.settingOverrides.lastSwitchHasNoAnswer = true
            throw error
        }
    }

    /// The live footer and, before the first reply, the welcome banner. A new
    /// process can report Idle before painting; retry missing frames without keys.
    private func readSessionSettingsFromScreen() async {
        let status = agent.agent.status
        guard !isSwitchingSetting else { return }
        switch program {
        case .claude:
            session.settingOverrides.refreshPermissionLaunch(nil, liveMode: nil)
            let foregroundStatus = chat?.agent.status ?? status
            guard foregroundStatus == .idle || foregroundStatus == .done, console.isHostReadyForInput(agent.hostID)
            else { return }
            await waitForInitialTranscriptLoad()
            guard !Task.isCancelled, !isSwitchingSetting, isOnStage(),
                console.isHostReadyForInput(agent.hostID)
            else { return }
            var mode: String?
            for attempt in 0..<10 {
                let screen = try? await readAgentScreen()
                guard !Task.isCancelled, !isSwitchingSetting, isOnStage() else { return }
                if let screen {
                    mode = AgentSessionSettings.permissionMode(onScreen: screen)
                    welcomeModel = AgentSessionSettings.welcomeModel(onScreen: screen)
                    if let mode {
                        setOverride(.permissionMode, mode)
                        session.settingOverrides.refreshPermissionLaunch(nil, liveMode: mode)
                        break
                    }
                }
                if attempt < 9 {
                    do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                }
            }
            let launch = try? await console.claudePermissionLaunch(for: agent, corePin: session.corePin)
            guard !Task.isCancelled, !isSwitchingSetting else { return }
            session.settingOverrides.refreshPermissionLaunch(launch, liveMode: mode)
        case .agy:
            guard console.isHostReadyForInput(agent.hostID) else { return }
            await waitForInitialTranscriptLoad()
            guard !Task.isCancelled, !isSwitchingSetting, isOnStage(),
                console.isHostReadyForInput(agent.hostID)
            else { return }
            let attempts = (status == .idle || status == .done) ? 10 : 1
            for attempt in 0..<attempts {
                let screen = try? await readAgentScreen()
                guard !Task.isCancelled, !isSwitchingSetting, isOnStage() else { return }
                if let screen {
                    chat?.updateShellCommands(from: screen)
                    let agy = AgyScreen(screen)
                    if let welcome = agy.welcomeModel {
                        welcomeModel = welcome.model
                        welcomeEffort = welcome.effort
                    }
                    if let footer = agy.footerModel, !session.settingOverrides.hasPendingModelOrEffort {
                        setOverride(.model, footer.model)
                        setOverride(.effort, footer.effort ?? "")
                        break
                    }
                    if agy.welcomeModel != nil {
                        break
                    }
                }
                if attempt < attempts - 1 {
                    do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                }
            }
        case .codex:
            guard status == .idle || status == .done,
                console.isHostReadyForInput(agent.hostID),
                chat?.conversation.transcript.model == nil
            else { return }
            await waitForInitialTranscriptLoad()
            guard !Task.isCancelled, !isSwitchingSetting, isOnStage(),
                console.isHostReadyForInput(agent.hostID),
                chat?.conversation.transcript.model == nil
            else { return }
            for attempt in 0..<10 {
                let screen = try? await readAgentScreen()
                guard !Task.isCancelled, !isSwitchingSetting, isOnStage(),
                    chat?.conversation.transcript.model == nil
                else { return }
                if let screen, let footer = CodexSessionScreen.footerSettings(onScreen: screen) {
                    welcomeModel = footer.model
                    welcomeEffort = footer.effort
                    break
                }
                if attempt < 9 {
                    do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                }
            }
        default:
            return
        }
    }

    /// Rechecks launch opt-in after confirmation, then lets the footer confirm
    /// every step. Missing modes stop at the original mode, never one key past it.
    private func switchPermissionMode(to target: String) async {
        guard let io = chat?.screenIO else { return }
        let overrides = session.settingOverrides
        let previous = overrides.permissionLaunch?.process
        let launch = try? await console.claudePermissionLaunch(for: agent, corePin: session.corePin)
        let screen = try? await io.readScreen()
        overrides.refreshPermissionLaunch(launch, liveMode: screen.flatMap { AgentSessionSettings.permissionMode(onScreen: $0) })
        guard previous == nil || previous == launch?.process else {
            permissionErrorMessage = String(localized: "The Agent's process changed. Open the permission menu again.")
            return
        }
        guard target != "bypassPermissions" || overrides.allowsBypassPermissions else {
            permissionErrorMessage = String(localized: "Bypass is not available for this session. No keys were sent.")
            return
        }
        let result = await ClaudePermissionMode.switchTo(
            target, readScreen: io.readScreen,
            press: { mode in
                if let launch {
                    let current = try await console.claudePermissionLaunch(for: agent, corePin: session.corePin)
                    guard current?.process == launch.process else { throw CancellationError() }
                }
                let currentScreen = try await io.readScreen()
                guard agentActivity() == .idle, !isComposerSending,
                    PreSendGate.check(currentScreen, program: .claude, activity: .idle) == .send,
                    AgentSessionSettings.permissionMode(onScreen: currentScreen) == mode
                else { throw CancellationError() }
                try await typeSwitchStep(io, .keys(["shift+tab"]), whileShowing: {
                    PreSendGate.check($0, program: .claude, activity: .idle) == .send
                        && AgentSessionSettings.permissionMode(onScreen: $0) == mode
                })
            },
            mayContinue: { isOnStage() && !isComposerSending && agentActivity() == .idle })
        if let shown = result.mode { setOverride(.permissionMode, shown) }
        overrides.refreshPermissionLaunch(launch, liveMode: result.mode)
        if result.feedbackTimedOut { overrides.lastSwitchHasNoAnswer = true }
        if !result.reachedTarget {
            if result.completedCycle, target == "bypassPermissions" { overrides.bypassWasMissingFromCycle() }
            permissionErrorMessage = result.completedCycle
                ? String(localized: "This session does not offer that mode. The original permission mode is restored.")
                : String(localized: "The terminal did not confirm the change. Check its current mode before trying again.")
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
    }

    private enum SettingCommandOutcome<Value> {
        case applied(Value)
        case retryWhenIdle
        case failed
    }

    private enum InputBoxReadiness {
        case ready(ANSIScreen)
        case retryWhenIdle
        case failed
    }

    private func readReadyInputBox(
        io: BlockedScreenIO,
        generation: Int,
        chat: AgentChatStore
    ) async -> InputBoxReadiness {
        let activity = agentActivity
        for attempt in 0..<4 {
            guard !Task.isCancelled, isOnStage(), chat.conversationGeneration == generation,
                console.isHostReadyForInput(agent.hostID)
            else { return .failed }
            guard activity() == .idle, !isComposerSending, !session.agentKeys.isRunningQueuedWork,
                !session.settingOverrides.isSwitchingConversation
            else { return .retryWhenIdle }
            guard let screen = try? await io.readScreen() else { return .failed }
            guard !Task.isCancelled, isOnStage(), chat.conversationGeneration == generation else { return .failed }
            let currentActivity = activity()
            guard currentActivity == .idle, !isComposerSending, !session.agentKeys.isRunningQueuedWork,
                !session.settingOverrides.isSwitchingConversation
            else { return .retryWhenIdle }
            switch PreSendGate.check(screen, program: program, activity: currentActivity) {
            case .send:
                return .ready(screen)
            case .holdBlocked:
                return .retryWhenIdle
            case .hold(.text), .hold(.shellMode):
                return .failed
            case .hold:
                if attempt < 3 {
                    do { try await Task.sleep(for: .milliseconds(250)) } catch { return .failed }
                }
            }
        }
        return .failed
    }

    private func typeCommand(_ command: String, done: String, kept: String) async -> SettingCommandOutcome<String> {
        guard let chat else { return .failed }
        let activity = agentActivity
        guard activity() == .idle, !isComposerSending, !session.agentKeys.isRunningQueuedWork else {
            return .retryWhenIdle
        }
        if let reason = await confirmSession?() {
            permissionErrorMessage = reason
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            return .failed
        }
        let io = chat.screenIO
        let generation = chat.conversationGeneration
        let before: ANSIScreen
        switch await readReadyInputBox(io: io, generation: generation, chat: chat) {
        case .ready(let screen):
            before = screen
        case .retryWhenIdle:
            return .retryWhenIdle
        case .failed:
            if !Task.isCancelled, isOnStage() {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            }
            return .failed
        }
        do {
            let was = AgentSessionSettings.Outcome(of: command, done: done, kept: kept, on: before)
            guard isOnStage(), chat.conversationGeneration == generation else { throw CancellationError() }
            guard activity() == .idle, !isComposerSending, !session.agentKeys.isRunningQueuedWork else {
                return .retryWhenIdle
            }
            try await typeSwitchStep(io, .paste(command + " "), whileShowing: { PreSendGate.check($0, program: .claude, activity: .idle) == .send })
            try await Task.sleep(for: .milliseconds(150))
            guard isOnStage(), chat.conversationGeneration == generation, activity() == .idle else { throw CancellationError() }
            try await typeSwitchStep(io, .keys(["enter"]), whileShowing: { screen in
                guard case .text(let typed) = InputBoxStateDetector.detect(screen, program: .claude) else { return false }
                return typed.trimmingCharacters(in: .whitespacesAndNewlines) == command
            })
            var asked = false
            for _ in 0..<12 {
                try await Task.sleep(for: .milliseconds(250))
                let screen = try await io.readScreen()
                guard isOnStage(), chat.conversationGeneration == generation else { throw CancellationError() }
                let outcome = AgentSessionSettings.Outcome(of: command, done: done, kept: kept, on: screen)
                if let answered = outcome.answered(since: was) {
                    if answered, let value = outcome.value { return .applied(value) }
                    break
                }
                if !asked, let question = SwitchQuestion(screen) {
                    asked = true
                    let yes = await askSwitchQuestion(question)
                    try Task.checkCancellation()
                    guard isOnStage(), chat.conversationGeneration == generation else { throw CancellationError() }
                    _ = try await io.readScreen()
                    guard isOnStage(), chat.conversationGeneration == generation else { throw CancellationError() }
                    try await typeSwitchStep(io, .keys([yes ? "enter" : "esc"]), whileShowing: { screen in
                        guard let now = SwitchQuestion(screen) else { return false }
                        return now == question && (!yes || now.yesIsFocused)
                    })
                    guard yes else { return .failed }
                }
            }
        } catch {}
        if !Task.isCancelled, isOnStage() {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
        return .failed
    }

    private func typeAgyCommand(
        _ command: String, kind: AgyScreen.SettingCommand
    ) async -> SettingCommandOutcome<(label: String, footer: AgyScreen.FooterModel?)> {
        guard let chat else { return .failed }
        let activity = agentActivity
        guard activity() == .idle, !isComposerSending, !session.agentKeys.isRunningQueuedWork else {
            return .retryWhenIdle
        }
        if let reason = await confirmSession?() {
            permissionErrorMessage = reason
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            return .failed
        }
        let io = chat.screenIO
        let generation = chat.conversationGeneration
        let before: ANSIScreen
        switch await readReadyInputBox(io: io, generation: generation, chat: chat) {
        case .ready(let screen):
            before = screen
        case .retryWhenIdle:
            return .retryWhenIdle
        case .failed:
            if !Task.isCancelled, isOnStage() {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            }
            return .failed
        }
        do {
            let was = AgyScreen.CommandOutcome(of: kind, on: before)
            guard isOnStage(), chat.conversationGeneration == generation else { throw CancellationError() }
            guard !session.agentKeys.isRunningQueuedWork, !isComposerSending, activity() == .idle else {
                return .retryWhenIdle
            }
            if isCheckedAntigravity {
                guard let writeCheck = chat.composerWriteCheck(for: composer) else { throw CancellationError() }
                let outcome = await console.sendAntigravitySettingCommand(
                    command + " ", for: liveAgent, keepingTo: session.corePin,
                    verifying: ComposerWriteVerification(session: writeCheck, droid: nil))
                switch outcome {
                case .submitted:
                    break
                case .outcomeUnknown:
                    session.settingOverrides.lastSwitchHasNoAnswer = true
                    throw CancellationError()
                case .refused(let refusal):
                    permissionErrorMessage = refusal.message
                    throw CancellationError()
                case .failed(let message):
                    permissionErrorMessage = message
                    throw CancellationError()
                }
            } else {
                try await typeSwitchStep(io, .paste(command + " "), whileShowing: {
                    PreSendGate.check($0, program: .agy, activity: .idle) == .send
                })
                try await Task.sleep(for: .milliseconds(150))
                guard isOnStage(), chat.conversationGeneration == generation,
                    !session.agentKeys.isRunningQueuedWork, activity() == .idle
                else { throw CancellationError() }
                try await typeSwitchStep(io, .keys(["enter"]), whileShowing: { screen in
                    guard case .text(let typed) = InputBoxStateDetector.detect(screen, program: .agy) else {
                        return false
                    }
                    return typed.trimmingCharacters(in: .whitespacesAndNewlines) == command
                })
            }
            for _ in 0..<12 {
                try await Task.sleep(for: .milliseconds(250))
                let screen = try await io.readScreen()
                guard isOnStage(), chat.conversationGeneration == generation else { throw CancellationError() }
                let outcome = AgyScreen.CommandOutcome(of: kind, on: screen)
                if let answered = outcome.answered(since: was) {
                    if answered, let label = outcome.value {
                        return .applied((label, AgyScreen(screen).footerModel))
                    }
                    break
                }
            }
        } catch {}
        if !Task.isCancelled, isOnStage() {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
        return .failed
    }

    private func typeCodexSettingCommand(_ command: String) async -> SettingCommandOutcome<(model: String, effort: String?)> {
        guard let chat else { return .failed }
        let activity = agentActivity
        guard activity() == .idle, !isComposerSending, !session.agentKeys.isRunningQueuedWork else {
            return .retryWhenIdle
        }
        if let reason = await confirmSession?() {
            permissionErrorMessage = reason
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            return .failed
        }
        let io = chat.screenIO
        let generation = chat.conversationGeneration
        let before: ANSIScreen
        switch await readReadyInputBox(io: io, generation: generation, chat: chat) {
        case .ready(let screen):
            before = screen
        case .retryWhenIdle:
            return .retryWhenIdle
        case .failed:
            if !Task.isCancelled, isOnStage() {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            }
            return .failed
        }
        do {
            guard isOnStage(), chat.conversationGeneration == generation else { throw CancellationError() }
            guard !session.agentKeys.isRunningQueuedWork, !isComposerSending, activity() == .idle else {
                return .retryWhenIdle
            }
            try await typeSwitchStep(
                io, .paste(command),
                whileShowing: { PreSendGate.check($0, program: .codex, activity: .idle) == .send })
            let checkTyped: @Sendable (ANSIScreen) -> Bool = { screen in
                guard case .text(let typed) = InputBoxStateDetector.detect(screen, program: .codex) else {
                    return false
                }
                return typed.trimmingCharacters(in: .whitespacesAndNewlines) == command
            }
            if io.typeWhileShowing == nil {
                var readyForEnter = false
                for _ in 0..<6 {
                    try await Task.sleep(for: .milliseconds(150))
                    let afterPaste = try await io.readScreen()
                    guard isOnStage(), chat.conversationGeneration == generation,
                        !session.agentKeys.isRunningQueuedWork, activity() == .idle
                    else {
                        throw CancellationError()
                    }
                    if checkTyped(afterPaste) {
                        readyForEnter = true
                        break
                    }
                    guard case .empty = InputBoxStateDetector.detect(afterPaste, program: .codex) else {
                        throw CancellationError()
                    }
                }
                guard readyForEnter else { throw CancellationError() }
            } else {
                try await Task.sleep(for: .milliseconds(150))
                guard isOnStage(), chat.conversationGeneration == generation,
                    !session.agentKeys.isRunningQueuedWork, activity() == .idle
                else {
                    throw CancellationError()
                }
            }
            try await typeSwitchStep(io, .keys(["enter"]), whileShowing: checkTyped)
            for _ in 0..<12 {
                try await Task.sleep(for: .milliseconds(250))
                let screen = try await io.readScreen()
                guard isOnStage(), chat.conversationGeneration == generation else { throw CancellationError() }
                switch CodexSessionScreen.switchOutcome(since: before, command: command, on: screen) {
                case .changed(let model, let effort):
                    return .applied((model: model, effort: effort))
                case .failed(let message):
                    permissionErrorMessage = message
                    UINotificationFeedbackGenerator().notificationOccurred(.error)
                    return .failed
                case nil:
                    break
                }
            }
        } catch {}
        if !Task.isCancelled, isOnStage() {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
        return .failed
    }

    private var switchQuestionShown: Binding<Bool> {
        Binding(get: { switchQuestion != nil }, set: { if !$0 { answerSwitch(false) } })
    }

    private func askSwitchQuestion(_ question: SwitchQuestion) async -> Bool {
        guard !Task.isCancelled, isOnStage() else { return false }
        let (answers, continuation) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let pending = question.answering(with: continuation)
        let questionID = pending.id
        switchQuestion = pending
        let watchdog = Task { @MainActor in
            let deadline = ContinuousClock.now + .seconds(60)
            while !Task.isCancelled {
                if !isOnStage() || ContinuousClock.now >= deadline {
                    answerSwitch(false, id: questionID)
                    return
                }
                try? await Task.sleep(for: .seconds(1))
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

    private func answerSwitch(_ yes: Bool, id: UUID? = nil) {
        guard let question = switchQuestion, id == nil || question.id == id else { return }
        switchQuestion = nil
        question.answer?.yield(yes)
        question.answer?.finish()
    }

    /// Chat's Stop: the program's Stop plan, in line with the Agent page's
    /// keys, as typed keys would arrive.
    private var stopInterrupt: AgentComposerInterrupt? {
        guard program != .amp else { return nil }
        return console.chatInterrupt(
            for: agent, program: program, keepingTo: session.corePin,
            context: stopContext, agentKeys: session.agentKeys,
            followThrough: program == .claude ? withdrawalFollowThrough : stopFollowThrough)
    }

    private var withdrawalFollowThrough: (@MainActor () -> ChatStopFollowThrough?)? {
        guard let chat else { return nil }
        let composer = composer
        let rules = sendRules
        return {
            guard let message = ClaudeStopWithdrawal.candidate(in: composer.messages) else { return nil }
            let withdrawal = ClaudeStopWithdrawal(text: rules.outgoingText(message.text), io: chat.screenIO)
            return {
                guard await withdrawal.clearReturnedPrompt() else { return nil }
                _ = await chat.readAgain(within: .seconds(2)) { chat.sendStatuses[message.id] == .recorded }
                chat.withdraw(message.id)
                composer.returnWithdrawnToDraft(message.id)
                return nil
            }
        }
    }

    /// Antigravity CLI's Stop also ends the commands the turn sent to the
    /// background, which its Esc leaves running (ADR 0024). When only
    /// Background Work keeps the Agent Working after its foreground turn
    /// already finished, there is no open foreground turn to place.
    private var stopFollowThrough: (@MainActor () -> ChatStopFollowThrough?)? {
        guard program == .agy, let chat else { return nil }
        let composer = composer
        return {
            guard chat.agent.status == .working else { return nil }
            guard
                let followThrough = AgyBackgroundTaskStop.followThrough(
                    reading: AgyBackgroundTaskStop.Transcript(chat: chat) {
                        ChatComposerEchoes.awaitsRecord(composer.messages, statuses: chat.sendStatuses)
                    },
                    io: chat.screenIO, mayContinue: { !composer.messages.contains { $0.state == .sending } })
            else { return nil }
            return {
                let notice = await followThrough()
                chat.noteAgyBackgroundWorkMayHaveChanged()
                return notice
            }
        }
    }

    /// What a Stop guard reads: the screen, then herdr's status.
    private var stopContext: @MainActor () async throws -> ChatStopContext {
        let readScreen = readAgentScreen
        let activity = agentActivity
        return {
            let screen = try await readScreen()
            return ChatStopContext(screen: screen, activity: activity())
        }
    }

    /// Whether a Blocked card takes the Composer's place
    /// (`BlockedCardStore.replacesComposer`), unless the Agent has left its
    /// Terminal (ADR 0032). No program is left there to show a dialog,
    /// though the store can keep the card it showed, or read an Antigravity
    /// CLI for its trust prompt as the departure clears its status.
    private var showsBlockedCard: Bool {
        showsChatInput && chat?.blocked.replacesComposer == true && chatDeparture == nil
    }

    /// A Blocked Agent's dialog, answered in the Composer's place, or a sign
    /// that Chat is reading it (`showsBlockedCard`).
    private var blockedCard: AnyView? {
        guard let chat, showsBlockedCard else { return nil }
        let actions = timelineActions
        return AnyView(
            BlockedCardView(
                store: chat.blocked,
                // Leaves the conversation room above, keyboard up or not;
                // the Background Work line comes out of the card's share.
                maxHeight: max(
                    120, (surfaceHeight - composerKeyboardLayout.contentInset) * 0.4 - backgroundWorkHeight),
                openTerminal: { showAgentTerminal() })
                // The paths a question names open as a message's do.
                .environment(\.chatFileOpener, actions.offersFiles ? actions.previewFile : nil)
                .environment(\.chatImageOpener, cardImageOpener(actions)))
    }

    /// Opens an image or video a Blocked card's question names. A video goes
    /// to the Files preview, as it does from a Chat row.
    private func cardImageOpener(_ actions: ChatTimelineActions) -> ChatImageOpener? {
        guard actions.offersFiles, let previewFile = actions.previewFile else { return nil }
        return ChatImageOpener { path, title in previewFile(path, title) }
    }

    // MARK: Background Work

    /// Claude Code's Subagents and Workflows, over the Composer while the
    /// conversation shows. Always present, so its measured height drops to
    /// zero with the last row.
    private var backgroundWorkStrip: some View {
        VStack(spacing: 0) {
            if let chat, presentation == .timeline {
                BackgroundWorkInset(
                    chat: chat,
                    isHostConnected: isHostConnected,
                    isCondensed: condensesBackgroundWork,
                    isFolded: foldsBackgroundWork,
                    toggleFold: { foldsBackgroundWork.toggle() },
                    openSwarm: { isShowingSwarm = true },
                    isStepsFolded: foldsSteps,
                    toggleStepsFold: { foldsSteps.toggle() },
                    openSteps: { isShowingSteps = true }
                ) { focus in
                    backgroundWorkFocus = focus
                    isShowingBackgroundWork = true
                }
            }
        }
        .frame(maxWidth: ChatTimelineMetrics.maximumContentWidth)
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { backgroundWorkHeight = $0 }
    }

    /// One line while the Composer is open or a Blocked card stands in its
    /// place: the Composer's own fold, inverted, from what this surface
    /// holds. Focus always moves the keyboard presentation off `.hidden`.
    /// A Composer that opens on a hardware keyboard is open from the first
    /// frame, as one that inherits a handoff is.
    private var condensesBackgroundWork: Bool {
        !AgentComposerCollapse.isCollapsed(
            isEnabled: true,
            isInputFocused: false,
            keyboardPresentation: composerKeyboardPresentation,
            inheritsKeyboard: keyboardHandoff.mode(for: agent.id) != nil
                || (isOpening && keyboardHandoff.opensFocused),
            hasInputReplacement: showsBlockedCard || composer.voice.showsRecorder,
            keyboardIsLeaving: keyboardIsLeaving)
    }

    private var keyboardLift: CGFloat {
        keyboardInset.keyboardLift(
            restingInset: composerKeyboardLayout.contentInset,
            isEnabled: composerKeyboardPresentation != .tools)
    }

    private var keyboardIsLeaving: Bool {
        composerKeyboardPresentation == .hidden && keyboardInset.keyboardRideTarget > 0
    }

    private var isHostConnected: Bool {
        console.hostStatuses[agent.hostID] == .connected
    }

    private var composerActions: AgentComposerActions {
        let removesSavedChat = console.isSavedChat(agent.id)
        let offers = AgentDetailMenuOffers(
            capabilities: console.capabilities(for: agent.hostID), workspaceID: agent.agent.workspaceID,
            removesSavedChat: removesSavedChat)
        return AgentComposerActions(
            canBegin: session.staging.canBegin,
            attachLinkCount: 0,
            addImage: offers.attachments && program != .amp ? { sharedModals.isSelectingPhoto = true } : nil,
            pasteImage: offers.attachments && program != .amp
                ? { session.pasteClipboard() } : nil,
            takePhoto: offers.attachments && program != .amp && ComposerCamera.isAvailable
                ? { sharedModals.isTakingPhoto = true } : nil,
            addFile: offers.attachments && program != .amp ? { sharedModals.isSelectingFile = true } : nil,
            showAttachLinks: {},
            openTerminal: nil,
            isOpeningTerminal: false,
            showChanges: showChanges,
            startAgent: offers.newAgent ? { sharedModals.isStartingAgent = true } : nil,
            manageSnippets: { sharedModals.isManagingSnippets = true },
            showSkills: skills != nil ? { sharedModals.isShowingSkillsPicker = true } : nil,
            showWorktreeDetails: nil,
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
            backToConsole: { backToConsole() },
            showAgentTerminal: { showAgentTerminal() },
            closeConfirmation: offers.close
                ? AgentCloseConfirmation(
                    title: title,
                    isPresented: $isConfirmingClose,
                    request: closeRequest,
                    workspace: liveAgent.workspaceLabel,
                    removeSavedChat: { if console.removeSavedChat(liveAgent) { onClosed() } },
                    closeAgent: { Task { await performClose() } })
                : nil,
            removesSavedChat: removesSavedChat)
    }

    /// The More menu's Back to Console: the sidebar beside a detail that
    /// stands next to its list, the list otherwise.
    private func backToConsole() {
        if let revealDetailSidebar { revealDetailSidebar() } else { dismiss() }
    }

    private var agentSwitcher: TerminalAgentSwitcher {
        let items = PerfTrace.span("switcher.items") {
            TerminalAgentSwitcherItem.items(
                for: console.chatDisplayAgents, onHosts: hostFilter, showing: agent.id,
                pins: console.pins,
                layout: { console.rowLayout(for: $0) })
        }
        return TerminalAgentSwitcher(
            items: items,
            selectedID: agent.id,
            onSelect: switchToAgent,
            onTogglePin: { id in
                console.togglePin(hostID: id.hostID, paneID: id.paneID)
            })
    }

    // MARK: Keyboard

    private var composerKeyboardLayout: AgentComposerKeyboardLayout {
        AgentComposerKeyboardLayout(
            currentHeight: keyboardInset.height,
            lastPresentedHeight: keyboardInset.lastPresentedHeight,
            presentation: composerKeyboardPresentation,
            softwareKeyboardDismissed: keyboardInset.releasesLastPresentedHeight)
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

    /// Chat types only through its Composer, so a raised keyboard is the
    /// software one.
    private var keyboardIsUp: Bool { keyboardInset.isKeyboardShown }

    /// The terminal takes over in place with the keyboard as Chat leaves it.
    private func showAgentTerminal() {
        cancelCheckAgain()
        composer.setCommandMode(false)
        if keyboardIsUp { keyboardHandoff.arm(for: agent.id, mode: .text) }
        selectSurface(.terminal)
    }

    /// The selection change rebuilds the detail; the next Agent's surface
    /// claims the keyboard as it comes up.
    private func switchToAgent(_ id: ConsoleAgent.ID) {
        guard id != agent.id else { return }
        if keyboardIsUp { keyboardHandoff.arm(for: id, mode: .text) }
        onSwitch(id)
    }

    private func armShellTerminalKeyboardHandoff(_ carriesKeyboard: Bool) {
        if carriesKeyboard {
            keyboardHandoff.armShellTerminal()
        } else {
            keyboardHandoff.cancelShellTerminal()
        }
    }

    private func openTerminalOverview() {
        terminalOverviewCarriesKeyboard = keyboardIsUp
        composerKeyboardDismissRequest += 1
        isShowingTerminalOverview = true
    }

    private func pickFromTerminalOverview(_ pick: TerminalOverviewPick) {
        guard let workspaceDrawer else { return }
        let carriesKeyboard = terminalOverviewCarriesKeyboard
        switch pick {
        case .terminal(let target):
            if let agentID = target.agentID {
                if carriesKeyboard, agentID != agent.id { keyboardHandoff.arm(for: agentID, mode: .text) }
            } else {
                armShellTerminalKeyboardHandoff(carriesKeyboard)
            }
            workspaceDrawer.onSelect(target)
        case .newTerminal:
            guard let onNewTerminal = workspaceDrawer.onNewTerminal else { return }
            armShellTerminalKeyboardHandoff(carriesKeyboard)
            onNewTerminal()
        }
    }

    // MARK: Chrome

    /// The status bar height of the window this view is in.
    private var statusBarInset: CGFloat {
        (sceneWindow?.window ?? mountedWindow.window)?.safeAreaInsets.top ?? 0
    }

    private var topInset: CGFloat {
        max(statusBarInset, topChromeInset, windowControlsHeight)
    }

    /// At the same height as the terminal's, so swapping surfaces leaves
    /// the header's controls in place.
    private var backHeaderTop: CGFloat {
        AgentDetailHeader.top(outputTop: topInset, barRow: barRow)
    }

    private var headerSharesBar: Bool { AgentDetailHeader.levelsWithBar(barRow) }

    private var headerControlPlacement: AgentDetailHeaderControlPlacement {
        AgentDetailHeaderControlPlacement(
            headerSharesBar: headerSharesBar, usesVerticalToolbar: usesVerticalToolbar)
    }

    private var terminalSurfaceSwitch: AgentDetailSurfaceSwitch {
        AgentDetailSurfaceSwitch(current: .chat) { _ in showAgentTerminal() }
    }

    private var backHeaderActions: [AgentDetailHeaderAction] {
        var actions: [AgentDetailHeaderAction] = []
        if workspaceDrawer != nil {
            actions.append(AgentDetailHeaderAction(
                id: "terminals", title: "Terminals", systemImage: "apple.terminal.on.rectangle",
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
                composerKeyboardDismissRequest += 1
                showFiles()
            })
        }
        if let portPreview, portPreview.isOffered {
            actions.append(AgentDetailHeaderAction(id: "ports", title: "Ports", systemImage: PortPreviewCopy.symbol) {
                composerKeyboardDismissRequest += 1
                portPreview.showPorts()
            })
        }
        if console.offersTitleRename(for: agent) {
            actions.append(AgentDetailHeaderAction(id: "rename", title: "Rename", systemImage: "pencil") {
                sharedModals.titleRename = console.titleRenameStore(for: liveAgent)
            })
        }
        if console.offersHandOff(for: agent) {
            actions.append(AgentDetailHeaderAction(id: "hand-off", title: "Hand Off", systemImage: HandOffCopy.symbol) {
                sharedModals.handOffRequest = HandOffRequest(source: liveAgent)
            })
        }
        let offers = AgentDetailMenuOffers(
            capabilities: console.capabilities(for: agent.hostID), workspaceID: agent.agent.workspaceID,
            removesSavedChat: console.isSavedChat(agent.id))
        if console.capabilities(for: agent.hostID).renamesExistingTabs, !console.isSavedChat(agent.id) {
            actions.append(AgentDetailHeaderAction(
                id: "rename-tab", title: "Rename Tab", systemImage: "rectangle.and.pencil.and.ellipsis"
            ) {
                let current = liveAgent
                sharedModals.tabRename = TabRenameRequest(hostID: current.hostID, tabID: current.agent.tabID,
                                                          label: current.tabLabel ?? "", instance: session.corePin.joined)
            })
        }
        if offers.movePane {
            actions.append(AgentDetailHeaderAction(id: "move-pane", title: "Move to Workspace", systemImage: MovePaneCopy.symbol) {
                sharedModals.movePaneRequest = MovePaneRequest(agent: liveAgent, instance: session.corePin.joined)
            })
        }
        if offers.copyPaneID, let paneID = console.capabilities(for: agent.hostID).copyablePaneID(agent.agent.paneID) {
            actions.append(AgentDetailHeaderAction(
                id: "copy-pane-id", title: "Copy Pane ID", systemImage: PaneIDCopy.symbol, subtitle: paneID
            ) {
                PaneIDCopy.copy(paneID)
            })
        }
        if let sessionID = chatSessionID {
            actions.append(AgentDetailHeaderAction(
                id: "copy-session-id", title: "Copy Session ID", systemImage: PaneIDCopy.symbol, subtitle: sessionID
            ) {
                UIPasteboard.general.string = sessionID
            })
        }
        return actions
    }

    private var chatSessionID: String? {
        guard let id = chat?.droidSessionID, !id.isEmpty else { return nil }
        return id
    }

    private var title: String {
        AgentTerminalView.displayTitle(for: agent)
    }

    private func performClose() async {
        await closer.confirmClose()
        switch closer.state {
        case .closed:
            onClosed()
        case .failed(let message):
            sharedModals.closeErrorMessage = message
        case .idle, .closing:
            break
        }
    }
}

/// Scroll-driven visibility flags for the floating Jump & Collapse controls,
/// kept in their own observable box so scrolling never invalidates
/// `AgentChatSurfaceView.body`.
@MainActor
@Observable
private final class ChatFloatingControlsState {
    var isFollowing = true
    var canJumpToPreviousMessage = false
    var canCollapseTrajectory = false
    var pinnedPrompt: ChatPinnedPrompt?
}

private struct ChatPinnedPromptOverlay: View {
    let controls: ChatFloatingControlsState
    let showsTimeline: Bool
    let trailingReserve: CGFloat
    let textSize: DynamicTypeSize
    let font: ChatFontOption
    let jump: (ChatRowID) -> Void

    var body: some View {
        ChatPinnedPromptBand(
            prompt: showsTimeline ? controls.pinnedPrompt : nil,
            trailingReserve: trailingReserve,
            textSize: textSize,
            font: font,
            jump: jump)
    }
}

/// Memoizes marked `ChatEntry` overlays (`BlockedHistory` + `ChatToolOutputs`)
/// across `timelineFeed` updates so signal-only or pending-echo-only ticks skip
/// O(N) entry marking and O(N) `ChatTimelineInput` equality on `@MainActor`.
@MainActor
private final class ShellCommandBaseline {
    var count = 0
}

@MainActor
private final class ChatTimelineEntriesMemo {
    private struct Key: Equatable {
        var generation: Int
        var revision: Int
        var history: BlockedHistory
        var outputs: ChatToolOutputs
        var shellCommands: ChatShellCommandHistory
    }

    private var lastKey: Key?
    private var lastEntries: [ChatEntry] = []
    private var lastTurns: [ChatTurn] = []
    private var entriesRevision = 0

    func resolve(
        generation: Int,
        revision: Int,
        history: BlockedHistory,
        outputs: ChatToolOutputs,
        shellCommands: ChatShellCommandHistory,
        rawEntries: [ChatEntry],
        rawTurns: [ChatTurn]
    ) -> (entries: [ChatEntry], turns: [ChatTurn], entriesRevision: Int) {
        let key = Key(
            generation: generation, revision: revision, history: history,
            outputs: outputs, shellCommands: shellCommands)
        if lastKey == key, lastEntries.count == rawEntries.count + shellCommands.records.count {
            return (lastEntries, lastTurns, entriesRevision)
        }
        entriesRevision &+= 1
        let marked = outputs.marking(history.marking(rawEntries))
        let merged = shellCommands.merging(into: marked, turns: rawTurns)
        lastKey = key
        lastEntries = merged.entries
        lastTurns = merged.turns
        return (merged.entries, merged.turns, entriesRevision)
    }
}

private struct HeaderModelChoiceKey: Equatable, Sendable {
    var id: String
    var title: String
}

private struct HeaderChromeKey: Equatable, Sendable {
    var title: AgentDetailHeaderTitle
    var program: ChatProgram
    var paletteBackground: Color
    var paletteForeground: Color
    var paletteAccent: Color
    var paletteSuccess: Color
    var isExpanded: Bool
    var showsBackButton: Bool
    var usesVerticalToolbar: Bool
    var headerSharesBar: Bool
    var backHeaderTop: CGFloat
    var status: AgentDetailHeaderStatus?
    var headerModel: String?
    var headerEffort: String?
    var hasQueuedModelOrEffort: Bool
    var isModelControlsEnabled: Bool
    var modelChoices: [HeaderModelChoiceKey]
    var effortChoices: [String]
    var selectedModelID: String
    var hasWorkspaceDrawer: Bool
    var hasChanges: Bool
    var hasFiles: Bool
    var offersPorts: Bool
    var offersTitleRename: Bool
    var offersHandOff: Bool
    var capabilities: HostCapabilities
    var isSavedChat: Bool
    var agentWorkspaceID: String
    var agentTabID: String
    var agentPaneID: String
    var agentTabLabel: String?
    var isConfirmingClose: Bool
    var closeRequest: AgentCloseRequest
}

private struct ComposerChromeKey: Equatable, Sendable {
    var agent: ConsoleAgent
    var program: ChatProgram
    var chromeColorScheme: ColorScheme
    var availableToolsHeight: CGFloat
    var canBeginStaging: Bool
    var hasChanges: Bool
    var hasSkills: Bool
    var commands: [ChatCommand]
    var capabilities: HostCapabilities
    var sessionSettings: AgentSessionSettings?
    var isSessionControlsEnabled: Bool
    var switchingSettingRaw: Int?
    var allowsBypassPermissions: Bool
    var agyModelsCount: Int
    var codexChoicesCount: Int
    var showsBlockedCard: Bool
    var blockedAllowance: CGFloat
    var keyboardPresentation: AgentComposerKeyboardPresentation
    var focusRequest: Int
    var keyboardDismissRequest: Int
    var keyboardIsLeaving: Bool
    var supportsCommandMode: Bool
}

private struct ChatFloatingTimelineControlsOverlay: View {
    let controls: ChatFloatingControlsState
    let timeline: ChatTimelineModel
    let chat: AgentChatStore?
    let showsTimeline: Bool
    let isHoldingTopJump: Bool
    let onCollapseHeightChange: (CGFloat) -> Void
    let onArtifactHeightChange: (CGFloat) -> Void
    let collapse: () -> Void
    let openArtifacts: () -> Void
    let jumpPrevious: () -> Void
    let jumpTop: () -> Void
    let jumpTopHoldingChanged: (Bool) -> Void
    let jumpNext: () -> Void
    let jumpLatest: () -> Void

    var body: some View {
        let isReady = timeline.state.isReady
        HStack(alignment: .bottom, spacing: 0) {
            Spacer(minLength: 0)
            ChatCollapseTrajectoryButton(
                isVisible: showsTimeline && isReady && controls.canCollapseTrajectory,
                action: collapse)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onCollapseHeightChange($0) }
            ChatFloatingArtifactsControl(
                chat: chat,
                isVisible: showsTimeline && isReady,
                onClearanceChange: onArtifactHeightChange,
                open: openArtifacts)
            ChatMessageJumpControl(
                showsPrevious: showsTimeline && isReady
                    && (controls.canJumpToPreviousMessage || isHoldingTopJump),
                showsLatest: showsTimeline && isReady && !controls.isFollowing,
                jumpPrevious: jumpPrevious,
                jumpTop: jumpTop,
                jumpTopHoldingChanged: jumpTopHoldingChanged,
                jumpNext: jumpNext,
                jumpLatest: jumpLatest)
        }
        .padding(.leading, ChatTimelineMetrics.horizontalPadding)
        .padding(.trailing, max(0, ChatTimelineMetrics.horizontalPadding - ChatMessageJumpControl.hitInset))
        .frame(maxWidth: ChatTimelineMetrics.maximumContentWidth)
        .frame(maxWidth: .infinity)
    }
}

private struct ComposerDraftWatch: ViewModifier {
    let chat: AgentChatStore?
    let composer: AgentComposerStore
    let skills: SkillsPaneStore?

    func body(content: Content) -> some View {
        content
            .onChange(of: composer.composedDraft) { _, draft in
                chat?.draftDidChange(to: draft)
            }
            .onChange(of: composer.draft.hasPrefix("/"), initial: true) { _, opensMenu in
                guard opensMenu, !composer.isCommandMode, let skills else { return }
                Task { await skills.loadIfNeeded() }
            }
    }
}

private struct ComposerFollowWatch: ViewModifier {
    let chat: AgentChatStore?
    let composer: AgentComposerStore

    func body(content: Content) -> some View {
        content.onChange(of: chat?.followGeneration, initial: true) { _, generation in
            guard let generation else { return }
            composer.conversationDidChange(to: generation)
        }
    }
}

private struct SideNoteNoticeWatch: ViewModifier {
    let chat: AgentChatStore?
    let composer: AgentComposerStore

    func body(content: Content) -> some View {
        content.onChange(of: chat?.sideNote?.note == nil) { _, isGone in
            guard isGone else { return }
            composer.endNotice(.inputNotReady(AgyInputBoxDetector.surveyHold))
        }
    }
}

/// Reads the Background Work itself, so a change redraws the strip, not the
/// whole surface.
private struct BackgroundWorkInset: View {
    let chat: AgentChatStore
    let isHostConnected: Bool
    let isCondensed: Bool
    let isFolded: Bool
    let toggleFold: () -> Void
    let openSwarm: () -> Void
    let isStepsFolded: Bool
    let toggleStepsFold: () -> Void
    let openSteps: () -> Void
    let open: (String?) -> Void

    var body: some View {
        let work = chat.backgroundWork
        let transcript = chat.conversation.transcript
        let showsFinished = work.showsFinishedInStrip(
            agentStatus: chat.agent.status,
            isHostConnected: isHostConnected,
            turns: transcript.turns)
        let visibleSteps: ChatStepList? = transcript.steps.flatMap { steps in
            steps.showsInStrip(
                latestPromptOffset: transcript.latestPromptOffset,
                showsFinished: showsFinished,
                hasRunningBackgroundWork: work.hasUnfinished
            ) ? steps : nil
        }
        let isStepsRunning = isHostConnected && work.isLive && (chat.agent.status == .working || work.hasUnfinished)
        ChatBackgroundWorkStrip(
            work: work,
            isHostConnected: isHostConnected,
            isCondensed: isCondensed,
            showsFinishedWork: showsFinished,
            isFolded: isFolded,
            toggleFold: toggleFold,
            open: open,
            swarm: chat.agySwarm,
            openSwarm: openSwarm,
            steps: visibleSteps,
            isStepsRunning: isStepsRunning,
            isStepsFolded: isStepsFolded,
            toggleStepsFold: toggleStepsFold,
            openSteps: openSteps,
            sideNote: chat.sideNote?.note,
            isAnsweringSideNote: chat.sideNote?.isPressing ?? false,
            answerSideNote: { [chat] choice in Task { await chat.sideNote?.press(choice) } })
    }
}

/// The conversation's way out at the bottom of the screen, as the background
/// of the Composer's layer. Rows pass beneath the Composer's glass and fade
/// into the theme's background as they near the screen's edge: nothing shows
/// where there are no rows, and no line where they stop. Below the Composer
/// it is that background down past the screen's edge, however far a keyboard
/// has raised the Composer. It takes its place and height from the layer it
/// backs, not from a measurement of it, so it cannot fall a frame behind
/// and leave the bottom of the screen bare while the chrome changes height.
private struct ChatBottomFade: View {
    let color: Color

    /// How much of the background covers rows at the Composer's bottom edge
    /// and below it.
    private static let floor: Double = 0.9
    /// How much covers them near the Composer's middle. Under half the floor,
    /// so rows keep most of their strength behind the input.
    private static let middle: Double = 0.36
    /// Further than any keyboard lifts the Composer; the window clips the rest.
    private static let tail: CGFloat = 1200

    var body: some View {
        LinearGradient(
            stops: [
                .init(color: color.opacity(0), location: 0),
                .init(color: color.opacity(Self.middle), location: 0.45),
                .init(color: color.opacity(Self.floor), location: 1),
            ],
            startPoint: .top, endPoint: .bottom)
        .overlay(alignment: .bottom) {
            color.opacity(Self.floor)
                .frame(height: Self.tail)
                .alignmentGuide(.bottom) { $0[.top] }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The list's soft edge under the chrome over its top: rows passing beneath
/// the status bar or the header's controls soften behind a thin material
/// rather than vanish. At full strength for `solid` from the screen's top,
/// then fading out across the rest of `height`.
private struct ChatScrollEdgeEffect: View {
    let controls: ChatFloatingControlsState
    let showsTimeline: Bool
    let height: CGFloat
    let solid: CGFloat
    let bandTop: CGFloat
    /// How much of the material shows at full strength: rows stay visible
    /// through it, softened rather than hidden.
    var strength: Double = 0.6
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let reachesBand = showsTimeline && controls.pinnedPrompt != nil
        Rectangle()
            .fill(.ultraThinMaterial)
            .mask(alignment: .top) {
                VStack(spacing: 0) {
                    Rectangle()
                        .fill(.black.opacity(strength))
                        .frame(height: reachesBand ? bandTop : min(solid, height))
                    LinearGradient(
                        colors: [.black.opacity(strength), .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: reachesBand ? 0 : max(0, height - solid))
                    Spacer(minLength: 0)
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: reachesBand)
            }
            .frame(height: max(height, bandTop), alignment: .top)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}



/// Claude Code's "Switch model?" dialog as the screen shows it (2.1.319).
private struct SwitchQuestion: Equatable, Sendable {
    let id = UUID()
    let title: String
    let detail: String
    let yes: String
    let yesIsFocused: Bool
    var answer: AsyncStream<Bool>.Continuation?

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

    static func == (a: SwitchQuestion, b: SwitchQuestion) -> Bool {
        (a.title, a.detail, a.yes, a.yesIsFocused) == (b.title, b.detail, b.yes, b.yesIsFocused)
    }

    func answering(with continuation: AsyncStream<Bool>.Continuation) -> SwitchQuestion {
        var copy = self
        copy.answer = continuation
        return copy
    }
}
