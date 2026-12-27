import CoreGraphics

/// The Chat timeline's vertical layout as plain numbers: one height per row,
/// in display order.
///
/// The collection view layout keeps one of these and asks it everything that
/// depends on row heights, so the arithmetic is testable without UIKit. Rows
/// stack with no gaps between them; spacing belongs to the rows. When the
/// rows are shorter than the visible area, `topPadding` pushes them down so a
/// short conversation rests on the composer instead of hanging under the
/// navigation bar.
///
/// Positions are content coordinates and include `topPadding`. Prefix sums
/// answer every position in constant time and every search in logarithmic
/// time; a new height rebuilds only the sums below its row.
package struct ChatTimelineGeometry: Sendable, Equatable {
    /// Row heights in display order. Never negative.
    package private(set) var heights: [CGFloat]
    /// `offsets[i]` is the combined height of the rows above row `i`. It has
    /// one more entry than `heights`, so its last entry is the rows' total.
    private var offsets: [CGFloat]
    /// The height rows can show in: the viewport less its top and bottom
    /// insets. It decides `topPadding` and nothing else.
    package var visibleHeight: CGFloat
    /// A reader-opened row can retain the blank space above a short
    /// conversation, so expanding it adds content below instead of lifting it.
    package var minimumTopPadding: CGFloat = 0
    package var restsAtTop = false

    package init(heights: [CGFloat] = [], visibleHeight: CGFloat = 0) {
        self.heights = heights.map(Self.sanitized)
        offsets = []
        self.visibleHeight = visibleHeight
        rebuildOffsets(from: 0)
    }

    package var count: Int { heights.count }

    /// The rows' combined height, without `topPadding`.
    package var contentHeight: CGFloat { offsets.last ?? 0 }

    /// Space above the first row that rests short content at the bottom of
    /// the visible area. Zero once the rows fill it.
    package var topPadding: CGFloat {
        restsAtTop ? 0 : max(minimumTopPadding, visibleHeight - contentHeight, 0)
    }

    /// The layout's content height: the rows plus `topPadding`, so never
    /// shorter than the visible area.
    package var totalHeight: CGFloat { topPadding + contentHeight }

    /// Row `index`'s height, or zero outside the rows.
    package func height(at index: Int) -> CGFloat {
        heights.indices.contains(index) ? heights[index] : 0
    }

    /// The top edge of row `index`. `count` is valid and gives the bottom of
    /// the last row, where an appended row would start; indices outside
    /// `0...count` are clamped to it.
    package func minY(at index: Int) -> CGFloat {
        topPadding + offsets[min(max(index, 0), count)]
    }

    /// The bottom edge of row `index`, clamped like `minY(at:)`. It reads the
    /// same sums the searches compare, so a row found below a y always has a
    /// `maxY` past it, even for heights like 1/3 pt that do not add exactly.
    package func maxY(at index: Int) -> CGFloat {
        guard heights.indices.contains(index) else { return minY(at: index) }
        return topPadding + offsets[index + 1]
    }

    /// The row whose span `minY ..< maxY` contains `y`, or nil when `y` lies
    /// in the top padding, past the last row, or on an empty row's edge.
    package func index(at y: CGFloat) -> Int? {
        let index = firstRow(endingBelow: y)
        guard index < count, minY(at: index) <= y else { return nil }
        return index
    }

    /// The rows that overlap the band from `minY` to `maxY`, for the layout's
    /// rect queries. A row that only touches the band's edge is not in it.
    package func indices(from minY: CGFloat, to maxY: CGFloat) -> Range<Int> {
        let lower = firstRow(endingBelow: minY)
        let upper = firstRow(startingAtOrBelow: maxY)
        return lower..<max(lower, upper)
    }

    /// What the reader is looking at when the visible area starts at
    /// `visibleTop`: the first row whose bottom edge lies below it, so a row
    /// the viewport has scrolled fully past never anchors. Nil when no row
    /// reaches that far down.
    package func anchor(visibleTop: CGFloat) -> ChatTimelineAnchor? {
        let index = firstRow(endingBelow: visibleTop)
        guard index < count else { return nil }
        return ChatTimelineAnchor(index: index, minY: minY(at: index))
    }

    /// The row whose top edge `ChatTimelineLayout` holds steady while the
    /// reader is scrolled up (`!isFollowing`). When the topmost visible row is
    /// cut off at `visibleTop` (`minY < visibleTop - 0.5`) and the next row's
    /// top edge lies inside `visibleTop..<visibleBottom`, the unclipped row
    /// anchors unconditionally so growth above `visibleTop` extends upward
    /// off-screen without flipping anchors between layout passes.
    package func readingAnchor(visibleTop: CGFloat, visibleBottom: CGFloat) -> ChatTimelineAnchor? {
        guard let first = anchor(visibleTop: visibleTop) else { return nil }
        let next = first.index + 1
        if first.minY < visibleTop - 0.5, next < count, minY(at: next) < visibleBottom {
            return ChatTimelineAnchor(index: next, minY: minY(at: next))
        }
        return first
    }

    /// Visible row candidates for controller-level snapshot updates, ordered so
    /// the same unclipped row chosen by `readingAnchor(visibleTop:visibleBottom:)`
    /// leads `ScrollAnchor.rows`, with the clipped top row kept at the end as
    /// fallback if every unclipped row below it disappears.
    package func orderedAnchorCandidates<ID: Equatable>(
        visibleTop: CGFloat,
        visibleBottom: CGFloat,
        skipping skippedID: ID? = nil,
        idAt: (Int) -> ID?
    ) -> [(ID, CGFloat)] {
        let range = indices(from: visibleTop, to: visibleBottom)
        var rows = range.compactMap { index -> (ID, CGFloat)? in
            guard let id = idAt(index) else { return nil }
            return (id, minY(at: index) - visibleTop)
        }
        if let first = rows.first,
            first.0 != skippedID,
            first.1 < -0.5,
            rows.dropFirst().contains(where: { $0.0 != skippedID })
        {
            rows.removeFirst()
            rows.append(first)
        }
        return rows
    }

    /// How far the content offset must move for `anchor` to stay where it
    /// was on screen, after any height or `visibleHeight` changes made since
    /// it was captured.
    ///
    /// Changes above the anchor row, and changes to `topPadding`, move the
    /// row and are matched exactly; changes to the anchor row itself or below
    /// it leave its top edge in place and need nothing. A following timeline
    /// does not use this: it pins to the end instead.
    package func offsetAdjustment(restoring anchor: ChatTimelineAnchor?) -> CGFloat {
        guard let anchor, anchor.index < count else { return 0 }
        return minY(at: anchor.index) - anchor.minY
    }

    /// Replaces every row height, as when the rows themselves change.
    package mutating func setHeights(_ heights: [CGFloat]) {
        self.heights = heights.map(Self.sanitized)
        rebuildOffsets(from: 0)
    }

    /// Records row `index`'s new height and returns how much `totalHeight`
    /// changed, which is the layout's content size adjustment. While
    /// `topPadding` absorbs the change, that is less than the row's own
    /// change, or nothing. An index outside the rows changes nothing.
    @discardableResult
    package mutating func setHeight(_ height: CGFloat, at index: Int) -> CGFloat {
        guard heights.indices.contains(index) else { return 0 }
        let height = Self.sanitized(height)
        guard height != heights[index] else { return 0 }
        let previousTotal = totalHeight
        heights[index] = height
        rebuildOffsets(from: index)
        return totalHeight - previousTotal
    }

    /// Rebuilds the sums below row `index` from the heights rather than
    /// shifting them by the difference, so repeated changes never accumulate
    /// rounding error.
    private mutating func rebuildOffsets(from index: Int) {
        var start = index
        if offsets.count != heights.count + 1 {
            offsets = Array(repeating: 0, count: heights.count + 1)
            start = 0
        }
        var running = offsets[start]
        for row in start..<heights.count {
            running += heights[row]
            offsets[row + 1] = running
        }
    }

    /// The first row whose bottom edge lies below `y`, or `count`.
    private func firstRow(endingBelow y: CGFloat) -> Int {
        let padding = topPadding
        var low = 0
        var high = count
        while low < high {
            let middle = (low + high) / 2
            if padding + offsets[middle + 1] > y {
                high = middle
            } else {
                low = middle + 1
            }
        }
        return low
    }

    /// The first row whose top edge lies at or below `y`, or `count`.
    private func firstRow(startingAtOrBelow y: CGFloat) -> Int {
        let padding = topPadding
        var low = 0
        var high = count
        while low < high {
            let middle = (low + high) / 2
            if padding + offsets[middle] >= y {
                high = middle
            } else {
                low = middle + 1
            }
        }
        return low
    }

    /// Heights come from Auto Layout; anything negative or not finite would
    /// corrupt every position below it, so it counts as an empty row.
    private static func sanitized(_ height: CGFloat) -> CGFloat {
        height.isFinite ? max(0, height) : 0
    }
}

