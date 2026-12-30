/// What one `TransportError` is allowed to say: a Summary, an optional Detail
/// carrying the error's own words, and an optional Recovery Suggestion.
/// See Transport Error Presentation in `CONTEXT.md`.
package struct TransportErrorPresentation: Equatable, Sendable {
    /// Short, stable, standalone. No trailing period. Safe on an ambient
    /// surface while automatic recovery is running.
    package let summary: String
    /// The error's own interpolated text — a transport detail string, or
    /// herdr's code and message. Never authored instruction.
    package let detail: String?
    /// Present only when the error itself supports a safe next step.
    package let recoverySuggestion: String?

    package init(summary: String, detail: String?, recoverySuggestion: String?) {
        self.summary = summary
        self.detail = detail
        self.recoverySuggestion = recoverySuggestion
    }

    /// `summary` [+ ": " + `detail`] + "." — what happened, no instruction.
    /// A detail that already ends its sentence, with a closing mark of its
    /// script or an ellipsis where it was cut short, gets no second one. The
    /// joining formats are catalog entries, so a locale closes the sentence
    /// with its own mark: Japanese ends it with "。".
    package var explanation: String {
        if let detail {
            return detail.endsSentence
                ? String(localized: "\(summary): \(detail)")
                : String(localized: "\(summary): \(detail).")
        }
        return summary.asSentence
    }

    /// `explanation` [+ `recoverySuggestion`, as the next sentence] — the
    /// whole presentation.
    package var message: String {
        if let recoverySuggestion {
            return [explanation, recoverySuggestion].joinedAsSentences()
        }
        return explanation
    }
}

