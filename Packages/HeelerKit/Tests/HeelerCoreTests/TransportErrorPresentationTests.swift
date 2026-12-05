import Foundation
import Testing

@testable import HeelerCore
import HeelerCoreTestSupport

@Suite("Transport error presentation")
struct TransportErrorPresentationTests {
    @Test func uncertainCoreMutationRequiresInspectionInsteadOfAutomaticRetry() {
        let failure = TransportError.coreMutationOutcomeUnknown
        #expect(!failure.isRetryable)
        #expect(!TransportError.jumpHostFailed(failure).isRetryable)
        #expect(failure.presentation.summary == "The Host did not confirm the action")
        #expect(failure.presentation.detail == "It may still complete. Check the Terminal before trying again.")
        #expect(failure.presentation.recoverySuggestion == nil)
    }

    @Test func herdrCoreOutcomesHaveASummaryDetailAndRecovery() {
        let notInstalled = TransportError.herdrCoreNotInstalled.presentation
        #expect(notInstalled.summary == "Herdr Core is not installed")
        #expect(notInstalled.detail?.contains("~/.local/bin/herdr-core") == true)
        #expect(notInstalled.detail?.contains("native Windows") == true)
        #expect(notInstalled.recoverySuggestion?.contains("Install") == true)

        let stopped = TransportError.herdrCoreNotRunning(
            socketPath: "/run/s.sock", socketFilePresent: false).presentation
        #expect(stopped.summary == "Herdr Core is not running")
        #expect(stopped.detail?.contains("/run/s.sock") == true)
        #expect(stopped.recoverySuggestion?.contains("Start the core") == true)
        #expect(stopped.message.contains("forwarding") == false)

        let update = TransportError.herdrCoreUpdateRequired(
            command: "/home/me/.local/bin/herdr-core update").presentation
        #expect(update.summary == "Herdr Core needs an update")
        #expect(update.detail != nil)
        #expect(update.recoverySuggestion?.contains("/home/me/.local/bin/herdr-core update") == true)

        let path = "/run/" + String(repeating: "a", count: 120)
        let tooLong = TransportError.herdrCoreSocketPathTooLong(path: path, limit: 107).presentation
        #expect(tooLong.summary == "The Herdr Core socket path is too long")
        #expect(tooLong.detail?.contains(path) == true)
        #expect(tooLong.detail?.contains("107") == true)
        #expect(tooLong.recoverySuggestion?.contains("shorter") == true)
        #expect(tooLong.message.contains("not running") == false)
    }

