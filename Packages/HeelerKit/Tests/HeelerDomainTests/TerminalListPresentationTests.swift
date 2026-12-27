import Foundation
import Testing

import HeelerExtensionCore
import HeelerCore
import HeelerDomain
import HeelerCoreTestSupport
import HeelerDomainTestSupport

@MainActor
@Suite("Terminal list pinning")
struct TerminalListPresentationTests {
    private func makeShell(host: Host, workspaceID: String, paneID: String, order: Int) -> ConsoleTerminal {
        ConsoleTerminal(
            hostID: host.id,
            hostName: host.displayName,
            pane: PaneInfo(
                agentStatus: .unknown,
                focused: false,
                paneID: paneID,
                revision: 1,
                tabID: "\(workspaceID):t1",
                terminalID: "term-\(paneID)",
                workspaceID: workspaceID,
                cwd: "/work/\(workspaceID)"),
            workspaceLabel: workspaceID,
            tabLabel: "shell",
            workspaceOrder: order,
            tabPosition: 0,
            snapshotOrder: order,
            snapshotAgentKind: nil)
    }

    private func makeProjection(
        hosts: [Host],
        terminals: [ConsoleTerminal],
        workspacesByHost: [Host.ID: [ConsoleWorkspace]],
        workspacePins: PinnedWorkspacesStore,
        terminalPins: PinnedAgentsStore? = nil
    ) -> TerminalListProjection {
        TerminalListProjection(
            hosts: hosts,
            terminals: terminals,
            workspacesByHost: workspacesByHost,
            agents: [],
            hostStatuses: Dictionary(uniqueKeysWithValues: hosts.map { ($0.id, .connected) }),
            hostStandingFailures: [:],
            hostsAwaitingSnapshot: [],
            hostSyncErrors: [:],
            pinnedWorkspaceRanks: workspacePins.ranksSnapshot(),
            pinnedPaneRanks: terminalPins?.ranksSnapshot() ?? [:])
    }

    @Test func pinnedShellLeadsItsCardAndLiftsTheCardBelowPinnedWorkspaces() {
        let host = Host.fixture(name: "alpha")
        let workspacePins = PinnedWorkspacesStore(defaults: InMemoryUserDefaults())
        workspacePins.togglePin(hostID: host.id, primaryKey: "c")
        let terminalPins = PinnedAgentsStore(defaults: InMemoryUserDefaults())
        terminalPins.togglePin(hostID: host.id, paneID: "b:p2")

        let projection = makeProjection(
            hosts: [host],
            terminals: [
                makeShell(host: host, workspaceID: "a", paneID: "a:p1", order: 0),
                makeShell(host: host, workspaceID: "b", paneID: "b:p1", order: 1),
                makeShell(host: host, workspaceID: "b", paneID: "b:p2", order: 2),
                makeShell(host: host, workspaceID: "c", paneID: "c:p1", order: 3),
            ],
            workspacesByHost: [
                host.id: [
                    ConsoleWorkspace(id: "a", label: "a", order: 0),
                    ConsoleWorkspace(id: "b", label: "b", order: 1),
                    ConsoleWorkspace(id: "c", label: "c", order: 2),
                ]
            ],
            workspacePins: workspacePins,
            terminalPins: terminalPins)

        for listed in [projection.workspaces(), projection.hostGroups().flatMap(\.workspaces)] {
            #expect(listed.map(\.workspaceID) == ["c", "b", "a"])
            #expect(listed[1].terminals.map(\.paneID) == ["b:p2", "b:p1"])
            #expect(listed[1].pinnedPaneIDs == ["b:p2"])
            #expect(!listed[1].isPinned)
        }
    }

    @Test func terminalPinSurvivesAReloadAndUnpinRestoresTabOrder() {
        let host = Host.fixture(name: "alpha")
        let defaults = InMemoryUserDefaults()
        PinnedAgentsStore(defaults: defaults).togglePin(hostID: host.id, paneID: "a:p2")
        let terminalPins = PinnedAgentsStore(defaults: defaults)
        let listed = {
            self.makeProjection(
                hosts: [host],
                terminals: [
                    self.makeShell(host: host, workspaceID: "a", paneID: "a:p1", order: 0),
                    self.makeShell(host: host, workspaceID: "a", paneID: "a:p2", order: 1),
                ],
                workspacesByHost: [host.id: [ConsoleWorkspace(id: "a", label: "a", order: 0)]],
                workspacePins: PinnedWorkspacesStore(defaults: InMemoryUserDefaults()),
                terminalPins: terminalPins
            ).workspaces().first?.terminals.map(\.paneID)
        }

        #expect(listed() == ["a:p2", "a:p1"])
        terminalPins.togglePin(hostID: host.id, paneID: "a:p2")
        #expect(listed() == ["a:p1", "a:p2"])
    }

