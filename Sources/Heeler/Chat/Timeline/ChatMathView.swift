import SwiftMath
import SwiftUI
import UIKit

@MainActor
enum ChatMathRenderer {
    struct Drawing {
        let image: UIImage
        let baseline: CGFloat
    }

    private final class Entry {
        let drawing: Drawing?

        init(_ drawing: Drawing?) {
            self.drawing = drawing
        }
    }

    private static let widestInline: CGFloat = 280
    private static let widestRow: CGFloat = 14_000
    private static let cache: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        cache.countLimit = 256
        return cache
    }()

    static func drawing(_ latex: String, size: CGFloat, isDisplay: Bool) -> Drawing? {
        let name = "\(isDisplay)|\(size)|\(latex)" as NSString
        if let entry = cache.object(forKey: name) { return entry.drawing }
        let drawing = draw(latex, size: size, isDisplay: isDisplay)
        cache.setObject(Entry(drawing), forKey: name)
        return drawing
    }

    static func inlineDrawing(_ latex: String, size: CGFloat) -> Drawing? {
        guard let drawing = drawing(latex, size: size, isDisplay: false), drawing.image.size.width <= widestInline
        else { return nil }
        return drawing
    }

    static func inlineText(_ latex: String, size: CGFloat) -> Text? {
        guard let drawing = inlineDrawing(latex, size: size) else { return nil }
        return Text(Image(uiImage: drawing.image.withRenderingMode(.alwaysTemplate)))
            .baselineOffset(-drawing.baseline)
            .accessibilityLabel(Text(verbatim: latex))
    }

    static func inlineAttachment(
        _ latex: String, font: UIFont, color: UIColor, hasLinks: Bool = false
    ) -> NSAttributedString? {
        guard let drawing = inlineDrawing(latex, size: font.pointSize) else { return nil }
        let tinted = drawing.image.withTintColor(color, renderingMode: .alwaysOriginal)
        let extraAscent = tinted.size.height > font.ascender ? drawing.baseline : 0
        let leading = max(font.leading, font.lineHeight - (font.ascender - font.descender), 0)
        let extraDescent = (hasLinks ? 0 : max(-font.descender, 0)) + leading
        let image: UIImage
        if extraAscent > 0 || extraDescent > 0 {
            let format = UIGraphicsImageRendererFormat()
            format.scale = tinted.scale
            format.opaque = false
            let canvas = CGSize(
                width: tinted.size.width, height: tinted.size.height + extraAscent + extraDescent)
            image = UIGraphicsImageRenderer(size: canvas, format: format).image { _ in
                tinted.draw(at: CGPoint(x: 0, y: extraAscent))
            }
        } else {
            image = tinted
        }
        let attachment = NSTextAttachment(image: image)
        attachment.bounds = CGRect(
            origin: CGPoint(x: 0, y: -(drawing.baseline + extraDescent)), size: image.size)
        let piece = NSMutableAttributedString(attachment: attachment)
        piece.addAttribute(.font, value: font, range: NSRange(location: 0, length: piece.length))
        return piece
    }

    static func displayImage(_ latex: String, size: CGFloat, color: UIColor, fitting width: CGFloat) -> UIImage? {
        guard var drawing = drawing(latex, size: size, isDisplay: true) else { return nil }
        let originalHeight = drawing.image.size.height
        if drawing.image.size.width > width {
            let fitted = max((size * width / drawing.image.size.width * 0.98).rounded(.down), 1)
            drawing = self.drawing(latex, size: fitted, isDisplay: true) ?? drawing
        }
        let tinted = drawing.image.withTintColor(color, renderingMode: .alwaysOriginal)
        guard tinted.size.height < originalHeight else { return tinted }
        let format = UIGraphicsImageRendererFormat()
        format.scale = tinted.scale
        format.opaque = false
        let canvas = CGSize(width: tinted.size.width, height: originalHeight)
        return UIGraphicsImageRenderer(size: canvas, format: format).image { _ in
            tinted.draw(at: CGPoint(x: 0, y: (originalHeight - tinted.size.height) / 2))
        }
    }

    static func pointSize(_ style: UIFont.TextStyle, at typeSize: DynamicTypeSize) -> CGFloat {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize))
        return UIFont.preferredFont(forTextStyle: style, compatibleWith: traits).pointSize
    }

    private static func draw(_ latex: String, size: CGFloat, isDisplay: Bool) -> Drawing? {
        let longest = latex.components(separatedBy: "\\\\").map(\.utf8.count).max() ?? 0
        guard size > 0, CGFloat(longest) * size <= widestRow else { return nil }
        let margin: CGFloat = isDisplay ? (size / 4).rounded(.up) : 1
        var math = MathImage(
            latex: latex, fontSize: size, textColor: .black, labelMode: isDisplay ? .display : .text,
            textAlignment: .left)
        math.contentInsets = UIEdgeInsets(top: margin, left: 1, bottom: margin, right: 1)
        let (error, image, layout) = math.asImage()
        guard error == nil, let image, let layout, layout.ascent + layout.descent > 0, image.size.width > 2 else {
            return nil
        }
        let content = max(layout.ascent + layout.descent, size / 2)
        let baseline = margin + (image.size.height - 2 * margin - content) / 2 + layout.descent
        return Drawing(image: image, baseline: baseline)
    }
}

struct ChatMathView: View {
    let latex: String
    let source: String
    let size: CGFloat
    @Environment(\.chatMarkdownReadsAsOne) private var readsAsOne
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

    var body: some View {
        if let drawing = ChatMathRenderer.drawing(latex, size: size, isDisplay: true) {
            let equation = Image(uiImage: drawing.image)
                .renderingMode(.template)
                .accessibilityLabel(Text(verbatim: latex))
            ViewThatFits(in: .horizontal) {
                equation
                scrolling(equation)
            }
        } else {
            Text(verbatim: source)
                .font(.footnote.monospaced())
        }
    }

    @ViewBuilder
    private func scrolling(_ equation: some View) -> some View {
        let scroll = ScrollView(.horizontal) { equation }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        if readsAsOne, voiceOverEnabled || UIAccessibility.isVoiceOverRunning {
            scroll.accessibilityRepresentation { Text(verbatim: latex) }
        } else {
            scroll
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: latex))
        }
    }
}
