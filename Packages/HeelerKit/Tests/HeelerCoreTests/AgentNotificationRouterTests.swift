import Foundation
import Testing

@testable import HeelerCore
import HeelerCoreTestSupport

/// The navigation half of #74: taps land on the right Agent detail through
/// the Console's navigation path, a tap ahead of its Host's report opens the
/// detail that waits for it, and stale or unresolvable pushes fall back to
/// the Console with no alarming copy.
///
/// Pane ids that stand in for a live herdr address use the observed
/// alphanumeric `w…:p…` family (uppercase included). `%gone` and `%other`
/// stay deliberately fake: those cases only need distinct opaque strings.
@MainActor
@Suite("Agent notification router")
struct AgentNotificationRouterTests {
    private func consoleAgent(hostID: UUID, paneID: String) -> ConsoleAgent {
        ConsoleAgent(
            hostID: hostID, hostName: "mac-studio",
            agent: Agent(.fixture(paneID: paneID)),
            workspaceLabel: nil, repositoryCheckout: nil)
    }

    /// Polls until `condition` holds, yielding so the router's tasks progress.
    private func waitUntil(
        _ comment: Comment, timeout: Duration = .seconds(15),
        sourceLocation: SourceLocation = #_sourceLocation,
        condition: () -> Bool
    ) async throws {
        var budget = PollBudget(timeout)
        while budget.hasTimeLeft {
            if condition() { break }
            try await budget.nextPoll()
        }
        #expect(condition(), comment, sourceLocation: sourceLocation)
    }

    @Test func tapOnAKnownAgentOpensItsDetail() {
        let router = AgentNotificationRouter()
        let hostID = UUID()
        router.agentsDidChange([consoleAgent(hostID: hostID, paneID: "wV:p1")])

        router.open(AgentNotificationTarget(hostID: hostID, paneID: "wV:p1"))

        #expect(router.path == [ConsoleAgent.ID(hostID: hostID, paneID: "wV:p1")])
        #expect(router.pendingTarget == nil)
    }

    @Test func aCheckedForegroundBannerCannotWaitForAReplacement() {
        let router = AgentNotificationRouter()
        let id = UUID()
        let visible = consoleAgent(hostID: id, paneID: "visible")
        let old = AgentNotificationTarget(hostID: id, paneID: "reused")
        router.agentsDidChange([visible])
        router.path = [visible.id]
        router.awaitsHostReport = { _ in true }

        #expect(!router.open(old, requiresKnownAgent: true))
        #expect(router.pendingTarget == nil)
        router.agentsDidChange([visible, consoleAgent(hostID: id, paneID: "reused")])
        #expect(router.path == [visible.id])
        #expect(router.open(old, requiresKnownAgent: true))
        #expect(router.path == [old.agentID])
    }

    @Test func tapReplacesTheCurrentlyPresentedAgent() {
        let router = AgentNotificationRouter()
        let hostID = UUID()
        router.agentsDidChange([
            consoleAgent(hostID: hostID, paneID: "wV:p1"),
            consoleAgent(hostID: hostID, paneID: "w1C:p1"),
        ])
        router.path = [ConsoleAgent.ID(hostID: hostID, paneID: "w1C:p1")]

        router.open(AgentNotificationTarget(hostID: hostID, paneID: "wV:p1"))

        #expect(router.path == [ConsoleAgent.ID(hostID: hostID, paneID: "wV:p1")])
        #expect(router.repeatLandings == 0)
    }

    /// A tap on the Agent the path already shows, from Settings say, leaves
    /// the path as it was, which the Console cannot observe; the landing
    /// count is what tells it to bring that Agent forward.
    @Test func tapOnThePresentedAgentCountsARepeatLanding() {
        let router = AgentNotificationRouter()
        let hostID = UUID()
        let agentID = ConsoleAgent.ID(hostID: hostID, paneID: "wV:p1")
        router.agentsDidChange([consoleAgent(hostID: hostID, paneID: "wV:p1")])
        router.path = [agentID]

        router.open(AgentNotificationTarget(hostID: hostID, paneID: "wV:p1"))
        router.open(AgentNotificationTarget(hostID: hostID, paneID: "wV:p1"))

        #expect(router.path == [agentID])
        #expect(router.repeatLandings == 2)
    }

