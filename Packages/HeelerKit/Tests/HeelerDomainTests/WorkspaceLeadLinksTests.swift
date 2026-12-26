import Foundation
import Testing

import HeelerCore
import HeelerCoreTestSupport

@testable import HeelerDomain

@MainActor
@Suite struct WorkspaceLeadLinksTests {
    private func workspaces(
        tool: String? = nil, picked: String? = nil
    ) -> [ConsoleWorkspace] {
        var helper = ConsoleWorkspace(id: "h", label: "└ helper")
        if let tool { helper.helperLead = .declared(tool) }
        return [
            ConsoleWorkspace(id: "a", label: "alpha"), ConsoleWorkspace(id: "b", label: "bravo"),
            helper.applyingPick(picked),
        ]
    }

    @Test func aPickBeatsAToolFieldWhichBeatsPosition() {
        #expect(WorkspaceHelperGrouping.leads(in: workspaces()) == ["h": "b"])
        #expect(WorkspaceHelperGrouping.leads(in: workspaces(tool: "a")) == ["h": "a"])
        #expect(WorkspaceHelperGrouping.leads(in: workspaces(tool: "a", picked: "b")) == ["h": "b"])
        #expect(WorkspaceHelperGrouping.leads(in: workspaces(picked: "a")) == ["h": "a"])
    }

    @Test func aPickOfNoLeadUnlinksAHelperAndNeedsNoMarker() {
        #expect(WorkspaceHelperGrouping.leads(in: workspaces(picked: "")).isEmpty)
        var plain = ConsoleWorkspace(id: "p", label: "plain").applyingPick("a")
        #expect(WorkspaceHelperGrouping.leads(in: [ConsoleWorkspace(id: "a", label: "alpha"), plain]) == ["p": "a"])
        plain = plain.applyingPick(nil)
        #expect(plain.helperLead == .declared("a"))
    }

    @Test func picksPersistPerHostAndClear() {
        let defaults = InMemoryUserDefaults()
        let host = UUID(), other = UUID()
        let store = WorkspaceLeadLinksStore(defaults: defaults)
        store.setLead(hostID: host, workspaceID: "h", leadID: "a")
        store.setLead(hostID: host, workspaceID: "n", leadID: "")
        store.setLead(hostID: host, workspaceID: "self", leadID: "self")
        let reloaded = WorkspaceLeadLinksStore(defaults: defaults)
        #expect(reloaded.picks(hostID: host) == ["h": "a", "n": ""])
        #expect(reloaded.picks(hostID: other).isEmpty)
        reloaded.clearPick(hostID: host, workspaceID: "h")
        #expect(WorkspaceLeadLinksStore(defaults: defaults).picks(hostID: host) == ["n": ""])
        reloaded.removeLinks(hostID: host)
        #expect(WorkspaceLeadLinksStore(defaults: defaults).picks(hostID: host).isEmpty)
    }
}
