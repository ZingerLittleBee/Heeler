import SwiftUI
import UIKit
import HeelerCore
import HeelerChatCore

/// An assistant message's Markdown, one block at a time: paragraphs and
/// headings as text, list items after their markers, quotes with a bar,
/// code in a monospaced box and tables in aligned, wrapping columns.
/// Only tables too wide for the available space scroll horizontally.
///
/// Blocks sit on the next line or a blank line apart wherever Claude Code's
/// terminal puts them. A blank line before a heading is wider and one after
/// it narrower, so a heading stays with the text it introduces.
struct ChatMarkdownView: View {
    let blocks: [ChatMarkdownBlock]
    /// Text that reads as the process rather than the answer, in the
    /// secondary color as quotes are.
    var isMuted = false
    var hang: ChatMarkdownHang? = nil
    var lineBudget: Int? = nil
    var scrollsCode = false
    var textStyle = Font.TextStyle.body
    var fold: ChatMarkdownFold? = nil
    @ScaledMetric(relativeTo: .body) private var nextLineGap: CGFloat = 4
    @ScaledMetric(relativeTo: .body) private var blankLineGap: CGFloat = 16
    @ScaledMetric(relativeTo: .body) private var aboveHeadingGap: CGFloat = 24
    @ScaledMetric(relativeTo: .body) private var belowHeadingGap: CGFloat = 12
    @Environment(\.chatImageOpener) private var imageOpener

