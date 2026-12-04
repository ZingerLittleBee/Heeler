import SwiftUI

/// One file's lazy read. Pulling and retrying belong to this file, not the
/// Checkout's list, and leaving cancels every read owned by the presentation.
struct FileDiffView: View {
    let store: FileDiffStore
    @State private var action: Task<Void, Never>?
    @Environment(\.diffSurface) private var surface
    @Environment(\.diffLayoutSettings) private var injectedSettings

    private var offersSideBySide: Bool {
        (injectedSettings ?? .shared).offersSideBySide
    }

    var body: some View {
        ZStack {
            switch store.phase {
            case .loading:
                ProgressView("Reading Diff…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .loaded(let patch):
                let prepared =
                    if let existing = store.preparedDocument, !offersSideBySide || existing.includesSideBySide {
                        existing
                    } else {
                        FileDiffPreparedDocument(patch: patch, includesSideBySide: offersSideBySide)
                    }
                FileDiffDocumentView(
                    patch: patch,
                    prepared: prepared,
                    file: store.file,
                    refreshError: store.refreshError
                ) {
                    FileDiffFooter(store: store) {
                        action = Task { await store.loadMore() }
                    }
                }
                .refreshable { await store.refresh() }
            case .failed(let message):
                ContentUnavailableView {
                    Label("Couldn't Read Diff", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try Again") {
                        action = Task { await store.refresh() }
                    }
                    .disabled(store.isRefreshing)
                }
            }
        }
        .background(Color(uiColor: surface.background))
        .safeAreaInset(edge: .bottom) {
            if case .loaded = store.phase, store.revisions == nil, let readAt = store.readAt {
                FileDiffListChangeNotice(
                    change: store.listChange, readAt: readAt, isRefreshing: store.isRefreshing
                ) {
                    action = Task { await store.reload() }
                }
            }
        }
        .task { await store.appear(offersSideBySide: offersSideBySide) }
        .onDisappear {
            action?.cancel()
            store.cancel()
        }
    }
}

/// Precomputed rows, side-by-side pairings, and intraline word ranges for a
/// loaded `FilePatch`, built once off the main actor when the patch arrives so
/// SwiftUI body re-evaluations stay O(1).
struct FileDiffPreparedDocument: Sendable {
    enum Row: Identifiable, Sendable {
        enum ID: Hashable, Sendable {
            case file(Int)
            case hunk(Int)
            case line(Int)
        }

        case file(DiffFile)
        case hunk(DiffHunk, unchangedBefore: Int?)
        case line(DiffLine)
        case pair(SideBySideRow)

        var id: ID {
            switch self {
            case .file(let file): .file(file.id)
            case .hunk(let hunk, _): .hunk(hunk.id)
            case .line(let line): .line(line.id)
            case .pair(let pair): .line(pair.id)
            }
        }
        var lineID: Int? {
            switch self {
            case .line(let line): line.id
            case .pair(let pair): pair.id
            case .file, .hunk: nil
            }
        }
    }

    let rows: [Row]
    let pairedRows: [Row]
    let pairRowIDByLineID: [Int: Int]
    let unifiedOrderByID: [Row.ID: Int]
    let pairedOrderByID: [Row.ID: Int]
    let unifiedLastLineID: Row.ID?
    let pairedLastLineID: Row.ID?
    let wordChanges: [Int: [Range<Int>]]
    let numberDigits: Int
    let includesSideBySide: Bool

