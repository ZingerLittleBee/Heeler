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
@Suite("An open Pi request puts its Agent first in the list", .timeLimit(.minutes(1)))
struct PiRequestBlockedOrderTests {
    private static nonisolated let fastPolicy = ReconnectPolicy(
        initialDelay: .milliseconds(10), multiplier: 2, maxDelay: .milliseconds(50))

    private actor Output {
        var text = ""
        func set(_ text: String) { self.text = text }
    }

    private func info(_ pane: String, _ status: AgentStatus, kind: String = "pi") -> AgentInfo {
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
                    ($0.key, PaneProcessInfo(paneID: $0.key, foregroundProcesses: [PaneProcessInfoProcess(name: "node", pid: $0.value)]))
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

    @Test("The Pi Agent that asked sorts first and reads Blocked, then drops back when the marker goes")
    func openRequestSortsFirstThenClears() async throws {
        let output = Output()
        let (store, _, _) = await rig(
            [info("w1:p1", .idle), info("w1:p2", .working), info("w1:p3", .working)],
            pids: ["w1:p1": 100, "w1:p2": 200, "w1:p3": 300], output: output)
        defer { store.setHosts([]) }
        try await waitUntil("the list shows every Agent") { store.agents.count == 3 }
        #expect(store.agents.map(\.agent.paneID) == ["w1:p2", "w1:p3", "w1:p1"])

        await output.set("HEELER_PI_OPEN call-1 300\n")
        try await waitUntil("the Agent with the open request sorts first as Blocked") {
            store.agents.first?.agent.paneID == "w1:p3" && store.agents.first?.agent.status == .blocked
        }
        #expect(store.agents.map(\.agent.status) == [.blocked, .working, .idle])

        await output.set("")
        try await waitUntil("the Agent goes back to what herdr reports") {
            store.agents.map(\.agent.paneID) == ["w1:p2", "w1:p3", "w1:p1"]
        }
        #expect(store.agents.map(\.agent.status) == [.working, .working, .idle])
    }

    @Test("A marker whose process is not the pane's does not mark the pane")
    func anotherProcessIsNotThePane() async throws {
        let output = Output()
        await output.set("HEELER_PI_OPEN call-1 999\n")
        let (store, _, transport) = await rig(
            [info("w1:p1", .working)], pids: ["w1:p1": 100], output: output)
        defer { store.setHosts([]) }
        try await waitUntil("the Host was asked") { await transport.memberScripts.count > 0 }
        try await Task.sleep(for: .milliseconds(150))

        #expect(store.agents.first?.agent.status == .working)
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

    @Test("Claude Code and Pi on one Host are read by their own scripts and marked on their own")
    func twoAgentsAreReadApart() async throws {
        let output = Output()
        let (store, _, transport) = await rig(
            [info("w1:p1", .working, kind: "claude"), info("w1:p2", .working, kind: "pi")],
            pids: ["w1:p1": 100, "w1:p2": 200], output: output)
        defer { store.setHosts([]) }
        try await waitUntil("the list shows both Agents") { store.agents.count == 2 }
        try await waitUntil("both Agents are read") {
            let scripts = await transport.memberScripts.map { String(decoding: $0, as: UTF8.self) }
            return scripts.contains { $0.contains("HEELER_CLAUDE_ANSWERS_DIR") }
                && scripts.contains { $0.contains("HEELER_PI_ANSWERS_DIR") }
        }

        await output.set("HEELER_PI_OPEN call-1 200\n")
        try await waitUntil("only the Pi Agent reads Blocked") {
            store.agents.first { $0.agent.paneID == "w1:p2" }?.agent.status == .blocked
        }
        #expect(store.agents.first { $0.agent.paneID == "w1:p1" }?.agent.status == .working)

        await output.set("HEELER_CLAUDE_OPEN 100.9\n")
        try await waitUntil("only the Claude Code Agent reads Blocked") {
            store.agents.first { $0.agent.paneID == "w1:p1" }?.agent.status == .blocked
                && store.agents.first { $0.agent.paneID == "w1:p2" }?.agent.status == .working
        }
    }

    @Test("Pi and Oh My Pi Agents share the markers' folder and are marked on their own")
    func piAndOmpAreMarkedApart() async throws {
        let output = Output()
        let (store, _, transport) = await rig(
            [info("w1:p1", .working, kind: "pi"), info("w1:p2", .working, kind: "omp")],
            pids: ["w1:p1": 100, "w1:p2": 200], output: output)
        defer { store.setHosts([]) }
        try await waitUntil("the list shows both Agents") { store.agents.count == 2 }
        try await waitUntil("each program is read by its own watch") {
            await transport.memberScripts.filter { String(decoding: $0, as: UTF8.self).contains("HEELER_PI_ANSWERS_DIR") }.count >= 2
        }

        await output.set("HEELER_PI_OPEN call-1 200\n")
        try await waitUntil("only the Oh My Pi Agent reads Blocked") {
            store.agents.first { $0.agent.paneID == "w1:p2" }?.agent.status == .blocked
        }
        #expect(store.agents.first { $0.agent.paneID == "w1:p1" }?.agent.status == .working)

        await output.set("HEELER_PI_OPEN call-1 100\n")
        try await waitUntil("only the Pi Agent reads Blocked") {
            store.agents.first { $0.agent.paneID == "w1:p1" }?.agent.status == .blocked
                && store.agents.first { $0.agent.paneID == "w1:p2" }?.agent.status == .working
        }
    }

    @Test("A Host without the extension's folder is asked once, and its order is herdr's")
    func noExtensionMeansOneReadAndNoChange() async throws {
        let output = Output()
        await output.set("HEELER_PI_OFF\n")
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

    @Test("Agents that are neither Claude Code nor Pi are never read")
    func otherAgentsAreLeftAlone() async throws {
        let output = Output()
        await output.set("HEELER_PI_OPEN call-1 100\n")
        let (store, _, transport) = await rig(
            [info("w1:p1", .working, kind: "codex")], pids: ["w1:p1": 100], output: output)
        defer { store.setHosts([]) }
        try await waitUntil("the list shows the Agent") { store.agents.count == 1 }
        try await Task.sleep(for: .milliseconds(150))

        #expect(store.agents.first?.agent.status == .working)
        #expect(await transport.memberScripts.isEmpty)
    }
}
