import Foundation
import Testing

import HeelerExtensionCore
import HeelerCore
import HeelerChatCore
import HeelerDomain
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport
import HeelerDomainTestSupport

@MainActor
@Suite("Workspace browser")
struct ConsoleWorkspaceBrowserTests {
    private static let main = RepositoryCheckout(
        repoKey: "/src/app/.git", repoName: "app", repoRoot: "/src/app",
        checkoutPath: "/src/app", isLinkedWorktree: false)
    private static let worktree = RepositoryCheckout(
        repoKey: main.repoKey, repoName: main.repoName, repoRoot: main.repoRoot,
        checkoutPath: "/wt/edit", isLinkedWorktree: true)

    private func browser(
        hosts: [Host], agents: [ConsoleAgent] = [], terminals: [ConsoleTerminal] = [],
        workspaces: [Host.ID: [ConsoleWorkspace]], groups: [ConsoleWorkspaceGroup] = [],
        collapsedGroupIDs: Set<ConsoleWorkspaceGroup.ID> = [],
        pinned: [Host.ID: [String: Int]] = [:]
    ) -> ConsoleWorkspaceBrowser {
        ConsoleWorkspaceBrowser(
            hosts: hosts, agents: agents, terminals: terminals, workspacesByHost: workspaces,
            links: Dictionary(uniqueKeysWithValues: hosts.map { ($0.id, .online) }),
            groups: groups, collapsedGroupIDs: collapsedGroupIDs, pinnedWorkspaceRanks: pinned)
    }

    private func agent(
        host: Host, workspaceID: String, paneID: String, status: AgentStatus
    ) -> ConsoleAgent {
        ConsoleAgent(
            hostID: host.id,
            hostName: host.displayName,
            agent: Agent(
                terminalID: "term-\(paneID)", kind: "codex", title: "Task \(paneID)", status: status,
                workspaceID: workspaceID, tabID: "\(workspaceID):t1", paneID: paneID,
                cwd: "/work/\(workspaceID)", revision: 1),
            workspaceLabel: workspaceID, repositoryCheckout: nil)
    }

    private func terminal(
        host: Host, workspaceID: String, paneID: String, agent: Bool = false
    ) -> ConsoleTerminal {
        ConsoleTerminal(
            hostID: host.id, hostName: host.displayName,
            pane: PaneInfo(
                agentStatus: .unknown, focused: false, paneID: paneID, revision: 1,
                tabID: "\(workspaceID):t1", terminalID: "term-\(paneID)", workspaceID: workspaceID),
            workspaceLabel: nil, tabLabel: nil, workspaceOrder: 0, tabPosition: 0,
            snapshotOrder: 0, snapshotAgentKind: agent ? "codex" : nil)
    }

    @Test func repositoryHoldsItsMainCheckoutAndWorktreesAndKeepsTheHostOrder() {
        let host = Host.fixture(name: "alpha", address: "alpha.example")
        let browser = browser(
            hosts: [host],
            agents: [
                agent(host: host, workspaceID: "edit", paneID: "edit-1", status: .blocked),
                agent(host: host, workspaceID: "notes", paneID: "notes-1", status: .working),
            ],
            workspaces: [
                host.id: [
                    .init(id: "notes", label: "Notes", order: 0),
                    .init(id: "edit", label: "Edit", order: 1, checkout: Self.worktree),
                    .init(id: "main", label: "App", order: 2, checkout: Self.main),
                    .init(id: "pinned", label: "Pinned", order: 3),
                ]
            ],
            pinned: [host.id: ["pinned": 0]])

        #expect(browser.entries.map(\.title) == ["Pinned", "Notes", "app"])
        let repository = browser.entries.last
        #expect(repository?.places.map(\.id.workspaceID) == ["main", "edit"])
        #expect(repository?.places.map(\.kind) == [.mainCheckout, .worktree])
        #expect(repository?.urgentStatus == .blocked)
        #expect(repository?.pinKeys == [PinnedWorkspacesStore.repositoryKey(Self.main.repoKey), "main", "edit"])
        #expect(browser.entry(.init(hostID: host.id, workspaceID: "edit"))?.id == repository?.id)
    }

    @Test func worktreeStillShowsItsMainCheckoutWhileThatIsClosed() {
        let host = Host.fixture(name: "alpha", address: "alpha.example")
        let browser = browser(
            hosts: [host],
            workspaces: [host.id: [.init(id: "edit", label: "Edit", order: 0, checkout: Self.worktree)]])

        let places = browser.entries.first?.places ?? []
        #expect(places.map(\.kind) == [.mainCheckout, .worktree])
        #expect(places.first?.isOpen == false)
        #expect(places.first?.directory == Self.main.repoRoot)
        #expect(browser.entries.first?.title == "app")
    }

