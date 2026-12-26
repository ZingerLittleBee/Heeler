import Foundation
import Testing

import HeelerCore
import HeelerDomain
import HeelerTransport
import HeelerCoreTestSupport
import HeelerExtensionCore

@Suite("Stash")
@MainActor
struct StashTests {
    private static func agent(
        _ pane: String, tab: String, status: AgentStatus = .idle, panesInTab: Int = 1, tabs: Int = 3,
        workspace: String = "w1", host: UUID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    ) -> ConsoleAgent {
        ConsoleAgent(
            hostID: host, hostName: "host",
            agent: Agent(
                terminalID: "term-\(pane)", kind: "claude", title: "pane", status: status,
                workspaceID: workspace, tabID: tab, paneID: pane, cwd: "/repo", revision: 1, name: pane,
                terminalTitle: pane),
            workspaceLabel: "Docs", repositoryCheckout: nil, workspaceTabCount: tabs, tabPaneCount: panesInTab)
    }

    private static func saved(_ agents: [ConsoleAgent]) -> [ConsoleAgent.ID: ResumableConversation] {
        Dictionary(
            uniqueKeysWithValues: agents.map {
                ($0.id, ResumableConversation(program: .claude, sessionID: "s-\($0.agent.paneID)"))
            })
    }

    @Test func workingAndBlockedAgentsStay() {
        let agents = [
            Self.agent("p1", tab: "t1"), Self.agent("p2", tab: "t2", status: .working),
            Self.agent("p3", tab: "t3", status: .blocked),
        ]
        let plan = StashPlan.make(agents: agents, conversations: Self.saved(agents))
        #expect(plan.goes.map(\.agent.agent.paneID) == ["p1"])
        #expect(plan.stays.map(\.stay) == [.working, .blocked])
    }

    @Test func anAgentWithUnknownStatusStays() {
        let agents = [Self.agent("p1", tab: "t1", status: .unknown), Self.agent("p2", tab: "t2")]
        let plan = StashPlan.make(agents: agents, conversations: Self.saved(agents))
        #expect(plan.goes.map(\.agent.agent.paneID) == ["p2"])
        #expect(plan.stays.map(\.stay) == [.unknown])
    }

    @Test func aWorkspacesLastTabStays() {
        let agents = [Self.agent("p1", tab: "t1", tabs: 2), Self.agent("p2", tab: "t2", tabs: 2)]
        let plan = StashPlan.make(agents: agents, conversations: Self.saved(agents))
        #expect(plan.goes.map(\.agent.agent.paneID) == ["p2"])
        #expect(plan.stays.map(\.stay) == [.lastTab])
    }

    @Test func aTabThatAShellSharesKeepsItsAgentGoing() {
        let shared = Self.agent("p1", tab: "t1", panesInTab: 2, tabs: 1)
        let plan = StashPlan.make(agents: [shared], conversations: Self.saved([shared]))
        #expect(plan.goes.count == 1)
    }

    @Test func twoAgentsFillingTheOnlyTabStay() {
        let agents = [
            Self.agent("p1", tab: "t1", panesInTab: 2, tabs: 1), Self.agent("p2", tab: "t1", panesInTab: 2, tabs: 1),
        ]
        let plan = StashPlan.make(agents: agents, conversations: Self.saved(agents))
        #expect(plan.goes.isEmpty)
        #expect(plan.stays.map(\.stay) == [.lastTab, .lastTab])
    }

    @Test func workspacesAreCheckedOnTheirOwn() {
        let agents = [
            Self.agent("p1", tab: "t1", tabs: 1, workspace: "w1"), Self.agent("p2", tab: "t2", tabs: 2, workspace: "w2"),
            Self.agent("p3", tab: "t3", tabs: 2, workspace: "w2"),
        ]
        let plan = StashPlan.make(agents: agents, conversations: Self.saved(agents))
        #expect(plan.goes.map(\.agent.agent.paneID) == ["p3"])
        #expect(plan.stays.map(\.agent.agent.paneID) == ["p1", "p2"])
    }

    @Test func anAgentWhoseConversationIsUnknownStays() {
        let agents = [Self.agent("p1", tab: "t1"), Self.agent("p2", tab: "t2")]
        let plan = StashPlan.make(agents: agents, conversations: [agents[0].id: Self.saved(agents)[agents[0].id]!])
        #expect(plan.goes.map(\.agent.agent.paneID) == ["p1"])
        #expect(plan.stays.map(\.stay) == [.unsaved])
    }

    @Test func withoutConversationsTheCountIsTheIdleAgents() {
        let agents = [Self.agent("p1", tab: "t1"), Self.agent("p2", tab: "t2", status: .working)]
        #expect(StashPlan.make(agents: agents).goes.count == 1)
    }

    @Test func theStoreKeepsStashesPerHostAndAcrossRelaunch() {
        let defaults = InMemoryUserDefaults()
        let connection = HostMachine.Connection(.fixture())
        let stash = Stash(
            hostConnection: connection, title: "Docs", directory: "/docs", createdAt: Date(timeIntervalSince1970: 100),
            agents: [
                StashedAgent(ResumableConversation(program: .claude, sessionID: "a"), name: "One"),
                StashedAgent(ResumableConversation(program: .codex, sessionID: "b"), name: "Two"),
            ])
        let store = StashStore(defaults: defaults)
        store.add(stash)
        #expect(StashStore(defaults: defaults).stashes(on: connection) == [stash])

        store.removeAgents([stash.agents[0].id], from: stash.id)
        #expect(store.stash(stash.id)?.agents.map(\.sessionID) == ["b"])
        store.removeAgents([stash.agents[1].id], from: stash.id)
        #expect(store.count == 0)
    }

