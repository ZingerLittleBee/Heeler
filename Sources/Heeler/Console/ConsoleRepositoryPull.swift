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

    enum Outcome {
        case springBack, hold
        case rest(below: CGFloat)
    }

    static let threshold: CGFloat = 40

    private(set) var edge: Edge?
    private(set) var distance: CGFloat = 0
    var showsSearchField = false
    var searchFieldHeight: CGFloat = 52
    @ObservationIgnored private(set) var movesForward = true
    @ObservationIgnored private(set) var turn = 0
    @ObservationIgnored private var isDragging = false

    func turnPage(forward: Bool) {
        movesForward = forward
        turn += 1
    }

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
        top = max(0, resting - geometry.contentOffset.y)
        bottom = max(0, geometry.contentOffset.y - last)
    }
}

@MainActor
private final class ConsolePulledList {
    weak var probe: UIView?
    private weak var list: UICollectionView?
    private var restingInset: CGFloat = 0
    private var heldInset = UIEdgeInsets.zero

    func find() {
        guard let window = probe?.window else { return }
        var views: [UIView] = [window]
        while let view = views.popLast() {
            if let candidate = view as? UICollectionView, candidate.isDragging {
                if candidate !== list {
                    restingInset = 0
                    heldInset = .zero
                }
                list = candidate
                return
            }
            views.append(contentsOf: view.subviews)
        }
    }

    func rest(below height: CGFloat, animated: Bool) {
        guard let list else { return }
        let offset = list.contentOffset
        restingInset += height
        list.contentInset.top += height
        list.setContentOffset(offset, animated: false)
        let top = CGPoint(x: offset.x, y: -list.adjustedContentInset.top)
        DispatchQueue.main.async { [weak list] in
            list?.setContentOffset(top, animated: animated)
        }
    }

    func endRest() {
        list?.contentInset.top -= restingInset
        restingInset = 0
    }

    func hold() {
        guard let list else { return }
        let offset = list.contentOffset
        let insets = list.adjustedContentInset
        let above = -insets.top - offset.y
        let below = offset.y - (list.contentSize.height + insets.bottom - list.bounds.height)
        if above > 0 {
            heldInset.top += above
            list.contentInset.top += above
        } else if below > 0 {
            heldInset.bottom += below
            list.contentInset.bottom += below
        }
        list.setContentOffset(offset, animated: false)
    }

    func endHold() {
        guard let list, heldInset != .zero else { return }
        list.contentInset.top -= heldInset.top
        list.contentInset.bottom -= heldInset.bottom
        heldInset = .zero
        let insets = list.adjustedContentInset
        let top = -insets.top
        let bottom = max(top, list.contentSize.height + insets.bottom - list.bounds.height)
        list.setContentOffset(
            CGPoint(x: list.contentOffset.x, y: min(max(list.contentOffset.y, top), bottom)), animated: false)
    }
}

private struct ConsolePulledListProbe: UIViewRepresentable {
    let list: ConsolePulledList

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        list.probe = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}
}

struct ConsoleRepositoryPullTracking: ViewModifier {
    let pull: ConsoleRepositoryPull
    let turn: Int
    var restsBelowField = false
    let onRelease: (ConsoleRepositoryPull.Edge, CGFloat) -> ConsoleRepositoryPull.Outcome
    var onSettle: (_ offsetFromTop: CGFloat) -> Void = { _ in }

    @State private var list = ConsolePulledList()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .scrollBounceBehavior(.always)
            .background { ConsolePulledListProbe(list: list) }
            .onScrollGeometryChange(for: ConsoleRepositoryOverscroll.self) { geometry in
                ConsoleRepositoryOverscroll(geometry)
            } action: { _, overscroll in
                pull.update(overscroll)
            }
            .onScrollPhaseChange { old, new, context in
                if new == .interacting {
                    pull.begin()
                    list.find()
                } else if old == .interacting, let released = pull.end() {
                    switch onRelease(released.edge, released.distance) {
                    case .springBack: break
                    case .hold: list.hold()
                    case .rest(let height): list.rest(below: height, animated: !reduceMotion)
                    }
                }
                if new == .idle {
                    onSettle(context.geometry.contentOffset.y + context.geometry.contentInsets.top)
                }
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentInsets.top >= pull.searchFieldHeight - 1
            } action: { _, hasRoom in
                guard !hasRoom, pull.showsSearchField else { return }
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { pull.showsSearchField = false }
            }
            .onChange(of: restsBelowField) { _, rests in
                if !rests { list.endRest() }
            }
            .onChange(of: turn) {
                list.endHold()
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
