import SwiftUI
import HeelerChatCore
import HeelerDomain

struct ChatSwarmText: View {
    private struct Request: Equatable {
        var id: String
        var source: String
        var linked: Set<Int>?
    }

    private let source: String
    private let id: String
    private let isOpen: Bool
    private let foldsOver: Int
    private let foldedTo: Int
    private let hang: ChatMarkdownHang?
    private let isMuted: Bool
    private let textStyle: Font.TextStyle
    private let known: Set<Int>
    private let foldable: @MainActor (Bool) -> Void

    @State private var held: ChatSwarmParsedText?
    @State private var revision = 0
    @State private var width: CGFloat = 0
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.legibilityWeight) private var legibilityWeight
    @Environment(\.chatFont) private var chatFont

    init(
        source: String, id: String, isOpen: Bool, foldsOver: Int = 5, foldedTo: Int = 3,
        hang: ChatMarkdownHang? = nil, isMuted: Bool = false, textStyle: Font.TextStyle = .body,
        known: Set<Int>, foldable: @escaping @MainActor (Bool) -> Void
    ) {
        self.source = source
        self.id = id
        self.isOpen = isOpen
        self.foldsOver = foldsOver
        self.foldedTo = foldedTo
        self.hang = hang
        self.isMuted = isMuted
        self.textStyle = textStyle
        self.known = known
        self.foldable = foldable
    }

    private var store: ChatSwarmTextStore { .shared }

    var body: some View {
        let _ = revision
        let parsed = self.parsed
        let meter = self.meter
        let fold = parsed.map { $0.fold(meter, over: foldsOver, to: foldedTo) } ?? plainFold(meter)
        let folds: Bool? = meter.width > 0 ? fold != nil : nil
        Group {
            if let parsed {
                ChatMarkdownView(
                    blocks: parsed.blocks, isMuted: isMuted, hang: hang, scrollsCode: true,
                    textStyle: textStyle, fold: isOpen ? nil : fold)
            } else {
                plain(isFolded: !isOpen && fold != nil)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            width = newWidth
            store.remember(newWidth, for: ChatSwarmTextStore.WidthKey(textStyle: textStyle, hang: hang))
        }
        .onChange(of: folds, initial: true) { _, folds in
            if let folds { foldable(folds) }
        }
        .task(id: Request(id: id, source: source, linked: parsed?.numbers.map { $0.intersection(known) })) {
            let changed = await store.prepare(source, id: id, known: known)
            guard !Task.isCancelled else { return }
            let text = store.text(source, id: id)
            if changed || held !== text {
                held = text
                revision &+= 1
            }
        }
    }

    private var parsed: ChatSwarmParsedText? {
        if let held, held.source == source { return held }
        return store.text(source, id: id)
    }

    private var meter: ChatMarkdownLineMeter {
        let measured = width > 0
            ? width : store.width(for: ChatSwarmTextStore.WidthKey(textStyle: textStyle, hang: hang))
        return ChatMarkdownLineMeter(
            typography: ChatMarkdownLineMeter.typography(
                size: typeSize, weight: legibilityWeight, font: chatFont),
            textStyle: textStyle, width: measured, hang: hang, scrollsCode: true)
    }

    private func plainFold(_ meter: ChatMarkdownLineMeter) -> ChatMarkdownFold? {
        guard meter.width > 0 else { return ChatMarkdownFold(lastBlock: 0, lineLimit: foldedTo) }
        guard meter.lines(in: source, limit: foldsOver + 1) > foldsOver else { return nil }
        return ChatMarkdownFold(lastBlock: 0, lineLimit: foldedTo)
    }

    private func plain(isFolded: Bool) -> some View {
        Text(verbatim: isFolded ? String(source.prefix(2_000)) : source)
            .font(textStyle == .body ? .body : .system(textStyle, design: nil))
            .foregroundStyle(isMuted ? .secondary : .primary)
            .lineLimit(isFolded ? foldedTo : nil)
    }
}

@MainActor
final class ChatSwarmParsedText {
    private struct FoldKey: Hashable {
        var width: CGFloat
        var typography: ChatSelectableTypography
        var textStyle: Font.TextStyle
        var hang: ChatMarkdownHang?
        var over: Int
        var target: Int
    }

    private enum Fold {
        case whole
        case folded(ChatMarkdownFold)
    }

    private static let maximumFolds = 8

