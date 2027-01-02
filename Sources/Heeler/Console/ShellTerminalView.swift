import SwiftUI
import UIKit
import HeelerCore
import HeelerDomain

/// Local Agent Detail destination for one ordinary herdr shell terminal.
///
/// The keyboard follows the user across the screen change: a terminal opened
/// with the keyboard up comes up typing-ready, one opened with it down stays
/// down, and leaving for an Agent carries the state back the same way. The
/// intent travels through `TerminalKeyboardHandoff`, as Agent switches do.
///
/// The keyboard chrome is app-owned, the Composer's arrangement: the input row
/// sits above the keyboard as ordinary content, and Keys mode suppresses the
/// system keyboard behind an app-side dock at the measured keyboard footprint.
/// Nothing rides the keyboard itself, so switching modes cannot tear the row
/// down, and the IME's composition survives a round trip through Keys.
struct ShellTerminalView: View {
    let store: ShellTerminalStore
    let agentID: ConsoleAgent.ID
    let terminal: TerminalSettings
    let activity: AppActivityCoordinator
    let isReturning: Bool
    /// Nil hides the Close Terminal action entirely (previews, tests).
    var isClosingTerminal: Bool = false
    var onCloseTerminal: (@MainActor () -> Void)? = nil
    /// What Terminal Ended says instead of its own words.
    var finishedMessage: String? = nil
    var managesLifecycle = true
    /// False on a Host whose terminals have no Take Over: any viewer may type.
    var offersTakeOver = true
    var surfaceRetention: TerminalSurfaceRetention?
    var title = String(localized: "Terminal")
    var hostName: String?
    var backTitle = String(localized: "Back to Agent")
    /// The Pane's id for the More menu's Copy Pane ID. Nil hides the entry.
    var copyablePaneID: String? = nil
    var onRenameTab: (@MainActor () -> Void)? = nil
    var onMovePane: (@MainActor () -> Void)? = nil
    var onShowChanges: (@MainActor () -> Void)? = nil
    var onShowFiles: (@MainActor () -> Void)? = nil
    var onShowWorktreeDetails: (@MainActor () -> Void)? = nil
    var onRenameWorkspace: (@MainActor () -> Void)? = nil
    /// Edge-docked Workspace navigation; nil on surfaces with nowhere to route.
    var workspaceDrawer: WorkspaceTerminalDrawer?
    /// Carries the keyboard state in from the screen that opened this
    /// terminal and back out to the Agent it leaves for; nil (previews,
    /// tests) opens with the keyboard down.
    var keyboardHandoff: TerminalKeyboardHandoff? = nil
    /// Whether Back and Close Terminal land on `agentID`'s detail. False on
    /// the Console's terminal detail, whose Back returns to the Agent list.
    var backReturnsToAgent = true
    /// An Agent this shell has started, whose screen takes this one over by
    /// itself through `onAgentStarted`; see `leave(_:)`.
    var startedAgentID: ConsoleAgent.ID? = nil
    var onAgentStarted: (@MainActor (ConsoleAgent.ID) -> Void)? = nil
    /// Which Agents' screens open on Chat rather than their terminal, for a
    /// started Agent or a drawer row, and where a departure for one waits for
    /// the keyboard to go down; nil counts every Agent as opening on its
    /// terminal. See `leave(_:)`.
    var chatDepartures: AgentChatDepartures<AgentDeparture>? = nil
    var localScreen: (@MainActor (String) -> ANSIScreen?)? = nil
    var readScreenBatch: TerminalScreenBatch? = nil
    var hostLatency: (@MainActor () -> Duration?)? = nil
    /// The Host's assigned SSH Certificate Profile ID, if any, for certificate renewal in ended dialogs.
    var certificateProfileID: String? = nil
    /// Whether the Host's SSH connection is currently connected.
    var isHostConnected: Bool = true
    var sendTo: (@MainActor () -> AgentComposerSendTo?)? = nil
    var composerButtons = ComposerButtonLayout.standard
    let onBack: @MainActor () async -> Void

    /// An Agent's screen this one leaves for: one its shell started.
    enum AgentDeparture: Equatable {
        case started(ConsoleAgent.ID)

        var agentID: ConsoleAgent.ID {
            switch self {
            case .started(let id): id
            }
        }
    }

    @State private var keyboardControl = TerminalKeyboardControl()
    @State private var keyboardMode: TerminalKeyboardMode = .text
    @State private var keyboardInset = TerminalKeyboardInset()
    @State private var isConfirmingClose = false
    @State private var isConfirmingHeaderClose = false
    @State private var passwordPrompts = ShellTerminalPasswordPrompts()
    /// Where the size notice sits, away from where the output ends.
    @State private var sizeNoticeEdge: VerticalEdge = .top
    @State private var passwordRequest: ShellTerminalPasswordRequest?
    /// Whether the terminal takes the keyboard back once the password sheet
    /// has gone: it had it before, or a password went in and Return is next.
    @State private var passwordReturnsKeyboard = false
    @State private var certProfileStore = SSHCertificateProfileStore.shared
    @State private var certRenewal = SSHCertificateRenewalController()
    @State private var pendingCertRetry = false
    @Environment(\.portPreviewOpener) private var portPreview
    @Environment(\.themeAppearance) private var themeAppearance
    @Environment(\.scenePhase) private var scenePhase
    /// The scene root's window, known before this screen first renders.
    @Environment(\.sceneWindow) private var sceneWindow
    @Environment(\.detailCrossfade) private var detailCrossfade
    /// This view's own window, for hosts without a scene root.
    @State private var mountedWindow = WindowReference()
    @Environment(\.detailTopChromeInset) private var topChromeInset
    @Environment(\.detailBarRow) private var barRow
    @Environment(\.detailSurfaceEdges) private var surfaceEdges
    @Environment(\.revealDetailSidebar) private var revealDetailSidebar
    @Environment(\.showsDetailBackButton) private var showsBackButton
    @Environment(\.usesVerticalToolbar) private var usesVerticalToolbar
    /// Shared with Agent detail's header: folding it is one reading
    /// preference across both kinds of terminal.
    @AppStorage("agent.back-header-expanded") private var isBackHeaderExpanded = false
    /// The optional shortcut row above the input row. Its own preference,
    /// not Agent detail's input mode: hiding it here must not move every
    /// Agent back to the Composer. Off by default.
    @AppStorage(Self.shortcutRowDefaultsKey) private var isShortcutRowEnabled = false
    @AppStorage(ShellInputMode.defaultsKey) private var inputMode: ShellInputMode = .raw
    @State private var isComposerFocused = false
    @State private var composerNotice: String?
    @State private var isShowingTerminalOverview = false
    @State private var terminalOverviewKeyboard: TerminalKeyboardMode?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The window's own controls over this screen's top-leading corner, on
    /// a windowed iPad; see `onWindowControlsHeightChange`.
    @State private var windowControlsHeight: CGFloat = 0

    /// The status bar height of the window this terminal is in; see
    /// `AgentTerminalView.statusBarInset`.
    private var statusBarInset: CGFloat {
        sceneWindow?.topSafeAreaInset ?? mountedWindow.topSafeAreaInset ?? 0
    }

