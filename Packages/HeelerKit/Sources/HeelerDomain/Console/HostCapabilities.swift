/// What the Herdr desktop app on a core Host can name right now (ADR 0032). None
/// at all while the app cannot be reached or the capability is off.
import HeelerCore
import HeelerTransport

package struct HerdrAppNaming: Equatable, Sendable {
    /// The Workspaces it shows, by Workspace id. A derived Workspace, or a space
    /// it has not adopted yet, is not one of them.
    package let workspaceIDs: Set<String>

    package init(
        workspaceIDs: Set<String>
    ) {
        self.workspaceIDs = workspaceIDs
    }
}

/// Which actions a Host can serve. Actions only Herdr TUI can serve are offered
/// by this rather than attempted and failed; a herdr-core Host offers each one
/// as it is built (ADR 0032). An action's own conditions, such as a Chat's
/// platform or an Agent's linked Worktree, still apply on top.
package struct HostCapabilities: Equatable, Sendable {
    package let startsAgents: Bool
    package let startsTerminals: Bool
    package let renameAgent: Bool
    /// Renaming a conversation through its harness has a separate input path.
    package var renamesConversationTitles = false
    package var renamesExistingTabs = false
    /// Read through `renameWorkspace(id:)`, which answers per Workspace.
    package let renamesWorkspaces: Bool
    package let worktrees: Bool
    package let uploads: Bool
    package let composerSend: Bool
    package let chat: Bool
    package let tabNames: Bool
    package let closeTab: Bool
    package let syncLayoutFromPlugin: Bool
    /// One client at a time holds a terminal, so another may take it over. A
    /// herdr-core Terminal has no such thing: every viewer may type (ADR 0031).
    package var takeOver = true
    /// An off-screen terminal attach can stay connected without holding the
    /// remote pane's size away from other clients (ADR 0017). Herdr TUI direct
    /// attach holds the server's resize lock until the client disconnects, so
    /// leaving detaches at once instead of retaining an idle attach.
    package var retainsHiddenTerminals = true
    /// The Composer's Stop, which shows in Send's place.
    package var composerStop = true
    package var desktopAppNaming: HerdrAppNaming?
    /// The programs Chat opens for; nil for every one it can read.
    package var chatPrograms: Set<ChatProgram>?
    package var readOnlyChatPrograms: Set<ChatProgram> = []
    package var checksAntigravityChat = false
    /// A core on a native Windows machine. Its Terminals start in directories of that
    /// machine's form, and Send, staging and Chat each read it for their own rule.
    package var isNativeWindowsCore = false
    package var offersAmpPlugin = false
    package var offersDroidChatHook = false
    /// Changes, Skills and Grok Build's status edit run POSIX scripts on the Host.
    /// A native Windows core Host offers none of them, rather than failing once
    /// opened; a native Windows Herdr TUI Host keeps what it has always shown.
    package var hostScripts = true
    /// An Agent's row reads its Changes totals.
    package var rowsReadChanges = true
    /// A terminal has one stream per client, so it shows in one window at a
    /// time: its Agent's row offers no window of its own, as a Terminals row
    /// does not, and the windows take turns with the Host's Agent terminals
    /// as they do with a Herdr TUI Host's channel, rather than a second
    /// window attaching a viewer of its own. A Rex Host's (ADRs 0053 and
    /// 0056).
    package var terminalsShowInOneWindow = false

    /// A Rex Host can read Skills and Changes and create a linked checkout over its POSIX SSH connection.
    package var rexAPIRevision: Int?
    package var rexAgentLaunchUnavailable: String?
    package var rexProjects = false
    package var readsProjects: Bool { hostScripts || rexProjects }
    package var createsWorktrees: Bool { worktrees || (rexProjects && startsAgents) }

    /// Whether an Agent in this directory offers Changes, wherever it does.
    package func offersChanges(directory: String?) -> Bool {
        readsProjects && directory != nil
    }

    /// Whether an Agent in this directory offers Files: a path SFTP can
    /// list. A native Windows machine's directories wait for a test there.
    package func offersFiles(directory: String?) -> Bool {
        guard usesSSH, let directory else { return false }
        if offersWindowsFiles {
            return RemoteFilePath.isAcceptable(RemoteFilePath.windowsForSFTP(directory))
        }
        guard !isNativeWindowsTUI else { return false }
        return RemoteFilePath.isAcceptable(directory)
    }

    package func offersChat(for program: ChatProgram) -> Bool {
        chat && (program != .amp || offersAmpPlugin) && (readOnlyChatPrograms.contains(program) || chatPrograms?.contains(program) != false)
    }

    package func offersConversationSwitch(for program: ChatProgram) -> Bool {
        ResumableProgram(program).switchesInPlace && composerSend && offersChat(for: program)
            && !readOnlyChatPrograms.contains(program)
            && !isNativeWindowsCore && !isNativeWindowsTUI && !offersWindowsFiles
    }

    package func renameWorkspace(id: String) -> Bool {
        renamesWorkspaces || desktopAppNaming?.workspaceIDs.contains(id) == true
    }

    /// Whether New Workspace asks for a name it can apply.
    package var namesNewWorkspaces: Bool { tabNames || desktopAppNaming != nil || namesCreatedWorkspaces }
    /// A Host that names a Workspace it creates, such as a tmux session, and
    /// does not also name Tabs. Existing memberwise callers leave it off.
    package var namesCreatedWorkspaces = false
    /// A row offers to copy the id `copyablePaneID(_:)` gives, the one the
    /// server's command line takes for the Pane (`herdr pane read`,
    /// `tmux send-keys -t`, `rex capture -b`).
    package var copiesPaneID = false
    package var copiesRexBlockIDs = false

    package func copyablePaneID(_ paneID: String) -> String? {
        guard copiesPaneID else { return nil }
        guard copiesRexBlockIDs else { return paneID }
        return RexPaneAddress(paneID: paneID)?.blockID
    }
    /// Move to Workspace: a Pane moves into a new Tab of another Workspace,
    /// or into a Workspace of its own, with what runs in it.
    package var movesPanes = false

    /// What New Terminal asks for beside a Terminal in this directory. Nil on a
    /// Host that starts none, and for a directory that is not usable, rather
    /// than letting the server pick some other Pane's.
    package func newTerminalRequest(workspaceID: String, cwd: String) -> ShellTerminalCreationRequest? {
        guard startsTerminals, startsIn(cwd) else { return nil }
        return ShellTerminalCreationRequest(workspaceID: workspaceID, cwd: cwd)
    }

    /// A Host whose directories, as it reports them, may be a native Windows
    /// machine's: a Rex Host's, on whichever system its server runs.
    package var startsInWindowsDirectories = false
    package var offersWindowsFiles = false
    package var isNativeWindowsTUI = false
    package var usesSSH = true

    /// Whether a Terminal here can start in this directory.
    package func startsIn(_ directory: String) -> Bool {
        RemoteHostPath.isStartDirectory(directory, allowingWindows: isNativeWindowsCore || startsInWindowsDirectories)
    }

    /// What a window may do with this Host's terminals. Windows only take
    /// turns where a terminal has one holder.
    package func terminalAccess(_ sceneAccess: HostTerminalAccess?) -> HostTerminalAccess {
        takeOver || terminalsShowInOneWindow ? sceneAccess ?? .holds : .holds
    }

    package init(
        startsAgents: Bool,
        startsTerminals: Bool,
        renameAgent: Bool,
        renamesConversationTitles: Bool = false,
        renamesExistingTabs: Bool = false,
        renamesWorkspaces: Bool,
        worktrees: Bool,
        uploads: Bool,
        composerSend: Bool,
        chat: Bool,
        tabNames: Bool,
        closeTab: Bool,
        syncLayoutFromPlugin: Bool,
        takeOver: Bool = true,
        retainsHiddenTerminals: Bool = true,
        composerStop: Bool = true,
        desktopAppNaming: HerdrAppNaming? = nil,
        chatPrograms: Set<ChatProgram>? = nil,
        readOnlyChatPrograms: Set<ChatProgram> = [],
        checksAntigravityChat: Bool = false,
        isNativeWindowsCore: Bool = false,
        offersAmpPlugin: Bool = false,
        offersDroidChatHook: Bool = false,
        hostScripts: Bool = true,
        rowsReadChanges: Bool = true,
        terminalsShowInOneWindow: Bool = false,
        rexAPIRevision: Int? = nil,
        rexAgentLaunchUnavailable: String? = nil,
        rexProjects: Bool = false,
        namesCreatedWorkspaces: Bool = false,
        copiesPaneID: Bool = false,
        copiesRexBlockIDs: Bool = false,
        movesPanes: Bool = false,
        startsInWindowsDirectories: Bool = false,
        offersWindowsFiles: Bool = false,
        isNativeWindowsTUI: Bool = false
    ) {
        self.startsAgents = startsAgents
        self.startsTerminals = startsTerminals
        self.renameAgent = renameAgent
        self.renamesConversationTitles = renamesConversationTitles
        self.renamesExistingTabs = renamesExistingTabs
        self.renamesWorkspaces = renamesWorkspaces
        self.worktrees = worktrees
        self.uploads = uploads
        self.composerSend = composerSend
        self.chat = chat
        self.tabNames = tabNames
        self.closeTab = closeTab
        self.syncLayoutFromPlugin = syncLayoutFromPlugin
        self.takeOver = takeOver
        self.retainsHiddenTerminals = retainsHiddenTerminals
        self.composerStop = composerStop
        self.desktopAppNaming = desktopAppNaming
        self.chatPrograms = chatPrograms
        self.readOnlyChatPrograms = readOnlyChatPrograms
        self.checksAntigravityChat = checksAntigravityChat
        self.isNativeWindowsCore = isNativeWindowsCore
        self.offersAmpPlugin = offersAmpPlugin
        self.offersDroidChatHook = offersDroidChatHook
        self.hostScripts = hostScripts
        self.rowsReadChanges = rowsReadChanges
        self.terminalsShowInOneWindow = terminalsShowInOneWindow
        self.rexAPIRevision = rexAPIRevision
        self.rexAgentLaunchUnavailable = rexAgentLaunchUnavailable
        self.rexProjects = rexProjects
        self.namesCreatedWorkspaces = namesCreatedWorkspaces
        self.copiesPaneID = copiesPaneID
        self.copiesRexBlockIDs = copiesRexBlockIDs
        self.movesPanes = movesPanes
        self.startsInWindowsDirectories = startsInWindowsDirectories
        self.offersWindowsFiles = offersWindowsFiles
        self.isNativeWindowsTUI = isNativeWindowsTUI
    }
}

