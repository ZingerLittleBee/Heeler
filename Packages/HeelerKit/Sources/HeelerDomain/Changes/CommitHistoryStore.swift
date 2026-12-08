import Foundation
import Observation
import HeelerCore

@MainActor
@Observable
package final class CommitHistoryStore {
    package enum Phase: Equatable {
        case idle
        case reading
        case loaded
        case failed(String)
        case noCommits
    }

    package enum Ending: Equatable {
        case none
        case loading
        case failed(String)
        case limit
        case start
        case shallow
    }

    package static let pageSize = 30
    package static let limit = 500
    package static let prefetchDistance = 5

    package private(set) var phase: Phase = .idle
    package private(set) var commits: [CommitSummary] = []
    package private(set) var ending: Ending = .none
    package private(set) var upstream: String?
    package private(set) var defaultBranch: String?
    package private(set) var opened: CommitDetailStore?
    package private(set) var checkout: CheckoutLocation?

    @ObservationIgnored private var head: String?
    @ObservationIgnored private var latest: CheckoutChanges?
    @ObservationIgnored private var isActive = false
    @ObservationIgnored private var nextSkip = 0
    @ObservationIgnored private var hasMore = false
    @ObservationIgnored private var isShallow = false
    @ObservationIgnored private var remoteDefaults: [String] = []
    @ObservationIgnored private var listTask: Task<Void, Never>?
    @ObservationIgnored private var pageTask: Task<Void, Never>?
    @ObservationIgnored private var headTask: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var details: [String: CommitDetail] = [:]
    @ObservationIgnored private var detailOrder: [String] = []
    @ObservationIgnored private let readLog: @Sendable (CommitLogRequest) async throws -> CommitLogPage
    @ObservationIgnored private let readDetail: @Sendable (CommitDetailRequest) async throws -> CommitDetail
    @ObservationIgnored package let readPatch: @Sendable (FilePatchRequest) async throws -> FilePatch

    package init(
        readLog: @escaping @Sendable (CommitLogRequest) async throws -> CommitLogPage,
        readDetail: @escaping @Sendable (CommitDetailRequest) async throws -> CommitDetail,
        readPatch: @escaping @Sendable (FilePatchRequest) async throws -> FilePatch
    ) {
        self.readLog = readLog
        self.readDetail = readDetail
        self.readPatch = readPatch
    }

    package var isStarted: Bool { isActive }

    package func activate() {
        guard !isActive else { return }
        isActive = true
        if let latest { reconcile(latest) }
    }

    package func noteChanges(_ changes: CheckoutChanges) {
        latest = changes
        guard isActive else { return }
        reconcile(changes)
    }

    package func labels(for commit: CommitSummary) -> [CommitRefLabel] {
        CommitRefLabel.labels(
            decorations: commit.decorations, upstream: upstream, defaultBranch: defaultBranch)
    }

    package func retry() {
        guard case .failed = phase, let checkout, let head else { return }
        readFirstPage(checkout: checkout, head: head)
    }

    package func retryPage() {
        guard case .failed = ending else { return }
        loadPage()
    }

    package func retryAfterPull() {
        if case .failed = phase {
            retry()
        } else if case .failed = ending {
            retryPage()
        }
    }

    package func rowAppeared(_ commit: CommitSummary) {
        guard phase == .loaded, ending == .none, hasMore, pageTask == nil,
            let index = commits.lastIndex(where: { $0.id == commit.id }),
            index >= commits.count - Self.prefetchDistance
        else { return }
        loadPage()
    }

    package func open(_ commitID: String) {
        guard let checkout, CommitID.isValid(commitID) else { return }
        if opened?.commitID == commitID { return }
        opened = CommitDetailStore(commitID: commitID, checkout: checkout, history: self)
    }

    package func open(_ commit: CommitSummary) {
        open(commit.id)
    }

    package func closeOpened() {
        opened?.closeAll()
        opened = nil
    }

    package func openLatest(of changes: CheckoutChanges) {
        latest = changes
        if checkout?.topLevel != changes.checkout.topLevel {
            checkout = changes.checkout
        }
        guard let commit = changes.head.commit else { return }
        open(commit)
    }

    package func detail(_ commitID: String) async throws -> CommitDetail {
        if let cached = details[commitID] { return cached }
        guard let checkout else { throw ChangesReadError.unavailable }
        let detail = try await readDetail(CommitDetailRequest(topLevel: checkout.topLevel, commit: commitID))
        remember(detail)
        return detail
    }

    package func cachedDetail(_ commitID: String) -> CommitDetail? {
        details[commitID]
    }

    package func summary(_ commitID: String) -> CommitSummary? {
        commits.first { $0.id == commitID }
    }

    private func remember(_ detail: CommitDetail) {
        if details[detail.id] == nil { detailOrder.append(detail.id) }
        details[detail.id] = detail
        while detailOrder.count > 40 {
            details[detailOrder.removeFirst()] = nil
        }
    }

    private func reconcile(_ changes: CheckoutChanges) {
        upstream = changes.head.upstream?.name
        updateDefaultBranch()
        guard let commit = changes.head.commit, CommitID.isValid(commit) else {
            reset(checkout: changes.checkout)
            phase = changes.head.isUnborn
                ? .noCommits
                : .failed(String(localized: "Git didn't report which commit HEAD points at."))
            return
        }
        if checkout?.topLevel != changes.checkout.topLevel || phase == .idle || phase == .noCommits {
            reset(checkout: changes.checkout)
            readFirstPage(checkout: changes.checkout, head: commit)
            return
        }
        checkout = changes.checkout
        guard head != commit else { return }
        if phase == .loaded {
            followHead(to: commit)
        } else {
            readFirstPage(checkout: changes.checkout, head: commit)
        }
    }

    private func reset(checkout: CheckoutLocation) {
        generation = UUID()
        listTask?.cancel()
        pageTask?.cancel()
        headTask?.cancel()
        listTask = nil
        pageTask = nil
        headTask = nil
        if self.checkout?.topLevel != checkout.topLevel {
            details = [:]
            detailOrder = []
            opened = nil
        }
        self.checkout = checkout
        head = nil
        commits = []
        ending = .none
        nextSkip = 0
        hasMore = false
    }

    private func readFirstPage(checkout: CheckoutLocation, head: String) {
        let id = UUID()
        generation = id
        pageTask?.cancel()
        pageTask = nil
        headTask?.cancel()
        headTask = nil
        listTask?.cancel()
        self.head = head
        commits = []
        ending = .none
        nextSkip = 0
        hasMore = false
        phase = .reading
        let request = CommitLogRequest(
            topLevel: checkout.topLevel, head: head, skip: 0, count: Self.pageSize)
        listTask = Task { [weak self, readLog] in
            do {
                let page = try await readLog(request)
                try Task.checkCancellation()
                guard let self, self.generation == id else { return }
                self.listTask = nil
                self.apply(page, replacing: true)
            } catch is CancellationError, TransportError.cancelled {
            } catch {
                guard let self, self.generation == id, !Task.isCancelled else { return }
                self.listTask = nil
                self.phase = .failed(Self.message(for: error))
            }
        }
    }

    private func loadPage() {
        guard let checkout, let head, pageTask == nil else { return }
        let count = min(Self.pageSize, Self.limit - commits.count)
        guard count > 0 else {
            ending = .limit
            return
        }
        let id = generation
        ending = .loading
        let request = CommitLogRequest(
            topLevel: checkout.topLevel, head: head, skip: nextSkip, count: count)
        pageTask = Task { [weak self, readLog] in
            do {
                let page = try await readLog(request)
                try Task.checkCancellation()
                guard let self, self.generation == id else { return }
                self.pageTask = nil
                self.apply(page, replacing: false)
            } catch is CancellationError, TransportError.cancelled {
                guard let self, self.generation == id else { return }
                self.pageTask = nil
                if self.ending == .loading { self.ending = .none }
            } catch {
                guard let self, self.generation == id else { return }
                self.pageTask = nil
                self.ending = .failed(Self.message(for: error))
            }
        }
    }

    private func followHead(to newHead: String) {
        guard let checkout, headTask == nil else { return }
        let id = generation
        let request = CommitLogRequest(
            topLevel: checkout.topLevel, head: newHead, skip: 0, count: Self.pageSize)
        headTask = Task { [weak self, readLog] in
            let page = try? await readLog(request)
            guard let self, self.generation == id else { return }
            self.headTask = nil
            guard let page, !Task.isCancelled else { return }
            self.prepend(page, head: newHead)
        }
    }

    private func prepend(_ page: CommitLogPage, head newHead: String) {
        guard let first = commits.first,
            let index = page.commits.firstIndex(where: { $0.id == first.id })
        else {
            generation = UUID()
            pageTask?.cancel()
            pageTask = nil
            head = newHead
            apply(page, replacing: true)
            return
        }
        let overlap = page.commits[index...].map(\.id)
        guard commits.prefix(overlap.count).map(\.id) == overlap else {
            generation = UUID()
            pageTask?.cancel()
            pageTask = nil
            head = newHead
            apply(page, replacing: true)
            return
        }
        head = newHead
        commits.insert(contentsOf: page.commits[..<index], at: 0)
        nextSkip += index
        if commits.count > Self.limit {
            commits.removeLast(commits.count - Self.limit)
            nextSkip = commits.count
            hasMore = true
            pageTask?.cancel()
            pageTask = nil
            ending = .limit
        }
    }

    private func apply(_ page: CommitLogPage, replacing: Bool) {
        if replacing {
            commits = page.commits
            nextSkip = page.commits.count
        } else {
            let known = Set(commits.map(\.id))
            commits.append(contentsOf: page.commits.filter { !known.contains($0.id) })
            nextSkip += page.commits.count
        }
        hasMore = page.hasMore
        isShallow = page.isShallow
        remoteDefaults = page.remoteDefaultBranches
        updateDefaultBranch()
        phase = commits.isEmpty ? .noCommits : .loaded
        if hasMore {
            ending = commits.count >= Self.limit ? .limit : .none
        } else {
            ending = isShallow ? .shallow : .start
        }
    }

    private func updateDefaultBranch() {
        let remote = upstream.flatMap { name in
            name.firstIndex(of: "/").map { String(name[..<$0]) }
        } ?? "origin"
        defaultBranch = remoteDefaults.first { $0.hasPrefix(remote + "/") }
    }

    package static func message(for error: any Error) -> String {
        if let error = error as? ChangesReadError { return error.message }
        if let error = error as? TransportError {
            return error == .gitTimedOut
                ? String(localized: "The Host took too long to answer.")
                : error.presentation.explanation
        }
        return error.localizedDescription
    }
}

