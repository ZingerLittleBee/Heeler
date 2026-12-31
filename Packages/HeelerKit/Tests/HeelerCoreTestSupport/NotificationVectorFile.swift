import Foundation

/// The shared notification envelope v1 vectors from `plugin/test-vectors/`,
/// the single source of truth for the encrypted Agent Notification payload
/// across the Node plugin and this app (ADR 0008). The JSON file is bundled
/// into the test target as a resource so the Swift tests exercise exactly the
/// same cases as the Node tests: the plugin proves the encrypt direction,
/// these tests prove the decrypt direction.
///
/// `payload.paneId` values that stand in for a herdr address use the observed
/// alphanumeric `w…:p…` family (uppercase included). Production code still
/// treats pane ids as opaque strings; these fixtures do not define a grammar.
package struct NotificationVectorFile: Decodable, Sendable {
    package let valid: [Valid]
    package let invalid: [Invalid]

    package struct Valid: Decodable, Sendable, CustomStringConvertible {
        package let name: String
        /// Raw 32-byte Notification Key as unpadded base64url.
        package let key: String
        /// The key id both ends must derive from `key`.
        package let keyId: String
        /// The exact envelope wire string.
        package let envelope: String
        package let payload: Payload
        package var description: String { name }
    }

    package struct Payload: Decodable, Sendable {
        package let paneId: String
        package let agentKind: String
        package let status: String
        package let timestamp: Int
        /// The optional display fields; absent from vectors predating them.
        package let project: String?
        package let title: String?
        package let tab: String?
        package let directory: String?
        package let approval: Bool?
    }

    package struct Invalid: Decodable, Sendable, CustomStringConvertible {
        package let name: String
        /// The key to attempt decryption with (deliberately wrong for the
        /// wrong-key case).
        package let key: String
        package let envelope: String
        /// The expected error identifier, e.g. "decrypt_failed".
        package let error: String
        package var description: String { name }
    }

    package static let shared: NotificationVectorFile = {
        guard
            let url = HeelerCoreTestResources.testVectorURL(
                named: "notification-payload-v1", in: Bundle(for: BundleLocator.self))
        else {
            fatalError("notification-payload-v1.json is missing from the test bundle")
        }
        do {
            return try JSONDecoder().decode(
                NotificationVectorFile.self, from: Data(contentsOf: url))
        } catch {
            fatalError("shared notification vectors failed to load: \(error)")
        }
    }()

    private final class BundleLocator {}
}
