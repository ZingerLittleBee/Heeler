import HeelerChatCore
import HeelerCore
import HeelerDomain
import SwiftUI
import UIKit

@MainActor
final class ChatSwarmMessageContext {
    static let shotHeight: CGFloat = 112

    var swarm: ChatSwarmModel
    var panel: ChatSwarmPanelState
    var actions: ChatSwarmPanelActions
    var columnWidth: CGFloat = 342
    let chrome = ChatSwarmListChrome()

    var messages: ChatSwarmMessagesModel { panel.messages }

    init(swarm: ChatSwarmModel, panel: ChatSwarmPanelState, actions: ChatSwarmPanelActions) {
        self.swarm = swarm
        self.panel = panel
        self.actions = actions
    }

    func openMember(_ name: String, roundID: Int?) {
        panel.openMember(name, roundID: roundID, swarm: swarm)
    }

    func openImage(_ path: String, title: String?) {
        if ChatImageLink.mediaKind(for: path) == .video {
            actions.timeline.previewFile?(path, title)
        } else {
            actions.openImage(ChatSwarmShot(path: path), actions.timeline.thumbnails?.image(of: path))
        }
    }

    func folds(_ message: ChatSwarmMessage) -> Bool {
        messages.folds(message.post.seq) ?? message.isLong
    }
}

struct ChatSwarmMessageItemView: View {
    let item: ChatSwarmListItem<ChatSwarmMessageID, ChatSwarmMessageItem>
    let context: ChatSwarmMessageContext

    var body: some View {
        switch item.payload {
        case .day(let date):
            ChatSwarmDayLine(date: date)
        case .round(let title):
            ChatSwarmRoundLine(title: title)
        case .post(let message, let isDivided):
            ChatSwarmMessageRow(message: message, isDivided: isDivided, context: context)
        case .note(let note):
            ChatSwarmNoteLine(note: note)
        case .failure(let lastReadAt):
            ChatSwarmFailureLine(lastReadAt: lastReadAt)
        }
    }
}

struct ChatSwarmMessageRow: View {
    let message: ChatSwarmMessage
    let isDivided: Bool
    let context: ChatSwarmMessageContext

    private let fold: ChatSwarmMessagesModel.Fold
    @State private var folds: Bool
    @State private var columnWidth: CGFloat

    init(message: ChatSwarmMessage, isDivided: Bool, context: ChatSwarmMessageContext) {
        self.message = message
        self.isDivided = isDivided
        self.context = context
        fold = context.messages.fold(of: message.post.seq)
        _folds = State(initialValue: context.folds(message))
        _columnWidth = State(initialValue: context.columnWidth)
    }

