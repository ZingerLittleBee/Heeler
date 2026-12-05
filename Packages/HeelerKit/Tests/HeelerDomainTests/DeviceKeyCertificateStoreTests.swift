import CryptoKit
import Foundation
import Testing

import HeelerCore
import HeelerChatCore
import HeelerTransport
@testable import HeelerDomain
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport
import HeelerTransportTestSupport
import HeelerDomainTestSupport

@Suite("Device key certificate store and expiry handling")
struct DeviceKeyCertificateStoreTests {
    @Test func savesLoadsAndClearsCertificateMatchingDeviceKey() throws {
        let secrets = InMemorySecretStore()
        let keyStore = DeviceKeyStore(secrets: secrets)
        let certStore = DeviceKeyCertificateStore(secrets: secrets)
        let key = try keyStore.loadOrCreate()

        #expect(try certStore.loadStrict(for: "lab", matching: key) == .missing)

        let line = makeCertificateLine(
            publicKeyRaw: key.privateKey.publicKey.rawRepresentation,
            keyID: "alex@mini",
            principals: ["alex"])
        let saved = try certStore.save(openSSHLine: line, for: "lab", matching: key)

        #expect(try certStore.loadStrict(for: "lab", matching: key) == .valid(saved))
        #expect(saved.keyID == "alex@mini")
        #expect(try certStore.loadStrict(for: "other", matching: key) == .missing)

        let otherKey = DeviceKey(privateKey: Curve25519.Signing.PrivateKey())
        #expect(try certStore.loadStrict(for: "lab", matching: otherKey) == .corrupt)

        try certStore.clear(for: "lab")
        #expect(try certStore.loadStrict(for: "lab", matching: key) == .missing)
    }

    @Test func credentialsProviderUsesValidCertificateAndFailsExplicitlyWhenExpired() throws {
        let secrets = InMemorySecretStore()
        let start: UInt64 = 1_700_000_000
        let end: UInt64 = start + 3_600
        let currentDate = Box(Date(timeIntervalSince1970: TimeInterval(start + 600)))

        let provider = HostCredentialsProvider(
            deviceKeys: DeviceKeyStore(secrets: secrets),
            rsaKeys: RSAKeyStore(secrets: secrets),
            secrets: secrets,
            now: { currentDate.value },
            allProfileIDsLookup: { ["lab"] },
            profileNameLookup: { _ in nil })
        let plain = Host(name: "Box", address: "box.local", username: "dev", authMethod: .deviceKey)
        let assigned = Host(
            name: "Box", address: "box.local", username: "dev", authMethod: .deviceKey,
            certificateProfileID: "lab")

        #expect(throws: HostCredentialsError.deviceCertificateMissing(profileID: "lab")) {
            _ = try provider.credentials(for: assigned)
        }

        let key = try provider.deviceKey()
        let line = makeCertificateLine(
            publicKeyRaw: key.privateKey.publicKey.rawRepresentation,
            validAfter: start,
            validBefore: end)
        let saved = try provider.saveDeviceCertificate(openSSHLine: line, for: "lab")

        if case .ed25519Certificate(_, let blob) = try provider.credentials(for: assigned) {
            #expect(blob == saved.wireBlob)
        } else {
            Issue.record("Expected .ed25519Certificate while certificate is valid")
        }
        if case .ed25519 = try provider.credentials(for: plain) {
        } else {
            Issue.record("A Host without a Certificate Profile must keep the raw Device Key")
        }

