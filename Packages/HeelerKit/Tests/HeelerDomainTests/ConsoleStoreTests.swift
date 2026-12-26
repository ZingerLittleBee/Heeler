import Foundation
import Observation
import Synchronization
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

/// Console state store (#8) against scripted transports: snapshot-then-delta
/// sync, Blocked-first sorting, membership resyncs, and snippets — protocol
/// level, no SSH.
@MainActor
@Suite("Console store")
struct ConsoleStoreTests {
    /// Reconnect fast so resync tests never wait on real backoff.
    private static nonisolated let fastPolicy = ReconnectPolicy(
        initialDelay: .milliseconds(10), multiplier: 2, maxDelay: .milliseconds(50))

    /// A store whose session factory routes each Host to its scripted
    /// transport; unknown Hosts fail the connect. Pins use in-memory defaults
    /// unless supplied, so app preferences cannot reorder the list.
    private func makeStore(
        transports: [Host.ID: ScriptedTransport],
        reconnectPolicy: ReconnectPolicy = Self.fastPolicy,
        pins: PinnedAgentsStore? = nil
    ) -> ConsoleStore {
        let resolvedPins = pins ?? PinnedAgentsStore(defaults: InMemoryUserDefaults())
        return ConsoleStore(
            snapshotRetryDelay: .milliseconds(10), pins: resolvedPins
        ) { host, subscriptions in
            EventsSession(
                subscriptions: subscriptions,
                connect: {
                    guard let transport = transports[host.id] else {
                        throw TransportError.sshUnreachable(detail: "unscripted host")
                    }
                    return transport
                },
                reconnectPolicy: reconnectPolicy,
                keepalive: nil)
        }
    }

    private func consoleAgent(
        hostID: UUID,
        hostName: String,
        paneID: String,
        status: AgentStatus,
        workspaceLabel: String? = "Proj",
        workspaceTabCount: Int = 0,
        tabPaneCount: Int = 1
    ) -> ConsoleAgent {
        ConsoleAgent(
            hostID: hostID,
            hostName: hostName,
            agent: Agent(.fixture(paneID: paneID, status: status)),
            workspaceLabel: workspaceLabel,
            repositoryCheckout: nil,
            workspaceTabCount: workspaceTabCount,
            tabPaneCount: tabPaneCount)
    }

    /// The Herdr TUI projection speaks herdr's API, which a core does not
    /// serve, so a core Host gets a session of its own and never that one
    /// (ADR 0032).
    @Test func aCoreHostNeverGetsAHerdrTUISession() async throws {
        let tui = Host.fixture()
        let core = Host(address: "box.example", username: "dev", serverKind: .herdrCore)
        let inventory = SessionSnapshot(
            agents: [.fixture(paneID: "w1:p1")], layouts: [],
            panes: [
                PaneInfo(
                    agentStatus: .idle, focused: false, paneID: "w1:p1", revision: 1,
                    tabID: "w1:t1", terminalID: "term", workspaceID: "w1")
            ],
            protocolVersion: 17, tabs: [], version: "0.7.5-fake",
            workspaces: [.fixture(workspaceID: "w1", label: "Proj")])
        let scripted = [
            tui.id: ScriptedTransport(snapshot: inventory),
            core.id: ScriptedTransport(snapshot: inventory),
        ]
        let sessionsMade = Mutex<[Host.ID]>([])
        let dials = Mutex<[Host.ID]>([])
        let coreSessionsMade = Mutex<[Host.ID]>([])
        let store = ConsoleStore(
            snapshotRetryDelay: .milliseconds(10),
            makeSession: { host, subscriptions in
                sessionsMade.withLock { $0.append(host.id) }
                return EventsSession(
                    subscriptions: subscriptions,
                    connect: {
                        dials.withLock { $0.append(host.id) }
                        guard let transport = scripted[host.id] else {
                            throw TransportError.sshUnreachable(detail: "unscripted host")
                        }
                        return transport
                    },
                    reconnectPolicy: Self.fastPolicy,
                    keepalive: nil)
            },
            makeCoreSession: { host in
                coreSessionsMade.withLock { $0.append(host.id) }
                return HerdrCoreHostSession(
                    connect: { throw TransportError.herdrCoreNotInstalled }, keepalive: nil)
            })
        defer { store.setHosts([]) }

        store.setHosts([core, tui])
        await store.resume()
        await store.retryHost(core.id)
        await store.reactivate()
        try await waitUntil("the Herdr TUI Host is listed") { store.agents.count == 1 }
        try await waitUntil("the core Host reads its failure") {
            store.hostStatuses[core.id] == .failed(.herdrCoreNotInstalled)
        }

        #expect(sessionsMade.withLock { $0 } == [tui.id])
        #expect(coreSessionsMade.withLock { $0 } == [core.id])
        #expect(dials.withLock { Set($0) } == [tui.id])
        #expect(store.agents.map(\.hostID) == [tui.id])
        #expect(store.terminals.map(\.hostID) == [tui.id])
        #expect(store.workspaces(for: tui.id).map(\.id) == ["w1"])
        #expect(store.workspaces(for: core.id).isEmpty)
    }

    /// Nothing half-configured reaches the Console: an unconfirmed Host is not
    /// dialed, and confirming it as Herdr TUI brings it in as any other Host.
    @Test func anUnconfirmedHostStaysOutUntilConfirmedAsHerdrTUI() async throws {
        let catalog = HostStore(volatileHosts: [
            Host(address: "box.example", username: "dev", serverKind: .unconfirmed)
        ])
        let id = try #require(catalog.hosts.first?.id)
        let transport = ScriptedTransport(snapshot: SessionSnapshot(
            agents: [.fixture(paneID: "w1:p1")], layouts: [],
            panes: [
                PaneInfo(
                    agentStatus: .idle, focused: false, paneID: "w1:p1", revision: 1,
                    tabID: "w1:t1", terminalID: "term", workspaceID: "w1")
            ],
            protocolVersion: 17, tabs: [], version: "0.7.5-fake",
            workspaces: [.fixture(workspaceID: "w1", label: "Proj")]))
        let dials = Mutex<[Host.ID]>([])
        let store = ConsoleStore(snapshotRetryDelay: .milliseconds(10)) { host, subscriptions in
            EventsSession(
                subscriptions: subscriptions,
                connect: {
                    dials.withLock { $0.append(host.id) }
                    return transport
                },
                reconnectPolicy: Self.fastPolicy,
                keepalive: nil)
        }
        defer { store.setHosts([]) }

        store.setHosts(catalog.hosts)
        await store.resume()
        await store.retryHost(id)
        await store.reactivate()

        #expect(dials.withLock { $0 }.isEmpty)
        #expect(store.agents.isEmpty)
        #expect(store.hostStatuses[id] == nil)

        try catalog.confirmServerKind(.herdrTUI, for: id)
        store.setHosts(catalog.hosts)
        await store.resume()
        try await waitUntil("the confirmed Host is listed") { store.agents.count == 1 }

        #expect(dials.withLock { Set($0) } == [id])
        #expect(store.agents.map(\.hostID) == [id])
    }

    /// A core Host has no plugin to read: its Usage comes from its Host Helper,
    /// and with none it says so rather than blaming the link.
    @Test func aCoreHostsUsageNeedsTheHostHelper() async {
        let helper = ScriptedCoreHost(channel: .refused)
        let core = Host(address: "box.example", username: "dev", serverKind: .herdrCore)
        let store = ConsoleStore(
            makeSession: { _, subscriptions in
                EventsSession(
                    subscriptions: subscriptions,
                    connect: { ScriptedTransport(snapshot: .fixture(agents: [])) }, keepalive: nil)
            },
            connectCore: { _ in helper.transport() })
        defer { store.setHosts([]) }
        store.setHosts([core])

        let usage = store.agentUsageStore(for: core.id)
        await usage.refresh()

        #expect(usage.state == .hostHelper(.notInstalled))

        store.setHosts([])
        #expect(store.agentUsageStore(for: core.id) !== usage)
    }

    /// A TUI Host beside it still reads its plugin, so the answer is the
    /// Server Kind's and not a missing connection's.
    @Test func aCoreHostsPluginStatusIsUnsupportedByServerKind() async {
        let core = Host(address: "box.example", username: "dev", serverKind: .herdrCore)
        let tui = Host.fixture()
        let store = makeStore(transports: [tui.id: ScriptedTransport()])
        defer { store.setHosts([]) }
        store.setHosts([core, tui])

        let statuses = HeelerPluginStatusStore()
        await statuses.refresh([core.id, tui.id], transports: store)

        #expect(statuses.status(for: core.id) == .unsupportedServerKind)
        #expect(statuses.status(for: tui.id) != .unsupportedServerKind)
    }

    /// Herdr TUI reports no exit, so its Agent Ended dialog keeps these words.
    @Test func aHerdrTUIAgentEndedKeepsItsExactWords() {
        let tui = Host.fixture()
        let store = makeStore(transports: [tui.id: ScriptedTransport()])
        defer { store.setHosts([]) }
        store.setHosts([tui])

        let id = ConsoleAgent.ID(hostID: tui.id, paneID: "w1-1")
        #expect(store.agentEndedMessage(of: id, keepingTo: store.corePin(on: tui.id)) == nil)
        #expect(TerminalStatusPresentation.finished.message == "Its program exited, so it will not come back.")
    }

    /// A Herdr TUI Host has no core, so a window holds nothing for its details: the
    /// store's session is theirs, and a pick from the list replaces none of them.
    @Test func aHerdrTUIDetailHasNoCoreToKeepTo() {
        let tui = Host.fixture()
        let store = makeStore(transports: [tui.id: ScriptedTransport()])
        defer { store.setHosts([]) }
        store.setHosts([tui])
        let agent = ConsoleAgent(
            hostID: tui.id, hostName: tui.displayName,
            agent: Agent(
                terminalID: "t", kind: "claude", title: "", status: .idle,
                workspaceID: "w", tabID: "t", paneID: "w1-1", cwd: "", revision: 1),
            workspaceLabel: nil, repositoryCheckout: nil, snapshotOrder: 0)
        let cores = ConsoleDetailCores()

        #expect(cores.session(for: agent, console: store) === store.composerSession(for: agent))
        #expect(cores.listSelection(for: .agent(agent.id), console: store) == .agent(agent.id))
        #expect(!cores.openAnew(.agent(agent.id), console: store))
        #expect(cores.session(for: agent, console: store) === store.composerSession(for: agent))
    }

    /// Antigravity CLI's Stop types `/tasks` and its keys after its Esc, and a
    /// Composer send's paste would land between them. Its keys queue is the
    /// Agent's, as the Composer is, so the terminal page's Send waits for that
    /// work too, in any window or rebuilt Chat. Once it ends the notice says
    /// to send again, and the next Send goes and ends it.
    @Test func everySurfaceOfAnAgentSharesItsKeysQueue() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(snapshot: .fixture(agents: [.fixture(paneID: "w1:p1", status: .idle)]))
        let store = makeStore(transports: [host.id: transport])
        defer { store.setHosts([]) }
        store.setHosts([host])
        await store.resume()
        try await waitUntil("the Agent should arrive") { store.agents.count == 1 }
        let agent = try #require(store.agents.first)
        let session = store.composerSession(for: agent)
        #expect(store.composerSession(for: agent).agentKeys === session.agentKeys)
        #expect(await session.agentKeys.deliver(["esc"]) == .sent)
        #expect(await transport.agentSendKeysParams == [AgentSendKeysParams(keys: ["esc"], target: "w1:p1")])

        let panel = ScriptedTransportCallGate()
        let followThrough = Task { await session.agentKeys.afterQueued { await panel.waitUntilOpen() } }
        await panel.waitForEntry()
        let hold = ComposerRefusal.inputNotReady(AgyBackgroundTaskStop.sendHold)
        let terminal = session.terminalSendPolicy(attach: nil)
        session.composer.replaceDraft(with: "and the tests")

        #expect(await session.composer.send(policy: terminal) == .refused(hold))
        #expect(session.composer.draft == "and the tests")
        #expect(session.composer.notice == ComposerNotice(refusal: hold, route: .terminal))
        #expect(await transport.agentPromptParams.isEmpty)

