import SwiftUI
import UIKit

@MainActor
@Observable
final class ConsoleRailExpansion {
    static let slide = Animation.snappy(duration: 0.32)
    private static let paneShown: CGFloat = 74
    private static let widest: CGFloat = 340
    private static let narrowPage: CGFloat = 280

    private(set) var isOpen = false
    private(set) var progress: CGFloat = 0
    private(set) var openWidth: CGFloat = 328
    private(set) var hasNarrowPage = false
    var leadingInset: CGFloat = 0
    @ObservationIgnored private var dragStart: CGFloat = 0

    var travel: CGFloat { openWidth - ConsoleRailLayout.width }
    var width: CGFloat { ConsoleRailLayout.width + travel * progress }

    func between(_ closed: CGFloat, _ open: CGFloat) -> CGFloat {
        closed + (open - closed) * progress
    }

    func ramp(_ start: CGFloat, _ end: CGFloat) -> CGFloat {
        min(max((progress - start) / (end - start), 0), 1)
    }

    func fit(in width: CGFloat) {
        let next = max(ConsoleRailLayout.width, min(width - Self.paneShown, Self.widest))
        if openWidth != next { openWidth = next }
        let isNarrow = width - ConsoleRailLayout.width < Self.narrowPage
        if hasNarrowPage != isNarrow { hasNarrowPage = isNarrow }
    }

    func setOpen(_ open: Bool, animated: Bool) {
        withAnimation(animated ? Self.slide : nil) {
            if isOpen != open { isOpen = open }
            let end: CGFloat = open ? 1 : 0
            if progress != end { progress = end }
        }
    }

    func beginDrag() {
        dragStart = progress
    }

    func drag(by distance: CGFloat) {
        guard travel > 0 else { return }
        let next = min(max(dragStart + distance / travel, 0), 1)
        if progress != next { progress = next }
    }

    func opens(at velocity: CGFloat) -> Bool {
        velocity > 300 || (progress > 0.4 && velocity > -300)
    }
}

@MainActor
@Observable
final class ConsoleRailJoint {
    nonisolated static let cornerHeight: CGFloat = 24

    private(set) var tabY: CGFloat = 0
    private(set) var offset: CGFloat = 0
    @ObservationIgnored private var scrolled: CGFloat = 0

    var stretch: CGFloat { tabY == 0 ? max(0, -offset) : 0 }

    var cornerShare: CGFloat {
        let top = tabY == 0 ? min(0, -offset) : tabY + ConsoleRailTab.inset - offset
        let below = offset - tabY - ConsoleRailTab.inset - ConsoleRailTab.height - ConsoleRailTab.join
        let clearance = below > 0 ? below : top - ConsoleRailTab.join
        return min(max(clearance / Self.cornerHeight, 0), 1)
    }

    func scroll(to next: CGFloat) {
        scrolled = next
        follow()
    }

    func select(_ y: CGFloat) {
        if tabY != y { tabY = y }
        follow()
    }

    private func follow() {
        let next = min(max(scrolled, tabY == 0 ? -600 : tabY - 48), tabY + 120)
        if offset != next { offset = next }
    }
}

struct ConsoleRailWindow: Shape {
    var width: CGFloat
    var corner: CGFloat = ConsoleRailJoint.cornerHeight

    var animatableData: CGFloat {
        get { width }
        set { width = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path(
            CGRect(x: rect.minX - 1000, y: rect.minY - 1000, width: width + 1000, height: rect.height + 2000))
        path.addRect(
            CGRect(x: rect.minX + width, y: rect.minY, width: corner, height: corner))
        return path
    }
}

struct ConsoleRailPan: UIGestureRecognizerRepresentable {
    let isEnabled: Bool
    let expansion: ConsoleRailExpansion
    let settle: (Bool) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator(expansion: expansion, converter: converter)
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.maximumNumberOfTouches = 1
        recognizer.delegate = context.coordinator
        recognizer.isEnabled = isEnabled
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        if recognizer.isEnabled != isEnabled { recognizer.isEnabled = isEnabled }
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began:
            expansion.beginDrag()
            recognizer.setTranslation(.zero, in: nil)
        case .changed: expansion.drag(by: recognizer.translation(in: nil).x)
        case .ended: settle(expansion.opens(at: recognizer.velocity(in: nil).x))
        case .cancelled, .failed: settle(expansion.isOpen)
        default: break
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private let expansion: ConsoleRailExpansion
        private let converter: CoordinateSpaceConverter

        init(expansion: ConsoleRailExpansion, converter: CoordinateSpaceConverter) {
            self.expansion = expansion
            self.converter = converter
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            expansion.isOpen
                || converter.convert(globalPoint: touch.location(in: nil)).x <= ConsoleRailLayout.width
                || !Self.isOnRow(touch.view)
        }

        private static func isOnRow(_ view: UIView?) -> Bool {
            var view = view
            while let current = view {
                if current is UICollectionReusableView { return true }
                view = current.superview
            }
            return false
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: nil)
            return (expansion.isOpen ? -velocity.x : velocity.x) > abs(velocity.y)
        }

        func gestureRecognizer(
            _ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer
        ) -> Bool {
            other is UIPanGestureRecognizer && !(other is UIScreenEdgePanGestureRecognizer)
        }
    }
}