    @Test func pinMenuLabelsNameWhatTheyPin() {
        #expect(PinMenuCopy.agent(isPinned: false) == "Pin Agent")
        #expect(PinMenuCopy.agent(isPinned: true) == "Unpin Agent")
        #expect(PinMenuCopy.terminal(isPinned: false) == "Pin Terminal")
        #expect(PinMenuCopy.terminal(isPinned: true) == "Unpin Terminal")
        #expect(PinMenuCopy.workspace(isPinned: false) == "Pin Workspace")
        #expect(PinMenuCopy.workspace(isPinned: true) == "Unpin Workspace")
    }

    @Test func byWorkspaceFloatsPinnedGloballyByPinRankAcrossHosts() {
        let hostA = Host.fixture(name: "alpha", address: "alpha.example")
        let hostB = Host.fixture(name: "beta", address: "beta.example")
        let workspacePins = PinnedWorkspacesStore(defaults: InMemoryUserDefaults())
        workspacePins.togglePin(hostID: hostA.id, primaryKey: "a2")
        workspacePins.togglePin(hostID: hostB.id, primaryKey: "b2")

        let projection = makeProjection(
            hosts: [hostA, hostB],
            terminals: [
                makeShell(host: hostA, workspaceID: "a1", paneID: "a1:p1", order: 0),
                makeShell(host: hostA, workspaceID: "a2", paneID: "a2:p1", order: 1),
                makeShell(host: hostB, workspaceID: "b1", paneID: "b1:p1", order: 0),
                makeShell(host: hostB, workspaceID: "b2", paneID: "b2:p1", order: 1),
            ],
            workspacesByHost: [
                hostA.id: [ConsoleWorkspace(id: "a1", label: "a1", order: 0), ConsoleWorkspace(id: "a2", label: "a2", order: 1)],
                hostB.id: [ConsoleWorkspace(id: "b1", label: "b1", order: 0), ConsoleWorkspace(id: "b2", label: "b2", order: 1)],
            ],
            workspacePins: workspacePins)

        let listed = projection.workspaces()
        #expect(listed.map(\.workspaceID) == ["b2", "a2", "a1", "b1"])
        #expect(listed[0].isPinned)
        #expect(listed[1].isPinned)
        #expect(!listed[2].isPinned)
        #expect(!listed[3].isPinned)
    }

    @Test func byHostFloatsPinnedPerHostByPinRank() {
        let hostA = Host.fixture(name: "alpha", address: "alpha.example")
        let hostB = Host.fixture(name: "beta", address: "beta.example")
        let workspacePins = PinnedWorkspacesStore(defaults: InMemoryUserDefaults())
        workspacePins.togglePin(hostID: hostA.id, primaryKey: "a2")
        workspacePins.togglePin(hostID: hostB.id, primaryKey: "b1")
        workspacePins.togglePin(hostID: hostB.id, primaryKey: "b2")

        let projection = makeProjection(
            hosts: [hostA, hostB],
            terminals: [
                makeShell(host: hostA, workspaceID: "a1", paneID: "a1:p1", order: 0),
                makeShell(host: hostA, workspaceID: "a2", paneID: "a2:p1", order: 1),
                makeShell(host: hostB, workspaceID: "b0", paneID: "b0:p1", order: 0),
                makeShell(host: hostB, workspaceID: "b1", paneID: "b1:p1", order: 1),
                makeShell(host: hostB, workspaceID: "b2", paneID: "b2:p1", order: 2),
            ],
            workspacesByHost: [
                hostA.id: [ConsoleWorkspace(id: "a1", label: "a1", order: 0), ConsoleWorkspace(id: "a2", label: "a2", order: 1)],
                hostB.id: [
                    ConsoleWorkspace(id: "b0", label: "b0", order: 0),
                    ConsoleWorkspace(id: "b1", label: "b1", order: 1),
                    ConsoleWorkspace(id: "b2", label: "b2", order: 2),
                ],
            ],
            workspacePins: workspacePins)

        let groups = projection.hostGroups()
        #expect(groups.map { $0.workspaces.map(\.workspaceID) } == [["a2", "a1"], ["b2", "b1", "b0"]])
    }