    private var terminalScreen: TerminalScreenView {
        var screen = TerminalScreenView(feed: store.terminalFeed)
        screen.retention = surfaceRetention
        screen.onSizeChanged = { cols, rows in
            store.viewDidResize(cols: cols, rows: rows)
        }
        screen.onSend = { [store, passwordPrompts] data in
            passwordPrompts.didSendInput(data)
            store.send(data)
        }
        screen.onScroll = { sequence, rows in
            store.scroll(sequence, rows: rows)
        }
        screen.onPaste = { text, bracketed in
            store.requestPaste(text, bracketedPaste: bracketed)
        }
        let surface = store.terminalID
        screen.onViewportTextChanged = { [store, passwordPrompts, noticeEdge = $sizeNoticeEdge] text in
            store.viewportTextDidChange(text, from: surface)
            passwordPrompts.viewportDidChange(text)
            if store.sizeNotice != nil || store.sizeReport?.isSetElsewhere == true {
                let edge = TerminalSizeNotice.edge(forViewport: text)
                if edge != noticeEdge.wrappedValue { noticeEdge.wrappedValue = edge }
            }
        }
        screen.keyboardControl = keyboardControl
        screen.isLocalInputEnabled = true
        // A session that takes no input, such as a Rex terminal's before its
        // first paint, scrolls its own history: a wheel report would have
        // nowhere to go.
        screen.isRemoteScrollEnabled = store.takesInput && store.terminalStatus == .live
        // Its last frame stands in for it: keys typed against that picture
        // go nowhere, while the terminal's own replies still reach it (#446).
        screen.holdsUserInput = store.lastFrame != nil
        // The first surface of this screen takes the keyboard only if the
        // screen it came from left it up. A later surface on the same screen
        // (a recovered pipeline) is a replacement, not an arrival: it keeps
        // whatever the user last asked this screen for, read from the surface
        // it replaces, which `TerminalKeyboardControl` still holds here.
        // When the keyboard is coming, the inset must already know the window
        // and expect it before UIKit posts the first will-show, or that frame
        // is dropped and Ghostty keeps rendering under the keyboard:
        // `WindowReader` reports the window from a sibling, whose order
        // against the surface's own `didMoveToWindow` is not guaranteed.
        let composes = inputMode == .composer
        screen.claimsKeyboard = { [keyboardInset, keyboardControl, keyboardHandoff, sceneWindow] in
            guard !composes else { return false }
            let claims: Bool
            if let previous = keyboardControl.terminal {
                claims = previous.wantsKeyboard
            } else {
                claims = keyboardHandoff?.consumeShellTerminal() ?? false
            }
            guard claims else { return false }
            if let window = sceneWindow?.window {
                keyboardInset.attach(to: window)
            }
            Self.prepareKeyboardMode(.text, inset: keyboardInset)
            return true
        }
        screen.theme = terminal.themes.terminalTheme(for: themeAppearance)
        screen.displayColors = terminal.themes.colors(for: themeAppearance)
        screen.fontSize = terminal.zoom.fontSize
        screen.fontFamily = terminal.fonts.familyName
        screen.onFontSizeChanged = { terminal.zoom.setFontSize($0) }
        return screen
    }

    /// The Composer's keyboard arithmetic, reused verbatim: Keys mode is the
    /// tools presentation, a raised system keyboard is the system one.
    private var keyboardPresentation: AgentComposerKeyboardPresentation {
        Self.keyboardPresentation(
            mode: keyboardMode,
            insetHeight: keyboardInset.height,
            keyboardIsUp: keyboardControl.isKeyboardUp || isComposerFocused)
    }

    /// Switching back to Text re-presents the system keyboard in place, and
    /// UIKit passes through a transient will-hide that zeroes the measured
    /// inset on the way — while the terminal keeps first responder the whole
    /// time. Deriving hidden from the height alone tore the input row down
    /// for that beat and let it ride back up with the keyboard. A real
    /// dismissal (a sheet, leaving the screen) resigns first responder before
    /// its will-hide, so the responder is what tells the two apart. Every
    /// transition that matters arrives with a height change, so rendering
    /// keyed off the observable inset still re-reads the responder in time.
    static func keyboardPresentation(
        mode: TerminalKeyboardMode,
        insetHeight: CGFloat,
        keyboardIsUp: Bool
    ) -> AgentComposerKeyboardPresentation {
        if mode == .controls { return .tools }
        if insetHeight > 0 || keyboardIsUp { return .system }
        return .hidden
    }

    private var keyboardLayout: AgentComposerKeyboardLayout {
        Self.keyboardLayout(
            inset: keyboardInset, presentation: keyboardPresentation)
    }

    /// A hardware keyboard attaching hides the system keyboard while the
    /// terminal keeps first responder, so Text stays `.system`; the
    /// confirmed dismissal is what releases its pin to the last footprint.
    static func keyboardLayout(
        inset: TerminalKeyboardInset,
        presentation: AgentComposerKeyboardPresentation
    ) -> AgentComposerKeyboardLayout {
        AgentComposerKeyboardLayout(
            currentHeight: inset.height,
            lastPresentedHeight: inset.lastPresentedHeight,
            presentation: presentation,
            softwareKeyboardDismissed: inset.releasesLastPresentedHeight)
    }

    /// Keys suppresses the system keyboard, so UIKit really hides it and the
    /// dismissal is confirmed while the dock is up. Returning to Text
    /// expects the keyboard again, keeping the pre-show pin until its frame
    /// arrives.
    static func prepareKeyboardMode(
        _ mode: TerminalKeyboardMode, inset: TerminalKeyboardInset
    ) {
        switch mode {
        case .controls:
            // Candidate bars publish transition-only frames while UIKit
            // removes the system keyboard; the dock keeps the last complete
            // measurement instead.
            inset.pauseHeightCapture()
        case .text:
            inset.resumeHeightCapture()
            inset.expectSoftwareKeyboard()
        }
    }

    private var isKeysDockPresented: Bool {
        keyboardMode == .controls
    }

    static let shortcutRowDefaultsKey = "shell-terminal.shortcut-row"

    /// The shortcut row shows while it is turned on and the system keyboard's
    /// Text mode is in use; the Keys keyboard already carries every key on it.
    static func showsShortcutRow(
        isEnabled: Bool, keyboardMode: TerminalKeyboardMode
    ) -> Bool {
        isEnabled && keyboardMode == .text
    }

    private var showsShortcutRow: Bool {
        Self.showsShortcutRow(isEnabled: isShortcutRowEnabled, keyboardMode: keyboardMode)
    }