extension HostCapabilities {
    /// `platform` is what the Host's connection reported, nil until it has. A
    /// core Host offers uploads once it is known to take them: over SFTP on POSIX,
    /// through the core's `terminal.put` on native Windows (ADR 0032), which has no
    /// Rename or Worktrees until each passes a test there. It offers Send and Stop
    /// once its platform is known, because the foreground that Send checks takes
    /// another form on native Windows, where Send itself refuses a Terminal whose
    /// shell can outlive its Agent (ADRs 0032 and 0035). `coreKernel` is the core
    /// Host's `uname -s`, known once its locator ran with or without a core: its Chat
    /// opens on Linux and macOS, whose process reads a check of an Agent's session uses,
    /// for `coreLinuxChatPrograms` and `coreMacOSChatPrograms`, and on native Windows for
    /// `coreWindowsChatPrograms`, within `windowsCoreChatCandidates`. `isLocatingCore` is a
    /// connection on its way: nothing could start on a core Host before that attempt says
    /// what it is.
    package init(
        serverKind: ServerKind, platform: HostPlatform? = nil,
        desktopAppNaming: HerdrAppNaming? = nil, coreKernel: String? = nil,
        coreLinuxChatPrograms: Set<ChatProgram> = confirmedLinuxCoreChatPrograms,
        coreMacOSChatPrograms: Set<ChatProgram> = confirmedMacOSCoreChatPrograms,
        coreWindowsChatPrograms: Set<ChatProgram> = confirmedWindowsCoreChatPrograms,
        isLocatingCore: Bool = false, rexAcceptsCommand: Bool = false, rexAPIRevision: Int? = nil,
        usesSSH: Bool = true
    ) {
        // Rex lists and opens terminals on every supported kernel. POSIX project
        // reads and launches depend on the SSH account; Chat uses each kernel's
        // confirmed harnesses and its own foreground checks (ADRs 0049–0056).
        guard serverKind != .rex else {
            let isPOSIX = coreKernel == HerdrCoreLocator.macOSKernel || coreKernel == HerdrCoreLocator.linuxKernel
            let isWindows = coreKernel == HerdrCoreLocator.windowsKernel
            let hasKnownKernel = isPOSIX || isWindows
            let posix = usesSSH && isPOSIX
            let readsHost = usesSSH && hasKnownKernel
            let rexChatPrograms: Set<ChatProgram> =
                if isPOSIX {
                    usesSSH ? Self.rexChatPrograms : Self.rexDirectChatPrograms
                } else {
                    readsHost ? Self.rexWindowsChatPrograms : []
                }
            let canCloseTab = (rexAPIRevision ?? 0) >= RexControlProtocol.undoableCloseMinimumRevision
            let canMovePanes = (rexAPIRevision ?? 0) >= RexControlProtocol.transferWindowMinimumRevision
            self.init(
                startsAgents: hasKnownKernel && rexAcceptsCommand, startsTerminals: true, renameAgent: hasKnownKernel, renamesWorkspaces: hasKnownKernel,
                worktrees: posix, uploads: readsHost, composerSend: true, chat: !rexChatPrograms.isEmpty,
                tabNames: hasKnownKernel, closeTab: canCloseTab, syncLayoutFromPlugin: false, takeOver: false,
                composerStop: true, chatPrograms: rexChatPrograms, hostScripts: false,
                rowsReadChanges: posix, terminalsShowInOneWindow: true, namesCreatedWorkspaces: true,
                copiesPaneID: true, copiesRexBlockIDs: true, movesPanes: canMovePanes,
                startsInWindowsDirectories: true)
            renamesExistingTabs = hasKnownKernel
            renamesConversationTitles = posix
            offersWindowsFiles = usesSSH && isWindows
            offersAmpPlugin = posix
            checksAntigravityChat = readsHost
            self.usesSSH = usesSSH
            self.rexAPIRevision = rexAPIRevision
            rexProjects = posix
            if !startsAgents {
                if hasKnownKernel && rexAPIRevision != nil {
                    rexAgentLaunchUnavailable = String(localized: "This Rex server has not confirmed support for launching commands. You can start the Agent in Terminal.")
                } else {
                    rexAgentLaunchUnavailable = String(localized: "Connect to the Rex server so Heeler can check whether it can start Agents.")
                }
            }
            offersDroidChatHook = posix && rexChatPrograms.contains(.droid)
            return
        }
        guard serverKind != .tmux else {
            let tmuxChatPrograms: Set<ChatProgram>? =
                switch coreKernel {
                case HerdrCoreLocator.linuxKernel, HerdrCoreLocator.macOSKernel: Self.tmuxChatPrograms
                default: nil
                }
            self.init(
                startsAgents: true, startsTerminals: true, renameAgent: true, renamesWorkspaces: true,
                worktrees: true, uploads: true, composerSend: true, chat: tmuxChatPrograms != nil,
                tabNames: true, closeTab: true, syncLayoutFromPlugin: false, takeOver: false,
                composerStop: true, chatPrograms: tmuxChatPrograms,
                offersAmpPlugin: tmuxChatPrograms?.contains(.amp) == true,
                hostScripts: true,
                namesCreatedWorkspaces: true, copiesPaneID: true, movesPanes: true)
            renamesExistingTabs = true
            renamesConversationTitles = true
            offersDroidChatHook = tmuxChatPrograms?.contains(.droid) == true
            return
        }
        let offered = serverKind == .herdrTUI
        let tuiOnWindows = offered && platform == .nativeWindows
        let coreOnWindows =
            serverKind == .herdrCore
            && (platform == .nativeWindows || coreKernel == HerdrCoreLocator.windowsKernel)
        let coreOnPosix = serverKind == .herdrCore && platform == .posix && !coreOnWindows
        let coreChatPrograms: Set<ChatProgram>? =
            switch coreKernel {
            case HerdrCoreLocator.linuxKernel where coreOnPosix: coreLinuxChatPrograms
            case HerdrCoreLocator.macOSKernel where coreOnPosix: coreMacOSChatPrograms
            default: nil
            }
        let coreChat = coreChatPrograms != nil
        let windowsChatPrograms = coreOnWindows ? coreWindowsChatPrograms.intersection(Self.windowsCoreChatCandidates) : []
        let coreStillUnknown =
            serverKind == .herdrCore && isLocatingCore && platform == nil && coreKernel == nil
        let starts = !coreStillUnknown
        self.init(
            startsAgents: starts, startsTerminals: starts,
            renameAgent: offered || serverKind == .herdrCore, renamesWorkspaces: offered, worktrees: offered || coreOnPosix,
            uploads: offered || coreOnPosix || coreOnWindows,
            composerSend: offered || coreOnPosix || coreOnWindows,
            chat: offered || coreChat || !windowsChatPrograms.isEmpty,
            tabNames: offered, closeTab: true,
            syncLayoutFromPlugin: offered, takeOver: offered,
            composerStop: offered || coreOnPosix || coreOnWindows,
            desktopAppNaming: coreOnPosix ? desktopAppNaming : nil,
            chatPrograms: coreChatPrograms
                ?? (coreOnWindows
                    ? windowsChatPrograms
                    : (tuiOnWindows ? AgentChatAvailability.nativeWindowsFilePrograms : nil)),
            isNativeWindowsCore: coreOnWindows,
            offersAmpPlugin: (offered && platform == .posix) || (coreOnPosix && coreChatPrograms?.contains(.amp) == true),
            hostScripts: !coreOnWindows && !tuiOnWindows,
            rowsReadChanges: !tuiOnWindows,
            copiesPaneID: offered || serverKind == .herdrCore,
            movesPanes: offered || serverKind == .herdrCore,
            startsInWindowsDirectories: tuiOnWindows)
        offersWindowsFiles = coreOnWindows
        isNativeWindowsTUI = tuiOnWindows
        retainsHiddenTerminals = !offered
        offersDroidChatHook = coreChatPrograms?.contains(.droid) == true
        renamesConversationTitles = offered || serverKind == .herdrCore
        renamesExistingTabs = offered
    }