    nonisolated init(patch: FilePatch, includesSideBySide: Bool = true) {
        var rows: [Row] = []
        var maximumNumber = 1
        var wordChanges: [Int: [Range<Int>]] = [:]
        var paired: [Row] = []
        var lineMap: [Int: Int] = [:]
        var unifiedOrder: [Row.ID: Int] = [:]
        var pairedOrder: [Row.ID: Int] = [:]
        var unifiedLastLine: Row.ID?
        var pairedLastLine: Row.ID?
        for file in patch.files {
            let fileRow = Row.file(file)
            unifiedOrder[fileRow.id] = rows.count
            rows.append(fileRow)
            if includesSideBySide {
                pairedOrder[fileRow.id] = paired.count
                paired.append(fileRow)
            }
            for (index, hunk) in file.hunks.enumerated() {
                let unchangedBefore = file.unchangedLinesBefore(hunkAt: index)
                let hunkRow = Row.hunk(hunk, unchangedBefore: unchangedBefore)
                unifiedOrder[hunkRow.id] = rows.count
                rows.append(hunkRow)
                if includesSideBySide {
                    pairedOrder[hunkRow.id] = paired.count
                    paired.append(hunkRow)
                }
                wordChanges.merge(DiffWordChanges.ranges(in: hunk)) { _, new in new }
                for line in hunk.lines {
                    let lineRow = Row.line(line)
                    unifiedOrder[lineRow.id] = rows.count
                    rows.append(lineRow)
                    unifiedLastLine = lineRow.id
                    maximumNumber = max(maximumNumber, max(line.oldNumber ?? 0, line.newNumber ?? 0))
                }
                if includesSideBySide {
                    for side in SideBySideDiff.rows(for: hunk) {
                        let pairRow = Row.pair(side)
                        pairedOrder[pairRow.id] = paired.count
                        paired.append(pairRow)
                        pairedLastLine = pairRow.id
                        if let left = side.left { lineMap[left.id] = side.id }
                        if let right = side.right { lineMap[right.id] = side.id }
                    }
                }
            }
        }
        self.rows = rows
        self.wordChanges = wordChanges
        self.numberDigits = String(maximumNumber).count
        self.pairedRows = paired
        self.pairRowIDByLineID = lineMap
        self.unifiedOrderByID = unifiedOrder
        self.pairedOrderByID = pairedOrder
        self.unifiedLastLineID = unifiedLastLine
        self.pairedLastLineID = pairedLastLine
        self.includesSideBySide = includesSideBySide
    }
}

/// Flattening the document makes each line a direct lazy child: one large
/// hunk must not cause SwiftUI to lay out every line when its header appears.
private struct FileDiffDocumentView<Footer: View & SendableMetatype>: View {
    private typealias Row = FileDiffPreparedDocument.Row
    let patch: FilePatch
    let prepared: FileDiffPreparedDocument
    /// The Changes list's file: its kind, staging, and line counts.
    let file: ChangedFile
    let refreshError: String?
    let footer: Footer
    private var rows: [Row] { prepared.rows }
    private var pairedRows: [Row] { prepared.pairedRows }
    private var pairRowIDByLineID: [Int: Int] { prepared.pairRowIDByLineID }
    private var wordChanges: [Int: [Range<Int>]] { prepared.wordChanges }
    private var numberDigits: Int { prepared.numberDigits }
    @Namespace private var rotor
    @Environment(\.diffLayoutSettings) private var injectedSettings
    @ScaledMetric(relativeTo: .footnote) private var columnWidth: CGFloat =
        DiffLayoutPolicy.defaultColumnWidth
    @ScaledMetric(relativeTo: .caption2) private var digitWidth: CGFloat =
        DiffLayoutPolicy.defaultDigitWidth
    @ScaledMetric(relativeTo: .footnote) private var glyphWidth: CGFloat =
        DiffLayoutPolicy.defaultGlyphWidth
    @State private var usableWidth: CGFloat?
    @State private var restoringTarget: DiffRestoreTarget?
    @State private var anchor = DiffScrollAnchor<Row.ID>()
    @State private var endRecovery = DiffEndRecovery<Row.ID>()

    init(
        patch: FilePatch,
        prepared: FileDiffPreparedDocument,
        file: ChangedFile,
        refreshError: String?,
        @ViewBuilder footer: () -> Footer
    ) {
        self.patch = patch
        self.prepared = prepared
        self.file = file
        self.refreshError = refreshError
        self.footer = footer()
    }

