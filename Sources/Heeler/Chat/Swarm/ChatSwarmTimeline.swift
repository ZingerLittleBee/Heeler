import HeelerCore
import HeelerDomain
import Observation
import SwiftUI
import UIKit

struct ChatSwarmListStyle: Equatable {
    var theme: ThemeColors
    var textSize: DynamicTypeSize
    var font: ChatFontOption
    var contentInsets = UIEdgeInsets.zero
    var textInset = ChatSwarmMetrics.layerEdge * 2
    var maximumWidth = ChatSwarmMetrics.listMaximumWidth
    var indicatorInset = ChatSwarmMetrics.sideReach
}

struct ChatSwarmListPins {
    var headerHeight: CGFloat
    var footerTail: CGFloat
}

@MainActor
struct ChatSwarmListHooks<ItemID: Hashable & Sendable, Payload: Sendable> {
    var canAnchor: (ItemID) -> Bool = { _ in true }
    var openingPlace: (ChatSwarmListState<ItemID, Payload>, _ isFirst: Bool) -> ChatSwarmListPlace<ItemID>? = {
        _, _ in nil
    }
    var placeChanged: (ChatSwarmListPlace<ItemID>, _ generation: Int) -> Void = { _, _ in }
    var reachedEnd: (ChatSwarmListState<ItemID, Payload>) -> Void = { _ in }
    var contentHeightChanged: (CGFloat) -> Void = { _ in }
    var pins: (ChatSwarmListItem<ItemID, Payload>) -> ChatSwarmListPins? = { _ in nil }
    var pinnedHeader: (ChatSwarmListItem<ItemID, Payload>) -> AnyView = { _ in AnyView(EmptyView()) }
    var pinnedFooter: (ChatSwarmListItem<ItemID, Payload>) -> AnyView = { _ in AnyView(EmptyView()) }
}

@MainActor
@Observable
final class ChatSwarmListChrome {
    fileprivate(set) var isAway = false
    fileprivate(set) var isScrolled = false
    fileprivate(set) var hasMoreBelow = false
    fileprivate(set) var pinsHeader = false
    fileprivate(set) var pinnedFooterHeight: CGFloat = 0
    @ObservationIgnored fileprivate var presentText: (String) -> Void = { _ in }

    func selectText(_ text: String) {
        presentText(text)
    }
}

struct ChatSwarmListView<ItemID: Hashable & Sendable, Payload: Sendable, RowContent: View>: UIViewControllerRepresentable {
    let list: ChatSwarmListState<ItemID, Payload>
    let style: ChatSwarmListStyle
    let pinsFooters: Bool
    let heights: ChatSwarmHeightStore<ItemID>
    let chrome: ChatSwarmListChrome
    let jumpRequest: Int
    let hooks: ChatSwarmListHooks<ItemID, Payload>
    let accessibilityIdentifier: String
    @ViewBuilder let rowContent: @MainActor (ChatSwarmListItem<ItemID, Payload>) -> RowContent

    func makeCoordinator() -> Coordinator {
        Coordinator(jumpRequest: jumpRequest)
    }

    func makeUIViewController(context: Context) -> ChatSwarmListController<ItemID, Payload, RowContent> {
        let controller = ChatSwarmListController<ItemID, Payload, RowContent>(
            style: style,
            heights: heights,
            chrome: chrome,
            hooks: hooks,
            accessibilityIdentifier: accessibilityIdentifier,
            rowContent: rowContent)
        controller.pinsFooters = pinsFooters
        controller.update(list, style: style)
        return controller
    }

    func updateUIViewController(
        _ controller: ChatSwarmListController<ItemID, Payload, RowContent>,
        context: Context
    ) {
        controller.rowContent = rowContent
        controller.hooks = hooks
        controller.pinsFooters = pinsFooters
        controller.update(list, style: style)
        if context.coordinator.jumpRequest != jumpRequest {
            context.coordinator.jumpRequest = jumpRequest
            controller.jumpToLatest()
        }
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiViewController controller: ChatSwarmListController<ItemID, Payload, RowContent>,
        context: Context
    ) -> CGSize? {
        guard let width = proposal.width, width.isFinite, proposal.height == nil else { return nil }
        return CGSize(width: width, height: controller.naturalHeight)
    }

    static func dismantleUIViewController(
        _ controller: ChatSwarmListController<ItemID, Payload, RowContent>,
        coordinator: Coordinator
    ) {
        controller.close()
    }

    @MainActor
    final class Coordinator {
        var jumpRequest: Int

        init(jumpRequest: Int) {
            self.jumpRequest = jumpRequest
        }
    }
}

