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
@Suite("An open Claude request puts its Agent first in the list", .timeLimit(.minutes(1)))
struct ClaudeRequestBlockedOrderTests {
    private static nonisolated let fastPolicy = ReconnectPolicy(
        initialDelay: .milliseconds(10), multiplier: 2, maxDelay: .milliseconds(50))

    private actor Output {
        var text = ""
        func set(_ text: String) { self.text = text }
    }

    private func info(_ pane: String, _ status: AgentStatus, kind: String = "claude") -> AgentInfo {
        AgentInfo(
            agentStatus: status, focused: false, paneID: pane, revision: 1,
            tabID: "t1", terminalID: "term-\(pane)", workspaceID: "w1", agent: kind,
            agentSession: nil, cwd: "/home/dev/proj")
    }

    private func rig(
        _ infos: [AgentInfo], pids: [String: Int], output: Output
    ) async -> (store: ConsoleStore, host: Host, transport: ScriptedTransport) {
        let host = Host.fixture()
        let transport = ScriptedTransport(snapshot: .fixture(agents: infos))
        await transport.scriptProcesses(
            byPane: Dictionary(
                uniqueKeysWithValues: pids.map {
                    ($0.key, PaneProcessInfo(paneID: $0.key, foregroundProcesses: [PaneProcessInfoProcess(name: "claude", pid: $0.value)]))
                }))
        await transport.scriptMemberScripts { await output.text }
        var timing = ClaudeRequestWatch.Timing()
        timing.quiet = .milliseconds(15)
        timing.open = .milliseconds(15)
        let store = ConsoleStore(
            snapshotRetryDelay: .milliseconds(10), pins: PinnedAgentsStore(defaults: InMemoryUserDefaults()),
            makeSession: { _, subscriptions in
                EventsSession(
                    subscriptions: subscriptions, connect: { transport },
                    reconnectPolicy: Self.fastPolicy, keepalive: nil)
            },
            claudeRequestTiming: timing)
        store.setHosts([host])
        await store.resume()
        return (store, host, transport)
    }

    private func waitUntil(
        _ comment: Comment, sourceLocation: SourceLocation = #_sourceLocation, condition: () async -> Bool
    ) async throws {
        var budget = PollBudget(.seconds(15))
        while budget.hasTimeLeft {
            if await condition() { return }
            try await budget.nextPoll()
        }
        #expect(await condition(), comment, sourceLocation: sourceLocation)
    }

    @Test("The Agent that asked sorts first and reads Blocked, then drops back when the request goes")
    func openRequestSortsFirstThenClears() async throws {
        let output = Output()
        let (store, _, _) = await rig(
            [info("w1:p1", .idle), info("w1:p2", .working), info("w1:p3", .working)],
            pids: ["w1:p1": 100, "w1:p2": 200, "w1:p3": 300], output: output)
        defer { store.setHosts([]) }
        try await waitUntil("the list shows every Agent") { store.agents.count == 3 }
        #expect(store.agents.map(\.agent.paneID) == ["w1:p2", "w1:p3", "w1:p1"])

        await output.set("HEELER_CLAUDE_OPEN 300.9999\n")
        try await waitUntil("the Agent with the open request sorts first as Blocked") {
            store.agents.first?.agent.paneID == "w1:p3" && store.agents.first?.agent.status == .blocked
        }
        #expect(store.agents.map(\.agent.status) == [.blocked, .working, .idle])
        #expect(store.agents.map(\.agent.paneID) == ["w1:p3", "w1:p2", "w1:p1"])

        await output.set("")
        try await waitUntil("the Agent goes back to what herdr reports") {
            store.agents.map(\.agent.paneID) == ["w1:p2", "w1:p3", "w1:p1"]
        }
        #expect(store.agents.map(\.agent.status) == [.working, .working, .idle])
    }

