import SwiftUI
import HeelerCore
import HeelerChatCore
import HeelerDomain

/// The widest the conversation gets on a regular-width screen; the
/// Composer and cards share it.
enum ChatTimelineMetrics {
    static let maximumContentWidth: CGFloat = 960
    static let horizontalPadding: CGFloat = 16
    static let inlineIconColumnWidth: CGFloat = 18
    static let inlineIconSpacing: CGFloat = 6
    static let inlineDetailLeadingIndent: CGFloat = inlineIconColumnWidth + inlineIconSpacing
}

extension View {
    /// Chat's centered reading column.
    func chatContentColumn() -> some View {
        padding(.horizontal, ChatTimelineMetrics.horizontalPadding)
            .frame(maxWidth: ChatTimelineMetrics.maximumContentWidth)
            .frame(maxWidth: .infinity)
    }
}

/// One timeline row. The user's messages sit in bubbles; everything the
/// Agent did runs full width.
struct ChatRowView: View {
    let row: ChatRow
    let isExpanded: Bool
    /// The changed files whose diffs are open, by recorded path.
    var expandedFiles: Set<String> = []
    let actions: ChatRowActions
    var selection: ChatTextSelection? = nil
    @Environment(\.chatBubbleNotes) private var bubbleNotes

    var body: some View {
        let _ = PerfTrace.count("ChatRowView.body")
        content
            // The cell, measured to fit the row, offers exactly that height
            // as a limit. A stack held to a limit shares it out by
            // flexibility and can cut a line from one text even though the
            // total fits, so rows always take their ideal height.
            .fixedSize(horizontal: false, vertical: true)
            // Under its group's header, as its member.
            .padding(.leading, row.isNested ? 20 : 0)
            .padding(.top, row.topSpacing)
            .overlay(alignment: .leading) {
                if row.isNested {
                    Rectangle()
                        .fill(Color(uiColor: .separator))
                        .frame(width: 1.5)
                        .padding(.leading, 8.25)
                        .accessibilityHidden(true)
                }
            }
            .chatContentColumn()
            .modifier(ChatRowAccessibility(row: row, actions: actions))
            .environment(\.chatImageOpener, imageOpener)
            .environment(\.chatFileOpener, actions.previewFile)
            .environment(\.chatHostLinkOpener, ChatHostLinkOpener(open: actions.openHostLink))
    }

    /// Opens a path the message names in the preview an image row's
    /// thumbnail opens.
    private var imageOpener: ChatImageOpener {
        let actions = actions
        return ChatImageOpener { path, title in
            actions.previewImage(path, title, actions.thumbnails?.image(of: path))
        }
    }

    @ViewBuilder
    private var content: some View {
        switch row.content {
        case .user(let message):
            if let command = message.queuedShellCommand {
                ChatQueuedShellCommandBubble(command: command)
            } else if let bubbleNotes, let noted = bubbleNotes.note(for: row.id) {
                ChatNotedBubble(
                    id: noted.id, note: noted.note, notes: bubbleNotes,
                    marked: row.precomputedMarkedText
                        ?? ChatImageLink.marking(message.text, imagePaths: message.imagePaths),
                    selection: selection)
            } else {
                ChatUserBubble(message: message, precomputedMarked: row.precomputedMarkedText, selection: selection)
            }
        case .assistant(_, let blocks):
            if let selection {
                ChatSelectableText(source: .markdown(blocks, isMuted: row.isMuted), selection: selection)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ChatMarkdownView(blocks: blocks, isMuted: row.isMuted)
            }
        case .reasoning(let reasoning):
            ChatReasoningRow(reasoning: reasoning, isExpanded: isExpanded) { actions.toggle(row.id) }
        case .tool(let tool):
            if let activity = tool.subagentActivity {
                ChatSubagentActivityRow(activity: activity, isExpanded: isExpanded) { actions.toggle(row.id) }
            } else {
                let actions = actions
                ChatToolRow(
                    tool: tool, isExpanded: isExpanded, expandedFiles: expandedFiles,
                    missingOutputText: actions.missingOutputText,
                    precomputedDiffs: row.precomputedInlineDiffs,
                    toggle: { actions.toggle(row.id) },
                    files: fileActions, textActions: row.hasInnerControls ? textActions : nil,
                    thumbnails: actions.thumbnails,
                    previewImage: { path, image in actions.previewImage(path, nil, image) })
            }
        case .plan(let plan, let blocks):
            ChatPlanRow(plan: plan, blocks: blocks, selection: selection)
        case .questions(let questions):
            ChatQuestionsView(questions: questions)
        case .notice(let notice):
            ChatNoticeRow(notice: notice, isExpanded: isExpanded) { actions.toggle(row.id) }
        case .divider(let divider):
            ChatDividerRow(divider: divider)
        case .pending(let echo):
            ChatPendingBubble(echo: echo, precomputedMarked: row.precomputedMarkedText, selection: selection)
        case .olderHistory(let older):
            ChatOlderHistoryRow(older: older, pull: actions.olderPull?.phase ?? .idle, loadOlder: actions.loadOlder)
        case .turnHeader(let header):
            ChatTurnHeaderRow(header: header) { actions.toggle(row.id) }
        case .toolGroup(let group):
            ChatToolGroupRow(group: group) { actions.toggle(row.id) }
        case .swarm(let swarm):
            ChatSwarmTimelineRow(row: swarm, open: actions.openSwarm)
        }
    }

    private var fileActions: ChatFileActions {
        let id = row.id
        let actions = actions
        return ChatFileActions(
            toggle: { actions.toggleFile(id, $0) }, showAll: { actions.showFile(id, $0) },
            retry: { actions.retryOutput(id) })
    }

    /// Copy and Select Text for a row VoiceOver can't read as one element.
    private var textActions: ChatToolRow.TextActions? {
        guard let text = row.copyText else { return nil }
        let actions = actions
        return ChatToolRow.TextActions(copy: { actions.copy(text) }, selectText: { actions.selectText(text) })
    }
}

/// Who said it, then what, for VoiceOver; Copy and Select Text mirror the
/// long-press menu. A row with controls of its own keeps them reachable,
/// and its header carries Copy and Select Text instead.
private struct ChatRowAccessibility: ViewModifier {
    let row: ChatRow
    let actions: ChatRowActions
    @Environment(\.chatImageOpener) private var imageOpener

    func body(content: Content) -> some View {
        if let text = row.copyText, !row.hasInnerControls {
            let images = row.messageImages
            if images.isEmpty {
                content
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier(identifier)
                    .accessibilityAction(named: "Copy") { actions.copy(text) }
                    .accessibilityAction(named: "Select Text") { actions.selectText(text) }
                    .environment(\.chatMarkdownReadsAsOne, true)
            } else {
                content
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier(identifier)
                    .accessibilityAction(named: "Copy") { actions.copy(text) }
                    .accessibilityAction(named: "Select Text") { actions.selectText(text) }
                    .accessibilityActions { imageActions(images) }
                    .environment(\.chatMarkdownReadsAsOne, true)
            }
        } else {
            content
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(identifier)
        }
    }

