import Foundation
import Testing

import HeelerExtensionCore
import HeelerCore
import HeelerChatCore
import HeelerDomain
import HeelerCoreTestSupport
import HeelerDomainTestSupport

@MainActor
@Suite("Agents By Workspace lead order")
struct ConsoleWorkspaceLeadOrderTests {
    private let host = Host.fixture(name: "studio")

    private func agent(
        _ workspaceID: String, status: AgentStatus = .idle, host: Host? = nil,
        checkout: RepositoryCheckout? = nil, savedLead: String? = nil, savedOrder: Int? = nil
    ) -> ConsoleAgent {
        let host = host ?? self.host
        let paneID = "\(workspaceID):p1"
        var row = ConsoleAgent(
            hostID: host.id, hostName: host.displayName,
            agent: Agent(
                terminalID: "term_\(paneID)", kind: "codex", title: "Task \(paneID)", status: status,
                workspaceID: workspaceID, tabID: "\(workspaceID):t1", paneID: paneID,
                cwd: checkout?.checkoutPath ?? "/work/\(workspaceID)", revision: 1),
            workspaceLabel: workspaceID, repositoryCheckout: checkout)
        row.savedLeadID = savedLead
        row.savedWorkspaceOrder = savedOrder
        return row
    }

    private func listing(_ entries: (String, String?)...) -> [ConsoleWorkspace] {
        entries.enumerated().map { order, entry in
            ConsoleWorkspace(id: entry.0, label: entry.0, order: order, leadID: entry.1)
        }
    }

    private func ids(
        _ agents: [ConsoleAgent], _ workspaces: [ConsoleWorkspace]?, hosts: [Host]? = nil,
        pins: PinnedWorkspacesStore? = nil, offline: Set<ConsoleAgent.ID> = [],
        presentation: ConsoleListPresentationStore = ConsoleListPresentationStore(defaults: InMemoryUserDefaults())
    ) -> [String] {
        cards(agents, workspaces, hosts: hosts, pins: pins, offline: offline, presentation: presentation)
            .map(\.primary.id.workspaceID)
    }

    private func cards(
        _ agents: [ConsoleAgent], _ workspaces: [ConsoleWorkspace]?, hosts: [Host]? = nil,
        pins: PinnedWorkspacesStore? = nil, offline: Set<ConsoleAgent.ID> = [],
        presentation: ConsoleListPresentationStore = ConsoleListPresentationStore(defaults: InMemoryUserDefaults())
    ) -> [ConsoleWorkspaceCard] {
        let hosts = hosts ?? [host]
        let listed = workspaces.map { list in Dictionary(uniqueKeysWithValues: hosts.map { ($0.id, list) }) } ?? [:]
        return ConsoleWorkspaceCard.cards(
            presentation.workspaceSections(
                hosts: hosts, agents: agents, workspaces: listed, offlineSavedAgentIDs: offline,
                workspacePins: pins))
    }

    private func pins() -> PinnedWorkspacesStore { PinnedWorkspacesStore(defaults: InMemoryUserDefaults()) }


    @Test func helpersComeRightAfterTheirLeadInTheHostsOrder() {
        let workspaces = listing(("other", nil), ("lead", nil), ("h1", "lead"), ("h2", "lead"))
        let agents = [agent("h2", status: .blocked), agent("other"), agent("lead"), agent("h1")]
        #expect(ids(agents, workspaces) == ["lead", "h1", "h2", "other"])
        #expect(ids(agents, listing(("other", nil), ("lead", nil), ("h1", nil), ("h2", nil))) == ["h2", "other", "lead", "h1"])
    }

    @Test func aHelperNeedingAttentionRaisesItsWholeGroup() {
        let workspaces = listing(("other", nil), ("lead", nil), ("h1", "lead"), ("h2", "lead"))
        let quiet = [agent("other", status: .blocked), agent("lead"), agent("h1"), agent("h2")]
        #expect(ids(quiet, workspaces) == ["other", "lead", "h1", "h2"])
        let helperBlocked = [agent("h1", status: .blocked), agent("other"), agent("lead"), agent("h2")]
        #expect(ids(helperBlocked, workspaces) == ["lead", "h1", "h2", "other"])
    }

