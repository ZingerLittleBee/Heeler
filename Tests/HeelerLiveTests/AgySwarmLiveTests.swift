import Foundation
import Testing

@testable import Heeler

/// Operator-authorized end-to-end verification against a disposable live
/// Antigravity CLI Swarm pane on the local Herdr TUI server. Skipped unless
/// `HEELER_SWARM_LIVE_PANE` is set in the Simulator's launchd environment.
@MainActor
@Suite("Antigravity CLI Swarm live verification", .serialized)
struct AgySwarmLiveTests {
    @Test func readsTheLiveSwarmOfAPane() async throws {
        guard let paneID = ProcessInfo.processInfo.environment["HEELER_SWARM_LIVE_PANE"],
            !paneID.isEmpty
        else { return }

        let console = await connectedConsole()
        defer { Task { await console.suspend() } }
        let liveAgent = try await agent(in: paneID, of: console)

        let ansiScreen = try await console.readAgentScreen(paneID, on: liveAgent.hostID)
        let screenState = InputBoxStateDetector.detect(ansiScreen, program: .agy)
        let isEmptyBox: Bool
        if case .empty = screenState { isEmptyBox = true } else { isEmptyBox = false }
        #expect(isEmptyBox, "Swarm strip below input box must not block ChatUI pre-send gate: got \(screenState)")
        #expect(!AgyScreen(ansiScreen).showsRunningTasks, "Swarm strip must not be miscounted as a /tasks background command")

        let chat = try #require(console.chatStore(for: liveAgent, program: .agy))
        chat.show()
        defer { chat.hide() }
        try await waitForSwarm(in: chat)

        let round = try #require(chat.swarm.current)
        #expect(!round.tasks.isEmpty)
        #expect(Set(round.sections.flatMap(\.taskIDs)) == Set(round.tasks.map(\.id)))
        #expect(!chat.swarm.members.contains { $0.name == "coordinator" })
        #expect(chat.swarm.reading == .current)
    }

    @Test func opensAMembersConversation() async throws {
        guard let paneID = ProcessInfo.processInfo.environment["HEELER_SWARM_SCROLL_LIVE_PANE"],
            !paneID.isEmpty
        else { return }

        let workerName = ProcessInfo.processInfo.environment["HEELER_SWARM_SCROLL_LIVE_WORKER"] ?? "frontend-builder"
        let expectedBriefSeq = ProcessInfo.processInfo.environment["HEELER_SWARM_SCROLL_EXPECTED_BRIEF_SEQ"].flatMap(Int.init)

        let console = await connectedConsole()
        defer { Task { await console.suspend() } }
        let liveAgent = try await agent(in: paneID, of: console)
        let chat = try #require(console.chatStore(for: liveAgent, program: .agy))
        chat.show()
        defer { chat.hide() }
        try await waitForSwarm(in: chat)

        if let expectedBriefSeq {
            let brief = chat.swarm.posts.first { $0.kind == .brief && $0.recipients.contains(workerName) }
            #expect(brief?.seq == expectedBriefSeq)
        }

        let member = try #require(chat.swarm.member(workerName))
        var transcript = try await chat.loadSwarmConversation(
            conversationID: member.conversationID, isWorking: false, loadsEarlier: false
        ).get()
        #expect(!transcript.entries.isEmpty)
        if transcript.needsOlderHistory {
            let newest = transcript.entries.count
            transcript = try await chat.loadSwarmConversation(
                conversationID: member.conversationID, isWorking: false, loadsEarlier: true
            ).get()
            #expect(transcript.entries.count > newest)
        }
    }

    private func connectedConsole() async -> ConsoleStore {
        let hostStore = HostStore()
        let console = ConsoleStore(chatCache: VolatileChatTranscriptCache())
        console.setHosts(hostStore.hosts, hostsOutOfSight: hostStore.hostsOutOfSight)
        await console.resume()
        return console
    }

    private func agent(in paneID: String, of console: ConsoleStore) async throws -> ConsoleAgent {
        try await poll("ConsoleStore pane \(paneID)", timeout: .seconds(15)) {
            console.agents.first(where: { $0.agent.paneID == paneID })
        }
    }

    private func waitForSwarm(in chat: AgentChatStore) async throws {
        _ = try await poll("live swarm", timeout: .seconds(15)) { () -> Bool? in
            chat.swarm.isPresent && chat.swarm.isLive ? true : nil
        }
    }

    private func poll<Value>(_ what: String, timeout: Duration, _ check: () -> Value?) async throws -> Value {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline {
            if let value = check() { return value }
            try await Task.sleep(for: .milliseconds(150))
        }
        return try #require(check(), "Timed out waiting for \(what)")
    }
}
