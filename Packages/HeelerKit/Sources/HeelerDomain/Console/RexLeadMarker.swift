import Foundation
import HeelerTransport

package enum RexLeadMarker {
    package static let prefix = "heeler-lead="
    package static let valueLimit = 256

    package static func isMarker(_ label: String) -> Bool {
        label.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(prefix)
    }

    package static func lead(inLabel label: String?) -> String? {
        guard let label else { return nil }
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(prefix) else { return nil }
        let value = String(trimmed.dropFirst(prefix.count))
        guard !value.isEmpty, value.utf8.count <= valueLimit,
            !value.unicodeScalars.contains(where: {
                CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0)
            })
        else { return nil }
        return value
    }

    package static func displayLabel(_ label: String?) -> String? {
        guard let label, !isMarker(label) else { return nil }
        return label
    }

    package static func lead(ofSession session: RexInventory.Session) -> String? {
        let labels =
            session.windows.flatMap { [$0.label] + $0.terminals.map(\.label) } + session.detached.map(\.label)
        let markers = labels.compactMap { $0 }.filter(isMarker)
        let leads = Set(markers.compactMap { lead(inLabel: $0) })
        return leads.count == 1 && markers.allSatisfy { lead(inLabel: $0) != nil } ? leads.first : nil
    }
}
