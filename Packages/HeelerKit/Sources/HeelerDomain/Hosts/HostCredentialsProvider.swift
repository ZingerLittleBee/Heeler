import Foundation

package enum HostCredentialsError: Error, Equatable {
    /// The Host authenticates by password but none is stored.
    case passwordNotSet
}

/// Resolves a Host's `SSHCredentials`: the device key (generated on first
/// use) or the Keychain-stored password. Secrets stay inside the stores;
/// this type only hands them onward to the transport.
package struct HostCredentialsProvider: Sendable {
    private let deviceKeys: DeviceKeyStore
    private let rsaKeys: RSAKeyStore
    private let secrets: any SecretStore

    package init(
        deviceKeys: DeviceKeyStore = DeviceKeyStore(),
        rsaKeys: RSAKeyStore = RSAKeyStore(),
        secrets: any SecretStore = KeychainSecretStore(service: "dev.bybee.heeler.ssh")
    ) {
        self.deviceKeys = deviceKeys
        self.rsaKeys = rsaKeys
        self.secrets = secrets
    }

    package func credentials(for host: Host) throws -> SSHCredentials {
        switch host.authMethod {
        case .deviceKey:
            return .ed25519(try deviceKeys.loadOrCreate().privateKey)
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
    package func credentials(for host: Host, typedPassword: String?) throws -> SSHCredentials {
        if host.authMethod == .password, let typedPassword, !typedPassword.isEmpty {
            return .password(typedPassword)
        }
        return try credentials(for: host)
    }

    /// The device public key material shown during Host setup.
    package func deviceKey() throws -> DeviceKey {
        try deviceKeys.loadOrCreate()
    }

    /// The RSA public key material registered with one or more Hosts.
    package func rsaKey() throws -> RSAKey {
        try rsaKeys.loadOrCreate()
    }

    /// User-approved recovery for a corrupt RSA key.
    package func replaceRSAKey() throws -> RSAKey {
        try rsaKeys.replaceStoredKey()
    }

    /// User-approved recovery for a corrupt device key. Callers must explain
    /// that every device-key Host will need the replacement public key.
    package func replaceDeviceKey() throws -> DeviceKey {
        try deviceKeys.replaceStoredKey()
    }
}
