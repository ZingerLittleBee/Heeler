import SwiftUI
import UIKit
import HeelerCore
import HeelerChatCore
import HeelerDomain

/// What the timeline tells its owner.
struct ChatTimelineActions {
    /// The user asked for earlier history: Load Earlier Messages or Retry.
    var loadOlder: @MainActor () -> Void = {}
    /// Whether `loadOlder` can start a Host read right now.
    var canLoadOlder: @MainActor () -> Bool = { true }
    /// Haptic feedback when holding Jump to Top triggers loading earlier history.
    var topJumpLoadFeedback: @MainActor () -> Void = {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }
    /// The list asks for earlier history by itself while its rows do not
    /// fill the screen.
    var loadOlderAutomatically: @MainActor () -> Void = {}
    /// Whether the list follows its newest row; drives Jump to Latest.
    var followingChanged: @MainActor (Bool) -> Void = { _ in }
    /// The first layout that shows content, positioned at its end.
    var firstPositionedLayout: @MainActor () -> Void = {}
    /// An expanded tool row has no output to show, or only its start.
    var loadOutput: @MainActor (ChatEntryID) -> Void = { _ in }
    /// Shown in an expanded tool row whose output was never read.
    var missingOutputText: String = String(localized: "Output is available when connected.")
    var loadImage: ChatImagePreviewController.Loader = { _ in throw ChatImagePreviewError.unavailable }
    var findImage: ChatImageFinder?
    /// Files preview, also used for staged videos on Hosts without Files browsing.
    var previewFile: (@MainActor (String, String?) -> Void)?
    var offersFiles = false
    /// The pictures image rows show; nil without a conversation store.
    var thumbnails: ChatImageThumbnails?
    /// Opens a link that names the Host's loopback interface in a port
    /// preview. False when it names another place, or this Host has none:
    /// the link is then the browser's.
    var openHostLink: @MainActor (URL) -> Bool = { _ in false }
    /// An open trajectory intersects the reading viewport.
    var collapseAvailabilityChanged: @MainActor (Bool) -> Void = { _ in }
    /// An earlier user message lies above the reading viewport.
    var previousMessageAvailabilityChanged: @MainActor (Bool) -> Void = { _ in }
    var pinnedPromptChanged: @MainActor (ChatRow?) -> Void = { _ in }
    var openSwarm: @MainActor (ChatSwarmPanelState.Target) -> Void = { _ in }
}

/// Hands a row's interactions back to the controller that owns the list.
struct ChatRowActions {
    var toggle: @MainActor (ChatRowID) -> Void
    var loadOlder: @MainActor () -> Void
    var copy: @MainActor (String) -> Void
    var selectText: @MainActor (String) -> Void
    var missingOutputText: String
    /// Opens or closes one changed file's diff, by its recorded path.
    var toggleFile: @MainActor (ChatRowID, String) -> Void = { _, _ in }
    /// Shows one changed file's whole diff.
    var showFile: @MainActor (ChatRowID, String) -> Void = { _, _ in }
    /// Tries a failed output read again.
    var retryOutput: @MainActor (ChatRowID) -> Void = { _ in }
    /// How far a pull past the top has gone, for the Load Earlier row.
    var olderPull: ChatOlderPull?
    /// The pictures image rows show.
    var thumbnails: ChatImageThumbnails?
    /// Opens an image row's file in the zoomable sheet, showing an optional
    /// display title and the thumbnail, when there is one, until the file is read.
    var previewImage: @MainActor (String, String?, UIImage?) -> Void = { _, _, _ in }
    var previewFile: (@MainActor (String, String?) -> Void)?
    /// Opens a link to the Host's loopback interface; false when it is not one.
    var openHostLink: @MainActor (URL) -> Bool = { _ in false }
    var openSwarm: @MainActor (ChatSwarmPanelState.Target) -> Void = { _ in }
}

/// A pull past the timeline's top, as the Load Earlier row shows it.
@MainActor @Observable
final class ChatOlderPull {
    enum Phase: Equatable {
        case idle
        /// Pulled, not yet far enough to load.
        case pulling
        /// Far enough: letting go loads earlier messages.
        case armed
        /// Let go while armed, until the request shows in the row.
        case requested
    }

    var phase: Phase = .idle
}

/// Pure decision for pre-positioning an initial or empty-to-populated
/// following Chat timeline to its estimated bottom before cell layout.
enum ChatInitialEndPrepositionPlan: Equatable, Sendable {
    case cancel
    case deferUntilSized
    case apply(jumpControlReserve: CGFloat?, bottomInset: CGFloat, targetOffsetY: CGFloat)

    static func decide(
        needsPreposition: Bool,
        isFollowing: Bool,
        isJumpAnimating: Bool,
        bounds: CGSize,
        itemCount: Int,
        estimatedContentHeight: CGFloat,
        minOffsetY: CGFloat,
        baseBottomInset: CGFloat,
        bottomObstruction: CGFloat,
        collapseControlReserve: CGFloat,
        jumpControlClearance: CGFloat,
        currentJumpControlReserve: CGFloat,
        artifactControlReserve: CGFloat = 0
    ) -> Self {
        guard needsPreposition, isFollowing, !isJumpAnimating else { return .cancel }
        guard bounds.width > 0, bounds.height > 0, itemCount > 0 else { return .deferUntilSized }
        let unreservedEnd = max(
            minOffsetY,
            estimatedContentHeight + baseBottomInset + bottomObstruction - bounds.height)
        let nextJumpReserve: CGFloat? =
            (jumpControlClearance > 0
                && currentJumpControlReserve != jumpControlClearance
                && unreservedEnd > minOffsetY + 1)
            ? jumpControlClearance : nil
        let effectiveJumpReserve = nextJumpReserve ?? currentJumpControlReserve
        let bottomInset = baseBottomInset + bottomObstruction
            + max(collapseControlReserve, effectiveJumpReserve, artifactControlReserve)
        let targetOffsetY = max(
            minOffsetY,
            estimatedContentHeight + bottomInset - bounds.height)
        return .apply(
            jumpControlReserve: nextJumpReserve,
            bottomInset: bottomInset,
            targetOffsetY: targetOffsetY)
    }
}

/// Pure transition decision for `ChatTimelineController.setTopObstruction`.
struct ChatTopObstructionTransition: Equatable, Sendable {
    static let animationDuration: TimeInterval = 0.2

    let topInset: CGFloat
    let indicatorTopInset: CGFloat
    let pinsToNewMinOffset: Bool
    let animates: Bool

    static func decide(
        currentTopInset: CGFloat,
        baseTopInset: CGFloat,
        obstructionHeight: CGFloat,
        contentOffsetY: CGFloat,
        minOffsetY: CGFloat,
        isFollowing: Bool,
        isUserScrolling: Bool,
        isTracking: Bool,
        isDecelerating: Bool,
        hasWindow: Bool,
        reduceMotion: Bool
    ) -> Self? {
        let top = baseTopInset + obstructionHeight
        let delta = abs(currentTopInset - top)
        guard delta > 0 else { return nil }
        let wasAtTop = contentOffsetY <= minOffsetY + 0.5
        let pinsToTop = wasAtTop && !isFollowing && !isUserScrolling && !isTracking && !isDecelerating
        let animates = pinsToTop && delta > 0.5 && hasWindow && !reduceMotion
        return Self(
            topInset: top,
            indicatorTopInset: obstructionHeight,
            pinsToNewMinOffset: pinsToTop,
            animates: animates)
    }
}

/// The Chat timeline: a collection view of hosted SwiftUI rows that opens at
/// its newest row and stays there while it follows (`ChatFollowLatch`).
///
/// Updates keep the reader's place: a following list is pinned to its end
/// on every layout; otherwise the first visible row that survives the update
/// is put back where it was, which also covers older history arriving above.
@MainActor
final class ChatTimelineController: UIViewController, UICollectionViewDelegate {
    var actions: ChatTimelineActions
    weak var timelineModel: ChatTimelineModel?

    private enum ScrollAnchor {
        case end
        /// Rows on screen, top first, with their top edge's distance from
        /// the visible top. The first one still present after an update
        /// is restored.
        case rows([(ChatRowID, CGFloat)])
    }

    private let layout = ChatTimelineLayout()
    private let projectionCache = ChatTimelineProjection.Cache()
    private lazy var collectionView = ChatCollectionView(frame: .zero, collectionViewLayout: layout)
    private var dataSource: UICollectionViewDiffableDataSource<Int, ChatRowID>?
    private var applied: ChatTimelineState?
    /// The newest update that arrived while the list was held past its start
    /// or its end, applied once it is back.
    private var heldState: ChatTimelineState?
    /// Every built row, folded ones included, so what a folded row has
    /// open survives its fold.
    private var allRows: [ChatRowID: ChatRow] = [:]
    /// The rows the list shows: built rows a fold leaves out of view are
    /// absent, and fold and group headers are present.
    private var rowsByID: [ChatRowID: ChatRow] = [:]
    /// Each folded row, by the shown header that holds it.
    private var owners: [ChatRowID: ChatRowID] = [:]
    private var trajectories: [ChatTimelineProjection.Trajectory] = []
    private var trajectoryByRow: [ChatRowID: Int] = [:]
    /// Turn and group headers the reader opened. Never kept past the
    /// conversation, so every finished turn opens folded.
    private var openHeaders: Set<ChatRowID> = []
    private var expanded: Set<ChatRowID> = []
    /// The changed files whose diffs are open, by recorded path.
    private var expandedFiles: [ChatRowID: Set<String>] = [:]
    /// Bumped from one counter whenever a row opens or closes anything, so
    /// a height measured before can't pass for the new layout.
    private var disclosures: [ChatRowID: Int] = [:]
    private var lastDisclosure = 0
    private var latch = ChatFollowLatch()
    /// A disclosure is an explicit request to read from this row's top.
    /// Keep it stable through later self-sizing and asynchronously read output,
    /// until the reader scrolls, follows latest, or changes conversations.
    private var disclosureAnchor: ChatRowID?
    private var reportedFollowing = true
    private var reportedCanCollapse = false
    private var reportedCanJumpPrevious = false
    private var reportedPinnedPrompt: PinnedPromptKey?
    private var pinnedPromptHeight: CGFloat = 0
    private var rowsRevision = 0
    private var userMessageIndexCache: (layout: Int, rows: Int, indices: [Int])?
    /// User-message row an animated single-step jump is heading to; nil once
    /// the jump settles or anything else moves the list.
    private var activeMessageJumpTarget: ChatRowID?
    /// The floating Collapse Steps button's height above the list's bottom
    /// edge, and how much of it the bottom inset keeps clear right now.
    private var collapseControlClearance: CGFloat = 0
    private var collapseControlReserve: CGFloat = 0
    /// The floating Earlier Message button's height at the end of the list,
    /// and how much of it the bottom inset keeps clear right now.
    private var jumpControlClearance: CGFloat = 0
    private var jumpControlReserve: CGFloat = 0
    private var artifactControlReserve: CGFloat = 0
    /// Where the chrome floating over the list's bottom edge begins, in
    /// window coordinates, and how much of the list it covers.
    private var bottomEdge: CGFloat?
    private var bottomObstruction: CGFloat = 0
    /// The part of the obstruction that is the keyboard, which moves with
    /// every frame of its motion, and the chrome's own part, which changes in
    /// steps.
    private var keyboardLift: CGFloat = 0
    private var keyboardIsFalling = false
    private var chromeObstruction: CGFloat?
    /// A chrome height still being given up over the keyboard's fall.
    private var chromeHandover: (excess: CGFloat, lift: CGFloat)?
    /// Set when the list may rest with its end under Collapse Steps; the
    /// next layout pass, which knows the end, moves it clear.
    private var wantsEndClearOfCollapseControl = false
    private struct PendingTopJumpLoad {
        let firstContentRowBefore: ChatRowID?
        var sawLoading = false
    }

    private var isJumpAnimating = false
    private var isTopJumpAnimating = false
    private var isHoldingTopJump = false
    private var topJumpHoldLoadTask: Task<Void, Never>?
    private var pendingTopJumpLoad: PendingTopJumpLoad?
    private var topJumpHoldSawFailure = false
    private var hasReportedFirstLayout = false
    /// Pre-positions `contentOffset.y` to the estimated bottom before the
    /// first real cell-layout pass on an initial or empty-to-populated
    /// following load so UIKit never materializes top-of-history cells first.
    private var needsInitialEndPreposition = false
    /// The older-history state the last automatic request was made in, so
    /// one short list asks once.
    private var requestedOlderAtRowCount: Int?
    /// From a drag's start until the finger lifts.
    private var isPulling = false
    /// The drag pulled the list past its top far enough to load earlier
    /// history when the finger lifts.
    private var isPullArmed = false
    /// An update since the pull's request showed it in the Load Earlier row,
    /// applied or held. The row being available again after that means the
    /// request is over, not that it has yet to show.
    private var olderRequestHasShown = false
    /// True while the data source applies rows. The layout moves the offset
    /// with them before the collection view has its new content size, so
    /// what a scroll event concludes then (the list reached its end, say)
    /// does not hold. `apply` reports the scroll once the rows are in.
    private var isUpdatingRows = false
    private var scrolledWhileUpdatingRows = false
    private let olderPull = ChatOlderPull()
    private var textSelection: ChatTextSelection?
    private let selectionPress = UILongPressGestureRecognizer()
    private let selectionDismissal = UITapGestureRecognizer()

