import Foundation
import Synchronization

import HeelerCore
import HeelerExtensionCore

/// SecretStore stand-in for tests that must not touch the real Keychain.
package final class InMemorySecretStore: SecretStore {
    private let secrets = Mutex<[String: Data]>([:])

    package init() {}

    package func read(account: String) throws -> Data? {
        secrets.withLock { $0[account] }
    }

    package func readAll() throws -> [String: Data] {
        secrets.withLock { $0 }
    }

    package func write(_ secret: Data, account: String) throws {
        secrets.withLock { $0[account] = secret }
    }

    package func removeSecret(account: String) throws {
        secrets.withLock { $0[account] = nil }
    }
}