    var body: some View {
        let decision = self.decision
        let activeRestoreTarget = restoringTarget
        let _ = anchor.holdIfChanging(
            layoutKey: decision.layout.rawValue, width: usableWidth, columnWidth: columnWidth)
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if let refreshError {
                        Text(refreshError)
                            .font(.callout)
                            .padding()
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(uiColor: .secondarySystemBackground))
                    }
                    if rows.isEmpty {
                        Text("No changes in this file.")
                            .foregroundStyle(.secondary)
                            .padding()
                    }
                    ForEach(decision.layout == .sideBySide ? pairedRows : rows) { @Sendable row in
                        MainActorContent {
                            VStack(alignment: .leading, spacing: 0) {
                                rowView(row)
                            }
                            .background {
                                if let activeRestoreTarget, row.lineID == activeRestoreTarget.lineID {
                                    Color.clear
                                        .id(activeRestoreTarget.generation)
                                        .onGeometryChange(for: CGRect.self) { proxy in
                                            proxy.frame(in: .named(DiffScrollSpace.name))
                                        } action: { frame in
                                            anchor.observePendingFrame(
                                                frame, for: activeRestoreTarget, probe: DiffScrollSpace.topProbe)
                                        }
                                        .onDisappear {
                                            anchor.clearPendingFrame(for: activeRestoreTarget)
                                        }
                                }
                            }
                        }
                        .id(row.id)
                    }
                    footer
                }
                .scrollTargetLayout()
                .coordinateSpace(.named(DiffHatch.coordinateSpace))
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { usableWidth = $0 }
            }
            .coordinateSpace(.named(DiffScrollSpace.name))
            .accessibilityIdentifier("file-diff-scroll")
            .onScrollTargetVisibilityChange(idType: Row.ID.self, threshold: 0.1) { visibleIDs in
                handleVisibleTargets(visibleIDs)
            }
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.containerSize.height
            } action: { _, height in
                anchor.noteContainerHeight(height)
            }
            .onScrollGeometryChange(for: CGFloat?.self) { geometry in
                geometry.visibleRect.maxY >= geometry.contentSize.height - 1
                    ? geometry.contentSize.height : nil
            } action: { _, height in
                endRecovery.noteEnd(contentHeight: height)
            }
            .onAppear {
                adoptAnchor(scroll)
                endRecovery.adopt(scroll)
            }
            .onChange(of: decision.layout) { _, layout in
                keepTopLine(for: layout, proxy: scroll)
            }
            .onChange(of: usableWidth) { old, new in
                guard let old, let new, abs(new - old) >= 1 else {
                    adoptAnchor(scroll)
                    return
                }
                keepTopLine(for: resolvedLayout(usableWidth: new, columnWidth: columnWidth), proxy: scroll)
            }
            .onChange(of: columnWidth) { _, columnWidth in
                guard let usableWidth else { return }
                keepTopLine(
                    for: resolvedLayout(usableWidth: usableWidth, columnWidth: columnWidth),
                    proxy: scroll)
            }
            .animation(nil, value: decision.layout)
            .accessibilityRotor("Hunks") {
                ForEach(patch.files) { file in
                    ForEach(file.hunks) { hunk in
                        AccessibilityRotorEntry(Text(hunk.title), id: Row.ID.hunk(hunk.id), in: rotor) {
                            scroll.scrollTo(Row.ID.hunk(hunk.id), anchor: .top)
                        }
                    }
                }
            }
            .accessibilityRotor("Files") {
                ForEach(patch.files) { file in
                    AccessibilityRotorEntry(
                        Text(file.newPath ?? file.oldPath ?? String(localized: "File")),
                        id: Row.ID.file(file.id), in: rotor
                    ) {
                        scroll.scrollTo(Row.ID.file(file.id), anchor: .top)
                    }
                }
            }
            .toolbar {
                if decision.toggle != .hidden {
                    ToolbarItem(placement: .topBarTrailing) {
                        Picker("Diff Layout", selection: layoutSelection) {
                            ForEach(DiffLayout.allCases) { @Sendable option in
                                Text(option.title).tag(option)
                            }
                        }
                        .pickerStyle(.segmented)
                        // Content width; unbounded, it fills the bar's free space.
                        .fixedSize()
                        .accessibilityIdentifier("diff-layout-picker")
                    }
                    // The segmented control draws its own capsule; the bar's
                    // shared glass around it would add a second, offset rim.
                    .toolbarItemBackground(.hidden)
                }
            }
        }
    }

    private func adoptAnchor(_ proxy: ScrollViewProxy) {
        anchor.adopt(proxy) { target in
            restoringTarget = target
        }
    }

    private func handleVisibleTargets(_ visibleIDs: [Row.ID]) {
        let order = decision.layout == .sideBySide ? prepared.pairedOrderByID : prepared.unifiedOrderByID
        var topmostIndex = Int.max
        var topmostLine: Row.ID?
        var topmostLineIndex = Int.max
        var hasVisibleLine = false
        for id in visibleIDs {
            guard let index = order[id] else { continue }
            if index < topmostIndex {
                topmostIndex = index
            }
            if case .line = id {
                hasVisibleLine = true
                if index < topmostLineIndex {
                    topmostLineIndex = index
                    topmostLine = id
                }
            }
        }
        let topLine: Row.ID? = (topmostIndex == 0 && topmostLineIndex > 0) ? nil : topmostLine
        anchor.observeVisibleTop(topLine)
        endRecovery.noteLines(realized: hasVisibleLine, lastLine: lastLineRowID)
    }

    @ViewBuilder
    private func rowView(_ row: Row) -> some View {
        switch row {
        case .pair(let pair):
            FileDiffSideBySideRow(row: pair, numberDigits: numberDigits, wordChanges: wordChanges)
        case .file(let diffFile):
            fileBar(diffFile)
                .accessibilityAddTraits(.isHeader)
                .accessibilityRotorEntry(id: row.id, in: rotor)
                .diffFileReferenceMenu(diffFile)
        case .hunk(let hunk, let unchangedBefore):
            FileDiffHunkBand(hunk: hunk, unchangedLinesBefore: unchangedBefore)
                .accessibilityAddTraits(.isHeader)
                .accessibilityRotorEntry(id: row.id, in: rotor)
                .diffHunkReferenceMenu(hunk)
        case .line(let line):
            DiffLineRow(
                line: line, numbers: [line.oldNumber, line.newNumber], numberDigits: numberDigits,
                gutterLeading: DiffLayoutPolicy.numberSpacing,
                wordChanges: wordChanges[line.id] ?? [])
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(line.accessibilityLabel)
                .accessibilityIdentifier("file-diff-line-\(line.id)")
                .diffLineContextMenu(line)
                .diffLineAccessibilityActions(line)
        }
    }

    /// The list's file describes a one-file patch. An edited rename that
    /// git split in two describes each side from the patch itself.
    private func fileBar(_ diffFile: DiffFile) -> FileDiffFileBar {
        let isWholePatch = patch.files.count == 1
        let kind: ChangedFile.Kind =
            if isWholePatch { file.kind }
            else if diffFile.oldPath == nil { .added }
            else if diffFile.newPath == nil { .deleted }
            else { .modified }
        let detail = isWholePatch
            ? file.detail
            : ([kind.title] + [file.staging?.title].compactMap(\.self)).joined(separator: " · ")
        let summary = isWholePatch && file.originalPath != nil
            ? diffFile.summaryBesideRename : diffFile.summary
        let counts: LineCounts? =
            if diffFile.isBinary { nil }
            else if isWholePatch, let lineCounts = file.lineCounts { lineCounts }
            else if patch.isTruncated { nil }
            else { diffFile.lineCounts }
        return FileDiffFileBar(
            path: diffFile.newPath ?? diffFile.oldPath ?? String(localized: "File"), kind: kind, detail: detail,
            summary: summary ?? (diffFile.isBinary ? String(localized: "Binary file.") : nil),
            lineCounts: counts, showsPath: !isWholePatch)
    }

    private var settings: DiffLayoutSettings {
        injectedSettings ?? .shared
    }

    private var decision: DiffLayoutDecision {
        let settings = settings
        guard settings.offersSideBySide else {
            return DiffLayoutDecision(layout: .unified, toggle: .hidden)
        }
        let preference = settings.layout
        guard let usableWidth else {
            return DiffLayoutDecision(layout: .unified, toggle: .hidden)
        }
        return DiffLayoutPolicy.resolve(
            preference: preference,
            offersSideBySide: true,
            usableWidth: usableWidth,
            columnWidth: columnWidth,
            digitWidth: digitWidth,
            glyphWidth: glyphWidth,
            numberDigits: numberDigits)
    }

    private var layoutSelection: Binding<DiffLayout> {
        let settings = settings
        return Binding(get: { settings.layout }, set: { settings.select($0) })
    }

    private var lastLineRowID: Row.ID? {
        decision.layout == .sideBySide ? prepared.pairedLastLineID : prepared.unifiedLastLineID
    }

    /// A side-by-side row id is already a unified line id. The other way
    /// maps whichever line is at the top onto the pair that shows it.
    private func anchorTarget(for remembered: Row.ID, layout: DiffLayout) -> Row.ID {
        guard layout == .sideBySide, case .line(let lineID) = remembered,
            let pairID = pairRowIDByLineID[lineID]
        else { return remembered }
        return .line(pairID)
    }

    private func resolvedLayout(usableWidth: CGFloat, columnWidth: CGFloat) -> DiffLayout {
        DiffLayoutPolicy.resolve(
            preference: settings.layout,
            offersSideBySide: settings.offersSideBySide,
            usableWidth: usableWidth,
            columnWidth: columnWidth,
            digitWidth: digitWidth,
            glyphWidth: glyphWidth,
            numberDigits: numberDigits
        ).layout
    }

    private func keepTopLine(for layout: DiffLayout, proxy: ScrollViewProxy) {
        adoptAnchor(proxy)
        guard anchor.needsRestore, let top = anchor.top else { return }
        let target = anchorTarget(for: top, layout: layout)
        guard case .line(let line) = target else {
            anchor.cancelRestore()
            return
        }
        anchor.restore(target, line: line)
    }

}

