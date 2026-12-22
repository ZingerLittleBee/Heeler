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
@Suite("Console list workspace pinning")
struct ConsoleListPresentationStoreTests {
    private func makeAgent(
        host: Host,
        workspaceID: String,
        paneID: String,
        label: String? = nil,
        status: AgentStatus = .idle,
        checkout: RepositoryCheckout? = nil,
        session: AgentSessionInfo? = nil
    ) -> ConsoleAgent {
        let agent = Agent(
            terminalID: "term_\(paneID)",
            kind: "codex",
            title: "Task \(paneID)",
            status: status,
            workspaceID: workspaceID,
            tabID: "\(workspaceID):t1",
            paneID: paneID,
            cwd: checkout?.checkoutPath ?? "/work/\(workspaceID)",
            revision: 1,
            agentSession: session)
        return ConsoleAgent(
            hostID: host.id,
            hostName: host.displayName,
            agent: agent,
            workspaceLabel: label ?? workspaceID,
            repositoryCheckout: checkout)
    }

    @Test func helperWorkspacesStayAfterTheirLeadAndRankWithItsMostUrgentMember() {
        let host = Host.fixture(name: "studio")
        let presentation = ConsoleListPresentationStore(defaults: InMemoryUserDefaults())
        let workspaces = [
            ConsoleWorkspace(id: "idle", label: "notes", order: 0),
            ConsoleWorkspace(id: "lead", label: "lead", order: 1),
            ConsoleWorkspace(id: "h1", label: "└ first", order: 2),
            ConsoleWorkspace(id: "h2", label: "└ second", order: 3),
        ]
        let agents = [
            makeAgent(host: host, workspaceID: "h2", paneID: "h2:p1", label: "└ second", status: .blocked),
            makeAgent(host: host, workspaceID: "h1", paneID: "h1:p1", label: "└ first", status: .working),
            makeAgent(host: host, workspaceID: "idle", paneID: "idle:p1", status: .idle),
            makeAgent(host: host, workspaceID: "lead", paneID: "lead:p1", status: .idle),
        ]

        let cards = ConsoleWorkspaceCard.cards(
            presentation.workspaceSections(hosts: [host], agents: agents, workspaces: [host.id: workspaces]))
        #expect(cards.map(\.primary.id.workspaceID) == ["lead", "idle"])
        #expect(cards[0].helpers.map(\.primary.id.workspaceID) == ["h1", "h2"])

        let calm = ["idle", "lead", "h1", "h2"].map { id in
            makeAgent(host: host, workspaceID: id, paneID: "\(id):p1", status: .idle)
        }
        let calmCards = ConsoleWorkspaceCard.cards(
            presentation.workspaceSections(hosts: [host], agents: calm, workspaces: [host.id: workspaces]))
        #expect(calmCards.map(\.primary.id.workspaceID) == ["idle", "lead"])
        #expect(calmCards[1].helpers.map(\.primary.id.workspaceID) == ["h1", "h2"])
    }

    @Test func workspacesWithoutHelperLabelsKeepStatusOrder() {
        let host = Host.fixture(name: "studio")
        let presentation = ConsoleListPresentationStore(defaults: InMemoryUserDefaults())
        let workspaces = [
            ConsoleWorkspace(id: "lead", label: "lead", order: 0),
            ConsoleWorkspace(id: "next", label: "next", order: 1),
        ]
        let agents = [
            makeAgent(host: host, workspaceID: "next", paneID: "next:p1", status: .blocked),
            makeAgent(host: host, workspaceID: "lead", paneID: "lead:p1", status: .idle),
        ]
        let cards = ConsoleWorkspaceCard.cards(
            presentation.workspaceSections(hosts: [host], agents: agents, workspaces: [host.id: workspaces]))
        #expect(cards.map(\.primary.id.workspaceID) == ["next", "lead"])
    }

    @Test func helperThatIsALinkedWorktreeStaysUnderItsRepositoryCard() {
        let host = Host.fixture(name: "studio")
        let presentation = ConsoleListPresentationStore(defaults: InMemoryUserDefaults())
        let main = RepositoryCheckout(
            repoKey: "/src/heeler/.git", repoName: "heeler", repoRoot: "/src/heeler",
            checkoutPath: "/src/heeler", isLinkedWorktree: false)
        let worktree = RepositoryCheckout(
            repoKey: "/src/heeler/.git", repoName: "heeler", repoRoot: "/src/heeler",
            checkoutPath: "/wt/one", isLinkedWorktree: true)
        let workspaces = [
            ConsoleWorkspace(id: "lead", label: "lead", order: 0),
            ConsoleWorkspace(id: "wM", label: "heeler", order: 1, checkout: main),
            ConsoleWorkspace(id: "h1", label: "└ one", order: 2, checkout: worktree),
        ]
        let agents = [
            makeAgent(host: host, workspaceID: "h1", paneID: "h1:p1", label: "└ one", status: .blocked, checkout: worktree),
            makeAgent(host: host, workspaceID: "lead", paneID: "lead:p1", status: .idle),
            makeAgent(host: host, workspaceID: "wM", paneID: "wM:p1", status: .idle, checkout: main),
        ]
        let sections = presentation.workspaceSections(
            hosts: [host], agents: agents, workspaces: [host.id: workspaces])
        let child = sections.first { $0.id.workspaceID == "h1" }
        #expect(child?.parentID?.workspaceID == "wM")
        let cards = ConsoleWorkspaceCard.cards(sections)
        #expect(cards.map(\.primary.id.workspaceID) == ["wM", "lead"])
        #expect(cards.allSatisfy { $0.helpers.isEmpty })
    }

    private func shape(_ cards: [ConsoleWorkspaceCard]) -> [[String]] {
        cards.map { [$0.primary.id.workspaceID] + $0.helpers.map(\.primary.id.workspaceID) }
    }

    private func described(_ card: ConsoleWorkspaceCard) -> [String] {
        card.rows.map { placed in
            switch placed.row {
            case .header: "header"
            case .summary: "summary"
            case .checkout(let section): "checkout:\(section.id.workspaceID)"
            case .agent(let agent, _, let standsAlone): "agent:\(agent.agent.paneID):\(standsAlone)"
            }
        }
    }

    private func helperWorkspaces() -> [ConsoleWorkspace] {
        [
            ConsoleWorkspace(id: "other", label: "other", order: 0),
            ConsoleWorkspace(id: "lead", label: "lead", order: 1),
            ConsoleWorkspace(id: "h1", label: "└ first", order: 2),
            ConsoleWorkspace(id: "h2", label: "└ second", order: 3),
        ]
    }

    private func helperAgents(
        host: Host, lead: AgentStatus = .idle, first: AgentStatus = .working, second: AgentStatus = .idle
    ) -> [ConsoleAgent] {
        [
            makeAgent(host: host, workspaceID: "lead", paneID: "lead:p1", status: lead),
            makeAgent(host: host, workspaceID: "h1", paneID: "h1:p1", label: "└ first", status: first),
            makeAgent(host: host, workspaceID: "h2", paneID: "h2:p1", label: "└ second", status: second),
            makeAgent(host: host, workspaceID: "other", paneID: "other:p1", status: .idle),
        ]
    }

    private func paneIDs(_ ids: [ConsoleAgent.ID]) -> [String] {
        ids.map(\.paneID)
    }

