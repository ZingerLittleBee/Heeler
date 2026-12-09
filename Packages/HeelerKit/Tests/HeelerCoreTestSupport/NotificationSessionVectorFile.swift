import Foundation

import HeelerCore
import HeelerExtensionCore

/// The shared notification session v1 vectors from `plugin/test-vectors/`,
/// the single source of truth for how a registration entry's `session`
/// field is derived and delivered (#412). The plugin derives a hook's session
/// from `HERDR_SOCKET_PATH` and delivers entries by it; this app writes the
/// field from the Host's session. The JSON file is bundled into the test
/// target as a resource so both suites exercise the same cases.
package struct NotificationSessionVectorFile: Decodable, Sendable {
    package let names: [Name]
    package let derivation: [Derivation]
    package let delivery: [Delivery]

    /// One herdr session name and whether herdr and the app accept it.
    package struct Name: Decodable, Sendable, CustomStringConvertible {
        package let name: String
        package let valid: Bool
        package var description: String { name.debugDescription }
    }

    /// A hook's `HERDR_SOCKET_PATH` (nil: unset) and the session it derives:
    /// "" for the default session, the name for a named one, nil for an
    /// unknown shape.
    package struct Derivation: Decodable, Sendable, CustomStringConvertible {
        package let name: String
        package let socketPath: String?
        package let session: String?
        package var description: String { name }
    }

    /// Registration entries (only their `session` field) and the indexes a
    /// hook in `ownSession` (nil: unknown) delivers to.
    package struct Delivery: Decodable, Sendable, CustomStringConvertible {
        package let name: String
        package let ownSession: String?
        package let entries: [JSONValue]
        package let delivered: [Int]
        package var description: String { name }
    }

    package static let shared: NotificationSessionVectorFile = {
        guard
            let url = HeelerCoreTestResources.testVectorURL(
                named: "notification-session-v1", in: Bundle(for: BundleLocator.self))
        else {
            fatalError("notification-session-v1.json is missing from the test bundle")
        }
        do {
            return try JSONDecoder().decode(
                NotificationSessionVectorFile.self, from: Data(contentsOf: url))
        } catch {
            fatalError("shared notification session vectors failed to load: \(error)")
        }
    }()

    private final class BundleLocator {}
}