    /// One action per image the message names, as its links open.
    private func imageActions(_ images: [ChatImageLink.Reference]) -> some View {
        let opener = imageOpener
        return ForEach(images, id: \.path) { @Sendable image in
            let name = image.title ?? RemoteHostPath.lastComponent(of: image.path)
            Button("Preview \(name)") { @MainActor in
                opener?.open(image.path, image.title)
            }
        }
    }

    private var identifier: String {
        switch row.id {
        case .entry(let id): "chat.message.\(id.rawValue)"
        case .pending(let id): "chat.pending.\(id.uuidString)"
        case .olderHistory: "chat.older-status"
        case .liveTurn: "chat.turn.live"
        case .turn(let id): "chat.turn.\(id.rawValue)"
        case .group(let id): "chat.group.\(id.rawValue)"
        case .liveGroup(let id): "chat.group.live.\(id.rawValue)"
        case .swarm(let id, .started): "chat.swarm.started.\(id.rawValue)"
        case .swarm(let id, .finished): "chat.swarm.finished.\(id.rawValue)"
        case .swarm(let id, .passed): "chat.swarm.passed.\(id.rawValue)"
        }
    }
}

private struct ChatBubble<Content: View>: View {
    let isSending: Bool
    let content: Content

    init(isSending: Bool = false, @ViewBuilder content: () -> Content) {
        self.isSending = isSending
        self.content = content()
    }

    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: ChatBubbleMetrics.leadingSpace)
            content
                .padding(.horizontal, ChatBubbleMetrics.horizontalPadding)
                .padding(.vertical, ChatBubbleMetrics.verticalPadding)
                .background(Color(uiColor: .secondarySystemFill), in: .rect(cornerRadius: 18))
                .modifier(ChatSendingMark(isSending: isSending, lineFont: .body, lineInset: 10))
        }
    }
}

private struct ChatSendingMark: ViewModifier {
    let isSending: Bool
    let lineFont: Font
    let lineInset: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(isSending ? 0.6 : 1)
            .overlay(alignment: .bottomLeading) {
                if isSending {
                    Text(verbatim: " ")
                        .font(lineFont)
                        .frame(width: 0)
                        .hidden()
                        .overlay(alignment: .trailing) {
                            Image(systemName: "arrow.up.circle")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.trailing, 6)
                                .fixedSize()
                                .accessibilityLabel("Sending…")
                        }
                        .padding(.bottom, lineInset)
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: isSending)
    }
}

private struct ChatCommandBubble: View {
    let prefix: String
    let command: String
    let accessibilityText: String
    var isSending = false

    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 48)
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                ChatCommandPrefixBadge(prefix: prefix)
                Text(verbatim: command)
                    .font(.subheadline.monospaced())
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(
                Color(uiColor: .secondarySystemFill),
                in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.28), lineWidth: 0.75)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityText)
            .modifier(ChatSendingMark(isSending: isSending, lineFont: .subheadline.monospaced(), lineInset: 9))
        }
    }
}

struct ChatCommandPrefixBadge: View {
    let prefix: String

