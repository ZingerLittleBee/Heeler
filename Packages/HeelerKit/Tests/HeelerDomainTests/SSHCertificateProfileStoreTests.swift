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

@Suite("SSH certificate profile store, mixed-host invariants, and connection failure routing")
struct SSHCertificateProfileStoreTests {
    private func makeIsolatedDefaults() -> (UserDefaults, String) {
        let suite = "dev.bybee.heeler.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return (defaults, suite)
    }

    private func makeHost(
        id: UUID = UUID(),
        address: String = "10.0.0.10",
        certificateProfileID: String? = nil
    ) -> Host {
        Host(
            id: id,
            name: "test-host",
            address: address,
            username: "alice",
            authMethod: .deviceKey,
            certificateProfileID: certificateProfileID)
    }

    @Test @MainActor func unassignedHostsDefaultToNilAndHostStorePropagatesAcrossServers() throws {
        let (defaults, _) = makeIsolatedDefaults()
        let secrets = InMemorySecretStore()
        let provider = HostCredentialsProvider(
            deviceKeys: DeviceKeyStore(secrets: secrets),
            deviceCertificates: DeviceKeyCertificateStore(secrets: secrets),
            secrets: secrets)
        let profileStore = SSHCertificateProfileStore(defaults: defaults, credentials: provider)
        let hostStore = HostStore(defaults: defaults, secrets: secrets, isProtectedDataAvailable: { true })

        let ca = SSHCertificateProfile(name: "Corp CA", kind: .stepCA, caURL: "https://ca.example.com")
        profileStore.upsert(ca)

        let hostA = makeHost(address: "10.0.0.10")
        let hostB = makeHost(address: "10.0.0.20")
        try hostStore.add(hostA)
        try hostStore.add(hostB)

        // Status-quo invariant: adding a CA never hijacks existing unassigned hosts.
        #expect(profileStore.assignedProfile(for: hostA) == nil)
        #expect(profileStore.assignedProfile(for: hostB) == nil)

        // Assigning to hostA applies to hostA and propagates when turning on a second Server or holding.
        try hostStore.setCertificateProfileID(ca.id, forHostOf: hostA.id)
        let updatedA = try #require(hostStore.hosts.first(where: { $0.id == hostA.id }))
        #expect(updatedA.certificateProfileID == ca.id)
        #expect(hostStore.hosts.first(where: { $0.id == hostB.id })?.certificateProfileID == nil)

        let secondServer = try hostStore.turnOn(HostServerKey(kind: .tmux, name: "work"), onHostOf: hostA.id)
        #expect(secondServer.certificateProfileID == ca.id)

        // Hold a single-server host and verify the spare record preserves certificateProfileID.
        try hostStore.setCertificateProfileID(ca.id, forHostOf: hostB.id)
        let spare = try hostStore.holdHost(beyond: hostB.id)
        #expect(spare?.certificateProfileID == ca.id)

        // Deleting a profile clears its assignments across all Host records in HostStore.
        profileStore.delete(id: ca.id, hostStore: hostStore)
        for host in hostStore.hosts {
            #expect(host.certificateProfileID == nil)
        }
    }

    @Test @MainActor func credentialsProviderIsolatesMixedPlainKeyAndCAHostsAndFailsClosed() throws {
        let (defaults, suiteName) = makeIsolatedDefaults()
        let secrets = InMemorySecretStore()
        let profileStore = SSHCertificateProfileStore(defaults: defaults)
        let deviceKeys = DeviceKeyStore(secrets: secrets)
        let certStore = DeviceKeyCertificateStore(secrets: secrets)
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        let ca = SSHCertificateProfile(name: "Work CA", kind: .stepCA, caURL: "https://ca.example.com")
        profileStore.upsert(ca)

        let plainHost = makeHost()
        let caHost = makeHost(certificateProfileID: ca.id)

        let provider = HostCredentialsProvider(
            deviceKeys: deviceKeys,
            deviceCertificates: certStore,
            secrets: secrets,
            now: { now },
            allProfileIDsLookup: { SSHCertificateProfileStore.readAllProfileIDs(defaults: UserDefaults(suiteName: suiteName)!) },
            profileNameLookup: { SSHCertificateProfileStore.readProfileDisplayName(for: $0, defaults: UserDefaults(suiteName: suiteName)!) })

        // 1. Plain host uses raw Ed25519 even when CA profile exists with no cert.
        let plainCred = try provider.credentials(for: plainHost)
        if case .ed25519 = plainCred {
            // expected
        } else {
            Issue.record("Expected raw .ed25519 for unassigned host")
        }

        // 2. Assigned CA host fails closed with .deviceCertificateMissing (no silent fallback).
        #expect(throws: HostCredentialsError.deviceCertificateMissing(profileID: ca.id, profileName: "Work CA")) {
            _ = try provider.credentials(for: caHost)
        }

