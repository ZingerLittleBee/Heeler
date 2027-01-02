import SwiftUI
import Testing
import UIKit

@testable import Heeler

@Suite("Selectable card text")
@MainActor
struct ChatSelectableCardTextTests {
    private func builder() -> ChatSelectableTextBuilder {
        ChatSelectableTextBuilder(
            typography: ChatSelectableTypography(environment: EnvironmentValues(), font: .system),
            tint: .systemBlue, displayScale: 2, opensImages: false, opensFiles: false,
            renderTable: { _, _ in nil })
    }

    private func attributes(
        _ style: ChatSelectableText.CardStyle, _ text: String = "Upload job"
    ) throws -> (font: UIFont, color: UIColor, string: String) {
        let output = builder().card(AttributedString(text), style: style)
        let font = output.text.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
        let color = output.text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor
        return (try #require(font), try #require(color), output.text.string)
    }

    private func weight(_ style: ChatSelectableText.CardStyle) throws -> CGFloat {
        let traits = try attributes(style).font.fontDescriptor.object(forKey: .traits) as? [UIFontDescriptor.TraitKey: Any]
        return traits?[.weight] as? CGFloat ?? 0
    }

    @Test("Each card style is set in the size the plain text has")
    func sizes() throws {
        let traits = UITraitCollection(preferredContentSizeCategory: .large)
        func size(_ style: UIFont.TextStyle) -> CGFloat {
            UIFont.preferredFont(forTextStyle: style, compatibleWith: traits).pointSize
        }
        #expect(try attributes(.question).font.pointSize == size(.body))
        #expect(try attributes(.answer).font.pointSize == size(.body))
        #expect(try attributes(.detail).font.pointSize == size(.subheadline))
        #expect(try attributes(.footnote).font.pointSize == size(.footnote))
        #expect(try attributes(.code).font.pointSize == size(.footnote))
    }

    @Test("A question is semibold and the rest of the card text is as the plain text is")
    func weightsAndColors() throws {
        #expect(try weight(.question) > weight(.answer))
        #expect(try attributes(.question).color == .label)
        #expect(try attributes(.answer).color == .label)
        #expect(try attributes(.detail).color == .secondaryLabel)
        #expect(try attributes(.footnote).color == .secondaryLabel)
        #expect(try attributes(.code).color == UIColor(ChatTerminalBlockStyle.text))
    }

    @Test("Card text reports its first-line baseline so labels stay aligned when selected")
    func firstBaseline() throws {
        let typography = ChatSelectableTypography(environment: EnvironmentValues(), font: .system)
        for style: ChatSelectableText.CardStyle in [.question, .answer, .detail, .footnote, .code] {
            let expected = try attributes(style).font.ascender
            let actual = ChatSelectableTextBuilder.firstBaseline(
                for: .card(AttributedString("Notice"), style: style), typography: typography)
            #expect(actual == expected)
            #expect(actual > 0)
        }
    }

    @Test("Selecting keeps every line of the text and copies it as it was written")
    func keepsLines() {
        let text = "Run the migration?\nIt rewrites 3 tables.\n\nThis cannot be undone."
        let output = builder().card(AttributedString(text), style: .detail)
        let all = NSRange(location: 0, length: output.text.length)
        #expect(ChatSelectableTextBuilder.copiedText(output.text, in: all) == text)
    }

    @Test("Card text has no inset of its own, so it lines up with the plain text")
    func noInsets() {
        let output = builder().card(AttributedString("Upload job"), style: .question)
        #expect(output.topInset == 0)
        #expect(output.bottomInset == 0)
    }
}