@MainActor
final class ChatSwarmListController<ItemID: Hashable & Sendable, Payload: Sendable, RowContent: View>:
    UIViewController, UICollectionViewDelegate
{
    typealias Item = ChatSwarmListItem<ItemID, Payload>
    typealias List = ChatSwarmListState<ItemID, Payload>
    typealias Place = ChatSwarmListPlace<ItemID>

    private struct Report: Equatable {
        var generation: Int
        var version: Int
        var height: CGFloat
        var isAtEnd: Bool
        var isScrolled: Bool
        var hasMoreBelow: Bool
        var pinsHeader: Bool
        var footerHeight: CGFloat
    }

    var rowContent: @MainActor (Item) -> RowContent
    var hooks: ChatSwarmListHooks<ItemID, Payload>
    var pinsFooters = true {
        didSet {
            if pinsFooters != oldValue, isViewLoaded { collectionView.setNeedsLayout() }
        }
    }

    private let chrome: ChatSwarmListChrome
    private let listAccessibilityIdentifier: String
    private let layout: ChatSwarmCollectionLayout<ItemID, Payload>
    private let headerBar = ChatSwarmListBar()
    private let footerBar = ChatSwarmListBar()
    private lazy var collectionView = ChatSwarmCollectionView(frame: .zero, collectionViewLayout: layout)
    private var dataSource: UICollectionViewDiffableDataSource<Int, ItemID>?
    private var style: ChatSwarmListStyle
    private var styleRevision = 0
    private var list: List?
    private var heldList: List?
    private var place: Place?
    private var latch = ChatFollowLatch()
    private var isUpdatingRows = false
    private var isPositioning = false
    private var isJumping = false
    private var needsPosition = false
    private var isClosed = false
    private var isRetrying = false
    private var report: Report?
    private var sentHeight: CGFloat?
    private var isReporting = false
    private var bandedCells: [ChatSwarmHostingCell<ItemID>] = []

    var isFollowing: Bool { latch.isFollowing }
    var timeline: UICollectionView { collectionView }

    var naturalHeight: CGFloat {
        guard let list, !list.items.isEmpty else { return 0 }
        return (layout.geometry.totalHeight + style.contentInsets.top + style.contentInsets.bottom).rounded(.up)
    }

    init(
        style: ChatSwarmListStyle,
        heights: ChatSwarmHeightStore<ItemID>,
        chrome: ChatSwarmListChrome,
        hooks: ChatSwarmListHooks<ItemID, Payload>,
        accessibilityIdentifier: String,
        rowContent: @escaping @MainActor (Item) -> RowContent
    ) {
        self.style = style
        self.chrome = chrome
        self.hooks = hooks
        self.listAccessibilityIdentifier = accessibilityIdentifier
        self.rowContent = rowContent
        self.layout = ChatSwarmCollectionLayout(heights: heights)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    override func loadView() {
        collectionView.backgroundColor = .clear
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.alwaysBounceVertical = false
        collectionView.allowsSelection = false
        collectionView.keyboardDismissMode = .none
        collectionView.scrollsToTop = false
        collectionView.selfSizingInvalidation = .enabledIncludingConstraints
        collectionView.accessibilityIdentifier = listAccessibilityIdentifier
        collectionView.delegate = self
        collectionView.willResize = { [weak self] in self?.willResize() }
        collectionView.didLayout = { [weak self] resized in self?.didLayout(resized: resized) }
        collectionView.bars = [headerBar, footerBar]
        for bar in collectionView.bars {
            bar.isHidden = true
            bar.layer.zPosition = 1
            bar.accessibilityElementsHidden = true
            collectionView.addSubview(bar)
        }

        layout.anchorID = { [weak self] in
            guard let self, !latch.isUserScrolling else { return nil }
            return place?.id
        }
        layout.isFollowing = { [weak self] in self?.latch.isFollowing ?? true }
        layout.isPastEnd = { [weak self] in self?.isHeldPastEnd ?? false }
        layout.textInset = style.textInset
        layout.maximumWidth = style.maximumWidth

        let registration = UICollectionView.CellRegistration<ChatSwarmHostingCell<ItemID>, ItemID> {
            [weak self] cell, _, id in
            guard let self, let item = list?.item(id) else { return }
            cell.itemID = id
            cell.contentConfiguration = configuration(id: id, rowContent(item))
            cell.backgroundConfiguration = .clear()
        }
        dataSource = UICollectionViewDiffableDataSource(collectionView: collectionView) {
            collectionView, indexPath, id in
            collectionView.dequeueConfiguredReusableCell(using: registration, for: indexPath, item: id)
        }
        view = collectionView
        applyStyle()

        chrome.presentText = { [weak self] text in self?.presentText(text) }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self, ChatFontTrait.self]) {
            (self: Self, _: UITraitCollection) in
            self.needsPosition = true
            self.layout.invalidateLayout()
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        isJumping = false
    }

    func close() {
        keepPlace()
        isClosed = true
    }

    func update(_ list: List, style: ChatSwarmListStyle) {
        loadViewIfNeeded()
        let restyles = style != self.style
        if restyles {
            self.style = style
            styleRevision += 1
            applyStyle()
        }
        let latest = heldList ?? self.list
        if latest?.generation != list.generation || latest?.version != list.version {
            show(list)
        }
        if restyles { redrawRows() }
    }

    func jumpToLatest() {
        guard let list, !list.items.isEmpty, collectionView.bounds.height > 0 else { return }
        latch.reset()
        place = nil
        isJumping = true
        releaseHeld()
        layoutRows()
        let end = endOffset
        if end - collectionView.contentOffset.y > 2 * collectionView.bounds.height {
            setOffset(max(startOffset, end - collectionView.bounds.height))
            layoutRows()
        }
        animateToEnd(reachesFar: true)
        retryHeld()
        keepPlace()
    }

    private func configuration(id: ItemID, _ content: some View) -> any UIContentConfiguration {
        let style = style
        return UIHostingConfiguration {
            content
                .modifier(ChatFontDesign())
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: style.maximumWidth)
                .frame(maxWidth: .infinity)
                .environment(\.themeColors, style.theme)
                .id(id)
        }
        .margins(.all, 0)
        .minSize(width: 0, height: 0)
    }

    private func applyStyle() {
        let category = UIContentSizeCategory(style.textSize)
        if !traitOverrides.contains(UITraitPreferredContentSizeCategory.self)
            || traitOverrides.preferredContentSizeCategory != category
        {
            traitOverrides.preferredContentSizeCategory = category
        }
        if !traitOverrides.contains(ChatFontTrait.self) || traitOverrides.chatFont != style.font {
            traitOverrides.chatFont = style.font
        }
        if collectionView.contentInset != style.contentInsets {
            collectionView.contentInset = style.contentInsets
        }
        if collectionView.verticalScrollIndicatorInsets.right != style.indicatorInset {
            collectionView.verticalScrollIndicatorInsets.right = style.indicatorInset
        }
        if layout.textInset != style.textInset || layout.maximumWidth != style.maximumWidth {
            layout.textInset = style.textInset
            layout.maximumWidth = style.maximumWidth
            layout.invalidateLayout()
        }
    }

    private func redrawRows() {
        guard let dataSource else { return }
        var snapshot = dataSource.snapshot()
        guard snapshot.numberOfItems > 0 else { return }
        snapshot.reconfigureItems(snapshot.itemIdentifiers)
        UIView.performWithoutAnimation {
            isUpdatingRows = true
            dataSource.apply(snapshot, animatingDifferences: false)
            isUpdatingRows = false
            settle()
        }
    }

    private func show(_ list: List) {
        let isAnswered = !latch.isUserScrolling && list.disclosure?.nonce != self.list?.disclosure?.nonce
        if !isAnswered, holdsUpdate(isSameGeneration: self.list?.generation == list.generation) {
            heldList = list
            retryHeld()
            return
        }
        heldList = nil
        guard let previous = self.list, previous.generation == list.generation else {
            open(list)
            return
        }
        change(from: previous, to: list)
    }

    private func open(_ list: List) {
        guard let dataSource else { return }
        keepPlace()
        let opening = hooks.openingPlace(list, self.list == nil)
        self.list = list
        layout.list = list
        isJumping = false
        latch.reset()
        place = nil
        if let opening, let id = opening.id, list.index[id] != nil {
            latch.disclosureSettled(isAtEnd: false)
            place = opening
        }
        var snapshot = NSDiffableDataSourceSnapshot<Int, ItemID>()
        snapshot.appendSections([0])
        snapshot.appendItems(list.ids)
        UIView.performWithoutAnimation {
            isUpdatingRows = true
            dataSource.applySnapshotUsingReloadData(snapshot)
            isUpdatingRows = false
            layout.prepare()
            position()
            settle()
        }
    }

    private func change(from previous: List, to list: List) {
        guard let dataSource else { return }
        UIView.performWithoutAnimation { layoutRows() }
        let extends = list.ids.count >= previous.ids.count && list.ids.starts(with: previous.ids)
        let changed = changedRows(from: previous, to: list, extends: extends)
        let appends = extends && list.ids.count > previous.ids.count
        let disclosure = list.disclosure?.nonce == previous.disclosure?.nonce ? nil : list.disclosure

        if let disclosure, let index = previous.index[disclosure.id], list.index[disclosure.id] != nil {
            let distance = layout.geometry.minY(at: index) - visibleTop
            isJumping = false
            latch.disclosureSettled(isAtEnd: false)
            place = Place(
                id: disclosure.id, distance: disclosure.keepsHeader ? max(0, distance) : distance, isAtEnd: false)
        } else if !latch.isFollowing {
            if appends, !latch.isUserScrolling, isAtEnd {
                latch.reset()
                place = nil
            } else if place?.id.flatMap({ list.index[$0] }) == nil {
                place = capturePlace(in: list)
            }
        }

        self.list = list
        layout.list = list
        guard !extends || appends || !changed.isEmpty else {
            collectionView.setNeedsLayout()
            return
        }
        layout.invalidateLayout()

        var snapshot: NSDiffableDataSourceSnapshot<Int, ItemID>
        if extends {
            snapshot = dataSource.snapshot()
            if appends { snapshot.appendItems(Array(list.ids[previous.ids.count...])) }
        } else {
            snapshot = NSDiffableDataSourceSnapshot<Int, ItemID>()
            snapshot.appendSections([0])
            snapshot.appendItems(list.ids)
        }
        if !changed.isEmpty { snapshot.reconfigureItems(changed) }

        let heightsBefore = rowHeights(changed, in: previous)
        let scrollsIn = appends && disclosure == nil && latch.isFollowing && scrollsWithMotion
        if scrollsIn { isJumping = true }
        UIView.performWithoutAnimation {
            if !latch.isFollowing, let place, let id = place.id {
                layout.updateAnchor = (id: id, distance: place.distance)
            }
            isUpdatingRows = true
            dataSource.apply(snapshot, animatingDifferences: false)
            isUpdatingRows = false
            layout.updateAnchor = nil
            if scrollsIn { layoutRows() } else { settle() }
        }
        if scrollsIn { animateToEnd(reachesFar: false) }
        redrawResizedRows(changed, heightsBefore: heightsBefore)
        if disclosure != nil {
            latch.disclosureSettled(isAtEnd: endOffset - collectionView.contentOffset.y <= 0.5)
            if latch.isFollowing { place = nil }
        }
        keepPlace()
    }

    private func changedRows(from previous: List, to list: List, extends: Bool) -> [ItemID] {
        if extends {
            return zip(previous.items, list.items).compactMap { old, item in
                previous.revision(of: old) == list.revision(of: item) ? nil : item.id
            }
        }
        return list.items.compactMap { item in
            guard let old = previous.item(item.id), previous.revision(of: old) != list.revision(of: item) else {
                return nil
            }
            return item.id
        }
    }

    private var startOffset: CGFloat { -style.contentInsets.top }

    private var endOffset: CGFloat {
        max(startOffset, layout.geometry.totalHeight + style.contentInsets.bottom - collectionView.bounds.height)
    }

    private var visibleTop: CGFloat { collectionView.contentOffset.y + style.contentInsets.top }

    private var isAtEnd: Bool {
        ChatFollowLatch.isAtEnd(offset: collectionView.contentOffset.y, maxOffset: endOffset)
    }

    private var scrollsWithMotion: Bool {
        collectionView.window != nil && collectionView.bounds.height > 0 && !UIAccessibility.isReduceMotionEnabled
    }

    private func setOffset(_ y: CGFloat) {
        guard abs(collectionView.contentOffset.y - y) > 0.25 else { return }
        isPositioning = true
        collectionView.contentOffset.y = y
        isPositioning = false
    }

    private func position() {
        guard let list, collectionView.bounds.height > 0, layout.geometry.count > 0 else { return }
        if latch.isFollowing {
            setOffset(endOffset)
            return
        }
        guard let place, let id = place.id, let index = list.index[id] else {
            if !latch.isUserScrolling { setOffset(min(max(collectionView.contentOffset.y, startOffset), endOffset)) }
            return
        }
        let target = layout.geometry.minY(at: index) - place.distance - style.contentInsets.top
        setOffset(min(max(target, startOffset), endOffset))
    }

    private func layoutRows() {
        isUpdatingRows = true
        collectionView.layoutIfNeeded()
        isUpdatingRows = false
    }

    private func settle() {
        layoutRows()
        position()
        layoutRows()
        position()
        layoutRows()
    }

    private func animateToEnd(reachesFar: Bool) {
        let distance = endOffset - collectionView.contentOffset.y
        let limit = reachesFar ? CGFloat.greatestFiniteMagnitude : 1.5 * collectionView.bounds.height
        guard scrollsWithMotion, distance > 0.25, distance <= limit else {
            isJumping = false
            settle()
            return
        }
        isJumping = true
        collectionView.setContentOffset(CGPoint(x: 0, y: endOffset), animated: true)
    }

    private func capturePlace(in list: List) -> Place? {
        guard let shown = self.list, collectionView.bounds.height > 0 else { return nil }
        let top = visibleTop
        let bottom = collectionView.contentOffset.y + collectionView.bounds.height
        let geometry = layout.geometry
        guard let reading = geometry.readingAnchor(visibleTop: top, visibleBottom: bottom) else { return nil }
        let first = geometry.anchor(visibleTop: top)?.index ?? reading.index
        let last = max(first + 1, geometry.indices(from: top, to: bottom).upperBound)
        let below = Array(reading.index..<max(reading.index + 1, last))
        let candidates = below + [first]
        let usable = candidates.filter { index in
            shown.ids.indices.contains(index) && list.index[shown.ids[index]] != nil
        }
        guard let index = usable.first(where: { hooks.canAnchor(shown.ids[$0]) }) ?? usable.first else { return nil }
        return Place(id: shown.ids[index], distance: geometry.minY(at: index) - top, isAtEnd: false)
    }

    private func keepPlace() {
        guard !isClosed, let list, !list.items.isEmpty, collectionView.bounds.height > 0 else { return }
        if latch.isFollowing {
            hooks.placeChanged(Place(id: nil, distance: 0, isAtEnd: true), list.generation)
        } else if let place = place ?? capturePlace(in: list) {
            hooks.placeChanged(place, list.generation)
        }
    }

    private var isHeldPastEnd: Bool {
        latch.isUserScrolling && collectionView.contentOffset.y > endOffset + 0.5
    }

    private var isHeldPastStart: Bool {
        latch.isUserScrolling && collectionView.contentOffset.y < startOffset - 0.5
    }

    private func holdsUpdate(isSameGeneration: Bool) -> Bool {
        ChatFollowLatch.shouldHoldUpdate(
            isHeldPastEnd: isHeldPastEnd,
            isHeldPastStart: isHeldPastStart,
            sameGeneration: isSameGeneration,
            isHoldingTopJump: false,
            isUserScrolling: latch.isUserScrolling,
            isTracking: collectionView.isTracking,
            isDecelerating: collectionView.isDecelerating)
    }

    private func releaseHeld() {
        guard !isHeldPastEnd, !isHeldPastStart else { return }
        layout.applyHeldHeights()
        guard let held = heldList, !holdsUpdate(isSameGeneration: self.list?.generation == held.generation) else {
            return
        }
        heldList = nil
        show(held)
    }

    private func retryHeld() {
        guard heldList != nil, !latch.isUserScrolling, !isRetrying else { return }
        isRetrying = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            guard let self else { return }
            isRetrying = false
            releaseHeld()
            retryHeld()
        }
    }

    private func rowHeights(_ ids: [ItemID], in list: List) -> [ItemID: CGFloat] {
        var heights: [ItemID: CGFloat] = [:]
        for id in ids {
            if let index = list.index[id] { heights[id] = layout.geometry.height(at: index) }
        }
        return heights
    }

    private func redrawResizedRows(_ ids: [ItemID], heightsBefore: [ItemID: CGFloat]) {
        guard let list else { return }
        let resized = ids.filter { id in
            guard let before = heightsBefore[id], let index = list.index[id] else { return false }
            return abs(layout.geometry.height(at: index) - before) >= 0.5
        }
        guard !resized.isEmpty else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            for id in resized {
                guard let index = self.list?.index[id],
                    let cell = collectionView.cellForItem(at: IndexPath(item: index, section: 0))
                else { continue }
                cell.contentView.setNeedsLayout()
                cell.contentView.layoutIfNeeded()
            }
        }
    }

    private func willResize() {
        guard list != nil, collectionView.bounds.width > 0 else { return }
        if !latch.isUserScrolling { isJumping = false }
        layout.prepare()
        if !latch.isUserScrolling { position() }
    }

    private func didLayout(resized: Bool) {
        if resized { needsPosition = true }
        let isStill = latch.isFollowing ? !isJumping : needsPosition && !latch.isUserScrolling
        if isStill { position() }
        needsPosition = false
        layoutBars()
        scheduleReport()
    }

    private func layoutBars() {
        guard let list, layout.geometry.count == list.items.count, collectionView.bounds.width > 0 else {
            headerBar.isHidden = true
            footerBar.isHidden = true
            return
        }
        let geometry = layout.geometry
        let width = collectionView.bounds.width
        let top = visibleTop
        let bottom = collectionView.contentOffset.y + collectionView.bounds.height
        var bands: [Int: ClosedRange<CGFloat>] = [:]
        var showsHeader = false
        var showsFooter = false

        if let index = geometry.index(at: top), geometry.minY(at: index) < top - 0.5,
            pins(of: list.items[index], in: list) != nil
        {
            let item = list.items[index]
            let height = headerBar.fit(width: width, stamp: stamp(item, in: list)) {
                configuration(id: item.id, hooks.pinnedHeader(item))
            }
            let y = min(top, geometry.maxY(at: index) - height)
            move(headerBar, to: CGRect(x: 0, y: y, width: width, height: height))
            let start = max(0, y + height - geometry.minY(at: index))
            bands[index] = start...max(start, geometry.height(at: index))
            showsHeader = true
        }
        if pinsFooters, let index = geometry.index(at: bottom - 1), let room = pins(of: list.items[index], in: list) {
            let item = list.items[index]
            let height = footerBar.fit(width: width, stamp: stamp(item, in: list)) {
                configuration(id: item.id, hooks.pinnedFooter(item))
            }
            let natural = geometry.maxY(at: index) - room.footerTail - height
            let y = min(natural, max(bottom - height, geometry.minY(at: index) + room.headerHeight))
            if natural + height > bottom + 0.5, y < bottom {
                move(footerBar, to: CGRect(x: 0, y: y, width: width, height: height))
                let start = bands[index]?.lowerBound ?? 0
                bands[index] = start...max(start, y - geometry.minY(at: index))
                showsFooter = true
            }
        }
        if headerBar.isHidden == showsHeader { headerBar.isHidden = !showsHeader }
        if footerBar.isHidden == showsFooter { footerBar.isHidden = !showsFooter }

        var banded: [ChatSwarmHostingCell<ItemID>] = []
        for (index, band) in bands {
            let path = IndexPath(item: index, section: 0)
            guard let cell = collectionView.cellForItem(at: path) as? ChatSwarmHostingCell<ItemID> else { continue }
            cell.band = band
            banded.append(cell)
        }
        for cell in bandedCells where !banded.contains(where: { $0 === cell }) { cell.band = nil }
        bandedCells = banded
    }

    private func pins(of item: Item, in list: List) -> ChatSwarmListPins? {
        guard collectionView.bounds.height >= ChatSwarmMetrics.pinningHeight else { return nil }
        return list.folds[item.id]?.isOpen == true ? hooks.pins(item) : nil
    }

    private func move(_ bar: ChatSwarmListBar, to frame: CGRect) {
        guard bar.frame != frame else { return }
        UIView.performWithoutAnimation { bar.frame = frame }
    }

    private func stamp(_ item: Item, in list: List) -> Int {
        var hasher = Hasher()
        hasher.combine(item.id)
        hasher.combine(list.revision(of: item))
        hasher.combine(list.generation)
        hasher.combine(styleRevision)
        return hasher.finalize()
    }

    private func scheduleReport() {
        guard !isClosed, let list, collectionView.bounds.width > 0, !list.items.isEmpty else { return }
        let distance = endOffset - collectionView.contentOffset.y
        let next = Report(
            generation: list.generation,
            version: list.version,
            height: naturalHeight,
            isAtEnd: latch.isFollowing || isAtEnd,
            isScrolled: collectionView.contentOffset.y - startOffset > 1,
            hasMoreBelow: distance > 1,
            pinsHeader: !headerBar.isHidden,
            footerHeight: footerBar.isHidden ? 0 : footerBar.fittedHeight)
        guard next != report else { return }
        report = next
        guard !isReporting else { return }
        isReporting = true
        Task { @MainActor [weak self] in self?.sendReport() }
    }

    private func sendReport() {
        isReporting = false
        guard !isClosed, let report, let list else { return }
        if sentHeight != report.height {
            sentHeight = report.height
            hooks.contentHeightChanged(report.height)
        }
        guard collectionView.bounds.height > 0 else { return }
        if chrome.isAway == report.isAtEnd { chrome.isAway = !report.isAtEnd }
        if chrome.isScrolled != report.isScrolled { chrome.isScrolled = report.isScrolled }
        if chrome.hasMoreBelow != report.hasMoreBelow { chrome.hasMoreBelow = report.hasMoreBelow }
        if chrome.pinsHeader != report.pinsHeader { chrome.pinsHeader = report.pinsHeader }
        if chrome.pinnedFooterHeight != report.footerHeight { chrome.pinnedFooterHeight = report.footerHeight }
        if report.isAtEnd { hooks.reachedEnd(list) }
    }

    private func presentText(_ text: String) {
        TerminalTextSelectionPresenter.present(
            text: text,
            font: .preferredFont(forTextStyle: .body, compatibleWith: collectionView.traitCollection),
            adjustsFontForContentSizeCategory: true,
            accessibilityIdentifier: "chat.swarm.text-selection",
            from: collectionView)
    }

    private func beginUserScroll() {
        isJumping = false
        place = nil
        latch.userScrollBegan()
    }

    private func endUserScroll(isAtEnd: Bool) {
        latch.userScrollEnded(isAtEnd: isAtEnd)
        place = latch.isFollowing ? nil : list.flatMap { capturePlace(in: $0) }
        releaseHeld()
        retryHeld()
        keepPlace()
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        beginUserScroll()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !isUpdatingRows, !isPositioning, !collectionView.isLayingOut, !collectionView.isResizing else { return }
        if latch.isUserScrolling {
            latch.scrolled(isAtEnd: isAtEnd)
            releaseHeld()
        } else if !isJumping {
            latch.disclosureSettled(isAtEnd: endOffset - collectionView.contentOffset.y <= 0.5)
            place = latch.isFollowing ? nil : list.flatMap { capturePlace(in: $0) }
        }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        guard !decelerate else { return }
        endUserScroll(isAtEnd: isAtEnd)
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        endUserScroll(isAtEnd: isAtEnd && !scrollView.isTracking)
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        if isJumping || latch.isFollowing {
            isJumping = false
            settle()
        }
        retryHeld()
        keepPlace()
    }

    func collectionView(
        _ collectionView: UICollectionView,
        didEndDisplaying cell: UICollectionViewCell,
        forItemAt indexPath: IndexPath
    ) {
        guard let hosting = cell as? ChatSwarmHostingCell<ItemID> else { return }
        hosting.band = nil
        guard let id = hosting.itemID, dataSource?.indexPath(for: id) == nil else { return }
        hosting.itemID = nil
        hosting.contentConfiguration = nil
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard indexPaths.count == 1,
            let indexPath = indexPaths.first,
            let id = dataSource?.itemIdentifier(for: indexPath),
            let text = list?.item(id)?.copyText,
            !text.isEmpty
        else { return nil }

        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            UIMenu(children: [
                UIAction(title: String(localized: "Copy"), image: UIImage(systemName: "doc.on.doc")) { _ in
                    UIPasteboard.general.string = text
                },
                UIAction(
                    title: String(localized: "Select Text"),
                    image: UIImage(systemName: "selection.pin.in.out")
                ) { [weak self] _ in
                    self?.presentText(text)
                },
            ])
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfiguration configuration: UIContextMenuConfiguration,
        highlightPreviewForItemAt indexPath: IndexPath
    ) -> UITargetedPreview? {
        preview(at: indexPath)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfiguration configuration: UIContextMenuConfiguration,
        dismissalPreviewForItemAt indexPath: IndexPath
    ) -> UITargetedPreview? {
        preview(at: indexPath)
    }

    private func preview(at indexPath: IndexPath) -> UITargetedPreview? {
        guard let cell = collectionView.cellForItem(at: indexPath), cell.window != nil else { return nil }
        let visible = cell.contentView.convert(collectionView.bounds, from: collectionView)
            .intersection(cell.contentView.bounds)
        guard !visible.isEmpty else { return nil }
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = UIColor(style.theme.background)
        parameters.visiblePath = UIBezierPath(roundedRect: visible, cornerRadius: 12)
        return UITargetedPreview(view: cell.contentView, parameters: parameters)
    }
}

