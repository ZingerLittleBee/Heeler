import Foundation
import HeelerExtensionCore

/// A terminal Pane joined with its Host, Workspace and Tab from the current
/// session snapshot. Includes Agent panes so each surface can choose its scope.
package struct ConsoleTerminal: Identifiable, Equatable, Sendable {
    package struct ID: Hashable, Sendable {
        package let hostID: Host.ID
        package let paneID: String

        package init(hostID: Host.ID, paneID: String) {
            self.hostID = hostID
            self.paneID = paneID
        }
    }

    package let hostID: Host.ID
    package let hostName: String
    package let hostUsername: String?
    package var pane: PaneInfo
    package let workspaceLabel: String?
    package let tabLabel: String?
    package let workspaceOrder: Int
    package let tabPosition: Int?
    package let snapshotOrder: Int
    package let snapshotAgentKind: String?
    /// A core Terminal between losing its program and its new shell.
    package var isRestarting = false
    /// A core Terminal's grid. Herdr TUI Hosts do not report one.
    package var gridColumns: Int?
    package var gridRows: Int?

    package var tabLabelIsAutomatic = false
    package var foregroundCommand: String?
    package var runningCommand: String?

    package init(
        hostID: Host.ID,
        hostName: String,
        hostUsername: String? = nil,
        pane: PaneInfo,
        workspaceLabel: String?,
        tabLabel: String?,
        workspaceOrder: Int,
        tabPosition: Int?,
        snapshotOrder: Int,
        snapshotAgentKind: String?,
        isRestarting: Bool = false,
        gridColumns: Int? = nil,
        gridRows: Int? = nil,
        tabLabelIsAutomatic: Bool = false,
        foregroundCommand: String? = nil,
        runningCommand: String? = nil
    ) {
        self.hostID = hostID
        self.hostName = hostName
        self.hostUsername = hostUsername
        self.pane = pane
        self.workspaceLabel = workspaceLabel
        self.tabLabel = tabLabel
        self.workspaceOrder = workspaceOrder
        self.tabPosition = tabPosition
        self.snapshotOrder = snapshotOrder
        self.snapshotAgentKind = snapshotAgentKind
        self.isRestarting = isRestarting
        self.gridColumns = gridColumns
        self.gridRows = gridRows
        self.tabLabelIsAutomatic = tabLabelIsAutomatic
        self.foregroundCommand = foregroundCommand
        self.runningCommand = runningCommand
    }

    package var id: ID { ID(hostID: hostID, paneID: paneID) }
    package var paneID: String { pane.paneID }
    package var terminalID: String { pane.terminalID }
    package var workspaceID: String { pane.workspaceID }
    package var tabID: String { pane.tabID }
    package var paneLabel: String? { pane.label }
    package var agentKind: String? { nonempty(pane.agent) ?? nonempty(snapshotAgentKind) }
    package var isAgent: Bool { snapshotAgentKind != nil || agentKind != nil }
    package var agentID: ConsoleAgent.ID? {
        isAgent ? ConsoleAgent.ID(hostID: hostID, paneID: paneID) : nil
    }
    package var title: String? {
        nonempty(pane.terminalTitleStripped) ?? nonempty(pane.title)
    }
    package var displayTitle: String {
        nonempty(paneLabel) ?? title ?? nonempty(tabLabel) ?? String(localized: "Terminal")
    }
    /// The Tab's label when the user named it. herdr's default label is the
    /// Tab's position, which it renumbers as Tabs close, so a label equal to
    /// the position reads as unnamed, as `ConsoleAgent.showsTabLabel` does.
    package var customTabLabel: String? {
        guard let label = nonempty(tabLabel?.trimmingCharacters(in: .whitespacesAndNewlines))
        else { return nil }
        return tabPosition.map { label == String($0) } == true ? nil : label
    }
    /// The Tab as the user named it, else its position, else its id.
    package var displayTabTitle: String {
        if let customTabLabel { return String(localized: "Tab \u{201C}\(customTabLabel)\u{201D}") }
        if let tabPosition { return String(localized: "Tab \(tabPosition)") }
        let label = nonempty(tabLabel) ?? tabID
        return String(localized: "Tab \(label)")
    }
    /// Foreground cwd follows `cd`; launch cwd remains the fallback.
    package var cwd: String { nonempty(pane.foregroundCwd) ?? nonempty(pane.cwd) ?? "" }
    package var displayCwd: String {
        guard let hostUsername, !hostUsername.isEmpty else { return cwd }
        let homes =
            hostUsername == "root"
            ? ["/root"] : ["/Users/\(hostUsername)", "/home/\(hostUsername)"]
        guard let home = homes.first(where: { cwd == $0 || cwd.hasPrefix("\($0)/") })
        else { return cwd }
        return cwd == home ? "~" : "~\(cwd.dropFirst(home.count))"
    }

    /// Terminals search matching: trimmed, case-insensitive substring over what a
    /// Terminals row and its menu show. An empty query matches everything.
    package func matchesSearch(_ query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return true }
        return [hostName, workspaceLabel, tabLabel, paneLabel, title, cwd, runningCommand]
            .contains { $0?.range(of: needle, options: .caseInsensitive) != nil }
    }

    private func nonempty(_ value: String?) -> String? {
        value.flatMap { $0.isEmpty ? nil : $0 }
    }
}
