import UIKit
import HeelerCore
import HeelerChatCore

/// The Chat timeline's single column of rows, full width but for
/// `trailingReserve`.
///
/// Heights come from the cells themselves (self-sizing); until a row is
/// measured it gets its last measurement, even one taken at another width or
/// text size, or else its family's seed. The arithmetic lives in
/// `ChatTimelineGeometry`; this class only feeds it and answers UIKit.
///
/// A row that measures differently moves everything below it. While the
/// reader is scrolled up, the content offset moves by the same amount for
/// rows above the first fully visible one, so what they are reading stays
/// put. A following list needs nothing: the collection view pins its end.
@MainActor
final class ChatTimelineLayout: UICollectionViewLayout {
    /// Identity and revision of the rows the collection view holds now,
    /// in order; read from the data source so the two can never disagree.
    var itemIDs: () -> [ChatRowID] = { [] }
    var rowInfo: (ChatRowID) -> (seed: ChatRowSeed, extent: ChatRowExtent?, revision: Int)? = { _ in nil }
    var isFollowing: () -> Bool = { true }
    /// The row the reader explicitly opened, including when its top is
    /// partially clipped. Its own growth must extend downward.
    var disclosureAnchor: () -> ChatRowID? = { nil }
    /// Whether a drag or its bounce holds the list past its end. UIKit
    /// moves the offset itself then and clamps an adjustment to the new
    /// end, which throws the rows out by far more than the row changed, so
    /// rows above the reader's keep their heights until the list is back.
    var isPastEnd: () -> Bool = { false }
    var visibleBottomOverride: ((UICollectionView) -> CGFloat)?
    var onMeasure: ((ChatRowID, ChatMeasuredHeight) -> Void)?
    var onForgetMeasurements: ((Set<ChatRowID>) -> Void)?
    /// Room at the trailing edge that rows end short of, for chrome that
    /// floats over it. The list itself still runs to the edge, so a drag
    /// that starts there scrolls it and its scroll bar stays at the edge.
    var trailingReserve: CGFloat = 0 {
        didSet {
            // Rows re-measure at the new width, as on a resize.
            if trailingReserve != oldValue { invalidateLayout() }
        }
    }

    var restsAtTop: Bool {
        get { geometry.restsAtTop }
        set {
            guard geometry.restsAtTop != newValue else { return }
            geometry.restsAtTop = newValue
            invalidateLayout()
        }
    }

    /// The row an update keeps where it shows, and how far under the content
    /// offset its top edge is. Rows arriving above the reader move
    /// everything under them. The collection view asks where its offset goes
    /// with them and builds the rows that show there; left at the old
    /// offset it built the rows there first and then, once the controller
    /// had put the reader's row back, the reader's rows again.
    var updateAnchor: (id: ChatRowID, distance: CGFloat)?

    private(set) var geometry = ChatTimelineGeometry()
    private var ids: [ChatRowID] = []
    private(set) var itemsRevision = 0
    private var indexByID: [ChatRowID: Int] = [:]
    private var measured: [ChatRowID: ChatMeasuredHeight] = [:]
    /// Rows above the reader's measured while the list was past its end,
    /// with the heights they keep until `applyHeldHeights()`.
    private var held: [ChatRowID: CGFloat] = [:]
    private var width: CGFloat = 0
    private var contentSizeCategory = ""
    private var needsHeightEstimates = false
    /// What an unmeasured row's text is counted in: the reading column's
    /// width and the body text's size.
    private var textWidth: CGFloat = 0
    private var textMetrics = ChatTextMetrics.standard

    func index(of id: ChatRowID) -> Int? {
        indexByID[id]
    }

    func id(at index: Int) -> ChatRowID? {
        ids.indices.contains(index) ? ids[index] : nil
    }

    /// A short conversation normally rests at the bottom. Once the reader
    /// opens a row, its existing blank space belongs above that row until
    /// following resumes, just like already-scrolled content would.
    func holdTopPadding() {
        geometry.minimumTopPadding = geometry.topPadding
    }

    func releaseTopPadding() {
        guard geometry.minimumTopPadding != 0 else { return }
        geometry.minimumTopPadding = 0
        invalidateLayout()
    }

    /// Seeds row measurements remembered from an earlier mount of the same
    /// conversation so the initial layout pass uses measured heights.
    func seedMeasurements(_ saved: [ChatRowID: ChatMeasuredHeight]) {
        for (id, entry) in saved where measured[id] == nil {
            measured[id] = entry
        }
    }

