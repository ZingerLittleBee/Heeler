import Foundation
import Synchronization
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

/// `EventsSession.updateSubscriptions` (#8): pane-scoped subscriptions come
/// and go with panes, so a live session must be able to swap its set without
/// tearing the SSH connection down or paying reconnect backoff.
@Suite("EventsSession subscription updates")
struct EventsSessionSubscriptionsTests {
    private let initial: [EventSubscription] = [.global(.paneAgentDetected)]
    private let updated: [EventSubscription] = [
        .global(.paneAgentDetected),
        .pane(.agentStatusChanged, paneID: "w1:p1"),
    ]

    private func makeSession(transport: ScriptedTransport) -> EventsSession {
        EventsSession(
            subscriptions: initial,
            connect: { transport },
            reconnectPolicy: ReconnectPolicy(
                initialDelay: .milliseconds(10), multiplier: 2, maxDelay: .milliseconds(50)),
            keepalive: nil)
    }

    @Test func distinctTerminalsRunTogetherAndSixthWaitsForTeardown() async throws {
        let transport = ScriptedTransport()
        let session = makeSession(transport: transport)
        let gate = ScriptedTransportCallGate()
        let sixthGate = ScriptedTransportCallGate()
        await session.resume()
        let tasks = (1...5).map { index in
            Task {
                try await session.withTerminalTransport(target: .terminal("terminal-\(index)")) { _, _ in
                    await gate.waitUntilOpen()
                }
            }
        }
        try await waitUntil("five distinct terminals should hold permits concurrently") {
            await gate.entryCount == 5
        }
        let sixth = Task {
            try await session.withTerminalTransport(target: .terminal("sixth")) { _, _ in
                await sixthGate.waitUntilOpen()
            }
        }
        try await Task.sleep(for: .milliseconds(20))
        #expect(await sixthGate.entryCount == 0)
        await gate.open()
        await sixthGate.waitForEntry()
        await sixthGate.open()
        for task in tasks { try await task.value }
        try await sixth.value
        await session.end()
    }

    @Test func duplicateTargetWaitsAndCancellationDoesNotConsumeItsPermit() async throws {
        let transport = ScriptedTransport()
        let session = makeSession(transport: transport)
        let gate = ScriptedTransportCallGate()
        let target = TerminalAttachTarget.terminal("same")
        await session.resume()
        let first = Task {
            try await session.withTerminalTransport(target: target) { _, _ in
                await gate.waitUntilOpen()
            }
        }
        await gate.waitForEntry()
        let duplicate = Task {
            try await session.withTerminalTransport(target: target) { _, _ in
                Issue.record("duplicate target entered before its owner ended")
            }
        }
        try await Task.sleep(for: .milliseconds(20))
        duplicate.cancel()
        await #expect(throws: CancellationError.self) { try await duplicate.value }
        await gate.open()
        try await first.value
        try await session.withTerminalTransport(target: target) { _, _ in }
        await session.end()
    }

