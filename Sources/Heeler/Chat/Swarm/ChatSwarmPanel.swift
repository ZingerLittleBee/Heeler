import HeelerChatCore
import HeelerDomain
import SwiftUI

struct ChatSwarmPanel: View {
    let swarm: ChatSwarmModel
    let panel: ChatSwarmPanelState
    let approvals: ChatSwarmApprovalFacts
    let isHostConnected: Bool
    let isFullScreen: Bool
    let fitsColumns: Bool
    let contentWidth: CGFloat
    let isKeyboardUp: Bool
    let actions: ChatSwarmPanelActions
    let textSize: DynamicTypeSize
    let font: ChatFontOption
    let setFullScreen: (Bool) -> Void
    let collapse: () -> Void
    @State private var listScroller: ChatSwarmScroller?
    @State private var detailScroller: ChatSwarmScroller?
    @State private var pageWatch = ChatSwarmPageWatch()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.everyMinute) { timeline in
            VStack(spacing: 0) {
                header(timeline.date)
                    .zIndex(1)
                ChatPanelContentLayout(fillsHeight: isFullScreen) {
                    layers(timeline.date)
                        .transaction(value: contentWidth) { $0.animation = nil }
                }
                .geometryGroup()
                .clipShape(ChatSwarmContentClip())
            }
        }
        .animation(reduceMotion ? nil : ChatPanelMotion.spring, value: panel.page?.member)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: panel.tab)
        .onChange(of: swarm.current?.id, initial: true) { panel.follow(swarm, approvals: approvals) }
        .onChange(of: hasLostSelection) { _, isLost in
            guard isLost, panel.showsColumns else { return }
            panel.selectedTask = panel.choice(in: swarm, approvals: approvals)
        }
        .onChange(of: fitsColumns, initial: true) { _, fits in
            guard fits != panel.showsColumns else { return }
            if fits { panel.showColumns(of: swarm, approvals: approvals) } else { panel.leaveColumns(swarm: swarm) }
        }
    }

    private var hasLostSelection: Bool {
        guard let selected = panel.selectedTask else { return false }
        return swarm.round(containing: selected) == nil
    }

    private var isColumns: Bool {
        fitsColumns && panel.tab == .tasks
    }

    private var shownLayer: ChatSwarmLayer {
        if panel.page != nil, !isColumns { return .page }
        return panel.tab == .tasks ? .tasks : .messages
    }

    private func header(_ clock: Date) -> some View {
        ChatSwarmPanelHeader(
            swarm: swarm, panel: panel, approvals: approvals, clock: clock, isColumns: isColumns,
            isFullScreen: isFullScreen, goBack: goBack, setFullScreen: setFullScreen, collapse: collapse
        )
        .overlay(alignment: .bottom) {
            headerLine
                .padding(.horizontal, -ChatSwarmMetrics.sideReach)
        }
    }

    @ViewBuilder
    private var headerLine: some View {
        switch shownLayer {
        case .tasks:
            ChatSwarmHeaderLine(
                list: listScroller, detail: detailScroller, showsDetail: isColumns && panel.page == nil)
        case .page:
            ChatSwarmPageLine(watch: pageWatch)
        case .messages:
            EmptyView()
        }
    }

    private func layers(_ clock: Date) -> some View {
        ChatSwarmLayerLayout(shown: shownLayer, contentWidth: contentWidth) {
            switch panel.tab {
            case .tasks:
                ChatSwarmTasksLayer(
                    context: ChatSwarmTaskContext(
                        swarm: swarm, panel: panel, approvals: approvals, clock: clock,
                        isHostConnected: isHostConnected, isKeyboardUp: isKeyboardUp, isColumns: isColumns,
                        actions: actions, font: font),
                    textSize: textSize, isCovered: shownLayer == .page, listScroller: listScroller,
                    detailScroller: detailScroller, pageWatch: pageWatch, goBack: goBack,
                    adoptList: { listScroller = $0 }, adoptDetail: { detailScroller = $0 }
                )
                .transition(.opacity)
            case .messages:
                ChatSwarmMessagesLayer(
                    swarm: swarm, panel: panel, actions: actions, isKeyboardUp: isKeyboardUp, textSize: textSize,
                    font: font, isCovered: shownLayer == .page
                )
                .transition(.opacity)
            }
            if let page = panel.page, !isColumns {
                ChatSwarmPageLayer(
                    swarm: swarm, panel: panel, page: page, isHostConnected: isHostConnected, actions: actions,
                    textSize: textSize, font: font, watch: pageWatch, goBack: goBack
                )
                .id(page.member)
                .transition(reduceMotion ? .opacity : .move(edge: .trailing))
                .zIndex(1)
            }
        }
        .dynamicTypeSize(textSize)
        .fontDesign(font.design)
        .environment(\.chatFont, font)
    }

    private func goBack() {
        withAnimation(reduceMotion ? nil : ChatPanelMotion.spring) { _ = panel.stepBack() }
    }
}