    var body: some View {
        let _ = PerfTrace.count("ChatMarkdownView.body")
        let _ = PerfTrace.count("ChatMarkdownView.blocks", blocks.count)
        if let lineBudget, fold == nil {
            ChatMarkdownBudgetView(
                blocks: blocks, isMuted: isMuted, hang: hang, lineBudget: lineBudget,
                scrollsCode: scrollsCode, textStyle: textStyle)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(0..<visibleCount, id: \.self) { @Sendable index in
                    MainActorContent {
                        ChatMarkdownBlockView(
                            block: blocks[index], isMuted: isMuted, hang: hang,
                            scrollsCode: scrollsCode, textStyle: textStyle,
                            lineLimit: lineLimit(at: index),
                            shownCharacters: fold?.lastBlock == index ? fold?.shownCharacters : nil
                        )
                        .padding(.top, gap(before: index))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .chatMessageLinks(opener: imageOpener)
        }
    }

    private var visibleCount: Int {
        guard let fold else { return blocks.count }
        return min(max(fold.lastBlock + 1, 0), blocks.count)
    }

    private func lineLimit(at index: Int) -> Int? {
        guard let fold, fold.lastBlock == index else { return nil }
        return fold.lineLimit
    }

    private func gap(before index: Int) -> CGFloat {
        guard index > 0 else { return 0 }
        let block = blocks[index]
        guard block.blankLineBefore else { return nextLineGap }
        if case .heading = blocks[index - 1].kind {
            return belowHeadingGap
        }
        if case .heading = block.kind {
            return aboveHeadingGap
        }
        return blankLineGap
    }

    nonisolated static func boldingStrongEmphasis(_ content: AttributedString, in font: Font) -> AttributedString {
        ChatMarkdown.boldingStrongEmphasis(content, in: font)
    }

    nonisolated static func tintingCode(_ content: AttributedString, opensImages: Bool = false) -> AttributedString {
        ChatMarkdown.tintingCode(content, opensImages: opensImages)
    }

    nonisolated static func headingFont(_ level: Int) -> Font {
        ChatMarkdown.headingFont(level)
    }

    nonisolated static func styled(_ content: AttributedString, in font: Font, opensImages: Bool = false)
        -> AttributedString
    {
        ChatMarkdown.styled(content, in: font, opensImages: opensImages)
    }

    nonisolated static func clearing(_ content: AttributedString, after shown: Int?) -> AttributedString {
        guard let shown, shown > 0, let last = content.characters.index(
            content.startIndex, offsetBy: shown - 1, limitedBy: content.endIndex), last < content.endIndex
        else { return content }
        var result = content
        result[content.runs[last].range.upperBound...].backgroundColor = nil
        return result
    }

    /// A code block's content as its box draws it: as written, and where
    /// Chat can open images, each line that is a path to one a link in the
    /// tint color. The line keeps the block's face and gets no photo
    /// symbol, so the block's lines stay aligned.
    nonisolated static func codeText(_ content: AttributedString, opensImages: Bool) -> AttributedString {
        guard opensImages else { return content }
        var result = content
        for run in content.runs {
            if let path = run[ChatImageLink.PathAttribute.self] {
                result[run.range].link = ChatImageLink.url(
                    for: path, title: run[ChatImageLink.TitleAttribute.self])
            }
        }
        return result
    }

    /// The content as a text block draws it in `font`: `styled`, with a
    /// photo symbol before each path that opens an image, so the link reads
    /// as a picture rather than as code or a web page.
    static func text(
        _ content: AttributedString, in font: Font, opensImages: Bool, shownCharacters: Int? = nil
    ) -> Text {
        let span = PerfTrace.begin("chat.markdown.text")
        defer { PerfTrace.end(span) }
        let styled = clearing(styled(content, in: font, opensImages: opensImages), after: shownCharacters)
        guard opensImages, styled.runs.contains(where: { $0[ChatImageLink.PathAttribute.self] != nil }) else {
            return Text(styled)
        }
        var pieces: [Text] = []
        var chunk = AttributedString()
        var previousPath: String?
        for run in styled.runs {
            let path = run[ChatImageLink.PathAttribute.self]
            if let path, path != previousPath {
                if !chunk.characters.isEmpty { pieces.append(Text(chunk)) }
                chunk = AttributedString()
                // A no-break space keeps the symbol on its path's line.
                let symbol = ChatImageLink.mediaKind(for: path) == .video ? "film" : "photo"
                pieces.append(Text("\(Image(systemName: symbol))\u{00A0}").foregroundStyle(.tint))
            }
            previousPath = path
            chunk.append(styled[run.range])
        }
        if !chunk.characters.isEmpty { pieces.append(Text(chunk)) }
        return pieces.reduce(Text(verbatim: "")) { Text("\($0)\($1)") }
    }
}

struct ChatMarkdownHang: Hashable {
    var bulletCenter: CGFloat
    var numberTrailing: CGFloat
    var textIndent: CGFloat = 0
    var depthStep: CGFloat = 18

    func indent(at depth: Int) -> CGFloat {
        textIndent + CGFloat(depth - 1) * depthStep
    }
}

struct ChatMarkdownFold: Hashable {
    var lastBlock: Int
    var lineLimit: Int? = nil
    var shownCharacters: Int? = nil
}

private struct ChatMarkdownBudgetView: View {
    let blocks: [ChatMarkdownBlock]
    let isMuted: Bool
    let hang: ChatMarkdownHang?
    let lineBudget: Int
    let scrollsCode: Bool
    let textStyle: Font.TextStyle
    @State private var width: CGFloat = 0
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.legibilityWeight) private var legibilityWeight
    @Environment(\.chatFont) private var chatFont

    var body: some View {
        ChatMarkdownView(
            blocks: blocks, isMuted: isMuted, hang: hang, scrollsCode: scrollsCode,
            textStyle: textStyle, fold: fold
        )
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            width = newWidth
        }
    }

    private var fold: ChatMarkdownFold {
        let whole = ChatMarkdownFold(lastBlock: blocks.count - 1)
        guard width > 0 else {
            return blocks.isEmpty ? whole : ChatMarkdownFold(lastBlock: 0, lineLimit: lineBudget)
        }
        let meter = ChatMarkdownLineMeter(
            typography: ChatMarkdownLineMeter.typography(
                size: typeSize, weight: legibilityWeight, font: chatFont),
            textStyle: textStyle, width: width, hang: hang, scrollsCode: scrollsCode)
        return meter.fold(blocks, over: lineBudget, to: lineBudget) ?? whole
    }
}

