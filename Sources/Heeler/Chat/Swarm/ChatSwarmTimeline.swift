import SwiftUI
import UIKit
import HeelerCore
import HeelerDomain

struct ChatSwarmListView<ItemID: Hashable & Sendable, Payload: Sendable, RowContent: View>: UIViewControllerRepresentable {
    let state: ChatSwarmListState<ItemID, Payload>
    var scrollRequest: ChatSwarmScrollRequest<ItemID>? = nil
    var disclosureAnchor: ItemID? = nil
    var initialMeasuredHeights: [ItemID: ChatMeasuredHeight] = [:]
    var onMeasure: (ItemID, ChatMeasuredHeight) -> Void = { _, _ in }
    var onForgetMeasurements: (Set<ItemID>) -> Void = { _ in }
    let accessibilityIdentifier: String
    @ViewBuilder let rowContent: @MainActor (ChatSwarmListItem<ItemID, Payload>) -> RowContent

    func makeCoordinator() -> Coordinator {
        Coordinator(lastScrollNonce: scrollRequest?.nonce)
    }

    func makeUIViewController(context: Context) -> ChatSwarmListController<ItemID, Payload, RowContent> {
        let controller = ChatSwarmListController<ItemID, Payload, RowContent>(
            accessibilityIdentifier: accessibilityIdentifier,
            rowContent: rowContent)
        controller.onMeasure = onMeasure
        controller.onForgetMeasurements = onForgetMeasurements
        controller.disclosureAnchor = disclosureAnchor
        if !initialMeasuredHeights.isEmpty {
            controller.seedMeasurements(initialMeasuredHeights)
        }
        controller.apply(state)
        if let req = scrollRequest {
            context.coordinator.lastScrollNonce = req.nonce
            controller.scrollToItem(req.target, animated: false)
        }
        return controller
    }

    func updateUIViewController(
        _ controller: ChatSwarmListController<ItemID, Payload, RowContent>,
        context: Context
    ) {
        controller.rowContent = rowContent
        controller.onMeasure = onMeasure
        controller.onForgetMeasurements = onForgetMeasurements
        controller.disclosureAnchor = disclosureAnchor
        controller.apply(state)
        if let req = scrollRequest, context.coordinator.lastScrollNonce != req.nonce {
            context.coordinator.lastScrollNonce = req.nonce
            controller.scrollToItem(req.target, animated: true)
        }
    }

    @MainActor
    final class Coordinator {
        var lastScrollNonce: Int?

        init(lastScrollNonce: Int?) {
            self.lastScrollNonce = lastScrollNonce
        }
    }
}

