import HeelerChatCore
import HeelerDomain
import SwiftUI
import UIKit

struct ChatSideChatPanel: View {
    let thread: ChatSideChat
    let heldReason: String?
    let isSending: Bool
    @Binding var draft: String
    let notice: String?
    let focusesOnAppear: Bool
    let isKeyboardUp: Bool
    let textSize: DynamicTypeSize
    let font: ChatFontOption
    let didFocus: () -> Void
    let send: (String) -> Void
    let stop: () -> Void
    let clear: () -> Void
    let collapse: () -> Void

    @FocusState private var isFieldFocused: Bool
    @State private var disclosures: [ChatSideChat.Entry.ID: Bool] = [:]
    @State private var isScrolledUnderHeader = false
    @State private var holdsEnd = false
    @State private var pull: Pull?
    @State private var pullOffset: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.themeColors) private var themeColors
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    static let motion = Animation.spring(response: 0.32, dampingFraction: 0.9)

    private static let cornerRadius: CGFloat = 24
    private static let horizontalPadding: CGFloat = 18
    private static let surfaceOpacity: Double = 0.92
    private static let collapseDistance: CGFloat = 120

    private enum Pull {
        case keyboard
        case panel
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        VStack(spacing: 0) {
            if !isCondensed {
                header
            }
            content
                .dynamicTypeSize(textSize)
                .fontDesign(font.design)
            Divider()
            inputBar
        }
        .clipShape(shape)
        .background { surface(in: shape) }
        .contentShape(shape)
        .shadow(color: .black.opacity(0.12), radius: 20, y: 6)
        .overlay(alignment: .top) {
            KeyboardPullGrabber(isKeyboardPresented: isFieldFocused && isKeyboardUp) { isFieldFocused = false }
        }
        .geometryGroup()
        .animation(reduceMotion ? nil : Self.motion, value: thread.entries)
        .animation(reduceMotion ? nil : Self.motion, value: isCondensed)
        .environment(\.themeColors, panelColors)
        .offset(y: pullOffset)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.side-chat.panel")
        .accessibilityAction(.escape, close)
        .onAppear {
            if focusesOnAppear, heldReason == nil { isFieldFocused = true }
        }
        .onChange(of: isFieldFocused) { _, focused in
            if focused { didFocus() }
        }
    }

    private func close() {
        isFieldFocused = false
        collapse()
    }

    private var panelColors: ThemeColors {
        ThemeColors(
            colorScheme: themeColors.colorScheme,
            background: colorScheme == .dark ? themeColors.raised : themeColors.background,
            raised: ThemeVeil.strip,
            diffSurface: themeColors.diffSurface)
    }

    @ViewBuilder
    private func surface(in shape: some Shape) -> some View {
        Group {
            if #available(iOS 26, *) {
                Color.clear.glassEffect(.regular, in: shape)
            } else {
                shape.fill(.ultraThinMaterial)
            }
        }
        .overlay { shape.fill(panelColors.background.opacity(Self.surfaceOpacity)) }
    }

    private var isCondensed: Bool {
        isKeyboardUp && verticalSizeClass == .compact
    }

    private var header: some View {
        HStack(spacing: 0) {
            Label("Side Chat", systemImage: ChatSideChatButton.symbol)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if !thread.isEmpty {
                moreMenu
            }
            collapseButton
        }
        .padding(.leading, Self.horizontalPadding)
        .padding(.trailing, 6)
        .frame(minHeight: 44)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .contentShape(.rect)
        .gesture(headerPull)
        .overlay(alignment: .bottom) {
            Divider().opacity(isScrolledUnderHeader ? 1 : 0)
        }
    }

    private var headerPull: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .onChanged { value in
                let active = pull ?? (isFieldFocused && isKeyboardUp ? .keyboard : .panel)
                pull = active
                switch active {
                case .keyboard:
                    if AgentComposerKeyboardPull.reachesHidingDistance(translation: value.translation.height) {
                        isFieldFocused = false
                    }
                case .panel:
                    let distance = value.translation.height
                    pullOffset = distance > 0 ? distance : -AgentComposerKeyboardPull.grabberOffset(translation: -distance)
                }
            }
            .onEnded { value in
                defer { pull = nil }
                guard pull == .panel else { return }
                if value.predictedEndTranslation.height > Self.collapseDistance { close() }
                withAnimation(reduceMotion ? nil : Self.motion) { pullOffset = 0 }
            }
    }

    private var collapseButton: some View {
        Button(action: close) {
            glyph("chevron.down")
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel(Text("Collapse Side Chat"))
        .accessibilityIdentifier("chat.side-chat.collapse")
    }

    private var moreMenu: some View {
        Menu {
            if showsStop {
                Button(action: stop) {
                    Label("Stop Answering", systemImage: "stop.circle")
                }
            }
            if let answer = thread.lastAnswer {
                Button {
                    UIPasteboard.general.string = answer
                } label: {
                    Label("Copy Last Answer", systemImage: "doc.on.doc")
                }
            }
            Divider()
            Button(role: .destructive, action: clear) {
                Label("Clear Side Chat", systemImage: "trash")
            }
            .disabled(isSending)
        } label: {
            glyph("ellipsis")
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel(Text("More"))
        .accessibilityIdentifier("chat.side-chat.more")
    }

    private func glyph(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: 40, height: 44)
            .contentShape(.rect)
    }

    private var content: some View {
        ScrollViewReader { proxy in
            ContentHeightLayout {
                ScrollView {
                    if thread.isEmpty {
                        emptyState
                            .transition(.replacingText)
                    } else {
                        entries
                            .transition(.replacingText)
                    }
                }
                .scrollClipDisabled()
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.interactively)
                .onScrollGeometryChange(for: Bool.self) {
                    $0.contentOffset.y + $0.contentInsets.top > 1
                } action: { _, isUnder in
                    isScrolledUnderHeader = isUnder
                }
                .onScrollGeometryChange(for: ScrollExtent.self, of: ScrollExtent.init) { old, new in
                    if new.viewportHeight < old.viewportHeight {
                        if old.showsEnd { holdsEnd = true }
                        guard holdsEnd, let last = thread.entries.last else { return }
                        proxy.scrollTo(last.id, anchor: .bottom)
                    } else if new.viewportHeight > old.viewportHeight || new.contentHeight != old.contentHeight {
                        holdsEnd = false
                    }
                }
                .onScrollPhaseChange { _, phase in
                    if phase == .interacting { holdsEnd = false }
                }
            }
            .clipped()
            .padding(.top, isCondensed ? 12 : 0)
            .onAppear { revealLatest(proxy) }
            .onChange(of: thread.entries.last.map(RevealKey.init)) {
                withAnimation(reduceMotion ? nil : Self.motion) { revealLatest(proxy) }
            }
        }
    }

    private struct RevealKey: Equatable {
        let id: ChatSideChat.Entry.ID
        let isActive: Bool

        init(_ entry: ChatSideChat.Entry) {
            id = entry.id
            isActive = entry.state.isActive
        }
    }

    private func revealLatest(_ proxy: ScrollViewProxy) {
        guard let last = thread.entries.last else { return }
        proxy.scrollTo(last.id, anchor: .top)
    }

    private var entries: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(thread.entries.enumerated()), id: \.element.id) { index, entry in
                VStack(alignment: .leading, spacing: 0) {
                    if index > 0 {
                        Divider().padding(.leading, Self.horizontalPadding)
                    }
                    ChatSideChatEntryView(
                        entry: entry, isFoldable: thread.entries.count > 1, isExpanded: disclosure(of: entry))
                        .padding(.horizontal, Self.horizontalPadding)
                        .padding(.top, index == 0 ? 4 : 12)
                        .padding(.bottom, 12)
                }
                .id(entry.id)
                .accessibilityIdentifier("chat.side-chat.entry.\(index)")
                .transition(.replacingText)
            }
        }
    }

    private func disclosure(of entry: ChatSideChat.Entry) -> Binding<Bool> {
        let entries = thread.entries
        let firstOpen = entries.lastIndex { $0.origin == .chat } ?? entries.index(before: entries.endIndex)
        let opensByDefault = entries[firstOpen...].contains { $0.id == entry.id }
        return Binding(
            get: { disclosures[entry.id] ?? opensByDefault },
            set: { disclosures[entry.id] = $0 })
    }

    @ViewBuilder
    private var emptyState: some View {
        let changed = String(localized: "What has changed so far?")
        let working = String(localized: "What are you working on right now?")
        if isCondensed {
            HStack(spacing: 24) {
                suggestion(changed)
                suggestion(working)
                Spacer(minLength: 0)
            }
            .lineLimit(1)
            .padding(.horizontal, Self.horizontalPadding)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                Text("Won't interrupt the Agent. Answers stay here.")
                    .font(.body.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
                    .padding(.bottom, 6)
                suggestion(changed)
                suggestion(working)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Self.horizontalPadding)
            .padding(.bottom, 4)
        }
    }

    private func suggestion(_ text: String) -> some View {
        Button {
            draft = text
            isFieldFocused = true
        } label: {
            HStack(spacing: 8) {
                Text(text)
                    .font(.body)
                if !isCondensed {
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.up.left")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(heldReason != nil)
    }

    private var hasDraft: Bool {
        draft.contains { !$0.isWhitespace }
    }

    private var showsStop: Bool {
        thread.activeEntry?.state == .answering
    }

    private var canSend: Bool {
        hasDraft && heldReason == nil && thread.activeEntry == nil && !isSending
    }

    private var caption: String? {
        if let heldReason { return heldReason }
        if let notice { return notice }
        if hasDraft, thread.activeEntry != nil { return ChatSideQuestionControl.busyReason }
        return nil
    }

    private var inputBar: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let caption {
                Text(caption)
                    .font(.footnote)
                    .foregroundStyle(heldReason != nil || notice != nil ? Color.errorInk : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Self.horizontalPadding)
                    .padding(.top, 10)
                    .accessibilityIdentifier("chat.side-chat.notice")
            }
            HStack(alignment: .bottom, spacing: 0) {
                TextField(
                    thread.isEmpty ? String(localized: "Ask on the side…") : String(localized: "Ask a follow-up…"),
                    text: $draft, axis: .vertical
                )
                .lineLimit(1...(isCondensed ? 2 : 4))
                .font(.body)
                .tint(Color(uiColor: .label))
                .focused($isFieldFocused)
                .disabled(heldReason != nil)
                .padding(.vertical, 13)
                .accessibilityIdentifier("chat.side-chat.field")
                .padding(.leading, Self.horizontalPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
                .onTapGesture { isFieldFocused = heldReason == nil }
                trailingButton
                    .padding(.bottom, 2)
                    .padding(.trailing, isCondensed ? 0 : 6)
                if isCondensed {
                    collapseButton
                        .padding(.bottom, 2)
                        .padding(.trailing, 6)
                }
            }
        }
    }

    private var trailingButton: some View {
        ZStack {
            sendOrStop
        }
        .frame(width: 44, height: 44)
        .geometryGroup()
    }

    @ViewBuilder
    private var sendOrStop: some View {
        if showsStop {
            Button(action: stop) {
                Image(systemName: "stop.fill")
                    .font(.system(size: 12, weight: .bold))
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(AgentComposerSendButtonStyle())
            .accessibilityLabel(Text("Stop Answering"))
            .accessibilityIdentifier("chat.side-chat.stop")
        } else {
            Button {
                let question = draft
                isFieldFocused = false
                disclosures = [:]
                send(question)
            } label: {
                ZStack {
                    if isSending {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 15, weight: .bold))
                    }
                }
                .frame(width: 18, height: 18)
            }
            .buttonStyle(AgentComposerSendButtonStyle())
            .disabled(!canSend)
            .accessibilityLabel(Text("Ask Side Question"))
            .accessibilityHint(Text("Asks without interrupting the Agent's current work"))
            .accessibilityIdentifier("chat.side-chat.send")
        }
    }
}

