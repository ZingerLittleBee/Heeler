import Foundation
import Synchronization
import Testing

import HeelerCore
import HeelerChatCore
import HeelerTransport
import HeelerDomain
import HeelerCoreTestSupport
import HeelerTransportTestSupport
import HeelerDomainTestSupport
import HeelerExtensionCore

private final class ManualLeadClock: Sendable {
    private let current = Mutex(ContinuousClock.now)

    var clock: BlockedCardClock {
        BlockedCardClock(now: { self.current.withLock { $0 } }, sleep: { try await Task.sleep(for: $0) })
    }

    func advance(_ duration: Duration) {
        current.withLock { $0 = $0 + duration }
    }
}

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

    private static func session(
        _ id: String, label: String, pid: Int, block: String, windowLabel: String = "main", blockLabel: String = "shell"
    ) -> FakeRexWorld.Session {
        var agent = FakeRexWorld.Block.running(block, program: "claude")
        agent.directory = "/home/dev/app"
        agent.processID = pid
        agent.label = blockLabel
        return FakeRexWorld.Session(
            id: id, label: label, activeWindowID: "window:\(block)",
            windows: [
                FakeRexWorld.Window(
                    id: "window:\(block)", label: windowLabel,
                    layers: [FakeRexWorld.Layer(layout: .block(agent.id), blocks: [agent])])
            ])
    }

    private static func world(
        helperLabel: String = "task", platform: String = "linux_x86_64", helperWindow: String = "main",
        helperBlock: String = "shell"
    ) -> FakeRexWorld {
        FakeRexWorld(
            sessions: [
                session(leadID, label: "alpha", pid: leadPID, block: "block:lead"),
                session(
                    helperID, label: helperLabel, pid: helperPID, block: "block:helper", windowLabel: helperWindow,
                    blockLabel: helperBlock),
            ], platform: platform)
    }

    private static func marker(_ lead: String) -> String { "heeler-lead=\(lead)" }

    private static func process(_ pid: Int, lead: String?) -> ScriptedProcessTable.Process {
        .init(
            pid: pid, name: "claude", start: start,
            environment: ["HOME": "/home/dev"].merging(lead.map { ["HEELER_LEAD": $0] } ?? [:]) { first, _ in first })
    }

    private func rig(
        _ world: FakeRexWorld, table: ScriptedProcessTable, clock: ManualLeadClock = ManualLeadClock()
    ) async -> Rig {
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
            host: host, session: session, memory: HerdrCoreHostMemory(), pins: PinnedAgentsStore(),
            sendClock: clock.clock, onChange: {})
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

    private func readPIDs(_ table: ScriptedProcessTable) async -> [String] {
        await table.requests.flatMap(\.pids).sorted()
    }

    private func helperReads(_ table: ScriptedProcessTable) async -> Int {
        await table.requests.filter { $0.pids.contains(String(Self.helperPID)) }.count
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
        try await waitUntil("both processes read") { await readPIDs(table).count >= 2 }
        #expect(await readPIDs(table) == [String(Self.leadPID), String(Self.helperPID)])
        let requests = await table.requests
        #expect(requests.allSatisfy { $0.valuesOf == ["HEELER_LEAD"] && !$0.readsOpenFiles && $0.descendantsOf == nil })
    }

    @Test func eachAgentProcessIsReadOnceAndNotAgainOnLaterInventories() async throws {
        let table = ScriptedProcessTable()
        await table.add(Self.process(Self.leadPID, lead: nil))
        await table.add(Self.process(Self.helperPID, lead: Self.leadID))
        let rig = await rig(Self.world(), table: table)
        defer { rig.projection.end() }
        try await ready(rig)
        try await waitUntil("the declared lead") { helperLead(rig) == .declared(Self.leadID) }
        try await waitUntil("both processes read") { await readPIDs(table).count >= 2 }

        try await settle(rig, title: "one")
        try await settle(rig, title: "two")

        #expect(await readPIDs(table) == [String(Self.leadPID), String(Self.helperPID)])
        #expect(helperLead(rig) == .declared(Self.leadID))
    }

    @Test func aHelperWithoutTheVariableStaysOnPositionAndMarker() async throws {
        let table = ScriptedProcessTable()
        await table.add(Self.process(Self.leadPID, lead: nil))
        await table.add(Self.process(Self.helperPID, lead: nil))
        let rig = await rig(Self.world(helperLabel: "└ task"), table: table)
        defer { rig.projection.end() }
        try await ready(rig)
        try await waitUntil("both processes read") { await readPIDs(table).count >= 2 }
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
        try await waitUntil("both processes read") { await readPIDs(table).count >= 2 }
        try await settle(rig, title: "after")

        #expect(WorkspaceHelperGrouping.leads(in: rig.projection.workspaces.sorted { $0.order < $1.order }).isEmpty)
    }

    private func settleUntilRead(_ rig: Rig, table: ScriptedProcessTable, count: Int) async throws {
        var round = 0
        while await helperReads(table) < count, round < 20 {
            round += 1
            try await settle(rig, title: UUID().uuidString)
        }
        try await settle(rig, title: UUID().uuidString)
        #expect(await helperReads(table) == count)
    }

    @Test func aFailedReadFailsClosedToPositionAndIsRetriedOnlyAfterItsDelayAndUpToTheLimit() async throws {
        let table = ScriptedProcessTable()
        await table.add(Self.process(Self.leadPID, lead: nil))
        await table.add(Self.process(Self.helperPID, lead: Self.leadID))
        await table.setFailure(.timedOut)
        let clock = ManualLeadClock()
        let rig = await rig(Self.world(helperLabel: "└ task"), table: table, clock: clock)
        defer { rig.projection.end() }
        try await ready(rig)

        #expect(helperLead(rig) == .listedBefore)
        for _ in 0..<3 { try await settleUntilRead(rig, table: table, count: 1) }

        for (index, delay) in RexLeadEnvironment.retryDelays.enumerated() {
            clock.advance(delay - .milliseconds(1))
            try await settleUntilRead(rig, table: table, count: index + 1)
            clock.advance(.milliseconds(1))
            try await settleUntilRead(rig, table: table, count: index + 2)
            #expect(helperLead(rig) == .listedBefore)
        }

        clock.advance(.seconds(3600))
        try await settleUntilRead(rig, table: table, count: RexLeadEnvironment.attemptLimit)
        await table.setFailure(nil)
        try await settleUntilRead(rig, table: table, count: RexLeadEnvironment.attemptLimit)
        #expect(helperLead(rig) == .listedBefore)
    }

    @Test func anEmptyAnswerIsAskedOnceAtATimeAndTheLeadIsFoundWhenTheRetryIsDue() async throws {
        let table = ScriptedProcessTable()
        await table.add(Self.process(Self.leadPID, lead: nil))
        await table.add(Self.process(Self.helperPID, lead: Self.leadID))
        await table.setAnswersEmpty(true)
        let clock = ManualLeadClock()
        let rig = await rig(Self.world(helperLabel: "└ task"), table: table, clock: clock)
        defer { rig.projection.end() }
        try await ready(rig)

        for _ in 0..<3 { try await settleUntilRead(rig, table: table, count: 1) }
        #expect(helperLead(rig) == .listedBefore)

        await table.setAnswersEmpty(false)
        try await settleUntilRead(rig, table: table, count: 1)
        clock.advance(RexLeadEnvironment.retryDelays[0])
        try await settleUntilRead(rig, table: table, count: 2)
        try await waitUntil("the declared lead") { helperLead(rig) == .declared(Self.leadID) }
        try await settleUntilRead(rig, table: table, count: 2)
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

    private func relabelHelperWindow(_ world: FakeRexWorld, _ rig: Rig, to label: String) async {
        world.update { $0[1].windows[0].label = label }
        await rig.server.push(
            "window_label_changed", ["window_id": "window:block:helper", "label": .string(label)],
            session: Self.helperID)
    }

    private func helperPIDsRead(_ table: ScriptedProcessTable) async -> Bool {
        await table.requests.contains { $0.pids.contains(String(Self.helperPID)) }
    }

    @Test func aWindowMarkerLinksAHelperWhoseEnvironmentTheHostWithholdsAndItsProcessIsNotRead() async throws {
        let table = ScriptedProcessTable()
        await table.add(Self.process(Self.leadPID, lead: nil))
        let rig = await rig(Self.world(helperWindow: Self.marker(Self.leadID)), table: table)
        defer { rig.projection.end() }
        try await ready(rig)

        try await waitUntil("the marked lead") { helperLead(rig) == .declared(Self.leadID) }
        try await waitUntil("the read") { await table.requests.count == 1 }
        try await settle(rig, title: "after")

        #expect(WorkspaceHelperGrouping.leads(in: rig.projection.workspaces) == [Self.helperID: Self.leadID])
        #expect(await table.requests.map(\.pids) == [[String(Self.leadPID)]])
        #expect(!(await helperPIDsRead(table)))
    }

    @Test func aBlockMarkerLinksAHelperWhoseEnvironmentTheHostWithholds() async throws {
        let table = ScriptedProcessTable()
        await table.add(Self.process(Self.leadPID, lead: nil))
        let rig = await rig(Self.world(helperBlock: Self.marker(Self.leadID)), table: table)
        defer { rig.projection.end() }
        try await ready(rig)

        try await waitUntil("the marked lead") { helperLead(rig) == .declared(Self.leadID) }
        try await waitUntil("the read") { await table.requests.count == 1 }

        #expect(WorkspaceHelperGrouping.leads(in: rig.projection.workspaces) == [Self.helperID: Self.leadID])
        #expect(!(await helperPIDsRead(table)))
    }

    @Test func theBlockMarkerWinsOverTheWindowMarkerWhenTheyDisagree() async throws {
        let table = ScriptedProcessTable()
        await table.add(Self.process(Self.leadPID, lead: nil))
        let rig = await rig(
            Self.world(helperWindow: Self.marker("session:window"), helperBlock: Self.marker(Self.leadID)),
            table: table)
        defer { rig.projection.end() }
        try await ready(rig)

        try await waitUntil("the block's lead") { helperLead(rig) == .declared(Self.leadID) }
    }

    @Test func aMarkerOutranksTheVariableAndTheVariableIsNotRead() async throws {
        let table = ScriptedProcessTable()
        await table.add(Self.process(Self.leadPID, lead: nil))
        await table.add(Self.process(Self.helperPID, lead: "session:from-variable"))
        let rig = await rig(Self.world(helperWindow: Self.marker(Self.leadID)), table: table)
        defer { rig.projection.end() }
        try await ready(rig)
        try await waitUntil("the read") { await table.requests.count == 1 }
        try await settle(rig, title: "after")

        #expect(helperLead(rig) == .declared(Self.leadID))
        #expect(!(await helperPIDsRead(table)))
    }

    @Test func aRenameThatRemovesTheMarkerFallsBackToTheVariable() async throws {
        let table = ScriptedProcessTable()
        await table.add(Self.process(Self.leadPID, lead: nil))
        await table.add(Self.process(Self.helperPID, lead: "session:from-variable"))
        let world = Self.world(helperLabel: "└ task", helperWindow: Self.marker(Self.leadID))
        let rig = await rig(world, table: table)
        defer { rig.projection.end() }
        try await ready(rig)
        try await waitUntil("the marked lead") { helperLead(rig) == .declared(Self.leadID) }

        await relabelHelperWindow(world, rig, to: "renamed")

        try await waitUntil("the variable's lead") { helperLead(rig) == .declared("session:from-variable") }
    }

    @Test func aRenameThatRemovesTheMarkerFallsBackToPositionWhenThereIsNoVariable() async throws {
        let table = ScriptedProcessTable()
        await table.add(Self.process(Self.leadPID, lead: nil))
        await table.add(Self.process(Self.helperPID, lead: nil))
        let world = Self.world(helperLabel: "└ task", helperWindow: Self.marker(Self.leadID))
        let rig = await rig(world, table: table)
        defer { rig.projection.end() }
        try await ready(rig)
        try await waitUntil("the marked lead") { helperLead(rig) == .declared(Self.leadID) }

        await relabelHelperWindow(world, rig, to: "renamed")

        try await waitUntil("position") { helperLead(rig) == .listedBefore }
        let ordered = rig.projection.workspaces.sorted { $0.order < $1.order }
        #expect(WorkspaceHelperGrouping.leads(in: ordered) == [Self.helperID: Self.leadID])
    }

    @Test func aMarkerAddedLaterLinksTheHelperWithoutAReconnect() async throws {
        let table = ScriptedProcessTable()
        await table.add(Self.process(Self.leadPID, lead: nil))
        let world = Self.world(helperLabel: "└ task")
        let rig = await rig(world, table: table)
        defer { rig.projection.end() }
        try await ready(rig)
        try await waitUntil("both processes read") { await readPIDs(table).count >= 2 }
        #expect(helperLead(rig) == .listedBefore)

        await relabelHelperWindow(world, rig, to: Self.marker(Self.leadID))

        try await waitUntil("the marked lead") { helperLead(rig) == .declared(Self.leadID) }
    }

    @Test(arguments: [
        "heeler-lead=", "heeler-lead=   ", "heeler-lead=session: lead", "heeler-lead=session:lead extra",
        "heeler-lead=a\u{1}b", "Heeler-Lead=session:lead", "my heeler-lead=session:lead", "heeler-lead",
        "heeler-lead=" + String(repeating: "x", count: 257),
    ])
    func aMarkerWithAnInvalidValueIsIgnoredAndTheHelperKeepsPosition(label: String) async throws {
        let table = ScriptedProcessTable()
        await table.add(Self.process(Self.leadPID, lead: nil))
        let rig = await rig(Self.world(helperLabel: "└ task", helperWindow: label), table: table)
        defer { rig.projection.end() }
        try await ready(rig)
        try await waitUntil("both processes read") { await readPIDs(table).count >= 2 }
        try await settle(rig, title: "after")

        #expect(helperLead(rig) == .listedBefore)
        #expect(await helperPIDsRead(table))
    }

    @Test(arguments: ["heeler-lead=session:lead\n", "  heeler-lead=session:lead  ", "\theeler-lead=session:lead\r\n"])
    func aMarkerIsReadAroundItsSurroundingWhitespace(label: String) async throws {
        let table = ScriptedProcessTable()
        await table.add(Self.process(Self.leadPID, lead: nil))
        let rig = await rig(Self.world(helperWindow: label), table: table)
        defer { rig.projection.end() }
        try await ready(rig)

        try await waitUntil("the marked lead") { helperLead(rig) == .declared(Self.leadID) }
    }

    @Test func aMarkerNamingAnotherServersSessionLeavesTheHelperUnlinked() async throws {
        let table = ScriptedProcessTable()
        await table.add(Self.process(Self.leadPID, lead: nil))
        let rig = await rig(Self.world(helperLabel: "└ task", helperWindow: Self.marker("session:elsewhere")), table: table)
        defer { rig.projection.end() }
        try await ready(rig)

        try await waitUntil("the marked lead") { helperLead(rig) == .declared("session:elsewhere") }

        #expect(WorkspaceHelperGrouping.leads(in: rig.projection.workspaces.sorted { $0.order < $1.order }).isEmpty)
    }

    @Test func aMarkerNamingTheHelperItselfLeavesItUnlinked() async throws {
        let table = ScriptedProcessTable()
        await table.add(Self.process(Self.leadPID, lead: nil))
        let rig = await rig(Self.world(helperLabel: "└ task", helperWindow: Self.marker(Self.helperID)), table: table)
        defer { rig.projection.end() }
        try await ready(rig)

        try await waitUntil("the marked lead") { helperLead(rig) == .declared(Self.helperID) }

        #expect(WorkspaceHelperGrouping.leads(in: rig.projection.workspaces.sorted { $0.order < $1.order }).isEmpty)
    }

    @Test func aWindowsHostLinksAHelperByItsMarkerAndMakesNoProcessRead() async throws {
        let table = ScriptedProcessTable()
        let rig = await rig(
            Self.world(platform: "windows_x86_64", helperWindow: Self.marker(Self.leadID)), table: table)
        defer { rig.projection.end() }
        try await ready(rig)
        try await settle(rig, title: "after")

        try await waitUntil("the marked lead") { helperLead(rig) == .declared(Self.leadID) }
        #expect(WorkspaceHelperGrouping.leads(in: rig.projection.workspaces) == [Self.helperID: Self.leadID])
        #expect(await table.requests.isEmpty)
    }

    @Test func nothingButTheLeadVariableIsAskedForAndOnlyTheLeadIdIsKept() async throws {
        let table = ScriptedProcessTable()
        let secret = "sk-secret-value"
        var lead = Self.process(Self.leadPID, lead: nil)
        lead.environment["OPENAI_API_KEY"] = secret
        await table.add(lead)
        let rig = await rig(
            Self.world(helperWindow: Self.marker(Self.leadID), helperBlock: "notes for later"), table: table)
        defer { rig.projection.end() }
        try await ready(rig)
        try await waitUntil("the marked lead") { helperLead(rig) == .declared(Self.leadID) }
        try await waitUntil("the read") { await table.requests.count == 1 }

        for request in await table.requests {
            #expect(request.valuesOf == ["HEELER_LEAD"])
            #expect(request.namesOf.isEmpty && !request.readsOpenFiles && !request.readsArguments)
            #expect(request.descendantsOf == nil)
        }
        #expect(!String(describing: rig.projection.workspaces).contains(secret))
        #expect(!String(describing: rig.projection.workspaces).contains(RexLeadMarker.prefix))
    }

    @Test func theMarkerIsNotShownAsAnAgentOrTerminalName() async throws {
        let table = ScriptedProcessTable()
        await table.add(Self.process(Self.leadPID, lead: nil))
        let rig = await rig(
            Self.world(helperWindow: Self.marker(Self.leadID), helperBlock: Self.marker(Self.leadID)), table: table)
        defer { rig.projection.end() }
        try await ready(rig)
        try await waitUntil("the marked lead") { helperLead(rig) == .declared(Self.leadID) }

        let shown = String(describing: rig.projection.agentsByPane) + String(describing: rig.projection.terminalsByPane)
            + String(describing: rig.projection.workspaces)
        #expect(!shown.contains(RexLeadMarker.prefix))
    }
}