final class ChatSwarmCollectionView: UICollectionView {
    var bars: [ChatSwarmListBar] = []
    var willResize: () -> Void = {}
    var didLayout: (_ resized: Bool) -> Void = { _ in }
    private(set) var isLayingOut = false
    private var laidOutSize = CGSize.zero

    var isResizing: Bool { bounds.size != laidOutSize }

    override func layoutSubviews() {
        let resized = isResizing
        let wasLayingOut = isLayingOut
        isLayingOut = true
        laidOutSize = bounds.size
        if resized { willResize() }
        super.layoutSubviews()
        didLayout(resized)
        isLayingOut = wasLayingOut
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        for bar in bars where !bar.isHidden {
            if let hit = bar.hitTest(convert(point, to: bar), with: event) { return hit }
        }
        return super.hitTest(point, with: event)
    }
}

final class ChatSwarmListBar: UIView {
    private(set) var fittedHeight: CGFloat = 0
    private var content: (any UIView & UIContentView)?
    private var stamp: Int?
    private var fittedWidth: CGFloat = 0

    override var safeAreaInsets: UIEdgeInsets {
        let insets = super.safeAreaInsets
        return UIEdgeInsets(top: 0, left: insets.left, bottom: 0, right: insets.right)
    }

    func fit(width: CGFloat, stamp: Int, make: () -> any UIContentConfiguration) -> CGFloat {
        if stamp != self.stamp {
            self.stamp = stamp
            fittedWidth = 0
            let configuration = make()
            if let content {
                content.configuration = configuration
            } else {
                let content = configuration.makeContentView()
                addSubview(content)
                self.content = content
            }
        }
        guard width != fittedWidth, let content else { return fittedHeight }
        fittedWidth = width
        content.updateTraitsIfNeeded()
        let size = content.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel)
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 2
        fittedHeight = (size.height * scale).rounded(.up) / scale
        setNeedsLayout()
        return fittedHeight
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        content?.frame = bounds
    }
}

