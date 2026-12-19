import Foundation
import Testing

@testable import HeelerCore
@testable import HeelerDomain

@Suite("agent mention trigger")
struct AgentMentionTriggerTests {
    private let host = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

    private func target(_ pane: String, _ name: String) -> SendToTarget {
        SendToTarget(
            id: ConsoleAgent.ID(hostID: host, paneID: pane), paneID: pane, name: name, receivesNatively: false)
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

    @Test func matchesByPaneIDOrNameAndOrdersByPaneID() {
        let targets = [target("w5:p2", "Builder"), target("w2:p10", "Reviewer"), target("w2:p9", "Planner")]
        let all = AgentMentionTrigger.detect(draft: "@")!.matches(in: targets)
        #expect(all.map(\.paneID) == ["w2:p9", "w2:p10", "w5:p2"])
        #expect(AgentMentionTrigger.detect(draft: "@build")!.matches(in: targets).map(\.paneID) == ["w5:p2"])
        #expect(AgentMentionTrigger.detect(draft: "@w2")!.matches(in: targets).map(\.paneID) == ["w2:p9", "w2:p10"])
        #expect(AgentMentionTrigger.detect(draft: "@zzz")!.matches(in: targets).isEmpty)
    }
}
