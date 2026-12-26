import SwiftUI
import UIKit
import HeelerCore
import HeelerDomain

extension ToolbarContent {
    @ToolbarContentBuilder
    func toolbarItemBackground(_ visibility: Visibility) -> some ToolbarContent {
        if #available(iOS 26.0, *) {
            sharedBackgroundVisibility(visibility)
        } else {
            self
        }
    }
}

@MainActor
final class ConsoleScrollActivity {
    private(set) var isScrolling = false
    private var idleActions: [String: @MainActor () -> Void] = [:]

    func setScrolling(_ active: Bool) {
        guard isScrolling != active else { return }
        isScrolling = active
        guard !active, !idleActions.isEmpty else { return }
        let actions = idleActions
        idleActions.removeAll(keepingCapacity: true)
        for action in actions.values {
            action()
        }
    }

    func runWhenIdle(key: String, _ action: @escaping @MainActor () -> Void) {
        if isScrolling {
            idleActions[key] = action
        } else {
            idleActions.removeValue(forKey: key)
            action()
        }
    }

    func cancelIdle(key: String) {
        idleActions.removeValue(forKey: key)
    }
}

struct ConsoleListSearch: ViewModifier {
    @Binding var text: String
    @Binding var isPresented: Bool
    var focus: FocusState<ConsoleTab?>.Binding
    let tab: ConsoleTab
    let prompt: LocalizedStringKey
    let showsField: Bool
    var scrollActivity: ConsoleScrollActivity? = nil

    @Environment(\.isSidebarColumn) private var isSidebarColumn
    @State private var listHidesField = false
    @State private var isSearchReady = false

    private var idleKey: String { "console.searchReady.\(tab.rawValue)" }

    private var defersUntilAppeared: Bool {
        !isSidebarColumn && UIDevice.current.userInterfaceIdiom == .phone
    }

    private var allowsSearch: Bool {
        showsField && !(listHidesField && text.isEmpty && !isPresented)
    }

    private var attachesSearch: Bool {
        allowsSearch && (!defersUntilAppeared || isSearchReady || isPresented || !text.isEmpty)
    }

    private var markReady: (@MainActor @Sendable () -> Void)? {
        guard defersUntilAppeared, allowsSearch, !attachesSearch else { return nil }
        let ready = $isSearchReady
        let scrollActivity = scrollActivity
        let key = idleKey
        return {
            if let scrollActivity {
                scrollActivity.runWhenIdle(key: key) {
                    ready.wrappedValue = true
                }
            } else {
                ready.wrappedValue = true
            }
        }
    }

    func body(content: Content) -> some View {
        content
            .environment(\.markListSearchReady, markReady)
            .background {
                if attachesSearch {
                    Color.clear
                        .allowsHitTesting(false)
                        .searchable(
                            text: $text, isPresented: $isPresented,
                            placement: .navigationBarDrawer(displayMode: .automatic), prompt: prompt)
                        .searchFocused(focus, equals: tab)
                }
            }
            .onChange(of: isPresented) { _, presented in
                if presented {
                    scrollActivity?.cancelIdle(key: idleKey)
                    isSearchReady = true
                }
            }
            .onChange(of: text.isEmpty) { _, isEmpty in
                if !isEmpty {
                    scrollActivity?.cancelIdle(key: idleKey)
                    isSearchReady = true
                }
            }
            .onPreferenceChange(ConsoleListHidesSearch.self) { hides in
                listHidesField = hides
                if hides, text.isEmpty, !isPresented {
                    scrollActivity?.cancelIdle(key: idleKey)
                    isSearchReady = false
                }
            }
            .onDisappear {
                scrollActivity?.cancelIdle(key: idleKey)
            }
    }
}

struct ConsoleListHidesSearch: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

struct ConsoleListFilterChoices: View {
    private enum HostScrollHint: Equatable {
        case fits, moreBelow, atEnd
    }

    let hosts: [HostMachine]
    @Binding var hostFilter: Set<Host.ID>
    let agentStatuses: ConsoleListPresentationStore?
    let counts: [ConsoleAgentStatusFilter: Int]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hostContentHeight: CGFloat = 220
    @State private var statusContentHeight: CGFloat = 220
    @State private var hostScrollHint = HostScrollHint.fits

