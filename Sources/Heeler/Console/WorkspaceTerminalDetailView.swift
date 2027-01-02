import SwiftUI
import HeelerCore
import HeelerDomain

/// Both terminal entry points share the same lazy connection and renderer.
struct WorkspaceTerminalDetailView: View {
    let terminal: ConsoleTerminal
    let console: ConsoleStore
    /// The core whose Terminal this screen opened on. It outlives the screen: a
    /// remount at this address is still that Terminal.
    let corePin: TerminalCorePin
    let settings: TerminalSettings
    let activity: AppActivityCoordinator
    let onSelectAgent: (ConsoleAgent.ID) -> Void
    let onSelectTerminal: (ConsoleTerminal) -> Void
    var isSelected: () -> Bool = { true }
    /// Keyboard state in from the screen that selected this terminal and
    /// out to an Agent the drawer routes to; see `ShellTerminalView`.
    var keyboardHandoff: TerminalKeyboardHandoff? = nil
    /// The surface Agent details open on; nil counts as the terminal.
    var agentSurface: AgentDetailSurfaceSettings? = nil
    /// Where Back goes: the Console, or the Agent this was pushed over.
    var backTitle = String(localized: "Back to Console")
    let onBack: () -> Void

    @State private var ownerID = UUID()
    @State private var entry: TerminalConnectionPool.Entry?
    @State private var failure: String?
    @State private var isClosing = false
    @State private var closeFailure: String?
    @State private var isCreatingTerminal = false
    @State private var createFailure: String?
    @State private var tabRename: TabRenameRequest?
    @State private var movePaneRequest: MovePaneRequest?
    @State private var isFollowingMove = false
    @State private var tools = ShellTerminalWorkspacePresentation()
    @State private var retryID = 0
    @State private var certProfileStore = SSHCertificateProfileStore.shared
    @State private var certRenewal = SSHCertificateRenewalController()
    @State private var pendingCertRetry = false
    /// A departure the terminal's screen made for an Agent that opens on
    /// Chat, while the keyboard goes down there. Held here, since that screen
    /// can go first: the pane a shell starts its Agent in stops being a
    /// terminal, and the pool lets it go at the next inventory change, on a
    /// Herdr TUI Host often before UIKit reports the keyboard gone (#644).
    @State private var departureAwaitingKeyboardHide: ShellTerminalView.AgentDeparture?
    @Environment(\.themeAppearance) private var themeAppearance
    @Environment(\.detailSurfaceEdges) private var surfaceEdges
    /// This window, so a remount of this screen takes its terminal over.
    @Environment(\.agentSceneRouting) private var sceneRouting

    private var identity: ShellTerminalIdentity {
        ShellTerminalIdentity(paneID: terminal.paneID, tabID: terminal.tabID, terminalID: terminal.terminalID)
    }

    private var themePalette: TerminalThemePalette {
        settings.themes.selection(for: themeAppearance).palette(for: themeAppearance)
    }

    /// The states before and after the terminal draw on its surface too,
    /// as the Agent screen's do: the status bar and tab bar already follow
    /// the terminal's scheme from the first frame, and a light system page
    /// would flash under them before every shell.
    private func terminalSurface(@ViewBuilder _ content: () -> some View) -> some View {
        ZStack {
            settings.themes.selection(for: themeAppearance).surfaceBackground(for: themeAppearance)
                .ignoresSafeArea(edges: surfaceEdges)
            content()
        }
    }

    /// Closing a window changes nothing `isSelected` reads.
    private var windowHasEnded: Bool {
        console.hasSceneEnded(sceneRouting?.sceneID, on: terminal.hostID)
    }

    private var isMissing: Bool {
        movePaneRequest == nil && !isFollowingMove
            && console.hostStatuses[terminal.hostID] == .connected
            && !console.hostsAwaitingSnapshot.contains(terminal.hostID)
            && !console.terminals.contains(where: { $0.id == terminal.id && $0.terminalID == terminal.terminalID })
    }

    /// The pool's entry while this screen shows its terminal.
    private var shownEntry: TerminalConnectionPool.Entry? {
        guard let entry, entry.isRetained else { return nil }
        return entry
    }

