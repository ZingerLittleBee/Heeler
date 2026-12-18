import SwiftUI
import UIKit
import HeelerCore
import HeelerDomain

/// Which of the Workspace's screens a Shell Terminal's More menu offers, by
/// the same checks as an Agent's, against the shell's own folder.
struct ShellTerminalWorkspaceOffers: Equatable, Sendable {
    let changes: Bool
    let files: Bool
    let worktree: Bool
    let renameWorkspace: Bool

    init(
        capabilities: HostCapabilities, platformIsNativeWindows: Bool,
        workspaceID: String, checkout: RepositoryCheckout?, directory: String
    ) {
        let directory = directory.isEmpty ? nil : directory
        changes = capabilities.offersChanges(directory: directory)
        files =
            (capabilities.offersWindowsFiles || !platformIsNativeWindows)
            && capabilities.offersFiles(directory: directory)
        worktree = checkout?.isLinkedWorktree == true && capabilities.worktrees
        renameWorkspace = capabilities.renameWorkspace(id: workspaceID)
    }
}

/// What a Shell Terminal's screen has open over it from those menu items.
@MainActor
@Observable
final class ShellTerminalWorkspacePresentation {
    var files: HostFilesBrowser?
    var changes: AgentChangesPresentation?
    var worktree: WorktreeDetailStore?
    var isShowingWorktree = false
    var isRenamingWorkspace = false
    @ObservationIgnored let worktreeChanges = WorktreeChangesHandoff()

    var isPresenting: Bool {
        files != nil || isShowingWorktree || isRenamingWorkspace
    }

    func openChanges(in directory: String, of terminal: ConsoleTerminal, console: ConsoleStore) {
        guard changes?.store == nil else { return }
        let hostID = terminal.hostID
        let paneID = ConsoleAgent.ID(hostID: hostID, paneID: terminal.paneID)
        // No Agent row to follow and no message to put a reference in.
        let presentation = AgentChangesPresentation(insertsReferences: false) { [console] fixed in
            console.makeChangesStore(
                agentID: paneID, hostID: hostID, fixedDirectory: fixed, openingDirectory: fixed)
        }
        presentation.open(directory: directory)
        changes = presentation
    }

    func openFiles(of terminal: ConsoleTerminal, console: ConsoleStore) {
        guard files == nil, !terminal.cwd.isEmpty else { return }
        let directory =
            console.capabilities(for: terminal.hostID).offersWindowsFiles
            ? RemoteFilePath.windowsForSFTP(terminal.cwd)
            : terminal.cwd
        files = HostFilesBrowser(
            files: console.chatHostFiles(for: terminal.hostID), hostID: terminal.hostID,
            openedBy: terminal.terminalID, cache: console.hostFileCache, agentDirectory: directory,
            isHostConnected: console.hostStatuses[terminal.hostID] == .connected)
    }

    func closeFiles() {
        files?.close()
        files = nil
    }
}

/// The screens and sheets behind those menu items.
struct ShellTerminalWorkspaceSheets: ViewModifier {
    @Bindable var presentation: ShellTerminalWorkspacePresentation
    let terminal: ConsoleTerminal
    let console: ConsoleStore
    let corePin: TerminalCorePin

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var sheetPresentation: ConsoleSheetPresentationModifier {
        ConsoleSheetPresentationModifier(
            presentation: ConsoleSheetPresentation(horizontalSizeClass: horizontalSizeClass))
    }

    func body(content: Content) -> some View {
        content
            .navigationDestination(
                item: Binding(
                    get: { presentation.changes?.store.map(ChangesRoute.init) },
                    set: { if $0 == nil { presentation.changes?.close() } })
            ) { route in
                ChangesView(store: route.store)
            }
            .sheet(
                item: Binding(
                    get: { presentation.files },
                    set: { if $0 == nil { presentation.closeFiles() } })
            ) { browser in
                HostFilesView(
                    browser: browser,
                    isHostConnected: console.hostStatuses[terminal.hostID] == .connected)
            }
            .sheet(
                isPresented: $presentation.isShowingWorktree,
                onDismiss: {
                    presentation.worktreeChanges.openChangesAfterDismissal { directory in
                        presentation.openChanges(in: directory, of: terminal, console: console)
                    }
                }
            ) {
                if let store = presentation.worktree {
                    WorktreeDetailView(
                        store: store,
                        reportAfterLeaving: console.outcomeReporter(
                            on: terminal.hostID, title: String(localized: "Couldn't Remove Worktree"))
                    ) { _ in
                        presentation.isShowingWorktree = false
                    }
                    .modifier(sheetPresentation)
                }
            }
            .sheet(isPresented: $presentation.isRenamingWorkspace) {
                RenameSheetView(
                    title: String(localized: "Rename Workspace"),
                    store: RenameStore.workspace(
                        currentLabel: terminal.workspaceLabel ?? ""
                    ) { [console, terminal, corePin] label in
                        try await console.renameWorkspace(
                            terminal.workspaceID, label: label, on: terminal.hostID,
                            keepingTo: corePin)
                    })
                .modifier(sheetPresentation)
            }
    }
}

extension WorktreeDetailStore {
    /// Worktree Details for a Workspace, opened from an Agent or a Shell.
    @MainActor
    static func forWorkspace(
        _ workspaceID: String, label: String?, checkout: RepositoryCheckout,
        on hostID: Host.ID, host: Host?, console: ConsoleStore, corePin: TerminalCorePin,
        showChanges: ((String) -> Void)?
    ) -> WorktreeDetailStore {
        let request = WorktreeRemovalRequest(
            identity: WorktreeIdentity(
                hostID: hostID, workspaceID: workspaceID, checkout: checkout))
        return WorktreeDetailStore(
            request: request,
            workspaceLabel: label ?? checkout.repoName,
            checkout: checkout,
            sessionName: host?.sessionName ?? "",
            endpoint: host?.herdrEndpoint,
            list: { [console] workspaceID in
                try await console.listWorktrees(
                    forWorkspaceID: workspaceID, on: hostID)
            },
            remove: { [console, corePin] request in
                try await console.removeWorktree(request, on: hostID, keepingTo: corePin)
            },
            hasWorkingAgent: { [console] in
                console.agents.contains {
                    $0.hostID == hostID
                        && $0.agent.workspaceID == workspaceID
                        && $0.agent.status == .working
                }
            },
            showChanges: showChanges,
            readRemovalRisk: host?.serverKind == .herdrCore || host?.serverKind == .tmux
                ? { [console] request in
                    try await console.worktreeRemovalRisk(request, on: hostID)
                }
                : nil,
            otherWorkspaces: host?.serverKind == .herdrCore
                ? { [console] in console.workspaceLabels(sharingCheckoutOf: request.identity) }
                : nil)
    }
}
