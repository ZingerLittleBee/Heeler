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
    private static let tallestInline: CGFloat = 240
    private static let widestDisplay: CGFloat = 3_000
    private static let tallestDisplay: CGFloat = 1_500
    private static let largestArea: CGFloat = 400_000
    private static let widestRow: CGFloat = 14_000
    private static let lengthUnits: Set<String> = [
        "pt", "em", "ex", "px", "pc", "in", "cm", "mm", "bp", "dd", "cc", "sp", "mu",
    ]
    private static let lengthCommands: Set<String> = [
        "\\jot", "\\baselineskip", "\\smallskipamount", "\\medskipamount", "\\bigskipamount",
    ]
    private static let meter: MTMathUILabel = {
        let label = MTMathUILabel()
        label.displayErrorInline = false
        return label
    }()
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
        let prepared = strippingRowSpacing(latex)
        let longest = prepared.components(separatedBy: "\\\\").map(\.utf8.count).max() ?? 0
        guard size > 0, CGFloat(longest) * size <= widestRow else { return nil }
        let margin: CGFloat = isDisplay ? (size / 4).rounded(.up) : 1
        meter.font = MTFontManager.manager.latinModernFont(withSize: size)
        meter.labelMode = isDisplay ? .display : .text
        meter.contentInsets = .zero
        meter.latex = prepared
        guard meter.error == nil else { return nil }
        let raw = meter.intrinsicContentSize
        guard raw.width.isFinite, raw.height.isFinite, raw.width > 0, raw.height > 0 else { return nil }
        let width = (raw.width + 2).rounded(.up)
        let height = (raw.height + 2 * margin).rounded(.up)
        let maxWidth = isDisplay ? widestDisplay : widestInline
        let maxHeight = isDisplay ? tallestDisplay : tallestInline
        guard width.isFinite, height.isFinite,
            width > 2, height > 0,
            width <= maxWidth, height <= maxHeight,
            width * height <= largestArea
        else { return nil }
        let renderTop = max(margin, (size * 0.75).rounded(.up))
        let renderBottom = max(margin, (size / 2).rounded(.up), (1 + (size / 2 - raw.height) / 2).rounded(.up))
        let insets = UIEdgeInsets(top: renderTop, left: 1, bottom: renderBottom, right: 1)
        var math = MathImage(
            latex: prepared, fontSize: size, textColor: .black, labelMode: isDisplay ? .display : .text,
            textAlignment: .left)
        math.contentInsets = insets
        let (error, image, layout) = math.asImage()
        guard error == nil, let image, let layout, layout.ascent + layout.descent > 0, image.size.width > 2 else {
            return nil
        }
        let content = max(layout.ascent + layout.descent, size / 2)
        let rawBaseline =
            insets.bottom + (image.size.height - insets.top - insets.bottom - content) / 2 + layout.descent
        return trimmed(image: image, baseline: rawBaseline, layout: layout, margin: margin)
    }

    private static func trimmed(
        image: UIImage, baseline: CGFloat, layout: MathImage.LayoutInfo, margin: CGFloat
    ) -> Drawing? {
        guard let cgImage = image.cgImage else { return Drawing(image: image, baseline: baseline) }
        let pixelWidth = cgImage.width
        let pixelHeight = cgImage.height
        let scale = image.scale
        guard pixelWidth > 0, pixelHeight > 0, scale > 0 else { return Drawing(image: image, baseline: baseline) }
        var alpha = [UInt8](repeating: 0, count: pixelWidth * pixelHeight)
        guard let context = CGContext(
            data: &alpha,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: pixelWidth,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue
        ) else { return Drawing(image: image, baseline: baseline) }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        var minRow = pixelHeight
        var maxRow = -1
        for row in 0..<pixelHeight {
            let start = row * pixelWidth
            var hasInk = false
            for col in 0..<pixelWidth where alpha[start + col] > 0 {
                hasInk = true
                break
            }
            if hasInk {
                if minRow == pixelHeight { minRow = row }
                maxRow = row
            }
        }
        guard maxRow >= minRow else { return nil }
        let heightPt = image.size.height
        let metricTopRow = Int(floor((heightPt - (baseline + max(layout.ascent, 0))) * scale))
        let metricBottomRow = Int(ceil((heightPt - (baseline - max(layout.descent, 0))) * scale)) - 1
        let keepPx = Int(ceil(margin * scale))
        let cropTopPx = max(0, min(minRow, metricTopRow) - keepPx)
        let bottomExclusivePx = min(pixelHeight, max(maxRow, metricBottomRow) + 1 + keepPx)
        let cropBottomPx = pixelHeight - bottomExclusivePx
        let newHeightPx = pixelHeight - cropTopPx - cropBottomPx
        guard newHeightPx > 0, (cropTopPx > 0 || cropBottomPx > 0),
            let cropped = cgImage.cropping(
                to: CGRect(x: 0, y: cropTopPx, width: pixelWidth, height: newHeightPx))
        else { return Drawing(image: image, baseline: baseline) }
        return Drawing(
            image: UIImage(cgImage: cropped, scale: scale, orientation: .up),
            baseline: baseline - CGFloat(cropBottomPx) / scale)
    }

    static func strippingRowSpacing(_ latex: String) -> String {
        guard latex.contains("\\\\") else { return latex }
        let bytes = Array(latex.utf8)
        var result: [UInt8] = []
        result.reserveCapacity(bytes.count)
        var index = 0
        while index < bytes.count {
            if bytes[index] == UInt8(ascii: "\\") {
                if index + 1 < bytes.count, bytes[index + 1] == UInt8(ascii: "\\") {
                    result.append(UInt8(ascii: "\\"))
                    result.append(UInt8(ascii: "\\"))
                    index += 2
                    var probe = index
                    let hasStar = probe < bytes.count && bytes[probe] == UInt8(ascii: "*")
                    if hasStar { probe += 1 }
                    while probe < bytes.count, bytes[probe] == UInt8(ascii: " ") || bytes[probe] == UInt8(ascii: "\t") {
                        probe += 1
                    }
                    if probe < bytes.count, bytes[probe] == UInt8(ascii: "["),
                        let close = bytes[(probe + 1)...].firstIndex(of: UInt8(ascii: "]")),
                        isTeXLength(bytes[(probe + 1)..<close])
                    {
                        index = close + 1
                    } else if hasStar {
                        index += 1
                    }
                    continue
                }
                let next = min(index + 2, bytes.count)
                result.append(contentsOf: bytes[index..<next])
                index = next
                continue
            }
            result.append(bytes[index])
            index += 1
        }
        return String(decoding: result, as: UTF8.self)
    }

    private static func isTeXLength(_ slice: ArraySlice<UInt8>) -> Bool {
        var cursor = slice.startIndex
        var end = slice.endIndex
        while cursor < end, slice[cursor] == UInt8(ascii: " ") || slice[cursor] == UInt8(ascii: "\t") {
            cursor = slice.index(after: cursor)
        }
        while end > cursor {
            let previous = slice.index(before: end)
            if slice[previous] == UInt8(ascii: " ") || slice[previous] == UInt8(ascii: "\t") {
                end = previous
            } else {
                break
            }
        }
        guard cursor < end else { return false }
        if slice[cursor] == UInt8(ascii: "+") || slice[cursor] == UInt8(ascii: "-") {
            cursor = slice.index(after: cursor)
            while cursor < end, slice[cursor] == UInt8(ascii: " ") || slice[cursor] == UInt8(ascii: "\t") {
                cursor = slice.index(after: cursor)
            }
            guard cursor < end else { return false }
        }
        var hasDigits = false
        while cursor < end, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(slice[cursor]) {
            hasDigits = true
            cursor = slice.index(after: cursor)
        }
        if cursor < end, slice[cursor] == UInt8(ascii: ".") {
            cursor = slice.index(after: cursor)
            while cursor < end, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(slice[cursor]) {
                hasDigits = true
                cursor = slice.index(after: cursor)
            }
        }
        while cursor < end, slice[cursor] == UInt8(ascii: " ") || slice[cursor] == UInt8(ascii: "\t") {
            cursor = slice.index(after: cursor)
        }
        guard cursor < end else { return false }
        let suffix = String(decoding: slice[cursor..<end], as: UTF8.self)
        if lengthCommands.contains(suffix) { return true }
        return hasDigits && lengthUnits.contains(suffix.lowercased())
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
