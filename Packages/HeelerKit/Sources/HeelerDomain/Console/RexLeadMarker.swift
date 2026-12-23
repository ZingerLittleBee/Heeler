import Foundation
import HeelerTransport

package enum RexLeadMarker {
    package static let prefix = "heeler-lead="

    package static func isMarker(_ label: String) -> Bool {
        label.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(prefix)
    }

    package static func lead(inLabel label: String?) -> String? {
        guard let label else { return nil }
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(prefix) else { return nil }
        let value = String(trimmed.dropFirst(prefix.count))
        guard !value.contains(where: \.isWhitespace) else { return nil }
        return RexLeadEnvironment.lead(fromValue: value)
    }

    package static func displayLabel(_ label: String?) -> String? {
        guard let label, !isMarker(label) else { return nil }
        return label
    }

    package static func leads(in inventory: RexInventory) -> [String: String] {
        var found: [String: String] = [:]
        for session in inventory.sessions {
            let placed = session.windows.flatMap { window in window.terminals.map { ($0, window.label) } }
            let detached = session.detached.map { ($0, String?.none) }
            for (terminal, windowLabel) in placed + detached {
                guard let lead = lead(inLabel: terminal.label) ?? lead(inLabel: windowLabel) else { continue }
                found[session.id] = lead
                break
            }
        }
        return found
    }
}
