import HeelerDomain
import SwiftUI
import UIKit

/// What the Console's regular-width tab bar needs from UIKit, which SwiftUI
/// offers no handle for. An iPad beside its sidebar hides the bar, which
/// leaves a wide iPhone's. Lives in a list tab's content, so the
/// tab bar controller it reaches is the Console's own.
///
/// A compact Agent push hides the bar as well. SwiftUI's own hide reaches
/// the pushed detail's bottom safe area only once the push settles, so the
/// detail would lay its input chrome out a bar's height too high and then
/// drop it. Hiding the bar as soon as it is asked keeps that inset out of
/// the detail's first layout.
///
/// A bridge in a tab off screen gets no updates, and one that kept its own
/// last request hid the bar of a list that needs it: a window narrowing
/// from beside the sidebar brought back a tab whose bridge last saw the
/// sidebar. Every bridge reads the latest request from one shared
/// `Request`, and holds the bar to it in both directions.
///
/// A tab shown for the first time after launch is laid out with the
/// floating bar inside its top safe area: its split view starts a bar's
/// height too low, until a later visit or a rotation recomputes it. A change
/// of the bar's visibility recomputes it at once.
///
/// The bar's glass also ignores `toolbarColorScheme(_:for: .tabBar)`, so
/// over a dark terminal it renders a light glass on near-black: a flat gray
/// pill with dark labels. The bar takes the terminal's chrome scheme here
/// instead, as the status bar above it does, and gives it back when the
/// list tab leaves the screen.
struct ConsoleTabBarBridge: UIViewRepresentable {
    /// The scheme the floating bar renders in; nil follows the app.
    let chromeScheme: ColorScheme?
    /// Whether the bar should be hidden.
    let hidesBar: Bool
    /// Shared by the bridges of every tab of one Console.
    let request: Request

    /// What the Console last asked of its bar.
    @MainActor
    final class Request {
        fileprivate var chromeScheme: ColorScheme?
        fileprivate var hidesBar = false
        fileprivate let bridges = NSHashTable<BridgeView>.weakObjects()

        func detailWillLeave() {
            Task { @MainActor [bridges] in
                for bridge in bridges.allObjects { bridge.showBarForReturnToList() }
            }
        }
    }

    func makeUIView(context: Context) -> BridgeView {
        request.hidesBar = hidesBar
        request.chromeScheme = chromeScheme
        let view = BridgeView(request: request)
        request.bridges.add(view)
        return view
    }

    func updateUIView(_ view: BridgeView, context: Context) {
        request.hidesBar = hidesBar
        request.chromeScheme = chromeScheme
        view.applyRequest()
    }

    final class BridgeView: UIView {
        /// The bridge that last styled each tab bar controller's chrome. A
        /// tab switch can bring the arriving tab's bridge into the window
        /// before the leaving one goes; only the owner resets the style.
        private static let owners =
            NSMapTable<UITabBarController, BridgeView>.weakToWeakObjects()

        private enum ListReturn {
            case none
            case animating
            case done
        }

        private let request: Request
        private var hasSettledSafeArea = false
        private var listReturn = ListReturn.none
        private weak var styledController: UITabBarController?

        init(request: Request) {
            self.request = request
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) is unavailable")
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            // Leaving for Hosts or Settings, whose bar follows the app.
            guard window != nil else { return resetChromeScheme() }
            // A bar hidden after the first layout leaves its height in the
            // split view columns' top insets until the window resizes.
            // Hidden now, it never adds it.
            applyVisibility()
            applyChromeScheme()
            // The floating bar is regular width's; a compact bar sits at the
            // bottom, outside the safe area in question.
            guard !hasSettledSafeArea, traitCollection.horizontalSizeClass == .regular
            else { return }
            hasSettledSafeArea = true
            // After the layout pass that attached this tab; toggling during
            // it leaves the stale inset in place.
            Task { @MainActor [weak self] in self?.settleSafeArea() }
        }

        func applyRequest() {
            applyVisibility()
            applyChromeScheme()
        }

        private func applyVisibility() {
            guard window != nil, let controller = tabBarController, listReturn != .animating
            else { return }
            if listReturn == .done, !request.hidesBar { listReturn = .none }
            let hidesBar = request.hidesBar && listReturn == .none
            guard controller.isTabBarHidden != hidesBar else { return }
            controller.setTabBarHidden(hidesBar, animated: false)
        }

        fileprivate func showBarForReturnToList() {
            guard window != nil, listReturn == .none, let controller = tabBarController,
                controller.isTabBarHidden, let pop = returnToList(in: controller)
            else { return }
            let tracksPop = pop.animate(alongsideTransition: nil) { [weak self] context in
                guard let self else { return }
                listReturn = context.isCancelled ? .none : .done
                applyVisibility()
            }
            guard tracksPop else { return }
            listReturn = .animating
            controller.setTabBarHidden(false, animated: true)
        }

        private func returnToList(
            in controller: UITabBarController
        ) -> (any UIViewControllerTransitionCoordinator)? {
            guard let navigation = Self.outermostNavigation(in: controller.selectedViewController),
                let pop = navigation.transitionCoordinator, !pop.isCancelled,
                let list = navigation.viewControllers.first,
                pop.viewController(forKey: .to) === list,
                pop.viewController(forKey: .from) !== list
            else { return nil }
            return pop
        }

