import Foundation
import HeelerCore

package enum AgentListFieldsCopy {
    package static let noHosts = String(localized: "Add a Host to configure its Agent rows.")
    package static let listIntro =
        String(localized: "Each Host decides which fields appear on its Agent rows in Console. Open a Host to change them.")
    package static let detailIntro =
        String(localized: "Tap a field to change its style, move it, or remove it. Tap + to add one. Changes save right away.")
    package static let syncConfirmation =
        String(localized: "Row 1 and Row 2 are replaced with this Host's Herdr fields and saved right away. Row 3 and every row's right side stay as they are.")
    package static func applyConfirmation(hostName: String, otherHosts: Int) -> String {
        otherHosts == 1
            ? String(localized: "The other Host's rows, right sides included, are replaced with \(hostName)'s and saved right away. Changes you make here later stay on \(hostName).")
            : String(localized: "The other \(otherHosts) Hosts' rows, right sides included, are replaced with \(hostName)'s and saved right away. Changes you make here later stay on \(hostName).")
    }

    package static func applied(_ changed: Int) -> String {
        switch changed {
        case 0: String(localized: "Every other Host already uses these fields.")
        case 1: String(localized: "Applied to 1 other Host.")
        default: String(localized: "Applied to \(changed) other Hosts.")
        }
    }

    package static let syncDiagnostics =
        String(localized: "The Heeler plugin couldn't read this Host's Herdr sidebar settings, so Herdr's default fields were used. Update the plugin, or run herdr config check.")
    package static let unreadableCatalogTitle = String(localized: "Saved fields can’t be read")
    package static let unreadableCatalog =
        String(localized: "Heeler kept the saved data untouched. Every Host follows its Herdr fields, and editing is paused until you reset.")
    package static let unreadableCatalogEdit =
        String(localized: "The saved Agent List Fields could not be read. Nothing was changed. Reset Saved Fields to start over.")
    package static let resetConfirmation =
        String(localized: "The unreadable saved fields are deleted. Every Host returns to its Herdr fields and can be edited again.")
    package static let rowSlots =
        String(localized: "Row 1 and Row 2 start from Herdr's sidebar fields; Sync from plugin refills them. Row 3 is Heeler's own row. Any row can use Herdr and Heeler fields. Fields on a row's right side end its line, and Sync from plugin keeps them. The ring around each Agent's mark shows its status; status_badge adds it in a capsule. Where the mark names the program, the Agent field leaves rows with other fields.")

    package static func rowSlots(followsPlugin: Bool, serverKind: ServerKind? = nil) -> String {
        guard !followsPlugin else { return rowSlots }
        guard serverKind == nil || serverKind == .herdrCore else {
            return String(
                localized: "Row 1 starts from the terminal's title and Host, and Row 2 from the Workspace and Changes. Any row can use these fields. Fields on a row's right side end its line. The ring around each Agent's mark shows its status; status_badge adds it in a capsule. Where the mark names the program, the Agent field leaves rows with other fields.",
                comment: "Agent List Fields footer when the Host has no herdr plugin and no Terminal labels")
        }
        return String(
            localized: "Row 1 starts from the terminal's title and Host, and Row 2 from the Workspace and Changes. Any row can use these fields and your Terminals' labels. Fields on a row's right side end its line. The ring around each Agent's mark shows its status; status_badge adds it in a capsule. Where the mark names the program, the Agent field leaves rows with other fields.",
            comment: "Agent List Fields footer when the Host has no herdr plugin")
    }
}

