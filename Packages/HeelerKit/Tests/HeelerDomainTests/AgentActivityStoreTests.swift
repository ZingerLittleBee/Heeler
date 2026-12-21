import Foundation
import Testing

import HeelerExtensionCore
import HeelerCore
import HeelerChatCore
import HeelerDomain
import HeelerCoreTestSupport

@MainActor
@Suite("Agent last activity")
struct AgentActivityStoreTests {
    private func makeAgent(
        host: Host, paneID: String, workspaceID: String = "w", status: AgentStatus = .idle
    ) -> ConsoleAgent {
        let agent = Agent(
            terminalID: "term_\(paneID)", kind: "codex", title: "Task \(paneID)", status: status,
            workspaceID: workspaceID, tabID: "\(workspaceID):t1", paneID: paneID, cwd: "/work", revision: 1)
        return ConsoleAgent(
            hostID: host.id, hostName: host.displayName, agent: agent, workspaceLabel: workspaceID, repositoryCheckout: nil)
    }

    private final class Clock {
        var date = Date(timeIntervalSince1970: 1_000)
        func advance(_ seconds: TimeInterval) { date = date.addingTimeInterval(seconds) }
    }

    @Test func aRepeatedStatusAndAFirstSightingAreNotActivity() {
        let host = Host.fixture(name: "studio")
        let clock = Clock()
        let store = AgentActivityStore(now: { clock.date })
        let working = makeAgent(host: host, paneID: "p1", status: .working)
        store.observeStatuses(of: [working])
        #expect(store.stamp(for: working.id) == nil)
        clock.advance(60)
        store.observeStatuses(of: [working])
        store.observeStatuses(of: [makeAgent(host: host, paneID: "p1", status: .unknown)])
        store.observeStatuses(of: [working])
        #expect(store.stamp(for: working.id) == nil)
    }

    @Test func aRealStatusChangeIsStampedWhenSeen() {
        let host = Host.fixture(name: "studio")
        let clock = Clock()
        let store = AgentActivityStore(now: { clock.date })
        let id = makeAgent(host: host, paneID: "p1").id
        store.observeStatuses(of: [makeAgent(host: host, paneID: "p1", status: .working)])
        clock.advance(30)
        store.observeStatuses(of: [makeAgent(host: host, paneID: "p1", status: .done)])
        #expect(store.stamp(for: id) == clock.date)
        let stamped = clock.date
        clock.advance(30)
        store.observeStatuses(of: [makeAgent(host: host, paneID: "p1", status: .done)])
        #expect(store.stamp(for: id) == stamped)
    }

    @Test func aDoneAgentTurningIdleOnceSeenIsNotActivity() {
        let host = Host.fixture(name: "studio")
        let clock = Clock()
        let store = AgentActivityStore(now: { clock.date })
        let id = makeAgent(host: host, paneID: "p1").id
        store.observeStatuses(of: [makeAgent(host: host, paneID: "p1", status: .working)])
        store.observeStatuses(of: [makeAgent(host: host, paneID: "p1", status: .done)])
        let finished = clock.date
        clock.advance(90)
        store.observeStatuses(of: [makeAgent(host: host, paneID: "p1", status: .idle)])
        #expect(store.stamp(for: id) == finished)
        clock.advance(10)
        store.observeStatuses(of: [makeAgent(host: host, paneID: "p1", status: .working)])
        #expect(store.stamp(for: id) == clock.date)
    }

    @Test func onlyOutputSeenWhileFollowingCounts() {
        let first = ChatEntryID(rawValue: "a")
        let second = ChatEntryID(rawValue: "b")
        #expect(AgentChatStore.isNewOutput(previous: first, latest: second, sinceLastRead: 2))
        #expect(!AgentChatStore.isNewOutput(previous: first, latest: first, sinceLastRead: 2))
        #expect(!AgentChatStore.isNewOutput(previous: nil, latest: second, sinceLastRead: 2))
        #expect(!AgentChatStore.isNewOutput(previous: first, latest: nil, sinceLastRead: 2))
        #expect(!AgentChatStore.isNewOutput(previous: first, latest: second, sinceLastRead: nil))
        #expect(!AgentChatStore.isNewOutput(previous: first, latest: second, sinceLastRead: 600))
    }

    @Test func inputAndTranscriptOutputAreStamped() {
        let host = Host.fixture(name: "studio")
        let clock = Clock()
        let store = AgentActivityStore(now: { clock.date })
        let id = makeAgent(host: host, paneID: "p1").id
        store.noteInput(to: id)
        #expect(store.stamp(for: id) == clock.date)
        clock.advance(10)
        store.noteTranscriptOutput(of: id)
        #expect(store.stamp(for: id) == clock.date)
    }

    @Test func stampsStatusesAndTheChoiceSurviveARelaunch() {
        let host = Host.fixture(name: "studio")
        let defaults = InMemoryUserDefaults()
        let clock = Clock()
        let first = AgentActivityStore(defaults: defaults, now: { clock.date })
        let id = makeAgent(host: host, paneID: "p1").id
        first.observeStatuses(of: [makeAgent(host: host, paneID: "p1", status: .working)])
        clock.advance(5)
        first.noteInput(to: id)
        first.select(.lastActivity)
        let stamped = clock.date

        clock.advance(500)
        let relaunched = AgentActivityStore(defaults: defaults, now: { clock.date })
        #expect(relaunched.sort == .lastActivity)
        #expect(relaunched.stamp(for: id) == stamped)
        relaunched.observeStatuses(of: [makeAgent(host: host, paneID: "p1", status: .working)])
        #expect(relaunched.stamp(for: id) == stamped)
    }

    @Test func selectingASortReportsAChangeOnlyWhenItChanges() {
        let store = AgentActivityStore()
        var changes = 0
        store.onChange = { changes += 1 }
        store.select(.serverOrder)
        store.select(.lastActivity)
        store.select(.lastActivity)
        #expect(changes == 1)
    }

    @Test func lastActivityRanksNewestFirstAfterPinsAndLeavesUnstampedInPlace() {
        let host = Host.fixture(name: "studio")
        let agents = [
            makeAgent(host: host, paneID: "a", status: .blocked),
            makeAgent(host: host, paneID: "b", status: .idle),
            makeAgent(host: host, paneID: "c", status: .working),
            makeAgent(host: host, paneID: "d", status: .done),
        ]
        let stamps: [String: Date] = [
            "b": Date(timeIntervalSince1970: 300), "c": Date(timeIntervalSince1970: 200),
            "d": Date(timeIntervalSince1970: 200),
        ]
        let byActivity = agents.consoleSorted(
            pinRank: { $0.agent.paneID == "c" ? 0 : nil },
            lastActivity: { stamps[$0.agent.paneID] })
        #expect(byActivity.map(\.agent.paneID) == ["c", "b", "d", "a"])
        let byStatus = agents.consoleSorted()
        #expect(byStatus.map(\.agent.paneID) == ["a", "d", "c", "b"])
    }
}
