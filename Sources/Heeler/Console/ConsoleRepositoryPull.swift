import HeelerCore
import HeelerDomain
import Observation
import SwiftUI

@MainActor
@Observable
final class ConsoleRepositoryPull {
    enum Edge {
        case top, bottom
    }

    static let threshold: CGFloat = 40

    private(set) var edge: Edge?
    private(set) var distance: CGFloat = 0
    var showsSearchField = false
    @ObservationIgnored var movesForward = true
    @ObservationIgnored private var isDragging = false

    func begin() {
        isDragging = true
    }

    func update(_ overscroll: ConsoleRepositoryOverscroll) {
        guard isDragging else { return }
        let next: Edge? = overscroll.top > 0 ? .top : overscroll.bottom > 0 ? .bottom : nil
        let nextDistance = max(overscroll.top, overscroll.bottom, 0)
        if edge != next { edge = next }
        if distance != nextDistance { distance = nextDistance }
    }

    func end() -> (edge: Edge, distance: CGFloat)? {
        isDragging = false
        let released = edge.map { (edge: $0, distance: distance) }
        withAnimation(.easeOut(duration: 0.18)) {
            edge = nil
            distance = 0
        }
        return released
    }
}

struct ConsoleRepositoryOverscroll: Equatable {
    let top: CGFloat
    let bottom: CGFloat

    init(_ geometry: ScrollGeometry) {
        let resting = -geometry.contentInsets.top
        let last = max(
            resting,
            geometry.contentSize.height + geometry.contentInsets.bottom - geometry.containerSize.height)
        top = max(0, resting - geometry.contentOffset.y).rounded()
        bottom = max(0, geometry.contentOffset.y - last).rounded()
    }
}

struct ConsoleRepositoryPullTracking: ViewModifier {
    let pull: ConsoleRepositoryPull
    let onRelease: (ConsoleRepositoryPull.Edge, CGFloat) -> Void
    var onSettle: (_ offsetFromTop: CGFloat) -> Void = { _ in }

    func body(content: Content) -> some View {
        content
            .scrollBounceBehavior(.always)
            .onScrollGeometryChange(for: ConsoleRepositoryOverscroll.self) { geometry in
                ConsoleRepositoryOverscroll(geometry)
            } action: { _, overscroll in
                pull.update(overscroll)
            }
            .onScrollPhaseChange { old, new, context in
                if new == .interacting {
                    pull.begin()
                } else if old == .interacting, let released = pull.end() {
                    onRelease(released.edge, released.distance)
                }
                if new == .idle {
                    onSettle(context.geometry.contentOffset.y + context.geometry.contentInsets.top)
                }
            }
    }
}

struct ConsoleRepositoryPullPill: View {
    let pull: ConsoleRepositoryPull
    let edge: ConsoleRepositoryPull.Edge
    let entry: ConsoleWorkspaceEntry?
    let console: ConsoleStore

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let distance = pull.edge == edge ? pull.distance : 0
        let progress = min(max((distance - 4) / 30, 0), 1)
        let isArmed = distance >= ConsoleRepositoryPull.threshold
        HStack(spacing: 8) {
            if let entry {
                ConsoleRepositoryIconView(entry: entry, side: 26, console: console)
            } else {
                ConsoleRailAllIcon(side: 26)
            }
            Text(verbatim: entry?.title ?? String(localized: "All"))
                .font(.callout.weight(.semibold))
                .lineLimit(1)
            Image(systemName: edge == .bottom ? "arrow.up" : "arrow.down")
                .font(.footnote.weight(.semibold))
                .offset(y: isArmed ? (edge == .bottom ? -3 : 3) : 0)
        }
        .foregroundStyle(isArmed ? .primary : .secondary)
        .padding(.leading, 9)
        .padding(.trailing, 14)
        .frame(height: 44)
        .frame(maxWidth: 240)
        .fixedSize(horizontal: true, vertical: false)
        .headerGlass(in: Capsule(), opacity: 1)
        .scaleEffect(isArmed ? 1.06 : 0.9 + 0.1 * progress)
        .opacity(progress)
        .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: isArmed)
        .sensoryFeedback(.impact(weight: .light), trigger: isArmed) { !$0 && $1 }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
