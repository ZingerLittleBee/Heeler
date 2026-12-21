import Foundation
import HeelerExtensionCore
import HeelerCore

/// A saved Chat entry point, not a claim that its Agent is still running.
/// Only identity, conversation binding and display context survive relaunch.
package struct ChatCachedAgent: Codable, Equatable, Sendable {
    package let hostID: UUID
    package let paneID: String
    package let terminalID: String
    package let workspaceID: String
    package let tabID: String
    package let kind: String
    package let name: String?
    package let title: String
    package let terminalTitle: String?
    package let terminalTitleStripped: String?
    package let paneTitle: String?
    package var agentSession: AgentSessionInfo?
    package let tokens: [String: String]
    /// A client-resolved conversation title (such as Antigravity CLI's
    /// `.pbtxt` annotation title) kept until SFTP resolves the live session.
    package var conversationTitle: String?
    package var coreScope: String?
    package let cwd: String
    package let foregroundCwd: String?
    package let workspaceLabel: String?
    package let tabLabel: String?
    package let paneLabel: String?
    package let tabPosition: Int?
    package let workspaceTabCount: Int
    package let tabPaneCount: Int
    package let tabLabelIsAutomatic: Bool
    package let snapshotOrder: Int?
    package var sortBucket: Int?
    package var helperLead: String?
    package var workspaceOrder: Int?

    package init(_ agent: ConsoleAgent, conversationTitle: String? = nil, coreScope: String? = nil) {
        hostID = agent.hostID
        paneID = agent.agent.paneID
        terminalID = agent.agent.terminalID
        workspaceID = agent.agent.workspaceID
        tabID = agent.agent.tabID
        kind = agent.agent.kind
        name = agent.agent.name
        title = agent.agent.title
        terminalTitle = agent.agent.terminalTitle
        terminalTitleStripped = agent.agent.terminalTitleStripped
        paneTitle = agent.agent.paneTitle
        agentSession = agent.agent.agentSession
        tokens = agent.agent.tokens
        self.conversationTitle = conversationTitle
        self.coreScope = coreScope
        cwd = agent.agent.cwd
        foregroundCwd = agent.directory
        workspaceLabel = agent.workspaceLabel
        tabLabel = agent.tabLabel
        paneLabel = agent.paneLabel
        tabPosition = agent.tabPosition
        workspaceTabCount = agent.workspaceTabCount
        tabPaneCount = agent.tabPaneCount
        tabLabelIsAutomatic = agent.tabLabelIsAutomatic
        snapshotOrder = agent.snapshotOrder
        sortBucket = agent.agent.status == .unknown ? nil : agent.agent.status.consoleSortBucket
    }

    private enum CodingKeys: String, CodingKey {
        case hostID, paneID, terminalID, workspaceID, tabID, kind, name, title
        case terminalTitle, terminalTitleStripped, paneTitle, agentSession, tokens, conversationTitle, coreScope
        case cwd, foregroundCwd, workspaceLabel, tabLabel, paneLabel
        case tabPosition, workspaceTabCount, tabPaneCount, tabLabelIsAutomatic, snapshotOrder, sortBucket
        case helperLead, workspaceOrder
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        hostID = try container.decode(UUID.self, forKey: .hostID)
        paneID = try container.decode(String.self, forKey: .paneID)
        terminalID = try container.decode(String.self, forKey: .terminalID)
        workspaceID = try container.decode(String.self, forKey: .workspaceID)
        tabID = try container.decode(String.self, forKey: .tabID)
        kind = try container.decode(String.self, forKey: .kind)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        title = try container.decode(String.self, forKey: .title)
        terminalTitle = try container.decodeIfPresent(String.self, forKey: .terminalTitle)
        terminalTitleStripped = try container.decodeIfPresent(String.self, forKey: .terminalTitleStripped)
        paneTitle = try container.decodeIfPresent(String.self, forKey: .paneTitle)
        agentSession = try container.decodeIfPresent(AgentSessionInfo.self, forKey: .agentSession)
        tokens = try container.decodeIfPresent([String: String].self, forKey: .tokens) ?? [:]
        conversationTitle = try container.decodeIfPresent(String.self, forKey: .conversationTitle)
        coreScope = try container.decodeIfPresent(String.self, forKey: .coreScope)
        cwd = try container.decode(String.self, forKey: .cwd)
        foregroundCwd = try container.decodeIfPresent(String.self, forKey: .foregroundCwd)
        workspaceLabel = try container.decodeIfPresent(String.self, forKey: .workspaceLabel)
        tabLabel = try container.decodeIfPresent(String.self, forKey: .tabLabel)
        paneLabel = try container.decodeIfPresent(String.self, forKey: .paneLabel)
        tabPosition = try container.decodeIfPresent(Int.self, forKey: .tabPosition)
        workspaceTabCount = try container.decode(Int.self, forKey: .workspaceTabCount)
        tabPaneCount = try container.decodeIfPresent(Int.self, forKey: .tabPaneCount) ?? 1
        tabLabelIsAutomatic = try container.decodeIfPresent(Bool.self, forKey: .tabLabelIsAutomatic) ?? true
        snapshotOrder = try container.decodeIfPresent(Int.self, forKey: .snapshotOrder)
        sortBucket = try container.decodeIfPresent(Int.self, forKey: .sortBucket)
        helperLead = try container.decodeIfPresent(String.self, forKey: .helperLead)
        workspaceOrder = try container.decodeIfPresent(Int.self, forKey: .workspaceOrder)
    }

    package func consoleAgent(for host: HeelerCore.Host) -> ConsoleAgent {
        var restored = ConsoleAgent(
            hostID: host.id, hostName: host.hostName,
            agent: Agent(
                terminalID: terminalID, kind: kind, title: title, status: .unknown,
                workspaceID: workspaceID, tabID: tabID, paneID: paneID, cwd: cwd,
                revision: 0, name: name,
                terminalTitle: terminalTitle, terminalTitleStripped: terminalTitleStripped,
                paneTitle: paneTitle, agentSession: agentSession, tokens: tokens,
                foregroundCwd: foregroundCwd),
            workspaceLabel: workspaceLabel, repositoryCheckout: nil,
            backend: host.serverKind.agentBackend,
            hostUsername: host.username, tabLabel: tabLabel, tabPosition: tabPosition,
            workspaceTabCount: workspaceTabCount, tabPaneCount: tabPaneCount,
            snapshotOrder: snapshotOrder, paneLabel: paneLabel,
            tabLabelIsAutomatic: tabLabelIsAutomatic)
        restored.savedHelperLead = helperLead
        restored.savedWorkspaceOrder = workspaceOrder
        return restored
    }

    package func isValid(for host: HeelerCore.Host) -> Bool {
        guard hostID == host.id, !paneID.isEmpty,
            let program = ChatProgram(rawValue: kind),
            case .bound(let reference) = ConversationReference.resolve(agentSession)
        else { return false }
        return reference.program == program
    }
}