    /// The Agent this shell has started. Another core's Agent at this
    /// address is no Agent of this Terminal's.
    private var startedAgentID: ConsoleAgent.ID? {
        guard let agentID = terminal.agentID, !console.hasLeftCore(corePin, on: terminal.hostID)
        else { return nil }
        return agentID
    }

    /// Whether `id`'s detail opens on Chat rather than its terminal. The
    /// drawer's Agents are this Terminal's Workspace on the same Host, so the
    /// same core pin applies to them as to a started one.
    private func opensOnChat(_ id: ConsoleAgent.ID) -> Bool {
        guard let agentSurface, let agent = console.detailAgent(for: id) else { return false }
        return AgentDetailView.openingSurface(
            for: agent, console: console, preferred: agentSurface.preferred, keepingTo: corePin) == .chat
    }

    var body: some View {
        Group {
            if isMissing {
                terminalSurface {
                    TerminalStatusDialog(
                        systemImage: "terminal",
                        title: String(localized: "Terminal Closed"),
                        message: console.terminalEndedMessage(keepingTo: corePin, on: terminal.hostID)
                            ?? String(localized: "This pane is no longer available on the Host."),
                        palette: themePalette,
                        dimsBackground: false
                    ) {
                        Button(backTitle) { onBack() }
                            .buttonStyle(.terminalStatusSecondary)
                    }
                }
            } else if let entry = shownEntry {
                MainActorContent {
                    let drawer = workspaceDrawer
                    let capabilities = console.capabilities(for: terminal.hostID)
                    let finishedMessage = console.terminalEndedMessage(keepingTo: corePin, on: terminal.hostID)
                    let hostName = console.hostName(for: terminal.hostID)
                    let copyablePaneID = capabilities.copyablePaneID(terminal.paneID)
                    let certificateProfileID = console.certificateProfileID(for: terminal.hostID)
                    let isHostConnected = console.hostStatuses[terminal.hostID] == .connected
                    let composerButtons = console.composerButtons.layout(for: terminal.hostID)
                    let checkout = console.workspaces(for: terminal.hostID)
                        .first { $0.id == terminal.workspaceID }?.checkout
                    let offers = ShellTerminalWorkspaceOffers(
                        capabilities: capabilities,
                        platformIsNativeWindows: console.hostPlatforms[terminal.hostID] == .nativeWindows,
                        workspaceID: terminal.workspaceID, checkout: checkout, directory: terminal.cwd)
                    KeyedContent(
                        key: WorkspaceShellSurfaceKey(
                            entryID: ObjectIdentifier(entry),
                            title: terminal.displayTitle,
                            isClosing: isClosing,
                            startedAgentID: startedAgentID,
                            offersCloseTab: capabilities.closeTab,
                            offersTakeOver: capabilities.takeOver,
                            finishedMessage: finishedMessage,
                            hostName: hostName,
                            copyablePaneID: copyablePaneID,
                            offersRenameTab: capabilities.renamesExistingTabs,
                            offersMovePane: capabilities.movesPanes,
                            workspaceOffers: offers,
                            directory: terminal.cwd,
                            workspaceLabel: terminal.workspaceLabel,
                            certificateProfileID: certificateProfileID,
                            isHostConnected: isHostConnected,
                            drawerTerminals: drawer?.terminals,
                            drawerSelectedPaneID: drawer?.selectedPaneID,
                            drawerOffersNewTerminal: drawer?.onNewTerminal != nil,
                            drawerIsCreatingTerminal: drawer?.isCreatingTerminal ?? false,
                            backTitle: backTitle,
                            themeAppearance: themeAppearance,
                            composerButtons: composerButtons)
                    ) {
                        ShellTerminalView(
                            store: entry.store,
                            agentID: .init(hostID: terminal.hostID, paneID: terminal.paneID),
                            terminal: settings,
                            activity: activity,
                            isReturning: false,
                            isClosingTerminal: isClosing,
                            onCloseTerminal: capabilities.closeTab
                                ? { @MainActor @Sendable in closeTerminal() } : nil,
                            finishedMessage: finishedMessage,
                            managesLifecycle: false,
                            offersTakeOver: capabilities.takeOver,
                            surfaceRetention: entry.surfaceRetention,
                            title: terminal.displayTitle,
                            hostName: hostName,
                            backTitle: backTitle,
                            copyablePaneID: copyablePaneID,
                            onRenameTab: capabilities.renamesExistingTabs
                                ? { @MainActor @Sendable in renameTab() } : nil,
                            onMovePane: capabilities.movesPanes
                                ? { @MainActor @Sendable in movePane() } : nil,
                            onShowChanges: offers.changes
                                ? { @MainActor @Sendable in
                                    tools.openChanges(in: terminal.cwd, of: terminal, console: console)
                                } : nil,
                            onShowFiles: offers.files
                                ? { @MainActor @Sendable in tools.openFiles(of: terminal, console: console) }
                                : nil,
                            onShowWorktreeDetails: offers.worktree
                                ? { @MainActor @Sendable in if let checkout { showWorktree(checkout) } } : nil,
                            onRenameWorkspace: offers.renameWorkspace
                                ? { @MainActor @Sendable in tools.isRenamingWorkspace = true } : nil,
                            workspaceDrawer: drawer,
                            keyboardHandoff: keyboardHandoff,
                            backReturnsToAgent: false,
                            startedAgentID: startedAgentID,
                            onAgentStarted: { onSelectAgent($0) },
                            chatDepartures: AgentChatDepartures(
                                opensOnChat: { opensOnChat($0) },
                                awaitingKeyboardHide: $departureAwaitingKeyboardHide),
                            localScreen: { [console, hostID = terminal.hostID] paneID in
                                console.localTerminalScreen(paneID, on: hostID)
                            },
                            readScreenBatch: { [console, hostID = terminal.hostID] paneIDs, leading, onLead in
                                await console.readTerminalScreens(paneIDs, on: hostID, leading: leading, onLead: onLead)
                            },
                            hostLatency: { [console, hostID = terminal.hostID] in
                                console.hostLatencies[hostID]
                            },
                            certificateProfileID: certificateProfileID,
                            isHostConnected: isHostConnected,
                            sendTo: { [console, terminal] in
                                AgentComposerSendTo(
                                    from: SendToSender(terminal: terminal), console: console,
                                    open: { onSelectAgent($0) })
                            },
                            composerButtons: composerButtons,
                            onBack: { onBack() })
                    }
                    .equatable()
                }
            } else if let failure {
                terminalSurface {
                    if console.hostStatuses[terminal.hostID] != .connected,
                        let certIssue = certProfileStore.actionableIssue(
                            forProfileID: console.certificateProfileID(for: terminal.hostID))
                    {
                        SSHCertificateTerminalStatusDialog(
                            issue: certIssue,
                            controller: certRenewal,
                            hostName: console.hostName(for: terminal.hostID),
                            palette: themePalette,
                            dimsBackground: false,
                            sourceID: "workspaceTerminal.\(terminal.hostID.uuidString)",
                            accessibilityID: "workspaceTerminal.renewCertificate",
                            onRenewed: { _, _ in pendingCertRetry = true }
                        ) {
                            Button(backTitle) { onBack() }
                                .buttonStyle(.terminalStatusSecondary)
                        }
                    } else {
                        TerminalStatusDialog(
                            systemImage: "exclamationmark.triangle",
                            title: String(localized: "Couldn't Open Terminal"),
                            message: failure,
                            palette: themePalette,
                            dimsBackground: false
                        ) {
                            Button("Try Again") { retryID += 1 }
                                .buttonStyle(.terminalStatusPrimary)
                            Button(backTitle) { onBack() }
                                .buttonStyle(.terminalStatusSecondary)
                        }
                    }
                }
            } else {
                terminalSurface {
                    // The grace period's teardown evicted the terminal this
                    // screen showed: its last frame stands in while the pool
                    // opens the one that replaces it (#446).
                    if let frame = entry?.store.reopeningFrame {
                        TerminalLastFrameCover(
                            frame: frame, background: themePalette.background,
                            status: String(localized: "Reconnecting…"),
                            foreground: themePalette.foreground)
                    } else {
                        HostLinkStatus(
                            link: .opening,
                            hostName: console.hostName(for: terminal.hostID),
                            title: String(localized: "Opening Terminal…"),
                            detail: nil,
                            theme: settings.themes.selection(for: themeAppearance),
                            appearance: themeAppearance)
                    }
                }
                // The keyboard this screen inherits must not drop while
                // the connection is prepared; see `TerminalKeyboardHolder`.
                .background {
                    if keyboardHandoff?.isShellTerminalArmed == true {
                        TerminalKeyboardHolderView()
                    }
                }
            }
        }
        // The terminal draws its own Back. Hidden here, not only on the
        // terminal, so no state before it (the first frames of a push show
        // Opening Terminal even for a pooled connection) flashes the bar's.
        .navigationBarBackButtonHidden(true)
        // A terminal left for another tab or screen comes back pooled:
        // claimed before the first frame, it never shows Opening Terminal.
        .onAppear {
            reclaimPooledEntry()
        }
        .task(id: LoadIdentity(
            identity: identity,
            generation: console.hostConnectionGenerations[terminal.hostID],
            activation: activity.activationCount,
            retry: retryID)) {
                await load()
        }
        .onDisappear {
            let leavingIdentity = entry?.store.identity ?? identity
            let keepingKeyboard = keyboardHandoff?.isArmed ?? false
            if !isSelected() {
                console.terminalConnections.release(
                    hostID: terminal.hostID, identity: leavingIdentity, ownerID: ownerID,
                    keepingKeyboard: keepingKeyboard)
            } else {
                Task { @MainActor in
                    await Task.yield()
                    guard !isSelected() else { return }
                    console.terminalConnections.release(
                        hostID: terminal.hostID, identity: leavingIdentity, ownerID: ownerID,
                        keepingKeyboard: keepingKeyboard)
                }
            }
        }
        // A shown terminal leaves for its Agent itself, once it has settled
        // the keyboard; see `ShellTerminalView.leave(_:)`.
        .onChange(of: startedAgentID, initial: true) { _, agentID in
            if let agentID {
                if shownEntry == nil { onSelectAgent(agentID) }
            } else if case .started = departureAwaitingKeyboardHide {
                departureAwaitingKeyboardHide = nil
            }
        }
        .modifier(AgentKeyboardDeparture(
            awaitingHide: $departureAwaitingKeyboardHide,
            // Where the terminal's screen hears the keyboard.
            notificationCenter: .default,
            complete: completeDeparture))
        .alert("Couldn't Close Terminal", isPresented: Binding(
            get: { closeFailure != nil }, set: { if !$0 { closeFailure = nil } })
        ) {
            Button("OK", role: .cancel) { closeFailure = nil }
        } message: {
            Text(closeFailure ?? "")
        }
        .alert("Couldn't Open Terminal", isPresented: Binding(
            get: { createFailure != nil }, set: { if !$0 { createFailure = nil } })
        ) {
            Button("OK", role: .cancel) { createFailure = nil }
        } message: {
            Text(createFailure ?? "")
        }
        .modifier(TabRenameSheetPresenter(request: $tabRename, console: console))
        .modifier(MovePaneSheetPresenter(request: $movePaneRequest, console: console) { _, paneID in
            followMove(to: paneID)
        })
        .modifier(ShellTerminalWorkspaceSheets(
            presentation: tools, terminal: terminal, console: console, corePin: corePin))
        .modifier(ConsoleDetailPresentationRegistration(
            agentID: .init(hostID: terminal.hostID, paneID: terminal.paneID),
            isPresenting: tabRename != nil || movePaneRequest != nil || tools.isPresenting))
        .portPreview(console: console, hostID: terminal.hostID, directory: terminal.pane.cwd)
        .sshCertificateRenewalSheets(controller: certRenewal)
        .retryAfterCertificateReconnect(
            pending: $pendingCertRetry,
            isHostConnected: console.hostStatuses[terminal.hostID] == .connected
        ) {
            retryID += 1
        }
    }

