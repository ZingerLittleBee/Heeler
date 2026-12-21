import Foundation
import Testing

import HeelerCore
import HeelerTransport
import HeelerDomain
import HeelerCoreTestSupport
import HeelerTransportTestSupport
import HeelerDomainTestSupport
import HeelerExtensionCore

@MainActor
@Suite("Rex workspace lead", .timeLimit(.minutes(1)))
struct RexWorkspaceLeadTests {
    private static let leadID = "session:lead"
    private static let helperID = "session:helper"
    private static let leadPID = 5000
    private static let helperPID = 5001
    private static let start = "Thu Nov 12 06:00:00 2026"

    private struct Rig {
        let projection: RexConsoleProjection
        let connection: ScriptedRexHost
        let server: FakeRexServer
    }

    private static func session(_ id: String, label: String, pid: Int, block: String) -> FakeRexWorld.Session {
        var agent = FakeRexWorld.Block.running(block, program: "claude")
        agent.directory = "/home/dev/app"
        agent.processID = pid
        return FakeRexWorld.Session(
            id: id, label: label, activeWindowID: "window:\(block)",
            windows: [
                FakeRexWorld.Window(
                    id: "window:\(block)", label: "main",
                    layers: [FakeRexWorld.Layer(layout: .block(agent.id), blocks: [agent])])
            ])
    }

    private static func world(
        helperLabel: String = "task", platform: String = "linux_x86_64"
    ) -> FakeRexWorld {
        FakeRexWorld(
            sessions: [
                session(leadID, label: "alpha", pid: leadPID, block: "block:lead"),
                session(helperID, label: helperLabel, pid: helperPID, block: "block:helper"),
            ], platform: platform)
    }

    private static func process(_ pid: Int, lead: String?) -> ScriptedProcessTable.Process {
        .init(
            pid: pid, name: "claude", start: start,
            environment: ["HOME": "/home/dev"].merging(lead.map { ["HEELER_LEAD": $0] } ?? [:]) { first, _ in first })
    }

    private func rig(_ world: FakeRexWorld, table: ScriptedProcessTable) async -> Rig {
        let server = FakeRexServer()
        await world.install(on: server)
        let connection = ScriptedRexHost(control: [.server(server)], processes: { try await table.read($0) })
        let host = Host(
            name: "Rex", address: "rex.example", username: "dev", serverKind: .rex,
            rexSocket: RexSocket(path: "/run/user/1000/rex/server.sock"))
        let dialer = RexHostSessionDialer([connection])
        let session = RexHostSession(
            storedSocket: host.rexSocket, connect: { try await dialer.dial($0, $1) },
            reconnectPolicy: ReconnectPolicy(initialDelay: .milliseconds(10), multiplier: 1, maxDelay: .milliseconds(10)))
        let projection = RexConsoleProjection(
            host: host, session: session, memory: HerdrCoreHostMemory(), pins: PinnedAgentsStore(), onChange: {})
        projection.start(isActive: true)
        return Rig(projection: projection, connection: connection, server: server)
    }

    private func waitUntil(
        _ what: String, sourceLocation: SourceLocation = #_sourceLocation, _ condition: @MainActor () async -> Bool
    ) async throws {
        var budget = PollBudget(.seconds(15))
        while budget.hasTimeLeft {
            if await condition() { return }
            try await budget.nextPoll()
        }
        if await condition() { return }
        Issue.record("Timed out waiting for \(what)", sourceLocation: sourceLocation)
    }

    private func ready(_ rig: Rig) async throws {
        try await waitUntil("the kernel and the terminals") {
            rig.projection.kernel != nil && !rig.projection.isAwaitingSnapshot
                && rig.projection.panesAwaitingForeground.isEmpty
        }
    }

    private func helperLead(_ rig: Rig) -> ConsoleWorkspace.HelperLead? {
        rig.projection.workspaces.first { $0.id == Self.helperID }?.helperLead
    }

    private func settle(_ rig: Rig, title: String) async throws {
        await rig.server.push(
            "block_event",
            [
                "block_id": "block:helper", "creator_name": .string(RexInventoryWire.terminalCreator),
                "name": "title_changed", "payload": ["title": .string(title)],
            ], session: Self.helperID)
        let address = RexPaneAddress(sessionID: Self.helperID, blockID: "block:helper")
        try await waitUntil("the title \(title)") { rig.projection.inventory?.details[address]?.title == title }
    }