    @Test func leadAndItsHelpersAreOneCardWithTheHelpersAfterTheLeadsRows() throws {
        let host = Host.fixture(name: "studio")
        let presentation = ConsoleListPresentationStore(defaults: InMemoryUserDefaults())
        let agents = helperAgents(host: host, second: .blocked)

        let cards = ConsoleWorkspaceCard.cards(
            presentation.workspaceSections(
                hosts: [host], agents: agents, workspaces: [host.id: helperWorkspaces()]))
        #expect(shape(cards) == [["lead", "h1", "h2"], ["other"]])
        let card = try #require(cards.first)
        #expect(card.nested.isEmpty)
        #expect(!card.isRepository)
        #expect(card.agents.map(\.id) == agents.prefix(3).map(\.id))
        #expect(card.helperAgents.map(\.id) == agents[1...2].map(\.id))
        #expect(card.hasSummary)
        #expect(described(card) == [
            "header", "agent:lead:p1:false", "checkout:lead#helpers", "agent:h1:p1:true", "agent:h2:p1:true",
        ])
        #expect(paneIDs(card.visibleAgentIDs) == ["lead:p1", "h1:p1", "h2:p1"])
        #expect(card.rows.map(\.rule) == [.none, .none, .full, .none, .full])
    }

    @Test func helpersNeverEnterTheCardsRepositoryOrPinKeys() throws {
        let host = Host.fixture(name: "studio")
        let presentation = ConsoleListPresentationStore(defaults: InMemoryUserDefaults())

        let cards = ConsoleWorkspaceCard.cards(
            presentation.workspaceSections(
                hosts: [host], agents: helperAgents(host: host),
                workspaces: [host.id: helperWorkspaces()]))
        let card = try #require(cards.first)
        #expect(card.primary.id.workspaceID == "lead")
        #expect(card.pinKeys == ["lead"])
        #expect(card.aliasPinKeys.isEmpty)
        #expect(card.primaryPinKey == "lead")
        #expect(!card.primary.usesRepositoryPinKey)
        #expect(card.helpers.allSatisfy { $0.primary.isHelper && $0.nested.isEmpty })
    }

    @Test func aHelperGroupFoldsUnderItsOwnKeyAndTheLeadsKeyFoldsTheWholeCard() throws {
        let host = Host.fixture(name: "studio")
        let defaults = InMemoryUserDefaults()
        let presentation = ConsoleListPresentationStore(defaults: defaults)
        let agents = helperAgents(host: host)
        func card(_ presentation: ConsoleListPresentationStore) throws -> ConsoleWorkspaceCard {
            try #require(
                ConsoleWorkspaceCard.cards(
                    presentation.workspaceSections(
                        hosts: [host], agents: agents, workspaces: [host.id: helperWorkspaces()])
                ).first)
        }

        presentation.toggleWorkspace(.init(hostID: host.id, workspaceID: "lead#helpers"))
        let groupFolded = try card(presentation)
        #expect(groupFolded.areHelpersCollapsed)
        #expect(!groupFolded.isCollapsed)
        #expect(groupFolded.helperGroup.isCollapsed)
        #expect(paneIDs(groupFolded.visibleAgentIDs) == ["lead:p1"])
        #expect(described(groupFolded) == ["header", "agent:lead:p1:false", "checkout:lead#helpers"])
        #expect(groupFolded.agents.count == 3)

        let reloaded = ConsoleListPresentationStore(defaults: defaults)
        #expect(try card(reloaded).areHelpersCollapsed)

        presentation.toggleWorkspace(.init(hostID: host.id, workspaceID: "lead"))
        let cardFolded = try card(presentation)
        #expect(cardFolded.isCollapsed)
        #expect(described(cardFolded) == ["header", "summary"])
        #expect(cardFolded.visibleAgentIDs.isEmpty)

        presentation.toggleWorkspace(.init(hostID: host.id, workspaceID: "lead#helpers"))
        presentation.toggleWorkspace(.init(hostID: host.id, workspaceID: "lead"))
        let open = try card(presentation)
        #expect(!open.areHelpersCollapsed)
        #expect(paneIDs(open.visibleAgentIDs) == ["lead:p1", "h1:p1", "h2:p1"])
    }

    @Test func aFoldedLeadCardSummarizesItsHelpersEvenWhenAllAreIdle() throws {
        let host = Host.fixture(name: "studio")
        let presentation = ConsoleListPresentationStore(defaults: InMemoryUserDefaults())
        let agents = helperAgents(host: host, first: .idle)
        presentation.toggleWorkspace(.init(hostID: host.id, workspaceID: "lead"))

        let cards = ConsoleWorkspaceCard.cards(
            presentation.workspaceSections(
                hosts: [host], agents: agents, workspaces: [host.id: helperWorkspaces()]))
        let card = try #require(cards.first)
        #expect(ConsoleHostAgentStatusCounts(agents: card.agents).items.isEmpty)
        #expect(card.hasSummary)
        #expect(described(card) == ["header", "summary"])

        let plain = ConsoleWorkspaceCard(primary: card.primary, nested: [])
        #expect(!plain.hasSummary)
    }

    @Test func aBlockedHelperCountsInTheCardAndItsGroup() throws {
        let host = Host.fixture(name: "studio")
        let presentation = ConsoleListPresentationStore(defaults: InMemoryUserDefaults())
        let agents = helperAgents(host: host, lead: .working, second: .blocked)

        let cards = ConsoleWorkspaceCard.cards(
            presentation.workspaceSections(
                hosts: [host], agents: agents, workspaces: [host.id: helperWorkspaces()]))
        let card = try #require(cards.first)
        let counts = ConsoleHostAgentStatusCounts(agents: card.agents)
        #expect(counts.blocked == 1)
        #expect(counts.working == 2)
        #expect(card.helperGroup.statusCounts.blocked == 1)
        #expect(card.helperGroup.statusCounts.working == 1)
        #expect(card.helperGroup.agents.count == 2)
        #expect(card.accessibilityValue == "3 Agents, Expanded, 1 blocked, 2 working")
        #expect(card.helperGroup.accessibilityValue == "2 Agents, Expanded, 1 blocked, 1 working")
        #expect(card.helperGroup.isHelperGroup)
        #expect(!card.primary.isHelperGroup)
        #expect(card.helperGroup.title == "Helpers")
    }

    @Test func aPinnedLeadFloatsWithItsHelpersInsideTheCard() {
        let host = Host.fixture(name: "studio")
        let workspacePins = PinnedWorkspacesStore(defaults: InMemoryUserDefaults())
        let presentation = ConsoleListPresentationStore(defaults: InMemoryUserDefaults())
        let workspaces = [host.id: helperWorkspaces()]
        let agents = [
            makeAgent(host: host, workspaceID: "other", paneID: "other:p1", status: .blocked),
            makeAgent(host: host, workspaceID: "lead", paneID: "lead:p1", status: .idle),
            makeAgent(host: host, workspaceID: "h1", paneID: "h1:p1", label: "└ first", status: .idle),
        ]
        func cards() -> [ConsoleWorkspaceCard] {
            ConsoleWorkspaceCard.cards(
                presentation.workspaceSections(
                    hosts: [host], agents: agents, workspaces: workspaces, workspacePins: workspacePins))
        }

        #expect(shape(cards()) == [["other"], ["lead", "h1"]])
        workspacePins.togglePin(hostID: host.id, primaryKey: "lead")

        let pinned = cards()
        #expect(shape(pinned) == [["lead", "h1"], ["other"]])
        #expect(pinned[0].isPinned)
        #expect(pinned[0].helpers.allSatisfy { !$0.isPinned })
        #expect(workspacePins.pinRank(hostID: host.id, workspaceKeys: ["h1"]) == nil)
    }

    @Test func aHelperPinnedByItselfLeavesTheGroupAndFloatsAlone() {
        let host = Host.fixture(name: "studio")
        let workspacePins = PinnedWorkspacesStore(defaults: InMemoryUserDefaults())
        let presentation = ConsoleListPresentationStore(defaults: InMemoryUserDefaults())
        let agents = helperAgents(host: host, first: .idle)
        workspacePins.togglePin(hostID: host.id, primaryKey: "h1")

        let cards = ConsoleWorkspaceCard.cards(
            presentation.workspaceSections(
                hosts: [host], agents: agents, workspaces: [host.id: helperWorkspaces()],
                workspacePins: workspacePins))
        #expect(shape(cards) == [["h1"], ["lead", "h2"], ["other"]])
        #expect(cards[0].isPinned)
        #expect(!cards[0].primary.isHelper)
    }

    @Test func aLeadWithHelpersIsNotPinnedByTheRepositoryPinOfAnotherCardOfItsRepository() throws {
        let host = Host.fixture(name: "studio")
        let presentation = ConsoleListPresentationStore(defaults: InMemoryUserDefaults())
        let repoKey = PinnedWorkspacesStore.repositoryKey("/src/heeler/.git")
        let main = RepositoryCheckout(
            repoKey: "/src/heeler/.git", repoName: "heeler", repoRoot: "/src/heeler",
            checkoutPath: "/src/heeler", isLinkedWorktree: false)
        let worktree = RepositoryCheckout(
            repoKey: "/src/heeler/.git", repoName: "heeler", repoRoot: "/src/heeler",
            checkoutPath: "/wt/split", isLinkedWorktree: true)
        let workspaces = [
            ConsoleWorkspace(id: "other", label: "other", order: 0),
            ConsoleWorkspace(id: "wM", label: "heeler", order: 1, checkout: main),
            ConsoleWorkspace(id: "wT", label: "split", order: 2, checkout: worktree),
            ConsoleWorkspace(id: "lead", label: "lead", order: 3, checkout: main),
            ConsoleWorkspace(id: "h", label: "└ helper", order: 4),
        ]
        let agents = [
            makeAgent(host: host, workspaceID: "other", paneID: "other:p1", status: .blocked),
            makeAgent(host: host, workspaceID: "wM", paneID: "wM:p1", status: .idle, checkout: main),
            makeAgent(host: host, workspaceID: "wT", paneID: "wT:p1", status: .idle, checkout: worktree),
            makeAgent(host: host, workspaceID: "lead", paneID: "lead:p1", status: .idle, checkout: main),
            makeAgent(host: host, workspaceID: "h", paneID: "h:p1", label: "└ helper", status: .idle),
        ]
        func cards(_ workspacePins: PinnedWorkspacesStore) -> [ConsoleWorkspaceCard] {
            ConsoleWorkspaceCard.cards(
                presentation.workspaceSections(
                    hosts: [host], agents: agents, workspaces: [host.id: workspaces],
                    workspacePins: workspacePins))
        }

        let repositoryPins = PinnedWorkspacesStore(defaults: InMemoryUserDefaults())
        repositoryPins.togglePin(hostID: host.id, primaryKey: repoKey)
        let repositoryPinned = cards(repositoryPins)
        #expect(shape(repositoryPinned) == [["wM"], ["other"], ["lead", "h"]])
        #expect(repositoryPinned.map(\.isPinned) == [true, false, false])
        #expect(repositoryPinned[0].primaryPinKey == repoKey)
        #expect(repositoryPinned[2].primaryPinKey == "lead")
        #expect(repositoryPinned[2].pinKeys == ["lead"])

        let leadPins = PinnedWorkspacesStore(defaults: InMemoryUserDefaults())
        let lead = try #require(repositoryPinned.last)
        leadPins.togglePin(hostID: host.id, primaryKey: lead.primaryPinKey, aliasKeys: lead.aliasPinKeys)
        let leadPinned = cards(leadPins)
        #expect(shape(leadPinned) == [["lead", "h"], ["other"], ["wM"]])
        #expect(leadPinned.map(\.isPinned) == [true, false, false])
    }

    @Test func aRepositoryLeadListsItsCheckoutsThenItsHelpers() throws {
        let host = Host.fixture(name: "studio")
        let presentation = ConsoleListPresentationStore(defaults: InMemoryUserDefaults())
        let main = RepositoryCheckout(
            repoKey: "/src/heeler/.git", repoName: "heeler", repoRoot: "/src/heeler",
            checkoutPath: "/src/heeler", isLinkedWorktree: false)
        let worktree = RepositoryCheckout(
            repoKey: "/src/heeler/.git", repoName: "heeler", repoRoot: "/src/heeler",
            checkoutPath: "/wt/split", isLinkedWorktree: true)
        let workspaces = [
            ConsoleWorkspace(id: "wT", label: "split", order: 0, checkout: worktree),
            ConsoleWorkspace(id: "wM", label: "heeler", order: 1, checkout: main),
            ConsoleWorkspace(id: "h", label: "└ helper", order: 2),
        ]
        let agents = [
            makeAgent(host: host, workspaceID: "wM", paneID: "wM:p1", checkout: main),
            makeAgent(host: host, workspaceID: "wT", paneID: "wT:p1", checkout: worktree),
            makeAgent(host: host, workspaceID: "h", paneID: "h:p1", label: "└ helper", status: .working),
        ]

        let cards = ConsoleWorkspaceCard.cards(
            presentation.workspaceSections(
                hosts: [host], agents: agents, workspaces: [host.id: workspaces]))
        let card = try #require(cards.first)
        #expect(cards.count == 1)
        #expect(card.isRepository)
        #expect(card.primary.id.workspaceID == "wM")
        #expect(card.nested.map(\.id.workspaceID) == ["wT"])
        #expect(card.helpers.map(\.primary.id.workspaceID) == ["h"])
        #expect(card.pinKeys == [PinnedWorkspacesStore.repositoryKey("/src/heeler/.git"), "wM", "wT"])
        #expect(described(card) == [
            "header", "agent:wM:p1:true", "agent:wT:p1:true", "checkout:wM#helpers", "agent:h:p1:true",
        ])
        #expect(card.rows.map(\.rule) == [.none, .none, .full, .full, .none])
    }

    @Test func aLeadThatIsALinkedWorktreeGivesItsHelpersToTheRepositoryCard() throws {
        let host = Host.fixture(name: "studio")
        let presentation = ConsoleListPresentationStore(defaults: InMemoryUserDefaults())
        let main = RepositoryCheckout(
            repoKey: "/src/heeler/.git", repoName: "heeler", repoRoot: "/src/heeler",
            checkoutPath: "/src/heeler", isLinkedWorktree: false)
        let worktree = RepositoryCheckout(
            repoKey: "/src/heeler/.git", repoName: "heeler", repoRoot: "/src/heeler",
            checkoutPath: "/wt/split", isLinkedWorktree: true)
        let workspaces = [
            ConsoleWorkspace(id: "wM", label: "heeler", order: 0, checkout: main),
            ConsoleWorkspace(id: "wT", label: "split", order: 1, checkout: worktree),
            ConsoleWorkspace(id: "h", label: "└ helper", order: 2),
        ]
        let agents = [
            makeAgent(host: host, workspaceID: "wT", paneID: "wT:p1", checkout: worktree),
            makeAgent(host: host, workspaceID: "wM", paneID: "wM:p1", checkout: main),
            makeAgent(host: host, workspaceID: "h", paneID: "h:p1", label: "└ helper"),
        ]

        let cards = ConsoleWorkspaceCard.cards(
            presentation.workspaceSections(
                hosts: [host], agents: agents, workspaces: [host.id: workspaces]))
        let card = try #require(cards.first)
        #expect(cards.count == 1)
        #expect(card.isRepository)
        #expect(card.nested.map(\.id.workspaceID) == ["wT"])
        #expect(card.helpers.map(\.primary.id.workspaceID) == ["h"])
        #expect(!card.pinKeys.contains("h"))
    }

    @Test func aLeadWithoutAgentsHasNoCardSoItsHelpersStayStandalone() {
        let host = Host.fixture(name: "studio")
        let presentation = ConsoleListPresentationStore(defaults: InMemoryUserDefaults())
        let agents = [
            makeAgent(host: host, workspaceID: "h1", paneID: "h1:p1", label: "└ first", status: .working),
            makeAgent(host: host, workspaceID: "h2", paneID: "h2:p1", label: "└ second", status: .idle),
        ]

        let cards = ConsoleWorkspaceCard.cards(
            presentation.workspaceSections(
                hosts: [host], agents: agents, workspaces: [host.id: helperWorkspaces()]))
        #expect(shape(cards) == [["h1"], ["h2"]])
        #expect(cards.allSatisfy { !$0.primary.isHelper })
    }

    @Test func searchShowsAHelperThatMatchesAloneAsItsOwnCardAndALeadWithOnlyItsMatchingHelpers() throws {
        let host = Host.fixture(name: "studio")
        let presentation = ConsoleListPresentationStore(defaults: InMemoryUserDefaults())
        let workspaces = [host.id: helperWorkspaces()]
        let agents = [
            makeAgent(host: host, workspaceID: "other", paneID: "other:p1", label: "other"),
            makeAgent(host: host, workspaceID: "lead", paneID: "lead:p1", label: "alpha review"),
            makeAgent(host: host, workspaceID: "h1", paneID: "h1:p1", label: "└ alpha first"),
            makeAgent(host: host, workspaceID: "h2", paneID: "h2:p1", label: "└ beta second"),
        ]
        func cards(_ query: String) -> [ConsoleWorkspaceCard] {
            ConsoleWorkspaceCard.cards(
                presentation.workspaceSections(
                    hosts: [host], agents: agents, workspaces: workspaces, searchQuery: query))
        }

        #expect(shape(cards("")) == [["other"], ["lead", "h1", "h2"]])
        #expect(shape(cards("beta")) == [["h2"]])
        #expect(shape(cards("alpha")) == [["lead", "h1"]])
        #expect(shape(cards("review")) == [["lead"]])

        presentation.toggleWorkspace(.init(hostID: host.id, workspaceID: "lead#helpers"))
        let searched = try #require(cards("alpha").first)
        #expect(!searched.areHelpersCollapsed)
        #expect(paneIDs(searched.visibleAgentIDs) == ["lead:p1", "h1:p1"])
    }

    @Test func savedRowsNestExactlyWhenTheLiveRowsDo() {
        let host = Host.fixture(name: "studio")
        let presentation = ConsoleListPresentationStore(defaults: InMemoryUserDefaults())
        var agents = helperAgents(host: host)
        for (index, helperLead) in [nil, "lead", "lead", nil].enumerated() {
            agents[index].savedHelperLead = helperLead
            agents[index].savedWorkspaceOrder = index
        }
        let live = ConsoleWorkspaceCard.cards(
            presentation.workspaceSections(
                hosts: [host], agents: agents, workspaces: [host.id: helperWorkspaces()]))
        let saved = ConsoleWorkspaceCard.cards(presentation.workspaceSections(hosts: [host], agents: agents))
        #expect(shape(live) == [["lead", "h1", "h2"], ["other"]])
        #expect(shape(saved) == shape(live))

        func offline(_ panes: [Int]) -> [[String]] {
            shape(
                ConsoleWorkspaceCard.cards(
                    presentation.workspaceSections(
                        hosts: [host], agents: agents, offlineSavedAgentIDs: Set(panes.map { agents[$0].id }))))
        }
        #expect(offline([1]) == [["lead", "h1", "h2"], ["other"]])
        #expect(offline([0, 1]) == [["lead", "h1", "h2"], ["other"]])
        #expect(offline([0, 1, 2]) == [["other"], ["lead", "h1", "h2"]])
    }

    @Test func aHelperWorkspaceShowsItsTitleWithoutTheCornerMarker() throws {
        let host = Host.fixture(name: "studio")
        let presentation = ConsoleListPresentationStore(defaults: InMemoryUserDefaults())

        let cards = ConsoleWorkspaceCard.cards(
            presentation.workspaceSections(
                hosts: [host], agents: helperAgents(host: host),
                workspaces: [host.id: helperWorkspaces()]))
        let card = try #require(cards.first)
        #expect(card.helpers.map(\.primary.title) == ["└ first", "└ second"])
        #expect(card.helpers.map(\.primary.displayTitle) == ["first", "second"])
        #expect(card.primary.displayTitle == "lead")
        #expect(WorkspaceHelperGrouping.displayTitle(of: "  └   spaced") == "spaced")
        #expect(WorkspaceHelperGrouping.displayTitle(of: "plain") == "plain")
        #expect(WorkspaceHelperGrouping.displayTitle(of: "└") == "└")
    }

    @Test func aHelperFoldedBeforeJoiningTheGroupIsNotDrawnFolded() throws {
        let host = Host.fixture(name: "studio")
        let presentation = ConsoleListPresentationStore(defaults: InMemoryUserDefaults())
        presentation.toggleWorkspace(.init(hostID: host.id, workspaceID: "h1"))

        let cards = ConsoleWorkspaceCard.cards(
            presentation.workspaceSections(
                hosts: [host], agents: helperAgents(host: host),
                workspaces: [host.id: helperWorkspaces()]))
        let card = try #require(cards.first { $0.primary.id.workspaceID == "lead" })
        let helper = try #require(card.helpers.first { $0.primary.id.workspaceID == "h1" })
        #expect(!helper.primary.isCollapsed)
    }

    @Test func helperGroupingKeepsLeadFirstAndHelpersInHerdrOrder() {
        let leads = WorkspaceHelperGrouping.leads(in: [
            ConsoleWorkspace(id: "a", label: "a"), ConsoleWorkspace(id: "b", label: "└ b"),
            ConsoleWorkspace(id: "c", label: "c"), ConsoleWorkspace(id: "d", label: "└ d"),
        ])
        #expect(leads == ["b": "a", "d": "c"])
        let arranged = WorkspaceHelperGrouping.arrange(
            ["d", "x", "b", "c", "a"], leadOf: leads, herdrOrder: ["a": 0, "b": 1, "c": 2, "d": 3])
        #expect(arranged.map(\.id) == ["c", "d", "x", "a", "b"])
    }

    @Test func declaredHelperLeadsIgnoreListingOrder() {
        func workspace(_ id: String, _ label: String, lead: String) -> ConsoleWorkspace {
            var workspace = ConsoleWorkspace(id: id, label: label)
            workspace.helperLead = .declared(lead)
            return workspace
        }
        let leads = WorkspaceHelperGrouping.leads(in: [
            workspace("a", "alpha", lead: ""), workspace("m", "mike", lead: ""),
            workspace("z", "zulu", lead: ""), workspace("h1", "└ one", lead: "a"),
            workspace("h2", "└ two", lead: "m"), workspace("nested", "└ nested", lead: "h2"),
            workspace("unset", "└ unset", lead: ""), workspace("gone", "└ gone", lead: "x"),
            workspace("own", "└ own", lead: "own"), workspace("c1", "└ c1", lead: "c2"),
            workspace("c2", "└ c2", lead: "c1"), workspace("plain", "plain", lead: "a"),
        ])
        #expect(leads == ["h1": "a", "h2": "m", "nested": "m", "plain": "a"])
    }

    @Test func declaredLeadNeedsNoMarkerAndListedBeforeStillNeedsOne() {
        var tagged = ConsoleWorkspace(id: "t", label: "reviewer")
        tagged.helperLead = .declared("a")
        let leads = WorkspaceHelperGrouping.leads(in: [
            ConsoleWorkspace(id: "a", label: "alpha"), tagged,
            ConsoleWorkspace(id: "p", label: "plain"), ConsoleWorkspace(id: "h", label: "└ helper"),
        ])
        #expect(leads == ["t": "a", "h": "p"])
    }

    @Test func pinnedMultiSessionWorkspaceFloatsAboveUnpinnedAndSurvivesSessionChurn() {
        let host = Host.fixture(name: "studio")
        let workspacePins = PinnedWorkspacesStore(defaults: InMemoryUserDefaults())
        let presentation = ConsoleListPresentationStore(defaults: InMemoryUserDefaults())

        let initial = [
            makeAgent(host: host, workspaceID: "w1", paneID: "w1:p1", status: .blocked),
            makeAgent(host: host, workspaceID: "w2", paneID: "w2:p1", status: .idle),
            makeAgent(host: host, workspaceID: "w2", paneID: "w2:p2", status: .idle),
        ]
        workspacePins.togglePin(hostID: host.id, primaryKey: "w2")

        let cards = ConsoleWorkspaceCard.cards(
            presentation.workspaceSections(hosts: [host], agents: initial, workspacePins: workspacePins))
        #expect(cards.map(\.primary.id.workspaceID) == ["w2", "w1"])

        let churned = [
            makeAgent(host: host, workspaceID: "w1", paneID: "w1:p1", status: .blocked),
            makeAgent(host: host, workspaceID: "w2", paneID: "w2:p3", status: .idle),
        ]
        let afterChurn = ConsoleWorkspaceCard.cards(
            presentation.workspaceSections(hosts: [host], agents: churned, workspacePins: workspacePins))
        #expect(afterChurn.map(\.primary.id.workspaceID) == ["w2", "w1"])
    }

    @Test func pinnedRepositoryCardMatchesClosedMainCheckoutAndWorktreeAlias() {
        let host = Host.fixture(name: "studio")
        let workspacePins = PinnedWorkspacesStore(defaults: InMemoryUserDefaults())
        let presentation = ConsoleListPresentationStore(defaults: InMemoryUserDefaults())
        let repoKey = PinnedWorkspacesStore.repositoryKey("/src/heeler/.git")
        let mainCheckout = RepositoryCheckout(
            repoKey: "/src/heeler/.git", repoName: "heeler", repoRoot: "/src/heeler",
            checkoutPath: "/src/heeler", isLinkedWorktree: false)
        let worktreeCheckout = RepositoryCheckout(
            repoKey: "/src/heeler/.git", repoName: "heeler", repoRoot: "/src/heeler",
            checkoutPath: "/wt/pin", isLinkedWorktree: true)

        workspacePins.togglePin(hostID: host.id, primaryKey: repoKey)

        let withMain = [
            makeAgent(host: host, workspaceID: "other", paneID: "other:p1", status: .blocked),
            makeAgent(host: host, workspaceID: "wM", paneID: "wM:p1", checkout: mainCheckout),
            makeAgent(host: host, workspaceID: "wA", paneID: "wA:p1", checkout: worktreeCheckout),
        ]
        let cardsWithMain = ConsoleWorkspaceCard.cards(
            presentation.workspaceSections(hosts: [host], agents: withMain, workspacePins: workspacePins))
        #expect(cardsWithMain.first?.primaryPinKey == repoKey)
        #expect(cardsWithMain.first?.isRepository == true)
        #expect(cardsWithMain.map(\.primaryPinKey) == [repoKey, "other"])

        let withoutMain = [
            makeAgent(host: host, workspaceID: "other", paneID: "other:p1", status: .blocked),
            makeAgent(host: host, workspaceID: "wA", paneID: "wA:p1", checkout: worktreeCheckout),
        ]
        let cardsWithoutMain = ConsoleWorkspaceCard.cards(
            presentation.workspaceSections(hosts: [host], agents: withoutMain, workspacePins: workspacePins))
        #expect(cardsWithoutMain.map(\.primaryPinKey) == [repoKey, "other"])
        #expect(cardsWithoutMain.first?.pinKeys.contains("wA") == true)
    }

    @Test func pinnedOfflineSavedWorkspaceOrdersAfterPinnedConnectedAndBeforeUnpinnedConnected() {
        let host = Host.fixture(name: "studio")
        let workspacePins = PinnedWorkspacesStore(defaults: InMemoryUserDefaults())
        let presentation = ConsoleListPresentationStore(defaults: InMemoryUserDefaults())

        let live = makeAgent(host: host, workspaceID: "live", paneID: "live:p1")
        let pinnedLive = makeAgent(host: host, workspaceID: "pinned-live", paneID: "pl:p1")
        let offline = makeAgent(host: host, workspaceID: "offline", paneID: "off:p1")
        let pinnedOffline = makeAgent(host: host, workspaceID: "pinned-offline", paneID: "po:p1")

        workspacePins.togglePin(hostID: host.id, primaryKey: "pinned-offline")
        workspacePins.togglePin(hostID: host.id, primaryKey: "pinned-live")

        let cards = ConsoleWorkspaceCard.cards(
            presentation.workspaceSections(
                hosts: [host],
                agents: [live, offline, pinnedOffline, pinnedLive],
                offlineSavedAgentIDs: [offline.id, pinnedOffline.id],
                workspacePins: workspacePins))
        #expect(cards.map(\.primary.id.workspaceID) == ["pinned-live", "pinned-offline", "live", "offline"])
    }

    @Test func togglingWorkspacePinClearsFrozenScrollRanksAndInvalidatesCache() async {
        let host = Host(address: "offline.invalid", username: "reader")
        let cache = VolatileChatTranscriptCache()
        let agentA = makeAgent(
            host: host, workspaceID: "w1", paneID: "w1:p1",
            session: AgentSessionInfo(agent: "codex", kind: .id, source: "herdr:codex", value: "12345678-1234-4234-8234-123456789abc"))
        let agentB = makeAgent(
            host: host, workspaceID: "w2", paneID: "w2:p1",
            session: AgentSessionInfo(agent: "codex", kind: .id, source: "herdr:codex", value: "22345678-1234-4234-8234-123456789abc"))
        await cache.saveAgentDirectory([ChatCachedAgent(agentA), ChatCachedAgent(agentB)], for: host)

        let workspacePins = PinnedWorkspacesStore(defaults: InMemoryUserDefaults())
        let console = ConsoleStore(workspacePins: workspacePins, chatCache: cache)
        defer { console.setHosts([]) }
        console.setHosts([host])
        await console.cachedChats.settled()

        let presentation = ConsoleListPresentationStore(defaults: InMemoryUserDefaults())
        let initial = presentation.workspaceCardsWithVisibleIDs(hosts: [host], console: console).cards
        #expect(initial.map(\.primary.id.workspaceID) == ["w1", "w2"])

        presentation.updateScrollOffsetFromTop(100)
        #expect(presentation.isOrderFrozen)

        console.toggleWorkspacePin(hostID: host.id, primaryKey: "w2")
        let afterPin = presentation.workspaceCardsWithVisibleIDs(hosts: [host], console: console).cards
        #expect(afterPin.map(\.primary.id.workspaceID) == ["w2", "w1"])
    }

    @Test(arguments: [false, true])
    func pinningWorkspaceWhileFrozenUsesCanonicalOrderForUnpinnedWorkspaces(useCardsAPI: Bool) async throws {
        let host = Host.fixture(name: "studio", address: "studio.example")
        let targetHostID = host.id
        let transport = ScriptedTransport(snapshot: .fixture(agents: [
            .fixture(paneID: "w1:p1", status: .idle, workspaceID: "w1"),
            .fixture(paneID: "w2:p1", status: .idle, workspaceID: "w2"),
            .fixture(paneID: "w3:p1", status: .idle, workspaceID: "w3"),
        ]))
        let reconnectPolicy = ReconnectPolicy(
            initialDelay: .milliseconds(10), multiplier: 2, maxDelay: .milliseconds(50))
        let workspacePins = PinnedWorkspacesStore(defaults: InMemoryUserDefaults())
        let console = ConsoleStore(
            snapshotRetryDelay: .milliseconds(10),
            pins: PinnedAgentsStore(defaults: InMemoryUserDefaults()),
            workspacePins: workspacePins,
            makeSession: { connectedHost, subscriptions in
                EventsSession(
                    subscriptions: subscriptions,
                    connect: {
                        guard connectedHost.id == targetHostID else {
                            throw TransportError.sshUnreachable(detail: "unscripted host")
                        }
                        return transport
                    },
                    reconnectPolicy: reconnectPolicy,
                    keepalive: nil)
            })
        defer { console.setHosts([]) }

        console.setHosts([host])
        await console.resume()
        try await waitUntil("all three idle agents should arrive") {
            console.chatDisplayAgents.count == 3
        }
        try await waitUntil("w2 pane subscription should be live") {
            let subscribed = await transport.capturedSubscriptions.last?
                .contains(.pane(.agentStatusChanged, paneID: "w2:p1")) == true
            let settled = await transport.snapshotFetchCount >= 2
            return subscribed && settled
        }

        let presentation = ConsoleListPresentationStore(defaults: InMemoryUserDefaults())
        func currentWorkspaceIDs() -> [String] {
            if useCardsAPI {
                return presentation.workspaceCardsWithVisibleIDs(hosts: [host], console: console)
                    .cards.map(\.primary.id.workspaceID)
            }
            return ConsoleWorkspaceCard.cards(
                presentation.workspaceSections(hosts: [host], console: console)
            ).map(\.primary.id.workspaceID)
        }

        #expect(currentWorkspaceIDs() == ["w1", "w2", "w3"])

        presentation.updateScrollOffsetFromTop(100)
        #expect(presentation.isOrderFrozen)

        await transport.setSnapshot(.fixture(agents: [
            .fixture(paneID: "w1:p1", status: .idle, workspaceID: "w1"),
            .fixture(paneID: "w2:p1", status: .blocked, workspaceID: "w2", revision: 2),
            .fixture(paneID: "w3:p1", status: .idle, workspaceID: "w3"),
        ]))
        #expect(await transport.emit(.agentStatusChanged(paneID: "w2:p1", status: .blocked)))
        try await waitUntil("w2 should become blocked and lead canonical order") {
            console.chatDisplayAgents.map(\.agent.workspaceID) == ["w2", "w1", "w3"]
                && console.chatDisplayAgents.first?.agent.status == .blocked
        }
        #expect(currentWorkspaceIDs() == ["w1", "w2", "w3"])

        console.toggleWorkspacePin(hostID: host.id, primaryKey: "w3")
        #expect(currentWorkspaceIDs() == ["w3", "w2", "w1"])
    }

    @Test func pinnedWorkspaceDownToOneAgentStillOffersHeader() throws {
        let host = Host.fixture(name: "studio")
        let workspacePins = PinnedWorkspacesStore(defaults: InMemoryUserDefaults())
        let presentation = ConsoleListPresentationStore(defaults: InMemoryUserDefaults())
        let agents = [
            makeAgent(host: host, workspaceID: "w1", paneID: "w1:p1", status: .idle),
            makeAgent(host: host, workspaceID: "w2", paneID: "w2:p1", status: .idle),
        ]

        let beforePin = ConsoleWorkspaceCard.cards(
            presentation.workspaceSections(hosts: [host], agents: agents, workspacePins: workspacePins))
        let unpinnedW2 = try #require(beforePin.first { $0.primary.id.workspaceID == "w2" })
        #expect(!unpinnedW2.isPinned)
        #expect(!unpinnedW2.rows.contains { if case .header = $0.row { true } else { false } })

        workspacePins.togglePin(hostID: host.id, primaryKey: "w2")
        let afterPin = ConsoleWorkspaceCard.cards(
            presentation.workspaceSections(hosts: [host], agents: agents, workspacePins: workspacePins))
        let pinnedW2 = try #require(afterPin.first { $0.primary.id.workspaceID == "w2" })
        #expect(afterPin.map(\.primary.id.workspaceID) == ["w2", "w1"])
        #expect(pinnedW2.isPinned)
        #expect(pinnedW2.rows.contains { if case .header = $0.row { true } else { false } })

        workspacePins.togglePin(hostID: host.id, primaryKey: pinnedW2.primaryPinKey, aliasKeys: pinnedW2.aliasPinKeys)
        let afterUnpin = ConsoleWorkspaceCard.cards(
            presentation.workspaceSections(hosts: [host], agents: agents, workspacePins: workspacePins))
        let restoredW2 = try #require(afterUnpin.first { $0.primary.id.workspaceID == "w2" })
        #expect(!restoredW2.isPinned)
        #expect(!restoredW2.rows.contains { if case .header = $0.row { true } else { false } })
    }

    @Test func pinningOneWorkspaceOfARepositoryDoesNotPinASeparateCard() throws {
        let host = Host.fixture(name: "studio")
        let workspacePins = PinnedWorkspacesStore(defaults: InMemoryUserDefaults())
        let presentation = ConsoleListPresentationStore(defaults: InMemoryUserDefaults())
        let checkoutA = RepositoryCheckout(
            repoKey: "/src/mono/.git", repoName: "mono", repoRoot: "/src/mono",
            checkoutPath: "/src/mono/a", isLinkedWorktree: false)
        let checkoutB = RepositoryCheckout(
            repoKey: "/src/mono/.git", repoName: "mono", repoRoot: "/src/mono",
            checkoutPath: "/src/mono/b", isLinkedWorktree: false)
        let agents = [
            makeAgent(host: host, workspaceID: "other", paneID: "other:p1", status: .blocked),
            makeAgent(host: host, workspaceID: "w1", paneID: "w1:p1", status: .idle, checkout: checkoutA),
            makeAgent(host: host, workspaceID: "w2", paneID: "w2:p1", status: .idle, checkout: checkoutB),
        ]

        let initial = ConsoleWorkspaceCard.cards(
            presentation.workspaceSections(hosts: [host], agents: agents, workspacePins: workspacePins))
        let cardW1 = try #require(initial.first { $0.primary.id.workspaceID == "w1" })
        let cardW2 = try #require(initial.first { $0.primary.id.workspaceID == "w2" })
        #expect(cardW1.primaryPinKey == "w1")
        #expect(cardW2.primaryPinKey == "w2")

        workspacePins.togglePin(hostID: host.id, primaryKey: cardW1.primaryPinKey, aliasKeys: cardW1.aliasPinKeys)
        let updated = ConsoleWorkspaceCard.cards(
            presentation.workspaceSections(hosts: [host], agents: agents, workspacePins: workspacePins))
        #expect(updated.map(\.primary.id.workspaceID) == ["w1", "other", "w2"])
        #expect(updated.first { $0.primary.id.workspaceID == "w1" }?.isPinned == true)
        #expect(updated.first { $0.primary.id.workspaceID == "w2" }?.isPinned == false)
    }

    @Test func pinningRepositoryCardWithLinkedWorktreeDoesNotPinSecondMainWorkspace() throws {
        let host = Host.fixture(name: "studio")
        let workspacePins = PinnedWorkspacesStore(defaults: InMemoryUserDefaults())
        let presentation = ConsoleListPresentationStore(defaults: InMemoryUserDefaults())
        let mainCheckout = RepositoryCheckout(
            repoKey: "/src/heeler/.git", repoName: "heeler", repoRoot: "/src/heeler",
            checkoutPath: "/src/heeler", isLinkedWorktree: false)
        let linkedCheckout = RepositoryCheckout(
            repoKey: "/src/heeler/.git", repoName: "heeler", repoRoot: "/src/heeler",
            checkoutPath: "/wt/pin", isLinkedWorktree: true)
        let agents = [
            makeAgent(host: host, workspaceID: "other", paneID: "other:p1", status: .blocked),
            makeAgent(host: host, workspaceID: "main1", paneID: "m1:p1", status: .idle, checkout: mainCheckout),
            makeAgent(host: host, workspaceID: "wt", paneID: "wt:p1", status: .idle, checkout: linkedCheckout),
            makeAgent(host: host, workspaceID: "main2", paneID: "m2:p1", status: .idle, checkout: mainCheckout),
        ]

        let initial = ConsoleWorkspaceCard.cards(
            presentation.workspaceSections(hosts: [host], agents: agents, workspacePins: workspacePins))
        let repoCard = try #require(initial.first { $0.primary.id.workspaceID == "main1" })
        let secondMain = try #require(initial.first { $0.primary.id.workspaceID == "main2" })
        #expect(repoCard.isRepository)
        #expect(repoCard.primaryPinKey == PinnedWorkspacesStore.repositoryKey("/src/heeler/.git"))
        #expect(!secondMain.isRepository)
        #expect(secondMain.primaryPinKey == "main2")

        workspacePins.togglePin(hostID: host.id, primaryKey: repoCard.primaryPinKey, aliasKeys: repoCard.aliasPinKeys)
        let updated = ConsoleWorkspaceCard.cards(
            presentation.workspaceSections(hosts: [host], agents: agents, workspacePins: workspacePins))
        #expect(updated.map(\.primary.id.workspaceID) == ["main1", "other", "main2"])
        #expect(updated.first { $0.primary.id.workspaceID == "main2" }?.isPinned == false)
    }

    @Test func mainCheckoutWithShellOnlyLinkedWorktreeSyncsPinsAcrossAgentsAndTerminals() throws {
        let host = Host.fixture(name: "studio")
        let workspacePins = PinnedWorkspacesStore(defaults: InMemoryUserDefaults())
        let presentation = ConsoleListPresentationStore(defaults: InMemoryUserDefaults())
        let mainCheckout = RepositoryCheckout(
            repoKey: "/src/heeler/.git", repoName: "heeler", repoRoot: "/src/heeler",
            checkoutPath: "/src/heeler", isLinkedWorktree: false)
        let linkedCheckout = RepositoryCheckout(
            repoKey: "/src/heeler/.git", repoName: "heeler", repoRoot: "/src/heeler",
            checkoutPath: "/src/heeler-feature", isLinkedWorktree: true)
        let repoKey = PinnedWorkspacesStore.repositoryKey("/src/heeler/.git")
        let agents = [
            makeAgent(host: host, workspaceID: "proj", paneID: "proj:p1", status: .blocked),
            makeAgent(host: host, workspaceID: "main", paneID: "main:p1", status: .idle, checkout: mainCheckout),
        ]
        let workspaces = [
            ConsoleWorkspace(id: "proj", label: "proj", order: 0),
            ConsoleWorkspace(id: "main", label: "main", order: 1, checkout: mainCheckout),
            ConsoleWorkspace(id: "wt", label: "wt", order: 2, checkout: linkedCheckout),
        ]
        let terminals = [
            ConsoleTerminal(
                hostID: host.id,
                hostName: host.displayName,
                pane: PaneInfo(
                    agentStatus: .unknown,
                    focused: false,
                    paneID: "wt:p1",
                    revision: 1,
                    tabID: "wt:t1",
                    terminalID: "term-wt:p1",
                    workspaceID: "wt",
                    cwd: "/src/heeler-feature"),
                workspaceLabel: "wt",
                tabLabel: "shell",
                workspaceOrder: 2,
                tabPosition: 0,
                snapshotOrder: 0,
                snapshotAgentKind: nil)
        ]

        func terminalGroups() -> [TerminalWorkspaceGroup] {
            TerminalListProjection(
                hosts: [host],
                terminals: terminals,
                workspacesByHost: [host.id: workspaces],
                agents: agents,
                hostStatuses: [host.id: .connected],
                hostStandingFailures: [:],
                hostsAwaitingSnapshot: [],
                hostSyncErrors: [:],
                pinnedWorkspaceRanks: workspacePins.ranksSnapshot()
            ).workspaces()
        }

        func agentCards() -> [ConsoleWorkspaceCard] {
            ConsoleWorkspaceCard.cards(
                presentation.workspaceSections(
                    hosts: [host], agents: agents, workspaces: [host.id: workspaces], workspacePins: workspacePins))
        }

        let terminalMain = try #require(terminalGroups().first { $0.workspaceID == "main" })
        #expect(terminalMain.pinKeys == [repoKey, "main"])
        workspacePins.togglePin(hostID: host.id, primaryKey: terminalMain.primaryPinKey, aliasKeys: terminalMain.aliasPinKeys)

        let pinnedAgents = agentCards()
        let agentMain = try #require(pinnedAgents.first { $0.primary.id.workspaceID == "main" })
        #expect(pinnedAgents.map(\.primary.id.workspaceID) == ["main", "proj"])
        #expect(!agentMain.isRepository)
        #expect(agentMain.isPinned)
        #expect(agentMain.pinKeys == [repoKey, "main"])
        #expect(agentMain.rows.contains { if case .header = $0.row { true } else { false } })

        workspacePins.togglePin(hostID: host.id, primaryKey: agentMain.primaryPinKey, aliasKeys: agentMain.aliasPinKeys)
        #expect(terminalGroups().allSatisfy { !$0.isPinned })
        #expect(agentCards().map(\.primary.id.workspaceID) == ["proj", "main"])
    }

    @Test func pinnedRepositoryCardKeepsPinWhenSearchOrStatusFilterHidesLinkedWorktree() throws {
        let host = Host.fixture(name: "studio")
        let workspacePins = PinnedWorkspacesStore(defaults: InMemoryUserDefaults())
        let presentation = ConsoleListPresentationStore(defaults: InMemoryUserDefaults())
        let mainCheckout = RepositoryCheckout(
            repoKey: "/src/heeler/.git", repoName: "heeler", repoRoot: "/src/heeler",
            checkoutPath: "/src/heeler", isLinkedWorktree: false)
        let linkedCheckout = RepositoryCheckout(
            repoKey: "/src/heeler/.git", repoName: "heeler", repoRoot: "/src/heeler",
            checkoutPath: "/wt/pin", isLinkedWorktree: true)
        let repoKey = PinnedWorkspacesStore.repositoryKey("/src/heeler/.git")
        let agents = [
            makeAgent(host: host, workspaceID: "main", paneID: "main:p1", status: .blocked, checkout: mainCheckout),
            makeAgent(host: host, workspaceID: "wt", paneID: "wt:p1", status: .idle, checkout: linkedCheckout),
            makeAgent(host: host, workspaceID: "main2", paneID: "main2:p1", status: .idle, checkout: mainCheckout),
        ]

        let initial = ConsoleWorkspaceCard.cards(
            presentation.workspaceSections(hosts: [host], agents: agents, workspacePins: workspacePins))
        let repoCard = try #require(initial.first { $0.primary.id.workspaceID == "main" })
        workspacePins.togglePin(hostID: host.id, primaryKey: repoCard.primaryPinKey, aliasKeys: repoCard.aliasPinKeys)

        let searchedMain = ConsoleWorkspaceCard.cards(
            presentation.workspaceSections(
                hosts: [host], agents: agents, searchQuery: "Task main:p1", workspacePins: workspacePins))
        let matchedMain = try #require(searchedMain.first)
        #expect(matchedMain.nested.isEmpty)
        #expect(matchedMain.isPinned)
        #expect(matchedMain.pinKeys == [repoKey, "main"])
        #expect(matchedMain.rows.contains { if case .header = $0.row { true } else { false } })

        let searchedSecondMain = ConsoleWorkspaceCard.cards(
            presentation.workspaceSections(
                hosts: [host], agents: agents, searchQuery: "Task main2:p1", workspacePins: workspacePins))
        let matchedSecondMain = try #require(searchedSecondMain.first)
        #expect(!matchedSecondMain.isPinned)
        #expect(matchedSecondMain.pinKeys == ["main2"])

        presentation.toggleStatusFilter(.blocked)
        let filteredMain = ConsoleWorkspaceCard.cards(
            presentation.workspaceSections(hosts: [host], agents: agents, workspacePins: workspacePins))
        #expect(filteredMain.first?.isPinned == true)
        #expect(filteredMain.first?.pinKeys == [repoKey, "main"])
        presentation.toggleStatusFilter(.blocked)

        workspacePins.togglePin(hostID: host.id, primaryKey: matchedMain.primaryPinKey, aliasKeys: matchedMain.aliasPinKeys)
        let afterUnpin = ConsoleWorkspaceCard.cards(
            presentation.workspaceSections(hosts: [host], agents: agents, workspacePins: workspacePins))
        #expect(afterUnpin.allSatisfy { !$0.isPinned })
    }

    @Test func twoMainCheckoutsChooseSameRepositoryOwnerAcrossAgentsAndTerminals() throws {
        let host = Host.fixture(name: "studio")
        let workspacePins = PinnedWorkspacesStore(defaults: InMemoryUserDefaults())
        let presentation = ConsoleListPresentationStore(defaults: InMemoryUserDefaults())
        let mainCheckout = RepositoryCheckout(
            repoKey: "/src/heeler/.git", repoName: "heeler", repoRoot: "/src/heeler",
            checkoutPath: "/src/heeler", isLinkedWorktree: false)
        let linkedCheckout = RepositoryCheckout(
            repoKey: "/src/heeler/.git", repoName: "heeler", repoRoot: "/src/heeler",
            checkoutPath: "/src/heeler-wt", isLinkedWorktree: true)
        let repoKey = PinnedWorkspacesStore.repositoryKey("/src/heeler/.git")
        let workspaces = [
            ConsoleWorkspace(id: "shells", label: "shells", order: 0, checkout: mainCheckout),
            ConsoleWorkspace(id: "wt", label: "wt", order: 1, checkout: linkedCheckout),
            ConsoleWorkspace(id: "agents", label: "agents", order: 2, checkout: mainCheckout),
        ]
        let agents = [
            makeAgent(host: host, workspaceID: "agents", paneID: "agents:p1", status: .blocked, checkout: mainCheckout),
            makeAgent(host: host, workspaceID: "wt", paneID: "wt:p1", status: .idle, checkout: linkedCheckout),
        ]
        let terminals = [
            ConsoleTerminal(
                hostID: host.id,
                hostName: host.displayName,
                pane: PaneInfo(
                    agentStatus: .unknown,
                    focused: false,
                    paneID: "shells:p1",
                    revision: 1,
                    tabID: "shells:t1",
                    terminalID: "term-shells:p1",
                    workspaceID: "shells",
                    cwd: "/src/heeler"),
                workspaceLabel: "shells",
                tabLabel: "shell",
                workspaceOrder: 0,
                tabPosition: 0,
                snapshotOrder: 0,
                snapshotAgentKind: nil),
            ConsoleTerminal(
                hostID: host.id,
                hostName: host.displayName,
                pane: PaneInfo(
                    agentStatus: .unknown,
                    focused: false,
                    paneID: "agents:p2",
                    revision: 1,
                    tabID: "agents:t2",
                    terminalID: "term-agents:p2",
                    workspaceID: "agents",
                    cwd: "/src/heeler"),
                workspaceLabel: "agents",
                tabLabel: "shell",
                workspaceOrder: 2,
                tabPosition: 0,
                snapshotOrder: 1,
                snapshotAgentKind: nil),
        ]

        func agentCards() -> [ConsoleWorkspaceCard] {
            ConsoleWorkspaceCard.cards(
                presentation.workspaceSections(
                    hosts: [host], agents: agents, workspaces: [host.id: workspaces], workspacePins: workspacePins))
        }

        func terminalGroups() -> [TerminalWorkspaceGroup] {
            TerminalListProjection(
                hosts: [host],
                terminals: terminals,
                workspacesByHost: [host.id: workspaces],
                agents: agents,
                hostStatuses: [host.id: .connected],
                hostStandingFailures: [:],
                hostsAwaitingSnapshot: [],
                hostSyncErrors: [:],
                pinnedWorkspaceRanks: workspacePins.ranksSnapshot()
            ).workspaces()
        }

        let initialAgents = agentCards()
        let repoCard = try #require(initialAgents.first { $0.primary.id.workspaceID == "shells" })
        let agentsCard = try #require(initialAgents.first { $0.primary.id.workspaceID == "agents" })
        #expect(repoCard.isRepository)
        #expect(repoCard.nested.map(\.id.workspaceID) == ["wt"])
        #expect(repoCard.primaryPinKey == repoKey)
        #expect(!agentsCard.isRepository)
        #expect(agentsCard.primaryPinKey == "agents")

        workspacePins.togglePin(hostID: host.id, primaryKey: agentsCard.primaryPinKey, aliasKeys: agentsCard.aliasPinKeys)
        let terminalsAfterPinningAgents = terminalGroups()
        #expect(terminalsAfterPinningAgents.first?.workspaceID == "agents")
        #expect(terminalsAfterPinningAgents.first { $0.workspaceID == "agents" }?.isPinned == true)
        #expect(terminalsAfterPinningAgents.first { $0.workspaceID == "shells" }?.isPinned == false)
        #expect(terminalsAfterPinningAgents.first { $0.workspaceID == "wt" }?.isPinned == false)

        workspacePins.togglePin(hostID: host.id, primaryKey: repoCard.primaryPinKey, aliasKeys: repoCard.aliasPinKeys)
        let terminalsAfterPinningRepo = terminalGroups()
        #expect(terminalsAfterPinningRepo.first { $0.workspaceID == "shells" }?.isPinned == true)
        #expect(terminalsAfterPinningRepo.first { $0.workspaceID == "wt" }?.isPinned == true)
        #expect(terminalsAfterPinningRepo.first { $0.workspaceID == "agents" }?.isPinned == true)
    }

    private func waitUntil(
        _ comment: Comment, timeout: Duration = .seconds(15),
        sourceLocation: SourceLocation = #_sourceLocation,
        condition: () async -> Bool
    ) async throws {
        var budget = PollBudget(timeout)
        while budget.hasTimeLeft {
            if await condition() { return }
            try await budget.nextPoll()
        }
        #expect(await condition(), comment, sourceLocation: sourceLocation)
    }
}