    static func anchor(under control: CGRect?, in column: CGRect) -> CGPoint {
        guard let control, !control.isEmpty else { return CGPoint(x: column.width - 44, y: 100) }
        return CGPoint(x: control.midX - column.minX, y: control.maxY - column.minY)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if hosts.count > 1 {
                heading("Host")
                ScrollView {
                    VStack(spacing: 0) {
                        choice(String(localized: "All Hosts"), selected: hostFilter.isEmpty) { hostFilter.removeAll() }
                        ForEach(hosts) { @Sendable host in
                            MainActorContent {
                                choice(host.name, selected: host.isSelected(by: hostFilter)) {
                                    hostFilter = host.toggled(in: hostFilter)
                                }
                            }
                        }
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { hostContentHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicatorsFlash(onAppear: true)
                .frame(minHeight: 44, idealHeight: min(hostContentHeight, 220), maxHeight: min(hostContentHeight, 220))
                .accessibilityIdentifier("console.filters.hosts")
                .onScrollGeometryChange(for: HostScrollHint.self) { geometry in
                    guard geometry.contentSize.height > geometry.containerSize.height + 1 else { return .fits }
                    return geometry.visibleRect.maxY < geometry.contentSize.height - 1 ? .moreBelow : .atEnd
                } action: { _, hint in
                    hostScrollHint = hint
                }
                Image(systemName: "chevron.down.2")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: hostScrollHint == .fits ? 0 : 16)
                    .opacity(hostScrollHint == .moreBelow ? 1 : 0)
                    .allowsHitTesting(false)
                    .accessibilityLabel("More Hosts below")
                    .accessibilityHidden(hostScrollHint != .moreBelow)
                if agentStatuses != nil { Divider().padding(.vertical, 6) }
            }
            if let agentStatuses {
                heading("Agent Status")
                ScrollView {
                    VStack(spacing: 0) {
                        choice(String(localized: "All Status"), selected: agentStatuses.statusFilter.isEmpty) {
                            agentStatuses.clearStatusFilter()
                        }
                        .accessibilityIdentifier("agents.status-filter.all")
                        ForEach(ConsoleAgentStatusFilter.allCases) { @Sendable filter in
                            MainActorContent {
                                choice(
                                    filter.title(count: counts[filter] ?? 0),
                                    selected: agentStatuses.statusFilter.contains(filter)
                                ) {
                                    agentStatuses.toggleStatusFilter(filter)
                                }
                                .accessibilityIdentifier("agents.status-filter.\(filter.rawValue)")
                            }
                        }
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { statusContentHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(minHeight: 44, idealHeight: min(statusContentHeight, 400), maxHeight: min(statusContentHeight, 400))
            }
        }
        .padding(.vertical, 8)
        .frame(width: 300)
    }

    private func heading(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 4)
            .accessibilityAddTraits(.isHeader)
    }

    private func choice(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : .snappy) { action() }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "checkmark")
                    .font(.caption.weight(.semibold))
                    .frame(width: 16)
                    .opacity(selected ? 1 : 0)
                    .accessibilityHidden(true)
                Text(title)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct SidebarListMenu: View {
    let shown: ConsoleTab
    let lists: [ConsoleTab]
    @Binding var isPresented: Bool
    @Binding var frame: CGRect?

    static func anchor(under title: CGRect?, in column: CGRect) -> CGPoint {
        guard let title, !title.isEmpty else { return CGPoint(x: 44, y: 40) }
        return CGPoint(x: title.midX - column.minX, y: title.maxY - column.minY - 4)
    }

    var body: some View {
        ZStack(alignment: .leading) {
            ForEach(lists) { @Sendable list in SidebarListTitle(title: list.title).hidden() }
            Button { isPresented = true } label: { SidebarListTitle(title: shown.title) }
                .buttonStyle(SidebarListTitleButtonStyle())
                .contentShape(.hoverEffect, Capsule().inset(by: 4))
                .hoverEffect(.highlight)
                .accessibilityHint("Switches to another list")
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                    frame = $0
                }
        }
    }
}

struct SidebarListChoices: View {
    let shown: ConsoleTab
    let lists: [ConsoleTab]
    @Binding var isPresented: Bool
    let select: (ConsoleTab) -> Void
    @ScaledMetric(relativeTo: .body) private var symbolWidth: CGFloat = 24

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(lists) { @Sendable list in
                MainActorContent {
                    Button {
                        isPresented = false
                        select(list)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "checkmark")
                                .font(.body.weight(.semibold))
                                .opacity(list == shown ? 1 : 0)
                                .accessibilityHidden(true)
                            Image(systemName: Self.symbol(for: list))
                                .frame(width: symbolWidth)
                                .accessibilityHidden(true)
                            Text(list.title)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 16)
                        .frame(minHeight: 44)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .accessibilityAddTraits(list == shown ? .isSelected : [])
                }
            }
        }
        .padding(.vertical, 6)
        .frame(minWidth: 220)
        .presentationCompactAdaptation(.popover)
    }

    private static func symbol(for list: ConsoleTab) -> String {
        switch list {
        case .terminals: "terminal"
        case .github: ConsoleTab.gitHubSymbol
        case .usage: "chart.bar.xaxis"
        default: "sparkles"
        }
    }
}

