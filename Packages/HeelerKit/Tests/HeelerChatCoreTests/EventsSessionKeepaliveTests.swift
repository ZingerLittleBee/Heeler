import Foundation
import Testing

@testable import HeelerCore
@testable import HeelerChatCore
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport
import HeelerExtensionCore

/// The events session's application-level keepalive (#18): the herdr ping is
/// the authoritative health check, so an idle stream keeps generating one, an
/// active stream suppresses it, and a ping the connection never answers means
/// the whole connection is dead rather than healthy. The Transport seam is
/// scripted here because the loop under test is the session's, not the SSH
/// backend's — a real Transport contributes only the `.timedOut` it raises at
/// its own request deadline.
/// A session whose keepalive stopped working simply never emits again, so the
/// suite is bounded: a dead loop must fail these tests rather than block the
/// run waiting for a status that will not arrive.
@Suite("EventsSession keepalive", .timeLimit(.minutes(1)))
struct EventsSessionKeepaliveTests {
    private let subscriptions: [EventSubscription] = [.global(.paneAgentDetected)]

    private func makeSession(
        connector: SequencedTransportConnector,
        keepalive: KeepalivePolicy,
        now: @escaping EventsSession.Now = { .now },
        sleep: @escaping EventsSession.Sleep = { try await Task.sleep(for: $0) }
    ) -> EventsSession {
        EventsSession(
            subscriptions: subscriptions,
            connect: { try await connector.connect() },
            reconnectPolicy: ReconnectPolicy(
                initialDelay: .milliseconds(10), multiplier: 2, maxDelay: .milliseconds(50)),
            keepalive: keepalive,
            now: now,
            sleep: sleep)
    }