    /// The refusal is already whole sentences, so the presentation adds no second
    /// period, and it names the session name rather than a missing feature (#587).
    @Test(arguments: ["my work", "a/b"])
    func aRefusedSessionNameSaysSoInOneSentence(name: String) throws {
        let reason = try #require(
            HerdrCoreSessionName.windowsRefusal(name) ?? HerdrCoreSessionName.refusal(name))
        let error = TransportError.herdrCoreSessionNameRefused(reason: reason)
        #expect(!error.isRetryable)
        #expect(error.presentation.summary == "This session name can't be used")
        #expect(error.presentation.recoverySuggestion == "Edit the Host's session name.")
        #expect(error.presentation.message.contains(reason))
        #expect(!error.presentation.message.contains(".."))
        #expect(!error.presentation.message.contains("unavailable"))
    }

    /// SSH reports a missing socket, a refused one and a forbidden path alike,
    /// so a socket file left behind cannot say which cause it is.
    @Test func notRunningWithASocketFileNamesBothCauses() {
        let presentation = TransportError.herdrCoreNotRunning(
            socketPath: "/run/s.sock", socketFilePresent: true).presentation
        #expect(presentation.summary == "Herdr Core is not running")
        let detail = presentation.detail ?? ""
        #expect(detail.contains("/run/s.sock"))
        #expect(detail.contains("stopped or crashed"))
        #expect(detail.contains("refuses socket forwarding"))
        #expect(presentation.recoverySuggestion?.contains("stream-local forwarding") == true)
    }

    /// A core that just reported itself running leaves one cause, so the copy
    /// names no stopped core.
    @Test func forwardingRefusedNamesOnlyThatCause() {
        let error = TransportError.herdrCoreForwardingRefused(socketPath: "/run/s.sock")
        #expect(error.presentation.summary == "The SSH server refuses socket forwarding")
        #expect(error.presentation.detail?.contains("/run/s.sock") == true)
        #expect(error.presentation.recoverySuggestion?.contains("stream-local forwarding") == true)
        #expect(!error.presentation.message.contains("not running"))
        #expect(!error.presentation.message.contains("stopped"))
        #expect(!error.isRetryable)
    }

    /// Not running can end on its own. The others stay as they are until
    /// someone acts on the Host, so no retry is made for them.
    @Test func notRunningIsRetryableAndTheOthersNeedTheUser() {
        #expect(TransportError.herdrCoreNotRunning(socketPath: "/s", socketFilePresent: false).isRetryable)
        #expect(TransportError.herdrCoreNotRunning(socketPath: "/s", socketFilePresent: true).isRetryable)
        #expect(!TransportError.herdrCoreNotInstalled.isRetryable)
        #expect(!TransportError.herdrCoreUpdateRequired(command: "/x update").isRetryable)
        #expect(!TransportError.herdrCoreSocketPathTooLong(path: "/s", limit: 103).isRetryable)
    }

    @Test func gitDeadlineIsNotRetryableOrPresentedAsAConnectionFailure() {
        let failure = TransportError.gitTimedOut
        #expect(!failure.isRetryable)
        #expect(!TransportError.jumpHostFailed(failure).isRetryable)
        #expect(failure.presentation.summary == "Reading Changes timed out")
        #expect(failure.presentation.detail == nil)
        #expect(failure.presentation.recoverySuggestion == nil)
    }

    @Test func chatFileFailuresAreNotRetryable() {
        let timeout = TransportError.hostFileTimedOut
        #expect(!timeout.isRetryable)
        #expect(timeout.presentation.summary == "Reading the conversation timed out")
        #expect(timeout.presentation.detail == nil)

        let refused = TransportError.hostFileUnreadable(status: 3)
        #expect(!refused.isRetryable)
        #expect(refused.presentation.summary == "The conversation file cannot be read")
        #expect(refused.presentation.detail == "SFTP status 3")
        #expect(refused.presentation.recoverySuggestion == "Check the file's permissions on the Host.")
    }

    /// The detail is the whole message. A reader's own line cut at its limit
    /// keeps its ellipsis, under a summary that says what failed.
    @Test func hostStoreUnreadableExplainsItself() {
        let busy = TransportError.hostStoreUnreadable(detail: "OpenCode's database is busy.")
        #expect(!busy.isRetryable)
        #expect(busy.presentation.summary == "OpenCode's database is busy")
        #expect(busy.presentation.detail == nil)
        #expect(busy.presentation.recoverySuggestion == nil)
        #expect(busy.presentation.explanation == "OpenCode's database is busy.")

        let line = TransportError.hostStoreUnreadable(detail: "Error: disk I/O error")
        #expect(line.presentation.explanation == "Error: disk I/O error.")

        let long = "Runtime error near line 9: " + String(repeating: "x", count: 172) + "…"
        let cut = TransportError.hostStoreUnreadable(detail: long)
        #expect(!cut.isRetryable)
        #expect(cut.presentation.summary == "OpenCode's database couldn't be read")
        #expect(cut.presentation.detail == long)
        #expect(cut.presentation.explanation == "OpenCode's database couldn't be read: \(long)")
    }

    private static let homebrewPATH =
        "Put Herdr's install directory on the account's non-interactive SSH PATH."

    private static let socketGuidance =
        "Herdr is not running on this Host. If it is running, check SSH stream-local forwarding."

    private static let knownKey = HostKeyFingerprint(
        digest: Data(repeating: 0x11, count: 32), algorithm: "ssh-ed25519")
    private static let presentedKey = HostKeyFingerprint(
        digest: Data(repeating: 0x22, count: 32), algorithm: "ssh-ed25519")

    // MARK: Byte-identical messages

    @Test func streamLocalOpenFailureRecomposesByteIdentically() {
        let presentation = TransportError.streamLocalOpenFailed(path: "/tmp/herdr.sock")
            .presentation
        #expect(presentation.message == Self.socketGuidance)
        #expect(presentation.summary == "Herdr is not running on this Host")
        #expect(presentation.detail == nil)
        #expect(
            presentation.recoverySuggestion
                == "If it is running, check SSH stream-local forwarding.")
    }

    @Test func corruptRSAKeyNamesEveryAffectedHost() {
        let presentation = TransportError.rsaKeyCorrupt.presentation
        #expect(presentation.summary == "The RSA Key is corrupted")
        #expect(presentation.detail == nil)
        #expect(presentation.recoverySuggestion?.contains("every Host") == true)
    }

    @Test func unsupportedRSASignaturePointsAtTheHostConfiguration() {
        let presentation = TransportError.rsaSignatureUnsupported.presentation
        #expect(presentation.summary == "The Host does not accept RSA-SHA2-512")
        #expect(presentation.detail == nil)
        #expect(presentation.recoverySuggestion?.contains("rsa-sha2-512") == true)
    }

    @Test func theEightUnchangedMessagesRecomposeByteForByte() {
        let cases: [(TransportError, String)] = [
            (
                .streamLocalOpenFailed(path: "/tmp/herdr.sock"),
                Self.socketGuidance
            ),
            (
                .authenticationFailed,
                "Authentication failed. Update this Host's credentials or authorized key."
            ),
            (
                .herdrBinaryNotFound,
                "Herdr is not on this Host's SSH PATH. \(Self.homebrewPATH)"
            ),
            (
                .tcpForwardingUnavailable,
                "SSH TCP forwarding is disabled. Enable it on the Jump Host."
            ),
            (
                .deviceKeyCorrupt,
                "The Device Key is corrupted. Replace it and install the new public key on the Host."
            ),
            (
                .hostKeyRejected(presented: Self.presentedKey),
                "The host key is not trusted. Verify it before reconnecting."
            ),
            (
                .hostKeyMismatch(known: Self.knownKey, presented: Self.presentedKey),
                "The host key changed. Verify the machine before updating trust."
            ),
            (
                .eventsChannelAlreadyOpen,
                "The connection is busy. Close the other terminal before reconnecting."
            ),
            (
                .terminalChannelAlreadyOpen,
                "The connection is busy. Close the other terminal before reconnecting."
            ),
        ]
        for (error, expected) in cases {
            #expect(error.presentation.message == expected)
        }
    }

    // MARK: Retryable set

    @Test func retryableSummariesAndSuggestions() throws {
        let unreachable = TransportError.sshUnreachable(detail: "connection refused")
        #expect(unreachable.presentation.summary == "SSH unavailable")
        #expect(unreachable.presentation.detail == "connection refused")
        #expect(
            unreachable.presentation.recoverySuggestion
                == "Check that the Host is awake and reachable, then verify its address and port.")

        #expect(TransportError.timedOut.presentation.summary == "Connection timed out")
        #expect(TransportError.timedOut.presentation.detail == nil)
        #expect(TransportError.timedOut.presentation.recoverySuggestion == nil)

        #expect(TransportError.cancelled.presentation.summary == "Connection cancelled")
        #expect(TransportError.cancelled.presentation.recoverySuggestion == nil)

        let dropped = TransportError.channelFailed(detail: "connection reset")
        #expect(dropped.presentation.summary == "Connection dropped")
        #expect(dropped.presentation.detail == "connection reset")
        #expect(dropped.presentation.recoverySuggestion == nil)

        let exited = TransportError.attachExited(
            status: 1, output: "herdr: lost connection to server: server closed connection")
        #expect(exited.isRetryable)
        #expect(exited.presentation.summary == "Herdr exited with status 1")
        #expect(
            exited.presentation.detail
                == "herdr: lost connection to server: server closed connection")
        #expect(exited.presentation.recoverySuggestion == nil)
        // herdr's own closing period is not doubled.
        #expect(
            TransportError.attachExited(status: 3, output: "Error: no such pane.")
                .presentation.message == "Herdr exited with status 3: Error: no such pane.")
        #expect(
            TransportError.attachExited(status: 1, output: nil).presentation.message
                == "Herdr exited with status 1.")
        // Only a full stop is herdr's to drop; a question keeps its mark and
        // gets no period after it.
        #expect(
            TransportError.attachExited(status: 3, output: "Error: is the server running?")
                .presentation.message == "Herdr exited with status 3: Error: is the server running?")
        // A line cut short at its ellipsis gets no period after it.
        let cut = try #require(
            AttachExitDiagnostic.line(
                fromOutput: "herdr: \(String(repeating: "x", count: 300))\n"))
        #expect(
            TransportError.attachExited(status: 1, output: cut).presentation.message
                == "Herdr exited with status 1: \(cut)")

        let rejected = TransportError.apiRejected(
            code: "pane_not_found", message: "pane w11:p9 not found")
        #expect(rejected.presentation.summary == "Herdr rejected the request")
        #expect(rejected.presentation.detail == "pane w11:p9 not found (pane_not_found)")
        #expect(rejected.presentation.recoverySuggestion == nil)
    }

    @Test func onlyUnreachableAmongRetryableCasesNamesAnAction() {
        let retryable: [TransportError] = [
            .sshUnreachable(detail: "down"),
            .timedOut,
            .cancelled,
            .channelFailed(detail: "reset"),
            .attachExited(status: 1, output: "herdr: lost connection to server"),
            .apiRejected(code: "busy", message: "try later"),
            .jumpHostFailed(.sshUnreachable(detail: "down")),
            .jumpHostFailed(.timedOut),
            .jumpHostFailed(.cancelled),
            .jumpHostFailed(.channelFailed(detail: "reset")),
            .jumpHostFailed(.apiRejected(code: "busy", message: "try later")),
        ]
        for error in retryable {
            let hasSuggestion = error.presentation.recoverySuggestion != nil
            let shouldSuggest: Bool
            switch error {
            case .sshUnreachable, .jumpHostFailed(.sshUnreachable):
                shouldSuggest = true
            default:
                shouldSuggest = false
            }
            #expect(hasSuggestion == shouldSuggest)
        }
    }

    // MARK: Jump Host

    @Test func jumpHostMappingIsTargetAware() {
        let cases: [(TransportError, String, String?, String?)] = [
            (
                .jumpHostFailed(.sshUnreachable(detail: "refused")),
                "Jump Host unavailable",
                "refused",
                "Check that the Jump Host is awake and reachable, then verify its address and port."
            ),
            (
                .jumpHostFailed(.authenticationFailed),
                "The Jump Host rejected authentication",
                nil,
                "Update the Jump Host's credentials or authorized key."
            ),
            (
                .jumpHostFailed(.hostKeyRejected(presented: Self.presentedKey)),
                "The Jump Host's key is not trusted",
                nil,
                "Verify it before reconnecting."
            ),
            (
                .jumpHostFailed(
                    .hostKeyMismatch(known: Self.knownKey, presented: Self.presentedKey)),
                "The Jump Host's key changed",
                nil,
                "Verify the machine before updating trust."
            ),
            (
                .jumpHostFailed(.tcpForwardingUnavailable),
                "SSH TCP forwarding is disabled on the Jump Host",
                nil,
                "Enable it on the Jump Host."
            ),
            (
                .jumpHostFailed(.timedOut),
                "The Jump Host did not answer in time",
                nil,
                nil
            ),
            (
                .jumpHostFailed(.cancelled),
                "Jump Host connection cancelled",
                nil,
                nil
            ),
            (
                .jumpHostFailed(.channelFailed(detail: "reset")),
                "The Jump Host connection dropped",
                "reset",
                nil
            ),
            (
                .jumpHostFailed(.deviceKeyCorrupt),
                "The Device Key is corrupted",
                nil,
                "Replace it and install the new public key on the Host."
            ),
            (
                .jumpHostFailed(.rsaKeyCorrupt),
                "The RSA Key is corrupted",
                nil,
                "Replace it and register the new public key on every Host that uses it."
            ),
            (
                .jumpHostFailed(.rsaSignatureUnsupported),
                "The Jump Host does not accept RSA-SHA2-512",
                nil,
                "Enable rsa-sha2-512 signatures on the Jump Host, or choose another "
                    + "authentication method."
            ),
        ]
        for (error, summary, detail, suggestion) in cases {
            #expect(error.presentation.summary == summary)
            #expect(error.presentation.detail == detail)
            #expect(error.presentation.recoverySuggestion == suggestion)
        }
    }

    @Test func jumpHostAuthenticationDoesNotTellTheUserToFixTheHost() {
        let presentation = TransportError.jumpHostFailed(.authenticationFailed).presentation
        #expect(!presentation.message.contains("this Host's credentials"))
        #expect(presentation.message.contains("Jump Host"))
    }

    @Test func jumpHostFallbackDropsAnUnretargetedSuggestion() {
        let fallbacks: [TransportError] = [
            .socketNotFound(path: "/tmp/herdr.sock"),
            .streamLocalOpenFailed(path: "/tmp/herdr.sock"),
            .herdrBinaryNotFound,
            .herdrLauncherNotFound(path: "/opt/example/bin/herdr"),
            .protocolVersionMismatch(server: 18, supported: 19),
            .homeDirectoryUnresolvable(detail: "echo $HOME failed"),
            .malformedResponse("{"),
            .apiRejected(code: "busy", message: "try later"),
            .eventsChannelAlreadyOpen,
            .terminalChannelAlreadyOpen,
        ]
        for underlying in fallbacks {
            let presentation = TransportError.jumpHostFailed(underlying).presentation
            #expect(presentation.summary == "Jump Host: \(underlying.presentation.summary)")
            #expect(presentation.detail == underlying.presentation.detail)
            #expect(presentation.recoverySuggestion == nil)
        }
    }

    @Test func nestedJumpHostFailureCollapsesRatherThanStackingPrefixes() {
        let inner = TransportError.jumpHostFailed(.authenticationFailed)
        let presentation = TransportError.jumpHostFailed(inner).presentation
        #expect(presentation.summary == "The Jump Host rejected authentication")
        #expect(!presentation.summary.contains("Jump Host: Jump Host"))
    }

    @Test func aJumpHostKeyMismatchKeepsTheSecurityClassification() {
        let mismatch = TransportError.hostKeyMismatch(
            known: Self.knownKey, presented: Self.presentedKey)
        #expect(mismatch.isHostKeySecurityFailure)
        #expect(TransportError.jumpHostFailed(mismatch).isHostKeySecurityFailure)
        #expect(
            TransportError.jumpHostFailed(.jumpHostFailed(mismatch))
                .isHostKeySecurityFailure)
        #expect(!TransportError.jumpHostFailed(.timedOut).isHostKeySecurityFailure)
        #expect(!TransportError.authenticationFailed.isHostKeySecurityFailure)
    }

    // MARK: Non-retryable copy that gained detail

    @Test func socketNotFoundIncludesThePath() {
        let presentation = TransportError.socketNotFound(path: "/tmp/herdr.sock").presentation
        #expect(presentation.summary == "The Herdr socket was not found")
        #expect(presentation.detail == "/tmp/herdr.sock")
        #expect(presentation.recoverySuggestion == "Check this Host's session.")
        #expect(
            presentation.message
                == "The Herdr socket was not found: /tmp/herdr.sock. Check this Host's session.")
    }

    /// An endpoint Host has no session to fix (ADR 0023). Every other error,
    /// and every Host without an endpoint, keeps the shared copy.
    @Test func endpointHostsAreToldToStartTheConfiguredInstance() {
        let missing = TransportError.socketNotFound(path: "/tmp/herdr/herdr.sock")
        #expect(
            missing.presentation(usesHerdrEndpoint: true).message
                == "The Herdr socket was not found: /tmp/herdr/herdr.sock. "
                + "Start the Herdr instance configured for this Host and verify its socket path.")
        #expect(missing.presentation(usesHerdrEndpoint: false) == missing.presentation)
        let mismatch = TransportError.protocolVersionMismatch(server: 16, supported: 17)
        #expect(mismatch.presentation(usesHerdrEndpoint: true) == mismatch.presentation)
    }

    @Test func missingHerdrLauncherNamesItsPathAndHowToRepairIt() {
        let failure = TransportError.herdrLauncherNotFound(
            path: "/Users/ada/Library/Application Support/Example/bin/herdr")
        #expect(!failure.isRetryable)
        #expect(!TransportError.jumpHostFailed(failure).isRetryable)
        let presentation = failure.presentation
        #expect(presentation.summary == "The Herdr launcher could not run")
        #expect(presentation.detail == "/Users/ada/Library/Application Support/Example/bin/herdr")
        #expect(
            presentation.recoverySuggestion
                == "Check that this launcher exists, is executable, and can start Herdr. "
                + "Pair the Host again if its path changed.")
        #expect(
            presentation.message
                == "The Herdr launcher could not run: "
                + "/Users/ada/Library/Application Support/Example/bin/herdr. "
                + "Check that this launcher exists, is executable, and can start Herdr. "
                + "Pair the Host again if its path changed.")
    }

    @Test func protocolVersionMismatchNamesTheUpdate() {
        let presentation = TransportError.protocolVersionMismatch(server: 18, supported: 19)
            .presentation
        #expect(presentation.summary == "Incompatible Herdr protocol")
        #expect(presentation.detail == "Herdr speaks protocol 18; this app needs at least 19")
        #expect(presentation.recoverySuggestion == "Update Herdr on the Host.")
        #expect(
            presentation.message
                == "Incompatible Herdr protocol: Herdr speaks protocol 18; this app needs at least 19. "
                + "Update Herdr on the Host.")
    }

    @Test func homeDirectoryAndMalformedResponsePreserveDetail() {
        let home = TransportError.homeDirectoryUnresolvable(detail: "echo $HOME failed")
            .presentation
        #expect(home.summary == "The remote home directory could not be resolved")
        #expect(home.detail == "echo $HOME failed")
        #expect(home.recoverySuggestion == nil)
        #expect(
            home.message
                == "The remote home directory could not be resolved: echo $HOME failed.")

        let malformed = TransportError.malformedResponse("{not-json}").presentation
        #expect(malformed.summary == "Herdr returned an invalid response")
        #expect(malformed.detail == "{not-json}")
        #expect(malformed.recoverySuggestion == "Check its version.")
        #expect(
            malformed.message
                == "Herdr returned an invalid response: {not-json}. Check its version.")
    }

    // MARK: Composed views

    @Test func explanationNeverContainsARecoverySuggestion() {
        let errors: [TransportError] = [
            .sshUnreachable(detail: "down"),
            .timedOut,
            .cancelled,
            .channelFailed(detail: "reset"),
            .apiRejected(code: "busy", message: "later"),
            .jumpHostFailed(.sshUnreachable(detail: "down")),
            .jumpHostFailed(.authenticationFailed),
            .authenticationFailed,
            .streamLocalOpenFailed(path: "/s"),
            .protocolVersionMismatch(server: 18, supported: 19),
            .herdrBinaryNotFound,
            .herdrLauncherNotFound(path: "/opt/example/bin/herdr"),
            .socketNotFound(path: "/s"),
        ]
        for error in errors {
            let presentation = error.presentation
            #expect(presentation.explanation.hasSuffix("."))
            if let suggestion = presentation.recoverySuggestion {
                #expect(!presentation.explanation.contains(suggestion))
                #expect(presentation.message == "\(presentation.explanation) \(suggestion)")
            } else {
                #expect(presentation.message == presentation.explanation)
            }
        }
    }

    @Test func changedRetryableMessagesMatchTheApprovedWording() {
        #expect(
            TransportError.sshUnreachable(detail: "down").presentation.message
                == "SSH unavailable: down. Check that the Host is awake and reachable, then verify its address and port.")
        #expect(TransportError.timedOut.presentation.message == "Connection timed out.")
        #expect(TransportError.cancelled.presentation.message == "Connection cancelled.")
        #expect(
            TransportError.channelFailed(detail: "reset").presentation.message
                == "Connection dropped: reset.")
        #expect(
            TransportError.apiRejected(code: "pane_not_found", message: "gone").presentation.message
                == "Herdr rejected the request: gone (pane_not_found).")
    }

    /// A detail that is its own sentence keeps its one period.
    @Test func aDetailEndingInAPeriodGetsNoSecond() {
        #expect(
            TransportError.sshUnreachable(detail: "The SSH connection is no longer reusable.").presentation.explanation
                == "SSH unavailable: The SSH connection is no longer reusable.")
    }
}
