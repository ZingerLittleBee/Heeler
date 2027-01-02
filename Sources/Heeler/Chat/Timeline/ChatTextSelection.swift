import SwiftUI
import UIKit
import HeelerCore
import HeelerChatCore

@MainActor
final class ChatTextSelection: NSObject {
    let rowID: ChatRowID
    private var pressPoint: CGPoint?
    private weak var textView: ChatSelectableTextView?
    private var menuInteraction: UIEditMenuInteraction?
    private var hasSelected = false
    var messageMenuItems: @MainActor () -> [UIMenuElement] = { [] }
    var ended: @MainActor () -> Void = {}
    var endsOnOutsideTap = false
    private var outsideTap: UITapGestureRecognizer?

    init(rowID: ChatRowID, pressPoint: CGPoint) {
        self.rowID = rowID
        self.pressPoint = pressPoint
    }

    func contains(_ point: CGPoint, in view: UIView) -> Bool {
        guard let textView, textView.window != nil else { return false }
        return textView.bounds.contains(textView.convert(point, from: view))
    }

    func attach(_ textView: ChatSelectableTextView) {
        guard self.textView !== textView else { return }
        if let menuInteraction { menuInteraction.view?.removeInteraction(menuInteraction) }
        self.textView = textView
        textView.selection = self
        textView.delegate = self
        let interaction = UIEditMenuInteraction(delegate: self)
        textView.addInteraction(interaction)
        menuInteraction = interaction
    }

    func textViewDidLayout(_ textView: ChatSelectableTextView) {
        guard pressPoint != nil, textView === self.textView, textView.window != nil, textView.bounds.width > 0
        else { return }
        Task { @MainActor [weak self, weak textView] in
            guard let self, let textView, textView === self.textView, let point = self.pressPoint else { return }
            let space: UIView = Self.cell(containing: textView) ?? textView
            self.pressPoint = nil
            self.select(at: textView.convert(point, from: space), in: textView)
        }
    }

    func textViewResigned() {
        guard hasSelected else { return }
        ended()
    }

    func finish() {
        ended = {}
        messageMenuItems = { [] }
        pressPoint = nil
        hasSelected = false
        if let outsideTap { outsideTap.view?.removeGestureRecognizer(outsideTap) }
        outsideTap = nil
        if let menuInteraction { menuInteraction.view?.removeInteraction(menuInteraction) }
        menuInteraction = nil
        if let textView {
            textView.selection = nil
            textView.delegate = nil
            if textView.isFirstResponder { _ = textView.resignFirstResponder() }
        }
        textView = nil
    }

    private static func cell(containing view: UIView) -> UICollectionViewCell? {
        var current = view.superview
        while let candidate = current {
            if let cell = candidate as? UICollectionViewCell { return cell }
            current = candidate.superview
        }
        return nil
    }

    private func select(at point: CGPoint, in textView: ChatSelectableTextView) {
        guard let position = textView.closestPosition(to: point) else { return }
        let tokenizer = textView.tokenizer
        let word =
            tokenizer.rangeEnclosingPosition(position, with: .word, inDirection: .storage(.forward))
            ?? tokenizer.rangeEnclosingPosition(position, with: .word, inDirection: .storage(.backward))
        let range: UITextRange?
        if let word, !word.isEmpty {
            range = word
        } else if let next = textView.position(from: position, offset: 1) {
            range = textView.textRange(from: position, to: next)
        } else if let previous = textView.position(from: position, offset: -1) {
            range = textView.textRange(from: previous, to: position)
        } else {
            range = nil
        }
        guard let range else { return }
        _ = textView.becomeFirstResponder()
        textView.selectedTextRange = range
        hasSelected = true
        if endsOnOutsideTap { watchOutsideTaps(from: textView) }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        menuInteraction?.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: point))
    }

    private func watchOutsideTaps(from textView: UITextView) {
        guard outsideTap == nil, let root = textView.window?.rootViewController?.view else { return }
        let tap = UITapGestureRecognizer(target: self, action: #selector(tappedOutside))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        root.addGestureRecognizer(tap)
        outsideTap = tap
    }

    @objc private func tappedOutside(_ tap: UITapGestureRecognizer) {
        guard let textView, !textView.bounds.contains(tap.location(in: textView)) else { return }
        ended()
    }

    private func menu(_ suggested: [UIMenuElement]) -> UIMenu {
        let extras = messageMenuItems()
        guard !extras.isEmpty else { return UIMenu(children: suggested) }
        let message: UIMenuElement = UIMenu(options: .displayInline, children: extras)
        return UIMenu(children: Array(suggested.prefix(1)) + [message] + Array(suggested.dropFirst()))
    }
}

extension ChatTextSelection: UIGestureRecognizerDelegate {
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }
}