    /// What Chat on a native Windows core Host can ever open (ADR 0034).
    package static let windowsCoreChatCandidates: Set<ChatProgram> = [.claude, .codex, .grok, .pi, .omp, .agy, .droid, .opencode]

    /// The programs whose Chat a native Windows core Host opens, each but Codex CLI,
    /// OpenCode, Antigravity CLI and Droid once the owner's check of it on a Windows machine
    /// passed and was recorded in the native Windows acceptance checklist
    /// (`docs/guides/native-windows-testing.md`).
    /// Codex CLI is here on what 0.180.0 held open on one machine, Windows build 26100, on
    /// 2026-12-27: its thread-writer lock, then its rollout. OpenCode is here on what
    /// Heeler's plugin sent from 2.6.7 to a stand-in terminal socket on that machine that
    /// day: its session, process id and start. On Windows build
    /// 26200 with herdr-core 0.1.16 (2026-11-03), Claude Code 2.1.286 and 2.1.316, and
    /// Pi 1.4.0 with Heeler's extension, each bound, showed its conversation and sent
    /// from Chat. The recheck there (2026-11-04) passed Grok Build 1.0.70, bound from
    /// `opened_at` since its `active_sessions.json` rows carry no `pid_start`, and Oh My
    /// Pi 18.13.3 with a profile and without, whose Sends from Chat had found no input
    /// box under the profile's band (`π-hwa > `).
    package static let confirmedWindowsCoreChatPrograms: Set<ChatProgram> = [
        .claude, .codex, .grok, .pi, .omp, .agy, .droid, .opencode,
    ]

