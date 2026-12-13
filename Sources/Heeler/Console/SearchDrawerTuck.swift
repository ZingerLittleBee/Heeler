import SwiftUI
import UIKit

extension View {
    func searchDrawerStartsTucked() -> some View {
        modifier(SearchDrawerTuck())
    }
}

private struct SearchDrawerTuck: ViewModifier {
    @Environment(\.isSidebarColumn) private var isSidebarColumn
    @Environment(\.markListSearchReady) private var markListSearchReady

    func body(content: Content) -> some View {
        content.background {
            if !isSidebarColumn {
                if UIDevice.current.userInterfaceIdiom == .phone {
                    SearchDrawerReadyProbe(onReady: markListSearchReady)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                } else {
                    LargeTitleRestorer()
                }
            }
        }
    }
}

private struct SearchDrawerReadyProbe: UIViewControllerRepresentable {
    let onReady: (@MainActor @Sendable () -> Void)?

    func makeUIViewController(context: Context) -> ProbeController {
        ProbeController(onReady: onReady)
    }

    func updateUIViewController(_ controller: ProbeController, context: Context) {
        controller.onReady = onReady
        if onReady != nil, controller.hasAppeared {
            controller.scheduleNotify()
        }
    }

    final class ProbeController: UIViewController {
        var onReady: (@MainActor @Sendable () -> Void)?
        private(set) var hasAppeared = false
        private var awaitsTransition = false
        private var hasScheduledNotify = false
        private var hasScheduledScrollRetry = false

        init(onReady: (@MainActor @Sendable () -> Void)?) {
            self.onReady = onReady
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

        override func loadView() {
            let view = UIView(frame: .zero)
            view.backgroundColor = .clear
            view.isUserInteractionEnabled = false
            view.isAccessibilityElement = false
            self.view = view
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            hasAppeared = true
            scheduleNotify()
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            hasAppeared = false
        }

        func scheduleNotify() {
            guard onReady != nil, !hasScheduledNotify else { return }
            hasScheduledNotify = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.hasScheduledNotify = false
                self.notifyIfSettled()
            }
        }

        private func scheduleScrollRetry() {
            guard hasAppeared, onReady != nil, !hasScheduledScrollRetry else { return }
            hasScheduledScrollRetry = true
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(80)) { [weak self] in
                guard let self else { return }
                self.hasScheduledScrollRetry = false
                self.notifyIfSettled()
            }
        }

        private func notifyIfSettled() {
            guard hasAppeared, let onReady, view.window != nil,
                let owner = owningNavigationItemController()
            else { return }
            if let navigation = owner.navigationController,
                navigation.topViewController !== owner
            {
                return
            }
            if let coordinator = transitionCoordinator
                ?? owner.transitionCoordinator
                ?? owner.navigationController?.transitionCoordinator
            {
                guard !awaitsTransition else { return }
                awaitsTransition = coordinator.animate(alongsideTransition: nil) { [weak self] context in
                    self?.awaitsTransition = false
                    guard !context.isCancelled else { return }
                    self?.scheduleNotify()
                }
                return
            }
            if let ownerView = owner.viewIfLoaded,
                let scrollView = firstScrollView(in: ownerView),
                scrollView.isTracking || scrollView.isDragging || scrollView.isDecelerating
            {
                scheduleScrollRetry()
                return
            }
            onReady()
        }

        private func owningNavigationItemController() -> UIViewController? {
            var current: UIViewController? = parent
            while let candidate = current {
                if let navigation = candidate.navigationController,
                    navigation.viewControllers.contains(candidate)
                {
                    return candidate
                }
                current = candidate.parent
            }
            return parent
        }
    }
}

private struct LargeTitleRestorer: UIViewRepresentable {
    func makeUIView(context: Context) -> RestorerView { RestorerView() }

    func updateUIView(_ view: RestorerView, context: Context) {
        view.scheduleRestoreIfNeeded()
    }

    final class RestorerView: UIView {
        private static let restoredFields = NSHashTable<UISearchController>.weakObjects()
        private var hasRestored = false
        private var awaitsTransition = false

        override func didMoveToWindow() {
            super.didMoveToWindow()
            scheduleRestoreIfNeeded()
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            scheduleRestoreIfNeeded()
        }

        func scheduleRestoreIfNeeded() {
            if window != nil, !hasRestored { setNeedsLayout() }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            if window != nil, !hasRestored { restore() }
        }

        private func restore() {
            guard let controller = searchingController(),
                let searchController = controller.navigationItem.searchController,
                let scrollView = firstScrollView(in: controller.view)
            else { return }
            if let coordinator = controller.transitionCoordinator {
                guard !awaitsTransition else { return }
                awaitsTransition = coordinator.animate(alongsideTransition: nil) {
                    [weak self] _ in
                    self?.awaitsTransition = false
                    self?.setNeedsLayout()
                }
                return
            }
            hasRestored = true
            guard !Self.restoredFields.contains(searchController) else { return }
            Self.restoredFields.add(searchController)
            guard !searchController.isActive else { return }
            let top = -scrollView.adjustedContentInset.top
            guard scrollView.contentOffset.y <= top + 1 else { return }
            controller.navigationController?.navigationBar.sizeToFit()
            controller.navigationController?.view.setNeedsLayout()
        }

        private func searchingController() -> UIViewController? {
            var responder: UIResponder? = self
            while let next = responder?.next {
                if let controller = next as? UIViewController {
                    var candidate: UIViewController? = controller
                    while let current = candidate {
                        if current.navigationItem.searchController != nil { return current }
                        candidate = current.parent
                    }
                    return nil
                }
                responder = next
            }
            return nil
        }
    }
}

@MainActor
private func firstScrollView(in root: UIView) -> UIScrollView? {
    var queue = [root]
    while !queue.isEmpty {
        let view = queue.removeFirst()
        if let scrollView = view as? UIScrollView { return scrollView }
        queue.append(contentsOf: view.subviews)
    }
    return nil
}