extension ChatTextSelection: UITextViewDelegate {
    func textViewDidChangeSelection(_ textView: UITextView) {
        guard hasSelected, let textView = textView as? ChatSelectableTextView, !textView.isReplacingText,
            textView.selectedRange.length == 0
        else { return }
        ended()
    }

    func textView(
        _ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
        menu(suggestedActions)
    }
}

extension ChatTextSelection: @preconcurrency UIEditMenuInteractionDelegate {
    func editMenuInteraction(
        _ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
        suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
        menu(suggestedActions)
    }

    func editMenuInteraction(
        _ interaction: UIEditMenuInteraction, targetRectFor configuration: UIEditMenuConfiguration
    ) -> CGRect {
        guard let textView, let range = textView.selectedTextRange else { return .null }
        return textView.selectionRects(for: range).map(\.rect).reduce(CGRect.null) { $0.union($1) }
    }
}

struct ChatSelectableText: View {
    enum CardStyle: Equatable {
        case question
        case answer
        case detail
        case footnote
        case code
    }

    enum Source: Equatable {
        case markdown([ChatMarkdownBlock], isMuted: Bool)
        case message(AttributedString, command: String?)
        case card(AttributedString, style: CardStyle)
    }

    let source: Source
    var hugs = false
    var lineLimit: Int? = nil
    let selection: ChatTextSelection
    @Environment(\.self) private var environment
    @Environment(\.chatFont) private var chatFont

    var body: some View {
        Representable(source: source, hugs: hugs, lineLimit: lineLimit, selection: selection)
            .alignmentGuide(.firstTextBaseline) { _ in
                ChatSelectableTextBuilder.firstBaseline(
                    for: source,
                    typography: ChatSelectableTypography(environment: environment, font: chatFont))
            }
    }

    private struct Representable: UIViewRepresentable {
        let source: Source
        let hugs: Bool
        let lineLimit: Int?
        let selection: ChatTextSelection
        @Environment(\.self) private var environment
        @Environment(\.chatFont) private var chatFont
        @Environment(\.themeColors) private var themeColors
        @Environment(\.chatImageOpener) private var imageOpener
        @Environment(\.chatFileOpener) private var fileOpener

        func makeUIView(context: Context) -> ChatSelectableTextHost {
            let host = ChatSelectableTextHost()
            selection.attach(host.textView)
            return host
        }

        func updateUIView(_ host: ChatSelectableTextHost, context: Context) {
            let view = host.textView
            selection.attach(view)
            let typography = ChatSelectableTypography(environment: environment, font: chatFont)
            let key = ChatSelectableTextView.ContentKey(
                source: source, typography: typography, opensImages: imageOpener != nil, opensFiles: fileOpener != nil,
                raised: UIColor(themeColors.raised), lineLimit: lineLimit)
            guard view.contentKey != key else { return }
            let environment = environment
            let builder = ChatSelectableTextBuilder(
                typography: typography, tint: UIColor(Color.accentColor), displayScale: environment.displayScale,
                opensImages: key.opensImages, opensFiles: key.opensFiles,
                renderTable: { table, width in
                    ChatSelectableTextBuilder.render(table, width: width, environment: environment)
                })
            let content =
                switch source {
                case .markdown(let blocks, let isMuted): builder.markdown(blocks, isMuted: isMuted)
                case .message(let marked, let command): builder.message(marked, command: command)
                case .card(let marked, let style): builder.card(marked, style: style)
                }
            view.show(content, key: key)
            host.setNeedsLayout()
        }

        func sizeThatFits(_ proposal: ProposedViewSize, uiView: ChatSelectableTextHost, context: Context) -> CGSize? {
            uiView.textView.fittingSize(width: proposal.width ?? .infinity, hugs: hugs)
        }
    }
}

final class ChatSelectableTextHost: UIView {
    let textView = ChatSelectableTextView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = false
        addSubview(textView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        textView.frame = CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height + textView.bottomTrim)
    }
}

final class ChatSelectableTextView: UITextView {
    struct ContentKey: Equatable {
        let source: ChatSelectableText.Source
        let typography: ChatSelectableTypography
        let opensImages: Bool
        let opensFiles: Bool
        let raised: UIColor
        let lineLimit: Int?
    }

    weak var selection: ChatTextSelection?
    private(set) var contentKey: ContentKey?
    private(set) var isReplacingText = false
    private(set) var bottomTrim: CGFloat = 0
    private let decorations = ChatSelectableDecorationView()