    private var seq: Int { message.post.seq }
    private var isUnfolded: Bool { fold.isOpen || !folds }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            reading
            if !message.images.isEmpty { shots }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            columnWidth = width
            context.columnWidth = width
        }
        .padding(.horizontal, ChatSwarmMetrics.layerEdge)
        .padding(.bottom, bottomSpace)
        .chatRowDivider(isDivided, inset: ChatSwarmMetrics.layerEdge)
        .environment(\.chatImageOpener, ChatImageOpener { path, title in context.openImage(path, title: title) })
        .environment(\.chatFileOpener, fileOpener)
        .environment(\.chatHostLinkOpener, ChatHostLinkOpener(open: context.actions.timeline.openHostLink))
        .environment(\.chatPostOpener, postOpener)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.swarm.post.\(seq)")
    }

    private var reading: some View {
        VStack(alignment: .leading, spacing: 0) {
            ChatSwarmMessageHeader(message: message, context: context)
            if !message.shownText.isEmpty {
                ChatSwarmMessageBody(
                    message: message, fold: fold, isUnfolded: isUnfolded, context: context,
                    foldable: { isFoldable in
                        context.messages.note(folds: isFoldable, seq)
                        if folds != isFoldable { folds = isFoldable }
                    })
            }
            if folds {
                ChatSwarmMessageFoldButton(seq: seq, isOpen: fold.isOpen, context: context)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityActions { spokenActions }
        .environment(\.chatMarkdownReadsAsOne, true)
    }

    private var shots: some View {
        ChatSwarmShots(
            shots: message.images, thumbnails: context.actions.timeline.thumbnails,
            height: ChatSwarmMessageContext.shotHeight, columnWidth: columnWidth
        ) { shot, placeholder in
            context.actions.openImage(shot, placeholder)
        }
        .padding(.top, shotsSpace)
    }

    private var shotsSpace: CGFloat {
        guard folds else { return 10 }
        return fold.isOpen ? 0 : 2
    }

    private var bottomSpace: CGFloat {
        if !message.images.isEmpty || !folds { return 12 }
        return fold.isOpen ? 0 : 4
    }

    private var fileOpener: (@MainActor (String, String?) -> Void)? {
        context.actions.timeline.offersFiles ? context.actions.timeline.previewFile : nil
    }

    private var postOpener: (@MainActor (Int) -> Void)? {
        guard !message.known.isEmpty else { return nil }
        let context = context
        let known = message.known
        let seq = seq
        return { cited in
            if known.contains(cited) { context.messages.toggleQuote(cited, in: seq) }
        }
    }

    @ViewBuilder
    private var spokenActions: some View {
        let text = message.text
        let context = context
        let seq = seq
        let quotes = fold.quotes
        Button("Copy") { UIPasteboard.general.string = text }
        Button("Select Text") { context.chrome.selectText(text) }
        if message.opensAuthor {
            Button("Conversation") { context.openMember(message.post.author, roundID: message.post.roundID) }
        }
        if folds {
            if fold.isOpen {
                Button("Show less") { context.messages.toggle(seq) }
            } else {
                Button("Show all") { context.messages.toggle(seq) }
            }
        }
        ForEach(message.known.sorted(), id: \.self) { @Sendable cited in
            MainActorContent {
                Button(quoteAction(cited, isShown: quotes.contains(cited))) {
                    context.messages.toggleQuote(cited, in: seq)
                }
            }
        }
    }

    private func quoteAction(_ cited: Int, isShown: Bool) -> String {
        let number = "#\(cited)"
        return isShown
            ? String(
                localized: "Hide message \(number)",
                comment: "VoiceOver action in the Swarm's messages. The argument is a message's number, as in #12.")
            : String(
                localized: "Show message \(number)",
                comment: "VoiceOver action in the Swarm's messages. The argument is a message's number, as in #12.")
    }
}

struct ChatSwarmMessageHeader: View {
    static let topSpace: CGFloat = 10
    static let bottomSpace: CGFloat = 4

    let message: ChatSwarmMessage
    let context: ChatSwarmMessageContext

    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .subheadline) private var tickSize: CGFloat = 12
    @ScaledMetric(relativeTo: .subheadline) private var warningSize: CGFloat = 13

    private var post: AgySwarmPost { message.post }

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize { stacked } else { line }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, Self.topSpace)
        .padding(.bottom, Self.bottomSpace)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    private var line: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            number
            author.lineLimit(1).truncationMode(.middle).layoutPriority(1)
            if let recipients {
                Text(verbatim: "→ \(recipients)").lineLimit(1)
            }
            channel
            marks
            Spacer(minLength: 2)
            time
        }
    }

    private var stacked: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                number
                author
            }
            if let recipients { Text(verbatim: "→ \(recipients)") }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                time
                channel
                marks
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var number: some View {
        Text(verbatim: "#\(post.seq)")
            .font(.caption.monospaced())
            .fixedSize()
    }

    @ViewBuilder
    private var author: some View {
        let name = Text(verbatim: message.author)
            .fontWeight(.semibold)
            .foregroundStyle(Color.primary)
        if message.opensAuthor {
            Button {
                context.openMember(post.author, roundID: post.roundID)
            } label: {
                name.contentShape(Rectangle().inset(by: -10))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("chat.swarm.post.author")
        } else {
            name
        }
    }

    @ViewBuilder
    private var channel: some View {
        if let channelName {
            Text(verbatim: channelName).lineLimit(1).layoutPriority(1)
        }
    }

    @ViewBuilder
    private var marks: some View {
        switch post.kind {
        case .report:
            Image(systemName: "checkmark")
                .font(.system(size: tickSize, weight: .heavy))
                .foregroundStyle(ChatBackgroundWorkPalette.statusInk(.completed))
        case .stall:
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: warningSize, weight: .semibold))
                .foregroundStyle(ChatBackgroundWorkPalette.statusInk(.failed))
        case .brief, .message:
            EmptyView()
        }
    }

    @ViewBuilder
    private var time: some View {
        if let date = post.date {
            Text(verbatim: ChatSwarmTime.clock(date))
                .font(.footnote.monospacedDigit())
                .fixedSize()
        }
    }

    private var channelName: String? {
        post.channel.isEmpty || post.channel == AgySwarmParser.mainChannel ? nil : "#\(post.channel)"
    }

    private var recipients: String? { ChatSwarmRecipients.text(of: post) }

    private var spoken: String {
        let names = recipients.map { recipients in
            String(
                localized: "\(message.author) to \(recipients)",
                comment: "VoiceOver: who wrote a message in the Swarm's messages, and to whom.")
        }
        let mark: String? =
            switch post.kind {
            case .report: String(localized: "Report")
            case .stall: String(localized: "Stuck")
            case .brief, .message: nil
            }
        let time = post.date.map { ChatSwarmTime.clock($0) }
        let parts: [String?] = [names ?? message.author, "#\(post.seq)", mark, channelName, time]
        return parts.compactMap { $0 }.joinedAsPhrases()
    }
}