    /// A tap after a launch or a return from the background finds its Host
    /// still connecting and no Agents listed. The detail opens at once and
    /// waits for the Host itself, so a connection slower than the grace
    /// window still lands on the Agent (#830).
    @Test func tapWhileTheHostHasYetToReportOpensTheDetailAtOnce() {
        let router = AgentNotificationRouter()
        let hostID = UUID()
        router.awaitsHostReport = { $0.hostID == hostID }
        // Viewing another Agent when the tap lands.
        router.path = [ConsoleAgent.ID(hostID: hostID, paneID: "w1C:p1")]

        router.open(AgentNotificationTarget(hostID: hostID, paneID: "wV:p1"))

        #expect(router.path == [ConsoleAgent.ID(hostID: hostID, paneID: "wV:p1")])
        #expect(router.pendingTarget == nil)
    }

    /// A tap for a pane its Host has reported without, as when the event
    /// that adds it is still on its way: the router waits on the Console and
    /// routes the moment the pane appears.
    @Test func tapOnAPaneNotListedYetWaitsForThePaneThenOpens() {
        let router = AgentNotificationRouter()
        let hostID = UUID()

        router.open(AgentNotificationTarget(hostID: hostID, paneID: "wV:p1"))
        #expect(router.path.isEmpty)
        #expect(router.pendingTarget == AgentNotificationTarget(hostID: hostID, paneID: "wV:p1"))

        router.agentsDidChange([consoleAgent(hostID: hostID, paneID: "wV:p1")])

        #expect(router.path == [ConsoleAgent.ID(hostID: hostID, paneID: "wV:p1")])
        #expect(router.pendingTarget == nil)
    }

    /// A stale pane — closed since the push was sent — never shows up, so
    /// the tap quietly stays on the Console once the grace window elapses.
    @Test func stalePaneFallsBackToTheConsoleQuietly() async throws {
        let router = AgentNotificationRouter(pendingGrace: .milliseconds(25))
        let hostID = UUID()
        router.agentsDidChange([consoleAgent(hostID: hostID, paneID: "w1:pT")])
        // Viewing some other Agent when the tap lands: fall back means
        // popping to the Console, not staying wherever the user was.
        router.path = [ConsoleAgent.ID(hostID: hostID, paneID: "w1:pT")]

        router.open(AgentNotificationTarget(hostID: hostID, paneID: "%gone"))
        #expect(router.path.isEmpty)

        try await waitUntil("the pending target should expire") {
            router.pendingTarget == nil
        }
        #expect(router.path.isEmpty)
    }

    /// Unknown key id or an undecryptable envelope resolves to no target;
    /// the tap still brings the user to the Console.
    @Test func unresolvableTapFallsBackToTheConsole() {
        let router = AgentNotificationRouter()
        let hostID = UUID()
        router.agentsDidChange([consoleAgent(hostID: hostID, paneID: "wV:p1")])
        router.path = [ConsoleAgent.ID(hostID: hostID, paneID: "wV:p1")]

        router.open(nil)

        #expect(router.path.isEmpty)
        #expect(router.pendingTarget == nil)
    }

    /// If the user starts navigating while a tap is still waiting for its
    /// pane, the deep link must not yank them away later.
    @Test func manualNavigationDropsAPendingDeepLink() {
        let router = AgentNotificationRouter()
        let hostID = UUID()

        router.open(AgentNotificationTarget(hostID: hostID, paneID: "wV:p1"))
        router.path = [ConsoleAgent.ID(hostID: hostID, paneID: "%other")]

        router.agentsDidChange([
            consoleAgent(hostID: hostID, paneID: "wV:p1"),
            consoleAgent(hostID: hostID, paneID: "%other"),
        ])

        #expect(router.path == [ConsoleAgent.ID(hostID: hostID, paneID: "%other")])
        #expect(router.pendingTarget == nil)
    }
}
