import Foundation
import HeelerCore
import Testing

@testable import Heeler

@MainActor
@Suite
struct AgentSceneDirectoryRecoveryTests {
    @MainActor
    private struct Windows {
        let directory = AgentSceneDirectory()
        let holder = UUID()
        let other = UUID()
        let holderRouter = AgentNotificationRouter()
        let otherRouter = AgentNotificationRouter()
        let hostID = UUID()
        let agent: ConsoleAgent

        init(awaitsHost: Bool) {
            agent = ConsoleAgent(
                hostID: hostID, hostName: "host",
                agent: Agent(.fixture(paneID: "w1:p1")),
                workspaceLabel: nil, repositoryCheckout: nil)
            holderRouter.awaitsHostReport = { _ in awaitsHost }
            otherRouter.awaitsHostReport = { _ in awaitsHost }
            directory.register(sceneID: other, router: otherRouter, activate: {})
            directory.register(sceneID: holder, router: holderRouter, activate: {})
            for router in [otherRouter, holderRouter] { router.path = [agent.id] }
            feed([agent])
            directory.sceneDidBecomeActive(sceneID: other)
            directory.sceneDidBecomeActive(sceneID: holder)
        }

        func feed(_ agents: [ConsoleAgent]) {
            for (id, router) in [(other, otherRouter), (holder, holderRouter)] {
                router.agentsDidChange(agents)
                directory.sceneRouteDidChange(sceneID: id)
            }
        }
    }

    @Test func aHostRecoveryLeavesTheTerminalWithItsHolder() {
        let windows = Windows(awaitsHost: true)
        #expect(windows.directory.terminalAccess(sceneID: windows.holder, hostID: windows.hostID) == .holds)
        #expect(
            windows.directory.terminalAccess(sceneID: windows.other, hostID: windows.hostID)
                == .liveInAnotherWindow(canTakeOver: true))

        windows.feed([])
        #expect(windows.directory.terminalAccess(sceneID: windows.holder, hostID: windows.hostID) == .holds)
        #expect(
            windows.directory.terminalAccess(sceneID: windows.other, hostID: windows.hostID)
                == .liveInAnotherWindow(canTakeOver: true))

        windows.feed([windows.agent])
        #expect(windows.directory.terminalAccess(sceneID: windows.holder, hostID: windows.hostID) == .holds)
        #expect(
            windows.directory.terminalAccess(sceneID: windows.other, hostID: windows.hostID)
                == .liveInAnotherWindow(canTakeOver: true))
    }

    @Test func anAgentItsHostNoLongerHoldsDropsItsClaim() {
        let windows = Windows(awaitsHost: false)
        windows.feed([])
        #expect(windows.directory.terminalAccess(sceneID: windows.other, hostID: windows.hostID) == .holds)
    }
}
