import Foundation

/// The shared sidebar layout snapshot v1 vectors from `plugin/test-vectors/`,
/// the single source of truth for the plugin-normalized `sidebar.json` across
/// the Node parser and this app. The JSON file is bundled into the test
/// target as a resource so both suites exercise the same cases.
///
/// Each entry carries the plugin's TOML input and its complete expected
/// snapshot. Swift consumes the snapshots through
/// `AgentRowLayoutSnapshot.decode` and does not parse TOML. Invalid entries
/// are rejected TOML, not invalid JSON: their snapshots are the complete
/// default layout/sort plus a diagnostic category.
package struct SidebarLayoutVectorFile: Decodable, Sendable {
    package let valid: [Valid]
    package let invalid: [Invalid]

    package struct Valid: Decodable, Sendable, CustomStringConvertible {
        package let name: String
        /// Plugin input only. Never passed to the Swift snapshot decoder.
        package let toml: String
        package let snapshot: Snapshot
        package var description: String { name }
    }

    package struct Invalid: Decodable, Sendable, CustomStringConvertible {
        package let name: String
        /// The rejected TOML. Swift does not parse it.
        package let toml: String
        /// Expected diagnostic category, e.g. "parse_error".
        package let error: String
        package let snapshot: Snapshot
        package var description: String { name }
    }

    /// Structured snapshot JSON as written to `sidebar.json`. Re-encoded
    /// bytes are what `AgentRowLayoutSnapshot.decode` consumes.
    package struct Snapshot: Codable, Sendable {
        package let v: Int
        package let generatedAt: Int
        package let source: Source
        package let agentPanelSort: String
        package let sidebar: Sidebar
        package let diagnostics: [String]

        package enum CodingKeys: String, CodingKey {
            case v, source, sidebar, diagnostics
            case generatedAt = "generated_at"
            case agentPanelSort = "agent_panel_sort"
        }

        package struct Source: Codable, Sendable {
            package let path: String
            package let found: Bool
            package let mtimeMs: Double?

            package enum CodingKeys: String, CodingKey {
                case path, found
                case mtimeMs = "mtime_ms"
            }
        }

        package struct Sidebar: Codable, Sendable {
            package let agents: Agents
        }

        package struct Agents: Codable, Sendable {
            package let rowGap: Int
            package let rows: [[Token]]
            package let rowsByAgent: [String: [[Token]]]

            package enum CodingKeys: String, CodingKey {
                case rowGap = "row_gap"
                case rows
                case rowsByAgent = "rows_by_agent"
            }
        }

        package struct Token: Codable, Sendable, Equatable {
            package let token: String
            package let fg: String?
            package let bold: Bool?
            package let dim: Bool?
            /// Carried so the re-encoded snapshot the app decodes still holds
            /// herdr's rules, which the app ignores.
            package let rules: [Rule]?
        }

        /// One herdr sidebar rule as the plugin exports it: only the fields
        /// the configuration gave.
        package struct Rule: Codable, Sendable, Equatable {
            package let equals: String?
            package let contains: String?
            package let startsWith: String?
            package let gt: Double?
            package let lt: Double?
            package let ignoreCase: Bool?
            package let fg: String?
            package let bold: Bool?
            package let dim: Bool?
            package let hide: Bool?

            package enum CodingKeys: String, CodingKey {
                case equals, contains, gt, lt, fg, bold, dim, hide
                case startsWith = "starts_with"
                case ignoreCase = "ignore_case"
            }
        }

        package func jsonData() throws -> Data {
            try JSONEncoder().encode(self)
        }
    }

    package static let shared: SidebarLayoutVectorFile = {
        do {
            return try JSONDecoder().decode(SidebarLayoutVectorFile.self, from: fileData())
        } catch {
            fatalError("shared sidebar layout vectors failed to load: \(error)")
        }
    }()

    /// The bundled vector file as the plugin repository holds it.
    package static func fileData() throws -> Data {
        guard
            let url = HeelerCoreTestResources.testVectorURL(
                named: "sidebar-layout-v1", in: Bundle(for: BundleLocator.self))
        else {
            throw CocoaError(
                .fileNoSuchFile, userInfo: [NSFilePathErrorKey: "sidebar-layout-v1.json"])
        }
        return try Data(contentsOf: url)
    }

    private final class BundleLocator {}
}
