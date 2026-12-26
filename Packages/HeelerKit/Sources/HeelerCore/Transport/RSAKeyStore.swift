import Foundation
import Synchronization
import HeelerExtensionCore

package enum RSAKeyStoreError: Error, Equatable {
    case storedKeyCorrupt
}

package struct RSAKeyStore: Sendable {
    private struct CacheKey: Hashable, Sendable {
        let service: String
        let accessGroup: String?
        let account: String
    }

    private static let lock = NSLock()
    private static let cache = Mutex<[CacheKey: RSAKey]>([:])

    private let secrets: any SecretStore
    private let account: String

    package init(
        secrets: any SecretStore = KeychainSecretStore(service: "dev.bybee.heeler.ssh"),
        account: String = "rsa-private-key"
    ) {
        self.secrets = secrets
        self.account = account
    }

    private var cacheKey: CacheKey? {
        guard let keychain = secrets as? KeychainSecretStore else { return nil }
        return CacheKey(service: keychain.service, accessGroup: keychain.accessGroup, account: account)
    }

    package func loadOrCreate() throws -> RSAKey {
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
            let key = try RSAKey.generate()
            try secrets.write(key.privateKeyDER, account: account)
            if let cacheKey {
                Self.cache.withLock { $0[cacheKey] = key }
            }
            return key
        }
    }

    package func replaceStoredKey() throws -> RSAKey {
        try Self.lock.withLock {
            let key = try RSAKey.generate()
            try secrets.write(key.privateKeyDER, account: account)
            if let cacheKey {
                Self.cache.withLock { $0[cacheKey] = key }
            }
            return key
        }
    }

    package func hasStoredKey() -> Bool {
        if let key = cacheKey, Self.cache.withLock({ $0[key] }) != nil {
            return true
        }
        guard let stored = (try? secrets.read(account: account)) ?? nil else {
            return false
        }
        return (try? RSAKey(privateKeyDER: stored)) != nil
    }

    package static func clearCache() {
        cache.withLock { $0.removeAll() }
    }

    private static func parseKey(_ stored: Data) throws -> RSAKey {
        guard let key = try? RSAKey(privateKeyDER: stored) else {
            throw RSAKeyStoreError.storedKeyCorrupt
        }
        return key
    }
}