    /// Routes as this screen now stands, which may have changed while the
    /// keyboard went down.
    private func completeDeparture(_ departure: ShellTerminalView.AgentDeparture) {
        switch departure {
        case .started(let id):
            // The Agent may have ended while the keyboard went down.
            guard startedAgentID == id else { return }
            onSelectAgent(id)
        }
    }

    private func showWorktree(_ checkout: RepositoryCheckout) {
        let offersChanges = console.capabilities(for: terminal.hostID)
            .offersChanges(directory: checkout.checkoutPath)
        tools.worktree = .forWorkspace(
            terminal.workspaceID, label: terminal.workspaceLabel, checkout: checkout,
            on: terminal.hostID, host: console.catalogHost(terminal.hostID), console: console,
            corePin: corePin,
            showChanges: offersChanges
                ? { directory in tools.isShowingWorktree = tools.worktreeChanges.stage(directory) }
                : nil)
        tools.isShowingWorktree = true
    }

    private var workspaceDrawer: WorkspaceTerminalDrawer? {
        let terminals = console.terminals(on: terminal.hostID, workspaceID: terminal.workspaceID)
        guard !terminals.isEmpty else { return nil }
        return WorkspaceTerminalDrawer(
            terminals: terminals,
            selectedPaneID: terminal.paneID,
            edgeDock: settings.edgeDock,
            onSelect: { target in
                if let agentID = target.agentID { onSelectAgent(agentID) }
                else if target.id != terminal.id { onSelectTerminal(target) }
            },
            onNewTerminal: creationRequest == nil ? nil : { createTerminal() },
            isCreatingTerminal: isCreatingTerminal,
            readScreen: { [console, hostID = terminal.hostID] paneID in
                try await console.readTerminalScreen(paneID, on: hostID)
            },
            agentStatus: { [console] target in console.agentStatus(of: target) },
            opensOnChat: { target in target.agentID.map(opensOnChat) ?? false },
            closer: WorkspacePaneCloser(console: console),
            creator: WorkspacePaneCreator(console: console))
    }

