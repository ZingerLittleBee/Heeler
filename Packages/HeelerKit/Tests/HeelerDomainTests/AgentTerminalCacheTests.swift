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

@MainActor
@Suite("Retained Agent terminals")
struct AgentTerminalCacheTests {
    @Test func herdrTUIReleaseDetachesImmediatelyWithoutClosingTheRemotePane() async throws {
        let (_, transport, console, agent) = try await connectedAgent()
        let cache = AgentTerminalCache()
        let owner = UUID()
        let first = cache.acquire(agent: agent, console: console, ownerID: owner)
        #expect(await transport.attachRequests.isEmpty)
        first.attach.viewDidResize(cols: 62, rows: 97)
        try await waitUntil { await transport.hasLiveAttachSession }

        cache.release(first, ownerID: owner)
        #expect(cache.entries.isEmpty)
        #expect(!first.isRetained)
        try await waitUntil { await transport.hasLiveAttachSession == false }
        #expect(await transport.closedPanes.isEmpty)

        let returned = cache.acquire(agent: agent, console: console, ownerID: owner)
        #expect(returned !== first)
        returned.attach.viewDidResize(cols: 62, rows: 97)
        try await waitUntil { await transport.attachRequests.count == 2 }
        await cache.suspend()
        console.setHosts([])
    }

    @Test func herdrTUIReacquireAwaitsPriorTeardownBeforeOpeningReplacement() async throws {
        let (_, transport, console, agent) = try await connectedAgent()
        let gate = ScriptedTransportCallGate()
        await transport.gateNextAttachEnd(on: gate)
        let cache = AgentTerminalCache()
        let owner = UUID()
        let first = cache.acquire(agent: agent, console: console, ownerID: owner)
        first.attach.viewDidResize(cols: 62, rows: 97)
        try await waitUntil { await transport.hasLiveAttachSession }

        cache.release(first, ownerID: owner)
        await gate.waitForEntry()
        let second = cache.acquire(agent: agent, console: console, ownerID: owner)
        second.attach.viewDidResize(cols: 62, rows: 97)
        await Task.yield()
        #expect(await transport.attachRequests.count == 1)

        await gate.open()
        try await waitUntil { await transport.attachRequests.count == 2 }
        #expect(cache.entries[agent.id] === second)
        await cache.suspend()
        console.setHosts([])
    }

    @Test func releaseByAgentIDReleasesVisibleEntryAndLeavesAlreadyReleasedEntryAlone() async throws {
        let (_, transport, console, agent) = try await connectedAgent()
        let cache = AgentTerminalCache(idleTimeout: .seconds(300))
        let owner = UUID()

        let tuiEntry = cache.acquire(agent: agent, console: console, ownerID: owner)
        tuiEntry.attach.viewDidResize(cols: 80, rows: 24)
        try await waitUntil { await transport.hasLiveAttachSession }
        cache.release(agentID: agent.id, ownerID: UUID())
        #expect(cache.entries[agent.id] === tuiEntry)
        cache.release(agentID: agent.id, ownerID: owner)
        #expect(cache.entries.isEmpty)
        try await waitUntil { await transport.hasLiveAttachSession == false }

        let retained = cache.acquire(
            agent: agent, console: console, ownerID: owner, retainsWhenHidden: true)
        cache.release(retained, ownerID: owner)
        #expect(cache.entries[agent.id] === retained)
        cache.release(agentID: agent.id, ownerID: owner)
        #expect(cache.entries[agent.id] === retained)
        await cache.suspend()
        console.setHosts([])
    }

    @Test func selectionIsLazyAndReturningKeepsTheLiveAgentPipeline() async throws {
        let (host, transport, console, agent) = try await connectedAgent()
        let cache = AgentTerminalCache()
        let owner = UUID()
        let first = cache.acquire(
            agent: agent, console: console, ownerID: owner, retainsWhenHidden: true)
        #expect(await transport.attachRequests.isEmpty)
        first.attach.viewDidResize(cols: 80, rows: 24)
        try await waitUntil { await transport.hasLiveAttachSession }
        let surfaceID = first.attach.terminalID

        cache.release(first, ownerID: owner)
        #expect(await transport.hasLiveAttachSession)
        let returned = cache.acquire(
            agent: agent, console: console, ownerID: owner, retainsWhenHidden: true)
        #expect(returned === first)
        #expect(returned.attach.terminalID == surfaceID)
        #expect(await transport.attachRequests.count == 1)
        await cache.suspend()
        #expect(await transport.hasLiveAttachSession == false)
        #expect(cache.entries.isEmpty)
        console.setHosts([])
        #expect(host.id == agent.hostID)
    }

    /// What the cache holds for another core is another Terminal at this address,
    /// so a detail keeping to its own core never takes it over.
    @Test func anEntryKeepingToAnotherCoreIsNotTheDetailsOwn() async throws {
        let (_, _, console, agent) = try await connectedAgent()
        let cache = AgentTerminalCache()
        let owner = UUID()
        let old = TerminalCorePin(joined: "c1")
        let first = cache.acquire(
            agent: agent, console: console, ownerID: owner, corePin: old, retainsWhenHidden: true)
        cache.release(first, ownerID: owner)

        let same = cache.acquire(
            agent: agent, console: console, ownerID: owner, corePin: TerminalCorePin(joined: "c1"),
            retainsWhenHidden: true)
        #expect(same === first)
        cache.release(same, ownerID: owner)

        let other = cache.acquire(
            agent: agent, console: console, ownerID: owner, corePin: TerminalCorePin(joined: "c2"),
            retainsWhenHidden: true)
        #expect(other !== first)

        await cache.suspend()
        console.setHosts([])
    }

