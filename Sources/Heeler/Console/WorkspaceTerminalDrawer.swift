import SwiftUI

/// Workspace navigation docked to the terminal's trailing edge: a slim handle
/// that costs the output neither width nor height, and expands in place into
/// a panel listing the Workspace's terminals. The rail and strip it replaced
/// both took space from the output the user came to read; a system menu hid
/// the list behind a popup that never felt attached to the edge.
///
/// The handle rests where the user last left it: a long press lifts it and
/// the drag that follows slides it along the edge (``EdgeDockLift``).
struct WorkspaceTerminalDrawer: View {
    let terminals: [ConsoleTerminal]
    let selectedPaneID: String
    let edgeDock: EdgeDockSettings
    var palette: TerminalThemePalette = .system
    /// `var` so a host can wrap it: Agent detail and the Shell Terminal
    /// capture the keyboard state before a route leaves their screen.
    var onSelect: (ConsoleTerminal) -> Void
    /// Opens a fresh shell tab in the Workspace; nil hides the New Terminal
    /// button (no launch directory to open it in).
    var onNewTerminal: (() -> Void)? = nil
    /// A creation in flight: the button shows progress and takes no hit.
    var isCreatingTerminal = false
    /// Set while a header menu opens the panel in place of the handle.
    var headerExpansion: Binding<Bool>?
    /// Where the panel's top edge sits, in global space, while a header
    /// opens it: just below the header.
    var headerPanelTop: CGFloat = 0
    /// The vertical spans of the other controls on the same edge, in this
    /// drawer's space. The resting handle steps around them.
    var clearedSpans: [ClosedRange<CGFloat>] = []

    static let handleSize = CGSize(width: TerminalEdgeTabBackground.width, height: 68)
    /// The handle's hit area reaches past its visible edge into the terminal.
    static let handleHitWidth: CGFloat = 44
    /// How far content resting beside the handle keeps from the trailing
    /// edge: the handle and a small gap. The terminal keeps its full width.
    static let contentClearance: CGFloat = handleSize.width + 4
    /// The space kept between the handle and another control on the edge.
    static let edgeGap: CGFloat = 4
    /// A saved fraction does not round-trip a top exactly; a handle this
    /// close to a span's edge counts as clear of it.
    private static let overlapTolerance: CGFloat = 0.5
    static let panelWidth: CGFloat = 248
    static let rowHeight: CGFloat = 44
    static let headerHeight: CGFloat = 36
    static let footerHeight: CGFloat = 44
    static let visibleRowLimit = 6
    private static let rowSpacing: CGFloat = 2
    private static let panelBottomInset: CGFloat = 6
    /// One accessibility nudge moves the handle by its own height.
    private static let nudge: CGFloat = 68

