import HeelerDomain
import SwiftUI
import UIKit

@MainActor
@Observable
final class ChatSwarmScroller {
    enum Row: Hashable, Sendable {
        case round(Int)
        case conclusion(Int)
        case notice(Int)
        case narration(Int)
        case group(Int, Int)
        case task(Int)
        case text(String)
    }

    enum Goal: Equatable {
        case top
        case round(Int)
        case task(Int, round: Int)
        case place(Row, distance: CGFloat)
        case visible(Row)
        case near(Row)
    }

    struct Geometry: Equatable, Sendable {
        let offset: CGFloat
        let height: CGFloat
        let bottomInset: CGFloat

        init(_ geometry: ScrollGeometry) {
            offset = geometry.contentOffset.y + geometry.contentInsets.top
            height = geometry.containerSize.height
            bottomInset = geometry.contentInsets.bottom
        }

        func hasSameRoom(as other: Geometry) -> Bool {
            height == other.height && bottomInset == other.bottomInset
        }
    }

    private struct Anchor {
        let row: Row
        let distance: CGFloat
    }

    private(set) var isUnderHeader = false
    private(set) var isPlaced = false
    private(set) var pinnedTitle: Int?
    private(set) var pinnedFooters: Set<Int> = []

    @ObservationIgnored var jump: ((Row) -> Void)?
    @ObservationIgnored private weak var scrollView: UIScrollView?
    @ObservationIgnored private var rows: [Row] = []
    @ObservationIgnored private var frames: [Row: CGRect] = [:]
    @ObservationIgnored private var mounted: [Row: Int] = [:]
    @ObservationIgnored private var leaving: [Row] = []
    @ObservationIgnored private var offset: CGFloat = 0
    @ObservationIgnored private var restingOffset: CGFloat = 0
    @ObservationIgnored private var pinnedTitleHeight: CGFloat = 0
    @ObservationIgnored private var goal: Goal?
    @ObservationIgnored private var goalIsAnimated = false
    @ObservationIgnored private var goalStart = ContinuousClock.now
    @ObservationIgnored private var goalEnd = ContinuousClock.now
    @ObservationIgnored private var goalTask: Task<Void, Never>?
    @ObservationIgnored private var anchor: Anchor?
    @ObservationIgnored private var anchorEnd = ContinuousClock.now
    @ObservationIgnored private var isFollowUpQueued = false

    static let layoutDelay = Duration.milliseconds(30)
    static let openingDelay = Duration.milliseconds(360)
    static let keyboardDelay = Duration.milliseconds(400)

    private static let roundInset: CGFloat = 2
    private static let topSlack: CGFloat = 8
    private static let shortReach: CGFloat = 0.4
    private static let keyboardReach: CGFloat = 0.3
    private static let titleRoom: CGFloat = 62
    private static let settlingTime = Duration.milliseconds(1200)
    private static let anchorLife = Duration.milliseconds(60)
    private static let placingAttempts = 20

    func attach(_ scrollView: UIScrollView?) {
        guard self.scrollView !== scrollView else { return }
        self.scrollView = scrollView
    }

    func scrolled(from previous: Geometry, to geometry: Geometry) {
        offset = geometry.offset
        if geometry.hasSameRoom(as: previous) || isTouched {
            restingOffset = offset
        } else {
            returnToRest()
            queueFollowUp()
        }
        let isUnder = offset > 0.5
        if isUnderHeader != isUnder { isUnderHeader = isUnder }
    }

    func setPinnedTitle(_ task: Int, height: CGFloat?) {
        if let height {
            pinnedTitleHeight = height
            if pinnedTitle != task { pinnedTitle = task }
        } else if pinnedTitle == task {
            pinnedTitleHeight = 0
            pinnedTitle = nil
        }
    }

    func setPinnedFooter(_ task: Int, _ isPinned: Bool) {
        guard pinnedFooters.contains(task) != isPinned else { return }
        if isPinned { pinnedFooters.insert(task) } else { pinnedFooters.remove(task) }
    }

    func prepare(_ rows: [Row]) {
        if rows != self.rows {
            let present = Set(rows)
            frames = frames.filter { row, _ in
                if case .text = row { return true }
                return present.contains(row)
            }
            self.rows = rows
        }
        anchor = nil
        if goal != nil, ContinuousClock.now > goalEnd { goal = nil }
        guard goal == nil, scrollView != nil, offset > 1 else { return }
        var above: Anchor?
        var below: Anchor?
        for row in rows {
            guard isMounted(row), let frame = frames[row] else { continue }
            let distance = frame.minY - offset
            if distance <= 1 {
                if above.map({ $0.distance <= distance }) ?? true { above = Anchor(row: row, distance: distance) }
            } else if below.map({ $0.distance > distance }) ?? true {
                below = Anchor(row: row, distance: distance)
            }
        }
        anchor = above ?? below
        anchorEnd = ContinuousClock.now + Self.anchorLife
    }

    func entered(_ row: Row) {
        mounted[row, default: 0] += 1
    }

