import SwiftUI
import HeelerCore
import HeelerDomain

/// A Checkout's uncommitted files, pushed over Agent detail, with each
/// file's diff pushed over them in turn. Thin: the store owns reads and
/// states, and the document model owns every string, so nothing here knows
/// git.
struct ChangesView: View {
    let store: ChangesStore

    var body: some View {
        ChangesScreen(store: store)
    }
}

private struct ChangesScreen: View {
    let store: ChangesStore
    /// A pull shows the system's own indicator; the bar's is for the rest.
    @State private var isPulling = false
    @State private var segment: ChangesSegment = .changes
    @State private var historyShown = false
    /// Try Again's read. Like the first read's `.task`, it ends when Changes
    /// leave the screen rather than running on for a store nobody shows.
    @State private var retry: Task<Void, Never>?
    @Environment(\.changesScreenPresence) private var presence

    var body: some View {
        content
            // A read resolving another Checkout replaces the whole view,
            // scroll position included; a refresh of the same one keeps it.
            .id(store.checkout)
            .navigationDestination(item: diffRoute) { route in
                FileDiffView(store: route.store)
                    .environment(\.changesReferenceActions, ChangesReferenceActions(store: store))
                    .navigationTitle(route.store.file.displayPath)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .principal) {
                            FileDiffTitle(path: route.store.file.displayPath)
                        }
                    }
                    .toolbar(.visible, for: .navigationBar)
                    // The list follows the Agent's status while its diff
                    // covers it, as one screen.
                    .task { await store.followAgentStatus() }
                    .modifier(ChangesScreenAppearance(presence: presence))
                    .wearsTheme(presence?.fileDiffTheme ?? .system)
            }
            .navigationDestination(item: commitRoute) { route in
                CommitDetailView(store: route.store, changes: store)
                    .task { await store.followAgentStatus() }
                    .modifier(ChangesScreenAppearance(presence: presence))
            }
            .task { await store.appear() }
            .task { await store.followAgentStatus() }
            .onDisappear { retry?.cancel() }
            .modifier(ChangesScreenAppearance(presence: presence))
            .navigationTitle("Changes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if store.checkout != nil {
                    ToolbarItem(placement: .principal) {
                        Picker("Show", selection: $segment) {
                            Text("Changes").tag(ChangesSegment.changes)
                            Text("History").tag(ChangesSegment.history)
                        }
                        .pickerStyle(.segmented)
                        .fixedSize()
                    }
                }
                if store.isRefreshing, !isPulling {
                    ToolbarItem(placement: .topBarTrailing) {
                        ProgressView()
                            .accessibilityLabel("Refreshing Changes")
                    }
                }
            }
            .toolbar(.visible, for: .navigationBar)
            .onChange(of: segment) { _, segment in
                guard segment == .history else { return }
                historyShown = true
                store.history.activate()
            }
    }

    private var showsHistory: Bool {
        guard segment == .history, case .loaded = store.phase else { return false }
        return true
    }

    private var content: some View {
        ZStack {
            list
                .opacity(showsHistory ? 0 : 1)
                .allowsHitTesting(!showsHistory)
                .accessibilityHidden(showsHistory)
            if historyShown, case .loaded(let changes) = store.phase {
                CommitHistoryList(
                    store: store, changes: changes, isPulling: $isPulling,
                    openLatestCommit: { openLatestCommit(changes) })
                    .opacity(showsHistory ? 1 : 0)
                    .allowsHitTesting(showsHistory)
                    .accessibilityHidden(!showsHistory)
            }
        }
    }

    private var commitRoute: Binding<ChangesRoute<CommitDetailStore>?> {
        Binding(
            get: { store.history.opened.map(ChangesRoute.init) },
            set: { if $0 == nil { store.history.closeOpened() } })
    }

    private func openLatestCommit(_ changes: CheckoutChanges) {
        store.history.openLatest(of: changes)
    }

    /// The system's Back from a diff closes it.
    private var diffRoute: Binding<ChangesRoute<FileDiffStore>?> {
        Binding(
            get: { store.fileDiff.current.map(ChangesRoute.init) },
            set: { if $0 == nil { store.closeDiff() } })
    }

    private var list: some View {
        List {
            if case .loaded(let changes) = store.phase {
                if store.timedOutKeepingContent {
                    Section {
                        ChangesTimeoutNotice()
                    }
                }
                Section {
                    ChangesHeader(
                        changes: changes, freshness: store.freshness,
                        openLatestCommit: { openLatestCommit(changes) })
                }
                if changes.isClean {
                    Section {
                        Text(ChangesStore.cleanMessage)
                            .foregroundStyle(.secondary)
                        if !changes.head.isUnborn {
                            Button("Show History") { segment = .history }
                        }
                    }
                } else {
                    ForEach(changes.listedSections) { @Sendable section in
                        Section {
                            ForEach(section.files) { @Sendable file in
                                MainActorContent { fileRow(file) }
                            }
                        } header: {
                            ChangesSectionHeader(section: section)
                        }
                    }
                }
                if changes.listLimitNotice != nil || changes.isMetadataTruncated {
                    Section {
                        ChangesLimitNotice(changes: changes)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        // The groups read as one list, as Source Control's do.
        .listSectionSpacing(.compact)
        // One ground for every state, so the first read lands without a flash.
        .scrollContentBackground(.hidden)
        .background(Color(uiColor: .systemGroupedBackground))
        .refreshable {
            isPulling = true
            defer { isPulling = false }
            await store.refresh()
        }
        .overlay { stateOverlay }
    }

    @ViewBuilder
    private func fileRow(_ file: ChangedFile) -> some View {
        if file.isUntrackedDirectory {
            ChangesUntrackedDirectoryRows(directory: file, store: store)
        } else {
            Button { store.openDiff(file) } label: {
                ChangesFileRow(file: file)
            }
            .buttonStyle(.plain)
            .changedFileReferenceMenu(file, store: store)
        }
    }

    @ViewBuilder
    private var stateOverlay: some View {
        if store.phase == .loading {
            ProgressView("Reading Changes…")
        } else if let failure = store.phase.failure {
            ChangesFailureState(
                title: failure.title, message: failure.message, symbol: failure.symbol
            ) {
                tryAgain
            }
        }
    }

    private var tryAgain: some View {
        Button("Try Again") {
            retry = Task { await store.refresh() }
        }
        .disabled(store.isRefreshing)
    }
}

enum ChangesSegment: Hashable {
    case changes
    case history
}

/// The Checkout by name, with its line totals, its branch and how far it
/// has moved from its upstream, and the latest commit, in three lines; the
/// groups below count the files. One VoiceOver element whose summary names
/// the Checkout, its path included, and never an Agent.
struct ChangesHeader: View {
    let changes: CheckoutChanges
    let freshness: ChangesFreshness?
    var openLatestCommit: (() -> Void)? = nil
    @Environment(\.locale) private var locale

    var body: some View {
        // The latest commit's age is relative, so it moves on by itself.
        TimelineView(.periodic(from: .now, by: 60)) { context in
            VStack(alignment: .leading, spacing: 6) {
                // The totals move under the name rather than cut it short.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        name
                        Spacer(minLength: 8)
                        if !changes.isClean { totals }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        name
                        if !changes.isClean { totals }
                    }
                }
                ChangesBranchRow(head: changes.head)
                if let latest = changes.head.latestCommit {
                    if let openLatestCommit, changes.head.commit != nil {
                        Button(action: openLatestCommit) {
                            latestCommitLine(latest, now: context.date, opens: true)
                        }
                        .buttonStyle(.plain)
                    } else {
                        latestCommitLine(latest, now: context.date, opens: false)
                    }
                }
                if changes.head.isUnborn {
                    Text("No commits yet")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                if let freshness {
                    Text(freshness.text(relativeTo: context.date, locale: locale))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 2)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
                [
                    changes.accessibilitySummary(relativeTo: context.date, locale: locale),
                    freshness?.accessibilitySummary(relativeTo: context.date, locale: locale),
                ].compactMap { $0 }.joinedAsSentences())
            .accessibilityActions {
                if let openLatestCommit, changes.head.commit != nil, changes.head.latestCommit != nil {
                    Button("Open Latest Commit", action: openLatestCommit)
                }
            }
        }
    }

    private func latestCommitLine(_ latest: LatestCommit, now: Date, opens: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            ChangesHeaderIcon(systemName: "smallcircle.circle")
            Text(latest.subject)
                .lineLimit(1)
            Text(verbatim: "· " + latest.age(relativeTo: now, locale: locale))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
            if opens {
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .font(.subheadline)
        .contentShape(.rect)
    }

    private var name: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: changes.checkout.name)
                .font(.headline)
                .lineLimit(2)
                .truncationMode(.middle)
            if changes.checkout.isLinkedWorktree {
                Text("Worktree")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(.quaternary))
                    .fixedSize()
            }
        }
    }

    /// The line totals, a side with no lines left out as in the rows;
    /// "At least" when git could not count every file. Nothing when git
    /// produced no line counts or no line changed. At the rows' size, so
    /// they stay quieter than the name beside them.
    @ViewBuilder
    private var totals: some View {
        let totals = changes.totals
        if totals.linesAreAvailable {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if !totals.linesAreComplete, totals.added + totals.removed > 0 {
                    Text("At least")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ChangesLineCounts(
                    counts: .lines(added: totals.added, removed: totals.removed),
                    font: .footnote.weight(.medium))
            }
            .fixedSize()
        }
    }
}