/// UIKit collection view controller with true cell recycling, offscreen SwiftUI
/// teardown (`didEndDisplaying`), estimated-height stability (`ChatTimelineGeometry`),
/// and bottom follow-latching (`ChatFollowLatch`).
@MainActor
final class ChatSwarmListController<ItemID: Hashable & Sendable, Payload: Sendable, RowContent: View>:
    UIViewController, UICollectionViewDelegate
{
    var rowContent: @MainActor (ChatSwarmListItem<ItemID, Payload>) -> RowContent
    var onMeasure: (ItemID, ChatMeasuredHeight) -> Void = { _, _ in }
    var onForgetMeasurements: (Set<ItemID>) -> Void = { _ in }
    var disclosureAnchor: ItemID?

    private let listAccessibilityIdentifier: String
    private let layout = ChatSwarmCollectionLayout<ItemID>()
    private lazy var collectionView = ChatSwarmCollectionView(frame: .zero, collectionViewLayout: layout)
    private var dataSource: UICollectionViewDiffableDataSource<Int, ItemID>?
    private var appliedGeneration: Int?
    private var heldState: ChatSwarmListState<ItemID, Payload>?
    private var itemsByID: [ItemID: ChatSwarmListItem<ItemID, Payload>] = [:]
    private var orderedIDs: [ItemID] = []
    private var latch = ChatFollowLatch()
    private var isUpdatingRows = false
    private var pendingScrollTarget: ItemID?

    private(set) var cellBuilds = 0
    var isFollowing: Bool { latch.isFollowing }
    var timeline: UICollectionView { collectionView }

    var visibleItemIDs: [ItemID] {
        collectionView.indexPathsForVisibleItems
            .sorted { $0.item < $1.item }
            .compactMap { layout.id(at: $0.item) }
    }

    private static var contentInsets: UIEdgeInsets {
        UIEdgeInsets(top: 12, left: 0, bottom: 22, right: 0)
    }

    init(
        accessibilityIdentifier: String,
        rowContent: @escaping @MainActor (ChatSwarmListItem<ItemID, Payload>) -> RowContent
    ) {
        self.listAccessibilityIdentifier = accessibilityIdentifier
        self.rowContent = rowContent
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    func seedMeasurements(_ saved: [ItemID: ChatMeasuredHeight]) {
        layout.seedMeasurements(saved)
    }

    override func loadView() {
        collectionView.backgroundColor = .systemGroupedBackground
        collectionView.contentInsetAdjustmentBehavior = .always
        collectionView.contentInset = Self.contentInsets
        collectionView.alwaysBounceVertical = true
        collectionView.allowsSelection = false
        collectionView.keyboardDismissMode = .interactive
        collectionView.selfSizingInvalidation = .enabledIncludingConstraints
        collectionView.accessibilityIdentifier = listAccessibilityIdentifier
        collectionView.delegate = self
        collectionView.shouldPin = { [weak self] in
            guard let self else { return false }
            return self.latch.isFollowing && self.pendingScrollTarget == nil
        }

        layout.itemIDs = { [weak self] in self?.orderedIDs ?? [] }
        layout.rowInfo = { [weak self] id in
            guard let self, let item = self.itemsByID[id] else { return nil }
            var hasher = Hasher()
            hasher.combine(item.revision)
            hasher.combine(item.topSpacing)
            return (item.seed, item.extent, hasher.finalize())
        }
        layout.isFollowing = { [weak self] in self?.latch.isFollowing ?? true }
        layout.disclosureAnchor = { [weak self] in self?.disclosureAnchor }
        layout.isPastEnd = { [weak self] in self?.isHeldPastEnd ?? false }
        layout.onMeasure = { [weak self] id, measured in
            self?.onMeasure(id, measured)
        }
        layout.onForgetMeasurements = { [weak self] kept in
            self?.onForgetMeasurements(kept)
        }

        let registration = UICollectionView.CellRegistration<ChatSwarmHostingCell<ItemID>, ItemID> {
            [weak self] cell, _, id in
            guard let self, let item = self.itemsByID[id] else { return }
            self.cellBuilds += 1
            cell.itemID = id
            let builder = self.rowContent
            cell.contentConfiguration = UIHostingConfiguration {
                builder(item)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, item.topSpacing)
                    .padding(.horizontal, 16)
                    .frame(maxWidth: ChatTimelineMetrics.maximumContentWidth)
                    .frame(maxWidth: .infinity)
            }
            .margins(.all, 0)
            .minSize(width: 0, height: 0)
            cell.backgroundConfiguration = .clear()
        }

        dataSource = UICollectionViewDiffableDataSource(collectionView: collectionView) {
            collectionView, indexPath, id in
            collectionView.dequeueConfiguredReusableCell(using: registration, for: indexPath, item: id)
        }
        view = collectionView

        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
            (self: Self, _: UITraitCollection) in
            self.layout.invalidateLayout()
        }
    }

    func apply(_ state: ChatSwarmListState<ItemID, Payload>) {
        loadViewIfNeeded()
        guard let dataSource else { return }

        if ChatFollowLatch.shouldHoldUpdate(
            isHeldPastEnd: isHeldPastEnd,
            isHeldPastStart: isHeldPastStart,
            sameGeneration: appliedGeneration == state.generation,
            isHoldingTopJump: false,
            isUserScrolling: latch.isUserScrolling,
            isTracking: collectionView.isTracking,
            isDecelerating: collectionView.isDecelerating)
        {
            heldState = state
            return
        }
        heldState = nil

        let oldItems = itemsByID
        let newOrdered = state.items.map(\.id)
        let newMap = Dictionary(state.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        if appliedGeneration == state.generation, orderedIDs == newOrdered {
            let changed = newOrdered.filter { id in
                guard let old = oldItems[id], let next = newMap[id] else { return true }
                return old.revision != next.revision || old.topSpacing != next.topSpacing
            }
            if changed.isEmpty { return }
        }

        itemsByID = newMap
        orderedIDs = newOrdered

        guard appliedGeneration == state.generation else {
            appliedGeneration = state.generation
            pendingScrollTarget = nil
            latch.reset()
            var snapshot = NSDiffableDataSourceSnapshot<Int, ItemID>()
            snapshot.appendSections([0])
            snapshot.appendItems(newOrdered)
            UIView.performWithoutAnimation {
                isUpdatingRows = true
                dataSource.applySnapshotUsingReloadData(snapshot)
                isUpdatingRows = false
                collectionView.layoutIfNeeded()
                pinToEnd()
                // Second pass ensures cells newly realized at the bottom measure
                // to their exact heights before settling at `maxOffsetY`.
                collectionView.layoutIfNeeded()
                pinToEnd()
            }
            layout.forgetMeasurements(keeping: Set(newOrdered))
            return
        }

        let anchor = captureAnchor()
        let changed = newOrdered.filter { id in
            guard let old = oldItems[id], let next = newMap[id] else { return false }
            return old.revision != next.revision || old.topSpacing != next.topSpacing
        }
        let heightsBefore = rowHeights(changed)

        var snapshot = NSDiffableDataSourceSnapshot<Int, ItemID>()
        snapshot.appendSections([0])
        snapshot.appendItems(newOrdered)
        if !changed.isEmpty {
            snapshot.reconfigureItems(changed)
        }

        UIView.performWithoutAnimation {
            layout.updateAnchor = anchor
            isUpdatingRows = true
            dataSource.apply(snapshot, animatingDifferences: false)
            isUpdatingRows = false
            layout.updateAnchor = nil
            collectionView.layoutIfNeeded()
            restore(anchor)
            collectionView.layoutIfNeeded()
            restore(anchor)
        }

        redrawResizedRows(changed, heightsBefore: heightsBefore)
        if disclosureAnchor != nil {
            latch.disclosureSettled(
                isAtEnd: ChatFollowLatch.isAtEnd(
                    offset: collectionView.contentOffset.y,
                    maxOffset: collectionView.maxOffsetY))
        }
        layout.forgetMeasurements(keeping: Set(newOrdered))
    }

    func scrollToItem(_ id: ItemID, animated: Bool) {
        loadViewIfNeeded()
        guard let index = layout.index(of: id) else { return }
        pendingScrollTarget = id
        if index < max(0, orderedIDs.count - 1) {
            if latch.isUserScrolling, !collectionView.isTracking {
                latch.userScrollEnded(isAtEnd: false)
            }
            latch.disclosureSettled(isAtEnd: false)
        } else {
            latch.reset()
        }
        releaseHoldIfBack()
        guard let targetIndex = layout.index(of: id) else {
            pendingScrollTarget = nil
            return
        }
        collectionView.layoutIfNeeded()
        let targetY = centeredOffsetY(forIndex: targetIndex)
        collectionView.setContentOffset(CGPoint(x: 0, y: targetY), animated: animated)
        if !animated {
            collectionView.layoutIfNeeded()
            let refinedY = centeredOffsetY(forIndex: targetIndex)
            if abs(collectionView.contentOffset.y - refinedY) >= 1 {
                collectionView.setContentOffset(CGPoint(x: 0, y: refinedY), animated: false)
            }
            pendingScrollTarget = nil
        }
    }

    private func centeredOffsetY(forIndex index: Int) -> CGFloat {
        let minY = layout.geometry.minY(at: index)
        let height = layout.geometry.height(at: index)
        let visibleHeight = ChatSwarmCollectionLayout<ItemID>.visibleHeight(of: collectionView)
        let rawY: CGFloat
        if height >= visibleHeight * 0.85 {
            // Long cards align near their top header rather than burying `#seq` above screen.
            rawY = minY - collectionView.adjustedContentInset.top - 12
        } else {
            rawY = minY - collectionView.adjustedContentInset.top - max(0, (visibleHeight - height) / 2)
        }
        return min(max(rawY, collectionView.minOffsetY), collectionView.maxOffsetY)
    }

    private func pinToEnd() {
        collectionView.contentOffset.y = collectionView.maxOffsetY
    }

    private func captureAnchor() -> (id: ItemID, distance: CGFloat)? {
        guard !latch.isFollowing else { return nil }
        let visibleTop = collectionView.contentOffset.y + collectionView.adjustedContentInset.top
        if let disc = disclosureAnchor, let idx = layout.index(of: disc) {
            return (disc, layout.geometry.minY(at: idx) - visibleTop)
        }
        let visibleBottom = collectionView.contentOffset.y + collectionView.bounds.height - collectionView.adjustedContentInset.bottom
        guard let anchor = layout.geometry.readingAnchor(visibleTop: visibleTop, visibleBottom: visibleBottom),
            let id = layout.id(at: anchor.index)
        else { return nil }
        return (id, anchor.minY - visibleTop)
    }

    private var isHeldPastEnd: Bool {
        latch.isUserScrolling && collectionView.contentOffset.y > collectionView.maxOffsetY + 0.5
    }

    private var isHeldPastStart: Bool {
        latch.isUserScrolling && collectionView.contentOffset.y < collectionView.minOffsetY - 0.5
    }

    private var isHoldingUpdatesForUserScroll: Bool {
        ChatFollowLatch.shouldHoldUpdate(
            isHeldPastEnd: false,
            isHeldPastStart: false,
            sameGeneration: true,
            isHoldingTopJump: false,
            isUserScrolling: latch.isUserScrolling,
            isTracking: collectionView.isTracking,
            isDecelerating: collectionView.isDecelerating)
    }

    private func releaseHoldIfBack() {
        guard !isHeldPastEnd, !isHeldPastStart else { return }
        layout.applyHeldHeights()
        guard !isHoldingUpdatesForUserScroll, let state = heldState else { return }
        heldState = nil
        apply(state)
    }

    private func restore(_ anchor: (id: ItemID, distance: CGFloat)?) {
        if latch.isFollowing, pendingScrollTarget == nil {
            pinToEnd()
            return
        }
        guard let anchor, let index = layout.index(of: anchor.id) else { return }
        let targetY = layout.geometry.minY(at: index) - anchor.distance - collectionView.adjustedContentInset.top
        collectionView.contentOffset.y = min(max(targetY, collectionView.minOffsetY), collectionView.maxOffsetY)
    }

    private func rowHeights(_ ids: [ItemID]) -> [ItemID: CGFloat] {
        var heights: [ItemID: CGFloat] = [:]
        for id in ids {
            if let index = layout.index(of: id) {
                heights[id] = layout.geometry.height(at: index)
            }
        }
        return heights
    }

    private func redrawResizedRows(_ ids: [ItemID], heightsBefore: [ItemID: CGFloat]) {
        let resized = ids.filter { id in
            guard let before = heightsBefore[id], let index = layout.index(of: id) else { return false }
            return abs(layout.geometry.height(at: index) - before) >= 0.5
        }
        guard !resized.isEmpty else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            for id in resized {
                guard let index = self.layout.index(of: id),
                    let cell = self.collectionView.cellForItem(at: IndexPath(item: index, section: 0))
                else { continue }
                cell.contentView.setNeedsLayout()
                cell.contentView.layoutIfNeeded()
            }
        }
    }

    // MARK: UIScrollViewDelegate & UICollectionViewDelegate

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        pendingScrollTarget = nil
        disclosureAnchor = nil
        latch.userScrollBegan()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !isUpdatingRows else { return }
        let atEnd = ChatFollowLatch.isAtEnd(
            offset: collectionView.contentOffset.y,
            maxOffset: collectionView.maxOffsetY)
        latch.scrolled(isAtEnd: atEnd)
        releaseHoldIfBack()
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        guard !decelerate else { return }
        latch.userScrollEnded(
            isAtEnd: ChatFollowLatch.isAtEnd(
                offset: collectionView.contentOffset.y,
                maxOffset: collectionView.maxOffsetY))
        releaseHoldIfBack()
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        latch.userScrollEnded(
            isAtEnd: ChatFollowLatch.isAtEnd(
                offset: collectionView.contentOffset.y,
                maxOffset: collectionView.maxOffsetY) && !scrollView.isTracking)
        releaseHoldIfBack()
    }

    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
        guard scrollView.contentOffset.y > collectionView.minOffsetY + 0.5 else { return false }
        pendingScrollTarget = nil
        disclosureAnchor = nil
        latch.userScrollBegan()
        return true
    }

    func scrollViewDidScrollToTop(_ scrollView: UIScrollView) {
        latch.userScrollEnded(
            isAtEnd: ChatFollowLatch.isAtEnd(
                offset: collectionView.contentOffset.y,
                maxOffset: collectionView.maxOffsetY))
        releaseHoldIfBack()
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        if let target = pendingScrollTarget, let index = layout.index(of: target) {
            pendingScrollTarget = nil
            collectionView.layoutIfNeeded()
            let refinedY = centeredOffsetY(forIndex: index)
            if abs(collectionView.contentOffset.y - refinedY) >= 2 {
                collectionView.setContentOffset(CGPoint(x: 0, y: refinedY), animated: false)
            }
        }
    }

    /// Only tear down cells for items that left the data source. A cell that
    /// merely scrolled outside the viewport stays in UIKit's prepared cache
    /// and may be brought back onscreen without calling `cellForItemAt`.
    func collectionView(
        _ collectionView: UICollectionView,
        didEndDisplaying cell: UICollectionViewCell,
        forItemAt indexPath: IndexPath
    ) {
        guard let hosting = cell as? ChatSwarmHostingCell<ItemID>,
            let id = hosting.itemID,
            dataSource?.indexPath(for: id) == nil
        else { return }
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
            let text = itemsByID[id]?.copyText,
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
                    guard let self else { return }
                    TerminalTextSelectionPresenter.present(
                        text: text,
                        font: .preferredFont(
                            forTextStyle: .body,
                            compatibleWith: self.collectionView.traitCollection),
                        adjustsFontForContentSizeCategory: true,
                        accessibilityIdentifier: "chat.swarm.text-selection",
                        from: self.collectionView)
                },
            ])
        }
    }
}