    @Test func allTerminalsListsShellsFlatWithPinnedWorkspacesFirst() {
        let host = Host.fixture(name: "alpha")
        let workspacePins = PinnedWorkspacesStore(defaults: InMemoryUserDefaults())
        workspacePins.togglePin(hostID: host.id, primaryKey: "b")

        let projection = makeProjection(
            hosts: [host],
            terminals: [
                makeShell(host: host, workspaceID: "b", paneID: "b:p1", order: 1),
                makeShell(host: host, workspaceID: "a", paneID: "a:p1", order: 0),
                makeShell(host: host, workspaceID: "c", paneID: "c:p1", order: 2),
            ],
            workspacesByHost: [:],
            workspacePins: workspacePins)

        #expect(projection.shells().map(\.paneID) == ["b:p1", "a:p1", "c:p1"])
        #expect(projection.shells(searchQuery: "/work/c").map(\.paneID) == ["c:p1"])
    }

    @Test func theLayoutThumbnailDrawsTheCurrentTabAndCountsWhoWaitsElsewhere() {
        let host = Host.fixture(name: "alpha")
        func pane(_ workspaceID: String, _ paneID: String, x: Double?, agent: Bool = true) -> ConsoleTerminal {
            var pane = makeShell(host: host, workspaceID: workspaceID, paneID: paneID, order: 0)
            pane.tileFrame = x.map { CGRect(x: $0, y: 0, width: 0.5, height: 1) }
            guard agent else { return pane }
            var agentPane = ConsoleTerminal(
                hostID: pane.hostID, hostName: pane.hostName, pane: pane.pane, workspaceLabel: nil, tabLabel: nil,
                workspaceOrder: 0, tabPosition: 1, snapshotOrder: 0, snapshotAgentKind: "claude")
            agentPane.tileFrame = pane.tileFrame
            return agentPane
        }
        let panes = [
            pane("a", "here", x: 0), pane("a", "beside", x: 0.5), pane("b", "elsewhere", x: 0),
            pane("b", "shell", x: 0.5, agent: false),
        ]
        let thumbnail = PaneLayoutThumbnail(terminals: panes, selectedPaneID: "here") { _ in .done }
        #expect(thumbnail.tiles.map(\.paneID) == ["here", "beside"])
        #expect(thumbnail.tiles.map(\.isCurrent) == [true, false])
        #expect(thumbnail.waitingCount == 2)

        let quiet = PaneLayoutThumbnail(terminals: panes, selectedPaneID: "here") { _ in .working }
        #expect(quiet.waitingCount == 0)
        let unplaced = PaneLayoutThumbnail(
            terminals: [pane("a", "here", x: nil), panes[1]], selectedPaneID: "here") { _ in .idle }
        #expect(unplaced.tiles.isEmpty)
    }

    @Test func overviewScopeSplitsAgentsFromTerminals() {
        let host = Host.fixture(name: "alpha")
        let shell = makeShell(host: host, workspaceID: "a", paneID: "a:p1", order: 0)
        let agent = ConsoleTerminal(
            hostID: host.id,
            hostName: host.displayName,
            pane: PaneInfo(
                agentStatus: .idle,
                focused: false,
                paneID: "a:p2",
                revision: 1,
                tabID: "a:t2",
                terminalID: "term-a:p2",
                workspaceID: "a",
                agent: "claude",
                cwd: "/work/a"),
            workspaceLabel: "a",
            tabLabel: "agent",
            workspaceOrder: 0,
            tabPosition: 1,
            snapshotOrder: 1,
            snapshotAgentKind: "claude")
        let panes = [agent, shell]

        #expect(TerminalOverviewScope.all.shown(panes) == panes)
        #expect(TerminalOverviewScope.agents.shown(panes) == [agent])
        #expect(TerminalOverviewScope.terminals.shown(panes) == [shell])
    }

    @Test func sharedRepositoryKeyPinsLinkedWorktreesAcrossAgentsAndTerminals() {
        let host = Host.fixture(name: "alpha")
        let repoKey = PinnedWorkspacesStore.repositoryKey("/src/heeler/.git")
        let mainCheckout = RepositoryCheckout(
            repoKey: "/src/heeler/.git", repoName: "heeler", repoRoot: "/src/heeler",
            checkoutPath: "/src/heeler", isLinkedWorktree: false)
        let linkedCheckout = RepositoryCheckout(
            repoKey: "/src/heeler/.git", repoName: "heeler", repoRoot: "/src/heeler",
            checkoutPath: "/wt/feature", isLinkedWorktree: true)

        let workspacePins = PinnedWorkspacesStore(defaults: InMemoryUserDefaults())
        workspacePins.togglePin(hostID: host.id, primaryKey: repoKey)

        let projection = makeProjection(
            hosts: [host],
            terminals: [
                makeShell(host: host, workspaceID: "other", paneID: "other:p1", order: 0),
                makeShell(host: host, workspaceID: "wt", paneID: "wt:p1", order: 1),
                makeShell(host: host, workspaceID: "main", paneID: "main:p1", order: 2),
            ],
            workspacesByHost: [
                host.id: [
                    ConsoleWorkspace(id: "other", label: "other", order: 0),
                    ConsoleWorkspace(id: "wt", label: "wt", order: 1, checkout: linkedCheckout),
                    ConsoleWorkspace(id: "main", label: "main", order: 2, checkout: mainCheckout),
                ]
            ],
            workspacePins: workspacePins)

        let listed = projection.workspaces()
        #expect(listed.map(\.workspaceID) == ["wt", "main", "other"])
        #expect(listed[0].primaryPinKey == repoKey)
        #expect(listed[0].aliasPinKeys == ["wt"])
        #expect(listed[0].headerAccessibilityValue.contains("Pinned"))
        #expect(!listed[2].headerAccessibilityValue.contains("Pinned"))
    }