/// Opens an image file a message names, by its path as written
/// (`ChatImageLink`). Rows that can open images put one in the environment.
struct ChatImageOpener {
    let open: @MainActor (String, String?) -> Void

    init(open: @escaping @MainActor (String, String?) -> Void) {
        self.open = open
    }

    init(open: @escaping @MainActor (String) -> Void) {
        self.open = { path, _ in open(path) }
    }
}

/// Opens a web link that names the Host's loopback interface, where the
/// browser would look on this device. False leaves the link to the browser.
/// Rows that can show a port preview put one in the environment.
struct ChatHostLinkOpener {
    let open: @MainActor (URL) -> Bool
}

extension EnvironmentValues {
    @Entry var chatImageOpener: ChatImageOpener? = nil
    @Entry var chatFileOpener: (@MainActor (String, String?) -> Void)? = nil
    @Entry var chatHostLinkOpener: ChatHostLinkOpener? = nil
    @Entry var chatPostOpener: (@MainActor (Int) -> Void)? = nil
    /// Whether VoiceOver reads the Markdown within one element, as a Chat
    /// message (`accessibilityElement(children: .combine)`). That element
    /// leaves out what a scroll view holds.
    @Entry var chatMarkdownReadsAsOne = false
}

extension View {
    /// What links in message text do: web links that pass `ChatLinkPolicy`
    /// open in the browser, or in a port preview when they name the Host's
    /// own loopback interface, and image paths in Chat's preview; nothing
    /// else the model wrote acts on the phone.
    func chatMessageLinks(opener: ChatImageOpener?) -> some View {
        modifier(ChatMessageLinks(imageOpener: opener))
    }
}

private struct ChatMessageLinks: ViewModifier {
    let imageOpener: ChatImageOpener?
    @Environment(\.chatFileOpener) private var fileOpener
    @Environment(\.chatHostLinkOpener) private var hostLinkOpener
    @Environment(\.chatPostOpener) private var postOpener

    func body(content: Content) -> some View {
        content.environment(\.openURL, OpenURLAction { url in
            if let post = ChatSwarmPostLinks.post(in: url) {
                postOpener?(post)
                return postOpener == nil ? .discarded : .handled
            }
            if url.scheme == "heeler-chat-file", let fileOpener,
                let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "path" })?.value {
                fileOpener(path, nil)
                return .handled
            }
            if let reference = ChatImageLink.opening(url) {
                imageOpener?.open(reference.path, reference.title)
                return imageOpener == nil ? .discarded : .handled
            }
            guard ChatLinkPolicy.allows(url) else { return .discarded }
            if let hostLinkOpener, hostLinkOpener.open(url) { return .handled }
            return .systemAction
        })
    }
}

