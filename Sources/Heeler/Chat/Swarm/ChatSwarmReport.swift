import HeelerChatCore
import HeelerCore
import HeelerDomain
import SwiftUI
import UIKit

extension AgySwarmPost {
    var readableText: String { body.isEmpty ? text : body }
    var reportText: String { report ?? readableText }
}

struct ChatSwarmReportText: Equatable, Sendable {
    struct Part: Identifiable, Equatable, Sendable {
        let id: Int
        let blocks: [ChatMarkdownBlock]
        let posts: [Int]
    }

    let parts: [Part]
    let images: [ChatSwarmShot]

    init(body: String, known: [Int]) {
        let (text, shots) = ChatSwarmShotLines.split(body)
        let blocks = ChatMarkdown.blocks(from: text)
        let known = Set(known)
        var parts: [Part] = []
        var pending: [ChatMarkdownBlock] = []
        for block in blocks {
            pending.append(contentsOf: ChatSwarmPostLinks.marking([block], known: known))
            let posts = known.isEmpty ? [] : ChatSwarmPostLinks.numbers(in: [block]).intersection(known).sorted()
            if !posts.isEmpty {
                parts.append(Part(id: parts.count, blocks: pending, posts: posts))
                pending = []
            }
        }
        if !pending.isEmpty { parts.append(Part(id: parts.count, blocks: pending, posts: [])) }
        self.parts = parts
        images = shots + Self.images(in: blocks).filter { path in !shots.contains { $0.path == path } }
            .map { ChatSwarmShot(path: $0) }
    }

    private static func images(in blocks: [ChatMarkdownBlock]) -> [String] {
        var paths: [String] = []
        for block in blocks {
            var contents: [AttributedString] = block.hasImageLinks ? [block.content] : []
            if let table = block.table, table.hasImageLinks {
                contents.append(contentsOf: table.rows.joined())
            }
            for content in contents {
                for reference in ChatImageLink.references(in: content)
                where reference.mediaKind == .image && ChatSwarmShotLines.namesFile(reference.path)
                    && !paths.contains(reference.path)
                {
                    paths.append(reference.path)
                }
            }
        }
        return paths
    }
}

@MainActor
final class ChatSwarmReportTexts {
    struct Key: Hashable, Sendable {
        let swarm: String
        let seq: Int
    }

    static let shared = ChatSwarmReportTexts()

    private static let capacity = 60

    private var kept: [Key: ChatSwarmReportText] = [:]
    private var order: [Key] = []
    private var running: [Key: Task<ChatSwarmReportText, Never>] = [:]

    func text(for key: Key) -> ChatSwarmReportText? {
        kept[key]
    }

    func load(_ post: AgySwarmPost, key: Key) async -> ChatSwarmReportText {
        if let text = kept[key] {
            order.removeAll { $0 == key }
            order.append(key)
            return text
        }
        let task: Task<ChatSwarmReportText, Never>
        if let started = running[key] {
            task = started
        } else {
            let body = post.reportText
            let citations = post.citations
            task = Task.detached(priority: .userInitiated) {
                ChatSwarmReportText(body: body, known: citations)
            }
            running[key] = task
        }
        let text = await task.value
        running[key] = nil
        if kept.updateValue(text, forKey: key) == nil { order.append(key) }
        while order.count > Self.capacity { kept[order.removeFirst()] = nil }
        return text
    }
}

struct ChatSwarmReportOpeners: Equatable, Sendable {
    private let offersFiles: Bool
    private let previewsFiles: Bool
    private let thumbnails: ObjectIdentifier?

    @MainActor
    init(_ actions: ChatSwarmPanelActions) {
        offersFiles = actions.timeline.offersFiles
        previewsFiles = actions.timeline.previewFile != nil
        thumbnails = actions.timeline.thumbnails.map { ObjectIdentifier($0) }
    }
}

struct ChatSwarmLinks: ViewModifier {
    let actions: ChatSwarmPanelActions

    func body(content: Content) -> some View {
        let timeline = actions.timeline
        let openImage = actions.openImage
        content
            .environment(
                \.chatImageOpener,
                ChatImageOpener { path, title in
                    if ChatImageLink.mediaKind(for: path) == .video, let preview = timeline.previewFile {
                        preview(path, title)
                    } else {
                        openImage(ChatSwarmShot(path: path), timeline.thumbnails?.image(of: path))
                    }
                }
            )
            .environment(\.chatFileOpener, timeline.offersFiles ? timeline.previewFile : nil)
            .environment(\.chatHostLinkOpener, ChatHostLinkOpener(open: timeline.openHostLink))
    }
}