    /// A new tab opens beside this one, in its directory.
    private var creationRequest: ShellTerminalCreationRequest? {
        console.capabilities(for: terminal.hostID)
            .newTerminalRequest(workspaceID: terminal.workspaceID, cwd: terminal.cwd)
    }

    private func createTerminal() {
        guard !isCreatingTerminal, let creationRequest else { return }
        isCreatingTerminal = true
        Task { @MainActor in
            defer { isCreatingTerminal = false }
            do {
                let created = try await console.createShellTerminal(creationRequest, on: terminal.hostID)
                guard let target = await console.waitForTerminal(created, on: terminal.hostID) else {
                    keyboardHandoff?.cancelShellTerminal()
                    createFailure = String(localized: "The terminal was created, but its Workspace hasn't refreshed yet.")
                    return
                }
                // The user may have gone Back or picked another terminal
                // while the new one waited to list.
                guard isSelected() else {
                    keyboardHandoff?.cancelShellTerminal()
                    return
                }
                onSelectTerminal(target)
            } catch {
                keyboardHandoff?.cancelShellTerminal()
                createFailure = AgentOpenTerminalStore.presentation(for: error).message
            }
        }
    }

    private struct LoadIdentity: Equatable {
        let identity: ShellTerminalIdentity
        let generation: UInt64?
        let activation: UInt64
        let retry: Int
    }