    @Test func sameWorkspaceIDOnTwoHostsNeverMixes() {
        let alpha = Host.fixture(name: "alpha", address: "alpha.example")
        let beta = Host.fixture(name: "beta", address: "beta.example")
        let browser = browser(
            hosts: [alpha, beta],
            agents: [
                agent(host: alpha, workspaceID: "shared", paneID: "needle", status: .working),
                agent(host: beta, workspaceID: "shared", paneID: "needle", status: .done),
            ],
            terminals: [
                terminal(host: alpha, workspaceID: "shared", paneID: "needle", agent: true),
                terminal(host: alpha, workspaceID: "shared", paneID: "shell-alpha"),
                terminal(host: beta, workspaceID: "shared", paneID: "shell-beta"),
            ],
            workspaces: [
                alpha.id: [.init(id: "shared", label: "Client Work")],
                beta.id: [.init(id: "shared", label: "Server Work")],
            ])

        #expect(browser.machines.map(\.name) == ["alpha", "beta"])
        #expect(browser.entries.map(\.title) == ["Client Work", "Server Work"])
        #expect(browser.entries.map { $0.places.flatMap { $0.terminals.map(\.paneID) } }
            == [["shell-alpha"], ["shell-beta"]])
        #expect(browser.entries.map(\.urgentStatus) == [.working, .done])
        #expect(browser.search(" needle ").rows.count == 2)
        #expect(browser.search("server").workspaces.count == 1)
    }

    @Test func rowsNameTheServerOnlyWhenTheHostHasSeveral() {
        var core = Host(name: "Studio Mac", address: "studio.example", username: "dev", serverKind: .herdrCore)
        var tmux = Host(name: "Studio Mac", address: "studio.example", username: "dev", serverKind: .tmux)
        let workspace = ConsoleWorkspace(id: "app", label: "App")
        let single = browser(hosts: [core], workspaces: [core.id: [workspace]])
        #expect(single.entries.map(\.hostName) == ["Studio Mac"])

        let labels = HostMachine.serverLabels(for: [core, tmux])
        core.serverLabel = labels[core.id]
        tmux.serverLabel = labels[tmux.id]
        let several = browser(
            hosts: [core, tmux], workspaces: [core.id: [workspace], tmux.id: [workspace]])
        #expect(Set(several.entries.map(\.hostName)) == ["Studio Mac · Herdr Core", "Studio Mac · Tmux"])
    }

    @Test func iconUsesTheLeadingEmojiOrLetter() {
        let host = Host.fixture(name: "alpha", address: "alpha.example")
        let browser = browser(
            hosts: [host],
            workspaces: [
                host.id: [
                    .init(id: "one", label: "  éclair", order: 0),
                    .init(id: "two", label: "🧑🏽‍💻 Tools", order: 1),
                ]
            ])
        #expect(browser.entries.map(\.iconGlyph) == ["É", "🧑🏽‍💻"])
    }

    @Test func foldedGroupKeepsOnlyTheSelectedRepositoryInSight() {
        let host = Host.fixture(name: "alpha", address: "alpha.example")
        let one = ConsoleWorkspaceSection.ID(hostID: host.id, workspaceID: "one")
        let two = ConsoleWorkspaceSection.ID(hostID: host.id, workspaceID: "two")
        let store = ConsoleWorkspaceGroupStore(defaults: InMemoryUserDefaults())
        store.createGroup(name: "Client Work", hostIDs: [host.id], memberGroups: [[one], [two]])
        let group = store.groups[0]
        let browser = browser(
            hosts: [host],
            workspaces: [
                host.id: [
                    .init(id: "one", label: "One", order: 0),
                    .init(id: "two", label: "Two", order: 1),
                    .init(id: "three", label: "Three", order: 2),
                ]
            ],
            groups: store.groups, collapsedGroupIDs: [group.id])

        #expect(browser.shownEntries(selected: nil).map(\.title) == ["Three"])
        #expect(browser.shownEntries(selected: two).map(\.title) == ["Two", "Three"])
        #expect(browser.folder(of: one)?.name == "Client Work")
    }

    @Test func selectionAndFoldedPlacesAreRestored() {
        let defaults = InMemoryUserDefaults()
        let id = ConsoleWorkspaceSection.ID(hostID: UUID(), workspaceID: "app")
        let presentation = ConsoleListPresentationStore(defaults: defaults)
        #expect(presentation.selectedWorkspaceID == nil)
        presentation.selectWorkspace(id)
        presentation.setPlace(id, collapsed: true)

        let restored = ConsoleListPresentationStore(defaults: defaults)
        #expect(restored.selectedWorkspaceID == id)
        #expect(restored.isPlaceCollapsed(id))
        restored.selectWorkspace(nil)
        restored.setPlace(id, collapsed: false)
        #expect(ConsoleListPresentationStore(defaults: defaults).selectedWorkspaceID == nil)
        #expect(!ConsoleListPresentationStore(defaults: defaults).isPlaceCollapsed(id))
    }
}
