import Foundation

/// Stores an optional OpenSSH user certificate bound to `DeviceKeyStore`'s
/// Ed25519 key. Stored in Keychain alongside the key and cleared if the key is
/// replaced.
struct DeviceKeyCertificateStore: Sendable {
    private let secrets: any SecretStore
    private let account: String

    init(
        secrets: any SecretStore = KeychainSecretStore(service: "dev.bybee.heeler.ssh"),
        account: String = "device-ed25519-certificate"
    ) {
        self.secrets = secrets
        self.account = account
    }

    func load(matching deviceKey: DeviceKey) throws -> DeviceKeyCertificate? {
        guard let stored = try secrets.read(account: account), !stored.isEmpty else {
            return nil
        }
        return try? DeviceKeyCertificate(wireBlob: stored, matching: deviceKey)
    }

    func save(openSSHLine: String, matching deviceKey: DeviceKey) throws -> DeviceKeyCertificate {
        let cert = try DeviceKeyCertificate(openSSHLine: openSSHLine, matching: deviceKey)
        try secrets.write(cert.wireBlob, account: account)
        return cert
    }

    func clear() throws {
        try secrets.removeSecret(account: account)
    }
}