    /// Drops measurements for rows no longer shown, so the cache follows the
    /// conversation instead of growing with it.
    func forgetMeasurements(keeping kept: Set<ChatRowID>) {
        measured = measured.filter { kept.contains($0.key) }
        onForgetMeasurements?(kept)
    }

    func resetMeasurements() {
        measured.removeAll()
        held.removeAll()
        needsHeightEstimates = true
        invalidateLayout()
    }

    override func prepare() {
        super.prepare()
        guard let collectionView else { return }
        let span = PerfTrace.begin("chat.layout.prepare")
        defer { PerfTrace.end(span) }
        let ids = itemIDs()
        let width = max(0, collectionView.bounds.width - trailingReserve)
        // A row measured in another font is as stale as one in another size.
        let traits = collectionView.traitCollection
        let category = "\(traits.preferredContentSizeCategory.rawValue)|\(traits.chatFont.rawValue)"
        let idsChanged = ids != self.ids
        if idsChanged || width != self.width || category != contentSizeCategory || needsHeightEstimates {
            needsHeightEstimates = false
            if idsChanged { itemsRevision &+= 1 }
            self.ids = ids
            self.width = width
            contentSizeCategory = category
            textWidth = max(
                0, min(width, ChatTimelineMetrics.maximumContentWidth) - 2 * ChatTimelineMetrics.horizontalPadding)
            let standard = ChatTextMetrics.standard
            textMetrics = ChatTextMetrics(
                pointSize: UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits).pointSize,
                lineHeight: UIFontMetrics(forTextStyle: .body).scaledValue(
                    for: standard.lineHeight, compatibleWith: traits))
            indexByID = Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
            held = held.filter { indexByID[$0.key] != nil }
            geometry.setHeights(ids.map(estimatedHeight))
        }
        geometry.visibleHeight = Self.visibleHeight(of: collectionView)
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
        // The collection view's own content size is still the old one.
        let insets = collectionView.adjustedContentInset
        let start = -insets.top
        let end = max(start, geometry.totalHeight + insets.bottom - collectionView.bounds.height)
        return CGPoint(
            x: proposedContentOffset.x, y: min(max(geometry.minY(at: index) - anchor.distance, start), end))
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

    /// Gives the rows measured while the list was past its end their
    /// heights, keeping the reader's row where it is.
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
        // Every row below them moves, the shown ones included.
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
            forPreferredLayoutAttributes: preferredAttributes, withOriginalAttributes: originalAttributes)
        let index = preferredAttributes.indexPath.item
        guard let collectionView, index < geometry.count else { return context }
        PerfTrace.count("chat.layout.resized-row")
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

    /// The first row whose top edge shows, or the first row showing when
    /// none does. A row cut off at the top grows upward, off screen, rather
    /// than pushing what is below it; a row whose top is in view keeps its
    /// top in place when its own content grows.
    private func stableAnchor(in collectionView: UICollectionView) -> ChatTimelineAnchor? {
        if let id = disclosureAnchor(), let index = indexByID[id] {
            return ChatTimelineAnchor(index: index, minY: geometry.minY(at: index))
        }
        let visibleTop = collectionView.contentOffset.y + collectionView.adjustedContentInset.top
        let bottom = visibleBottomOverride?(collectionView)
            ?? (collectionView.contentOffset.y + collectionView.bounds.height - collectionView.adjustedContentInset.bottom)
        return geometry.readingAnchor(visibleTop: visibleTop, visibleBottom: bottom)
    }

    private func attributes(at index: Int) -> UICollectionViewLayoutAttributes {
        let attributes = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: index, section: 0))
        attributes.frame = CGRect(x: 0, y: geometry.minY(at: index), width: width, height: geometry.height(at: index))
        return attributes
    }

    private func record(_ height: CGFloat, at index: Int) {
        guard let id = id(at: index), let info = rowInfo(id) else { return }
        let entry = ChatMeasuredHeight(
            height: height, width: width, contentSizeCategory: contentSizeCategory, revision: info.revision)
        measured[id] = entry
        onMeasure?(id, entry)
    }

    private func estimatedHeight(for id: ChatRowID) -> CGFloat {
        if let height = held[id] { return height }
        guard let info = rowInfo(id) else { return ChatRowSeed.system.height }
        return ChatHeightEstimate(
            cached: measured[id], seed: info.seed, extent: info.extent,
            textWidth: textWidth, metrics: textMetrics, width: width,
            contentSizeCategory: contentSizeCategory, revision: info.revision
        ).height
    }

    static func visibleHeight(of collectionView: UICollectionView) -> CGFloat {
        let insets = collectionView.adjustedContentInset
        return max(0, collectionView.bounds.height - insets.top - insets.bottom)
    }
}