/// The row a reader is looking at and where its top edge was, captured
/// before a change so `ChatTimelineGeometry.offsetAdjustment(restoring:)`
/// can hold it still.
package struct ChatTimelineAnchor: Sendable, Equatable {
    package let index: Int
    package let minY: CGFloat

    package init(index: Int, minY: CGFloat) {
        self.index = index
        self.minY = minY
    }
}

/// One entry of the timeline's height cache: a row's height as measured at
/// one width, text size and content revision.
package struct ChatMeasuredHeight: Sendable, Equatable {
    package var height: CGFloat
    package var width: CGFloat
    /// `UIContentSizeCategory.rawValue` at measurement time.
    package var contentSizeCategory: String
    package var revision: Int

    package init(height: CGFloat, width: CGFloat, contentSizeCategory: String, revision: Int) {
        self.height = height
        self.width = width
        self.contentSizeCategory = contentSizeCategory
        self.revision = revision
    }

    /// Whether the measurement still describes the row: the same width, text
    /// size and content. Anything else can wrap differently.
    package func isExact(width: CGFloat, contentSizeCategory: String, revision: Int) -> Bool {
        self.width == width && self.contentSizeCategory == contentSizeCategory
            && self.revision == revision
    }
}

/// The height the layout gives a row until its cell measures it.
package enum ChatHeightEstimate: Sendable, Equatable {
    /// Measured under the current conditions: this is the row's height.
    case exact(CGFloat)
    /// Measured at another width, text size or revision. Most rows change
    /// little between those, so a stale height still lands far closer than
    /// a seed and keeps scroll positions steadier until the cell re-measures.
    case stale(CGFloat)
    /// Never measured: the lines the row's text comes to, or for a row
    /// that does not follow its text, the family's first guess.
    case seed(CGFloat)

    /// `textWidth` is the reading column's, which `extent` wraps in.
    package init(
        cached: ChatMeasuredHeight?, seed: ChatRowSeed, extent: ChatRowExtent?,
        textWidth: CGFloat, metrics: ChatTextMetrics,
        width: CGFloat, contentSizeCategory: String, revision: Int
    ) {
        guard let cached else {
            self = .seed(extent?.height(textWidth: textWidth, metrics: metrics) ?? seed.height)
            return
        }
        self = cached.isExact(width: width, contentSizeCategory: contentSizeCategory, revision: revision)
            ? .exact(cached.height) : .stale(cached.height)
    }

    package var height: CGFloat {
        switch self {
        case .exact(let height), .stale(let height), .seed(let height): height
        }
    }

    package var isExact: Bool {
        if case .exact = self { return true }
        return false
    }
}