@Suite("Rex lead marker")
struct RexLeadMarkerTests {
    @Test(arguments: [
        ("heeler-lead=session:abc", "session:abc"), ("heeler-lead=x", "x"), (" heeler-lead=x\n", "x"),
        ("heeler-lead=", nil), ("heeler-lead=a b", nil), ("heeler-lead=a\nb", nil), ("heeler-lead=a\u{0}b", nil),
        ("heeler-lead= x", nil), ("x heeler-lead=y", nil), ("HEELER-LEAD=y", nil), ("heeler_lead=y", nil), ("", nil),
        ("heeler-lead=" + String(repeating: "x", count: 256), String(repeating: "x", count: 256)),
        ("heeler-lead=" + String(repeating: "x", count: 257), nil),
    ] as [(String, String?)])
    func aLabelNamesALeadOnlyWhenItIsTheMarkerWithAShortPlainValue(label: String, expected: String?) {
        #expect(RexLeadMarker.lead(inLabel: label) == expected)
    }

    @Test func aMissingLabelNamesNoLeadAndShowsNothing() {
        #expect(RexLeadMarker.lead(inLabel: nil) == nil)
        #expect(RexLeadMarker.displayLabel(nil) == nil)
    }

    @Test(arguments: ["heeler-lead=session:abc", "heeler-lead=", "  heeler-lead=a b\n"])
    func aMarkerLabelIsNotShownEvenWhenItsValueIsNotUsable(label: String) {
        #expect(RexLeadMarker.displayLabel(label) == nil)
    }

