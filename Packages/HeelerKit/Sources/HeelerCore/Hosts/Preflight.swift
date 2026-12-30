import Foundation

/// The onboarding checklist (#14): the M0 `TransportError` taxonomy rendered
/// as actionable checks, no new probing machinery (spec #20). One connect +
/// ping exercises the whole chain, so a run fails at exactly one check —
/// everything before it demonstrably worked, everything after it is unknown.
package enum PreflightCheck: CaseIterable, Sendable {
    /// The checks a Host of this kind runs, in order. A tmux Host speaks no
    /// protocol of Heeler's: its version is part of being installed. A Rex
    /// Host needs no shell setup: its checks reach the server's socket and say
    /// hello, which changes nothing on the server (ADR 0049).
    package static func cases(for serverKind: ServerKind) -> [PreflightCheck] {
        switch serverKind {
        case .tmux: allCases.filter { $0 != .protocolCompatible }
        case .rex: allCases.filter { $0 != .remoteEnvironment }
        case .herdrTUI, .herdrCore, .unconfirmed: allCases
        }
    }

    /// SSH reachable, credentials accepted, host key trusted.
    case connection
    /// The login shell exposes a usable absolute home directory.
    case remoteEnvironment
    /// The herdr socket path exists on the Host.
    case herdrInstalled
    /// The socket accepts connections (a wake attempt already ran).
    case serverRunning
    /// The server speaks a protocol version this build supports.
    case protocolCompatible

    package func title(for serverKind: ServerKind) -> String {
        switch (self, serverKind) {
        case (.connection, _): String(localized: "SSH connection")
        case (.remoteEnvironment, _): String(localized: "remote environment")
        case (.herdrInstalled, .herdrTUI), (.herdrInstalled, .unconfirmed):
            String(localized: "Herdr installed")
        case (.herdrInstalled, .herdrCore): String(localized: "Herdr Core installed")
        case (.serverRunning, .herdrTUI), (.serverRunning, .unconfirmed):
            String(localized: "Herdr server running")
        case (.serverRunning, .herdrCore): String(localized: "Herdr Core running")
        case (.herdrInstalled, .tmux): String(localized: "Tmux installed")
        case (.serverRunning, .tmux): String(localized: "Tmux server running")
        case (.herdrInstalled, .rex): String(localized: "Rex installed")
        case (.serverRunning, .rex): String(localized: "Rex server running")
        case (.protocolCompatible, _): String(localized: "protocol compatible")
        }
    }
}

package enum PreflightCheckStatus: Equatable, Sendable {
    case passed
    /// This check's failure caused the run to stop; `hint` is the fix-it.
    case failed(hint: String)
    /// Unknown: an earlier check failed before this one could run.
    case blocked
}