    @Test func helpersFollowTheHostsOrderNotTheirUrgency() {
        let workspaces = listing(("lead", nil), ("h1", "lead"), ("h2", "lead"), ("h3", "lead"))
        let agents = [agent("h3", status: .blocked), agent("h1", status: .working), agent("lead"), agent("h2")]
        #expect(ids(agents, workspaces) == ["lead", "h1", "h2", "h3"])
    }

    @Test func aLeadMayListAfterItsHelpers() {
        let workspaces = listing(("h1", "lead"), ("other", nil), ("lead", nil))
        let agents = [agent("other"), agent("h1"), agent("lead")]
        #expect(ids(agents, workspaces) == ["other", "lead", "h1"])
    }

    @Test func twoLeadsKeepTheirOwnGroupsInRankOrder() {
        let workspaces = listing(("a", nil), ("a1", "a"), ("b", nil), ("b1", "b"))
        let agents = [agent("b1", status: .blocked), agent("a"), agent("a1"), agent("b")]
        #expect(ids(agents, workspaces) == ["b", "b1", "a", "a1"])
    }


    @Test func aPinnedLeadMovesItsHelpersAndOnlyItShowsAsPinned() {
        let workspaces = listing(("other", nil), ("lead", nil), ("h", "lead"))
        let agents = [agent("other", status: .blocked), agent("lead"), agent("h")]
        let store = pins()
        store.togglePin(hostID: host.id, primaryKey: "lead")
        let result = cards(agents, workspaces, pins: store)
        #expect(result.map(\.primary.id.workspaceID) == ["lead", "h", "other"])
        #expect(result.map(\.isPinned) == [true, false, false])

        store.togglePin(hostID: host.id, primaryKey: "other")
        let both = cards(agents, workspaces, pins: store)
        #expect(both.map(\.primary.id.workspaceID) == ["other", "lead", "h"])
        #expect(both.map(\.isPinned) == [true, true, false])
    }

    @Test func aPinnedHelperMovesItsLeadAndTheOtherHelpersWithIt() {
        let workspaces = listing(("other", nil), ("lead", nil), ("h1", "lead"), ("h2", "lead"))
        let agents = [agent("other", status: .blocked), agent("lead"), agent("h1"), agent("h2")]
        let store = pins()
        store.togglePin(hostID: host.id, primaryKey: "h2")
        let result = cards(agents, workspaces, pins: store)
        #expect(result.map(\.primary.id.workspaceID) == ["lead", "h1", "h2", "other"])
        #expect(result.map(\.isPinned) == [false, false, true, false])
    }

    @Test func pinnedGroupsKeepTheirPinOrder() {
        let workspaces = listing(("a", nil), ("a1", "a"), ("b", nil), ("b1", "b"))
        let agents = [agent("a"), agent("a1"), agent("b"), agent("b1")]
        let store = pins()
        store.togglePin(hostID: host.id, primaryKey: "b1")
        store.togglePin(hostID: host.id, primaryKey: "a")
        #expect(ids(agents, workspaces, pins: store) == ["a", "a1", "b", "b1"])
    }


    @Test func aHelperOfAHelperStaysInTheTopLeadsGroup() {
        let workspaces = listing(("other", nil), ("root", nil), ("mid", "root"), ("sub", "mid"))
        let agents = [agent("sub", status: .blocked), agent("other"), agent("root"), agent("mid")]
        #expect(ids(agents, workspaces) == ["root", "mid", "sub", "other"])
    }