        private static func outermostNavigation(
            in root: UIViewController?
        ) -> UINavigationController? {
            var queue = root.map { [$0] } ?? []
            while !queue.isEmpty {
                let controller = queue.removeFirst()
                if let navigation = controller as? UINavigationController { return navigation }
                queue.append(contentsOf: controller.children)
            }
            return nil
        }

        /// The bar's views can be rebuilt by a rotation or size change.
        override func layoutSubviews() {
            super.layoutSubviews()
            applyChromeScheme()
        }

        private var tabBarController: UITabBarController? {
            var responder: UIResponder? = self
            while let current = responder {
                if let controller = current as? UITabBarController { return controller }
                responder = current.next
            }
            return nil
        }

        /// Hides and shows the bar within one turn of the run loop, so
        /// nothing renders in between and the visibility ends where it was.
        private func settleSafeArea() {
            guard window != nil, let controller = tabBarController else { return }
            let isHidden = controller.isTabBarHidden
            controller.setTabBarHidden(!isHidden, animated: false)
            controller.setTabBarHidden(isHidden, animated: false)
        }

        /// Every view of the tab bar controller except the one holding the
        /// selected tab's content (this view's own ancestor) is bar chrome.
        /// Only the tab on screen may style it; the others are out of the
        /// window.
        private func applyChromeScheme() {
            guard window != nil, let controller = tabBarController else { return }
            let style: UIUserInterfaceStyle =
                switch request.chromeScheme {
                case .dark: .dark
                case .light: .light
                default: .unspecified
                }
            for chrome in controller.view.subviews where !isDescendant(of: chrome) {
                if chrome.overrideUserInterfaceStyle != style {
                    chrome.overrideUserInterfaceStyle = style
                }
            }
            styledController = controller
            Self.owners.setObject(self, forKey: controller)
        }

        private func resetChromeScheme() {
            guard let controller = styledController,
                Self.owners.object(forKey: controller) === self
            else { return }
            for chrome in controller.view.subviews
            where chrome.overrideUserInterfaceStyle != .unspecified {
                chrome.overrideUserInterfaceStyle = .unspecified
            }
            Self.owners.removeObject(forKey: controller)
            styledController = nil
        }
    }
}

struct ConsoleDetailDepartureProbe: UIViewControllerRepresentable {
    let tab: ConsoleTab
    let request: Request
    let onDepart: (UIViewControllerTransitionCoordinator, UIWindow) -> Void
    let onLeaveForList: () -> Void

    @MainActor
    final class Request {
        fileprivate var probes: [ConsoleTab: WeakProbe] = [:]

        func popToList(
            in tab: ConsoleTab,
            animated: Bool,
            onComplete: @escaping @MainActor () -> Void
        ) -> Bool {
            guard let probe = probes[tab]?.value,
                let navigation = probe.navigationController,
                navigation.viewIfLoaded?.window != nil,
                navigation.viewControllers.count > 1,
                let popped = navigation.popToRootViewController(animated: animated),
                !popped.isEmpty
            else { return false }
            if let coordinator = navigation.transitionCoordinator {
                coordinator.animate(alongsideTransition: nil) { context in
                    guard !context.isCancelled else { return }
                    onComplete()
                }
            } else {
                onComplete()
            }
            return true
        }
    }

    fileprivate struct WeakProbe {
        weak var value: ProbeController?
    }

    func makeUIViewController(context: Context) -> ProbeController {
        let controller = ProbeController(onDepart: onDepart, onLeaveForList: onLeaveForList)
        request.probes[tab] = WeakProbe(value: controller)
        return controller
    }

    func updateUIViewController(_ controller: ProbeController, context: Context) {
        controller.onDepart = onDepart
        controller.onLeaveForList = onLeaveForList
        request.probes[tab] = WeakProbe(value: controller)
    }

    static func dismantleUIViewController(_ controller: ProbeController, coordinator: ()) {
        controller.onDepart = { _, _ in }
        controller.onLeaveForList = {}
    }

    final class ProbeController: UIViewController {
        fileprivate var onDepart: (UIViewControllerTransitionCoordinator, UIWindow) -> Void
        fileprivate var onLeaveForList: () -> Void

        init(
            onDepart: @escaping (UIViewControllerTransitionCoordinator, UIWindow) -> Void,
            onLeaveForList: @escaping () -> Void
        ) {
            self.onDepart = onDepart
            self.onLeaveForList = onLeaveForList
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) is unavailable")
        }

        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
            view.isAccessibilityElement = false
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            guard let departure = transitionCoordinator,
                let list = navigationController?.viewControllers.first,
                departure.viewController(forKey: .to) === list
            else { return }
            if let window = view.window { onDepart(departure, window) }
            guard departure.isInteractive else { return onLeaveForList() }
            departure.notifyWhenInteractionChanges { [weak self] context in
                guard !context.isCancelled else { return }
                self?.onLeaveForList()
            }
        }
    }
}
