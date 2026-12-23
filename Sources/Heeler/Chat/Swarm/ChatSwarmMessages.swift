import Combine
import HeelerChatCore
import HeelerCore
import HeelerDomain
import SwiftUI
import UIKit

struct ChatSwarmMessages: View {
    let swarm: ChatSwarmModel
    let panel: ChatSwarmPanelState
    let actions: ChatSwarmPanelActions
    let isKeyboardUp: Bool
    let textSize: DynamicTypeSize
    let font: ChatFontOption
    let contentHeightChanged: (CGFloat) -> Void

    @State private var context: ChatSwarmMessageContext
    @State private var jumpRequest = 0
    @State private var listHeight: CGFloat = 0
    @State private var stripHeight: CGFloat = 0
    @Environment(\.themeColors) private var themeColors

    init(
        swarm: ChatSwarmModel, panel: ChatSwarmPanelState, actions: ChatSwarmPanelActions, isKeyboardUp: Bool,
        textSize: DynamicTypeSize, font: ChatFontOption, contentHeightChanged: @escaping (CGFloat) -> Void
    ) {
        self.swarm = swarm
        self.panel = panel
        self.actions = actions
        self.isKeyboardUp = isKeyboardUp
        self.textSize = textSize
        self.font = font
        self.contentHeightChanged = contentHeightChanged
        _context = State(initialValue: ChatSwarmMessageContext(swarm: swarm, panel: panel, actions: actions))
    }

    private var messages: ChatSwarmMessagesModel { panel.messages }

    var body: some View {
        let _ = refresh(context)
        VStack(spacing: 0) {
            if let filter = panel.filter {
                ChatSwarmFilterStrip(filter: filter, swarm: swarm, panel: panel)
                    .dynamicTypeSize(textSize)
                    .fontDesign(font.design)
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.size.height
                    } action: { height in
                        stripHeight = height
                    }
                    .onDisappear { stripHeight = 0 }
            }
            list
                .overlay { ChatSwarmMessagesEdges(chrome: context.chrome) }
                .overlay(alignment: .bottomTrailing) {
                    ChatSwarmMessagesJump(chrome: context.chrome, messages: messages) { jumpRequest += 1 }
                }
        }
        .background { ChatSwarmMessagesFeed(swarm: swarm, panel: panel) }
        .onChange(of: panel.revealRequest) {
            if messages.answersNewestReveal() { jumpRequest += 1 }
        }
        .onChange(of: listHeight + stripHeight) { _, height in
            if listHeight > 0 { contentHeightChanged(height) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.swarm.messages")
    }

    private var list: some View {
        ChatSwarmListView(
            list: messages.list,
            style: ChatSwarmListStyle(theme: themeColors, textSize: textSize, font: font),
            pinsFooters: !isKeyboardUp,
            heights: messages.heights,
            chrome: context.chrome,
            jumpRequest: jumpRequest,
            hooks: hooks,
            accessibilityIdentifier: "chat.swarm.messages.list"
        ) { item in
            ChatSwarmMessageItemView(item: item, context: context)
        }
    }

    private var hooks: ChatSwarmListHooks<ChatSwarmMessageID, ChatSwarmMessageItem> {
        let context = context
        let messages = messages
        let headerLine = UIFontMetrics(forTextStyle: .subheadline).scaledValue(
            for: 18, compatibleWith: UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(textSize)))
        var hooks = ChatSwarmListHooks<ChatSwarmMessageID, ChatSwarmMessageItem>()
        hooks.canAnchor = { $0.seq != nil }
        hooks.openingPlace = { list, isFirst in messages.openingPlace(in: list, isFirst: isFirst) }
        hooks.placeChanged = { place, generation in messages.keep(place, generation: generation) }
        hooks.reachedEnd = { list in messages.reachedEnd(of: list) }
        hooks.contentHeightChanged = { height in listHeight = height }
        hooks.pins = { item in
            guard case .post(let message, _) = item.payload, context.folds(message) else { return nil }
            return ChatSwarmListPins(
                headerHeight: ChatSwarmMessageHeader.topSpace + headerLine + ChatSwarmMessageHeader.bottomSpace,
                footerTail: message.images.isEmpty ? 0 : ChatSwarmMessageContext.shotHeight + 12)
        }
        hooks.pinnedHeader = { item in
            guard case .post(let message, _) = item.payload else { return AnyView(EmptyView()) }
            return AnyView(ChatSwarmPinnedHeader(message: message, context: context))
        }
        hooks.pinnedFooter = { item in
            guard case .post(let message, _) = item.payload else { return AnyView(EmptyView()) }
            return AnyView(ChatSwarmPinnedFooter(seq: message.post.seq, context: context))
        }
        return hooks
    }

    private func refresh(_ context: ChatSwarmMessageContext) {
        context.swarm = swarm
        context.panel = panel
        context.actions = actions
    }
}