    @Test(arguments: ["notes", "my heeler-lead=x", "Window", "└ helper"])
    func anyOtherLabelIsShownAsItIs(label: String) {
        #expect(RexLeadMarker.displayLabel(label) == label)
    }

    private static func terminal(_ id: String, label: String? = nil) -> RexInventory.Terminal {
        RexInventory.Terminal(blockID: id, label: label, details: RexTerminalDetails())
    }

    @Test func theTerminalsOwnMarkerOutranksItsWindowsAndTheFirstMarkedTerminalInRexOrderWins() {
        let inventory = RexInventory(sessions: [
            RexInventory.Session(
                id: "s1", label: "one",
                windows: [
                    RexInventory.Window(
                        id: "w1", label: "heeler-lead=window-lead",
                        terminals: [Self.terminal("b1", label: "heeler-lead=block-lead"), Self.terminal("b2")]),
                    RexInventory.Window(
                        id: "w2", label: "heeler-lead=later", terminals: [Self.terminal("b3", label: "heeler-lead=later")]),
                ], detached: []),
            RexInventory.Session(
                id: "s2", label: "two",
                windows: [
                    RexInventory.Window(id: "w3", label: "notes", terminals: [Self.terminal("b4")]),
                    RexInventory.Window(
                        id: "w4", label: "heeler-lead=window-lead", terminals: [Self.terminal("b5", label: "heeler-lead=")]),
                ], detached: [Self.terminal("b6", label: "heeler-lead=detached")]),
            RexInventory.Session(
                id: "s3", label: "three", windows: [], detached: [Self.terminal("b7", label: "heeler-lead=detached")]),
            RexInventory.Session(
                id: "s4", label: "four", windows: [RexInventory.Window(id: "w5", terminals: [Self.terminal("b8")])],
                detached: []),
        ])

        #expect(
            RexLeadMarker.leads(in: inventory) == ["s1": "block-lead", "s2": "window-lead", "s3": "detached"])
    }

    @Test func theMarkerIsLeftOutOfTheTabAndPaneNamesTheConsoleShows() {
        var details = RexTerminalDetails(program: "claude", processID: 7, argv0: "claude")
        details.title = "working"
        let inventory = RexInventory(sessions: [
            RexInventory.Session(
                id: "s1", label: "one",
                windows: [
                    RexInventory.Window(
                        id: "w1", label: "heeler-lead=lead",
                        terminals: [
                            RexInventory.Terminal(blockID: "b1", label: "heeler-lead=lead", details: details),
                            RexInventory.Terminal(blockID: "b2", label: "notes", details: details),
                        ])
                ], detached: [])
        ])

        let snapshot = RexOrganization.build(inventory)

        #expect(snapshot.tabs.map(\.label) == [""])
        #expect(snapshot.panes.map(\.label) == [nil, "notes"])
        #expect(snapshot.agents.map(\.name) == [nil, "notes"])
    }
}