    func left(_ row: Row) {
        leaving.append(row)
        guard leaving.count == 1 else { return }
        Task { [weak self] in
            self?.dropLeaving()
        }
    }

    func moved(_ row: Row, to frame: CGRect) {
        frames[row] = frame
        if let anchor, anchor.row == row { hold(anchor, at: frame) }
        queueFollowUp()
    }

    func contentChanged() {
        queueFollowUp()
    }

    func start(at goal: Goal) {
        begin(goal, isAnimated: false, after: .zero)
        if isPlaced { isPlaced = false }
        goalTask = Task { [weak self] in
            for _ in 0..<Self.placingAttempts {
                guard let self, !Task.isCancelled else { return }
                if self.pursue() { break }
                try? await Task.sleep(for: .milliseconds(16))
            }
            guard let self, !Task.isCancelled else { return }
            self.isPlaced = true
        }
    }

    func bring(_ goal: Goal, isAnimated: Bool, after delay: Duration = ChatSwarmScroller.layoutDelay) {
        guard isPlaced else {
            if delay == Self.layoutDelay { start(at: goal) }
            return
        }
        begin(goal, isAnimated: isAnimated, after: delay)
        goalTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            for _ in 0..<Self.placingAttempts {
                guard let self, !Task.isCancelled else { return }
                if self.pursue() { return }
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    func keepTop(of row: Row) {
        guard let frame = frames[row] else { return }
        goal = nil
        goalTask?.cancel()
        var covered: CGFloat = 0
        if case .text = row { covered = pinnedTitleHeight }
        if frame.minY < offset + covered { set(max(0, frame.minY - covered), isAnimated: false) }
    }

    func place(handled: Int?) -> ChatSwarmPanelState.Place? {
        guard isPlaced else { return nil }
        var item: Int?
        var top: CGFloat = 0
        let first = rows.lastIndex { row in
            guard isMounted(row), let frame = frames[row] else { return false }
            return frame.minY <= offset + 1
        }
        for row in rows.prefix(first.map { $0 + 1 } ?? 0).reversed() {
            switch row {
            case .round(let id): item = -id
            case .task(let id): item = id
            case .conclusion, .notice, .narration, .group, .text: continue
            }
            top = self.frame(of: row)?.minY ?? offset
            break
        }
        return ChatSwarmPanelState.Place(
            item: item, offset: Double(item == nil ? 0 : offset - top),
            isAtEnd: greatestOffset.map { $0 > 1 && offset >= $0 - 1 } ?? false, lastSeq: handled)
    }

    func selectText(_ text: String, size: DynamicTypeSize, font: ChatFontOption) {
        guard let scrollView else { return }
        TerminalTextSelectionPresenter.present(
            text: text, font: Self.readingFont(font, at: size), adjustsFontForContentSizeCategory: false,
            accessibilityIdentifier: "chat.text-selection", from: scrollView)
    }

    private static func readingFont(_ option: ChatFontOption, at size: DynamicTypeSize) -> UIFont {
        let font = ChatSwarmMetrics.font(.body, at: size)
        let design: UIFontDescriptor.SystemDesign =
            switch option {
            case .system: .default
            case .rounded: .rounded
            case .serif: .serif
            case .monospaced: .monospaced
            }
        guard let descriptor = font.fontDescriptor.withDesign(design) else { return font }
        return UIFont(descriptor: descriptor, size: font.pointSize)
    }

    private func begin(_ goal: Goal, isAnimated: Bool, after delay: Duration) {
        goalTask?.cancel()
        anchor = nil
        self.goal = goal
        goalIsAnimated = isAnimated
        goalStart = ContinuousClock.now + delay
        goalEnd = goalStart + Self.settlingTime
    }

    private var greatestOffset: CGFloat? {
        guard let scrollView, scrollView.bounds.height > 0, scrollView.contentSize.height > 0 else { return nil }
        return max(0, scrollView.contentSize.height + scrollView.adjustedContentInset.bottom - scrollView.bounds.height)
    }

    private var viewportHeight: CGFloat {
        scrollView.map { $0.bounds.height - $0.adjustedContentInset.top - $0.adjustedContentInset.bottom } ?? 0
    }

    private var isTouched: Bool {
        scrollView.map { $0.isTracking || $0.isDragging || $0.isDecelerating } ?? false
    }

    private func isMounted(_ row: Row) -> Bool {
        mounted.isEmpty || mounted[row] != nil
    }

    private func dropLeaving() {
        for row in leaving {
            guard let count = mounted[row] else { continue }
            mounted[row] = count > 1 ? count - 1 : nil
        }
        leaving.removeAll()
    }

    private func frame(of row: Row) -> CGRect? {
        guard let known = frames[row] else { return nil }
        guard !isMounted(row), let index = rows.firstIndex(of: row) else { return known }
        var gap: CGFloat = 0
        for below in rows[(index + 1)...] {
            guard let frame = frames[below] else { break }
            if isMounted(below) { return known.offsetBy(dx: 0, dy: frame.minY - gap - known.maxY) }
            gap += frame.height
        }
        gap = 0
        for above in rows[..<index].reversed() {
            guard let frame = frames[above] else { break }
            if isMounted(above) { return known.offsetBy(dx: 0, dy: frame.maxY + gap - known.minY) }
            gap += frame.height
        }
        return nil
    }

    private func hold(_ anchor: Anchor, at frame: CGRect) {
        guard ContinuousClock.now < anchorEnd else {
            self.anchor = nil
            return
        }
        let wanted = max(0, frame.minY - anchor.distance)
        if abs(wanted - offset) > 0.5 { set(wanted, isAnimated: false) }
    }

    private func returnToRest() {
        guard isPlaced, goal == nil || ContinuousClock.now > goalEnd, let greatestOffset else { return }
        let wanted = min(restingOffset, greatestOffset)
        if wanted - offset > 0.5 { set(wanted, isAnimated: false, isResting: false) }
    }

    private func set(_ offset: CGFloat, isAnimated: Bool, isResting: Bool = true) {
        guard let scrollView else { return }
        if isResting { restingOffset = offset }
        let y = offset - scrollView.adjustedContentInset.top
        if isAnimated {
            scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: y), animated: true)
        } else {
            self.offset = offset
            scrollView.contentOffset.y = y
        }
    }