    @Test(arguments: [
        TransportError.gitTimedOut, .hostFileTimedOut, .hostFileUnreadable(status: 3), .cancelled,
    ])
    func nonLinkFailuresPreserveTheSessionWithoutRetrying(
        failure: TransportError
    ) async throws {
        let transport = ScriptedTransport()
        let replacement = ScriptedTransport()
        let connector = SequencedTransportConnector([transport, replacement])
        let session = EventsSession(
            subscriptions: initial,
            connect: { try await connector.connect() },
            keepalive: nil)
        var updates = session.updates.makeAsyncIterator()
        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))

        let terminal = try await session.withTransport { transport in
            try await transport.attachTerminal(
                TerminalAttachRequest(target: "w1:p1", cols: 80, rows: 24))
        }
        var output = terminal.output.makeAsyncIterator()
        let pingCount = await transport.pingCount
        await transport.failPing(atCall: pingCount + 1, with: failure)
        let attempts = Mutex(0)
        await #expect(throws: failure) {
            _ = try await session.withTransport { transport in
                attempts.withLock { $0 += 1 }
                return try await transport.ping()
            }
        }

        #expect(attempts.withLock { $0 } == 1)
        #expect(await connector.connectCount == 1)
        #expect(await session.transportGeneration == 0)
        #expect(await transport.capturedSubscriptions == [initial])
        #expect(await !transport.isClosed)
        #expect(await transport.attachRequests.count == 1)
        #expect(await replacement.attachRequests.isEmpty)
        // The existing terminal still delivers bytes; there is no generation
        // change for AgentAttachStore to use to rebuild its terminal.
        let bytes = Data("terminal survives".utf8)
        let emitted = await transport.emitAttachOutput(bytes)
        #expect(emitted)
        if emitted { #expect(try await output.next() == bytes) }
        let info = try await session.withTransport { try await $0.ping() }
        #expect(info.protocolVersion == 17)
        await terminal.end()
        await session.end()
    }

    @Test func liveUpdateResubscribesOnTheSameConnectionWithoutReconnecting() async throws {
        let transport = ScriptedTransport()
        let session = makeSession(transport: transport)
        var updates = session.updates.makeAsyncIterator()

        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))
        #expect(await session.transportGeneration == 0)

        await session.updateSubscriptions(updated)

        // A fresh `.connected` follows with no `.reconnecting` in between:
        // the teardown was deliberate, not a failure.
        #expect(await updates.next() == .status(.connected))
        #expect(await session.transportGeneration == 0)
        #expect(await transport.capturedSubscriptions == [initial, updated])
        #expect(await !transport.isClosed, "resubscribe must reuse the SSH connection")

        // The new pane subscription is live: events flow on the new stream.
        let emitted = await transport.emit(
            .agentStatusChanged(paneID: "w1:p1", status: .blocked))
        #expect(emitted)
        #expect(
            await updates.next()
                == .event(.agentStatusChanged(paneID: "w1:p1", status: .blocked)))

        await session.end()
    }

    // MARK: Subscription seed

    private var seeded: [EventSubscription] { updated + [.global(.workspaceReordered)] }

    /// Connects on `first`, installs `seeded` as a snapshot would, and
    /// suspends, leaving the session holding that set for its next connection.
    private func suspendedSessionHoldingASeed(
        connect: @escaping @Sendable () async throws -> any Transport
    ) async -> (EventsSession, AsyncStream<EventsSessionUpdate>.Iterator) {
        let session = EventsSession(
            subscriptions: initial,
            connect: connect,
            reconnectPolicy: ReconnectPolicy(
                initialDelay: .milliseconds(10), multiplier: 2, maxDelay: .milliseconds(50)),
            keepalive: nil)
        var updates = session.updates.makeAsyncIterator()
        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))
        await session.updateSubscriptions(seeded)
        #expect(await updates.next() == .status(.connected))
        await session.suspend()
        #expect(await updates.next() == .status(.suspended))
        return (session, updates)
    }

    /// The set a connection ended with seeds the next one. When the Host's
    /// panes did not change while the app was away, the snapshot asks for the
    /// set already installed and the connection costs one subscribe.
    @Test func aNewConnectionSubscribesWithTheSetTheLastOneEndedWith() async throws {
        let first = ScriptedTransport()
        let replacement = ScriptedTransport()
        let connector = SequencedTransportConnector([first, replacement])
        let (session, heldUpdates) = await suspendedSessionHoldingASeed { try await connector.connect() }
        #expect(await first.capturedSubscriptions.last == seeded)

        var updates = heldUpdates
        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))
        #expect(await replacement.capturedSubscriptions == [seeded])

        // The snapshot on the new connection derives the same set.
        await session.updateSubscriptions(seeded)
        #expect(await replacement.capturedSubscriptions == [seeded])
        await session.end()
    }

    /// herdr fails the whole request for one exited pane. A stale seed costs
    /// that one attempt: the new connection is kept and carries the retry.
    @Test func aSeededPaneThatExitedWhileAwayFallsBackOnTheSameConnection() async throws {
        let first = ScriptedTransport()
        let replacement = ScriptedTransport()
        await replacement.setMissingPanes(["w1:p1"])
        let connector = SequencedTransportConnector([first, replacement])
        let (session, heldUpdates) = await suspendedSessionHoldingASeed { try await connector.connect() }

        var updates = heldUpdates
        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))
        #expect(await replacement.capturedSubscriptions == [seeded, initial])
        #expect(await connector.connectCount == 2, "a stale seed must not cost a second dial")
        #expect(await !replacement.isClosed)
        await session.end()
    }

    /// A Host that came back on an older herdr refuses `workspace.reordered`.
    /// Whatever the refusal says, a seed the Host will not take is dropped.
    @Test func aSeedTheHostRefusesFallsBackOnTheSameConnection() async throws {
        let first = ScriptedTransport()
        let replacement = ScriptedTransport()
        await replacement.setRefusedSubscriptions([.global(.workspaceReordered)])
        let connector = SequencedTransportConnector([first, replacement])
        let (session, heldUpdates) = await suspendedSessionHoldingASeed { try await connector.connect() }

        var updates = heldUpdates
        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))
        #expect(await replacement.capturedSubscriptions == [seeded, initial])
        #expect(await connector.connectCount == 2, "a refused seed must not cost a second dial")
        #expect(await !replacement.isClosed)
        await session.end()
    }

    /// A set installed live is proven only for the connection it was
    /// installed on. When that install finds the link degraded and dials a
    /// replacement silently, the replacement may be a Host that refuses part
    /// of the set (herdr below protocol 19 answers `invalid_request` to
    /// `workspace.reordered`): it must fall back at once on the new
    /// connection instead of announcing a reconnect.
    @Test func aSetRefusedByASilentReplacementFallsBackWithoutReconnecting() async throws {
        let first = ScriptedTransport()
        let replacement = ScriptedTransport()
        await replacement.setRefusedSubscriptions([.global(.workspaceReordered)])
        let connector = SequencedTransportConnector([first, replacement])
        let session = EventsSession(
            subscriptions: initial,
            connect: { try await connector.connect() },
            reconnectPolicy: ReconnectPolicy(
                initialDelay: .milliseconds(10), multiplier: 2, maxDelay: .milliseconds(50)),
            keepalive: nil)
        var updates = session.updates.makeAsyncIterator()
        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))

        await first.setConnectionAlive(false)
        await session.updateSubscriptions(seeded)

        #expect(await updates.next() == .status(.connected), "the fallback must not surface a reconnect")
        #expect(await replacement.capturedSubscriptions == [seeded, initial])
        #expect(await connector.connectCount == 2)
        #expect(await !replacement.isClosed)
        await session.end()
    }

    /// A seeded subscribe that fails without an answer goes through the
    /// ordinary reconnect, and the attempt after it no longer carries the seed.
    @Test func aSeedWhoseSubscribeFailsAtTheLinkIsNotSentAgain() async throws {
        let first = ScriptedTransport()
        let replacement = ScriptedTransport()
        await replacement.failNextSubscription(with: .channelFailed(detail: "remote closed"))
        let connector = SequencedTransportConnector([first, replacement])
        let (session, heldUpdates) = await suspendedSessionHoldingASeed { try await connector.connect() }

        var updates = heldUpdates
        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        guard case .status(.reconnecting) = await updates.next() else {
            Issue.record("a subscribe that fails at the link should reconnect")
            return
        }
        #expect(await updates.next() == .status(.connected))
        #expect(await replacement.capturedSubscriptions == [seeded, initial])
        await session.end()
    }

    /// The ping that proves a new connection can fail beside the subscribe.
    /// That connection is closed without saying why the seed failed, so the
    /// next one starts from the baseline.
    @Test func aSeedThatFailsBesideTheConnectionProbeIsNotSentAgain() async throws {
        let first = ScriptedTransport()
        let broken = ScriptedTransport()
        let healthy = ScriptedTransport()
        await broken.failPing(atCall: 1, with: .sshUnreachable(detail: "link dropped"))
        await broken.failNextSubscription(with: .channelFailed(detail: "remote closed"))
        let connector = SequencedTransportConnector([first, broken, healthy])
        let (session, heldUpdates) = await suspendedSessionHoldingASeed { try await connector.connect() }

        var updates = heldUpdates
        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        guard case .status(.reconnecting) = await updates.next() else {
            Issue.record("a failed connection probe should reconnect")
            return
        }
        #expect(await updates.next() == .status(.connected))
        #expect(await broken.capturedSubscriptions == [seeded])
        #expect(await broken.isClosed)
        #expect(await healthy.capturedSubscriptions == [initial])
        await session.end()
    }

    /// A dial that never reached the Host says nothing about the seed.
    @Test func aFailedDialKeepsTheSeedForTheNextAttempt() async throws {
        let first = ScriptedTransport()
        let replacement = ScriptedTransport()
        let dials = AttemptCounter()
        let (session, heldUpdates) = await suspendedSessionHoldingASeed {
            switch dials.count.withLock({ $0 += 1; return $0 }) {
            case 1: return first
            case 2: throw TransportError.sshUnreachable(detail: "no route to host")
            default: return replacement
            }
        }

        var updates = heldUpdates
        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        guard case .status(.reconnecting) = await updates.next() else {
            Issue.record("a failed dial should reconnect")
            return
        }
        #expect(await updates.next() == .status(.connected))
        #expect(await replacement.capturedSubscriptions == [seeded])
        await session.end()
    }

    /// Only a set carried from an earlier connection is a seed. The set the
    /// caller starts the session with is the caller's own request, so the
    /// Host's refusal of it surfaces instead of being retried without it.
    @Test func aRefusalOfTheStartingSetSurfacesAsTheHostsAnswer() async throws {
        let paneSet: [EventSubscription] = [.pane(.agentStatusChanged, paneID: "w1:p1")]
        let transport = ScriptedTransport()
        await transport.setRefusedSubscriptions(paneSet)
        let session = EventsSession(
            subscriptions: paneSet,
            connect: { transport },
            reconnectPolicy: ReconnectPolicy(
                initialDelay: .seconds(30), multiplier: 1, maxDelay: .seconds(30)),
            keepalive: nil)
        var updates = session.updates.makeAsyncIterator()
        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        let update = await updates.next()
        guard case .status(.reconnecting(_, _, .apiRejected(code: "invalid_request", _))) = update else {
            Issue.record("the refusal should surface, got \(String(describing: update))")
            await session.end()
            return
        }
        #expect(await transport.capturedSubscriptions == [paneSet])
        await session.end()
    }

    @MainActor private func makeProjection(session: EventsSession) -> HostConsoleProjection {
        HostConsoleProjection(
            host: .fixture(), session: session, snapshotRetryDelay: .milliseconds(10)
        ) {}
    }

    /// The whole return from background: one subscribe and one snapshot on the
    /// new connection when the Host's panes are the ones the app left.
    @MainActor @Test func aReturnToUnchangedPanesTakesOneSubscribeAndOneSnapshot() async throws {
        let snapshot = SessionSnapshot.fixture(agents: [.fixture(paneID: "w1:p1")], protocolVersion: 19)
        let first = ScriptedTransport(snapshot: snapshot)
        let replacement = ScriptedTransport(snapshot: snapshot)
        let connector = SequencedTransportConnector([first, replacement])
        let globals = HostConsoleProjection.subscriptions(paneIDs: [])
        let full = HostConsoleProjection.subscriptions(paneIDs: ["w1:p1"], protocolVersion: 19)
        let session = EventsSession(
            subscriptions: globals, connect: { try await connector.connect() }, keepalive: nil)
        let projection = makeProjection(session: session)
        projection.start(isActive: true)
        try await waitUntil("the first connection should install the pane set") {
            let fetched = await first.snapshotFetchCount
            return await first.capturedSubscriptions == [globals, full] && fetched == 2
        }

        await projection.suspend()
        await projection.resume()
        try await waitUntil("the new connection should deliver its snapshot") {
            let settled = await MainActor.run {
                !projection.isAwaitingSnapshot && projection.status == .connected
            }
            return await replacement.snapshotFetchCount >= 1 && settled
        }
        #expect(await replacement.snapshotFetchCount == 1)
        // An explicit refresh returns only after its resync reconciled the
        // subscription set, and it runs behind the connection's own resync.
        // Had either asked for a resubscribe, the session would have ended
        // the reader before `updateSubscriptions` returned.
        await projection.refreshSidebarMetadata()

        #expect(await replacement.capturedSubscriptions == [full])
        #expect(await replacement.snapshotFetchCount == 2)
        #expect(await replacement.snapshotHadLiveSubscription == [true, true])
        #expect(
            await replacement.emit(.agentStatusChanged(paneID: "w1:p1", status: .blocked)),
            "the connection's first reader should still be the live one")
        projection.end()
    }

    /// Panes that changed while the app was away still get their own
    /// subscribe, and the snapshot that covers the gap it leaves.
    @MainActor @Test func aReturnToChangedPanesResubscribesAndSnapshotsAgain() async throws {
        let first = ScriptedTransport(
            snapshot: .fixture(agents: [.fixture(paneID: "w1:p1")], protocolVersion: 19))
        let replacement = ScriptedTransport(
            snapshot: .fixture(
                agents: [.fixture(paneID: "w1:p1"), .fixture(paneID: "w1:p2")], protocolVersion: 19))
        let connector = SequencedTransportConnector([first, replacement])
        let globals = HostConsoleProjection.subscriptions(paneIDs: [])
        let before = HostConsoleProjection.subscriptions(paneIDs: ["w1:p1"], protocolVersion: 19)
        let after = HostConsoleProjection.subscriptions(
            paneIDs: ["w1:p1", "w1:p2"], protocolVersion: 19)
        let session = EventsSession(
            subscriptions: globals, connect: { try await connector.connect() }, keepalive: nil)
        let projection = makeProjection(session: session)
        projection.start(isActive: true)
        try await waitUntil("the first connection should install the pane set") {
            let fetched = await first.snapshotFetchCount
            return await first.capturedSubscriptions == [globals, before] && fetched == 2
        }

        await projection.suspend()
        await projection.resume()
        try await waitUntil("the changed pane set should be installed and snapshotted") {
            let fetched = await replacement.snapshotFetchCount
            return await replacement.capturedSubscriptions == [before, after] && fetched == 2
        }
        #expect(projection.agentsByPane.keys.sorted() == ["w1:p1", "w1:p2"])
        projection.end()
    }

    /// A pane that exited while the app was away: the stale seed is refused,
    /// the Host still connects, and the snapshot installs the panes left.
    @MainActor @Test func aReturnToAnExitedPaneStillConnectsAndConverges() async throws {
        let first = ScriptedTransport(
            snapshot: .fixture(
                agents: [.fixture(paneID: "w1:p1"), .fixture(paneID: "w1:p2")], protocolVersion: 19))
        let replacement = ScriptedTransport(
            snapshot: .fixture(agents: [.fixture(paneID: "w1:p2")], protocolVersion: 19))
        await replacement.setMissingPanes(["w1:p1"])
        let connector = SequencedTransportConnector([first, replacement])
        let globals = HostConsoleProjection.subscriptions(paneIDs: [])
        let before = HostConsoleProjection.subscriptions(
            paneIDs: ["w1:p1", "w1:p2"], protocolVersion: 19)
        let after = HostConsoleProjection.subscriptions(paneIDs: ["w1:p2"], protocolVersion: 19)
        let session = EventsSession(
            subscriptions: globals, connect: { try await connector.connect() }, keepalive: nil)
        let projection = makeProjection(session: session)
        projection.start(isActive: true)
        try await waitUntil("the first connection should install the pane set") {
            let fetched = await first.snapshotFetchCount
            return await first.capturedSubscriptions == [globals, before] && fetched == 2
        }

        await projection.suspend()
        await projection.resume()
        try await waitUntil("the Host should connect and install the panes left") {
            let fetched = await replacement.snapshotFetchCount
            return await replacement.capturedSubscriptions == [before, globals, after] && fetched == 2
        }
        #expect(await connector.connectCount == 2)
        #expect(projection.status == .connected)
        #expect(projection.agentsByPane.keys.sorted() == ["w1:p2"])
        projection.end()
    }

    @Test func successfulConnectPingPublishesRoundTripLatency() async throws {
        let transport = ScriptedTransport()
        let session = makeSession(transport: transport)
        var updates = session.updates.makeAsyncIterator()
        var latencyUpdates = session.latencyUpdates.makeAsyncIterator()

        await session.resume()

        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))
        let latency = await latencyUpdates.next()
        #expect(latency != nil)
        if let latency {
            #expect(latency >= .zero)
        }

        await session.end()
    }

    @Test func terminalStartsBeforeEventSubscriptionIsReady() async throws {
        let first = ScriptedTransport(snapshot: .fixture())
        let replacement = ScriptedTransport(snapshot: .fixture())
        let firstSnapshotGate = ScriptedTransportCallGate()
        let subscriptionGate = ScriptedTransportCallGate()
        let attachGate = ScriptedTransportCallGate()
        await first.gateNextSnapshot(using: firstSnapshotGate)
        await replacement.gateNextSubscription(using: subscriptionGate)
        await replacement.gateNextAttach(using: attachGate)
        let connector = SequencedTransportConnector([first, replacement])
        let session = EventsSession(
            subscriptions: initial,
            connect: { try await connector.connect() },
            reconnectPolicy: ReconnectPolicy(
                initialDelay: .milliseconds(10), multiplier: 2, maxDelay: .milliseconds(50)),
            keepalive: nil)
        let (projection, generationBarrier) = await MainActor.run {
            let barrier = ProjectionGenerationBarrier()
            let projection = HostConsoleProjection(
                host: .fixture(),
                session: session,
                snapshotRetryDelay: .milliseconds(10)
            ) { [barrier] in
                barrier.record()
            }
            barrier.projection = projection
            return (projection, barrier)
        }
        await MainActor.run { projection.start(isActive: true) }
        await firstSnapshotGate.waitForEntry()
        let snapshotsBeforeRecovery = await first.snapshotFetchCount
        await firstSnapshotGate.open()
        await projection.suspend()

        let terminal = Task { @MainActor in
            try await projection.terminalRunner()(
                Self.attachRequest,
                TerminalSessionHandler { attached in
                    await attached.end()
                })
        }
        await projection.resume()
        await subscriptionGate.waitForEntry()
        await attachGate.waitForEntry()
        await generationBarrier.wait(for: 1)

        #expect(await replacement.attachRequests == [Self.attachRequest])
        #expect(await replacement.snapshotFetchCount == 0)
        #expect(await first.snapshotFetchCount == snapshotsBeforeRecovery)
        #expect(await MainActor.run { projection.transportGeneration == 1 })
        await attachGate.open()
        try await terminal.value

        await subscriptionGate.open()
        await MainActor.run { projection.end() }
    }

    @Test func terminalStartsWhileProjectionSnapshotIsStillGated() async throws {
        let transport = ScriptedTransport(snapshot: .fixture())
        let snapshotGate = ScriptedTransportCallGate()
        let attachGate = ScriptedTransportCallGate()
        await transport.gateNextSnapshot(using: snapshotGate)
        await transport.gateNextAttach(using: attachGate)
        let session = makeSession(transport: transport)
        let projection = await MainActor.run {
            HostConsoleProjection(
                host: .fixture(),
                session: session,
                snapshotRetryDelay: .milliseconds(10)
            ) {}
        }
        await MainActor.run { projection.start(isActive: true) }

        await snapshotGate.waitForEntry()
        let terminal = Task { @MainActor in
            try await projection.terminalRunner()(
                Self.attachRequest,
                TerminalSessionHandler { attached in
                    await attached.end()
                })
        }
        await attachGate.waitForEntry()

        #expect(await transport.attachRequests == [Self.attachRequest])
        #expect(await snapshotGate.entryCount == 1)
        await attachGate.open()
        try await terminal.value

        await snapshotGate.open()
        await MainActor.run { projection.end() }
    }

    @Test func terminalWaitsForThePingProvenTransportInstalledAfterItsRequest() async throws {
        let transport = ScriptedTransport()
        let pingGate = ScriptedTransportCallGate()
        let subscriptionGate = ScriptedTransportCallGate()
        let attachSessionGate = ScriptedTransportCallGate()
        await transport.gateNextPing(using: pingGate)
        await transport.gateNextSubscription(using: subscriptionGate)
        await transport.gateNextAttachSession(using: attachSessionGate)
        let (registrations, registrationContinuation) = AsyncStream.makeStream(of: Void.self)
        var registrationIterator = registrations.makeAsyncIterator()
        let session = EventsSession(
            subscriptions: initial,
            connect: { transport },
            reconnectPolicy: ReconnectPolicy(
                initialDelay: .milliseconds(10), multiplier: 2, maxDelay: .milliseconds(50)),
            keepalive: nil,
            terminalWaiterDidRegister: { registrationContinuation.yield() })
        let projection = await MainActor.run {
            HostConsoleProjection(
                host: .fixture(),
                session: session,
                snapshotRetryDelay: .milliseconds(10)
            ) {}
        }
        let terminal = await MainActor.run {
            AttachTerminalStore(
                target: "w1:p1",
                takeover: true,
                transportGeneration: 0,
                runTerminal: projection.terminalRunner())
        }
        await MainActor.run { terminal.viewDidResize(cols: 80, rows: 24) }
        _ = await registrationIterator.next()
        #expect(await transport.attachRequests.isEmpty)
        #expect(await MainActor.run { terminal.status == .connecting })

        await session.resume()
        await pingGate.waitForEntry()
        #expect(await transport.attachRequests.isEmpty)
        await pingGate.open()
        await subscriptionGate.waitForEntry()
        await attachSessionGate.waitForEntry()

        #expect(await transport.attachRequests == [Self.attachRequest])
        #expect(await MainActor.run { terminal.status == .connecting })
        await attachSessionGate.open()
        #expect(await transport.emitAttachOutput(Data("ready".utf8)))
        await terminal.stop()
        #expect(await MainActor.run { terminal.status == .stopped })

        await subscriptionGate.open()
        await MainActor.run { projection.end() }
        registrationContinuation.finish()
    }

    @Test func cancellationRemovesAReadinessWaiterAndReleasesTheTerminalPermit() async throws {
        let transport = ScriptedTransport()
        let subscriptionGate = ScriptedTransportCallGate()
        let attachGate = ScriptedTransportCallGate()
        await transport.gateNextSubscription(using: subscriptionGate)
        await transport.gateNextAttach(using: attachGate)
        let (registrations, registrationContinuation) = AsyncStream.makeStream(of: Void.self)
        var registrationIterator = registrations.makeAsyncIterator()
        let session = EventsSession(
            subscriptions: initial,
            connect: { transport },
            reconnectPolicy: ReconnectPolicy(
                initialDelay: .milliseconds(10), multiplier: 2, maxDelay: .milliseconds(50)),
            keepalive: nil,
            terminalWaiterDidRegister: { registrationContinuation.yield() })
        let cancelled = Task {
            try await session.withTerminalTransport { _, _ in
                Issue.record("a cancelled readiness waiter reached its operation")
            }
        }

        _ = await registrationIterator.next()
        cancelled.cancel()
        await #expect(throws: CancellationError.self) {
            try await cancelled.value
        }

        await session.resume()
        await subscriptionGate.waitForEntry()
        let replacement = Task {
            try await session.withTerminalTransport { transport, generation in
                let attached = try await transport.attachTerminal(Self.attachRequest)
                await attached.end()
                return generation
            }
        }
        await attachGate.waitForEntry()
        await attachGate.open()
        #expect(try await replacement.value == 0)
        #expect(await transport.attachRequests == [Self.attachRequest])

        await subscriptionGate.open()
        await session.end()
        registrationContinuation.finish()
    }

    @Test func aRequestAfterConnectionFailureReceivesTheRealFailure() async throws {
        let transport = ScriptedTransport()
        let failure = TransportError.socketNotFound(path: "/remote/herdr.sock")
        await transport.failPing(atCall: 1, with: failure)
        let session = makeSession(transport: transport)
        var updates = session.updates.makeAsyncIterator()

        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.failed(failure)))

        do {
            try await session.withTerminalTransport { _, _ in
                Issue.record("a failed session handed out a terminal Transport")
            }
        } catch let error as TransportError {
            #expect(error == failure)
        } catch {
            Issue.record("expected \(failure), got \(error)")
        }

        await session.end()
    }

    /// The run loop stops on a failure that leaves the SSH connection up, so a
    /// terminal stays attached to it. When that terminal then loses the socket,
    /// nothing remains to redial, and its reattach must fail with the cause
    /// rather than wait forever behind Reconnecting.
    @Test func aTerminalLostAfterTheRunLoopStoppedFailsInsteadOfWaiting() async throws {
        let transport = ScriptedTransport()
        let failure = TransportError.socketNotFound(path: "/remote/herdr.sock")
        let session = makeSession(transport: transport)
        var updates = session.updates.makeAsyncIterator()
        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))

        await transport.failEventStream(failure)
        #expect(await updates.next() == .status(.failed(failure)))
        await #expect(throws: TransportError.sshUnreachable(detail: "socket cut")) {
            try await session.withTerminalTransport { _, _ in
                throw TransportError.sshUnreachable(detail: "socket cut")
            }
        }

        let reattach = Task {
            try await session.withTerminalTransport { _, _ in
                Issue.record("a stopped session handed out a terminal Transport")
            }
        }
        let watchdog = Task {
            try await Task.sleep(for: .seconds(5))
            reattach.cancel()
        }
        await #expect(throws: failure) { try await reattach.value }
        watchdog.cancel()
        await session.end()
    }

    // MARK: Silent transport replacement

    /// A subscription reinstall that finds the connection degraded replaces
    /// the Transport without announcing anything: the status stays
    /// `.connected` for the whole redial. The fresh-agent flow lands its
    /// first `agent.prompt` inside exactly that window — the launch's new
    /// pane forces the reinstall — and the send used to fail with
    /// `sshUnreachable` while every surface claimed the Host was connected.
    /// A caller now waits for the replacement Transport instead.
    @Test func aRequestWaitsOutTheSilentTransportReplacement() async throws {
        let first = ScriptedTransport(
            serverInfo: ServerInfo(version: "first", protocolVersion: 17))
        let replacement = ScriptedTransport(
            serverInfo: ServerInfo(version: "replacement", protocolVersion: 17))
        let connector = SequencedTransportConnector([first, replacement])
        let connectGate = ScriptedTransportCallGate()
        let session = EventsSession(
            subscriptions: initial,
            connect: {
                let transport = try await connector.connect()
                let dial = await connector.connectCount
                if dial > 1 {
                    await connectGate.waitUntilOpen()
                }
                return transport
            },
            reconnectPolicy: ReconnectPolicy(
                initialDelay: .milliseconds(10), multiplier: 2, maxDelay: .milliseconds(50)),
            keepalive: nil)
        var updates = session.updates.makeAsyncIterator()

        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))

        // The degraded link the events reader has not reported yet: the
        // reinstall's transport check must replace it, silently.
        await first.setConnectionAlive(false)
        await session.updateSubscriptions(updated)
        // Closing the stream does not wait for the run loop to retire its
        // Transport. Arrive during the replacement dial, not on the dying
        // link, where a failed request correctly emits a health warning.
        await connectGate.waitForEntry()

        let probe = Task {
            try await session.withTransport { transport in
                try await transport.ping().version
            }
        }
        // Hold the dial closed long enough that the old fail-fast behavior
        // would already have thrown.
        try await Task.sleep(for: .milliseconds(50))
        await connectGate.open()
        #expect(try await probe.value == "replacement")

        // The deliberate replacement never announced a failure or a new
        // activation; the fresh `.connected` is its only signal. Wait for
        // that acknowledgement before inspecting the installed subscriptions.
        let nextUpdate = await updates.next()
        #expect(nextUpdate == .status(.connected))
        // A fresh transport sees exactly one `events.subscribe`, with the
        // CURRENT set: the `[initial]` capture belongs to `first`, the
        // transport that was replaced. Same contract as the suspend/resume
        // replacement above (`replacement.capturedSubscriptions == [initial]`)
        // — accumulating `[initial, updated]` is the same-transport
        // resubscribe case, not a fresh dial.
        #expect(await replacement.capturedSubscriptions == [updated])
        #expect(await session.transportGeneration == 1)

        await session.end()
    }

    /// The same window, when the replacement dial fails: the waiter must be
    /// released with that real cause at the `.reconnecting` announcement
    /// instead of waiting through the backoff.
    @Test func aRequestWaitingThroughAReplacementFailsWithTheReconnectCause() async throws {
        let first = ScriptedTransport()
        let connector = SequencedTransportConnector([first])
        let session = EventsSession(
            subscriptions: initial,
            connect: {
                let transport = try await connector.connect()
                let dial = await connector.connectCount
                if dial > 1 {
                    throw TransportError.timedOut
                }
                return transport
            },
            reconnectPolicy: ReconnectPolicy(
                initialDelay: .milliseconds(10), multiplier: 2, maxDelay: .milliseconds(50)),
            keepalive: nil)
        var updates = session.updates.makeAsyncIterator()

        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))

        await first.setConnectionAlive(false)
        await session.updateSubscriptions(updated)
        // The run loop must have cleared the dead transport and failed its
        // first dial before the caller arrives, so the caller parks as a
        // transport waiter instead of being handed the stale transport.
        try await Task.sleep(for: .milliseconds(50))

        let probe = Task {
            try await session.withTransport { _ in
                "delivered"
            }
        }
        try await Task.sleep(for: .milliseconds(50))
        await #expect(throws: TransportError.timedOut) { try await probe.value }

        // The release rode the honest `.reconnecting` announcement.
        #expect(
            await updates.next()
                == .status(.reconnecting(
                    attempt: 1,
                    delay: .milliseconds(10),
                    failure: .timedOut)))

        await session.suspend()
        await session.end()
    }

    /// The other half of the degraded-link story: the events reader has not
    /// noticed the dead link yet, so a caller still receives the installed
    /// transport and its operation fails on it. withTransport marks the
    /// transport suspect, lets the run loop redial, and retries once on the
    /// replacement instead of surfacing a phantom unreachable Host.
    @Test func aSendFailedOnADeadTransportRetriesOnTheReplacement() async throws {
        let first = ScriptedTransport(
            serverInfo: ServerInfo(version: "first", protocolVersion: 17))
        let replacement = ScriptedTransport(
            serverInfo: ServerInfo(version: "replacement", protocolVersion: 17))
        let connector = SequencedTransportConnector([first, replacement])
        let connectGate = ScriptedTransportCallGate()
        let session = EventsSession(
            subscriptions: initial,
            connect: {
                let transport = try await connector.connect()
                let dial = await connector.connectCount
                if dial > 1 {
                    await connectGate.waitUntilOpen()
                }
                return transport
            },
            reconnectPolicy: ReconnectPolicy(
                initialDelay: .milliseconds(10), multiplier: 2, maxDelay: .milliseconds(50)),
            keepalive: nil)
        var updates = session.updates.makeAsyncIterator()

        await session.resume()
        // Scripting the dead link before the first dial's ping would race
        // the connect path and fail the dial itself, so arrive connected.
        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))

        // The degraded link its events reader has not reported yet.
        await first.setConnectionAlive(false)
        await first.failPing(
            atCall: 1, with: TransportError.sshUnreachable(detail: "dead link"))

        let probe = Task {
            try await session.withTransport { transport in
                try await transport.ping().version
            }
        }
        // Let the first attempt fail on the dead transport and the retry
        // queue behind the redial.
        try await Task.sleep(for: .milliseconds(50))
        // Force the redial the way the real session's own traffic would: a
        // subscription change ends the stream and the run loop reconnects,
        // releasing the queued retry.
        await session.updateSubscriptions(updated)
        try await Task.sleep(for: .milliseconds(50))
        await connectGate.open()
        #expect(try await probe.value == "replacement")

        await session.end()
    }

    /// A live terminal is often the first to hit the dead link. Its failure
    /// distrusts the installed transport the way a failed request does, so
    /// the run loop redials at once, silently, and the terminal's reattach
    /// rides the replacement instead of the dead link (#523).
    @Test func aTerminalLostOnADeadTransportRedialsForItsReattach() async throws {
        let first = ScriptedTransport(
            serverInfo: ServerInfo(version: "first", protocolVersion: 17))
        let replacement = ScriptedTransport(
            serverInfo: ServerInfo(version: "replacement", protocolVersion: 17))
        let connector = SequencedTransportConnector([first, replacement])
        let session = EventsSession(
            subscriptions: initial,
            connect: { try await connector.connect() },
            reconnectPolicy: ReconnectPolicy(
                initialDelay: .milliseconds(10), multiplier: 2, maxDelay: .milliseconds(50)),
            keepalive: nil)
        var updates = session.updates.makeAsyncIterator()

        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))

        await first.setConnectionAlive(false)
        await #expect(throws: TransportError.sshUnreachable(detail: "dead link")) {
            try await session.withTerminalTransport { _, _ in
                throw TransportError.sshUnreachable(detail: "dead link")
            }
        }

        let reattach = try await session.withTerminalTransport { transport, generation in
            (try await transport.ping().version, generation)
        }
        #expect(reattach.0 == "replacement")
        #expect(reattach.1 == 1)
        #expect(await updates.next() == .connectionHealthChanged)
        #expect(await updates.next() == .status(.connected))
        #expect(!session.isCheckingConnection)

        await session.end()
    }

    /// The replacement is installed, and its waiters resumed, before its
    /// events subscribe returns. A terminal that loses that replacement in
    /// the window finds no stream to end, so the run loop must re-check its
    /// transport after subscribing instead of parking on one nobody trusts.
    @Test(.timeLimit(.minutes(1)))
    func aTransportDistrustedDuringItsSubscribeIsReplaced() async throws {
        let first = ScriptedTransport(
            serverInfo: ServerInfo(version: "first", protocolVersion: 17))
        let second = ScriptedTransport(
            serverInfo: ServerInfo(version: "second", protocolVersion: 17))
        let third = ScriptedTransport(
            serverInfo: ServerInfo(version: "third", protocolVersion: 17))
        let connector = SequencedTransportConnector([first, second, third])
        let session = EventsSession(
            subscriptions: initial,
            connect: { try await connector.connect() },
            reconnectPolicy: ReconnectPolicy(
                initialDelay: .milliseconds(10), multiplier: 2, maxDelay: .milliseconds(50)),
            keepalive: nil)
        var updates = session.updates.makeAsyncIterator()

        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))

        let subscribeGate = ScriptedTransportCallGate()
        await second.gateNextSubscription(using: subscribeGate)
        await first.setConnectionAlive(false)
        await #expect(throws: TransportError.sshUnreachable(detail: "dead link")) {
            try await session.withTerminalTransport { _, _ in
                throw TransportError.sshUnreachable(detail: "dead link")
            }
        }
        await subscribeGate.waitForEntry()

        await #expect(throws: TransportError.sshUnreachable(detail: "dead link")) {
            try await session.withTerminalTransport { transport, _ in
                #expect(try await transport.ping().version == "second")
                throw TransportError.sshUnreachable(detail: "dead link")
            }
        }
        await subscribeGate.open()

        let reattach = try await session.withTerminalTransport { transport, generation in
            (try await transport.ping().version, generation)
        }
        #expect(reattach.0 == "third")
        #expect(reattach.1 == 2)

        await session.end()
    }

    /// Parity with `withTerminalTransport`: after the run loop stopped on an
    /// action-required failure, a Host-scoped RPC reports that cause instead
    /// of a generic unreachable Host.
    @Test func aRequestAfterConnectionFailureReceivesTheRealFailureToo() async throws {
        let transport = ScriptedTransport()
        let failure = TransportError.socketNotFound(path: "/remote/herdr.sock")
        await transport.failPing(atCall: 1, with: failure)
        let session = makeSession(transport: transport)
        var updates = session.updates.makeAsyncIterator()

        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.failed(failure)))

        do {
            try await session.withTransport { _ in
                Issue.record("a failed session handed out a Transport")
            }
        } catch let error as TransportError {
            #expect(error == failure)
        } catch {
            Issue.record("expected \(failure), got \(error)")
        }

        await session.end()
    }

    /// A suspended session has no run loop to install anything: the honest
    /// unreachable failure stays immediate.
    @Test func aRequestOnASuspendedSessionFailsAtOnceWithoutWaiting() async throws {
        let transport = ScriptedTransport()
        let session = makeSession(transport: transport)
        var updates = session.updates.makeAsyncIterator()

        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))

        await session.suspend()
        #expect(await updates.next() == .status(.suspended))

        await #expect(throws: TransportError.sshUnreachable(detail: "The Host is not connected.")) {
            try await session.withTransport { _ in
                Issue.record("a suspended session handed out a Transport")
            }
        }

        await session.end()
    }

    @Test func aNewActivationInvalidatesTheOldReadinessWaiter() async throws {
        let first = ScriptedTransport()
        let second = ScriptedTransport()
        let firstPingGate = ScriptedTransportCallGate()
        let secondSubscriptionGate = ScriptedTransportCallGate()
        let secondAttachGate = ScriptedTransportCallGate()
        await first.gateNextPing(using: firstPingGate)
        await second.gateNextSubscription(using: secondSubscriptionGate)
        await second.gateNextAttach(using: secondAttachGate)
        let connector = SequencedTransportConnector([first, second])
        let (registrations, registrationContinuation) = AsyncStream.makeStream(of: Void.self)
        var registrationIterator = registrations.makeAsyncIterator()
        let session = EventsSession(
            subscriptions: initial,
            connect: { try await connector.connect() },
            reconnectPolicy: ReconnectPolicy(
                initialDelay: .milliseconds(10), multiplier: 2, maxDelay: .milliseconds(50)),
            keepalive: nil,
            terminalWaiterDidRegister: { registrationContinuation.yield() })

        await session.resume()
        await firstPingGate.waitForEntry()
        let stale = Task {
            try await session.withTerminalTransport { transport, _ in
                _ = try await transport.attachTerminal(Self.attachRequest)
                Issue.record("an older activation handed out its Transport")
            }
        }
        _ = await registrationIterator.next()

        await session.retry()
        await #expect(throws: TransportError.cancelled) {
            try await stale.value
        }
        await secondSubscriptionGate.waitForEntry()

        let current = Task {
            try await session.withTerminalTransport { transport, generation in
                let attached = try await transport.attachTerminal(Self.attachRequest)
                await attached.end()
                return generation
            }
        }
        await secondAttachGate.waitForEntry()
        await secondAttachGate.open()
        #expect(try await current.value == 0)
        #expect(await first.attachRequests.isEmpty)
        #expect(await second.attachRequests == [Self.attachRequest])

        await firstPingGate.open()
        await secondSubscriptionGate.open()
        await session.end()
        registrationContinuation.finish()
    }

    @Test func unchangedSetIsANoOp() async throws {
        let transport = ScriptedTransport()
        let session = makeSession(transport: transport)
        var updates = session.updates.makeAsyncIterator()

        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))

        await session.updateSubscriptions(initial)

        #expect(await transport.capturedSubscriptions == [initial])
        await session.end()
    }

    private static let attachRequest = TerminalAttachRequest(
        target: "w1:p1", takeover: true, cols: 80, rows: 24)

    @Test func updateWhileSuspendedTakesEffectOnResume() async throws {
        let transport = ScriptedTransport()
        let session = makeSession(transport: transport)
        var updates = session.updates.makeAsyncIterator()

        await session.updateSubscriptions(updated)
        await session.resume()

        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))
        #expect(await transport.capturedSubscriptions == [updated])
        await session.end()
    }

    /// A pane can exit between the snapshot that produced a subscription set
    /// and the subscribe that carries it. herdr rejects the whole request for
    /// that one entry, which used to fail the connection outright.
    @Test func aPaneThatExitedDuringSubscribeRetriesWithoutSurfacingAFailure() async throws {
        let transport = ScriptedTransport()
        await transport.setMissingPanes(["w1:p1"])
        let session = EventsSession(
            subscriptions: updated,
            connect: { transport },
            reconnectPolicy: ReconnectPolicy(
                initialDelay: .milliseconds(10), multiplier: 2, maxDelay: .milliseconds(50)),
            keepalive: nil)
        var updates = session.updates.makeAsyncIterator()

        await session.resume()

        // Straight to `.connected` after the activation's `.connecting`: the
        // missing-pane retry is immediate and the user never sees a reconnect
        // for what is an ordinary race.
        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))
        #expect(await transport.capturedSubscriptions == [updated, initial])
        #expect(await !transport.isClosed, "the SSH connection must survive the rejection")

        await session.end()
    }

    /// The pane set is snapshot-derived, so a reconnect offers it once and
    /// no more: a pane that dies while the Host is offline would otherwise
    /// wedge every reconnect forever.
    @Test func aDroppedConnectionDiscardsPaneSubscriptionsTheHostRefuses() async throws {
        let transport = ScriptedTransport()
        let session = makeSession(transport: transport)
        var updates = session.updates.makeAsyncIterator()

        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))
        await session.updateSubscriptions(updated)
        #expect(await updates.next() == .status(.connected))

        // The pane exits while the events channel is down.
        await transport.setMissingPanes(["w1:p1"])
        await transport.failEventStream(.channelFailed(detail: "remote closed"))

        guard case .status(.reconnecting) = await updates.next() else {
            Issue.record("a dropped stream should reconnect")
            return
        }
        #expect(await updates.next() == .status(.connected))
        #expect(await transport.capturedSubscriptions == [initial, updated, updated, initial])

        await session.end()
    }

    /// The same guarantee for the explicit Reconnect button, which winds the
    /// session down rather than reconnecting in place.
    @Test func retryAfterADeadPaneDiscardsPaneSubscriptionsTheHostRefuses() async throws {
        let transport = ScriptedTransport()
        let session = makeSession(transport: transport)
        var updates = session.updates.makeAsyncIterator()

        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))
        await session.updateSubscriptions(updated)
        #expect(await updates.next() == .status(.connected))

        await transport.setMissingPanes(["w1:p1"])
        await session.retry()

        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))
        #expect(await transport.capturedSubscriptions == [initial, updated, updated, initial])

        await session.end()
    }

    @Test func retryAnnouncesConnectingBeforeTeardownClosesTheTransport() async throws {
        let first = ScriptedTransport()
        let second = ScriptedTransport()
        let connector = SequencedTransportConnector([first, second])
        let session = EventsSession(
            subscriptions: initial,
            connect: { try await connector.connect() },
            reconnectPolicy: ReconnectPolicy(
                initialDelay: .milliseconds(10), multiplier: 2, maxDelay: .milliseconds(50)),
            keepalive: nil)
        var updates = session.updates.makeAsyncIterator()

        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))

        let closeGate = ScriptedTransportCallGate()
        await first.gateNextClose(using: closeGate)
        let retrying = Task { await session.retry() }
        try await waitUntil("teardown should reach the installed transport") {
            await closeGate.entryCount == 1
        }
        #expect(await updates.next() == .status(.connecting))
        #expect(await !first.isClosed)
        await closeGate.open()
        await retrying.value
        #expect(await updates.next() == .status(.connected))
        #expect(await first.isClosed)
        await session.end()
    }

    @Test func permanentFailureStopsTheReconnectLoop() async throws {
        let connectionAttempts = Mutex(0)
        let session = EventsSession(
            subscriptions: initial,
            connect: { () async throws -> any Transport in
                connectionAttempts.withLock { $0 += 1 }
                throw TransportError.authenticationFailed
            },
            reconnectPolicy: ReconnectPolicy(
                initialDelay: .milliseconds(1), multiplier: 1, maxDelay: .milliseconds(1)),
            keepalive: nil)
        var updates = session.updates.makeAsyncIterator()

        await session.resume()

        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.failed(.authenticationFailed)))
        try await Task.sleep(for: .milliseconds(30))
        #expect(connectionAttempts.withLock { $0 } == 1)

        await session.end()
    }

    @Test func corruptDeviceKeyStopsWithActionRequiredInsteadOfReconnecting() async throws {
        let connectionAttempts = Mutex(0)
        let session = EventsSession(
            subscriptions: initial,
            connect: { () async throws -> any Transport in
                connectionAttempts.withLock { $0 += 1 }
                throw DeviceKeyStoreError.storedKeyCorrupt
            },
            reconnectPolicy: ReconnectPolicy(
                initialDelay: .milliseconds(1), multiplier: 1, maxDelay: .milliseconds(1)),
            keepalive: nil)
        var updates = session.updates.makeAsyncIterator()

        await session.resume()

        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.failed(.deviceKeyCorrupt)))
        try await Task.sleep(for: .milliseconds(30))
        #expect(connectionAttempts.withLock { $0 } == 1)

        await session.end()
    }

    @Test func corruptRSAKeyStopsWithRSARecoveryInsteadOfReconnecting() async throws {
        let connectionAttempts = Mutex(0)
        let session = EventsSession(
            subscriptions: initial,
            connect: { () async throws -> any Transport in
                connectionAttempts.withLock { $0 += 1 }
                throw RSAKeyStoreError.storedKeyCorrupt
            },
            reconnectPolicy: ReconnectPolicy(
                initialDelay: .milliseconds(1), multiplier: 1, maxDelay: .milliseconds(1)),
            keepalive: nil)
        var updates = session.updates.makeAsyncIterator()

        await session.resume()

        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.failed(.rsaKeyCorrupt)))
        try await Task.sleep(for: .milliseconds(30))
        #expect(connectionAttempts.withLock { $0 } == 1)

        await session.end()
    }

    @Test func suspendDoesNotWaitForAStalledConnectionAttempt() async throws {
        let firstTransport = ScriptedTransport()
        let resumedTransport = ScriptedTransport()
        let gate = ScriptedTransportCallGate()
        let connector = StalledFirstConnection(
            gate: gate, first: firstTransport, resumed: resumedTransport)
        let session = EventsSession(
            subscriptions: initial,
            connect: { try await connector.connect() },
            reconnectPolicy: ReconnectPolicy(
                initialDelay: .milliseconds(10), multiplier: 2, maxDelay: .milliseconds(50)),
            keepalive: nil)
        var updates = session.updates.makeAsyncIterator()

        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        try await waitUntil("the first connection should be in flight") {
            await gate.entryCount == 1
        }

        let completion = LifecycleCompletionProbe()
        let suspending = Task {
            await session.suspend()
            await completion.finish()
        }
        try await Task.sleep(for: .milliseconds(100))
        let suspendedPromptly = await completion.isFinished
        #expect(
            suspendedPromptly,
            "suspend must not inherit an unbounded wait from the SSH connection task")
        guard suspendedPromptly else {
            await gate.open()
            await suspending.value
            await session.end()
            return
        }
        await suspending.value
        #expect(await updates.next() == .status(.suspended))

        // A new activation can connect while the abandoned first attempt is
        // still parked. Releasing that stale attempt later only closes its
        // Transport; it cannot replace the current one or emit connected.
        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))
        #expect(await connector.attemptCount == 2)
        #expect(await !resumedTransport.isClosed)

        await gate.open()
        try await waitUntil("the stale connection should be discarded") {
            await firstTransport.isClosed
        }
        #expect(await !resumedTransport.isClosed)

        await session.end()
    }

    /// The opposite race, and the routine one on iOS: a quick
    /// background→foreground bounce lands `resume()` while `suspend()`'s
    /// teardown is still mid-flight. The session serializes lifecycle
    /// transitions itself, so the teardown completes fully before the new
    /// activation dials and the app layer never has to serialize its own
    /// calls. The interleaving is deterministic because the transport's
    /// `close()` is gated by the test, pinning `suspend()` inside its
    /// teardown when `resume()` is issued.
    @Test func resumeRacingIntoSuspendTeardownWaitsForTeardownToFinish() async throws {
        let first = ScriptedTransport()
        let second = ScriptedTransport()
        let closeGate = ScriptedTransportCallGate()
        await first.gateNextClose(using: closeGate)
        let connector = SequencedTransportConnector([first, second])
        let session = EventsSession(
            subscriptions: initial,
            connect: { try await connector.connect() },
            reconnectPolicy: ReconnectPolicy(
                initialDelay: .milliseconds(10), multiplier: 2, maxDelay: .milliseconds(50)),
            keepalive: nil)
        var updates = session.updates.makeAsyncIterator()

        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))

        let suspending = Task { await session.suspend() }
        try await waitUntil("the teardown should park inside the transport close") {
            await closeGate.entryCount == 1
        }
        let resuming = Task { await session.resume() }
        // The bounce must not jump the queue: no new dial while the teardown
        // is parked at the gated close.
        try await Task.sleep(for: .milliseconds(200))
        #expect(await connector.connectCount == 1)

        await closeGate.open()
        await suspending.value
        await resuming.value

        #expect(await updates.next() == .status(.suspended))
        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))
        #expect(await connector.connectCount == 2)
        #expect(await first.isClosed)
        #expect(await !second.isClosed)

        // The run loop reference survived the bounce: end() still tears the
        // second transport down — nothing leaks.
        await session.end()
        #expect(await updates.next() == .status(.ended))
        #expect(await updates.next() == nil)
        #expect(await second.isClosed)
    }

    private func waitUntil(
        _ message: String,
        timeout: Duration = .seconds(15),
        sourceLocation: SourceLocation = #_sourceLocation,
        condition: @escaping @Sendable () async -> Bool
    ) async throws {
        var budget = PollBudget(timeout)
        while budget.hasTimeLeft {
            if await condition() { return }
            try await budget.nextPoll()
        }
        if await condition() { return }
        Issue.record(Comment(rawValue: message), sourceLocation: sourceLocation)
    }
}