struct SidebarListTitle: View {
    let title: String

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.headline)
                .lineLimit(1)
                .fixedSize()
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 18, height: 18)
                .background(Color(uiColor: .tertiarySystemFill), in: .circle)
                .accessibilityHidden(true)
        }
        .foregroundStyle(.primary)
        .dynamicTypeSize(.large)
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .frame(minHeight: 44)
        .contentShape(.rect)
    }
}

struct SidebarListTitleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.35 : 1)
    }
}

struct SidebarListShown: ViewModifier {
    let isShown: Bool

    func body(content: Content) -> some View {
        content
            .environment(\.isSidebarListShown, isShown)
            .opacity(isShown ? 1 : 0)
            .allowsHitTesting(isShown)
            .disabled(!isShown)
            .accessibilityElement(children: isShown ? .contain : .ignore)
            .accessibilityHidden(!isShown)
    }
}

struct SidebarIconBadge: View {
    let label: Text?

    var body: some View {
        if let label {
            label
                .font(.caption2.weight(.semibold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .frame(minWidth: 16, minHeight: 16)
                .background(.red, in: Capsule())
                .offset(x: -3, y: 3)
                .allowsHitTesting(false)
        }
    }
}

struct HostUpdatesPrompt: ViewModifier {
    let updates: HostUpdatesStore?
    let isAtRoot: Bool
    let isCovered: @MainActor () -> Bool
    @State private var isShowing = false
    @Environment(\.scenePhase) private var scenePhase

    private var isDue: Bool {
        updates?.isPromptDue == true && isAtRoot && scenePhase == .active
    }

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $isShowing) {
                if let updates { HostUpdatesView(store: updates, isPrompt: true) }
            }
            .task(id: isDue) {
                while isDue, !Task.isCancelled {
                    if !isCovered() {
                        present()
                        return
                    }
                    try? await Task.sleep(for: .seconds(1))
                }
            }
    }

    private func present() {
        guard let updates, updates.isPromptDue else { return }
        updates.promptDidShow()
        isShowing = true
    }
}

struct SidebarIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .imageScale(.large)
            .foregroundStyle(.primary)
            .frame(width: 44, height: 44)
            .contentShape(.rect)
            .opacity(configuration.isPressed ? 0.35 : 1)
            .roundPointerHighlight()
    }
}

extension View {
    func roundPointerHighlight() -> some View {
        contentShape(.hoverEffect, .circle).hoverEffect(.highlight)
    }

    @ViewBuilder
    func bottomBar(@ViewBuilder _ content: () -> some View) -> some View {
        if #available(iOS 26.0, *) {
            safeAreaBar(edge: .bottom, content: content)
        } else {
            safeAreaInset(edge: .bottom) { content().background(.bar) }
        }
    }
}

struct ListRowVerticalInsets: ViewModifier {
    let length: CGFloat

    init(_ length: CGFloat) {
        self.length = length
    }

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.listRowInsets(.vertical, length)
        } else {
            content.listRowInsets(EdgeInsets(top: length, leading: 16, bottom: length, trailing: 16))
        }
    }
}

struct ConsoleStatusBarModifier: ViewModifier {
    let scheme: ColorScheme?

    @ViewBuilder
    func body(content: Content) -> some View {
        #if compiler(>=6.4)
        if #available(iOS 27.0, *) {
            content
                .toolbarVisibility(.visible, for: .statusBar)
                .toolbarColorScheme(scheme, for: .statusBar)
        } else {
            content
                .toolbarColorScheme(scheme, for: .navigationBar)
        }
        #else
        content
            .toolbarColorScheme(scheme, for: .navigationBar)
        #endif
    }
}

struct SidebarListChrome<Footer: View>: ViewModifier {
    let shown: ConsoleTab
    let lists: [ConsoleTab]
    @Binding var isPresented: Bool
    @Binding var titleFrame: CGRect?
    let select: (ConsoleTab) -> Void
    let footer: Footer

