import SwiftUI

struct ChatSideChatWidths: Equatable {
    let card: CGFloat
    let fullScreen: CGFloat
    let isFullScreen: Bool

    var settled: CGFloat { isFullScreen ? fullScreen : card }
    var growth: CGFloat { isFullScreen ? 1 : 0 }

    func isMoving(at growth: CGFloat) -> Bool { growth != self.growth && card != fullScreen }
}

struct ChatSideChatPlacement: Layout {
    var growth: CGFloat
    var cardRise: CGFloat
    var lift: CGFloat
    let cardWidth: CGFloat
    let cardHeight: CGFloat
    let cardTop: CGFloat
    let fullScreenTop: CGFloat
    let scale: CGFloat

    var animatableData: AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(growth, AnimatablePair(cardRise, lift)) }
        set { (growth, cardRise, lift) = (newValue.first, newValue.second.first, newValue.second.second) }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let panel = subviews.first else { return }
        let growth = min(1, max(0, growth))
        var width = bounds.width
        var top = fullScreenTop
        if growth != 1 {
            let card = min(cardWidth, bounds.width)
            width = (card + (bounds.width - card) * growth).snapped(to: scale)
            let ideal = panel.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
            let cardBottom = bounds.height - cardRise.snapped(to: scale)
            let restingTop = cardBottom - min(ideal, cardHeight, max(0, cardBottom - cardTop))
            top = (restingTop + (fullScreenTop - restingTop) * growth).snapped(to: scale)
        }
        panel.place(
            at: CGPoint(x: bounds.minX, y: bounds.maxY + lift.snapped(to: scale)), anchor: .bottomLeading,
            proposal: ProposedViewSize(width: width, height: max(0, bounds.height - top)))
    }
}

struct ChatSideChatContentLayout: Layout {
    let widths: ChatSideChatWidths

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? widths.settled
        if let height = proposal.height { return CGSize(width: width, height: height) }
        guard let content = subviews.first else { return .zero }
        return CGSize(
            width: width, height: content.sizeThatFits(ProposedViewSize(width: widths.card, height: nil)).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let inset =
            ChatPanelReadingColumn.inset(in: bounds.width) - ChatPanelReadingColumn.inset(in: widths.settled)
        subviews.first?.place(
            at: CGPoint(x: bounds.minX + inset, y: bounds.minY),
            proposal: ProposedViewSize(width: widths.settled, height: bounds.height))
    }
}

struct ChatSideChatSettledText: ViewModifier {
    let widths: ChatSideChatWidths
    @Environment(\.displayScale) private var displayScale

    func body(content: Content) -> some View {
        ChatSideChatSettledLayout(growth: widths.growth, widths: widths, scale: displayScale) { content }
            .clipShape(ChatSideChatSettledClip(growth: widths.growth, widths: widths))
    }
}

private struct ChatSideChatSettledLayout: Layout {
    var growth: CGFloat
    let widths: ChatSideChatWidths
    let scale: CGFloat

    var animatableData: CGFloat {
        get { growth }
        set { growth = newValue }
    }

    private var isMoving: Bool { widths.isMoving(at: growth) }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        guard isMoving, let available = proposal.width, available.isFinite else {
            return content.sizeThatFits(proposal)
        }
        let card = size(of: content, in: available, for: widths.card).height
        let fullScreen = size(of: content, in: available, for: widths.fullScreen).height
        return CGSize(width: available, height: shown(from: card, to: fullScreen))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let content = subviews.first else { return }
        guard isMoving else {
            content.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
            return
        }
        content.place(
            at: CGPoint(x: bounds.minX, y: bounds.maxY), anchor: .bottomLeading,
            proposal: ProposedViewSize(size(of: content, in: bounds.width, for: widths.settled)))
    }

    private func size(of content: LayoutSubview, in available: CGFloat, for panelWidth: CGFloat) -> CGSize {
        let column = ChatTimelineMetrics.maximumContentWidth
        let current = shown(from: widths.card, to: widths.fullScreen)
        let settled = max(0, available + min(panelWidth, column) - min(current, column)).snapped(to: scale)
        return CGSize(
            width: settled, height: content.sizeThatFits(ProposedViewSize(width: settled, height: nil)).height)
    }

    private func shown(from card: CGFloat, to fullScreen: CGFloat) -> CGFloat {
        (card + (fullScreen - card) * min(1, max(0, growth))).snapped(to: scale)
    }
}

private struct ChatSideChatSettledClip: Shape {
    var growth: CGFloat
    let widths: ChatSideChatWidths

    private static let reach: CGFloat = 100

    var animatableData: CGFloat {
        get { growth }
        set { growth = newValue }
    }

    func path(in rect: CGRect) -> Path {
        Path(widths.isMoving(at: growth) ? rect : rect.insetBy(dx: -Self.reach, dy: -Self.reach))
    }
}
