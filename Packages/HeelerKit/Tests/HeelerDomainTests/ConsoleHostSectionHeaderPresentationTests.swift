import Foundation
import Testing

import HeelerCore
import HeelerChatCore
import HeelerTransport
import HeelerDomain
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport
import HeelerTransportTestSupport
import HeelerDomainTestSupport
import HeelerExtensionCore

@Suite("Console host section header presentation")
struct ConsoleHostSectionHeaderPresentationTests {
    private let host = Host.fixture(name: "studio")

    private func section(
        status: EventsSessionStatus?,
        isAwaitingSnapshot: Bool = false,
        statusPresentation: ConsoleHostStatusPresentation? = nil,
        agents: [ConsoleAgent] = [],
        isCollapsed: Bool = false,
        statusCounts: ConsoleHostAgentStatusCounts = .init()
    ) -> ConsoleHostSection {
        ConsoleHostSection(
            hostID: host.id,
            hostName: host.hostName,
            servers: [
                ConsoleHostServerState(
                    hostID: host.id, connectionStatus: status, isAwaitingSnapshot: isAwaitingSnapshot,
                    issue: statusPresentation)
            ],
            agents: agents,
            isCollapsed: isCollapsed,
            statusCounts: statusCounts)
    }

    private func consoleAgent(paneID: String, status: AgentStatus) -> ConsoleAgent {
        ConsoleAgent(
            hostID: host.id,
            hostName: host.displayName,
            agent: Agent(.fixture(paneID: paneID, status: status)),
            workspaceLabel: nil,
            repositoryCheckout: nil)
    }

    @Test func readinessDistinguishesConnectedEmptyFromLoadingAndFailed() throws {
        let empty = ConsoleHostSectionHeaderPresentation(
            section: section(status: .connected))
        #expect(empty.readiness.text == "No Agents")

        let loading = ConsoleHostSectionHeaderPresentation(
            section: section(status: .connected, isAwaitingSnapshot: true))
        #expect(loading.readiness.text == "Loading Agents…")

        let failure = TransportError.streamLocalOpenFailed(path: "/tmp/herdr.sock")
        let failedPresentation = try #require(
            ConsoleHostStatusPresentation(
                host: host, status: .failed(failure), syncError: nil))
        let failed = ConsoleHostSectionHeaderPresentation(
            section: section(
                status: .failed(failure),
                statusPresentation: failedPresentation))
        #expect(failed.readiness.text == "Unavailable")