private struct ChatSwarmContentClip: Shape {
    private static let sideReach: CGFloat = 100

    func path(in rect: CGRect) -> Path {
        Path(rect.insetBy(dx: -Self.sideReach, dy: 0))
    }
}

enum ChatSwarmLayer: Hashable, Sendable {
    case tasks
    case messages
    case page
}

private struct ChatSwarmLayerKey: LayoutValueKey {
    static let defaultValue: ChatSwarmLayer? = nil
}

private struct ChatSwarmLayerHeightKey: LayoutValueKey {
    static let defaultValue: CGFloat? = nil
}

private struct ChatSwarmLayerLayout: Layout {
    let shown: ChatSwarmLayer
    let contentWidth: CGFloat

    static let tallest: CGFloat = 1000

    private var layerWidth: CGFloat { contentWidth + ChatSwarmMetrics.sideReach * 2 }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width
        if let height = proposal.height { return CGSize(width: width, height: height) }
        guard let layer = subviews.last(where: { $0[ChatSwarmLayerKey.self] == shown }) else {
            return CGSize(width: width, height: 0)
        }
        let height =
            layer[ChatSwarmLayerHeightKey.self]
            ?? layer.sizeThatFits(ProposedViewSize(width: layerWidth, height: nil)).height
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            subview.place(
                at: CGPoint(x: bounds.minX - ChatSwarmMetrics.sideReach, y: bounds.minY),
                proposal: ProposedViewSize(width: layerWidth, height: bounds.height))
        }
    }
}

private struct ChatSwarmTasksLayer: View {
    let context: ChatSwarmTaskContext
    let textSize: DynamicTypeSize
    let isCovered: Bool
    let listScroller: ChatSwarmScroller?
    let detailScroller: ChatSwarmScroller?
    let pageWatch: ChatSwarmPageWatch
    let goBack: () -> Void
    let adoptList: (ChatSwarmScroller) -> Void
    let adoptDetail: (ChatSwarmScroller) -> Void
    @State private var height: CGFloat?

    var body: some View {
        let isLong = ChatSwarmStacking.isLong(context.swarm.rounds)
        HStack(spacing: 0) {
            ChatSwarmTaskList(
                context: context, adopt: adoptList,
                contentHeightChanged: { contentHeight in
                    guard isLong else { return }
                    let settled = min(contentHeight, ChatSwarmLayerLayout.tallest)
                    if height != settled { height = settled }
                }
            )
            .frame(width: context.isColumns ? ChatSwarmMetrics.listColumnWidth : nil)
            .overlay(alignment: .bottom) { ChatSwarmTasksFade(scroller: listScroller) }
            .padding(.trailing, context.isColumns ? -ChatSwarmMetrics.sideReach : 0)
            .clipped()
            if context.isColumns {
                Divider()
                ChatSwarmTaskColumn(
                    context: context, textSize: textSize, watch: pageWatch, goBack: goBack, adopt: adoptDetail
                )
                .overlay(alignment: .bottom) { ChatSwarmTasksFade(scroller: detailScroller) }
                .padding(.leading, -ChatSwarmMetrics.sideReach)
                .clipped()
            }
        }
        .background { ChatSwarmMessagesFeed(swarm: context.swarm, panel: context.panel) }
        .modifier(ChatSwarmCoveredLayer(isCovered: isCovered))
        .layoutValue(key: ChatSwarmLayerHeightKey.self, value: isLong ? height ?? ChatSwarmLayerLayout.tallest : nil)
        .layoutValue(key: ChatSwarmLayerKey.self, value: .tasks)
    }
}