@MainActor
@Observable
package final class CommitDetailStore {
    package enum Phase: Equatable {
        case loading
        case loaded(CommitDetail)
        case failed(String)
    }

    package let commitID: String
    package let checkout: CheckoutLocation
    package private(set) var phase: Phase = .loading
    package private(set) var fileDiff: FileDiffStore?
    package private(set) var parent: CommitDetailStore?
    @ObservationIgnored private weak var history: CommitHistoryStore?
    @ObservationIgnored private var hasRead = false
    @ObservationIgnored private var readID = UUID()

    package init(commitID: String, checkout: CheckoutLocation, history: CommitHistoryStore) {
        self.commitID = commitID
        self.checkout = checkout
        self.history = history
        if let cached = history.cachedDetail(commitID) {
            phase = .loaded(cached)
            hasRead = true
        }
    }

    package var shortID: String { CommitID.short(commitID) }

    package var summary: CommitSummary? { history?.summary(commitID) }

    package var detail: CommitDetail? {
        if case .loaded(let detail) = phase { detail } else { nil }
    }

    package func appear() async {
        guard !hasRead else { return }
        await read()
    }

    package func retry() async {
        await read()
    }

    private func read() async {
        guard let history else { return }
        let id = UUID()
        readID = id
        if case .failed = phase { phase = .loading }
        do {
            let detail = try await history.detail(commitID)
            guard readID == id else { return }
            hasRead = true
            phase = .loaded(detail)
        } catch is CancellationError, TransportError.cancelled {
        } catch {
            guard readID == id, !Task.isCancelled else { return }
            hasRead = true
            phase = .failed(CommitHistoryStore.message(for: error))
        }
    }

    package func openFile(_ file: ChangedFile) {
        guard let history, let detail else { return }
        if fileDiff?.file.id == file.id { return }
        fileDiff?.cancel()
        fileDiff = FileDiffStore(
            file: file, checkout: checkout, revisions: detail.revisions, read: history.readPatch)
    }

    package func closeFile() {
        fileDiff?.cancel()
        fileDiff = nil
    }

    package func openParent(_ parentID: String) {
        guard let history, CommitID.isValid(parentID) else { return }
        if parent?.commitID == parentID { return }
        parent = CommitDetailStore(commitID: parentID, checkout: checkout, history: history)
    }

    package func closeParent() {
        parent?.closeAll()
        parent = nil
    }

    package func closeAll() {
        closeParent()
        closeFile()
    }
}
