import Foundation
import Testing

@testable import HeelerCore
import HeelerCoreTestSupport

@Suite("Preflight report")
struct PreflightReportTests {
    private let fingerprintA = HostKeyFingerprint(publicKeyBlob: Data("blob-a".utf8))
    private let fingerprintB = HostKeyFingerprint(publicKeyBlob: Data("blob-b".utf8))

    @Test func successPassesEveryCheck() {
        let report = PreflightReport.allPassed
        for check in PreflightCheck.allCases {
            #expect(report[check] == .passed)
        }
        #expect(report.isFullyPassed)
    }

    @Test func failurePassesEarlierChecksAndBlocksLaterOnes() {
        let socketPath = "/home/dev/.config/herdr/herdr.sock"
        let report = PreflightReport.failure(
            .socketNotFound(path: socketPath), authMethod: .deviceKey)

        #expect(report[.connection] == .passed)
        #expect(report[.remoteEnvironment] == .passed)
        guard case .failed(let hint) = report[.herdrInstalled] else {
            Issue.record("herdr check should fail")
            return
        }
        #expect(hint.contains(socketPath))
        #expect(report[.serverRunning] == .blocked)
        #expect(report[.protocolCompatible] == .blocked)
        #expect(!report.isFullyPassed)
    }

    /// SSH access plus a running herdr are the whole Host contract now
    /// (ADR 0011): the checklist must not send anyone off to install a helper.
    @Test func theChecklistNeverAsksForSocat() {
        for check in PreflightCheck.allCases {
            #expect(!check.title(for: .herdrTUI).localizedCaseInsensitiveContains("socat"))
        }
    }

    @Test func streamLocalFailureGuidesTowardForwardingRatherThanInstallation() {
        let report = PreflightReport.failure(
            .streamLocalOpenFailed(path: "/home/dev/.config/herdr/herdr.sock"),
            authMethod: .deviceKey)
        guard case .failed(let hint) = report[.serverRunning] else {
            Issue.record("server check should fail")
            return
        }
        #expect(hint.localizedCaseInsensitiveContains("stream-local forwarding"))
        #expect(!hint.localizedCaseInsensitiveContains("socat"))
        #expect(!hint.localizedCaseInsensitiveContains("install"))
    }

    @Test(arguments: [
        (TransportError.sshUnreachable(detail: "refused"), PreflightCheck.connection),
        (.authenticationFailed, .connection),
        (.deviceKeyCorrupt, .connection),
        (.rsaKeyCorrupt, .connection),
        (.rsaSignatureUnsupported, .connection),
        (.hostKeyRejected(
            presented: HostKeyFingerprint(publicKeyBlob: Data("blob-a".utf8))), .connection),
        (.timedOut, .connection),
        // Not reachable from connect+ping; keep the closed taxonomy total.
        (.gitTimedOut, .connection),
        (.hostFileTimedOut, .connection),
        (.hostFileUnreadable(status: 3), .connection),
        (.hostStoreUnreadable(detail: "OpenCode's database is busy."), .connection),
        (.cancelled, .connection),
        (.channelFailed(detail: "boom"), .connection),
        (.attachExited(status: 1, output: "herdr: lost connection"), .connection),
        (.eventsChannelAlreadyOpen, .connection),
        (.herdrBinaryNotFound, .herdrInstalled),
        (.herdrLauncherNotFound(path: "/opt/example/bin/herdr"), .herdrInstalled),
        (.hostFeatureUnavailable(feature: "Windows requires remote-api-bridge"), .remoteEnvironment),
        (.jumpHostFailed(.sshUnreachable(detail: "refused")), .connection),
        (.tcpForwardingUnavailable, .connection),
        (.socketNotFound(path: "/home/dev/.config/herdr/herdr.sock"), .herdrInstalled),
        (.homeDirectoryUnresolvable(detail: "no $HOME"), .remoteEnvironment),
        (.streamLocalOpenFailed(path: "/home/dev/.config/herdr/herdr.sock"), .serverRunning),
        // Below the floor: the only direction that still produces this error
        // (#140 made a newer server usable rather than a mismatch).
        (.protocolVersionMismatch(server: 16, supported: 17), .protocolCompatible),
        (.malformedResponse("junk"), .protocolCompatible),
    ])
    func mapsEveryTransportErrorOntoItsCheck(error: TransportError, check: PreflightCheck) {
        let report = PreflightReport.failure(error, authMethod: .deviceKey)
        guard case .failed = report[check] else {
            Issue.record("\(error) should fail the \(check) check")
            return
        }
    }