    /// The shortcut row's place directly above the input row. It is fixed to
    /// the input row, which never moves, so only the row itself animates: it
    /// slides out from behind the input row's top edge, clipped there, and
    /// slides back behind it. Reduce Motion fades it instead.
    private var shortcutRowSlot: some View {
        ZStack {
            if showsShortcutRow {
                InputShortcutStripRow(
                    strip: InputShortcutStripPresentation(surface: .shellTerminal),
                    keyAccessibilityHint: String(localized: "Sends this key to the terminal"),
                    sendKey: keyboardControl.sendTerminalKey
                ) { _ in EmptyView() }
                .transition(
                    reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        // Full width even while empty, or the clip would cut the outgoing
        // row off before it slides away.
        .frame(maxWidth: .infinity)
        .frame(height: InputChromeLayout.shortcutRowHeight)
        .clipped()
        .alignmentGuide(.top) { $0[.bottom] }
        .animation(reduceMotion ? nil : .snappy(duration: 0.24), value: showsShortcutRow)
    }

    private func moreMenu(isCircular: Bool = false) -> ShellTerminalMoreMenu {
        ShellTerminalMoreMenu(
            title: title,
            backTitle: backTitle,
            isReturning: isReturning,
            isClosingTerminal: isClosingTerminal,
            onBack: { Task { await goBack() } },
            canEnterPassword: store.canInsertPassword,
            onEnterPassword: openPasswordSheet,
            inputMode: inputMode,
            onToggleInputMode: { setInputMode(inputMode.other) },
            isCircular: isCircular,
            copyablePaneID: copyablePaneID,
            isConfirmingClose: $isConfirmingClose,
            onCloseTerminal: onCloseTerminal == nil
                ? nil : { closeTerminal() })
    }

    private var inputRow: ShellTerminalInputRow {
        ShellTerminalInputRow(
            mode: Binding(
                get: { keyboardMode },
                set: { setKeyboardMode($0) }),
            paste: { keyboardControl.paste($0) },
            isKeyboardUp: isKeyboardShown,
            toggleKeyboard: toggleKeyboard,
            isShortcutRowEnabled: $isShortcutRowEnabled,
            more: moreMenu())
    }

    @ViewBuilder
    private var inputChrome: some View {
        if inputMode == .composer {
            composerRow
        } else {
            inputRow
        }
    }

    private var composerPresentation: ShellComposerPresentation {
        ShellComposerPresentation(
            passwordPromptIsOffered: passwordPrompts.offered != nil,
            takesInput: store.takesInput,
            draft: store.composerDraft.text,
            returnIsPending: passwordPrompts.showsEnteredNotice,
            hasRecipient: store.composerDraft.recipient != nil,
            voiceBlocksSend: store.composerDraft.voice.blocksSend)
    }

    private var composerRow: ShellComposerRow {
        ShellComposerRow(
            draft: store.composerDraft,
            presentation: composerPresentation,
            isFocused: $isComposerFocused,
            keyboardPresentation: keyboardPresentation,
            isKeysShown: keyboardMode == .controls,
            isKeyboardUp: isKeyboardShown,
            notice: composerNotice,
            more: moreMenu(isCircular: true),
            buttonLayout: composerButtons,
            sendTo: sendTo,
            keyboardInset: keyboardInset,
            toggleKeys: {
                setKeyboardMode(keyboardMode == .controls ? .text : .controls)
            },
            toggleKeyboard: toggleKeyboard,
            useDirectInput: { setInputMode(.raw) },
            send: sendComposerDraft)
    }

    var body: some View {
        terminalScreen
            .portPreviewLinks(portPreview) { hideKeyboard() }
            .id(store.terminalID)
            // Right over the terminal it stands in for, under everything
            // else. The header draws no status without a title, so the
            // picture says what is happening itself (#446).
            .overlay {
                if let frame = store.lastFrame {
                    TerminalLastFrameCover(
                        frame: frame, background: themePalette.background,
                        status: connectionRecoveryTitle, foreground: themePalette.foreground)
                }
            }
            // Over the output, above the input row; the status dialog, the
            // drawers and the back header stay on top of it.
            .modifier(TerminalSizeNoticeOverlay(
                store: store, palette: themePalette,
                colorScheme: terminal.themes.selection(for: themeAppearance)
                    .chromeColorScheme(for: themeAppearance),
                edge: sizeNoticeEdge, top: sizeNoticeTop - terminalTopInset,
                bottom: sizeNoticeBottom))
            .onChange(of: store.sizeNotice != nil, initial: true) { _, hasNotice in
                if hasNotice {
                    let edge = TerminalSizeNotice.edge(forViewport: store.localViewportText ?? "")
                    if edge != sizeNoticeEdge { sizeNoticeEdge = edge }
                }
            }
            .overlay(alignment: .bottomTrailing) { passwordOverlay }
            .overlay { statusOverlay }
            // Above the status dialog, whose dim would take every touch
            // meant for the handle, when an ended terminal's next step is
            // often another of the Workspace's terminals.
            .overlay {
                if let workspaceDrawer, !isBackHeaderExpanded {
                    workspaceDrawer.opening(openTerminalOverview).palette(themePalette)
                }
            }
            // The input row and controls dock must stay above the edge
            // gesture's hit region, including their leftmost buttons.
            // Beside a sidebar the split view's own swipe brings it out,
            // following the finger; a strip here would take the touch first.
            .overlay(alignment: .leading) {
                if !usesSystemBackSwipe, revealDetailSidebar == nil {
                    ShellTerminalEdgeBackGesture(isEnabled: !isReturning) { await goBack() }
                }
            }
            // Always present, keyboard up or down: with no title bar, its
            // More menu is the only visible way back or to Close Terminal.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                inputChrome
                    .overlay(alignment: .top) { shortcutRowSlot }
                    // Reserved outside the slot's animation, so the terminal
                    // resizes in one step, as it does for the keyboard.
                    .padding(
                        .top, showsShortcutRow ? InputChromeLayout.shortcutRowHeight : 0)
                    // On the keyboard while it opens and closes, as Agent
                    // detail's Composer; the Keys dock is not a keyboard that
                    // moves.
                    .ridesKeyboard(
                        keyboardInset, layoutInset: keyboardLayout.contentInset,
                        isEnabled: !isKeysDockPresented)
            }
            .padding(.bottom, keyboardLayout.contentInset)
            // This dock is always present at the system keyboard's last
            // complete height. In Text mode it is transparent behind the
            // system keyboard; in Keys mode it is already in place when UIKit
            // removes its native candidate row, so no intermediate gap is
            // ever exposed. See the Composer's tools dock, which this mirrors.
            .overlay(alignment: .bottom) {
                if keyboardPresentation != .hidden {
                    ShellTerminalKeysDock(
                        settings: terminal,
                        height: keyboardLayout.availableToolsHeight,
                        control: keyboardControl)
                    .opacity(isKeysDockPresented ? 1 : 0)
                    .disabled(!isKeysDockPresented)
                    .allowsHitTesting(isKeysDockPresented)
                    .accessibilityElement(children: isKeysDockPresented ? .contain : .ignore)
                    .accessibilityHidden(!isKeysDockPresented)
                }
            }
            // Keyboard avoidance is owned by `TerminalKeyboardInset`; UIKit's
            // keyboard safe area would resize Ghostty a second time.
            .ignoresSafeArea(.keyboard, edges: .bottom)
            // No title bar, as on Agent detail: the navigation bar stays
            // only as the owner of the status bar appearance, and this inset
            // keeps terminal output below the system clock.
            .padding(.top, terminalTopInset)
            .overlay(alignment: .top) {
                AgentDetailHeader(
                    palette: themePalette,
                    isExpanded: $isBackHeaderExpanded,
                    onBack: showsBackButton && !usesVerticalToolbar
                        ? {
                            guard !isReturning else { return }
                            Task { await goBack() }
                        } : nil,
                    backMenuAction: headerBackMenuAction,
                    actions: backHeaderActions,
                    status: connectionRecoveryTitle.map { AgentDetailHeaderStatus(title: $0) },
                    controlPlacement: headerControlPlacement)
                .environment(
                    \.colorScheme,
                    terminal.themes.selection(for: themeAppearance)
                        .chromeColorScheme(for: themeAppearance))
                .padding(.horizontal, 12)
                .padding(.top, backHeaderTop)
            }
            .onWindowControlsHeightChange { windowControlsHeight = $0 }
            .background {
                // Keyboard geometry and the status bar inset follow this
                // view's own window, not whichever window of the app is key.
                // The reader also anchors the keyboard measurement to this
                // screen's own bottom edge, which a tab bar can hold above
                // the window's (see `TerminalKeyboardInset.contentBottomInset`).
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
            // Through every safe-area region, as Agent detail's surface.
            .background {
                terminal.themes.selection(for: themeAppearance)
                    .surfaceBackground(for: themeAppearance)
                    .ignoresSafeArea(.all, edges: surfaceEdges)
            }
            .ignoresSafeArea(.container, edges: .top)
            .toolbarColorScheme(
                terminal.themes.selection(for: themeAppearance)
                    .chromeColorScheme(for: themeAppearance),
                for: .navigationBar
            )
            .interactivePopGestureEnabled(usesSystemBackSwipe)
            .detailHeaderNavigationBar(headerControlPlacement)
            .detailHeaderBarControls(
                headerControlPlacement, palette: themePalette,
                isExpanded: $isBackHeaderExpanded,
                actions: backHeaderActions,
                onBack: showsBackButton && usesVerticalToolbar
                    ? {
                        guard !isReturning else { return }
                        Task { await goBack() }
                    } : nil,
                backMenuAction: headerBackMenuAction)
            .prioritizesVerticalDetailToolbar()
            .sheet(
                isPresented: Binding(
                    get: { store.pendingPaste != nil },
                    set: { if !$0 { store.cancelPaste() } })
            ) {
                pasteReviewSheet
            }
            .sheet(item: $passwordRequest, onDismiss: passwordSheetDidDismiss) { request in
                ShellTerminalPasswordSheet(
                    prompt: request.prompt,
                    canInsert: store.canInsertPassword,
                    onInsert: insertPassword,
                    onCancel: { passwordRequest = nil })
            }
            .alert(
                "Paste Blocked",
                isPresented: Binding(
                    get: { store.pasteErrorMessage != nil },
                    set: { if !$0 { store.clearPasteError() } })
            ) {
                Button("OK", role: .cancel) { store.clearPasteError() }
            } message: {
                Text(store.pasteErrorMessage ?? "")
            }
            .modifier(ConsoleDetailPresentationRegistration(
                agentID: agentID,
                isPresenting: isConfirmingClose || isConfirmingHeaderClose || store.pendingPaste != nil
                    || store.pasteErrorMessage != nil || passwordRequest != nil
                    || isShowingTerminalOverview || certRenewal.pendingManualPaste != nil))
            .sshCertificateRenewalSheets(controller: certRenewal)
            .retryAfterCertificateReconnect(pending: $pendingCertRetry, isHostConnected: isHostConnected) {
                store.retryTerminal()
            }
            .workspaceTerminalOverview(
                isPresented: $isShowingTerminalOverview, scope: .terminals,
                drawer: workspaceDrawer,
                screenColors: {
                    terminal.themes.selection(for: themeAppearance).screenColors(for: themeAppearance)
                },
                localScreen: localScreen,
                readBatch: readScreenBatch,
                hostLatency: hostLatency,
                onPick: pickFromTerminalOverview)
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { keepLastFrame() }
            }
            .onChange(of: activity.activationCount, initial: true) { _, _ in
                store.didBecomeActive(
                    activation: activity.activationCount,
                    afterPossibleSuspension: activity.lastAbsenceMayHaveSuspended)
            }
            // A recovered terminal is a fresh surface that starts in Text and
            // decides the keyboard itself from the user's last intent (see
            // `claimsKeyboard`); app-side mode state has to follow it back to
            // Text without raising anything on its own.
            .onChange(of: store.terminalID) { _, _ in
                setKeyboardMode(.text, restoresSystemKeyboard: false)
                passwordPrompts.reset()
            }
            // On iPad the Keys dock stands without a responder, so a tap on
            // the terminal's input row asks for the system keyboard.
            .onChange(of: keyboardControl.isFirstResponder) { _, isUp in
                guard isUp, keyboardMode == .controls,
                      TerminalKeyboardMode.controlsReleaseFirstResponder
                else { return }
                setKeyboardMode(.text)
            }
            .onChange(of: isComposerFocused) { _, isUp in
                guard isUp, keyboardMode == .controls,
                      TerminalKeyboardMode.controlsReleaseFirstResponder
                else { return }
                setKeyboardMode(.text)
            }
            .onChange(of: store.composerDraft.text) { _, _ in
                composerNotice = nil
            }
            .onAppear {
                detailCrossfade?.contentDidAppear()
                // A keyboard inherited from the previous screen is already
                // up: lay the input row out above it from the first frame.
                if let window = sceneWindow?.window {
                    keyboardInset.inheritPresentedKeyboard(in: window)
                }
                if inputMode == .composer, composerPresentation.acceptsTyping,
                    keyboardHandoff?.consumeShellTerminal() == true
                {
                    Self.prepareKeyboardMode(.text, inset: keyboardInset)
                    isComposerFocused = true
                }
                if managesLifecycle { store.rejoin() }
            }
            .onDisappear {
                // A departure the next screen inherits the keyboard from
                // keeps first responder until that screen claims it: a
                // dismissal here would start UIKit's hide, and the claim
                // could only re-present the keyboard once it had dropped.
                if keyboardHandoff?.isArmed != true {
                    keyboardControl.dismissKeyboard()
                    isComposerFocused = false
                }
                if managesLifecycle { store.leave() }
            }
            .onChange(of: startedAgentID, initial: true) { _, id in
                if let id, onAgentStarted != nil { leave(.started(id)) }
            }
    }

    private var baseTopInset: CGFloat {
        max(statusBarInset, topChromeInset, windowControlsHeight)
    }

    private var terminalTopInset: CGFloat {
        AgentDetailHeader.terminalTopInset(
            baseTopInset: baseTopInset, barRow: barRow, controlPlacement: headerControlPlacement)
    }

    private var backHeaderTop: CGFloat {
        AgentDetailHeader.top(outputTop: baseTopInset, barRow: barRow)
    }

    /// Below the back header's row, or the bar it shares, and the output's
    /// top edge.
    private var sizeNoticeTop: CGFloat {
        max(backHeaderTop + AgentDetailHeader.controlSize, terminalTopInset) + 8
    }

    /// Above the output's bottom edge, and above the password button while
    /// it shows there: 44 points of touch area and the 4 under it.
    private var sizeNoticeBottom: CGFloat {
        showsPasswordButton || showsPasswordEnteredNotice ? 44 + 4 + 8 : 8
    }

    private var showsPasswordButton: Bool {
        passwordPrompts.offered != nil && store.canInsertPassword && passwordRequest == nil
    }

    private var showsPasswordEnteredNotice: Bool {
        passwordPrompts.showsEnteredNotice && store.canInsertPassword && passwordRequest == nil
    }

    private var headerSharesBar: Bool { AgentDetailHeader.levelsWithBar(barRow) }

    private var headerControlPlacement: AgentDetailHeaderControlPlacement {
        AgentDetailHeaderControlPlacement(
            headerSharesBar: headerSharesBar, usesVerticalToolbar: usesVerticalToolbar)
    }

    /// A terminal pushed over the Console list goes back the system's way,
    /// following the finger. One opened from an Agent stands in for that
    /// Agent on the same screen, so a system swipe there would leave the
    /// Agent too; it keeps the edge gesture that returns to it. Beside a
    /// sidebar neither applies: the split view's swipe brings the list out.
    private var usesSystemBackSwipe: Bool {
        showsBackButton && !backReturnsToAgent
    }

    private var headerBackMenuAction: AgentDetailHeaderBackAction? {
        guard !usesVerticalToolbar, showsBackButton || backReturnsToAgent else { return nil }
        return AgentDetailHeaderBackAction(title: backTitle, isDisabled: isReturning) {
            guard !isReturning else { return }
            Task { await goBack() }
        }
    }

    private var backHeaderActions: [AgentDetailHeaderAction] {
        Self.headerActions(
            showTerminals: workspaceDrawer == nil ? nil : { openTerminalOverview() },
            showPorts: portPreview.flatMap { preview in
                preview.isOffered
                    ? {
                        hideKeyboard()
                        preview.showPorts()
                    } : nil
            },
            showChanges: onShowChanges.map { show in
                {
                    hideKeyboard()
                    show()
                }
            },
            showFiles: onShowFiles.map { show in
                {
                    hideKeyboard()
                    show()
                }
            },
            showWorktreeDetails: onShowWorktreeDetails.map { show in
                {
                    hideKeyboard()
                    show()
                }
            },
            renameWorkspace: onRenameWorkspace.map { rename in
                {
                    hideKeyboard()
                    rename()
                }
            },
            renameTab: onRenameTab.map { rename in
                {
                    hideKeyboard()
                    rename()
                }
            },
            movePane: onMovePane.map { move in
                {
                    hideKeyboard()
                    move()
                }
            },
            copyablePaneID: copyablePaneID,
            closeConfirmation: onCloseTerminal == nil ? nil : AgentDetailHeaderConfirmation(
                title: "Close Terminal?",
                confirmLabel: "Close Terminal",
                message: Self.closeConfirmationMessage,
                isPresented: $isConfirmingHeaderClose,
                confirm: { closeTerminal() }),
            isCloseDisabled: isClosingTerminal || isReturning)
    }

    static func headerActions(
        showTerminals: (() -> Void)?,
        showPorts: (() -> Void)?,
        showChanges: (() -> Void)? = nil,
        showFiles: (() -> Void)? = nil,
        showWorktreeDetails: (() -> Void)? = nil,
        renameWorkspace: (() -> Void)? = nil,
        renameTab: (() -> Void)?,
        movePane: (() -> Void)?,
        copyablePaneID: String?,
        closeConfirmation: AgentDetailHeaderConfirmation?,
        isCloseDisabled: Bool
    ) -> [AgentDetailHeaderAction] {
        var actions: [AgentDetailHeaderAction] = []
        if let showTerminals {
            actions.append(AgentDetailHeaderAction(
                id: "terminals", title: "Overview", systemImage: "square.grid.2x2",
                showsInRow: true, perform: showTerminals))
        }
        if let showChanges {
            actions.append(AgentDetailHeaderAction(
                id: "changes", title: "Changes", systemImage: "arrow.triangle.branch",
                showsInRow: true, perform: showChanges))
        }
        if let showFiles {
            actions.append(AgentDetailHeaderAction(
                id: "files", title: "Files", systemImage: "folder",
                showsInRow: true, perform: showFiles))
        }
        if let showPorts {
            actions.append(AgentDetailHeaderAction(
                id: "ports", title: "Ports", systemImage: PortPreviewCopy.symbol, perform: showPorts))
        }
        if let renameTab {
            actions.append(AgentDetailHeaderAction(
                id: "rename-tab", title: "Rename Tab", systemImage: "rectangle.and.pencil.and.ellipsis",
                perform: renameTab))
        }
        if let movePane {
            actions.append(AgentDetailHeaderAction(
                id: "move-pane", title: "Move to Workspace", systemImage: MovePaneCopy.symbol,
                perform: movePane))
        }
        if let copyablePaneID {
            actions.append(AgentDetailHeaderAction(
                id: "copy-pane-id", title: "Copy Pane ID", systemImage: PaneIDCopy.symbol,
                subtitle: copyablePaneID
            ) {
                PaneIDCopy.copy(copyablePaneID)
            })
        }
        if let showWorktreeDetails {
            actions.append(AgentDetailHeaderAction(
                id: "worktree-details", title: "Worktree Details", systemImage: "arrow.triangle.branch",
                isInTerminalMenu: true, perform: showWorktreeDetails))
        }
        if let renameWorkspace {
            actions.append(AgentDetailHeaderAction(
                id: "rename-workspace", title: "Rename Workspace", systemImage: "pencil.line",
                isInTerminalMenu: true, perform: renameWorkspace))
        }
        if let closeConfirmation {
            actions.append(AgentDetailHeaderAction(
                id: "close-terminal", title: "Close Terminal", systemImage: "trash",
                isInTerminalMenu: true, role: .destructive, isDisabled: isCloseDisabled, confirmation: closeConfirmation
            ) {
                closeConfirmation.isPresented.wrappedValue = true
            })
        }
        return actions
    }

    static var closeConfirmationMessage: String {
        String(localized: "This closes the pane on the Host, ending anything running in it. Going Back instead leaves it for desktop handoff.")
    }

    /// `restoresSystemKeyboard` is false when Text follows a fresh surface
    /// rather than the user leaving Keys: nothing was raised to bring back.
    private func setKeyboardMode(
        _ mode: TerminalKeyboardMode, restoresSystemKeyboard: Bool = true
    ) {
        guard mode != keyboardMode else { return }
        // The input row already rests on the Keys dock's footprint, which the
        // returning system keyboard takes over; it must not ride that up.
        if keyboardMode == .controls {
            keyboardInset.skipKeyboardRideLeavingToolsDock()
        }
        let expectsSystemKeyboard =
            mode == .text && restoresSystemKeyboard
            && (inputMode != .composer || composerPresentation.acceptsTyping)
        if mode == .controls {
            Self.prepareKeyboardMode(.controls, inset: keyboardInset)
        } else if expectsSystemKeyboard {
            Self.prepareKeyboardMode(.text, inset: keyboardInset)
        } else {
            keyboardInset.resumeHeightCapture()
        }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            keyboardMode = mode
        }
        keyboardControl.setKeyboardMode(mode)
        // See `TerminalKeyboardMode.controlsReleaseFirstResponder`.
        guard TerminalKeyboardMode.controlsReleaseFirstResponder else { return }
        switch mode {
        case .controls:
            keyboardControl.dismissKeyboard()
            if inputMode == .composer { isComposerFocused = false }
        case .text:
            guard restoresSystemKeyboard else { return }
            if inputMode == .composer {
                isComposerFocused = composerPresentation.acceptsTyping
            } else if !keyboardControl.isFirstResponder {
                keyboardControl.requestKeyboard()
            }
        }
    }

    /// The keyboard toggle's glyph: the Keys dock counts as a keyboard, and
    /// a measured inset covers UIKit's show before first responder lands.
    private var isKeyboardShown: Bool {
        isKeyboardUpForHandoff || keyboardInset.height > 0
    }

    /// Hides whichever keyboard is up or raises the system one, as the Agent
    /// switcher's toggle does.
    private func toggleKeyboard() {
        if isKeyboardUpForHandoff {
            hideKeyboard()
        } else if inputMode == .composer {
            isComposerFocused = composerPresentation.acceptsTyping
        } else {
            keyboardControl.requestKeyboard()
        }
    }

    /// Hides whichever keyboard is up, Keys included.
    private func hideKeyboard() {
        if keyboardMode == .controls {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                keyboardMode = .text
            }
            // Not `prepareKeyboardMode(.text)`: nothing is coming back up.
            keyboardInset.resumeHeightCapture()
            keyboardControl.setKeyboardMode(.text)
        }
        keyboardControl.dismissKeyboard()
        isComposerFocused = false
    }