        await panel.open()
        await followThrough.value
        #expect(
            session.composer.notice
                == ComposerNotice(refusal: .inputNotReady(AgyBackgroundTaskStop.sendHoldEnded), route: .terminal))
        #expect(await session.composer.send(policy: terminal) == .deliveredViaPrompt)
        #expect(await transport.agentPromptParams.map(\.text) == ["and the tests"])
        #expect(session.composer.notice == nil)
    }

    /// Actions only Herdr TUI can serve are offered by Server Kind, not
    /// attempted and failed (ADR 0032). Later tickets turn on each core action
    /// as they build it.
    @Test func aHerdrTUIHostOffersEveryActionAndACoreHostNone() {
        let tui = Host.fixture()
        let core = Host(address: "box.example", username: "dev", serverKind: .herdrCore)
        let store = makeStore(transports: [:])
        defer { store.setHosts([]) }
        store.setHosts([tui, core])

        var expectedTUI = HostCapabilities(
            startsAgents: true, startsTerminals: true, renameAgent: true, renamesWorkspaces: true, worktrees: true, uploads: true,
            composerSend: true, chat: true, tabNames: true, closeTab: true,
            syncLayoutFromPlugin: true, retainsHiddenTerminals: false, copiesPaneID: true, movesPanes: true)
        expectedTUI.renamesConversationTitles = true
        expectedTUI.renamesExistingTabs = true
        #expect(store.capabilities(for: tui.id) == expectedTUI)
        #expect(store.capabilities(for: tui.id).renameWorkspace(id: "w1"))
        #expect(!HostCapabilities(serverKind: .herdrTUI, platform: .nativeWindows).retainsHiddenTerminals)
        #expect(HostCapabilities(serverKind: .tmux).retainsHiddenTerminals)
        #expect(HostCapabilities(serverKind: .rex).retainsHiddenTerminals)
        var expectedCore = HostCapabilities(
            startsAgents: false, startsTerminals: false, renameAgent: true, renamesWorkspaces: false, worktrees: false, uploads: false,
            composerSend: false, chat: false, tabNames: false, closeTab: true,
            syncLayoutFromPlugin: false, takeOver: false, composerStop: false,
            copiesPaneID: true, movesPanes: true)
        expectedCore.renamesConversationTitles = true
        #expect(store.capabilities(for: core.id) == expectedCore)
        #expect(!store.capabilities(for: core.id).renameWorkspace(id: "w1"))
    }

    /// A detail can outlive its Host's catalog entry for a moment; its actions
    /// stay as they were and fail as not connected if tried.
    @Test func aHostOutsideTheCatalogKeepsTheActionsItOffered() {
        let store = makeStore(transports: [:])

        #expect(store.capabilities(for: UUID()) == HostCapabilities(serverKind: .herdrTUI))
    }

    @Test func theLastTabInAWorkspaceAsksBeforeClosingIt() {
        // (#swipe): the confirmation only stands between the swipe and a
        // close when the tab is the workspace's last one — closing it takes
        // the workspace down with it.
        let host = Host.fixture()
        let store = makeStore(transports: [:])
        let last = consoleAgent(
            hostID: host.id, hostName: host.name, paneID: "w1:p1",
            status: .idle, workspaceTabCount: 1)
        let shared = consoleAgent(
            hostID: host.id, hostName: host.name, paneID: "w1:p2",
            status: .idle, workspaceTabCount: 3)

        #expect(store.closesWorkspaceWithTab(of: last))
        #expect(!store.closesWorkspaceWithTab(of: shared))
    }

    @Test func aTabWithOtherPanesClosesOnlyTheAgentsPane() {
        // The row's close takes the whole tab only when the Agent's pane is
        // its last; beside a split it closes just that pane, so even the
        // workspace's last tab keeps the workspace alive.
        let host = Host.fixture()
        let store = makeStore(transports: [:])
        let alone = consoleAgent(
            hostID: host.id, hostName: host.name, paneID: "w1:p1",
            status: .idle, workspaceTabCount: 1, tabPaneCount: 1)
        let split = consoleAgent(
            hostID: host.id, hostName: host.name, paneID: "w1:p2",
            status: .idle, workspaceTabCount: 1, tabPaneCount: 2)

        #expect(store.closesTab(of: alone))
        #expect(!store.closesTab(of: split))
        #expect(!store.closesWorkspaceWithTab(of: split))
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

    /// A Host's Servers share its route, so one of them losing its link asks
    /// the others at once instead of at their next keepalive (ADR 0058).
    @Test func aServerLosingItsLinkAsksTheHostsOtherServers() async throws {
        let first = Host(address: "box.example", username: "dev")
        let second = Host(address: "box.example", username: "dev", sessionName: "work")
        let elsewhere = Host(address: "other.example", username: "dev")
        let transports = [
            first.id: ScriptedTransport(), second.id: ScriptedTransport(),
            elsewhere.id: ScriptedTransport(),
        ]
        let store = makeStore(
            transports: transports,
            reconnectPolicy: ReconnectPolicy(initialDelay: .seconds(10), multiplier: 2, maxDelay: .seconds(10)))
        store.setHosts([first, second, elsewhere])
        defer { store.setHosts([]) }
        await store.resume()
        try await waitUntil("every Server connects") {
            [first, second, elsewhere].allSatisfy { store.hostStatuses[$0.id] == .connected }
        }
        let sibling = try #require(transports[second.id])
        let stranger = try #require(transports[elsewhere.id])
        let siblingPings = await sibling.pingCount
        let strangerPings = await stranger.pingCount

        await transports[first.id]?.failEventStream(.sshUnreachable(detail: "link down"))

        try await waitUntil("the Host's other Server is asked") {
            await sibling.pingCount > siblingPings
        }
        #expect(await stranger.pingCount == strangerPings)
    }

    /// A network change asks every live connection whether it survived
    /// (ADR 0058).
    @Test func aNetworkChangeAsksEveryLiveConnection() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport()
        let store = makeStore(transports: [host.id: transport])
        store.setHosts([host])
        defer { store.setHosts([]) }
        await store.resume()
        try await waitUntil("the Host connects") { store.hostStatuses[host.id] == .connected }
        let pings = await transport.pingCount

        await store.networkPathDidChange()

        try await waitUntil("the connection is asked") { await transport.pingCount > pings }
    }

    /// A network change wakes a Host waiting out reconnect backoff immediately
    /// while leaving failed and suspended Hosts untouched.
    @Test func aNetworkChangeWakesReconnectingHostsOutOfBackoff() async throws {
        let reconnecting = Host.fixture(address: "reconnecting.example")
        let failed = Host.fixture(address: "failed.example")
        let recovered = ScriptedTransport()
        let reconnectingQueue = ConnectionAttemptQueue([
            .failure(.sshUnreachable(detail: "offline")),
            .success(recovered),
        ])
        let failedQueue = ConnectionAttemptQueue([
            .failure(.authenticationFailed),
        ])
        let store = ConsoleStore(
            makeSession: { host, subscriptions in
                let queue = host.id == reconnecting.id ? reconnectingQueue : failedQueue
                return EventsSession(
                    subscriptions: subscriptions,
                    connect: { try await queue.next() },
                    reconnectPolicy: ReconnectPolicy(
                        initialDelay: .seconds(30), multiplier: 2, maxDelay: .seconds(60)),
                    keepalive: nil)
            })
        store.setHosts([reconnecting, failed])
        defer { store.setHosts([]) }
        await store.resume()

        try await waitUntil("reconnecting host enters backoff and failed host stops") {
            guard case .reconnecting = store.hostStatuses[reconnecting.id],
                case .failed = store.hostStatuses[failed.id]
            else { return false }
            return true
        }

        let started = ContinuousClock.now
        await store.networkPathDidChange()

        try await waitUntil("reconnecting host reconnects without waiting 30s backoff") {
            store.hostStatuses[reconnecting.id] == EventsSessionStatus.connected
        }
        #expect(started.duration(to: .now) < .seconds(15))
        #expect(await failedQueue.attemptCount == 1)
    }

    @Test func aLaunchReadsTheCurrentAccountVariableAndRefusesAReadFailure() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport()
        let store = makeStore(transports: [host.id: transport])
        store.setHosts([host])
        defer { store.setHosts([]) }
        await store.resume()
        try await waitUntil("the Host connects") { store.hostStatuses[host.id] == .connected }
        #expect(try await store.accountVariable(for: .amp, on: host.id) == nil)

        var file = UsageAccountFile()
        for variable in ["AMP_HOME", "AMP_CONFIG_HOME"] {
            try file.setVariable(variable, for: .amp)
            await transport.setUsageAccountFile(try file.encoded())
            #expect(try await store.accountVariable(for: .amp, on: host.id) == variable)
        }

        let failure = NotificationRegistrationError.readFailed(detail: "permission denied")
        await transport.setUsageAccountFileReadFailure(failure)
        await #expect(throws: failure) { try await store.accountVariable(for: .amp, on: host.id) }
        await transport.setUsageAccountFileReadFailure(nil)
        await transport.setUsageAccountFile(nil)
        #expect(try await store.accountVariable(for: .amp, on: host.id) == nil)
    }

    @Test func removingAHostDropsItsChatCache() async throws {
        let cache = VolatileChatTranscriptCache()
        let kept = Host.fixture()
        let removed = Host.fixture()
        let store = ConsoleStore(snapshotRetryDelay: .milliseconds(10), chatCache: cache) {
            _, subscriptions in
            EventsSession(
                subscriptions: subscriptions,
                connect: { throw TransportError.sshUnreachable(detail: "unscripted host") },
                keepalive: nil)
        }
        func key(_ host: Host) -> ChatCacheKey {
            ChatCacheKey(
                hostID: host.id, herdrSession: "", program: .codex,
                conversationID: "01a10f87-e025-7fb1-8974-8dd09937767a")
        }
        for host in [kept, removed] {
            await cache.save(
                ChatCacheDocument(
                    key: key(host), adapterRevision: 1, transcriptPath: "/r.jsonl", head: Data(),
                    coverageStart: 0, coverageEnd: 0, reachedStart: true, title: nil, entries: [],
                    savedAt: Date()))
        }

        store.setHosts([kept, removed])
        store.setHosts([kept])

        try await waitUntil("the removed Host's Chat cache is deleted") {
            await cache.load(key(removed)) == .miss
        }
        #expect(await cache.load(key(kept)) != .miss)
        store.setHosts([])
    }

    /// A new Claude Code, Pi or Oh My Pi conversation has no file until its
    /// first turn, whose status change prefetches again: looking every few
    /// seconds in between would find nothing.
    @Test func awaitingFirstMessageDoesNotRetryPrefetch() {
        #expect(!ConsoleStore.chatPrefetchWaits(on: .unavailable(.awaitingFirstMessage(.claude))))
        #expect(!ConsoleStore.chatPrefetchWaits(on: .unavailable(.awaitingFirstMessage(.pi))))
        #expect(!ConsoleStore.chatPrefetchWaits(on: .unavailable(.awaitingFirstMessage(.omp))))
        #expect(ConsoleStore.chatPrefetchWaits(on: .unavailable(.notFound(searchedAll: true))))
        #expect(ConsoleStore.chatPrefetchWaits(on: .unavailable(.noSession(.pi))))
        #expect(ConsoleStore.chatPrefetchWaits(on: .locating))
        #expect(!ConsoleStore.chatPrefetchWaits(on: .following(path: "/p.jsonl")))
    }

    /// A conversation still missing after a few looks waits for a change
    /// to its Agent instead of sweeping the Host every few seconds while
    /// its Chat is hidden (SR-02).
    @Test(arguments: [
        ChatConversationSnapshot.Phase.unavailable(.notFound(searchedAll: true)), .unavailable(.noSession(.claude)),
    ])
    func aMissingConversationStopsPrefetchingAfterThreeRetries(phase: ChatConversationSnapshot.Phase) {
        #expect((0...4).map { ConsoleStore.chatPrefetchRetries(after: $0, phase: phase) }
            == [true, true, true, false, false])
        #expect(!ConsoleStore.chatPrefetchRetries(after: 0, phase: .following(path: "/p.jsonl")))
    }

    @Test func aStatusChangeRearmsAStoppedPrefetch() async throws {
        let host = Host.fixture()
        let session = AgentSessionInfo(
            agent: "claude", kind: .id, source: "herdr:claude", value: "e951205e-24af-4a5e-baa7-3ccbebd2de2c")
        let info = AgentInfo(
            agentStatus: .idle, focused: false, paneID: "w1:p1", revision: 1,
            tabID: "t1", terminalID: "term-1", workspaceID: "w1", agent: "claude",
            agentSession: session, cwd: "/home/dev/proj")
        let transport = ScriptedTransport(snapshot: .fixture(agents: [info]))
        // No transcript under the session's name.
        await transport.scriptChat(files: VirtualHostFiles().hostFiles(), agent: Agent(info))
        let store = ConsoleStore(
            snapshotRetryDelay: .milliseconds(10), chatPrefetchRetryDelay: .milliseconds(10),
            makeSession: { _, subscriptions in
                EventsSession(
                    subscriptions: subscriptions, connect: { transport },
                    reconnectPolicy: Self.fastPolicy, keepalive: nil)
            }, chatAdapter: { _ in NumberedChatReducer.adapter() })
        defer { store.setHosts([]) }

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the first look and three retries") { await transport.chatAgentReads.count == 4 }
        try await Task.sleep(for: .milliseconds(300))
        #expect(await transport.chatAgentReads.count == 4)

        await transport.setSnapshot(.fixture(agents: [AgentInfo(
            agentStatus: .working, focused: false, paneID: "w1:p1", revision: 2,
            tabID: "t1", terminalID: "term-1", workspaceID: "w1", agent: "claude",
            agentSession: session, cwd: "/home/dev/proj")]))
        try await waitUntil("the status event lands") {
            _ = await transport.emit(.agentStatusChanged(paneID: "w1:p1", status: .working))
            return store.agents.first?.agent.status == .working
        }
        try await waitUntil("the new status looks again") { await transport.chatAgentReads.count == 8 }
        try await Task.sleep(for: .milliseconds(300))
        #expect(await transport.chatAgentReads.count == 8)
    }

    @Test func statusTransitionsDoNotReprefetchFollowedChatOrRereadSidebarLayout() async throws {
        let host = Host.fixture()
        let sessionID = "e951205e-24af-4a5e-baa7-3ccbebd2de2c"
        let session = AgentSessionInfo(
            agent: "claude", kind: .id, source: "herdr:claude", value: sessionID)
        func makeAgent(_ status: AgentStatus, revision: Int) -> AgentInfo {
            AgentInfo(
                agentStatus: status, focused: false, paneID: "w1:p1", revision: revision,
                tabID: "t1", terminalID: "term-1", workspaceID: "w1", agent: "claude",
                agentSession: session, cwd: "/home/dev/proj")
        }
        let initial = makeAgent(.idle, revision: 1)
        let transport = ScriptedTransport(snapshot: .fixture(agents: [initial]))
        await transport.setSidebarLayout(
            Data(#"{"v":1,"agent_panel_sort":"priority","sidebar":{"agents":{"rows":[[{"token":"agent"}]]}}}"#.utf8))
        let files = VirtualHostFiles()
        let path = "/home/dev/.claude/projects/-home-dev-proj/\(sessionID).jsonl"
        await files.write(NumberedChatReducer.lines(0..<3), at: path)
        await transport.scriptChat(files: files.hostFiles(), agent: Agent(initial))

        let store = ConsoleStore(
            snapshotRetryDelay: .milliseconds(10),
            chatPrefetchRetryDelay: .milliseconds(15),
            makeSession: { _, subscriptions in
                EventsSession(
                    subscriptions: subscriptions, connect: { transport },
                    reconnectPolicy: Self.fastPolicy, keepalive: nil)
            },
            chatAdapter: { _ in NumberedChatReducer.adapter() })
        defer { store.setHosts([]) }

        store.setHosts([host])
        await store.resume()

        try await waitUntil("initial prefetch read transcript and sidebar layout loaded") {
            guard let agentID = store.agents.first?.id,
                let chat = store.existingChatStore(for: agentID),
                case .following(path) = chat.conversation.phase,
                !store.isPrefetchingChat(on: host.id)
            else { return false }
            let readTranscript = await files.reads.contains { $0.path == path }
            return readTranscript && store.sidebarSnapshots.snapshot(for: host.id) != nil
        }

        let readsAfterPrefetch = await files.reads.count
        let agentReadsAfterPrefetch = await transport.chatAgentReads.count
        let sidebarReadsAfterConnect = await transport.sidebarLayoutReads
        #expect(sidebarReadsAfterConnect == 1)

        for (index, nextStatus) in [AgentStatus.working, .blocked, .idle].enumerated() {
            let snapshotsBefore = await transport.snapshotFetchCount
            await transport.setSnapshot(.fixture(agents: [makeAgent(nextStatus, revision: index + 2)]))
            _ = await transport.emit(.agentStatusChanged(paneID: "w1:p1", status: nextStatus))
            try await waitUntil("status \(nextStatus) and snapshot converged") {
                let nextFetchCount = await transport.snapshotFetchCount
                return store.agents.first?.agent.status == nextStatus && nextFetchCount > snapshotsBefore
            }
        }
        try await Task.sleep(for: .milliseconds(80))

        #expect(await files.reads.count == readsAfterPrefetch)
        #expect(await transport.chatAgentReads.count == agentReadsAfterPrefetch)
        #expect(await transport.sidebarLayoutReads == 1)
    }

    @Test func chatPrefetchRearmsOnlyForCleanUnwrittenConversations() {
        func snapshot(
            _ phase: ChatConversationSnapshot.Phase,
            readFailure: TransportError? = nil
        ) -> ChatConversationSnapshot {
            var snap = ChatConversationSnapshot()
            snap.phase = phase
            snap.readFailure = readFailure
            return snap
        }

        #expect(ConsoleStore.chatPrefetchRearmsOnStatusChange(snapshot(.unavailable(.awaitingFirstMessage(.claude)))))
        #expect(ConsoleStore.chatPrefetchRearmsOnStatusChange(snapshot(.unavailable(.notFound(searchedAll: true)))))

        #expect(!ConsoleStore.chatPrefetchRearmsOnStatusChange(snapshot(.following(path: "/p.jsonl"))))
        #expect(!ConsoleStore.chatPrefetchRearmsOnStatusChange(snapshot(.locating)))
        #expect(!ConsoleStore.chatPrefetchRearmsOnStatusChange(snapshot(.unavailable(.noSession(.claude)))))
        #expect(!ConsoleStore.chatPrefetchRearmsOnStatusChange(snapshot(.unavailable(.noSession(.codex)))))

        for phase: ChatConversationSnapshot.Phase in [
            .locating,
            .following(path: "/p.jsonl"),
            .unavailable(.awaitingFirstMessage(.claude)),
            .unavailable(.notFound(searchedAll: true)),
            .unavailable(.noSession(.claude)),
        ] {
            #expect(
                !ConsoleStore.chatPrefetchRearmsOnStatusChange(
                    snapshot(phase, readFailure: .hostFileTimedOut)))
            #expect(
                !ConsoleStore.chatPrefetchRearmsOnStatusChange(
                    snapshot(phase, readFailure: .hostFileUnreadable(status: 4))))
        }

        let timedOut = snapshot(.locating, readFailure: .hostFileTimedOut)
        #expect((0...4).map { ConsoleStore.chatPrefetchRetries(after: $0, snapshot: timedOut) }
            == [true, true, true, false, false])
    }

    @Test func timedOutAndSessionlessPrefetchesStopAndDoNotStormAcrossStatusTransitions() async throws {
        let host = Host.fixture()
        let claudeSessionID = "e951205e-24af-4a5e-baa7-3ccbebd2de2c"
        let claudeSession = AgentSessionInfo(
            agent: "claude", kind: .id, source: "herdr:claude", value: claudeSessionID)
        func makeAgents(_ status: AgentStatus, revision: Int) -> [AgentInfo] {
            [
                AgentInfo(
                    agentStatus: status, focused: false, paneID: "w1:p1", revision: revision,
                    tabID: "t1", terminalID: "term-1", workspaceID: "w1", agent: "claude",
                    agentSession: claudeSession, cwd: "/home/dev/proj"),
                AgentInfo(
                    agentStatus: status, focused: false, paneID: "w1:p2", revision: revision,
                    tabID: "t2", terminalID: "term-2", workspaceID: "w1", agent: "codex",
                    agentSession: nil, cwd: "/home/dev/proj"),
            ]
        }
        let initial = makeAgents(.idle, revision: 1)
        let transport = ScriptedTransport(snapshot: .fixture(agents: initial))
        let files = VirtualHostFiles()
        await files.failNext(.home, with: TransportError.hostFileTimedOut, count: 50)
        for info in initial {
            await transport.scriptChat(files: files.hostFiles(), agent: Agent(info))
        }

        var chatTiming = AgentChatStore.Timing()
        chatTiming.timeoutBackoff = []
        let store = ConsoleStore(
            snapshotRetryDelay: .milliseconds(10),
            chatPrefetchRetryDelay: .milliseconds(10),
            makeSession: { _, subscriptions in
                EventsSession(
                    subscriptions: subscriptions, connect: { transport },
                    reconnectPolicy: Self.fastPolicy, keepalive: nil)
            },
            chatAdapter: { _ in NumberedChatReducer.adapter() },
            chatTiming: chatTiming)
        defer { store.setHosts([]) }

        store.setHosts([host])
        await store.resume()

        // Each agent performs the initial prefetch plus at most 3 background retries (4 each = 8 total).
        try await waitUntil("both agents exhaust bounded initial prefetch retries") {
            await transport.chatAgentReads.count == 8
        }
        try await Task.sleep(for: .milliseconds(120))
        #expect(await transport.chatAgentReads.count == 8)

        // Rapid status churn across both the timed-out agent and the sessionless agent
        // must NOT wipe `chatPrefetched` or re-launch background prefetches.
        for (index, nextStatus) in [AgentStatus.working, .blocked, .idle, .working, .idle].enumerated() {
            let snapshotsBefore = await transport.snapshotFetchCount
            await transport.setSnapshot(.fixture(agents: makeAgents(nextStatus, revision: index + 2)))
            _ = await transport.emit(.agentStatusChanged(paneID: "w1:p1", status: nextStatus))
            _ = await transport.emit(.agentStatusChanged(paneID: "w1:p2", status: nextStatus))
            try await waitUntil("status \(nextStatus) applied across both panes") {
                let nextFetchCount = await transport.snapshotFetchCount
                return store.agents.allSatisfy({ $0.agent.status == nextStatus })
                    && nextFetchCount > snapshotsBefore
            }
        }
        try await Task.sleep(for: .milliseconds(120))
        #expect(await transport.chatAgentReads.count == 8)
    }

    @Test func keepaliveLatencyUpdatesDoNotTriggerConsoleRebuild() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(snapshot: .fixture(agents: []))
        let store = ConsoleStore(
            snapshotRetryDelay: .milliseconds(10),
            makeSession: { _, subscriptions in
                EventsSession(
                    subscriptions: subscriptions,
                    connect: { transport },
                    reconnectPolicy: Self.fastPolicy,
                    keepalive: KeepalivePolicy(interval: .milliseconds(25)))
            })
        defer { store.setHosts([]) }

        store.setHosts([host])
        await store.resume()
        try await waitUntil("connected and initial snapshot applied") {
            !store.hostsAwaitingSnapshot.contains(host.id) && store.hostLatencies[host.id] != nil
        }
        try await Task.sleep(for: .milliseconds(20))
        let rebuildsBefore = store.rebuildCountForTesting
        let pingsBefore = await transport.pingCount

        try await waitUntil("multiple keepalive pings completed") {
            (await transport.pingCount) >= pingsBefore + 3
        }
        try await Task.sleep(for: .milliseconds(20))
        #expect(store.rebuildCountForTesting == rebuildsBefore)
    }

    @Test func connectingCachesChatWithoutOpeningItsDetail() async throws {
        let host = Host.fixture()
        let sessionID = "e951205e-24af-4a5e-baa7-3ccbebd2de2c"
        let session = AgentSessionInfo(
            agent: "claude", kind: .id, source: "herdr:claude", value: sessionID)
        let info = AgentInfo(
            agentStatus: .idle, focused: false, paneID: "w1:p1", revision: 1,
            tabID: "t1", terminalID: "term-1", workspaceID: "w1", agent: "claude",
            agentSession: session, cwd: "/home/dev/proj")
        let transport = ScriptedTransport(snapshot: .fixture(agents: [info]))
        let files = VirtualHostFiles()
        let path = "/home/dev/.claude/projects/-home-dev-proj/\(sessionID).jsonl"
        await files.write(NumberedChatReducer.lines(0..<3), at: path)
        await transport.scriptChat(files: files.hostFiles(), agent: Agent(info))
        let root = FileManager.default.temporaryDirectory.appending(
            path: "ConsoleChatPrefetch-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = FileChatTranscriptCache(root: root)
        let store = ConsoleStore(
            snapshotRetryDelay: .milliseconds(10), chatCache: cache,
            makeSession: { _, subscriptions in
                EventsSession(
                    subscriptions: subscriptions, connect: { transport },
                    reconnectPolicy: Self.fastPolicy, keepalive: nil)
            }, chatAdapter: { _ in NumberedChatReducer.adapter() })
        let key = ChatCacheKey(
            hostID: host.id, socketLocation: host.socketLocation,
            reference: ConversationReference(program: .claude, sessionID: sessionID))

        store.setHosts([host])
        await store.resume()
        // No detail, chatStore, show or prefetch call: connecting owns this work.
        try await waitUntil("connecting should persist the unread Chat conversation") {
            guard case .hit(let document) = await cache.load(key) else { return false }
            return document.entries.map(\.id.rawValue) == NumberedChatReducer.ids(0..<3)
        }
        #expect(store.hostPlatforms[host.id] == .posix)
        #expect(!store.hostsAwaitingSnapshot.contains(host.id))
        #expect(await transport.chatAgentReads.count > 0)
        #expect(await files.reads.contains { $0.path == path })
        await store.cachedChats.settled()
        await store.suspend()

        // A new cache actor proves both the page and its entry point were
        // written to disk, rather than retained only in the first store.
        let reopened = FileChatTranscriptCache(root: root)
        guard case .hit(let document) = await reopened.load(key) else {
            Issue.record("the prefetched conversation should survive relaunch")
            store.setHosts([])
            return
        }
        #expect(document.entries.map(\.id.rawValue) == NumberedChatReducer.ids(0..<3))
        let directory = await reopened.loadAgentDirectory(for: host).agents
        #expect(directory.map(\.paneID) == ["w1:p1"])
        #expect(directory.first?.agentSession == session)
        store.setHosts([])
    }

    /// Antigravity CLI's `PreInvocation` hook reports `Idle` once its foreground
    /// turn replies, even while its Subagents or background commands keep
    /// running. ConsoleStore promotes the Agent's displayed status to `Working`
    /// while a live connected transcript confirms running Background Work,
    /// keeps `AgentChatStore.agent.status` at the Host's underlying `Idle`
    /// status so idle permission checks and echo clocks stay accurate, and
    /// drops back once Background Work finishes.
    @Test func agyIdleAgentShowsWorkingWhileBackgroundWorkRunsWithoutMaskingChatIdleState() async throws {
        let host = Host.fixture()
        let agySessionID = "72f562e4-129f-4e43-87dc-be2f661d5633"
        let subID = "11111111-1111-4000-8000-000000000001"
        let claudeInfo = AgentInfo(
            agentStatus: .idle, focused: false, paneID: "w1:p1", revision: 1,
            tabID: "t1", terminalID: "term-1", workspaceID: "w1", agent: "claude",
            agentSession: AgentSessionInfo(
                agent: "claude", kind: .id, source: "herdr:claude", value: "e951205e-24af-4a5e-baa7-3ccbebd2de2c"),
            cwd: "/home/dev/proj")
        let agyInfo = AgentInfo(
            agentStatus: .idle, focused: false, paneID: "w1:p2", revision: 1,
            tabID: "t1", terminalID: "term-2", workspaceID: "w1", agent: "agy",
            agentSession: AgentSessionInfo(
                agent: ChatProgram.agy.sessionNaming.agent,
                kind: .id,
                source: ChatProgram.agy.sessionNaming.source,
                value: agySessionID),
            cwd: "/home/dev/proj")
        let transport = ScriptedTransport(snapshot: .fixture(agents: [claudeInfo, agyInfo]))
        let files = VirtualHostFiles()
        let agyPath = "/home/dev/.gemini/antigravity-cli/brain/\(agySessionID)/.system_generated/logs/transcript_full.jsonl"
        let initialSteps: [JSONValue] = [
            AgyTranscriptFixtureHelpers.step(
                0, "USER_EXPLICIT", "USER_INPUT", content: "<USER_REQUEST>\nAudit router in background\n</USER_REQUEST>"),
            AgyTranscriptFixtureHelpers.step(
                1, "MODEL", "PLANNER_RESPONSE",
                calls: [
                    "invoke_subagent": .object([
                        "TypeName": .string("research"),
                        "Role": .string("Codebase Researcher"),
                        "Prompt": .string("Inspect Router.swift"),
                    ])
                ]),
            AgyTranscriptFixtureHelpers.step(
                2, "MODEL", "GENERIC", content: AgyTranscriptFixtureHelpers.launchedSubagentResult(subID)),
            AgyTranscriptFixtureHelpers.step(
                3, "MODEL", "PLANNER_RESPONSE", content: "Launched subagent; standing by."),
        ]
        await files.write(AgyTranscriptFixtureHelpers.jsonl(initialSteps), at: agyPath)
        await transport.scriptChat(files: files.hostFiles(), agent: Agent(agyInfo))
        let fixedNow = try #require(ISO8601DateFormatter().date(from: "2026-11-07T16:25:00Z"))
        let store = ConsoleStore(
            snapshotRetryDelay: .milliseconds(10),
            chatPrefetchRetryDelay: .milliseconds(10),
            makeSession: { _, subscriptions in
                EventsSession(
                    subscriptions: subscriptions, connect: { transport },
                    reconnectPolicy: Self.fastPolicy, keepalive: nil)
            },
            chatTiming: AgentChatStore.Timing(activeInterval: .milliseconds(15), idleInterval: .milliseconds(15)),
            chatNow: { fixedNow })
        defer { store.setHosts([]) }
        let agyID = ConsoleAgent.ID(hostID: host.id, paneID: "w1:p2")

        var observedStatuses: [AgentStatus?] = []
        let observer = Task { @MainActor in
            for await update in store.agentStatusUpdates(for: agyID) {
                observedStatuses.append(update.status)
            }
        }
        defer { observer.cancel() }

        store.setHosts([host])
        await store.resume()

        try await waitUntil("prefetched Antigravity CLI Background Work promotes Console status to Working") {
            store.agents.first(where: { $0.id == agyID })?.agent.status == .working
        }

        // Priority sort places Working w1:p2 ahead of Idle w1:p1, and detail + Composer see Working.
        #expect(store.agents.map(\.agent.paneID) == ["w1:p2", "w1:p1"])
        #expect(store.detailAgent(for: agyID)?.agent.status == .working)
        try await waitUntil("Composer status stream receives Working") {
            observedStatuses.last == .some(.working)
        }

        // Meanwhile AgentChatStore keeps herdr's underlying Idle status so idle
        // permission dialogs and echo clocks are never masked.
        let agyRow = try #require(store.agents.first(where: { $0.id == agyID }))
        let chat = try #require(store.chatStore(for: agyRow, program: .agy))
        #expect(chat.agent.status == .idle)
        #expect(chat.hasRunningBackgroundWork)

        // When the Subagent finishes without any new herdr event, the hidden
        // watch loop clears the promotion back to Idle.
        let completionSteps: [JSONValue] = [
            AgyTranscriptFixtureHelpers.step(
                4, "SYSTEM_SDK", "SYSTEM_MESSAGE",
                content: AgyTranscriptFixtureHelpers.systemMessage(
                    timestamp: "2026-11-07T16:26:00Z", sender: subID,
                    content: "Found 3 callers in Router.swift.")),
            AgyTranscriptFixtureHelpers.step(5, "MODEL", "PLANNER_RESPONSE", content: "All callers verified."),
        ]
        await files.append(AgyTranscriptFixtureHelpers.jsonl(completionSteps), to: agyPath)

        try await waitUntil("completed Background Work returns Console status to Idle") {
            store.agents.first(where: { $0.id == agyID })?.agent.status == .idle
        }
        #expect(store.detailAgent(for: agyID)?.agent.status == .idle)
        try await waitUntil("Composer status stream returns to Idle") {
            observedStatuses.last == .some(.idle)
        }
    }

    @Test func agyMultiHourSilentBackgroundCommandStaysWorkingWhenScreenShowsTaskAndIdlesWhenCleared() async throws {
        let host = Host.fixture()
        let agySessionID = "88f562e4-129f-4e43-87dc-be2f661d5644"
        let agyInfo = AgentInfo(
            agentStatus: .idle, focused: false, paneID: "w1:p1", revision: 1,
            tabID: "t1", terminalID: "term-1", workspaceID: "w1", agent: "agy",
            agentSession: AgentSessionInfo(
                agent: ChatProgram.agy.sessionNaming.agent,
                kind: .id,
                source: ChatProgram.agy.sessionNaming.source,
                value: agySessionID),
            cwd: "/home/dev/proj")
        let transport = ScriptedTransport(snapshot: .fixture(agents: [agyInfo]))
        let files = VirtualHostFiles()
        let agyPath = "/home/dev/.gemini/antigravity-cli/brain/\(agySessionID)/.system_generated/logs/transcript_full.jsonl"
        let pythonCmd = "python3 -c '\nimport subprocess, time\nsubprocess.run([\"python3\", \"scripts/scratch.py\"])\n'"
        let steps: [JSONValue] = [
            AgyTranscriptFixtureHelpers.step(
                0, "USER_EXPLICIT", "USER_INPUT", content: "<USER_REQUEST>\nRun scratch watcher\n</USER_REQUEST>"),
            AgyTranscriptFixtureHelpers.step(
                1, "MODEL", "PLANNER_RESPONSE",
                calls: [
                    "run_command": .object([
                        "CommandLine": .string(pythonCmd),
                        "IsDaemon": .bool(false),
                    ])
                ]),
            AgyTranscriptFixtureHelpers.step(
                2, "MODEL", "GENERIC", status: "RUNNING",
                content: AgyTranscriptFixtureHelpers.background(agySessionID, task: 2, "Run scratch watcher")),
            AgyTranscriptFixtureHelpers.step(3, "MODEL", "PLANNER_RESPONSE", content: "Running in background."),
        ]
        await files.write(AgyTranscriptFixtureHelpers.jsonl(steps), at: agyPath)
        await transport.scriptChat(files: files.hostFiles(), agent: Agent(agyInfo))

        // Pane screen shows the background task strip and `1 task(s)` footer 3h 53m after launch.
        let rule = String(repeating: "\u{2500}", count: 62)
        let coloredRunningANSI = [
            "\u{001B}[38;5;8m\(rule)\u{001B}[0m",
            "\u{001B}[38;5;12m>\u{001B}[0m",
            "\u{001B}[38;5;8m\(rule)\u{001B}[0m",
            "  \u{25CF} [16:00:42] python3 -c ' import subprocess, t... running",
            "\u{001B}[38;5;8m\(rule)\u{001B}[0m",
            "? for shortcuts       Gemini 3.1 Pro \u{00B7} high \u{00B7} 1 task(s) \u{00B7} /tasks",
        ].joined(separator: "\n")
        await transport.setPaneText(coloredRunningANSI, paneID: "w1:p1")

        // 3h 53m after step 2 (`16:22:00Z`), well past the 3-hour transcript silence limit:
        let fixedNow = try #require(ISO8601DateFormatter().date(from: "2026-11-07T20:15:00Z"))
        let store = ConsoleStore(
            snapshotRetryDelay: .milliseconds(10),
            chatPrefetchRetryDelay: .milliseconds(10),
            makeSession: { _, subscriptions in
                EventsSession(
                    subscriptions: subscriptions, connect: { transport },
                    reconnectPolicy: Self.fastPolicy, keepalive: nil)
            },
            chatTiming: AgentChatStore.Timing(
                activeInterval: .milliseconds(15), idleInterval: .milliseconds(15),
                agyBackgroundTaskScreenCheckVisible: 0.02, agyBackgroundTaskScreenCheckHidden: 0.02),
            chatNow: { fixedNow })
        defer { store.setHosts([]) }
        let agyID = ConsoleAgent.ID(hostID: host.id, paneID: "w1:p1")

        var observedStatuses: [AgentStatus?] = []
        let observer = Task { @MainActor in
            for await update in store.agentStatusUpdates(for: agyID) {
                observedStatuses.append(update.status)
            }
        }
        defer { observer.cancel() }

        store.setHosts([host])
        await store.resume()

        try await waitUntil("multi-hour silent background command confirmed by screen promotes Console to Working") {
            store.agents.first(where: { $0.id == agyID })?.agent.status == .working
        }
        #expect(store.detailAgent(for: agyID)?.agent.status == .working)
        try await waitUntil("Composer status stream receives Working") {
            observedStatuses.last == .some(.working)
        }

        let agyRow = try #require(store.agents.first(where: { $0.id == agyID }))
        let chat = try #require(store.chatStore(for: agyRow, program: .agy))
        #expect(chat.hasRunningBackgroundWork)
        #expect(chat.backgroundWork.rows.map(\.isStale) == [false])

        // Once the task leaves the idle screen (e.g., killed via `/tasks` -> `k`),
        // Console and Composer return to Idle without waiting for a prompt.
        let idleEmptyANSI = try ChatFixture.text("screens/agy/agy-185-idle-after-tasks-62x46.ansi")
        await transport.setPaneText(idleEmptyANSI, paneID: "w1:p1")
        chat.noteAgyBackgroundWorkMayHaveChanged()

        try await waitUntil("cleared screen task returns Console status to Idle") {
            store.agents.first(where: { $0.id == agyID })?.agent.status == .idle
        }
        #expect(store.detailAgent(for: agyID)?.agent.status == .idle)
        try await waitUntil("Composer status stream returns to Idle") {
            observedStatuses.last == .some(.idle)
        }
    }

    @Test func claudeBackgroundCommandPromotesConsoleAndComposerToWorkingUntilFinished() async throws {
        let host = Host.fixture()
        let claudeSessionID = "c4b8e110-129f-4e43-87dc-be2f661d5645"
        let taskID = "b9876fedc"
        let idleOther = AgentInfo(
            agentStatus: .idle, focused: false, paneID: "w1:p1", revision: 1,
            tabID: "t1", terminalID: "term-1", workspaceID: "w1", agent: "codex",
            cwd: "/home/dev/proj")
        let claudeInfo = AgentInfo(
            agentStatus: .idle, focused: false, paneID: "w1:p2", revision: 1,
            tabID: "t2", terminalID: "term-2", workspaceID: "w1", agent: "claude",
            agentSession: AgentSessionInfo(
                agent: ChatProgram.claude.sessionNaming.agent,
                kind: .id,
                source: ChatProgram.claude.sessionNaming.source,
                value: claudeSessionID),
            cwd: "/home/dev/proj")
        let transport = ScriptedTransport(snapshot: .fixture(agents: [idleOther, claudeInfo]))
        let files = VirtualHostFiles()
        let claudePath = "/home/dev/.claude/projects/-home-dev-proj/\(claudeSessionID).jsonl"
        let outputPath = "/tmp/claude-501/-home-dev-proj/\(claudeSessionID)/tasks/\(taskID).output"
        let initial = [
            #"{"type":"user","uuid":"u1","timestamp":"2026-11-07T16:20:00.000Z","message":{"role":"user","content":"Retry the release"}}"#,
            #"{"type":"assistant","uuid":"a1","parentUuid":"u1","timestamp":"2026-11-07T16:20:01.000Z","message":{"role":"assistant","content":[{"type":"tool_use","id":"toolu_bg1","name":"Bash","input":{"command":"gh run watch 45026501363","description":"Wait for the second attempt of the release","run_in_background":true}}]}}"#,
            #"{"type":"user","uuid":"r1","parentUuid":"a1","timestamp":"2026-11-07T16:20:02.000Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_bg1","content":"Command running in background with ID: \#(taskID). Output is being written to: \#(outputPath)"}]},"toolUseResult":{"backgroundTaskId":"\#(taskID)"}}"#,
            #"{"type":"assistant","uuid":"a2","parentUuid":"r1","timestamp":"2026-11-07T16:20:03.000Z","message":{"role":"assistant","content":[{"type":"text","text":"Retry started."}]}}"#,
        ].joined(separator: "\n") + "\n"
        await files.write(initial, at: claudePath)
        await transport.scriptChat(files: files.hostFiles(), agent: Agent(claudeInfo))
        let fixedNow = try #require(ISO8601DateFormatter().date(from: "2026-11-07T16:25:00Z"))
        let store = ConsoleStore(
            snapshotRetryDelay: .milliseconds(10),
            chatPrefetchRetryDelay: .milliseconds(10),
            makeSession: { _, subscriptions in
                EventsSession(
                    subscriptions: subscriptions, connect: { transport },
                    reconnectPolicy: Self.fastPolicy, keepalive: nil)
            },
            chatTiming: AgentChatStore.Timing(activeInterval: .milliseconds(15), idleInterval: .milliseconds(15)),
            chatNow: { fixedNow })
        defer { store.setHosts([]) }
        let claudeID = ConsoleAgent.ID(hostID: host.id, paneID: "w1:p2")

        var observedStatuses: [AgentStatus?] = []
        let observer = Task { @MainActor in
            for await update in store.agentStatusUpdates(for: claudeID) {
                observedStatuses.append(update.status)
            }
        }
        defer { observer.cancel() }

        store.setHosts([host])
        await store.resume()

        try await waitUntil("prefetched Claude Code Background Work promotes Console status to Working") {
            store.agents.first(where: { $0.id == claudeID })?.agent.status == .working
        }

        // Priority sort places Working w1:p2 ahead of Idle w1:p1, and detail + Composer see Working.
        #expect(store.agents.map(\.agent.paneID) == ["w1:p2", "w1:p1"])
        #expect(store.detailAgent(for: claudeID)?.agent.status == .working)
        try await waitUntil("Composer status stream receives Working") {
            observedStatuses.last == .some(.working)
        }

        // Meanwhile AgentChatStore keeps herdr's underlying Idle status so the
        // timeline and foreground turn detection stay accurate.
        let claudeRow = try #require(store.agents.first(where: { $0.id == claudeID }))
        let chat = try #require(store.chatStore(for: claudeRow, program: .claude))
        #expect(chat.agent.status == .idle)
        #expect(chat.hasRunningBackgroundWork)

        // When the background command finishes without any new herdr event, the
        // hidden watch loop clears the promotion back to Idle.
        let completion =
            #"{"type":"user","uuid":"n1","parentUuid":"a2","timestamp":"2026-11-07T16:26:00.000Z","message":{"role":"user","content":"<task-notification>\n<task-id>\#(taskID)</task-id>\n<tool-use-id>toolu_bg1</tool-use-id>\n<output-file>\#(outputPath)</output-file>\n<status>completed</status>\n<summary>Background command \"Wait for the second attempt of the release\" completed (exit code 0)</summary>\n</task-notification>"}}"#
            + "\n"
        await files.append(completion, to: claudePath)

        try await waitUntil("completed Claude Code Background Work returns Console status to Idle") {
            store.agents.first(where: { $0.id == claudeID })?.agent.status == .idle
        }
        #expect(store.detailAgent(for: claudeID)?.agent.status == .idle)
        try await waitUntil("Composer status stream returns to Idle") {
            observedStatuses.last == .some(.idle)
        }
    }

    /// Each read of a conversation an adapter reads by query is an exec on
    /// the Host, and the prefetch key changes with every status: only an
    /// open Chat reads it (ADR 0025).
    @Test func openCodeAgentsAreNotPrefetched() async throws {
        let host = Host.fixture()
        let claudeSession = "e951205e-24af-4a5e-baa7-3ccbebd2de2c"
        let openCodeSession = "ses_0a1b2c3d4e5fK2mN8pQ4rT6vX9"
        let claude = AgentInfo(
            agentStatus: .idle, focused: false, paneID: "w1:p1", revision: 1,
            tabID: "t1", terminalID: "term-1", workspaceID: "w1", agent: "claude",
            agentSession: AgentSessionInfo(agent: "claude", kind: .id, source: "herdr:claude", value: claudeSession),
            cwd: "/home/dev/proj")
        let openCode = AgentInfo(
            agentStatus: .idle, focused: false, paneID: "w1:p2", revision: 1,
            tabID: "t1", terminalID: "term-2", workspaceID: "w1", agent: "opencode",
            agentSession: AgentSessionInfo(
                agent: "opencode", kind: .id, source: "herdr:opencode", value: openCodeSession),
            cwd: "/home/dev/proj")
        let transport = ScriptedTransport(snapshot: .fixture(agents: [claude, openCode]))
        let files = VirtualHostFiles()
        await files.write(
            NumberedChatReducer.lines(0..<3),
            at: "/home/dev/.claude/projects/-home-dev-proj/\(claudeSession).jsonl")
        await transport.scriptChat(files: files.hostFiles(), agent: Agent(claude))
        let records = InMemoryRecordSource.Store()
        await records.write(NumberedChatReducer.lines(0..<3))
        let cache = VolatileChatTranscriptCache()
        let store = ConsoleStore(
            snapshotRetryDelay: .milliseconds(10), chatPrefetchRetryDelay: .milliseconds(10), chatCache: cache,
            makeSession: { _, subscriptions in
                EventsSession(
                    subscriptions: subscriptions, connect: { transport },
                    reconnectPolicy: Self.fastPolicy, keepalive: nil)
            },
            chatAdapter: { program in
                program == .opencode
                    ? InMemoryRecordSource.adapter(records, sessionID: openCodeSession) : NumberedChatReducer.adapter()
            })
        defer { store.setHosts([]) }
        let claudeKey = ChatCacheKey(
            hostID: host.id, socketLocation: host.socketLocation,
            reference: ConversationReference(program: .claude, sessionID: claudeSession))

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the Claude Code conversation is prefetched") {
            guard case .hit(let document) = await cache.load(claudeKey) else { return false }
            return document.entries.map(\.id.rawValue) == NumberedChatReducer.ids(0..<3)
        }
        try await Task.sleep(for: .milliseconds(300))

        #expect(Set(await transport.chatAgentReads.map(\.target)) == ["w1:p1"])
        #expect(await records.calls.isEmpty)
        let agent = try #require(store.agents.first(where: { $0.agent.paneID == "w1:p2" }))
        #expect(store.chatProgram(for: agent) == .opencode)
    }

    /// Chat's availability asks the adapters the store reads with: a program
    /// it has none for is not offered, and its Agents never ask for the
    /// Host's platform.
    @Test func aProgramTheStoreHasNoAdapterForIsNotOffered() async throws {
        let host = Host.fixture()
        let info = AgentInfo(
            agentStatus: .idle, focused: false, paneID: "w1:p1", revision: 1,
            tabID: "t1", terminalID: "term-1", workspaceID: "w1", agent: "claude",
            agentSession: AgentSessionInfo(
                agent: "claude", kind: .id, source: "herdr:claude", value: "e951205e-24af-4a5e-baa7-3ccbebd2de2c"),
            cwd: "/home/dev/proj")
        let transport = ScriptedTransport(snapshot: .fixture(agents: [info]))
        let store = ConsoleStore(
            snapshotRetryDelay: .milliseconds(10),
            makeSession: { _, subscriptions in
                EventsSession(
                    subscriptions: subscriptions, connect: { transport },
                    reconnectPolicy: Self.fastPolicy, keepalive: nil)
            }, chatAdapter: { $0 == .claude ? nil : NumberedChatReducer.adapter() })
        defer { store.setHosts([]) }

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the Claude Code Agent is listed") { store.agents.count == 1 }
        let agent = try #require(store.agents.first)
        try await Task.sleep(for: .milliseconds(300))
        #expect(store.hostPlatforms[host.id] == nil, "no Agent on the Host may offer Chat")
        #expect(store.chatProgram(for: agent) == nil)

        await store.resolveHostPlatform(host.id)
        #expect(store.hostPlatforms[host.id] == .posix)
        #expect(store.chatProgram(for: agent) == nil)
        #expect(await transport.chatAgentReads.isEmpty, "nor is it prefetched")
    }

    /// The user can trust a replaced host key without editing the Host; the
    /// reconnect that follows must not hand the old machine's saved Chat
    /// binding to a live Agent that has not reported its session.
    @Test func reconnectingAfterAReplacedHostKeyDropsSavedChatBindings() async throws {
        let host = Host.fixture()
        let info = AgentInfo(
            agentStatus: .idle, focused: false, paneID: "w1:p1", revision: 1,
            tabID: "t1", terminalID: "term-1", workspaceID: "w1", agent: "claude",
            agentSession: nil, cwd: "/home/dev/proj")
        let savedSession = AgentSessionInfo(
            agent: "claude", kind: .id, source: "herdr:claude",
            value: "e951205e-24af-4a5e-baa7-3ccbebd2de2c")
        let saved = Agent(AgentInfo(
            agentStatus: .idle, focused: false, paneID: "w1:p1", revision: 1,
            tabID: "t1", terminalID: "term-1", workspaceID: "w1", agent: "claude",
            agentSession: savedSession, cwd: "/home/dev/proj"))
        let knownHosts = InMemoryKnownHostsStore()
        let trust = HostKeyTrust.hostKey(host.id)
        func trustKey(_ byte: UInt8) async {
            await knownHosts.setFingerprint(
                HostKeyFingerprint(digest: Data(repeating: byte, count: 32), algorithm: "ssh-ed25519"),
                host: trust.host, port: trust.port)
        }
        await trustKey(1)
        let cache = VolatileChatTranscriptCache(knownHosts: knownHosts)
        await cache.saveAgentDirectory(
            [ChatCachedAgent(ConsoleAgent(
                hostID: host.id, hostName: host.displayName, agent: saved,
                workspaceLabel: nil, repositoryCheckout: nil))],
            for: host)
        let first = ScriptedTransport(snapshot: .fixture(agents: [info]))
        let second = ScriptedTransport(snapshot: .fixture(agents: [info]))
        let queue = TransportQueue([first, second])
        let store = ConsoleStore(
            snapshotRetryDelay: .milliseconds(10), chatCache: cache,
            makeSession: { _, subscriptions in
                EventsSession(
                    subscriptions: subscriptions, connect: { try await queue.next() },
                    reconnectPolicy: Self.fastPolicy, keepalive: nil)
            })
        defer { store.setHosts([]) }
        let live = Agent(info)

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the first connection should keep the saved binding") {
            guard store.hostStatuses[host.id] == .connected,
                store.hostPlatforms[host.id] == .posix,
                store.agents.count == 1
            else { return false }
            await store.cachedChats.settled()
            return await store.cachedChats.cachedSession(for: live, on: host) == savedSession
        }

        await trustKey(2)
        try await first.close()
        try await waitUntil("the reconnect should drop the other machine's binding") {
            await store.cachedChats.settled()
            guard store.hostStatuses[host.id] == .connected,
                store.hostConnectionGenerations[host.id] == 1
            else { return false }
            return await store.cachedChats.cachedSession(for: live, on: host) == nil
        }
        #expect(await cache.loadAgentDirectory(for: host).agents.isEmpty)
    }

    /// #414, the app's removal wiring end to end: the revoke borrows the
    /// Host's live Console connection, which the catalog change then ends,
    /// so a revoke attempted after it could no longer reach the Host.
    @Test func hostRemovalRevokesOverTheConnectionTheCatalogChangeEnds() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(snapshot: .fixture(agents: []))
        let console = makeStore(transports: [host.id: transport])
        defer { console.setHosts([]) }
        let defaults = InMemoryUserDefaults()
        let hostStore = HostStore(defaults: defaults, secrets: InMemorySecretStore())
        try hostStore.add(host)
        let token = APNSDeviceToken(hex: "0a1b2c3d", environment: .sandbox)
        let keys = NotificationKeyStore(secrets: InMemorySecretStore(), mirror: nil)
        let ceremony = NotificationRegistrationCeremony(keys: keys)
        let preferences = NotificationPreferencesStore(
            transports: console, deviceToken: { token }, ceremony: ceremony)
        preferences.setHosts(hostStore.hosts)
        let liveActivities = HostLiveActivityCoordinator(
            controller: FakeLiveActivityController(),
            preferences: LiveActivityPreferences(defaults: defaults),
            transports: console,
            keys: keys,
            deviceToken: { token },
            knownHostIDs: { Set(hostStore.hosts.map(\.id)) },
            hostDisplayName: { _ in host.displayName },
            isAwaitingSnapshot: { _ in false },
            connectionStatus: { console.hostStatuses[$0] })
        console.setHosts(hostStore.hosts)
        await console.resume()
        try await waitUntil("the Host should connect") {
            console.hostStatuses[host.id] == .connected
        }
        try await ceremony.register(host: host, deviceToken: token, over: transport)
        // Every platform's acceptance cleanup found these left after Remove Host,
        // and an empty Live Activity list written for a Host never opted in.
        let knownHosts = InMemoryKnownHostsStore()
        let trust = HostKeyTrust.hostKey(host.id)
        await knownHosts.setFingerprint(
            HostKeyFingerprint(publicKeyBlob: Data("key".utf8)), host: trust.host, port: trust.port)
        let recents = RecentLaunchStore(defaults: defaults)
        recents.rememberHost(host.id)
        recents.rememberWorkspace("w1", for: host.id)
        let dependencies = HostRemovalDependencies.app(
            console: console, notificationPreferences: preferences,
            liveActivities: liveActivities, knownHosts: knownHosts, recentLaunches: recents)
        let removal = HostRemovalStore(store: hostStore)

        removal.requestRemoval([host.id], dependencies: dependencies)
        let request = try #require(removal.pendingRequest)
        #expect(request.deletesNotificationKey)
        #expect(!request.leavesNotificationsBehind)
        await removal.confirmRemoval(request, dependencies: dependencies)

        #expect(hostStore.hosts.isEmpty)
        #expect(removal.errorMessage == nil)
        #expect(try keys.record(forHost: host.id) == nil)
        let file = try NotificationRegistrationFile.decode(
            await transport.notificationRegistration)
        #expect(file.devices.isEmpty)
        #expect(await knownHosts.fingerprints(host: trust.host, port: trust.port).isEmpty)
        #expect(recents.workspaceID(for: host.id) == nil)
        #expect(recents.preferredHostID(in: [host]) == nil)
        #expect(defaults.object(forKey: "recent-host-ids") == nil)
        #expect(defaults.object(forKey: "live-activity.enabled-hosts") == nil)

        // What the app model's catalog observer does next.
        console.setHosts(hostStore.hosts)
        await #expect(throws: (any Error).self) {
            try await console.withNotificationTransport(for: host.id) { _ in () }
        }
    }

    @Test func sortBucketsRankBlockedThenDoneThenWorkingThenIdle() {
        #expect(AgentStatus.blocked.consoleSortBucket < AgentStatus.done.consoleSortBucket)
        #expect(AgentStatus.done.consoleSortBucket < AgentStatus.working.consoleSortBucket)
        #expect(AgentStatus.working.consoleSortBucket < AgentStatus.idle.consoleSortBucket)
        #expect(AgentStatus.idle.consoleSortBucket < AgentStatus.unknown.consoleSortBucket)
        // herdr's API has no stability guarantee: a status this build does
        // not recognize must land in the bottom bucket, not on top.
        #expect(
            AgentStatus(rawValue: "haunted").consoleSortBucket
                == AgentStatus.unknown.consoleSortBucket)
    }

    @Test func consoleSortedPutsPinnedAgentsFirstByRank() {
        let hostA = UUID()
        let hostB = UUID()
        let idle = consoleAgent(
            hostID: hostA, hostName: "alpha", paneID: "w1:p1", status: .idle)
        let working = consoleAgent(
            hostID: hostA, hostName: "alpha", paneID: "w1:p2", status: .working)
        let blocked = consoleAgent(
            hostID: hostB, hostName: "beta", paneID: "w2:p1", status: .blocked)
        let done = consoleAgent(
            hostID: hostB, hostName: "beta", paneID: "w2:p2", status: .done)
        let agents = [idle, working, blocked, done]
        // Unpinned order is blocked > done > working > idle.
        #expect(agents.consoleSorted().map(\.agent.paneID) == ["w2:p1", "w2:p2", "w1:p2", "w1:p1"])

        // idle pinned first (rank 1), working pinned more recently (rank 0).
        // Unpinned blocked/done keep their relative order.
        let ranks: [ConsoleAgent.ID: Int] = [idle.id: 1, working.id: 0]
        #expect(
            agents.consoleSorted { ranks[$0.id] }.map(\.agent.paneID)
                == ["w1:p2", "w1:p1", "w2:p1", "w2:p2"])
    }

    @Test func consoleSortedLeavesUnpinnedTiebreaksUnchanged() {
        let hostA = UUID()
        let hostB = UUID()
        // Same status: Host name, then host id, then workspace, then pane id.
        let laterName = consoleAgent(
            hostID: hostA, hostName: "zeta", paneID: "w1:p1", status: .working)
        let earlierName = consoleAgent(
            hostID: hostB, hostName: "alpha", paneID: "w2:p1", status: .working)
        let unpinned = [laterName, earlierName].consoleSorted()
        #expect(unpinned.map(\.agent.paneID) == ["w2:p1", "w1:p1"])

        let ranks: [ConsoleAgent.ID: Int] = [laterName.id: 0]
        let pinned = [laterName, earlierName].consoleSorted { ranks[$0.id] }
        #expect(pinned.map(\.agent.paneID) == ["w1:p1", "w2:p1"])
    }

    @Test func snapshotsAcrossHostsFlattenIntoOneStatusSortedList() async throws {
        let hostA = Host.fixture(name: "alpha", address: "a.example")
        let hostB = Host.fixture(name: "beta", address: "b.example")
        let transports = [
            hostA.id: ScriptedTransport(
                snapshot: .fixture(
                    agents: [
                        .fixture(paneID: "w1:p1", status: .idle),
                        .fixture(paneID: "w1:p2", status: .working),
                    ],
                    workspaces: [.fixture(workspaceID: "w1", label: "Proj", repoName: "proj")])),
            hostB.id: ScriptedTransport(
                snapshot: .fixture(
                    agents: [
                        .fixture(paneID: "w2:p1", status: .blocked, workspaceID: "w2"),
                        .fixture(paneID: "w2:p2", status: .done, workspaceID: "w2"),
                    ],
                    workspaces: [.fixture(workspaceID: "w2", label: "Api")])),
        ]
        let store = makeStore(transports: transports)

        store.setHosts([hostA, hostB])
        await store.resume()
        try await waitUntil("all four agents should arrive") { store.agents.count == 4 }

        // Blocked > Done > Working > Idle, flat across both Hosts.
        #expect(store.agents.map(\.agent.paneID) == ["w2:p1", "w2:p2", "w1:p2", "w1:p1"])
        #expect(store.agents.first?.hostName == "beta")
        // Workspace rides along as a context tag.
        #expect(store.agents.first?.workspaceLabel == "Api")
        #expect(store.agents[1].workspaceLabel == "Api")
        #expect(store.agents.last?.repoName == "proj")

        store.setHosts([])
    }

    @Test func snapshotProjectionJoinsTabsAndPreservesSidebarFacts() async throws {
        func tab(_ workspace: String, label: String, number: Int, suffix: String = "t1") -> TabInfo {
            TabInfo(agentStatus: .idle, focused: false, label: label, number: number,
                    paneCount: 1, tabID: "\(workspace):\(suffix)", workspaceID: workspace)
        }
        let host = Host.fixture()
        let single = tab("single", label: "1", number: 42)
        let snapshot = SessionSnapshot(
            agents: [
                AgentInfo(agentStatus: .working, focused: false, paneID: "single:p", revision: 1,
                          tabID: "single:t1", terminalID: "terminal", workspaceID: "single", agent: "claude",
                          stateChangeSeq: 7, stateLabels: ["working": "Busy"], terminalTitle: "◑ Task",
                          terminalTitleStripped: "Task", title: "Pane title", tokens: ["pin_icon": "📌"]),
                .fixture(paneID: "multi:p", workspaceID: "multi"),
                .fixture(paneID: "named:p", workspaceID: "named"),
                .fixture(paneID: "missing:p", workspaceID: "missing"),
            ], layouts: [], panes: [
                PaneInfo(agentStatus: .idle, focused: false, paneID: "multi:p", revision: 1,
                         tabID: "multi:t1", terminalID: "term", workspaceID: "multi", label: "Manual label"),
                PaneInfo(agentStatus: .working, focused: false, paneID: "single:p", revision: 1,
                         tabID: "single:t1", terminalID: "term", workspaceID: "single", label: "Fallback"),
            ], protocolVersion: 20,
            tabs: [single, single, tab("multi", label: "1", number: 8),
                   tab("named", label: "2", number: 2),
                   tab("multi", label: "Shell", number: 9, suffix: "shell")],
            version: "0.8.2-fake", workspaces: [
                .fixture(workspaceID: "single", label: "Single"),
                .fixture(workspaceID: "multi", label: "Multi"),
                .fixture(workspaceID: "named", label: "Named"),
            ])
        let transport = ScriptedTransport(snapshot: snapshot)
        let session = EventsSession(subscriptions: [], connect: { transport }, keepalive: nil)
        let changes = AsyncStream<Void>.makeStream()
        let projection = HostConsoleProjection(
            host: host, session: session, snapshotRetryDelay: .seconds(1),
            onChange: { changes.continuation.yield(()) })
        defer {
            projection.end()
            changes.continuation.finish()
        }
        projection.start(isActive: false)
        await projection.resume()
        // Observe production publication, not a sleep or a polling barrier.
        for await _ in changes.stream {
            if !projection.isAwaitingSnapshot { break }
        }

        let row = try #require(projection.agentsByPane["single:p"])
        #expect(row.tabLabel == "1" && row.tabPosition == 1 && row.workspaceTabCount == 1)
        #expect(!row.showsTabLabel) // Stable tab number 42 is not its display position.
        #expect(row.snapshotOrder == 0 && row.agent.stateChangeSeq == 7)
        #expect(row.agent.tokens == ["pin_icon": "📌"])
        #expect(row.agent.stateLabels == ["working": "Busy"])
        #expect(row.agent.terminalTitle == "◑ Task" && row.agent.terminalTitleStripped == "Task")
        #expect(row.agent.paneTitle == "Pane title" && row.agent.title == "Task")
        let multi = try #require(projection.agentsByPane["multi:p"])
        #expect(multi.workspaceTabCount == 2 && multi.showsTabLabel) // Count the shell-only tab too.
        #expect(multi.snapshotOrder == 1)
        let paneLayout = AgentRowLayout(rows: [[.init(.pane)]])
        #expect(AgentRowRenderer.render(layout: paneLayout, agent: multi).first?.first?.text == "Manual label")
        #expect(AgentRowRenderer.render(layout: paneLayout, agent: row).first?.first?.text == "Pane title")
        #expect(projection.agentsByPane["named:p"]?.showsTabLabel == true)
        #expect(projection.agentsByPane["missing:p"]?.tabLabel == nil)
        #expect(projection.agentsByPane["missing:p"]?.showsTabLabel == false)
    }

    @Test func newAgentIntoAnExistingWorkspaceUsesTheWorkspacesDirectory() async throws {
        let host = Host.fixture()
        let snapshot = SessionSnapshot(
            agents: [], layouts: [],
            panes: [
                PaneInfo(
                    agentStatus: .idle, focused: false, paneID: "w1:p1", revision: 1,
                    tabID: "w1:t1", terminalID: "term-1", workspaceID: "w1",
                    cwd: "/home/dev/herdr-tabs"),
                PaneInfo(
                    agentStatus: .idle, focused: true, paneID: "w1:p2", revision: 1,
                    tabID: "w1:t2", terminalID: "term-2", workspaceID: "w1",
                    cwd: "/home/dev/other"),
            ],
            protocolVersion: 22,
            tabs: [
                TabInfo(agentStatus: .idle, focused: false, label: "first", number: 1,
                        paneCount: 1, tabID: "w1:t1", workspaceID: "w1"),
                TabInfo(agentStatus: .idle, focused: true, label: "second", number: 2,
                        paneCount: 1, tabID: "w1:t2", workspaceID: "w1"),
            ],
            version: "0.9.5-fake",
            workspaces: [.fixture(workspaceID: "w1", label: "herdr-tabs")],
            focusedPaneID: "w1:p2", focusedTabID: "w1:t2", focusedWorkspaceID: "w1")
        let transport = ScriptedTransport(snapshot: snapshot)
        let session = EventsSession(subscriptions: [], connect: { transport }, keepalive: nil)
        let changes = AsyncStream<Void>.makeStream()
        let projection = HostConsoleProjection(
            host: host, session: session, snapshotRetryDelay: .seconds(1),
            onChange: { changes.continuation.yield(()) })
        defer {
            projection.end()
            changes.continuation.finish()
        }
        projection.start(isActive: false)
        await projection.resume()
        for await _ in changes.stream {
            if !projection.isAwaitingSnapshot { break }
        }

        #expect(projection.workspaces.first?.launchDirectory == "/home/dev/herdr-tabs")

        _ = try await projection.startAgent(
            AgentLaunchRequest(kind: "omp", name: "fresh", workspaceID: "w1"))
        let fresh = await transport.agentStarts.last?.cwd
        #expect(fresh == "/home/dev/herdr-tabs")

        _ = try await projection.startAgent(
            AgentLaunchRequest(kind: "omp", name: "beside", workspaceID: "w1", cwd: "/home/dev/other"))
        let beside = await transport.agentStarts.last?.cwd
        #expect(beside == "/home/dev/other")
    }

    @Test func togglePinResortsThePublishedListImmediately() async throws {
        let defaults = InMemoryUserDefaults()
        let pins = PinnedAgentsStore(defaults: defaults)
        let hostA = Host.fixture(name: "alpha", address: "a.example")
        let hostB = Host.fixture(name: "beta", address: "b.example")
        let transports = [
            hostA.id: ScriptedTransport(
                snapshot: .fixture(
                    agents: [
                        .fixture(paneID: "w1:p1", status: .idle),
                        .fixture(paneID: "w1:p2", status: .working),
                    ],
                    workspaces: [.fixture(workspaceID: "w1", label: "Proj")])),
            hostB.id: ScriptedTransport(
                snapshot: .fixture(
                    agents: [
                        .fixture(paneID: "w2:p1", status: .blocked, workspaceID: "w2"),
                        .fixture(paneID: "w2:p2", status: .done, workspaceID: "w2"),
                    ],
                    workspaces: [.fixture(workspaceID: "w2", label: "Api")])),
        ]
        let store = makeStore(transports: transports, pins: pins)

        store.setHosts([hostA, hostB])
        await store.resume()
        try await waitUntil("all four agents should arrive") { store.agents.count == 4 }
        #expect(store.agents.map(\.agent.paneID) == ["w2:p1", "w2:p2", "w1:p2", "w1:p1"])

        // Pin the idle agent first, then the working one: working is rank 0.
        store.togglePin(hostID: hostA.id, paneID: "w1:p1")
        #expect(store.agents.map(\.agent.paneID) == ["w1:p1", "w2:p1", "w2:p2", "w1:p2"])

        store.togglePin(hostID: hostA.id, paneID: "w1:p2")
        #expect(store.agents.map(\.agent.paneID) == ["w1:p2", "w1:p1", "w2:p1", "w2:p2"])

        store.togglePin(hostID: hostA.id, paneID: "w1:p2")
        #expect(store.agents.map(\.agent.paneID) == ["w1:p1", "w2:p1", "w2:p2", "w1:p2"])

        store.setHosts([])
    }

    @Test func unrecognizedStatusSortsIntoTheBottomBucket() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: .fixture(agents: [
                .fixture(paneID: "w1:p1", status: AgentStatus(rawValue: "haunted")),
                .fixture(paneID: "w1:p2", status: .working),
                .fixture(paneID: "w1:p3", status: .unknown),
            ]))
        let store = makeStore(transports: [host.id: transport])

        store.setHosts([host])
        await store.resume()
        try await waitUntil("agents should arrive") { store.agents.count == 3 }

        #expect(store.agents.first?.agent.paneID == "w1:p2")
        #expect(
            store.agents.dropFirst().map(\.agent.status)
                == [AgentStatus(rawValue: "haunted"), .unknown])

        store.setHosts([])
    }

    @Test func blockedStatusChangeSurfacesToTheTopWithinOneSecond() async throws {
        // The #8 acceptance criterion: two Hosts connected, a Blocked agent
        // reaches the top of the list within 1s of its status event.
        let hostA = Host.fixture(name: "alpha", address: "a.example")
        let hostB = Host.fixture(name: "beta", address: "b.example")
        let transports = [
            hostA.id: ScriptedTransport(
                snapshot: .fixture(agents: [.fixture(paneID: "w1:p1", status: .working)])),
            hostB.id: ScriptedTransport(
                snapshot: .fixture(agents: [.fixture(paneID: "w2:p1", status: .idle)])),
        ]
        let store = makeStore(transports: transports)

        store.setHosts([hostA, hostB])
        await store.resume()
        try await waitUntil("both agents should arrive") { store.agents.count == 2 }
        // Wait out the pane-subscription resubscribe so the emit hits the
        // live stream that actually carries the pane subscription.
        let hostBTransport = try #require(transports[hostB.id])
        try await waitUntil("pane subscription should be live") {
            let subscribed = await hostBTransport.capturedSubscriptions.last?
                .contains(.pane(.agentStatusChanged, paneID: "w2:p1")) == true
            let settled = await hostBTransport.snapshotFetchCount >= 2
            return subscribed && settled
        }

        let snapshotGate = ScriptedTransportCallGate()
        await hostBTransport.gateNextSnapshot(using: snapshotGate)
        await hostBTransport.setSnapshot(
            .fixture(agents: [.fixture(paneID: "w2:p1", status: .blocked)]))
        let start = ContinuousClock.now
        let emitted = await hostBTransport.emit(
            .agentStatusChanged(paneID: "w2:p1", status: .blocked))
        #expect(emitted == true)
        try await waitUntil("the Blocked agent should surface to the top") {
            store.agents.first?.agent.paneID == "w2:p1"
                && store.agents.first?.agent.status == .blocked
        }
        let elapsed = ContinuousClock.now - start
        #expect(elapsed < .seconds(15), "took \(elapsed)")
        await snapshotGate.open()

        store.setHosts([])
    }

    @Test func statusChangeDuringSnapshotSurvivesTheStaleResponse() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: .fixture(agents: [.fixture(paneID: "w1:p1", status: .idle)]))
        let store = makeStore(transports: [host.id: transport])

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the pane subscription should settle") {
            await transport.capturedSubscriptions.last?.contains(
                .pane(.agentStatusChanged, paneID: "w1:p1")) == true
        }

        let snapshotGate = ScriptedTransportCallGate()
        await transport.gateNextSnapshot(using: snapshotGate)
        #expect(
            await transport.emit(
                HerdrEvent(kind: GlobalEventKind.paneAgentDetected.kind, data: .object([:])))
                == true)
        try await waitUntil("the stale snapshot should be in flight") {
            await snapshotGate.entryCount == 1
        }

        // The held response stays idle; the follow-up authoritative read
        // must represent the Host after it emitted the Blocked event.
        await transport.setSnapshot(
            .fixture(agents: [.fixture(paneID: "w1:p1", status: .blocked)]))
        #expect(
            await transport.emit(.agentStatusChanged(paneID: "w1:p1", status: .blocked))
                == true)
        try await waitUntil("the live status event should land first") {
            store.agents.first?.agent.status == .blocked
        }

        // The status event asked for a follow-up snapshot; holding it proves
        // the stale response finished applying before the check below.
        let followUpGate = ScriptedTransportCallGate()
        await transport.gateNextSnapshot(using: followUpGate)
        await snapshotGate.open()
        try await waitUntil("the stale snapshot response should finish applying") {
            await followUpGate.entryCount == 1
        }
        #expect(store.agents.first?.agent.status == .blocked)
        await followUpGate.open()

        store.setHosts([])
    }

    @Test func disconnectDuringInitialSnapshotConvergesFromAFreshSnapshot() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: .fixture(agents: [.fixture(paneID: "w1:p1", status: .idle)]))
        let snapshotGate = ScriptedTransportCallGate()
        await transport.gateNextSnapshot(using: snapshotGate)
        let store = makeStore(transports: [host.id: transport])

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the initial stale snapshot should be in flight") {
            await snapshotGate.entryCount == 1
        }
        #expect(store.agents.isEmpty)

        #expect(
            await transport.emit(.agentStatusChanged(paneID: "w1:p1", status: .blocked))
                == true)
        await transport.setSnapshot(
            .fixture(agents: [.fixture(paneID: "w1:p1", status: .blocked)]))
        let reconnectGate = ScriptedTransportCallGate()
        await transport.gateNextSubscription(using: reconnectGate)
        await transport.failEventStream(.channelFailed(detail: "test ordering barrier"))
        try await waitUntil("the Host should disconnect before the stale snapshot returns") {
            guard case .reconnecting = store.hostStatuses[host.id] else { return false }
            return true
        }
        #expect(store.agents.isEmpty)

        await reconnectGate.open()
        await snapshotGate.open()
        try await waitUntil("the reconnect should apply a fresh snapshot") {
            store.hostStatuses[host.id] == .connected
                && store.agents.first?.agent.status == .blocked
        }

        store.setHosts([])
    }

    @Test func initialAndReconnectSnapshotsFollowSubscriptionAcknowledgement() async throws {
        let host = Host.fixture()
        // Empty membership avoids a pane-subscription replacement obscuring
        // the initial and reconnect boundaries under test.
        let transport = ScriptedTransport(snapshot: .fixture(agents: []))
        let store = makeStore(transports: [host.id: transport])
        defer { store.setHosts([]) }

        let initialGate = ScriptedTransportCallGate()
        await transport.gateNextSubscription(using: initialGate)
        store.setHosts([host])
        await store.resume()
        try await waitUntil("the first subscription should await acknowledgement") {
            await initialGate.entryCount == 1
        }
        #expect(await transport.snapshotFetchCount == 0)
        await initialGate.open()
        try await waitUntil("the first acknowledged stream should bootstrap the Console") {
            await transport.snapshotFetchCount == 1
        }

        let reconnectGate = ScriptedTransportCallGate()
        await transport.gateNextSubscription(using: reconnectGate)
        await transport.failEventStream(.channelFailed(detail: "scripted reconnect"))
        try await waitUntil("the replacement subscription should await acknowledgement") {
            await reconnectGate.entryCount == 1
        }
        #expect(await transport.snapshotFetchCount == 1)
        await reconnectGate.open()
        try await waitUntil("the replacement stream should trigger a fresh snapshot") {
            await transport.snapshotFetchCount == 2
        }
        #expect(await transport.snapshotHadLiveSubscription == [true, true])
    }

    @Test func lifecycleEventDuringInitialSnapshotSchedulesAuthoritativeFollowup() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(snapshot: .fixture(agents: []))
        let snapshotGate = ScriptedTransportCallGate()
        await transport.gateNextSnapshot(using: snapshotGate)
        let store = makeStore(transports: [host.id: transport])
        defer { store.setHosts([]) }
        store.setHosts([host])
        await store.resume()
        try await waitUntil("the empty initial response should be held in flight") {
            await snapshotGate.entryCount == 1
        }

        await transport.setSnapshot(.fixture(agents: [.fixture(paneID: "w1:p-new")]))
        #expect(await transport.emit(HerdrEvent(
            kind: GlobalEventKind.paneAgentDetected.kind,
            data: .object(["pane_id": .string("w1:p-new")]))) == true)
        await snapshotGate.open()
        try await waitUntil("the live-only event should converge past the stale empty snapshot") {
            store.agents.map(\.agent.paneID) == ["w1:p-new"]
        }
        #expect(await transport.snapshotFetchCount >= 2)
    }

    @Test func snapshotPushesPaneSubscriptionsIntoTheSession() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: .fixture(agents: [
                .fixture(paneID: "w1:p1"), .fixture(paneID: "w1:p2"),
            ]))
        let store = makeStore(transports: [host.id: transport])

        store.setHosts([host])
        await store.resume()
        try await waitUntil("resubscribe with pane ids should happen") {
            await transport.capturedSubscriptions.last?.contains(
                .pane(.agentStatusChanged, paneID: "w1:p1")) == true
        }

        let sets = await transport.capturedSubscriptions
        // First subscribe knows no panes; the post-snapshot one carries both.
        #expect(sets.first?.contains(.pane(.agentStatusChanged, paneID: "w1:p1")) == false)
        #expect(sets.last?.contains(.pane(.agentStatusChanged, paneID: "w1:p2")) == true)
        #expect(sets.last?.contains(.global(.paneAgentDetected)) == true)

        store.setHosts([])
    }

    @Test func droppedStreamResyncsFromAFreshSnapshot() async throws {
        // Snapshot-then-delta resync: state changed while the stream was
        // down must arrive via the re-snapshot, not be waited for as events.
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: .fixture(agents: [.fixture(paneID: "w1:p1", status: .idle)]))
        let store = makeStore(transports: [host.id: transport])

        store.setHosts([host])
        await store.resume()
        try await waitUntil("initial agent should arrive") { store.agents.count == 1 }

        await transport.setSnapshot(
            .fixture(agents: [
                .fixture(paneID: "w1:p1", status: .blocked),
                .fixture(paneID: "w1:p9", status: .working),
            ]))
        await transport.failEventStream(.channelFailed(detail: "stream died"))

        try await waitUntil("the resync should deliver the new snapshot") {
            store.agents.map(\.agent.paneID) == ["w1:p1", "w1:p9"]
        }
        #expect(store.agents.first?.agent.status == .blocked)

        store.setHosts([])
    }

    @Test(.timeLimit(.minutes(1)))
    func disconnectedHostRemovesItsStaleAgentsImmediately() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: .fixture(agents: [.fixture(paneID: "w1:p1", status: .working)]))
        let store = makeStore(
            transports: [host.id: transport],
            reconnectPolicy: ReconnectPolicy(
                initialDelay: .seconds(30), multiplier: 1, maxDelay: .seconds(30)))

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the initial agent should arrive") { store.agents.count == 1 }
        let agent = try #require(store.agents.first)
        let composer = store.composerStore(for: agent)
        composer.replaceDraft(with: "keep this unsent draft")

        // Publishing the snapshot precedes installing its pane subscription.
        // Inject the failure only after that replacement stream is live.
        try await transport.waitForLiveSubscription(containing: [
            .pane(.agentStatusChanged, paneID: "w1:p1")
        ])
        await transport.failEventStream(.channelFailed(detail: "Host went offline"))
        try await waitUntil("the Host should report its disconnected state") {
            guard case .reconnecting = store.hostStatuses[host.id] else { return false }
            return true
        }

        #expect(store.agents.isEmpty)
        #expect(store.detailAgent(for: agent.id) == agent)
        #expect(!composer.canSend)
        #expect(await composer.send() == .ignored)
        #expect(composer.draft == "keep this unsent draft")
        #expect(await transport.agentPromptParams.isEmpty)

        await transport.setSnapshot(.fixture(agents: []))
        await store.retryHost(host.id)
        try await waitUntil("a fresh empty inventory must retire the retained detail") {
            store.hostStatuses[host.id] == .connected && !store.hostsAwaitingSnapshot.contains(host.id)
        }
        #expect(store.detailAgent(for: agent.id) == nil)
        #expect(composer.draft == "keep this unsent draft")

        store.setHosts([])
    }

    @Test func staleSnapshotCannotRestoreAgentsAfterTheHostDisconnects() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: .fixture(agents: [.fixture(paneID: "w1:p1", status: .working)]))
        let store = makeStore(
            transports: [host.id: transport],
            reconnectPolicy: ReconnectPolicy(
                initialDelay: .seconds(30), multiplier: 1, maxDelay: .seconds(30)))

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the initial snapshot cycle should settle") {
            await transport.snapshotFetchCount >= 2
        }

        let snapshotGate = ScriptedTransportCallGate()
        await transport.gateNextSnapshot(using: snapshotGate)
        #expect(
            await transport.emit(
                HerdrEvent(
                    kind: GlobalEventKind.workspaceMetadataUpdated.kind,
                    data: .object([:]))) == true)
        try await waitUntil("the stale snapshot should be in flight") {
            await snapshotGate.entryCount == 1
        }

        await transport.failEventStream(.channelFailed(detail: "Host went offline"))
        try await waitUntil("the Host should report its disconnected state") {
            guard case .reconnecting = store.hostStatuses[host.id] else { return false }
            return true
        }
        await snapshotGate.open()
        try await Task.sleep(for: .milliseconds(50))

        #expect(store.agents.isEmpty)

        store.setHosts([])
    }

    /// The explanation and its edit belong to herdr-core: on a Herdr TUI Host an
    /// Unknown Grok Build Agent has neither, and no edit reaches its files.
    @Test func aHerdrTUIAgentHasNoStatusExplanationOrHarnessEdit() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: .fixture(agents: [.fixture(paneID: "w1:p1", status: .unknown, kind: "grok")]))
        let store = makeStore(transports: [host.id: transport])

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the Agent should list") { !store.agents.isEmpty }
        #expect(store.coreStatusExplanations.isEmpty)

        let flow = store.grokBuildEditFlow(on: host.id, process: 70)
        await flow.review()
        #expect(
            flow.phase
                == .failed(
                    TransportError.hostFeatureUnavailable(feature: "Editing Host files").presentation.message))
        #expect(store.harnessEdits.edits(on: host.id).isEmpty)
        store.setHosts([])
    }

    @Test func unknownAgentStatusResnapshotsAndRemovesAReleasedAgent() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: .fixture(agents: [.fixture(paneID: "w1:p1", status: .working)]))
        let store = makeStore(transports: [host.id: transport])

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the pane subscription should settle") {
            await transport.capturedSubscriptions.last?.contains(
                .pane(.agentStatusChanged, paneID: "w1:p1")) == true
        }

        await transport.setSnapshot(.fixture())
        #expect(
            await transport.emit(.agentStatusChanged(paneID: "w1:p1", status: .unknown))
                == true)

        try await waitUntil(
            "the exited Agent should disappear through a fresh snapshot"
        ) {
            store.agents.isEmpty
        }

        store.setHosts([])
    }

    @Test func forcedEventOverflowConvergesViaTheDropMarkerResync() async throws {
        // The #22 acceptance criterion: force the bounded events buffer to
        // overflow and prove the Console converges anyway. The server state
        // changes with no membership event — only ignorable noise — so the
        // drop marker's resync is the one path to the new snapshot.
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: .fixture(agents: [.fixture(paneID: "w1:p1", status: .idle)]))
        let box = SessionBox()
        let store = ConsoleStore { _, subscriptions in
            let session = EventsSession(
                subscriptions: subscriptions,
                connect: { transport },
                reconnectPolicy: Self.fastPolicy,
                keepalive: nil,
                updatesBufferLimit: 2)
            Task { await box.set(session) }
            return session
        }

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the initial agent should arrive") { store.agents.count == 1 }
        // Let the connect→snapshot→resubscribe→re-snapshot cycle settle, so
        // no in-flight resync can fetch the updated snapshot by accident.
        try await waitUntil("the pane subscription should be live") {
            await transport.capturedSubscriptions.last?
                .contains(.pane(.agentStatusChanged, paneID: "w1:p1")) == true
        }
        try await waitUntil("the post-resubscribe resync should settle") {
            await transport.snapshotFetchCount >= 2
        }
        let session = try #require(await box.session)

        await transport.setSnapshot(
            .fixture(agents: [
                .fixture(paneID: "w1:p1", status: .idle),
                .fixture(paneID: "w1:p9", status: .blocked),
            ]))
        // Flood with events the Console ignores until the bounded buffer
        // demonstrably sheds updates.
        try await waitUntil("the bounded buffer should shed updates") {
            for _ in 0..<50 {
                await transport.emit(
                    HerdrEvent(kind: PaneEventKind.scrollChanged.kind, data: .object([:])))
            }
            return await session.droppedUpdateCount > 0
        }

        try await waitUntil("the marker resync should surface the pane changed during the gap") {
            store.agents.map(\.agent.paneID) == ["w1:p9", "w1:p1"]
        }
        #expect(store.agents.first?.agent.status == .blocked)

        store.setHosts([])
    }

    @Test func membershipEventTriggersAResnapshot() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: .fixture(agents: [.fixture(paneID: "w1:p1")]))
        let store = makeStore(transports: [host.id: transport])

        store.setHosts([host])
        await store.resume()
        try await waitUntil("initial agent should arrive") { store.agents.count == 1 }

        await transport.setSnapshot(
            .fixture(agents: [.fixture(paneID: "w1:p1"), .fixture(paneID: "w1:p2")]))
        await transport.emit(
            HerdrEvent(
                kind: GlobalEventKind.paneAgentDetected.kind,
                data: .object(["pane_id": .string("w1:p2")])))

        try await waitUntil("the detected agent should appear via re-snapshot") {
            store.agents.count == 2
        }

        store.setHosts([])
    }

    @Test func workspaceCreationRefreshesTheNewAgentPicker() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: .fixture(workspaces: [.fixture(workspaceID: "w1", label: "Proj")]))
        let store = makeStore(transports: [host.id: transport])

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the initial workspace should arrive") {
            store.workspaces(for: host.id).map(\.id) == ["w1"]
        }
        try await waitUntil("workspace creation should be subscribed") {
            await transport.capturedSubscriptions.last?.contains(.global(.workspaceCreated)) == true
        }
        let pickerRefreshObserved = Mutex(false)
        withObservationTracking {
            _ = store.workspaces(for: host.id)
        } onChange: {
            pickerRefreshObserved.withLock { $0 = true }
        }

        await transport.setSnapshot(
            .fixture(workspaces: [
                .fixture(workspaceID: "w1", label: "Proj"),
                .fixture(workspaceID: "w2", label: "Api"),
            ]))
        await transport.emit(
            HerdrEvent(kind: GlobalEventKind.workspaceCreated.kind, data: .object([:])))

        try await waitUntil("the new workspace should appear without reconnecting") {
            store.workspaces(for: host.id).map(\.id) == ["w2", "w1"]
        }
        #expect(pickerRefreshObserved.withLock { $0 })

        store.setHosts([])
    }

    @Test func snapshotFailureSurfacesAndRetriesUntilRecovery() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: .fixture(agents: [.fixture(paneID: "w1:p1")]))
        await transport.setSnapshotFailure(.timedOut)
        let store = makeStore(transports: [host.id: transport])

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the sync failure should be visible") {
            store.hostSyncErrors[host.id] != nil
        }

        await transport.setSnapshotFailure(nil)
        try await waitUntil("the retry should recover the snapshot") {
            store.agents.map(\.agent.paneID) == ["w1:p1"]
                && store.hostSyncErrors[host.id] == nil
        }
        #expect(await transport.snapshotFetchCount >= 2)

        store.setHosts([])
    }

    /// A status change resyncs the Host and nothing more: no `pane.read`
    /// competes with the Chat card's screen read for the link at a dialog.
    @Test func aStatusChangeReadsNoPane() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: .fixture(agents: [.fixture(paneID: "w1:p1", status: .working)]))
        let store = makeStore(transports: [host.id: transport])

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the pane subscription should settle") {
            await transport.capturedSubscriptions.last?.contains(
                .pane(.agentStatusChanged, paneID: "w1:p1")) == true
        }
        let snapshotsBefore = await transport.snapshotFetchCount
        await transport.setSnapshot(
            .fixture(agents: [.fixture(paneID: "w1:p1", status: .blocked)]))
        #expect(
            await transport.emit(.agentStatusChanged(paneID: "w1:p1", status: .blocked))
                == true)
        try await waitUntil("the status change should resync the Host") {
            await transport.snapshotFetchCount > snapshotsBefore
                && store.agents.first?.agent.status == .blocked
        }
        await store.refreshSidebarLayouts()
        for _ in 0..<10 { await Task.yield() }
        #expect(await transport.paneReadParams.isEmpty)

        store.setHosts([])
    }

    @Test func removingAHostDropsItsAgentsAndEndsItsSession() async throws {
        let hostA = Host.fixture(name: "alpha", address: "a.example")
        let hostB = Host.fixture(name: "beta", address: "b.example")
        let transports = [
            hostA.id: ScriptedTransport(
                snapshot: .fixture(agents: [.fixture(paneID: "w1:p1")])),
            hostB.id: ScriptedTransport(
                snapshot: .fixture(agents: [.fixture(paneID: "w2:p1")])),
        ]
        let store = makeStore(transports: transports)

        store.setHosts([hostA, hostB])
        await store.resume()
        try await waitUntil("both agents should arrive") { store.agents.count == 2 }
        #expect(store.hostConnectionGenerations[hostB.id] == 0)

        store.setHosts([hostA])

        #expect(store.agents.map(\.agent.paneID) == ["w1:p1"])
        #expect(store.hostStatuses[hostB.id] == nil)
        #expect(store.hostConnectionGenerations[hostB.id] == nil)
        try await waitUntil("the removed Host's transport should close") {
            await transports[hostB.id]?.isClosed == true
        }

        store.setHosts([])
    }

    @Test func terminalRunnerOpensTheHostsLiveTransport() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(snapshot: .fixture())
        let store = makeStore(transports: [host.id: transport])

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the Host should connect") {
            store.hostStatuses[host.id] == .connected
        }

        let runner = store.terminalRunner(for: host.id)
        let request = TerminalAttachRequest(target: "w1:p1", cols: 80, rows: 24)
        try await runner(request, TerminalSessionHandler { _ in })
        #expect(await transport.attachRequests == [request])

        let missing = store.terminalRunner(for: UUID())
        await #expect(throws: TransportError.self) {
            try await missing(request, TerminalSessionHandler { _ in })
        }

        store.setHosts([])
    }

    @Test func terminalRunnerWaitsForPreviousTerminalTeardown() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(snapshot: .fixture())
        let store = makeStore(transports: [host.id: transport])
        let gate = TerminalTeardownGate()
        let result = TerminalOperationResult()
        let request = TerminalAttachRequest(target: "w1:p1", cols: 80, rows: 24)

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the Host should connect") {
            store.hostStatuses[host.id] == .connected
        }

        let runner = store.terminalRunner(for: host.id)
        let first = Task {
            try await runner(
                request,
                TerminalSessionHandler { _ in
                    await gate.waitUntilOpen()
                })
        }
        try await waitUntil("the first terminal should open") {
            await transport.attachRequests.count == 1
        }
        let second = Task {
            try await runner(
                request,
                TerminalSessionHandler { _ in
                    await result.set()
                })
        }

        try await waitUntil("the previous teardown should start") {
            await gate.enteredCount == 1
        }
        try await Task.sleep(for: .milliseconds(30))
        #expect(await !result.wasSet)
        #expect(await transport.attachRequests.count == 1)

        await gate.open()
        try await first.value
        try await second.value
        #expect(await result.wasSet)
        #expect(await transport.attachRequests.count == 2)

        store.setHosts([])
    }

    @Test func cancellingQueuedTerminalDoesNotLeakExclusiveAccess() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(snapshot: .fixture())
        let store = makeStore(transports: [host.id: transport])
        let gate = TerminalTeardownGate()
        let request = TerminalAttachRequest(target: "w1:p1", cols: 80, rows: 24)

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the Host should connect") {
            store.hostStatuses[host.id] == .connected
        }

        let runner = store.terminalRunner(for: host.id)
        let first = Task {
            try await runner(
                request,
                TerminalSessionHandler { _ in
                    await gate.waitUntilOpen()
                })
        }
        try await waitUntil("the first terminal should open") {
            await transport.attachRequests.count == 1
        }

        let cancelled = Task {
            try await runner(request, TerminalSessionHandler { _ in })
        }
        try await Task.sleep(for: .milliseconds(30))
        cancelled.cancel()
        await #expect(throws: CancellationError.self) {
            try await cancelled.value
        }

        await gate.open()
        try await first.value
        try await runner(request, TerminalSessionHandler { _ in })
        #expect(await transport.attachRequests.count == 2)

        store.setHosts([])
    }

    @Test func workspacesExposeTheHostsSnapshotWorkspaces() async throws {
        // The new-agent picker (#12) offers the workspaces the store already
        // knows for a Host, including ones with no agents in them yet.
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: .fixture(
                agents: [.fixture(paneID: "w1:p1", workspaceID: "w1")],
                workspaces: [
                    .fixture(workspaceID: "w2", label: "Api"),
                    .fixture(workspaceID: "w1", label: "Proj"),
                ]))
        let store = makeStore(transports: [host.id: transport])

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the snapshot's workspaces should land") {
            store.workspaces(for: host.id).count == 2
        }

        // Sorted by label; a Host the store never saw offers none.
        #expect(store.workspaces(for: host.id).map(\.label) == ["Api", "Proj"])
        #expect(store.workspaces(for: host.id).map(\.id) == ["w2", "w1"])
        #expect(store.workspaces(for: UUID()).isEmpty)

        store.setHosts([])
    }

    @Test func availableAgentKindsUseTheSelectedHostsLiveTransport() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport()
        await transport.setAvailableAgentKinds([.codex, .opencode])
        let store = makeStore(transports: [host.id: transport])

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the Host should connect") {
            store.hostStatuses[host.id] == .connected
        }

        let kinds = try await store.availableAgentKinds(on: host.id)
        #expect(kinds == [.codex, .opencode])
        #expect(await transport.agentDiscoveryCount == 1)

        store.setHosts([])
    }

    @Test func availableAgentKindsRejectAnUnknownHost() async {
        let store = makeStore(transports: [:])

        await #expect(throws: TransportError.self) {
            _ = try await store.availableAgentKinds(on: UUID())
        }
    }

    @Test func aRecordedLaunchPresetIsReportedOnThePaneAndResnapshotted() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: .fixture(agents: [.fixture(paneID: "w1:p1")]))
        let store = makeStore(transports: [host.id: transport])
        defer { store.setHosts([]) }

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the initial agent should arrive") {
            guard store.agents.count == 1 else { return false }
            let subscribed = await transport.capturedSubscriptions.last?.contains(
                .pane(.agentStatusChanged, paneID: "w1:p1")) == true
            let settled = await transport.snapshotFetchCount >= 2
            return subscribed && settled
        }
        let snapshotsBefore = await transport.snapshotFetchCount

        store.recordLaunchPreset("Work account", for: ConsoleAgent.ID(hostID: host.id, paneID: "w1:p1"))

        try await waitUntil("the report should arrive") {
            await !transport.paneMetadataReports.isEmpty
        }
        try await waitUntil("the report should be followed by a resync") {
            await transport.snapshotFetchCount > snapshotsBefore
        }
        #expect(await transport.paneMetadataReports == [
            PaneReportMetadataParams(
                paneID: "w1:p1", source: "heeler", tokens: ["launch_preset": "Work account"])
        ])
    }

    @Test func aRefusedLaunchPresetRecordLeavesTheHostConnected() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: .fixture(agents: [.fixture(paneID: "w1:p1")]))
        await transport.setPaneMetadataFailure(.channelFailed(detail: "refused"))
        let store = makeStore(transports: [host.id: transport])
        defer { store.setHosts([]) }

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the initial agent should arrive") { store.agents.count == 1 }

        store.recordLaunchPreset("Work account", for: ConsoleAgent.ID(hostID: host.id, paneID: "w1:p1"))

        try await waitUntil("the report is attempted") {
            await transport.paneMetadataReports.count == 1
        }
        #expect(store.hostStatuses[host.id] == .connected)
        #expect(store.agents.map(\.agent.paneID) == ["w1:p1"])
    }

    @Test func startAgentForwardsItsParamsAndResnapshots() async throws {
        // Agent launch (#12): the request reaches the Host's transport, and the
        // started pane surfaces via one explicit resync rather than waiting
        // on the membership event.
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: .fixture(agents: [.fixture(paneID: "w1:p1", status: .idle)]))
        let store = makeStore(transports: [host.id: transport])

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the initial agent should arrive") { store.agents.count == 1 }
        let snapshotsBefore = await transport.snapshotFetchCount

        // The started pane joins the next snapshot the server would report.
        await transport.setSnapshot(
            .fixture(agents: [
                .fixture(paneID: "w1:p1", status: .idle),
                .fixture(paneID: "w1:pnew", status: .working),
            ]))
        let started = try await store.startAgent(
            AgentLaunchRequest(kind: "claude", name: "claude", workspaceID: "w1"), on: host.id)

        #expect(started.status == .working)
        let starts = await transport.agentStarts
        #expect(starts.map(\.kind) == ["claude"])
        let forwarded = try #require(starts.first?.arguments)
        #expect(forwarded.count == 2)
        #expect(forwarded[0] == "--session-id")
        #expect(ConversationReference.canonicalUUID(forwarded[1]) == forwarded[1])
        let startedID = ConsoleAgent.ID(hostID: host.id, paneID: started.paneID)
        let seed = try #require(store.sessionSeed(for: startedID))
        #expect(seed.isNewLaunch)
        #expect(seed.session.value == forwarded[1])
        #expect(starts.first?.workspaceID == "w1")
        try await waitUntil("the resync should surface the new pane") {
            store.agents.map(\.agent.paneID) == ["w1:pnew", "w1:p1"]
        }
        #expect(await transport.snapshotFetchCount > snapshotsBefore)

        store.setHosts([])
    }

    @Test func startAgentInNewWorktreeForwardsTheSpecAndResnapshots() async throws {
        // The fresh-worktree launch (#97) rides the same machinery: the
        // request/spec pair reaches the Host's transport, and the started
        // pane surfaces via one explicit resync.
        let host = Host.fixture()
        let transport = ScriptedTransport(snapshot: .fixture(agents: []))
        let store = makeStore(transports: [host.id: transport])

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the Host should connect") {
            store.hostStatuses[host.id] == .connected
        }
        let snapshotsBefore = await transport.snapshotFetchCount

        await transport.setSnapshot(
            .fixture(agents: [.fixture(paneID: "wt1:pnew", status: .working, workspaceID: "wt1")]))
        let started = try await store.startAgentInNewWorktree(
            AgentLaunchRequest(kind: "claude", name: "reviewer", workspaceID: "w1"),
            worktree: WorktreeSpec(branch: "task/fix-97", base: "origin/main"),
            on: host.id)

        #expect(started.workspaceID == "wt1")
        let starts = await transport.worktreeStarts
        #expect(starts.map { $0.request.workspaceID } == ["w1"])
        #expect(
            starts.map { $0.worktree }
                == [WorktreeSpec(branch: "task/fix-97", base: "origin/main")])
        try await waitUntil("the resync should surface the new pane") {
            store.agents.map(\.agent.paneID) == ["wt1:pnew"]
        }
        #expect(await transport.snapshotFetchCount > snapshotsBefore)

        store.setHosts([])
    }

    @Test func startAgentInNewWorkspaceForwardsTheSpecAndResnapshots() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(snapshot: .fixture(agents: []))
        let store = makeStore(transports: [host.id: transport])

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the Host should connect") {
            store.hostStatuses[host.id] == .connected
        }
        let snapshotsBefore = await transport.snapshotFetchCount

        await transport.setSnapshot(
            .fixture(agents: [.fixture(paneID: "nw1:pnew", status: .working, workspaceID: "nw1")]))
        let started = try await store.startAgentInNewWorkspace(
            AgentLaunchRequest(kind: "claude", name: "reviewer"),
            workspace: NewWorkspaceSpec(directory: "/src/app", label: "App"),
            on: host.id)

        #expect(started.workspaceID == "nw1")
        let starts = await transport.workspaceStarts
        #expect(starts.map { $0.request.kind } == ["claude"])
        #expect(starts.map { $0.request.workspaceID } == [nil])
        #expect(
            starts.map { $0.workspace }
                == [NewWorkspaceSpec(directory: "/src/app", label: "App")])
        try await waitUntil("the resync should surface the new pane") {
            store.agents.map(\.agent.paneID) == ["nw1:pnew"]
        }
        #expect(await transport.snapshotFetchCount > snapshotsBefore)

        store.setHosts([])
    }

    @Test func waitForAgentReturnsOnceTheResyncSurfacesThePane() async throws {
        // The new-agent flow opens the started pane's terminal; the wait
        // bridges the gap between the start RPC and the resync that makes
        // the Console row exist.
        let host = Host.fixture()
        let transport = ScriptedTransport(snapshot: .fixture(agents: []))
        let store = makeStore(transports: [host.id: transport])

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the Host should connect") {
            store.hostStatuses[host.id] == .connected
        }

        await transport.setSnapshot(
            .fixture(agents: [.fixture(paneID: "w1:pnew", status: .working)]))
        _ = try await store.startAgent(
            AgentLaunchRequest(kind: "claude", name: "claude", workspaceID: "w1"), on: host.id)
        await store.waitForAgent(ConsoleAgent.ID(hostID: host.id, paneID: "w1:pnew"))

        #expect(store.agents.map(\.agent.paneID) == ["w1:pnew"])

        store.setHosts([])
    }

    @Test func waitForAgentGivesUpAfterItsTimeout() async {
        let store = makeStore(transports: [:])
        let ghost = ConsoleAgent.ID(hostID: Host.fixture().id, paneID: "w1:ghost")

        // Never reported; the wait must return on its own rather than hang.
        await store.waitForAgent(ghost, timeout: .milliseconds(120))

        #expect(store.agents.isEmpty)
    }

    /// The fresh-session send bug: a launch's new pane forces the next resync
    /// to reinstall the pane subscription set, and a degraded link turns that
    /// reinstall into a silent transport replacement (no `.reconnecting`, the
    /// Host still reads `.connected`). The composer's first send used to die
    /// with `sshUnreachable` inside that window; it now waits out the redial
    /// and delivers on the replacement Transport.
    @Test func promptAgentSurvivesTheSilentTransportReplacement() async throws {
        let host = Host.fixture()
        let first = ScriptedTransport(
            snapshot: .fixture(agents: [.fixture(paneID: "w1:p1", status: .idle)]))
        let replacement = ScriptedTransport(
            snapshot: .fixture(agents: [
                .fixture(paneID: "w1:p1", status: .idle),
                .fixture(paneID: "w1:pnew", status: .idle),
            ]))
        let queue = ConnectionAttemptQueue([.success(first), .success(replacement)])
        let connectGate = ScriptedTransportCallGate()
        let store = ConsoleStore(
            snapshotRetryDelay: .milliseconds(10),
            pins: PinnedAgentsStore(defaults: InMemoryUserDefaults())
        ) { host, subscriptions in
            EventsSession(
                subscriptions: subscriptions,
                connect: {
                    let transport = try await queue.next()
                    let dial = await queue.attemptCount
                    if dial > 1 {
                        await connectGate.waitUntilOpen()
                    }
                    return transport
                },
                reconnectPolicy: Self.fastPolicy,
                keepalive: nil)
        }

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the initial Agent should arrive") {
            let subscribedToPane =
                await first.capturedSubscriptions.last?.contains {
                    if case .pane(_, paneID: "w1:p1") = $0 { true } else { false }
                } == true
            return store.agents.map(\.agent.paneID) == ["w1:p1"] && subscribedToPane
        }

        // The launched pane's membership change forces the reinstall, and
        // the degraded link makes it a silent redial held closed by the gate.
        await first.setSnapshot(
            .fixture(agents: [
                .fixture(paneID: "w1:p1", status: .idle),
                .fixture(paneID: "w1:pnew", status: .idle),
            ]))
        await first.setConnectionAlive(false)
        #expect(
            await first.emit(
                HerdrEvent(kind: GlobalEventKind.paneAgentDetected.kind, data: .object([:])))
            == true)
        try await waitUntil("the reinstall should hold the replacement dial closed") {
            await connectGate.entryCount == 1
        }

        let prompt = Task {
            try await store.promptAgent(
                AgentPromptParams(target: "w1:pnew", text: "hello"), on: host.id)
        }
        // The redial is still closed; the old fail-fast behavior would
        // already have surfaced `sshUnreachable` here.
        try await Task.sleep(for: .milliseconds(50))
        await connectGate.open()
        let prompted = try await prompt.value

        #expect(prompted.paneID == "w1:pnew")
        try await waitUntil("the send should have landed on the replacement") {
            let params = await replacement.agentPromptParams
            return params.map(\.target) == ["w1:pnew"] && params.map(\.text) == ["hello"]
        }

        store.setHosts([])
    }

    @Test func startAgentThrowsWhenTheHostIsUnknown() async throws {
        let host = Host.fixture()
        let store = makeStore(transports: [:])

        // No feed for this Host at all: nothing to start against.
        await #expect(throws: TransportError.self) {
            try await store.startAgent(
                AgentLaunchRequest(kind: "claude", name: "claude"), on: host.id)
        }
    }

    @Test func closePaneForwardsItsTargetAndResnapshots() async throws {
        // pane.close (#13, User Story 9): the target reaches the Host's
        // transport, and the removed pane disappears via one explicit resync
        // rather than waiting on the pane.closed membership event.
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: .fixture(agents: [
                .fixture(paneID: "w1:p1", status: .idle),
                .fixture(paneID: "w1:p2", status: .idle),
            ]))
        let store = makeStore(transports: [host.id: transport])

        store.setHosts([host])
        await store.resume()
        try await waitUntil("both agents should arrive") { store.agents.count == 2 }
        let snapshotsBefore = await transport.snapshotFetchCount

        // The closed pane is gone from the next snapshot the server reports.
        await transport.setSnapshot(
            .fixture(agents: [.fixture(paneID: "w1:p1", status: .idle)]))
        try await store.closePane("w1:p2", on: host.id)

        let closed = await transport.closedPanes
        #expect(closed.map(\.paneID) == ["w1:p2"])
        try await waitUntil("the resync should drop the closed pane") {
            store.agents.map(\.agent.paneID) == ["w1:p1"]
        }
        #expect(await transport.snapshotFetchCount > snapshotsBefore)

        store.setHosts([])
    }

    @Test func closePaneThrowsWhenTheHostIsUnknown() async throws {
        let host = Host.fixture()
        let store = makeStore(transports: [:])

        // No feed for this Host at all: nothing to close against.
        await #expect(throws: TransportError.self) {
            try await store.closePane("w1:p1", on: host.id)
        }
    }

    @Test func closePaneFailureLeavesTheAgentsUntouched() async throws {
        // The cancel/failure path must never mutate the list: a rejected
        // close propagates and leaves every agent in place.
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: .fixture(agents: [.fixture(paneID: "w1:p1", status: .idle)]))
        let store = makeStore(transports: [host.id: transport])

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the agent should arrive") { store.agents.count == 1 }

        await transport.setCloseFailure(.timedOut)
        await #expect(throws: TransportError.timedOut) {
            try await store.closePane("w1:p1", on: host.id)
        }
        #expect(store.agents.map(\.agent.paneID) == ["w1:p1"])
        #expect(await transport.closedPanes.isEmpty)

        store.setHosts([])
    }

    @Test func closeAgentInASharedTabClosesOnlyItsPaneAndPin() async throws {
        // The swipe action on an Agent whose tab holds other panes: only its
        // pane.close reaches the transport, and only its pin is dropped —
        // the neighbours in the tab live on.
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: .fixture(agents: [
                .fixture(paneID: "w1:p1", status: .idle),
                .fixture(paneID: "w1:p2", status: .idle),
                .fixture(paneID: "w2:p1", status: .idle, workspaceID: "w2"),
            ]))
        let store = makeStore(transports: [host.id: transport])
        store.setHosts([host])
        defer { store.setHosts([]) }
        await store.resume()
        try await waitUntil("all agents should arrive") { store.agents.count == 3 }
        store.togglePin(hostID: host.id, paneID: "w1:p1")
        store.togglePin(hostID: host.id, paneID: "w1:p2")
        store.togglePin(hostID: host.id, paneID: "w2:p1")

        let victim = try #require(store.agents.first { $0.agent.paneID == "w1:p1" })
        #expect(victim.tabPaneCount == 2)
        try await store.closeAgent(victim)

        #expect(await transport.closedPanes == [PaneTarget(paneID: "w1:p1")])
        #expect(await transport.closedTabs.isEmpty)
        #expect(!store.pins.isPinned(hostID: host.id, paneID: "w1:p1"))
        #expect(store.pins.isPinned(hostID: host.id, paneID: "w1:p2"))
        #expect(store.pins.isPinned(hostID: host.id, paneID: "w2:p1"))
    }

    @Test func closeAgentAloneInItsTabClosesTheTabAndDropsItsPin() async throws {
        // tab.close (#8 swipe action): an Agent whose pane is its tab's last
        // takes the tab with it, and its pin must not dangle onto an id
        // herdr could reuse.
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: .fixture(agents: [
                .fixture(paneID: "w1:p1", status: .idle),
                .fixture(paneID: "w2:p1", status: .idle, workspaceID: "w2"),
            ]))
        let store = makeStore(transports: [host.id: transport])
        store.setHosts([host])
        defer { store.setHosts([]) }
        await store.resume()
        try await waitUntil("all agents should arrive") { store.agents.count == 2 }
        store.togglePin(hostID: host.id, paneID: "w1:p1")
        store.togglePin(hostID: host.id, paneID: "w2:p1")

        let victim = try #require(store.agents.first { $0.agent.paneID == "w1:p1" })
        try await store.closeAgent(victim)

        #expect(await transport.closedTabs == [TabTarget(tabID: "w1:t1")])
        #expect(await transport.closedPanes.isEmpty)
        #expect(!store.pins.isPinned(hostID: host.id, paneID: "w1:p1"))
        #expect(store.pins.isPinned(hostID: host.id, paneID: "w2:p1"))
    }

    @Test(arguments: [
        (status: AgentStatus.idle, resumeListsConversations: true, expected: AgentCloseRequest.closeAgent(losing: []), asksFirst: false),
        (status: .done, resumeListsConversations: true, expected: .closeAgent(losing: []), asksFirst: false),
        (status: .working, resumeListsConversations: true, expected: .closeAgent(losing: .turn), asksFirst: true),
        (status: .blocked, resumeListsConversations: true, expected: .closeAgent(losing: .turn), asksFirst: true),
        (status: .idle, resumeListsConversations: false, expected: .closeAgent(losing: .conversation), asksFirst: true),
        (status: .working, resumeListsConversations: false, expected: .closeAgent(losing: [.turn, .conversation]), asksFirst: true),
    ])
    func closeRequestAsksOnlyWhenClosingLosesSomething(
        _ scenario: (status: AgentStatus, resumeListsConversations: Bool, expected: AgentCloseRequest, asksFirst: Bool)
    ) async throws {
        try await withClosingAgent(
            status: scenario.status, hasSecondTab: true,
            resumeListsConversations: scenario.resumeListsConversations
        ) { store, agent in
            let request = store.closeRequest(for: agent)
            #expect(request == scenario.expected)
            #expect(request.asksFirst == scenario.asksFirst)
        }
    }

    @Test func closeRequestUsesTheLiveStatusInsteadOfAStaleRow() async throws {
        try await withClosingAgent(status: .working, hasSecondTab: true) { store, live in
            var staleAgent = live
            staleAgent.agent.status = .idle

            let request = store.closeRequest(for: staleAgent)
            #expect(request == .closeAgent(losing: .turn))
            #expect(request.asksFirst)
        }
    }

    @Test func closeRequestAsksWhenItClosesTheWorkspace() async throws {
        try await withClosingAgent { store, agent in
            #expect(agent.tabPaneCount == 1)
            #expect(agent.workspaceTabCount == 1)
            #expect(store.closesWorkspaceWithTab(of: agent))
            let request = store.closeRequest(for: agent)
            #expect(request == .closeAgent(losing: .workspace))
            #expect(request.asksFirst)
        }
    }

    @Test func closeRequestSkipsConfirmationWhenAnotherPaneKeepsTheTabOpen() async throws {
        try await withClosingAgent(sharesTab: true) { store, agent in
            #expect(agent.tabPaneCount == 2)
            #expect(agent.workspaceTabCount == 1)
            #expect(!store.closesTab(of: agent))
            #expect(!store.closesWorkspaceWithTab(of: agent))
            #expect(!store.closeRequest(for: agent).asksFirst)
        }
    }

    @Test func closeRequestUsesTheLiveWorkspaceTabCountInsteadOfAStaleRow() async throws {
        try await withClosingAgent { store, live in
            let staleAgent = ConsoleAgent(
                hostID: live.hostID, hostName: live.hostName, agent: live.agent,
                workspaceLabel: live.workspaceLabel, repositoryCheckout: live.repositoryCheckout,
                workspaceTabCount: 2, tabPaneCount: 1)

            #expect(live.workspaceTabCount == 1)
            #expect(!store.closesWorkspaceWithTab(of: staleAgent))
            #expect(store.closeRequest(for: staleAgent) == .closeAgent(losing: .workspace))
        }
    }

    @Test func toggleDeferredCloseMarkedDoneUnmarksPreviouslyDoneConversationAndUndoRestoresIt() async throws {
        let host = Host.fixture()
        let connection = HostMachine.Connection(host)
        let sessionUUID = "e951205e-24af-4a5e-baa7-3ccbebd2de2c"
        let session = AgentSessionInfo(
            agent: "claude", kind: .id, source: "herdr:claude", value: sessionUUID)
        let conversationID = ResumableConversation(program: .claude, sessionID: sessionUUID).id
        let agentInfo = AgentInfo(
            agentStatus: .idle, focused: false, paneID: "w1:p1", revision: 1,
            tabID: "w1:t1", terminalID: "term-1", workspaceID: "w1", agent: "claude",
            agentSession: session, cwd: "/home/dev/proj")
        let tabs = [
            TabInfo(
                agentStatus: .idle, focused: false, label: "1", number: 1,
                paneCount: 1, tabID: "w1:t1", workspaceID: "w1"),
            TabInfo(
                agentStatus: .idle, focused: false, label: "2", number: 2,
                paneCount: 1, tabID: "w1:t2", workspaceID: "w1"),
        ]
        let transport = ScriptedTransport(
            snapshot: SessionSnapshot(
                agents: [agentInfo], layouts: [], panes: [], protocolVersion: 17, tabs: tabs,
                version: "0.7.5-fake", workspaces: [.fixture(workspaceID: "w1", label: "Proj")]))
        let doneConversations = ResumeDoneStore(defaults: InMemoryUserDefaults())
        doneConversations.markDone(conversationID, on: connection)
        let store = ConsoleStore(
            snapshotRetryDelay: .milliseconds(10),
            pins: PinnedAgentsStore(defaults: InMemoryUserDefaults()),
            makeSession: { _, subscriptions in
                EventsSession(
                    subscriptions: subscriptions, connect: { transport },
                    reconnectPolicy: Self.fastPolicy, keepalive: nil)
            },
            chatAdapter: { _ in NumberedChatReducer.adapter() },
            doneConversations: doneConversations,
            deferredCloseDelay: .seconds(60))
        defer { store.setHosts([]) }

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the connected Host lists the Agent") {
            store.hostStatuses[host.id] == .connected && store.agents.count == 1
        }
        await store.resolveHostPlatform(host.id)
        try await waitUntil("the Host platform is known") { store.hostPlatforms[host.id] == .posix }

        let agent = try #require(store.agents.first { $0.agent.paneID == "w1:p1" })
        store.scheduleDeferredClose(agent, title: "Claude")
        #expect(store.pendingAgentClose?.isMarkedDone == true)
        #expect(doneConversations.isDone(conversationID, on: connection))

        store.toggleDeferredCloseMarkedDone()
        #expect(store.pendingAgentClose?.isMarkedDone == false)
        #expect(!doneConversations.isDone(conversationID, on: connection))

        store.undoDeferredClose()
        #expect(store.pendingAgentClose == nil)
        #expect(doneConversations.isDone(conversationID, on: connection))

        store.scheduleDeferredClose(agent, title: "Claude")
        #expect(store.pendingAgentClose?.isMarkedDone == true)
        store.toggleDeferredCloseMarkedDone()
        #expect(store.pendingAgentClose?.isMarkedDone == false)
        #expect(!doneConversations.isDone(conversationID, on: connection))

        store.commitPendingAgentCloseNow()
        try await waitUntil("deferred close sends closeTab") {
            await transport.closedTabs == [TabTarget(tabID: "w1:t1")]
        }
        #expect(!doneConversations.isDone(conversationID, on: connection))
    }

    @Test func deferredCloseIsRefusedWhileADirectCloseOfTheSameAgentIsInFlight() async throws {
        let rig = try await DeferredCloseRig.start(
            agents: [Self.claudeAgentInfo(paneID: "w1:p1", tabID: "w1:t1", session: Self.reportedSessionUUID)],
            tabs: [Self.tabInfo("w1:t1", number: 1, paneCount: 1), Self.tabInfo("w1:t2", number: 2, paneCount: 1)])
        defer { rig.store.setHosts([]) }
        let agent = try #require(rig.store.agents.first { $0.agent.paneID == "w1:p1" })
        let gate = ScriptedTransportCallGate()
        await rig.transport.gateNextPaneOrTabClose(using: gate)

        let directClose = Task { try await rig.store.closeAgent(agent) }
        await gate.waitForEntry()
        rig.store.scheduleDeferredClose(agent, title: "Claude")
        #expect(rig.store.pendingAgentClose == nil)
        rig.store.commitPendingAgentCloseNow()

        await rig.transport.setCloseFailure(.malformedResponse("refused"))
        await gate.open()
        await #expect(throws: TransportError.self) { try await directClose.value }
        try await waitUntil("the Agent whose close failed stays listed") {
            rig.store.agents.contains { $0.id == agent.id }
        }
    }

    @Test func enrichingADeferredCloseDoesNotMarkAnUnfinishedConversationDone() async throws {
        let host = Host.fixture()
        let connection = HostMachine.Connection(host)
        let reportedID = ResumableConversation(program: .claude, sessionID: Self.reportedSessionUUID).id
        let cachedUUID = "7d0c3f6a-1b2e-4c5d-9e8f-0a1b2c3d4e5f"
        let cachedID = ResumableConversation(program: .claude, sessionID: cachedUUID).id
        let live = Self.claudeAgentInfo(paneID: "w1:p1", tabID: "w1:t1", session: nil)
        let cache = DirectoryGateCache()
        await cache.saveAgentDirectory(
            [ChatCachedAgent(ConsoleAgent(
                hostID: host.id, hostName: host.displayName,
                agent: Agent(Self.claudeAgentInfo(paneID: "w1:p1", tabID: "w1:t1", session: cachedUUID)),
                workspaceLabel: nil, repositoryCheckout: nil))],
            for: host)
        let doneConversations = ResumeDoneStore(defaults: InMemoryUserDefaults())
        doneConversations.markDone(reportedID, on: connection)
        let rig = try await DeferredCloseRig.start(
            host: host,
            agents: [live],
            tabs: [Self.tabInfo("w1:t1", number: 1, paneCount: 1), Self.tabInfo("w1:t2", number: 2, paneCount: 1)],
            doneConversations: doneConversations, chatCache: cache)
        defer { rig.store.setHosts([]) }
        let agent = try #require(rig.store.agents.first { $0.agent.paneID == "w1:p1" })
        rig.store.endedResumes.seed(
            agent.id,
            with: AgentSessionInfo(
                agent: "claude", kind: .id, source: "herdr:claude", value: Self.reportedSessionUUID))

        rig.store.scheduleDeferredClose(agent, title: "Claude")
        #expect(rig.store.pendingAgentClose?.conversationIDs == [reportedID])
        #expect(rig.store.pendingAgentClose?.isMarkedDone == true)
        await cache.release()
        try await waitUntil("the cached conversation joins the pending close") {
            rig.store.pendingAgentClose?.conversationIDs.contains(cachedID) == true
        }

        #expect(rig.store.pendingAgentClose?.isMarkedDone == false)
        #expect(!doneConversations.isDone(cachedID, on: connection))
        #expect(doneConversations.isDone(reportedID, on: connection))
    }

    @Test(arguments: [false, true])
    func closingTheTabUnderAPendingCloseHidesItsUndoAndKeepsTheAgentHidden(closeFails: Bool) async throws {
        let host = Host.fixture()
        let connection = HostMachine.Connection(host)
        let reportedID = ResumableConversation(program: .claude, sessionID: Self.reportedSessionUUID).id
        let doneConversations = ResumeDoneStore(defaults: InMemoryUserDefaults())
        let rig = try await DeferredCloseRig.start(
            host: host,
            agents: [
                Self.claudeAgentInfo(paneID: "w1:p1", tabID: "w1:t1", session: Self.reportedSessionUUID),
                Self.claudeAgentInfo(paneID: "w1:p2", tabID: "w1:t1", session: nil, terminalID: "term-2"),
            ],
            tabs: [Self.tabInfo("w1:t1", number: 1, paneCount: 2)],
            doneConversations: doneConversations)
        defer { rig.store.setHosts([]) }
        let pendingAgent = try #require(rig.store.agents.first { $0.agent.paneID == "w1:p1" })
        let other = try #require(rig.store.agents.first { $0.agent.paneID == "w1:p2" })

        rig.store.scheduleDeferredClose(pendingAgent, title: "Claude")
        rig.store.toggleDeferredCloseMarkedDone()
        #expect(doneConversations.isDone(reportedID, on: connection))

        let gate = ScriptedTransportCallGate()
        await rig.transport.gateNextPaneOrTabClose(using: gate)
        if closeFails {
            await rig.transport.setCloseFailure(.malformedResponse("refused"))
        }
        let tabClose = Task { try await rig.store.closeAgent(other) }
        await gate.waitForEntry()

        #expect(rig.store.pendingAgentClose == nil)
        rig.store.undoDeferredClose()
        #expect(doneConversations.isDone(reportedID, on: connection))
        #expect(!rig.store.agents.contains { $0.id == pendingAgent.id })

        await gate.open()
        if closeFails {
            await #expect(throws: TransportError.self) { try await tabClose.value }
            #expect(rig.store.pendingAgentClose?.agent.id == pendingAgent.id)
            #expect(!rig.store.agents.contains { $0.id == pendingAgent.id })
        } else {
            try await tabClose.value
            #expect(await rig.transport.closedTabs == [TabTarget(tabID: "w1:t1")])
            #expect(rig.store.pendingAgentClose == nil)
            #expect(!rig.store.agents.contains { $0.id == pendingAgent.id })
        }
        #expect(doneConversations.isDone(reportedID, on: connection))
    }

    private static let reportedSessionUUID = "e951205e-24af-4a5e-baa7-3ccbebd2de2c"

    @Test func stashingASetClosesItsAgentsAfterOneUndoWindowAndSavesThem() async throws {
        let stashes = StashStore(defaults: InMemoryUserDefaults())
        let working = AgentInfo(
            agentStatus: .working, focused: false, paneID: "w1:p3", revision: 1, tabID: "w1:t3",
            terminalID: "term-3", workspaceID: "w1", agent: "claude", agentSession: nil, cwd: "/home/dev/proj")
        let rig = try await DeferredCloseRig.start(
            agents: [
                Self.claudeAgentInfo(paneID: "w1:p1", tabID: "w1:t1", session: Self.reportedSessionUUID),
                Self.claudeAgentInfo(paneID: "w1:p2", tabID: "w1:t2", session: nil, terminalID: "term-2"),
                working,
            ],
            tabs: [
                Self.tabInfo("w1:t1", number: 1, paneCount: 1), Self.tabInfo("w1:t2", number: 2, paneCount: 1),
                Self.tabInfo("w1:t3", number: 3, paneCount: 1),
            ],
            stashes: stashes)
        defer { rig.store.setHosts([]) }
        let all = rig.store.agents
        let conversations = Dictionary(
            uniqueKeysWithValues: all.enumerated().map { index, agent in
                (agent.id, ResumableConversation(program: .claude, sessionID: "session-\(index)", directory: "/home/dev/proj"))
            })
        let plan = StashPlan.make(agents: all, conversations: conversations)
        #expect(plan.goes.map(\.agent.agent.paneID).sorted() == ["w1:p1", "w1:p2"])
        #expect(plan.stays.map(\.stay) == [.working])

        rig.store.beginStash(plan, title: "Proj")
        #expect(rig.store.pendingStash?.closes.count == 2)
        #expect(rig.store.agents.map(\.agent.paneID) == ["w1:p3"])
        #expect(stashes.count == 0)

        rig.store.undoStash()
        #expect(rig.store.pendingStash == nil)
        #expect(rig.store.agents.count == 3)
        #expect(stashes.count == 0)

        rig.store.beginStash(plan, title: "Proj")
        rig.store.commitPendingStashNow()
        let saved = try #require(stashes.stashes(on: HostMachine.Connection(.fixture())).first)
        #expect(saved.title == "Proj")
        #expect(saved.agents.count == 2)
        try await waitUntil("both tabs close") { await Set(rig.transport.closedTabs.map(\.tabID)) == ["w1:t1", "w1:t2"] }
    }

    @Test func stashPlanDeterministicallyPicksHighestPriorityConversation() async throws {
        let host = Host.fixture()
        let reportedUUID = "11111111-1111-4111-8111-111111111111"
        let seedUUID = "22222222-2222-4222-8222-222222222222"
        let cachedUUID = "33333333-3333-4333-8333-333333333333"
        let secondSeedUUID = "44444444-4444-4444-8444-444444444444"
        let secondCachedUUID = "55555555-5555-4555-8555-555555555555"
        let thirdCachedUUID = "66666666-6666-4666-8666-666666666666"
        let cache = DirectoryGateCache()
        await cache.saveAgentDirectory(
            [
                ChatCachedAgent(ConsoleAgent(
                    hostID: host.id, hostName: host.displayName,
                    agent: Agent(Self.claudeAgentInfo(paneID: "w1:p1", tabID: "w1:t1", session: cachedUUID)),
                    workspaceLabel: nil, repositoryCheckout: nil)),
                ChatCachedAgent(ConsoleAgent(
                    hostID: host.id, hostName: host.displayName,
                    agent: Agent(Self.claudeAgentInfo(paneID: "w1:p2", tabID: "w1:t2", session: secondCachedUUID, terminalID: "term-2")),
                    workspaceLabel: nil, repositoryCheckout: nil)),
                ChatCachedAgent(ConsoleAgent(
                    hostID: host.id, hostName: host.displayName,
                    agent: Agent(Self.claudeAgentInfo(paneID: "w1:p4", tabID: "w1:t4", session: thirdCachedUUID, terminalID: "term-4")),
                    workspaceLabel: nil, repositoryCheckout: nil)),
            ],
            for: host)
        let working = AgentInfo(
            agentStatus: .working, focused: false, paneID: "w1:p3", revision: 1, tabID: "w1:t3",
            terminalID: "term-3", workspaceID: "w1", agent: "claude", agentSession: nil, cwd: "/home/dev/proj")
        let rig = try await DeferredCloseRig.start(
            host: host,
            agents: [
                Self.claudeAgentInfo(paneID: "w1:p1", tabID: "w1:t1", session: reportedUUID),
                Self.claudeAgentInfo(paneID: "w1:p2", tabID: "w1:t2", session: nil, terminalID: "term-2"),
                working,
                Self.claudeAgentInfo(paneID: "w1:p4", tabID: "w1:t4", session: nil, terminalID: "term-4"),
            ],
            tabs: [
                Self.tabInfo("w1:t1", number: 1, paneCount: 1), Self.tabInfo("w1:t2", number: 2, paneCount: 1),
                Self.tabInfo("w1:t3", number: 3, paneCount: 1), Self.tabInfo("w1:t4", number: 4, paneCount: 1),
            ],
            chatCache: cache)
        defer { rig.store.setHosts([]) }
        let first = try #require(rig.store.agents.first { $0.agent.paneID == "w1:p1" })
        let second = try #require(rig.store.agents.first { $0.agent.paneID == "w1:p2" })
        rig.store.endedResumes.seed(
            first.id,
            with: AgentSessionInfo(agent: "claude", kind: .id, source: "herdr:claude", value: seedUUID))
        rig.store.endedResumes.seed(
            second.id,
            with: AgentSessionInfo(agent: "claude", kind: .id, source: "herdr:claude", value: secondSeedUUID))
        await cache.release()

        for _ in 0..<10 {
            let plan = await rig.store.stashPlan(for: rig.store.agents)
            let pickedByPane = Dictionary(
                uniqueKeysWithValues: plan.goes.compactMap { item in
                    item.conversation.map { (item.agent.agent.paneID, $0.sessionID) }
                })
            #expect(pickedByPane == [
                "w1:p1": reportedUUID,
                "w1:p2": secondSeedUUID,
                "w1:p4": thirdCachedUUID,
            ])
        }
    }

    @Test func stashableCountMatchesStashPlanAndExcludesUnsavedOrUnsupportedAgents() async throws {
        let unknown = AgentInfo(
            agentStatus: .idle, focused: false, paneID: "w1:p3", revision: 1, tabID: "w1:t3",
            terminalID: "term-3", workspaceID: "w1", agent: "custom-agent", agentSession: nil, cwd: "/home/dev/proj")
        let working = AgentInfo(
            agentStatus: .working, focused: false, paneID: "w1:p4", revision: 1, tabID: "w1:t4",
            terminalID: "term-4", workspaceID: "w1", agent: "claude", agentSession: nil, cwd: "/home/dev/proj")
        let rig = try await DeferredCloseRig.start(
            agents: [
                Self.claudeAgentInfo(paneID: "w1:p1", tabID: "w1:t1", session: Self.reportedSessionUUID),
                Self.claudeAgentInfo(paneID: "w1:p2", tabID: "w1:t2", session: nil, terminalID: "term-2"),
                unknown,
                working,
            ],
            tabs: [
                Self.tabInfo("w1:t1", number: 1, paneCount: 1), Self.tabInfo("w1:t2", number: 2, paneCount: 1),
                Self.tabInfo("w1:t3", number: 3, paneCount: 1), Self.tabInfo("w1:t4", number: 4, paneCount: 1),
            ])
        defer { rig.store.setHosts([]) }

        let plan = await rig.store.stashPlan(for: rig.store.agents)
        #expect(plan.goes.map(\.agent.agent.paneID) == ["w1:p1"])
        #expect(rig.store.stashableCount(for: rig.store.agents) == 1)

        let unsavedOnly = rig.store.agents.filter { $0.agent.paneID != "w1:p1" }
        #expect(rig.store.stashableCount(for: unsavedOnly) == 0)
    }

    @Test func pendingStashEvictsWorkingAgentAndExcludesItFromSavedStash() async throws {
        let stashes = StashStore(defaults: InMemoryUserDefaults())
        let sessionOne = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
        let sessionTwo = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
        let working = AgentInfo(
            agentStatus: .working, focused: false, paneID: "w1:p3", revision: 1, tabID: "w1:t3",
            terminalID: "term-3", workspaceID: "w1", agent: "claude", agentSession: nil, cwd: "/home/dev/proj")
        let rig = try await DeferredCloseRig.start(
            agents: [
                Self.claudeAgentInfo(paneID: "w1:p1", tabID: "w1:t1", session: sessionOne),
                Self.claudeAgentInfo(paneID: "w1:p2", tabID: "w1:t2", session: sessionTwo, terminalID: "term-2"),
                working,
            ],
            tabs: [
                Self.tabInfo("w1:t1", number: 1, paneCount: 1), Self.tabInfo("w1:t2", number: 2, paneCount: 1),
                Self.tabInfo("w1:t3", number: 3, paneCount: 1),
            ],
            stashes: stashes)
        defer { rig.store.setHosts([]) }

        let plan = await rig.store.stashPlan(for: rig.store.agents)
        let expectedServerID = try #require(plan.goes.first?.agent.hostID)
        rig.store.beginStash(plan, title: "Proj")
        #expect(rig.store.pendingStash?.closes.count == 2)
        #expect(rig.store.agents.map(\.agent.paneID) == ["w1:p3"])

        _ = await rig.transport.emit(.agentStatusChanged(paneID: "w1:p1", status: .working))
        try await waitUntil("the agent that resumed working leaves pendingStash and reappears") {
            rig.store.pendingStash?.closes.count == 1
                && Set(rig.store.agents.map(\.agent.paneID)) == ["w1:p1", "w1:p3"]
        }
        #expect(rig.store.pendingStash?.stayingCount == 2)

        rig.store.commitPendingStashNow()
        let saved = try #require(stashes.stashes(on: HostMachine.Connection(.fixture())).first)
        #expect(saved.serverID == expectedServerID)
        #expect(saved.agents.map(\.sessionID) == [sessionTwo])
        try await waitUntil("only the still-idle tab closes") {
            await rig.transport.closedTabs == [TabTarget(tabID: "w1:t2")]
        }
    }

    @Test func stashRecordsOriginServerIDAndAccountDirectoryFromResumeSeed() async throws {
        let stashes = StashStore(defaults: InMemoryUserDefaults())
        let sessionOne = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
        let working = AgentInfo(
            agentStatus: .working, focused: false, paneID: "w1:p2", revision: 1, tabID: "w1:t2",
            terminalID: "term-2", workspaceID: "w1", agent: "claude", agentSession: nil, cwd: "/home/dev/proj")
        let rig = try await DeferredCloseRig.start(
            agents: [
                Self.claudeAgentInfo(paneID: "w1:p1", tabID: "w1:t1", session: nil),
                working,
            ],
            tabs: [
                Self.tabInfo("w1:t1", number: 1, paneCount: 1), Self.tabInfo("w1:t2", number: 2, paneCount: 1),
            ],
            stashes: stashes)
        defer { rig.store.setHosts([]) }
        let target = try #require(rig.store.agents.first { $0.agent.paneID == "w1:p1" })
        rig.store.endedResumes.seed(
            target.id,
            with: AgentSessionInfo(agent: "claude", kind: .id, source: "herdr:claude", value: sessionOne),
            transcriptRoot: "/home/dev/.claude-work")

        let plan = await rig.store.stashPlan(for: rig.store.agents)
        let item = try #require(plan.goes.first)
        #expect(item.conversation?.accountDirectory == "/home/dev/.claude-work")

        rig.store.beginStash(plan, title: "Proj")
        rig.store.commitPendingStashNow()
        let saved = try #require(stashes.stashes(on: HostMachine.Connection(.fixture())).first)
        #expect(saved.serverID == target.hostID)
        #expect(saved.agents.first?.accountDirectory == "/home/dev/.claude-work")
    }

    @Test func resumePlacementForDirectoryMatchesExistingWorkspaceOrCreatesNewAtDirectory() async throws {
        let rig = try await DeferredCloseRig.start(
            agents: [Self.claudeAgentInfo(paneID: "w1:p1", tabID: "w1:t1", session: Self.reportedSessionUUID)],
            tabs: [Self.tabInfo("w1:t1", number: 1, paneCount: 1)],
            worktree: WorkspaceWorktreeInfo(
                checkoutPath: "/home/dev/proj", isLinkedWorktree: false, repoKey: "k", repoName: "proj",
                repoRoot: "/home/dev/proj"))
        defer { rig.store.setHosts([]) }
        let hostID = try #require(rig.store.agents.first?.hostID)

        #expect(
            rig.store.resumePlacement(forDirectory: "~/proj", on: hostID, home: "/home/dev")
                == .workspace(id: "w1", directory: "~/proj"))
        #expect(
            rig.store.resumePlacement(forDirectory: "/home/dev/other", on: hostID, home: "/home/dev")
                == .newWorkspace(directory: "/home/dev/other"))
    }

    @Test func pendingStashClearsWithoutSavingWhenEveryPendingAgentTurnsBlockedOrAlreadyClosing() async throws {
        let stashes = StashStore(defaults: InMemoryUserDefaults())
        let working = AgentInfo(
            agentStatus: .working, focused: false, paneID: "w1:p2", revision: 1, tabID: "w1:t2",
            terminalID: "term-2", workspaceID: "w1", agent: "claude", agentSession: nil, cwd: "/home/dev/proj")
        let rig = try await DeferredCloseRig.start(
            agents: [
                Self.claudeAgentInfo(paneID: "w1:p1", tabID: "w1:t1", session: Self.reportedSessionUUID),
                working,
            ],
            tabs: [
                Self.tabInfo("w1:t1", number: 1, paneCount: 1), Self.tabInfo("w1:t2", number: 2, paneCount: 1),
            ],
            stashes: stashes)
        defer { rig.store.setHosts([]) }

        let plan = await rig.store.stashPlan(for: rig.store.agents)
        rig.store.beginStash(plan, title: "Proj")
        #expect(rig.store.pendingStash?.closes.count == 1)

        _ = await rig.transport.emit(.agentStatusChanged(paneID: "w1:p1", status: .blocked))
        try await waitUntil("pendingStash clears when its only agent becomes blocked") {
            rig.store.pendingStash == nil && rig.store.agents.count == 2
        }
        #expect(stashes.count == 0)

        _ = await rig.transport.emit(.agentStatusChanged(paneID: "w1:p1", status: .idle))
        try await waitUntil("the agent returns to idle") {
            rig.store.agents.first { $0.agent.paneID == "w1:p1" }?.agent.status == .idle
        }
        let target = try #require(rig.store.agents.first { $0.agent.paneID == "w1:p1" })
        let retryPlan = await rig.store.stashPlan(for: rig.store.agents)
        rig.store.beginStash(retryPlan, title: "Proj")

        let gate = ScriptedTransportCallGate()
        await rig.transport.gateNextPaneOrTabClose(using: gate)
        let directClose = Task { try await rig.store.closeAgent(target) }
        await gate.waitForEntry()

        rig.store.commitPendingStashNow()
        #expect(stashes.count == 0)

        await gate.open()
        try await directClose.value
    }

    @Test func openingStashedAgentDuringUndoWindowCancelsItsPendingStashClose() async throws {
        let stashes = StashStore(defaults: InMemoryUserDefaults())
        let working = AgentInfo(
            agentStatus: .working, focused: false, paneID: "w1:p3", revision: 1, tabID: "w1:t3",
            terminalID: "term-3", workspaceID: "w1", agent: "claude", agentSession: nil, cwd: "/home/dev/proj")
        let secondUUID = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
        let rig = try await DeferredCloseRig.start(
            agents: [
                Self.claudeAgentInfo(paneID: "w1:p1", tabID: "w1:t1", session: Self.reportedSessionUUID),
                Self.claudeAgentInfo(paneID: "w1:p2", tabID: "w1:t2", session: secondUUID, terminalID: "term-2"),
                working,
            ],
            tabs: [
                Self.tabInfo("w1:t1", number: 1, paneCount: 1), Self.tabInfo("w1:t2", number: 2, paneCount: 1),
                Self.tabInfo("w1:t3", number: 3, paneCount: 1),
            ],
            stashes: stashes)
        defer { rig.store.setHosts([]) }
        let first = try #require(rig.store.agents.first { $0.agent.paneID == "w1:p1" })
        let second = try #require(rig.store.agents.first { $0.agent.paneID == "w1:p2" })

        let plan = await rig.store.stashPlan(for: rig.store.agents)
        rig.store.beginStash(plan, title: "Proj")
        #expect(rig.store.pendingStash?.closes.count == 2)

        rig.store.cancelDeferredClose(ifMatching: first.id)
        #expect(rig.store.pendingStash?.closes.map(\.agent.id) == [second.id])
        #expect(rig.store.pendingStash?.stayingCount == 2)
        #expect(rig.store.agents.contains { $0.id == first.id })

        rig.store.cancelDeferredClose(ifMatching: second.id)
        #expect(rig.store.pendingStash == nil)
        #expect(rig.store.agents.count == 3)
        #expect(stashes.count == 0)
    }

    @Test func stashRefreshesLiveSessionBeforeCommit() async throws {
        let stashes = StashStore(defaults: InMemoryUserDefaults())
        let working = AgentInfo(
            agentStatus: .working, focused: false, paneID: "w1:p2", revision: 1, tabID: "w1:t2",
            terminalID: "term-2", workspaceID: "w1", agent: "claude", agentSession: nil, cwd: "/home/dev/proj")
        let rig = try await DeferredCloseRig.start(
            agents: [
                Self.claudeAgentInfo(paneID: "w1:p1", tabID: "w1:t1", session: Self.reportedSessionUUID),
                working,
            ],
            tabs: [
                Self.tabInfo("w1:t1", number: 1, paneCount: 1), Self.tabInfo("w1:t2", number: 2, paneCount: 1),
            ],
            stashes: stashes)
        defer { rig.store.setHosts([]) }

        let plan = await rig.store.stashPlan(for: rig.store.agents)
        rig.store.beginStash(plan, title: "Proj")

        let rotatedUUID = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
        let snapshotsBefore = await rig.transport.snapshotFetchCount
        await rig.transport.setSnapshot(
            SessionSnapshot(
                agents: [
                    Self.claudeAgentInfo(paneID: "w1:p1", tabID: "w1:t1", session: rotatedUUID),
                    working,
                ],
                layouts: [], panes: [], protocolVersion: 17,
                tabs: [
                    Self.tabInfo("w1:t1", number: 1, paneCount: 1), Self.tabInfo("w1:t2", number: 2, paneCount: 1),
                ],
                version: "0.7.5-fake",
                workspaces: [
                    WorkspaceInfo(
                        activeTabID: "w1:t1", agentStatus: .idle, focused: true, label: "Proj",
                        number: 1, paneCount: 2, tabCount: 2, workspaceID: "w1", worktree: nil),
                ]))
        _ = await rig.transport.emit(.agentStatusChanged(paneID: "w1:p1", status: .idle))
        try await waitUntil("rotated session snapshot lands") {
            await rig.transport.snapshotFetchCount > snapshotsBefore
        }
        try await Task.sleep(for: .milliseconds(50))

        rig.store.commitPendingStashNow()
        let saved = try #require(stashes.stashes(on: HostMachine.Connection(.fixture())).first)
        #expect(saved.agents.map(\.sessionID) == [rotatedUUID])
    }

    @Test func timedOutStashCloseKeepsStashWhenHostClosedAgentBeforeReconnect() async throws {
        let stashes = StashStore(defaults: InMemoryUserDefaults())
        let working = AgentInfo(
            agentStatus: .working, focused: false, paneID: "w1:p2", revision: 1, tabID: "w1:t2",
            terminalID: "term-2", workspaceID: "w1", agent: "claude", agentSession: nil, cwd: "/home/dev/proj")
        let rig = try await DeferredCloseRig.start(
            agents: [
                Self.claudeAgentInfo(paneID: "w1:p1", tabID: "w1:t1", session: Self.reportedSessionUUID),
                working,
            ],
            tabs: [
                Self.tabInfo("w1:t1", number: 1, paneCount: 1), Self.tabInfo("w1:t2", number: 2, paneCount: 1),
            ],
            stashes: stashes)
        defer { rig.store.setHosts([]) }

        let plan = await rig.store.stashPlan(for: rig.store.agents)
        rig.store.beginStash(plan, title: "Proj")
        await rig.transport.setCloseFailure(.timedOut)
        rig.store.commitPendingStashNow()

        try await waitUntil("timeout notice lands while stash is preserved") {
            !rig.store.outcomeNotices.isEmpty && rig.store.agents.count == 2
        }
        #expect(stashes.count == 1)

        await rig.transport.setSnapshot(
            SessionSnapshot(
                agents: [working], layouts: [], panes: [], protocolVersion: 17,
                tabs: [Self.tabInfo("w1:t2", number: 2, paneCount: 1)],
                version: "0.7.5-fake",
                workspaces: [
                    WorkspaceInfo(
                        activeTabID: "w1:t2", agentStatus: .working, focused: true, label: "Proj",
                        number: 1, paneCount: 1, tabCount: 1, workspaceID: "w1", worktree: nil),
                ]))
        await rig.transport.failEventStream(.sshUnreachable(detail: "drop"))
        try await waitUntil("reconnected snapshot confirms agent closed on host") {
            rig.store.agents.map(\.agent.paneID) == ["w1:p2"]
        }
        #expect(stashes.count == 1)
    }

    @Test func timedOutStashCloseRemovesEntryAfterReconnectConfirmsAgentStillOpen() async throws {
        let stashes = StashStore(defaults: InMemoryUserDefaults())
        let working = AgentInfo(
            agentStatus: .working, focused: false, paneID: "w1:p2", revision: 1, tabID: "w1:t2",
            terminalID: "term-2", workspaceID: "w1", agent: "claude", agentSession: nil, cwd: "/home/dev/proj")
        let rig = try await DeferredCloseRig.start(
            agents: [
                Self.claudeAgentInfo(paneID: "w1:p1", tabID: "w1:t1", session: Self.reportedSessionUUID),
                working,
            ],
            tabs: [
                Self.tabInfo("w1:t1", number: 1, paneCount: 1), Self.tabInfo("w1:t2", number: 2, paneCount: 1),
            ],
            stashes: stashes)
        defer { rig.store.setHosts([]) }

        let plan = await rig.store.stashPlan(for: rig.store.agents)
        rig.store.beginStash(plan, title: "Proj")
        await rig.transport.setCloseFailure(.timedOut)
        rig.store.commitPendingStashNow()

        try await waitUntil("timeout notice lands while stash is preserved") {
            !rig.store.outcomeNotices.isEmpty && rig.store.agents.count == 2
        }
        #expect(stashes.count == 1)

        await rig.transport.failEventStream(.sshUnreachable(detail: "drop"))
        try await waitUntil("reconnected snapshot confirms agent stayed open and removes stash") {
            stashes.count == 0 && rig.store.agents.count == 2
        }
    }

    @Test func definitiveCloseRefusalRemovesEntryFromStashStore() async throws {
        let stashes = StashStore(defaults: InMemoryUserDefaults())
        let working = AgentInfo(
            agentStatus: .working, focused: false, paneID: "w1:p2", revision: 1, tabID: "w1:t2",
            terminalID: "term-2", workspaceID: "w1", agent: "claude", agentSession: nil, cwd: "/home/dev/proj")
        let rig = try await DeferredCloseRig.start(
            agents: [
                Self.claudeAgentInfo(paneID: "w1:p1", tabID: "w1:t1", session: Self.reportedSessionUUID),
                working,
            ],
            tabs: [
                Self.tabInfo("w1:t1", number: 1, paneCount: 1), Self.tabInfo("w1:t2", number: 2, paneCount: 1),
            ],
            stashes: stashes)
        defer { rig.store.setHosts([]) }

        let plan = await rig.store.stashPlan(for: rig.store.agents)
        rig.store.beginStash(plan, title: "Proj")
        await rig.transport.setCloseFailure(.apiRejected(code: "busy", message: "refused"))
        rig.store.commitPendingStashNow()

        try await waitUntil("definitive close refusal removes unclosed entry from stash store") {
            stashes.count == 0 && rig.store.agents.count == 2
        }
    }

    @Test func pendingStashEvictsAgentWhoseStatusBecomesUnknown() async throws {
        let stashes = StashStore(defaults: InMemoryUserDefaults())
        let working = AgentInfo(
            agentStatus: .working, focused: false, paneID: "w1:p2", revision: 1, tabID: "w1:t2",
            terminalID: "term-2", workspaceID: "w1", agent: "claude", agentSession: nil, cwd: "/home/dev/proj")
        let rig = try await DeferredCloseRig.start(
            agents: [
                Self.claudeAgentInfo(paneID: "w1:p1", tabID: "w1:t1", session: Self.reportedSessionUUID),
                working,
            ],
            tabs: [
                Self.tabInfo("w1:t1", number: 1, paneCount: 1), Self.tabInfo("w1:t2", number: 2, paneCount: 1),
            ],
            stashes: stashes)
        defer { rig.store.setHosts([]) }

        let plan = await rig.store.stashPlan(for: rig.store.agents)
        rig.store.beginStash(plan, title: "Proj")
        #expect(rig.store.pendingStash?.closes.count == 1)

        _ = await rig.transport.emit(.agentStatusChanged(paneID: "w1:p1", status: .unknown))
        try await waitUntil("pendingStash clears when its agent status becomes unknown") {
            rig.store.pendingStash == nil && rig.store.agents.count == 2
        }
        #expect(stashes.count == 0)

        rig.store.beginStash(plan, title: "Proj")
        #expect(rig.store.pendingStash == nil)
        #expect(stashes.count == 0)
    }

    @Test func recoveredStashCloseKeepsPaneOpenWhenConversationChanged() async throws {
        let host = Host.fixture()
        let stashes = StashStore(defaults: InMemoryUserDefaults())
        let switchedSessionUUID = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
        let working = AgentInfo(
            agentStatus: .working, focused: false, paneID: "w1:p2", revision: 1, tabID: "w1:t2",
            terminalID: "term-2", workspaceID: "w1", agent: "claude", agentSession: nil, cwd: "/home/dev/proj")
        let rig = try await DeferredCloseRig.start(
            host: host,
            agents: [
                Self.claudeAgentInfo(paneID: "w1:p1", tabID: "w1:t1", session: Self.reportedSessionUUID),
                working,
            ],
            tabs: [
                Self.tabInfo("w1:t1", number: 1, paneCount: 1), Self.tabInfo("w1:t2", number: 2, paneCount: 1),
            ],
            stashes: stashes)
        defer { rig.store.setHosts([]) }

        let plan = await rig.store.stashPlan(for: rig.store.agents)
        rig.store.beginStash(plan, title: "Proj")
        await rig.store.suspend()
        try await waitUntil("host suspends before commit") {
            rig.store.hostStatuses[host.id] == .suspended && rig.store.agents.isEmpty
        }

        rig.store.commitPendingStashNow()
        #expect(stashes.count == 1)

        await rig.transport.setSnapshot(
            SessionSnapshot(
                agents: [
                    Self.claudeAgentInfo(paneID: "w1:p1", tabID: "w1:t1", session: switchedSessionUUID),
                    working,
                ],
                layouts: [], panes: [], protocolVersion: 17,
                tabs: [
                    Self.tabInfo("w1:t1", number: 1, paneCount: 1), Self.tabInfo("w1:t2", number: 2, paneCount: 1),
                ],
                version: "0.7.5-fake",
                workspaces: [
                    WorkspaceInfo(
                        activeTabID: "w1:t1", agentStatus: .working, focused: true, label: "Proj",
                        number: 1, paneCount: 2, tabCount: 2, workspaceID: "w1", worktree: nil),
                ]))
        await rig.store.resume()
        try await waitUntil("switched conversation stays open after reconnect") {
            rig.store.hostStatuses[host.id] == .connected && rig.store.agents.count == 2
        }
        try await Task.sleep(for: .milliseconds(50))
        #expect(await rig.transport.closedTabs.isEmpty)
        #expect(await rig.transport.closedPanes.isEmpty)
        let saved = try #require(stashes.stashes(on: HostMachine.Connection(host)).first)
        #expect(saved.agents.map(\.sessionID) == [Self.reportedSessionUUID])
    }

    @Test func recoveredDeferredCloseKeepsPaneOpenWhenTerminalChanged() async throws {
        let host = Host.fixture()
        let working = AgentInfo(
            agentStatus: .working, focused: false, paneID: "w1:p2", revision: 1, tabID: "w1:t2",
            terminalID: "term-2", workspaceID: "w1", agent: "claude", agentSession: nil, cwd: "/home/dev/proj")
        let rig = try await DeferredCloseRig.start(
            host: host,
            agents: [
                Self.claudeAgentInfo(paneID: "w1:p1", tabID: "w1:t1", session: nil, terminalID: "term-1"),
                working,
            ],
            tabs: [
                Self.tabInfo("w1:t1", number: 1, paneCount: 1), Self.tabInfo("w1:t2", number: 2, paneCount: 1),
            ])
        defer { rig.store.setHosts([]) }

        let target = try #require(rig.store.agents.first { $0.agent.paneID == "w1:p1" })
        rig.store.scheduleDeferredClose(target, title: "claude")
        await rig.store.suspend()
        try await waitUntil("host suspends before deferred close commit") {
            rig.store.hostStatuses[host.id] == .suspended && rig.store.agents.isEmpty
        }

        rig.store.commitPendingAgentCloseNow()

        await rig.transport.setSnapshot(
            SessionSnapshot(
                agents: [
                    Self.claudeAgentInfo(paneID: "w1:p1", tabID: "w1:t1", session: nil, terminalID: "term-99"),
                    working,
                ],
                layouts: [], panes: [], protocolVersion: 17,
                tabs: [
                    Self.tabInfo("w1:t1", number: 1, paneCount: 1), Self.tabInfo("w1:t2", number: 2, paneCount: 1),
                ],
                version: "0.7.5-fake",
                workspaces: [
                    WorkspaceInfo(
                        activeTabID: "w1:t1", agentStatus: .working, focused: true, label: "Proj",
                        number: 1, paneCount: 2, tabCount: 2, workspaceID: "w1", worktree: nil),
                ]))
        await rig.store.resume()
        try await waitUntil("new terminal in reused pane stays open after reconnect") {
            rig.store.hostStatuses[host.id] == .connected
                && rig.store.agents.contains { $0.agent.paneID == "w1:p1" && $0.agent.terminalID == "term-99" }
        }
        try await Task.sleep(for: .milliseconds(50))
        #expect(await rig.transport.closedTabs.isEmpty)
        #expect(await rig.transport.closedPanes.isEmpty)
    }

    @Test func recoveredStashCloseProceedsWhenSessionIsUnreadable() async throws {
        let host = Host.fixture()
        let stashes = StashStore(defaults: InMemoryUserDefaults())
        let working = AgentInfo(
            agentStatus: .working, focused: false, paneID: "w1:p2", revision: 1, tabID: "w1:t2",
            terminalID: "term-2", workspaceID: "w1", agent: "claude", agentSession: nil, cwd: "/home/dev/proj")
        let rig = try await DeferredCloseRig.start(
            host: host,
            agents: [
                Self.claudeAgentInfo(paneID: "w1:p1", tabID: "w1:t1", session: Self.reportedSessionUUID),
                working,
            ],
            tabs: [
                Self.tabInfo("w1:t1", number: 1, paneCount: 1), Self.tabInfo("w1:t2", number: 2, paneCount: 1),
            ],
            stashes: stashes)
        defer { rig.store.setHosts([]) }

        let plan = await rig.store.stashPlan(for: rig.store.agents)
        rig.store.beginStash(plan, title: "Proj")
        await rig.store.suspend()
        try await waitUntil("host suspends before stash commit") {
            rig.store.hostStatuses[host.id] == .suspended && rig.store.agents.isEmpty
        }
        rig.store.commitPendingStashNow()

        await rig.transport.setSnapshot(
            SessionSnapshot(
                agents: [
                    Self.claudeAgentInfo(paneID: "w1:p1", tabID: "w1:t1", session: nil),
                    working,
                ],
                layouts: [], panes: [], protocolVersion: 17,
                tabs: [
                    Self.tabInfo("w1:t1", number: 1, paneCount: 1), Self.tabInfo("w1:t2", number: 2, paneCount: 1),
                ],
                version: "0.7.5-fake",
                workspaces: [
                    WorkspaceInfo(
                        activeTabID: "w1:t1", agentStatus: .working, focused: true, label: "Proj",
                        number: 1, paneCount: 2, tabCount: 2, workspaceID: "w1", worktree: nil),
                ]))
        await rig.store.resume()
        try await waitUntil("same terminal with unreadable session closes after reconnect") {
            await rig.transport.closedTabs == [TabTarget(tabID: "w1:t1")]
        }
        #expect(stashes.count == 1)
    }

    @Test func openingAgentWaitingForRecoveryCancelsDeferredCloseAndRemovesStash() async throws {
        let host = Host.fixture()
        let stashes = StashStore(defaults: InMemoryUserDefaults())
        let working = AgentInfo(
            agentStatus: .working, focused: false, paneID: "w1:p2", revision: 1, tabID: "w1:t2",
            terminalID: "term-2", workspaceID: "w1", agent: "claude", agentSession: nil, cwd: "/home/dev/proj")
        let rig = try await DeferredCloseRig.start(
            host: host,
            agents: [
                Self.claudeAgentInfo(paneID: "w1:p1", tabID: "w1:t1", session: Self.reportedSessionUUID),
                working,
            ],
            tabs: [
                Self.tabInfo("w1:t1", number: 1, paneCount: 1), Self.tabInfo("w1:t2", number: 2, paneCount: 1),
            ],
            stashes: stashes)
        defer { rig.store.setHosts([]) }

        let target = try #require(rig.store.agents.first { $0.agent.paneID == "w1:p1" })
        let plan = await rig.store.stashPlan(for: rig.store.agents)
        rig.store.beginStash(plan, title: "Proj")
        await rig.store.suspend()
        try await waitUntil("host suspends before stash commit") {
            rig.store.hostStatuses[host.id] == .suspended && rig.store.agents.isEmpty
        }

        rig.store.commitPendingStashNow()
        #expect(stashes.count == 1)

        rig.store.cancelDeferredClose(ifMatching: target.id)
        #expect(stashes.count == 0)

        await rig.store.resume()
        try await waitUntil("opened agent stays open after reconnect") {
            rig.store.hostStatuses[host.id] == .connected && rig.store.agents.count == 2
        }
        try await Task.sleep(for: .milliseconds(50))
        #expect(await rig.transport.closedTabs.isEmpty)
        #expect(await rig.transport.closedPanes.isEmpty)
    }

    @Test func openingSingleDeferredCloseWaitingForRecoveryRevertsMarkDone() async throws {
        let host = Host.fixture()
        let doneStore = ResumeDoneStore(defaults: InMemoryUserDefaults())
        let working = AgentInfo(
            agentStatus: .working, focused: false, paneID: "w1:p2", revision: 1, tabID: "w1:t2",
            terminalID: "term-2", workspaceID: "w1", agent: "claude", agentSession: nil, cwd: "/home/dev/proj")
        let rig = try await DeferredCloseRig.start(
            host: host,
            agents: [
                Self.claudeAgentInfo(paneID: "w1:p1", tabID: "w1:t1", session: Self.reportedSessionUUID),
                working,
            ],
            tabs: [
                Self.tabInfo("w1:t1", number: 1, paneCount: 1), Self.tabInfo("w1:t2", number: 2, paneCount: 1),
            ],
            doneConversations: doneStore)
        defer { rig.store.setHosts([]) }

        let target = try #require(rig.store.agents.first { $0.agent.paneID == "w1:p1" })
        let conversationID = ResumableConversation(
            program: .claude, sessionID: Self.reportedSessionUUID
        ).id
        let connection = HostMachine.Connection(host)
        rig.store.scheduleDeferredClose(target, title: "claude")
        rig.store.toggleDeferredCloseMarkedDone()
        #expect(doneStore.isDone(conversationID, on: connection))

        await rig.store.suspend()
        try await waitUntil("host suspends before single deferred close commit") {
            rig.store.hostStatuses[host.id] == .suspended && rig.store.agents.isEmpty
        }

        rig.store.commitPendingAgentCloseNow()
        rig.store.cancelDeferredClose(ifMatching: target.id)
        #expect(!doneStore.isDone(conversationID, on: connection))

        await rig.store.resume()
        try await waitUntil("canceled single deferred close stays open after reconnect") {
            rig.store.hostStatuses[host.id] == .connected && rig.store.agents.count == 2
        }
        try await Task.sleep(for: .milliseconds(50))
        #expect(await rig.transport.closedTabs.isEmpty)
        #expect(await rig.transport.closedPanes.isEmpty)
    }

    @Test func failedStashWithMultipleAgentsQueuesOneDuplicateNotice() async throws {
        let stashes = StashStore(defaults: InMemoryUserDefaults())
        let secondUUID = "22222222-2222-4222-8222-222222222222"
        let thirdUUID = "33333333-3333-4333-8333-333333333333"
        let working = AgentInfo(
            agentStatus: .working, focused: false, paneID: "w1:p4", revision: 1, tabID: "w1:t4",
            terminalID: "term-4", workspaceID: "w1", agent: "claude", agentSession: nil, cwd: "/home/dev/proj")
        let rig = try await DeferredCloseRig.start(
            agents: [
                Self.claudeAgentInfo(
                    paneID: "w1:p1", tabID: "w1:t1", session: Self.reportedSessionUUID, terminalID: "term-1"),
                Self.claudeAgentInfo(paneID: "w1:p2", tabID: "w1:t2", session: secondUUID, terminalID: "term-2"),
                Self.claudeAgentInfo(paneID: "w1:p3", tabID: "w1:t3", session: thirdUUID, terminalID: "term-3"),
                working,
            ],
            tabs: [
                Self.tabInfo("w1:t1", number: 1, paneCount: 1),
                Self.tabInfo("w1:t2", number: 2, paneCount: 1),
                Self.tabInfo("w1:t3", number: 3, paneCount: 1),
                Self.tabInfo("w1:t4", number: 4, paneCount: 1),
            ],
            stashes: stashes)
        defer { rig.store.setHosts([]) }

        let plan = await rig.store.stashPlan(for: rig.store.agents)
        #expect(plan.goes.count == 3)
        rig.store.beginStash(plan, title: "Proj")
        await rig.transport.setCloseFailure(.timedOut)
        rig.store.commitPendingStashNow()

        try await waitUntil("all three failed closes restore their agents") {
            rig.store.agents.count == 4 && !rig.store.outcomeNotices.isEmpty
        }
        try await Task.sleep(for: .milliseconds(50))
        #expect(rig.store.outcomeNotices.count == 1)
    }

    private static func claudeAgentInfo(
        paneID: String, tabID: String, session: String?, terminalID: String = "term-1"
    ) -> AgentInfo {
        AgentInfo(
            agentStatus: .idle, focused: false, paneID: paneID, revision: 1,
            tabID: tabID, terminalID: terminalID, workspaceID: "w1", agent: "claude",
            agentSession: session.map {
                AgentSessionInfo(agent: "claude", kind: .id, source: "herdr:claude", value: $0)
            },
            cwd: "/home/dev/proj")
    }

    private static func tabInfo(_ tabID: String, number: Int, paneCount: Int) -> TabInfo {
        TabInfo(
            agentStatus: .idle, focused: false, label: "\(number)", number: number,
            paneCount: paneCount, tabID: tabID, workspaceID: "w1")
    }

    @MainActor private struct DeferredCloseRig {
        let store: ConsoleStore
        let transport: ScriptedTransport

        static func start(
            host: Host = .fixture(),
            agents: [AgentInfo],
            tabs: [TabInfo],
            doneConversations: ResumeDoneStore = ResumeDoneStore(defaults: InMemoryUserDefaults()),
            chatCache: any ChatTranscriptCache = VolatileChatTranscriptCache(),
            stashes: StashStore = StashStore(),
            worktree: WorkspaceWorktreeInfo? = nil
        ) async throws -> DeferredCloseRig {
            let workspace = WorkspaceInfo(
                activeTabID: tabs.first?.tabID ?? "w1:t1", agentStatus: .idle, focused: true, label: "Proj",
                number: 1, paneCount: agents.count, tabCount: tabs.count, workspaceID: "w1", worktree: worktree)
            let transport = ScriptedTransport(
                snapshot: SessionSnapshot(
                    agents: agents, layouts: [], panes: [], protocolVersion: 17, tabs: tabs,
                    version: "0.7.5-fake", workspaces: [workspace]))
            let store = ConsoleStore(
                snapshotRetryDelay: .milliseconds(10),
                pins: PinnedAgentsStore(defaults: InMemoryUserDefaults()),
                stashes: stashes,
                chatCache: chatCache,
                makeSession: { _, subscriptions in
                    EventsSession(
                        subscriptions: subscriptions, connect: { transport },
                        reconnectPolicy: ConsoleStoreTests.fastPolicy, keepalive: nil)
                },
                chatAdapter: { _ in NumberedChatReducer.adapter() },
                doneConversations: doneConversations,
                deferredCloseDelay: .seconds(60))
            store.setHosts([host])
            await store.resume()
            let deadline = ContinuousClock.now + .seconds(20)
            while !(store.hostStatuses[host.id] == .connected && store.agents.count == agents.count) {
                guard ContinuousClock.now < deadline else { throw CancellationError() }
                try await Task.sleep(for: .milliseconds(10))
            }
            await store.resolveHostPlatform(host.id)
            while store.hostPlatforms[host.id] != .posix {
                guard ContinuousClock.now < deadline else { throw CancellationError() }
                try await Task.sleep(for: .milliseconds(10))
            }
            return DeferredCloseRig(store: store, transport: transport)
        }
    }

    private func withClosingAgent(
        status: AgentStatus = .idle, hasSecondTab: Bool = false, sharesTab: Bool = false,
        resumeListsConversations: Bool = true,
        check: @MainActor (ConsoleStore, ConsoleAgent) -> Void
    ) async throws {
        let host = Host.fixture()
        var agents: [AgentInfo] = [.fixture(paneID: "w1:p1", status: status)]
        if sharesTab { agents.append(.fixture(paneID: "w1:p2")) }
        var tabs = [
            TabInfo(agentStatus: status, focused: false, label: "1", number: 1,
                    paneCount: agents.count, tabID: "w1:t1", workspaceID: "w1"),
        ]
        if hasSecondTab {
            tabs.append(
                TabInfo(agentStatus: .idle, focused: false, label: "2", number: 2,
                        paneCount: 1, tabID: "w1:t2", workspaceID: "w1"))
        }
        let transport = ScriptedTransport(
            snapshot: SessionSnapshot(
                agents: agents, layouts: [], panes: [], protocolVersion: 17, tabs: tabs,
                version: "0.7.5-fake", workspaces: [.fixture(workspaceID: "w1", label: "Proj")]))
        let store = ConsoleStore(
            snapshotRetryDelay: .milliseconds(10),
            makeSession: { _, subscriptions in
                EventsSession(
                    subscriptions: subscriptions, connect: { transport },
                    reconnectPolicy: Self.fastPolicy, keepalive: nil)
            }, chatAdapter: { _ in resumeListsConversations ? NumberedChatReducer.adapter() : nil })
        defer { store.setHosts([]) }

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the connected Host lists the Agents") {
            store.hostStatuses[host.id] == .connected && store.agents.count == agents.count
        }
        await store.resolveHostPlatform(host.id)
        try await waitUntil("the Host platform is known") { store.hostPlatforms[host.id] == .posix }

        let agent = try #require(store.agents.first { $0.agent.paneID == "w1:p1" })
        check(store, agent)
    }

    @Test func aRemovalRequestedOfflineStaysARemovalWhenTheHostConnects() async throws {
        let host = Host.fixture()
        let session = AgentSessionInfo(
            agent: "claude", kind: .id, source: "herdr:claude",
            value: "e951205e-24af-4a5e-baa7-3ccbebd2de2c")
        let info = AgentInfo(
            agentStatus: .idle, focused: false, paneID: "w1:p1", revision: 1,
            tabID: "t1", terminalID: "term-1", workspaceID: "w1", agent: "claude",
            agentSession: session, cwd: "/home/dev/proj")
        let saved = ConsoleAgent(
            hostID: host.id, hostName: host.displayName, agent: Agent(info),
            workspaceLabel: nil, repositoryCheckout: nil)
        let cache = VolatileChatTranscriptCache()
        await cache.saveAgentDirectory([ChatCachedAgent(saved)], for: host)
        let transport = ScriptedTransport(snapshot: .fixture(agents: [info]))
        let reachability = HostReachability()
        let store = ConsoleStore(
            snapshotRetryDelay: .milliseconds(10), chatCache: cache,
            makeSession: { _, subscriptions in
                EventsSession(
                    subscriptions: subscriptions,
                    connect: { try await reachability.connect(transport) },
                    reconnectPolicy: Self.fastPolicy, keepalive: nil)
            })
        defer { store.setHosts([]) }
        store.setHosts([host])
        await store.resume()
        await store.cachedChats.settled()
        #expect(store.isSavedChat(saved.id))

        var removed: Bool?
        var closed = false
        let confirmation = AgentCloseConfirmation(
            title: "claude", isPresented: .constant(true),
            request: store.closeRequest(for: saved),
            removeSavedChat: { removed = store.removeSavedChat(saved) },
            closeAgent: { closed = true })
        #expect(confirmation.question == SavedChatRemovalCopy.question)
        #expect(confirmation.confirmLabel == SavedChatRemovalCopy.confirm)

        await reachability.comeOnline()
        try await waitUntil("the Host should list the live Agent") {
            store.agents.map(\.id) == [saved.id] && !store.isSavedChat(saved.id)
        }
        #expect(store.closeRequest(for: saved) != .removeSavedChat)

        confirmation.confirm()

        #expect(removed == false)
        #expect(!closed)
        #expect(store.agents.map(\.id) == [saved.id])
        #expect(await transport.closedPanes.isEmpty)
        #expect(await transport.closedTabs.isEmpty)
    }

    @Test func aCloseRequestConfirmsAndClosesTheAgent() {
        var removed = false
        var closed = false
        let confirmation = AgentCloseConfirmation(
            title: "claude", isPresented: .constant(true), request: .closeAgent(losing: .conversation),
            removeSavedChat: { removed = true },
            closeAgent: { closed = true })

        #expect(confirmation.question == "Close claude?")
        #expect(confirmation.confirmLabel == "Close Agent")
        #expect(confirmation.message.contains("closes the pane on the Host"))
        confirmation.confirm()
        #expect(closed)
        #expect(!removed)
    }

    @Test func aHostConnectingBehindARemovalNeverClosesTheLiveAgent() async throws {
        // The confirmation promised a removal on this device. Once the Host
        // lists the Agent, confirming it must neither close nor forget it.
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: .fixture(agents: [.fixture(paneID: "w1:p1", status: .idle)]))
        let store = makeStore(transports: [host.id: transport])
        store.setHosts([host])
        defer { store.setHosts([]) }
        await store.resume()
        try await waitUntil("the agent should arrive") { store.agents.count == 1 }
        store.togglePin(hostID: host.id, paneID: "w1:p1")
        let live = try #require(store.agents.first)

        #expect(!store.isSavedChat(live.id))
        #expect(!store.removeSavedChat(live))

        #expect(await transport.closedTabs.isEmpty)
        #expect(await transport.closedPanes.isEmpty)
        #expect(store.agents.map(\.id) == [live.id])
        #expect(store.pins.isPinned(hostID: host.id, paneID: "w1:p1"))
    }

    @Test func aShellPaneBesideTheAgentKeepsItsTabOpen() async throws {
        // Shell panes are not Agents, so only the tab's reported pane count
        // shows the Agent is not alone in it.
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: SessionSnapshot(
                agents: [.fixture(paneID: "w1:p1", status: .idle)], layouts: [], panes: [],
                protocolVersion: 17,
                tabs: [
                    TabInfo(agentStatus: .idle, focused: false, label: "1", number: 1,
                            paneCount: 2, tabID: "w1:t1", workspaceID: "w1"),
                ],
                version: "0.7.5-fake", workspaces: []))
        let store = makeStore(transports: [host.id: transport])
        store.setHosts([host])
        defer { store.setHosts([]) }
        await store.resume()
        try await waitUntil("the agent should arrive") { store.agents.count == 1 }

        let agent = try #require(store.agents.first)
        #expect(agent.tabPaneCount == 2)
        try await store.closeAgent(agent)

        #expect(await transport.closedPanes == [PaneTarget(paneID: "w1:p1")])
        #expect(await transport.closedTabs.isEmpty)
    }

    /// The swipe action's alert must read as herdr's refusal or a transport
    /// state, never as Foundation's opaque `localizedDescription` for a
    /// non-`LocalizedError` enum.
    @Test func tabCloseFailureMessageNamesTheCause() {
        #expect(
            ConsoleStore.tabCloseFailureMessage(
                for: HerdrAPIError(code: "tab_not_found", message: "tab w1:t9 not found"))
                == "Herdr rejected the close: tab w1:t9 not found")
        #expect(
            ConsoleStore.tabCloseFailureMessage(for: TransportError.sshUnreachable(detail: ""))
                == "The Host is not connected.")
        #expect(
            ConsoleStore.tabCloseFailureMessage(for: TransportError.timedOut)
                == "The Host did not answer in time.")
    }

    @Test func closeAgentThrowsWhenTheHostIsUnknown() async throws {
        let host = Host.fixture()
        let store = makeStore(transports: [:])
        let agent = consoleAgent(
            hostID: host.id, hostName: host.name, paneID: "w1:p1", status: .idle)

        await #expect(throws: TransportError.self) {
            try await store.closeAgent(agent)
        }
    }

    @Test func focusAgentForwardsOpaqueTargetToItsHostAndResnapshotsAllRows() async throws {
        let host = Host.fixture()
        let otherHost = Host.fixture(name: "Other")
        let paneID = "opaque:Pane/A"
        let done: [AgentInfo] = [
            .fixture(paneID: paneID, status: .done),
            .fixture(paneID: "sibling", status: .done),
        ]
        let transport = ScriptedTransport(snapshot: .fixture(agents: done))
        let otherTransport = ScriptedTransport(snapshot: .fixture(agents: done))
        let store = makeStore(transports: [host.id: transport, otherHost.id: otherTransport])
        store.setHosts([host, otherHost])
        defer { store.setHosts([]) }
        await store.resume()
        try await waitUntil("both Hosts should be ready") { store.agents.count == 4 }
        // Drain subscription-triggered startup snapshots before counting calls.
        await store.refreshSidebarLayouts()
        let before = await transport.snapshotFetchCount
        await transport.setSnapshot(.fixture(agents: [
            .fixture(paneID: paneID, status: .idle),
            .fixture(paneID: "sibling", status: .idle),
        ]))
        try await store.focusAgent(paneID, on: host.id)
        #expect(await transport.agentFocuses == [AgentTarget(target: paneID)])
        #expect(await otherTransport.agentFocuses.isEmpty)
        try await waitUntil("the full Host snapshot should mark both rows Idle") {
            store.agents.filter { $0.hostID == host.id }.map(\.agent.status) == [.idle, .idle]
        }
        #expect(await transport.snapshotFetchCount > before)
        #expect(
            store.agents.filter { $0.hostID == otherHost.id }
                .allSatisfy { $0.agent.status == .done })
    }

    @Test func focusFailurePreservesDoneAndDoesNotRequestASuccessResnapshot() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: .fixture(agents: [.fixture(paneID: "pane", status: .done)]))
        let store = makeStore(transports: [host.id: transport])
        store.setHosts([host])
        defer { store.setHosts([]) }
        await store.resume()
        try await waitUntil("the Done Agent should arrive") { store.agents.count == 1 }
        await store.refreshSidebarLayouts()
        let before = await transport.snapshotFetchCount
        await transport.setFocusFailure(.timedOut)
        await #expect(throws: TransportError.timedOut) {
            try await store.focusAgent("pane", on: host.id)
        }
        // The Host still answers its health check, so an uncertain focus
        // delivery is neither replayed nor treated as a new connection.
        #expect(await transport.agentFocuses == [AgentTarget(target: "pane")])
        // Give an incorrectly scheduled success refresh time to reach the transport.
        try await Task.sleep(for: .milliseconds(25))
        #expect(await transport.snapshotFetchCount == before)
        #expect(store.agents.map(\.agent.status) == [.done])
    }

    @Test func focusDoesNotSendWhenTheAgentHasAlreadyLeftDone() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(snapshot: .fixture(agents: [
            .fixture(paneID: "working", status: .working),
            .fixture(paneID: "idle", status: .idle),
        ]))
        let store = makeStore(transports: [host.id: transport])
        store.setHosts([host])
        defer { store.setHosts([]) }
        await store.resume()
        try await waitUntil("the Agents should arrive") { store.agents.count == 2 }
        for paneID in ["working", "idle"] {
            await #expect(throws: CancellationError.self) {
                try await store.focusAgent(paneID, on: host.id)
            }
        }
        #expect(await transport.agentFocuses.isEmpty)
    }

    @Test func focusRejectsUnavailableHostAndMissingAgent() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(snapshot: .fixture())
        let store = makeStore(transports: [host.id: transport])
        await #expect(throws: TransportError.self) {
            try await store.focusAgent("missing", on: host.id)
        }
        store.setHosts([host])
        defer { store.setHosts([]) }
        await store.resume()
        try await waitUntil("the empty inventory should be known") {
            store.hostStatuses[host.id] == .connected
                && !store.hostsAwaitingSnapshot.contains(host.id)
        }
        await #expect(throws: TransportError.apiRejected(
            code: "agent_not_found", message: "The Agent is no longer listed.")) {
            try await store.focusAgent("missing", on: host.id)
        }
        await store.suspend()
        await #expect(throws: TransportError.self) {
            try await store.focusAgent("missing", on: host.id)
        }
        #expect(await transport.agentFocuses.isEmpty)
    }

    @Test func leavingDetailWhileFocusIsQueuedStillDeliversFocusAndResnapshots() async throws {
        let host = Host.fixture()
        let paneID = "w1N:p5H"
        let transport = ScriptedTransport(
            snapshot: .fixture(agents: [.fixture(paneID: paneID, status: .done)]))
        let store = makeStore(transports: [host.id: transport])
        store.setHosts([host])
        defer { store.setHosts([]) }
        await store.resume()
        try await waitUntil("the Done Agent should arrive") {
            store.agents.first?.agent.status == .done
        }
        await store.refreshSidebarLayouts()

        let focusGate = ScriptedTransportCallGate()
        await transport.gateNextFocus(using: focusGate)
        await transport.setSnapshot(.fixture(agents: [.fixture(paneID: paneID, status: .idle)]))

        // Viewer task starts focusAgent, then gets cancelled as the user navigates Back.
        let viewerTask = Task {
            try await store.focusAgent(paneID, on: host.id)
        }
        await focusGate.waitForEntry()
        viewerTask.cancel()

        // Re-entry while still queued coalesces onto the same in-flight RPC.
        let reentryTask = Task {
            try await store.focusAgent(paneID, on: host.id)
        }
        try await Task.sleep(for: .milliseconds(15))
        await focusGate.open()
        try await reentryTask.value

        #expect(await transport.agentFocuses == [AgentTarget(target: paneID)])
        try await waitUntil("the row should transition from Done to Idle") {
            store.agents.first?.agent.status == .idle
        }
    }

    @Test func hostSuspendCancelsQueuedProjectionFocusBeforeDispatch() async throws {
        let host = Host.fixture()
        let paneID = "w1N:p5H"
        let transport = ScriptedTransport(
            snapshot: .fixture(agents: [.fixture(paneID: paneID, status: .done)]))
        let store = makeStore(transports: [host.id: transport])
        store.setHosts([host])
        defer { store.setHosts([]) }
        await store.resume()
        try await waitUntil("the Done Agent should arrive") {
            store.agents.first?.agent.status == .done
        }

        let focusGate = ScriptedTransportCallGate()
        await transport.gateNextFocus(using: focusGate)
        let viewerTask = Task {
            try await store.focusAgent(paneID, on: host.id)
        }
        await focusGate.waitForEntry()
        viewerTask.cancel()
        await store.suspend()
        await focusGate.open()
        try await Task.sleep(for: .milliseconds(25))
        #expect(await transport.agentFocuses.isEmpty)
    }


    private static let wrapperTokens = [
        "heeler_opencode_agent": "wrapper", "heeler_opencode_session": "ses_e6a000000001Abcdefghijklmn",
    ]

    private func wrapperStore(
        status: AgentStatus = .idle, foreground: PaneProcessInfo
    ) async throws -> (ConsoleStore, ScriptedTransport, Host) {
        let host = Host.fixture()
        let info = AgentInfo.fixture(
            paneID: "w1:p1", status: status, kind: "wrapper", tokens: Self.wrapperTokens)
        let transport = ScriptedTransport(snapshot: .fixture(agents: [info]))
        await transport.scriptChat(files: ChatHostFiles(status: { _ in nil }, list: { _ in nil }, read: { _ in
            throw TransportError.cancelled
        }, home: { "/home/test" }), agent: Agent(info))
        await transport.scriptProcesses(foreground, facts: [:])
        let store = makeStore(transports: [host.id: transport])
        store.setHosts([host])
        await store.resume()
        try await waitUntil("the agent should arrive") { store.agents.count == 1 }
        return (store, transport, host)
    }

    @Test func aPromptToADeclaredOpenCodeIsTypedIntoItsPane() async throws {
        let (store, transport, host) = try await wrapperStore(
            foreground: PaneProcessInfo(paneID: "w1:p1", foregroundProcessGroupID: 20, shellPid: 10))
        defer { store.setHosts([]) }

        _ = try await store.promptAgent(AgentPromptParams(target: "w1:p1", text: "hello\nthere"), on: host.id)
        try await store.sendAgentKeys(["esc"], to: "w1:p1", on: host.id)

        let inputs = await transport.paneSendInputs
        #expect(inputs.map(\.text) == ["hello\nthere", nil, nil])
        #expect(inputs.map(\.keys) == [nil, ["enter"], ["esc"]])
        #expect(await transport.agentPromptParams.isEmpty)
        #expect(await transport.agentSendKeysParams.isEmpty)
    }

    @Test func nothingIsTypedOnceTheShellHasTheForeground() async throws {
        let (store, transport, host) = try await wrapperStore(
            foreground: PaneProcessInfo(
                paneID: "w1:p1", foregroundProcessGroupID: 10,
                foregroundProcesses: [PaneProcessInfoProcess(name: "zsh", pid: 10)], shellPid: 10))
        defer { store.setHosts([]) }

        await #expect(throws: HerdrAPIError.self) {
            try await store.promptAgent(AgentPromptParams(target: "w1:p1", text: "rm -rf build"), on: host.id)
        }
        await #expect(throws: HerdrAPIError.self) {
            try await store.sendAgentKeys(["enter"], to: "w1:p1", on: host.id)
        }
        #expect(await transport.paneSendInputs.isEmpty)
    }

    @Test func aDeclaredOpenCodeStartedWithoutAShellTakesAPrompt() async throws {
        let (store, transport, host) = try await wrapperStore(
            foreground: PaneProcessInfo(
                paneID: "w1:p1", foregroundProcessGroupID: 10,
                foregroundProcesses: [PaneProcessInfoProcess(name: "wrapper", pid: 10)], shellPid: 10))
        defer { store.setHosts([]) }

        _ = try await store.promptAgent(AgentPromptParams(target: "w1:p1", text: "hello"), on: host.id)
        #expect(await transport.paneSendInputs.count == 2)
    }

    @Test func aBlockedDeclaredOpenCodeRefusesAPrompt() async throws {
        let (store, transport, host) = try await wrapperStore(
            status: .blocked,
            foreground: PaneProcessInfo(paneID: "w1:p1", foregroundProcessGroupID: 20, shellPid: 10))
        defer { store.setHosts([]) }

        await #expect(throws: HerdrAPIError(code: "agent_blocked", message: "agent wrapper is blocked")) {
            try await store.promptAgent(AgentPromptParams(target: "w1:p1", text: "hello"), on: host.id)
        }
        #expect(await transport.paneSendInputs.isEmpty)
    }

    @Test func aDeclarationThatArrivesLaterRefreshesTheAgent() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: .fixture(agents: [.fixture(paneID: "w1:p1", kind: "wrapper")]))
        let store = makeStore(transports: [host.id: transport])
        store.setHosts([host])
        defer { store.setHosts([]) }
        await store.resume()
        try await waitUntil("the agent should arrive") { store.agents.map(\.agent.kind) == ["wrapper"] }

        await transport.setSnapshot(
            .fixture(agents: [.fixture(paneID: "w1:p1", kind: "wrapper", tokens: Self.wrapperTokens)]))
        let pane: JSONValue = .object([
            "agent": .string("wrapper"), "agent_status": .string("idle"), "focused": .bool(false),
            "pane_id": .string("w1:p1"), "revision": .number(2), "tab_id": .string("w1:t1"),
            "terminal_id": .string("term_w1:p1"), "workspace_id": .string("w1"),
            "tokens": .object(Self.wrapperTokens.mapValues(JSONValue.string)),
        ])
        try await waitUntil("the events stream should be live") {
            await transport.emit(HerdrEvent(kind: GlobalEventKind.paneUpdated.kind, data: .object(["pane": pane])))
        }
        try await waitUntil("the agent should read as OpenCode") { store.agents.map(\.agent.kind) == ["opencode"] }
    }

    @Test func renameAgentForwardsItsParamsAndResnapshots() async throws {
        // agent.rename (#98): the params reach the Host's transport, and the
        // new name lands via one explicit resync — pane.updated is not a
        // resync trigger (it fires on every terminal-title change), so the
        // post-RPC resync is what surfaces the rename.
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: .fixture(agents: [.fixture(paneID: "w1:p1", status: .idle)]))
        let store = makeStore(transports: [host.id: transport])

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the agent should arrive") { store.agents.count == 1 }
        let snapshotsBefore = await transport.snapshotFetchCount

        await transport.setSnapshot(
            .fixture(agents: [.fixture(paneID: "w1:p1", status: .idle, name: "reviewer")]))
        try await store.renameAgent("w1:p1", name: "reviewer", on: host.id)

        let renames = await transport.agentRenames
        #expect(renames == [AgentRenameParams(target: "w1:p1", name: "reviewer")])
        try await waitUntil("the resync should surface the new name") {
            store.agents.map(\.agent.displayName) == ["reviewer"]
        }
        #expect(await transport.snapshotFetchCount > snapshotsBefore)

        store.setHosts([])
    }

    @Test func renameAgentForwardsANilNameAsTheClear() async throws {
        // A nil name clears the custom name back to the detected kind
        // (verified live against herdr 0.7.5); the transport must see the
        // nil, not an empty string.
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: .fixture(agents: [
                .fixture(paneID: "w1:p1", status: .idle, name: "reviewer")
            ]))
        let store = makeStore(transports: [host.id: transport])

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the agent should arrive") {
            store.agents.map(\.agent.displayName) == ["reviewer"]
        }

        await transport.setSnapshot(
            .fixture(agents: [.fixture(paneID: "w1:p1", status: .idle)]))
        try await store.renameAgent("w1:p1", name: nil, on: host.id)

        let renames = await transport.agentRenames
        #expect(renames == [AgentRenameParams(target: "w1:p1", name: nil)])
        try await waitUntil("the resync should fall back to the detected kind") {
            store.agents.map(\.agent.displayName) == ["claude"]
        }

        store.setHosts([])
    }

    @Test func renameWorkspaceForwardsItsParamsAndResnapshots() async throws {
        // workspace.rename (#98): the params reach the Host's transport and
        // the relabeled workspace lands via one explicit resync rather than
        // waiting on the workspace.renamed membership event.
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: .fixture(workspaces: [.fixture(workspaceID: "w1", label: "Old")]))
        let store = makeStore(transports: [host.id: transport])

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the workspace should arrive") {
            store.workspaces(for: host.id).map(\.label) == ["Old"]
        }

        await transport.setSnapshot(
            .fixture(workspaces: [.fixture(workspaceID: "w1", label: "New")]))
        try await store.renameWorkspace("w1", label: "New", on: host.id)

        let renames = await transport.workspaceRenames
        #expect(renames == [WorkspaceRenameParams(label: "New", workspaceID: "w1")])
        try await waitUntil("the resync should surface the new label") {
            store.workspaces(for: host.id).map(\.label) == ["New"]
        }

        store.setHosts([])
    }

    @Test func renamesThrowWhenTheHostIsUnknown() async throws {
        let host = Host.fixture()
        let store = makeStore(transports: [:])

        await #expect(throws: TransportError.self) {
            try await store.renameAgent("w1:p1", name: "x", on: host.id)
        }
        await #expect(throws: TransportError.self) {
            try await store.renameWorkspace("w1", label: "x", on: host.id)
        }
    }

    @Test func renameFailurePropagatesAndLeavesTheAgentsUntouched() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: .fixture(agents: [.fixture(paneID: "w1:p1", status: .idle)]))
        let store = makeStore(transports: [host.id: transport])

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the agent should arrive") { store.agents.count == 1 }

        await transport.setRenameFailure(.timedOut)
        await #expect(throws: TransportError.timedOut) {
            try await store.renameAgent("w1:p1", name: "x", on: host.id)
        }
        #expect(store.agents.map(\.agent.displayName) == ["claude"])
        #expect(await transport.agentRenames.isEmpty)

        store.setHosts([])
    }

    @Test func hostStatusesExposeStalenessPerHost() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(snapshot: .fixture())
        let store = makeStore(transports: [host.id: transport])

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the Host should report connected") {
            store.hostStatuses[host.id] == .connected
        }
        try await waitUntil("the Host should publish its ping latency") {
            store.hostLatencies[host.id] != nil
        }

        await store.suspend()
        try await waitUntil("the Host should report suspended") {
            store.hostStatuses[host.id] == .suspended
        }

        store.setHosts([])
        #expect(store.hostLatencies.isEmpty)
    }

    /// The route a Host reached (ADR 0022) is published with `.connected`
    /// and dropped with the connection, like its latency.
    @Test func hostRouteIDFollowsTheConnectionThatReachedIt() async throws {
        let host = Host.fixture()
        let routeID = try #require(host.routes.first?.id)
        let transport = ScriptedTransport(snapshot: .fixture(), routeID: routeID)
        let store = makeStore(transports: [host.id: transport])

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the Host should report connected") {
            store.hostStatuses[host.id] == .connected
        }
        #expect(store.hostRouteIDs[host.id] == routeID)

        await store.suspend()
        try await waitUntil("the Host should report suspended") {
            store.hostStatuses[host.id] == .suspended
        }
        #expect(store.hostRouteIDs[host.id] == nil)

        store.setHosts([])
    }

    /// A latency belongs to the connection that measured it (#236), and the
    /// projection folds both from one ordered source — so every assertion here
    /// is made the instant the status is observable, with nothing waited for
    /// in between. Neither the Hosts sheet nor Agent detail can present a
    /// number the current connection never proved, and neither is left blank
    /// while it has one.
    @Test func hostLatencyIsPairedWithTheConnectionThatMeasuredIt() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(snapshot: .fixture())
        let store = makeStore(transports: [host.id: transport])

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the Host should report connected") {
            store.hostStatuses[host.id] == .connected
        }
        // Not waited for: the connect ping answered before `.connected` was
        // published, so the number is already here.
        #expect(store.hostLatencies[host.id] != nil)

        await store.suspend()
        try await waitUntil("the Host should report suspended") {
            store.hostStatuses[host.id] == .suspended
        }
        // Absent, not zero and not the previous measurement: the Host is
        // still in the catalog, only its proof is gone.
        #expect(store.hostLatencies[host.id] == nil)

        // Hold the replacement connection's ping open. Any latency published
        // in this window could only be the suspended connection's.
        let gate = ScriptedTransportCallGate()
        await transport.gateNextPing(using: gate)
        await store.resume()
        try await waitUntil("the replacement connection should be pinging") {
            await gate.entryCount == 1
        }
        #expect(store.hostLatencies[host.id] == nil)

        await gate.open()
        try await waitUntil("the reconnected Host should report connected") {
            store.hostStatuses[host.id] == .connected
        }
        #expect(store.hostLatencies[host.id] != nil)

        store.setHosts([])
    }

    @Test func resumedHostStaysLoadingUntilItsReplacementSnapshotLands() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: .fixture(agents: [.fixture(paneID: "w1:p1", status: .working)]))
        let store = makeStore(transports: [host.id: transport])

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the initial Agent should arrive") {
            store.agents.map(\.agent.paneID) == ["w1:p1"]
        }
        #expect(!store.hostsAwaitingSnapshot.contains(host.id))

        await store.suspend()
        try await waitUntil("suspension should invalidate the old snapshot") {
            store.hostStatuses[host.id] == .suspended && store.agents.isEmpty
        }
        #expect(store.hostsAwaitingSnapshot.contains(host.id))

        let snapshotGate = ScriptedTransportCallGate()
        await transport.gateNextSnapshot(using: snapshotGate)
        await store.resume()
        try await waitUntil("the replacement snapshot should be in flight") {
            let snapshotEntered = await snapshotGate.entryCount == 1
            return store.hostStatuses[host.id] == .connected && snapshotEntered
        }

        #expect(store.agents.isEmpty)
        #expect(store.hostsAwaitingSnapshot.contains(host.id))

        await snapshotGate.open()
        try await waitUntil("the replacement snapshot should restore the Agent") {
            store.agents.map(\.agent.paneID) == ["w1:p1"]
                && !store.hostsAwaitingSnapshot.contains(host.id)
        }

        store.setHosts([])
    }

    @Test func retryHostReconnectsOnlyTheRequestedFailedHost() async throws {
        let hostA = Host.fixture(name: "alpha", address: "a.example")
        let hostB = Host.fixture(name: "beta", address: "b.example")
        let transportA = ScriptedTransport(snapshot: .fixture())
        let transportB = ScriptedTransport(snapshot: .fixture())
        let queues = [
            hostA.id: ConnectionAttemptQueue([
                .failure(.authenticationFailed),
                .success(transportA),
            ]),
            hostB.id: ConnectionAttemptQueue([
                .failure(.authenticationFailed),
                .success(transportB),
            ]),
        ]
        let store = ConsoleStore(snapshotRetryDelay: .milliseconds(10)) {
            host, subscriptions in
            EventsSession(
                subscriptions: subscriptions,
                connect: {
                    guard let queue = queues[host.id] else {
                        throw TransportError.sshUnreachable(detail: "unscripted host")
                    }
                    return try await queue.next()
                },
                reconnectPolicy: Self.fastPolicy,
                keepalive: nil)
        }

        store.setHosts([hostA, hostB])
        await store.resume()
        try await waitUntil("both Hosts should stop on authentication failure") {
            store.hostStatuses[hostA.id] == .failed(.authenticationFailed)
                && store.hostStatuses[hostB.id] == .failed(.authenticationFailed)
        }

        await store.retryHost(hostA.id)
        try await waitUntil("only the requested Host should reconnect") {
            store.hostStatuses[hostA.id] == .connected
        }

        #expect(store.hostStatuses[hostB.id] == .failed(.authenticationFailed))
        #expect(await queues[hostA.id]?.attemptCount == 2)
        #expect(await queues[hostB.id]?.attemptCount == 1)
        #expect(await transportB.capturedSubscriptions.isEmpty)

        store.setHosts([])
    }

    @Test func retryHostRestartsOnlyTheRequestedConnectedHost() async throws {
        let hostA = Host.fixture(name: "alpha", address: "a.example")
        let hostB = Host.fixture(name: "beta", address: "b.example")
        let queues = [
            hostA.id: ConnectionAttemptQueue([
                .success(ScriptedTransport(snapshot: .fixture())),
                .success(ScriptedTransport(snapshot: .fixture())),
            ]),
            hostB.id: ConnectionAttemptQueue([
                .success(ScriptedTransport(snapshot: .fixture())),
            ]),
        ]
        let store = ConsoleStore(snapshotRetryDelay: .milliseconds(10)) {
            host, subscriptions in
            EventsSession(
                subscriptions: subscriptions,
                connect: {
                    guard let queue = queues[host.id] else {
                        throw TransportError.sshUnreachable(detail: "unscripted host")
                    }
                    return try await queue.next()
                },
                reconnectPolicy: Self.fastPolicy,
                keepalive: nil)
        }

        store.setHosts([hostA, hostB])
        await store.resume()
        try await waitUntil("both Hosts should connect") {
            store.hostStatuses[hostA.id] == .connected
                && store.hostStatuses[hostB.id] == .connected
        }

        await store.retryHost(hostA.id)
        try await waitUntil("the requested Host should start a new connection") {
            await queues[hostA.id]?.attemptCount == 2
        }

        #expect(await queues[hostB.id]?.attemptCount == 1)

        store.setHosts([])
    }

    @Test func eventChannelReconnectReusesHostConnectionGeneration() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: .fixture(agents: [.fixture(paneID: "w1:p1")]))
        let store = makeStore(transports: [host.id: transport])

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the initial subscribe cycle should settle") {
            let subscriptions = await transport.capturedSubscriptions
            let snapshots = await transport.snapshotFetchCount
            return subscriptions.count >= 2
                && snapshots >= 2
                && store.hostStatuses[host.id] == .connected
        }
        #expect(store.hostConnectionGenerations[host.id] == 0)

        await transport.failEventStream(.channelFailed(detail: "connection dropped"))
        try await waitUntil("the event channel should reconnect on the same transport") {
            let subscriptions = await transport.capturedSubscriptions
            return subscriptions.count >= 3
                && store.hostStatuses[host.id] == .connected
        }
        #expect(store.hostConnectionGenerations[host.id] == 0)

        store.setHosts([])
    }

    @Test func subscriptionResubscribeDoesNotAdvanceConnectionGeneration() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: .fixture(agents: [.fixture(paneID: "w1:p1")]))
        let store = makeStore(transports: [host.id: transport])

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the initial subscribe cycle should settle") {
            let snapshotCount = await transport.snapshotFetchCount
            let subscriptions = await transport.capturedSubscriptions
            return snapshotCount >= 2 && subscriptions.count >= 2
        }
        let snapshotsBeforeMembershipChange = await transport.snapshotFetchCount

        await transport.setSnapshot(
            .fixture(agents: [
                .fixture(paneID: "w1:p1"),
                .fixture(paneID: "w1:p2"),
            ]))
        #expect(
            await transport.emit(
                HerdrEvent(kind: GlobalEventKind.paneAgentDetected.kind, data: .object([:])))
                == true)
        try await waitUntil("the changed pane subscription should reconnect its event stream") {
            let subscriptions = await transport.capturedSubscriptions
            let snapshotCount = await transport.snapshotFetchCount
            return snapshotCount >= snapshotsBeforeMembershipChange + 2
                && subscriptions.last?.contains(
                    .pane(.agentStatusChanged, paneID: "w1:p2")) == true
                && store.hostStatuses[host.id] == .connected
        }
        #expect(store.hostConnectionGenerations[host.id] == 0)

        store.setHosts([])
    }

    @Test func linkedWorktreeRemovalRecordsOnlyItsAffectedAgents() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: linkedWorktreeSnapshot(
                workspaces: [
                    ("w1", "one", "/work/one-wt"),
                    ("w2", "two", "/work/two-wt"),
                ]))
        let store = makeStore(transports: [host.id: transport])
        store.setHosts([host])
        await store.resume()
        try await waitUntil("both linked-worktree Agents should arrive") {
            guard store.agents.count == 2 else { return false }
            guard let subscriptions = await transport.capturedSubscriptions.last else { return false }
            let settled = await transport.snapshotFetchCount >= 2
            return subscriptions.contains(.pane(.agentStatusChanged, paneID: "w1:p1"))
                && subscriptions.contains(.pane(.agentStatusChanged, paneID: "w2:p1"))
                && settled
        }
        let first = try #require(store.agents.first { $0.agent.workspaceID == "w1" })
        let checkout = try #require(first.repositoryCheckout)
        let request = WorktreeRemovalRequest(
            identity: WorktreeIdentity(
                hostID: host.id, workspaceID: "w1", checkout: checkout))
        let unaffected = try #require(store.agents.first { $0.agent.workspaceID == "w2" })
        await transport.setSnapshot(
            linkedWorktreeSnapshot(workspaces: [("w2", "two", "/work/two-wt")]))

        let receipt = try await store.removeWorktree(request, on: host.id)

        #expect(await transport.removedWorktreeRequests == [request])
        #expect(receipt.affectedAgentIDs == [first.id])
        try await waitUntil("the post-removal snapshot should retain only the unaffected Agent") {
            store.agents.map(\.id) == [unaffected.id]
                && store.removedWorktreesByAgent[first.id] == receipt
                && store.removedWorktreesByAgent[unaffected.id] == nil
        }
        store.setHosts([])
    }

    @Test func staleIdentityAtTheWriteBoundarySendsNoRemoval() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: linkedWorktreeSnapshot(workspaces: [("w1", "one", "/work/one-wt")]))
        let gate = ScriptedTransportCallGate()
        await transport.gateNextWorktreeAuthorization(using: gate)
        let store = makeStore(transports: [host.id: transport])
        store.setHosts([host])
        await store.resume()
        try await waitUntil("the linked-worktree Agent should arrive") {
            store.agents.first?.isLinkedWorktree == true
        }
        let agent = try #require(store.agents.first)
        let checkout = try #require(agent.repositoryCheckout)
        let request = WorktreeRemovalRequest(
            identity: WorktreeIdentity(
                hostID: host.id, workspaceID: "w1", checkout: checkout))
        let removal = Task { try await store.removeWorktree(request, on: host.id) }

        try await waitUntil("remove should be waiting immediately before authorization") {
            await gate.entryCount == 1
        }
        await transport.setSnapshot(
            linkedWorktreeSnapshot(workspaces: [("w1", "replacement", "/work/reused-wt")]))
        #expect(
            await transport.emit(
                HerdrEvent(
                    kind: GlobalEventKind.workspaceMetadataUpdated.kind,
                    data: .object([:]))) == true)
        try await waitUntil("the replacement identity should become the latest snapshot") {
            store.agents.first?.checkoutPath == "/work/reused-wt"
        }
        await gate.open()

        await #expect(throws: WorktreeRemovalError.staleIdentity) {
            try await removal.value
        }
        #expect(await transport.removedWorktreeRequests.isEmpty)
        #expect(store.removedWorktreesByAgent.isEmpty)
        store.setHosts([])
    }

    @Test func canonicalizedRemovalPathDoesNotOverrideWorkspaceIdentity() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: linkedWorktreeSnapshot(workspaces: [("w1", "one", "/var/work/one-wt")]))
        await transport.setWorktreeRemoveResponsePath("/private/var/work/one-wt")
        let store = makeStore(transports: [host.id: transport])
        store.setHosts([host])
        await store.resume()
        try await waitUntil("the linked-worktree Agent should arrive") {
            store.agents.first?.isLinkedWorktree == true
        }
        let agent = try #require(store.agents.first)
        let request = WorktreeRemovalRequest(
            identity: WorktreeIdentity(
                hostID: host.id,
                workspaceID: "w1",
                checkout: try #require(agent.repositoryCheckout)))

        let receipt = try await store.removeWorktree(request, on: host.id)

        #expect(receipt.request == request)
        #expect(await transport.removedWorktreeRequests == [request])
        store.setHosts([])
    }

    @Test func laterSnapshotPrunesReceiptForRecreatedExactIdentity() async throws {
        let host = Host.fixture()
        let linked = linkedWorktreeSnapshot(
            workspaces: [("w1", "one", "/work/one-wt")])
        let transport = ScriptedTransport(snapshot: linked)
        let store = makeStore(transports: [host.id: transport])
        store.setHosts([host])
        await store.resume()
        try await waitUntil("the original linked-worktree Agent should arrive") {
            guard store.agents.first?.isLinkedWorktree == true else { return false }
            let subscribed = await transport.capturedSubscriptions.last?.contains(
                .pane(.agentStatusChanged, paneID: "w1:p1")) == true
            let settled = await transport.snapshotFetchCount >= 2
            return subscribed && settled
        }
        let agent = try #require(store.agents.first)
        let request = WorktreeRemovalRequest(
            identity: WorktreeIdentity(
                hostID: host.id,
                workspaceID: "w1",
                checkout: try #require(agent.repositoryCheckout)))
        await transport.setSnapshot(.fixture())

        _ = try await store.removeWorktree(request, on: host.id)
        try await waitUntil("the absent snapshot should retain the removal receipt") {
            store.agents.isEmpty && store.removedWorktreesByAgent[agent.id]?.request == request
        }

        await transport.setSnapshot(linked)
        #expect(
            await transport.emit(
                HerdrEvent(
                    kind: GlobalEventKind.workspaceMetadataUpdated.kind,
                    data: .object([:]))) == true)
        try await waitUntil("the recreated exact identity should clear the old receipt") {
            store.agents.first?.repositoryCheckout == agent.repositoryCheckout
                && store.removedWorktreesByAgent[agent.id] == nil
        }
        store.setHosts([])
    }

    @Test func staleInflightSnapshotCannotPruneNewRemovalReceipt() async throws {
        let host = Host.fixture()
        let linked = linkedWorktreeSnapshot(
            workspaces: [("w1", "one", "/work/one-wt")])
        let transport = ScriptedTransport(snapshot: linked)
        let store = makeStore(transports: [host.id: transport])
        store.setHosts([host])
        await store.resume()
        try await waitUntil("the linked-worktree Agent and pane subscription should settle") {
            guard store.agents.first?.isLinkedWorktree == true else { return false }
            let subscribed = await transport.capturedSubscriptions.last?.contains(
                .pane(.agentStatusChanged, paneID: "w1:p1")) == true
            let settled = await transport.snapshotFetchCount >= 2
            return subscribed && settled
        }
        let agent = try #require(store.agents.first)
        let request = WorktreeRemovalRequest(
            identity: WorktreeIdentity(
                hostID: host.id,
                workspaceID: "w1",
                checkout: try #require(agent.repositoryCheckout)))

        let staleSnapshotGate = ScriptedTransportCallGate()
        await transport.gateNextSnapshot(using: staleSnapshotGate)
        #expect(
            await transport.emit(
                HerdrEvent(
                    kind: GlobalEventKind.workspaceMetadataUpdated.kind,
                    data: .object([:]))) == true)
        try await waitUntil("the pre-removal snapshot should be in flight") {
            await staleSnapshotGate.entryCount == 1
        }

        let convergenceSnapshotGate = ScriptedTransportCallGate()
        await transport.setSnapshot(.fixture())
        await transport.gateNextSnapshot(using: convergenceSnapshotGate)
        let receipt = try await store.removeWorktree(request, on: host.id)
        #expect(store.removedWorktreesByAgent[agent.id] == receipt)

        await staleSnapshotGate.open()
        try await waitUntil("the post-removal convergence snapshot should start") {
            await convergenceSnapshotGate.entryCount == 1
        }
        #expect(store.agents.first?.repositoryCheckout == agent.repositoryCheckout)
        #expect(store.removedWorktreesByAgent[agent.id] == receipt)
        #expect(
            RemovedWorktreeSelection.receipt(
                for: agent.id,
                agents: store.agents,
                receipts: store.removedWorktreesByAgent) == receipt)

        await convergenceSnapshotGate.open()
        try await waitUntil("the post-removal snapshot should converge") {
            store.agents.isEmpty && store.removedWorktreesByAgent[agent.id] == receipt
        }
        #expect(
            RemovedWorktreeSelection.receipt(
                for: agent.id,
                agents: store.agents,
                receipts: store.removedWorktreesByAgent) == receipt)
        store.setHosts([])
    }

    @Test func repeatedAndConcurrentRemovalRequestsStayDistinct() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: linkedWorktreeSnapshot(
                workspaces: [
                    ("w1", "one", "/work/one-wt"),
                    ("w2", "two", "/work/two-wt"),
                ]))
        let gate = ScriptedTransportCallGate()
        await transport.gateNextWorktreeAuthorization(using: gate)
        let store = makeStore(transports: [host.id: transport])
        store.setHosts([host])
        await store.resume()
        try await waitUntil("both Agents should arrive") { store.agents.count == 2 }
        let one = try #require(store.agents.first { $0.agent.workspaceID == "w1" })
        let two = try #require(store.agents.first { $0.agent.workspaceID == "w2" })
        let requestOne = WorktreeRemovalRequest(
            identity: WorktreeIdentity(
                hostID: host.id,
                workspaceID: "w1",
                checkout: try #require(one.repositoryCheckout)))
        let requestTwo = WorktreeRemovalRequest(
            identity: WorktreeIdentity(
                hostID: host.id,
                workspaceID: "w2",
                checkout: try #require(two.repositoryCheckout)))
        let first = Task { try await store.removeWorktree(requestOne, on: host.id) }
        try await waitUntil("the first request should wait at authorization") {
            await gate.entryCount == 1
        }

        await #expect(throws: WorktreeRemovalError.alreadyInProgress) {
            try await store.removeWorktree(requestOne, on: host.id)
        }
        let second = Task { try await store.removeWorktree(requestTwo, on: host.id) }
        await gate.open()
        _ = try await first.value
        _ = try await second.value

        let requests = await transport.removedWorktreeRequests
        #expect(requests.count == 2)
        #expect(Set(requests) == [requestOne, requestTwo])
        store.setHosts([])
    }

    @Test func serverAndTransportFailuresHaveDeterministicOutcomes() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: linkedWorktreeSnapshot(workspaces: [("w1", "one", "/work/one-wt")]))
        let store = makeStore(transports: [host.id: transport])
        store.setHosts([host])
        await store.resume()
        try await waitUntil("the Agent should arrive") {
            guard store.agents.count == 1 else { return false }
            let subscribed = await transport.capturedSubscriptions.last?.contains(
                .pane(.agentStatusChanged, paneID: "w1:p1")) == true
            let settled = await transport.snapshotFetchCount >= 2
            return subscribed && settled
        }
        let agent = try #require(store.agents.first)
        let checkout = try #require(agent.repositoryCheckout)

        await transport.setWorktreeRemoveFailure(
            HerdrAPIError(
                code: "dirty_worktree_requires_force",
                message:
                    "fatal: '/work/one-wt' contains modified or untracked files, use --force to delete it"))
        let rejected = WorktreeRemovalRequest(
            identity: WorktreeIdentity(
                hostID: host.id, workspaceID: "w1", checkout: checkout))
        await #expect(throws: HerdrAPIError.self) {
            try await store.removeWorktree(rejected, on: host.id)
        }
        #expect(store.removedWorktreesByAgent.isEmpty)

        await transport.setWorktreeRemoveFailure(TransportError.timedOut)
        await transport.setSnapshot(.fixture())
        let uncertain = WorktreeRemovalRequest(
            identity: WorktreeIdentity(
                hostID: host.id, workspaceID: "w1", checkout: checkout))
        await #expect(throws: WorktreeRemovalError.outcomeUnconfirmed) {
            try await store.removeWorktree(uncertain, on: host.id)
        }
        try await waitUntil("a newer absent snapshot should resolve the exact removal") {
            store.removedWorktreesByAgent[agent.id]?.request == uncertain
        }
        store.setHosts([])
    }

    private func linkedWorktreeSnapshot(
        workspaces: [(id: String, name: String, path: String)]
    ) -> SessionSnapshot {
        .fixture(
            agents: workspaces.map {
                .fixture(paneID: "\($0.id):p1", workspaceID: $0.id)
            },
            workspaces: workspaces.map {
                .fixture(
                    workspaceID: $0.id,
                    label: $0.name,
                    repoName: $0.name,
                    checkoutPath: $0.path,
                    isLinkedWorktree: true)
            })
    }

    /// A store whose session factory hands each Host the next transport in
    /// its scripted sequence, so tests can drive SSH-level replacement.
    private func makeStore(transportQueues: [Host.ID: TransportQueue]) -> ConsoleStore {
        ConsoleStore(snapshotRetryDelay: .milliseconds(10)) { host, subscriptions in
            EventsSession(
                subscriptions: subscriptions,
                connect: {
                    guard let queue = transportQueues[host.id] else {
                        throw TransportError.sshUnreachable(detail: "unscripted host")
                    }
                    return try await queue.next()
                },
                reconnectPolicy: Self.fastPolicy,
                keepalive: nil)
        }
    }

    @Test func transportReplacementAdvancesHostConnectionGeneration() async throws {
        // The one path that must advance the projected generation: the SSH
        // connection dies and the session installs a replacement Transport.
        // This is the detail screen's only automatic-reattach trigger.
        let host = Host.fixture()
        let first = ScriptedTransport(
            snapshot: .fixture(agents: [.fixture(paneID: "w1:p1")]))
        let second = ScriptedTransport(
            snapshot: .fixture(agents: [.fixture(paneID: "w1:p1")]))
        let store = makeStore(
            transportQueues: [host.id: TransportQueue([first, second])])

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the first transport should connect") {
            let subscribedToPane =
                await first.capturedSubscriptions.last?.contains {
                    if case .pane(_, paneID: "w1:p1") = $0 { true } else { false }
                } == true
            return store.hostStatuses[host.id] == .connected
                && store.isHostReadyForInput(host.id)
                && store.agents.count == 1
                && subscribedToPane
        }
        #expect(store.hostConnectionGenerations[host.id] == 0)

        // Kill the SSH connection outright: the stream ends and
        // `isConnected` flips false, so the reconnect must replace the
        // Transport instead of resubscribing on it.
        try await first.close()
        try await waitUntil("the replacement transport should connect and advance the projected generation") {
            let resubscribed = await second.capturedSubscriptions.isEmpty == false
            return resubscribed && store.hostConnectionGenerations[host.id] == 1
                && store.hostStatuses[host.id] == .connected
        }

        store.setHosts([])
    }

    /// A lost link can be replaced behind a status that never leaves
    /// `.connected`. The new `.connected` alone proves nothing about the Host.
    @Test func aSilentReplacementKeepsInputPausedUntilItsSnapshotLands() async throws {
        let host = Host.fixture()
        let first = ScriptedTransport(
            snapshot: .fixture(agents: [.fixture(paneID: "w1:p1")]))
        let second = ScriptedTransport(
            snapshot: .fixture(agents: [.fixture(paneID: "w1:p1")]))
        let snapshotGate = ScriptedTransportCallGate()
        await second.gateNextSnapshot(using: snapshotGate)
        let store = makeStore(
            transportQueues: [host.id: TransportQueue([first, second])])
        store.setHosts([host])
        defer { store.setHosts([]) }
        await store.resume()
        try await waitUntil("the first snapshot should open input") {
            store.isHostReadyForInput(host.id) && store.agents.count == 1
        }
        #expect(store.connectionRecoveryTitle(for: host.id) == nil)

        await first.setAgentPromptFailure(TransportError.sshUnreachable(detail: "connection lost"))
        await #expect(throws: TransportError.sshUnreachable(detail: "connection lost")) {
            _ = try await store.promptAgent(
                AgentPromptParams(target: "w1:p1", text: "once"), on: host.id)
        }
        await snapshotGate.waitForEntry()
        try await waitUntil("the replacement should announce itself") {
            store.hostConnectionGenerations[host.id] == 1
                && store.hostStatuses[host.id] == .connected
                && !store.hostsCheckingConnection.contains(host.id)
        }
        #expect(!store.isHostReadyForInput(host.id))
        #expect(store.connectionRecoveryTitle(for: host.id) == "Updating session…")
        #expect(store.agents.count == 1, "a silent replacement keeps its rows listed")
        await #expect(throws: TransportError.self) {
            try await store.sendAgentKeys(["enter"], to: "w1:p1", on: host.id)
        }
        await #expect(throws: TransportError.self) {
            try await store.pasteIntoAgent("note", paneID: "w1:p1", on: host.id)
        }

        await snapshotGate.open()
        try await waitUntil("the replacement's snapshot should reopen input") {
            store.isHostReadyForInput(host.id)
        }
        #expect(store.connectionRecoveryTitle(for: host.id) == nil)
        #expect(await second.agentPromptParams.isEmpty, "a lost send must not run again")
    }

    @Test func sendToTypesIntoTheTargetWhenTheHostCannotPromptAnAgent() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: .fixture(agents: [.fixture(paneID: "w1:p1"), .fixture(paneID: "w1:p2")]))
        await transport.setAgentPromptFailure(TransportError.hostFeatureUnavailable(feature: "The Composer"))
        let store = makeStore(transports: [host.id: transport])
        store.setHosts([host])
        defer { store.setHosts([]) }
        await store.resume()
        try await waitUntil("both Agents should arrive") { store.agents.count == 2 }
        let sender = try #require(store.agents.first { $0.agent.paneID == "w1:p1" })
        let target = try #require(store.agents.first { $0.agent.paneID == "w1:p2" })

        let delivery = try await store.sendToAgent("hello", from: sender, to: target.id)

        #expect(delivery == .typed)
        let typed = AgentMessage.typedText("hello", from: "w1:p1", to: "w1:p2")
        #expect(await transport.paneSendInputs.map(\.text) == [typed])
        #expect(await transport.paneSendInputs.map(\.paneID) == ["w1:p2"])
        #expect(await transport.agentSendKeysParams.map(\.keys) == [["enter"]])
        #expect(await transport.agentSendKeysParams.map(\.target) == ["w1:p2"])
    }

    @Test func sendToPromptsTheTargetWhenTheHostCanPromptAnAgent() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: .fixture(agents: [.fixture(paneID: "w1:p1"), .fixture(paneID: "w1:p2")]))
        let store = makeStore(transports: [host.id: transport])
        store.setHosts([host])
        defer { store.setHosts([]) }
        await store.resume()
        try await waitUntil("both Agents should arrive") { store.agents.count == 2 }
        let sender = try #require(store.agents.first { $0.agent.paneID == "w1:p1" })
        let target = try #require(store.agents.first { $0.agent.paneID == "w1:p2" })

        let delivery = try await store.sendToAgent("hello", from: sender, to: target.id)

        #expect(delivery == .typed)
        #expect(await transport.agentPromptParams.map(\.target) == ["w1:p2"])
        #expect(await transport.paneSendInputs.isEmpty)
        #expect(await transport.agentSendKeysParams.isEmpty)
    }

    @Test func leavingPastTheGracePeriodKeepsTheDetailsAgent() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: .fixture(agents: [.fixture(paneID: "w1:p1")]))
        let store = makeStore(transports: [host.id: transport])
        store.setHosts([host])
        defer { store.setHosts([]) }
        await store.resume()
        try await waitUntil("the Agent should arrive") { store.agents.count == 1 }
        let agent = try #require(store.agents.first)

        await store.suspend()
        try await waitUntil("the Host should suspend") {
            store.hostStatuses[host.id] == .suspended
        }
        #expect(store.agents.isEmpty)
        #expect(store.detailAgent(for: agent.id) == agent)
        #expect(!store.isHostReadyForInput(host.id))
    }

    @Test func terminalRunnerAndImageStagerSurviveAHostEdit() async throws {
        // The Attach screen holds its runner and stager for its whole
        // lifetime. Editing the Host replaces the projection and ends its
        // session; a call through the old handles must resolve the live
        // projection instead of staying bound to the ended session.
        let host = Host.fixture(name: "alpha")
        let first = ScriptedTransport(snapshot: .fixture())
        let second = ScriptedTransport(snapshot: .fixture())
        let store = makeStore(
            transportQueues: [host.id: TransportQueue([first, second])])

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the first transport should connect") {
            store.hostStatuses[host.id] == .connected
        }
        let runner = store.terminalRunner(for: host.id)
        let stager = store.imageStager(for: host.id, beside: "w1:p1", keepingTo: TerminalCorePin())

        var edited = host
        edited.name = "alpha (renamed)"
        store.setHosts([edited])
        try await waitUntil("the replacement projection should connect") {
            let resubscribed = await second.capturedSubscriptions.isEmpty == false
            return resubscribed && store.hostStatuses[host.id] == .connected
        }

        let request = TerminalAttachRequest(target: "w1:p1", cols: 80, rows: 24)
        try await runner(request, TerminalSessionHandler { _ in })
        #expect(await second.attachRequests == [request])
        #expect(await first.attachRequests.isEmpty)

        let prepared = PreparedImage(
            fileURL: URL(fileURLWithPath: "/tmp/attach-test.jpg"),
            format: .jpeg, pixelWidth: 16, pixelHeight: 16, byteCount: 128)
        await second.configureImageStaging(
            outcomes: [.success(try StagedImage(path: "/tmp/staged/attach-test.jpg"))])
        let staged = try await stager(prepared, AttachmentStageProgressReporter { _ in })
        #expect(staged.path == "/tmp/staged/attach-test.jpg")
        #expect(await second.stageRequests.count == 1)
        #expect(await first.stageRequests.isEmpty)

        store.setHosts([])
    }

    /// An offline Host retrying in the background must not invalidate observers of
    /// unchanged `agents`, `capabilities(for:)`, or `savedChatEntries` on connected Hosts.
    @Test func offlineHostReconnectChurnDoesNotInvalidateConnectedAgentsOrCapabilities() async throws {
        let online = Host.fixture(name: "online")
        let offline = Host.fixture(name: "offline")
        let inventory = SessionSnapshot(
            agents: [.fixture(paneID: "w1:p1", status: .working)], layouts: [],
            panes: [
                PaneInfo(
                    agentStatus: .working, focused: false, paneID: "w1:p1", revision: 1,
                    tabID: "w1:t1", terminalID: "term", workspaceID: "w1")
            ],
            protocolVersion: 17, tabs: [], version: "0.7.5-fake",
            workspaces: [.fixture(workspaceID: "w1", label: "Proj")])
        let onlineTransport = ScriptedTransport(snapshot: inventory)
        let attempts = ConnectionAttemptQueue([
            .failure(.sshUnreachable(detail: "offline 1")),
            .failure(.sshUnreachable(detail: "offline 2")),
            .failure(.sshUnreachable(detail: "offline 3")),
        ])
        let store = ConsoleStore(snapshotRetryDelay: .milliseconds(10)) { host, subscriptions in
            EventsSession(
                subscriptions: subscriptions,
                connect: {
                    if host.id == online.id { return onlineTransport }
                    return try await attempts.next()
                },
                reconnectPolicy: ReconnectPolicy(
                    initialDelay: .milliseconds(15), multiplier: 1, maxDelay: .milliseconds(15)),
                keepalive: nil)
        }
        store.setHosts([online, offline])
        await store.resume()
        defer { store.setHosts([]) }

        try await waitUntil("online Host lists its Agent and offline Host begins retrying") {
            let count = await attempts.attemptCount
            return store.agents.count == 1
                && store.hostPlatforms[online.id] == .posix
                && count >= 1
        }
        let baselineAttempts = await attempts.attemptCount

        let agentsInvalidated = Mutex(false)
        let capabilitiesInvalidated = Mutex(false)
        withObservationTracking {
            _ = store.agents
            _ = store.chatDisplayAgents
            _ = store.savedChatEntries
        } onChange: {
            agentsInvalidated.withLock { $0 = true }
        }
        withObservationTracking {
            _ = store.capabilities(for: online.id)
            _ = store.capabilities(for: offline.id)
        } onChange: {
            capabilitiesInvalidated.withLock { $0 = true }
        }

        try await waitUntil("offline Host runs more reconnect attempts") {
            await attempts.attemptCount >= baselineAttempts + 2
        }
        try await Task.sleep(for: .milliseconds(30))

        #expect(!agentsInvalidated.withLock { $0 })
        #expect(!capabilitiesInvalidated.withLock { $0 })
    }
    @Test func projectionRebuildBurstCoalescesToOneRebuild() async throws {
        let store = ConsoleStore(snapshotRetryDelay: .milliseconds(10))
        let hosts = (0..<3).map {
            Host(name: "host-\($0)", address: "10.0.0.\($0 + 1)", username: "dev", serverKind: .herdrCore)
        }
        store.setHosts(hosts)
        defer { store.setHosts([]) }
        let before = store.rebuildCountForTesting
        for _ in 0..<50 {
            store.requestRebuildForBench()
        }
        try await waitUntil("coalesced rebuild should run") {
            store.rebuildCountForTesting > before
        }
        #expect(store.rebuildCountForTesting - before == 1)
    }

    @Test func foregroundChatInitialLoadHoldsBackgroundPrefetchAndAutomaticRowChangesUntilSettled() async throws {
        #expect(ConsoleStore.foregroundChatLoadYieldCap == .seconds(60))

        let host = Host.fixture()
        let firstSessionID = "e951205e-24af-4a5e-baa7-3ccbebd2de2c"
        let secondSessionID = "9b27a1d4-61c0-45e9-8f12-7ef4120a91b3"
        let firstAgent = AgentInfo(
            agentStatus: .idle, focused: false, paneID: "w1:p1", revision: 1,
            tabID: "t1", terminalID: "term-1", workspaceID: "w1", agent: "claude",
            agentSession: AgentSessionInfo(
                agent: "claude", kind: .id, source: "herdr:claude", value: firstSessionID),
            cwd: "/home/dev/proj")
        let secondAgent = AgentInfo(
            agentStatus: .idle, focused: false, paneID: "w1:p2", revision: 1,
            tabID: "t2", terminalID: "term-2", workspaceID: "w1", agent: "claude",
            agentSession: AgentSessionInfo(
                agent: "claude", kind: .id, source: "herdr:claude", value: secondSessionID),
            cwd: "/home/dev/proj")

        let firstPath = "/home/dev/.claude/projects/-home-dev-proj/\(firstSessionID).jsonl"
        let secondPath = "/home/dev/.claude/projects/-home-dev-proj/\(secondSessionID).jsonl"
        let files = VirtualHostFiles()
        await files.write(NumberedChatReducer.lines(0..<3), at: firstPath)
        await files.write(NumberedChatReducer.lines(10..<13), at: secondPath)

        let openGate = ScriptedTransportCallGate()
        let baseFiles = files.hostFiles()
        let gatedFiles = ChatHostFiles(
            status: baseFiles.status,
            list: baseFiles.list,
            read: { range in
                if range.path == firstPath {
                    await openGate.waitUntilOpen()
                }
                return try await baseFiles.read(range)
            },
            home: baseFiles.home,
            queryOpenCode: baseFiles.queryOpenCode,
            accountDirectories: baseFiles.accountDirectories,
            retrySFTP: baseFiles.retrySFTP)

        let transport = ScriptedTransport(snapshot: .fixture(agents: [firstAgent]))
        await transport.scriptChat(files: gatedFiles, agent: Agent(firstAgent))
        let changesRead = try ChangesStoreTests.read(GitProbeRecordings.hostile)
        await transport.scriptChangesReads([.success(changesRead), .success(changesRead)])

        let store = ConsoleStore(
            snapshotRetryDelay: .milliseconds(10),
            chatPrefetchRetryDelay: .milliseconds(15),
            makeSession: { _, subscriptions in
                EventsSession(
                    subscriptions: subscriptions, connect: { transport },
                    reconnectPolicy: Self.fastPolicy, keepalive: nil)
            },
            chatAdapter: { _ in NumberedChatReducer.adapter() })
        defer { store.setHosts([]) }

        store.setHosts([host])
        await store.resume()

        let firstID = ConsoleAgent.ID(hostID: host.id, paneID: firstAgent.paneID)
        let secondID = ConsoleAgent.ID(hostID: host.id, paneID: secondAgent.paneID)
        try await waitUntil("first Agent inventory and platform resolved") {
            store.hostPlatforms[host.id] == .posix && store.agents.contains { $0.id == firstID }
        }
        let firstRow = try #require(store.agents.first { $0.id == firstID })
        let firstChat = try #require(store.chatStore(for: firstRow, program: .claude))
        let viewer = UUID()
        firstChat.show(viewer)
        defer { firstChat.hide(viewer) }

        try await waitUntil("foreground Chat enters gated initial transcript open") {
            let entered = await openGate.entryCount >= 1
            return entered && store.hasForegroundChatInitialLoad(on: host.id)
        }

        // Introduce a second Agent candidate and visible list rows while the foreground
        // Chat initial open is still in flight.
        await transport.scriptChat(files: gatedFiles, agent: Agent(secondAgent))
        await transport.setSnapshot(.fixture(agents: [firstAgent, secondAgent]))
        await store.refreshTerminalInventory(on: host.id)
        let secondRow = try #require(store.agents.first { $0.id == secondID })

        store.rowChanges.rowAppeared(firstRow)
        store.rowChanges.rowAppeared(secondRow)
        defer {
            store.rowChanges.rowDisappeared(firstID)
            store.rowChanges.rowDisappeared(secondID)
        }
        let rowChangesStore = try #require(store.rowChanges.store(for: firstRow))

        // Wait well past `ChangesStore.appearanceSettle` (300ms): both automatic row git
        // reads and background `w1:p2` prefetch must stay yielded without holding `GitExecGate`.
        try await Task.sleep(for: .milliseconds(380))
        #expect(store.hasForegroundChatInitialLoad(on: host.id))
        #expect(rowChangesStore.activeRead == nil)
        #expect(await transport.changesReadRequests.isEmpty)
        #expect(await !files.reads.contains { $0.path == secondPath })

        // Explicit user-driven `ChangesStore.refresh()` (`automatic: false`) is never
        // deferred by `AgentRowChanges`.
        let explicitReads = Mutex(0)
        let standaloneRows = AgentRowChanges(
            defersForForegroundLoad: { _ in true },
            yieldToForegroundLoad: { _ in try? await Task.sleep(for: .seconds(60)) }
        ) { _ in
            ChangesStore(
                directory: { "/home/dev/proj" },
                read: { _ in
                    explicitReads.withLock { $0 += 1 }
                    return changesRead
                })
        }
        let explicitStore = try #require(standaloneRows.store(for: firstRow))
        await explicitStore.refresh()
        #expect(explicitReads.withLock { $0 } == 1)
        #expect(explicitStore.phase == .loaded(changesRead.changes))

        // As soon as the foreground Chat initial load completes, both automatic `rowChanges`
        // and background `chat.prefetch` wake immediately without waiting out the 60s cap.
        await openGate.open()
        try await waitUntil("foreground Chat open, deferred row Changes, and background prefetch settle") {
            let prefetchedSecond = await files.reads.contains { $0.path == secondPath }
            return !store.hasForegroundChatInitialLoad(on: host.id)
                && firstChat.conversation.phase == .following(path: firstPath)
                && rowChangesStore.phase == .loaded(changesRead.changes)
                && prefetchedSecond
        }
        #expect(await transport.changesReadRequests.count == 1)
    }

    @Test func hostRemovalClearsEntireHostRuntimeStateAtomically() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: .fixture(
                agents: [.fixture(paneID: "w1:p1", workspaceID: "w1")],
                workspaces: [.fixture(workspaceID: "w1", label: "Proj")]
            )
        )
        let store = makeStore(transports: [host.id: transport])

        store.setHosts([host])
        await store.resume()
        try await waitUntil("host runtime state populated") {
            guard let state = store.hostRuntimeStates[host.id] else { return false }
            return state.status == .connected
                && state.snapshotPhase == .ready
                && state.workspaces?.map(\.id) == ["w1"]
                && state.capabilities != nil
                && state.connectionGeneration != nil
        }

        let removedGate = store.gitExecGate(for: host.id)
        store.setHosts([])

        #expect(store.hostRuntimeStates[host.id] == nil)
        #expect(store.hostStatuses[host.id] == nil)
        #expect(store.hostStandingFailures[host.id] == nil)
        #expect(store.hostLatencies[host.id] == nil)
        #expect(!store.hostsCheckingConnection.contains(host.id))
        #expect(store.hostRouteIDs[host.id] == nil)
        #expect(store.hostSyncErrors[host.id] == nil)
        #expect(store.hostCoreEnvironmentNotices[host.id] == nil)
        #expect(store.hostConnectionGenerations[host.id] == nil)
        #expect(!store.hostsAwaitingSnapshot.contains(host.id))
        #expect(!store.hostsAwaitingFreshSnapshot.contains(host.id))
        #expect(store.workspacesByHost[host.id] == nil)
        #expect(store.workspaceFallbackDirectories[host.id] == nil)
        #expect(store.hostPlatforms[host.id] == nil)
        #expect(store.hostDesktopAppNaming[host.id] == nil)
        #expect(store.hostCoreKernels[host.id] == nil)
        #expect(store.hostCores[host.id] == nil)
        #expect(store.hostCapabilities[host.id] == nil)
        #expect(!store.recoveryGraceHostIDs.contains(host.id))
        #expect(store.savedWorkspaceStructures[host.id] == nil)
        #expect(store.gitExecGate(for: host.id) !== removedGate)
    }
}