final class ChatSwarmCollectionView: UICollectionView {
    var shouldPin: () -> Bool = { false }

    var minOffsetY: CGFloat { -adjustedContentInset.top }

    var maxOffsetY: CGFloat {
        max(minOffsetY, contentSize.height + adjustedContentInset.bottom - bounds.height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard shouldPin() else { return }
        let end = maxOffsetY
        if abs(contentOffset.y - end) > 0.25 {
            contentOffset.y = end
        }
    }
}

final class ChatSwarmHostingCell<ItemID: Hashable & Sendable>: UICollectionViewCell {
    var itemID: ItemID?

    override var safeAreaInsets: UIEdgeInsets {
        let insets = super.safeAreaInsets
        return UIEdgeInsets(top: 0, left: insets.left, bottom: 0, right: insets.right)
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
}

/// Vertical self-sizing collection view layout backed by `ChatTimelineGeometry`,
/// keeping content top-aligned when short (`visibleHeight = 0`) and anchoring
/// visible content cleanly when offscreen/above-viewport items self-size.
@MainActor
final class ChatSwarmCollectionLayout<ItemID: Hashable & Sendable>: UICollectionViewLayout {
    var itemIDs: () -> [ItemID] = { [] }
    var rowInfo: (ItemID) -> (seed: ChatRowSeed, extent: ChatRowExtent?, revision: Int)? = { _ in nil }
    var isFollowing: () -> Bool = { true }
    var disclosureAnchor: () -> ItemID? = { nil }
    var isPastEnd: () -> Bool = { false }
    var onMeasure: ((ItemID, ChatMeasuredHeight) -> Void)?
    var onForgetMeasurements: ((Set<ItemID>) -> Void)?
    var updateAnchor: (id: ItemID, distance: CGFloat)?

