import Foundation
import Testing

@testable import Heeler

/// The product driven over a link the test degrades on purpose.
///
/// The merge gate runs unprivileged, which rules out `pfctl`/`dummynet` and the
/// machine-wide Network Link Conditioner. Instead the fixture puts an
/// unprivileged TCP proxy in front of the disposable sshd
/// (`scripts/fixtures/weak-network-proxy.py`) and these suites steer it: added
/// latency, a bandwidth cap, mid-stream fragmentation, and abrupt severance.
/// Parameters and impairment bounds are fixed; OS receive boundaries and
/// scheduling still vary, so a failure needs diagnosis rather than an assumed
/// reproducible timing explanation.
///
/// `.timeLimit` is the deadlock instrument. Everything these tests exercise is
/// bounded by the product's own deadlines, so a run that has not finished
/// inside the limit is a stalled loop, and it must fail in bounded time rather
/// than hang the runner.
@Suite(
    "Weak network e2e",
    .enabled(
        if: RealSSHFixture.gate(HeelerSSHTransportBehaviorEnvironment.current != nil),
        "requires the disposable impairment proxy fixture"),
    .serialized,
    E2ESuiteScope())
struct WeakNetworkE2ETests {
    @Test("concurrent RPCs survive latency, a bandwidth cap, and fragmentation", .timeLimit(.minutes(2)))
    func concurrentRPCsSurviveADegradedLink() async throws {
        let fixture = try #require(WeakNetworkFixture.current)
        try await resetAndApply(.degraded, on: fixture.control)

        let transport = try await HeelerSSHTransport.connect(settings: degradedSettings(from: fixture))
        do {
            try await AsyncDeadline.run(for: .seconds(45)) {
                try await withThrowingTaskGroup(of: ServerInfo.self) { group in
                    for _ in 0..<HeelerSSHTransport.maxConcurrentForwardingChannels {
                        group.addTask { try await transport.ping() }
                    }
                    for try await server in group {
                        #expect(server.protocolVersion == 17)
                    }
                }
            }
            #expect(try await transport.ping().protocolVersion == 17)

            let stats = try await fixture.control.stats()
            #expect(stats.bytesToServer > 0)
            #expect(stats.bytesToClient > 0)
            try await transport.close()
        } catch {
            await closeTransport(transport)
            throw error
        }
    }

    @Test("Events and Attach stay live while SFTP stages over a degraded link", .timeLimit(.minutes(2)))
    func eventsAndAttachStayLiveDuringDegradedStaging() async throws {
        let fixture = try #require(WeakNetworkFixture.current)
        try await resetAndApply(.degraded, on: fixture.control)

        let prepared = try makePreparedImage(byteCount: 64 * 1_024)
        defer { try? FileManager.default.removeItem(at: prepared.image.fileURL) }
        let transport = try await HeelerSSHTransport.connect(settings: degradedSettings(from: fixture))
        var events: HerdrEventStream?
        var attach: TerminalAttachSession?
        var staging: Task<StagedImage, any Error>?
        do {
            let subscribed = try await transport.subscribeToEvents([.global(.paneCreated)])
            events = subscribed
            var eventIterator = subscribed.events.makeAsyncIterator()
            let terminal = try await transport.attachTerminal(
                TerminalAttachRequest(target: "fixture:weak", cols: 80, rows: 24))
            attach = terminal
            var attachIterator = terminal.output.makeAsyncIterator()

            let upload = Task { try await transport.stageImage(prepared.image) { _ in } }
            staging = upload
            try await AsyncDeadline.run(for: .seconds(45)) {
                try await withThrowingTaskGroup(of: ServerInfo.self) { group in
                    for _ in 0..<4 {
                        group.addTask { try await transport.ping() }
                    }
                    for try await server in group {
                        #expect(server.protocolVersion == 17)
                    }
                }
            }

            let staged = try await upload.value
            let parentDirectory = staged.fileURL
                .deletingLastPathComponent()
                .deletingLastPathComponent()
            defer { try? FileManager.default.removeItem(at: parentDirectory) }
            #expect(try Data(contentsOf: staged.fileURL) == prepared.bytes)

            let event = try await eventIterator.next()
            #expect(event?.kind == HerdrEventKind(name: "future_herdr_event"))
            terminal.send(Data("probe-over-weak-link\n".utf8))
            var attachOutput = ""
            while !attachOutput.contains("GOT:probe-over-weak-link") {
                let chunk = try #require(try await attachIterator.next())
                attachOutput += String(decoding: chunk, as: UTF8.self)
            }

            await terminal.end()
            await subscribed.end()
            try await transport.close()
        } catch {
            if let staging {
                staging.cancel()
                _ = await staging.result
            }
            if let attach {
                await Task.detached { await attach.end() }.value
            }
            if let events {
                await Task.detached { await events.end() }.value
            }
            await closeTransport(transport)
            throw error
        }
    }