private struct ChatMarkdownBlockView: View {
    @Environment(\.chatFileOpener) private var fileOpener
    @Environment(\.themeColors) private var themeColors
    @Environment(\.displayScale) private var displayScale
    let block: ChatMarkdownBlock
    let isMuted: Bool
    let hang: ChatMarkdownHang?
    let scrollsCode: Bool
    let textStyle: Font.TextStyle
    let lineLimit: Int?
    let shownCharacters: Int?
    @ScaledMetric(relativeTo: .body) private var indent: CGFloat = 18
    @Environment(\.chatImageOpener) private var imageOpener
    @Environment(\.chatMarkdownReadsAsOne) private var readsAsOne
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(0..<block.quoteDepth, id: \.self) { @Sendable _ in
                MainActorContent {
                    Capsule()
                        .fill(Color(uiColor: .tertiaryLabel))
                        .frame(width: 3)
                }
            }
            content
                .foregroundStyle(block.quoteDepth > 0 || isMuted ? .secondary : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, leadingIndent)
        .transformEnvironment(\.lineLimit) { limit in
            if let lineLimit { limit = lineLimit }
        }
    }

    /// A list item's marker sits one level out from its text; a paragraph
    /// continuing an item lines up with that text.
    private var leadingIndent: CGFloat {
        guard block.listDepth > 0 else { return 0 }
        if let hang, block.quoteDepth == 0 {
            return hang.indent(at: block.listDepth)
        }
        if case .listItem = block.kind {
            return CGFloat(block.listDepth - 1) * indent
        }
        return CGFloat(block.listDepth) * indent
    }

    @ViewBuilder
    private var content: some View {
        switch block.kind {
        case .paragraph:
            styledText(in: bodyFont)
        case .heading(let level):
            styledText(in: usesBody ? ChatMarkdownView.headingFont(level) : bodyFont.weight(.bold))
                .accessibilityAddTraits(.isHeader)
        case .listItem(let marker):
            if let hang, block.quoteDepth == 0 {
                hangingItem(marker, hang: hang)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    markerView(marker)
                    styledText(in: bodyFont)
                }
            }
        case .code(let language) where scrollsCode:
            scrollingCode(language)
        case .code(let language):
            VStack(alignment: .leading, spacing: 4) {
                codeHeader(language)
                codeText
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(themeColors.raised, in: .rect(cornerRadius: 10))
        case .table:
            if let table = block.table {
                ChatMarkdownTableView(table: visible(table))
            } else {
                Text(verbatim: block.text).font(bodyFont)
            }
        case .thematicBreak:
            Rectangle()
                .fill(Color(uiColor: .separator))
                .frame(height: 1 / max(displayScale, 1))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
        case .html:
            Text(verbatim: block.text)
                .font(bodyFont)
        }
    }

    private var usesBody: Bool { textStyle == .body }

    private var bodyFont: Font {
        usesBody ? .body : .system(textStyle, design: nil)
    }

    private func codeHeader(_ language: String?) -> some View {
        HStack(alignment: .center, spacing: 0) {
            if let language, !language.isEmpty {
                Text(language)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            ChatCopyButton(source: block.codeSource ?? block.text, label: "Copy Code")
        }
    }

    private var codeText: some View {
        let baseContent = fileOpener != nil && block.hasFileLinks
            ? block.styledContentWithFileLinks : block.content
        return Text(ChatMarkdownView.codeText(baseContent, opensImages: imageOpener != nil && block.hasImageLinks))
            .font(.footnote.monospaced())
    }

    private func scrollingCode(_ language: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            codeHeader(language)
                .padding(.horizontal, 10)
            scrollingCodeText
        }
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(themeColors.raised)
        .clipShape(.rect(cornerRadius: 10))
    }

    @ViewBuilder
    private var scrollingCodeText: some View {
        let scroll = ScrollView(.horizontal) {
            codeText
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 10)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        if readsAsOne, voiceOverEnabled || UIAccessibility.isVoiceOverRunning {
            scroll.accessibilityRepresentation { codeText }
        } else {
            scroll
        }
    }

    private func visible(_ table: ChatMarkdownBlock.Table) -> ChatMarkdownBlock.Table {
        guard let lineLimit, lineLimit < table.rows.count else { return table }
        return ChatMarkdownBlock.Table(
            columns: table.columns, rows: Array(table.rows.prefix(max(lineLimit, 1))))
    }

    private func hangingItem(_ marker: String, hang: ChatMarkdownHang) -> some View {
        let isNumber = marker.first?.isNumber == true
        return Group {
            if block.content.characters.isEmpty {
                Text(verbatim: " ").font(bodyFont)
            } else {
                styledText(in: bodyFont)
            }
        }
        .overlay(alignment: .leadingFirstTextBaseline) {
            labelingTask(marker, on: markerText(marker).fixedSize())
                .accessibilitySortPriority(1)
                .alignmentGuide(.leading) { dimensions in
                    isNumber
                        ? dimensions.width + hang.numberTrailing
                        : dimensions.width / 2 + hang.bulletCenter
                }
        }
    }

    /// A bullet or number, or a task's box as a symbol, read-only, sized and
    /// set on the baseline like a bullet. The box's label goes on the view:
    /// on the `Text` it was lost where the marker is its own element, as in
    /// a GitHub description.
    private func markerView(_ marker: String) -> some View {
        labelingTask(marker, on: markerText(marker).frame(minWidth: indent - 6, alignment: .trailing))
    }

    private func markerText(_ marker: String) -> some View {
        let symbol: String? = switch marker {
        case ChatMarkdownBlock.openTask: "square"
        case ChatMarkdownBlock.doneTask: "checkmark.square"
        default: nil
        }
        return (symbol.map { Text(Image(systemName: $0)).font(.subheadline) } ?? Text(marker))
            .font(bodyFont.monospacedDigit())
            .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func labelingTask(_ marker: String, on view: some View) -> some View {
        switch marker {
        case ChatMarkdownBlock.openTask:
            view.accessibilityLabel(
                Text("Unchecked", comment: "VoiceOver: a task in a message's or description's checklist that is not done."))
        case ChatMarkdownBlock.doneTask:
            view.accessibilityLabel(
                Text("Checked", comment: "VoiceOver: a task in a message's or description's checklist that is done."))
        default:
            view
        }
    }

    @ViewBuilder
    private func styledText(in font: Font) -> some View {
        if imageOpener != nil, block.hasImageLinks {
            let baseContent = fileOpener != nil && block.hasFileLinks
                ? ChatFileLink.enabling(in: block.content, enabled: true) : block.content
            ChatMarkdownView.text(baseContent, in: font, opensImages: true, shownCharacters: shownCharacters)
                .font(font)
        } else if usesBody {
            let styled = fileOpener != nil && block.hasFileLinks
                ? block.styledContentWithFileLinks : block.styledContent
            Text(ChatMarkdownView.clearing(styled, after: shownCharacters))
                .font(font)
        } else {
            let styled = ChatMarkdownView.styled(block.content, in: font)
            let linked = fileOpener != nil && block.hasFileLinks
                ? ChatFileLink.enabling(in: styled, enabled: true) : styled
            Text(ChatMarkdownView.clearing(linked, after: shownCharacters))
                .font(font)
        }
    }
}

