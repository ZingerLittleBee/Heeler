import SwiftUI
import UIKit

struct PullDownGesture: UIGestureRecognizerRepresentable {
    let isEnabled: Bool
    var handleHeight: CGFloat?
    let changed: (CGFloat) -> Void
    let ended: (CGFloat) -> Void

    static let projection: CGFloat = 0.25

    func makeCoordinator(converter: CoordinateSpaceConverter) -> PullDownGestureDelegate {
        PullDownGestureDelegate(converter: converter)
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.maximumNumberOfTouches = 1
        recognizer.delegate = context.coordinator
        context.coordinator.handleHeight = handleHeight
        recognizer.isEnabled = isEnabled
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.handleHeight = handleHeight
        if recognizer.isEnabled != isEnabled { recognizer.isEnabled = isEnabled }
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let distance = recognizer.translation(in: nil).y
        switch recognizer.state {
        case .began, .changed: changed(distance)
        case .ended: ended(distance + recognizer.velocity(in: nil).y * Self.projection)
        case .cancelled: ended(0)
        default: break
        }
    }
}

@MainActor
final class PullDownGestureDelegate: NSObject, UIGestureRecognizerDelegate {
    var handleHeight: CGFloat?
    private let converter: UIGestureRecognizerRepresentableCoordinateSpaceConverter?
    private let touched = NSHashTable<UIScrollView>.weakObjects()

    init(converter: UIGestureRecognizerRepresentableCoordinateSpaceConverter? = nil) {
        self.converter = converter
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        touched.removeAllObjects()
        if let handleHeight, let converter {
            let location = converter.convert(globalPoint: touch.location(in: nil))
            return (0...handleHeight).contains(location.y)
        }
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
        if handleHeight != nil { return abs(velocity.y) > abs(velocity.x) }
        return velocity.y > abs(velocity.x) && !touched.allObjects.contains(where: isScrolledDown)
    }

    func gestureRecognizer(
        _ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer
    ) -> Bool {
        touched.allObjects.contains { $0.panGestureRecognizer === other }
    }

    private func isScrolledDown(_ scrollView: UIScrollView) -> Bool {
        scrollView.isScrollEnabled && scrollView.contentOffset.y > 1 - scrollView.adjustedContentInset.top
    }
}