private extension AnyTransition {
    static var replacingText: AnyTransition {
        .asymmetric(
            insertion: .opacity.animation(.easeOut(duration: 0.2).delay(0.08)),
            removal: .opacity.animation(.easeOut(duration: 0.1)))
    }
}

private struct ScrollExtent: Equatable {
    let contentHeight: CGFloat
    let viewportHeight: CGFloat
    let offset: CGFloat

    init(_ geometry: ScrollGeometry) {
        contentHeight = geometry.contentSize.height
        viewportHeight = geometry.containerSize.height
        offset = geometry.contentOffset.y
    }

    var showsEnd: Bool {
        offset + viewportHeight >= contentHeight - 1
    }
}

private struct ContentHeightLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let ideal = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(
            width: proposal.width ?? ideal.width,
            height: min(ideal.height, proposal.height ?? ideal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

private struct ChatSideChatEntryView: View {
    let entry: ChatSideChat.Entry
    let isFoldable: Bool
    @Binding var isExpanded: Bool

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            reply
                .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(entry.question)
                    .font(isExpanded ? .body.weight(.semibold) : .body)
                    .foregroundStyle(isExpanded ? .primary : .secondary)
                    .lineLimit(isExpanded ? nil : 1)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if entry.origin == .terminal {
                    Image(systemName: "terminal")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(Text("Asked in the terminal"))
                }
            }
        }
        .disclosureGroupStyle(ChatSideChatDisclosureStyle(isFoldable: isFoldable, copied: entry.question))
    }

    @ViewBuilder
    private var reply: some View {
        switch entry.state {
        case .asking, .answering:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(entry.state == .asking ? String(localized: "Asking…") : String(localized: "Answering…"))
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
            .transition(.replacingText)
        case .answered(let answer):
            VStack(alignment: .leading, spacing: 6) {
                ChatSideChatAnswer(text: answer)
                HStack(spacing: 0) {
                    ChatCopyButton(source: answer, label: "Copy Answer")
                        .padding(.leading, -14)
                    if let duration = entry.answerDuration {
                        Text("Answered in \(Self.durationText(duration))")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .tint(.primary)
            }
            .transition(.replacingText)
        case .cancelled:
            caption(String(localized: "Cancelled"))
        case .failed(let reason):
            Label(reason, systemImage: "exclamationmark.triangle")
                .font(.subheadline)
                .foregroundStyle(Color.errorInk)
                .fixedSize(horizontal: false, vertical: true)
        case .unconfirmed:
            caption(String(localized: "Check the terminal: Chat couldn't confirm the side question started."))
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private static func durationText(_ seconds: TimeInterval) -> String {
        Duration.seconds(max(1, seconds.rounded()))
            .formatted(.units(allowed: [.minutes, .seconds], width: .narrow))
    }
}

private struct ChatSideChatAnswer: View {
    let text: String

    var body: some View {
        ChatMarkdownView(blocks: ChatMarkdown.blocks(from: text))
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct ChatSideChatDisclosureStyle: DisclosureGroupStyle {
    let isFoldable: Bool
    let copied: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let touchOverhang: CGFloat = 12

    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(reduceMotion ? nil : ChatSideChatPanel.motion) { configuration.isExpanded.toggle() }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    configuration.label
                    if isFoldable {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
                            .accessibilityHidden(true)
                    }
                }
                .padding(.vertical, Self.touchOverhang)
                .contentShape(.rect)
                .padding(.vertical, -Self.touchOverhang)
            }
            .buttonStyle(.plain)
            .allowsHitTesting(isFoldable)
            .accessibilityRemoveTraits(isFoldable ? [] : .isButton)
            .accessibilityValue(
                isFoldable ? (configuration.isExpanded ? Text("Expanded") : Text("Collapsed")) : Text(verbatim: ""))
            .contentShape(.rect)
            .contextMenu {
                Button {
                    UIPasteboard.general.string = copied
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
            }
            if configuration.isExpanded {
                configuration.content
                    .transition(.replacingText)
            }
        }
    }
}