    package static let confirmedLinuxCoreChatPrograms: Set<ChatProgram> = [.claude, .codex, .grok, .pi, .omp, .agy, .droid, .devin, .opencode, .amp]

    package static let tmuxChatPrograms: Set<ChatProgram> = [.claude, .codex, .grok, .pi, .omp, .agy, .droid, .devin, .opencode, .amp]

    package static let confirmedMacOSCoreChatPrograms: Set<ChatProgram> = [.claude, .codex, .grok, .pi, .omp, .agy, .droid, .devin, .opencode, .amp]

    /// Programs with a foreground conversation binding on both POSIX Rex Hosts.
    /// Grok Build 1.0.92 records both the foreground PID and its platform-specific
    /// process start in the local account registry (rex-chat-parity.md).
    package static let rexChatPrograms: Set<ChatProgram> = [.claude, .codex, .grok, .pi, .omp, .agy, .droid, .devin, .opencode, .amp]

    package static let rexDirectChatPrograms: Set<ChatProgram> = [.claude]

    package static let rexWindowsChatPrograms: Set<ChatProgram> = [.claude, .codex, .grok, .pi, .omp, .agy, .droid, .opencode]

    /// The programs a macOS core Host binds exactly, each from reads the macOS
    /// recordings saw it through (ADR 0034, `host-evidence/macos`, and for Antigravity
    /// CLI the reader's own open-file read in `host-evidence/agy`). Taking one out
    /// leaves it to the candidate list on macOS, and changes nothing on Linux.
    package static let macOSExactCoreChatPrograms = Set(ChatProgram.allCases).subtracting([.amp])
}