    init() {
        super.init(frame: .zero, textContainer: nil)
        isEditable = false
        isSelectable = true
        isScrollEnabled = false
        backgroundColor = .clear
        textContainerInset = .zero
        textContainer.lineFragmentPadding = 0
        dataDetectorTypes = []
        textDragInteraction?.isEnabled = false
        decorations.isUserInteractionEnabled = false
        addSubview(decorations)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    func show(_ content: ChatSelectableTextBuilder.Output, key: ContentKey) {
        contentKey = key
        let selected = selectedRange
        isReplacingText = true
        textContainer.maximumNumberOfLines = key.lineLimit ?? 0
        textContainer.lineBreakMode = key.lineLimit == nil ? .byWordWrapping : .byTruncatingTail
        attributedText = content.text
        textContainerInset = UIEdgeInsets(top: content.topInset, left: 0, bottom: max(content.bottomInset, 0), right: 0)
        bottomTrim = max(-content.bottomInset, 0)
        if selected.length > 0, NSMaxRange(selected) <= content.text.length {
            selectedRange = selected
        }
        isReplacingText = false
        decorations.raised = key.raised
        setNeedsLayout()
    }

    func fittingSize(width: CGFloat, hugs: Bool) -> CGSize {
        let available = width.isFinite ? max(width, 0) : 100_000
        var target = available
        if hugs, let text = attributedText, text.length > 0 {
            let used = text.boundingRect(
                with: CGSize(width: available, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil
            ).width
            target = min(available, ceil(used))
        }
        let height = sizeThatFits(CGSize(width: target, height: .greatestFiniteMagnitude)).height - bottomTrim
        return CGSize(width: target, height: max(height, 0))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        decorations.frame = bounds
        sendSubviewToBack(decorations)
        decorations.shapes = decorationShapes()
        selection?.textViewDidLayout(self)
    }

    override func copy(_ sender: Any?) {
        guard let text = attributedText, selectedRange.length > 0, NSMaxRange(selectedRange) <= text.length else {
            return
        }
        UIPasteboard.general.string = ChatSelectableTextBuilder.copiedText(text, in: selectedRange)
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { selection?.textViewResigned() }
        return resigned
    }

    private func decorationShapes() -> [ChatSelectableDecorationView.Shape] {
        guard let text = attributedText, text.length > 0, let layoutManager = textLayoutManager,
            let contentManager = layoutManager.textContentManager
        else { return [] }
        layoutManager.ensureLayout(for: layoutManager.documentRange)
        var extents: [Int: (mark: ChatSelectableBlockMark, top: CGFloat, bottom: CGFloat)] = [:]
        _ = layoutManager.enumerateTextLayoutFragments(from: layoutManager.documentRange.location, options: []) {
            fragment in
            let offset = contentManager.offset(
                from: contentManager.documentRange.location, to: fragment.rangeInElement.location)
            guard offset >= 0, offset < text.length,
                let mark = text.attribute(.chatSelectableBlock, at: offset, effectiveRange: nil)
                    as? ChatSelectableBlockMark,
                let first = fragment.textLineFragments.first, let last = fragment.textLineFragments.last
            else { return true }
            let frame = fragment.layoutFragmentFrame
            let top = frame.minY + first.typographicBounds.minY
            let bottom = frame.minY + last.typographicBounds.maxY - mark.trailingLeading
            if let extent = extents[mark.index] {
                extents[mark.index] = (mark, min(extent.top, top), max(extent.bottom, bottom))
            } else {
                extents[mark.index] = (mark, top, bottom)
            }
            return true
        }
        let inset = textContainerInset.top
        let width = bounds.width
        let hairline = 1 / max(traitCollection.displayScale, 1)
        var shapes: [ChatSelectableDecorationView.Shape] = []
        for (_, extent) in extents.sorted(by: { $0.key < $1.key }) {
            let mark = extent.mark
            var top = extent.top + inset
            var bottom = extent.bottom + inset
            let contentWidth = max(width - mark.contentX, 0)
            switch mark.kind {
            case .code:
                top -= ChatSelectableTextBuilder.codePadding
                bottom += ChatSelectableTextBuilder.codePadding
                shapes.append(.codeBox(CGRect(x: mark.contentX, y: top, width: contentWidth, height: bottom - top)))
            case .rule:
                let y = (top + bottom - hairline) / 2
                shapes.append(.rule(CGRect(x: mark.contentX, y: y, width: contentWidth, height: hairline)))
            case .text:
                break
            }
            for depth in 0..<mark.quoteDepth {
                let x = mark.barsX + CGFloat(depth) * ChatSelectableTextBuilder.quoteStep
                shapes.append(
                    .quoteBar(CGRect(x: x, y: top, width: ChatSelectableTextBuilder.quoteBarWidth, height: bottom - top)))
            }
        }
        return shapes
    }
}

final class ChatSelectableDecorationView: UIView {
    enum Shape: Equatable {
        case codeBox(CGRect)
        case quoteBar(CGRect)
        case rule(CGRect)
    }

    var raised: UIColor = .secondarySystemBackground {
        didSet { setNeedsDisplay() }
    }
    var shapes: [Shape] = [] {
        didSet {
            if shapes != oldValue { setNeedsDisplay() }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    override func draw(_ rect: CGRect) {
        for shape in shapes {
            switch shape {
            case .codeBox(let frame):
                raised.setFill()
                UIBezierPath(roundedRect: frame, cornerRadius: ChatSelectableTextBuilder.codeCornerRadius).fill()
            case .quoteBar(let frame):
                UIColor.tertiaryLabel.setFill()
                UIBezierPath(roundedRect: frame, cornerRadius: frame.width / 2).fill()
            case .rule(let frame):
                UIColor.separator.setFill()
                UIBezierPath(rect: frame).fill()
            }
        }
    }
}

struct ChatSelectableTypography: Hashable {
    let category: UIContentSizeCategory
    let isBoldText: Bool
    let design: ChatFontOption

    init(environment: EnvironmentValues, font: ChatFontOption) {
        category = UIContentSizeCategory(environment.dynamicTypeSize)
        isBoldText = environment.legibilityWeight == .bold
        design = font
    }

    @MainActor private var traits: UITraitCollection {
        UITraitCollection { traits in
            traits.preferredContentSizeCategory = category
            traits.legibilityWeight = isBoldText ? .bold : .regular
        }
    }

    @MainActor func font(_ style: UIFont.TextStyle, weight: UIFont.Weight? = nil, monospaced: Bool = false) -> UIFont {
        var descriptor = UIFontDescriptor.preferredFontDescriptor(withTextStyle: style, compatibleWith: traits)
        if let weight {
            descriptor = descriptor.addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: weight]])
        }
        if let designed = descriptor.withDesign(monospaced ? .monospaced : systemDesign) {
            descriptor = designed
        }
        return UIFont(descriptor: descriptor, size: 0)
    }

    @MainActor func digitsFont(_ style: UIFont.TextStyle) -> UIFont {
        let descriptor = font(style).fontDescriptor.addingAttributes([
            .featureSettings: [
                [
                    UIFontDescriptor.FeatureKey.type: kNumberSpacingType,
                    UIFontDescriptor.FeatureKey.selector: kMonospacedNumbersSelector,
                ]
            ]
        ])
        return UIFont(descriptor: descriptor, size: 0)
    }

    @MainActor func scaled(_ value: CGFloat) -> CGFloat {
        UIFontMetrics(forTextStyle: .body).scaledValue(for: value, compatibleWith: traits)
    }

    private var systemDesign: UIFontDescriptor.SystemDesign {
        switch design {
        case .system: .default
        case .rounded: .rounded
        case .serif: .serif
        case .monospaced: .monospaced
        }
    }
}

extension NSAttributedString.Key {
    static let chatSelectableCopy = NSAttributedString.Key("HeelerChatSelectableCopy")
    static let chatSelectableBlock = NSAttributedString.Key("HeelerChatSelectableBlock")
}

final class ChatSelectableBlockMark: NSObject {
    enum Kind {
        case text
        case code
        case rule
    }

