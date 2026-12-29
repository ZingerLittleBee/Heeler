import Foundation
import HeelerExtensionCore

/// The Server backend an Agent runs under, as the `backend` row field renders it.
package enum AgentBackend: String, Codable, Hashable, Sendable, CaseIterable {
    case core
    case tui
    case rex
    case tmux
}

/// One row of the Console (#8): an Agent joined with its Host identity and
/// workspace context. The Console can group these rows by Host or Workspace.
package struct ConsoleAgent: Identifiable, Sendable, Equatable {
    /// Pane addresses are unique per herdr session, not across Hosts; the
    /// row identity pairs them.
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
    package let backend: AgentBackend?
    /// SSH account name, used only for conservative presentation of standard
    /// macOS/Linux home paths as `~`. The actual remote path stays unchanged.
    package let hostUsername: String?
    package var agent: Agent
    /// Workspace label from the session snapshot; nil when the snapshot did
    /// not carry the workspace.
    package let workspaceLabel: String?
    package let tabLabel: String?
    package let paneLabel: String?
    /// One-based position within the snapshot's workspace tabs. herdr's
    /// automatic label uses position, not TabInfo.number's stable identity.
    package let tabPosition: Int?
    package let workspaceTabCount: Int
    /// Panes in the Agent's tab, shells included; decides whether a close
    /// takes the whole tab or only this Agent's pane.
    package let tabPaneCount: Int
    /// Collection order from session.snapshot.agents for the `spaces` sort.
    package let snapshotOrder: Int?
    /// Snapshot git metadata when the workspace reported any. Presence does
    /// not mean this is removable: the main checkout is reported with
    /// `isLinkedWorktree == false` too.
    package let repositoryCheckout: RepositoryCheckout?
    package var startsTerminalsInWindowsDirectories = false
    package var tabLabelIsAutomatic = false
    package var savedHelperLead: String?
    package var savedWorkspaceOrder: Int?
    /// Only the resolved directory from the latest PaneInfo.
    private var paneDirectory: String?

    package var id: ID { ID(hostID: hostID, paneID: agent.paneID) }

    /// The one Agent whose session file `AgentSessionUsage` knows how to
    /// fold. Another Agent that came to report a path would only have its
    /// file downloaded and parsed for nothing.
    package static let sessionFileAgent = "omp"

    /// The Agent's own session transcript on the Host, when herdr reports one
    /// by path for `sessionFileAgent` (#325). A reference herdr resolves
    /// itself carries no path to read, so those stay nil rather than being
    /// guessed at.
    package var sessionFilePath: String? {
        guard
            let session = agent.agentSession, session.kind == .path,
            session.agent == Self.sessionFileAgent
        else { return nil }
        return session.value.isEmpty ? nil : session.value
    }

    package init(
        hostID: Host.ID,
        hostName: String,
        agent: Agent,
        workspaceLabel: String?,
        repositoryCheckout: RepositoryCheckout?,
        backend: AgentBackend? = nil,
        hostUsername: String? = nil,
        tabLabel: String? = nil,
        tabPosition: Int? = nil,
        workspaceTabCount: Int = 0,
        tabPaneCount: Int = 1,
        snapshotOrder: Int? = nil,
        paneLabel: String? = nil,
        tabLabelIsAutomatic: Bool = false
    ) {
        self.hostID = hostID
        self.hostName = hostName
        self.backend = backend
        self.hostUsername = hostUsername
        self.agent = agent
        self.workspaceLabel = workspaceLabel
        self.tabLabel = tabLabel
        self.paneLabel = paneLabel
        self.tabPosition = tabPosition
        self.workspaceTabCount = workspaceTabCount
        self.tabPaneCount = tabPaneCount
        self.snapshotOrder = snapshotOrder
        self.repositoryCheckout = repositoryCheckout
        self.tabLabelIsAutomatic = tabLabelIsAutomatic
    }

    package var repoName: String? { repositoryCheckout?.repoName }

    /// Protocol 20 has no custom-name bit. A manual name equal to the
    /// automatic position cannot be distinguished from an automatic name.
    package var showsTabLabel: Bool {
        guard let tabLabel, !tabLabel.isEmpty else { return false }
        if workspaceTabCount > 1 { return true }
        guard let tabPosition else { return true }
        return tabLabel != String(tabPosition)
    }

    package var customTabLabel: String? {
        guard !tabLabelIsAutomatic else { return nil }
        let label = (tabLabel ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty else { return nil }
        return tabPosition.map { label == String($0) } == true ? nil : label
    }

    package var checkoutPath: String? { repositoryCheckout?.checkoutPath }

    /// The Agent's current directory: latest pane foreground cwd, then pane
    /// cwd, then its last Agent snapshot, then the workspace checkout path.
    /// Consumers of where the Agent's program runs use `agent.cwd` instead:
    /// herdr's launch cwd on a Herdr TUI Host, and on herdr-core the
    /// foreground's sample, else the Terminal's launch directory.
    package var directory: String? {
        paneDirectory ?? nonempty(agent.foregroundCwd) ?? nonempty(agent.cwd)
            ?? nonempty(checkoutPath)
    }

    package mutating func updateDirectory(from pane: PaneInfo) {
        guard describes(pane) else { return }
        paneDirectory = nonempty(pane.foregroundCwd) ?? nonempty(pane.cwd)
    }

    package mutating func updateTitles(from pane: PaneInfo) {
        guard describes(pane), pane.agent == agent.reportedKind else { return }
        agent.adoptTitles(of: pane)
    }

    package func showsSamePaneValues(as other: ConsoleAgent) -> Bool {
        directory == other.directory
            && agent.title == other.agent.title
            && agent.terminalTitleStripped == other.agent.terminalTitleStripped
            && agent.paneTitle == other.agent.paneTitle
    }

    private func describes(_ pane: PaneInfo) -> Bool {
        pane.paneID == agent.paneID
            && pane.terminalID == agent.terminalID
            && pane.workspaceID == agent.workspaceID
            && pane.tabID == agent.tabID
    }

    private func nonempty(_ value: String?) -> String? {
        value.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Console badge and destructive-action eligibility come only from the
    /// latest session snapshot's explicit linkage bit.
    package var isLinkedWorktree: Bool { repositoryCheckout?.isLinkedWorktree == true }

    /// The directory the skills probe treats as the agent's project root:
    /// the worktree checkout when the workspace has one, else `agent.cwd`,
    /// where its program runs. Deliberately not `directory`, which follows
    /// the pane's foreground: agents load project skills from where they
    /// started.
    package var skillsProjectRoot: String? {
        if let checkoutPath, !checkoutPath.isEmpty { return checkoutPath }
        return agent.cwd.isEmpty ? nil : agent.cwd
    }

    /// Client-side Agents search (#292): a trimmed, case-insensitive
    /// substring match over what an Agent row shows: its Host, working
    /// directory, kind, and title/visible text. An empty query matches every
    /// agent.
    package func matchesAgentSearch(_ query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return true }
        let candidates: [String?] = [
            hostName,
            agent.cwd,
            agent.kind,
            workspaceLabel,
            tabLabel,
            paneLabel,
            agent.title,
            agent.paneTitle,
            agent.displayName,
            agent.terminalTitle,
            agent.terminalTitleStripped,
        ]
        return candidates.contains {
            guard let field = $0, !field.isEmpty else { return false }
            return field.range(of: needle, options: .caseInsensitive) != nil
        }
    }

    /// `agent.cwd` as a Console row should print it. The snapshot
    /// carries the expanded remote path but not `$HOME`, so only the
    /// account's conventional macOS/Linux homes are shortened to `~`; every
    /// other path stays exactly as the Agent reported it.
    package var displayCwd: String { displayPath(agent.cwd) }

    /// A path on this Agent's Host, shortened as `displayCwd` is.
    package func displayPath(_ path: String) -> String {
        guard let hostUsername, !hostUsername.isEmpty else { return path }
        let homes =
            hostUsername == "root"
            ? ["/root"]
            : ["/Users/\(hostUsername)", "/home/\(hostUsername)"]
        guard let home = homes.first(where: { path == $0 || path.hasPrefix("\($0)/") })
        else { return path }
        return path == home ? "~" : "~\(path.dropFirst(home.count))"
    }
}

/// The snapshot's exact git checkout identity for one workspace. Workspace
/// ids are reusable slots, so destructive actions match this tuple too.
package struct RepositoryCheckout: Codable, Sendable, Equatable, Hashable {
    package let repoKey: String
    package let repoName: String
    package let repoRoot: String
    package let checkoutPath: String
    package let isLinkedWorktree: Bool

    package init(
        repoKey: String,
        repoName: String,
        repoRoot: String,
        checkoutPath: String,
        isLinkedWorktree: Bool
    ) {
        self.repoKey = repoKey
        self.repoName = repoName
        self.repoRoot = repoRoot
        self.checkoutPath = checkoutPath
        self.isLinkedWorktree = isLinkedWorktree
    }

    package init(_ info: WorkspaceWorktreeInfo) {
        self.init(
            repoKey: info.repoKey,
            repoName: info.repoName,
            repoRoot: info.repoRoot,
            checkoutPath: info.checkoutPath,
            isLinkedWorktree: info.isLinkedWorktree)
    }
}

/// A workspace known for a Host from its latest session snapshot, offered as
/// a target in the new-agent and new-terminal flows (#12, #316). Identity is
/// herdr's opaque `workspace_id`; the label is what the picker shows.
package struct ConsoleWorkspace: Codable, Identifiable, Hashable, Sendable {
    package let id: String
    package let label: String
    /// Position in the snapshot's workspace list, which is herdr's sidebar
    /// order; the Terminals list keeps it, the pickers sort by label.
    package let order: Int
    package let checkout: RepositoryCheckout?
    package let launchDirectory: String?
    package var helperLead = HelperLead.listedBefore
    package var isLeadPicked = false
    package static let leadTokenName = "heeler_lead"

    package enum HelperLead: Codable, Hashable, Sendable {
        case listedBefore
        case declared(String)
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case label
        case order
        case checkout
        case launchDirectory
        case helperLead
        case isLeadPicked
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        label = try container.decode(String.self, forKey: .label)
        order = try container.decode(Int.self, forKey: .order)
        checkout = try container.decodeIfPresent(RepositoryCheckout.self, forKey: .checkout)
        launchDirectory = try container.decodeIfPresent(String.self, forKey: .launchDirectory)
        helperLead = try container.decodeIfPresent(HelperLead.self, forKey: .helperLead) ?? .listedBefore
        isLeadPicked = try container.decodeIfPresent(Bool.self, forKey: .isLeadPicked) ?? false
    }

    /// The snapshot's checkout path, when the workspace reported git
    /// metadata: the one directory the Workspace itself vouches for.
    package var checkoutPath: String? { checkout?.checkoutPath }

    package init(
        id: String, label: String, order: Int = Int.max, checkout: RepositoryCheckout? = nil,
        launchDirectory: String? = nil
    ) {
        self.id = id
        self.label = label
        self.order = order
        self.checkout = checkout
        self.launchDirectory = launchDirectory
    }
}

package extension AgentStatus {
    /// The status as the UI spells it, or nil when there is nothing to say:
    /// herdr reports `unknown` for an Agent whose state it cannot read, and
    /// the word on its own tells the user nothing, so it is left out rather
    /// than shown. Statuses this build does not recognize are still shown,
    /// as herdr spells them.
    var displayTitle: String? {
        switch self {
        case .unknown: nil
        case .idle: String(localized: "Idle")
        case .working: String(localized: "Working")
        case .blocked: String(localized: "Blocked")
        case .done: String(localized: "Agent status Done", defaultValue: "Done", comment: "Agent status, not the button that closes a sheet")
        case .error: String(localized: "Error")
        default: rawValue.capitalized
        }
    }

    /// Console sort bucket: Blocked/Error > Done > Working > Idle. The order
    /// tracks how much attention each status asks for: Blocked needs an
    /// answer, Error reports a failure, Done has a result to read,
    /// Working needs nothing, Idle least of all. Unknown and any status this
    /// build does not recognize (herdr's API has no stability guarantee)
    /// share the bottom bucket — a status we cannot interpret is not
    /// actionable, so it must not outrank one we can.
    var consoleSortBucket: Int {
        switch self {
        case .blocked, .error: 0
        case .done: 1
        case .working: 2
        case .idle: 3
        default: 4
        }
    }
}

package extension [ConsoleAgent] {
    /// Pins always lead by recency. Remaining Agents sort by status priority
    /// across every Server Kind, then by Host, catalog Server order, and each
    /// Server's listed snapshot order so equal-status rows stay stable.
    func consoleSorted(
        serverOrder: [Host.ID: Int] = [:],
        pinRank: (ConsoleAgent) -> Int? = { _ in nil }
    ) -> [ConsoleAgent] {
        sorted { lhs, rhs in
            let lhsRank = pinRank(lhs)
            let rhsRank = pinRank(rhs)
            switch (lhsRank, rhsRank) {
            case (let lhsRank?, let rhsRank?):
                if lhsRank != rhsRank { return lhsRank < rhsRank }
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                break
            }
            let lhsBucket = lhs.agent.status.consoleSortBucket
            let rhsBucket = rhs.agent.status.consoleSortBucket
            if lhsBucket != rhsBucket { return lhsBucket < rhsBucket }
            if lhs.hostName != rhs.hostName { return lhs.hostName < rhs.hostName }
            if lhs.hostID != rhs.hostID {
                let lhsServer = serverOrder[lhs.hostID] ?? Int.max
                let rhsServer = serverOrder[rhs.hostID] ?? Int.max
                if lhsServer != rhsServer { return lhsServer < rhsServer }
                return lhs.hostID.uuidString < rhs.hostID.uuidString
            }
            let lhsOrder = lhs.snapshotOrder ?? Int.max
            let rhsOrder = rhs.snapshotOrder ?? Int.max
            if lhsOrder != rhsOrder { return lhsOrder < rhsOrder }
            let lhsWorkspace = lhs.workspaceLabel ?? ""
            let rhsWorkspace = rhs.workspaceLabel ?? ""
            if lhsWorkspace != rhsWorkspace { return lhsWorkspace < rhsWorkspace }
            return lhs.agent.paneID < rhs.agent.paneID
        }
    }
}
