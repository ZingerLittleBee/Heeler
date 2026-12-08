import Foundation

/// TOFU persistence: fingerprints are keyed by endpoint and SSH key
/// algorithm, matching OpenSSH's ability to trust more than one host-key
/// algorithm for the same machine. Not a secret: it guards against future
/// impostors, it does not authenticate us.
package protocol KnownHostsStore: Sendable {
    func fingerprints(host: String, port: Int) async -> [HostKeyFingerprint]
    func fingerprintsSync(host: String, port: Int) -> [HostKeyFingerprint]?
    func fingerprint(host: String, port: Int, algorithm: String) async -> HostKeyFingerprint?
    func fingerprint(host: String, port: Int) async -> HostKeyFingerprint?
    func setFingerprint(_ fingerprint: HostKeyFingerprint, host: String, port: Int) async
    /// Forgets the keys trusted for a catalog Host (`HostKeyTrust.host`), never
    /// an endpoint's, which another Host's Jump Host may share.
    func forgetHost(_ id: UUID) async
    /// Makes `fingerprints` the only keys trusted for a catalog Host, in one
    /// step: no connection meets the Host with no key, or with a retired one
    /// beside the new.
    func replaceTrust(ofHost id: UUID, with fingerprints: [HostKeyFingerprint]) async
    func replaceTrust(host: String, port: Int, with fingerprints: [HostKeyFingerprint]) async
}

package extension KnownHostsStore {
    func fingerprintsSync(host: String, port: Int) -> [HostKeyFingerprint]? { nil }
    func fingerprint(host: String, port: Int) async -> HostKeyFingerprint? {
        await fingerprints(host: host, port: port).first
    }

    func replaceTrust(host: String, port: Int, with fingerprints: [HostKeyFingerprint]) async {
        for fingerprint in fingerprints {
            await setFingerprint(fingerprint, host: host, port: port)
        }
    }
}

/// Volatile store for tests and previews.
package actor InMemoryKnownHostsStore: KnownHostsStore {
    private var storedFingerprints: [String: HostKeyFingerprint] = [:]

    package init() {}

    package func fingerprints(host: String, port: Int) -> [HostKeyFingerprint] {
        let prefix = Self.algorithmKeyPrefix(host: host, port: port)
        return storedFingerprints
            .filter { $0.key.hasPrefix(prefix) }
            .map(\.value)
    }

    package func fingerprint(host: String, port: Int, algorithm: String) -> HostKeyFingerprint? {
        storedFingerprints[Self.algorithmKey(host: host, port: port, algorithm: algorithm)]
            ?? storedFingerprints[
                Self.algorithmKey(
                    host: host, port: port, algorithm: HostKeyFingerprint.unknownAlgorithm)]
    }

    package func setFingerprint(_ fingerprint: HostKeyFingerprint, host: String, port: Int) {
        if fingerprint.algorithm != HostKeyFingerprint.unknownAlgorithm {
            storedFingerprints[
                Self.algorithmKey(
                    host: host, port: port, algorithm: HostKeyFingerprint.unknownAlgorithm)] = nil
        }
        storedFingerprints[
            Self.algorithmKey(host: host, port: port, algorithm: fingerprint.algorithm)] =
            fingerprint
    }

    package func forgetHost(_ id: UUID) {
        let key = HostKeyTrust.hostKey(id)
        let prefix = Self.algorithmKeyPrefix(host: key.host, port: key.port)
        storedFingerprints = storedFingerprints.filter { !$0.key.hasPrefix(prefix) }
    }

    package func replaceTrust(ofHost id: UUID, with fingerprints: [HostKeyFingerprint]) {
        let key = HostKeyTrust.hostKey(id)
        replaceTrust(host: key.host, port: key.port, with: fingerprints)
    }

    package func replaceTrust(host: String, port: Int, with fingerprints: [HostKeyFingerprint]) {
        let prefix = Self.algorithmKeyPrefix(host: host, port: port)
        storedFingerprints = storedFingerprints.filter { !$0.key.hasPrefix(prefix) }
        for fingerprint in fingerprints {
            setFingerprint(fingerprint, host: host, port: port)
        }
    }

    package static func endpointKey(host: String, port: Int) -> String {
        "\(host):\(port)"
    }

    package static func algorithmKeyPrefix(host: String, port: Int) -> String {
        let endpoint = endpointKey(host: host, port: port)
        return "v2|\(endpoint.utf8.count)|\(endpoint)|"
    }

    package static func algorithmKey(host: String, port: Int, algorithm: String) -> String {
        algorithmKeyPrefix(host: host, port: port) + algorithm
    }
}

