import CoreGraphics
import Foundation
import SwiftUI

package enum AgentComposerKeyboardPresentation: Equatable, Sendable {
    case hidden
    case system
    case tools
}

package struct AgentComposerKeyboardLayout: Equatable {
    package static let minimumToolsHeight: CGFloat = 260

    package let contentInset: CGFloat
    package let availableToolsHeight: CGFloat

    package init(
        currentHeight: CGFloat,
        lastPresentedHeight: CGFloat,
        presentation: AgentComposerKeyboardPresentation,
        softwareKeyboardDismissed: Bool = false
    ) {
        switch presentation {
        case .hidden:
            availableToolsHeight = lastPresentedHeight
            contentInset = currentHeight
        case .system:
            availableToolsHeight = lastPresentedHeight
            contentInset =
                softwareKeyboardDismissed
                ? currentHeight : max(currentHeight, lastPresentedHeight)
        case .tools:
            let toolsHeight =
                lastPresentedHeight > 0
                ? lastPresentedHeight : Self.minimumToolsHeight
            availableToolsHeight = toolsHeight
            contentInset = toolsHeight
        }
    }
}

package enum AgentComposerKeyboardPull {
    package static let touchOverhang: CGFloat = 6
    package static let touchHeight: CGFloat = 22
    package static let touchWidth: CGFloat = 200

    private static let hidingDistance: CGFloat = 44
    private static let flickDistance: CGFloat = 120
    private static let travel: CGFloat = 18
    private static let resistance: CGFloat = 0.55

    package static func grabberOffset(translation: CGFloat) -> CGFloat {
        let pull = max(0, translation)
        return (1 - 1 / (pull * resistance / travel + 1)) * travel
    }

    package static func reachesHidingDistance(translation: CGFloat) -> Bool {
        translation >= hidingDistance
    }

    package static func isFlickDown(translation: CGFloat, predictedTranslation: CGFloat) -> Bool {
        translation > 0 && predictedTranslation >= flickDistance
    }

    package static func isFlickUp(translation: CGFloat, predictedTranslation: CGFloat) -> Bool {
        isFlickDown(translation: -translation, predictedTranslation: -predictedTranslation)
    }
}

package enum SavedChatRemovalCopy {
    package static let action = String(localized: "Remove Saved Chat")
    package static let question = String(localized: "Remove Saved Chat?")
    package static let confirm = String(localized: "Remove")

    package static func message(naming name: String) -> String {
        String(localized: "Removes \u{201C}\(name)\u{201D} and its saved messages from this device. If the Agent is still running, it returns when the Host connects.")
    }
}

package struct AgentCloseLoss: OptionSet, Sendable {
    package let rawValue: Int

    package init(rawValue: Int) {
        self.rawValue = rawValue
    }

    package static let turn = AgentCloseLoss(rawValue: 1 << 0)
    package static let conversation = AgentCloseLoss(rawValue: 1 << 1)
    package static let workspace = AgentCloseLoss(rawValue: 1 << 2)

    package func message(workspace label: String?) -> String {
        let closesWorkspace = contains(.workspace) ? TerminalCloseScope.workspaceMessage(naming: label) : nil
        let pane = subtracting(.workspace)
        guard !pane.isEmpty else { return closesWorkspace ?? "" }
        return [pane.paneMessage, closesWorkspace].compactMap { $0 }.joined(separator: "\n\n")
    }

    private var paneMessage: String {
        if contains(.turn) {
            return contains(.conversation)
                ? String(localized: "This closes the pane on the Host and stops the turn in progress. Resume can't bring this conversation back.")
                : String(localized: "This closes the pane on the Host and stops the turn in progress. You can bring the conversation back from Resume.")
        }
        return String(localized: "This closes the pane on the Host. Resume can't bring this conversation back.")
    }

    package var tabMessage: String? {
        let pane = subtracting(.workspace)
        guard !pane.isEmpty else { return nil }
        if pane.contains(.turn) {
            return pane.contains(.conversation)
                ? String(localized: "Stops a turn in progress. Resume can't bring every conversation in this tab back.")
                : String(localized: "Stops a turn in progress. You can bring the conversations back from Resume.")
        }
        return String(localized: "Resume can't bring every conversation in this tab back.")
    }
}

package enum AgentCloseRequest: Equatable, Sendable {
    case closeAgent(losing: AgentCloseLoss)
    case removeSavedChat

    package var asksFirst: Bool {
        self != .closeAgent(losing: [])
    }
}

package struct AgentCloseConfirmation {
    package let title: String
    package let isPresented: Binding<Bool>
    package let request: AgentCloseRequest
    package let workspace: String?
    package let removeSavedChat: () -> Void
    package let closeAgent: () -> Void

    package init(
        title: String,
        isPresented: Binding<Bool>,
        request: AgentCloseRequest,
        workspace: String? = nil,
        removeSavedChat: @escaping () -> Void,
        closeAgent: @escaping () -> Void
    ) {
        self.title = title
        self.isPresented = isPresented
        self.request = request
        self.workspace = workspace
        self.removeSavedChat = removeSavedChat
        self.closeAgent = closeAgent
    }

    package var question: String {
        switch request {
        case .closeAgent: String(localized: "Close \(title)?")
        case .removeSavedChat: SavedChatRemovalCopy.question
        }
    }

    package var confirmLabel: String {
        switch request {
        case .closeAgent: String(localized: "Close Agent")
        case .removeSavedChat: SavedChatRemovalCopy.confirm
        }
    }

    package var message: String {
        switch request {
        case .closeAgent(let loss):
            loss.message(workspace: workspace)
        case .removeSavedChat:
            SavedChatRemovalCopy.message(naming: title)
        }
    }

    package func confirm() {
        switch request {
        case .closeAgent: closeAgent()
        case .removeSavedChat: removeSavedChat()
        }
    }
}