    @Test func hostKeyMismatchHintNamesBothFingerprints() {
        let report = PreflightReport.failure(
            .hostKeyMismatch(known: fingerprintA, presented: fingerprintB), authMethod: .deviceKey)
        guard case .failed(let hint) = report[.connection] else {
            Issue.record("connection check should fail")
            return
        }
        #expect(hint.contains(fingerprintA.displayString))
        #expect(hint.contains(fingerprintB.displayString))
    }

    @Test func authenticationHintDependsOnTheAuthMethod() {
        let keyReport = PreflightReport.failure(.authenticationFailed, authMethod: .deviceKey)
        let rsaReport = PreflightReport.failure(.authenticationFailed, authMethod: .rsaKey)
        let passwordReport = PreflightReport.failure(.authenticationFailed, authMethod: .password)
        guard case .failed(let keyHint) = keyReport[.connection],
            case .failed(let rsaHint) = rsaReport[.connection],
            case .failed(let passwordHint) = passwordReport[.connection]
        else {
            Issue.record("connection check should fail")
            return
        }
        #expect(keyHint.contains("~/.ssh/authorized_keys"))
        // Windows OpenSSH reads an administrator's keys from here alone.
        #expect(keyHint.contains(#"C:\ProgramData\ssh\administrators_authorized_keys"#))
        #expect(keyHint.contains("only Administrators and SYSTEM"))
        #expect(rsaHint.contains("RSA Key"))
        #expect(rsaHint.contains("SSH identities"))
        #expect(passwordHint.contains("password"))
    }

    @Test func unsupportedRSASignatureIsNotReportedAsARejectedKey() {
        let direct = PreflightReport.failure(.rsaSignatureUnsupported, authMethod: .rsaKey)
        let jump = PreflightReport.failure(
            .jumpHostFailed(.rsaSignatureUnsupported), authMethod: .rsaKey)
        guard case .failed(let directHint) = direct[.connection],
            case .failed(let jumpHint) = jump[.connection]
        else {
            Issue.record("connection check should fail")
            return
        }
        #expect(directHint.contains("rsa-sha2-512"))
        #expect(!directHint.contains("rejected"))
        #expect(jumpHint.contains("Jump Host"))
        #expect(jumpHint.contains("rsa-sha2-512"))
    }

    @Test func jumpHostFailureHintNamesTheFirstHop() {
        let report = PreflightReport.failure(
            .jumpHostFailed(.authenticationFailed), authMethod: .password)
        guard case .failed(let hint) = report[.connection] else {
            Issue.record("connection check should fail")
            return
        }
        #expect(hint.contains("Jump Host"))
        #expect(hint.contains("same password"))
    }

    @Test func forwardingPolicyHintNamesTheRequiredServerSetting() {
        let report = PreflightReport.failure(
            .tcpForwardingUnavailable, authMethod: .deviceKey)
        guard case .failed(let hint) = report[.connection] else {
            Issue.record("connection check should fail")
            return
        }
        #expect(hint.contains("Jump Host"))
        #expect(hint.contains("AllowTcpForwarding"))
    }

    @Test func protocolMismatchHintNamesBothVersions() {
        let report = PreflightReport.failure(
            .protocolVersionMismatch(server: 16, supported: 17), authMethod: .deviceKey)
        guard case .failed(let hint) = report[.protocolCompatible] else {
            Issue.record("protocol check should fail")
            return
        }
        #expect(hint.contains("16"))
        #expect(hint.contains("17"))
    }

