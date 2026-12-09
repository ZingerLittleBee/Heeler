import Foundation

import HeelerCore
import HeelerExtensionCore

/// The shared Live Activity content envelope v1 vectors from
/// `plugin/test-vectors/`, the single source of truth for the encrypted
/// per-Host agent details across the Node plugin and this app. The JSON
/// file is bundled into the test target as a resource so both suites
/// exercise the same cases.
///
/// Payloads that stand in for a herdr pane use the observed `w…:p…` family
/// (uppercase included). Pin-order inventory ids such as `w1:p-work` stay
/// deliberately fake: those cases only need distinct opaque strings.
package struct LiveActivityVectorFile: Decodable, Sendable {
    package let valid: [Valid]
    package let invalid: [Invalid]

    package struct Valid: Decodable, Sendable, CustomStringConvertible {
        package let name: String
        package let key: String
        package let keyId: String
        package let envelope: String
        package let payload: Payload
        package let decodeOnly: Bool
        /// Most-recently-pinned first. Present on pin-order vectors.
        package let pinnedPaneIDs: [String]
        /// Full eligible inventory counts when the vector pins the sort rule.
        package let counts: Counts?
        /// Herdr `agent list` shape used to drive the shared sort rule.
        package let inventory: [InventoryAgent]
        package var description: String { name }

        package enum CodingKeys: String, CodingKey {
            case name, key, keyId, envelope, payload, decodeOnly
            case pinnedPaneIDs = "pinned_pane_ids"
            case counts, inventory
        }

        package init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try container.decode(String.self, forKey: .name)
            key = try container.decode(String.self, forKey: .key)
            keyId = try container.decode(String.self, forKey: .keyId)
            envelope = try container.decode(String.self, forKey: .envelope)
            payload = try container.decode(Payload.self, forKey: .payload)
            decodeOnly = try container.decodeIfPresent(Bool.self, forKey: .decodeOnly) ?? false
            pinnedPaneIDs = try container.decodeIfPresent([String].self, forKey: .pinnedPaneIDs) ?? []
            counts = try container.decodeIfPresent(Counts.self, forKey: .counts)
            inventory = try container.decodeIfPresent([InventoryAgent].self, forKey: .inventory) ?? []
        }
    }

    package struct Counts: Decodable, Sendable {
        package let working: Int
        package let blocked: Int
        package let done: Int
    }

    package struct InventoryAgent: Decodable, Sendable {
        package let paneID: String
        package let agentStatus: String
        package let agent: String?
        package let name: String?
        package let displayAgent: String?
        package let terminalTitle: String?
        package let terminalTitleStripped: String?

        package enum CodingKeys: String, CodingKey {
            case paneID = "pane_id"
            case agentStatus = "agent_status"
            case agent, name
            case displayAgent = "display_agent"
            case terminalTitle = "terminal_title"
            case terminalTitleStripped = "terminal_title_stripped"
        }
    }

    package struct Payload: Decodable, Sendable {
        package let host: String
        package let agents: [Agent]
    }

    package struct Agent: Decodable, Sendable {
        package let pane: String
        package let kind: String
        package let name: String?
        package let status: String
        package let title: String?
        package let workspace: String?
        package let rows: [[AgentActivityDetails.Field]]?
    }

    package struct Invalid: Decodable, Sendable, CustomStringConvertible {
        package let name: String
        package let key: String
        package let envelope: String
        package let error: String
        package var description: String { name }
    }

    package static let shared: LiveActivityVectorFile = {
        guard
            let url = HeelerCoreTestResources.testVectorURL(
                named: "live-activity-content-v1", in: Bundle(for: BundleLocator.self))
        else {
            fatalError("live-activity-content-v1.json is missing from the test bundle")
        }
        do {
            return try JSONDecoder().decode(
                LiveActivityVectorFile.self, from: Data(contentsOf: url))
        } catch {
            fatalError("shared live-activity vectors failed to load: \(error)")
        }
    }()

    private final class BundleLocator {}
}