private enum DiffScrollSpace {
    static let name = "file-diff-scroll-space"
    static let topProbe: CGFloat = 4
}

private struct DiffRestoreTarget: Equatable, Sendable {
    let lineID: Int
    let generation: Int
}

/// SwiftUI's lazy stack on iOS 26 can leave the viewport past its last row.
/// Rows it has not measured count at an estimated height; when the real rows
/// are shorter, a jump to the end of that estimate (the scroll indicator
/// dragged to the bottom) lands below every row. Nothing is then realized, so
/// nothing is measured and the estimate never shrinks: the diff stays blank
/// until the reader scrolls back up. Seen as a scroll to the end with no line
/// publishing a frame, and ended by scrolling the last line into view, which
/// measures it. Measured on the iOS 26.5 simulator, not on iOS 27.
@MainActor
private final class DiffEndRecovery<ID: Hashable> {
    private var proxy: ScrollViewProxy?
    private var linesRealized = true
    private var lastLine: ID?
    /// The content height while the viewport reaches its end, else nil.
    private var endHeight: CGFloat?
    /// One recovery per content height, so an estimate the scroll cannot
    /// correct is not retried every frame.
    private var recoveredHeight: CGFloat?
    private var isScheduled = false

    func adopt(_ proxy: ScrollViewProxy) {
        self.proxy = proxy
    }

