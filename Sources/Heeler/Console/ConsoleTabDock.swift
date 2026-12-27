import HeelerCore
import HeelerDomain
import SwiftUI
import UIKit

extension ConsoleTab {
    var symbol: String {
        switch self {
        case .agents: "sparkles"
        case .terminals: "terminal"
        case .github: ConsoleTab.gitHubSymbol
        case .usage: "chart.bar.xaxis"
        case .hosts: "server.rack"
        case .settings: "gearshape"
        }
    }
}

extension EnvironmentValues {
    @Entry var tabDockRoom: CGFloat = 0
}

@MainActor
@Observable
final class ConsoleTabDockState {
    private(set) var isExpanded = false
    private(set) var isListReturning = false
    @ObservationIgnored var frame = CGRect.zero
    @ObservationIgnored fileprivate weak var touches: UIGestureRecognizer?
    @ObservationIgnored private var folding: Task<Void, Never>?

    var window: UIWindow? { touches?.view?.window }

    func expand(animated: Bool, foldsAfter delay: Duration?) {
        setExpanded(true, animated: animated)
        fold(after: delay, animated: animated)
    }

    func fold(animated: Bool) {
        folding?.cancel()
        folding = nil
        setExpanded(false, animated: animated)
    }

    func fold(after delay: Duration?, animated: Bool) {
        folding?.cancel()
        folding = delay.map { delay in
            Task { [weak self] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                self?.setExpanded(false, animated: animated)
            }
        }
    }

    func listWillReturn() {
        if !isListReturning { isListReturning = true }
    }

    func detailDidChange() {
        if isListReturning { isListReturning = false }
    }

    private func setExpanded(_ expanded: Bool, animated: Bool) {
        guard isExpanded != expanded else { return }
        withAnimation(animated ? .snappy(duration: 0.38) : nil) { isExpanded = expanded }
    }
}

struct ConsoleTabDock: View {
    static let room: CGFloat = 50
    private static let side: CGFloat = 48
    private static let height: CGFloat = 60
    private static let edge: CGFloat = 12
    private static let slotInset: CGFloat = 4

    let dock: ConsoleTabDockState
    let tabs: () -> [ConsoleTab]
    let current: () -> ConsoleTab
    let badge: () -> Text?
    let isShown: () -> Bool
    let onSelect: (ConsoleTab) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

    var body: some View {
        let isShown = isShown()
        GeometryReader { proxy in
            let isExpanded = dock.isExpanded
            let bottom = proxy.safeAreaInsets.bottom
            let height = isExpanded ? Self.height : Self.side
            let center = max(bottom + 18, Self.height / 2 + 8)
            bar(isExpanded: isExpanded, width: min(proxy.size.width - Self.edge * 2, CGFloat(tabs().count) * 84))
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { dock.frame = $0 }
                .scaleEffect(isShown ? 1 : 0.7)
                .opacity(isShown ? 1 : 0)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: isShown)
                .offset(x: Self.edge, y: bottom - center + height / 2)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        }
        .ignoresSafeArea(.keyboard)
        .allowsHitTesting(isShown)
        .accessibilityHidden(!isShown)
        .onChange(of: isShown) { _, isShown in
            if !isShown { dock.fold(animated: false) }
        }
    }

    private func bar(isExpanded: Bool, width: CGFloat) -> some View {
        let tabs = tabs()
        let current = current()
        let badge = badge()
        let slot = (width - Self.slotInset * 2) / CGFloat(max(tabs.count, 1))
        let itemWidth = isExpanded ? slot : Self.side
        let itemHeight = isExpanded ? Self.height : Self.side
        let place = { (tab: ConsoleTab) in
            isExpanded ? Self.slotInset + slot * CGFloat(tabs.firstIndex(of: tab) ?? 0) : 0
        }
        return ZStack(alignment: .leading) {
            Capsule()
                .fill(Color(uiColor: .tertiarySystemFill))
                .frame(width: itemWidth, height: itemHeight - (isExpanded ? Self.slotInset * 2 : 0))
                .offset(x: place(current))
                .opacity(isExpanded ? 1 : 0)
                .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: current)
            ForEach(tabs) { tab in
                let isCurrent = tab == current
                Button { pick(tab, current: current) } label: {
                    ConsoleTabDockLabel(
                        tab: tab, isCurrent: isCurrent, isExpanded: isExpanded,
                        badge: tab == .hosts ? badge : nil, showsDot: isCurrent && badge != nil)
                        .frame(width: itemWidth, height: itemHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(ConsoleTabDockButtonStyle())
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(isCurrent ? .isSelected : [])
                .accessibilityShowsLargeContentViewer { Label(tab.title, systemImage: tab.symbol) }
                .accessibilityIdentifier("console.tab.\(tab.rawValue)")
                .accessibilityHidden(!isExpanded)
                .animation(
                    reduceMotion ? nil : isExpanded ? .easeOut(duration: 0.2).delay(0.05) : .easeOut(duration: 0.12)
                ) { $0.opacity(isExpanded || isCurrent ? 1 : 0) }
                .offset(x: place(tab))
                .zIndex(isCurrent ? 1 : 0)
            }
            .allowsHitTesting(isExpanded)
            if !isExpanded {
                Button(action: expand) {
                    Color.clear.contentShape(Circle())
                }
                .buttonStyle(.plain)
                .transition(.identity)
                .zIndex(2)
                .accessibilityLabel("Show Tabs")
                .accessibilityValue(current.title)
                .accessibilityIdentifier("console.tabs")
            }
        }
        .frame(width: isExpanded ? width : Self.side, height: itemHeight, alignment: .leading)
        .clipShape(Capsule())
        .contentShape(Capsule())
        .modifier(ConsoleTabDockGlass())
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isExpanded ? .isTabBar : [])
    }

    private func expand() {
        dock.expand(animated: !reduceMotion, foldsAfter: voiceOverEnabled ? nil : .seconds(4))
    }

    private func pick(_ tab: ConsoleTab, current: ConsoleTab) {
        onSelect(tab)
        dock.fold(after: tab == current ? .zero : .seconds(1.5), animated: !reduceMotion)
    }
}

