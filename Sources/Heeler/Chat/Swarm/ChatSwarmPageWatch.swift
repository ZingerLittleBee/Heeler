import HeelerDomain
import SwiftUI
import UIKit

@MainActor
@Observable
final class ChatSwarmPageWatch {
    private(set) var isUnderHeader = false
    @ObservationIgnored private weak var scrollView: UIScrollView?
    @ObservationIgnored private var observation: NSKeyValueObservation?

    var isAttached: Bool { scrollView?.window != nil }

    func attach(_ scrollView: UIScrollView) {
        guard self.scrollView !== scrollView else { return }
        self.scrollView = scrollView
        observation = scrollView.observe(\.contentOffset) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.update() }
        }
        update()
    }

    func detach() {
        scrollView = nil
        observation = nil
        update()
    }

    private func update() {
        let isUnder = scrollView.map { $0.contentOffset.y + $0.adjustedContentInset.top > 0.5 } ?? false
        if isUnderHeader != isUnder { isUnderHeader = isUnder }
    }
}

struct ChatSwarmPageLine: View {
    let watch: ChatSwarmPageWatch
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Divider()
            .opacity(watch.isUnderHeader ? 1 : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: watch.isUnderHeader)
            .accessibilityHidden(true)
    }
}

struct ChatSwarmPageProbe: UIViewRepresentable {
    let page: ChatSwarmPanelState.Page
    let watch: ChatSwarmPageWatch

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.watch = watch
        return view
    }

    func updateUIView(_ view: ProbeView, context: Context) {
        view.watch = watch
        view.search()
    }

    static func dismantleUIView(_ view: ProbeView, coordinator: ()) {
        view.stop()
    }

    final class ProbeView: UIView {
        weak var watch: ChatSwarmPageWatch?
        private var searching: Task<Void, Never>?

        private static let attempts = 40
        private static let interval = Duration.milliseconds(50)
        private static let levels = 12
        private static let slack: CGFloat = 12

        override func didMoveToWindow() {
            super.didMoveToWindow()
            search()
        }

        func search() {
            searching?.cancel()
            guard window != nil else { return }
            searching = Task { [weak self] in
                for _ in 0..<Self.attempts {
                    guard let self, !Task.isCancelled else { return }
                    if let scrollView = self.pageScrollView() {
                        self.watch?.attach(scrollView)
                        return
                    }
                    try? await Task.sleep(for: Self.interval)
                }
            }
        }

        func stop() {
            searching?.cancel()
            if watch?.isAttached != true { watch?.detach() }
        }

        private func pageScrollView() -> UIScrollView? {
            guard let window, bounds.width > 0, bounds.height > 0 else { return nil }
            let place = convert(bounds, to: window).insetBy(dx: -Self.slack, dy: -Self.slack)
            var container = superview
            for _ in 0..<Self.levels {
                guard let current = container, current !== window else { return nil }
                if let found = Self.scrollView(in: current, filling: place, of: window) { return found }
                container = current.superview
            }
            return nil
        }

        private static func scrollView(in view: UIView, filling place: CGRect, of window: UIWindow) -> UIScrollView? {
            for subview in view.subviews {
                if let scrollView = subview as? UIScrollView {
                    let frame = scrollView.convert(scrollView.bounds, to: window)
                    if place.contains(frame), frame.width > place.width * 0.8, frame.height > place.height * 0.5 {
                        return scrollView
                    }
                } else if let found = Self.scrollView(in: subview, filling: place, of: window) {
                    return found
                }
            }
            return nil
        }
    }
}