    func noteLines(realized: Bool, lastLine: ID?) {
        linesRealized = realized
        self.lastLine = lastLine
        schedule()
    }

    func noteEnd(contentHeight: CGFloat?) {
        endHeight = contentHeight
        schedule()
    }

    /// The two signals arrive in either order within one update; the check
    /// waits for both.
    private func schedule() {
        guard !linesRealized, endHeight != nil, !isScheduled else { return }
        isScheduled = true
        Task { [weak self] in
            await Task.yield()
            self?.recover()
        }
    }

    private func recover() {
        isScheduled = false
        guard !linesRealized, let endHeight, endHeight != recoveredHeight,
            let proxy, let lastLine
        else { return }
        recoveredHeight = endHeight
        proxy.scrollTo(lastLine, anchor: .bottom)
    }
}

@MainActor
private final class DiffScrollAnchor<ID: Hashable> {
    var top: ID?
    var needsRestore = false
    private(set) var pendingLine: Int?
    private var proxy: ScrollViewProxy?
    private var onRestoreTargetChange: (@MainActor (DiffRestoreTarget?) -> Void)?
    private var pending: ID?
    private var live: ID?
    private var latestVisible: ID?
    private var generation = 0
    private var frozen = false
    private var seenLayout: String?
    private var seenWidth: CGFloat?
    private var seenColumn: CGFloat?
    private var containerHeight: CGFloat = 0
    private var sampleToken = 0
    private var sampleProbe: CGFloat = 0
    private var sampleContainerHeight: CGFloat = 0
    private var samplePendingFrame: CGRect?
    private var correctionAnchorY: CGFloat = 0

    func adopt(
        _ proxy: ScrollViewProxy,
        onRestoreTargetChange: (@MainActor (DiffRestoreTarget?) -> Void)? = nil
    ) {
        self.proxy = proxy
        if let onRestoreTargetChange {
            self.onRestoreTargetChange = onRestoreTargetChange
        }
    }

    func noteContainerHeight(_ height: CGFloat) {
        guard height > 1 else { return }
        containerHeight = height
        sampleContainerHeight = height
    }

    func holdIfChanging(layoutKey: String, width: CGFloat?, columnWidth: CGFloat) {
        let hadWidth = seenWidth != nil
        let layoutChanged = seenLayout != nil && seenLayout != layoutKey
        let widthChanged: Bool
        if let seenWidth, let width {
            widthChanged = abs(width - seenWidth) >= 1
        } else {
            widthChanged = false
        }
        let columnChanged = seenColumn.map { abs(columnWidth - $0) >= 0.01 } ?? false
        if hadWidth, layoutChanged || widthChanged || columnChanged {
            if !frozen, let live {
                top = live
                frozen = true
                needsRestore = true
            } else if frozen, top != nil {
                needsRestore = true
            }
        }
        seenLayout = layoutKey
        if let width { seenWidth = width }
        seenColumn = columnWidth
    }