    @State private var isExpanded = false
    @State private var isLifted = false
    @State private var liftTravel: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .subheadline) private var scaledPanelWidth: CGFloat = WorkspaceTerminalDrawer.panelWidth
    @ScaledMetric(relativeTo: .subheadline) private var scaledRowHeight: CGFloat = WorkspaceTerminalDrawer.rowHeight
    @ScaledMetric(relativeTo: .footnote) private var scaledHeaderHeight: CGFloat = 44
    @ScaledMetric(relativeTo: .subheadline) private var scaledFooterHeight: CGFloat = WorkspaceTerminalDrawer.footerHeight

    /// Tab order, then Pane order within the Tab: the same order the Console's
    /// Terminals list shows for this Workspace.
    var orderedTerminals: [ConsoleTerminal] {
        Self.ordered(terminals)
    }

    static func ordered(_ terminals: [ConsoleTerminal]) -> [ConsoleTerminal] {
        terminals.sorted {
            ($0.tabPosition ?? Int.max, $0.snapshotOrder)
                < ($1.tabPosition ?? Int.max, $1.snapshotOrder)
        }
    }

    /// The panel's height for `count` terminals: header, up to six rows, the
    /// bottom inset, and the New Terminal footer when one is offered. Pure so
    /// placement and the rendered frame agree.
    static func panelHeight(count: Int, hasFooter: Bool = false) -> CGFloat {
        let rows = min(max(count, 1), visibleRowLimit)
        return headerHeight + CGFloat(rows) * rowHeight
            + CGFloat(rows - 1) * rowSpacing + panelBottomInset
            + (hasFooter ? footerHeight : 0)
    }

    /// Where the handle's top edge sits inside `height`: where it rests from
    /// the remembered fraction, plus any lift in progress, clamped to the edge.
    /// A resting handle that would overlap a span in `clearing` moves to the
    /// nearest clear place above, or below when there is none above, and
    /// stays put when there is no clear place at all. The other controls
    /// cannot move, so the handle is the one that gives way. A lift starts
    /// from where the handle sits and follows the finger, wherever the
    /// other controls are.
    static func handleTop(
        fraction: CGFloat, liftTravel: CGFloat, height: CGFloat,
        clearing: [ClosedRange<CGFloat>] = []
    ) -> CGFloat {
        let travel = max(0, height - handleSize.height)
        let resting = clear(min(max(fraction * travel, 0), travel), of: clearing, travel: travel)
        return min(max(resting + liftTravel, 0), travel)
    }

    /// Where an accessibility nudge of `step` from `top` lands: the next
    /// place clear of `clearing` in the nudge's direction, so a nudge can
    /// pass another control instead of being turned back by it.
    static func nudged(
        from top: CGFloat, by step: CGFloat, height: CGFloat, clearing: [ClosedRange<CGFloat>]
    ) -> CGFloat {
        let travel = max(0, height - handleSize.height)
        return clear(min(max(top + step, 0), travel), of: clearing, travel: travel, downward: step > 0)
    }

    private static func clear(
        _ top: CGFloat, of clearing: [ClosedRange<CGFloat>], travel: CGFloat, downward: Bool = false
    ) -> CGFloat {
        // The handle tops that would overlap each span, gap included.
        let blocked = clearing.map { ($0.lowerBound - edgeGap - handleSize.height)...($0.upperBound + edgeGap) }
        func isClear(_ y: CGFloat) -> Bool {
            y >= -overlapTolerance && y <= travel + overlapTolerance
                && !blocked.contains { y > $0.lowerBound + overlapTolerance && y < $0.upperBound - overlapTolerance }
        }
        guard !isClear(top) else { return top }
        let candidates = blocked.flatMap { [$0.lowerBound, $0.upperBound] }.filter(isClear)
        let above = candidates.filter { $0 <= top }.max()
        let below = candidates.filter { $0 >= top }.min()
        return (downward ? below ?? above : above ?? below) ?? top
    }

    /// The fraction a handle dropped at `top` should remember.
    static func fraction(handleTop top: CGFloat, height: CGFloat) -> CGFloat {
        let travel = max(0, height - handleSize.height)
        guard travel > 0 else { return 0 }
        return top / travel
    }

    /// The open panel centres on the handle it grew from, held inside the
    /// terminal so no row lands off screen.
    static func panelTop(handleTop: CGFloat, panelHeight: CGFloat, height: CGFloat) -> CGFloat {
        let centred = handleTop + handleSize.height / 2 - panelHeight / 2
        return min(max(centred, 0), max(0, height - panelHeight))
    }

    /// Keeps the resting handle clear of the other controls on the same edge.
    func clearing(_ spans: [ClosedRange<CGFloat>]) -> Self {
        var copy = self
        copy.clearedSpans = spans
        return copy
    }

    /// Hands the panel to a header menu: the handle steps aside, and the
    /// panel drops from the top instead of growing out of the edge.
    func openedFromHeader(_ isExpanded: Binding<Bool>, panelTop: CGFloat) -> Self {
        var copy = self
        copy.headerExpansion = isExpanded
        copy.headerPanelTop = panelTop
        return copy
    }

    private var expanded: Bool {
        headerExpansion?.wrappedValue ?? isExpanded
    }

    /// The surface's own theme colours, like every other floating control.
    func palette(_ palette: TerminalThemePalette) -> Self {
        var copy = self
        copy.palette = palette
        return copy
    }

    var body: some View {
        GeometryReader { geometry in
            let height = geometry.size.height
            let handleTop = Self.handleTop(
                fraction: edgeDock.fraction(for: .workspaceDrawer),
                liftTravel: liftTravel, height: height, clearing: clearedSpans)
            ZStack(alignment: .topTrailing) {
                if expanded {
                    // A tap anywhere else closes the panel instead of reaching
                    // the terminal underneath it.
                    Color.clear
                        .contentShape(.rect)
                        .onTapGesture { setExpanded(false) }
                        .accessibilityHidden(true)
                    let rows = min(max(terminals.count, 1), Self.visibleRowLimit)
                    let headerHeight = max(44, scaledHeaderHeight)
                    let rowHeight = max(Self.rowHeight, scaledRowHeight)
                    let footerHeight = max(Self.footerHeight, scaledFooterHeight)
                    let desiredHeight = headerHeight + CGFloat(rows) * rowHeight
                        + CGFloat(rows - 1) * Self.rowSpacing + Self.panelBottomInset
                        + (onNewTerminal != nil ? footerHeight : 0)
                    let panelHeight = min(desiredHeight, max(0, height - 8))
                    let panelWidth = min(max(Self.panelWidth, scaledPanelWidth), max(Self.panelWidth, geometry.size.width - 24))
                    let top = headerExpansion == nil
                        ? Self.panelTop(
                            handleTop: handleTop, panelHeight: panelHeight, height: height)
                        : min(
                            max(headerPanelTop - geometry.frame(in: .global).minY, 0),
                            max(0, height - panelHeight))
                    panel(width: panelWidth, height: panelHeight, headerHeight: headerHeight, footerHeight: footerHeight)
                        .offset(y: top)
                        .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
                } else if headerExpansion == nil {
                    handle(top: handleTop, height: height)
                        .offset(y: handleTop)
                        .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        }
        .foregroundStyle(palette.foreground)
        .onChange(of: selectedPaneID) { _, _ in
            if expanded { setExpanded(false) }
        }
    }

    private func setExpanded(_ expanded: Bool) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.24)) {
            if let headerExpansion {
                headerExpansion.wrappedValue = expanded
            } else {
                isExpanded = expanded
            }
        }
    }

    private func dock(handleTop top: CGFloat, height: CGFloat) {
        edgeDock.setFraction(Self.fraction(handleTop: top, height: height), for: .workspaceDrawer)
        liftTravel = 0
    }

    private func handle(top: CGFloat, height: CGFloat) -> some View {
        Image(systemName: "chevron.left")
            .font(.system(size: 13, weight: .semibold))
            .opacity(TerminalFloatingButtonStyle.iconOpacity)
            .frame(width: Self.handleSize.width, height: Self.handleSize.height)
            .background { surface }
            .frame(width: Self.handleHitWidth, alignment: .trailing)
            .contentShape(.rect)
            .onTapGesture {
                guard !isLifted else { return }
                setExpanded(true)
            }
            .edgeDockLift(
                isLifted: $isLifted,
                onMove: { liftTravel = $0 },
                onDrop: { travel in
                    dock(handleTop: Self.handleTop(
                        fraction: edgeDock.fraction(for: .workspaceDrawer),
                        liftTravel: travel, height: height, clearing: clearedSpans), height: height)
                })
            .hoverEffect(.highlight)
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("Workspace terminals")
            .accessibilityValue(
                terminals.count == 1
                    ? String(localized: "1 terminal") : String(localized: "\(terminals.count) terminals"))
            .accessibilityHint("Shows the terminals in this Workspace")
            .accessibilityAction { setExpanded(true) }
            .accessibilityAction(named: "Move up") {
                dock(handleTop: Self.nudged(
                    from: top, by: -Self.nudge, height: height, clearing: clearedSpans), height: height)
            }
            .accessibilityAction(named: "Move down") {
                dock(handleTop: Self.nudged(
                    from: top, by: Self.nudge, height: height, clearing: clearedSpans), height: height)
            }
    }

    private func panel(width: CGFloat, height: CGFloat, headerHeight: CGFloat, footerHeight: CGFloat) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("Workspace")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(palette.foreground.opacity(0.7))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button {
                    setExpanded(false)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Hide Workspace terminals")
            }
            .padding(.leading, 14)
            .padding(.trailing, 2)
            .frame(minHeight: headerHeight)
            ScrollView(.vertical) {
                VStack(spacing: Self.rowSpacing) {
                    ForEach(orderedTerminals) { @Sendable item in
                        MainActorContent { row(item) }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, Self.panelBottomInset)
            }
            .scrollBounceBehavior(.basedOnSize)
            if let onNewTerminal {
                newTerminalFooter(onNewTerminal, minHeight: footerHeight)
            }
        }
        .frame(width: width, height: height)
        .background {
            TerminalEdgeTabBackground(
                palette: palette, fillOpacity: TerminalEdgeTabBackground.panelFillOpacity)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Workspace terminals")
    }

    /// A row's name and the Tab beside it. Shells are named as the
    /// Terminals list names them (`TerminalRowPresentation`), so one shell
    /// reads alike one tap apart; the Tab is left out when the name already
    /// is the Tab's.
    static func rowName(for terminal: ConsoleTerminal) -> (title: String, tab: String?) {
        guard !terminal.isAgent else { return (terminal.displayTitle, terminal.displayTabTitle) }
        let row = TerminalRowPresentation(terminal: terminal)
        return (row.title, row.tab)
    }

    private func row(_ item: ConsoleTerminal) -> some View {
        let selected = item.paneID == selectedPaneID
        let name = Self.rowName(for: item)
        return Button {
            // Collapse first: a retained Agent surface survives the switch
            // and would otherwise come back with the panel still open.
            setExpanded(false)
            if !selected {
                onSelect(item)
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: item.isAgent ? "sparkles" : "terminal")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 18)
                    .accessibilityHidden(true)
                Text(name.title)
                    .font(.subheadline)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                if let tab = name.tab {
                    Text(tab)
                        .font(.caption)
                        .foregroundStyle(palette.foreground.opacity(0.6))
                        .lineLimit(1)
                        .layoutPriority(1)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(minHeight: Self.rowHeight)
            .background(
                palette.foreground.opacity(selected ? 0.16 : 0),
                in: .rect(cornerRadius: 9))
            .contentShape(.rect(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel(
            item.isAgent
                ? String(localized: "Agent, \(name.title)") : String(localized: "Terminal, \(name.title)"))
        .accessibilityValue(name.tab ?? "")
        .accessibilityHint(selected ? "" : item.displayCwd)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private func newTerminalFooter(_ onNewTerminal: @escaping () -> Void, minHeight: CGFloat) -> some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(palette.foreground.opacity(0.14))
                .frame(height: 1)
                .padding(.horizontal, 10)
            Button {
                setExpanded(false)
                onNewTerminal()
            } label: {
                HStack(spacing: 10) {
                    Group {
                        if isCreatingTerminal {
                            ProgressView()
                                .controlSize(.small)
                                .tint(palette.foreground)
                        } else {
                            Image(systemName: "plus")
                                .font(.system(size: 13, weight: .semibold))
                        }
                    }
                    .frame(width: 18)
                    .accessibilityHidden(true)
                    Text("New Terminal")
                        .font(.subheadline)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, minHeight: minHeight)
                .contentShape(.rect(cornerRadius: 9))
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
            .disabled(isCreatingTerminal)
            .padding(.horizontal, 6)
            .accessibilityLabel("New Terminal")
            .accessibilityHint("Opens a new shell tab in this Workspace")
        }
        .padding(.bottom, Self.panelBottomInset)
        .padding(.top, -Self.panelBottomInset)
    }

    /// The handle's surface, squared off on the edge it is docked to.
    private var surface: some View {
        TerminalEdgeTabBackground(palette: palette)
    }
}
