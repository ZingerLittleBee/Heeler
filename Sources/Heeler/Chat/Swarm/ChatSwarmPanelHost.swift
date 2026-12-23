import HeelerChatCore
import HeelerDomain
import SwiftUI

struct ChatSwarmPanelLayout: Equatable, Sendable {
    var topInset: CGFloat
    var cardTop: CGFloat
    var fullScreenTop: CGFloat
    var showsTopEdge: Bool
    var isRegularWidth: Bool
    var leadingInset: CGFloat
    var trailingInset: CGFloat
    var buttonLeading: CGFloat

    static let sideMargin: CGFloat = 12
    static let regularCardWidth: CGFloat = 420
    static let regularCardHeight: CGFloat = 560
    static let compactCardHeight: CGFloat = 520

    func frame(in size: CGSize, drop: CGFloat, isFullScreen: Bool) -> CGRect {
        let bottom = size.height + drop
        if isFullScreen {
            return CGRect(
                x: Self.sideMargin, y: fullScreenTop, width: max(0, size.width - Self.sideMargin * 2),
                height: max(0, bottom - fullScreenTop))
        }
        let column = min(size.width, ChatTimelineMetrics.maximumContentWidth)
        let available = max(0, column - Self.sideMargin * 2)
        let height = min(
            isRegularWidth ? Self.regularCardHeight : Self.compactCardHeight, max(0, bottom - cardTop))
        return CGRect(
            x: (size.width - column) / 2 + Self.sideMargin, y: bottom - height,
            width: isRegularWidth ? min(Self.regularCardWidth, available) : available, height: height)
    }

    func buttonCenter(in size: CGSize, frame: CGRect) -> CGFloat {
        let column = min(size.width, ChatTimelineMetrics.maximumContentWidth)
        return (size.width - column) / 2 + buttonLeading - frame.minX
    }
}

struct ChatSwarmPanelHost: View {
    let strip: ChatSwarmStrip
    let pull: ChatPanelPull
    let layout: ChatSwarmPanelLayout
    let isFullScreen: Bool
    let isCondensed: Bool
    let isHostConnected: Bool
    let isKeyboardUp: Bool
    let takesEscape: Bool
    let pinnedPromptBottom: CGFloat?
    let actions: ChatSwarmPanelActions
    let textSize: DynamicTypeSize
    let font: ChatFontOption
    let setFullScreen: (Bool) -> Void
    let close: () -> Void
    let stepBack: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale

    private var isShown: Bool { strip.isPanelShown }