    /// An Agent's screen takes this one over: one this shell started,
    /// seconds after the Enter that started it. Its terminal takes the keyboard over; Chat
    /// comes in once the keyboard has gone down, and the screen around this
    /// one brings it in (`AgentKeyboardDeparture`).
    private func leave(_ departure: AgentDeparture) {
        chatDepartures?.awaitingKeyboardHide.wrappedValue = nil
        guard let chatDepartures, chatDepartures.opensOnChat(departure.agentID),
              isKeyboardUpForHandoff
        else {
            armAgentKeyboardHandoffIfKeyboardIsUp(for: departure.agentID)
            complete(departure)
            return
        }
        // A hardware keyboard or the Keys dock leaves nothing for UIKit to
        // animate. Waiting is set before the hide, which may report at once.
        let animatesHide = keyboardInset.height > 0
        if animatesHide { chatDepartures.awaitingKeyboardHide.wrappedValue = departure }
        hideKeyboard()
        if !animatesHide { complete(departure) }
    }

    /// Routes a departure that has nothing to wait for.
    private func complete(_ departure: AgentDeparture) {
        switch departure {
        case .started(let id):
            onAgentStarted?(id)
        }
    }

    /// Confirmed Close Terminal: the keyboard state goes back to the Agent
    /// as it does on Back.
    private func closeTerminal() {
        if backReturnsToAgent {
            armAgentKeyboardHandoffIfKeyboardIsUp(for: agentID)
        }
        onCloseTerminal?()
    }

