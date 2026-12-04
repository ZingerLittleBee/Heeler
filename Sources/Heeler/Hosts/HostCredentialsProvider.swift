import Foundation

enum HostCredentialsError: Error, Equatable {
    /// The Host authenticates by password but none is stored.
    case passwordNotSet
    /// A Device Key certificate is stored, and its validity window has ended.
    /// Connecting fails explicitly rather than silently falling back to the raw key.
    case deviceCertificateExpired(expiredAt: Date, profileName: String? = nil)
    /// A Device Key certificate is stored, and its validity window has not started yet.
    case deviceCertificateNotYetValid(validAfter: Date, profileName: String? = nil)
    /// The Host is explicitly assigned to a Certificate Profile, but no certificate has been issued/pasted yet.
    case deviceCertificateMissing(profileID: String, profileName: String? = nil)
    /// The stored certificate for the assigned Certificate Profile is corrupt or does not match the current Device Key.
    case deviceCertificateCorrupt(profileID: String, profileName: String? = nil)
}

/// Resolves a Host's `SSHCredentials`: the device key (paired with an OpenSSH
/// user certificate when explicitly assigned to a Certificate Profile or stored
/// in the legacy unscoped slot), the RSA identity, or the Keychain-stored
/// password. Secrets stay inside the stores; this type only hands them onward
/// to the transport.
struct HostCredentialsProvider: Sendable {
    private let deviceKeys: DeviceKeyStore
    private let deviceCertificates: DeviceKeyCertificateStore
    private let rsaKeys: RSAKeyStore
    private let secrets: any SecretStore
    private let now: @Sendable () -> Date
    private let allProfileIDsLookup: @Sendable () -> [String]
    private let profileNameLookup: @Sendable (String) -> String?

    init(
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

    func credentials(for host: Host) throws -> SSHCredentials {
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
            // No profile assigned: check legacy unscoped certificate slot (failing closed on corrupt bytes),
            // otherwise authenticate with the standard Device Key.
            switch try deviceCertificates.loadStrict(for: nil, matching: key) {
            case .valid(let legacyCert):
                return try validatedCertificateCredential(legacyCert, key: key)
            case .corrupt:
                throw HostCredentialsError.deviceCertificateCorrupt(profileID: "", profileName: nil)
            case .missing:
                return .ed25519(key.privateKey)
            }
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

    /// User-approved recovery for a corrupt Device Key. Replaces the key first, then clears
    /// all certificates bound to the previous Device Key across every profile and the legacy slot.
    func replaceDeviceKey() throws -> DeviceKey {
        let replacement = try deviceKeys.replaceStoredKey()
        deviceCertificates.clearAll(profileIDs: allProfileIDsLookup())
        return replacement
    }

    /// The optional OpenSSH user certificate currently bound to the Device Key for `profileID`
    /// (or the legacy unscoped slot when `profileID == nil`).
    func deviceCertificate(for profileID: String? = nil) throws -> DeviceKeyCertificate? {
        let key = try deviceKeys.loadOrCreate()
        return try deviceCertificates.load(for: profileID, matching: key)
    }

    /// Strict load status (`.valid`, `.missing`, `.corrupt`) for a profile's stored certificate.
    func deviceCertificateStatus(for profileID: String? = nil) throws -> DeviceKeyCertificateStore.LoadResult {
        let key = try deviceKeys.loadOrCreate()
        return try deviceCertificates.loadStrict(for: profileID, matching: key)
    }

    /// Parses and stores an OpenSSH user certificate bound to the Device Key.
    func saveDeviceCertificate(
        openSSHLine: String,
        for profileID: String? = nil
    ) throws -> DeviceKeyCertificate {
        let key = try deviceKeys.loadOrCreate()
        return try deviceCertificates.save(openSSHLine: openSSHLine, for: profileID, matching: key)
    }

    /// Stores an already-validated OpenSSH user certificate bound to the Device Key.
    func saveDeviceCertificate(
        _ certificate: DeviceKeyCertificate,
        for profileID: String? = nil
    ) throws {
        try deviceCertificates.save(certificate, for: profileID)
    }

    /// Removes any stored OpenSSH user certificate for `profileID`.
    func clearDeviceCertificate(for profileID: String? = nil) throws {
        try deviceCertificates.clear(for: profileID)
    }
}