    let index: Int
    let kind: Kind
    let barsX: CGFloat
    let quoteDepth: Int
    let contentX: CGFloat
    let trailingLeading: CGFloat

    init(index: Int, kind: Kind, barsX: CGFloat, quoteDepth: Int, contentX: CGFloat, trailingLeading: CGFloat) {
        self.index = index
        self.kind = kind
        self.barsX = barsX
        self.quoteDepth = quoteDepth
        self.contentX = contentX
        self.trailingLeading = trailingLeading
    }
}

final class ChatSelectableTableAttachment: NSTextAttachment {
    private let render: @MainActor (CGFloat) -> UIImage?
    private var rendered: (width: CGFloat, image: UIImage?)?

    init(render: @escaping @MainActor (CGFloat) -> UIImage?) {
        self.render = render
        super.init(data: nil, ofType: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    override func attachmentBounds(
        for attributes: [NSAttributedString.Key: Any], location: any NSTextLocation,
        textContainer: NSTextContainer?, proposedLineFragment: CGRect, position: CGPoint
    ) -> CGRect {
        let width = proposedLineFragment.width
        guard width > 0 else { return .zero }
        if rendered?.width != width {
            let render = render
            rendered = (width, MainActor.assumeIsolated { render(width) })
        }
        guard let image = rendered?.image else { return .zero }
        return CGRect(origin: .zero, size: image.size)
    }

    override func image(
        for bounds: CGRect, attributes: [NSAttributedString.Key: Any], location: any NSTextLocation,
        textContainer: NSTextContainer?
    ) -> UIImage? {
        rendered?.image
    }
}

@MainActor
struct ChatSelectableTextBuilder {
    struct Output {
        let text: NSAttributedString
        let topInset: CGFloat
        let bottomInset: CGFloat
    }

    static let codePadding: CGFloat = 10
    static let codeCornerRadius: CGFloat = 10
    static let quoteBarWidth: CGFloat = 3
    static let quoteStep: CGFloat = 3 + 8

    let typography: ChatSelectableTypography
    let tint: UIColor
    let displayScale: CGFloat
    let opensImages: Bool
    let opensFiles: Bool
    let renderTable: @MainActor (ChatMarkdownBlock.Table, CGFloat) -> UIImage?

    private struct Paragraph {
        var range: NSRange
        var style: NSMutableParagraphStyle
        var trailingLeading: CGFloat
    }

    private final class Assembly {
        let text = NSMutableAttributedString()
        var paragraphs: [Paragraph] = []

        func add(
            _ piece: NSAttributedString, style: NSMutableParagraphStyle, mark: ChatSelectableBlockMark?,
            trailingLeading: CGFloat, separatorCopy: String
        ) {
            if let last = paragraphs.indices.last {
                let previous = paragraphs[last].style
                previous.paragraphSpacing = max(
                    0, previous.paragraphSpacing + style.paragraphSpacingBefore - paragraphs[last].trailingLeading)
                style.paragraphSpacingBefore = 0
            }
            if text.length > 0 {
                var attributes = text.attributes(at: text.length - 1, effectiveRange: nil)
                attributes[.attachment] = nil
                attributes[.backgroundColor] = nil
                attributes[.strikethroughStyle] = nil
                let previousCopy = attributes[.chatSelectableCopy] as? String
                attributes[.chatSelectableCopy] = previousCopy == "" ? "" : separatorCopy
                text.append(NSAttributedString(string: "\n", attributes: attributes))
                paragraphs[paragraphs.count - 1].range.length += 1
            }
            let start = text.length
            text.append(piece)
            if let mark {
                text.addAttribute(.chatSelectableBlock, value: mark, range: NSRange(location: start, length: piece.length))
            }
            paragraphs.append(
                Paragraph(
                    range: NSRange(location: start, length: piece.length), style: style,
                    trailingLeading: trailingLeading))
        }

        func output() -> Output {
            guard !paragraphs.isEmpty else { return Output(text: text, topInset: 0, bottomInset: 0) }
            let top = paragraphs[0].style.paragraphSpacingBefore
            paragraphs[0].style.paragraphSpacingBefore = 0
            let last = paragraphs[paragraphs.count - 1]
            let bottom = last.style.paragraphSpacing - last.trailingLeading
            last.style.paragraphSpacing = 0
            for paragraph in paragraphs where paragraph.range.length > 0 {
                text.addAttribute(.paragraphStyle, value: paragraph.style, range: paragraph.range)
            }
            return Output(text: text, topInset: top, bottomInset: bottom)
        }
    }

    static func firstBaseline(
        for source: ChatSelectableText.Source, typography: ChatSelectableTypography
    ) -> CGFloat {
        switch source {
        case .card(_, let style):
            cardFont(style, typography: typography).ascender
        case .message:
            typography.font(.body).ascender
        case .markdown(let blocks, _):
            switch blocks.first?.kind {
            case .heading(let level):
                headingFont(level, typography: typography).ascender
            case .code(let language):
                codePadding
                    + (language?.isEmpty == false
                        ? typography.font(.caption2, weight: .medium)
                        : typography.font(.footnote, monospaced: true)).ascender
            default:
                typography.font(.body).ascender
            }
        }
    }

    private static func cardFont(
        _ style: ChatSelectableText.CardStyle, typography: ChatSelectableTypography
    ) -> UIFont {
        switch style {
        case .question: typography.font(.body, weight: .semibold)
        case .answer: typography.font(.body)
        case .detail: typography.font(.subheadline)
        case .footnote: typography.font(.footnote)
        case .code: typography.font(.footnote, monospaced: true)
        }
    }

    private static func headingFont(_ level: Int, typography: ChatSelectableTypography) -> UIFont {
        switch level {
        case 1: typography.font(.title2, weight: .bold)
        case 2: typography.font(.title3, weight: .bold)
        default: typography.font(.body, weight: .bold)
        }
    }

    func card(_ marked: AttributedString, style: ChatSelectableText.CardStyle) -> Output {
        let font = Self.cardFont(style, typography: typography)
        let color: UIColor =
            switch style {
            case .question, .answer: .label
            case .detail, .footnote: .secondaryLabel
            case .code: UIColor(ChatTerminalBlockStyle.text)
            }
        let text = inline(marked, font: font, color: color, opensImages: opensImages)
        return Output(text: text, topInset: 0, bottomInset: 0)
    }

    func message(_ marked: AttributedString, command: String?) -> Output {
        let body = typography.font(.body)
        let piece = NSMutableAttributedString()
        if let command {
            piece.append(
                NSAttributedString(
                    string: "/\(command)",
                    attributes: [.font: typography.font(.body, monospaced: true), .foregroundColor: tint]))
            if !marked.characters.isEmpty {
                piece.append(NSAttributedString(string: " ", attributes: [.font: body, .foregroundColor: UIColor.label]))
            }
        }
        piece.append(inline(marked, font: body, color: .label, opensImages: opensImages))
        let assembly = Assembly()
        assembly.add(piece, style: Self.style(), mark: nil, trailingLeading: body.leading, separatorCopy: "\n")
        return assembly.output()
    }

    func markdown(_ blocks: [ChatMarkdownBlock], isMuted: Bool) -> Output {
        let assembly = Assembly()
        let indent = typography.scaled(18)
        let body = typography.font(.body)
        for (index, block) in blocks.enumerated() {
            let gap = gap(before: index, in: blocks)
            let separator = block.blankLineBefore ? "\n\n" : "\n"
            let barsX: CGFloat =
                if block.listDepth == 0 {
                    0
                } else if case .listItem = block.kind {
                    CGFloat(block.listDepth - 1) * indent
                } else {
                    CGFloat(block.listDepth) * indent
                }
            let x = barsX + CGFloat(block.quoteDepth) * Self.quoteStep
            let color: UIColor = block.quoteDepth > 0 || isMuted ? .secondaryLabel : .label
            func add(
                _ piece: NSAttributedString, _ style: NSMutableParagraphStyle, _ kind: ChatSelectableBlockMark.Kind,
                leading: CGFloat, separatorCopy: String
            ) {
                let mark = ChatSelectableBlockMark(
                    index: index, kind: kind, barsX: barsX, quoteDepth: block.quoteDepth, contentX: x,
                    trailingLeading: leading)
                assembly.add(piece, style: style, mark: mark, trailingLeading: leading, separatorCopy: separatorCopy)
            }
            switch block.kind {
            case .paragraph:
                add(
                    blockText(block, font: body, color: color), Self.style(indent: x, before: gap), .text,
                    leading: body.leading, separatorCopy: separator)
            case .heading(let level):
                let font = headingFont(level)
                add(
                    blockText(block, font: font, color: color), Self.style(indent: x, before: gap), .text,
                    leading: font.leading, separatorCopy: separator)
            case .listItem(let marker):
                let (markerText, markerWidth) = markerPiece(marker)
                let column = max(indent - 6, markerWidth)
                let style = Self.style(indent: x + column + 6, before: gap)
                style.firstLineHeadIndent = x + column - markerWidth
                style.tabStops = [NSTextTab(textAlignment: .natural, location: x + column + 6)]
                let piece = NSMutableAttributedString(attributedString: markerText)
                piece.append(NSAttributedString(string: "\t", attributes: [.font: body, .chatSelectableCopy: " "]))
                piece.append(blockText(block, font: body, color: color))
                add(piece, style, .text, leading: body.leading, separatorCopy: separator)
            case .code(let language):
                let padding = Self.codePadding
                let codeFont = typography.font(.footnote, monospaced: true)
                if let language, !language.isEmpty {
                    let labelFont = typography.font(.caption2, weight: .medium)
                    let labelStyle = Self.style(indent: x + padding, before: gap + padding, after: 4)
                    labelStyle.tailIndent = -padding
                    let label = NSAttributedString(
                        string: language,
                        attributes: [
                            .font: labelFont, .foregroundColor: UIColor.secondaryLabel, .chatSelectableCopy: "",
                        ])
                    add(label, labelStyle, .code, leading: labelFont.leading, separatorCopy: separator)
                    let codeStyle = Self.style(indent: x + padding, after: padding)
                    codeStyle.tailIndent = -padding
                    add(
                        codeText(block, font: codeFont, color: color), codeStyle, .code, leading: codeFont.leading,
                        separatorCopy: "\n")
                } else {
                    let style = Self.style(indent: x + padding, before: gap + padding, after: padding)
                    style.tailIndent = -padding
                    add(
                        codeText(block, font: codeFont, color: color), style, .code, leading: codeFont.leading,
                        separatorCopy: separator)
                }
            case .table:
                let style = Self.style(indent: x, before: gap)
                if let table = block.table {
                    let render = renderTable
                    let attachment = ChatSelectableTableAttachment { width in render(table, width) }
                    let piece = NSMutableAttributedString(attachment: attachment)
                    piece.addAttributes(
                        [.font: UIFont.systemFont(ofSize: 1), .chatSelectableCopy: block.text],
                        range: NSRange(location: 0, length: piece.length))
                    add(piece, style, .text, leading: 0, separatorCopy: separator)
                } else {
                    add(plain(block.text, font: body, color: color), style, .text, leading: body.leading, separatorCopy: separator)
                }
            case .math(let latex):
                let style = Self.style(indent: x, before: gap)
                if ChatMathRenderer.drawing(latex, size: body.pointSize, isDisplay: true) != nil {
                    let attachment = ChatSelectableTableAttachment { width in
                        ChatMathRenderer.displayImage(latex, size: body.pointSize, color: color, fitting: width)
                    }
                    let piece = NSMutableAttributedString(attachment: attachment)
                    piece.addAttributes(
                        [.font: UIFont.systemFont(ofSize: 1), .chatSelectableCopy: block.text],
                        range: NSRange(location: 0, length: piece.length))
                    add(piece, style, .text, leading: 0, separatorCopy: separator)
                } else {
                    let font = typography.font(.footnote, monospaced: true)
                    add(
                        plain(block.text, font: font, color: color), style, .text, leading: font.leading,
                        separatorCopy: separator)
                }
            case .thematicBreak:
                let height = 1 / max(displayScale, 1) + 8
                let style = Self.style(indent: x, before: gap)
                style.minimumLineHeight = height
                style.maximumLineHeight = height
                let piece = NSAttributedString(
                    string: "\u{200B}", attributes: [.font: UIFont.systemFont(ofSize: 1), .chatSelectableCopy: ""])
                add(piece, style, .rule, leading: 0, separatorCopy: separator)
            case .html:
                add(
                    plain(block.text, font: body, color: color), Self.style(indent: x, before: gap), .text,
                    leading: body.leading, separatorCopy: separator)
            }
        }
        return assembly.output()
    }

    private func gap(before index: Int, in blocks: [ChatMarkdownBlock]) -> CGFloat {
        guard index > 0 else { return 0 }
        let block = blocks[index]
        guard block.blankLineBefore else { return typography.scaled(4) }
        if case .heading = blocks[index - 1].kind { return typography.scaled(12) }
        if case .heading = block.kind { return typography.scaled(24) }
        return typography.scaled(16)
    }

    private func headingFont(_ level: Int) -> UIFont {
        Self.headingFont(level, typography: typography)
    }

    private func blockText(_ block: ChatMarkdownBlock, font: UIFont, color: UIColor) -> NSAttributedString {
        let content =
            opensFiles && block.hasFileLinks ? ChatFileLink.enabling(in: block.content, enabled: true) : block.content
        return inline(content, font: font, color: color, opensImages: opensImages && block.hasImageLinks)
    }

    private func codeText(_ block: ChatMarkdownBlock, font: UIFont, color: UIColor) -> NSAttributedString {
        let base = opensFiles && block.hasFileLinks ? block.styledContentWithFileLinks : block.content
        let content = ChatMarkdownView.codeText(base, opensImages: opensImages && block.hasImageLinks)
        let result = NSMutableAttributedString()
        for run in content.runs {
            result.append(
                NSAttributedString(
                    string: Self.lineSeparated(String(content[run.range].characters)),
                    attributes: [.font: font, .foregroundColor: run.link != nil ? tint : color]))
        }
        return result
    }

    private func markerPiece(_ marker: String) -> (NSAttributedString, CGFloat) {
        let symbol: String? =
            switch marker {
            case ChatMarkdownBlock.openTask: "square"
            case ChatMarkdownBlock.doneTask: "checkmark.square"
            default: nil
            }
        if let symbol {
            let configuration = UIImage.SymbolConfiguration(font: typography.font(.subheadline))
            let image = UIImage(systemName: symbol, withConfiguration: configuration)?
                .withTintColor(.secondaryLabel, renderingMode: .alwaysOriginal)
            let piece = NSMutableAttributedString(attachment: NSTextAttachment(image: image ?? UIImage()))
            piece.addAttributes(
                [.font: typography.digitsFont(.body), .chatSelectableCopy: marker],
                range: NSRange(location: 0, length: piece.length))
            return (piece, image?.size.width ?? 0)
        }
        let piece = NSAttributedString(
            string: marker,
            attributes: [.font: typography.digitsFont(.body), .foregroundColor: UIColor.secondaryLabel])
        return (piece, ceil(piece.size().width))
    }

    private func plain(_ text: String, font: UIFont, color: UIColor) -> NSAttributedString {
        NSAttributedString(string: Self.lineSeparated(text), attributes: [.font: font, .foregroundColor: color])
    }

    private func inline(
        _ content: AttributedString, font: UIFont, color: UIColor, opensImages: Bool
    ) -> NSAttributedString {
        let hasLinks = content.runs.contains { run in
            run.link != nil || (opensImages && run[ChatImageLink.PathAttribute.self] != nil)
        }
        let result = NSMutableAttributedString()
        var previousPath: String?
        for run in content.runs {
            let intent = run.inlinePresentationIntent ?? []
            var runFont = font
            if intent.contains(.stronglyEmphasized) { runFont = Self.weighted(runFont, .bold) }
            if intent.contains(.emphasized) { runFont = Self.italic(runFont) }
            if intent.contains(.code) { runFont = Self.monospaced(runFont) }
            if run.link == nil, let mark = run[ChatMathAttribute.self],
                let formula = ChatMathRenderer.inlineAttachment(
                    mark.formula.latex, font: runFont, color: color, hasLinks: hasLinks)
            {
                let piece = NSMutableAttributedString(attributedString: formula)
                piece.addAttribute(
                    .chatSelectableCopy, value: mark.formula.source, range: NSRange(location: 0, length: piece.length))
                result.append(piece)
                previousPath = nil
                continue
            }
            let path = opensImages ? run[ChatImageLink.PathAttribute.self] : nil
            var attributes: [NSAttributedString.Key: Any] = [.font: runFont, .foregroundColor: color]
            if intent.contains(.strikethrough) {
                attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            }
            if intent.contains(.code), path == nil {
                attributes[.backgroundColor] = UIColor.tertiarySystemFill
            }
            if run.link != nil || path != nil {
                attributes[.foregroundColor] = tint
            }
            if let path, path != previousPath {
                let symbol = ChatImageLink.mediaKind(for: path) == .video ? "film" : "photo"
                let image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(font: runFont))?
                    .withTintColor(tint, renderingMode: .alwaysOriginal)
                let marker = NSMutableAttributedString(attachment: NSTextAttachment(image: image ?? UIImage()))
                marker.append(NSAttributedString(string: "\u{00A0}"))
                marker.addAttributes(
                    [.font: runFont, .foregroundColor: tint, .chatSelectableCopy: ""],
                    range: NSRange(location: 0, length: marker.length))
                result.append(marker)
            }
            previousPath = path
            result.append(
                NSAttributedString(
                    string: Self.lineSeparated(String(content[run.range].characters)), attributes: attributes))
        }
        return result
    }

    private static func style(indent: CGFloat = 0, before: CGFloat = 0, after: CGFloat = 0) -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.firstLineHeadIndent = indent
        style.headIndent = indent
        style.paragraphSpacingBefore = before
        style.paragraphSpacing = after
        style.lineBreakStrategy = .standard
        return style
    }