    var body: some View {
        Text(verbatim: prefix)
            .font(.caption.monospaced().weight(.bold))
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(
                Color.accentColor.opacity(0.16),
                in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}

private struct ChatQueuedShellCommandBubble: View {
    let command: String

    var body: some View {
        let spoken = "! \(command)"
        VStack(alignment: .trailing, spacing: 4) {
            ChatCommandBubble(
                prefix: "!",
                command: command,
                accessibilityText: String(localized: "You: \(spoken)"))
            Label(ChatUserMessage.queuedLabel, systemImage: "clock")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .accessibilityElement(children: .combine)
    }
}

private struct ChatUserBubble: View {
    let message: ChatUserMessage
    var precomputedMarked: AttributedString? = nil
    var selection: ChatTextSelection? = nil
    @Environment(\.chatImageOpener) private var imageOpener

    var body: some View {
        let marked = precomputedMarked ?? markedContent
        ChatBubble {
            VStack(alignment: .trailing, spacing: 6) {
                if let selection {
                    ChatSelectableText(
                        source: .message(marked, command: message.command?.name), hugs: true, selection: selection)
                } else if let command = message.command {
                    if command.arguments.isEmpty {
                        Text("/\(command.name)").fontDesign(.monospaced).foregroundStyle(.tint)
                            .font(.body)
                    } else {
                        (Text("/\(command.name)").fontDesign(.monospaced).foregroundStyle(.tint)
                            + Text(verbatim: " ")
                            + ChatMarkdownView.text(marked, in: .body, opensImages: imageOpener != nil))
                            .font(.body)
                            .chatMessageLinks(opener: imageOpener)
                    }
                } else {
                    // Image paths open as in the Agent's messages, and so do
                    // the placeholders of images pasted from a file.
                    ChatMarkdownView.text(marked, in: .body, opensImages: imageOpener != nil)
                        .font(.body)
                        .chatMessageLinks(opener: imageOpener)
                }
                if message.sender != nil || message.imageCount > 0 || !message.attachmentLabels.isEmpty
                    || message.delivery == .queued
                {
                    ChatAttachmentChips(message: message)
                }
            }
            // One element with one label: a label on the stack alone goes
            // to each child, and VoiceOver read the text once per chip.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(message.accessibilityLabel(marked: marked))
        }
    }

    private var markedContent: AttributedString {
        if let command = message.command {
            return command.arguments.isEmpty
                ? AttributedString()
                : ChatImageLink.marking(command.arguments, imagePaths: message.imagePaths)
        }
        return ChatImageLink.marking(message.text, imagePaths: message.imagePaths)
    }

}

private struct ChatNotedBubble: View {
    let id: ChatEntryID
    let note: ChatBubbleNotes.Note
    let notes: ChatBubbleNotes
    let marked: AttributedString
    let selection: ChatTextSelection?
    @Environment(\.chatImageOpener) private var imageOpener
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.legibilityWeight) private var legibilityWeight
    @Environment(\.chatFont) private var chatFont

    var body: some View {
        let text = String(marked.characters)
        let isFoldable = notes.isFoldable(
            id, text: text,
            typography: ChatMarkdownLineMeter.typography(size: typeSize, weight: legibilityWeight, font: chatFont))
        let isOpen = notes.isOpen(id)
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .trailing, spacing: 3) {
                Text(verbatim: note.caption)
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                    .accessibilityHidden(true)
                ChatBubble {
                    VStack(alignment: .leading, spacing: 0) {
                        Group {
                            if let selection {
                                ChatSelectableText(
                                    source: .message(marked, command: nil), hugs: true, selection: selection)
                            } else {
                                ChatMarkdownView.text(marked, in: .body, opensImages: imageOpener != nil)
                                    .font(.body)
                                    .lineLimit(isFoldable && !isOpen ? ChatBubbleNotes.foldedTo : nil)
                                    .chatMessageLinks(opener: imageOpener)
                            }
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text(verbatim: "\(note.caption), \(text)"))
                        if isFoldable, selection == nil {
                            foldButton(isOpen: isOpen)
                        }
                    }
                }
                if let status = note.status {
                    ChatEchoStatusLabel(status: status)
                        .padding(EdgeInsets(top: 1, leading: 12, bottom: 0, trailing: 4))
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            if let footer = note.footer {
                Text(verbatim: footer)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(minHeight: 34)
            }
        }
    }

    private func foldButton(isOpen: Bool) -> some View {
        Button {
            notes.toggle(id)
        } label: {
            Group {
                if isOpen {
                    Text("Show less")
                } else {
                    Text("Show all")
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(minHeight: 30)
            .padding(.horizontal, ChatBubbleMetrics.horizontalPadding)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -ChatBubbleMetrics.horizontalPadding)
        .padding(.bottom, -7)
        .accessibilityHidden(true)
    }
}

extension ChatUserMessage {
    /// "You: text", then what the chips say.
    func accessibilityLabel(marked: AttributedString) -> String {
        let displayText: String
        if let command {
            let arguments = String(marked.characters)
            displayText = arguments.isEmpty ? "/\(command.name)" : "/\(command.name) \(arguments)"
        } else {
            displayText = String(marked.characters)
        }
        var parts = [sender.map { "@\($0): \(displayText)" } ?? String(localized: "You: \(displayText)")]
        if imageCount > 0 {
            parts.append(imageCount == 1 ? String(localized: "1 image") : String(localized: "\(imageCount) images"))
        }
        parts += attachmentLabels
        if delivery == .queued { parts.append(ChatUserMessage.queuedLabel) }
        return parts.joined(separator: ", ")
    }
}

private struct ChatAttachmentFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let lines = computeLines(maxWidth: maxWidth, subviews: subviews)
        let width = lines.map(\.width).max() ?? 0
        let height = lines.reduce(CGFloat(0)) { $0 + $1.height }
            + CGFloat(max(0, lines.count - 1)) * verticalSpacing
        return CGSize(width: min(width, maxWidth), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let lines = computeLines(maxWidth: bounds.width, subviews: subviews)
        var y = bounds.minY
        for line in lines {
            var x = bounds.maxX - line.width
            for item in line.items {
                let itemY = y + (line.height - item.size.height) / 2
                subviews[item.index].place(
                    at: CGPoint(x: x, y: itemY),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: item.size.width, height: item.size.height))
                x += item.size.width + horizontalSpacing
            }
            y += line.height + verticalSpacing
        }
    }

    private struct LineItem {
        let index: Int
        let size: CGSize
    }

    private struct Line {
        var items: [LineItem] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func computeLines(maxWidth: CGFloat, subviews: Subviews) -> [Line] {
        var lines: [Line] = []
        var current = Line()
        let itemProposal = ProposedViewSize(width: maxWidth.isFinite ? maxWidth : nil, height: nil)
        for index in subviews.indices {
            let measured = subviews[index].sizeThatFits(itemProposal)
            let size = CGSize(width: min(measured.width, maxWidth), height: measured.height)
            let nextWidth = current.items.isEmpty ? size.width : current.width + horizontalSpacing + size.width
            if !current.items.isEmpty, nextWidth > maxWidth {
                lines.append(current)
                current = Line(items: [LineItem(index: index, size: size)], width: size.width, height: size.height)
            } else {
                current.items.append(LineItem(index: index, size: size))
                current.width = nextWidth
                current.height = max(current.height, size.height)
            }
        }
        if !current.items.isEmpty {
            lines.append(current)
        }
        return lines
    }
}

private struct ChatAttachmentChips: View {
    let message: ChatUserMessage

    var body: some View {
        ChatAttachmentFlowLayout(horizontalSpacing: 6, verticalSpacing: 4) {
            if let sender = message.sender {
                Label {
                    Text(verbatim: "@\(sender)")
                } icon: {
                    Image(systemName: "person")
                }
                .lineLimit(1)
            }
            if message.imageCount > 0 {
                Label(
                    message.imageCount == 1 ? "1 image" : "\(message.imageCount) images",
                    systemImage: "photo")
                    .lineLimit(1)
            }
            ForEach(message.attachmentLabels.indices, id: \.self) { @Sendable index in
                MainActorContent {
                    Label(message.attachmentLabels[index], systemImage: "paperclip")
                        .lineLimit(1)
                }
            }
            if message.delivery == .queued {
                Label(ChatUserMessage.queuedLabel, systemImage: "clock")
                    .lineLimit(1)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

private struct ChatPendingBubble: View {
    let echo: ChatPendingEcho
    var precomputedMarked: AttributedString? = nil
    var selection: ChatTextSelection? = nil
    @Environment(\.chatImageOpener) private var imageOpener

    var body: some View {
        let marked = precomputedMarked ?? ChatImageLink.marking(echo.text, stagedImagePaths: echo.stagedImagePaths)
        VStack(alignment: .trailing, spacing: 4) {
            if ChatRow.isShellCommand(echo.text) {
                let command = String(echo.text.dropFirst()).trimmingCharacters(in: .whitespaces)
                let spoken = "! \(command)"
                ChatCommandBubble(
                    prefix: "!",
                    command: command,
                    accessibilityText: String(localized: "You: \(spoken)"),
                    isSending: echo.state == .sending)
            } else {
                ChatBubble(isSending: echo.state == .sending) {
                    if let selection {
                        ChatSelectableText(source: .message(marked, command: nil), hugs: true, selection: selection)
                    } else {
                        ChatMarkdownView.text(
                            marked,
                            in: .body, opensImages: imageOpener != nil)
                            .font(.body)
                            .chatMessageLinks(opener: imageOpener)
                    }
                }
            }
            if let status = ChatEchoStatus(echo.state) {
                ChatEchoStatusLabel(status: status)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .accessibilityElement(children: .combine)
    }
}

struct ChatEchoStatus: Equatable {
    var text: String
    var symbol: String?
    var color = Color.secondary

    init(_ text: String, symbol: String? = nil, color: Color = .secondary) {
        self.text = text
        self.symbol = symbol
        self.color = color
    }

    init?(_ state: ChatPendingEcho.State) {
        switch state {
        case .sending, .sent:
            return nil
        case .queued:
            self.init(ChatUserMessage.queuedLabel, symbol: "clock")
        case .unconfirmed:
            self.init(String(localized: "Sent. It hasn't appeared in the conversation yet."), symbol: "clock")
        case .outcomeUnknown:
            self.init(
                String(localized: "May or may not have reached the Agent. Check the terminal."),
                symbol: "exclamationmark.triangle", color: .orange)
        case .failed(let reason):
            self.init(String(localized: "Not sent. \(reason)"), symbol: "exclamationmark.triangle", color: .errorInk)
        case .notDelivered:
            self.init(
                String(localized: "Not delivered. The text is still in the Agent's input box."),
                symbol: "exclamationmark.triangle", color: .orange)
        case .discarded:
            self.init(
                String(localized: "Not delivered. It's no longer in the Agent's input box."),
                symbol: "exclamationmark.triangle", color: .orange)
        case .refused(let refusal):
            self.init(refusal, symbol: "info.circle")
        case .misdirected:
            self.init(
                String(localized: "Sent, but the Agent recorded it in another session."),
                symbol: "exclamationmark.triangle", color: .orange)
        }
    }
}

private struct ChatEchoStatusLabel: View {
    let status: ChatEchoStatus

    var body: some View {
        Group {
            if let symbol = status.symbol {
                Label(status.text, systemImage: symbol)
            } else {
                Text(verbatim: status.text)
            }
        }
        .font(.caption)
        .foregroundStyle(status.color)
        .multilineTextAlignment(.trailing)
    }
}

private struct ChatReasoningRow: View {
    let reasoning: ChatReasoning
    let isExpanded: Bool
    let toggle: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: toggle) {
                HStack(alignment: .firstTextBaseline, spacing: ChatTimelineMetrics.inlineIconSpacing) {
                    ChatInlineRowIcon(image: Image(systemName: "brain"))
                    Text(title)
                    if !reasoning.text.isEmpty {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: isExpanded)
                    }
                    Spacer(minLength: 0)
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(reasoning.text.isEmpty)
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
            if isExpanded {
                Text(verbatim: reasoning.text)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, ChatTimelineMetrics.inlineDetailLeadingIndent)
            }
        }
    }

    private var title: String {
        guard let milliseconds = reasoning.durationMilliseconds, milliseconds >= 1_000 else {
            return String(localized: "Reasoning")
        }
        let duration = Duration.milliseconds(milliseconds)
        return String(localized: "Thought for \(duration.formatted(.units(allowed: [.minutes, .seconds], width: .narrow)))")
    }
}

/// A turn's header: "Working for 1:05" while it runs, which ticks inside
/// the cell and never changes the row; "Worked for 35s" over a finished
/// turn's folded steps. A hairline closes it, as the answer follows.
private struct ChatTurnHeaderRow: View {
    let header: ChatTurnHeader
    let toggle: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            switch header.state {
            case .working(let since):
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let interval = context.date.timeIntervalSince(since)
                    Text("Working for \(Self.clock(interval))")
                        .monospacedDigit()
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Working")
                        .accessibilityValue(Self.spoken(interval))
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                .accessibilityAddTraits(.updatesFrequently)
            case .worked(let duration):
                Button(action: toggle) {
                    HStack(spacing: 4) {
                        Text(Self.title(duration))
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(header.isOpen ? 90 : 0))
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: header.isOpen)
                        Spacer(minLength: 0)
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(duration.map { String(localized: "Worked for \(Self.spoken($0))") } ?? String(localized: "Details"))
                .accessibilityValue(header.isOpen ? String(localized: "Expanded") : String(localized: "Collapsed"))
                .accessibilityHint(Self.hint(isOpen: header.isOpen, steps: header.stepCount))
            }
            Rectangle()
                .fill(Color(uiColor: .separator))
                .frame(height: 1 / max(displayScale, 1))
                .accessibilityHidden(true)
        }
    }

    /// "Shows 3 steps": one whole phrase per state and count, so each
    /// language orders its verb and count.
    static func hint(isOpen: Bool, steps: Int) -> String {
        switch (isOpen, steps == 1) {
        case (true, true): String(localized: "Hides 1 step")
        case (true, false): String(localized: "Hides \(steps) steps")
        case (false, true): String(localized: "Shows 1 step")
        case (false, false): String(localized: "Shows \(steps) steps")
        }
    }

    /// "Worked for 35s", or "Details" when the records give no duration.
    static func title(_ duration: TimeInterval?) -> String {
        guard let duration else { return String(localized: "Details") }
        let seconds = max(1, Int(duration.rounded()))
        let formatted = Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow))
        return String(localized: "Worked for \(formatted)")
    }

    /// "1 minute, 5 seconds": what VoiceOver reads for a duration.
    static func spoken(_ interval: TimeInterval) -> String {
        Duration.seconds(max(1, Int(interval.rounded())))
            .formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
    }

    /// "0:42", "1:05", "1:02:03".
    static func clock(_ interval: TimeInterval) -> String {
        let seconds = max(0, Int(interval))
        let (hours, minutes, rest) = (seconds / 3_600, seconds / 60 % 60, seconds % 60)
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, rest)
            : String(format: "%d:%02d", minutes, rest)
    }
}

/// Two or more consecutive tool calls as one inline row: what they did,
/// their lines changed, and whether any is running or failed. Opening it
/// shows each call's own card below it.
private struct ChatToolGroupRow: View {
    let group: ChatToolGroup
    let toggle: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Button(action: toggle) {
            HStack(alignment: .firstTextBaseline, spacing: ChatTimelineMetrics.inlineIconSpacing) {
                ChatToolKindIcon(kind: group.kind)
                Text(verbatim: group.summary)
                    .font(.subheadline)
                    // At accessibility sizes two lines hold a word or two.
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                if let added = group.added, let removed = group.removed {
                    ChatDiffBadge(diff: ChatDiffStats(added: added, removed: removed))
                }
                if group.isRunning {
                    ChatRunningSpinner()
                } else if group.failed > 0 {
                    Label("\(group.failed) failed", systemImage: "xmark.circle")
                        .font(.caption)
                        .foregroundStyle(.errorInk)
                        .labelStyle(.titleAndIcon)
                        .fixedSize()
                }
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .rotationEffect(.degrees(group.isOpen ? 90 : 0))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: group.isOpen)
                Spacer(minLength: 0)
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(group.isOpen ? String(localized: "Expanded") : String(localized: "Collapsed"))
        .accessibilityHint(hint)
        .accessibilityAddTraits(.isButton)
    }

