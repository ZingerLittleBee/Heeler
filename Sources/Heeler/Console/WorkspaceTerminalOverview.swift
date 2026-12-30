import SwiftUI
import HeelerExtensionCore
import HeelerCore
import HeelerDomain

typealias TerminalScreenBatch = @MainActor @Sendable (
    [String], _ leading: Int, _ onLead: @escaping @MainActor @Sendable (String, ANSIScreen?) -> Void
) async -> [String: ANSIScreen]?

enum TerminalOverviewPick {
    case terminal(ConsoleTerminal)
    case newTerminal
}

struct HomeOverviewEntry: Identifiable, Equatable {
    let tab: ConsoleTab
    let visit: TerminalOverviewVisit

    var id: ConsoleTab { tab }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.tab == rhs.tab && lhs.visit === rhs.visit
    }
}

@MainActor
final class TerminalOverviewVisit {
    let previews = TerminalPreviewStore()
    private(set) var page: TerminalOverviewScope?
    private(set) var offsets: [TerminalOverviewScope: CGFloat] = [:]
    var liveOffsets: [TerminalOverviewScope: CGFloat] = [:]

    func leave(on page: TerminalOverviewScope) {
        self.page = page
        offsets = liveOffsets
    }
}

@MainActor
final class TerminalPreviewStore {
    enum Preview {
        case loading
        case screen(ANSIScreen)
        case unavailable
    }

    @MainActor
    @Observable
    final class Slot {
        var preview: Preview = .loading
    }

    private var slots: [String: Slot] = [:]
    private var appearedPaneIDs: [TerminalOverviewScope: Set<String>] = [:]
    private var shownPages: Set<TerminalOverviewScope> = []
    private var sleepTask: Task<Void, Never>?
    private var needsRefresh = false

    private static let normalConcurrentReads = 3
    private static let weakConcurrentReads = 1
    private static let normalRefreshInterval: Duration = .seconds(3)
    private static let weakRefreshInterval: Duration = .seconds(12)
    private static let weakLatencyThreshold: Duration = .milliseconds(150)
    private static let initialFallbackLimit = 8

    func slot(for paneID: String) -> Slot {
        if let existing = slots[paneID] { return existing }
        let created = Slot()
        slots[paneID] = created
        return created
    }

    func cardDidAppear(_ paneID: String, on page: TerminalOverviewScope) {
        appearedPaneIDs[page, default: []].insert(paneID)
        if shownPages.contains(page) { refreshNowIfLoading([paneID]) }
    }

    func cardDidDisappear(_ paneID: String, on page: TerminalOverviewScope) {
        appearedPaneIDs[page]?.remove(paneID)
    }

    func pageDidChangeVisibility(_ page: TerminalOverviewScope, isShown: Bool) {
        guard isShown else {
            shownPages.remove(page)
            return
        }
        guard shownPages.insert(page).inserted else { return }
        refreshNowIfLoading(appearedPaneIDs[page] ?? [])
    }

    private func refreshNowIfLoading(_ paneIDs: some Sequence<String>) {
        let isLoading = paneIDs.contains { paneID in
            if case .loading = slot(for: paneID).preview { return true }
            return false
        }
        guard isLoading else { return }
        needsRefresh = true
        sleepTask?.cancel()
    }

    func refresh(
        _ paneIDs: [String],
        read: @escaping @MainActor @Sendable (String) async throws -> ANSIScreen,
        localScreen: (@MainActor (String) -> ANSIScreen?)? = nil,
        readBatch: TerminalScreenBatch? = nil,
        hostLatency: (@MainActor () -> Duration?)? = nil,
        hostIDs: [String: Host.ID] = [:]
    ) async {
        while !Task.isCancelled {
            needsRefresh = false
            let isWeak = Self.isWeakLink(hostLatency?())
            await withTaskGroup(of: Void.self) { group in
                for targets in Dictionary(grouping: activeTargets(from: paneIDs), by: { hostIDs[$0] }).values {
                    group.addTask {
                        await self.readOnce(
                            targets,
                            read: read,
                            localScreen: localScreen,
                            readBatch: readBatch,
                            concurrentReads: isWeak ? Self.weakConcurrentReads : Self.normalConcurrentReads)
                    }
                }
            }
            guard !Task.isCancelled else { break }
            if needsRefresh {
                await Task.yield()
                continue
            }
            let interval = isWeak ? Self.weakRefreshInterval : Self.normalRefreshInterval
            let sleep = Task<Void, Never> { _ = try? await Task.sleep(for: interval) }
            sleepTask = sleep
            await withTaskCancellationHandler {
                await sleep.value
            } onCancel: {
                sleep.cancel()
            }
            if sleepTask == sleep { sleepTask = nil }
        }
    }

    private static func isWeakLink(_ latency: Duration?) -> Bool {
        guard let latency else { return false }
        return latency > weakLatencyThreshold
    }

    private func activeTargets(from paneIDs: [String]) -> [String] {
        guard !shownPages.isEmpty else {
            return Array(paneIDs.prefix(Self.initialFallbackLimit))
        }
        let visible = shownPages.reduce(into: Set<String>()) { $0.formUnion(appearedPaneIDs[$1] ?? []) }
        return paneIDs.filter { visible.contains($0) }
    }

