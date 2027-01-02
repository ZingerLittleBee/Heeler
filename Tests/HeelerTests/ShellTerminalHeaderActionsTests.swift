import SwiftUI
import Testing

@testable import Heeler

@MainActor
@Suite("Shell Terminal header actions")
struct ShellTerminalHeaderActionsTests {
    @Test func everyOfferedActionIsListedInMenuOrder() {
        let actions = ShellTerminalView.headerActions(
            showTerminals: {}, showPorts: {}, showChanges: {}, showFiles: {},
            showWorktreeDetails: {}, renameWorkspace: {}, renameTab: {}, movePane: {},
            copyablePaneID: "w1:p2", closeConfirmation: confirmation(Asked()),
            isCloseDisabled: false)

        #expect(
            actions.map(\.id)
                == [
                    "terminals", "changes", "files", "ports", "rename-tab", "move-pane",
                    "copy-pane-id", "worktree-details", "rename-workspace", "close-terminal",
                ])
        #expect(actions.filter(\.showsInRow).map(\.id) == ["terminals", "changes", "files"])
        #expect(actions.filter(\.showsInHeader).map(\.id) == ["terminals"])
        #expect(
            actions.filter(\.isInTerminalMenu).map(\.id)
                == ["worktree-details", "rename-workspace", "close-terminal"])
        #expect(actions.first { $0.id == "copy-pane-id" }?.subtitle == "w1:p2")
        #expect(actions.filter { $0.role == .destructive }.map(\.id) == ["close-terminal"])
    }

    @Test func actionsTheHostCannotOfferAreLeftOut() {
        let actions = ShellTerminalView.headerActions(
            showTerminals: {}, showPorts: nil, renameTab: nil, movePane: nil,
            copyablePaneID: nil, closeConfirmation: nil, isCloseDisabled: false)

        #expect(actions.map(\.id) == ["terminals"])
    }

    @Test(arguments: [false, true])
    func closeAsksFirstAndIsDisabledWhileClosing(isCloseDisabled: Bool) throws {
        let asked = Asked()
        let actions = ShellTerminalView.headerActions(
            showTerminals: nil, showPorts: nil, renameTab: nil, movePane: nil,
            copyablePaneID: nil, closeConfirmation: confirmation(asked),
            isCloseDisabled: isCloseDisabled)
        let close = try #require(actions.first)

        #expect(close.isDisabled == isCloseDisabled)
        close.perform()

        #expect(asked.isPresented)
        #expect(!asked.isConfirmed)
    }

    private final class Asked {
        var isPresented = false
        var isConfirmed = false
    }

    private func confirmation(_ asked: Asked) -> AgentDetailHeaderConfirmation {
        AgentDetailHeaderConfirmation(
            title: "Close Terminal?", confirmLabel: "Close Terminal", message: "",
            isPresented: Binding(get: { asked.isPresented }, set: { asked.isPresented = $0 }),
            confirm: { asked.isConfirmed = true })
    }
}
