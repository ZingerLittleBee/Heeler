import Foundation
import Synchronization
import Testing

@testable import HeelerCore
@testable import HeelerChatCore
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport

private final class ManualClock: Sendable {
    private let instant = Mutex(ContinuousClock.now)

    var now: ContinuousClock.Instant { instant.withLock { $0 } }

    func advance(_ duration: Duration) {
        instant.withLock { $0 = $0.advanced(by: duration) }
    }
}

private final class StampSource: Sendable {
    private let current: Mutex<ConnectionStamp>
    private let reads = Mutex(0)

    init(_ stamp: ConnectionStamp) {
        current = Mutex(stamp)
    }

    var readCount: Int { reads.withLock { $0 } }

    func set(_ stamp: ConnectionStamp) {
        current.withLock { $0 = stamp }
    }

    func read() -> ConnectionStamp {
        reads.withLock { $0 += 1 }
        return current.withLock { $0 }
    }
}

private let wifi = NetworkPathChanges.Signature(
    isSatisfied: true, interfaces: ["wifi:en0"], gateways: ["192.168.1.1"], defaultInterface: "en0")
private let cellular = NetworkPathChanges.Signature(
    isSatisfied: true, interfaces: ["cellular:pdp_ip0"], gateways: [], defaultInterface: "pdp_ip0")

@Suite("EventsSession parked connection", .timeLimit(.minutes(1)))
struct EventsSessionParkedConnectionTests {
    private let subscriptions: [EventSubscription] = [.global(.paneAgentDetected)]

    private func makeSession(
        connector: SequencedTransportConnector,
        stamps: StampSource,
        clock: ManualClock = ManualClock(),
        policy: Bool = true,
        sleep: @escaping EventsSession.Sleep = { try await Task.sleep(for: $0) }
    ) -> EventsSession {
        EventsSession(
            subscriptions: subscriptions,
            connect: { try await connector.connect() },
            reconnectPolicy: ReconnectPolicy(
                initialDelay: .milliseconds(10), multiplier: 2, maxDelay: .milliseconds(50)),
            keepalive: nil,
            parkedConnection: policy
                ? ParkedConnectionPolicy(
                    probeTimeout: .seconds(3), maxAge: .seconds(300),
                    stamp: { _ in stamps.read() })
                : nil,
            now: { clock.now },
            sleep: sleep)
    }

