import HeelerCore
import HeelerDomain
import Observation
import SwiftUI
import UIKit

@MainActor
@Observable
final class TerminalRowActions {
    var tabRename: TabRenameRequest?
    var movePaneRequest: MovePaneRequest?
    var pendingClose: ConsoleTerminal?
    var closeFailure: String?
    var createFailure: String?
    private(set) var creating: Set<TerminalWorkspaceGroup.ID> = []

    func create(
        for id: TerminalWorkspaceGroup.ID, console: ConsoleStore,
        onOpen: @escaping (ConsoleTerminal) -> Void,
        using start: @escaping () async throws -> ShellTerminalIdentity
    ) {
        guard creating.insert(id).inserted else { return }
        Task { @MainActor in
            defer { creating.remove(id) }
            do {
                let identity = try await start()
                guard let terminal = await console.waitForTerminal(identity, on: id.hostID)
                else {
                    createFailure =
                        String(localized: "The terminal was created, but its Workspace hasn't refreshed yet.")
                    return
                }
                onOpen(terminal)
            } catch {
                createFailure = AgentOpenTerminalStore.presentation(for: error).message
            }
        }
    }

    static func current(_ fallback: ConsoleTerminal, in console: ConsoleStore) -> ConsoleTerminal {
        console.terminals.first { $0.id == fallback.id } ?? fallback
    }

    static func closeScope(for terminal: ConsoleTerminal, in console: ConsoleStore) -> TerminalCloseScope {
        if console.closesWorkspaceWithTab(of: terminal) { return .workspace }
        return console.closesTab(of: terminal) ? .tab : .pane
    }

    fileprivate func confirmClose(in console: ConsoleStore) {
        guard let terminal = pendingClose else { return }
        pendingClose = nil
        Task { @MainActor in
            do {
                try await console.closeTerminal(terminal)
            } catch {
                closeFailure = ConsoleStore.tabCloseFailureMessage(for: error)
            }
        }
    }
}

struct TerminalRowActionsPresenter: ViewModifier {
    @Bindable var actions: TerminalRowActions
    let console: ConsoleStore
    @Binding var selection: ConsoleSelection?

    private var pendingCloseScope: TerminalCloseScope {
        actions.pendingClose.map { TerminalRowActions.closeScope(for: $0, in: console) } ?? .tab
    }

    func body(content: Content) -> some View {
        content
            .modifier(TabRenameSheetPresenter(request: $actions.tabRename, console: console))
            .modifier(
                MovePaneSheetPresenter(request: $actions.movePaneRequest, console: console) { request, paneID in
                    let left = ConsoleTerminal.ID(hostID: request.hostID, paneID: request.paneID)
                    if paneID != request.paneID, selection == .terminal(left) { selection = nil }
                })
            .alert(pendingCloseScope.confirmationTitle, isPresented: isPresented($actions.pendingClose)) {
                Button(pendingCloseScope.actionTitle, role: .destructive) {
                    actions.confirmClose(in: console)
                }
                Button("Cancel", role: .cancel) { actions.pendingClose = nil }
            } message: {
                Text(actions.pendingClose.map { pendingCloseScope.message(for: $0) } ?? "")
            }
            .alert("Couldn't Close Terminal", isPresented: isPresented($actions.closeFailure)) {
                Button("OK", role: .cancel) { actions.closeFailure = nil }
            } message: {
                Text(actions.closeFailure ?? "")
            }
            .alert("Couldn't Open Terminal", isPresented: isPresented($actions.createFailure)) {
                Button("OK", role: .cancel) { actions.createFailure = nil }
            } message: {
                Text(actions.createFailure ?? "")
            }
    }

    private func isPresented<Value>(_ value: Binding<Value?>) -> Binding<Bool> {
        Binding(
            get: { value.wrappedValue != nil },
            set: { if !$0 { value.wrappedValue = nil } })
    }
}

struct TerminalRowMenu<WorkspaceItems: View>: View {
    let terminal: ConsoleTerminal
    let isPinned: Bool
    let console: ConsoleStore
    let actions: TerminalRowActions
    @ViewBuilder let workspaceItems: () -> WorkspaceItems

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var capabilities: HostCapabilities { console.capabilities(for: terminal.hostID) }

    var body: some View {
        Section(
            "\(terminal.displayTabTitle) · \(terminal.workspaceLabel ?? String(localized: "Workspace")) · \(terminal.hostName)"
        ) {
            Button(
                PinMenuCopy.terminal(isPinned: isPinned),
                systemImage: PinMenuCopy.symbol(isPinned: isPinned)
            ) {
                withAnimation(reduceMotion ? nil : .snappy) {
                    console.togglePin(hostID: terminal.hostID, paneID: terminal.paneID)
                }
            }
            workspaceItems()
            if capabilities.startsIn(terminal.cwd) {
                Button("Copy Path", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = TerminalRowActions.current(terminal, in: console).cwd
                }
            }
            if capabilities.renamesExistingTabs {
                Button("Rename Tab", systemImage: "rectangle.and.pencil.and.ellipsis") {
                    actions.tabRename = TabRenameRequest(
                        hostID: terminal.hostID, tabID: terminal.tabID,
                        label: terminal.tabLabel ?? "", instance: console.hostCores[terminal.hostID])
                }
            }
            if capabilities.movesPanes {
                Button(MovePaneCopy.action, systemImage: MovePaneCopy.symbol) {
                    actions.movePaneRequest = MovePaneRequest(
                        terminal: TerminalRowActions.current(terminal, in: console),
                        instance: console.hostCores[terminal.hostID])
                }
            }
            if let paneID = capabilities.copyablePaneID(terminal.paneID) {
                CopyPaneIDButton(paneID: paneID)
            }
        }
        if capabilities.closeTab {
            Button(
                TerminalRowActions.closeScope(for: terminal, in: console).actionTitle,
                systemImage: "trash", role: .destructive
            ) {
                actions.pendingClose = TerminalRowActions.current(terminal, in: console)
            }
        }
    }
}

struct TerminalCloseSwipe: ViewModifier {
    let terminal: ConsoleTerminal
    let console: ConsoleStore
    let actions: TerminalRowActions

    func body(content: Content) -> some View {
        content.swipeActions(edge: .trailing, allowsFullSwipe: true) {
            if console.capabilities(for: terminal.hostID).closeTab {
                Button {
                    actions.pendingClose = TerminalRowActions.current(terminal, in: console)
                } label: {
                    Label("Close", systemImage: "trash")
                }
                .tint(.red)
            }
        }
    }
}
