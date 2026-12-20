import Testing
import UIKit

@testable import Heeler

@MainActor
@Suite("Terminal backspace button")
struct TerminalBackspaceButtonTests {
    @Test(arguments: [
        (false, false),
        (false, true),
        (true, false),
        (true, true),
    ])
    func buttonUsesFixedSevenPointCornerRadius(
        usesSymbol: Bool,
        isToolbar: Bool
    ) throws {
        let button = TerminalRepeatingBackspaceButton(
            usesSymbol: usesSymbol,
            isToolbar: isToolbar,
            action: {})

        let initialConfiguration = try #require(button.configuration)
        #expect(initialConfiguration.cornerStyle == .fixed)
        #expect(initialConfiguration.background.cornerRadius == 7)

        button.isHighlighted = true
        button.updateConfiguration()
        let highlightedConfiguration = try #require(button.configuration)
        #expect(highlightedConfiguration.cornerStyle == .fixed)
        #expect(highlightedConfiguration.background.cornerRadius == 7)
    }
}
