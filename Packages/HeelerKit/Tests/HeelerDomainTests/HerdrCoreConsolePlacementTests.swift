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

/// Desktop spaces and tabs in the Console, through `ConsoleStore` over the
/// scripted core transport. Placement follows `doc` and `labels` events without
/// a re-list, and nothing here may write the desktop app's document: the
/// transport fails any test that does.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct HerdrCoreConsolePlacementTests {
    private let host = Host(address: "box.example", username: "dev", serverKind: .herdrCore)

    private static func desktop(_ space: String, _ tab: String? = nil) -> [String: String] {
        var labels = ["herdr.space": space]
        if let tab { labels["herdr.tab"] = tab }
        return labels
    }

    private static func record(
        _ address: String, cwd: String = "/work/app", labels: [String: String] = [:],
        parent: String? = nil
    ) -> JSONValue {
        var fields: [String: JSONValue] = [
            "address": .string(address), "cwd": .string(cwd), "state": .string("live"),
            "argv": .array([.string("/bin/zsh")]), "cols": .number(80), "rows": .number(24),
            "pid": .number(7), "labels": .object(labels.mapValues(JSONValue.string)),
        ]
        if let parent { fields["parent"] = .string(parent) }
        return .object(fields)
    }

    private static func agentRecord(
        _ address: String, cwd: String, labels: [String: String] = [:]
    ) -> JSONValue {
        .object([
            "address": .string(address), "cwd": .string(cwd), "state": .string("live"),
            "argv": .array([.string("/bin/zsh")]), "cols": .number(80), "rows": .number(24),
            "pid": .number(7), "labels": .object(labels.mapValues(JSONValue.string)),
            "foreground": .object([
                "pid": .number(40), "name": .string("claude"), "argv": .array([.string("claude")]),
                "cwd": .string(cwd),
            ]),
            "status": .object(["state": .string("working"), "app": .string("claude-code")]),
        ])
    }

    private static func subscribeResult(sequence: Int = 1, _ terminals: [JSONValue]) -> JSONValue {
        .object([
            "seq": .number(Double(sequence)), "terminals": .array(terminals), "channel": .number(1),
        ])
    }

    private static func line(_ method: String, _ params: JSONValue) -> Data {
        (try? JSONEncoder().encode(JSONValue.object([
            "jsonrpc": .string("2.0"), "method": .string(method), "params": params,
        ]))) ?? Data()
    }

    private static func labelsEvent(
        sequence: Int, _ terminal: String, _ labels: [String: String]
    ) -> Data {
        line(
            "event",
            .object([
                "seq": .number(Double(sequence)), "type": .string("labels"),
                "terminal": .string(terminal),
                "data": .object(["labels": .object(labels.mapValues(JSONValue.string))]),
            ]))
    }

    private static func documentEvent(
        sequence: Int, name: String = "herdr-app", version: Int, machine: String? = nil
    ) -> Data {
        var params: [String: JSONValue] = [
            "seq": .number(Double(sequence)), "type": .string("doc"),
            "data": .object(["name": .string(name), "version": .number(Double(version))]),
        ]
        if let machine { params["machine"] = .string(machine) }
        return line("event", .object(params))
    }

    private static func createdEvent(sequence: Int, _ record: JSONValue) -> Data {
        line(
            "event",
            .object([
                "seq": .number(Double(sequence)), "type": .string("created"),
                "terminal": record["address"] ?? .null, "data": record,
            ]))
    }

    private static let twoSpaces = CoreDesktopJSON.document([
        CoreDesktopJSON.space("s2", name: "Zeta", tabs: [CoreDesktopJSON.tab("tb2", name: "logs")]),
        CoreDesktopJSON.space("s1", name: "Alpha", tabs: [CoreDesktopJSON.tab("tb1", name: "main")]),
    ])

    private func makeStore(
        _ transport: ScriptedCoreTransport, memory: HerdrCoreHostMemory = HerdrCoreHostMemory()
    ) -> ConsoleStore {
        ConsoleStore(
            makeSession: { _, subscriptions in
                EventsSession(
                    subscriptions: subscriptions,
                    connect: { throw TransportError.sshUnreachable(detail: "not a Herdr TUI Host") },
                    keepalive: nil)
            },
            makeCoreSession: { _ in
                HerdrCoreHostSession(connect: { transport }, keepalive: nil)
            },
            coreHostMemory: memory)
    }

    private func started(_ transport: ScriptedCoreTransport) async throws -> ConsoleStore {
        let store = makeStore(transport)
        store.setHosts([host])
        await store.resume()
        try await waitUntil("the first snapshot") { !store.hostsAwaitingSnapshot.contains(host.id) }
        return store
    }

    private func waitUntil(
        _ what: String, _ condition: @MainActor () async -> Bool,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        var budget = PollBudget(.seconds(15))
        while budget.hasTimeLeft {
            if await condition() { return }
            try await budget.nextPoll()
        }
        if await condition() { return }
        Issue.record("Timed out waiting for \(what)", sourceLocation: sourceLocation)
    }

    private func cards(_ store: ConsoleStore) -> [String] {
        TerminalListProjection(hosts: [host], console: store).workspaces()
            .map { "\($0.title): \($0.terminals.map(\.paneID).joined(separator: " "))" }
    }

    private func row(_ store: ConsoleStore, _ address: String) -> ConsoleTerminal? {
        store.terminals.first { $0.paneID == address }
    }

    #if DEBUG
    private static func statusEvent(
        _ state: String?, terminal: String = "t0", app: String = "claude-code"
    ) -> HerdrCoreEvent {
        .status(
            terminal: terminal,
            state.map {
                HerdrCoreTerminalStatus(state: $0, kind: nil, progress: nil, app: app, title: "", message: "")
            },
            records: [:], reported: true)
    }

    private func traceCounts(during update: () -> Void) -> [String: Int] {
        var counts: [String: Int] = [:]
        let previousObserver = PerfTrace.testCountObserver
        PerfTrace.testCountObserver = { name, count in
            previousObserver?(name, count)
            counts[name.description, default: 0] += count
        }
        defer { PerfTrace.testCountObserver = previousObserver }
        update()
        return counts
    }

    @Test func oneStatusChangeSkipsInventoryAndWidgetStatusMapRebuilds() async throws {
        let transport = ScriptedCoreTransport(subscribeResults: [
            Self.subscribeResult((0..<4).map { Self.agentRecord("t\($0)", cwd: "/work/app") })
        ])
        let store = try await started(transport)
        defer { store.setHosts([]) }
        let projection = try #require(store.coreProjection(on: host.id))
        try await waitUntil("checkout resolution") { !projection.isAwaitingCheckouts }
        store.flushRebuildForBench()
        let before = store.rebuildCountForTesting
        let counts = traceCounts {
            projection.applyEventForTesting(Self.statusEvent("blocked"))
            store.flushRebuildForBench()
        }

        #expect(store.rebuildCountForTesting - before == 1)
        #expect(store.agents.first { $0.agent.paneID == "t0" }?.agent.status == .blocked)
        #expect(row(store, "t0")?.pane.agentStatus == .blocked)
        #expect(counts["core.inventory.records", default: 0] == 0)
        #expect(counts["console.widget-status-map", default: 0] == 0)
    }

    @Test func singlePaneUpdatesMatchTheFullInventoryBuild() async throws {
        let transport = ScriptedCoreTransport(subscribeResults: [
            Self.subscribeResult([
                Self.agentRecord("t0", cwd: "/work/app"),
                Self.agentRecord("t1", cwd: "/work/app"),
                Self.record("shell", cwd: "/work/app", parent: "t0"),
            ])
        ])
        let store = try await started(transport)
        defer { store.setHosts([]) }
        let projection = try #require(store.coreProjection(on: host.id))
        try await waitUntil("checkout resolution") { !projection.isAwaitingCheckouts }
        let kind = try #require(projection.agentsByPane["t0"]?.agent.kind)
        let agentName = HerdrCoreOrganization.agentNameLabelValue(pid: 41, kind: kind, name: "Review")
        let updates: [(HerdrCoreEvent, AgentStatus)] = [
            (Self.statusEvent("done"), .done),
            (.turn(terminal: "t0", turn: 1, state: "done"), .done),
            (Self.statusEvent(nil), .unknown),
            (.foreground(terminal: "t0", HerdrCoreForeground(
                pid: 41, name: "claude", argv: ["claude"], cwd: "/work/app")), .unknown),
            (.labels(terminal: "t0", [HerdrCoreOrganization.agentNameLabel: agentName]), .unknown),
            (Self.statusEvent("working"), .working),
        ]
        let neighbor = projection.agentsByPane["t1"]
        for (event, status) in updates {
            let counts = traceCounts { projection.applyEventForTesting(event) }
            let agents = projection.agentsByPane
            let terminals = projection.terminalsByPane
            let explanations = projection.statusExplanations
            let workspaces = projection.workspaces
            #expect(agents["t0"]?.agent.status == status)
            #expect(terminals["t0"]?.pane.agentStatus == status)
            #expect(agents["t1"] == neighbor)
            #expect((explanations["t0"] != nil) == (status == .unknown))
            #expect(counts["core.inventory.records", default: 0] == 0)

            projection.rebuildRowsForTesting()
            #expect(projection.agentsByPane == agents)
            #expect(projection.terminalsByPane == terminals)
            #expect(projection.statusExplanations == explanations)
            #expect(projection.workspaces == workspaces)
        }
        #expect(projection.agentsByPane["t0"]?.agent.cwd == "/work/app")
        #expect(projection.terminalsByPane["t0"]?.gridColumns == 80)
    }

    @Test func aForegroundDirectoryChangeRebuildsAndLooksUpTheDesktopWorkspaceCheckout() async throws {
        let services = ScriptedCoreServices(checkouts: [
            "/work/app": HostCheckout(root: "/work/app", mainCheckout: "/work/app"),
            "/work/next/src": HostCheckout(root: "/work/next", mainCheckout: "/work/app", isLinkedWorktree: true),
        ])
        let transport = ScriptedCoreTransport(
            subscribeResults: [
                Self.subscribeResult([Self.agentRecord("t0", cwd: "/work/app", labels: Self.desktop("s1"))])
            ], services: services)
        let store = try await started(transport)
        defer { store.setHosts([]) }
        let projection = try #require(store.coreProjection(on: host.id))
        try await waitUntil("checkout resolution") { !projection.isAwaitingCheckouts }
        #expect(projection.workspaces.map(\.label) == ["app"])
        #expect(await services.checkoutCalls == [["/work/app"]])

        let foreground = HerdrCoreForeground(pid: 41, name: "claude", argv: ["claude"], cwd: "/work/next/src")
        let counts = traceCounts {
            projection.applyEventForTesting(.foreground(terminal: "t0", foreground))
        }
        #expect(counts["core.inventory.records", default: 0] > 0)
        try await waitUntil("the new checkout") {
            projection.agentsByPane["t0"]?.checkoutPath == "/work/next"
        }

        #expect(projection.workspaces.map(\.label) == ["next"])
        #expect(projection.agentsByPane["t0"]?.workspaceLabel == "next")
        #expect(projection.agentsByPane["t0"]?.isLinkedWorktree == true)
        #expect(await services.checkoutCalls == [["/work/app"], ["/work/next/src"]])

        let statusCounts = traceCounts { projection.applyEventForTesting(Self.statusEvent("blocked")) }
        #expect(statusCounts["core.inventory.records", default: 0] == 0)
        #expect(projection.agentsByPane["t0"]?.agent.status == .blocked)
    }

    @Test func aForegroundDirectoryChangeRebuildsADerivedWorkspaceWithItsOriginalCheckout() async throws {
        let services = ScriptedCoreServices(checkouts: [
            "/work/app": HostCheckout(root: "/work/app", mainCheckout: "/work/app"),
            "/work/next/src": HostCheckout(root: "/work/next", mainCheckout: "/work/next"),
        ])
        let transport = ScriptedCoreTransport(
            subscribeResults: [Self.subscribeResult([Self.agentRecord("t0", cwd: "/work/app")])],
            services: services)
        let store = try await started(transport)
        defer { store.setHosts([]) }
        let projection = try #require(store.coreProjection(on: host.id))
        try await waitUntil("the original checkout") {
            projection.agentsByPane["t0"]?.checkoutPath == "/work/app"
        }
        let workspaces = projection.workspaces

        let foreground = HerdrCoreForeground(pid: 41, name: "claude", argv: ["claude"], cwd: "/work/next/src")
        let counts = traceCounts {
            projection.applyEventForTesting(.foreground(terminal: "t0", foreground))
        }

        #expect(counts["core.inventory.records", default: 0] > 0)
        #expect(!projection.isAwaitingCheckouts)
        #expect(projection.agentsByPane["t0"]?.agent.cwd == "/work/next/src")
        #expect(projection.agentsByPane["t0"]?.checkoutPath == "/work/app")
        #expect(projection.workspaces == workspaces)
        #expect(await services.checkoutCalls == [["/work/app"]])
    }

    @Test func aGenericAgentCanAppearAndDepartAfterAForegroundPIDChange() async throws {
        let transport = ScriptedCoreTransport(subscribeResults: [
            Self.subscribeResult([Self.record("t0")])
        ])
        let store = try await started(transport)
        defer { store.setHosts([]) }
        let projection = try #require(store.coreProjection(on: host.id))
        try await waitUntil("checkout resolution") { !projection.isAwaitingCheckouts }
        projection.applyEventForTesting(.foreground(terminal: "t0", HerdrCoreForeground(
            pid: 40, name: "custombot", argv: ["custombot"], cwd: "/work/app")))
        #expect(projection.agentsByPane["t0"] == nil)

        projection.applyEventForTesting(Self.statusEvent("working", app: "custombot"))
        #expect(projection.agentsByPane["t0"]?.agent.kind == "custombot")
        projection.applyEventForTesting(.foreground(terminal: "t0", HerdrCoreForeground(
            pid: 41, name: "custombot", argv: ["custombot"], cwd: "/work/app")))
        projection.applyEventForTesting(Self.statusEvent(nil, app: "custombot"))
        #expect(projection.agentsByPane["t0"] == nil)
        #expect(projection.departedAgentsByPane["t0"] == nil)

        projection.applyEventForTesting(.finished(terminal: "t0", HerdrCoreTerminalEnd(
            reason: nil, exitCode: 0, signal: nil, finishedMilliseconds: nil)))
        #expect(projection.terminalsByPane["t0"] == nil)
        #expect(projection.departedAgentsByPane["t0"]?.agent.kind == "custombot")
    }

    @Test func coreStatusChangeBenchmark() async throws {
        let quietHosts = (1...4).map {
            Host(address: "quiet-\($0).example", username: "dev", serverKind: .herdrCore)
        }
        let hosts = [host] + quietHosts
        let busyHostID = host.id
        let transports = Dictionary(uniqueKeysWithValues: hosts.map { host in
            let workspaceCount = host.id == busyHostID ? 6 : 3
            let records = (0..<(workspaceCount * 10)).map {
                Self.agentRecord("t\($0)", cwd: "/work/workspace-\($0 / 10)")
            }
            return (host.id, ScriptedCoreTransport(subscribeResults: [Self.subscribeResult(records)]))
        })
        let store = ConsoleStore(
            prefetchesProcessBoundChats: false,
            makeCoreSession: { host in
                HerdrCoreHostSession(
                    connect: {
                        guard let transport = transports[host.id] else { throw TransportError.cancelled }
                        return transport
                    }, keepalive: nil)
            })
        defer { store.setHosts([]) }
        store.setHosts(hosts)
        await store.resume()
        let projection = try #require(store.coreProjection(on: busyHostID))
        try await waitUntil("all benchmark rows and checkouts") {
            store.agents.count == 180 && hosts.allSatisfy {
                store.coreProjection(on: $0.id)?.isAwaitingCheckouts == false
            }
        }
        try #require(store.agents.count == 180)
        try #require(projection.workspaces.count == 6)
        store.flushRebuildForBench()

        let id = ConsoleAgent.ID(hostID: busyHostID, paneID: "t0")
        let blocked = Self.statusEvent("blocked")
        let working = Self.statusEvent("working")
        let clock = ContinuousClock()
        let runs = 51
        var samples: [Duration] = []
        for index in 0..<runs {
            let becomesBlocked = index.isMultiple(of: 2)
            let start = clock.now
            projection.applyEventForTesting(becomesBlocked ? blocked : working)
            store.flushRebuildForBench()
            samples.append(start.duration(to: clock.now))
            try #require(store.agents.first { $0.id == id }?.agent.status == (becomesBlocked ? .blocked : .working))
        }
        let median = samples.sorted()[runs / 2].components
        let medianMicroseconds = median.seconds * 1_000_000 + median.attoseconds / 1_000_000_000_000
        print("PERF core_status_change median_us=\(medianMicroseconds) runs=\(runs)")
    }
    #endif

    // MARK: The document

    @Test func aSnapshotPlacesLabeledTerminalsByTheDocument() async throws {
        let transport = ScriptedCoreTransport(subscribeResults: [
            Self.subscribeResult([
                Self.record("t1", labels: Self.desktop("s1", "tb1")),
                Self.record("t2", labels: Self.desktop("s2", "tb2")),
                Self.record("t3", cwd: "/work/headless"),
            ])
        ])
        await transport.setDocument(Self.twoSpaces, version: 3)
        let store = try await started(transport)
        defer { store.setHosts([]) }

        #expect(cards(store) == ["Zeta: t2", "Alpha: t1", "headless: t3"])
        #expect(row(store, "t1")?.displayTabTitle == "Tab \u{201C}main\u{201D}")
        #expect(await transport.documentReads == ["herdr-app"])
        #expect(await transport.documentWrites.isEmpty)
    }

    @Test func nothingShowsUntilTheFirstDocumentReadSettles() async throws {
        let transport = ScriptedCoreTransport(subscribeResults: [
            Self.subscribeResult([Self.record("t1", labels: Self.desktop("s1", "tb1"))])
        ])
        await transport.setDocument(Self.twoSpaces, version: 3)
        let gate = ScriptedTransportCallGate()
        await transport.holdDocumentReads(using: gate)
        let store = makeStore(transport)
        defer { store.setHosts([]) }
        store.setHosts([host])
        await store.resume()

        await gate.waitForEntry()
        #expect(store.hostsAwaitingSnapshot.contains(host.id))
        #expect(store.terminals.isEmpty)

        await gate.open()
        try await waitUntil("the placed row") { !store.terminals.isEmpty }
        #expect(cards(store) == ["Alpha: t1"])
        #expect(!store.hostsAwaitingSnapshot.contains(host.id))
    }

    /// Over the real link, whose deadline is what ends the wait.
    @Test func aDocumentReadNobodyAnswersLeavesLoadingAtTheCallDeadline() async throws {
        let clock = ManualClock()
        let core = ScriptedCoreHost(
            channel: .core(
                .init(
                    terminals: [Self.record("t1", cwd: "/work/one", labels: Self.desktop("s1", "tb1"))],
                    answersDocumentReads: false)))
        let store = ConsoleStore(
            makeSession: { _, subscriptions in
                EventsSession(
                    subscriptions: subscriptions,
                    connect: { throw TransportError.sshUnreachable(detail: "not a Herdr TUI Host") },
                    keepalive: nil)
            },
            makeCoreSession: { _ in
                HerdrCoreHostSession(
                    connect: {
                        await core.setConnected(true)
                        return core.transport(sleep: clock.parkedSleep(for:))
                    },
                    keepalive: nil)
            },
            coreHostMemory: HerdrCoreHostMemory())
        defer { store.setHosts([]) }
        store.setHosts([host])
        await store.resume()

        await core.waitForMethod("doc.get")
        #expect(store.hostsAwaitingSnapshot.contains(host.id))
        #expect(store.terminals.isEmpty)

        await clock.untilParked(1)
        try await waitUntil("the deadline") {
            clock.advance(.seconds(10))
            return !store.hostsAwaitingSnapshot.contains(host.id)
        }
        #expect(store.hostStatuses[host.id] == .connected)
        #expect(cards(store) == ["one: t1"])
    }

    /// The Host's first read has settled, so a change it did not cover is an
    /// ordinary re-placement, not more loading.
    @Test func aDocumentChangeDuringTheFirstReadDoesNotHoldTheRowsBack() async throws {
        let transport = ScriptedCoreTransport(subscribeResults: [
            Self.subscribeResult([Self.record("t1", labels: Self.desktop("s1", "tb1"))])
        ])
        await transport.setDocument(Self.twoSpaces, version: 3)
        let firstRead = ScriptedTransportCallGate()
        await transport.holdDocumentReads(using: firstRead)
        let memory = HerdrCoreHostMemory()
        let store = makeStore(transport, memory: memory)
        defer { store.setHosts([]) }
        store.setHosts([host])
        await store.resume()
        await firstRead.waitForEntry()

        await transport.setDocument(
            CoreDesktopJSON.document([
                CoreDesktopJSON.space("s1", name: "Four", tabs: [CoreDesktopJSON.tab("tb1", name: "main")])
            ]), version: 4)
        await transport.deliver(Self.documentEvent(sequence: 2, version: 4))
        // Events apply in order: once t2 is remembered, the change is known.
        await transport.deliver(
            Self.createdEvent(sequence: 3, Self.record("t2", labels: Self.desktop("s1", "tb1"))))
        try await waitUntil("the events") { memory.firstSeenDirectories(for: host.id)["t2"] != nil }

        let secondRead = ScriptedTransportCallGate()
        await transport.holdDocumentReads(using: secondRead)
        await firstRead.open()
        await secondRead.waitForEntry()
        try await waitUntil("the rows") { cards(store) == ["Alpha: t1 t2"] }
        #expect(!store.hostsAwaitingSnapshot.contains(host.id))

        await secondRead.open()
        try await waitUntil("the change") { cards(store) == ["Four: t1 t2"] }
    }

    @Test func aDocumentThatCannotBeReadLeavesLabelsPlacingTerminals() async throws {
        let transport = ScriptedCoreTransport(subscribeResults: [
            Self.subscribeResult([
                Self.record("t1", cwd: "/work/one", labels: Self.desktop("s1", "tb1")),
                Self.record("t2", cwd: "/work/two", labels: Self.desktop("s1", "tb1")),
            ])
        ])
        await transport.setDocument(.string("not a layout"), version: 1)
        let store = try await started(transport)
        defer { store.setHosts([]) }

        #expect(cards(store) == ["one: t1 t2"])
    }

    @Test func aDocEventRePlacesTerminalsWithoutAReList() async throws {
        let transport = ScriptedCoreTransport(subscribeResults: [
            Self.subscribeResult([
                Self.record("t1", labels: Self.desktop("s1", "tb1")),
                Self.record("t2", labels: Self.desktop("s2", "tb2")),
            ])
        ])
        await transport.setDocument(Self.twoSpaces, version: 3)
        let store = try await started(transport)
        defer { store.setHosts([]) }
        #expect(cards(store) == ["Zeta: t2", "Alpha: t1"])

        // The desktop user moved Alpha up and renamed it.
        await transport.setDocument(
            CoreDesktopJSON.document([
                CoreDesktopJSON.space(
                    "s1", name: "Alpha Two", tabs: [CoreDesktopJSON.tab("tb1", name: "renamed")]),
                CoreDesktopJSON.space("s2", name: "Zeta", tabs: [CoreDesktopJSON.tab("tb2", name: "logs")]),
            ]), version: 4)
        await transport.deliver(Self.documentEvent(sequence: 2, version: 4))

        try await waitUntil("the new order") { cards(store) == ["Alpha Two: t1", "Zeta: t2"] }
        #expect(row(store, "t1")?.displayTabTitle == "Tab \u{201C}renamed\u{201D}")
        #expect(await transport.subscribeCount == 1)
        #expect(await transport.documentWrites.isEmpty)
    }

    @Test func aDeletedDocumentLeavesItsSpacesUnnamed() async throws {
        let transport = ScriptedCoreTransport(subscribeResults: [
            Self.subscribeResult([Self.record("t1", cwd: "/work/one", labels: Self.desktop("s1", "tb1"))])
        ])
        await transport.setDocument(Self.twoSpaces, version: 3)
        let store = try await started(transport)
        defer { store.setHosts([]) }
        #expect(cards(store) == ["Alpha: t1"])

        await transport.setDocument(.null, version: 4)
        await transport.deliver(Self.documentEvent(sequence: 2, version: 4))

        try await waitUntil("the folder's name") { cards(store) == ["one: t1"] }
    }

    @Test func onlyANewerVersionOfThisCoresDesktopDocumentIsRead() async throws {
        let transport = ScriptedCoreTransport(subscribeResults: [
            Self.subscribeResult([
                Self.record("t1", labels: Self.desktop("s1", "tb1")), Self.record("t2"),
            ])
        ])
        await transport.setDocument(Self.twoSpaces, version: 3)
        let store = try await started(transport)
        defer { store.setHosts([]) }

        await transport.deliver(Self.documentEvent(sequence: 2, version: 3))
        await transport.deliver(Self.documentEvent(sequence: 3, name: "notes", version: 9))
        await transport.deliver(Self.documentEvent(sequence: 4, version: 9, machine: "vps"))
        // Events apply in order: once this one shows, those were looked at.
        await transport.deliver(Self.labelsEvent(sequence: 5, "t2", Self.desktop("s2", "tb2")))
        try await waitUntil("t2 moved") { cards(store) == ["Zeta: t2", "Alpha: t1"] }

        #expect(await transport.documentReads == ["herdr-app"])
    }

    @Test func aBurstOfDocEventsCostsOneMoreRead() async throws {
        let transport = ScriptedCoreTransport(subscribeResults: [
            Self.subscribeResult([
                Self.record("t1", labels: Self.desktop("s1", "tb1")), Self.record("t2"),
            ])
        ])
        await transport.setDocument(Self.twoSpaces, version: 3)
        let store = try await started(transport)
        defer { store.setHosts([]) }

        let gate = ScriptedTransportCallGate()
        await transport.holdDocumentReads(using: gate)
        await transport.setDocument(
            CoreDesktopJSON.document([
                CoreDesktopJSON.space("s1", name: "Four", tabs: [CoreDesktopJSON.tab("tb1", name: "main")])
            ]), version: 4)
        await transport.deliver(Self.documentEvent(sequence: 2, version: 4))
        await gate.waitForEntry()

        await transport.setDocument(
            CoreDesktopJSON.document([
                CoreDesktopJSON.space("s1", name: "Six", tabs: [CoreDesktopJSON.tab("tb1", name: "main")])
            ]), version: 6)
        await transport.deliver(Self.documentEvent(sequence: 3, version: 5))
        await transport.deliver(Self.documentEvent(sequence: 4, version: 6))
        // Events apply in order: once t2 moves, the read in flight knows of both.
        await transport.deliver(Self.labelsEvent(sequence: 5, "t2", Self.desktop("s1", "tb1")))
        try await waitUntil("t2 moved") { cards(store) == ["Alpha: t1 t2"] }
        await gate.open()

        try await waitUntil("the last name") { cards(store) == ["Six: t1 t2"] }
        #expect(await transport.documentReads.count == 3)
    }

    // MARK: Labels

    @Test func aLabelsEventRePlacesATerminalWithoutAReList() async throws {
        let transport = ScriptedCoreTransport(subscribeResults: [
            Self.subscribeResult([
                Self.record("t1", cwd: "/work/headless"),
                Self.record("t2", labels: Self.desktop("s1", "tb1")),
            ])
        ])
        await transport.setDocument(Self.twoSpaces, version: 3)
        let store = try await started(transport)
        defer { store.setHosts([]) }
        #expect(cards(store) == ["Alpha: t2", "headless: t1"])

        await transport.deliver(Self.labelsEvent(sequence: 2, "t1", Self.desktop("s2", "tb2")))
        try await waitUntil("t1 in its space") { cards(store) == ["Zeta: t1", "Alpha: t2"] }

        // Parked: the labels are gone, and so is its place in the space.
        await transport.deliver(Self.labelsEvent(sequence: 3, "t1", [:]))
        try await waitUntil("t1 back") { cards(store) == ["Alpha: t2", "headless: t1"] }

        #expect(await transport.subscribeCount == 1)
        #expect(await transport.documentReads.count == 1)
    }

    @Test func aChildStartedLaterJoinsItsParentsTabAsAnotherPane() async throws {
        let transport = ScriptedCoreTransport(subscribeResults: [
            Self.subscribeResult([Self.record("t1", labels: Self.desktop("s1", "tb1"))])
        ])
        await transport.setDocument(Self.twoSpaces, version: 3)
        let store = try await started(transport)
        defer { store.setHosts([]) }

        await transport.deliver(
            Self.createdEvent(
                sequence: 2,
                Self.record("t2", cwd: "/somewhere/else", labels: ["heeler.source": "app"], parent: "t1")))

        try await waitUntil("the child") { row(store, "t2") != nil }
        #expect(cards(store) == ["Alpha: t1 t2"])
        #expect(row(store, "t2")?.tabID == row(store, "t1")?.tabID)
        #expect(row(store, "t2")?.workspaceID == row(store, "t1")?.workspaceID)
    }

    // MARK: A fresh snapshot

    @Test func aFreshSnapshotAfterMissedGivesTheSamePlacement() async throws {
        let inventory = [
            Self.record("t1", labels: Self.desktop("s1", "tb1")),
            Self.record("t2", labels: Self.desktop("s2", "tb2")),
            Self.record("t3", cwd: "/somewhere/else", parent: "t1"),
            Self.record("t4", cwd: "/work/headless"),
        ]
        let transport = ScriptedCoreTransport(subscribeResults: [Self.subscribeResult(inventory)])
        await transport.setDocument(Self.twoSpaces, version: 3)
        let store = try await started(transport)
        defer { store.setHosts([]) }
        let placed = cards(store)
        #expect(placed == ["Zeta: t2", "Alpha: t1 t3", "headless: t4"])
        let tabs = Dictionary(store.terminals.map { ($0.paneID, $0.tabID) }) { first, _ in first }

        await transport.deliver(Self.line("missed", Self.subscribeResult(sequence: 40, inventory)))
        try await waitUntil("the second read") { await transport.documentReads.count == 2 }
        try await waitUntil("the placement") { cards(store) == placed }

        #expect(Dictionary(store.terminals.map { ($0.paneID, $0.tabID) }) { first, _ in first } == tabs)
        #expect(await transport.subscribeCount == 1)
    }

    @Test func aDocEventLostToMissedIsCaughtByTheFreshSnapshot() async throws {
        let inventory = [Self.record("t1", labels: Self.desktop("s1", "tb1"))]
        let transport = ScriptedCoreTransport(subscribeResults: [Self.subscribeResult(inventory)])
        await transport.setDocument(Self.twoSpaces, version: 3)
        let store = try await started(transport)
        defer { store.setHosts([]) }

        await transport.setDocument(
            CoreDesktopJSON.document([
                CoreDesktopJSON.space("s1", name: "Renamed", tabs: [CoreDesktopJSON.tab("tb1", name: "main")])
            ]), version: 4)
        await transport.deliver(Self.line("missed", Self.subscribeResult(sequence: 40, inventory)))

        try await waitUntil("the new name") { cards(store) == ["Renamed: t1"] }
    }

    // MARK: Checkout roots

    @Test func aLabelOnlySpaceTakesItsCheckoutsNameAndAsksOncePerDirectory() async throws {
        let services = ScriptedCoreServices(roots: ["/work/repo/src": "/work/repo"])
        let transport = ScriptedCoreTransport(
            subscribeResults: [
                Self.subscribeResult([
                    Self.record("t1", cwd: "/work/repo/src", labels: Self.desktop("lonely", "tb7")),
                    Self.record("t2", cwd: "/elsewhere", labels: Self.desktop("lonely", "tb7")),
                ])
            ], services: services)
        let store = try await started(transport)
        defer { store.setHosts([]) }

        try await waitUntil("the checkout's name") { cards(store) == ["repo: t1 t2"] }
        #expect(await services.checkoutCalls == [["/work/repo/src"]])

        // More reasons to rebuild, and the same directory again, ask nothing.
        await transport.deliver(Self.labelsEvent(sequence: 2, "t2", Self.desktop("lonely", "tb7")))
        await transport.deliver(
            Self.createdEvent(
                sequence: 3,
                Self.record("t3", cwd: "/work/repo/src", labels: Self.desktop("other", "tb8"))))
        try await waitUntil("a second space") { cards(store) == ["repo: t1 t2", "repo: t3"] }
        #expect(await services.checkoutCalls == [["/work/repo/src"]])
    }

    @Test func aFolderOutsideAnyCheckoutIsAskedOnceAndReadsItself() async throws {
        let services = ScriptedCoreServices()
        let transport = ScriptedCoreTransport(
            subscribeResults: [
                Self.subscribeResult([
                    Self.record("t1", cwd: "/work/plain", labels: Self.desktop("lonely"))
                ])
            ], services: services)
        let store = try await started(transport)
        defer { store.setHosts([]) }

        try await waitUntil("the ask") { await services.checkoutCalls.count == 1 }
        await transport.deliver(Self.labelsEvent(sequence: 2, "t1", Self.desktop("lonely", "tb1")))
        try await waitUntil("the labels") { row(store, "t1")?.tabID != "tab-t1" }

        #expect(cards(store) == ["plain: t1"])
        #expect(await services.checkoutCalls == [["/work/plain"]])
    }

    /// It keeps the document's name, and asks only to tell a Worktree from a main
    /// checkout.
    @Test func aSpaceTheDocumentNamesKeepsItsNameWhateverItsCheckoutIsCalled() async throws {
        let services = ScriptedCoreServices(roots: ["/work/app": "/work/other"])
        let transport = ScriptedCoreTransport(
            subscribeResults: [
                Self.subscribeResult([
                    Self.record("t1", labels: Self.desktop("s1", "tb1")), Self.record("t2"),
                ])
            ], services: services)
        await transport.setDocument(Self.twoSpaces, version: 3)
        let store = try await started(transport)
        defer { store.setHosts([]) }

        await transport.deliver(Self.labelsEvent(sequence: 2, "t2", Self.desktop("s2", "tb2")))
        try await waitUntil("t2 moved") { cards(store) == ["Zeta: t2", "Alpha: t1"] }
        try await waitUntil("the ask") { await services.checkoutCalls.count == 1 }

        #expect(cards(store) == ["Zeta: t2", "Alpha: t1"])
    }

    /// Asked once for every Workspace, whatever kind it is, so each row knows its
    /// repository and Worktree Details is offered on a linked one.
    @Test func eachWorkspaceLearnsWhichCheckoutItIs() async throws {
        let linked = "/home/dev/.herdr/worktrees/app/feature"
        let services = ScriptedCoreServices(checkouts: [
            "/work/app": HostCheckout(root: "/work/app", mainCheckout: "/work/app"),
            linked: HostCheckout(root: linked, mainCheckout: "/work/app", isLinkedWorktree: true),
        ])
        let transport = ScriptedCoreTransport(
            subscribeResults: [
                Self.subscribeResult([
                    Self.agentRecord("t1", cwd: "/work/app"),
                    Self.agentRecord("t2", cwd: linked, labels: Self.desktop("s9", "tb9")),
                ])
            ], services: services)
        let store = try await started(transport)
        defer { store.setHosts([]) }

        try await waitUntil("both checkouts") {
            store.agents.compactMap(\.repositoryCheckout).count == 2
        }
        let main = try #require(store.agents.first { $0.agent.paneID == "t1" })
        let worktree = try #require(store.agents.first { $0.agent.paneID == "t2" })
        #expect(!main.isLinkedWorktree)
        #expect(worktree.isLinkedWorktree)
        #expect(worktree.repositoryCheckout?.repoKey == main.repositoryCheckout?.repoKey)
        #expect(worktree.repositoryCheckout?.repoName == "app")
        #expect(worktree.repositoryCheckout?.checkoutPath == linked)
        #expect(await Set(services.checkoutCalls.joined()) == ["/work/app", linked])
    }

    @Test func manyDirectoriesAreAskedInCappedCalls() async throws {
        let count = GitProbe.checkoutRootsPerCall + 4
        let services = ScriptedCoreServices()
        let transport = ScriptedCoreTransport(
            subscribeResults: [
                Self.subscribeResult(
                    (0..<count).map {
                        Self.record("t\($0)", cwd: "/work/d\($0)", labels: Self.desktop("s\($0)"))
                    })
            ], services: services)
        let store = try await started(transport)
        defer { store.setHosts([]) }

        try await waitUntil("every directory asked") {
            await services.checkoutCalls.joined().count >= count
        }
        let calls = await services.checkoutCalls
        #expect(calls.map(\.count) == [GitProbe.checkoutRootsPerCall, 4])
        #expect(Set(calls.joined()).count == count)
    }

    @Test func anAskWaitsItsTurnAtTheHostsGitGate() async throws {
        let services = ScriptedCoreServices(roots: ["/work/repo/src": "/work/repo"])
        let transport = ScriptedCoreTransport(
            subscribeResults: [
                Self.subscribeResult([
                    Self.record("t1", cwd: "/work/repo/src", labels: Self.desktop("lonely"))
                ])
            ], services: services)
        let store = makeStore(transport)
        defer { store.setHosts([]) }
        store.setHosts([host])
        let held = ScriptedTransportCallGate()
        let changes = Task { [gate = store.gitExecGate(for: host.id)] in
            try await gate.run { await held.waitUntilOpen() }
        }
        await held.waitForEntry()

        await store.resume()
        try await waitUntil("the row") { !store.terminals.isEmpty }
        // Only lets an ask that skipped the gate show up; passing never waits on it.
        try await Task.sleep(for: .milliseconds(50))
        #expect(await services.checkoutCalls.isEmpty)
        #expect(cards(store) == ["src: t1"])

        await held.open()
        try await changes.value
        try await waitUntil("the checkout's name") { cards(store) == ["repo: t1"] }
    }

    @Test func aFailedAskWaitsForTheNextConnectionAndAnAnswerOutlivesIt() async throws {
        let services = ScriptedCoreServices(roots: ["/work/one": "/work/one-repo"])
        await services.setFailure(TransportError.gitTimedOut)
        let transport = ScriptedCoreTransport(
            subscribeResults: [
                Self.subscribeResult([
                    Self.record("t1", cwd: "/work/one", labels: Self.desktop("lonely"))
                ])
            ], services: services)
        let store = try await started(transport)
        defer { store.setHosts([]) }

        try await waitUntil("the ask") { await services.checkoutCalls.count == 1 }
        await transport.deliver(Self.labelsEvent(sequence: 2, "t1", Self.desktop("lonely", "tb1")))
        try await waitUntil("the labels") { row(store, "t1")?.tabID != "tab-t1" }
        #expect(await services.checkoutCalls.count == 1)
        #expect(cards(store) == ["one: t1"])

        await services.setFailure(nil)
        await store.suspend()
        await store.resume()
        try await waitUntil("the answer") { cards(store) == ["one-repo: t1"] }
        #expect(await services.checkoutCalls.count == 2)

        await store.suspend()
        await store.resume()
        try await waitUntil("the row again") { cards(store) == ["one-repo: t1"] }
        #expect(await services.checkoutCalls.count == 2)
    }

    @Test func theHomeFolderReadsTildeWithoutAskingGit() async throws {
        let services = ScriptedCoreServices(home: "/home/dev")
        let transport = ScriptedCoreTransport(
            subscribeResults: [
                Self.subscribeResult([
                    Self.record("t1", cwd: "/home/dev", labels: Self.desktop("lonely"))
                ])
            ], services: services)
        let store = try await started(transport)
        defer { store.setHosts([]) }

        try await waitUntil("the home name") { cards(store) == ["~: t1"] }
        #expect(await services.checkoutCalls.isEmpty)
    }

    @Test func aLiveTitleChangeUpdatesAnUnnamedAgentTabsLabelWhileSkippingOtherFastPaths() async throws {
        let document = CoreDesktopJSON.document([
            CoreDesktopJSON.space("s1", name: "Alpha", tabs: [
                CoreDesktopJSON.tab("tb1"),
                CoreDesktopJSON.tab("tb2", name: "review"),
                CoreDesktopJSON.tab("tb3", name: "zsh"),
            ])
        ])
        let transport = ScriptedCoreTransport(subscribeResults: [
            Self.subscribeResult([
                Self.agentRecord("t1", cwd: "/work/app", labels: Self.desktop("s1", "tb1")),
                Self.agentRecord("t2", cwd: "/work/app", labels: Self.desktop("s1", "tb1")),
                Self.record("t5", cwd: "/work/app", labels: Self.desktop("s1", "tb1")),
                Self.agentRecord("t3", cwd: "/work/app", labels: Self.desktop("s1", "tb2")),
                Self.record("t4", cwd: "/work/app", labels: Self.desktop("s1", "tb3")),
            ])
        ])
        await transport.setDocument(document, version: 1)
        let store = try await started(transport)
        defer { store.setHosts([]) }
        let projection = try #require(store.coreProjection(on: host.id))
        try await waitUntil("checkout resolution") { !projection.isAwaitingCheckouts }
        projection.applyEventForTesting(.title(terminal: "t5", title: "npm test --watch"))

        #expect(row(store, "t1")?.displayTabTitle == "Tab 1")
        #expect(row(store, "t2")?.displayTabTitle == "Tab 1")
        #expect(row(store, "t3")?.displayTabTitle == "Tab \u{201C}review\u{201D}")
        #expect(row(store, "t4")?.displayTabTitle == "Tab \u{201C}zsh\u{201D}")

        let changedCounts = traceCounts {
            projection.applyEventForTesting(.title(terminal: "t1", title: "⠋ Knowledge Agent notes"))
        }
        #expect(changedCounts["core.inventory.records", default: 0] > 0)
        #expect(projection.terminalsByPane["t1"]?.displayTabTitle == "Tab \u{201C}Knowledge Agent notes\u{201D}")
        #expect(projection.terminalsByPane["t1"]?.tabLabelIsAutomatic == true)
        #expect(projection.terminalsByPane["t2"]?.displayTabTitle == "Tab \u{201C}Knowledge Agent notes\u{201D}")
        #expect(projection.terminalsByPane["t2"]?.tabLabelIsAutomatic == true)
        let siblingShell = try #require(projection.terminalsByPane["t5"])
        #expect(siblingShell.tabLabelIsAutomatic == true)
        let siblingShellRow = TerminalRowPresentation(terminal: siblingShell, showsTab: true)
        #expect(siblingShellRow.title == "npm test --watch")
        #expect(siblingShellRow.tab == "Tab \u{201C}Knowledge Agent notes\u{201D}")
        #expect(projection.terminalsByPane["t3"]?.tabLabelIsAutomatic == false)
        #expect(projection.terminalsByPane["t4"]?.tabLabelIsAutomatic == false)
        try await waitUntil("store tab label update") {
            row(store, "t1")?.displayTabTitle == "Tab \u{201C}Knowledge Agent notes\u{201D}"
                && row(store, "t2")?.displayTabTitle == "Tab \u{201C}Knowledge Agent notes\u{201D}"
                && row(store, "t5")?.tabLabelIsAutomatic == true
        }

        let spinnerCounts = traceCounts {
            projection.applyEventForTesting(.title(terminal: "t1", title: "⠙ Knowledge Agent notes"))
        }
        #expect(spinnerCounts["core.inventory.records", default: 0] == 0)

        let nonLeadCounts = traceCounts {
            projection.applyEventForTesting(.title(terminal: "t2", title: "Secondary pane title"))
        }
        #expect(nonLeadCounts["core.inventory.records", default: 0] == 0)
        #expect(projection.terminalsByPane["t1"]?.displayTabTitle == "Tab \u{201C}Knowledge Agent notes\u{201D}")

        let namedTabCounts = traceCounts {
            projection.applyEventForTesting(.title(terminal: "t3", title: "Review PR feedback"))
        }
        #expect(namedTabCounts["core.inventory.records", default: 0] == 0)
        #expect(projection.terminalsByPane["t3"]?.displayTabTitle == "Tab \u{201C}review\u{201D}")

        let shellCounts = traceCounts {
            projection.applyEventForTesting(.title(terminal: "t4", title: "vim notes.md"))
        }
        #expect(shellCounts["core.inventory.records", default: 0] == 0)
        #expect(projection.terminalsByPane["t4"]?.displayTabTitle == "Tab \u{201C}zsh\u{201D}")

        projection.applyEventForTesting(.title(terminal: "t1", title: "~/my project"))
        #expect(projection.terminalsByPane["t1"]?.displayTabTitle == "Tab 1")
        #expect(projection.terminalsByPane["t2"]?.displayTabTitle == "Tab 1")
        try await waitUntil("store tab label cleared") {
            row(store, "t1")?.displayTabTitle == "Tab 1" && row(store, "t2")?.displayTabTitle == "Tab 1"
        }
    }
}