    /// How far past its top the list is pulled to load earlier history.
    static let pullToLoadDistance: CGFloat = 80
    /// Pause at the top before holding `↑` loads earlier history.
    static let topJumpHoldLoadDelay: Duration = .milliseconds(500)
    static let pinnedPromptMinimumReadingHeight: CGFloat = 120
    static let pinnedPromptRevealDepth: CGFloat = 12

    private struct PinnedPromptKey: Equatable {
        let id: ChatRowID
        let revision: Int
    }

    /// How many times a row was built into a cell, for tests.
    private(set) var cellBuilds = 0
    /// Whether the list follows its end, for tests.
    var isFollowing: Bool { latch.isFollowing }
    /// What the Load Earlier row shows of a pull, for tests.
    var olderPullPhase: ChatOlderPull.Phase { olderPull.phase }
    var timeline: ChatCollectionView { collectionView }
    var geometry: ChatTimelineGeometry { layout.geometry }
    var canCollapseTrajectory: Bool { collapseTarget != nil }
    private var canLoadOlderHistory: Bool {
        guard actions.canLoadOlder() else { return false }
        switch rowsByID[.olderHistory]?.content {
        case .olderHistory(.available)?, .olderHistory(.failed)?:
            return true
        case .olderHistory(.loading)?:
            return isHoldingTopJump
        default:
            return false
        }
    }
    var canJumpToPreviousUserMessage: Bool {
        if isHoldingTopJump {
            return offersPreviousMessageAtEnd || canLoadOlderHistory
        }
        if isTopJumpAnimating {
            return canLoadOlderHistory && offersPreviousMessageAtEnd
        }
        if isJumpAnimating || latch.isFollowing {
            return offersPreviousMessageAtEnd
        }
        if let activeID = activeMessageJumpTarget, let activeOffset = destinationOffset(for: activeID) {
            return activeOffset > collectionView.minOffsetY + 1 || (canLoadOlderHistory && offersPreviousMessageAtEnd)
        }
        return collectionView.contentOffset.y > collectionView.minOffsetY + 1
            || (canLoadOlderHistory && offersPreviousMessageAtEnd)
    }

    /// Where a row's cell sits in the content, for tests; nil off screen.
    func cellFrame(of id: ChatRowID) -> CGRect? {
        guard let index = layout.index(of: id) else { return nil }
        return collectionView.cellForItem(at: IndexPath(item: index, section: 0))?.frame
    }

    /// The rows with cells on screen, top first, for tests.
    var visibleRowIDs: [ChatRowID] {
        collectionView.indexPathsForVisibleItems
            .sorted { $0.item < $1.item }
            .compactMap { layout.id(at: $0.item) }
    }