        // 3. Corrupt stored bytes fail closed with .deviceCertificateCorrupt.
        try secrets.write(Data("not-a-valid-cert".utf8), account: "device-ed25519-certificate.\(ca.id)")
        #expect(throws: HostCredentialsError.deviceCertificateCorrupt(profileID: ca.id, profileName: "Work CA")) {
            _ = try provider.credentials(for: caHost)
        }

        // 4. Corrupt legacy unscoped certificate also fails closed instead of silently falling back.
        try secrets.write(Data("corrupt-legacy".utf8), account: "device-ed25519-certificate")
        #expect(throws: HostCredentialsError.deviceCertificateCorrupt(profileID: "", profileName: nil)) {
            _ = try provider.credentials(for: plainHost)
        }
        try certStore.clear(for: nil)

        // 5. Valid cert authenticates caHost while plainHost still uses raw key.
        let key = try provider.deviceKey()
        let validLine = makeCertificateLine(
            publicKeyRaw: key.privateKey.publicKey.rawRepresentation,
            validAfter: 1_799_999_000,
            validBefore: 1_800_010_000)
        _ = try provider.saveDeviceCertificate(openSSHLine: validLine, for: ca.id)

        if case .ed25519Certificate = try provider.credentials(for: caHost) {
            // expected
        } else {
            Issue.record("Expected .ed25519Certificate for assigned CA host")
        }
        if case .ed25519 = try provider.credentials(for: plainHost) {
            // expected
        } else {
            Issue.record("Expected raw .ed25519 for unassigned plain host")
        }

        // 6. Replacing Device Key clears profile-scoped certs too.
        _ = try provider.replaceDeviceKey()
        #expect(try provider.deviceCertificate(for: ca.id) == nil)
    }

    @Test @MainActor func resilientStoreDecodesLegacyFlatAndUnknownKindsWithoutWipingProfiles() throws {
        let (defaults, _) = makeIsolatedDefaults()
        let secrets = InMemorySecretStore()
        let provider = HostCredentialsProvider(
            deviceKeys: DeviceKeyStore(secrets: secrets),
            deviceCertificates: DeviceKeyCertificateStore(secrets: secrets),
            secrets: secrets)

        // Mix of: (1) legacy flat step-ca format, (2) future unknown provider kind, (3) unreadable future schema.
        let rawJSON = """
        [
          {
            "id": "legacy-step",
            "name": "Homelab",
            "kind": "stepCA",
            "caURL": "https://ca.home.arpa",
            "provisioner": "oidc",
            "principal": "alice",
            "rootFingerprintSHA256": "",
            "prefersEphemeralWebAuth": true
          },
          {
            "id": "future-vault",
            "name": "Corp Vault",
            "kind": "hashicorpVault"
          },
          {
            "completelyDifferentSchema": 42
          }
        ]
        """
        defaults.set(Data(rawJSON.utf8), forKey: SSHCertificateProfileStore.profilesKey)

        let store = SSHCertificateProfileStore(defaults: defaults, credentials: provider)
        #expect(store.profiles.count == 2)
        #expect(store.profile(id: "legacy-step")?.caURL == "https://ca.home.arpa")
        #expect(store.profile(id: "legacy-step")?.prefersEphemeralWebAuth == true)
        #expect(store.profile(id: "future-vault")?.kind == SSHCertificateProfile.Kind.unknown("hashicorpVault"))

        // Adding a new profile must preserve the unrecognized future JSON entry in storage.
        let added = SSHCertificateProfile(name: "Manual", kind: .manual, caURL: "")
        store.upsert(added)

        let storedData = try #require(defaults.data(forKey: SSHCertificateProfileStore.profilesKey))
        let storedArray = try JSONSerialization.jsonObject(with: storedData) as? [[String: Any]]
        #expect(storedArray?.count == 4)
        #expect(storedArray?.contains(where: { ($0["completelyDifferentSchema"] as? Int) == 42 }) == true)
    }

    @Test @MainActor func renewerFailsClosedWhenPinnedFingerprintLacksMatchingRootDER() throws {
        let validDER = Data("fake-root-cert-der".utf8)
        let validFP = StepCACryptoUtil.sha256Hex(validDER)

        // No fingerprint configured -> nil (system trust).
        let unpinned = SSHCertificateProfile(name: "Public CA", kind: .stepCA, caURL: "https://ca.example.com")
        #expect(try DeviceKeyCertificateRenewer.validatedPinnedRootDER(for: unpinned) == nil)

        // Fingerprint set but DER missing -> MUST fail closed.
        let missingDER = SSHCertificateProfile(
            name: "Private CA",
            kind: .stepCA,
            caURL: "https://ca.home.arpa",
            rootFingerprintSHA256: validFP,
            pinnedRootDERBase64: nil)
        #expect(throws: DeviceKeyCertificateRenewalError.rootFingerprintMismatch) {
            _ = try DeviceKeyCertificateRenewer.validatedPinnedRootDER(for: missingDER)
        }

        // Fingerprint set with mismatched DER -> MUST fail closed.
        let wrongDER = SSHCertificateProfile(
            name: "Private CA",
            kind: .stepCA,
            caURL: "https://ca.home.arpa",
            rootFingerprintSHA256: validFP,
            pinnedRootDERBase64: Data("other-cert".utf8).base64EncodedString())
        #expect(throws: DeviceKeyCertificateRenewalError.rootFingerprintMismatch) {
            _ = try DeviceKeyCertificateRenewer.validatedPinnedRootDER(for: wrongDER)
        }

        // Fingerprint set with matching DER -> returns DER.
        let matched = SSHCertificateProfile(
            name: "Private CA",
            kind: .stepCA,
            caURL: "https://ca.home.arpa",
            rootFingerprintSHA256: validFP,
            pinnedRootDERBase64: validDER.base64EncodedString())
        #expect(try DeviceKeyCertificateRenewer.validatedPinnedRootDER(for: matched) == validDER)
    }

    @Test func transportErrorCertificateClassificationHelpers() {
        let expired = TransportError.deviceCertificateExpired(expiredAt: Date())
        let missing = TransportError.deviceCertificateMissing()
        let corrupt = TransportError.deviceCertificateCorrupt()
        let notYet = TransportError.deviceCertificateNotYetValid(validAfter: Date().addingTimeInterval(600))

        #expect(expired.isDeviceCertificateFailure)
        #expect(missing.isDeviceCertificateFailure)
        #expect(corrupt.isDeviceCertificateFailure)
        #expect(notYet.isDeviceCertificateFailure)
        #expect(TransportError.jumpHostFailed(expired).isDeviceCertificateFailure)

        #expect(expired.isActionableCertificateFailure)
        #expect(missing.isActionableCertificateFailure)
        #expect(corrupt.isActionableCertificateFailure)
        #expect(TransportError.jumpHostFailed(expired).isActionableCertificateFailure)
        #expect(TransportError.jumpHostFailed(missing).isActionableCertificateFailure)

        // Never hijack Retry Now on not-yet-valid or unrelated transport errors.
        #expect(!notYet.isActionableCertificateFailure)
        #expect(!TransportError.sshUnreachable(detail: "offline").isActionableCertificateFailure)
        #expect(!TransportError.authenticationFailed.isActionableCertificateFailure)
    }

    @Test func settingsSSHIdentityRouteIdentityMatchesConcreteView() {
        #expect(SettingsView.sshIdentityDestination.rawValue == "settings.sshIdentity")
        #expect(SettingsView.sshIdentityDestination.destinationTypeName == String(reflecting: SSHIdentitySettingsView.self))
    }
}