final class ChatSwarmHostingCell<ItemID: Hashable & Sendable>: UICollectionViewCell {
    var itemID: ItemID?
    var band: ClosedRange<CGFloat>? {
        didSet {
            if band != oldValue { applyBand() }
        }
    }

    override var safeAreaInsets: UIEdgeInsets {
        let insets = super.safeAreaInsets
        return UIEdgeInsets(top: 0, left: insets.left, bottom: 0, right: insets.right)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        band = nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if band != nil { applyBand() }
    }

    override func preferredLayoutAttributesFitting(
        _ layoutAttributes: UICollectionViewLayoutAttributes
    ) -> UICollectionViewLayoutAttributes {
        guard let fitted = layoutAttributes.copy() as? UICollectionViewLayoutAttributes else {
            return layoutAttributes
        }
        let size = contentView.systemLayoutSizeFitting(
            CGSize(width: layoutAttributes.size.width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel)
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 2
        fitted.size.height = (size.height * scale).rounded(.up) / scale
        return fitted
    }

    private func applyBand() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let band {
            let mask = contentView.layer.mask ?? CALayer()
            mask.backgroundColor = UIColor.black.cgColor
            mask.frame = CGRect(
                x: 0, y: band.lowerBound, width: contentView.bounds.width, height: band.upperBound - band.lowerBound)
            if contentView.layer.mask == nil { contentView.layer.mask = mask }
        } else {
            contentView.layer.mask = nil
        }
        CATransaction.commit()
    }
}

