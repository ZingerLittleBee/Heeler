import Foundation
import Observation
import HeelerCore
import HeelerTransport

/// User-facing outcome of a failed pairing attempt, classified per ceremony
/// step (ADR 0007) so the copy says whether to rescan, fix the network, or
/// regenerate the Pairing Code on the computer.
package struct PairingFailure: Equatable, Sendable {
    /// The Pairing step the failure is attributed to. `.parse` marks
    /// failures caught before any connection was attempted (an expired code,
    /// an unloadable Device Key): no ceremony step ran, so none is to blame.
    package let step: PairingStep
    /// Step-specific copy, including its recovery guidance.
    package let message: String
    /// Whether trying again with the same scanned code (inside its TTL) can
    /// succeed; false means the user needs a fresh Pairing Code or the
    /// manual form.
    package let canRetry: Bool
}

/// Drives Scan to Pair (#62, #66, #204): turns strings recognized by the QR
/// scanner or pasted from the clipboard into a parsed Pairing Code and runs
/// the ceremony through the injected `PairingConnector`. After the verified
/// reconnect it hands the machine to Add Host's last step, which looks for
/// its Servers and saves the Host (ADR 0057). A code with a Herdr Endpoint
/// names its one Server, so that Host is persisted here, with its
/// fingerprint pinned so preflight never TOFU-prompts. Camera capture and
/// pasteboard access stay in the view layer; everything downstream of the
/// scanned string is testable here with scripted connector fakes.
@MainActor
@Observable
package final class PairingScanStore {
    /// Set once a scan parses; further scans are ignored until `rescan()`.
    package private(set) var pairingCode: PairingCode?
    /// User-facing copy for the last failed scan, per the pairing failure
    /// taxonomy's parse step. Cleared by a successful scan or `rescan()`.
    package private(set) var scanFailureMessage: String?
    /// True while a ceremony attempt is in flight.
    package private(set) var isPairing = false
    /// The ceremony step currently underway, for progress UI.
    package private(set) var step: PairingStep?
    /// The last attempt's failure, with its recovery options.
    package private(set) var failure: PairingFailure?
    /// The Host persisted for a code with a Herdr Endpoint, set only after
    /// the verified reconnect succeeded. The view hands it to the same
    /// preflight a manually added Host enters.
    package private(set) var pairedHost: Host?
    /// The machine any other code enrolled this device on, set only after the
    /// verified reconnect succeeded. The view hands it to Add Host's last
    /// step; nothing is saved here.
    package private(set) var pairedMachine: PairedMachine?
    package private(set) var rexEndpoint: RexEndpoint?

    @ObservationIgnored private let catalog: HostStore
    @ObservationIgnored private let connector: any PairingConnector
    @ObservationIgnored private let knownHosts: any KnownHostsStore
    @ObservationIgnored private let credentials: HostCredentialsProvider
    @ObservationIgnored private let now: @Sendable () -> Date
    /// The code the next attempt will use: the scanned code, except after a
    /// verify-step failure, where the Bootstrap Key is dropped — Enrollment
    /// already took effect, so only the Device Key reconnect remains.
    @ObservationIgnored private var attemptCode: PairingCode?
    /// True once a bootstrap ceremony reached Enrollment and we stripped the
    /// Bootstrap Key from `attemptCode`. A later verify failure then carries a
    /// bootstrap-less `attemptCode`, but the device really was enrolled, so
    /// this keeps the enrolled-then-unverified copy instead of regressing to
    /// the config-only "add your authorized_keys line" guidance.
    @ObservationIgnored private var enrolledViaBootstrap = false
    /// Invalidates step callbacks still in flight from earlier attempts.
    @ObservationIgnored private var attemptGeneration = 0

    package init(
        catalog: HostStore,
        connector: any PairingConnector = SSHPairingConnector(),
        knownHosts: any KnownHostsStore = UserDefaultsKnownHostsStore.shared,
        credentials: HostCredentialsProvider = HostCredentialsProvider(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.catalog = catalog
        self.connector = connector
        self.knownHosts = knownHosts
        self.credentials = credentials
        self.now = now
    }

    package func submit(scannedCode: String, tailnetDomains: [String] = []) {
        guard pairingCode == nil, rexEndpoint == nil else { return }
        // Paste (and a trailing newline from pbcopy/manual selection) is the
        // same parse path as a scan; trim so the two cannot disagree.
        let scanned = scannedCode.trimmingCharacters(in: .whitespacesAndNewlines)
        if let endpoint = RexEndpoint.scanned(scanned, tailnetDomains: tailnetDomains) {
            rexEndpoint = endpoint
            scanFailureMessage = nil
            return
        }
        if scanned.lowercased().hasPrefix("rex://") {
            scanFailureMessage = String(localized: "This is a link for Rex's own relay, which Heeler cannot use yet. Run rex server tailscale pair on the computer and scan that code.")
            return
        }
        do {
            let code = try PairingCode.decode(scanned)
            pairingCode = code
            attemptCode = code
            enrolledViaBootstrap = false
            scanFailureMessage = nil
        } catch {
            scanFailureMessage = Self.message(for: error)
        }
    }

    /// Runs one ceremony attempt against the scanned code. Reentrancy-safe:
    /// a call while an attempt runs, or after one succeeded, does nothing.
    /// Calling it again after a retryable failure is the Try Again action.
    package func pair() async {
        guard let code = attemptCode, !isPairing, pairedHost == nil, pairedMachine == nil else { return }
        isPairing = true
        failure = nil
        attemptGeneration += 1
        let generation = attemptGeneration
        defer {
            isPairing = false
            step = nil
        }

        if let bootstrap = code.bootstrap, bootstrap.expiresAt <= now() {
            // Locally detectable expiry: skip the doomed connection and go
            // straight to the regenerate guidance.
            failure = PairingFailure(step: .parse, message: Self.expiredCopy, canRetry: false)
            return
        }

        let deviceKey: DeviceKey
        do {
            deviceKey = try credentials.deviceKey()
        } catch {
            failure = PairingFailure(
                step: .parse,
                message: String(localized: "This device's Device Key could not be loaded. Open the manual Add Host form to inspect or replace it."),
                canRetry: false)
            return
        }

        let result: PairingResult
        do {
            result = try await connector.pair(code: code, deviceKey: deviceKey) { [weak self] step in
                Task { @MainActor [weak self] in
                    guard let self, self.attemptGeneration == generation, self.isPairing else {
                        return
                    }
                    self.step = step
                }
            }
        } catch let error as PairingCeremonyError {
            if case .verificationFailed = error, code.bootstrap != nil {
                attemptCode = code.withoutBootstrap
                enrolledViaBootstrap = true
            }
            failure = Self.failure(
                for: error, isConfigOnly: code.bootstrap == nil && !enrolledViaBootstrap,
                source: code.source)
            return
        } catch is CancellationError {
            // The scan sheet went away mid-ceremony; nobody is left to tell.
            return
        } catch {
            failure = PairingFailure(
                step: .reach,
                message: String(localized: "Pairing failed unexpectedly. Try again with the same code. (\(String(describing: error)))"),
                canRetry: true)
            return
        }

        // Only a fully verified ceremony creates a Host (ADR 0007). The
        // address that answered is its first route and every other candidate
        // the code offered follows as a route of its own (ADR 0022), so the
        // Host stays reachable from the networks the user picked them for.
        let addresses =
            [result.address] + code.addresses.filter { $0 != result.address }
        guard let endpoint = code.endpoint else {
            // Which Servers the Host has is for a look to find and the user
            // to choose (ADR 0057): Add Host's last step saves it.
            pairedMachine = PairedMachine(
                username: result.username, addresses: addresses, port: result.port,
                hostKeyFingerprint: result.hostKeyFingerprint,
                runsHerdrTUI: code.source == .herdrPlugin,
                overlayNetworkID: result.overlayNetworkID)
            return
        }

        // A Herdr Endpoint is one Herdr TUI Server that no look can find, so
        // its Host is saved here. The fingerprint pin lands with it, so
        // preflight connects without a TOFU prompt whichever route answers.
        // The endpoint comes from the scanned code, not the ceremony.
        let hostID = UUID()
        let host = Host(
            id: hostID,
            username: result.username,
            authMethod: .deviceKey,
            herdrEndpoint: endpoint,
            routes: addresses.enumerated().map { index, address in
                // The first route takes the Host's id, as a Host saved
                // before routes does.
                HostRoute(
                    id: index == 0 ? hostID : UUID(), address: address, port: result.port,
                    overlayNetworkID: index == 0 ? result.overlayNetworkID : nil)
            })
        do {
            try catalog.add(host)
        } catch {
            failure = PairingFailure(
                step: .verify,
                message: String(localized: "Pairing succeeded, but the Host could not be saved because the Host catalog on this device is unreadable. Resolve that first, then pair again with a fresh code."),
                canRetry: false)
            return
        }
        let trustKey = HostKeyTrust.hostKey(host.id)
        await knownHosts.setFingerprint(
            result.hostKeyFingerprint, host: trustKey.host, port: trustKey.port)
        pairedHost = host
    }

    /// Back to a fresh scanning state (the "Scan Again" action).
    package func rescan() {
        guard !isPairing else { return }
        pairingCode = nil
        attemptCode = nil
        enrolledViaBootstrap = false
        scanFailureMessage = nil
        failure = nil
        pairedHost = nil
        pairedMachine = nil
        rexEndpoint = nil
    }

    // MARK: Failure copy

    private static let expiredCopy =
        String(localized: "This Pairing Code has expired. Generate a new one on the computer and scan it.")

    /// The copy names what the user does on the computer, which depends on
    /// what showed the code: herdr's plugin or `heeler-pair`.
    private static func failure(
        for error: PairingCeremonyError, isConfigOnly: Bool, source: PairingCode.Source
    ) -> PairingFailure {
        let isMachine = source == .machine
        return switch error {
        case .hostUnreachable:
            PairingFailure(
                step: .reach,
                message: String(localized: "The Host did not answer at any of its addresses. Check that this device is on the same network or VPN as the computer, then try again with the same code."),
                canRetry: true)
        case .tailscaleSSH(let addresses, let port):
            PairingFailure(
                step: .reach,
                message: isMachine
                    ? String(localized: "Tailscale SSH answers port \(port) at \(addresses.joined(separator: ", ")), not OpenSSH, so this device cannot be enrolled there. On the computer, run heeler-pair again with --port set to a port OpenSSH listens on, then scan the new Pairing Code.")
                    : String(localized: "Tailscale SSH answers port \(port) at \(addresses.joined(separator: ", ")), not OpenSSH, so this device cannot be enrolled there. On the computer, set ssh_port in the pairing plugin's pair.json to a port OpenSSH listens on, then generate a new Pairing Code."),
                canRetry: false)
        case .bootstrapRejected:
            PairingFailure(
                step: .authenticate,
                message: isMachine
                    ? String(localized: "The Host rejected this Pairing Code. It may have been used already, expired, or heeler-pair was closed. Run heeler-pair on the computer again and scan the new Pairing Code.")
                    : String(localized: "The Host rejected this Pairing Code. It may have been used already, expired, or its popup was closed. Generate a new Pairing Code on the computer and scan it."),
                canRetry: false)
        case .enrollmentRefused(.expired):
            PairingFailure(step: .enroll, message: expiredCopy, canRetry: false)
        case .enrollmentRefused(.unknownPairing):
            PairingFailure(
                step: .enroll,
                message: String(localized: "The Host has no pairing in progress for this code. Generate a new Pairing Code on the computer and scan it."),
                canRetry: false)
        case .enrollmentRefused(.invalidKey):
            PairingFailure(
                step: .enroll,
                message: isMachine
                    ? String(localized: "The Host did not accept this device's key. Try again; if it keeps failing, update the app and run the latest heeler-pair.")
                    : String(localized: "The Host did not accept this device's key. Try again; if it keeps failing, update the app and the pairing plugin so they match."),
                canRetry: true)
        case .enrollmentRefused(.noInput):
            PairingFailure(
                step: .enroll,
                message: String(localized: "This device's key never reached the Host. Try again with the same code."),
                canRetry: true)
        case .enrollmentRefused(.unrecognized(let code)):
            PairingFailure(
                step: .enroll,
                message: isMachine
                    ? String(localized: "The Host refused Enrollment (\(code)). Update the app, then run the latest heeler-pair on the computer and scan the new Pairing Code.")
                    : String(localized: "The Host refused Enrollment (\(code)). Update the app and the pairing plugin so they match, then generate a new Pairing Code."),
                canRetry: false)
        case .enrollmentUnanswered:
            PairingFailure(
                step: .enroll,
                message: isMachine
                    ? String(localized: "The Host accepted this Pairing Code, but its pairing command ended without answering. Check that OpenSSH, not another SSH server, answers this port, then run heeler-pair on the computer again.")
                    : String(localized: "The Host accepted this Pairing Code, but its pairing command ended without answering. Check that the pairing plugin is installed and that OpenSSH, not another SSH server, answers this port, then generate a new Pairing Code."),
                canRetry: false)
        case .enrollmentFailed:
            PairingFailure(
                step: .enroll,
                message: String(localized: "Enrollment did not complete, likely a network hiccup. Try again with the same code."),
                canRetry: true)
        case .verificationFailed where isConfigOnly:
            PairingFailure(
                step: .verify,
                message: isMachine
                    ? String(localized: "The Host did not accept the Device Key, so it is not authorized there yet. Add this device's authorized_keys line on the Host, or run heeler-pair there again.")
                    : String(localized: "The Host did not accept the Device Key, so it is not authorized there yet. Add this device's authorized_keys line on the Host, or generate a Pairing Code in Herdr instead."),
                canRetry: false)
        case .verificationFailed:
            PairingFailure(
                step: .verify,
                message: String(localized: "This device was enrolled, but the verifying reconnect did not get through. Try again to finish with the enrolled key."),
                canRetry: true)
        }
    }

    private static func message(for error: PairingCodeError) -> String {
        switch error {
        case .badPrefix:
            String(localized: "That QR code is not from Heeler or Rex.")
        case .unsupportedVersion(let found):
            String(localized: "This Pairing Code uses version \(found), which this app does not understand. Update Heeler, then scan it again.")
        case .badEncoding, .badPayload:
            String(localized: "The Pairing Code could not be read. Generate a new one on the computer and scan again.")
        }
    }
}

extension PairingCode {
    /// The same Host coordinates, Herdr Endpoint and source without the
    /// Bootstrap Key: what a retry needs once Enrollment has already landed
    /// on the Host.
    fileprivate var withoutBootstrap: PairingCode {
        PairingCode(
            addresses: addresses, port: port, username: username,
            hostKeyFingerprint: hostKeyFingerprint, bootstrap: nil, endpoint: endpoint,
            source: source)
    }
}
