import Foundation
import Testing

import HeelerCore
import HeelerChatCore
import HeelerTransport
import HeelerDomain
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport
import HeelerTransportTestSupport
import HeelerDomainTestSupport
import HeelerExtensionCore

@MainActor
@Suite("Console cached Chat entry points")
struct ConsoleChatCacheTests {
    private static let sessionA = "12345678-1234-4234-8234-123456789abc"
    private static let sessionB = "22345678-1234-4234-8234-123456789abc"

    @Test func coldOfflineConsoleOpensSavedChatWithoutPublishingLiveInventory() async throws {
        let host = Host(address: "offline.invalid", username: "reader")
        let cache = VolatileChatTranscriptCache()
        let agent = Self.agent(host: host, session: Self.sessionA)
        await cache.saveAgentDirectory([ChatCachedAgent(agent)], for: host)
        let reference = try #require(Self.reference(agent))
        let entry = ChatEntry(id: ChatEntryID("saved"), sourceOffset: 10,
                              content: .assistant(ChatAssistantMessage(text: "Saved before disconnect.")))
        await cache.save(ChatCacheDocument(
            key: ChatCacheKey(hostID: host.id, socketLocation: host.socketLocation, reference: reference),
            adapterRevision: CodexRolloutReducer.revision, transcriptPath: "/tmp/transcript.jsonl", head: Data(),
            coverageStart: 0, coverageEnd: 20, reachedStart: true, title: nil, entries: [entry], savedAt: Date()))
        let console = ConsoleStore(chatCache: cache)
        defer { console.setHosts([]) }
        console.setHosts([host])
        let composer = console.composerStore(for: agent)
        composer.replaceDraft(with: "Keep this lime draft while connecting.")
        await console.cachedChats.settled()
        #expect(console.agents.isEmpty)
        let displayed = try #require(console.chatDisplayAgents.first)
        #expect(displayed.id == agent.id)
        #expect(displayed.agent.status == .unknown)
        #expect(console.chatProgram(for: displayed) == .codex)
        let chat = try #require(console.chatStore(for: displayed, program: .codex))
        await chat.step()
        #expect(chat.conversation.transcript.entries == [entry])
        #expect(console.savedChatEntries[agent.id]?.text == "Connecting…")
        let status = ChatStatusLine.current(
            hostStatus: console.hostStatuses[host.id], conversation: chat.conversation,
            hasPendingEchoes: false)
        #expect(status == nil)
        #expect(console.connectionRecoveryTitle(for: host.id) == "Reconnecting…")
        #expect(console.composerStore(for: displayed) === composer)
        #expect(composer.draft == "Keep this lime draft while connecting.")
        #expect(console.agents.isEmpty)
    }

    @Test func coldOfflineSavedChatIsListedByWorkspace() async throws {
        let host = Host(address: "offline.invalid", username: "reader")
        let cache = VolatileChatTranscriptCache()
        let agent = Self.agent(host: host, session: Self.sessionA)
        await cache.saveAgentDirectory([ChatCachedAgent(agent)], for: host)
        let console = ConsoleStore(chatCache: cache)
        defer { console.setHosts([]) }
        console.setHosts([host])
        await console.cachedChats.settled()
        let defaults = InMemoryUserDefaults()
        let presentation = ConsoleListPresentationStore(defaults: defaults)

        let sections = presentation.workspaceSections(hosts: [host], console: console)

        #expect(console.agents.isEmpty)
        #expect(sections.map(\.id.workspaceID) == ["w1"])
        #expect(sections.flatMap(\.agents).map(\.id) == [agent.id])
    }

    /// Chat saves only some of a repository's Agents: here neither the main
    /// checkout's nor one worktree's, whose Agents reported no session.
    @Test func coldOfflineSavedChatsKeepTheCardsTheLiveAgentsHad() async throws {
        let host = Host(address: "offline.invalid", username: "reader")
        let cache = VolatileChatTranscriptCache()
        func checkout(_ path: String, linked: Bool) -> RepositoryCheckout {
            RepositoryCheckout(
                repoKey: "/src/heeler/.git", repoName: "heeler", repoRoot: "/src/heeler",
                checkoutPath: path, isLinkedWorktree: linked)
        }
        let live = [
            Self.agent(host: host, session: nil, terminalID: "t0", workspaceID: "wM", paneID: "wM:p1",
                       label: "heeler", checkout: checkout("/src/heeler", linked: false)),
            Self.agent(host: host, session: Self.sessionA, terminalID: "t1", workspaceID: "wA", paneID: "wA:p1",
                       label: "fix-inset", checkout: checkout("/wt/fix-inset", linked: true)),
            Self.agent(host: host, session: Self.sessionB, terminalID: "t2", workspaceID: "wB", paneID: "wB:p1",
                       label: "nest", checkout: checkout("/wt/nest", linked: true)),
            Self.agent(host: host, session: nil, terminalID: "t3", workspaceID: "wC", paneID: "wC:p1",
                       label: "docs", checkout: checkout("/wt/docs", linked: true)),
        ]
        let directory = ConsoleChatCache(cache: cache)
        directory.setHosts([host])
        await directory.settled()
        directory.observe(live, on: host)
        await directory.settled()
        let defaults = InMemoryUserDefaults()
        let presentation = ConsoleListPresentationStore(defaults: defaults)
        let liveSections = presentation.workspaceSections(hosts: [host], agents: live)

        let console = ConsoleStore(chatCache: cache)
        defer { console.setHosts([]) }
        console.setHosts([host])
        await console.cachedChats.settled()
        let sections = presentation.workspaceSections(hosts: [host], console: console)

        #expect(console.agents.isEmpty)
        #expect(Set(console.chatDisplayAgents.map(\.id)) == [live[1].id, live[2].id])
        func shape(_ sections: [ConsoleWorkspaceSection]) -> [String: String] {
            Dictionary(uniqueKeysWithValues: sections.map { ($0.id.workspaceID, $0.parentID?.workspaceID ?? "") })
        }
        #expect(shape(sections) == ["wM": "", "wA": "wM", "wB": "wM", "wC": "wM"])
        #expect(shape(sections) == shape(liveSections))
        let card = try #require(ConsoleWorkspaceCard.cards(sections).first)
        #expect(card.isRepository)
        #expect(card.primary.checkout?.repoName == "heeler")
        #expect(card.primary.pathText == "/src/heeler")
        #expect(Set(card.visibleAgentIDs) == [live[1].id, live[2].id])
    }