private struct ConsoleTabDockLabel: View {
    let tab: ConsoleTab
    let isCurrent: Bool
    let isExpanded: Bool
    let badge: Text?
    let showsDot: Bool

    var body: some View {
        ZStack {
            Image(systemName: tab.symbol)
                .font(.system(size: 20, weight: .medium))
                .overlay(alignment: .topTrailing) {
                    ZStack(alignment: .topTrailing) { mark }
                }
                .offset(y: isExpanded ? -8 : 0)
            Text(tab.title)
                .font(.system(size: 10, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 4)
                .offset(y: isExpanded ? 14 : 6)
                .opacity(isExpanded ? 1 : 0)
        }
        .foregroundStyle(isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
    }

    @ViewBuilder
    private var mark: some View {
        if let badge {
            badge
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .frame(minWidth: 17, minHeight: 17)
                .background(.red, in: Capsule())
                .fixedSize()
                .offset(x: 11, y: -6)
                .opacity(isExpanded ? 1 : 0)
        }
        if showsDot {
            Circle()
                .fill(.red)
                .frame(width: 8, height: 8)
                .offset(x: 5, y: -3)
                .opacity(isExpanded ? 0 : 1)
        }
    }
}

private struct ConsoleTabDockButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.6 : 1)
    }
}

private struct ConsoleTabDockGlass: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.glassEffect(.regular.interactive(), in: Capsule())
        } else {
            content
                .background(.regularMaterial, in: Capsule())
                .overlay { Capsule().strokeBorder(Color(uiColor: .separator), lineWidth: 0.5) }
                .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
        }
    }
}

struct ConsoleTabDockRoom: ViewModifier {
    let request: ConsoleTabBarBridge.Request
    @Environment(\.tabDockRoom) private var room

    func body(content: Content) -> some View {
        content
            .background { NavigationStackInset(bottom: room) }
            .background {
                if room > 0 { ConsoleTabBarBridge(chromeScheme: nil, hidesBar: true, request: request) }
            }
            .toolbarVisibility(room > 0 ? .hidden : .automatic, for: .tabBar)
    }
}

struct ConsoleTabDockDismissal: UIGestureRecognizerRepresentable {
    let dock: ConsoleTabDockState
    let animates: Bool

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator(dock: dock)
    }

    func makeUIGestureRecognizer(context: Context) -> UITapGestureRecognizer {
        let recognizer = UITapGestureRecognizer()
        recognizer.cancelsTouchesInView = false
        recognizer.delegate = context.coordinator
        context.coordinator.animates = animates
        dock.touches = recognizer
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UITapGestureRecognizer, context: Context) {
        context.coordinator.animates = animates
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private let dock: ConsoleTabDockState
        fileprivate var animates = true

        init(dock: ConsoleTabDockState) {
            self.dock = dock
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            if dock.isExpanded, !dock.frame.contains(touch.location(in: nil)) { dock.fold(animated: animates) }
            return false
        }
    }
}

@MainActor
enum ConsoleTabReturn {
    static func perform(in window: UIWindow?) {
        guard let tabs = controllers(under: window?.rootViewController).first(where: { $0 is UITabBarController })
                as? UITabBarController
        else { return }
        let navigations = controllers(under: tabs.selectedViewController).compactMap { $0 as? UINavigationController }
        if let pushed = navigations.first(where: { $0.viewControllers.count > 1 }) {
            pushed.popToRootViewController(animated: true)
            return
        }
        guard let list = scrollViews(under: tabs.selectedViewController?.viewIfLoaded)
            .max(by: { $0.bounds.width < $1.bounds.width })
        else { return }
        let titleRise = navigations.first.map { foldedTitleHeight(in: $0) } ?? 0
        list.setContentOffset(
            CGPoint(x: list.contentOffset.x, y: -list.adjustedContentInset.top - titleRise), animated: true)
    }

    private static func foldedTitleHeight(in navigation: UINavigationController) -> CGFloat {
        let bar = navigation.navigationBar
        guard !navigation.isNavigationBarHidden, bar.prefersLargeTitles,
            navigation.topViewController?.navigationItem.largeTitleDisplayMode != .never
        else { return 0 }
        return max(0, 96 - bar.frame.height)
    }

    private static func controllers(under root: UIViewController?) -> [UIViewController] {
        var found = root.map { [$0] } ?? []
        var index = 0
        while index < found.count {
            found.append(contentsOf: found[index].children)
            index += 1
        }
        return found
    }

    private static func scrollViews(under root: UIView?) -> [UIScrollView] {
        var views = root.map { [$0] } ?? []
        var found: [UIScrollView] = []
        while let view = views.popLast() {
            guard !view.isHidden, view.alpha > 0 else { continue }
            if let scroll = view as? UIScrollView,
                scroll.contentSize.height + scroll.adjustedContentInset.top + scroll.adjustedContentInset.bottom
                    > scroll.bounds.height
            {
                found.append(scroll)
                continue
            }
            views.append(contentsOf: view.subviews)
        }
        return found
    }
}