    func body(content: Content) -> some View {
        content
            .navigationTitle(shown.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    SidebarListMenu(shown: shown, lists: lists, isPresented: $isPresented, frame: $titleFrame)
                }
                .toolbarItemBackground(.hidden)
            }
            .toolbar(removing: .title)
            .toolbar(removing: .sidebarToggle)
            .bottomBar { footer }
            .overlay {
                GeometryReader { proxy in
                    let anchor = SidebarListMenu.anchor(under: titleFrame, in: proxy.frame(in: .global))
                    Color.clear
                        .frame(width: 1, height: 1)
                        .popover(isPresented: $isPresented, arrowEdge: .top) {
                            SidebarListChoices(
                                shown: shown, lists: lists, isPresented: $isPresented, select: select)
                        }
                        .position(anchor)
                }
                .ignoresSafeArea(.container, edges: .top)
                .allowsHitTesting(false)
            }
    }
}

struct SplitColumnTheme: ViewModifier {
    let colors: ThemeColors?
    let fill: KeyPath<ThemeColors, Color>

    func body(content: Content) -> some View {
        if let colors {
            content
                .wearsTheme(colors)
                .containerBackground(colors[keyPath: fill], for: .navigation)
        } else {
            content
        }
    }
}

struct ConsoleAgentListStyle: ViewModifier {
    let showsCards: Bool
    @Environment(\.isSidebarColumn) private var isSidebarColumn
    @Environment(\.defaultMinListRowHeight) private var minRowHeight

    func body(content: Content) -> some View {
        if showsCards {
            content
                .environment(\.defaultMinListRowHeight, 0)
                .environment(\.workspaceCardMinRowHeight, minRowHeight)
                .listStyle(.insetGrouped)
                .listSectionSpacing(.custom(ConsoleWorkspaceCardMetrics.gap))
                .scrollContentBackground(.hidden)
                .background(isSidebarColumn ? Color.clear : Color(uiColor: .systemBackground))
        } else {
            content.listStyle(.plain)
        }
    }
}

struct ConsoleAgentListScrollFreeze: ViewModifier {
    let presentation: ConsoleListPresentationStore
    let rowChanges: AgentRowChanges
    let mode: ConsoleListPresentationMode
    var scrollActivity: ConsoleScrollActivity? = nil

    private nonisolated static func scrollPosition(for geometry: ScrollGeometry) -> ConsoleListScrollPosition {
        let offsetFromTop = geometry.contentOffset.y + geometry.contentInsets.top
        let maxOffsetFromTop = max(
            0,
            geometry.contentSize.height + geometry.contentInsets.top + geometry.contentInsets.bottom
                - geometry.containerSize.height)
        return ConsoleListScrollPosition(
            offsetFromTop: offsetFromTop,
            maxOffsetFromTop: maxOffsetFromTop)
    }

    func body(content: Content) -> some View {
        content
            .onScrollPhaseChange { _, newPhase, context in
                let active = newPhase.isScrolling
                rowChanges.setScrollActive(active)
                let position = Self.scrollPosition(for: context.geometry)
                if active {
                    scrollActivity?.setScrolling(true)
                    presentation.setScrollActive(true, userInitiated: newPhase == .interacting)
                    presentation.updateScrollPosition(position)
                } else {
                    presentation.updateScrollPosition(position)
                    presentation.setScrollActive(false)
                    scrollActivity?.setScrolling(false)
                }
            }
            .onScrollGeometryChange(for: ConsoleListScrollPosition.self) { geometry in
                Self.scrollPosition(for: geometry)
            } action: { _, position in
                presentation.updateScrollPosition(position)
            }
            .onDisappear {
                rowChanges.setScrollActive(false)
                presentation.resetScrollTracking()
                scrollActivity?.setScrolling(false)
            }
            .onChange(of: mode) { _, _ in
                rowChanges.setScrollActive(false)
                presentation.resetScrollTracking()
                scrollActivity?.setScrolling(false)
            }
    }
}

struct ConsoleDetailCoresRetention: ViewModifier {
    let cores: ConsoleDetailCores
    let held: Set<ConsoleSelection>

    func body(content: Content) -> some View {
        content.onChange(of: held) { _, held in cores.keep(only: held) }
    }
}

struct ConsoleOutcomeNoticeAlert: ViewModifier {
    let console: ConsoleStore
    @State private var presentedNotice: ConsoleOutcomeNotice?
    @State private var lastDismissedAt: ContinuousClock.Instant?