/// A group's title and how many of the listed files it holds.
private struct ChangesSectionHeader: View {
    let section: ChangesFileSection

    var body: some View {
        HStack {
            Text(section.group.title)
                .textCase(.uppercase)
            Spacer()
            Text(section.files.count.formatted())
                .monospacedDigit()
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(section.group.title)
        .accessibilityValue(fileCount)
        .accessibilityAddTraits(.isHeader)
    }

    private var fileCount: String {
        let count = section.files.count.formatted()
        return section.files.count == 1
            ? String(localized: "\(count) file")
            : String(localized: "\(count) files")
    }
}

/// One file, as VS Code lists it: its name with its directory beside it,
/// then its line counts and its change letter, on one line; at
/// accessibility sizes the directory moves beneath. A partly staged file
/// carries a half-filled circle. VoiceOver reads its path, kind, staging,
/// and counts.
struct ChangesFileRow: View {
    let file: ChangedFile
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .caption) private var detailMinimumWidth: CGFloat = 60

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 1) {
                        name
                        detail
                    }
                    .fixedSize(horizontal: false, vertical: true)
                } else if file.rowDetail != nil {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            name
                                .layoutPriority(1)
                            detail
                                .frame(idealWidth: detailMinimumWidth, alignment: .leading)
                        }
                        name
                    }
                } else {
                    name
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if file.kind != .untracked, let lineCounts = file.lineCounts {
                ChangesLineCounts(counts: lineCounts, font: .footnote.weight(.medium))
            }
            Text(verbatim: file.kind.symbol)
                .font(.subheadline.monospaced().weight(.bold))
                .foregroundStyle(Color(uiColor: ChangeKindPalette.color(for: file.kind)))
                .frame(minWidth: 16)
        }
        // A plain button takes taps only where its label draws; the whole
        // row is the target, its blank middle included.
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(file.rowAccessibilityLabel)
    }

    private var name: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(verbatim: file.fileName)
                .font(.callout)
                .strikethrough(file.kind == .deleted, color: .secondary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .truncationMode(.middle)
            if file.isPartlyStaged {
                Image(systemName: "circle.lefthalf.filled")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let detail = file.rowDetail {
            // The end of a directory names it best, so it keeps that end;
            // a rename leads with its source and keeps that instead.
            Text(verbatim: detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .truncationMode(file.originalPath == nil ? .head : .tail)
        }
    }
}

/// A pushed Changes screen's store, the same screen while the store is.
struct ChangesRoute<Store: AnyObject>: Hashable {
    let store: Store

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.store === rhs.store }

    func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(store))
    }
}

