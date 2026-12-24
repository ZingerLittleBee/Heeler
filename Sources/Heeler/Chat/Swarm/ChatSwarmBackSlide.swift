import SwiftUI
import UIKit

struct ChatSwarmBackSlide: ViewModifier {
    let goBack: () -> Void
    @State private var offset: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let distance: CGFloat = 90

    func body(content: Content) -> some View {
        content
            .offset(x: offset)
            .gesture(
                ChatSwarmBackPan(
                    changed: { offset = reduceMotion ? 0 : max(0, $0) },
                    ended: { distance in
                        if distance > Self.distance { return goBack() }
                        withAnimation(reduceMotion ? nil : ChatPanelMotion.spring) { offset = 0 }
                    }))
    }
}

private struct ChatSwarmBackPan: UIGestureRecognizerRepresentable {
    let changed: (CGFloat) -> Void
    let ended: (CGFloat) -> Void

    private static let projection: CGFloat = 0.15

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.maximumNumberOfTouches = 1
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let distance = recognizer.translation(in: nil).x
        switch recognizer.state {
        case .began, .changed: changed(distance)
        case .ended: ended(distance + recognizer.velocity(in: nil).x * Self.projection)
        case .cancelled: ended(0)
        default: break
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private let touched = NSHashTable<UIScrollView>.weakObjects()

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            touched.removeAllObjects()
            var view = touch.view
            while let current = view, current !== recognizer.view {
                if let scrollView = current as? UIScrollView { touched.add(scrollView) }
                view = current.superview
            }
            return true
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: nil)
            return velocity.x > abs(velocity.y) && !touched.allObjects.contains(where: isScrolledAside)
        }

        func gestureRecognizer(
            _ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer
        ) -> Bool {
            if touched.allObjects.contains(where: { $0.panGestureRecognizer === other }) { return true }
            guard other is UIPanGestureRecognizer, !(other is UIScreenEdgePanGestureRecognizer),
                let view = recognizer.view, let otherView = other.view
            else { return false }
            return view !== otherView && view.isDescendant(of: otherView)
        }

        private func isScrolledAside(_ scrollView: UIScrollView) -> Bool {
            scrollView.isScrollEnabled && scrollView.contentOffset.x > 1 - scrollView.adjustedContentInset.left
        }
    }
}