    private func readOnce(
        _ paneIDs: [String],
        read: @escaping @MainActor @Sendable (String) async throws -> ANSIScreen,
        localScreen: (@MainActor (String) -> ANSIScreen?)?,
        readBatch: TerminalScreenBatch?,
        concurrentReads: Int
    ) async {
        var remotePaneIDs: [String] = []
        remotePaneIDs.reserveCapacity(paneIDs.count)
        for paneID in paneIDs {
            if let local = localScreen?(paneID) {
                record(local, for: paneID)
            } else {
                remotePaneIDs.append(paneID)
            }
        }
        guard !remotePaneIDs.isEmpty, !Task.isCancelled else { return }
        if remotePaneIDs.count > 1, let readBatch,
            let batched = await readBatch(
                remotePaneIDs, concurrentReads, { if !Task.isCancelled { self.record($1, for: $0) } })
        {
            guard !Task.isCancelled else { return }
            for paneID in remotePaneIDs {
                record(batched[paneID], for: paneID)
            }
            return
        }
        await withTaskGroup(of: (String, ANSIScreen?).self) { group in
            var remaining = remotePaneIDs.makeIterator()
            for _ in 0..<concurrentReads {
                guard let paneID = remaining.next() else { break }
                group.addTask { (paneID, try? await read(paneID)) }
            }
            while let (paneID, screen) = await group.next() {
                guard !Task.isCancelled else { continue }
                record(screen, for: paneID)
                if let next = remaining.next() {
                    group.addTask { (next, try? await read(next)) }
                }
            }
        }
    }

    private func record(_ screen: ANSIScreen?, for paneID: String) {
        let target = slot(for: paneID)
        if let screen {
            target.preview = .screen(screen)
        } else if case .screen = target.preview {
            return
        } else {
            target.preview = .unavailable
        }
    }
}

@MainActor
struct WorkspacePaneCloser {
    enum Target {
        case pane(ConsoleTerminal)
        case tab(TerminalTabGroup)
    }

    let console: ConsoleStore

    func offersClose(_ terminal: ConsoleTerminal) -> Bool {
        console.capabilities(for: terminal.hostID).closeTab
    }

    func scope(of target: Target) -> TerminalCloseScope {
        switch target {
        case .pane(let terminal):
            if let agent = agent(at: terminal) {
                return ConsoleView.closeScope(for: agent, in: console)
            }
            if console.closesWorkspaceWithTab(of: terminal) { return .workspace }
            return console.closesTab(of: terminal) ? .tab : .pane
        case .tab(let group):
            guard let first = group.terminals.first else { return .tab }
            let hidden = console.deferredCloseHiddenIDs
            let isLast = !console.terminals(on: first.hostID, workspaceID: first.workspaceID)
                .contains { terminal in
                    terminal.tabID != group.id
                        && !(terminal.agentID.map { hidden.contains($0) } ?? false)
                }
            return isLast ? .workspace : .tab
        }
    }

    func message(for target: Target) -> String {
        switch target {
        case .pane(let terminal):
            guard let agent = agent(at: terminal) else { return scope(of: target).message(for: terminal) }
            if case .closeAgent(let loss) = console.closeRequest(for: agent), !loss.isEmpty {
                return loss.message(workspace: agent.workspaceLabel)
            }
            return ConsoleView.tabCloseMessage(for: agent, in: console)
        case .tab(let group):
            guard let first = group.terminals.first, group.terminals.count > 1 else {
                return group.terminals.first.map { message(for: .pane($0)) } ?? ""
            }
            let panes = String(
                localized: "Closes all \(group.terminals.count) terminals in this tab and stops what they are running.")
            let loss = group.terminals.compactMap(agent(at:)).reduce(into: AgentCloseLoss()) { combined, agent in
                if case .closeAgent(let agentLoss) = console.closeRequest(for: agent) {
                    combined.formUnion(agentLoss)
                }
            }
            var parts = [panes]
            if let lossMessage = loss.tabMessage {
                parts.append(lossMessage)
            }
            if scope(of: target) == .workspace {
                parts.append(TerminalCloseScope.workspaceMessage(naming: first.workspaceLabel))
            }
            return parts.joined(separator: "\n\n")
        }
    }

    func close(_ target: Target) async throws {
        switch target {
        case .pane(let terminal):
            if let agent = agent(at: terminal) {
                try await console.closeAgent(agent)
            } else {
                try await console.closeTerminal(terminal)
            }
        case .tab(let group):
            guard let first = group.terminals.first else { return }
            try await console.closeTab(group.id, on: first.hostID)
        }
    }

    private func agent(at terminal: ConsoleTerminal) -> ConsoleAgent? {
        terminal.agentID.flatMap { id in console.agents.first { $0.id == id } }
    }
}

@MainActor
struct WorkspacePaneCreator {
    let console: ConsoleStore

    func neighbor(in group: TerminalTabGroup, selectedPaneID: String) -> ConsoleTerminal? {
        let candidates = group.terminals.filter(console.offersNewPane)
        return candidates.first { $0.paneID == selectedPaneID } ?? candidates.first
    }