/// A Workspace's git checkout as the Host's last snapshot reported it. Saved
/// entries carry no checkout of their own, so this places them By Workspace
/// as the live Agents were placed, even where the entries of a checkout are
/// not saved.
package struct ChatCachedWorkspace: Codable, Equatable, Sendable {
    package let id: String
    package let label: String?
    package let checkout: RepositoryCheckout
    /// The branch the latest Changes read of the checkout found, which
    /// titles it in a repository's card until a read of this launch lands.
    package var branch: CheckoutHead.Branch? = nil

    /// Each Workspace among `agents` that reported a checkout, by id so an
    /// unchanged snapshot saves nothing. A checkout keeps the branch
    /// `previous` holds for its path.
    package static func structure(
        of agents: [ConsoleAgent], workspaces: [ConsoleWorkspace] = [], keeping previous: [Self]
    ) -> [Self] {
        func branch(_ checkout: RepositoryCheckout) -> CheckoutHead.Branch? {
            previous.first { $0.checkout.checkoutPath == checkout.checkoutPath }?.branch
        }
        var seen: Set<String> = []
        var structure = agents.compactMap { agent -> Self? in
            guard let checkout = agent.repositoryCheckout, seen.insert(agent.agent.workspaceID).inserted
            else { return nil }
            return Self(
                id: agent.agent.workspaceID, label: agent.workspaceLabel, checkout: checkout,
                branch: branch(checkout))
        }
        let worktreeRepos = Set(structure.lazy.filter(\.checkout.isLinkedWorktree).map(\.checkout.repoKey))
        var mainRepos = Set(structure.lazy.filter { !$0.checkout.isLinkedWorktree }.map(\.checkout.repoKey))
        for workspace in workspaces {
            guard let checkout = workspace.checkout, !checkout.isLinkedWorktree,
                worktreeRepos.contains(checkout.repoKey), mainRepos.insert(checkout.repoKey).inserted,
                seen.insert(workspace.id).inserted
            else { continue }
            structure.append(
                Self(id: workspace.id, label: workspace.label, checkout: checkout, branch: branch(checkout)))
        }
        return structure.sorted { $0.id < $1.id }
    }

    package init(
        id: String,
        label: String?,
        checkout: RepositoryCheckout,
        branch: CheckoutHead.Branch? = nil
    ) {
        self.id = id
        self.label = label
        self.checkout = checkout
        self.branch = branch
    }
}