    private static func lineSeparated(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\u{2028}").replacingOccurrences(of: "\n", with: "\u{2028}")
    }

    private static func weighted(_ font: UIFont, _ weight: UIFont.Weight) -> UIFont {
        let descriptor = font.fontDescriptor.addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: weight]])
        return UIFont(descriptor: descriptor, size: 0)
    }

    private static func italic(_ font: UIFont) -> UIFont {
        let traits = font.fontDescriptor.symbolicTraits.union(.traitItalic)
        guard let descriptor = font.fontDescriptor.withSymbolicTraits(traits) else { return font }
        return UIFont(descriptor: descriptor, size: 0)
    }

    private static func monospaced(_ font: UIFont) -> UIFont {
        guard let descriptor = font.fontDescriptor.withDesign(.monospaced) else { return font }
        return UIFont(descriptor: descriptor, size: 0)
    }

    static func copiedText(_ text: NSAttributedString, in range: NSRange) -> String {
        var result = ""
        let string = text.string as NSString
        text.enumerateAttribute(.chatSelectableCopy, in: range) { value, run, _ in
            if let replacement = value as? String {
                result += replacement
            } else {
                result += string.substring(with: run)
            }
        }
        return result.replacingOccurrences(of: "\u{2028}", with: "\n").replacingOccurrences(of: "\u{FFFC}", with: "")
    }

    static func render(_ table: ChatMarkdownBlock.Table, width: CGFloat, environment: EnvironmentValues) -> UIImage? {
        let renderer = ImageRenderer(
            content: ChatMarkdownTableView(table: table, scrolls: false).environment(\.self, environment))
        renderer.proposedSize = ProposedViewSize(width: width, height: nil)
        renderer.scale = environment.displayScale
        guard let image = renderer.uiImage, image.size.width > 0, image.size.height > 0 else { return nil }
        guard image.size.width > width + 0.5 else { return image }
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        format.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: image.size.height), format: format).image { _ in
            image.draw(at: .zero)
        }
    }
}
