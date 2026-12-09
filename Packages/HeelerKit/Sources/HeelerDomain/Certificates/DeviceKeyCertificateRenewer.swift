import Foundation
import HeelerCore

package enum DeviceKeyCertificateRenewalError: LocalizedError, Equatable, Sendable {
    case invalidCAURL
    case invalidRootFingerprint
    case rootFingerprintMismatch
    case untrustedCATLS
    case caUnreachable(String)
    case caRejected(statusCode: Int, detail: String?)
    case invalidResponse(statusCode: Int?)
    case noSupportedProvisioner
    case provisionerNotFound(String)
    case provisionerUnsupported(String)
    case oidcFailed(String)
    case webAuthLaunchFailed
    case certificateValidationFailed
    case principalRequired
    case principalsNotIssued(missing: [String], issued: [String])
    case cancelled

    package var errorDescription: String? {
        switch self {
        case .invalidCAURL:
            return String(localized: "Enter a valid HTTPS CA URL (for example, https://ca.example.com).")
        case .invalidRootFingerprint:
            return String(localized: "Root CA fingerprint must be a 64-character SHA-256 hex string.")
        case .rootFingerprintMismatch:
            return String(localized: "The CA's root certificate did not match the configured SHA-256 fingerprint.")
        case .untrustedCATLS:
            return String(localized: "This device does not trust the CA's HTTPS certificate. Add its SHA-256 Root CA fingerprint in Advanced settings, or install the root CA profile in iOS Settings.")
        case .caUnreachable(let detail):
            return String(localized: "Could not reach the Certificate Authority: \(detail)")
        case .caRejected(let statusCode, let detail):
            if let detail, !detail.isEmpty {
                return String(localized: "The Certificate Authority rejected the request (HTTP \(statusCode)): \(detail)")
            }
            return String(localized: "The Certificate Authority rejected the request (HTTP \(statusCode)).")
        case .invalidResponse(let statusCode):
            if let statusCode {
                return String(localized: "The Certificate Authority returned an unexpected response (HTTP \(statusCode)).")
            }
            return String(localized: "The Certificate Authority returned an unexpected response.")
        case .noSupportedProvisioner:
            return String(localized: "No OIDC provisioner was found on this Certificate Authority.")
        case .provisionerNotFound(let name):
            return String(localized: "Provisioner “\(name)” was not found on this Certificate Authority.")
        case .provisionerUnsupported(let name):
            return String(localized: "Provisioner “\(name)” is not a supported OIDC provisioner.")
        case .oidcFailed(let detail):
            return String(localized: "Sign-in failed: \(detail)")
        case .webAuthLaunchFailed:
            return String(localized: "Could not open the sign-in browser window. Try again.")
        case .certificateValidationFailed:
            return String(localized: "The certificate returned by the CA did not match this Device Key.")
        case .principalRequired:
            return String(localized: "This Certificate Authority needs a principal for your account. Enter one in SSH Principal(s) and try again.")
        case .principalsNotIssued(let missing, let issued):
            let missingText = missing.joined(separator: ", ")
            let issuedText = issued.joined(separator: ", ")
            return String(localized: "The Certificate Authority's certificate does not include “\(missingText)”. It is valid for: \(issuedText). Change SSH Principal(s) or ask the CA's administrator.")
        case .cancelled:
            return String(localized: "Certificate request cancelled.")
        }
    }
}