    @Test func separateNonWorktreeWorkspacesOfSameRepositoryPinIndependently() {
        let host = Host.fixture(name: "alpha")
        let checkoutA = RepositoryCheckout(
            repoKey: "/src/mono/.git", repoName: "mono", repoRoot: "/src/mono",
            checkoutPath: "/src/mono/a", isLinkedWorktree: false)
        let checkoutB = RepositoryCheckout(
            repoKey: "/src/mono/.git", repoName: "mono", repoRoot: "/src/mono",
            checkoutPath: "/src/mono/b", isLinkedWorktree: false)
        let workspaces = [
            ConsoleWorkspace(id: "w1", label: "w1", order: 0, checkout: checkoutA),
            ConsoleWorkspace(id: "w2", label: "w2", order: 1, checkout: checkoutB),
        ]
        let terminals = [
            makeShell(host: host, workspaceID: "w1", paneID: "w1:p1", order: 0),
            makeShell(host: host, workspaceID: "w2", paneID: "w2:p1", order: 1),
        ]
        let workspacePins = PinnedWorkspacesStore(defaults: InMemoryUserDefaults())
        let initial = makeProjection(
            hosts: [host], terminals: terminals, workspacesByHost: [host.id: workspaces], workspacePins: workspacePins
        ).workspaces()
        #expect(initial.map(\.pinKeys) == [["w1"], ["w2"]])

        workspacePins.togglePin(hostID: host.id, primaryKey: initial[1].primaryPinKey, aliasKeys: initial[1].aliasPinKeys)
        let updated = makeProjection(
            hosts: [host], terminals: terminals, workspacesByHost: [host.id: workspaces], workspacePins: workspacePins
        ).workspaces()
        #expect(updated.map(\.workspaceID) == ["w2", "w1"])
        #expect(updated.map(\.isPinned) == [true, false])
    }

    @Test func secondNonWorktreeWorkspaceDoesNotShareLinkedWorktreeRepositoryPin() {
        let host = Host.fixture(name: "alpha")
        let repoKey = PinnedWorkspacesStore.repositoryKey("/src/heeler/.git")
        let mainCheckout = RepositoryCheckout(
            repoKey: "/src/heeler/.git", repoName: "heeler", repoRoot: "/src/heeler",
            checkoutPath: "/src/heeler", isLinkedWorktree: false)
        let linkedCheckout = RepositoryCheckout(
            repoKey: "/src/heeler/.git", repoName: "heeler", repoRoot: "/src/heeler",
            checkoutPath: "/wt/feature", isLinkedWorktree: true)
        let workspacePins = PinnedWorkspacesStore(defaults: InMemoryUserDefaults())
        workspacePins.togglePin(hostID: host.id, primaryKey: repoKey)

        let listed = makeProjection(
            hosts: [host],
            terminals: [
                makeShell(host: host, workspaceID: "main1", paneID: "m1:p1", order: 0),
                makeShell(host: host, workspaceID: "main2", paneID: "m2:p1", order: 1),
                makeShell(host: host, workspaceID: "wt", paneID: "wt:p1", order: 2),
            ],
            workspacesByHost: [
                host.id: [
                    ConsoleWorkspace(id: "main1", label: "main1", order: 0, checkout: mainCheckout),
                    ConsoleWorkspace(id: "main2", label: "main2", order: 1, checkout: mainCheckout),
                    ConsoleWorkspace(id: "wt", label: "wt", order: 2, checkout: linkedCheckout),
                ]
            ],
            workspacePins: workspacePins
        ).workspaces()
        #expect(listed.map(\.workspaceID) == ["main1", "wt", "main2"])
        #expect(listed.map(\.isPinned) == [true, true, false])
        #expect(listed[2].pinKeys == ["main2"])
    }
}