@MainActor
private final class ProjectionGenerationBarrier {
    weak var projection: HostConsoleProjection?
    private var waiters: [
        (generation: UInt64, continuation: CheckedContinuation<Void, Never>)
    ] = []

    func record() {
        guard let generation = projection?.transportGeneration else { return }
        let reached = waiters.filter { generation >= $0.generation }
        waiters.removeAll { generation >= $0.generation }
        for waiter in reached {
            waiter.continuation.resume()
        }
    }

    func wait(for generation: UInt64) async {
        guard let current = projection?.transportGeneration, current < generation else {
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append((generation, continuation))
        }
    }
}

private actor LifecycleCompletionProbe {
    private(set) var isFinished = false

    func finish() {
        isFinished = true
    }
}

private actor StalledFirstConnection {
    private let gate: ScriptedTransportCallGate
    private let first: ScriptedTransport
    private let resumed: ScriptedTransport
    private(set) var attemptCount = 0

    init(
        gate: ScriptedTransportCallGate,
        first: ScriptedTransport,
        resumed: ScriptedTransport
    ) {
        self.gate = gate
        self.first = first
        self.resumed = resumed
    }

    func connect() async throws -> any Transport {
        attemptCount += 1
        if attemptCount == 1 {
            await gate.waitUntilOpen()
            return first
        }
        return resumed
    }
}

