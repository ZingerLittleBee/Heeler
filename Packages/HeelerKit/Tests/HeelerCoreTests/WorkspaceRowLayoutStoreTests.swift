import Foundation
import Testing

import HeelerCore
import HeelerCoreTestSupport

@MainActor
@Suite("Workspace row fields")
struct WorkspaceRowLayoutStoreTests {
    @Test func standardRowsKeepTheirSidesAndOmitEmptyFields() {
        let layout = WorkspaceRowLayout.standard
        #expect(layout.visibleRows(agentCount: 60, blockedCount: 2, path: nil) == [
            .init(leading: [.workspace], trailing: [.host]),
            .init(leading: [.agentCount, .statusBadge], trailing: [.agents]),
            .init(),
        ])
        #expect(layout.visibleRows(agentCount: 0, blockedCount: 0, path: nil) == [
            .init(leading: [.workspace], trailing: [.host]), .init(leading: [.agentCount]), .init(),
        ])
        #expect(WorkspaceRowLayout.ringLimit(agentCount: 60) == 5)
        #expect(WorkspaceRowLayout.ringLimit(agentCount: 2) == 2)
    }

    @Test func optionalFieldsAndEmptyLayoutFallBackToTheName() {
        let layout = WorkspaceRowLayout(rows: [
            .init(), .init(trailing: [.path]), .init(),
        ])
        #expect(layout.visibleRows(agentCount: 0, blockedCount: 0, path: "/work/app") == layout.rows)
        #expect(layout.visibleRows(agentCount: 0, blockedCount: 0, path: "") == [
            .init(leading: [.workspace])
        ])
        let empty = WorkspaceRowLayout(rows: [.init(), .init(), .init()])
        #expect(empty.visibleRows(agentCount: 0, blockedCount: 0, path: nil) == [
            .init(leading: [.workspace])
        ])
    }

    @Test func editsPersistPerHostAndApplyDoesNotChangeAgentOrDemoStorage() throws {
        let defaults = InMemoryUserDefaults()
        let host = UUID(), other = UUID(), unrelated = UUID()
        let agents = AgentRowLayoutStore(defaults: defaults)
        let agentLayout = AgentRowLayout(rows: [[.init(.pane)]])
        try agents.setLayout(agentLayout, for: host)

        let store = WorkspaceRowLayoutStore(defaults: defaults)
        let custom = WorkspaceRowLayout(rows: [.init(trailing: [.workspace]), .init(), .init(leading: [.path])])
        try store.setLayout(custom, for: host)
        #expect(WorkspaceRowLayoutStore(defaults: defaults).layout(for: host) == custom)
        #expect(store.layout(for: other) == .standard)

        #expect(try store.apply(from: host, to: [host, other]) == 1)
        let reloaded = WorkspaceRowLayoutStore(defaults: defaults)
        #expect(reloaded.layout(for: other) == custom)
        #expect(reloaded.layout(for: unrelated) == .standard)

        let demo = WorkspaceRowLayoutStore(defaults: InMemoryUserDefaults())
        #expect(demo.layout(for: host) == .standard)
        try demo.setLayout(.init(rows: [.init(), .init(), .init()]), for: host)
        #expect(WorkspaceRowLayoutStore(defaults: defaults).layout(for: host) == custom)
        #expect(AgentRowLayoutStore(defaults: defaults).hostLayouts == [host: agentLayout])
    }
}