    private(set) var geometry = ChatTimelineGeometry()
    private var ids: [ItemID] = []
    private var indexByID: [ItemID: Int] = [:]
    private var measured: [ItemID: ChatMeasuredHeight] = [:]
    private var held: [ItemID: CGFloat] = [:]
    private var width: CGFloat = 0
    private var contentSizeCategory = ""
    private var textWidth: CGFloat = 0
    private var textMetrics = ChatTextMetrics.standard

    func index(of id: ItemID) -> Int? {
        indexByID[id]
    }

    func id(at index: Int) -> ItemID? {
        ids.indices.contains(index) ? ids[index] : nil
    }

    func seedMeasurements(_ saved: [ItemID: ChatMeasuredHeight]) {
        for (id, entry) in saved where measured[id] == nil {
            measured[id] = entry
        }
    }

    func forgetMeasurements(keeping kept: Set<ItemID>) {
        measured = measured.filter { kept.contains($0.key) }
        held = held.filter { kept.contains($0.key) }
        onForgetMeasurements?(kept)
    }

    override func prepare() {
        super.prepare()
        guard let collectionView else { return }
        let ids = itemIDs()
        let width = max(0, collectionView.bounds.width)
        let traits = collectionView.traitCollection
        let category = traits.preferredContentSizeCategory.rawValue
        if ids != self.ids || width != self.width || category != contentSizeCategory {
            let metricsChanged = width != self.width || category != contentSizeCategory
            self.ids = ids
            self.width = width
            contentSizeCategory = category
            textWidth = max(
                0,
                min(width, ChatTimelineMetrics.maximumContentWidth) - 2 * ChatTimelineMetrics.horizontalPadding)
            let standard = ChatTextMetrics.standard
            textMetrics = ChatTextMetrics(
                pointSize: UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits).pointSize,
                lineHeight: UIFontMetrics(forTextStyle: .body).scaledValue(
                    for: standard.lineHeight,
                    compatibleWith: traits))
            indexByID = Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
            if metricsChanged {
                held.removeAll()
            } else {
                held = held.filter { indexByID[$0.key] != nil }
            }
            geometry.setHeights(ids.map(estimatedHeight))
        }
        geometry.visibleHeight = 0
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
        guard let anchor = updateAnchor, let index = indexByID[anchor.id], let collectionView else {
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
        guard preferredAttributes.representedElementCategory == .cell, index < geometry.count else {
            return false
        }
        guard abs(preferredAttributes.size.height - geometry.height(at: index)) >= 0.5 else {
            record(preferredAttributes.size.height, at: index)
            return false
        }
        if isPastEnd(), !isFollowing(), let collectionView, let id = id(at: index),
            let anchor = stableAnchor(in: collectionView), index < anchor.index
        {
            record(preferredAttributes.size.height, at: index)
            held[id] = held[id] ?? geometry.height(at: index)
            return false
        }
        return true
    }

