import Foundation
import Testing

@testable import HeelerChatCore
@testable import HeelerDomain

@Suite("GitHub body math")
struct GitHubBodyMathTests {
    @Test(
        "Multiline inline math stays one formula in GitHub body layout",
        arguments: [
            "Let $$a\n+ b$$ be the sum.",
            "Let \\(a\n+ b\\) be the sum.",
        ])
    func multilineInlineMath(_ markdown: String) {
        let layout = GitHubBody.layout(markdown: markdown, media: [])
        let formulas = layout.elements.flatMap { element -> [String] in
            guard case .block(let block) = element else { return [] }
            return block.content.runs.compactMap { $0[ChatMathAttribute.self]?.formula.latex }
        }
        #expect(formulas == ["a\n+ b"])
    }
}