    init(actions: ChatTimelineActions) {
        self.actions = actions
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    /// Chat's text size and font, which every cell reads from its traits;
    /// a change re-measures the rows like a system text size change.
    /// A nil size leaves the system's in place. Overrides are read only
    /// once set: reading an unset one throws.
    func setTypography(size: DynamicTypeSize?, font: ChatFontOption) {
        let sizeTrait = UITraitPreferredContentSizeCategory.self
        if let size {
            let category = UIContentSizeCategory(size)
            if !traitOverrides.contains(sizeTrait) || traitOverrides.preferredContentSizeCategory != category {
                traitOverrides.preferredContentSizeCategory = category
            }
        } else if traitOverrides.contains(sizeTrait) {
            traitOverrides.remove(sizeTrait)
        }
        if !traitOverrides.contains(ChatFontTrait.self) || traitOverrides.chatFont != font {
            traitOverrides.chatFont = font
        }
    }

    /// The rows' breathing room inside the list's edges.
    private static let contentInsets = UIEdgeInsets(top: 8, left: 0, bottom: 12, right: 0)
    private static let liveTurnSlideDuration: CFTimeInterval = 0.3
    private static let liveTurnSlideLimit: CGFloat = 200
    private static let liveTurnSlideKey = "chat.live-turn-slide"
    private var liveTurnSlide: CABasicAnimation?

    override func loadView() {
        collectionView.backgroundColor = .clear
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.contentInset = Self.contentInsets
        collectionView.alwaysBounceVertical = true
        collectionView.allowsSelection = false
        collectionView.keyboardDismissMode = .none
        collectionView.selfSizingInvalidation = .enabledIncludingConstraints
        collectionView.accessibilityIdentifier = "chat.timeline"
        collectionView.delegate = self
        collectionView.prepareInitialPinIfNeeded = { [weak self] in
            self?.prepositionToEstimatedEndIfNeeded()
        }
        collectionView.shouldPin = { [weak self] in
            guard let self else { return false }
            return latch.isFollowing && !isJumpAnimating
        }
        layout.itemIDs = { [weak self] in self?.dataSource?.snapshot().itemIdentifiers ?? [] }
        layout.rowInfo = { [weak self] id in
            guard let self, let row = rowsByID[id] else { return nil }
            // What is open, and where the row sits, make a different
            // measurement of the same content.
            var key = Hasher()
            key.combine(row.revision)
            key.combine(disclosures[id] ?? 0)
            key.combine(row.topSpacing)
            key.combine(row.isNested)
            let groupLineLimit = collectionView.traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? nil : 2
            return (row.seed, row.estimatedExtent(groupLineLimit: groupLineLimit), key.finalize())
        }
        layout.isFollowing = { [weak self] in self?.latch.isFollowing ?? true }
        layout.disclosureAnchor = { [weak self] in self?.disclosureAnchor }
        layout.isPastEnd = { [weak self] in self?.isHeldPastEnd ?? false }
        layout.visibleBottomOverride = { [weak self] _ in self?.visibleBottom ?? 0 }
        layout.onMeasure = { [weak self] id, height in
            guard let self, let applied = self.applied, let model = self.timelineModel,
                model.state.identity == applied.identity
            else { return }
            model.recordMeasuredHeight(height, for: id, generation: applied.generation)
        }
        layout.onForgetMeasurements = { [weak self] kept in
            guard let self, let applied = self.applied, let model = self.timelineModel,
                model.state.identity == applied.identity
            else { return }
            model.forgetMeasuredHeights(keeping: kept, generation: applied.generation)
        }

        let registration = UICollectionView.CellRegistration<ChatHostingCell, ChatRowID> {
            [weak self] cell, _, id in
            guard let self, let row = rowsByID[id] else { return }
            PerfTrace.count("chat.cell.configure")
            cellBuilds += 1
            cell.rowID = id
            let isExpanded = expanded.contains(id)
            let files = expandedFiles[id] ?? []
            let actions = rowActions
            let selection = textSelection?.rowID == id ? textSelection : nil
            cell.contentConfiguration = UIHostingConfiguration {
                ChatRowView(
                    row: row, isExpanded: isExpanded, expandedFiles: files, actions: actions, selection: selection)
                    .modifier(ChatFontDesign())
            }
            .margins(.all, 0)
            .minSize(width: 0, height: 0)
            cell.backgroundConfiguration = .clear()
        }
        dataSource = UICollectionViewDiffableDataSource(collectionView: collectionView) {
            collectionView, indexPath, id in
            collectionView.dequeueConfiguredReusableCell(using: registration, for: indexPath, item: id)
        }
        selectionPress.addTarget(self, action: #selector(pressText(_:)))
        selectionPress.delegate = self
        collectionView.addGestureRecognizer(selectionPress)
        selectionDismissal.addTarget(self, action: #selector(dismissTextSelection(_:)))
        selectionDismissal.cancelsTouchesInView = false
        selectionDismissal.delegate = self
        collectionView.addGestureRecognizer(selectionDismissal)
        view = collectionView
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self, ChatFontTrait.self]) {
            (self: Self, _: UITraitCollection) in
            self.layout.invalidateLayout()
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        PerfTrace.setContext("chat", "shown")
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        endTextSelection()
        isHoldingTopJump = false
        cancelTopJumpHoldLoad()
        pendingTopJumpLoad = nil
        topJumpHoldSawFailure = false
        PerfTrace.setContext("chat", nil)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let span = PerfTrace.begin("chat.did-layout")
        defer { PerfTrace.end(span) }
        updateBottomObstruction()
        liftEndClearOfCollapseControl()
        reportFirstLayoutIfReady()
        requestOlderIfShort()
        noteCollapseAvailability()
        notePreviousMessageAvailability()
    }

    private var rowActions: ChatRowActions {
        ChatRowActions(
            toggle: { [weak self] id in self?.toggle(id) },
            loadOlder: { [weak self] in self?.actions.loadOlder() },
            copy: { text in UIPasteboard.general.string = text },
            selectText: { [weak self] text in self?.selectText(text) },
            missingOutputText: actions.missingOutputText,
            toggleFile: { [weak self] id, path in self?.toggleFile(id, path: path) },
            showFile: { [weak self] id, path in self?.showFile(id, path: path) },
            retryOutput: { [weak self] id in self?.retryOutput(id) },
            olderPull: olderPull,
            thumbnails: actions.thumbnails,
            previewImage: { [weak self] path, title, thumbnail in
                self?.previewImage(path, title: title, thumbnail: thumbnail)
            },
            previewFile: actions.offersFiles ? actions.previewFile : nil,
            openHostLink: { [weak self] link in self?.actions.openHostLink(link) ?? false },
            openSwarm: { [weak self] target in self?.actions.openSwarm(target) })
    }

    private func previewImage(_ path: String, title: String? = nil, thumbnail: UIImage?) {
        if ChatImageLink.mediaKind(for: path) == .video {
            actions.previewFile?(path, title)
            return
        }
        guard ChatImageCandidates.searches(path), let find = actions.findImage else {
            ChatImagePreviewController(
                path: path, displayTitle: title, placeholder: thumbnail, loadImage: actions.loadImage)
                .present(from: self)
            return
        }
        let sheet = UIHostingController(
            rootView: ChatImageOpenSheet(
                written: path, title: title, find: find, loadImage: actions.loadImage,
                thumbnails: actions.thumbnails))
        sheet.modalPresentationStyle = .pageSheet
        sheet.sheetPresentationController?.detents = [.large()]
        present(sheet, animated: true)
    }

    // MARK: Updates

    func apply(_ state: ChatTimelineState) {
        loadViewIfNeeded()
        guard let dataSource else { return }
        let previous = applied
        let sameConversation = previous?.identity == state.identity
        if olderPull.phase == .requested, !Self.offersOlderHistory(state) { olderRequestHasShown = true }
        // Applying rows clamps an offset past the end to the new end, which
        // the drag or bounce then undoes on its next frame. Past the start
        // it puts the reader's row back at the start itself, which ends the
        // bounce there and then. Within bounds, a live drag or momentum
        // deceleration holds updates of the same conversation so `restore`
        // never overwrites UIKit's active pan base or momentum target.
        if ChatFollowLatch.shouldHoldUpdate(
            isHeldPastEnd: isHeldPastEnd,
            isHeldPastStart: isHeldPastStart,
            sameGeneration: sameConversation,
            isHoldingTopJump: isHoldingTopJump,
            isUserScrolling: latch.isUserScrolling,
            isTracking: collectionView.isTracking,
            isDecelerating: collectionView.isDecelerating)
        {
            heldState = state
            return
        }
        heldState = nil
        if sameConversation, previous?.revision == state.revision {
            return
        }
        let span = PerfTrace.begin("chat.apply")
        defer { PerfTrace.end(span) }
        PerfTrace.count("chat.apply.rows", state.rows.count)
        let oldRows = rowsByID
        projectionCache.prepare(for: state.identity)
        applied = state
        allRows = Dictionary(state.rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        if let selection = textSelection,
            !sameConversation || allRows[selection.rowID]?.selectsTextInPlace != true
        {
            textSelection = nil
            selection.finish()
        }

        guard sameConversation else {
            if let previous, previous.rowBuilderEpoch != state.rowBuilderEpoch {
                layout.resetMeasurements()
            }
            expanded = []
            expandedFiles = [:]
            disclosures = [:]
            openHeaders = []
            requestedOlderAtRowCount = nil
            isPulling = false
            isPullArmed = false
            olderPull.phase = .idle
            disclosureAnchor = nil
            isJumpAnimating = false
            isTopJumpAnimating = false
            isHoldingTopJump = false
            cancelTopJumpHoldLoad()
            pendingTopJumpLoad = nil
            topJumpHoldSawFailure = false
            activeMessageJumpTarget = nil
            liveTurnSlide = nil
            latch.reset()
            noteFollowing()
            if let model = timelineModel,
                model.state.identity == state.identity,
                model.measuredConversationGeneration == state.generation,
                !model.measuredHeights.isEmpty
            {
                layout.seedMeasurements(model.measuredHeights)
            }
            let snapshot = projectedSnapshot()
            needsInitialEndPreposition = true
            UIView.performWithoutAnimation {
                PerfTrace.span("chat.apply.reload") { dataSource.applySnapshotUsingReloadData(snapshot) }
                if collectionView.bounds.width > 0, collectionView.bounds.height > 0 {
                    if snapshot.itemIdentifiers.isEmpty {
                        let wasUpdating = isUpdatingRows
                        let hadScrolled = scrolledWhileUpdatingRows
                        isUpdatingRows = true
                        collectionView.contentOffset.y = collectionView.minOffsetY
                        isUpdatingRows = wasUpdating
                        scrolledWhileUpdatingRows = hadScrolled
                    } else {
                        prepositionToEstimatedEndIfNeeded()
                    }
                    PerfTrace.span("chat.apply.layout") { collectionView.layoutIfNeeded() }
                    if reserveJumpControlRoom() {
                        PerfTrace.span("chat.apply.layout") { collectionView.layoutIfNeeded() }
                    }
                    pinToEnd()
                    if !snapshot.itemIdentifiers.isEmpty {
                        PerfTrace.span("chat.apply.layout") { collectionView.layoutIfNeeded() }
                        pinToEnd()
                    }
                }
            }
            forgetMeasurements()
            if collectionView.bounds.width > 0, collectionView.bounds.height > 0 {
                reportFirstLayoutIfReady()
                requestOlderIfShort()
                noteCollapseAvailability()
                notePreviousMessageAvailability()
            }
            return
        }

        let anchor = captureAnchor()
        if activeMessageJumpTarget != nil || isTopJumpAnimating {
            activeMessageJumpTarget = nil
            isTopJumpAnimating = false
            collectionView.setContentOffset(collectionView.contentOffset, animated: false)
        }
        let previousOpenLiveGroups: [ChatEntryID] = openHeaders.compactMap { header in
            if case .liveGroup(let id) = header { return id }
            return nil
        }
        expanded.formIntersection(allRows.keys)
        expandedFiles = expandedFiles.filter { allRows[$0.key] != nil }
        disclosures = disclosures.filter { allRows[$0.key] != nil }
        openHeaders = openHeaders.filter { header in
            switch header {
            case .turn(let id), .group(let id), .liveGroup(let id): allRows[.entry(id)] != nil
            case .liveTurn, .entry, .pending, .olderHistory, .swarm: false
            }
        }
        let previousShownIDs = dataSource.snapshot().itemIdentifiers
        var snapshot = projectedSnapshotPreservingReader(
            anchor: anchor,
            oldRows: oldRows,
            previousOpenLiveGroups: previousOpenLiveGroups)
        let slideOrigins = liveTurnSlideOrigins(for: anchor, shown: previousShownIDs)
        let changed = PerfTrace.span("chat.apply.changed") { changedRows(since: oldRows, in: snapshot) }
        PerfTrace.count("chat.apply.changed-rows", changed.count)
        // The layout still holds the shown rows' last heights.
        let heightsBefore = rowHeights(changed)
        let sameStructure = snapshot.itemIdentifiers == previousShownIDs
        // A row expanded while it ran may have output now, and one a fold
        // gave back may never have read it. The request waits for this
        // update to finish, since it changes what the list is built from.
        let wanting = (changed + revealedRows(since: oldRows, in: snapshot)).filter { wantsOutput($0, retrying: false) }
        if !wanting.isEmpty {
            Task { @MainActor [weak self] in
                for id in wanting { self?.requestOutput(id) }
            }
        }
        if !sameStructure || !changed.isEmpty {
            if sameStructure {
                var reconfigured = dataSource.snapshot()
                reconfigured.reconfigureItems(changed)
                snapshot = reconfigured
            } else {
                snapshot.reconfigureItems(changed)
            }
            let changesOnlyBelowViewport =
                sameStructure && !latch.isFollowing
                && changed.allSatisfy { id in
                    guard let index = layout.index(of: id) else { return false }
                    return layout.geometry.minY(at: index) >= visibleBottom
                }
            UIView.performWithoutAnimation {
                if previousShownIDs.isEmpty, !snapshot.itemIdentifiers.isEmpty,
                    latch.isFollowing, !isJumpAnimating
                {
                    needsInitialEndPreposition = true
                    PerfTrace.span("chat.apply.reload") { dataSource.applySnapshotUsingReloadData(snapshot) }
                    if collectionView.bounds.width > 0, collectionView.bounds.height > 0 {
                        prepositionToEstimatedEndIfNeeded()
                        PerfTrace.span("chat.apply.layout") { collectionView.layoutIfNeeded() }
                        if reserveJumpControlRoom() {
                            PerfTrace.span("chat.apply.layout") { collectionView.layoutIfNeeded() }
                        }
                        pinToEnd()
                        PerfTrace.span("chat.apply.layout") { collectionView.layoutIfNeeded() }
                        pinToEnd()
                    }
                } else {
                    // The layout holds the reader's row while the rows change, so
                    // the rows built are the ones that will show.
                    layout.updateAnchor = updateAnchor(anchor, in: snapshot)
                    isUpdatingRows = true
                    PerfTrace.span("chat.apply.diff") { dataSource.apply(snapshot, animatingDifferences: false) }
                    isUpdatingRows = false
                    layout.updateAnchor = nil
                    PerfTrace.span("chat.apply.layout") { collectionView.layoutIfNeeded() }
                    restore(anchor)
                    // Going back to the reader's row can show rows above it that
                    // nobody measured yet. One that measures off its guess moves
                    // everything under it, so the row goes back once they have.
                    if !changesOnlyBelowViewport {
                        PerfTrace.span("chat.apply.layout") { collectionView.layoutIfNeeded() }
                        restore(anchor)
                    }
                    if reserveJumpControlRoom(), latch.isFollowing, !isJumpAnimating {
                        PerfTrace.span("chat.apply.layout") { collectionView.layoutIfNeeded() }
                        pinToEnd()
                    }
                    if scrolledWhileUpdatingRows {
                        scrolledWhileUpdatingRows = false
                        scrollViewDidScroll(collectionView)
                    }
                }
            }
            slideInLiveTurn(from: slideOrigins)
        }
        redrawResizedRows(changed, heightsBefore: heightsBefore)
        if var pending = pendingTopJumpLoad {
            if Self.isLoadingOlderHistory(state) {
                pending.sawLoading = true
                pendingTopJumpLoad = pending
            } else {
                let firstBuilt = state.rows.first(where: { $0.id != .olderHistory })?.id
                let prependedAtTop = firstBuilt != pending.firstContentRowBefore
                if pending.sawLoading || prependedAtTop || !Self.offersOlderHistory(state) {
                    pendingTopJumpLoad = nil
                    if Self.isFailedOlderHistory(state) {
                        topJumpHoldSawFailure = true
                    }
                    if olderPull.phase == .requested {
                        olderPull.phase = .idle
                    }
                }
            }
        }
        // Once the row shows the request, its own state takes over. A page
        // that landed while the list was held leaves the row available
        // again, with the request over.
        if olderPull.phase == .requested, olderRequestHasShown || !Self.offersOlderHistory(state) {
            olderPull.phase = .idle
        }
        forgetMeasurements()
        reportFirstLayoutIfReady()
        requestOlderIfShort()
        noteCollapseAvailability()
        notePreviousMessageAvailability()
        continueTopJumpHoldIfNeeded()
    }

    /// Whether `state`'s Load Earlier row offers a request rather than
    /// showing one.
    private static func offersOlderHistory(_ state: ChatTimelineState) -> Bool {
        guard case .olderHistory(.available)? = state.rows.first(where: { $0.id == .olderHistory })?.content else {
            return false
        }
        return true
    }

    private static func isLoadingOlderHistory(_ state: ChatTimelineState?) -> Bool {
        guard case .olderHistory(.loading)? = state?.rows.first(where: { $0.id == .olderHistory })?.content else {
            return false
        }
        return true
    }

    private static func isFailedOlderHistory(_ state: ChatTimelineState) -> Bool {
        guard case .olderHistory(.failed)? = state.rows.first(where: { $0.id == .olderHistory })?.content else {
            return false
        }
        return true
    }

    private func liveTurnSlideOrigins(for anchor: ScrollAnchor, shown: [ChatRowID]) -> [(id: ChatRowID, y: CGFloat)] {
        guard case .end = anchor, rowsByID[.liveTurn] != nil, layout.index(of: .liveTurn) == nil, !isJumpAnimating,
            collectionView.window != nil, !UIAccessibility.isReduceMotionEnabled,
            !collectionView.isTracking, !collectionView.isDecelerating
        else { return [] }
        let offset = collectionView.contentOffset.y
        return shown.suffix(3).reversed().compactMap { id in
            layout.index(of: id).map { (id, layout.geometry.minY(at: $0) - offset) }
        }
    }

    private func slideInLiveTurn(from origins: [(id: ChatRowID, y: CGFloat)]) {
        guard let path = dataSource?.indexPath(for: .liveTurn),
            let origin = origins.first(where: { layout.index(of: $0.id) != nil }),
            let index = layout.index(of: origin.id)
        else { return }
        let shift = origin.y - (layout.geometry.minY(at: index) - collectionView.contentOffset.y)
        guard shift > 0.5, shift <= Self.liveTurnSlideLimit else { return }
        let slide = CABasicAnimation(keyPath: "position.y")
        slide.isAdditive = true
        slide.fromValue = shift
        slide.toValue = 0
        slide.duration = Self.liveTurnSlideDuration
        slide.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        liveTurnSlide = slide
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, liveTurnSlide === slide else { return }
            liveTurnSlide = nil
        }
        for cell in collectionView.visibleCells {
            cell.layer.add(slide, forKey: Self.liveTurnSlideKey)
        }
        if let header = collectionView.cellForItem(at: path) {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = slide.duration
            fade.timingFunction = slide.timingFunction
            header.layer.add(fade, forKey: nil)
        }
        CATransaction.commit()
        slide.beginTime = collectionView.layer.convertTime(CACurrentMediaTime(), from: nil)
    }

    private func rowHeights(_ ids: [ChatRowID]) -> [ChatRowID: CGFloat] {
        var heights: [ChatRowID: CGFloat] = [:]
        for id in ids {
            if let index = layout.index(of: id) { heights[id] = layout.geometry.height(at: index) }
        }
        return heights
    }

    /// Applies arrive inside a SwiftUI update. A reconfigured row that
    /// self-sizing then resizes there keeps drawing its old content at the
    /// new size, so a pending message's new status line stayed blank under
    /// its bubble until something else laid the row out. Laying the hosted
    /// row out again once the update is over draws what it holds.
    private func redrawResizedRows(_ ids: [ChatRowID], heightsBefore: [ChatRowID: CGFloat]) {
        let resized = ids.filter { id in
            guard let before = heightsBefore[id], let index = layout.index(of: id) else { return false }
            return abs(layout.geometry.height(at: index) - before) >= 0.5
        }
        guard !resized.isEmpty else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            for id in resized {
                guard let index = layout.index(of: id),
                    let cell = collectionView.cellForItem(at: IndexPath(item: index, section: 0))
                else { continue }
                cell.contentView.setNeedsLayout()
                cell.contentView.layoutIfNeeded()
            }
        }
    }

    /// Folds the applied rows as the open headers say, while keeping a live
    /// turn or live tool group open when the reader is actively reading inside
    /// it (`!latch.isFollowing`) as it settles.
    private func projectedSnapshotPreservingReader(
        anchor: ScrollAnchor,
        oldRows: [ChatRowID: ChatRow],
        previousOpenLiveGroups: [ChatEntryID]
    ) -> NSDiffableDataSourceSnapshot<Int, ChatRowID> {
        let span = PerfTrace.begin("chat.apply.project")
        defer { PerfTrace.end(span) }
        var anchoredIDs: [ChatRowID] = []
        if case .rows(let rows) = anchor {
            anchoredIDs.append(contentsOf: rows.map(\.0))
        }
        if let disc = disclosureAnchor {
            anchoredIDs.append(disc)
        }
        let output = ChatTimelineProjection.projectPreservingReader(
            applied?.rows ?? [],
            turns: applied?.turns ?? [],
            precedingTurnEnd: applied?.precedingTurnEnd,
            signals: applied?.signals ?? ChatTurnSignals(),
            open: &openHeaders,
            isFollowing: latch.isFollowing,
            anchoredIDs: anchoredIDs,
            previouslyShown: Set(oldRows.keys),
            previousOpenLiveGroups: previousOpenLiveGroups,
            cache: projectionCache)
        return applyProjectionOutput(output)
    }

    /// Folds the applied rows as the open headers say, and makes the
    /// result what the list shows.
    private func projectedSnapshot() -> NSDiffableDataSourceSnapshot<Int, ChatRowID> {
        let span = PerfTrace.begin("chat.apply.project")
        defer { PerfTrace.end(span) }
        let output = ChatTimelineProjection.project(
            applied?.rows ?? [], turns: applied?.turns ?? [], precedingTurnEnd: applied?.precedingTurnEnd,
            signals: applied?.signals ?? ChatTurnSignals(), open: openHeaders, cache: projectionCache)
        return applyProjectionOutput(output)
    }

    private func applyProjectionOutput(
        _ output: ChatTimelineProjection.Output
    ) -> NSDiffableDataSourceSnapshot<Int, ChatRowID> {
        rowsByID = Dictionary(output.rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        rowsRevision &+= 1
        owners = output.owners
        trajectories = output.trajectories
        trajectoryByRow = [:]
        for (index, trajectory) in trajectories.enumerated() {
            for id in trajectory.shownIDs { trajectoryByRow[id] = index }
        }
        if let id = disclosureAnchor, rowsByID[id] == nil {
            disclosureAnchor = owners[id]
        }
        if let id = activeMessageJumpTarget, rowsByID[id] == nil {
            activeMessageJumpTarget = owners[id]
        }
        var snapshot = NSDiffableDataSourceSnapshot<Int, ChatRowID>()
        snapshot.appendSections([0])
        snapshot.appendItems(uniqueIDs(output.rows))
        return snapshot
    }

    /// Shown rows whose content, place or style changed.
    private func changedRows(
        since oldRows: [ChatRowID: ChatRow], in snapshot: NSDiffableDataSourceSnapshot<Int, ChatRowID>
    ) -> [ChatRowID] {
        snapshot.itemIdentifiers.filter { id in
            guard let old = oldRows[id], let row = rowsByID[id] else { return false }
            return old.revision != row.revision || old.placement != row.placement
        }
    }

    /// Shown rows the list did not show before.
    private func revealedRows(
        since oldRows: [ChatRowID: ChatRow], in snapshot: NSDiffableDataSourceSnapshot<Int, ChatRowID>
    ) -> [ChatRowID] {
        snapshot.itemIdentifiers.filter { oldRows[$0] == nil }
    }

    /// Keeps the heights of folded rows too, so opening a fold again lays
    /// out what was measured rather than guesses.
    private func forgetMeasurements() {
        layout.forgetMeasurements(keeping: Set(allRows.keys).union(rowsByID.keys))
    }

    /// Keeps `height` at the top clear of rows at rest, for chrome that
    /// floats over the list's top edge; rows still scroll beneath it. A list
    /// resting at its top stays there.
    func setTopObstruction(_ height: CGFloat) {
        loadViewIfNeeded()
        guard let transition = ChatTopObstructionTransition.decide(
            currentTopInset: collectionView.contentInset.top,
            baseTopInset: Self.contentInsets.top,
            obstructionHeight: height,
            contentOffsetY: collectionView.contentOffset.y,
            minOffsetY: collectionView.minOffsetY,
            isFollowing: latch.isFollowing,
            isUserScrolling: latch.isUserScrolling,
            isTracking: collectionView.isTracking,
            isDecelerating: collectionView.isDecelerating,
            hasWindow: collectionView.window != nil,
            reduceMotion: UIAccessibility.isReduceMotionEnabled)
        else { return }
        let applyTopInset = { [self] in
            collectionView.contentInset.top = transition.topInset
            collectionView.verticalScrollIndicatorInsets.top = transition.indicatorTopInset
            if transition.pinsToNewMinOffset {
                collectionView.contentOffset.y = collectionView.minOffsetY
            }
            invalidateShortContentLayoutIfNeeded()
        }
        guard transition.animates else {
            applyTopInset()
            collectionView.setNeedsLayout()
            return
        }
        UIView.animate(
            withDuration: ChatTopObstructionTransition.animationDuration, delay: 0,
            options: [.allowUserInteraction, .beginFromCurrentState, UIView.AnimationOptions(rawValue: 7 << 16)]
        ) { [self] in
            applyTopInset()
            collectionView.layoutIfNeeded()
        }
    }

    /// Keeps the list below window y `edge` clear of rows at rest, for
    /// chrome that floats over the list's bottom edge; rows still scroll
    /// beneath it. Measured against the list's own frame, which can stop
    /// short of the screen's bottom (a raised keyboard, the home indicator)
    /// by a different amount than the chrome's safe area says.
    ///
    /// `keyboardLift` is how much of that is the keyboard raising the chrome.
    func setBottomEdge(
        _ edge: CGFloat?, keyboardLift: CGFloat = 0, keyboardIsFalling: Bool = false
    ) {
        loadViewIfNeeded()
        guard bottomEdge != edge || self.keyboardLift != keyboardLift else { return }
        bottomEdge = edge
        self.keyboardLift = keyboardLift
        self.keyboardIsFalling = keyboardIsFalling
        updateBottomObstruction()
    }

    private func updateBottomObstruction() {
        var height: CGFloat = 0
        if let bottomEdge, collectionView.window != nil {
            let bottom = collectionView.convert(collectionView.bounds, to: nil).maxY
            let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 2
            height = (max(0, bottom - bottomEdge) * scale).rounded() / scale
        }
        // The Composer folds as the keyboard falls. Its change of height is
        // spread over the fall, so the rows have one motion and cannot reverse.
        let chrome = height - keyboardLift
        let previousChrome = chromeObstruction ?? chrome
        let chromeChanged = abs(previousChrome - chrome) > 0.5
        chromeObstruction = chrome
        if !keyboardIsFalling || keyboardLift <= 0 {
            chromeHandover = nil
        } else if chromeChanged {
            chromeHandover = (previousChrome - chrome, keyboardLift)
        }
        if let chromeHandover {
            height += (chromeHandover.excess * keyboardLift / chromeHandover.lift)
        }
        guard bottomObstruction != height else { return }
        bottomObstruction = height
        guard chromeChanged, chromeHandover == nil, collectionView.window != nil,
            !collectionView.isTracking, !collectionView.isDecelerating, !latch.isUserScrolling
        else {
            settleBottomObstruction()
            return
        }
        UIView.performWithoutAnimation { collectionView.layoutIfNeeded() }
        // The chrome eases to its new height and the rows ease along.
        UIView.animate(
            withDuration: 0.25, delay: 0,
            options: [.allowUserInteraction, UIView.AnimationOptions(rawValue: 7 << 16)]
        ) { [self] in
            settleBottomObstruction()
            collectionView.layoutIfNeeded()
        }
    }

    private func settleBottomObstruction() {
        applyBottomInset()
        invalidateShortContentLayoutIfNeeded()
        collectionView.setNeedsLayout()
    }

    /// A short list's blank space above its rows (`topPadding`) follows the
    /// unobstructed height; a longer list has none, so invalidating every
    /// layout attribute on an inset change mid-scroll only stalls the frame.
    private func invalidateShortContentLayoutIfNeeded() {
        let nextVisible = ChatTimelineLayout.visibleHeight(of: collectionView)
        if layout.geometry.topPadding > 0 || layout.geometry.contentHeight < nextVisible {
            layout.invalidateLayout()
        }
    }

    /// Keeps `height` at the bottom clear of rows while Collapse Steps
    /// shows, so the button never covers the newest row.
    func setCollapseControlClearance(_ height: CGFloat) {
        loadViewIfNeeded()
        guard collapseControlClearance != height else { return }
        collapseControlClearance = height
        reserveCollapseControlRoom()
    }

    /// Keeps `height` at the bottom clear of rows while Earlier Message
    /// shows at the end of the list, so the button never covers the newest row.
    func setJumpControlClearance(_ height: CGFloat) {
        loadViewIfNeeded()
        guard jumpControlClearance != height else { return }
        jumpControlClearance = height
        reserveJumpControlRoom()
    }

    func setArtifactControlClearance(_ height: CGFloat) {
        loadViewIfNeeded()
        let next = max(0, height)
        guard artifactControlReserve != next else { return }
        artifactControlReserve = next
        applyBottomInset()
        invalidateShortContentLayoutIfNeeded()
        collectionView.setNeedsLayout()
    }

    func setPinnedPromptHeight(_ height: CGFloat) {
        loadViewIfNeeded()
        guard pinnedPromptHeight != height else { return }
        pinnedPromptHeight = height
        notePinnedPrompt()
    }

    /// Keeps `width` at the trailing edge clear of rows, for chrome that
    /// floats over it, such as the Workspace terminals handle.
    func setTrailingReserve(_ width: CGFloat) {
        loadViewIfNeeded()
        guard layout.trailingReserve != width else { return }
        layout.trailingReserve = width
        collectionView.setNeedsLayout()
    }

    func setRestsAtTop(_ restsAtTop: Bool) {
        loadViewIfNeeded()
        guard layout.restsAtTop != restsAtTop else { return }
        layout.restsAtTop = restsAtTop
        collectionView.setNeedsLayout()
    }

    private var bottomControlReserve: CGFloat {
        max(collapseControlReserve, jumpControlReserve, artifactControlReserve)
    }

    private var unreservedMaxOffsetY: CGFloat {
        let view = collectionView
        return max(
            view.minOffsetY,
            view.contentSize.height + view.adjustedContentInset.bottom - bottomControlReserve - view.bounds.height)
    }

    private func reserveCollapseControlRoom() {
        let reserve = reportedCanCollapse ? collapseControlClearance : 0
        guard collapseControlReserve != reserve else { return }
        collapseControlReserve = reserve
        applyBottomInset()
        invalidateShortContentLayoutIfNeeded()
        collectionView.setNeedsLayout()
    }

    @discardableResult
    private func reserveJumpControlRoom() -> Bool {
        let reserve = offersPreviousMessageAtEnd ? jumpControlClearance : 0
        guard jumpControlReserve != reserve else { return false }
        jumpControlReserve = reserve
        applyBottomInset()
        invalidateShortContentLayoutIfNeeded()
        collectionView.setNeedsLayout()
        return true
    }

    private func applyBottomInset() {
        collectionView.contentInset.bottom = Self.contentInsets.bottom + bottomObstruction + bottomControlReserve
        collectionView.verticalScrollIndicatorInsets.bottom = bottomObstruction
        // Room given back leaves no blank space past the end at rest.
        if !collectionView.isTracking, !collectionView.isDecelerating, !latch.isUserScrolling,
            collectionView.contentOffset.y > collectionView.maxOffsetY
        {
            collectionView.contentOffset.y = collectionView.maxOffsetY
        }
    }

    /// Where rows stop being readable: the bottom chrome covers the rest.
    private var visibleBottom: CGFloat {
        collectionView.contentOffset.y + collectionView.bounds.height - bottomObstruction
    }

    /// A list resting with its end under Collapse Steps, or past the bottom
    /// edge by no more than the button's room (a short last turn just
    /// opened, say), moves to its end so its newest rows sit above the
    /// button and take taps. Further from the end the reader is scrolling
    /// through a long turn, and the room lets its last row scroll clear.
    private func liftEndClearOfCollapseControl() {
        guard wantsEndClearOfCollapseControl else { return }
        wantsEndClearOfCollapseControl = false
        let view = collectionView
        let reserve = collapseControlReserve
        guard reserve > 0, !view.isTracking, !view.isDecelerating, !latch.isFollowing else { return }
        let end = view.maxOffsetY
        let offset = view.contentOffset.y
        guard offset < end - 0.5, offset >= end - 2 * reserve else { return }
        view.contentOffset.y = end
    }

    private func uniqueIDs(_ rows: [ChatRow]) -> [ChatRowID] {
        var seen = Set<ChatRowID>()
        return rows.map(\.id).filter { seen.insert($0).inserted }
    }

    /// Back to the newest row and following, as after a send. Waits for the
    /// layout the send's inset changes cause before pinning.
    func followLatest() {
        cancelProgrammaticJump()
        disclosureAnchor = nil
        latch.reset()
        noteFollowing()
        flushHeldStateForCommand()
        collectionView.setNeedsLayout()
    }

    /// The first open turn actually on screen, rather than the most
    /// recently expanded turn elsewhere in the conversation.
    private var collapseTarget: (trajectory: ChatTimelineProjection.Trajectory, row: ChatRowID)? {
        guard !openHeaders.isEmpty || !expanded.isEmpty || !expandedFiles.isEmpty else { return nil }
        // Making room for the button moves only a list at its end up, by as
        // far as it rests past the end without that room. Measured from no
        // later than that end, the window is the same with or without the
        // room, so making or giving it back never changes the answer; away
        // from the end it starts at the top edge.
        let view = collectionView
        let unreservedEnd = unreservedMaxOffsetY
        let top = min(view.contentOffset.y, unreservedEnd) + view.adjustedContentInset.top
        var checkedScopes: Set<Int> = []
        for index in layout.geometry.indices(from: top, to: visibleBottom) {
            guard let id = layout.id(at: index), let scope = trajectoryByRow[id],
                checkedScopes.insert(scope).inserted
            else { continue }
            let trajectory = trajectories[scope]
            // A folded turn ending at the top edge leaves the open turn
            // under it in view.
            if trajectory.shownIDs.contains(where: {
                openHeaders.contains($0) || expanded.contains($0) || expandedFiles[$0]?.isEmpty == false
            }) {
                return (trajectory, id)
            }
        }
        return nil
    }

    /// Folds this turn's groups, reasoning, tool output and file diffs in
    /// one update. Other turns keep their disclosures and measurements.
    func collapseCurrentTrajectory() {
        settleHeldStateForCommand()
        guard let target = collapseTarget, let dataSource else { return }
        let scope = target.trajectory
        let offset = max(0, rowTop(target.row))
        let details = scope.shownIDs.filter {
            openHeaders.contains($0) || expanded.contains($0) || expandedFiles[$0]?.isEmpty == false
        }
        let preferred = scope.turnHeader ?? details.first ?? target.row
        _ = beginDisclosure(preferred)
        let changed = Set(expanded.filter(scope.contains))
            .union(expandedFiles.keys.filter(scope.contains))
        expanded = expanded.filter { !scope.contains($0) }
        expandedFiles = expandedFiles.filter { !scope.contains($0.key) }
        openHeaders = openHeaders.filter { !scope.contains($0) }
        for id in changed {
            lastDisclosure += 1
            disclosures[id] = lastDisclosure
        }
        let oldRows = rowsByID
        var snapshot = projectedSnapshot()
        var anchorID = preferred
        var visited: Set<ChatRowID> = []
        while rowsByID[anchorID] == nil, visited.insert(anchorID).inserted, let owner = owners[anchorID] {
            anchorID = owner
        }
        disclosureAnchor = anchorID
        let reconfigure = Set(changedRows(since: oldRows, in: snapshot))
            .union(changed.intersection(snapshot.itemIdentifiers))
        snapshot.reconfigureItems(Array(reconfigure))
        UIView.performWithoutAnimation {
            dataSource.apply(snapshot, animatingDifferences: false)
            collectionView.layoutIfNeeded()
            let landing = layout.index(of: anchorID).map {
                clearingPinnedPrompt(offset, minY: layout.geometry.minY(at: $0), floor: pinnedPromptHeight)
            } ?? offset
            restore(.rows([(anchorID, landing)]))
        }
        // Restore clamps to the natural end when little content follows.
        // Never add trailing space just to pin a collapsed header at the top.
        noteCollapseAvailability()
        notePreviousMessageAvailability()
        if let index = layout.index(of: anchorID),
            let cell = collectionView.cellForItem(at: IndexPath(item: index, section: 0))
        {
            UIAccessibility.post(notification: .layoutChanged, argument: cell)
        }
    }

    private struct MessageJumpTarget: Equatable {
        let id: ChatRowID
        let contentOffsetY: CGFloat
    }

    /// Keeps the same `contentInsets.top` gap above a jumped-to bubble that
    /// the first row has at `minOffsetY`, hiding the row above behind the
    /// top chrome instead of leaving its bottom edge in view.
    private func messageAnchorOffset(for row: ChatRow) -> CGFloat {
        let offset = -max(0, row.topSpacing - Self.contentInsets.top)
        guard !row.isUserMessage, let index = layout.index(of: row.id) else { return offset }
        return clearingPinnedPrompt(offset, minY: layout.geometry.minY(at: index), floor: pinnedPromptHeight - row.topSpacing)
    }

    private func clearingPinnedPrompt(_ offset: CGFloat, minY: CGFloat, floor: CGFloat) -> CGFloat {
        guard floor > offset else { return offset }
        let view = collectionView
        let landing = min(max(minY - floor - view.adjustedContentInset.top, view.minOffsetY), view.maxOffsetY)
        return pinnedPromptRow(atOffset: landing) != nil ? floor : offset
    }

    private var userMessageIndices: [Int] {
        if let cache = userMessageIndexCache, cache.layout == layout.itemsRevision, cache.rows == rowsRevision {
            return cache.indices
        }
        let indices = (0..<layout.geometry.count).filter { index in
            layout.id(at: index).flatMap { rowsByID[$0] }?.isUserMessage == true
        }
        userMessageIndexCache = (layout.itemsRevision, rowsRevision, indices)
        return indices
    }

    private var pinnedPromptRow: ChatRow? {
        let offset: CGFloat
        if isTopJumpAnimating {
            offset = collectionView.minOffsetY
        } else if isJumpAnimating {
            offset = collectionView.maxOffsetY
        } else if let id = activeMessageJumpTarget, let destination = destinationOffset(for: id) {
            offset = destination
        } else {
            offset = collectionView.contentOffset.y
        }
        return pinnedPromptRow(atOffset: offset)
    }

    private func pinnedPromptRow(atOffset offsetY: CGFloat) -> ChatRow? {
        guard pinnedPromptHeight > 0, applied?.isReady == true else { return nil }
        let view = collectionView
        let bandBottom = offsetY + view.adjustedContentInset.top - Self.contentInsets.top + pinnedPromptHeight
        let bottom = offsetY + view.bounds.height - bottomObstruction
        guard bottom - bandBottom >= Self.pinnedPromptMinimumReadingHeight else { return nil }
        let window = layout.geometry.indices(from: bandBottom + Self.pinnedPromptRevealDepth, to: bottom)
        let indices = userMessageIndices
        var low = 0
        var high = indices.count
        while low < high {
            let mid = (low + high) / 2
            if indices[mid] < window.lowerBound { low = mid + 1 } else { high = mid }
        }
        if low < indices.count, indices[low] < window.upperBound { return nil }
        guard low > 0, let id = layout.id(at: indices[low - 1]) else { return nil }
        return rowsByID[id]
    }

    private func destinationOffset(for id: ChatRowID, maxOffsetY: CGFloat? = nil) -> CGFloat? {
        guard let index = layout.index(of: id), let row = rowsByID[id] else { return nil }
        let visibleTop = layout.geometry.minY(at: index) - messageAnchorOffset(for: row)
        let raw = visibleTop - collectionView.adjustedContentInset.top
        let end = maxOffsetY ?? collectionView.maxOffsetY
        return min(max(raw, collectionView.minOffsetY), end)
    }

    private var offersPreviousMessageAtEnd: Bool {
        unreservedMaxOffsetY > collectionView.minOffsetY + 1
    }

    private func cancelProgrammaticJump() {
        cancelTopJumpHoldLoad()
        let hadJump = isJumpAnimating || isTopJumpAnimating || activeMessageJumpTarget != nil
        isJumpAnimating = false
        isTopJumpAnimating = false
        activeMessageJumpTarget = nil
        if hadJump {
            collectionView.setContentOffset(collectionView.contentOffset, animated: false)
        }
    }

    private var previousUserMessageTarget: MessageJumpTarget? {
        if isTopJumpAnimating { return nil }
        if isJumpAnimating {
            let end = collectionView.maxOffsetY
            return previousUserMessageTarget(at: end, maxOffsetY: end)
        }
        if let activeID = activeMessageJumpTarget,
            let activeIndex = layout.index(of: activeID),
            let activeOffset = destinationOffset(for: activeID)
        {
            return previousUserMessageTarget(
                at: activeOffset, maxOffsetY: collectionView.maxOffsetY, before: activeIndex)
        }
        let current = min(collectionView.contentOffset.y, collectionView.maxOffsetY)
        return previousUserMessageTarget(at: current, maxOffsetY: collectionView.maxOffsetY)
    }

    private func previousUserMessageTarget(
        at referenceOffset: CGFloat, maxOffsetY: CGFloat, before limit: Int? = nil
    ) -> MessageJumpTarget? {
        let view = collectionView
        let referenceVisibleTop = referenceOffset + view.adjustedContentInset.top
        let geometricUpper = layout.geometry.indices(from: referenceVisibleTop, to: referenceVisibleTop).upperBound
        let upper = min(limit ?? geometricUpper, geometricUpper)
        guard upper > 0 else { return nil }
        for index in stride(from: upper - 1, through: 0, by: -1) {
            guard let id = layout.id(at: index), let row = rowsByID[id], row.isUserMessage else { continue }
            let top = layout.geometry.minY(at: index) - messageAnchorOffset(for: row)
            guard top < referenceVisibleTop - 1 else { continue }
            let clamped = min(max(top - view.adjustedContentInset.top, view.minOffsetY), maxOffsetY)
            if clamped < referenceOffset - 1 {
                return MessageJumpTarget(id: id, contentOffsetY: clamped)
            }
        }
        return nil
    }

    private var nextUserMessageTarget: MessageJumpTarget? {
        if isJumpAnimating { return nil }
        if isTopJumpAnimating {
            return nextUserMessageTarget(at: collectionView.minOffsetY, from: 0)
        }
        if let activeID = activeMessageJumpTarget,
            let activeIndex = layout.index(of: activeID),
            let activeOffset = destinationOffset(for: activeID)
        {
            return nextUserMessageTarget(at: activeOffset, from: activeIndex + 1)
        }
        let current = min(collectionView.contentOffset.y, collectionView.maxOffsetY)
        return nextUserMessageTarget(at: current, from: 0)
    }

    private func nextUserMessageTarget(at referenceOffset: CGFloat, from startIndex: Int) -> MessageJumpTarget? {
        let view = collectionView
        let count = layout.geometry.count
        guard startIndex < count else { return nil }
        let referenceVisibleTop = referenceOffset + view.adjustedContentInset.top
        let maxOffset = view.maxOffsetY
        for index in startIndex..<count {
            guard let id = layout.id(at: index), let row = rowsByID[id], row.isUserMessage else { continue }
            let top = layout.geometry.minY(at: index) - messageAnchorOffset(for: row)
            guard top > referenceVisibleTop + 1 else { continue }
            let raw = top - view.adjustedContentInset.top
            if ChatFollowLatch.isAtEnd(offset: min(raw, maxOffset), maxOffset: maxOffset) {
                return nil
            }
            let clamped = max(raw, view.minOffsetY)
            if clamped > referenceOffset + 1 {
                return MessageJumpTarget(id: id, contentOffsetY: clamped)
            }
        }
        return nil
    }

    /// Earlier Message: animates upward to the previous user message above
    /// the reading viewport, or to the top when only non-user rows remain above.
    func jumpToPreviousUserMessage() {
        collectionView.layoutIfNeeded()
        guard let target = previousUserMessageTarget else {
            if !isTopJumpAnimating, collectionView.contentOffset.y > collectionView.minOffsetY + 1 {
                jumpToTop()
            } else if isAtTop, canStartTopJumpHoldLoad {
                olderPull.phase = .requested
                olderRequestHasShown = false
                actions.loadOlder()
            }
            return
        }
        animateToMessageJump(target)
    }

    func refreshPreviousMessageAvailability() {
        notePreviousMessageAvailability()
    }

    /// Newer Message: animates downward to the next user message below the
    /// reading viewport, or returns to the bottom when none remains.
    func jumpToNextUserMessage() {
        collectionView.layoutIfNeeded()
        guard let target = nextUserMessageTarget else {
            jumpToLatest()
            return
        }
        animateToMessageJump(target)
    }

    func jumpToEntry(_ entryID: ChatEntryID) {
        let rowID = ChatRowID.entry(entryID)
        if rowsByID[rowID] == nil, let dataSource {
            var expandedAny = false
            var opened: Set<ChatRowID> = []
            while rowsByID[rowID] == nil {
                var newlyOpened = false
                var cursor = rowID
                while let owner = owners[cursor], opened.insert(owner).inserted {
                    openHeaders.insert(owner)
                    newlyOpened = true
                    cursor = owner
                }
                guard newlyOpened else { break }
                expandedAny = true
                let oldRows = rowsByID
                var snapshot = projectedSnapshot()
                snapshot.reconfigureItems(changedRows(since: oldRows, in: snapshot))
                UIView.performWithoutAnimation {
                    dataSource.apply(snapshot, animatingDifferences: false)
                    collectionView.layoutIfNeeded()
                }
            }
            if expandedAny {
                noteCollapseAvailability()
                notePreviousMessageAvailability()
            }
        }
        collectionView.layoutIfNeeded()
        guard let destination = destinationOffset(for: rowID) else { return }
        animateToMessageJump(MessageJumpTarget(id: rowID, contentOffsetY: destination))
    }

    private func settleCancelledUserScroll() {
        guard latch.isUserScrolling, !collectionView.isTracking else { return }
        latch.userScrollEnded(isAtEnd: false)
        flushHeldStateForCommand()
    }

    private func animateToMessageJump(_ target: MessageJumpTarget) {
        cancelProgrammaticJump()
        settleCancelledUserScroll()
        disclosureAnchor = target.id
        layout.holdTopPadding()
        latch.disclosureSettled(isAtEnd: false)
        noteFollowing()
        let start = collectionView.contentOffset.y
        if !UIAccessibility.isReduceMotionEnabled {
            if start - target.contentOffsetY > 2 * collectionView.bounds.height {
                collectionView.contentOffset.y = min(start, target.contentOffsetY + collectionView.bounds.height)
                collectionView.layoutIfNeeded()
            } else if target.contentOffsetY - start > 2 * collectionView.bounds.height {
                collectionView.contentOffset.y = max(start, target.contentOffsetY - collectionView.bounds.height)
                collectionView.layoutIfNeeded()
            }
        }
        guard let destination = destinationOffset(for: target.id) else {
            notePreviousMessageAvailability()
            return
        }
        if UIAccessibility.isReduceMotionEnabled || abs(collectionView.contentOffset.y - destination) <= 0.5 {
            settleMessageJump(to: target.id)
            return
        }
        collectionView.setContentOffset(CGPoint(x: 0, y: destination), animated: true)
        activeMessageJumpTarget = target.id
        noteCollapseAvailability()
        notePreviousMessageAvailability()
    }

    /// Jump to Top: animates directly to the start of the timeline, stepping
    /// within one screen first when far away.
    func jumpToTop() {
        collectionView.layoutIfNeeded()
        guard collectionView.contentOffset.y > collectionView.minOffsetY + 0.5 else {
            notePreviousMessageAvailability()
            continueTopJumpHoldIfNeeded()
            return
        }
        cancelProgrammaticJump()
        settleCancelledUserScroll()
        disclosureAnchor = nil
        layout.holdTopPadding()
        latch.disclosureSettled(isAtEnd: false)
        noteFollowing()
        let top = collectionView.minOffsetY
        if !UIAccessibility.isReduceMotionEnabled,
            collectionView.contentOffset.y - top > 2 * collectionView.bounds.height
        {
            collectionView.contentOffset.y = min(collectionView.contentOffset.y, top + collectionView.bounds.height)
            collectionView.layoutIfNeeded()
        }
        if UIAccessibility.isReduceMotionEnabled
            || abs(collectionView.contentOffset.y - collectionView.minOffsetY) <= 0.5
        {
            settleTopJump()
            return
        }
        collectionView.setContentOffset(CGPoint(x: 0, y: collectionView.minOffsetY), animated: true)
        isTopJumpAnimating = true
        noteCollapseAvailability()
        notePreviousMessageAvailability()
    }

    /// Tracks whether the user is still holding the `↑` long-press. While held
    /// at the top with earlier history available, pauses 500ms, vibrates, and
    /// loads more, then continues scrolling to the new top as updates arrive.
    func setHoldingTopJump(_ isHolding: Bool) {
        loadViewIfNeeded()
        guard isHoldingTopJump != isHolding else { return }
        isHoldingTopJump = isHolding
        if isHolding {
            topJumpHoldSawFailure = false
            continueTopJumpHoldIfNeeded()
        } else {
            cancelTopJumpHoldLoad()
            pendingTopJumpLoad = nil
            topJumpHoldSawFailure = false
        }
        notePreviousMessageAvailability()
    }

    private var isAtTop: Bool {
        collectionView.contentOffset.y <= collectionView.minOffsetY + 0.5
    }

    private var canStartTopJumpHoldLoad: Bool {
        guard actions.canLoadOlder() else { return false }
        switch rowsByID[.olderHistory]?.content {
        case .olderHistory(.available)?:
            return true
        case .olderHistory(.failed)?:
            return !topJumpHoldSawFailure
        default:
            return false
        }
    }

    private func cancelTopJumpHoldLoad() {
        topJumpHoldLoadTask?.cancel()
        topJumpHoldLoadTask = nil
    }

    private func continueTopJumpHoldIfNeeded() {
        guard isHoldingTopJump, !latch.isUserScrolling else {
            cancelTopJumpHoldLoad()
            return
        }
        if isTopJumpAnimating || pendingTopJumpLoad != nil || Self.isLoadingOlderHistory(applied) {
            cancelTopJumpHoldLoad()
            return
        }
        if !isAtTop {
            cancelTopJumpHoldLoad()
            jumpToTop()
            return
        }
        guard canStartTopJumpHoldLoad else {
            cancelTopJumpHoldLoad()
            return
        }
        guard topJumpHoldLoadTask == nil else { return }
        let delay = Self.topJumpHoldLoadDelay
        topJumpHoldLoadTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.topJumpHoldLoadTask = nil
            self.fireTopJumpHoldLoadIfReady()
        }
    }

    private func fireTopJumpHoldLoadIfReady() {
        guard isHoldingTopJump, !latch.isUserScrolling, !isTopJumpAnimating,
            pendingTopJumpLoad == nil, !Self.isLoadingOlderHistory(applied),
            isAtTop, canStartTopJumpHoldLoad
        else { return }
        let firstBuilt = applied?.rows.first(where: { $0.id != .olderHistory })?.id
        pendingTopJumpLoad = PendingTopJumpLoad(firstContentRowBefore: firstBuilt)
        olderPull.phase = .requested
        olderRequestHasShown = false
        actions.topJumpLoadFeedback()
        actions.loadOlder()
    }

    private func settleTopJump() {
        UIView.performWithoutAnimation {
            collectionView.contentOffset.y = collectionView.minOffsetY
            collectionView.layoutIfNeeded()
            collectionView.contentOffset.y = collectionView.minOffsetY
            collectionView.layoutIfNeeded()
        }
        noteCollapseAvailability()
        notePreviousMessageAvailability()
        continueTopJumpHoldIfNeeded()
        if layout.geometry.count > 0,
            let cell = collectionView.cellForItem(at: IndexPath(item: 0, section: 0))
        {
            UIAccessibility.post(notification: .layoutChanged, argument: cell)
        }
    }

    private func settleMessageJump(to id: ChatRowID) {
        guard let row = rowsByID[id] else {
            noteCollapseAvailability()
            notePreviousMessageAvailability()
            return
        }
        let anchor = ScrollAnchor.rows([(id, messageAnchorOffset(for: row))])
        UIView.performWithoutAnimation {
            collectionView.layoutIfNeeded()
            restore(anchor)
            collectionView.layoutIfNeeded()
            restore(anchor)
        }
        noteCollapseAvailability()
        notePreviousMessageAvailability()
        if let index = layout.index(of: id),
            let cell = collectionView.cellForItem(at: IndexPath(item: index, section: 0))
        {
            UIAccessibility.post(notification: .layoutChanged, argument: cell)
        }
    }

    /// Jump to Latest: animates from nearby, and first lands one screen
    /// above the end from far away, so no blank screen of unmeasured rows
    /// scrolls past.
    func jumpToLatest() {
        cancelProgrammaticJump()
        disclosureAnchor = nil
        latch.reset()
        noteFollowing()
        flushHeldStateForCommand()
        // Held from the start, so a layout on the way cannot pin to the end
        // before the animation begins.
        isJumpAnimating = true
        collectionView.layoutIfNeeded()
        let end = collectionView.maxOffsetY
        if end - collectionView.contentOffset.y > 2 * collectionView.bounds.height {
            collectionView.contentOffset.y = max(collectionView.minOffsetY, end - collectionView.bounds.height)
            collectionView.layoutIfNeeded()
        }
        // An animation to where the list already is never starts, so it
        // never ends either, and the flag would stop every later pin.
        if UIAccessibility.isReduceMotionEnabled
            || abs(collectionView.maxOffsetY - collectionView.contentOffset.y) <= 0.25
        {
            isJumpAnimating = false
            pinToEnd()
            notePreviousMessageAvailability()
            return
        }
        collectionView.setContentOffset(CGPoint(x: 0, y: collectionView.maxOffsetY), animated: true)
    }

    private func captureAnchor() -> ScrollAnchor {
        if isTopJumpAnimating {
            let topRows = (0..<min(2, layout.geometry.count)).compactMap { index -> (ChatRowID, CGFloat)? in
                guard let id = layout.id(at: index) else { return nil }
                return (id, layout.geometry.minY(at: index))
            }
            if topRows.contains(where: { $0.0 != .olderHistory }) {
                return .rows(topRows)
            }
        }
        if let id = activeMessageJumpTarget, let row = rowsByID[id], layout.index(of: id) != nil {
            return .rows([(id, messageAnchorOffset(for: row))])
        }
        if let id = disclosureAnchor, layout.index(of: id) != nil {
            return .rows([(id, rowTop(id))])
        }
        if latch.isFollowing { return .end }
        let visibleTop = collectionView.contentOffset.y + collectionView.adjustedContentInset.top
        let rows = layout.geometry.orderedAnchorCandidates(
            visibleTop: visibleTop,
            visibleBottom: visibleBottom,
            skipping: .olderHistory
        ) { layout.id(at: $0) }
        return rows.contains(where: { $0.0 != .olderHistory }) ? .rows(rows) : .end
    }

    /// The reader's first row that `snapshot` still shows, for the layout to
    /// hold while the rows change. `restore` settles the rest afterwards: a
    /// row a fold took away, and the Load Earlier row when it holds still.
    private func updateAnchor(
        _ anchor: ScrollAnchor, in snapshot: NSDiffableDataSourceSnapshot<Int, ChatRowID>
    ) -> (id: ChatRowID, distance: CGFloat)? {
        switch anchor {
        case .end:
            guard !isJumpAnimating, let last = snapshot.itemIdentifiers.last else { return nil }
            return (last, -CGFloat(1 << 30))
        case .rows(let rows):
            guard let row = rows.first(where: { $0.0 != .olderHistory && snapshot.indexOfItem($0.0) != nil })
            else { return nil }
            return (row.0, row.1 + collectionView.adjustedContentInset.top)
        }
    }

    private func restore(_ anchor: ScrollAnchor) {
        switch anchor {
        case .end:
            pinToEnd()
        case .rows(var rows):
            // Earlier history loads in under the Load Earlier row, which
            // stays first: holding it still would put the reader at the top
            // of what loaded, which asks for the next page at once. With
            // nothing loaded under it, it holds still, so a row that grew
            // (a failure and its Retry) stays in view.
            if rows.first?.0 == .olderHistory {
                let rowIndex = layout.index(of: .olderHistory)
                let nextIndex = rows.count > 1 ? layout.index(of: rows[1].0) : nil
                if rowIndex == nil || nextIndex == nil || nextIndex != rowIndex.map({ $0 + 1 }) {
                    rows.removeFirst()
                }
            }
            // A row a fold took away puts its header where it was, or at
            // the top when the row started above it.
            let candidates = rows + rows.compactMap { id, offset in owners[id].map { ($0, max(offset, 0)) } }
            for (id, offset) in candidates {
                guard let index = layout.index(of: id) else { continue }
                let visibleTop = layout.geometry.minY(at: index) - offset
                let target = visibleTop - collectionView.adjustedContentInset.top
                collectionView.contentOffset.y = min(
                    max(target, collectionView.minOffsetY), collectionView.maxOffsetY)
                return
            }
            pinToEnd()
        }
    }

    private func pinToEnd() {
        let end = collectionView.maxOffsetY
        if abs(collectionView.contentOffset.y - end) > 0.25 {
            collectionView.contentOffset.y = end
        }
    }

    /// Places `contentOffset.y` at the layout's estimated bottom before UIKit
    /// materializes cells at `minOffsetY`, avoiding a double-end cell
    /// measurement pass on cold open and `Terminal -> Show Chat` mounts.
    private func prepositionToEstimatedEndIfNeeded() {
        let count = dataSource?.snapshot().numberOfItems ?? 0
        if needsInitialEndPreposition, latch.isFollowing, !isJumpAnimating,
            collectionView.bounds.width > 0, collectionView.bounds.height > 0, count > 0,
            bottomEdge != nil, collectionView.window != nil, chromeObstruction == nil
        {
            updateBottomObstruction()
        }
        if needsInitialEndPreposition, latch.isFollowing, !isJumpAnimating,
            collectionView.bounds.width > 0, collectionView.bounds.height > 0, count > 0
        {
            layout.prepare()
        }
        let decision = ChatInitialEndPrepositionPlan.decide(
            needsPreposition: needsInitialEndPreposition,
            isFollowing: latch.isFollowing,
            isJumpAnimating: isJumpAnimating,
            bounds: collectionView.bounds.size,
            itemCount: count,
            estimatedContentHeight: layout.collectionViewContentSize.height,
            minOffsetY: collectionView.minOffsetY,
            baseBottomInset: Self.contentInsets.bottom,
            bottomObstruction: bottomObstruction,
            collapseControlReserve: collapseControlReserve,
            jumpControlClearance: jumpControlClearance,
            currentJumpControlReserve: jumpControlReserve,
            artifactControlReserve: artifactControlReserve)
        switch decision {
        case .cancel:
            needsInitialEndPreposition = false
            return
        case .deferUntilSized:
            return
        case .apply(let nextJumpReserve, let bottomInset, _):
            needsInitialEndPreposition = false
            let wasUpdating = isUpdatingRows
            let hadScrolled = scrolledWhileUpdatingRows
            isUpdatingRows = true
            defer {
                isUpdatingRows = wasUpdating
                scrolledWhileUpdatingRows = hadScrolled
            }
            if let nextJumpReserve {
                jumpControlReserve = nextJumpReserve
                collectionView.contentInset.bottom = bottomInset
                collectionView.verticalScrollIndicatorInsets.bottom = bottomObstruction
                layout.prepare()
            }
            let size = layout.collectionViewContentSize
            if collectionView.contentSize != size {
                collectionView.contentSize = size
            }
            let end = max(
                collectionView.minOffsetY,
                size.height + collectionView.adjustedContentInset.bottom - collectionView.bounds.height)
            if abs(collectionView.contentOffset.y - end) > 0.25 {
                collectionView.contentOffset.y = end
            }
        }
    }

    /// Expands or folds a row, keeping its top edge where it is.
    func toggle(_ id: ChatRowID) {
        settleHeldStateForCommand()
        guard rowsByID[id]?.isExpandable == true else { return }
        if id.isHeader {
            toggleFold(id)
            return
        }
        disclose(id, expanding: !expanded.contains(id)) {
            if expanded.remove(id) == nil {
                expanded.insert(id)
            }
        }
    }

    /// Opens or closes one changed file's diff in a tool row, keeping the
    /// row's top edge where it is.
    func toggleFile(_ id: ChatRowID, path: String) {
        settleHeldStateForCommand()
        guard case .tool(let tool)? = rowsByID[id]?.content,
            tool.fileChanges?.files.contains(where: { $0.path == path }) == true
        else { return }
        disclose(id, expanding: expandedFiles[id]?.contains(path) != true) {
            var files = expandedFiles[id] ?? []
            if files.remove(path) == nil {
                files.insert(path)
            }
            expandedFiles[id] = files.isEmpty ? nil : files
        }
    }

    /// Whether a changed file's diff is open, for tests.
    func isFileExpanded(_ id: ChatRowID, path: String) -> Bool {
        expandedFiles[id]?.contains(path) == true
    }

    /// Applies a change to what a row shows open, reads what it now needs,
    /// and lays the row out again in place.
    private func disclose(_ id: ChatRowID, expanding: Bool, _ change: () -> Void) {
        guard let dataSource else { return }
        let anchor = beginDisclosure(id)
        change()
        lastDisclosure += 1
        disclosures[id] = lastDisclosure
        if wantsOutput(id, retrying: true) { requestOutput(id) }
        var snapshot = dataSource.snapshot()
        if snapshot.indexOfItem(id) != nil {
            snapshot.reconfigureItems([id])
        }
        UIView.performWithoutAnimation {
            dataSource.apply(snapshot, animatingDifferences: false)
            collectionView.layoutIfNeeded()
            restore(anchor)
        }
        finishDisclosure(expanding: expanding)
    }

    /// Whether a turn or group header is open, for tests.
    func isOpen(_ id: ChatRowID) -> Bool {
        openHeaders.contains(id)
    }

    /// Opens or closes a turn or group header. The rows it holds come and
    /// go below it, unanimated, and its top edge stays where it is even
    /// while the list follows: the reader asked to see what is under it.
    private func toggleFold(_ id: ChatRowID) {
        guard let dataSource else { return }
        let anchor = beginDisclosure(id)
        let expanding = !openHeaders.contains(id)
        if openHeaders.remove(id) == nil {
            openHeaders.insert(id)
        }
        let oldRows = rowsByID
        var snapshot = projectedSnapshot()
        snapshot.reconfigureItems(changedRows(since: oldRows, in: snapshot))
        UIView.performWithoutAnimation {
            dataSource.apply(snapshot, animatingDifferences: false)
            collectionView.layoutIfNeeded()
            restore(anchor)
        }
        finishDisclosure(expanding: expanding)
        // Rows expanded before their turn folded read output that arrived
        // while they were away.
        for revealed in revealedRows(since: oldRows, in: snapshot) where wantsOutput(revealed, retrying: false) {
            requestOutput(revealed)
        }
        // VoiceOver stays on the header rather than a cell that left.
        if let index = layout.index(of: id),
            let cell = collectionView.cellForItem(at: IndexPath(item: index, section: 0))
        {
            UIAccessibility.post(notification: .layoutChanged, argument: cell)
        }
    }

    private func settleHeldStateForCommand() {
        if latch.isUserScrolling, !collectionView.isTracking {
            latch.userScrollEnded(isAtEnd: false)
        }
        flushHeldStateForCommand()
    }

    private func beginDisclosure(_ id: ChatRowID) -> ScrollAnchor {
        settleHeldStateForCommand()
        let anchor = ScrollAnchor.rows([(id, rowTop(id))])
        disclosureAnchor = id
        activeMessageJumpTarget = nil
        isTopJumpAnimating = false
        layout.holdTopPadding()
        // Stop before UIKit measures anything. Otherwise the collection's
        // layout pass can pin to the old end before the anchor is restored.
        isJumpAnimating = false
        latch.disclosureSettled(isAtEnd: false)
        collectionView.setContentOffset(collectionView.contentOffset, animated: false)
        noteFollowing()
        return anchor
    }

    private func finishDisclosure(expanding: Bool) {
        // Even a short loading row can grow after output arrives. Expanding
        // keeps its top fixed; collapsing may naturally return to latest.
        if !expanding, isAtEnd {
            disclosureAnchor = nil
            latch.disclosureSettled(isAtEnd: true)
        }
        noteFollowing()
        noteCollapseAvailability()
        notePreviousMessageAvailability()
        if expanding {
            wantsEndClearOfCollapseControl = true
            collectionView.setNeedsLayout()
        }
    }

    private func retryOutput(_ id: ChatRowID) {
        if wantsOutput(id, retrying: true) { requestOutput(id) }
    }

    /// Shows a changed file's whole diff, as far as the row holds it.
    private func showFile(_ id: ChatRowID, path: String) {
        guard case .tool(let tool)? = rowsByID[id]?.content, let changes = tool.fileChanges,
            let file = changes.files.first(where: { $0.path == path })
        else { return }
        ChatFileDiffPresenter.present(file, path: changes.displayPath(of: file), from: collectionView)
    }

    /// Whether a tool row should read its output again: what is open needs
    /// more than the row holds (output text cut short or never read, or a
    /// diff's lines), and no read has answered. Only a tap tries a failed
    /// read again.
    private func wantsOutput(_ id: ChatRowID, retrying: Bool) -> Bool {
        guard case .tool(let tool)? = rowsByID[id]?.content, tool.output != nil else { return false }
        let isExpanded = expanded.contains(id)
        let openFiles = expandedFiles[id] ?? []
        let wantsText = isExpanded && tool.previewIsIncomplete
        let wantsDiff = tool.fileChanges?.files.contains { file in
            !file.isComplete && (tool.showsDiffAsOutput ? isExpanded : openFiles.contains(file.path))
        } ?? false
        guard wantsText || wantsDiff else { return false }
        switch tool.outputRead {
        case nil: return true
        case .failed?: return retrying
        case .loading?, .read?, .unavailable?: return false
        }
    }

    private func requestOutput(_ id: ChatRowID) {
        guard case .entry(let entryID) = id else { return }
        actions.loadOutput(entryID)
    }

    /// A row's top edge relative to the visible top.
    private func rowTop(_ id: ChatRowID) -> CGFloat {
        guard let index = layout.index(of: id) else { return 0 }
        let visibleTop = collectionView.contentOffset.y + collectionView.adjustedContentInset.top
        return layout.geometry.minY(at: index) - visibleTop
    }

    private func reportFirstLayoutIfReady() {
        guard !hasReportedFirstLayout, applied?.isReady == true,
            collectionView.bounds.width > 0, collectionView.bounds.height > 0
        else { return }
        hasReportedFirstLayout = true
        // Applies run inside SwiftUI updates, which must not change state.
        Task { @MainActor [weak self] in
            self?.actions.firstPositionedLayout()
        }
    }

    private var isAtEnd: Bool {
        ChatFollowLatch.isAtEnd(offset: collectionView.contentOffset.y, maxOffset: collectionView.maxOffsetY)
    }

    /// A drag or its bounce holding the list past its end. UIKit moves the
    /// offset itself then, and any change to it throws the rows out, so the
    /// timeline holds its rows and their heights until the list is back
    /// within its bounds.
    private var isHeldPastEnd: Bool {
        latch.isUserScrolling && collectionView.contentOffset.y > collectionView.maxOffsetY + 0.5
    }

    /// A drag or its bounce holding the list past its start: a pull for
    /// earlier history, and the bounce after it. Rows wait as they do past
    /// the end. No row is above the reader's there, so no height waits.
    private var isHeldPastStart: Bool {
        latch.isUserScrolling && collectionView.contentOffset.y < collectionView.minOffsetY - 0.5
    }

    /// True while a user drag or momentum deceleration is in progress within
    /// bounds (unless holding `↑` to load earlier history).
    private var isHoldingUpdatesForUserScroll: Bool {
        ChatFollowLatch.shouldHoldUpdate(
            isHeldPastEnd: false,
            isHeldPastStart: false,
            sameGeneration: true,
            isHoldingTopJump: isHoldingTopJump,
            isUserScrolling: latch.isUserScrolling,
            isTracking: collectionView.isTracking,
            isDecelerating: collectionView.isDecelerating)
    }

    /// Catches up on what the list held while it was past its start or end,
    /// or while the user was actively dragging or coasting.
    private func releaseHoldIfBack() {
        guard !isHeldPastEnd, !isHeldPastStart else { return }
        layout.applyHeldHeights()
        guard !isHoldingUpdatesForUserScroll else { return }
        if let state = heldState {
            heldState = nil
            apply(state)
        }
    }

    private func flushHeldStateForCommand() {
        guard !isHeldPastEnd, !isHeldPastStart else { return }
        layout.applyHeldHeights()
        guard !collectionView.isTracking, !collectionView.isDecelerating,
            let state = heldState
        else { return }
        heldState = nil
        apply(state)
    }

    /// Reported on the next turn: the change often happens inside a
    /// SwiftUI update, which must not mutate state.
    private func noteFollowing() {
        let following = latch.isFollowing
        if following { layout.releaseTopPadding() }
        guard following != reportedFollowing else { return }
        reportedFollowing = following
        Task { @MainActor [weak self] in
            self?.actions.followingChanged(following)
        }
    }

    private func noteCollapseAvailability() {
        let available = canCollapseTrajectory
        guard available != reportedCanCollapse else { return }
        reportedCanCollapse = available
        reserveCollapseControlRoom()
        Task { @MainActor [weak self] in
            guard let self, reportedCanCollapse == available else { return }
            actions.collapseAvailabilityChanged(available)
        }
    }

    private func notePinnedPrompt() {
        let row = pinnedPromptRow
        let key = row.map { PinnedPromptKey(id: $0.id, revision: $0.revision) }
        guard key != reportedPinnedPrompt else { return }
        reportedPinnedPrompt = key
        Task { @MainActor [weak self] in
            guard let self, reportedPinnedPrompt == key else { return }
            actions.pinnedPromptChanged(row)
        }
    }

    private func notePreviousMessageAvailability() {
        notePinnedPrompt()
        reserveJumpControlRoom()
        let available = canJumpToPreviousUserMessage
        guard available != reportedCanJumpPrevious else { return }
        reportedCanJumpPrevious = available
        Task { @MainActor [weak self] in
            guard let self, reportedCanJumpPrevious == available else { return }
            actions.previousMessageAvailabilityChanged(available)
        }
    }

    // MARK: Scrolling

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        cancelTopJumpHoldLoad()
        disclosureAnchor = nil
        isJumpAnimating = false
        isTopJumpAnimating = false
        activeMessageJumpTarget = nil
        isPulling = true
        isPullArmed = false
        olderPull.phase = .idle
        latch.userScrollBegan()
        noteFollowing()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if isUpdatingRows {
            scrolledWhileUpdatingRows = true
            return
        }
        let span = PerfTrace.begin("chat.scroll.did-scroll")
        defer { PerfTrace.end(span) }
        if disclosureAnchor == nil { latch.scrolled(isAtEnd: isAtEnd) }
        noteFollowing()
        releaseHoldIfBack()
        notePull()
        requestOlderIfShort()
        noteCollapseAvailability()
        notePreviousMessageAvailability()
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        isPulling = false
        if isPullArmed {
            isPullArmed = false
            olderPull.phase = .requested
            olderRequestHasShown = false
            actions.loadOlder()
        }
        guard !decelerate else { return }
        latch.userScrollEnded(isAtEnd: disclosureAnchor == nil && isAtEnd)
        noteFollowing()
        releaseHoldIfBack()
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        // A finger that catches the momentum or the bounce stops it here,
        // past the end as often as not; the list rests where it was caught,
        // and following there would pin it to the end under the finger.
        latch.userScrollEnded(isAtEnd: disclosureAnchor == nil && isAtEnd && !scrollView.isTracking)
        noteFollowing()
        releaseHoldIfBack()
    }

    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
        guard scrollView.contentOffset.y > collectionView.minOffsetY + 0.5 else { return false }
        cancelTopJumpHoldLoad()
        disclosureAnchor = nil
        isJumpAnimating = false
        isTopJumpAnimating = false
        activeMessageJumpTarget = nil
        latch.userScrollBegan()
        noteFollowing()
        return true
    }

    func scrollViewDidScrollToTop(_ scrollView: UIScrollView) {
        latch.userScrollEnded(isAtEnd: disclosureAnchor == nil && isAtEnd)
        noteFollowing()
        releaseHoldIfBack()
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        if isTopJumpAnimating {
            isTopJumpAnimating = false
            settleTopJump()
            return
        }
        if let target = activeMessageJumpTarget {
            activeMessageJumpTarget = nil
            settleMessageJump(to: target)
            return
        }
        guard isJumpAnimating else { return }
        isJumpAnimating = false
        pinToEnd()
        latch.scrolled(isAtEnd: isAtEnd)
        noteFollowing()
        notePreviousMessageAvailability()
    }

    /// Pulling the list past its top by `pullToLoadDistance` arms a request
    /// for earlier history, with a tap of feedback; lifting the finger then
    /// makes it, as Load Earlier Messages or Retry does, unless the finger
    /// pushed back inside that distance first. Reaching the top alone loads
    /// nothing, so a scroll that bounces there can't by accident.
    private func notePull() {
        let pulled = collectionView.minOffsetY - collectionView.contentOffset.y
        switch rowsByID[.olderHistory]?.content {
        case .olderHistory(.available)?, .olderHistory(.failed)?: break
        default: return
        }
        // A pull let go short of loading keeps its hint until it bounces back.
        if !isPulling {
            if olderPull.phase == .pulling, pulled <= 0 { olderPull.phase = .idle }
            return
        }
        if pulled >= Self.pullToLoadDistance {
            guard !isPullArmed else { return }
            isPullArmed = true
            olderPull.phase = .armed
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        } else {
            isPullArmed = false
            olderPull.phase = pulled > 0 ? .pulling : .idle
        }
    }

    /// Rows that do not fill the screen leave it partly empty, so earlier
    /// history loads by itself, without a pull.
    private func requestOlderIfShort() {
        guard case .olderHistory(.available)? = rowsByID[.olderHistory]?.content else {
            requestedOlderAtRowCount = nil
            return
        }
        // Built rows, so opening or closing a fold does not ask again.
        let count = allRows.count
        guard requestedOlderAtRowCount != count, layout.geometry.contentHeight < layout.geometry.visibleHeight
        else { return }
        requestedOlderAtRowCount = count
        // An apply's offset restore scrolls too, inside a SwiftUI update.
        Task { @MainActor [weak self] in
            self?.actions.loadOlderAutomatically()
        }
    }

    // MARK: Cells

    func collectionView(
        _ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath
    ) {
        guard let liveTurnSlide else { return }
        let running = collectionView.visibleCells.lazy
            .compactMap { $0.layer.animation(forKey: Self.liveTurnSlideKey) }
            .first { $0.beginTime > 0 }
        cell.layer.add(running ?? liveTurnSlide, forKey: Self.liveTurnSlideKey)
    }

    /// UIKit keeps the cell of a row the list dropped, hidden, for reuse,
    /// with the row still in it, and the automation tree UI tests read
    /// still lists it: a refused Send's "Sending…" stayed there under
    /// Waiting for Conversation until the next Send (live). Such a cell lets
    /// its row go. One that only scrolled away keeps it, since UIKit may
    /// show it again without configuring it.
    func collectionView(
        _ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt indexPath: IndexPath
    ) {
        guard let cell = cell as? ChatHostingCell, let id = cell.rowID else { return }
        if let selection = textSelection, selection.rowID == id {
            Task { @MainActor [weak self, weak selection] in
                guard let self, let selection, self.textSelection === selection,
                    !self.collectionView.indexPathsForVisibleItems.contains(where: {
                        self.dataSource?.itemIdentifier(for: $0) == id
                    })
                else { return }
                self.endTextSelection()
            }
        }
        guard dataSource?.indexPath(for: id) == nil else { return }
        cell.rowID = nil
        cell.contentConfiguration = nil
    }

    // MARK: Menus

    func collectionView(
        _ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard indexPaths.count == 1, let indexPath = indexPaths.first,
            let id = dataSource?.itemIdentifier(for: indexPath), let row = rowsByID[id], !row.selectsTextInPlace,
            let text = row.copyText
        else { return nil }
        let path = row.imagePath
        let loader = actions.loadImage
        let thumbnail = path.flatMap { actions.thumbnails?.image(of: $0) }
        let preview: UIContextMenuContentPreviewProvider? = path.map { path in
            { ChatImagePreviewController(path: path, placeholder: thumbnail, loadImage: loader) }
        }
        return UIContextMenuConfiguration(identifier: path as NSString?, previewProvider: preview) { [weak self] _ in
            var items: [UIMenuElement] = []
            if let path {
                items.append(UIAction(title: String(localized: "Preview Image"), image: UIImage(systemName: "photo")) { [weak self] _ in
                    self?.previewImage(path, thumbnail: thumbnail)
                })
            }
            items += [
                UIAction(title: String(localized: "Copy"), image: UIImage(systemName: "doc.on.doc")) { _ in
                    UIPasteboard.general.string = text
                },
                UIAction(title: String(localized: "Select Text"), image: UIImage(systemName: "selection.pin.in.out")) { _ in
                    self?.selectText(text)
                },
            ]
            return UIMenu(children: items)
        }
    }

    func collectionView(
        _ collectionView: UICollectionView, willDisplayContextMenu configuration: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?
    ) {
        endTextSelection()
    }

    private func messageMenuItems(for id: ChatRowID) -> [UIMenuElement] {
        guard let row = rowsByID[id], let text = row.copyText else { return [] }
        var items: [UIMenuElement] = [
            UIAction(title: String(localized: "Copy Message"), image: UIImage(systemName: "doc.on.doc")) { _ in
                UIPasteboard.general.string = text
            }
        ]
        let named = row.messageImages
        let previews = named.map { item in
            let isVideo = item.mediaKind == .video
            let singleTitle =
                isVideo ? String(localized: "Preview Video") : String(localized: "Preview Image")
            return UIAction(
                title: named.count == 1
                    ? singleTitle
                    : (item.title ?? RemoteHostPath.lastComponent(of: item.path)),
                image: UIImage(systemName: isVideo ? "film" : "photo")
            ) { [weak self] _ in
                self?.endTextSelection()
                self?.previewImage(
                    item.path, title: item.title,
                    thumbnail: isVideo ? nil : self?.actions.thumbnails?.image(of: item.path))
            }
        }
        if previews.count == 1 {
            items += previews
        } else if !previews.isEmpty {
            let allVideos = named.allSatisfy { $0.mediaKind == .video }
            let allImages = named.allSatisfy { $0.mediaKind == .image }
            let menuTitle =
                allVideos
                ? String(localized: "Preview Video")
                : allImages
                ? String(localized: "Preview Image")
                : String(localized: "Preview Media")
            let menuSymbol = allVideos ? "film" : "photo"
            items.append(UIMenu(title: menuTitle, image: UIImage(systemName: menuSymbol), children: previews))
        }
        return items
    }

    @objc private func pressText(_ press: UILongPressGestureRecognizer) {
        guard press.state == .began else { return }
        let point = press.location(in: collectionView)
        guard let indexPath = collectionView.indexPathForItem(at: point),
            let id = dataSource?.itemIdentifier(for: indexPath), rowsByID[id]?.selectsTextInPlace == true,
            let cell = collectionView.cellForItem(at: indexPath)
        else { return }
        beginTextSelection(id, at: collectionView.convert(point, to: cell))
    }

    @objc private func dismissTextSelection(_ tap: UITapGestureRecognizer) {
        guard tap.state == .ended else { return }
        endTextSelection()
    }

    private func beginTextSelection(_ id: ChatRowID, at point: CGPoint) {
        endTextSelection()
        let selection = ChatTextSelection(rowID: id, pressPoint: point)
        selection.messageMenuItems = { [weak self] in self?.messageMenuItems(for: id) ?? [] }
        selection.ended = { [weak self, weak selection] in
            Task { @MainActor [weak self, weak selection] in
                guard let self, let selection, self.textSelection === selection else { return }
                self.endTextSelection()
            }
        }
        textSelection = selection
        relayoutSelectedRow(id)
    }

    private func endTextSelection() {
        guard let selection = textSelection else { return }
        textSelection = nil
        selection.finish()
        relayoutSelectedRow(selection.rowID)
    }

    private func relayoutSelectedRow(_ id: ChatRowID) {
        guard let dataSource, dataSource.indexPath(for: id) != nil else { return }
        lastDisclosure += 1
        disclosures[id] = lastDisclosure
        let anchor = captureAnchor()
        var snapshot = dataSource.snapshot()
        snapshot.reconfigureItems([id])
        UIView.performWithoutAnimation {
            dataSource.apply(snapshot, animatingDifferences: false)
            collectionView.layoutIfNeeded()
            restore(anchor)
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        willPerformPreviewActionForMenuWith configuration: UIContextMenuConfiguration,
        animator: any UIContextMenuInteractionCommitAnimating
    ) {
        guard let preview = animator.previewViewController as? ChatImagePreviewController else { return }
        animator.addCompletion { [weak self] in
            guard let self else { return }
            preview.present(from: self)
        }
    }

    private func selectText(_ text: String) {
        TerminalTextSelectionPresenter.present(
            text: text, font: .preferredFont(forTextStyle: .body, compatibleWith: collectionView.traitCollection),
            adjustsFontForContentSizeCategory: true,
            accessibilityIdentifier: "chat.text-selection", from: collectionView)
    }
}