    private func reclaimPooledEntry() {
        guard entry == nil, !isMissing else { return }
        entry = console.terminalConnections.reclaim(
            hostID: terminal.hostID, identity: identity, ownerID: ownerID,
            sceneID: sceneRouting?.sceneID,
            generation: console.hostConnectionGenerations[terminal.hostID],
            corePin: corePin,
            isPresented: { isSelected() })
    }

    private func load() async {
        guard !isMissing, !windowHasEnded else { return }
        failure = nil
        let previous = entry
        // A teardown in the background left that store before this return;
        // one that came after the return left its picture standing already.
        if activity.lastAbsenceMayHaveSuspended {
            previous?.store.showLastFrameWhileReopening()
        }
        if let entry, entry.store.identity != identity {
            console.terminalConnections.release(
                hostID: terminal.hostID, identity: entry.store.identity, ownerID: ownerID)
            self.entry = nil
        }
        do {
            let selected = try await console.terminalConnections.select(
                hostID: terminal.hostID, identity: identity, ownerID: ownerID,
                sceneID: sceneRouting?.sceneID,
                generation: console.hostConnectionGenerations[terminal.hostID],
                corePin: corePin,
                retainsWhenHidden: console.capabilities(for: terminal.hostID).retainsHiddenTerminals,
                isPresented: { isSelected() },
                runTerminal: console.terminalRunner(for: terminal.hostID, keepingTo: corePin))
            guard !Task.isCancelled else {
                retryAfterSpuriousDisappear()
                return
            }
            // The window closed while this waited, past its `sceneDidEnd`.
            guard !windowHasEnded else {
                console.terminalConnections.release(
                    hostID: terminal.hostID, identity: identity, ownerID: ownerID)
                return
            }
            // The grace period's teardown emptied the pool, and with it the
            // terminal this screen showed; the picture it kept stands in
            // while the new one attaches (#446).
            if activity.lastAbsenceMayHaveSuspended, let previous, previous !== selected,
                previous.store.identity == selected.store.identity,
                let frame = previous.store.takeLastFrame()
            {
                selected.store.showLastFrame(frame)
            }
            entry = selected
        } catch is CancellationError {
            retryAfterSpuriousDisappear()
            return
        } catch {
            failure = error.localizedDescription
            // Nothing is coming to take the keyboard; a later open must
            // start with it down.
            keyboardHandoff?.cancelShellTerminal()
        }
    }

