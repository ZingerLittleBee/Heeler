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
