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
@Suite("An Antigravity CLI request card through the Console", .timeLimit(.minutes(1)))
struct AgyRequestConsoleTests {
    private static nonisolated let fastPolicy = ReconnectPolicy(
        initialDelay: .milliseconds(10), multiplier: 2, maxDelay: .milliseconds(50))

    private actor Output {
        var text = ""
        func set(_ text: String) { self.text = text }
    }

    private static func waitingReply(cascade: String) -> String {
        let object: [String: Any] = [
            "cascade": cascade, "trajectory": "traj", "step": 3, "kind": "permission", "tool": "run_command",
            "action": "command", "target": "npm test", "isCut": false, "mark": "m", "waited": 1.0,
            "argumentsAreCut": false,
        ]
        let json = (try? JSONSerialization.data(withJSONObject: object)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        return "HEELER_AGY_REQUEST \(cascade).3.m\n\(json)\n"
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

    @Test("A read that stopped short keeps the held request card, and a complete empty list takes it away")
    func anUnreadableReadKeepsTheCard() async throws {
        let host = Host.fixture()
        let session = "72f562e4-129f-4e43-87dc-be2f661d5633"
        let info = AgentInfo(
            agentStatus: .working, focused: false, paneID: "w1:p1", revision: 1,
            tabID: "t1", terminalID: "term-1", workspaceID: "w1", agent: "agy",
            agentSession: AgentSessionInfo(
                agent: ChatProgram.agy.sessionNaming.agent, kind: .id, source: ChatProgram.agy.sessionNaming.source,
                value: session),
            cwd: "/home/dev/proj")
        let transport = ScriptedTransport(snapshot: .fixture(agents: [info]))
        await transport.scriptProcesses(
            byPane: ["w1:p1": PaneProcessInfo(paneID: "w1:p1", foregroundProcesses: [PaneProcessInfoProcess(name: "agy", pid: 4242)])])
        let files = VirtualHostFiles()
        let path = "/home/dev/.gemini/antigravity-cli/brain/\(session)/.system_generated/logs/transcript_full.jsonl"
        await files.write(
            AgyTranscriptFixtureHelpers.jsonl([
                AgyTranscriptFixtureHelpers.step(
                    0, "USER_EXPLICIT", "USER_INPUT", content: "<USER_REQUEST>\nRun the tests\n</USER_REQUEST>"),
                AgyTranscriptFixtureHelpers.step(1, "MODEL", "PLANNER_RESPONSE", content: "Running them."),
            ]), at: path)
        await transport.scriptChat(files: files.hostFiles(), agent: Agent(info))
        let output = Output()
        await output.set(Self.waitingReply(cascade: session))
        await transport.scriptMemberScripts { await output.text }
        let store = ConsoleStore(
            snapshotRetryDelay: .milliseconds(10), chatPrefetchRetryDelay: .milliseconds(10),
            makeSession: { _, subscriptions in
                EventsSession(
                    subscriptions: subscriptions, connect: { transport },
                    reconnectPolicy: Self.fastPolicy, keepalive: nil)
            },
            chatTiming: AgentChatStore.Timing(activeInterval: .milliseconds(15), idleInterval: .milliseconds(15)))
        defer { store.setHosts([]) }
        store.setHosts([host])
        await store.resume()
        try await waitUntil("the list shows the Agent") { store.agents.count == 1 }
        let row = try #require(store.agents.first)
        try await waitUntil("the Host offers Chat for the Agent") { store.chatStore(for: row, program: .agy) != nil }
        let chat = try #require(store.chatStore(for: row, program: .agy))
        let viewer = UUID()
        chat.show(viewer)
        defer { chat.hide(viewer) }

        try await waitUntil("the request becomes the Agent's card") {
            await chat.blocked.refresh()
            if case .card(let card) = chat.blocked.content { return card.takesRequest }
            return false
        }

        await output.set("HEELER_AGY_UNREAD\n")
        for _ in 0..<5 {
            await chat.blocked.refresh()
            try await Task.sleep(for: .milliseconds(20))
        }
        guard case .card(let kept) = chat.blocked.content else {
            Issue.record("The card was dropped by a read that stopped short: \(chat.blocked.content)")
            return
        }
        #expect(kept.takesRequest)

        await output.set("")
        try await waitUntil("a complete list with no request takes the card away") {
            await chat.blocked.refresh()
            return chat.blocked.content == .none
        }
    }
}