    @Test func expiryStopsAnIdleAgentWithoutClosingItsRemotePane() async throws {
        let (_, transport, console, agent) = try await connectedAgent()
        let cache = AgentTerminalCache(idleTimeout: .milliseconds(20))
        let owner = UUID()
        let entry = cache.acquire(
            agent: agent, console: console, ownerID: owner, retainsWhenHidden: true)
        entry.attach.viewDidResize(cols: 80, rows: 24)
        try await waitUntil { await transport.hasLiveAttachSession }
        cache.release(entry, ownerID: owner)
        try await waitUntil { cache.entries.isEmpty && !entry.isRetained }
        try await waitUntil { await transport.hasLiveAttachSession == false }
        #expect(await transport.closedPanes.isEmpty)
        await cache.suspend()
        console.setHosts([])
    }

    @Test func anotherWindowGetsAFreshSurfaceAndOldReleaseCannotRetireIt() async throws {
        let (_, transport, console, agent) = try await connectedAgent()
        let cache = AgentTerminalCache()
        let firstOwner = UUID()
        let secondOwner = UUID()
        let first = cache.acquire(agent: agent, console: console, ownerID: firstOwner)
        first.attach.viewDidResize(cols: 80, rows: 24)
        try await waitUntil { await transport.hasLiveAttachSession }
        let second = cache.acquire(agent: agent, console: console, ownerID: secondOwner)
        #expect(first !== second)
        #expect(!first.isRetained)
        second.attach.viewDidResize(cols: 80, rows: 24)
        cache.release(first, ownerID: firstOwner)
        try await waitUntil { await transport.attachRequests.count == 2 }
        #expect(cache.entries[agent.id] === second)
        #expect(second.isRetained)
        await cache.suspend()
        console.setHosts([])
    }

    @Test func obsoleteSnapshotCannotEvictASelectedAgent() async throws {
        let (_, _, console, agent) = try await connectedAgent()
        let cache = AgentTerminalCache()
        let entry = cache.acquire(agent: agent, console: console, ownerID: UUID())
        await cache.reconcile(hostID: agent.hostID, agents: [], isCurrent: { false })
        #expect(cache.entries[agent.id] === entry)
        await cache.reconcile(hostID: agent.hostID, agents: [])
        #expect(cache.entries.isEmpty)
        await cache.suspend()
        console.setHosts([])
    }

    @Test func nonTmuxReconcileKeepsIdlePinnedEntryWhileTmuxServerChangeEvictsIt() async throws {
        let (_, _, console, agent) = try await connectedAgent()
        let cache = AgentTerminalCache()
        let owner = UUID()
        let entry = cache.acquire(
            agent: agent, console: console, ownerID: owner, corePin: TerminalCorePin(joined: "s1"),
            retainsWhenHidden: true)
        cache.release(entry, ownerID: owner)

        // Non-tmux Hosts pass `tmuxServerInstance: nil`: an idle pinned entry stays.
        await cache.reconcile(hostID: agent.hostID, agents: [agent], tmuxServerInstance: nil)
        #expect(cache.entries[agent.id] === entry)

        // A tmux server restart (`s2`) evicts the idle entry pinned to `s1`.
        await cache.reconcile(hostID: agent.hostID, agents: [agent], tmuxServerInstance: "s2")
        #expect(cache.entries.isEmpty)
        await cache.suspend()
        console.setHosts([])
    }

    @Test func changedRouteAllowsAgentEvictionBeforeItsViewDisappears() async throws {
        let (_, transport, console, agent) = try await connectedAgent()
        let budget = TerminalRetentionBudget(maximumPerHost: 3)
        let cache = AgentTerminalCache(budget: budget)
        let presentation = AgentPresentationProbe()
        let entry = cache.acquire(
            agent: agent, console: console, ownerID: UUID(), isPresented: { presentation.isPresented })
        entry.attach.viewDidResize(cols: 80, rows: 24)
        try await waitUntil { await transport.hasLiveAttachSession }
        for id in ["shell-one", "shell-two"] {
            try await budget.admit(key: .init(hostID: agent.hostID, terminalID: id), ownerID: UUID(),
                                   isVisible: { true }, onEvict: {})
        }
        presentation.isPresented = false
        try await budget.admit(key: .init(hostID: agent.hostID, terminalID: "next"), ownerID: UUID(),
                               isVisible: { true }, onEvict: {})
        #expect(!entry.isRetained)
        #expect(cache.entries.isEmpty)
        #expect(await transport.hasLiveAttachSession == false)
        await cache.suspend()
        console.setHosts([])
    }

    private func connectedAgent() async throws -> (Host, ScriptedTransport, ConsoleStore, ConsoleAgent) {
        let host = Host.fixture()
        let transport = ScriptedTransport(snapshot: .fixture(agents: [.fixture(paneID: "w1:p1")]))
        let console = ConsoleStore { _, subscriptions in
            EventsSession(subscriptions: subscriptions, connect: { transport }, keepalive: nil)
        }
        console.setHosts([host])
        await console.resume()
        try await waitUntil { console.agents.count == 1 }
        return (host, transport, console, try #require(console.agents.first))
    }

    private func waitUntil(
        timeout: Duration = .seconds(20),
        sourceLocation: SourceLocation = #_sourceLocation,
        _ condition: () async -> Bool
    ) async throws {
        var budget = PollBudget(timeout)
        while budget.hasTimeLeft {
            if await condition() { return }
            try await budget.nextPoll()
        }
        #expect(await condition(), sourceLocation: sourceLocation)
    }
}

@MainActor
private final class AgentPresentationProbe {
    var isPresented = true
}