private struct ChatSwarmMessagesLayer: View {
    let swarm: ChatSwarmModel
    let panel: ChatSwarmPanelState
    let actions: ChatSwarmPanelActions
    let isKeyboardUp: Bool
    let textSize: DynamicTypeSize
    let font: ChatFontOption
    let isCovered: Bool
    @State private var height: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ChatSwarmMessages(
            swarm: swarm, panel: panel, actions: actions, isKeyboardUp: isKeyboardUp, textSize: textSize, font: font,
            contentHeightChanged: settle
        )
        .modifier(ChatSwarmCoveredLayer(isCovered: isCovered))
        .layoutValue(key: ChatSwarmLayerHeightKey.self, value: height ?? ChatSwarmLayerLayout.tallest)
        .layoutValue(key: ChatSwarmLayerKey.self, value: .messages)
    }

    private func settle(_ contentHeight: CGFloat) {
        let settled = min(contentHeight, ChatSwarmLayerLayout.tallest)
        guard height != settled else { return }
        withAnimation(height == nil || reduceMotion ? nil : ChatPanelMotion.spring) { height = settled }
    }
}

private struct ChatSwarmPageLayer: View {
    let swarm: ChatSwarmModel
    let panel: ChatSwarmPanelState
    let page: ChatSwarmPanelState.Page
    let isHostConnected: Bool
    let actions: ChatSwarmPanelActions
    let textSize: DynamicTypeSize
    let font: ChatFontOption
    let watch: ChatSwarmPageWatch
    let goBack: () -> Void
    @Environment(\.themeColors) private var themeColors

    var body: some View {
        ChatSwarmConversationPage(
            swarm: swarm, panel: panel, page: page, isHostConnected: isHostConnected, actions: actions,
            textSize: textSize, font: font
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlay(alignment: .bottom) { ChatSwarmBottomFade() }
        .background { ChatSwarmPageProbe(page: page, watch: watch) }
        .background(themeColors.background)
        .modifier(ChatSwarmBackSlide(goBack: goBack))
        .layoutValue(key: ChatSwarmLayerHeightKey.self, value: ChatSwarmLayerLayout.tallest)
        .layoutValue(key: ChatSwarmLayerKey.self, value: .page)
    }
}

private struct ChatSwarmCoveredLayer: ViewModifier {
    let isCovered: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let shift: CGFloat = -24

    func body(content: Content) -> some View {
        content
            .offset(x: isCovered && !reduceMotion ? Self.shift : 0)
            .allowsHitTesting(!isCovered)
            .accessibilityHidden(isCovered)
    }
}

private struct ChatSwarmTasksFade: View {
    let scroller: ChatSwarmScroller?

    var body: some View {
        ChatSwarmBottomFade(isShown: scroller?.pinnedFooters.isEmpty ?? true)
    }
}

private struct ChatSwarmBottomFade: View {
    var isShown = true
    @Environment(\.themeColors) private var themeColors

    var body: some View {
        LinearGradient(
            colors: [themeColors.background.opacity(0), themeColors.background], startPoint: .top, endPoint: .bottom
        )
        .frame(height: ChatSwarmMetrics.fadeHeight)
        .opacity(isShown ? 1 : 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