    private func feedBanners(
        from store: ConsoleStore, into banners: AgentNotificationBannerStore
    ) -> Task<Void, Never> {
        Task { @MainActor in
            var lastAgents = store.agents
            var lastRevision = store.claudeRequestBaselineRevision
            banners.agentsDidChange(lastAgents)
            while !Task.isCancelled {
                let agents = store.agents
                let revision = store.claudeRequestBaselineRevision
                if agents != lastAgents || revision != lastRevision {
                    lastAgents = agents
                    lastRevision = revision
                    banners.agentsDidChange(agents)
                }
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
    }

    @Test("The Blocked alert fires once for an open request, and not again when herdr also says Blocked")
    func alertFiresOnce() async throws {
        let output = Output()
        let (store, host, _) = await rig(
            [info("w1:p1", .working)], pids: ["w1:p1": 100], output: output)
        defer { store.setHosts([]) }
        let sounds = Counter()
        let banners = AgentNotificationBannerStore(
            holdDuration: .milliseconds(20), dismissDelay: .seconds(30),
            presentedAgent: { nil }, triggers: { _ in NotificationTriggerPreferences() },
            playSound: { sounds.count += 1 },
            isAwaitingStatusBaseline: { store.isAwaitingClaudeRequestBaseline(for: $0) })
        let feeder = feedBanners(from: store, into: banners)
        defer { feeder.cancel() }
        try await waitUntil("the baseline settles as Working") {
            store.agents.count == 1
                && store.agents.first?.agent.status == .working
                && !store.isAwaitingClaudeRequestBaseline(for: store.agents[0].id)
        }
        try await Task.sleep(for: .milliseconds(40))

        await output.set("HEELER_CLAUDE_OPEN 100.9\n")
        try await waitUntil("the alert shows") { banners.banner != nil }
        #expect(banners.banner?.target == AgentNotificationTarget(hostID: host.id, paneID: "w1:p1"))
        #expect(sounds.count == 1)

        banners.agentsDidChange(store.agents)
        var herdrBlocked = try #require(store.agents.first)
        herdrBlocked.agent.status = .blocked
        banners.agentsDidChange([herdrBlocked])
        try await Task.sleep(for: .milliseconds(150))
        #expect(sounds.count == 1)
    }

    @Test("Cold launch with an already-open Claude request sorts first as Blocked without alerting")
    func coldLaunchWithOpenRequestDoesNotAlert() async throws {
        let output = Output()
        await output.set("HEELER_CLAUDE_OPEN 200.9\n")
        let (store, host, _) = await rig(
            [info("w1:p1", .working), info("w1:p2", .working)],
            pids: ["w1:p1": 100, "w1:p2": 200], output: output)
        defer { store.setHosts([]) }
        let sounds = Counter()
        let banners = AgentNotificationBannerStore(
            holdDuration: .milliseconds(20), dismissDelay: .seconds(30),
            presentedAgent: { nil }, triggers: { _ in NotificationTriggerPreferences() },
            playSound: { sounds.count += 1 },
            isAwaitingStatusBaseline: { store.isAwaitingClaudeRequestBaseline(for: $0) })
        let feeder = feedBanners(from: store, into: banners)
        defer { feeder.cancel() }

        try await waitUntil("the open request sorts first as Blocked") {
            store.agents.first?.agent.paneID == "w1:p2"
                && store.agents.first?.agent.status == .blocked
                && store.agents.allSatisfy { !store.isAwaitingClaudeRequestBaseline(for: $0.id) }
        }
        try await Task.sleep(for: .milliseconds(150))
        #expect(banners.banner == nil)
        #expect(sounds.count == 0)

        await output.set("HEELER_CLAUDE_OPEN 100.11\n")
        try await waitUntil("a newly opened request alerts once") { banners.banner != nil }
        #expect(banners.banner?.target == AgentNotificationTarget(hostID: host.id, paneID: "w1:p1"))
        #expect(sounds.count == 1)
    }

    @Test("Suspending and resuming with the same open Claude request does not alert again")
    func suspendAndResumeDoesNotRepeatAlert() async throws {
        let output = Output()
        let (store, host, _) = await rig(
            [info("w1:p1", .working), info("w1:p2", .working)],
            pids: ["w1:p1": 100, "w1:p2": 200], output: output)
        defer { store.setHosts([]) }
        let sounds = Counter()
        let banners = AgentNotificationBannerStore(
            holdDuration: .milliseconds(20), dismissDelay: .seconds(30),
            presentedAgent: { nil }, triggers: { _ in NotificationTriggerPreferences() },
            playSound: { sounds.count += 1 },
            isAwaitingStatusBaseline: { store.isAwaitingClaudeRequestBaseline(for: $0) })
        let feeder = feedBanners(from: store, into: banners)
        defer { feeder.cancel() }

        try await waitUntil("initial baseline settles") {
            store.agents.count == 2
                && store.agents.allSatisfy { !store.isAwaitingClaudeRequestBaseline(for: $0.id) }
        }
        try await Task.sleep(for: .milliseconds(40))

        await output.set("HEELER_CLAUDE_OPEN 200.9\n")
        try await waitUntil("the first alert shows") { banners.banner != nil }
        #expect(banners.banner?.target == AgentNotificationTarget(hostID: host.id, paneID: "w1:p2"))
        #expect(sounds.count == 1)
        banners.dismiss()

        await store.suspend()
        try await waitUntil("suspended clears live agents") { store.agents.isEmpty }
        try await Task.sleep(for: .milliseconds(50))

        await store.resume()
        try await waitUntil("resumed restores agents and settles baseline") {
            store.agents.count == 2
                && store.agents.first?.agent.paneID == "w1:p2"
                && store.agents.first?.agent.status == .blocked
                && store.agents.allSatisfy { !store.isAwaitingClaudeRequestBaseline(for: $0.id) }
        }
        try await Task.sleep(for: .milliseconds(150))
        #expect(banners.banner == nil)
        #expect(sounds.count == 1)
    }

    @Test("Reconnecting SSH with the same open Claude request does not alert again")
    func reconnectDoesNotRepeatAlert() async throws {
        let output = Output()
        let (store, host, transport) = await rig(
            [info("w1:p1", .working), info("w1:p2", .working)],
            pids: ["w1:p1": 100, "w1:p2": 200], output: output)
        defer { store.setHosts([]) }
        let sounds = Counter()
        let banners = AgentNotificationBannerStore(
            holdDuration: .milliseconds(20), dismissDelay: .seconds(30),
            presentedAgent: { nil }, triggers: { _ in NotificationTriggerPreferences() },
            playSound: { sounds.count += 1 },
            isAwaitingStatusBaseline: { store.isAwaitingClaudeRequestBaseline(for: $0) })
        let feeder = feedBanners(from: store, into: banners)
        defer { feeder.cancel() }

        try await waitUntil("initial baseline settles") {
            store.agents.count == 2
                && store.agents.allSatisfy { !store.isAwaitingClaudeRequestBaseline(for: $0.id) }
        }
        try await Task.sleep(for: .milliseconds(40))

        await output.set("HEELER_CLAUDE_OPEN 200.9\n")
        try await waitUntil("the first alert shows") { banners.banner != nil }
        #expect(banners.banner?.target == AgentNotificationTarget(hostID: host.id, paneID: "w1:p2"))
        #expect(sounds.count == 1)
        banners.dismiss()

        let reconnectGate = ScriptedTransportCallGate()
        await transport.gateNextSubscription(using: reconnectGate)
        await transport.failEventStream(.channelFailed(detail: "ssh disconnect"))
        try await waitUntil("disconnect clears live agents") {
            guard case .reconnecting = store.hostStatuses[host.id] else { return false }
            return store.agents.isEmpty
        }

        await reconnectGate.open()
        try await waitUntil("reconnect restores agents and settles baseline") {
            store.hostStatuses[host.id] == .connected
                && store.agents.count == 2
                && store.agents.first?.agent.paneID == "w1:p2"
                && store.agents.first?.agent.status == .blocked
                && store.agents.allSatisfy { !store.isAwaitingClaudeRequestBaseline(for: $0.id) }
        }
        try await Task.sleep(for: .milliseconds(150))
        #expect(banners.banner == nil)
        #expect(sounds.count == 1)
    }

    private final class Counter {
        var count = 0
    }

    @Test("Chat keeps herdr's own status for the Agent, so the card path is unchanged")
    func chatStillSeesHerdrsStatus() async throws {
        let output = Output()
        let (store, _, _) = await rig(
            [info("w1:p1", .working)], pids: ["w1:p1": 100], output: output)
        defer { store.setHosts([]) }
        await output.set("HEELER_CLAUDE_OPEN 100.9\n")
        try await waitUntil("the Agent reads Blocked") { store.agents.first?.agent.status == .blocked }

        let row = try #require(store.agents.first)
        let chat = try #require(store.chatStore(for: row, program: .claude))
        #expect(chat.agent.status == .working)
    }

    @Test("An Agent herdr already calls Blocked is neither read nor changed")
    func blockedStaysBlockedWithoutARead() async throws {
        let output = Output()
        let (store, _, transport) = await rig(
            [info("w1:p1", .blocked)], pids: ["w1:p1": 100], output: output)
        defer { store.setHosts([]) }
        try await waitUntil("the list shows the Agent") { store.agents.count == 1 }
        try await Task.sleep(for: .milliseconds(150))

        #expect(store.agents.first?.agent.status == .blocked)
        #expect(await transport.memberScripts.isEmpty)
    }

    @Test("A Host without the hook is asked once, and its order is herdr's")
    func noHookMeansOneReadAndNoChange() async throws {
        let output = Output()
        await output.set("HEELER_CLAUDE_OFF\n")
        let (store, _, transport) = await rig(
            [info("w1:p1", .idle), info("w1:p2", .working)],
            pids: ["w1:p1": 100, "w1:p2": 200], output: output)
        defer { store.setHosts([]) }
        try await waitUntil("the list shows both Agents") { store.agents.count == 2 }
        try await waitUntil("the Host was asked") { await transport.memberScripts.count > 0 }
        try await Task.sleep(for: .milliseconds(200))

        #expect(store.agents.map(\.agent.paneID) == ["w1:p2", "w1:p1"])
        #expect(await transport.memberScripts.count == 1)
    }

    @Test("Agents that are not Claude Code are never read")
    func otherAgentsAreLeftAlone() async throws {
        let output = Output()
        await output.set("HEELER_CLAUDE_OPEN 100.9\n")
        let (store, _, transport) = await rig(
            [info("w1:p1", .working, kind: "codex")], pids: ["w1:p1": 100], output: output)
        defer { store.setHosts([]) }
        try await waitUntil("the list shows the Agent") { store.agents.count == 1 }
        try await Task.sleep(for: .milliseconds(150))

        #expect(store.agents.first?.agent.status == .working)
        #expect(await transport.memberScripts.isEmpty)
    }

    @Test("No read happens while the app is in the background")
    func suspendedMeansNoReads() async throws {
        let output = Output()
        let (store, _, transport) = await rig(
            [info("w1:p1", .working)], pids: ["w1:p1": 100], output: output)
        defer { store.setHosts([]) }
        try await waitUntil("the Host is being read") { await transport.memberScripts.count > 0 }

        await store.suspend()
        try await Task.sleep(for: .milliseconds(50))
        let reads = await transport.memberScripts.count
        try await Task.sleep(for: .milliseconds(150))

        #expect(await transport.memberScripts.count == reads)
    }
}