    /// Back leaves for the Agent (or the Console): the keyboard state goes
    /// with it, captured before the screen is torn down.
    private func goBack() async {
        if backReturnsToAgent {
            armAgentKeyboardHandoffIfKeyboardIsUp(for: agentID)
        }
        await onBack()
    }

    /// The Keys dock counts as up: on iPad it stands without a responder.
    private var isKeyboardUpForHandoff: Bool {
        keyboardControl.isKeyboardUp || isComposerFocused || keyboardMode == .controls
    }

    private func armAgentKeyboardHandoffIfKeyboardIsUp(for id: ConsoleAgent.ID) {
        guard let keyboardHandoff, isKeyboardUpForHandoff else { return }
        keyboardHandoff.arm(for: id, mode: keyboardMode == .controls ? .controls : .text)
    }

    private func armShellTerminalKeyboardHandoff(_ carriesKeyboard: Bool) {
        guard let keyboardHandoff else { return }
        if carriesKeyboard {
            keyboardHandoff.armShellTerminal()
        } else {
            keyboardHandoff.cancelShellTerminal()
        }
    }

    private func openTerminalOverview() {
        terminalOverviewKeyboard = isKeyboardUpForHandoff ? (keyboardMode == .controls ? .controls : .text) : nil
        hideKeyboard()
        isShowingTerminalOverview = true
    }