extension Host {
    package var capabilities: HostCapabilities { HostCapabilities(serverKind: serverKind, usesSSH: usesSSH) }

    /// For a directory the Host reported, which says its own platform: a core
    /// or Rex Host's is a Windows path only on native Windows.
    package func reportedDirectoryStartsTerminals(_ directory: String) -> Bool {
        RemoteHostPath.isStartDirectory(
            directory,
            allowingWindows: serverKind == .herdrCore || serverKind == .rex || serverKind == .herdrTUI)
    }
}

/// What an Agent's row offers besides its pin, by what its Host can do.
package struct ConsoleAgentRowOffers: Equatable, Sendable {
    package let opensInNewWindow: Bool
    package let closes: Bool
    package let copiesPaneID: Bool
    package let moves: Bool

    package init(opensInNewWindow: Bool, closes: Bool, copiesPaneID: Bool = false, moves: Bool = false) {
        self.opensInNewWindow = opensInNewWindow
        self.closes = closes
        self.copiesPaneID = copiesPaneID
        self.moves = moves
    }

    package init(capabilities: HostCapabilities, supportsMultipleWindows: Bool) {
        self.init(
            opensInNewWindow: supportsMultipleWindows && !capabilities.terminalsShowInOneWindow,
            closes: capabilities.closeTab,
            copiesPaneID: capabilities.copiesPaneID,
            moves: capabilities.movesPanes)
    }
}

