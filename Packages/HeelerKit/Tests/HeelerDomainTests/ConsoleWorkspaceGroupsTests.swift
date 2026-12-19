import Foundation
import Testing

import HeelerExtensionCore
import HeelerCore
import HeelerDomain
import HeelerCoreTestSupport
import HeelerDomainTestSupport

@MainActor
@Suite("Per-host workspace groups and By Host & Workspace presentation")
struct ConsoleWorkspaceGroupsTests {
    private func makeAgent(
        host: Host,
        workspaceID: String,
        paneID: String,
        title: String = "Task",
        status: AgentStatus = .idle,
        workspaceLabel: String? = nil,
        checkout: RepositoryCheckout? = nil
    ) -> ConsoleAgent {
        let cwd = checkout?.checkoutPath ?? "/work/\(workspaceID)"
        let agent = Agent(
            terminalID: "term_\(paneID)",
            kind: "codex",
            title: title,
            status: status,
            workspaceID: workspaceID,
            tabID: "\(workspaceID):t1",
            paneID: paneID,
            cwd: cwd,
            revision: 1)
        return ConsoleAgent(
            hostID: host.id,
            hostName: host.displayName,
            agent: agent,
            workspaceLabel: workspaceLabel,
            repositoryCheckout: checkout)
    }

    private func makeTerminal(
        host: Host,
        workspaceID: String,
        paneID: String,
        workspaceLabel: String? = nil,
        cwd: String = "/work/shell",
        command: String? = nil
    ) -> ConsoleTerminal {
        let pane = PaneInfo(
            agentStatus: .unknown,
            focused: false,
            paneID: paneID,
            revision: 1,
            tabID: "\(workspaceID):t1",
            terminalID: "term_\(paneID)",
            workspaceID: workspaceID,
            cwd: cwd,
            title: "zsh")
        return ConsoleTerminal(
            hostID: host.id,
            hostName: host.displayName,
            pane: pane,
            workspaceLabel: workspaceLabel,
            tabLabel: "shell",
            workspaceOrder: 0,
            tabPosition: 0,
            snapshotOrder: 0,
            snapshotAgentKind: nil,
            foregroundCommand: command,
            runningCommand: command)
    }

    // MARK: - Store CRUD & persistence

    @Test func createsRenamesReordersDeletesAndPersistsGroupsPerHost() throws {
        let defaults = InMemoryUserDefaults()
        let hostA = Host.fixture(name: "studio", address: "studio.example")
        let hostB = Host.fixture(name: "laptop", address: "laptop.example")
        let wsA1 = ConsoleWorkspaceSection.ID(hostID: hostA.id, workspaceID: "ws-1")
        let wsA2 = ConsoleWorkspaceSection.ID(hostID: hostA.id, workspaceID: "ws-2")
        let wsB1 = ConsoleWorkspaceSection.ID(hostID: hostB.id, workspaceID: "ws-1")

        let store = ConsoleWorkspaceGroupStore(defaults: defaults)
        #expect(store.createGroup(name: "   ", hostIDs: [hostA.id]) == nil)
        #expect(store.createGroup(name: "Backend", hostIDs: []) == nil)

        let backend = try #require(store.createGroup(name: "  Backend  ", hostIDs: [hostA.id], workspaceIDs: [wsA1]))
        let infra = try #require(store.createGroup(name: "Infra", hostIDs: [hostA.id], workspaceIDs: [wsA2]))
        let laptopGroup = try #require(store.createGroup(name: "Personal", hostIDs: [hostB.id], workspaceIDs: [wsB1]))

        #expect(backend.name == "Backend")
        #expect(store.groups(for: [hostA.id]).map(\.name) == ["Backend", "Infra"])
        #expect(store.groups(for: [hostB.id]).map(\.name) == ["Personal"])

        // Moving wsA1 to Infra removes it from Backend (single group per Host).
        store.assign([wsA1], to: infra.id, hostIDs: [hostA.id])
        #expect(store.group(containing: [wsA1], on: [hostA.id])?.id == infra.id)
        #expect(store.group(with: backend.id)?.workspaceIDs.contains(wsA1) == false)
        // Host B's workspace with the same raw workspaceID is untouched.
        #expect(store.group(containing: [wsB1], on: [hostB.id])?.id == laptopGroup.id)

        // Rename rejects blanks and updates trimmed names.
        #expect(!store.renameGroup(backend.id, to: " \n "))
        #expect(store.renameGroup(backend.id, to: "  Services "))
        #expect(store.group(with: backend.id)?.name == "Services")

        // Reorder Host A's groups without disturbing Host B.
        store.moveGroups(on: [hostA.id], fromOffsets: IndexSet(integer: 1), toOffset: 0)
        #expect(store.groups(for: [hostA.id]).map(\.name) == ["Infra", "Services"])
        #expect(store.groups(for: [hostB.id]).map(\.name) == ["Personal"])

        // Collapse state and groups round-trip through UserDefaults.
        store.toggleCollapsed(infra.id)
        #expect(store.isCollapsed(infra.id))

        let reloaded = ConsoleWorkspaceGroupStore(defaults: defaults)
        #expect(reloaded.groups(for: [hostA.id]).map(\.name) == ["Infra", "Services"])
        #expect(reloaded.isCollapsed(infra.id))
        #expect(reloaded.group(containing: [wsA1], on: [hostA.id])?.id == infra.id)

        // Deleting a group clears both the group and its collapsed state.
        reloaded.deleteGroup(infra.id)
        #expect(reloaded.group(with: infra.id) == nil)
        #expect(!reloaded.isCollapsed(infra.id))
        #expect(reloaded.group(containing: [wsA1], on: [hostA.id]) == nil)
    }

