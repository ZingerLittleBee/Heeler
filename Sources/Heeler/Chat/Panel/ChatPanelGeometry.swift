import SwiftUI

extension CGFloat {
    func snapped(to scale: CGFloat) -> CGFloat {
        guard scale > 0 else { return self }
        return (self * scale).rounded() / scale
    }
}

struct ChatPanelInset: Layout {
    var top: CGFloat = 0
    var bottom: CGFloat = 0
    let scale: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(top, bottom) }
        set { (top, bottom) = (newValue.first, newValue.second) }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let inset = top.snapped(to: scale) + bottom.snapped(to: scale)
        let size = content.sizeThatFits(
            ProposedViewSize(width: proposal.width, height: proposal.height.map { max(0, $0 - inset) }))
        return CGSize(width: size.width, height: size.height + inset)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let top = top.snapped(to: scale)
        subviews.first?.place(
            at: CGPoint(x: bounds.minX, y: bounds.minY + top),
            proposal: ProposedViewSize(
                width: bounds.width, height: max(0, bounds.height - top - bottom.snapped(to: scale))))
    }
}

struct ChatPanelPullOffset: ViewModifier, @MainActor Animatable {
    var offset: CGFloat
    let scale: CGFloat

    var animatableData: CGFloat {
        get { offset }
        set { offset = newValue }
    }

    func body(content: Content) -> some View {
        content.offset(y: offset.snapped(to: scale))
    }
}

struct ChatPanelLift<Placement: Layout, Content: View>: View {
    let pull: ChatPanelPull
    let isFullScreen: Bool
    let placement: (CGFloat) -> Placement
    @ViewBuilder let content: Content

    var body: some View {
        let layout = placement(isFullScreen ? 0 : min(0, pull.offset))
        layout { content }
    }
}