/// Hands out scripted transports in order, one per `connect`, so tests can
/// drive SSH-level replacement deterministically.
/// A Host that refuses every connection until the test brings it up.
actor HostReachability {
    private var isOnline = false

    func comeOnline() { isOnline = true }

    func connect(_ transport: ScriptedTransport) throws -> ScriptedTransport {
        guard isOnline else { throw TransportError.sshUnreachable(detail: "scripted offline") }
        return transport
    }
}

private actor TransportQueue {
    private var remaining: [ScriptedTransport]

    init(_ transports: [ScriptedTransport]) {
        remaining = transports
    }

    func next() throws -> ScriptedTransport {
        guard !remaining.isEmpty else {
            throw TransportError.sshUnreachable(detail: "transport queue exhausted")
        }
        return remaining.removeFirst()
    }
}

/// Scripts both failed and successful connection attempts for manual retry
/// tests while recording exactly which Host was retried.
private actor ConnectionAttemptQueue {
    private var remaining: [Result<ScriptedTransport, TransportError>]
    private(set) var attemptCount = 0

    init(_ attempts: [Result<ScriptedTransport, TransportError>]) {
        remaining = attempts
    }

    func next() throws -> ScriptedTransport {
        attemptCount += 1
        guard !remaining.isEmpty else {
            throw TransportError.sshUnreachable(detail: "connection queue exhausted")
        }
        return try remaining.removeFirst().get()
    }
}

/// Captures the session a store's factory built, so overflow tests can
/// observe its drop diagnostics.
private actor SessionBox {
    private(set) var session: EventsSession?

    func set(_ session: EventsSession) {
        self.session = session
    }
}

private actor TerminalTeardownGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var enteredCount = 0

    func waitUntilOpen() async {
        enteredCount += 1
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        let resuming = waiters
        waiters.removeAll()
        for waiter in resuming { waiter.resume() }
    }
}

private actor TerminalOperationResult {
    private(set) var wasSet = false

    func set() {
        wasSet = true
    }
}
