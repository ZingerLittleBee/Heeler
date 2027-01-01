import Testing

import HeelerCoreTestSupport
import HeelerExtensionCore

@testable import HeelerCore

@Suite struct WorkspaceLeadTokenTests {
    private func leads(_ workspaces: [WorkspaceInfo]) -> [String: String?] {
        let inventory = SessionSnapshot(
            agents: [], layouts: [], panes: [], protocolVersion: 17, tabs: [], version: "0.9.5-fake",
            workspaces: workspaces)
        let host = Host(address: "box", username: "dev", serverKind: .herdrTUI)
        let rows = ConsolePaneRowBuilder(host: host, inventory: inventory).workspaceRows()
        return Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.leadID) })
    }

    @Test func aWorkspaceTokenNamesItsLead() {
        let found = leads([
            .fixture(workspaceID: "w1", label: "alpha"),
            .fixture(workspaceID: "w2", label: "review", tokens: ["heeler_lead": "w1"]),
        ])
        #expect(found["w1"] == .some(nil))
        #expect(found["w2"] == .some("w1"))
    }

    @Test func anEmptyOrUnrelatedTokenNamesNoLead() {
        let found = leads([
            .fixture(workspaceID: "w3", label: "empty", tokens: ["heeler_lead": ""]),
            .fixture(workspaceID: "w4", label: "blank", tokens: ["heeler_lead": "  \n"]),
            .fixture(workspaceID: "w5", label: "other", tokens: ["pin_icon": "w1"]),
            .fixture(workspaceID: "w6", label: "none"),
        ])
        for id in ["w3", "w4", "w5", "w6"] {
            #expect(found[id] == .some(nil))
        }
    }

    @Test func aTokenValueIsTrimmed() {
        let found = leads([.fixture(workspaceID: "w2", label: "review", tokens: ["heeler_lead": " w1\n"])])
        #expect(found["w2"] == .some("w1"))
    }
}