    func applyHeldHeights() {
        guard !held.isEmpty, let collectionView else { return }
        let anchor = isFollowing() ? nil : stableAnchor(in: collectionView)
        let rows = held.keys
        held = [:]
        let context = UICollectionViewLayoutInvalidationContext()
        var paths: [IndexPath] = []
        var delta: CGFloat = 0
        for id in rows {
            guard let index = indexByID[id] else { continue }
            delta += geometry.setHeight(estimatedHeight(for: id), at: index)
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
        if let id = disclosureAnchor(), let index = indexByID[id] {
            return ChatTimelineAnchor(index: index, minY: geometry.minY(at: index))
        }
        let visibleTop = collectionView.contentOffset.y + collectionView.adjustedContentInset.top
        let visibleBottom = collectionView.contentOffset.y + collectionView.bounds.height - collectionView.adjustedContentInset.bottom
        return geometry.readingAnchor(visibleTop: visibleTop, visibleBottom: visibleBottom)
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
        guard let id = id(at: index), let info = rowInfo(id) else { return }
        let entry = ChatMeasuredHeight(
            height: height,
            width: width,
            contentSizeCategory: contentSizeCategory,
            revision: info.revision)
        measured[id] = entry
        onMeasure?(id, entry)
    }

    private func estimatedHeight(for id: ItemID) -> CGFloat {
        if let height = held[id] { return height }
        guard let info = rowInfo(id) else { return ChatRowSeed.system.height }
        return ChatHeightEstimate(
            cached: measured[id],
            seed: info.seed,
            extent: info.extent,
            textWidth: textWidth,
            metrics: textMetrics,
            width: width,
            contentSizeCategory: contentSizeCategory,
            revision: info.revision
        ).height
    }

    static func visibleHeight(of collectionView: UICollectionView) -> CGFloat {
        let insets = collectionView.adjustedContentInset
        return max(0, collectionView.bounds.height - insets.top - insets.bottom)
    }
}