    /// "Shows 3 calls": one whole phrase per state and count.
    private var hint: String {
        switch (group.isOpen, group.calls == 1) {
        case (true, true): String(localized: "Hides 1 call")
        case (true, false): String(localized: "Hides \(group.calls) calls")
        case (false, true): String(localized: "Shows 1 call")
        case (false, false): String(localized: "Shows \(group.calls) calls")
        }
    }

    private var accessibilityLabel: String {
        var parts = [group.summary]
        if let added = group.added, let removed = group.removed {
            parts.append(String(localized: "\(added) added, \(removed) removed"))
        }
        if group.isRunning {
            parts.append(String(localized: "Running"))
        } else if group.failed > 0 {
            parts.append(String(localized: "\(group.failed) failed"))
        }
        return parts.joined(separator: ", ")
    }
}

private struct ChatSwarmTimelineRow: View {
    let row: ChatSwarmRow
    let open: @MainActor (ChatSwarmPanelState.Target) -> Void

    var body: some View {
        if let target {
            Button {
                open(target)
            } label: {
                label(opens: true)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
            .accessibilityHint("Opens the swarm")
            .accessibilityAddTraits(.isButton)
        } else {
            label(opens: false)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(text)
        }
    }

    @ViewBuilder
    private func label(opens: Bool) -> some View {
        switch row.kind {
        case .started, .finished:
            HStack(alignment: .firstTextBaseline, spacing: ChatTimelineMetrics.inlineIconSpacing) {
                if row.kind == .finished {
                    ChatInlineRowIcon(image: Image(systemName: "checkmark"), size: 13)
                        .fontWeight(.semibold)
                        .foregroundStyle(ChatBackgroundWorkPalette.statusInk(.completed))
                } else {
                    ChatToolKindIcon(kind: .coordination)
                }
                Text(verbatim: text)
                    .monospacedDigit()
                if opens { chevron }
                Spacer(minLength: 0)
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            .contentShape(.rect)
        case .passed:
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(verbatim: text)
                    .multilineTextAlignment(.trailing)
                if opens { chevron.imageScale(.small) }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(EdgeInsets(top: 4, leading: 12, bottom: 6, trailing: 4))
            .contentShape(.rect)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private var chevron: some View {
        Image(systemName: "chevron.right")
            .font(.caption2.weight(.semibold))
    }

    private var text: String {
        switch row.subject {
        case .started(let tasks):
            String(
                localized: "Started \(tasks) tasks",
                comment: "Chat row under a message: how many tasks the Agent gave to swarm members in reply")
        case .finished(let text):
            text
        case .passed(let members):
            if let member = members.first, members.count == 1 {
                String(
                    localized: "Passed to \(member)",
                    comment: "Under a message in Chat: the swarm member the Agent passed the message on to")
            } else {
                String(
                    localized: "Passed to \(members.count) members",
                    comment: "Under a message in Chat: how many swarm members the Agent passed the message on to")
            }
        }
    }

    private var target: ChatSwarmPanelState.Target? {
        switch row.subject {
        case .started, .finished:
            row.round.map { ChatSwarmPanelState.Target.round($0) }
        case .passed(let members):
            if let member = members.first, members.count == 1 {
                .member(member, roundID: row.round)
            } else {
                .members(members, roundID: row.round)
            }
        }
    }
}

extension ChatSubagentPresentation {
    static let icon = Image("LucideBot").renderingMode(.template)
}

private struct ChatSubagentActivityRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .caption) private var historyIconWidth: CGFloat = 18
    let activity: ChatSubagentActivity
    let isExpanded: Bool
    let toggle: () -> Void

    private var presentation: ChatSubagentPresentation { ChatSubagentPresentation(activity: activity) }

    private var hasExpandableContent: Bool {
        (activity.agentPath?.isEmpty == false) || !presentation.history.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: toggle) {
                HStack(alignment: .firstTextBaseline, spacing: ChatTimelineMetrics.inlineIconSpacing) {
                    ChatToolKindIcon(kind: .agent)
                    Text(verbatim: [presentation.name, presentation.status, presentation.eventCount]
                        .joined(separator: " · "))
                        .lineLimit(isExpanded || dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    if hasExpandableContent {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: isExpanded)
                    }
                    Spacer(minLength: 0)
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(!hasExpandableContent)
            .accessibilityLabel("Subagent, \(presentation.name)")
            .accessibilityValue(
                (
                    [presentation.status, presentation.eventCount]
                    + (hasExpandableContent
                        ? [isExpanded ? String(localized: "Expanded") : String(localized: "Collapsed")]
                        : [])
                ).joined(separator: ", "))
            .accessibilityHint(
                hasExpandableContent
                    ? (isExpanded ? String(localized: "Hides activity history") : String(localized: "Shows activity history"))
                    : "")
            if isExpanded, hasExpandableContent {
                VStack(alignment: .leading, spacing: 8) {
                    if let path = activity.agentPath, !path.isEmpty {
                        Text(verbatim: path)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(presentation.history) { @Sendable event in
                        MainActorContent {
                            Label {
                                Text(event.label)
                            } icon: {
                                Image(systemName: ChatSubagentPresentation.symbol(for: event.kind))
                                    .frame(width: historyIconWidth)
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.leading, ChatTimelineMetrics.inlineDetailLeadingIndent)
            }
        }
    }
}

private struct ChatToolRow: View {
    struct TextActions {
        var copy: () -> Void
        var selectText: () -> Void
    }

    let tool: ChatToolActivity
    let isExpanded: Bool
    let expandedFiles: Set<String>
    let missingOutputText: String
    var precomputedDiffs: [String: ChatFileDiff] = [:]
    let toggle: () -> Void
    let files: ChatFileActions
    /// Set when the row's own controls keep VoiceOver from reading it as
    /// one element, so the header carries them.
    let textActions: TextActions?
    let thumbnails: ChatImageThumbnails?
    let previewImage: @MainActor (String, UIImage?) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var titleIsTruncated = false

    private var needsTitleTruncationProbe: Bool {
        guard !tool.hasExpandableDetails, !tool.title.contains(where: \.isNewline) else { return false }
        return dynamicTypeSize.isAccessibilitySize || tool.title.count >= 24
    }

    private var canExpand: Bool {
        tool.hasExpandableDetails || tool.title.contains(where: \.isNewline) || titleIsTruncated
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: toggle) {
                HStack(alignment: .firstTextBaseline, spacing: ChatTimelineMetrics.inlineIconSpacing) {
                    // A read that showed an image reads as one.
                    ChatToolKindIcon(kind: tool.imagePath == nil ? tool.kind : .image)
                    titleText
                    if let diff = tool.diff {
                        ChatDiffBadge(diff: diff)
                    }
                    if tool.status != .succeeded || tool.cardAnswer == .allowed {
                        ChatToolStatusBadge(
                            status: tool.status, exitCode: tool.exitCode, cardAnswer: tool.cardAnswer,
                            isNotUpdating: tool.isNotUpdating)
                    }
                    if canExpand {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: isExpanded)
                    }
                    Spacer(minLength: 0)
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(!canExpand)
            .accessibilityValue(canExpand ? (isExpanded ? String(localized: "Expanded") : String(localized: "Collapsed")) : "")
            .accessibilityHint(canExpand ? hint : "")
            .accessibilityActions {
                if let textActions {
                    Button("Copy", action: textActions.copy)
                    Button("Select Text", action: textActions.selectText)
                }
            }
            if let path = tool.imagePath {
                ChatImageThumbnail(path: path, thumbnails: thumbnails) { previewImage(path, $0) }
                    .padding(.leading, ChatTimelineMetrics.inlineDetailLeadingIndent)
            }
            if isExpanded, tool.hasExpandableDetails {
                details
                    .padding(.leading, ChatTimelineMetrics.inlineDetailLeadingIndent)
            }
            if let changes = tool.fileChanges, !tool.showsDiffAsOutput {
                ChatFileChangesList(
                    changes: changes, expandedFiles: expandedFiles, read: tool.outputRead,
                    missingOutputText: fileMissingOutputText, precomputedDiffs: precomputedDiffs, actions: files)
                    .padding(.leading, ChatTimelineMetrics.inlineDetailLeadingIndent)
            }
        }
        .onChange(of: tool.title) { _, _ in
            if titleIsTruncated { titleIsTruncated = false }
        }
    }

    @ViewBuilder
    private var titleText: some View {
        let base = Text(verbatim: tool.title)
            .font(.subheadline)
            .modifier(ChatFontDesign(isCode: tool.titleIsCode))
            .lineLimit(canExpand && isExpanded ? nil : 1)
        if needsTitleTruncationProbe {
            base.modifier(
                ChatTextTruncationProbe(
                    text: tool.title, font: .subheadline, isCode: tool.titleIsCode, lineLimit: 1,
                    trailingAllowance: titleIsTruncated ? 16 : 0,
                    isTruncated: $titleIsTruncated))
        } else {
            base
        }
    }

    /// What an open diff says while its lines were never read; nil for a
    /// row with no record to read them from.
    private var fileMissingOutputText: String? {
        tool.output == nil ? nil : missingOutputText
    }

    /// A call that never ran has no output: expanding it shows the whole
    /// call and any note or questions.
    private var hint: String {
        switch (isExpanded, tool.showsDiffAsOutput, tool.ran) {
        case (true, true, _): String(localized: "Hides the diff")
        case (false, true, _): String(localized: "Shows the diff")
        case (true, false, true): String(localized: "Hides the output")
        case (false, false, true): String(localized: "Shows the output")
        case (true, false, false): String(localized: "Hides the details")
        case (false, false, false): String(localized: "Shows the details")
        }
    }

    private var subtitleIsCode: Bool {
        guard tool.subtitleIsProse != true else { return false }
        return switch tool.kind {
        case .command, .fileEdit, .fileWrite, .fileRead, .search, .listing: true
        default: false
        }
    }

    @ViewBuilder
    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let subtitle = tool.subtitle, !subtitle.isEmpty {
                Text(verbatim: subtitle)
                    .font(.caption)
                    .modifier(ChatFontDesign(isCode: subtitleIsCode))
                    .foregroundStyle(.secondary)
            }
            if let note = tool.note, !note.isEmpty {
                Label {
                    Text(verbatim: note)
                } icon: {
                    Image(systemName: "text.bubble")
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            if !tool.questions.isEmpty {
                ChatQuestionsView(questions: tool.questions)
            }
            if tool.showsDiffAsOutput, let changes = tool.fileChanges {
                ForEach(changes.files.indices, id: \.self) { @Sendable index in
                    MainActorContent {
                        let file = changes.files[index]
                        if changes.files.count > 1 {
                            ChatFileDiffHeading(file: file, path: changes.displayPath(of: file))
                        }
                        if file.lineCount > 0 {
                            ChatInlineFileDiff(
                                file: file, read: tool.outputRead, missingOutputText: fileMissingOutputText,
                                precomputedDiff: precomputedDiffs[file.path], actions: files)
                        } else {
                            Text("No lines changed.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } else if let preview = tool.preview {
                if !preview.text.isEmpty {
                    ChatToolOutputText(text: preview.text)
                }
                if preview.imageCount > 0 {
                    Label(
                        preview.imageCount == 1 ? "1 image" : "\(preview.imageCount) images",
                        systemImage: "photo")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let continuation = Self.continuation(of: preview, read: tool.outputRead) {
                    Text(continuation)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if let read = tool.outputRead {
                if let text = Self.missingPreview(read, didRun: tool.ran) {
                    Text(text)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if !tool.ran {
                // A call that never ran has no output to speak of.
                EmptyView()
            } else if tool.output != nil {
                Text(missingOutputText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if tool.questions.isEmpty, tool.note == nil {
                Text(Self.noOutputText(for: tool))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// What follows a preview: the rest loading, why it could not be read,
    /// or where it goes on. A read starts only for a preview cut short.
    private static func continuation(of preview: ChatToolPreview, read: ChatToolActivity.OutputRead?) -> String? {
        switch read {
        case .loading?: String(localized: "Loading the full output…")
        case .failed(let message)?, .unavailable(let message)?: message
        case .read?, nil: preview.isTruncated ? String(localized: "Output continues in the terminal.") : nil
        }
    }

    /// What a row with nothing to read says: a call running when last seen
    /// may have printed since.
    private static func noOutputText(for tool: ChatToolActivity) -> String {
        guard tool.status == .running else { return String(localized: "No output.") }
        return tool.isNotUpdating ? String(localized: "No output when last seen.") : String(localized: "Running…")
    }

    /// What a row with no preview says about its read; nil when the read
    /// found nothing for a call that never ran.
    private static func missingPreview(_ read: ChatToolActivity.OutputRead, didRun: Bool) -> String? {
        switch read {
        case .loading: String(localized: "Loading output…")
        case .read: didRun ? String(localized: "No output.") : nil
        case .failed(let message), .unavailable(let message): message
        }
    }

    static func icon(for kind: ChatToolActivity.Kind) -> Image {
        switch kind {
        case .command: Image(systemName: "terminal")
        case .fileEdit: Image(systemName: "pencil")
        case .fileWrite: Image(systemName: "doc.badge.plus")
        case .fileRead: Image(systemName: "doc.text")
        case .search, .listing: Image(systemName: "magnifyingglass")
        case .web: Image(systemName: "globe")
        case .agent: ChatSubagentPresentation.icon
        case .question: Image(systemName: "questionmark.bubble")
        case .todo: Image(systemName: "checklist")
        case .mcp: Image(systemName: "puzzlepiece.extension")
        case .image: Image(systemName: "photo")
        case .coordination: Image(systemName: "point.3.connected.trianglepath.dotted")
        case .other: Image(systemName: "wrench.and.screwdriver")
        }
    }
}

/// Leading glyph in the shared 18pt column of an inline timeline row
/// (reasoning, tool group, tool call, or notice). Every symbol and vector
/// asset is aspect-fitted inside a square box and centered on the first
/// line's cap-height, since `.resizable()` strips SF Symbols' intrinsic
/// baseline just as vector assets carry none.
private struct ChatInlineRowIcon: View {
    @ScaledMetric private var scaledIconSize: CGFloat
    @ScaledMetric private var titleCapHeight: CGFloat
    let image: Image

    init(image: Image, size: CGFloat = 15, relativeTo textStyle: Font.TextStyle = .subheadline) {
        self.image = image
        _scaledIconSize = ScaledMetric(wrappedValue: size, relativeTo: textStyle)
        _titleCapHeight = ScaledMetric(wrappedValue: UIFont.systemFont(ofSize: size).capHeight, relativeTo: textStyle)
    }

    private var iconSize: CGFloat {
        min(scaledIconSize, ChatTimelineMetrics.inlineIconColumnWidth)
    }

    var body: some View {
        image
            .resizable()
            .scaledToFit()
            .frame(width: iconSize, height: iconSize)
            .frame(width: ChatTimelineMetrics.inlineIconColumnWidth)
            .alignmentGuide(.firstTextBaseline) { [titleCapHeight] dimensions in
                dimensions[VerticalAlignment.center] + titleCapHeight / 2
            }
            .accessibilityHidden(true)
    }
}

extension ChatToolActivity {
    /// Commands, paths and patterns read as code. A command row with a
    /// subtitle is titled by its description, and the command moves below,
    /// unless the program put its description there (`subtitleIsProse`).
    var titleIsCode: Bool {
        switch kind {
        case .command: subtitleIsProse == true || (subtitle?.isEmpty ?? true)
        case .fileEdit, .fileWrite, .fileRead, .search, .listing: true
        default: false
        }
    }
}

struct ChatToolKindIcon: View {
    let kind: ChatToolActivity.Kind

    var body: some View {
        ChatInlineRowIcon(image: ChatToolRow.icon(for: kind))
            .foregroundStyle(.secondary)
    }
}

/// A tool's output text: as tall as the text up to a limit, then scrolling
/// inside, so a long output never makes the row a screen tall.
private struct ChatToolOutputText: View {
    @Environment(\.themeColors) private var themeColors
    let text: String
    @ScaledMetric(relativeTo: .caption) private var maximumHeight: CGFloat = 240

    var body: some View {
        ScrollView {
            Text(verbatim: text)
                .font(.system(.caption, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: maximumHeight)
        .fixedSize(horizontal: false, vertical: true)
        .background(themeColors.raised, in: .rect(cornerRadius: 8))
    }
}

struct ChatDiffBadge: View {
    let diff: ChatDiffStats

    var body: some View {
        HStack(spacing: 4) {
            Text("+\(diff.added)").foregroundStyle(.green)
            Text("−\(diff.removed)").foregroundStyle(.red)
        }
        .font(.caption.monospacedDigit())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(diff.added) added, \(diff.removed) removed")
    }
}

/// A spinner over a hidden subheadline glyph, so a first-text-baseline row
/// aligns it with the title's first line. The spinner's own baseline drops
/// it below that line.
private struct ChatRunningSpinner: View {
    var body: some View {
        Text(Image(systemName: "circle"))
            .font(.subheadline)
            .hidden()
            .overlay {
                ProgressView()
                    .controlSize(.mini)
            }
    }
}

struct ChatToolStatusBadge: View {
    let status: ChatToolActivity.Status
    let exitCode: Int?
    /// Set only where the status agrees: `allowed` on a call that ran,
    /// `stopped` on one that didn't.
    var cardAnswer: ChatToolActivity.CardAnswer? = nil
    /// A running call shown while nothing live backs the timeline.
    var isNotUpdating = false

    var body: some View {
        switch status {
        case .running where isNotUpdating:
            Label("Running when last seen", systemImage: "clock")
                .font(.caption)
                .foregroundStyle(.secondary)
                .labelStyle(.titleAndIcon)
        case .running:
            ChatRunningSpinner()
                .accessibilityLabel("Running")
        case .succeeded where cardAnswer != .allowed:
            Image(systemName: "checkmark")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityLabel("Done")
        default:
            Label(label, systemImage: symbol)
                .font(.caption)
                .foregroundStyle(color)
                .labelStyle(.titleAndIcon)
        }
    }

    /// A plain success shows only its checkmark, so `succeeded` gets here
    /// only when it was allowed in Chat.
    private var label: String {
        if cardAnswer == .stopped { return String(localized: "Stopped") }
        switch status {
        case .awaitingApproval: return String(localized: "Waiting")
        case .succeeded: return String(localized: "Allowed")
        case .failed: return exitCode.map { String(localized: "Exit \($0)") } ?? String(localized: "Failed")
        case .declined: return String(localized: "Declined")
        case .blockedByClaude: return String(localized: "Blocked by Claude")
        case .interrupted: return String(localized: "Interrupted")
        case .notCompleted: return String(localized: "Not completed")
        case .noResult: return String(localized: "No result")
        case .started: return String(localized: "Started")
        case .chatInstead: return String(localized: "Chat Instead")
        case .running: return ""
        }
    }

    private var symbol: String {
        if cardAnswer == .stopped { return "stop.circle" }
        switch status {
        case .awaitingApproval: return "hand.raised"
        case .succeeded: return "checkmark"
        case .failed: return "xmark.circle"
        case .declined, .blockedByClaude: return "nosign"
        case .interrupted: return "stop.circle"
        case .notCompleted, .noResult: return "minus.circle"
        case .started: return "arrow.up.forward.circle"
        case .chatInstead: return "bubble.left.and.bubble.right"
        case .running: return ""
        }
    }

    private var color: Color {
        if cardAnswer == .stopped { return .secondary }
        switch status {
        case .awaitingApproval, .declined, .blockedByClaude: return .orange
        case .failed: return .errorInk
        default: return .secondary
        }
    }
}

private struct ChatPlanRow: View {
    @Environment(\.themeColors) private var themeColors
    let plan: ChatPlan
    let blocks: [ChatMarkdownBlock]
    var selection: ChatTextSelection? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "list.bullet.clipboard")
                Text("Plan")
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 0)
                ChatToolStatusBadge(status: plan.status, exitCode: nil, cardAnswer: plan.cardAnswer)
            }
            .foregroundStyle(.secondary)
            if let selection {
                ChatSelectableText(source: .markdown(blocks, isMuted: false), selection: selection)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ChatMarkdownView(blocks: blocks)
            }
            if let note = plan.note, !note.isEmpty {
                Label {
                    Text(verbatim: note)
                } icon: {
                    Image(systemName: "text.bubble")
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(themeColors.raised, in: .rect(cornerRadius: 12))
    }
}

private struct ChatQuestionsView: View {
    let questions: [ChatQuestion]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(questions.indices, id: \.self) { @Sendable index in
                MainActorContent {
                    let question = questions[index]
                    VStack(alignment: .leading, spacing: 2) {
                        if let header = question.header, !header.isEmpty {
                            Text(verbatim: header)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        Text(verbatim: question.text)
                            .font(.subheadline)
                        if let answer = question.answer {
                            Label {
                                Text(verbatim: answer)
                            } icon: {
                                Image(systemName: "arrow.turn.down.right")
                            }
                            .font(.subheadline.weight(.medium))
                        } else if let answer = question.queuedAnswer {
                            Label {
                                Text(verbatim: answer)
                            } icon: {
                                Image(systemName: "clock")
                            }
                            .font(.subheadline.weight(.medium))
                            Text("Queued. Codex sends it after its next tool call.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else if question.isSkipped {
                            // In the answer's place, plain and secondary,
                            // so it reads as no answer rather than one.
                            Label {
                                Text("Skipped", comment: "In a question's answer place under a Chat tool row: the question was skipped")
                            } icon: {
                                Image(systemName: "arrow.turn.down.right")
                            }
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ChatNoticeRow: View {
    let notice: ChatNotice
    let isExpanded: Bool
    let toggle: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.themeColors) private var themeColors
    @State private var detailIsTruncated = false

    private static let collapsedDetailLines = 6
    private static let chevronAllowance: CGFloat = 16

    private var isUserCommand: Bool { notice.userCommandText != nil }
    private var isShellLikeCommand: Bool { notice.kind == .shellCommand || notice.kind == .pythonCommand }
    private var isInformation: Bool { notice.kind == .information }

    var body: some View {
        VStack(alignment: .leading, spacing: isShellLikeCommand ? 8 : (isUserCommand ? 4 : (isInformation ? 2 : 6))) {
            if let command = notice.userCommandText {
                if isShellLikeCommand {
                    ChatCommandBubble(
                        prefix: notice.kind == .pythonCommand ? "$" : "!",
                        command: notice.title,
                        accessibilityText: String(localized: "You: \(command)"))
                } else {
                    ChatBubble {
                        Text(verbatim: command)
                            .font(.body)
                            .fontDesign(.monospaced)
                            .foregroundStyle(.tint)
                            .accessibilityLabel("You: \(command)")
                    }
                }
            } else if isInformation {
                HStack(alignment: .firstTextBaseline, spacing: ChatTimelineMetrics.inlineIconSpacing) {
                    ChatInlineRowIcon(image: Image(systemName: symbol), size: 13, relativeTo: .footnote)
                    Text(verbatim: notice.title)
                    Spacer(minLength: 0)
                }
                .font(.footnote)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: ChatTimelineMetrics.inlineIconSpacing) {
                    ChatInlineRowIcon(image: Image(systemName: symbol))
                    Text(verbatim: notice.title)
                    Spacer(minLength: 0)
                }
                .font(.subheadline)
            }
            if let detail = notice.detail, !detail.isEmpty {
                if isShellLikeCommand {
                    shellOutputBlock(detail)
                } else {
                    detailBlock(detail)
                        .padding(.leading, isUserCommand ? 0 : ChatTimelineMetrics.inlineDetailLeadingIndent)
                }
            }
            if !notice.questions.isEmpty {
                ChatQuestionsView(questions: notice.questions)
                    .padding(.leading, isUserCommand ? 0 : ChatTimelineMetrics.inlineDetailLeadingIndent)
            }
        }
        .foregroundStyle(notice.kind == .error ? AnyShapeStyle(.errorInk) : AnyShapeStyle(.secondary))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func shellOutputBlock(_ detail: String) -> some View {
        let hasMoreLines = Self.exceedsCollapsedLines(detail)
        let isRunningPlaceholder = detail == String(localized: "Running…")
        let isCollapsible = isExpanded || hasMoreLines || detailIsTruncated
        let card = VStack(alignment: .leading, spacing: 6) {
            shellOutputText(detail, isPlaceholder: isRunningPlaceholder, probes: !hasMoreLines)
            if isCollapsible {
                HStack(spacing: 4) {
                    Text(isExpanded ? String(localized: "Collapse") : String(localized: "Expand"))
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: isExpanded)
                }
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(themeColors.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color(uiColor: .separator).opacity(0.45), lineWidth: 0.5)
        }

        if isCollapsible {
            Button(action: toggle) {
                card
                    .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityValue(isExpanded ? String(localized: "Expanded") : String(localized: "Collapsed"))
            .accessibilityHint(hint)
        } else {
            card
        }
    }

    @ViewBuilder
    private func shellOutputText(_ detail: String, isPlaceholder: Bool, probes: Bool) -> some View {
        let text = Text(verbatim: detail)
            .font(.caption.monospaced())
            .foregroundStyle(isPlaceholder ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary.opacity(0.88)))
            .lineLimit(isExpanded ? nil : Self.collapsedDetailLines)
            .frame(maxWidth: .infinity, alignment: .leading)
        if probes {
            text.modifier(
                ChatTextTruncationProbe(
                    text: detail, font: .caption.monospaced(), isCode: true, lineLimit: Self.collapsedDetailLines,
                    trailingAllowance: 0,
                    isTruncated: $detailIsTruncated))
        } else {
            text
        }
    }

    @ViewBuilder
    private func detailBlock(_ detail: String) -> some View {
        let hasMoreLines = Self.exceedsCollapsedLines(detail)
        if isExpanded || hasMoreLines || detailIsTruncated {
            Button(action: toggle) {
                HStack(alignment: .firstTextBaseline, spacing: ChatTimelineMetrics.inlineIconSpacing) {
                    detailText(detail, probes: !hasMoreLines)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: isExpanded)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityValue(isExpanded ? String(localized: "Expanded") : String(localized: "Collapsed"))
            .accessibilityHint(hint)
        } else {
            detailText(detail, probes: true)
        }
    }

    @ViewBuilder
    private func detailText(_ detail: String, probes: Bool) -> some View {
        let text = Text(verbatim: detail)
            .font(.caption)
            .lineLimit(isExpanded ? nil : Self.collapsedDetailLines)
            .frame(maxWidth: .infinity, alignment: .leading)
        if probes {
            text.modifier(
                ChatTextTruncationProbe(
                    text: detail, font: .caption, lineLimit: Self.collapsedDetailLines,
                    trailingAllowance: detailIsTruncated ? Self.chevronAllowance : 0,
                    isTruncated: $detailIsTruncated))
        } else {
            text
        }
    }

    private var hint: String {
        switch (isExpanded, notice.kind) {
        case (true, .command), (true, .shellCommand), (true, .pythonCommand): String(localized: "Hides the output")
        case (false, .command), (false, .shellCommand), (false, .pythonCommand): String(localized: "Shows the output")
        case (true, _): String(localized: "Hides the details")
        case (false, _): String(localized: "Shows the details")
        }
    }

    private static func exceedsCollapsedLines(_ text: String) -> Bool {
        var lines = 1
        var pendingBreaks = 0
        for byte in text.utf8 {
            if byte == 0x0A {
                pendingBreaks += 1
            } else if byte != 0x0D, byte != 0x20, byte != 0x09 {
                lines += pendingBreaks
                pendingBreaks = 0
                if lines > collapsedDetailLines { return true }
            }
        }
        return false
    }

    private var symbol: String {
        switch notice.kind {
        case .command: "slash.circle"
        case .shellCommand: "terminal"
        case .pythonCommand: "chevron.left.forwardslash.chevron.right"
        case .taskNotification: "bell"
        case .interrupted: "stop.circle"
        case .stopped: "pause.circle"
        case .error: "exclamationmark.triangle"
        case .modelChange: "cpu"
        case .planMode: "list.bullet.clipboard"
        case .hook: "link"
        case .review: "eye"
        case .answered: "checkmark.bubble"
        case .scheduledTask: "clock.arrow.circlepath"
        case .information: "info.circle"
        case .warning: "exclamationmark.triangle"
        case .system: "info.circle"
        }
    }
}

private struct ChatDividerRow: View {
    let divider: ChatDivider
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 10) {
                line
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .fixedSize()
                line
            }
            if divider.kind == .compaction, let detail = divider.detail, !detail.isEmpty {
                Text(verbatim: detail)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(ChatDivider.previewLines)
                    .multilineTextAlignment(.center)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: [title, divider.accessibilityPreview].compactMap { $0 }.joined(separator: ", ")))
    }

    private var line: some View {
        Rectangle()
            .fill(Color(uiColor: .separator))
            .frame(height: 1 / max(displayScale, 1))
            .frame(maxWidth: .infinity)
    }

    private var title: String {
        switch divider.kind {
        case .compaction: String(localized: "Context compacted")
        case .historyUnavailable: String(localized: "Earlier messages couldn't be read")
        }
    }
}

private struct ChatOlderHistoryRow: View {
    let older: ChatOlderHistory
    let pull: ChatOlderPull.Phase
    let loadOlder: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            switch older {
            case .available where pull == .requested, .loading:
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Loading earlier messages")
            case .available where pull != .idle:
                // Pulling flips the arrow once letting go would load.
                Label {
                    Text(pull == .armed ? String(localized: "Release to load earlier messages") : String(localized: "Pull to load earlier messages"))
                } icon: {
                    Image(systemName: "arrow.down")
                        .rotationEffect(.degrees(pull == .armed ? 180 : 0))
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: pull)
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            case .available:
                Button("Load Earlier Messages", action: loadOlder)
                    .font(.footnote)
            case .failed(let message):
                VStack(spacing: 6) {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("Retry", action: loadOlder)
                        .font(.footnote)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            case .reachedStart:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44)
    }
}
