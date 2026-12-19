import Testing
import UIKit

@testable import Heeler

@MainActor
@Suite("Pinned paste control")
struct PinnedPasteControlTests {
    @Test(arguments: [
        UIContentSizeCategory.extraSmall,
        .large,
        .extraLarge,
        .extraExtraLarge,
        .extraExtraExtraLarge,
        .accessibilityExtraExtraExtraLarge,
    ])
    func embeddedControlPinsContentSizeCategoryToLarge(
        inheritedCategory: UIContentSizeCategory
    ) throws {
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 34, height: 34))
        host.traitOverrides.preferredContentSizeCategory = inheritedCategory

        let pasteView = PinnedPasteView(
            backgroundColor: .secondarySystemFill,
            foregroundColor: .label,
            cornerRadius: 7,
            paste: { _ in })
        pasteView.frame = host.bounds
        host.addSubview(pasteView)
        host.layoutIfNeeded()

        let embeddedControl = try #require(pasteView.subviews.first)
        #expect(embeddedControl.traitCollection.preferredContentSizeCategory == .large)
    }
}