    func observeVisibleTop(_ line: ID?) {
        latestVisible = line
        guard !frozen else { return }
        live = line
        top = line
    }

    func observePendingFrame(_ frame: CGRect, for target: DiffRestoreTarget, probe: CGFloat) {
        guard pendingLine == target.lineID, generation == target.generation else { return }
        sampleToken &+= 1
        sampleProbe = probe
        sampleContainerHeight = containerHeight
        samplePendingFrame = frame
    }

    func clearPendingFrame(for target: DiffRestoreTarget) {
        guard pendingLine == target.lineID, generation == target.generation else { return }
        sampleToken &+= 1
        samplePendingFrame = nil
    }

    func cancelRestore() {
        generation += 1
        endRestore(generation)
    }

    func restore(_ target: ID, line: Int) {
        top = target
        pending = target
        pendingLine = line
        samplePendingFrame = nil
        frozen = true
        needsRestore = false
        correctionAnchorY = 0
        generation += 1
        let generation = generation
        let tokenAtStart = sampleToken
        onRestoreTargetChange?(DiffRestoreTarget(lineID: line, generation: generation))
        Task { [weak self] in
            await self?.finishRestore(generation, tokenAtStart: tokenAtStart)
        }
    }

    private func finishRestore(_ generation: Int, tokenAtStart: Int) async {
        await Task.yield()
        guard self.generation == generation, pending != nil else { return }
        scrollPending(anchorY: 0)
        try? await Task.sleep(for: .milliseconds(48))
        guard self.generation == generation, pending != nil else { return }
        var lastMinY: CGFloat?
        var corrections = 0
        var coarseRetries = 0
        var holdStreak = 0
        for _ in 0..<24 {
            guard self.generation == generation, pending != nil else { return }
            if samplePendingFrame == nil, coarseRetries < 5, holdStreak == 0, corrections == 0 {
                scrollPending(anchorY: 0)
                coarseRetries += 1
            }
            try? await Task.sleep(for: .milliseconds(32))
            guard self.generation == generation, pending != nil else { return }
            guard sampleToken != tokenAtStart else { continue }
            guard let frame = samplePendingFrame,
                frame.height > 1,
                sampleContainerHeight > frame.height + 1
            else { continue }
            let probe = sampleProbe
            let holds = frame.minY <= probe && frame.maxY > probe
            if holds {
                holdStreak += 1
                if holdStreak >= 2 {
                    endRestore(generation)
                    return
                }
                lastMinY = frame.minY
                continue
            }
            holdStreak = 0
            let settled = lastMinY.map { abs(frame.minY - $0) < 0.5 } ?? false
            lastMinY = frame.minY
            guard settled, corrections < 4 else { continue }
            let desiredMinY = probe - min(CGFloat(8), frame.height * 0.5)
            let span = sampleContainerHeight - frame.height
            guard span > 1, desiredMinY.isFinite, frame.minY.isFinite else { continue }
            correctionAnchorY -= (frame.minY - desiredMinY) / span
            correctionAnchorY = min(max(correctionAnchorY, -0.25), 1.25)
            corrections += 1
            lastMinY = nil
            scrollPending(anchorY: correctionAnchorY)
        }
        endRestore(generation)
    }

    private func endRestore(_ generation: Int) {
        guard self.generation == generation else { return }
        pending = nil
        pendingLine = nil
        samplePendingFrame = nil
        frozen = false
        needsRestore = false
        live = latestVisible
        if let latestVisible { top = latestVisible }
        onRestoreTargetChange?(nil)
    }

    private func scrollPending(anchorY: CGFloat) {
        guard let proxy, let pending else { return }
        withTransaction(Transaction(animation: nil)) {
            proxy.scrollTo(pending, anchor: UnitPoint(x: 0.5, y: anchorY))
        }
    }
}

/// One footer is the integration point for the file's line counts. All
/// too-large wording, including its accessibility text, comes from the store.
private struct FileDiffFooter: View {
    let store: FileDiffStore
    let loadMore: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if store.truncation == .canLoadMore {
                Text("Showing the first part of this diff.")
                    .foregroundStyle(.secondary)
                Button("Load More", action: loadMore)
                    .disabled(store.isRefreshing)
            } else if store.truncation == .tooLarge {
                Text(store.tooLargeMessage)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(store.tooLargeMessage)
            }
            if store.isRefreshing {
                ProgressView("Refreshing Diff…")
            }
        }
        .font(.callout)
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