    @Test func aHelperIsLinkedByTheVariableOnItsAgentWithNoMarker() async throws {
        let table = ScriptedProcessTable()
        await table.add(Self.process(Self.leadPID, lead: nil))
        await table.add(Self.process(Self.helperPID, lead: Self.leadID))
        let rig = await rig(Self.world(), table: table)
        defer { rig.projection.end() }
        try await ready(rig)

        try await waitUntil("the declared lead") { helperLead(rig) == .declared(Self.leadID) }

        #expect(WorkspaceHelperGrouping.leads(in: rig.projection.workspaces) == [Self.helperID: Self.leadID])
        let request = try #require(await table.requests.first)
        #expect(request.pids == [String(Self.leadPID), String(Self.helperPID)])
        #expect(request.valuesOf == ["HEELER_LEAD"])
        #expect(!request.readsOpenFiles && request.descendantsOf == nil)
    }

    @Test func eachAgentProcessIsReadOnceAndNotAgainOnLaterInventories() async throws {
        let table = ScriptedProcessTable()
        await table.add(Self.process(Self.leadPID, lead: nil))
        await table.add(Self.process(Self.helperPID, lead: Self.leadID))
        let rig = await rig(Self.world(), table: table)
        defer { rig.projection.end() }
        try await ready(rig)
        try await waitUntil("the declared lead") { helperLead(rig) == .declared(Self.leadID) }

        try await settle(rig, title: "one")
        try await settle(rig, title: "two")

        #expect(await table.requests.count == 1)
        #expect(helperLead(rig) == .declared(Self.leadID))
    }

    @Test func aHelperWithoutTheVariableStaysOnPositionAndMarker() async throws {
        let table = ScriptedProcessTable()
        await table.add(Self.process(Self.leadPID, lead: nil))
        await table.add(Self.process(Self.helperPID, lead: nil))
        let rig = await rig(Self.world(helperLabel: "└ task"), table: table)
        defer { rig.projection.end() }
        try await ready(rig)
        try await waitUntil("the read") { await table.requests.count == 1 }
        try await settle(rig, title: "after")

        #expect(helperLead(rig) == .listedBefore)
        let ordered = rig.projection.workspaces.sorted { $0.order < $1.order }
        #expect(WorkspaceHelperGrouping.leads(in: ordered) == [Self.helperID: Self.leadID])
    }

    @Test func aHelperWithoutTheVariableOrMarkerIsNotLinked() async throws {
        let table = ScriptedProcessTable()
        await table.add(Self.process(Self.leadPID, lead: nil))
        await table.add(Self.process(Self.helperPID, lead: nil))
        let rig = await rig(Self.world(), table: table)
        defer { rig.projection.end() }
        try await ready(rig)
        try await waitUntil("the read") { await table.requests.count == 1 }
        try await settle(rig, title: "after")

        #expect(WorkspaceHelperGrouping.leads(in: rig.projection.workspaces.sorted { $0.order < $1.order }).isEmpty)
    }

    @Test func aFailedReadFailsClosedToPositionAndIsRetriedOnlyUpToTheLimit() async throws {
        let table = ScriptedProcessTable()
        await table.add(Self.process(Self.leadPID, lead: nil))
        await table.add(Self.process(Self.helperPID, lead: Self.leadID))
        await table.setFailure(.timedOut)
        let rig = await rig(Self.world(helperLabel: "└ task"), table: table)
        defer { rig.projection.end() }
        try await ready(rig)
        try await waitUntil("the first attempt") { await table.requests.count == 1 }

        #expect(helperLead(rig) == .listedBefore)
        var round = 0
        while await table.requests.count < RexLeadEnvironment.attemptLimit, round < 20 {
            round += 1
            try await settle(rig, title: "round \(round)")
        }
        try await settle(rig, title: "after the limit")
        try await settle(rig, title: "once more")
        #expect(await table.requests.count == RexLeadEnvironment.attemptLimit)
        #expect(helperLead(rig) == .listedBefore)

        await table.setFailure(nil)
        try await settle(rig, title: "still limited")
        #expect(await table.requests.count == RexLeadEnvironment.attemptLimit)
        #expect(helperLead(rig) == .listedBefore)
    }

    @Test func aLeadThatIsNotOnTheHostLeavesTheHelperUnlinked() async throws {
        let table = ScriptedProcessTable()
        await table.add(Self.process(Self.leadPID, lead: nil))
        await table.add(Self.process(Self.helperPID, lead: "session:closed"))
        let rig = await rig(Self.world(helperLabel: "└ task"), table: table)
        defer { rig.projection.end() }
        try await ready(rig)

        try await waitUntil("the declared lead") { helperLead(rig) == .declared("session:closed") }

        #expect(WorkspaceHelperGrouping.leads(in: rig.projection.workspaces.sorted { $0.order < $1.order }).isEmpty)
    }

    @Test func aWindowsHostIsNotAskedAndKeepsPosition() async throws {
        let table = ScriptedProcessTable()
        await table.add(Self.process(Self.helperPID, lead: Self.leadID))
        let rig = await rig(Self.world(helperLabel: "└ task", platform: "windows_x86_64"), table: table)
        defer { rig.projection.end() }
        try await ready(rig)
        try await settle(rig, title: "after")

        #expect(await table.requests.isEmpty)
        #expect(helperLead(rig) == .listedBefore)
        let ordered = rig.projection.workspaces.sorted { $0.order < $1.order }
        #expect(WorkspaceHelperGrouping.leads(in: ordered) == [Self.helperID: Self.leadID])
    }
}