    let source: String
    let raw: [ChatMarkdownBlock]
    private(set) var blocks: [ChatMarkdownBlock]
    private(set) var linked: Set<Int> = []
    fileprivate(set) var numbers: Set<Int>?
    fileprivate var lastUse: Int
    private var folds: [FoldKey: Fold] = [:]

    fileprivate init(source: String, blocks: [ChatMarkdownBlock], lastUse: Int) {
        self.source = source
        self.raw = blocks
        self.blocks = blocks
        self.lastUse = lastUse
    }

    fileprivate func link(_ marked: [ChatMarkdownBlock], to posts: Set<Int>) {
        blocks = marked
        linked = posts
    }

    func fold(_ meter: ChatMarkdownLineMeter, over limit: Int, to target: Int) -> ChatMarkdownFold? {
        guard meter.width > 0 else { return ChatMarkdownFold(lastBlock: 0, lineLimit: target) }
        let key = FoldKey(
            width: meter.width, typography: meter.typography, textStyle: meter.textStyle, hang: meter.hang,
            over: limit, target: target)
        if let kept = folds[key] {
            return switch kept {
            case .whole: nil
            case .folded(let fold): fold
            }
        }
        let fold = meter.fold(raw, over: limit, to: target)
        if folds.count >= Self.maximumFolds { folds.removeAll(keepingCapacity: true) }
        folds[key] = fold.map(Fold.folded) ?? .whole
        return fold
    }
}

@MainActor
final class ChatSwarmTextStore {
    struct WidthKey: Hashable {
        var textStyle: Font.TextStyle
        var hang: ChatMarkdownHang?
    }

    static let shared = ChatSwarmTextStore()
    private static let capacity = 120

    private let parser = ChatSwarmMarkdownParser()
    private var texts: [String: ChatSwarmParsedText] = [:]
    private var widths: [WidthKey: CGFloat] = [:]
    private var tick = 0
    private var parses = 0

    func text(_ source: String, id: String) -> ChatSwarmParsedText? {
        guard let text = texts[Self.key(source, id: id)], text.source == source else { return nil }
        tick += 1
        text.lastUse = tick
        return text
    }

    func width(for key: WidthKey) -> CGFloat {
        widths[key] ?? 0
    }

    func remember(_ width: CGFloat, for key: WidthKey) {
        guard width > 0 else { return }
        if widths.count > 32 { widths.removeAll(keepingCapacity: true) }
        widths[key] = width
    }

    func prepare(_ source: String, id: String, known: Set<Int>) async -> Bool {
        var changed = false
        if text(source, id: id) == nil {
            parses += 1
            if parses > Self.capacity {
                parses = 1
                await parser.reset()
            }
            await parser.parseBatch([(key: Self.key(source, id: id), source: source)]) { [weak self] parsed in
                self?.receive(parsed)
            }
            changed = true
        }
        guard let text = text(source, id: id) else { return false }
        let numbers: Set<Int>
        if let known = text.numbers {
            numbers = known
        } else {
            numbers = await Self.numbers(in: text.raw)
            text.numbers = numbers
        }
        let targets = numbers.intersection(known)
        guard text.linked != targets else { return changed }
        let marked = targets.isEmpty ? text.raw : await Self.marking(text.raw, known: targets)
        text.link(marked, to: targets)
        return true
    }

    private func receive(_ parsed: [ChatSwarmMarkdownParser.Entry]) {
        for entry in parsed where texts[entry.key]?.source != entry.source {
            tick += 1
            texts[entry.key] = ChatSwarmParsedText(source: entry.source, blocks: entry.blocks, lastUse: tick)
        }
        while texts.count > Self.capacity,
            let oldest = texts.min(by: { $0.value.lastUse < $1.value.lastUse })
        {
            texts.removeValue(forKey: oldest.key)
        }
    }

    private static func key(_ source: String, id: String) -> String {
        "\(id)|\(source.utf8.count)"
    }

    private nonisolated static func numbers(in blocks: [ChatMarkdownBlock]) async -> Set<Int> {
        ChatSwarmPostLinks.numbers(in: blocks)
    }

    private nonisolated static func marking(
        _ blocks: [ChatMarkdownBlock], known: Set<Int>
    ) async -> [ChatMarkdownBlock] {
        ChatSwarmPostLinks.marking(blocks, known: known)
    }
}