    /// SwiftUI can hand this screen an onDisappear it never follows with an
    /// onAppear (seen when a new shell opens right after Back to Console),
    /// cancelling the load while the screen stays up. The router, not
    /// SwiftUI, says whether it is still shown; if so, load again.
    private func retryAfterSpuriousDisappear() {
        Task { @MainActor in
            await Task.yield()
            guard isSelected(), entry == nil, failure == nil else { return }
            // `.task` does not restart for a screen SwiftUI thinks is gone,
            // so this load runs outside it.
            await load()
            if entry != nil, !isSelected() {
                console.terminalConnections.release(
                    hostID: terminal.hostID, identity: identity, ownerID: ownerID)
            }
        }
    }

    private var listedTerminal: ConsoleTerminal {
        console.terminals.first { $0.id == terminal.id } ?? terminal
    }

    private func renameTab() {
        let current = listedTerminal
        tabRename = TabRenameRequest(
            hostID: current.hostID, tabID: current.tabID, label: current.tabLabel ?? "",
            instance: corePin.joined)
    }

    private func movePane() {
        movePaneRequest = MovePaneRequest(terminal: listedTerminal, instance: corePin.joined)
    }

    private func followMove(to paneID: String) {
        guard paneID != terminal.paneID else { return }
        isFollowingMove = true
        Task { @MainActor in
            defer { isFollowingMove = false }
            guard let target = await console.waitForTerminal(paneID: paneID, on: terminal.hostID),
                isSelected()
            else { return }
            onSelectTerminal(target)
        }
    }

    private func closeTerminal() {
        guard !isClosing else { return }
        isClosing = true
        Task { @MainActor in
            defer { isClosing = false }
            do {
                try await console.closePane(terminal.paneID, on: terminal.hostID, keepingTo: corePin)
                await console.terminalConnections.remove(hostID: terminal.hostID, identity: identity)
                onBack()
            } catch {
                closeFailure = ConsoleStore.tabCloseFailureMessage(for: error)
            }
        }
    }
}

private struct WorkspaceShellSurfaceKey: Equatable, Sendable {
    let entryID: ObjectIdentifier
    let title: String
    let isClosing: Bool
    let startedAgentID: ConsoleAgent.ID?
    let offersCloseTab: Bool
    let offersTakeOver: Bool
    let finishedMessage: String?
    let hostName: String?
    let copyablePaneID: String?
    let offersRenameTab: Bool
    let offersMovePane: Bool
    let workspaceOffers: ShellTerminalWorkspaceOffers
    let directory: String
    let workspaceLabel: String?
    let certificateProfileID: String?
    let isHostConnected: Bool
    let drawerTerminals: [ConsoleTerminal]?
    let drawerSelectedPaneID: String?
    let drawerOffersNewTerminal: Bool
    let drawerIsCreatingTerminal: Bool
    let backTitle: String
    let themeAppearance: ColorScheme
    let composerButtons: ComposerButtonLayout
}
