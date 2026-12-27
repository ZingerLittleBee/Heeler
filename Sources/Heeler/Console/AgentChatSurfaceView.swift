import SwiftUI
import UIKit
import HeelerExtensionCore
import HeelerCore
import HeelerChatCore
import HeelerTransport
import HeelerDomain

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
    private let showChanges: (() -> Void)?
    /// Opens Files over this screen; nil hides the menu entry.
    private let showFiles: (() -> Void)?
    private let showFolder: ((String) -> Void)?
    private let workspaceDrawer: WorkspaceTerminalDrawer?
    /// Swaps the detail back to the Agent terminal.
    private let selectSurface: (AgentDetailSurface) -> Void

    @State private var fallbackTimeline = ChatTimelineModel()
    private var activeTimeline: ChatTimelineModel { chat?.timeline ?? fallbackTimeline }
    @State private var skillsStore: SkillsPaneStore?
    @State private var closer: ClosePaneStore
    @State private var presentationModel = AgentChatSurfacePresentationModel()
    @State private var floatingControls = ChatFloatingControlsState()
    @State private var entriesMemo = ChatTimelineEntriesMemo()
    @State private var pinnedPromptHeight: CGFloat = 0
    @State private var bottomEdge = ChatTimelineBottomEdge()
    @State private var surfaceHeight: CGFloat = 0
    @State private var conversationRoom = ConversationRoom.ample
    @State private var suggestionsCoverHeader = false
    @FocusState private var isRevisionFocused: Bool
    @State private var sideChatFullWidth: CGFloat = 0
    @State private var collapseControlHeight: CGFloat = 0
    @State private var artifactControlHeight: CGFloat = 0
    private var switchingSetting: AgentSettingOverrides.Setting? {
        get { session.settingOverrides.switchingSetting }
        nonmutating set { session.settingOverrides.switchingSetting = newValue }
    }
    private var isSwitchingSetting: Bool {
        switchingSetting != nil || session.settingOverrides.isSwitchingConversation
    }
    private var codexModelCatalog: CodexModelCatalog { chat?.codexModelCatalog ?? .fallback }
    @State private var backgroundWorkHeight: CGFloat = 0
    @State private var afterAnswerTask: Task<Void, Never>?
    @State private var mountedWindow = WindowReference()
    @State private var windowControlsHeight: CGFloat = 0
    @State private var sideSafeArea = EdgeInsets()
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
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @Environment(\.sceneWindow) private var sceneWindow
    @Environment(\.detailCrossfade) private var detailCrossfade
    @Environment(\.consoleHostFilter) private var hostFilter
    @Environment(\.showsDetailBackButton) private var showsBackButton
    @Environment(\.usesVerticalToolbar) private var usesVerticalToolbar
    @Environment(\.detailTopChromeInset) private var topChromeInset
    @Environment(\.detailBarRow) private var barRow
    @Environment(\.detailSurfaceEdges) private var surfaceEdges
    @Environment(\.showsDetailSidebarToggle) private var showsSidebarToggle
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
        showChanges: (() -> Void)?,
        showFiles: (() -> Void)? = nil,
        showFolder: ((String) -> Void)? = nil,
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
        self.showChanges = showChanges
        self.showFiles = showFiles
        self.showFolder = showFolder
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
            presentationModel.switchQuestion?.title ?? "", isPresented: switchQuestionShown, titleVisibility: .visible,
            presenting: presentationModel.switchQuestion
        ) { question in
            Button(question.yes) { answerSwitch(true) }
            Button("No, go back", role: .cancel) { answerSwitch(false) }
        } message: { question in
            Text(verbatim: question.detail)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { surfaceHeight = $0 }
        .onGeometryChange(for: EdgeInsets.self) {
            EdgeInsets(top: 0, leading: $0.safeAreaInsets.leading, bottom: 0, trailing: $0.safeAreaInsets.trailing)
        } action: {
            sideSafeArea = $0
        }
        // Keyboard avoidance is `TerminalKeyboardInset`'s, as on the
        // terminal, so swapping surfaces never changes the proposal.
        .ignoresSafeArea(.keyboard, edges: .bottom)
        // Registered so the Composer's ⌘↩ has a surface to belong to; ⌘E
        // has nothing to toggle here.
        .modifier(ConsoleTerminalCommandRegistration(
            agentID: agent.id,
            isFocused: false,
            isPresenting: presentationModel.isPresentingModal(
                certRenewalPendingManualPaste: certRenewal.pendingManualPaste != nil),
            isOnStage: { @MainActor in isOnStage() },
            toggleInputMode: nil,
            inputMode: .composer))
        .task { composer.open() }
        .sheet(item: $presentationModel.openCodeEditFlow) { flow in
            OpenCodePluginEditSheet(flow: flow)
        }
    }

    private var presentedSurface: some View {
        lifecycleSurface
        .modifier(AgentSurfaceSheetsModifier(
            modals: $presentationModel.sharedModals,
            agent: agent,
            console: console,
            terminal: terminal,
            hosts: hosts,
            session: session,
            skills: skills,
            onInsertSkill: { composer.insertIntoDraft($0.chatInsertionText) },
            onInsertSnippet: {
                session.composer(for: presentationModel.sharedModals.draftKind).insertIntoDraft($0.body)
            },
            onSwitchAgent: { switchToAgent($0) },
            onDismissCloseFailure: { closer.dismissFailure() }))
        .sheet(isPresented: $presentationModel.isShowingBackgroundWork) {
            if let chat {
                ConsoleSheetContent(ConsoleSheetPresentation(horizontalSizeClass: horizontalSizeClass)) {
                    ChatBackgroundWorkSheet(
                        chat: chat, isHostConnected: isHostConnected, focus: presentationModel.backgroundWorkFocus,
                        sheetPresentation: $0)
                }
            }
        }
        .sheet(item: $presentationModel.previewedImage) { image in
            ChatPanelImagePreview(
                image: image, loadImage: timelineActions.loadImage,
                onDone: { presentationModel.previewedImage = nil })
                .ignoresSafeArea()
        }
        .sheet(isPresented: $presentationModel.isShowingSteps) {
            if let chat {
                ConsoleSheetContent(ConsoleSheetPresentation(horizontalSizeClass: horizontalSizeClass)) {
                    ChatStepsSheet(chat: chat, sheetPresentation: $0)
                }
            }
        }
        .sheet(isPresented: $presentationModel.isShowingArtifacts) {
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
                            presentationModel.composerKeyboardDismissRequest += 1
                            if portPreview.open(url) { return }
                        }
                        openURL(url)
                    },
                    onInsertPath: { path in
                        composer.insertIntoDraft(path)
                    },
                    onJumpToEntry: { entryID in
                        presentationModel.requestJumpToEntry(entryID)
                    },
                    onLoadOlder: chat.canLoadOlder ? { chat.loadOlder() } : nil
                )
            }
        }
        .sheet(isPresented: $presentationModel.isChoosingConversation) {
            if let chat {
                ChatCandidatePickerView(chat: chat, corePin: session.corePin)
            }
        }
        .sheet(
            isPresented: $presentationModel.isShowingTimelineStatus,
            onDismiss: { presentationModel.timelineStatusDidDismiss() }
        ) {
            timelineStatusSheet
        }
        .onChange(of: timelineStatus) { _, status in
            presentationModel.timelineStatusDidChange(to: status)
        }
        .sheet(item: $presentationModel.conversationSwitch) { request in
            if let chat {
                ChatConversationSwitchSheet(
                    chat: chat, program: ResumableProgram(program), corePin: session.corePin, query: request.query,
                    blockReason: { switchRefusal },
                    holder: { switchHolder(of: $0) },
                    openAgent: { switchToAgent($0) },
                    perform: { await switchConversation($0) })
            }
        }
        .fullScreenCover(item: shownFilePreview) { preview in
            filePreview(preview)
        }
        .workspaceTerminalOverview(
            isPresented: $presentationModel.isShowingTerminalOverview, scope: .agents, drawer: workspaceDrawer,
            screenColors: terminal.themes.selection(for: themeAppearance).screenColors(for: themeAppearance),
            onPick: pickFromTerminalOverview)
        .alert("Couldn't Change Setting", isPresented: Binding(
            get: { presentationModel.permissionErrorMessage != nil },
            set: { if !$0 { presentationModel.permissionErrorMessage = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(presentationModel.permissionErrorMessage ?? "")
        }
        .sshCertificateRenewalSheets(controller: certRenewal)
    }

    private var shownFilePreview: Binding<HostFilePreview?> {
        Binding(
            get: { presentationModel.previewedFile.flatMap { $0.isReadyToShow ? $0 : nil } },
            set: { presentationModel.previewedFile = $0 })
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
            presentationModel.previewedFile = nil
        }
        return HostFilePreviewView(
            preview: preview,
            insertPath: showFiles != nil && showsChatInput && !console.isSavedChat(agent.id) ? insert : nil
        )
            .onDisappear { preview.discard() }
    }

    private func watchStageExit() {
        let chat = chat
        let viewerID = presentationModel.viewerID
        let composer = composer
        let sideQuestion = session.sideQuestion
        let overrides = session.settingOverrides
        presentationModel.watchStageExit(isOnStage: isOnStage) {
            chat?.hide(presentationModel.viewerID)
            composer.voice.composerDidLeaveScreen()
            sideQuestion.voice.composerDidLeaveScreen()
            overrides.clearPendingModelAndEffort()
            composer.setCommandMode(false)
            composer.settleRecipient()
            foldSwarm()
        }
    }

    private var lifecycleSurface: some View {
        MainActorContent { chatSurface }
        .wearsTheme(themeColors)
        .onAppear {
            presentationModel.isOpening = false
            closer.didReturnToScreen()
            presentationModel.cancelStageExit()
            if isOnStage() {
                prepareComposerKeyboardPresentation(presentationModel.composerKeyboardPresentation)
                chat?.show(presentationModel.viewerID)
                if session.settingOverrides.hasPendingModelOrEffort {
                    schedulePendingSettingsFlush()
                }
            }
            if presentation != .timeline { detailCrossfade?.contentDidAppear() }
        }
        .onDisappear {
            afterAnswerTask?.cancel()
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
                turnsRevision: feed.turnsRevision,
                history: feed.history,
                outputs: feed.outputs,
                shellCommands: feed.shellCommands,
                rawEntries: transcript?.entries ?? [],
                rawTurns: chat?.timelineTurns ?? [])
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
            if messages.contains(where: { !earlier.contains($0.id) }) { presentationModel.followRequest += 1 }
        }
        .modifier(ComposerDraftWatch(chat: chat, composer: composer, skills: skills))
        .onChange(of: chat.map(ObjectIdentifier.init)) {
            ChatStageEntry.chatDidChange(to: chat, viewer: presentationModel.viewerID, isOnStage: isOnStage())
            // A wait after a disappear holds the Chat it began with, so it
            // would hide only the ended one and leave this one reading.
            if presentationModel.hasActiveStageExit { watchStageExit() }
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
            presentationModel.welcomeModel = nil
            presentationModel.welcomeEffort = nil
            if previous != generation {
                cancelPendingSettingsWatcher()
                session.settingOverrides.clearPendingModelAndEffort()
            }
        }
        .modifier(ComposerFollowWatch(chat: chat, composer: composer))
        .modifier(SideNoteNoticeWatch(chat: chat, composer: composer))
        .modifier(
            SwarmComposerWatch(
                chat: chat, composer: composer,
                holdsInput: showsBlockedCard || keyboardIsUp || sideChatCoversComposer
                    || presentationModel.composerKeyboardPresentation == .tools
                    || presentationModel.isPresentingModal(
                        certRenewalPendingManualPaste: certRenewal.pendingManualPaste != nil),
                isTyping: presentationModel.composerKeyboardPresentation == .system,
                didSend: { chatDidSend($0) },
                didCheckSend: { settleSwarmRoom() }))
        .onChange(of: chat?.sendStatuses, initial: true) { _, statuses in
            guard let statuses else { return }
            composer.settleUnknownOutcomes(recorded: Set(statuses.filter { $0.value == .recorded }.keys))
        }
        .onChange(of: chat?.observedSideQuestionMessages) { _, observed in
            guard let observed, !observed.isEmpty else { return }
            composer.settleUnknownOutcomes(recorded: observed)
        }
        .onChange(of: presentationModel.conversationSwitch != nil) { _, isSwitching in
            if isSwitching { whatsNew?.chatResumeTipDidFinish() }
        }
        .onChange(of: showsBlockedCard || showsMemberCard) { _, isReplaced in
            if isReplaced {
                composer.voice.cancel()
                composer.setCommandMode(false)
            } else if presentationModel.memberCardTookKeyboard {
                presentationModel.memberCardTookKeyboard = false
                if showsChatInput, isOnStage() { presentationModel.composerFocusRequest += 1 }
            }
            guard isReplaced, presentationModel.composerKeyboardPresentation == .tools else { return }
            prepareComposerKeyboardPresentation(.hidden)
            presentationModel.composerKeyboardPresentation = .hidden
        }
        .onChange(of: chat?.blocked.confirmedAnswerCount) { old, new in
            guard let old, let new, new > old else { return }
            applyAfterAnswerMode()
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
                presentationModel.previewPace.reset()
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
        guard let line = statusLine else { return nil }
        let status = line.titleStatus
        var header = AgentDetailHeaderStatus(
            title: status.title, systemImage: status.systemImage, detail: status.detail.map { .text($0) })
        switch line {
        case .readFailure:
            header.recovery = line.explanation.map { .init(explanation: $0, actionTitle: String(localized: "Retry")) }
        case .readTimedOut:
            header.detail = .retryCountdown(nextAttempt: chat?.timeoutRetry?.nextAttempt)
            header.recovery = line.explanation.map { .init(explanation: $0, actionTitle: String(localized: "Retry Now")) }
        case .notConnected:
            break
        }
        return header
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

    private var supportsSideChat: Bool {
        guard let chat, chat.supportsSideChat else { return false }
        return showsChatInput && !console.isSavedChat(agent.id)
    }

    private var canShowSideChat: Bool {
        supportsSideChat && presentation == .timeline
    }

    private var sideChatAvailability: ChatSideQuestionRules.Availability {
        if canShowSideChat {
            return .available
        }
        guard supportsSideChat else {
            return .unavailable
        }
        switch presentation {
        case .empty:
            return .awaitingFirstMessage
        case .unavailable(let reason) where reason.isAwaitingFirstMessage:
            return .awaitingFirstMessage
        default:
            return .unavailable
        }
    }

    private var showsSideChatPanel: Bool {
        presentationModel.openPanel == .sideChat && canShowSideChat
    }

    private var showsSideChatButton: Bool {
        supportsSideChat && !showsSideChatPanel
    }

    private var sideChatFloatsOverComposer: Bool {
        horizontalSizeClass != .regular
    }

    private var showsFullScreenSideChat: Bool {
        showsSideChatPanel && presentationModel.isSideChatFullScreen
    }

    private var fullScreenPanelCoversHeader: Bool {
        switch headerControlPlacement {
        case .floating: true
        case .verticalToolbar: !showsSidebarToggle
        case .horizontalToolbar: false
        }
    }

    private var fullScreenPanelShowsTopEdge: Bool {
        fullScreenPanelCoversHeader && topInset > 0
    }

    private var fullScreenPanelTop: CGFloat {
        if fullScreenPanelShowsTopEdge { return 0 }
        return fullScreenPanelCoversHeader ? max(0, backHeaderTop - topInset) : headerObstruction + 12
    }

    private var cardTop: CGFloat { headerObstruction + 8 }

    private var sideChatCardWidth: CGFloat { sideChatFloatsOverComposer ? .infinity : 420 }

    private var sideChatWidths: ChatSideChatWidths {
        ChatSideChatWidths(
            card: min(sideChatCardWidth, sideChatFullWidth), fullScreen: sideChatFullWidth,
            isFullScreen: presentationModel.isSideChatFullScreen)
    }

    private var sideChatSideMargin: CGFloat { sideChatFloatsOverComposer ? 12 : 16 }

    private var sideChatScreenMargins: EdgeInsets {
        EdgeInsets(
            top: topInset + fullScreenPanelTop,
            leading: sideChatSideMargin + (surfaceEdges.contains(.leading) ? sideSafeArea.leading : 0),
            bottom: 8 + (sceneWindow?.bottomSafeAreaInset ?? mountedWindow.bottomSafeAreaInset ?? 0),
            trailing: sideChatSideMargin + (surfaceEdges.contains(.trailing) ? sideSafeArea.trailing : 0))
    }

    private var sideChatCoversComposer: Bool {
        guard showsSideChatPanel else { return false }
        return presentationModel.isSideChatFullScreen || sideChatCardCoversComposer
    }

    private var sideChatCardCoversComposer: Bool {
        sideChatFloatsOverComposer || (presentationModel.keyboardServesSideChat && keyboardInset.height > 0)
    }

    private func sideChatPanel(over bottomChromeHeight: CGFloat) -> some View {
        let isFullScreen = presentationModel.isSideChatFullScreen
        let restingInset = sideChatFloatsOverComposer ? 0 : composerKeyboardLayout.contentInset
        let followsKeyboard =
            sideChatFloatsOverComposer || presentationModel.composerKeyboardPresentation != .tools
        return ChatPanelInset(
            bottom: 8 + (sideChatCoversComposer || sideChatFloatsOverComposer ? 0 : bottomChromeHeight),
            scale: displayScale
        ) {
            ZStack(alignment: .bottomLeading) {
                if showsSideChatPanel, let chat {
                    ChatPanelLift(
                        pull: presentationModel.sideChatPull, isFullScreen: isFullScreen,
                        placement: {
                            ChatSideChatPlacement(
                                growth: isFullScreen ? 1 : 0,
                                cardRise: isFullScreen && !sideChatCardCoversComposer ? bottomChromeHeight : 0,
                                lift: $0, cardWidth: sideChatCardWidth,
                                cardHeight: sideChatFloatsOverComposer ? 520 : 560, cardTop: topInset + cardTop,
                                fullScreenTop: topInset + fullScreenPanelTop, scale: displayScale)
                        }
                    ) {
                        ChatSideChatPanel(
                            thread: chat.sideChat,
                            heldReason: sideChatHeldReason,
                            isSending: presentationModel.isSendingSideQuestion,
                            composer: session.sideQuestion,
                            staging: session.sideQuestionStaging,
                            actions: sideChatActions,
                            buttonLayout: console.composerButtons.layout(for: agent.hostID),
                            notice: presentationModel.sideChatNotice,
                            focusesOnAppear: presentationModel.focusesSideChatOnOpen,
                            isKeyboardUp: keyboardIsUp,
                            isFullScreen: isFullScreen,
                            showsTopEdge: fullScreenPanelShowsTopEdge,
                            screenMargins: sideChatScreenMargins,
                            widths: sideChatWidths,
                            keyboardLift: { [keyboardInset] in
                                keyboardInset.keyboardLift(restingInset: restingInset, isEnabled: followsKeyboard)
                            },
                            pull: presentationModel.sideChatPull,
                            textSize: ChatTextSettings.size(system: dynamicTypeSize, offset: textSizeOffset),
                            font: chatFont,
                            didFocus: { presentationModel.keyboardServesSideChat = true },
                            didEdit: { presentationModel.sideChatNotice = nil },
                            send: { Task { await askSideQuestion() } },
                            stop: { Task { await stopSideQuestion() } },
                            clear: { Task { await clearSideChat() } },
                            setFullScreen: { setSideChatFullScreen($0) },
                            collapse: { setSideChatOpen(false) })
                    }
                    .transition(sideChatTransition(over: bottomChromeHeight))
                    .onChange(of: chat.sideChat.unreadCount, initial: true) { _, count in
                        if count > 0 { chat.markSideChatRead() }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .onGeometryChange(for: CGFloat.self) { [displayScale] in $0.size.width.snapped(to: displayScale) } action: {
                sideChatFullWidth = $0
            }
            .padding(.horizontal, sideChatSideMargin)
        }
        .animation(reduceMotion ? nil : ChatPanelMotion.spring, value: sideChatCoversComposer)
        .keyboardLiftPadding(keyboardInset, restingInset: restingInset, isEnabled: followsKeyboard)
        .background {
            if showsFullScreenSideChat, fullScreenPanelShowsTopEdge {
                ChatPanelDim(pull: presentationModel.sideChatPull)
                    .transition(.opacity)
            }
        }
    }

    private func setSideChatFullScreen(_ isFullScreen: Bool) {
        if isFullScreen { presentationModel.sideChatOverlapsHeader = true }
        animateSideChat { presentationModel.isSideChatFullScreen = isFullScreen }
    }

    private func animateSideChat(_ change: () -> Void) {
        withAnimation(reduceMotion ? nil : ChatPanelMotion.spring, change) {
            if !showsFullScreenSideChat { presentationModel.sideChatOverlapsHeader = false }
        }
    }

    private func sideChatTransition(over bottomChromeHeight: CGFloat) -> AnyTransition {
        guard !reduceMotion else { return .opacity }
        let keyboardRaise = max(0, keyboardInset.keyboardRideTarget - keyboardInset.keyboardRideContentInset)
        let buttonOffset = sideChatFloatsOverComposer ? -bottomChromeHeight : 0
        let collapsedOffset = sideChatCoversComposer ? keyboardRaise - bottomChromeHeight : 0
        return .scale(scale: 0.1, anchor: .bottomLeading)
            .combined(
                with: .asymmetric(
                    insertion: .offset(y: buttonOffset).combined(with: .opacity.animation(.easeOut(duration: 0.12))),
                    removal: .offset(y: collapsedOffset).combined(with: .opacity)))
    }

    private var sideChatHeldReason: String? {
        if !isHostConnected { return String(localized: "Waiting for the Host connection") }
        if agent.agent.status == .blocked { return ComposerRefusal.agentBlocked.message }
        return nil
    }

    private func setSideChatOpen(_ open: Bool) {
        let hasAnswerToRead = chat?.sideChat.isAnswering == true || (chat?.sideChat.unreadCount ?? 0) > 0
        let isTyping = keyboardIsUp || presentationModel.composerKeyboardPresentation == .system
        presentationModel.focusesSideChatOnOpen =
            open && isTyping && !hasAnswerToRead && sideChatHeldReason == nil
        if open {
            if !presentationModel.focusesSideChatOnOpen {
                presentationModel.composerKeyboardDismissRequest += 1
            }
            presentationModel.isSideChatFullScreen = false
            presentationModel.sideChatPull.offset = 0
            if presentationModel.openPanel == .swarm {
                composer.settleRecipient()
                foldSwarm()
            }
        }
        if open || keyboardInset.keyboardRideTarget == 0 {
            presentationModel.keyboardServesSideChat = presentationModel.focusesSideChatOnOpen
        }
        if open || presentationModel.openPanel == .sideChat {
            animateSideChat { presentationModel.openPanel = open ? .sideChat : nil }
        }
        if open { chat?.markSideChatRead() }
    }

    private var sideQuestionPolicy: ComposerDeliveryPolicy? {
        guard let chat else { return nil }
        return chatSendPolicy.sideQuestion(program: program, io: chat.screenIO)
    }

    private func askSideQuestion() async {
        let draft = session.sideQuestion
        guard let chat, let policy = sideQuestionPolicy, !presentationModel.isSendingSideQuestion,
            chat.sideChat.activeEntry == nil, sideChatHeldReason == nil, draft.isDraftReady
        else { return }
        let question = draft.composedDraft
        if let refusal = ChatSideQuestionRules.validate(question) {
            presentationModel.sideChatNotice = refusal.message
            return
        }
        presentationModel.isSendingSideQuestion = true
        presentationModel.sideChatNotice = nil
        defer { presentationModel.isSendingSideQuestion = false }
        let id = chat.beginSideQuestion(question)
        let taken = draft.takeDraft()
        let result = await composer.sendSideQuestion(question, id: id, policy: policy)
        switch result {
        case .deliveredViaPrompt, .submittedViaAttach, .deliveredViaAttach, .pressedKey:
            chat.sideQuestionDidSend(id, messageID: id)
        case .outcomeUnknown:
            chat.sideQuestionDidSend(id, messageID: id)
            chat.syncSideQuestionDelivery([id: .outcomeUnknown])
        case .refused(let refusal):
            chat.sideQuestionWasRefused(id)
            draft.returnDraft(taken)
            presentationModel.sideChatNotice = refusal.message
            return
        case .failed:
            if case .failed(let detail) = composer.sideQuestionState(id) {
                chat.sideQuestionDidFail(id, reason: detail)
            } else {
                chat.sideQuestionDidFail(id, reason: AgentChatStore.sideQuestionNotTaken)
            }
        case .ignored:
            chat.sideQuestionWasRefused(id)
            draft.returnDraft(taken)
            return
        }
        draft.discardDraft(taken)
    }

    private func clearSideChat() async {
        guard let chat else { return }
        if let reason = await chat.clearSideChat() {
            presentationModel.sideChatNotice = reason
        }
    }

    private func stopSideQuestion() async {
        guard let chat, let active = chat.sideChat.activeEntry else { return }
        if case .failed(let reason) = await chat.stopSideQuestion(active.id) {
            presentationModel.sideChatNotice = reason
        }
    }

    private var sideQuestionDeliveries: [UUID: AgentComposerStore.DeliveryState] {
        Dictionary(
            composer.messages.filter(\.isSideQuestion).map { ($0.id, $0.state) },
            uniquingKeysWith: { _, last in last })
    }

    private var swarmApprovals: ChatSwarmApprovalFacts {
        chat?.memberApprovals.facts ?? ChatSwarmApprovalFacts()
    }

    private var isMemberWaiting: Bool {
        chat?.memberApprovals.isWaiting == true
    }

    private var showsMemberCard: Bool {
        showsChatInput && !showsBlockedCard && chatDeparture == nil && chat?.memberApprovals.form == .card
    }

    private var swarmApprovalCard: AnyView? {
        guard let chat, showsMemberCard else { return nil }
        return AnyView(
            ChatSwarmApprovalCard(
                store: chat.memberApprovals,
                maxHeight: inputCardAllowance,
                openMember: { [weak chat] member in
                    openSwarm(.member(member, roundID: chat?.swarm.current?.id))
                },
                openTerminal: { showAgentTerminal() }))
    }

    private var composerFocusRequest: Int {
        (chat?.blocked.composerFocusRequest ?? 0) + presentationModel.composerFocusRequest
    }

    private var canShowSwarm: Bool {
        chat?.swarm.isPresent == true && presentation == .timeline
    }

    private var swarmIsShown: Bool {
        presentationModel.openPanel == .swarm && canShowSwarm && !presentationModel.swarmStage.isTight
    }

    private var showsFullScreenSwarm: Bool {
        swarmIsShown && presentationModel.isSwarmFullScreen
    }

    private var swarmHoldsBackSwipe: Bool {
        swarmIsShown && (presentationModel.isSwarmFullScreen || session.swarmPanel.page != nil)
    }

    private var swarmCoversPinnedPrompt: Bool {
        swarmIsShown && (presentationModel.isSwarmFullScreen || presentationModel.swarmStage.coversPinnedPrompt)
    }

    private var swarmAddressee: String? {
        presentationModel.openPanel == .swarm && canShowSwarm ? session.swarmPanel.composerRecipient : nil
    }

    private var keyboardTakesRoom: Bool {
        presentationModel.composerKeyboardPresentation != .hidden || keyboardInset.keyboardRideTarget > 0
    }

    private var swarmStrip: ChatSwarmStrip? {
        guard let chat, canShowSwarm else { return nil }
        let stage = presentationModel.swarmStage
        return ChatSwarmStrip(
            model: chat.swarm,
            panel: session.swarmPanel,
            stage: stage,
            approvals: swarmApprovals,
            isPanelShown: swarmIsShown,
            offersActions: isHostConnected && showsChatInput && chatDeparture == nil
                && !console.isSavedChat(agent.id) && !showsBlockedCard && !showsMemberCard
                && !composer.voice.showsRecorder,
            open: { openSwarm(stage.restsAsButton ? .button : .line) },
            remind: { remind($0) },
            showApproval: { showApproval(of: nil) })
    }

    private var swarmPanelLayout: ChatSwarmPanelLayout {
        ChatSwarmPanelLayout(
            topInset: topInset,
            cardTop: cardTop,
            fullScreenTop: fullScreenPanelTop,
            showsTopEdge: fullScreenPanelShowsTopEdge,
            isRegularWidth: horizontalSizeClass == .regular,
            leadingInset: surfaceEdges.contains(.leading) ? sideSafeArea.leading : 0,
            trailingInset: surfaceEdges.contains(.trailing) ? sideSafeArea.trailing : 0,
            buttonLeading: ChatTimelineMetrics.horizontalPadding - ChatMessageJumpControl.hitInset
                + AgentDetailHeader.controlSize * (showsSideChatButton ? 1.5 : 0.5))
    }

    @ViewBuilder
    private var swarmPanelHost: some View {
        if let strip = swarmStrip {
            let key = swarmPanelKey(strip)
            KeyedContent(key: key) {
                ChatSwarmPanelHost(
                    strip: strip,
                    pull: presentationModel.swarmPull,
                    layout: key.layout,
                    isFullScreen: key.isFullScreen,
                    isCondensed: key.isCondensed,
                    isHostConnected: key.isHostConnected,
                    isKeyboardUp: key.isKeyboardUp,
                    takesEscape: key.takesEscape,
                    pinnedPromptBottom: key.pinnedPromptBottom,
                    actions: swarmPanelActions,
                    textSize: key.textSize,
                    font: key.font,
                    setFullScreen: { setSwarmFullScreen($0) },
                    close: { closeSwarm() },
                    stepBack: { stepBackSwarm() })
            }
            .equatable()
        }
    }

    private func swarmPanelKey(_ strip: ChatSwarmStrip) -> SwarmPanelKey {
        SwarmPanelKey(
            agent: agent,
            swarm: ObjectIdentifier(strip.model),
            approvals: strip.approvals,
            isShown: strip.isPanelShown,
            offersActions: strip.offersActions,
            layout: swarmPanelLayout,
            isFullScreen: presentationModel.isSwarmFullScreen,
            isCondensed: condensesBackgroundWork,
            isHostConnected: isHostConnected,
            isKeyboardUp: keyboardIsUp || presentationModel.composerKeyboardPresentation == .tools,
            takesEscape: presentationModel.composerKeyboardPresentation == .hidden
                && !presentationModel.isPresentingModal(
                    certRenewalPendingManualPaste: certRenewal.pendingManualPaste != nil),
            pinnedPromptBottom: pinnedPromptHeight > 0 ? headerObstruction + pinnedPromptHeight : nil,
            textSize: ChatTextSettings.size(system: dynamicTypeSize, offset: textSizeOffset),
            font: chatFont,
            missingOutputText: missingOutputText,
            offersFiles: showFiles != nil,
            offersPorts: portPreview != nil)
    }

    private var swarmPanelActions: ChatSwarmPanelActions {
        ChatSwarmPanelActions(
            timeline: timelineActions,
            loadConversation: { [weak chat] conversationID, isWorking, loadsEarlier in
                guard let chat else { return .failure(.gone) }
                return await chat.loadSwarmConversation(
                    conversationID: conversationID, isWorking: isWorking, loadsEarlier: loadsEarlier)
            },
            loadOutput: { [weak chat] conversationID, tool in
                guard let chat else { return .failure(.gone) }
                return await chat.loadSwarmConversationOutput(conversationID: conversationID, tool: tool)
            },
            relaying: { relaying(to: $0) },
            remind: { remind($0) },
            showApproval: { showApproval(of: $0) },
            openImage: { openPanelImage($0, placeholder: $1) },
            hideKeyboard: { leaveComposer() })
    }

    private func relaying(to member: String) -> [ChatSwarmRelayed] {
        guard let chat else { return [] }
        let relays = chat.swarmRelays
        let echoes = pendingEchoes.compactMap { echo -> ChatSwarmRelayed? in
            guard let relay = ChatSwarmRelay(prompt: echo.text, swarm: chat.swarm), relay.member == member,
                !relays.contains(relay)
            else { return nil }
            return ChatSwarmRelayed(
                message: relay.message, trouble: ChatSwarmRelay.isOnItsWay(echo.state) ? nil : echo.state)
        }
        return relays.filter { $0.member == member }.map { ChatSwarmRelayed(message: $0.message) } + echoes
    }

    private func openPanelImage(_ shot: ChatSwarmShot, placeholder: UIImage?) {
        guard ChatImageLink.mediaKind(for: shot.path) == .image else {
            timelineActions.previewFile?(shot.path, nil)
            return
        }
        presentationModel.dismissComposerKeyboard()
        presentationModel.previewedImage = ChatPanelImage(
            path: shot.path, caption: shot.caption, placeholder: placeholder)
    }

    private func openSwarm(_ target: ChatSwarmPanelState.Target) {
        guard let chat, canShowSwarm else { return }
        let stage = presentationModel.swarmStage
        let isOpen = presentationModel.openPanel == .swarm
        if isOpen, stage.isTight {
            presentationModel.dismissComposerKeyboard()
            if target == .line || target == .button { return }
        }
        session.claimSwarmPanel(for: chat.swarm.id)
        session.swarmPanel.open(target, swarm: chat.swarm, line: swarmStrip?.line(at: .now))
        guard !isOpen else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if presentationModel.openPanel == .sideChat { setSideChatOpen(false) }
        composer.settleRecipient()
        let isTight = keyboardTakesRoom && stage.isCramped
        if isTight { presentationModel.dismissComposerKeyboard() }
        presentationModel.isSwarmFullScreen = false
        presentationModel.swarmPull.offset = 0
        animateSwarm {
            stage.open(fromLine: target == .line)
            stage.isTight = isTight
            presentationModel.openPanel = .swarm
        }
        ChatSwarmSeenStore.shared.markSeen(chat.swarm)
    }

    private func closeSwarm() {
        guard presentationModel.openPanel == .swarm else { return }
        let dropsKeyboard = keyboardTakesRoom && !composer.hasDraftContent
        leaveComposer()
        foldSwarm(fadesAway: dropsKeyboard)
    }

    private func foldSwarm(fadesAway: Bool = false) {
        guard presentationModel.openPanel == .swarm else { return }
        var rest = ChatSwarmRestingForm.none
        if let swarm = chat?.swarm, swarm.isPresent {
            let panel = session.swarmPanel
            panel.close(swarm: swarm, facts: swarmApprovals)
            ChatSwarmSeenStore.shared.markSeen(swarm)
            rest = ChatSwarmPresentation.restingForm(
                swarm, approvals: swarmApprovals, acknowledged: panel.acknowledged)
        }
        animateSwarm {
            presentationModel.swarmStage.close(into: rest, fadesAway: fadesAway)
            presentationModel.openPanel = nil
        }
    }

    private func stepBackSwarm() {
        if !session.swarmPanel.stepBack() { closeSwarm() }
    }

    private func setSwarmFullScreen(_ isFullScreen: Bool) {
        withAnimation(reduceMotion ? nil : ChatPanelMotion.spring) {
            presentationModel.isSwarmFullScreen = isFullScreen
        }
    }

    private func settleSwarmRoom() {
        let stage = presentationModel.swarmStage
        let isTight = presentationModel.openPanel == .swarm
            && (keyboardTakesRoom && stage.isCramped || stage.isTight && composer.isCheckingSendToAgent)
        let isShort = keyboardTakesRoom && verticalSizeClass == .compact
        guard stage.isTight != isTight || stage.isShort != isShort else { return }
        animateSwarm {
            stage.isShort = isShort
            if stage.isTight != isTight { stage.squeeze(isTight) }
        }
    }

    private func animateSwarm(_ change: () -> Void) {
        withAnimation(reduceMotion ? .easeOut(duration: 0.15) : ChatPanelMotion.spring, change)
    }

    private func leaveComposer() {
        composer.settleRecipient()
        if !composer.hasDraftContent { presentationModel.dismissComposerKeyboard() }
    }

    private func swarmPageDidClose() {
        if swarmIsShown { leaveComposer() }
    }

    private func swarmReminderDidEnd() {
        presentationModel.pendingReminder = nil
        composer.withdrawPrefill()
    }

    private func remind(_ reminder: ChatSwarmReminder) {
        guard let chat, showsChatInput, !showsBlockedCard, !console.isSavedChat(agent.id) else { return }
        if showsMemberCard {
            presentationModel.memberCardTookKeyboard = true
            chat.memberApprovals.putAside()
        }
        presentationModel.pendingReminder = reminder
        composer.prefill(reminder.message, member: reminder.member)
    }

    private func showApproval(of member: String?) {
        guard let chat, showsChatInput, !showsBlockedCard, chat.memberApprovals.isWaiting else { return }
        if presentationModel.composerKeyboardPresentation == .system {
            presentationModel.memberCardTookKeyboard = true
        }
        chat.memberApprovals.show(member: member)
    }

    private func chatDidSend(_ send: AgentComposerStore.ChatSend) {
        let reminder = presentationModel.pendingReminder
        if !composer.isPrefillUntouched { presentationModel.pendingReminder = nil }
        guard let member = send.member else { return foldSwarm(fadesAway: keyboardTakesRoom) }
        if reminder?.kind == .unanswered, reminder?.member == member {
            chat?.memberApprovals.forgetExpired(member: member)
        }
        if presentationModel.openPanel == .swarm, session.swarmPanel.composerRecipient == member {
            session.swarmPanel.followConversation()
        }
    }

    private func opensSwarmBoard(_ draft: String) -> Bool {
        guard program == .agy, canShowSwarm, ChatSendRules.opensSwarmBoard(draft) else { return false }
        presentationModel.dismissComposerKeyboard()
        openSwarm(.messages)
        return true
    }

    private var conversationUnderComposer: some View {
        conversation
        .accessibilityHidden(showsFullScreenSideChat || showsFullScreenSwarm)
        .overlay(alignment: .bottom) {
            floatingTimelineControls
                .modifier(
                    CoveredByChatPanel(
                        isCovered: swarmIsShown || showsFullScreenSideChat || conversationRoom != .ample
                            || (showsSideChatPanel && sideChatFloatsOverComposer)))
        }
        .onChange(of: keyboardInset.keyboardRideTarget > 0) { _, isRising in
            if !isRising { presentationModel.keyboardServesSideChat = false }
        }
        .onChange(of: presentationModel.composerKeyboardPresentation) { _, presentation in
            if presentation != .hidden { presentationModel.keyboardServesSideChat = false }
        }
        .onChange(of: sideQuestionDeliveries) { _, states in
            chat?.syncSideQuestionDelivery(states)
        }
        .onChange(of: canShowSideChat) { _, canShow in
            if !canShow, presentationModel.openPanel == .sideChat || presentationModel.focusesSideChatOnOpen {
                if presentationModel.openPanel == .sideChat { presentationModel.openPanel = nil }
                presentationModel.focusesSideChatOnOpen = false
            }
        }
        .onChange(of: canShowSwarm) { _, canShow in
            if !canShow { foldSwarm() }
        }
        .onChange(of: keyboardTakesRoom) { settleSwarmRoom() }
        .onChange(of: verticalSizeClass) { settleSwarmRoom() }
        .overlay(alignment: .bottom) {
            if let whatsNew, offersConversationSwitch, showsChatInput, presentation == .timeline,
                !showsBlockedCard
            {
                WhatsNewChatResumeTip(
                    store: whatsNew, keyboardInset: keyboardInset,
                    isInputFocused: presentationModel.composerKeyboardPresentation == .system)
                    .padding(.trailing, edgeHandleReserve)
                    .modifier(
                        CoveredByChatPanel(
                            isCovered: showsSideChatPanel || swarmIsShown || conversationRoom != .ample))
            }
        }
        .overlay {
            if let workspaceDrawer, !isBackHeaderExpanded {
                workspaceDrawer.opening(openTerminalOverview).palette(themePalette)
                    .modifier(CoveredByChatPanel(isCovered: swarmIsShown || conversationRoom != .ample))
            }
        }
        .overlay { swarmPanelHost }
        .overlay { AfterAnswerLabel() }
    }

    private var chatSurface: some View {
        conversationUnderComposer
        // Above the staging bar, which stays next to the Composer it feeds.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            backgroundWorkStrip
                .modifier(CoveredByChatPanel(isCovered: sideChatCoversComposer))
                .modifier(ReportsBottomChromeHeight())
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            droidRevisionEditor
                .modifier(CoveredByChatPanel(isCovered: sideChatCoversComposer))
                .modifier(ReportsBottomChromeHeight())
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            closedPromptNotice
                .modifier(CoveredByChatPanel(isCovered: sideChatCoversComposer))
                .modifier(ReportsBottomChromeHeight())
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            ComposerStagingStatusBar(staging: session.staging)
                .frame(maxWidth: ChatTimelineMetrics.maximumContentWidth)
                .frame(maxWidth: .infinity)
                .modifier(CoveredByChatPanel(isCovered: sideChatCoversComposer))
                .modifier(ReportsBottomChromeHeight())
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
                    .geometryGroup()
                    .modifier(
                        CoveredByChatPanel(
                            isCovered: sideChatCoversComposer,
                            isFocused: presentationModel.composerKeyboardPresentation == .system))
                    .modifier(ReportsBottomChromeHeight())
                    .environment(\.chatDepartureStatus, departureStatus)
                    // Its own background, so the fade rides every change of the
                    // Composer's place and height with it: the keyboard, the
                    // input's fold, the strip of work folding over it.
                    .background {
                        ChatBottomFade(color: themeColors.background, isSolid: sideChatCoversComposer)
                            .ignoresSafeArea(.container, edges: .horizontal)
                            .opacity(showsFullScreenSwarm ? 0 : 1)
                    }
                    .keyboardLiftPadding(
                        keyboardInset, restingInset: composerKeyboardLayout.contentInset,
                        isEnabled: presentationModel.composerKeyboardPresentation != .tools)
                    .onGeometryChange(for: Bool.self) { [cardTop] proxy in
                        proxy.frame(in: .named(ChatSwarmStage.space)).minY - 8 - cardTop
                            < ChatSwarmStage.minimumRoom
                    } action: { isCramped in
                        presentationModel.swarmStage.isCramped = isCramped
                        settleSwarmRoom()
                    }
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
            if showsChatInput, presentationModel.composerKeyboardPresentation != .hidden {
                let isToolsShown = presentationModel.composerKeyboardPresentation == .tools
                AgentChatToolsKeyboard(
                    insertText: { composer.insertIntoDraft($0) },
                    skills: skills.map { store in
                        TerminalSkillsContext(store: store) { presentationModel.sharedModals.viewingSkill = $0 }
                    },
                    snippets: terminal.snippets,
                    manageSnippets: { presentationModel.sharedModals.present(\.isManagingSnippets) },
                    agentKeys: isCheckedAntigravity ? nil : session.agentKeys,
                    height: composerKeyboardLayout.availableToolsHeight)
                .opacity(isToolsShown ? 1 : 0)
                .disabled(!isToolsShown)
                .allowsHitTesting(isToolsShown)
                .accessibilityElement(children: isToolsShown ? .contain : .ignore)
                .accessibilityHidden(!isToolsShown)
            }
        }
        .frame(
            minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity,
            alignment: isRevisionFocused ? .top : .bottom)
        .coordinateSpace(.named(ChatSwarmStage.space))
        .padding(.top, topInset)
        .overlayPreferenceValue(ChatBottomChromeHeight.self) { height in
            ZStack(alignment: .top) {
                backHeader
                    .modifier(
                        CoveredByChatPanel(
                            isCovered: showsFullScreenSwarm && fullScreenPanelCoversHeader || composerCoversHeader))
                    .accessibilityHidden(showsFullScreenSideChat && fullScreenPanelCoversHeader)
                    .zIndex(presentationModel.sideChatOverlapsHeader && fullScreenPanelCoversHeader ? 0 : 2)
                sideChatPanel(over: height)
                    .zIndex(1)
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
        .interactivePopGestureEnabled(showsBackButton && !showsFullScreenSideChat && !swarmHoldsBackSwipe)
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

    private var backHeader: some View {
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

    /// Over the list's bottom edge, which keeps the floating controls' bottom
    /// band clear of rows while either shows at the end.
    private var floatingTimelineControls: some View {
        ChatFloatingTimelineControlsOverlay(
            controls: floatingControls,
            timeline: activeTimeline,
            chat: chat,
            showsTimeline: presentation == .timeline,
            isHoldingTopJump: presentationModel.isHoldingTopJump,
            onCollapseHeightChange: { collapseControlHeight = $0 },
            onArtifactHeightChange: { height in
                if artifactControlHeight != height { artifactControlHeight = height }
            },
            showsSideChat: showsSideChatButton,
            openSideChat: { setSideChatOpen(true) },
            swarm: swarmStrip,
            collapse: { presentationModel.collapseRequest += 1 },
            openArtifacts: {
                presentationModel.composerKeyboardDismissRequest += 1
                presentationModel.isShowingArtifacts = true
            },
            jumpPrevious: { presentationModel.previousMessageRequest += 1 },
            jumpTop: { presentationModel.topJumpRequest += 1 },
            jumpTopHoldingChanged: { presentationModel.isHoldingTopJump = $0 },
            jumpNext: { presentationModel.nextMessageRequest += 1 },
            jumpLatest: { presentationModel.jumpRequest += 1 })
        .onChange(of: workspaceDrawer != nil, initial: true) { _, offers in
            if offers, !presentationModel.hasOfferedWorkspaceDrawer { presentationModel.hasOfferedWorkspaceDrawer = true }
        }
    }

    /// How much further than their own margin Chat's rows keep from the
    /// trailing edge, for the Workspace terminals handle resting there. Kept
    /// while the back header is out and the handle hides, so folding the
    /// header does not re-measure every row, and once offered, through a
    /// reconnect that empties the Workspace's Terminals for a moment, so the
    /// rows do not re-wrap twice.
    private var edgeHandleReserve: CGFloat {
        guard workspaceDrawer != nil || presentationModel.hasOfferedWorkspaceDrawer else { return 0 }
        return max(0, WorkspaceTerminalDrawer.contentClearance - ChatTimelineMetrics.horizontalPadding)
    }

    /// The timeline runs edge to edge: under the status bar and the back
    /// header over its top, and under the Composer and the home indicator
    /// below. At rest its rows sit between them.
    private var conversation: some View {
        ZStack(alignment: .top) {
            ChatTimelineView(
                state: activeTimeline.state,
                timelineModel: activeTimeline,
                jumpRequest: presentationModel.jumpRequest,
                previousMessageRequest: presentationModel.previousMessageRequest,
                nextMessageRequest: presentationModel.nextMessageRequest,
                topJumpRequest: presentationModel.topJumpRequest,
                isHoldingTopJump: presentationModel.isHoldingTopJump,
                followRequest: presentationModel.followRequest,
                collapseRequest: presentationModel.collapseRequest,
                topObstruction: topInset + headerObstruction,
                bottomEdge: bottomEdge,
                collapseControlClearance: collapseControlHeight,
                jumpControlClearance: AgentDetailHeader.controlSize,
                artifactControlClearance: max(
                    artifactControlHeight,
                    supportsSideChat || chat?.swarm.isPresent == true ? AgentDetailHeader.controlSize : 0),
                entryJumpRequest: presentationModel.entryJumpRequest,
                pinnedPromptHeight: pinnedPromptHeight,
                trailingReserve: edgeHandleReserve,
                textSize: ChatTextSettings.size(system: dynamicTypeSize, offset: textSizeOffset),
                font: chatFont,
                hidesFromAccessibility: presentation != .timeline,
                actions: timelineActions)
            .padding(.top, -topInset)
            .ignoresSafeArea(edges: .bottom)
            // Check Again's answer may fill the timeline under the held
            // placeholder; it shows when the hold eases to the answer.
            .modifier(HiddenConversation(isHidden: hidesConversation || presentationModel.checkAgain != nil))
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
                // under the header above.
                .mask(alignment: .bottom) {
                    Rectangle().padding(.top, -(topInset + headerObstruction))
                }
                .padding(.top, headerObstruction)
            }
            ChatScrollEdgeEffect(
                controls: floatingControls,
                showsTimeline: presentation == .timeline,
                height: topInset + headerObstruction,
                solid: topInset)
                .padding(.top, -topInset)
            ChatPinnedPromptOverlay(
                controls: floatingControls,
                showsTimeline: presentation == .timeline,
                trailingReserve: edgeHandleReserve,
                textSize: ChatTextSettings.size(system: dynamicTypeSize, offset: textSizeOffset),
                font: chatFont)
                .modifier(CoveredByChatPanel(isCovered: swarmCoversPinnedPrompt || conversationRoom != .ample))
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { pinnedPromptHeight = $0 }
                .padding(.top, headerObstruction)
        }
        .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
        .onGeometryChange(for: ConversationRoom.self) { [headerObstruction, displayScale] proxy in
            ConversationRoom(height: proxy.size.height.snapped(to: displayScale), below: headerObstruction)
        } action: { conversationRoom = $0 }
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

    private enum ConversationRoom {
        case ample
        case tight
        case none

        init(height: CGFloat, below headerObstruction: CGFloat) {
            self =
                if height >= headerObstruction + AgentDetailHeader.controlSize {
                    .ample
                } else if height >= headerObstruction - 12 {
                    .tight
                } else {
                    .none
                }
        }
    }

    private var composerCoversHeader: Bool {
        suggestionsCoverHeader
            || conversationRoom == .none && keyboardTakesRoom && !presentationModel.keyboardServesSideChat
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
                    explanation: failure.presentation.message, isChecking: presentationModel.checkAgain != nil,
                    retry: { startCheckAgain() },
                    showAgentTerminal: { showAgentTerminal() })
            } else {
                ChatLocatingView()
            }
        case .departed(let departure):
            if let certIssue = actionableCertificateIssueForAgent {
                chatCertificateUnavailableView(certIssue)
                    .accessibilityIdentifier("chat.departed")
            } else {
                departedView(departure) { showAgentTerminal() }
            }
        case .locating:
            ChatLocatingView()
        case .readTimedOut:
            ChatReadTimeoutView(
                timeoutRetry: chat?.timeoutRetry, isChecking: presentationModel.checkAgain != nil,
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
            if let certIssue = actionableCertificateIssueForAgent {
                chatCertificateUnavailableView(certIssue)
            } else {
                unavailableView(
                    reason, isChecking: presentationModel.checkAgain != nil, retry: { startCheckAgain() },
                    leave: { $0() })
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

    private func departedView(_ departure: ChatAgentDeparture, showAgentTerminal: @escaping () -> Void) -> some View {
        ContentUnavailableView {
            Label(departure.title, systemImage: departure.systemImage)
        } description: {
            Text(departure.explanation)
        } actions: {
            Button(action: showAgentTerminal) {
                Text(AgentDetailSurface.terminal.showTitle)
            }
            .buttonStyle(UnavailableCapsuleStyle(prominence: .secondary))
        }
        .accessibilityIdentifier("chat.departed")
    }

    private func unavailableView(
        _ reason: ChatUnavailableReason, isChecking: Bool, retry: @escaping () -> Void,
        leave: @escaping (@escaping @MainActor () -> Void) -> Void
    ) -> some View {
        ChatUnavailableView(
            reason: reason, launchNotice: chat?.launchNotice, isChecking: isChecking,
            retry: retry,
            showAgentTerminal: { leave { showAgentTerminal() } },
            chooseConversation: offersCandidates ? { leave { presentationModel.isChoosingConversation = true } } : nil,
            reviewEdit: offersOpenCodeEdit ? { leave { reviewOpenCodeEdit() } } : nil,
            addExtension: { presentationModel.extensionFlow = console.heelersExtensionFlow(for: agent.id, keepingTo: session.corePin) },
            installDroidHook: console.capabilities(for: agent.hostID).offersDroidChatHook ? { presentationModel.showsDroidHook = true } : nil,
            installAmp: {
                if let place = chat?.ampConnection?.location {
                    presentationModel.ampInstall = .init(place: place, updating: reason == .amp(.update))
                }
            },
            droidStartupStep: chat?.blocked.droidStartupStep,
            droidHooksDisabled: chat?.blocked.droidHooksDisabled ?? false)
        .sheet(item: $presentationModel.extensionFlow) { flow in
            HeelersExtensionSheet(flow: flow)
        }
        .sheet(isPresented: $presentationModel.showsDroidHook) {
            DroidHookSheet(host: agent.hostName) { action in
                try await console.configureDroidChatHook(action, on: agent.hostID, keepingTo: session.corePin)
            }
        }
        .sheet(item: $presentationModel.ampInstall) { request in
            if let connection = chat?.ampConnection {
                AmpPluginInstallSheet(host: agent.hostName, account: hosts.first { $0.id == agent.hostID }?.username,
                                      place: request.place, updating: request.updating, connection: connection,
                                      installed: { chat?.retry() })
            }
        }
    }

    private var timelineStatus: ChatTimelineStatus? {
        guard presentation == .timeline else { return nil }
        return ChatTimelineStatus.current(
            hostStatus: console.hostStatuses[agent.hostID], conversation: chat?.conversation,
            hasPendingEchoes: !pendingEchoes.isEmpty || !(chat?.shellCommands.isEmpty ?? true),
            departure: chatDeparture)
    }

    private var stripConversationStatus: ChatStripConversationStatus? {
        guard case .unavailable(let reason, let showingSavedMessages)? = timelineStatus else { return nil }
        let model = presentationModel
        return ChatStripConversationStatus(
            reason: reason, showingSavedMessages: showingSavedMessages, launchNotice: chat?.launchNotice,
            open: { model.showTimelineStatus(.unavailable(reason, showingSavedMessages: showingSavedMessages)) })
    }

    private var departureStatus: ChatDepartureStatus? {
        guard case .departure(let departure)? = timelineStatus else { return nil }
        let model = presentationModel
        return ChatDepartureStatus(departure: departure) { model.showTimelineStatus(.departure(departure)) }
    }

    private var timelineStatusSheet: some View {
        NavigationStack {
            ScrollView {
                switch presentationModel.shownTimelineStatus {
                case .unavailable(let reason, _)?:
                    unavailableView(
                        reason, isChecking: chat?.isRetrying == true, retry: { chat?.retry() },
                        leave: { presentationModel.closeTimelineStatus(then: $0) })
                case .departure(let departure)?:
                    departedView(departure) {
                        presentationModel.closeTimelineStatus { showAgentTerminal() }
                    }
                case nil:
                    EmptyView()
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { presentationModel.closeTimelineStatus() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(ConsoleStatusSheetPresentationModifier.formBackground)
    }

    private var offersOpenCodeEdit: Bool {
        !console.capabilities(for: agent.hostID).readOnlyChatPrograms.contains(.opencode)
    }

    private func reviewOpenCodeEdit() {
        presentationModel.openCodeEditFlow = console.openCodePluginEditFlow(for: agent.id, keepingTo: session.corePin)
    }

    /// Listing keeps to this detail's core, as everything it does on an address does.
    private var offersCandidates: Bool {
        (chat?.offersCandidates ?? false) && !console.hasLeftCore(session.corePin, on: agent.hostID)
    }

    private var statusLine: ChatStatusLine? {
        ChatStatusLine.current(
            hostStatus: console.hostStatuses[agent.hostID], conversation: chat?.conversation,
            hasPendingEchoes: !pendingEchoes.isEmpty || !(chat?.shellCommands.isEmpty ?? true),
            departure: chatDeparture
        )
    }

    // MARK: Conversation

    /// What Chat shows: Check Again holds what it showed while it looks.
    private var presentation: ChatSurfacePresentation {
        presentationModel.checkAgain?.presentation ?? livePresentation
    }

    private var livePresentation: ChatSurfacePresentation {
        ChatSurfacePresentation(
            conversation: chat?.conversation,
            hasPendingEchoes: !pendingEchoes.isEmpty || !(chat?.shellCommands.isEmpty ?? true),
            isHostConnected: isHostConnected, checkingLaunch: chat?.isCheckingLaunch ?? false,
            departure: chatDeparture)
    }

    private func startCheckAgain() {
        guard let chat else { return }
        if isOnStage() { chat.show(presentationModel.viewerID) }
        presentationModel.startCheckAgain(
            presentation: presentation,
            onRetry: { chat.retry() },
            isAnswered: { !chat.isRetrying }
        )
    }

    private func cancelCheckAgain() {
        presentationModel.cancelCheckAgain()
    }

    /// What the timeline is rebuilt from; anything else it shows comes
    /// with these.
    private struct TimelineFeed: Equatable {
        var generation: Int
        var revision: Int
        var turnsRevision: Int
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
                generation: 0, revision: 0, turnsRevision: 0, older: .reachedStart, pending: [],
                history: BlockedHistory(), outputs: ChatToolOutputs(), shellCommands: ChatShellCommandHistory(),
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
            olderAwaitsUser: conversation.olderAwaitsUser || conversation.seeksLatestPrompt)
        return TimelineFeed(
            generation: chat.conversationGeneration, revision: conversation.revision,
            turnsRevision: chat.timelineTurnsRevision, older: conversation.older, pending: pending,
            history: chat.blocked.history, outputs: chat.outputs, shellCommands: chat.shellCommands,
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
            findImage: { [weak chat] path, earlier in
                guard let chat else { throw ChatImagePreviewError.unavailable }
                return try await chat.findImage(path, after: earlier)
            },
            previewFile: { [weak chat] path, title in
                guard let chat else { return }
                let files = chat.hostFiles.finishingEachRequest
                let written = path.hasPrefix("./") ? String(path.dropFirst(2)) : path
                let name = RemoteHostPath.lastComponent(of: ChatImagePath.resolve(written, cwd: nil) ?? written)
                presentationModel.composerKeyboardDismissRequest += 1
                presentationModel.previewedFile?.discard()
                let preview = HostFilePreview(
                    path: path, name: name, displayTitle: title, size: nil, modified: nil,
                    files: files, hostID: agent.hostID, openedBy: agent.agent.terminalID,
                    cache: console.hostFileCache, pace: presentationModel.previewPace,
                    resolvePath: { try await chat.resolveHostPath(written, files: files) },
                    openFolder: { folder in
                        presentationModel.previewedFile?.discard()
                        presentationModel.previewedFile = nil
                        showFolder?(folder)
                    })
                presentationModel.previewedFile = preview
                preview.openBeforeShowing(waitingAtMost: .milliseconds(500))
            },
            offersFiles: showFiles != nil,
            thumbnails: chat?.thumbnails,
            openHostLink: { [portPreview] link in
                guard let portPreview, portPreview.accepts(link) else { return false }
                // With the keyboard down, as Files opens.
                presentationModel.composerKeyboardDismissRequest += 1
                return portPreview.open(link)
            },
            collapseAvailabilityChanged: { floatingControls.canCollapseTrajectory = $0 },
            previousMessageAvailabilityChanged: { floatingControls.canJumpToPreviousMessage = $0 },
            pinnedPromptChanged: { floatingControls.pinnedPrompt = $0.flatMap(ChatPinnedPrompt.init(row:)) },
            openSwarm: { openSwarm($0) })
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
        ChatSendRules(program: program, commands: commands, sideChatAvailability: sideChatAvailability)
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
                    || chatStore?.isSideQuestionObserved(id) == true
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
        let switchRules = offersConversationSwitch ? sendRules : nil
        policy.opensPicker = { draft in
            if opensSwarmBoard(draft) { return true }
            guard let switchRules, case .command(let command, let arguments) = switchRules.read(draft),
                command.kind == .conversationSwitch
            else { return false }
            presentationModel.conversationSwitch = ChatSwitchRequest(query: arguments)
            return true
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
                presentationModel.followRequest += 1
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

    private var settingsActivity: @MainActor () -> ChatAgentActivity {
        let activity = agentActivity
        let isAgy = program == .agy
        return {
            let current = activity()
            return isAgy && current == .unknown ? .idle : current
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
            isConfirmingClose: presentationModel.isConfirmingClose,
            closeRequest: presentationModel.closeRequest)
    }

    private var composerChromeKey: ComposerChromeKey {
        let showsBlocked = showsBlockedCard
        let showsMember = showsMemberCard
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
            isModelControlsEnabled: isModelControlsEnabled,
            pendingModel: session.settingOverrides.pendingModel,
            pendingEffort: session.settingOverrides.pendingEffort,
            switchingSettingRaw: switchingSetting?.rawValue,
            allowsBypassPermissions: session.settingOverrides.allowsBypassPermissions,
            agyModelsCount: presentationModel.agyModels.count,
            codexChoicesCount: codexModelCatalog.choices.count,
            showsBlockedCard: showsBlocked,
            showsMemberCard: showsMember,
            cardAllowance: showsBlocked || showsMember ? inputCardAllowance : 0,
            isMemberWaiting: isMemberWaiting,
            addressee: swarmAddressee,
            offersEscape: swarmIsShown,
            keyboardPresentation: presentationModel.composerKeyboardPresentation,
            focusRequest: composerFocusRequest,
            keyboardDismissRequest: presentationModel.composerKeyboardDismissRequest,
            keyboardIsLeaving: keyboardIsLeaving,
            supportsCommandMode: supportsCommandMode,
            sideChatAvailability: sideChatAvailability,
            composerButtons: console.composerButtons.layout(for: agent.hostID),
            sendToTargets: console.capabilities(for: agent.hostID).composerSend
                ? console.sendToTargets(for: agent)
                : [],
            offersMentions: chat?.swarm.isPresent != true,
            suggestionCeiling: topInset + headerObstruction)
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
            keyboardPresentation: $presentationModel.composerKeyboardPresentation,
            prepareKeyboardPresentation: prepareComposerKeyboardPresentation,
            stripLeading: AnyView(AfterAnswerToggle()),
            sendPolicy: chatSendPolicy,
            commandSendPolicy: supportsCommandMode ? { commandSendPolicy } : nil,
            commandMenu: commands,
            openAgentTerminal: { showAgentTerminal() },
            inputReplacement: blockedCard ?? swarmApprovalCard,
            focusRequest: composerFocusRequest,
            keyboardDismissRequest: presentationModel.composerKeyboardDismissRequest,
            collapsesWithoutKeyboard: true,
            keyboardIsLeaving: keyboardIsLeaving,
            floatsOverConversation: true,
            interrupt: isMemberWaiting ? nil : stopInterrupt,
            supportsCommandMode: supportsCommandMode,
            buttonLayout: console.composerButtons.layout(for: hostID),
            sendTo: AgentComposerSendTo(
                from: agent, console: console, offersMentions: chat?.swarm.isPresent != true,
                open: { id in onSwitch(id) }),
            keyboardInset: keyboardInset,
            suggestionCeiling: topInset + headerObstruction,
            suggestionsCoverCeiling: { suggestionsCoverHeader = $0 },
            modelButtons: composerModelButtons,
            addressee: swarmAddressee,
            statusOverride: isMemberWaiting && isHostConnected && composerStatus != .blocked ? .blocked : nil,
            onEscape: swarmIsShown ? { stepBackSwarm() } : nil)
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
        if presentationModel.agyModels.isEmpty {
            await waitForInitialTranscriptLoad()
            guard !Task.isCancelled, console.isHostReadyForInput(agent.hostID) else { return }
        }
        if let models = try? await console.fetchAgyModels(on: agent.hostID), !models.isEmpty {
            presentationModel.agyModels = models
        }
    }

    private var agyModelChoices: [AgyModelCatalog.Choice] {
        presentationModel.agyModels.isEmpty ? AgyModelCatalog.defaultChoices : presentationModel.agyModels
    }

    private var confirmedSessionSettings: AgentSessionSettings? {
        guard chat != nil else { return nil }
        var model = override(.model) ?? chat?.conversation.transcript.model ?? presentationModel.welcomeModel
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
            effort = presentationModel.welcomeEffort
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
            && settingsActivity() == .idle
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
            settingsActivity() == .idle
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
        presentationModel.cancelPendingSettingsWatcher()
    }

    private func startPendingSettingsWatcher() {
        guard session.settingOverrides.hasPendingModelOrEffort else { return }
        let startGeneration = chat?.conversationGeneration
        let overrides = session.settingOverrides
        presentationModel.startPendingSettingsWatcher {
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
        if presentationModel.hasActiveSwitchTask,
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
        presentationModel.beginSwitchTask {
            var shouldRetryWhenIdle = false
            defer {
                overrides.inFlightModel = nil
                overrides.inFlightEffort = nil
                if overrides.switchingSetting == .model || overrides.switchingSetting == .effort {
                    overrides.switchingSetting = nil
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
                    settingsActivity() == .idle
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
        presentationModel.beginSwitchTask {
            defer {
                if overrides.switchingSetting == setting {
                    overrides.switchingSetting = nil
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
        let outcome = await runner.run(to: choice.candidate.sessionID)
        switch outcome {
        case .switched:
            console.leaveResume(agent.id)
            await chat.followSwitch(to: choice.candidate, in: choice.list, keepingTo: session.corePin)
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
                    presentationModel.welcomeModel = AgentSessionSettings.welcomeModel(onScreen: screen)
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
                        presentationModel.welcomeModel = welcome.model
                        presentationModel.welcomeEffort = welcome.effort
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
                    presentationModel.welcomeModel = footer.model
                    presentationModel.welcomeEffort = footer.effort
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
            presentationModel.permissionErrorMessage = String(localized: "The Agent's process changed. Open the permission menu again.")
            return
        }
        guard target != "bypassPermissions" || overrides.allowsBypassPermissions else {
            presentationModel.permissionErrorMessage = String(localized: "Bypass is not available for this session. No keys were sent.")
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
            presentationModel.permissionErrorMessage = result.completedCycle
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
        let activity = settingsActivity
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
            if program == .agy, AgyScreen(screen).showsRunningTurn {
                try? await Task.sleep(for: .seconds(1))
                return .retryWhenIdle
            }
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
            presentationModel.permissionErrorMessage = reason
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
                if !asked, let question = ChatSwitchQuestion(screen) {
                    asked = true
                    let yes = await askSwitchQuestion(question)
                    try Task.checkCancellation()
                    guard isOnStage(), chat.conversationGeneration == generation else { throw CancellationError() }
                    _ = try await io.readScreen()
                    guard isOnStage(), chat.conversationGeneration == generation else { throw CancellationError() }
                    try await typeSwitchStep(io, .keys([yes ? "enter" : "esc"]), whileShowing: { screen in
                        guard let now = ChatSwitchQuestion(screen) else { return false }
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
        let activity = settingsActivity
        guard activity() == .idle, !isComposerSending, !session.agentKeys.isRunningQueuedWork else {
            return .retryWhenIdle
        }
        if let reason = await confirmSession?() {
            presentationModel.permissionErrorMessage = reason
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
                    presentationModel.permissionErrorMessage = refusal.message
                    throw CancellationError()
                case .failed(let message):
                    presentationModel.permissionErrorMessage = message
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
            presentationModel.permissionErrorMessage = reason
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
                    presentationModel.permissionErrorMessage = message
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
        Binding(
            get: { presentationModel.switchQuestion != nil },
            set: { if !$0 { answerSwitch(false) } }
        )
    }

    private func askSwitchQuestion(_ question: ChatSwitchQuestion) async -> Bool {
        await presentationModel.askSwitchQuestion(question, isOnStage: isOnStage)
    }

    private func answerSwitch(_ yes: Bool, id: UUID? = nil) {
        presentationModel.answerSwitch(yes, id: id)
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
                maxHeight: inputCardAllowance,
                openTerminal: { showAgentTerminal() })
                // The paths a question names open as a message's do.
                .environment(\.chatFileOpener, actions.offersFiles ? actions.previewFile : nil)
                .environment(\.chatImageOpener, cardImageOpener(actions)))
    }

    private var inputCardAllowance: CGFloat {
        max(120, (surfaceHeight - composerKeyboardLayout.contentInset) * 0.4 - backgroundWorkHeight)
    }

    /// Opens an image or video a Blocked card's question names. A video goes
    /// to the Files preview, as it does from a Chat row.
    private func cardImageOpener(_ actions: ChatTimelineActions) -> ChatImageOpener? {
        guard actions.offersFiles, let previewFile = actions.previewFile else { return nil }
        return ChatImageOpener { path, title in previewFile(path, title) }
    }

    @ViewBuilder
    private var closedPromptNotice: some View {
        if let blocked = chat?.blocked, let notice = blocked.closedPromptNotice, !showsBlockedCard {
            Button {
                blocked.dismissClosedPromptNotice()
            } label: {
                Label(notice, systemImage: "exclamationmark.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .padding(.bottom, 6)
            .accessibilityIdentifier("chat.closed-prompt-notice")
            .task {
                try? await Task.sleep(for: .seconds(8))
                if !Task.isCancelled { blocked.dismissClosedPromptNotice() }
            }
        }
    }

    private var droidRevisionEditor: some View {
        VStack(spacing: 0) {
            if let chat, let revision = chat.blocked.droidRevision, revision.session == chat.composerSessionID {
                @Bindable var draft = revision
                let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
                VStack(alignment: .leading) {
                    TextField(program == .devin ? String(localized: "Plan feedback") : String(localized: "Spec feedback"), text: $draft.text, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .focused($isRevisionFocused)
                    if let notice = revision.notice { Text(verbatim: notice).font(.caption) }
                    Button("Send Feedback") {
                        Task {
                            if await composer.sendDroidRevision(revision, policy: sendPolicy, readScreen: readAgentScreen),
                               chat.blocked.droidRevision === revision { chat.blocked.droidRevision = nil }
                        }
                    }
                    .disabled(revision.text.isEmpty || revision.isSending || revision.outcomeUnknown)
                }
                .padding(12)
                .themeGlass(in: shape, theme: themeColors)
                .padding(.horizontal, 12)
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: ChatTimelineMetrics.maximumContentWidth)
        .frame(maxWidth: .infinity)
    }

    // MARK: Background Work

    /// Claude Code's Subagents and Workflows, over the Composer while the
    /// conversation shows. Always present, so its measured height drops to
    /// zero with the last row.
    private var backgroundWorkStrip: some View {
        let strip = swarmStrip
        return VStack(spacing: 0) {
            if let chat, presentation == .timeline {
                BackgroundWorkInset(
                    chat: chat,
                    isHostConnected: isHostConnected,
                    isCondensed: condensesBackgroundWork,
                    isFolded: foldsBackgroundWork,
                    toggleFold: { foldsBackgroundWork.toggle() },
                    swarm: strip,
                    isStepsFolded: foldsSteps,
                    toggleStepsFold: { foldsSteps.toggle() },
                    openSteps: { presentationModel.isShowingSteps = true },
                    conversationStatus: stripConversationStatus
                ) { focus in
                    presentationModel.backgroundWorkFocus = focus
                    presentationModel.isShowingBackgroundWork = true
                }
            }
        }
        .frame(maxWidth: ChatTimelineMetrics.maximumContentWidth)
        .frame(maxWidth: .infinity)
        .background {
            if let strip {
                Color.clear
                    .modifier(
                        ChatSwarmWatch(
                            strip: strip, pending: presentationModel.pendingReminder,
                            swarmDidChange: { [session] in session.claimSwarmPanel(for: $0) },
                            reminderDidEnd: { swarmReminderDidEnd() },
                            pageDidClose: { swarmPageDidClose() }))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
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
            keyboardPresentation: presentationModel.composerKeyboardPresentation,
            inheritsKeyboard: keyboardHandoff.mode(for: agent.id) != nil
                || (presentationModel.isOpening && keyboardHandoff.opensFocused),
            hasInputReplacement: showsBlockedCard || showsMemberCard || composer.voice.showsRecorder,
            keyboardIsLeaving: keyboardIsLeaving)
    }

    private var keyboardLift: CGFloat {
        keyboardInset.keyboardLift(
            restingInset: composerKeyboardLayout.contentInset,
            isEnabled: presentationModel.composerKeyboardPresentation != .tools)
    }

    private var keyboardIsLeaving: Bool {
        presentationModel.composerKeyboardPresentation == .hidden && !presentationModel.keyboardServesSideChat
            && keyboardInset.keyboardRideTarget > 0
    }

    private var isHostConnected: Bool {
        console.hostStatuses[agent.hostID] == .connected
    }

    private var composerModelButtons: AgentComposerModelButtons? {
        switch program {
        case .pi, .omp: piModelButtons
        case .claude, .codex, .agy: sessionModelButtons
        default: unsupportedModelButtons
        }
    }

    private var unsupportedModelButtons: AgentComposerModelButtons {
        let reason = String(
            localized: "\(agent.agent.displayName) can't switch models here. Change it in the terminal and Heeler shows the new one.")
        let picker = AgentComposerPicker(
            title: String(localized: "Model"), choices: [], selectedID: nil, pendingTitle: nil,
            disabledReason: reason, select: { _ in })
        return AgentComposerModelButtons(
            model: picker, effort: nil, taskID: "unsupported", load: {}, becameIdle: {}, failure: nil,
            dismissFailure: {})
    }

    private var sessionModelButtons: AgentComposerModelButtons? {
        guard let controls = sessionControls, !controls.modelChoices.isEmpty else { return nil }
        let settings = sessionSettings
        let confirmed = confirmedSessionSettings
        let overrides = session.settingOverrides
        let pendingModel = !isSwitchingSetting ? overrides.pendingModel : nil
        let pendingEffort = !isSwitchingSetting ? overrides.pendingEffort : nil
        let pendingModelTitle = pendingModel
            .map(displayTitle(forModelChoiceID:))
            .map(AgentSessionSettings.modelTitle)
        let currentModelTitle = (confirmed?.model ?? settings?.model)
            .map(AgentSessionSettings.modelTitle) ?? String(localized: "Model")
        let selected = controls.modelChoices.first { controls.modelMatches(settings?.model, $0.id) }?.id
        let model = AgentComposerPicker(
            title: currentModelTitle, choices: controls.modelChoices, selectedID: selected,
            pendingTitle: pendingModelTitle, disabledReason: nil,
            isInteractive: controls.isModelControlsEnabled, select: { controls.setModel($0) })
        let effort: AgentComposerPicker? =
            controls.effortChoices.isEmpty
            ? nil
            : AgentComposerPicker(
                title: confirmed?.effort ?? settings?.effort ?? String(localized: "Effort"),
                choices: controls.effortChoices.map { (id: $0, title: $0) }, selectedID: settings?.effort,
                pendingTitle: pendingEffort, disabledReason: nil,
                isInteractive: controls.isModelControlsEnabled, select: { controls.setEffort($0) })
        return AgentComposerModelButtons(
            model: model, effort: effort, taskID: "session", load: {}, becameIdle: {}, failure: nil,
            dismissFailure: {})
    }

    private var piModelButtons: AgentComposerModelButtons? {
        guard let sessionID = chat?.followedConversation?.draftSessionID else { return nil }
        let switcher = console.piModelSwitcher(for: agent, sessionID: sessionID)
        let isIdle = isSessionControlsEnabled
        let state = switcher.state
        let reason: String? =
            switch switcher.phase {
            case .needsUpdate: String(localized: "Update Heeler's extension on this Host to switch models here.")
            case .loading where state == nil: String(localized: "Reading the models from the Host.")
            case .failed(let message) where state == nil: message
            default: nil
            }
        let model = AgentComposerPicker(
            title: state?.current?.name ?? String(localized: "Model"),
            choices: (state?.models ?? []).map { (id: $0.key, title: "\($0.name) · \($0.provider)") },
            selectedID: switcher.pending?.model?.key ?? state?.current?.key,
            pendingTitle: switcher.pending?.model?.name, disabledReason: reason,
            select: { key in
                guard let chosen = state?.models.first(where: { $0.key == key }) else { return }
                Task { await switcher.choose(model: chosen, isIdle: isIdle) }
            })
        let effort: AgentComposerPicker? =
            state.flatMap { state in
                guard state.canSetThinking, state.levels.count > 1 else { return nil }
                return AgentComposerPicker(
                    title: state.thinking ?? String(localized: "Effort"),
                    choices: state.levels.map { (id: $0, title: $0) },
                    selectedID: switcher.pending?.thinking ?? state.thinking,
                    pendingTitle: switcher.pending?.thinking, disabledReason: nil,
                    select: { level in Task { await switcher.choose(thinking: level, isIdle: isIdle) } })
            }
        var failure: String?
        if case .failed(let message) = switcher.phase, state != nil { failure = message }
        return AgentComposerModelButtons(
            model: model, effort: effort, taskID: sessionID,
            load: {
                if isIdle {
                    await switcher.agentBecameIdle()
                } else {
                    await switcher.refresh()
                }
            },
            becameIdle: { await switcher.agentBecameIdle() },
            failure: failure, dismissFailure: { switcher.dismissFailure() })
    }

    private var composerActions: AgentComposerActions {
        let removesSavedChat = console.isSavedChat(agent.id)
        let offers = AgentDetailMenuOffers(
            capabilities: console.capabilities(for: agent.hostID), workspaceID: agent.agent.workspaceID,
            removesSavedChat: removesSavedChat)
        return AgentComposerActions(
            canBegin: session.staging.canBegin,
            attachLinkCount: 0,
            addImage: offers.attachments && program != .amp ? { presentationModel.sharedModals.present(\.isSelectingPhoto) } : nil,
            pasteImage: offers.attachments && program != .amp
                ? { session.pasteClipboard() } : nil,
            takePhoto: offers.attachments && program != .amp && ComposerCamera.isAvailable
                ? { presentationModel.sharedModals.present(\.isTakingPhoto) } : nil,
            addFile: offers.attachments && program != .amp ? { presentationModel.sharedModals.present(\.isSelectingFile) } : nil,
            showAttachLinks: {},
            startAgent: offers.newAgent ? { presentationModel.sharedModals.isStartingAgent = true } : nil,
            manageSnippets: { presentationModel.sharedModals.present(\.isManagingSnippets) },
            showSkills: skills != nil ? { presentationModel.sharedModals.isShowingSkillsPicker = true } : nil,
            showWorktreeDetails: nil,
            renameAgent: offers.renameAgent ? { presentationModel.sharedModals.isRenamingAgent = true } : nil,
            renameWorkspace: offers.renameWorkspace ? { presentationModel.sharedModals.isRenamingWorkspace = true } : nil,
            closeAgent: offers.close
                ? {
                    let request = console.closeRequest(for: agent)
                    guard request.asksFirst else {
                        Task { await performClose() }
                        return
                    }
                    presentationModel.closeRequest = request
                    presentationModel.isConfirmingClose = true
                } : nil,
            closeConfirmation: offers.close
                ? AgentCloseConfirmation(
                    title: title,
                    isPresented: $presentationModel.isConfirmingClose,
                    request: presentationModel.closeRequest,
                    workspace: liveAgent.workspaceLabel,
                    removeSavedChat: { if console.removeSavedChat(liveAgent) { onClosed() } },
                    closeAgent: { Task { await performClose() } })
                : nil,
            removesSavedChat: removesSavedChat)
    }

    private var sideChatActions: AgentComposerActions {
        let offersAttachments = AgentDetailMenuOffers(
            capabilities: console.capabilities(for: agent.hostID), workspaceID: agent.agent.workspaceID,
            removesSavedChat: console.isSavedChat(agent.id)
        ).attachments
        let present: (WritableKeyPath<AgentSurfaceModalState, Bool>) -> Void = {
            presentationModel.sharedModals.present($0, for: .sideQuestion)
        }
        return AgentComposerActions(
            canBegin: session.sideQuestionStaging.canBegin,
            attachLinkCount: 0,
            addImage: offersAttachments ? { present(\.isSelectingPhoto) } : nil,
            pasteImage: offersAttachments ? { session.pasteClipboard(into: .sideQuestion) } : nil,
            takePhoto: offersAttachments && ComposerCamera.isAvailable ? { present(\.isTakingPhoto) } : nil,
            addFile: offersAttachments ? { present(\.isSelectingFile) } : nil,
            showAttachLinks: {},
            startAgent: nil,
            manageSnippets: { present(\.isManagingSnippets) },
            showSkills: nil,
            showWorktreeDetails: nil,
            renameAgent: nil,
            renameWorkspace: nil,
            closeAgent: nil)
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
            presentation: presentationModel.composerKeyboardPresentation,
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
        if presentationModel.composerKeyboardPresentation == .tools, presentation != .tools {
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

    private func applyAfterAnswerMode() {
        guard AfterAnswerMode.current() == .next else { return }
        afterAnswerTask?.cancel()
        afterAnswerTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, isOnStage(), AfterAnswerMode.current() == .next else { return }
            guard let target = console.nextBlockedAgent(after: agent.id, hostFilter: hostFilter) else {
                AfterAnswerFeedback.shared.say(AfterAnswerLabelText.noOtherAgent)
                return
            }
            let title = AgentNotificationIdentity.title(
                workspace: target.agent.workspaceLabel, kind: target.agent.agent.kind)
            switchToAgent(target.agent.id)
            AfterAnswerFeedback.shared.say(
                AfterAnswerLabelText.wentTo(title, othersWaiting: target.othersWaiting))
        }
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
        presentationModel.openTerminalOverview(keyboardIsUp: keyboardIsUp)
    }

    private func pickFromTerminalOverview(_ pick: TerminalOverviewPick) {
        guard let workspaceDrawer else { return }
        let carriesKeyboard = presentationModel.terminalOverviewCarriesKeyboard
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
        sceneWindow?.topSafeAreaInset ?? mountedWindow.topSafeAreaInset ?? 0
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
                presentationModel.composerKeyboardDismissRequest += 1
                showFiles()
            })
        }
        if let portPreview, portPreview.isOffered {
            actions.append(AgentDetailHeaderAction(id: "ports", title: "Ports", systemImage: PortPreviewCopy.symbol) {
                presentationModel.composerKeyboardDismissRequest += 1
                portPreview.showPorts()
            })
        }
        if console.offersTitleRename(for: agent) {
            actions.append(AgentDetailHeaderAction(id: "rename", title: "Rename", systemImage: "pencil") {
                presentationModel.sharedModals.titleRename = console.titleRenameStore(for: liveAgent)
            })
        }
        if console.capabilities(for: agent.hostID).renamesExistingTabs, !console.isSavedChat(agent.id) {
            actions.append(AgentDetailHeaderAction(
                id: "rename-tab", title: "Rename Tab", systemImage: "rectangle.and.pencil.and.ellipsis"
            ) {
                let current = liveAgent
                presentationModel.sharedModals.tabRename = TabRenameRequest(hostID: current.hostID, tabID: current.agent.tabID,
                                                          label: current.tabLabel ?? "", instance: session.corePin.joined)
            })
        }
        if console.offersHandOff(for: agent) {
            actions.append(AgentDetailHeaderAction(id: "hand-off", title: "Hand Off", systemImage: HandOffCopy.symbol) {
                presentationModel.sharedModals.handOffRequest = HandOffRequest(source: liveAgent)
            })
        }
        let offers = AgentDetailMenuOffers(
            capabilities: console.capabilities(for: agent.hostID), workspaceID: agent.agent.workspaceID,
            removesSavedChat: console.isSavedChat(agent.id))
        if offers.movePane {
            actions.append(AgentDetailHeaderAction(id: "move-pane", title: "Move to Workspace", systemImage: MovePaneCopy.symbol) {
                presentationModel.sharedModals.movePaneRequest = MovePaneRequest(agent: liveAgent, instance: session.corePin.joined)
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
        if let sessionID = chatSessionID {
            actions.append(AgentDetailHeaderAction(
                id: "copy-session-id", title: "Copy Session ID", systemImage: PaneIDCopy.symbol,
                subtitle: PaneIDCopy.menuSubtitle(sessionID)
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
            presentationModel.sharedModals.closeErrorMessage = message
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

    var body: some View {
        ChatPinnedPromptBand(
            prompt: showsTimeline ? controls.pinnedPrompt : nil,
            trailingReserve: trailingReserve,
            textSize: textSize,
            font: font)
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
    private var lastShellTurns: [ChatTurn] = []
    private var lastTurnsRevision = 0
    private var entriesRevision = 0

    func resolve(
        generation: Int,
        revision: Int,
        turnsRevision: Int,
        history: BlockedHistory,
        outputs: ChatToolOutputs,
        shellCommands: ChatShellCommandHistory,
        rawEntries: [ChatEntry],
        rawTurns: [ChatTurn]
    ) -> (entries: [ChatEntry], turns: [ChatTurn], entriesRevision: Int) {
        let key = Key(
            generation: generation, revision: revision, history: history,
            outputs: outputs, shellCommands: shellCommands)
        let added = shellCommands.records.count + (history.terminalReply == nil ? 0 : 1)
        if lastKey == key, lastEntries.count == rawEntries.count + added {
            if lastTurnsRevision != turnsRevision {
                lastTurnsRevision = turnsRevision
                lastTurns = rawTurns + lastShellTurns
            }
            return (lastEntries, lastTurns, entriesRevision)
        }
        entriesRevision &+= 1
        let marked = outputs.marking(history.marking(rawEntries))
        let merged = shellCommands.merging(into: marked, turns: rawTurns)
        lastKey = key
        lastEntries = merged.entries
        lastTurns = merged.turns
        lastShellTurns = Array(merged.turns.dropFirst(rawTurns.count))
        lastTurnsRevision = turnsRevision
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

private struct SwarmPanelKey: Equatable, Sendable {
    var agent: ConsoleAgent
    var swarm: ObjectIdentifier
    var approvals: ChatSwarmApprovalFacts
    var isShown: Bool
    var offersActions: Bool
    var layout: ChatSwarmPanelLayout
    var isFullScreen: Bool
    var isCondensed: Bool
    var isHostConnected: Bool
    var isKeyboardUp: Bool
    var takesEscape: Bool
    var pinnedPromptBottom: CGFloat?
    var textSize: DynamicTypeSize
    var font: ChatFontOption
    var missingOutputText: String
    var offersFiles: Bool
    var offersPorts: Bool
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
    var isModelControlsEnabled: Bool
    var pendingModel: String?
    var pendingEffort: String?
    var switchingSettingRaw: Int?
    var allowsBypassPermissions: Bool
    var agyModelsCount: Int
    var codexChoicesCount: Int
    var showsBlockedCard: Bool
    var showsMemberCard: Bool
    var cardAllowance: CGFloat
    var isMemberWaiting: Bool
    var addressee: String?
    var offersEscape: Bool
    var keyboardPresentation: AgentComposerKeyboardPresentation
    var focusRequest: Int
    var keyboardDismissRequest: Int
    var keyboardIsLeaving: Bool
    var supportsCommandMode: Bool
    var sideChatAvailability: ChatSideQuestionRules.Availability
    var composerButtons: ComposerButtonLayout
    var sendToTargets: [SendToTarget]
    var offersMentions: Bool
    var suggestionCeiling: CGFloat
}

private struct ChatFloatingTimelineControlsOverlay: View {
    let controls: ChatFloatingControlsState
    let timeline: ChatTimelineModel
    let chat: AgentChatStore?
    let showsTimeline: Bool
    let isHoldingTopJump: Bool
    let onCollapseHeightChange: (CGFloat) -> Void
    let onArtifactHeightChange: (CGFloat) -> Void
    let showsSideChat: Bool
    let openSideChat: () -> Void
    let swarm: ChatSwarmStrip?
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
            if showsTimeline, isReady {
                HStack(alignment: .bottom, spacing: 0) {
                    if showsSideChat, let chat {
                        ChatSideChatButton(
                            isAnswering: chat.sideChat.isAnswering,
                            unreadCount: chat.sideChat.unreadCount,
                            open: openSideChat)
                    }
                    if let swarm {
                        ChatSwarmButton(strip: swarm)
                    }
                }
                .padding(.leading, -ChatMessageJumpControl.hitInset)
            }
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

private struct ChatBottomChromeHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value += nextValue()
    }
}

private struct ReportsBottomChromeHeight: ViewModifier {
    func body(content: Content) -> some View {
        content.background {
            GeometryReader { proxy in
                Color.clear.preference(key: ChatBottomChromeHeight.self, value: proxy.size.height)
            }
        }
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

private struct SwarmComposerWatch: ViewModifier {
    let chat: AgentChatStore?
    let composer: AgentComposerStore
    let holdsInput: Bool
    let isTyping: Bool
    let didSend: (AgentComposerStore.ChatSend) -> Void
    let didCheckSend: () -> Void

    private struct Busy: Equatable {
        let chat: ObjectIdentifier?
        let isBusy: Bool
    }

    private var busy: Busy {
        Busy(
            chat: chat.map(ObjectIdentifier.init),
            isBusy: holdsInput || composer.voice.showsRecorder
                || (isTyping && (!composer.draft.isEmpty || !composer.imageAttachments.isEmpty)))
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: busy, initial: true) { _, busy in
                chat?.memberApprovals.setBusy(busy.isBusy)
            }
            .onChange(of: composer.lastChatSend) { _, send in
                if let send { didSend(send) }
            }
            .onChange(of: composer.isCheckingSendToAgent) { _, isChecking in
                if !isChecking { didCheckSend() }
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
    let swarm: ChatSwarmStrip?
    let isStepsFolded: Bool
    let toggleStepsFold: () -> Void
    let openSteps: () -> Void
    let conversationStatus: ChatStripConversationStatus?
    let open: (String?) -> Void

    var body: some View {
        let work = chat.backgroundWork
        let transcript = chat.conversation.transcript
        let showsFinishedWork = work.showsFinishedInStrip(
            agentStatus: chat.agent.status,
            isHostConnected: isHostConnected,
            turns: transcript.turns,
            isRetired: chat.isFinishedBackgroundWorkRetiredFromStrip)
        let showsFinishedSteps = work.showsFinishedInStrip(
            agentStatus: chat.agent.status,
            isHostConnected: isHostConnected,
            turns: transcript.turns,
            isRetired: chat.isStripStepsRetired)
        let visibleSteps: ChatStepList? = transcript.steps.flatMap { steps in
            steps.showsInStrip(
                latestPromptOffset: transcript.latestPromptOffset,
                showsFinished: showsFinishedSteps,
                hasRunningBackgroundWork: work.hasUnfinished
            ) ? steps : nil
        }
        let isStepsRunning = isHostConnected && work.isLive && (chat.agent.status == .working || work.hasUnfinished)
        ChatBackgroundWorkStrip(
            work: work,
            isHostConnected: isHostConnected,
            isCondensed: isCondensed,
            showsFinishedWork: showsFinishedWork,
            isFolded: isFolded,
            toggleFold: toggleFold,
            open: open,
            swarm: swarm,
            steps: visibleSteps,
            isStepsRunning: isStepsRunning,
            isStepsFolded: isStepsFolded,
            toggleStepsFold: toggleStepsFold,
            openSteps: openSteps,
            conversationStatus: conversationStatus,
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
    let isSolid: Bool

    /// How much of the background covers rows at the Composer's bottom edge
    /// and below it.
    private static let floor: Double = 0.9
    /// How much covers them near the Composer's middle. Under half the floor,
    /// so rows keep most of their strength behind the input.
    private static let middle: Double = 0.36
    /// Further than any keyboard lifts the Composer; the window clips the rest.
    private static let tail: CGFloat = 1200

    var body: some View {
        let floor = isSolid ? 1 : Self.floor
        LinearGradient(
            stops: [
                .init(color: color.opacity(0), location: 0),
                .init(color: color.opacity(Self.middle), location: 0.45),
                .init(color: color.opacity(floor), location: isSolid ? 0.8 : 1),
            ],
            startPoint: .top, endPoint: .bottom)
        .overlay(alignment: .bottom) {
            color.opacity(floor)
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
                        .frame(height: reachesBand ? height : min(solid, height))
                    LinearGradient(
                        colors: [.black.opacity(strength), .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: reachesBand ? 0 : max(0, height - solid))
                    Spacer(minLength: 0)
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: reachesBand)
            }
            .frame(height: height, alignment: .top)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}