    @Test func missingHerdrLauncherFailsHerdrInstalledNamingTheLauncher() {
        let report = PreflightReport.failure(
            .herdrLauncherNotFound(path: "/Users/ada/Library/Application Support/Example/bin/herdr"),
            authMethod: .deviceKey, usesHerdrEndpoint: true)
        #expect(report[.remoteEnvironment] == .passed)
        #expect(
            report[.herdrInstalled]
                == .failed(
                    hint: "The Herdr launcher at "
                        + "/Users/ada/Library/Application Support/Example/bin/herdr could not run. "
                        + "Check that this launcher exists, is executable, and can start Herdr. "
                        + "Pair the Host again if its path changed."))
        #expect(report[.serverRunning] == .blocked)
    }

    /// Without an endpoint the socket and protocol hints stay byte for byte
    /// what they were before ADR 0023.
    @Test func hostsWithoutAnEndpointKeepTheirSocketAndProtocolHints() {
        let path = "/home/dev/.config/herdr/herdr.sock"
        let cases: [(TransportError, PreflightCheck, String)] = [
            (
                .socketNotFound(path: path), .herdrInstalled,
                "No Herdr socket at \(path). Install and start Herdr on the Host, "
                    + "or fix the session name."
            ),
            (
                .streamLocalOpenFailed(path: path), .serverRunning,
                "Could not open the Herdr socket at \(path). Start Herdr on the Host, "
                    + "or enable SSH stream-local forwarding and run the checks again."
            ),
            (
                .protocolVersionMismatch(server: 16, supported: 17), .protocolCompatible,
                "The Host speaks Herdr protocol 16; this app needs at least 17. "
                    + "Update Herdr on the Host."
            ),
        ]
        for (error, check, hint) in cases {
            let byDefault = PreflightReport.failure(error, authMethod: .deviceKey)
            let explicit = PreflightReport.failure(
                error, authMethod: .deviceKey, usesHerdrEndpoint: false)
            #expect(byDefault[check] == .failed(hint: hint))
            #expect(explicit[check] == .failed(hint: hint))
        }
    }

    /// Endpoint recovery names the configured instance, not its provider.
    @Test func endpointHostsPointSocketAndProtocolHintsAtTheConfiguredInstance() {
        let path = "/Users/ada/Library/Application Support/Example/herdr/herdr.sock"
        let cases: [(TransportError, PreflightCheck, String)] = [
            (
                .socketNotFound(path: path), .herdrInstalled,
                "No Herdr socket at \(path). Start the Herdr instance configured for this Host "
                    + "and verify its socket path, then run the checks again."
            ),
            (
                .streamLocalOpenFailed(path: path), .serverRunning,
                "Could not open the Herdr socket at \(path). Start the Herdr instance "
                    + "configured for this Host, or enable SSH stream-local forwarding and run the "
                    + "checks again."
            ),
            (
                .protocolVersionMismatch(server: 16, supported: 17), .protocolCompatible,
                "The Host speaks Herdr protocol 16; this app needs at least 17. "
                    + "Update the Herdr instance configured for this Host."
            ),
        ]
        for (error, check, hint) in cases {
            let report = PreflightReport.failure(
                error, authMethod: .deviceKey, usesHerdrEndpoint: true)
            #expect(report[check] == .failed(hint: hint))
        }
    }

    /// Each herdr-core outcome fails the check it disproves and says all of
    /// its presentation; what comes after it stays unknown.
    @Test func herdrCoreOutcomesFailTheCheckTheyDisprove() {
        let cases: [(TransportError, PreflightCheck)] = [
            (.herdrCoreNotInstalled, .herdrInstalled),
            (.herdrCoreNotRunning(socketPath: "/s", socketFilePresent: false), .serverRunning),
            (.herdrCoreNotRunning(socketPath: "/s", socketFilePresent: true), .serverRunning),
            (.herdrCoreSocketPathTooLong(path: "/s", limit: 103), .serverRunning),
            (.herdrCoreForwardingRefused(socketPath: "/s"), .serverRunning),
            (.herdrCoreUpdateRequired(command: "/opt/herdr-core update"), .protocolCompatible),
        ]
        for (error, check) in cases {
            let report = PreflightReport.failure(error, authMethod: .deviceKey)
            #expect(report[check] == .failed(hint: error.presentation.message), "\(error)")
            #expect(report[.connection] == .passed)
            #expect(!report.isFullyPassed)
        }
    }

    @Test func plainFailureAttachesTheGivenHintToTheGivenCheck() {
        let report = PreflightReport.failure(check: .connection, hint: "no password saved")
        #expect(report[.connection] == .failed(hint: "no password saved"))
        #expect(report[.herdrInstalled] == .blocked)
    }

    @Test func aRefusedSessionNameFailsTheEnvironmentCheckWithOnePeriod() throws {
        let refusal = try #require(HerdrCoreSessionName.windowsRefusal("my work"))
        let report = PreflightReport.failure(.herdrCoreSessionNameRefused(reason: refusal), authMethod: .deviceKey)
        let hint = "This session name can't be used: \(refusal) Edit the Host's session name."
        #expect(report[.remoteEnvironment] == .failed(hint: hint))
    }

    /// That refusal is a whole sentence already.
    @Test func aFeatureThatEndsItsOwnSentenceGetsNoSecondPeriod() throws {
        let refusal = try #require(HerdrCoreSessionName.windowsRefusal("my work"))
        let report = PreflightReport.failure(.hostFeatureUnavailable(feature: refusal), authMethod: .deviceKey)
        #expect(report[.remoteEnvironment] == .failed(hint: refusal))
        #expect(
            PreflightReport.failure(.hostFeatureUnavailable(feature: "Uploads"), authMethod: .deviceKey)[.remoteEnvironment]
                == .failed(hint: "Uploads."))
    }
}