    private func connect(_ session: EventsSession) async throws -> AsyncStream<EventsSessionUpdate>.Iterator {
        var updates = session.updates.makeAsyncIterator()
        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))
        return updates
    }

    private func suspend(
        _ session: EventsSession, _ updates: inout AsyncStream<EventsSessionUpdate>.Iterator
    ) async {
        await session.suspend()
        #expect(await updates.next() == .status(.suspended))
    }

    private func returnToForeground(
        _ session: EventsSession, _ updates: inout AsyncStream<EventsSessionUpdate>.Iterator
    ) async {
        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))
    }

    @Test func suspendKeepsTheConnectionOpenAndReturnReusesItWithoutADial() async throws {
        let first = ScriptedTransport()
        let second = ScriptedTransport()
        let connector = SequencedTransportConnector([first, second])
        let stamps = StampSource(ConnectionStamp(path: wifi, overlayEpoch: nil))
        let session = makeSession(connector: connector, stamps: stamps)
        var updates = try await connect(session)

        await suspend(session, &updates)
        #expect(await connector.connectCount == 1)
        #expect(await !first.isClosed)
        #expect(await first.pingCount == 1)

        await returnToForeground(session, &updates)
        #expect(await connector.connectCount == 1)
        #expect(await !first.isClosed)
        #expect(await first.pingCount == 2)
        #expect(session.currentLatency != nil)
        _ = try await session.withTransport { try await $0.ping() }
        #expect(await first.pingCount == 3)
        #expect(await !second.isClosed)
        #expect(await second.pingCount == 0)

        await session.end()
    }

    @Test func aReusedConnectionSubscribesAgainAndEmitsEvents() async throws {
        let first = ScriptedTransport()
        let connector = SequencedTransportConnector([first])
        let stamps = StampSource(ConnectionStamp(path: wifi, overlayEpoch: nil))
        let session = makeSession(connector: connector, stamps: stamps)
        var updates = try await connect(session)
        let generationBefore = session.currentTransportGeneration

        await suspend(session, &updates)
        await returnToForeground(session, &updates)

        #expect(await first.capturedSubscriptions.count == 2)
        #expect(session.currentTransportGeneration != generationBefore)
        await session.end()
    }

    @Test func theParkedConnectionIsNotHandedToCallersWhileSuspended() async throws {
        let first = ScriptedTransport()
        let connector = SequencedTransportConnector([first])
        let stamps = StampSource(ConnectionStamp(path: wifi, overlayEpoch: nil))
        let session = makeSession(connector: connector, stamps: stamps)
        var updates = try await connect(session)

        await suspend(session, &updates)

        await #expect(throws: (any Error).self) {
            try await session.withTransport { try await $0.ping() }
        }
        #expect(await first.pingCount == 1)
        #expect(await !first.isClosed)
        await session.end()
    }

    @Test func aProbeThatFailsAbandonsTheParkedConnectionAndRedials() async throws {
        let first = ScriptedTransport()
        let second = ScriptedTransport()
        await first.failPing(atCall: 2, with: .timedOut)
        let connector = SequencedTransportConnector([first, second])
        let stamps = StampSource(ConnectionStamp(path: wifi, overlayEpoch: nil))
        let session = makeSession(connector: connector, stamps: stamps)
        var updates = try await connect(session)

        await suspend(session, &updates)
        await returnToForeground(session, &updates)

        #expect(await first.pingCount == 2)
        #expect(await first.isClosed)
        #expect(await connector.connectCount == 2)
        #expect(await second.pingCount >= 1)
        await session.end()
    }

    @Test func aProbeThatNeverAnswersIsGivenUpOnAtItsDeadline() async throws {
        let first = ScriptedTransport()
        let second = ScriptedTransport()
        let gate = ScriptedTransportCallGate()
        let connector = SequencedTransportConnector([first, second])
        let stamps = StampSource(ConnectionStamp(path: wifi, overlayEpoch: nil))
        let session = makeSession(
            connector: connector, stamps: stamps,
            sleep: { duration in
                if duration == .seconds(3) { return }
                try await Task.sleep(for: duration)
            })
        var updates = try await connect(session)

        await suspend(session, &updates)
        await first.gateNextPing(using: gate)
        await returnToForeground(session, &updates)
        await gate.open()

        #expect(await first.isClosed)
        #expect(await connector.connectCount == 2)
        await session.end()
    }

    @Test func aParkedConnectionPastItsMaximumAgeRedialsWithoutAProbe() async throws {
        let first = ScriptedTransport()
        let second = ScriptedTransport()
        let connector = SequencedTransportConnector([first, second])
        let clock = ManualClock()
        let stamps = StampSource(ConnectionStamp(path: wifi, overlayEpoch: nil))
        let session = makeSession(connector: connector, stamps: stamps, clock: clock)
        var updates = try await connect(session)

        await suspend(session, &updates)
        clock.advance(.seconds(301))
        await returnToForeground(session, &updates)

        #expect(await first.pingCount == 1)
        #expect(await first.isClosed)
        #expect(await connector.connectCount == 2)
        await session.end()
    }

    @Test func aParkedConnectionJustInsideItsMaximumAgeIsProbedAndReused() async throws {
        let first = ScriptedTransport()
        let connector = SequencedTransportConnector([first])
        let clock = ManualClock()
        let stamps = StampSource(ConnectionStamp(path: wifi, overlayEpoch: nil))
        let session = makeSession(connector: connector, stamps: stamps, clock: clock)
        var updates = try await connect(session)

        await suspend(session, &updates)
        clock.advance(.seconds(300))
        await returnToForeground(session, &updates)

        #expect(await first.pingCount == 2)
        #expect(await connector.connectCount == 1)
        await session.end()
    }

    @Test(arguments: [
        ConnectionStamp(path: cellular, overlayEpoch: nil),
        ConnectionStamp(path: nil, overlayEpoch: nil),
        ConnectionStamp(path: wifi, overlayEpoch: 1),
    ])
    func aChangedStampRedialsWithoutAProbe(changed: ConnectionStamp) async throws {
        let first = ScriptedTransport()
        let second = ScriptedTransport()
        let connector = SequencedTransportConnector([first, second])
        let stamps = StampSource(ConnectionStamp(path: wifi, overlayEpoch: nil))
        let session = makeSession(connector: connector, stamps: stamps)
        var updates = try await connect(session)

        await suspend(session, &updates)
        stamps.set(changed)
        await returnToForeground(session, &updates)

        #expect(await first.pingCount == 1)
        #expect(await first.isClosed)
        #expect(await connector.connectCount == 2)
        await session.end()
    }

    @Test func anOverlayEpochThatMovedOnRedialsWithoutAProbe() async throws {
        let first = ScriptedTransport()
        let second = ScriptedTransport()
        let connector = SequencedTransportConnector([first, second])
        let stamps = StampSource(ConnectionStamp(path: wifi, overlayEpoch: 4))
        let session = makeSession(connector: connector, stamps: stamps)
        var updates = try await connect(session)

        await suspend(session, &updates)
        stamps.set(ConnectionStamp(path: wifi, overlayEpoch: 5))
        await returnToForeground(session, &updates)

        #expect(await first.pingCount == 1)
        #expect(await first.isClosed)
        #expect(await connector.connectCount == 2)
        await session.end()
    }

    @Test func aPathThatCannotBeReadOnEitherSideRedialsWithoutAProbe() async throws {
        let first = ScriptedTransport()
        let second = ScriptedTransport()
        let connector = SequencedTransportConnector([first, second])
        let stamps = StampSource(ConnectionStamp(path: nil, overlayEpoch: 7))
        let session = makeSession(connector: connector, stamps: stamps)
        var updates = try await connect(session)

        await suspend(session, &updates)
        await returnToForeground(session, &updates)

        #expect(await first.pingCount == 1)
        #expect(await first.isClosed)
        #expect(await connector.connectCount == 2)
        await session.end()
    }

    @Test func theStampIsTakenWhenTheConnectionIsEstablishedNotWhenItIsParked() async throws {
        let first = ScriptedTransport()
        let second = ScriptedTransport()
        let connector = SequencedTransportConnector([first, second])
        let stamps = StampSource(ConnectionStamp(path: wifi, overlayEpoch: nil))
        let session = makeSession(connector: connector, stamps: stamps)
        var updates = try await connect(session)
        while stamps.readCount < 1 { await Task.yield() }

        stamps.set(ConnectionStamp(path: cellular, overlayEpoch: nil))
        await suspend(session, &updates)
        await returnToForeground(session, &updates)

        #expect(await first.pingCount == 1)
        #expect(await first.isClosed)
        #expect(await connector.connectCount == 2)
        await session.end()
    }

    @Test func aReusedConnectionKeepsTheStampItWasEstablishedWith() async throws {
        let first = ScriptedTransport()
        let second = ScriptedTransport()
        let connector = SequencedTransportConnector([first, second])
        let stamps = StampSource(ConnectionStamp(path: wifi, overlayEpoch: nil))
        let session = makeSession(connector: connector, stamps: stamps)
        var updates = try await connect(session)

        await suspend(session, &updates)
        await returnToForeground(session, &updates)
        #expect(await connector.connectCount == 1)

        stamps.set(ConnectionStamp(path: cellular, overlayEpoch: nil))
        await suspend(session, &updates)
        await returnToForeground(session, &updates)

        #expect(await connector.connectCount == 2)
        #expect(await first.isClosed)
        await session.end()
    }

    @Test func anOverlayEpochThatMovesDuringTheProbeRedials() async throws {
        let first = ScriptedTransport()
        let second = ScriptedTransport()
        let gate = ScriptedTransportCallGate()
        let connector = SequencedTransportConnector([first, second])
        let stamps = StampSource(ConnectionStamp(path: wifi, overlayEpoch: 4))
        let session = makeSession(connector: connector, stamps: stamps)
        var updates = try await connect(session)

        await suspend(session, &updates)
        await first.gateNextPing(using: gate)
        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        await gate.waitForEntry()
        stamps.set(ConnectionStamp(path: wifi, overlayEpoch: 5))
        await gate.open()

        #expect(await updates.next() == .status(.connected))
        #expect(await first.isClosed)
        #expect(await connector.connectCount == 2)
        await session.end()
    }

    @Test func aSuspendDuringTheReturnProbeAbandonsTheCandidateAndTheNextReturnDials() async throws {
        let first = ScriptedTransport()
        let second = ScriptedTransport()
        let gate = ScriptedTransportCallGate()
        let connector = SequencedTransportConnector([first, second])
        let stamps = StampSource(ConnectionStamp(path: wifi, overlayEpoch: nil))
        let session = makeSession(connector: connector, stamps: stamps)
        var updates = try await connect(session)

        await suspend(session, &updates)
        await first.gateNextPing(using: gate)
        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        await gate.waitForEntry()
        await session.suspend()
        #expect(await updates.next() == .status(.suspended))
        await gate.open()
        while await !first.isClosed { await Task.yield() }

        await returnToForeground(session, &updates)
        #expect(await connector.connectCount == 2)
        await session.end()
    }

    @Test func aSuspendRightAfterResumeLeavesNoConnectionOpen() async throws {
        let first = ScriptedTransport()
        let second = ScriptedTransport()
        let connector = SequencedTransportConnector([first, second])
        let stamps = StampSource(ConnectionStamp(path: wifi, overlayEpoch: nil))
        let session = makeSession(connector: connector, stamps: stamps)
        var updates = try await connect(session)

        await suspend(session, &updates)
        await session.resume()
        await session.suspend()
        await session.end()

        #expect(await first.isClosed)
        if await connector.connectCount == 2 {
            #expect(await second.isClosed)
        }
    }

    @Test func aTerminalInUseKeepsTheConnectionFromBeingParked() async throws {
        let first = ScriptedTransport()
        let second = ScriptedTransport()
        let gate = ScriptedTransportCallGate()
        let connector = SequencedTransportConnector([first, second])
        let stamps = StampSource(ConnectionStamp(path: wifi, overlayEpoch: nil))
        let session = makeSession(connector: connector, stamps: stamps)
        var updates = try await connect(session)

        let terminal = Task {
            try await session.withTerminalTransport { _, _ in await gate.waitUntilOpen() }
        }
        await gate.waitForEntry()
        let suspension = Task { await session.suspend() }
        while await !first.isClosed { await Task.yield() }
        await gate.open()
        _ = try await terminal.value
        await suspension.value
        #expect(await updates.next() == .status(.suspended))

        await returnToForeground(session, &updates)
        #expect(await connector.connectCount == 2)
        await session.end()
    }

    @Test func aRequestInFlightKeepsTheConnectionFromBeingParked() async throws {
        let first = ScriptedTransport()
        let gate = ScriptedTransportCallGate()
        let connector = SequencedTransportConnector([first])
        let stamps = StampSource(ConnectionStamp(path: wifi, overlayEpoch: nil))
        let session = makeSession(connector: connector, stamps: stamps)
        var updates = try await connect(session)

        let request = Task {
            try await session.withTransport { _ in await gate.waitUntilOpen() }
        }
        await gate.waitForEntry()
        await session.suspend()
        #expect(await updates.next() == .status(.suspended))

        #expect(await first.isClosed)
        await gate.open()
        _ = try? await request.value
        await session.end()
    }

    @Test func releasingTheParkedConnectionClosesItAndTheNextReturnDials() async throws {
        let first = ScriptedTransport()
        let second = ScriptedTransport()
        let connector = SequencedTransportConnector([first, second])
        let stamps = StampSource(ConnectionStamp(path: wifi, overlayEpoch: nil))
        let session = makeSession(connector: connector, stamps: stamps)
        var updates = try await connect(session)

        await suspend(session, &updates)
        #expect(await !first.isClosed)
        await session.releaseParkedConnection()
        #expect(await first.isClosed)

        await returnToForeground(session, &updates)
        #expect(await connector.connectCount == 2)
        #expect(await first.pingCount == 1)
        await session.end()
    }

    @Test func releasingWhileConnectedLeavesTheLiveConnectionAlone() async throws {
        let first = ScriptedTransport()
        let connector = SequencedTransportConnector([first])
        let stamps = StampSource(ConnectionStamp(path: wifi, overlayEpoch: nil))
        let session = makeSession(connector: connector, stamps: stamps)
        _ = try await connect(session)

        await session.releaseParkedConnection()

        #expect(await !first.isClosed)
        await session.end()
    }

    @Test func aReusedConnectionWhosePaneExitedWhileAwayResubscribesWithoutItOnTheSameConnection() async throws {
        let first = ScriptedTransport()
        let connector = SequencedTransportConnector([first])
        let stamps = StampSource(ConnectionStamp(path: wifi, overlayEpoch: nil))
        let session = makeSession(connector: connector, stamps: stamps)
        var updates = try await connect(session)
        let seeded = subscriptions + [.pane(.agentStatusChanged, paneID: "w1:p1")]
        await session.updateSubscriptions(seeded)
        while await first.capturedSubscriptions.last != seeded { await Task.yield() }
        await first.setMissingPanes(["w1:p1"])

        await session.suspend()
        await session.resume()
        while let update = await updates.next() {
            if case .status(.connected) = update, await first.capturedSubscriptions.count >= 4 { break }
        }

        #expect(await connector.connectCount == 1)
        #expect(await !first.isClosed)
        #expect(await first.capturedSubscriptions.last == subscriptions)
        await session.end()
    }

    @Test func aSubscribeThatTimesOutOnAReusedConnectionAbandonsItAndRedials() async throws {
        let first = ScriptedTransport()
        let second = ScriptedTransport()
        let connector = SequencedTransportConnector([first, second])
        let stamps = StampSource(ConnectionStamp(path: wifi, overlayEpoch: nil))
        let session = makeSession(connector: connector, stamps: stamps)
        var updates = try await connect(session)

        await suspend(session, &updates)
        await first.failNextSubscription(with: .timedOut)
        await session.resume()
        while let update = await updates.next() {
            if case .status(.connected) = update { break }
        }

        #expect(await first.isClosed)
        #expect(await connector.connectCount == 2)
        await session.end()
    }

    @Test func aConnectionThatIsNotConnectedAtSuspendIsClosedAsToday() async throws {
        let first = ScriptedTransport()
        let second = ScriptedTransport()
        let connector = SequencedTransportConnector([first, second])
        let stamps = StampSource(ConnectionStamp(path: wifi, overlayEpoch: nil))
        let session = makeSession(connector: connector, stamps: stamps)
        var updates = try await connect(session)

        await first.setConnectionAlive(false)
        await suspend(session, &updates)

        #expect(await first.isClosed)
        await returnToForeground(session, &updates)
        #expect(await connector.connectCount == 2)
        #expect(await first.pingCount == 1)
        await session.end()
    }

    @Test func endClosesAParkedConnection() async throws {
        let first = ScriptedTransport()
        let connector = SequencedTransportConnector([first])
        let stamps = StampSource(ConnectionStamp(path: wifi, overlayEpoch: nil))
        let session = makeSession(connector: connector, stamps: stamps)
        var updates = try await connect(session)

        await suspend(session, &updates)
        #expect(await !first.isClosed)
        await session.end()

        #expect(await updates.next() == .status(.ended))
        #expect(await first.isClosed)
    }

    @Test func retryClosesAParkedConnectionAndDials() async throws {
        let first = ScriptedTransport()
        let second = ScriptedTransport()
        let connector = SequencedTransportConnector([first, second])
        let stamps = StampSource(ConnectionStamp(path: wifi, overlayEpoch: nil))
        let session = makeSession(connector: connector, stamps: stamps)
        var updates = try await connect(session)

        await suspend(session, &updates)
        await session.retry()

        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))
        #expect(await first.isClosed)
        #expect(await first.pingCount == 1)
        #expect(await connector.connectCount == 2)
        await session.end()
    }

    @Test func aSecondSuspendKeepsTheConnectionParkedByTheFirst() async throws {
        let first = ScriptedTransport()
        let connector = SequencedTransportConnector([first])
        let stamps = StampSource(ConnectionStamp(path: wifi, overlayEpoch: nil))
        let session = makeSession(connector: connector, stamps: stamps)
        var updates = try await connect(session)

        await suspend(session, &updates)
        await session.suspend()

        #expect(await !first.isClosed)
        await returnToForeground(session, &updates)
        #expect(await connector.connectCount == 1)
        await session.end()
    }

    @Test func withoutAPolicySuspendClosesTheConnectionAsToday() async throws {
        let first = ScriptedTransport()
        let second = ScriptedTransport()
        let connector = SequencedTransportConnector([first, second])
        let stamps = StampSource(ConnectionStamp(path: wifi, overlayEpoch: nil))
        let session = makeSession(connector: connector, stamps: stamps, policy: false)
        var updates = try await connect(session)

        await suspend(session, &updates)
        #expect(await first.isClosed)

        await returnToForeground(session, &updates)
        #expect(await connector.connectCount == 2)
        #expect(await first.pingCount == 1)
        #expect(stamps.readCount == 0)
        await session.end()
    }
}