@MainActor
final class ChatSwarmCollectionLayout<ItemID: Hashable & Sendable, Payload: Sendable>: UICollectionViewLayout {
    var list: ChatSwarmListState<ItemID, Payload>?
    var anchorID: () -> ItemID? = { nil }
    var isFollowing: () -> Bool = { true }
    var isPastEnd: () -> Bool = { false }
    var updateAnchor: (id: ItemID, distance: CGFloat)?
    var textInset: CGFloat = 0
    var maximumWidth: CGFloat = .greatestFiniteMagnitude

    private(set) var geometry = ChatTimelineGeometry()
    private let store: ChatSwarmHeightStore<ItemID>
    private var table: ChatSwarmHeights<ItemID>?
    private var ids: [ItemID] = []
    private var revisions: [Int] = []
    private var held: [ItemID: CGFloat] = [:]
    private var shown: (generation: Int, version: Int)?
    private var width: CGFloat = 0
    private var category = ""
    private var textWidth: CGFloat = 0
    private var textMetrics = ChatTextMetrics.standard

    init(heights: ChatSwarmHeightStore<ItemID>) {
        store = heights
        super.init()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    override func prepare() {
        super.prepare()
        guard let collectionView else { return }
        let width = max(0, collectionView.bounds.width)
        let traits = collectionView.traitCollection
        let category = "\(traits.preferredContentSizeCategory.rawValue)|\(traits.chatFont.rawValue)"
        let textWidth = max(0, min(width, maximumWidth) - textInset)
        if width != self.width || category != self.category || textWidth != self.textWidth {
            self.width = width
            self.category = category
            self.textWidth = textWidth
            let standard = ChatTextMetrics.standard
            textMetrics = ChatTextMetrics(
                pointSize: UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits).pointSize,
                lineHeight: UIFontMetrics(forTextStyle: .body).scaledValue(
                    for: standard.lineHeight,
                    compatibleWith: traits))
            table = width > 0 ? store.heights(width: width, category: category) : nil
            held.removeAll()
            ids = []
            revisions = []
            shown = nil
        }
        updateRows(count: collectionView.numberOfSections > 0 ? collectionView.numberOfItems(inSection: 0) : 0)
        geometry.visibleHeight = 0
    }