@Suite("Rex lead environment")
struct RexLeadEnvironmentTests {
    private static let origin = ContinuousClock.now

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
        #expect(environment.pending(candidates, now: Self.origin) == candidates)

        environment.record(
            candidates, facts: ["11": Self.facts(.value("lead")), "12": Self.facts(.unset)], now: Self.origin)

        #expect(environment.pending(candidates, now: Self.origin).isEmpty)
        #expect(environment.leads(among: candidates) == ["s": "lead"])
        #expect(environment.pending([Self.candidate("p1", 99)], now: Self.origin).count == 1)
        #expect(environment.leads(among: [Self.candidate("p1", 99)]).isEmpty)
    }

    @Test func anEnvironmentTheHostWithholdsAnswersNoLeadAndIsNotAskedAgain() {
        var environment = RexLeadEnvironment()
        let candidates = [Self.candidate("p1", 11), Self.candidate("p2", 12)]

        environment.record(
            candidates, facts: ["11": Self.facts(.unavailable), "12": Self.facts(.unavailable)], now: Self.origin)

        #expect(environment.pending(candidates, now: Self.origin).isEmpty)
        #expect(environment.leads(among: candidates).isEmpty)
    }

    @Test func aProcessTheAnswerLeavesOutCountsAsAFailedReadAndIsAskedAgainWhenItsDelayIsDue() {
        var environment = RexLeadEnvironment()
        let candidates = [Self.candidate("p1", 11), Self.candidate("p2", 12)]
        let delay = RexLeadEnvironment.retryDelays[0]

        let firstFailed = environment.record(candidates, facts: [:], now: Self.origin)
        #expect(firstFailed)
        #expect(environment.pending(candidates, now: Self.origin).isEmpty)
        #expect(environment.pending(candidates, now: Self.origin + delay - .milliseconds(1)).isEmpty)
        #expect(environment.pending(candidates, now: Self.origin + delay) == candidates)

        let second = Self.origin + delay
        let secondFailed = environment.record(candidates, facts: ["11": Self.facts(.value("lead"))], now: second)
        #expect(secondFailed)
        #expect(environment.pending(candidates, now: second + RexLeadEnvironment.retryDelays[1]) == [candidates[1]])
        #expect(environment.leads(among: candidates) == ["s": "lead"])
    }

    @Test func anAnswerThatNamesEveryProcessIsNotAFailure() {
        var environment = RexLeadEnvironment()
        let candidates = [Self.candidate("p1", 11)]

        let failed = environment.record(candidates, facts: ["11": Self.facts(.unset)], now: Self.origin)
        #expect(!failed)
    }

    @Test func aFailedReadWaitsLongerAfterEachFailureAndStopsAtTheLimit() {
        var environment = RexLeadEnvironment()
        let candidates = [Self.candidate("p1", 11)]
        var now = Self.origin
        for delay in RexLeadEnvironment.retryDelays {
            #expect(environment.pending(candidates, now: now) == candidates)
            environment.record(candidates, facts: nil, now: now)
            #expect(environment.pending(candidates, now: now + delay - .milliseconds(1)).isEmpty)
            now = now + delay
        }
        #expect(environment.pending(candidates, now: now) == candidates)
        environment.record(candidates, facts: nil, now: now)
        #expect(environment.pending(candidates, now: now + .seconds(86_400)).isEmpty)
        #expect(environment.leads(among: candidates).isEmpty)
    }

    @Test func aNewProcessIsAskedAtOnceEvenWhileTheOldOneWaitsForItsRetry() {
        var environment = RexLeadEnvironment()
        environment.record([Self.candidate("p1", 11)], facts: nil, now: Self.origin)

        #expect(environment.pending([Self.candidate("p1", 12)], now: Self.origin).count == 1)
    }

    @Test func theFirstLeadInListedOrderWinsPerSession() {
        var environment = RexLeadEnvironment()
        let candidates = [Self.candidate("p1", 11), Self.candidate("p2", 12), Self.candidate("p3", 13, session: "t")]
        environment.record(
            candidates,
            facts: [
                "11": Self.facts(.unset), "12": Self.facts(.value("b")), "13": Self.facts(.value("c")),
            ], now: Self.origin)
        #expect(environment.leads(among: candidates) == ["s": "b", "t": "c"])
    }

    @Test func aBatchIsBoundedAndAPaneThatLeftIsForgotten() {
        var environment = RexLeadEnvironment()
        let many = (1...(HostProcessReader.processCap + 5)).map { Self.candidate("p\($0)", $0) }
        #expect(environment.pending(many, now: Self.origin).count == HostProcessReader.processCap)

        environment.record(
            [many[0]], facts: [String(many[0].processID): Self.facts(.value("lead"))], now: Self.origin)
        #expect(environment.leads(among: many) == ["s": "lead"])
        environment.retain(Array(many.dropFirst()))
        #expect(environment.leads(among: many).isEmpty)
        environment.forgetAll()
        #expect(environment.pending(many, now: Self.origin).count == HostProcessReader.processCap)
    }
}