/// Outcome of one preflight run, queryable per check.
package struct PreflightReport: Equatable, Sendable {
    /// nil means every check passed.
    private let failure: Failure?

    private struct Failure: Equatable, Sendable {
        let check: PreflightCheck
        let hint: String
        var isCertificateFailure: Bool = false
        var isActionableCertificateFailure: Bool = false
    }

    package static let allPassed = PreflightReport(failure: nil)

    /// A failure outside the transport taxonomy (e.g. no stored password).
    package static func failure(check: PreflightCheck, hint: String) -> PreflightReport {
        PreflightReport(failure: Failure(check: check, hint: hint))
    }

    /// Maps a transport failure onto the check it disproves, with a fix-it
    /// hint. `authMethod` steers the credential hint: a rejected device key
    /// and a wrong password have different fixes. `usesHerdrEndpoint` points
    /// the socket and protocol hints at the configured herdr instance
    /// (ADR 0023), whose socket no session name can fix.
    package static func failure(
        _ error: TransportError, authMethod: Host.AuthMethod, usesHerdrEndpoint: Bool = false,
        usesCertificate: Bool = false
    ) -> PreflightReport {
        let check: PreflightCheck
        let hint: String
        switch error {
        case .hostFeatureUnavailable(let feature):
            check = .remoteEnvironment
            hint = feature.asSentence
        case .sshUnreachable(let detail):
            check = .connection
            hint = String(localized: "Could not reach the Host over SSH. Check the address and port. (\(detail))")
        case .authenticationFailed:
            check = .connection
            switch authMethod {
            case .deviceKey where usesCertificate:
                hint =
                    String(localized: "The Host rejected the SSH certificate. Check that its sshd trusts your CA with TrustedUserCAKeys and that the certificate's principals include this Host's username, then try again.")
            case .deviceKey:
                hint =
                    String(localized: "The Host rejected the device key. Copy this Host's key line into ~/.ssh/authorized_keys on the Host, or for an administrator account on Windows into C:\\ProgramData\\ssh\\administrators_authorized_keys, which only Administrators and SYSTEM may access, then try again.")
            case .rsaKey:
                hint =
                    String(localized: "The Host rejected the RSA Key. Copy its public key from Edit Host and register it wherever that Host accepts SSH identities.")
            case .password:
                hint = String(localized: "The Host rejected the login. Check the username and password.")
            }
        case .secondFactorFailed:
            check = .connection
            hint = String(localized: "The Host rejected the second verification step. Try again with a fresh code or approval.")
        case .secondFactorCancelled:
            check = .connection
            hint = String(localized: "The second verification step was cancelled. Try again when you're ready to sign in.")
        case .secondFactorTimedOut:
            check = .connection
            hint = String(localized: "The second verification step timed out. Try again when you're ready to sign in.")
        case .deviceKeyCorrupt:
            check = .connection
            hint =
                String(localized: "The Device Key is corrupted. Edit this Host and choose Replace Device Key, then add the new public key to ~/.ssh/authorized_keys on every Device Key Host, or C:\\ProgramData\\ssh\\administrators_authorized_keys for an administrator account on Windows.")
        case .deviceCertificateExpired(let expiredAt, let profileName):
            check = .connection
            let formatted = DeviceKeyCertificate.formatTimestamp(expiredAt)
            hint = profileName.map {
                String(localized: "\($0) certificate expired on \(formatted). Renew it in Settings › SSH Identity, or switch this Host back to Device Key.")
            } ?? String(localized: "SSH certificate expired on \(formatted). Renew it in Settings › SSH Identity, or switch this Host back to Device Key.")
        case .deviceCertificateNotYetValid(let validAfter, let profileName):
            check = .connection
            let formatted = DeviceKeyCertificate.formatTimestamp(validAfter)
            hint = profileName.map {
                String(localized: "\($0) certificate is not valid until \(formatted). Wait until then, check this device's clock, or manage certificates in Settings › SSH Identity.")
            } ?? String(localized: "SSH certificate is not valid until \(formatted). Wait until then, check this device's clock, or manage certificates in Settings › SSH Identity.")
        case .deviceCertificateMissing(let profileName):
            check = .connection
            hint = profileName.map {
                String(localized: "No \($0) certificate is stored yet. Get a certificate in Settings › SSH Identity, or switch this Host back to Device Key.")
            } ?? String(localized: "No SSH certificate is stored yet. Get a certificate in Settings › SSH Identity, or switch this Host back to Device Key.")
        case .deviceCertificateCorrupt(let profileName):
            check = .connection
            hint = profileName.map {
                String(localized: "The stored \($0) certificate does not match this Device Key or is corrupted. Renew or replace it in Settings › SSH Identity.")
            } ?? String(localized: "The stored SSH certificate does not match this Device Key or is corrupted. Renew or replace it in Settings › SSH Identity.")
        case .rsaKeyCorrupt:
            check = .connection
            hint =
                String(localized: "The RSA Key is corrupted. Edit this Host and choose Replace RSA Key, then register the new public key on every Host that uses it.")
        case .rsaSignatureUnsupported:
            check = .connection
            hint =
                String(localized: "The Host does not offer RSA-SHA2-512 signatures, which RSA Key requires. Registering the key again will not help; enable rsa-sha2-512 on the Host or choose another authentication method.")
        case .hostKeyRejected:
            check = .connection
            hint = String(localized: "The host key was not confirmed. Try again and confirm the fingerprint.")
        case .hostKeyMismatch(let known, let presented):
            check = .connection
            hint =
                String(localized: "Host key changed: trusted \(known.displayString), the Host presented \(presented.displayString). This can be a reinstalled server or an attack — verify with the Host's owner before trusting it.")
        case .socketNotFound(let path):
            check = .herdrInstalled
            if usesHerdrEndpoint {
                hint =
                    String(localized: "No Herdr socket at \(path). Start the Herdr instance configured for this Host and verify its socket path, then run the checks again.")
            } else {
                hint =
                    String(localized: "No Herdr socket at \(path). Install and start Herdr on the Host, or fix the session name.")
            }
        case .homeDirectoryUnresolvable(let detail):
            check = .remoteEnvironment
            hint =
                String(localized: "Could not resolve the remote home directory, so the Herdr socket path is unknown. (\(detail))")
        case .invalidDirectoryPath(let path):
            check = .remoteEnvironment
            hint = String(localized: "That folder path cannot be opened: \(path).")
        case .streamLocalOpenFailed(let path):
            check = .serverRunning
            if usesHerdrEndpoint {
                hint =
                    String(localized: "Could not open the Herdr socket at \(path). Start the Herdr instance configured for this Host, or enable SSH stream-local forwarding and run the checks again.")
            } else {
                hint =
                    String(localized: "Could not open the Herdr socket at \(path). Start Herdr on the Host, or enable SSH stream-local forwarding and run the checks again.")
            }
        case .tcpForwardingUnavailable:
            check = .connection
            hint =
                String(localized: "The Jump Host refused TCP forwarding. Enable AllowTcpForwarding in its SSH server configuration and try again.")
        case .protocolVersionMismatch(let server, let supported):
            check = .protocolCompatible
            // Only reachable below the floor now: a newer Host connects and
            // carries an advisory notice instead of failing here.
            let update =
                usesHerdrEndpoint
                ? String(localized: "Update the Herdr instance configured for this Host.") : String(localized: "Update Herdr on the Host.")
            hint =
                String(localized: "The Host speaks Herdr protocol \(server); this app needs at least \(supported). \(update)")
        case .malformedResponse(let detail):
            check = .protocolCompatible
            hint = String(localized: "The server's reply did not parse as Herdr protocol. (\(detail))")
        case .timedOut:
            check = .connection
            hint = String(localized: "The Host did not answer in time. Check the connection and try again.")
        case .coreMutationOutcomeUnknown:
            check = .connection
            hint = String(localized: "The Host did not confirm the action. Check its state before trying again.")
        case .herdrCoreInventoryStale, .herdrCoreTerminalGone, .tmuxPaneGone, .tmuxServerGone, .rexServerGone,
            .rexTerminalOutputUnavailable, .rexTerminalHistoryTooLong, .rexScreenUnreadable:
            // Preflight has no inventory; keep the closed taxonomy total.
            check = .connection
            hint = error.presentation.message
        case .herdrCoreNotInstalled:
            check = .herdrInstalled
            hint = error.presentation.message
        case .herdrCoreSessionNameRefused:
            check = .remoteEnvironment
            hint = error.presentation.message
        case .herdrCoreNotRunning, .herdrCoreSocketPathTooLong, .herdrCoreForwardingRefused:
            check = .serverRunning
            hint = error.presentation.message
        case .herdrCoreUpdateRequired:
            check = .protocolCompatible
            hint = error.presentation.message
        case .tmuxNotInstalled, .tmuxUpdateRequired:
            // The version is read before any server is asked, so a tmux Heeler
            // cannot use fails where a missing one does.
            check = .herdrInstalled
            hint = error.presentation.message
        case .tmuxServerNotRunning, .tmuxStartOnMac:
            check = .serverRunning
            hint = error.presentation.message
        case .rexNotInstalled, .rexLookupFailed:
            check = .herdrInstalled
            hint = error.presentation.message
        case .rexServerNotRunning, .rexForwardingRefused, .rexSocketUnreachable, .rexAccountRefused, .rexRejected:
            check = .serverRunning
            hint = error.presentation.message
        case .rexEndpointFailed:
            check = .connection
            hint = error.presentation.message
        case .rexUnsupportedRevision, .rexAnswerUnreadable:
            check = .protocolCompatible
            hint = error.presentation.message
        case .gitTimedOut:
            // Preflight never reads Changes; keep the closed taxonomy total.
            check = .connection
            hint = String(localized: "Reading Changes timed out.")
        case .hostFileTimedOut, .hostFileUnreadable, .hostStoreUnreadable:
            // Preflight never reads transcripts; keep the closed taxonomy total.
            check = .connection
            hint = String(localized: "Reading a Host file failed.")
        case .cancelled:
            check = .connection
            hint = String(localized: "The check was cancelled before it finished.")
        case .apiRejected(let code, let message):
            check = .serverRunning
            hint = String(localized: "Herdr answered but rejected the check: \(message) (\(code))")
        case .channelFailed(let detail):
            check = .connection
            hint = String(
                localized: "The connection failed unexpectedly. (\(TransportError.displayedChannelDetail(detail)))")
        case .attachExited:
            // Not reachable from a connect+ping preflight; keep the closed
            // taxonomy total anyway.
            check = .connection
            hint = error.presentation.explanation
        case .eventsChannelAlreadyOpen, .terminalChannelAlreadyOpen:
            // Not reachable from a connect+ping preflight; keep the closed
            // taxonomy total anyway.
            check = .connection
            hint = String(localized: "The connection is busy. Try again.")
        case .herdrBinaryNotFound:
            // Windows preflight verifies the official CLI bridge capability.
            check = .herdrInstalled
            hint = String(localized: "The Herdr CLI was not found on the Host's non-interactive SSH PATH.")
        case .herdrLauncherNotFound(let path):
            check = .herdrInstalled
            hint =
                String(localized: "The Herdr launcher at \(path) could not run. Check that this launcher exists, is executable, and can start Herdr. Pair the Host again if its path changed.")
        case .jumpHostFailed(let underlying):
            // The first hop broke, so the Host itself was never contacted and
            // nothing about it has been disproved. Name the Jump Host as the
            // thing to fix, or the user goes and debugs the wrong machine.
            check = .connection
            hint = Self.jumpHostHint(underlying, authMethod: authMethod, usesCertificate: usesCertificate)
        case .overlayFailed(let network, let reason):
            // Like a Jump Host failure, nothing past this device was
            // contacted; the fix is the overlay, not the Host.
            check = .connection
            hint = Self.overlayHint(network: network, reason: reason)
        case .noRouteReached(let failures):
            // No route got as far as the Host, so the connection check is
            // what failed; each route keeps the hint for its own failure.
            // If every route stopped on a local certificate error, surface that
            // single hint cleanly instead of repeating it per route.
            check = .connection
            if error.isDeviceCertificateFailure, let first = failures.first {
                hint = Self.failure(first.error, authMethod: authMethod, usesCertificate: usesCertificate)
                    .failure?.hint ?? ""
            } else {
                hint = failures.map { failure in
                    let routeHint =
                        Self.failure(failure.error, authMethod: authMethod, usesCertificate: usesCertificate)
                        .failure?.hint ?? ""
                    return "\(failure.route): \(routeHint)"
                }.joined(separator: "\n")
            }
        }
        return PreflightReport(
            failure: Failure(
                check: check,
                hint: hint,
                isCertificateFailure: error.isDeviceCertificateFailure,
                isActionableCertificateFailure: error.isActionableCertificateFailure))
    }

    /// Guidance for a first-hop failure. Deliberately not a recursive call
    /// into the Host-facing hints: every one of those tells the user to go fix
    /// something on the Host, which is exactly the wrong machine here.
    private static func jumpHostHint(
        _ error: TransportError, authMethod: Host.AuthMethod, usesCertificate: Bool
    ) -> String {
        switch error {
        case .sshUnreachable(let detail):
            String(localized: "Could not reach the Jump Host. Check its address and port. (\(detail))")
        case .authenticationFailed:
            switch authMethod {
            case .deviceKey where usesCertificate:
                String(localized: "The Jump Host rejected the SSH certificate. Check that it trusts your CA with TrustedUserCAKeys and that the certificate's principals include its username, then try again.")
            case .deviceKey:
                String(localized: "The Jump Host rejected the Device Key. Add this Host's key line to ~/.ssh/authorized_keys there, then try again.")
            case .rsaKey:
                String(localized: "The Jump Host rejected the RSA Key. Register its public key on the Jump Host, then try again.")
            case .password:
                String(localized: "The Jump Host rejected the login. It must accept the same password configured for this Host; separate passwords are not supported.")
            }
        case .secondFactorFailed:
            String(localized: "The Jump Host rejected the second verification step. Try again with a fresh code or approval.")
        case .secondFactorCancelled:
            String(localized: "The Jump Host's second verification step was cancelled. Try again when you're ready to sign in.")
        case .secondFactorTimedOut:
            String(localized: "The Jump Host's second verification step timed out. Try again when you're ready to sign in.")
        case .hostKeyRejected:
            String(localized: "The Jump Host's key was not confirmed. Try again and confirm the fingerprint.")
        case .hostKeyMismatch(let known, let presented):
            String(localized: "Jump Host key changed: trusted \(known.displayString), it presented \(presented.displayString). This can be a reinstalled server or an attack — verify with its owner before trusting it.")
        case .deviceKeyCorrupt:
            String(localized: "The Device Key is corrupted, so the Jump Host could not be reached. Edit this Host and choose Replace Device Key.")
        case .deviceCertificateExpired(let expiredAt, let profileName):
            if let profileName {
                String(localized: "\(profileName) certificate expired on \(DeviceKeyCertificate.formatTimestamp(expiredAt)), so the Jump Host could not be reached. Renew it in Settings › SSH Identity, or switch this Host back to Device Key.")
            } else {
                String(localized: "SSH certificate expired on \(DeviceKeyCertificate.formatTimestamp(expiredAt)), so the Jump Host could not be reached. Renew it in Settings › SSH Identity, or switch this Host back to Device Key.")
            }
        case .deviceCertificateNotYetValid(let validAfter, let profileName):
            if let profileName {
                String(localized: "\(profileName) certificate is not valid until \(DeviceKeyCertificate.formatTimestamp(validAfter)), so the Jump Host could not be reached. Wait until then or manage certificates in Settings › SSH Identity.")
            } else {
                String(localized: "SSH certificate is not valid until \(DeviceKeyCertificate.formatTimestamp(validAfter)), so the Jump Host could not be reached. Wait until then or manage certificates in Settings › SSH Identity.")
            }
        case .deviceCertificateMissing(let profileName):
            if let profileName {
                String(localized: "No \(profileName) certificate is stored yet, so the Jump Host could not be reached. Get a certificate in Settings › SSH Identity.")
            } else {
                String(localized: "No SSH certificate is stored yet, so the Jump Host could not be reached. Get a certificate in Settings › SSH Identity.")
            }
        case .deviceCertificateCorrupt(let profileName):
            if let profileName {
                String(localized: "The stored \(profileName) certificate is invalid, so the Jump Host could not be reached. Renew or replace it in Settings › SSH Identity.")
            } else {
                String(localized: "The stored SSH certificate is invalid, so the Jump Host could not be reached. Renew or replace it in Settings › SSH Identity.")
            }
        case .rsaKeyCorrupt:
            String(localized: "The RSA Key is corrupted, so the Jump Host could not be reached. Edit this Host and choose Replace RSA Key.")
        case .rsaSignatureUnsupported:
            String(localized: "The Jump Host does not offer RSA-SHA2-512 signatures, which RSA Key requires on both hops. Enable rsa-sha2-512 there or choose another authentication method.")
        case .timedOut:
            String(localized: "The Jump Host did not answer in time. Check the connection and try again.")
        case .cancelled:
            String(localized: "The check was cancelled before it finished.")
        default:
            String(localized: "Could not connect through the Jump Host. (\(String(describing: error)))")
        }
    }

    private static func overlayHint(network: String, reason: OverlayFailure) -> String {
        switch reason {
        case .notConfigured:
            String(localized: "This Host uses an overlay network that no longer exists. Edit the Host and choose another network, or Direct.")
        case .catalogUnreadable:
            String(localized: "The saved overlay networks could not be read, so this Host's network is unknown. Update Heeler, then run the checks again.")
        case .notReady(let detail):
            String(localized: "Overlay network “\(network)” is not online yet. If it is waiting for approval, authorize this device in the network's admin console, then run the checks again. (\(detail))")
        case .misconfigured(let detail):
            String(localized: "Overlay network “\(network)” is misconfigured. Fix it in Settings › Overlay Networks. (\(detail))")
        case .invalidDestination(let detail):
            String(localized: "Overlay network “\(network)” cannot reach this address. Change the address in the Host's route, then run the checks again. (\(detail))")
        case .loginRequired:
            String(localized: "Overlay network “\(network)” needs sign-in. Tap Sign In, and the checks run again by themselves.")
        case .signedOut:
            String(localized: "This device is signed out of overlay network “\(network)”. Connect it again in Settings › Overlay Networks, then run the checks again.")
        case .startFailed(let detail):
            String(localized: "Overlay network “\(network)” could not start. Check its auth key or secret in Settings › Overlay Networks. (\(detail))")
        case .unreachable(let detail):
            String(localized: "Could not reach the address over overlay network “\(network)”. Check that the machine has joined the network and that the address is its overlay address or name. (\(detail))")
        case .timedOut:
            String(localized: "Overlay network “\(network)” did not connect in time. Check this device's internet connection and try again.")
        }
    }

    package subscript(check: PreflightCheck) -> PreflightCheckStatus {
        guard let failure else { return .passed }
        let checks = PreflightCheck.allCases
        guard
            let failedIndex = checks.firstIndex(of: failure.check),
            let index = checks.firstIndex(of: check)
        else { return .blocked }
        if index < failedIndex { return .passed }
        if index == failedIndex { return .failed(hint: failure.hint) }
        return .blocked
    }

    package var isFullyPassed: Bool {
        failure == nil
    }

    /// The failed check's fix-it, for a status that went unread because of it.
    package var failureHint: String? {
        failure?.hint
    }

    /// True when preflight stopped locally on an SSH certificate problem before dialing.
    package var isCertificateFailure: Bool {
        failure?.isCertificateFailure == true
    }

    /// True when renewing or pasting a certificate can resolve this preflight failure.
    package var isActionableCertificateFailure: Bool {
        failure?.isActionableCertificateFailure == true
    }
}