    @Test func aStashedAgentBuildsTheConversationToResume() throws {
        let conversation = ResumableConversation(
            program: .codex, sessionID: "abc", title: "Old", directory: "/work", accountDirectory: "/acct")
        let agent = StashedAgent(conversation, name: "Release notes")
        let rebuilt = try #require(agent.conversation)
        #expect(rebuilt.program == .codex && rebuilt.sessionID == "abc")
        #expect(rebuilt.title == "Old" && agent.displayTitle == "Old" && rebuilt.directory == "/work" && rebuilt.accountDirectory == "/acct")
    }

    @Test func readTitlesReplaceTheAgentNameInTheSavedStash() {
        let store = StashStore(defaults: InMemoryUserDefaults())
        let agent = StashedAgent(ResumableConversation(program: .claude, sessionID: "a"), name: "claude")
        let stash = Stash(
            hostConnection: HostMachine.Connection(.fixture()), title: "Docs", directory: nil,
            createdAt: Date(timeIntervalSince1970: 1), agents: [agent])
        store.add(stash)
        #expect(store.stash(stash.id)?.agents.first?.displayTitle == "claude")

        store.setTitles([agent.id: "Release notes draft"], in: stash.id)
        #expect(store.stash(stash.id)?.agents.first?.displayTitle == "Release notes draft")
    }

    @Test func containsMatchesStashedAgentsOnTheirHost() {
        let store = StashStore(defaults: InMemoryUserDefaults())
        let hostA = HostMachine.Connection(.fixture(address: "a.local"))
        let hostB = HostMachine.Connection(.fixture(address: "b.local"))
        let agent = StashedAgent(ResumableConversation(program: .claude, sessionID: "a"), name: "claude")
        let stash = Stash(
            hostConnection: hostA, title: "Docs", directory: nil,
            createdAt: Date(timeIntervalSince1970: 1), agents: [agent])
        store.add(stash)
        #expect(store.contains(agent.id, on: hostA))
        #expect(!store.contains(agent.id, on: hostB))
        store.remove(stash.id)
        #expect(!store.contains(agent.id, on: hostA))
    }

    @Test func legacyStashWithoutServerIDDecodesCleanlyAndNewStashKeepsServerID() throws {
        let defaults = InMemoryUserDefaults()
        let connection = HostMachine.Connection(.fixture())
        let serverID = UUID(uuidString: "12345678-1234-4123-8123-1234567890ab")!
        let stash = Stash(
            hostConnection: connection, serverID: serverID, title: "Docs", directory: "/docs",
            createdAt: Date(timeIntervalSince1970: 100),
            agents: [StashedAgent(ResumableConversation(program: .claude, sessionID: "a"), name: "One")])
        let store = StashStore(defaults: defaults)
        store.add(stash)
        #expect(StashStore(defaults: defaults).stash(stash.id)?.serverID == serverID)

        let raw = try #require(defaults.data(forKey: StashStore.defaultsKey))
        var object = try #require(JSONSerialization.jsonObject(with: raw) as? [String: Any])
        var entries = try #require(object["entries"] as? [[String: Any]])
        entries[0].removeValue(forKey: "serverID")
        object["entries"] = entries
        let legacyData = try JSONSerialization.data(withJSONObject: object)
        let legacyDefaults = InMemoryUserDefaults()
        legacyDefaults.set(legacyData, forKey: StashStore.defaultsKey)

        let decoded = try #require(StashStore(defaults: legacyDefaults).stash(stash.id))
        #expect(decoded.serverID == nil)
        #expect(decoded.title == "Docs")
    }

    @Test func accountDirectoryFromTranscriptRootNormalizesSessionsSuffix() {
        #expect(
            ConsoleStore.accountDirectory(fromTranscriptRoot: "/home/dev/.claude-work/", for: .claude)
                == "/home/dev/.claude-work")
        #expect(
            ConsoleStore.accountDirectory(fromTranscriptRoot: "/home/dev/.pi-work/sessions", for: .pi)
                == "/home/dev/.pi-work")
        #expect(
            ConsoleStore.accountDirectory(fromTranscriptRoot: "/home/dev/.omp-work/sessions/", for: .omp)
                == "/home/dev/.omp-work")
        #expect(
            ConsoleStore.accountDirectory(fromTranscriptRoot: "/home/dev/.opencode", for: .opencode) == nil)
    }

    @Test func isDefaultAccountDirectoryMatchesExactHomeAndKeepsCustomNestedAccount() {
        #expect(ConsoleStore.isDefaultAccountDirectory("/home/dev/.claude", for: .claude, hostHome: "/home/dev"))
        #expect(ConsoleStore.isDefaultAccountDirectory("~/.claude", for: .claude, hostHome: "/home/dev"))
        #expect(!ConsoleStore.isDefaultAccountDirectory("/home/dev/work/.claude", for: .claude, hostHome: "/home/dev"))
        #expect(ConsoleStore.isDefaultAccountDirectory("/home/dev/.pi/agent", for: .pi, hostHome: "/home/dev/"))
        #expect(!ConsoleStore.isDefaultAccountDirectory("/home/dev/work/.pi/agent", for: .pi, hostHome: "/home/dev"))
    }
}