/// The app's persistent store. Production uses one shared actor so concurrent
/// first connects cannot lose each other's read-modify-write updates.
package actor UserDefaultsKnownHostsStore: KnownHostsStore {
    package static let shared = UserDefaultsKnownHostsStore()
    private static let defaultsKey = "knownHostFingerprints"
    private nonisolated(unsafe) let defaults: UserDefaults

    package init() {
        defaults = .standard
    }

    package init?(suiteName: String) {
        guard let defaults = UserDefaults(suiteName: suiteName) else { return nil }
        self.defaults = defaults
    }

    package init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    package nonisolated func fingerprintsSync(host: String, port: Int) -> [HostKeyFingerprint]? {
        let stored = storedValues()
        let prefix = InMemoryKnownHostsStore.algorithmKeyPrefix(host: host, port: port)
        var fingerprints = stored.compactMap { key, base64 -> HostKeyFingerprint? in
            guard key.hasPrefix(prefix), let digest = Data(base64Encoded: base64) else {
                return nil
            }
            let algorithm = String(key.dropFirst(prefix.count))
            return HostKeyFingerprint(digest: digest, algorithm: algorithm)
        }
        if let legacy = legacyFingerprint(in: stored, host: host, port: port) {
            fingerprints.append(legacy)
        }
        return fingerprints
    }

    package func fingerprints(host: String, port: Int) -> [HostKeyFingerprint] {
        fingerprintsSync(host: host, port: port) ?? []
    }

    package func fingerprint(host: String, port: Int, algorithm: String) -> HostKeyFingerprint? {
        let stored = storedValues()
        let key = InMemoryKnownHostsStore.algorithmKey(
            host: host, port: port, algorithm: algorithm)
        if let base64 = stored[key], let digest = Data(base64Encoded: base64) {
            return HostKeyFingerprint(digest: digest, algorithm: algorithm)
        }
        return legacyFingerprint(in: stored, host: host, port: port)
    }

    package func setFingerprint(_ fingerprint: HostKeyFingerprint, host: String, port: Int) {
        var stored = storedValues()
        if fingerprint.algorithm != HostKeyFingerprint.unknownAlgorithm {
            stored[InMemoryKnownHostsStore.endpointKey(host: host, port: port)] = nil
        }
        stored[
            InMemoryKnownHostsStore.algorithmKey(
                host: host, port: port, algorithm: fingerprint.algorithm)] =
                fingerprint.digest.base64EncodedString()
        defaults.set(stored, forKey: Self.defaultsKey)
    }

    package func forgetHost(_ id: UUID) {
        let key = HostKeyTrust.hostKey(id)
        let prefix = InMemoryKnownHostsStore.algorithmKeyPrefix(host: key.host, port: key.port)
        let stored = storedValues()
        let kept = stored.filter { !$0.key.hasPrefix(prefix) }
        guard kept.count != stored.count else { return }
        if kept.isEmpty {
            defaults.removeObject(forKey: Self.defaultsKey)
        } else {
            defaults.set(kept, forKey: Self.defaultsKey)
        }
    }

    package func replaceTrust(ofHost id: UUID, with fingerprints: [HostKeyFingerprint]) {
        let key = HostKeyTrust.hostKey(id)
        replaceTrust(host: key.host, port: key.port, with: fingerprints)
    }

    package func replaceTrust(host: String, port: Int, with fingerprints: [HostKeyFingerprint]) {
        let prefix = InMemoryKnownHostsStore.algorithmKeyPrefix(host: host, port: port)
        var stored = storedValues().filter { !$0.key.hasPrefix(prefix) }
        stored[InMemoryKnownHostsStore.endpointKey(host: host, port: port)] = nil
        for fingerprint in fingerprints {
            stored[
                InMemoryKnownHostsStore.algorithmKey(
                    host: host, port: port, algorithm: fingerprint.algorithm)] =
                fingerprint.digest.base64EncodedString()
        }
        if stored.isEmpty {
            defaults.removeObject(forKey: Self.defaultsKey)
        } else {
            defaults.set(stored, forKey: Self.defaultsKey)
        }
    }

    nonisolated private func storedValues() -> [String: String] {
        defaults.dictionary(forKey: Self.defaultsKey) as? [String: String] ?? [:]
    }

    nonisolated private func legacyFingerprint(
        in stored: [String: String], host: String, port: Int
    ) -> HostKeyFingerprint? {
        guard
            let base64 = stored[InMemoryKnownHostsStore.endpointKey(host: host, port: port)],
            let digest = Data(base64Encoded: base64)
        else { return nil }
        return HostKeyFingerprint(digest: digest)
    }
}
