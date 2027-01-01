import Foundation
import HeelerCore
import HeelerExtensionCore
import Testing

@testable import HeelerDomain

@Suite struct HerdrStatusTimeTests {
    private func agent(
        _ status: AgentStatus, token: String?, sequence: Int?
    ) -> Agent {
        Agent(
            terminalID: "t1", kind: "claude", title: "", status: status, workspaceID: "w1",
            tabID: "w1:t1", paneID: "w1:p1", cwd: "/", revision: 1,
            tokens: token.map { [Agent.statusTimeToken: $0] } ?? [:], stateChangeSeq: sequence)
    }

    @Test func theTokenCountsWhileItsSequenceIsCurrent() {
        #expect(
            agent(.done, token: "7:1500", sequence: 7).statusChangedAt
                == Date(timeIntervalSince1970: 1.5))
    }

    @Test(arguments: [("6:1500", 7), ("7", 7), ("7:soon", 7), ("7:1500:1", 7), ("7:1500", nil)])
    func aStaleOrUnreadableTokenIsIgnored(token: String, sequence: Int?) {
        #expect(agent(.done, token: token, sequence: sequence).statusChangedAt == nil)
    }

    @Test func aStatusDeltaDropsTheTimeUnlessTheAgentWasOnlyRead() {
        var row = ConsoleAgent(
            hostID: UUID(), hostName: "studio", agent: agent(.done, token: nil, sequence: 7),
            workspaceLabel: nil, repositoryCheckout: nil)
        let at = Date(timeIntervalSince1970: 100)
        row.statusChangedAt = at
        row.applyStatusDelta(.done)
        #expect(row.statusChangedAt == at)
        row.applyStatusDelta(.idle)
        #expect(row.statusChangedAt == at)
        row.applyStatusDelta(.working)
        #expect(row.statusChangedAt == nil)
        #expect(row.agent.status == .working)
    }
}
