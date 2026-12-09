import Foundation

/// The shared Pairing Code vectors from `plugin/test-vectors/`, the single
/// source of truth for the envelope across the Node plugin and this app
/// (ADR 0007). The JSON files are bundled into the test target as resources
/// so the Swift tests exercise exactly the same cases as the Node tests;
/// the v2 file (ADR 0023) is consumed by the Swift tests only, and the v3 file
/// (ADR 0057) by this decoder and the Node encoder.
package struct PairingCodeVectorFile: Decodable, Sendable {
    package let valid: [Valid]
    package let invalid: [Invalid]

    package struct Valid: Decodable, Sendable, CustomStringConvertible {
        package let name: String
        package let code: String
        package let payload: Payload
        package var description: String { name }
    }

    package struct Payload: Decodable, Sendable {
        package let addresses: [String]
        package let port: Int
        package let username: String
        package let hostKeyFingerprint: String
        /// Raw 32-byte Bootstrap Key seed as unpadded base64url (wire encoding).
        package let bootstrapSeed: String?
        package let expiresAt: Int?
        /// The Herdr Endpoint's socket (`sock`); absent when the code must
        /// decode without an endpoint.
        package let socketPath: String?
        /// The Herdr Endpoint's launcher (`herdr`), present with `socketPath`.
        package let herdrPath: String?
    }

    package struct Invalid: Decodable, Sendable, CustomStringConvertible {
        package let name: String
        package let code: String
        /// The expected error identifier, e.g. "bad_prefix".
        package let error: String
        package var description: String { name }
    }

    /// `pairing-code-v1.json`, shared with the Node plugin tests.
    package static let shared: PairingCodeVectorFile = load("pairing-code-v1")
    /// `pairing-code-v2.json`: version 2 codes, which only the app decodes.
    package static let v2: PairingCodeVectorFile = load("pairing-code-v2")
    /// `pairing-code-v3.json`: machine codes, which `heeler-pair` shows.
    package static let v3: PairingCodeVectorFile = load("pairing-code-v3")

    private static func load(_ resource: String) -> PairingCodeVectorFile {
        guard
            let url = HeelerCoreTestResources.testVectorURL(
                named: resource, in: Bundle(for: BundleLocator.self))
        else {
            fatalError("\(resource).json is missing from the test bundle")
        }
        do {
            return try JSONDecoder().decode(PairingCodeVectorFile.self, from: Data(contentsOf: url))
        } catch {
            fatalError("shared pairing vectors \(resource).json failed to load: \(error)")
        }
    }

    private final class BundleLocator {}
}
