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

    @Test func workspaceScopeAndViewRestoreIndependentlyOfAgentGrouping() {
        let defaults = InMemoryUserDefaults()
        let presentation = ConsoleListPresentationStore(defaults: defaults)
        #expect(presentation.scope == .agents)
        #expect(presentation.workspaceMode == .byHost)
        #expect(presentation.mode == .flat)

        presentation.select(.byWorkspace)
        presentation.selectScope(.workspaces)
        presentation.selectWorkspaceMode(.allWorkspaces)

        let restored = ConsoleListPresentationStore(defaults: defaults)
        #expect(restored.scope == .workspaces)
        #expect(restored.workspaceMode == .allWorkspaces)
        #expect(restored.mode == .byWorkspace)

        restored.selectScope(.agents)
        restored.select(.grouped)
        #expect(ConsoleListPresentationStore(defaults: defaults).scope == .agents)
        #expect(ConsoleListPresentationStore(defaults: defaults).workspaceMode == .allWorkspaces)
        #expect(ConsoleListPresentationStore(defaults: defaults).mode == .grouped)
    }

    @Test func workspaceListRanksRepositoryByItsWorktreeAndKeepsEmptyRows() {
        let host = Host.fixture(name: "alpha", address: "alpha.example")
        let other = Host.fixture(name: "beta", address: "beta.example")
        let main = RepositoryCheckout(
            repoKey: "/src/app/.git", repoName: "app", repoRoot: "/src/app",
            checkoutPath: "/src/app", isLinkedWorktree: false)
        let worktree = RepositoryCheckout(
            repoKey: main.repoKey, repoName: main.repoName, repoRoot: main.repoRoot,
            checkoutPath: "/wt/edit", isLinkedWorktree: true)
        let projection = ConsoleWorkspaceListProjection(
            hosts: [host, other],
            agents: [
                makeAgent(host: host, workspaceID: "working", paneID: "working-1", status: .working),
                makeAgent(host: host, workspaceID: "edit", paneID: "edit-1", status: .blocked),
                makeAgent(host: other, workspaceID: "done", paneID: "done-1", status: .done),
            ],
            terminals: [],
            workspacesByHost: [
                host.id: [
                    .init(id: "empty", label: "Empty", order: 0),
                    .init(id: "working", label: "Working", order: 1),
                    .init(id: "edit", label: "Edit", order: 2, checkout: worktree),
                    .init(id: "main", label: "Main", order: 3, checkout: main),
                ],
                other.id: [
                    .init(id: "pinned", label: "Pinned", order: 0),
                    .init(id: "done", label: "Done", order: 1),
                ],
            ],
            pinnedWorkspaceRanks: [other.id: ["pinned": 0]])

        let rows = projection.workspaces()
        #expect(rows.map(\.workspaceID) == ["pinned", "main", "edit", "done", "working", "empty"])
        #expect(rows.first?.isPinned == true)
        let root = projection.workspace(.init(hostID: host.id, workspaceID: "main"))
        let child = projection.workspace(.init(hostID: host.id, workspaceID: "edit"))
        #expect(child?.parentID == root?.id)
        #expect(root?.agents.isEmpty == true)
        #expect(child?.agents.map(\.agent.paneID) == ["edit-1"])
        #expect(root?.pinKeys == [PinnedWorkspacesStore.repositoryKey(main.repoKey), "main", "edit"])
        #expect(child?.pinKeys == root?.pinKeys)
        #expect(projection.hostGroups().map { $0.workspaces.map(\.workspaceID) }
            == [["main", "edit", "working", "empty"], ["pinned", "done"]])
        #expect(projection.showsHostHeaders())
        #expect(!projection.showsHostHeaders(filteredHostIDs: [host.id]))
    }

    @Test func workspaceRowsUseTheServerDisplayName() {
        var core = Host(name: "Studio Mac", address: "studio.example", username: "dev", serverKind: .herdrCore)
        var tmux = Host(name: "Studio Mac", address: "studio.example", username: "dev", serverKind: .tmux)
        let studioWorkspace = ConsoleWorkspace(id: "app", label: "App")
        let single = ConsoleWorkspaceListProjection(
            hosts: [core], agents: [], terminals: [], workspacesByHost: [core.id: [studioWorkspace]])
        #expect(single.workspaces().map(\.hostName) == ["Studio Mac"])

        let labels = HostMachine.serverLabels(for: [core, tmux])
        core.serverLabel = labels[core.id]
        tmux.serverLabel = labels[tmux.id]
        let multiple = ConsoleWorkspaceListProjection(
            hosts: [core, tmux], agents: [], terminals: [],
            workspacesByHost: [core.id: [studioWorkspace], tmux.id: [studioWorkspace]])
        #expect(Set(multiple.workspaces().map(\.hostName)) == ["Studio Mac · Herdr Core", "Studio Mac · Tmux"])
    }

    @Test func workspaceFiltersKeepWholeRowsAndNeverMixSameWorkspaceIDAcrossHosts() {
        let alpha = Host.fixture(name: "alpha", address: "alpha.example")
        let beta = Host.fixture(name: "beta", address: "beta.example")
        let projection = ConsoleWorkspaceListProjection(
            hosts: [alpha, beta],
            agents: [
                makeAgent(host: alpha, workspaceID: "shared", paneID: "needle", status: .working),
                makeAgent(host: alpha, workspaceID: "shared", paneID: "blocked-1", status: .blocked),
                makeAgent(host: alpha, workspaceID: "shared", paneID: "blocked-2", status: .blocked),
                makeAgent(host: alpha, workspaceID: "shared", paneID: "error", status: .error),
                makeAgent(host: beta, workspaceID: "shared", paneID: "needle", status: .working),
            ],
            terminals: [
                workspaceTerminal(host: alpha, workspaceID: "shared", paneID: "needle", agent: true),
                workspaceTerminal(host: alpha, workspaceID: "shared", paneID: "shell-alpha"),
                workspaceTerminal(host: alpha, workspaceID: "shell-only", paneID: "shell-other"),
                workspaceTerminal(host: beta, workspaceID: "shared", paneID: "shell-beta"),
            ],
            workspacesByHost: [
                alpha.id: [
                    .init(id: "shared", label: "Client Work"),
                    .init(id: "shell-only", label: "Playground"),
                ],
                beta.id: [.init(id: "shared", label: "Server Work")],
            ])

        let id = ConsoleWorkspaceListItem.ID(hostID: alpha.id, workspaceID: "shared")
        let matches = projection.workspaces(searchQuery: "  NEEDLE ", statusFilter: [.blocked])
        #expect(matches.map(\.id) == [id])
        #expect(matches.first?.agents.map(\.agent.paneID) == ["needle", "blocked-1", "blocked-2", "error"])
        #expect(matches.first?.statusCounts.blocked == 2)
        #expect(matches.first?.terminals.map(\.paneID) == ["shell-alpha"])
        #expect(projection.workspaces(filteredHostIDs: [beta.id], statusFilter: [.blocked]).isEmpty)
        #expect(projection.workspaces(searchQuery: "Playground").first?.terminals.map(\.paneID) == ["shell-other"])
        #expect(projection.workspace(.init(hostID: beta.id, workspaceID: "shared"))?.terminals.map(\.paneID)
            == ["shell-beta"])
        #expect(projection.workspace(id) == matches.first)
    }

    @Test func workspaceIconsUseTheLeadingEmojiOrLetterAndKeepTheirColorAcrossReordering() {
        let host = Host.fixture(name: "alpha", address: "alpha.example")
        let first = ConsoleWorkspace(id: "one", label: "  éclair")
        let second = ConsoleWorkspace(id: "two", label: "🧑🏽‍💻 Tools")
        func glyphs(_ workspaces: [ConsoleWorkspace]) -> [ConsoleWorkspaceListItem] {
            ConsoleWorkspaceListProjection(
                hosts: [host], agents: [], terminals: [], workspacesByHost: [host.id: workspaces]
            ).workspaces()
        }
        let before = glyphs([first, second])
        let after = glyphs([second, first])
        #expect(before.map(\.iconGlyph) == ["É", "🧑🏽‍💻"])
        #expect(after.map(\.iconGlyph) == ["🧑🏽‍💻", "É"])
        #expect(before.map(\.iconColor) == Array(after.map(\.iconColor).reversed()))
        let palette: Set<UInt32> = [0x1B8A7E, 0xC8653A, 0x3F74D9, 0x7461E0, 0x2F8F55, 0xC24F84]
        #expect(before.allSatisfy { palette.contains($0.iconColor) })
    }

    @Test func workspaceHostGroupKeepsAnUnavailableHostWithNoInventory() {
        let host = Host.fixture(name: "alpha", address: "alpha.example")
        let status = EventsSessionStatus.failed(.sshUnreachable(detail: "Offline"))
        let issue = ConsoleHostStatusPresentation(host: host, status: status, syncError: nil)
        let projection = ConsoleWorkspaceListProjection(
            hosts: [host], agents: [], terminals: [], workspacesByHost: [:],
            serverStates: [
                host.id: .init(hostID: host.id, connectionStatus: status, isAwaitingSnapshot: false, issue: issue)
            ])

        #expect(projection.hostGroups().first?.host.issues.map(\.condition) == [.cannotConnect])
        #expect(projection.hostGroups().first?.workspaces.isEmpty == true)
        #expect(!projection.showsHostHeaders())
        #expect(projection.hostGroups(searchQuery: "missing").isEmpty)
    }

    private func workspaceTerminal(
        host: Host, workspaceID: String, paneID: String, agent: Bool = false
    ) -> ConsoleTerminal {
        ConsoleTerminal(
            hostID: host.id, hostName: host.hostName,
            pane: PaneInfo(
                agentStatus: .unknown, focused: false, paneID: paneID, revision: 1,
                tabID: "\(workspaceID):t1", terminalID: "term-\(paneID)", workspaceID: workspaceID),
            workspaceLabel: nil, tabLabel: nil, workspaceOrder: 0, tabPosition: 0,
            snapshotOrder: 0, snapshotAgentKind: agent ? "codex" : nil)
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