    // MARK: - By Host & Workspace projection

    @Test func presentationModeByHostAndWorkspacePersistsAndUsesHostSectionsAndCards() {
        let defaults = InMemoryUserDefaults()
        let store = ConsoleListPresentationStore(defaults: defaults)
        store.select(.byHostAndWorkspace)

        #expect(store.mode == .byHostAndWorkspace)
        #expect(store.mode.usesHostSections)
        #expect(store.mode.usesWorkspaceCards)
        #expect(ConsoleListPresentationStore(defaults: defaults).mode == .byHostAndWorkspace)

        #expect(
            ConsoleAgentsSurface(
                hostCount: 2,
                filteredHostName: nil,
                filteredAgentCount: 0,
                visibleIssueCount: 0,
                presentationMode: .byHostAndWorkspace,
                projectedSectionCount: 1) == .rows)
        #expect(
            ConsoleAgentsSurface(
                hostCount: 2,
                filteredHostName: nil,
                filteredAgentCount: 0,
                visibleIssueCount: 0,
                presentationMode: .byHostAndWorkspace,
                projectedSectionCount: 0,
                searchQuery: "missing") == .noSearchResults)
    }

    @Test func hostWorkspaceSectionsGroupCardsByHostAndCustomGroups() throws {
        let defaults = InMemoryUserDefaults()
        let store = ConsoleListPresentationStore(defaults: defaults)
        let hostA = Host.fixture(name: "studio", address: "studio.example")
        let hostB = Host.fixture(name: "laptop", address: "laptop.example")

        let a1 = makeAgent(host: hostA, workspaceID: "ws-api", paneID: "p1", title: "API", status: .working, workspaceLabel: "api")
        let a2 = makeAgent(host: hostA, workspaceID: "ws-web", paneID: "p2", title: "Web", status: .blocked, workspaceLabel: "web")
        let a3 = makeAgent(host: hostA, workspaceID: "ws-misc", paneID: "p3", title: "Misc", status: .idle, workspaceLabel: "misc")
        let b1 = makeAgent(host: hostB, workspaceID: "ws-app", paneID: "p4", title: "App", status: .done, workspaceLabel: "app")

        let product = try #require(store.workspaceGroups.createGroup(
            name: "Product",
            hostIDs: [hostA.id],
            workspaceIDs: [
                ConsoleWorkspaceSection.ID(hostID: hostA.id, workspaceID: "ws-api"),
                ConsoleWorkspaceSection.ID(hostID: hostA.id, workspaceID: "ws-web"),
            ]))
        _ = store.workspaceGroups.createGroup(
            name: "Empty Group",
            hostIDs: [hostA.id],
            workspaceIDs: [ConsoleWorkspaceSection.ID(hostID: hostA.id, workspaceID: "ws-offline")])

        let sections = store.hostWorkspaceSections(
            hosts: [hostA, hostB],
            agents: [a1, a2, a3, b1],
            hostStatuses: [hostA.id: .connected, hostB.id: .connected])

        #expect(sections.map(\.hostID) == [hostA.id, hostB.id])

        let studio = try #require(sections.first)
        // Empty groups are omitted from the live list; Product holds api + web; misc stays ungrouped.
        #expect(studio.workspaceGroups.map(\.name) == ["Product"])
        #expect(studio.workspaceGroups.first?.cards.map(\.id.workspaceID) == ["ws-api", "ws-web"])
        #expect(studio.ungroupedCards.map(\.id.workspaceID) == ["ws-misc"])

        let laptop = try #require(sections.last)
        #expect(laptop.workspaceGroups.isEmpty)
        #expect(laptop.ungroupedCards.map(\.id.workspaceID) == ["ws-app"])

        // Collapsing a custom group hides only its agents while keeping ungrouped cards visible.
        store.workspaceGroups.toggleCollapsed(product.id)
        let collapsedGroupSections = store.hostWorkspaceSections(
            hosts: [hostA, hostB],
            agents: [a1, a2, a3, b1],
            hostStatuses: [hostA.id: .connected, hostB.id: .connected])
        let collapsedStudio = try #require(collapsedGroupSections.first)
        #expect(collapsedStudio.workspaceGroups.first?.isCollapsed == true)
        #expect(collapsedStudio.visibleAgentIDs == [a3.id])

        // Searching auto-expands collapsed Hosts and custom groups and drops non-matching Hosts.
        store.toggleCollapsed([hostA.id])
        let searched = store.hostWorkspaceSections(
            hosts: [hostA, hostB],
            agents: [a1, a2, a3, b1],
            hostStatuses: [hostA.id: .connected, hostB.id: .connected],
            searchQuery: "API")
        #expect(searched.map(\.hostID) == [hostA.id])
        #expect(searched.first?.isCollapsed == false)
        #expect(searched.first?.workspaceGroups.first?.isCollapsed == false)
        #expect(searched.first?.workspaceGroups.first?.cards.map(\.id.workspaceID) == ["ws-api"])
        #expect(searched.first?.ungroupedCards.isEmpty == true)
    }

    @Test func repositoryGroupMembershipSurvivesClosingMainCheckout() throws {
        let defaults = InMemoryUserDefaults()
        let store = ConsoleListPresentationStore(defaults: defaults)
        let host = Host.fixture(name: "studio", address: "studio.example")

        let mainCheckout = RepositoryCheckout(
            repoKey: "repo-heeler",
            repoName: "Heeler",
            repoRoot: "/work/Heeler",
            checkoutPath: "/work/Heeler",
            isLinkedWorktree: false)
        let worktreeCheckout = RepositoryCheckout(
            repoKey: "repo-heeler",
            repoName: "Heeler",
            repoRoot: "/work/Heeler",
            checkoutPath: "/work/Heeler/.worktrees/feat",
            isLinkedWorktree: true)

        let mainAgent = makeAgent(
            host: host, workspaceID: "ws-main", paneID: "p1", title: "Main",
            workspaceLabel: "Heeler", checkout: mainCheckout)
        let wtAgent = makeAgent(
            host: host, workspaceID: "ws-wt", paneID: "p2", title: "Feat",
            workspaceLabel: "feat", checkout: worktreeCheckout)

        let initial = store.hostWorkspaceSections(
            hosts: [host], agents: [mainAgent, wtAgent], hostStatuses: [host.id: .connected])
        let repoCard = try #require(initial.first?.ungroupedCards.first)
        #expect(repoCard.isRepository)

        let group = try #require(store.workspaceGroups.createGroup(
            name: "Apps",
            hostIDs: [host.id],
            workspaceIDs: repoCard.groupMemberIDs))

        // Close the main checkout and open a brand-new linked worktree for the same repo.
        let newWorktreeCheckout = RepositoryCheckout(
            repoKey: "repo-heeler",
            repoName: "Heeler",
            repoRoot: "/work/Heeler",
            checkoutPath: "/work/Heeler/.worktrees/fix",
            isLinkedWorktree: true)
        let newWtAgent = makeAgent(
            host: host, workspaceID: "ws-wt-new", paneID: "p3", title: "Fix",
            workspaceLabel: "fix", checkout: newWorktreeCheckout)

        let afterMainClosed = store.hostWorkspaceSections(
            hosts: [host], agents: [newWtAgent], hostStatuses: [host.id: .connected])
        let studio = try #require(afterMainClosed.first)
        #expect(studio.workspaceGroups.map(\.id) == [group.id])
        #expect(studio.workspaceGroups.first?.cards.count == 1)
        #expect(studio.ungroupedCards.isEmpty)
    }

    @Test func multiServerHostSharesCustomWorkspaceGroupsAcrossServers() throws {
        let defaults = InMemoryUserDefaults()
        let store = ConsoleListPresentationStore(defaults: defaults)
        var herdr = Host.fixture(name: "studio", address: "studio.example")
        herdr.serverKind = .herdrCore
        var tmux = Host.fixture(name: "studio", address: "studio.example")
        tmux.serverKind = .tmux

        let herdrAgent = makeAgent(host: herdr, workspaceID: "ws-h", paneID: "p1", workspaceLabel: "herdr-ws")
        let tmuxAgent = makeAgent(host: tmux, workspaceID: "ws-t", paneID: "p2", workspaceLabel: "tmux-ws")

        let group = try #require(store.workspaceGroups.createGroup(
            name: "Core",
            hostIDs: [herdr.id, tmux.id],
            workspaceIDs: [
                ConsoleWorkspaceSection.ID(hostID: herdr.id, workspaceID: "ws-h"),
                ConsoleWorkspaceSection.ID(hostID: tmux.id, workspaceID: "ws-t"),
            ]))

        let sections = store.hostWorkspaceSections(
            hosts: [herdr, tmux],
            agents: [herdrAgent, tmuxAgent],
            hostStatuses: [herdr.id: .connected, tmux.id: .connected])

        #expect(sections.count == 1)
        let studio = try #require(sections.first)
        #expect(studio.workspaceGroups.map(\.id) == [group.id])
        #expect(studio.workspaceGroups.first?.cards.count == 2)
        #expect(studio.ungroupedCards.isEmpty)
    }

    // MARK: - Terminals By Host custom workspace groups

    @Test func terminalHostGroupsPartitionWorkspacesUsingSharedCustomGroups() throws {
        let defaults = InMemoryUserDefaults()
        let groupStore = ConsoleWorkspaceGroupStore(defaults: defaults)
        let host = Host.fixture(name: "studio", address: "studio.example")

        let repoCheckout = RepositoryCheckout(
            repoKey: "repo-backend",
            repoName: "Backend",
            repoRoot: "/work/backend",
            checkoutPath: "/work/backend/.worktrees/hotfix",
            isLinkedWorktree: true)
        let workspaces: [Host.ID: [ConsoleWorkspace]] = [
            host.id: [
                ConsoleWorkspace(id: "ws-1", label: "hotfix", order: 0, checkout: repoCheckout),
                ConsoleWorkspace(id: "ws-2", label: "scratch", order: 1),
            ],
        ]
        let terminals = [
            makeTerminal(host: host, workspaceID: "ws-1", paneID: "p1", workspaceLabel: "hotfix", command: "cargo"),
            makeTerminal(host: host, workspaceID: "ws-2", paneID: "p2", workspaceLabel: "scratch"),
        ]

        // Assign via repository stand-in key (as Agents does for a repo card).
        let group = try #require(groupStore.createGroup(
            name: "Backend",
            hostIDs: [host.id],
            workspaceIDs: [
                ConsoleWorkspaceSection.ID(
                    hostID: host.id,
                    workspaceID: ConsoleListPresentationStore.repositoryWorkspaceID("repo-backend")),
            ]))
        groupStore.toggleCollapsed(group.id)

        let projection = TerminalListProjection(
            hosts: [host],
            terminals: terminals,
            workspacesByHost: workspaces,
            agents: [],
            hostStatuses: [host.id: .connected],
            hostStandingFailures: [:],
            hostsAwaitingSnapshot: [],
            hostSyncErrors: [:],
            workspaceGroups: groupStore.groups,
            collapsedWorkspaceGroups: groupStore.collapsedGroupIDs)

        let hostGroups = projection.hostGroups()
        let studio = try #require(hostGroups.first)
        #expect(studio.workspaceGroups.map(\.name) == ["Backend"])
        #expect(studio.workspaceGroups.first?.isCollapsed == true)
        #expect(studio.workspaceGroups.first?.workspaces.map(\.workspaceID) == ["ws-1"])
        #expect(studio.workspaceGroups.first?.runningCount == 1)
        #expect(studio.ungroupedWorkspaces.map(\.workspaceID) == ["ws-2"])

        // Searching expands collapsed custom terminal groups and hides non-matching ones.
        let searched = projection.hostGroups(searchQuery: "cargo")
        let searchedStudio = try #require(searched.first)
        #expect(searchedStudio.workspaceGroups.first?.isCollapsed == false)
        #expect(searchedStudio.workspaceGroups.first?.workspaces.map(\.workspaceID) == ["ws-1"])
        #expect(searchedStudio.ungroupedWorkspaces.isEmpty)
    }

    // MARK: - Linked-worktree preselection & cross-tab consistency regressions

    @Test func resolvingAvailableChoicesDeduplicatesTerminalsWorktreeAndClosedMainAgentCard() throws {
        let host = Host.fixture(name: "studio", address: "studio.example")
        let mainCheckout = RepositoryCheckout(
            repoKey: "repo-heeler",
            repoName: "Heeler",
            repoRoot: "/work/Heeler",
            checkoutPath: "/work/Heeler",
            isLinkedWorktree: false)
        let worktreeCheckout = RepositoryCheckout(
            repoKey: "repo-heeler",
            repoName: "Heeler",
            repoRoot: "/work/Heeler",
            checkoutPath: "/work/Heeler/.worktrees/feat",
            isLinkedWorktree: true)

        // Case 1: Both ws-main and ws-wt1 are open; New Group is opened from ws-wt1 in Terminals.
        let openWorkspaces: [Host.ID: [ConsoleWorkspace]] = [
            host.id: [
                ConsoleWorkspace(id: "ws-main", label: "Heeler", order: 0, checkout: mainCheckout),
                ConsoleWorkspace(id: "ws-wt1", label: "feat", order: 1, checkout: worktreeCheckout),
                ConsoleWorkspace(id: "ws-scratch", label: "scratch", order: 2),
            ],
        ]
        let liveChoices = ConsoleWorkspaceGroupChoice.choices(
            for: [host.id],
            workspacesByHost: openWorkspaces,
            agents: [],
            savedStructures: [:],
            terminals: [])
        #expect(liveChoices.map(\.id.workspaceID) == ["ws-main", "ws-scratch"])

        let wsWt1ID = ConsoleWorkspaceSection.ID(hostID: host.id, workspaceID: "ws-wt1")
        let repoStandInID = ConsoleWorkspaceSection.ID(
            hostID: host.id,
            workspaceID: ConsoleListPresentationStore.repositoryWorkspaceID("repo-heeler"))
        let preselectedFromTerminal = ConsoleWorkspaceGroupChoice(
            id: wsWt1ID,
            title: "feat",
            subtitle: worktreeCheckout.checkoutPath,
            memberIDs: [wsWt1ID, repoStandInID])

        let resolvedFromTerminal = ConsoleWorkspaceGroupChoice.resolvingAvailableChoices(
            liveChoices,
            preselected: preselectedFromTerminal)
        #expect(resolvedFromTerminal.choices.count == 2)
        #expect(resolvedFromTerminal.choices.map(\.id.workspaceID) == ["ws-main", "ws-scratch"])
        #expect(resolvedFromTerminal.preselectedID == ConsoleWorkspaceSection.ID(hostID: host.id, workspaceID: "ws-main"))
        let collapsedRepo = try #require(resolvedFromTerminal.choices.first)
        #expect(collapsedRepo.memberIDs.contains(ConsoleWorkspaceSection.ID(hostID: host.id, workspaceID: "ws-main")))
        #expect(collapsedRepo.memberIDs.contains(wsWt1ID))
        #expect(collapsedRepo.memberIDs.contains(repoStandInID))

        // Case 2: Main checkout is closed; only ws-wt1 has an Agent (card.primary.id is repository:<repoKey>).
        let store = ConsoleListPresentationStore(defaults: InMemoryUserDefaults())
        let wtAgent = makeAgent(
            host: host, workspaceID: "ws-wt1", paneID: "p1", title: "Feat",
            workspaceLabel: "feat", checkout: worktreeCheckout)
        let closedMainSections = store.hostWorkspaceSections(
            hosts: [host], agents: [wtAgent], hostStatuses: [host.id: .connected])
        let closedMainCard = try #require(closedMainSections.first?.ungroupedCards.first)
        #expect(closedMainCard.primary.id == repoStandInID)

        let closedMainChoices = ConsoleWorkspaceGroupChoice.choices(
            for: [host.id],
            workspacesByHost: [:],
            agents: [wtAgent],
            savedStructures: [:],
            terminals: [])
        #expect(closedMainChoices.map(\.id) == [wsWt1ID])

        let preselectedFromAgent = ConsoleWorkspaceGroupChoice(
            id: closedMainCard.groupMemberIDs.first ?? repoStandInID,
            title: "Heeler",
            subtitle: worktreeCheckout.repoRoot,
            memberIDs: closedMainCard.groupMemberIDs)
        let resolvedFromAgent = ConsoleWorkspaceGroupChoice.resolvingAvailableChoices(
            closedMainChoices,
            preselected: preselectedFromAgent)
        #expect(resolvedFromAgent.choices.count == 1)
        #expect(resolvedFromAgent.preselectedID == wsWt1ID)
    }

    @Test func movingAndRemovingWorktreeInTerminalsUpdatesWholeRepositoryAcrossTabs() throws {
        let defaults = InMemoryUserDefaults()
        let store = ConsoleListPresentationStore(defaults: defaults)
        let host = Host.fixture(name: "studio", address: "studio.example")

        let mainCheckout = RepositoryCheckout(
            repoKey: "repo-heeler",
            repoName: "Heeler",
            repoRoot: "/work/Heeler",
            checkoutPath: "/work/Heeler",
            isLinkedWorktree: false)
        let wtCheckout = RepositoryCheckout(
            repoKey: "repo-heeler",
            repoName: "Heeler",
            repoRoot: "/work/Heeler",
            checkoutPath: "/work/Heeler/.worktrees/feat",
            isLinkedWorktree: true)
        let otherCheckout = RepositoryCheckout(
            repoKey: "repo-other",
            repoName: "Other",
            repoRoot: "/work/Other",
            checkoutPath: "/work/Other",
            isLinkedWorktree: false)

        let mainAgent = makeAgent(
            host: host, workspaceID: "ws-main", paneID: "a1", workspaceLabel: "Heeler", checkout: mainCheckout)
        let wtAgent = makeAgent(
            host: host, workspaceID: "ws-wt1", paneID: "a2", workspaceLabel: "feat", checkout: wtCheckout)
        let otherAgent = makeAgent(
            host: host, workspaceID: "ws-other", paneID: "a3", workspaceLabel: "Other", checkout: otherCheckout)

        let openWorkspaces: [Host.ID: [ConsoleWorkspace]] = [
            host.id: [
                ConsoleWorkspace(id: "ws-main", label: "Heeler", order: 0, checkout: mainCheckout),
                ConsoleWorkspace(id: "ws-wt1", label: "feat", order: 1, checkout: wtCheckout),
                ConsoleWorkspace(id: "ws-other", label: "Other", order: 2, checkout: otherCheckout),
            ],
        ]
        let terminals = [
            makeTerminal(host: host, workspaceID: "ws-main", paneID: "t1", workspaceLabel: "Heeler"),
            makeTerminal(host: host, workspaceID: "ws-wt1", paneID: "t2", workspaceLabel: "feat"),
            makeTerminal(host: host, workspaceID: "ws-other", paneID: "t3", workspaceLabel: "Other"),
        ]

        // Assign both Heeler (repo card) and Other to Group A using per-item memberGroups.
        let initialCards = store.hostWorkspaceSections(
            hosts: [host],
            agents: [mainAgent, wtAgent, otherAgent],
            hostStatuses: [host.id: .connected]
        ).first?.ungroupedCards ?? []
        let heelerCard = try #require(initialCards.first { $0.primary.checkout?.repoKey == "repo-heeler" })
        let otherCard = try #require(initialCards.first { $0.primary.checkout?.repoKey == "repo-other" })

        let groupA = try #require(store.workspaceGroups.createGroup(
            name: "Group A",
            hostIDs: [host.id],
            memberGroups: [heelerCard.groupMemberIDs, otherCard.groupMemberIDs]))
        let groupB = try #require(store.workspaceGroups.createGroup(
            name: "Group B",
            hostIDs: [host.id]))

        func terminalHostGroup() throws -> TerminalHostGroup {
            let projection = TerminalListProjection(
                hosts: [host],
                terminals: terminals,
                workspacesByHost: openWorkspaces,
                agents: [],
                hostStatuses: [host.id: .connected],
                hostStandingFailures: [:],
                hostsAwaitingSnapshot: [],
                hostSyncErrors: [:],
                workspaceGroups: store.workspaceGroups.groups,
                collapsedWorkspaceGroups: store.workspaceGroups.collapsedGroupIDs)
            return try #require(projection.hostGroups().first)
        }

        // Reassign ws-wt1 in Terminals from Group A to Group B.
        let beforeMove = try terminalHostGroup()
        let terminalWT = try #require(beforeMove.workspaces.first { $0.workspaceID == "ws-wt1" })
        #expect(terminalWT.groupMemberIDs.contains(ConsoleWorkspaceSection.ID(hostID: host.id, workspaceID: "ws-main")))
        store.workspaceGroups.assign(terminalWT.groupMemberIDs, to: groupB.id, hostIDs: [host.id])

        // Terminals: both ws-main and ws-wt1 move to Group B; Group A keeps only ws-other.
        let afterMoveTerminals = try terminalHostGroup()
        #expect(
            afterMoveTerminals.workspaceGroups.first { $0.id == groupA.id }?.workspaces.map(\.workspaceID)
                == ["ws-other"])
        #expect(
            afterMoveTerminals.workspaceGroups.first { $0.id == groupB.id }?.workspaces.map(\.workspaceID)
                == ["ws-main", "ws-wt1"])

        // Agents: repo card is in Group B both with ws-main open and after ws-main closes.
        let afterMoveAgents = try #require(store.hostWorkspaceSections(
            hosts: [host],
            agents: [mainAgent, wtAgent, otherAgent],
            hostStatuses: [host.id: .connected]).first)
        #expect(afterMoveAgents.workspaceGroups.first { $0.id == groupA.id }?.cards.map(\.id.workspaceID) == ["ws-other"])
        #expect(afterMoveAgents.workspaceGroups.first { $0.id == groupB.id }?.cards.map(\.id.workspaceID) == ["ws-main"])

        // EditWorkspaceGroupView choice lookup agrees the repo is in Group B, not Group A.
        let choices = ConsoleWorkspaceGroupChoice.choices(
            for: [host.id],
            workspacesByHost: openWorkspaces,
            agents: [mainAgent, wtAgent, otherAgent],
            savedStructures: [:],
            terminals: terminals)
        let heelerChoice = try #require(choices.first { $0.id.workspaceID == "ws-main" })
        #expect(store.workspaceGroups.group(containing: heelerChoice.memberIDs, on: [host.id])?.id == groupB.id)

        // Remove ws-wt1 from Group B in Terminals: both ws-main and ws-wt1 become ungrouped everywhere.
        store.workspaceGroups.remove(terminalWT.groupMemberIDs, fromGroupsOn: [host.id])
        let afterRemoveTerminals = try terminalHostGroup()
        #expect(afterRemoveTerminals.workspaceGroups.map(\.id) == [groupA.id])
        #expect(afterRemoveTerminals.ungroupedWorkspaces.map(\.workspaceID) == ["ws-main", "ws-wt1"])
        #expect(store.workspaceGroups.group(containing: heelerChoice.memberIDs, on: [host.id]) == nil)

        let afterRemoveAgents = try #require(store.hostWorkspaceSections(
            hosts: [host],
            agents: [mainAgent, wtAgent, otherAgent],
            hostStatuses: [host.id: .connected]).first)
        #expect(afterRemoveAgents.workspaceGroups.map(\.id) == [groupA.id])
        #expect(afterRemoveAgents.ungroupedCards.map(\.id.workspaceID) == ["ws-main"])
    }

    @Test func partialWorktreeMutationExpandsStoredRepositoryMembersAndPersistsAcrossReload() throws {
        let defaults = InMemoryUserDefaults()
        let host = Host.fixture(name: "studio", address: "studio.example")
        let wsMain = ConsoleWorkspaceSection.ID(hostID: host.id, workspaceID: "ws-main")
        let wsWt1 = ConsoleWorkspaceSection.ID(hostID: host.id, workspaceID: "ws-wt1")
        let repoID = ConsoleWorkspaceSection.ID(
            hostID: host.id,
            workspaceID: ConsoleListPresentationStore.repositoryWorkspaceID("repo-heeler"))

        let store = ConsoleWorkspaceGroupStore(defaults: defaults)
        let groupA = try #require(store.createGroup(
            name: "Group A",
            hostIDs: [host.id],
            workspaceIDs: [repoID, wsMain, wsWt1]))
        let groupB = try #require(store.createGroup(
            name: "Group B",
            hostIDs: [host.id]))

        // Reload from UserDefaults to confirm repoMembers persists.
        let reloaded = ConsoleWorkspaceGroupStore(defaults: defaults)

        // Caller passes only [wsWt1, repoID] (e.g. wsMain was closed/offline).
        reloaded.assign([wsWt1, repoID], to: groupB.id, hostIDs: [host.id])
        #expect(reloaded.group(with: groupA.id)?.workspaceIDs.isEmpty == true)
        #expect(reloaded.group(with: groupB.id)?.workspaceIDs == Set([repoID, wsMain, wsWt1]))
        #expect(reloaded.group(containing: [wsMain], on: [host.id])?.id == groupB.id)

        // Removing only [wsWt1, repoID] also cleans wsMain from Group B.
        reloaded.remove([wsWt1, repoID], fromGroupsOn: [host.id])
        #expect(reloaded.group(with: groupB.id)?.workspaceIDs.isEmpty == true)
        #expect(reloaded.group(containing: [wsMain], on: [host.id]) == nil)

        // Legacy JSON without repoMembers decodes cleanly with empty repoMembers.
        let legacyJSON = """
        [{"id":"\(groupA.id.uuidString)","name":"Legacy","hostIDs":["\(host.id.uuidString)"],"workspaceIDs":[{"hostID":"\(host.id.uuidString)","workspaceID":"ws-main"}]}]
        """
        let decoded = try JSONDecoder().decode([ConsoleWorkspaceGroup].self, from: Data(legacyJSON.utf8))
        #expect(decoded.count == 1)
        #expect(decoded.first?.repoMembers.isEmpty == true)
    }

    @Test func choiceTitlesMatchWorkspaceLabelForSingleCheckoutAndRepoNameForWorktrees() throws {
        let host = Host.fixture(name: "studio", address: "studio.example")
        let docsCheckout = RepositoryCheckout(
            repoKey: "repo-docs", repoName: "docs-site", repoRoot: "/workspace/product-docs",
            checkoutPath: "/workspace/product-docs", isLinkedWorktree: false)
        let heelerWorktree = RepositoryCheckout(
            repoKey: "repo-heeler", repoName: "heeler", repoRoot: "/source/heeler",
            checkoutPath: "/workspace/heeler", isLinkedWorktree: true)

        let docsWS = ConsoleWorkspace(
            id: "docs", label: "Product Docs", order: 0,
            checkout: docsCheckout, launchDirectory: "/workspace/product-docs")
        let mobileWS = ConsoleWorkspace(
            id: "mobile", label: "iOS App", order: 1,
            checkout: heelerWorktree, launchDirectory: "/workspace/heeler")

        let choices = ConsoleWorkspaceGroupChoice.choices(
            for: [host.id],
            workspacesByHost: [host.id: [docsWS, mobileWS]],
            agents: [],
            savedStructures: [:],
            terminals: [])

        #expect(choices.map(\.title) == ["Product Docs", "heeler"])
    }
}