@Suite("Rex lead environment")
struct RexLeadEnvironmentTests {
    private static func candidate(_ pane: String, _ pid: Int, session: String = "s") -> RexLeadEnvironment.Candidate {
        .init(paneID: pane, sessionID: session, processID: pid)
    }

    private static func facts(_ variable: HostProcessReader.Variable) -> HostProcessReader.Facts {
        HostProcessReader.Facts(variables: [RexLeadEnvironment.variableName: variable])
    }

    @Test(arguments: [
        ("session:abc", "session:abc"), ("x", "x"), ("", nil), ("a\nb", nil), ("a\u{0}b", nil),
        (String(repeating: "x", count: 256), String(repeating: "x", count: 256)),
        (String(repeating: "x", count: 257), nil),
    ] as [(String, String?)])
    func aValueIsTakenAsALeadOnlyWhenItIsShortAndPlain(value: String, expected: String?) {
        #expect(RexLeadEnvironment.lead(fromValue: value) == expected)
    }

    @Test func anAnswerIsKeptPerProcessAndAskedForOnce() {
        var environment = RexLeadEnvironment()
        let candidates = [Self.candidate("p1", 11), Self.candidate("p2", 12)]
        #expect(environment.pending(candidates) == candidates)

        environment.record(
            candidates, facts: ["11": Self.facts(.value("lead")), "12": Self.facts(.unset)])

        #expect(environment.pending(candidates).isEmpty)
        #expect(environment.leads(among: candidates) == ["s": "lead"])
        #expect(environment.pending([Self.candidate("p1", 99)]).count == 1)
        #expect(environment.leads(among: [Self.candidate("p1", 99)]).isEmpty)
    }

    @Test func anEnvironmentTheHostWithholdsAnswersNoLeadAndIsNotAskedAgain() {
        var environment = RexLeadEnvironment()
        let candidates = [Self.candidate("p1", 11), Self.candidate("p2", 12)]

        environment.record(candidates, facts: ["11": Self.facts(.unavailable), "12": Self.facts(.unavailable)])

        #expect(environment.pending(candidates).isEmpty)
        #expect(environment.leads(among: candidates).isEmpty)
    }

    @Test func aProcessTheAnswerLeavesOutCountsAsAFailedReadAndIsAskedAgainUntilTheLimit() {
        var environment = RexLeadEnvironment()
        let candidates = [Self.candidate("p1", 11), Self.candidate("p2", 12)]

        environment.record(candidates, facts: [:])
        #expect(environment.pending(candidates) == candidates)

        environment.record(candidates, facts: ["11": Self.facts(.value("lead"))])
        #expect(environment.pending(candidates) == [candidates[1]])
        #expect(environment.leads(among: candidates) == ["s": "lead"])

        environment.record([candidates[1]], facts: [:])
        #expect(environment.pending(candidates).isEmpty)
    }

    @Test func aFailedReadIsAskedAgainUntilTheLimit() {
        var environment = RexLeadEnvironment()
        let candidates = [Self.candidate("p1", 11)]
        for _ in 0..<RexLeadEnvironment.attemptLimit {
            #expect(environment.pending(candidates) == candidates)
            environment.record(candidates, facts: nil)
        }
        #expect(environment.pending(candidates).isEmpty)
        #expect(environment.leads(among: candidates).isEmpty)
    }

    @Test func theFirstLeadInListedOrderWinsPerSession() {
        var environment = RexLeadEnvironment()
        let candidates = [Self.candidate("p1", 11), Self.candidate("p2", 12), Self.candidate("p3", 13, session: "t")]
        environment.record(
            candidates,
            facts: [
                "11": Self.facts(.unset), "12": Self.facts(.value("b")), "13": Self.facts(.value("c")),
            ])
        #expect(environment.leads(among: candidates) == ["s": "b", "t": "c"])
    }

    @Test func aBatchIsBoundedAndAPaneThatLeftIsForgotten() {
        var environment = RexLeadEnvironment()
        let many = (1...(HostProcessReader.processCap + 5)).map { Self.candidate("p\($0)", $0) }
        #expect(environment.pending(many).count == HostProcessReader.processCap)

        environment.record(
            [many[0]], facts: [String(many[0].processID): Self.facts(.value("lead"))])
        #expect(environment.leads(among: many) == ["s": "lead"])
        environment.retain(Array(many.dropFirst()))
        #expect(environment.leads(among: many).isEmpty)
        environment.forgetAll()
        #expect(environment.pending(many).count == HostProcessReader.processCap)
    }
}