        currentDate.value = Date(timeIntervalSince1970: TimeInterval(start - 30))
        #expect(throws: HostCredentialsError.deviceCertificateNotYetValid(
            validAfter: Date(timeIntervalSince1970: TimeInterval(start))))
        {
            _ = try provider.credentials(for: assigned)
        }

        currentDate.value = Date(timeIntervalSince1970: TimeInterval(end + 10))
        #expect(throws: HostCredentialsError.deviceCertificateExpired(
            expiredAt: Date(timeIntervalSince1970: TimeInterval(end))))
        {
            _ = try provider.credentials(for: assigned)
        }
    }

    @Test func replacingDeviceKeyClearsStoredCertificate() throws {
        let secrets = InMemorySecretStore()
        let provider = HostCredentialsProvider(
            deviceKeys: DeviceKeyStore(secrets: secrets),
            rsaKeys: RSAKeyStore(secrets: secrets),
            secrets: secrets,
            allProfileIDsLookup: { ["lab"] },
            profileNameLookup: { _ in nil })
        let original = try provider.deviceKey()
        let saved = try provider.saveDeviceCertificate(
            openSSHLine: makeCertificateLine(publicKeyRaw: original.privateKey.publicKey.rawRepresentation),
            for: "lab")

        #expect(try provider.deviceCertificateStatus(for: "lab") == .valid(saved))

        let replacement = try provider.replaceDeviceKey()
        #expect(replacement.openSSHPublicKey != original.openSSHPublicKey)
        #expect(try provider.deviceCertificateStatus(for: "lab") == .missing)
    }

    @Test func expiredAndNotYetValidErrorsMapToNonRetryableClearPresentations() {
        let expiredAt = Date(timeIntervalSince1970: 1_767_312_000)
        let validAfter = Date(timeIntervalSince1970: 1_767_225_600)

        let expiredError = TransportError(
            credentialStoreError: HostCredentialsError.deviceCertificateExpired(expiredAt: expiredAt))
        let notYetError = TransportError(
            credentialStoreError: HostCredentialsError.deviceCertificateNotYetValid(validAfter: validAfter))

        #expect(expiredError == .deviceCertificateExpired(expiredAt: expiredAt))
        #expect(notYetError == .deviceCertificateNotYetValid(validAfter: validAfter))

        let expired = TransportError.deviceCertificateExpired(expiredAt: expiredAt)
        #expect(!expired.isRetryable)
        #expect(!TransportError.jumpHostFailed(expired).isRetryable)
        #expect(!expired.isServerFailure)
        #expect(expired.presentation.summary == "SSH certificate expired")
        #expect(expired.presentation.detail?.contains(DeviceKeyCertificate.formatTimestamp(expiredAt)) == true)
        #expect(expired.presentation.recoverySuggestion?.contains("SSH Identity") == true)
        #expect(TransportError.jumpHostFailed(expired).presentation == expired.presentation)

        let namedExpired = TransportError.deviceCertificateExpired(expiredAt: expiredAt, profileName: "Home")
        #expect(namedExpired.presentation.summary == "Home certificate expired")

        let notYet = TransportError.deviceCertificateNotYetValid(validAfter: validAfter)
        #expect(!notYet.isRetryable)
        #expect(!TransportError.jumpHostFailed(notYet).isRetryable)
        #expect(!notYet.isServerFailure)
        #expect(notYet.presentation.summary == "SSH certificate is not valid yet")
        #expect(notYet.presentation.detail?.contains(DeviceKeyCertificate.formatTimestamp(validAfter)) == true)
        #expect(TransportError.jumpHostFailed(notYet).presentation == notYet.presentation)

        let missing = TransportError.deviceCertificateMissing()
        #expect(!missing.isRetryable)
        #expect(!TransportError.jumpHostFailed(missing).isRetryable)
        #expect(TransportError.jumpHostFailed(missing).presentation == missing.presentation)
        #expect(TransportError.deviceCertificateMissing(profileName: "Home").presentation.summary == "Home certificate needed")

        let corrupt = TransportError.deviceCertificateCorrupt()
        #expect(!corrupt.isRetryable)
        #expect(!TransportError.jumpHostFailed(corrupt).isRetryable)
        #expect(TransportError.jumpHostFailed(corrupt).presentation == corrupt.presentation)
    }

    @Test func preflightSurfacesExpiredCertificateClearlyForDirectAndJumpHosts() {
        let expiredAt = Date(timeIntervalSince1970: 1_767_312_000)
        let formatted = DeviceKeyCertificate.formatTimestamp(expiredAt)

        let direct = PreflightReport.failure(
            .deviceCertificateExpired(expiredAt: expiredAt), authMethod: .deviceKey)
        #expect(direct.isCertificateFailure)
        if case .failed(let hint) = direct[.connection] {
            #expect(hint.contains("expired"))
            #expect(hint.contains(formatted))
            #expect(hint.contains("SSH Identity"))
        } else {
            Issue.record("Expected direct preflight connection failure for expired certificate")
        }

        let jump = PreflightReport.failure(
            .jumpHostFailed(.deviceCertificateExpired(expiredAt: expiredAt)), authMethod: .deviceKey)
        #expect(jump.isCertificateFailure)
        if case .failed(let hint) = jump[.connection] {
            #expect(hint.contains("expired"))
            #expect(hint.contains("Jump Host"))
            #expect(hint.contains(formatted))
        } else {
            Issue.record("Expected jump host preflight connection failure for expired certificate")
        }

        let unreachable = PreflightReport.failure(
            .sshUnreachable(detail: "refused"), authMethod: .deviceKey)
        #expect(!unreachable.isCertificateFailure)
    }

    @Test @MainActor func onboardingPreflightSurfacesExpiredCertificate() async throws {
        let secrets = InMemorySecretStore()
        let expiredAt = Date(timeIntervalSince1970: 1_700_003_600)
        let provider = HostCredentialsProvider(
            deviceKeys: DeviceKeyStore(secrets: secrets),
            rsaKeys: RSAKeyStore(secrets: secrets),
            secrets: secrets,
            now: { expiredAt.addingTimeInterval(60) },
            allProfileIDsLookup: { ["lab"] },
            profileNameLookup: { _ in nil })
        let key = try provider.deviceKey()
        _ = try provider.saveDeviceCertificate(
            openSSHLine: makeCertificateLine(
                publicKeyRaw: key.privateKey.publicKey.rawRepresentation,
                validAfter: 1_700_000_000,
                validBefore: 1_700_003_600),
            for: "lab")

        let host = Host(
            name: "Box", address: "box.local", username: "dev", authMethod: .deviceKey,
            certificateProfileID: "lab")
        let store = HostOnboardingStore(
            host: host,
            connector: FailingConnector(),
            knownHosts: InMemoryKnownHostsStore(),
            credentials: provider)

        await store.runChecks()

        if case .failed(let hint) = store.report?[.connection] {
            #expect(hint.contains("SSH certificate expired"))
        } else {
            Issue.record("Expected HostOnboardingStore to report expired Device Key certificate")
        }
    }
}

private final class Box<T>: @unchecked Sendable {
    var value: T
    init(_ value: T) { self.value = value }
}

private struct FailingConnector: TransportConnector {
    func connect(settings: SSHTransportSettings) async throws -> any Transport {
        Issue.record("Transport connector should not be dialled when the certificate is expired")
        throw TransportError.authenticationFailed
    }
}