    @Test("cancelling a rate-starved upload frees only its own channel", .timeLimit(.minutes(2)))
    func cancellationUnderBackpressureKeepsTheConnectionUsable() async throws {
        let fixture = try #require(WeakNetworkFixture.current)
        try await resetAndApply(.degraded, on: fixture.control)

        let prepared = try makePreparedImage(byteCount: 256 * 1_024)
        defer { try? FileManager.default.removeItem(at: prepared.image.fileURL) }
        let transport = try await HeelerSSHTransport.connect(settings: degradedSettings(from: fixture))

        let setupGate = CancellablePhaseGate()
        let payloadReadyGate = CancellablePhaseGate()
        let backpressureGate = CancellablePhaseGate()
        let failures = StagingFailureSignal()

        await transport.holdStagingPhaseForTesting(.remoteParentReady) {
            await setupGate.enterAndHold()
        }
        await transport.holdStagingPhaseForTesting(.payloadWriteReady) {
            await payloadReadyGate.enterAndHold()
        }

        let staging = Task {
            do {
                let staged = try await transport.stageImage(prepared.image) { _ in }
                await failures.recordSuccess()
                await setupGate.release()
                await payloadReadyGate.release()
                await backpressureGate.release()
                return staged
            } catch {
                await failures.record(error)
                await setupGate.release()
                await payloadReadyGate.release()
                await backpressureGate.release()
                throw error
            }
        }

        do {
            try await StagingPhaseWait.awaitEntry(
                "remote staging setup",
                gate: setupGate,
                failures: failures)

            do {
                try await fixture.control.apply(.severe)
            } catch {
                await finishStaging(
                    staging,
                    gates: setupGate, payloadReadyGate, backpressureGate)
                throw StagingBarrierError.failed(
                    phase: "arming severe profile",
                    detail: String(describing: error))
            }
            await setupGate.release()

            try await StagingPhaseWait.awaitEntry(
                "severe-profile payload write",
                gate: payloadReadyGate,
                failures: failures)

            // Arm the park observer only once payload writes are about to
            // start, so an earlier openSFTP/mkdir park cannot satisfy it.
            await transport.holdNextOutboundWriteParkForTesting {
                await backpressureGate.enterAndHold()
            }
            await payloadReadyGate.release()

            try await StagingPhaseWait.awaitEntry(
                "severe-profile payload backpressure",
                gate: backpressureGate,
                failures: failures)

            // Cancellation itself is honoured promptly even while the write is
            // blocked on the link, and "promptly" is asserted rather than asserted
            // in prose: the compensation path spends at most its two two-second
            // SFTP closes, so anything approaching ten seconds means the cancel is
            // waiting on the link instead of abandoning it.
            let cancelledAt = ContinuousClock.now
            staging.cancel()
            await backpressureGate.release()
            await #expect(throws: AttachmentStagingError.cancelled) {
                _ = try await staging.value
            }
            #expect(cancelledAt.duration(to: .now) < .seconds(10))
        } catch {
            await finishStaging(
                staging,
                gates: setupGate, payloadReadyGate, backpressureGate)
            await closeTransport(transport)
            throw error
        }