/// A Host id alone is insufficient: a Host whose herdr session, account, or
/// machine changed must not revive another server's saved pane-to-
/// conversation bindings. The machine is the host key the device trusts for
/// the Host (ADR 0022), since every Route must present it; a directory or
/// Host without one falls back to the primary route, as directories were
/// compared before Routes.
package struct ChatAgentDirectory: Codable, Equatable, Sendable {
    /// What a directory gives the Console: the saved entries, the Workspace
    /// structure they were listed in, and the Host's last plugin sidebar
    /// snapshot.
    package struct Contents: Equatable, Sendable {
        package var agents: [ChatCachedAgent] = []
        package var workspaces: [ChatCachedWorkspace] = []
        package var sidebarSnapshot: AgentRowLayoutSnapshot? = nil

        package init(
            agents: [ChatCachedAgent] = [],
            workspaces: [ChatCachedWorkspace] = [],
            sidebarSnapshot: AgentRowLayoutSnapshot? = nil
        ) {
            self.agents = agents
            self.workspaces = workspaces
            self.sidebarSnapshot = sidebarSnapshot
        }
    }

    package var formatVersion = 1
    package let host: HostIdentity
    package let agents: [ChatCachedAgent]
    /// Nil in directories saved before the structure was kept.
    package let workspaces: [ChatCachedWorkspace]?
    /// Nil when the Host has no plugin snapshot or before snapshots were kept.
    package let sidebarSnapshot: AgentRowLayoutSnapshot?

    package struct HostIdentity: Codable, Equatable, Sendable {
        package let id: UUID
        package let address: String
        package let port: Int
        package let username: String
        package let sessionName: String
        package let jumpAddress: String
        package let jumpPort: Int
        package let jumpUsername: String
        /// SHA-256 digests of the host keys trusted for the Host when saved,
        /// sorted. Nil in directories saved before Routes or before the Host
        /// had a key of its own.
        package let hostKeys: [Data]?
        /// The socket of the Host's Herdr Endpoint, which names the herdr
        /// server as `sessionName` does for herdr's own layout. Nil for the
        /// default socket and in directories saved before endpoints.
        package let herdrSocketPath: String?

        package init(_ host: HeelerCore.Host, hostKeys: Set<Data>) {
            let route = host.primaryRoute
            id = host.id
            address = route.address
            port = route.port
            username = host.username
            sessionName = host.sessionName
            jumpAddress = route.jumpAddress
            jumpPort = route.jumpPort
            jumpUsername = host.jumpUsername(on: route)
            self.hostKeys = hostKeys.isEmpty ? nil : hostKeys.sorted { $0.lexicographicallyPrecedes($1) }
            herdrSocketPath = host.herdrEndpoint?.socketPath
        }

        /// Whether a directory saved under this identity belongs to `current`.
        /// Routes may change freely while a trusted key is shared: a Host
        /// can trust a key per algorithm, and adding one keeps the others.
        package func admits(_ current: HostIdentity) -> Bool {
            guard id == current.id, username == current.username,
                sessionName == current.sessionName,
                herdrSocketPath == current.herdrSocketPath
            else { return false }
            if let saved = hostKeys, let trusted = current.hostKeys {
                return !Set(saved).isDisjoint(with: trusted)
            }
            return address == current.address && port == current.port
                && jumpAddress == current.jumpAddress && jumpPort == current.jumpPort
                && jumpUsername == current.jumpUsername
        }
    }

    package init(_ contents: Contents, for host: HeelerCore.Host, hostKeys: Set<Data>) {
        self.host = HostIdentity(host, hostKeys: hostKeys)
        agents = contents.agents.filter { $0.isValid(for: host) }
        workspaces = contents.workspaces
        sidebarSnapshot = contents.sidebarSnapshot
    }

    package func belongs(to host: HeelerCore.Host, hostKeys: Set<Data>) -> Bool {
        formatVersion == 1 && self.host.admits(HostIdentity(host, hostKeys: hostKeys))
    }

    package func contents(for host: HeelerCore.Host, hostKeys: Set<Data>) -> Contents {
        guard belongs(to: host, hostKeys: hostKeys) else { return Contents() }
        return Contents(
            agents: agents.filter { $0.isValid(for: host) },
            workspaces: workspaces ?? [],
            sidebarSnapshot: sidebarSnapshot)
    }

    /// The digests of the host keys the device trusts for `hostID`, read
    /// from this device's TOFU store; nothing is asked of the Host.
    package static func trustedHostKeys(for hostID: UUID, in knownHosts: any KnownHostsStore) async -> Set<Data> {
        let key = HostKeyTrust.hostKey(hostID)
        return Set(await knownHosts.fingerprints(host: key.host, port: key.port).map(\.digest))
    }

    static func trustedHostKeysSync(for hostID: UUID, in knownHosts: any KnownHostsStore) -> Set<Data>? {
        let key = HostKeyTrust.hostKey(hostID)
        return knownHosts.fingerprintsSync(host: key.host, port: key.port).map { Set($0.map(\.digest)) }
    }
}