/// Told when a Changes screen, the list or a diff, comes or goes, so the
/// screen that pushed them knows whether any is on show.
@MainActor
final class ChangesScreenPresence {
    /// What an open file diff wears; Chat sets its own theme, other ways in
    /// leave the system's.
    let fileDiffTheme: ThemeColors?
    fileprivate(set) var appeared: @MainActor () -> Void
    fileprivate(set) var disappeared: @MainActor () -> Void

    fileprivate init(
        fileDiffTheme: ThemeColors?,
        appeared: @escaping @MainActor () -> Void,
        disappeared: @escaping @MainActor () -> Void
    ) {
        self.fileDiffTheme = fileDiffTheme
        self.appeared = appeared
        self.disappeared = disappeared
    }
}

@MainActor
final class ChangesScreenPresenceHolder {
    private var held: ChangesScreenPresence?

    func presence(
        fileDiffTheme: ThemeColors?,
        appeared: @escaping @MainActor () -> Void,
        disappeared: @escaping @MainActor () -> Void
    ) -> ChangesScreenPresence {
        if let held, held.fileDiffTheme == fileDiffTheme {
            held.appeared = appeared
            held.disappeared = disappeared
            return held
        }
        let made = ChangesScreenPresence(
            fileDiffTheme: fileDiffTheme, appeared: appeared, disappeared: disappeared)
        held = made
        return made
    }
}

extension EnvironmentValues {
    @Entry var changesScreenPresence: ChangesScreenPresence? = nil
}

struct ChangesScreenAppearance: ViewModifier {
    let presence: ChangesScreenPresence?

    func body(content: Content) -> some View {
        content
            .onAppear { presence?.appeared() }
            .onDisappear { presence?.disappeared() }
    }
}

/// An open diff's title: the file's name, with its directory beneath.
struct FileDiffTitle: View {
    let path: String

    var body: some View {
        let slash = path.lastIndex(of: "/")
        let name = slash.map { String(path[path.index(after: $0)...]) } ?? path
        let directory = slash.map { String(path[..<$0]) } ?? ""
        VStack(spacing: 1) {
            Text(verbatim: name)
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)
            if !directory.isEmpty {
                Text(verbatim: directory)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(path)
        .accessibilityAddTraits(.isHeader)
    }
}