        do {
            try await fixture.control.apply(.degraded)
            let server = try await transport.ping()
            #expect(server.protocolVersion == 17)
            try? await transport.close()
        } catch {
            await closeTransport(transport)
            throw error
        }
    }

    @Test("bandwidth starvation times out instead of wedging the connection", .timeLimit(.minutes(2)))
    func starvedLinkTimesOutAndRecovers() async throws {
        let fixture = try #require(WeakNetworkFixture.current)
        try await resetAndApply(.degraded, on: fixture.control)

        let settings = degradedSettings(from: fixture)
        let transport = try await HeelerSSHTransport.connect(settings: settings)
        do {
            #expect(try await transport.ping().protocolVersion == 17)

            try await fixture.control.apply(.starved)
            let started = ContinuousClock.now
            let recovery = TimeoutRecoveryRecorder()
            await transport.runNextStreamLocalTimeoutHookForTesting {
                try #require(started.duration(to: .now) >= .seconds(2))
                try await fixture.control.apply(.degraded)
                await recovery.record()
            }
            await #expect(throws: TransportError.timedOut) { _ = try await transport.ping(timeout: .seconds(2)) }
            #expect(started.duration(to: .now) < .seconds(20))

            try await waitUntil("the timeout gate should restore bandwidth before cleanup") {
                await recovery.count == 1
            }
            try #require(await recovery.count == 1)
            try await waitUntil("the timed-out channel should be reclaimed") {
                await transport.oneShotChannelCountForTesting() == 0
            }
            #expect(await transport.oneShotChannelCountForTesting() == 0)
            #expect(try await transport.ping().protocolVersion == 17)
            #expect(await recovery.count == 1)
            try await transport.close()
        } catch {
            await closeTransport(transport)
            throw error
        }
    }

    @Test("a stalled OpenCode query times out without redialing the Host", .timeLimit(.minutes(3)))
    func aStalledOpenCodeQueryTimesOutWithoutRedial() async throws {
        let fixture = try #require(WeakNetworkFixture.current)
        try await resetAndApply(.degraded, on: fixture.control)

        let settings = degradedSettings(from: fixture, chatQueryTimeout: .seconds(4))
        let transport = try await HeelerSSHTransport.connect(settings: settings)
        do {
            let session = try #require(OpenCodeSessionID("ses_0a1b2c3d4e5fK2mN8pQ4rT6vX9"))
            let query = OpenCodeQuery(session: session, kind: .tail(budget: 524_288))
            let first = try await queryOpenCodeWithDegradedRetry(on: transport, query: query)
            let acceptedBefore = try await fixture.control.stats().acceptedConnections

            try await fixture.control.apply(.starved)
            let deadline = settings.chatQueryTimeout
            let started = ContinuousClock.now
            await #expect(throws: TransportError.hostFileTimedOut) {
                _ = try await transport.queryOpenCode(query)
            }
            let elapsed = started.duration(to: .now)
            #expect(elapsed >= deadline && elapsed < deadline + .seconds(3), "timed out after \(elapsed)")

            try await fixture.control.apply(.degraded)
            try await waitForOrdinarySessionDrain(on: transport)
            let recovered = try await queryOpenCodeWithDegradedRetry(on: transport, query: query)
            #expect(recovered == first)
            #expect(try await transport.ping().protocolVersion == 17)
            #expect(try await fixture.control.stats().acceptedConnections == acceptedBefore)
            try await transport.close()
        } catch {
            await closeTransport(transport)
            throw error
        }
    }

    @Test("a severed link makes the transport report itself disconnected", .timeLimit(.minutes(2)))
    func severedLinkReportsTheTransportDisconnected() async throws {
        let fixture = try #require(WeakNetworkFixture.current)
        try await resetAndApply(.degraded, on: fixture.control)

        let settings = degradedSettings(from: fixture, requestTimeout: .seconds(15))
        let transport = try await HeelerSSHTransport.connect(settings: settings)
        do {
            #expect(await transport.isConnected)
            #expect(try await transport.ping().protocolVersion == 17)
            #expect(await transport.isConnected)

            #expect(try await fixture.control.cut() > 0)
            await #expect(throws: (any Error).self) { _ = try await transport.ping() }

            #expect(await transport.isConnected == false)
            try? await transport.close()
        } catch {
            await closeTransport(transport)
            throw error
        }
    }

    @Test("an abruptly severed link surfaces and a fresh connection recovers", .timeLimit(.minutes(2)))
    func abruptLinkLossSurfacesAndRecovers() async throws {
        let fixture = try #require(WeakNetworkFixture.current)
        try await resetAndApply(.degraded, on: fixture.control)

        let settings = degradedSettings(from: fixture, requestTimeout: .seconds(15))
        let transport = try await HeelerSSHTransport.connect(settings: settings)
        do {
            #expect(try await transport.ping().protocolVersion == 17)

            #expect(try await fixture.control.cut() > 0)
            await #expect(throws: (any Error).self) { _ = try await transport.ping() }
            try? await transport.close()
        } catch {
            await closeTransport(transport)
            throw error
        }

        let recovered = try await HeelerSSHTransport.connect(settings: settings)
        do {
            #expect(try await recovered.ping().protocolVersion == 17)
            try await recovered.close()
        } catch {
            await closeTransport(recovered)
            throw error
        }
    }

    @Test("the events session survives a cut and a background round trip", .timeLimit(.minutes(3)))
    func eventsSessionRecoversAcrossBackgroundingOnADegradedLink() async throws {
        let fixture = try #require(WeakNetworkFixture.current)
        try await resetAndApply(.degraded, on: fixture.control)

        let capturedSettings = degradedSettings(from: fixture, requestTimeout: .seconds(30))
        let session = EventsSession(
            subscriptions: [.global(.paneCreated)],
            connect: { try await HeelerSSHTransport.connect(settings: capturedSettings) })
        let recorder = StatusRecorder()
        let consumer = Task {
            for await update in session.updates {
                if case .status(let status) = update { await recorder.record(status) }
            }
        }
        defer { consumer.cancel() }

        await session.resume()
        do {
            guard try await waitUntil(
                "the degraded link should connect",
                timeout: .seconds(45),
                condition: { await recorder.count(of: .connected) >= 1 }
            ) else {
                await endSession(session)
                return
            }

            #expect(try await fixture.control.cut() > 0)
            guard try await waitUntil(
                "the loss should surface as a reconnect",
                timeout: .seconds(30),
                condition: { await recorder.hasReconnected }
            ) else {
                await endSession(session)
                return
            }
            guard try await waitUntil(
                "the session should reconnect itself",
                timeout: .seconds(75),
                condition: { await recorder.count(of: .connected) >= 2 }
            ) else {
                await endSession(session)
                return
            }

            await session.suspend()
            guard try await waitUntil(
                "backgrounding should suspend the session",
                condition: { await recorder.statuses.last == .suspended }
            ) else {
                await endSession(session)
                return
            }
            await session.resume()
            guard try await waitUntil(
                "foregrounding should reconnect",
                timeout: .seconds(60),
                condition: { await recorder.count(of: .connected) >= 3 }
            ) else {
                await endSession(session)
                return
            }

            await session.end()
            try await waitUntil("the session should end") {
                await recorder.statuses.last == .ended
            }
        } catch {
            await endSession(session)
            throw error
        }
    }

    /// The leak instrument. Every round takes a connection through the whole
    /// channel repertoire and gives it back; a session, channel, or socket that
    /// is not reclaimed shows up as descriptor growth proportional to the round
    /// count, which one-off warm-up allocation cannot imitate.
    @Test("repeated degraded rounds reclaim every file descriptor", E2EProcessExclusiveTrait(), .timeLimit(.minutes(2)))
    func degradedStressRoundsReclaimEveryDescriptor() async throws {
        let fixture = try #require(WeakNetworkFixture.current)
        try await resetAndApply(.degraded, on: fixture.control)
        let rounds = 3

        // One warm-up round first: the first connection on a fresh process
        // allocates caches and resolver state that never come back, and that
        // is not what this measures.
        try await exerciseOneRound(fixture: fixture)
        let baseline = OpenFileDescriptorCount.current
        let before = try await fixture.control.stats()
        for _ in 0..<rounds {
            try await exerciseOneRound(fixture: fixture)
        }
        let final = OpenFileDescriptorCount.current
        print(
            "[weak-network] open descriptors: baseline \(baseline), "
                + "after \(rounds) rounds \(final)")

        // A per-round leak of even one descriptor would be `rounds` of growth.
        #expect(
            final <= baseline + 2,
            "descriptors grew from \(baseline) to \(final) across \(rounds) rounds")
        // A census over rounds that never opened anything would also be flat,
        // so count the connections the proxy actually accepted: one per round,
        // since every channel a round opens rides the same TCP connection.
        let after = try await fixture.control.stats()
        #expect(after.acceptedConnections - before.acceptedConnections == rounds)
    }

    private func exerciseOneRound(fixture: WeakNetworkFixture) async throws {
        let transport = try await HeelerSSHTransport.connect(settings: degradedSettings(from: fixture))
        var events: HerdrEventStream?
        var attach: TerminalAttachSession?
        do {
            try await AsyncDeadline.run(for: .seconds(45)) {
                try await withThrowingTaskGroup(of: Void.self) { group in
                    for _ in 0..<4 {
                        group.addTask { _ = try await transport.ping() }
                    }
                    try await group.waitForAll()
                }
            }
            let subscribed = try await transport.subscribeToEvents([.global(.paneCreated)])
            events = subscribed
            let terminal = try await transport.attachTerminal(
                TerminalAttachRequest(target: "fixture:weak-round", cols: 80, rows: 24))
            attach = terminal
            await terminal.end()
            await subscribed.end()
            try await transport.close()
        } catch {
            if let attach {
                await Task.detached { await attach.end() }.value
            }
            if let events {
                await Task.detached { await events.end() }.value
            }
            await closeTransport(transport)
            throw error
        }
        try await waitUntil("the proxy should release the severed links") {
            (try? await fixture.control.stats().liveConnections) == 0
        }
    }

    private func degradedSettings(
        from fixture: WeakNetworkFixture,
        requestTimeout: Duration = SSHTransportSettings.defaultRequestTimeout,
        chatQueryTimeout: Duration = SSHTransportSettings.defaultChatQueryTimeout
    ) -> SSHTransportSettings {
        var settings = fixture.settings()
        settings.requestTimeout = requestTimeout
        settings.chatQueryTimeout = chatQueryTimeout
        settings.connectTimeout = .seconds(30)
        return settings
    }

    private func closeTransport(_ transport: HeelerSSHTransport) async {
        await Task.detached { try? await transport.close() }.value
    }

    private func endSession(_ session: EventsSession) async {
        await Task.detached { await session.end() }.value
    }

    private func makePreparedImage(byteCount: Int) throws -> (image: PreparedImage, bytes: Data) {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("image-weak-\(UUID().uuidString).png")
        let pattern = Data(UInt8(0)...UInt8(255))
        var bytes = Data()
        bytes.reserveCapacity(byteCount)
        let fullBlocks = byteCount / pattern.count
        for _ in 0..<fullBlocks {
            bytes.append(pattern)
        }
        let remainder = byteCount % pattern.count
        if remainder > 0 {
            bytes.append(pattern.prefix(remainder))
        }
        try bytes.write(to: url)
        return (
            PreparedImage(
                fileURL: url,
                format: .png,
                pixelWidth: 2_048,
                pixelHeight: 1_024,
                byteCount: Int64(bytes.count)),
            bytes)
    }

    private func finishStaging<Success: Sendable>(
        _ staging: Task<Success, any Error>,
        gates: CancellablePhaseGate...
    ) async {
        for gate in gates {
            await gate.release()
        }
        staging.cancel()
        _ = await staging.result
    }

    private func waitForOrdinarySessionDrain(
        on transport: HeelerSSHTransport,
        timeout: Duration = .seconds(20)
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await transport.ordinarySessionChannelCountForTesting() == 0 {
                return
            }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    private func queryOpenCodeWithDegradedRetry(
        on transport: HeelerSSHTransport,
        query: OpenCodeQuery,
        attempts: Int = 4
    ) async throws -> OpenCodeQueryResponse {
        for attempt in 1...attempts {
            do {
                return try await transport.queryOpenCode(query)
            } catch TransportError.hostFileTimedOut where attempt < attempts {
                try await waitForOrdinarySessionDrain(on: transport)
                continue
            }
        }
        throw TransportError.hostFileTimedOut
    }

    private func resetAndApply(
        _ profile: WeakNetworkProfile,
        on control: WeakNetworkProxyControl
    ) async throws {
        if let stats = try? await control.stats(), stats.liveConnections > 0 {
            _ = try? await control.cut()
            let deadline = ContinuousClock.now + .seconds(5)
            while ContinuousClock.now < deadline {
                if (try? await control.stats().liveConnections) == 0 { break }
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        try await control.reset()
        try await control.apply(profile)
    }

    @discardableResult
    private func waitUntil(
        _ comment: Comment,
        timeout: Duration = .seconds(15),
        condition: () async -> Bool
    ) async throws -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await condition() { return true }
            try await Task.sleep(for: .milliseconds(20))
        }
        let satisfied = await condition()
        #expect(satisfied, comment)
        return satisfied
    }

    private actor TimeoutRecoveryRecorder {
        private(set) var count = 0

        func record() { count += 1 }
    }

    private actor StatusRecorder {
        private(set) var statuses: [EventsSessionStatus] = []

        func record(_ status: EventsSessionStatus) { statuses.append(status) }

        func count(of status: EventsSessionStatus) -> Int {
            statuses.filter { $0 == status }.count
        }

        var hasReconnected: Bool {
            statuses.contains { if case .reconnecting = $0 { true } else { false } }
        }
    }
}

/// The impairment proxy the merge fixture stands up, plus the settings that
/// route the product through it.
struct WeakNetworkFixture: Sendable {
    let environment: HeelerSSHTransportBehaviorEnvironment
    let port: UInt16
    let control: WeakNetworkProxyControl

    static var current: WeakNetworkFixture? {
        guard
            let environment = HeelerSSHTransportBehaviorEnvironment.current,
            let port = environment.weakNetworkPort,
            let controlPort = environment.weakNetworkControlPort
        else { return nil }
        return WeakNetworkFixture(
            environment: environment,
            port: port,
            control: WeakNetworkProxyControl(host: environment.host, port: controlPort))
    }

    func settings() -> SSHTransportSettings {
        environment.weakNetworkSettings(port: port)
    }

    /// The Jump Host fixture reached over the same impaired link.
    func jumpSettings() -> SSHTransportSettings {
        environment.weakNetworkJumpSettings(port: port)
    }
}
