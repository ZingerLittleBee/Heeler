import SwiftUI
import UIKit
import HeelerChatCore

@MainActor
struct ChatMarkdownLineMeter {
    let typography: ChatSelectableTypography
    let textStyle: Font.TextStyle
    let width: CGFloat
    let hang: ChatMarkdownHang?
    let scrollsCode: Bool

    static func typography(
        size: DynamicTypeSize, weight: LegibilityWeight?, font: ChatFontOption
    ) -> ChatSelectableTypography {
        var environment = EnvironmentValues()
        environment.dynamicTypeSize = size
        environment.legibilityWeight = weight
        return ChatSelectableTypography(environment: environment, font: font)
    }

    func fold(_ blocks: [ChatMarkdownBlock], over limit: Int, to target: Int) -> ChatMarkdownFold? {
        var counts: [Int] = []
        var total = 0
        for block in blocks {
            let count = lines(in: block, limit: limit + 1)
            counts.append(count)
            total += count
            if total > limit { break }
        }
        guard total > limit else { return nil }
        var remaining = max(target, 1)
        var last = 0
        for (index, count) in counts.enumerated() where count > 0 {
            last = index
            if count >= remaining {
                return ChatMarkdownFold(lastBlock: index, lineLimit: count > remaining ? remaining : nil)
            }
            remaining -= count
        }
        return ChatMarkdownFold(lastBlock: last, lineLimit: nil)
    }

    func lines(in text: String, limit: Int) -> Int {
        guard width > 0 else { return 1 }
        let font = typography.font(uiTextStyle)
        let piece = NSAttributedString(
            string: String(text.prefix(characterLimit(width: width, lines: limit))), attributes: [.font: font])
        return lines(in: piece, width: width, limit: limit)
    }

    func lines(in block: ChatMarkdownBlock, limit: Int) -> Int {
        let available = max(width - inset(of: block), 1)
        switch block.kind {
        case .thematicBreak:
            return 0
        case .table:
            return min(block.table?.rows.count ?? 1, limit)
        case .code:
            guard !scrollsCode else { return sourceLines(in: block.text, limit: limit) }
            let font = typography.font(.footnote, monospaced: true)
            let codeWidth = max(available - 20, 1)
            let text = String(block.text.prefix(characterLimit(width: codeWidth, lines: limit)))
            return lines(
                in: NSAttributedString(string: text, attributes: [.font: font]), width: codeWidth, limit: limit)
        case .html:
            let text = String(block.text.prefix(characterLimit(width: available, lines: limit)))
            return lines(
                in: NSAttributedString(string: text, attributes: [.font: typography.font(uiTextStyle)]),
                width: available, limit: limit)
        case .paragraph, .listItem:
            return lines(
                in: inline(block.content, style: uiTextStyle, isBold: false, width: available, limit: limit),
                width: available, limit: limit)
        case .heading(let level):
            return lines(
                in: inline(
                    block.content, style: headingStyle(level), isBold: true, width: available, limit: limit),
                width: available, limit: limit)
        }
    }

    private func inset(of block: ChatMarkdownBlock) -> CGFloat {
        let quotes = CGFloat(block.quoteDepth) * 11
        guard block.listDepth > 0 else { return quotes }
        if let hang, block.quoteDepth == 0 {
            return CGFloat(block.listDepth - 1) * hang.bulletCenter
        }
        return quotes + CGFloat(block.listDepth) * typography.scaled(18)
    }

    private func inline(
        _ content: AttributedString, style: UIFont.TextStyle, isBold: Bool, width: CGFloat, limit: Int
    ) -> NSAttributedString {
        let plain = typography.font(style, weight: isBold ? .bold : nil)
        let bold = typography.font(style, weight: .bold)
        let code = typography.font(style, weight: isBold ? .bold : nil, monospaced: true)
        let piece = NSMutableAttributedString()
        var remaining = characterLimit(width: width, lines: limit)
        for run in content.runs {
            guard remaining > 0 else { break }
            let text = String(content.characters[run.range].prefix(remaining))
            remaining -= text.count
            let intent = run.inlinePresentationIntent ?? []
            let font = intent.contains(.code) ? code : intent.contains(.stronglyEmphasized) ? bold : plain
            piece.append(NSAttributedString(string: text, attributes: [.font: font]))
        }
        return piece
    }

    private func lines(in text: NSAttributedString, width: CGFloat, limit: Int) -> Int {
        guard text.length > 0 else { return 1 }
        let styled = NSMutableAttributedString(attributedString: text)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakStrategy = .standard
        styled.addAttribute(
            .paragraphStyle, value: paragraph, range: NSRange(location: 0, length: styled.length))
        let storage = NSTextContentStorage()
        let layout = NSTextLayoutManager()
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.textContainer = container
        storage.addTextLayoutManager(layout)
        storage.attributedString = styled
        var count = 0
        withExtendedLifetime(storage) {
            _ = layout.enumerateTextLayoutFragments(
                from: layout.documentRange.location, options: [.ensuresLayout]
            ) { fragment in
                count += fragment.textLineFragments.count
                return count < limit
            }
        }
        return min(max(count, 1), limit)
    }

    private func sourceLines(in text: String, limit: Int) -> Int {
        var count = 1
        for byte in text.utf8 where byte == UInt8(ascii: "\n") {
            count += 1
            if count >= limit { return limit }
        }
        return count
    }

    private func characterLimit(width: CGFloat, lines: Int) -> Int {
        max(Int((width / 2).rounded(.up)), 20) * (lines + 1)
    }

    private func headingStyle(_ level: Int) -> UIFont.TextStyle {
        guard textStyle == .body else { return uiTextStyle }
        return switch level {
        case 1: .title2
        case 2: .title3
        default: .body
        }
    }

    private var uiTextStyle: UIFont.TextStyle {
        switch textStyle {
        case .largeTitle: .largeTitle
        case .title: .title1
        case .title2: .title2
        case .title3: .title3
        case .headline: .headline
        case .subheadline: .subheadline
        case .callout: .callout
        case .footnote: .footnote
        case .caption: .caption1
        case .caption2: .caption2
        default: .body
        }
    }
}
