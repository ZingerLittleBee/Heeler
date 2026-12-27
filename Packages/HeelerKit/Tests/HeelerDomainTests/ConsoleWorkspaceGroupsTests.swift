import Foundation
import Testing

import HeelerExtensionCore
import HeelerCore
import HeelerDomain
import HeelerCoreTestSupport
import HeelerDomainTestSupport

@MainActor
@Suite("Per-host workspace groups")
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

        store.assign([wsA1], to: infra.id, hostIDs: [hostA.id])
        #expect(store.group(containing: [wsA1], on: [hostA.id])?.id == infra.id)
        #expect(store.group(with: backend.id)?.workspaceIDs.contains(wsA1) == false)
        #expect(store.group(containing: [wsB1], on: [hostB.id])?.id == laptopGroup.id)

        #expect(!store.renameGroup(backend.id, to: " \n "))
        #expect(store.renameGroup(backend.id, to: "  Services "))
        #expect(store.group(with: backend.id)?.name == "Services")

        store.moveGroups(on: [hostA.id], fromOffsets: IndexSet(integer: 1), toOffset: 0)
        #expect(store.groups(for: [hostA.id]).map(\.name) == ["Infra", "Services"])
        #expect(store.groups(for: [hostB.id]).map(\.name) == ["Personal"])

        let membershipBeforeCollapse = store.membershipRevision
        let revisionBeforeCollapse = store.revision
        store.toggleCollapsed(infra.id)
        #expect(store.isCollapsed(infra.id))
        #expect(store.membershipRevision == membershipBeforeCollapse)
        #expect(store.revision > revisionBeforeCollapse)

        let reloaded = ConsoleWorkspaceGroupStore(defaults: defaults)
        #expect(reloaded.groups(for: [hostA.id]).map(\.name) == ["Infra", "Services"])
        #expect(reloaded.isCollapsed(infra.id))
        #expect(reloaded.group(containing: [wsA1], on: [hostA.id])?.id == infra.id)

        reloaded.deleteGroup(infra.id)
        #expect(reloaded.group(with: infra.id) == nil)
        #expect(!reloaded.isCollapsed(infra.id))
        #expect(reloaded.group(containing: [wsA1], on: [hostA.id]) == nil)
    }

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

        let group = try #require(groupStore.createGroup(
            name: "Backend",
            hostIDs: [host.id],
            workspaceIDs: [
                ConsoleWorkspaceSection.ID(
                    hostID: host.id,
                    workspaceID: PinnedWorkspacesStore.repositoryKey("repo-backend")),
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

        let searched = projection.hostGroups(searchQuery: "cargo")
        let searchedStudio = try #require(searched.first)
        #expect(searchedStudio.workspaceGroups.first?.isCollapsed == false)
        #expect(searchedStudio.workspaceGroups.first?.workspaces.map(\.workspaceID) == ["ws-1"])
        #expect(searchedStudio.ungroupedWorkspaces.isEmpty)

        let agentCheckoutProjection = TerminalListProjection(
            hosts: [host],
            terminals: [makeTerminal(host: host, workspaceID: "ws-agent-wt", paneID: "p3", workspaceLabel: "wt")],
            workspacesByHost: [host.id: [ConsoleWorkspace(id: "ws-agent-wt", label: "wt", order: 0)]],
            agents: [makeAgent(host: host, workspaceID: "ws-agent-wt", paneID: "p4", checkout: repoCheckout)],
            hostStatuses: [host.id: .connected],
            hostStandingFailures: [:],
            hostsAwaitingSnapshot: [],
            hostSyncErrors: [:],
            workspaceGroups: groupStore.groups,
            collapsedWorkspaceGroups: [])
        let agentGroupedStudio = try #require(agentCheckoutProjection.hostGroups().first)
        #expect(agentGroupedStudio.workspaceGroups.first?.workspaces.map(\.workspaceID) == ["ws-agent-wt"])
        #expect(agentGroupedStudio.ungroupedWorkspaces.isEmpty)
    }

    @Test func partialWorktreeMutationExpandsStoredRepositoryMembersAndPersistsAcrossReload() throws {
        let defaults = InMemoryUserDefaults()
        let host = Host.fixture(name: "studio", address: "studio.example")
        let wsMain = ConsoleWorkspaceSection.ID(hostID: host.id, workspaceID: "ws-main")
        let wsWt1 = ConsoleWorkspaceSection.ID(hostID: host.id, workspaceID: "ws-wt1")
        let repoID = ConsoleWorkspaceSection.ID(
            hostID: host.id,
            workspaceID: PinnedWorkspacesStore.repositoryKey("repo-heeler"))

        let store = ConsoleWorkspaceGroupStore(defaults: defaults)
        let groupA = try #require(store.createGroup(
            name: "Group A",
            hostIDs: [host.id],
            workspaceIDs: [repoID, wsMain, wsWt1]))
        let groupB = try #require(store.createGroup(
            name: "Group B",
            hostIDs: [host.id]))

        let reloaded = ConsoleWorkspaceGroupStore(defaults: defaults)

        reloaded.assign([wsWt1, repoID], to: groupB.id, hostIDs: [host.id])
        #expect(reloaded.group(with: groupA.id)?.workspaceIDs.isEmpty == true)
        #expect(reloaded.group(with: groupB.id)?.workspaceIDs == Set([repoID, wsMain, wsWt1]))
        #expect(reloaded.group(containing: [wsMain], on: [host.id])?.id == groupB.id)

        reloaded.remove([wsWt1, repoID], fromGroupsOn: [host.id])
        #expect(reloaded.group(with: groupB.id)?.workspaceIDs.isEmpty == true)
        #expect(reloaded.group(containing: [wsMain], on: [host.id]) == nil)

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
