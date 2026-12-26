import Foundation
import Observation
import HeelerCore
import HeelerChatCore

@MainActor
@Observable
package final class ResumeConversationStore {
    package enum Listing: Equatable {
        case loading
        case listed([ListedConversation])
        case failed(String)
    }

    package enum Availability: Equatable {
        case noHost
        case serverUnavailable(LaunchServerNotice)
        case notConnected
        case checking
        case unreadable
        case reads([ResumableProgram])
    }

    package enum ResumeState: Equatable {
        case idle
        case resuming(ListedConversation.ID)
        case confirmingDirectory(ListedConversation.ID, String)
        case failed(ListedConversation.ID, String)
        case started(ConsoleAgent.ID)
    }

    package struct ConversationGroup: Identifiable, Equatable {
        package enum Kind: Hashable {
            case directory(String)
            case antigravity
            case noDirectory
            case all
            case program(ResumableProgram)
        }

        package let kind: Kind
        package let conversations: [ListedConversation]

        package var id: Kind { kind }

        package init(
            kind: Kind,
            conversations: [ListedConversation]
        ) {
            self.kind = kind
            self.conversations = conversations
        }
    }

    package struct PlatformKey: Hashable {
        package let hostID: Host.ID?
        package let isConnected: Bool

        package init(
            hostID: Host.ID?,
            isConnected: Bool
        ) {
            self.hostID = hostID
            self.isConnected = isConnected
        }
    }

    package struct LoadKey: Hashable {
        package let hostID: Host.ID?
        package let programs: [ResumableProgram]
        package let generation: Int
        /// Moves when the Console replaces the reading Server's entry, so the
        /// list loads again for the Server as it now is.
        package let hostEpoch: UInt64

        package init(
            hostID: Host.ID?,
            programs: [ResumableProgram],
            generation: Int,
            hostEpoch: UInt64 = 0
        ) {
            self.hostID = hostID
            self.programs = programs
            self.generation = generation
            self.hostEpoch = hostEpoch
        }
    }

    package struct UntitledSearchKey: Hashable {
        package let hostID: Host.ID?
        package let untitled: [ListedConversation]
    }

    package struct DetailsKey: Hashable {
        package let connection: HostMachine.Connection?
        package let readerHostID: Host.ID?
        /// Moves when the Console replaces the reading Server's entry.
        package let readerEpoch: UInt64

        package init(
            connection: HostMachine.Connection?,
            readerHostID: Host.ID?,
            readerEpoch: UInt64 = 0
        ) {
            self.connection = connection
            self.readerHostID = readerHostID
            self.readerEpoch = readerEpoch
        }
    }

    private static let groupPageSize = HostConversationReader.limit
    private static let maxScanPagesPerTap = 3

    private enum LoadMoreTarget: Equatable {
        case group(ConversationGroup.Kind)
        case earlierFolders
    }

    package let console: ConsoleStore
    package private(set) var hosts: [Host]
    @ObservationIgnored private let recents: RecentLaunchStore
    package let directories: WorkspaceDirectories

    package var selectedHostConnection: HostMachine.Connection? {
        didSet {
            guard selectedHostConnection != oldValue else { return }
            directories.connection = selectedHostConnection
            pickedServerID = nil
            holders = [:]
            programFilter = nil
            resumeState = .idle
            forgetReads()
            shownReader = currentReader
            showLastList()
        }
    }

    package var searchText = "" {
        didSet {
            guard searchText != oldValue else { return }
            if !isSearching {
                scheduleFillHiddenDonePagesIfNeeded()
            }
        }
    }
    package var programFilter: ResumableProgram? {
        didSet {
            guard programFilter != oldValue else { return }
            resetVisibleFrontier()
            scheduleFillHiddenDonePagesIfNeeded()
        }
    }
    /// What the sheet read through `shownReader`. It shows only while that is
    /// still the reading Server entry: another reader's rows never show, not
    /// even before the sheet loads again for the new one.
    package var listings: [ResumableProgram: Listing] {
        shownReader == currentReader ? readListings : [:]
    }
    private var readListings: [ResumableProgram: Listing] = [:]
    package private(set) var holders: [ResumableConversation.ID: ConsoleAgent] = [:]
    package private(set) var accountNames: [String: String] = [:]
    package private(set) var readTitles: [ResumableConversation.ID: String] = [:]
    private var bookmarkTranscripts: [ResumableConversation.ID: BookmarkTranscript] = [:]
    package private(set) var isReadingTitles = false
    package private(set) var isLoadingMore = false
    package private(set) var loadingGroup: ConversationGroup.Kind?
    package private(set) var isLoadingMoreFolders = false
    package private(set) var home: String?
    package private(set) var resumeState: ResumeState = .idle
    private var refreshFailures: [ResumableProgram: String] = [:]
    private var loadMoreFailures: [ResumableProgram: String] = [:]
    private var nextCursors: [ResumableProgram: ConversationPageCursor] = [:]
    private var pagedPrograms: Set<ResumableProgram> = []
    private var revealedGroupOrder: [ConversationGroup.Kind] = []
    private var revealedIDsByGroup: [ConversationGroup.Kind: [ListedConversation.ID]] = [:]
    private var hasUserExpanded = false
    private var lastLoadMoreTarget: LoadMoreTarget?
    private var loadMoreGeneration = 0
    @ObservationIgnored private var loadMoreTask: Task<Void, Never>?
    /// The Server entry the list, titles, home and Account names were read
    /// through. Two Servers of a Host can read different Account files.
    private struct Reader: Equatable {
        let hostID: Host.ID
        let epoch: UInt64
    }
    private var shownReader: Reader?
    private var pickedServerID: Host.ID?
    private var redialingServers: [Host.ID: LaunchServerAvailability] = [:]
    private var loadGeneration = 0
    private var checkedPlatforms: Set<Host.ID> = []

    package init(hosts: [Host], console: ConsoleStore) {
        self.hosts = hosts
        self.console = console
        let recents = RecentLaunchStore()
        self.recents = recents
        directories = WorkspaceDirectories(recents: recents)
        let choices = LaunchHostChoice.grouped(hosts)
        let remembered = recents.preferredHostID(in: hosts).flatMap { id in
            choices.first { choice in choice.servers.contains { $0.id == id } }
        }
        selectedHostConnection = remembered?.id ?? (choices.count == 1 ? choices.first?.id : nil)
        directories.connection = selectedHostConnection
        showLastList()
    }

    /// Shows what the reading Server listed the last time the sheet read it,
    /// before anything is asked of the Host. `load()` then scans behind it.
    /// The list is kept per Server entry, so another Host's never shows.
    @discardableResult
    private func showLastList() -> Bool {
        showReader(currentReader)
        guard let hostID = readerHostID, case .reads(let programs) = availability,
            let last = lastListings(of: programs, on: hostID)
        else { return false }
        readListings = readListings.filter { last[$0.key] != nil }
        for (program, listing) in last {
            if case .listed(let rows) = listing { show(rows, of: program) } else { readListings[program] = listing }
        }
        nextCursors = console.resumeLists.nextCursors(on: hostID).filter { last[$0.key] != nil }
        readTitles.merge(console.resumeLists.titles(on: hostID)) { shown, _ in shown }
        home = home ?? console.resumeLists.home(on: hostID)
        if accountNames.isEmpty { accountNames = console.resumeLists.accountNames(on: hostID) }
        rebuildInitialFrontier()
        return true
    }

    /// Whether a read begun through `hostID` at `epoch` may still show: not
    /// once the sheet reads through another Server, or the Console replaced
    /// the entry it began on (`ResumeListCache.epoch`).
    /// When it may, what the sheet shows becomes that entry's.
    private func isCurrent(_ hostID: Host.ID, _ epoch: UInt64) -> Bool {
        let reader = Reader(hostID: hostID, epoch: epoch)
        guard !Task.isCancelled, currentReader == reader else { return false }
        showReader(reader)
        return true
    }

    private var currentReader: Reader? {
        readerHostID.map { Reader(hostID: $0, epoch: console.resumeLists.epoch(on: $0)) }
    }

    /// Starts the sheet's reads over when they were made through another
    /// Server entry than `reader`.
    private func showReader(_ reader: Reader?) {
        guard shownReader != reader else { return }
        shownReader = reader
        forgetReads()
    }

    private func forgetReads() {
        readListings = [:]
        readTitles = [:]
        bookmarkTranscripts = [:]
        home = nil
        accountNames = [:]
        refreshFailures = [:]
        loadMoreFailures = [:]
        nextCursors = [:]
        pagedPrograms = []
        revealedGroupOrder = []
        revealedIDsByGroup = [:]
        hasUserExpanded = false
        lastLoadMoreTarget = nil
        loadMoreGeneration += 1
        loadMoreTask?.cancel()
        loadMoreTask = nil
        isLoadingMore = false
        loadingGroup = nil
        isLoadingMoreFolders = false
    }

    /// Puts `rows` on screen for `program`. A row that changed since it showed
    /// may have another title, so the one read for it goes.
    private func show(_ rows: [ListedConversation], of program: ResumableProgram) {
        if case .listed(let shown) = readListings[program] {
            let before = Dictionary(shown.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for row in rows where before[row.id].map({ $0 != row }) ?? false {
                readTitles[row.id] = nil
            }
        }
        readListings[program] = .listed(rows)
    }

    /// Nil when the Server's last list has no conversation to show, so a first
    /// open, and one after an empty list, wait for the scan as before.
    private func lastListings(of programs: [ResumableProgram], on hostID: Host.ID) -> [ResumableProgram: Listing]? {
        let last = console.resumeLists.conversations(on: hostID)
        guard programs.contains(where: { last[$0]?.isEmpty == false }) else { return nil }
        return Dictionary(uniqueKeysWithValues: programs.map { ($0, last[$0].map(Listing.listed) ?? .loading) })
    }

    package var hostChoices: [LaunchHostChoice] { LaunchHostChoice.grouped(hosts) }

    package var selectedHostChoice: LaunchHostChoice? {
        guard let selectedHostConnection else { return nil }
        return hostChoices.first { $0.id == selectedHostConnection }
    }

    package var serversForSelectedHost: [Host] { selectedHostChoice?.servers ?? [] }

    package var offersServerChoice: Bool { serversForSelectedHost.count > 1 }

    package var selectedServerID: Host.ID? {
        get {
            let servers = serversForSelectedHost
            if let pickedServerID, servers.contains(where: { $0.id == pickedServerID }) { return pickedServerID }
            let ready = servers.filter { console.launchAvailability(of: $0).isReady }
            let remembered = recents.preferredHostID(in: servers)
            if let remembered, ready.contains(where: { $0.id == remembered }) { return remembered }
            return ready.first?.id ?? remembered ?? servers.first?.id
        }
        set {
            guard newValue != selectedServerID else { return }
            pickedServerID = newValue
            if case .failed = resumeState { resumeState = .idle }
        }
    }

    package var serverAvailabilities: [Host.ID: LaunchServerAvailability] {
        serversForSelectedHost.reduce(into: [:]) { $0[$1.id] = console.launchAvailability(of: $1) }
    }

    package var isCheckingServers: Bool {
        serversForSelectedHost.contains { redialingServers[$0.id] != nil }
    }

    package var offersServerRecheck: Bool {
        isCheckingServers || serversForSelectedHost.contains { console.launchAvailability(of: $0).offersRetry }
    }

    package func recheckUnavailableServers() async {
        let targets = serversForSelectedHost.filter { server in
            redialingServers[server.id] == nil && console.launchAvailability(of: server).offersRetry
        }
        for target in targets {
            redialingServers[target.id] = console.launchAvailability(of: target)
        }
        let dials = targets.map { target in Task { await self.console.redialForLaunch(target.id) } }
        for dial in dials {
            await dial.value
        }
        for target in targets {
            redialingServers[target.id] = nil
        }
    }

    package var serverNotice: LaunchServerNotice? {
        guard let id = selectedServerID, let server = serversForSelectedHost.first(where: { $0.id == id }) else {
            return nil
        }
        let availability = console.launchAvailability(of: server)
        guard !availability.isReady else { return nil }
        let redialedFrom = redialingServers[id]
        let shown = availability.readiness == .connecting ? redialedFrom ?? availability : availability
        guard let title = shown.title else { return nil }
        return LaunchServerNotice(
            id: id, title: title, suggestion: shown.suggestion, detail: shown.detail,
            isChecking: redialedFrom != nil || availability.readiness == .connecting,
            offersRetry: availability.offersRetry && redialedFrom == nil)
    }

    package var launchProblem: String? {
        guard let id = selectedServerID, let server = serversForSelectedHost.first(where: { $0.id == id }) else {
            return nil
        }
        let availability = console.launchAvailability(of: server)
        if !availability.isReady { return availability.title ?? availability.state }
        let capabilities = console.capabilities(for: server)
        if let message = capabilities.rexAgentLaunchUnavailable { return message }
        guard capabilities.startsAgents else { return String(localized: "This Host can't start Agents right now.") }
        return nil
    }

    package var readerHostID: Host.ID? {
        let connected = serversForSelectedHost.filter { console.hostStatuses[$0.id] == .connected }
        return recents.preferredHostID(in: connected) ?? connected.first?.id
    }

    package func serverLabel(of agent: ConsoleAgent) -> String? {
        guard offersServerChoice, let server = serversForSelectedHost.first(where: { $0.id == agent.id.hostID }) else {
            return nil
        }
        return LaunchHostChoice.serverLabel(for: server)
    }

    package func updateHosts(_ next: [Host]) {
        guard next != hosts else { return }
        hosts = next
        if let selectedHostConnection, !hostChoices.contains(where: { $0.id == selectedHostConnection }) {
            self.selectedHostConnection = nil
        }
    }

    package var availability: Availability {
        guard selectedHostChoice != nil else { return .noHost }
        guard let reader = readerHostID else {
            if let notice = serverNotice { return .serverUnavailable(notice) }
            return .notConnected
        }
        let programs = ResumableProgram.allCases.filter { console.readsConversations(of: $0.chatProgram, on: reader) }
        if !programs.isEmpty { return .reads(programs) }
        return console.knowsHostPlatform(reader) || checkedPlatforms.contains(reader) ? .unreadable : .checking
    }

    package var platformKey: PlatformKey {
        PlatformKey(hostID: readerHostID, isConnected: readerHostID != nil)
    }

    package func checkPlatform() async {
        guard let hostID = readerHostID else { return }
        await console.resolveHostPlatform(hostID)
        guard !Task.isCancelled else { return }
        checkedPlatforms.insert(hostID)
    }

    package var loadKey: LoadKey {
        let programs: [ResumableProgram] =
            switch availability {
            case .reads(let programs): programs
            case .noHost, .serverUnavailable, .notConnected, .checking, .unreadable: []
            }
        return LoadKey(
            hostID: readerHostID, programs: programs, generation: loadGeneration,
            hostEpoch: readerHostID.map { console.resumeLists.epoch(on: $0) } ?? 0)
    }

    package func load() async {
        guard let hostID = readerHostID, case .reads(let programs) = availability else {
            showReader(currentReader)
            readListings = [:]
            nextCursors = [:]
            return
        }
        let epoch = console.resumeLists.epoch(on: hostID)
        let scan = console.resumeLists.beginScan()
        refreshFailures = [:]
        loadMoreFailures = [:]
        if !showLastList() {
            readListings = Dictionary(uniqueKeysWithValues: programs.map { ($0, Listing.loading) })
            nextCursors = [:]
        }
        let reader = HostConversationReader(files: console.chatHostFiles(for: hostID))
        let scanned = await reader.scannedConversations(of: programs)
        for (program, result) in scanned {
            finish(program, with: result, on: hostID, epoch: epoch, scan: scan)
        }
        guard isCurrent(hostID, epoch) else { return }
        await withTaskGroup(of: Void.self) { group in
            for program in programs where scanned[program] == nil {
                group.addTask { [weak self] in
                    let result: Result<ConversationPage, any Error>
                    do {
                        result = .success(try await reader.conversations(of: program))
                    } catch {
                        result = .failure(error)
                    }
                    await self?.finish(program, with: result, on: hostID, epoch: epoch, scan: scan)
                }
            }
        }
        guard isCurrent(hostID, epoch) else { return }
        if needsHiddenDoneBackfill, !isLoadingMore {
            let token = beginHiddenDoneBackfill()
            await performFillHiddenDonePages(on: hostID, epoch: epoch, token: token)
        }
    }

    private var programsWithMore: [ResumableProgram] {
        guard shownReader == currentReader else { return [] }
        return ResumableProgram.allCases.filter { program in
            (programFilter == nil || programFilter == program) && nextCursors[program] != nil
        }
    }

    package var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    package var canLoadMore: Bool {
        !isLoading && !programsWithMore.isEmpty
    }

    package var hasLoadMoreFailure: Bool {
        programsWithMore.contains { loadMoreFailures[$0] != nil }
    }

    package var sortOrder: ResumeConversationSortOrder {
        get { console.doneConversations.sortOrder }
        set {
            guard console.doneConversations.sortOrder != newValue else { return }
            console.doneConversations.sortOrder = newValue
            resetVisibleFrontier()
            scheduleFillHiddenDonePagesIfNeeded()
        }
    }

    package var hideDone: Bool {
        get { console.doneConversations.hideDone }
        set {
            guard console.doneConversations.hideDone != newValue else { return }
            console.doneConversations.hideDone = newValue
            resetVisibleFrontier()
            scheduleFillHiddenDonePagesIfNeeded()
        }
    }

    package var showsDirectoryInRow: Bool {
        sortOrder == .titleAscending || sortOrder == .program
    }

    package func isDone(_ listed: ListedConversation) -> Bool {
        guard let connection = selectedHostConnection else { return false }
        return console.doneConversations.isDone(listed.id, on: connection)
    }

    package func toggleDone(_ listed: ListedConversation) {
        guard let connection = selectedHostConnection else { return }
        console.doneConversations.toggleDone(listed.id, on: connection)
        if hideDone {
            if !hasUserExpanded {
                rebuildInitialFrontier()
            } else if groups.isEmpty {
                revealUnrevealedGroups()
            }
            scheduleFillHiddenDonePagesIfNeeded()
        }
    }

    package var hiddenDoneCount: Int {
        guard hideDone, let connection = selectedHostConnection else { return 0 }
        let doneIDs = console.doneConversations.doneIDs(on: connection)
        guard !doneIDs.isEmpty else { return 0 }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return unfilteredActiveConversations().count { listed in
            doneIDs.contains(listed.id) && (query.isEmpty || matches(listed, query))
        }
    }

    package var hasHiddenDoneConversations: Bool {
        hiddenDoneCount > 0
    }

    package var hasActiveDisplayCustomization: Bool {
        sortOrder != .recentActivity || hasHiddenDoneConversations
    }

    package func canLoadMore(for kind: ConversationGroup.Kind) -> Bool {
        guard sortOrder == .recentActivity, !isSearching, !isLoading else { return false }
        if !bufferedConversations(for: kind).isEmpty { return true }
        return !candidatePrograms(for: kind).isEmpty
    }

    package var canLoadMoreFolders: Bool {
        guard sortOrder == .recentActivity, !isSearching, !isLoading else { return false }
        return !unrevealedGroups().isEmpty || !programsWithMore.isEmpty
    }

    package func loadMore(for kind: ConversationGroup.Kind) {
        guard !isSearching, !isLoading, !isLoadingMore, canLoadMore(for: kind), loadMoreTask == nil else { return }
        lastLoadMoreTarget = .group(kind)
        loadMoreTask = Task { [weak self] in
            defer { self?.loadMoreTask = nil }
            await self?.performLoadMore(for: kind)
        }
    }

    package func loadMoreFolders() {
        guard !isSearching, !isLoading, !isLoadingMore, canLoadMoreFolders, loadMoreTask == nil else { return }
        lastLoadMoreTarget = .earlierFolders
        loadMoreTask = Task { [weak self] in
            defer { self?.loadMoreTask = nil }
            await self?.performLoadMoreFolders()
        }
    }

    package func retryFailures() {
        let hasInitialOrRefreshFailure = ResumableProgram.allCases.contains { program in
            if refreshFailures[program] != nil { return true }
            if case .failed = listings[program] { return true }
            return false
        }
        if hasInitialOrRefreshFailure {
            reload()
            return
        }
        guard !isLoadingMore, !isLoading else { return }
        loadMoreTask?.cancel()
        let target = lastLoadMoreTarget
        loadMoreTask = Task { [weak self] in
            defer { self?.loadMoreTask = nil }
            guard let self else { return }
            switch target {
            case .group(let kind):
                await self.performLoadMore(for: kind)
            case .earlierFolders:
                await self.performLoadMoreFolders()
            case nil:
                await self.loadMore()
            }
        }
    }

    package func loadMore() async {
        guard !isLoadingMore, !isLoading, let hostID = readerHostID, case .reads = availability else { return }
        guard !programsWithMore.isEmpty else { return }
        lastLoadMoreTarget = nil
        let epoch = console.resumeLists.epoch(on: hostID)
        loadMoreGeneration += 1
        let token = loadMoreGeneration
        isLoadingMore = true
        defer {
            if loadMoreGeneration == token { isLoadingMore = false }
        }
        var scans = 0
        while isCurrent(hostID, epoch), loadMoreGeneration == token {
            let targets = programsWithMore
            guard !targets.isEmpty, scans < Self.maxScanPagesPerTap else { return }
            scans += 1
            await fetchNextPage(for: targets, on: hostID, epoch: epoch, token: token)
            guard isCurrent(hostID, epoch), loadMoreGeneration == token else { return }
            if targets.contains(where: { loadMoreFailures[$0] != nil }) { return }
            if !(hideDone && !isSearching && groups.isEmpty) { return }
        }
    }

    private func performLoadMore(for kind: ConversationGroup.Kind) async {
        guard !isLoadingMore, !isLoading, let hostID = readerHostID, case .reads = availability else { return }
        let epoch = console.resumeLists.epoch(on: hostID)
        loadMoreGeneration += 1
        let token = loadMoreGeneration
        isLoadingMore = true
        loadingGroup = kind
        hasUserExpanded = true
        defer {
            if loadMoreGeneration == token {
                isLoadingMore = false
                loadingGroup = nil
            }
        }
        var scans = 0
        while isCurrent(hostID, epoch), loadMoreGeneration == token {
            let ready = eligibleBufferedConversations(for: kind)
            if !ready.isEmpty {
                let batch = ready.prefix(Self.groupPageSize).map(\.id)
                var current = revealedIDsByGroup[kind] ?? []
                var seen = Set(current)
                for id in batch where seen.insert(id).inserted {
                    current.append(id)
                }
                revealedIDsByGroup[kind] = current
                return
            }
            let targets = programsToAdvance(for: kind)
            if targets.isEmpty {
                let remaining = bufferedConversations(for: kind).prefix(Self.groupPageSize).map(\.id)
                if !remaining.isEmpty {
                    var current = revealedIDsByGroup[kind] ?? []
                    var seen = Set(current)
                    for id in remaining where seen.insert(id).inserted {
                        current.append(id)
                    }
                    revealedIDsByGroup[kind] = current
                }
                return
            }
            guard scans < Self.maxScanPagesPerTap else { return }
            scans += 1
            await fetchNextPage(for: targets, on: hostID, epoch: epoch, token: token)
            guard isCurrent(hostID, epoch), loadMoreGeneration == token else { return }
            if targets.contains(where: { loadMoreFailures[$0] != nil }) { return }
        }
    }

    private func performLoadMoreFolders() async {
        guard !isLoadingMore, !isLoading, let hostID = readerHostID, case .reads = availability else { return }
        let epoch = console.resumeLists.epoch(on: hostID)
        loadMoreGeneration += 1
        let token = loadMoreGeneration
        isLoadingMore = true
        isLoadingMoreFolders = true
        hasUserExpanded = true
        defer {
            if loadMoreGeneration == token {
                isLoadingMore = false
                isLoadingMoreFolders = false
            }
        }
        var scans = 0
        while isCurrent(hostID, epoch), loadMoreGeneration == token {
            if revealUnrevealedGroups() {
                return
            }
            let targets = programsWithMore
            guard !targets.isEmpty, scans < Self.maxScanPagesPerTap else { return }
            scans += 1
            await fetchNextPage(for: targets, on: hostID, epoch: epoch, token: token)
            guard isCurrent(hostID, epoch), loadMoreGeneration == token else { return }
            if targets.contains(where: { loadMoreFailures[$0] != nil }) { return }
        }
    }

    private var needsHiddenDoneBackfill: Bool {
        hideDone && !isSearching && !isLoading && groups.isEmpty && !programsWithMore.isEmpty && !hasLoadMoreFailure
    }

    private func beginHiddenDoneBackfill() -> Int {
        loadMoreGeneration += 1
        let token = loadMoreGeneration
        lastLoadMoreTarget = sortOrder == .recentActivity ? .earlierFolders : nil
        isLoadingMore = true
        if sortOrder == .recentActivity {
            isLoadingMoreFolders = true
        }
        return token
    }

    private func scheduleFillHiddenDonePagesIfNeeded() {
        guard needsHiddenDoneBackfill, !isLoadingMore, loadMoreTask == nil,
            let hostID = readerHostID, case .reads = availability
        else { return }
        let epoch = console.resumeLists.epoch(on: hostID)
        let token = beginHiddenDoneBackfill()
        loadMoreTask = Task { [weak self] in
            defer { self?.loadMoreTask = nil }
            await self?.performFillHiddenDonePages(on: hostID, epoch: epoch, token: token)
        }
    }

    private func performFillHiddenDonePages(on hostID: Host.ID, epoch: UInt64, token: Int) async {
        defer {
            if loadMoreGeneration == token {
                isLoadingMore = false
                isLoadingMoreFolders = false
            }
        }
        var scans = 0
        while isCurrent(hostID, epoch), loadMoreGeneration == token, hideDone, !isSearching {
            if !hasUserExpanded {
                rebuildInitialFrontier()
            } else if groups.isEmpty {
                revealUnrevealedGroups()
            }
            guard groups.isEmpty else { return }
            let targets = programsWithMore
            guard !targets.isEmpty, scans < Self.maxScanPagesPerTap else { return }
            scans += 1
            await fetchNextPage(for: targets, on: hostID, epoch: epoch, token: token)
            guard isCurrent(hostID, epoch), loadMoreGeneration == token else { return }
            if targets.contains(where: { loadMoreFailures[$0] != nil }) { return }
        }
    }

    @discardableResult
    private func revealUnrevealedGroups() -> Bool {
        let pending = unrevealedGroups()
        guard !pending.isEmpty else { return false }
        let existing = Set(revealedGroupOrder)
        for group in pending {
            if !existing.contains(group.kind) {
                revealedGroupOrder.append(group.kind)
            }
            revealedIDsByGroup[group.kind] = initialRevealedIDs(for: group.conversations)
        }
        return true
    }

    private func fetchNextPage(
        for targets: [ResumableProgram], on hostID: Host.ID, epoch: UInt64, token: Int
    ) async {
        let cursors = Dictionary(uniqueKeysWithValues: targets.compactMap { program in
            nextCursors[program].map { (program, $0) }
        })
        guard !cursors.isEmpty else { return }
        for program in targets { loadMoreFailures[program] = nil }
        let reader = HostConversationReader(files: console.chatHostFiles(for: hostID))
        let scanned = await reader.scannedConversations(of: targets, after: cursors)
        for (program, result) in scanned {
            append(program, with: result, on: hostID, epoch: epoch, token: token)
        }
        guard isCurrent(hostID, epoch), loadMoreGeneration == token else { return }
        await withTaskGroup(of: Void.self) { group in
            for program in targets where scanned[program] == nil {
                let cursor = cursors[program]
                group.addTask { [weak self] in
                    let result: Result<ConversationPage, any Error>
                    do {
                        result = .success(try await reader.conversations(of: program, after: cursor))
                    } catch {
                        result = .failure(error)
                    }
                    await self?.append(program, with: result, on: hostID, epoch: epoch, token: token)
                }
            }
        }
    }

    private func resetVisibleFrontier() {
        loadMoreGeneration += 1
        loadMoreTask?.cancel()
        loadMoreTask = nil
        isLoadingMore = false
        loadingGroup = nil
        isLoadingMoreFolders = false
        hasUserExpanded = false
        lastLoadMoreTarget = nil
        rebuildInitialFrontier()
    }

    private func rebuildInitialFrontier() {
        let grouped = Self.grouped(activeConversations())
        revealedGroupOrder = grouped.map(\.kind)
        var nextRevealed: [ConversationGroup.Kind: [ListedConversation.ID]] = [:]
        for group in grouped {
            nextRevealed[group.kind] = initialRevealedIDs(for: group.conversations)
        }
        revealedIDsByGroup = nextRevealed
    }

    private func mergeFreshFirstPageIntoFrontier(_ firstPage: [ListedConversation]) {
        guard !firstPage.isEmpty else { return }
        let knownOrder = Set(revealedGroupOrder)
        for listed in firstPage {
            guard programFilter == nil || programFilter == listed.conversation.program else { continue }
            let kind = Self.groupKind(of: listed)
            guard knownOrder.contains(kind) else { continue }
            var ids = revealedIDsByGroup[kind] ?? []
            guard !ids.contains(listed.id) else { continue }
            ids.insert(listed.id, at: 0)
            revealedIDsByGroup[kind] = ids
        }
    }

    private func initialRevealedIDs(for conversations: [ListedConversation]) -> [ListedConversation.ID] {
        let watermark = groupWatermark(for: conversations)
        let eligible: [ListedConversation] =
            if let watermark {
                conversations.filter { ($0.conversation.modified ?? .distantPast) >= watermark }
            } else {
                conversations
            }
        let chosen = eligible.isEmpty ? conversations : eligible
        return Array(chosen.prefix(Self.groupPageSize)).map(\.id)
    }

    private func groupWatermark(for conversations: [ListedConversation]) -> Date? {
        let presentPrograms = Set(conversations.map(\.conversation.program))
        return programsWithMore
            .filter { presentPrograms.contains($0) }
            .compactMap { nextCursors[$0].map { Date(timeIntervalSince1970: TimeInterval($0.modified)) } }
            .max()
    }

    private func candidatePrograms(for kind: ConversationGroup.Kind) -> [ResumableProgram] {
        programsWithMore.filter { program in
            switch kind {
            case .antigravity: !program.keepsDirectory
            case .directory, .noDirectory: program.keepsDirectory
            case .all: true
            case .program(let target): program == target
            }
        }
    }

    private func bufferedConversations(for kind: ConversationGroup.Kind) -> [ListedConversation] {
        let revealed = Set(revealedIDsByGroup[kind] ?? [])
        return activeConversations().filter { listed in
            Self.groupKind(of: listed) == kind && !revealed.contains(listed.id)
        }
    }

    private func eligibleBufferedConversations(for kind: ConversationGroup.Kind) -> [ListedConversation] {
        let buffered = bufferedConversations(for: kind)
        guard !buffered.isEmpty else { return [] }
        let groupItems = activeConversations().filter { Self.groupKind(of: $0) == kind }
        guard let watermark = groupWatermark(for: groupItems) else { return buffered }
        return buffered.filter { ($0.conversation.modified ?? .distantPast) >= watermark }
    }

    private func programsToAdvance(for kind: ConversationGroup.Kind) -> [ResumableProgram] {
        let candidates = candidatePrograms(for: kind)
        guard candidates.count > 1 else { return candidates }
        let buffered = bufferedConversations(for: kind)
        guard !buffered.isEmpty else { return candidates }
        let newestCursorTime = candidates.compactMap { nextCursors[$0]?.modified }.max()
        guard let newestCursorTime else { return candidates }
        let blocking = candidates.filter { nextCursors[$0]?.modified == newestCursorTime }
        return blocking.isEmpty ? candidates : blocking
    }

    private func unrevealedGroups() -> [ConversationGroup] {
        let active = activeConversations()
        let activeIDs = Set(active.map(\.id))
        let visibleKinds = Set(revealedGroupOrder.filter { kind in
            (revealedIDsByGroup[kind] ?? []).contains { activeIDs.contains($0) }
        })
        return Self.grouped(active).filter { !visibleKinds.contains($0.kind) }
    }

    private func unfilteredActiveConversations() -> [ListedConversation] {
        ResumableProgram.allCases
            .filter { programFilter == nil || programFilter == $0 }
            .flatMap { program -> [ListedConversation] in
                guard case .listed(let conversations) = listings[program] else { return [] }
                return conversations
            }
            .sorted(by: Self.isNewer)
    }

    private func activeConversations() -> [ListedConversation] {
        let all = unfilteredActiveConversations()
        guard hideDone, let connection = selectedHostConnection else { return all }
        let doneIDs = console.doneConversations.doneIDs(on: connection)
        guard !doneIDs.isEmpty else { return all }
        return all.filter { !doneIDs.contains($0.id) }
    }

    private static func grouped(_ conversations: [ListedConversation]) -> [ConversationGroup] {
        var order: [ConversationGroup.Kind] = []
        var members: [ConversationGroup.Kind: [ListedConversation]] = [:]
        for listed in conversations {
            let kind = Self.groupKind(of: listed)
            if members[kind] == nil { order.append(kind) }
            members[kind, default: []].append(listed)
        }
        return order.map { ConversationGroup(kind: $0, conversations: members[$0] ?? []) }
    }

    private func finish(
        _ program: ResumableProgram, with result: Result<ConversationPage, any Error>, on hostID: Host.ID,
        epoch: UInt64, scan: UInt64
    ) {
        guard isCurrent(hostID, epoch) else { return }
        defer {
            if programFilter == program, !programsWithConversations.contains(program) { programFilter = nil }
        }
        switch result {
        case .success(let page):
            console.resumeLists.keep(page, of: program, on: hostID, epoch: epoch, scan: scan)
            if pagedPrograms.contains(program), case .listed(let existing) = readListings[program] {
                show(Self.mergingFirstPage(page.conversations, onto: existing), of: program)
            } else {
                show(page.conversations, of: program)
                nextCursors[program] = page.hasMore ? page.nextCursor : nil
            }
            if hasUserExpanded {
                mergeFreshFirstPageIntoFrontier(page.conversations)
            } else {
                rebuildInitialFrontier()
            }
        case .failure(let error):
            if case .listed = readListings[program] {
                refreshFailures[program] = Self.message(for: error)
            } else {
                readListings[program] = .failed(Self.message(for: error))
                nextCursors[program] = nil
                if !hasUserExpanded {
                    rebuildInitialFrontier()
                }
            }
        }
    }

    private func append(
        _ program: ResumableProgram, with result: Result<ConversationPage, any Error>, on hostID: Host.ID,
        epoch: UInt64, token: Int
    ) {
        guard isCurrent(hostID, epoch), loadMoreGeneration == token else { return }
        switch result {
        case .success(let page):
            pagedPrograms.insert(program)
            let existing: [ListedConversation] =
                if case .listed(let rows) = readListings[program] { rows } else { [] }
            show(Self.appendingPage(page.conversations, to: existing), of: program)
            nextCursors[program] = page.hasMore ? page.nextCursor : nil
            loadMoreFailures[program] = nil
        case .failure(let error):
            loadMoreFailures[program] = Self.message(for: error)
        }
    }

    private static func isNewer(_ lhs: ListedConversation, than rhs: ListedConversation) -> Bool {
        let leftTime = lhs.conversation.modified ?? .distantPast
        let rightTime = rhs.conversation.modified ?? .distantPast
        if leftTime != rightTime { return leftTime > rightTime }
        return lhs.conversation.sessionID > rhs.conversation.sessionID
    }

    private static func appendingPage(
        _ incoming: [ListedConversation], to existing: [ListedConversation]
    ) -> [ListedConversation] {
        var seen = Set(existing.map(\.id))
        var combined = existing
        for row in incoming where seen.insert(row.id).inserted {
            combined.append(row)
        }
        return combined.sorted(by: isNewer)
    }

    private static func mergingFirstPage(
        _ firstPage: [ListedConversation], onto existing: [ListedConversation]
    ) -> [ListedConversation] {
        var seen: Set<ListedConversation.ID> = []
        var combined: [ListedConversation] = []
        for row in firstPage where seen.insert(row.id).inserted {
            combined.append(row)
        }
        for row in existing where seen.insert(row.id).inserted {
            combined.append(row)
        }
        return combined.sorted(by: isNewer)
    }

    package var detailsKey: DetailsKey {
        DetailsKey(
            connection: selectedHostConnection, readerHostID: readerHostID, readerEpoch: currentReader?.epoch ?? 0)
    }

    /// The Agents that have a conversation open, on every Server of the Host.
    private func conversationHolders() async -> [ResumableConversation.ID: ConsoleAgent] {
        var found: [ResumableConversation.ID: ConsoleAgent] = [:]
        for server in serversForSelectedHost {
            for (id, agent) in await console.conversationHolders(on: server.id) where found[id] == nil {
                found[id] = agent
            }
        }
        return found
    }

    package func loadDetails() async {
        guard let connection = selectedHostConnection else { return }
        let found = await conversationHolders()
        guard !Task.isCancelled, selectedHostConnection == connection else { return }
        holders = found
        guard let hostID = readerHostID else { return }
        let epoch = console.resumeLists.epoch(on: hostID)
        let home = try? await console.chatHostFiles(for: hostID).home()
        guard isCurrent(hostID, epoch) else { return }
        // A read that fails keeps what the last list showed.
        if let home {
            self.home = home
            console.resumeLists.keep(home: home, on: hostID, epoch: epoch)
        }
        let accounts = console.hostAccountsStore(for: hostID)
        try? await accounts.load()
        guard isCurrent(hostID, epoch) else { return }
        var names: [String: String] = [:]
        for program in ResumableProgram.allCases {
            for account in accounts.file.accounts(for: program.agentKind) {
                names[Self.trimmed(account.directory)] = account.name
            }
        }
        accountNames = names
        console.resumeLists.keep(accountNames: names, on: hostID, epoch: epoch)
    }

    package func reload() {
        pagedPrograms = []
        nextCursors = [:]
        loadMoreFailures = [:]
        revealedGroupOrder = []
        revealedIDsByGroup = [:]
        hasUserExpanded = false
        lastLoadMoreTarget = nil
        loadMoreGeneration += 1
        loadMoreTask?.cancel()
        loadMoreTask = nil
        isLoadingMore = false
        loadingGroup = nil
        isLoadingMoreFolders = false
        loadGeneration += 1
    }

    private static func message(for error: any Error) -> String {
        if let failure = error as? TransportError { return failure.presentation.message }
        if let failure = error as? ChatSourceUnavailable { return failure.reason.explanation }
        return error.localizedDescription
    }

    private static func trimmed(_ directory: String) -> String {
        var directory = directory
        while directory.count > 1, directory.hasSuffix("/") { directory.removeLast() }
        return directory
    }

    package var isLoading: Bool { listings.values.contains(.loading) }

    package struct ProgramFailure: Identifiable, Equatable {
        package let program: ResumableProgram
        package let message: String

        package var id: ResumableProgram { program }

        package init(
            program: ResumableProgram,
            message: String
        ) {
            self.program = program
            self.message = message
        }
    }

    package var failures: [ProgramFailure] {
        ResumableProgram.allCases.compactMap { program in
            let loadMoreFailure = (programFilter == nil || programFilter == program) ? loadMoreFailures[program] : nil
            if let message = refreshFailures[program] ?? loadMoreFailure {
                return ProgramFailure(program: program, message: message)
            }
            guard case .failed(let message) = listings[program] else { return nil }
            return ProgramFailure(program: program, message: message)
        }
    }

    package var programsWithConversations: [ResumableProgram] {
        ResumableProgram.allCases.filter { program in
            guard case .listed(let conversations) = listings[program] else { return false }
            return !conversations.isEmpty
        }
    }

    package var hasConversations: Bool { !programsWithConversations.isEmpty }

    package var groups: [ConversationGroup] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let all = activeConversations()
        let filtered = query.isEmpty ? all : all.filter { matches($0, query) }
        switch sortOrder {
        case .recentActivity:
            if !query.isEmpty {
                return Self.grouped(filtered)
            }
            guard !revealedGroupOrder.isEmpty else {
                return Self.grouped(filtered)
            }
            let byID = Dictionary(filtered.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            return revealedGroupOrder.compactMap { kind in
                let rows = (revealedIDsByGroup[kind] ?? []).compactMap { byID[$0] }
                guard !rows.isEmpty else { return nil }
                return ConversationGroup(kind: kind, conversations: rows)
            }
        case .titleAscending:
            let sorted = filtered.sorted { lhs, rhs in
                let comparison = title(of: lhs).localizedStandardCompare(title(of: rhs))
                if comparison != .orderedSame { return comparison == .orderedAscending }
                return Self.isNewer(lhs, than: rhs)
            }
            return sorted.isEmpty ? [] : [ConversationGroup(kind: .all, conversations: sorted)]
        case .directoryAscending:
            return Self.grouped(filtered).sorted { lhs, rhs in
                compareDirectoryKinds(lhs.kind, rhs.kind)
            }
        case .program:
            var byProgram: [ResumableProgram: [ListedConversation]] = [:]
            for listed in filtered {
                byProgram[listed.conversation.program, default: []].append(listed)
            }
            let orderedPrograms = byProgram.keys.sorted {
                $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
            }
            return orderedPrograms.compactMap { program in
                guard let rows = byProgram[program], !rows.isEmpty else { return nil }
                return ConversationGroup(kind: .program(program), conversations: rows)
            }
        }
    }

    private func compareDirectoryKinds(
        _ lhs: ConversationGroup.Kind,
        _ rhs: ConversationGroup.Kind
    ) -> Bool {
        switch (lhs, rhs) {
        case (.directory(let left), .directory(let right)):
            let leftName = RemoteHostPath.lastComponent(of: left)
            let rightName = RemoteHostPath.lastComponent(of: right)
            let nameOrder = leftName.localizedStandardCompare(rightName)
            if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
            return displayPath(left).localizedStandardCompare(displayPath(right)) == .orderedAscending
        case (.directory, _):
            return true
        case (_, .directory):
            return false
        case (.antigravity, .noDirectory):
            return true
        default:
            return false
        }
    }

    private static func groupKind(of listed: ListedConversation) -> ConversationGroup.Kind {
        guard listed.conversation.program.keepsDirectory else { return .antigravity }
        guard let directory = listed.conversation.directory else { return .noDirectory }
        return .directory(trimmed(directory))
    }

    package func title(of listed: ListedConversation) -> String {
        if let title = listed.conversation.title, !title.isEmpty { return title }
        if let title = readTitles[listed.id], !title.isEmpty { return title }
        return ChatCandidateCopy.untitledConversation(listed.conversation.sessionID)
    }

    package func readTitle(of listed: ListedConversation) async {
        guard let hostID = readerHostID else { return }
        await readTitle(of: listed, on: hostID, epoch: console.resumeLists.epoch(on: hostID))
    }

    /// `hostID` and `epoch` are the Server entry the title search began on:
    /// a read that starts after the sheet moved on asks it of no other Host.
    private func readTitle(of listed: ListedConversation, on hostID: Host.ID, epoch: UInt64) async {
        guard isCurrent(hostID, epoch), listed.conversation.title?.isEmpty != false, readTitles[listed.id] == nil,
            listed.conversation.program != .amp, let host = hosts.first(where: { $0.id == hostID }),
            let adapter = console.chatTranscriptAdapter(for: listed.conversation.program.chatProgram)
        else { return }
        let reference = ConversationReference(
            program: listed.conversation.program.chatProgram, sessionID: listed.conversation.sessionID)
        let title = await ChatSwitchList.readTitle(
            reference,
            cacheKey: ChatCacheKey(hostID: hostID, socketLocation: host.socketLocation, reference: reference),
            files: console.chatHostFiles(for: hostID), adapter: adapter,
            transcriptRoot: listed.root.isEmpty ? nil : listed.root,
            directories: listed.conversation.directory.map { [$0] } ?? [], context: ChatProjectionContext(),
            now: { Date() })
        guard isCurrent(hostID, epoch) else { return }
        // A title read for a row that changed meanwhile is that row's no more.
        let isListed: Bool
        if case .listed(let rows) = readListings[listed.conversation.program] { isListed = rows.contains(listed) } else { isListed = false }
        let isBookmarked = selectedHostConnection.map { console.bookmarks.isBookmarked(listed.id, on: $0) } ?? false
        let isStashed = selectedHostConnection.map { console.stashes.contains(listed.id, on: $0) } ?? false
        guard isListed || isBookmarked || isStashed else { return }
        readTitles[listed.id] = title ?? ""
        if let title, !title.isEmpty { console.resumeLists.keep(title: title, of: listed, on: hostID, epoch: epoch) }
    }

    package var searchesUntitled: Bool {
        (isSearching || sortOrder == .titleAscending) && !isLoading
    }

    private var untitledConversations: [ListedConversation] {
        ResumableProgram.allCases
            .filter { programFilter == nil || programFilter == $0 }
            .flatMap { program -> [ListedConversation] in
                guard case .listed(let conversations) = listings[program] else { return [] }
                return conversations
            }
            .filter { $0.conversation.title?.isEmpty != false }
            .sorted(by: Self.isNewer)
    }

    /// What the title search reads for: nil when there is none to run, and
    /// otherwise the reading Server and its untitled rows, so rows a scan
    /// brings behind a list already showing are read too.
    package var untitledSearchKey: UntitledSearchKey? {
        guard searchesUntitled else { return nil }
        return UntitledSearchKey(hostID: readerHostID, untitled: untitledConversations)
    }

    package func readUntitledTitles() async {
        guard searchesUntitled, let hostID = readerHostID else {
            isReadingTitles = false
            return
        }
        let epoch = console.resumeLists.epoch(on: hostID)
        var pending = untitledConversations.filter { readTitles[$0.id] == nil }[...]
        isReadingTitles = !pending.isEmpty
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<Self.concurrentTitleReads {
                guard let listed = pending.popFirst() else { break }
                group.addTask { await self.readTitle(of: listed, on: hostID, epoch: epoch) }
            }
            while await group.next() != nil, isCurrent(hostID, epoch), let listed = pending.popFirst() {
                group.addTask { await self.readTitle(of: listed, on: hostID, epoch: epoch) }
            }
        }
        if !Task.isCancelled { isReadingTitles = false }
    }

    private static let concurrentTitleReads = 4

    package func displayPath(_ path: String) -> String {
        RemoteHostPath.abbreviatingHome(path, home: home)
    }

    package func accountName(of listed: ListedConversation) -> String? {
        guard let directory = listed.conversation.accountDirectory else { return nil }
        return accountNames[Self.trimmed(directory)] ?? displayPath(directory)
    }

    package func holder(of listed: ListedConversation) -> ConsoleAgent? {
        holders[listed.id]
    }

    private func matches(_ listed: ListedConversation, _ query: String) -> Bool {
        [
            title(of: listed), listed.conversation.directory.map(displayPath), accountName(of: listed),
            listed.conversation.program.displayName, listed.conversation.sessionID,
        ]
        .compactMap { $0 }
        .contains { $0.localizedStandardContains(query) }
    }


    package enum BookmarkTranscript: Equatable, Sendable {
        case unchecked
        case present
        case missing
    }

    package struct BookmarkedRow: Identifiable, Equatable {
        package let listed: ListedConversation
        package let transcript: BookmarkTranscript

        package var id: ListedConversation.ID { listed.id }
        package var isMissing: Bool { transcript == .missing }
    }

    package struct BookmarkCheckKey: Hashable {
        package let hostID: Host.ID
        package let epoch: UInt64
        package let unlisted: [ResumableConversation.ID]
    }

    package var bookmarkedStore: BookmarkedConversationStore { console.bookmarks }

    package var hasBookmarks: Bool {
        guard let connection = selectedHostConnection else { return false }
        return !console.bookmarks.bookmarks(on: connection).isEmpty
    }

    package var bookmarkedRows: [BookmarkedRow] {
        guard let connection = selectedHostConnection else { return [] }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let listedNow = Dictionary(
            listedRows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return console.bookmarks.bookmarks(on: connection).compactMap { bookmark -> BookmarkedRow? in
            guard let saved = bookmark.conversation else { return nil }
            guard programFilter == nil || programFilter == saved.program else { return nil }
            let row: ListedConversation
            let transcript: BookmarkTranscript
            if let live = listedNow[bookmark.id] {
                row = live
                transcript = .present
            } else {
                row = Self.unlistedBookmarkRow(saved)
                transcript = bookmarkTranscripts[bookmark.id] ?? .unchecked
            }
            guard query.isEmpty || matches(row, query) else { return nil }
            return BookmarkedRow(listed: row, transcript: transcript)
        }
    }

    private var listedRows: [ListedConversation] {
        ResumableProgram.allCases.flatMap { program -> [ListedConversation] in
            guard case .listed(let conversations) = listings[program] else { return [] }
            return conversations
        }
    }

    package func isBookmarked(_ listed: ListedConversation) -> Bool {
        guard let connection = selectedHostConnection else { return false }
        return console.bookmarks.isBookmarked(listed.id, on: connection)
    }

    package func toggleBookmark(_ listed: ListedConversation) {
        guard let connection = selectedHostConnection else { return }
        if console.bookmarks.isBookmarked(listed.id, on: connection) {
            console.bookmarks.remove(listed.id, on: connection)
        } else {
            var conversation = listed.conversation
            if conversation.title?.isEmpty != false, let read = readTitles[listed.id], !read.isEmpty {
                conversation.title = read
            }
            console.bookmarks.add(conversation, on: connection)
        }
    }

    package func removeBookmark(_ listed: ListedConversation) {
        guard let connection = selectedHostConnection else { return }
        console.bookmarks.remove(listed.id, on: connection)
        bookmarkTranscripts[listed.id] = nil
    }

    package func bookmarkTitle(of row: BookmarkedRow) -> String {
        title(of: row.listed)
    }

    package var bookmarkCheckKey: BookmarkCheckKey? {
        guard let hostID = readerHostID, !isLoading, let connection = selectedHostConnection else { return nil }
        let listedIDs = Set(listedRows.map(\.id))
        let unlisted = console.bookmarks.bookmarks(on: connection).map(\.id).filter { !listedIDs.contains($0) }
        guard !unlisted.isEmpty else { return nil }
        return BookmarkCheckKey(hostID: hostID, epoch: console.resumeLists.epoch(on: hostID), unlisted: unlisted)
    }

    package func checkBookmarkedTranscripts() async {
        guard let key = bookmarkCheckKey, let connection = selectedHostConnection else { return }
        let unlisted = Set(key.unlisted)
        let rows = console.bookmarks.bookmarks(on: connection).compactMap { bookmark -> ListedConversation? in
            guard unlisted.contains(bookmark.id), let saved = bookmark.conversation else { return nil }
            return Self.unlistedBookmarkRow(saved)
        }
        for listed in rows where bookmarkTranscripts[listed.id] != .present {
            let result = await preview(listed)
            guard !Task.isCancelled, isCurrent(key.hostID, key.epoch) else { return }
            switch result {
            case .missing: bookmarkTranscripts[listed.id] = .missing
            case .conversation: bookmarkTranscripts[listed.id] = .present
            case .unreadable: break
            }
        }
    }

    package func readBookmarkTitle(of row: BookmarkedRow) async {
        guard row.listed.conversation.title?.isEmpty != false, !row.isMissing else { return }
        await readTitle(of: row.listed)
    }

    private static func unlistedBookmarkRow(_ saved: ResumableConversation) -> ListedConversation {
        let root = ConsoleStore.resumeTranscriptRoot(
            for: saved.program.chatProgram, accountDirectory: saved.accountDirectory) ?? ""
        return ListedConversation(conversation: saved, root: root)
    }

    package func preview(_ listed: ListedConversation) async -> ChatCandidatePreview {
        let program = listed.conversation.program.chatProgram
        if program == .amp {
            return .unreadable(
                String(localized: "Heeler reads an Amp thread through the Amp that has it open, so this one shows once it resumes."))
        }
        guard let hostID = readerHostID, let host = hosts.first(where: { $0.id == hostID }),
            let adapter = console.chatTranscriptAdapter(for: program)
        else { return .unreadable(String(localized: "Heeler can't read this conversation on this Host.")) }
        let reference = ConversationReference(program: program, sessionID: listed.conversation.sessionID)
        var files = console.chatHostFiles(for: hostID)
        if program == .opencode, let query = files.queryOpenCode {
            files.queryOpenCode = { sent in
                var closed = sent
                closed.readsClosedStore = true
                return try await query(closed)
            }
        }
        return await ChatCandidatePreview.read(
            reference,
            cacheKey: ChatCacheKey(hostID: hostID, socketLocation: host.socketLocation, reference: reference),
            files: files, adapter: adapter, transcriptRoot: listed.root.isEmpty ? nil : listed.root,
            directories: listed.conversation.directory.map { [$0] } ?? [], context: ChatProjectionContext(),
            reportsMissing: true, now: { Date() })
    }

    package var isResuming: Bool {
        switch resumeState {
        case .resuming, .started: true
        default: false
        }
    }

    package func placement(for listed: ListedConversation) -> ResumePlacement? {
        guard let selectedServerID else { return nil }
        return console.resumePlacement(for: listed.conversation, on: selectedServerID, home: home)
    }

    package var workspaces: [ConsoleWorkspace] {
        guard let selectedServerID else { return [] }
        return console.workspaces(for: selectedServerID)
            .sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
    }

    package func workspaceLabel(_ id: String) -> String? {
        guard let selectedServerID else { return nil }
        return console.workspaces(for: selectedServerID).first { $0.id == id }?.label
    }

    package var defaultWorkspaceID: String? {
        guard let selectedServerID else { return nil }
        let ids = workspaces.map(\.id)
        if let remembered = recents.workspaceID(for: selectedServerID), ids.contains(remembered) { return remembered }
        return ids.first
    }

    package func resetResumeState() {
        resumeState = .idle
    }

    package func cancelDirectoryRecreation() {
        guard case .confirmingDirectory = resumeState else { return }
        resumeState = .idle
    }

    private func directoryIsMissing(_ directory: String, on hostID: Host.ID) async -> Bool {
        do {
            return try await console.chatHostFiles(for: hostID).status(directory) == nil
        } catch {
            return false
        }
    }

    package func resume(
        _ listed: ListedConversation, inWorkspace workspaceID: String? = nil, newWorkspaceDirectory: String? = nil,
        recreatingDirectory: Bool = false
    ) async {
        guard let hostID = selectedServerID, launchProblem == nil, !isResuming else { return }
        let kind = listed.conversation.program.agentKind
        resumeState = .resuming(listed.id)
        // The list can show before the sheet knows which Agents hold its
        // conversations, and an Agent can open one after. Asking again here
        // opens that Agent instead of starting a second on the conversation.
        let open = await conversationHolders()
        guard resumeState == .resuming(listed.id) else { return }
        // The Server it was to start on went away meanwhile: let the user
        // tap Resume again on the one now picked.
        guard selectedServerID == hostID else {
            resumeState = .idle
            return
        }
        if let holder = open[listed.id] {
            holders = open
            resumeState = .started(holder.id)
            return
        }
        do {
            let placement: ResumePlacement
            if listed.conversation.program.keepsDirectory {
                guard let resolved = console.resumePlacement(for: listed.conversation, on: hostID, home: home) else {
                    resumeState = .idle
                    return
                }
                if let directory = resolved.directory {
                    if recreatingDirectory {
                        try await console.makeRemoteDirectory(at: directory, on: hostID)
                    } else if await directoryIsMissing(directory, on: hostID) {
                        guard resumeState == .resuming(listed.id), selectedServerID == hostID else { return }
                        resumeState = .confirmingDirectory(listed.id, directory)
                        return
                    }
                }
                placement = resolved
            } else if let workspaceID, let workspace = console.workspaces(for: hostID).first(where: { $0.id == workspaceID }) {
                placement = .workspace(id: workspaceID, directory: workspace.launchDirectory ?? workspace.checkoutPath)
            } else if let newWorkspaceDirectory {
                placement = .newWorkspace(directory: newWorkspaceDirectory)
            } else {
                placement = .newWorkspace(directory: try await console.remoteHomeDirectory(on: hostID))
            }
            let agent = try await console.resume(listed.conversation, at: placement, on: hostID)
            recents.rememberHost(hostID)
            if case .workspace(let id, _) = placement {
                recents.rememberWorkspace(id, for: hostID)
            } else {
                recents.rememberWorkspace(agent.workspaceID, for: hostID)
            }
            let startedID = ConsoleAgent.ID(hostID: hostID, paneID: agent.paneID)
            await console.waitForAgent(startedID)
            if let exit = console.programExit(of: startedID) {
                resumeState = .failed(
                    listed.id, StartAgentStore.launchFailureMessage(for: ProgramEndedAtLaunch(exit: exit), starting: kind))
            } else {
                if let connection = selectedHostConnection {
                    console.doneConversations.unmarkDone(listed.id, on: connection)
                }
                resumeState = .started(startedID)
            }
        } catch {
            resumeState = .failed(listed.id, StartAgentStore.launchFailureMessage(for: error, starting: kind))
        }
    }
}

/// The last Resume list read through each Server entry (`Host.ID`), in
/// memory only, so the sheet can show it again while it scans. A program holds at most `HostConversationReader.limit`
/// rows, and a title is kept only while its row is.
///
/// A read keeps what it found only for the Host entry it began on: `epoch`
/// moves when the Console replaces or removes that entry, and every `keep`
/// names the epoch its read began at.
@MainActor
@Observable
package final class ResumeListCache {
    private struct HostLists {
        var conversations: [ResumableProgram: [ListedConversation]] = [:]
        var nextCursors: [ResumableProgram: ConversationPageCursor] = [:]
        var titles: [ResumableConversation.ID: String] = [:]
        var home: String?
        var accountNames: [String: String] = [:]
    }

    @ObservationIgnored private var hosts: [Host.ID: HostLists] = [:]
    private var epochs: [Host.ID: UInt64] = [:]
    @ObservationIgnored private var lastScan: UInt64 = 0
    /// The scan each kept list came from. It outlives `removeAll`, so a scan
    /// older than one already kept stays out after a memory warning too.
    @ObservationIgnored private var keptScans: [Host.ID: [ResumableProgram: UInt64]] = [:]

    package init() {}

    package func epoch(on hostID: Host.ID) -> UInt64 {
        epochs[hostID] ?? 0
    }

    /// Numbers a scan as it starts. Two windows can scan one Host at once,
    /// and the list kept is the one whose scan started last.
    package func beginScan() -> UInt64 {
        lastScan += 1
        return lastScan
    }

    package func conversations(on hostID: Host.ID) -> [ResumableProgram: [ListedConversation]] {
        hosts[hostID]?.conversations ?? [:]
    }

    package func nextCursors(on hostID: Host.ID) -> [ResumableProgram: ConversationPageCursor] {
        hosts[hostID]?.nextCursors ?? [:]
    }

    package func titles(on hostID: Host.ID) -> [ResumableConversation.ID: String] {
        hosts[hostID]?.titles ?? [:]
    }

    package func home(on hostID: Host.ID) -> String? {
        hosts[hostID]?.home
    }

    package func accountNames(on hostID: Host.ID) -> [String: String] {
        hosts[hostID]?.accountNames ?? [:]
    }

    package func keep(
        _ conversations: [ListedConversation], of program: ResumableProgram, on hostID: Host.ID, epoch: UInt64,
        scan: UInt64
    ) {
        keep(ConversationPage(conversations: conversations), of: program, on: hostID, epoch: epoch, scan: scan)
    }

    package func keep(
        _ page: ConversationPage, of program: ResumableProgram, on hostID: Host.ID, epoch: UInt64,
        scan: UInt64
    ) {
        guard epoch == self.epoch(on: hostID), scan >= keptScans[hostID]?[program] ?? 0 else { return }
        keptScans[hostID, default: [:]][program] = scan
        var lists = hosts[hostID] ?? HostLists()
        let before = Set(lists.conversations[program] ?? [])
        let changed = Set(page.conversations.filter { !before.contains($0) }.map(\.id))
        lists.conversations[program] = page.conversations
        lists.nextCursors[program] = page.hasMore ? page.nextCursor : nil
        let listed = Set(lists.conversations.values.joined().map(\.id))
        lists.titles = lists.titles.filter { listed.contains($0.key) && !changed.contains($0.key) }
        hosts[hostID] = lists
    }

    package func keep(home: String, on hostID: Host.ID, epoch: UInt64) {
        guard epoch == self.epoch(on: hostID) else { return }
        hosts[hostID, default: HostLists()].home = home
    }

    package func keep(accountNames: [String: String], on hostID: Host.ID, epoch: UInt64) {
        guard epoch == self.epoch(on: hostID) else { return }
        hosts[hostID, default: HostLists()].accountNames = accountNames
    }

    /// Keeps a title only for the row as it was read: one read for a row that
    /// another scan has since replaced is not that row's title.
    package func keep(title: String, of row: ListedConversation, on hostID: Host.ID, epoch: UInt64) {
        guard epoch == self.epoch(on: hostID),
            hosts[hostID]?.conversations[row.conversation.program]?.contains(row) == true
        else { return }
        hosts[hostID]?.titles[row.id] = title
    }

    /// The Host's entry was removed or replaced: reads still out for it keep nothing.
    package func removeHost(_ hostID: Host.ID) {
        hosts[hostID] = nil
        keptScans[hostID] = nil
        epochs[hostID, default: 0] += 1
    }

    /// A memory warning. The Hosts are who they were, so a scan under way
    /// may keep its list again.
    package func removeAll() {
        hosts.removeAll()
    }
}
