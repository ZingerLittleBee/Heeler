import Foundation
import Testing

import HeelerCore
import HeelerChatCore
import HeelerDomain
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport
import HeelerDomainTestSupport
import HeelerExtensionCore

@MainActor
@Suite("Saved Chat entry points keep the lead")
struct ConsoleChatCacheLeadTests {
    private static let session = "12345678-1234-4234-8234-123456789abc"

    private func agent(
        host: Host, workspaceID: String = "w2", session: String? = session, snapshotOrder: Int? = nil
    ) -> ConsoleAgent {
        ConsoleAgent(
            hostID: host.id, hostName: host.displayName,
            agent: Agent(
                terminalID: "t_\(workspaceID)", kind: "codex", title: "Cached task", status: .working,
                workspaceID: workspaceID, tabID: "tab1", paneID: "\(workspaceID):p1", cwd: "/project", revision: 1,
                agentSession: session.map { AgentSessionInfo(agent: "codex", kind: .id, source: "herdr:codex", value: $0) }),
            workspaceLabel: workspaceID, repositoryCheckout: nil, snapshotOrder: snapshotOrder)
    }

    private func listing(lead: String?) -> [ConsoleWorkspace] {
        [ConsoleWorkspace(id: "w1", label: "lead", order: 0), ConsoleWorkspace(id: "w2", label: "helper", order: 1, leadID: lead)]
    }

    private func open(_ host: Host, cache: VolatileChatTranscriptCache) async -> ConsoleChatCache {
        let directory = ConsoleChatCache(cache: cache)
        directory.setHosts([host])
        await directory.settled()
        return directory
    }

    @Test func aSavedFileWithoutALeadDecodesAndOneWithItRoundTrips() throws {
        let host = Host(address: "lead.example", username: "dev")
        var row = ChatCachedAgent(agent(host: host))
        #expect(row.leadID == nil)
        row.leadID = "w1"
        row.workspaceOrder = 1

        let encoded = try JSONEncoder().encode(row)
        #expect(try JSONDecoder().decode(ChatCachedAgent.self, from: encoded) == row)
        #expect(try JSONDecoder().decode(ChatCachedAgent.self, from: encoded).leadID == "w1")

        var object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object.removeValue(forKey: "leadID")
        object.removeValue(forKey: "workspaceOrder")
        let legacy = try JSONDecoder().decode(
            ChatCachedAgent.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(legacy.leadID == nil)
        #expect(legacy.workspaceOrder == nil)
        #expect(legacy.paneID == row.paneID)
        #expect(legacy.agentSession == row.agentSession)

        let restored = row.consoleAgent(for: host)
        #expect(restored.savedLeadID == "w1")
        #expect(restored.savedWorkspaceOrder == 1)
        #expect(legacy.consoleAgent(for: host).savedLeadID == nil)
    }

    @Test func aWholeSavedDirectoryFromBeforeTheLeadStillDecodes() throws {
        let host = Host(address: "lead.example", username: "dev")
        let directory = ChatAgentDirectory(
            .init(agents: [ChatCachedAgent(agent(host: host))], workspaces: []), for: host, hostKeys: [])
        var object = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(directory)) as? [String: Any])
        var agents = try #require(object["agents"] as? [[String: Any]])
        for index in agents.indices { agents[index].removeValue(forKey: "leadID") }
        object["agents"] = agents
        let decoded = try JSONDecoder().decode(
            ChatAgentDirectory.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(decoded.agents.count == 1)
        #expect(decoded.agents.first?.leadID == nil)
    }

    @Test func observingSavesTheLeadTheHostListsAndItSurvivesARelaunch() async throws {
        let host = Host(address: "lead.example", username: "dev")
        let cache = VolatileChatTranscriptCache()
        let directory = await open(host, cache: cache)

        directory.observe([agent(host: host)], workspaces: listing(lead: "w1"), on: host)
        await directory.settled()
        #expect(await cache.loadAgentDirectory(for: host).agents.first?.leadID == "w1")

        let reopened = await open(host, cache: cache)
        #expect(reopened.agents(on: host).first?.savedLeadID == "w1")
        #expect(reopened.agents(on: host).first?.savedWorkspaceOrder == 1)
    }

    @Test func aLeadTheHostNoLongerListsIsNotKept() async throws {
        let host = Host(address: "lead.example", username: "dev")
        let cache = VolatileChatTranscriptCache()
        let directory = await open(host, cache: cache)
        directory.observe([agent(host: host)], workspaces: listing(lead: "w1"), on: host)
        directory.observe([agent(host: host)], workspaces: listing(lead: nil), on: host)
        await directory.settled()
        #expect(directory.agents(on: host).first?.savedLeadID == nil)
        #expect(await cache.loadAgentDirectory(for: host).agents.first?.leadID == nil)
    }

    @Test func aSnapshotWithNoWorkspaceListKeepsTheSavedLead() async throws {
        let host = Host(address: "lead.example", username: "dev")
        let cache = VolatileChatTranscriptCache()
        let directory = await open(host, cache: cache)
        directory.observe([agent(host: host)], workspaces: listing(lead: "w1"), on: host)
        directory.observe([agent(host: host)], workspaces: [], on: host)
        await directory.settled()
        #expect(directory.agents(on: host).first?.savedLeadID == "w1")
        #expect(directory.agents(on: host).first?.savedWorkspaceOrder == 1)
    }

    @Test func aSessionConfirmationKeepsTheSavedLead() async throws {
        let host = Host(address: "lead.example", username: "dev")
        let cache = VolatileChatTranscriptCache()
        let directory = await open(host, cache: cache)
        let live = agent(host: host, session: nil)
        directory.observe([live], workspaces: listing(lead: "w1"), on: host)
        let fresh = agent(host: host).agent
        directory.confirm(fresh, for: live, on: host)
        await directory.settled()
        #expect(await cache.loadAgentDirectory(for: host).agents.first?.leadID == "w1")
        #expect(directory.agents(on: host).first?.savedLeadID == "w1")
        #expect(directory.agents(on: host).first?.savedWorkspaceOrder == 1)
    }

    @Test func aColdOfflineStoreListsSavedHelpersRightAfterTheirLead() async throws {
        let host = Host(address: "offline.invalid", username: "reader")
        let cache = VolatileChatTranscriptCache()
        var rows = [
            ChatCachedAgent(agent(host: host, workspaceID: "other", snapshotOrder: 0)),
            ChatCachedAgent(agent(host: host, workspaceID: "helper", snapshotOrder: 1)),
            ChatCachedAgent(agent(host: host, workspaceID: "lead", snapshotOrder: 2)),
        ]
        rows[1].leadID = "lead"
        await cache.saveAgentDirectory(rows, for: host)
        let console = ConsoleStore(chatCache: cache)
        defer { console.setHosts([]) }
        console.setHosts([host])
        await console.cachedChats.settled()

        #expect(console.chatDisplayAgents.map(\.agent.workspaceID) == ["other", "helper", "lead"])
        let presentation = ConsoleListPresentationStore(defaults: InMemoryUserDefaults())
        let sections = presentation.workspaceSections(hosts: [host], console: console)
        #expect(ConsoleWorkspaceCard.cards(sections).map(\.primary.id.workspaceID) == ["other", "lead", "helper"])
    }
}