/// Pins its content to the end on every layout while the timeline follows,
/// which covers appends, rows growing, inset and keyboard changes and
/// rotation in one place.
final class ChatCollectionView: UICollectionView {
    var prepareInitialPinIfNeeded: () -> Void = {}
    var shouldPin: () -> Bool = { false }

    var minOffsetY: CGFloat { -adjustedContentInset.top }

    var maxOffsetY: CGFloat {
        max(minOffsetY, contentSize.height + adjustedContentInset.bottom - bounds.height)
    }

    override func layoutSubviews() {
        prepareInitialPinIfNeeded()
        super.layoutSubviews()
        guard shouldPin() else { return }
        let end = maxOffsetY
        if abs(contentOffset.y - end) > 0.25 {
            contentOffset.y = end
        }
    }
}

/// Measures its hosted row at the width the layout gives it.
final class ChatHostingCell: UICollectionViewCell {
    /// The row the cell was last configured with.
    var rowID: ChatRowID?

    /// A hosted row pads itself by the safe area it overlaps, which for a
    /// row scrolling under the status bar or home indicator changes with
    /// every position, and so would its measured height. Rows only keep the
    /// sides, which are the same for all of them.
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
        let span = PerfTrace.begin("chat.cell.measure")
        defer { PerfTrace.end(span) }
        let size = contentView.systemLayoutSizeFitting(
            CGSize(width: layoutAttributes.size.width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 2
        fitted.size.height = (size.height * scale).rounded(.up) / scale
        return fitted
    }
}

extension ChatTimelineController: UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === selectionPress {
            if textSelection?.contains(gestureRecognizer.location(in: collectionView), in: collectionView) == true {
                return false
            }
            guard let indexPath = collectionView.indexPathForItem(at: gestureRecognizer.location(in: collectionView)),
                let id = dataSource?.itemIdentifier(for: indexPath)
            else { return false }
            return rowsByID[id]?.selectsTextInPlace == true
        }
        if gestureRecognizer === selectionDismissal {
            guard let textSelection else { return false }
            return !textSelection.contains(gestureRecognizer.location(in: collectionView), in: collectionView)
        }
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        gestureRecognizer === selectionPress || gestureRecognizer === selectionDismissal
    }
}