/// How much text a row wraps: what tells a one-line answer from one
/// several screens long before either is measured.
///
/// A family's seed put both at the same height. A list opened at its end
/// then took a dozen long answers to fill the screen that the last one
/// fills, and built and measured them all.
package struct ChatRowExtent: Sendable, Equatable {
    /// The text's UTF-8 length, which a string knows without reading
    /// itself.
    package var textBytes: Int
    /// Blocks the text comes in. Each ends its last line short and stands
    /// apart from the next.
    package var blocks: Int
    /// Height around the text: the space above the row, a bubble's or a
    /// card's padding.
    package var chrome: CGFloat = 0
    /// Width the row keeps from its text, within the reading column.
    package var inset: CGFloat = 0
    /// Hard line breaks in code blocks, tables or multi-line blocks that
    /// stand on their own lines even when each line is short in UTF-8 bytes.
    package var minimumLines: Int = 0
    /// The maximum number of visible lines, when the view caps its text.
    package var lineLimit: Int? = nil

    /// The height the text comes to in a column `textWidth` wide.
    ///
    /// Latin text averages half an em a letter. A CJK character is a whole
    /// em and three bytes, so its text comes out half again too tall. That
    /// way round costs a correction when the row measures; too short costs
    /// rows built for nothing.
    ///
    /// Whole points, as measured heights are whole pixels: a fraction here
    /// would put every row below off the pixel grid.
    package func height(textWidth: CGFloat, metrics: ChatTextMetrics) -> CGFloat {
        let bytesPerLine = max(1, ((textWidth - inset) / (metrics.pointSize / 2)).rounded(.down))
        let breaks = CGFloat(max(0, blocks - 1))
        let wrappedLines = (CGFloat(textBytes) / bytesPerLine).rounded(.up)
        let contentLines = max(wrappedLines, CGFloat(minimumLines))
        let lines = max(1, contentLines + breaks / 2)
        if let lineLimit {
            return (chrome + min(CGFloat(max(1, lineLimit)), lines) * metrics.lineHeight).rounded(.up)
        }
        return (chrome + lines * metrics.lineHeight + breaks * metrics.lineHeight / 2).rounded(.up)
    }

    package init(textBytes: Int, blocks: Int, chrome: CGFloat = 0, inset: CGFloat = 0, minimumLines: Int = 0, lineLimit: Int? = nil) {
        self.textBytes = textBytes
        self.blocks = blocks
        self.chrome = chrome
        self.inset = inset
        self.minimumLines = minimumLines
        self.lineLimit = lineLimit
    }
}

/// The body text's size, which an unmeasured row's lines are counted in.
package struct ChatTextMetrics: Sendable, Equatable {
    package var pointSize: CGFloat
    /// From one line of a paragraph to the next, which is more than the
    /// font's own line height.
    package var lineHeight: CGFloat

    /// The default text size.
    package static let standard = ChatTextMetrics(pointSize: 17, lineHeight: 22)

    package init(pointSize: CGFloat, lineHeight: CGFloat) {
        self.pointSize = pointSize
        self.lineHeight = lineHeight
    }
}

/// Row families with their own first guess at a height, for rows whose
/// height does not follow their text (`ChatRowExtent`). A seed only places
/// a row until it is measured once; afterwards even a stale measurement
/// wins. The values are rough guesses at the default text size: a better
/// guess only means a smaller correction when the row first measures.
package enum ChatRowSeed: Sendable, CaseIterable {
    case user
    case assistant
    case tool
    case reasoning
    case system
    case pending
    case olderStatus

    package var height: CGFloat {
        switch self {
        case .user: 72
        case .assistant: 120
        case .tool: 28
        case .reasoning: 28
        case .system: 36
        case .pending: 72
        case .olderStatus: 44
        }
    }
}