package extension TransportError {
    /// A core stopped or replaced with SSH still up, in the words every surface
    /// shares. Nil for any other error, whose surface keeps its own copy.
    static func herdrCoreLinkMessage(for error: any Error) -> String? {
        guard let transportError = error as? TransportError else { return nil }
        switch transportError {
        case .herdrCoreNotRunning, .herdrCoreInventoryStale, .herdrCoreTerminalGone:
            return transportError.presentation.message
        default: return nil
        }
    }

    var presentation: TransportErrorPresentation {
        switch self {
        case .hostFeatureUnavailable(let feature):
            TransportErrorPresentation(
                summary: String(localized: "This feature is unavailable on the Host"), detail: feature,
                recoverySuggestion: nil)
        case .sshUnreachable(let detail):
            TransportErrorPresentation(
                summary: String(localized: "SSH unavailable"),
                detail: detail,
                recoverySuggestion:
                    String(localized: "Check that the Host is awake and reachable, then verify its address and port."))
        case .jumpHostFailed(let underlying):
            Self.jumpHostPresentation(underlying)
        case .overlayFailed(let network, let reason):
            Self.overlayPresentation(network: network, reason: reason)
        case .noRouteReached(let failures):
            Self.noRouteReachedPresentation(failures)
        case .tcpForwardingUnavailable:
            TransportErrorPresentation(
                summary: String(localized: "SSH TCP forwarding is disabled"),
                detail: nil,
                recoverySuggestion: String(localized: "Enable it on the Jump Host."))
        case .authenticationFailed:
            TransportErrorPresentation(
                summary: String(localized: "Authentication failed"),
                detail: nil,
                recoverySuggestion: String(localized: "Update this Host's credentials or authorized key."))
        case .secondFactorFailed:
            TransportErrorPresentation(
                summary: String(localized: "Verification failed"),
                detail: nil,
                recoverySuggestion: String(localized: "Check your verification code or approval and try again."))
        case .secondFactorCancelled:
            TransportErrorPresentation(
                summary: String(localized: "Sign-in cancelled"),
                detail: nil,
                recoverySuggestion: String(localized: "Try again when you're ready to complete the second step."))
        case .secondFactorTimedOut:
            TransportErrorPresentation(
                summary: String(localized: "Verification timed out"),
                detail: nil,
                recoverySuggestion: String(localized: "Try again when you're ready to complete the second step."))
        case .deviceKeyCorrupt:
            TransportErrorPresentation(
                summary: String(localized: "The Device Key is corrupted"),
                detail: nil,
                recoverySuggestion:
                    String(localized: "Replace it and install the new public key on the Host."))
        case .deviceCertificateExpired(let expiredAt, let profileName):
            TransportErrorPresentation(
                summary: profileName.map { String(localized: "\($0) certificate expired") }
                    ?? String(localized: "SSH certificate expired"),
                detail: String(localized: "Valid until \(DeviceKeyCertificate.formatTimestamp(expiredAt))."),
                recoverySuggestion:
                    String(localized: "Renew the certificate in Settings › SSH Identity, or switch this Host back to Device Key."))
        case .deviceCertificateNotYetValid(let validAfter, let profileName):
            TransportErrorPresentation(
                summary: profileName.map { String(localized: "\($0) certificate is not valid yet") }
                    ?? String(localized: "SSH certificate is not valid yet"),
                detail: String(localized: "Valid from \(DeviceKeyCertificate.formatTimestamp(validAfter))."),
                recoverySuggestion:
                    String(localized: "Wait until the certificate becomes valid, check this device's clock, or manage certificates in Settings › SSH Identity."))
        case .deviceCertificateMissing(let profileName):
            TransportErrorPresentation(
                summary: profileName.map { String(localized: "\($0) certificate needed") }
                    ?? String(localized: "No SSH certificate is stored for this Host"),
                detail: nil,
                recoverySuggestion:
                    String(localized: "Get a certificate in Settings › SSH Identity, or switch this Host back to Device Key."))
        case .deviceCertificateCorrupt(let profileName):
            TransportErrorPresentation(
                summary: profileName.map { String(localized: "\($0) certificate is invalid") }
                    ?? String(localized: "The stored SSH certificate is invalid"),
                detail: nil,
                recoverySuggestion:
                    String(localized: "Renew or replace the certificate in Settings › SSH Identity."))
        case .rsaKeyCorrupt:
            TransportErrorPresentation(
                summary: String(localized: "The RSA Key is corrupted"),
                detail: nil,
                recoverySuggestion:
                    String(localized: "Replace it and register the new public key on every Host that uses it."))
        case .rsaSignatureUnsupported:
            TransportErrorPresentation(
                summary: String(localized: "The Host does not accept RSA-SHA2-512"),
                detail: nil,
                recoverySuggestion:
                    String(localized:
                        "Enable rsa-sha2-512 signatures on the Host, or choose another authentication method."))
        case .hostKeyRejected:
            TransportErrorPresentation(
                summary: String(localized: "The host key is not trusted"),
                detail: nil,
                recoverySuggestion: String(localized: "Verify it before reconnecting."))
        case .hostKeyMismatch:
            TransportErrorPresentation(
                summary: String(localized: "The host key changed"),
                detail: nil,
                recoverySuggestion: String(localized: "Verify the machine before updating trust."))
        case .socketNotFound(let path):
            TransportErrorPresentation(
                summary: String(localized: "The Herdr socket was not found"),
                detail: path,
                recoverySuggestion: String(localized: "Check this Host's session."))
        case .herdrBinaryNotFound:
            TransportErrorPresentation(
                summary: String(localized: "Herdr is not on this Host's SSH PATH"),
                detail: nil,
                recoverySuggestion:
                    String(localized:
                        "Put Herdr's install directory on the account's non-interactive SSH PATH."))
        case .herdrLauncherNotFound(let path):
            TransportErrorPresentation(
                summary: String(localized: "The Herdr launcher could not run"),
                detail: path,
                recoverySuggestion:
                    String(localized:
                        "Check that this launcher exists, is executable, and can start Herdr. Pair the Host again if its path changed."))
        case .streamLocalOpenFailed:
            TransportErrorPresentation(
                summary: String(localized: "Herdr is not running on this Host"),
                detail: nil,
                recoverySuggestion: String(localized: "If it is running, check SSH stream-local forwarding."))
        case .protocolVersionMismatch(let server, let supported):
            TransportErrorPresentation(
                summary: String(localized: "Incompatible Herdr protocol"),
                detail: String(localized:
                    "Herdr speaks protocol \(server); this app needs at least \(supported)"),
                recoverySuggestion: String(localized: "Update Herdr on the Host."))
        case .homeDirectoryUnresolvable(let detail):
            TransportErrorPresentation(
                summary: String(localized: "The remote home directory could not be resolved"),
                detail: detail,
                recoverySuggestion: nil)
        case .invalidDirectoryPath(let path):
            TransportErrorPresentation(
                summary: String(localized: "That folder path cannot be opened"),
                detail: path,
                recoverySuggestion:
                    String(localized: "Pick a folder from the list instead of typing a path."))
        case .eventsChannelAlreadyOpen, .terminalChannelAlreadyOpen:
            TransportErrorPresentation(
                summary: String(localized: "The connection is busy"),
                detail: nil,
                recoverySuggestion:
                    String(localized: "Close the other terminal before reconnecting."))
        case .timedOut:
            TransportErrorPresentation(
                summary: String(localized: "Connection timed out"),
                detail: nil,
                recoverySuggestion: nil)
        case .coreMutationOutcomeUnknown:
            TransportErrorPresentation(
                summary: String(localized: "The Host did not confirm the action"),
                detail: String(localized: "It may still complete. Check the Terminal before trying again."),
                recoverySuggestion: nil)
        case .herdrCoreInventoryStale:
            TransportErrorPresentation(
                summary: String(localized: "The Host's Terminals are being read again"),
                detail: String(localized: "Nothing was sent"),
                recoverySuggestion: String(localized: "Try again once they are back."))
        case .herdrCoreTerminalGone:
            TransportErrorPresentation(
                summary: String(localized: "This Terminal belongs to a core that is gone"),
                detail: String(localized: "Nothing was sent"),
                recoverySuggestion: String(localized: "Open it again from the list."))
        case .herdrCoreNotInstalled:
            TransportErrorPresentation(
                summary: String(localized: "Herdr Core is not installed"),
                detail: String(localized:
                    "It is not on the SSH PATH or at ~/.local/bin/herdr-core, or where its installer puts it on native Windows"),
                recoverySuggestion: String(localized: "Install Herdr Core on the Host, then check again."))
        case .herdrCoreNotRunning(let socketPath, _) where HerdrCoreLocator.isWindowsPipe(socketPath):
            TransportErrorPresentation(
                summary: String(localized: "Herdr Core is not running"),
                detail: String(localized: "The named pipe \(socketPath) does not exist"),
                recoverySuggestion:
                    String(localized:
                        "Start the core on that machine in your desktop session, in a PowerShell window not run as administrator. Heeler keeps checking."))
        case .herdrCoreNotRunning(let socketPath, let socketFilePresent):
            socketFilePresent
                ? TransportErrorPresentation(
                    summary: String(localized: "Herdr Core is not running"),
                    detail: String(localized:
                        "A socket file is left at \(socketPath): a core stopped or crashed, or the SSH server refuses socket forwarding"),
                    recoverySuggestion:
                        String(localized:
                            "Start the core on the Host, or allow stream-local forwarding in its SSH server, then check again."))
                : TransportErrorPresentation(
                    summary: String(localized: "Herdr Core is not running"),
                    detail: String(localized: "Nothing is listening at \(socketPath)"),
                    recoverySuggestion: String(localized: "Start the core on the Host, then check again."))
        case .herdrCoreForwardingRefused(let socketPath):
            TransportErrorPresentation(
                summary: String(localized: "The SSH server refuses socket forwarding"),
                detail: String(localized: "Herdr Core is running, but SSH will not open \(socketPath)"),
                recoverySuggestion:
                    String(localized:
                        "Allow stream-local forwarding in the Host's SSH server, then check again."))
        case .herdrCoreUpdateRequired(let command):
            TransportErrorPresentation(
                summary: String(localized: "Herdr Core needs an update"),
                detail: String(localized: "This core lacks what the app needs"),
                recoverySuggestion: String(localized: "Run \(command) on the Host, then check again."))
        case .herdrCoreSocketPathTooLong(let path, let limit):
            TransportErrorPresentation(
                summary: String(localized: "The Herdr Core socket path is too long"),
                detail: String(localized: "\(path) is over this Host's limit of \(limit) bytes"),
                recoverySuggestion:
                    String(localized:
                        "Use a shorter core session name, or set a shorter socket in the core's config."))
        case .herdrCoreSessionNameRefused(let reason):
            TransportErrorPresentation(
                summary: String(localized: "This session name can't be used"),
                detail: Self.droppingTrailingPeriods(reason),
                recoverySuggestion: String(localized: "Edit the Host's session name."))
        case .tmuxNotInstalled:
            TransportErrorPresentation(
                summary: String(localized: "Tmux is not installed"),
                detail: String(localized: "Your login shell on the Host finds no Tmux"),
                recoverySuggestion:
                    String(localized: "Install Tmux \(TmuxVersion.minimum) or newer on the Host, then check again."))
        case .tmuxUpdateRequired(let version):
            TransportErrorPresentation(
                summary: String(localized: "Update required"),
                detail: String(localized:
                    "The Host has Tmux \(version), and Heeler needs \(TmuxVersion.minimum) or newer"),
                recoverySuggestion: String(localized: "Update Tmux on the Host, then check again."))
        case .tmuxStartOnMac:
            TransportErrorPresentation(
                summary: String(localized: "Start Tmux on the Mac first"),
                detail: String(localized: "A Tmux server started over SSH would run outside the Mac's login session"),
                recoverySuggestion: String(localized: "Start Tmux in a terminal on the Mac. Heeler keeps checking."))
        case .tmuxServerNotRunning(let socketName):
            TransportErrorPresentation(
                summary: String(localized: "No Tmux server running"),
                detail: socketName == TmuxSocketName.defaultName
                    ? String(localized: "No Tmux server answers on the default socket")
                    : String(localized: "No Tmux server answers on the socket \"\(socketName)\""),
                recoverySuggestion: String(localized: "Start Tmux on the Host. Heeler keeps checking."))
        case .tmuxPaneGone:
            TransportErrorPresentation(
                summary: String(localized: "This Pane is gone"),
                detail: nil,
                recoverySuggestion: nil)
        case .tmuxServerGone:
            TransportErrorPresentation(
                summary: String(localized: "This Pane belongs to a Tmux server that is gone"),
                detail: String(localized: "Nothing was sent"),
                recoverySuggestion: String(localized: "Open it again from the list."))
        case .rexTerminalOutputUnavailable:
            TransportErrorPresentation(
                summary: String(localized: "Rex stopped sending this terminal's output"),
                detail: nil,
                recoverySuggestion: String(localized: "Reattach to open it again."))
        case .rexTerminalHistoryTooLong:
            TransportErrorPresentation(
                summary: String(localized: "This terminal's history is too long to show"),
                detail: nil,
                recoverySuggestion: String(localized: "Clear its scrollback, then reattach."))
        case .rexServerGone:
            TransportErrorPresentation(
                summary: String(localized: "This Terminal belongs to a Rex server that is gone"),
                detail: String(localized: "Nothing was sent"),
                recoverySuggestion: String(localized: "Open it again from the list."))
        case .rexNotInstalled:
            TransportErrorPresentation(
                summary: String(localized: "Rex was not found on this Host"),
                detail: nil,
                recoverySuggestion: String(localized: "Install Rex and start it, then check again."))
        case .rexLookupFailed(let reason):
            TransportErrorPresentation(
                summary: String(localized: "Heeler could not look for Rex on this Host"),
                detail: Self.droppingTrailingPeriods(reason),
                recoverySuggestion: nil)
        case .rexServerNotRunning(let socketPath):
            TransportErrorPresentation(
                summary: String(localized: "Rex is not running"),
                detail: socketPath.map { String(localized: "Nothing is listening at \($0)") }
                    ?? String(localized: "No Rex server socket was found"),
                recoverySuggestion: String(localized: "Start a personal Rex server on the Host (for example, open Rex or run rex server install or rex server start as this account), then check again. Heeler does not start it."))
        case .rexForwardingRefused(let socketPath):
            TransportErrorPresentation(
                summary: String(localized: "The SSH server refuses socket forwarding"),
                detail: String(localized: "Rex is running, but SSH will not open \(socketPath)"),
                recoverySuggestion:
                    String(localized:
                        "Allow stream-local forwarding in the Host's SSH server, then check again."))
        case .rexSocketUnreachable(let socketPath):
            TransportErrorPresentation(
                summary: String(localized: "Rex is not answering"),
                detail: String(localized:
                    "SSH could not open \(socketPath): Rex stopped, or the SSH server refuses socket forwarding"),
                recoverySuggestion:
                    String(localized:
                        "Start Rex on the Host, or allow stream-local forwarding in its SSH server, then check again. Heeler does not start Rex."))
        case .rexAccountRefused(let socketPath):
            TransportErrorPresentation(
                summary: String(localized: "Rex did not let this account in"),
                detail: socketPath.map { String(localized: "This account may not use the socket at \($0)") },
                recoverySuggestion: String(localized: "Connect as the account that runs Rex, or start a personal Rex server for this account with rex server install or rex server start."))
        case .rexEndpointFailed(let reason):
            Self.rexEndpointPresentation(reason)
        case .rexUnsupportedRevision(let offered):
            Self.rexRevisionPresentation(offered: offered)
        case .rexRejected(let code, let message):
            TransportErrorPresentation(
                summary: String(localized: "Rex rejected the request"),
                detail: "\(message) (\(code))",
                recoverySuggestion: nil)
        case .rexAnswerUnreadable(let detail):
            TransportErrorPresentation(
                summary: String(localized: "Rex sent an answer Heeler cannot read"),
                detail: Self.droppingTrailingPeriods(detail),
                recoverySuggestion: String(localized: "Check the Rex version on the Host."))
        case .rexScreenUnreadable:
            TransportErrorPresentation(
                summary: String(localized: "The terminal's screen couldn't be read through Rex"),
                detail: String(localized: "Nothing was typed"),
                recoverySuggestion: nil)
        case .gitTimedOut:
            TransportErrorPresentation(
                summary: String(localized: "Reading Changes timed out"),
                detail: nil,
                recoverySuggestion: nil)
        case .hostFileTimedOut:
            TransportErrorPresentation(
                summary: String(localized: "Reading the conversation timed out"),
                detail: nil,
                recoverySuggestion: nil)
        case .hostFileUnreadable(let status):
            TransportErrorPresentation(
                summary: String(localized: "The conversation file cannot be read"),
                detail: String(localized: "SFTP status \(status)"),
                recoverySuggestion: String(localized: "Check the file's permissions on the Host."))
        case .hostStoreUnreadable(let detail):
            // A whole sentence explains itself. A reader's own line cut
            // short keeps its ellipsis rather than gaining a period.
            detail.hasSuffix("…")
                ? TransportErrorPresentation(
                    summary: String(localized: "OpenCode's database couldn't be read"), detail: detail,
                    recoverySuggestion: nil)
                : TransportErrorPresentation(
                    summary: Self.droppingTrailingPeriods(detail), detail: nil,
                    recoverySuggestion: nil)
        case .cancelled:
            TransportErrorPresentation(
                summary: String(localized: "Connection cancelled"),
                detail: nil,
                recoverySuggestion: nil)
        case .malformedResponse(let payload):
            TransportErrorPresentation(
                summary: String(localized: "Herdr returned an invalid response"),
                detail: payload,
                recoverySuggestion: String(localized: "Check its version."))
        case .apiRejected(let code, let message):
            TransportErrorPresentation(
                summary: String(localized: "Herdr rejected the request"),
                detail: "\(message) (\(code))",
                recoverySuggestion: nil)
        case .channelFailed(let detail):
            TransportErrorPresentation(
                summary: String(localized: "Connection dropped"),
                detail: Self.displayedChannelDetail(detail),
                recoverySuggestion: nil)
        case .attachExited(let status, let output):
            TransportErrorPresentation(
                summary: String(localized: "Herdr exited with status \(status)"),
                detail: output.map(Self.droppingTrailingPeriods).flatMap {
                    $0.isEmpty ? nil : $0
                },
                recoverySuggestion: nil)
        }
    }

    /// `presentation` for a Host. An endpoint Host's socket comes from its
    /// Pairing Code (ADR 0023): no session setting can bring a missing one
    /// back; recovery targets the configured instance.
    func presentation(usesHerdrEndpoint: Bool, usesCertificate: Bool = false) -> TransportErrorPresentation {
        let shared: TransportErrorPresentation = presentation
        if usesCertificate, let rejected = Self.certificateRejectionPresentation(self) { return rejected }
        guard usesHerdrEndpoint, case .socketNotFound = self else { return shared }
        return TransportErrorPresentation(
            summary: shared.summary, detail: shared.detail,
            recoverySuggestion:
                String(localized: "Start the Herdr instance configured for this Host and verify its socket path."))
    }

    private static func certificateRejectionPresentation(
        _ error: TransportError
    ) -> TransportErrorPresentation? {
        switch error {
        case .authenticationFailed:
            TransportErrorPresentation(
                summary: String(localized: "Authentication failed"),
                detail: nil,
                recoverySuggestion:
                    String(localized:
                        "Check that this Host's sshd trusts your CA with TrustedUserCAKeys and that the certificate's principals include its username."))
        case .jumpHostFailed(.authenticationFailed):
            TransportErrorPresentation(
                summary: String(localized: "The Jump Host rejected authentication"),
                detail: nil,
                recoverySuggestion:
                    String(localized:
                        "Check that the Jump Host trusts your CA with TrustedUserCAKeys and that the certificate's principals include its username."))
        default:
            nil
        }
    }

    /// A `channelFailed` detail as the user reads it.
    /// ``HerdrCoreLink/closedDetail`` stays a plain token because
    /// `HerdrCoreSSHTransport` matches on it, so it is localized here, where
    /// it is shown, rather than where it is thrown.
    static func displayedChannelDetail(_ detail: String) -> String {
        detail == TransportConstants.herdrCoreLinkClosedDetail
            ? String(localized: "The Herdr Core link closed.") : detail
    }

    /// Names the revisions this build works with, and which side to update
    /// when the server named its own.
    private static func rexRevisionPresentation(offered: Int?) -> TransportErrorPresentation {
        let oldest = TransportConstants.rexMinimumAPIRevision
        let newest = TransportConstants.rexAPIRevision
        guard let offered else {
            return TransportErrorPresentation(
                summary: String(localized: "This version of Rex is not supported"),
                detail: String(localized:
                    "Rex offered no API revision from \(oldest) to \(newest), the ones this build of Heeler works with"),
                recoverySuggestion: nil)
        }
        return TransportErrorPresentation(
            summary: String(localized: "This version of Rex is not supported"),
            detail: String(localized:
                "Rex offers API revision \(offered), and this build of Heeler works with revisions \(oldest) to \(newest)"),
            recoverySuggestion: offered < oldest
                ? String(localized: "Update Rex on the Host.")
                : String(localized: "Update Heeler once a version for this Rex is available."))
    }

    /// herdr's own sentence, or a localized detail, may already end in a
    /// full stop of its script; `explanation` supplies the closing one. A
    /// question or exclamation mark stays, since it says something.
    private static func droppingTrailingPeriods(_ text: String) -> String {
        var text = Substring(text)
        while let last = text.unicodeScalars.last, isFullStop(last) { text = text.dropLast() }
        return String(text)
    }

    private static func isFullStop(_ scalar: Unicode.Scalar) -> Bool {
        guard scalar.properties.isSentenceTerminal, let name = scalar.properties.name else { return false }
        return !name.contains("QUESTION") && !name.contains("EXCLAMATION") && name != "INTERROBANG"
    }

    /// A changed host key is a security refusal, not an ordinary outage.
    /// Nested first-hop failures keep that classification: a Jump Host key
    /// change is still a host-key refusal.
    var isHostKeySecurityFailure: Bool {
        switch self {
        case .hostKeyMismatch: true
        case .jumpHostFailed(let underlying): underlying.isHostKeySecurityFailure
        // A LAN address answered by another machine away from home is
        // expected while another route is down, so its changed key counts
        // only when every route failed on its key. Any other route's changed
        // key counts on its own.
        case .noRouteReached(let failures):
            (!failures.isEmpty && failures.allSatisfy(\.error.isHostKeySecurityFailure))
                || failures.contains(where: \.isHostKeySecurityFailure)
        default: false
        }
    }

    /// Every route's own failure, in order. A changed key that counts as a
    /// security failure leads, as it would for a Host with one route, so it
    /// does not read as an ordinary outage.
    private static func noRouteReachedPresentation(
        _ failures: [RouteFailure]
    ) -> TransportErrorPresentation {
        if !failures.isEmpty, failures.allSatisfy({ $0.error.isDeviceCertificateFailure }),
           let first = failures.first
        {
            return first.error.presentation
        }
        let detail = failures.map { "\($0.route): \($0.error.presentation.summary)" }
            .joined(separator: "; ")
        if let changed = failures.first(where: \.isHostKeySecurityFailure) {
            let presentation = changed.error.presentation
            return TransportErrorPresentation(
                summary: presentation.summary,
                detail: detail,
                recoverySuggestion: presentation.recoverySuggestion)
        }
        if let secondFactor = failures.first(where: \.isSecondFactorFailure) {
            let presentation = secondFactor.error.presentation
            return TransportErrorPresentation(
                summary: presentation.summary,
                detail: detail,
                recoverySuggestion: presentation.recoverySuggestion)
        }
        return TransportErrorPresentation(
            summary: String(localized: "No route reached the Host"),
            detail: detail,
            recoverySuggestion:
                String(localized: "Check that the Host is awake, then review its routes."))
    }

    private static func rexEndpointPresentation(_ reason: RexEndpointFailure) -> TransportErrorPresentation {
        switch reason {
        case .unreachable(let detail):
            TransportErrorPresentation(
                summary: String(localized: "Could not reach Rex"),
                detail: detail,
                recoverySuggestion: String(localized:
                    "Check that Tailscale is on for this device, and that Rex is running on the Host with a Tailscale listener."))
        case .certificateRefused:
            TransportErrorPresentation(
                summary: String(localized: "The certificate at this address is not valid for it"),
                detail: nil,
                recoverySuggestion: String(localized:
                    "Use the Host's full Tailscale name, and check that HTTPS certificates are on for the tailnet."))
        case .notOverTailscale:
            TransportErrorPresentation(
                summary: String(localized: "This connection would not be encrypted"),
                detail: String(localized: "Rex answers over HTTP here, and this device does not reach it through Tailscale"),
                recoverySuggestion: String(localized:
                    "Turn on Tailscale on this device, or choose a Tailscale network for this Host."))
        case .accountRefused:
            TransportErrorPresentation(
                summary: String(localized: "Rex did not let this Tailscale account in"),
                detail: nil,
                recoverySuggestion: String(localized:
                    "Rex accepts the account that owns the Host's Tailscale node. Use that account on this device, or let others in on the Host."))
        case .notRex:
            TransportErrorPresentation(
                summary: String(localized: "Rex did not answer at this address"),
                detail: String(localized: "Another server is listening there"),
                recoverySuggestion: String(localized: "Check the address and port."))
        case .sshServerMissing:
            TransportErrorPresentation(
                summary: String(localized: "OpenSSH is not installed on the Host"),
                detail: String(localized: "Heeler reads files through a private sshd that Rex starts for it"),
                recoverySuggestion: String(localized:
                    "Install the openssh-server package on the Host. Its service can stay off."))
        case .sshServerFailed:
            TransportErrorPresentation(
                summary: String(localized: "Heeler could not start its sshd on the Host"),
                detail: nil,
                recoverySuggestion: String(localized: "Try again. If it keeps failing, add the Host with SSH instead."))
        case .noSession:
            TransportErrorPresentation(
                summary: String(localized: "Rex has no open session on the Host"),
                detail: nil,
                recoverySuggestion: String(localized: "Open a terminal on the Host first, then try again."))
        case .windowsNeedsSSH:
            TransportErrorPresentation(
                summary: String(localized: "This needs an SSH login on a Windows Host"),
                detail: nil,
                recoverySuggestion: String(localized: "Add the Host with SSH to use Chat, files and the rest."))
        }
    }

    /// Overlay failures name the network, not the Host: the Host was never
    /// contacted, and the fix lives in Settings › Overlay Networks. An address
    /// the network never reaches is the exception: its fix is the Host's route.
    private static func overlayPresentation(
        network: String, reason: OverlayFailure
    ) -> TransportErrorPresentation {
        switch reason {
        case .notConfigured:
            TransportErrorPresentation(
                summary: String(localized: "This Host's overlay network no longer exists"),
                detail: nil,
                recoverySuggestion: String(localized: "Choose another network in Edit Host."))
        case .catalogUnreadable:
            TransportErrorPresentation(
                summary: String(localized: "The saved overlay networks could not be read"),
                detail: nil,
                recoverySuggestion: String(localized: "Update Heeler, then reconnect."))
        case .notReady(let detail):
            TransportErrorPresentation(
                summary: String(localized: "Overlay network “\(network)” is not ready yet"),
                detail: detail,
                recoverySuggestion:
                    String(localized:
                        "If it is waiting for approval, authorize this device in the network's admin console."))
        case .misconfigured(let detail):
            TransportErrorPresentation(
                summary: String(localized: "Overlay network “\(network)” is misconfigured"),
                detail: detail,
                recoverySuggestion: String(localized: "Fix it in Settings › Overlay Networks."))
        case .invalidDestination(let detail):
            TransportErrorPresentation(
                summary: String(localized: "Overlay network “\(network)” cannot reach this address"),
                detail: detail,
                recoverySuggestion: String(localized: "Change the address in the Host's route."))
        case .loginRequired:
            TransportErrorPresentation(
                summary: String(localized: "Overlay network “\(network)” needs sign-in"),
                detail: nil,
                recoverySuggestion: String(localized: "Sign in from Settings › Overlay Networks."))
        case .signedOut:
            TransportErrorPresentation(
                summary: String(localized: "This device is signed out of overlay network “\(network)”"),
                detail: nil,
                recoverySuggestion: String(localized: "Connect it again in Settings › Overlay Networks."))
        case .startFailed(let detail):
            TransportErrorPresentation(
                summary: String(localized: "Overlay network “\(network)” could not start"),
                detail: detail,
                recoverySuggestion:
                    String(localized: "Check its settings in Settings › Overlay Networks."))
        case .unreachable(let detail):
            TransportErrorPresentation(
                summary: String(localized: "Unreachable over overlay network “\(network)”"),
                detail: detail,
                recoverySuggestion:
                    String(localized:
                        "Check that the machine has joined the network, then verify its overlay address and port."))
        case .timedOut:
            TransportErrorPresentation(
                summary: String(localized: "Overlay network “\(network)” did not answer in time"),
                detail: nil,
                recoverySuggestion: nil)
        }
    }

    private static func jumpHostPresentation(
        _ underlying: TransportError
    ) -> TransportErrorPresentation {
        switch underlying {
        case .hostFeatureUnavailable:
            underlying.presentation
        case .jumpHostFailed:
            underlying.presentation
        case .sshUnreachable(let detail):
            TransportErrorPresentation(
                summary: String(localized: "Jump Host unavailable"),
                detail: detail,
                recoverySuggestion:
                    String(localized:
                        "Check that the Jump Host is awake and reachable, then verify its address and port."))
        case .authenticationFailed:
            TransportErrorPresentation(
                summary: String(localized: "The Jump Host rejected authentication"),
                detail: nil,
                recoverySuggestion:
                    String(localized: "Update the Jump Host's credentials or authorized key."))
        case .secondFactorFailed:
            TransportErrorPresentation(
                summary: String(localized: "Jump Host verification failed"),
                detail: nil,
                recoverySuggestion:
                    String(localized: "Check your verification code or approval for the Jump Host and try again."))
        case .secondFactorCancelled:
            TransportErrorPresentation(
                summary: String(localized: "Jump Host sign-in cancelled"),
                detail: nil,
                recoverySuggestion:
                    String(localized: "Try again when you're ready to complete the second step."))
        case .secondFactorTimedOut:
            TransportErrorPresentation(
                summary: String(localized: "Jump Host verification timed out"),
                detail: nil,
                recoverySuggestion:
                    String(localized: "Try again when you're ready to complete the second step."))
        case .hostKeyRejected:
            TransportErrorPresentation(
                summary: String(localized: "The Jump Host's key is not trusted"),
                detail: nil,
                recoverySuggestion: String(localized: "Verify it before reconnecting."))
        case .hostKeyMismatch:
            TransportErrorPresentation(
                summary: String(localized: "The Jump Host's key changed"),
                detail: nil,
                recoverySuggestion: String(localized: "Verify the machine before updating trust."))
        case .tcpForwardingUnavailable:
            TransportErrorPresentation(
                summary: String(localized: "SSH TCP forwarding is disabled on the Jump Host"),
                detail: nil,
                recoverySuggestion: String(localized: "Enable it on the Jump Host."))
        case .timedOut:
            TransportErrorPresentation(
                summary: String(localized: "The Jump Host did not answer in time"),
                detail: nil,
                recoverySuggestion: nil)
        case .cancelled:
            TransportErrorPresentation(
                summary: String(localized: "Jump Host connection cancelled"),
                detail: nil,
                recoverySuggestion: nil)
        case .channelFailed(let detail):
            TransportErrorPresentation(
                summary: String(localized: "The Jump Host connection dropped"),
                detail: Self.displayedChannelDetail(detail),
                recoverySuggestion: nil)
        case .deviceKeyCorrupt, .deviceCertificateExpired, .deviceCertificateNotYetValid, .deviceCertificateMissing, .deviceCertificateCorrupt, .rsaKeyCorrupt:
            underlying.presentation
        case .rsaSignatureUnsupported:
            TransportErrorPresentation(
                summary: String(localized: "The Jump Host does not accept RSA-SHA2-512"),
                detail: nil,
                recoverySuggestion:
                    String(localized:
                        "Enable rsa-sha2-512 signatures on the Jump Host, or choose another authentication method."))
        default:
            TransportErrorPresentation(
                summary: String(localized: "Jump Host: \(underlying.presentation.summary)"),
                detail: underlying.presentation.detail,
                recoverySuggestion: nil)
        }
    }
}