    private func updateRows(count: Int) {
        guard let list, width > 0 else {
            if geometry.count > 0 { geometry.setHeights([]) }
            ids = []
            revisions = []
            shown = nil
            return
        }
        guard list.items.count == count, shown?.generation != list.generation || shown?.version != list.version else {
            return
        }
        shown = (list.generation, list.version)
        let next = list.items.map { list.revision(of: $0) }
        var heights: [CGFloat] = []
        heights.reserveCapacity(list.items.count)
        for (index, item) in list.items.enumerated() {
            if ids.indices.contains(index), ids[index] == item.id, revisions[index] == next[index] {
                heights.append(geometry.height(at: index))
            } else {
                held[item.id] = nil
                heights.append(height(of: item, revision: next[index], in: list))
            }
        }
        if !held.isEmpty { held = held.filter { list.index[$0.key] != nil } }
        ids = list.ids
        revisions = next
        geometry.setHeights(heights)
    }

    override var collectionViewContentSize: CGSize {
        CGSize(width: width, height: geometry.totalHeight)
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        geometry.indices(from: rect.minY, to: rect.maxY).map(attributes(at:))
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard indexPath.section == 0, indexPath.item < geometry.count else { return nil }
        return attributes(at: indexPath.item)
    }

    override func targetContentOffset(forProposedContentOffset proposedContentOffset: CGPoint) -> CGPoint {
        guard let anchor = updateAnchor, let index = list?.index[anchor.id], let collectionView else {
            return super.targetContentOffset(forProposedContentOffset: proposedContentOffset)
        }
        let insets = collectionView.adjustedContentInset
        let start = -insets.top
        let end = max(start, geometry.totalHeight + insets.bottom - collectionView.bounds.height)
        return CGPoint(
            x: proposedContentOffset.x,
            y: min(max(geometry.minY(at: index) - anchor.distance - insets.top, start), end))
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        newBounds.size != collectionView?.bounds.size
    }