    func body(content: Content) -> some View {
        let nextID = presentedNotice == nil ? console.outcomeNotices.first?.id : nil
        content
            .task(id: nextID) {
                guard presentedNotice == nil, console.outcomeNotices.first != nil else { return }
                if let lastDismissedAt {
                    let remaining = Duration.milliseconds(350) - lastDismissedAt.duration(to: .now)
                    if remaining > .zero {
                        try? await Task.sleep(for: remaining)
                        guard !Task.isCancelled else { return }
                    }
                }
                guard presentedNotice == nil else { return }
                presentedNotice = console.outcomeNotices.first
            }
            .alert(
                presentedNotice?.title ?? "",
                isPresented: Binding(
                    get: { presentedNotice != nil },
                    set: { isPresented in
                        guard !isPresented, let dismissed = presentedNotice else { return }
                        presentedNotice = nil
                        lastDismissedAt = .now
                        console.dismissOutcomeNotice(dismissed)
                    }),
                presenting: presentedNotice
            ) { _ in
                Button("OK", role: .cancel) {}
            } message: { notice in
                Text(notice.message)
            }
    }
}

extension EnvironmentValues {
    @Entry var detailTopChromeInset: CGFloat = 0
    @Entry var detailBarRow: NavigationBarBand? = nil
    @Entry var detailSurfaceEdges: Edge.Set = .all
    @Entry var isSidebarColumn = false
    @Entry var revealDetailSidebar: (@MainActor @Sendable () -> Void)? = nil
    @Entry var markListSearchReady: (@MainActor @Sendable () -> Void)? = nil
    @Entry var showsDetailBackButton = false
    @Entry var showsDetailSidebarToggle = false
    @Entry var consoleHostFilter: Set<Host.ID> = []
}

struct NavigationBarBand: Equatable {
    var top: CGFloat = 0
    var bottom: CGFloat = 0
}

@MainActor
final class BarItemLocator {
    fileprivate let views = NSHashTable<UIView>.weakObjects()

    func frame(ofItem identifier: String) -> CGRect? {
        for view in views.allObjects {
            if let frame = Self.frame(ofItem: identifier, near: view) { return frame }
        }
        return nil
    }

    private static func frame(ofItem identifier: String, near view: UIView) -> CGRect? {
        guard let window = view.window else { return nil }
        var responder: UIResponder? = view
        while let current = responder {
            if let navigation = (current as? UIViewController)?.navigationController {
                let item = navigation.navigationBar.topItem
                let items = (item?.leadingItemGroups.flatMap(\.barButtonItems) ?? [])
                    + (item?.leftBarButtonItems ?? [])
                    + (item?.trailingItemGroups.flatMap(\.barButtonItems) ?? [])
                    + (item?.rightBarButtonItems ?? [])
                return items.first { $0.accessibilityIdentifier == identifier }?.frame(in: window)
            }
            responder = current.next
        }
        return nil
    }
}

struct BarItemLocatorView: UIViewRepresentable {
    let locator: BarItemLocator

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        locator.views.add(view)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}
}

struct NavigationBarTopReader: UIViewRepresentable {
    let onChange: @MainActor (NavigationBarBand) -> Void

    func makeUIView(context: Context) -> ReaderView {
        ReaderView(onChange: onChange)
    }

    func updateUIView(_ view: ReaderView, context: Context) {
        view.onChange = onChange
        view.report()
    }

    final class ReaderView: UIView {
        var onChange: @MainActor (NavigationBarBand) -> Void
        private var reported: NavigationBarBand?

        init(onChange: @escaping @MainActor (NavigationBarBand) -> Void) {
            self.onChange = onChange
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
            report()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            report()
        }

        func report() {
            guard window != nil, let navigation = enclosingNavigationController() else {
                return
            }
            let bar = navigation.navigationBar
            let frame = bar.convert(bar.bounds, to: navigation.view)
            let band = NavigationBarBand(top: frame.minY, bottom: frame.maxY)
            guard band != reported else { return }
            reported = band
            let onChange = onChange
            Task { @MainActor in onChange(band) }
        }

        private func enclosingNavigationController() -> UINavigationController? {
            var responder: UIResponder? = self
            while let current = responder {
                if let controller = current as? UIViewController,
                    let navigation = controller.navigationController
                {
                    return navigation
                }
                responder = current.next
            }
            return nil
        }
    }
}