/// Thin `@MainActor` coordinator for discovering `step-ca` provisioners, bootstrapping pinned
/// private-CA roots, executing OIDC + PKCE signing, and storing the resulting certificate.
@MainActor
package final class DeviceKeyCertificateRenewer {
    package enum PreparedRenewal: Sendable, Equatable {
        case oidc(provisioner: StepCAProvisioner, updatedProfile: SSHCertificateProfile)
        case manual
    }

    private let httpFactory: @Sendable (Data?, Bool) -> any StepCAHTTPTransport
    private let bootstrapTransportFactory: (@Sendable (String) -> any StepCAHTTPTransport)?
    private let webAuthProvider: any StepCAWebAuthSessionProvider
    private let profileStore: SSHCertificateProfileStore

    package init(
        profileStore: SSHCertificateProfileStore? = nil,
        webAuthProvider: any StepCAWebAuthSessionProvider,
        httpFactory: @escaping @Sendable (Data?, Bool) -> any StepCAHTTPTransport = { pinnedDER, allowSystem in
            EphemeralStepCAHTTPTransport(
                pinnedRootDER: pinnedDER,
                allowSystemTrustWithPinnedRoot: allowSystem)
        },
        bootstrapTransportFactory: (@Sendable (String) -> any StepCAHTTPTransport)? = nil
    ) {
        self.profileStore = profileStore ?? .shared
        self.webAuthProvider = webAuthProvider
        self.httpFactory = httpFactory
        self.bootstrapTransportFactory = bootstrapTransportFactory
    }

    /// Ensures pinned root DER is bootstrapped if `rootFingerprintSHA256` is configured, then fetches
    /// `/provisioners` once and returns the chosen authentication mode without double-fetching.
    package func prepareRenewal(for profile: SSHCertificateProfile) async throws -> PreparedRenewal {
        if profile.kind == .manual {
            return .manual
        }
        let baseURL = try StepCAClient.validatedCAURL(profile.caURL)
        let workingProfile = try await ensurePinnedRootIfNeeded(profile: profile, baseURL: baseURL)

        let client = StepCAClient(http: httpFactory(workingProfile.pinnedRootDER, false))
        let provisioners = try await client.fetchProvisioners(baseURL: baseURL)
        let oidcProvisioner = try StepCAClient.selectOIDCProvisioner(
            from: provisioners,
            requestedName: workingProfile.provisioner)
        return .oidc(provisioner: oidcProvisioner, updatedProfile: workingProfile)
    }

    /// Executes OIDC + PKCE sign-in using an already-discovered provisioner, signs the Device Key,
    /// and saves the certificate to Keychain.
    package func completeOIDCRenewal(
        profile: SSHCertificateProfile,
        provisioner: StepCAProvisioner,
        credentials: HostCredentialsProvider = HostCredentialsProvider()
    ) async throws -> DeviceKeyCertificate {
        let baseURL = try StepCAClient.validatedCAURL(profile.caURL)
        let pinnedRootDER = try Self.validatedPinnedRootDER(for: profile)
        let deviceKey = try credentials.deviceKey()
        let wasStored = profileStore.profile(id: profile.id) != nil

        // OIDC discovery & token exchange trust system WebPKI CAs AND the profile's pinned root (for self-hosted IdPs).
        let oidcClient = StepCAOIDCClient(http: httpFactory(pinnedRootDER, true))
        let tokenResult = try await oidcClient.authenticate(
            provisioner: provisioner,
            prefersEphemeralSession: profile.prefersEphemeralWebAuth,
            webAuth: webAuthProvider)

        // When user left principal blank, pass `[]` so step-ca's OIDC SSH template derives principals.
        let principals = profile.parsedPrincipals
        let keyID = tokenResult.identityHint ?? principals.first ?? "heeler"

        let caClient = StepCAClient(http: httpFactory(pinnedRootDER, false))
        let cert: DeviceKeyCertificate
        do {
            cert = try await caClient.submitSSHSign(
                baseURL: baseURL,
                deviceKey: deviceKey,
                ott: tokenResult.idToken,
                principals: principals,
                keyID: keyID)
        } catch DeviceKeyCertificateRenewalError.caRejected(statusCode: 400, let detail)
            where principals.isEmpty && detail?.localizedCaseInsensitiveContains("principals cannot be empty") == true
        {
            throw DeviceKeyCertificateRenewalError.principalRequired
        }

        try Task.checkCancellation()
        let missing = profile.principalsMissing(from: cert)
        guard wasStored || missing.isEmpty else {
            throw DeviceKeyCertificateRenewalError.principalsNotIssued(
                missing: missing, issued: cert.validPrincipals)
        }
        guard !wasStored || profileStore.profile(id: profile.id) != nil else {
            throw DeviceKeyCertificateRenewalError.cancelled
        }
        try credentials.saveDeviceCertificate(cert, for: profile.id)
        profileStore.notifyCertificateChanged(profileID: profile.id)
        return cert
    }

    private func ensurePinnedRootIfNeeded(
        profile: SSHCertificateProfile,
        baseURL: URL
    ) async throws -> SSHCertificateProfile {
        let trimmedFP = profile.rootFingerprintSHA256.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedFP.isEmpty else {
            return profile
        }
        guard let normalizedFP = StepCACryptoUtil.normalizedSHA256Fingerprint(trimmedFP) else {
            throw DeviceKeyCertificateRenewalError.invalidRootFingerprint
        }
        // Reuse cached DER if it already matches the configured fingerprint.
        if let cachedDER = profile.pinnedRootDER,
           StepCACryptoUtil.sha256Hex(cachedDER) == normalizedFP
        {
            return profile
        }
        let bootstrapped = try await StepCAClient.bootstrapRootCertificate(
            caURL: baseURL,
            expectedFingerprintSHA256: normalizedFP,
            transportFactory: bootstrapTransportFactory)
        var updated = profile
        updated.rootFingerprintSHA256 = bootstrapped.fingerprintSHA256
        updated.pinnedRootDERBase64 = bootstrapped.der.base64EncodedString()
        if var latest = profileStore.profile(id: updated.id) {
            let latestFP = StepCACryptoUtil.normalizedSHA256Fingerprint(latest.rootFingerprintSHA256)
            if latestFP == bootstrapped.fingerprintSHA256 {
                latest.rootFingerprintSHA256 = bootstrapped.fingerprintSHA256
                latest.pinnedRootDERBase64 = bootstrapped.der.base64EncodedString()
                profileStore.upsert(latest)
                return latest
            }
        }
        return updated
    }

    /// Fails closed whenever a profile configures `rootFingerprintSHA256`: refuses to fall back
    /// to system trust if `pinnedRootDER` is missing or its SHA-256 does not match.
    package static func validatedPinnedRootDER(for profile: SSHCertificateProfile) throws -> Data? {
        let trimmedFP = profile.rootFingerprintSHA256.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedFP.isEmpty else { return nil }
        guard let normalizedFP = StepCACryptoUtil.normalizedSHA256Fingerprint(trimmedFP) else {
            throw DeviceKeyCertificateRenewalError.invalidRootFingerprint
        }
        guard let der = profile.pinnedRootDER,
              StepCACryptoUtil.sha256Hex(der) == normalizedFP
        else {
            throw DeviceKeyCertificateRenewalError.rootFingerprintMismatch
        }
        return der
    }
}