        let connected = ConsoleHostSectionHeaderPresentation(
            section: section(
                status: .connected,
                agents: [consoleAgent(paneID: "p1", status: .working)]))
        #expect(connected.readiness.text == "Connected")
    }

    @Test func readinessMatchesHostChipLanguageForPendingStates() {
        #expect(
            ConsoleHostSectionHeaderPresentation(
                section: section(status: .connecting)).readiness.text == "Connecting…")
        #expect(
            ConsoleHostSectionHeaderPresentation(
                section: section(
                    status: .reconnecting(
                        attempt: 1, delay: .seconds(1), failure: .timedOut))
            ).readiness.text == "Reconnecting…")
        #expect(
            ConsoleHostSectionHeaderPresentation(
                section: section(status: .suspended)).readiness.text == "Paused")
    }

    @Test func readinessToneSeparatesHealthyWorkingAndStoppedHosts() {
        func tone(
            _ status: EventsSessionStatus?,
            severity: ConsoleHostStatusPresentation.Severity? = nil,
            awaiting: Bool = false
        ) -> HostConnectionTone {
            ConsoleHostSectionHeaderPresentation.readiness(
                connectionStatus: status, isAwaitingSnapshot: awaiting, statusSeverity: severity,
                isEmpty: false, inventoryNoun: "Agents"
            ).tone
        }
        #expect(tone(.connected) == .connected)
        #expect(tone(.connected, awaiting: true) == .pending)
        #expect(tone(.connected, severity: .warning) == .warning)
        #expect(tone(.connecting) == .pending)
        #expect(tone(nil) == .pending)
        #expect(
            tone(.reconnecting(attempt: 3, delay: .seconds(4), failure: .timedOut)) == .reconnecting)
        #expect(tone(.failed(.authenticationFailed)) == .unavailable)
        #expect(tone(.connecting, severity: .critical) == .unavailable)
        #expect(tone(.suspended) == .paused)
    }

    /// A connected Host whose snapshot failed is still awaiting one; the
    /// header must read as its issue row does, not as a load under way.
    @Test func aFailedSyncOutranksTheSnapshotStillAwaited() throws {
        for noun in ["Agents", "Terminals"] {
            let status = try #require(
                ConsoleHostStatusPresentation(
                    host: host, status: .connected, isAwaitingSnapshot: true,
                    syncError: "Could not sync this Host. Retrying…", inventoryNoun: noun))
            let readiness = ConsoleHostSectionHeaderPresentation.readiness(
                connectionStatus: .connected, isAwaitingSnapshot: true,
                statusSeverity: status.severity, isEmpty: true, inventoryNoun: noun)
            #expect(readiness == HostReadiness(text: "Sync issue", tone: .warning))
            #expect(readiness.text == status.status)
            #expect(readiness.tone == status.tone)
        }

        let loading = try #require(
            ConsoleHostStatusPresentation(
                host: host, status: .connected, isAwaitingSnapshot: true, syncError: nil,
                inventoryNoun: "Terminals"))
        let readiness = ConsoleHostSectionHeaderPresentation.readiness(
            connectionStatus: .connected, isAwaitingSnapshot: true,
            statusSeverity: loading.severity, isEmpty: true, inventoryNoun: "Terminals")
        #expect(readiness == HostReadiness(text: "Loading Terminals…", tone: .pending))
        #expect(readiness.text == loading.status)
        #expect(readiness.tone == loading.tone)
    }

    @Test func aSyncIssueHeaderKeepsItsSectionPresentationInOrder() throws {
        let status = try #require(
            ConsoleHostStatusPresentation(
                host: host, status: .connected, isAwaitingSnapshot: true,
                syncError: "Could not sync this Host. Retrying…"))
        let header = ConsoleHostSectionHeaderPresentation(
            section: section(
                status: .connected, isAwaitingSnapshot: true, statusPresentation: status))
        #expect(header.readiness == HostReadiness(text: "Sync issue", tone: .warning))
        #expect(header.readiness.nameEmphasis == .full)
        #expect(header.accessibilityLabel.hasPrefix("studio, Sync issue"))
    }

    /// A Host with two Servers on reads as the Hosts tab reads it: any
    /// connected Server makes the Host header Connected (each other Server's
    /// problem is its own row beneath), and only when none is connected does
    /// the Server that most needs the user speak for the header.
    @Test func aHostWithTwoServersReadsConnectedWhileAnyServerIsConnected() throws {
        let tmux = Host.fixture(name: "studio")
        let failure = TransportError.streamLocalOpenFailed(path: "/tmp/herdr.sock")
        let failed = try #require(ConsoleHostStatusPresentation(host: host, status: .failed(failure), syncError: nil))
        func header(_ servers: [ConsoleHostServerState], agents: [ConsoleAgent] = []) -> ConsoleHostSectionHeaderPresentation {
            ConsoleHostSectionHeaderPresentation(
                section: ConsoleHostSection(
                    hostID: host.id, hostName: "studio", servers: servers, agents: agents,
                    isCollapsed: false, statusCounts: .init(agents: agents)))
        }
        let connected = ConsoleHostServerState(
            hostID: tmux.id, connectionStatus: .connected, isAwaitingSnapshot: false, issue: nil)
        let failing = ConsoleHostServerState(
            hostID: host.id, connectionStatus: .failed(failure), isAwaitingSnapshot: false, issue: failed)
        let working = consoleAgent(paneID: "p1", status: .working)

        let both = header([failing, connected], agents: [working])
        #expect(both.readiness.text == "Connected")
        #expect(both.readiness.tone == .connected)
        #expect(both.readiness.nameEmphasis == .full)
        #expect(both.accessibilityLabel.hasPrefix("studio, Connected"))

        let reconnecting = ConsoleHostServerState(
            hostID: host.id, connectionStatus: .reconnecting(attempt: 1, delay: .seconds(1), failure: .timedOut),
            isAwaitingSnapshot: false, issue: nil)
        let retrying = header([connected, reconnecting], agents: [working]).readiness
        #expect(retrying.text == "Connected")
        #expect(retrying.tone == .connected)
        #expect(retrying.nameEmphasis == .full)
        // With no Server reachable, the worst Server speaks and dims the name.
        let noneConnected = header([failing, reconnecting]).readiness
        #expect(noneConnected.text == "Unavailable")
        #expect(noneConnected.tone == .unavailable)
        #expect(noneConnected.nameEmphasis == .dimmed)
        // All connected reads Connected, and No Agents only when the whole
        // Host lists none.
        let alsoConnected = ConsoleHostServerState(
            hostID: host.id, connectionStatus: .connected, isAwaitingSnapshot: false, issue: nil)
        #expect(header([alsoConnected, connected], agents: [working]).readiness.text == "Connected")
        #expect(header([alsoConnected, connected]).readiness.text == "No Agents")
        let paused = ConsoleHostServerState(
            hostID: host.id, connectionStatus: .suspended, isAwaitingSnapshot: false, issue: nil)
        #expect(header([paused, connected], agents: [working]).readiness.text == "Connected")
    }

    @Test func aHostNameRecedesAsItsConnectionFails() {
        #expect(HostReadiness(text: "Connected", tone: .connected).nameEmphasis == .full)
        #expect(HostReadiness(text: "Sync issue", tone: .warning).nameEmphasis == .full)
        #expect(HostReadiness(text: "Reconnecting…", tone: .reconnecting).nameEmphasis == .receded)
        #expect(HostReadiness(text: "Connecting…", tone: .pending).nameEmphasis == .receded)
        #expect(HostReadiness(text: "Unavailable", tone: .unavailable).nameEmphasis == .dimmed)
    }

    @Test func aFailingHostOpensItsSheetInsteadOfExpanding() {
        let failing = ConsoleHostSectionHeaderPresentation(
            section: section(status: .failed(.authenticationFailed), isCollapsed: false),
            opensConnectionDetail: true)
        #expect(failing.isCollapsed)
        #expect(failing.disclosureSystemImage == "chevron.right")
        #expect(failing.accessibilityHint == "Shows why this Host can't connect.")
        let healthy = ConsoleHostSectionHeaderPresentation(
            section: section(status: .connected, isCollapsed: false))
        #expect(!healthy.isCollapsed)
        #expect(healthy.accessibilityHint == "Collapses this Host.")
    }

    @Test func statusPillsAreCollapsedOnlyButVoiceOverKeepsTheBreakdown() {
        let counts = ConsoleHostAgentStatusCounts(blocked: 1, working: 2, done: 3)
        let expanded = ConsoleHostSectionHeaderPresentation(
            section: section(
                status: .connected,
                isCollapsed: false,
                statusCounts: counts))
        #expect(!expanded.showsStatusPills)
        #expect(expanded.statusItems.map(\.status) == [.blocked, .working, .done])
        #expect(expanded.statusItems.map(\.count) == [1, 2, 3])
        #expect(expanded.statusText == "1 blocked, 2 working, 3 done")
        #expect(expanded.accessibilityLabel.contains("1 blocked, 2 working, 3 done"))
        #expect(expanded.accessibilityValue == "Expanded")
        #expect(expanded.accessibilityHint == "Collapses this Host.")
        #expect(expanded.disclosureSystemImage == "chevron.down")

        let collapsed = ConsoleHostSectionHeaderPresentation(
            section: section(
                status: .connected,
                isCollapsed: true,
                statusCounts: counts))
        #expect(collapsed.showsStatusPills)
        #expect(collapsed.statusText == "1 blocked, 2 working, 3 done")
        #expect(collapsed.accessibilityValue == "Collapsed")
        #expect(collapsed.accessibilityHint == "Expands this Host.")
        #expect(collapsed.disclosureSystemImage == "chevron.right")
    }

    /// Each status says its count in a phrase of its own, never the raw
    /// herdr status after a number.
    @Test func statusTextCountsErrorsInWholePhrases() {
        #expect(
            ConsoleHostSectionHeaderPresentation.statusText(
                items: ConsoleHostAgentStatusCounts(error: 1).items) == "1 error")
        #expect(
            ConsoleHostSectionHeaderPresentation.statusText(
                items: ConsoleHostAgentStatusCounts(blocked: 2, error: 3).items) == "2 blocked, 3 errors")
        #expect(ConsoleHostSectionHeaderPresentation.statusText(items: []) == nil)
    }

    @Test func accessibilityLabelNamesHostAndReadiness() {
        let presentation = ConsoleHostSectionHeaderPresentation(
            section: section(status: .connected))
        #expect(presentation.accessibilityLabel.hasPrefix("studio, No Agents"))
    }
}