    func create(beside neighbor: ConsoleTerminal) async throws -> ConsoleTerminal? {
        let created = try await console.createPane(beside: neighbor)
        return await console.waitForTerminal(created, on: neighbor.hostID)
    }
}

struct WorkspaceTerminalOverview: View {
    let terminals: [ConsoleTerminal]
    let selectedPaneID: String
    var initialScope: TerminalOverviewScope = .all
    var groupsByTab = false
    var closer: WorkspacePaneCloser? = nil
    var creator: WorkspacePaneCreator? = nil
    var subtitle = ""
    var previewKey: (ConsoleTerminal) -> String = { $0.paneID }
    let agentStatus: @MainActor (ConsoleTerminal) -> AgentStatus?
    let opensOnChat: @MainActor (ConsoleTerminal) -> Bool
    let screenColors: TerminalScreenColors
    let themeColors: ThemeColors
    var isCreatingTerminal = false
    let readScreen: @MainActor @Sendable (String) async throws -> ANSIScreen
    var localScreen: (@MainActor (String) -> ANSIScreen?)? = nil
    var readBatch: TerminalScreenBatch? = nil
    var hostLatency: (@MainActor () -> Duration?)? = nil
    var detailCrossfade: DetailCrossfade? = nil
    var zoomFillsWindow = false
    var visit: TerminalOverviewVisit? = nil
    let onSelect: (ConsoleTerminal) -> Void
    var onNewTerminal: (() -> Void)?
    let onClose: () -> Void

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var mountedWindow = WindowReference()
    @State private var ownVisit = TerminalOverviewVisit()
    @State private var gridPositions: [TerminalOverviewScope: ScrollPosition] = [:]
    @State private var thumbnailFrames = TerminalOverviewThumbnailFrames()
    @State private var pickedScope: TerminalOverviewScope?
    @State private var tabJump: TabJump?
    @State private var tabSections = TerminalOverviewTabSections()
    @State private var pendingClose: WorkspacePaneCloser.Target?
    @State private var closeFailure: String?
    @State private var paneCreation: PaneCreation?
    @State private var createFailure: String?
    @ScaledMetric(relativeTo: .footnote) private var compactColumnWidth: CGFloat = 150
    @ScaledMetric(relativeTo: .footnote) private var regularColumnWidth: CGFloat = 220
    @ScaledMetric(relativeTo: .footnote) private var landscapeColumnWidth: CGFloat = 230

    private struct PaneCreation {
        let tabID: String
        let task: Task<Void, Never>
    }

    private struct TabJump: Equatable {
        let tabID: String
        let count: Int
    }

    private static let portraitAspectRatio: CGFloat = 172.0 / 226.0
    private static let landscapeAspectRatio: CGFloat = 4.0 / 3.0
    private static let cornerRadius: CGFloat = 16

    private var isRegular: Bool {
        horizontalSizeClass == .regular
    }

    private var scope: TerminalOverviewScope { pickedScope ?? initialScope }

    private var shownVisit: TerminalOverviewVisit { visit ?? ownVisit }

    private var previews: TerminalPreviewStore { shownVisit.previews }