    override func shouldInvalidateLayout(
        forPreferredLayoutAttributes preferredAttributes: UICollectionViewLayoutAttributes,
        withOriginalAttributes originalAttributes: UICollectionViewLayoutAttributes
    ) -> Bool {
        let index = preferredAttributes.indexPath.item
        guard preferredAttributes.representedElementCategory == .cell, index < geometry.count,
            preferredAttributes.size.width == width
        else { return false }
        let height = preferredAttributes.size.height
        guard abs(height - geometry.height(at: index)) >= 0.5 else {
            record(height, at: index)
            return false
        }
        if isPastEnd(), !isFollowing(), let collectionView, let anchor = stableAnchor(in: collectionView),
            index < anchor.index, ids.indices.contains(index)
        {
            record(height, at: index)
            held[ids[index]] = held[ids[index]] ?? geometry.height(at: index)
            return false
        }
        return true
    }

    func applyHeldHeights() {
        guard !held.isEmpty, let list, let collectionView else { return }
        let anchor = isFollowing() ? nil : stableAnchor(in: collectionView)
        let rows = held.keys
        held = [:]
        let context = UICollectionViewLayoutInvalidationContext()
        var paths: [IndexPath] = []
        var delta: CGFloat = 0
        for id in rows {
            guard let index = list.index[id], index < geometry.count, revisions.indices.contains(index) else {
                continue
            }
            let item = list.items[index]
            delta += geometry.setHeight(height(of: item, revision: revisions[index], in: list), at: index)
            paths.append(IndexPath(item: index, section: 0))
        }
        guard !paths.isEmpty else { return }
        context.invalidateItems(at: paths + collectionView.indexPathsForVisibleItems)
        context.contentSizeAdjustment = CGSize(width: 0, height: delta)
        let adjustment = geometry.offsetAdjustment(restoring: anchor)
        if adjustment != 0 {
            context.contentOffsetAdjustment = CGPoint(x: 0, y: adjustment)
        }
        invalidateLayout(with: context)
    }