struct ChatMarkdownTableView: View {
    @Environment(\.chatFileOpener) private var fileOpener
    @Environment(\.themeColors) private var themeColors
    let table: ChatMarkdownBlock.Table
    var scrolls = true
    @ScaledMetric(relativeTo: .subheadline) private var minimumColumnWidth: CGFloat = 112
    @Environment(\.chatImageOpener) private var imageOpener
    @Environment(\.chatMarkdownReadsAsOne) private var readsAsOne
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

    var body: some View {
        Group {
            if scrolls {
                ViewThatFits(in: .horizontal) {
                    grid
                    scrollingGrid
                }
            } else {
                grid
            }
        }
        .clipShape(.rect(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color(uiColor: .separator), lineWidth: 0.5)
        }
    }

    @ViewBuilder
    private var scrollingGrid: some View {
        if readsAsOne, voiceOverEnabled || UIAccessibility.isVoiceOverRunning {
            ScrollView(.horizontal) { grid }
                .accessibilityRepresentation { grid }
        } else {
            ScrollView(.horizontal) { grid }
        }
    }

    private var grid: some View {
        ChatMarkdownTableLayout(columns: table.columns.count, minimumColumnWidth: minimumColumnWidth) {
            ForEach(table.rows.indices, id: \.self) { @Sendable row in
                MainActorContent {
                    ForEach(table.columns.indices, id: \.self) { @Sendable column in
                        MainActorContent {
                            let alignment = alignment(for: table.columns[column])
                            cellText(row: row, column: column)
                                .font(row == 0 ? .subheadline.weight(.semibold) : .subheadline)
                                .multilineTextAlignment(textAlignment(for: table.columns[column]))
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
                                .padding(8)
                                .background(row == 0 ? themeColors.raised : themeColors.background)
                                .overlay(alignment: .bottom) {
                                    Rectangle().fill(Color(uiColor: .separator)).frame(height: 0.5)
                                }
                                .overlay(alignment: .trailing) {
                                    Rectangle().fill(Color(uiColor: .separator)).frame(width: 0.5)
                                }
                                .modifier(ChatMarkdownTableCellAccessibility(table: table, row: row, column: column))
                        }
                    }
                }
            }
        }
    }

