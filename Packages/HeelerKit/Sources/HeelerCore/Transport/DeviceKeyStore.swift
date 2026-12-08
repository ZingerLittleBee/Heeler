import CryptoKit
import Foundation
import Synchronization
import HeelerExtensionCore

package enum DeviceKeyStoreError: Error, Equatable {
    case storedKeyCorrupt
}

package struct DeviceKeyStore: Sendable {
    private struct CacheKey: Hashable, Sendable {
        let service: String
        let accessGroup: String?
        let account: String
    }

    private static let lock = NSLock()
    private static let cache = Mutex<[CacheKey: DeviceKey]>([:])

    private let secrets: any SecretStore
    private let account: String

    package init(
        secrets: any SecretStore = KeychainSecretStore(service: "dev.bybee.heeler.ssh"),
        account: String = "device-ed25519-private-key"
    ) {
        self.secrets = secrets
        self.account = account
    }

    private var cacheKey: CacheKey? {
        guard let keychain = secrets as? KeychainSecretStore else { return nil }
        return CacheKey(service: keychain.service, accessGroup: keychain.accessGroup, account: account)
    }

    package func loadOrCreate() throws -> DeviceKey {
        if let key = cacheKey, let cached = Self.cache.withLock({ $0[key] }) {
            return cached
        }
        if let stored = try secrets.read(account: account) {
            let parsed = try Self.parseKey(stored)
            if let key = cacheKey {
                Self.cache.withLock { $0[key] = parsed }
            }
            return parsed
        }
        return try Self.lock.withLock {
            if let key = cacheKey, let cached = Self.cache.withLock({ $0[key] }) {
                return cached
            }
            if let stored = try secrets.read(account: account) {
                let parsed = try Self.parseKey(stored)
                if let key = cacheKey {
                    Self.cache.withLock { $0[key] = parsed }
                }
                return parsed
            }
            let key = Curve25519.Signing.PrivateKey()
            try secrets.write(key.rawRepresentation, account: account)
            let created = DeviceKey(privateKey: key)
            if let cacheKey {
                Self.cache.withLock { $0[cacheKey] = created }
            }
            return created
        }
    }

    package func replaceStoredKey() throws -> DeviceKey {
        try Self.lock.withLock {
            let key = Curve25519.Signing.PrivateKey()
            try secrets.write(key.rawRepresentation, account: account)
            let created = DeviceKey(privateKey: key)
            if let cacheKey {
                Self.cache.withLock { $0[cacheKey] = created }
            }
            return created
        }
    }

    package static func clearCache() {
        cache.withLock { $0.removeAll() }
    }

    private static func parseKey(_ stored: Data) throws -> DeviceKey {
        guard let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: stored) else {
            throw DeviceKeyStoreError.storedKeyCorrupt
        }
        return DeviceKey(privateKey: key)
    }
}