    @Test func aChainWithoutATopCardFormsUnderTheNearestLeadThatHasOne() {
        let workspaces = listing(("mid", "root"), ("other", nil), ("sub", "mid"), ("root", nil))
        let agents = [agent("mid"), agent("other"), agent("sub")]
        #expect(ids(agents, workspaces) == ["mid", "sub", "other"])
        let rootAndSub = [agent("root"), agent("other"), agent("sub")]
        #expect(ids(rootAndSub, workspaces) == ["root", "sub", "other"])
        let withoutMid = listing(("other", nil), ("sub", "mid"), ("root", nil))
        #expect(ids(rootAndSub, withoutMid) == ["root", "other", "sub"])
    }


    @Test func aMissingLeadASelfLeadAndALoopLeaveTheHelperOnItsOwn() {
        let workspaces = listing(
            ("other", nil), ("orphan", "gone"), ("self", "self"), ("l1", "l2"), ("l2", "l1"), ("tail", "l1"))
        let agents = ["other", "orphan", "self", "l1", "l2", "tail"].map { agent($0) }
        #expect(ids(agents, workspaces) == ["other", "orphan", "self", "l1", "l2", "tail"])
    }

    @Test func aCardNamingTwoDifferentLeadsStaysOnItsOwnAsInByGroup() {
        let workspaces = [
            ConsoleWorkspace(id: "main", label: "app", order: 0, checkout: Self.main, leadID: "a"),
            ConsoleWorkspace(id: "wt", label: "fix", order: 1, checkout: Self.linked, leadID: "b"),
            ConsoleWorkspace(id: "a", label: "a", order: 2),
            ConsoleWorkspace(id: "b", label: "b", order: 3),
        ]
        let agents = [agent("b"), agent("main", checkout: Self.main), agent("a"), agent("wt", checkout: Self.linked)]
        #expect(ids(agents, workspaces) == ["b", "main", "a"])
    }