enum ChatSwarmRecipients {
    static func text(of post: AgySwarmPost) -> String? {
        if post.addressesAll {
            return String(
                localized: "everyone",
                comment: "Whom a message in the Swarm's messages is for, after an arrow: every member.")
        }
        guard let first = post.recipients.first else { return nil }
        let name = ChatSwarmNames.shown(first)
        guard post.recipients.count > 1 else { return name }
        return String(
            localized: "\(name) and others (\(post.recipients.count))",
            comment: "Whom a message in the Swarm's messages is for. The number counts all, the named one too.")
    }
}

struct ChatSwarmMessageFoldButton: View {
    static let openHeight: CGFloat = 42
    static let foldedHeight: CGFloat = 30

    let seq: Int
    let isOpen: Bool
    let context: ChatSwarmMessageContext

    var body: some View {
        Button {
            context.messages.toggle(seq)
        } label: {
            Group {
                if isOpen { Text("Show less") } else { Text("Show all") }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(
                maxWidth: .infinity, minHeight: isOpen ? Self.openHeight : Self.foldedHeight, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHidden(true)
        .accessibilityIdentifier(isOpen ? "chat.swarm.post.show-less" : "chat.swarm.post.show-all")
    }
}

private struct ChatSwarmMessageBody: View {
    private struct Piece: Identifiable {
        var id: Int
        var blocks: [ChatMarkdownBlock]
        var quotes: [Int]
    }

    let message: ChatSwarmMessage
    let fold: ChatSwarmMessagesModel.Fold
    let isUnfolded: Bool
    let context: ChatSwarmMessageContext
    let foldable: @MainActor (Bool) -> Void
    @State private var isParsed = false

    private var textID: String { "post:\(message.post.seq)" }
    private var isMuted: Bool { message.post.kind == .brief && !fold.isOpen }
    private var quotes: [Int] { fold.quotes.intersection(message.known).sorted() }

    var body: some View {
        let _ = isParsed
        if isUnfolded, !quotes.isEmpty,
            let parsed = ChatSwarmTextStore.shared.text(message.shownText, id: textID)
        {
            ForEach(pieces(of: parsed.blocks)) { @Sendable piece in
                MainActorContent {
                    if !piece.blocks.isEmpty {
                        ChatMarkdownView(
                            blocks: piece.blocks, isMuted: isMuted, hang: ChatSwarmMetrics.messageHang,
                            scrollsCode: true)
                    }
                    boxes(piece.quotes)
                }
            }
        } else {
            ChatSwarmText(
                source: message.shownText, id: textID, isOpen: fold.isOpen, hang: ChatSwarmMetrics.messageHang,
                isMuted: isMuted, known: message.known, foldable: foldable)
            if !quotes.isEmpty {
                boxes(quotes)
                    .task {
                        _ = await ChatSwarmTextStore.shared.prepare(
                            message.shownText, id: textID, known: message.known)
                        isParsed = true
                    }
            }
        }
    }

    private func boxes(_ quotes: [Int]) -> some View {
        ForEach(quotes, id: \.self) { @Sendable cited in
            MainActorContent {
                if let post = context.swarm.post(cited) {
                    ChatSwarmQuote(
                        post: post, seq: message.post.seq, isOpen: fold.openQuotes.contains(cited), context: context)
                }
            }
        }
    }

    private func pieces(of blocks: [ChatMarkdownBlock]) -> [Piece] {
        var ends: [Int: [Int]] = [:]
        for cited in quotes {
            let mark = "#\(cited)"
            let index = blocks.firstIndex { block in
                (block.text.contains(mark) || block.table != nil)
                    && ChatSwarmPostLinks.numbers(in: [block]).contains(cited)
            }
            ends[index ?? blocks.count - 1, default: []].append(cited)
        }
        var pieces: [Piece] = []
        var start = 0
        for end in ends.keys.sorted() {
            pieces.append(Piece(id: start, blocks: Array(blocks[start..<max(start, end + 1)]), quotes: ends[end] ?? []))
            start = max(start, end + 1)
        }
        if start < blocks.count {
            pieces.append(Piece(id: start, blocks: Array(blocks[start...]), quotes: []))
        }
        return pieces
    }
}

private struct ChatSwarmQuote: View {
    let post: AgySwarmPost
    let seq: Int
    let isOpen: Bool
    let context: ChatSwarmMessageContext
    @State private var folds: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    init(post: AgySwarmPost, seq: Int, isOpen: Bool, context: ChatSwarmMessageContext) {
        self.post = post
        self.seq = seq
        self.isOpen = isOpen
        self.context = context
        _folds = State(initialValue: context.messages.folds(seq, quote: post.seq) ?? false)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: heading)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                .padding(.bottom, 2)
            ChatSwarmText(
                source: post.body.isEmpty ? post.text : post.body, id: "quote:\(post.seq)", isOpen: isOpen,
                foldedTo: 4, textStyle: .subheadline, known: []
            ) { isFoldable in
                context.messages.note(folds: isFoldable, seq, quote: post.seq)
                if folds != isFoldable { folds = isFoldable }
            }
            if folds { button }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ThemeVeil.strip, in: .rect(cornerRadius: 10))
        .padding(.top, 6)
        .padding(.bottom, 8)
        .environment(\.chatPostOpener, nil)
    }

    private var button: some View {
        Button {
            context.messages.toggleQuoteText(post.seq, in: seq)
        } label: {
            Group {
                if isOpen { Text("Show less") } else { Text("Show all") }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
            .contentShape(Rectangle().inset(by: -8))
        }
        .buttonStyle(.plain)
        .padding(.bottom, -6)
        .accessibilityHidden(true)
    }

    private var heading: String {
        let author = post.isAgent ? String(localized: "Agent") : post.author
        let names = ChatSwarmRecipients.text(of: post).map { "\(author) → \($0)" } ?? author
        let time = post.date.map { " · \(ChatSwarmTime.clock($0))" } ?? ""
        return "#\(post.seq)  \(names)\(time)"
    }
}

private struct ChatSwarmDayLine: View {
    let date: Date

    var body: some View {
        Text(verbatim: ChatSwarmTime.day(date, now: .now))
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, ChatSwarmMetrics.layerEdge)
            .padding(.top, 16)
            .padding(.bottom, 4)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct ChatSwarmRoundLine: View {
    let title: String
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Text(verbatim: title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, ChatSwarmMetrics.layerEdge)
            .padding(.top, 18)
            .padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct ChatSwarmNoteLine: View {
    let note: ChatSwarmMessageNote

    var body: some View {
        text
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, ChatSwarmMetrics.layerEdge)
            .padding(.vertical, 40)
            .accessibilityIdentifier("chat.swarm.messages.note")
    }

    private var text: Text {
        switch note {
        case .reading: Text("Reading…")
        case .unreadable: Text("Read Failed")
        case .empty: Text("No messages yet")
        case .noMatches: Text("No matching messages")
        }
    }
}

private struct ChatSwarmFailureLine: View {
    let lastReadAt: Date?

    var body: some View {
        text
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, ChatSwarmMetrics.layerEdge)
            .padding(.vertical, 12)
            .accessibilityIdentifier("chat.swarm.messages.read-failed")
    }

    private var text: Text {
        guard let lastReadAt else { return Text("Read Failed") }
        return Text(
            "Read Failed, updated \(ChatSwarmTime.moment(lastReadAt, now: .now))",
            comment: "Below the last Swarm message: when reading last worked")
    }
}
