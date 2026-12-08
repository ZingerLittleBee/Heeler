import Foundation
import HeelerExtensionCore
import HeelerCore

/// Resolves a Host's `SSHCredentials`: the device key (paired with an OpenSSH
/// user certificate when assigned to a Certificate Profile), the RSA identity,
/// or the Keychain-stored password. Secrets stay inside the stores; this type only hands them onward
/// to the transport.
package struct HostCredentialsProvider: Sendable {
    private let deviceKeys: DeviceKeyStore
    private let deviceCertificates: DeviceKeyCertificateStore
    private let rsaKeys: RSAKeyStore
    private let secrets: any SecretStore
    private let now: @Sendable () -> Date
    private let allProfileIDsLookup: @Sendable () -> [String]
    private let profileNameLookup: @Sendable (String) -> String?

    package init(
        deviceKeys: DeviceKeyStore = DeviceKeyStore(),
        deviceCertificates: DeviceKeyCertificateStore? = nil,
        rsaKeys: RSAKeyStore = RSAKeyStore(),
        secrets: any SecretStore = KeychainSecretStore(service: "dev.bybee.heeler.ssh"),
        now: @escaping @Sendable () -> Date = Date.init,
        allProfileIDsLookup: @escaping @Sendable () -> [String] = {
            SSHCertificateProfileStore.readAllProfileIDs()
        },
        profileNameLookup: @escaping @Sendable (String) -> String? = {
            SSHCertificateProfileStore.readProfileDisplayName(for: $0)
        }
    ) {
        self.deviceKeys = deviceKeys
        self.deviceCertificates = deviceCertificates ?? DeviceKeyCertificateStore(secrets: secrets)
        self.rsaKeys = rsaKeys
        self.secrets = secrets
        self.now = now
        self.allProfileIDsLookup = allProfileIDsLookup
        self.profileNameLookup = profileNameLookup
    }

    package func credentials(for host: Host) throws -> SSHCredentials {
        switch host.authMethod {
        case .deviceKey:
            let key = try deviceKeys.loadOrCreate()
            if let assignedProfileID = host.certificateProfileID, !assignedProfileID.isEmpty {
                let profileName = profileNameLookup(assignedProfileID)
                switch try deviceCertificates.loadStrict(for: assignedProfileID, matching: key) {
                case .valid(let cert):
                    return try validatedCertificateCredential(cert, key: key, profileName: profileName)
                case .missing:
                    throw HostCredentialsError.deviceCertificateMissing(
                        profileID: assignedProfileID, profileName: profileName)
                case .corrupt:
                    throw HostCredentialsError.deviceCertificateCorrupt(
                        profileID: assignedProfileID, profileName: profileName)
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

    private func validatedCertificateCredential(
        _ cert: DeviceKeyCertificate,
        key: DeviceKey,
        profileName: String? = nil
    ) throws -> SSHCredentials {
        switch cert.validity(at: now()) {
        case .valid:
            return .ed25519Certificate(key.privateKey, cert.wireBlob)
        case .expired(let expiredAt):
            throw HostCredentialsError.deviceCertificateExpired(expiredAt: expiredAt, profileName: profileName)
        case .notYetValid(let validAfter):
            throw HostCredentialsError.deviceCertificateNotYetValid(validAfter: validAfter, profileName: profileName)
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

    /// User-approved recovery for a corrupt Device Key. Replaces the key first, then clears
    /// every profile's certificate bound to the previous Device Key.
    package func replaceDeviceKey() throws -> DeviceKey {
        let replacement = try deviceKeys.replaceStoredKey()
        deviceCertificates.clearAll(profileIDs: allProfileIDsLookup())
        return replacement
    }

    /// Strict load status (`.valid`, `.missing`, `.corrupt`) for a profile's stored certificate.
    package func deviceCertificateStatus(for profileID: String) throws -> DeviceKeyCertificateStore.LoadResult {
        let key = try deviceKeys.loadOrCreate()
        return try deviceCertificates.loadStrict(for: profileID, matching: key)
    }

    /// Parses and stores an OpenSSH user certificate bound to the Device Key.
    package func saveDeviceCertificate(
        openSSHLine: String,
        for profileID: String
    ) throws -> DeviceKeyCertificate {
        let key = try deviceKeys.loadOrCreate()
        return try deviceCertificates.save(openSSHLine: openSSHLine, for: profileID, matching: key)
    }

    /// Stores an already-validated OpenSSH user certificate bound to the Device Key.
    package func saveDeviceCertificate(
        _ certificate: DeviceKeyCertificate,
        for profileID: String
    ) throws {
        try deviceCertificates.save(certificate, for: profileID)
    }

    /// Removes the stored OpenSSH user certificate for `profileID`, keeping the profile itself.
    package func clearDeviceCertificate(for profileID: String) throws {
        try deviceCertificates.clear(for: profileID)
    }
}