struct ChatSwarmReportView: View, Equatable {
    let post: AgySwarmPost
    let key: ChatSwarmReportTexts.Key
    let owner: String
    let isMuted: Bool
    let shotHeight: CGFloat
    let columnWidth: CGFloat
    let openers: ChatSwarmReportOpeners
    let swarm: ChatSwarmModel
    let panel: ChatSwarmPanelState
    let actions: ChatSwarmPanelActions
    let font: ChatFontOption
    let commands: ChatSwarmTaskCommands
    let scroller: ChatSwarmScroller
    @State private var loaded: ChatSwarmReportText?
    @ScaledMetric(relativeTo: .body) private var nextLineGap: CGFloat = 4
    @ScaledMetric(relativeTo: .body) private var blankLineGap: CGFloat = 16
    @ScaledMetric(relativeTo: .body) private var aboveHeadingGap: CGFloat = 24
    @ScaledMetric(relativeTo: .body) private var belowHeadingGap: CGFloat = 12
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.key == rhs.key && lhs.owner == rhs.owner && lhs.isMuted == rhs.isMuted
            && lhs.shotHeight == rhs.shotHeight && lhs.columnWidth == rhs.columnWidth
            && lhs.openers == rhs.openers && lhs.font == rhs.font
    }

    var body: some View {
        let text = loaded ?? ChatSwarmReportTexts.shared.text(for: key)
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if let text {
                    parts(text.parts)
                } else {
                    Text(verbatim: post.reportText)
                        .font(.body)
                        .foregroundStyle(isMuted ? .secondary : .primary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.contextMenuPreview, .rect(cornerRadius: 10))
            .contextMenu {
                Button("Copy", systemImage: "doc.on.doc", action: copy)
                Button("Select Text", systemImage: "selection.pin.in.out", action: selectText)
            } preview: {
                ChatSwarmReportExcerpt(text: post.preview.isEmpty ? post.reportText : post.preview, font: font)
            }
            if let images = text?.images, !images.isEmpty {
                ChatSwarmShots(
                    shots: images, thumbnails: actions.timeline.thumbnails, height: shotHeight,
                    columnWidth: columnWidth, open: { actions.openImage($0, $1) }
                )
                .padding(.top, 10)
            }
        }
        .modifier(ChatSwarmLinks(actions: actions))
        .task(id: key) {
            loaded = await ChatSwarmReportTexts.shared.load(post, key: key)
        }
    }

    private func parts(_ parts: [ChatSwarmReportText.Part]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(parts) { @Sendable part in
                MainActorContent {
                    ChatMarkdownView(
                        blocks: part.blocks, isMuted: isMuted, hang: ChatSwarmMetrics.hang(at: dynamicTypeSize),
                        scrollsCode: true
                    )
                    .padding(.top, gap(before: part.id, in: parts))
                    .environment(\.chatPostOpener, { seq in commands.toggleQuote(quoteKey(part.id, seq)) })
                    .accessibilityAction(named: Text("Copy"), copy)
                    .accessibilityAction(named: Text("Select Text"), selectText)
                    quotes(in: part)
                }
            }
        }
    }

    @ViewBuilder
    private func quotes(in part: ChatSwarmReportText.Part) -> some View {
        let open = part.posts.filter { panel.openQuotes.contains(quoteKey(part.id, $0)) }
        ForEach(open, id: \.self) { @Sendable seq in
            MainActorContent {
                if let quoted = swarm.post(seq) {
                    ChatSwarmReportQuote(
                        post: quoted, key: quoteKey(part.id, seq), panel: panel, commands: commands, scroller: scroller)
                        .transition(.opacity)
                }
            }
        }
    }

    private func quoteKey(_ part: Int, _ seq: Int) -> String {
        "\(owner)-\(part)-\(seq)"
    }

    private func gap(before index: Int, in parts: [ChatSwarmReportText.Part]) -> CGFloat {
        guard index > 0, let first = parts[index].blocks.first, let last = parts[index - 1].blocks.last else {
            return 0
        }
        guard first.blankLineBefore else { return nextLineGap }
        if case .heading = last.kind { return belowHeadingGap }
        if case .heading = first.kind { return aboveHeadingGap }
        return blankLineGap
    }

    private func copy() {
        UIPasteboard.general.string = post.reportText
    }

    private func selectText() {
        scroller.selectText(post.reportText, size: dynamicTypeSize, font: font)
    }
}

private struct ChatSwarmReportExcerpt: View {
    let text: String
    let font: ChatFontOption

    var body: some View {
        Text(verbatim: text)
            .font(.body)
            .fontDesign(font.design)
            .lineLimit(6)
            .padding(16)
            .frame(maxWidth: 320, alignment: .leading)
    }
}

private struct ChatSwarmReportQuote: View {
    let post: AgySwarmPost
    let key: String
    let panel: ChatSwarmPanelState
    let commands: ChatSwarmTaskCommands
    let scroller: ChatSwarmScroller
    @State private var folds = false

    private static let foldedLines = 4

    var body: some View {
        let textKey = "quote-\(key)"
        let isOpen = panel.openTexts.contains(textKey)
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: heading)
                .font(.footnote)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            ChatSwarmText(
                source: post.readableText, id: textKey, isOpen: isOpen, foldedTo: Self.foldedLines,
                textStyle: .subheadline, known: [], foldable: { folds = $0 })
            if folds {
                ChatSwarmFoldButton(isOpen: isOpen) {
                    commands.toggleText(textKey, row: .text(textKey))
                }
                .padding(.bottom, -6)
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 12)
        .background(ThemeVeil.strip, in: .rect(cornerRadius: 10))
        .padding(.top, 6)
        .padding(.bottom, 8)
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named(ChatSwarmSpace.content))
        } action: { frame in
            scroller.moved(.text(textKey), to: frame)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.swarm.quote.\(post.seq)")
    }

    private var heading: String {
        var heading = "#\(post.seq) \(post.isAgent ? String(localized: "Agent") : post.author)"
        if let recipients = ChatSwarmRecipients.text(of: post) { heading += " → \(recipients)" }
        if let date = post.date { heading += " · \(ChatSwarmTime.moment(date, now: .now))" }
        return heading
    }
}
