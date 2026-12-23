import HeelerDomain
import SwiftUI
import UIKit

@MainActor
@Observable
final class ChatPanelPull {
    var offset: CGFloat = 0

    static let distance: CGFloat = 120

    func follow(_ translation: CGFloat) {
        offset =
            translation > 0
            ? translation : -AgentComposerKeyboardPull.grabberOffset(translation: -translation)
    }

    func end(
        at distance: CGFloat, isFullScreen: Bool, reduceMotion: Bool,
        setFullScreen: (Bool) -> Void, close: () -> Void
    ) {
        if distance > Self.distance {
            close()
            return
        }
        if distance < -Self.distance, !isFullScreen { setFullScreen(true) }
        withAnimation(reduceMotion ? nil : ChatPanelMotion.spring) { offset = 0 }
    }
}

struct ChatPanelDim: View {
    let pull: ChatPanelPull
    @Environment(\.colorScheme) private var colorScheme

    private static let clearingDistance: CGFloat = 500

    var body: some View {
        Color.black
            .opacity(colorScheme == .dark ? 0.45 : 0.2)
            .opacity(1 - min(1, max(0, pull.offset / Self.clearingDistance)))
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }
}

struct ChatPanelPullDown: UIGestureRecognizerRepresentable {
    let isEnabled: Bool
    var handleHeight: CGFloat?
    let changed: (CGFloat) -> Void
    let ended: (CGFloat) -> Void

    private static let projection: CGFloat = 0.25

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator(converter: converter)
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

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var handleHeight: CGFloat?
        private let converter: UIGestureRecognizerRepresentableCoordinateSpaceConverter
        private let touched = NSHashTable<UIScrollView>.weakObjects()

        init(converter: UIGestureRecognizerRepresentableCoordinateSpaceConverter) {
            self.converter = converter
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            touched.removeAllObjects()
            if let handleHeight {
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
}
