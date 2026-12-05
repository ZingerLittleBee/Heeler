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

@MainActor
@Suite("Pairing scan store")
struct PairingScanStoreTests {
    /// A canonical config-only code from the shared vectors, so the store
    /// tests ride on the same source of truth as the decoder tests.
    private static let configOnlyCode = PairingCodeVectorFile.shared.valid[0].code
    /// The shared vector carrying a Bootstrap Key (expires 1753305600).
    private static let bootstrapVector = PairingCodeVectorFile.shared.valid.first {
        $0.payload.bootstrapSeed != nil
    }!
    /// The v2 vector carrying a Bootstrap Key and a Herdr Endpoint (same
    /// Host coordinates and expiry as `bootstrapVector`).
    private static let endpointVector = PairingCodeVectorFile.v2.valid.first {
        $0.payload.bootstrapSeed != nil && $0.payload.socketPath != nil
    }!
    /// The machine code (v3) with the same Host coordinates and expiry as
    /// `bootstrapVector`.
    private static let machineVector = PairingCodeVectorFile.v3.valid.first {
        $0.payload.bootstrapSeed != nil && $0.payload.addresses == ["10.0.0.7"]
    }!
    /// A moment safely inside the bootstrap vector's TTL.
    private static let insideTTL = Date(timeIntervalSince1970: 1_753_305_500)

    /// What the fake ceremony proves; the vector's Host answered on its
    /// only address.
    private static let pairedResult = PairingResult(
        address: "10.0.0.7", port: 22, username: "lin",
        hostKeyFingerprint: HostKeyFingerprint(publicKeyBlob: Data("host-public-key".utf8)))

    private struct Env {
        let store: PairingScanStore
        let connector: FakePairingConnector
        let catalog: HostStore
        let knownHosts: InMemoryKnownHostsStore
        let cleanup: () -> Void
    }