@Suite("Console list presentation routing")
struct ConsoleListPresentationRoutingTests {
    @Test func groupedModeShowsSectionsInsteadOfFlatEmptyClaim() {
        #expect(
            ConsoleAgentsSurface(
                hostCount: 2,
                filteredHostName: nil,
                filteredAgentCount: 0,
                visibleIssueCount: 0) == .noAgents)
        #expect(
            ConsoleAgentsSurface(
                hostCount: 2,
                filteredHostName: nil,
                filteredAgentCount: 0,
                visibleIssueCount: 0,
                presentationMode: .grouped,
                projectedSectionCount: 2) == .rows)
        #expect(
            ConsoleAgentsSurface(
                hostCount: 1,
                filteredHostName: "studio",
                filteredAgentCount: 0,
                visibleIssueCount: 0) == .noAgentsOnHost("studio"))
        #expect(
            ConsoleAgentsSurface(
                hostCount: 1,
                filteredHostName: "studio",
                filteredAgentCount: 0,
                visibleIssueCount: 0,
                presentationMode: .grouped,
                projectedSectionCount: 1) == .rows)
        #expect(
            ConsoleAgentsSurface(
                hostCount: 1, filteredHostName: nil, filteredAgentCount: 0, visibleIssueCount: 0,
                presentationMode: .grouped, projectedSectionCount: 0) == .noAgents)
        #expect(
            ConsoleAgentsSurface(
                hostCount: 2, filteredHostName: "studio", filteredAgentCount: 0, visibleIssueCount: 0,
                presentationMode: .grouped, projectedSectionCount: 0) == .noAgentsOnHost("studio"))
    }

    @Test func hostIssuePlacementFloatsInEveryPresentationMode() {
        #expect(ConsoleHostIssuePlacement(mode: ConsoleListPresentationMode.flat) == .floatingCorner)
        #expect(ConsoleHostIssuePlacement(mode: ConsoleListPresentationMode.grouped) == .floatingCorner)
        #expect(ConsoleHostIssuePlacement(mode: ConsoleListPresentationMode.byWorkspace) == .floatingCorner)
        #expect(ConsoleHostIssuePlacement(mode: ConsoleListPresentationMode.byHostAndWorkspace) == .floatingCorner)
        #expect(ConsoleHostIssuePlacement(mode: TerminalListPresentationMode.byWorkspace) == .floatingCorner)
        #expect(ConsoleHostIssuePlacement(mode: TerminalListPresentationMode.byHost) == .floatingCorner)
        #expect(ConsoleHostIssuePlacement(mode: TerminalListPresentationMode.flat) == .floatingCorner)
    }

    @Test func presentationModeTitlesAreStableForTheSwitcher() {
        #expect(ConsoleListPresentationMode.flat.title == "All Agents")
        #expect(ConsoleListPresentationMode.grouped.title == "By Host")
        #expect(ConsoleListPresentationMode.byWorkspace.title == "By Workspace")
        #expect(ConsoleListPresentationMode.byHostAndWorkspace.title == "By Host & Workspace")
    }

    @Test func readinessNamesTheInventoryItDescribes() {
        func readiness(_ status: EventsSessionStatus?, awaiting: Bool = false) -> String {
            ConsoleHostSectionHeaderPresentation.readiness(
                connectionStatus: status, isAwaitingSnapshot: awaiting, statusSeverity: nil,
                isEmpty: true, inventoryNoun: "Terminals"
            ).text
        }
        #expect(readiness(.connected) == "No Terminals")
        #expect(readiness(.connected, awaiting: true) == "Loading Terminals…")
        #expect(
            ConsoleHostSectionHeaderPresentation.readiness(
                connectionStatus: .connecting, isAwaitingSnapshot: false, statusSeverity: .critical,
                isEmpty: true, inventoryNoun: "Terminals")
                == HostReadiness(text: "Unavailable", tone: .unavailable))
    }
}

