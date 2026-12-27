import Foundation
import HeelerCore
import HeelerExtensionCore

package struct PaneLayoutThumbnail: Equatable, Sendable {
    package struct Tile: Equatable, Sendable {
        package let paneID: String
        package let frame: CGRect
        package let isCurrent: Bool
    }

    package let tiles: [Tile]
    package let waitingCount: Int

    package init(
        terminals: [ConsoleTerminal], selectedPaneID: String, status: (ConsoleTerminal) -> AgentStatus?
    ) {
        waitingCount = terminals.count { terminal in
            guard terminal.paneID != selectedPaneID, terminal.isAgent else { return false }
            return switch status(terminal) {
            case .blocked?, .error?, .done?: true
            default: false
            }
        }
        let tabID = terminals.first { $0.paneID == selectedPaneID }?.tabID
        let placed = terminals.filter { $0.tabID == tabID }.compactMap { terminal in
            terminal.tileFrame.map {
                Tile(paneID: terminal.paneID, frame: $0, isCurrent: terminal.paneID == selectedPaneID)
            }
        }
        tiles = placed.contains(where: \.isCurrent) ? placed : []
    }
}
