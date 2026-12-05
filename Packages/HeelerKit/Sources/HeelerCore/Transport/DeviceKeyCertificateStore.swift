import Foundation

/// Stores optional OpenSSH user certificates bound to `DeviceKeyStore`'s
/// Ed25519 key in Keychain, isolated per `SSHCertificateProfile.id` (with
/// unscoped `profileID == nil` reserved for single-certificate legacy usage).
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

    private func accountKey(for profileID: String?) -> String {
        guard let profileID, !profileID.isEmpty else {
            return baseAccount
        }
        return "\(baseAccount).\(profileID)"
    }

    /// Loads and validates a stored certificate without silently swallowing corruption.
    package func loadStrict(for profileID: String? = nil, matching deviceKey: DeviceKey) throws -> LoadResult {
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

    /// Convenience loader for UI display and legacy single-certificate callers.
    package func load(for profileID: String? = nil, matching deviceKey: DeviceKey) throws -> DeviceKeyCertificate? {
        switch try loadStrict(for: profileID, matching: deviceKey) {
        case .valid(let cert):
            return cert
        case .missing, .corrupt:
            return nil
        }
    }

    package func save(
        openSSHLine: String,
        for profileID: String? = nil,
        matching deviceKey: DeviceKey
    ) throws -> DeviceKeyCertificate {
        let cert = try DeviceKeyCertificate(openSSHLine: openSSHLine, matching: deviceKey)
        try secrets.write(cert.wireBlob, account: accountKey(for: profileID))
        return cert
    }

    package func save(_ certificate: DeviceKeyCertificate, for profileID: String? = nil) throws {
        try secrets.write(certificate.wireBlob, account: accountKey(for: profileID))
    }

    package func clear(for profileID: String? = nil) throws {
        try secrets.removeSecret(account: accountKey(for: profileID))
    }

    /// Clears both the legacy unscoped certificate slot and every profile-scoped slot.
    package func clearAll(profileIDs: [String]) {
        try? clear(for: nil)
        for id in profileIDs {
            try? clear(for: id)
        }
    }
}