    private func pickFromTerminalOverview(_ pick: TerminalOverviewPick) {
        guard let workspaceDrawer else { return }
        let keyboard = terminalOverviewKeyboard
        switch pick {
        case .terminal(let target):
            if let agentID = target.agentID {
                if let keyboard, let keyboardHandoff {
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

    private var themePalette: TerminalThemePalette {
        terminal.themes.selection(for: themeAppearance).palette(for: themeAppearance)
    }

    @ViewBuilder
    private var passwordOverlay: some View {
        Group {
            if showsPasswordButton {
                ShellTerminalPasswordButton(palette: themePalette, action: openPasswordSheet)
                    .padding(.trailing, MessageJumpPlacement.trailingPadding)
                    .padding(.bottom, 4)
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
            } else if showsPasswordEnteredNotice {
                ShellTerminalPasswordEnteredNotice(palette: themePalette)
                    .padding(.horizontal, MessageJumpPlacement.trailingPadding)
                    .padding(.bottom, 4)
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
            }
        }
        .animation(
            reduceMotion ? nil : .snappy(duration: 0.22),
            value: showsPasswordButton ? 1 : (showsPasswordEnteredNotice ? 2 : 0))
    }

    private func openPasswordSheet() {
        guard passwordRequest == nil else { return }
        passwordReturnsKeyboard = isKeyboardUpForHandoff
        passwordRequest = ShellTerminalPasswordRequest(prompt: passwordPrompts.onScreen)
    }

    private func insertPassword(_ password: String) -> Bool {
        guard store.insertPassword(password) else { return false }
        passwordPrompts.didFill()
        passwordReturnsKeyboard = true
        passwordRequest = nil
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        AccessibilityNotification.Announcement(
            String(localized: "Password entered, press Return")).post()
        return true
    }

    /// The sheet's field took first responder from the terminal. Return is
    /// the next key after an insert, so the terminal takes the keyboard back;
    /// iPad's Keys dock stands without a responder and keeps its own Return.
    private func passwordSheetDidDismiss() {
        defer { passwordReturnsKeyboard = false }
        guard passwordReturnsKeyboard, !keyboardControl.isFirstResponder else { return }
        if keyboardMode == .controls, TerminalKeyboardMode.controlsReleaseFirstResponder { return }
        if inputMode == .composer {
            isComposerFocused = composerPresentation.acceptsTyping
        } else {
            keyboardControl.requestKeyboard()
        }
    }

    private func setInputMode(_ mode: ShellInputMode) {
        guard mode != inputMode else { return }
        composerNotice = nil
        inputMode = mode
        let takesKeyboard = keyboardMode == .text || !TerminalKeyboardMode.controlsReleaseFirstResponder
        switch mode {
        case .composer:
            isComposerFocused = takesKeyboard && composerPresentation.acceptsTyping
            if !isComposerFocused { keyboardControl.dismissKeyboard() }
        case .raw:
            isComposerFocused = false
            if keyboardMode == .text { keyboardControl.requestKeyboard() }
        }
    }

    private func sendComposerDraft() {
        composerNotice = nil
        guard composerPresentation.canSend else { return }
        if passwordPrompts.showsEnteredNotice || !composerPresentation.hasDraft {
            keyboardControl.sendTerminalKey(.enter)
            passwordPrompts.didSendInput(Data([0x0D]))
            return
        }
        keyboardControl.noteReliableInputBegan()
        switch store.sendComposerDraft() {
        case .sent:
            passwordPrompts.didSendInput(Data([0x0D]))
        case .refused(let refusal):
            composerNotice = refusal.message
        }
    }

    private var connectionRecoveryTitle: String? {
        if store.terminalStatus == .reconnecting, store.hasRenderedOutput {
            return String(localized: "Reconnecting…")
        }
        // The last frame stands in for the terminal a foreground return is
        // rebuilding: the picture's small status says so in place of the full
        // connecting card, which the title being set keeps away (#446).
        if store.lastFrame != nil { return String(localized: "Reconnecting…") }
        return nil
    }

    /// Takes a picture of the terminal as it last drew, for a return after a
    /// possible suspension to show while it rebuilds the terminal (#446).
    /// The store keeps it only from a live terminal that has drawn.
    private func keepLastFrame() {
        guard store.terminalStatus == .live, store.hasRenderedOutput,
            let view = keyboardControl.terminal, let frame = TerminalLastFrame.capture(view)
        else { return }
        store.keepLastFrame(frame)
    }

    @ViewBuilder
    private var statusOverlay: some View {
        if connectionRecoveryTitle == nil,
            let presentation = TerminalStatusPresentation(status: store.terminalStatus)
        {
            switch presentation.kind {
            case .connecting:
                HostLinkStatus(
                    link: presentation.hostLink,
                    hostName: hostName,
                    title: presentation.title,
                    detail: presentation.message,
                    theme: terminal.themes.selection(for: themeAppearance),
                    appearance: themeAppearance,
                    backdrop: true)
            case .ended:
                if !isHostConnected,
                    let certIssue = certProfileStore.actionableIssue(forProfileID: certificateProfileID)
                {
                    SSHCertificateTerminalStatusDialog(
                        issue: certIssue,
                        controller: certRenewal,
                        hostName: hostName,
                        palette: themePalette,
                        sourceID: "shellTerminal.\(agentID.hostID.uuidString)",
                        accessibilityID: "shellTerminal.renewCertificate",
                        onRenewed: { _, _ in pendingCertRetry = true }
                    ) {
                        if !managesLifecycle, offersTakeOver {
                            Button("Take Over") { store.takeOverTerminal() }
                                .buttonStyle(.terminalStatusSecondary)
                                .accessibilityHint("Disconnects another client's attachment to this terminal")
                        }
                    }
                } else {
                    TerminalStatusDialog(
                        systemImage: "cable.connector.slash",
                        title: presentation.title,
                        message: presentation.message,
                        palette: themePalette
                    ) {
                        Button("Reattach") { store.retryTerminal() }
                            .buttonStyle(.terminalStatusPrimary)
                        if !managesLifecycle, offersTakeOver {
                            Button("Take Over") { store.takeOverTerminal() }
                                .buttonStyle(.terminalStatusSecondary)
                                .accessibilityHint("Disconnects another client's attachment to this terminal")
                        }
                    }
                }
            case .finished:
                TerminalStatusDialog(
                    systemImage: "stop.circle",
                    title: presentation.title,
                    message: finishedMessage ?? presentation.message,
                    palette: themePalette)
            }
        }
    }

    @ViewBuilder
    private var pasteReviewSheet: some View {
        if let review = store.pendingPaste {
            NavigationStack {
                VStack(alignment: .leading, spacing: 12) {
                    Text("\(review.lineCount) lines, \(review.characterCount) characters")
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
                        Button("Cancel", role: .cancel) { store.cancelPaste() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Paste") { store.confirmPaste() }
                            .disabled(!store.canConfirmPaste)
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
    }
}

/// The shell terminal's navigation, folded into the input row's More button
/// now that the surface has no title bar. The terminal's title heads the menu
/// so the path is still readable.
struct ShellTerminalMoreMenu: View {
    let title: String
    let backTitle: String
    let isReturning: Bool
    let isClosingTerminal: Bool
    let onBack: () -> Void
    var canEnterPassword = false
    /// Opens the password sheet. Nil hides the entry (previews, tests).
    var onEnterPassword: (() -> Void)? = nil
    var inputMode: ShellInputMode = .raw
    var onToggleInputMode: (() -> Void)? = nil
    var isCircular = false
    /// The Pane's id for Copy Pane ID. Nil hides the entry.
    var copyablePaneID: String? = nil
    /// The confirmation hangs off this button, so on iOS 26, where it is a
    /// popover, its arrow points at the menu it came from rather than at
    /// the middle of the screen.
    @Binding var isConfirmingClose: Bool
    /// Runs once Close Terminal is confirmed. Nil hides the entry entirely
    /// (previews, tests).
    let onCloseTerminal: (() -> Void)?

    var body: some View {
        Menu {
            // First, so it lands nearest the button the menu opens from.
            if let onEnterPassword {
                Section {
                    Button(action: onEnterPassword) {
                        Label("Enter Password…", systemImage: "key.fill")
                    }
                    .disabled(!canEnterPassword)
                }
            }
            if let onToggleInputMode {
                Section {
                    Button(action: onToggleInputMode) {
                        switch inputMode {
                        case .raw:
                            Label("Use Composer", systemImage: "square.and.pencil")
                        case .composer:
                            Label("Use Direct Input", systemImage: "terminal")
                        }
                    }
                }
            }
            Section(title) {
                Button(action: onBack) {
                    Label(backTitle, systemImage: "chevron.left")
                }
                .disabled(isReturning)
                if let copyablePaneID {
                    CopyPaneIDButton(paneID: copyablePaneID)
                }
                if onCloseTerminal != nil {
                    Button(role: .destructive) { isConfirmingClose = true } label: {
                        Label("Close Terminal", systemImage: "trash")
                    }
                    .disabled(isClosingTerminal || isReturning)
                }
            }
        } label: {
            if isCircular {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(ComposerControlStyle.secondaryTint)
                    .frame(width: 32, height: 32)
                    .background(ComposerControlStyle.secondaryTint.opacity(0.14), in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(.circle)
            } else {
                Image(systemName: "ellipsis")
                    .font(.system(size: ShellTerminalInputRow.glyphPointSize))
                    .foregroundStyle(Color(uiColor: .label))
                    .frame(
                        width: InputChromeLayout.shellAccessoryButtonWidth,
                        height: InputChromeLayout.shortcutRowHeight)
                    .contentShape(.rect)
            }
        }
        .accessibilityLabel("More")
        .accessibilityHint("Opens terminal actions")
        .confirmationDialog(
            "Close Terminal?", isPresented: $isConfirmingClose, titleVisibility: .visible
        ) {
            Button("Close Terminal", role: .destructive) { onCloseTerminal?() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(ShellTerminalView.closeConfirmationMessage)
        }
    }
}

struct ShellTerminalInputRow: View {
    @Binding var mode: TerminalKeyboardMode
    let paste: (String) -> Void
    let isKeyboardUp: Bool
    let toggleKeyboard: () -> Void
    /// The shortcut row's preference; the row itself is the parent's.
    @Binding var isShortcutRowEnabled: Bool
    let more: ShellTerminalMoreMenu
    /// Matches the Composer chrome's small glyphs, or the row's icons read as
    /// borrowed from a different set.
    static let glyphPointSize: CGFloat = 12
    @Environment(\.displayScale) private var displayScale
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.colorScheme) private var colorScheme

    /// Both sides as wide as the wider one, so the mode control stays
    /// centered.
    private static let sideWidth = InputChromeLayout.shellAccessoryButtonWidth * 2

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 0) {
                more
                pasteButton
            }
            .frame(width: Self.sideWidth, alignment: .leading)

            Spacer(minLength: 4)

            Picker("Terminal keyboard mode", selection: $mode) {
                Text("Text").tag(TerminalKeyboardMode.text)
                Text("Keys").tag(TerminalKeyboardMode.controls)
            }
            .pickerStyle(.segmented)
            .frame(
                maxWidth: horizontalSizeClass == .regular
                    ? InputChromeLayout.regularModePickerMaxWidth : InputChromeLayout.compactModePickerMaxWidth)

            Spacer(minLength: 4)

            // A line break without submitting (Shift+Enter) lives on the Keys
            // keyboard and the optional shortcut row; this row keeps only
            // what Text mode cannot do itself. The shortcut row toggle sits
            // beside the keyboard toggle: both change what the keyboard area
            // shows.
            HStack(spacing: 0) {
                if mode == .text {
                    shortcutRowToggle
                }
                keyboardToggle
            }
            .frame(width: Self.sideWidth, alignment: .trailing)
        }
        .padding(.horizontal, 8)
        .frame(height: 48)
        .background(alignment: .top) {
            Rectangle()
                .fill(Color(uiColor: .separator))
                .frame(height: 1 / max(displayScale, 1))
        }
        .background(Color(uiColor: .secondarySystemBackground))
    }

    /// A system paste control, so a tap needs no Allow Paste prompt. It
    /// disables itself below 34 points, and its glyph grows with its size,
    /// so it is laid out at 34 points and scaled down to the row's glyphs.
    /// Painted in the row's own background, it reads as a bare glyph like
    /// the row's other buttons.
    private var pasteButton: some View {
        PinnedPasteControl(backgroundColor: .secondarySystemBackground, paste: paste)
            .id(colorScheme)
            .frame(
                width: InputChromeLayout.pasteControlSide,
                height: InputChromeLayout.pasteControlSide)
            .scaleEffect(
                InputChromeLayout.shellPasteVisualSide / InputChromeLayout.pasteControlSide)
            .frame(
                width: InputChromeLayout.shellAccessoryButtonWidth,
                height: InputChromeLayout.shortcutRowHeight)
            .accessibilityHint("Pastes the clipboard into the terminal")
    }

    /// Shows or hides the shortcut row with Agent detail's Direct Input
    /// glyph, in the row's label color in both states: the row itself shows
    /// whether it is on. Text mode only: the Keys keyboard already carries
    /// every key on the row, so the row and its toggle both hide there.
    private var shortcutRowToggle: some View {
        Button {
            isShortcutRowEnabled.toggle()
        } label: {
            Image(systemName: "rectangle.bottomhalf.inset.filled")
                .font(.system(size: Self.glyphPointSize))
                .foregroundStyle(Color(uiColor: .label))
                .frame(
                    width: InputChromeLayout.shellAccessoryButtonWidth,
                    height: InputChromeLayout.shortcutRowHeight)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isShortcutRowEnabled ? String(localized: "Hide shortcut row") : String(localized: "Show shortcut row"))
        .accessibilityHint("Puts Esc, Tab and arrow keys above the input row")
    }

    private var keyboardToggle: some View {
        Button {
            // The glyph swaps inside this action, as the keyboard starts to
            // move. Animated with the button's release, the old glyph fades
            // out where the row was while the row rides the keyboard away.
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { toggleKeyboard() }
        } label: {
            Image(systemName: isKeyboardUp ? "keyboard.chevron.compact.down" : "keyboard")
                .font(.system(size: Self.glyphPointSize))
                .foregroundStyle(Color(uiColor: .label))
                .frame(
                    width: InputChromeLayout.shellAccessoryButtonWidth,
                    height: InputChromeLayout.shortcutRowHeight)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isKeyboardUp ? String(localized: "Dismiss keyboard") : String(localized: "Show keyboard"))
    }
}

/// The shell terminal's Keys dock shares its full keyboard with Agent tools.
/// Appearance is available alongside it; Skills and Snippets stay Agent-specific.
struct ShellTerminalKeysDock: View {
    let settings: TerminalSettings
    let height: CGFloat
    let control: TerminalKeyboardControl
    @State private var selectedTab: TerminalKeysTab = .controls

    static let tabs: [TerminalKeysTab] = [.controls, .appearance]

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch selectedTab {
                case .controls:
                    TerminalFullKeyboard(
                        keyboardControl: control,
                        send: control.sendTerminalKey)
                case .appearance:
                    TerminalAppearancePane(
                        themes: settings.themes,
                        zoom: settings.zoom,
                        fonts: settings.fonts)
                case .skills, .snippets:
                    EmptyView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
            HStack(spacing: 4) {
                ForEach(Self.tabs) { @Sendable tab in
                    MainActorContent {
                        let isSelected = selectedTab == tab
                        Button {
                            selectedTab = tab
                        } label: {
                            Image(systemName: tab.systemImageName)
                                .font(.body)
                                .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                                .frame(maxWidth: .infinity, minHeight: 40)
                                .background(
                                    isSelected ? Color(uiColor: .secondarySystemFill) : .clear,
                                    in: .rect(cornerRadius: 8))
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(tab.accessibilityLabel)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 2)
        }
        .frame(height: height)
        .clipped()
        .background(Color(uiColor: .systemBackground).ignoresSafeArea(edges: .bottom))
    }
}

/// Goes back on an edge swipe.
private struct ShellTerminalEdgeBackGesture: View {
    let isEnabled: Bool
    let onBack: @MainActor () async -> Void
    /// Hit strip along the leading edge. Not input-chrome width; named so
    /// this file has no raw width literals.
    private static let hitWidth: CGFloat = 24
    private static let minimumTranslation: CGFloat = 72

    var body: some View {
        Color.clear
            .frame(width: Self.hitWidth)
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 12, coordinateSpace: .global)
                    .onEnded { value in
                        let horizontal = value.translation.width
                        guard isEnabled,
                            value.startLocation.x <= Self.hitWidth,
                            horizontal >= Self.minimumTranslation,
                            abs(value.translation.height) <= horizontal * 0.75
                        else { return }
                        Task { await onBack() }
                    }
            )
            .accessibilityHidden(true)
    }
}