    @Test func aLeadNeverJoinsAcrossHosts() {
        let other = Host.fixture(name: "builder", address: "builder.example")
        let listed = [
            host.id: listing(("x", nil), ("h", "lead")),
            other.id: listing(("lead", nil), ("y", nil)),
        ]
        let agents = [agent("x"), agent("h"), agent("lead", host: other), agent("y", host: other)]
        let result = ConsoleWorkspaceCard.cards(
            ConsoleListPresentationStore(defaults: InMemoryUserDefaults())
                .workspaceSections(hosts: [host, other], agents: agents, workspaces: listed))
        #expect(result.map { "\($0.primary.id.hostID == host.id ? "studio" : "builder"):\($0.primary.id.workspaceID)" }
            == ["studio:x", "studio:h", "builder:lead", "builder:y"])
    }

    @Test func aGroupStaysWithinItsServerAcrossTheServersOfOneHost() {
        let first = Host(
            name: "studio", address: "studio.example", username: "dev", serverKind: .tmux, sessionName: "default")
        let second = Host(name: "studio", address: "studio.example", username: "dev", serverKind: .rex)
        let listed = [
            first.id: listing(("lead", nil), ("f1", "lead")),
            second.id: listing(("s0", nil), ("lead", nil), ("s1", "lead")),
        ]
        let agents = [
            agent("s1", status: .blocked, host: second), agent("f1", host: first), agent("lead", host: first),
            agent("s0", host: second), agent("lead", host: second),
        ]
        let result = ConsoleWorkspaceCard.cards(
            ConsoleListPresentationStore(defaults: InMemoryUserDefaults())
                .workspaceSections(hosts: [first, second], agents: agents, workspaces: listed))
        let shape = result.map { "\($0.primary.id.hostID == first.id ? "one" : "two"):\($0.primary.id.workspaceID)" }
        #expect(shape == ["two:lead", "two:s1", "one:lead", "one:f1", "two:s0"])
    }


    private static let main = RepositoryCheckout(
        repoKey: "/src/app/.git", repoName: "app", repoRoot: "/src/app",
        checkoutPath: "/src/app", isLinkedWorktree: false)
    private static let linked = RepositoryCheckout(
        repoKey: main.repoKey, repoName: main.repoName, repoRoot: main.repoRoot,
        checkoutPath: "/wt/fix", isLinkedWorktree: true)

    @Test func aWorktreeKeepsItsPlaceUnderItsMainCheckoutWhileTheCheckoutFollowsItsLead() {
        let workspaces = [
            ConsoleWorkspace(id: "other", label: "other", order: 0),
            ConsoleWorkspace(id: "lead", label: "lead", order: 1),
            ConsoleWorkspace(id: "main", label: "app", order: 2, checkout: Self.main),
            ConsoleWorkspace(id: "wt", label: "fix", order: 3, checkout: Self.linked, leadID: "lead"),
        ]
        let agents = [
            agent("main", status: .blocked, checkout: Self.main), agent("other"), agent("lead"),
            agent("wt", checkout: Self.linked),
        ]
        let result = cards(agents, workspaces)
        #expect(result.map(\.primary.id.workspaceID) == ["lead", "main", "other"])
        #expect(result[1].nested.map(\.id.workspaceID) == ["wt"])
    }

    @Test func aHelperNamingAWorktreeJoinsTheRepositoryCardThatHoldsIt() {
        let workspaces = [
            ConsoleWorkspace(id: "main", label: "app", order: 0, checkout: Self.main),
            ConsoleWorkspace(id: "other", label: "other", order: 1),
            ConsoleWorkspace(id: "h", label: "h", order: 2, leadID: "wt"),
            ConsoleWorkspace(id: "wt", label: "fix", order: 3, checkout: Self.linked),
        ]
        let agents = [agent("h", status: .blocked), agent("other"), agent("main", checkout: Self.main), agent("wt", checkout: Self.linked)]
        let result = cards(agents, workspaces)
        #expect(result.map(\.primary.id.workspaceID) == ["main", "h", "other"])
        #expect(result[0].nested.map(\.id.workspaceID) == ["wt"])
    }


    @Test func savedRowsKeepTheGroupingWhenTheHostListsNoWorkspaces() {
        let agents = [
            agent("h2", savedLead: "lead"), agent("other"), agent("lead"), agent("h1", savedLead: "lead"),
        ]
        let offline = Set(agents.map(\.id))
        #expect(ids(agents, nil, offline: offline) == ["lead", "h2", "h1", "other"])
    }

    @Test func savedHelpersKeepTheHostsLastOrder() {
        let agents = [
            agent("h2", savedLead: "lead", savedOrder: 3), agent("other", savedOrder: 0),
            agent("lead", savedOrder: 1), agent("h1", savedLead: "lead", savedOrder: 2),
        ]
        let offline = Set(agents.map(\.id))
        #expect(ids(agents, nil, offline: offline) == ["lead", "h1", "h2", "other"])
    }

    @Test func aSavedGroupFollowsTheOfflineRuleAsOne() {
        let live = agent("live")
        let lead = agent("lead")
        let helper = agent("h", savedLead: "lead")
        let other = agent("other", status: .blocked)
        let offline: Set<ConsoleAgent.ID> = [lead.id, helper.id]
        #expect(ids([helper, other, live, lead], nil, offline: offline) == ["other", "live", "lead", "h"])
    }

    @Test func aGroupWithOneLiveMemberStaysAmongTheLiveCards() {
        let lead = agent("lead", savedLead: nil)
        let helper = agent("h", savedLead: "lead")
        let other = agent("other")
        #expect(ids([other, helper, lead], nil, offline: [helper.id]) == ["other", "lead", "h"])
        #expect(ids([helper, other, lead], nil, offline: [helper.id]) == ["lead", "h", "other"])
    }

    @Test func theHostsListingWinsOverTheSavedLead() {
        let workspaces = listing(("lead", nil), ("h", nil), ("other", nil))
        let agents = [agent("h", savedLead: "lead"), agent("other"), agent("lead")]
        #expect(ids(agents, workspaces) == ["h", "other", "lead"])
    }


    @Test func withNoLeadSetTheOrderIsWhatMainGives() {
        let store = pins()
        store.togglePin(hostID: host.id, primaryKey: "d")
        let agents = [agent("c", status: .blocked), agent("a"), agent("b"), agent("d"), agent("e")]
        let offline: Set<ConsoleAgent.ID> = [agents[1].id]
        let listed = listing(("a", nil), ("b", nil), ("c", nil), ("d", nil), ("e", nil))
        let withListing = ids(agents, listed, pins: store, offline: offline)
        let withoutListing = ids(agents, nil, pins: store, offline: offline)
        #expect(withListing == withoutListing)
        #expect(withListing == ["d", "c", "b", "e", "a"])
    }

    @Test func theScrollFreezeKeepsAGroupWhereItWasShown() {
        let workspaces = listing(("other", nil), ("lead", nil), ("h1", "lead"), ("h2", "lead"))
        let presentation = ConsoleListPresentationStore(defaults: InMemoryUserDefaults())
        let calm = [agent("other"), agent("lead"), agent("h1"), agent("h2")]
        #expect(ids(calm, workspaces, presentation: presentation) == ["other", "lead", "h1", "h2"])

        presentation.updateScrollOffsetFromTop(100)
        #expect(presentation.isOrderFrozen)
        let urgent = [agent("h2", status: .blocked), agent("other"), agent("lead"), agent("h1")]
        #expect(ids(urgent, workspaces, presentation: presentation) == ["other", "lead", "h1", "h2"])
        presentation.updateScrollOffsetFromTop(0)
        #expect(!presentation.isOrderFrozen)
        #expect(ids(urgent, workspaces, presentation: presentation) == ["lead", "h1", "h2", "other"])
    }


    @Test func theSharedResolverTreatsLoopsSelfLeadsAndMissingLeadsAsByGroupDoes() {
        func id(_ name: String) -> ConsoleWorkspaceSection.ID { .init(hostID: host.id, workspaceID: name) }
        let names = ["w1", "w2", "w3", "w4", "w5", "w6", "w7"]
        let leads: [String: String] = ["w2": "w1", "w3": "w4", "w4": "w3", "w5": "gone", "w6": "w6", "w7": "w2"]
        let roots = ConsoleWorkspaceLeadGrouping.leadRoots(
            members: names.map { [id($0)] }, leads: names.map { name in leads[name].map { [id($0)] } ?? [] },
            hasCard: { _ in true })
        #expect(roots == [1: 0, 6: 0])
    }

    @Test func aHelperThatIsALinkedWorktreeSortsByItsOwnPlaceInTheHostsOrder() {
        let workspaces = [
            ConsoleWorkspace(id: "wt", label: "fix", order: 0, checkout: Self.linked, leadID: "lead"),
            ConsoleWorkspace(id: "lead", label: "lead", order: 1),
            ConsoleWorkspace(id: "h", label: "h", order: 3, leadID: "lead"),
            ConsoleWorkspace(id: "main", label: "app", order: 5, checkout: Self.main),
            ConsoleWorkspace(id: "other", label: "other", order: 6),
        ]
        let agents = [
            agent("other", status: .blocked), agent("lead"), agent("h"), agent("main", checkout: Self.main),
            agent("wt", checkout: Self.linked),
        ]
        let result = cards(agents, workspaces)
        #expect(result.map(\.primary.id.workspaceID) == ["other", "lead", "main", "h"])
        #expect(result[2].nested.map(\.id.workspaceID) == ["wt"])
    }

    @Test func aSavedChainStillRunsThroughAMiddleWorkspaceTheSearchHidesWhileTheHostIsOffline() {
        let agents = [
            agent("subq", status: .blocked, savedLead: "midz"), agent("otherq"), agent("rootq"),
            agent("midz", savedLead: "rootq"),
        ]
        let offline = Set(agents.map(\.id))
        let presentation = ConsoleListPresentationStore(defaults: InMemoryUserDefaults())
        let sections = presentation.workspaceSections(
            hosts: [host], agents: agents, offlineSavedAgentIDs: offline, searchQuery: "q")
        #expect(ConsoleWorkspaceCard.cards(sections).map(\.primary.id.workspaceID) == ["rootq", "subq", "otherq"])
    }
}