@Suite("Host connection detail presentation")
struct HostConnectionDetailPresentationTests {
    private let host = Host.fixture(name: "studio", address: "10.0.0.2", username: "dev")

    @Test func onlyAFailingHostHasASheet() {
        #expect(HostConnectionDetailPresentation(host: host, status: .connected, standingFailure: nil) == nil)
        #expect(HostConnectionDetailPresentation(host: host, status: .connecting, standingFailure: nil) == nil)
        #expect(HostConnectionDetailPresentation(host: host, status: .suspended, standingFailure: nil) == nil)
        #expect(HostConnectionDetailPresentation(host: host, status: nil, standingFailure: nil) == nil)
    }

    @Test func aStoppedHostShowsTheWholePresentation() throws {
        let failure = TransportError.sshUnreachable(detail: "connection refused")
        let detail = try #require(
            HostConnectionDetailPresentation(host: host, status: .failed(failure), standingFailure: nil))
        #expect(detail.title == "Can't Connect")
        #expect(detail.tone == .unavailable)
        #expect(detail.address == "dev@10.0.0.2")
        #expect(detail.summary == failure.presentation.summary)
        #expect(detail.detail == "connection refused")
        #expect(detail.recoverySuggestion == failure.presentation.recoverySuggestion)
        #expect(detail.recoverySuggestion != nil)
        #expect(!detail.isDialing)
    }

    @Test func runningRecoveryWithholdsTheSuggestion() throws {
        let failure = TransportError.sshUnreachable(detail: "timed out")
        let reconnecting = try #require(
            HostConnectionDetailPresentation(
                host: host,
                status: .reconnecting(attempt: 3, delay: .seconds(4), failure: failure),
                standingFailure: nil))
        #expect(reconnecting.title == "Reconnecting")
        #expect(reconnecting.attempt == "Attempt 3")
        #expect(reconnecting.recoverySuggestion == nil)
        #expect(!reconnecting.isDialing)

        let retrying = try #require(
            HostConnectionDetailPresentation(host: host, status: .connecting, standingFailure: failure))
        #expect(retrying.title == "Connecting…")
        #expect(retrying.tone == .pending)
        #expect(retrying.recoverySuggestion == nil)
        #expect(retrying.isDialing)
    }

    /// A stopped endpoint Host points at its configured instance, in the
    /// sheet and in the Console's status line.
    @Test func aStoppedEndpointHostIsToldToStartTheConfiguredInstance() throws {
        var endpointHost = host
        endpointHost.herdrEndpoint = try #require(
            HerdrEndpoint(
                socketPath: "/opt/example/herdr/herdr.sock",
                executablePath: "/opt/example/bin/herdr"))
        let failure = TransportError.socketNotFound(path: "/opt/example/herdr/herdr.sock")

        let detail = try #require(
            HostConnectionDetailPresentation(
                host: endpointHost, status: .failed(failure), standingFailure: nil))
        #expect(detail.recoverySuggestion == "Start the Herdr instance configured for this Host and verify its socket path.")
        let status = try #require(
            ConsoleHostStatusPresentation(
                host: endpointHost, status: .failed(failure), syncError: nil))
        #expect(status.message.hasSuffix("Start the Herdr instance configured for this Host and verify its socket path."))
    }

    /// A reconnecting Host's Retry Now dials with no standing failure; the
    /// sheet's remembered failure is what keeps it showing the attempt.
    @Test func theSheetsOwnRetryKeepsItOpenWhileDialing() throws {
        let failure = TransportError.timedOut
        #expect(HostConnectionDetailPresentation(host: host, status: .connecting, standingFailure: nil) == nil)
        let dialing = try #require(
            HostConnectionDetailPresentation(
                host: host, status: .connecting, standingFailure: nil, lastFailure: failure))
        #expect(dialing.isDialing)
        #expect(dialing.summary == failure.presentation.summary)
        #expect(
            HostConnectionDetailPresentation(
                host: host, status: .connected, standingFailure: nil, lastFailure: failure) == nil)
    }
}