    @Test(arguments: [false, true])
    func coldOfflineHelpersKeepTheirLeads(declared: Bool) async throws {
        let host = Host(address: "offline.invalid", username: "reader")
        let cache = VolatileChatTranscriptCache()
        let labels = declared
            ? ["alpha", "mike", "zulu", "└ a-one", "└ m-one"]
            : ["alpha", "└ a-one", "mike", "└ m-one", "zulu"]
        let workspaces = labels.enumerated().map { order, label in
            var workspace = ConsoleWorkspace(id: label, label: label, order: order)
            if declared {
                workspace.helperLead = .declared(["└ a-one": "alpha", "└ m-one": "mike"][label] ?? "")
            }
            return workspace
        }
        let live = labels.enumerated().map { index, label in
            Self.agent(
                host: host, session: "\(index)2345678-1234-4234-8234-123456789abc", terminalID: "t\(index)",
                workspaceID: label, paneID: "p\(index)", label: label)
        }
        let directory = ConsoleChatCache(cache: cache)
        directory.setHosts([host])
        await directory.settled()
        directory.observe(live, workspaces: workspaces, on: host)
        await directory.settled()
        directory.observe(live, on: host)
        await directory.settled()

        let console = ConsoleStore(chatCache: cache)
        defer { console.setHosts([]) }
        console.setHosts([host])
        await console.cachedChats.settled()
        let presentation = ConsoleListPresentationStore(defaults: InMemoryUserDefaults())
        let cards = ConsoleWorkspaceCard.cards(presentation.workspaceSections(hosts: [host], console: console))

        #expect(console.agents.isEmpty)
        #expect(
            cards.map { [$0.primary.id.workspaceID] + $0.helpers.map(\.primary.id.workspaceID) }
                == [["alpha", "└ a-one"], ["mike", "└ m-one"], ["zulu"]])
    }

    @Test func offlineHelpersKeepTheirLeadsAfterConfirmationsAndSeveralDrops() async throws {
        let host = Host(address: "offline.invalid", username: "reader")
        let cache = VolatileChatTranscriptCache()
        let labels = ["alpha", "└ a-one", "mike", "└ m-one", "zulu"]
        let workspaces = labels.enumerated().map { order, label in
            ConsoleWorkspace(id: label, label: label, order: order)
        }
        let live = labels.enumerated().map { index, label in
            Self.agent(
                host: host, session: "\(index)2345678-1234-4234-8234-123456789abc", terminalID: "t\(index)",
                workspaceID: label, paneID: "p\(index)", label: label)
        }
        let directory = ConsoleChatCache(cache: cache)
        directory.setHosts([host])
        await directory.settled()
        for _ in 0..<3 {
            directory.observe(live, workspaces: workspaces, on: host)
            await directory.settled()
            for agent in live {
                directory.confirm(agent.agent, for: agent, on: host)
                await directory.settled()
            }
            directory.observe(live, on: host)
            await directory.settled()
        }

        let console = ConsoleStore(chatCache: cache)
        defer { console.setHosts([]) }
        console.setHosts([host])
        await console.cachedChats.settled()
        let presentation = ConsoleListPresentationStore(defaults: InMemoryUserDefaults())
        let cards = ConsoleWorkspaceCard.cards(presentation.workspaceSections(hosts: [host], console: console))

        #expect(
            cards.map { [$0.primary.id.workspaceID] + $0.helpers.map(\.primary.id.workspaceID) }
                == [["alpha", "└ a-one"], ["mike", "└ m-one"], ["zulu"]])
    }

    @Test func aPaneFirstSavedByItsSessionConfirmationKeepsItsLead() async {
        let host = Host(address: "offline.invalid", username: "reader")
        let labels = ["alpha", "└ a-one", "mike", "└ m-one"]
        let workspaces = labels.enumerated().map { order, label in
            ConsoleWorkspace(id: label, label: label, order: order)
        }
        func row(_ index: Int, session: String?) -> ConsoleAgent {
            Self.agent(
                host: host, session: session, terminalID: "t\(index)", workspaceID: labels[index],
                paneID: "p\(index)", label: labels[index])
        }
        let directory = ConsoleChatCache(cache: VolatileChatTranscriptCache())
        directory.setHosts([host])
        await directory.settled()
        directory.observe(labels.indices.map { row($0, session: nil) }, workspaces: workspaces, on: host)
        await directory.settled()

        for index in labels.indices {
            let session = "\(index)2345678-1234-4234-8234-123456789abc"
            directory.confirm(row(index, session: session).agent, for: row(index, session: nil), on: host)
        }
        await directory.settled()

        let saved = directory.agents(on: host)
        #expect(saved.map(\.savedHelperLead) == [nil, "alpha", nil, "mike"])
        #expect(saved.map(\.savedWorkspaceOrder) == [0, 1, 2, 3])
    }

    @Test func aRecordedBranchSurvivesRelaunchAndTheNextSnapshot() async {
        let host = Host(address: "host", username: "reader")
        let cache = VolatileChatTranscriptCache()
        let checkout = RepositoryCheckout(
            repoKey: "/src/heeler/.git", repoName: "heeler", repoRoot: "/src/heeler",
            checkoutPath: "/src/heeler", isLinkedWorktree: false)
        let live = Self.agent(
            host: host, session: Self.sessionA, workspaceID: "wM", paneID: "wM:p1", label: "heeler",
            checkout: checkout)
        let directory = ConsoleChatCache(cache: cache)
        directory.setHosts([host])
        await directory.settled()
        directory.observe([live], on: host)
        directory.record(.named("release/1.4"), atCheckoutPath: "/src/heeler", on: host)
        directory.record(.named("elsewhere"), atCheckoutPath: "/src/other", on: host)
        await directory.settled()

        let relaunched = ConsoleChatCache(cache: cache)
        relaunched.setHosts([host])
        await relaunched.settled()
        #expect(relaunched.structure(on: host).map(\.branch) == [.named("release/1.4")])
        relaunched.observe([live], on: host)
        #expect(relaunched.structure(on: host).map(\.branch) == [.named("release/1.4")])
        await relaunched.settled()

        // A read that lands during the disk read waits for it.
        let restoring = ConsoleChatCache(cache: cache)
        restoring.setHosts([host])
        restoring.record(.detached, atCheckoutPath: "/src/heeler", on: host)
        await restoring.settled()
        #expect(restoring.structure(on: host).map(\.branch) == [.detached])
        #expect(await cache.loadAgentDirectory(for: host).workspaces.map(\.branch) == [.detached])
    }

    /// The Agent here is not a Chat entry: the structure and its branches
    /// are kept for every Host the list reads Changes on.
    @Test func aRowsChangesReadSavesItsCheckoutsBranchForTheNextLaunch() async throws {
        let host = Host.fixture()
        let read = try ChangesStoreTests.read(GitProbeRecordings.hostile)
        let path = String(decoding: read.changes.checkout.topLevel, as: UTF8.self)
        let wireAgent = AgentInfo.fixture(paneID: "w1:p1", workspaceID: "w1")
        let transport = ScriptedTransport(snapshot: .fixture(
            agents: [wireAgent],
            workspaces: [.fixture(workspaceID: "w1", label: "app", repoName: "app", checkoutPath: path)]))
        await transport.scriptChangesReads([.success(read)])
        let cache = VolatileChatTranscriptCache()
        let console = ConsoleStore(snapshotRetryDelay: .milliseconds(10), chatCache: cache) { _, subscriptions in
            EventsSession(subscriptions: subscriptions, connect: { transport }, keepalive: nil)
        }
        console.setHosts([host])
        defer { console.setHosts([]) }
        await console.resume()
        let agentID = ConsoleAgent.ID(hostID: host.id, paneID: wireAgent.paneID)
        try await Self.waitUntil {
            console.agents.contains { $0.id == agentID }
                && console.cachedChats.structure(on: host).map(\.checkout.checkoutPath) == [path]
        }
        let agent = try #require(console.agents.first { $0.id == agentID })
        #expect(console.savedBranch(on: host.id, atCheckoutPath: path) == nil)

        console.rowChanges.rowAppeared(agent)
        defer { console.rowChanges.rowDisappeared(agent.id) }
        try await Self.waitUntil { console.savedBranch(on: host.id, atCheckoutPath: path) != nil }
        await console.cachedChats.settled()

        #expect(read.changes.head.branch == .named("main"))
        #expect(console.savedBranch(on: host.id, atCheckoutPath: path) == .named("main"))
        #expect(await cache.loadAgentDirectory(for: host).workspaces.map(\.branch) == [.named("main")])
    }

    @Test func coldOfflineSavedChatsKeepPluginLayoutSortAndAllRowFieldsBeforeAndAfterConnecting() async throws {
        let host = Host.fixture(name: "Studio Mac")
        let cache = VolatileChatTranscriptCache()
        let sidebarData = Data(
            #"""
            {
              "v": 1,
              "agent_panel_sort": "spaces",
              "sidebar": {
                "agents": {
                  "row_gap": 1,
                  "rows": [
                    [{"token": "terminal_title_stripped"}],
                    [{"token": "$branch", "dim": true}, {"token": "terminal_title"}, {"token": "pane"}]
                  ]
                }
              }
            }
            """#.utf8)
        let firstWire = AgentInfo(
            agentStatus: .idle, focused: false, paneID: "w1:p2", revision: 1,
            tabID: "w1:t1", terminalID: "term-2", workspaceID: "w1", agent: "claude",
            agentSession: AgentSessionInfo(
                agent: "claude", kind: .id, source: "herdr:claude", value: Self.sessionA),
            cwd: "/Users/dev/work/heeler",
            terminalTitle: "◑ Cache row layout fields",
            terminalTitleStripped: "Cache row layout fields",
            title: "Main pane",
            tokens: ["branch": "feat/cache-fields"])
        let secondWire = AgentInfo(
            agentStatus: .working, focused: false, paneID: "w1:p1", revision: 2,
            tabID: "w1:t2", terminalID: "term-1", workspaceID: "w1", agent: "codex",
            agentSession: AgentSessionInfo(
                agent: "codex", kind: .id, source: "herdr:codex", value: Self.sessionB),
            cwd: "/Users/dev/work/heeler",
            terminalTitle: "◐ Audit sidebar snapshot",
            terminalTitleStripped: "Audit sidebar snapshot",
            title: "Review pane",
            tokens: ["branch": "feat/sidebar"])
        let snapshot = SessionSnapshot.fixture(
            agents: [firstWire, secondWire],
            workspaces: [.fixture(workspaceID: "w1", label: "heeler")])
        let liveTransport = ScriptedTransport(snapshot: snapshot)
        await liveTransport.setSidebarLayout(sidebarData)

        let firstLaunch = ConsoleStore(snapshotRetryDelay: .milliseconds(10), chatCache: cache) {
            _, subscriptions in
            EventsSession(subscriptions: subscriptions, connect: { liveTransport }, keepalive: nil)
        }
        firstLaunch.setHosts([host])
        await firstLaunch.resume()
        try await Self.waitUntil {
            firstLaunch.agents.count == 2
                && firstLaunch.sidebarSnapshots.snapshot(for: host.id) != nil
                && firstLaunch.cachedChats.agents(on: host).count == 2
                && firstLaunch.cachedChats.sidebarSnapshot(on: host) != nil
        }
        await firstLaunch.cachedChats.settled()
        let liveLayout = firstLaunch.rowLayout(for: host.id)
        let liveOrder = firstLaunch.agents.map(\.id)
        let liveCards = firstLaunch.agents.map {
            AgentCardPresentation(agent: $0, layout: liveLayout, leadsWithMark: true)
        }
        await firstLaunch.suspend()

        let reachability = HostReachability()
        let secondTransport = ScriptedTransport(snapshot: snapshot)
        await secondTransport.setSidebarLayout(sidebarData)
        let sidebarGate = ScriptedTransportCallGate()
        await secondTransport.gateNextSidebarLayoutRead(sidebarGate)
        let relaunched = ConsoleStore(snapshotRetryDelay: .milliseconds(10), chatCache: cache) {
            _, subscriptions in
            EventsSession(
                subscriptions: subscriptions,
                connect: { try await reachability.connect(secondTransport) },
                reconnectPolicy: ReconnectPolicy(
                    initialDelay: .milliseconds(10), multiplier: 1, maxDelay: .milliseconds(20)),
                keepalive: nil)
        }
        defer { relaunched.setHosts([]) }
        relaunched.setHosts([host])
        await relaunched.resume()
        await relaunched.cachedChats.settled()

        #expect(
            liveOrder == [
                ConsoleAgent.ID(hostID: host.id, paneID: "w1:p1"),
                ConsoleAgent.ID(hostID: host.id, paneID: "w1:p2"),
            ])
        let cachedLayout = relaunched.rowLayout(for: host.id)
        #expect(cachedLayout == liveLayout)
        #expect(cachedLayout.rowGap == 1)
        #expect(relaunched.chatDisplayAgents.map(\.id) == liveOrder)
        let cachedCards = relaunched.chatDisplayAgents.map {
            AgentCardPresentation(agent: $0, layout: cachedLayout, leadsWithMark: true)
        }
        #expect(cachedCards == liveCards)
        #expect(cachedCards.first?.headline == "Audit sidebar snapshot")
        #expect(
            cachedCards.first?.additionalRows == [
                "feat/sidebar · ◐ Audit sidebar snapshot · Review pane",
            ])
        #expect(cachedCards.last?.headline == "Cache row layout fields")
        #expect(
            cachedCards.last?.additionalRows == [
                "feat/cache-fields · ◑ Cache row layout fields · Main pane",
            ])

        // Session snapshot lands while sidebar.json is still loading: layout does not revert.
        await reachability.comeOnline()
        await sidebarGate.waitForEntry()
        #expect(relaunched.agents.map(\.id) == liveOrder)
        #expect(relaunched.rowLayout(for: host.id) == liveLayout)
        await sidebarGate.open()
        try await Self.waitUntil { relaunched.sidebarSnapshots.snapshot(for: host.id) != nil }
        #expect(relaunched.rowLayout(for: host.id) == liveLayout)

        // Removing sidebar.json on the Host clears the cached snapshot once read.
        await secondTransport.setSidebarLayout(nil)
        await relaunched.refreshSidebarLayouts()
        await relaunched.cachedChats.settled()
        #expect(relaunched.rowLayout(for: host.id) == .consoleDefault)
        #expect(relaunched.cachedChats.sidebarSnapshot(on: host) == nil)
    }

    @Test func coldOfflineSavedChatReadsAsItsHostsHeader() async throws {
        let host = Host(address: "offline.invalid", username: "reader")
        let cache = VolatileChatTranscriptCache()
        let agent = Self.agent(host: host, session: Self.sessionA)
        await cache.saveAgentDirectory([ChatCachedAgent(agent)], for: host)
        let console = ConsoleStore(chatCache: cache)
        defer { console.setHosts([]) }
        console.setHosts([host])
        await console.cachedChats.settled()
        let defaults = InMemoryUserDefaults()
        let presentation = ConsoleListPresentationStore(defaults: defaults)

        let section = try #require(presentation.sections(hosts: [host], console: console).first)
        let readiness = try #require(console.savedChatEntries[agent.id])

        #expect(console.savedChatEntries.count == 1)
        #expect(readiness == ConsoleHostSectionHeaderPresentation(section: section).readiness)
        #expect(readiness.tone != .connected)
    }

    @Test func liveAgentWithoutSessionOpensItsExactSavedConversation() async throws {
        let host = Host(address: "offline.invalid", username: "reader")
        let cache = VolatileChatTranscriptCache()
        let saved = Self.agent(host: host, session: Self.sessionA)
        await cache.saveAgentDirectory([ChatCachedAgent(saved)], for: host)
        let entry = try await Self.saveTranscript(for: saved, on: host, in: cache)
        let console = ConsoleStore(chatCache: cache)
        console.setHosts([host])
        await console.cachedChats.settled()
        let live = Self.agent(host: host, session: nil)
        console.cachedChats.observe([live], on: host)
        let chat = try #require(console.chatStore(for: live, program: .codex))

        await chat.step()

        #expect(chat.conversation.transcript.entries == [entry])
        #expect(chat.conversation.isFromCache)
        #expect(chat.conversation.phase == .unavailable(.noSession(.codex)))
        #expect(console.agents.isEmpty)
        console.setHosts([])
    }

    @Test func liveMissingBindingWaitsForTheColdDirectoryInsteadOfErasingIt() async throws {
        let host = Host(address: "offline.invalid", username: "reader")
        let cache = DirectoryGateCache()
        let saved = Self.agent(host: host, session: Self.sessionA)
        await cache.saveAgentDirectory([ChatCachedAgent(saved)], for: host)
        let entry = try await Self.saveTranscript(for: saved, on: host, in: cache)
        let console = ConsoleStore(
            chatCache: cache,
            makeProjection: { OfflinePOSIXProjection(host: $0) })
        console.setHosts([host])
        await console.resolveHostPlatform(host.id)
        try await Self.waitUntil { await cache.isWaiting }
        let live = Self.agent(host: host, session: nil)
        console.cachedChats.observe([live], on: host)
        console.cachedChats.confirm(live.agent, for: live, on: host)
        let chat = try #require(console.chatStore(for: live, program: .codex))
        let step = Task { await chat.step() }

        await cache.release()
        await step.value
        await console.cachedChats.settled()

        #expect(chat.conversation.transcript.entries == [entry])
        #expect(chat.conversation.phase == .unavailable(.noSession(.codex)))
        #expect(chat.conversation.isFromCache)
        #expect(await cache.loadAgentDirectory(for: host).agents.first?.agentSession?.value == Self.sessionA)
        console.setHosts([])
    }

    @Test func anExplicitLiveSessionWinsOverTheSavedBinding() async throws {
        let host = Host(address: "offline.invalid", username: "reader")
        let cache = VolatileChatTranscriptCache()
        let saved = Self.agent(host: host, session: Self.sessionA)
        let live = Self.agent(host: host, session: Self.sessionB)
        await cache.saveAgentDirectory([ChatCachedAgent(saved)], for: host)
        _ = try await Self.saveTranscript(for: saved, on: host, in: cache)
        let expected = try await Self.saveTranscript(for: live, on: host, in: cache)
        let console = ConsoleStore(chatCache: cache)
        console.setHosts([host])
        await console.cachedChats.settled()
        let chat = try #require(console.chatStore(for: live, program: .codex))

        await chat.step()

        #expect(chat.conversation.transcript.entries == [expected])
        console.setHosts([])
    }

    @Test(arguments: ["terminal", "workspace", "tab", "kind", "pane", "host"])
    func aNewChatNeverUsesAnotherAgentIdentitysBinding(changed: String) async throws {
        let host = Host(address: "offline.invalid", username: "reader")
        let cache = VolatileChatTranscriptCache()
        let saved = Self.agent(host: host, session: Self.sessionA)
        await cache.saveAgentDirectory([ChatCachedAgent(saved)], for: host)
        _ = try await Self.saveTranscript(for: saved, on: host, in: cache)
        var activeHost = host
        if changed == "host" { activeHost.routes[0].address = "replacement.invalid" }
        let live = Self.agent(
            host: activeHost, session: nil, terminalID: changed == "terminal" ? "t2" : "t1",
            workspaceID: changed == "workspace" ? "w2" : "w1",
            tabID: changed == "tab" ? "tab2" : "tab1",
            kind: changed == "kind" ? "claude" : "codex", paneID: changed == "pane" ? "w1:p2" : "w1:p1")
        let console = ConsoleStore(
            chatCache: cache,
            makeProjection: { OfflinePOSIXProjection(host: $0) })
        console.setHosts([activeHost])
        await console.resolveHostPlatform(activeHost.id)
        let program = try #require(ChatProgram(rawValue: live.agent.kind))
        let chat = try #require(console.chatStore(for: live, program: program))

        await chat.step()

        #expect(chat.conversation.transcript.entries.isEmpty)
        #expect(chat.conversation.phase == .unavailable(.noSession(program)))
        console.setHosts([])
    }

    @Test(arguments: ["empty", "replacement", "explicit"])
    func newerLiveDirectoryUpdatesWinEvenWhenTheDiskLoadIsDelayed(update: String) async throws {
        let host = Host(address: "host", username: "reader")
        let cache = DirectoryGateCache()
        await cache.saveAgentDirectory([ChatCachedAgent(Self.agent(host: host, session: Self.sessionA))], for: host)
        let directory = ConsoleChatCache(cache: cache)
        directory.setHosts([host])
        try await Self.waitUntil { await cache.isWaiting }
        let live = Self.agent(host: host, session: update == "explicit" ? Self.sessionB : nil,
                              terminalID: update == "replacement" ? "t2" : "t1")
        directory.observe(update == "empty" ? [] : [live], on: host)

        await cache.release()
        await directory.settled()

        if update == "explicit" {
            #expect(directory.agents(on: host).first?.agent.agentSession?.value == Self.sessionB)
            #expect(await cache.loadAgentDirectory(for: host).agents.first?.agentSession?.value == Self.sessionB)
        } else {
            #expect(directory.agents(on: host).isEmpty)
            #expect(await cache.loadAgentDirectory(for: host).agents.isEmpty)
        }
    }

    @Test func newerQueriedSessionSurvivesUnchangedSnapshotAndRelaunch() async throws {
        let host = Host(address: "host", username: "reader")
        let cache = VolatileChatTranscriptCache()
        let directory = ConsoleChatCache(cache: cache)
        directory.setHosts([host])
        await directory.settled()
        let old = Self.agent(host: host, session: Self.sessionA)
        directory.observe([old], on: host)
        directory.confirm(Self.agent(host: host, session: Self.sessionB).agent, for: old, on: host)
        directory.observe([old], on: host)
        await directory.settled()
        let reopened = ConsoleChatCache(cache: cache)
        reopened.setHosts([host])
        await reopened.settled()
        #expect(reopened.agents(on: host).first?.agent.agentSession?.value == Self.sessionB)
        // A missing field during reconnect retains the last confirmed binding.
        directory.observe([Self.agent(host: host, session: nil)], on: host)
        await directory.settled()
        #expect(directory.agents(on: host).first?.agent.agentSession?.value == Self.sessionB)
        directory.confirm(Self.agent(host: host, session: nil).agent,
                          for: Self.agent(host: host, session: nil), on: host)
        await directory.settled()
        #expect(await cache.loadAgentDirectory(for: host).agents.first?.agentSession?.value == Self.sessionB)
        // An explicit new binding supersedes the saved one.
        reopened.observe([Self.agent(host: host, session: Self.sessionA)], on: host)
        await reopened.settled()
        #expect(reopened.agents(on: host).first?.agent.agentSession?.value == Self.sessionA)
    }

    @Test func completedEmptySnapshotWinsOverColdRestore() async {
        let host = Host(address: "host", username: "reader")
        let cache = VolatileChatTranscriptCache()
        await cache.saveAgentDirectory([ChatCachedAgent(Self.agent(host: host, session: Self.sessionA))], for: host)
        let directory = ConsoleChatCache(cache: cache)
        directory.setHosts([host])
        directory.observe([], on: host)
        await directory.settled()
        #expect(directory.agents(on: host).isEmpty)
        #expect(await cache.loadAgentDirectory(for: host).agents.isEmpty)
    }

    /// Trusting a replaced host key leaves the Host record as it was, so
    /// only the next connection's revalidation can tell another machine.
    @Test func removingASavedChatTakesItOffTheDeviceWithoutAHost() async throws {
        let host = Host(address: "offline.invalid", username: "reader")
        let cache = VolatileChatTranscriptCache()
        let removed = Self.agent(host: host, session: Self.sessionA)
        let kept = Self.agent(host: host, session: Self.sessionB, paneID: "w1:p2")
        await cache.saveAgentDirectory([ChatCachedAgent(removed), ChatCachedAgent(kept)], for: host)
        _ = try await Self.saveTranscript(for: removed, on: host, in: cache)
        _ = try await Self.saveTranscript(for: kept, on: host, in: cache)
        let removedKey = try Self.cacheKey(for: removed, on: host)
        let keptKey = try Self.cacheKey(for: kept, on: host)
        let console = ConsoleStore(chatCache: cache)
        defer { console.setHosts([]) }
        console.setHosts([host])
        await console.cachedChats.settled()
        console.togglePin(hostID: host.id, paneID: removed.agent.paneID)
        let chat = try #require(console.chatStore(for: removed, program: .codex))

        #expect(console.isSavedChat(removed.id))
        #expect(console.removeSavedChat(removed))
        await console.cachedChats.settled()

        #expect(console.chatDisplayAgents.map(\.id) == [kept.id])
        #expect(console.savedChatEntries[removed.id] == nil)
        #expect(!console.isSavedChat(removed.id))
        #expect(!console.pins.isPinned(hostID: host.id, paneID: removed.agent.paneID))
        #expect(console.chatStore(for: removed, program: .codex) !== chat)
        #expect(await cache.loadAgentDirectory(for: host).agents.map(\.paneID) == [kept.agent.paneID])
        if case .hit = await cache.load(removedKey) { Issue.record("The removed Chat's messages stayed") }
        guard case .hit = await cache.load(keptKey) else {
            Issue.record("Another Chat's messages went with it")
            return
        }
    }

    @Test func removingASavedChatDeletesTheHostFilesOnlyItOpened() async throws {
        let host = Host(address: "offline.invalid", username: "reader")
        let cache = VolatileChatTranscriptCache()
        let removed = Self.agent(host: host, session: Self.sessionA)
        let kept = Self.agent(host: host, session: Self.sessionB, terminalID: "t2", paneID: "w1:p2")
        await cache.saveAgentDirectory([ChatCachedAgent(removed), ChatCachedAgent(kept)], for: host)
        let root = FileManager.default.temporaryDirectory
            .appending(path: "ConsoleHostFiles-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = HostFileCache(root: root)
        let own = try #require(HostFileCache.Key(hostID: host.id, path: "/a.png", size: 4, modificationTime: 1))
        let shared = try #require(HostFileCache.Key(hostID: host.id, path: "/b.png", size: 4, modificationTime: 1))
        _ = try #require(await files.keep(Data("abcd".utf8), named: "a.png", for: own, openedBy: "t1"))
        _ = try #require(await files.keep(Data("abcd".utf8), named: "b.png", for: shared, openedBy: "t1"))
        _ = try #require(await files.file(for: shared, openedBy: "t2"))
        let console = ConsoleStore(chatCache: cache, hostFileCache: files)
        defer { console.setHosts([]) }
        console.setHosts([host])
        await console.cachedChats.settled()

        #expect(console.removeSavedChat(removed))

        try await Self.waitUntil { await files.diskUsage() == 4 }
        #expect(await files.file(for: shared, openedBy: "t2") != nil)
    }

    @Test func aSavedChatRemovedDuringRevalidationStaysRemoved() async {
        let host = Host(address: "host", username: "reader")
        let cache = VolatileChatTranscriptCache()
        let agent = Self.agent(host: host, session: Self.sessionA)
        await cache.saveAgentDirectory([ChatCachedAgent(agent)], for: host)
        let directory = ConsoleChatCache(cache: cache)
        directory.setHosts([host])
        await directory.settled()

        directory.revalidate(on: host)
        directory.remove(paneID: agent.agent.paneID, on: host)
        await directory.settled()

        #expect(directory.agents(on: host).isEmpty)
        #expect(await cache.loadAgentDirectory(for: host).agents.isEmpty)
    }

    @Test func aConversationAnotherEntryShowsKeepsItsMessages() async throws {
        let host = Host(address: "host", username: "reader")
        let cache = VolatileChatTranscriptCache()
        let agent = Self.agent(host: host, session: Self.sessionA)
        let sibling = Self.agent(host: host, session: Self.sessionA, paneID: "w1:p2")
        await cache.saveAgentDirectory([ChatCachedAgent(agent), ChatCachedAgent(sibling)], for: host)
        _ = try await Self.saveTranscript(for: agent, on: host, in: cache)
        let key = try Self.cacheKey(for: agent, on: host)
        let directory = ConsoleChatCache(cache: cache)
        directory.setHosts([host])
        await directory.settled()

        directory.remove(paneID: agent.agent.paneID, on: host)
        await directory.settled()

        #expect(directory.agents(on: host).map(\.id) == [sibling.id])
        guard case .hit = await cache.load(key) else {
            Issue.record("The sibling's messages went with the removed entry")
            return
        }
    }

    @Test func aReplacedHostKeyDropsSavedBindingsOnRevalidation() async {
        let host = Host(address: "host", username: "reader")
        let knownHosts = InMemoryKnownHostsStore()
        let trust = HostKeyTrust.hostKey(host.id)
        func trustKey(_ byte: UInt8) async {
            await knownHosts.setFingerprint(
                HostKeyFingerprint(digest: Data(repeating: byte, count: 32), algorithm: "ssh-ed25519"),
                host: trust.host, port: trust.port)
        }
        await trustKey(1)
        let cache = VolatileChatTranscriptCache(knownHosts: knownHosts)
        await cache.saveAgentDirectory([ChatCachedAgent(Self.agent(host: host, session: Self.sessionA))], for: host)
        let directory = ConsoleChatCache(cache: cache)
        directory.setHosts([host])
        await directory.settled()
        let live = Self.agent(host: host, session: nil)

        directory.revalidate(on: host)
        directory.observe([live], on: host)
        await directory.settled()
        #expect(await directory.cachedSession(for: live.agent, on: host)?.value == Self.sessionA)

        await trustKey(2)
        directory.revalidate(on: host)
        directory.observe([live], on: host)
        await directory.settled()
        #expect(await directory.cachedSession(for: live.agent, on: host) == nil)
        #expect(directory.agents(on: host).isEmpty)
        #expect(await cache.loadAgentDirectory(for: host).agents.isEmpty)
    }

    @Test func editingHostCannotRestoreAnotherServersEntryPoints() async {
        var host = Host(address: "first", username: "reader")
        let cache = VolatileChatTranscriptCache()
        await cache.saveAgentDirectory([ChatCachedAgent(Self.agent(host: host, session: Self.sessionA))], for: host)
        let directory = ConsoleChatCache(cache: cache)
        directory.setHosts([host])
        host.routes[0].address = "second"
        directory.setHosts([host])
        await directory.settled()
        #expect(directory.agents(on: host).isEmpty)
    }

    /// An OpenCode Agent reports a session Chat binds, so the directory
    /// lists and saves it beside the other programs' Agents.
    @Test func cachesOpenCodeAgentsOnceChatOffersThem() async {
        let host = Host(address: "host", username: "reader")
        let cache = VolatileChatTranscriptCache()
        let directory = ConsoleChatCache(cache: cache)
        directory.setHosts([host])
        await directory.settled()
        let codex = Self.agent(host: host, session: Self.sessionA)
        let openCode = Self.agent(
            host: host, session: "ses_0a1b2c3d4e5fK2mN8pQ4rT6vX9", terminalID: "t2", kind: "opencode",
            paneID: "w1:p2")
        #expect(ChatCachedAgent(openCode).isValid(for: host))

        directory.observe([codex, openCode], on: host)
        directory.confirm(openCode.agent, for: openCode, on: host)
        await directory.settled()

        #expect(directory.agents(on: host).map(\.id) == [codex.id, openCode.id])
        #expect(
            await cache.loadAgentDirectory(for: host).agents.map(\.paneID) == [codex.agent.paneID, openCode.agent.paneID])
        #expect(directory.agents(on: host).last?.agent.agentSession == openCode.agent.agentSession)
    }

    @Test func reusedPaneDoesNotInheritThePreviousTerminalSession() async {
        let host = Host(address: "host", username: "reader")
        let cache = VolatileChatTranscriptCache()
        let directory = ConsoleChatCache(cache: cache)
        directory.setHosts([host])
        await directory.settled()
        let previous = Self.agent(host: host, session: nil)
        directory.observe([previous], on: host)
        directory.confirm(Self.agent(host: host, session: Self.sessionA).agent, for: previous, on: host)
        #expect(!directory.agents(on: host).isEmpty)
        let replacement = Self.agent(host: host, session: nil, terminalID: "replacement")
        directory.observe([replacement], on: host)
        directory.confirm(Self.agent(host: host, session: Self.sessionA).agent, for: replacement, on: host)
        await directory.settled()
        #expect(directory.agents(on: host).isEmpty)
    }

    @Test func chatHostFilesCachesAccountDirectoriesUntilAccountsChange() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(snapshot: .fixture(agents: []))
        var initialFile = UsageAccountFile()
        _ = try initialFile.add(
            directory: "/home/dev/.claude-work", name: "Work", defaultDirectory: "/home/dev/.claude",
            for: .claude)
        await transport.setUsageAccountFile(try initialFile.encoded())
        let console = ConsoleStore(snapshotRetryDelay: .milliseconds(10), chatCache: VolatileChatTranscriptCache()) {
            _, subscriptions in
            EventsSession(subscriptions: subscriptions, connect: { transport }, keepalive: nil)
        }
        console.setHosts([host])
        defer { console.setHosts([]) }
        await console.resume()
        try await Self.waitUntil { console.hostStatuses[host.id] == .connected }

        let files = console.chatHostFiles(for: host.id)
        let first = try await files.accountDirectories(.claude)
        let readsAfterFirst = await transport.usageAccountFileReads
        let second = try await files.accountDirectories(.claude)
        let third = try await files.accountDirectories(.claude)

        #expect(first == ["/home/dev/.claude-work"])
        #expect(second == first)
        #expect(third == first)
        #expect(await transport.usageAccountFileReads == readsAfterFirst)

        // Mutating accounts through HostAccountsStore invalidates the cached directories.
        var updatedFile = initialFile
        _ = try updatedFile.add(
            directory: "/home/dev/.claude-personal", name: "Personal", defaultDirectory: "/home/dev/.claude",
            for: .claude)
        await transport.setUsageAccountFile(try updatedFile.encoded())
        _ = await console.hostAccountsStore(for: host.id).setVariable("CLAUDE_CONFIG_DIR", for: .claude)

        let refreshed = try await files.accountDirectories(.claude)
        #expect(refreshed == ["/home/dev/.claude-work", "/home/dev/.claude-personal"])
    }

    private static func agent(
        host: Host, session: String?, terminalID: String = "t1", workspaceID: String = "w1",
        tabID: String = "tab1", kind: String = "codex", paneID: String = "w1:p1",
        label: String = "Project", checkout: RepositoryCheckout? = nil
    ) -> ConsoleAgent {
        ConsoleAgent(hostID: host.id, hostName: host.displayName, agent: Agent(
            terminalID: terminalID, kind: kind, title: "Cached task", status: .working,
            workspaceID: workspaceID, tabID: tabID, paneID: paneID, cwd: "/project", revision: 1,
            agentSession: session.map { AgentSessionInfo(agent: kind, kind: .id, source: "herdr:\(kind)", value: $0) }),
            workspaceLabel: label, repositoryCheckout: checkout)
    }

    private static func cacheKey(for agent: ConsoleAgent, on host: Host) throws -> ChatCacheKey {
        ChatCacheKey(
            hostID: host.id, socketLocation: host.socketLocation, reference: try #require(Self.reference(agent)))
    }

    private static func saveTranscript(
        for agent: ConsoleAgent, on host: Host, in cache: any ChatTranscriptCache
    ) async throws -> ChatEntry {
        let reference = try #require(Self.reference(agent))
        let entry = ChatEntry(id: ChatEntryID(reference.sessionID), sourceOffset: 10,
                              content: .assistant(ChatAssistantMessage(text: reference.sessionID)))
        await cache.save(ChatCacheDocument(
            key: ChatCacheKey(hostID: host.id, socketLocation: host.socketLocation, reference: reference),
            adapterRevision: CodexRolloutReducer.revision, transcriptPath: "/tmp/transcript.jsonl", head: Data(),
            coverageStart: 0, coverageEnd: 20, reachedStart: true, title: nil, entries: [entry], savedAt: Date()))
        return entry
    }

    @Test func debouncesDirectoryWritesAndFlushesImmediatelyOnSettled() async throws {
        let host = Host(address: "host", username: "reader")
        let cache = CountingDirectoryCache()
        let directory = ConsoleChatCache(cache: cache, writeDebounce: .seconds(5))
        directory.setHosts([host])
        await directory.settled()

        var first = Self.agent(host: host, session: Self.sessionA)
        first.agent = first.agent.applyingConversationTitle("Title 1")
        var second = first
        second.agent = second.agent.applyingConversationTitle("Title 2")
        var third = first
        third.agent = third.agent.applyingConversationTitle("Title 3")

        directory.observe([first], on: host)
        directory.observe([second], on: host)
        directory.observe([third], on: host)

        #expect(await cache.saveCount == 0)

        await directory.settled()
        #expect(await cache.saveCount == 1)
        #expect(await cache.loadAgentDirectory(for: host).agents.first?.title == "Title 3")
    }

    @Test func cachedAgentEncodesDecodesCoreScopeAndDecodesLegacyJSONWithoutIt() throws {
        let host = Host(address: "core.example", username: "dev", serverKind: .herdrCore)
        let agent = Self.agent(host: host, session: Self.sessionA)
        let scope = ChatCacheKey.coreScope(session: "default", coreID: "core-1")
        let cached = ChatCachedAgent(agent, coreScope: scope)

        let encoded = try JSONEncoder().encode(cached)
        let decoded = try JSONDecoder().decode(ChatCachedAgent.self, from: encoded)
        #expect(decoded == cached)
        #expect(decoded.coreScope == scope)

        var jsonObject = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        jsonObject.removeValue(forKey: "coreScope")
        let legacyData = try JSONSerialization.data(withJSONObject: jsonObject)
        let legacy = try JSONDecoder().decode(ChatCachedAgent.self, from: legacyData)
        #expect(legacy.coreScope == nil)
        #expect(legacy.paneID == cached.paneID)
        #expect(legacy.agentSession == cached.agentSession)
    }

    @Test func confirmPersistsCoreScopeAndObservePreventsLeakingAcrossChangedCoreScope() async throws {
        let host = Host(address: "core.example", username: "dev", serverKind: .herdrCore)
        let cache = VolatileChatTranscriptCache()
        let directory = ConsoleChatCache(cache: cache)
        directory.setHosts([host])
        await directory.settled()

        let scopeA = ChatCacheKey.coreScope(session: "default", coreID: "core-a")
        let scopeB = ChatCacheKey.coreScope(session: "default", coreID: "core-b")
        let liveWithoutSession = Self.agent(host: host, session: nil)
        let confirmed = Self.agent(host: host, session: Self.sessionA).agent

        directory.observe([liveWithoutSession], coreScope: scopeA, on: host)
        directory.confirm(confirmed, for: liveWithoutSession, coreScope: scopeA, on: host)
        await directory.settled()

        #expect(directory.cachedCoreScope(for: liveWithoutSession.agent, on: host) == scopeA)
        #expect(await cache.loadAgentDirectory(for: host).agents.first?.coreScope == scopeA)
        #expect(await directory.cachedSession(for: liveWithoutSession.agent, on: host, coreScope: scopeA)?.value == Self.sessionA)
        #expect(await directory.cachedSession(for: liveWithoutSession.agent, on: host, coreScope: scopeB) == nil)

        let reopened = ConsoleChatCache(cache: cache)
        reopened.setHosts([host])
        await reopened.settled()
        #expect(reopened.cachedCoreScope(for: liveWithoutSession.agent, on: host) == scopeA)

        reopened.observe([liveWithoutSession], coreScope: scopeA, on: host)
        #expect(reopened.agents(on: host).first?.agent.agentSession?.value == Self.sessionA)
        #expect(reopened.cachedCoreScope(for: liveWithoutSession.agent, on: host) == scopeA)

        reopened.observe([liveWithoutSession], coreScope: scopeB, on: host)
        await reopened.settled()
        #expect(reopened.agents(on: host).isEmpty)
        #expect(reopened.cachedCoreScope(for: liveWithoutSession.agent, on: host) == nil)
        #expect(await cache.loadAgentDirectory(for: host).agents.isEmpty)

        directory.observe([liveWithoutSession], coreScope: scopeB, on: host)
        await directory.settled()
        #expect(directory.agents(on: host).isEmpty)
        #expect(await directory.cachedSession(for: liveWithoutSession.agent, on: host, coreScope: scopeB) == nil)
    }

    private static func waitUntil(
        sourceLocation: SourceLocation = #_sourceLocation,
        _ condition: @MainActor () async -> Bool
    ) async throws {
        var budget = PollBudget(.seconds(15))
        while budget.hasTimeLeft {
            if await condition() { return }
            try await budget.nextPoll()
        }
        if await condition() { return }
        Issue.record("Timed out waiting for the directory read", sourceLocation: sourceLocation)
    }

    /// Suspends only the initial directory load. Documents and persistence
    /// use the real in-memory cache implementation.
    private actor DirectoryGateCache: ChatTranscriptCache {
        private let backing = VolatileChatTranscriptCache()
        private var gate: CheckedContinuation<Void, Never>?
        private var released = false
        var isWaiting: Bool { gate != nil }

        func release() {
            released = true
            gate?.resume()
            gate = nil
        }

        func loadAgentDirectory(for host: Host) async -> ChatAgentDirectory.Contents {
            let saved = await backing.loadAgentDirectory(for: host)
            if !released { await withCheckedContinuation { gate = $0 } }
            return saved
        }

        func saveAgentDirectory(_ contents: ChatAgentDirectory.Contents, for host: Host) async {
            await backing.saveAgentDirectory(contents, for: host)
        }

        func load(_ key: ChatCacheKey) async -> ChatCacheLoadResult { await backing.load(key) }
        func save(_ document: ChatCacheDocument) async { await backing.save(document) }
        func remove(_ key: ChatCacheKey) async { await backing.remove(key) }
        func retainHosts(_ hostIDs: Set<UUID>) async { await backing.retainHosts(hostIDs) }
        func removeHost(_ hostID: UUID) async { await backing.removeHost(hostID) }
        func removeAll() async { await backing.removeAll() }
        func diskUsage() async -> Int64 { await backing.diskUsage() }
        func prune() async { await backing.prune() }
    }

    private actor CountingDirectoryCache: ChatTranscriptCache {
        private let backing = VolatileChatTranscriptCache()
        private(set) var saveCount = 0

        func loadAgentDirectory(for host: Host) async -> ChatAgentDirectory.Contents {
            await backing.loadAgentDirectory(for: host)
        }

        func saveAgentDirectory(_ contents: ChatAgentDirectory.Contents, for host: Host) async {
            saveCount += 1
            await backing.saveAgentDirectory(contents, for: host)
        }

        func load(_ key: ChatCacheKey) async -> ChatCacheLoadResult { await backing.load(key) }
        func save(_ document: ChatCacheDocument) async { await backing.save(document) }
        func remove(_ key: ChatCacheKey) async { await backing.remove(key) }
        func retainHosts(_ hostIDs: Set<UUID>) async { await backing.retainHosts(hostIDs) }
        func removeHost(_ hostID: UUID) async { await backing.removeHost(hostID) }
        func removeAll() async { await backing.removeAll() }
        func diskUsage() async -> Int64 { await backing.diskUsage() }
        func prune() async { await backing.prune() }
    }

    @Test func unreadableOrColdEmptyCatalogLeavesChatFilesIntact() async throws {
        let hostA = Host(address: "a.example", username: "dev")
        let hostB = Host(address: "b.example", username: "dev")
        let chatRoot = FileManager.default.temporaryDirectory
            .appending(path: "ConsoleChatGuard-\(UUID().uuidString)", directoryHint: .isDirectory)
        let filesRoot = FileManager.default.temporaryDirectory
            .appending(path: "ConsoleFilesGuard-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer {
            try? FileManager.default.removeItem(at: chatRoot)
            try? FileManager.default.removeItem(at: filesRoot)
        }

        let chatCache = FileChatTranscriptCache(root: chatRoot)
        let fileCache = HostFileCache(root: filesRoot)
        let agentA = Self.agent(host: hostA, session: Self.sessionA)
        let agentB = Self.agent(host: hostB, session: Self.sessionB)
        _ = try await Self.saveTranscript(for: agentA, on: hostA, in: chatCache)
        _ = try await Self.saveTranscript(for: agentB, on: hostB, in: chatCache)
        let keyA = try Self.cacheKey(for: agentA, on: hostA)
        let keyB = try Self.cacheKey(for: agentB, on: hostB)
        let fileKeyA = try #require(HostFileCache.Key(hostID: hostA.id, path: "/a.txt", size: 4, modificationTime: 1))
        let fileKeyB = try #require(HostFileCache.Key(hostID: hostB.id, path: "/b.txt", size: 4, modificationTime: 1))
        _ = try #require(await fileCache.keep(Data("abcd".utf8), named: "a.txt", for: fileKeyA, openedBy: "t1"))
        _ = try #require(await fileCache.keep(Data("abcd".utf8), named: "b.txt", for: fileKeyB, openedBy: "t1"))

        let console = ConsoleStore(chatCache: chatCache, hostFileCache: fileCache)

        // Catalog unreadable: nil hostsOutOfSight leaves all caches untouched.
        console.setHosts([], hostsOutOfSight: nil)
        await console.settleCacheRetention()
        #expect(await chatCache.load(keyA) != .miss)
        #expect(await chatCache.load(keyB) != .miss)
        #expect(await fileCache.file(for: fileKeyA, openedBy: "t1") != nil)
        #expect(await fileCache.file(for: fileKeyB, openedBy: "t1") != nil)

        // Cold empty catalog at launch also never sweeps caches to empty.
        console.setHosts([], hostsOutOfSight: [])
        await console.settleCacheRetention()
        #expect(await chatCache.load(keyA) != .miss)
        #expect(await chatCache.load(keyB) != .miss)
        #expect(await fileCache.file(for: fileKeyA, openedBy: "t1") != nil)
        #expect(await fileCache.file(for: fileKeyB, openedBy: "t1") != nil)

        // A Host out of sight keeps its caches while another unknown Host is swept.
        console.setHosts([], hostsOutOfSight: [hostA.id])
        await console.settleCacheRetention()
        #expect(await chatCache.load(keyA) != .miss)
        #expect(await chatCache.load(keyB) == .miss)
        #expect(await fileCache.file(for: fileKeyA, openedBy: "t1") != nil)
        #expect(await fileCache.file(for: fileKeyB, openedBy: "t1") == nil)
    }

    @Test func explicitHostRemovalClearsOnlyThatHostsCachesAndLastRemovalStillSweeps() async throws {
        let hostA = Host(address: "a.example", username: "dev")
        let hostB = Host(address: "b.example", username: "dev")
        let chatRoot = FileManager.default.temporaryDirectory
            .appending(path: "ConsoleChatRemove-\(UUID().uuidString)", directoryHint: .isDirectory)
        let filesRoot = FileManager.default.temporaryDirectory
            .appending(path: "ConsoleFilesRemove-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer {
            try? FileManager.default.removeItem(at: chatRoot)
            try? FileManager.default.removeItem(at: filesRoot)
        }

        let chatCache = FileChatTranscriptCache(root: chatRoot)
        let fileCache = HostFileCache(root: filesRoot)
        let agentA = Self.agent(host: hostA, session: Self.sessionA)
        let agentB = Self.agent(host: hostB, session: Self.sessionB)
        _ = try await Self.saveTranscript(for: agentA, on: hostA, in: chatCache)
        _ = try await Self.saveTranscript(for: agentB, on: hostB, in: chatCache)
        let keyA = try Self.cacheKey(for: agentA, on: hostA)
        let keyB = try Self.cacheKey(for: agentB, on: hostB)
        let fileKeyA = try #require(HostFileCache.Key(hostID: hostA.id, path: "/a.txt", size: 4, modificationTime: 1))
        let fileKeyB = try #require(HostFileCache.Key(hostID: hostB.id, path: "/b.txt", size: 4, modificationTime: 1))
        _ = try #require(await fileCache.keep(Data("abcd".utf8), named: "a.txt", for: fileKeyA, openedBy: "t1"))
        _ = try #require(await fileCache.keep(Data("abcd".utf8), named: "b.txt", for: fileKeyB, openedBy: "t1"))

        let console = ConsoleStore(chatCache: chatCache, hostFileCache: fileCache)

        await console.forgetRemovedHost(hostA.id)
        #expect(await chatCache.load(keyA) == .miss)
        #expect(await chatCache.load(keyB) != .miss)
        #expect(await fileCache.file(for: fileKeyA, openedBy: "t1") == nil)
        #expect(await fileCache.file(for: fileKeyB, openedBy: "t1") != nil)

        // Removing the last Host after the store has seen Hosts sweeps cleanly.
        console.setHosts([hostB], hostsOutOfSight: [])
        await console.settleCacheRetention()
        console.setHosts([], hostsOutOfSight: [])
        await console.settleCacheRetention()
        #expect(await chatCache.load(keyB) == .miss)
        #expect(await fileCache.file(for: fileKeyB, openedBy: "t1") == nil)
    }

    private static func reference(_ agent: ConsoleAgent) -> ConversationReference? {
        guard case .bound(let reference) = ConversationReference.resolve(agent.agent.agentSession) else { return nil }
        return reference
    }
}

@MainActor
private final class OfflinePOSIXProjection: ConsoleHostProjection {
    var host: Host
    var status: EventsSessionStatus? = nil
    var standingFailure: TransportError? = nil
    var latency: Duration? = nil
    var routeID: UUID? = nil
    var syncError: String? = nil
    var leakedEnvironmentNames: Set<String> = []
    var transportGeneration: UInt64 = 0
    var isAwaitingSnapshot = true
    var workspaces: [ConsoleWorkspace] = []
    var removedWorktreesByAgent: [ConsoleAgent.ID: WorktreeRemovalReceipt] = [:]
    var terminalsByPane: [String: ConsoleTerminal] = [:]
    var agentsByPane: [String: ConsoleAgent] = [:]
    var lastKnownAgentsByPane: [String: ConsoleAgent] = [:]
    var sidebarRevision: UInt64 = 0
    var terminalLabelKeys: [String] = []
    let keepsDetailsToInventory = false
    let leftInventoryMessage = TerminalStatusPresentation.coreGoneMessage
    let leftInventoryError = TransportError.herdrCoreTerminalGone

    init(host: Host) {
        self.host = host
    }

    func start(isActive _: Bool) {}
    func resume() async {}
    func revalidate() async {}
    func suspend() async {}
    func retry() async {}
    func cancelConnecting() async {}
    func end() {}
    func refreshTerminalInventory() async {}
    func refreshSidebarMetadata() async {}
    func setShownAgents(_: Set<String>) {}
    func promptAgent(_: AgentPromptParams) async throws -> Agent { throw TransportError.cancelled }
    func availableAgentKinds() async throws -> [SupportedAgentKind] { throw TransportError.cancelled }
    func startAgent(_: AgentLaunchRequest) async throws -> Agent { throw TransportError.cancelled }
    func startAgentInNewWorktree(_: AgentLaunchRequest, worktree _: WorktreeSpec) async throws -> Agent {
        throw TransportError.cancelled
    }
    func startAgentInNewWorkspace(_: AgentLaunchRequest, workspace _: NewWorkspaceSpec) async throws -> Agent {
        throw TransportError.cancelled
    }
    func createShellTerminal(_: ShellTerminalCreationRequest) async throws -> ShellTerminalIdentity {
        throw TransportError.cancelled
    }
    func createShellWorkspace(_: NewWorkspaceSpec, tabLabel _: String?) async throws -> ShellTerminalIdentity {
        throw TransportError.cancelled
    }
    func paneExists(_: String) async throws -> Bool { throw TransportError.cancelled }
    func closePane(_: String) async throws {}
    func closeTab(_: String) async throws {}
    func listWorktrees(forWorkspaceID _: String) async throws -> WorktreeListResponse {
        throw TransportError.cancelled
    }
    func removeWorktree(_: WorktreeRemovalRequest) async throws -> WorktreeRemovalReceipt {
        throw TransportError.cancelled
    }
    func worktreeRemovalRisk(_: WorktreeRemovalRequest) async throws -> WorktreeRemovalRisk? {
        throw TransportError.cancelled
    }
    func focusAgent(_: String) async throws {}
    func renameAgent(_: String, name _: String?) async throws {}
    func renameWorkspace(_: String, label _: String) async throws {}
    func agentInfo(paneID _: String) async throws -> Agent { throw TransportError.cancelled }
    func processInfo(paneID _: String) async throws -> PaneProcessInfo { throw TransportError.cancelled }
    func readAgentScreen(_: String) async throws -> ANSIScreen { throw TransportError.cancelled }
    func readTerminalScreen(_: String) async throws -> ANSIScreen { throw TransportError.cancelled }
    func sendAgentKeys(_: [String], to _: String) async throws {}
    func pasteIntoAgent(_: String, paneID _: String) async throws {}
    func terminalRunner() -> TerminalSessionRunner { { _, _ in } }
    func imageStager(beside _: String, keepingTo _: TerminalCorePin) -> ImageStager {
        { _, _ in throw TransportError.cancelled }
    }
    func fileStager(beside _: String, keepingTo _: TerminalCorePin) -> FileStager {
        { _, _ in throw TransportError.cancelled }
    }
    func sessionFileReader() -> SessionFileReader { { _ in throw TransportError.cancelled } }
    func modelContextWindowResolver() -> ModelContextWindowResolver { { _ in throw TransportError.cancelled } }
    func chatHostFiles() -> ChatHostFiles {
        ChatHostFiles(
            status: { _ in throw TransportError.cancelled },
            list: { _ in throw TransportError.cancelled },
            read: { _ in throw TransportError.cancelled },
            home: { throw TransportError.cancelled })
    }
    func remoteHomeDirectory() async throws -> String { throw TransportError.cancelled }
    func listRemoteDirectories(at _: String) async throws -> RemoteDirectoryListing {
        throw TransportError.cancelled
    }
    func withHostServices<Value: Sendable>(
        _ operation: @escaping @Sendable (any HostServices) async throws -> Value
    ) async throws -> Value {
        try await operation(ScriptedCoreServices(home: "/home/dev"))
    }
    func withNotificationTransport<Value: Sendable>(
        _: @escaping @Sendable (any Transport) async throws -> Value
    ) async throws -> Value {
        throw TransportError.cancelled
    }
}