    var body: some View {
        let keys = terminals.map(previewKey)
        NavigationStack {
            GeometryReader { geometry in
                pages(isLandscape: geometry.size.width > geometry.size.height, sides: geometry.safeAreaInsets)
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    scopePicker
                    if groupsByTab { tabStrip }
                }
            }
            .alert(
                pendingClose.flatMap { closer?.scope(of: $0).confirmationTitle } ?? "",
                isPresented: Binding(get: { pendingClose != nil }, set: { if !$0 { pendingClose = nil } })
            ) {
                Button(pendingClose.flatMap { closer?.scope(of: $0).actionTitle } ?? "", role: .destructive) {
                    confirmClose()
                }
                Button("Cancel", role: .cancel) { pendingClose = nil }
            } message: {
                Text(pendingClose.flatMap { closer?.message(for: $0) } ?? "")
            }
            .alert(
                "Couldn't Close Terminal",
                isPresented: Binding(get: { closeFailure != nil }, set: { if !$0 { closeFailure = nil } })
            ) {
                Button("OK", role: .cancel) { closeFailure = nil }
            } message: {
                Text(closeFailure ?? "")
            }
            .alert(
                "Couldn't Create Pane",
                isPresented: Binding(get: { createFailure != nil }, set: { if !$0 { createFailure = nil } })
            ) {
                Button("OK", role: .cancel) { createFailure = nil }
            } message: {
                Text(createFailure ?? "")
            }
            .onDisappear { paneCreation?.task.cancel() }
            .background(themeColors.background.ignoresSafeArea())
            .navigationTitle("Overview")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(themeColors.background, for: .navigationBar)
            .toolbar { toolbar }
        }
        .wearsTheme(themeColors)
        .background { WindowReader(onWindow: { mountedWindow.attach($0) }) }
        .pullDownToClose(onClose)
        .task(id: keys) {
            await previews.refresh(
                keys,
                read: readScreen,
                localScreen: localScreen,
                readBatch: readBatch,
                hostLatency: hostLatency,
                hostIDs: Dictionary(
                    terminals.map { (previewKey($0), $0.hostID) }, uniquingKeysWith: { first, _ in first }))
        }
    }

    private func pages(isLandscape: Bool, sides: EdgeInsets) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(TerminalOverviewScope.allCases) { @Sendable page in
                        MainActorContent {
                            self.page(page, isLandscape: isLandscape, sides: sides)
                        }
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: Binding(get: { scope }, set: { if let page = $0 { pickedScope = page } }))
            .scrollIndicators(.hidden)
            .ignoresSafeArea(.container, edges: .horizontal)
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { _ in
                proxy.scrollTo(scope, anchor: .leading)
            }
        }
    }

    private func page(_ page: TerminalOverviewScope, isLandscape: Bool, sides: EdgeInsets) -> some View {
        let shown = page.shown(terminals)
        return grid(shown, on: page, isLandscape: isLandscape)
            .overlay {
                if shown.isEmpty { emptyPage(page) }
            }
            .safeAreaPadding(.leading, sides.leading)
            .safeAreaPadding(.trailing, sides.trailing)
            .containerRelativeFrame(.horizontal)
            .id(page)
            .accessibilityHidden(page != scope)
            .onScrollVisibilityChange(threshold: 0.01) { previews.pageDidChangeVisibility(page, isShown: $0) }
    }

    private var scopePicker: some View {
        let picked = Binding(
            get: { scope },
            set: { page in withAnimation(reduceMotion ? nil : .snappy) { pickedScope = page } })
        return Picker("Overview", selection: picked) {
            ForEach(TerminalOverviewScope.allCases) { @Sendable scope in
                Text(scope.title).tag(scope)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .padding(.horizontal, isRegular ? 20 : 16)
        .padding(.vertical, 8)
        .background(themeColors.background)
    }

    @ViewBuilder
    private func emptyPage(_ page: TerminalOverviewScope) -> some View {
        switch page {
        case .agents: ContentUnavailableView("No Agents", systemImage: "rectangle.on.rectangle.slash")
        case .all, .terminals: ContentUnavailableView("No Terminals", systemImage: "terminal")
        }
    }

    private func grid(_ ordered: [ConsoleTerminal], on page: TerminalOverviewScope, isLandscape: Bool) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                Group {
                    if groupsByTab {
                        VStack(alignment: .leading, spacing: isRegular ? 32 : 26) {
                            ForEach(TerminalTabGroup.groups(of: ordered)) { @Sendable group in
                                MainActorContent {
                                    VStack(alignment: .leading, spacing: 12) {
                                        if tabGroups.count > 1 || neighbor(in: group) != nil { tabHeader(group) }
                                        cards(group.terminals, on: page, isLandscape: isLandscape)
                                    }
                                    .onGeometryChange(for: CGFloat.self) {
                                        $0.frame(in: .named(Self.gridSpace)).minY
                                    } action: { top in
                                        tabDidLayOut(group.id, on: page, top: top)
                                    }
                                }
                            }
                        }
                    } else {
                        cards(ordered, on: page, isLandscape: isLandscape)
                    }
                }
                .padding(.horizontal, isRegular ? 20 : 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
                .coordinateSpace(.named(Self.gridSpace))
            }
            .scrollPosition(
                Binding(
                    get: { gridPositions[page] ?? ScrollPosition() },
                    set: { gridPositions[page] = $0 }))
            .onScrollGeometryChange(for: CGFloat.self) {
                $0.contentOffset.y + $0.contentInsets.top
            } action: { _, offset in
                shownVisit.liveOffsets[page] = offset
            }
            .onAppear {
                if let offset = shownVisit.offsets[page] {
                    gridPositions[page] = ScrollPosition(y: offset)
                } else if !groupsByTab {
                    proxy.scrollTo(selectedPaneID, anchor: .center)
                }
            }
            .onChange(of: tabJump) { _, jump in
                guard let jump, let top = tabSections.tops[.init(page: page, key: jump.tabID)] else { return }
                withAnimation(reduceMotion ? nil : .snappy) {
                    gridPositions[page, default: ScrollPosition()].scrollTo(y: top)
                }
            }
        }
    }

    private func cards(
        _ terminals: [ConsoleTerminal], on page: TerminalOverviewScope, isLandscape: Bool
    ) -> some View {
        let columnWidth = isLandscape ? landscapeColumnWidth : isRegular ? regularColumnWidth : compactColumnWidth
        let aspectRatio = isLandscape ? Self.landscapeAspectRatio : Self.portraitAspectRatio
        return LazyVGrid(
            columns: [GridItem(.adaptive(minimum: columnWidth), spacing: isRegular ? 20 : 14, alignment: .top)],
            spacing: isRegular ? 28 : 22
        ) {
            ForEach(terminals) { @Sendable terminal in
                MainActorContent {
                    card(terminal, on: page, aspectRatio: aspectRatio)
                        .id(previewKey(terminal))
                        .onAppear { previews.cardDidAppear(previewKey(terminal), on: page) }
                        .onDisappear { previews.cardDidDisappear(previewKey(terminal), on: page) }
                }
            }
        }
    }

    private var tabGroups: [TerminalTabGroup] { TerminalTabGroup.groups(of: terminals) }

    private var currentTabID: String? {
        terminals.first { previewKey($0) == selectedPaneID }?.tabID
    }

    private static let gridSpace = "overview.grid"

    private func tabDidLayOut(_ tabID: String, on page: TerminalOverviewScope, top: CGFloat) {
        tabSections.tops[.init(page: page, key: tabID)] = top
        guard tabID == currentTabID, shownVisit.offsets[page] == nil,
            tabSections.positionedPages.insert(page).inserted
        else { return }
        gridPositions[page] = ScrollPosition(y: top)
    }

    private var tabStrip: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(tabGroups) { @Sendable group in
                    MainActorContent { tabChip(group) }
                }
                if let onNewTerminal {
                    Button(action: onNewTerminal) {
                        Group {
                            if isCreatingTerminal {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "plus")
                            }
                        }
                        .frame(width: 36, height: 36)
                        .overlay { Circle().strokeBorder(Color.primary.opacity(0.14), lineWidth: 1) }
                        .contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .disabled(isCreatingTerminal)
                    .accessibilityLabel("New Tab")
                    .accessibilityIdentifier("overview.new-tab")
                }
            }
            .padding(.horizontal, isRegular ? 20 : 16)
        }
        .scrollIndicators(.hidden)
        .padding(.bottom, 8)
        .background(themeColors.background)
    }

    private func tabChip(_ group: TerminalTabGroup) -> some View {
        let isCurrent = group.id == currentTabID
        return Button {
            tabJump = TabJump(tabID: group.id, count: (tabJump?.count ?? 0) + 1)
        } label: {
            Text(verbatim: group.shortTitle)
                .font(.subheadline.weight(isCurrent ? .semibold : .regular))
                .lineLimit(1)
                .frame(minWidth: 12, maxWidth: 180)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(isCurrent ? AnyShapeStyle(.fill.secondary) : AnyShapeStyle(.clear), in: .capsule)
                .overlay { Capsule().strokeBorder(Color.primary.opacity(isCurrent ? 0 : 0.14), lineWidth: 1) }
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .contextMenu { tabMenu(group) }
        .accessibilityLabel(group.title)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .accessibilityIdentifier("overview.tab.\(group.id)")
    }

    @ViewBuilder
    private func tabMenu(_ group: TerminalTabGroup) -> some View {
        if let neighbor = neighbor(in: group) {
            Button("Create Pane", systemImage: "rectangle.split.2x1") { createPane(beside: neighbor) }
            .disabled(paneCreation != nil)
        }
        closeTabButton(group)
    }

    private func neighbor(in group: TerminalTabGroup) -> ConsoleTerminal? {
        creator?.neighbor(
            in: tabGroups.first { $0.id == group.id } ?? group, selectedPaneID: selectedPaneID)
    }

    private func offersClose(_ group: TerminalTabGroup) -> Bool {
        closer.map { group.terminals.allSatisfy($0.offersClose) } ?? false
    }

    private func createPane(beside neighbor: ConsoleTerminal) {
        guard let creator, paneCreation == nil else { return }
        paneCreation = PaneCreation(tabID: neighbor.tabID, task: Task { @MainActor in
            defer { paneCreation = nil }
            do {
                let created = try await creator.create(beside: neighbor)
                guard !Task.isCancelled else { return }
                if let created {
                    onSelect(created)
                } else {
                    createFailure = String(localized: "The terminal was created, but its Workspace hasn't refreshed yet.")
                }
            } catch {
                createFailure = AgentOpenTerminalStore.presentation(for: error).message
            }
        })
    }

    @ViewBuilder
    private func closeTabButton(_ group: TerminalTabGroup) -> some View {
        if offersClose(group) {
            Button("Close Tab", systemImage: "xmark", role: .destructive) {
                pendingClose = .tab(tabGroups.first { $0.id == group.id } ?? group)
            }
        }
    }

    @ViewBuilder
    private func cardMenu(_ terminal: ConsoleTerminal, zoomingFrom id: TerminalOverviewThumbnailFrames.ID) -> some View {
        Button("Open", systemImage: "arrow.up.right") { select(terminal, zoomingFrom: id) }
        if let closer, closer.offersClose(terminal) {
            Button(closer.scope(of: .pane(terminal)).actionTitle, systemImage: "xmark", role: .destructive) {
                pendingClose = .pane(terminal)
            }
        }
    }

    private func confirmClose() {
        guard let closer, let target = pendingClose else { return }
        pendingClose = nil
        Task { @MainActor in
            do {
                try await closer.close(target)
            } catch {
                closeFailure = ConsoleStore.tabCloseFailureMessage(for: error)
            }
        }
    }

    private func tabHeader(_ group: TerminalTabGroup) -> some View {
        let isCurrent = group.id == currentTabID
        return HStack(spacing: 6) {
            Image(systemName: "rectangle.topthird.inset.filled")
                .font(.footnote)
                .accessibilityHidden(true)
            Text(verbatim: group.title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .accessibilityAddTraits(isCurrent ? [.isHeader, .isSelected] : .isHeader)
            Spacer(minLength: 8)
            if paneCreation?.tabID == group.id {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 44, height: 32)
            } else if neighbor(in: group) != nil || offersClose(group) {
                Menu {
                    tabMenu(group)
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(width: 44, height: 32)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Tab actions")
            }
        }
        .foregroundStyle(isCurrent ? .primary : .secondary)
        .accessibilityElement(children: .contain)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            VStack(spacing: 1) {
                Text("Overview")
                    .font(.headline)
                if !subtitle.isEmpty {
                    Text(verbatim: subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .accessibilityElement(children: .combine)
        }
        ToolbarItem(placement: .cancellationAction) {
            Button("Close", systemImage: "xmark", action: onClose)
        }
        if let onNewTerminal, !groupsByTab {
            ToolbarItem(placement: .primaryAction) {
                if isCreatingTerminal {
                    ProgressView()
                } else {
                    Button("New Terminal", systemImage: "plus", action: onNewTerminal)
                }
            }
        }
    }

    private func card(
        _ terminal: ConsoleTerminal, on page: TerminalOverviewScope, aspectRatio: CGFloat
    ) -> some View {
        let isSelected = terminal.paneID == selectedPaneID
        let name = WorkspaceTerminalDrawer.rowName(for: terminal)
        let status = agentStatus(terminal)
        let marksChat = terminal.isAgent && opensOnChat(terminal)
        let source = TerminalOverviewThumbnailFrames.ID(page: page, key: previewKey(terminal))
        return Button {
            select(terminal, zoomingFrom: source)
        } label: {
            VStack(alignment: .leading, spacing: 9) {
                thumbnail(for: terminal)
                    .frame(maxWidth: .infinity)
                    .aspectRatio(aspectRatio, contentMode: .fit)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                        thumbnailFrames.frames[source] = frame
                    }
                    .overlay(alignment: .topTrailing) {
                        if marksChat { chatMark }
                    }
                    .clipShape(.rect(cornerRadius: Self.cornerRadius, style: .continuous))
                    .overlay { outline(isSelected: isSelected) }
                    .hoverEffect(.lift)
                caption(for: terminal, title: name.title, tab: name.tab, status: status)
            }
            .contentShape(.rect)
        }
        .buttonStyle(TerminalOverviewCardStyle())
        .contextMenu { cardMenu(terminal, zoomingFrom: source) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            terminal.isAgent
                ? String(localized: "Agent, \(name.title)") : String(localized: "Terminal, \(name.title)"))
        .accessibilityValue(spokenValue(for: terminal, tab: name.tab, status: status, opensOnChat: marksChat))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func select(_ terminal: ConsoleTerminal, zoomingFrom id: TerminalOverviewThumbnailFrames.ID) {
        shownVisit.leave(on: id.page)
        guard let detailCrossfade, let window = mountedWindow.window, let frame = thumbnailFrames.frames[id],
              detailCrossfade.beginZoom(
                  from: DetailCrossfade.ZoomSource(
                      frame: frame, cornerRadius: Self.cornerRadius, contentInset: TerminalScreenThumbnail.inset,
                      fill: UIColor(screenColors.background)),
                  in: window, fillingWindow: zoomFillsWindow, reducesMotion: reduceMotion)
        else { return onSelect(terminal) }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { onSelect(terminal) }
    }

    private var chatMark: some View {
        HStack(spacing: 3) {
            Image(systemName: "text.bubble")
            Text("Chat")
        }
        .font(.caption2.weight(.semibold))
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(.regularMaterial, in: .capsule)
        .overlay { Capsule().strokeBorder(Color.primary.opacity(0.14), lineWidth: 1) }
        .padding(6)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func outline(isSelected: Bool) -> some View {
        if isSelected {
            RoundedRectangle(cornerRadius: Self.cornerRadius + 4, style: .continuous)
                .strokeBorder(Color.primary, lineWidth: 2.5)
                .padding(-4)
        } else {
            RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
        }
    }

    private func thumbnail(for terminal: ConsoleTerminal) -> some View {
        TerminalOverviewThumbnailSlotView(
            slot: previews.slot(for: previewKey(terminal)),
            colors: screenColors,
            zoomsToFill: terminal.isAgent)
    }

    private func caption(
        for terminal: ConsoleTerminal, title: String, tab: String?, status: AgentStatus?
    ) -> some View {
        HStack(spacing: 8) {
            icon(for: terminal)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                detail(for: terminal, tab: tab, status: status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 2)
    }

    @ViewBuilder
    private func icon(for terminal: ConsoleTerminal) -> some View {
        if terminal.isAgent {
            AgentKindBadge(mark: AgentKindMark(kind: terminal.agentKind ?? ""), size: 22)
        } else {
            Image(systemName: terminal.isRestarting ? "arrow.clockwise" : "terminal")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
                .background(.fill.tertiary, in: .rect(cornerRadius: 6, style: .continuous))
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func detail(for terminal: ConsoleTerminal, tab: String?, status: AgentStatus?) -> some View {
        if terminal.isAgent {
            let kind = AgentKindMark(kind: terminal.agentKind ?? "").label
            if let status, let title = status.displayTitle {
                HStack(spacing: 4) {
                    Circle()
                        .fill(Color(uiColor: status.markUIColor))
                        .frame(width: 6, height: 6)
                    Text(title)
                        .foregroundStyle(Color(uiColor: status.inkUIColor))
                    Text(verbatim: "· \(kind)")
                }
            } else {
                Text(verbatim: kind)
            }
        } else if let command = terminal.runningCommand {
            TerminalRunningBadge(text: command)
        } else {
            Text(verbatim: tab ?? terminal.displayCwd)
        }
    }

    private func spokenValue(
        for terminal: ConsoleTerminal, tab: String?, status: AgentStatus?, opensOnChat: Bool
    ) -> String {
        if terminal.isAgent {
            let chat = opensOnChat
                ? String(
                    localized: "Opens in Chat",
                    comment: "VoiceOver value of an Agent in the Terminals grid whose detail opens on Chat.")
                : nil
            return [status?.displayTitle, chat].compactMap { $0 }.joined(separator: ", ")
        }
        let path = terminal.displayCwd.isEmpty ? String(localized: "Path unavailable") : terminal.displayCwd
        let tab = tab ?? terminal.displayTabTitle
        if let command = terminal.runningCommand {
            return String(
                localized: "Running \(command), \(path), \(tab)",
                comment: "VoiceOver value of a Terminal row running a command. The first %@ is the command, the second its path, the third its tab.")
        }
        return "\(path), \(tab)"
    }
}

@MainActor
private final class TerminalOverviewThumbnailFrames {
    struct ID: Hashable {
        let page: TerminalOverviewScope
        let key: String
    }

    var frames: [ID: CGRect] = [:]
}

@MainActor
private final class TerminalOverviewTabSections {
    var tops: [TerminalOverviewThumbnailFrames.ID: CGFloat] = [:]
    var positionedPages: Set<TerminalOverviewScope> = []
}

private struct TerminalOverviewCardStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .opacity(configuration.isPressed && reduceMotion ? 0.6 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private struct TerminalOverviewThumbnailSlotView: View {
    let slot: TerminalPreviewStore.Slot
    let colors: TerminalScreenColors
    let zoomsToFill: Bool

    var body: some View {
        switch slot.preview {
        case .screen(let screen):
            TerminalScreenThumbnail(screen: screen, colors: colors, zoomsToFill: zoomsToFill)
        case .loading:
            colors.background
                .overlay { ProgressView().tint(colors.foreground.opacity(0.6)) }
        case .unavailable:
            colors.background
                .overlay {
                    Image(systemName: "eye.slash")
                        .font(.title3)
                        .foregroundStyle(colors.foreground.opacity(0.45))
                }
        }
    }
}

struct WorkspaceTerminalOverviewCover: ViewModifier {
    @Binding var isPresented: Bool
    let drawer: WorkspaceTerminalDrawer?
    let screenColors: () -> TerminalScreenColors
    var localScreen: (@MainActor (String) -> ANSIScreen?)? = nil
    var readBatch: TerminalScreenBatch? = nil
    var hostLatency: (@MainActor () -> Duration?)? = nil
    let onPick: (TerminalOverviewPick) -> Void

    @Environment(\.themeColors) private var themeColors
    @Environment(\.detailCrossfade) private var detailCrossfade
    @State private var pick: TerminalOverviewPick?

    func body(content: Content) -> some View {
        content.fullScreenCover(isPresented: $isPresented, onDismiss: complete) {
            if let drawer {
                WorkspaceTerminalOverview(
                    terminals: WorkspaceTerminalDrawer.ordered(drawer.terminals),
                    selectedPaneID: drawer.selectedPaneID,
                    groupsByTab: true,
                    closer: drawer.closer,
                    creator: drawer.creator,
                    subtitle: Self.subtitle(of: drawer.terminals),
                    agentStatus: drawer.agentStatus,
                    opensOnChat: drawer.opensOnChat,
                    screenColors: screenColors(),
                    themeColors: themeColors,
                    isCreatingTerminal: drawer.isCreatingTerminal,
                    readScreen: drawer.readScreen,
                    localScreen: localScreen,
                    readBatch: readBatch,
                    hostLatency: hostLatency,
                    detailCrossfade: detailCrossfade,
                    onSelect: { target in
                        if target.paneID != drawer.selectedPaneID { pick = .terminal(target) }
                        isPresented = false
                    },
                    onNewTerminal: drawer.onNewTerminal == nil ? nil : {
                        pick = .newTerminal
                        isPresented = false
                    },
                    onClose: { isPresented = false })
            } else {
                Color.clear.onAppear { isPresented = false }
            }
        }
    }

    private static func subtitle(of terminals: [ConsoleTerminal]) -> String {
        guard let first = terminals.first else { return "" }
        return [first.workspaceLabel, first.hostName]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func complete() {
        if let pick {
            self.pick = nil
            var transaction = Transaction()
            transaction.disablesAnimations = detailCrossfade?.isZooming == true
            withTransaction(transaction) { onPick(pick) }
        }
        detailCrossfade?.zoomDidLand()
    }
}

extension View {
    func workspaceTerminalOverview(
        isPresented: Binding<Bool>,
        drawer: WorkspaceTerminalDrawer?,
        screenColors: @escaping () -> TerminalScreenColors,
        localScreen: (@MainActor (String) -> ANSIScreen?)? = nil,
        readBatch: TerminalScreenBatch? = nil,
        hostLatency: (@MainActor () -> Duration?)? = nil,
        onPick: @escaping (TerminalOverviewPick) -> Void
    ) -> some View {
        modifier(WorkspaceTerminalOverviewCover(
            isPresented: isPresented,
            drawer: drawer,
            screenColors: screenColors,
            localScreen: localScreen,
            readBatch: readBatch,
            hostLatency: hostLatency,
            onPick: onPick))
    }

    func workspaceTerminalOverview(
        isPresented: Binding<Bool>, drawer: WorkspaceTerminalDrawer?,
        screenColors: TerminalScreenColors,
        readBatch: TerminalScreenBatch?,
        onPick: @escaping (TerminalOverviewPick) -> Void
    ) -> some View {
        modifier(WorkspaceTerminalOverviewCover(
            isPresented: isPresented, drawer: drawer, screenColors: { screenColors },
            readBatch: readBatch, onPick: onPick))
    }
}

extension ConsoleView {
    func homeOverview(from entry: HomeOverviewEntry) -> some View {
        let inventory = console.terminals
        let agentTerminals = Dictionary(
            inventory.compactMap { pane in pane.agentID.map { ($0, pane) } },
            uniquingKeysWith: { first, _ in first })
        let listed = filteredAgents.compactMap { agentTerminals[$0.id] }
            + terminalPresentation.projection(hosts: hosts.consoleHosts, console: console)
                .shells(filteredHostIDs: hostFilter, searchQuery: ui.terminalSearchText)
        let key: (ConsoleTerminal) -> String = { "\($0.hostID.uuidString)/\($0.paneID)" }
        let byKey = Dictionary(listed.map { (key($0), $0) }, uniquingKeysWith: { first, _ in first })
        let offersNewTerminal = entry.tab == .terminals && offersNewItem(on: .terminals)
        return WorkspaceTerminalOverview(
            terminals: listed,
            selectedPaneID: "",
            initialScope: entry.visit.page ?? (entry.tab == .terminals ? .terminals : .agents),
            closer: WorkspacePaneCloser(console: console),
            previewKey: key,
            agentStatus: { [console] in console.agentStatus(of: $0) },
            opensOnChat: { [console, detailSurface] target in
                guard let id = target.agentID, let agent = console.detailAgent(for: id) else { return false }
                return AgentDetailView.openingSurface(
                    for: agent, console: console, preferred: detailSurface.preferred, keepingTo: nil) == .chat
            },
            screenColors: terminal.themes.selection(for: themeAppearance).screenColors(for: themeAppearance),
            themeColors: themeColors,
            readScreen: { [console] key in
                guard let pane = byKey[key] else { throw CancellationError() }
                return try await console.readTerminalScreen(pane.paneID, on: pane.hostID)
            },
            localScreen: { [console] key in
                byKey[key].flatMap { console.localTerminalScreen($0.paneID, on: $0.hostID) }
            },
            readBatch: { [console] keys, leading, onLead in
                let panes = keys.compactMap { byKey[$0] }
                guard let hostID = panes.first?.hostID, console.catalogHost(hostID)?.serverKind == .herdrTUI
                else { return nil }
                let prefix = "\(hostID.uuidString)/"
                let screens = await console.readTerminalScreens(
                    panes.map(\.paneID), on: hostID, leading: leading, onLead: { onLead(prefix + $0, $1) })
                return screens.map { Dictionary(uniqueKeysWithValues: $0.map { (prefix + $0, $1) }) }
            },
            hostLatency: { [console] in
                byKey.values.compactMap { console.hostLatencies[$0.hostID] }.max()
            },
            detailCrossfade: detailCrossfade,
            zoomFillsWindow: splitVisibility(for: currentTab).selectionOpensDetailAlone,
            visit: entry.visit,
            onSelect: { target in
                ui.homeOverviewPick = .terminal(target)
                ui.homeOverviewOrigin = pushesDetailOverList ? entry : nil
                ui.homeOverview = nil
            },
            onNewTerminal: offersNewTerminal ? {
                ui.homeOverviewPick = .newTerminal
                ui.homeOverview = nil
            } : nil,
            onClose: { ui.homeOverview = nil }
        )
        .onAppear { detailCrossfade.returnDidLand() }
    }

    func completeHomeOverview() {
        detailCrossfade.returnDidUnwind()
        guard let pick = ui.homeOverviewPick else { return }
        ui.homeOverviewPick = nil
        switch pick {
        case .terminal(let target):
            let isZooming = detailCrossfade.isZooming
            var transaction = Transaction()
            transaction.disablesAnimations = isZooming
            withTransaction(transaction) { selectTerminal(target) }
            detailDidOpenFromSidebar(animated: !isZooming)
            detailCrossfade.zoomDidLand()
        case .newTerminal:
            isStartingTerminal = true
        }
    }
}
