import Testing

import HeelerCore
import HeelerTransport
import HeelerDomain
import HeelerExtensionCore

@Suite("Rex lead marker")
struct RexLeadMarkerTests {
    private func terminal(_ block: String, label: String? = nil) -> RexInventory.Terminal {
        .init(blockID: block, label: label, owner: nil, details: RexTerminalDetails(program: "zsh"))
    }

    private func session(
        _ id: String, windowLabel: String? = nil, labels: [String?] = [nil], detached: [String?] = []
    ) -> RexInventory.Session {
        RexInventory.Session(
            id: id, label: id, activeWindowID: "\(id)/w",
            windows: [
                RexInventory.Window(
                    id: "\(id)/w", label: windowLabel,
                    terminals: labels.enumerated().map { terminal("b\($0.offset)", label: $0.element) })
            ],
            detached: detached.enumerated().map { terminal("d\($0.offset)", label: $0.element) })
    }

    private func leads(_ sessions: [RexInventory.Session]) -> [String: String?] {
        let snapshot = RexOrganization.build(RexInventory(sessions: sessions))
        return Dictionary(
            uniqueKeysWithValues: snapshot.workspaces.map {
                ($0.workspaceID, $0.tokens?[ConsoleWorkspace.leadTokenName])
            })
    }

    @Test func aWindowLabelNamesTheLead() {
        let found = leads([
            session("session:lead"),
            session("session:helper", windowLabel: "heeler-lead=session:lead"),
        ])
        #expect(found["session:lead"] == .some(nil))
        #expect(found["session:helper"] == .some("session:lead"))
    }

    @Test func aBlockLabelOrADetachedBlockLabelNamesTheLead() {
        let found = leads([
            session("session:lead"),
            session("session:block", labels: [nil, "heeler-lead=session:lead"]),
            session("session:loose", detached: ["heeler-lead=session:lead"]),
        ])
        #expect(found["session:block"] == .some("session:lead"))
        #expect(found["session:loose"] == .some("session:lead"))
    }

    @Test func markersThatDisagreeNameNoLead() {
        let found = leads([
            session("session:a"),
            session(
                "session:both", windowLabel: "heeler-lead=session:a", labels: ["heeler-lead=session:b"]),
            session(
                "session:same", windowLabel: "heeler-lead=session:a", labels: ["heeler-lead=session:a"]),
        ])
        #expect(found["session:both"] == .some(nil))
        #expect(found["session:same"] == .some("session:a"))
    }

    @Test func aValidMarkerBesideAnInvalidOneNamesNoLead() {
        let found = leads([
            session("session:a"),
            session("session:mixed", windowLabel: "heeler-lead=session:a", labels: ["heeler-lead=two words"]),
        ])
        #expect(found["session:mixed"] == .some(nil))
    }

    @Test func aValueOfExactlyTheLengthLimitIsAccepted() {
        let value = String(repeating: "x", count: 256)
        let found = leads([session("session:helper", windowLabel: "heeler-lead=" + value)])
        #expect(found["session:helper"] == .some(value))
    }

    @Test(arguments: [
        "heeler-lead=", "heeler-lead=two words", "heeler-lead=a\u{0}b", "lead=session:lead", "heeler-leader",
        "heeler-lead=" + String(repeating: "x", count: 257),
    ])
    func anInvalidMarkerNamesNoLead(label: String) {
        let found = leads([session("session:helper", windowLabel: label)])
        #expect(found["session:helper"] == .some(nil))
    }

    @Test(arguments: ["heeler-lead=session:lead\n", "  heeler-lead=session:lead  ", "\theeler-lead=session:lead\r\n"])
    func aMarkerIsReadAroundItsSurroundingWhitespace(label: String) {
        let found = leads([session("session:helper", windowLabel: label)])
        #expect(found["session:helper"] == .some("session:lead"))
    }

    @Test func theMarkerIsNotShownAsAName() {
        let inventory = RexInventory(sessions: [
            session(
                "session:helper", windowLabel: "heeler-lead=session:lead",
                labels: ["heeler-lead=session:lead", "review"])
        ])
        let snapshot = RexOrganization.build(inventory)
        #expect(snapshot.tabs.map(\.label) == [""])
        #expect(snapshot.panes.map(\.label) == [nil, "review"])
    }
}