    @Test func uncertainCoreMutationIsNotReplayedOrRedialed() async throws {
        let first = ScriptedTransport()
        let replacement = ScriptedTransport()
        let connector = SequencedTransportConnector([first, replacement])
        let session = EventsSession(
            subscriptions: subscriptions, connect: { try await connector.connect() }, keepalive: nil)
        var updates = session.updates.makeAsyncIterator()
        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))
        let attempts = CoreMutationAttemptCounter()
        do {
            let _: Void = try await session.withTransport { transport in
                await attempts.record()
                // The server may have accepted this mutation before its
                // acknowledgement was lost. A replay would duplicate it.
                _ = try await transport.promptAgent(.init(target: "t3", text: "one mutation"))
                throw TransportError.coreMutationOutcomeUnknown
            }
            Issue.record("the uncertain mutation must surface its outcome")
        } catch {
            #expect(error as? TransportError == .coreMutationOutcomeUnknown)
        }
        #expect(await attempts.count == 1)
        #expect(await connector.connectCount == 1)
        #expect(await first.agentPromptParams.count == 1)
        #expect(await replacement.agentPromptParams.isEmpty)
        #expect(await !first.isClosed)
        // The ambiguity is not a broken connection: ordinary reads still
        // use the installed transport and the next action stays user-owned.
        _ = try await session.withTransport { try await $0.ping() }
        #expect(await connector.connectCount == 1)
        #expect(await first.pingCount == 2)
        await session.end()
    }

    @Test func keepalivePingsFlowWhileIdleAndAPingTimeoutForcesReconnect() async throws {
        let first = ScriptedTransport()
        let second = ScriptedTransport()
        // Ping 1 is the connect path and ping 2 the first keepalive; the
        // second keepalive is the one the connection swallows whole.
        await first.failPing(atCall: 3, with: .timedOut)
        let connector = SequencedTransportConnector([first, second])
        let session = makeSession(
            connector: connector,
            keepalive: KeepalivePolicy(interval: .milliseconds(50)))
        var updates = session.updates.makeAsyncIterator()

        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))

        guard case .status(.reconnecting(let attempt, _, let failure)) = await updates.next()
        else {
            Issue.record("expected a .reconnecting transition after the unanswered ping")
            await session.end()
            return
        }
        #expect(attempt == 1)
        #expect(failure == .timedOut)
        #expect(await updates.next() == .status(.connected))

        // The idle stream generated its own liveness traffic: the connect
        // ping, one answered keepalive, then the unanswered one.
        #expect(await first.pingCount == 3)
        // A hung ping distrusts the whole connection, not just the channel:
        // the old transport is closed and a fresh one is dialed and pinged
        // before the resubscribe.
        #expect(await connector.connectCount == 2)
        #expect(await first.isClosed)
        #expect(await second.pingCount >= 1)
        #expect(await second.capturedSubscriptions == [subscriptions])

        await session.end()
    }

    @Test func keepaliveSkipsPingsWhileEventsProveTheConnectionAlive() async throws {
        let clock = ManualClock()
        let transport = ScriptedTransport()
        let connector = SequencedTransportConnector([transport])
        let interval: Duration = .milliseconds(200)
        let session = makeSession(
            connector: connector,
            keepalive: KeepalivePolicy(interval: interval),
            now: { clock.clock.now() },
            sleep: clock.parkedSleep(for:))
        var updates = session.updates.makeAsyncIterator()

        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))
        #expect(await clock.parks(for: interval))

        for index in 1...2 {
            clock.advance(.milliseconds(100))
            let emitted = await transport.emit(
                .agentStatusChanged(paneID: "w1:p\(index)", status: .working))
            #expect(emitted)
            guard case .event = await updates.next() else {
                Issue.record("expected an event")
                await session.end()
                return
            }
            clock.advance(.milliseconds(100))
            #expect(await clock.parks(for: interval))
        }

        #expect(await transport.pingCount == 1)

        clock.advance(interval)
        try await waitUntil("an idle stream should resume keepalive pings") {
            await transport.pingCount >= 2
        }
        #expect(await connector.connectCount == 1)
        #expect(await !transport.isClosed)

        await session.end()
    }

    @Test func requestTimeoutKeepsAConnectionThatStillAnswersWithoutReplayingTheRequest() async throws {
        let first = ScriptedTransport()
        let replacement = ScriptedTransport()
        await first.setPaneReadFailure(.timedOut)
        await replacement.setPaneReadFailure(.timedOut)
        let connector = SequencedTransportConnector([first, replacement])
        let session = EventsSession(
            subscriptions: subscriptions,
            connect: { try await connector.connect() },
            keepalive: nil)
        var updates = session.updates.makeAsyncIterator()
        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))

        await #expect(throws: TransportError.timedOut) {
            try await session.withTransport {
                try await $0.readPane(PaneReadParams(paneID: "w1:p1", source: .recent))
            }
        }
        #expect(await connector.connectCount == 1)
        #expect(await !first.isClosed)
        #expect(await first.paneReadParams.count == 1)
        #expect(await replacement.paneReadParams.isEmpty)
        await session.end()
    }

    /// herdr closes an accepted API socket after five seconds without a request
    /// line, so a stall can end one channel while the SSH connection survives.
    @Test func probeRetriesAClosedChannelWithoutReplacingTheConnection() async throws {
        let transport = ScriptedTransport()
        let connector = SequencedTransportConnector([transport, ScriptedTransport()])
        let session = makeSession(
            connector: connector,
            keepalive: KeepalivePolicy(
                interval: .seconds(60), warningDelay: .seconds(5), timeout: .seconds(5),
                probeRetryDelay: .milliseconds(10)))
        var updates = session.updates.makeAsyncIterator()
        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))

        await transport.failPing(atCall: 2, with: .channelFailed(detail: "closed before a reply"))
        #expect(await session.startRevalidation()?.value == true)
        #expect(await transport.pingCount == 3)
        #expect(await connector.connectCount == 1)
        #expect(await !transport.isClosed)
        await session.end()
    }

    /// A terminal write can run out its deadline behind a stalled link while the
    /// SSH connection survives, and the terminal then reattaches on that connection.
    @Test func aTerminalTimeoutKeepsAConnectionThatStillAnswers() async throws {
        let transport = ScriptedTransport()
        let connector = SequencedTransportConnector([transport, ScriptedTransport()])
        let session = makeSession(
            connector: connector, keepalive: KeepalivePolicy(interval: .seconds(60)))
        var updates = session.updates.makeAsyncIterator()
        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))

        await #expect(throws: TransportError.timedOut) {
            try await session.withTerminalTransport { _, _ in throw TransportError.timedOut }
        }

        #expect(await connector.connectCount == 1)
        #expect(await !transport.isClosed)
        #expect(!session.isCheckingConnection)
        let reattachGeneration = try await session.withTerminalTransport { _, generation in
            generation
        }
        #expect(reattachGeneration == 0)
        #expect(await connector.connectCount == 1)
        await session.end()
    }

    @Test func aTerminalTimeoutReplacesAConnectionThatStopsAnswering() async throws {
        let first = ScriptedTransport()
        let connector = SequencedTransportConnector([first, ScriptedTransport()])
        let session = makeSession(
            connector: connector, keepalive: KeepalivePolicy(interval: .seconds(60)))
        var updates = session.updates.makeAsyncIterator()
        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))

        await first.failPing(atCall: 2, with: .timedOut)
        await #expect(throws: TransportError.timedOut) {
            try await session.withTerminalTransport { _, _ in throw TransportError.timedOut }
        }

        try await waitUntil("the failed probe must replace the connection") {
            await connector.connectCount == 2
        }
        await session.end()
    }

    @Test func aClosedChannelStillRunsOutTheProbeDeadline() async throws {
        let first = ScriptedTransport()
        let connector = SequencedTransportConnector([first, ScriptedTransport()])
        let session = makeSession(
            connector: connector,
            keepalive: KeepalivePolicy(
                interval: .seconds(60), warningDelay: .seconds(5), timeout: .milliseconds(100),
                probeRetryDelay: .milliseconds(10)))
        var updates = session.updates.makeAsyncIterator()
        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))

        for call in 2...40 {
            await first.failPing(atCall: call, with: .channelFailed(detail: "closed before a reply"))
        }
        #expect(await session.startRevalidation()?.value == false)
        try await waitUntil("the exhausted probe must replace the connection") {
            await connector.connectCount == 2
        }
        await session.end()
    }

    @Test(arguments: [
        TransportError.timedOut, TransportError.sshUnreachable(detail: "connection lost"),
    ])
    func anOperationThatChangesHostStateNeverRunsOnTheReplacement(
        failure: TransportError
    ) async throws {
        let first = ScriptedTransport()
        let replacement = ScriptedTransport()
        await first.setPaneReadFailure(failure)
        // Only a request timeout probes, and this one finds the link dead.
        await first.failPing(atCall: 2, with: .timedOut)
        let connector = SequencedTransportConnector([first, replacement])
        let session = EventsSession(
            subscriptions: subscriptions,
            connect: { try await connector.connect() },
            keepalive: nil)
        var updates = session.updates.makeAsyncIterator()
        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))

        await #expect(throws: failure) {
            try await session.withTransportOnce {
                try await $0.readPane(PaneReadParams(paneID: "w1:p1", source: .recent))
            }
        }
        try await waitUntil("the lost connection must still be replaced") {
            await connector.connectCount == 2
        }
        #expect(await first.paneReadParams.count == 1)
        #expect(await replacement.paneReadParams.isEmpty)
        await session.end()
    }

    @Test func slowProbeWarnsThenRecoversWithoutReplacingTheConnection() async throws {
        let transport = ScriptedTransport()
        let connector = SequencedTransportConnector([transport])
        let session = makeSession(
            connector: connector,
            keepalive: KeepalivePolicy(
                interval: .seconds(60), warningDelay: .milliseconds(20), timeout: .seconds(2)))
        var updates = session.updates.makeAsyncIterator()
        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))

        let gate = ScriptedTransportCallGate()
        await transport.gateNextPing(using: gate)
        let check = Task { await session.startRevalidation()?.value }
        await gate.waitForEntry()
        #expect(await updates.next() == .connectionHealthChanged)
        #expect(session.isCheckingConnection)
        #expect(session.currentLatency == nil)
        #expect(await connector.connectCount == 1)
        #expect(await !transport.isClosed)

        // Another foreground activation joins the probe. A same-connection
        // pane subscription refresh must neither cancel it nor prove it healthy.
        await session.startRevalidation()
        await session.updateSubscriptions(subscriptions + [.global(.paneUpdated)])
        #expect(await updates.next() == .status(.connected))
        #expect(session.isCheckingConnection)
        #expect(await transport.pingCount == 2)

        await gate.open()
        await check.value
        #expect(await updates.next() == .connectionHealthChanged)
        #expect(!session.isCheckingConnection)
        #expect(session.currentLatency != nil)
        #expect(await connector.connectCount == 1)
        #expect(await !transport.isClosed)
        await session.end()
    }

    @Test func unansweredProbeHasAHardDeadlineAndLateReplyCannotRestoreItsHealth() async throws {
        let first = ScriptedTransport()
        let replacement = ScriptedTransport()
        let connector = SequencedTransportConnector([first, replacement])
        let session = makeSession(
            connector: connector,
            keepalive: KeepalivePolicy(
                interval: .seconds(60), warningDelay: .milliseconds(20), timeout: .milliseconds(200)))
        var updates = session.updates.makeAsyncIterator()
        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))

        let gate = ScriptedTransportCallGate()
        await first.gateNextPing(using: gate)
        let check = Task { await session.startRevalidation()?.value }
        await gate.waitForEntry()
        #expect(await updates.next() == .connectionHealthChanged)
        #expect(session.isCheckingConnection)
        await check.value
        try await waitUntil("the hard deadline must replace the unanswered connection") {
            let connections = await connector.connectCount
            let pings = await replacement.pingCount
            return connections == 2 && pings == 1 && session.currentLatency != nil
        }
        let replacementLatency = session.currentLatency
        await gate.open()
        #expect(await first.isClosed)
        #expect(!session.isCheckingConnection)
        #expect(session.currentLatency == replacementLatency)
        await session.end()
    }

    @Test func probeFailureDuringResubscriptionKeepsInputPausedAndPreservesItsCause() async throws {
        let transport = ScriptedTransport()
        let connector = SequencedTransportConnector([transport])
        let session = makeSession(
            connector: connector, keepalive: KeepalivePolicy(interval: .seconds(60)))
        var updates = session.updates.makeAsyncIterator()
        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))

        let failure = TransportError.socketNotFound(path: "/tmp/herdr.sock")
        await transport.failPing(atCall: 2, with: failure)
        let pingGate = ScriptedTransportCallGate()
        await transport.gateNextPing(using: pingGate)
        let check = Task { await session.startRevalidation()?.value }
        await pingGate.waitForEntry()
        let subscriptionGate = ScriptedTransportCallGate()
        await transport.gateNextSubscription(using: subscriptionGate)
        await session.updateSubscriptions(subscriptions + [.global(.paneUpdated)])
        await subscriptionGate.waitForEntry()

        await pingGate.open()
        await check.value
        #expect(session.isCheckingConnection)
        #expect(session.currentLatency == nil)
        #expect(await updates.next() == .connectionHealthChanged)
        await subscriptionGate.open()
        #expect(await updates.next() == .status(.failed(failure)))
        #expect(await connector.connectCount == 1)
        await session.end()
    }

    @Test func probeFailureWhileEndingForResubscriptionPreservesItsCause() async throws {
        let transport = ScriptedTransport()
        let connector = SequencedTransportConnector([transport, ScriptedTransport()])
        let session = makeSession(
            connector: connector, keepalive: KeepalivePolicy(interval: .seconds(60)))
        var updates = session.updates.makeAsyncIterator()
        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))

        let failure = TransportError.socketNotFound(path: "/tmp/herdr.sock")
        await transport.failPing(atCall: 2, with: failure)
        let pingGate = ScriptedTransportCallGate()
        await transport.gateNextPing(using: pingGate)
        let check = Task { await session.startRevalidation()?.value }
        await pingGate.waitForEntry()
        let endGate = ScriptedTransportCallGate()
        await transport.gateNextEventEnd(using: endGate)
        let resubscribe = Task {
            await session.updateSubscriptions(subscriptions + [.global(.paneUpdated)])
        }
        await endGate.waitForEntry()

        await pingGate.open()
        await check.value
        #expect(await updates.next() == .status(.failed(failure)))
        #expect(await connector.connectCount == 1)
        await endGate.open()
        await resubscribe.value
        await session.end()
    }

    @Test func networkChangeRevalidationUsesShortTimeoutAndSkipsInitialBackoff() async throws {
        let first = ScriptedTransport()
        let second = ScriptedTransport()
        let connector = SequencedTransportConnector([first, second])
        let session = EventsSession(
            subscriptions: subscriptions,
            connect: { try await connector.connect() },
            reconnectPolicy: ReconnectPolicy(initialDelay: .seconds(10), multiplier: 2, maxDelay: .seconds(30)),
            keepalive: KeepalivePolicy(interval: .seconds(60), timeout: .seconds(30)))
        var updates = session.updates.makeAsyncIterator()
        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))

        // Hang the revalidation ping so only the short network-change timeout ends it.
        let pingGate = ScriptedTransportCallGate()
        await first.gateNextPing(using: pingGate)
        let started = ContinuousClock.now
        let check = await session.startRevalidation(timeout: .milliseconds(80))
        await pingGate.waitForEntry()
        #expect(await check?.value == false)

        // The session must enter reconnecting with zero backoff and immediately redial.
        let status = await updates.next()
        guard case .status(.reconnecting(let attempt, let delay, .timedOut)) = status else {
            Issue.record("expected immediate reconnecting status, got \(String(describing: status))")
            await pingGate.open()
            await session.end()
            return
        }
        #expect(attempt == 1)
        #expect(delay == .zero)
        #expect(await updates.next() == .status(.connected))
        #expect(started.duration(to: .now) < .seconds(2))
        #expect(await connector.connectCount == 2)

        await pingGate.open()
        await session.end()
    }

    private func waitUntil(
        _ message: String,
        timeout: Duration = .seconds(3),
        condition: @escaping @Sendable () async -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record(Comment(rawValue: message))
    }
}

private actor CoreMutationAttemptCounter {
    private(set) var count = 0
    func record() { count += 1 }
}