    override func invalidationContext(
        forPreferredLayoutAttributes preferredAttributes: UICollectionViewLayoutAttributes,
        withOriginalAttributes originalAttributes: UICollectionViewLayoutAttributes
    ) -> UICollectionViewLayoutInvalidationContext {
        let context = super.invalidationContext(
            forPreferredLayoutAttributes: preferredAttributes,
            withOriginalAttributes: originalAttributes)
        let index = preferredAttributes.indexPath.item
        guard let collectionView, index < geometry.count else { return context }
        let anchor = isFollowing() ? nil : stableAnchor(in: collectionView)
        record(preferredAttributes.size.height, at: index)
        let delta = geometry.setHeight(preferredAttributes.size.height, at: index)
        context.contentSizeAdjustment = CGSize(width: 0, height: delta)
        let adjustment = geometry.offsetAdjustment(restoring: anchor)
        if adjustment != 0 {
            context.contentOffsetAdjustment = CGPoint(x: 0, y: adjustment)
        }
        return context
    }

    private func stableAnchor(in collectionView: UICollectionView) -> ChatTimelineAnchor? {
        if let id = anchorID(), let index = list?.index[id], index < geometry.count {
            return ChatTimelineAnchor(index: index, minY: geometry.minY(at: index))
        }
        let insets = collectionView.adjustedContentInset
        return geometry.readingAnchor(
            visibleTop: collectionView.contentOffset.y + insets.top,
            visibleBottom: collectionView.contentOffset.y + collectionView.bounds.height - insets.bottom)
    }

    private func attributes(at index: Int) -> UICollectionViewLayoutAttributes {
        let attributes = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: index, section: 0))
        attributes.frame = CGRect(
            x: 0,
            y: geometry.minY(at: index),
            width: width,
            height: geometry.height(at: index))
        return attributes
    }

    private func record(_ height: CGFloat, at index: Int) {
        guard let list, list.items.indices.contains(index), ids.indices.contains(index),
            ids[index] == list.items[index].id
        else { return }
        table?.record(height, of: ids[index], revision: list.revision(of: list.items[index]))
    }

    private func height(
        of item: ChatSwarmListItem<ItemID, Payload>, revision: Int, in list: ChatSwarmListState<ItemID, Payload>
    ) -> CGFloat {
        table?.height(of: item.id, revision: revision)
            ?? list.extent(of: item).height(textWidth: textWidth, metrics: textMetrics)
    }
}
