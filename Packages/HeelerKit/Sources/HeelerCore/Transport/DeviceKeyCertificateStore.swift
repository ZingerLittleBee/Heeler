import Foundation
import HeelerExtensionCore

/// Stores optional OpenSSH user certificates bound to `DeviceKeyStore`'s
/// Ed25519 key in Keychain, isolated per `SSHCertificateProfile.id`.
package struct DeviceKeyCertificateStore: Sendable {
    package enum LoadResult: Equatable, Sendable {
        case valid(DeviceKeyCertificate)
        case missing
        case corrupt
    }

    private let secrets: any SecretStore
    private let baseAccount: String

    package init(
        secrets: any SecretStore = KeychainSecretStore(service: "dev.bybee.heeler.ssh"),
        account: String = "device-ed25519-certificate"
    ) {
        self.secrets = secrets
        self.baseAccount = account
    }

    private func accountKey(for profileID: String) -> String {
        "\(baseAccount).\(profileID)"
    }

    /// Loads and validates a stored certificate without silently swallowing corruption.
    package func loadStrict(for profileID: String, matching deviceKey: DeviceKey) throws -> LoadResult {
        guard let stored = try secrets.read(account: accountKey(for: profileID)), !stored.isEmpty else {
            return .missing
        }
        do {
            let cert = try DeviceKeyCertificate(wireBlob: stored, matching: deviceKey)
            return .valid(cert)
        } catch {
            return .corrupt
        }
    }

    package func save(
        openSSHLine: String,
        for profileID: String,
        matching deviceKey: DeviceKey
    ) throws -> DeviceKeyCertificate {
        let cert = try DeviceKeyCertificate(openSSHLine: openSSHLine, matching: deviceKey)
        try secrets.write(cert.wireBlob, account: accountKey(for: profileID))
        return cert
    }

    package func save(_ certificate: DeviceKeyCertificate, for profileID: String) throws {
        try secrets.write(certificate.wireBlob, account: accountKey(for: profileID))
    }

    package func clear(for profileID: String) throws {
        try secrets.removeSecret(account: accountKey(for: profileID))
    }

    /// Clears every profile-scoped certificate slot.
    package func clearAll(profileIDs: [String]) {
        for id in profileIDs {
            try? clear(for: id)
        }
    }
}