    private func cellText(row: Int, column: Int) -> Text {
        if imageOpener != nil, table.hasImageLinks {
            let cell = fileOpener != nil && table.hasFileLinks
                ? ChatFileLink.enabling(in: table.rows[row][column], enabled: true)
                : table.rows[row][column]
            return ChatMarkdownView.text(cell, in: .subheadline, opensImages: true)
        }
        let rows = fileOpener != nil && table.hasFileLinks ? table.styledRowsWithFileLinks : table.styledRows
        return Text(rows[row][column])
    }

    private func alignment(for column: ChatMarkdownBlock.Table.Alignment) -> Alignment {
        switch column {
        case .left: .topLeading
        case .center: .top
        case .right: .topTrailing
        }
    }

    private func textAlignment(for column: ChatMarkdownBlock.Table.Alignment) -> TextAlignment {
        switch column {
        case .left: .leading
        case .center: .center
        case .right: .trailing
        }
    }
}

/// How VoiceOver reads a table cell. A header cell names its column; it is
/// not a heading that starts a section, and with that trait every column
/// read as one, and a message holding a table as a heading. A value is read
/// after its column's name ("Route, exec"), as a data table's cells are, so
/// the header row, which those names repeat, is not read on its own. A
/// table of only a header row reads it as text.
private struct ChatMarkdownTableCellAccessibility: ViewModifier {
    let table: ChatMarkdownBlock.Table
    let row: Int
    let column: Int

    func body(content: Content) -> some View {
        let header = String(table.rows[0][column].characters).trimmingCharacters(in: .whitespaces)
        if row == 0 {
            content.accessibilityHidden(table.rows.count > 1)
        } else if header.isEmpty || table.rows[row][column].characters.isEmpty {
            content
        } else {
            content.accessibilityLabel { label in
                Text(verbatim: header)
                label
            }
        }
    }
}

/// Measures each cell with its column width before choosing a row height.
/// A long cell therefore wraps without changing the widths in other rows.
struct ChatMarkdownTableLayout: Layout {
    let columns: Int
    let minimumColumnWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = max(proposal.width ?? 0, CGFloat(columns) * minimumColumnWidth)
        return CGSize(width: width, height: rowHeights(width: width, subviews: subviews).reduce(0, +))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard columns > 0 else { return }
        let width = bounds.width / CGFloat(columns)
        let heights = rowHeights(width: bounds.width, subviews: subviews)
        var y = bounds.minY
        for (row, height) in heights.enumerated() {
            for column in 0..<columns {
                let index = row * columns + column
                guard subviews.indices.contains(index) else { continue }
                subviews[index].place(at: CGPoint(x: bounds.minX + CGFloat(column) * width, y: y),
                    anchor: .topLeading, proposal: ProposedViewSize(width: width, height: height))
            }
            y += height
        }
    }

    private func rowHeights(width: CGFloat, subviews: Subviews) -> [CGFloat] {
        guard columns > 0 else { return [] }
        let cellProposal = ProposedViewSize(width: width / CGFloat(columns), height: nil)
        return stride(from: 0, to: subviews.count, by: columns).map { start in
            subviews[start..<min(start + columns, subviews.count)]
                .map { $0.sizeThatFits(cellProposal).height }.max() ?? 0
        }
    }
}

struct ChatCopyButton: View {
    let source: String
    let label: LocalizedStringKey
    @State private var copied = false

    var body: some View {
        Button {
            UIPasteboard.general.string = source
            copied = true
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.borderless)
        .padding(.vertical, -10)
        .padding(.trailing, -10)
        .accessibilityLabel(copied ? "Copied" : label)
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }
}
