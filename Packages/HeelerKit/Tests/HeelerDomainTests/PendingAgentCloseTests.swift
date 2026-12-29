import Foundation
import Testing

import HeelerCore
import HeelerDomain

@Suite("Pending Agent close")
struct PendingAgentCloseTests {
    private static func agent(paneID: String, title: String) -> ConsoleAgent {
        ConsoleAgent(
            hostID: UUID(),
            hostName: "host",
            agent: Agent(
                terminalID: "term-\(paneID)", kind: "claude", title: "pane", status: .idle,
                workspaceID: "w1", tabID: "w1:t1", paneID: paneID,
                cwd: "/repo", revision: 1, name: title, terminalTitle: "tt-" + title),
            workspaceLabel: "Product Docs",
            repositoryCheckout: nil)
    }

    private static func pending(_ agent: ConsoleAgent) -> PendingAgentClose {
        PendingAgentClose(
            agent: agent, title: "Product Docs", hostConnection: nil, conversationIDs: [])
    }

    private static func text(_ rows: [[RenderedToken]]) -> [String] {
        rows.map { $0.map(\.text).joined() }
    }

    @Test func agentsOfOneWorkspaceShowDifferentRows() {
        let layout = AgentRowLayout(rows: [[.init(.workspace)], [.init(.terminalTitle)]])
        let first = Self.pending(Self.agent(paneID: "w1:p1", title: "Write the launch notes"))
        let second = Self.pending(Self.agent(paneID: "w1:p2", title: "Fix the broken links"))

        #expect(Self.text(first.detailRows(layout: layout)) == ["tt-Write the launch notes"])
        #expect(Self.text(second.detailRows(layout: layout)) == ["tt-Fix the broken links"])
    }

    @Test func detailRowsFollowTheConfiguredRowsAfterTheFirst() {
        let layout = AgentRowLayout(rows: [
            [.init(.workspace)], [.init(.terminalTitle), .init(.stateText)], [.init(.workspace)],
        ])
        let pending = Self.pending(Self.agent(paneID: "w1:p1", title: "Notes"))
        let rows = Self.text(pending.detailRows(layout: layout))

        #expect(rows.count == 2)
        #expect(rows[0].hasPrefix("tt-Notes"))
        #expect(rows[1] == "Product Docs")
    }

    @Test func aSingleRowLayoutAddsNothingBelowTheTitle() {
        let layout = AgentRowLayout(rows: [[.init(.workspace)]])
        let pending = Self.pending(Self.agent(paneID: "w1:p1", title: "Notes"))

        #expect(pending.detailRows(layout: layout).isEmpty)
    }

    @Test func detailRowsAreCappedAtTheMaximum() {
        let layout = AgentRowLayout(rows: Array(repeating: [.init(.terminalTitle)], count: 6))
        let pending = Self.pending(Self.agent(paneID: "w1:p1", title: "Notes"))

        #expect(pending.detailRows(layout: layout).count == PendingAgentClose.maximumDetailRows)
    }
}
