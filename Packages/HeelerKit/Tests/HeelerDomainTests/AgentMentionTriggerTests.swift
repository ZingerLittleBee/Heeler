import Foundation
import Testing

@testable import HeelerCore
@testable import HeelerDomain

@Suite("agent mention trigger")
struct AgentMentionTriggerTests {
    private let host = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

    private func target(_ pane: String, _ name: String, workspace: String = "herdr") -> SendToTarget {
        SendToTarget(
            id: ConsoleAgent.ID(hostID: host, paneID: pane), address: pane, name: name, workspace: workspace,
            detail: workspace, mentionLabel: name, receivesNatively: false)
    }

    @Test func triggersOnAnAtTokenAtTheEndOfTheDraft() {
        #expect(AgentMentionTrigger.detect(draft: "@")?.query == "")
        #expect(AgentMentionTrigger.detect(draft: "ask @w5")?.query == "w5")
        #expect(AgentMentionTrigger.detect(draft: "line one\n@pF")?.token == "@pF")
    }

    @Test func doesNotTriggerInsideAWordOrAfterTheCursorMoved() {
        #expect(AgentMentionTrigger.detect(draft: "mail me@example.com") == nil)
        #expect(AgentMentionTrigger.detect(draft: "@w5 then") == nil)
        #expect(AgentMentionTrigger.detect(draft: "") == nil)
    }

    @Test func matchesByNameWorkspaceOrPaneIDInTheOrderGiven() {
        let targets = [
            target("w5:p2", "Builder", workspace: "relay"), target("w2:p10", "Reviewer"), target("w2:p9", "Planner"),
        ]
        func matches(_ draft: String) -> [String] {
            AgentMentionTrigger.detect(draft: draft)!.matches(in: targets).map(\.address)
        }
        #expect(matches("@") == ["w5:p2", "w2:p10", "w2:p9"])
        #expect(matches("@build") == ["w5:p2"])
        #expect(matches("@relay") == ["w5:p2"])
        #expect(matches("@w2") == ["w2:p10", "w2:p9"])
        #expect(matches("@zzz").isEmpty)
    }
}
