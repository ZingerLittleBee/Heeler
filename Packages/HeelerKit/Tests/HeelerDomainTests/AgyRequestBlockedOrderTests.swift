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
@Suite("An open Antigravity CLI request puts its Agent first in the list", .timeLimit(.minutes(1)))
struct AgyRequestBlockedOrderTests {
    private static nonisolated let fastPolicy = ReconnectPolicy(
        initialDelay: .milliseconds(10), multiplier: 2, maxDelay: .milliseconds(50))

    private actor Output {
        var text = ""
        func set(_ text: String) { self.text = text }
    }

    private func info(_ pane: String, _ status: AgentStatus, kind: String = "agy") -> AgentInfo {
        AgentInfo(
            agentStatus: status, focused: false, paneID: pane, revision: 1,
            tabID: "t1", terminalID: "term-\(pane)", workspaceID: "w1", agent: kind,
            agentSession: nil, cwd: "/home/dev/proj")
    }

    private func rig(
        _ infos: [AgentInfo], pids: [String: Int], output: Output
    ) async -> (store: ConsoleStore, transport: ScriptedTransport) {
        let host = Host.fixture()
        let transport = ScriptedTransport(snapshot: .fixture(agents: infos))
        await transport.scriptProcesses(
            byPane: Dictionary(
                uniqueKeysWithValues: pids.map {
                    ($0.key, PaneProcessInfo(paneID: $0.key, foregroundProcesses: [PaneProcessInfoProcess(name: "agy", pid: $0.value)]))
                }))
        await transport.scriptMemberScripts { await output.text }
        var timing = AgentRequestWatch.Timing()
        timing.quiet = .milliseconds(15)
        timing.open = .milliseconds(15)
        let store = ConsoleStore(
            snapshotRetryDelay: .milliseconds(10), pins: PinnedAgentsStore(defaults: InMemoryUserDefaults()),
            makeSession: { _, subscriptions in
                EventsSession(
                    subscriptions: subscriptions, connect: { transport },
                    reconnectPolicy: Self.fastPolicy, keepalive: nil)
            },
            requestTiming: timing)
        store.setHosts([host])
        await store.resume()
        return (store, transport)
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

    @Test("The Agent whose server has a waiting step sorts first and reads Blocked, then drops back")
    func openRequestSortsFirstThenClears() async throws {
        let output = Output()
        let (store, _) = await rig(
            [info("w1:p1", .idle), info("w1:p2", .working), info("w1:p3", .working)],
            pids: ["w1:p1": 100, "w1:p2": 200, "w1:p3": 300], output: output)
        defer { store.setHosts([]) }
        try await waitUntil("the list shows every Agent") { store.agents.count == 3 }
        #expect(store.agents.map(\.agent.paneID) == ["w1:p2", "w1:p3", "w1:p1"])

        await output.set("HEELER_AGY_OPEN 300\n")
        try await waitUntil("the Agent with the waiting step sorts first as Blocked") {
            store.agents.first?.agent.paneID == "w1:p3" && store.agents.first?.agent.status == .blocked
        }
        #expect(store.agents.map(\.agent.status) == [.blocked, .working, .idle])

        await output.set("")
        try await waitUntil("the Agent goes back to what herdr reports") {
            store.agents.map(\.agent.paneID) == ["w1:p2", "w1:p3", "w1:p1"]
        }
        #expect(store.agents.map(\.agent.status) == [.working, .working, .idle])
    }

    @Test("A read that stopped short marks no Agent Blocked")
    func anUnreadableListMarksNothing() async throws {
        let output = Output()
        await output.set("HEELER_AGY_OPEN 100\nHEELER_AGY_UNREAD\n")
        let (store, transport) = await rig([info("w1:p1", .working)], pids: ["w1:p1": 100], output: output)
        defer { store.setHosts([]) }
        try await waitUntil("the Host was read") { await transport.memberScripts.count > 1 }

        #expect(store.agents.first?.agent.status == .working)
    }

    @Test("A Host whose agy writes no server file is read and left as herdr reports it")
    func noServerFileMeansNoChange() async throws {
        let output = Output()
        let (store, transport) = await rig(
            [info("w1:p1", .idle), info("w1:p2", .working)], pids: ["w1:p1": 100, "w1:p2": 200], output: output)
        defer { store.setHosts([]) }
        try await waitUntil("the Host was read") { await transport.memberScripts.count > 0 }
        try await Task.sleep(for: .milliseconds(100))

        #expect(store.agents.map(\.agent.paneID) == ["w1:p2", "w1:p1"])
        #expect(store.agents.map(\.agent.status) == [.working, .idle])
    }

    @Test("A Host with no daemon folder is asked once and then left alone for a while")
    func anAbsentFolderBacksOff() async throws {
        let output = Output()
        await output.set("HEELER_AGY_ABSENT\n")
        let (store, transport) = await rig(
            [info("w1:p1", .idle), info("w1:p2", .working)], pids: ["w1:p1": 100, "w1:p2": 200], output: output)
        defer { store.setHosts([]) }
        try await waitUntil("the Host was asked") { await transport.memberScripts.count > 0 }
        try await Task.sleep(for: .milliseconds(200))

        #expect(store.agents.map(\.agent.paneID) == ["w1:p2", "w1:p1"])
        #expect(await transport.memberScripts.count == 1)
    }

    @Test("An Agent herdr already calls Blocked is neither read nor changed")
    func blockedStaysBlockedWithoutARead() async throws {
        let output = Output()
        let (store, transport) = await rig([info("w1:p1", .blocked)], pids: ["w1:p1": 100], output: output)
        defer { store.setHosts([]) }
        try await waitUntil("the list shows the Agent") { store.agents.count == 1 }
        try await Task.sleep(for: .milliseconds(150))

        #expect(store.agents.first?.agent.status == .blocked)
        #expect(await transport.memberScripts.isEmpty)
    }
}