    var body: some View {
        let drop = strip.stage.panelDrop(isCondensed: isCondensed)
        GeometryReader { proxy in
            let frame = layout.frame(in: proxy.size, drop: drop, isFullScreen: isFullScreen)
            let underlap = max(0, proxy.safeAreaInsets.bottom - drop)
            let fitsColumns = isFullScreen && proxy.size.width >= ChatSwarmMetrics.columnsWidth
            ChatSwarmPanelPlacement(frame: frame, scale: displayScale) {
                ZStack(alignment: .bottomLeading) {
                    if isShown {
                        panel(width: frame.width, fitsColumns: fitsColumns, underlap: underlap)
                            .transition(
                                growth(
                                    reach: underlap,
                                    buttonCenter: layout.buttonCenter(in: proxy.size, frame: frame)))
                    }
                }
            }
            .onChange(of: fitsColumns, initial: true) { _, showsColumns in
                if strip.stage.showsColumns != showsColumns { strip.stage.showsColumns = showsColumns }
            }
        }
        .background {
            if isShown, isFullScreen, layout.showsTopEdge {
                ChatPanelDim(pull: pull)
                    .padding(.top, -layout.topInset)
                    .transition(.opacity)
            }
        }
        .background {
            if isShown, takesEscape {
                Button("Close", action: stepBack)
                    .keyboardShortcut(.escape, modifiers: [])
                    .opacity(0)
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    private func panel(width: CGFloat, fitsColumns: Bool, underlap: CGFloat) -> some View {
        let outset = isFullScreen ? ChatSwarmPanelLayout.sideMargin : 0
        return ChatSwarmPanelInset(
            top: isFullScreen && layout.showsTopEdge ? ChatPanelChrome.grabberInset : 0, scale: displayScale
        ) {
            ChatSwarmPanel(
                swarm: strip.model,
                panel: strip.panel,
                approvals: strip.approvals,
                isHostConnected: isHostConnected,
                isFullScreen: isFullScreen,
                fitsColumns: fitsColumns,
                contentWidth: width,
                isKeyboardUp: isKeyboardUp,
                actions: actions,
                textSize: textSize,
                font: font,
                setFullScreen: setFullScreen,
                collapse: close)
        }
        .environment(\.chatImageOpener, imageOpener)
        .environment(\.chatFileOpener, actions.timeline.offersFiles ? actions.timeline.previewFile : nil)
        .environment(\.chatHostLinkOpener, ChatHostLinkOpener(open: actions.timeline.openHostLink))
        .modifier(
            ChatPanelChrome(
                identifier: "chat.swarm.panel",
                isFullScreen: isFullScreen,
                showsTopEdge: layout.showsTopEdge,
                isModalInFullScreen: false,
                screenMargins: EdgeInsets(
                    top: layout.topInset + layout.fullScreenTop, leading: layout.leadingInset + outset,
                    bottom: 0, trailing: layout.trailingInset + outset),
                underlap: { underlap },
                pull: pull,
                headerPullHeight: ChatSwarmMetrics.headerHeight,
                setFullScreen: setFullScreen,
                close: close,
                escape: stepBack)
        )
        .onGeometryChange(for: Bool.self) { [pinnedPromptBottom] proxy in
            guard let pinnedPromptBottom else { return false }
            return proxy.frame(in: .named(ChatSwarmStage.space)).minY < pinnedPromptBottom + 8
        } action: { [stage = strip.stage] covers in
            if stage.coversPinnedPrompt != covers { stage.coversPinnedPrompt = covers }
        }
    }

    private var imageOpener: ChatImageOpener {
        let actions = actions
        return ChatImageOpener { path, _ in
            actions.openImage(ChatSwarmShot(path: path), actions.timeline.thumbnails?.image(of: path))
        }
    }

    private func growth(reach: CGFloat, buttonCenter: CGFloat) -> AnyTransition {
        guard !reduceMotion else { return .opacity }
        return AnyTransition(
            ChatSwarmPanelGrowth(
                stage: strip.stage, pull: pull, isCondensed: isCondensed, isFullScreen: isFullScreen,
                reach: reach + 60, buttonCenter: buttonCenter))
    }
}

private struct ChatSwarmPanelPlacement: Layout {
    var frame: CGRect
    let scale: CGFloat

    var animatableData: CGRect.AnimatableData {
        get { frame.animatableData }
        set { frame.animatableData = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let top = frame.minY.snapped(to: scale)
        let bottom = frame.maxY.snapped(to: scale)
        subviews.first?.place(
            at: CGPoint(x: bounds.minX + frame.minX.snapped(to: scale), y: bounds.minY + bottom),
            anchor: .bottomLeading,
            proposal: ProposedViewSize(width: frame.width.snapped(to: scale), height: max(0, bottom - top)))
    }
}

private struct ChatSwarmPanelInset: Layout {
    var top: CGFloat
    let scale: CGFloat

    var animatableData: CGFloat {
        get { top }
        set { top = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let inset = top.snapped(to: scale)
        let size = content.sizeThatFits(
            ProposedViewSize(width: proposal.width, height: proposal.height.map { max(0, $0 - inset) }))
        return CGSize(width: size.width, height: size.height + inset)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let inset = top.snapped(to: scale)
        subviews.first?.place(
            at: CGPoint(x: bounds.minX, y: bounds.minY + inset),
            proposal: ProposedViewSize(width: bounds.width, height: max(0, bounds.height - inset)))
    }
}

extension CGFloat {
    fileprivate func snapped(to scale: CGFloat) -> CGFloat {
        guard scale > 0 else { return self }
        return (self * scale).rounded() / scale
    }
}

private struct ChatSwarmPanelGrowth: Transition {
    let stage: ChatSwarmStage
    let pull: ChatPanelPull
    let isCondensed: Bool
    let isFullScreen: Bool
    let reach: CGFloat
    let buttonCenter: CGFloat

    private static let seed: CGFloat = 0.16
    private static let buttonRise: CGFloat = AgentDetailHeader.controlSize / 2

    func body(content: Content, phase: TransitionPhase) -> some View {
        let isShown = phase.isIdentity
        let isGrown = isShown || stage.fadesAway
        let growsFromLine = stage.growsFromLine
        let lineHeight = stage.lineHeight(isCondensed: isCondensed)
        let drag = isGrown ? 0 : pull.offset
        let seed = Self.seed
        let button = CGPoint(x: buttonCenter, y: Self.buttonRise)
        content
            .visualEffect { effect, proxy in
                effect.offset(
                    y: isGrown ? 0 : (growsFromLine ? max(0, proxy.size.height - lineHeight) : 0) - drag)
            }
            .clipShape(
                ChatSwarmPanelGrowthClip(
                    progress: isGrown || !growsFromLine ? 1 : 0,
                    isFullScreen: isFullScreen, reach: reach))
            .visualEffect { effect, proxy in
                let size = proxy.size
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let target = CGPoint(x: button.x, y: size.height - button.y)
                let anchor = UnitPoint(
                    x: (target.x - seed * center.x) / (1 - seed) / max(size.width, 1),
                    y: (target.y - seed * center.y) / (1 - seed) / max(size.height, 1))
                return effect.scaleEffect(isGrown || growsFromLine ? 1 : seed, anchor: anchor)
            }
            .animation(isGrown ? .easeOut(duration: 0.12) : .easeIn(duration: 0.12).delay(0.16)) {
                $0.opacity(isShown ? 1 : 0)
            }
    }
}

private struct ChatSwarmPanelGrowthClip: Shape {
    var progress: CGFloat
    let isFullScreen: Bool
    let reach: CGFloat

    private static let release: CGFloat = 0.97
    private static let lineRadius: CGFloat = 16
    private static let cardRadius: CGFloat = 24

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        guard progress < 1 else { return Path(rect.insetBy(dx: -reach, dy: -reach)) }
        let shown = max(0, progress)
        let tail = isFullScreen ? shown : max(0, (shown - Self.release) / (1 - Self.release))
        let side = -reach * tail
        let top = rect.minY - reach
        let bounds = CGRect(
            x: rect.minX + side, y: top, width: max(0, rect.width - side * 2),
            height: max(0, rect.maxY + reach * tail - top))
        let radius = Self.lineRadius + (Self.cardRadius - Self.lineRadius) * shown
        return Path(roundedRect: bounds, cornerRadius: radius, style: .continuous)
    }
}
