import Foundation
import HeelerCore
import HeelerExtensionCore

package extension SessionSnapshot {
    static func fixture(
        agents: [AgentInfo] = [], workspaces: [WorkspaceInfo] = [], protocolVersion: Int = 17
    ) -> SessionSnapshot {
        SessionSnapshot(
            agents: agents, layouts: [], panes: [], protocolVersion: protocolVersion, tabs: [],
            version: "0.7.5-fake", workspaces: workspaces)
    }
}

package extension AgentInfo {
    static func fixture(
        paneID: String,
        status: AgentStatus = .idle,
        workspaceID: String = "w1",
        kind: String = "claude",
        title: String = "Task",
        revision: Int = 1,
        name: String? = nil,
        tokens: [String: String]? = nil,
        launchPending: Bool? = nil
    ) -> AgentInfo {
        AgentInfo(
            agentStatus: status, focused: false, paneID: paneID, revision: revision,
            tabID: "\(workspaceID):t1", terminalID: "term_\(paneID)",
            workspaceID: workspaceID, agent: kind, cwd: "/work/\(workspaceID)",
            launchPending: launchPending,
            name: name, terminalTitleStripped: title, tokens: tokens)
    }
}

package extension WorkspaceInfo {
    static func fixture(
        workspaceID: String,
        label: String,
        repoName: String? = nil,
        checkoutPath: String? = nil,
        isLinkedWorktree: Bool = false,
        tokens: [String: String]? = nil
    ) -> WorkspaceInfo {
        WorkspaceInfo(
            activeTabID: "\(workspaceID):t1", agentStatus: .unknown, focused: false,
            label: label, number: 1, paneCount: 1, tabCount: 1, workspaceID: workspaceID,
            tokens: tokens,
            worktree: repoName.map { name in
                WorkspaceWorktreeInfo(
                    checkoutPath: checkoutPath ?? "/work/\(name)",
                    isLinkedWorktree: isLinkedWorktree,
                    repoKey: "/work/\(name)/.git", repoName: name, repoRoot: "/work/\(name)")
            })
    }
}

package extension HerdrEvent {
    static func agentStatusChanged(paneID: String, status: AgentStatus) -> HerdrEvent {
        HerdrEvent(
            kind: PaneEventKind.agentStatusChanged.kind,
            data: .object([
                "pane_id": .string(paneID),
                "agent_status": .string(status.rawValue),
                "state_labels": .object([:]),
            ]))
    }
}
