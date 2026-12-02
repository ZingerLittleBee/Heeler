import Foundation

enum HostCredentialsError: Error, Equatable {
    /// The Host authenticates by password but none is stored.
    case passwordNotSet
    /// A Device Key certificate is stored, and its validity window has ended.
    /// Connecting fails explicitly rather than silently falling back to the raw key.
    case deviceCertificateExpired(expiredAt: Date)
    /// A Device Key certificate is stored, and its validity window has not started yet.
    case deviceCertificateNotYetValid(validAfter: Date)
}

/// Resolves a Host's `SSHCredentials`: the device key (generated on first
/// use, paired with its OpenSSH user certificate if one is stored), the RSA
/// identity, or the Keychain-stored password. Secrets stay inside the stores;
/// this type only hands them onward to the transport.
struct HostCredentialsProvider: Sendable {
    private let deviceKeys: DeviceKeyStore
    private let deviceCertificates: DeviceKeyCertificateStore
    private let rsaKeys: RSAKeyStore
    private let secrets: any SecretStore
    private let now: @Sendable () -> Date

    init(
        deviceKeys: DeviceKeyStore = DeviceKeyStore(),
        deviceCertificates: DeviceKeyCertificateStore? = nil,
        rsaKeys: RSAKeyStore = RSAKeyStore(),
        secrets: any SecretStore = KeychainSecretStore(service: "dev.bybee.heeler.ssh"),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.deviceKeys = deviceKeys
        self.deviceCertificates = deviceCertificates ?? DeviceKeyCertificateStore(secrets: secrets)
        self.rsaKeys = rsaKeys
        self.secrets = secrets
        self.now = now
    }

    func credentials(for host: Host) throws -> SSHCredentials {
        switch host.authMethod {
        case .deviceKey:
            let key = try deviceKeys.loadOrCreate()
            if let cert = try deviceCertificates.load(matching: key) {
                switch cert.validity(at: now()) {
                case .valid:
                    return .ed25519Certificate(key.privateKey, cert.wireBlob)
                case .expired(let expiredAt):
                    throw HostCredentialsError.deviceCertificateExpired(expiredAt: expiredAt)
                case .notYetValid(let validAfter):
                    throw HostCredentialsError.deviceCertificateNotYetValid(validAfter: validAfter)
                }
            }
            return .ed25519(key.privateKey)
        case .rsaKey:
            return .rsaSHA512(try rsaKeys.loadOrCreate())
        case .password:
            guard
                let data = try secrets.read(account: HostStore.passwordAccount(for: host.id)),
                !data.isEmpty
            else {
                throw HostCredentialsError.passwordNotSet
            }
            return .password(String(decoding: data, as: UTF8.self))
        }
    }

    /// As `credentials(for:)`, for a Host still being added: a password typed
    /// and not yet stored is the one it authenticates with.
    func credentials(for host: Host, typedPassword: String?) throws -> SSHCredentials {
        if host.authMethod == .password, let typedPassword, !typedPassword.isEmpty {
            return .password(typedPassword)
        }
        return try credentials(for: host)
    }

    /// The device public key material shown during Host setup.
    func deviceKey() throws -> DeviceKey {
        try deviceKeys.loadOrCreate()
    }

    /// The RSA public key material registered with one or more Hosts.
    func rsaKey() throws -> RSAKey {
        try rsaKeys.loadOrCreate()
    }

    /// User-approved recovery for a corrupt RSA key.
    func replaceRSAKey() throws -> RSAKey {
        try rsaKeys.replaceStoredKey()
    }

    /// User-approved recovery for a corrupt device key. Callers must explain
    /// that every device-key Host will need the replacement public key.
    func replaceDeviceKey() throws -> DeviceKey {
        try? deviceCertificates.clear()
        return try deviceKeys.replaceStoredKey()
    }

    /// The optional OpenSSH user certificate currently bound to the Device Key.
    func deviceCertificate() throws -> DeviceKeyCertificate? {
        let key = try deviceKeys.loadOrCreate()
        return try deviceCertificates.load(matching: key)
    }

    /// Parses and stores an OpenSSH user certificate bound to the Device Key.
    func saveDeviceCertificate(openSSHLine: String) throws -> DeviceKeyCertificate {
        let key = try deviceKeys.loadOrCreate()
        return try deviceCertificates.save(openSSHLine: openSSHLine, matching: key)
    }

    /// Removes any stored OpenSSH user certificate, returning Device Key Hosts
    /// to raw public-key authentication.
    func clearDeviceCertificate() throws {
        try deviceCertificates.clear()
    }
}
