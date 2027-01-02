import SwiftUI
import HeelerExtensionCore
import HeelerCore
import HeelerDomain

/// Workspace navigation docked to the terminal's trailing edge: a slim handle
/// that costs the output neither width nor height. The rail and strip it
/// replaced both took space from the output the user came to read.
///
/// The handle rests where the user last left it: a long press lifts it and
/// the drag that follows slides it along the edge (``EdgeDockLift``).
struct WorkspaceTerminalDrawer: View {
    let terminals: [ConsoleTerminal]
    let selectedPaneID: String
    let edgeDock: EdgeDockSettings
    var palette: TerminalThemePalette = .system
    let onSelect: (ConsoleTerminal) -> Void
    /// Opens a fresh shell tab in the Workspace; nil hides the New Terminal
    /// button (no launch directory to open it in).
    var onNewTerminal: (() -> Void)? = nil
    /// A creation in flight: the button shows progress and takes no hit.
    var isCreatingTerminal = false
    let readScreen: @MainActor @Sendable (String) async throws -> ANSIScreen
    let agentStatus: @MainActor (ConsoleTerminal) -> AgentStatus?
    let opensOnChat: @MainActor (ConsoleTerminal) -> Bool
    var onOpen: () -> Void = {}
    /// The vertical spans of the other controls on the same edge, in this
    /// drawer's space. The resting handle steps around them.
    var clearedSpans: [ClosedRange<CGFloat>] = []

    var layout: PaneLayoutThumbnail {
        PaneLayoutThumbnail(terminals: terminals, selectedPaneID: selectedPaneID, status: agentStatus)
    }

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
    /// One accessibility nudge moves the handle by its own height.
    private static let nudge: CGFloat = 68

    @State private var isLifted = false
    @State private var liftTravel: CGFloat = 0

    /// Tab order, then Pane order within the Tab: the same order the Console's
    /// Terminals list shows for this Workspace.
    static func ordered(_ terminals: [ConsoleTerminal]) -> [ConsoleTerminal] {
        terminals.sorted {
            ($0.tabPosition ?? Int.max, $0.snapshotOrder)
                < ($1.tabPosition ?? Int.max, $1.snapshotOrder)
        }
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

    /// Keeps the resting handle clear of the other controls on the same edge.
    func clearing(_ spans: [ClosedRange<CGFloat>]) -> Self {
        var copy = self
        copy.clearedSpans = spans
        return copy
    }

    func opening(_ action: @escaping () -> Void) -> Self {
        var copy = self
        copy.onOpen = action
        return copy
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
            handle(top: handleTop, height: height)
                .offset(y: handleTop)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        }
        .foregroundStyle(palette.foreground)
    }

    private func dock(handleTop top: CGFloat, height: CGFloat) {
        edgeDock.setFraction(Self.fraction(handleTop: top, height: height), for: .workspaceDrawer)
        liftTravel = 0
    }

    private func handle(top: CGFloat, height: CGFloat) -> some View {
        Image(systemName: "chevron.left")
            .font(.system(size: 13, weight: .semibold))
            .modifier(TerminalFloatingGlyph(palette: palette))
            .frame(width: Self.handleSize.width, height: Self.handleSize.height)
            .background { surface }
            .frame(width: Self.handleHitWidth, alignment: .trailing)
            .contentShape(.rect)
            .onTapGesture {
                guard !isLifted else { return }
                onOpen()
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
            .accessibilityAction { onOpen() }
            .accessibilityAction(named: "Move up") {
                dock(handleTop: Self.nudged(
                    from: top, by: -Self.nudge, height: height, clearing: clearedSpans), height: height)
            }
            .accessibilityAction(named: "Move down") {
                dock(handleTop: Self.nudged(
                    from: top, by: Self.nudge, height: height, clearing: clearedSpans), height: height)
            }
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

    /// The handle's surface, squared off on the edge it is docked to.
    private var surface: some View {
        TerminalEdgeTabBackground(palette: palette)
    }
}