    private func queueFollowUp() {
        guard !isFollowUpQueued else { return }
        isFollowUpQueued = true
        Task { [weak self] in
            guard let self else { return }
            isFollowUpQueued = false
            guard isPlaced, goal != nil, ContinuousClock.now >= goalStart else { return }
            _ = pursue()
        }
    }

    private func pursue() -> Bool {
        guard let goal else { return true }
        if ContinuousClock.now > goalEnd || (isPlaced && isTouched) {
            self.goal = nil
            return true
        }
        guard let greatestOffset else { return false }
        guard let wanted = wantedOffset(for: goal, greatestOffset: greatestOffset) else {
            if let row = farRow(of: goal) { jump?(row) }
            return false
        }
        let settled = min(max(0, wanted), greatestOffset)
        restingOffset = settled
        if abs(settled - offset) > 0.5 { set(settled, isAnimated: goalIsAnimated) }
        return true
    }

    private func farRow(of goal: Goal) -> Row? {
        switch goal {
        case .top: nil
        case .round(let id): .round(id)
        case .task(let id, _): .task(id)
        case .place(let row, _), .visible(let row), .near(let row): row
        }
    }

    private func wantedOffset(for goal: Goal, greatestOffset: CGFloat) -> CGFloat? {
        switch goal {
        case .top:
            return 0
        case .round(let id):
            return frame(of: .round(id)).map { roundOffset($0, greatestOffset: greatestOffset) }
        case .task(let id, let round):
            guard let frame = extent(of: .task(id)) else { return nil }
            let start = frames[.round(round)].map { roundOffset($0, greatestOffset: greatestOffset) } ?? frame.minY
            return visibleOffset(frame, from: start)
        case .place(let row, let distance):
            return frame(of: row).map { $0.minY + distance }
        case .visible(let row):
            return extent(of: row).map { visibleOffset($0, from: offset) }
        case .near(let row):
            guard let frame = self.frame(of: row) else { return nil }
            return frame.minY - offset > viewportHeight * Self.keyboardReach ? frame.minY : offset
        }
    }

    private func extent(of row: Row) -> CGRect? {
        guard var extent = frame(of: row) else { return nil }
        guard case .round = row, let index = rows.firstIndex(of: row) else { return extent }
        for following in rows[(index + 1)...] {
            if case .round = following { break }
            guard let frame = frames[following] else { continue }
            if isMounted(following) { extent = extent.union(frame) } else { extent.size.height += frame.height }
        }
        return extent
    }

    private func roundOffset(_ frame: CGRect, greatestOffset: CGFloat) -> CGFloat {
        guard frame.minY >= Self.topSlack else { return 0 }
        let wanted = frame.minY + Self.roundInset
        if wanted <= greatestOffset { return wanted }
        return frame.minY < viewportHeight * Self.shortReach ? 0 : greatestOffset
    }

    private func visibleOffset(_ frame: CGRect, from offset: CGFloat) -> CGFloat {
        let top = frame.minY - offset
        guard top > 0 else { return frame.minY }
        let needed = min(frame.maxY - offset - viewportHeight, top)
        guard needed > 0 else { return offset }
        return offset + (top - needed < Self.titleRoom ? top : needed)
    }
}

struct ChatSwarmScrollProbe: UIViewRepresentable {
    let scroller: ChatSwarmScroller

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.scroller = scroller
        return view
    }

    func updateUIView(_ view: ProbeView, context: Context) {
        view.scroller = scroller
        view.report()
    }

    final class ProbeView: UIView {
        weak var scroller: ChatSwarmScroller?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            report()
        }

        func report() {
            guard window != nil else { return }
            var view = superview
            while let current = view {
                if let scrollView = current as? UIScrollView {
                    scroller?.attach(scrollView)
                    return
                }
                view = current.superview
            }
        }
    }
}