/// What an Agent detail's menus offer by what its Host can do, alike on Chat
/// and the terminal: an item the Host cannot serve is not offered, rather
/// than failing once picked. A Rex Host's detail keeps its surfaces,
/// Snippets and Back to Console, and its attachments once the server has
/// named Linux or macOS (ADR 0056).
package struct AgentDetailMenuOffers: Equatable, Sendable {
    package let newAgent: Bool
    package let attachments: Bool
    package let renameAgent: Bool
    package let renameWorkspace: Bool
    /// Not for a saved Chat, whose Pane may be gone by the time its id is used.
    package let copyPaneID: Bool
    /// Not for a saved Chat: its Host is away, so nothing can be moved.
    package let movePane: Bool
    /// Close Agent, or Remove Saved Chat, which any Host's saved Chat offers.
    package let close: Bool

    package init(capabilities: HostCapabilities, workspaceID: String, removesSavedChat: Bool) {
        newAgent = capabilities.startsAgents
        attachments = capabilities.uploads
        renameAgent = capabilities.renameAgent
        renameWorkspace = capabilities.renameWorkspace(id: workspaceID)
        copyPaneID = capabilities.copiesPaneID && !removesSavedChat
        movePane = capabilities.movesPanes && !removesSavedChat
        close = capabilities.closeTab || removesSavedChat
    }
}

extension Collection<Host> {
    package func newAgentDestinations(capabilities: (Host) -> HostCapabilities) -> [Host] {
        filter { $0.serverKind == .rex || capabilities($0).startsAgents }
    }

    /// The Hosts a list's New button can start something on: Agents, or
    /// Terminals on the Terminals tab. With none, it is not offered. What a
    /// connection has learned of a Host comes through `capabilities`.
    package func offeringNewItem(
        listsTerminals: Bool, capabilities: (Host) -> HostCapabilities
    ) -> [Host] {
        filter { host in
            let offers = capabilities(host)
            return listsTerminals ? offers.startsTerminals : offers.startsAgents
        }
    }

    /// Whether a list offers New at all: it does with no Hosts, and stops only
    /// when every Host it has cannot start the item.
    package func offersNewItem(
        listsTerminals: Bool, capabilities: (Host) -> HostCapabilities
    ) -> Bool {
        if listsTerminals { return isEmpty || contains { capabilities($0).startsTerminals } }
        return isEmpty || !newAgentDestinations(capabilities: capabilities).isEmpty
    }
}