/// Stop Connecting: a Host whose connect is stuck (an Overlay Network still
/// coming up) can be stopped without waiting for the timeout.
@Suite("EventsSession cancel connecting")
struct EventsSessionCancelConnectingTests {
    @Test func aStuckConnectStopsAtOnceAsPausedAndRetryDialsAgain() async throws {
        let attempts = AttemptCounter()
        let session = EventsSession(
            subscriptions: [.global(.paneAgentDetected)],
            connect: {
                attempts.count.withLock { $0 += 1 }
                // Ignores cancellation, like a native dial.
                await Task.detached { try? await Task.sleep(for: .seconds(20)) }.value
                throw TransportError.timedOut
            },
            keepalive: nil)
        var updates = session.updates.makeAsyncIterator()

        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        var firstAttemptBudget = PollBudget(.seconds(15))
        while firstAttemptBudget.hasTimeLeft, attempts.count.withLock({ $0 }) == 0 {
            try await firstAttemptBudget.nextPoll()
        }

        let cancelled = ContinuousClock.now
        await session.cancelConnecting()
        #expect(ContinuousClock.now - cancelled < .seconds(10))
        #expect(await updates.next() == .status(.suspended))

        await session.retry()
        #expect(await updates.next() == .status(.connecting))
        var secondAttemptBudget = PollBudget(.seconds(15))
        while secondAttemptBudget.hasTimeLeft, attempts.count.withLock({ $0 }) < 2 {
            try await secondAttemptBudget.nextPoll()
        }
        #expect(attempts.count.withLock { $0 } == 2)
        await session.end()
    }
}

private final class AttemptCounter: Sendable {
    let count = Mutex(0)
}