    private func makeEnv(
        outcomes: [FakePairingConnector.Outcome] = [.succeeds(pairedResult)],
        now: Date = insideTTL,
        credentials: HostCredentialsProvider? = nil,
        corruptCatalog: Bool = false
    ) throws -> Env {
        let suiteName = "hm-pairing-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        if corruptCatalog {
            defaults.set(Data("not a catalog".utf8), forKey: "hosts")
        }
        let catalog = HostStore(defaults: defaults, secrets: InMemorySecretStore())
        let connector = FakePairingConnector(outcomes: outcomes)
        let knownHosts = InMemoryKnownHostsStore()
        let store = PairingScanStore(
            catalog: catalog,
            connector: connector,
            knownHosts: knownHosts,
            credentials: credentials
                ?? HostCredentialsProvider(
                    deviceKeys: DeviceKeyStore(secrets: InMemorySecretStore()),
                    secrets: InMemorySecretStore()),
            now: { now })
        return Env(
            store: store, connector: connector, catalog: catalog, knownHosts: knownHosts,
            cleanup: { defaults.removePersistentDomain(forName: suiteName) })
    }

    /// Polls until `condition` holds, yielding the main actor so the store's
    /// ceremony task can progress in between.
    private func waitUntil(
        _ comment: Comment,
        sourceLocation: SourceLocation = #_sourceLocation,
        condition: () -> Bool
    ) async throws {
        var budget = PollBudget(.seconds(15))
        while budget.hasTimeLeft, !condition() {
            try await budget.nextPoll()
        }
        #expect(condition(), comment, sourceLocation: sourceLocation)
    }

    // MARK: Scanning (the parse step)

    @Test func parsesAScannedPairingCode() throws {
        let env = try makeEnv()
        defer { env.cleanup() }

        env.store.submit(scannedCode: Self.configOnlyCode)

        let code = try #require(env.store.pairingCode)
        #expect(code == (try PairingCode.decode(Self.configOnlyCode)))
        #expect(env.store.scanFailureMessage == nil)
    }

    /// Paste (#204) is not a second decoder: the view feeds the clipboard
    /// string through `submit(scannedCode:)`, including a trailing newline
    /// that `pbcopy` / manual selection commonly add.
    @Test func aPastedPairingCodeUsesTheSameParsePathAsAScan() throws {
        let env = try makeEnv()
        defer { env.cleanup() }

        env.store.submit(scannedCode: Self.configOnlyCode + "\n")

        let code = try #require(env.store.pairingCode)
        #expect(code == (try PairingCode.decode(Self.configOnlyCode)))
        #expect(env.store.scanFailureMessage == nil)
    }

    @Test func aPastedMalformedCodeShowsTheExistingParseError() throws {
        let env = try makeEnv()
        defer { env.cleanup() }

        env.store.submit(scannedCode: "  not-a-pairing-code  ")

        #expect(env.store.pairingCode == nil)
        #expect(env.store.scanFailureMessage?.contains("not a Pairing Code") == true)
    }

    @Test func foreignQRCodesAskForAPairingCode() throws {
        let env = try makeEnv()
        defer { env.cleanup() }

        env.store.submit(scannedCode: "https://example.com/some-other-qr")

        #expect(env.store.pairingCode == nil)
        #expect(env.store.scanFailureMessage?.contains("not a Pairing Code") == true)
    }

    @Test func unsupportedVersionsNameTheVersionAndAskForAnUpdate() throws {
        let env = try makeEnv()
        defer { env.cleanup() }

        env.store.submit(scannedCode: "HERDR-PAIR:4:eyJhZGRycyI6WyIxOTIuMTY4LjEuNDIiXX0")

        #expect(env.store.pairingCode == nil)
        let message = env.store.scanFailureMessage
        #expect(message?.contains("version 4") == true)
        #expect(message?.contains("Update Heeler") == true)
    }

    @Test func corruptCodesAskForRegeneration() throws {
        let env = try makeEnv()
        defer { env.cleanup() }

        env.store.submit(scannedCode: "HERDR-PAIR:1:!!!corrupt!!!")

        #expect(env.store.pairingCode == nil)
        #expect(env.store.scanFailureMessage?.contains("Generate a new one") == true)
    }

    @Test func aGoodScanClearsAnEarlierFailure() throws {
        let env = try makeEnv()
        defer { env.cleanup() }
        env.store.submit(scannedCode: "HERDR-PAIR:1:!!!corrupt!!!")

        env.store.submit(scannedCode: Self.configOnlyCode)

        #expect(env.store.pairingCode != nil)
        #expect(env.store.scanFailureMessage == nil)
    }

    @Test func furtherScansAreIgnoredOnceACodeParsed() throws {
        let env = try makeEnv()
        defer { env.cleanup() }
        env.store.submit(scannedCode: Self.configOnlyCode)
        let first = try #require(env.store.pairingCode)

        env.store.submit(scannedCode: "HERDR-PAIR:1:!!!corrupt!!!")

        #expect(env.store.pairingCode == first)
        #expect(env.store.scanFailureMessage == nil)
    }

    @Test func rescanReturnsToAFreshScanningState() throws {
        let env = try makeEnv()
        defer { env.cleanup() }
        env.store.submit(scannedCode: Self.configOnlyCode)

        env.store.rescan()

        #expect(env.store.pairingCode == nil)
        #expect(env.store.scanFailureMessage == nil)
    }

    @Test func rescanAfterACeremonyFailureClearsTheFailure() async throws {
        let env = try makeEnv(outcomes: [.fails(.bootstrapRejected)])
        defer { env.cleanup() }
        env.store.submit(scannedCode: Self.bootstrapVector.code)
        await env.store.pair()
        #expect(env.store.failure != nil)

        env.store.rescan()

        #expect(env.store.pairingCode == nil)
        #expect(env.store.failure == nil)
    }

    // MARK: Ceremony success

    /// Every candidate the code offered is handed on, the one that answered
    /// first, so the Host stays reachable from the networks the user picked
    /// each address for (ADR 0022).
    @Test func everyCandidateAddressIsHandedOnLedByTheOneThatAnswered() async throws {
        let multiple = PairingCodeVectorFile.shared.valid[1]
        let answered = PairingResult(
            address: "100.101.102.103", port: 2222, username: "grace",
            hostKeyFingerprint: HostKeyFingerprint(publicKeyBlob: Data("host-public-key".utf8)))
        let env = try makeEnv(outcomes: [.succeeds(answered)])
        defer { env.cleanup() }
        env.store.submit(scannedCode: multiple.code)

        await env.store.pair()

        let machine = try #require(env.store.pairedMachine)
        #expect(machine.addresses == ["100.101.102.103", "192.168.1.42", "fd7a:115c:a1e0::1"])
        #expect(machine.port == 2222)
        #expect(machine.hostKeyFingerprint == answered.hostKeyFingerprint)
    }

    /// A code that names no Server saves nothing here: Add Host's last step
    /// looks for the machine's Servers and saves the Host (ADR 0057).
    @Test func successfulCeremonyHandsTheMachineToAddHost() async throws {
        let secrets = InMemorySecretStore()
        let credentials = HostCredentialsProvider(
            deviceKeys: DeviceKeyStore(secrets: secrets), secrets: secrets)
        let env = try makeEnv(credentials: credentials)
        defer { env.cleanup() }
        env.store.submit(scannedCode: Self.bootstrapVector.code)

        await env.store.pair()

        // The ceremony must submit this device's own Device Key, not some
        // other blob; the connector captured what actually went over the wire.
        let expectedBlob = try credentials.deviceKey().publicKeyBlob
        #expect(await env.connector.capturedDeviceKeyBlobs == [expectedBlob])
        // A code shown by herdr's plugin vouches for a Herdr TUI there.
        #expect(
            env.store.pairedMachine
                == PairedMachine(
                    username: "lin", addresses: ["10.0.0.7"], port: 22,
                    hostKeyFingerprint: Self.pairedResult.hostKeyFingerprint, runsHerdrTUI: true))
        #expect(env.store.pairedHost == nil)
        #expect(env.catalog.hosts.isEmpty)
        #expect(env.store.failure == nil)
        #expect(env.store.isPairing == false)
        #expect(env.store.step == nil)
    }

    /// `heeler-pair` runs outside herdr, so its code vouches for no Server.
    @Test func aMachineCodeVouchesForNoServer() async throws {
        let env = try makeEnv()
        defer { env.cleanup() }
        env.store.submit(scannedCode: Self.machineVector.code)

        await env.store.pair()

        let machine = try #require(env.store.pairedMachine)
        #expect(!machine.runsHerdrTUI)
        #expect(machine.addresses == ["10.0.0.7"])
        #expect(env.catalog.hosts.isEmpty)
    }

    /// The ceremony result names no endpoint, so the Host must take it from
    /// the scanned version 2 code (ADR 0023).
    @Test func aVersion2CodePairsIntoAHostWithItsHerdrEndpoint() async throws {
        let env = try makeEnv()
        defer { env.cleanup() }
        env.store.submit(scannedCode: Self.endpointVector.code)
        let scanned = try PairingCode.decode(Self.endpointVector.code)
        let expected = try #require(scanned.endpoint)
        #expect(expected.socketPath == Self.endpointVector.payload.socketPath)

        await env.store.pair()

        let paired = try #require(env.store.pairedHost)
        #expect(env.catalog.hosts == [paired])
        #expect(paired.herdrEndpoint == expected)
        #expect(paired.socketLocation == .absolutePath(expected.socketPath))
        #expect(paired.sessionName.isEmpty)
        #expect(paired.authMethod == .deviceKey)
        #expect(paired.routes.map(\.address) == ["10.0.0.7"])
        #expect(await env.knownHosts.fingerprint(trustedFor: paired)
            == Self.pairedResult.hostKeyFingerprint)
        #expect(await env.connector.capturedCodes.first?.endpoint == expected)
    }

    @Test func aCodeWithAHerdrEndpointAddsAHerdrTUIHost() async throws {
        let env = try makeEnv()
        defer { env.cleanup() }
        env.store.submit(scannedCode: Self.endpointVector.code)

        await env.store.pair()

        let paired = try #require(env.store.pairedHost)
        #expect(paired.serverKind == .herdrTUI)
        #expect(env.catalog.hosts == [paired])
        #expect(env.store.pairedMachine == nil)
    }

    @Test func aPairedHostIsAlreadyConfirmed() async throws {
        let env = try makeEnv()
        defer { env.cleanup() }
        env.store.submit(scannedCode: Self.endpointVector.code)

        await env.store.pair()

        let paired = try #require(env.store.pairedHost)
        #expect(env.catalog.consoleHosts == [paired])
        #expect(throws: HostStoreError.serverKindAlreadyConfirmed) {
            try env.catalog.confirmServerKind(.herdrCore, for: paired.id)
        }
    }

    @Test func pairingAgainAfterSuccessIsIgnored() async throws {
        for code in [Self.bootstrapVector.code, Self.endpointVector.code] {
            let env = try makeEnv()
            defer { env.cleanup() }
            env.store.submit(scannedCode: code)
            await env.store.pair()

            await env.store.pair()

            #expect(await env.connector.capturedCodes.count == 1)
        }
    }

    @Test func theMachineIsHandedOnOnlyAfterTheVerifiedReconnect() async throws {
        let env = try makeEnv()
        defer { env.cleanup() }
        await env.connector.hold()
        env.store.submit(scannedCode: Self.bootstrapVector.code)

        let run = Task { await env.store.pair() }
        try await waitUntil("the ceremony should reach the verify step") {
            env.store.step == .verify
        }
        #expect(env.store.isPairing)
        #expect(env.store.pairedMachine == nil)

        await env.connector.release()
        await run.value

        #expect(env.store.pairedMachine != nil)
    }

    @Test func aHostWithAHerdrEndpointIsPersistedOnlyAfterTheVerifiedReconnect() async throws {
        let env = try makeEnv()
        defer { env.cleanup() }
        await env.connector.hold()
        env.store.submit(scannedCode: Self.endpointVector.code)

        let run = Task { await env.store.pair() }
        try await waitUntil("the ceremony should reach the verify step") {
            env.store.step == .verify
        }
        #expect(env.store.isPairing)
        #expect(env.store.pairedHost == nil)
        #expect(env.catalog.hosts.isEmpty)

        await env.connector.release()
        await run.value

        #expect(env.store.pairedHost != nil)
        #expect(env.catalog.hosts.count == 1)
    }

    // MARK: Ceremony failures

    @Test(arguments: [
        PairingCeremonyError.hostUnreachable(detail: "x"),
        .tailscaleSSH(addresses: ["100.64.0.1"], port: 22),
        .bootstrapRejected,
        .enrollmentRefused(.unknownPairing),
        .enrollmentRefused(.expired),
        .enrollmentRefused(.invalidKey),
        .enrollmentRefused(.noInput),
        .enrollmentRefused(.unrecognized(code: "quota_exceeded")),
        .enrollmentUnanswered,
        .enrollmentFailed(detail: "x"),
        .verificationFailed(detail: "x"),
    ])
    func everyStepFailureLeavesNoHostResidue(error: PairingCeremonyError) async throws {
        let env = try makeEnv(outcomes: [.fails(error)])
        defer { env.cleanup() }
        env.store.submit(scannedCode: Self.bootstrapVector.code)

        await env.store.pair()

        #expect(env.store.pairedHost == nil)
        #expect(env.store.pairedMachine == nil)
        #expect(env.catalog.hosts.isEmpty)
        #expect(await env.knownHosts.fingerprint(host: "10.0.0.7", port: 22) == nil)
        let failure = try #require(env.store.failure)
        #expect(failure.step == error.step)
        #expect(env.store.isPairing == false)
        #expect(env.store.step == nil)
    }

    @Test(arguments: [
        (PairingCeremonyError.hostUnreachable(detail: "x"), true, "same network"),
        (.tailscaleSSH(addresses: ["100.64.0.1"], port: 22), false, "ssh_port in the pairing"),
        (.bootstrapRejected, false, "Generate a new Pairing Code"),
        (.enrollmentRefused(.unknownPairing), false, "Generate a new Pairing Code"),
        (.enrollmentRefused(.expired), false, "expired"),
        (.enrollmentRefused(.invalidKey), true, "Try again"),
        (.enrollmentRefused(.noInput), true, "Try again"),
        (.enrollmentRefused(.unrecognized(code: "quota_exceeded")), false, "quota_exceeded"),
        (.enrollmentUnanswered, false, "pairing command ended without answering"),
        (.enrollmentFailed(detail: "x"), true, "Try again"),
        (.verificationFailed(detail: "x"), true, "Try again"),
    ])
    func failureCopyGuidesRecoveryPerStep(
        error: PairingCeremonyError, canRetry: Bool, phrase: String
    ) async throws {
        let env = try makeEnv(outcomes: [.fails(error)])
        defer { env.cleanup() }
        env.store.submit(scannedCode: Self.bootstrapVector.code)

        await env.store.pair()

        let failure = try #require(env.store.failure)
        #expect(failure.canRetry == canRetry)
        #expect(failure.message.contains(phrase), "copy was: \(failure.message)")
    }

    /// What to do on the computer depends on what showed the code: a machine
    /// code came from `heeler-pair`, which has no plugin and no pair.json.
    @Test(arguments: [
        PairingCeremonyError.tailscaleSSH(addresses: ["100.64.0.1"], port: 22),
        .bootstrapRejected,
        .enrollmentRefused(.invalidKey),
        .enrollmentRefused(.unrecognized(code: "quota_exceeded")),
        .enrollmentUnanswered,
    ])
    func aMachineCodeFailureNamesHeelerPair(error: PairingCeremonyError) async throws {
        let env = try makeEnv(outcomes: [.fails(error)])
        defer { env.cleanup() }
        env.store.submit(scannedCode: Self.machineVector.code)

        await env.store.pair()

        let message = try #require(env.store.failure).message
        #expect(message.contains("heeler-pair"), "copy was: \(message)")
        #expect(!message.contains("plugin"), "copy was: \(message)")
        #expect(!message.contains("pair.json"), "copy was: \(message)")
    }

    @Test func expiredCodeIsReportedWithoutConnecting() async throws {
        let env = try makeEnv(now: Date(timeIntervalSince1970: 1_753_305_601))
        defer { env.cleanup() }
        env.store.submit(scannedCode: Self.bootstrapVector.code)

        await env.store.pair()

        let failure = try #require(env.store.failure)
        #expect(failure.canRetry == false)
        #expect(failure.message.contains("expired"))
        #expect(failure.message.contains("computer"))
        #expect(await env.connector.capturedCodes.isEmpty)
        #expect(env.catalog.hosts.isEmpty)
    }

    @Test func transientFailureRetriesWithTheSameCodeWithoutRescanning() async throws {
        let env = try makeEnv(outcomes: [
            .fails(.hostUnreachable(detail: "no route")),
            .succeeds(Self.pairedResult),
        ])
        defer { env.cleanup() }
        env.store.submit(scannedCode: Self.bootstrapVector.code)

        await env.store.pair()
        let failure = try #require(env.store.failure)
        #expect(failure.canRetry)
        #expect(env.store.pairingCode != nil, "a retry must not require a rescan")

        await env.store.pair()

        #expect(env.store.pairedMachine != nil)
        let scanned = try PairingCode.decode(Self.bootstrapVector.code)
        #expect(await env.connector.capturedCodes == [scanned, scanned])
    }

    @Test func verifyFailureRetriesWithoutTheBootstrapKey() async throws {
        let env = try makeEnv(outcomes: [
            .fails(.verificationFailed(detail: "timeout")),
            .succeeds(Self.pairedResult),
        ])
        defer { env.cleanup() }
        env.store.submit(scannedCode: Self.bootstrapVector.code)

        await env.store.pair()
        #expect(try #require(env.store.failure).canRetry)

        await env.store.pair()

        #expect(env.store.pairedMachine != nil)
        let codes = await env.connector.capturedCodes
        #expect(codes.count == 2)
        // Enrollment already landed on the Host; the retry repeats only the
        // Device Key reconnect instead of burning the spent Bootstrap Key.
        #expect(codes.first?.bootstrap != nil)
        #expect(codes.last?.bootstrap == nil)
        #expect(codes.last?.addresses == codes.first?.addresses)
        #expect(codes.last?.username == codes.first?.username)
    }

    /// The bootstrap-less retry code is rebuilt field by field; where the
    /// code was shown must survive it, or a retried machine code would vouch
    /// for a Herdr TUI that `heeler-pair` never saw.
    @Test func verifyRetryKeepsWhereTheCodeWasShown() async throws {
        let env = try makeEnv(outcomes: [
            .fails(.verificationFailed(detail: "timeout")),
            .succeeds(Self.pairedResult),
        ])
        defer { env.cleanup() }
        env.store.submit(scannedCode: Self.machineVector.code)

        await env.store.pair()
        #expect(try #require(env.store.failure).canRetry)
        await env.store.pair()

        #expect(await env.connector.capturedCodes.last?.source == .machine)
        #expect(try #require(env.store.pairedMachine).runsHerdrTUI == false)
    }

    /// The bootstrap-less retry code is rebuilt field by field; the Herdr
    /// Endpoint must survive it, or the retried Host would silently target
    /// the default socket.
    @Test func verifyRetryKeepsTheHerdrEndpoint() async throws {
        let env = try makeEnv(outcomes: [
            .fails(.verificationFailed(detail: "timeout")),
            .succeeds(Self.pairedResult),
        ])
        defer { env.cleanup() }
        env.store.submit(scannedCode: Self.endpointVector.code)
        let scanned = try PairingCode.decode(Self.endpointVector.code)
        let expected = try #require(scanned.endpoint)

        await env.store.pair()
        #expect(try #require(env.store.failure).canRetry)
        await env.store.pair()

        let codes = await env.connector.capturedCodes
        #expect(codes.count == 2)
        #expect(codes.last?.bootstrap == nil)
        #expect(codes.last?.endpoint == expected)
        let paired = try #require(env.store.pairedHost)
        #expect(paired.herdrEndpoint == expected)
        #expect(env.catalog.hosts.first?.herdrEndpoint == expected)
    }

    @Test func secondVerifyFailureAfterEnrollmentKeepsTheEnrolledCopy() async throws {
        let env = try makeEnv(outcomes: [
            .fails(.verificationFailed(detail: "timeout")),
            .fails(.verificationFailed(detail: "still no route")),
        ])
        defer { env.cleanup() }
        env.store.submit(scannedCode: Self.bootstrapVector.code)

        await env.store.pair()
        // First verify failure strips the spent Bootstrap Key for the retry.
        #expect(try #require(env.store.failure).message.contains("enrolled"))

        await env.store.pair()

        // Enrollment already landed, so the retry ran bootstrap-less. The copy
        // must stay truthful about that (this device WAS enrolled) instead of
        // regressing to the config-only "authorized_keys" guidance just because
        // the retry code no longer carries a Bootstrap Key. It also stays
        // retryable: only the Device Key reconnect remains to finish.
        let failure = try #require(env.store.failure)
        #expect(failure.message.contains("enrolled"))
        #expect(!failure.message.contains("authorized_keys"))
        #expect(failure.canRetry)
        let codes = await env.connector.capturedCodes
        #expect(codes.count == 2)
        #expect(codes.first?.bootstrap != nil)
        #expect(codes.last?.bootstrap == nil)
    }

    @Test func configOnlyVerifyFailurePointsAtManualAuthorization() async throws {
        let env = try makeEnv(outcomes: [.fails(.verificationFailed(detail: "auth failed"))])
        defer { env.cleanup() }
        env.store.submit(scannedCode: Self.configOnlyCode)

        await env.store.pair()

        let failure = try #require(env.store.failure)
        #expect(failure.canRetry == false)
        #expect(failure.message.contains("authorized_keys"))
    }

    @Test func corruptDeviceKeyFailsBeforeTheCeremony() async throws {
        let account = "device-ed25519-private-key"
        let secrets = InMemorySecretStore()
        try secrets.write(Data("not-an-ed25519-key".utf8), account: account)
        let env = try makeEnv(
            credentials: HostCredentialsProvider(
                deviceKeys: DeviceKeyStore(secrets: secrets, account: account), secrets: secrets))
        defer { env.cleanup() }
        env.store.submit(scannedCode: Self.bootstrapVector.code)

        await env.store.pair()

        let failure = try #require(env.store.failure)
        #expect(failure.canRetry == false)
        #expect(failure.message.contains("Device Key"))
        #expect(await env.connector.capturedCodes.isEmpty)
        #expect(env.catalog.hosts.isEmpty)
    }

    @Test func unwritableCatalogSurfacesTheSaveFailureAndPinsNothing() async throws {
        let env = try makeEnv(corruptCatalog: true)
        defer { env.cleanup() }
        env.store.submit(scannedCode: Self.endpointVector.code)

        await env.store.pair()

        #expect(env.store.pairedHost == nil)
        let failure = try #require(env.store.failure)
        #expect(failure.canRetry == false)
        #expect(failure.message.contains("could not be saved"))
        #expect(await env.knownHosts.fingerprint(host: "10.0.0.7", port: 22) == nil)
    }
}