struct ChatSwarmMessagesFeed: View {
    let swarm: ChatSwarmModel
    let panel: ChatSwarmPanelState

    private static let dayChanges = NotificationCenter.default
        .publisher(for: .NSCalendarDayChanged)
        .receive(on: DispatchQueue.main)

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: input, initial: true) { _, input in panel.messages.update(input, panel: panel) }
            .onReceive(Self.dayChanges) { _ in panel.messages.update(input, panel: panel) }
            .accessibilityHidden(true)
    }

    private var input: ChatSwarmMessagesInput {
        ChatSwarmMessagesInput(swarm: swarm, filter: panel.filter)
    }
}

private struct ChatSwarmPinnedHeader: View {
    let message: ChatSwarmMessage
    let context: ChatSwarmMessageContext

    var body: some View {
        ChatSwarmMessageHeader(message: message, context: context)
            .padding(.horizontal, ChatSwarmMetrics.layerEdge)
            .overlay(alignment: .bottom) { Divider() }
    }
}

private struct ChatSwarmPinnedFooter: View {
    let seq: Int
    let context: ChatSwarmMessageContext

    var body: some View {
        ChatSwarmMessageFoldButton(seq: seq, isOpen: true, context: context)
            .padding(.horizontal, ChatSwarmMetrics.layerEdge)
            .chatRowDivider(true, inset: ChatSwarmMetrics.layerEdge)
    }
}

private struct ChatSwarmMessagesEdges: View {
    let chrome: ChatSwarmListChrome
    @Environment(\.themeColors) private var themeColors

    var body: some View {
        VStack(spacing: 0) {
            if chrome.isScrolled, !chrome.pinsHeader { Divider() }
            Spacer(minLength: 0)
            if chrome.hasMoreBelow, chrome.pinnedFooterHeight == 0 {
                LinearGradient(
                    colors: [themeColors.background.opacity(0), themeColors.background],
                    startPoint: .top, endPoint: .bottom)
                    .frame(height: 16)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct ChatSwarmMessagesJump: View {
    let chrome: ChatSwarmListChrome
    let messages: ChatSwarmMessagesModel
    let jump: () -> Void

    private static let circleInset: CGFloat = 4
    private static let bottomSpace: CGFloat = 12

    var body: some View {
        ChatMessageJumpControl(
            showsPrevious: false, showsLatest: chrome.isAway, jumpPrevious: {}, jumpTop: {}, jumpNext: jump,
            jumpLatest: jump, latestOnly: true, hasNew: chrome.isAway && messages.hasUnseen)
            .padding(.trailing, ChatSwarmMetrics.layerEdge - Self.circleInset)
            .padding(.bottom, chrome.pinnedFooterHeight + Self.bottomSpace - Self.circleInset)
    }
}

private struct ChatSwarmFilterStrip: View {
    let filter: ChatSwarmPanelState.Filter
    let swarm: ChatSwarmModel
    let panel: ChatSwarmPanelState
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout =
            typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 0))
        layout {
            clearButton
            if !typeSize.isAccessibilitySize { Spacer(minLength: 20) }
            if let member { conversationButton(member) }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, ChatSwarmMetrics.layerEdge)
    }

    private var clearButton: some View {
        Button {
            panel.pick(nil)
        } label: {
            HStack(spacing: 8) {
                title
                    .fontWeight(.semibold)
                    .foregroundStyle(Color.primary)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                Text("\(count) messages", comment: "How many messages of the Swarm the filter leaves.")
                    .monospacedDigit()
                    .fixedSize()
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 40)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint(Text("Clear Filter"))
        .accessibilityIdentifier("chat.swarm.filter.clear")
    }

    private func conversationButton(_ member: String) -> some View {
        Button {
            panel.openMember(member, roundID: nil, swarm: swarm)
        } label: {
            HStack(spacing: 4) {
                Text("Conversation").fontWeight(.medium)
                Image(systemName: "chevron.forward")
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 40)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityIdentifier("chat.swarm.filter.conversation")
    }

    private var count: Int { panel.messages.choices.count(of: filter) }

    private var member: String? {
        guard case .member(let name) = filter, name != ChatSwarmNames.agent, swarm.member(name) != nil else {
            return nil
        }
        return name
    }

    private var title: Text {
        switch filter {
        case .reports:
            Text("Only reports", comment: "The filter of the Swarm's messages: only the members' reports.")
        case .stalls:
            Text("Only stuck", comment: "The filter of the Swarm's messages: only the ones that say a member is stuck.")
        case .channel(let name):
            only("#\(name)")
        case .member(let name):
            only(ChatSwarmNames.shown(name))
        }
    }

    private func only(_ name: String) -> Text {
        Text(
            "Only \(name)",
            comment: "The filter of the Swarm's messages. The argument is a channel, as in #main, or a member's name.")
    }
}
