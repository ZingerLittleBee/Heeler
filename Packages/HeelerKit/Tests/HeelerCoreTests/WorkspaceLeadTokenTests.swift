import Testing

import HeelerCoreTestSupport
import HeelerExtensionCore

@testable import HeelerCore

@Suite struct WorkspaceLeadTokenTests {
    @Test func aWorkspaceTokenNamesItsLead() {
        let inventory = SessionSnapshot(
            agents: [], layouts: [], panes: [], protocolVersion: 17, tabs: [], version: "0.9.5-fake",
            workspaces: [
                .fixture(workspaceID: "w1", label: "alpha"),
                .fixture(workspaceID: "w2", label: "review", tokens: ["heeler_lead": "w1"]),
                .fixture(workspaceID: "w3", label: "empty", tokens: ["heeler_lead": ""]),
                .fixture(workspaceID: "w4", label: "other", tokens: ["pin_icon": "x"]),
            ])
        let rows = ConsolePaneRowBuilder(host: Host(address: "box", username: "dev", serverKind: .herdrTUI), inventory: inventory).workspaceRows()
        let leads = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.helperLead) })
        #expect(leads["w2"] == .declared("w1"))
        #expect(leads["w1"] == .listedBefore)
        #expect(leads["w3"] == .listedBefore)
        #expect(leads["w4"] == .listedBefore)
    }
}
