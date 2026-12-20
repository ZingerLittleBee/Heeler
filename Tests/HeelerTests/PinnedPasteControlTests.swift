import Testing
import UIKit

@testable import Heeler

@MainActor
@Suite("Pinned paste control")
struct PinnedPasteControlTests {
    @Test(arguments: [CGFloat(7), nil])
    func embeddedControlOverridesContentSizeCategoryToLarge(
        cornerRadius: CGFloat?
    ) throws {
        let pasteView = PinnedPasteView(
            backgroundColor: .secondarySystemFill,
            foregroundColor: .label,
            cornerRadius: cornerRadius,
            paste: { _ in })

        let embeddedControl = try #require(pasteView.subviews.first)
        try #require(embeddedControl.traitOverrides.contains(UITraitPreferredContentSizeCategory.self))
        #expect(embeddedControl.traitOverrides.preferredContentSizeCategory == .large)
    }
}
